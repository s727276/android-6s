#!/bin/sh
# Fix two kernel build errors in the Orchard kernel tree, in the VM.
# 1. brcmfmac pcie.c calls brcmf_info with no bus in the debug macro.
# 2. netfilter xt_ecn.c uses XT_DSCP_MASK, which its header does not define.
set -e
K=${IA_BUILD:-$HOME}/linux
[ -d "$K" ] || { echo "kernel tree not found at $K"; exit 1; }
F=$K/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c
sed -i 's/brcmf_info(/brcmf_err(bus, /g' "$F"
E=$K/net/netfilter/xt_ecn.c
grep -q "ifndef XT_DSCP_MASK" "$E" || sed -i 's|^#include <linux/netfilter/xt_ecn.h>|#include <linux/netfilter/xt_ecn.h>\n#ifndef XT_DSCP_MASK\n#define XT_DSCP_MASK 0xfc\n#endif|' "$E"
echo "kernel fixes applied"
