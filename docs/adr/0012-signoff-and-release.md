# ADR 0012: Sign-off scope and the v1.0 release

- Status: accepted (Phase 8, 2026-12-23). **Owner review requested** for items 1, 2 and 5.

## Context

The brief asks for a release tagged `v1.0-ihp-tapeout-ready`. The Phase 7 layout is clean, but three known
problems (slow corner D17, power D13, and stand-alone boot, found while writing the checklist) are not fixed in it.

## Decisions

1. **Release this layout as v1.0, with its gaps listed first.** The tag name is the brief's. The README, release notes and
   checklist all say "not fabricated" and name the three gaps. *Rejected:* waiting for a second layout: it would hide what was learned and
   leave Phase 9 without a baseline.
2. **One second layout run for everything.** D13 (clock gating), D17 (slow corner) and D21 (boot) all change RTL, so
   they go into one later run instead of three. They are not needed for the GF180 port's flow work.
3. **Sign-off runs on the released file.** `scripts/signoff.sh` takes the finished GDS (fill, seal ring) for LVS and compares it with the
   router's GDS; `scripts/package_release.sh` refuses to package unless DRC, LVS and timing belong to that file. Phase 7's LVS
   had used the GDS before finishing.
   - LVS on the wrapped GDS dissolves `croc_chip` into its top cell (`croc_chip_sealed`), which keeps the geometry and lets fill or seal shapes show up as shorts.
4. **Power after layout is measured, not scaled.** `scripts/power_routed.sh` replays the three Phase 6 scenarios on the routed
   netlist and annotates 99.3 % of its cell pins, with OpenRCX wires: 5.97 / 8.09 / 9.25 mW. These numbers replace Phase 6's
   (4.80 / 6.58 / 7.58 mW) as the reference for D13.
5. **D21, stand-alone boot (new).** The boot ROM sleeps until a CLINT software interrupt that only the JTAG host can raise, after
   power-up and after a watchdog reset. Proposal for the second layout run: (a) after a watchdog reset, skip the wait and jump
   to the program still in SRAM, using a sticky reset-cause bit outside the reset domain; (b) after power-up, copy the
   firmware from SPI flash if a strap pin asks for it, reusing `wsh_spi_host`. (a) is a few flip-flops and boot-ROM
   instructions; (b) needs a third chip select.
6. **Slow corner means slow everything.** `scripts/sta_slow.sh` uses the 1.08 V, 125 °C libraries for standard cells, SRAMs and pads. ADR 0011 and
   Phase 7 had assumed that only the cells had one.
7. **`setDefaultParasitics` is left alone for v1.0.** Its per-layer `set_layer_rc -capacitance` zeroes the resistance of Metal2-4 in
   OpenROAD, which makes the estimate after global routing optimistic. Final timing uses extraction and is not affected. Changing it would change the layout, so
   the released GDS could no longer be rebuilt from its tag. Fix it at the start of the second layout run.
8. **Static IR drop from the pads.** `openroad/scripts/ir_drop.tcl` feeds the grid only from the four VDD and four VSS pads: 7.6 mV + 6.1 mV at
   39 mW. Sanity check: with one pad per supply the drop rises to 43 mV.
9. **What the release contains:** GDS, routed and synthesized netlists, SDC, SPEF, reports and the cell licences (all Apache-2.0, so the
   GDS may be redistributed with them). No PDK files, logs with local paths, or tool binaries.
10. **The owner publishes the release.** Cloud sessions are not allowed to create GitHub releases (HTTP 403). The session prepares the
   files and `docs/release-notes-v1.0.md`; nothing bypasses that limit.
