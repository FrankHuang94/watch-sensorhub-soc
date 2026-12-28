# ADR 0016: 50 MHz at the slow corner

- Status: accepted (Phase 12, 2026-12-26). Implements D28 (approved with `docs/10-v2-plan.md`); answers D17.

## Context

The slow corner is a chip with weak transistors at 1.08 V and 125 °C. The Phase 11 layout misses 50 MHz there by 11.4 ns (extracted wires), so a worst-case part would run at about 32 MHz.
The layout tools had never been shown that corner, and three kinds of path were too long: CPU adder → bus → sensor hub and back, the signal engine's peak logic, and the operand selection in the CPU.

## Decisions

1. **The layout flow optimizes for three corners** (`WSH_SLOW_CORNER=1`, the default): typical, fast and slow. The slow cell library is still fetched at run time, not committed (ADR 0011 item 4).
   If it is missing the flow stops, rather than silently using two corners.
2. **Mixed synthesis recipe** (`WSH_SYN_ABC=mixed`, the default for IHP): Croc's speed recipe for the CPU, the bus and the peripherals, the area recipe of ADR 0010 for the sensor hub.
   Adders outside the hub use the Kogge-Stone carry structure, which is faster and larger. The speed part aims at 10 ns, because a path of 10 ns at the typical corner takes about 16 ns at the slow one.
   GF180 keeps its own recipe.
3. **A register stage on the bus** (`rtl/wsh/wsh_obi_req_cut.sv`) in front of the Croc peripherals and in front of the sensor hub. The request is stored and passed on one cycle later; answers are not registered.
   Our own 50 lines rather than PULP's `obi_cut`: it needs one buffer entry instead of two, because the CPU's data port does not need an access every cycle. Memory accesses are not delayed.
4. **The signal engine rounds, searches for a peak and qualifies it in three steps,** no longer in one; the wrist-raise decision follows one cycle after the gravity estimate.
   Two cycles more per sample (about 14, or 38 with the divider), no new data registers. Results are bit-exact with the Python model.
5. **Timing repair aims at +0.8 ns instead of 0** (`WSH_SETUP_MARGIN`), because the last layout steps cost some of it. The hold margin is 0.13 ns instead of 0.1. With 0.2 ns the tool inserted 6,272 buffers
   instead of 672, because ordinary register-to-register paths start to count above 0.14 ns.
6. **JTAG is timed at 25 MHz, not 40.** Data leaves on the falling edge and has half a period to pass the output pad, which alone takes 5 ns at the slow corner. 40 MHz was missed by 1.5 ns, 30 MHz by 0.8 ns.
7. **The debug-clock crossing may take 6 ns, not 3.** Croc chose 3 ns as a goal at 100 MHz. The hard limit is one clock period (20 ns).
   6 ns is the same share (30 %) of our period. At 3 ns the tool spent its effort on paths that are not slow.
8. **No double spacing on clock wires** (`-apply_ndr none`), the tool's default. It made detailed routing converge in 15 passes instead of 43 on the Phase 11 layout. The price is slightly more coupling into
   the clocks, which sign-off with extracted wires covers.
9. **Fixed: wires on Metal2-4 counted as having no resistance** in the estimates after global routing (ADR 0012 item 7).

## Consequences

- See the results in `docs/13-slow-corner.md`: trial layout +0.80 ns setup at the slow corner, +0.04 ns hold at the fast one. No slower clock is needed.
- +7.3 kGE (104.9 → 112.2). Power before layout is unchanged.
- Firmware sees every access to a peripheral or sensor-hub register take one cycle longer. The C interrupt handler starts 65 cycles after an event, not 54 (0.2 µs more). The wake pin does not go through the bus: still 2 cycles.
- **Overlooked in Phase 12, found in Phase 13:** the boot ROM is behind the same register, and instruction fetches do need an access every cycle. Code in the ROM runs at about half speed: booting the 3.9 KB demo takes
  1,485,200 cycles (29.7 ms) instead of 787,959 (15.8 ms). Confirmed by simulating the same RTL without the register. Accepted (D33): the 50 ms target holds up to about 6.9 KB. A two-entry register like PULP's
  `obi_cut` would restore the speed for about 70 more flip-flops, a new bus proof and a new timing trial.
- The proof of the bus clock gate (ADR 0015) now covers requests that wait in the new stage.

## Rejected

- **Tools only** (corner, buffers, recipe): the trial with steps 1 and 2 alone was still 2 ns short in the middle of a repair that had almost stopped improving.
- **A slower clock** (32-40 MHz): not needed. It would have changed every divider and the audio rate.
- **A register in the bus towards memory:** it would slow down every instruction fetch, and the path fits without it.
- **PULP's `obi_cut`:** see item 3.
