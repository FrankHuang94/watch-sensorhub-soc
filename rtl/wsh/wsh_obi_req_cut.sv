// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_obi_req_cut: register stage in the request direction of an OBI port (ADR 0016).
//
// A granted request is held for one cycle and presented to the subordinate from a register, so the
// address path from the CPU's adder ends here instead of in the subordinate. The grant depends only
// on the full flag, so nothing combinational passes in either direction. Answers are not registered.
// Cost: one more cycle per access, and at most one access every second cycle. PULP's obi_cut
// does the same at full rate, with twice the registers.

module wsh_obi_req_cut #(
  parameter type obi_req_t    = logic,
  parameter type obi_rsp_t    = logic,
  parameter type obi_a_chan_t = logic
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  // from the crossbar
  input  obi_req_t req_i,
  output obi_rsp_t rsp_o,
  // to the subordinate
  output obi_req_t req_o,
  input  obi_rsp_t rsp_i
);

  logic        full_q;
  obi_a_chan_t a_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      full_q <= 1'b0;
      a_q    <= '0;
    end else begin
      if (full_q) begin
        if (rsp_i.gnt) full_q <= 1'b0;
      end else if (req_i.req) begin
        full_q <= 1'b1;
        a_q    <= req_i.a;
      end
    end
  end

  always_comb begin
    req_o     = '0;
    req_o.req = full_q;
    req_o.a   = a_q;
    rsp_o     = rsp_i;
    rsp_o.gnt = !full_q;
  end

endmodule
