// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// OBI subordinate -> simple register bus, same handshake as Croc's peripherals:
// gnt is always 1, the response (rvalid, rdata, err, rid) follows one cycle
// after the request. The block decodes reg_addr_o combinationally and returns
// read data and an error flag in the request cycle.

module wsh_obi_reg #(
  parameter type obi_req_t = logic,
  parameter type obi_rsp_t = logic,
  parameter int unsigned AddrWidth = 12
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  obi_req_t             obi_req_i,
  output obi_rsp_t             obi_rsp_o,
  // register bus
  output logic                 reg_req_o,
  output logic                 reg_we_o,
  output logic [AddrWidth-1:0] reg_addr_o,
  output logic [31:0]          reg_wdata_o,
  output logic [31:0]          reg_wmask_o,
  input  logic [31:0]          reg_rdata_i,
  input  logic                 reg_err_i
);

  logic        rvalid_q;
  logic        err_q;
  logic [31:0] rdata_q;
  logic [$bits(obi_req_i.a.aid)-1:0] rid_q;

  assign reg_req_o   = obi_req_i.req;
  assign reg_we_o    = obi_req_i.a.we;
  assign reg_addr_o  = {obi_req_i.a.addr[AddrWidth-1:2], 2'b00};
  assign reg_wdata_o = obi_req_i.a.wdata;
  for (genvar i = 0; i < 4; i++) begin : gen_wmask
    assign reg_wmask_o[8*i +: 8] = {8{obi_req_i.a.be[i]}};
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rvalid_q <= 1'b0;
      err_q    <= 1'b0;
      rdata_q  <= '0;
      rid_q    <= '0;
    end else begin
      rvalid_q <= obi_req_i.req;
      if (obi_req_i.req) begin
        err_q   <= reg_err_i;
        rdata_q <= obi_req_i.a.we ? 32'h0 : reg_rdata_i;
        rid_q   <= obi_req_i.a.aid;
      end
    end
  end

  always_comb begin
    obi_rsp_o         = '0;
    obi_rsp_o.gnt     = 1'b1;
    obi_rsp_o.rvalid  = rvalid_q;
    obi_rsp_o.r.rdata = rdata_q;
    obi_rsp_o.r.err   = err_q;
    obi_rsp_o.r.rid   = rid_q;
  end

endmodule
