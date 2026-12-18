#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 6: power for three scenarios from simulated switching activity.
#   1. build the gate-level (Yosys netlist) simulation with SAIF tracing
#   2. run sw/wsh/power_s{1,2,3} (real-time rates, 20 ms window, CPU in wfi)
#   3. rescale each SAIF from the testbench clock (20 MHz) to the chip's 50 MHz:
#      the chip does the same work per cycle, so toggle rates scale with the clock
#   4. OpenROAD report_power (typical corner) on the synthesized netlist, with the
#      activity of every cell pin (scripts/saif_window.py + scripts/saif_to_pins.py)
# Output: build/power/s{1,2,3}.rpt and build/power/summary.md
# Usage: scripts/power.sh [--no-build]   (needs yosys/out from scripts' synthesis)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
OUT=$ROOT/build/power
MDIR=obj_dir_netlist_saif
mkdir -p "$OUT"

if [[ ${1:-} != --no-build ]]; then
  echo "== build gate-level simulation with SAIF tracing"
  make -C sw -j4 >"$OUT/build_sw.log" 2>&1
  (cd verilator && ./run_verilator.sh --flist-netlist >/dev/null 2>&1 &&
   verilator -Wno-fatal -Wno-style -Wno-BLKANDNBLK -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-WIDTHCONCAT \
     -Wno-ASCRANGE --binary -j 4 --timing --unroll-count 1 --unroll-stmts 1 --x-assign fast \
     --x-initial fast -O3 --trace-saif --autoflush --top tb_croc_soc --Mdir $MDIR \
     power_saif.vlt -f croc_netlist_yosys.f -f technology_netlist_yosys.f) >"$OUT/build_sim.log" 2>&1
fi

echo "== scenarios S1-S3: gate-level simulations (in parallel, ~10 min)"
for s in 1 2 3; do
  (cd verilator && timeout 2400 $MDIR/Vtb_croc_soc +binary=../sw/bin/wsh/power_s$s.hex +nowave \
     +saif="$OUT/s$s.raw.saif") >"$OUT/sim_s$s.log" 2>&1 &
done
wait
for s in 1 2 3; do
  grep -q "SAIF window end" "$OUT/sim_s$s.log" || { echo "S$s: no SAIF window (see $OUT/sim_s$s.log)"; exit 1; }
  # window start (testbench ns) in SAIF units (10 ps); testbench clock 50 ns -> chip clock 20 ns: x 0.4
  start_ns=$(grep -m1 "SAIF window start" "$OUT/sim_s$s.log" | sed -E 's/^@ *([0-9]+)ns.*/\1/')
  # net SAIF -> chip only, window, 50 MHz, reader-safe names (+ the same renaming of the
  # netlist the simulation used) -> per-cell-pin SAIF, which is what OpenSTA annotates
  python3 scripts/saif_window.py "$OUT/s$s.raw.saif" "$OUT/s$s.saif" --start $((start_ns * 100)) --scale 0.4 \
    --netlist yosys/out/netlist_debug.v "$OUT/netlist_power.v" > "$OUT/saif_s$s.log"
  python3 scripts/saif_to_pins.py "$OUT/s$s.saif" "$OUT/netlist_power.v" "$OUT/s$s.pins.saif" >> "$OUT/saif_s$s.log"
  rm -f "$OUT/s$s.raw.saif" "$OUT/s$s.saif"
  echo "== scenario S$s: power ($(tail -1 "$OUT/saif_s$s.log"))"
  (cd openroad && NETLIST="$OUT/netlist_power.v" STA_OUT="$OUT/sta_s$s" SAIF="$OUT/s$s.pins.saif" \
     SAIF_SCOPE=tb_croc_soc POWER_OUT="$OUT/s$s.rpt" \
     openroad -no_init -exit scripts/sta_synth.tcl) >"$OUT/power_s$s.log" 2>&1
done

python3 - "$OUT" <<'PY'
import re, sys
from collections import Counter
from pathlib import Path
out = Path(sys.argv[1])
names = {1: "S1 idle", 2: "S2 sensing", 3: "S3 listening"}
cols = ["WSH blocks", "CPU core", "Croc peripherals", "debug + JTAG", "SRAM", "clock pad", "other pads"]

def bucket(n):
    n = n.replace("\\", "")
    if n.startswith("pad_clk_i"):
        return "clock pad"
    if n.startswith("pad_jtag"):
        return "debug + JTAG"
    if n.startswith("pad_"):
        return "other pads"
    if "/i_user/" in n:
        return "WSH blocks"
    if "/i_core_wrap" in n:
        return "CPU core"
    if "i_dm_top" in n or "i_dmi_jtag" in n:
        return "debug + JTAG"
    if "gen_sram_bank" in n:
        return "SRAM"
    return "Croc peripherals"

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
text = ("Power in mW at 50 MHz, typical corner, gate-level switching activity (SAIF) over a 20 ms window,\n"
        "before layout (no clock tree, no wire capacitance). Pin annotation: " + "; ".join(ann) + "\n\n"
        + "\n".join(rows) + "\n")
(out / "summary.md").write_text(text)
print(text)
PY
