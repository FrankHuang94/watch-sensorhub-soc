// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Stand-ins for the proof of the bus clock gate (gate_bus.sby). The bus, its registers, the memory
// interface and the debug module are the real ones; around them:
//  - core_wrap: any request at any time, bound only by what gate_core.sby proves for the real core:
//    while core_awake_o is 0 it has no request and no response outstanding;
//  - wsh_vad: any write at any time, with the real block's mgr_busy_o rule;
//  - UART, GPIO, Croc's timer, CLINT: answer one cycle after a request with any data.
// Signals without a driver are free: the solver picks their value in every cycle.

/* verilator lint_off UNDRIVEN */
module core_wrap (
  input  logic clk_i, input logic rst_ni, input logic test_enable_i,
  input  logic [15:0] irqs_i, input logic timer_irq_i, input logic software_irq_i, input logic [31:0] boot_addr_i,
  output logic instr_req_o, input logic instr_gnt_i, input logic instr_rvalid_i, output logic [31:0] instr_addr_o,
  input  logic [31:0] instr_rdata_i, input logic instr_err_i,
  output logic data_req_o, input logic data_gnt_i, input logic data_rvalid_i, output logic data_we_o,
  output logic [3:0] data_be_o, output logic [31:0] data_addr_o, output logic [31:0] data_wdata_o,
  input  logic [31:0] data_rdata_i, input logic data_err_i,
  input  logic debug_req_i, input logic fetch_enable_i, output logic core_busy_o,
  input  logic force_clk_i, output logic core_awake_o
);
  // a request that was not granted stays, address included (gate_core.sby)
  logic iwait_q, dwait_q;
  logic [31:0] iaddr_q, daddr_q;
  always_ff @(posedge clk_i) {iaddr_q, daddr_q} <= {instr_addr_o, data_addr_o};
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) {iwait_q, dwait_q} <= '0;
    else         {iwait_q, dwait_q} <= {instr_req_o & ~instr_gnt_i, data_req_o & ~data_gnt_i};
  end
  always_comb if (rst_ni) begin
    if (iwait_q) assume (instr_req_o && instr_addr_o == iaddr_q);
    if (dwait_q) assume (data_req_o && data_addr_o == daddr_q);
  end
  logic [1:0] icnt, dcnt;  // answers still to come (the core never has more than two outstanding)
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) {icnt, dcnt} <= '0;
    else begin
      icnt <= icnt + 2'(instr_req_o & instr_gnt_i) - 2'(instr_rvalid_i);
      dcnt <= dcnt + 2'(data_req_o & data_gnt_i) - 2'(data_rvalid_i);
    end
  end
  logic fv_first = 1'b1;
  always_ff @(posedge clk_i) fv_first <= 1'b0;
  always_comb if (fv_first) assume (!rst_ni);  // every trace starts in reset
  always_ff @(posedge clk_i) if (rst_ni) begin
    if (icnt == 2'd2) assume (!instr_req_o);
    if (dcnt == 2'd2) assume (!data_req_o);
    if (!core_awake_o) assume (!instr_req_o && !data_req_o && icnt == '0 && dcnt == '0);  // gate_core.sby
  end
endmodule

module wsh_vad (
  input  logic clk_i, input logic rst_ni, input logic clear_i,
  input  logic reg_req_i, input logic reg_we_i, input logic [11:0] reg_addr_i, input logic [31:0] reg_wdata_i,
  input  logic [31:0] reg_wmask_i, output logic [31:0] reg_rdata_o, output logic reg_err_o,
  input  logic pcm_valid_i, input logic [15:0] pcm_i,
  output logic mgr_req_o, output logic [31:0] mgr_addr_o, output logic [31:0] mgr_wdata_o,
  input  logic mgr_gnt_i, input logic mgr_rvalid_i, input logic mgr_err_i,
  output logic irq_o, output logic clk_need_o, output logic mgr_busy_o, output logic evt_onset_o,
  output logic dbg_z_valid_o, output logic [15:0] dbg_z_o, output logic dbg_frame_valid_o,
  output logic [38:0] dbg_energy_o, output logic [9:0] dbg_l_o, output logic [9:0] dbg_nf_o,
  output logic dbg_speech_o, output logic dbg_active_o, output logic dbg_onset_o,
  output logic [15:0] dbg_wptr_o, output logic [15:0] dbg_onset_ptr_o
);
  logic        word_valid_q, outstanding_q, any_new, new_word;
  logic [31:0] any_addr;
  assign new_word   = any_new & (~word_valid_q | (mgr_req_o & mgr_gnt_i));  // else dropped; the address stays (vad.sby)
  assign mgr_req_o  = word_valid_q & ~outstanding_q;
  assign mgr_busy_o = word_valid_q | outstanding_q;
  always_ff @(posedge clk_i) if (new_word) mgr_addr_o <= any_addr;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) {word_valid_q, outstanding_q} <= '0;
    else begin
      if (mgr_req_o && mgr_gnt_i) {word_valid_q, outstanding_q} <= {new_word, 1'b1};
      else if (new_word) word_valid_q <= 1'b1;
      if (mgr_rvalid_i && outstanding_q) outstanding_q <= 1'b0;
    end
  end
endmodule

// one answer, one cycle after each request
module fv_subordinate #(parameter type obi_req_t = logic, parameter type obi_rsp_t = logic) (
  input logic clk_i, input logic rst_ni, input obi_req_t obi_req_i, output obi_rsp_t obi_rsp_o
);
  logic        req_q, any_err;
  logic [31:0] any_data;
  logic [$bits(obi_req_i.a.aid)-1:0] id_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) {req_q, id_q} <= '0;
    else         {req_q, id_q} <= {obi_req_i.req, obi_req_i.a.aid};
  end
  always_comb begin
    obi_rsp_o = '0;
    obi_rsp_o.gnt = 1'b1;
    obi_rsp_o.rvalid = req_q;
    obi_rsp_o.r.rdata = any_data;
    obi_rsp_o.r.err = any_err;
    obi_rsp_o.r.rid = id_q;
  end
endmodule

module obi_uart #(parameter obi_pkg::obi_cfg_t ObiCfg = obi_pkg::ObiDefaultConfig,
                  parameter type obi_req_t = logic, parameter type obi_rsp_t = logic) (
  input logic clk_i, input logic rst_ni, input obi_req_t obi_req_i, output obi_rsp_t obi_rsp_o,
  output logic irq_o, output logic irq_no, input logic rxd_i, output logic txd_o,
  input logic cts_ni, input logic dsr_ni, input logic ri_ni, input logic cd_ni,
  output logic rts_no, output logic dtr_no, output logic out1_no, output logic out2_no
);
  fv_subordinate #(obi_req_t, obi_rsp_t) i_s (.clk_i, .rst_ni, .obi_req_i, .obi_rsp_o);
endmodule

module gpio #(parameter obi_pkg::obi_cfg_t ObiCfg = obi_pkg::ObiDefaultConfig,
              parameter type obi_req_t = logic, parameter type obi_rsp_t = logic,
              parameter int NrSyncStages = 2, parameter int unsigned GpioCount = 16) (
  input logic clk_i, input logic rst_ni, input logic [GpioCount-1:0] gpio_i, output logic [GpioCount-1:0] gpio_o,
  output logic [GpioCount-1:0] gpio_out_en_o, output logic [GpioCount-1:0] gpio_in_sync_o, output logic interrupt_o,
  input obi_req_t obi_req_i, output obi_rsp_t obi_rsp_o
);
  fv_subordinate #(obi_req_t, obi_rsp_t) i_s (.clk_i, .rst_ni, .obi_req_i, .obi_rsp_o);
endmodule

module obi_timer #(parameter type obi_req_t = logic, parameter type obi_rsp_t = logic) (
  input logic clk_i, input logic rst_ni, input obi_req_t obi_req_i, output obi_rsp_t obi_rsp_o,
  output logic expired_o, output logic overflow_o
);
  fv_subordinate #(obi_req_t, obi_rsp_t) i_s (.clk_i, .rst_ni, .obi_req_i, .obi_rsp_o);
endmodule

module clint #(parameter type obi_req_t = logic, parameter type obi_rsp_t = logic,
               parameter int unsigned RtcSyncStages = 2) (
  input logic clk_i, input logic rst_ni, input logic rtc_i, output logic software_irq_o, output logic timer_irq_o,
  input obi_req_t obi_req_i, output obi_rsp_t obi_rsp_o
);
  fv_subordinate #(obi_req_t, obi_rsp_t) i_s (.clk_i, .rst_ni, .obi_req_i, .obi_rsp_o);
endmodule

// SRAM macro: any read data
module tc_sram_impl #(
  parameter int unsigned NumWords = 32'd1024, parameter int unsigned DataWidth = 32'd32,
  parameter int unsigned NumPorts = 32'd1, parameter int unsigned Latency = 32'd1,
  parameter type impl_in_t = logic, parameter type impl_out_t = logic
) (
  input logic clk_i, input logic rst_ni, input impl_in_t impl_i, output impl_out_t impl_o,
  input logic [NumPorts-1:0] req_i, input logic [NumPorts-1:0] we_i,
  input logic [NumPorts-1:0][$clog2(NumWords)-1:0] addr_i, input logic [NumPorts-1:0][DataWidth-1:0] wdata_i,
  input logic [NumPorts-1:0][DataWidth/8-1:0] be_i, output logic [NumPorts-1:0][DataWidth-1:0] rdata_o
);
endmodule
