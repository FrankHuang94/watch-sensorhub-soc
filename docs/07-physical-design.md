# 07 — Physical design: from gates to a layout on IHP 130 nm


**Phase 7 of WSH-1.** Phase 6 gave us a netlist: a list of about 50,000
standard cells (small pre-drawn logic gates and flip-flops) and the wires
between them. This phase turns that list into **layout**: the exact geometry of
every transistor, wire and via on every layer, which is what a foundry
manufactures. The output is a **GDS** file (the industry's layout format).

The steps, all run with Croc's OpenROAD and KLayout scripts:
- **Floorplan:** fix the die, the core (the area inside the I/O ring), and where the big blocks (the SRAM macros) go; draw the power grid.
- **Placement:** give every standard cell a legal spot in a row.
- **Clock-tree synthesis (CTS):** build a tree of buffers so the clock arrives at all ~7,400 flip-flops at nearly the same time.
- **Routing:** draw the wires: first a coarse plan (**global routing**), then the exact metal shapes (**detailed routing**).
- **Finishing:** fill empty space with filler cells and metal fill, add the seal ring, write the GDS.
- **Sign-off checks:** timing after routing, **DRC** (design-rule check: does every shape obey the foundry's spacing and width rules?), **LVS** (layout versus schematic: does the drawn layout implement the netlist?), and a simulation of the routed netlist.

## What we built

| Item | Result | Evidence |
|---|---|---|
| Die / chip with seal ring | 1.916 mm / 2.0 × 2.0 mm, IHP SG13CMOS5L, 5 routing layers | `klayout/out/croc.sealed.gds.gz` (gzipped GDS goes to a Release) |
| Core utilization (cells + SRAM) | 58.0 % | backend log, DPL-0009 |
| Detailed-routing violations | **0** (wire 2.64 m, 429,611 vias) | `openroad/reports/04_croc_route_drc.rpt` |
| Setup slack, 50 MHz, typical corner (OpenRCX wires) | **+0.28 ns**, TNS 0 | `scripts/sta_postroute.tcl` |
| Hold slack, fast corner | **+0.02 ns**, TNS 0 | same |
| Reset tree (recovery/removal) | +14.1 ns | same, "asynchronous" path group |
| Slow corner (1.08 V, 125 °C cells) | −12.0 ns: about 31 MHz | `WSH_STDCELL_TT_LIB=…ss…` |
| Routed-netlist firmware tests | helloworld, step/heart-rate, VAD: PASS | `scripts/sim_routed.sh` |
| Full DRC | {{DRCSHORT}} | `klayout/run_drc.sh --full` |
| LVS | {{LVSSHORT}} | `scripts/run_lvs.sh` |
| Backend runtime | place 7 min, CTS 2 min, GRT + repair 4 min, detailed route 1 h 41 min | `build/logs/route6.log` |

## Floorplan: where do two big SRAMs go?

Croc was laid out for 4 KiB of SRAM: two macros of 416 × 191 µm. Our 16 KiB
(decision D2) uses two macros of **784 × 336 µm**, each about 3.3 times the
area. The core is 1,394 µm square, so the two can't sit side by side
(2 × 784 = 1,568 µm). We kept Croc's 1.916 mm die rather than grow it to
2.2 mm (+32 % silicon), so the macros have to go one above the other along the
left edge, and the floorplan needed three attempts.

An SRAM macro has all its signal pins on one long edge. The logic that talks to
it must be able to reach that edge without crossing another macro: over a
macro, the four lower metal layers belong to the SRAM itself, so only the thick
top metal (reserved here for power) can pass over it.

| Attempt | Arrangement | Placement density | What happened |
|---|---|---|---|
| 1 | Banks stacked at the top left, pins facing a shared 47 µm channel | 0.70 (Croc's) | Global routing clean, but cells packed at 68-84 % next to the SRAMs. Detailed routing still had 9,418 violations after 5 passes (Croc's own design: 408); stopped after 2.5 h |
| 2 | Same | 0.55 | Global routing overflowed in 4,736 places, 97 % of them over the macros: the channel opened only to the right, so logic placed *below* the lower bank had to cross it. Aborted after 1.5 h |
| 3 | Banks in the **top-left and bottom-left corners**, pins facing each other across a 678 µm logic band | 0.55 | Global routing: zero overflow, 20 % of routing resources used. Detailed routing converged (below) |

**Placement density** is the target fraction of each small area that cells may
fill; lower values spread cells out and leave room for wires. Attempt 3 is the
textbook arrangement: macros at the edges, pins facing the middle, so every
SRAM net has a short, unobstructed path.

The power grid followed the macros. Each SRAM needs two pairs of power stripes
on the top metal, aligned to its power-pin windows (logic supply and memory
array supply); the mirrored lower bank gets mirrored stripes, and the general
core straps now cover the band between the banks.

## Routing

Routing happens in two steps. **Global routing** divides the chip into a grid of
tiles and decides which tiles each of the ~50,000 nets passes through, without
drawing exact wires. On the corner floorplan it found a solution with no tile
over capacity, using 20.8 % of the available routing tracks. **Detailed routing**
then draws every wire and via on exact tracks and repairs its own rule
violations pass by pass: in the final run, 70,665 violations after the first
pass, a few hundred by pass 10, and the last handful cleared in long
"stubborn" passes of 20-25 minutes each.

Getting to zero took three tries:

| Run | Change | Detailed-routing result |
|---|---|---|
| 3 | corner floorplan, density 0.55 | 7 violations at pass 46 after 5.7 h; then the VM restarted and nothing had been saved |
| 4 | same placement, routing in checkpointed stages, then two local repairs | stalled at ~50; every restart undid part of the cleanup |
| 5 | **one empty site of padding beside every 4+-input cell** | **0 violations** in one 3 h 15 min run |

The residual violations sat in one 25 × 70 µm patch of the signal engine, where
about 300 configuration-register bits feed rows of 5-input AOI221 cells. The
patch was only 44 % full, so the problem was not area but **pin access**: too many
pins side by side for the Metal2 tracks that must reach them. Padding the 58
multi-input cell types (14,286 instances) by one 0.42 µm site on each side cost
4.5 % more cell area and removed the hotspot.

## Timing after routing

**Static timing analysis (STA)** adds up the delay of every path from one
flip-flop to the next and compares it with the 20 ns clock period. After
routing, the wire delays come from **extraction**: OpenRCX reads every routed
shape and computes its resistance and capacitance (written as a SPEF file).

At the typical corner (1.2 V, 25 °C) the worst path, from the CPU through the
bus into the sensor-hub register decode, arrives at 20.24 ns against a
required time just after 20.5 ns: **+0.28 ns** of slack. Hold (paths that are
too *fast*) passes everywhere, with the tightest at the fast corner,
+0.02 ns, into the SRAM inputs that Phase 6 flagged; the router's hold repair
added the buffers it needed. The reset network, modelled as an ideal 2 ns tree in Phase 6, is
now a real buffer tree with 14.1 ns of margin.

Two caveats. First, **the slow corner fails**: with the 1.08 V, 125 °C
standard-cell library the worst path misses by 12 ns, which means a worst-case
part runs at about 31 MHz. Croc signs off at typical and fast only, and that
is the acceptance basis here, but a product would need either a lower clock,
a delay-oriented synthesis of the long paths, or a pipeline register on the
bus into the user domain (decision D17). Second, the design-rule limits on
**slew and capacitance** show 166 markers: 138 are the GPIO, UART and JTAG pads
driving the off-chip load assumed in Croc's constraints, and about 28 are
small internal overshoots (0.10-0.11 pF against a 0.09 pF limit, fanout up
to 21 against 16). Timing above already includes their effect.

## Sign-off checks

### DRC
{{DRC}}

### LVS
{{LVS}}

### Simulating the routed netlist
Verilator simulated the routed netlist (`openroad/out/croc.v`, pads
included, about 50,000 cells) running real firmware: `helloworld` (UART),
`test_wsh_se` (step counter and heart rate through the signal engine, results
checked against the Python models) and `test_wsh_vad` (voice detector and
pre-roll ring). All three pass in 1, 11 and 34 seconds. Verilator has no
delays, so this checks that layout changed no logic (clock gates, cloned and
resized cells, multi-bit flip-flops); the STA above checks the delays.
Placement merges flip-flops into 2- and 4-bit cells whose library models
Verilator cannot run, so `scripts/ez130_sim_models.py` generates
simulation-only models for them (ADR 0011 item 3).

## Layout images

![Whole chip](img/layout_p7_chip.png)

*The 2 × 2 mm chip: I/O pads around the edge, the two SRAM banks (green
blocks) in the top-left and bottom-left corners, logic in the band between
them and the column on the right.*

![SRAM band](img/layout_p7_band.png)

*The logic band between the banks, with both banks' pin rows facing it.*

![Logic](img/layout_p7_logic.png)

*Standard-cell rows and routing in the right-hand logic column.*

## What broke and how we fixed it

- **The SRAM floorplan.** Croc's scripts place one small SRAM; ours has two
  784 µm wide banks. Stacking them left a 47 µm channel that global routing
  could not cross (4,736 overflowing tiles). Putting the banks in two corners
  fixed it (ADR 0011 item 1).
- **Losing a 5.7-hour route to a VM restart.** OpenROAD saves nothing until
  detailed routing ends. We added checkpointed stages
  (`04b_drt_continue.tcl`), which protect the work but converge slowly, so
  the final route ran in one piece.
- **A pin-access hotspot.** Three repair attempts failed (staged routing, a
  local cell-spreading ECO that hit a router connectivity error, and a local
  rip-up and re-route that ended at 393 violations). Under the project's
  stuck rule we stopped and recorded blocker B1. The owner said "go with your best
  judgement"; re-placing with padding fixed it.
- **Timing looked met but was not.** With padding, routing closed and the
  router's own estimate said +0.33 ns of setup slack. Extracting the real
  wire resistance and capacitance (OpenRCX with IHP's rule file) said
  **−6.64 ns**. Croc estimates wires from Metal3's LEF numbers: 0.092 fF/µm,
  ignoring coupling to neighbouring wires and vias. Our extracted chip
  averages 0.185 fF/µm and 3.76 Ω/µm. Every timing repair before routing had
  therefore been optimizing against wires half as heavy as real ones. We
  calibrated the estimate to the measured values (`init_tech.tcl`, ADR 0011
  item 8; with them the estimate reproduces −6.42 ns on the old layout),
  placed and routed again, and repair could now see the problem: −13.1 ns
  before repair, +0.01 ns after global routing.

## Questions an engineering leader would ask

{{QA}}
