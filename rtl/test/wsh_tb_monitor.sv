// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Testbench-only monitor for the Phase 5 hub demo (sw/wsh/hub.c). Measures, in
// clock cycles and independently of the firmware:
//  - CPU sleep: cycles inside the measurement window (gpio0 high) in which the
//    core reports not busy (CVE2 core_busy_o low = asleep in wfi);
//  - wake latency per detector event: event pulse -> HOST_WAKE pad, -> interrupt
//    line, -> core leaves sleep, -> first instruction of the C handler (gpio1).
// Samples on the falling clock edge, so values settled at the rising edge are read.
// Prints "[MON] ..." lines that scripts/check_hub.py parses.

module wsh_tb_monitor (
  input logic       clk_i,
  input logic       core_busy_i,
  input logic [4:0] evt_i,      // [0] wrist [1] VAD onset [2] HR range [3] step goal [4] WDT bark
  input logic [4:0] irq_i,      // the interrupt line each event raises
  input logic       wake_pad_i, // gpio28 HOST_WAKE (active high)
  input logic       win_i,      // gpio0: measurement window
  input logic       isr_i       // gpio1: inside the interrupt handler
);
  localparam string Names[5] = '{"WRIST", "ONSET", "HR", "GOAL", "BARK"};
  localparam longint Timeout = 200000;

  longint cyc = 0, win_cyc = 0, sleep_cyc = 0;
  logic   win_q = 1'b0, isr_q = 1'b0, busy_q = 1'b1, pad_q = 1'b0;

  // per event source: cycle of the event and of each response (-1 = not yet)
  longint t_evt[5], d_pad[5], d_irq[5], d_wake[5], d_isr[5];
  logic   pend[5], pad_was[5], slept[5];

  initial for (int s = 0; s < 5; s++) pend[s] = 1'b0;

  function automatic void report(int s);
    $display("[MON] EV %s cyc=%0d pad=%0d irq=%0d wake=%0d isr=%0d", Names[s], t_evt[s], d_pad[s], d_irq[s],
             d_wake[s], d_isr[s]);
  endfunction

  always @(negedge clk_i) begin
    cyc++;
    if (win_i) begin
      win_cyc++;
      if (!core_busy_i) sleep_cyc++;
    end
    if (win_q && !win_i)
      $display("[MON] WINDOW cycles=%0d sleep=%0d asleep_permille=%0d", win_cyc, sleep_cyc,
               (sleep_cyc * 1000) / (win_cyc > 0 ? win_cyc : 1));

    for (int s = 0; s < 5; s++) begin
      if (pend[s]) begin
        if (d_pad[s] < 0 && wake_pad_i && !pad_was[s]) d_pad[s] = cyc - t_evt[s];
        if (d_irq[s] < 0 && irq_i[s]) d_irq[s] = cyc - t_evt[s];
        if (d_wake[s] < 0 && slept[s] && core_busy_i && !busy_q) d_wake[s] = cyc - t_evt[s];
        if (d_isr[s] < 0 && isr_i && !isr_q) d_isr[s] = cyc - t_evt[s];
        if (d_isr[s] >= 0 || cyc - t_evt[s] > Timeout) begin
          report(s);
          pend[s] = 1'b0;
        end
      end
      if (evt_i[s] && !pend[s]) begin
        pend[s]    = 1'b1;
        t_evt[s]   = cyc;
        pad_was[s] = pad_q;          // HOST_WAKE already high: no new edge to time (-1)
        slept[s]   = !core_busy_i;   // core asleep when the event happened
        d_pad[s]   = -1; d_irq[s] = -1; d_isr[s] = -1;
        d_wake[s]  = slept[s] ? -1 : 0;
        if (wake_pad_i && !pad_q) d_pad[s] = 0;
        if (irq_i[s]) d_irq[s] = 0;
      end
    end
    win_q  = win_i;
    isr_q  = isr_i;
    busy_q = core_busy_i;
    pad_q  = wake_pad_i;
  end
endmodule
