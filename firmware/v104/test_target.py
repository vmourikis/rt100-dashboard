import argparse
import hashlib
import struct
from pathlib import Path

from unicorn import Uc, UC_ARCH_ARM, UC_HOOK_CODE, UC_MODE_MCLASS, UC_MODE_THUMB
from unicorn.arm_const import (
    UC_ARM_REG_LR, UC_ARM_REG_PC, UC_ARM_REG_R0, UC_ARM_REG_R1,
    UC_ARM_REG_R2, UC_ARM_REG_R3, UC_ARM_REG_SP,
)

V104_SHA256 = "a9a2c4287b6f29008c961446f9442c757c34c6fe5a84d6204cdd9739451a7274"
V108_SHA256 = "d675866528a9302de9cea808abf75d37456a88e1fe988aad91d4d9b73e4a1245"
LCD_SPI = 0x01013F38
LCD_DATA_SELECT = 0x000F8709
STOP = 0x0120F000
SURFACE, STATE, FIELDS = 0x0002D000, 0x0002D100, 0x0002D200
CPU_REGS = [UC_ARM_REG_R0, UC_ARM_REG_R1, UC_ARM_REG_R2, UC_ARM_REG_R3]


def load_vendor(path, expected):
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f"{path}: stock image hash mismatch")
    emu = Uc(UC_ARCH_ARM, UC_MODE_THUMB | UC_MODE_MCLASS)
    emu.mem_map(0x00020000, 0x10000)
    emu.mem_map(0x000F8000, 0x1000)
    emu.mem_map(0x01010000, 0x50000)
    emu.mem_write(0x01010200, data[0x10000:])
    emu.mem_map(0x01200000, 0x10000)
    return emu


def load_elf(emu, data):
    assert data[:7] == b"\x7fELF\x01\x01\x01"
    phoff, shoff = struct.unpack_from("<II", data, 28)
    phsize, phnum, shsize, shnum = struct.unpack_from("<HHHH", data, 42)
    for i in range(phnum):
        kind, offset, addr, _, filesz, memsz = struct.unpack_from("<6I", data, phoff + i * phsize)
        if kind == 1 and filesz:
            assert 0x01200000 <= addr < addr + memsz <= STOP
            emu.mem_write(addr, data[offset:offset + filesz])
    sections = [struct.unpack_from("<10I", data, shoff + i * shsize) for i in range(shnum)]
    symbols = {}
    for section in sections:
        if section[1] != 2:
            continue
        _, _, _, _, origin, size, strings, _, _, entry_size = section
        string_start = sections[strings][4]
        for offset in range(origin, origin + size, entry_size):
            name, value = struct.unpack_from("<II", data, offset)
            end = data.index(0, string_start + name)
            symbols[data[string_start + name:end].decode()] = value
    return symbols


def call(emu, address, *args):
    emu.reg_write(UC_ARM_REG_LR, STOP | 1)
    emu.reg_write(UC_ARM_REG_SP, 0x00030000)
    for reg, value in zip(CPU_REGS, args):
        emu.reg_write(reg, value)
    emu.emu_start(address | 1, STOP, count=8_000_000)
    assert emu.reg_read(UC_ARM_REG_PC) == STOP, "ARM routine did not return"
    return emu.reg_read(UC_ARM_REG_R0)


def clock_fields(cpu, cpu_temp, gpu, gpu_temp, alerts):
    thermal = (cpu_temp + 40) * 167 + (gpu_temp + 40)
    year, month = divmod(thermal, 12)
    usage = (cpu * 102 + gpu) * 102 + alerts
    day, usage = divmod(usage, 86400)
    hour, usage = divmod(usage, 3600)
    minute, second = divmod(usage, 60)
    return struct.pack("<HBBBBB", year + 7000, month + 1, day + 1, hour, minute, second)


class Panel:
    def __init__(self):
        self.pixels = bytearray(240 * 240 * 3)
        self.windows = []
        self.command = None
        self.window = {}
        self.pending = bytearray()
        self.position = 0

    def spi(self, emu, address, size, user_data):
        assert emu.reg_read(UC_ARM_REG_R0) == 1
        value = emu.reg_read(UC_ARM_REG_R1) & 255
        dc = emu.mem_read(LCD_DATA_SELECT, 1)[0]
        if dc == 0x3e:
            assert not self.pending
            self.command = value
            if value == 0x2c:
                self.windows.append((self.window[0x2b], self.window[0x2a]))
                self.position = 0
        else:
            assert dc == 0x3f
            self.pending.append(value)
            if self.command in (0x2a, 0x2b) and len(self.pending) == 4:
                self.window[self.command] = struct.unpack(">HH", self.pending)
                self.pending.clear()
            elif self.command == 0x2c and len(self.pending) == 2:
                (left, right), (top, bottom) = self.windows[-1]
                dx, dy = divmod(self.position, bottom - top + 1)
                x, y = left + dx, top + dy
                assert x <= right < 240 and y <= bottom < 240
                color = int.from_bytes(self.pending, "big")
                pixel = (y * 240 + x) * 3
                self.pixels[pixel:pixel + 3] = bytes((
                    (color & 31) * 255 // 31,
                    ((color >> 5) & 63) * 255 // 63,
                    ((color >> 11) & 31) * 255 // 31,
                ))
                self.pending.clear()
                self.position += 1
        emu.reg_write(UC_ARM_REG_PC, emu.reg_read(UC_ARM_REG_LR))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("display", type=Path)
    parser.add_argument("keyboard", type=Path)
    parser.add_argument("adapter", type=Path)
    parser.add_argument("preview_bmp", type=Path)
    args = parser.parse_args()

    fields = clock_fields(24, 58, 76, 67, 0)
    keyboard = load_vendor(args.keyboard, V108_SHA256)
    # Emulate only the stock host clock handler. It stores a six-field clock
    # plus the second year byte and schedules the display transmission.
    host = bytes([0x28] + [0] * 7) + fields[:2][::-1] + fields[2:]
    keyboard.mem_write(0x00021DC0, host)
    call(keyboard, 0x01024698)
    assert keyboard.mem_read(0x000221C2, 7) == fields
    print("V108 stock clock handler preserved all seven metric carrier bytes.")

    display = load_vendor(args.display, V104_SHA256)
    symbols = load_elf(display, args.adapter.read_bytes())
    display.mem_write(FIELDS, fields)
    receive = symbols["v104_receive_clock"]
    draw = symbols["v104_draw_frame"]
    assert call(display, receive, STATE, FIELDS, 1000) == 1
    assert display.mem_read(STATE, 5) == bytes([24, 58, 76, 67, 0])
    display.mem_write(FIELDS, struct.pack("<HBBBBB", 2026, 12, 12, 12, 0, 0))
    assert call(display, receive, STATE, FIELDS, 1100) == 0

    panel = Panel()
    display.hook_add(UC_HOOK_CODE, panel.spi, begin=LCD_SPI, end=LCD_SPI)
    call(display, draw, SURFACE, STATE, 1200, 255)
    expected = args.preview_bmp.read_bytes()
    pixels_offset, = struct.unpack_from("<I", expected, 10)
    assert panel.pixels[22*720:] == expected[pixels_offset + 22*720:], "V104 SPI pixels differ from reference"

    panel.windows.clear()
    call(display, draw, SURFACE, STATE, 1300, 255)
    assert not panel.windows
    display.mem_write(STATE + 6, struct.pack("<H", 154))
    display.mem_write(STATE + 14, struct.pack("<H", 32))
    call(display, draw, SURFACE, STATE, 1500, 255)
    assert panel.windows
    assert all(67 <= x0 <= x1 < 228 and 182 <= y0 <= y1 < 203
               for (x0, x1), (y0, y1) in panel.windows)
    print("V104 stock LCD bus matched the metric rows pixel-for-pixel; RAM-only update touched only its value cell.")


if __name__ == "__main__":
    main()
