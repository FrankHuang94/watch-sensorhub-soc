// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_clkctl: per-block clock gates (tech-cells tc_clk_gating), soft resets, chip ID.
// The gated blocks run entirely on their gated clock; their register reads still
// work while gated (the bus adapter is ungated and the registers hold their
// values), but writes and read side effects are ignored until the clock is on.

module wsh_clkctl import wsh_regs_pkg::*; (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        testmode_i,
  // register bus
  input  logic        reg_req_i,
  input  logic        reg_we_i,
  input  logic [11:0] reg_addr_i,
  input  logic [31:0] reg_wdata_i,
  input  logic [31:0] reg_wmask_i,
  output logic [31:0] reg_rdata_o,
  output logic        reg_err_o,
  // gated clocks
  output logic        clk_spi_o,
  output logic        clk_se_o,
  output logic        clk_i2s_o,
  output logic        clk_vad_o,
  // synchronous clear pulses: [0] SPI [1] AON [2] SE [3] I2S [4] VAD
  output logic [4:0]  soft_rst_o
);

  localparam logic [31:0] EnMask = 32'h0000_001D; // SPI, SE, I2S, VAD (AON is never gated)

  logic [31:0] en_q;
  logic [4:0]  soft_rst_q;

  wire wr = reg_req_i & reg_we_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      en_q       <= CLKCTL_CLK_EN_RST;
      soft_rst_q <= '0;
    end else begin
      soft_rst_q <= '0;
      if (wr && reg_addr_i == CLKCTL_CLK_EN) begin
        en_q <= ((en_q & ~reg_wmask_i) | (reg_wdata_i & reg_wmask_i)) & EnMask;
      end
      if (wr && reg_addr_i == CLKCTL_SOFT_RST) begin
        soft_rst_q <= reg_wdata_i[4:0] & reg_wmask_i[4:0];
      end
    end
  end
  assign soft_rst_o = soft_rst_q;

  always_comb begin
    reg_rdata_o = '0;
    reg_err_o   = 1'b0;
    unique case (reg_addr_i)
      CLKCTL_CLK_EN:   reg_rdata_o = en_q;
      CLKCTL_SOFT_RST: reg_rdata_o = '0;
      CLKCTL_ID:       reg_rdata_o = CLKCTL_ID_RST;
      CLKCTL_VERSION:  reg_rdata_o = CLKCTL_VERSION_RST;
      default:         reg_err_o   = reg_req_i;
    endcase
  end

  // The gates are held open while reset is asserted, so every gated block sees clock
  // edges during reset. Silicon flops would reset asynchronously anyway; this makes the
  // reset behave identically in RTL and gate-level simulation, where a reset that is low
  // from time 0 produces no edge (found by sw/test/test_wsh_se.c in Phase 3).
  logic [4:0] gate_en;
  assign gate_en = {en_q[4:2], 1'b0, en_q[0]} | {{3{~rst_ni}}, 1'b0, ~rst_ni};   // bit 1 (AON) unused
  logic unused_gate;
  assign unused_gate = gate_en[1];
  tc_clk_gating i_cg_spi (.clk_i, .en_i(gate_en[0]), .test_en_i(testmode_i), .clk_o(clk_spi_o));
  tc_clk_gating i_cg_se  (.clk_i, .en_i(gate_en[2]), .test_en_i(testmode_i), .clk_o(clk_se_o));
  tc_clk_gating i_cg_i2s (.clk_i, .en_i(gate_en[3]), .test_en_i(testmode_i), .clk_o(clk_i2s_o));
  tc_clk_gating i_cg_vad (.clk_i, .en_i(gate_en[4]), .test_en_i(testmode_i), .clk_o(clk_vad_o));

endmodule
