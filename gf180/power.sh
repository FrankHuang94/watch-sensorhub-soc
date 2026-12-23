#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Power of the routed GF180 chip for the three scenarios of scripts/power.sh: gate-level switching
# activity over 20 ms at real sensor rates and a 10 MHz clock, extracted wires, typical corner.
# Usage: gf180/power.sh <layout run tag> [--no-build] [--no-sim]     Output in build/gf180/power.
set -euo pipefail
cd "$(dirname "$0")/.."
F=$PWD/build/gf180/ll/runs/${1:?run tag}/final; shift
OUT=$PWD/build/gf180/power SIMD=$PWD/build/gf180/sim_saif
export PDK_ROOT=${PDK_ROOT:-/foss/pdks}
NL=$F/nl/croc_chip.nl.v
mkdir -p "$OUT"
[[ $* == *--no-build* || $* == *--no-sim* ]] || SAIF=1 gf180/sim_gate.sh "$NL" saif
if [[ $* != *--no-sim* ]]; then
  for s in 1 2 3; do
    (cd verilator && timeout 7200 "$SIMD/obj/Vtb_croc_soc" +binary=../sw/bin/wsh/power_gf180_s$s.hex +nowave \
       +saif="$OUT/s$s.raw.saif") > "$OUT/sim_s$s.log" 2>&1 &
  done
  wait
fi
for s in 1 2 3; do
  grep -q "SAIF window end" "$OUT/sim_s$s.log" || { echo "S$s: no SAIF window (see $OUT/sim_s$s.log)"; exit 1; }
  start_ns=$(grep -m1 "SAIF window start" "$OUT/sim_s$s.log" | sed -E 's/^@ *([0-9]+)ns.*/\1/')
  # testbench clock 50 ns -> chip clock 100 ns: x 2
  python3 scripts/saif_window.py "$OUT/s$s.raw.saif" "$OUT/s$s.saif" --start $((start_ns * 100)) --scale 2 \
    --inst i_croc_chip > "$OUT/saif_s$s.log"
  python3 scripts/saif_to_pins.py "$OUT/s$s.saif" "$NL" "$OUT/s$s.pins.saif" \
    --scope i_croc_chip --strip 1 >> "$OUT/saif_s$s.log"
  NETLIST=$NL SPEF=$(ls "$F"/spef/nom*/*.spef) SAIF_IN=$OUT/s$s.pins.saif POWER_OUT=$OUT/s$s.rpt \
    /foss/tools/gf180/venv/bin/sta -no_splash -exit gf180/power.tcl < /dev/null > "$OUT/power_s$s.log" 2>&1
  echo "S$s: $(tr '\n' ' ' < "$OUT/s$s.rpt.annotation" | tr -s ' ')"
  grep -E "^(Group|Sequential|Combinational|Clock|Macro|Pad|Total)" "$OUT/s$s.rpt"
done
