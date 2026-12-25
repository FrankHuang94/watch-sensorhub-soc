#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Build the SPI flash image that the WSH-1 boot ROM loads (rtl/bootrom/bootrom.S, ADR 0014).

Usage: scripts/make_flash_image.py sw/bin/wsh/hub.hex -o build/flash/hub [--start 0x10000000]

Input is the Verilog hex file the firmware Makefile writes. Two outputs: <out>.bin, to be
programmed at flash address 0, and <out>.hex, the same bytes for the simulated flash.

Image, 32-bit words, most significant byte first:
  "WSH1", program length in bytes, start address, program words, CRC-32 of everything before it.
"""
import argparse
import pathlib
import struct
import sys

MARKER = 0x57534831
SRAM_BASE, SRAM_SIZE = 0x10000000, 16 * 1024


def crc32(data: bytes) -> int:
    """Polynomial 0x04C11DB7, start all ones, no reflection, no final inversion (CRC-32/MPEG-2)."""
    crc = 0xFFFFFFFF
    for byte in data:
        crc ^= byte << 24
        for _ in range(8):
            crc = ((crc << 1) ^ (0x04C11DB7 if crc >> 31 else 0)) & 0xFFFFFFFF
    return crc


def read_verilog_hex(text: str) -> dict:
    mem, addr = {}, 0
    for tok in text.split():
        if tok.startswith("@"):
            addr = int(tok[1:], 16)
        else:
            mem[addr] = int(tok, 16)
            addr += 1
    return mem


def program_bytes(mem: dict) -> bytes:
    """The program as one block from the start of SRAM; gaps and the last word are filled with 0."""
    if not mem:
        raise ValueError("no data in the hex file")
    lo, hi = min(mem), max(mem)
    if lo != SRAM_BASE or hi >= SRAM_BASE + SRAM_SIZE:
        raise ValueError(f"program spans {lo:#x}-{hi:#x}; it must start at {SRAM_BASE:#x} and fit in 16 KiB")
    size = (hi + 1 - lo + 3) & ~3
    return bytes(mem.get(lo + i, 0) for i in range(size))


def build(program: bytes, start: int = SRAM_BASE) -> bytes:
    if not program or len(program) % 4 or len(program) > SRAM_SIZE:
        raise ValueError(f"program length {len(program)} is not 4 to {SRAM_SIZE} bytes in whole words")
    if start % 2 or not SRAM_BASE <= start < SRAM_BASE + len(program):
        raise ValueError(f"start address {start:#x} is outside the program")
    words = struct.unpack(f"<{len(program) // 4}I", program)
    body = struct.pack(f">{3 + len(words)}I", MARKER, len(program), start, *words)
    return body + struct.pack(">I", crc32(body))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("hex", type=pathlib.Path)
    ap.add_argument("-o", "--out", type=pathlib.Path, required=True, help="output path without extension")
    ap.add_argument("--start", type=lambda v: int(v, 0), default=SRAM_BASE)
    a = ap.parse_args()
    try:
        image = build(program_bytes(read_verilog_hex(a.hex.read_text())), a.start)
    except ValueError as e:
        sys.exit(f"{a.hex}: {e}")
    a.out.parent.mkdir(parents=True, exist_ok=True)
    a.out.with_name(a.out.name + ".bin").write_bytes(image)
    a.out.with_name(a.out.name + ".hex").write_text("".join(f"{b:02X}\n" for b in image))
    print(f"{a.out}.bin: {len(image)} bytes, checksum {image[-4:].hex().upper()}")


if __name__ == "__main__":
    main()
