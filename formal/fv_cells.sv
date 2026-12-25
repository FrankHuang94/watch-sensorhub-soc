// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Declaration of the clock-gate cell for the proofs formal/gate_*.sby, which keep it as a black box
// until gate_check.py has read its enable and replaced it by a wire; and the other clock cells.
module tc_clk_gating #(parameter bit IS_FUNCTIONAL = 1'b1) (
  input  logic clk_i,
  input  logic en_i,
  input  logic test_en_i,
  output logic clk_o
);
endmodule

module tc_clk_mux2 (input logic clk0_i, input logic clk1_i, input logic clk_sel_i, output logic clk_o);
  assign clk_o = clk_sel_i ? clk1_i : clk0_i;
endmodule

module tc_clk_inverter (input logic clk_i, output logic clk_o);
  assign clk_o = ~clk_i;
endmodule
