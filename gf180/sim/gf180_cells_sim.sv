// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Functional models Verilator can simulate, for the GF180MCU cells whose vendor models it cannot:
// the flip-flop and clock-gate types this netlist uses (vendor: user-defined primitives) and the pads
// (vendor: resistive switches). The SRAM is here because the vendor model reads its inputs 100 ps after
// the clock edge, when a zero-delay netlist has already changed them; this one has the same function but
// samples at the edge (hold time at the real pins is static timing analysis' job). Combinational cells
// use the vendor models.
// gf180/sim_gate.sh stops if the netlist contains a sequential cell that is not listed here.

`define WSH_FF(name_) \
module name_ (input logic CLK, input logic D, output logic Q); \
  always_ff @(posedge CLK) Q <= D; \
endmodule
`define WSH_FFR(name_) \
module name_ (input logic CLK, input logic D, input logic RN, output logic Q); \
  always_ff @(posedge CLK or negedge RN) if (!RN) Q <= 1'b0; else Q <= D; \
endmodule
`define WSH_FFS(name_) \
module name_ (input logic CLK, input logic D, input logic SETN, output logic Q); \
  always_ff @(posedge CLK or negedge SETN) if (!SETN) Q <= 1'b1; else Q <= D; \
endmodule
`define WSH_ICG(name_) \
module name_ (input logic TE, input logic E, input logic CLK, output logic Q); \
  logic en; \
  always_latch if (!CLK) en = E | TE; \
  assign Q = CLK & en; \
endmodule

`WSH_FF(gf180mcu_fd_sc_mcu7t5v0__dffq_1)
`WSH_FF(gf180mcu_fd_sc_mcu7t5v0__dffq_2)
`WSH_FF(gf180mcu_fd_sc_mcu7t5v0__dffq_4)
`WSH_FFR(gf180mcu_fd_sc_mcu7t5v0__dffrnq_1)
`WSH_FFR(gf180mcu_fd_sc_mcu7t5v0__dffrnq_2)
`WSH_FFR(gf180mcu_fd_sc_mcu7t5v0__dffrnq_4)
`WSH_FFS(gf180mcu_fd_sc_mcu7t5v0__dffsnq_1)
`WSH_FFS(gf180mcu_fd_sc_mcu7t5v0__dffsnq_2)
`WSH_FFS(gf180mcu_fd_sc_mcu7t5v0__dffsnq_4)
`WSH_ICG(gf180mcu_fd_sc_mcu7t5v0__icgtp_1)
`WSH_ICG(gf180mcu_fd_sc_mcu7t5v0__icgtp_2)
`WSH_ICG(gf180mcu_fd_sc_mcu7t5v0__icgtp_4)

module gf180mcu_fd_io__in_c (input logic PU, input logic PD, input logic PAD, output logic Y);
  assign Y = PAD;
endmodule

module gf180mcu_fd_io__in_s (input logic PU, input logic PD, input logic PAD, output logic Y);
  assign Y = PAD;
endmodule

module gf180mcu_fd_io__bi_24t (
  input  logic CS, input logic SL, input logic IE, input logic OE, input logic PU, input logic PD,
  input  logic A,
  inout  wire  PAD,
  output logic Y
);
  assign PAD = OE ? A : 1'bz;
  assign Y   = PAD & IE;
endmodule

module gf180mcu_fd_ip_sram__sram512x8m8wm1 (
  input  logic       CLK, input logic CEN, input logic GWEN,
  input  logic [7:0] WEN,
  input  logic [8:0] A,
  input  logic [7:0] D,
  output logic [7:0] Q
);
  logic [7:0] mem [512];
  always_ff @(posedge CLK) begin
    if (!CEN && !GWEN && !(&WEN)) mem[A] <= (mem[A] & WEN) | (D & ~WEN);  // Q holds during a write
    else if (!CEN && GWEN)        Q <= mem[A];
  end
endmodule
