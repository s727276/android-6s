#!/bin/sh
set -e
cd "$(dirname "$0")/.."
VM=${VM:-iphone6s-android}
. tools/env.sh
if [ "$PM" = brew ]; then
  brew install lima git python3 make libirecovery llvm@22 lld@22 llvm libclc spirv-tools spirv-llvm-translator pkg-config glslang rustup blacktop/tap/ipsw meson ninja bison
  [ "$(uname -m)" = arm64 ] || brew install qemu
  rustup default stable
elif [ "$PM" = port ]; then
  V=
  for v in 22 21 20 19 18; do
    if port -q info clang-$v >/dev/null 2>&1 && port -q info lld-$v >/dev/null 2>&1; then V=$v; break; fi
  done
  [ -n "$V" ] || { echo "no clang in MacPorts"; exit 1; }
  sudo port -N install lima libirecovery gmake clang-$V lld-$V meson ninja bison pkgconfig glslang
  [ "$(uname -m)" = arm64 ] || sudo port -N install qemu
  [ -x "$HOME/.cargo/bin/rustup" ] || curl -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path --default-toolchain stable
  if ! command -v ipsw >/dev/null 2>&1; then
    mkdir -p bin
    curl -L https://github.com/blacktop/ipsw/releases/download/v3.1.752/ipsw_3.1.752_macOS_universal.tar.gz | tar xz -C bin ipsw
  fi
  . tools/env.sh
else
  echo "install Homebrew or MacPorts first"
  exit 1
fi
# m1n1 embeds Rust crates for the bare-metal AArch64 target.
rustup target add aarch64-unknown-none-softfloat
mkdir -p out apple
sed "s|PROJECT|$(pwd)|" tools/lima.yaml > out/lima.yaml
[ -d remote_boot ] || git clone https://github.com/HoolockLinux/remote_boot
git -C remote_boot -c url.https://github.com/.insteadOf=git@github.com: submodule update --init --recursive
(cd remote_boot && ./remoteboot.sh build && ./remoteboot.sh firmware)
if ! limactl list -q | grep -qx "$VM"; then
  limactl create --name="$VM" --tty=false --cpus=$(sysctl -n hw.ncpu) --memory=$(( $(sysctl -n hw.memsize) / 2147483648 )) out/lima.yaml
fi
limactl start "$VM"
limactl shell "$VM" sudo apt-get update
limactl shell "$VM" sudo DEBIAN_FRONTEND=noninteractive apt-get install -y build-essential clang lld llvm flex bison bc libssl-dev libelf-dev cpio lz4 mkbootimg erofs-utils e2fsprogs file git python3 curl unzip
echo "setup done"
