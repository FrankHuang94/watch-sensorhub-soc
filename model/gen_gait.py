# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Synthetic wrist-worn accelerometer traces with ground truth (no datasets).

Physics-lite model of a watch on the left wrist:
  device frame: x along the forearm toward the hand, z out of the watch face,
  y = z cross x. The accelerometer measures specific force f = R^T (g_up + a),
  i.e. +1 g on the axis pointing up when still.
  - arm hanging, face sideways  -> f ~ (-1, 0, 0) g
  - forearm horizontal, face up -> f ~ ( 0, 0, +1) g (wrist raise target)
Walking/running: arm pendulum swing at half the step rate (rotation about the
lateral axis, with centripetal/tangential terms), a vertical body bounce at the
step rate with heel-strike transients, step-interval jitter, per-trace random
mounting tilt, sensor bias, white noise, 4096 LSB/g quantization.

Every generator returns a dict: acc (N x 3 int16), fs, step_times (s),
raise_times (s, onset of each wrist raise), kind, and meta.
"""
import numpy as np
from scipy.spatial.transform import Rotation as Rot, Slerp

G_LSB = 4096
FS = 50
R_ARM = 0.6        # m, shoulder -> wrist
G0 = 9.81

# base orientations (device->world rotation): columns are device axes in world
_R_DOWN = Rot.from_matrix(np.column_stack([(0, 0, -1), (1, 0, 0), (0, -1, 0)]))
_R_UP = Rot.from_matrix(np.column_stack([(1, 0, 0), (0, 1, 0), (0, 0, 1)]))
_LATERAL = np.array([0.0, 1.0, 0.0])   # swing rotation axis (world y)


def _sensor(rng, rot_dw: Rot, a_world: np.ndarray, a_dev_extra: np.ndarray, fs=FS,
            noise_g=0.012, bias_g=0.03):
    """rot_dw: Rotation (N) device->world; a_world: N x 3 linear accel in g."""
    up = np.array([0.0, 0.0, 1.0])
    f_world = up[None, :] + a_world
    f_dev = rot_dw.inv().apply(f_world) + a_dev_extra
    f_dev += rng.uniform(-bias_g, bias_g, 3)[None, :]
    f_dev += rng.normal(0, noise_g, f_dev.shape)
    return np.clip(np.round(f_dev * G_LSB), -32768, 32767).astype(np.int16)


def _mount(rng, deg=12):
    return Rot.from_rotvec(np.deg2rad(rng.uniform(-deg, deg, 3)))


def _step_times(rng, t0, t1, cadence, jitter=0.03, drift=0.04):
    ts, t = [], t0 + rng.uniform(0, 0.3)
    while True:
        c = cadence * (1 + drift * np.sin(2 * np.pi * (t - t0) / 37.0))
        t += (1 / c) * (1 + rng.normal(0, jitter))
        if t >= t1:
            return np.array(ts)
        ts.append(t)


def _gait_signals(rng, t, steps, run, swing_deg):
    """World linear acceleration (g) and arm angle (rad) for a list of steps."""
    n = len(t)
    a = np.zeros((n, 3))
    theta = np.zeros(n)
    if len(steps) < 2:
        return a, theta
    # continuous step phase: k + fraction between step k and k+1
    idx = np.searchsorted(steps, t) - 1
    valid = (idx >= 0) & (idx < len(steps) - 1)
    ph = np.zeros(n)
    k = np.clip(idx, 0, len(steps) - 2)
    ph[valid] = (k[valid] + (t[valid] - steps[k[valid]]) /
                 (steps[k[valid] + 1] - steps[k[valid]]))
    amp_v = (rng.uniform(0.9, 1.3) if run else rng.uniform(0.18, 0.32))
    per_step_amp = 1 + 0.15 * rng.normal(size=len(steps) + 1)
    sa = per_step_amp[np.clip(np.floor(ph).astype(int), 0, len(steps))]
    w = 2 * np.pi * ph
    vert = amp_v * sa * (np.cos(w) + 0.35 * np.cos(2 * w + 0.6))
    # heel-strike transient: damped 12 Hz ring right after each step
    for ts in steps:
        m = (t >= ts) & (t < ts + 0.15)
        dt = t[m] - ts
        hs = (1.2 if run else 0.25) * rng.uniform(0.7, 1.3)
        vert[m] += hs * np.exp(-dt / 0.03) * np.sin(2 * np.pi * 12 * dt)
    fwd = (0.15 if not run else 0.35) * sa * np.sin(w + 0.4)
    a[valid, 2] = vert[valid]
    a[valid, 0] = fwd[valid]
    # arm swing: half the step rate
    theta[valid] = np.deg2rad(swing_deg) * np.sin(np.pi * ph[valid] + rng.uniform(0, 0.3))
    return a, theta


def _arm_terms(theta, fs, r):
    """Centripetal (-x, toward shoulder) and tangential (+z) accel in device frame (g)."""
    om = np.gradient(theta) * fs
    al = np.gradient(om) * fs
    extra = np.zeros((len(theta), 3))
    extra[:, 0] = -r * om ** 2 / G0
    extra[:, 2] = r * al / G0
    return extra


def walk(seed=0, cadence=1.8, dur=120.0, run=False, rest=5.0, fs=FS):
    """Rest `rest` s, walk/run for `dur` s at `cadence` steps/s, rest again."""
    rng = np.random.default_rng(seed)
    n = int((dur + 2 * rest) * fs)
    t = np.arange(n) / fs
    steps = _step_times(rng, rest, rest + dur, cadence)
    a, theta = _gait_signals(rng, t, steps, run, rng.uniform(30, 45) if run else rng.uniform(15, 30))
    r = 0.35 if run else R_ARM
    base = _R_DOWN if not run else Rot.from_rotvec(np.deg2rad(70) * _LATERAL) * _R_DOWN
    rot = Rot.from_rotvec(theta[:, None] * _LATERAL[None, :]) * (base * _mount(rng))
    acc = _sensor(rng, rot, a, _arm_terms(theta, fs, r), fs)
    return {"acc": acc, "fs": fs, "step_times": steps, "raise_times": np.array([]),
            "kind": "run" if run else "walk", "meta": {"cadence": cadence, "seed": seed}}


def rest(seed=0, dur=600.0, fs=FS):
    """Sitting at a desk: noise, typing-like micro-motion bursts, posture shifts."""
    rng = np.random.default_rng(seed)
    n = int(dur * fs)
    t = np.arange(n) / fs
    # forearm resting on a desk, face up-ish, slow posture changes every 5-30 s
    keys = [0.0]
    while keys[-1] < dur:
        keys.append(keys[-1] + rng.uniform(5, 30))
    rots = [_R_UP * _mount(rng, 35) for _ in keys]
    rot = Slerp(keys, Rot.concatenate(rots))(np.clip(t, 0, keys[-1]))
    a = np.zeros((n, 3))
    # typing / fidgeting bursts: band-limited 2-8 Hz noise, 0.02-0.08 g
    nb = int(dur / 20)
    for _ in range(nb):
        s = rng.uniform(0, dur - 5)
        m = (t >= s) & (t < s + rng.uniform(1, 5))
        x = rng.normal(0, 1, (m.sum(), 3))
        k = np.ones(5) / 5
        x = np.apply_along_axis(lambda v: np.convolve(v, k, "same"), 0, x)
        a[m] += x * rng.uniform(0.02, 0.08)
    acc = _sensor(rng, rot, a, np.zeros((n, 3)), fs)
    return {"acc": acc, "fs": fs, "step_times": np.array([]), "raise_times": np.array([]),
            "kind": "rest", "meta": {"seed": seed}}


def arm_swing(seed=0, dur=120.0, fs=FS):
    """Standing still and swinging the arm / gesturing: periodic, but no steps."""
    rng = np.random.default_rng(seed)
    n = int(dur * fs)
    t = np.arange(n) / fs
    f = rng.uniform(0.8, 1.1)          # pendulum frequency (Hz)
    amp = np.deg2rad(rng.uniform(20, 40))
    theta = amp * np.sin(2 * np.pi * f * t) * (1 + 0.1 * np.sin(2 * np.pi * t / 13))
    rot = Rot.from_rotvec(theta[:, None] * _LATERAL[None, :]) * (_R_DOWN * _mount(rng))
    acc = _sensor(rng, rot, np.zeros((n, 3)), _arm_terms(theta, fs, R_ARM), fs)
    return {"acc": acc, "fs": fs, "step_times": np.array([]), "raise_times": np.array([]),
            "kind": "armswing", "meta": {"f": f, "seed": seed}}


def wrist_raises(seed=0, n_events=20, walking=False, fs=FS):
    """Arm down (standing or walking), raise to look at the watch, hold, lower."""
    rng = np.random.default_rng(seed)
    gaps = rng.uniform(4, 8, n_events)
    rise = rng.uniform(0.4, 0.9, n_events)
    hold = rng.uniform(1.5, 3.0, n_events)
    lower = rng.uniform(0.4, 0.8, n_events)
    dur = float(np.sum(gaps + rise + hold + lower) + 3)
    n = int(dur * fs)
    t = np.arange(n) / fs
    mount = _mount(rng, 8)
    key_t, key_r, raise_times = [0.0], [_R_DOWN * mount], []
    tt = 0.0
    for g, r_, h, lo in zip(gaps, rise, hold, lower):
        tt += g
        key_t.append(tt); key_r.append(_R_DOWN * mount)
        raise_times.append(tt)
        up = _R_UP * _mount(rng, 15) * mount
        tt += r_; key_t.append(tt); key_r.append(up)
        tt += h; key_t.append(tt); key_r.append(up)
        tt += lo; key_t.append(tt); key_r.append(_R_DOWN * mount)
    key_t.append(dur); key_r.append(_R_DOWN * mount)
    rot = Slerp(key_t, Rot.concatenate(key_r))(t)
    a = np.zeros((n, 3))
    steps = np.array([])
    extra = np.zeros((n, 3))
    if walking:
        steps = _step_times(rng, 1.0, dur - 1, rng.uniform(1.6, 2.0))
        a, theta = _gait_signals(rng, t, steps, False, rng.uniform(15, 25))
        # no swing while the watch is being looked at
        for rt, r_, h in zip(raise_times, rise, hold):
            m = (t >= rt) & (t < rt + r_ + h)
            theta[m] = 0.0
        rot = Rot.from_rotvec(theta[:, None] * _LATERAL[None, :]) * rot
        extra = _arm_terms(theta, fs, R_ARM)
    # the raise itself: smooth lift acceleration ~0.3 g
    acc = _sensor(rng, rot, a, extra, fs)
    return {"acc": acc, "fs": fs, "step_times": steps, "raise_times": np.array(raise_times),
            "kind": "raise_walk" if walking else "raise", "meta": {"seed": seed}}
