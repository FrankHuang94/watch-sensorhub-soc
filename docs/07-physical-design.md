# 07 — Physical design: from gates to a layout on IHP 130 nm

> **Draft, phase blocked.** Detailed routing stalls at about 50 violations in one
> pin-dense patch of the signal engine (docs/STATUS.md, blocker B1). Sections marked
> `{{...}}` are filled once routing closes.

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

{{RESULTS_TABLE}}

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

{{TIMING}}

## Sign-off checks

### DRC
{{DRC}}

### LVS
{{LVS}}

### Simulating the routed netlist
{{GLSIM}}

## Layout images

{{IMAGES}}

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
