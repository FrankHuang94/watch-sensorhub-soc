#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Firmware on the GF180 chip netlist, driven through its pads: the synthesized flat netlist or the
# one written after routing (every buffer, hold and clock-tree cell included). Functional, no delays.
# Usage: gf180/sim_gate.sh <netlist.v> <tag> all | <test name> ...   (names: scripts/routed_tests.sh)
#        SAIF=1 builds with switching-activity tracing (gf180/power.sh). BUILD=0 reuses the binary. Tests run in parallel, JOBS at a time (default 4).
set -uo pipefail
cd "$(dirname "$0")/.."
src=$1 tag=$2; shift 2
OUT=$PWD/build/gf180/sim_$tag
R=${PDK_ROOT:-/foss/pdks}/gf180mcuD/libs.ref
SC=$R/gf180mcu_fd_sc_mcu7t5v0/verilog
mkdir -p "$OUT"
if [[ ${BUILD:-1} == 1 ]]; then
  python3 - "$src" "$OUT" "$SC/gf180mcu_fd_sc_mcu7t5v0.v" gf180/sim/gf180_cells_sim.sv <<'PY' || exit 1
import re, sys
from collections import Counter
src, out, lib, sim = sys.argv[1:]
simtext = open(sim).read()
ours = set(re.findall(r"^`WSH_\w+\((\w+)\)", simtext, re.M)) | set(re.findall(r"^module (gf180\w+)", simtext, re.M))
net = open(src).read()
used = Counter(re.findall(r"^\s*(gf180mcu_\w+)\s", net, re.M))
# cells without logic
phys = [c for c in used if re.search(r"__(fill|endcap|antenna|cor$|dvdd|dvss|brk)|_ws_ip__", c)]
net = re.sub(r"^\s*(?:%s)\s+(?:\\\S+|\w+)\s*\([^;]*\);\n" % "|".join(map(re.escape, phys)), "", net, flags=re.M)
open(out + "/netlist.v", "w").write(net)
bad = [c for c in used if re.search(r"__(s?dff|lat|icg)", c) and c not in ours]
if bad: sys.exit(f"no simulation model for {bad}: add to {sim}")
# vendor library: each cell sits between `ifndef X_V / `endif; keep the combinational ones used
t = open(lib).read()
keep = []
for m in re.finditer(r"^`ifndef (GF180MCU_FD_SC_MCU7T5V0__\w+)_V\n(.*?)^`endif // \1_V", t, re.M | re.S):
    keep.append((m[1].lower(), m[0]))
names = {c for c in used if "_fd_sc_" in c and c not in ours and c not in phys}
funcs = {re.sub(r"_\d+$", "", c) + "_func" for c in names}
sel = [b for n, b in keep if n in names or n in funcs]
open(out + "/cells.v", "w").write("`define FUNCTIONAL\n" + "\n".join(sel) + "\n")
print(f"{sum(used.values())} cells, {len(names)} vendor cell models, dropped (no logic): "
      f"{ {c: used[c] for c in phys} }")
PY
  (cd verilator && ./run_verilator.sh --flist-netlist > /dev/null 2>&1)
  sed -e "s|^../yosys/out/netlist_debug.v\$|$OUT/cells.v\n$PWD/gf180/sim/gf180_cells_sim.sv\n$OUT/netlist.v|" \
      -e 's|^+define+TARGET_NETLIST_YOSYS$|+define+TARGET_NETLIST_YOSYS\n+define+TARGET_NETLIST_ROUTED|' \
      verilator/croc_netlist_yosys.f > "$OUT/sim.f"
  [[ ${SAIF:-0} == 1 ]] && trace="--trace-saif --trace-underscore power_saif.vlt" || trace=""
  (cd verilator && verilator $trace -Wno-fatal -Wno-style -Wno-BLKANDNBLK -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC \
     -Wno-WIDTHCONCAT -Wno-ASCRANGE --binary -j 4 --timing --autoflush --unroll-count 1 --unroll-stmts 1 \
     --x-assign fast --x-initial fast -O3 --top tb_croc_soc --Mdir "$OUT/obj" -f "$OUT/sim.f") > "$OUT/build.log" 2>&1 ||
     { echo "build failed: $OUT/build.log"; grep -E "%Error|error:" "$OUT/build.log" | head -5; exit 1; }
fi
source scripts/routed_tests.sh   # table of tests (shared with the IHP chip), flash images
run() {
  local n p extra t0=$SECONDS
  IFS='|' read -r n p extra <<< "$1"
  # shellcheck disable=SC2086  # extra is a list of options
  (cd "$ROOTDIR/verilator" && timeout 7200 "$OUT/obj/Vtb_croc_soc" +binary=../sw/bin/$p.hex +nowave $extra) > "$OUT/$n.log" 2>&1
  if grep -q "Simulation finished: SUCCESS" "$OUT/$n.log" && ! grep -qE "FAIL|\[(TB|FLASH)\] (SPI|selected|unknown)" "$OUT/$n.log"; then
    echo "$n: PASS ($((SECONDS - t0)) s)"
  else
    echo "$n: FAIL ($(grep -E 'FAIL|Error|fatal' "$OUT/$n.log" | head -1))"; return 1
  fi
}
export -f run; export OUT ROOTDIR=$PWD
[[ ${1:-} == all ]] && set -- $(table | cut -d'|' -f1)
[[ $# == 0 ]] && exit 0
for t in "$@"; do table | grep "^$t|" || { echo "unknown test $t" >&2; exit 2; }; done |
  xargs -d '\n' -P "${JOBS:-4}" -I{} bash -c 'run "$1"' _ {}
