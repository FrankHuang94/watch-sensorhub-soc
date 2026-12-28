# Copyright (c) 2026 WSH-1 contributors
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# WSH-1 (Phase 13, ADR 0017): antenna repair on the routed chip.
#
# Stage 04 repairs antennas on the planned wires; the final wires differ, and a few hundred nets end up
# above the limit again. The check here follows the manufacturing steps: a gate may already be tied to a long
# wire while the layer that connects it to a diode does not exist yet. (IHP's rule deck only asks
# whether a diode is connected in the finished chip, so it does not report these.)
# Each round adds diodes next to the gates and routes only the nets that changed.
# Env: WSH_ANT_IN / WSH_ANT_OUT (checkpoint names, default 04_<proj>.routed for both),
#      WSH_ANT_ROUNDS (default 8).
source scripts/startup.tcl
set in  [expr {[info exists ::env(WSH_ANT_IN)]  ? $::env(WSH_ANT_IN)  : "04_${proj_name}.routed"}]
set out [expr {[info exists ::env(WSH_ANT_OUT)] ? $::env(WSH_ANT_OUT) : "04_${proj_name}.routed"}]
set rounds [expr {[info exists ::env(WSH_ANT_ROUNDS)] ? $::env(WSH_ANT_ROUNDS) : 8}]
load_checkpoint $in
setDefaultParasitics
set_routing_layers -signal Metal2-TopMetal1 -clock Metal2-TopMetal1
set_thread_count 4
set cells [llength [[ord::get_db_block] getInsts]]
set left [check_antennas]
puts "ANTR round 0: $left nets"
for {set r 1} {$r <= $rounds && $left > 0} {incr r} {
    repair_antennas -ratio_margin 10
    global_connect
    detailed_route -output_drc ${report_dir}/04a_${proj_name}_route_drc.rpt \
                   -drc_report_iter_step 5 -clean_patches -verbose 1
    set left [check_antennas]
    puts "ANTR round $r: $left nets, [expr {[llength [[ord::get_db_block] getInsts]] - $cells}] cells added"
}
check_antennas -report_file ${report_dir}/04a_${proj_name}_antenna.rpt
check_placement -verbose
save_checkpoint $out
if {$left > 0} {utl::error ORD 9020 "$left nets still exceed the antenna limit after $rounds rounds"}
puts "ANTR done"
