#!/bin/sh
# Start the phone: Linux RAM session, Android (GPU, or CPU fallback), or collect logs.
# Usage: sh start.sh [android|linux|logs]
P=${1:-android}
cd "$(dirname "$0")" || exit 1
. tools/host.sh
if [ -z "$IA_LOG" ]; then
  IA_LOG=logs/$(date +%Y%m%d-%H%M%S)-$P
  export IA_LOG
  mkdir -p "$IA_LOG"
  host_record "$IA_LOG/start.txt" sh start.sh "$P"
  rc=$?
  sh tools/logpack.sh "$IA_LOG"
  exit $rc
fi
. tools/env.sh
L=$IA_LOG
case "$P" in
  android) M=android; echo android > logs/last ;;
  linux|logs) M=linux ;;
  *) echo "unknown mode: $P"; exit 1 ;;
esac
{
  date
  host_describe
  cksum "out/$M.macho" out/monitor-stub.macho
  host_usb_list
} > "$L/mac.txt" 2>&1
if [ "$P" != logs ]; then
  echo "Put the phone in DFU mode now."
  echo "Hold Home and Power for 10 seconds."
  echo "Let go of Power. Keep holding Home for 5 seconds. Then let go."
fi
cd remote_boot || exit 1
if ! ls cache/RestoreDeviceTree_* >/dev/null 2>&1; then
  host_root ./remoteboot.sh prep || exit 1
fi
host_unroot cache
host_root ./remoteboot.sh boot "../out/$M.macho" ../out/monitor-stub.macho || exit 1
cd ..
case "$P" in
  logs)
    echo "waiting for Linux"
    sh tools/getlogs.sh 240
    exit $?
    ;;
  linux)
    echo "Linux RAM session is ready"
    exit 0
    ;;
esac
echo "waiting for Android"
S=$(date +%s)
i=0
U=
while [ $i -lt 120 ]; do
  sleep 5
  i=$((i + 1))
  H=$(python3 tools/n71.py host 2>/dev/null)
  B=
  [ -n "$H" ] && B=$(sh tools/phone.sh 'echo B$(getprop sys.boot_completed)' 2>/dev/null | grep -o 'B1')
  echo "$(($(date +%s) - S))s usb=${H:+yes} boot=${B:+yes}" >> "$L/wait.txt"
  if [ -n "$H" ] && [ -z "$U" ]; then
    U=1
    echo "phone is on usb"
  fi
  if [ -n "$H" ] && [ $((i % 6)) = 0 ] && [ -z "$B" ]; then
    sh tools/getlogs.sh 5 quick >/dev/null 2>&1
  fi
  if [ -z "$H" ] && [ $((i % 6)) = 0 ]; then
    host_net_hint
  fi
  if [ -n "$B" ]; then
    echo "Android is ready"
    sleep 20
    sh tools/getlogs.sh 30
    exit 0
  fi
done
host_usb_list > "$L/usb-end.txt" 2>&1
if [ -n "$U" ]; then
  sh tools/getlogs.sh 30
fi
echo "Android did not start"
echo "to get the logs from the phone run: sh start.sh logs"
exit 1
