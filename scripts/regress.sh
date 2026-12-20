#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 SoC regression (Phase 5): firmware on the full chip in Verilator.
#   reset values     sw/test/test_wsh_reset.c   every readable register = docs/regmap.yml
#   peripherals      test_wsh_periph, test_wsh_se, test_wsh_vad (each block against its model)
#   watchdog         test_wsh_wdt               kick, bark IRQ + wake event, bite -> SoC reset -> restart
#   end to end       sw/wsh/hub.c + scripts/check_hub.py: steps, wrist raise, BPM, VAD wake
#                    equal the golden models; CPU sleep >= 90 %; wake latencies
#   Croc             Croc's own firmware tests (not with --quick)
#   unit             scripts/run_unit_tests.sh (not with --no-unit)
#   gate level       with --gl: reset/periph/se/vad/watchdog firmware on the synthesized
#                    netlist (yosys/out; run yosys/run_synthesis.sh --synth first)
# Usage: scripts/regress.sh [--quick] [--no-unit] [--no-build] [--gl] [--only <name>]
# Logs: build/regress/<test>.log (read them with grep/tail). Exit 1 on any failure.
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
OUT=$ROOT/build/regress
QUICK=0; UNIT=1; BUILD=1; GL=0; ONLY=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --quick) QUICK=1 ;;
    --no-unit) UNIT=0 ;;
    --no-build) BUILD=0 ;;
    --gl) GL=1 ;;
    --only) ONLY=$2; shift ;;
    *) echo "unknown option $1"; exit 2 ;;
  esac
  shift
done
mkdir -p "$OUT"
declare -a RES=()
rc=0
record() { RES+=("$(printf '%-16s %-5s %s' "$1" "$2" "$3")"); [[ $2 == PASS ]] || rc=1; }
want() { [[ -z $ONLY || $ONLY == "$1" ]]; }
SIM=$ROOT/verilator/obj_dir_rtl/Vtb_croc_soc

if [[ $BUILD == 1 ]]; then
  echo "== build firmware and RTL simulation"
  make -C sw -j4 >"$OUT/build_sw.log" 2>&1 || { echo "firmware build failed (build/regress/build_sw.log)"; exit 1; }
  (cd verilator && ./run_verilator.sh --build) >"$OUT/build_rtl.log" 2>&1 ||
    { echo "RTL build failed (build/regress/build_rtl.log)"; exit 1; }
fi

# soc_test <name> <hex relative to sw/bin> <success pattern> [plusargs...]
soc_test() {
  local name=$1 hex=$2 pat=$3; shift 3
  want "$name" || return 0
  local t0=$SECONDS
  (cd verilator && timeout 1800 "$SIM" +binary=../sw/bin/$hex.hex +nowave "$@") >"$OUT/$name.log" 2>&1
  if grep -q "$pat" "$OUT/$name.log"; then
    record "$name" PASS "$((SECONDS - t0)) s"
  else
    record "$name" FAIL "$(grep -E 'FAIL|Error|fatal' "$OUT/$name.log" | head -1)"
  fi
}

# the end-to-end demo is the longest run (~7 min): start it first, in the background
HUB_PID=""
if want hub; then
  echo "== hub demo (background)"
  python3 -m model.hub_scenario --out build/hub >"$OUT/hub_scenario.log"
  read -r IMU_N PPG_N MIC_N < <(sed -E 's/[a-z_]+=//g' "$OUT/hub_scenario.log")
  t_hub=$SECONDS
  (cd verilator && timeout 3600 "$SIM" +binary=../sw/bin/wsh/hub.hex +nowave \
      +imu_file=../build/hub/imu.hex +imu_n="$IMU_N" +ppg_file=../build/hub/ppg.hex +ppg_n="$PPG_N" \
      +mic_file=../build/hub/audio.hex +mic_n="$MIC_N") >"$OUT/hub.log" 2>&1 &
  HUB_PID=$!
fi

echo "== SoC firmware tests"
OK="Simulation finished: SUCCESS"
soc_test reset    test/test_wsh_reset  "$OK"
soc_test periph   test/test_wsh_periph "$OK"
soc_test se       test/test_wsh_se     "$OK"
soc_test vad      test/test_wsh_vad    "$OK"
soc_test watchdog test/test_wsh_wdt    "SUCCESS (after a watchdog reset"
if [[ $QUICK == 0 ]]; then
  for t in helloworld test/test_clint test/test_compute test/test_gpio test/test_interrupts \
           test/test_obi_timer test/test_soc_ctrl test/test_uart; do
    soc_test "croc_$(basename "$t")" "$t" "$OK"
  done
fi

if [[ $GL == 1 ]]; then
  echo "== gate-level firmware tests (synthesized netlist)"
  if [[ $BUILD == 1 ]]; then
    (cd verilator && ./run_verilator.sh --build-netlist) >"$OUT/build_gl.log" 2>&1 ||
      { echo "netlist build failed (build/regress/build_gl.log)"; exit 1; }
  fi
  SIM_RTL=$SIM
  SIM=$ROOT/verilator/obj_dir_netlist_yosys/Vtb_croc_soc
  soc_test gl_reset    test/test_wsh_reset  "$OK"
  soc_test gl_periph   test/test_wsh_periph "$OK"
  soc_test gl_se       test/test_wsh_se     "$OK"
  soc_test gl_vad      test/test_wsh_vad    "$OK"
  soc_test gl_watchdog test/test_wsh_wdt    "SUCCESS (after a watchdog reset"
  SIM=$SIM_RTL
fi

if [[ -n $HUB_PID ]]; then
  echo "== waiting for the hub demo"
  wait "$HUB_PID"
  if grep -q "$OK" "$OUT/hub.log" && scripts/check_hub.py "$OUT/hub.log" --md build/hub/report.md >"$OUT/hub_check.log"; then
    record hub PASS "$((SECONDS - t_hub)) s; $(grep -m1 'CPU asleep' build/hub/report.md | cut -d'|' -f3)"
  else
    record hub FAIL "$(grep -E 'FAIL' "$OUT/hub_check.log" "$OUT/hub.log" 2>/dev/null | head -1)"
  fi
fi

if [[ $UNIT == 1 && -z $ONLY ]]; then
  echo "== unit tests"
  if scripts/run_unit_tests.sh >"$OUT/unit.log" 2>&1; then record unit PASS ""; else record unit FAIL "build/regress/unit.log"; fi
fi

echo "== summary"
printf '%s\n' "${RES[@]}"
[[ $rc == 0 ]] && echo "REGRESSION PASS" || echo "REGRESSION FAIL"
exit $rc
