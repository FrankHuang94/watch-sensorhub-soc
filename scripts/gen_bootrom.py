#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Assemble rtl/bootrom/bootrom.S and write its instruction words into rtl/bootrom/bootrom.sv.

Usage: scripts/gen_bootrom.py [--check]     --check: exit 1 if bootrom.sv does not match bootrom.S
"""
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
ASM, SV = ROOT / "rtl/bootrom/bootrom.S", ROOT / "rtl/bootrom/bootrom.sv"
BASE = 0x02000000
# label at a fixed offset -> (parameter prefix in bootrom.sv, largest size in words)
BLOCKS = {
    "_start": ("Start", 64),
    "_eoc": ("Eoc", 64),
    "_trap_handler_wrapper": ("TrapHandler", 64),
    "_trap_exit": ("TrapExit", 64),
    "_flash_boot": ("Flash", 128),
}


def assemble():
    """Return {block label: [(address, word, text)]}, read back from the assembled file."""
    with tempfile.TemporaryDirectory() as tmp:
        elf = pathlib.Path(tmp) / "bootrom.elf"
        subprocess.run(
            ["riscv64-unknown-elf-gcc", "-march=rv32i_zicsr", "-mabi=ilp32", "-nostdlib", "-Wl,--no-relax",
             f"-Wl,-Ttext={BASE:#x}", "-Wl,--entry=_start", str(ASM), "-o", str(elf)], check=True)
        dump = subprocess.run(["riscv64-unknown-elf-objdump", "-d", "-j", ".text", str(elf)], check=True,
                              capture_output=True, text=True).stdout
    blocks, cur = {}, None
    for line in dump.splitlines():
        if m := re.match(r"([0-9a-f]{8}) <(\w+)>:", line):
            if m[2] in BLOCKS:
                cur = blocks.setdefault(m[2], [])
        elif m := re.match(r"\s*([0-9a-f]+):\t([0-9a-f]{8})\s+(.*)", line):
            addr, word = int(m[1], 16), int(m[2], 16)
            if word == 0:  # padding up to the next .org
                continue
            cur.append((addr, word, " ".join(m[3].split())))
    for label, words in blocks.items():
        assert len(words) <= BLOCKS[label][1], f"{label}: {len(words)} words do not fit"
        assert all(a == words[0][0] + 4 * i for i, (a, _, _) in enumerate(words)), f"{label}: gap in the code"
    return blocks


def render(text, blocks):
    for label, words in blocks.items():
        name = BLOCKS[label][0]
        rows = [f"        32'h{w:08X}{',' if i < len(words) - 1 else ''} // 0x{a:08X}: {t}"
                for i, (a, w, t) in enumerate(words)]
        text, n = re.subn(rf"(localparam int unsigned {name}RomWords = )\d+;", rf"\g<1>{len(words)};", text)
        text, k = re.subn(rf"(localparam logic \[31:0\] {name}Rom \[{name}RomWords\] = '{{\n        // <{label}>\n).*?(\n    }};)",
                          lambda m: m[1] + "\n".join(rows) + m[2], text, flags=re.S)
        assert n == 1 and k == 1, f"block {name} not found in {SV.name}"
    return text


def main():
    old = SV.read_text()
    blocks = assemble()
    new = render(old, blocks)
    size = sum(map(len, blocks.values()))
    if "--check" in sys.argv[1:]:
        if new != old:
            sys.exit(f"{SV.relative_to(ROOT)} does not match {ASM.name}: run scripts/gen_bootrom.py")
        print(f"boot ROM up to date: {size} words")
    else:
        SV.write_text(new)
        print(f"wrote {SV.relative_to(ROOT)}: {size} words")


if __name__ == "__main__":
    main()
