# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 7: post-route timing of the final checkpoint, with the wire RC
# extracted from the detailed routing by OpenRCX and IHP's pattern rules
# (Croc leaves extraction commented out because it trims metal patches before
# the database is written; this session writes nothing back, so that is harmless).
# WSH_STA_RCX=0 falls back to a fresh global route + estimate_parasitics. Corners as loaded by init_tech.tcl:
# tt and ff, plus ss (1.08 V, 125 C) with WSH_SLOW_CORNER=1 (v2 sign-off, scripts/signoff.sh). For v1.0's two-corner
# database WSH_STDCELL_TT_LIB, WSH_IO_TT_LIB and WSH_SRAM_TT_LIBS put slow libraries into corner
# "tt" (scripts/sta_slow.sh does it for all three: 1.08 V, 125 C).
# Usage (from openroad/): [WSH_STDCELL_TT_LIB=...] STA_OUT=<dir> openroad -exit scripts/sta_postroute.tcl
source scripts/startup.tcl
set out [expr {[info exists ::env(STA_OUT)] ? $::env(STA_OUT) : "reports/sta_postroute"}]
file mkdir $out
load_checkpoint [expr {[info exists ::env(CHECKPOINT)] ? $::env(CHECKPOINT) : "05_${proj_name}.final"}]
setDefaultParasitics
set rcx_rules ../ihp13/sg13cmos5l/libs.tech/librelane/IHP_rcx_patterns.rules
if {(![info exists ::env(WSH_STA_RCX)] || $::env(WSH_STA_RCX)) && [file exists $rcx_rules]} {
    define_process_corner -ext_model_index 0 X
    extract_parasitics -ext_model_file $rcx_rules
    write_spef $out/croc.spef
    read_spef $out/croc.spef
    puts "STA parasitics rcx"
} else {
    set_routing_layers -signal Metal2-TopMetal1 -clock Metal2-TopMetal1
    global_route -allow_congestion
    estimate_parasitics -global_routing
    puts "STA parasitics grt-estimate"
}
# This OpenSTA build selects corners with -scenes (no per-corner report_worst_slack)
proc wsh_worst {dly scene} {
    sta::redirect_string_begin
    report_checks -path_delay $dly -scenes $scene -group_path_count 1 -format end -digits 4
    set r [sta::redirect_string_end]
    set best ""
    foreach line [split $r "\n"] {
        if {[regexp {\s(-?[0-9]+\.[0-9]+)\s+\(?(MET|VIOLATED)\)?\s*$} $line -> v]} {
            if {$best eq "" || $v < $best} {set best $v}
        }
    }
    return $best
}
set corners [expr {$slow_corner ? {tt ff ss} : {tt ff}}]
foreach corner $corners {
    puts "STA ${corner}_setup_ws_ns [wsh_worst max $corner]"
    puts "STA ${corner}_hold_ws_ns [wsh_worst min $corner]"
}
sta::redirect_string_begin; report_tns -max -digits 4; set t [sta::redirect_string_end]
puts "STA setup_tns_ns [lindex [string trim $t] end]"
sta::redirect_string_begin; report_tns -min -digits 4; set t [sta::redirect_string_end]
puts "STA hold_tns_ns [lindex [string trim $t] end]"
foreach corner $corners {
    report_checks -path_delay max -scenes $corner -group_path_count 3 -fields {slew cap fanout} > $out/setup_$corner.rpt
    report_checks -path_delay min -scenes $corner -group_path_count 3 -digits 4 > $out/hold_$corner.rpt
}
report_check_types -max_slew -max_capacitance -max_fanout -violators > $out/drv.rpt
report_clock_skew > $out/clock_skew.rpt
# WSH-1 (ADR 0017): antenna rule per manufacturing step; IHP's rule deck only looks at the finished chip
puts "STA antenna_nets [check_antennas]"
