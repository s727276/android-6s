#!/bin/sh
set -e
cd "$(dirname "$0")/.."
VM=${VM:-iphone6s-android}
. tools/env.sh
. tools/host.sh
vm_start
Z=out/cf-16968706.zip
if [ ! -f $Z ]; then
  P=https://ci.android.com/builds/submitted/16968706/aosp_cf_arm64_only_phone-userdebug/latest/aosp_cf_arm64_only_phone-img-16968706.zip
  U=$(curl -sL "$P" | grep -o 'https://storage.googleapis\.com[^"]*' | head -1 | sed 's/\\u0026/\&/g')
  [ -n "$U" ] || { echo "Google did not give a download link. Run this step again."; exit 1; }
  curl -L -o $Z.part "$U"
  mv $Z.part $Z
fi
unzip -o $Z super.img init_boot.img vendor_boot.img -d out
python3 tools/simg2img.py out/super.img out/super.raw
# Extract the CPU fallback libraries from super.raw, then build the ODM
# image, ramdisk, and the metadata payload ext4 image.
vm_run sh tools/vm-cpu-payload.sh
vm_run sh tools/vm-images.sh
O=$(python3 tools/odm-offset.py out/super.raw | awk '{print $1}')
[ -n "$O" ] || { echo "The odm partition was not found in super."; exit 1; }
dd if=out/odm.img of=out/super.raw bs=4096 seek=$((O / 4096)) conv=notrunc
# Recovery initramfs. The upstream nightly link stopped serving it, so use
# the copy kept with this repo's f4-ramdisk release.
rm -f out/rd.zip
curl -L -o out/rd.zip https://github.com/s727276/android-6s/releases/download/f4-ramdisk/initramfs.gz.zip
unzip -o out/rd.zip -d out
[ -f out/initramfs.gz ] || { echo "The recovery initramfs was not found."; exit 1; }
sh boot/mkpayload.sh
echo "android done"
