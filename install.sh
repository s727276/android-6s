#!/bin/sh
# One-command install of Sightless OS (milestone 2) on Andrew's iPhone 6s (N71, 32 GB).
# THIS ERASES iOS. It writes only to nvme0n1; never to nvme0n2..nvme0n7.
set -e
cd "$(dirname "$0")" || exit 1

for f in out/linux.macho out/android.macho out/ramdisk.gz out/super.raw \
         out/metadata.img out/odm.img out/m1n1-idevice.macho \
         out/monitor-stub.macho remote_boot/remoteboot.sh; do
  [ -f "$f" ] || { echo "Missing $f. Run: sh build.sh"; exit 1; }
done

echo "This erases iOS on the iPhone 6s and installs Sightless OS (Android 17)."
echo "Your Mac and cable are needed on every boot."
echo "Type ERASE and press Return to continue."
printf "> "
read -r a
if [ "$a" != ERASE ]; then
  echo "Stopped. Nothing was written to the phone."
  exit 1
fi

echo "Connect the phone with the cable."
echo "Put the phone in DFU mode: hold Home and Power for 10 seconds."
echo "Let go of Power. Keep holding Home for 5 seconds. Then let go."
echo "Starting the Linux RAM session."
sh start.sh linux

echo "Waiting for the phone network."
python3 tools/n71.py host 120 >/dev/null || {
  echo "No answer from the phone. Check the cable and run: sh start.sh logs"
  exit 1
}

T=$(mktemp -d)
S=
cleanup() {
  [ -n "$S" ] && kill "$S" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT INT TERM

python3 tools/n71.py get 'cat /sys/block/nvme0n1/size' "$T/size.txt" 30
SIZE=$(tr -cd '0-9' < "$T/size.txt")
case "$SIZE" in ''|*[!0-9]*) echo "Could not read the phone storage size."; exit 1 ;; esac
if [ "$SIZE" -lt 24000000 ] || [ "$SIZE" -gt 150000000 ]; then
  echo "Unexpected storage size: $SIZE. Stopped. Nothing was written."
  exit 1
fi
echo "Phone storage size: $SIZE"

python3 tools/mkgpt.py "$SIZE" --out out > "$T/gpt.txt"
cat "$T/gpt.txt"
LBA=$(awk '/^backup lba /{print $3}' "$T/gpt.txt")
[ -n "$LBA" ] || { echo "Could not make the partition table."; exit 1; }

python3 -m http.server 8000 --bind 0.0.0.0 --directory out > logs/install-http.log 2>&1 &
S=$!
sleep 1
curl -fsS -o /dev/null http://127.0.0.1:8000/metadata.img || {
  echo "HTTP server did not start on port 8000. Close other servers and run again."
  exit 1
}

n=0
while ! ifconfig 2>/dev/null | grep -q 'inet 172\.16\.42\.2 '; do
  n=$((n + 1))
  [ "$n" -ge 30 ] && break
  sleep 1
done
ifconfig 2>/dev/null | grep -q 'inet 172\.16\.42\.2 ' || {
  echo "The Mac address 172.16.42.2 is not up. Unplug and replug the cable, then run again."
  exit 1
}

# Run one command on the recovery Linux shell and require the final RC=0.
rd() {
  desc=$1
  cmd=$2
  wait=${3:-180}
  echo "$desc"
  python3 tools/n71.py get "$cmd" "$T/rd.txt" "$wait" || {
    echo "Lost the connection to the phone."
    exit 1
  }
  grep -q 'RC=0' "$T/rd.txt" || {
    echo "The command failed on the phone:"
    cat "$T/rd.txt"
    exit 1
  }
}

echo "Writing the partition table. Do not unplug the phone."
rd "Primary partition table." "wget -q -O /tmp/p.bin http://172.16.42.2:8000/gpt-primary.bin && dd if=/tmp/p.bin of=/dev/nvme0n1 bs=4096 count=6 conv=fsync; echo RC=\$?"
rd "Backup partition table." "wget -q -O /tmp/b.bin http://172.16.42.2:8000/gpt-backup.bin && dd if=/tmp/b.bin of=/dev/nvme0n1 bs=4096 seek=$LBA count=5 conv=fsync; echo RC=\$?"
rd "Reading the new partitions." "blockdev --rereadpt /dev/nvme0n1 && sleep 2 && test -b /dev/nvme0n1p2 && test -b /dev/nvme0n1p3; echo RC=\$?"

echo "Writing Android. This takes several minutes. Do not unplug the phone."
python3 tools/n71.py get "rm -f /tmp/w.rc; (wget -q -O - http://172.16.42.2:8000/super.raw; echo \$? > /tmp/w.rc) | dd of=/dev/nvme0n1p3 bs=1048576; d=\$?; w=\$(cat /tmp/w.rc 2>/dev/null); echo WGET=\$w DD=\$d" "$T/rd.txt" 3600 || {
  echo "Lost the connection to the phone."
  exit 1
}
grep -q 'WGET=0 DD=0' "$T/rd.txt" || {
  echo "The Android image write failed:"
  cat "$T/rd.txt"
  exit 1
}

python3 tools/n71.py get "rm -f /tmp/w.rc; (wget -q -O - http://172.16.42.2:8000/metadata.img; echo \$? > /tmp/w.rc) | dd of=/dev/nvme0n1p2 bs=1048576 conv=fsync; d=\$?; w=\$(cat /tmp/w.rc 2>/dev/null); s=\$(cat /sys/class/block/nvme0n1p2/size 2>/dev/null); echo WGET=\$w DD=\$d SIZE=\$s" "$T/rd.txt" 900 || {
  echo "Lost the connection to the phone."
  exit 1
}
grep -q 'WGET=0 DD=0 SIZE=524288' "$T/rd.txt" || {
  echo "The metadata write failed:"
  cat "$T/rd.txt"
  exit 1
}
rd "Syncing the phone storage." "sync; echo RC=\$?"

kill "$S" 2>/dev/null || true
wait "$S" 2>/dev/null || true
S=

echo "Install is complete. Android has not started yet."
echo "Put the phone in DFU mode again: hold Home and Power for 10 seconds."
echo "Let go of Power. Keep holding Home for 5 seconds. Then let go."
echo "The first Android boot uses the PowerVR GPU when it comes up, or CPU drawing when it does not, and takes a few minutes."
sh start.sh android
