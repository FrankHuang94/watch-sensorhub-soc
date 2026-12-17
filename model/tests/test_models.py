# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Unit tests of the golden models. Run: python3 -m pytest -q model/tests"""
import numpy as np
import pytest

from model import gen_audio as ga
from model import gen_gait as gg
from model import gen_ppg as gp
from model.activity import ActivityModel
from model.fxp import asr, log2_q4, rshr, sat, udiv, usat
from model.ppg import PpgModel, PpgParams
from model.vad import VadModel


# ------------------------------------------------------------- arithmetic
def test_asr_floors_like_sv_arithmetic_shift():
    assert asr(-1, 1) == -1 and asr(-3, 1) == -2 and asr(3, 1) == 1
    assert rshr(-3, 1) == -1 and rshr(3, 1) == 2


def test_saturation():
    assert sat(1 << 20, 18) == (1 << 17) - 1 and sat(-(1 << 20), 18) == -(1 << 17)
    assert usat(-5, 8) == 0 and usat(300, 8) == 255


@pytest.mark.parametrize("e,expect", [(0, 0), (1, 0), (2, 16), (3, 24), (256, 128),
                                      (0b1011 << 10, (13 << 4) | 0b0110)])
def test_log2_q4(e, expect):
    assert log2_q4(e) == expect


def test_log2_q4_is_monotonic_and_close():
    xs = np.unique(np.round(np.logspace(0, 12, 4000)).astype(np.int64))
    ys = [log2_q4(int(x)) for x in xs]
    assert all(b >= a for a, b in zip(ys, ys[1:]))
    err = np.array(ys) / 16 - np.log2(xs)
    assert err.max() <= 1e-9 and err.min() > -0.15    # chord + 4-bit truncation lie below log2


def test_udiv():
    assert udiv(768000, 1200, 12) == 640 and udiv(5, 0, 12) == 4095


# ------------------------------------------------------------- activity
def test_magnitude_error_bound():
    rng = np.random.default_rng(0)
    v = rng.normal(size=(20000, 3))
    v = v / np.linalg.norm(v, axis=1)[:, None] * 4096 * rng.uniform(0.2, 7.9, (20000, 1))
    est = np.array([ActivityModel.magnitude(*map(int, np.round(r))) for r in v])
    rel = est / np.linalg.norm(np.round(v), axis=1) - 1
    assert -0.065 < rel.min() and rel.max() < 0.065


def test_full_scale_inputs_do_not_overflow():
    m = ActivityModel()
    for x in (-32768, 32767):
        for _ in range(50):
            m.step(x, -x - 1 if x < 0 else -x, x)     # check_range asserts inside


@pytest.mark.parametrize("cad,run", [(1.8, False), (2.8, True)])
def test_step_count(cad, run):
    d = gg.walk(seed=7, cadence=cad, run=run, dur=60)
    m = ActivityModel()
    m.run(d["acc"])
    assert abs(m.step_count - len(d["step_times"])) <= max(2, 0.03 * len(d["step_times"]))


def test_rest_no_steps_and_raise_detected():
    m = ActivityModel()
    m.run(gg.rest(seed=3, dur=120)["acc"])
    assert m.step_count < 10
    d = gg.wrist_raises(seed=4, n_events=5)
    m = ActivityModel()
    m.run(d["acc"])
    assert m.wr_count == 5


# ------------------------------------------------------------- PPG
def test_ppg_bpm_and_hr_irq():
    d = gp.ppg(seed=5, bpm=72, dur=60)
    tr = PpgModel().run(d["raw"])
    assert tr[-1]["locked"] == 1 and abs(tr[-1]["bpm_q4"] / 16 - 72) < 4
    tr = PpgModel(PpgParams(hr_hi_q4=60 * 16)).run(d["raw"])
    assert sum(r["hr_irq"] for r in tr) > 0


def test_ppg_saturated_input_is_safe():
    PpgModel().run(np.array([0, 65535] * 500, dtype=np.uint16))


# ------------------------------------------------------------- VAD
def test_vad_fast_path_equals_sample_path():
    d = ga.scene(seed=9, noise_kind="pink", snr_db=10, n_bursts=2)
    pcm = d["pcm"][: 256 * 120]
    fast = VadModel().run(pcm)
    ref, m = [], VadModel()
    for x in pcm.tolist():
        r = m.step_sample(x)
        if r is not None:
            ref.append(r)
    assert fast == ref


def test_vad_full_scale_square_wave():
    VadModel().run(np.array([-32768, 32767] * 4096, dtype=np.int16))


def test_vad_digital_silence_never_triggers():
    fr = VadModel().run(np.zeros(16000 * 10, dtype=np.int16))
    assert sum(f["onset"] for f in fr) == 0


# ------------------------------------------------------------- generators
def test_generators_are_deterministic():
    assert np.array_equal(gg.walk(seed=1, dur=10)["acc"], gg.walk(seed=1, dur=10)["acc"])
    assert np.array_equal(gp.ppg(seed=1, dur=10)["raw"], gp.ppg(seed=1, dur=10)["raw"])
    assert np.array_equal(ga.scene(seed=1, n_bursts=2)["pcm"], ga.scene(seed=1, n_bursts=2)["pcm"])


def test_audio_snr_is_as_requested():
    rng = np.random.default_rng(0)
    s = ga.speech_burst(rng)
    assert abs(np.mean(s ** 2) - 1) < 1e-9
    n = ga.noise(rng, "pink", 16000)
    assert abs(np.mean(n ** 2) - 1) < 1e-9


# ------------------------------------------------------------- acceptance (quick suite)
@pytest.mark.slow
def test_acceptance_quick():
    from model.evaluate import evaluate, summarize
    ok, _, acc = summarize(evaluate(quick=True))
    assert ok, {k: v for k, v in acc.items() if not v[0]}


# ------------------------------------------------------------- VAD pre-roll (Phase 4)
def test_ulaw_vectorized_equals_reference_everywhere():
    from model.vad import ulaw_encode, ulaw_encode_np
    xs = np.arange(-32768, 32768)
    assert np.array_equal(ulaw_encode_np(xs), np.array([ulaw_encode(int(v)) for v in xs]))


def test_ulaw_known_codes_and_roundtrip():
    from model.vad import ulaw_decode, ulaw_encode
    assert [ulaw_encode(v) for v in (0, 1, -1, 32767, -32768)] == [0xFF, 0xFF, 0x7F, 0x80, 0x00]
    for v in range(-32768, 32768, 37):
        assert abs(ulaw_decode(ulaw_encode(v)) - v) <= max(abs(v) * 0.032, 8)


@pytest.mark.parametrize("ulaw", [True, False])
@pytest.mark.parametrize("size", [4, 12, 100, 8192, 8195])
def test_ring_fast_equals_reference(ulaw, size):
    import random
    from model.vad import PrerollRing
    rng = random.Random(size)
    x = np.array([rng.randint(-32768, 32767) for _ in range(2000)])
    r1, r2 = PrerollRing(size=size, ulaw=ulaw), PrerollRing(size=size, ulaw=ulaw)
    ptrs, i = [], 0
    while i < len(x):
        n = rng.randint(1, 300)
        ptrs += list(r1.push(x[i:i + n]))
        i += n
    assert ptrs == r2.push_ref(x)
    assert (r1.mem, r1.chk, r1.n_writes, r1.wraps, r1.wptr) == (r2.mem, r2.chk, r2.n_writes, r2.wraps, r2.wptr)


def test_run_system_onset_pointer():
    from model.vad import PrerollRing, run_system
    d = ga.scene(seed=3, noise_kind="white", snr_db=20, n_bursts=3)
    frames, ring = run_system(d["pcm"], ring=PrerollRing(size=8192))
    ons = [f for f in frames if f["onset"]]
    assert len(ons) >= 3 and all(f["onset_ptr"] == f["wptr"] for f in ons)
    assert frames[-1]["wptr"] == ((len(frames) * 256) % 8192)


def test_firmware_ulaw_encoder_matches_model(tmp_path):
    """sw/lib/src/wsh_hal.c wsh_ulaw_encode/decode == model/vad.py on every input."""
    import re
    import shutil
    import subprocess
    from pathlib import Path
    from model.vad import ulaw_decode, ulaw_encode_np
    cc = shutil.which("gcc") or shutil.which("cc")
    if cc is None:
        pytest.skip("no host C compiler")
    src = (Path(__file__).resolve().parents[2] / "sw/lib/src/wsh_hal.c").read_text()
    funcs = "".join(re.findall(r"^(?:uint8_t wsh_ulaw_encode|int16_t wsh_ulaw_decode)\(.*?^}\n", src, re.M | re.S))
    c = tmp_path / "u.c"
    c.write_text("#include <stdint.h>\n#include <stdio.h>\n" + funcs +
                 "int main(void){for(int x=-32768;x<32768;x++)printf(\"%d\\n\",wsh_ulaw_encode((int16_t)x));"
                 "for(int u=0;u<256;u++)printf(\"%d\\n\",wsh_ulaw_decode((uint8_t)u));return 0;}\n")
    subprocess.run([cc, "-O2", "-o", str(tmp_path / "u"), str(c)], check=True)
    out = np.array(subprocess.run([str(tmp_path / "u")], check=True, capture_output=True, text=True)
                   .stdout.split(), dtype=np.int64)
    assert np.array_equal(out[:65536], ulaw_encode_np(np.arange(-32768, 32768, dtype=np.int64)))
    assert out[65536:].tolist() == [ulaw_decode(u) for u in range(256)]
