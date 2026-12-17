# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Synthetic reflective-PPG traces (uint16 ADC counts @100 Hz) with ground truth.

Each beat is a systolic Gaussian plus a smaller dicrotic wave, widths scaled
with the beat interval. Light intensity DIPS at systole (more blood absorbs
more light), so raw = DC - AC * pulse + baseline wander + noise.
Heart rate drifts slowly (+-3 %) with beat-to-beat variability (HRV).
Optional motion artifacts: bursts of periodic arm-motion interference
(1.4-2.6 Hz, 1-3x the pulse amplitude) plus spikes.
Returns dict: raw (uint16), fs, beat_times (s, systolic peaks), kind, meta.
"""
import numpy as np

FS = 100


def ppg(seed=0, bpm=72.0, dur=120.0, motion=False, fs=FS, hrv=0.02):
    rng = np.random.default_rng(seed)
    n = int(dur * fs)
    t = np.arange(n) / fs
    # beat onsets
    onsets, tb = [], rng.uniform(0, 0.5)
    while tb < dur + 1:
        rate = bpm * (1 + 0.03 * np.sin(2 * np.pi * tb / 40 + seed))
        ibi = 60.0 / rate * (1 + rng.normal(0, hrv))
        onsets.append(tb)
        tb += ibi
    onsets = np.array(onsets)
    ac = rng.uniform(150, 600)
    pulse = np.zeros(n)
    peaks = []
    for k in range(len(onsets) - 1):
        ibi = onsets[k + 1] - onsets[k]
        w = min(1.0, ibi / 0.85)
        a = 1 + 0.1 * rng.normal()
        tau = t - onsets[k]
        m = (tau > -0.2) & (tau < 1.6 * w + 0.3)
        tp = 0.18 * w
        pulse[m] += a * (np.exp(-0.5 * ((tau[m] - tp) / (0.07 * w)) ** 2)
                         + rng.uniform(0.25, 0.45) * np.exp(-0.5 * ((tau[m] - 0.45 * w) / (0.09 * w)) ** 2))
        peaks.append(onsets[k] + tp)
    dc = rng.uniform(20000, 40000)
    resp_f = rng.uniform(0.2, 0.33)
    wander = (rng.uniform(0.3, 1.0) * ac * np.sin(2 * np.pi * resp_f * t + rng.uniform(0, 6))
              + 2 * ac * np.sin(2 * np.pi * 0.02 * t + rng.uniform(0, 6)))
    noise = rng.normal(0, rng.uniform(0.01, 0.04) * ac, n)
    raw = dc - ac * pulse + wander + noise
    motion_mask = np.zeros(n, bool)
    if motion:
        s = rng.uniform(5, 15)
        while s < dur - 10:
            L = rng.uniform(10, 30)
            m = (t >= s) & (t < s + L)
            f = rng.uniform(1.4, 2.6)
            amp = rng.uniform(1, 3) * ac
            raw[m] += amp * np.sin(2 * np.pi * f * t[m]) + amp * 0.3 * np.sin(4 * np.pi * f * t[m] + 1)
            spikes = rng.random(m.sum()) < 0.01
            raw[np.where(m)[0][spikes]] += rng.normal(0, 4 * ac, spikes.sum())
            motion_mask |= m
            s += L + rng.uniform(15, 40)
    raw = np.clip(np.round(raw), 0, 65535).astype(np.uint16)
    peaks = np.array([p for p in peaks if p < dur])
    return {"raw": raw, "fs": fs, "beat_times": peaks, "motion_mask": motion_mask,
            "kind": "ppg_motion" if motion else "ppg", "meta": {"bpm": bpm, "seed": seed, "ac": ac}}


def true_bpm_at(beat_times, t, n=8):
    """Ground truth: 60 / mean of the last n inter-beat intervals before t."""
    past = beat_times[beat_times <= t]
    if len(past) < n + 1:
        return None
    return 60.0 / np.mean(np.diff(past[-(n + 1):]))
