#!/bin/sh
set -e
cd "$(dirname "$0")/../out"
# Both iPhone 6s boards: N71 (Samsung, Andrew's phone) and N71m (TSMC).
D="s8000-n71.dtb s8003-n71m.dtb"
printf 'chosen.bootargs=console=tty0 hl_rd=shell panic=0 loglevel=7\n' > linux-bootargs.txt
cat m1n1-idevice.macho linux-bootargs.txt $D Image.gz initramfs.gz > linux.macho
# Sightless OS Android payload: Mesa PowerVR Vulkan and zink (GPU first,
# CPU fallback is selected at boot by /odm/bin/n71graphics.sh).
cat m1n1-idevice.macho ../boot/bootargs.txt $D Image.gz ramdisk.gz > android.macho
ls -l linux.macho android.macho
