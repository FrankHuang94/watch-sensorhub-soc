# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# GF180MCU replacement for yosys/scripts/init_tech.tcl (WSH_TECH=gf180, see gf180/run_synthesis.sh):
# 7-track 5 V foundry cells at 3.3 V, 1024x8 3.3 V SRAM macros, foundry pads.

set pdk_ref   $::env(PDK_ROOT)/gf180mcuD/libs.ref
set scl       gf180mcu_fd_sc_mcu7t5v0
set sram      gf180mcu_ocd_ip_sram__sram1024x8m8wm1
set tech_cells  [list $pdk_ref/$scl/lib/${scl}__tt_025C_3v30.lib]
set tech_macros [list $pdk_ref/gf180mcu_ocd_ip_sram/lib/${sram}__tt_025C_3v30.lib]
set tech_cell_tiehi [list ${scl}__tieh Z]
set tech_cell_tielo [list ${scl}__tiel ZN]

set lib_list [concat $tech_cells $tech_macros]
set liberty_args    [concat {*}[lmap lib $lib_list   {list -liberty $lib}]]
set tech_cells_args [concat {*}[lmap lib $tech_cells {list -liberty $lib}]]
foreach file $lib_list { yosys read_liberty -lib $file }
yosys read_verilog -lib $pdk_ref/gf180mcu_fd_io/verilog/gf180mcu_fd_io__blackbox.v
foreach file [glob $::env(WS_TEMPLATE)/ip/*/vh/*.v] { yosys read_verilog -lib $file }

# cells the PDK tells synthesis not to use (scan flops)
set dont_use_args [list]
set fh [open $::env(PDK_ROOT)/gf180mcuD/libs.tech/librelane/$scl/synth_exclude.cells]
foreach cell [split [string trim [read $fh]] "\n"] {
    if {$cell ne "" && ![string match "#*" $cell]} { lappend dont_use_args -dont_use $cell }
}
close $fh
set abc_constr ../gf180/abc.constr
