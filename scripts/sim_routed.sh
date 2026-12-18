#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 7: simulate firmware on the ROUTED chip (openroad/out/croc.v, written by
# the backend's finishing stage), pads included, with Verilator. Functional only:
# Verilator has no SDF/timing; post-route STA covers the delays.
# Usage: scripts/sim_routed.sh [--no-build] <firmware .hex relative to sw/bin> ...
#        e.g. scripts/sim_routed.sh test/test_wsh_se test/test_wsh_vad
# Logs: build/routed/<name>.log. Exit 1 if any run lacks "Simulation finished: SUCCESS".
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=build/routed
mkdir -p "$OUT"
BUILD=1
[[ ${1:-} == --no-build ]] && { BUILD=0; shift; }
[[ -f openroad/out/croc.v ]] || { echo "missing openroad/out/croc.v (run the backend first)"; exit 1; }
if [[ $BUILD == 1 ]]; then
  (cd verilator && ./run_verilator.sh --flist-netlist >/dev/null 2>&1)
  # Yosys-netlist file list, with the routed netlist instead of the synthesized one,
  # plus the pad and bond-pad models
  # physical-only cells (fillers, bond pads) have no logic: drop them
  python3 - openroad/out/croc.v "$OUT/croc_routed.v" $(ls technology/verilog/*.v | grep -vE "bondpad|sg13cmos5l_io") rtl/test/wsh_io_sim.sv <<'PY'
import re, sys
from collections import Counter
src, dst, models = sys.argv[1], sys.argv[2], sys.argv[3:]
known = set()
for m in models:
    known |= set(re.findall(r"^\s*module\s+(\w+)", open(m, errors="ignore").read(), re.M))
text = open(src).read()
dropped = Counter()
def keep(m):
    if m.group(1) in known or m.group(1) in ("module", "input", "output", "inout", "wire", "assign"):
        return m.group(0)
    dropped[m.group(1)] += 1
    return ""
text = re.sub(r"^\s*(\w+)\s+(?:\\\S+|\w+)\s*\((?:[^;]*)\);\n", keep, text, flags=re.M)
open(dst, "w").write(text)
print("dropped (no model, no logic):", dict(dropped))
PY
  sed -e 's|^../yosys/out/netlist_debug.v$|../rtl/test/wsh_io_sim.sv\n../build/routed/croc_routed.v|' \
      -e 's|^+define+TARGET_NETLIST_YOSYS$|+define+TARGET_NETLIST_YOSYS\n+define+TARGET_NETLIST_ROUTED|' \
      verilator/croc_netlist_yosys.f > verilator/croc_netlist_routed.f
  # flip-flop models Verilator can simulate (placement uses multi-bit flops; scripts/ez130_sim_models.py)
  python3 scripts/ez130_sim_models.py technology/verilog/ez130_8t.v "$OUT/ez130_8t_sim.v"
  sed 's|^../ihp13/pdk/verilog/ez130_8t.v$|../build/routed/ez130_8t_sim.v|' verilator/technology_netlist_yosys.f \
    > verilator/technology_netlist_routed.f
  grep -q ez130_8t_sim verilator/technology_netlist_routed.f || { echo "cell model path not replaced"; exit 1; }
  echo "== build routed-netlist simulation"
  (cd verilator && verilator -Wno-fatal -Wno-style -Wno-BLKANDNBLK -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
     -Wno-WIDTHCONCAT -Wno-ASCRANGE --binary -j 4 --timing --autoflush --unroll-count 1 --unroll-stmts 1 \
     --x-assign fast --x-initial fast -O3 --top tb_croc_soc --Mdir obj_dir_routed \
     -f croc_netlist_routed.f -f technology_netlist_routed.f) >"$OUT/build.log" 2>&1 ||
     { echo "build failed: $OUT/build.log"; tail -5 "$OUT/build.log"; exit 1; }
fi
rc=0
for t in "$@"; do
  n=$(basename "$t")
  t0=$SECONDS
  (cd verilator && timeout 3600 obj_dir_routed/Vtb_croc_soc +binary=../sw/bin/$t.hex +nowave) >"$OUT/$n.log" 2>&1
  if grep -q "Simulation finished: SUCCESS" "$OUT/$n.log"; then
    echo "$n: PASS ($((SECONDS - t0)) s) $(grep -E '\[WSH\] (PASS|.*match)' "$OUT/$n.log" | tail -1 | sed 's/.*\[UART\] //')"
  else
    echo "$n: FAIL ($(grep -E 'FAIL|Error' "$OUT/$n.log" | head -1))"; rc=1
  fi
done
exit $rc
