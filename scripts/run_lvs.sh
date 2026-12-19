#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 7: whole-chip LVS (layout vs. schematic) with IHP's KLayout deck.
#   layout     : klayout/out/croc.gds.gz (unsealed; the seal ring has no devices)
#   schematic  : openroad/out/croc_lvs.v -> SPICE by scripts/verilog2spice.py, with the
#                EZ130 standard-cell CDL (scripts/fetch_pdk_extras.sh), the SRAM CDL and
#                the IO CDL from the PDK.
# Two workarounds for KLayout's SPICE reader, applied to local copies in build/lvs/inc:
#   - it ends an .INCLUDE path at the first '-', so includes are short relative names;
#   - the IO CDL writes poly resistors as "$[res_rppd]"; the deck expects "rppd".
# Usage: scripts/run_lvs.sh [--mode deep|flat]   (default deep). Results: build/lvs/run/.
# Runtime ≈ 1-2 h on 4 vCPUs. Exit status is the runner's.
set -euo pipefail
cd "$(dirname "$0")/.."
MODE=deep
[[ "${1:-}" == "--mode" ]] && MODE="$2"
[[ -f openroad/out/croc_lvs.v && -f klayout/out/croc.gds.gz ]] || {
    echo "missing openroad/out/croc_lvs.v or klayout/out/croc.gds.gz (run backend + finishing)"; exit 1; }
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

rm -rf "$OUT/run"; mkdir -p "$OUT/run"
python3 ihp13/sg13cmos5l/libs.tech/klayout/tech/lvs/run_lvs.py \
    --layout=klayout/out/croc.gds.gz --netlist="$OUT/croc_chip.cdl" \
    --topcell=croc_chip --run_dir="$OUT/run" --run_mode="$MODE"
