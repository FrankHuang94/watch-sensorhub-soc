#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Verilator -Wall lint of every WSH-1 block on its own (waivers: rtl/wsh/wsh_lint.vlt).
# Usage: scripts/lint_wsh.sh [module ...]   (default: all blocks). Exit 1 on any warning.
set -uo pipefail
cd "$(dirname "$0")/.."
DEPS="rtl/wsh/wsh_lint.vlt rtl/wsh/wsh_regs_pkg.sv rtl/tech_cells_generic/tc_clk.sv
      rtl/common_cells/include/common_cells/registers.svh"
MODS=("$@")
[[ ${#MODS[@]} -eq 0 ]] && MODS=(wsh_clkctl wsh_pinmux wsh_aon_timer wsh_spi_host wsh_i2s_rx
                                 wsh_signal_engine wsh_vad)
rc=0
for m in "${MODS[@]}"; do
  f=rtl/wsh/$m.sv
  [[ -f $f ]] || continue
  extra=$(ls rtl/wsh/${m}_*.sv 2>/dev/null | grep -v _tb || true)
  out=$(verilator --lint-only -Wall -Irtl/common_cells/include -Irtl/wsh \
        rtl/wsh/wsh_lint.vlt rtl/wsh/wsh_regs_pkg.sv rtl/tech_cells_generic/tc_clk.sv \
        rtl/common_cells/fifo_v3.sv $extra $f --top-module "$m" 2>&1 | grep -E "^%(Warning|Error)")
  if [[ -n "$out" ]]; then echo "FAIL $m"; echo "$out" | head -20; rc=1; else echo "PASS $m"; fi
done
# Integration: our files inside the full SoC (Croc's own files keep Croc's lint status)
if [[ $# -eq 0 ]]; then
  (cd verilator && ./run_verilator.sh --flist >/dev/null 2>&1)
  out=$(cd verilator && verilator --lint-only -Wall -Wno-fatal -f croc_rtl.f ../rtl/wsh/wsh_lint.vlt \
        --top-module croc_soc 2>&1 | grep -E "^%(Warning|Error)" |
        grep -E "rtl/(wsh/|user_domain|user_pkg|croc_soc|test/wsh_)")
  if [[ -n "$out" ]]; then echo "FAIL soc-integration"; echo "$out" | head -20; rc=1
  else echo "PASS soc-integration (user_domain, user_pkg, croc_soc in croc_soc)"; fi
fi
exit $rc
