#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Prepare a Verilator SAIF file for OpenROAD power analysis (scripts/power.sh).

Verilator's SAIF covers the whole simulation from time 0, although tracing only
starts at the measurement window ($dumpvars), and it lists package constants
and testbench models next to the chip. This keeps only <top>/<inst> (the chip),
removes the pre-window time and the one artificial transition every net gets
when tracing starts, unescapes bus brackets (OpenSTA's reader rejects '\\['),
and rescales all times by --scale (testbench clock -> chip clock).

The file's own TIMESCALE decides the unit (10 ps in the IHP simulations, 1 ps in the GF180 ones). Fails if
--start-ns is not when tracing began: all time before that is booked as 0, so a net that stays high (there are
always some) has a T0 of exactly the window start.

Usage: saif_window.py in.saif out.saif --start-ns <window start>
                      [--scale 0.4] [--top tb_croc_soc] [--inst i_croc_soc]
"""
import argparse
import re

NET = re.compile(r"^(\s*)\((\S+) \(T0 (\d+)\) \(T1 (\d+)\) \(TZ (\d+)\) \(TX (\d+)\) \(TB (\d+)\) \(TC (\d+)\)\)\s*$")


def safe(name):
    """OpenSTA's SAIF reader rejects ':' and a leading '$' in any spelling (found
    by test), and Yosys names most internal nets $abc$...$rtlil.cc:NNN:...
    The same renaming is applied to the power netlist (--netlist), so names
    still match one to one."""
    return name.replace("$", "__D").replace(":", "__C")


def esc(name):
    """Spell a name the way OpenSTA's SAIF reader accepts it: brackets inside a
    name escaped, a trailing [n] as the bit select."""
    name = safe(name)
    m = re.match(r"^(.*?)(\[\d+\])?$", name)
    base, bit = m.group(1), m.group(2) or ""
    return base.replace("[", "\\[").replace("]", "\\]") + bit


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--start-ns", type=int, required=True)
    ap.add_argument("--scale", type=float, default=0.4)
    ap.add_argument("--top", default="tb_croc_soc")
    ap.add_argument("--inst", default="i_croc_soc")
    ap.add_argument("--netlist", nargs=2, metavar=("IN.v", "OUT.v"),
                    help="also write a copy of the netlist with the same renaming of escaped identifiers")
    a = ap.parse_args()
    k = a.scale
    with open(a.src) as f:
        for line in f:
            if m := re.match(r"\s*\(TIMESCALE (\d+)\s*(ps|ns|fs)\)", line):
                break
        else:
            raise SystemExit(f"{a.src}: no TIMESCALE")
    S = a.start_ns * 10**6 // (int(m[1]) * {"ns": 10**6, "ps": 10**3, "fs": 1}[m[2]])
    sc = lambda v: int(round(v * k))  # noqa: E731
    out, path, keep_depth = [], [], None
    nets = toggles = skipped = 0
    window, low = 0, 1 << 62
    with open(a.src) as f:
        for line in f:
            s = line.strip()
            m = re.match(r"\(DURATION (\d+)\)", s)
            if m:
                window = int(m.group(1)) - S
                out.append(f"(DURATION {sc(window)})\n")
                continue
            m = re.match(r"\(INSTANCE (\S+)", s)
            if m:
                path.append(m.group(1))
                if path == [a.top] or path[:2] == [a.top, a.inst]:
                    ind = line[:len(line) - len(line.lstrip())]
                    out.append(f"{ind}(INSTANCE {esc(m.group(1).replace(chr(92) + '[', '[').replace(chr(92) + ']', ']'))}\n")
                continue
            if s == "(NET":
                path.append("(NET")
                if path[:2] == [a.top, a.inst]:
                    out.append(line)
                continue
            if s == ")":
                if not path:                       # end of SAIFILE
                    out.append(line)
                    continue
                keep = path == [a.top] or path[:2] == [a.top, a.inst]
                path.pop()
                if keep:
                    out.append(line)
                continue
            m = NET.match(line)
            if m:
                if path[:2] != [a.top, a.inst]:
                    continue
                ind, name, t0, t1, tz, tx, tb, tc = m.group(1), m.group(2), *map(int, m.groups()[2:])
                low = min(low, t0)
                t0 = max(t0 - S, 0)                 # pre-window time was booked as 0
                if t1 > 0 and tc > 0 and m.group(3) and int(m.group(3)) >= S:
                    tc -= 1                         # the 0 -> 1 "transition" at dump start
                name = esc(name.replace("\\[", "[").replace("\\]", "]"))
                if name is None:
                    skipped += 1
                    continue
                out.append(f"{ind}({name} (T0 {sc(t0)}) (T1 {sc(t1)}) (TZ {sc(tz)}) (TX {sc(tx)}) (TB {sc(tb)})"
                           f" (TC {tc}))\n")
                nets += 1
                toggles += tc
                continue
            if not path:                            # header lines
                out.append(line)
    if abs(low - S) > 0.001 * window:
        raise SystemExit(f"{a.src}: tracing started at {low}, not at {S} (file units): wrong --start-ns or unit")
    with open(a.dst, "w") as g:
        g.writelines(out)
    if a.netlist:
        with open(a.netlist[0]) as f, open(a.netlist[1], "w") as g:
            for line in f:
                g.write(re.sub(r"\\\S+", lambda m: safe(m.group(0)), line) if "\\" in line else line)
    print(f"{nets} nets, {toggles} transitions in the window; {skipped} nets with ':' left to propagation")


if __name__ == "__main__":
    main()
