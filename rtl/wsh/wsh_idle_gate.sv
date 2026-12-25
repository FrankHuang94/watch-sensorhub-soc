// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Clock gate for logic that is idle most of the time (ADR 0015): the clock runs
// while need_i is high. need_i is a level computed from registers and must be
// high in every cycle at whose end the gated logic would change state; the
// proofs in formal/ check exactly that for each user.
// The gate is always open during reset, in test mode and with force_i
// (CLKCTL.GATE_FORCE, the firmware's way back to an ungated clock).

module wsh_idle_gate (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic testmode_i,
  input  logic force_i,
  input  logic need_i,
  output logic clk_o
);
  tc_clk_gating i_cg (
    .clk_i,
    .en_i      ( need_i | force_i | ~rst_ni ),
    .test_en_i ( testmode_i ),
    .clk_o
  );
endmodule
