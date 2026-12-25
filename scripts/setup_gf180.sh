#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 9: extra tools and PDK for the GF180MCU port (ADR 0013). Run scripts/setup_cloud.sh
# first. Needs ~9 GB, so it is separate from the base toolchain. Everything is pinned:
#   LibreLane and its own matched OpenROAD, OpenSTA, Magic, Netgen and Yosys (Python packages),
#   gf180mcuD PDK (ciel), wafer.space's project template and precheck (git commits).
#
# Usage: scripts/setup_gf180.sh [--check]
set -uo pipefail
LL_VERSION=3.1.0
PDK_COMMIT=354ca965b3ea7bc881dc849e27f00d1e1d7a2376         # as in the project template
PDK_PRECHECK=18519922fbe66f4bb44388c662ab9bb1daa19f53       # as in the precheck
TEMPLATE_COMMIT=64d27127cdd64d12468e866a831aa6714f2be50a
PRECHECK_COMMIT=f4fd988132611075e1ddb874bc0feefbf37a0baf
export PDK_ROOT=/foss/pdks
G=/foss/tools/gf180                       # venv, template, precheck
LIBS=(gf180mcu_fd_sc_mcu7t5v0 gf180mcu_fd_io gf180mcu_fd_pr gf180mcu_fd_ip_sram)
bad=0
check() {
  local label=$1; shift
  local out; out=$("$@" 2>&1 | grep -v '^\s*$' | tail -n 1)
  if [[ ${PIPESTATUS[0]} -eq 0 && -n $out ]]; then printf "  %-10s %s\n" "$label" "$out"
  else printf "  %-10s MISSING\n" "$label"; bad=1; fi
}
do_check() {
  check librelane "$G/venv/bin/python3" -c 'import librelane; print("LibreLane", librelane.__version__)'
  check openroad  "$G/venv/bin/openroad" -version
  check magic     "$G/venv/bin/magic" --version
  check netgen    ls "$G/venv/bin/netgen"
  local c
  for c in $PDK_COMMIT $PDK_PRECHECK; do
    check pdk ls -d "$PDK_ROOT/ciel/gf180mcu/versions/$c/gf180mcuD"
  done
  check template git -C "$G/template" rev-parse HEAD
  check precheck git -C "$G/precheck" rev-parse HEAD
  [[ $bad == 0 ]] && echo "GF180 READY" || echo "GF180 NOT READY: run scripts/setup_gf180.sh"
  return $bad
}
[[ ${1:-} == --check ]] && { do_check; exit; }

mkdir -p "$G" "$PDK_ROOT"
export DEBIAN_FRONTEND=noninteractive
dpkg -s libglu1-mesa tcl-tclreadline libtk8.6 tk8.6 > /dev/null 2>&1 || {
  apt-get update -qq; apt-get install -y -qq --no-install-recommends libglu1-mesa tcl-tclreadline tk8.6 libtk8.6; } > /dev/null

[[ -x $G/venv/bin/librelane ]] || python3 -m venv "$G/venv"
"$G/venv/bin/pip" install -q --disable-pip-version-check "librelane[tools]==$LL_VERSION" qrcode==8.3.1 pillow==13.0.0 ||  # last two: for the precheck
  bad=1

for c in $PDK_PRECHECK $PDK_COMMIT; do    # the last one enabled becomes the default
  [[ -d $PDK_ROOT/ciel/gf180mcu/versions/$c/gf180mcuD/libs.ref/gf180mcu_fd_ip_sram ]] && continue
  "$G/venv/bin/ciel" enable "$c" --pdk-root "$PDK_ROOT" --pdk-family gf180mcu \
    "${LIBS[@]/#/-l}" > /dev/null || bad=1
done
"$G/venv/bin/ciel" enable "$PDK_COMMIT" --pdk-root "$PDK_ROOT" --pdk-family gf180mcu "${LIBS[@]/#/-l}" > /dev/null || bad=1

clone() {
  [[ "$(git -C "$G/$1" rev-parse HEAD 2>/dev/null)" == "$3" ]] && return
  rm -rf "${G:?}/$1"; git clone -q "https://github.com/wafer-space/$2" "$G/$1" && git -C "$G/$1" checkout -q "$3" || bad=1
}
clone template gf180mcu-project-template "$TEMPLATE_COMMIT"
clone precheck gf180mcu-precheck "$PRECHECK_COMMIT"
do_check
