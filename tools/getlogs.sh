#!/bin/sh
cd "$(dirname "$0")/.." || exit 1
L=${IA_LOG:-logs/$(date +%Y%m%d-%H%M%S)-getlogs}
mkdir -p "$L/phone"
G="python3 tools/n71.py get"
H=$(python3 tools/n71.py host "${1:-180}")
case "$H" in
  fe80*)
    $G 'dmesg' "$L/phone/dmesg.txt"
    $G 'logcat -d -b all -v threadtime' "$L/phone/logcat.txt"
    $G 'getprop' "$L/phone/props.txt"
    $G 'ps -A -T -o PID,TID,PPID,S,PCY,%CPU,RSS,TIME,CMD' "$L/phone/ps.txt"
    $G 'cat /proc/uptime /proc/meminfo /proc/mounts /proc/interrupts; ls -l /dev/block/by-name /sys/class/udc; cat /sys/class/udc/*/state; df' "$L/phone/state.txt"
    if [ "$2" != quick ]; then
      for d in data metadata; do
        if [ "$d" = data ]; then fs='n71/* n71.prev/*'; else fs='n71logs/* n71logs.prev/*'; fi
        $G "cd /$d && rm -rf /data/local/tmp/l && for f in $fs; do [ -f \$f ] && mkdir -p /data/local/tmp/l/\${f%/*} && tail -c 15000000 \$f > /data/local/tmp/l/\$f; done; cd /data/local/tmp/l && tar czf - .; rm -rf /data/local/tmp/l" "$L/$d.tgz"
      done
    fi
    ;;
  ?*)
    $G 'mkdir -p /mnt/data /mnt/metadata; [ -b /dev/nvme0n1p4 ] && { mount -t f2fs /dev/nvme0n1p4 /mnt/data; mount -t ext4 /dev/nvme0n1p2 /mnt/metadata; }; cd /mnt; for f in data/n71/* data/n71.prev/* metadata/n71logs/* metadata/n71logs.prev/*; do [ -f $f ] && mkdir -p /tmp/l/${f%/*} && tail -c 15000000 $f > /tmp/l/$f; done; cd /; umount /mnt/data; umount /mnt/metadata; cd /tmp/l && tar czf - .; cd /; rm -rf /tmp/l' "$L/storage.tgz" 300
    $G 'dmesg' "$L/phone/linux-dmesg.txt"
    $G 'cat /proc/partitions /proc/mounts; ls -l /dev/nvme*' "$L/phone/linux-state.txt"
    sh tools/odmsync.sh | tee "$L/odm.txt"
    ;;
  *)
    echo "phone not connected" | tee "$L/phone/none.txt"
    ;;
esac
[ -n "$IA_LOG" ] || sh tools/logpack.sh "$L"
