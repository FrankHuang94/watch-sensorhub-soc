#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Pinout and bonding table from the final layout (openroad/out/croc.def).

Bond-pad centres are read from the placed bond pads, not from the pad-ring
script, and shifted into the coordinates of the released GDS (seal ring
included). Pins are numbered 1-64 counter-clockwise from the top of the west
side, as a QFN-64 is.

Usage: gen_pinout.py            write docs/08-pinout.md and docs/img/bonding.svg
       gen_pinout.py --check    exit 1 if they are out of date (needs the layout)
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEF = ROOT / "openroad/out/croc.def"
MD, SVG = ROOT / "docs/08-pinout.md", ROOT / "docs/img/bonding.svg"
SEAL = 42.0                                     # um, klayout/run_finishing.sh SEAL_RING_SPACE
PAD = 70.0                                      # bondpad5l_70x70
OPEN = 65.73                                    # passivation opening (layer 9/0 of the bond pad)

WSH = {20: ("SPI_SCK", "out"), 21: ("SPI_MOSI", "out"), 22: ("SPI_MISO", "in"),
       23: ("SPI_CS0_N (IMU)", "out"), 24: ("SPI_CS1_N (PPG)", "out"), 25: ("I2S_SCK", "out"),
       26: ("I2S_WS", "out"), 27: ("I2S_SD", "in"), 28: ("HOST_WAKE", "out")}
BOOT = {19: ("FLASH_CS_N", "**FLASH_CS_N** (out): boot flash select, driven by the boot ROM only; pull up"),
        31: ("BOOT_FLASH", "**BOOT_FLASH** (in): strap read after reset, high = boot from SPI flash, low = wait for JTAG; tie it")}
FIXED = {
    "clk_i": ("in", "50 MHz system clock"),
    "ref_clk_i": ("in", "32.768 kHz reference (CLINT timer)"),
    "rst_ni": ("in", "chip reset, active low"),
    "testmode_i": ("in", "tie to VSS (bypasses the reset synchronizer; no scan chains behind it)"),
    "jtag_tck_i": ("in", "JTAG clock, timed for up to 40 MHz in v1, 25 MHz in v2; pull down"),
    "jtag_trst_ni": ("in", "JTAG reset, active low; pull down so the debug port stays reset when unused"),
    "jtag_tms_i": ("in", "JTAG mode select; pull up"),
    "jtag_tdi_i": ("in", "JTAG data in; pull up"),
    "jtag_tdo_o": ("out", "JTAG data out"),
    "uart_rx_i": ("in", "UART receive; pull up"),
    "uart_tx_o": ("out", "UART transmit"),
    "status_o": ("out", "high while the CPU is awake"),
}
SUPPLY = {"vdd": "core supply, 1.2 V", "vss": "core ground", "vddio": "I/O supply, 3.3 V", "vssio": "I/O ground"}
SIDES = ["west", "south", "east", "north"]


def read_def():
    text = DEF.read_text()
    die = [int(v) / 1000 for v in re.search(r"DIEAREA \( 0 0 \) \( (\d+) (\d+) \)", text).groups()]
    cell = dict(re.findall(r"^\s*- (pad_\w+) (sg13cmos5l_IOPad\w+)", text, re.M))
    pins = []
    for name, x, y in re.findall(r"^\s*- IO_BOND_(pad_\w+) bondpad5l_70x70[^;]*?(?:PLACED|FIXED) \( (\d+) (\d+) \)",
                                 text, re.M):
        cx, cy = int(x) / 1000 + PAD / 2, int(y) / 1000 + PAD / 2
        side = ("west" if cx < PAD else "east" if cx > die[0] - PAD else "south" if cy < PAD else "north")
        pins.append({"name": name[4:], "cell": cell[name].replace("sg13cmos5l_IOPad", ""), "side": side,
                     "x": cx + SEAL, "y": cy + SEAL})
    assert len(pins) == 64, len(pins)
    order = {"west": lambda p: -p["y"], "south": lambda p: p["x"], "east": lambda p: p["y"],
             "north": lambda p: -p["x"]}
    out = []
    for s in SIDES:
        side = sorted((p for p in pins if p["side"] == s), key=order[s])
        assert len(side) == 16, (s, len(side))
        out += side
    for i, p in enumerate(out, 1):
        p["no"] = i
        describe(p)
    return out, die


def describe(p):
    n = p["name"]
    m = re.match(r"(vddio|vssio|vdd|vss)\d$", n)
    g = re.match(r"gpio(\d+)_io$", n)
    if m:
        p["kind"], p["dir"], p["func"], p["net"] = m.group(1), "supply", SUPPLY[m.group(1)], m.group(1).upper()
    elif g:
        i = int(g.group(1))
        p["kind"], p["dir"], p["net"] = "io", "in/out", f"GPIO{i}"
        p["func"] = f"GPIO; **{WSH[i][0]}** ({WSH[i][1]}) once the pinmux enables it" if i in WSH else "GPIO"
        if i in WSH:
            p["kind"], p["net"] = "wsh", WSH[i][0].split()[0]
        if i == 28:
            p["func"] += "; the boot ROM holds it high after a failed boot"
        if i in BOOT:
            p["kind"], (p["net"], p["func"]) = "wsh", BOOT[i]
    elif n.startswith("unused"):
        p["kind"], p["dir"], p["func"], p["net"] = "io", "out", "copy of `status_o`; leave unconnected", n[:-2]
    else:
        p["kind"], (p["dir"], p["func"]), p["net"] = "io", FIXED[n], n


def markdown(pins, die):
    pitch = {s: [p for p in pins if p["side"] == s] for s in SIDES}
    step = min(abs(b["x"] - a["x"]) + abs(b["y"] - a["y"]) for v in pitch.values() for a, b in zip(v, v[1:]))
    rows = ["| Pin | Pad | Net | Dir | Pad cell | Bond-pad centre x, y (µm) | Function |", "|---|---|---|---|---|---|---|"]
    for s in SIDES:
        rows.append(f"| | **{s.capitalize()} side** | | | | | |")
        rows += [f"| {p['no']} | `{p['name']}` | {p['net']} | {p['dir']} | {p['cell']} | {p['x']:.0f}, {p['y']:.0f} "
                 f"| {p['func']} |" for p in pitch[s]]
    return f"""# WSH-1 pinout and bonding table (IHP 130 nm)

Generated by `scripts/gen_pinout.py` from the final layout; do not edit by hand.

- **Chip:** {die[0] + 2 * SEAL:.0f} × {die[1] + 2 * SEAL:.0f} µm including the seal ring; origin = lower-left corner of the released GDS.
- **Pads:** 64, 16 per side; bond pad {PAD:.0f} × {PAD:.0f} µm, passivation opening {OPEN:.1f} × {OPEN:.1f} µm, minimum pitch {step:.0f} µm.
- **Numbering:** 1-64 counter-clockwise from the top of the west side, matching a 64-lead QFN with one lead per pad.
- **Supplies:** 4 × VDD (1.2 V), 4 × VSS, 4 × VDDIO (3.3 V), 4 × VSSIO. Bond all sixteen; the IR-drop result assumes it.
- **No pull resistors on the chip.** Every input, and every GPIO until firmware drives it, floats unless the board
  pulls it. `SPI_CS0_N`, `SPI_CS1_N` and `FLASH_CS_N` need pull-ups (deselected during boot); `HOST_WAKE` needs a pull-down.

![Bonding diagram](img/bonding.svg)

*Bond pads at their true positions, looking down on the chip.*

""" + "\n".join(rows) + "\n"


def svg(pins, die):
    size = die[0] + 2 * SEAL
    k, m = 0.30, 150                            # px per um, margin
    w = size * k + 2 * m
    color = {"vdd": "#c0392b", "vddio": "#e08a1e", "vss": "#34495e", "vssio": "#7f8c8d", "wsh": "#1f7a5c", "io": "#4a78b5"}
    X = lambda x: m + x * k                     # noqa: E731
    Y = lambda y: m + (size - y) * k            # noqa: E731
    o = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w:.0f} {w + 40:.0f}" '
         'font-family="Helvetica,Arial,sans-serif" font-size="11">',
         f'<rect width="{w:.0f}" height="{w + 40:.0f}" fill="#ffffff"/>',
         f'<rect x="{X(0):.1f}" y="{Y(size):.1f}" width="{size * k:.1f}" height="{size * k:.1f}" fill="#f3f1ea" stroke="#333333"/>',
         f'<text x="{w / 2:.0f}" y="{w / 2 - 6:.0f}" text-anchor="middle" font-size="20" fill="#333333">WSH-1</text>',
         f'<text x="{w / 2:.0f}" y="{w / 2 + 14:.0f}" text-anchor="middle" fill="#333333">{size / 1000:.1f} x {size / 1000:.1f} mm</text>']
    for p in pins:
        x, y, c = X(p["x"]), Y(p["y"]), color[p["kind"]]
        h = PAD * k / 2
        o.append(f'<rect x="{x - h:.1f}" y="{y - h:.1f}" width="{2 * h:.1f}" height="{2 * h:.1f}" fill="{c}"/>')
        t = f'{p["no"]}  {p["net"]}' if p["side"] in ("east", "north") else f'{p["net"]}  {p["no"]}'
        if p["side"] == "west":
            o.append(f'<text x="{X(0) - 8:.1f}" y="{y + 4:.1f}" text-anchor="end" fill="#222222">{t}</text>')
        elif p["side"] == "east":
            o.append(f'<text x="{X(size) + 8:.1f}" y="{y + 4:.1f}" fill="#222222">{t}</text>')
        elif p["side"] == "south":
            o.append(f'<text transform="translate({x + 4:.1f},{Y(0) + 8:.1f}) rotate(-90)" text-anchor="end" fill="#222222">{t}</text>')
        else:
            o.append(f'<text transform="translate({x + 4:.1f},{Y(size) - 8:.1f}) rotate(-90)" fill="#222222">{t}</text>')
    lx = m - 20
    for kind, lab in (("vdd", "VDD 1.2 V"), ("vss", "VSS"), ("vddio", "VDDIO 3.3 V"), ("vssio", "VSSIO"),
                      ("wsh", "sensor hub"), ("io", "Croc I/O")):
        o.append(f'<rect x="{lx:.0f}" y="{w + 8:.0f}" width="12" height="12" fill="{color[kind]}"/>')
        o.append(f'<text x="{lx + 17:.0f}" y="{w + 18:.0f}" fill="#222222">{lab}</text>')
        lx += 105
    return "\n".join(o + ["</svg>"]) + "\n"


def main():
    pins, die = read_def()
    out = {MD: markdown(pins, die), SVG: svg(pins, die)}
    if "--check" in sys.argv:
        stale = [str(f) for f, t in out.items() if not f.exists() or f.read_text() != t]
        print("stale: " + ", ".join(stale) if stale else "pinout up to date")
        sys.exit(bool(stale))
    for f, t in out.items():
        f.write_text(t)
        print("wrote", f.relative_to(ROOT))


if __name__ == "__main__":
    main()
