// Copyright 2024 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Authors:
// - Philippe Sauter <phsauter@iis.ee.ethz.ch>

module croc_soc import croc_pkg::*; #(
  parameter int unsigned GpioCount = 16
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic ref_clk_i,
  input  logic testmode_i,
  output logic status_o,

  input  logic jtag_tck_i,
  input  logic jtag_tdi_i,
  output logic jtag_tdo_o,
  input  logic jtag_tms_i,
  input  logic jtag_trst_ni,

  input  logic uart_rx_i,
  output logic uart_tx_o,

  input  logic [GpioCount-1:0] gpio_i,       // Input from GPIO pins
  output logic [GpioCount-1:0] gpio_o,       // Output to GPIO pins
  output logic [GpioCount-1:0] gpio_out_en_o // Output enable signal; 0 -> input, 1 -> output
);

  logic synced_rst_n;

  // WSH-1: watchdog bite -> SoC reset. The request is stretched by a counter that
  // only the pad reset clears, so there is no loop through asynchronous resets.
  logic       wdt_bite;
  logic [3:0] wdt_rst_cnt_q;
  logic       wdt_rst_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      wdt_rst_cnt_q <= '0;
      wdt_rst_q     <= 1'b0;
    end else if (wdt_bite && wdt_rst_cnt_q == '0 && !wdt_rst_q) begin
      wdt_rst_cnt_q <= 4'hF;
      wdt_rst_q     <= 1'b1;
    end else if (wdt_rst_cnt_q != '0) begin
      wdt_rst_cnt_q <= wdt_rst_cnt_q - 4'd1;
      wdt_rst_q     <= (wdt_rst_cnt_q != 4'd1);
    end
  end
  // WSH-1 Phase 10: reset cause for the firmware (AON.RST_CAUSE). Set by a watchdog bite and
  // cleared only by the reset pin, so it is still there when the SoC comes back up.
  logic wdt_cause_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)        wdt_cause_q <= 1'b0;
    else if (wdt_rst_q) wdt_cause_q <= 1'b1;
  end

  logic soc_rst_n;
  assign soc_rst_n = rst_ni & ~wdt_rst_q;

  rstgen i_rstgen (
    .clk_i,
    .rst_ni ( soc_rst_n ),
    .test_mode_i ( testmode_i ),
    .rst_no      ( synced_rst_n ),
    .init_no     ()
  );

// Connection between Croc_domain and User_domain: User Sbr, Croc Mgr
sbr_obi_req_t user_sbr_obi_req;
sbr_obi_rsp_t user_sbr_obi_rsp;

// Connection between Croc_domain and User_domain: Croc Sbr, User Mgr
mgr_obi_req_t user_mgr_obi_req;
mgr_obi_rsp_t user_mgr_obi_rsp;

localparam int unsigned NumExternalIrqs = 6; // WSH-1: fast IRQ lines 4-9
logic [NumExternalIrqs-1:0] interrupts;
logic clk_bus, bus_awake, user_mgr_busy, force_cpu, force_bus; // clock gating (ADR 0015)
logic [2:0] periph_clk_en;
logic [      GpioCount-1:0] croc_gpio_o, croc_gpio_oe;  // before the WSH pinmux

croc_domain #(
  .GpioCount       ( GpioCount       ),
  .NumExternalIrqs ( NumExternalIrqs )
) i_croc (
  .clk_i,
  .rst_ni ( synced_rst_n ),
  .ref_clk_i,
  .testmode_i,

  .jtag_tck_i,
  .jtag_tdi_i,
  .jtag_tdo_o,
  .jtag_tms_i,
  .jtag_trst_ni,

  .uart_rx_i,
  .uart_tx_o,

  .gpio_i,
  .gpio_o         ( croc_gpio_o  ),
  .gpio_out_en_o  ( croc_gpio_oe ),

  .gpio_in_sync_o ( ),            // the user domain synchronizes its own inputs

  .user_sbr_obi_req_o  ( user_sbr_obi_req ),
  .user_sbr_obi_rsp_i  ( user_sbr_obi_rsp ),

  .user_mgr_obi_req_i  ( user_mgr_obi_req ),
  .user_mgr_obi_rsp_o  ( user_mgr_obi_rsp ),

  .interrupts_i ( interrupts ),
  .core_busy_o  ( status_o   ),

  .user_mgr_busy_i ( user_mgr_busy ),
  .periph_clk_en_i ( periph_clk_en ),
  .force_cpu_i     ( force_cpu     ),
  .force_bus_i     ( force_bus     ),
  .bus_awake_o     ( bus_awake     ),
  .clk_bus_o       ( clk_bus       )
);

user_domain #(
  .GpioCount       ( GpioCount       ),
  .NumExternalIrqs ( NumExternalIrqs )
) i_user (
  .clk_i,
  .rst_ni ( synced_rst_n ),
  .ref_clk_i,
  .testmode_i,

  .user_sbr_obi_req_i ( user_sbr_obi_req ),
  .user_sbr_obi_rsp_o ( user_sbr_obi_rsp ),

  .user_mgr_obi_req_o ( user_mgr_obi_req ),
  .user_mgr_obi_rsp_i ( user_mgr_obi_rsp ),

  .gpio_i,
  .gpio_o_i       ( croc_gpio_o   ),
  .gpio_oe_i      ( croc_gpio_oe  ),
  .gpio_o         ( gpio_o        ),
  .gpio_oe_o      ( gpio_out_en_o ),
  .interrupts_o   ( interrupts    ),
  .wdt_cause_i    ( wdt_cause_q   ),
  .wdt_bite_o     ( wdt_bite      ),

  .clk_bus_i       ( clk_bus       ),
  .bus_awake_i     ( bus_awake     ),
  .mgr_busy_o      ( user_mgr_busy ),
  .periph_clk_en_o ( periph_clk_en ),
  .force_cpu_o     ( force_cpu     ),
  .force_bus_o     ( force_bus     )
);

endmodule
