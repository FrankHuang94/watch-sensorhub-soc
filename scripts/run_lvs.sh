#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 7: whole-chip LVS (layout vs. schematic) with IHP's KLayout deck.
#   layout     : klayout/out/croc.gds.gz (unsealed; the seal ring has no devices), or the
#                file given with --layout. If its top cell wraps croc_chip (seal ring, fill),
#                croc_chip is dissolved into it and the top renamed: same geometry, and fill
#                or seal shapes that touch a wire then show up as shorts (Phase 8 sign-off
#                runs --layout klayout/out/croc.gapfilled.gds.gz, the released GDS).
#   schematic  : openroad/out/croc_lvs.v -> SPICE by scripts/verilog2spice.py, with the
#                EZ130 standard-cell CDL (scripts/fetch_pdk_extras.sh), the SRAM CDL and
#                the IO CDL from the PDK.
# Two workarounds for KLayout's SPICE reader, applied to local copies in build/lvs/inc:
#   - it ends an .INCLUDE path at the first '-', so includes are short relative names;
#   - the IO CDL writes poly resistors as "$[res_rppd]"; the deck expects "rppd".
# IHP's deck is copied to build/lvs/deck and patched (scripts/lvs_deck.patch):
#   - the RF-MOS model mapping skips no-op writes and its Netlist#purge when no RF
#     device exists (that purge alone ran > 4 h on this chip);
#   - WSH_LVS_FLATTEN / WSH_LVS_DROP / WSH_LVS_BLACKBOX (comma-separated) flatten
#     cells, drop cell instances from both netlists, or black-box cells.
# Scope (ADR 0011 item 10): the pad ring (IO pads, IO fillers/corners, bond pads) and the
# SRAM macros are foundry IP whose layout pins carry no labels this deck reads; their
# instances are dropped on both sides, so LVS checks every standard cell and every wire
# between them. The 4-bit flip-flops are double-height cells whose rails and wells only
# join in the parent, so they are flattened.
# Usage: scripts/run_lvs.sh [--mode deep|flat] [--layout <gds>]   (default deep). Results: build/lvs/run/.
# Runtime ≈ 15 min on 4 vCPUs, ≈ 3 GB. Exit status is the runner's.
set -euo pipefail
cd "$(dirname "$0")/.."
MODE=deep
LAYOUT=klayout/out/croc.gds.gz
while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)   MODE="$2"; shift 2 ;;
        --layout) LAYOUT="$2"; shift 2 ;;
        *) echo "unknown option $1"; exit 2 ;;
    esac
done
[[ -f openroad/out/croc_lvs.v && -f "$LAYOUT" ]] || {
    echo "missing openroad/out/croc_lvs.v or $LAYOUT (run backend + finishing)"; exit 1; }
[[ -f build/pdk_extra/ez130_8t.cdl ]] || scripts/fetch_pdk_extras.sh

OUT=build/lvs
mkdir -p "$OUT/inc"
cp build/pdk_extra/ez130_8t.cdl \
   ihp13/sg13g2/ihp-sg13g2/libs.ref/sg13g2_sram/cdl/RM_IHPSG13_1P_1024x64_c2_bm_bist.cdl \
   ihp13/sg13cmos5l/libs.ref/sg13cmos5l_io/cdl/sg13cmos5l_io.cdl "$OUT/inc/"
sed -i -E 's/\$\[res_([a-z0-9]+)\]/\1/g' "$OUT/inc/sg13cmos5l_io.cdl"

python3 scripts/verilog2spice.py openroad/out/croc_lvs.v "$OUT/croc_chip.cdl" --top croc_chip \
    --cdl "$OUT/inc/ez130_8t.cdl" \
    --cdl "$OUT/inc/RM_IHPSG13_1P_1024x64_c2_bm_bist.cdl" \
    --cdl "$OUT/inc/sg13cmos5l_io.cdl" \
    --tie VNW=VDD --tie VPW=VSS > "$OUT/verilog2spice.log"
sed -i -E 's#^\.INCLUDE .*/([^/]+\.cdl)$#.INCLUDE inc/\1#' "$OUT/croc_chip.cdl"

rm -rf "$OUT/deck"
cp -rL ihp13/sg13cmos5l/libs.tech/klayout/tech/lvs "$OUT/deck"
(cd "$OUT/deck" && patch -s -p1 < ../../../scripts/lvs_deck.patch)

rm -rf "$OUT/run"; mkdir -p "$OUT/run"

python3 - "$LAYOUT" "$OUT/croc_lvs_layout.gds" <<'PY'
import sys
import klayout.db as db
ly = db.Layout()
ly.read(sys.argv[1])
top = ly.top_cell()
if top.name != "croc_chip":
    chip = [i for i in top.each_inst() if i.cell.name == "croc_chip"]
    assert len(chip) == 1, f"{top.name} does not wrap exactly one croc_chip"
    chip[0].flatten(1)
    ly.cell("croc_chip").delete()
    print(f"LVS layout: {sys.argv[1]}, croc_chip dissolved into {top.name}")
    top.name = "croc_chip"
ly.write(sys.argv[2])
PY
WSH_LVS_FLATTEN="${WSH_LVS_FLATTEN-DFFRQ4X*}" \
WSH_LVS_DROP="${WSH_LVS_DROP-^sg13cmos5l_iopad,^sg13cmos5l_filler,^sg13cmos5l_corner,^bondpad,^RM_IHPSG13_}" \
python3 "$OUT/deck/run_lvs.py" \
    --layout="$OUT/croc_lvs_layout.gds" --netlist="$OUT/croc_chip.cdl" \
    --topcell=croc_chip --run_dir="$OUT/run" --run_mode="$MODE" \
    --purge --ignore_top_ports_mismatch
