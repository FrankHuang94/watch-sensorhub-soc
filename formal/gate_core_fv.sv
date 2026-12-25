// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Harness for the CPU clock gate (gate_core.sby): the real core and its wrapper, any instruction
// stream, any bus timing, any interrupts and debug requests.
`define LSU i_wrap.i_core.load_store_unit_i
`define IFS i_wrap.i_core.if_stage_i
`define ID i_wrap.i_core.id_stage_i
module gate_core_fv (
  input logic        clk_i,
  input logic        rst_ni,
  input logic [15:0] irqs_i,
  input logic        timer_irq_i,
  input logic        software_irq_i,
  input logic        debug_req_i,
  input logic        fetch_enable_i,
  input logic        instr_gnt_i,
  input logic        instr_rvalid_i,
  input logic [31:0] instr_rdata_i,
  input logic        instr_err_i,
  input logic        data_gnt_i,
  input logic        data_rvalid_i,
  input logic [31:0] data_rdata_i,
  input logic        data_err_i,
  output logic       awake,
  output logic       busy
);
  logic instr_req, data_req;
  logic [31:0] instr_addr, data_addr, fv_iaddr, fv_daddr;
  core_wrap i_wrap (
    .clk_i, .rst_ni, .test_enable_i(1'b0), .irqs_i, .timer_irq_i, .software_irq_i,
    .boot_addr_i(32'h0200_0000), .instr_req_o(instr_req), .instr_gnt_i, .instr_rvalid_i, .instr_addr_o(instr_addr),
    .instr_rdata_i, .instr_err_i, .data_req_o(data_req), .data_gnt_i, .data_rvalid_i, .data_we_o(),
    .data_be_o(), .data_addr_o(data_addr), .data_wdata_o(), .data_rdata_i, .data_err_i, .debug_req_i,
    .fetch_enable_i, .core_busy_o(busy), .force_clk_i(1'b0), .core_awake_o(awake)
  );

  logic [2:0] fv_icnt, fv_dcnt;  // requests granted and not yet answered
  logic       fv_init = 1'b1, fv_was_busy, fv_iwait, fv_dwait;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fv_icnt <= '0;
      fv_dcnt <= '0;
    end else begin
      fv_icnt <= fv_icnt + 3'(instr_req & instr_gnt_i) - 3'(instr_rvalid_i);
      fv_dcnt <= fv_dcnt + 3'(data_req & data_gnt_i) - 3'(data_rvalid_i);
    end
  end
  always_ff @(posedge clk_i) begin
    fv_init     <= 1'b0;
    fv_was_busy <= !rst_ni | busy;
    fv_iwait    <= rst_ni & instr_req & ~instr_gnt_i;
    fv_dwait    <= rst_ni & data_req & ~data_gnt_i;
    fv_iaddr    <= instr_addr;
    fv_daddr    <= data_addr;
    if (fv_init) assume (!rst_ni);
    if (fv_icnt == 0) assume (!instr_rvalid_i);
    if (fv_dcnt == 0) assume (!data_rvalid_i);
    if (rst_ni && !fv_init) begin
      // without a clock the core asks the bus for nothing and waits for nothing
      if (!awake) assert (!instr_req && !data_req && fv_icnt == 0 && fv_dcnt == 0);
      // a request that was not granted stays, address included (OBI rule; gate_bus.sby relies on it)
`ifdef FV_ADDR
      if (fv_iwait) assert (instr_req && instr_addr == fv_iaddr);
      if (fv_dwait) assert (data_req && data_addr == fv_daddr);
      // never a third answer outstanding (also relied on there)
      if (fv_icnt >= 2) assert (fv_icnt == 2 && !instr_req);
      if (fv_dcnt >= 2) assert (fv_dcnt == 2 && !data_req);
      // helpers for the induction, proven along: the load/store unit's states fit together, and
      // while it is busy the instruction it works for stays where it is
      assert (`LSU.handle_misaligned_q == (`LSU.ls_fsm_cs == 3'd2) || `LSU.ls_fsm_cs == 3'd3);
      assert (!`LSU.pmp_err_q);
      if (`LSU.ls_fsm_cs != 0) begin
        assert (`LSU.ls_fsm_cs <= 3'd4);
        assert (`ID.controller_i.ctrl_fsm_cs == 4'd5);
        assert (`ID.instr_valid_i);
        assert (`ID.lsu_req_dec);
        assert (`ID.id_fsm_q);
      end
      if (`ID.id_fsm_q) assert (`ID.instr_valid_i && `ID.controller_i.ctrl_fsm_cs == 4'd5);
      case (`LSU.ls_fsm_cs)
        3'd0:    assert (fv_dcnt == 3'(`ID.id_fsm_q && `ID.lsu_req_dec));
        3'd2:    assert (fv_dcnt == 3'd1);
        3'd4:    assert (fv_dcnt == 3'd2);
        default: assert (fv_dcnt == 3'd0);
      endcase
      assert (fv_icnt == 3'(`IFS.prefetch_buffer_i.rdata_outstanding_q[0]) + 3'(`IFS.prefetch_buffer_i.rdata_outstanding_q[1]));
      assert (`IFS.prefetch_buffer_i.rdata_outstanding_q != 2'b10);
      if (`IFS.prefetch_buffer_i.valid_req_q) assert (!`IFS.prefetch_buffer_i.rdata_outstanding_q[1]);
      assert (`IFS.instr_rdata_alu_id_o == `IFS.instr_rdata_id_o);
`endif
      // the gate reopens in the same cycle for an interrupt or the debugger, and one cycle after
      // any other reason the core has to go on (a wfi in debug mode or while single-stepping)
      if (debug_req_i) assert (awake);
      if (fv_was_busy) assert (awake);
    end
  end
endmodule
