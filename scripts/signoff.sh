#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 8: sign-off checks on the final layout, reports in build/signoff/.
#   timing (typical, fast and slow corner), static IR drop, "finishing changed nothing"
#   layout comparison, LVS on the finished GDS. One at a time: together they exceed 15 GB.
# Full DRC is separate (≈ 7 h): klayout/scripts/drc_resumable.py. Power: scripts/power_routed.sh.
# Usage: scripts/signoff.sh [--no-lvs]     Exit 1 if a check fails.
set -uo pipefail
cd "$(dirname "$0")/.."
GDS=klayout/out/croc.gapfilled.gds.gz
OUT=$PWD/build/signoff
mkdir -p "$OUT" build/logs
rc=0
verdict() { if [[ $1 == 0 ]]; then echo "PASS  $2"; else echo "FAIL  $2"; rc=1; fi; }

[[ -f build/pdk_extra/ez130_8t_ss_1p08v_125c.lib ]] || scripts/fetch_pdk_extras.sh
(cd openroad && WSH_SLOW_CORNER=1 STA_OUT="$OUT/sta" openroad -exit scripts/sta_postroute.tcl) > "$OUT/sta.log" 2>&1
grep "^STA" "$OUT/sta.log" > "$OUT/sta.txt"
# worst slack and total negative slack: a violation of a few ps must not round to 0.00 and pass
awk '/_(ws|tns)_ns/ && ($3 < 0 || $3 ~ /^-/ || $3 == "") {bad = 1} /_ws_ns/ {n++} /_tns_ns/ {t++}
     END {exit bad || n < 6 || t < 2}' "$OUT/sta.txt"
verdict $? "timing, three corners: $(grep "_ws_ns" "$OUT/sta.txt" | sed 's/STA //' | tr '\n' ' ')"
[[ $(awk '/antenna_nets/ {print $3}' "$OUT/sta.txt") == 0 ]]
verdict $? "antenna rule at every manufacturing step: $(awk '/antenna_nets/ {print $3}' "$OUT/sta.txt") nets above the limit"

(cd openroad && IR_OUT="$OUT/ir" openroad -exit scripts/ir_drop.tcl) > "$OUT/ir.log" 2>&1
grep -E "^IR net|Total power|Supply voltage|IR drop|Percentage" "$OUT/ir.log" > "$OUT/ir.txt"
rm -f "$OUT"/ir/*.csv
awk '/Percentage/ {n++; if ($4 > 2.5) bad = 1} END {exit bad || n < 2}' "$OUT/ir.txt"
verdict $? "static IR drop: $(awk '/Percentage/ {printf "%s %% ", $4}' "$OUT/ir.txt")(limit 2.5 % per net)"

python3 scripts/gds_diff.py klayout/out/croc.gds.gz "$GDS" > "$OUT/gds_diff.rpt" 2>&1
verdict $? "layout comparison: $(tail -1 "$OUT/gds_diff.rpt")"

if [[ ${1:-} != --no-lvs ]]; then
    scripts/run_lvs.sh --layout "$GDS" > "$OUT/lvs.log" 2>&1
    { echo "layout: $GDS (the released GDS)"
      grep -hE "Congratulations|Comparison mode|Forbidden Layer Check: PASSED$" build/lvs/run/*.log; } > "$OUT/lvs.txt"
    grep -q "Congratulations! Netlists match" "$OUT/lvs.txt"
    verdict $? "LVS on $GDS"
fi
sha256sum "$GDS" | tee "$OUT/gds.sha256"
exit $rc
