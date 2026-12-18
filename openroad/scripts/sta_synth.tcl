# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 6: post-synthesis static timing analysis (STA) of the Yosys netlist
# with the backend's libraries and constraints (src/constraints.sdc). No
# placement yet, so wires are ideal and clocks have no tree delay; the
# uncertainty in the SDC covers part of that. Corners: tt and ff (Croc's set).
#
# Usage (from openroad/): NETLIST=<netlist.v> [STA_OUT=<dir>] openroad -exit scripts/sta_synth.tcl
# Optional: SAIF=<file> SAIF_SCOPE=<tb/instance> POWER_OUT=<file> adds a power report.

set netlist    [expr {[info exists ::env(NETLIST)] ? $::env(NETLIST) : "../yosys/out/croc_yosys.v"}]
set out        [expr {[info exists ::env(STA_OUT)] ? $::env(STA_OUT) : "reports/sta_synth"}]
set top_design croc_chip
file mkdir $out

source scripts/init_tech.tcl
read_verilog $netlist
link_design $top_design
read_sdc src/constraints.sdc

# The reset tree is one net from the reset synchronizer to ~7,400 flop reset
# pins (and the clock-gate enables held open in reset). Synthesis leaves it
# unbuffered: the backend builds it like a clock tree, and OpenROAD only buffers
# placed designs (OpenSTA ignores set_ideal_network). The raw, unbuffered checks
# are reported, then the tree is modelled explicitly: RESET_TREE_NS insertion
# delay (default 2.0 ns) and RESET_TREE_SLEW_NS transition (0.3 ns) at the
# synchronizer's output. Phase 7 replaces the model with the real tree.
set rst_y [get_pins i_croc_soc/i_rstgen.i_rstgen_bypass.i_tc_clk_mux2_rst_no/i_mux/Y]
report_checks -path_delay max -through $rst_y -group_path_count 1 > $out/reset_tree_raw.rpt
set rt_ns   [expr {[info exists ::env(RESET_TREE_NS)] ? $::env(RESET_TREE_NS) : 2.0}]
set rt_slew [expr {[info exists ::env(RESET_TREE_SLEW_NS)] ? $::env(RESET_TREE_SLEW_NS) : 0.3}]
foreach a {A0 A1 S0} {
    set_assigned_delay -cell -rise -fall -corner tt -from [get_pins i_croc_soc/i_rstgen.i_rstgen_bypass.i_tc_clk_mux2_rst_no/i_mux/$a] -to $rst_y $rt_ns
    set_assigned_delay -cell -rise -fall -corner ff -from [get_pins i_croc_soc/i_rstgen.i_rstgen_bypass.i_tc_clk_mux2_rst_no/i_mux/$a] -to $rst_y [expr $rt_ns * 0.6]
}
set_assigned_transition -rise -fall -corner tt $rt_slew $rst_y
set_assigned_transition -rise -fall -corner ff $rt_slew $rst_y
puts "STA reset_tree_model ${rt_ns} ns, ${rt_slew} ns slew"

# Hold: short register-to-register paths are fixed by the backend with delay
# buffers (repair_timing -hold). STA_REPAIR=1 runs that repair here too, so the
# report shows whether every hold violation is fixable; the raw numbers are
# always reported first.
proc headline {tag} {
    global out
    report_worst_slack -max -digits 3 > $out/ws_max.txt
    report_worst_slack -min -digits 3 > $out/ws_min.txt
    report_tns -max -digits 3 > $out/tns_max.txt
    report_tns -min -digits 3 > $out/tns_min.txt
    foreach {k f} {setup_ws ws_max setup_tns tns_max hold_ws ws_min hold_tns tns_min} {
        set fh [open $out/$f.txt r]; set v [lindex [string trim [read $fh]] end]; close $fh
        puts "STA ${tag}${k}_ns $v"
    }
}


# headline numbers (all path groups, both corners), one per line, for scripts/metrics.py
puts "STA period_ns [expr [get_property [get_clocks clk_sys] period]]"
headline ""
if {[info exists ::env(STA_REPAIR)] && $::env(STA_REPAIR)} {
    setDefaultParasitics
    repair_timing -hold -hold_margin 0.05
    headline "repaired_"
}
check_setup -verbose > $out/check_setup.rpt

report_checks -path_delay max -group_path_count 5 -format full_clock_expanded -fields {slew cap fanout} > $out/setup_paths.rpt
report_checks -path_delay min -group_path_count 5 -format full_clock_expanded > $out/hold_paths.rpt
report_check_types -max_slew -max_capacitance -max_fanout -violators > $out/drv.rpt
report_clock_properties > $out/clocks.rpt
report_checks -unconstrained -path_delay max -group_path_count 3 > $out/unconstrained.rpt

if {[info exists ::env(SAIF)]} {
    # Real-life clocks for power (timing above uses Croc's conservative ones):
    # the debug port is idle in a deployed watch (the testbench toggles TCK
    # continuously) and the reference clock is a 32.768 kHz crystal, not 20 MHz.
    create_clock -name clk_jtg -period 1e9 [get_ports jtag_tck_i]
    create_clock -name clk_rtc -period 30517.578 [get_ports ref_clk_i]
    set_power_activity -input -activity 0.0
    read_saif -scope $::env(SAIF_SCOPE) $::env(SAIF)
    report_power -corner tt > $::env(POWER_OUT)
    set leaves [list]
    foreach inst [get_cells -hierarchical *] { if {[$inst is_leaf]} { lappend leaves $inst } }
    report_power -corner tt -instances $leaves -digits 9 > $::env(POWER_OUT).inst
    report_activity_annotation > $::env(POWER_OUT).annotation
    puts "STA power_report $::env(POWER_OUT)"
}
