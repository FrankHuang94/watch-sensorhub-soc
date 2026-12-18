# Copyright (c) 2026 WSH-1 contributors
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# WSH-1 (ADR 0011): continue detailed routing from the saved routed checkpoint.
# Detailed routing keeps the existing wires and reworks the violation areas.
# Env: WSH_DRT_END_ITER (passes in this stage, default 10), WSH_DRT_STAGE (report suffix).
source scripts/startup.tcl
load_checkpoint 04_${proj_name}.routed

set stage [expr {[info exists ::env(WSH_DRT_STAGE)] ? $::env(WSH_DRT_STAGE) : "b"}]
set iters [expr {[info exists ::env(WSH_DRT_END_ITER)] ? $::env(WSH_DRT_END_ITER) : 10}]
utl::report "Detailed route continuation stage $stage: up to $iters passes"
set_thread_count 8
detailed_route -output_drc ${report_dir}/04${stage}_${proj_name}_route_drc.rpt \
               -drc_report_iter_step 5 \
               -clean_patches \
               -droute_end_iter $iters \
               -verbose 1

estimate_parasitics -global_routing
save_checkpoint 04_${proj_name}.routed
report_metrics "04_${proj_name}.routed"
utl::report "# Stage 04${stage} complete: Checkpoint saved to ${save_dir}/04_${proj_name}.routed.zip"
