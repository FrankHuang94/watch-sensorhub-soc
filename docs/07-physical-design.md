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

{{ROUTING}}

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

{{BROKE}}

## Questions an engineering leader would ask

{{QA}}
