# 09 — Porting WSH-1 to GlobalFoundries 180 nm

Phases 0–8 took WSH-1 to a finished layout on IHP's 130 nm process. This phase takes the **same design**, unchanged,
to a second foundry process: GlobalFoundries' open 180 nm technology (`gf180mcuD`), sized for a slot on a wafer.space
run. A **port** asks which parts of a chip belong to the design and which to the factory. Here the design was
three small files away from the factory, but everything after synthesis was new.

Terms used below:
- **PDK** (process design kit): the foundry's rule decks, device models and libraries.
- **Shuttle / slot:** a shared production run; you buy a fixed-size rectangle on it. wafer.space sells slots and returns 1,000 dies.
- **Pad ring:** the frame of connection pads around the chip. In a wafer.space slot its positions are fixed.
- **Corner:** one combination of transistor speed, voltage, temperature and wire thickness. *Typical* is the middle; *slow* is weak
  transistors, low voltage, hot.
- **Slew:** how long a signal edge takes. Cells are only characterized up to a maximum slew.
- **Precheck:** the shuttle operator's own acceptance test.

## What we built

| Item | Result | Evidence |
|---|---|---|
| Slot | wafer.space **1x1**, die 3.932 × 5.122 mm, default pad ring | `gf180/librelane/slot_1x1.yaml` |
| Design change | none in shared RTL; 3 technology files behind Bender target `gf180` | `gf180/*.sv`; IHP netlist byte-identical |
TBD_RESULTS

![GF180 layout](img/layout_gf180_chip.png)

*TBD_CAPTION*

The flow, from a clean checkout: `scripts/setup_gf180.sh` (tools and PDK, pinned, about 5 GB), `gf180/run_synthesis.sh`,
`gf180/run_layout.sh <tag>`, `gf180/signoff.sh <tag>`, `gf180/sim_gate.sh`, `gf180/power.sh <tag>`.

## IHP versus GF180

TBD_COMPARE

TBD_COMPARE_TEXT

## Tradeoffs

### The memory chose the slot
The brief hoped for the quarter slot ($3,000). Its core is 1.73 mm². Our 16 KiB of SRAM alone takes 6.70 mm² with the foundry's
macro, because that macro is a 5 V design, 13× less dense than IHP's. A community macro is 2.7× denser and would
have fitted the half slot ($5,000), and we tried it: the logic then needed 74 % of the remaining area before buffers and clock
tree, too tight to route. That macro is also only "partially silicon-verified". So we took the full slot ($8,000 at Run 3's price) and
the foundry's own SRAM. The $3,000 difference buys away the risk of a chip with dead memory, and the slot is then almost half empty of logic.

### 10 MHz everywhere rather than faster sometimes
GF180's open standard cells are 5 V parts. We run them at 3.3 V so the chip can talk to 3.3 V sensors without a second supply,
and they are slow there; the slow corner is twice as slow again. On IHP we signed off 50 MHz at the typical corner and then had to
admit that the slow corner manages 31 MHz (D17). Here we picked the clock so that **every** corner passes. The floor is about 8.2 MHz,
because the microphone receiver needs 8 system clocks per bit clock. 12.5 MHz was tried first: automatic repair still missed by
19 ns at the slow corner when we stopped it. 10 MHz closed with 0.2 % more area.

The same path limits both chips: an instruction reads the register file, the CPU adds an address, and the request crosses
the bus into the sensor hub's registers in one cycle. One extra register stage there (option in D17) would help both.

### Someone else's flow, our own synthesis
wafer.space's template and precheck are built on **LibreLane**, an open flow that runs the same OpenROAD tools as Croc's scripts. Using
it brought the pad ring, power grid, fill, seal ring and sign-off settings the operator expects. We kept our own
synthesis script, so both technologies start from the same recipe family.

## What broke and how we fixed it

- **A memory clock out of spec, found by reading a warning.** The clock-tree tool hung four SRAMs on each clock buffer. Setup and hold passed,
  but the clock edge at the SRAMs took 4.1 ns against the macro's 3.18 ns limit. Beyond that limit the foundry's timing numbers mean nothing.
  We stopped a route already under way, allowed at most two SRAMs per buffer and a stronger buffer: 2.2 ns.
- **The same problem at the pads.** 51 pad inputs saw edges of up to 2.0 ns; the pad library stops at 1 ns. A small step added to the flow
  (`gf180/pad_drivers.tcl`) strengthens the buffers in front of the pads, then reloads the design to check: 0.67 ns at worst. The reload matters,
  because the tool kept old timing for some of the cells it had just swapped.
- **Limits meant for 5 V.** The flow's default limits (0.2 pF, 3 ns) suit the cells at 5 V. At 3.0 V nearly every net broke them,
  and the tool added 18,000 repeaters that made the chip slower. Limits set for 3.3 V: 6,000.
- **Delay cells used as buffers.** With all cells allowed, repair chose 4,725 deliberately slow delay cells as ordinary buffers. They are now excluded.
- **A reset wire with 7,357 loads.** The repair step re-read every load each time it touched the net and stopped making progress. A small script
  (`gf180/reset_tree.py`) now builds a two-level buffer tree before layout. The IHP flow had coped with the same net.
- **Cells jammed between memories.** SRAM pins open onto 100 µm channels between the rows; ordinary logic filled them and the SRAMs' own
  buffers no longer fitted. The channels are now reserved for buffers.
- **A simulation-only race.** The vendor's SRAM model samples its inputs 100 ps after the clock edge, so in a zero-delay
  gate simulation it saw the next cycle's address and firmware hung. Our replacement model samples on the edge. The chip was never wrong.
TBD_BROKE

## Questions an engineering leader would ask

TBD_QA
