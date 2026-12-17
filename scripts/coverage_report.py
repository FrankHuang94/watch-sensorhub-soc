#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Line coverage of one RTL file from a Verilator coverage.dat (cocotb run with WSH_COV=1).
Usage: scripts/coverage_report.py <coverage.dat> <file.sv> [--show-missed]"""
import re
import subprocess
import sys
import tempfile
from pathlib import Path

dat, src = sys.argv[1], Path(sys.argv[2]).name
with tempfile.TemporaryDirectory() as d:
    subprocess.run(["verilator_coverage", "--annotate", d, "--annotate-min", "1", dat],
                   check=True, capture_output=True)
    lines = (Path(d) / src).read_text().splitlines()
hit = sum(1 for l in lines if re.match(r"^\s+\d{6}\s", l))
part = sum(1 for l in lines if re.match(r"^~\d{6}\s", l))
miss = [l for l in lines if re.match(r"^%0{6}\s", l)]
tot = hit + part + len(miss)
print(f"{src}: line coverage {100 * (hit + part) / tot:.1f} % ({hit + part}/{tot} lines with coverage points; "
      f"{part} partially covered)")
if "--show-missed" in sys.argv:
    for l in miss:
        print("  missed:", l[:120])
