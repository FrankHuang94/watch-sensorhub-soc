# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""wsh_signal_engine: bit-exact against model/activity.py and model/ppg.py at
every intermediate stage, on every trace of the Phase 1 evaluation suite, with
IMU and PPG samples interleaved; plus directed tests (saturation, overrun,
coefficient change mid-stream, back-to-back IRQs, CLEAR, step goal)."""
import os
import random
import sys

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, Timer

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, os.path.join(HERE, "../../.."))
from wshtb import R, run, start  # noqa: E402
from model import gen_gait, gen_ppg  # noqa: E402
from model.activity import ActivityModel  # noqa: E402
from model.evaluate import suites  # noqa: E402
from model.ppg import PpgModel  # noqa: E402

QUICK = os.environ.get("WSH_SE_QUICK", "0") == "1"


def s(v, w):
    v = int(v)
    return v - (1 << w) if v >> (w - 1) & 1 else v


class Checker:
    """Collects the RTL debug trace and compares it with the models."""

    def __init__(self, dut):
        self.dut = dut
        self.imu = ActivityModel()
        self.ppg = PpgModel()
        self.exp = {0: [], 1: []}
        self.n = {0: 0, 1: 0}
        self.errors = []
        self.last = {0: None, 1: None}   # last compared model stage dict per channel
        cocotb.start_soon(self._mon())

    def push_imu(self, xyz):
        self.exp[0].append(self.imu.step(*xyz))

    def push_ppg(self, raw):
        r = self.ppg.step(raw)
        if r is not None:
            self.exp[1].append(r)

    async def _mon(self):
        d = self.dut
        while True:
            await RisingEdge(d.dbg_valid_o)          # one wake-up per processed sample
            await Timer(1, unit="ns")
            ch = int(d.dbg_ch_o.value)
            if not self.exp[ch]:
                self.errors.append(f"unexpected output on ch{ch}")
                continue
            e = self.exp[ch].pop(0)
            self.last[ch] = e
            got = {"hp": s(d.dbg_hp_o.value, 18), "lp": s(d.dbg_lp_o.value, 18),
                   "thr": int(d.dbg_thr_o.value), "env": int(d.dbg_env_o.value),
                   "dt": int(d.dbg_dt_o.value), "prom": int(d.dbg_prom_o.value)}
            if ch == 0:
                got.update(mag=s(d.dbg_x_o.value, 18), trough=s(d.dbg_trough_o.value, 18),
                           peak=int(d.dbg_peak_o.value), steps_added=int(d.dbg_added_o.value),
                           step_count=int(d.step_count_q.value), walking=int(d.dbg_walking_o.value),
                           wrist_raise=int(d.dbg_wrist_o.value))
            else:
                got.update(x=s(d.dbg_x_o.value, 18), beat=int(d.dbg_peak_o.value),
                           refr=int(d.dbg_refr_o.value), ibi_acc=int(d.dbg_ibi_acc_o.value),
                           ibi=int(d.last_ibi_q.value), avg_q4=int(d.avg_q.value),
                           locked=int(d.dbg_locked_o.value), bpm_q4=int(d.bpm_q.value),
                           hr_irq=int(d.dbg_hr_irq_o.value))
            bad = {k: (v, e[k]) for k, v in got.items() if e[k] != v}
            if bad and len(self.errors) < 10:
                self.errors.append(f"ch{ch} sample {self.n[ch]}: (rtl, model) {bad}")
            self.n[ch] += 1


async def drive(dut, chk, imu_rows, ppg_raw, rng, gap=(45, 90)):
    """Interleave an IMU trace (50 Hz) with a PPG trace (100 Hz): two PPG samples per
    IMU sample; 10 % of the time an IMU and a PPG sample arrive in the same cycle."""
    n = max(len(imu_rows), (len(ppg_raw) + 1) // 2)
    for i in range(n):
        await FallingEdge(dut.clk_i)
        js = [j for j in (2 * i, 2 * i + 1) if j < len(ppg_raw)]
        if i < len(imu_rows):
            x, y, z = (int(v) for v in imu_rows[i])
            dut.imu_x_i.value, dut.imu_y_i.value, dut.imu_z_i.value = x & 0xFFFF, y & 0xFFFF, z & 0xFFFF
            dut.imu_valid_i.value = 1
            chk.push_imu((x, y, z))
            if js and rng.random() < 0.1:              # same-cycle arrival
                j = js.pop(0)
                dut.ppg_sample_i.value = int(ppg_raw[j])
                dut.ppg_valid_i.value = 1
                chk.push_ppg(int(ppg_raw[j]))
            await FallingEdge(dut.clk_i)
            dut.imu_valid_i.value = 0
            dut.ppg_valid_i.value = 0
        for j in js:
            await Timer(10 * (rng.randint(*gap) // 2), unit="ns")
            await FallingEdge(dut.clk_i)
            dut.ppg_sample_i.value = int(ppg_raw[j])
            dut.ppg_valid_i.value = 1
            chk.push_ppg(int(ppg_raw[j]))
            await FallingEdge(dut.clk_i)
            dut.ppg_valid_i.value = 0
        await Timer(10 * rng.randint(*gap), unit="ns")
    await Timer(2000, unit="ns")


async def setup(dut):
    dut.imu_valid_i.value = 0
    dut.ppg_valid_i.value = 0
    dut.imu_x_i.value = dut.imu_y_i.value = dut.imu_z_i.value = 0
    dut.ppg_sample_i.value = 0
    bus = await start(dut)
    await bus.write(R["SE_CTRL"], 3)
    return bus


def finish(chk, what):
    assert not chk.errors, f"{what}: " + "; ".join(chk.errors[:5])
    assert not chk.exp[0] and not chk.exp[1], f"{what}: RTL produced fewer outputs than the model"
    cocotb.log.info(f"{what}: bit-exact on {chk.n[0]} IMU + {chk.n[1]} PPG samples")


def suite_traces():
    steps, raises, ppg, _, _ = suites(quick=QUICK)
    imu = []
    for kind, seed, cad in steps:
        d = (gen_gait.walk(seed=seed, cadence=cad, run=(kind == "run")) if kind in ("walk", "run")
             else gen_gait.rest(seed=seed) if kind == "rest" else gen_gait.arm_swing(seed=seed))
        imu.append((f"{kind}{cad}/{seed}", d["acc"]))
    for walking, seed in raises:
        imu.append((f"raise{'_walk' if walking else ''}/{seed}", gen_gait.wrist_raises(seed=seed, walking=walking)["acc"]))
    pp = [(f"ppg{b}{'m' if m else ''}/{k}", gen_ppg.ppg(seed=k, bpm=b, motion=m)["raw"]) for b, k, m in ppg]
    return imu, pp


@cocotb.test()
async def test_bit_exact_all_traces(dut):
    """Every Phase 1 suite trace, IMU and PPG interleaved, each pair on a fresh engine."""
    bus = await setup(dut)
    imu, pp = suite_traces()
    rng = random.Random(7)
    tot = [0, 0]
    pairs = max(len(imu), len(pp))
    for p in range(pairs):
        await bus.write(R["SE_CLEAR"], 3)
        await ClockCycles(dut.clk_i, 4)
        chk = Checker(dut)
        name_i, rows = imu[p % len(imu)]
        name_p, raw = pp[p % len(pp)]
        # long rest traces: the first 3 minutes are plenty for the RTL comparison
        await drive(dut, chk, rows[:9000], raw, rng)
        finish(chk, f"{name_i} + {name_p}")
        tot[0] += chk.n[0]
        tot[1] += chk.n[1]
    cocotb.log.info(f"TOTAL bit-exact: {tot[0]} IMU samples, {tot[1]} PPG samples, {pairs} trace pairs")


@cocotb.test()
async def test_saturation_full_scale(dut):
    bus = await setup(dut)
    chk = Checker(dut)
    rng = random.Random(1)
    ext = [-32768, 32767, 0, -1, 1]
    imu = [(rng.choice(ext), rng.choice(ext), rng.choice(ext)) for _ in range(300)]
    imu += [(rng.randint(-32768, 32767), rng.randint(-32768, 32767), rng.randint(-32768, 32767)) for _ in range(300)]
    ppg = [rng.choice([0, 65535]) for _ in range(600)] + [rng.randint(0, 65535) for _ in range(600)]
    await drive(dut, chk, imu, ppg, rng)
    finish(chk, "full-scale and random inputs")


@cocotb.test()
async def test_coefficient_change_mid_stream(dut):
    bus = await setup(dut)
    chk = Checker(dut)
    rng = random.Random(2)
    rows = gen_gait.walk(seed=5, cadence=2.0, dur=30)["acc"]
    raw = gen_ppg.ppg(seed=5, bpm=90, dur=30)["raw"]
    await drive(dut, chk, rows[:500], raw[:1000], rng)
    # new coefficients and thresholds between samples, in both channels and in the model
    new_imu = [-8, 16, 40, 80, 80, 40, 16, -8]
    new_ppg = [10, 20, 30, 68, 68, 30, 20, 10]
    for k in range(4):
        await bus.write(R[f"SE_IMU_FIR{2*k}{2*k+1}"], (new_imu[2*k] & 0xFFF) | ((new_imu[2*k+1] & 0xFFF) << 16))
        await bus.write(R[f"SE_PPG_FIR{2*k}{2*k+1}"], (new_ppg[2*k] & 0xFFF) | ((new_ppg[2*k+1] & 0xFFF) << 16))
    await bus.write(R["SE_IMU_THR_MIN"], 300)
    await bus.write(R["SE_IMU_PK_CFG"], 5 | (2 << 4) | (6 << 8) | (3 << 12))
    await bus.write(R["SE_PPG_THR_MIN"], 24)
    chk.imu.fir.c = list(new_imu)
    chk.ppg.fir.c = list(new_ppg)
    chk.imu.pk.p.thr_min = 300
    chk.imu.pk.p.thr_frac, chk.imu.pk.p.env_attack, chk.imu.pk.p.env_decay, chk.imu.pk.p.drop_shift = 5, 2, 6, 3
    chk.ppg.pk.p.thr_min = 24
    await drive(dut, chk, rows[500:1400], raw[1000:2800], rng)
    finish(chk, "coefficient change mid-stream")


@cocotb.test()
async def test_overrun_and_back_to_back_irqs(dut):
    bus = await setup(dut)
    await bus.write(R["SE_IRQ_EN"], 0xFF)
    # two IMU samples one cycle apart while the first is processed: the second is held,
    # a third arriving while one is still pending overwrites it and flags IMU_OVF
    for v in (1000, 2000, 3000):
        await FallingEdge(dut.clk_i)
        dut.imu_x_i.value = v
        dut.imu_valid_i.value = 1
        await FallingEdge(dut.clk_i)
        dut.imu_valid_i.value = 0
    await ClockCycles(dut.clk_i, 100)
    st = await bus.read(R["SE_IRQ_STATUS"])
    assert st & (1 << 6), f"IMU_OVF expected, IRQ_STATUS={st:#x}"
    assert int(dut.irq_imu_o.value) == 1
    await bus.write(R["SE_IRQ_STATUS"], 0xFF)
    await ClockCycles(dut.clk_i, 2)
    assert int(dut.irq_imu_o.value) == 0 and int(dut.irq_ppg_o.value) == 0
    # back-to-back step IRQs: run a walk and count STEP events with clearing in between
    await bus.write(R["SE_CLEAR"], 3)
    chk = Checker(dut)
    rows = gen_gait.walk(seed=6, cadence=2.2, dur=20)["acc"]
    irq_edges = []

    async def watch():
        prev = 0
        while True:
            await RisingEdge(dut.clk_i)
            v = int(dut.irq_imu_o.value)
            if v and not prev:
                irq_edges.append(1)
            prev = v
    cocotb.start_soon(watch())

    async def clearer():
        while True:
            await ClockCycles(dut.clk_i, 400)
            if int(dut.irq_imu_o.value):
                await bus.write(R["SE_IRQ_STATUS"], 0x07)
    cocotb.start_soon(clearer())
    await drive(dut, chk, rows, [], random.Random(3))
    finish(chk, "walk with IRQ servicing")
    assert len(irq_edges) >= 10, len(irq_edges)
    assert await bus.read(R["SE_IMU_STEP_COUNT"]) == chk.imu.step_count


@cocotb.test()
async def test_registers_goal_clear(dut):
    bus = await setup(dut)
    for name in ("IMU_CFG", "IMU_PK_CFG", "IMU_THR_MIN", "IMU_REFRACTORY", "IMU_STEP_CFG", "IMU_WR_CFG",
                 "IMU_WR_Z", "IMU_WR_LIM", "IMU_FIR01", "IMU_FIR67", "PPG_CFG", "PPG_PK_CFG", "PPG_IBI_CFG",
                 "PPG_REFR_FRAC", "PPG_BPM_NUM", "PPG_HR_RANGE", "PPG_FIR23"):
        assert await bus.read(R[f"SE_{name}"]) == R[f"SE_{name}_RST"], name
    assert await bus.err(0x300) == 1
    # step goal: preset the count just below the goal, walk, expect STEP_GOAL once
    await bus.write(R["SE_IMU_STEP_COUNT"], 95)
    await bus.write(R["SE_IMU_STEP_GOAL"], 100)
    await bus.write(R["SE_IRQ_EN"], 0x2)
    chk = Checker(dut)
    chk.imu.step_count = 95
    goals = []

    async def watch():
        while True:
            await RisingEdge(dut.clk_i)
            if int(dut.evt_goal_o.value):
                goals.append(1)
    cocotb.start_soon(watch())
    await drive(dut, chk, gen_gait.walk(seed=8, cadence=1.8, dur=15)["acc"], [], random.Random(4))
    finish(chk, "step goal")
    assert len(goals) == 1 and (await bus.read(R["SE_IRQ_STATUS"])) & 2
    # CLEAR resets counters; written while busy it is applied at the next idle cycle
    await FallingEdge(dut.clk_i)
    dut.imu_valid_i.value = 1
    await FallingEdge(dut.clk_i)
    dut.imu_valid_i.value = 0
    await ClockCycles(dut.clk_i, 3)
    assert (await bus.read(R["SE_STATUS"])) & 4, "busy"
    await bus.write(R["SE_CLEAR"], 1)
    await ClockCycles(dut.clk_i, 60)
    assert await bus.read(R["SE_IMU_STEP_COUNT"]) == 0
    assert not (await bus.read(R["SE_STATUS"])) & 4


RW_REGS = {  # name: writable mask
    "CTRL": 0x3, "IRQ_EN": 0xFF, "IMU_CFG": 0xF, "IMU_PK_CFG": 0xFFFF, "IMU_THR_MIN": 0x3FFFF,
    "IMU_REFRACTORY": 0xFFF, "IMU_STEP_CFG": 0xFFFFF, "IMU_STEP_GOAL": 0xFFFFFFFF, "IMU_WR_CFG": 0xFFFFF,
    "IMU_WR_Z": 0xFFFFFFFF, "IMU_WR_LIM": 0xFFFFFFFF, "IMU_FIR01": 0x0FFF0FFF, "IMU_FIR23": 0x0FFF0FFF,
    "IMU_FIR45": 0x0FFF0FFF, "IMU_FIR67": 0x0FFF0FFF, "PPG_CFG": 0x3F, "PPG_PK_CFG": 0xFFFF,
    "PPG_THR_MIN": 0x3FFFF, "PPG_REFRACTORY": 0xFFF, "PPG_IBI_CFG": 0xFFFFFFFF, "PPG_REFR_FRAC": 0x1F,
    "PPG_BPM_NUM": 0xFFFFFF, "PPG_HR_RANGE": 0x0FFF0FFF, "PPG_FIR01": 0x0FFF0FFF, "PPG_FIR23": 0x0FFF0FFF,
    "PPG_FIR45": 0x0FFF0FFF, "PPG_FIR67": 0x0FFF0FFF}


@cocotb.test()
async def test_all_registers_and_soft_reset(dut):
    bus = await setup(dut)
    rng = random.Random(9)
    vals = {}
    for name, mask in RW_REGS.items():
        v = rng.getrandbits(32)
        await bus.write(R[f"SE_{name}"], v)
        vals[name] = v & mask
    for name, v in vals.items():
        assert await bus.read(R[f"SE_{name}"]) == v, name
    # byte-masked write only changes the selected byte
    await bus.write(R["SE_IMU_STEP_GOAL"], 0xAABBCCDD, mask=0x0000FF00)
    assert await bus.read(R["SE_IMU_STEP_GOAL"]) == (vals["IMU_STEP_GOAL"] & 0xFFFF00FF) | 0xCC00
    # the soft reset (clkctl SOFT_RST.SE) restores every register and all state
    await FallingEdge(dut.clk_i)
    dut.clear_i.value = 1
    await FallingEdge(dut.clk_i)
    dut.clear_i.value = 0
    for name in RW_REGS:
        assert await bus.read(R[f"SE_{name}"]) == R[f"SE_{name}_RST"], name
    for name in ("IMU_STEP_COUNT", "IMU_WR_COUNT", "PPG_IBI", "PPG_IBI_AVG", "PPG_BPM", "PPG_BEAT_COUNT",
                 "STATUS", "IRQ_STATUS"):
        assert await bus.read(R[f"SE_{name}"]) == 0, name


@cocotb.test()
async def test_result_registers_match_model(dut):
    bus = await setup(dut)
    chk = Checker(dut)
    rng = random.Random(10)
    d = gen_gait.wrist_raises(seed=12, n_events=3)
    await drive(dut, chk, d["acc"][:1200], gen_ppg.ppg(seed=12, bpm=75, dur=30)["raw"][:2400], rng)
    finish(chk, "result registers")
    m, p = chk.imu, chk.ppg
    assert await bus.read(R["SE_IMU_STEP_COUNT"]) == m.step_count
    assert await bus.read(R["SE_IMU_WR_COUNT"]) == m.wr_count and m.wr_count > 0
    assert await bus.read(R["SE_IMU_DBG_MAG"]) == ActivityModel.magnitude(*[int(v) for v in d["acc"][1199]])
    assert s(await bus.read(R["SE_IMU_DBG_LP"]), 32) == chk.last[0]["lp"]
    assert await bus.read(R["SE_IMU_DBG_THR"]) == max(m.pk.p.thr_min, (m.pk.env * m.pk.p.thr_frac) >> 4)
    assert await bus.read(R["SE_PPG_IBI"]) == p.last_ibi and p.last_ibi > 0
    assert await bus.read(R["SE_PPG_IBI_AVG"]) == p.avg_q4
    assert await bus.read(R["SE_PPG_BPM"]) == p.bpm_q4 and abs(p.bpm_q4 / 16 - 75) < 6
    assert await bus.read(R["SE_PPG_BEAT_COUNT"]) == p.beats
    assert await bus.read(R["SE_PPG_DBG_THR"]) == max(p.pk.p.thr_min, (p.pk.env * p.pk.p.thr_frac) >> 4)
    assert s(await bus.read(R["SE_PPG_DBG_LP"]), 32) == chk.last[1]["lp"]
    st = await bus.read(R["SE_STATUS"])
    assert (st >> 1) & 1 == int(p.locked)


@cocotb.test()
async def test_walking_gap_branch(dut):
    """A peak with an out-of-band interval while walking (reachable after a config change)."""
    bus = await setup(dut)
    chk = Checker(dut)
    rng = random.Random(11)
    # found by searching the model: cadence 2.0 Hz, seed 13, STEP_MAX lowered to 26 mid-walk makes a
    # peak arrive with interval > STEP_MAX while the bout timer (counted from the previous
    # peak's later confirmation) has not yet expired
    rows = gen_gait.walk(seed=13, cadence=2.0, dur=20)["acc"]
    await drive(dut, chk, rows[:600], [], rng)
    await bus.write(R["SE_IMU_STEP_CFG"], 26 | (4 << 12) | (1 << 16))   # STEP_MAX 100 -> 26 samples
    chk.imu.p.step_max = 26
    await drive(dut, chk, rows[600:900], [], rng)
    finish(chk, "walking gap branch")


def test_signal_engine():
    run("wsh_signal_engine", "test_signal_engine", ["rtl/wsh/wsh_signal_engine.sv"], HERE,
        extra_args=["--public-flat-rw"] + (["--coverage-line"] if os.environ.get("WSH_COV") else []))
