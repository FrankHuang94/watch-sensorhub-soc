# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 8: power of the routed chip (final checkpoint: real clock tree, OpenRCX
# wires) with simulated switching activity on every cell pin (scripts/power_routed.sh).
# Usage (from openroad/): SPEF=<spef> SAIF=<pins.saif> POWER_OUT=<rpt> openroad -exit scripts/power_postroute.tcl
source scripts/startup.tcl
load_checkpoint 05_${proj_name}.final
read_spef $::env(SPEF)
# as in sta_synth.tcl: activity comes from the simulation, not from the JTAG/RTC clock constraints
create_clock -name clk_jtg -period 1e9 [get_ports jtag_tck_i]
create_clock -name clk_rtc -period 30517.578 [get_ports ref_clk_i]
set_power_activity -input -activity 0.0
read_saif -scope i_croc_chip $::env(SAIF)
report_activity_annotation > $::env(POWER_OUT).annotation
report_power -corner tt > $::env(POWER_OUT)
set leaves [list]
foreach inst [get_cells -hierarchical *] { if {[$inst is_leaf]} { lappend leaves $inst } }
report_power -corner tt -instances $leaves -digits 9 > $::env(POWER_OUT).inst
puts "STA power_report $::env(POWER_OUT)"
