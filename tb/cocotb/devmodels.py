# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Behavioral device models for cocotb tests (the SoC testbench has SV twins).

SPI devices (IMU, PPG front end): command byte = R/W (bit 7 = read) | 7-bit
address, auto-increment, MSB first, mode 0 or 3 (both sample on the rising
edge and shift on the falling edge).
  IMU: WHO_AM_I @0x0F = 0x6C; OUTX_L..OUTZ_H @0x28-0x2D, little endian; a
       read burst starting at 0x28 latches the next sample of the trace.
  PPG: PART_ID @0x0F = 0x25; sample @0x0C-0x0D, big endian; a read burst
       starting at 0x0C latches the next sample.
I2S microphone: Philips framing; drives a 24-bit word (sample << 8) MSB first
starting one SCK after WS enters its slot, changing SD on falling SCK edges.
"""
import cocotb
from cocotb.triggers import Edge, FallingEdge, First, RisingEdge

IMU_ID, PPG_ID = 0x6C, 0x25


class SpiDevice:
    def __init__(self, cs_n, sck, mosi, miso, kind, samples):
        self.cs_n, self.sck, self.mosi, self.miso = cs_n, sck, mosi, miso
        self.kind = kind                     # "imu" or "ppg"
        self.samples = list(samples)
        self.idx = 0                         # next sample index
        self.regs = {0x0F: IMU_ID if kind == "imu" else PPG_ID}
        self.transactions = 0
        self.log = []                        # (cmd, [bytes in])

    def _latch(self):
        s = self.samples[self.idx % len(self.samples)]
        self.idx += 1
        if self.kind == "imu":
            for k, v in enumerate(s):
                v &= 0xFFFF
                self.regs[0x28 + 2 * k] = v & 0xFF
                self.regs[0x29 + 2 * k] = v >> 8
        else:
            v = int(s) & 0xFFFF
            self.regs[0x0C], self.regs[0x0D] = v >> 8, v & 0xFF

    def start(self):
        cocotb.start_soon(self.run())
        return self

    async def run(self):
        self.miso.value = 0
        while True:
            await FallingEdge(self.cs_n)
            self.transactions += 1
            nbits, inb, cmd, out, addr, rx = 0, 0, None, 0, 0, []
            while True:
                t = await First(RisingEdge(self.sck), RisingEdge(self.cs_n))
                if int(self.cs_n.value):
                    break
                inb = ((inb << 1) | int(self.mosi.value)) & 0xFF
                nbits += 1
                if nbits % 8 == 0:
                    rx.append(inb)
                    if cmd is None:
                        cmd, addr = inb, inb & 0x7F
                        if cmd & 0x80 and ((self.kind == "imu" and addr == 0x28) or
                                           (self.kind == "ppg" and addr == 0x0C)):
                            self._latch()
                    elif not cmd & 0x80:
                        self.regs[addr] = inb
                        addr += 1
                    if cmd & 0x80:
                        out = self.regs.get(addr, 0)
                        addr += 1
                t = await First(FallingEdge(self.sck), RisingEdge(self.cs_n))
                if int(self.cs_n.value):
                    break
                bit = 7 - (nbits % 8)
                self.miso.value = (out >> bit) & 1 if cmd is not None and cmd & 0x80 else 0
            self.log.append((cmd, rx))
            self.miso.value = 0


class I2sMic:
    def __init__(self, sck, ws, sd, samples, right=False):
        self.sck, self.ws, self.sd = sck, ws, sd
        self.samples = list(samples)
        self.right = right
        self.idx = 0
        self.sent = []

    def start(self):
        cocotb.start_soon(self.run())
        return self

    async def run(self):
        self.sd.value = 0
        prev_ws = int(self.ws.value)
        bit = 99
        word = 0
        while True:
            await FallingEdge(self.sck)
            ws = int(self.ws.value)
            if ws != prev_ws and ws == int(self.right):
                word = (int(self.samples[self.idx % len(self.samples)]) & 0xFFFF) << 8
                self.sent.append(self.samples[self.idx % len(self.samples)])
                self.idx += 1
                bit = -1
            prev_ws = ws
            self.sd.value = (word >> (23 - bit)) & 1 if 0 <= bit < 24 else 0
            bit += 1
