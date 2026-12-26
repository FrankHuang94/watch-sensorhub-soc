// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_spi_host: SPI controller, mode 0 or 3, MSB first, two chip selects
// (CS0 = IMU, CS1 = PPG front end), 8-byte TX/RX FIFOs for manual transfers,
// and two timer-paced auto-sample channels that read a sensor without the CPU:
//   on tick n: assert CSn, send AUTOn_CFG.CMD_BYTE, read NBYTES, deliver a sample.
// Channel 0 assembles three 16-bit words (IMU x, y, z), channel 1 one word (PPG).
//
// Timing: each SCK bit is a low half then a high half of CLKDIV+1 clock cycles
// (minimum SyncLat+2). MOSI changes at the start of the low half (the falling edge in
// mode 3), MISO is sampled on the rising edge. MISO arrives through the pad
// synchronizer (SyncLat cycles late), so it is captured SyncLat cycles after
// the rising edge, which still reflects the pad value at the edge.

module wsh_spi_host import wsh_regs_pkg::*; #(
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
  // sample ticks from wsh_aon_timer
  input  logic        tick0_i,
  input  logic        tick1_i,
  // SPI pins
  output logic        sck_o,
  output logic        mosi_o,
  output logic        cs0_n_o,
  output logic        cs1_n_o,
  input  logic        miso_i,
  // samples to the signal engine
  output logic        imu_valid_o,
  output logic [15:0] imu_x_o,
  output logic [15:0] imu_y_o,
  output logic [15:0] imu_z_o,
  output logic        ppg_valid_o,
  output logic [15:0] ppg_sample_o,
  output logic        irq_o,
  output logic        clk_need_o   // state changes this cycle even without a register access
);

  typedef enum logic [2:0] {Idle, CsSetup, BitLow, BitHigh, CsHold, CsIdle} state_e;
  typedef enum logic [1:0] {SrcMan, SrcAuto0, SrcAuto1} src_e;

  // ---------------------------------------------------------------- registers
  logic        en_q, mode3_q, auto0_en_q, auto1_en_q;
  logic [7:0]  clkdiv_q;
  logic [12:0] auto_cfg_q [2];       // [7:0] cmd, [11:8] nbytes, [12] big endian
  logic [31:0] auto_cnt_q [2];
  logic [15:0] last_q [4];           // auto0 x,y,z ; auto1 sample
  logic [2:0]  irq_status_q, irq_en_q;

  // manual command
  logic        man_pend_q, man_cs_q, man_keep_q;
  logic [2:0]  man_len_q;
  logic        keep_active_q;        // CS held after a KEEP_CS transfer

  // auto pending ticks
  logic [1:0]  pend_q;

  // engine
  state_e      state_q;
  src_e        src_q;
  logic        cs_q;                 // which CS (0/1)
  logic        cs_act_q;             // CS asserted
  logic [7:0]  hcnt_q, half;
  logic [7:0]  sh_out_q, sh_in_q;
  logic [2:0]  bit_q;
  logic [3:0]  byte_q, nbytes_q;     // current byte index, total bytes
  logic [7:0]  abuf_q [6];           // auto data bytes
  logic [SyncLat:0] samp_q;          // sample strobe delay line

  // FIFOs
  logic       tx_full, tx_empty, tx_push, tx_pop;
  logic       rx_full, rx_empty, rx_push, rx_pop;
  logic [2:0] tx_usage, rx_usage;
  logic [7:0] tx_data, rx_data, rx_wdata;

  wire wr = reg_req_i & reg_we_i;
  wire rd = reg_req_i & ~reg_we_i;
  // half period = half+1 cycles; at least SyncLat+2 so the last synchronized
  // MISO bit is in sh_in_q when the byte completes
  localparam logic [7:0] MinHalf = 8'(SyncLat + 1);
  assign half = (clkdiv_q < MinHalf) ? MinHalf : clkdiv_q;

  function automatic logic [15:0] word(input logic [7:0] lo, input logic [7:0] hi, input logic be);
    return be ? {lo, hi} : {hi, lo};
  endfunction

  // ---------------------------------------------------------------- FIFOs
  fifo_v3 #(.FALL_THROUGH(1'b0), .DATA_WIDTH(8), .DEPTH(8)) i_tx_fifo (
    .clk_i, .rst_ni, .flush_i(clear_i), .testmode_i(1'b0),
    .full_o(tx_full), .empty_o(tx_empty), .usage_o(tx_usage),
    .data_i(reg_wdata_i[7:0]), .push_i(tx_push), .data_o(tx_data), .pop_i(tx_pop));
  fifo_v3 #(.FALL_THROUGH(1'b0), .DATA_WIDTH(8), .DEPTH(8)) i_rx_fifo (
    .clk_i, .rst_ni, .flush_i(clear_i), .testmode_i(1'b0),
    .full_o(rx_full), .empty_o(rx_empty), .usage_o(rx_usage),
    .data_i(rx_wdata), .push_i(rx_push), .data_o(rx_data), .pop_i(rx_pop));

  assign tx_push = wr && reg_addr_i == SPI_TXDATA && reg_wmask_i[0] && !tx_full;
  assign rx_pop  = rd && reg_addr_i == SPI_RXDATA && !rx_empty;

  // ---------------------------------------------------------------- engine
  logic        start_now, byte_done_now, sample_now;
  src_e        start_src;
  logic        auto0_go, auto1_go, man_go;
  assign auto0_go = en_q && pend_q[0] && !keep_active_q;
  assign auto1_go = en_q && pend_q[1] && !keep_active_q && !pend_q[0];
  assign man_go   = en_q && man_pend_q && !pend_q[0] && !pend_q[1] ||
                    en_q && man_pend_q && keep_active_q;
  assign start_now = (state_q == Idle) && (auto0_go || auto1_go || man_go);
  always_comb begin
    if (man_go && keep_active_q) start_src = SrcMan;
    else if (auto0_go)           start_src = SrcAuto0;
    else if (auto1_go)           start_src = SrcAuto1;
    else                         start_src = SrcMan;
  end
  assign sample_now    = samp_q[SyncLat];
  assign byte_done_now = (state_q == BitHigh) && (hcnt_q == half) && (bit_q == 3'd7);

  // byte loaded for transmission at the start of each byte
  logic [7:0] next_tx_byte;
  logic       next_is_man_pop;
  always_comb begin
    next_tx_byte    = 8'h00;
    next_is_man_pop = 1'b0;
    if (src_q == SrcMan) begin
      next_tx_byte    = tx_empty ? 8'h00 : tx_data;
      next_is_man_pop = !tx_empty;
    end else if (byte_q == 4'd0) begin
      next_tx_byte = auto_cfg_q[src_q == SrcAuto1][7:0];
    end
  end
  logic load_byte;   // load next_tx_byte this cycle
  assign load_byte = (state_q == CsSetup && hcnt_q == half) ||
                     (byte_done_now && byte_q + 4'd1 < nbytes_q);
  assign tx_pop = load_byte && next_is_man_pop;

  // received byte of manual transfers -> RX FIFO
  assign rx_wdata = sh_in_q;
  assign rx_push  = byte_done_now && src_q == SrcMan && !rx_full;

  logic       done_evt, ovf_evt, rxfull_evt;
  logic [1:0] tick_ovf;
  assign tick_ovf[0] = tick0_i && auto0_en_q && en_q &&
                       (pend_q[0] || (state_q != Idle && src_q == SrcAuto0));
  assign tick_ovf[1] = tick1_i && auto1_en_q && en_q &&
                       (pend_q[1] || (state_q != Idle && src_q == SrcAuto1));
  assign ovf_evt    = |tick_ovf;
  assign rxfull_evt = byte_done_now && src_q == SrcMan && rx_full;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= Idle; src_q <= SrcMan; cs_q <= 1'b0; cs_act_q <= 1'b0;
      hcnt_q <= '0; sh_out_q <= '0; sh_in_q <= '0; bit_q <= '0; byte_q <= '0; nbytes_q <= '0;
      samp_q <= '0; pend_q <= '0; keep_active_q <= 1'b0; man_pend_q <= 1'b0;
      done_evt <= 1'b0;
      imu_valid_o <= 1'b0; ppg_valid_o <= 1'b0;
      for (int i = 0; i < 6; i++) abuf_q[i] <= '0;
    end else if (clear_i) begin
      state_q <= Idle; cs_act_q <= 1'b0; keep_active_q <= 1'b0; man_pend_q <= 1'b0;
      pend_q <= '0; samp_q <= '0; done_evt <= 1'b0; imu_valid_o <= 1'b0; ppg_valid_o <= 1'b0;
    end else begin
      done_evt    <= 1'b0;
      imu_valid_o <= 1'b0;
      ppg_valid_o <= 1'b0;
      samp_q      <= {samp_q[SyncLat-1:0], 1'b0};

      // pending ticks (a tick while still pending is an overrun and is dropped)
      if (tick0_i && auto0_en_q && en_q) pend_q[0] <= 1'b1;
      if (tick1_i && auto1_en_q && en_q) pend_q[1] <= 1'b1;
      if (!auto0_en_q || !en_q) pend_q[0] <= 1'b0;
      if (!auto1_en_q || !en_q) pend_q[1] <= 1'b0;

      // manual command register
      if (wr && reg_addr_i == SPI_CMD && reg_wmask_i[0] && !man_pend_q) begin
        man_pend_q <= 1'b1;
        man_cs_q   <= reg_wdata_i[SPI_CMD_CS_LSB];
        man_len_q  <= reg_wdata_i[SPI_CMD_LEN_LSB +: 3];
        man_keep_q <= reg_wdata_i[SPI_CMD_KEEP_CS_LSB];
      end

      if (sample_now) sh_in_q <= {sh_in_q[6:0], miso_i};

      unique case (state_q)
        Idle: if (start_now) begin
          src_q  <= start_src;
          byte_q <= '0;
          hcnt_q <= '0;
          if (start_src == SrcMan) begin
            man_pend_q <= 1'b0;
            cs_q       <= man_cs_q;
            nbytes_q   <= {1'b0, man_len_q} + 4'd1;
          end else begin
            pend_q[start_src == SrcAuto1] <= 1'b0;
            cs_q     <= (start_src == SrcAuto1);
            nbytes_q <= 4'd1 + ((auto_cfg_q[start_src == SrcAuto1][11:8] > 4'd6) ? 4'd6
                                : auto_cfg_q[start_src == SrcAuto1][11:8]);
          end
          cs_act_q <= 1'b1;
          state_q  <= CsSetup;
        end
        CsSetup: begin
          if (hcnt_q == half) begin
            hcnt_q   <= '0;
            sh_out_q <= next_tx_byte;
            bit_q    <= '0;
            state_q  <= BitLow;
          end else hcnt_q <= hcnt_q + 8'd1;
        end
        BitLow: begin
          if (hcnt_q == half) begin
            hcnt_q    <= '0;
            samp_q[0] <= 1'b1;            // rising edge now
            state_q   <= BitHigh;
          end else hcnt_q <= hcnt_q + 8'd1;
        end
        BitHigh: begin
          if (hcnt_q == half) begin
            hcnt_q <= '0;
            if (bit_q == 3'd7) begin
              // byte complete (sh_in_q holds it: last sample came SyncLat < half cycles ago)
              if (src_q != SrcMan && byte_q != 4'd0) abuf_q[3'(byte_q - 4'd1)] <= sh_in_q;
              byte_q <= byte_q + 4'd1;
              if (byte_q + 4'd1 < nbytes_q) begin
                sh_out_q <= next_tx_byte;
                bit_q    <= '0;
                state_q  <= BitLow;
              end else begin
                state_q <= CsHold;
              end
            end else begin
              sh_out_q <= {sh_out_q[6:0], 1'b0};
              bit_q    <= bit_q + 3'd1;
              state_q  <= BitLow;
            end
          end else hcnt_q <= hcnt_q + 8'd1;
        end
        CsHold: begin
          if (hcnt_q == half) begin
            hcnt_q <= '0;
            if (src_q == SrcMan) done_evt <= 1'b1;
            if (src_q == SrcMan && man_keep_q) begin
              keep_active_q <= 1'b1;      // stay selected for the next CMD
              state_q       <= Idle;
            end else begin
              keep_active_q <= 1'b0;
              cs_act_q      <= 1'b0;
              state_q       <= CsIdle;
            end
            if (src_q == SrcAuto0) imu_valid_o <= 1'b1;
            if (src_q == SrcAuto1) ppg_valid_o <= 1'b1;
          end else hcnt_q <= hcnt_q + 8'd1;
        end
        CsIdle: begin
          if (hcnt_q == half) begin
            hcnt_q  <= '0;
            state_q <= Idle;
          end else hcnt_q <= hcnt_q + 8'd1;
        end
        default: state_q <= Idle;
      endcase

      if (!en_q) begin
        state_q <= Idle; cs_act_q <= 1'b0; keep_active_q <= 1'b0;
      end
    end
  end

  // a KEEP_CS transfer re-enters at CsSetup with CS already low: harmless extra setup time.

  // sample assembly (combinational from the byte buffer, registered by the consumer on valid)
  wire be0 = auto_cfg_q[0][12];
  wire be1 = auto_cfg_q[1][12];
  assign imu_x_o      = word(abuf_q[0], abuf_q[1], be0);
  assign imu_y_o      = word(abuf_q[2], abuf_q[3], be0);
  assign imu_z_o      = word(abuf_q[4], abuf_q[5], be0);
  assign ppg_sample_o = word(abuf_q[0], abuf_q[1], be1);

  // pins
  assign sck_o   = (state_q == BitLow) ? 1'b0 : (state_q == BitHigh) ? 1'b1 : mode3_q;
  assign mosi_o  = sh_out_q[7];
  assign cs0_n_o = ~(cs_act_q && cs_q == 1'b0);
  assign cs1_n_o = ~(cs_act_q && cs_q == 1'b1);

  // ---------------------------------------------------------------- CSRs
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      en_q       <= SPI_CTRL_RST[SPI_CTRL_EN_LSB];
      mode3_q    <= SPI_CTRL_RST[SPI_CTRL_CPOL_CPHA_LSB];
      clkdiv_q   <= SPI_CTRL_RST[SPI_CTRL_CLKDIV_LSB +: 8];
      auto0_en_q <= SPI_CTRL_RST[SPI_CTRL_AUTO0_EN_LSB];
      auto1_en_q <= SPI_CTRL_RST[SPI_CTRL_AUTO1_EN_LSB];
      auto_cfg_q[0] <= SPI_AUTO0_CFG_RST[12:0];
      auto_cfg_q[1] <= SPI_AUTO1_CFG_RST[12:0];
      auto_cnt_q[0] <= '0;
      auto_cnt_q[1] <= '0;
      for (int i = 0; i < 4; i++) last_q[i] <= '0;
      irq_status_q <= '0;
      irq_en_q     <= '0;
    end else if (clear_i) begin
      auto_cnt_q[0] <= '0;
      auto_cnt_q[1] <= '0;
      irq_status_q  <= '0;
    end else begin
      logic [2:0] clr;
      if (wr && reg_addr_i == SPI_CTRL) begin
        if (reg_wmask_i[0])  begin en_q <= reg_wdata_i[0]; mode3_q <= reg_wdata_i[1]; end
        if (reg_wmask_i[8])  clkdiv_q <= reg_wdata_i[15:8];
        if (reg_wmask_i[16]) begin auto0_en_q <= reg_wdata_i[16]; auto1_en_q <= reg_wdata_i[17]; end
      end
      if (wr && reg_addr_i == SPI_AUTO0_CFG)
        auto_cfg_q[0] <= (auto_cfg_q[0] & ~reg_wmask_i[12:0]) | (reg_wdata_i[12:0] & reg_wmask_i[12:0]);
      if (wr && reg_addr_i == SPI_AUTO1_CFG)
        auto_cfg_q[1] <= (auto_cfg_q[1] & ~reg_wmask_i[12:0]) | (reg_wdata_i[12:0] & reg_wmask_i[12:0]);
      if (wr && reg_addr_i == SPI_IRQ_EN)
        irq_en_q <= (irq_en_q & ~reg_wmask_i[2:0]) | (reg_wdata_i[2:0] & reg_wmask_i[2:0]);
      if (imu_valid_o) begin
        auto_cnt_q[0] <= auto_cnt_q[0] + 32'd1;
        last_q[0] <= imu_x_o; last_q[1] <= imu_y_o; last_q[2] <= imu_z_o;
      end
      if (ppg_valid_o) begin
        auto_cnt_q[1] <= auto_cnt_q[1] + 32'd1;
        last_q[3] <= ppg_sample_o;
      end
      clr = (wr && reg_addr_i == SPI_IRQ_STATUS) ? (reg_wdata_i[2:0] & reg_wmask_i[2:0]) : '0;
      irq_status_q <= (irq_status_q & ~clr) | {ovf_evt, rxfull_evt | (rx_push && rx_usage == 3'd7), done_evt};
    end
  end
  assign irq_o = |(irq_status_q & irq_en_q);

  // Clock request (ADR 0015): from a tick or a queued command until CS is idle again and
  // the last pulses have dropped. Registers need the clock too: the bus side of the gate does that.
  assign clk_need_o = clear_i | tick0_i | tick1_i | (state_q != Idle) | (|pend_q) | man_pend_q |
                      (|samp_q) | done_evt | imu_valid_o | ppg_valid_o |
                      (~en_q & (cs_act_q | keep_active_q));   // switched off: release CS

  logic busy, auto_busy;
  assign busy      = (state_q != Idle) || man_pend_q;
  assign auto_busy = (state_q != Idle) && (src_q != SrcMan);

  always_comb begin
    reg_rdata_o = '0;
    reg_err_o   = 1'b0;
    unique case (reg_addr_i)
      SPI_CTRL:      reg_rdata_o = {14'b0, auto1_en_q, auto0_en_q, clkdiv_q, 6'b0, mode3_q, en_q};
      SPI_STATUS:    reg_rdata_o = {12'b0, rx_full, rx_usage, 4'b0, tx_full, tx_usage, 6'b0, auto_busy, busy};
      SPI_TXDATA:    reg_rdata_o = '0;
      SPI_RXDATA:    reg_rdata_o = {24'b0, rx_empty ? 8'h00 : rx_data};
      SPI_CMD:       reg_rdata_o = '0;
      SPI_IRQ_STATUS:reg_rdata_o = {29'b0, irq_status_q};
      SPI_IRQ_EN:    reg_rdata_o = {29'b0, irq_en_q};
      SPI_AUTO0_CFG: reg_rdata_o = {19'b0, auto_cfg_q[0]};
      SPI_AUTO0_COUNT: reg_rdata_o = auto_cnt_q[0];
      SPI_AUTO0_LAST_XY: reg_rdata_o = {last_q[1], last_q[0]};
      SPI_AUTO0_LAST_Z:  reg_rdata_o = {16'b0, last_q[2]};
      SPI_AUTO1_CFG: reg_rdata_o = {19'b0, auto_cfg_q[1]};
      SPI_AUTO1_COUNT: reg_rdata_o = auto_cnt_q[1];
      SPI_AUTO1_LAST:  reg_rdata_o = {16'b0, last_q[3]};
      default:       reg_err_o = reg_req_i;
    endcase
  end

`ifdef FORMAL
  // FIFO safety and sample-loss accounting (formal/fifo_safety.sby)
  logic f_init = 1'b1;
  always_ff @(posedge clk_i) begin
    f_init <= 1'b0;
    if (f_init) assume (!rst_ni);
    if (rst_ni && !f_init) begin
      assert (!(tx_push && tx_full));          // never push a full FIFO
      assert (!(rx_push && rx_full));
      assert (!(tx_pop && tx_empty));          // never pop an empty FIFO
      assert (!(rx_pop && rx_empty));
      // a dropped auto-sample tick is always reported as an overrun
      if (tick0_i && auto0_en_q && en_q && pend_q[0]) assert (ovf_evt);
      if (tick1_i && auto1_en_q && en_q && pend_q[1]) assert (ovf_evt);
      // chip selects are never both active
      assert (cs0_n_o || cs1_n_o);
    end
  end
`endif

endmodule
