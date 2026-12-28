# Copyright 2023 ETH Zurich and University of Bologna.
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51

# Authors:
# - Tobias Senti      <tsenti@ethz.ch>
# - Jannis Schönleber <janniss@iis.ee.ethz.ch>
# - Philippe Sauter   <phsauter@iis.ee.ethz.ch>

# Stage 04: Routing (Global Route + Detailed Route)
#
# This stage performs:
# - Global routing with congestion awareness
# - Incremental repair and re-routing
# - Antenna repair
# - Detailed routing
#
# Required environment variables:
#   PROJ_NAME    - Project name (e.g., "croc")
#   TOP_DESIGN   - Top module name
#
# Input checkpoint: 03_${PROJ_NAME}.cts
# Output checkpoint: 04_${PROJ_NAME}.routed

###############################################################################
# Setup
###############################################################################
source scripts/startup.tcl

# Routing resources that the planner may not use fully
proc wsh_routing_resources {} {
    set_global_routing_layer_adjustment TopMetal1 0.20
    # WSH-1 (ADR 0015): the SRAMs' power rings turn at the corners that face the logic. The global router
    # does not see how little room is left there and sends too many wires past them, so tell it that the
    # area around each corner is mostly full.
    foreach inst [[ord::get_db_block] getInsts] {
        if {![[$inst getMaster] isBlock]} {continue}
        set b [$inst getBBox]
        set x [expr {[$b xMax] / 1000.0}]
        foreach y [list [expr {[$b yMin] / 1000.0}] [expr {[$b yMax] / 1000.0}]] {
            foreach l {Metal2 Metal3 Metal4} {
                set_global_routing_region_adjustment \
                    [list [expr {$x-10}] [expr {$y-10}] [expr {$x+15}] [expr {$y+15}]] -layer $l -adjustment 0.6
            }
        }
    }
}

# WSH-1 (Phase 13): WSH_RESUME_DRT=1 continues from the checkpoint after timing repair, for when a VM restart
# interrupted detailed routing. The planned wires (guides) are stored in the checkpoint.
if {[info exists ::env(WSH_RESUME_DRT)] && $::env(WSH_RESUME_DRT)} {
load_checkpoint 04-01_${proj_name}.grt_repaired
wsh_apply_padding
setDefaultParasitics
set_dont_use $dont_use_cells
wsh_routing_resources
set_routing_layers -signal Metal2-TopMetal1 -clock Metal2-TopMetal1
} else {
# Load checkpoint from previous stage
load_checkpoint 03_${proj_name}.cts
wsh_apply_padding

# Set layers used for estimate_parasitics
setDefaultParasitics
set_dont_use $dont_use_cells


utl::report "###############################################################################"
utl::report "# Stage 04: ROUTING"
utl::report "###############################################################################"

utl::report "###############################################################################"
utl::report "# 04-01: Global Route"
utl::report "###############################################################################"

# Reduce TM1 to avoid too much routing there (bigger tracks -> bad for routing)
wsh_routing_resources
set_routing_layers -signal Metal2-TopMetal1 -clock Metal2-TopMetal1

utl::report "Global route"
global_route -guide_file ${report_dir}/04_${proj_name}_route.guide \
    -congestion_report_file ${report_dir}/04_${proj_name}_route_congestionrpt \
    -allow_congestion
# Default params but -allow_congestion
# It continues even if it didn't find a solution (may be able to fix afterwards)

utl::report "Estimate parasitics"
estimate_parasitics -global_routing
report_metrics "04-01_${proj_name}.grt"
save_checkpoint 04-01_${proj_name}.grt
report_image "04-01_${proj_name}.grt" true false false true

grt::set_verbose 0

# Repair design using global route parasitics
utl::report "Perform buffer insertion..."
repair_design -verbose

utl::report "Repair setup and hold violations..."
# WSH-1 (Phase 13): this step aims 0.2 ns lower than the ones before it. On the final v2 netlist the worst slack
# in the repair table stops moving after ~70 iterations, and the hundreds that follow ran into a memory bug of
# this OpenROAD (rsz::SetupLegacyBase::rankPathDrivers: signal 11 in the last-gasp pass once, signal 6 in the main
# pass the next time, same input). A lower goal leaves fewer endpoints to work on (423, not 542) and no last-gasp
# pass; the third run went through. Judge the result by 04-01_*.grt_repaired.rpt, not by that table.
repair_timing -setup -setup_margin [expr {$setupMargin - 0.2}] -skip_last_gasp -verbose -repair_tns 100
repair_timing -hold -hold_margin 0.13 -verbose -repair_tns 100

utl::report "GRT incremental..."
# Run to get modified net by DPL
global_route -start_incremental -allow_congestion

# Running DPL to fix overlapped instances
detailed_placement

# Route only the modified net by DPL
global_route -end_incremental \
            -guide_file ${report_dir}/04_${proj_name}_route.guide \
            -congestion_report_file ${report_dir}/04_${proj_name}_route_congestion.rpt \
            -allow_congestion \
            -verbose

estimate_parasitics -global_routing
report_metrics "04-01_${proj_name}.grt_repaired"
save_checkpoint 04-01_${proj_name}.grt_repaired
report_image "04-01_${proj_name}.grt_repaired" true true false true

# WSH-1 (Phase 12): a trial layout stops here, before the hours of detailed routing
if {[info exists ::env(WSH_STOP_AFTER_GRT)] && $::env(WSH_STOP_AFTER_GRT)} {
    utl::report "WSH_STOP_AFTER_GRT: trial layout done"
    exit
}
}

utl::report "###############################################################################"
utl::report "# 04-02: Detailed Route"
utl::report "###############################################################################"

# Repair antennas (requires LEF cell with class 'CORE ANTENNACELL')
# ratio_margin: 30% safety margin on antenna ratios
repair_antennas -ratio_margin 30 -iterations 5 -allow_congestion

utl::report "Detailed route"
set_thread_count 8
# WSH-1 (ADR 0011): WSH_DRT_END_ITER caps the passes so the route is checkpointed after a
# bounded time; scripts/04b_drt_continue.tcl then continues from the saved routing (detailed
# routing keeps existing wires). A VM restart loses at most one stage, not the whole route.
set drtIterArgs {}
if {[info exists ::env(WSH_DRT_END_ITER)]} { set drtIterArgs [list -droute_end_iter $::env(WSH_DRT_END_ITER)] }
detailed_route -output_drc ${report_dir}/04_${proj_name}_route_drc.rpt \
               -drc_report_iter_step 5 \
               -save_guide_updates \
               -clean_patches \
               -verbose 1 {*}$drtIterArgs

utl::report "Saving detailed route"
# the parasitics from before the detailed route are stale, use the routed wires
estimate_parasitics -global_routing
save_checkpoint 04_${proj_name}.routed
report_metrics "04_${proj_name}.routed"
report_image "04_${proj_name}.routed" true false false true

utl::report "###############################################################################"
utl::report "# Stage 04 complete: Checkpoint saved to ${save_dir}/04_${proj_name}.routed.zip"
utl::report "###############################################################################"
