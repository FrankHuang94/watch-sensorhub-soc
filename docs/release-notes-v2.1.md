WSH-1 v2.1 is the second GF180 version of the wearable sensor-hub SoC: the same design as v2.0, laid out with open tools for GlobalFoundries' open 180 nm process (`gf180mcuD`), in the size and pad ring of wafer.space's full slot (`1x1`, 3.93 × 5.12 mm). **It replaces v1.1**: same slot and pins, but it starts by itself and uses a quarter of the idle power.

**This layout has not been fabricated, and no slot has been booked.** wafer.space's Run 3 is closed and no next run was announced when we looked (2026-12-23). Before ordering, re-check slot size, price and rules, and re-run the precheck of that day.

## Known gaps, first
- **Power is 5.73 / 5.75 / 7.53 mW** (idle / sensing / listening), still over the original 1.5 / 2.0 / 3.0 mW targets, which only the IHP version meets. About 1.6 mW of it clocks the memories while the chip sleeps (decision D35).
- **10 MHz, not 50.** The open cells are 5 V parts run at 3.3 V. The microphone samples at 15.6 kHz (IHP: 16.3 kHz).
- **Start-up takes about 149 ms** for the 3.9 KB demo program (calculated: 1,485,200 clock cycles).
- **No production test**: no scan chains, no SRAM self-test.
- **Not checked**: simulation with real delays, formal gate-to-RTL equivalence, electromigration, dynamic voltage drop.
- Sensors and the boot flash are simulated models, not real parts. Power is simulated, for typical parts at 25 °C.

Details and comparison: `docs/15-gf180-v2.md`. Decisions: `docs/adr/0013-gf180-port.md`.

## What changed since v1.1
| | v1.1 | v2.1 |
|---|---|---|
| Start-up | waits for a JTAG debugger | boots from an SPI flash chip, also after a watchdog reset; a failed boot raises the wake pin |
| Power after layout: idle / sensing / listening | 24.4 / 33.2 / 37.3 mW | 5.73 / 5.75 / 7.53 mW |
| Slowest corner at 10 MHz | +2.16 ns | +2.85 ns |

## What passes, on this exact GDS
| Check | Result |
|---|---|
| Full design rules (KLayout, foundry deck), antenna, density | 0 violations |
| Layout versus schematic (Netgen; standard cells, SRAMs and pads as foundry blocks) | match: 79,009 cell instances, 78,095 nets |
| wafer.space precheck, chip-on-board | pass: 0 violations (its optional Magic check was skipped) |
| Timing after routing, extracted wires, 9 corners | 10 MHz: +2.85 ns setup, +0.29 ns hold, worst case |
| Edges and loads against the foundry's library limits | 0 violations |
| Firmware on the routed gates | 18 of 18 tests, including boot from flash and restart after a watchdog reset |
| Static IR drop | 0.05 % of 3.3 V per supply net |

## Board notes
Pull up gpio19, gpio23 and gpio24 (chip selects); tie gpio31 high to boot from flash or low to wait for a debugger. Build a flash image with `scripts/make_flash_image.py`.

## Files
| File | Contents |
|---|---|
| `wsh1_gf180_v2.1.gds.gz` | final layout with fill and seal ring, top cell `croc_chip` |
| `wsh1_gf180_v2.1_netlist.v.gz` / `_synth_netlist.v.gz` | routed / synthesized netlist |
| `wsh1_gf180_v2.1.sdc` / `.spef.gz` | timing constraints / extracted wires (nominal) |
| `wsh1_gf180_v2.1_reports.tar.gz` | design rules, LVS, timing, power, sign-off and precheck reports |
| `LICENSES.tar.gz`, `SHA256SUMS` | licences of the cells in the GDS, checksums |

Hardware is under the Solderpad Hardware License 0.51. The GlobalFoundries cells inside the GDS are Apache-2.0.

## Checksums (SHA-256)
```
119e1dbb41711630f04d23599f29de5f460b05f1023f0ba9bef4ffbc72575474  LICENSES.tar.gz
a5c5052afc1d096ceab3eefe0dd630ab8c41756cd262646cbffa3f2c60011fca  wsh1_gf180_v2.1.gds.gz
f03fcb30d8d6cda550c25e9b25d52e998faeed77d80fbb2db614bb482fa18e58  wsh1_gf180_v2.1.sdc
a4700ac67aba82416508cdcdcf30d05d19b73aa0eaccc2cb5ddc06300a9766fc  wsh1_gf180_v2.1.spef.gz
9b506d2fe5f502fed5f9027f16ab925518a5cce1509337fe8945d4c0809d6e71  wsh1_gf180_v2.1_netlist.v.gz
bc59c876a96e7fa311c66bf830bf754a7339ff287afa49415678c53ba19c36b7  wsh1_gf180_v2.1_reports.tar.gz
b3b8b5adc80971dd2b6fa2b4e287da205fb071e03079eca7c2cf48f81e082e2b  wsh1_gf180_v2.1_synth_netlist.v.gz
```
