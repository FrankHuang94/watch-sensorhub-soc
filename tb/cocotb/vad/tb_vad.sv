// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// cocotb wrapper for wsh_vad: a sample memory loaded from a binary file (16-bit
// big endian) feeds pcm_valid every period_i cycles, and a bus-memory model
// answers the ring writer (optional random/long stalls, an error region),
// keeping a write count and checksum identical to model/vad.py PrerollRing.

module tb_vad #(
  parameter int unsigned MaxN = 5_000_000,
  parameter string       VecDir = "."
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        clear_i,
  input  logic        reg_req_i,
  input  logic        reg_we_i,
  input  logic [11:0] reg_addr_i,
  input  logic [31:0] reg_wdata_i,
  input  logic [31:0] reg_wmask_i,
  output logic [31:0] reg_rdata_o,
  output logic        reg_err_o,
  // stimulus control
  input  logic        load_i,          // pulse: load vec_<vec_idx_i>.bin
  input  logic [15:0] vec_idx_i,
  input  logic        start_i,         // pulse: start streaming nsamp_i samples
  input  logic [31:0] nsamp_i,
  input  logic [7:0]  period_i,
  input  logic        stall_en_i,      // random gnt stalls (0-3 cycles)
  input  logic        long_stall_i,    // hold gnt low while asserted
  output logic        done_o,
  // bus model results
  output logic [31:0] wcount_o,
  output logic [31:0] wchk_o,
  // DUT outputs observed by the test
  output logic        irq_o,
  output logic        evt_onset_o,
  output logic        dbg_z_valid_o,
  output logic [15:0] dbg_z_o,
  output logic        dbg_frame_valid_o,
  output logic [38:0] dbg_energy_o,
  output logic [9:0]  dbg_l_o,
  output logic [9:0]  dbg_nf_o,
  output logic        dbg_speech_o,
  output logic        dbg_active_o,
  output logic        dbg_onset_o,
  output logic [15:0] dbg_wptr_o,
  output logic [15:0] dbg_onset_ptr_o
);
  logic [15:0] smem [MaxN];
  logic [31:0] bmem [16384];            // 64 KiB window: addr[15:2]
  logic        pcm_valid;
  logic [15:0] pcm;
  logic        req, gnt, rvalid_q, err_q;
  logic [31:0] addr, wdata;

  wsh_vad i_dut (
    .clk_i, .rst_ni, .clear_i,
    .reg_req_i, .reg_we_i, .reg_addr_i, .reg_wdata_i, .reg_wmask_i, .reg_rdata_o, .reg_err_o,
    .pcm_valid_i(pcm_valid), .pcm_i(pcm),
    .mgr_req_o(req), .mgr_addr_o(addr), .mgr_wdata_o(wdata),
    .mgr_gnt_i(gnt), .mgr_rvalid_i(rvalid_q), .mgr_err_i(err_q),
    .irq_o, .evt_onset_o, .dbg_z_valid_o, .dbg_z_o, .dbg_frame_valid_o, .dbg_energy_o, .dbg_l_o,
    .dbg_nf_o, .dbg_speech_o, .dbg_active_o, .dbg_onset_o, .dbg_wptr_o, .dbg_onset_ptr_o);

  // ---- sample source
  int unsigned idx, cnt, n;
  logic running;
  always @(posedge clk_i) begin
    if (load_i) begin
      int fd;
      fd = $fopen($sformatf("%s/vec_%0d.bin", VecDir, vec_idx_i), "rb");
      if (fd == 0) $fatal(1, "cannot open vec_%0d.bin", vec_idx_i);
      void'($fread(smem, fd));
      $fclose(fd);
    end
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      running <= 1'b0; idx <= 0; cnt <= 0; n <= 0; pcm_valid <= 1'b0; pcm <= '0; done_o <= 1'b0;
    end else begin
      pcm_valid <= 1'b0;
      if (start_i) begin
        running <= 1'b1; idx <= 0; cnt <= 0; n <= nsamp_i; done_o <= 1'b0;
      end else if (running) begin
        if (idx == n) begin
          running <= 1'b0;
          done_o  <= 1'b1;
        end else if (cnt == 0) begin
          pcm_valid <= 1'b1;
          pcm       <= smem[idx];
          idx       <= idx + 1;
          cnt       <= period_i - 1;
        end else cnt <= cnt - 1;
      end
    end
  end

  // ---- bus memory model
`ifdef WLOG
  integer wlog_fd;
  initial wlog_fd = $fopen("wlog.txt", "w");
`endif
  logic [15:0] lfsr;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) lfsr <= 16'hACE1;
    else         lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
  end
  // random stalls of at most 3 cycles: the ring writer has one word of buffering,
  // so the bench keeps the worst-case bus latency inside one word's production
  // time (on silicon a word takes >= 2 x 3125 cycles at 50 MHz / 16 kHz)
  logic [1:0] stall_cnt_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)              stall_cnt_q <= '0;
    else if (!req || gnt)     stall_cnt_q <= '0;
    else                      stall_cnt_q <= stall_cnt_q + 2'd1;
  end
  assign gnt = !long_stall_i && (!stall_en_i || lfsr[1:0] == 2'b00 || stall_cnt_q == 2'd3);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rvalid_q <= 1'b0; err_q <= 1'b0; wcount_o <= '0; wchk_o <= '0;
    end else begin
      rvalid_q <= req && gnt;
      err_q    <= req && gnt && addr[31:28] != 4'h1;      // only 0x1xxx_xxxx is memory
      if (start_i) begin
        wcount_o <= '0;
        wchk_o   <= '0;
      end else if (req && gnt && addr[31:28] == 4'h1) begin
        bmem[addr[15:2]] <= wdata;
        wcount_o <= wcount_o + 1;
        wchk_o   <= wchk_o + (addr ^ wdata) * (wcount_o + 1);
`ifdef WLOG
        $fwrite(wlog_fd, "%08x %08x\n", addr, wdata);
`endif
      end
    end
  end
endmodule
