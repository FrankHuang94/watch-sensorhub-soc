#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Add "a stopped clock changes nothing" assertions to a design (Phase 11, ADR 0015).

Run inside the SymbiYosys jobs formal/gate_*.sby on the UNGATED block. For every register the
block contains it adds

    assert ( clock not requested and out of reset  ->  next value == present value )

A block for which this holds behaves cycle for cycle the same with the clock gate as without it:
the edges the gate removes are exactly those that would have changed nothing. No list of registers
is written by hand, so a register added later is checked too.

  gate_check.py in.json out.json --top M (--gate regex | --open sig,...) [--or-open sig,...] [--skip regex]...

--gate    the design contains the gates (tc_clk_gating left as black boxes): check the registers
          clocked by the matching instances against those instances' own enable. Every gate is then
          replaced by a wire, so that the solver sees the ungated design.
--open    the block's gate is outside it: check every register; the gate is closed when all of these
          one-bit nets are 0
--or-open further nets that count as open
--only    registers (by net name) this run checks; tasks split a large proof this way
--skip    registers (by net name) left out, each justified in the .sby file
"""
import argparse
import json
import re

ap = argparse.ArgumentParser()
ap.add_argument("src")
ap.add_argument("dst")
ap.add_argument("--top", required=True)
ap.add_argument("--open", default="")
ap.add_argument("--or-open", default="")
ap.add_argument("--gate")
ap.add_argument("--only")
ap.add_argument("--clock", default="clk_i")
ap.add_argument("--reset", default="rst_ni")
ap.add_argument("--skip", action="append", default=[])
a = ap.parse_args()

d = json.load(open(a.src))
m = d["modules"][a.top]
nets, cells = m["netnames"], m["cells"]


def bits(name):
    b = nets[name]["bits"]
    assert len(b) == 1, f"{name} is {len(b)} bits wide"
    return b


nxt = 1 + max(b for n in nets.values() for b in n["bits"] if isinstance(b, int))
nxt = max([nxt] + [1 + b for c in cells.values() for p in c["connections"].values() for b in p if isinstance(b, int)])


def new(n=1):
    global nxt
    nxt += n
    return list(range(nxt - n, nxt))


def b32(v):
    return format(v, "032b")


def cell(name, typ, params, conns, outs=("Y",)):
    cells[name] = {"hide_name": 0, "type": typ, "parameters": {k: b32(v) for k, v in params.items()},
                   "attributes": {}, "port_directions": {k: "output" if k in outs else "input" for k in conns},
                   "connections": conns}


def rank(n):  # the most telling of a net's names: the register's own (*_q), no generated ones
    return n.count("$"), not re.search(r"_q(\[\d+\])?$", n), len(n)


names = {}
for n, v in nets.items():
    for i, b in enumerate(v["bits"]):
        if isinstance(b, int) and (b not in names or rank(n) < rank(names[b][0])):
            names[b] = (n, i)

# async2sync turns an asynchronous reset into a mux behind the register: take the name after it
for c in cells.values():
    if c["type"] == "$mux" and c["connections"]["S"] == bits(a.reset):
        for x, y in zip(c["connections"]["B"], c["connections"]["Y"]):
            if isinstance(x, int) and y in names and "$auto$async2sync" in names.get(x, ("$auto$async2sync",))[0]:
                names[x] = names[y]

def closed_net(tag, opens):
    """net: none of `opens` is 1 and the block is out of reset"""
    any_open, closed, live = new(), new(), new()
    cell(f"{tag}_any", "$reduce_or", {"A_SIGNED": 0, "A_WIDTH": len(opens), "Y_WIDTH": 1}, {"A": opens, "Y": any_open})
    cell(f"{tag}_not", "$not", {"A_SIGNED": 0, "A_WIDTH": 1, "Y_WIDTH": 1}, {"A": any_open, "Y": closed})
    cell(f"{tag}_live", "$and", {"A_SIGNED": 0, "B_SIGNED": 0, "A_WIDTH": 1, "B_WIDTH": 1, "Y_WIDTH": 1},
         {"A": closed, "B": bits(a.reset), "Y": live})
    # was open, is closed: the cover tasks show that this happens, so the claims are not empty
    was, seen = new(), new()
    cell(f"{tag}_was", "$dff", {"WIDTH": 1, "CLK_POLARITY": 1}, {"CLK": bits(a.clock), "D": any_open, "Q": was}, outs=("Q",))
    cell(f"{tag}_closing", "$and", {"A_SIGNED": 0, "B_SIGNED": 0, "A_WIDTH": 1, "B_WIDTH": 1, "Y_WIDTH": 1},
         {"A": was, "B": live, "Y": seen})
    cell(f"{tag}_cover", "$cover", {}, {"A": seen, "EN": ["1"]}, outs=())
    return live


extra = [bits(s)[0] for s in a.or_open.split(",") if s]
live_of = {}  # clock net -> "this clock is stopped"
if a.gate:
    wires = {}
    for name, c in list(cells.items()):
        if c["type"] != "tc_clk_gating":
            continue
        k = c["connections"]
        if re.search(a.gate, name):
            print(f"gate_check: gate {name}")
            live_of[k["clk_o"][0]] = closed_net("gate%d" % len(live_of), k["en_i"] + k["test_en_i"] + extra)
        wires[k["clk_o"][0]] = k["clk_i"][0]
        del cells[name]
    assert live_of, "no clock gate matches"
else:
    live_of[None] = closed_net("gate0", [bits(s)[0] for s in a.open.split(",")] + extra)

checked = skipped = 0
used = set()
for name, c in list(cells.items()):
    if not re.fullmatch(r"\$_?[a-z]*dff[a-z]*_?.*|\$dlatch.*|\$mem.*", c["type"], re.I):
        continue
    if re.fullmatch(r"gate\d+_was", name) or name.startswith("$auto$async2sync"):
        continue  # added above; added by async2sync in front of an assertion; the design's registers keep their own cell names
    assert c["type"] == "$dff", f"unexpected register type {c['type']} ({name}): run async2sync; dffunmap; memory_map first"
    live = live_of.get(c["connections"]["CLK"][0] if a.gate else None)
    if live is None:
        continue  # not behind the gate under test
    dd, qq = [], []
    for x, y in zip(c["connections"]["D"], c["connections"]["Q"]):
        n = "%s[%d]" % names[y]
        hit = [s for s in a.skip if re.search(s, n)]
        used.update(hit)
        if hit:
            skipped += 1
        elif not a.only or re.search(a.only, n):
            dd.append(x)
            qq.append(y)
    if not dd:
        continue
    checked += len(dd)
    eq = new()
    label = re.sub(r"[^A-Za-z0-9_.]", "_", names[qq[0]][0])
    cell(f"hold_eq_{label}_{checked}", "$eq", {"A_SIGNED": 0, "B_SIGNED": 0, "A_WIDTH": len(dd), "B_WIDTH": len(dd), "Y_WIDTH": 1},
         {"A": dd, "B": qq, "Y": eq})
    cell(f"hold_{label}_{checked}", "$assert", {}, {"A": eq, "EN": live}, outs=())
assert checked, "no registers found"
assert used == set(a.skip), f"--skip pattern matches nothing: {set(a.skip) - used}"
if a.gate:
    def ungated(b):
        while b in wires:
            b = wires[b]
        return b
    for c in cells.values():
        for p, b in c["connections"].items():
            c["connections"][p] = [ungated(x) for x in b]
    for n in list(nets):
        nets[n]["bits"] = [ungated(x) for x in nets[n]["bits"]]
json.dump(d, open(a.dst, "w"))
print(f"gate_check: {a.top}: {checked} register bits checked, {skipped} skipped")
