// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// GF180MCU SRAM banks (ADR 0013): any 1-port, latency-1 bank whose depth is a multiple of 1024 words
// and whose bytes have a write enable each, built from 1024x8 macros
// gf180mcu_ocd_ip_sram__sram1024x8m8wm1 (3.3 V). WSH-1's 2048x32 bank takes 2 rows x 4 bytes.
// Only the addressed row is enabled. Read data holds until the next read, as in ihp13/.

module tc_sram_blackbox #(
  parameter int unsigned NumWords     = 32'd0,
  parameter int unsigned DataWidth    = 32'd0,
  parameter int unsigned ByteWidth    = 32'd0,
  parameter int unsigned NumPorts     = 32'd0,
  parameter int unsigned Latency      = 32'd0,
  parameter              SimInit      = "none",
  parameter bit          PrintSimCfg  = 1'b0,
  parameter              ImplKey      = "none"
) ();
endmodule

module tc_sram_impl #(
  parameter int unsigned NumWords     = 32'd1024,
  parameter int unsigned DataWidth    = 32'd128,
  parameter int unsigned ByteWidth    = 32'd8,
  parameter int unsigned NumPorts     = 32'd2,
  parameter int unsigned Latency      = 32'd1,
  parameter              SimInit      = "none",
  parameter bit          PrintSimCfg  = 1'b0,
  parameter              ImplKey      = "none",
  parameter type         impl_in_t    = logic,
  parameter type         impl_out_t   = logic,
  parameter impl_out_t   ImplOutSim   = '0,
  // DEPENDENT PARAMETERS, DO NOT OVERWRITE!
  parameter int unsigned AddrWidth = (NumWords > 32'd1) ? $clog2(NumWords) : 32'd1,
  parameter int unsigned BeWidth   = (DataWidth + ByteWidth - 32'd1) / ByteWidth,
  parameter type         addr_t    = logic [AddrWidth-1:0],
  parameter type         data_t    = logic [DataWidth-1:0],
  parameter type         be_t      = logic [BeWidth-1:0]
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  impl_in_t             impl_i,
  output impl_out_t            impl_o,
  input  logic  [NumPorts-1:0] req_i,
  input  logic  [NumPorts-1:0] we_i,
  input  addr_t [NumPorts-1:0] addr_i,
  input  data_t [NumPorts-1:0] wdata_i,
  input  be_t   [NumPorts-1:0] be_i,
  output data_t [NumPorts-1:0] rdata_o
);
  localparam int unsigned MacroWords = 32'd1024;
  localparam int unsigned NumRows    = NumWords / MacroWords;
  localparam int unsigned RowWidth   = (NumRows > 1) ? $clog2(NumRows) : 1;

  assign impl_o = ImplOutSim;

  if (NumPorts == 1 && Latency == 1 && ByteWidth == 8 && DataWidth % 8 == 0
      && NumWords % MacroWords == 0) begin : gen_1024x8

    logic [NumRows-1:0][DataWidth-1:0] row_rdata;
    logic [RowWidth-1:0] row_sel, row_rd_q;

    if (NumRows > 1) begin : gen_row_sel
      assign row_sel = addr_i[0][AddrWidth-1:10];
      // the row whose macro drives the read data; changes only on a read
      always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni)                   row_rd_q <= '0;
        else if (req_i[0] && !we_i[0]) row_rd_q <= row_sel;
      end
    end else begin : gen_one_row
      assign row_sel  = '0;
      assign row_rd_q = '0;
    end

    for (genvar r = 0; r < NumRows; r++) begin : gen_row
      for (genvar b = 0; b < DataWidth / 8; b++) begin : gen_byte
        gf180mcu_ocd_ip_sram__sram1024x8m8wm1 i_cut (
          .CLK  ( clk_i                                      ),
          .CEN  ( ~(req_i[0] && (row_sel == RowWidth'(r)))    ),
          .GWEN ( ~we_i[0]                                   ),
          .WEN  ( {8{~be_i[0][b]}}                           ),
          .A    ( addr_i[0][9:0]                             ),
          .D    ( wdata_i[0][8*b+:8]                         ),
          .Q    ( row_rdata[r][8*b+:8]                       )
        );
      end
    end

    assign rdata_o[0] = row_rdata[row_rd_q];

  end else begin : gen_blackbox
    // no macro for this shape: synthesis stops on the unresolved black box
    assign rdata_o = '0;
    (* dont_touch = "true" *)
    tc_sram_blackbox #(
      .NumWords ( NumWords ), .DataWidth ( DataWidth ), .ByteWidth ( ByteWidth ),
      .NumPorts ( NumPorts ), .Latency   ( Latency   ), .SimInit   ( SimInit   ),
      .PrintSimCfg ( PrintSimCfg ), .ImplKey ( ImplKey )
    ) i_sram_blackbox ();
  end
endmodule
