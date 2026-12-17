# 00 — The chip flow, walked through once on unmodified Croc

**Phase 0 of WSH-1.** Before we design anything, we take the open-source Croc SoC exactly as
published and push it through every stage from source code to a manufacturable layout file,
on our own cloud VM. This document explains each stage in plain language, with the numbers
*our* run produced. Those numbers are the baseline every later phase is compared against.

## Why do this first

A chip flow is a long pipeline of separate tools. If we added sensor blocks to an untested
pipeline, we couldn't tell our bugs from the pipeline's. Running the unmodified design first
proves the toolchain works on a small VM, gives a **baseline** (area, timing, power, runtime)
that later phases are measured against, and shows where the time goes.

## Getting the tools onto the VM

Croc uses open-source EDA tools (the free counterparts of Cadence/Synopsys), normally
packaged in one ~20 GB Docker container (IIC-OSIC-TOOLS). Our VM has too little disk for
that, and its Docker daemon isn't running.

The trick we found (ADR 0001): that container is built in **layers**, and each tool is its own
layer, compiled for Ubuntu 24.04, the same operating system as our VM. Our setup script asks
Docker Hub for just those layers (OpenROAD 48 MB, Yosys 41 MB, KLayout 65 MB, RISC-V
compiler 132 MB, ...), checks each one's SHA-256 fingerprint, and unpacks them. It then
installs the shared libraries they need from Ubuntu's package manager. Result: **the exact
same tool binaries Croc's authors use, installed natively in about 25 seconds, using
~1.2 GB** (plus ~0.9 GB of PDK files). That matters because "it works with version X but not
Y" is the most common way open-source flows break.

A **PDK** (process design kit) is the foundry's rulebook and parts catalogue for one
manufacturing process. Here that is IHP's 130 nm SG13CMOS5L process with 5 metal layers and
ETH Zurich's EZ130 8T standard-cell library. A **standard cell** is a pre-drawn logic gate
(NAND, flip-flop, buffer...) of fixed height, so cells can be laid side by side in rows.
**130 nm** names the process generation: roughly the smallest transistor feature size.

## The pipeline at a glance

```mermaid
flowchart LR
  C[C firmware] -->|RISC-V GCC| H[helloworld.hex]
  R[SystemVerilog RTL] -->|Bender: file list| Y[Yosys + slang: synthesis]
  R --> V[Verilator: simulation]
  H --> V
  Y -->|gate netlist| O[OpenROAD: floorplan, place, CTS, route]
  O -->|DEF| K[KLayout: merge cells, seal ring, GDS]
  K -->|GDS| D[KLayout: DRC]
```

## Stage by stage, with our numbers

### 1. Firmware: compile `helloworld` (0.2 s)

The SoC contains a CPU, so it needs software. `sw/Makefile` uses the RISC-V GCC cross-compiler
to turn `helloworld.c` into machine code for the CVE2 core (instruction set `rv32i_zicsr`: the
32-bit base integer instructions plus control registers). The output `.hex` file is what gets
loaded into the chip's SRAM in simulation. All nine firmware images built in 0.24 s.

### 2. RTL simulation: does the design work? (Verilator)

**RTL** (register-transfer level) is the hardware description: SystemVerilog code describing
registers and the logic between them. **Verilator** translates the RTL into a C++ program
that mimics the chip cycle by cycle, which is far faster than a classic event-driven simulator.

The testbench loads `helloworld.hex` through the chip's JTAG debug port (the same way a lab
engineer would), lets the CPU run, and watches the UART pin. Result:

```
@ 3675300ns | [UART] Hello World from Croc!
@ 3700250ns | [JTAG] Simulation finished: SUCCESS
```

3.7 ms of chip time took 1.2 s to simulate. Croc's own test programs: **7 of 7 applicable tests pass** (clint, compute, gpio, interrupts, obi_timer,
soc_ctrl, uart). The eighth, `test_idma`, needs the optional DMA engine, which is disabled in
the default configuration (Croc's CI runs it in a separate build), so it times out by design.

### 3. Synthesis: from code to gates (Yosys + yosys-slang), 3 min 18 s

**Synthesis** turns RTL into a **netlist**: a list of standard cells and the wires between
them. Yosys reads the SystemVerilog through the *slang* front end, optimizes the logic, and
uses ABC (a logic optimizer) to map it onto EZ130 cells while aiming at the clock period.

| Metric | Value |
|---|---|
| Total `croc_chip` area (incl. IO pads) | 1.405 mm² |
| IO pads (64 pad cells) | 0.922 mm² (66 %) |
| SRAM macros (2 × 512 × 32 bit = 4 KiB) | 0.159 mm² |
| Standard-cell logic | 0.324 mm² = **57.5 kGE** |
| ... of which flip-flops | 0.120 mm² |

A **gate equivalent (GE)** is area divided by the area of one 2-input NAND gate
(5.645 µm² here); it lets you compare designs across processes. Biggest blocks:
CVE2 register file 11.0 kGE, rest of the CVE2 core 15.0 kGE, debug module 8.6 kGE,
UART 5.0 kGE, GPIO 2.7 kGE. A **macro** is a large pre-built block (here SRAM) that the flow
places as one unit. Note that the IO pads dominate: a chip this small is **pad-limited**,
meaning its size is set by how many pins fit around the edge, not by the logic.

### 4. Floorplan (OpenROAD), ~6 s

**OpenROAD** does physical design: deciding where everything goes on the silicon. The
floorplan fixes the die at **1916 × 1916 µm** (2.0 × 2.0 mm once the 42 µm seal ring is added),
rings the edge with IO pads, places the two SRAM macros, and builds the **power grid**: a mesh
of wide metal straps that delivers supply voltage to every cell. The core (the area inside
the pads) is 1.94 mm².

### 5. Placement, ~11 min

**Placement** puts each of the ~23,600 core cells at a legal spot in a row. *Global
placement* spreads cells to minimize wire length at a target density of 70 % locally;
*detailed placement* snaps them onto legal sites without overlaps. In between, OpenROAD
estimates wire delays and **repairs timing**: resizes cells and inserts buffers on paths
that are too slow. Our log shows the repair loop pulling the worst path from −4.1 ns
to −0.28 ns.

Overall core utilization ends at **26 %** (std cells alone 19.5 %). That is low, and it's the
pad-limited effect again: the core is mostly empty space. Good news for WSH-1: our sensor
blocks can probably be added without growing the die.

### 6. Clock tree synthesis (CTS), ~50 s

Every flip-flop must see the clock edge at nearly the same moment. **CTS** builds a tree of
buffers from the clock pin to ~4,300 flip-flop bits (OpenROAD merges many of them into 4-bit multi-bit flip-flops, so the tree drives 1,222 clock pins on the system clock and 149 on the JTAG clock) flip-flops so that the arrival-time difference (**skew**)
stays small. After CTS the timing checks, at the typical corner (1.20 V, 25 °C):

| Check | Result |
|---|---|
| Clock target | 10 ns = **100 MHz** |
| Setup (are signals fast enough?) | worst slack +0.01 ns, 0 violations |
| Hold (do signals change too soon after the edge?) | worst slack +0.01 ns, 0 violations |
| Power estimate (default activity) | 23.0 mW |

**Slack** is the time margin: positive means the path meets its deadline. **Setup** and
**hold** are the two deadlines of a flip-flop: data must arrive a little before the clock edge
and stay stable a little after it.

### 7. Routing, 67 min

**Routing** draws the actual metal wires. *Global routing* plans which regions each net
passes through (layers Metal2 to TopMetal1); then OpenROAD repairs timing once more with the
better wire estimates. *Detailed routing* draws exact wire shapes and then iterates, ripping
up and redrawing wires that break **design rules** (minimum spacing, width, etc.).
This is by far the slowest step: **56 minutes** of detailed routing using ~3.5 CPU cores
and 2.9 GB of RAM. The violation count per iteration tells the story of how a router converges:

| Iteration | 0 | 1 | 2 | 3 | 4 | 5–6 | 7 |
|---|---|---|---|---|---|---|---|
| Violations | 40,751 | 27,982 | 25,814 | 4,777 | 1,189 | 39 → 38 | **0** |

The last stubborn ones were Metal2 shorts and spacing errors inside the densely packed CVE2
core. Result: **1.32 m of wire and 230,349 vias** (a via is a vertical connection between
metal layers), mostly on Metal2 (0.50 m) and Metal3 (0.64 m), and **zero routing DRC
violations**. Final post-route timing at 100 MHz: **setup worst slack +0.01 ns, hold worst
slack +0.10 ns, no violations**; power estimate 23.8 mW.

![Final layout from OpenROAD: pads around the edge, the two SRAM macros at the top, logic (green) clustered between them, empty core rows filled with filler cells (blue)](img/00-croc-final-openroad.png)

Caveat: Croc estimates wire resistance and capacitance from the global routes rather than
extracting them from the drawn wires; sign-off timing would use extraction.

### 8. Finishing and GDS, 29 s + 14 s

OpenROAD fills empty row space with **filler cells** (they keep the transistor wells
continuous) and writes the layout as DEF (a text description referencing cells by name).
KLayout then merges in the actual geometry of every standard cell, pad and SRAM and adds a
**seal ring** (a metal wall around the die that stops cracks and moisture during dicing),
producing **GDS**, the binary polygon file a foundry manufactures from. Output: `klayout/out/croc.sealed.gds.gz`, 12.9 MB compressed, **2000 × 2000 µm**. GDS files are build outputs and are not committed; the final one will ship as a GitHub Release in Phase 8.

### 9. DRC, minimal mode, 14 min

**DRC** (design-rule check) verifies every polygon against the foundry's geometric rules.
Croc's `--minimal` mode checks the wiring and top level the flow created but skips rules
inside the foundry-supplied cells, plus density and antenna rules; it is a fast iteration
check, **not tape-out sign-off**. Result: **0 violations** across all 17 rule groups checked (metal, via, pad, seal ring, angles, forbidden layers...), in 845 s with 4 parallel jobs and 2.1 GB peak RAM. Report: `klayout/drc-minimal/`.

## Runtime and resources

Measured on the cloud VM (4 vCPU, 16 GB), `scripts/metrics.py runtime` plus OpenROAD log times:

| Step | Wall time | Peak RAM |
|---|---|---|
| Tool install (`setup_cloud.sh`, fresh) | 25 s | — |
| Firmware build (9 programs) | 0.2 s | 34 MB |
| Verilator RTL build (clean, no ccache) | 25 s | 0.36 GB |
| Helloworld simulation | 1.6 s | < 0.1 GB |
| Croc test suite (8 programs; 120 s of it is the expected iDMA timeout) | 128 s | < 0.1 GB |
| Synthesis (Yosys) | 3 min 18 s | 0.25 GB |
| Floorplan | ~6 s | |
| Placement (+ timing repair) | 11 min 22 s | |
| CTS | 49 s | |
| Routing (global + 56 min detailed) | 67 min 21 s | **2.9 GB** |
| OpenROAD finishing | 29 s | |
| **Backend total** | **80 min** | 2.9 GB |
| KLayout DEF→GDS + seal ring | 14 s | 0.6 GB |
| DRC minimal (4 jobs) | 14 min 5 s | 2.1 GB |
| **Whole flow, source to checked GDS** | **≈ 1 h 38 min** | **2.9 GB** |

Disk: tools 1.2 GB, PDK submodules 0.9 GB, flow outputs ~0.45 GB (OpenROAD `out` 127 MB +
checkpoints 89 MB, Verilator build 187 MB, GDS 25 MB). The VM disk sits at 13 GB used,
comfortably inside budget.

## What broke and how we fixed it

1. **No prebuilt OpenROAD for Ubuntu 24.04.** OpenROAD publishes source only; the last
   third-party packages are from 2023, and the ORFS Docker image is built on Ubuntu 26.04
   (incompatible C library). Fix: pull just the OpenROAD layer from the reference container.
2. **GitHub's API was blocked** for repositories outside our project, so we couldn't query
   "latest release". Downloads and `git ls-remote` worked; pinning exact digests is better anyway.
3. **Verilator failed to link** (`cannot find 'ld'`): the reference build links with the
   `mold` linker. Fix: add `mold` to the apt list.
4. **`sby` crashed with `No module named sby_cmdline`** when symlinked into `/usr/local/bin`:
   it finds its Python modules relative to its own path. Fix: tiny wrapper scripts instead
   of symlinks.
5. **Our own bug:** the first wrapper version wrote *through* an old symlink and replaced the
   real Yosys binary with a script that called itself forever (a 10-minute hang). Fix: delete
   the old link before writing; re-download the layers (3 s). Lesson: idempotent scripts must
   also be safe against their own earlier versions.
6. **Brief vs reality:** the brief describes Croc at 2.24 mm, 80 MHz, IIC-OSIC-TOOLS 2025.12.
   The Croc we imported targets **2.0 × 2.0 mm, 100 MHz, EZ130 8T cells, SG13CMOS5L, and the
   2026.09 container**. We follow the code, not the brief.

## Questions an engineering leader would ask

**Q: Is this result trustworthy, or is it "works on my machine"?**
The tool binaries are byte-identical to Croc's reference container (verified by SHA-256), and
the PDK files are checked against Croc's manifest digests. Anyone can rerun
`scripts/setup_cloud.sh` and get the same tools. Remaining differences: Python 3.13 vs 3.12 and
patch levels of Ubuntu libraries.

**Q: Where does the time go?**
Detailed routing: 56 of the 98 minutes. Placement with timing repair (11 min) and DRC (14 min) come next. Synthesis is only 3 minutes, and simulation is seconds. So architecture and timing experiments belong at synthesis level, and we should only run full layout when the RTL is stable.

**Q: The die is 2 × 2 mm but the logic is only 0.32 mm². Why so big?**
Pins. 64 pad cells at 80 µm pitch need perimeter; the core ends up 26 % utilized. That is
spare room for WSH-1's sensor blocks without a bigger die, keeping cost per chip flat.

**Q: Does it meet timing?**
After CTS: yes at 100 MHz, typical corner, with essentially zero margin (+0.01 ns): the flow
optimizes until it just meets the target and stops. WSH-1's target is 50 MHz, so we have
roughly 2× headroom on the clock. After routing: still met (setup +0.01 ns, hold +0.10 ns). Caveat: this is one corner (typical); the
library set also has a fast corner for hold, and real sign-off would add slow corners.

**Q: Is the GDS tape-out ready?**
No. It passes the fast DRC subset. Tape-out also needs full DRC, LVS (layout vs schematic),
antenna checks, multi-corner timing and an IO/ESD review: Phases 7 and 8.

**Q: What does this cost to run?**
One full pass is about 1 h 38 min of VM time, peak RAM 2.9 GB (of 16 GB), and the flow outputs
take ~0.45 GB of disk. Detailed routing dominates. That sets our iteration budget: two
to three full layout runs per session, so timing/area experiments should be done at the
synthesis level first (minutes, not an hour).
