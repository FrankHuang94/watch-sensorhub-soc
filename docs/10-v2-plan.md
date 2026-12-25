# 10: Plan for the second design version (v2)

**Status: proposal, waiting for owner review. No hardware has been changed.** Written 2026-12-25, after v1.0 (IHP) and v1.1 (GF180).

v1 works, but three gaps keep it from being a usable product: it needs a debugger to start, it uses 3-4× too much power, and worst-case parts
miss 50 MHz. This plan fixes all three in one more round of layout. Each phase below is one session and one PR.

## What v2 must achieve

| Gap | v1 today | v2 target | Decision |
|---|---|---|---|
| Boot | waits for a JTAG debugger after power-up and after a watchdog reset | runs from an external flash chip by itself, both times | D21 |
| Power, IHP, idle / sensing / listening | 5.97 / 8.09 / 9.25 mW | ≤ 1.5 / 2.0 / 3.0 mW, the original targets | D13 |
| Slow corner, IHP (weak transistors, 1.08 V, 125 °C) | −12.0 ns, about 31 MHz | ≥ 0 ns at 50 MHz | D17 |

Everything else stays: sensor algorithms, register map (additions only), pins, die size, memory size, and the CPU core's own source files.

## What the v1 layout tells us

Measured on the released IHP layout while writing this plan.

### Power: it is almost all clock
The clock ticks 50 million times a second into flip-flops with nothing to do. Tracing every clock buffer to the flip-flops it feeds
gives this split (it adds up to the reported total):

| Block, mW | Idle | Sensing | Listening | Needs its clock when |
|---|---|---|---|---|
| CPU | 2.21 | 2.21 | 2.21 | awake: 1 % of the time |
| Debug module | 0.72 | 0.72 | 0.72 | a debugger is connected |
| UART, GPIO, Croc timer | 1.02 | 1.02 | 1.02 | firmware uses them |
| Sensor-hub registers and glue | 0.37 | 0.52 | 0.54 | the CPU accesses them |
| Signal engine | 0.02 | 1.51 | 1.51 | 12-36 cycles per sample |
| SPI host | 0.01 | 0.47 | 0.47 | a transfer runs |
| Voice detector | 0.02 | 0.02 | 0.52 | a few cycles per audio sample |
| I2S receiver | 0.01 | 0.01 | 0.30 | always, while listening |
| Always-on timer, CLINT (interrupt timer) | 0.41 | 0.41 | 0.41 | always |
| Bus, SoC control, JTAG link, other | 0.56 | 0.56 | 0.61 | mostly on access |
| Logic, SRAM, pads | 0.61 | 0.64 | 0.94 | |

0.45 mW of the pads row is our own testbench polling the debug port. A watch would not do that.

**Forecast.** Gating the first seven rows and dropping the testbench artifact leaves:

| mW | Idle | Sensing | Listening |
|---|---|---|---|
| All of their clock-tree power is saved | 1.2 | 1.3 | 1.9 |
| Only 70 % of it is saved | 1.7 | 2.0 | 2.7 |
| Target | 1.5 | 2.0 | 3.0 |

So the targets are reachable, but **idle is the tight one**. If it misses, the next step is gating the bus and SoC control too.

### Timing: the planned register stage is not enough
D17 proposed a register stage on the bus into the sensor hub. We tested the idea on the real layout by ignoring every path that crosses that bus:

| Slow corner, 50 MHz | Worst slack | Failing endpoints |
|---|---|---|
| v1.0 as released | −12.0 ns | 4,432 |
| Same, sensor-hub bus paths removed | −10.3 ns | 2,987 |

Two causes sit deeper:
1. **A slow adder in the CPU.** The area-saving synthesis recipe builds the 32-bit adder as a chain, where each bit waits for the one before.
   It takes about 14 ns of a 20 ns clock, and every bus address passes through it.
2. **The layout tools never saw the slow corner.** The same netlist goes from −1.2 ns before layout to −12.0 ns after it. The tools strengthen
   gates only until timing passes, and we showed them only the typical and fast corners.

| Netlist before layout | Slow corner | Typical | Logic area, blocks kept separate |
|---|---|---|---|
| Area recipe (v1.0) | −1.2 ns | +6.7 ns | 107.5 kGE |
| Croc's speed recipe | **+1.4 ns** | +8.3 ns | 127.2 kGE |

TBD_REPAIR

### Boot: smaller than expected
The application is 3.9 KB, the boot ROM uses 0.8 KB of its 16 KB window, and the pins for a flash chip exist. A boot ROM that reads the flash by
toggling GPIO pins in software needs **no new hardware block**. We estimate about 25 ms at 50 MHz and 130 ms at 10 MHz.

D21 suggested restarting from SRAM after a watchdog reset. We now advise against it: by then the program has changed its own variables in SRAM,
and a crash may have damaged the code. **Reloading from flash uses one path for both cases** and is safer.

## Phases

### Phase 10: Boot from flash
- Boot ROM reads one strap pin. Low: wait for JTAG, as today. High: load from SPI flash.
- Image header: marker, length, start address, CRC-32 (a checksum). On a bad checksum, retry 3 times, then report an error and wait for JTAG.
- Flash shares the sensor SPI pins (gpio20-22) with its own select on gpio19; strap on gpio31. Sensor selects stay inactive during boot.
- A reset-cause bit that survives a watchdog reset, so firmware can tell a crash from a power-up.
- `scripts/make_flash_image.py`, a flash model for the testbench, a boot test.

**Accept when**
1. The hub demo starts from flash with JTAG idle, and its results still equal the golden models.
2. After a watchdog reset the chip restarts by itself, and firmware reads the correct reset cause.
3. A corrupted image, an empty flash and a missing flash each end in the JTAG wait with a distinct error code, never in running bad code.
4. With the strap low, all existing tests pass unchanged. Boot time is reported; target ≤ 50 ms at 50 MHz.

### Phase 11: Clock gating
- **CPU:** one clock gate in `core_wrap.sv`, open while the core is busy, an enabled interrupt is pending or the debugger asks. The core already
  exports these signals, so its source stays untouched.
- **Signal engine, SPI, voice detector:** open the existing gates only while a sample or transfer is in flight.
- **Debug module:** clocked only while active or addressed. **UART, GPIO, Croc timer:** new enable bits in `CLKCTL`, on after reset.
- **Sensor-hub registers:** clocked on access.
- Testbench: release the debug port during power measurement, so the artifact goes away honestly.

**Accept when**
1. Post-synthesis power is ≤ 1.2 / 1.6 / 2.4 mW, leaving 20 % for wires and the clock tree.
2. Bit-exact benches, hub demo and full regression pass; CPU wake-up takes at most 2 cycles more than today (54).
3. Formal proofs: no gated block misses a sample, an interrupt or a bus request, and every gate reopens.
4. A debugger can still attach to a sleeping chip, and all gates are open during reset.

### Phase 12: Slow-corner timing
Cheapest first; stop when it passes:
1. Give placement, clock-tree and routing repair the slow corner next to typical and fast.
2. Speed recipe for the CPU and Croc's bus only; the sensor hub keeps the area recipe (about +5 kGE by Phase 6's table).
3. Split the signal engine's longest path (−9.3 ns by itself) with a register, still bit-exact.
4. Only if still needed: the bus register stage (+1 cycle per sensor-hub access).

**Accept when**
1. A trial layout, through global routing, shows setup ≥ +0.5 ns at the slow corner and hold ≥ 0 at the fast corner, at 50 MHz.
2. Sensor-hub logic ≤ 60 kGE, whole chip ≤ 115 kGE.
3. Full regression and gate-level tests pass. Any register added has an ADR.

If steps 1-4 do not reach 50 MHz, record the best clock and stop for an owner decision. The fallback is a 32 MHz product clock: the CPU sleeps 99 % of the time,
but every divider and the audio rate would need re-checking.

### Phase 13: IHP layout, sign-off, release v2.0
Same flow and checks as Phases 7 and 8, on a new layout.

**Accept when**
1. Routing 0, full design rules 0 required-rule violations, layout matches schematic.
2. Setup and hold ≥ 0 at **three** corners (slow, typical, fast) with extracted wires.
3. Post-layout power ≤ 1.5 / 2.0 / 3.0 mW.
4. The routed chip boots from the flash model and passes the firmware tests, watchdog included.
5. Files packaged for `v2.0-ihp-tapeout-ready`.

### Phase 14: GF180 layout, sign-off, release v2.1
**Accept when** 10 MHz passes at all 9 corners, design rules and wafer.space's current precheck pass, layout matches schematic, the routed chip boots from flash,
and power is reported. We expect roughly 5-8 mW idle instead of 24. This is a projection from the IHP ratio, not a measurement.

## Order and effort
Phases 10-12 change the design and can each be reviewed alone. Phase 13 needs all three. Phase 14 can be skipped or postponed without affecting IHP.
The long machine runs are the layouts (IHP about 2-3 h, GF180 4 h) and design-rule checks (IHP 7 h, GF180 4.5 h), from v1's measured times.

## Main risks

| Risk | Effect | Guard |
|---|---|---|
| A clock gate closes too early | a lost sample or a chip that never wakes: fatal in silicon | formal proofs, plus a `CLKCTL` bit per gate that forces it open |
| A bug in the boot ROM | cannot be fixed after manufacturing | small code, failure tests, JTAG strap as a way out |
| Speed fixes add power | targets conflict | Phase 12 re-measures power before layout |
| Clock gates spread the clock tree | hold problems, less saving than forecast | the 70 % forecast row; trial layout in Phase 12 |
| Routing hotspot returns | days lost in v1 | keep v1's padding and floorplan |

## Not in v2
A link to the watch's main processor, a separate 32 kHz domain, power switches, scan test, signed firmware images. Anyone with access to the flash can replace the program.

## Decisions for the owner

| # | Question | Proposal |
|---|---|---|
| D25 | Boot source | external SPI flash read by the boot ROM; reload from flash after a watchdog reset too (changes D21) |
| D26 | Boot pins | flash select on gpio19, strap on gpio31; the board must pull the strap up or down |
| D27 | Gate the CPU clock in sleep | yes, in Croc's wrapper, core source untouched |
| D28 | Slow corner | tool and recipe fixes first, bus register only if still needed (changes D17); up to +11 kGE |
| D29 | GF180 v2.1 | decide after Phase 13, when wafer.space's next run may be known |
