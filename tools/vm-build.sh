#!/bin/sh
set -e
W=$(pwd)
# where the kernel tree goes: the VM's home on a Mac, IA_BUILD on Linux
H=${IA_BUILD:-$HOME}
K=$H/linux
# Orchard's v0.4.5 release kernel (7.3.0-rc1, 2026-12-09). It has the A9
# display, touch and NVMe code for the 6s and still uses C Binder.
C=6f022a996b9d5a4696cd5aa183085788641af508
if [ ! -d $K/.git ]; then
  git init -q $K
  git -C $K remote add origin https://github.com/OrchardLinux/linux.git
fi
cd $K
if [ "$(git rev-parse -q --verify HEAD)" != $C ]; then
  git fetch --depth 1 origin $C
  git checkout -q -f FETCH_HEAD
fi
# Keep the patched kernel tree and its built objects unless the patch set
# changed. Delete android-6s/.cache/kernel-patches.sha to patch it again.
KSTAMP=$W/.cache/kernel-patches.sha
KSUM=$(cat "$W"/kernel/*.patch "$W"/kernel/config | sha256sum | cut -d' ' -f1)
if [ "$(cat "$KSTAMP" 2>/dev/null)" = "$KSUM" ] && [ -d firmware/apple ]; then
  echo "kernel source already patched, keeping built files"
else
  git reset -q --hard
  git clean -fdq
  # 6s touch boards can fail to boot or stay silent without the N1 reply wait.
  git apply $W/kernel/apple-z2-n1-reply-delay.patch
  # Make the A9 display drive report the vkms driver name so Cuttlefish's
  # minigbm allocates dumb buffers for /dev/dri/card0.
  git apply $W/kernel/apple-adbe-vkms-name.patch
  # Build fixes: brcmfmac debug call needs its bus, xt_ecn needs the DSCP mask.
  sed -i 's/brcmf_info(/brcmf_err(bus, /g' drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c
  sed -i 's|^#include <linux/netfilter/xt_ecn.h>|#include <linux/netfilter/xt_ecn.h>\n#ifndef XT_DSCP_MASK\n#define XT_DSCP_MASK 0xfc\n#endif|' net/netfilter/xt_ecn.c
  cp $W/kernel/config .config
  # No 60 s wait for each missing Wi-Fi firmware name: let the driver fail
  # fast and fall through to the built-in apple,albarossa file.
  sed -i 's/^CONFIG_FW_LOADER_USER_HELPER_FALLBACK=y/# CONFIG_FW_LOADER_USER_HELPER_FALLBACK is not set/' .config
  # Firmware: built-in for GPU, Bluetooth, Wi-Fi and regulatory.db, plus the
  # touch firmware. get-firmware.py fills apple/firmware; step 2 builds z2fw.
  rm -rf firmware
  cp -a $W/apple/firmware firmware
  cp $W/apple/apple/n71-fwstart.z2fw firmware/apple/n71-fwstart.z2fw
  cp $W/kernel/regulatory/regulatory.db $W/kernel/regulatory/regulatory.db.p7s firmware/
  make LLVM=1 ARCH=arm64 olddefconfig
  mkdir -p "$W/.cache"
  echo "$KSUM" > "$KSTAMP"
fi
make LLVM=1 ARCH=arm64 -j$(nproc) Image.gz dtbs
cp arch/arm64/boot/Image.gz arch/arm64/boot/dts/apple/s8000-n71.dtb arch/arm64/boot/dts/apple/s8003-n71m.dtb $W/out/
