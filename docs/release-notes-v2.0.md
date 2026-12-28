WSH-1 is an open-source wearable sensor-hub SoC (CVE2 RISC-V core, hardware step / wrist-raise / heart-rate engine, voice detector) built on PULP Croc, laid out with open tools on IHP's open 130 nm process (SG13CMOS5L). **v2.0 replaces v1.0**: same chip size and pins, but it starts by itself, meets its power targets and reaches 50 MHz on slow parts too.

**This layout has not been fabricated.** "Tape-out ready" means ready for a learning tape-out, not for a product.

## Known gaps, first
- **No production test**: no scan chains, no SRAM self-test.
- **Not checked**: variation inside one chip, noise between wires, electromigration, dynamic voltage drop, formal gate-to-RTL equivalence, ESD level, and the foundry's own rule deck.
- **Hold margin is thin**: +0.026 ns at the fast corner, after 0.10 ns of clock uncertainty.
- **No link to the watch's main processor** beyond the wake pin and the UART. Sensors and boot flash are simulated models, not real parts.
- **Boot takes 29.7 ms** for the 3.9 KB demo; programs above about 6.9 KB take longer than 50 ms.
- **Power is simulated**, for typical parts at 25 °C. JTAG is timed for 25 MHz.

The full list and the bring-up plan: `docs/08-tapeout-readiness.md`. How this layout was made: `docs/14-ihp-v2-signoff.md`.

## What changed since v1.0
| | v1.0 | v2.0 |
|---|---|---|
| Start-up | waits for a JTAG debugger | boots from an SPI flash chip, also after a watchdog reset; a failed boot raises the wake pin |
| Power after layout: idle / sensing / listening | 5.97 / 8.09 / 9.25 mW | 1.07 / 1.07 / 1.66 mW (targets 1.5 / 2.0 / 3.0) |
| Slowest parts (1.08 V, 125 °C) | about 31 MHz | 50 MHz, +0.53 ns |
| Antenna rule at every manufacturing step | 192 nets over the limit | 0 |

## What passes, on this exact GDS
| Check | Result |
|---|---|
| Full DRC (IHP's open KLayout deck, all 33 rule tables) | 0 required-rule markers; 873 recommended pad-spacing markers waived (Croc's pad ring, as in v1.0) |
| LVS, fill and seal ring included | netlists match (SRAM and pad cells left out on both sides) |
| Setup after routing, extracted wires, 50 MHz | +3.80 ns typical, +4.57 ns fast, +0.53 ns slow |
| Hold after routing | +0.108 ns typical, +0.026 ns fast, +0.228 ns slow |
| Static IR drop | 1.15 % of 1.2 V at 40 mW |
| Firmware on the routed gates | 18 of 18 tests, including boot from flash and restart after a watchdog reset |

## Board notes
Pull up gpio19, gpio23 and gpio24 (chip selects); tie gpio31 high to boot from flash or low to wait for a debugger. Pinout and bonding table: `docs/08-pinout.md`. Build a flash image with `scripts/make_flash_image.py`.

## Files
| File | Contents |
|---|---|
| `wsh1_ihp130_v2.0.gds.gz` | final layout, 2.0 x 2.0 mm, top cell `croc_chip_sealed` |
| `wsh1_ihp130_v2.0_netlist.v.gz` / `_synth_netlist.v.gz` | routed / synthesized netlist |
| `wsh1_ihp130_v2.0.sdc` / `.spef.gz` | timing constraints / extracted wires |
| `wsh1_ihp130_v2.0_reports.tar.gz` | DRC, LVS, timing, antenna, power, IR-drop and area reports |
| `LICENSES.tar.gz`, `SHA256SUMS` | licences of the cells in the GDS, checksums |

Hardware is under the Solderpad Hardware License 0.51. The IHP and EZ130 cells inside the GDS are Apache-2.0; please cite the EZ130 reference in `NOTICE.ez130_8t`.

## Checksums (SHA-256)
```
bdfc1c82978fddc71c276c539191c015ed0a2d7efe9c32e79d8b7e0752b00fe0  LICENSES.tar.gz
b35d902827a0151a60021e900d011c266e10eb0e57a05462a08365e05023e522  wsh1_ihp130_v2.0.gds.gz
d34d71d24dadcbab1e805234f73a3c96e5923482f15f1c491fa02aa7c3c175b6  wsh1_ihp130_v2.0.sdc
273f67b3adee5587e7a64d3803a7fca7ea86ff65f77a37a6a9207d9025c547cc  wsh1_ihp130_v2.0.spef.gz
cd93c585c845ff14136af6955d9d63537306778ef97caad319f69d2a8df01f14  wsh1_ihp130_v2.0_netlist.v.gz
8af0baaabf5ba20941b10adbd6531f1a95c6c4a833bca1cf3b493230299725b4  wsh1_ihp130_v2.0_reports.tar.gz
5c9ed492c166b39817b4ed3a70eaff270a23861c180a940243ddf07a1a61f509  wsh1_ihp130_v2.0_synth_netlist.v.gz
```
