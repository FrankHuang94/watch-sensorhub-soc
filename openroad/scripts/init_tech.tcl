# Copyright 2023 ETH Zurich and University of Bologna.
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51

# Authors:
# - Tobias Senti      <tsenti@ethz.ch>
# - Jannis Schönleber <janniss@iis.ee.ethz.ch>
# - Philippe Sauter   <phsauter@iis.ee.ethz.ch>

# All paths relative to openroad/
# Initialize the PDK: EZ130 8T standard cells, SG13CMOS5L IO cells,
# IHP SRAM macros and the 5-metal SG13CMOS5L back-end.

set pdk_cells_lib ../technology/lib
set pdk_cells_lef ../technology/lef
set pdk_sram_lib  ../technology/lib
set pdk_sram_lef  ../technology/lef
set pdk_io_lib    ../technology/lib
set pdk_io_lef    ../technology/lef
set pdk_pad_lef   ../technology/lef

# LIB
# WSH-1 (Phase 12, ADR 0016): WSH_SLOW_CORNER=1 adds corner "ss" (1.08 V, 125 C) for cells, pads and
# SRAMs, so that placement, clock tree and routing repair see it. run_backend.sh sets it. The cell
# library comes from scripts/fetch_pdk_extras.sh (same pinned archive as the typical one).
set slow_corner [expr {[info exists ::env(WSH_SLOW_CORNER)] && $::env(WSH_SLOW_CORNER)}]
set pdk_slow_cells ../build/pdk_extra/ez130_8t_ss_1p08v_125c.lib
if {$slow_corner && ![file exists $pdk_slow_cells]} {
	utl::error FLW 12 "$pdk_slow_cells is missing: run scripts/fetch_pdk_extras.sh, or set WSH_SLOW_CORNER=0"
}
define_corners {*}[expr {$slow_corner ? {tt ff ss} : {tt ff}}]

puts "Init standard cells"
# WSH-1: WSH_STDCELL_TT_LIB swaps the standard-cell library of corner "tt" (e.g. the
# slow corner ez130_8t_ss_1p08v_125c.lib for scripts/sta_postroute.tcl); default unchanged
read_liberty -corner tt [expr {[info exists ::env(WSH_STDCELL_TT_LIB)] ? $::env(WSH_STDCELL_TT_LIB) : "${pdk_cells_lib}/ez130_8t_tt_1p20v_25c.lib"}]
read_liberty -corner ff ${pdk_cells_lib}/ez130_8t_ff_1p32v_m40c.lib
if {$slow_corner} {read_liberty -corner ss $pdk_slow_cells}

puts "Init IO cells"
# WSH-1 (Phase 8): WSH_IO_TT_LIB and WSH_SRAM_TT_LIBS (glob pattern) do the same for pads and SRAMs
read_liberty -corner tt [expr {[info exists ::env(WSH_IO_TT_LIB)] ? $::env(WSH_IO_TT_LIB) : "${pdk_io_lib}/sg13cmos5l_io_typ_1p2V_3p3V_25C.lib"}]
read_liberty -corner ff ${pdk_io_lib}/sg13cmos5l_io_fast_1p32V_3p6V_m40C.lib
if {$slow_corner} {
	read_liberty -corner ss ../ihp13/sg13cmos5l/libs.ref/sg13cmos5l_io/lib/sg13cmos5l_io_slow_1p08V_3p0V_125C.lib
}

puts "Init SRAM macros"
foreach file [glob [expr {[info exists ::env(WSH_SRAM_TT_LIBS)] ? $::env(WSH_SRAM_TT_LIBS) : "$pdk_sram_lib/RM_IHPSG13*_typ_1p20V_25C.lib"}]] {
	read_liberty -corner tt "$file"
}

foreach file [glob -directory $pdk_sram_lib RM_IHPSG13*_fast_1p32V_m55C.lib] {
	read_liberty -corner ff "$file"
	if {$slow_corner} {
		set n [string map {_fast_1p32V_m55C _slow_1p08V_125C} [file tail $file]]
		read_liberty -corner ss ../ihp13/sg13g2/ihp-sg13g2/libs.ref/sg13g2_sram/lib/$n
	}
}

puts "Init tech-lef"
read_lef ${pdk_cells_lef}/ez130_cmos5l_tech.lef

puts "Init cell-lef"
read_lef ${pdk_cells_lef}/ez130_8t.lef
read_lef ${pdk_io_lef}/sg13cmos5l_io.lef
read_lef ${pdk_pad_lef}/bondpad5l_70x70.lef

foreach file [glob -directory $pdk_sram_lef RM_IHPSG13*.lef] {
	read_lef "$file"
}

# Set layers used for estimate_parasitics
# WSH-1 (Phase 7): Croc derives the estimate from Metal3's LEF values
# (0.092 fF/um, 0.52 ohm/um: no coupling, no vias). OpenRCX on our routed chip
# measured 0.185 fF/um and 3.76 ohm/um (vias included) on average, and timing
# repair against the LEF values left -6.6 ns after routing. WSH_WIRE_RC=lef
# restores Croc's behaviour; otherwise WSH_WIRE_R (kohm/um) and WSH_WIRE_C
# (pF/um) default to the measured values. ADR 0011 item 8.
proc setDefaultParasitics {} {
	if {[info exists ::env(WSH_WIRE_RC)] && $::env(WSH_WIRE_RC) eq "lef"} {
		set_wire_rc -clock -layer Metal3
		set_wire_rc -signal -layer Metal3
		return
	}
	set r [expr {[info exists ::env(WSH_WIRE_R)] ? $::env(WSH_WIRE_R) : 0.00376}]
	set c [expr {[info exists ::env(WSH_WIRE_C)] ? $::env(WSH_WIRE_C) : 0.000185}]
	set_wire_rc -clock  -resistance $r -capacitance $c
	set_wire_rc -signal -resistance $r -capacitance $c
	# estimate_parasitics -global_routing uses per-layer values instead
	# (0.515 ohm/um is the LEF's sheet resistance at minimum width; vias come from the LEF.
	# Without -resistance, set_layer_rc sets it to zero: ADR 0012 item 7, fixed in ADR 0016.)
	foreach layer {Metal2 Metal3 Metal4} {set_layer_rc -layer $layer -resistance 0.000515 -capacitance $c}
}

# WSH-1 (Phase 12, ADR 0016): timing repair aims for this much setup margin (ns) instead of stopping at
# zero, so that the last steps of the layout do not end below it
set setupMargin [expr {[info exists ::env(WSH_SETUP_MARGIN)] ? $::env(WSH_SETUP_MARGIN) : 0.8}]

# Tie cell pins
set tieHiPin "TIEHI/Y"
set tieLoPin "TIELO/Y"

# Tap cell insertion
proc insertTapCells {} {
	utl::report "Inserting tap cells"
	tapcell \
		-distance       40 \
		-tapcell_master WELLTAP \
		-endcap_master  WELLTAP \
		-halo_width_x 1 -halo_width_y 1
}

set ctsBuf [ list BUFX24 BUFX16 BUFX12 BUFX8 ]
set ctsBufRoot BUFX24

# disallow OR from inserting these cells
set dont_use_cells [list sg13cmos5l_IOPad* ]
set ioDrivingCell sg13cmos5l_IOPadOut16mA

set stdfill [ list FILLER16 FILLER8 FILLER4 FILLER2 FILLER1 ]


set iocorner sg13cmos5l_Corner
set iofill [ list sg13cmos5l_Filler10000 sg13cmos5l_Filler4000 sg13cmos5l_Filler2000 sg13cmos5l_Filler1000 sg13cmos5l_Filler400 sg13cmos5l_Filler200 ]
set iosite sg13cmos5l_ioSite
set iocornersite sg13cmos5l_cornerSite
set bondPadCell bondpad5l_70x70
