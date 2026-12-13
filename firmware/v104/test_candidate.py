import argparse
import struct
from pathlib import Path

from unicorn import UC_HOOK_CODE, UC_HOOK_MEM_WRITE
from unicorn.arm_const import UC_ARM_REG_LR, UC_ARM_REG_PC, UC_ARM_REG_R0, UC_ARM_REG_R1

from build_candidate import build
from test_target import LCD_SPI, Panel, STOP, V104_SHA256, V108_SHA256, call, clock_fields, load_vendor

UART_BUFFER = 0x0002A2E8
PATCH_STATE = 0x0002BBAC


def relay(keyboard, fields, host=None):
    if host is None:
        host = bytes([0x28] + [0] * 6 + [0xd7]) + fields[:2][::-1] + fields[2:]
    assert host[0] == 0x28 and sum(host[:8]) % 256 == 255
    keyboard.mem_write(0x0002C200, bytes(32))
    keyboard.mem_write(0x00021DC0, host)
    call(keyboard, 0x01024E00)
    call(keyboard, 0x01025BC4)
    memory = keyboard.mem_read(0x0002212C, 0x56)
    length = int.from_bytes(memory[2:4], "little")
    frame = bytes([memory[0], memory[2], memory[3]]) + bytes(memory[4:3 + length]) + bytes([memory[0x55]])
    assert frame[3:5] == b"\x01\x01" or frame[3:5] == b"\x01\x00"
    assert frame[5] == 2 and frame[6:13] == fields
    return frame


def ignore_debug(emu, address, size, data):
    emu.reg_write(UC_ARM_REG_PC, emu.reg_read(UC_ARM_REG_LR))


def verify_display_entry(keyboard):
    writes = []
    def trace(emu, access, address, size, value, data):
        writes.append(address)
    trace_id = keyboard.hook_add(UC_HOOK_MEM_WRITE, trace)
    try:
        flag_address = 0x0002050E
        keyboard.mem_write(flag_address, b"\0")
        # This request exists only inside the emulator. No hardware transport.
        request = bytes([0x30, 0x55, 0xaa, 0x55, 0xaa, 0, 0, 0xd1])
        keyboard.mem_write(0x00021DC0, request)
        writes.clear()
        call(keyboard, 0x01024E00)
        assert keyboard.mem_read(flag_address, 1) == b"\x01"
        assert writes and all(0x00020000 <= address < 0x00030000 for address in writes)
    finally:
        keyboard.hook_del(trace_id)
        keyboard.mem_write(0x0002050E, b"\0")
    print("V108 display-update entry queued a display flag and wrote only to emulated keyboard RAM.")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("display", type=Path)
    parser.add_argument("keyboard", type=Path)
    parser.add_argument("payload", type=Path)
    parser.add_argument("reference", type=Path)
    parser.add_argument("--windows-report", type=Path)
    parser.add_argument("--windows-packet", type=Path)
    args = parser.parse_args()

    keyboard = load_vendor(args.keyboard, V108_SHA256)
    verify_display_entry(keyboard)
    display = load_vendor(args.display, V104_SHA256)
    candidate, symbols = build(args.display.read_bytes(), args.payload.read_bytes())
    display.mem_write(0x01010200, bytes(candidate[0x10000:]))
    display.hook_add(UC_HOOK_CODE, ignore_debug, begin=0x01014080, end=0x01014080)
    panel = Panel()
    display.hook_add(UC_HOOK_CODE, panel.spi, begin=LCD_SPI, end=LCD_SPI)

    frame = relay(keyboard, clock_fields(24, 58, 76, 67, 0))
    display.mem_write(UART_BUFFER, frame)
    call(display, 0x01011FFE)
    assert display.mem_read(PATCH_STATE, 5) == bytes([24, 58, 76, 67, 0])
    call(display, symbols["v104_tick"])
    expected = args.reference.read_bytes()
    offset, = struct.unpack_from("<I", expected, 10)
    first_metric_line = 22 * 240 * 3
    assert panel.pixels[first_metric_line:] == expected[offset + first_metric_line:], (
        "Patched V104 metric rows differ from reference")
    assert panel.pixels[:first_metric_line] != expected[offset:offset + first_metric_line]

    panel.windows.clear()
    call(display, symbols["v104_tick"])
    assert not panel.windows
    display.mem_write(UART_BUFFER, relay(keyboard, struct.pack("<HBBBBB", 9601, 2, 5, 0, 2, 34)))
    call(display, 0x01011FFE)
    call(display, symbols["v104_tick"])
    assert panel.windows and all(67 <= x0 <= x1 < 228 and 182 <= y0 <= y1 < 203
                                 for (x0, x1), (y0, y1) in panel.windows)

    panel.windows.clear()
    # Check full-height digits and the widest valid reading (335.0/335).
    normal = bytes(panel.pixels)
    for month, day, minute, second in ((12, 28, 55, 50), (2, 5, 2, 34)):
        fields = struct.pack("<HBBBBB", 9601, month, day, 0, minute, second)
        display.mem_write(UART_BUFFER, relay(keyboard, fields))
        call(display, 0x01011FFE)
        call(display, symbols["v104_tick"])
        assert all(69 <= x <= x1 < 228 and 182 <= y <= y1 < 203
                   for (x,x1),(y,y1) in panel.windows)
        for y in range(182, 196 if month == 12 else 203):
            assert b"\xff" * 3 in panel.pixels[y*720+207:y*720+684]
        if month == 2:
            assert any(x1 == 227 for (_, x1), _ in panel.windows)
        panel.windows.clear()
    assert bytes(panel.pixels) == normal
    for flags in (1, 2, 3, 0):
        display.mem_write(UART_BUFFER, relay(keyboard, clock_fields(24, 58, 76, 67, flags)))
        call(display, 0x01011FFE)
        call(display, symbols["v104_tick"])
        for y, bit in ((34, 1), (108, 2)):
            row = panel.pixels[y*720:(y+21)*720]
            assert any(row[i:i+3] == bytes((0,0,255)) for i in range(0,len(row),3)) == bool(flags & bit)
    assert normal == bytes(panel.pixels)
    panel.windows.clear()
    before_battery = bytes(panel.pixels)
    for level in (33, 102, 100, 101, 102, 72):
        frame = relay(keyboard, struct.pack("<HBBBBB", 9500 + level, 2, 5, 0, 2, 34))
        display.mem_write(UART_BUFFER, frame)
        call(display, 0x01011FFE)
        call(display, symbols["v104_tick"])
        assert panel.windows and all(69 <= x0 < x1 < 183 and 8 <= y0 < y1 < 22
                                     for (x0, x1), (y0, y1) in panel.windows)
        assert any(x0 >= 170 for (x0, _), _ in panel.windows) == (level == 102)
        assert panel.pixels[first_metric_line:] == before_battery[first_metric_line:]
        panel.windows.clear()
        call(display, symbols["v104_tick"])
        assert not panel.windows

    active = bytes(panel.pixels)
    for idle in (True, False):
        fields = bytearray(clock_fields(24, 58, 76, 67, 0))
        if idle:
            fields[3] += 14
        display.mem_write(UART_BUFFER, relay(keyboard, bytes(fields)))
        call(display, 0x01011FFE)
        call(display, symbols["v104_tick"])
        assert panel.windows and all(212 <= x <= x1 < 228 and 7 <= y <= y1 < 23
                                     for (x,x1),(y,y1) in panel.windows)
        assert (bytes(panel.pixels) != active) == idle
        panel.windows.clear()
        call(display, symbols["v104_tick"])
        assert not panel.windows

    # Verify an ordinary clock frame continues at the first unpatched clock
    # instruction with the two displaced loads reproduced.
    address_after_hook = 0x01011DB4
    seen = []
    def confirm_stock_path(emu, address, size, data):
        seen.append((emu.reg_read(UC_ARM_REG_R0), emu.reg_read(UC_ARM_REG_R1)))
        emu.reg_write(UC_ARM_REG_PC, STOP)
    display.hook_add(UC_HOOK_CODE, confirm_stock_path, begin=address_after_hook,
                     end=address_after_hook)
    ordinary = struct.pack("<HBBBBB", 2026, 12, 12, 12, 0, 0)
    display.mem_write(UART_BUFFER, relay(keyboard, ordinary))
    call(display, 0x01011FFE)
    assert seen == [(ordinary[1], ordinary[0])]
    print("Stock V108 built the serial frames; patched V104 dispatched them and matched the reference.")
    print("RAM and battery changes stayed within their own cells. Ordinary clock frames followed the stock path.")

    if args.windows_report or args.windows_packet:
        assert args.windows_report and args.windows_packet
        host = args.windows_report.read_bytes()
        packet = args.windows_packet.read_bytes()
        assert len(host) == 64 and len(packet) == 9
        fields = host[8:10][::-1] + host[10:15]
        display.mem_write(UART_BUFFER, relay(keyboard, fields, host))
        call(display, 0x01011FFE)
        assert display.mem_read(PATCH_STATE, 5) == packet[3:8]
        print("The Windows-generated report preserved all readings through both stock transport handlers.")


if __name__ == "__main__":
    main()
