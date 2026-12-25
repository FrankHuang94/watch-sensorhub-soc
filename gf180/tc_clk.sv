// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// PULP clock cells mapped to the GF180MCU 7-track 5 V library, run at 3.3 V (ADR 0013).
// Same modules as ihp13/tc_clk.sv.

module tc_clk_inverter (
  input  logic clk_i,
  output logic clk_o
);
  (* keep *)(* dont_touch = "true" *)
  gf180mcu_fd_sc_mcu7t5v0__clkinv_4 i_inv (.I(clk_i), .ZN(clk_o));
endmodule

module tc_clk_buffer (
  input  logic clk_i,
  output logic clk_o
);
  (* keep *)(* dont_touch = "true" *)
  gf180mcu_fd_sc_mcu7t5v0__clkbuf_4 i_buf (.I(clk_i), .Z(clk_o));
endmodule

module tc_clk_mux2 (
  input  logic clk0_i,
  input  logic clk1_i,
  input  logic clk_sel_i,
  output logic clk_o
);
  (* keep *)(* dont_touch = "true" *)
  gf180mcu_fd_sc_mcu7t5v0__mux2_4 i_mux (.I0(clk0_i), .I1(clk1_i), .S(clk_sel_i), .Z(clk_o));
endmodule

module tc_clk_xor2 (
  input  logic clk0_i,
  input  logic clk1_i,
  output logic clk_o
);
  (* keep *)(* dont_touch = "true" *)
  gf180mcu_fd_sc_mcu7t5v0__xor2_4 i_xor (.A1(clk0_i), .A2(clk1_i), .Z(clk_o));
endmodule

module tc_clk_gating #(
  parameter bit IS_FUNCTIONAL = 1'b1
) (
  input  logic clk_i,
  input  logic en_i,
  input  logic test_en_i,
  output logic clk_o
);
  if (IS_FUNCTIONAL || `ifdef USE_CLKGATE 1 `else 0 `endif) begin : gen_clkgate
    (* keep *)(* dont_touch = "true" *)
    gf180mcu_fd_sc_mcu7t5v0__icgtp_4 i_clkgate (
      .TE(test_en_i), .E(en_i), .CLK(clk_i), .Q(clk_o)
    );
  end else begin : gen_no_clkgate
    assign clk_o = clk_i;
  end
endmodule
