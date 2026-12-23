#!/usr/bin/env python3
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Turn a net-based SAIF (Verilator: one record per net of each module) into the
pin-based SAIF that OpenSTA's read_saif annotates (one record per pin of each
cell instance), using the gate-level netlist's connectivity (scripts/power.sh).

Every leaf-cell pin connected to a traced net gets that net's record. Names are
matched after scripts/saif_window.py's renaming (both files went through it).

Usage: saif_to_pins.py nets.saif netlist.v pins.saif [--top croc_chip] [--scope tb_croc_soc]
"""
import argparse
import re
import sys
from collections import defaultdict

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from saif_window import esc  # noqa: E402

REC = re.compile(r"^\s*\((\S+) (\(T0 .*\))\)\s*$")


def norm(net):
    """Netlist or SAIF spelling of a net -> one key: no escape backslash, no
    space before a bit select, unescaped brackets."""
    net = net.strip().replace("\\[", "[").replace("\\]", "]")
    if net.startswith("\\"):
        net = net[1:]
    return re.sub(r"\s+\[", "[", net)


def parse_netlist(path):
    """module -> list of (instance, type, {pin: net}); plus the set of module names."""
    text = open(path).read()
    mods = {}
    for m in re.finditer(r"^module\s+(\\\S+|\w+)\s*\((.*?)endmodule", text, re.S | re.M):
        name = norm(m.group(1))
        body = m.group(2)
        insts = []
        for im in re.finditer(r"^\s*(\\\S+|\w+)\s+(\\\S+|\w+)\s*\((.*?)\);", body, re.S | re.M):
            typ, inst, conns = norm(im.group(1)), norm(im.group(2)), im.group(3)
            if typ in ("module", "input", "output", "wire", "inout", "assign", "reg"):
                continue
            pins = {}
            for cm in re.finditer(r"\.(\w+)\s*\(\s*([^()]*?)\s*\)", conns):
                pins[cm.group(1)] = norm(cm.group(2)) if cm.group(2) else ""
            insts.append((inst, typ, pins))
        mods[name] = insts
    return mods


def parse_saif(path):
    """SAIF header lines, and {instance path tuple: {net: record}}."""
    header, nets, stack = [], defaultdict(dict), []
    for line in open(path):
        s = line.strip()
        m = re.match(r"\(INSTANCE (\S+)", s)
        if m:
            stack.append(norm(m.group(1)))
            continue
        if s == "(NET":
            stack.append("(NET")
            continue
        if s == ")":
            if stack:
                stack.pop()
            continue
        m = REC.match(line)
        if m and stack and stack[-1] == "(NET":
            nets[tuple(stack[:-1])][norm(m.group(1))] = m.group(2)
            continue
        if not stack and s and not s.startswith("(SAIFILE") and s != ")":
            header.append(line)
    return header, nets


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("nets_saif")
    ap.add_argument("netlist")
    ap.add_argument("pins_saif")
    ap.add_argument("--top", default="croc_chip")
    ap.add_argument("--scope", default="tb_croc_soc")
    ap.add_argument("--strip", type=int, default=0,
                    help="drop this many leading instance levels (routed chip: the testbench)")
    a = ap.parse_args()
    mods = parse_netlist(a.netlist)
    header, nets = parse_saif(a.nets_saif)
    nets = {path[a.strip:]: recs for path, recs in nets.items()}
    # module of every SAIF instance path: walk the hierarchy from the top
    def module_of(path):
        mod = a.top
        for name in path[1:]:                   # path[0] is the scope (the top design)
            sub = [t for i, t, _ in mods.get(mod, []) if i == name]
            if not sub or sub[0] not in mods:
                return None
            mod = sub[0]
        return mod
    tree = {}                                   # nested dict: name -> subtree; "__pins__" -> {pin: rec}
    n_pins = n_inst = missing = 0
    for path, recs in nets.items():
        if not path or path[0] != a.scope:
            continue
        mod = module_of(path)
        if mod is None:
            missing += 1
            continue
        n_inst += 1
        for inst, typ, pins in mods[mod]:
            if typ in mods:                     # sub-module: annotated through its own SAIF instance
                continue
            for pin, net in pins.items():
                rec = recs.get(net)
                if rec is None:
                    continue
                node = tree
                # a flattened netlist's a/b/c names: the reader wants nested instances
                for name in path[1:] + tuple(inst.split("/")):
                    node = node.setdefault(name, {})
                node.setdefault("__pins__", {})[pin] = rec
                n_pins += 1
    out = ["(SAIFILE\n"] + header
    def emit(node, name, depth):
        ind = " " * depth
        out.append(f"{ind}(INSTANCE {esc(name)}\n")
        pins = node.get("__pins__")
        if pins:
            out.append(f"{ind} (NET\n")
            out.extend(f"{ind}  ({p} {r})\n" for p, r in pins.items())
            out.append(f"{ind} )\n")
        for k, v in node.items():
            if k != "__pins__":
                emit(v, k, depth + 1)
        out.append(f"{ind})\n")
    emit(tree, a.scope, 1)
    out.append(")\n")
    open(a.pins_saif, "w").writelines(out)
    print(f"{n_pins} cell pins annotated from {n_inst} module instances ({missing} SAIF scopes not in the netlist)")


if __name__ == "__main__":
    main()
