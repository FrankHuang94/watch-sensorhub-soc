# Copyright 2026 WSH-1 contributors
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# WSH-1 (Phase 7, STATUS.md blocker B2): supplementary Metal1-4 fill.
#
# IHP's filler macro (sg13cmos5l_filler_Metal.lym) places fixed 1 um squares on a
# grid; in densely routed logic the free space is fragmented and few squares fit,
# so 800 um windows stay just under the 25 % MxFil.h coverage limit. This pass
# fills what the macro leaves, with shapes that follow the free space:
#   allowed = inside the seal ring
#             - (metal, pins and existing fill on that layer, grown by 0.42 um)
#             - Mx/23 no-fill, Mx/24 slit, 160/0 NoMetFiller   (same exclusions as IHP)
#   fill    = allowed, cut into <= 5 um pieces with 0.42 um gutters (Slt.c: metal
#             wider than 30 um needs slits), then opened by 0.5 um so every piece is
#             >= 1.0 um wide (MxFil.a1); pieces that still violate the 1.0 um width or
#             0.42 um space (MxFil.b) are removed.
# Each ~401 um tile only receives pieces (every k-th, spread out) until its coverage
# reaches TARGET; tiles already above it get none, so global and window maxima hold.
# Fill goes on datatype 22 (Mx:filler) in a new cell instanced in the top cell.
# Usage: python3 klayout/scripts/gap_fill.py <in.gds.gz> <out.gds.gz>

import sys
import time

import klayout.db as db

LAYERS = [("M1", 8), ("M2", 10), ("M3", 30), ("M4", 50)]
FILL_DT, NOFILL_DT, SLIT_DT = 22, 23, 24
SPACE, HALF_WIDTH, PIECE = 0.42, 0.50, 5.0
TARGET = 0.38          # per-tile coverage goal: MxFil.h >= 25 %, Mn.k <= 60 %, MFil.k <= 75 %

src, dst = sys.argv[1], sys.argv[2]
ly = db.Layout()
ly.read(src)
top = ly.top_cell()
dbu = ly.dbu
um = lambda v: int(round(v / dbu))


def region(layer, dt, box=None):
    li = ly.find_layer(layer, dt)
    if li is None:
        return db.Region()
    it = top.begin_shapes_rec(li) if box is None else top.begin_shapes_rec_touching(li, box)
    return db.Region(it)


seal = region(39, 0).merged()
inside = seal.holes()
bbox = inside.bbox()
step = um(PIECE + SPACE)
TILE_STEPS = 74                     # tiles of 74 grid steps (~401 um), edges on gutters
HALO = um(2.0)
GRID = um(0.005)                   # IHP drawing grid

fill_cell = ly.create_cell("wsh_gapfill")
top.insert(db.CellInstArray(fill_cell.cell_index(), db.Trans()))

for name, ln in LAYERS:
    t0 = time.time()
    li_out = ly.layer(ln, FILL_DT)
    shapes = area = 0
    tx = bbox.left
    while tx < bbox.right:
        ty = bbox.bottom
        while ty < bbox.top:
            tile = db.Box(tx, ty, tx + TILE_STEPS * step, ty + TILE_STEPS * step)
            win = tile.enlarged(HALO, HALO)
            used = (region(ln, 0, win) + region(ln, 2, win) + region(ln, FILL_DT, win)).merged()
            excl = (used.sized(um(SPACE)) + region(ln, NOFILL_DT, win) + region(ln, SLIT_DT, win)
                    + region(160, 0, win))
            # Grow the keep-out by one grid step and snap it to the 5 nm drawing grid:
            # some routing/pin shapes sit off-grid, and every fill vertex must be on it
            # (3.1 MxFil_Offgrid). Snapping moves an edge <= 2.5 nm, so 0.42 um holds.
            excl = excl.sized(GRID).snapped(GRID, GRID)
            allowed = (inside & db.Region(tile)) - excl
            grid = db.Region()
            for i in range(TILE_STEPS):
                for j in range(TILE_STEPS):
                    x0, y0 = tx + i * step, ty + j * step
                    grid.insert(db.Box(x0, y0, x0 + um(PIECE), y0 + um(PIECE)))
            fill = (allowed & grid).sized(-um(HALF_WIDTH)).sized(um(HALF_WIDTH)) & allowed
            # Width/space clean-up. Error markers are replaced by their bounding boxes
            # so the cut-outs stay Manhattan (an edge-pair polygon between two corners
            # is a quadrilateral with 45-degree-ish edges, which the deck flags).
            for _ in range(4):
                bad = fill.width_check(um(1.0)).polygons() + fill.space_check(um(SPACE)).polygons()
                if bad.is_empty():
                    break
                # (check edges end at computed, possibly off-grid points: snap the cut too)
                bad = db.Region([p.bbox() for p in bad.each()])
                cut = bad.sized(um(SPACE) + GRID).snapped(GRID, GRID)
                fill = (fill - cut).sized(-um(HALF_WIDTH)).sized(um(HALF_WIDTH))
            # Keep only Manhattan pieces that pass both checks on their own.
            fill = fill.rectilinear()
            fill = db.Region([p for p in fill.each()
                              if all(q.x % GRID == 0 and q.y % GRID == 0 for q in p.each_point_hull())])
            bad = fill.width_check(um(1.0)).polygons() + fill.space_check(um(SPACE)).polygons()
            if not bad.is_empty():
                fill = fill.not_interacting(bad.sized(1))
            # Add only what the tile needs to reach TARGET coverage, taking every
            # k-th piece so the added fill is spread evenly across the tile.
            have = (used & db.Region(tile)).area() / tile.area()
            need = (TARGET - have) * tile.area()
            if need > 0 and not fill.is_empty():
                pieces = sorted(fill.each(), key=lambda p: (p.bbox().center().x // um(20),
                                                            p.bbox().center().y))
                k = max(1, int(fill.area() / need))
                chosen = db.Region([p for idx, p in enumerate(pieces) if idx % k == 0])
                fill_cell.shapes(li_out).insert(chosen)
                shapes += chosen.count()
                area += chosen.area()
            ty += TILE_STEPS * step
        tx += TILE_STEPS * step
    print(f"{name}: {shapes} gap-fill shapes, {area * dbu * dbu / 1e6:.4f} mm2, "
          f"{time.time() - t0:.0f} s", flush=True)

ly.write(dst)
print(f"wrote {dst}")
