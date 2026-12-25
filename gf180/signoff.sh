#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Sign-off of a finished gf180/run_layout.sh run: LibreLane's own checks from its metrics, clock
# crossings and library limits with extracted wires at three corners, and wafer.space's precheck on the final GDS.
# The precheck's Magic DRC cannot fail a chip (ERROR_ON_MAGIC_DRC is False there) and takes hours and > 5 GB on this
# one, so it is skipped unless MAGIC=1.
# Usage: [MAGIC=1] gf180/signoff.sh <tag> [--no-precheck]     Reports in build/gf180/signoff. Exit 1 on a failure.
set -uo pipefail
cd "$(dirname "$0")/.."
tag=${1:?run tag}; G=/foss/tools/gf180
RUN=$PWD/build/gf180/ll/runs/$tag OUT=$PWD/build/gf180/signoff
export PDK_ROOT=${PDK_ROOT:-/foss/pdks} PATH=$G/venv/bin:$PATH
mkdir -p "$OUT/precheck"; rc=0
F=$RUN/final
[[ -f $F/metrics.json ]] || { echo "run $tag has no final/: not finished"; exit 1; }
gds=$F/gds/croc_chip.gds   # filled and sealed; klayout_gds/ and mag_gds/ are the stream-outs before that
sha256sum "$gds" > "$OUT/gds.sha256"
exec > >(tee "$OUT/summary.txt")

python3 - "$F/metrics.json" "$RUN" <<'PY' || rc=1
import glob, json, sys
m = json.load(open(sys.argv[1])); bad = 0
# the metric reads 0 even when Magic was stopped half-way, so look for its closing line
logs = sorted(glob.glob(sys.argv[2] + "/*-magic-drc/magic-drc.log"))
magic_done = bool(logs) and "DRC Checking DONE" in open(logs[-1]).read()
zero = {"routing DRC (OpenROAD)": "route__drc_errors", "KLayout DRC": "klayout__drc_error__count",
        "KLayout antenna": "klayout__antenna_error__count", "KLayout density": "klayout__density_error__count",
        "LVS (Netgen)": "design__lvs_error__count", "power grid": "design__power_grid_violation__count",
        "disconnected pins (critical)": "design__critical_disconnected_pin__count",
        "XOR KLayout/Magic GDS": "design__xor_difference__count"}
for name, key in zero.items():
    v = m.get(key); ok = v == 0; bad += not ok
    print(f"{'PASS' if ok else 'FAIL' if v is not None else 'NOT RUN':7s} {name}: {v}")
print(f"INFO    Magic DRC (not required by wafer.space): {m.get('magic__drc_error__count') if magic_done else 'not completed'}")
for chk in ("setup", "hold"):
    pre = f"timing__{chk}__ws__corner:"
    ws = {k[len(pre):]: v for k, v in m.items() if k.startswith(pre)}
    ok = len(ws) == 9 and min(ws.values()) >= 0; bad += not ok
    worst = min(ws, key=ws.get) if ws else None
    print(f"{'PASS' if ok else 'FAIL':7s} {chk}, {len(ws)} of 9 corners, worst {worst}: {ws and round(ws[worst], 3)} ns")
    print("        " + ", ".join(f"{c} {v:.2f}" for c, v in sorted(ws.items())))
sys.exit(bool(bad))
PY

# LVS and the XOR cover the layout before fill and seal ring: tie the final GDS to it
python3 gf180/gds_diff.py "$F/klayout_gds/croc_chip.klayout.gds" "$gds" > "$OUT/gds_diff.log" 2>&1 || rc=1
grep -q "^GDS DIFF PASS" "$OUT/gds_diff.log" && echo "PASS    final GDS = checked layout + fill + seal ring" ||
  echo "FAIL    final GDS differs from the checked layout: $OUT/gds_diff.log"

# clock crossings, and every pin's edge and load against the foundry's library limits
for c in "tt_025C_3v30 nom" "ss_125C_3v00 max" "ff_n40C_3v60 min"; do
  read -r corner rcx <<< "$c"
  for chk in cdc limits; do
    log=$OUT/${chk}_$corner.log
    NETLIST=$(ls "$F"/nl/*.v) SPEF=$(ls "$F"/spef/"$rcx"_/*.spef 2>/dev/null || ls "$F"/spef/"$rcx"/*.spef) CORNER=$corner \
      sta -no_splash -exit gf180/check_$chk.tcl < /dev/null > "$log" 2>&1
    line=$(grep -E "^(CDC|LIMITS) (PASS|FAIL)" "$log") || line="$chk $corner did not run: $log"
    if [[ $line == *" PASS "* ]]; then echo "PASS    $line"; else echo "FAIL    $line"; rc=1; fi
  done
done

if [[ ${2:-} != --no-precheck ]]; then
  [[ ${MAGIC:-0} == 1 ]] && skip="" || skip="--skip Magic.DRC Checker.MagicDRC"
  commit=$(sed -n 's/^PDK_COMMIT ?= //p' $G/precheck/Makefile)
  (cd $G/precheck && PDK_ROOT=$PDK_ROOT/ciel/gf180mcu/versions/$commit PDK=gf180mcuD \
    python3 precheck.py --input "$gds" --slot 1x1 --top croc_chip --cob --dir "$OUT/precheck" \
    --output "$OUT/croc_chip.precheck.gds" $skip) < /dev/null > "$OUT/precheck.log" 2>&1
  if [[ $? == 0 ]]; then echo "PASS    wafer.space precheck (1x1, chip-on-board${skip:+; its informational Magic DRC skipped})"; else
    echo "FAIL    wafer.space precheck: $OUT/precheck.log"; grep -E "\[E\]" -A3 "$OUT/precheck.log" | head -12; rc=1; fi
fi
[[ $rc == 0 && ${2:-} != --no-precheck ]] && echo "SIGN-OFF PASS" || echo "SIGN-OFF INCOMPLETE OR FAILED"
exit $rc
