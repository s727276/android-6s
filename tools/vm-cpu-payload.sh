#!/bin/sh
# Runs inside the Linux build VM. Copies the CPU fallback libraries out of
# the Cuttlefish super image into out/payload/cpu:
#   ANGLE libEGL_angle.so and libGLESv2_angle.so (system_a)
#   SwiftShader/ANGLE Vulkan driver vulkan.pastel.so (vendor_a APEX)
# Requires: dump.erofs or fsck.erofs (erofs-utils), debugfs (e2fsprogs),
# unzip. On a Mac this is called through vm_run.
set -e
cd "$(dirname "$0")/.." || exit 1
[ -f out/super.raw ] || { echo "vm-cpu-payload: out/super.raw is missing"; exit 1; }
mkdir -p out/payload/cpu
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT INT TERM

part() {
  python3 tools/odm-offset.py out/super.raw "$1"
}

is_elf() {
  [ -s "$1" ] && [ "$(od -An -tx1 -N4 "$1" | tr -d ' \n')" = "7f454c46" ]
}

# erofs_cat IMAGE PATH OUT
erofs_cat() {
  rm -f "$3"
  if dump.erofs --cat --path="$2" "$1" > "$3" 2>/dev/null && is_elf "$3"; then
    return 0
  fi
  # Older erofs-utils (Ubuntu 24.04) may lack --cat: extract and copy.
  rm -rf "$T/x" "$3"
  mkdir -p "$T/x"
  fsck.erofs --extract="$T/x" "$1" >/dev/null 2>&1 || true
  [ -f "$T/x$2" ] || { echo "vm-cpu-payload: $2 not found in $1"; return 1; }
  cp "$T/x$2" "$3"
  rm -rf "$T/x"
  is_elf "$3"
}

# system_a EROFS: ANGLE libraries used by the CPU fallback.
set -- $(part system_a)
SOFF=$1; SSIZE=$2
[ -n "$SOFF" ] && [ -n "$SSIZE" ] || { echo "vm-cpu-payload: system_a not found in super"; exit 1; }
dd if=out/super.raw of="$T/system.img" bs=4096 skip=$((SOFF / 4096)) count=$((SSIZE / 4096)) status=none
erofs_cat "$T/system.img" /system/lib64/libEGL_angle.so out/payload/cpu/libEGL_angle.so
erofs_cat "$T/system.img" /system/lib64/libGLESv2_angle.so out/payload/cpu/libGLESv2_angle.so
rm -f "$T/system.img"

# vendor_a EROFS: the com.google.cf.vulkan APEX, whose ext4 payload has
# lib64/hw/vulkan.pastel.so.
set -- $(part vendor_a)
VOFF=$1; VSIZE=$2
[ -n "$VOFF" ] && [ -n "$VSIZE" ] || { echo "vm-cpu-payload: vendor_a not found in super"; exit 1; }
dd if=out/super.raw of="$T/vendor.img" bs=4096 skip=$((VOFF / 4096)) count=$((VSIZE / 4096)) status=none
rm -f "$T/vulkan.apex"
if ! (dump.erofs --cat --path=/apex/com.google.cf.vulkan.apex "$T/vendor.img" > "$T/vulkan.apex" 2>/dev/null && [ -s "$T/vulkan.apex" ] && unzip -tq "$T/vulkan.apex" >/dev/null 2>&1); then
  rm -rf "$T/x" "$T/vulkan.apex"
  mkdir -p "$T/x"
  fsck.erofs --extract="$T/x" "$T/vendor.img" >/dev/null 2>&1 || true
  cp "$T/x/apex/com.google.cf.vulkan.apex" "$T/vulkan.apex"
  rm -rf "$T/x"
fi
mkdir -p "$T/apex"
unzip -q -o "$T/vulkan.apex" apex_payload.img -d "$T/apex"
rm -f out/payload/cpu/vulkan.pastel.so
debugfs -R "dump /lib64/hw/vulkan.pastel.so $T/pastel.so" "$T/apex/apex_payload.img" >/dev/null 2>&1 || true
[ -f "$T/pastel.so" ] || { echo "vm-cpu-payload: vulkan.pastel.so not found in APEX"; exit 1; }
is_elf "$T/pastel.so" || { echo "vm-cpu-payload: vulkan.pastel.so is not an ELF"; exit 1; }
mv "$T/pastel.so" out/payload/cpu/vulkan.pastel.so

for f in libEGL_angle.so libGLESv2_angle.so vulkan.pastel.so; do
  is_elf "out/payload/cpu/$f" || { echo "vm-cpu-payload: bad $f"; exit 1; }
done
ls -lh out/payload/cpu
echo "vm-cpu-payload: done"
