# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""wsh_aon_timer: prescaler, tick periods (cycle-exact), compare IRQ, watchdog."""
import os
import sys

import cocotb
from cocotb.triggers import ClockCycles, RisingEdge, Timer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wshtb import R, run, start  # noqa: E402


async def edges(sig, clk, cycles):
    """Cycle indices (relative) at which sig is 1, sampled after each rising edge."""
    out = []
    for c in range(cycles):
        await RisingEdge(clk)
        await Timer(1, unit="ns")
        if int(sig.value):
            out.append(c)
    return out


@cocotb.test()
async def test_reset_values(dut):
    bus = await start(dut)
    for reg in ("CTRL", "PRESCALE", "CMP", "TICK0_PERIOD", "TICK1_PERIOD", "WDT_BARK", "WDT_BITE"):
        assert await bus.read(R[f"AON_{reg}"]) == R[f"AON_{reg}_RST"], reg
    assert await bus.err(0x100) == 1


@cocotb.test()
async def test_reset_cause(dut):
    bus = await start(dut)
    for level in (0, 1):
        dut.wdt_cause_i.value = level
        assert await bus.read(R["AON_RST_CAUSE"]) == level
        await bus.write(R["AON_RST_CAUSE"], 1 - level)      # read-only
        assert await bus.read(R["AON_RST_CAUSE"]) == level


@cocotb.test()
async def test_ticks_are_cycle_exact(dut):
    bus = await start(dut)
    pre, p0, p1 = 9, 4, 2                 # base tick every 10 cycles; tick0 every 5, tick1 every 3 base ticks
    await bus.write(R["AON_PRESCALE"], pre)
    await bus.write(R["AON_TICK0_PERIOD"], p0)
    await bus.write(R["AON_TICK1_PERIOD"], p1)
    await bus.write(R["AON_CTRL"], 0b0111)
    t0 = cocotb.start_soon(edges(dut.tick0_o, dut.clk_i, 400))
    t1 = cocotb.start_soon(edges(dut.tick1_o, dut.clk_i, 400))
    e0, e1 = await t0, await t1
    assert all(b - a == (pre + 1) * (p0 + 1) for a, b in zip(e0, e0[1:])), e0
    assert all(b - a == (pre + 1) * (p1 + 1) for a, b in zip(e1, e1[1:])), e1
    assert len(e0) >= 7 and len(e1) >= 13
    c = await bus.read(R["AON_COUNT"])
    assert 38 <= c <= 44, c
    # disabling tick0 stops it
    await bus.write(R["AON_CTRL"], 0b0101)
    assert await edges(dut.tick0_o, dut.clk_i, 200) == []


@cocotb.test()
async def test_compare_irq(dut):
    bus = await start(dut)
    await bus.write(R["AON_PRESCALE"], 3)
    await bus.write(R["AON_CMP"], 25)
    await bus.write(R["AON_IRQ_EN"], 1)
    await bus.write(R["AON_CTRL"], 1)
    await ClockCycles(dut.clk_i, 4 * 20)
    assert int(dut.irq_o.value) == 0
    await ClockCycles(dut.clk_i, 4 * 8)
    assert int(dut.irq_o.value) == 1
    assert await bus.read(R["AON_IRQ_STATUS"]) & 1
    await bus.write(R["AON_IRQ_STATUS"], 1)
    await ClockCycles(dut.clk_i, 1)
    assert int(dut.irq_o.value) == 0


@cocotb.test()
async def test_watchdog(dut):
    bus = await start(dut)
    await bus.write(R["AON_PRESCALE"], 1)        # base tick every 2 cycles
    await bus.write(R["AON_WDT_BARK"], 20)
    await bus.write(R["AON_WDT_BITE"], 40)
    await bus.write(R["AON_IRQ_EN"], 2)
    await bus.write(R["AON_CTRL"], 0b1001)
    # kicking with the key keeps it quiet; a wrong key does not kick
    for _ in range(5):
        await ClockCycles(dut.clk_i, 30)
        await bus.write(R["AON_WDT_KICK"], 0x5EED)
    assert int(dut.irq_o.value) == 0 and int(dut.wdt_bite_o.value) == 0
    await bus.write(R["AON_WDT_KICK"], 0x1234)
    barks = cocotb.start_soon(edges(dut.wdt_bark_o, dut.clk_i, 120))
    b = await barks
    assert len(b) == 1, b                        # one bark event
    assert int(dut.irq_o.value) == 1
    assert int(dut.wdt_bite_o.value) == 1         # bite after 40 base ticks
    assert await bus.read(R["AON_WDT_COUNT"]) >= 40


def test_aon_timer():
    run("wsh_aon_timer", "test_aon_timer", ["rtl/wsh/wsh_aon_timer.sv"], os.path.dirname(__file__))
