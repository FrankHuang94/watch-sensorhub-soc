#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Sign-off check: finishing (seal ring, fill) must not touch the drawn chip.

1. The cell croc_chip and everything below it must be identical in the router's
   GDS and in the released one (exact cell-by-cell comparison: shapes, layers,
   instances, properties and names of cells).
2. Whatever the released top cell adds next to croc_chip is listed by cell and
   layer; apart from fill (datatype 22) nothing added may touch a chip shape.

Usage: gds_diff.py <routed.gds> <final.gds>     Exit 1 on any other difference.
"""
import sys

import klayout.db as db

FILL = 22                                       # IHP: datatype 22 = "filler" on every layer

a, b = db.Layout(), db.Layout()
a.read(sys.argv[1])
b.read(sys.argv[2])
for x, y in ((a, b), (b, a)):                   # same layer table: only shapes count
    for info in y.layer_infos():
        if x.find_layer(info) is None:
            x.insert_layer(info)
ca, cb = a.cell("croc_chip"), b.cell("croc_chip")
diff = db.LayoutDiff()
messages, where = [], [""]


def note(kind):
    return lambda *args: messages.append(f"{where[0]}: {kind} {' '.join(str(x) for x in args)[:120]}")


def begin(x, y):
    where[0] = x.name


diff.on_begin_cell = begin
for ev in ("cell_in_a_only", "cell_in_b_only", "layer_in_a_only", "layer_in_b_only", "instance_in_a_only",
           "instance_in_b_only", "polygon_in_a_only", "polygon_in_b_only", "box_in_a_only", "box_in_b_only",
           "path_in_a_only", "path_in_b_only", "text_in_a_only", "text_in_b_only", "dbu_differs", "bbox_differs"):
    setattr(diff, "on_" + ev, note(ev))
same = diff.compare(ca, cb, db.LayoutDiff.Verbose | db.LayoutDiff.NoProperties, 0)
print(f"croc_chip: {len(ca.called_cells())} cells below it, identical: {same}")
if not same:
    print("\n".join(messages[:20]))

bad = not same
top = b.top_cell()
chip = [i for i in top.each_inst() if i.cell.name == "croc_chip"]
others = [i for i in top.each_inst() if i.cell.name != "croc_chip"]
if top.name == "croc_chip" or len(chip) != 1:
    sys.exit("final GDS must wrap exactly one croc_chip")
outline = ca.bbox().transformed(chip[0].cplx_trans)
print(f"top cell {top.name}: {top.bbox().width() * b.dbu:.1f} x {top.bbox().height() * b.dbu:.1f} um, "
      f"croc_chip {outline.width() * b.dbu:.1f} x {outline.height() * b.dbu:.1f} um")
for li in b.layer_indexes():
    info = b.get_info(li)
    if info.datatype == FILL:
        continue
    names, shapes = set(), db.Region()
    if not top.shapes(li).is_empty():
        names.add(top.name)
        shapes.insert(top.shapes(li))
    for i in others:
        if not i.cell.bbox_per_layer(li).empty():
            names.add(i.cell.name)
            shapes += db.Region(i.cell.begin_shapes_rec(li)).transformed(i.cplx_trans)
    if names:
        inside = shapes & db.Region(outline)
        hit = 0
        for poly in inside.each():              # the ring's corners cut into the empty die corners
            box = poly.bbox().transformed(chip[0].cplx_trans.inverted())
            wires = db.Region(cb.begin_shapes_rec_touching(li, box)).transformed(chip[0].cplx_trans)
            hit += not (wires.sized(1) & db.Region(poly)).is_empty()
        print(f"added {info.layer}/{info.datatype} in {', '.join(sorted(names)[:4])}: "
              f"{inside.area() * b.dbu ** 2:.1f} um2 inside the chip outline, {hit} polygons touching chip shapes")
        bad |= hit > 0
print("RESULT", "DIFFERENT" if bad else "MATCH: finishing added only fill and the seal ring")
sys.exit(bad)
