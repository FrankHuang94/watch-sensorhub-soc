#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Fits per-layer wire R and C to the extracted wires of a routed run: least squares over all nets,
# wire lengths and vias from the DEF against R and C totals from the SPEF. The result is LAYERS_RC in
# gf180/librelane/config.yaml (ohm/um, fF/um here, pF/um there).
# Usage: gf180/fit_wire_rc.py <LibreLane run dir> <routed DEF>
import re, sys
import numpy as np
from scipy.optimize import nnls

RUN = sys.argv[1]
D = sys.argv[2]
L = ["Metal1", "Metal2", "Metal3", "Metal4", "Metal5"]
V = ["Via1", "Via2", "Via3", "Via4"]
nets = {}
cur = None
innets = False
via2 = {}
for l in open(D):
    if l.startswith("UNITS"):
        dbu = float(l.split()[3])
    if l.startswith("NETS"):
        innets = True
        continue
    if l.startswith("END NETS"):
        break
    if not innets:
        continue
    s = l.strip()
    if s.startswith("- "):
        cur = s.split()[1].replace("\\", "")
        nets[cur] = np.zeros(9)
        continue
    m = re.match(r"(?:\+ ROUTED|NEW) (Metal\d)(?: TAPER)? (.*)", s)
    if not m or cur is None:
        continue
    lay = int(m[1][-1])
    rest = m[2]
    pts = re.findall(r"\( (\S+) (\S+)(?: \S+)? \)", rest)
    if "RECT" in rest:
        continue
    p = None
    for x, y in pts:
        x = p[0] if x == "*" else int(x)
        y = p[1] if y == "*" else int(y)
        if p:
            nets[cur][lay - 1] += (abs(x - p[0]) + abs(y - p[1])) / dbu
        p = (x, y)
    v = re.search(r"\) (?:N |S |FN |FS )?(Via(\d)\S*)", rest)
    if v:
        nets[cur][4 + int(v[2])] += 1
print(len(nets), "nets; totals um/vias", sum(nets.values()).round())
for c in ("min", "nom", "max"):
    nm = {}
    cap = {}
    res = {}
    cur = None
    sec = None
    for l in open(f"{RUN}/48-openroad-rcx/{c}/croc_chip.{c}.spef"):
        w = l.split()
        if not w:
            continue
        if w[0] == "*NAME_MAP":
            sec = "m"
            continue
        if w[0] == "*PORTS":
            sec = None
        if sec == "m" and len(w) == 2:
            nm[w[0]] = w[1].replace("\\", "")
            continue
        if w[0] == "*D_NET":
            cur = nm[w[1]]
            cap[cur] = float(w[2])
            res[cur] = 0
            sec = None
        elif w[0] == "*RES":
            sec = "r"
        elif w[0] in ("*END", "*CAP", "*CONN"):
            sec = None
        elif sec == "r" and len(w) >= 4:
            res[cur] += float(w[3])
    ks = [k for k in cap if k in nets and nets[k][:5].sum() > 20]
    A = np.array([nets[k] for k in ks])
    C = np.array([cap[k] for k in ks])
    R = np.array([res[k] for k in ks])
    xc, _ = nnls(A[:, 1:5], C)
    xr, _ = nnls(A[:, 1:], R)
    print(
        c,
        len(ks),
        "C fF/um",
        dict(zip(L[1:], (xc * 1e3).round(4))),
        "fit/actual %.3f" % ((A[:, 1:5] @ xc).sum() / C.sum()),
    )
    print(
        "   R ohm/um",
        dict(zip(L[1:], xr[:4].round(4))),
        "via",
        dict(zip(V, xr[4:].round(2))),
        "fit/actual %.3f" % ((A[:, 1:] @ xr).sum() / R.sum()),
    )
    l_ = A[:, :5].sum(1)
    for lo, hi in ((20, 100), (100, 500), (500, 6000)):
        q = (l_ >= lo) & (l_ < hi)
        print(
            "   len %d-%d: C/um %.4f fF, fit err %.3f"
            % (lo, hi, C[q].sum() / l_[q].sum() * 1e3, (A[q, 1:5] @ xc).sum() / C[q].sum())
        )
