#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 8: power AFTER layout for the three scenarios of scripts/power.sh, on the
# routed netlist (openroad/out/croc.v: clock tree, buffers, multi-bit flops) with wires
# extracted by OpenRCX. Needs scripts/sim_routed.sh to have run once (it prepares the
# routed netlist and models) and build/signoff/sta_tt/croc.spef (scripts/signoff.sh).
# Output: build/power_routed/s{1,2,3}.rpt and summary.md
# Usage: scripts/power_routed.sh [--no-build] [--no-sim]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$PWD/build/power_routed
SPEF=$PWD/build/signoff/sta_tt/croc.spef
MDIR=obj_dir_routed_saif
BUILD=1; SIM=1
for a in "$@"; do case $a in --no-build) BUILD=0 ;; --no-sim) BUILD=0; SIM=0 ;; *) echo "unknown option $a"; exit 2 ;; esac; done
[[ -f build/routed/croc_routed.v && -f $SPEF ]] || { echo "run scripts/sim_routed.sh and the post-route STA first"; exit 1; }
mkdir -p "$OUT"
if [[ $BUILD == 1 ]]; then
  echo "== build routed-netlist simulation with SAIF tracing"
  (cd verilator && verilator -Wno-fatal -Wno-style -Wno-BLKANDNBLK -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
     -Wno-WIDTHCONCAT -Wno-ASCRANGE --binary -j 3 --timing --autoflush --unroll-count 1 --unroll-stmts 1 \
     --x-assign fast --x-initial fast -O3 --trace-saif --top tb_croc_soc --Mdir $MDIR power_saif.vlt \
     -f croc_netlist_routed.f -f technology_netlist_routed.f) >"$OUT/build_sim.log" 2>&1
fi
if [[ $SIM == 1 ]]; then
  echo "== scenarios S1-S3: routed-netlist simulations (in parallel)"
  for s in 1 2 3; do
    (cd verilator && timeout 5400 $MDIR/Vtb_croc_soc +binary=../sw/bin/wsh/power_s$s.hex +nowave \
       +saif="$OUT/s$s.raw.saif") >"$OUT/sim_s$s.log" 2>&1 &
  done
  wait
fi
for s in 1 2 3; do
  grep -q "SAIF window end" "$OUT/sim_s$s.log" || { echo "S$s: no SAIF window (see $OUT/sim_s$s.log)"; exit 1; }
  start_ns=$(grep -m1 "SAIF window start" "$OUT/sim_s$s.log" | sed -E 's/^@ *([0-9]+)ns.*/\1/')
  python3 scripts/saif_window.py "$OUT/s$s.raw.saif" "$OUT/s$s.saif" --start $((start_ns * 100)) --scale 0.4 \
    --inst i_croc_chip > "$OUT/saif_s$s.log"
  python3 scripts/saif_to_pins.py "$OUT/s$s.saif" build/routed/croc_routed.v "$OUT/s$s.pins.saif" \
    --scope i_croc_chip --strip 1 >> "$OUT/saif_s$s.log"
  echo "== scenario S$s: power ($(tail -1 "$OUT/saif_s$s.log"))"
  (cd openroad && SPEF="$SPEF" SAIF="$OUT/s$s.pins.saif" POWER_OUT="$OUT/s$s.rpt" \
     openroad -exit scripts/power_postroute.tcl) >"$OUT/power_s$s.log" 2>&1
done

python3 - "$OUT" <<'PY'
import re, sys
from collections import Counter
from pathlib import Path
out = Path(sys.argv[1])
names = {1: "S1 idle", 2: "S2 sensing", 3: "S3 listening"}
cols = ["clock tree", "shared flops + buffers", "WSH blocks", "CPU core", "Croc peripherals", "debug + JTAG",
        "SRAM", "clock pad", "other pads"]

def bucket(n):
    n = n.replace("\\", "")
    if n.startswith("pad_clk_i"):
        return "clock pad"
    if n.startswith(("pad_jtag", "clkbuf_")) and "jtag" in n:
        return "debug + JTAG"
    if n.startswith("pad_"):
        return "other pads"
    if n.startswith(("clkbuf", "clkload", "delaybuf")):
        return "clock tree"
    if "/i_user/" in n:
        return "WSH blocks"
    if "/i_core_wrap" in n:
        return "CPU core"
    if "i_dm_top" in n or "i_dmi_jtag" in n:
        return "debug + JTAG"
    if "gen_sram_bank" in n:
        return "SRAM"
    if n.startswith("i_croc_soc/"):
        return "Croc peripherals"
    return "shared flops + buffers"      # multi-bit flops merged by placement, repair buffers

rows = ["| Scenario | " + " | ".join(cols) + " | **Total** |", "|---" * (len(cols) + 2) + "|"]
for s in (1, 2, 3):
    c = Counter()
    for line in open(out / f"s{s}.rpt.inst"):
        p = line.split()
        if len(p) == 5 and re.match(r"^[0-9.e+-]+$", p[3]):
            c[bucket(p[4])] += float(p[3])
    tot = sum(c.values())
    rows.append(f"| {names[s]} | " + " | ".join(f"{c[k] * 1e3:.3f}" for k in cols) + f" | **{tot * 1e3:.3f}** |")
ann = [f"S{s}: " + " ".join((out / f"s{s}.rpt.annotation").read_text().split()) for s in (1, 2, 3)]
text = ("Power in mW at 50 MHz, typical corner (1.2 V, 25 C), routed netlist with OpenRCX wires and the real\n"
        "clock tree, gate-level switching activity (SAIF) over a 20 ms window. Pin annotation: "
        + "; ".join(ann) + "\n\n" + "\n".join(rows) + "\n")
(out / "summary.md").write_text(text)
print(text)
PY
