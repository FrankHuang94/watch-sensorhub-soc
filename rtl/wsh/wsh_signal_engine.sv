// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_signal_engine: steps + wrist raise (IMU) and beats + heart rate (PPG).
// Bit-exact implementation of model/engine.py, model/activity.py, model/ppg.py.
//
// One datapath is time-shared by two channel contexts (ADR 0003):
//   IDLE  pick a pending sample (IMU first). IMU: magnitude + gravity estimate.
//         PPG: pair averaging (first sample of a pair only accumulates) + invert.
//   DC    baseline EMA, high-pass output, push into the channel's FIR delay line.
//         IMU: wrist-raise update.
//   MAC   8 cycles on the single shared 18 x 12 multiplier
//   RND   round/saturate the filter sum; threshold and refractory time for this sample
//   PEAK  peak detector
//   QUAL  envelope update; step qualification or IBI lock logic
//   DIV   24-cycle restoring divider for BPM (PPG, only on accepted locked beats)
//   FIN   commit events/IRQs, emit the debug trace of every stage
// A sample takes ~14 cycles (~38 with the divider); samples arrive every 20 ms.
// RND, PEAK and QUAL were one cycle, and IDLE did the wrist raise, until ADR 0016 (slow-corner timing).
//
// Parameters are read live from the registers; change filter coefficients only
// between samples (STATUS.BUSY = 0) or with the channel disabled.

module wsh_signal_engine import wsh_regs_pkg::*; (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        clear_i,       // soft reset: everything back to reset values
  // register bus
  input  logic        reg_req_i,
  input  logic        reg_we_i,
  input  logic [11:0] reg_addr_i,
  input  logic [31:0] reg_wdata_i,
  input  logic [31:0] reg_wmask_i,
  output logic [31:0] reg_rdata_o,
  output logic        reg_err_o,
  // samples from wsh_spi_host
  input  logic        imu_valid_i,
  input  logic [15:0] imu_x_i,
  input  logic [15:0] imu_y_i,
  input  logic [15:0] imu_z_i,
  input  logic        ppg_valid_i,
  input  logic [15:0] ppg_sample_i,
  // interrupts and wake events (one-cycle pulses)
  output logic        irq_imu_o,
  output logic        irq_ppg_o,
  output logic        evt_wrist_o,
  output logic        evt_hr_o,
  output logic        evt_goal_o,
  output logic        clk_need_o,     // state changes this cycle even without a register access
  // debug trace: one pulse per processed sample with every intermediate stage
  output logic        dbg_valid_o,
  output logic        dbg_ch_o,       // 0 = IMU, 1 = PPG
  output logic [17:0] dbg_x_o,        // IMU magnitude / PPG decimated+inverted sample
  output logic [17:0] dbg_hp_o,
  output logic [17:0] dbg_lp_o,
  output logic [17:0] dbg_thr_o,
  output logic [17:0] dbg_env_o,      // envelope after this sample
  output logic [17:0] dbg_trough_o,   // trough after this sample
  output logic        dbg_peak_o,
  output logic [11:0] dbg_dt_o,
  output logic [18:0] dbg_prom_o,
  output logic [11:0] dbg_refr_o,     // refractory used (PPG adaptive)
  output logic [7:0]  dbg_added_o,    // IMU: steps added
  output logic        dbg_walking_o,
  output logic        dbg_wrist_o,
  output logic        dbg_ibi_acc_o,  // PPG: IBI used
  output logic        dbg_locked_o,
  output logic        dbg_hr_irq_o
);

  // ======================================================================== types
  localparam int unsigned SinceMax = 4095;

  typedef struct packed {
    logic [3:0]        dc_shift;
    logic [3:0]        thr_frac;
    logic [3:0]        env_attack;
    logic [3:0]        env_decay;
    logic [3:0]        drop;
    logic [17:0]       thr_min;
    logic [11:0]       refr;
    logic [7:0][11:0]  coef;           // coef[k], signed Q.8
  } ch_cfg_t;

  typedef struct packed {
    logic                     dc_init;
    logic signed [27:0]       dc_acc;
    logic [7:0][17:0]         dl;      // dl[0] = newest
    logic                     started;
    logic signed [17:0]       trough;
    logic signed [17:0]       cand;
    logic [11:0]              cand_age;
    logic [11:0]              since;
    logic [17:0]              env;
  } ch_ctx_t;

  localparam ch_ctx_t CtxRst = '{dc_init: 1'b0, dc_acc: '0, dl: '0, started: 1'b0, trough: '0,
                                 cand: '0, cand_age: '0, since: 12'd4094, env: '0};

  // 32-bit registers in, only the documented fields out (lint: upper bits unused by design)
  /* verilator lint_off UNUSEDSIGNAL */
  function automatic ch_cfg_t cfg_from_regs(input logic [31:0] cfg, input logic [31:0] pk,
      input logic [31:0] thr, input logic [31:0] refr, input logic [3:0][31:0] fir);
    ch_cfg_t c;
    c.dc_shift   = cfg[3:0];
    c.thr_frac   = pk[3:0];
    c.env_attack = pk[7:4];
    c.env_decay  = pk[11:8];
    c.drop       = pk[15:12];
    c.thr_min    = thr[17:0];
    c.refr       = refr[11:0];
    for (int k = 0; k < 4; k++) begin
      c.coef[2*k]   = fir[k][11:0];
      c.coef[2*k+1] = fir[k][27:16];
    end
    return c;
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */

  // saturate to s18 (written as an expression so line coverage counts it where it is used)
  `define WSH_SAT18(v) (((v) > 36'sd131071) ? 18'sd131071 : ((v) < -36'sd131072) ? -18'sd131072 : 18'((v)))

  // ======================================================================== registers
  logic [31:0] r_ctrl, r_irq_en;
  logic [31:0] r_imu_cfg, r_imu_pk, r_imu_thr, r_imu_refr, r_imu_step, r_imu_goal;
  logic [31:0] r_imu_wr_cfg, r_imu_wr_z, r_imu_wr_lim;
  logic [3:0][31:0] r_imu_fir, r_ppg_fir;
  logic [31:0] r_ppg_cfg, r_ppg_pk, r_ppg_thr, r_ppg_refr, r_ppg_ibi_cfg, r_ppg_refr_frac;
  logic [31:0] r_ppg_bpm_num, r_ppg_hr;
  logic [7:0]  irq_status_q;

  ch_cfg_t cfg [2];
  assign cfg[0] = cfg_from_regs(r_imu_cfg, r_imu_pk, r_imu_thr, r_imu_refr, r_imu_fir);
  assign cfg[1] = cfg_from_regs(r_ppg_cfg, r_ppg_pk, r_ppg_thr, r_ppg_refr, r_ppg_fir);

  // IMU-specific configuration
  wire [11:0] step_max   = r_imu_step[11:0];
  wire [3:0]  step_qual  = r_imu_step[15:12];
  wire [3:0]  reg_tol    = r_imu_step[19:16];
  wire [3:0]  g_shift    = r_imu_wr_cfg[3:0];
  wire [7:0]  wr_hold    = r_imu_wr_cfg[11:4];
  wire [7:0]  wr_win     = r_imu_wr_cfg[19:12];
  wire [15:0] wr_z_lo    = r_imu_wr_z[15:0];
  wire [15:0] wr_z_hi    = r_imu_wr_z[31:16];
  wire [15:0] wr_xy_max  = r_imu_wr_lim[15:0];
  wire [15:0] wr_mot_max = r_imu_wr_lim[31:16];
  // PPG-specific configuration
  wire        decim2     = r_ppg_cfg[4];
  wire        invert     = r_ppg_cfg[5];
  wire [7:0]  ibi_min    = r_ppg_ibi_cfg[7:0];
  wire [7:0]  ibi_max    = r_ppg_ibi_cfg[15:8];
  wire [3:0]  lock_n     = r_ppg_ibi_cfg[19:16];
  wire [3:0]  gate_sh    = r_ppg_ibi_cfg[23:20];
  wire [3:0]  unlock_n   = r_ppg_ibi_cfg[27:24];
  wire [3:0]  avg_sh     = r_ppg_ibi_cfg[31:28];
  wire [4:0]  refr_frac  = r_ppg_refr_frac[4:0];
  wire [23:0] bpm_num    = r_ppg_bpm_num[23:0];
  wire [11:0] hr_lo      = r_ppg_hr[11:0];
  wire [11:0] hr_hi      = r_ppg_hr[27:16];

  // ======================================================================== state
  typedef enum logic [2:0] {SIdle, SDc, SMac, SRnd, SPeak, SQual, SDiv, SFin} state_e;
  state_e state_q;
  logic   ch_q;                         // channel being processed

  ch_ctx_t ctx_q [2];

  // input buffers
  logic        imu_pend_q, ppg_pend_q;
  logic [1:0]  clr_req_q;               // CLEAR requests, applied when idle
  logic [15:0] ibuf_x_q, ibuf_y_q, ibuf_z_q, pbuf_q;

  // per-sample working registers
  logic signed [17:0] x_q, hp_q;
  logic signed [33:0] acc_q;
  logic [2:0]         k_q;

  // IMU channel state (model/activity.py)
  logic [31:0] step_count_q;
  logic        walking_q;
  logic [3:0]  run_len_q;
  logic [11:0] last_dt_q;
  logic [12:0] since_step_q;            // saturates at 4096
  logic        g_init_q;
  logic signed [24:0] g_acc_q [3];      // gravity EMA, Q.8
  logic [12:0] t_down_q;                // saturates at 4096
  logic [7:0]  hold_q;
  logic        armed_q;
  logic [15:0] wr_count_q;
  logic [16:0] mag_q;
  logic        wr_evt_q;
  logic signed [17:0] imu_lp_q;

  // PPG channel state (model/ppg.py)
  logic        phase_q;
  logic [15:0] pair_q;
  logic [3:0]  n_acc_q, rejects_q;
  logic [11:0] avg_q;
  logic [7:0]  last_ibi_q;
  logic [11:0] prev_dt_q;
  logic [11:0] bpm_q;
  logic [31:0] beats_q;
  logic signed [17:0] ppg_lp_q;

  // divider
  logic [23:0] div_q_q;
  logic [12:0] div_rem_q;
  logic [4:0]  div_cnt_q;

  // debug / event latches for FIN
  logic        f_peak_q, f_ibi_acc_q, f_lock_chg_q, f_locked_q;
  logic [11:0] f_dt_q, f_refr_q;
  logic [18:0] f_prom_q;
  logic [17:0] f_thr_q;
  logic [7:0]  f_added_q;
  logic        f_goal_q;

  wire wr = reg_req_i & reg_we_i;
  logic [7:0] irq_set;

  // ======================================================================== IMU front end (combinational, IDLE)
  // magnitude: (30*max + 13*mid + 9*min) >> 5 of |x|, |y|, |z|
  logic [16:0] ax, ay, az, a_hi, a_mid, a_lo;
  logic [16:0] mag;
  always_comb begin
    ax = imu_abs(ibuf_x_q);
    ay = imu_abs(ibuf_y_q);
    az = imu_abs(ibuf_z_q);
    // sort three values descending
    if (ax >= ay) begin
      if (ay >= az)      begin a_hi = ax; a_mid = ay; a_lo = az; end
      else if (ax >= az) begin a_hi = ax; a_mid = az; a_lo = ay; end
      else               begin a_hi = az; a_mid = ax; a_lo = ay; end
    end else begin
      if (ax >= az)      begin a_hi = ay; a_mid = ax; a_lo = az; end
      else if (ay >= az) begin a_hi = ay; a_mid = az; a_lo = ax; end
      else               begin a_hi = az; a_mid = ay; a_lo = ax; end
    end
    mag = 17'((({5'b0, a_hi} << 5) - ({5'b0, a_hi} << 1)            // 30 = 32 - 2
             + ({5'b0, a_mid} << 3) + ({5'b0, a_mid} << 2) + {5'b0, a_mid}   // 13 = 8 + 4 + 1
             + ({5'b0, a_lo} << 3) + {5'b0, a_lo}) >> 5);                     // 9 = 8 + 1
  end

  function automatic logic [16:0] imu_abs(input logic [15:0] v);
    return v[15] ? 17'(-$signed({v[15], v})) : {1'b0, v};
  endfunction

  // wrist-raise update (model/activity.py _wrist): gravity when an IMU sample starts, the rest one
  // cycle later on the registered gravity and magnitude
  logic signed [24:0] g_cur [3], g_new [3];
  logic signed [16:0] gx, gy, gz;
  logic [12:0] t_down_n;
  logic [7:0]  hold_mid, hold_n;
  logic        armed_mid, armed_n, wr_evt;
  logic        up, still;
  logic signed [14:0] win_diff;
  always_comb begin
    logic signed [15:0] a [3];
    a[0] = ibuf_x_q; a[1] = ibuf_y_q; a[2] = ibuf_z_q;
    for (int i = 0; i < 3; i++) begin
      g_cur[i] = g_init_q ? g_acc_q[i] : (25'(a[i]) <<< 8);
      g_new[i] = g_cur[i] + (((25'(a[i]) <<< 8) - g_cur[i]) >>> g_shift);
    end
    gx = 17'(g_acc_q[0] >>> 8);
    gy = 17'(g_acc_q[1] >>> 8);
    gz = 17'(g_acc_q[2] >>> 8);
    if (gz < $signed({1'b0, wr_z_lo})) begin
      t_down_n  = '0;
      armed_mid = 1'b1;
      hold_mid  = '0;
    end else begin
      t_down_n  = (t_down_q >= 13'd4096) ? 13'd4096 : t_down_q + 13'd1;
      armed_mid = armed_q;
      hold_mid  = hold_q;
    end
    up    = gz > $signed({1'b0, wr_z_hi}) &&
            (gx < 0 ? -gx : gx) < $signed({1'b0, wr_xy_max}) &&
            (gy < 0 ? -gy : gy) < $signed({1'b0, wr_xy_max});
    still = ($signed({1'b0, mag_q}) - 18'sd4096 < 0 ? 18'sd4096 - $signed({1'b0, mag_q})
                                                   : $signed({1'b0, mag_q}) - 18'sd4096)
            < $signed({2'b0, wr_mot_max});
    win_diff = $signed({2'b0, t_down_n}) - $signed({7'b0, hold_mid});
    wr_evt  = 1'b0;
    hold_n  = hold_mid;
    armed_n = armed_mid;
    if (armed_mid && up && still && win_diff <= $signed({7'b0, wr_win})) begin
      hold_n = hold_mid + 8'd1;
      if (hold_n >= wr_hold) begin
        wr_evt  = 1'b1;
        armed_n = 1'b0;
      end
    end else if (!(up && still)) begin
      hold_n = '0;
    end
  end

  // ======================================================================== DC stage
  ch_ctx_t cur;
  assign cur = ctx_q[ch_q];
  logic signed [27:0] dc_cur, dc_new, xs8;
  logic signed [17:0] hp;
  always_comb begin
    xs8    = 28'(x_q) <<< 8;
    dc_cur = cur.dc_init ? cur.dc_acc : xs8;
    dc_new = dc_cur + ((xs8 - dc_cur) >>> cfg[ch_q].dc_shift);
    hp     = `WSH_SAT18(36'(x_q) - 36'(dc_new >>> 8));
  end

  // ======================================================================== shared MAC
  logic signed [29:0] prod;
  assign prod = $signed(cfg[ch_q].coef[k_q]) * $signed(cur.dl[k_q]);

  // ======================================================================== round + thresholds (RND), peak detector (PEAK)
  logic signed [17:0] lp_rnd, lp;
  logic signed [35:0] acc_rnd;
  assign acc_rnd = (36'(acc_q) + 36'sd128) >>> 8;   // round half up
  assign lp_rnd  = `WSH_SAT18(acc_rnd);
  assign lp      = ch_q ? ppg_lp_q : imu_lp_q;       // registered in RND

  logic [11:0] since1, age_n, interval, refr_eff;
  logic signed [17:0] trough_n, cand_n;
  logic [17:0] thr, env_n;
  logic [21:0] env_frac;
  logic [18:0] prom;
  logic        cond, ok, veto, is_peak, started_n;
  logic [11:0] since_n;
  logic [16:0] avg_refr;
  always_comb begin
    // refractory (PPG adaptive once locked)
    avg_refr = (17'(avg_q) * 17'(refr_frac)) >> 8;
    refr_eff = cfg[ch_q].refr;
    if (ch_q && n_acc_q >= lock_n && avg_refr > {5'b0, refr_eff}) refr_eff = avg_refr[11:0];

    since1 = (cur.since == 12'(SinceMax)) ? cur.since : cur.since + 12'd1;
    trough_n = cur.started ? cur.trough : lp;
    cand_n   = cur.started ? cur.cand   : lp;
    age_n    = cur.cand_age;
    started_n = 1'b1;
    if (lp < trough_n)      begin trough_n = lp; cand_n = lp; age_n = '0; end
    else if (lp > cand_n)   begin cand_n = lp; age_n = '0; end
    else                    age_n = (age_n == 12'(SinceMax)) ? age_n : age_n + 12'd1;

    env_frac = 22'(cur.env) * 22'(cfg[ch_q].thr_frac);
    thr      = (18'(env_frac >> 4) > cfg[ch_q].thr_min) ? 18'(env_frac >> 4) : cfg[ch_q].thr_min;
    prom     = 19'($signed({cand_n[17], cand_n}) - $signed({trough_n[17], trough_n}));
    interval = (since1 > age_n) ? since1 - age_n : '0;
    cond     = (prom > {1'b0, f_thr_q}) &&
               ($signed({{2{lp[17]}}, lp}) <=
                $signed({{2{cand_n[17]}}, cand_n}) - $signed({1'b0, prom >> cfg[ch_q].drop}));
    // PPG veto: while locked, a peak earlier than avg - avg/4 is ignored
    veto     = ch_q && (n_acc_q >= lock_n) &&
               ({4'b0, interval} << 4) < {4'b0, avg_q - (avg_q >> gate_sh)};
    ok       = (interval >= f_refr_q) && !veto;
    is_peak  = cond && ok;
    since_n  = is_peak ? age_n : since1;
    if (cond) begin                     // restart the search (accepted or not)
      trough_n = lp;
      cand_n   = lp;
      age_n    = '0;
    end
  end

  // ---- envelope update, cycle QUAL on the registered peak
  always_comb begin
    if (f_peak_q) env_n = 18'($signed({1'b0, cur.env}) +
                              ($signed({1'b0, f_prom_q} - {2'b0, cur.env}) >>> cfg[ch_q].env_attack));
    else          env_n = cur.env - (cur.env >> cfg[ch_q].env_decay);
  end

  // ---- IMU step qualification (model/activity.py _steps), cycle QUAL on the registered peak
  logic [12:0] ss1;
  logic        s_in_band, s_regular, walking_n;
  logic [3:0]  run_len_n, run_tmp;
  logic [11:0] last_dt_n;
  logic [12:0] since_step_n;
  logic [7:0]  added;
  logic [11:0] dt_diff, last_tol;
  always_comb begin
    ss1          = (since_step_q >= 13'd4096) ? 13'd4096 : since_step_q + 13'd1;
    s_in_band    = (f_dt_q >= cfg[0].refr) && (f_dt_q <= step_max);
    dt_diff      = (f_dt_q > last_dt_q) ? f_dt_q - last_dt_q : last_dt_q - f_dt_q;
    last_tol     = last_dt_q >> reg_tol;
    s_regular    = s_in_band && (run_len_q == 0 || last_dt_q == 0 || dt_diff <= last_tol);
    walking_n    = walking_q;
    run_len_n    = run_len_q;
    last_dt_n    = last_dt_q;
    since_step_n = ss1;
    added        = '0;
    run_tmp      = '0;
    if (f_peak_q) begin
      if (walking_q) begin
        if (s_in_band) added = 8'd1;
        else begin walking_n = 1'b0; run_len_n = 4'd1; end
      end else begin
        run_tmp = s_regular ? run_len_q + 4'd1 : 4'd1;
        if (run_tmp >= step_qual) begin
          added     = {4'b0, run_tmp};
          walking_n = 1'b1;
          run_len_n = '0;
        end else run_len_n = run_tmp;
      end
      last_dt_n    = s_in_band ? f_dt_q : '0;
      since_step_n = '0;
    end else if (ss1 > {1'b0, step_max}) begin
      walking_n = 1'b0;
      run_len_n = '0;
      last_dt_n = '0;
    end
  end

  // ---- PPG IBI lock (model/ppg.py _ibi)
  logic        p_in_band, p_locked, p_acc, locked_n;
  logic [3:0]  n_acc_n, rejects_n;
  logic [11:0] avg_n, prev_dt_n;
  logic [7:0]  last_ibi_n;
  logic [16:0] dt16;
  logic [11:0] pdiff, ptol;
  always_comb begin
    dt16       = {1'b0, f_dt_q, 4'b0};
    p_in_band  = (f_dt_q >= {4'b0, ibi_min}) && (f_dt_q <= {4'b0, ibi_max});
    p_locked   = n_acc_q >= lock_n;
    n_acc_n    = n_acc_q;
    rejects_n  = rejects_q;
    avg_n      = avg_q;
    prev_dt_n  = prev_dt_q;
    last_ibi_n = last_ibi_q;
    p_acc      = 1'b0;
    pdiff      = (f_dt_q > prev_dt_q) ? f_dt_q - prev_dt_q : prev_dt_q - f_dt_q;
    ptol       = prev_dt_q >> gate_sh;
    if (f_peak_q) begin
      if (p_locked) begin
        if (p_in_band && dt16 <= {5'b0, avg_q} + {5'b0, avg_q >> gate_sh}) begin
          avg_n      = 12'($signed({5'b0, avg_q}) + (($signed(dt16) - $signed({5'b0, avg_q})) >>> avg_sh));
          rejects_n  = '0;
          last_ibi_n = f_dt_q[7:0];
          p_acc      = 1'b1;
        end else begin
          rejects_n = rejects_q + 4'd1;
          if (rejects_n >= unlock_n) begin
            n_acc_n   = '0;
            rejects_n = '0;
            prev_dt_n = '0;
          end
        end
      end else begin
        if (p_in_band && prev_dt_q != 0 && pdiff <= ptol) begin
          n_acc_n = n_acc_q + 4'd1;
          avg_n   = 12'($signed({5'b0, avg_q}) + (($signed(dt16) - $signed({5'b0, avg_q})) >>> 1));
        end else begin
          n_acc_n = p_in_band ? 4'd1 : 4'd0;
          avg_n   = p_in_band ? dt16[11:0] : '0;
        end
        prev_dt_n  = p_in_band ? f_dt_q : '0;
        if (p_in_band) last_ibi_n = f_dt_q[7:0];
        p_acc = p_in_band && (n_acc_n >= lock_n);
      end
    end
    locked_n = n_acc_n >= lock_n;
  end

  // ======================================================================== FSM + datapath registers
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= SIdle; ch_q <= 1'b0; clr_req_q <= '0;
      ctx_q[0] <= CtxRst; ctx_q[1] <= CtxRst;
      imu_pend_q <= 1'b0; ppg_pend_q <= 1'b0;
      ibuf_x_q <= '0; ibuf_y_q <= '0; ibuf_z_q <= '0; pbuf_q <= '0;
      x_q <= '0; hp_q <= '0; acc_q <= '0; k_q <= '0;
      step_count_q <= '0; walking_q <= 1'b0; run_len_q <= '0; last_dt_q <= '0; since_step_q <= '0;
      g_init_q <= 1'b0; for (int i = 0; i < 3; i++) g_acc_q[i] <= '0;
      t_down_q <= 13'd4096; hold_q <= '0; armed_q <= 1'b1; wr_count_q <= '0; mag_q <= '0; wr_evt_q <= 1'b0;
      imu_lp_q <= '0; ppg_lp_q <= '0;
      phase_q <= 1'b0; pair_q <= '0; n_acc_q <= '0; rejects_q <= '0; avg_q <= '0; last_ibi_q <= '0;
      prev_dt_q <= '0; bpm_q <= '0; beats_q <= '0;
      div_q_q <= '0; div_rem_q <= '0; div_cnt_q <= '0;
      f_peak_q <= 1'b0; f_ibi_acc_q <= 1'b0; f_lock_chg_q <= 1'b0; f_locked_q <= 1'b0;
      f_dt_q <= '0; f_refr_q <= '0; f_prom_q <= '0; f_thr_q <= '0; f_added_q <= '0; f_goal_q <= 1'b0;
      dbg_valid_o <= 1'b0;
    end else if (clear_i) begin
      state_q <= SIdle; clr_req_q <= '0;
      ctx_q[0] <= CtxRst; ctx_q[1] <= CtxRst;
      imu_pend_q <= 1'b0; ppg_pend_q <= 1'b0;
      step_count_q <= '0; walking_q <= 1'b0; run_len_q <= '0; last_dt_q <= '0; since_step_q <= '0;
      g_init_q <= 1'b0; t_down_q <= 13'd4096; hold_q <= '0; armed_q <= 1'b1; wr_count_q <= '0;
      phase_q <= 1'b0; pair_q <= '0; n_acc_q <= '0; rejects_q <= '0; avg_q <= '0; last_ibi_q <= '0;
      prev_dt_q <= '0; bpm_q <= '0; beats_q <= '0;
      dbg_valid_o <= 1'b0;
    end else begin
      dbg_valid_o <= 1'b0;

      // ---- input capture
      if (imu_valid_i && r_ctrl[0]) begin
        imu_pend_q <= 1'b1;
        ibuf_x_q <= imu_x_i; ibuf_y_q <= imu_y_i; ibuf_z_q <= imu_z_i;
      end
      if (ppg_valid_i && r_ctrl[1]) begin
        ppg_pend_q <= 1'b1;
        pbuf_q <= ppg_sample_i;
      end

      // ---- per-channel CLEAR (W1S): latched, applied at the next idle cycle
      begin
        logic [1:0] new_req;
        new_req = (wr && reg_addr_i == SE_CLEAR) ? (reg_wdata_i[1:0] & reg_wmask_i[1:0]) : 2'b00;
        clr_req_q <= ((state_q == SIdle) ? 2'b00 : clr_req_q) | new_req;
      end
      if (state_q == SIdle && clr_req_q[0]) begin
        // drop the old state but keep a sample that arrives in this very cycle
        ctx_q[0] <= CtxRst; imu_pend_q <= imu_valid_i && r_ctrl[0];
        walking_q <= 1'b0; run_len_q <= '0; last_dt_q <= '0; since_step_q <= '0;
        g_init_q <= 1'b0; t_down_q <= 13'd4096; hold_q <= '0; armed_q <= 1'b1; wr_count_q <= '0;
        step_count_q <= '0;
      end
      if (state_q == SIdle && clr_req_q[1]) begin
        ctx_q[1] <= CtxRst; ppg_pend_q <= ppg_valid_i && r_ctrl[1];
        phase_q <= 1'b0; pair_q <= '0; n_acc_q <= '0; rejects_q <= '0; avg_q <= '0;
        last_ibi_q <= '0; prev_dt_q <= '0; bpm_q <= '0; beats_q <= '0;
      end
      if (wr && reg_addr_i == SE_IMU_STEP_COUNT)
        step_count_q <= (step_count_q & ~reg_wmask_i) | (reg_wdata_i & reg_wmask_i);

      unique case (state_q)
        SIdle: begin
          if (clr_req_q != 2'b00) begin
            // apply CLEAR first (above); start nothing this cycle
          end else if (imu_pend_q && r_ctrl[0]) begin
            // IMU: magnitude + wrist raise
            imu_pend_q <= (imu_valid_i && r_ctrl[0]);     // a new sample this cycle stays pending
            ch_q  <= 1'b0;
            x_q   <= $signed({1'b0, mag});
            mag_q <= mag;
            g_init_q <= 1'b1;
            for (int i = 0; i < 3; i++) g_acc_q[i] <= g_new[i];
            state_q <= SDc;
          end else if (ppg_pend_q && r_ctrl[1]) begin
            ppg_pend_q <= (ppg_valid_i && r_ctrl[1]);
            ch_q <= 1'b1;
            if (decim2 && !phase_q) begin
              pair_q  <= pbuf_q;                          // first of a pair: accumulate only
              phase_q <= 1'b1;
            end else begin
              logic [16:0] avg2;
              avg2 = decim2 ? ({1'b0, pair_q} + {1'b0, pbuf_q}) >> 1 : {1'b0, pbuf_q};
              x_q  <= invert ? -$signed({1'b0, avg2}) : $signed({1'b0, avg2});
              phase_q <= 1'b0;
              pair_q  <= '0;
              state_q <= SDc;
            end
          end
        end

        SDc: begin
          if (!ch_q) begin
            t_down_q <= t_down_n;
            hold_q   <= hold_n;
            armed_q  <= armed_n;
            wr_evt_q <= wr_evt;
            if (wr_evt) wr_count_q <= wr_count_q + 16'd1;
          end
          ctx_q[ch_q].dc_init <= 1'b1;
          ctx_q[ch_q].dc_acc  <= dc_new;
          ctx_q[ch_q].dl      <= {cur.dl[6:0], hp};
          hp_q  <= hp;
          acc_q <= '0;
          k_q   <= '0;
          state_q <= SMac;
        end

        SMac: begin
          acc_q <= acc_q + 34'(prod);
          k_q   <= k_q + 3'd1;
          if (k_q == 3'd7) state_q <= SRnd;
        end
        SRnd: begin
          if (ch_q) ppg_lp_q <= lp_rnd;
          else      imu_lp_q <= lp_rnd;
          f_thr_q  <= thr;
          f_refr_q <= refr_eff;
          state_q  <= SPeak;
        end

        SPeak: begin
          ctx_q[ch_q].started  <= started_n;
          ctx_q[ch_q].trough   <= trough_n;
          ctx_q[ch_q].cand     <= cand_n;
          ctx_q[ch_q].cand_age <= age_n;
          ctx_q[ch_q].since    <= since_n;
          f_peak_q <= is_peak;
          f_dt_q   <= is_peak ? interval : '0;
          f_prom_q <= is_peak ? prom : '0;
          state_q  <= SQual;
        end
        SQual: begin
          ctx_q[ch_q].env <= env_n;
          if (!ch_q) begin
            walking_q    <= walking_n;
            run_len_q    <= run_len_n;
            last_dt_q    <= last_dt_n;
            since_step_q <= since_step_n;
            step_count_q <= step_count_q + {24'b0, added};
            f_added_q    <= added;
            f_goal_q     <= (added != 0) && (step_count_q < r_imu_goal) &&
                            (step_count_q + {24'b0, added} >= r_imu_goal);
            state_q      <= SFin;
          end else begin
            n_acc_q     <= n_acc_n;
            rejects_q   <= rejects_n;
            avg_q       <= avg_n;
            prev_dt_q   <= prev_dt_n;
            last_ibi_q  <= last_ibi_n;
            if (f_peak_q) beats_q <= beats_q + 32'd1;
            f_ibi_acc_q  <= p_acc;
            f_locked_q   <= locked_n;
            f_lock_chg_q <= locked_n != p_locked;
            if (p_acc && locked_n) begin
              div_q_q   <= bpm_num;
              div_rem_q <= '0;
              div_cnt_q <= 5'd23;
              state_q   <= SDiv;
            end else state_q <= SFin;
          end
        end

        SDiv: begin
          // restoring division bpm_num / avg_q, one quotient bit per cycle
          logic [13:0] r;
          r = {div_rem_q, div_q_q[23]};
          if (r >= {2'b0, avg_q}) begin
            div_rem_q <= 13'(r - {2'b0, avg_q});
            div_q_q   <= {div_q_q[22:0], 1'b1};
          end else begin
            div_rem_q <= r[12:0];
            div_q_q   <= {div_q_q[22:0], 1'b0};
          end
          div_cnt_q <= div_cnt_q - 5'd1;
          if (div_cnt_q == 5'd0) state_q <= SFin;
        end

        SFin: begin
          if (ch_q && f_ibi_acc_q && f_locked_q)
            bpm_q <= (div_q_q > 24'd4095) ? 12'hFFF : div_q_q[11:0];
          dbg_valid_o <= 1'b1;
          state_q     <= SIdle;
        end

        // verilator coverage_off
        default: state_q <= SIdle;      // unreachable: every state_e value has a branch
        // verilator coverage_on
      endcase
    end
  end

  // ======================================================================== events / IRQs
  logic [11:0] bpm_final;
  assign bpm_final = (div_q_q > 24'd4095) ? 12'hFFF : div_q_q[11:0];
  logic hr_irq;
  assign hr_irq = (state_q == SFin) && ch_q && f_ibi_acc_q && f_locked_q &&
                  (bpm_final < hr_lo || bpm_final > hr_hi);

  always_comb begin
    irq_set = '0;
    if (state_q == SFin) begin
      if (!ch_q) begin
        irq_set[0] = f_added_q != 0;
        irq_set[1] = f_goal_q;
        irq_set[2] = wr_evt_q;
      end else begin
        irq_set[3] = f_peak_q;
        irq_set[4] = hr_irq;
        irq_set[5] = f_lock_chg_q;
      end
    end
    irq_set[6] = imu_valid_i && r_ctrl[0] && imu_pend_q && !(state_q == SIdle);
    irq_set[7] = ppg_valid_i && r_ctrl[1] && ppg_pend_q && !(state_q == SIdle);
  end

  assign evt_wrist_o = (state_q == SFin) && !ch_q && wr_evt_q;
  assign evt_goal_o  = (state_q == SFin) && !ch_q && f_goal_q;
  assign evt_hr_o    = hr_irq;
  assign irq_imu_o   = |(irq_status_q[2:0] & r_irq_en[2:0]) | (irq_status_q[6] & r_irq_en[6]);
  assign irq_ppg_o   = |(irq_status_q[5:3] & r_irq_en[5:3]) | (irq_status_q[7] & r_irq_en[7]);

  // Clock request (ADR 0015): from a sample (or a CLEAR) until it is processed. A sample left
  // pending in a channel that was switched off does not hold the clock.
  assign clk_need_o = clear_i | imu_valid_i | ppg_valid_i | (state_q != SIdle) | (|clr_req_q) |
                      (imu_pend_q & r_ctrl[0]) | (ppg_pend_q & r_ctrl[1]) | dbg_valid_o;

  // debug trace (valid one cycle after FIN, values held until the next sample)
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      dbg_ch_o <= 1'b0; dbg_x_o <= '0; dbg_hp_o <= '0; dbg_lp_o <= '0; dbg_thr_o <= '0;
      dbg_env_o <= '0; dbg_trough_o <= '0; dbg_peak_o <= 1'b0; dbg_dt_o <= '0; dbg_prom_o <= '0;
      dbg_refr_o <= '0; dbg_added_o <= '0; dbg_walking_o <= 1'b0; dbg_wrist_o <= 1'b0;
      dbg_ibi_acc_o <= 1'b0; dbg_locked_o <= 1'b0; dbg_hr_irq_o <= 1'b0;
    end else if (state_q == SFin) begin
      dbg_ch_o      <= ch_q;
      dbg_x_o       <= x_q;
      dbg_hp_o      <= hp_q;
      dbg_lp_o      <= ch_q ? ppg_lp_q : imu_lp_q;
      dbg_thr_o     <= f_thr_q;
      dbg_env_o     <= ctx_q[ch_q].env;
      dbg_trough_o  <= ctx_q[ch_q].trough;
      dbg_peak_o    <= f_peak_q;
      dbg_dt_o      <= f_dt_q;
      dbg_prom_o    <= f_prom_q;
      dbg_refr_o    <= f_refr_q;
      dbg_added_o   <= ch_q ? 8'd0 : f_added_q;
      dbg_walking_o <= walking_q;
      dbg_wrist_o   <= !ch_q && wr_evt_q;
      dbg_ibi_acc_o <= ch_q && f_ibi_acc_q;
      dbg_locked_o  <= f_locked_q;
      dbg_hr_irq_o  <= hr_irq;
    end
  end

  // ======================================================================== CSRs
  function automatic logic [31:0] wm(input logic [31:0] q);
    return (q & ~reg_wmask_i) | (reg_wdata_i & reg_wmask_i);
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      r_ctrl <= SE_CTRL_RST; r_irq_en <= SE_IRQ_EN_RST; irq_status_q <= '0;
      r_imu_cfg <= SE_IMU_CFG_RST; r_imu_pk <= SE_IMU_PK_CFG_RST; r_imu_thr <= SE_IMU_THR_MIN_RST;
      r_imu_refr <= SE_IMU_REFRACTORY_RST; r_imu_step <= SE_IMU_STEP_CFG_RST; r_imu_goal <= SE_IMU_STEP_GOAL_RST;
      r_imu_wr_cfg <= SE_IMU_WR_CFG_RST; r_imu_wr_z <= SE_IMU_WR_Z_RST; r_imu_wr_lim <= SE_IMU_WR_LIM_RST;
      r_imu_fir <= {SE_IMU_FIR67_RST, SE_IMU_FIR45_RST, SE_IMU_FIR23_RST, SE_IMU_FIR01_RST};
      r_ppg_cfg <= SE_PPG_CFG_RST; r_ppg_pk <= SE_PPG_PK_CFG_RST; r_ppg_thr <= SE_PPG_THR_MIN_RST;
      r_ppg_refr <= SE_PPG_REFRACTORY_RST; r_ppg_ibi_cfg <= SE_PPG_IBI_CFG_RST;
      r_ppg_refr_frac <= SE_PPG_REFR_FRAC_RST; r_ppg_bpm_num <= SE_PPG_BPM_NUM_RST;
      r_ppg_hr <= SE_PPG_HR_RANGE_RST;
      r_ppg_fir <= {SE_PPG_FIR67_RST, SE_PPG_FIR45_RST, SE_PPG_FIR23_RST, SE_PPG_FIR01_RST};
    end else if (clear_i) begin
      r_ctrl <= SE_CTRL_RST; r_irq_en <= SE_IRQ_EN_RST; irq_status_q <= '0;
      r_imu_cfg <= SE_IMU_CFG_RST; r_imu_pk <= SE_IMU_PK_CFG_RST; r_imu_thr <= SE_IMU_THR_MIN_RST;
      r_imu_refr <= SE_IMU_REFRACTORY_RST; r_imu_step <= SE_IMU_STEP_CFG_RST; r_imu_goal <= SE_IMU_STEP_GOAL_RST;
      r_imu_wr_cfg <= SE_IMU_WR_CFG_RST; r_imu_wr_z <= SE_IMU_WR_Z_RST; r_imu_wr_lim <= SE_IMU_WR_LIM_RST;
      r_imu_fir <= {SE_IMU_FIR67_RST, SE_IMU_FIR45_RST, SE_IMU_FIR23_RST, SE_IMU_FIR01_RST};
      r_ppg_cfg <= SE_PPG_CFG_RST; r_ppg_pk <= SE_PPG_PK_CFG_RST; r_ppg_thr <= SE_PPG_THR_MIN_RST;
      r_ppg_refr <= SE_PPG_REFRACTORY_RST; r_ppg_ibi_cfg <= SE_PPG_IBI_CFG_RST;
      r_ppg_refr_frac <= SE_PPG_REFR_FRAC_RST; r_ppg_bpm_num <= SE_PPG_BPM_NUM_RST;
      r_ppg_hr <= SE_PPG_HR_RANGE_RST;
      r_ppg_fir <= {SE_PPG_FIR67_RST, SE_PPG_FIR45_RST, SE_PPG_FIR23_RST, SE_PPG_FIR01_RST};
    end else begin
      logic [7:0] clr;
      if (wr) begin
        unique case (reg_addr_i)
          SE_CTRL:            r_ctrl          <= wm(r_ctrl) & 32'h3;
          SE_IRQ_EN:          r_irq_en        <= wm(r_irq_en) & 32'hFF;
          SE_IMU_CFG:         r_imu_cfg       <= wm(r_imu_cfg) & 32'hF;
          SE_IMU_PK_CFG:      r_imu_pk        <= wm(r_imu_pk) & 32'hFFFF;
          SE_IMU_THR_MIN:     r_imu_thr       <= wm(r_imu_thr) & 32'h3FFFF;
          SE_IMU_REFRACTORY:  r_imu_refr      <= wm(r_imu_refr) & 32'hFFF;
          SE_IMU_STEP_CFG:    r_imu_step      <= wm(r_imu_step) & 32'hFFFFF;
          SE_IMU_STEP_GOAL:   r_imu_goal      <= wm(r_imu_goal);
          SE_IMU_WR_CFG:      r_imu_wr_cfg    <= wm(r_imu_wr_cfg) & 32'hFFFFF;
          SE_IMU_WR_Z:        r_imu_wr_z      <= wm(r_imu_wr_z);
          SE_IMU_WR_LIM:      r_imu_wr_lim    <= wm(r_imu_wr_lim);
          SE_IMU_FIR01:       r_imu_fir[0]    <= wm(r_imu_fir[0]) & 32'h0FFF_0FFF;
          SE_IMU_FIR23:       r_imu_fir[1]    <= wm(r_imu_fir[1]) & 32'h0FFF_0FFF;
          SE_IMU_FIR45:       r_imu_fir[2]    <= wm(r_imu_fir[2]) & 32'h0FFF_0FFF;
          SE_IMU_FIR67:       r_imu_fir[3]    <= wm(r_imu_fir[3]) & 32'h0FFF_0FFF;
          SE_PPG_CFG:         r_ppg_cfg       <= wm(r_ppg_cfg) & 32'h3F;
          SE_PPG_PK_CFG:      r_ppg_pk        <= wm(r_ppg_pk) & 32'hFFFF;
          SE_PPG_THR_MIN:     r_ppg_thr       <= wm(r_ppg_thr) & 32'h3FFFF;
          SE_PPG_REFRACTORY:  r_ppg_refr      <= wm(r_ppg_refr) & 32'hFFF;
          SE_PPG_IBI_CFG:     r_ppg_ibi_cfg   <= wm(r_ppg_ibi_cfg);
          SE_PPG_REFR_FRAC:   r_ppg_refr_frac <= wm(r_ppg_refr_frac) & 32'h1F;
          SE_PPG_BPM_NUM:     r_ppg_bpm_num   <= wm(r_ppg_bpm_num) & 32'hFF_FFFF;
          SE_PPG_HR_RANGE:    r_ppg_hr        <= wm(r_ppg_hr) & 32'h0FFF_0FFF;
          SE_PPG_FIR01:       r_ppg_fir[0]    <= wm(r_ppg_fir[0]) & 32'h0FFF_0FFF;
          SE_PPG_FIR23:       r_ppg_fir[1]    <= wm(r_ppg_fir[1]) & 32'h0FFF_0FFF;
          SE_PPG_FIR45:       r_ppg_fir[2]    <= wm(r_ppg_fir[2]) & 32'h0FFF_0FFF;
          SE_PPG_FIR67:       r_ppg_fir[3]    <= wm(r_ppg_fir[3]) & 32'h0FFF_0FFF;
          default: ;
        endcase
      end
      clr = (wr && reg_addr_i == SE_IRQ_STATUS) ? (reg_wdata_i[7:0] & reg_wmask_i[7:0]) : '0;
      irq_status_q <= (irq_status_q & ~clr) | irq_set;
    end
  end

  // current thresholds for the debug registers
  logic [17:0] thr_now [2];
  always_comb begin
    for (int c = 0; c < 2; c++) begin
      logic [21:0] ef;
      ef = 22'(ctx_q[c].env) * 22'(cfg[c].thr_frac);
      thr_now[c] = (18'(ef >> 4) > cfg[c].thr_min) ? 18'(ef >> 4) : cfg[c].thr_min;
    end
  end

  always_comb begin
    reg_rdata_o = '0;
    reg_err_o   = 1'b0;
    unique case (reg_addr_i)
      SE_CTRL:            reg_rdata_o = r_ctrl;
      SE_CLEAR:           reg_rdata_o = '0;
      SE_STATUS:          reg_rdata_o = {29'b0, state_q != SIdle || clr_req_q != 2'b00, n_acc_q >= lock_n, walking_q};
      SE_IRQ_STATUS:      reg_rdata_o = {24'b0, irq_status_q};
      SE_IRQ_EN:          reg_rdata_o = r_irq_en;
      SE_IMU_CFG:         reg_rdata_o = r_imu_cfg;
      SE_IMU_PK_CFG:      reg_rdata_o = r_imu_pk;
      SE_IMU_THR_MIN:     reg_rdata_o = r_imu_thr;
      SE_IMU_REFRACTORY:  reg_rdata_o = r_imu_refr;
      SE_IMU_STEP_CFG:    reg_rdata_o = r_imu_step;
      SE_IMU_STEP_COUNT:  reg_rdata_o = step_count_q;
      SE_IMU_STEP_GOAL:   reg_rdata_o = r_imu_goal;
      SE_IMU_WR_CFG:      reg_rdata_o = r_imu_wr_cfg;
      SE_IMU_WR_Z:        reg_rdata_o = r_imu_wr_z;
      SE_IMU_WR_LIM:      reg_rdata_o = r_imu_wr_lim;
      SE_IMU_WR_COUNT:    reg_rdata_o = {16'b0, wr_count_q};
      SE_IMU_FIR01:       reg_rdata_o = r_imu_fir[0];
      SE_IMU_FIR23:       reg_rdata_o = r_imu_fir[1];
      SE_IMU_FIR45:       reg_rdata_o = r_imu_fir[2];
      SE_IMU_FIR67:       reg_rdata_o = r_imu_fir[3];
      SE_IMU_DBG_MAG:     reg_rdata_o = {15'b0, mag_q};
      SE_IMU_DBG_LP:      reg_rdata_o = {{14{imu_lp_q[17]}}, imu_lp_q};
      SE_IMU_DBG_THR:     reg_rdata_o = {14'b0, thr_now[0]};
      SE_PPG_CFG:         reg_rdata_o = r_ppg_cfg;
      SE_PPG_PK_CFG:      reg_rdata_o = r_ppg_pk;
      SE_PPG_THR_MIN:     reg_rdata_o = r_ppg_thr;
      SE_PPG_REFRACTORY:  reg_rdata_o = r_ppg_refr;
      SE_PPG_IBI_CFG:     reg_rdata_o = r_ppg_ibi_cfg;
      SE_PPG_REFR_FRAC:   reg_rdata_o = r_ppg_refr_frac;
      SE_PPG_BPM_NUM:     reg_rdata_o = r_ppg_bpm_num;
      SE_PPG_HR_RANGE:    reg_rdata_o = r_ppg_hr;
      SE_PPG_IBI:         reg_rdata_o = {24'b0, last_ibi_q};
      SE_PPG_IBI_AVG:     reg_rdata_o = {20'b0, avg_q};
      SE_PPG_BPM:         reg_rdata_o = {20'b0, bpm_q};
      SE_PPG_BEAT_COUNT:  reg_rdata_o = beats_q;
      SE_PPG_FIR01:       reg_rdata_o = r_ppg_fir[0];
      SE_PPG_FIR23:       reg_rdata_o = r_ppg_fir[1];
      SE_PPG_FIR45:       reg_rdata_o = r_ppg_fir[2];
      SE_PPG_FIR67:       reg_rdata_o = r_ppg_fir[3];
      SE_PPG_DBG_LP:      reg_rdata_o = {{14{ppg_lp_q[17]}}, ppg_lp_q};
      SE_PPG_DBG_THR:     reg_rdata_o = {14'b0, thr_now[1]};
      default:            reg_err_o   = reg_req_i;
    endcase
  end

`ifdef FORMAL
  // ======================================================================== formal properties
  // Checked by SymbiYosys (formal/signal_engine.sby). Immediate assertions over
  // hand-registered past values; all inputs (bus, samples, clear) are unconstrained
  // after reset.
  logic        f_init = 1'b1;
  logic        f_past_valid;
  state_e      p_state;
  logic        p_ch, p_clear, p_cnt_wr, p_clr0, p_clr1, p_imu_in, p_ppg_in;
  ch_ctx_t     p_ctx [2];
  logic [31:0] p_steps, p_beats;
  logic [15:0] p_wr;
  logic        p_walking, p_armed;
  logic [3:0]  p_run_len, p_n_acc, p_rejects;
  logic [11:0] p_last_dt, p_avg, p_bpm, p_prev_dt;
  logic [12:0] p_since_step, p_t_down;
  logic [7:0]  p_hold, p_last_ibi;
  logic [5:0]  f_busy;

  always_ff @(posedge clk_i) begin
    f_init       <= 1'b0;
    f_past_valid <= !f_init && rst_ni;
    p_state  <= state_q;  p_ch <= ch_q;  p_clear <= clear_i;
    p_cnt_wr <= wr && reg_addr_i == SE_IMU_STEP_COUNT;
    p_clr0   <= state_q == SIdle && clr_req_q[0];
    p_clr1   <= state_q == SIdle && clr_req_q[1];
    p_imu_in <= imu_valid_i && r_ctrl[0] && !clear_i;
    p_ppg_in <= ppg_valid_i && r_ctrl[1] && !clear_i;
    p_ctx[0] <= ctx_q[0];  p_ctx[1] <= ctx_q[1];
    p_steps <= step_count_q;  p_beats <= beats_q;  p_wr <= wr_count_q;
    p_walking <= walking_q;  p_run_len <= run_len_q;  p_last_dt <= last_dt_q;
    p_since_step <= since_step_q;  p_t_down <= t_down_q;  p_hold <= hold_q;  p_armed <= armed_q;
    p_n_acc <= n_acc_q;  p_rejects <= rejects_q;  p_avg <= avg_q;  p_bpm <= bpm_q;
    p_prev_dt <= prev_dt_q;  p_last_ibi <= last_ibi_q;
    f_busy <= (!rst_ni || state_q == SIdle) ? 6'd0 : f_busy + 6'd1;

    if (f_init) assume (!rst_ni);

    if (f_past_valid && rst_ni) begin
      // F1: channel contexts never mix -- while one channel is processed, the other
      // channel's datapath context and channel state do not change
      if (p_state != SIdle && !p_clear) begin
        if (p_ch) begin
          assert (ctx_q[0] == p_ctx[0]);
          assert (walking_q == p_walking && run_len_q == p_run_len && last_dt_q == p_last_dt &&
                  since_step_q == p_since_step && t_down_q == p_t_down && hold_q == p_hold &&
                  armed_q == p_armed && wr_count_q == p_wr);
          assert (step_count_q == p_steps || p_cnt_wr);
        end else begin
          assert (ctx_q[1] == p_ctx[1]);
          assert (n_acc_q == p_n_acc && rejects_q == p_rejects && avg_q == p_avg && bpm_q == p_bpm &&
                  prev_dt_q == p_prev_dt && last_ibi_q == p_last_ibi && beats_q == p_beats);
        end
      end
      // F2: counters are monotonic unless cleared (or, for the step count, written by software)
      if (!p_clear && !p_clr0 && !p_cnt_wr) assert (32'(step_count_q - p_steps) <= 32'd15);
      if (!p_clear && !p_clr0) assert (wr_count_q == p_wr || wr_count_q == p_wr + 16'd1);
      if (!p_clear && !p_clr1) assert (beats_q == p_beats || beats_q == p_beats + 32'd1);
      // F3: input buffer safety -- an accepted sample is pending afterwards (or being
      // processed); a sample is only ever lost with the overrun flag raised
      if (p_imu_in) assert (imu_pend_q || p_clr0);
      if (p_ppg_in) assert (ppg_pend_q || p_clr1);
      if (imu_valid_i && r_ctrl[0] && imu_pend_q && state_q != SIdle && !clear_i) assert (irq_set[6]);
      if (ppg_valid_i && r_ctrl[1] && ppg_pend_q && state_q != SIdle && !clear_i) assert (irq_set[7]);
      // F4: bounded latency -- the engine returns to idle within 40 cycles.
      // Helper invariants tie the busy counter to the FSM position (makes F4 inductive).
      assert (f_busy <= 6'd40);
      if (state_q == SDc)   assert (f_busy == 6'd0);
      if (state_q == SMac)  assert (f_busy == 6'd1 + 6'(k_q));
      if (state_q == SRnd)  assert (f_busy == 6'd9);
      if (state_q == SPeak) assert (f_busy == 6'd10);
      if (state_q == SQual) assert (f_busy == 6'd11);
      if (state_q == SDiv)  assert (div_cnt_q <= 5'd23 && f_busy == 6'd12 + 6'd23 - 6'(div_cnt_q));
      if (state_q == SFin)  assert (f_busy == 6'd12 || f_busy == 6'd36);
    end
  end
`endif

  `undef WSH_SAT18

endmodule
