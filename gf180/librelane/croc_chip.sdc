# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Timing constraints for the GF180 chip. Same structure as openroad/src/constraints.sdc; clocks are
# slower because the 5 V cells run at 3.3 V.
set TCK_SYS $::env(CLOCK_PERIOD)
set TCK_JTG 200.0                    ;# 5 MHz
set TCK_RTC 200.0                    ;# 32.768 kHz in use
create_clock -name clk_sys -period $TCK_SYS [get_ports clk_i]
create_clock -name clk_jtg -period $TCK_JTG [get_ports jtag_tck_i]
create_clock -name clk_rtc -period $TCK_RTC [get_ports ref_clk_i]
# The crossings between them are synchronizers and the 2-phase JTAG handshake, whose data is stable
# for several cycles; gf180/check_cdc.tcl checks that data delay after layout.
set_clock_groups -asynchronous -name clk_groups_async -group {clk_sys} -group {clk_jtg} -group {clk_rtc}
set_case_analysis 0 [get_ports testmode_i]

set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_CONSTRAINT) [all_clocks]
set_clock_transition  $::env(CLOCK_TRANSITION_CONSTRAINT) [all_clocks]
set_timing_derate -early [expr {1 - $::env(TIME_DERATING_CONSTRAINT) / 100.0}]
set_timing_derate -late  [expr {1 + $::env(TIME_DERATING_CONSTRAINT) / 100.0}]
set_max_fanout $::env(MAX_FANOUT_CONSTRAINT) [current_design]
set_max_transition $::env(MAX_TRANSITION_CONSTRAINT) [current_design]
set_max_capacitance $::env(MAX_CAPACITANCE_CONSTRAINT) [current_design]
# the on-chip limits do not apply to the board side of the pads
set_max_capacitance 50.0 [all_outputs]
set_max_transition 30.0 [all_outputs]
set_load 15.0 [all_outputs]          ;# pF: board trace and one device

# asynchronous inputs: the reset synchronizer releases them
set_false_path -hold -from [get_ports {rst_ni jtag_trst_ni testmode_i}]
# GPIO and UART inputs only reach the first flip-flop of a synchronizer, so they have no hold requirement
set_false_path -hold -from [get_ports {gpio*_io uart_rx_i}]
set_max_delay $TCK_SYS -from [get_ports {rst_ni testmode_i}]
set_max_delay $TCK_JTG -from [get_ports jtag_trst_ni]

proc wsh_io {clk period min max ports} {
    foreach p $ports {
        set_input_delay  -min [expr {$period * $min}] -clock $clk [get_ports $p]
        set_input_delay  -max [expr {$period * $max}] -clock $clk [get_ports $p]
    }
}
wsh_io clk_jtg $TCK_JTG 0.10 0.30 {jtag_tdi_i jtag_tms_i}
wsh_io clk_sys $TCK_SYS 0.10 0.30 {gpio*_io uart_rx_i}
set_output_delay -min [expr {$TCK_JTG * 0.10}] -clock clk_jtg [get_ports jtag_tdo_o]
set_output_delay -max [expr {$TCK_JTG * 0.20}] -clock clk_jtg [get_ports jtag_tdo_o]
set_output_delay -min [expr {$TCK_SYS * 0.10}] -clock clk_sys [get_ports {gpio*_io uart_tx_o status_o unused*_o}]
set_output_delay -max [expr {$TCK_SYS * 0.30}] -clock clk_sys [get_ports {gpio*_io uart_tx_o status_o unused*_o}]

if { [info exists ::env(OPENLANE_SDC_IDEAL_CLOCKS)] && $::env(OPENLANE_SDC_IDEAL_CLOCKS) } {
    unset_propagated_clock [all_clocks]
} else {
    set_propagated_clock [all_clocks]
}
