# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""wsh_clkctl: gate enables, soft-reset pulses, ID/VERSION, bus errors."""
import os
import sys

import cocotb
from cocotb.triggers import ClockCycles, RisingEdge, Timer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wshtb import R, run, start  # noqa: E402


async def count_edges(sig, cycles_clk, clk):
    n = 0
    prev = int(sig.value)
    for _ in range(cycles_clk * 4):
        await Timer(2.5, unit="ns")
        v = int(sig.value)
        n += int(v == 1 and prev == 0)
        prev = v
    return n


@cocotb.test()
async def test_id_version_and_errors(dut):
    dut.testmode_i.value = 0
    bus = await start(dut)
    assert await bus.read(R["CLKCTL_ID"]) == 0x57534831
    assert await bus.read(R["CLKCTL_VERSION"]) == R["CLKCTL_VERSION_RST"]
    assert await bus.err(0x40) == 1
    assert await bus.err(R["CLKCTL_ID"]) == 0


@cocotb.test()
async def test_clock_gates(dut):
    dut.testmode_i.value = 0
    bus = await start(dut)
    gates = {"clk_spi_o": 0, "clk_se_o": 2, "clk_i2s_o": 3, "clk_vad_o": 4}
    for name in gates:
        assert await count_edges(getattr(dut, name), 10, dut.clk_i) == 0, f"{name} runs after reset"
    for name, bit in gates.items():
        await bus.write(R["CLKCTL_CLK_EN"], 1 << bit)
        await ClockCycles(dut.clk_i, 2)
        for other, b in gates.items():
            n = await count_edges(getattr(dut, other), 10, dut.clk_i)
            assert (n >= 9) == (b == bit), f"{other} edges={n} with only {name} enabled"
    # AON bit 1 is not gateable: writes to it read back 0
    await bus.write(R["CLKCTL_CLK_EN"], 0xFFFFFFFF)
    assert await bus.read(R["CLKCTL_CLK_EN"]) == 0x1D
    # testmode forces all clocks on
    await bus.write(R["CLKCTL_CLK_EN"], 0)
    dut.testmode_i.value = 1
    await ClockCycles(dut.clk_i, 2)
    assert await count_edges(dut.clk_se_o, 10, dut.clk_i) >= 9


@cocotb.test()
async def test_soft_reset_pulse(dut):
    dut.testmode_i.value = 0
    bus = await start(dut)
    seen = []

    async def mon():
        while True:
            await RisingEdge(dut.clk_i)
            await Timer(1, unit="ns")
            seen.append(int(dut.soft_rst_o.value))
    cocotb.start_soon(mon())
    await bus.write(R["CLKCTL_SOFT_RST"], 0b10101)
    await ClockCycles(dut.clk_i, 4)
    assert seen.count(0b10101) == 1 and all(v in (0, 0b10101) for v in seen)
    assert await bus.read(R["CLKCTL_SOFT_RST"]) == 0


def test_clkctl():
    run("wsh_clkctl", "test_clkctl", ["rtl/wsh/wsh_clkctl.sv"], os.path.dirname(__file__))
