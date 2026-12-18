#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Check a run of the hub demo (sw/wsh/hub.c) against the golden models.

Reads the simulator log: the firmware's UART lines ("HUB ...", hex values) and
the testbench monitor's lines ("[MON] ..."). Runs model/hub_scenario.py's golden
models on exactly the samples the hardware processed and requires every
reported value and event to match. Reports CPU sleep and wake latencies.

Usage: scripts/check_hub.py build/logs/hub.log [--md build/hub/report.md]
Exit 0 only if every check passes.
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from model import hub_scenario as hs  # noqa: E402

SLEEP_MIN = 90.0          # R14: CPU asleep >= 90 % of the demo
PAD_MAX = 2               # R13: event -> HOST_WAKE <= 2 cycles


def s32(v, bits=32):
    return v - (1 << bits) if v >> (bits - 1) & 1 else v


def parse(text):
    ev = {k: [] for k in ("GOAL", "WRIST", "HR", "LOCK", "ONSET")}
    end, ticks, mon, win = {}, [], [], None
    for line in text.splitlines():
        m = re.search(r"\[UART\] HUB EV (\w+) ([0-9A-Fa-f ]+)$", line)
        if m:
            a = [int(x, 16) for x in m.group(2).split()]
            t = m.group(1)
            ev[t].append(tuple(a[:3] if t == "LOCK" else a[:2]))
            continue
        m = re.search(r"\[UART\] HUB T ([0-9A-Fa-f]+) ([0-9A-Fa-f]+) ([0-9A-Fa-f]+)", line)
        if m:
            ticks.append(tuple(int(x, 16) for x in m.groups()))
            continue
        m = re.search(r"\[UART\] HUB END (.*)$", line)
        if m:
            for kv in m.group(1).split():
                k, v = kv.split("=")
                end[k] = int(v, 16)
            continue
        m = re.search(r"\[MON\] EV (\w+) cyc=(\d+) pad=(-?\d+) irq=(-?\d+) wake=(-?\d+) isr=(-?\d+)", line)
        if m:
            mon.append({"ev": m.group(1), **{k: int(v) for k, v in zip(("cyc", "pad", "irq", "wake", "isr"),
                                                                       m.groups()[1:])}})
            continue
        m = re.search(r"\[MON\] WINDOW cycles=(\d+) sleep=(\d+)", line)
        if m:
            win = (int(m.group(1)), int(m.group(2)))
    return ev, end, ticks, mon, win


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("log", type=Path)
    ap.add_argument("--md", type=Path)
    a = ap.parse_args()
    ev, end, ticks, mon, win = parse(a.log.read_text(errors="ignore"))
    rows, ok = [], True

    def check(name, got, exp):
        nonlocal ok
        good = got == exp
        ok &= good
        rows.append((name, str(got), str(exp), "PASS" if good else "FAIL"))

    if not end or win is None:
        print("FAIL: incomplete log (no HUB END or no [MON] WINDOW line)")
        return 1
    n_imu, n_ppg, n_aud = end["imu"], end["ppg"], end["aud"]
    xev, xf = hs.expected(n_imu, n_ppg, n_aud)
    rows.append(("samples processed (IMU / PPG / audio)", f"{n_imu} / {n_ppg} / {n_aud}", "-", "info"))
    for k in ("GOAL", "WRIST", "HR", "LOCK", "ONSET"):
        check(f"events {k}", ev[k], xev[k])
    check("step count", end["steps"], xf["steps"])
    check("wrist raises", end["wr"], xf["wr"])
    check("walking", end["walking"], xf["walking"])
    check("IMU filtered sample (s18)", s32(end["lp"] & 0x3FFFF, 18), xf["lp"])
    check("PPG beats", end["beats"], xf["beats"])
    check("BPM (Q4)", end["bpm"], xf["bpm"])
    check("PPG locked", end["locked"], xf["locked"])
    check("VAD onsets", end["onsets"], xf["onsets"])
    check("VAD noise floor", end["nf"], xf["nf"])
    check("VAD last frame energy", end["fl"], xf["fl"])
    check("VAD status", end["vadst"], xf["vadst"])
    check("event log overflow", end["lost"], 0)

    cyc, slp = win
    asleep = 100.0 * slp / cyc
    sleep_ok = asleep >= SLEEP_MIN
    ok &= sleep_ok
    rows.append(("CPU asleep (core_busy low), demo window", f"{asleep:.2f} % of {cyc} cycles", f">= {SLEEP_MIN} %",
                 "PASS" if sleep_ok else "FAIL"))

    pad_ok = all(0 <= m["pad"] <= PAD_MAX for m in mon if m["pad"] >= 0) and any(m["pad"] >= 0 for m in mon)
    ok &= pad_ok
    rows.append(("event -> HOST_WAKE pad (new edges)", ", ".join(sorted({str(m["pad"]) for m in mon if m["pad"] >= 0})),
                 f"<= {PAD_MAX} cycles", "PASS" if pad_ok else "FAIL"))
    seen = {m["ev"] for m in mon}
    exp_seen = {k for k in ("GOAL", "WRIST", "HR", "ONSET") if xev[k]}
    check("events seen by the monitor", sorted(seen), sorted(exp_seen))

    out = ["| Check | Hardware (SoC sim) | Golden model / target | Result |", "|---|---|---|---|"]
    out += [f"| {r[0]} | {r[1]} | {r[2]} | {r[3]} |" for r in rows]
    out += ["", "Wake latency per event, clock cycles after the detector's event pulse "
            "(-1: HOST_WAKE already high, no new edge):", "",
            "| Event | cycle | HOST_WAKE pad | IRQ line | core wakes | C handler entry |", "|---|---|---|---|---|---|"]
    out += [f"| {m['ev']} | {m['cyc']} | {m['pad']} | {m['irq']} | {m['wake']} | {m['isr']} |" for m in mon]
    out += ["", f"Housekeeping ticks (ms, steps, BPM Q4): {ticks}", "", f"RESULT: {'PASS' if ok else 'FAIL'}"]
    text = "\n".join(out)
    print(text)
    if a.md:
        a.md.parent.mkdir(parents=True, exist_ok=True)
        a.md.write_text(text + "\n")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
