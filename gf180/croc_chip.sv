// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// GF180MCU chip top: croc_soc inside the pad ring of wafer.space's full slot (1x1) (ADR 0013).
// Same module name and ports as rtl/croc_chip.sv, so the testbench and the pinout names carry over;
// spare_io replaces the supply pads the slot does not need. Pad order: gf180/librelane/slot_1x1.yaml.
// I/O and core share one 3.3 V supply (the foundry pads join the two domains).

// foundry pads; CS=0 and SL=0 on every driver, as in wafer.space's template
`define WSH_PAD_IN(cell_, name_, port_, sig_, pu_, pd_) \
  (* keep *) cell_ name_ (.PAD(port_), .Y(sig_), .PU(pu_), .PD(pd_));
`define WSH_PAD_IO(name_, port_, out_, oe_, in_, ie_, pd_) \
  (* keep *) gf180mcu_fd_io__bi_24t name_ (.PAD(port_), .A(out_), .OE(oe_), .Y(in_), .IE(ie_), \
                                           .CS(1'b0), .SL(1'b0), .PU(1'b0), .PD(pd_));

module croc_chip import croc_pkg::*; #() (
  input  wire clk_i,
  input  wire rst_ni,
  input  wire ref_clk_i,
  input  wire jtag_tck_i,
  input  wire jtag_trst_ni,
  input  wire jtag_tms_i,
  input  wire jtag_tdi_i,
  input  wire uart_rx_i,
  input  wire testmode_i,
  output wire jtag_tdo_o,
  output wire uart_tx_o,
  output wire status_o,
  output wire unused0_o,
  output wire unused1_o,
  output wire unused2_o,
  output wire unused3_o,
  inout  wire gpio0_io,
  inout  wire gpio1_io,
  inout  wire gpio2_io,
  inout  wire gpio3_io,
  inout  wire gpio4_io,
  inout  wire gpio5_io,
  inout  wire gpio6_io,
  inout  wire gpio7_io,
  inout  wire gpio8_io,
  inout  wire gpio9_io,
  inout  wire gpio10_io,
  inout  wire gpio11_io,
  inout  wire gpio12_io,
  inout  wire gpio13_io,
  inout  wire gpio14_io,
  inout  wire gpio15_io,
  inout  wire gpio16_io,
  inout  wire gpio17_io,
  inout  wire gpio18_io,
  inout  wire gpio19_io,
  inout  wire gpio20_io,
  inout  wire gpio21_io,
  inout  wire gpio22_io,
  inout  wire gpio23_io,
  inout  wire gpio24_io,
  inout  wire gpio25_io,
  inout  wire gpio26_io,
  inout  wire gpio27_io,
  inout  wire gpio28_io,
  inout  wire gpio29_io,
  inout  wire gpio30_io,
  inout  wire gpio31_io,
  inout  wire [7:0] spare_io
);

  logic soc_clk_i;
  logic soc_rst_ni;
  logic soc_ref_clk_i;
  logic soc_jtag_tck_i;
  logic soc_jtag_trst_ni;
  logic soc_jtag_tms_i;
  logic soc_jtag_tdi_i;
  logic soc_uart_rx_i;
  logic soc_testmode_i;
  logic soc_jtag_tdo_o;
  logic soc_uart_tx_o;
  logic soc_status_o;

  localparam int unsigned GpioCount = 32;
  logic [GpioCount-1:0] soc_gpio_i, soc_gpio_o, soc_gpio_out_en_o;

  // Inputs. The pads have pull resistors: an open test or debug pin takes its safe level.
  `WSH_PAD_IN(gf180mcu_fd_io__in_s, pad_clk_i, clk_i, soc_clk_i, 1'b0, 1'b0)
  `WSH_PAD_IN(gf180mcu_fd_io__in_s, pad_rst_ni, rst_ni, soc_rst_ni, 1'b0, 1'b0)
  `WSH_PAD_IN(gf180mcu_fd_io__in_s, pad_ref_clk_i, ref_clk_i, soc_ref_clk_i, 1'b0, 1'b0)
  `WSH_PAD_IN(gf180mcu_fd_io__in_s, pad_jtag_tck_i, jtag_tck_i, soc_jtag_tck_i, 1'b0, 1'b1)
  `WSH_PAD_IN(gf180mcu_fd_io__in_s, pad_jtag_trst_ni, jtag_trst_ni, soc_jtag_trst_ni, 1'b0, 1'b1)
  `WSH_PAD_IN(gf180mcu_fd_io__in_c, pad_jtag_tms_i, jtag_tms_i, soc_jtag_tms_i, 1'b1, 1'b0)
  `WSH_PAD_IN(gf180mcu_fd_io__in_c, pad_jtag_tdi_i, jtag_tdi_i, soc_jtag_tdi_i, 1'b1, 1'b0)
  `WSH_PAD_IN(gf180mcu_fd_io__in_c, pad_uart_rx_i, uart_rx_i, soc_uart_rx_i, 1'b1, 1'b0)
  `WSH_PAD_IN(gf180mcu_fd_io__in_c, pad_testmode_i, testmode_i, soc_testmode_i, 1'b0, 1'b1)

  // Outputs
  `WSH_PAD_IO(pad_jtag_tdo_o, jtag_tdo_o, soc_jtag_tdo_o, 1'b1, , 1'b0, 1'b0)
  `WSH_PAD_IO(pad_uart_tx_o, uart_tx_o, soc_uart_tx_o, 1'b1, , 1'b0, 1'b0)
  `WSH_PAD_IO(pad_status_o, status_o, soc_status_o, 1'b1, , 1'b0, 1'b0)
  `WSH_PAD_IO(pad_unused0_o, unused0_o, soc_status_o, 1'b1, , 1'b0, 1'b0)
  `WSH_PAD_IO(pad_unused1_o, unused1_o, soc_status_o, 1'b1, , 1'b0, 1'b0)
  `WSH_PAD_IO(pad_unused2_o, unused2_o, soc_status_o, 1'b1, , 1'b0, 1'b0)
  `WSH_PAD_IO(pad_unused3_o, unused3_o, soc_status_o, 1'b1, , 1'b0, 1'b0)

  // GPIO: inputs without pulls after reset, as on IHP
  `WSH_PAD_IO(pad_gpio0_io, gpio0_io, soc_gpio_o[0], soc_gpio_out_en_o[0], soc_gpio_i[0], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio1_io, gpio1_io, soc_gpio_o[1], soc_gpio_out_en_o[1], soc_gpio_i[1], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio2_io, gpio2_io, soc_gpio_o[2], soc_gpio_out_en_o[2], soc_gpio_i[2], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio3_io, gpio3_io, soc_gpio_o[3], soc_gpio_out_en_o[3], soc_gpio_i[3], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio4_io, gpio4_io, soc_gpio_o[4], soc_gpio_out_en_o[4], soc_gpio_i[4], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio5_io, gpio5_io, soc_gpio_o[5], soc_gpio_out_en_o[5], soc_gpio_i[5], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio6_io, gpio6_io, soc_gpio_o[6], soc_gpio_out_en_o[6], soc_gpio_i[6], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio7_io, gpio7_io, soc_gpio_o[7], soc_gpio_out_en_o[7], soc_gpio_i[7], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio8_io, gpio8_io, soc_gpio_o[8], soc_gpio_out_en_o[8], soc_gpio_i[8], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio9_io, gpio9_io, soc_gpio_o[9], soc_gpio_out_en_o[9], soc_gpio_i[9], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio10_io, gpio10_io, soc_gpio_o[10], soc_gpio_out_en_o[10], soc_gpio_i[10], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio11_io, gpio11_io, soc_gpio_o[11], soc_gpio_out_en_o[11], soc_gpio_i[11], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio12_io, gpio12_io, soc_gpio_o[12], soc_gpio_out_en_o[12], soc_gpio_i[12], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio13_io, gpio13_io, soc_gpio_o[13], soc_gpio_out_en_o[13], soc_gpio_i[13], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio14_io, gpio14_io, soc_gpio_o[14], soc_gpio_out_en_o[14], soc_gpio_i[14], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio15_io, gpio15_io, soc_gpio_o[15], soc_gpio_out_en_o[15], soc_gpio_i[15], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio16_io, gpio16_io, soc_gpio_o[16], soc_gpio_out_en_o[16], soc_gpio_i[16], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio17_io, gpio17_io, soc_gpio_o[17], soc_gpio_out_en_o[17], soc_gpio_i[17], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio18_io, gpio18_io, soc_gpio_o[18], soc_gpio_out_en_o[18], soc_gpio_i[18], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio19_io, gpio19_io, soc_gpio_o[19], soc_gpio_out_en_o[19], soc_gpio_i[19], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio20_io, gpio20_io, soc_gpio_o[20], soc_gpio_out_en_o[20], soc_gpio_i[20], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio21_io, gpio21_io, soc_gpio_o[21], soc_gpio_out_en_o[21], soc_gpio_i[21], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio22_io, gpio22_io, soc_gpio_o[22], soc_gpio_out_en_o[22], soc_gpio_i[22], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio23_io, gpio23_io, soc_gpio_o[23], soc_gpio_out_en_o[23], soc_gpio_i[23], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio24_io, gpio24_io, soc_gpio_o[24], soc_gpio_out_en_o[24], soc_gpio_i[24], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio25_io, gpio25_io, soc_gpio_o[25], soc_gpio_out_en_o[25], soc_gpio_i[25], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio26_io, gpio26_io, soc_gpio_o[26], soc_gpio_out_en_o[26], soc_gpio_i[26], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio27_io, gpio27_io, soc_gpio_o[27], soc_gpio_out_en_o[27], soc_gpio_i[27], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio28_io, gpio28_io, soc_gpio_o[28], soc_gpio_out_en_o[28], soc_gpio_i[28], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio29_io, gpio29_io, soc_gpio_o[29], soc_gpio_out_en_o[29], soc_gpio_i[29], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio30_io, gpio30_io, soc_gpio_o[30], soc_gpio_out_en_o[30], soc_gpio_i[30], 1'b1, 1'b0)
  `WSH_PAD_IO(pad_gpio31_io, gpio31_io, soc_gpio_o[31], soc_gpio_out_en_o[31], soc_gpio_i[31], 1'b1, 1'b0)

  // Unused pad positions of the slot: driver and receiver off, pulled down
  `WSH_PAD_IO(pad_spare0, spare_io[0], 1'b0, 1'b0, , 1'b0, 1'b1)
  `WSH_PAD_IO(pad_spare1, spare_io[1], 1'b0, 1'b0, , 1'b0, 1'b1)
  `WSH_PAD_IO(pad_spare2, spare_io[2], 1'b0, 1'b0, , 1'b0, 1'b1)
  `WSH_PAD_IO(pad_spare3, spare_io[3], 1'b0, 1'b0, , 1'b0, 1'b1)
  `WSH_PAD_IO(pad_spare4, spare_io[4], 1'b0, 1'b0, , 1'b0, 1'b1)
  `WSH_PAD_IO(pad_spare5, spare_io[5], 1'b0, 1'b0, , 1'b0, 1'b1)
  `WSH_PAD_IO(pad_spare6, spare_io[6], 1'b0, 1'b0, , 1'b0, 1'b1)
  `WSH_PAD_IO(pad_spare7, spare_io[7], 1'b0, 1'b0, , 1'b0, 1'b1)

  // Supply pads: 8 VDD + 10 VSS, at the slot's fixed positions (vdd/vss pads are the same cells here)
  (* keep *) gf180mcu_fd_io__dvdd pad_vdd0 ();
  (* keep *) gf180mcu_fd_io__dvdd pad_vdd1 ();
  (* keep *) gf180mcu_fd_io__dvdd pad_vdd2 ();
  (* keep *) gf180mcu_fd_io__dvdd pad_vdd3 ();
  (* keep *) gf180mcu_fd_io__dvdd pad_vdd4 ();
  (* keep *) gf180mcu_fd_io__dvdd pad_vdd5 ();
  (* keep *) gf180mcu_fd_io__dvdd pad_vdd6 ();
  (* keep *) gf180mcu_fd_io__dvdd pad_vdd7 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss0 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss1 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss2 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss3 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss4 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss5 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss6 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss7 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss8 ();
  (* keep *) gf180mcu_fd_io__dvss pad_vss9 ();

  // Identification cells wafer.space fills in; required by its precheck
  (* keep *) gf180mcu_ws_ip__qrcode_id  qrcode_id ();
  (* keep *) gf180mcu_ws_ip__shuttle_id shuttle_id ();
  (* keep *) gf180mcu_ws_ip__project_id project_id ();
  (* keep *) gf180mcu_ws_ip__marker     marker ();

  croc_soc #(
    .GpioCount( GpioCount )
  )
  i_croc_soc (
    .clk_i          ( soc_clk_i      ),
    .rst_ni         ( soc_rst_ni     ),
    .ref_clk_i      ( soc_ref_clk_i  ),
    .testmode_i     ( soc_testmode_i ),
    .status_o       ( soc_status_o   ),

    .jtag_tck_i     ( soc_jtag_tck_i   ),
    .jtag_tdi_i     ( soc_jtag_tdi_i   ),
    .jtag_tdo_o     ( soc_jtag_tdo_o   ),
    .jtag_tms_i     ( soc_jtag_tms_i   ),
    .jtag_trst_ni   ( soc_jtag_trst_ni ),

    .uart_rx_i      ( soc_uart_rx_i ),
    .uart_tx_o      ( soc_uart_tx_o ),

    .gpio_i         ( soc_gpio_i        ),
    .gpio_o         ( soc_gpio_o        ),
    .gpio_out_en_o  ( soc_gpio_out_en_o )
  );

endmodule

`undef WSH_PAD_IN
`undef WSH_PAD_IO
