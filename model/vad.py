# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Bit-exact golden model of wsh_vad (voice-activity detector).

Input : 16 kHz, 16-bit signed PCM from wsh_i2s_rx.
Output: per-frame energy (log domain), adaptive noise floor, VAD state,
        onset events (VAD IRQ / host wake).

Per sample (first-order IIR high-pass, fc ~ fs / (2*pi*2**hp_shift) = 160 Hz,
flat above, removes DC, hum and rumble; HP_FRAC fraction bits of state):
  h  += ((x - x_prev) << HP_FRAC) - (h >> hp_shift)                    (s22)
  y   = sat(h >> HP_FRAC, 16)                                          (s16)
  z   = (y + y_prev) >> 1                 2-tap average: zero at 8 kHz  (s16)
        (band ~160 Hz - 4 kHz: cuts hum/rumble and the top half of white noise)
  acc += z * z                            over a 256-sample frame (16 ms)
Per frame (every 256 samples):
  L   = log2_q4(acc)                      Q4 log2 of frame energy       (u10)
        (1 LSB = 1/16 octave = 0.19 dB of energy)
  floor tracking (Q8 = L << 4 precision, nf = nf_acc >> 4):
        first frame: nf_acc = L << 4
        L < nf          : nf_acc += ((L<<4) - nf_acc) >> nf_down   (fast down)
        else, not speech: nf_acc += ((L<<4) - nf_acc) >> (nf_up [+2 if active])
  speech = L >= nf + thr_on  and  L >= l_min
  onset  : on_cnt consecutive speech frames >= n_on  -> active (IRQ on rise)
  release: hang consecutive non-speech frames >= hangover -> inactive

The recursive high-pass is evaluated sample by sample (integer-exact); the
squares and frame sums use numpy int64, which is exact for these widths.
"""
from dataclasses import dataclass

import numpy as np

from .fxp import asr, check_range, log2_q4

FRAME = 256
HP_FRAC = 4


@dataclass
class VadParams:
    hp_shift: int = 4        # IIR high-pass pole 1 - 2**-4 -> fc ~ 160 Hz
    lp2: bool = True         # 2-tap average after the high-pass: zero at 8 kHz
    thr_on: int = 32          # 2 octaves of energy = 6.0 dB above the noise floor
    l_min: int = 320         # absolute floor: log2(E) >= 20 (frame mean square >= 16 LSB^2)
    n_on: int = 2            # consecutive speech frames to declare onset (32 ms)
    hangover: int = 20       # non-speech frames before release (320 ms)
    nf_down: int = 3          # floor falls with tau = 8 frames (tracks ~median, not minimum)
    nf_up: int = 5            # floor rises with tau = 32 frames (0.5 s); x4 slower while active


class VadModel:
    def __init__(self, p: VadParams = VadParams()):
        self.p = p
        self.x_prev = 0
        self.y_prev = 0
        self.h = 0
        self.acc = 0
        self.n = 0
        self.nf_acc = None
        self.active = False
        self.on_cnt = 0
        self.hang = 0
        self.onsets = 0

    def highpass(self, x: np.ndarray) -> np.ndarray:
        k, F = self.p.hp_shift, HP_FRAC
        h, xp, yp = self.h, self.x_prev, self.y_prev
        out = np.empty(len(x), dtype=np.int64)
        lo, hi = -32768, 32767
        for i, v in enumerate(x.tolist()):
            h += ((v - xp) << F) - (h >> k)
            xp = v
            y = h >> F
            y = lo if y < lo else hi if y > hi else y
            out[i] = (y + yp) >> 1 if self.p.lp2 else y
            yp = y
        self.h, self.x_prev, self.y_prev = h, xp, yp
        check_range(h, 23)
        return out

    def frame(self, energy: int) -> dict:
        """Per-frame decision. energy = sum of y^2 over the frame (u39)."""
        p = self.p
        check_range(energy, 39, signed=False)
        L = log2_q4(energy)
        if self.nf_acc is None:
            self.nf_acc = L << 4
        nf = self.nf_acc >> 4
        speech = L >= nf + p.thr_on and L >= p.l_min
        onset = False
        if speech:
            self.on_cnt = min(self.on_cnt + 1, 255)
            self.hang = 0
            if not self.active and self.on_cnt >= p.n_on:
                self.active, onset = True, True
                self.onsets += 1
        else:
            self.on_cnt = 0
            if self.active:
                self.hang += 1
                if self.hang >= p.hangover:
                    self.active, self.hang = False, 0
        # noise floor update (after the decision, with this frame's L)
        if L < nf:
            self.nf_acc += asr((L << 4) - self.nf_acc, p.nf_down)
        elif not speech:
            # slow rise; 4x slower while active so non-stationary noise cannot
            # hold the detector active forever
            self.nf_acc += asr((L << 4) - self.nf_acc, p.nf_up + (2 if self.active else 0))
        check_range(self.nf_acc, 15, signed=False)
        return {"energy": energy, "L": L, "nf": nf, "speech": int(speech),
                "active": int(self.active), "onset": int(onset)}

    def run(self, pcm: np.ndarray):
        """pcm: int16 array. Returns a list of per-frame dicts (incomplete tail dropped)."""
        pe = self.highpass(np.asarray(pcm, dtype=np.int64))
        nfr = len(pe) // FRAME
        e = (pe[:nfr * FRAME].reshape(nfr, FRAME) ** 2).sum(axis=1)
        return [self.frame(int(v)) for v in e]

    # sample-by-sample reference (mirrors RTL one sample per call)
    def step_sample(self, x: int):
        k, F = self.p.hp_shift, HP_FRAC
        self.h += ((x - self.x_prev) << F) - (self.h >> k)
        self.x_prev = x
        y = max(-32768, min(32767, self.h >> F))
        z = (y + self.y_prev) >> 1 if self.p.lp2 else y
        self.y_prev = y
        self.acc += z * z
        self.n += 1
        if self.n == FRAME:
            e, self.acc, self.n = self.acc, 0, 0
            return self.frame(e)
        return None
