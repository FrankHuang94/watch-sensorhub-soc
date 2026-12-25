// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_clkctl: per-block clock gates (tech-cells tc_clk_gating), soft resets, chip ID.
// The gated blocks run entirely on their gated clock. With CLK_EN = 0 their registers
// still read (they hold their values) but ignore writes and read side effects. With
// CLK_EN = 1 any awake bus manager opens the gate, so every access works (ADR 0015).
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
  // activity: automatic gates (ADR 0015)
  input  logic        bus_awake_i,       // a register access is possible this cycle
  input  logic        spi_need_i,        // the block changes state this cycle
  input  logic        se_need_i,
  input  logic        vad_need_i,
  output logic [2:0]  periph_clk_en_o,   // {TIMER, GPIO, UART}
  output logic        force_cpu_o,
  output logic        force_bus_o,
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
  logic [2:0]  periph_en_q;
  logic [9:0]  force_q;
  localparam logic [9:0] ForceMask = 10'h315; // SPI, SE, VAD, CPU, BUS

  wire wr = reg_req_i & reg_we_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      en_q       <= CLKCTL_CLK_EN_RST;
      soft_rst_q <= '0;
      periph_en_q <= CLKCTL_PERIPH_EN_RST[2:0];
      force_q    <= CLKCTL_GATE_FORCE_RST[9:0];
    end else begin
      soft_rst_q <= '0;
      if (wr && reg_addr_i == CLKCTL_CLK_EN) begin
        en_q <= ((en_q & ~reg_wmask_i) | (reg_wdata_i & reg_wmask_i)) & EnMask;
      end
      if (wr && reg_addr_i == CLKCTL_PERIPH_EN) begin
        periph_en_q <= (periph_en_q & ~reg_wmask_i[2:0]) | (reg_wdata_i[2:0] & reg_wmask_i[2:0]);
      end
      if (wr && reg_addr_i == CLKCTL_GATE_FORCE) begin
        force_q <= ((force_q & ~reg_wmask_i[9:0]) | (reg_wdata_i[9:0] & reg_wmask_i[9:0])) & ForceMask;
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
      CLKCTL_PERIPH_EN:  reg_rdata_o = {29'b0, periph_en_q};
      CLKCTL_GATE_FORCE: reg_rdata_o = {22'b0, force_q};
      default:         reg_err_o   = reg_req_i;
    endcase
  end

  // The gates are held open while reset is asserted, so every gated block sees clock
  // edges during reset. Silicon flops would reset asynchronously anyway; this makes the
  // reset behave identically in RTL and gate-level simulation, where a reset that is low
  // from time 0 produces no edge (found by sw/test/test_wsh_se.c in Phase 3).
  // SPI, SE and VAD (ADR 0015): with CLK_EN set the clock runs only while the block has
  // work (*_need_i), while the bus is awake (so no register access is missed and
  // no address decoding ends up in a clock-enable path) or while GATE_FORCE is set.
  logic spi_on, se_on, vad_on;
  assign spi_on = en_q[0] & (spi_need_i | bus_awake_i | force_q[0]);
  assign se_on  = en_q[2] & (se_need_i  | bus_awake_i | force_q[2]);
  assign vad_on = en_q[4] & (vad_need_i | bus_awake_i | force_q[4]);
  tc_clk_gating i_cg_spi (.clk_i, .en_i(spi_on  | ~rst_ni), .test_en_i(testmode_i), .clk_o(clk_spi_o));
  tc_clk_gating i_cg_se  (.clk_i, .en_i(se_on   | ~rst_ni), .test_en_i(testmode_i), .clk_o(clk_se_o));
  tc_clk_gating i_cg_i2s (.clk_i, .en_i(en_q[3] | ~rst_ni), .test_en_i(testmode_i), .clk_o(clk_i2s_o));
  tc_clk_gating i_cg_vad (.clk_i, .en_i(vad_on  | ~rst_ni), .test_en_i(testmode_i), .clk_o(clk_vad_o));

  assign periph_clk_en_o = periph_en_q;
  assign force_cpu_o     = force_q[8];
  assign force_bus_o     = force_q[9];

endmodule
