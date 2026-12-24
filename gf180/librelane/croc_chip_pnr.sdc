# Copyright 2026 WSH-1 contributors
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# Constraints for placement, repair and routing: croc_chip.sdc, which signs the chip off, with 5 ns
# taken from the system clock's setup time. Placement-level wire estimates are about 4 ns optimistic
# at the slow corner, and the timing repair stops at zero violations whatever slack margin it is
# given, so the margin has to be in the constraint (ADR 0013 item 9).
source $::env(DESIGN_DIR)/cfg/croc_chip.sdc
set_clock_uncertainty -setup [expr {$::env(CLOCK_UNCERTAINTY_CONSTRAINT) + 5.0}] [get_clocks clk_sys]
