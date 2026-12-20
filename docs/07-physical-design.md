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
| Full DRC | 7 density markers open; 873 recommended-rule markers waived; all else 0 | `klayout/run_drc.sh --full` |
| LVS (core: all standard cells and wiring; pads and SRAMs as foundry IP) | **match**, 0 errors | `scripts/run_lvs.sh` |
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
fill. Attempt 3 is the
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
part runs at about 31 MHz. Croc signs off at typical and fast only, our
acceptance basis; options are below (decision D17). Second, the design-rule limits on
**slew and capacitance** show 166 markers: 138 are the GPIO, UART and JTAG pads
driving the off-chip load assumed in Croc's constraints, and about 28 are
small internal overshoots (0.10-0.11 pF against a 0.09 pF limit, fanout up
to 21 against 16). Timing above already includes their effect.

## Sign-off checks

### DRC
Full DRC is IHP's KLayout rule deck with every table on, including the
"recommended" rules, which carry an R suffix and are advice rather than
requirements. It ran on the sealed layout (101 min, 3 jobs), on the layout
with metal fill (154 min, 2 jobs), and density-only on the final layout with
metal and active fill. **Fill** is dummy metal and active shapes added to
empty areas, so that chemical-mechanical polishing (CMP) sees an even surface;
density rules check that the fill achieved this.

| Rules | Markers | Status |
|---|---|---|
| Everything not listed below (metal, via, poly, active, well, antenna, latch-up, seal ring, angles) | 0 | clean |
| `Pad.fR_M2/M3/M4/TM1` (recommended metal exit length at pads) | 797 | waived: Croc's unchanged pad ring and IO cells; recommended rule |
| `Pad.dR`, `Pad.d1R` (recommended pad-to-seal and pad-to-active space) | 76 | waived: same pad ring; IHP notes the distance depends on the bonding method |
| `M1.j`, `M2.j`, `AFil.g` (minimum global density) | 3 → 0 | fixed by metal fill and active fill |
| `M1Fil.h`-`M4Fil.h` (Metal1-4 plus fill ≥ 25 % in any 800 µm window) | 7 | **open** |

The open markers sit over the right-hand logic column. There the measured coverage is
22.8-25.9 %, against 42-57 % in the SRAM corner. The window is so densely routed that IHP's filler,
whose smallest shape is a 1 µm square, finds almost no legal spot. Closing it
needs either smaller fill shapes, OpenROAD's own fill inserted before the last
routing pass, or a lower placement density in that column (decision D18).
Two of IHP's fill-check tables (`activfiller`, `gatpolyfiller`) were killed for
lack of memory on this 15 GB VM and have not been run.

### LVS
IHP's KLayout LVS deck extracts every transistor and wire from the GDS and
compares the result with our routed netlist, converted to SPICE with each cell's
transistor netlist (`scripts/run_lvs.sh`). Getting a verdict took four fixes:
- **Reader:** two workarounds in KLayout's netlist reader (include paths cut at a
  '-', the IO library's resistor syntax).
- **Speed:** the deck's RF-transistor step spent over 4 h in a netlist clean-up that
  has nothing to do on an all-digital chip; a small patch to a copy of the deck
  (`scripts/lvs_deck.patch`) skips it and the run takes 12 minutes.
- **Scope:** the pad ring and the two SRAMs are foundry cells whose layout pins
  carry no names this deck reads, so their instances are left out on both
  sides. LVS therefore checks every standard cell and every wire between
  them, up to the SRAM and pad pins.
- **4-bit flip-flops:** these are double-height cells whose power rails and wells
  only join in their parent, so they are compared flattened.

**Result: "Netlists match"**: 171,184 transistors, 44,869 cell instances and
140,402 nets, 0 errors. 300 nets match with an ambiguity warning; they are nets
whose other end was a dropped SRAM or pad pin.

### Simulating the routed netlist
Verilator simulated the routed netlist (`openroad/out/croc.v`, pads
included, about 50,000 cells) running real firmware: `helloworld` (UART),
`test_wsh_se` (step counter and heart rate through the signal engine, results
checked against the Python models) and `test_wsh_vad` (voice detector and
pre-roll ring). All three pass in 1, 11 and 34 seconds. Verilator has no
delays, so this checks that layout changed no logic (clock gates, cloned and
resized cells, multi-bit flip-flops); the STA above checks the delays. Multi-bit flip-flops use simulation-only models (`scripts/ez130_sim_models.py`, ADR 0011 item 3).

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

**Is the chip ready to tape out?** Not yet, though it is close.
Routing is clean, timing meets 50 MHz at the typical and fast corners, and the
routed netlist runs our firmware. Four gaps remain: metal density in one
region (7 markers), whole-chip LVS, the slow corner (about 31 MHz worst case)
and power (D13: clock gating is still to do).

**Why did routing take three tries and a day?** Detailed routing on 4 vCPUs takes
hours, and the VM restarted twice. The real cause was a pin-access hotspot
that only shows up at the very end of routing: 99.9 % of violations clear in
the first hour, and the last 50 decide whether you are done. Re-placement with spacing fixed it, at 4.5 % more cell area.

**How much should we trust the timing numbers?** More than Phase 6's.
Pre-layout timing said +6.7 ns of margin, and the first routed layout was at
−6.6 ns, because Croc's wire model ignores coupling and vias. We now calibrate
the estimate against extracted wires and sign off with extraction. The
remaining uncertainty is the rule file: IHP ships one for its 7-metal process,
and we use 5 of those layers. Our wiring is 99.8 % on Metal2-4, which match.

**What does the slow corner mean commercially?** A part made at the slow
corner and run hot cannot hold 50 MHz. The product needs 50 MHz only while
processing audio and sensors, which is a small fraction of the time. Options,
cheapest first: run at 32 MHz and check that the firmware still keeps up
(Phase 5 showed the CPU asleep 99 % of the time, so it probably does), add a
register stage on the bus into the sensor hub, or re-synthesize the long paths
for speed (area cost).
