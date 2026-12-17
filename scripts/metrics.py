#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Extract WSH-1 flow metrics from Croc's reports without reading them by hand.

  scripts/metrics.py synth      area by category/module from yosys/reports/croc_area.rpt
  scripts/metrics.py backend    timing/utilization from openroad/reports + out/croc.sdc
  scripts/metrics.py drc        violation counts from klayout/drc-*/*.lyrdb
  scripts/metrics.py runtime    wall time / peak RAM of each logged step (build/logs/*.log)
  scripts/metrics.py all        everything above as Markdown (default)
  --json                        machine-readable output instead of Markdown

Runtimes come from GNU time lines "WALL <s> s PEAKRSS <KB> KB" that the
long-job pattern appends:  /usr/bin/time -f "WALL %e s PEAKRSS %M KB" <cmd>
"""
import argparse
import glob
import json
import os
import re
import sys
import xml.etree.ElementTree as ET
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
NUM = r"[-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][-+]?\d+)?"
PROJ = os.environ.get("PROJ_NAME", "croc")


def nand2_area():
    """Area of the 2-input NAND (X1) used to express area in gate equivalents."""
    for lib in sorted((ROOT / "technology/lib").glob("*tt*.lib")) + \
            sorted((ROOT / "ihp13/pdk/lib").glob("ez130*tt*.lib")):
        m = re.search(r"cell\s*\(\s*\"?NAND2X1\"?\s*\)\s*\{[^}]*?area\s*:\s*(" + NUM + ")",
                      lib.read_text(errors="ignore"))
        if m:
            return float(m.group(1))
    return None


# ----------------------------------------------------------------- synthesis
def synth():
    rpt = ROOT / f"yosys/reports/{PROJ}_area.rpt"
    if not rpt.exists():
        return {"error": f"missing {rpt.relative_to(ROOT)}"}
    text = rpt.read_text()
    # Per-module sections: "=== <module> ===" ... cell lines "<count> <area> <cell>"
    sections = re.split(r"^=== (.+?) ===$", text, flags=re.M)
    local = {}                    # module instance -> local area (no submodules)
    macro = defaultdict(float)    # SRAM macros, IO pads
    for name, body in zip(sections[1::2], sections[2::2]):
        if name == "design hierarchy":
            continue
        m = re.search(r"Chip area for (?:top )?module '\\?(.+?)':\s*(" + NUM + ")", body)
        if not m:
            continue
        area = float(m.group(2))
        for cnt, ar, cell in re.findall(r"^\s+(\d+)\s+(" + NUM + r")\s+(\S+)\s*$", body, re.M):
            if cell.startswith("RM_IHPSG13"):
                macro["sram_macros"] += float(ar)
                area -= float(ar)
            elif cell.startswith(("sg13cmos5l_IOPad", "sg13g2_IOPad", "bondpad")):
                macro["io_pads"] += float(ar)
                area -= float(ar)
        local[name] = area
    top = re.search(r"Chip area for top module '\\?(.+?)':\s*(" + NUM + ")", text)
    seq = re.search(r"Chip area for top module.*\n\s*of which used for sequential elements:\s*("
                    + NUM + r")", text)
    total = float(top.group(2)) if top else None
    logic = sum(local.values())
    # Group per IP: module type before '$' (yosys-slang uniquifies as type$path)
    by_type = defaultdict(float)
    for inst, area in local.items():
        by_type[inst.split("$")[0]] += area
    ge = nand2_area()
    return {
        "report": str(rpt.relative_to(ROOT)),
        "total_area_um2": total,
        "std_cell_area_um2": round(logic, 1),
        "sram_macro_area_um2": round(macro["sram_macros"], 1),
        "io_pad_area_um2": round(macro["io_pads"], 1),
        "sequential_area_um2": float(seq.group(1)) if seq else None,
        "nand2_area_um2": ge,
        "std_cell_kGE": round(logic / ge / 1000, 1) if ge else None,
        "by_module_um2": dict(sorted(((k, round(v, 1)) for k, v in by_type.items()),
                                     key=lambda kv: -kv[1])),
    }


# ------------------------------------------------------------------- backend
def _section(report, name):
    m = re.search(rf"^\S+ {re.escape(name)}\n-+\n(.*?)(?=\n=+|\Z)", report, re.M | re.S)
    return m.group(1) if m else ""


def backend():
    rdir = ROOT / "openroad/reports"
    final = rdir / f"05_{PROJ}.final.rpt"
    out = {}
    sdc = ROOT / f"openroad/out/{PROJ}.sdc"
    if not sdc.exists():
        sdc = ROOT / "openroad/src/constraints.sdc"
    if sdc.exists():
        clocks = re.findall(r"create_clock\s+-name\s+(\S+)\s+-period\s+(\S+)", sdc.read_text())
        out["clocks_ns"] = {n: float(p) for n, p in clocks if re.fullmatch(NUM, p)}
        if "clk_sys" in out["clocks_ns"]:
            out["clk_sys_MHz"] = round(1000 / out["clocks_ns"]["clk_sys"], 1)
    if not final.exists():
        out["error"] = f"missing {final.relative_to(ROOT)} (backend not finished?)"
        return out
    rep = final.read_text()
    out["report"] = str(final.relative_to(ROOT))

    sec = _section(rep, "critical path slack")
    if sec.strip():
        out["setup_ws_ns"] = float(sec.split()[0])
    for kind in ("setup", "hold"):
        s = _section(rep, f"{kind}_violation_count")
        m = re.search(rf"{kind} violation count (\d+)", s)
        if m:
            out[f"{kind}_violations"] = int(m.group(1))
    for key, label in (("tns_ns", "tns"), ("wns_ns", "wns"), ("worst_slack_ns", "worst slack")):
        s = _section(rep, label)
        m = re.search(r"(" + NUM + r")", s)
        if m:
            out[key] = float(m.group(1))
    # "worst slack min/max" style lines (report_worst_slack)
    for kind in ("min", "max"):
        m = re.search(rf"^worst slack {kind}\s+({NUM})", rep, re.M)
        if m:
            out[f"worst_slack_{kind}_ns"] = float(m.group(1))
    m = re.search(r"^Core Utilization:\s*(" + NUM + ")", rep, re.M)
    if m:
        out["core_utilization"] = float(m.group(1))
    m = re.search(r"Design area\s+(" + NUM + r")\s+u\^2\s+(" + NUM + r")% utilization", rep)
    if m:
        out["design_area_um2"], out["design_util_pct"] = float(m.group(1)), float(m.group(2))
    m = re.search(r"^Chip area:\s*(" + NUM + ")", rep, re.M)
    if m:
        out["chip_area_um2"] = float(m.group(1))
    s = _section(rep, "fmax")
    m = re.search(r"fmax\s*=\s*(" + NUM + r")\s*(\S+)", s or rep)
    if m:
        out["fmax"] = f"{float(m.group(1)):.1f} {m.group(2)}"
    m = re.search(r"Total power\s*:?\s*(" + NUM + r")", rep) or \
        re.search(r"^Total\s+" + (r"(?:" + NUM + r"\s+){3}(" + NUM + ")"), rep, re.M)
    if m:
        out["total_power_W"] = float(m.group(1))
    def_ = ROOT / f"openroad/out/{PROJ}.def"
    if def_.exists():
        with def_.open() as f:
            head = "".join(next(f, "") for _ in range(200))
        m = re.search(r"DIEAREA \( (\d+) (\d+) \) \( (\d+) (\d+) \)", head)
        u = re.search(r"UNITS DISTANCE MICRONS (\d+)", head)
        if m and u:
            d = int(u.group(1))
            x0, y0, x1, y1 = (int(v) for v in m.groups())
            out["die_um"] = f"{(x1 - x0) / d:.0f} x {(y1 - y0) / d:.0f}"
    drt = sorted(rdir.glob("*drt*")) + sorted(rdir.glob("*route*drc*"))
    out["route_reports"] = [p.name for p in drt]
    return out


# ----------------------------------------------------------------------- DRC
def drc():
    res = {}
    for d in sorted(glob.glob(str(ROOT / "klayout/drc-*"))):
        mode = Path(d).name.split("-", 1)[1]
        total, by_rule = 0, defaultdict(int)
        for db in glob.glob(os.path.join(d, "**/*.lyrdb"), recursive=True):
            try:
                tree = ET.parse(db)
            except ET.ParseError:
                continue
            for item in tree.getroot().iter("item"):
                cat = (item.findtext("category") or "?").strip("'\"")
                by_rule[cat] += 1
                total += 1
        res[mode] = {"violations": total,
                     "by_rule": dict(sorted(by_rule.items(), key=lambda kv: -kv[1])[:15]),
                     "rdb_files": len(glob.glob(os.path.join(d, "**/*.lyrdb"), recursive=True))}
    return res or {"error": "no klayout/drc-* directories"}


# ------------------------------------------------------------------ runtimes
def runtime():
    res = {}
    for log in sorted((ROOT / "build/logs").glob("*.log")):
        with log.open(errors="ignore") as f:
            tail = f.readlines()[-30:]
        for line in reversed(tail):
            m = re.search(r"WALL (" + NUM + r") s PEAKRSS (\d+) KB", line)
            if m:
                res[log.stem] = {"wall_s": float(m.group(1)),
                                 "peak_rss_MB": round(int(m.group(2)) / 1024)}
                break
    return res


# ----------------------------------------------------------------- reporting
def md(data):
    lines = []
    s = data.get("synth", {})
    if s and "error" not in s:
        lines += ["### Synthesis (Yosys)", "| Metric | Value |", "|---|---|"]
        for k in ("total_area_um2", "std_cell_area_um2", "std_cell_kGE", "sram_macro_area_um2",
                  "io_pad_area_um2", "sequential_area_um2"):
            lines.append(f"| {k} | {s.get(k)} |")
        lines += ["", "| Module (local std-cell area) | um^2 | kGE |", "|---|---|---|"]
        ge = s.get("nand2_area_um2") or 1
        for k, v in list(s["by_module_um2"].items())[:12]:
            lines.append(f"| {k} | {v:.0f} | {v / ge / 1000:.1f} |")
        lines.append("")
    b = data.get("backend", {})
    if b:
        lines += ["### Backend (OpenROAD)", "| Metric | Value |", "|---|---|"]
        for k, v in b.items():
            if k != "route_reports":
                lines.append(f"| {k} | {v} |")
        lines.append("")
    d = data.get("drc", {})
    if d and "error" not in d:
        lines += ["### DRC (KLayout)", "| Mode | Violations | Top rules |", "|---|---|---|"]
        for mode, r in d.items():
            top = ", ".join(f"{k}: {v}" for k, v in list(r["by_rule"].items())[:5]) or "-"
            lines.append(f"| {mode} | {r['violations']} | {top} |")
        lines.append("")
    r = data.get("runtime", {})
    if r:
        lines += ["### Runtimes", "| Step | Wall (s) | Peak RSS (MB) |", "|---|---|---|"]
        for k, v in r.items():
            lines.append(f"| {k} | {v['wall_s']:.0f} | {v['peak_rss_MB']} |")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", nargs="?", default="all",
                    choices=["synth", "backend", "drc", "runtime", "all"])
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    fns = {"synth": synth, "backend": backend, "drc": drc, "runtime": runtime}
    data = {k: f() for k, f in fns.items() if a.what in (k, "all")}
    print(json.dumps(data, indent=2) if a.json else md(data))


if __name__ == "__main__":
    sys.exit(main())
