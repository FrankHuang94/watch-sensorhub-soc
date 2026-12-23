# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Called by gf180/power.sh. The JTAG clock is off in use; the RTC runs at 32.768 kHz.
set R $::env(PDK_ROOT)/gf180mcuD/libs.ref
read_liberty $R/gf180mcu_fd_sc_mcu7t5v0/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_3v30.lib
read_liberty $R/gf180mcu_fd_ip_sram/lib/gf180mcu_fd_ip_sram__sram512x8m8wm1__tt_025C_3v30.lib
read_liberty $R/gf180mcu_fd_io/lib/gf180mcu_fd_io__tt_025C_3v30.lib
read_verilog $::env(NETLIST)
link_design croc_chip
create_clock -name clk_sys -period 100.0 [get_ports clk_i]
create_clock -name clk_jtg -period 1e9 [get_ports jtag_tck_i]
create_clock -name clk_rtc -period 30517.578 [get_ports ref_clk_i]
set_propagated_clock [all_clocks]
set_load 15.0 [all_outputs]
read_spef $::env(SPEF)
set_power_activity -input -activity 0.0
read_saif -scope i_croc_chip $::env(SAIF_IN)
report_activity_annotation > $::env(POWER_OUT).annotation
report_power > $::env(POWER_OUT)
report_power -instances [get_cells *] -digits 9 > $::env(POWER_OUT).inst
