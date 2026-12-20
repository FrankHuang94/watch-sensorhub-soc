# Copyright 2026 WSH-1 contributors
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# Fast pre-check of IHP's metal filler rules on a finished GDS (about 5 min, vs
# 4 h for the full deck). Usage: python3 klayout/scripts/fill_check.py <gds>
# Rules: MxFil.a1 (width >= 1.0), a2 (bbox <= 5), b (space >= 0.42), c (space to MetalN drawing >=0.42), off-grid (5 nm), non-Manhattan.
import klayout.db as db, sys
ly = db.Layout(); ly.read(sys.argv[1]); top = ly.top_cell(); um = lambda v: int(round(v / ly.dbu))
def reg(l, d):
    li = ly.find_layer(l, d)
    return db.Region() if li is None else db.Region(top.begin_shapes_rec(li))
for name, ln in [("M1", 8), ("M2", 10), ("M3", 30), ("M4", 50)]:
    f = reg(ln, 22); offg = sum(1 for p in f.each() for pt in p.each_point_hull() if pt.x % 5 or pt.y % 5)
    f = f.merged(); m = reg(ln, 0).merged()
    print(f"{name}Fil: shapes {f.count()} a1 {f.width_check(um(1.0)).count()} "
          f"a2 {f.with_bbox_max(um(5.001), None).count()} b {f.space_check(um(0.42)).count()} "
          f"c {m.separation_check(f, um(0.42)).count()} offgrid-pts {offg} "
          f"non-manh {f.non_rectilinear().count()}", flush=True)
