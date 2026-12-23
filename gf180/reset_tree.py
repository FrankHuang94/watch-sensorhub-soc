#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Two-level buffer tree on the SoC reset of a flat mapped netlist, in place.

One reset wire drives ~7,400 flip-flops. OpenROAD can buffer it, but re-reads every load at each step
and effectively hangs. Loads are grouped in instance-name order, so a buffer serves one module, whose
flip-flops the placer keeps together. Usage: reset_tree.py <netlist.v>
"""
import re, sys
from collections import Counter

GROUP = 20
CELL = "gf180mcu_fd_sc_mcu7t5v0__buf_4"
path = sys.argv[1]
text = open(path).read()
inst = re.compile(r"^  (gf180mcu_\w+) (\\\S+ |\w+) \(\n(.*?)^  \);\n", re.M | re.S)
loads = Counter(n for m in inst.finditer(text) for n in re.findall(r"\.(?:RN|SETN)\((\\\S+ |\w+)\)", m[3]))
net, n = loads.most_common(1)[0]
assert n > 1000, f"no large reset net (largest: {net} with {n})"
key = lambda s: [int(x) if x.isdigit() else x for x in re.split(r"(\d+)", s)]
sinks = sorted((m[2] for m in inst.finditer(text) if re.search(r"\.(?:RN|SETN)\(%s\)" % re.escape(net), m[3])), key=key)
leaf = {s: i // GROUP for i, s in enumerate(sinks)}

def rewire(m):
    if m[2] not in leaf:
        return m[0]
    return re.sub(r"(\.(?:RN|SETN)\()%s\)" % re.escape(net), rf"\g<1>rst_leaf_{leaf[m[2]]})", m[0])

text = inst.sub(rewire, text)
leaves = len(sinks[::GROUP]); trunks = (leaves + GROUP - 1) // GROUP
new = "".join(f"  wire rst_trunk_{i};\n  {CELL} rst_buf_trunk_{i} (\n    .I({net}),\n    .Z(rst_trunk_{i})\n  );\n" for i in range(trunks))
new += "".join(f"  wire rst_leaf_{i};\n  {CELL} rst_buf_leaf_{i} (\n    .I(rst_trunk_{i // GROUP}),\n    .Z(rst_leaf_{i})\n  );\n" for i in range(leaves))
end = text.rindex("endmodule")
open(path, "w").write(text[:end] + new + text[end:])
print(f"reset tree on {net.strip()}: {len(sinks)} loads, {leaves} leaf + {trunks} trunk buffers")
