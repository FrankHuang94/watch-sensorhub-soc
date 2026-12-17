# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Bit-exact golden model of the IMU channel of wsh_signal_engine.

Input : one 3-axis accelerometer sample per call, int16, 4096 LSB/g (+-8 g).
Output: step count, step / wrist-raise events, and every intermediate stage
        (returned by step() for bit-exact comparison with RTL in Phase 3).

Pipeline per sample (all integer, see docs/01-spec.md section 7):
  1. mag   = (30*max + 13*mid + 9*min) >> 5 of |ax|,|ay|,|az|  (u17, +-6.2 %)
  2. hp    = mag - EMA baseline                                   (s18)
  3. lp    = 8-tap FIR low-pass                                   (s18)
  4. peak  = adaptive-threshold peak detector + refractory
  5. steps = peaks qualified by cadence: STEP_QUAL regular peaks in a row
             start a walking bout (and are all counted); afterwards every
             peak within STEP_MAX samples counts immediately.
  Wrist raise (parallel): per-axis gravity EMA + state machine.
"""
from dataclasses import dataclass

from .engine import DcRemover, Fir8, PeakDetector, PeakParams
from .fxp import asr, check_range

G = 4096  # LSB per g

# Low-pass FIR for fs = 50 Hz, cutoff 5 Hz (scipy firwin(8, 5, fs=50) in Q8,
# rounded so the taps sum to exactly 256). Symmetric -> linear phase.
IMU_FIR = [2, 12, 42, 72, 72, 42, 12, 2]


@dataclass
class ActivityParams:
    fs: int = 50
    dc_shift: int = 6             # baseline EMA, tau = 64 samples = 1.28 s
    fir: tuple = tuple(IMU_FIR)
    refractory: int = 13          # 0.26 s -> max cadence 3.85 steps/s
    thr_min: int = 410            # 0.10 g prominence floor (rest rejection)
    thr_frac: int = 6             # threshold = 6/16 x prominence envelope
    env_attack: int = 2
    env_decay: int = 7            # envelope halves in ~89 samples (1.8 s)
    step_max: int = 100           # 2.0 s: longer gap ends a walking bout
    step_qual: int = 4            # regular peaks needed to start a bout
    reg_tol_shift: int = 1        # regular if |dt - last_dt| <= last_dt >> 1
    # wrist raise
    wr_g_shift: int = 3           # gravity EMA, tau = 8 samples = 0.16 s
    wr_z_lo: int = 1638           # 0.40 g: "face not up" (arm down / sideways)
    wr_z_hi: int = 3277           # 0.80 g: face up
    wr_xy_max: int = 2048         # |gx|,|gy| < 0.5 g when face up
    wr_win: int = 50              # down->up transition within 1.0 s
    wr_hold: int = 10             # stay face-up 0.2 s
    wr_mot_max: int = 819         # | |a| - 1 g | < 0.2 g while holding (still)


class ActivityModel:
    def __init__(self, p: ActivityParams = ActivityParams()):
        self.p = p
        self.dc = DcRemover(p.dc_shift)
        self.fir = Fir8(p.fir)
        self.pk = PeakDetector(PeakParams(p.refractory, p.thr_min, p.thr_frac,
                                          p.env_attack, p.env_decay))
        self.step_count = 0
        self.walking = False
        self.run_len = 0          # regular peaks in the current candidate run
        self.last_dt = 0
        self.since_step = 0       # samples since last peak (bout timeout)
        # wrist raise state
        self.g_acc = None         # per-axis gravity EMA, Q.8
        self.t_down = 1 << 12     # samples since gz was last below wr_z_lo (sat 12b)
        self.hold = 0
        self.wr_armed = True
        self.wr_count = 0

    @staticmethod
    def magnitude(ax: int, ay: int, az: int) -> int:
        a = sorted((abs(ax), abs(ay), abs(az)), reverse=True)
        return check_range(asr(30 * a[0] + 13 * a[1] + 9 * a[2], 5), 17, signed=False)

    def _steps(self, is_peak: bool, dt: int) -> int:
        """Cadence qualification. Returns number of steps added this sample."""
        p = self.p
        added = 0
        self.since_step = min(self.since_step + 1, 1 << 12)
        if is_peak:
            in_band = p.refractory <= dt <= p.step_max
            regular = in_band and (self.run_len == 0 or self.last_dt == 0 or
                                   abs(dt - self.last_dt) <= asr(self.last_dt, p.reg_tol_shift))
            if self.walking:
                if in_band:
                    added = 1
                else:                       # gap too long: bout ended, restart run
                    self.walking, self.run_len = False, 1
            else:
                self.run_len = self.run_len + 1 if regular else 1
                if self.run_len >= p.step_qual:
                    added = self.run_len    # count the qualifying peaks too
                    self.walking = True
                    self.run_len = 0
            self.last_dt = dt if in_band else 0
            self.since_step = 0
        elif self.since_step > p.step_max:
            self.walking, self.run_len, self.last_dt = False, 0, 0
        self.step_count = (self.step_count + added) & 0xFFFFFFFF
        return added

    def _wrist(self, ax: int, ay: int, az: int, mag: int) -> bool:
        p = self.p
        if self.g_acc is None:
            self.g_acc = [ax << 8, ay << 8, az << 8]
        for i, a in enumerate((ax, ay, az)):
            self.g_acc[i] += asr((a << 8) - self.g_acc[i], p.wr_g_shift)
        gx, gy, gz = (asr(v, 8) for v in self.g_acc)
        self.gravity = (gx, gy, gz)
        if gz < p.wr_z_lo:
            self.t_down = 0
            self.wr_armed = True
            self.hold = 0
        else:
            self.t_down = min(self.t_down + 1, 1 << 12)
        up = gz > p.wr_z_hi and abs(gx) < p.wr_xy_max and abs(gy) < p.wr_xy_max
        still = abs(mag - G) < p.wr_mot_max
        event = False
        if self.wr_armed and up and still and self.t_down - self.hold <= p.wr_win:
            self.hold += 1
            if self.hold >= p.wr_hold:
                event = True
                self.wr_armed = False      # re-arm only after face leaves "up"
                self.wr_count += 1
        elif not (up and still):
            self.hold = 0
        return event

    def step(self, ax: int, ay: int, az: int) -> dict:
        mag = self.magnitude(ax, ay, az)
        hp = self.dc.step(mag)
        lp = self.fir.step(hp)
        thr = max(self.pk.p.thr_min, asr(self.pk.env * self.pk.p.thr_frac, 4))
        is_peak, dt, prom = self.pk.step(lp)
        added = self._steps(is_peak, dt)
        wr = self._wrist(ax, ay, az, mag)
        return {"mag": mag, "hp": hp, "lp": lp, "thr": thr, "env": self.pk.env,
                "peak": int(is_peak), "dt": dt, "prom": prom, "trough": self.pk.trough, "steps_added": added,
                "step_count": self.step_count, "walking": int(self.walking),
                "wrist_raise": int(wr)}

    def run(self, acc):
        """acc: iterable of (ax, ay, az) int16 rows. Returns list of stage dicts."""
        return [self.step(int(x), int(y), int(z)) for x, y, z in acc]
