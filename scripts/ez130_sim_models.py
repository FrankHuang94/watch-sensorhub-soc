#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Write a simulation copy of the EZ130 8T cell models in which every edge-
triggered flip-flop (DFF* cells) has a plain behavioural body that Verilator
simulates correctly. The PDK models build flip-flops from sequential UDP tables;
Croc's patch gives only DFFQX1 and DFFRQX1 (the ones Yosys emits) a Verilator
branch, but placement merges flops into multi-bit cells (DFFRQ4X1, DFFRQ2X1, ...).
Same ports and function: Q[n] <= D[n] on the rising CK, RB active-low async
reset, QB = ~Q, DFFMRQX2 selects SD when SE.

Usage: ez130_sim_models.py ez130_8t.v out.v
"""
import re
import sys

src, dst = sys.argv[1:3]
text = open(src).read()
n = 0


def body(name, ports):
    q = [p for p in ports if re.fullmatch(r"Q\d?", p)]
    d = [p for p in ports if re.fullmatch(r"D\d?", p)]
    has_rb, has_qb, mux = "RB" in ports, "QB" in ports, "SE" in ports and "SD" in ports
    outs = q + (["QB"] if has_qb else [])
    ins = [p for p in ports if p not in outs]
    lines = [f"module {name} ({', '.join(ports)});",
             f"\toutput {', '.join(outs)};", f"\tinput {', '.join(ins)};"]
    for i, (qq, dd) in enumerate(zip(q, d)):
        src_d = f"(SE ? SD : {dd})" if mux else dd
        lines.append(f"\treg r{i};")
        if has_rb:
            lines.append(f"\talways @(posedge CK or negedge RB) if (!RB) r{i} <= 1'b0; else r{i} <= {src_d};")
        else:
            lines.append(f"\talways @(posedge CK) r{i} <= {src_d};")
        lines.append(f"\tassign {qq} = r{i};")
    if has_qb:
        lines.append("\tassign QB = ~r0;")
    lines.append("endmodule")
    return "\n".join(lines)


def repl(m):
    global n
    name, ports = m.group(1), [p.strip() for p in m.group(2).split(",")]
    if not name.startswith("DFF"):
        return m.group(0)
    n += 1
    return body(name, ports)


text = re.sub(r"^module (\w+) \((.*?)\);.*?^endmodule", repl, text, flags=re.S | re.M)
open(dst, "w").write(text)
print(f"{n} flip-flop models replaced")
