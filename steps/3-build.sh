#!/bin/sh
set -e
cd "$(dirname "$0")/.."
VM=${VM:-iphone6s-android}
. tools/env.sh
. tools/host.sh
vm_start
[ -f apple/apple/n71-fwstart.z2fw ] || { echo "Run sh steps/2-get-apple-files.sh first."; exit 1; }
sh tools/build-android.sh
# Save the kernel build output to a log file and still show it on screen.
vm_run sh tools/vm-build.sh 2>&1 | tee out/kernel-build.log
[ -f out/Image.gz ] || { echo "kernel build failed; see out/kernel-build.log"; exit 1; }
[ -d m1n1 ] || git clone https://github.com/OrchardLinux/m1n1.git m1n1
cd m1n1
P=77d828dadeab3c5083a83fa0f70a5bdb02e663ea
git cat-file -e $P^{commit} 2>/dev/null || git fetch -q origin $P
git checkout -q -f $P
git submodule update --init
git reset -q --hard
git clean -fdq
git apply ../boot/m1n1.patch
make -j$(host_ncpu) CHAINLOADING=1 USE_CLANG=1 ARCH=aarch64-none-elf TOOLCHAIN=$LLVM LLDDIR=$LLD build/m1n1-idevice.macho build/monitor-stub.macho
cp build/m1n1-idevice.macho build/monitor-stub.macho ../out/
cd ..
ls -l out/Image.gz out/s8000-n71.dtb out/s8003-n71m.dtb out/m1n1-idevice.macho out/monitor-stub.macho
echo "build done"
