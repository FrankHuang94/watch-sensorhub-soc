# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Power grid: wafer.space's template grid plus one grid for the SRAM macros. The macro straps (Metal4)
# are the template's for the same SRAM in upright orientation; flipping does not move them in x.
proc wsh_sram_grid {} {
    define_pdn_grid -macro -cells gf180mcu_fd_ip_sram__sram512x8m8wm1 -name sram_macros \
        -starts_with POWER -halo "$::env(PDN_HORIZONTAL_HALO) $::env(PDN_VERTICAL_HALO)"
    add_pdn_connect -grid sram_macros -layers "$::env(PDN_VERTICAL_LAYER) $::env(PDN_HORIZONTAL_LAYER)"
    add_pdn_connect -grid sram_macros -layers "$::env(PDN_VERTICAL_LAYER) Metal3"
    add_pdn_stripe -grid sram_macros -layer Metal4 -width 2.36 -offset 1.18 -spacing 0.28 \
        -pitch 426.86 -starts_with GROUND -number_of_straps 2
    add_pdn_stripe -grid sram_macros -layer Metal4 -width 4.00 -offset 65.93 -spacing 0.28 \
        -pitch 50 -starts_with GROUND -number_of_straps 7
}
# the template's own file, minus its SRAM section (which names the template's instances)
set fh [open $::env(DESIGN_DIR)/ws/librelane/pdn/pdn_cfg.tcl]
set tpl [read $fh]
close $fh
eval [string range $tpl 0 [expr {[string first "puts \"\$::env(SRAM_DEFINE)\"" $tpl] - 1}]]
wsh_sram_grid
