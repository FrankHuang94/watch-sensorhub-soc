# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Stages shared by both channels of wsh_signal_engine (IMU and PPG).

The hardware has ONE datapath (DC removal, 8-tap FIR on a shared MAC, adaptive
peak detector) and keeps a small context per channel (ADR 0003). These
classes are that context plus the per-sample computation; the IMU and PPG
models instantiate them with their own parameters.
"""
from dataclasses import dataclass

from .fxp import asr, check_range, rshr, sat

DC_FRAC = 8          # fraction bits of the DC (baseline) estimate
FIR_TAPS = 8
FIR_COEF_W = 12      # signed coefficient width, Q1.(FIR_COEF_SHIFT)
FIR_COEF_SHIFT = 8   # sum(coef) == 256 -> unity DC gain
DATA_W = 18          # signed width of the filtered signal path
PK_W = 18            # unsigned width of the peak envelope / threshold
SINCE_W = 12         # samples-since-last-peak counter (saturating)


class DcRemover:
    """y = x - baseline, baseline tracked by an exponential moving average.

    acc (Q.DC_FRAC) += ((x << DC_FRAC) - acc) >> shift.  The first sample
    after reset preloads acc so the output starts at 0 (no startup step).
    Corner frequency ~= fs / (2*pi*2**shift).
    """

    def __init__(self, shift: int):
        self.shift = shift
        self.acc = None

    def step(self, x: int) -> int:
        if self.acc is None:
            self.acc = x << DC_FRAC
        self.acc += asr((x << DC_FRAC) - self.acc, self.shift)
        check_range(self.acc, 17 + 1 + DC_FRAC + 1)
        return sat(x - asr(self.acc, DC_FRAC), DATA_W)


class Fir8:
    """8-tap FIR, coefficients Q.8 signed 12-bit, round-half-up, saturate to s18.
    Hardware: the shared MAC does 8 multiply-accumulates per input sample."""

    def __init__(self, coefs):
        assert len(coefs) == FIR_TAPS
        for c in coefs:
            check_range(c, FIR_COEF_W)
        self.c = list(coefs)
        self.dl = [0] * FIR_TAPS          # delay line, dl[0] = newest

    def step(self, x: int) -> int:
        self.dl = [x] + self.dl[:-1]
        acc = 0
        for c, d in zip(self.c, self.dl):
            acc += c * d                  # 18x12 -> 30 bits; 8 terms -> 33 bits
        check_range(acc, 34)
        return sat(rshr(acc, FIR_COEF_SHIFT), DATA_W)


@dataclass
class PeakParams:
    refractory: int      # min samples between accepted peaks
    thr_min: int         # absolute prominence floor (rejects noise at rest)
    thr_frac: int        # threshold = envelope * thr_frac / 16
    env_attack: int      # envelope += (prom - envelope) >> env_attack on a peak
    env_decay: int       # envelope -= envelope >> env_decay every other sample
    drop_shift: int = 2  # confirm once the signal fell by prom >> drop_shift


@dataclass
class PeakDetector:
    """Valley-to-peak hysteresis detector with adaptive threshold.

    After each valley (new minimum `trough`) it tracks the running maximum
    `cand` and its age. A peak is CONFIRMED when
        prom = cand - trough > thr                      (prominence)
        y   <= cand - (prom >> drop_shift)              (signal turned down)
        interval = since + 1 - cand_age >= refractory   (peak-to-peak time)
    and the channel does not veto it. The peak's time is the candidate's
    time, so `interval` is exact even though confirmation comes a few samples
    later. thr = max(thr_min, env * thr_frac >> 4); env tracks prominences.
    Rejected or vetoed candidates restart the search from the current sample
    (they are treated as noise) while `since` keeps counting.
    """
    p: PeakParams
    trough: int = 0
    cand: int = 0
    cand_age: int = 0
    env: int = 0
    since: int = (1 << SINCE_W) - 2
    thr: int = 0
    started: bool = False

    def step(self, y: int, refractory: int = None, veto=None):
        """Returns (is_peak, interval, prominence). interval = samples between
        this peak and the previous one (saturates at 2**SINCE_W - 1)."""
        refr = self.p.refractory if refractory is None else refractory
        if not self.started:
            self.trough = self.cand = y
            self.started = True
        smax = (1 << SINCE_W) - 1
        self.since = min(self.since + 1, smax)
        if y < self.trough:
            self.trough, self.cand, self.cand_age = y, y, 0
        elif y > self.cand:
            self.cand, self.cand_age = y, 0
        else:
            self.cand_age = min(self.cand_age + 1, smax)
        thr = max(self.p.thr_min, asr(self.env * self.p.thr_frac, 4))
        self.thr = thr
        prom = sat(self.cand - self.trough, PK_W + 1)
        interval = max(self.since - self.cand_age, 0)
        is_peak = False
        if prom > thr and y <= self.cand - asr(prom, self.p.drop_shift):
            ok = interval >= refr and not (veto is not None and veto(interval, prom))
            if ok:
                is_peak = True
                self.env += asr(prom - self.env, self.p.env_attack)
                self.since = self.cand_age          # samples elapsed since the peak
            self.trough, self.cand, self.cand_age = y, y, 0   # restart search
        if not is_peak:
            self.env -= asr(self.env, self.p.env_decay)
        check_range(self.env, PK_W, signed=False)
        return is_peak, interval if is_peak else 0, prom if is_peak else 0
