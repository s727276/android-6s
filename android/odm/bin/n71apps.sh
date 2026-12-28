#!/system/bin/sh
# Install the Sightless OS apps from the metadata payload. Called at
# sys.boot_completed by n71access.sh. Logs go to /metadata/n71logs.
LOG=/metadata/n71logs
mkdir -p $LOG
: > $LOG/apps.log

install_apk() {
  apk=$1
  pkg=$2
  if /system/bin/pm path "$pkg" >/dev/null 2>&1; then
    echo "apps: $pkg already installed" >> $LOG/apps.log
    return 0
  fi
  if [ ! -f "/metadata/n71/$apk" ]; then
    echo "apps: missing /metadata/n71/$apk" >> $LOG/apps.log
    return 1
  fi
  i=0
  while [ $i -lt 5 ]; do
    /system/bin/pm install -r -g "/metadata/n71/$apk" >> $LOG/apps.log 2>&1 && {
      echo "apps: installed $pkg" >> $LOG/apps.log
      return 0
    }
    sleep 2
    i=$((i + 1))
  done
  echo "apps: FAILED $pkg" >> $LOG/apps.log
  return 1
}

# Order matters: the boot cue and TTS engine first, then TalkBack, then the
# GPU test app. A missing GPU test app does not block the others.
install_apk n71bootcue.apk org.sightless.bootcue
install_apk n71espeak.apk com.reecedunn.espeak
install_apk n71talkback.apk com.android.talkback
install_apk n71gpu-test.apk org.sightless.gputest
exit 0
