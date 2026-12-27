WSH-1 is an open-source wearable sensor-hub SoC (CVE2 RISC-V core, hardware step / wrist-raise / heart-rate engine, voice detector) built on PULP Croc, laid out with open tools on IHP's open 130 nm process (SG13CMOS5L).

**This layout has not been fabricated.** "Tape-out ready" means ready for a learning tape-out, not for a product.

## Known gaps, first
- **Power is 3-4x over target** after layout: 5.97 / 8.09 / 9.25 mW (idle / sensing / listening) against 1.5 / 2.0 / 3.0 mW.
- **50 MHz holds at the typical corner only.** At 1.08 V and 125 °C the worst case is about 31 MHz.
- **No stand-alone boot.** After power-up or a watchdog reset the CPU waits for a JTAG host.
- **Antenna rule at intermediate steps** (found on 2026-12-27, after this layout was finished): 192 nets exceed the limit of 200 while the chip is being built up, although IHP's open rule deck, which looks at the finished chip, reports none. Some gates could be damaged during manufacturing. A repair is planned for v2.0.
- No scan chains or SRAM self-test, no formal gate-to-RTL equivalence check, no electromigration or dynamic IR analysis, no foundry-run DRC.

The full list, with evidence, a bring-up plan and what a real tape-out would still require: `docs/08-tapeout-readiness.md`. Pinout and bonding table: `docs/08-pinout.md`.

## What passes, on this exact GDS
| Check | Result |
|---|---|
| Full DRC (IHP's open KLayout deck) | 0 required-rule violations; 873 recommended-rule markers in the pad ring, waived |
| LVS, fill and seal ring included | netlists match (SRAM and pad cells left out on both sides) |
| Timing after routing, extracted wires | 50 MHz: +0.28 ns setup (typical), +0.02 ns hold (fast) |
| Static IR drop | 1.1 % of 1.2 V at 39 mW |

## Files
| File | Contents |
|---|---|
| `wsh1_ihp130_v1.0.gds.gz` | final layout, 2.0 x 2.0 mm, top cell `croc_chip_sealed` |
| `wsh1_ihp130_v1.0_netlist.v.gz` / `_synth_netlist.v.gz` | routed / synthesized netlist |
| `wsh1_ihp130_v1.0.sdc` / `.spef.gz` | timing constraints / extracted wires |
| `wsh1_ihp130_v1.0_reports.tar.gz` | DRC, LVS, timing, power, IR-drop and area reports |
| `LICENSES.tar.gz`, `SHA256SUMS` | licences of the cells in the GDS, checksums |

Hardware is under the Solderpad Hardware License 0.51. The IHP and EZ130 cells inside the GDS are Apache-2.0; please cite the EZ130 reference in `NOTICE.ez130_8t`.

## Checksums (SHA-256)
```
3532f0ff19c3311f3a03099e470bede223f55a4dae664cdce3aab0212ca993be  LICENSES.tar.gz
26faa8a13baa79bc91fdfdc84797ea44ecc536622ff57807987daf8ce8212aed  wsh1_ihp130_v1.0.gds.gz
8d3fb97a44c101e1499d3a2025ab7f28e05afba8f9a79334be3ee5533c2855d5  wsh1_ihp130_v1.0.sdc
0cea7f93465a7eec82abf98c2107ffb29841eebf0b78a05205b65386b98cdb7c  wsh1_ihp130_v1.0.spef.gz
c80ac561589a2cfd9ecf910772b87e1cd114e34712cdb123cfff612730453334  wsh1_ihp130_v1.0_netlist.v.gz
324094ecb32fe5aeeaa2e9d5ed7da38f092f38bd746a145ea15f46a2953cee79  wsh1_ihp130_v1.0_reports.tar.gz
bf4a07d98fd57c85bfdbd99d6905cce5dda56611bcc173c19182f303b9319f00  wsh1_ihp130_v1.0_synth_netlist.v.gz
```
