#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Sign-off check: finishing (seal ring, metal fill) must not touch the drawn chip.

LVS and the KLayout/Magic XOR cover the layout as streamed out after routing. This ties the
released GDS to it: without the cells that finishing added, both files must be identical cell
by cell, and the added cells may hold only fill (datatype 4) or lie outside the pad ring.

Usage: gds_diff.py <stream-out.gds> <final.gds>     Exit 1 on any other difference.
"""
import sys

import klayout.db as db

FILL = 4                                        # GF180MCU: datatype 4 = "dummy" on every fill layer

a, b = db.Layout(), db.Layout()
a.read(sys.argv[1])
b.read(sys.argv[2])
for x, y in ((a, b), (b, a)):                   # same layer table: only shapes count
    for info in y.layer_infos():
        if x.find_layer(info) is None:
            x.insert_layer(info)
ta, tb = a.top_cell(), b.top_cell()
bad = ta.name != tb.name
print(f"top cells {ta.name} / {tb.name}")

known = {c.name for c in a.each_cell()}
added = [i for i in tb.each_inst() if i.cell.name not in known]
pads = db.Region()                              # the drawn chip: everything the router placed
for i in ta.each_inst():
    pads.insert(i.bbox())
chip = db.Region(pads.bbox())
by_cell = {}
for i in added:
    by_cell.setdefault(i.cell.name, []).append(i)
for name, insts in sorted(by_cell.items()):
    layers, inside = [], 0
    for li in b.layer_indexes():
        cell = b.cell(name)
        if cell.bbox_per_layer(li).empty():
            continue
        info = b.get_info(li)
        layers.append(f"{info.layer}/{info.datatype}")
        if info.datatype != FILL:
            for i in insts:
                r = db.Region(cell.begin_shapes_rec(li)).transformed(i.cplx_trans)
                inside += (r & chip).count()
    bad |= inside > 0
    print(f"added {name}: {len(insts)} placements, layers {' '.join(layers)}; non-fill shapes over the chip: {inside}")
for i in added:
    i.delete()

diff, messages, where = db.LayoutDiff(), [], [""]


def note(kind):
    return lambda *args: messages.append(f"{where[0]}: {kind} {' '.join(str(x) for x in args)[:120]}")


def begin(x, y):
    where[0] = x.name


diff.on_begin_cell = begin
for ev in ("cell_in_a_only", "instance_in_a_only", "instance_in_b_only", "polygon_in_a_only", "polygon_in_b_only",
           "box_in_a_only", "box_in_b_only", "path_in_a_only", "path_in_b_only", "text_in_a_only", "text_in_b_only",
           "dbu_differs"):
    setattr(diff, "on_" + ev, note(ev))
same = diff.compare(ta, tb, db.LayoutDiff.Verbose | db.LayoutDiff.NoProperties, 0)
print(f"croc_chip without them: {len(ta.called_cells())} cells below it, identical: {same}")
if not same:
    print("\n".join(messages[:20]))
bad |= not same
print("GDS DIFF " + ("FAIL" if bad else "PASS"))
sys.exit(bad)
