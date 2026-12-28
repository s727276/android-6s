#!/bin/sh
# Runs inside the Linux build VM (or on Linux). Builds the ODM EROFS image,
# the Android ramdisk, and the 256 MiB metadata ext4 image that carries the
# Sightless OS payload under /n71.
set -e
cd "$(dirname "$0")/.." || exit 1
rm -f out/odm.img out/metadata.img
# -x-1: no xattrs, because the source folder is shared from the Mac and
# cannot store them (mkfs.erofs error 61).
mkfs.erofs -b 4096 --all-root -T 0 -x-1 out/odm.img android/odm
[ $(stat -c %s out/odm.img) -le 520192 ] || {
  echo "vm-images: ODM image is too large for the 520192-byte odm slot"
  exit 1
}
truncate -s 520192 out/odm.img
sh tools/mkramdisk.sh out/init_boot.img out/vendor_boot.img android/ramdisk/fstab.n71 \
  apple/apple/n71-fwstart.z2fw out/ramdisk.gz

# Payload: GPU and CPU libraries, native programs, and the GPU test APK.
for f in gpu/libEGL_mesa.so gpu/libGLESv2_mesa.so gpu/libgallium_dri.so \
         gpu/vulkan.powervr.so cpu/libEGL_angle.so cpu/libGLESv2_angle.so \
         cpu/vulkan.pastel.so bin/n71keys bin/n71bt bin/n71gpu-test \
         n71gpu-test.apk n71bootcue.apk n71espeak.apk n71talkback.apk; do
  [ -s "out/payload/$f" ] || {
    echo "vm-images: missing out/payload/$f. Run: sh build.sh"
    exit 1
  }
done
chmod 0755 out/payload/bin/n71keys out/payload/bin/n71bt out/payload/bin/n71gpu-test
P=out/payload-root
rm -rf "$P"
mkdir -p "$P"
cp -a out/payload "$P/n71"
truncate -s 256M out/metadata.img
mkfs.ext4 -q -b 4096 -L metadata -d "$P" out/metadata.img
rm -rf "$P"
ls -lh out/odm.img out/metadata.img
