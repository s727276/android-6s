#!/usr/bin/env python3
"""Build the iPhone 6s / 6s Plus touch firmware from Apple's N71.mtprops.

    python3 tools/z2fw_n71.py N71.mtprops OUT.z2fw

This is the Orchard `z2fw-from-z2-packet@3` recipe for the N71 N1 touch
controller, profile C1F5B,1. The output has no per-unit data: the calibration
records name the device-tree properties that m1n1 fills from the ADT at boot.
The expected SHA256 is 9fa520e5581e1a278c384a3702fda98951df50de71f2cdd6e9b2b62a2c6e4965.
"""
import hashlib
import plistlib
import struct
import sys

MAGIC = 0x5746325A
SEND = 1
CONFIG = 4
CALIBRATION = 6
HBPP = 0x103
PACKET_PREFIX = b"\x18\xe1\x30\x01"

PROVIDERS = [
    "multi-touch-calibration",
    "orb-gap-cal",
    "orb-force-cal",
    "shape-dynamic-accel-cal",
    "multitouch-to-display-offset",
    "firefly-calibration",
    "pressure-effect-correction",
    "firefly-p100-calibration",
    "ext-multi-touch-calibration",
    "prox-calibration",
    "pbr-calibration",
    "kona-2h-calibration",
    "ttw-touch-calibration",
    "ttw-firefly-calibration",
]

# Recipe values from Orchard devices/n71/firmware.json.
CALIBRATION_ADDRESS = 268472320
CALIBRATION_SIZE = 1024
PROX_ADDRESS = 268473856
PROX_SIZE = 128


def be16(d):
    return struct.unpack(">H", d)[0]


def xe32(v):
    """Two big-endian halves, low half first (Apple's 32-bit encoding)."""
    return struct.pack(">HH", v & 0xFFFF, (v >> 16) & 0xFFFF)


def from_xe32(d):
    lo, hi = struct.unpack(">HH", d)
    return lo | (hi << 16)


def swapped(d):
    out = bytearray()
    for i in range(0, len(d), 2):
        out.append(d[i + 1] if i + 1 < len(d) else 0)
        out.append(d[i])
    return bytes(out)


def decode_blob(packet, hbpp_version):
    if len(packet) < 20 or not packet.startswith(PACKET_PREFIX):
        raise ValueError("not an HBPP blob packet")
    size = (be16(packet[4:6]) + (1 if hbpp_version >= 0x104 else 0)) * 4
    if len(packet) != 16 + size or sum(packet[4:10]) != be16(packet[10:12]):
        raise ValueError("HBPP packet length or header checksum mismatch")
    payload = swapped(packet[12:-4])
    if sum(payload) != from_xe32(packet[-4:]):
        raise ValueError("HBPP payload checksum mismatch")
    address = from_xe32(packet[6:10])
    if address + size > 1 << 32:
        raise ValueError("HBPP address range overflows")
    return address, payload


def calibration_record(name, address, maximum, providers):
    if name not in PROVIDERS:
        raise ValueError("unknown calibration provider: " + name)
    if any(p == name for p, _, _ in providers):
        raise ValueError("repeated calibration provider")
    if maximum == 0 or maximum > 0x40000 or address == 0 or address > 0xFFFFFFFF:
        raise ValueError("bad calibration range")
    end = address + (maximum + 3) // 4 * 4
    for _, a, m in providers:
        if address < a + (m + 3) // 4 * 4 and a < end:
            raise ValueError("calibration ranges overlap")
    if end > 1 << 32:
        raise ValueError("calibration range overflows")
    providers.append((name, address, maximum))
    return struct.pack("<III", address, maximum, PROVIDERS.index(name))


def container(records):
    out = bytearray(struct.pack("<II", MAGIC, 1))
    for code, payload in records:
        out += struct.pack("<II", code, len(payload))
        out += payload
        out += bytes(-len(out) % 4)
    return bytes(out)


def build(mtprops_path, profile_name="C1F5B,1"):
    with open(mtprops_path, "rb") as f:
        root = plistlib.load(f)
    profile = root[profile_name]
    if "Firmware Config" in profile:
        raise ValueError("N1 packet has an unsupported firmware config")
    if profile.get("PreconstructedBootloadPacketType") != "Z2":
        raise ValueError("touch profile has no preconstructed Z2 packet")
    packets = profile.get("Constructed Firmware")
    if not isinstance(packets, list) or len(packets) < 2:
        raise ValueError("touch profile has no list of constructed firmware packets")
    loads = [decode_blob(bytes(p), HBPP) for p in packets]

    providers = []
    # The proximity range is checked first, then the touch calibration range.
    calibration_record("prox-calibration", PROX_ADDRESS, PROX_SIZE, providers)
    touch_cal = calibration_record("multi-touch-calibration", CALIBRATION_ADDRESS,
                                   CALIBRATION_SIZE, providers)
    prox_address, prox_size = providers[0][1], providers[0][2]
    for a, m in ((PROX_ADDRESS, PROX_SIZE), (CALIBRATION_ADDRESS, CALIBRATION_SIZE)):
        if a % 4 or m % 4:
            raise ValueError("N1 calibration ranges must be word aligned")
        held_end = a + m
        for fw_address, fw in loads:
            if a < fw_address + len(fw) and fw_address < held_end:
                raise ValueError("N1 calibration overlaps the firmware load range")
    for i, (a, fw) in enumerate(loads):
        for b, other in loads[i + 1:]:
            if a < b + len(other) and b < a + len(fw):
                raise ValueError("N1 firmware packets overlap")

    words = prox_size // 4
    if words > 0xFFFF:
        raise ValueError("N1 proximity initialization is too large")
    header = struct.pack(">H", words) + xe32(prox_address)
    prox = PACKET_PREFIX + header + struct.pack(">H", sum(header) & 0xFFFF)
    prox += bytes(prox_size + 4)
    if decode_blob(prox, HBPP) != (prox_address, bytes(prox_size)):
        raise ValueError("N1 proximity initialization does not read back")

    config = [0] * 11
    config[0] = (1 << 3) | (1 << 4) | (1 << 11)  # SPI mode 0 and HBPP 0x103
    config[10] = HBPP
    records = [
        (CONFIG, struct.pack("<11I", *config)),
        (SEND, prox),
        (CALIBRATION, touch_cal),
    ]
    records += [(SEND, bytes(p)) for p in packets]
    return container(records)


def main():
    if len(sys.argv) < 3:
        sys.exit("usage: z2fw_n71.py N71.mtprops OUT.z2fw")
    data = build(sys.argv[1])
    with open(sys.argv[2], "wb") as f:
        f.write(data)
    print("%s  %s (%d bytes)" % (hashlib.sha256(data).hexdigest(), sys.argv[2], len(data)))


if __name__ == "__main__":
    main()
