// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Formal harness: OBI protocol of wsh_obi_reg with Croc-like OBI structs.
// O1 gnt is always 1 (every request is accepted in its cycle)
// O2 exactly one response per request, one cycle later (rvalid == past req)
// O3 the response carries the request's ID; read data/error are the block's
//    values from the request cycle; writes return 0
// O4 the register bus mirrors the request (address word-aligned, byte mask)
module wsh_obi_reg_fv (
  input logic        clk_i,
  input logic        rst_ni,
  input logic        req,
  input logic        we,
  input logic [31:0] addr,
  input logic [3:0]  be,
  input logic [31:0] wdata,
  input logic [1:0]  aid,
  input logic [31:0] reg_rdata,
  input logic        reg_err
);
  typedef struct packed {
    logic [31:0] addr; logic we; logic [3:0] be; logic [31:0] wdata; logic [1:0] aid; logic a_optional;
  } a_t;
  typedef struct packed { a_t a; logic req; } req_t;
  typedef struct packed { logic [31:0] rdata; logic [1:0] rid; logic err; logic r_optional; } r_t;
  typedef struct packed { r_t r; logic gnt; logic rvalid; } rsp_t;

  req_t q;
  rsp_t p;
  always_comb begin
    q = '0;
    q.req = req; q.a.we = we; q.a.addr = addr; q.a.be = be; q.a.wdata = wdata; q.a.aid = aid;
  end
  logic        r_req, r_we;
  logic [11:0] r_addr;
  logic [31:0] r_wdata, r_wmask;

  wsh_obi_reg #(.obi_req_t(req_t), .obi_rsp_t(rsp_t)) dut (
    .clk_i, .rst_ni, .obi_req_i(q), .obi_rsp_o(p),
    .reg_req_o(r_req), .reg_we_o(r_we), .reg_addr_o(r_addr), .reg_wdata_o(r_wdata),
    .reg_wmask_o(r_wmask), .reg_rdata_i(reg_rdata), .reg_err_i(reg_err));

  logic f_init = 1'b1, f_pv = 1'b0;
  logic p_req, p_we, p_err;
  logic [1:0] p_aid;
  logic [31:0] p_rdata;
  always_ff @(posedge clk_i) begin
    f_init <= 1'b0;
    f_pv   <= !f_init && rst_ni;
    p_req <= req; p_we <= we; p_aid <= aid; p_rdata <= reg_rdata; p_err <= reg_err;
    if (f_init) assume (!rst_ni);
    if (rst_ni) begin
      assert (p.gnt);                                                   // O1
      assert (r_req == req && r_we == we && r_addr == {addr[11:2], 2'b00} && r_wdata == wdata);  // O4
      for (int i = 0; i < 4; i++) assert (r_wmask[8*i +: 8] == {8{be[i]}});
    end
    if (f_pv && rst_ni) begin
      assert (p.rvalid == p_req);                                       // O2
      if (p_req) begin
        assert (p.r.rid == p_aid);                                      // O3
        assert (p.r.err == p_err);
        assert (p.r.rdata == (p_we ? 32'h0 : p_rdata));
      end
    end
  end
endmodule
