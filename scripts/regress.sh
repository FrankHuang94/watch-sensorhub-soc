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
#   sleep            test_wsh_sleep             clock gates (Phase 11); attach: JTAG halts a sleeping chip
#   flash boot       strap pin high, JTAG idle (Phase 10): hub demo and watchdog test from the
#                    simulated SPI flash; missing/empty/corrupted flash each report their error
#   Croc             Croc's own firmware tests (not with --quick)
#   unit             scripts/run_unit_tests.sh (not with --no-unit)
#   gate level       with --gl: reset/periph/se/vad/watchdog firmware and flash boot on the synthesized
#                    netlist (yosys/out; run yosys/run_synthesis.sh --synth first)
# Usage: scripts/regress.sh [--quick] [--no-unit] [--no-build] [--gl] [--only <name>[,<name>...]]
# JOBS=<n> simulations run at the same time (default 4).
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
want() { [[ -z $ONLY || ,$ONLY, == *",$1,"* ]]; }
SIM=$ROOT/verilator/obj_dir_rtl/Vtb_croc_soc

if [[ $BUILD == 1 ]]; then
  echo "== build firmware and RTL simulation"
  make -C sw -j4 >"$OUT/build_sw.log" 2>&1 || { echo "firmware build failed (build/regress/build_sw.log)"; exit 1; }
  (cd verilator && ./run_verilator.sh --build) >"$OUT/build_rtl.log" 2>&1 ||
    { echo "RTL build failed (build/regress/build_rtl.log)"; exit 1; }
fi

# soc_test <name> <hex relative to sw/bin> <success pattern> [plusargs...]: runs in the background,
# at most $JOBS simulations at a time; collect waits for them and records the results in order
JOBS=${JOBS:-4}
declare -a NAMES=()
slot() { while (($(jobs -rp | wc -l) >= JOBS)); do wait -n; done; }
soc_test() {
  local name=$1 hex=$2 pat=$3; shift 3
  want "$name" || return 0
  slot
  NAMES+=("$name"); rm -f "$OUT/$name.result"
  (
    t0=$SECONDS
    (cd verilator && timeout 1800 "$SIM" +binary=../sw/bin/$hex.hex +nowave "$@") >"$OUT/$name.log" 2>&1
    if grep -q "$pat" "$OUT/$name.log" && ! grep -qE "\[(TB|FLASH)\] (SPI|selected|unknown)" "$OUT/$name.log"; then
      echo "PASS $((SECONDS - t0)) s"
    else
      echo "FAIL $(grep -E 'FAIL|Error|fatal' "$OUT/$name.log" | head -1)"
    fi >"$OUT/$name.result"
  ) &
}
collect() {
  wait
  local n v d
  for n in "${NAMES[@]}"; do
    read -r v d <"$OUT/$n.result" || { v=FAIL; d="no result"; }
    record "$n" "$v" "$d"
  done
  NAMES=()
}

# image <program>: flash image of sw/bin/<program>.hex as build/flash/<basename>.hex
image() { scripts/make_flash_image.py "sw/bin/$1.hex" -o "build/flash/$(basename "$1")" >>"$OUT/flash_images.log" ||
          { echo "flash image failed: $1"; exit 1; }; }
: >"$OUT/flash_images.log"
for p in wsh/hub test/test_wsh_wdt test/test_wsh_reset; do image $p; done

# boot from SPI flash, strap pin high (Phase 10). The bad-image cases must report their own error
# code, start nothing, and still let JTAG load and run test_wsh_reset.
flash_tests() {
  local pre=$1 f="+flash_boot +flash=../build/flash"
  soc_test ${pre}flash_wdt     test/test_wsh_wdt   "SUCCESS (booted from flash" $f/test_wsh_wdt.hex +flash_asleep
  soc_test ${pre}flash_retry   test/test_wsh_reset "SUCCESS (booted from flash" $f/test_wsh_reset.hex +flash_flip=500 +flash_flips=2
  soc_test ${pre}flash_none0   test/test_wsh_reset "$OK" +flash_boot +flash_missing=0 +expect_boot_error=1
  soc_test ${pre}flash_none1   test/test_wsh_reset "$OK" +flash_boot +flash_missing=1 +expect_boot_error=1
  soc_test ${pre}flash_empty   test/test_wsh_reset "$OK" +flash_boot +expect_boot_error=2
  soc_test ${pre}flash_marker  test/test_wsh_reset "$OK" $f/test_wsh_reset.hex +flash_flip=0 +expect_boot_error=3
  soc_test ${pre}flash_length  test/test_wsh_reset "$OK" $f/test_wsh_reset.hex +flash_flip=7 +expect_boot_error=4
  soc_test ${pre}flash_length2 test/test_wsh_reset "$OK" $f/test_wsh_reset.hex +flash_flip=5 +expect_boot_error=4
  soc_test ${pre}flash_start   test/test_wsh_reset "$OK" $f/test_wsh_reset.hex +flash_flip=8 +expect_boot_error=5
  soc_test ${pre}flash_corrupt test/test_wsh_reset "$OK" $f/test_wsh_reset.hex +flash_flip=500 +expect_boot_error=5
}

# the end-to-end demo is the longest run (~7 min): start it first, once started by JTAG (hub) and
# once booted from flash with JTAG idle (hub_flash). Both must equal the golden models.
hub_test() {
  local name=$1; shift
  want "$name" || return 0
  slot
  NAMES+=("$name"); rm -f "$OUT/$name.result"
  (
    t0=$SECONDS
    (cd verilator && timeout 3600 "$SIM" +binary=../sw/bin/wsh/hub.hex +nowave \
        +imu_file=../build/hub/imu.hex +imu_n="$IMU_N" +ppg_file=../build/hub/ppg.hex +ppg_n="$PPG_N" \
        +mic_file=../build/hub/audio.hex +mic_n="$MIC_N" "$@") >"$OUT/$name.log" 2>&1
    if grep -q "$OK" "$OUT/$name.log" && ! grep -qE "\[(TB|FLASH)\] (SPI|selected|unknown)" "$OUT/$name.log" &&
       scripts/check_hub.py "$OUT/$name.log" --md "build/hub/$name.md" >"$OUT/${name}_check.log"; then
      echo "PASS $((SECONDS - t0)) s; $(grep -m1 'CPU asleep' "build/hub/$name.md" | cut -d'|' -f3)"
    else
      echo "FAIL $(grep -hE 'FAIL' "$OUT/${name}_check.log" "$OUT/$name.log" 2>/dev/null | head -1)"
    fi >"$OUT/$name.result"
  ) &
}
OK="Simulation finished: SUCCESS"
if want hub || want hub_flash; then
  echo "== hub demo (background)"
  python3 -m model.hub_scenario --out build/hub >"$OUT/hub_scenario.log"
  read -r IMU_N PPG_N MIC_N < <(sed -E 's/[a-z_]+=//g' "$OUT/hub_scenario.log")
  hub_test hub
  hub_test hub_flash +flash_boot +flash=../build/flash/hub.hex
fi

echo "== SoC firmware tests"
soc_test reset    test/test_wsh_reset  "$OK"
soc_test periph   test/test_wsh_periph "$OK"
soc_test se       test/test_wsh_se     "$OK"
soc_test vad      test/test_wsh_vad    "$OK"
soc_test watchdog test/test_wsh_wdt    "SUCCESS (after a watchdog reset"
soc_test sleep    test/test_wsh_sleep  "$OK"
soc_test attach   test/test_wsh_sleep  "attached to a sleeping chip" +attach_sleeping
flash_tests ""
if [[ $QUICK == 0 ]]; then
  for t in helloworld test/test_clint test/test_compute test/test_gpio test/test_interrupts \
           test/test_obi_timer test/test_soc_ctrl test/test_uart; do
    soc_test "croc_$(basename "$t")" "$t" "$OK"
  done
fi

if [[ $GL == 1 ]]; then
  echo "== gate-level firmware tests (synthesized netlist)"
  if [[ $BUILD == 1 ]]; then
    collect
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
  soc_test gl_sleep    test/test_wsh_sleep  "$OK"
  soc_test gl_attach   test/test_wsh_sleep  "attached to a sleeping chip" +attach_sleeping
  flash_tests gl_
  SIM=$SIM_RTL
fi

collect

if [[ $UNIT == 1 && -z $ONLY ]]; then
  echo "== unit tests"
  if scripts/run_unit_tests.sh >"$OUT/unit.log" 2>&1; then record unit PASS ""; else record unit FAIL "build/regress/unit.log"; fi
fi

echo "== summary"
printf '%s\n' "${RES[@]}"
[[ $rc == 0 ]] && echo "REGRESSION PASS" || echo "REGRESSION FAIL"
exit $rc
