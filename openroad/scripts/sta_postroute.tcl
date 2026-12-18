# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 7: post-route timing of the final checkpoint, with the wire RC of the
# routed design (estimate_parasitics -global_routing, as Croc's finishing stage does;
# its RC extraction is disabled upstream). Corners as loaded by init_tech.tcl (tt, ff);
# WSH_STDCELL_TT_LIB=<ss lib> puts the slow standard cells into corner "tt" (SRAM and
# IO cells have typical/fast libraries only).
# Usage (from openroad/): [WSH_STDCELL_TT_LIB=...] STA_OUT=<dir> openroad -exit scripts/sta_postroute.tcl
source scripts/startup.tcl
set out [expr {[info exists ::env(STA_OUT)] ? $::env(STA_OUT) : "reports/sta_postroute"}]
file mkdir $out
load_checkpoint [expr {[info exists ::env(CHECKPOINT)] ? $::env(CHECKPOINT) : "04_${proj_name}.routed"}]
setDefaultParasitics
estimate_parasitics -global_routing
foreach corner {tt ff} {
    report_worst_slack -max -corner $corner -digits 3 > $out/ws_max_$corner.txt
    report_worst_slack -min -corner $corner -digits 3 > $out/ws_min_$corner.txt
    report_tns -corner $corner -digits 3 > $out/tns_$corner.txt
    foreach {k f} {setup_ws ws_max hold_ws ws_min tns tns} {
        set fh [open $out/${f}_$corner.txt r]; set v [lindex [string trim [read $fh]] end]; close $fh
        puts "STA ${corner}_${k}_ns $v"
    }
}
report_checks -path_delay max -corner tt -group_path_count 3 -fields {slew cap fanout} > $out/setup_tt.rpt
report_checks -path_delay min -corner ff -group_path_count 3 > $out/hold_ff.rpt
report_check_types -max_slew -max_capacitance -max_fanout -violators > $out/drv.rpt
report_clock_skew > $out/clock_skew.rpt
