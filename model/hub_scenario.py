#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Phase 5 end-to-end demo scenario: the traces the SoC testbench's device models
play to `sw/wsh/hub.c`, and the golden-model results the firmware must report.

Scenario (6 s): walking with one wrist raise (IMU, 50 Hz), a 72 BPM pulse (PPG,
100 Hz raw), pink noise with two speech bursts at 15 dB SNR (microphone, 16 kHz).
Fixed seeds, chosen so every detector fires inside the 6 s.

Time compression: the simulation runs every stream 6x faster than real time
(same factor for all, so the scenario stays physically consistent; 6x is the
I2S receiver's fastest bit clock). The models
are sample-indexed, so the results do not depend on the factor.

Usage: python3 -m model.hub_scenario --out build/hub     (writes imu/ppg/audio .hex)
"""
import argparse
from pathlib import Path

import numpy as np

from . import gen_audio, gen_gait, gen_ppg
from .activity import ActivityModel
from .ppg import PpgModel, PpgParams
from .vad import FRAME, VadModel

T_SCENE = 6.0          # seconds the firmware runs
T_DATA = 6.5           # seconds of data (margin: the models never wrap)
SEEDS = {"imu": 3, "ppg": 3, "audio": 2}

# firmware configuration that changes model behaviour (sw/wsh/hub.c must match)
GOAL_FIRST, GOAL_STEP = 4, 4            # STEP_GOAL at 4, 8, 12, ... steps
HR_LO_Q4, HR_HI_Q4 = 40 * 16, 65 * 16   # HR_RANGE alert outside 40-65 BPM
RING_SIZE = 8192                        # VAD ring, mu-law bytes = samples


def traces():
    imu = gen_gait.wrist_raises(seed=SEEDS["imu"], n_events=1, walking=True)["acc"][:int(T_DATA * 50)]
    ppg = gen_ppg.ppg(seed=SEEDS["ppg"], bpm=72, dur=T_DATA)["raw"][:int(T_DATA * 100)]
    sc = gen_audio.scene(seed=SEEDS["audio"], noise_kind="pink", snr_db=15, n_bursts=2, gap=(1.5, 2.5))
    aud = sc["pcm"][:int(T_DATA * 16000)]
    return (np.asarray(imu, dtype=np.int64), np.asarray(ppg, dtype=np.int64), np.asarray(aud, dtype=np.int64),
            sc["onsets"])


def write_hex(out: Path):
    out.mkdir(parents=True, exist_ok=True)
    imu, ppg, aud, _ = traces()
    h16 = lambda v: f"{int(v) & 0xFFFF:04x}"  # noqa: E731
    (out / "imu.hex").write_text("\n".join(h16(v) for r in imu for v in r) + "\n")
    (out / "ppg.hex").write_text("\n".join(h16(v) for v in ppg) + "\n")
    (out / "audio.hex").write_text("\n".join(h16(v) for v in aud) + "\n")
    return {"imu_n": len(imu), "ppg_n": len(ppg), "mic_n": len(aud)}


def expected(n_imu: int, n_ppg: int, n_aud: int):
    """Golden-model results for exactly the samples the hardware processed.
    Event sample indices are 1-based counts (what the firmware reads from the
    auto-sample counters right after the event)."""
    imu, ppg, aud, _ = traces()
    assert n_imu <= len(imu) and n_ppg <= len(ppg) and n_aud <= len(aud) + 1, "scenario data too short"
    ev = {"GOAL": [], "WRIST": [], "HR": [], "LOCK": [], "ONSET": []}
    am, goal = ActivityModel(), GOAL_FIRST
    wr = 0
    r = None
    for k in range(n_imu):
        before = am.step_count
        r = am.step(*map(int, imu[k]))
        if before < goal <= am.step_count:
            ev["GOAL"].append((am.step_count, k + 1))
            goal += GOAL_STEP
        if r["wrist_raise"]:
            wr += 1
            ev["WRIST"].append((wr, k + 1))
    pm = PpgModel(PpgParams(hr_lo_q4=HR_LO_Q4, hr_hi_q4=HR_HI_Q4))
    locked = 0
    for k in range(n_ppg):
        q = pm.step(int(ppg[k]))
        if q is None:
            continue
        if q["locked"] != locked:
            locked = q["locked"]
            ev["LOCK"].append((locked, q["bpm_q4"], k + 1))
        if q["hr_irq"]:
            ev["HR"].append((q["bpm_q4"], k + 1))
    # the I2S receiver's first word is empty (docs/04-vad.md), then the microphone stream
    stream = np.concatenate([[0], aud])[:n_aud]
    vm = VadModel()
    frames = vm.run(stream)
    n_on = 0
    for f_idx, f in enumerate(frames):
        if f["onset"]:
            n_on += 1
            ev["ONSET"].append((n_on, ((f_idx + 1) * FRAME) % RING_SIZE))
    final = {
        "steps": am.step_count, "wr": wr, "walking": int(am.walking), "lp": r["lp"] if r else 0,
        "beats": pm.beats, "bpm": pm.bpm_q4, "locked": int(pm.locked),
        "onsets": n_on, "nf": vm.nf_acc >> 4, "fl": frames[-1]["L"] if frames else 0,
        "vadst": (frames[-1]["active"] | frames[-1]["speech"] << 1) if frames else 0,
    }
    return ev, final


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, required=True)
    a = ap.parse_args()
    n = write_hex(a.out)
    print(" ".join(f"{k}={v}" for k, v in n.items()))


if __name__ == "__main__":
    main()
