# Copyright (c) 2026 WSH-1 contributors
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# WSH-1 (Phase 13, ADR 0017): hold ECO on the routed chip.
#
# The margins used before routing are estimates; with the wires extracted a few flip-flop
# inputs can end up a few picoseconds short. This script puts one buffer in front of every
# such input: it goes into an existing gap in the rows, so no other cell moves, and only the
# input's own net is routed again. Run 04a_antenna.tcl, stage 05 and scripts/sta_postroute.tcl afterwards;
# repeat if the new wires leave another input short.
# Env: WSH_ECO_SPEF (required: parasitics extracted from this checkpoint),
#      WSH_ECO_HOLD (fix endpoints below this hold slack in ns, default 0.025),
#      WSH_ECO_DRYRUN=1 lists the changes and saves nothing.
source scripts/startup.tcl
load_checkpoint 04_${proj_name}.routed
define_process_corner -ext_model_index 0 X
read_spef $::env(WSH_ECO_SPEF)
set limit [expr {[info exists ::env(WSH_ECO_HOLD)] ? $::env(WSH_ECO_HOLD) : 0.025}]
set block [ord::get_db_block]
set dbu   [$block getDbUnitsPerMicron]
set master [[ord::get_db] findMaster BUFX3]
set width [$master getWidth]
set corner [expr {$slow_corner ? "ss" : "tt"}]

# 1. endpoints to fix (names first: path objects do not survive the next timing query)
set todo {}
foreach pe [find_timing_paths -path_delay min -group_path_count 1000 -endpoint_path_count 1 \
                              -sort_by_slack -slack_max $limit] {
    lappend todo [get_property $pe slack] [get_property [get_property $pe endpoint] full_name]
}

# 2. free gaps per row, from the placed cells and macros
set rows {}
foreach r [$block getRows] {
    set b [$r getBBox]
    lappend rows [list [$b yMin] [$b yMax] [$b xMin] [$b xMax] [$r getOrient] [[$r getSite] getWidth]]
}
set boxes {}
foreach i [$block getInsts] {
    set b [$i getBBox]
    lappend boxes [list [$b yMin] [$b yMax] [$b xMin] [$b xMax]]
}
proc blocked {x0 x1 y0 y1} {
    foreach b $::boxes {
        lassign $b by0 by1 bx0 bx1
        if {$by0 < $y1 && $by1 > $y0 && $bx0 < $x1 && $bx1 > $x0} {return 1}
    }
    return 0
}
# nearest site to (x,y) with room for the buffer plus one free site on each side
proc find_gap {x y} {
    set reach [expr {20 * $::dbu}]
    set best {}
    set cost 1e18
    foreach r $::rows {
        lassign $r y0 y1 rx0 rx1 orient site
        set dy [expr {abs(($y0 + $y1) / 2 - $y)}]
        if {$dy > $reach || $dy >= $cost} continue
        for {set k 0} {$k * $site < $reach} {incr k} {
            if {$k * $site + $dy >= $cost} break
            set found 0
            foreach s {-1 1} {
                set px [expr {$rx0 + round(double($x - $rx0) / $site) * $site + $s * $k * $site}]
                if {$px - $site < $rx0 || $px + $::width + $site > $rx1} continue
                if {[blocked [expr {$px - $site}] [expr {$px + $::width + $site}] $y0 $y1]} continue
                set best [list $px $y0 $orient]
                set cost [expr {$k * $site + $dy}]
                set found 1
                break
            }
            if {$found} break
        }
    }
    return $best
}

# 3. insert the buffers (numbering goes on after those of an earlier run)
set n 0
while {[$block findInst eco_hold_$n] ne "NULL"} {incr n}
set first $n
foreach {slack en} $todo {
    set sink [$block findITerm $en]
    set net [$sink getNet]
    if {[$net getSigType] ne "SIGNAL"} {utl::error ORD 9010 "$en is not on a signal net"}
    set drv [[$net getFirstOutput] getInst]
    set a [$drv getBBox]
    lassign [$sink getAvgXY] - sx sy
    set gap [find_gap [expr {int(([$a xMin] + $sx) / 2)}] [expr {int(([$a yMin] + $sy) / 2)}]]
    if {$gap eq ""} {utl::error ORD 9011 "no free gap within 20 um for $en"}
    lassign $gap x y orient
    set setup [get_property [lindex [find_timing_paths -path_delay max -scenes $corner -to [get_pins $en]] 0] slack]
    puts [format "ECOH %d hold %.4f setup_%s %.2f %s -> buffer at %.2f %.2f, %.1f um from the input" $n $slack $corner \
        $setup $en [expr {$x / double($dbu)}] [expr {$y / double($dbu)}] [expr {hypot($x - $sx, $y - $sy) / $dbu}]]
    set buf [odb::dbInst_create $block $master eco_hold_$n]
    $buf setOrient $orient
    $buf setLocation $x $y
    $buf setPlacementStatus PLACED
    set b [$buf getBBox]
    lappend boxes [list [$b yMin] [$b yMax] [$b xMin] [$b xMax]]
    if {[$net getWire] ne "NULL"} {odb::dbWire_destroy [$net getWire]}
    set new [odb::dbNet_create $block eco_hold_net_$n]
    $sink disconnect
    $sink connect $new
    [$buf findITerm Y] connect $new
    [$buf findITerm A] connect $net
    incr n
}
global_connect
check_placement -verbose
utl::report "ECO hold: [expr {$n - $first}] buffers added"
if {[info exists ::env(WSH_ECO_DRYRUN)]} {exit}

# 4. route the open nets; detailed routing keeps all other wires
setDefaultParasitics
set_global_routing_layer_adjustment TopMetal1 0.20
set_routing_layers -signal Metal2-TopMetal1 -clock Metal2-TopMetal1
set_thread_count 4
global_route -allow_congestion
detailed_route -output_drc ${report_dir}/04h_${proj_name}_route_drc.rpt \
               -drc_report_iter_step 5 -clean_patches -verbose 1
check_antennas -report_file ${report_dir}/04h_${proj_name}_antenna.rpt

estimate_parasitics -global_routing
save_checkpoint 04_${proj_name}.routed
report_metrics "04h_${proj_name}.routed"
utl::report "# Stage 04h complete: Checkpoint saved to ${save_dir}/04_${proj_name}.routed.zip"
