# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""wsh_vad: bit-exact against model/vad.py (VAD frames + mu-law/PCM pre-roll ring)
on every audio trace of the Phase 1 evaluation suite, accuracy computed from the
RTL's own onsets, plus directed tests (per-sample filter output, saturation,
registers, soft reset, ring wrap, bus error, buffer overflow, config changes)."""
import json
import os
import random
import sys
from multiprocessing import Pool
from pathlib import Path

import cocotb
import numpy as np
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, Timer

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, os.path.join(HERE, "../../.."))
from wshtb import ROOT, R, run, start  # noqa: E402
from model import gen_audio  # noqa: E402
from model.evaluate import suites  # noqa: E402
from model.vad import FRAME, PrerollRing, VadModel, VadParams, run_system  # noqa: E402

QUICK = os.environ.get("WSH_VAD_QUICK", "0") == "1"
SHARD = os.environ.get("WSH_VAD_SHARD")          # "k/n": run traces i % n == k (full suite on n CPUs)
VEC = ROOT / ("build/vad_vectors_quick" if QUICK else "build/vad_vectors")
RING_BASE = 0x10002000
FIELDS = ("energy", "L", "nf", "speech", "active", "onset", "wptr", "onset_ptr")


# ----------------------------------------------------------------------------- vectors
def trace_list():
    _, _, _, vad, noise = suites(quick=QUICK)
    out = [("scene", a) for a in vad] + [("noise", a) for a in noise]
    return out


def make_vector(args):
    i, (kind, a) = args
    if kind == "scene":
        nk, snr, seed, nb = a
        d = gen_audio.scene(seed=seed, noise_kind=nk, snr_db=snr, n_bursts=nb)
        name = f"{nk}@{snr}dB/{seed}"
    else:
        nk, dbfs, steps, seed, dur = a
        if nk == "silence":
            rng = np.random.default_rng(seed)
            pcm = np.round(rng.normal(0, 0.5, int(dur * 16000))).astype(np.int16)
            d = {"pcm": pcm, "onsets": np.array([]), "offsets": np.array([])}
        else:
            d = gen_audio.noise_only(seed=seed, noise_kind=nk, dbfs=dbfs, dur=dur, level_steps=steps)
        name = f"{nk}-only@{dbfs}{'-steps' if steps else ''}/{seed}"
    cfg = {"ulaw": i % 5 != 4, "size": [8192, 8192, 4096, 1002, 8192][i % 5],
           "period": 3 + i % 4, "stall": i % 3 == 0}
    pcm = np.asarray(d["pcm"], dtype=np.int16)
    pcm.astype(">i2").tofile(VEC / f"vec_{i}.bin")
    ring = PrerollRing(base=RING_BASE, size=cfg["size"], ulaw=cfg["ulaw"])
    frames, ring = run_system(pcm, VadParams(), ring)
    exp = {f: np.array([fr[f] for fr in frames], dtype=np.int64) for f in FIELDS}
    np.savez(VEC / f"exp_{i}.npz", **exp,
             mem_a=np.array(list(ring.mem.keys()), dtype=np.int64),
             mem_d=np.array(list(ring.mem.values()), dtype=np.int64))
    return {"i": i, "name": name, "n": len(pcm), "cfg": cfg, "kind": kind,
            "onsets": [float(x) for x in d["onsets"]], "offsets": [float(x) for x in d["offsets"]],
            "ring": {"n_writes": ring.n_writes, "chk": ring.chk, "wptr": ring.wptr, "wraps": ring.wraps},
            "n_onsets": int(exp["onset"].sum()), "n_frames": len(frames)}


def build_vectors():
    VEC.mkdir(parents=True, exist_ok=True)
    tl = trace_list()
    with Pool(4) as p:
        man = p.map(make_vector, list(enumerate(tl)))
    (VEC / "manifest.json").write_text(json.dumps(man))


# ----------------------------------------------------------------------------- helpers
def s(v, w):
    v = int(v)
    return v - (1 << w) if v >> (w - 1) & 1 else v


async def setup(dut):
    for sig in ("load_i", "start_i", "stall_en_i", "long_stall_i"):
        getattr(dut, sig).value = 0
    dut.vec_idx_i.value = 0
    dut.nsamp_i.value = 0
    dut.period_i.value = 4
    return await start(dut)


async def soft_reset(dut):
    await FallingEdge(dut.clk_i)
    dut.clear_i.value = 1
    await FallingEdge(dut.clk_i)
    dut.clear_i.value = 0


async def configure(bus, ulaw=True, size=8192, lp2=True, ring=True):
    await bus.write(R["VAD_RING_BASE"], RING_BASE)
    await bus.write(R["VAD_RING_SIZE"], size)
    await bus.write(R["VAD_CTRL"], 1 | (int(lp2) << 1) | (int(ring) << 2) | (int(ulaw) << 3))


async def stream(dut, idx, n, period, stall):
    dut.vec_idx_i.value = idx
    dut.stall_en_i.value = int(stall)
    dut.period_i.value = period
    await FallingEdge(dut.clk_i)
    dut.load_i.value = 1
    await FallingEdge(dut.clk_i)
    dut.load_i.value = 0
    dut.nsamp_i.value = n
    dut.start_i.value = 1
    await FallingEdge(dut.clk_i)
    dut.start_i.value = 0
    await RisingEdge(dut.done_o)
    await ClockCycles(dut.clk_i, 20)               # let the last write complete


class FrameChecker:
    def __init__(self, dut, exp):
        self.dut, self.exp, self.k, self.errors, self.onset_frames = dut, exp, 0, [], []
        self.task = cocotb.start_soon(self._mon())

    async def _mon(self):
        d = self.dut
        while True:
            await RisingEdge(d.dbg_frame_valid_o)
            await Timer(1, unit="ns")
            k = self.k
            got = {"energy": int(d.dbg_energy_o.value), "L": int(d.dbg_l_o.value), "nf": int(d.dbg_nf_o.value),
                   "speech": int(d.dbg_speech_o.value), "active": int(d.dbg_active_o.value),
                   "onset": int(d.dbg_onset_o.value), "wptr": int(d.dbg_wptr_o.value),
                   "onset_ptr": int(d.dbg_onset_ptr_o.value)}
            if k >= len(self.exp["L"]):
                self.errors.append(f"extra frame {k}")
            else:
                bad = {f: (v, int(self.exp[f][k])) for f, v in got.items() if int(self.exp[f][k]) != v}
                if bad and len(self.errors) < 5:
                    self.errors.append(f"frame {k}: (rtl, model) {bad}")
            if got["onset"]:
                self.onset_frames.append(k)
            self.k += 1

    def stop(self):
        self.task.cancel()


# ----------------------------------------------------------------------------- tests
@cocotb.test()
async def test_bit_exact_all_audio_traces(dut):
    bus = await setup(dut)
    man = json.loads((VEC / "manifest.json").read_text())
    if os.environ.get("WSH_VAD_ONLY"):
        man = [t for t in man if t["i"] in map(int, os.environ["WSH_VAD_ONLY"].split(","))]
    if SHARD:
        k, n = map(int, SHARD.split("/"))
        man = [t for t in man if t["i"] % n == k]
    tot_s = tot_f = tot_w = 0
    for t in man:
        await soft_reset(dut)
        c = t["cfg"]
        await configure(bus, ulaw=c["ulaw"], size=c["size"])
        exp = dict(np.load(VEC / f"exp_{t['i']}.npz"))
        chk = FrameChecker(dut, exp)
        await stream(dut, t["i"], t["n"], c["period"], c["stall"])
        chk.stop()
        name = t["name"]
        assert not chk.errors, f"{name}: " + "; ".join(chk.errors)
        assert chk.k == t["n_frames"], f"{name}: {chk.k} frames, model {t['n_frames']}"
        r = t["ring"]
        assert not (await bus.read(R["VAD_IRQ_STATUS"])) & 8, f"{name}: BUS_ERR"
        assert int(dut.wcount_o.value) == r["n_writes"], f"{name}: writes {int(dut.wcount_o.value)} != {r['n_writes']}"
        bad = [(a, int(dut.bmem[(a >> 2) & 0x3FFF].value), dv)
               for a, dv in zip(exp["mem_a"].tolist(), exp["mem_d"].tolist())
               if int(dut.bmem[(a >> 2) & 0x3FFF].value) != dv]
        assert not bad, f"{name}: {len(bad)} ring words differ, first (addr, rtl, model) " + \
            ", ".join(f"({a:#x},{g:#010x},{e:#010x})" for a, g, e in bad[:4])
        assert int(dut.wchk_o.value) == r["chk"], f"{name}: write checksum differs"
        assert await bus.read(R["VAD_RING_WPTR"]) == r["wptr"], name
        assert await bus.read(R["VAD_ONSET_COUNT"]) == t["n_onsets"], name
        # the RTL's own onsets, for the accuracy metrics (aggregate() below)
        (VEC / f"rtl_{t['i']}.json").write_text(json.dumps({"onset_frames": chk.onset_frames}))
        tot_s += t["n"]
        tot_f += chk.k
        tot_w += r["n_writes"]
        cocotb.log.info(f"{name}: bit-exact, {chk.k} frames, {r['n_writes']} ring writes, "
                        f"{len(chk.onset_frames)} onsets ({'ulaw' if c['ulaw'] else 'pcm16'}, size {c['size']}, "
                        f"period {c['period']}, stall {c['stall']})")
    cocotb.log.info(f"TOTAL bit-exact: {len(man)} traces, {tot_s} samples, {tot_f} frames, {tot_w} ring writes")
    if SHARD or os.environ.get("WSH_VAD_ONLY"):
        return                       # sharded full run: python3 tb/cocotb/vad/test_vad.py --aggregate
    hi_min, fa_max, txt = aggregate(man)
    cocotb.log.info(txt)
    assert hi_min >= 95.0 and fa_max < 1.0


def aggregate(man):
    """Onset detection (>= 10 dB SNR, within the 500 ms window) and false
    triggers per minute of noise, from the RTL's onsets; same definitions as
    model/evaluate.py."""
    det, fa = {}, []
    for t in man:
        frames = json.loads((VEC / f"rtl_{t['i']}.json").read_text())["onset_frames"]
        on_t = np.array([(k + 1) * FRAME / 16000 for k in frames])
        if t["kind"] == "scene":
            kind, snr = t["name"].split("@")[0], int(t["name"].split("@")[1].split("dB")[0])
            hits = [bool(np.any((on_t >= a - 0.05) & (on_t <= min(a + 0.5, b))))
                    for a, b in zip(t["onsets"], t["offsets"])]
            det.setdefault((kind, snr), []).extend(hits)
        else:
            fa.append(len(on_t) / (t["n"] / 16000 / 60))
    hi = {k: 100 * np.mean(v) for k, v in det.items() if k[1] >= 10}
    per = {f"{k[0]}@{k[1]}dB": round(float(100 * np.mean(v)), 1) for k, v in sorted(det.items())}
    txt = (f"RTL accuracy over {len(man)} traces: onset detection at >=10 dB min {min(hi.values()):.1f} %, "
           f"false triggers on noise max {max(fa):.2f}/min; detection per scene {per}")
    return min(hi.values()), max(fa), txt


@cocotb.test()
async def test_per_sample_filter_and_saturation(dut):
    bus = await setup(dut)
    rng = np.random.default_rng(5)
    d = gen_audio.scene(seed=21, noise_kind="pink", snr_db=10, n_bursts=2)["pcm"][:20000]
    sq = np.tile(np.array([-32768, 32767], dtype=np.int64), 3000)
    rnd = rng.integers(-32768, 32768, 6000)
    for name, pcm, p in (("speech", d, VadParams()), ("square", sq, VadParams()),
                         ("random-nolp2-hp2", rnd, VadParams(lp2=False, hp_shift=2))):
        await soft_reset(dut)
        await bus.write(R["VAD_CFG"], p.hp_shift | (p.n_on << 4) | (p.nf_down << 8) | (p.nf_up << 12) |
                        (p.hangover << 16))
        await configure(bus, lp2=p.lp2)
        m = VadModel(p)
        exp_z = []
        for x in pcm.tolist():                      # per-sample reference
            k, F = p.hp_shift, 4
            m.h += ((x - m.x_prev) << F) - (m.h >> k)
            m.x_prev = x
            y = max(-32768, min(32767, m.h >> F))
            exp_z.append((y + m.y_prev) >> 1 if p.lp2 else y)
            m.y_prev = y
        got = []

        async def mon():
            while True:
                await RisingEdge(dut.clk_i)
                await Timer(1, unit="ns")
                if int(dut.dbg_z_valid_o.value):
                    got.append(s(dut.dbg_z_o.value, 16))
        task = cocotb.start_soon(mon())
        np.asarray(pcm, dtype=np.int16).astype(">i2").tofile(VEC / "vec_9999.bin")
        await stream(dut, 9999, len(pcm), 3, False)
        task.cancel()
        assert got == exp_z, f"{name}: first mismatch at {next(i for i, (a, b) in enumerate(zip(got, exp_z)) if a != b)}"
        cocotb.log.info(f"{name}: {len(got)} filtered samples bit-exact")


@cocotb.test()
async def test_ulaw_exhaustive_and_pcm16(dut):
    """Every 16-bit input through the mu-law encoder, and through the PCM16 path."""
    from model.vad import ulaw_encode_np
    bus = await setup(dut)
    xs = np.arange(-32768, 32768, dtype=np.int64)
    xs.astype(">i2").tofile(VEC / "vec_9995.bin")
    for ulaw, size in ((True, 65532), (False, 65532)):
        await soft_reset(dut)
        await configure(bus, ulaw=ulaw, size=size)
        n = 65536
        await stream(dut, 9995, n, 3, True)
        ring = PrerollRing(base=RING_BASE, size=size, ulaw=ulaw)
        ring.push(xs[:n])
        got = {a: int(dut.bmem[(a >> 2) & 0x3FFF].value) for a in ring.mem}
        bad = [a for a, d in ring.mem.items() if got[a] != d]
        assert not bad and int(dut.wchk_o.value) == ring.chk, \
            f"{'ulaw' if ulaw else 'pcm16'}: {len(bad)} words differ"
        cocotb.log.info(f"{'mu-law' if ulaw else 'pcm16'}: {n} inputs, {ring.n_writes} words bit-exact")
    assert np.array_equal(ulaw_encode_np(xs), np.array([__import__("model.vad", fromlist=["x"]).ulaw_encode(int(v))
                                                         for v in xs]))


@cocotb.test()
async def test_registers_and_soft_reset(dut):
    bus = await setup(dut)
    rw = {"CTRL": 0xF, "CFG": 0xFFFFFF, "THR": 0x03FF03FF, "IRQ_EN": 0xF, "RING_BASE": 0xFFFFFFFF,
          "RING_SIZE": 0xFFFF}
    rng = random.Random(3)
    vals = {}
    for k, m in rw.items():
        v = rng.getrandbits(32) & ~4 if k == "CTRL" else rng.getrandbits(32)
        await bus.write(R[f"VAD_{k}"], v)
        vals[k] = v & m
    for k, v in vals.items():
        assert await bus.read(R[f"VAD_{k}"]) == v, k
    await bus.write(R["VAD_THR"], 0x00AA0000, mask=0x00FF0000)
    assert (await bus.read(R["VAD_THR"]) >> 16) & 0xFF == 0xAA
    await soft_reset(dut)
    for k in rw:
        assert await bus.read(R[f"VAD_{k}"]) == R[f"VAD_{k}_RST"], k
    for k in ("STATUS", "FRAME_L", "NOISE_FLOOR", "ONSET_COUNT", "IRQ_STATUS", "RING_WPTR", "RING_ONSET_PTR"):
        assert await bus.read(R[f"VAD_{k}"]) == 0, k
    assert await bus.err(0x100) == 1


@cocotb.test()
async def test_ring_wrap_bus_error_overflow_and_irqs(dut):
    bus = await setup(dut)
    sc = gen_audio.scene(seed=4, noise_kind="white", snr_db=20, n_bursts=3)
    pcm = np.asarray(sc["pcm"][:120000], dtype=np.int16)
    pcm.astype(">i2").tofile(VEC / "vec_9998.bin")
    # wrap + onset + release IRQs, model-checked, then a config change between runs
    await soft_reset(dut)
    await bus.write(R["VAD_IRQ_EN"], 0xF)
    await configure(bus, size=4096)
    frames, ring = run_system(pcm, VadParams(), PrerollRing(base=RING_BASE, size=4096))
    exp = {f: np.array([fr[f] for fr in frames]) for f in FIELDS}
    onsets = []

    async def watch():
        while True:
            await RisingEdge(dut.clk_i)
            if int(dut.evt_onset_o.value):
                onsets.append(1)
    wt = cocotb.start_soon(watch())
    chk = FrameChecker(dut, exp)
    await stream(dut, 9998, len(pcm), 3, True)
    chk.stop()
    wt.cancel()
    assert not chk.errors, chk.errors
    st = await bus.read(R["VAD_IRQ_STATUS"])
    assert st & 0b0111 == 0b0111, f"ONSET, RELEASE and RING_WRAP expected, got {st:#x}"
    assert len(onsets) == int(exp["onset"].sum()) >= 1 and int(dut.irq_o.value) == 1
    assert await bus.read(R["VAD_RING_ONSET_PTR"]) == int(exp["onset_ptr"][-1])
    assert (await bus.read(R["VAD_STATUS"])) & 1 == int(exp["active"][-1])
    assert await bus.read(R["VAD_FRAME_L"]) == int(exp["L"][-1])
    m = VadModel()
    m.run(pcm)
    assert await bus.read(R["VAD_NOISE_FLOOR"]) == m.nf_acc >> 4
    await bus.write(R["VAD_IRQ_STATUS"], 0xF)
    assert await bus.read(R["VAD_IRQ_STATUS"]) == 0
    # bus error: a ring outside memory stops the ring and raises BUS_ERR
    await soft_reset(dut)
    await bus.write(R["VAD_IRQ_EN"], 0x8)
    await bus.write(R["VAD_RING_BASE"], 0x30000000)
    await bus.write(R["VAD_RING_SIZE"], 1024)
    await bus.write(R["VAD_CTRL"], 0b1111)
    dut.nsamp_i.value = 64
    await stream(dut, 9998, 64, 3, False)
    assert (await bus.read(R["VAD_IRQ_STATUS"])) & 8 and int(dut.irq_o.value) == 1
    assert not (await bus.read(R["VAD_CTRL"])) & 4, "RING_EN cleared after a bus error"
    w0 = await bus.read(R["VAD_RING_WPTR"])
    await stream(dut, 9998, 64, 3, False)
    assert await bus.read(R["VAD_RING_WPTR"]) == w0, "ring stopped"
    # buffer overflow: a stalled bus drops words and raises BUS_ERR, ring keeps running
    await soft_reset(dut)
    await configure(bus, size=8192)
    dut.long_stall_i.value = 1
    await stream(dut, 9998, 40, 3, False)
    dut.long_stall_i.value = 0
    await ClockCycles(dut.clk_i, 20)
    assert (await bus.read(R["VAD_IRQ_STATUS"])) & 8
    assert await bus.read(R["VAD_RING_WPTR"]) == 40
    # re-enabling the ring restarts its pointer; 16-bit mode advances by 2
    await bus.write(R["VAD_CTRL"], 0b0011)
    await bus.write(R["VAD_CTRL"], 0b0111)
    assert await bus.read(R["VAD_RING_WPTR"]) == 0
    await stream(dut, 9998, 10, 3, False)
    assert await bus.read(R["VAD_RING_WPTR"]) == 20
    # tiny sizes are rounded up to 4 bytes
    await bus.write(R["VAD_CTRL"], 0b0011)
    await bus.write(R["VAD_RING_SIZE"], 2)
    await bus.write(R["VAD_CTRL"], 0b1111)
    await stream(dut, 9998, 9, 3, False)
    assert await bus.read(R["VAD_RING_WPTR"]) == 1


@cocotb.test()
async def test_threshold_change_mid_stream(dut):
    bus = await setup(dut)
    sc = gen_audio.scene(seed=8, noise_kind="hum", snr_db=10, n_bursts=4)
    pcm = np.asarray(sc["pcm"], dtype=np.int16)
    half = (len(pcm) // 2 // FRAME) * FRAME
    pcm[:half].astype(">i2").tofile(VEC / "vec_9997.bin")
    pcm[half:].astype(">i2").tofile(VEC / "vec_9996.bin")
    await soft_reset(dut)
    await configure(bus, ring=False)
    m = VadModel()
    e1 = m.run(pcm[:half])
    m.p = VadParams(thr_on=24, n_on=3, hangover=12, nf_up=6)
    e2 = m.run(pcm[half:])
    exp = {f: np.array([fr[f] for fr in e1 + e2] if f in e1[0] else [0] * (len(e1) + len(e2)))
           for f in FIELDS}
    chk = FrameChecker(dut, exp)
    await stream(dut, 9997, half, 4, False)
    await bus.write(R["VAD_THR"], 24 | (320 << 16))
    await bus.write(R["VAD_CFG"], 4 | (3 << 4) | (3 << 8) | (6 << 12) | (12 << 16))
    await stream(dut, 9996, len(pcm) - half, 4, False)
    chk.stop()
    assert not chk.errors, chk.errors
    assert chk.k == len(e1) + len(e2)


def test_vad():
    if not (os.environ.get("WSH_VAD_NOGEN") and (VEC / "manifest.json").exists()):
        build_vectors()
    try:
        run("tb_vad", "test_vad", ["rtl/wsh/wsh_vad.sv", "tb/cocotb/vad/tb_vad.sv"], HERE,
            extra_args=["--public-flat-rw", "-Wno-UNUSEDSIGNAL", "-Wno-UNDRIVEN"] +
            (["--coverage-line"] if os.environ.get("WSH_COV") else []) +
            (["-DWLOG"] if os.environ.get("WSH_VAD_WLOG") else []),
            parameters={"VecDir": f'"{VEC}"'})
    finally:
        if not SHARD:
            for f in VEC.glob("vec_*.bin"):
                f.unlink()


if __name__ == "__main__" and "--aggregate" in sys.argv:
    hi_min, fa_max, txt = aggregate(json.loads((VEC / "manifest.json").read_text()))
    print(txt)
    print("PASS" if hi_min >= 95.0 and fa_max < 1.0 else "FAIL")
    sys.exit(0 if hi_min >= 95.0 and fa_max < 1.0 else 1)
