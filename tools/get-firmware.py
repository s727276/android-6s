#!/usr/bin/env python3
"""Build the n71 firmware tree for the Android 6s from Apple restore files.

    python3 tools/get-firmware.py --ipsw apple/ipsw --ipad apple/ipad --out apple/firmware

Reads kernel/firmware.json for the expected destinations and SHA256 values,
checks each output against them, and writes only what this milestone needs:

  apple/gfx-s8003.bin         A9 PowerVR firmware (AGXFirmwareKextG5P __const)
  brcm/BCM.apple,n71-USI.hcd  Bluetooth firmware, USI board
  brcm/BCM.apple,n71-MUR.hcd  Bluetooth firmware, MUR board
  brcm/BCM.apple,n71.hcd      copy of USI for kernels that ask without a board
  brcm/brcmfmac4350...        Broadcom Wi-Fi firmware for s-C2 and s-C5

The touch firmware is built by z2fw_n71.py. Exits nonzero on a missing input or
a SHA256 mismatch.
"""
import argparse
import hashlib
import json
import os
import re
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MANIFEST = os.path.join(ROOT, "kernel", "firmware.json")


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def find_one(base, pred):
    hits = []
    for root, _, files in os.walk(base):
        for name in files:
            p = os.path.join(root, name)
            if pred(p, name):
                hits.append(p)
    if len(hits) != 1:
        sys.exit("expected one file in %s, found %d: %s" % (base, len(hits), hits))
    return hits[0]


def parse_macho(d, off):
    magic, _, _, _, ncmds, _, _, _ = struct.unpack_from("<IiiIIIII", d, off)
    if magic != 0xFEEDFACF:
        return None
    segs, sects, entries = [], [], []
    p = off + 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", d, p)
        if cmd == 0x19:  # LC_SEGMENT_64
            name = d[p + 8:p + 24].split(b"\0")[0].decode()
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", d, p + 24)
            nsects = struct.unpack_from("<I", d, p + 64)[0]
            segs.append((name, vmaddr, vmsize, fileoff, filesize))
            for i in range(nsects):
                s = p + 72 + i * 80
                sn = d[s:s + 16].split(b"\0")[0].decode()
                sg = d[s + 16:s + 32].split(b"\0")[0].decode()
                addr, sz = struct.unpack_from("<QQ", d, s + 32)
                sects.append((sg, sn, addr, sz))
        elif cmd == 0x80000035:  # LC_FILESET_ENTRY
            vmaddr, fileoff = struct.unpack_from("<QQ", d, p + 8)
            eid = d[p + 24:p + 24 + size - 24].split(b"\0")[0].decode()
            entries.append((eid, vmaddr, fileoff))
        p += size
    return segs, sects, entries


def gfx_from_kernelcache(path):
    d = open(path, "rb").read()
    top = parse_macho(d, 0)
    if top is None:
        sys.exit("%s: not a 64-bit Mach-O kernelcache" % path)
    segs, sects, entries = top

    def read_vm(addr, size):
        for name, vm, vms, fo, fs in segs:
            if vm <= addr and addr + size <= vm + fs:
                return d[fo + addr - vm:fo + addr - vm + size]
        sys.exit("unmapped kernelcache address %#x" % addr)

    load = None
    # iOS 16 prelinked kernelcache (MH_EXECUTE): kexts described in
    # __PRELINK_INFO,__info by a plist-like XML. __TEXT,__const is the firmware.
    if not entries:
        info = [s for s in sects if s[0] == "__PRELINK_INFO" and s[1] == "__info"]
        if not info:
            sys.exit("%s: no __PRELINK_INFO,__info and no fileset entries" % path)
        raw = read_vm(info[0][2], info[0][3]).decode("latin1")
        for name in ("AGXFirmwareKextG5P", "com.apple.AGXFirmwareKextG5P"):
            idx = raw.find("<string>%s</string>" % name)
            if idx >= 0:
                a = raw.rfind("<dict>", 0, idx)
                b = raw.find("</dict>", idx)
                m = re.search(r"_PrelinkExecutableLoadAddr</key>\s*<integer[^>]*>([^<]+)<",
                              raw[a:b])
                if m:
                    load = int(m.group(1), 0)
                    break
    # iOS 16/17 fileset kernelcache (MH_FILESET): LC_FILESET_ENTRY with the id.
    if load is None:
        for eid, vmaddr, fileoff in entries:
            if eid in ("com.apple.AGXFirmwareKextG5P", "AGXFirmwareKextG5P"):
                load = vmaddr
                break
    if load is None:
        sys.exit("%s: AGXFirmwareKextG5P not found" % path)

    kext = None
    for name, vm, vms, fo, fs in segs:
        if vm <= load < vm + fs:
            kext = parse_macho(d, fo + load - vm)
            break
    if kext is None:
        for eid, vmaddr, fileoff in entries:
            if vmaddr == load:
                kext = parse_macho(d, fileoff)
                break
    if kext is None:
        sys.exit("%s: kext at %#x is not a Mach-O" % (path, load))
    for sg, sn, addr, sz in kext[1]:
        if sg == "__TEXT" and sn == "__const":
            return read_vm(addr, sz)
    sys.exit("%s: AGXFirmwareKextG5P has no __TEXT,__const" % path)


def hcd_stream(d, start):
    """End of one HCD command stream: Write RAM (0xfc4c) / Launch RAM (0xfc4e)."""
    end = start
    while end + 3 <= len(d):
        op = d[end] | (d[end + 1] << 8)
        ln = d[end + 2]
        if op not in (0xFC4C, 0xFC4E) or end + 3 + ln > len(d):
            break
        if end != start and d[end + 7:end + 15] == b"BRCMcfgS":
            break
        end += 3 + ln
        if op == 0xFC4E:
            break
    return end


def hcd_from_bluetool(path, wanted):
    d = open(path, "rb").read()
    out = {}
    off = 0
    needle = b"\x4c\xfc"
    while True:
        i = d.find(needle, off)
        if i < 0:
            break
        e = hcd_stream(d, i)
        if e == i:
            off = i + 1
            continue
        s = d[i:e]
        h = sha256(s)
        if h in wanted:
            out[h] = s
        off = e
    missing = [h for h in wanted if h not in out]
    if missing:
        sys.exit("%s: HCD stream(s) not found: %s" % (path, ", ".join(missing)))
    return out


def wifi_source(base, inp):
    # The manifest names the iPhone 6s rootfs inputs s-C2_/s-C5_; the 6s IPSW
    # files sit under usr/share/firmware/wifi/C-4350__s-C2/ and __s-C5/.
    m = re.match(r"s-(C[25])_(.+)$", inp)
    if not m:
        sys.exit("unexpected Wi-Fi input name: %s" % inp)
    return find_one(base, lambda p, n: n == m.group(2) and
                    os.path.basename(os.path.dirname(p)) == "C-4350__s-" + m.group(1))


def put(out, dest, data, want):
    h = sha256(data)
    if h != want:
        sys.exit("%s: SHA256 %s, expected %s" % (dest, h, want))
    p = os.path.join(out, dest)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    open(p, "wb").write(data)
    print("%s  %s (%d bytes)" % (h, dest, len(data)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ipsw", default=os.path.join(ROOT, "apple", "ipsw"))
    ap.add_argument("--ipad", default=os.path.join(ROOT, "apple", "ipad"))
    ap.add_argument("--out", default=os.path.join(ROOT, "apple", "firmware"))
    a = ap.parse_args()
    j = json.load(open(MANIFEST))

    kc = find_one(a.ipad, lambda p, n: n.startswith("kernelcache"))
    bt = find_one(a.ipsw, lambda p, n: n == "BlueTool")
    print("kernelcache:", kc)
    print("BlueTool:", bt)

    put(a.out, "apple/gfx-s8003.bin", gfx_from_kernelcache(kc),
        "33ae20cbbe2498e4f119ba4e9a55467e4e0192d4c86d5bf1903adce63ffa5dca")

    hcds = {}
    for x in j["outputs"]:
        if x["destination"].endswith(".hcd") and x["steps"][0]["step"].startswith("bluetool-hcd"):
            hcds[x["destination"]] = x["sha256"]
    if len(hcds) != 2:
        sys.exit("firmware.json: expected two Bluetooth HCD outputs, found %d" % len(hcds))
    streams = hcd_from_bluetool(bt, set(hcds.values()))
    usi = None
    for dest, h in hcds.items():
        data = streams[h]
        put(a.out, dest[len("lib/firmware/"):], data, h)
        if dest.endswith("-USI.hcd"):
            usi = data
    if usi is None:
        sys.exit("firmware.json: no USI HCD output")
    # btbcm asks for brcm/BCM.apple,n71.hcd when the DT has no board variant.
    put(a.out, "brcm/BCM.apple,n71.hcd", usi, sha256(usi))

    n = 0
    for x in j["outputs"]:
        st = x["steps"][0]
        if not (x["destination"].startswith("lib/firmware/brcm/brcmfmac4350") and
                st["step"] == "copy@1"):
            continue
        src = wifi_source(a.ipsw, st["input"])
        put(a.out, x["destination"][len("lib/firmware/"):], open(src, "rb").read(), x["sha256"])
        n += 1
    if n != 34:
        sys.exit("firmware.json: expected 34 Wi-Fi outputs, found %d" % n)
    print("firmware done: %d files" % (len(hcds) + 2 + n))


if __name__ == "__main__":
    main()
