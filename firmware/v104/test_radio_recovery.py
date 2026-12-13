"""Replay a blocked V108 clock report and the independent V104 status exchange."""
import argparse
from pathlib import Path

from test_target import (UC_ARM_REG_LR, UC_ARM_REG_PC, UC_ARM_REG_R1,
                         UC_HOOK_CODE, V104_SHA256, V108_SHA256, call, load_vendor)


def replay_link(keyboard, display):
    kb = load_vendor(keyboard, V108_SHA256)
    panel = load_vendor(display, V104_SHA256)
    kb.mem_write(0x20CDB, b"\x01")  # Display attached
    kb.mem_write(0x20A9C, b"\x05")
    panel.mem_write(0xF8C10, b"\x01")  # Debug serial hardware ready
    sent = bytearray()

    def uart(cpu, address, size, user):
        sent.append(cpu.reg_read(UC_ARM_REG_R1) & 255)
        cpu.reg_write(UC_ARM_REG_PC, cpu.reg_read(UC_ARM_REG_LR))

    kb.hook_add(UC_HOOK_CODE, uart, begin=0x1029EBA, end=0x1029EBA)

    def send(op):
        sent.clear()
        report = bytearray(64)
        report[0], report[7] = op, 255 - op
        if op == 0x28:
            report[8:15] = bytes.fromhex("20 25 01 01 01 01 01")
        kb.mem_write(0x21DC0, bytes(report))
        call(kb, 0x1024E00)  # HID dispatch
        call(kb, 0x1025F3A)  # Build outgoing packet
        call(kb, 0x10257CA)  # Transmit
        return bytes(sent)

    def reply(data):
        kb.mem_write(0x22000, data)
        kb.mem_write(0x20508, len(data).to_bytes(4, "little"))
        kb.mem_write(0x22184, b"\x01\x01")
        call(kb, 0x102572A)
        assert kb.mem_read(0x22190, 1) == b"\x00"

    # Simulate the busy window in V108's queue routine. No physical
    # device or flash operation is involved.
    kb.mem_write(0x2C21B, b"\x01")
    assert not send(0x28)
    kb.mem_write(0x2C21B, b"\x00")
    assert not send(0x28)
    assert kb.mem_read(0x2C217, 1) == b"\x01"
    # Read the screen revision. The UART request must be 0x27. Do not
    # substitute the image-clear operation (0x25) for a revision query.
    status = send(0xAD)
    assert status == bytes.fromhex("55 02 00 27 29")
    def reject_clear(*args):
        raise AssertionError("Unexpected LCD fill or external flash command")
    for pc in (0x101070C, 0x1013F38, 0x101441C):
        panel.hook_add(UC_HOOK_CODE, reject_clear, begin=pc, end=pc)
    panel.mem_write(0x2A2E8, status)
    call(panel, 0x1011FFE)
    sent.clear()
    panel.hook_add(UC_HOOK_CODE, uart, begin=0x1012F9C, end=0x1012F9C)
    call(panel, 0x1011BE2)
    assert panel.mem_read(0x2A0FC, 2) == bytes(2)
    call(panel, 0x1014404)
    response = bytes(sent)
    assert response == bytes.fromhex("44 05 a7 00 04 01 b1"), response.hex()
    reply(response)
    assert kb.mem_read(0x21DC0, 3) == bytes.fromhex("ad 04 01")
    assert kb.mem_read(0x2C217, 1) == b"\x00"
    assert send(0x28) == bytes.fromhex("55 0b 00 01 01 02 25 20 01 01 01 01 01 59")
    print("V108 resumed clock transmission after the V104 status exchange.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("keyboard", type=Path)
    parser.add_argument("display", type=Path)
    options = parser.parse_args()
    replay_link(options.keyboard, options.display)
