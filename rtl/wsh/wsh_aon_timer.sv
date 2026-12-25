// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// wsh_aon_timer: always-on timer. A prescaler turns the system clock into a base
// tick (1 kHz at 50 MHz by default). From the base tick it derives
//   - COUNT, a free-running 32-bit counter with a compare IRQ,
//   - tick0 / tick1, single-cycle sample ticks that pace the SPI auto-sampler,
//   - a watchdog: IRQ ("bark") and a reset request ("bite") if not kicked.
// Real watches run this from a 32.768 kHz RTC domain; here it shares clk_sys.

module wsh_aon_timer import wsh_regs_pkg::*; (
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
  // outputs
  output logic        tick0_o,
  output logic        tick1_o,
  output logic        irq_o,
  input  logic        wdt_cause_i,  // the last SoC reset was a watchdog bite (croc_soc)
  output logic        wdt_bark_o,   // one-cycle event (also latched in IRQ_STATUS)
  output logic        wdt_bite_o    // reset request, held until reset
);

  localparam logic [15:0] KickKey = 16'h5EED;

  logic [3:0]  ctrl_q;              // [0] EN [1] TICK0_EN [2] TICK1_EN [3] WDT_EN
  logic [19:0] prescale_q, pre_cnt_q;
  logic [31:0] count_q, cmp_q;
  logic [15:0] t0_per_q, t1_per_q, t0_cnt_q, t1_cnt_q;
  logic [31:0] bark_q, bite_q, wdt_cnt_q;
  logic [1:0]  irq_status_q, irq_en_q;
  logic        barked_q, bite_q_r;
  logic        tick0_q, tick1_q, bark_evt_q;

  wire wr = reg_req_i & reg_we_i;
  wire base_tick = ctrl_q[0] && (pre_cnt_q == prescale_q);

  function automatic logic [31:0] upd(input logic [31:0] q, input logic [31:0] d, input logic [31:0] m);
    return (q & ~m) | (d & m);
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ctrl_q       <= AON_CTRL_RST[3:0];
      prescale_q   <= AON_PRESCALE_RST[19:0];
      pre_cnt_q    <= '0;
      count_q      <= '0;
      cmp_q        <= AON_CMP_RST;
      t0_per_q     <= AON_TICK0_PERIOD_RST[15:0];
      t1_per_q     <= AON_TICK1_PERIOD_RST[15:0];
      t0_cnt_q     <= '0;
      t1_cnt_q     <= '0;
      bark_q       <= AON_WDT_BARK_RST;
      bite_q       <= AON_WDT_BITE_RST;
      wdt_cnt_q    <= '0;
      irq_status_q <= '0;
      irq_en_q     <= '0;
      barked_q     <= 1'b0;
      bite_q_r     <= 1'b0;
      tick0_q      <= 1'b0;
      tick1_q      <= 1'b0;
      bark_evt_q   <= 1'b0;
    end else if (clear_i) begin
      ctrl_q       <= AON_CTRL_RST[3:0];
      pre_cnt_q    <= '0;
      count_q      <= '0;
      t0_cnt_q     <= '0;
      t1_cnt_q     <= '0;
      wdt_cnt_q    <= '0;
      irq_status_q <= '0;
      barked_q     <= 1'b0;
      tick0_q      <= 1'b0;
      tick1_q      <= 1'b0;
      bark_evt_q   <= 1'b0;
    end else begin
      logic [1:0] irq_set, irq_clr;
      irq_set    = '0;
      tick0_q    <= 1'b0;
      tick1_q    <= 1'b0;
      bark_evt_q <= 1'b0;

      // ---- prescaler and derived counters
      if (!ctrl_q[0])      pre_cnt_q <= '0;
      else if (base_tick)  pre_cnt_q <= '0;
      else                 pre_cnt_q <= pre_cnt_q + 20'd1;

      if (base_tick) begin
        count_q <= count_q + 32'd1;
        if (count_q + 32'd1 == cmp_q) irq_set[0] = 1'b1;
        if (ctrl_q[1]) begin
          if (t0_cnt_q == t0_per_q) begin t0_cnt_q <= '0; tick0_q <= 1'b1; end
          else                            t0_cnt_q <= t0_cnt_q + 16'd1;
        end
        if (ctrl_q[2]) begin
          if (t1_cnt_q == t1_per_q) begin t1_cnt_q <= '0; tick1_q <= 1'b1; end
          else                            t1_cnt_q <= t1_cnt_q + 16'd1;
        end
        if (ctrl_q[3]) begin
          wdt_cnt_q <= wdt_cnt_q + 32'd1;
          if (!barked_q && wdt_cnt_q + 32'd1 >= bark_q) begin
            barked_q   <= 1'b1;
            bark_evt_q <= 1'b1;
            irq_set[1] = 1'b1;
          end
          if (wdt_cnt_q + 32'd1 >= bite_q) bite_q_r <= 1'b1;
        end
      end
      if (!ctrl_q[1]) t0_cnt_q <= '0;
      if (!ctrl_q[2]) t1_cnt_q <= '0;

      // ---- register writes
      if (wr) begin
        unique case (reg_addr_i)
          AON_CTRL:         ctrl_q     <= (ctrl_q & ~reg_wmask_i[3:0]) | (reg_wdata_i[3:0] & reg_wmask_i[3:0]);
          AON_PRESCALE:     prescale_q <= (prescale_q & ~reg_wmask_i[19:0]) | (reg_wdata_i[19:0] & reg_wmask_i[19:0]);
          AON_CMP:          cmp_q      <= upd(cmp_q, reg_wdata_i, reg_wmask_i);
          AON_TICK0_PERIOD: t0_per_q   <= (t0_per_q & ~reg_wmask_i[15:0]) | (reg_wdata_i[15:0] & reg_wmask_i[15:0]);
          AON_TICK1_PERIOD: t1_per_q   <= (t1_per_q & ~reg_wmask_i[15:0]) | (reg_wdata_i[15:0] & reg_wmask_i[15:0]);
          AON_WDT_BARK:     bark_q     <= upd(bark_q, reg_wdata_i, reg_wmask_i);
          AON_WDT_BITE:     bite_q     <= upd(bite_q, reg_wdata_i, reg_wmask_i);
          AON_IRQ_EN:       irq_en_q   <= (irq_en_q & ~reg_wmask_i[1:0]) | (reg_wdata_i[1:0] & reg_wmask_i[1:0]);
          AON_WDT_KICK: if (reg_wdata_i[15:0] == KickKey && &reg_wmask_i[15:0]) begin
            wdt_cnt_q <= '0;
            barked_q  <= 1'b0;
          end
          default: ;
        endcase
        // disabling the watchdog also restarts it
        if (reg_addr_i == AON_CTRL && reg_wmask_i[3] && !reg_wdata_i[3]) begin
          wdt_cnt_q <= '0;
          barked_q  <= 1'b0;
        end
      end
      irq_clr = (wr && reg_addr_i == AON_IRQ_STATUS) ? (reg_wdata_i[1:0] & reg_wmask_i[1:0]) : '0;
      irq_status_q <= (irq_status_q & ~irq_clr) | irq_set;
    end
  end

  assign tick0_o    = tick0_q;
  assign tick1_o    = tick1_q;
  assign wdt_bark_o = bark_evt_q;
  assign wdt_bite_o = bite_q_r;
  assign irq_o      = |(irq_status_q & irq_en_q);

  always_comb begin
    reg_rdata_o = '0;
    reg_err_o   = 1'b0;
    unique case (reg_addr_i)
      AON_CTRL:         reg_rdata_o = {28'b0, ctrl_q};
      AON_PRESCALE:     reg_rdata_o = {12'b0, prescale_q};
      AON_COUNT:        reg_rdata_o = count_q;
      AON_CMP:          reg_rdata_o = cmp_q;
      AON_TICK0_PERIOD: reg_rdata_o = {16'b0, t0_per_q};
      AON_TICK1_PERIOD: reg_rdata_o = {16'b0, t1_per_q};
      AON_WDT_BARK:     reg_rdata_o = bark_q;
      AON_WDT_BITE:     reg_rdata_o = bite_q;
      AON_WDT_KICK:     reg_rdata_o = '0;
      AON_WDT_COUNT:    reg_rdata_o = wdt_cnt_q;
      AON_IRQ_STATUS:   reg_rdata_o = {30'b0, irq_status_q};
      AON_IRQ_EN:       reg_rdata_o = {30'b0, irq_en_q};
      AON_RST_CAUSE:    reg_rdata_o = {31'b0, wdt_cause_i};
      default:          reg_err_o   = reg_req_i;
    endcase
  end

endmodule
