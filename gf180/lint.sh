#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Verilator lint of the GF180-specific RTL (clock cells, SRAM bank, chip top) inside the full chip.
# Croc's own files keep Croc's lint status; the shared WSH RTL is covered by scripts/lint_wsh.sh.
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/gf180/lint
SC=${PDK_ROOT:-/foss/pdks}/gf180mcuD/libs.ref/gf180mcu_fd_sc_mcu7t5v0/verilog/gf180mcu_fd_sc_mcu7t5v0.v
[[ -f $SC ]] || { echo "no PDK: run scripts/setup_gf180.sh"; exit 1; }
bender script flist-plus -t asic -t gf180 -t rtl -t synthesis \
    -D VERILATOR=1 -D SYNTHESIS=1 -D COMMON_CELLS_ASSERTS_OFF=1 > build/gf180/lint/croc.flist
{ echo '`define FUNCTIONAL'; cat "$SC"; } > build/gf180/lint/cells.v
# our flip-flop/clock-gate models replace the vendor's (which need UDPs)
python3 - build/gf180/lint/cells.v gf180/sim/gf180_cells_sim.sv <<'PY'
import re, sys
t = open(sys.argv[1]).read(); sim = open(sys.argv[2]).read()
used = set(re.findall(r"(gf180mcu_fd_sc_\w+?)_\d+ i_", "".join(open(f"gf180/{f}.sv").read() for f in ("tc_clk", "croc_chip"))))
ours = {re.sub(r"_\d+$", "", c) for c in re.findall(r"^`WSH_\w+\((\w+)\)", sim, re.M)}
out = ["`define FUNCTIONAL"]
for m in re.finditer(r"^`ifndef (GF180MCU_FD_SC_MCU7T5V0__\w+)_V\n(.*?)^`endif // \1_V", t, re.M | re.S):
    if re.sub(r"_(\d+|func)$", "", m[1].lower()) in used - ours: out.append(m[0])
chip = open("gf180/croc_chip.sv").read()   # cells without logic: supply pads, ID cells
for c in sorted(set(re.findall(r"(gf180mcu_(?:fd_io__dv\w+|ws_ip__\w+))", chip))): out.append(f"module {c}(); endmodule")
open(sys.argv[1], "w").write("\n".join(out) + "\n")
PY
out=$(verilator --lint-only -Wall -Wno-fatal -f build/gf180/lint/croc.flist rtl/wsh/wsh_lint.vlt gf180/lint.vlt \
      gf180/sim/gf180_cells_sim.sv build/gf180/lint/cells.v --top-module croc_chip 2>&1 | grep -E "^%(Warning|Error)")
ours=$(grep -E "^%Error|gf180/[a-z_]+\.sv" <<< "$out")
if [[ -n $ours ]]; then echo "FAIL gf180 chip"; head -20 <<< "$ours"; exit 1; fi
echo "PASS gf180 chip (tc_clk, tc_sram_impl, croc_chip in croc_chip)"
