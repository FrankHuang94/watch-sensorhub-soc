// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Facts about the bus that make the clock-gate claims of gate_bus.sby provable by induction. They are
// proven together with those claims, not assumed: every answer comes exactly one cycle after its grant,
// or two where a register stage (i_cut_periph, i_cut_user) holds the request in between, and managers, crossbar and subordinates agree on what is outstanding.
module gate_bus_inv import croc_pkg::*, user_pkg::*; (input logic clk_i, input logic rst_ni);
  // answers each manager waits for: 0 ring writer, 1 debug module, 2 core data, 3 core instructions
  logic [NumXbarManagers-1:0] waiting;
  assign waiting = {i_croc.i_core_wrap.icnt[0], i_croc.i_core_wrap.dcnt[0], i_croc.dbg_wait_q, i_user.i_vad.outstanding_q};
  logic [NumXbarSubordinates-1:0] answers;  // subordinate answers in this cycle
  logic [NumXbarSubordinates-1:0] held;     // request waiting in the register stage: answer due in the next cycle
  logic [NumXbarSubordinates-1:0] due;      // answered now or held
  logic [NumXbarSubordinates-1:0][1:0] head;  // to which manager
  always_comb begin
    held = '0;
    held[XbarPeriph] = i_croc.i_cut_periph.full_q;
    held[XbarUser]   = i_croc.i_cut_user.full_q;
    due  = answers | held;
  end
  always_ff @(posedge clk_i) if (rst_ni) assert ((answers & held) == '0);

  // The one assumption about the debugger: no new command while the debug module's own bus request waits
  // for its grant. A command takes more than 40 JTAG clocks, a grant a few system clocks. (Without it, switching
  // the module off in those cycles changes the address of a waiting request, with or without clock gates.)
  always_comb if (i_croc.i_dm_top.i_dm_top.i_dm_sba.state_q inside {dm::Read, dm::Write}) assume (!i_croc.dmi_req_valid);

  always_ff @(posedge clk_i) if (rst_ni) begin
    assert (!i_croc.i_core_wrap.icnt[1] && !i_croc.i_core_wrap.dcnt[1]);
    // debug module: its bus state machine waits exactly when an answer is due
    assert ((i_croc.i_dm_top.i_dm_top.i_dm_sba.state_q == dm::WaitRead ||
             i_croc.i_dm_top.i_dm_top.i_dm_sba.state_q == dm::WaitWrite) == i_croc.dbg_wait_q);
    assert (i_croc.i_dm_top.i_dm_top.i_dm_sba.state_q <= dm::WaitWrite);
  end

  for (genvar m = 0; m < NumXbarManagers; m++) begin : gen_m
    wire [1:0] in_flight = i_croc.i_main_xbar.gen_demux[m].i_demux.i_counter.counter_q;
    wire [$clog2(NumXbarSubordinates)-1:0] sel = i_croc.i_main_xbar.gen_demux[m].i_demux.select_q;
    always_ff @(posedge clk_i) if (rst_ni) begin
      assert (in_flight == {1'b0, waiting[m]});
      assert (32'(sel) < NumXbarSubordinates);
      if (waiting[m]) assert (due[sel] && head[sel] == 2'(m));
    end
  end

  for (genvar s = 0; s < NumXbarSubordinates; s++) begin : gen_s
    wire [1:0] cnt = i_croc.i_main_xbar.gen_mux[s].i_mux.gen_no_id_assign.i_fifo.status_cnt_q;
    assign answers[s] = i_croc.all_sbr_obi_rsp[s].rvalid;
    assign head[s]    = i_croc.i_main_xbar.gen_mux[s].i_mux.response_id;
    always_ff @(posedge clk_i) if (rst_ni) begin
      assert (cnt == {1'b0, due[s]});
      assert ((i_croc.i_main_xbar.gen_mux[s].i_mux.gen_no_id_assign.i_fifo.write_pointer_q ^
               i_croc.i_main_xbar.gen_mux[s].i_mux.gen_no_id_assign.i_fifo.read_pointer_q) == due[s]);
      if (due[s]) assert (waiting[head[s]]);
    end
  end
  for (genvar m = 0; m < NumXbarManagers; m++) begin : gen_ms
    for (genvar s = 0; s < NumXbarSubordinates; s++) begin : gen_sel
      always_ff @(posedge clk_i) if (rst_ni) begin
        if (due[s] && head[s] == 2'(m)) assert (i_croc.i_main_xbar.gen_demux[m].i_demux.select_q == s);
      end
    end
  end

  // the two second-level demultiplexers: at most one answer due, from the selected block
  always_ff @(posedge clk_i) if (rst_ni) begin
    assert (!i_croc.i_obi_demux.i_counter.counter_q[1] && !i_user.i_obi_demux.i_counter.counter_q[1]);
    assert (32'(i_croc.i_obi_demux.select_q) < NumPeriphs && 32'(i_user.i_obi_demux.select_q) < NumDemuxSbr);
    // the error responders hold at most one request
    assert (i_croc.i_xbar_err.i_id_fifo.status_cnt_q <= 1 && i_croc.i_periph_err.i_id_fifo.status_cnt_q <= 1);
    assert (i_croc.gen_no_dma.i_obi_err_sbr_idma_cfg.i_id_fifo.status_cnt_q <= 1);
    assert (i_user.i_user_err.i_id_fifo.status_cnt_q <= 1);
  end
  for (genvar p = 0; p < NumPeriphs; p++) begin : gen_p
    always_ff @(posedge clk_i) if (rst_ni) begin
      assert (i_croc.all_periph_obi_rsp[p].rvalid ==
              (i_croc.i_obi_demux.i_counter.counter_q[0] && i_croc.i_obi_demux.select_q == p));
    end
  end
  for (genvar p = 0; p < NumDemuxSbr; p++) begin : gen_u
    always_ff @(posedge clk_i) if (rst_ni) begin
      assert (i_user.all_user_sbr_obi_rsp[p].rvalid ==
              (i_user.i_obi_demux.i_counter.counter_q[0] && i_user.i_obi_demux.select_q == p));
    end
  end
endmodule
bind croc_soc gate_bus_inv i_inv (.clk_i(clk_i), .rst_ni(i_croc.rst_ni));
