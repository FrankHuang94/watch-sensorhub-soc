// Copyright 2024 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Authors:
// - Philippe Sauter <phsauter@iis.ee.ethz.ch>
// - WSH-1 contributors (sensor-hub blocks, 2026)
//
// WSH-1 user domain: the sensor-hub peripherals (docs/01-spec.md) behind an
// OBI demultiplexer, each with a small OBI -> register-bus adapter.

module user_domain import user_pkg::*; import croc_pkg::*; #(
  parameter int unsigned GpioCount = 16,
  parameter int unsigned NumExternalIrqs = 6
) (
  input  logic      clk_i,
  input  logic      ref_clk_i,
  input  logic      rst_ni,
  input  logic      testmode_i,

  input  sbr_obi_req_t user_sbr_obi_req_i, // User Sbr (rsp_o), Croc Mgr (req_i)
  output sbr_obi_rsp_t user_sbr_obi_rsp_o,

  output mgr_obi_req_t user_mgr_obi_req_o, // User Mgr (req_o), Croc Sbr (rsp_i)
  input  mgr_obi_rsp_t user_mgr_obi_rsp_i,

  input  logic [      GpioCount-1:0] gpio_i,         // from the pads, not synchronized
  input  logic [      GpioCount-1:0] gpio_o_i,       // Croc GPIO block outputs ...
  input  logic [      GpioCount-1:0] gpio_oe_i,      // ... and output enables
  output logic [      GpioCount-1:0] gpio_o,         // to the pads (after the WSH pinmux)
  output logic [      GpioCount-1:0] gpio_oe_o,
  output logic [NumExternalIrqs-1:0] interrupts_o,   // interrupts to core (fast IRQ 4+)
  input  logic                       wdt_cause_i,    // the last reset was a watchdog bite
  output logic                       wdt_bite_o,     // watchdog reset request

  // clock gating (ADR 0015)
  input  logic                       clk_bus_i,      // clk_i, running only while the bus is awake
  input  logic                       bus_awake_i,
  output logic                       mgr_busy_o,     // the ring writer needs the bus
  output logic [2:0]                 periph_clk_en_o, // Croc's {TIMER, GPIO, UART}
  output logic                       force_cpu_o,
  output logic                       force_bus_o
);

  localparam int unsigned PinSpiMiso = 22;
  localparam int unsigned PinI2sSd   = 27;

  // ref_clk_i (32 kHz) is unused; the manager port's read data and ID are
  // unused because the VAD ring writer only writes, with ID 0.
  logic unused;
  assign unused = ref_clk_i ^ (|user_mgr_obi_rsp_i.r.rdata) ^ (|user_mgr_obi_rsp_i.r.rid) ^
                  user_mgr_obi_rsp_i.r.r_optional;

  ////////////////////////////
  // User Subordinate DEMUX //
  ////////////////////////////

  sbr_obi_req_t [NumDemuxSbr-1:0] all_user_sbr_obi_req;
  sbr_obi_rsp_t [NumDemuxSbr-1:0] all_user_sbr_obi_rsp;

  logic [cf_math_pkg::idx_width(NumDemuxSbr)-1:0] user_idx;

  addr_decode #(
    .NoIndices ( NumDemuxSbr                    ),
    .NoRules   ( $size(UserAddrMap)             ),
    .addr_t    ( logic[SbrObiCfg.DataWidth-1:0] ),
    .rule_t    ( addr_map_rule_t                ),
    .Napot     ( 1'b0                           )
  ) i_addr_decode_periphs (
    .addr_i           ( user_sbr_obi_req_i.a.addr ),
    .addr_map_i       ( UserAddrMap               ),
    .idx_o            ( user_idx                  ),
    .dec_valid_o      (),
    .dec_error_o      (),
    .en_default_idx_i ( 1'b1      ),
    .default_idx_i    ( $bits(user_idx)'(UserError) )
  );

  obi_demux #(
    .ObiCfg      ( SbrObiCfg     ),
    .obi_req_t   ( sbr_obi_req_t ),
    .obi_rsp_t   ( sbr_obi_rsp_t ),
    .NumMgrPorts ( NumDemuxSbr   ),
    .NumMaxTrans ( 2             )
  ) i_obi_demux (
    .clk_i ( clk_bus_i ),
    .rst_ni,
    .sbr_port_select_i ( user_idx             ),
    .sbr_port_req_i    ( user_sbr_obi_req_i   ),
    .sbr_port_rsp_o    ( user_sbr_obi_rsp_o   ),
    .mgr_ports_req_o   ( all_user_sbr_obi_req ),
    .mgr_ports_rsp_i   ( all_user_sbr_obi_rsp )
  );

  // Error subordinate: unmapped user-domain addresses
  obi_err_sbr #(
    .ObiCfg      ( SbrObiCfg     ),
    .obi_req_t   ( sbr_obi_req_t ),
    .obi_rsp_t   ( sbr_obi_rsp_t ),
    .NumMaxTrans ( 1             ),
    .RspData     ( 32'hBADCAB1E  )
  ) i_user_err (
    .clk_i ( clk_bus_i ),
    .rst_ni,
    .testmode_i ( testmode_i                      ),
    .obi_req_i  ( all_user_sbr_obi_req[UserError] ),
    .obi_rsp_o  ( all_user_sbr_obi_rsp[UserError] )
  );

  ///////////////////////////////
  // Register buses (adapters) //
  ///////////////////////////////

  localparam int unsigned NumRegs = NumDemuxSbr - 1;   // one per WSH block, index = enum - 1
  logic [NumRegs-1:0]       r_req, r_we, r_err;
  logic [NumRegs-1:0][11:0] r_addr;
  logic [NumRegs-1:0][31:0] r_wdata, r_wmask, r_rdata;

  for (genvar i = 0; i < NumRegs; i++) begin : gen_reg_if
    wsh_obi_reg #(
      .obi_req_t ( sbr_obi_req_t ),
      .obi_rsp_t ( sbr_obi_rsp_t )
    ) i_obi_reg (
      .clk_i       ( clk_bus_i ),
      .rst_ni,
      .obi_req_i   ( all_user_sbr_obi_req[i+1] ),
      .obi_rsp_o   ( all_user_sbr_obi_rsp[i+1] ),
      .reg_req_o   ( r_req[i]   ),
      .reg_we_o    ( r_we[i]    ),
      .reg_addr_o  ( r_addr[i]  ),
      .reg_wdata_o ( r_wdata[i] ),
      .reg_wmask_o ( r_wmask[i] ),
      .reg_rdata_i ( r_rdata[i] ),
      .reg_err_i   ( r_err[i]   )
    );
  end

  `define WSH_REG_PORTS(IDX) \
    .reg_req_i   ( r_req  [IDX-1] ), .reg_we_i    ( r_we   [IDX-1] ), \
    .reg_addr_i  ( r_addr [IDX-1] ), .reg_wdata_i ( r_wdata[IDX-1] ), \
    .reg_wmask_i ( r_wmask[IDX-1] ), .reg_rdata_o ( r_rdata[IDX-1] ), \
    .reg_err_o   ( r_err  [IDX-1] )

  ////////////////
  // WSH blocks //
  ////////////////

  logic       clk_spi, clk_se, clk_i2s, clk_vad;
  logic [4:0] soft_rst;
  logic       spi_need, se_need, vad_need;

  wsh_clkctl i_clkctl (
    .clk_i,
    .rst_ni,
    .testmode_i,
    `WSH_REG_PORTS(UserClkctl),
    .clk_spi_o  ( clk_spi  ),
    .clk_se_o   ( clk_se   ),
    .clk_i2s_o  ( clk_i2s  ),
    .clk_vad_o  ( clk_vad  ),
    .soft_rst_o ( soft_rst ),
    .bus_awake_i,
    .spi_need_i ( spi_need ),
    .se_need_i  ( se_need  ),
    .vad_need_i ( vad_need ),
    .periph_clk_en_o,
    .force_cpu_o,
    .force_bus_o
  );

  // MISO and SD have their own synchronizers, as long as the GPIO block's (3 stages), so that the
  // GPIO clock can stop while the sensors run. Nothing samples them before the third cycle.
  logic spi_miso, i2s_sd;
  sync #(.STAGES(3)) i_sync_miso (.clk_i(clk_spi), .rst_ni, .serial_i(gpio_i[PinSpiMiso]), .serial_o(spi_miso));
  sync #(.STAGES(3)) i_sync_sd   (.clk_i(clk_i2s), .rst_ni, .serial_i(gpio_i[PinI2sSd]),   .serial_o(i2s_sd));

  logic tick0, tick1, aon_irq, wdt_bark;
  wsh_aon_timer i_aon (
    .clk_i,
    .rst_ni,
    .clear_i    ( soft_rst[1] ),
    `WSH_REG_PORTS(UserAon),
    .tick0_o    ( tick0       ),
    .tick1_o    ( tick1       ),
    .irq_o      ( aon_irq     ),
    .wdt_cause_i,
    .wdt_bark_o ( wdt_bark    ),
    .wdt_bite_o ( wdt_bite_o  )
  );

  logic        spi_sck, spi_mosi, spi_cs0_n, spi_cs1_n, spi_irq;
  logic        imu_valid, ppg_valid;
  logic [15:0] imu_x, imu_y, imu_z, ppg_sample;
  wsh_spi_host i_spi (
    .clk_i        ( clk_spi     ),
    .rst_ni,
    .clear_i      ( soft_rst[0] ),
    `WSH_REG_PORTS(UserSpi),
    .tick0_i      ( tick0       ),
    .tick1_i      ( tick1       ),
    .sck_o        ( spi_sck     ),
    .mosi_o       ( spi_mosi    ),
    .cs0_n_o      ( spi_cs0_n   ),
    .cs1_n_o      ( spi_cs1_n   ),
    .miso_i       ( spi_miso ),
    .imu_valid_o  ( imu_valid   ),
    .imu_x_o      ( imu_x       ),
    .imu_y_o      ( imu_y       ),
    .imu_z_o      ( imu_z       ),
    .ppg_valid_o  ( ppg_valid   ),
    .ppg_sample_o ( ppg_sample  ),
    .irq_o        ( spi_irq     ),
    .clk_need_o   ( spi_need    )
  );

  logic        i2s_sck, i2s_ws, i2s_irq, pcm_valid;
  logic [15:0] pcm;
  wsh_i2s_rx i_i2s (
    .clk_i       ( clk_i2s     ),
    .rst_ni,
    .clear_i     ( soft_rst[3] ),
    `WSH_REG_PORTS(UserI2s),
    .sck_o       ( i2s_sck     ),
    .ws_o        ( i2s_ws      ),
    .sd_i        ( i2s_sd ),
    .pcm_valid_o ( pcm_valid   ),
    .pcm_o       ( pcm         ),
    .irq_o       ( i2s_irq     )
  );

  logic se_irq_imu, se_irq_ppg, evt_wrist, evt_hr, evt_goal;
  wsh_signal_engine i_se (
    .clk_i        ( clk_se      ),
    .rst_ni,
    .clear_i      ( soft_rst[2] ),
    `WSH_REG_PORTS(UserSe),
    .imu_valid_i  ( imu_valid   ),
    .imu_x_i      ( imu_x       ),
    .imu_y_i      ( imu_y       ),
    .imu_z_i      ( imu_z       ),
    .ppg_valid_i  ( ppg_valid   ),
    .ppg_sample_i ( ppg_sample  ),
    .irq_imu_o    ( se_irq_imu  ),
    .irq_ppg_o    ( se_irq_ppg  ),
    .evt_wrist_o  ( evt_wrist   ),
    .evt_hr_o     ( evt_hr      ),
    .evt_goal_o   ( evt_goal    ),
    .clk_need_o   ( se_need     ),
    // debug trace ports are for the block test bench only
    .dbg_valid_o  (), .dbg_ch_o (), .dbg_x_o (), .dbg_hp_o (), .dbg_lp_o (), .dbg_thr_o (),
    .dbg_env_o    (), .dbg_trough_o (), .dbg_peak_o (), .dbg_dt_o (), .dbg_prom_o (),
    .dbg_refr_o   (), .dbg_added_o (), .dbg_walking_o (), .dbg_wrist_o (), .dbg_ibi_acc_o (),
    .dbg_locked_o (), .dbg_hr_irq_o ()
  );

  // VAD + pre-roll ring writer: consumes the I2S PCM stream and masters the
  // user-domain OBI manager port (word writes only, one outstanding).
  // clk_vad is a gated copy of clk_i, so the OBI handshake is synchronous;
  // firmware stops the ring (CTRL.RING_EN=0, RING_WPTR settles) before
  // gating clk_vad (docs/04-vad.md).
  logic        vad_irq, evt_onset, vad_req;
  logic [31:0] vad_addr, vad_wdata;
  wsh_vad i_vad (
    .clk_i            ( clk_vad     ),
    .rst_ni,
    .clear_i          ( soft_rst[4] ),
    `WSH_REG_PORTS(UserVad),
    .pcm_valid_i      ( pcm_valid   ),
    .pcm_i            ( pcm         ),
    .mgr_req_o        ( vad_req     ),
    .mgr_addr_o       ( vad_addr    ),
    .mgr_wdata_o      ( vad_wdata   ),
    .mgr_gnt_i        ( user_mgr_obi_rsp_i.gnt    ),
    .mgr_rvalid_i     ( user_mgr_obi_rsp_i.rvalid ),
    .mgr_err_i        ( user_mgr_obi_rsp_i.r.err  ),
    .irq_o            ( vad_irq     ),
    .clk_need_o       ( vad_need    ),
    .mgr_busy_o,
    .evt_onset_o      ( evt_onset   ),
    // debug trace ports are for the block test bench only
    .dbg_z_valid_o    (), .dbg_z_o (), .dbg_frame_valid_o (), .dbg_energy_o (), .dbg_l_o (),
    .dbg_nf_o         (), .dbg_speech_o (), .dbg_active_o (), .dbg_onset_o (), .dbg_wptr_o (),
    .dbg_onset_ptr_o  ()
  );

  always_comb begin
    user_mgr_obi_req_o         = '0;
    user_mgr_obi_req_o.req     = vad_req;
    user_mgr_obi_req_o.a.addr  = vad_addr;
    user_mgr_obi_req_o.a.we    = 1'b1;
    user_mgr_obi_req_o.a.be    = 4'hF;
    user_mgr_obi_req_o.a.wdata = vad_wdata;
  end

  logic host_wake;
  wsh_pinmux #(
    .GpioCount ( GpioCount )
  ) i_pinmux (
    .clk_i,
    .rst_ni,
    .clear_i     ( 1'b0 ),
    `WSH_REG_PORTS(UserPinmux),
    .gpio_o_i    ( gpio_o_i  ),
    .gpio_oe_i   ( gpio_oe_i ),
    .pad_o       ( gpio_o    ),
    .pad_oe_o    ( gpio_oe_o ),
    .spi_sck_i   ( spi_sck   ),
    .spi_mosi_i  ( spi_mosi  ),
    .spi_cs0_n_i ( spi_cs0_n ),
    .spi_cs1_n_i ( spi_cs1_n ),
    .i2s_sck_i   ( i2s_sck   ),
    .i2s_ws_i    ( i2s_ws    ),
    // [0] wrist raise [1] VAD onset [2] HR range [3] step goal [4] watchdog bark
    .wake_evt_i  ( {wdt_bark, evt_goal, evt_hr, evt_onset, evt_wrist} ),
    .host_wake_o ( host_wake )
  );

  `undef WSH_REG_PORTS

  // Fast interrupt lines 4..9 (docs/regmap.md): AON, SPI, SE_IMU, SE_PPG, I2S, VAD
  always_comb begin
    interrupts_o    = '0;
    interrupts_o[0] = aon_irq;
    interrupts_o[1] = spi_irq;
    interrupts_o[2] = se_irq_imu;
    interrupts_o[3] = se_irq_ppg;
    interrupts_o[4] = i2s_irq;
    interrupts_o[5] = vad_irq;
  end

  logic unused_wake;
  assign unused_wake = host_wake;

endmodule
