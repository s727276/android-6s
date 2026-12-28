#!/bin/sh
set -e
cd "$(dirname "$0")" || exit 1
. tools/env.sh
command -v limactl >/dev/null 2>&1 && command -v ipsw >/dev/null 2>&1 || {
  echo "Run sh steps/1-setup-mac.sh first."
  exit 1
}
sh steps/2-get-apple-files.sh
sh steps/3-build.sh
sh steps/4-get-android.sh
