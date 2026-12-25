#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 on GF180MCU: netlist to signed-off GDS with LibreLane. Needs scripts/setup_gf180.sh and
# gf180/run_synthesis.sh. Runs land in build/gf180/ll/runs/<tag>.
# Usage: gf180/run_layout.sh <tag> [librelane options, e.g. --to OpenROAD.GlobalPlacement]
set -euo pipefail
cd "$(dirname "$0")/.."
tag=${1:?run tag}; shift
export PDK_ROOT=${PDK_ROOT:-/foss/pdks} G=/foss/tools/gf180
export PATH=$G/venv/bin:$PATH PYTHONPATH=$PWD/gf180/librelane/plugin
D=$PWD/build/gf180/ll
mkdir -p "$D"
ln -sfn "$PWD/gf180/librelane" "$D/cfg"
ln -sfn "${WS_TEMPLATE:-$G/template}" "$D/ws"
[[ $* == *--last-run* || $* == *--from* ]] || cp "${WSH_SYN_DIR:-build/gf180/syn}/out/croc_flat.v" "$D/netlist.v"
exec librelane "$D"/cfg/{slot_1x1,macros,sram_halo,config}.yaml --design-dir "$D" --manual-pdk \
    --pdk-root "$PDK_ROOT" --pdk gf180mcuD --scl gf180mcu_fd_sc_mcu7t5v0 --pad gf180mcu_fd_io \
    --run-tag "$tag" --condensed "$@"
