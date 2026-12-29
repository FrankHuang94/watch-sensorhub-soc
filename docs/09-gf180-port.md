# 09 — Porting WSH-1 to GlobalFoundries 180 nm

> This is the first GF180 version (v1.1). The second one, which starts by itself and uses a quarter of the idle power, is in [15](15-gf180-v2.md).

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
| Routing | **0** wiring violations, 0 antenna violations | router and antenna reports of run `f6` |
| Setup at 10 MHz, extracted wires, 9 corners | **+2.16 ns** worst (slow, hot, thick wires), +38.3 ns typical | `gf180/signoff.sh` |
| Hold, same corners | **+0.35 ns** worst (fast, cold) | same |
| Edges and loads against the foundry's library limits | 0 violations at 3 corners | `gf180/check_limits.tcl` |
| Full design rules (KLayout, foundry deck) | **0 violations**, all 162 rule groups, on the released file | same |
| Layout versus schematic (Netgen) | **match**: 80,772 cell instances, 79,809 nets. Library cells, SRAMs and pads count as foundry blocks: every wire between them is compared, not the transistors inside | same |
| wafer.space precheck | **passes** for slot 1x1, chip-on-board: size, pads, density, antenna and all 162 design-rule groups (Magic DRC, which cannot fail it, skipped) | same |
| Firmware on the routed gates | **13 of 13** tests pass, watchdog reset included, driven only through the pins (12 of 12 on the synthesized gates) | `gf180/sim_gate.sh` |
| Power, extracted wires, typical | 24.4 / 33.2 / 37.3 mW (idle / sensing / listening) | `gf180/power.sh` |
| Static IR drop (supply lost in the power wires) | 3.9 mV on VDD, 4.1 mV on ground, of 3.3 V | `f6` IR-drop report |

![GF180 layout](img/layout_gf180_chip.png)

*The chip coloured by function (drawn by `gf180/floor_map.py`), 3.93 × 5.12 mm. The 32 SRAM blocks take half the core. The CPU sits between the two banks, and the sensor
hub fills the right side. The channels between SRAM rows hold only buffers.*

The flow, from a clean checkout: `scripts/setup_gf180.sh` (tools and PDK, pinned, about 5 GB), `gf180/run_synthesis.sh`,
`gf180/run_layout.sh <tag>`, `gf180/signoff.sh <tag>`, `gf180/sim_gate.sh`, `gf180/power.sh <tag>`.

## IHP versus GF180

| | IHP 130 nm (v1.0) | GF180 (v1.1) | Ratio |
|---|---|---|---|
| Die | 2.0 × 2.0 mm = 4.0 mm² | 3.93 × 5.12 mm = 20.1 mm² (fixed slot) | 5.0× |
| Logic after synthesis, same recipe | 0.585 mm² | 1.483 mm² | 2.5× |
| 16 KiB SRAM | 0.528 mm² (2 macros) | 6.70 mm² (32 macros) | 12.7× |
| Core filled (cells and SRAM) | 58 % | 75 % (47 % of the area outside the SRAMs) | |
| Supply | 1.2 V core, 3.3 V pads | 3.3 V everywhere | |
| Signed-off clock | 50 MHz, typical corner | 10 MHz, **every** corner | |
| Longest path, typical / slow corner | 19.7 / 32 ns | 61.7 / 97.8 ns | 3.1× |
| Power, idle / sensing / listening | 5.97 / 8.09 / 9.25 mW | 24.4 / 33.2 / 37.3 mW | 4.0× |
| Energy per clock cycle, idle | 0.12 nJ | 2.4 nJ | 20× |

**Why GF180 is so much bigger.** Transistors 1.4× longer would suggest about 2× the area. The rest comes from cell height and from 5 V devices, which need thicker
insulation and wider spacing. Memory suffers most: IHP's macro is a dense 1.2 V design, GF180's is a small general-purpose block.

**Why it burns more power at a fifth of the clock.** Switching energy grows with the square of the voltage: (3.3 / 1.2)² is 7.6. Bigger cells and
longer wires add another 2.7×. So one clock cycle at idle costs 2.4 nJ here and 0.12 nJ on IHP, 20 times less. Over 98 % of it is clock buffers and
flip-flops being clocked for nothing, the same finding as on IHP (D13), and worth 20× more to fix here. The sleeping SRAMs cost almost nothing.

**What it means for a product.** GF180 is the affordable way to hold a working chip; IHP is the better chip. A 24 mW always-on hub drains a 300 mAh
watch battery in under two days on its own.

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
19 ns at the slow corner when we stopped it. 10 MHz closed.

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
  (`gf180/pad_drivers.tcl`) strengthens the last buffers and moves them next to their pads, then reloads the design to check, because the tool
  kept old timing for some of the cells it had just swapped. 0.72 ns at worst.
- **Limits meant for 5 V.** The flow's default limits (0.2 pF, 3 ns) suit the cells at 5 V. At 3.0 V nearly every net broke them,
  and the tool added 18,000 repeaters that made the chip slower. Limits set for 3.3 V: 6,000.
- **Delay cells used as buffers.** With all cells allowed, repair chose 4,725 deliberately slow delay cells as ordinary buffers. They are now excluded.
- **A reset wire with 7,357 loads.** The repair step re-read every load each time it touched the net and stopped making progress. A small script
  (`gf180/reset_tree.py`) now builds a two-level buffer tree before layout. The IHP flow had coped with the same net.
- **Cells jammed between memories.** SRAM pins open onto 100 µm channels between the rows; ordinary logic filled them and the SRAMs' own
  buffers no longer fitted. The channels are now reserved for buffers.
- **A simulation-only race.** The vendor's SRAM model samples its inputs 100 ps after the clock edge, so in a zero-delay
  gate simulation it saw the next cycle's address and firmware hung. Our replacement model samples on the edge. The chip was never wrong.
- **The estimate was wrong, twice in two foundries.** Before routing, the tools guess wire resistance and capacitance per µm. With the PDK's
  numbers the slow corner showed 1.6 ns to spare; the finished wires gave **−14.0 ns**. Real capacitance was 21–37 % higher and resistance 43–65 %
  higher. We fitted the guess to our own routed chip (`gf180/fit_wire_rc.py`) and got −3.2 ns. Phase 7 had taught the same lesson at IHP; it should be step one of the next port.
- **A margin that did nothing.** Raising the repair tool's slack target from 4 to 12 ns changed nothing: it stops as soon as violations
  reach zero. What worked was placement that knows about timing (it was off by default; the worst path before repair went from −57 to −29 ns)
  and laying the chip out for a clock 5 ns faster than the one we sign off.
- **One design-rule error on a whole chip.** A wire ran 0.285 µm from a power plate inside the foundry's SRAM; the rule for metal wider than 10 µm is 0.30.
  The SRAM's outline file does not say the plate is wide, so the router could not know. 128 tiny blockages next to the plates (`gf180/sram_halo.py`) now tell it.
- **Checks that read the wrong file.** Our sign-off script first picked the GDS from *before* fill and seal ring, and a design-rule run we had stopped
  half-way still reported 0 errors. Both are fixed: `gf180/gds_diff.py` ties the released file to the one LVS checked, and an unfinished run now says so.
- **Wires the estimator forgot.** The first complete layout met timing everywhere, but one gate drove 0.4 mm of wire far too weakly: a 16.2 ns edge against the
  library's 15.6 ns limit. OpenROAD's estimate had given 47 long nets no wire load at all, so repair never saw them. The flow step now finds such nets and
  strengthens their drivers, and sign-off compares every pin with the foundry's limits (`gf180/check_limits.tcl`).
- **Two wrong power numbers.** First too low: the simulator silently skipped two thirds of the nets because of an underscore in their names. Then too high, 52 mW at idle: our converter assumed
  the wrong time unit, so it counted start-up time as time with the SRAMs on. The clue was SRAM power in a sleeping chip. It now reads the unit from the file and
  refuses a window that does not match. The IHP numbers were re-checked and stand.

## Questions an engineering leader would ask

**Is this ready to send to wafer.space?**
The layout is, as far as open tools can tell. The chip has the same gaps as v1.0: no boot without a debugger, no scan test, power far
over target. For $8,000 I would fix boot first (D21). Run 3 is closed and no next run was announced when we looked (2026-12-23); slot sizes, prices and rules must be re-checked then.

**Could you have used the cheaper slot by shrinking the memory?**
Not with the foundry's SRAM. 8 KiB of the 16 holds half a second of audio from before a voice trigger. Without it the memory still takes 3.35 mm²: too much for the
quarter slot (1.73 mm²), and in the half slot it leaves 1.7 mm² for 1.75 mm² of logic. The half slot needs both less memory and the denser, less proven macro.

**What would make 10 MHz faster?**
One pipeline register on the bus into the sensor hub. It splits the longest path, at the cost of one extra wait cycle per register access. It would lift both chips, so it belongs in the
shared design, not in the port.

**How much of the work was reusable?**
All of the design, firmware, test benches and golden models, and the synthesis recipe. New: three technology files, the floorplan, the constraints, and about ten small scripts
that each exist because a tool or a library surprised us. Expect the next port to spend its time in the same place: after synthesis.

**What do these checks not cover?**
LVS checks every wire between cells but takes the foundry's cells, SRAMs and pads as closed boxes (the IHP check went down to the transistors of the standard cells). The chip has never been simulated with real delays, only checked by
static timing. The watchdog test needed help: the bite resets the debug port too, so the testbench now reconnects over JTAG, as a real host would, and then sees the firmware restart.
Nothing here replaces silicon.
