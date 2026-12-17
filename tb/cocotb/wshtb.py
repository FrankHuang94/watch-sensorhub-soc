# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Shared cocotb helpers for WSH-1 block tests: register-bus driver, register
offsets parsed from rtl/wsh/wsh_regs_pkg.sv, and a Verilator runner wrapper."""
import os
import re
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

ROOT = Path(__file__).resolve().parents[2]


def _load_regs():
    txt = (ROOT / "rtl/wsh/wsh_regs_pkg.sv").read_text()
    regs = {}
    for name, val in re.findall(r"localparam logic \[\d+:0\] (\w+) = \d+'h([0-9A-F]+);", txt):
        regs[name] = int(val, 16)
    for name, val in re.findall(r"localparam int unsigned (\w+) = (\d+);", txt):
        regs[name] = int(val)
    return regs


R = _load_regs()


class RegBus:
    """Drives the flat register bus (reg_req_i/we/addr/wdata/wmask, reg_rdata_o/err_o)."""

    def __init__(self, dut, clk=None):
        self.dut = dut
        self.clk = clk if clk is not None else dut.clk_i
        dut.reg_req_i.value = 0
        dut.reg_we_i.value = 0
        dut.reg_addr_i.value = 0
        dut.reg_wdata_i.value = 0
        dut.reg_wmask_i.value = 0

    async def write(self, addr, data, mask=0xFFFFFFFF):
        d = self.dut
        await FallingEdge(self.clk)
        d.reg_req_i.value, d.reg_we_i.value = 1, 1
        d.reg_addr_i.value, d.reg_wdata_i.value, d.reg_wmask_i.value = addr, data & 0xFFFFFFFF, mask
        await RisingEdge(self.clk)
        await Timer(1, unit="ps")
        d.reg_req_i.value, d.reg_we_i.value = 0, 0

    async def read(self, addr):
        d = self.dut
        await FallingEdge(self.clk)
        d.reg_req_i.value, d.reg_we_i.value, d.reg_addr_i.value = 1, 0, addr
        await Timer(1, unit="ns")
        val, err = int(d.reg_rdata_o.value), int(d.reg_err_o.value)
        await RisingEdge(self.clk)
        await Timer(1, unit="ps")
        d.reg_req_i.value = 0
        assert not err, f"bus error reading {addr:#x}"
        return val

    async def err(self, addr):
        d = self.dut
        await FallingEdge(self.clk)
        d.reg_req_i.value, d.reg_we_i.value, d.reg_addr_i.value = 1, 0, addr
        await Timer(1, unit="ns")
        e = int(d.reg_err_o.value)
        await RisingEdge(self.clk)
        d.reg_req_i.value = 0
        return e


async def start(dut, period_ns=10, extra_clocks=()):
    """Start the clock(s) and apply reset. Returns the RegBus."""
    Clock(dut.clk_i, period_ns, unit="ns").start(start_high=False)
    for c in extra_clocks:
        Clock(c, period_ns, unit="ns").start(start_high=False)
    if hasattr(dut, "clear_i"):
        dut.clear_i.value = 0
    dut.rst_ni.value = 0
    bus = RegBus(dut)
    await Timer(3 * period_ns, unit="ns")
    dut.rst_ni.value = 1
    await RisingEdge(dut.clk_i)
    return bus


def run(top, test_module, sources, test_dir, extra_args=(), parameters=None, waves=False):
    """Build with Verilator and run the cocotb tests in test_module."""
    from cocotb_tools.runner import get_runner
    srcs = [ROOT / "rtl/wsh/wsh_lint.vlt", ROOT / "rtl/wsh/wsh_regs_pkg.sv",
            ROOT / "rtl/tech_cells_generic/tc_clk.sv", ROOT / "rtl/common_cells/fifo_v3.sv"]
    srcs += [ROOT / s for s in sources]
    build_dir = ROOT / "build/cocotb" / (top + os.environ.get("WSH_BUILD_TAG", ""))
    runner = get_runner("verilator")
    runner.build(sources=srcs, hdl_toplevel=top, build_dir=build_dir, always=True,
                 includes=[ROOT / "rtl/common_cells/include", ROOT / "rtl/wsh"],
                 build_args=["-Wall", "-Wno-fatal", "--timescale", "1ns/1ps", *extra_args],
                 parameters=parameters or {}, waves=waves)
    from cocotb_tools.runner import get_results
    xml = runner.test(hdl_toplevel=top, test_module=test_module, test_dir=test_dir,
                      build_dir=build_dir, waves=waves, results_xml=str(build_dir / "results.xml"))
    n, failed = get_results(xml)
    assert n > 0, f"no cocotb tests ran for {top}"
    assert failed == 0, f"{failed} of {n} cocotb tests failed for {top} (see {xml})"
