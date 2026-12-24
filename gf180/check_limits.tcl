# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Edges and loads of every pin of the routed chip against the limits in the foundry's own libraries,
# with extracted wires. Outside those limits a library's delays are extrapolated, so timing sign-off means
# nothing there. (croc_chip.sdc sets tighter design targets, which a few long nets miss harmlessly.)
# Usage: NETLIST=<v> SPEF=<spef> CORNER=ss_125C_3v00 sta -exit gf180/check_limits.tcl
set R $::env(PDK_ROOT)/gf180mcuD/libs.ref
set corner $::env(CORNER)
set io [string map {3v00 2v97 3v60 3v63} $corner]
foreach lib [list gf180mcu_fd_sc_mcu7t5v0/lib/gf180mcu_fd_sc_mcu7t5v0__$corner.lib \
                  gf180mcu_fd_ip_sram/lib/gf180mcu_fd_ip_sram__sram512x8m8wm1__$corner.lib \
                  gf180mcu_fd_io/lib/gf180mcu_fd_io__$io.lib] { read_liberty $R/$lib }
read_verilog $::env(NETLIST)
link_design croc_chip
create_clock -name clk_sys -period 100.0 [get_ports clk_i]
create_clock -name clk_jtg -period 200.0 [get_ports jtag_tck_i]
create_clock -name clk_rtc -period 200.0 [get_ports ref_clk_i]
set_propagated_clock [all_clocks]
set_case_analysis 0 [get_ports testmode_i]
set_input_transition 1.0 [all_inputs]
set_load 15.0 [all_outputs]
read_spef $::env(SPEF)
report_check_types -max_slew -max_capacitance -violators
set s [sta::max_slew_violation_count]; set c [sta::max_capacitance_violation_count]
puts "LIMITS [expr {$s + $c ? "FAIL" : "PASS"}] $corner: $s slew, $c load violations against the library limits"
