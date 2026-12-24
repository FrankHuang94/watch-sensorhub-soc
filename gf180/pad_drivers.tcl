# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Strengthen the buffers that drive the pads' core-side inputs (A, OE). The pad library only covers input
# edges up to 1 ns; repair_design leaves up to 2 ns at the slow corner. Swaps the last buffer to buf_16 and
# the one before it to at least buf_8, moves the last one next to its pad (a long wire is too resistive even for
# buf_16), legalises, and rewrites the views of the step it runs on.
# Also upsizes the few gates that repair leaves with an edge over 8 ns, and those it cannot judge because the
# estimate has no wire load for their net. gf180/check_limits.tcl has the final word, with extracted wires.
# Run by the LibreLane steps WSH.PadDrivers (swaps and writes) and WSH.CheckPadDrivers (PAD_CHECK=1: reloads
# the result, reports, and fails if a pin is still over), see gf180/librelane/plugin. The reload matters: in the
# process that swaps, the timer keeps old delays for some of the swapped cells.
source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
source $::env(SCRIPTS_DIR)/openroad/common/resizer.tcl
read_current_odb
set_propagated_clock [all_clocks]
source $::env(SCRIPTS_DIR)/openroad/common/set_rc.tcl
set limit 1.0
set lib gf180mcu_fd_sc_mcu7t5v0
set block [ord::get_db_block]

proc driver {net} {
    foreach t [$net getITerms] { if {[$t isOutputSignal]} { return $t } }
    return ""
}
proc is_buf {inst} { regexp {__(clk)?buf_([0-9]+)$} [[$inst getMaster] getName] -> c n; expr {[info exists n] ? $n : 0} }
proc swap {inst size} {
    if {[is_buf $inst] >= $size || [$inst isFixed]} return
    $inst swapMaster [[ord::get_db] findMaster ${::lib}__buf_$size]
    incr ::swapped
}
# next to the pad pin, inside the core
proc move_to_pad {inst net pin} {
    set load ""
    foreach t [$net getITerms] {
        if {[$t isOutputSignal]} continue
        if {![string match "pad_*" [[$t getInst] getName]]} { return }
        set load [$t getBBox]
    }
    set core [$::block getCoreArea]
    set m [$inst getMaster]
    set x [expr {([$load xMin] + [$load xMax]) / 2 - [$m getWidth] / 2}]
    set y [expr {([$load yMin] + [$load yMax]) / 2 - [$m getHeight] / 2}]
    set x [expr {max([$core xMin], min($x, [$core xMax] - [$m getWidth]))}]
    set y [expr {max([$core yMin], min($y, [$core yMax] - [$m getHeight]))}]
    $inst setPlacementStatus PLACED
    $inst setLocation $x $y
    incr ::moved
}
proc pad_nets {} {
    set r {}
    foreach inst [$::block getInsts] {
        if {![string match "pad_*" [$inst getName]]} continue
        foreach pin {A OE} {
            set t [$inst findITerm $pin]
            if {$t ne "NULL" && [$t getNet] ne "NULL"} { lappend r "[$inst getName]/$pin" [$t getNet] }
        }
    }
    return $r
}
# gates whose edge is far over the 6 ns design target: repair_design misses a few, and past 15.6 ns the slow
# corner's library no longer covers them
set slow_limit 8.0
proc slow_gates {} {
    set r {}
    foreach inst [$::block getInsts] {
        if {![string match "${::lib}__*" [[$inst getMaster] getName]]} continue
        foreach t [$inst getITerms] {
            if {![$t isOutputSignal] || [$t getNet] eq "NULL"} continue
            set pin "[$inst getName]/[[$t getMTerm] getName]"
            set s [get_property [get_pins $pin] slew_max]
            if {$s ne "" && $s > $::slow_limit} { lappend r $inst $s }
        }
    }
    return $r
}
# The placement-based estimate leaves a few nets without any wire load (report_net shows 0 pF on nets hundreds of
# um long), so repair_design sees a fast edge where the routed chip has a slow one. Drivers of such nets, except
# constants and pads.
proc unseen_gates {} {
    set f $::env(STEP_DIR)/nets.rpt
    set insts {}
    foreach net [$::block getNets] {
        if {[$net getSigType] in {POWER GROUND} || [llength [$net getITerms]] < 2} continue
        set b [$net getTermBBox]
        if {[$b dx] + [$b dy] < 100 * [$::block getDbUnitsPerMicron]} continue
        set d [driver $net]
        if {$d eq "" || ![string match "${::lib}__*" [[[$d getInst] getMaster] getName]]} continue
        if {[string match "*__tie*" [[[$d getInst] getMaster] getName]]} continue
        report_net -digits 5 [$net getName] > $f
        set h [open $f]; set txt [read $h]; close $h
        if {![regexp {Wire capacitance: ([0-9.]+)} $txt -> c]} { puts stderr "\[ERROR\] no report for [$net getName]"; exit 1 }
        if {$c < 0.001} { lappend insts [$d getInst] }
    }
    file delete $f
    return $insts
}
proc upsize {inst} {
    set name [[$inst getMaster] getName]
    regexp {^(.*_)([0-9]+)$} $name -> base n
    foreach size {20 16 12 8 4 3 2} {
        if {$size <= $n} break
        set m [[ord::get_db] findMaster $base$size]
        if {$m ne "NULL"} { $inst swapMaster $m; return "$name -> $base$size" }
    }
    return "$name: no larger size"
}
proc report_over {tag} {
    set over 0; set worst 0
    foreach {pin net} [pad_nets] {
        set s [get_property [get_pins $pin] slew_max]
        if {$s > $worst} { set worst $s }
        if {$s > $::limit} { incr over; if {$tag eq "check"} { puts "OVER $pin $s" } }
    }
    puts "PADSLEW $tag: $over pins over $::limit ns, worst [format %.2f $worst] ns (all corners)"
    return $over
}

estimate_parasitics -placement
if {[info exists ::env(PAD_CHECK)]} {
    foreach d {max min} { report_worst_slack -$d }
    set slow [slow_gates]
    foreach {inst s} $slow { puts "SLOW [$inst getName] [[$inst getMaster] getName] $s" }
    puts "SLOWGATES check: [expr {[llength $slow] / 2}] over $slow_limit ns"
    if {[llength $slow]} { puts stderr "\[ERROR\] gates still over $slow_limit ns"; exit 1 }
    if {[report_over check]} { puts stderr "\[ERROR\] pad input edges still over the limit"; exit 1 }
} else {
    report_over before
    set swapped 0; set moved 0
    foreach {pin net} [pad_nets] {
        set d [driver $net]
        if {$d eq "" || ![is_buf [$d getInst]]} continue
        swap [$d getInst] 16
        if {![[$d getInst] isFixed]} { move_to_pad [$d getInst] $net $pin }
        set up [driver [[[$d getInst] findITerm I] getNet]]
        if {$up ne "" && [is_buf [$up getInst]]} { swap [$up getInst] 8 }
    }
    foreach {inst s} [slow_gates] { puts "SLOW [$inst getName] $s ns: [upsize $inst]" }
    set unseen [unseen_gates]
    foreach inst $unseen { puts "UNSEEN [$inst getName]: [upsize $inst]" }
    puts "[llength $unseen] drivers of long nets without a wire estimate"
    puts "swapped $swapped buffers, moved $moved next to their pads"
    source $::env(SCRIPTS_DIR)/openroad/common/dpl.tcl
    write_views
}
