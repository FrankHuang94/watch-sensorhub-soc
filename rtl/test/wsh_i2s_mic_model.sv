// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Behavioral I2S microphone (twin of tb/cocotb/devmodels.py I2sMic): Philips
// framing, drives a 24-bit word (sample << 8) MSB first starting one SCK after
// WS enters its slot, changing SD on falling SCK edges. Samples come from FILE.

module wsh_i2s_mic_model #(
  parameter string       FILE  = "",
  parameter int unsigned N     = 256,
  parameter string       NAME  = "",      // run-time override: +<NAME>_file= +<NAME>_n=
  parameter int unsigned MaxN  = 262144,
  parameter bit          RIGHT = 1'b0
) (
  input  logic sck_i,
  input  logic ws_i,
  output logic sd_o
);
  logic [15:0] mem [MaxN];
  string       file;
  int unsigned n;
  int          idx, bitn;
  logic        prev_ws;
  logic [23:0] word;

  initial begin
    file = FILE;
    n    = N;
    if (NAME != "") begin
      void'($value$plusargs({NAME, "_file=%s"}, file));
      void'($value$plusargs({NAME, "_n=%d"}, n));
    end
    if (n > MaxN) $fatal(1, "%s: %0d samples > MaxN %0d", NAME, n, MaxN);
    $readmemh(file, mem, 0, n - 1);
    idx = 0; bitn = 99; prev_ws = 1'b0; sd_o = 1'b0; word = '0;
  end

  always @(negedge sck_i) begin
    if (ws_i != prev_ws && ws_i == RIGHT) begin
      word = {mem[idx % n], 8'h00};
      idx++;
      bitn = -1;
    end
    prev_ws = ws_i;
    sd_o = (bitn >= 0 && bitn < 24) ? word[23 - bitn] : 1'b0;
    bitn++;
  end
endmodule
