# Copyright (c) 2022 ETH Zurich and University of Bologna.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Authors:
# - Philippe Sauter <phsauter@iis.ee.ethz.ch>

# This flows assumes it is beign executed in the yosys/ directory
# but just to be sure, we go there
if {[info script] ne ""} {
    cd "[file dirname [info script]]/../"
}

# Configuration variables are in yosys_common
source scripts/yosys_common.tcl

# ABC logic optimization script
set abc_script [processAbcScript scripts/abc-opt.script]

# read liberty files and prepare some variables
set abc_constr src/abc.constr
if {[info exists ::env(WSH_TECH)] && $::env(WSH_TECH) eq "gf180"} {
    source ../gf180/yosys_tech.tcl   ;# WSH-1 Phase 9
} else {
    source scripts/init_tech.tcl
}

yosys plugin -i slang.so
# default from yosys_common.tcl: top_design=croc_chip; sv_flist=./croc.flist
yosys read_slang --top $top_design -f $sv_flist \
        --cmd-rename +define,+define \
        --keep-hierarchy \
        --allow-use-before-declare

# preserve hierarchy of selected modules/instances
# 't' means type as in select all instances of this type/module
# yosys-slang uniquifies all modules with the naming scheme:
# <module-name>$<instance-name> -> match for t:<module-name>$$
yosys setattr -set keep_hierarchy 1 "t:croc_soc$*"
yosys setattr -set keep_hierarchy 1 "t:croc_domain$*"
yosys setattr -set keep_hierarchy 1 "t:user_domain$*"
yosys setattr -set keep_hierarchy 1 "t:core_wrap$*"
yosys setattr -set keep_hierarchy 1 "t:cve2_register_file_ff$*"
yosys setattr -set keep_hierarchy 1 "t:cve2_cs_registers$*"
yosys setattr -set keep_hierarchy 1 "t:dmi_jtag$*"
yosys setattr -set keep_hierarchy 1 "t:dm_top$*"
yosys setattr -set keep_hierarchy 1 "t:gpio$*"
yosys setattr -set keep_hierarchy 1 "t:clint$*"
yosys setattr -set keep_hierarchy 1 "t:bootrom$*"
yosys setattr -set keep_hierarchy 1 "t:obi_timer$*"
yosys setattr -set keep_hierarchy 1 "t:croc_idma$*"
yosys setattr -set keep_hierarchy 1 "t:obi_uart$*"
yosys setattr -set keep_hierarchy 1 "t:soc_ctrl_regs$*"
yosys setattr -set keep_hierarchy 1 "t:tc_clk*$*"
yosys setattr -set keep_hierarchy 1 "t:tc_sram_impl$*"
yosys setattr -set keep_hierarchy 1 "t:cdc_reset*$*"
yosys setattr -set keep_hierarchy 1 "t:cdc*phase_*$*"
yosys setattr -set keep_hierarchy 1 "t:cdc*_src*$*"
yosys setattr -set keep_hierarchy 1 "t:cdc*_dst*$*"
yosys setattr -set keep_hierarchy 1 "t:sync$*"
# WSH-1: WSH_SYN_HIER=1 keeps each WSH block a separate module (area by block)
if {[info exists ::env(WSH_SYN_HIER)] && $::env(WSH_SYN_HIER)} {
    yosys setattr -set keep_hierarchy 1 "t:wsh_*$*"
}


# blackbox modules (applies the *blackbox* attribute)
yosys blackbox "t:tc_sram_blackbox$*"

# map dont_touch attribute commonly applied to output-nets of async regs to keep
yosys attrmap -rename dont_touch keep
yosys attrmap -tocase keep -imap keep="true" keep=1
# copy the keep attribute to their driving cells (retain on net for debugging)
yosys attrmvcp -copy -attr keep


# -----------------------------------------------------------------------------
# this section heavily borrows from the yosys synth command:
# synth - check
yosys hierarchy -top $top_design
yosys check
yosys proc
yosys tee -q -o "${rep_dir}/${proj_name}_elaborated.rpt" stat
yosys write_verilog -norename -noexpr -attr2comment ${tmp_dir}/${proj_name}_yosys_elaborated.v

# synth - coarse:
# similar to yosys synth -run coarse -noalumacc
yosys opt_expr
yosys opt -noff
yosys fsm
yosys wreduce 
yosys peepopt
yosys opt_clean
yosys opt -full
yosys booth
yosys share
yosys opt
yosys memory -nomap
yosys memory_map
yosys opt -fast

yosys opt_dff -sat -nodffe -nosdff
yosys share
yosys opt -full
yosys clean -purge

yosys clean -purge
yosys write_verilog -norename -noexpr ${tmp_dir}/${proj_name}_yosys_abstract.v
yosys tee -q -o "${rep_dir}/${proj_name}_abstract.rpt" stat -width -tech cmos

# WSH-1 (Phase 12, ADR 0016): synthesis recipe, see the mapping step below. "mixed" is the default for
# IHP 130 nm; the GF180 port (10 MHz) keeps "area".
set gf180  [expr {[info exists ::env(WSH_TECH)] && $::env(WSH_TECH) eq "gf180"}]
set recipe [expr {[info exists ::env(WSH_SYN_ABC)] ? $::env(WSH_SYN_ABC) : ($gf180 ? "area" : "mixed")}]
# Carry structure of the adders outside the sensor hub, for "mixed": kogge-stone (fastest), sklansky,
# han-carlson, or brent-kung (Yosys' own, used by the other recipes).
set adder [expr {[info exists ::env(WSH_SYN_ADDER)] ? $::env(WSH_SYN_ADDER) : "kogge-stone"}]
if {$recipe eq "mixed" && $adder ne "brent-kung"} {
    yosys techmap -map +/techmap.v -map +/choices/$adder.v * user_domain* wsh_* %u %d
}
yosys techmap
yosys opt -fast
yosys clean -purge


# -----------------------------------------------------------------------------
yosys tee -q -o "${rep_dir}/${proj_name}_generic.rpt" stat -tech cmos

# flatten all hierarchy except marked modules
yosys flatten
yosys write_verilog -norename ${tmp_dir}/${proj_name}_flatten.v
# yosys opt_hier

yosys clean -purge


# -----------------------------------------------------------------------------
# Preserve flip-flop names as far as possible
# split internal nets
yosys splitnets -format __v
# rename DFFs from the driven signal
yosys rename -wire -suffix _reg t:*DFF*
yosys write_verilog -norename ${tmp_dir}/${proj_name}_yosys_rename.v
yosys select -write ${rep_dir}/${proj_name}_registers.rpt t:*DFF*
# rename all other cells
yosys autoname t:*DFF* %n
yosys clean -purge

# print paths to important instances (hierarchy and naming is final here)
yosys select -write ${rep_dir}/${proj_name}_registers.rpt t:*DFF*
yosys tee -q -o ${rep_dir}/${proj_name}_instances.rpt  select -list "t:RM_IHPSG13_*"
yosys tee -q -a ${rep_dir}/${proj_name}_instances.rpt  select -list "t:tc_sram_blackbox$*"


# -----------------------------------------------------------------------------
# mapping to technology

# first map flip-flops
yosys dfflibmap {*}$tech_cells_args

# then perform bit-level optimization and mapping on all combinational clouds in ABC
# target period (per optimized block/module) in picoseconds
# WSH-1 (ADR 0010): 50 MHz; WSH_SYN_PERIOD_PS overrides the period.
set period_ps [expr {[info exists ::env(WSH_SYN_PERIOD_PS)] ? $::env(WSH_SYN_PERIOD_PS) : 20000}]
# WSH_SYN_ABC: "area" = abc-area.script everywhere (WSH-1 area-oriented recipe: choices, area-recovering
# mapping to the delay target, buffering, sizing; ADR 0010). "delay" = Croc's abc-opt.script everywhere.
# "mixed" = Croc's recipe for the CPU, bus and peripherals, area recipe for the sensor hub (user_domain);
# WSH_SYN_SPEED_PS is the target of the speed part: 10 ns at the typical corner is about 16 ns at the slow one.
puts "using: period_ps  = $period_ps, ABC recipe = $recipe"
proc runAbc {script ps args} {
    global tech_cells_args abc_constr dont_use_args
    # pre-process abc file (written to tmp directory)
    yosys abc {*}$tech_cells_args -D $ps -script [processAbcScript $script] -constr $abc_constr \
              {*}$dont_use_args -showtmp {*}$args
}
switch $recipe {
    area    { runAbc scripts/abc-area.script $period_ps }
    delay   { runAbc scripts/abc-opt.script $period_ps }
    mixed   {
        set speed_ps [expr {[info exists ::env(WSH_SYN_SPEED_PS)] ? $::env(WSH_SYN_SPEED_PS) : 10000}]
        runAbc scripts/abc-area.script $period_ps user_domain*
        runAbc scripts/abc-opt.script  $speed_ps  * user_domain* %d
    }
    default { error "WSH_SYN_ABC: unknown recipe $recipe" }
}
yosys clean -purge


# -----------------------------------------------------------------------------
# prep for openROAD
yosys write_verilog -norename -noexpr -attr2comment ${out_dir}/netlist_debug.v

yosys splitnets -ports -format __v
yosys setundef -zero
yosys clean -purge
# map constants to tie cells
yosys hilomap -singleton -hicell {*}$tech_cell_tiehi -locell {*}$tech_cell_tielo

# final reports
yosys tee -q -o "${rep_dir}/${proj_name}_synth.rpt" check
yosys tee -q -o "${rep_dir}/${proj_name}_area.rpt" stat -top $top_design {*}$liberty_args
yosys tee -q -o "${rep_dir}/${proj_name}_area_logic.rpt" stat -top $top_design {*}$tech_cells_args

# final netlist
yosys write_verilog -noattr -noexpr -nohex -nodec ${out_dir}/${proj_name}_yosys.v
