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
