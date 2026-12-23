# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Mapped netlist -> flat netlist without alias assigns, which is what LibreLane's checks expect.
yosys -import
set d $::env(WSH_SYN_DIR)/out
set r $::env(PDK_ROOT)/gf180mcuD/libs.ref
read_liberty -lib $r/gf180mcu_fd_sc_mcu7t5v0/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_3v30.lib
read_liberty -lib $r/gf180mcu_ocd_ip_sram/lib/gf180mcu_ocd_ip_sram__sram1024x8m8wm1__tt_025C_3v30.lib
read_verilog -lib $r/gf180mcu_fd_io/verilog/gf180mcu_fd_io__blackbox.v
foreach f [glob $::env(WS_TEMPLATE)/ip/*/vh/*.v] { read_verilog -lib $f }
read_verilog $d/croc_yosys.v
hierarchy -check -top croc_chip
yosys setattr -set keep 1 c:*        ;# supply pads and ID cells have no signals
flatten -noscopeinfo
splitnets
opt_clean -purge
yosys check -assert
write_verilog -noattr -noexpr -nohex -nodec $d/croc_flat.v
