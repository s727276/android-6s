#!/bin/sh
# Makes a small text file of the last Android boot messages for sending in chat.
L=$(ls -dt "$HOME"/android-6s/logs/*-logs 2>/dev/null | head -1)
S="$L/storage"
O="$HOME/Downloads/n71-crash.txt"
K="$S/metadata/n71logs/kmsg.txt"
{
  echo "logs folder: $L"
  echo "files:"
  find "$S" -maxdepth 3 -type f 2>/dev/null | sed "s|$S/||" | sort
  echo
  echo "=== kmsg last lines"
  tail -c 30000 "$K" 2>/dev/null
  echo
  echo "=== kmsg pcie and wifi lines"
  grep -a -E "pcie|brcmfmac|pwrctrl|wlan|wifi|endpoint power" "$K" 2>/dev/null | tail -c 12000
  echo
  echo "=== state (metadata)"
  tail -20 "$S/metadata/n71logs/state.txt" 2>/dev/null
  echo
  echo "=== logcat errors (metadata)"
  grep -a -E "servicemanager|Fatal signal|FATAL EXCEPTION|SIGSEGV|SIGABRT|SIGBUS|Check failed|crash" "$S/metadata/n71logs/logcat.txt" 2>/dev/null | tail -c 8000
  echo
  echo "=== logcat errors (data)"
  grep -a -E "servicemanager|Fatal signal|FATAL EXCEPTION|SIGSEGV|SIGABRT|SIGBUS|Check failed|crash" "$S/data/n71/logcat.txt" 2>/dev/null | tail -c 8000
} > "$O"
wc -c "$O"
