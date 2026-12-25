# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Clock-domain crossings: sign-off timing treats the three clocks as unrelated (croc_chip.sdc), so it
# never looks at the paths between them. They are synchronizers and 2-phase handshakes, which are safe
# as long as a change arrives within one period of the fastest clock. Checks every such path.
# Usage: NETLIST=<v> [SPEF=<spef>] CORNER=ss_125C_3v00 sta -exit gf180/check_cdc.tcl
set R $::env(PDK_ROOT)/gf180mcuD/libs.ref
set corner $::env(CORNER)
# the pad library is characterized at 2.97 / 3.63 V instead of 3.00 / 3.60 V
set io [string map {3v00 2v97 3v60 3v63} $corner]
foreach lib [list gf180mcu_fd_sc_mcu7t5v0/lib/gf180mcu_fd_sc_mcu7t5v0__$corner.lib \
                  gf180mcu_fd_ip_sram/lib/gf180mcu_fd_ip_sram__sram512x8m8wm1__$corner.lib \
                  gf180mcu_fd_io/lib/gf180mcu_fd_io__$io.lib] { read_liberty $R/$lib }
read_verilog $::env(NETLIST)
link_design croc_chip
create_clock -name clk_sys -period 100.0 [get_ports clk_i]
create_clock -name clk_jtg -period 200.0 [get_ports jtag_tck_i]
create_clock -name clk_rtc -period 200.0 [get_ports ref_clk_i]
set_case_analysis 0 [get_ports testmode_i]
if {[info exists ::env(SPEF)]} { read_spef $::env(SPEF) }
set limit 100.0
foreach a {clk_sys clk_jtg clk_rtc} {
    foreach b {clk_sys clk_jtg clk_rtc} {
        if {$a ne $b} { set_max_delay $limit -ignore_clock_latency -from [get_clocks $a] -to [get_clocks $b] }
    }
}
set bad 0
foreach a {clk_sys clk_jtg clk_rtc} {
    foreach b {clk_sys clk_jtg clk_rtc} {
        if {$a eq $b} continue
        set p [find_timing_paths -from [get_clocks $a] -to [get_clocks $b] -group_path_count 1]
        if {[llength $p] == 0} { puts "CDC $a -> $b: no paths"; continue }
        set s [get_property [lindex $p 0] slack]
        puts [format "CDC %s -> %s: worst delay+setup %.2f ns of %.0f ns" $a $b [expr {$limit - $s}] $limit]
        if {$s < 0} { incr bad }
    }
}
puts "CDC [expr {$bad ? "FAIL" : "PASS"}] $corner"
exit $bad
