# Copyright (c) 2026 WSH-1 contributors
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# WSH-1 (Phase 7): local routing ECO for a pin-access hotspot.
#
# When detailed routing converges everywhere except one small, pin-dense cluster
# of cells, re-running the whole router mostly re-disturbs wiring that was
# already clean. This script instead:
#   1. loads the routed checkpoint,
#   2. pads the standard cells whose centre lies inside WSH_ECO_BOX
#      ("x1 y1 x2 y2 ..." in um, one or more boxes) by WSH_ECO_PAD sites on each side and
#      re-legalises the placement (cells move a few sites, nothing else),
#   3. deletes the routing of every signal net attached to a cell that moved,
#   4. global-routes again (fresh guides) and runs
#      detailed routing, which keeps all untouched wires and routes the rest,
#   5. saves the result as the 04_<proj>.routed checkpoint.
# Env: WSH_ECO_BOX (required), WSH_ECO_PAD (default 2), WSH_DRT_END_ITER
# (default 10), WSH_DRT_STAGE (report suffix, default "x"),
# WSH_ECO_SRC=<odb> reads that database instead of the checkpoint,
# WSH_ECO_DRYRUN=1 stops after step 3 and saves nothing.

source scripts/startup.tcl
if {[info exists ::env(WSH_ECO_SRC)]} {
    read_db $::env(WSH_ECO_SRC)
    read_sdc [file rootname $::env(WSH_ECO_SRC)].sdc
} else {
    load_checkpoint 04_${proj_name}.routed
}
setDefaultParasitics

set stage [expr {[info exists ::env(WSH_DRT_STAGE)] ? $::env(WSH_DRT_STAGE) : "x"}]
set iters [expr {[info exists ::env(WSH_DRT_END_ITER)] ? $::env(WSH_DRT_END_ITER) : 10}]
set pad   [expr {[info exists ::env(WSH_ECO_PAD)] ? $::env(WSH_ECO_PAD) : 2}]
set boxes $::env(WSH_ECO_BOX)
if {[llength $boxes] % 4 != 0} {utl::error ORD 9001 "WSH_ECO_BOX needs groups of x1 y1 x2 y2"}

set block [ord::get_db_block]
set dbu   [$block getDbUnitsPerMicron]

utl::report "###############################################################################"
utl::report "# Stage 04${stage}: hotspot ECO in boxes {$boxes}, pad $pad sites"
utl::report "###############################################################################"

# 1. cells in the box and their current origins
set eco_insts {}
set before [dict create]
foreach inst [$block getInsts] {
    if {[$inst isFixed] || [[$inst getMaster] isBlock] || [[$inst getMaster] isPad]} continue
    set bb [$inst getBBox]
    set cx [expr {([$bb xMin] + [$bb xMax]) / 2.0 / $dbu}]
    set cy [expr {([$bb yMin] + [$bb yMax]) / 2.0 / $dbu}]
    foreach {bx1 by1 bx2 by2} $boxes {
        if {$cx >= $bx1 && $cx <= $bx2 && $cy >= $by1 && $cy <= $by2} {lappend eco_insts $inst; break}
    }
}
foreach inst [$block getInsts] {dict set before [$inst getName] [$inst getOrigin]}
utl::report "ECO cells in box: [llength $eco_insts]"

# 2. pad and re-legalise (WSH_ECO_PAD=0: no moves, rip-up and re-route only)
set dirty [dict create]
if {$pad > 0} {
    set eco_sta {}
    foreach inst $eco_insts {lappend eco_sta [sta::find_instance [$inst getName]]}
    set_placement_padding -instances $eco_sta -left $pad -right $pad
    detailed_placement
    check_placement
    set touched {}
    foreach inst [$block getInsts] {
        if {[dict get $before [$inst getName]] ne [$inst getOrigin]} {lappend touched $inst}
    }
} else {
    # pad 0: nothing moves; rip up and re-route the nets of the cells in the box
    set touched $eco_insts
}
foreach inst $touched {
    foreach it [$inst getITerms] {
        set net [$it getNet]
        if {$net eq "NULL"} continue
        if {[$net getSigType] in {POWER GROUND}} continue
        # with no moves, clock nets keep their CTS wiring
        if {$pad == 0 && ([$net getSigType] eq "CLOCK" || [string match "clknet*" [$net getName]])} continue
        dict set dirty [$net getName] $net
    }
}
set dropped 0
dict for {name net} $dirty {
    set w [$net getWire]
    if {$w ne "NULL"} {odb::dbWire_destroy $w; incr dropped}
}
utl::report "ECO touched cells: [llength $touched], nets unrouted: $dropped"

if {[info exists ::env(WSH_ECO_DRYRUN)]} {
    utl::report "# Stage 04${stage}: dry run, nothing saved"
    exit
}

# 4. new guides for the unrouted nets, then detailed routing
# A fresh global route: incremental GRT after loading a database (no GRT state
# in this session) left stale guides (DRT-0218). Nets that keep their wires
# are not re-routed by DRT; the new guides only steer the unrouted ones.
set_global_routing_layer_adjustment TopMetal1 0.20
set_routing_layers -signal Metal2-TopMetal1
set_thread_count 4
global_route -allow_congestion
set_thread_count 4
detailed_route -output_drc ${report_dir}/04${stage}_${proj_name}_route_drc.rpt \
               -drc_report_iter_step 5 -clean_patches -droute_end_iter $iters -verbose 1

# 5. save
estimate_parasitics -global_routing
save_checkpoint 04_${proj_name}.routed
report_metrics "04${stage}_${proj_name}.routed"
utl::report "###############################################################################"
utl::report "# Stage 04${stage} complete: Checkpoint saved to ${save_dir}/04_${proj_name}.routed.zip"
utl::report "###############################################################################"
