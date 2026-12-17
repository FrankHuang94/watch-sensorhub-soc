# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""wsh_spi_host against IMU and PPG device models streaming Phase 1 traces."""
import os
import sys

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, Timer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "../../.."))
from devmodels import IMU_ID, PPG_ID, SpiDevice  # noqa: E402
from wshtb import R, run, start  # noqa: E402
from model import gen_gait, gen_ppg  # noqa: E402

IMU_TRACE = [tuple(int(v) for v in row) for row in gen_gait.walk(seed=3, dur=4)["acc"][:60]]
PPG_TRACE = [int(v) for v in gen_ppg.ppg(seed=3, dur=2)["raw"][:60]]


async def setup(dut, mode3=0, div=4):
    dut.tick0_i.value = 0
    dut.tick1_i.value = 0
    dut.miso_i.value = 0
    bus = await start(dut)
    imu = SpiDevice(dut.cs0_n_o, dut.sck_o, dut.mosi_o, dut.miso_i, "imu", IMU_TRACE).start()
    # both devices share MISO in this bench: only the selected one drives it
    ppg = SpiDevice(dut.cs1_n_o, dut.sck_o, dut.mosi_o, dut.miso_i, "ppg", PPG_TRACE).start()
    await bus.write(R["SPI_CTRL"], (div << 8) | (mode3 << 1) | 1)
    return bus, imu, ppg


async def manual(bus, dut, cs, tx, keep=False):
    for b in tx:
        await bus.write(R["SPI_TXDATA"], b)
    await bus.write(R["SPI_CMD"], (cs & 1) | ((len(tx) - 1) << 8) | (int(keep) << 12))
    for _ in range(20000):
        await ClockCycles(dut.clk_i, 8)
        if not (await bus.read(R["SPI_STATUS"])) & 1:
            break
    rx = []
    while (await bus.read(R["SPI_STATUS"]) >> 16) & 0xF:
        rx.append(await bus.read(R["SPI_RXDATA"]))
    return rx


async def tick(dut, which):
    await FallingEdge(dut.clk_i)
    getattr(dut, f"tick{which}_i").value = 1
    await FallingEdge(dut.clk_i)
    getattr(dut, f"tick{which}_i").value = 0


@cocotb.test()
async def test_read_ids_all_modes(dut):
    for mode3 in (0, 1):
        for div in (0, 3, 4, 9):              # 0 is clamped to the minimum half period
            bus, imu, ppg = await setup(dut, mode3, div)
            await ClockCycles(dut.clk_i, 2)
            assert int(dut.sck_o.value) == mode3, "SCK idle level"
            rx = await manual(bus, dut, 0, [0x8F, 0x00])
            assert rx[1] == IMU_ID, (mode3, div, rx)
            rx = await manual(bus, dut, 1, [0x8F, 0x00])
            assert rx[1] == PPG_ID, (mode3, div, rx)
            assert int(dut.cs0_n_o.value) == 1 and int(dut.cs1_n_o.value) == 1
            irq = await bus.read(R["SPI_IRQ_STATUS"])
            assert irq & 1, "DONE"


@cocotb.test()
async def test_write_then_read_and_keep_cs(dut):
    bus, imu, ppg = await setup(dut)
    await manual(bus, dut, 0, [0x10, 0xAB, 0xCD])          # write 2 regs at 0x10
    rx = await manual(bus, dut, 0, [0x90, 0, 0])
    assert rx[1:] == [0xAB, 0xCD]
    n0 = imu.transactions
    await manual(bus, dut, 0, [0x90], keep=True)            # command, CS stays low
    assert int(dut.cs0_n_o.value) == 0
    rx = await manual(bus, dut, 0, [0, 0])                  # data in a second CMD
    assert rx == [0xAB, 0xCD] and imu.transactions == n0 + 1
    assert int(dut.cs0_n_o.value) == 1


@cocotb.test()
async def test_auto_sample_streams_traces(dut):
    bus, imu, ppg = await setup(dut, div=3)
    got_imu, got_ppg = [], []

    async def mon():
        while True:
            await RisingEdge(dut.clk_i)
            await Timer(1, unit="ns")
            if int(dut.imu_valid_o.value):
                got_imu.append(tuple(int(getattr(dut, f"imu_{a}_o").value) for a in "xyz"))
            if int(dut.ppg_valid_o.value):
                got_ppg.append(int(dut.ppg_sample_o.value))
    cocotb.start_soon(mon())
    await bus.write(R["SPI_CTRL"], (3 << 8) | (1 << 16) | (1 << 17) | 1)
    for k in range(12):
        if k == 5:                                   # both channels in the same cycle
            await FallingEdge(dut.clk_i)
            dut.tick0_i.value = 1
            dut.tick1_i.value = 1
            await FallingEdge(dut.clk_i)
            dut.tick0_i.value = 0
            dut.tick1_i.value = 0
        else:
            if k % 2 == 0:
                await tick(dut, 0)
            await tick(dut, 1)
        await ClockCycles(dut.clk_i, 900)            # > a 7-byte + a 3-byte transfer at div 3 (~700 cycles)
    exp_imu = [tuple(v & 0xFFFF for v in s) for s in IMU_TRACE[:len(got_imu)]]
    assert len(got_imu) == 7 and got_imu == exp_imu, (got_imu, exp_imu)
    assert len(got_ppg) == 12 and got_ppg == PPG_TRACE[:12]
    assert await bus.read(R["SPI_AUTO0_COUNT"]) == 7
    assert await bus.read(R["SPI_AUTO1_COUNT"]) == 12
    xy = await bus.read(R["SPI_AUTO0_LAST_XY"])
    assert (xy & 0xFFFF, xy >> 16) == exp_imu[-1][:2]
    assert await bus.read(R["SPI_AUTO0_LAST_Z"]) == exp_imu[-1][2]
    assert await bus.read(R["SPI_AUTO1_LAST"]) == PPG_TRACE[11]
    assert (await bus.read(R["SPI_IRQ_STATUS"])) & 4 == 0, "no overrun expected"


@cocotb.test()
async def test_overrun_and_manual_arbitration(dut):
    bus, imu, ppg = await setup(dut, div=3)
    await bus.write(R["SPI_IRQ_EN"], 0x7)
    await bus.write(R["SPI_CTRL"], (3 << 8) | (1 << 16) | 1)
    await tick(dut, 0)
    await ClockCycles(dut.clk_i, 20)
    await tick(dut, 0)                               # while the first read is running
    await ClockCycles(dut.clk_i, 2)
    assert (await bus.read(R["SPI_IRQ_STATUS"])) & 4, "AUTO_OVF"
    assert int(dut.irq_o.value) == 1
    # a manual transfer queued during auto-sampling waits and then completes
    await tick(dut, 0)
    rx = await manual(bus, dut, 1, [0x8F, 0])
    assert rx[1] == PPG_ID
    await bus.write(R["SPI_IRQ_STATUS"], 0x7)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_o.value) == 0


@cocotb.test()
async def test_fifo_limits_and_big_endian(dut):
    bus, imu, ppg = await setup(dut)
    for b in range(9):
        await bus.write(R["SPI_TXDATA"], b)
    assert (await bus.read(R["SPI_STATUS"]) >> 8) & 0xF == 8          # 9th byte dropped
    await bus.write(R["SPI_IRQ_EN"], 0x2)
    await bus.write(R["SPI_CMD"], 7 << 8)                               # 8 bytes, CS0
    await ClockCycles(dut.clk_i, 1200)
    assert (await bus.read(R["SPI_STATUS"]) >> 16) & 0xF == 8
    assert (await bus.read(R["SPI_IRQ_STATUS"])) & 2, "RX_FULL"
    # IMU in big-endian mode: bytes swap within each word
    await bus.write(R["SPI_AUTO0_CFG"], 0xA8 | (6 << 8) | (1 << 12))
    await bus.write(R["SPI_CTRL"], (4 << 8) | (1 << 16) | 1)
    await tick(dut, 0)
    await ClockCycles(dut.clk_i, 1200)
    s = IMU_TRACE[imu.idx - 1]
    swap = lambda v: ((v & 0xFF) << 8) | ((v >> 8) & 0xFF)   # noqa: E731
    xy = await bus.read(R["SPI_AUTO0_LAST_XY"])
    assert xy & 0xFFFF == swap(s[0] & 0xFFFF)
    assert await bus.err(0x100) == 1


def test_spi_host():
    run("wsh_spi_host", "test_spi_host", ["rtl/wsh/wsh_spi_host.sv"], os.path.dirname(__file__))
