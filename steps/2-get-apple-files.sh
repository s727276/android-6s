#!/bin/sh
# Fetch only the Apple files Sightless OS needs from public restore images:
# the 6s touch firmware (N71.mtprops), BlueTool (for the Bluetooth HCD
# firmware), the 4350 Wi-Fi firmware tree, and the j71tap kernelcache from
# an iPad restore image (for the A9 PowerVR GPU firmware).
set -e
cd "$(dirname "$0")/.."
. tools/env.sh
T=$(pwd)/tools
U=https://updates.cdn-apple.com/2025FallFCS/fullrestores/122-77510/5D4563BF-445C-4D8D-AF56-0BAC336265F3/iPhone_4.7_15.8.8_19H422_Restore.ipsw
IPAD=https://updates.cdn-apple.com/2024SpringFCS/fullrestores/062-47889/FBBD9227-79D6-4FAA-91B9-D20E087BE0E7/iPad_64bit_TouchID_ASTC_16.7.10_20H350_Restore.ipsw
# Keep what was already downloaded. Delete the apple folder to fetch again.
if [ -f apple/apple/n71-fwstart.z2fw ] && [ -n "$(find apple/firmware -type f 2>/dev/null | head -1)" ]; then
  echo "Apple files already downloaded, keeping them"
  echo "apple files done"
  exit 0
fi
rm -rf apple/ipsw apple/ipad apple/firmware
mkdir -p apple/ipsw apple/ipad apple/firmware apple/apple
cd apple/ipsw
ipsw extract --remote --files --ranged --pattern 'N71.mtprops' -o . "$U"
ipsw extract --remote --files --ranged --pattern '^/usr/sbin/BlueTool$' -o . "$U"
ipsw extract --remote --files --ranged --pattern '^/usr/share/firmware/wifi/C-4350__s-C[25]/' -o . "$U"
cd ../ipad
ipsw extract --remote --kernel --device j71tap -o . "$IPAD"
cd ../..
M=$(find apple/ipsw -name N71.mtprops | head -1)
[ -n "$M" ] || { echo "N71.mtprops was not found in the iPhone 6s iOS 15.8.8 files."; exit 1; }
python3 -c 'import hashlib,sys; h=hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest(); print(h, sys.argv[1]); sys.exit(h != sys.argv[2])' "$M" 5bfab65fc0c6f7070338f06f0ac9a0d9b889fad8dcb083aeaab4623f462d613b
python3 "$T/z2fw_n71.py" "$M" apple/apple/n71-fwstart.z2fw
python3 -c 'import hashlib,sys; h=hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest(); print(h, sys.argv[1]); sys.exit(h != sys.argv[2])' apple/apple/n71-fwstart.z2fw 9fa520e5581e1a278c384a3702fda98951df50de71f2cdd6e9b2b62a2c6e4965
ls -l apple/apple/n71-fwstart.z2fw
python3 "$T/get-firmware.py" --ipsw apple/ipsw --ipad apple/ipad --out apple/firmware
echo "apple files done"
