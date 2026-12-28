#!/bin/sh
# Build the Sightless OS graphics userspace (Orchard Mesa PowerVR Vulkan +
# zink) and the native programs for aarch64 Android, into out/payload.
# Runs on the Mac (or on Linux) before step 3's kernel build.
#
# Requirements: meson, ninja, pkg-config, glslangValidator, python3 with the
# mako, PyYAML and packaging modules (put in .cache/mesa-py here if missing),
# the NDK r30 (fetched here if missing), and for the Mesa host compiler
# tools: LLVM headers/llvm-config, libclc, spirv-llvm-translator and
# spirv-tools with their pkg-config files.
set -e
cd "$(dirname "$0")/.." || exit 1
ROOT=$(pwd)
. tools/env.sh

die() { echo "build-android: $*" >&2; exit 1; }
say() { echo "== $*"; }

# ---- preflight: name every missing tool before the long build starts ------
MISSING=
need() { command -v "$1" >/dev/null 2>&1 || MISSING="$MISSING $1"; }
for t in meson ninja pkg-config git python3 curl glslangValidator make cc c++; do
  need "$t"
done
command -v sha256sum >/dev/null 2>&1 || command -v shasum >/dev/null 2>&1 || MISSING="$MISSING sha256sum"
# clang and lld for the m1n1 build (env.sh sets LLVM and LLD on macOS)
if [ -n "$LLVM" ]; then
  [ -x "$LLVM/clang" ] || MISSING="$MISSING clang"
else
  need clang
fi
if [ -n "$LLD" ]; then
  [ -x "$LLD/ld.lld" ] || MISSING="$MISSING lld"
else
  need ld.lld
fi
[ -z "$MISSING" ] || die "missing:$MISSING (run sh steps/1-setup-mac.sh)"

# ---- preflight: Python modules for Mesa (mako, PyYAML, packaging) ----------
# Mesa's meson.build accepts a Python only if it can import these modules.
# Homebrew Python is externally managed, so make a small venv under .cache
# and put it first on PATH for Meson. This needs no system Python change.
py_missing() { # print the modules $1 cannot import (empty if all are there)
  out=
  for m in mako yaml packaging; do
    "$1" -c "import $m" >/dev/null 2>&1 || out="$out $m"
  done
  echo "$out"
}
PYV=$ROOT/.cache/mesa-py
PY3=$(command -v python3 2>/dev/null || true)
[ -n "$PY3" ] || die "missing: python3 (run sh steps/1-setup-mac.sh)"
if [ -x "$PYV/bin/python3" ] && [ -z "$(py_missing "$PYV/bin/python3")" ]; then
  PATH=$PYV/bin:$PATH
elif [ -n "$(py_missing "$PY3")" ]; then
  say "setting up Python modules for Mesa (mako, PyYAML, packaging)"
  rm -rf "$PYV"
  mkdir -p "$ROOT/.cache"
  "$PY3" -m venv "$PYV" >/dev/null 2>&1 || true
  if [ -x "$PYV/bin/python3" ]; then
    "$PYV/bin/python3" -m pip install -q --disable-pip-version-check mako pyyaml packaging >/dev/null 2>&1 || true
  fi
  if [ -x "$PYV/bin/python3" ] && [ -z "$(py_missing "$PYV/bin/python3")" ]; then
    PATH=$PYV/bin:$PATH
  else
    rm -rf "$PYV"
    "$PY3" -m pip install -q --disable-pip-version-check --user --break-system-packages mako pyyaml packaging >/dev/null 2>&1 || true
    if [ -n "$(py_missing "$PY3")" ]; then
      die "python3 $PY3 cannot import:$(py_missing "$PY3") (run: $PY3 -m pip install --user --break-system-packages mako pyyaml packaging)"
    fi
  fi
fi

# ---- host compiler tools dependencies --------------------------------------
if command -v brew >/dev/null 2>&1; then
  B=$(brew --prefix)
  LLVM_PREFIX=$(brew --prefix llvm 2>/dev/null || true)
  [ -n "$LLVM_PREFIX" ] || LLVM_PREFIX=$(brew --prefix llvm@22 2>/dev/null || true)
  [ -x "$LLVM_PREFIX/bin/llvm-config" ] || die "llvm is missing (brew install llvm libclc spirv-tools spirv-llvm-translator)"
  LLVM_CONFIG=$LLVM_PREFIX/bin/llvm-config
  HOST_PATH=$LLVM_PREFIX/bin:$PATH
  HOST_PKG=$B/opt/spirv-tools/lib/pkgconfig:$B/opt/spirv-llvm-translator/lib/pkgconfig:$B/opt/libclc/share/pkgconfig:$B/lib/pkgconfig:$B/share/pkgconfig
  if [ -d "$LLVM_PREFIX/lib/pkgconfig" ]; then HOST_PKG=$HOST_PKG:$LLVM_PREFIX/lib/pkgconfig; fi
  for d in "$B/share/pkgconfig" /usr/local/share/pkgconfig; do
    [ -d "$d" ] && HOST_PKG=$HOST_PKG:$d
  done
  export HOST_PKG
else
  LLVM_CONFIG=$(command -v llvm-config 2>/dev/null || true)
  if [ -z "$LLVM_CONFIG" ]; then
    LLVM_CONFIG=$(ls /usr/bin/llvm-config-* 2>/dev/null | sort -V | tail -1 || true)
  fi
  [ -n "$LLVM_CONFIG" ] || die "llvm-config not found (install llvm-dev)"
  HOST_PATH=$PATH
  HOST_PKG=${PKG_CONFIG_PATH:-}
  export HOST_PKG
fi
HOST_PATH=$ROOT/.cache/mesa-host/bin:$HOST_PATH

# Print which pkg-config modules the Mesa host tools need are missing.
for m in libclc spirv-tools LLVMSPIRVLib; do
  if ! PKG_CONFIG_PATH=$HOST_PKG pkg-config --exists "$m" 2>/dev/null; then
    case "$m" in
      LLVMSPIRVLib) pn=spirv-llvm-translator ;;
      *) pn=$m ;;
    esac
    die "pkg-config module $m is missing (install $pn; brew: brew install libclc spirv-tools spirv-llvm-translator)"
  fi
done

# ---- NDK r30 ---------------------------------------------------------------
NDK=${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-$HOME/android-ndk-r30}}
find_toolchain() {
  for d in "$NDK"/toolchains/llvm/prebuilt/*; do
    [ -x "$d/bin/clang" ] && [ -d "$d/sysroot" ] && { echo "$d"; return 0; }
  done
  return 1
}
if ! TC=$(find_toolchain); then
  say "downloading Android NDK r30"
  mkdir -p "$ROOT/.cache"
  case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)
      Z="$ROOT/.cache/android-ndk-r30-linux.zip"
      if [ ! -f "$Z" ]; then
        curl -fL -o "$Z.part" https://dl.google.com/android/repository/android-ndk-r30-linux.zip
        echo "753611f410d002cfcd3f3dc2ef49aad532089d3180b436c060a90bf0fcb64df2  $Z.part" | shasum -a 256 -c - >/dev/null
        mv "$Z.part" "$Z"
      fi
      rm -rf "$HOME/android-ndk-r30"
      unzip -q "$Z" -d "$HOME"
      ;;
    Darwin-*)
      D="$ROOT/.cache/android-ndk-r30-darwin.dmg"
      if [ ! -f "$D" ]; then
        curl -fL -o "$D.part" https://dl.google.com/android/repository/android-ndk-r30-darwin.dmg
        echo "48591224b6657f46eebbc9d95d4af09bbed8d107  $D.part" | shasum -a 1 -c - >/dev/null
        mv "$D.part" "$D"
      fi
      M=$(mktemp -d)
      if diskutil image attach --help 2>&1 | grep -q 'USAGE: diskutil image attach'; then
        diskutil image attach --mountOptions nobrowse --readOnly --mountPoint "$M" "$D" >/dev/null
        DET="diskutil eject"
      else
        hdiutil attach -nobrowse -readonly -mountpoint "$M" "$D" >/dev/null
        DET="hdiutil detach"
      fi
      C=$(find "$M" -path '*/toolchains/llvm/prebuilt/*/bin/clang' | head -1)
      if [ -z "$C" ]; then
        echo "build-android: no NDK clang found under $M. Found:" >&2
        find "$M" -maxdepth 6 -print >&2
        $DET "$M" >/dev/null 2>&1 || true
        die "NDK r30 dmg has no toolchain"
      fi
      R=${C%/toolchains/llvm/prebuilt/*/bin/clang}
      T=${C%/bin/clang}
      if [ ! -d "$R/toolchains" ] || [ ! -d "$T/sysroot" ]; then
        echo "build-android: incomplete NDK at $R (clang: $C). Found under $M:" >&2
        find "$M" -maxdepth 6 -print >&2
        $DET "$M" >/dev/null 2>&1 || true
        die "NDK r30 dmg has no toolchain"
      fi
      rm -rf "$HOME/android-ndk-r30"
      say "copying NDK from $R"
      cp -R "$R" "$HOME/android-ndk-r30"
      chmod +x "$HOME/android-ndk-r30"/toolchains/llvm/prebuilt/*/bin/clang 2>/dev/null || true
      CP=${C#"$R"/}
      if [ ! -x "$HOME/android-ndk-r30/$CP" ]; then
        echo "build-android: copied NDK has no clang at $HOME/android-ndk-r30/$CP. Found under $M:" >&2
        find "$M" -maxdepth 6 -print >&2
        $DET "$M" >/dev/null 2>&1 || true
        die "NDK r30 did not unpack to $HOME/android-ndk-r30"
      fi
      $DET "$M" >/dev/null 2>&1 || true
      rmdir "$M" 2>/dev/null || true
      ;;
    *) die "no NDK r30 download for $(uname -s)-$(uname -m)" ;;
  esac
  TC=$(find_toolchain) || die "NDK r30 did not unpack to $NDK"
fi
HOST=$(basename "$TC")
API=
for d in "$TC"/bin/aarch64-linux-android*-clang; do
  [ -x "$d" ] || continue
  v=$(basename "$d" | sed 's/^aarch64-linux-android\([0-9]*\)-clang$/\1/')
  case "$v" in ''|*[!0-9]*) continue ;; esac
  if [ "$v" -ge 35 ]; then API=$v; fi   # sorted by shell glob, keep highest
done
[ -n "$API" ] || die "NDK r30 at $NDK has no aarch64 API >= 35 clang"
CC=$TC/bin/aarch64-linux-android$API-clang
STRIP=$TC/bin/llvm-strip
[ -x "$CC" ] || die "missing $CC"
say "NDK $NDK ($HOST), API $API"

mkdir -p out/payload/gpu out/payload/bin

# ---- Mesa source -----------------------------------------------------------
MESA=${MESA_SRC:-$ROOT/.cache/mesa}
if [ ! -d "$MESA/.git" ]; then
  say "cloning OrchardLinux/mesa"
  mkdir -p "$(dirname "$MESA")"
  git clone -q https://github.com/OrchardLinux/mesa.git "$MESA"
fi
# Keep the patched Mesa source unless the patch set changed. Delete
# .cache/mesa-patches.sha (or .cache/mesa) to patch it again from scratch.
if command -v sha256sum >/dev/null 2>&1; then SHASH=sha256sum; else SHASH="shasum -a 256"; fi
MSTAMP=$ROOT/.cache/mesa-patches.sha
PATCHSUM=$(cat "$ROOT"/gpu/mesa/*.patch 2>/dev/null | $SHASH | cut -d' ' -f1)
if [ "$(cat "$MSTAMP" 2>/dev/null)" = "$PATCHSUM" ] && \
   [ "$(git -C "$MESA" rev-parse HEAD 2>/dev/null)" = 73b2de939592cc5ed0b6a051616df2cec567cb20 ]; then
  say "Mesa source already patched, keeping it"
else
  git -C "$MESA" fetch -q origin tag v27.0.0.15 2>/dev/null || true
  git -C "$MESA" checkout -q -f 73b2de939592cc5ed0b6a051616df2cec567cb20 2>/dev/null || \
    git -C "$MESA" checkout -q -f v27.0.0.15
  [ "$(git -C "$MESA" rev-parse HEAD)" = 73b2de939592cc5ed0b6a051616df2cec567cb20 ] || \
    die "Mesa is not at OrchardLinux/mesa v27.0.0.15 (73b2de9)"
  git -C "$MESA" reset -q --hard
  git -C "$MESA" clean -fdq
  for p in "$ROOT"/gpu/mesa/*.patch; do
    [ -f "$p" ] || continue
    git -C "$MESA" apply "$p"
  done
  echo "$PATCHSUM" > "$MSTAMP"
fi

# ---- host Mesa compiler tools ----------------------------------------------
HB=$ROOT/.cache/mesa-build-host
HP=$ROOT/.cache/mesa-host
say "Mesa host compiler tools (mesa_clc, vtn_bindgen2, pco_clc, pdsc_precomp)"
if [ -f "$HB/build.ninja" ] && [ -x "$HP/bin/mesa_clc" ] && [ -x "$HP/bin/vtn_bindgen2" ] && \
   [ -x "$HP/bin/pco_clc" ] && [ -x "$HP/bin/pdsc_precomp" ]; then
  say "Mesa host tools already built, keeping them"
else
  rm -rf "$HB" "$HP"
  cat > "$ROOT/out/mesa-native.ini" <<EOF
[binaries]
llvm-config = '$LLVM_CONFIG'
EOF
  # Newer clang (LLVM 23, NDK r30) makes a const mismatch in the PowerVR
  # texel-buffer header an error. Keep that warning non-fatal on both builds.
  QW=-Wno-error=incompatible-pointer-types-discards-qualifiers
  HCA=
  case "$(cc --version 2>/dev/null || true)" in *clang*) HCA="-Dc_args=$QW" ;; esac
  PATH=$HOST_PATH PKG_CONFIG_PATH=$HOST_PKG meson setup "$HB" "$MESA" \
    --native-file "$ROOT/out/mesa-native.ini" --prefix="$HP" -Dlibdir=lib \
    -Dplatforms= -Dgallium-drivers= -Dvulkan-drivers= -Dllvm=enabled \
    -Dmesa-clc=enabled -Dinstall-mesa-clc=true -Dtools=imagination \
    -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true \
    -Dbuildtype=release -Dstrip=true -Dglx=disabled -Degl=disabled \
    -Dgbm=disabled -Dopengl=false -Dgles1=disabled -Dgles2=disabled \
    -Dvideo-codecs= $HCA
  PATH=$HOST_PATH PKG_CONFIG_PATH=$HOST_PKG ninja -C "$HB" -j "$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" install
fi
for t in mesa_clc vtn_bindgen2 pco_clc pdsc_precomp; do
  [ -x "$HP/bin/$t" ] || die "Mesa host tool $t was not built"
done

# ---- Android cross build ---------------------------------------------------
say "Mesa Android cross build (PowerVR Vulkan + zink)"
CROSS=$ROOT/out/mesa-android.cross
# Mesa links with c_ld and cpp_ld. The NDK bin/lld is the generic driver and
# fails this link; use the ELF driver bin/ld.lld. If ld.lld is absent, keep
# lld and tell clang -fuse-ld=lld.
if [ -x "$TC/bin/ld.lld" ]; then
  XLD="tc + '/bin/ld.lld'"
  XLDF=
else
  say "no $TC/bin/ld.lld; falling back to -fuse-ld=lld"
  [ -x "$TC/bin/lld" ] || die "NDK toolchain has no $TC/bin/ld.lld or $TC/bin/lld"
  XLD="tc + '/bin/lld'"
  XLDF=", '-fuse-ld=lld'"
fi
for t in clang clang++ llvm-ar llvm-strip; do
  if [ ! -x "$TC/bin/$t" ]; then
    ls "$TC/bin" >&2
    die "NDK toolchain has no $t in $TC/bin"
  fi
done
cat > "$CROSS" <<EOF
[constants]
tc = '$TC'
sysroot = tc + '/sysroot'
common = ['--target=aarch64-linux-android$API', '--sysroot=' + sysroot]

[binaries]
ar = tc + '/bin/llvm-ar'
c = [tc + '/bin/clang'] + common + ['-Wno-error=incompatible-pointer-types-discards-qualifiers'$XLDF]
cpp = [tc + '/bin/clang++'] + common + ['-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables', '--start-no-unused-arguments', '-static-libstdc++', '--end-no-unused-arguments'$XLDF]
c_ld = $XLD
cpp_ld = $XLD
strip = tc + '/bin/llvm-strip'
pkg-config = ['env', 'PKG_CONFIG_LIBDIR=/nonexistent', 'pkg-config']

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8'
endian = 'little'
EOF
AB=$ROOT/.cache/mesa-build-android
AS=$ROOT/.cache/mesa-stage
# Keep the configured build directory so finished objects are not rebuilt.
# Delete .cache/mesa-build-android to configure it again from scratch.
if [ -f "$AB/build.ninja" ] && [ -f "$AB/.drm-include" ]; then
  say "Mesa Android build already configured, keeping it"
else
  rm -rf "$AB" "$AS"
  PATH="$HP/bin:$HOST_PATH" meson setup "$AB" "$MESA" \
    --cross-file "$CROSS" --prefix=/vendor --libdir=lib64 \
    -Dplatforms=android -Dplatform-sdk-version=37 -Dandroid-stub=true \
    -Dllvm=disabled -Dmesa-clc=system -Dprecomp-compiler=system \
    -Dgallium-drivers=zink -Dvulkan-drivers=imagination -Degl=enabled \
    -Dgles2=enabled -Dgbm=enabled -Dallow-fallback-for=libdrm \
    -Dbuildtype=release -Dstrip=true -Dglvnd=disabled -Dgles1=disabled \
    -Dopengl=true -Dglx=disabled -Dvideo-codecs= -Dgallium-va=disabled \
    -Dimagination-srv=false -Dandroid-libbacktrace=disabled \
    -Dandroid-libperfetto=disabled
  # The imagination targets do not get the libdrm subproject include path.
  # Find xf86drm.h in the libdrm subproject (build or source tree), or on the host.
  LD=
  for base in "$AB/subprojects" "$MESA/subprojects"; do
    [ -d "$base" ] || continue
    H=$(find "$base" -type f -name xf86drm.h -path '*/include/drm/*' 2>/dev/null | head -1)
    if [ -n "$H" ]; then LD=$(cd "$(dirname "$H")" && pwd); break; fi
  done
  if [ -z "$LD" ]; then
    for d in $(PKG_CONFIG_PATH=$HOST_PKG pkg-config --cflags-only-I libdrm 2>/dev/null | sed 's/-I//g'); do
      if [ -f "$d/xf86drm.h" ]; then LD=$d; break; fi
    done
  fi
  if [ -n "$LD" ] && [ -f "$LD/xf86drm.h" ]; then
    say "libdrm headers for the imagination Vulkan driver: $LD"
    PATH="$HP/bin:$HOST_PATH" meson configure "$AB" \
      -Dc_args="-I$LD" -Dcpp_args="-I$LD" || die "meson configure failed"
    touch "$AB/.drm-include"
  else
    say "xf86drm.h not found under $AB/subprojects or $MESA/subprojects; skip the libdrm include flags"
  fi
fi
# libdrm's man pages may fail (no docutils); keep going, then require our libs.
if ! PATH="$HP/bin:$HOST_PATH" ninja -C "$AB" -k 0 -j "$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)" > "$ROOT/out/mesa-build.log" 2>&1; then
  echo "build-android: ninja exited nonzero; see out/mesa-build.log (continuing if all four libraries exist)"
fi
DESTDIR="$AS" PATH="$HP/bin:$HOST_PATH" meson install -C "$AB" --no-rebuild --skip-subprojects >/dev/null 2>&1 || true

pick() {
  # copy the first existing library matching the names, from stage or build
  for base in "$AS" "$AB"; do
    for pat in "$@"; do
      f=$(find "$base" -type f -name "$pat" 2>/dev/null | head -1)
      if [ -n "$f" ]; then echo "$f"; return 0; fi
    done
  done
  return 1
}
missing_mesa() { tail -80 "$ROOT/out/mesa-build.log" >&2 2>/dev/null || true; die "$*"; }
E=$(pick 'libEGL.so' 'libEGL.so.*') || missing_mesa "Mesa libEGL did not build"
G=$(pick 'libGLESv2.so' 'libGLESv2.so.*') || missing_mesa "Mesa libGLESv2 did not build"
D=$(pick 'libgallium_dri.so') || missing_mesa "Mesa libgallium_dri did not build"
V=$(pick 'libvulkan_powervr_mesa.so') || missing_mesa "Mesa PowerVR Vulkan did not build"
cp "$E" out/payload/gpu/libEGL_mesa.so
cp "$G" out/payload/gpu/libGLESv2_mesa.so
cp "$D" out/payload/gpu/libgallium_dri.so
cp "$V" out/payload/gpu/vulkan.powervr.so
# Make sure the files are Android aarch64 ELF.
for f in out/payload/gpu/*.so; do
  file "$f" | grep -q 'ARM aarch64' || die "$f is not an aarch64 ELF"
done
ls -lh out/payload/gpu

# ---- native programs -------------------------------------------------------
say "native programs"
CFLAGS="-O2 -Wall -Wextra -fPIE -pie"
$CC --target=aarch64-linux-android$API $CFLAGS android/native/n71keys.c -o out/payload/bin/n71keys
$CC --target=aarch64-linux-android$API $CFLAGS android/native/n71bt.c -o out/payload/bin/n71bt
$CC --target=aarch64-linux-android$API $CFLAGS android/native/n71gpu-test.c -o out/payload/bin/n71gpu-test -lEGL -lGLESv2 -lvulkan -lm
for f in out/payload/bin/n71keys out/payload/bin/n71bt out/payload/bin/n71gpu-test; do
  $STRIP --strip-unneeded "$f"
  chmod 0755 "$f"
done
[ -f android/n71gpu-test/n71gpu-test.apk ] || die "android/n71gpu-test/n71gpu-test.apk is missing"
cp android/n71gpu-test/n71gpu-test.apk out/payload/n71gpu-test.apk
[ -f android/n71bootcue/n71bootcue.apk ] || die "android/n71bootcue/n71bootcue.apk is missing"
cp android/n71bootcue/n71bootcue.apk out/payload/n71bootcue.apk
# TalkBack and eSpeak are not in the Cuttlefish image; fetch and verify them.
sh tools/get-accessibility.sh
ls -lh out/payload/bin out/payload/n71*.apk
say "android payload done"
