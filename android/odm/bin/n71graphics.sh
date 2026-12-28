#!/system/bin/sh
# Sightless OS graphics and audio setup, run once from ODM on init before
# SurfaceFlinger and the audio HAL start.
#
# The payload lives on the metadata partition (/metadata/n71). Bind its
# libraries over placeholder files in /odm/lib64, try the PowerVR GPU path,
# and bind the CPU (ANGLE + SwiftShader) libraries when it is not up.
P=/metadata/n71
M=/odm/lib64
LOG=/metadata/n71logs
mkdir -p $LOG
echo "graphics: start" > $LOG/graphics.log

bind() {
  if [ ! -f "$P/$1" ]; then
    echo "graphics: missing $P/$1" >> $LOG/graphics.log
    return 1
  fi
  if ! mount --bind "$P/$1" "$2"; then
    echo "graphics: bind $1 -> $2 failed" >> $LOG/graphics.log
    return 1
  fi
  return 0
}

# Programs from the payload. These placeholders exist in the ODM image.
bind bin/n71keys /odm/bin/n71keys
bind bin/n71bt /odm/bin/n71bt
bind bin/n71gpu-test /odm/bin/n71gpu-test

# Audio policy: primary output Speaker -> ALSA card 0 device 0.
mount --bind /odm/etc/audio/primary_audio_policy_configuration.xml \
  /vendor/etc/primary_audio_policy_configuration.xml

# GPU userspace first: Mesa PowerVR Vulkan + zink (EGL/GLES2).
bind gpu/libEGL_mesa.so $M/egl/libEGL_mesa.so
bind gpu/libGLESv2_mesa.so $M/egl/libGLESv2_mesa.so
bind gpu/libgallium_dri.so $M/libgallium_dri.so
bind gpu/libgallium_dri.so $M/egl/libgallium_dri.so
bind gpu/vulkan.powervr.so $M/hw/vulkan.powervr.so
# ANGLE's EGL library names its GLES library libGLESv2_angle.so.
bind cpu/libGLESv2_angle.so $M/egl/libGLESv2_angle.so

# Wait up to 12 seconds for the ADBE display and PowerVR render nodes.
i=0
while [ $i -lt 24 ]; do
  [ -e /dev/dri/card0 ] && [ -e /dev/dri/renderD128 ] && break
  sleep 0.5
  i=$((i + 1))
done

GPU=0
if [ -e /dev/dri/card0 ] && [ -e /dev/dri/renderD128 ]; then
  /system/bin/timeout 20 /odm/bin/n71gpu-test --probe > $LOG/gpu-probe.txt 2>&1 && GPU=1
else
  echo "graphics: no /dev/dri/card0 or renderD128" > $LOG/gpu-probe.txt
fi

if [ $GPU = 1 ]; then
  echo GPU > $LOG/graphics.mode
  echo "graphics: GPU path (Mesa PowerVR + zink)" >> $LOG/graphics.log
else
  echo CPU > $LOG/graphics.mode
  echo "graphics: GPU probe failed, using CPU drawing" >> $LOG/graphics.log
  bind cpu/libEGL_angle.so $M/egl/libEGL_mesa.so
  bind cpu/libGLESv2_angle.so $M/egl/libGLESv2_mesa.so
  bind cpu/vulkan.pastel.so $M/hw/vulkan.powervr.so
fi
echo "graphics: done mode=$(cat $LOG/graphics.mode)" >> $LOG/graphics.log
exit 0
