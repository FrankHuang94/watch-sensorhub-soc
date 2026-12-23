#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 8: post-route timing at the slow corner, 1.08 V / 125 C, for standard
# cells (EZ130 archive, scripts/fetch_pdk_extras.sh), SRAMs and pads (PDK submodules).
# In the report the slow corner carries the name "tt". Wires stay at typical RC: IHP
# ships one extraction rule file. Usage: scripts/sta_slow.sh [out dir]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(realpath -m "${1:-build/signoff/sta_ss}")
[[ -f build/pdk_extra/ez130_8t_ss_1p08v_125c.lib ]] || scripts/fetch_pdk_extras.sh
export WSH_STDCELL_TT_LIB=$PWD/build/pdk_extra/ez130_8t_ss_1p08v_125c.lib
export WSH_IO_TT_LIB=$PWD/ihp13/sg13cmos5l/libs.ref/sg13cmos5l_io/lib/sg13cmos5l_io_slow_1p08V_3p0V_125C.lib
# the slow twin of every SRAM library the flow loads
mkdir -p build/pdk_extra/sram_ss
for f in technology/lib/RM_IHPSG13*_typ_1p20V_25C.lib; do
    n=$(basename "$f" _typ_1p20V_25C.lib)_slow_1p08V_125C.lib
    ln -sf "$PWD/ihp13/sg13g2/ihp-sg13g2/libs.ref/sg13g2_sram/lib/$n" "build/pdk_extra/sram_ss/$n"
done
export WSH_SRAM_TT_LIBS="$PWD/build/pdk_extra/sram_ss/*.lib"
cd openroad
STA_OUT=$OUT openroad -exit scripts/sta_postroute.tcl
