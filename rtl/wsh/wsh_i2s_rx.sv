// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_i2s_rx: I2S controller-receiver. The SoC drives SCK and WS; the
// microphone drives SD. Philips I2S framing: WS changes on the falling SCK
// edge one bit before the slot's MSB; data is sampled on the rising edge.
// One slot (left = WS low, or right) is captured, 16 bits MSB first (extra
// LSBs of 24/32-bit microphones are ignored). Each sample goes to the VAD
// (pcm_valid_o) and to an 8-entry FIFO the CPU can read.
// SD arrives through the pad synchronizer (SyncLat cycles late), so it is
// captured SyncLat cycles after each rising edge.

module wsh_i2s_rx import wsh_regs_pkg::*; #(
  parameter int unsigned SyncLat = 2
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        clear_i,
  // register bus
  input  logic        reg_req_i,
  input  logic        reg_we_i,
  input  logic [11:0] reg_addr_i,
  input  logic [31:0] reg_wdata_i,
  input  logic [31:0] reg_wmask_i,
  output logic [31:0] reg_rdata_o,
  output logic        reg_err_o,
  // I2S pins
  output logic        sck_o,
  output logic        ws_o,
  input  logic        sd_i,
  // PCM stream to the VAD
  output logic        pcm_valid_o,
  output logic [15:0] pcm_o,
  output logic        irq_o
);

  logic        en_q, slot_q, frame64_q;
  logic [7:0]  div_q;
  logic [3:0]  wm_q;
  logic [1:0]  irq_status_q, irq_en_q;
  logic [31:0] count_q;
  logic        ovf_q;

  logic [7:0]  hcnt_q, half;
  logic        high_q;                // SCK level (second half of a bit)
  logic [5:0]  pos_q;                 // bit position in the frame
  logic [SyncLat:0] samp_q;
  logic [5:0]  samp_pos_q [SyncLat+1];
  logic [14:0] sh_q;          // 15 MSBs; the 16th bit completes the sample
  logic [15:0] pcm_q;
  logic        pcm_valid_q;

  wire wr = reg_req_i & reg_we_i;
  wire rd = reg_req_i & ~reg_we_i;
  localparam logic [7:0] MinHalf = 8'(SyncLat + 1);
  assign half = (div_q < MinHalf) ? MinHalf : div_q;

  wire [5:0] frame_len  = frame64_q ? 6'd63 : 6'd31;        // last position
  wire [5:0] slot_len   = frame64_q ? 6'd32 : 6'd16;
  wire [5:0] slot_start = slot_q ? slot_len : 6'd0;

  // position p carries data bit i = p - slot_start - 1 (0 = MSB), modulo frame
  function automatic logic [5:0] rel(input logic [5:0] p, input logic [5:0] start,
                                     input logic [5:0] last);
    logic [6:0] d;
    d = {1'b0, p} - {1'b0, start} - 7'd1;
    if (d[6]) d = d + {1'b0, last} + 7'd1;      // wrap
    return d[5:0];
  endfunction

  // FIFO
  logic       f_full, f_empty, f_push, f_pop;
  logic [2:0] f_usage;
  logic [15:0] f_data;
  fifo_v3 #(.FALL_THROUGH(1'b0), .DATA_WIDTH(16), .DEPTH(8)) i_fifo (
    .clk_i, .rst_ni, .flush_i(clear_i), .testmode_i(1'b0),
    .full_o(f_full), .empty_o(f_empty), .usage_o(f_usage),
    .data_i(pcm_q), .push_i(f_push), .data_o(f_data), .pop_i(f_pop));
  assign f_push = pcm_valid_q && !f_full;
  assign f_pop  = rd && reg_addr_i == I2S_RXDATA && !f_empty;
  wire [3:0] level = {f_full, f_usage};

  // ---------------------------------------------------------------- clock + capture
  logic [5:0] cur_rel;
  assign cur_rel = rel(samp_pos_q[SyncLat], slot_start, frame_len);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      hcnt_q <= '0; high_q <= 1'b0; pos_q <= '0; samp_q <= '0; sh_q <= '0;
      pcm_q <= '0; pcm_valid_q <= 1'b0;
      for (int i = 0; i <= SyncLat; i++) samp_pos_q[i] <= '0;
    end else if (clear_i || !en_q) begin
      hcnt_q <= '0; high_q <= 1'b0; pos_q <= '0; samp_q <= '0; pcm_valid_q <= 1'b0;
    end else begin
      pcm_valid_q <= 1'b0;
      samp_q      <= {samp_q[SyncLat-1:0], 1'b0};
      for (int i = 1; i <= SyncLat; i++) samp_pos_q[i] <= samp_pos_q[i-1];
      if (hcnt_q == half) begin
        hcnt_q <= '0;
        if (!high_q) begin
          high_q        <= 1'b1;          // rising edge
          samp_q[0]     <= 1'b1;
          samp_pos_q[0] <= pos_q;
        end else begin
          high_q <= 1'b0;                 // falling edge: next bit position
          pos_q  <= (pos_q == frame_len) ? 6'd0 : pos_q + 6'd1;
        end
      end else hcnt_q <= hcnt_q + 8'd1;

      if (samp_q[SyncLat] && cur_rel < 6'd16) begin
        sh_q <= {sh_q[13:0], sd_i};
        if (cur_rel == 6'd15) begin
          pcm_q       <= {sh_q, sd_i};
          pcm_valid_q <= 1'b1;
        end
      end
    end
  end

  assign sck_o       = high_q;
  assign ws_o        = (pos_q >= slot_len);
  assign pcm_valid_o = pcm_valid_q;
  assign pcm_o       = pcm_q;

  // ---------------------------------------------------------------- CSRs
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      en_q      <= I2S_CTRL_RST[I2S_CTRL_EN_LSB];
      slot_q    <= I2S_CTRL_RST[I2S_CTRL_SLOT_LSB];
      frame64_q <= I2S_CTRL_RST[I2S_CTRL_FRAME64_LSB];
      div_q     <= I2S_CTRL_RST[I2S_CTRL_SCK_DIV_LSB +: 8];
      wm_q      <= I2S_FIFO_WM_RST[3:0];
      irq_status_q <= '0;
      irq_en_q  <= '0;
      count_q   <= '0;
      ovf_q     <= 1'b0;
    end else if (clear_i) begin
      irq_status_q <= '0;
      count_q      <= '0;
      ovf_q        <= 1'b0;
    end else begin
      logic [1:0] clr;
      if (wr && reg_addr_i == I2S_CTRL) begin
        if (reg_wmask_i[0]) begin en_q <= reg_wdata_i[0]; slot_q <= reg_wdata_i[1]; frame64_q <= reg_wdata_i[2]; end
        if (reg_wmask_i[8]) div_q <= reg_wdata_i[15:8];
      end
      if (wr && reg_addr_i == I2S_FIFO_WM && reg_wmask_i[0]) wm_q <= reg_wdata_i[3:0];
      if (wr && reg_addr_i == I2S_IRQ_EN && reg_wmask_i[0]) irq_en_q <= reg_wdata_i[1:0];
      if (pcm_valid_q) count_q <= count_q + 32'd1;
      clr = (wr && reg_addr_i == I2S_IRQ_STATUS) ? (reg_wdata_i[1:0] & reg_wmask_i[1:0]) : '0;
      irq_status_q <= (irq_status_q & ~clr) | {pcm_valid_q && f_full, level >= wm_q && !f_empty};
      // a new overflow in the same cycle as a W1C wins (found by formal/fifo_safety.sby)
      if (clr[1]) ovf_q <= 1'b0;
      if (pcm_valid_q && f_full) ovf_q <= 1'b1;
    end
  end
  assign irq_o = |(irq_status_q & irq_en_q);

  always_comb begin
    reg_rdata_o = '0;
    reg_err_o   = 1'b0;
    unique case (reg_addr_i)
      I2S_CTRL:         reg_rdata_o = {16'b0, div_q, 5'b0, frame64_q, slot_q, en_q};
      I2S_STATUS:       reg_rdata_o = {27'b0, ovf_q, level};
      I2S_RXDATA:       reg_rdata_o = {{16{f_data[15] & ~f_empty}}, f_empty ? 16'h0 : f_data};
      I2S_FIFO_WM:      reg_rdata_o = {28'b0, wm_q};
      I2S_IRQ_STATUS:   reg_rdata_o = {30'b0, irq_status_q};
      I2S_IRQ_EN:       reg_rdata_o = {30'b0, irq_en_q};
      I2S_SAMPLE_COUNT: reg_rdata_o = count_q;
      default:          reg_err_o   = reg_req_i;
    endcase
  end

`ifdef FORMAL
  // FIFO safety (formal/fifo_safety.sby)
  logic f_init = 1'b1, f_drop;
  always_ff @(posedge clk_i) begin
    f_init <= 1'b0;
    f_drop <= rst_ni && pcm_valid_q && f_full && !clear_i;
    if (f_init) assume (!rst_ni);
    if (rst_ni && !f_init) begin
      assert (!(f_push && f_full));
      assert (!(f_pop && f_empty));
      if (f_drop && !clear_i) assert (irq_status_q[1] && ovf_q);  // a dropped sample is always flagged
      assert (level <= 4'd8);
    end
  end
`endif

endmodule
