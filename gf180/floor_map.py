#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Draw a placed chip coloured by function, for the docs: the usual layer view of a filled chip shows one flat colour.

The cell list has one "xMin yMin xMax yMax master instance" line per cell, in database units; in OpenROAD:
  foreach i [[ord::get_db_block] getInsts] { set b [$i getBBox]; puts $f "[$b xMin] ... [[$i getMaster] getName] [$i getName]" }
Usage: floor_map.py cells.txt out.png [--dbu 2000] [--width 1000] [--die W H]      Needs Pillow.
"""
import argparse
import re
from PIL import Image, ImageDraw, ImageFont

GROUPS = [  # first match wins; order is also the legend's
    ("Clock tree", "#111111", r"^clk(buf|load)"),
    ("SRAM, 16 KiB", "#4e79a7", r"gen_sram_bank.*i_cut"),
    ("Sensor hub", "#59a14f", r"i_croc\.i_user|i_croc_soc\.i_user"),
    ("CPU", "#e15759", r"i_core_wrap"),
    ("Debug and JTAG", "#b07aa1", r"i_dm_top|i_dmi_jtag"),
    ("Bus, UART, GPIO, timer", "#f28e2b", r"i_croc_soc\."),
    ("Buffers added by layout", "#9c9c9c", r"^(place|wire|max_|fanout|load_slew|hold|rebuffer|split|clone|input|output|rst_|delaybuf)"),
    ("Pads", "#d9c89e", r"^(pad_|IO_|IO_CORNER)"),
]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cells")
    ap.add_argument("png")
    ap.add_argument("--dbu", type=float, default=2000)
    ap.add_argument("--width", type=int, default=1000)
    ap.add_argument("--die", type=float, nargs=2, default=(3932, 5122), metavar=("W", "H"), help="um")
    a = ap.parse_args()
    cells, other = {g[0]: [] for g in GROUPS}, 0
    pats = [(n, re.compile(p)) for n, _, p in GROUPS]
    w, h = a.die
    for line in open(a.cells):
        x0, y0, x1, y1, master, name = line.rstrip("\n").split(" ", 5)
        box = [int(v) / a.dbu for v in (x0, y0, x1, y1)]
        if re.search(r"__(fill|endcap|antenna)", master):
            continue
        for n, p in pats:
            if p.search(name.replace("\\", "")):
                cells[n].append(box)
                break
        else:
            other += 1
    ss, k = 3, a.width / w                       # draw 3x larger, then shrink: single cells stay visible
    H, lw = int(h * k), int(a.width * 0.38)
    im = Image.new("RGB", (a.width * ss, H * ss), "#f7f7f5")
    d = ImageDraw.Draw(im)
    for n, col, _ in GROUPS:
        for x0, y0, x1, y1 in cells[n]:
            r = (x0 * k * ss, (h - y1) * k * ss, x1 * k * ss, (h - y0) * k * ss)
            big = r[2] - r[0] > 20 * ss
            d.rectangle(r, fill=col, outline="#ffffff" if big else None, width=ss)
    d.rectangle((0, 0, im.width - 1, im.height - 1), outline="#555555", width=ss)
    out = Image.new("RGB", (a.width + lw, H), "white")
    out.paste(im.resize((a.width, H), Image.LANCZOS), (0, 0))
    d, size = ImageDraw.Draw(out), int(a.width * 0.021)
    font = ImageFont.load_default(size)
    y = int(H * 0.03)
    for n, col, _ in GROUPS:
        area = sum((b[2] - b[0]) * (b[3] - b[1]) for b in cells[n]) / 1e6
        d.rectangle((a.width + 30, y, a.width + 30 + size, y + size), fill=col)
        d.text((a.width + 42 + size, y - 3), f"{n}", fill="black", font=font)
        d.text((a.width + 42 + size, y + size), f"{area:.2f} sq mm", fill="#666666", font=font)
        y += int(size * 3)
    out.quantize(256, method=Image.Quantize.FASTOCTREE).save(a.png, optimize=True)
    print(f"{w:.0f} x {h:.0f} um, {sum(map(len, cells.values()))} cells drawn, {other} not in a group")


if __name__ == "__main__":
    main()
