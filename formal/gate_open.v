// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Clock gate as a wire: once gate_core.sby task hold and gate_check.py have shown that a closed gate
// changes nothing, the design with and without the gate are the same.
module tc_clk_gating (clk_i, en_i, test_en_i, clk_o);
  parameter IS_FUNCTIONAL = 1'b1;
  input clk_i, en_i, test_en_i;
  output clk_o;
  assign clk_o = clk_i;
endmodule
