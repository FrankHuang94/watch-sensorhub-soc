#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 on GF180MCU: RTL to netlist with the same Yosys script as the IHP flow. Default is the
# delay recipe: the 5 V cells are slow at 3.3 V and the slot has room. WSH_SYN_ABC=area gives the IHP
# flow's recipe, for a like-for-like area comparison. Output in build/gf180/syn/out: croc_yosys.v
# (hierarchical, for timing and simulation) and croc_flat.v (for layout)
# Usage: gf180/run_synthesis.sh       (WSH_SYN_PERIOD_PS, WSH_SYN_ABC as in yosys/)
set -euo pipefail
cd "$(dirname "$0")/.."
export PDK_ROOT=${PDK_ROOT:-/foss/pdks} WS_TEMPLATE=${WS_TEMPLATE:-/foss/tools/gf180/template}
export WSH_TECH=gf180 WSH_SYN_DIR=${WSH_SYN_DIR:-$PWD/build/gf180/syn} WSH_FLIST=$PWD/build/gf180/croc.flist
export WSH_SYN_PERIOD_PS=${WSH_SYN_PERIOD_PS:-40000}
export WSH_SYN_ABC=${WSH_SYN_ABC:-delay}
mkdir -p "$WSH_SYN_DIR"
bender script flist-plus -t asic -t gf180 -t rtl -t synthesis \
    -D VERILATOR=1 -D SYNTHESIS=1 -D COMMON_CELLS_ASSERTS_OFF=1 > "$WSH_FLIST"
cd yosys
yosys -c scripts/yosys_synthesis.tcl > "$WSH_SYN_DIR/yosys.log" 2>&1 || { tail -n 20 "$WSH_SYN_DIR/yosys.log"; exit 1; }
yosys -c ../gf180/flatten.tcl > "$WSH_SYN_DIR/flatten.log" 2>&1 || { tail -n 20 "$WSH_SYN_DIR/flatten.log"; exit 1; }
python3 ../gf180/reset_tree.py "$WSH_SYN_DIR/out/croc_flat.v"
grep -A1 "Chip area for top" "$WSH_SYN_DIR/reports/croc_area_logic.rpt"
