#!/bin/sh
# Fetch the two accessibility APKs that are not in the Cuttlefish image:
#   n71talkback.apk  TalkBack 15.1 from F-Droid (Apache-2.0), arm64
#   n71espeak.apk    eSpeak NG text-to-speech engine from F-Droid (GPLv3)
# Both are pinned by SHA256 so a changed file stops the build.
set -e
cd "$(dirname "$0")/.." || exit 1
mkdir -p out/payload

sha() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

get() {
  name=$1; url=$2; want=$3
  f=out/payload/$name
  if [ -f "$f" ] && [ "$(sha "$f")" = "$want" ]; then
    echo "== $name already present"
    return 0
  fi
  echo "== downloading $name"
  curl -fL -sS -o "$f.part" "$url" || { rm -f "$f.part"; echo "get-accessibility: download failed for $name"; exit 1; }
  got=$(sha "$f.part")
  if [ "$got" != "$want" ]; then
    rm -f "$f.part"
    echo "get-accessibility: $name SHA256 mismatch: got $got, want $want"
    exit 1
  fi
  mv "$f.part" "$f"
}

get n71talkback.apk 'https://f-droid.org/repo/com.android.talkback_370044211.apk' \
  7c8f0a6351657a1ae097b32a876d640b8c4622653d8240f964fdf4a5ed585c53
get n71espeak.apk 'https://f-droid.org/repo/com.reecedunn.espeak_22.apk' \
  0a7822fec54d7f7ae759ffedc9afeaa77f809587b171fb2101998787821ec790
ls -lh out/payload/n71talkback.apk out/payload/n71espeak.apk
echo "accessibility APKs done"
