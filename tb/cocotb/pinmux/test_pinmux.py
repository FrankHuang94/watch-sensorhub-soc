# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""wsh_pinmux: pad ownership per group, host-wake sources, W1C, polarity, SW force."""
import os
import random
import sys

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge, Timer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wshtb import R, run, start  # noqa: E402

SPI_PINS = {20: "spi_sck_i", 21: "spi_mosi_i", 23: "spi_cs0_n_i", 24: "spi_cs1_n_i"}
I2S_PINS = {25: "i2s_sck_i", 26: "i2s_ws_i"}


def bit(v, i):
    return (int(v) >> i) & 1


async def setup(dut):
    for s in list(SPI_PINS.values()) + list(I2S_PINS.values()):
        getattr(dut, s).value = 0
    dut.wake_evt_i.value = 0
    dut.gpio_o_i.value = 0
    dut.gpio_oe_i.value = 0
    return await start(dut)


@cocotb.test()
async def test_pad_ownership(dut):
    bus = await setup(dut)
    rng = random.Random(1)
    for en in range(8):
        await bus.write(R["PINMUX_EN"], en)
        for _ in range(20):
            go, goe = rng.getrandbits(32), rng.getrandbits(32)
            dut.gpio_o_i.value, dut.gpio_oe_i.value = go, goe
            fv = {s: rng.getrandbits(1) for s in list(SPI_PINS.values()) + list(I2S_PINS.values())}
            for s, v in fv.items():
                getattr(dut, s).value = v
            await Timer(1, unit="ns")
            po, poe = dut.pad_o.value, dut.pad_oe_o.value
            for p in range(32):
                if en & 1 and p in SPI_PINS:
                    assert bit(po, p) == fv[SPI_PINS[p]] and bit(poe, p) == 1
                elif en & 1 and p == 22:
                    assert bit(poe, p) == 0                       # MISO is an input
                elif en & 2 and p in I2S_PINS:
                    assert bit(po, p) == fv[I2S_PINS[p]] and bit(poe, p) == 1
                elif en & 2 and p == 27:
                    assert bit(poe, p) == 0                       # SD is an input
                elif en & 4 and p == 28:
                    assert bit(poe, p) == 1
                else:
                    assert bit(po, p) == bit(go, p) and bit(poe, p) == bit(goe, p), f"pad {p} en={en}"


@cocotb.test()
async def test_host_wake(dut):
    bus = await setup(dut)
    await bus.write(R["PINMUX_EN"], 4)

    async def pulse(i):
        await FallingEdge(dut.clk_i)
        dut.wake_evt_i.value = 1 << i
        await FallingEdge(dut.clk_i)
        dut.wake_evt_i.value = 0
        await ClockCycles(dut.clk_i, 2)

    # an event latches in STATUS even when its source is disabled, but does not wake
    await pulse(1)
    assert await bus.read(R["PINMUX_WAKE_STATUS"]) == 0b10
    assert int(dut.host_wake_o.value) == 0
    # enabling the source asserts wake (status already latched)
    await bus.write(R["PINMUX_WAKE_SRC_EN"], 0b10)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.host_wake_o.value) == 1 and bit(dut.pad_o.value, 28) == 1
    # W1C of another bit does nothing; of this bit clears
    await bus.write(R["PINMUX_WAKE_STATUS"], 0b01)
    assert await bus.read(R["PINMUX_WAKE_STATUS"]) == 0b10
    await bus.write(R["PINMUX_WAKE_STATUS"], 0b10)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.host_wake_o.value) == 0
    # every source, latency <= 2 cycles from the event to the pin
    await bus.write(R["PINMUX_WAKE_SRC_EN"], 0x1F)
    for i in range(5):
        await FallingEdge(dut.clk_i)
        dut.wake_evt_i.value = 1 << i
        await FallingEdge(dut.clk_i)
        dut.wake_evt_i.value = 0
        await FallingEdge(dut.clk_i)
        assert bit(dut.pad_o.value, 28) == 1, f"source {i} did not wake within 2 cycles"
        await bus.write(R["PINMUX_WAKE_STATUS"], 0x1F)
        await ClockCycles(dut.clk_i, 2)
    # polarity: active low
    await bus.write(R["PINMUX_WAKE_CTRL"], 0)
    await ClockCycles(dut.clk_i, 2)
    assert bit(dut.pad_o.value, 28) == 1
    # software force
    await bus.write(R["PINMUX_WAKE_CTRL"], (1 << 8) | 1)
    await ClockCycles(dut.clk_i, 2)
    assert bit(dut.pad_o.value, 28) == 1 and int(dut.host_wake_o.value) == 1
    assert await bus.read(R["PINMUX_WAKE_CTRL"]) == 0x101
    assert await bus.err(0x10) == 1


@cocotb.test()
async def test_clear(dut):
    bus = await setup(dut)
    await FallingEdge(dut.clk_i)
    dut.wake_evt_i.value = 0x1F
    await FallingEdge(dut.clk_i)
    dut.wake_evt_i.value = 0
    assert await bus.read(R["PINMUX_WAKE_STATUS"]) == 0x1F
    await FallingEdge(dut.clk_i)
    dut.clear_i.value = 1
    await FallingEdge(dut.clk_i)
    dut.clear_i.value = 0
    assert await bus.read(R["PINMUX_WAKE_STATUS"]) == 0


def test_pinmux():
    run("wsh_pinmux", "test_pinmux", ["rtl/wsh/wsh_pinmux.sv"], os.path.dirname(__file__))
