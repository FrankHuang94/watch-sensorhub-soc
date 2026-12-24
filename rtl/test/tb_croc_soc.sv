// Copyright 2024 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Authors:
// - Philippe Sauter <phsauter@iis.ee.ethz.ch>
// - Enrico Zelioli <ezelioli@iis.ee.ethz.ch>

`define TRACE_WAVE

module tb_croc_soc #(
  parameter int unsigned GpioCount = 32
);

  import tb_croc_pkg::*;

  // Signals fully controlled by the VIP
  // use VIP functions/tasks to manipulate these signals
  logic rst_n;
  logic sys_clk;
  logic ref_clk;

  logic jtag_tck;
  logic jtag_trst_n;
  logic jtag_tms;
  logic jtag_tdi;
  logic jtag_tdo;

  logic uart_rx;
  logic uart_tx;

  // Signals partially controlled by the VIP
  logic [GpioCount-1:0] gpio_in;
  logic [GpioCount-1:0] gpio_out;
  logic [GpioCount-1:0] gpio_out_en;

  // Signals controlled by the testbench

  /////////////////////////////
  //  Command Line Arguments //
  /////////////////////////////

  string binary_path;

  initial begin
    // $value$plusargs defines what to look for (here +binary=...)
    if ($value$plusargs("binary=%s", binary_path)) begin
      $display("Running program: %s", binary_path);
    end else begin
      $display("No binary path provided. Running helloworld.");
      binary_path = "../sw/bin/helloworld.hex";
    end
  end

  ////////////
  //  VIP   //
  ////////////
  // Verification IP
  // - drives clocks and resets
  // - provides helper tasks and functions for JTAG, namely:
  //   - jtag_load_hex: loads a hex file into the DUT's memory
  //   - jtag_write_reg32: write 32-bit value to DUT
  //   - jtag_read_reg32: read 32-bit value from DUT
  //   - jtag_halt / jtag_resume: control core execution
  //   - jtag_wait_for_eoc: wait for end of code execution (core writes non-zero to status register)
  // - prints UART output to console (you can also write via uart_write_byte)
  // - internal GPIO loopback for helloworld test

  // WSH-1 sensor models on the pinmux pads (gpio20-27): SPI IMU on CS0, SPI PPG on CS1,
  // I2S microphone. They drive MISO (gpio22) and SD (gpio27); all other inputs come
  // from the VIP.
  logic [GpioCount-1:0] vip_gpio_in;
  logic imu_miso, ppg_miso, mic_sd;
  wsh_spi_dev_model #(.KIND(0), .FILE("../rtl/test/data/imu.hex"), .N(64), .NAME("imu")) i_imu (
    .cs_n_i ( gpio_out[23] ), .sck_i ( gpio_out[20] ), .mosi_i ( gpio_out[21] ), .miso_o ( imu_miso ));
  wsh_spi_dev_model #(.KIND(1), .FILE("../rtl/test/data/ppg.hex"), .N(64), .NAME("ppg")) i_ppg (
    .cs_n_i ( gpio_out[24] ), .sck_i ( gpio_out[20] ), .mosi_i ( gpio_out[21] ), .miso_o ( ppg_miso ));
  wsh_i2s_mic_model #(.FILE("../rtl/test/data/audio.hex"), .N(2048), .NAME("mic")) i_mic (
    .sck_i ( gpio_out[25] ), .ws_i ( gpio_out[26] ), .sd_o ( mic_sd ));
  always_comb begin
    gpio_in     = vip_gpio_in;
    gpio_in[22] = (!gpio_out[23] & imu_miso) | (!gpio_out[24] & ppg_miso);
    gpio_in[27] = mic_sd;
  end

  croc_vip #(
    .GpioCount ( GpioCount )
  ) i_vip (
    .rst_no        ( rst_n       ),
    .sys_clk_o     ( sys_clk     ),
    .ref_clk_o     ( ref_clk     ),
    .jtag_tck_o    ( jtag_tck    ),
    .jtag_trst_no  ( jtag_trst_n ),
    .jtag_tms_o    ( jtag_tms    ),
    .jtag_tdi_o    ( jtag_tdi    ),
    .jtag_tdo_i    ( jtag_tdo    ),
    .uart_rx_o     ( uart_rx     ),
    .uart_tx_i     ( uart_tx     ),
    .gpio_out_en_i ( gpio_out_en ),
    .gpio_out_i    ( gpio_out    ),
    .gpio_in_o     ( vip_gpio_in )
  );

  // WSH-1 Phase 5: sleep and wake-latency monitor for sw/wsh/hub.c (RTL only)
  `ifndef TARGET_NETLIST_YOSYS
  wsh_tb_monitor i_wsh_mon (
    .clk_i       ( sys_clk ),
    .core_busy_i ( i_croc_soc.i_croc.core_busy_o ),
    .evt_i       ( {i_croc_soc.i_user.wdt_bark, i_croc_soc.i_user.evt_goal, i_croc_soc.i_user.evt_hr,
                    i_croc_soc.i_user.evt_onset, i_croc_soc.i_user.evt_wrist} ),
    .irq_i       ( {i_croc_soc.i_user.interrupts_o[0], i_croc_soc.i_user.interrupts_o[2],
                    i_croc_soc.i_user.interrupts_o[3], i_croc_soc.i_user.interrupts_o[5],
                    i_croc_soc.i_user.interrupts_o[2]} ),
    .wake_pad_i  ( gpio_out[28] ),
    .win_i       ( gpio_out[0]  ),
    .isr_i       ( gpio_out[1]  )
  );
  `endif

  ////////////
  //  DUT   //
  ////////////

  `ifdef TARGET_NETLIST_ROUTED
  // WSH-1 Phase 7: the routed chip (openroad/out/croc.v, pads included), driven
  // through its pins. The testbench drives only the pins the device models feed
  // (SPI MISO gpio22, I2S SD gpio27) and reads every other pad as an output.
  // The simulation ignores timing: it checks the routed netlist's logic (every
  // buffer, hold and clock-tree cell layout added), not its delays.
  wire [GpioCount-1:0] gpio_pad;
  localparam logic [GpioCount-1:0] TbDrives = (GpioCount'(1) << 22) | (GpioCount'(1) << 27);
  // +gpio_loopback: gpio3:0 back to gpio7:4, which test_gpio expects (croc_vip does it in RTL runs)
  bit gpio_loop;
  initial gpio_loop = $test$plusargs("gpio_loopback") != 0;
  for (genvar i = 0; i < GpioCount; i++) begin : gen_pad
    assign gpio_pad[i] = (TbDrives[i] || (gpio_loop && i inside {[4:7]})) ? gpio_in[i] : 1'bz;
    assign gpio_out[i] = gpio_pad[i];
  end
  assign gpio_out_en = ~TbDrives;
  int unsigned hb_tck, hb_tdo, hb_clk;
  always @(posedge jtag_tck) hb_tck++;
  always @(jtag_tdo) hb_tdo++;
  always @(posedge sys_clk) hb_clk++;
  initial if ($test$plusargs("heartbeat")) forever begin
    #100us;
    $display("@%t | [TB] heartbeat: sys_clk %0d, tck %0d, tdo changes %0d, rst_n %b trst %b tms %b",
             $time, hb_clk, hb_tck, hb_tdo, rst_n, jtag_trst_n, jtag_tms);
  end
  croc_chip i_croc_chip (
    .clk_i         ( sys_clk     ),
    .rst_ni        ( rst_n       ),
    .ref_clk_i     ( ref_clk     ),
    .testmode_i    ( 1'b0        ),
    .status_o      (             ),
    .jtag_tck_i    ( jtag_tck    ),
    .jtag_tdi_i    ( jtag_tdi    ),
    .jtag_tdo_o    ( jtag_tdo    ),
    .jtag_tms_i    ( jtag_tms    ),
    .jtag_trst_ni  ( jtag_trst_n ),
    .uart_rx_i     ( uart_rx     ),
    .gpio0_io      ( gpio_pad[0] ),
    .gpio1_io      ( gpio_pad[1] ),
    .gpio2_io      ( gpio_pad[2] ),
    .gpio3_io      ( gpio_pad[3] ),
    .gpio4_io      ( gpio_pad[4] ),
    .gpio5_io      ( gpio_pad[5] ),
    .gpio6_io      ( gpio_pad[6] ),
    .gpio7_io      ( gpio_pad[7] ),
    .gpio8_io      ( gpio_pad[8] ),
    .gpio9_io      ( gpio_pad[9] ),
    .gpio10_io      ( gpio_pad[10] ),
    .gpio11_io      ( gpio_pad[11] ),
    .gpio12_io      ( gpio_pad[12] ),
    .gpio13_io      ( gpio_pad[13] ),
    .gpio14_io      ( gpio_pad[14] ),
    .gpio15_io      ( gpio_pad[15] ),
    .gpio16_io      ( gpio_pad[16] ),
    .gpio17_io      ( gpio_pad[17] ),
    .gpio18_io      ( gpio_pad[18] ),
    .gpio19_io      ( gpio_pad[19] ),
    .gpio20_io      ( gpio_pad[20] ),
    .gpio21_io      ( gpio_pad[21] ),
    .gpio22_io      ( gpio_pad[22] ),
    .gpio23_io      ( gpio_pad[23] ),
    .gpio24_io      ( gpio_pad[24] ),
    .gpio25_io      ( gpio_pad[25] ),
    .gpio26_io      ( gpio_pad[26] ),
    .gpio27_io      ( gpio_pad[27] ),
    .gpio28_io      ( gpio_pad[28] ),
    .gpio29_io      ( gpio_pad[29] ),
    .gpio30_io      ( gpio_pad[30] ),
    .gpio31_io      ( gpio_pad[31] ),
    .uart_tx_o     ( uart_tx     )
  );
  `else
  `ifdef TARGET_NETLIST_YOSYS
  \croc_soc$croc_chip.i_croc_soc i_croc_soc (
  `else
  croc_soc #(
    .GpioCount ( GpioCount )
  ) i_croc_soc (
  `endif
    .clk_i         ( sys_clk     ),
    .rst_ni        ( rst_n       ),
    .ref_clk_i     ( ref_clk     ),
    .testmode_i    ( 1'b0        ),
    .status_o      (             ),
    .jtag_tck_i    ( jtag_tck    ),
    .jtag_tdi_i    ( jtag_tdi    ),
    .jtag_tdo_o    ( jtag_tdo    ),
    .jtag_tms_i    ( jtag_tms    ),
    .jtag_trst_ni  ( jtag_trst_n ),
    .uart_rx_i     ( uart_rx     ),
    .uart_tx_o     ( uart_tx     ),
    .gpio_i        ( gpio_in     ),
    .gpio_o        ( gpio_out    ),
    .gpio_out_en_o ( gpio_out_en )
  );
  `endif

  /////////////////
  //  Testbench  //
  /////////////////

  logic [31:0] tb_data;

  initial begin
    $timeformat(-9, 0, "ns", 12); // 1: scale (ns=-9), 2: decimals, 3: suffix, 4: print-field width

    // wait for reset
    #ClkPeriodSys;

    #1us;
    if ($isunknown(jtag_tdo)) begin
      $fatal(1, "[JTAG] Output is unknown (X) after reset");
    end

    // init jtag
    i_vip.jtag_init();

    // write test value to sram
    i_vip.jtag_write_reg32(SramBaseAddr, 32'h1234_5678, 1'b1);

    // load binary to sram
    i_vip.jtag_load_hex(binary_path);

    // wake core from WFI by writing to CLINT msip
    $display("@%t | [CORE] Waking core via CLINT msip", $time);
    i_vip.jtag_write_reg32(ClintBaseAddr, 32'h1);

    // halt core
    i_vip.jtag_halt();

    // resume core
    i_vip.jtag_resume();

    // wait for non-zero return value (written into core status register)
    `ifdef TARGET_NETLIST_ROUTED
    // WSH-1 Phase 9, +wdt_bite (test_wsh_wdt): the bite resets the debug module too, and a flat
    // netlist has no signals to look at. Do what a real JTAG host would: see the debug module drop
    // out, connect again, wake the boot ROM and carry on polling. Pins only.
    if ($test$plusargs("wdt_bite")) begin
      automatic dm::dmcontrol_t dmcontrol;
      do i_vip.jtag_dbg.read_dmi_exp_backoff(dm::DMControl, dmcontrol);
      while (dmcontrol.dmactive);
      $display("@%t | [TB] watchdog bite: debug module reset, reconnecting", $time);
      i_vip.jtag_init();
      i_vip.jtag_write_reg32(ClintBaseAddr, 32'h1);
    end
    `endif
    $display("@%t | [CORE] Wait for end of code...", $time);
    i_vip.jtag_wait_for_eoc(tb_data);

    // finish simulation
    repeat(50) @(posedge sys_clk);
    $finish();
  end

  // WSH-1 Phase 5 (sw/test/test_wsh_wdt.c): a watchdog bite resets the whole SoC,
  // the debug module included, so JTAG can no longer wake the core or poll for
  // the end of the test. After a bite the testbench wakes the boot ROM itself
  // (the CLINT software interrupt the JTAG host would raise) and reads
  // CORESTATUS directly; it reports in the JTAG host's words so every test
  // runner (scripts/regress.sh, Croc's .github/scripts/run_tests.sh) works.
  // The synthesized netlist keeps this hierarchy (yosys/out/netlist_debug.v), with
  // CORESTATUS split into one wire per bit; the flattened routed netlist does not,
  // so there the JTAG host reconnects instead (+wdt_bite, above).
  `ifndef TARGET_NETLIST_ROUTED
  logic [31:0] wsh_core_status;
  `ifdef TARGET_NETLIST_YOSYS
  assign wsh_core_status = {
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_31_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_30_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_29_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_28_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_27_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_26_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_25_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_24_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_23_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_22_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_21_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_20_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_19_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_18_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_17_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_16_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_15_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_14_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_13_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_12_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_11_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_10_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_9_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_8_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_7_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_6_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_5_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_4_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_3_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_2_,
      i_croc_soc.i_croc.i_soc_ctrl.core_status_q_1_, i_croc_soc.i_croc.i_soc_ctrl.core_status_q_0_
  };
  `else
  assign wsh_core_status = i_croc_soc.i_croc.i_soc_ctrl.core_status_q;
  `endif
  initial begin
    @(posedge i_croc_soc.wdt_rst_q);
    $display("@%t | [TB] watchdog bite: SoC reset", $time);
    @(negedge i_croc_soc.wdt_rst_q);
    repeat (100) @(posedge sys_clk);
    force i_croc_soc.i_croc.clint_software_irq = 1'b1;
    repeat (20) @(posedge sys_clk);
    release i_croc_soc.i_croc.clint_software_irq;
    wait (wsh_core_status[0]);
    if (wsh_core_status[31:1] == 0)
      $display("@%t | [JTAG] Simulation finished: SUCCESS (after a watchdog reset; CORESTATUS read by the testbench)",
               $time);
    else
      $display("@%t | [JTAG] Simulation finished: FAIL (return code 0x%0h, after a watchdog reset)", $time,
               wsh_core_status[31:1]);
    repeat (50) @(posedge sys_clk);
    $finish();
  end
  `endif

  // WSH-1 Phase 6: switching activity for power analysis (gate-level netlist,
  // built with --trace-saif). +saif=<file> records every net of the chip while the
  // firmware holds gpio0 high (sw/wsh/power.h), then ends the simulation.
  `ifdef TARGET_NETLIST_YOSYS
  string saif_file;
  initial if ($value$plusargs("saif=%s", saif_file)) begin
    wait (gpio_out[0] === 1'b1);
    @(posedge sys_clk);
    $display("@%t | [TB] SAIF window start -> %s", $time, saif_file);
    $dumpfile(saif_file);
    `ifdef TARGET_NETLIST_ROUTED
    $dumpvars(0, i_croc_chip);
    `else
    $dumpvars(0, i_croc_soc);
    `endif
    fork
      forever begin #5ms; $display("@%t | [TB] SAIF window running", $time); end
    join_none
    wait (gpio_out[0] === 1'b0);
    $dumpflush;
    $display("@%t | [TB] SAIF window end", $time);
    $finish();
  end
  `endif

  ////////////////
  //  Waveform  //
  ////////////////
  // start waveform dump at time 0, independent of stimuli
  // WSH-1: +nowave skips the dump (long firmware runs would write GBs of VCD)
  initial begin
    `ifdef TRACE_WAVE
      if (!$test$plusargs("nowave")) begin
        $dumpfile("croc.vcd");
        $dumpvars(1, i_croc_soc);
      end
    `endif
  end

  // flush waveform dump when simulation ends
  final begin
    `ifdef TRACE_WAVE
      $dumpflush;
    `endif
  end

endmodule
