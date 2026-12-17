# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Synthetic 16 kHz / 16-bit audio with ground-truth speech onsets (no datasets).

Speech-like bursts are synthesized, not recorded: a glottal pulse train
(F0 90-260 Hz with intonation and jitter) drives three formant resonators
whose frequencies follow a random vowel per syllable (/a e i o u/); syllables
of 120-300 ms carry a raised-cosine envelope and a level of +-4 dB; 20 % are
unvoiced fricatives (high-passed noise, 7-13 dB weaker). A burst is 2-7 syllables (~0.3-2 s).
Noise: white, pink (1/f), brown-ish low-frequency rumble, and fan hum
(harmonics of 100 Hz + broadband). SNR is defined on the speech ACTIVE level
(mean power over the burst samples) vs the mean noise power.
"""
import numpy as np
from scipy.ndimage import uniform_filter1d
from scipy.signal import lfilter

FS = 16000
VOWELS = {"a": (730, 1090, 2440), "e": (530, 1840, 2480), "i": (270, 2290, 3010),
          "o": (570, 840, 2410), "u": (300, 870, 2240)}


def _resonator(f, bw, fs=FS):
    r = np.exp(-np.pi * bw / fs)
    th = 2 * np.pi * f / fs
    return [1 - r], [1, -2 * r * np.cos(th), r * r]


def _syllable(rng, dur, f0, fs=FS):
    n = int(dur * fs)
    if rng.random() < 0.2:                         # unvoiced fricative
        x = rng.normal(0, 1, n)
        x = lfilter([1, -0.95], [1], x)
        x = lfilter(*_resonator(rng.uniform(3000, 5500), 1500), x)
        env = np.sin(np.pi * np.arange(n) / n) ** 2
        y = x * env
        return y / np.sqrt(np.mean(y ** 2)) * 10 ** (rng.uniform(-13, -7) / 20)
    # voiced: impulse train with F0 contour and jitter, through 3 formants
    f0c = f0 * (1 + 0.08 * np.sin(np.pi * np.arange(n) / n + rng.uniform(-1, 1)))
    ph = np.cumsum(f0c / fs * (1 + rng.normal(0, 0.01, n)))
    src = np.diff(np.floor(ph), prepend=0.0)
    src = lfilter([1], [1, -0.97], src)            # glottal spectral tilt
    v = VOWELS[rng.choice(list(VOWELS))]
    y = src
    for k, f in enumerate(v):
        y = lfilter(*_resonator(f * rng.uniform(0.92, 1.08), 60 + 40 * k), y)
    env = np.sin(np.pi * np.arange(n) / n) ** 0.7
    y = y * env
    # each syllable at its own level: +-4 dB around the speaker's level
    return y / np.sqrt(np.mean(y ** 2)) * 10 ** (rng.uniform(-4, 4) / 20)


def speech_burst(rng, fs=FS):
    f0 = rng.uniform(90, 260)
    parts = []
    for _ in range(rng.integers(2, 8)):
        parts.append(_syllable(rng, rng.uniform(0.12, 0.30), f0 * rng.uniform(0.9, 1.1), fs))
        parts.append(np.zeros(int(rng.uniform(0.0, 0.06) * fs)))
    x = np.concatenate(parts[:-1])
    return x / np.sqrt(np.mean(x ** 2))            # unit active power


def noise(rng, kind, n, fs=FS):
    w = rng.normal(0, 1, n)
    if kind == "white":
        x = w
    elif kind == "pink":                           # Voss-McCartney-ish 1/f via IIR (Kellet)
        b = [0.049922035, -0.095993537, 0.050612699, -0.004408786]
        a = [1, -2.494956002, 2.017265875, -0.522189400]
        x = lfilter(b, a, w)
    elif kind == "brown":                          # low-frequency rumble (car / wind)
        x = lfilter([1], [1, -0.995], w)
        x = lfilter([1, -1], [1, -0.999], x)       # remove DC wander
    elif kind == "hum":                            # fan: 100 Hz harmonics + broadband
        t = np.arange(n) / fs
        x = sum(np.sin(2 * np.pi * 100 * k * t + rng.uniform(0, 6)) / k for k in range(1, 6))
        x = x + 0.5 * lfilter([1], [1, -0.9], w)
    else:
        raise ValueError(kind)
    return x / np.sqrt(np.mean(x ** 2))


def scene(seed=0, noise_kind="white", snr_db=10.0, n_bursts=20, speech_dbfs=-26.0,
          gap=(1.5, 4.0), fs=FS):
    """Noise with n_bursts speech bursts. Returns pcm (int16), onsets (s), offsets (s)."""
    rng = np.random.default_rng(seed)
    bursts = [speech_burst(rng, fs) for _ in range(n_bursts)]
    gaps = rng.uniform(*gap, n_bursts + 1)
    total = int((sum(len(b) for b in bursts) / fs + gaps.sum()) * fs) + 1
    spk = np.zeros(total)
    onsets, offsets, pos = [], [], int(gaps[0] * fs)
    for b, g in zip(bursts, gaps[1:]):
        spk[pos:pos + len(b)] = b
        onsets.append(pos / fs); offsets.append((pos + len(b)) / fs)
        pos += len(b) + int(g * fs)
    a_s = 32768 * 10 ** (speech_dbfs / 20)          # speech active RMS in LSB
    a_n = a_s * 10 ** (-snr_db / 20)
    x = a_s * spk + a_n * noise(rng, noise_kind, total, fs)
    pcm = np.clip(np.round(x), -32768, 32767).astype(np.int16)
    return {"pcm": pcm, "fs": fs, "onsets": np.array(onsets), "offsets": np.array(offsets),
            "kind": f"{noise_kind}@{snr_db:g}dB",
            "meta": {"seed": seed, "noise": noise_kind, "snr_db": snr_db}}


def noise_only(seed=0, noise_kind="white", dbfs=-46.0, dur=300.0, fs=FS, level_steps=False):
    """Noise without speech, for false-trigger rates. level_steps adds slow
    +-6 dB level changes every ~30 s (a door closing, a car passing)."""
    rng = np.random.default_rng(seed)
    n = int(dur * fs)
    x = noise(rng, noise_kind, n, fs) * 32768 * 10 ** (dbfs / 20)
    if level_steps:
        t = np.arange(n) / fs
        g_db = np.zeros(n)
        s = 0.0
        while s < dur:
            L = rng.uniform(20, 40)
            m = (t >= s) & (t < s + L)
            g_db[m] = rng.uniform(-6, 6)
            s += L
        # 2 s cross-fades between levels
        g_db = uniform_filter1d(g_db, int(2 * fs), mode="nearest")
        x *= 10 ** (g_db / 20)
    pcm = np.clip(np.round(x), -32768, 32767).astype(np.int16)
    return {"pcm": pcm, "fs": fs, "onsets": np.array([]), "offsets": np.array([]),
            "kind": f"{noise_kind}-only{'-steps' if level_steps else ''}", "meta": {"seed": seed}}
