// Copyright 2026 WSH-1 contributors
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Behavioral SPI NOR flash for the boot test (mode 0): the common commands
//   0x9F read ID, 0x03 read, 0xB9 power-down, 0xAB release from power-down.
// Erased bytes read 0xFF. Plusargs:
//   +flash=<hex>         contents from address 0, one byte per line; without it the flash is erased
//   +flash_missing=<0|1> no chip on the board: MISO rests at this level
//   +flash_flip=<n>      invert the lowest bit of byte n
//   +flash_flips=<n>     ... only during the first n reads (a disturbance that goes away)
//   +flash_asleep        the chip starts in power-down

module wsh_spi_flash_model #(
  parameter int unsigned Size = 32768
) (
  input  logic cs_n_i,
  input  logic sck_i,
  input  logic mosi_i,
  output logic miso_o
);
  localparam logic [23:0] Id = 24'hEF4015;

  logic [7:0]  mem [Size];
  string       file;
  bit          missing, asleep;
  logic        rest_level;
  int          flip;
  int unsigned flips, reads, nbits, addr;
  logic [31:0] inw;
  logic [7:0]  cmd, outb;

  initial begin
    for (int i = 0; i < Size; i++) mem[i] = 8'hFF;
    if ($value$plusargs("flash=%s", file)) $readmemh(file, mem);
    rest_level = 1'b0;
    missing    = $value$plusargs("flash_missing=%b", rest_level) != 0;
    if ($value$plusargs("flash_flip=%d", flip) == 0) flip = -1;
    if ($value$plusargs("flash_flips=%d", flips) == 0) flips = 32'hFFFFFFFF;
    asleep = $test$plusargs("flash_asleep") != 0;
    reads  = 0;
    miso_o = rest_level;
  end

  function automatic logic [7:0] byte_at(input int unsigned a);
    logic [7:0] b;
    b = mem[a % Size];
    if (flip == int'(a) && reads <= flips) b[0] = ~b[0];
    return b;
  endfunction

  always @(negedge cs_n_i) begin
    nbits = 0;
    if (sck_i) $error("[FLASH] selected while SCK is high (mode 0 expected)");
  end

  always @(posedge cs_n_i) if (!missing) begin
    miso_o = rest_level;
    if (nbits >= 8 && cmd == 8'hB9) asleep = 1'b1;
    if (nbits >= 8 && cmd == 8'hAB) asleep = 1'b0;
  end

  always @(posedge sck_i) if (!cs_n_i && !missing) begin
    inw = {inw[30:0], mosi_i};
    nbits++;
    if (nbits == 8) begin
      cmd = inw[7:0];
      if (!(cmd inside {8'h9F, 8'h03, 8'hB9, 8'hAB})) $error("[FLASH] unknown command 0x%02x", cmd);
    end
    if (nbits == 32 && cmd == 8'h03 && !asleep) begin
      addr = int'(inw[23:0]);
      reads++;
    end
  end

  always @(negedge sck_i) if (!cs_n_i && !missing && !asleep && nbits >= 8) begin
    if (cmd == 8'h9F && nbits < 32) miso_o = Id[31 - nbits];
    if (cmd == 8'h03 && nbits >= 32) begin
      if (nbits % 8 == 0) begin
        outb = byte_at(addr);
        addr++;
      end
      miso_o = outb[7 - (nbits % 8)];
    end
  end
endmodule
