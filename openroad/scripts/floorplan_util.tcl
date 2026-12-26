# Copyright 2023 ETH Zurich and University of Bologna.
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51

# Authors:
# - Tobias Senti <tsenti@ethz.ch>
# - Jannis Schönleber <janniss@iis.ee.ethz.ch>
# - Philippe Sauter <phsauter@iis.ee.ethz.ch>

# Some useful functions for floorplaning

# place_macro only allows R0, R180, MX, MY
# Example: placeInstance $sram 25 50 R90
proc placeInstance { name x y orient } {
  puts "placing $name at {$x $y} $orient"

  set block [ord::get_db_block]
  set inst [$block findInst $name]
  if {$inst == "NULL"} {
    error "Cannot find instance $name"
  }

  $inst setLocationOrient $orient
  $inst setLocation [ord::microns_to_dbu $x] [ord::microns_to_dbu $y]
  $inst setPlacementStatus FIRM
}

# Add placement blockage over two macros (ie block channels and so on)
proc add_macro_blockage {negative_padding name1 name2} {
  set block [ord::get_db_block]
  set inst1 [odb::dbBlock_findInst $block $name1]
  set inst2 [odb::dbBlock_findInst $block $name2]
  set bb1 [odb::dbInst_getBBox $inst1]
  set bb2 [odb::dbInst_getBBox $inst2]
  # Find min max of X and Y
  set minx [expr min( [odb::dbBox_xMin $bb1], [odb::dbBox_xMin $bb2]) + [ord::microns_to_dbu $negative_padding]]
  set miny [expr min( [odb::dbBox_yMin $bb1], [odb::dbBox_yMin $bb2]) + [ord::microns_to_dbu $negative_padding]]
  set maxx [expr max( [odb::dbBox_xMax $bb1], [odb::dbBox_xMax $bb2]) - [ord::microns_to_dbu $negative_padding]]
  set maxy [expr max( [odb::dbBox_yMax $bb1], [odb::dbBox_yMax $bb2]) - [ord::microns_to_dbu $negative_padding]]

  set blockage [odb::dbBlockage_create [ord::get_db_block] $minx $miny $maxx $maxy]
  return $blockage
}

# WSH-1 (Phase 7, STATUS.md blocker B1): pin-access padding.
# Multi-input cells (four or more inputs) packed side by side leave too few
# Metal2 tracks to reach their pins; the signal engine's configuration muxes
# formed a hotspot the detailed router could not clear. Reserve
# WSH_PAD_SITES empty sites (default 1) on each side of those cells, for every
# placement and legalisation step (stages 02-04 call this after loading).
# WSH_PAD_SITES=0 restores Croc's behaviour.
proc wsh_apply_padding {} {
    set sites [expr {[info exists ::env(WSH_PAD_SITES)] ? $::env(WSH_PAD_SITES) : 1}]
    if {$sites <= 0} {return}
    set patterns {AOI221* OAI221* AOI22* OAI22* AOI211* OAI211* AOI2BB2* OAI2BB2*
                  AOI2B2* OAI2B2* AOI31* OAI31* AO22* AO211* OA211* AND4* NAND4*
                  NOR4* OR4* MUX4* MUX2* MUXI2*}
    set masters {}
    foreach lib [[ord::get_db] getLibs] {
        foreach m [$lib getMasters] {
            foreach p $patterns {
                if {[string match $p [$m getName]]} {lappend masters [$m getName]; break}
            }
        }
    }
    set_placement_padding -masters $masters -left $sites -right $sites
    utl::report "Pin-access padding: $sites site(s) each side on [llength $masters] multi-input masters"
    # The signal engine's configuration selector clusters these two types (2 x the median pin count):
    # 7 violations were left there after 42 routing passes in Phase 11.
    set dense {}
    foreach m $masters { if {[string match AOI221* $m] || [string match AND4* $m]} {lappend dense $m} }
    set wide [expr {[info exists ::env(WSH_PAD_SITES_DENSE)] ? $::env(WSH_PAD_SITES_DENSE) : $sites + 1}]
    set_placement_padding -masters $dense -left $wide -right $wide
    utl::report "Pin-access padding: $wide sites each side on [llength $dense] of them (AOI221, AND4)"
}
