#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Accuracy of the WSH-1 golden models against synthetic ground truth.

  python3 -m model.evaluate            full suite (~10 min on 4 cores), writes
                                        docs/01-model-results.md, exit 1 on FAIL
  python3 -m model.evaluate --quick    small suite for pytest / CI (~1 min)

Acceptance (docs/PROJECT_BRIEF.md Phase 1, metric definitions in
docs/verification-plan.md):
  A1 steps   : |count - truth| / truth <= 3 % on every walk and run trace
  A2 rest    : < 5 false steps/min on every rest trace
  A3 BPM     : on every clean PPG trace, >= 95 % of 1-s BPM readings (after
               10 s) within +-5 BPM of 60 / mean(last 8 true IBIs)
  A4 VAD det : >= 95 % of speech onsets detected (VAD rising edge within
               [-50 ms, +500 ms] of the onset, before the burst ends) for
               every noise type at SNR >= 10 dB
  A5 VAD fa  : < 1 false trigger/min on every noise-only trace
"""
import argparse
import os
import sys
import time
from multiprocessing import Pool

import numpy as np

from . import gen_audio as ga
from . import gen_gait as gg
from . import gen_ppg as gp
from .activity import ActivityModel
from .ppg import PpgModel
from .vad import FRAME, VadModel

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


# ------------------------------------------------------------------ jobs
def job_steps(args):
    kind, seed, cad = args
    d = (gg.walk(seed=seed, cadence=cad, run=(kind == "run")) if kind in ("walk", "run")
         else gg.rest(seed=seed) if kind == "rest" else gg.arm_swing(seed=seed))
    m = ActivityModel()
    tr = m.run(d["acc"])
    mins = len(d["acc"]) / d["fs"] / 60
    raises = sum(r["wrist_raise"] for r in tr)
    return {"kind": kind, "seed": seed, "cad": cad, "true": len(d["step_times"]),
            "count": m.step_count, "minutes": mins, "false_raises": raises}


def job_raise(args):
    walking, seed = args
    d = gg.wrist_raises(seed=seed, walking=walking)
    m = ActivityModel()
    tr = m.run(d["acc"])
    ev = np.array([k / d["fs"] for k, r in enumerate(tr) if r["wrist_raise"]])
    hit = [ev[(ev >= t) & (ev <= t + 2.0)] for t in d["raise_times"]]
    lat = [h[0] - t for h, t in zip(hit, d["raise_times"]) if len(h)]
    fa = sum(not np.any((e >= d["raise_times"]) & (e <= d["raise_times"] + 3.5)) for e in ev)
    return {"walking": walking, "seed": seed, "n": len(d["raise_times"]),
            "det": sum(len(h) > 0 for h in hit), "fa": fa, "lat": lat}


def job_ppg(args):
    bpm, seed, motion = args
    d = gp.ppg(seed=seed, bpm=bpm, motion=motion)
    m = PpgModel()
    tr = m.run(d["raw"])
    fs = m.p.fs
    errs, errs_motion = [], []
    for k in range(10 * fs, len(tr), fs):
        tb = gp.true_bpm_at(d["beat_times"], k / fs)
        if tb is None:
            continue
        rep = tr[k]["bpm_q4"] / 16
        e = abs(rep - tb) if rep > 0 else 999.0
        in_motion = d["motion_mask"][max(0, k * 2 - 800):k * 2 + 1].any()   # last 8 s @100 Hz
        (errs_motion if in_motion else errs).append(e)
    return {"bpm": bpm, "seed": seed, "motion": motion, "errs": errs, "errs_motion": errs_motion,
            "beats_true": len(d["beat_times"]), "beats_det": m.beats}


def _vad_onsets(pcm):
    fr = VadModel().run(pcm)
    on = np.array([(k + 1) * FRAME / 16000 for k, f in enumerate(fr) if f["onset"]])
    act = float(np.mean([f["active"] for f in fr])) if fr else 0.0
    return on, act


def job_vad(args):
    kind, snr, seed, nb = args
    d = ga.scene(seed=seed, noise_kind=kind, snr_db=snr, n_bursts=nb)
    on, _ = _vad_onsets(d["pcm"])
    lat = []
    for a, b in zip(d["onsets"], d["offsets"]):
        h = on[(on >= a - 0.05) & (on <= b)]
        lat.append(h[0] - a if len(h) else None)
    fa = sum(not np.any((t >= d["onsets"] - 0.05) & (t <= d["offsets"] + 0.5)) for t in on)
    return {"kind": kind, "snr": snr, "seed": seed, "lat": lat, "fa": fa,
            "minutes": len(d["pcm"]) / 16000 / 60}


def job_noise(args):
    kind, dbfs, steps, seed, dur = args
    if kind == "silence":
        rng = np.random.default_rng(seed)
        pcm = np.round(rng.normal(0, 0.5, int(dur * 16000))).astype(np.int16)   # +-1 LSB dither
    else:
        pcm = ga.noise_only(seed=seed, noise_kind=kind, dbfs=dbfs, dur=dur, level_steps=steps)["pcm"]
    on, act = _vad_onsets(pcm)
    return {"kind": kind, "dbfs": dbfs, "steps": steps, "seed": seed,
            "fa": len(on), "minutes": dur / 60, "active": act}


# --------------------------------------------------------------- suites
def suites(quick):
    s = 2 if quick else 5
    steps = ([("walk", k, c) for c in (1.6, 1.8, 2.0, 2.2) for k in range(s)]
             + [("run", k, c) for c in (2.6, 2.8, 3.0) for k in range(max(1, s - 2))]
             + [("rest", k, 0) for k in range(2 if quick else 6)]
             + [("armswing", k, 0) for k in range(1 if quick else 3)])
    raises = [(w, k) for w in (False, True) for k in range(1 if quick else 5)]
    bpms = (50, 72, 110, 150, 180) if quick else (50, 60, 72, 90, 110, 130, 150, 165, 180)
    ppg = ([(b, k, False) for b in bpms for k in range(1 if quick else 4)]
           + [(b, k, True) for b in (60, 90, 130) for k in range(1 if quick else 3)])
    snrs = (10, 20) if quick else (0, 5, 10, 15, 20)
    kinds = ("white", "pink", "brown", "hum")
    vad = [(n, r, k, 25 if quick else 50) for n in kinds for r in snrs for k in range(1 if quick else 4)]
    lv = (-46,) if quick else (-66, -46, -36)
    noise = ([(n, l, st, k, 120 if quick else 300) for n in kinds for l in lv
              for st in ((True,) if quick else (False, True)) for k in range(1 if quick else 2)]
             + [("silence", -99, False, 0, 60)])
    return steps, raises, ppg, vad, noise


def evaluate(quick=False, procs=4):
    t0 = time.time()
    steps, raises, ppg, vad, noise = suites(quick)
    with Pool(procs) as pool:
        r_noise = pool.map_async(job_noise, noise)
        r_vad = pool.map_async(job_vad, vad)
        r_steps = pool.map_async(job_steps, steps)
        r_raise = pool.map_async(job_raise, raises)
        r_ppg = pool.map_async(job_ppg, ppg)
        R = {"steps": r_steps.get(), "raise": r_raise.get(), "ppg": r_ppg.get(),
             "vad": r_vad.get(), "noise": r_noise.get()}
    R["runtime_s"] = time.time() - t0
    return R


def summarize(R):
    out, acc = [], {}
    st = R["steps"]
    gait = [r for r in st if r["kind"] in ("walk", "run")]
    errs = [(r["count"] - r["true"]) / r["true"] * 100 for r in gait]
    worst = max(gait, key=lambda r: abs(r["count"] - r["true"]) / r["true"])
    acc["A1 steps within +-3 % (walk/run)"] = (
        max(abs(e) for e in errs) <= 3.0,
        f"{len(gait)} traces, error {min(errs):+.2f} .. {max(errs):+.2f} %, "
        f"total {sum(r['count'] for r in gait)} / {sum(r['true'] for r in gait)} steps; "
        f"worst {worst['kind']} {worst['cad']} Hz seed {worst['seed']}")
    rest = [r for r in st if r["kind"] == "rest"]
    rates = [r["count"] / r["minutes"] for r in rest]
    acc["A2 < 5 false steps/min at rest"] = (
        max(rates) < 5, f"{len(rest)} x {rest[0]['minutes']:.0f} min, max {max(rates):.2f}/min, "
                        f"total {sum(r['count'] for r in rest)} false steps")
    pp = [r for r in R["ppg"] if not r["motion"]]
    within = [np.mean(np.array(r["errs"]) <= 5) * 100 for r in pp]
    allerr = np.concatenate([r["errs"] for r in pp])
    acc["A3 BPM within +-5 (clean PPG)"] = (
        min(within) >= 95, f"{len(pp)} traces 50-180 BPM, worst trace {min(within):.1f} % of readings "
                           f"within +-5, MAE {np.mean(allerr):.2f} BPM, p95 {np.percentile(allerr, 95):.2f}, "
                           f"max {np.max(allerr):.1f}")
    vd = R["vad"]
    rows = {}
    for r in vd:
        rows.setdefault((r["kind"], r["snr"]), []).extend(r["lat"])
    det = {k: np.mean([x is not None and x <= 0.5 for x in v]) * 100 for k, v in rows.items()}
    det300 = {k: np.mean([x is not None and x <= 0.3 for x in v]) * 100 for k, v in rows.items()}
    hi = [v for (k, s), v in det.items() if s >= 10]
    acc["A4 VAD onset detection >= 95 % at >= 10 dB"] = (
        min(hi) >= 95, f"min over noise types and SNR >= 10 dB: {min(hi):.1f} % "
                       f"({sum(len(v) for (k, s), v in rows.items() if s >= 10)} onsets); "
                       f"with a 300 ms window: {min(v for (k, s), v in det300.items() if s >= 10):.1f} %")
    nz = R["noise"]
    fr = [r["fa"] / r["minutes"] for r in nz]
    acc["A5 VAD < 1 false trigger/min (noise only)"] = (
        max(fr) < 1, f"{len(nz)} traces, {sum(r['minutes'] for r in nz):.0f} min, "
                     f"{sum(r['fa'] for r in nz)} triggers, worst {max(fr):.2f}/min; "
                     f"VAD active on noise <= {max(r['active'] for r in nz) * 100:.1f} % of the time")
    ok = all(v[0] for v in acc.values())

    out.append("# Phase 1 golden-model results\n")
    out.append("Generated by `python3 -m model.evaluate` (do not edit by hand). "
               f"Suite runtime {R['runtime_s']:.0f} s on 4 processes.\n")
    out.append("## Acceptance\n\n| Criterion | Result | Evidence |\n|---|---|---|")
    for k, (p, ev) in acc.items():
        out.append(f"| {k} | {'PASS' if p else 'FAIL'} | {ev} |")
    out.append("\n## Steps (IMU channel)\n\n| Scenario | Cadence (Hz) | Seeds | True | Counted | Error |\n|---|---|---|---|---|---|")
    for kind in ("walk", "run"):
        for cad in sorted({r["cad"] for r in st if r["kind"] == kind}):
            g = [r for r in st if r["kind"] == kind and r["cad"] == cad]
            t, c = sum(r["true"] for r in g), sum(r["count"] for r in g)
            out.append(f"| {kind} | {cad} | {len(g)} | {t} | {c} | {(c - t) / t * 100:+.2f} % |")
    for kind, label in (("rest", "rest (false steps)"), ("armswing", "arm swing, no steps (false steps)")):
        g = [r for r in st if r["kind"] == kind]
        if g:
            m = sum(r["minutes"] for r in g)
            out.append(f"| {label} | - | {len(g)} | 0 | {sum(r['count'] for r in g)} | "
                       f"{sum(r['count'] for r in g) / m:.2f} /min |")
    rz = R["raise"]
    out.append("\n## Wrist raise\n\n| Scenario | Events | Detected | False | Median latency |\n|---|---|---|---|---|")
    for w in (False, True):
        g = [r for r in rz if r["walking"] == w]
        lat = [x for r in g for x in r["lat"]]
        out.append(f"| {'while walking' if w else 'standing'} | {sum(r['n'] for r in g)} | "
                   f"{sum(r['det'] for r in g)} | {sum(r['fa'] for r in g)} | {np.median(lat):.2f} s |")
    neg_h = sum(r["minutes"] for r in st) / 60
    out.append(f"| false raises during walk/run/rest/arm-swing traces | - | - | "
               f"{sum(r['false_raises'] for r in st)} in {neg_h:.2f} h | - |")
    out.append("\n## Heart rate (PPG channel)\n\n| BPM | Traces | Readings within +-5 | MAE | Max error | Beats detected / true |\n|---|---|---|---|---|---|")
    for b in sorted({r["bpm"] for r in pp}):
        g = [r for r in pp if r["bpm"] == b]
        e = np.concatenate([r["errs"] for r in g])
        out.append(f"| {b} | {len(g)} | {np.mean(e <= 5) * 100:.1f} % | {np.mean(e):.2f} | {np.max(e):.1f} | "
                   f"{sum(r['beats_det'] for r in g)} / {sum(r['beats_true'] for r in g)} |")
    pm = [r for r in R["ppg"] if r["motion"]]
    if pm:
        em = np.concatenate([r["errs_motion"] for r in pm])
        eq = np.concatenate([r["errs"] for r in pm])
        out.append(f"| with motion artifacts: readings during/within 8 s of artifacts | {len(pm)} | "
                   f"{np.mean(em <= 5) * 100:.1f} % | {np.mean(np.minimum(em, 999)):.1f} | {np.max(em):.0f} | - |")
        out.append(f"| with motion artifacts: readings away from artifacts | {len(pm)} | "
                   f"{np.mean(eq <= 5) * 100:.1f} % | {np.mean(eq):.2f} | {np.max(eq):.1f} | - |")
    out.append("\n## Voice activity\n\nOnset detected = VAD rising edge within [-50 ms, +500 ms] of the burst onset.\n")
    snrs = sorted({s for _, s in rows})
    out.append("| Noise | " + " | ".join(f"{s} dB" for s in snrs) + " | p50 / p95 latency @10 dB |")
    out.append("|---|" + "---|" * (len(snrs) + 1))
    for kind in ("white", "pink", "brown", "hum"):
        lat10 = [x for x in rows.get((kind, 10), []) if x is not None]
        out.append(f"| {kind} | " + " | ".join(f"{det[(kind, s)]:.1f} %" for s in snrs)
                   + f" | {np.median(lat10) * 1000:.0f} / {np.percentile(lat10, 95) * 1000:.0f} ms |")
    fa_sp = sum(r["fa"] for r in vd)
    out.append(f"\nFalse triggers inside speech scenes (between bursts): {fa_sp} in "
               f"{sum(r['minutes'] for r in vd):.0f} min.\n")
    out.append("| Noise only | Level (dBFS) | Level steps +-6 dB | Seed | Minutes | Triggers | Per min | VAD active |\n|---|---|---|---|---|---|---|---|")
    for r in nz:
        out.append(f"| {r['kind']} | {r['dbfs']} | {'yes' if r['steps'] else 'no'} | {r['seed']} | {r['minutes']:.0f} | "
                   f"{r['fa']} | {r['fa'] / r['minutes']:.2f} | {r['active'] * 100:.1f} % |")
    return ok, "\n".join(out) + "\n", acc


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--procs", type=int, default=4)
    ap.add_argument("--out", default=None, help="markdown report path (full run default: docs/01-model-results.md)")
    a = ap.parse_args()
    R = evaluate(a.quick, a.procs)
    ok, md, acc = summarize(R)
    for k, (p, ev) in acc.items():
        print(f"{'PASS' if p else 'FAIL'}  {k}: {ev}")
    out = a.out or (None if a.quick else os.path.join(ROOT, "docs", "01-model-results.md"))
    if out:
        with open(out, "w") as f:
            f.write(md)
        print(f"report: {os.path.relpath(out, ROOT)}  ({R['runtime_s']:.0f} s)")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
