# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""wsh_i2s_rx against an I2S microphone model streaming Phase 1 audio."""
import os
import sys

import cocotb
from cocotb.triggers import ClockCycles, RisingEdge, Timer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "../../.."))
from devmodels import I2sMic  # noqa: E402
from wshtb import R, run, start  # noqa: E402
from model import gen_audio  # noqa: E402

AUDIO = [int(v) for v in gen_audio.scene(seed=2, snr_db=10, n_bursts=1)["pcm"][16000:16200]]


def s16(v):
    return v - 0x10000 if v & 0x8000 else v


async def capture(dut, n, out):
    while len(out) < n:
        await RisingEdge(dut.clk_i)
        await Timer(1, unit="ns")
        if int(dut.pcm_valid_o.value):
            out.append(s16(int(dut.pcm_o.value)))


async def config_run(dut, frame64, right, div, n):
    dut.sd_i.value = 0
    bus = await start(dut)
    mic = I2sMic(dut.sck_o, dut.ws_o, dut.sd_i, AUDIO, right=right).start()
    got = []
    await bus.write(R["I2S_CTRL"], (div << 8) | (frame64 << 2) | (int(right) << 1) | 1)
    await capture(dut, n, got)
    return bus, mic, got


@cocotb.test()
async def test_stream_all_framings(dut):
    for frame64 in (1, 0):
        for right in (False, True):
            for div in (2, 5):
                bus, mic, got = await config_run(dut, frame64, right, div, 12)
                # the first slot may be partial (enable mid-frame): compare from the first full one
                k = mic.sent.index(got[1]) if got[1] in mic.sent else -1
                assert k >= 0 and got[1:] == mic.sent[k:k + len(got) - 1], (frame64, right, div, got, mic.sent[:14])


@cocotb.test()
async def test_ws_and_sck_rates(dut):
    bus, mic, got = await config_run(dut, 1, False, 23, 2)
    # count SCK rising edges in one WS period
    n, ws0 = 0, int(dut.ws_o.value)
    while int(dut.ws_o.value) == ws0:
        await RisingEdge(dut.sck_o)
    ws1 = int(dut.ws_o.value)
    while int(dut.ws_o.value) == ws1:
        await RisingEdge(dut.sck_o)
        n += 1
    while int(dut.ws_o.value) != ws1:
        await RisingEdge(dut.sck_o)
        n += 1
    assert n == 64, n
    assert await bus.read(R["I2S_CTRL"]) == (23 << 8) | 0b101


@cocotb.test()
async def test_fifo_watermark_overflow(dut):
    dut.sd_i.value = 0
    bus = await start(dut)
    mic = I2sMic(dut.sck_o, dut.ws_o, dut.sd_i, AUDIO).start()
    await bus.write(R["I2S_FIFO_WM"], 4)
    await bus.write(R["I2S_IRQ_EN"], 0x3)
    await bus.write(R["I2S_CTRL"], (2 << 8) | (1 << 2) | 1)
    got = []
    cocotb.start_soon(capture(dut, 12, got))
    for _ in range(4000):
        await ClockCycles(dut.clk_i, 10)
        if (await bus.read(R["I2S_STATUS"])) & 0xF >= 4:
            break
    assert (await bus.read(R["I2S_IRQ_STATUS"])) & 1 and int(dut.irq_o.value) == 1
    # FIFO returns the stream in order, sign-extended
    vals = [await bus.read(R["I2S_RXDATA"]) for _ in range(4)]
    vals = [v - (1 << 32) if v & 0x80000000 else v for v in vals]
    assert vals == got[:4], (vals, got[:8])
    # let it overflow
    await ClockCycles(dut.clk_i, 2 * 3 * 64 * 12)
    st = await bus.read(R["I2S_STATUS"])
    assert st & 0x10 and (await bus.read(R["I2S_IRQ_STATUS"])) & 2
    assert await bus.read(R["I2S_SAMPLE_COUNT"]) >= 12
    await bus.write(R["I2S_IRQ_STATUS"], 2)
    assert not (await bus.read(R["I2S_STATUS"])) & 0x10
    assert await bus.err(0x80) == 1


def test_i2s_rx():
    run("wsh_i2s_rx", "test_i2s_rx", ["rtl/wsh/wsh_i2s_rx.sv"], os.path.dirname(__file__))
