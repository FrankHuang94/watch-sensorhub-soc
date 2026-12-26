# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""wsh_clkctl: gate enables, automatic gates, soft-reset pulses, ID/VERSION, bus errors."""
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
    bus = await begin(dut)
    assert await bus.read(R["CLKCTL_ID"]) == 0x57534831
    assert await bus.read(R["CLKCTL_VERSION"]) == R["CLKCTL_VERSION_RST"]
    assert await bus.err(0x40) == 1
    assert await bus.err(R["CLKCTL_ID"]) == 0


async def begin(dut):
    dut.testmode_i.value = 0
    for name in ("bus_awake_i", "spi_need_i", "se_need_i", "vad_need_i"):
        getattr(dut, name).value = 0
    return await start(dut)


async def running(dut):
    """the gated clocks that toggle on every cycle; none may run only part of the time"""
    await ClockCycles(dut.clk_i, 2)
    on = set()
    for name in GATES:
        n = await count_edges(getattr(dut, name), 10, dut.clk_i)
        assert n == 0 or n >= 9, f"{name}: {n} edges in 10 cycles"
        if n:
            on.add(name)
    return on


GATES = {"clk_spi_o": 0, "clk_se_o": 2, "clk_i2s_o": 3, "clk_vad_o": 4}
NEED = {"clk_spi_o": "spi_need_i", "clk_se_o": "se_need_i", "clk_vad_o": "vad_need_i"}


@cocotb.test()
async def test_clock_gates(dut):
    """CLK_EN is the master switch; the I2S clock follows it alone, the others also need a reason"""
    bus = await begin(dut)
    assert await running(dut) == set(), "a clock runs after reset"
    # every reason present, blocks switched on one at a time
    dut.bus_awake_i.value = 1
    for need in NEED.values():
        getattr(dut, need).value = 1
    await bus.write(R["CLKCTL_GATE_FORCE"], 0x3FF)
    assert await running(dut) == set(), "a clock runs with CLK_EN = 0"
    for name, bit in GATES.items():
        await bus.write(R["CLKCTL_CLK_EN"], 1 << bit)
        assert await running(dut) == {name}
    # AON bit 1 is not gateable: writes to it read back 0
    await bus.write(R["CLKCTL_CLK_EN"], 0xFFFFFFFF)
    assert await bus.read(R["CLKCTL_CLK_EN"]) == 0x1D
    # testmode forces all clocks on
    await bus.write(R["CLKCTL_CLK_EN"], 0)
    dut.testmode_i.value = 1
    assert await running(dut) == set(GATES)


@cocotb.test()
async def test_automatic_gates(dut):
    """with CLK_EN set, SPI, SE and VAD run only for work, a register access or GATE_FORCE (ADR 0015)"""
    bus = await begin(dut)
    await bus.write(R["CLKCTL_CLK_EN"], 0x1D)
    assert await running(dut) == {"clk_i2s_o"}
    for name, need in NEED.items():
        getattr(dut, need).value = 1
        assert await running(dut) == {"clk_i2s_o", name}
        getattr(dut, need).value = 0
    dut.bus_awake_i.value = 1
    assert await running(dut) == set(GATES)
    dut.bus_awake_i.value = 0
    for name in NEED:
        await bus.write(R["CLKCTL_GATE_FORCE"], 1 << GATES[name])
        assert await running(dut) == {"clk_i2s_o", name}
    await bus.write(R["CLKCTL_GATE_FORCE"], 0)
    # the request opens the gate for the very next edge and a single cycle gives a single edge
    await RisingEdge(dut.clk_i)
    await Timer(1, unit="ns")
    dut.spi_need_i.value = 1
    edges = cocotb.start_soon(count_edges(dut.clk_spi_o, 5, dut.clk_i))
    await RisingEdge(dut.clk_i)
    await Timer(1, unit="ns")
    dut.spi_need_i.value = 0
    assert await edges == 1


@cocotb.test()
async def test_gate_registers(dut):
    """PERIPH_EN and GATE_FORCE: reset values, masks and outputs"""
    bus = await begin(dut)
    assert await bus.read(R["CLKCTL_PERIPH_EN"]) == 7 and int(dut.periph_clk_en_o.value) == 7
    for v in range(8):
        await bus.write(R["CLKCTL_PERIPH_EN"], 0xFFFFFFF8 | v)
        await Timer(1, unit="ns")
        assert await bus.read(R["CLKCTL_PERIPH_EN"]) == v and int(dut.periph_clk_en_o.value) == v
    assert await bus.read(R["CLKCTL_GATE_FORCE"]) == 0
    for v, cpu, sbus in ((0xFFFFFFFF, 1, 1), (0x100, 1, 0), (0x200, 0, 1), (0, 0, 0)):
        await bus.write(R["CLKCTL_GATE_FORCE"], v)
        assert await bus.read(R["CLKCTL_GATE_FORCE"]) == v & 0x315
        assert (int(dut.force_cpu_o.value), int(dut.force_bus_o.value)) == (cpu, sbus)


@cocotb.test()
async def test_soft_reset_pulse(dut):
    bus = await begin(dut)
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
