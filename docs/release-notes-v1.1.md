WSH-1 v1.1 is the same wearable sensor-hub SoC as v1.0, laid out with open tools for GlobalFoundries' open 180 nm process (`gf180mcuD`), in the size and pad ring of wafer.space's full slot (`1x1`, 3.93 × 5.12 mm).

**This layout has not been fabricated, and no slot has been booked.** wafer.space's Run 3 is closed and no next run was announced when we looked (2026-12-23). Before ordering, re-check slot size, price and rules, and re-run the precheck of that day.

## Known gaps, first
- **No stand-alone boot.** After power-up or a watchdog reset the CPU waits for a JTAG host.
- **Power is 24.4 / 33.2 / 37.3 mW** (idle / sensing / listening), 4x the IHP version and far over the original 1.5 / 2.0 / 3.0 mW targets.
- **10 MHz, not 50.** The open cells are 5 V parts run at 3.3 V. The microphone samples at 15.6 kHz (IHP: 16.3 kHz).
- No scan chains or SRAM self-test, no formal gate-to-RTL equivalence check, no simulation with real delays, no electromigration or dynamic IR analysis. The watchdog-reset test runs on the synthesized gates only.

Details, comparison with IHP and what broke on the way: `docs/09-gf180-port.md`. Decisions: `docs/adr/0013-gf180-port.md`.

## What passes, on this exact GDS
| Check | Result |
|---|---|
| Full design rules (KLayout, foundry deck), antenna, density | 0 violations |
| Layout versus schematic (Netgen; standard cells, SRAMs and pads as foundry blocks) | match: 80,772 cell instances, 79,809 nets |
| wafer.space precheck, chip-on-board | passes, slot 1x1 (its optional Magic DRC skipped) |
| Timing after routing, extracted wires, 9 corners | 10 MHz: +2.16 ns setup, +0.35 ns hold, worst case |
| Edges and loads against the foundry's library limits | 0 violations |
| Firmware on the routed gates | 12 of 12 tests |
| Static IR drop | 0.12 % of 3.3 V |

## Files
| File | Contents |
|---|---|
| `wsh1_gf180_v1.1.gds.gz` | final layout with fill and seal ring, top cell `croc_chip` |
| `wsh1_gf180_v1.1_netlist.v.gz` / `_synth_netlist.v.gz` | routed / synthesized netlist |
| `wsh1_gf180_v1.1.sdc` / `.spef.gz` | timing constraints / extracted wires (nominal) |
| `wsh1_gf180_v1.1_reports.tar.gz` | design rules, LVS, timing, power, sign-off and precheck reports |
| `LICENSES.tar.gz`, `SHA256SUMS` | licences of the cells in the GDS, checksums |

Hardware is under the Solderpad Hardware License 0.51. The GlobalFoundries cells inside the GDS are Apache-2.0.

## Checksums (SHA-256)
```
8bebff2c0c5fbc7016a9e91b561ab284643a02208e3c617a8b1f73ee418bd679  LICENSES.tar.gz
3952726773bddad5543b7bc02bd574a715428993952232d0fab668a09e8c2a42  wsh1_gf180_v1.1.gds.gz
f03fcb30d8d6cda550c25e9b25d52e998faeed77d80fbb2db614bb482fa18e58  wsh1_gf180_v1.1.sdc
8ca973c97fdb9b9c9eb6a512f4fb5880b281cddf5e9033e19fb573caae9a25cf  wsh1_gf180_v1.1.spef.gz
e77e9d87e3681ee3bb458a29383c20d22fa6e7ff5b78243c46f29b482312f8bc  wsh1_gf180_v1.1_netlist.v.gz
81d9fc9ffe5af081d632ec54f37610dcd671ba582e0cd4fc8438b51d565e9f13  wsh1_gf180_v1.1_reports.tar.gz
24ef1e495eeed743b9b1400693e248fcc5bbf45da326d488a7ec31aace9724bd  wsh1_gf180_v1.1_synth_netlist.v.gz
```
