# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 8: static IR drop of the core supply grid (VDD and VSS) in the final
# layout, fed only from the four core VDD and four core VSS pads.
# Load: every cell switching at IR_ACTIVITY (default 0.1 per clock cycle at 50 MHz),
# several times more than the firmware scenarios measured with scripts/power.sh.
# Bond wires and package are not included. The sheet resistances are the LEF's
# (kohm/um at minimum width); init_tech.tcl's calibrated wire RC would leave
# Metal2-4 at zero, which the solver rejects.
# IR_PADS=1 feeds the grid from the first pad of each supply only (sanity check:
# the drop must grow).
# Usage (from openroad/): [IR_ACTIVITY=0.1] [IR_PADS=4] IR_OUT=<dir> openroad -exit scripts/ir_drop.tcl
source scripts/startup.tcl
set out [expr {[info exists ::env(IR_OUT)] ? $::env(IR_OUT) : "reports/ir_drop"}]
set act [expr {[info exists ::env(IR_ACTIVITY)] ? $::env(IR_ACTIVITY) : 0.1}]
set npads [expr {[info exists ::env(IR_PADS)] ? $::env(IR_PADS) : 4}]
file mkdir $out
load_checkpoint 05_${proj_name}.final
foreach {layer r} {Metal1 0.00084375 Metal2 0.000515 Metal3 0.000515 Metal4 0.000515} {
    set_layer_rc -layer $layer -resistance $r
}
estimate_parasitics -placement
set_power_activity -global -activity $act
set block [ord::get_db_block]
foreach {net pad} {VDD pad_vdd VSS pad_vss} {
    set fh [open $out/$net.loc w]
    for {set i 0} {$i < $npads} {incr i} {
        set b [[$block findInst $pad$i] getBBox]
        set um [expr {double([$block getDbUnitsPerMicron])}]
        puts $fh "[expr {([$b xMin] + [$b xMax]) / 2 / $um}],[expr {([$b yMin] + [$b yMax]) / 2 / $um}],10,[expr {$net eq {VDD} ? 1.2 : 0.0}]"
    }
    close $fh
    puts "IR net $net, $npads pads, activity $act"
    analyze_power_grid -net $net -corner tt -vsrc $out/$net.loc -voltage_file $out/$net.csv
}
