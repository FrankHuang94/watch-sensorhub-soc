// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Behavioral SPI sensor model for the SoC testbench (twin of tb/cocotb/devmodels.py).
// Command byte = R/W (bit 7 = read) | 7-bit address, auto-increment, mode 0/3.
//   KIND 0 (IMU): WHO_AM_I @0x0F = 0x6C, x/y/z little endian @0x28-0x2D
//   KIND 1 (PPG): PART_ID  @0x0F = 0x25, sample big endian @0x0C-0x0D
// A read burst starting at the data address latches the next trace sample from FILE.

module wsh_spi_dev_model #(
  parameter int unsigned KIND = 0,
  parameter string       FILE = "",
  parameter int unsigned N    = 64,
  // run-time override: +<NAME>_file=<hex> +<NAME>_n=<samples> (up to MaxN)
  parameter string       NAME = "",
  parameter int unsigned MaxN = 16384
) (
  input  logic cs_n_i,
  input  logic sck_i,
  input  logic mosi_i,
  output logic miso_o
);
  localparam int unsigned Words = (KIND == 0) ? 3 : 1;
  logic [15:0] mem [MaxN*Words];
  string       file;
  int unsigned n;
  logic [7:0]  regs [128];
  int unsigned nbits, idx, addr;
  logic [7:0]  inb, cmd, outb;
  logic        have_cmd;

  initial begin
    for (int i = 0; i < 128; i++) regs[i] = 8'h00;
    regs[8'h0F] = (KIND == 0) ? 8'h6C : 8'h25;
    file = FILE;
    n    = N;
    if (NAME != "") begin
      void'($value$plusargs({NAME, "_file=%s"}, file));
      void'($value$plusargs({NAME, "_n=%d"}, n));
    end
    if (n > MaxN) $fatal(1, "%s: %0d samples > MaxN %0d", NAME, n, MaxN);
    $readmemh(file, mem, 0, n * Words - 1);
    idx    = 0;
    miso_o = 1'b0;
  end

  task automatic latch_sample();
    if (KIND == 0) begin
      for (int k = 0; k < 3; k++) begin
        regs[8'h28 + 2*k] = mem[(idx % n)*3 + k][7:0];
        regs[8'h29 + 2*k] = mem[(idx % n)*3 + k][15:8];
      end
    end else begin
      regs[8'h0C] = mem[idx % n][15:8];
      regs[8'h0D] = mem[idx % n][7:0];
    end
    idx++;
  endtask

  always @(negedge cs_n_i) begin
    nbits    = 0;
    have_cmd = 1'b0;
    miso_o   = 1'b0;
  end

  always @(posedge sck_i) if (!cs_n_i) begin
    inb = {inb[6:0], mosi_i};
    nbits++;
    if (nbits % 8 == 0) begin
      if (!have_cmd) begin
        have_cmd = 1'b1;
        cmd      = inb;
        addr     = int'(inb[6:0]);
        if (cmd[7] && ((KIND == 0 && addr == 'h28) || (KIND == 1 && addr == 'h0C))) latch_sample();
      end else if (!cmd[7]) begin
        regs[addr[6:0]] = inb;
        addr++;
      end
      if (cmd[7]) begin
        outb = regs[addr[6:0]];
        addr++;
      end
    end
  end

  always @(negedge sck_i) if (!cs_n_i) begin
    miso_o = (have_cmd && cmd[7]) ? outb[7 - (nbits % 8)] : 1'b0;
  end

  always @(posedge cs_n_i) miso_o = 1'b0;
endmodule
