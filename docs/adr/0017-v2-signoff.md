# ADR 0017: Final IHP v2 layout and its sign-off

- Status: accepted (Phase 13, 2026-12-27), for owner review. Implements Phase 13 of `docs/10-v2-plan.md`; confirms D13 and D17 after layout.

## Context

v1.0 had three gaps: no boot without a debugger, 3-4 times the power target, and 31 MHz instead of 50 at the slow corner. Phases 10-12 closed them in the design and showed it before layout. This phase lays the design out
once, checks the exact file that would be manufactured, and packages it as `v2.0-ihp-tapeout-ready`.

## Decisions

1. **Same floorplan and die as v1.0** (2.0 x 2.0 mm, SRAM banks in the left corners), placement density 0.50, two free sites around the pin-dense cells, and reserved wiring space at the memory corners (ADR 0015).
2. **Sign-off timing covers three corners in one run** (typical, fast, slow; extracted wires). `scripts/signoff.sh` fails if any worst slack *or* total negative slack is below zero, with four digits.
   The earlier version printed two digits, so a miss of 5 ps showed as `0.00` and would have passed. v1.0 was re-read: its total was 0.000, so it is not affected.
3. **Hold fix after routing instead of a new layout run** (`openroad/scripts/04h_eco_hold.tcl`). With the real wires two flip-flop inputs missed hold by 5 and 4 ps at the fast corner. The script puts one buffer in front of each of
   the 16 inputs with less than 25 ps left, into gaps that already exist. No other cell moves and only 16 nets are routed again (4 passes, 0 violations). The antenna repair (item 6) moved some wires and left one input 4 ps short,
   so the script ran a second time (12 buffers); the antenna check afterwards still gave 0. An **ECO** (engineering change order) like this takes 5 minutes; a new layout run takes 3 hours
   and would trade these two paths for others.
4. **Lower goal for the timing repair after global routing:** 0.6 ns instead of 0.8. OpenROAD 26Q3-2443 crashed twice at this step on the same input, at different points of the same function
   (`rsz::SetupLegacyBase::rankPathDrivers`; signal 11 in the last-gasp pass, then signal 6 in the main loop). This looks like a memory bug that long repair loops run into. The last-gasp pass is off and the lower goal leaves
   fewer endpoints to repair (423 instead of 542). The third run went through. We did not find the bug itself, so it can return; then run the step again or lower the goal further.
5. **Resume points against machine restarts:** `WSH_RESUME_DRT=1` continues from the repaired checkpoint; the design-rule check saves each table and can run in lanes (`DRC_TABLES`, `DRC_SKIP`).
6. **Antennas are repaired and signed off per manufacturing step** (`openroad/scripts/04a_antenna.tcl`; `run_backend.sh --all`, CI and `scripts/signoff.sh` include it). IHP's open rule deck asks whether a gate is connected to a diode anywhere in
   the *finished* chip. OpenROAD asks it for every metal layer as the chip is built up: a gate can already hang on a long wire while the layer that links it to its driver does not exist yet. The first routed version had 0 markers in the deck and
   254 nets above the limit of 200 in the per-step check (175 of them below 300, the worst 981). Croc's flow repairs antennas only on planned wires, before detailed routing. The new step works on the final wires: four rounds, 611 diodes,
   0 nets left, 0 routing violations. We first read the 254 as an over-strict warning; that was wrong. v1.0 has 192 such nets (its notes now say so); v1.1 has none, because the GF180 flow already repairs after routing.
7. **The routed-chip testbench models the board's pull-ups** on the three chip selects (gpio19, 23, 24). Without them the undriven flash select read as 0 and the flash model answered traffic meant for the sensors.
8. **Boot failure on the wake pin** (D30): ADR 0014, amendment. **Boot time of 29.7 ms kept** (D33): ADR 0016.

## Consequences

- Hold at the fast corner is +0.026 ns with 0.10 ns of clock uncertainty already taken off. That is enough for these three corners and thin by commercial standards; on-chip variation is still not modelled.
- The flow in the repository no longer reproduces the released file in one command: the hold fix needs the wires extracted from the pass before it. The steps are in `docs/14-ihp-v2-signoff.md`.
- The active-area fill needs 13.4 GB, so it must run with nothing else on a 16 GB machine.
- 611 diodes and their new wires cost 0.05 ns of setup at the slow corner (+0.584 before, +0.533 ns after).

## Rejected

- **Listing the antenna nets as a known gap:** the repair took 65 minutes of machine time, and damage of this kind cannot be fixed after manufacturing.
- **A larger hold margin before routing:** Phase 12 showed that 0.2 ns inserts 6,272 buffers instead of 672.
- **Counting the 0.10 ns uncertainty as reserve** and accepting -5 ps: hold misses cannot be cured by a slower clock, and the criterion is zero or better.
