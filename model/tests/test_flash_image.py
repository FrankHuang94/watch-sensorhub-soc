# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""scripts/make_flash_image.py: image layout, checksum, and what it refuses."""
import importlib.util
import pathlib
import struct

import pytest

PATH = pathlib.Path(__file__).resolve().parents[2] / "scripts/make_flash_image.py"
spec = importlib.util.spec_from_file_location("make_flash_image", PATH)
mfi = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mfi)


def test_crc_check_value():
    assert mfi.crc32(b"123456789") == 0x0376E6E7        # published check value of CRC-32/MPEG-2


def test_layout_and_residue():
    program = bytes(range(16))
    image = mfi.build(program, 0x10000004)
    words = struct.unpack(f">{len(image) // 4}I", image)
    assert words[:3] == (0x57534831, 16, 0x10000004)
    assert words[3:7] == struct.unpack("<4I", program)
    assert mfi.crc32(image) == 0                        # the boot ROM's test


def test_every_single_bit_error_is_caught():
    image = bytearray(mfi.build(bytes(range(32))))
    for bit in range(8 * len(image)):
        image[bit // 8] ^= 1 << (bit % 8)
        assert mfi.crc32(bytes(image)) != 0
        image[bit // 8] ^= 1 << (bit % 8)


def test_hex_gaps_and_padding():
    mem = mfi.read_verilog_hex("@10000000\n01 02\n@10000005\nAA")
    assert mfi.program_bytes(mem) == bytes([1, 2, 0, 0, 0, 0xAA, 0, 0])


@pytest.mark.parametrize("program,start", [(b"", 0x10000000), (bytes(6), 0x10000000), (bytes(16388), 0x10000000),
                                           (bytes(8), 0x10000008), (bytes(8), 0x10000001), (bytes(8), 0x0)])
def test_refuses_bad_input(program, start):
    with pytest.raises(ValueError):
        mfi.build(program, start)


@pytest.mark.parametrize("text", ["", "@20000000 00", "@10000000 00 @10004000 00"])
def test_refuses_bad_hex(text):
    with pytest.raises(ValueError):
        mfi.program_bytes(mfi.read_verilog_hex(text))
