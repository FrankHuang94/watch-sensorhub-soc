# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Bit-exact golden model of the PPG channel of wsh_signal_engine.

Input : raw PPG samples, uint16, at fs_in = 100 Hz (one call per sample).
Output: beat events, inter-beat interval (IBI), averaged BPM, HR-range flag,
        and every intermediate stage.

Pipeline:
  0. decimate: average pairs of samples -> 50 Hz processing rate      (u16)
  1. invert  : optional (reflective PPG dips at systole)                (s18)
  2. hp      : EMA baseline removal, fc ~ 0.5 Hz                        (s18)
  3. lp      : 8-tap FIR low-pass ~4 Hz       -> together a 0.5-4 Hz band-pass
  4. peak    : shared prominence peak detector; refractory 0.3 s, raised to
               5/8 of the average IBI once locked (rejects the dicrotic wave)
  5. ibi     : acquisition: lock after lock_n consecutive in-band IBIs that
               agree within +-1/2**gate_shift. Locked: peaks earlier than
               avg*(1-1/4) are vetoed (ignored); IBIs within avg*(1+-1/4)
               update avg_q4 (Q4 samples) += ((ibi<<4) - avg_q4) >> avg_shift;
               later ones count as rejects, unlock after unlock_n in a row.
               The BPM register holds its last value while relocking.
  6. bpm_q4  = bpm_num // avg_q4 (sequential divider), bpm_num = 60*fs*256
  7. hr_irq  = locked and (bpm_q4 < hr_lo_q4 or bpm_q4 > hr_hi_q4)
"""
from dataclasses import dataclass

from .engine import DcRemover, Fir8, PeakDetector, PeakParams
from .fxp import asr, check_range, udiv

PPG_FIR = [3, 14, 42, 69, 69, 42, 14, 3]   # firwin(8, 4 Hz, fs=50) in Q8


@dataclass
class PpgParams:
    fs_in: int = 100
    decim: int = 2               # 1 or 2 (pair average)
    invert: bool = True
    dc_shift: int = 4            # tau = 16 samples @50 Hz = 0.32 s
    fir: tuple = tuple(PPG_FIR)
    refractory: int = 15         # 0.30 s @50 Hz -> max 200 BPM
    thr_min: int = 16            # counts after filtering
    thr_frac: int = 8            # 0.5 x envelope
    env_attack: int = 2
    env_decay: int = 6
    ibi_min: int = 15            # 200 BPM
    ibi_max: int = 75            # 40 BPM
    lock_n: int = 4
    gate_shift: int = 2          # +-25 %
    unlock_n: int = 4
    avg_shift: int = 2            # EMA over ~4 beats
    refr_frac: int = 10          # refractory = avg_ibi * 10/16 once locked
    hr_lo_q4: int = 40 * 16
    hr_hi_q4: int = 180 * 16

    @property
    def fs(self):
        return self.fs_in // self.decim

    @property
    def bpm_num(self):
        return 60 * self.fs * 256      # Q4 BPM from Q4 samples


class PpgModel:
    def __init__(self, p: PpgParams = PpgParams()):
        self.p = p
        self.dc = DcRemover(p.dc_shift)
        self.fir = Fir8(p.fir)
        self.pk = PeakDetector(PeakParams(p.refractory, p.thr_min, p.thr_frac,
                                          p.env_attack, p.env_decay))
        self.phase = 0
        self.pair = 0
        self.n_acc = 0
        self.rejects = 0
        self.avg_q4 = 0
        self.last_ibi = 0
        self.prev_dt = 0
        self.bpm_q4 = 0
        self.beats = 0

    @property
    def locked(self):
        return self.n_acc >= self.p.lock_n

    def _veto(self, dt: int, prom: int) -> bool:
        """While locked, a peak arriving earlier than avg - avg/4 is an extra
        (noise / dicrotic) peak: ignore it so it does not restart the IBI timer."""
        if not self.locked:
            return False
        return (dt << 4) < self.avg_q4 - asr(self.avg_q4, self.p.gate_shift)

    def _ibi(self, dt: int) -> int:
        """Called for every accepted beat. Returns 1 if the IBI updated the average."""
        p = self.p
        in_band = p.ibi_min <= dt <= p.ibi_max
        if self.locked:
            if in_band and (dt << 4) <= self.avg_q4 + asr(self.avg_q4, p.gate_shift):
                self.avg_q4 += asr((dt << 4) - self.avg_q4, p.avg_shift)
                self.rejects = 0
                self.last_ibi = dt
                return 1
            # late beat (missed beat, artifact, or a real HR change)
            self.rejects += 1
            if self.rejects >= p.unlock_n:
                self.n_acc, self.rejects, self.prev_dt = 0, 0, 0
            return 0
        # acquisition: need lock_n consecutive IBIs within +-1/2**gate_shift of each other
        if in_band and self.prev_dt and abs(dt - self.prev_dt) <= asr(self.prev_dt, p.gate_shift):
            self.n_acc += 1
            self.avg_q4 += asr((dt << 4) - self.avg_q4, 1)    # fast average while acquiring
        else:
            self.n_acc = 1 if in_band else 0
            self.avg_q4 = dt << 4 if in_band else 0
        self.prev_dt = dt if in_band else 0
        self.last_ibi = dt if in_band else self.last_ibi
        check_range(self.avg_q4, 12, signed=False)
        return int(in_band and self.locked)

    def step(self, raw: int):
        """One 100 Hz input sample. Returns a stage dict on processed (50 Hz)
        samples, None on the samples that are only accumulated."""
        p = self.p
        self.pair += raw
        self.phase += 1
        if self.phase < p.decim:
            return None
        x = self.pair >> (p.decim - 1)      # pair average (decim in {1, 2})
        self.pair, self.phase = 0, 0
        x = -x if p.invert else x
        hp = self.dc.step(x)
        lp = self.fir.step(hp)
        thr = max(p.thr_min, asr(self.pk.env * p.thr_frac, 4))
        # adaptive refractory once locked: 5/8 of the average IBI (dicrotic wave)
        refr = p.refractory
        if self.locked:
            refr = max(refr, asr(self.avg_q4 * p.refr_frac, 8))
        is_peak, dt, prom = self.pk.step(lp, refr, self._veto)
        acc = self._ibi(dt) if is_peak else 0
        if acc and self.locked:          # BPM register holds its value while relocking
            self.bpm_q4 = udiv(p.bpm_num, self.avg_q4, 12)
        self.beats += int(is_peak)
        hr_irq = int(self.locked and acc and (self.bpm_q4 < p.hr_lo_q4 or self.bpm_q4 > p.hr_hi_q4))
        return {"x": x, "hp": hp, "lp": lp, "thr": thr, "env": self.pk.env,
                "beat": int(is_peak), "dt": dt, "prom": prom, "refr": refr, "ibi_acc": acc, "ibi": self.last_ibi,
                "avg_q4": self.avg_q4, "locked": int(self.locked), "bpm_q4": self.bpm_q4,
                "hr_irq": hr_irq}

    def run(self, raw):
        out = []
        for v in raw:
            r = self.step(int(v))
            if r is not None:
                out.append(r)
        return out
