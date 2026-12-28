#!/system/bin/sh
# Set the CS35L19 speaker gain once the sound card exists. The Android audio
# HAL itself does not touch this control. 204 is 0 dB (the MCA link bounds
# the speaker to -12 dB).
LOG=/metadata/n71logs
mkdir -p $LOG
i=0
while [ ! -e /dev/snd/controlC0 ] && [ $i -lt 60 ]; do
  sleep 0.25
  i=$((i + 1))
done
if [ ! -e /dev/snd/controlC0 ]; then
  echo "audio: no /dev/snd/controlC0" >> $LOG/audio.log
  exit 0
fi
for i in 1 2 3 4 5; do
  if /system/bin/tinymix 'Speaker Volume' 204 >> $LOG/audio.log 2>&1; then
    echo "audio: Speaker Volume 204" >> $LOG/audio.log
    exit 0
  fi
  sleep 0.5
done
echo "audio: could not set Speaker Volume" >> $LOG/audio.log
exit 0
