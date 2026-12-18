# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 7: layout images of the final GDS, rendered headless by KLayout.
# Usage: klayout -b -r klayout/scripts/screenshots.py -rd gds=<file.gds> -rd lyp=<layers.lyp> \
#                -rd out=<dir> [-rd views="name:x1,y1,x2,y2;..."]   (coordinates in um)
import os

import pya

gds = globals().get("gds")
lyp = globals().get("lyp", "")
out = globals().get("out", "docs/img")
views = globals().get("views", "")
os.makedirs(out, exist_ok=True)

view = pya.LayoutView()
view.load_layout(gds, True)
if lyp:
    view.load_layer_props(lyp)
view.max_hier()
view.set_config("background-color", "#ffffff")
view.set_config("grid-visible", "false")
view.set_config("text-visible", "false")
cell = view.active_cellview().cell
bbox = cell.dbbox()

shots = [("chip", bbox)]
for spec in filter(None, views.split(";")):
    name, coords = spec.split(":")
    x1, y1, x2, y2 = (float(v) for v in coords.split(","))
    shots.append((name, pya.DBox(x1, y1, x2, y2)))

for name, box in shots:
    view.zoom_box(box)
    path = os.path.join(out, f"layout_{name}.png")
    view.save_image(path, 1600, 1600)
    print(f"wrote {path} ({box.width():.0f} x {box.height():.0f} um)")
