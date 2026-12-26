// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_vad: voice-activity detector + audio pre-roll ring writer.
// Bit-exact implementation of model/vad.py (VadModel, PrerollRing, run_system).
//
// Pipeline, one input sample per pcm_valid_i (>= 3 cycles apart):
//   S1  high-pass  h += ((x - x_prev) << 4) - (h >>> HP_SHIFT); y = sat16(h >>> 4)
//       2-tap      z = LP2 ? (y + y_prev) >>> 1 : y
//       ring       mu-law (or 16-bit) bytes into the pack register; a completed
//                  32-bit word goes to the one-word write buffer
//   S2  energy     acc += z * z over 256 samples (one 16 x 16 squarer)
//   S3  decision   L = log2_q4(E), noise floor, speech / onset / hangover
// The ring pointer after each sample travels down the pipeline with it, so
// RING_ONSET_PTR is exact whatever the bus timing (ADR 0004, ADR 0008).
//
// Bus master: one 32-bit write at a time on the user-domain OBI manager port
// (flat signals here, mapped to OBI in user_domain). The request is held until
// granted; the next request waits for the response. A response error stops the
// ring (BUS_ERR); a completed word that finds the buffer still full is dropped
// and also raises BUS_ERR (needs a bus stall of > 3 sample periods).

module wsh_vad import wsh_regs_pkg::*; (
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
  // PCM stream from wsh_i2s_rx
  input  logic        pcm_valid_i,
  input  logic [15:0] pcm_i,
  // bus master (write only)
  output logic        mgr_req_o,
  output logic [31:0] mgr_addr_o,
  output logic [31:0] mgr_wdata_o,
  input  logic        mgr_gnt_i,
  input  logic        mgr_rvalid_i,
  input  logic        mgr_err_i,
  // interrupt and wake event
  output logic        irq_o,
  output logic        clk_need_o,     // state changes this cycle even without a register access
  output logic        mgr_busy_o,     // a ring write is waiting for grant or response
  output logic        evt_onset_o,
  // debug trace (block test bench only)
  output logic        dbg_z_valid_o,
  output logic [15:0] dbg_z_o,
  output logic        dbg_frame_valid_o,
  output logic [38:0] dbg_energy_o,
  output logic [9:0]  dbg_l_o,
  output logic [9:0]  dbg_nf_o,        // floor used for this frame's decision
  output logic        dbg_speech_o,
  output logic        dbg_active_o,
  output logic        dbg_onset_o,
  output logic [15:0] dbg_wptr_o,      // ring pointer after the frame's last sample
  output logic [15:0] dbg_onset_ptr_o
);

  // ======================================================================== registers
  logic        en_q, lp2_q, ring_en_q, ulaw_q;
  logic [3:0]  hp_shift_q, n_on_q, nf_down_q, nf_up_q;
  logic [7:0]  hangover_q;
  logic [9:0]  thr_on_q, l_min_q;
  logic [31:0] ring_base_q;
  logic [15:0] ring_size_q;
  logic [3:0]  irq_status_q, irq_en_q;

  wire wr = reg_req_i & reg_we_i;

  // ======================================================================== state
  // S1
  logic signed [23:0] h_q;
  logic signed [15:0] x_prev_q, y_prev_q;
  logic               z_valid_q;
  logic signed [15:0] z_q;
  logic [15:0]        z_wptr_q;
  // S2
  logic [38:0]        acc_q;
  logic [7:0]         cnt_q;
  logic               f_valid_q;
  logic [38:0]        f_energy_q;
  logic [15:0]        f_wptr_q;
  // S3
  logic               nf_init_q;
  logic [14:0]        nf_acc_q;
  logic               active_q, speech_q;
  logic [7:0]         on_cnt_q, hang_q;
  logic [9:0]         l_q;
  logic [15:0]        onsets_q;
  logic [15:0]        onset_ptr_q;
  // ring
  logic               ring_on_q;           // enabled and not halted
  logic               ring_ulaw_q;         // latched at enable
  logic [31:0]        ring_base_l_q;
  logic [15:0]        ring_size_l_q;
  logic [15:0]        wptr_q;
  logic [31:0]        pack_q;
  logic               wbuf_valid_q;
  logic [31:0]        wbuf_addr_q, wbuf_data_q;
  logic               outstanding_q;

  // ======================================================================== S1: filter
  logic signed [23:0] h_n;
  logic signed [19:0] h_sh;
  logic signed [15:0] y, z;
  /* verilator lint_off UNUSEDSIGNAL */   // ysum[0] is dropped by the floor division by 2
  logic signed [16:0] ysum;
  /* verilator lint_on UNUSEDSIGNAL */
  always_comb begin
    h_n  = h_q + ((24'($signed(pcm_i)) - 24'(x_prev_q)) <<< 4) - (h_q >>> hp_shift_q);
    h_sh = 20'(h_n >>> 4);
    y    = (h_sh > 20'sd32767) ? 16'sd32767 : (h_sh < -20'sd32768) ? -16'sd32768 : 16'(h_sh);
    ysum = 17'(y) + 17'(y_prev_q);
    z    = lp2_q ? ysum[16:1] : y;                      // ysum[16:1] == ysum >>> 1
  end

  // ======================================================================== S1: ring packing
  // G.711 mu-law encoder (ITU-T integer algorithm, see model/vad.py ulaw_encode)
  function automatic logic [7:0] ulaw(input logic [15:0] v);
    logic [15:0] mag;
    logic [7:0]  mask;
    logic [2:0]  seg;
    logic [3:0]  mant;
    mask = v[15] ? 8'h7F : 8'hFF;
    mag  = v[15] ? 16'(-$signed(v)) : v;           // -32768 -> 32768 (16-bit unsigned)
    if (mag > 16'd32635) mag = 16'd32635;
    mag  = mag + 16'h84;
    if      (mag <= 16'h00FF) seg = 3'd0;
    else if (mag <= 16'h01FF) seg = 3'd1;
    else if (mag <= 16'h03FF) seg = 3'd2;
    else if (mag <= 16'h07FF) seg = 3'd3;
    else if (mag <= 16'h0FFF) seg = 3'd4;
    else if (mag <= 16'h1FFF) seg = 3'd5;
    else if (mag <= 16'h3FFF) seg = 3'd6;
    else                      seg = 3'd7;
    mant = 4'(mag >> ({1'b0, seg} + 4'd3));         // 4-bit sum: segments 5-7 shift by 8-10
    return {1'b0, seg, mant} ^ mask;
  endfunction

  logic [7:0]  ubyte;
  logic [31:0] pack_n;
  logic [1:0]  lane;
  logic        word_done, wrap;
  logic [15:0] wptr_n;
  logic [16:0] wptr_inc;
  always_comb begin
    ubyte  = ulaw(pcm_i);
    lane   = wptr_q[1:0];
    pack_n = pack_q;
    if (ring_ulaw_q) pack_n[8*lane +: 8]  = ubyte;
    else             pack_n[8*lane +: 16] = pcm_i;           // lane is 0 or 2 in 16-bit mode
    word_done = ring_ulaw_q ? (lane == 2'd3) : (lane == 2'd2);
    wptr_inc  = {1'b0, wptr_q} + (ring_ulaw_q ? 17'd1 : 17'd2);
    wrap      = wptr_inc >= {1'b0, ring_size_l_q};
    wptr_n    = wrap ? 16'd0 : wptr_inc[15:0];
  end

  wire sample = pcm_valid_i;
  wire ring_sample = sample && ring_on_q;

  // ======================================================================== S3: decision
  logic [5:0]  lpos;
  logic [3:0]  mant;
  logic [9:0]  L;
  always_comb begin
    lpos = '0;
    for (int i = 0; i < 39; i++) if (f_energy_q[i]) lpos = 6'(i);
    mant = 4'((f_energy_q << (6'd38 - lpos)) >> 34);   // the 4 bits below the leading one
    L    = (f_energy_q == '0) ? 10'd0 : {lpos, mant};
  end

  logic [14:0] nf_cur, nf_new, l16;
  logic [9:0]  nf;
  logic        sp, act_n, onset, rel_evt;
  logic [7:0]  on_cnt_n, hang_n;
  logic signed [15:0] nf_diff;
  logic [4:0]  up_sh;
  always_comb begin
    l16      = {1'b0, L, 4'b0};
    nf_cur   = nf_init_q ? nf_acc_q : l16;
    nf       = nf_cur[13:4];
    sp       = ({1'b0, L} >= {1'b0, nf} + {1'b0, thr_on_q}) && (L >= l_min_q);
    act_n    = active_q;
    on_cnt_n = on_cnt_q;
    hang_n   = hang_q;
    onset    = 1'b0;
    rel_evt  = 1'b0;
    if (sp) begin
      on_cnt_n = (on_cnt_q == 8'hFF) ? 8'hFF : on_cnt_q + 8'd1;
      hang_n   = '0;
      if (!active_q && on_cnt_n >= {4'b0, n_on_q}) begin
        act_n = 1'b1;
        onset = 1'b1;
      end
    end else begin
      on_cnt_n = '0;
      if (active_q) begin
        hang_n = hang_q + 8'd1;
        if (hang_n >= hangover_q) begin
          act_n   = 1'b0;
          hang_n  = '0;
          rel_evt = 1'b1;
        end
      end
    end
    nf_diff = $signed({1'b0, l16}) - $signed({1'b0, nf_cur});
    up_sh   = {1'b0, nf_up_q} + (act_n ? 5'd2 : 5'd0);
    nf_new  = nf_cur;
    if (L < nf)      nf_new = 15'($signed({1'b0, nf_cur}) + (nf_diff >>> nf_down_q));
    else if (!sp)    nf_new = 15'($signed({1'b0, nf_cur}) + (nf_diff >>> up_sh));
  end

  // ======================================================================== sequential
  logic signed [31:0] zz;                 // z^2 (one 16 x 16 squarer)
  assign zz = 32'(z_q) * 32'(z_q);
  logic        bus_err_evt;
  logic        ring_start;
  assign ring_start = wr && reg_addr_i == VAD_CTRL && reg_wmask_i[0] && reg_wdata_i[2] && !ring_en_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      h_q <= '0; x_prev_q <= '0; y_prev_q <= '0; z_valid_q <= 1'b0; z_q <= '0; z_wptr_q <= '0;
      acc_q <= '0; cnt_q <= '0; f_valid_q <= 1'b0; f_energy_q <= '0; f_wptr_q <= '0;
      nf_init_q <= 1'b0; nf_acc_q <= '0; active_q <= 1'b0; speech_q <= 1'b0; on_cnt_q <= '0;
      hang_q <= '0; l_q <= '0; onsets_q <= '0; onset_ptr_q <= '0;
      ring_on_q <= 1'b0; ring_ulaw_q <= 1'b1; ring_base_l_q <= '0;
      ring_size_l_q <= 16'd4; wptr_q <= '0; pack_q <= '0;
      wbuf_valid_q <= 1'b0; wbuf_addr_q <= '0; wbuf_data_q <= '0; outstanding_q <= 1'b0;
      bus_err_evt <= 1'b0;
    end else if (clear_i) begin
      h_q <= '0; x_prev_q <= '0; y_prev_q <= '0; z_valid_q <= 1'b0; z_wptr_q <= '0;
      acc_q <= '0; cnt_q <= '0; f_valid_q <= 1'b0; f_wptr_q <= '0;
      nf_init_q <= 1'b0; nf_acc_q <= '0; active_q <= 1'b0; speech_q <= 1'b0; on_cnt_q <= '0;
      hang_q <= '0; l_q <= '0; onsets_q <= '0; onset_ptr_q <= '0;
      ring_on_q <= 1'b0; ring_ulaw_q <= 1'b1; ring_size_l_q <= 16'd4;
      wptr_q <= '0; pack_q <= '0; wbuf_valid_q <= 1'b0; outstanding_q <= 1'b0;
      bus_err_evt <= 1'b0;
    end else begin
      bus_err_evt <= 1'b0;

      // ---- S1: filter (VAD enabled)
      z_valid_q <= sample && en_q;
      if (sample && en_q) begin
        h_q      <= h_n;
        x_prev_q <= $signed(pcm_i);
        y_prev_q <= y;
        z_q      <= z;
        z_wptr_q <= ring_sample ? wptr_n : wptr_q;
      end

      // ---- S2: frame energy
      f_valid_q <= 1'b0;
      if (z_valid_q) begin
        if (cnt_q == 8'd255) begin
          f_energy_q <= acc_q + 39'(unsigned'(zz));
          f_wptr_q   <= z_wptr_q;
          f_valid_q  <= 1'b1;
          acc_q      <= '0;
          cnt_q      <= '0;
        end else begin
          acc_q <= acc_q + 39'(unsigned'(zz));
          cnt_q <= cnt_q + 8'd1;
        end
      end

      // ---- S3: decision
      if (f_valid_q) begin
        nf_init_q <= 1'b1;
        nf_acc_q  <= nf_new;
        active_q  <= act_n;
        speech_q  <= sp;
        on_cnt_q  <= on_cnt_n;
        hang_q    <= hang_n;
        l_q       <= L;
        if (onset) begin
          onsets_q    <= onsets_q + 16'd1;
          onset_ptr_q <= f_wptr_q;
        end
      end

      // ---- ring: enable / disable
      if (ring_start) begin
        ring_on_q     <= 1'b1;
        ring_ulaw_q   <= reg_wdata_i[3];
        ring_base_l_q <= {ring_base_q[31:2], 2'b00};
        ring_size_l_q <= (ring_size_q < 16'd4) ? 16'd4 : {ring_size_q[15:2], 2'b00};
        wptr_q        <= '0;
        pack_q        <= '0;
      end else if (wr && reg_addr_i == VAD_CTRL && reg_wmask_i[0] && !reg_wdata_i[2]) begin
        ring_on_q <= 1'b0;
      end else if (ring_sample) begin
        wptr_q <= wptr_n;
        pack_q <= word_done ? 32'h0 : pack_n;
      end

      // ---- ring: write buffer and OBI manager
      if (mgr_req_o && mgr_gnt_i) begin
        outstanding_q <= 1'b1;
        wbuf_valid_q  <= 1'b0;
      end
      if (ring_sample && !ring_start && word_done) begin
        if (wbuf_valid_q && !(mgr_req_o && mgr_gnt_i)) begin
          bus_err_evt <= 1'b1;                       // buffer still full: word dropped
        end else begin
          wbuf_valid_q <= 1'b1;
          wbuf_addr_q  <= ring_base_l_q + {16'b0, wptr_q[15:2], 2'b00};
          wbuf_data_q  <= pack_n;
        end
      end
      if (mgr_rvalid_i && outstanding_q) begin
        outstanding_q <= 1'b0;
        if (mgr_err_i) begin
          bus_err_evt <= 1'b1;
          
          ring_on_q   <= 1'b0;
        end
      end
    end
  end

  assign mgr_req_o   = wbuf_valid_q && !outstanding_q;
  assign mgr_addr_o  = wbuf_addr_q;
  assign mgr_wdata_o = wbuf_data_q;

  // ======================================================================== events, debug
  logic f_onset, f_release, wrap_evt;
  assign f_onset   = f_valid_q && onset;
  assign f_release = f_valid_q && rel_evt;
  assign wrap_evt  = ring_sample && !ring_start && wrap &&
                     !(wr && reg_addr_i == VAD_CTRL && reg_wmask_i[0] && !reg_wdata_i[2]);
  assign evt_onset_o = f_onset;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      dbg_frame_valid_o <= 1'b0; dbg_energy_o <= '0; dbg_l_o <= '0; dbg_nf_o <= '0;
      dbg_speech_o <= 1'b0; dbg_active_o <= 1'b0; dbg_onset_o <= 1'b0; dbg_wptr_o <= '0;
      dbg_onset_ptr_o <= '0;
    end else begin
      dbg_frame_valid_o <= f_valid_q && !clear_i;
      if (f_valid_q) begin
        dbg_energy_o    <= f_energy_q;
        dbg_l_o         <= L;
        dbg_nf_o        <= nf;
        dbg_speech_o    <= sp;
        dbg_active_o    <= act_n;
        dbg_onset_o     <= onset;
        dbg_wptr_o      <= f_wptr_q;
        dbg_onset_ptr_o <= onset ? f_wptr_q : onset_ptr_q;
      end
    end
  end
  assign dbg_z_valid_o = z_valid_q;
  assign dbg_z_o       = z_q;

  // ======================================================================== CSRs
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      {en_q, lp2_q, ring_en_q, ulaw_q} <= {VAD_CTRL_RST[0], VAD_CTRL_RST[1], VAD_CTRL_RST[2], VAD_CTRL_RST[3]};
      {hangover_q, nf_up_q, nf_down_q, n_on_q, hp_shift_q} <= VAD_CFG_RST[23:0];
      thr_on_q    <= VAD_THR_RST[9:0];
      l_min_q     <= VAD_THR_RST[25:16];
      ring_base_q <= VAD_RING_BASE_RST;
      ring_size_q <= VAD_RING_SIZE_RST[15:0];
      irq_status_q <= '0;
      irq_en_q    <= '0;
    end else if (clear_i) begin
      {en_q, lp2_q, ring_en_q, ulaw_q} <= {VAD_CTRL_RST[0], VAD_CTRL_RST[1], VAD_CTRL_RST[2], VAD_CTRL_RST[3]};
      {hangover_q, nf_up_q, nf_down_q, n_on_q, hp_shift_q} <= VAD_CFG_RST[23:0];
      thr_on_q    <= VAD_THR_RST[9:0];
      l_min_q     <= VAD_THR_RST[25:16];
      ring_base_q <= VAD_RING_BASE_RST;
      ring_size_q <= VAD_RING_SIZE_RST[15:0];
      irq_status_q <= '0;
      irq_en_q    <= '0;
    end else begin
      logic [3:0] clr;
      if (wr && reg_addr_i == VAD_CTRL && reg_wmask_i[0])
        {ulaw_q, ring_en_q, lp2_q, en_q} <= reg_wdata_i[3:0];
      if (wr && reg_addr_i == VAD_CFG) begin
        if (reg_wmask_i[0])  {n_on_q, hp_shift_q} <= reg_wdata_i[7:0];
        if (reg_wmask_i[8])  {nf_up_q, nf_down_q} <= reg_wdata_i[15:8];
        if (reg_wmask_i[16]) hangover_q <= reg_wdata_i[23:16];
      end
      if (wr && reg_addr_i == VAD_THR) begin
        if (reg_wmask_i[0])  thr_on_q[7:0] <= reg_wdata_i[7:0];
        if (reg_wmask_i[8])  thr_on_q[9:8] <= reg_wdata_i[9:8];
        if (reg_wmask_i[16]) l_min_q[7:0]  <= reg_wdata_i[23:16];
        if (reg_wmask_i[24]) l_min_q[9:8]  <= reg_wdata_i[25:24];
      end
      if (wr && reg_addr_i == VAD_RING_BASE)
        ring_base_q <= (ring_base_q & ~reg_wmask_i) | (reg_wdata_i & reg_wmask_i);
      if (wr && reg_addr_i == VAD_RING_SIZE)
        ring_size_q <= (ring_size_q & ~reg_wmask_i[15:0]) | (reg_wdata_i[15:0] & reg_wmask_i[15:0]);
      if (wr && reg_addr_i == VAD_IRQ_EN && reg_wmask_i[0]) irq_en_q <= reg_wdata_i[3:0];
      // the ring stops itself on a bus error: reflect it in CTRL.RING_EN
      if (mgr_rvalid_i && outstanding_q && mgr_err_i) ring_en_q <= 1'b0;
      clr = (wr && reg_addr_i == VAD_IRQ_STATUS) ? (reg_wdata_i[3:0] & reg_wmask_i[3:0]) : '0;
      irq_status_q <= (irq_status_q & ~clr) | {bus_err_evt, wrap_evt, f_release, f_onset};
    end
  end
  assign irq_o = |(irq_status_q & irq_en_q);

  // Clock requests (ADR 0015): from a PCM sample until its pipeline is empty and its ring
  // write has been answered; mgr_busy_o keeps the bus clock running for that write.
  assign mgr_busy_o = wbuf_valid_q | outstanding_q;
  assign clk_need_o = clear_i | pcm_valid_i | z_valid_q | f_valid_q | bus_err_evt | mgr_busy_o |
                      dbg_frame_valid_o;

  always_comb begin
    reg_rdata_o = '0;
    reg_err_o   = 1'b0;
    unique case (reg_addr_i)
      VAD_CTRL:           reg_rdata_o = {28'b0, ulaw_q, ring_en_q, lp2_q, en_q};
      VAD_CFG:            reg_rdata_o = {8'b0, hangover_q, nf_up_q, nf_down_q, n_on_q, hp_shift_q};
      VAD_THR:            reg_rdata_o = {6'b0, l_min_q, 6'b0, thr_on_q};
      VAD_STATUS:         reg_rdata_o = {30'b0, speech_q, active_q};
      VAD_FRAME_L:        reg_rdata_o = {22'b0, l_q};
      VAD_NOISE_FLOOR:    reg_rdata_o = {22'b0, nf_acc_q[13:4]};
      VAD_ONSET_COUNT:    reg_rdata_o = {16'b0, onsets_q};
      VAD_IRQ_STATUS:     reg_rdata_o = {28'b0, irq_status_q};
      VAD_IRQ_EN:         reg_rdata_o = {28'b0, irq_en_q};
      VAD_RING_BASE:      reg_rdata_o = ring_base_q;
      VAD_RING_SIZE:      reg_rdata_o = {16'b0, ring_size_q};
      VAD_RING_WPTR:      reg_rdata_o = {16'b0, wptr_q};
      VAD_RING_ONSET_PTR: reg_rdata_o = {16'b0, onset_ptr_q};
      default:            reg_err_o   = reg_req_i;
    endcase
  end

`ifdef FORMAL
  // ======================================================================== formal properties
  // formal/vad.sby: ring pointer bounds, OBI manager protocol, no silent word loss,
  // counter ranges. Inputs unconstrained after reset except the OBI environment
  // assumption that a response only comes for an outstanding request.
  logic f_init = 1'b1, f_pv = 1'b0;
  logic p_req, p_gnt, p_clear;
  logic [31:0] p_addr, p_data;
  logic [31:0] fb_base;                          // ring base/size the buffered word belongs to
  logic [15:0] fb_size;
  always_ff @(posedge clk_i) begin
    f_init <= 1'b0;
    if (ring_sample && !ring_start && word_done && !(wbuf_valid_q && !(mgr_req_o && mgr_gnt_i))) begin
      fb_base <= ring_base_l_q;
      fb_size <= ring_size_l_q;
    end
    f_pv   <= !f_init && rst_ni;
    p_req <= mgr_req_o; p_gnt <= mgr_gnt_i; p_addr <= mgr_addr_o; p_data <= mgr_wdata_o;
    p_clear <= clear_i;
    if (f_init) assume (!rst_ni);
    if (!outstanding_q) assume (!mgr_rvalid_i);
    if (rst_ni && !f_init) begin
      // R1: the size is a multiple of 4 and >= 4; the pointer stays inside the ring
      assert (ring_size_l_q >= 16'd4 && ring_size_l_q[1:0] == 2'b00);
      assert (wptr_q < ring_size_l_q);
      assert (ring_base_l_q[1:0] == 2'b00);          // helper: the latched base is word aligned
      if (wbuf_valid_q) assert (fb_base[1:0] == 2'b00 && fb_size >= 16'd4);
      // R2: 16-bit mode keeps the pointer half-word aligned
      if (!ring_ulaw_q) assert (!wptr_q[0]);
      // R3: every buffered write targets a word inside the ring
      if (wbuf_valid_q) begin
        assert (wbuf_addr_q[1:0] == 2'b00);
        assert (32'(wbuf_addr_q - fb_base) < {16'b0, fb_size});
      end
      // R4: OBI manager -- at most one outstanding write, request only with data
      if (outstanding_q) assert (!mgr_req_o);
      if (mgr_req_o) assert (wbuf_valid_q);
      // R5: the noise floor stays in range (L <= 38*16+15 = 623, so nf_acc <= 623 << 4)
      assert (nf_acc_q <= 15'd9968);
    end
    if (f_pv && rst_ni && !p_clear) begin
      // R6: a request that was not granted stays, with stable address and data (OBI)
      if (p_req && !p_gnt) assert (mgr_req_o && mgr_addr_o == p_addr && mgr_wdata_o == p_data);
    end
  end
`endif

endmodule
