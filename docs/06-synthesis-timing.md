# 06 — Synthesis, timing and power: how big, how fast, how hungry

**Phase 6 of WSH-1.** Phases 1-5 produced a chip that works in simulation. This
phase turns it into gates and asks three engineering questions.
- **Area:** how much silicon each part needs, and whether we're inside budget.
- **Timing:** whether every signal arrives in time at 50 MHz.
- **Power:** how much power the chip draws in its three typical situations.

## What we built

| Item | Result |
|---|---|
| Synthesis (`yosys/`) | area-oriented gate mapping at 50 MHz: whole chip **103.7 kGE** of logic (was 122.1), in ~1 min (was ~6) |
| Area by block | `WSH_SYN_HIER=1` keeps each WSH block separate for reporting; table below |
| Timing constraints (`openroad/src/constraints.sdc`) | reviewed; system clock 20 ns (50 MHz), functional mode, nothing hidden |
| Post-synthesis timing (`openroad/scripts/sta_synth.tcl`) | **setup +0.555 ns** worst (system clock **+6.72 ns**), **hold +0.050 ns** after the standard repair |
| Gate-level simulation | the firmware tests pass on the synthesized gates: `scripts/regress.sh --gl` |
| Power (`scripts/power.sh`) | three scenarios from simulated switching activity: table below |

A few terms:
- **Synthesis**: translating the SystemVerilog design into a netlist of library gates (NAND, flip-flop, …).
- **kGE (kilo gate equivalents)**: area in units of 1,000 two-input NAND gates (5.64 µm² each here).
- **Setup / hold**: a flip-flop needs its input stable a little *before* the clock edge (setup) and a little *after* it (hold). **Slack** is the margin; negative means a violation.
- **STA (static timing analysis)**: checking every path's delay against these rules mathematically, without simulation.
- **SDC (Synopsys Design Constraints)**: the file that tells STA the clock periods and what to assume about the chip's inputs and outputs.

## Area: D9 resolved without changing the design

Phase 3 left an open problem (D9): in Croc's synthesis flow the WSH logic was
61.4 kGE, over its 60 kGE cap. Phase 4 had noticed that the cause was partly the
*recipe*. ABC, the gate-mapping step inside Yosys, ran Croc's script, which
tunes for speed whatever the clock. This phase measured both recipes on the
whole chip at 50 MHz, with each WSH block kept separate for the breakdown:

| Block | Croc recipe (speed) | Area recipe |
|---|---|---|
| Signal engine | 39.3 | 29.4 |
| VAD + pre-roll writer | 12.4 | 9.1 |
| SPI host | 4.4 | 4.3 |
| AON timer + watchdog | 3.9 | 3.3 |
| I2S receiver | 2.5 | 2.4 |
| 7 register-bus adapters | 2.3 | 2.0 |
| Interconnect, pinmux, clock control | 1.7 | 1.5 |
| **WSH total** | **66.6** | **51.9** |
| Croc base (CPU, debug, peripherals, interconnect) | 60.6 | 55.6 |
| **Whole chip (logic only)** | **127.2** | **107.5** |

Kept separate, the blocks cost about 4 kGE more than in the real build, which is
flattened: there synthesis can delete logic that feeds only the blocks' debug
outputs, and optimize across block borders. The production netlist is
**103.7 kGE**, so the WSH logic is **about 48 kGE: inside the 60 kGE cap**.
The SRAM macros (0.528 mm²) and I/O pads (0.922 mm²) come on top and are
unchanged.

The area recipe trades speed for size, and timing still closes with a third of
the clock period to spare (below). So it is now the default. Croc's recipe
remains one switch away (`WSH_SYN_ABC=delay`) if Phase 7 needs speed back.

## Timing at 50 MHz

The constraint review (`openroad/src/constraints.sdc`, ADR 0010):
- **Clocks:** the system clock is 50 MHz (20 ns). JTAG and the 32 kHz reference stay as Croc set them: separate, asynchronous clocks.
- **SPI and I2S need no clock definitions inside the chip.** Their bit clocks are ordinary flip-flop outputs on pins, and the returning data passes through two-flop synchronizers before the logic uses it. The general pin constraints (input/output delays of 10-30 % of the period) cover them.
- **Clock gating** uses the library's integrated clock-gate cells, which STA checks automatically.
- **Test mode** is tied off (`set_case_analysis`): WSH-1 has no scan test.
- **No multicycle paths or new false paths.** None are needed.

Post-synthesis STA uses the backend's libraries and constraints. There are no
wires yet and the clocks are ideal.

| Check | Worst slack | Note |
|---|---|---|
| Setup, system clock (register to register) | **+6.72 ns** | the CPU's decode → crash-dump register path |
| Setup, all groups | **+0.555 ns** | Croc's fixed 3 ns limit on its JTAG clock-crossing paths (frequency-independent; Croc's own flow: +0.44 ns) |
| Setup, JTAG clock | +3.49 ns | |
| Reset release (recovery) | +17.4 ns | with the reset tree modelled (see below) |
| Hold, raw | −0.160 ns | 148 paths, all into the two SRAM macros |
| Hold, after repair | **+0.050 ns** | 460 delay buffers, the backend's standard step |

Two pre-layout effects needed explicit handling. Both raw numbers are kept in
the reports.
- **The reset tree.** One net carries reset from the synchronizer to about
  7,400 flip-flops. Synthesis leaves it as a single unbuffered wire: 23 pF, a
  105 ns edge, recovery slack −111 ns. The backend builds it into a buffer tree
  like a clock tree. Until then it is modelled as 2.0 ns of tree delay with a
  0.3 ns edge, and Phase 7 must confirm the real tree.
- **Hold at the SRAM inputs.** The SRAM macros want their inputs held longer
  than the shortest paths provide: −0.16 ns on 148 paths, mostly the VAD ring
  writer's data register and the CPU. The backend inserts small delay buffers;
  doing that here gives +0.05 ns everywhere.

## Power

Method (ADR 0010):
- **Firmware:** three scenario programs (`sw/wsh/power_s1/2/3.c`) run at real-time rates: IMU at 50 Hz, PPG at 100 Hz, microphone at 16 kHz, the CPU asleep in `wfi`.
- **Activity:** they run on the gate-level netlist, and the switching of every gate pin is recorded over a 20 ms window as SAIF (Switching Activity Interchange Format: per-net toggle counts).
- **Calculation:** OpenROAD adds up each gate's internal and switching energy at that activity, on the typical corner. 193,052 of 193,955 pins are annotated from simulation; OpenROAD infers the rest from their neighbours.
- **Not counted yet:** the clock tree and wire capacitance, which arrive with layout in Phase 7. Both add power.

| Scenario | WSH blocks | CPU core | Croc peripherals | debug + JTAG | SRAM | clock pad | other pads | **Total** | Spec target |
|---|---|---|---|---|---|---|---|---|---|
| S1 idle: CPU asleep, WSH clocks gated, AON on | 0.46 | 1.59 | 1.06 | 1.09 | 0.05 | 0.54 | 0.00 | **4.80** | ≤ 1.5 |
| S2 sensing: + IMU/PPG sampling, signal engine | 2.25 | 1.59 | 1.06 | 1.09 | 0.05 | 0.54 | 0.00 | **6.58** | ≤ 2.0 |
| S3 listening: + I2S at 16 kHz, VAD, ring writer | 2.97 | 1.59 | 1.06 | 1.09 | 0.05 | 0.54 | 0.28 | **7.58** | ≤ 3.0 |

All values in mW at 50 MHz. "debug + JTAG" includes about 0.56 mW of test-bench artifact: the simulation keeps the JTAG port busy, which a deployed watch doesn't. Without it, S1-S3 are about 4.2, 6.0 and 7.0 mW.

**The targets are missed by about 3×, and the breakdown says exactly why.** Almost all of it is
*clock power*: flip-flops that see every 50 MHz clock edge while doing nothing.
- **CPU core, 1.6 mW, identical in all three scenarios.** CVE2 has no clock gate of its own, so its ~2,000 flip-flops keep clocking during `wfi`. "Asleep" stops instructions, not the clock.
- **Croc's UART, GPIO, timers and debug module, ~1.6 mW:** always clocked, used rarely.
- **WSH blocks, up to 3 mW.** Their gates switch whole blocks on or off, and "on" means 50 MHz on every flip-flop. Yet the signal engine works 12-36 cycles per sample, 150 times a second: busy 0.01 % of the time.
- **The clock input pad, 0.54 mW:** the price of a 50 MHz clock.

The fixes are design changes (decision D13 for the owner), largest first:
1. gate the CPU clock during `wfi`, in the core wrapper, not the core (~1.6 mW);
2. clock the WSH datapaths only while a sample is in flight, using the gates that already exist (~2 mW in S2/S3);
3. gate Croc's peripherals and the debug module when unused (~1.5 mW);
4. run idle phases on a slower clock.

Together they bring all three scenarios close to the targets. The always-on
part and the clock pad remain, and so would clock-tree power, which layout adds.

## What broke and how we fixed it

1. **The SRAM rename that broke Croc's layout job.** Croc's scripts name the
   SRAM instance by its old size (512 words). The 16 KiB SRAM of Phase 2 renamed
   it, and Croc's GitHub backend job has failed since. The name is now fixed
   for timing analysis. The floorplan itself is Phase 7 work.
2. **A `-121 ns` violation that wasn't one.** The first STA run reported the
   reset path 121 ns late. It is the unbuffered reset net, which the backend
   always buffers. Two tool limits made this awkward:
   - OpenROAD's buffer insertion only works on placed designs;
   - OpenSTA accepts the standard "ideal network" command but ignores it.

   The fix is an explicit, documented model of the future tree.
3. **An ABC recipe that ABC rejected.** The first area recipe used commands for
   sequential circuits. Yosys hands ABC only the logic between flip-flops, so it
   stopped with "unknown command".
4. **Power analysis, five problems in a row.**
   - Tracing every net, including those inside each gate's simulation model, was 30× too slow. Fix: trace only the wires between gates.
   - OpenROAD's activity reader rejects names containing `:` or starting with `$`, and Yosys names most internal wires like that. Fix: the same renaming in the activity file and in a copy of the netlist.
   - The final netlist renumbers those wires. Fix: analyse the exact netlist the simulation used.
   - The reader annotates *cell pins*, not wires. A test on a two-gate design showed it. Fix: `scripts/saif_to_pins.py` uses the netlist's connections to put each wire's activity on every pin it touches.
   - The testbench runs the JTAG clock continuously and the reference clock at 20 MHz. Fix: power uses the real-life clocks.

   All of this is now one command, `scripts/power.sh`.

## Questions an engineering leader would ask

**Q: Is the chip small enough now?**
Yes. Mapping for area instead of speed took the whole chip from 122.1 to
103.7 kGE of logic, and the sensor hub to about 48 kGE against a 60 kGE cap,
with no design changes. The reduction ideas from Phase 3 (simpler signal-engine
configuration) are spare capacity, not needed now.

**Q: Will it run at 50 MHz?**
Before layout: yes, with 6.7 ns of 20 ns to spare on the main clock. Layout adds
wire delay and clock-tree skew. Croc's chip met 100 MHz after layout with the
fast recipe, and we need half that, so the risk is low. Phase 7 checks it after
routing.

**Q: Why are there "violations" that you say don't count?**
Before layout, two things don't exist yet: the reset buffer tree and the hold
buffers. Their raw numbers are reported next to the handled ones. The
assumptions are written down in ADR 0010 and are checked for real after layout.

**Q: How much power does it use, and can it run on a watch battery?**
Today, before layout: 4.8 mW asleep, 6.6 mW sensing, 7.6 mW listening, about
3× the targets. Over 80 % is flip-flops being clocked while idle, so it can be
fixed: decision D13 lists four clock-gating steps that should bring the
numbers near target. Even then, this is a mW-class hub, not the µW class of
commercial ones. Those use a 32 kHz always-on domain and power gating, which the
spec put out of scope. At 5 mW, a 300 mAh watch battery (about 1.1 Wh) would
power the hub alone for roughly 9 days.
