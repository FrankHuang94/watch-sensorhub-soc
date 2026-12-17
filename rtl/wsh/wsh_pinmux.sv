// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_pinmux: lets WSH functions take over fixed GPIO pads (no padframe change)
// and drives HOST_WAKE from latched detector events without CPU involvement.
// Pad inputs (SPI MISO, I2S SD) are taken from Croc's synchronized GPIO inputs
// by the consumers directly; this block only muxes outputs and output enables.

module wsh_pinmux import wsh_regs_pkg::*; #(
  parameter int unsigned GpioCount = 32,
  parameter int unsigned PinSpiSck  = 20,
  parameter int unsigned PinSpiMosi = 21,
  parameter int unsigned PinSpiMiso = 22,
  parameter int unsigned PinSpiCs0  = 23,
  parameter int unsigned PinSpiCs1  = 24,
  parameter int unsigned PinI2sSck  = 25,
  parameter int unsigned PinI2sWs   = 26,
  parameter int unsigned PinI2sSd   = 27,
  parameter int unsigned PinWake    = 28
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  logic                 clear_i,
  // register bus
  input  logic                 reg_req_i,
  input  logic                 reg_we_i,
  input  logic [11:0]          reg_addr_i,
  input  logic [31:0]          reg_wdata_i,
  input  logic [31:0]          reg_wmask_i,
  output logic [31:0]          reg_rdata_o,
  output logic                 reg_err_o,
  // Croc GPIO block outputs
  input  logic [GpioCount-1:0] gpio_o_i,
  input  logic [GpioCount-1:0] gpio_oe_i,
  // to the pads
  output logic [GpioCount-1:0] pad_o,
  output logic [GpioCount-1:0] pad_oe_o,
  // WSH functions
  input  logic                 spi_sck_i,
  input  logic                 spi_mosi_i,
  input  logic                 spi_cs0_n_i,
  input  logic                 spi_cs1_n_i,
  input  logic                 i2s_sck_i,
  input  logic                 i2s_ws_i,
  // wake events, one-cycle pulses: [0] wrist raise [1] VAD onset [2] HR range
  // [3] step goal [4] watchdog bark
  input  logic [4:0]           wake_evt_i,
  output logic                 host_wake_o
);

  logic [2:0] en_q;
  logic [4:0] src_en_q, status_q;
  logic       pol_q, force_q;

  wire wr = reg_req_i & reg_we_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      en_q     <= PINMUX_EN_RST[2:0];
      src_en_q <= PINMUX_WAKE_SRC_EN_RST[4:0];
      status_q <= '0;
      pol_q    <= PINMUX_WAKE_CTRL_RST[PINMUX_WAKE_CTRL_POL_LSB];
      force_q  <= PINMUX_WAKE_CTRL_RST[PINMUX_WAKE_CTRL_SW_FORCE_LSB];
    end else if (clear_i) begin
      status_q <= '0;
    end else begin
      // events set, W1C clears; a set in the same cycle wins
      logic [4:0] clr;
      clr = (wr && reg_addr_i == PINMUX_WAKE_STATUS) ? (reg_wdata_i[4:0] & reg_wmask_i[4:0]) : '0;
      status_q <= (status_q & ~clr) | wake_evt_i;
      if (wr && reg_addr_i == PINMUX_EN)
        en_q <= (en_q & ~reg_wmask_i[2:0]) | (reg_wdata_i[2:0] & reg_wmask_i[2:0]);
      if (wr && reg_addr_i == PINMUX_WAKE_SRC_EN)
        src_en_q <= (src_en_q & ~reg_wmask_i[4:0]) | (reg_wdata_i[4:0] & reg_wmask_i[4:0]);
      if (wr && reg_addr_i == PINMUX_WAKE_CTRL) begin
        if (reg_wmask_i[0]) pol_q   <= reg_wdata_i[PINMUX_WAKE_CTRL_POL_LSB];
        if (reg_wmask_i[8]) force_q <= reg_wdata_i[PINMUX_WAKE_CTRL_SW_FORCE_LSB];
      end
    end
  end

  // registered so the pad never sees a combinational glitch
  logic wake_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) wake_q <= 1'b0;
    else         wake_q <= force_q | (|(status_q & src_en_q));
  end
  assign host_wake_o = wake_q;

  always_comb begin
    pad_o    = gpio_o_i;
    pad_oe_o = gpio_oe_i;
    if (en_q[0]) begin
      pad_o[PinSpiSck]  = spi_sck_i;   pad_oe_o[PinSpiSck]  = 1'b1;
      pad_o[PinSpiMosi] = spi_mosi_i;  pad_oe_o[PinSpiMosi] = 1'b1;
      pad_o[PinSpiCs0]  = spi_cs0_n_i; pad_oe_o[PinSpiCs0]  = 1'b1;
      pad_o[PinSpiCs1]  = spi_cs1_n_i; pad_oe_o[PinSpiCs1]  = 1'b1;
      pad_o[PinSpiMiso] = 1'b0;        pad_oe_o[PinSpiMiso] = 1'b0;
    end
    if (en_q[1]) begin
      pad_o[PinI2sSck] = i2s_sck_i; pad_oe_o[PinI2sSck] = 1'b1;
      pad_o[PinI2sWs]  = i2s_ws_i;  pad_oe_o[PinI2sWs]  = 1'b1;
      pad_o[PinI2sSd]  = 1'b0;      pad_oe_o[PinI2sSd]  = 1'b0;
    end
    if (en_q[2]) begin
      pad_o[PinWake] = wake_q ^ ~pol_q; pad_oe_o[PinWake] = 1'b1;
    end
  end

  always_comb begin
    reg_rdata_o = '0;
    reg_err_o   = 1'b0;
    unique case (reg_addr_i)
      PINMUX_EN:          reg_rdata_o = {29'b0, en_q};
      PINMUX_WAKE_SRC_EN: reg_rdata_o = {27'b0, src_en_q};
      PINMUX_WAKE_STATUS: reg_rdata_o = {27'b0, status_q};
      PINMUX_WAKE_CTRL:   reg_rdata_o = {23'b0, force_q, 7'b0, pol_q};
      default:            reg_err_o   = reg_req_i;
    endcase
  end

endmodule
