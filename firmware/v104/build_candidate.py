import argparse
import hashlib
import struct
from pathlib import Path

from test_target import V104_SHA256

APP_BASE = 0x01000200
PAYLOAD = 0x01018400
CONSERVATIVE_END = 0x01019000
DRAW_CALLS = {
    0x102dc: "01f0e5f9", 0x102e0: "01f01cfa", 0x102e4: "00f0a1fe",
    0x102e8: "00f003ff", 0x102ec: "00f0d2ff", 0x102f0: "01f040fb",
}


def forward_bl(source, destination):
    displacement = (destination & ~1) - (source + 4)
    if not 0 <= displacement < 0x400000 or displacement & 1:
        raise ValueError("Unexpected branch distance")
    return struct.pack("<HH", 0xf000 | (displacement >> 12),
                       0xf800 | ((displacement >> 1) & 0x7ff))


def elf_content(data):
    assert data[:7] == b"\x7fELF\x01\x01\x01"
    shoff, = struct.unpack_from("<I", data, 32)
    shsize, shnum = struct.unpack_from("<HH", data, 46)
    sections = [struct.unpack_from("<10I", data, shoff + i * shsize) for i in range(shnum)]
    segments, symbols = [], {}
    for section in sections:
        _, kind, flags, address, offset, size, strings, _, _, entry_size = section
        if flags & 2 and size:
            if kind != 1 or not PAYLOAD <= address < address + size <= CONSERVATIVE_END:
                raise ValueError("Unexpected firmware section")
            segments.append((address - APP_BASE, data[offset:offset + size]))
        if kind == 2:
            names = sections[strings][4]
            for entry in range(offset, offset + size, entry_size):
                name, value = struct.unpack_from("<II", data, entry)
                end = data.index(0, names + name)
                symbols[data[names + name:end].decode()] = value
    return segments, symbols


def build(stock, elf):
    if hashlib.sha256(stock).hexdigest() != V104_SHA256:
        raise ValueError("This patch accepts only the stock RT100 1379 V104 display binary")
    result = bytearray(stock)
    segments, symbols = elf_content(elf)

    def replace(offset, expected, updated):
        if len(updated) != len(expected) or result[offset:offset + len(expected)] != expected:
            raise ValueError(f"Unexpected stock bytes at 0x{offset:x}")
        result[offset:offset + len(expected)] = updated

    for offset, original in DRAW_CALLS.items():
        replace(offset, bytes.fromhex(original), b"\x00\xbf" * 2)
    replace(0x102d0, bytes.fromhex("01f069fa"),
            forward_bl(APP_BASE + 0x102d0, symbols["v104_tick"]))
    replace(0x11bb0, bytes.fromhex("e878a978"),
            forward_bl(APP_BASE + 0x11bb0, symbols["v104_clock_hook"]))
    replace(0x18028, struct.pack("<I", 0xbb60), struct.pack("<I", 0xbb80))

    for offset, payload in sorted(segments):
        if offset < len(result):
            raise ValueError("New segment overlaps stock image")
        result.extend(b"\xff" * (offset - len(result)))
        result.extend(payload)
    assert result[:0x10000] == stock[:0x10000]
    return result, symbols


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Build an offline V104 candidate for emulation")
    parser.add_argument("display", type=Path)
    parser.add_argument("adapter", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.display.resolve() == args.output.resolve():
        parser.error("Choose an output separate from the stock image")
    result, _ = build(args.display.read_bytes(), args.adapter.read_bytes())
    args.output.write_bytes(result)
    print(f"Emulator candidate: {len(result)} bytes, SHA-256 {hashlib.sha256(result).hexdigest()}")
