#!/system/bin/sh
# Sightless OS first-boot accessibility setup. Runs once when Android
# reports boot complete, with no screen needed:
#   1. install eSpeak, TalkBack, the boot cue and the GPU test APK
#   2. remove the swipe lock screen, select eSpeak as the TTS engine
#   3. enable TalkBack through the accessibility secure settings
#   4. wait for the home screen and TalkBack, then play the boot cue:
#      a two-tone chime, then "Sightless OS is ready" through eSpeak
LOG=/metadata/n71logs
mkdir -p $LOG
: > $LOG/access.log
say() { echo "access: $*" >> $LOG/access.log; }

TALKBACK=com.android.talkback/com.google.android.marvin.talkback.TalkBackService
ESPEAK=com.reecedunn.espeak

say "start"
sh /odm/bin/n71apps.sh

# No lock screen: boot straight to the home screen.
/system/bin/locksettings set-disabled true >> $LOG/access.log 2>&1 || true
/system/bin/settings put secure lockscreen.disabled 1 >> $LOG/access.log 2>&1 || true
/system/bin/settings put global device_provisioned 1 >> $LOG/access.log 2>&1 || true
/system/bin/settings put secure user_setup_complete 1 >> $LOG/access.log 2>&1 || true

# Speech engine for TalkBack and the boot cue.
/system/bin/settings put secure tts_default_synth $ESPEAK >> $LOG/access.log 2>&1 || true
/system/bin/settings put secure tts_default_rate 100 >> $LOG/access.log 2>&1 || true
/system/bin/settings put secure tts_default_pitch 100 >> $LOG/access.log 2>&1 || true

# Turn TalkBack on, keeping any accessibility service already enabled.
if /system/bin/pm path com.android.talkback >/dev/null 2>&1; then
  cur=$(/system/bin/settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r')
  case ":$cur:" in
    *":$TALKBACK:"*) ;;
    *)
      if [ -z "$cur" ] || [ "$cur" = null ]; then cur=$TALKBACK; else cur="$cur:$TALKBACK"; fi
      /system/bin/settings put secure enabled_accessibility_services "$cur" >> $LOG/access.log 2>&1
      ;;
  esac
  /system/bin/settings put secure accessibility_enabled 1 >> $LOG/access.log 2>&1
  say "TalkBack enabled"
else
  say "TalkBack package missing; cannot enable it"
fi

# Wait for TalkBack to bind, up to 20 seconds.
i=0
while [ $i -lt 20 ]; do
  /system/bin/dumpsys accessibility 2>/dev/null | grep -q 'com.android.talkback' && break
  sleep 1
  i=$((i + 1))
done
say "talkback bound=$([ $i -lt 20 ] && echo yes || echo no)"

# Wait until the launcher is the top activity, up to 60 seconds.
i=0
home=no
while [ $i -lt 60 ]; do
  if /system/bin/dumpsys activity activities 2>/dev/null | grep -E 'topResumedActivity|mResumedActivity' | grep -q 'com.android.launcher3'; then
    home=yes
    break
  fi
  if /system/bin/dumpsys window 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp' | grep -q 'com.android.launcher3'; then
    home=yes
    break
  fi
  sleep 1
  i=$((i + 1))
done
say "home up=$home after ${i}s"

# Let TalkBack speak the home screen first, then play the boot cue.
sleep 4
if /system/bin/pm path org.sightless.bootcue >/dev/null 2>&1; then
  /system/bin/am start -n org.sightless.bootcue/.CueActivity >> $LOG/access.log 2>&1
  say "boot cue launched rc=$?"
else
  say "boot cue package missing"
fi
say "done"
exit 0
