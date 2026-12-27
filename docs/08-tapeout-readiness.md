# 08 — Sign-off and tape-out readiness (IHP 130 nm)

**Phase 8 of WSH-1.** Phase 7 produced a clean layout. This phase asks the question a foundry
hand-off meeting asks: *if we sent this file to be manufactured, what do we know works, what do we
know doesn't, and what have we not checked?* The answers are below, each with evidence.

**Verdict.** The layout is manufacturable and matches our design: design rules, layout-versus-schematic
and typical-corner timing all pass on the exact file we release. It is **not** a product: it cannot boot
without a JTAG host, uses 3-4 times its power target, and is not guaranteed at 50 MHz on a slow, hot
part. "Tape-out ready" in the release name means *ready for a learning tape-out*, not for volume.
Nothing here has been fabricated.

## Update: v2.0 (Phase 13)

Everything below describes **v1.0**. **v2.0** closes the gaps that mattered most ([details](14-ihp-v2-signoff.md)).

| Gap | v1.0 | v2.0 |
|---|---|---|
| G1 slow corner | about 31 MHz | **closed**: 50 MHz, +0.53 ns |
| G2 power (idle / sensing / listening) | 5.97 / 8.09 / 9.25 mW | **closed**: 1.07 / 1.07 / 1.66 mW |
| G3 stand-alone boot | none | **closed**: boots from SPI flash, also after a watchdog reset |
| Antenna rule at every manufacturing step | 192 nets over | **closed**: 0 nets |
| Gates match the RTL (G6) | 3 firmware tests on routed gates | 18 tests; still no formal comparison |
| G4, G5, G7, G8, on-chip variation, noise, electromigration | open | **still open** |

Bring-up of v2.0: tie gpio31 low for steps 2 to 9 (wait for the debugger), keep JTAG at or below 25 MHz, and finish by booting from flash with gpio31 high.

## What ships

GitHub Release `v1.0-ihp-tapeout-ready`, built by `scripts/package_release.sh`. The owner publishes it by hand, because
the build session may not create releases; text and checksums are in `docs/release-notes-v1.0.md`:

| File | What it is |
|---|---|
| `wsh1_ihp130_v1.0.gds.gz` | final layout: chip, seal ring, metal and active fill (top cell `croc_chip_sealed`) |
| `wsh1_ihp130_v1.0_netlist.v.gz` | routed netlist: every cell and connection after layout |
| `wsh1_ihp130_v1.0_synth_netlist.v.gz` | synthesized netlist, before layout |
| `wsh1_ihp130_v1.0.sdc` | timing constraints of the routed chip |
| `wsh1_ihp130_v1.0.spef.gz` | extracted wire resistance and capacitance |
| `wsh1_ihp130_v1.0_reports.tar.gz` | DRC, LVS, timing, power, IR-drop and layout-comparison reports |
| `LICENSES.tar.gz`, `SHA256SUMS` | licences of the cells inside the GDS, and checksums |

## The checklist

**Done** = checked, with evidence. **Partial** = checked with a stated hole. **Not done** = we know it is
missing. **Out of scope** = excluded in the spec (§12). G-numbers refer to the gap list below.

### Function

| Item | Status | Evidence |
|---|---|---|
| RTL matches the golden models bit for bit | Done | step/heart-rate: 638,500 samples; voice: 477.7 M audio samples; 0 differences |
| Pointer and FIFO logic proven for all inputs | Done | 6 unbounded formal proofs, `scripts/run_formal.sh` |
| Whole chip, firmware included, matches the models | Done | hub demo: 9 events, 12 final values, `scripts/check_hub.py` |
| Gates match the RTL | Partial | 5 firmware tests on the synthesized netlist, 3 on the routed netlist; no formal equivalence check (G6) |
| Sensors | Partial | models of an IMU, a PPG front end and a microphone, not real parts' registers (G8) |
| Boots by itself | **Not done** | G3 |

### Timing (post-route, OpenRCX wires, 50 MHz)

| Item | Status | Evidence |
|---|---|---|
| Setup, typical corner (1.2 V, 25 °C) | Done | +0.28 ns, no violations |
| Hold, fast corner (1.32 V, −40 °C) | Done | +0.02 ns, no violations |
| Setup, slow corner (1.08 V, 125 °C) | **Not met** | −12.02 ns: about 31 MHz worst case; JTAG output −1.50 ns at 40 MHz (G1) |
| On-chip variation, wire corners, signal-integrity noise | Not done | one extraction rule file, no derating (G1) |
| Slew and load limits | Partial | 166 markers: 138 at the I/O pads' assumed load, 28 small internal ones; their delay is in the numbers above |

### Physical

| Item | Status | Evidence |
|---|---|---|
| Routing complete | Done | 0 violations |
| Antenna rule | Partial | 0 markers in IHP's open deck, which looks at the finished chip. Checked per manufacturing step (added 2026-12-27): 192 nets above the limit of 200, worst 629. Fixed in v2.0 (ADR 0017) |
| Full DRC on the released GDS | Done | 0 required-rule markers in 33 tables; 873 recommended-rule markers in Croc's pad ring, waived |
| LVS on the released GDS | Done | netlists match, 0 errors (171,184 transistors); fill and seal ring included. SRAM and pad instances are left out on both sides (trusted foundry cells) |
| Fill and seal ring left the chip untouched | Done | `scripts/gds_diff.py`: all 501 cells identical, seal ring touches nothing; fill spacing is covered by DRC |
| Metal density | Done | 31-58 % per window on Metal1-4 (limits 25-75 %) |
| Foundry's own DRC sign-off | Not done | our deck is IHP's open KLayout deck; the foundry reruns its own (G7) |

### Power

| Item | Status | Evidence |
|---|---|---|
| Average power, three scenarios, after layout | **Target missed** | 5.97 / 8.09 / 9.25 mW against 1.5 / 2.0 / 3.0 (G2) |
| Static IR drop | Done | 7.6 mV on VDD + 6.1 mV on VSS = 1.1 % of 1.2 V, at 39 mW (four times the heaviest scenario) |
| Electromigration, dynamic IR drop, inrush | Not done | currents are small (33 mA at that load), but unchecked |
| 32 kHz always-on domain, power gating | Out of scope | spec §12 |

### I/O and ESD

| Item | Status | Evidence |
|---|---|---|
| Pads from the foundry library, clamps in every signal and supply pad | Done | IHP `sg13cmos5l_io`; diodes and RC clamps in its transistor netlist |
| 4 pads per supply, spread over the 4 sides | Done | `docs/08-pinout.md` |
| ESD test level (HBM/CDM) | Not done | needs silicon or an ESD simulation; the open library quotes no figure |
| Safe reset state | Partial | all GPIOs are inputs after reset; no on-chip pulls, so the board must provide them |

### Test (DFT)

| Item | Status | Evidence |
|---|---|---|
| Scan chains, automatic test patterns | Out of scope | spec §12; `testmode_i` only bypasses the reset synchronizer |
| SRAM self-test | Not done | the macros have a test port; it is tied off. Firmware can march-test 16 KiB (G5) |
| Debug access | Done | RISC-V debug over JTAG reads and writes all memory and registers |

### Packaging and logistics

| Item | Status | Evidence |
|---|---|---|
| Pinout and bond coordinates | Done | `docs/08-pinout.md`, generated from the layout |
| Package choice | Partial | QFN-64 proposed; no bonding review, no package model |
| Chip identity | Partial | `WSH1` readable at `0x2000_1008`; JTAG ID is still Croc's `0x1C0C5DB3`; no logo or text in metal (G7) |
| Shuttle seat, foundry agreement, submission form | Not done | G7 |

## The gaps, ranked

| # | Gap | Why it matters | Fix | Cost |
|---|---|---|---|---|
| G1 | Slow corner: 31 MHz, not 50 | a share of manufactured parts would fail when hot at low voltage | run at 32 MHz, or a register stage on the bus into the sensor hub (D17) | firmware check, or RTL + new layout |
| G2 | Power 3-4× over target | it decides battery life, the product's whole point | clock gating (D13): CPU in sleep, idle datapaths, peripherals, debug | RTL + regression + new layout |
| G3 | No stand-alone boot | after power-up, or a watchdog reset, the CPU waits in the boot ROM until a **JTAG host** loads code and raises an interrupt | boot from SPI flash, and restart from SRAM after a watchdog reset (D21) | boot ROM + small RTL change |
| G4 | No link to the watch's processor | results leave only by UART, JTAG and one wake pin | SPI or I2C target port | new block |
| G5 | No production test | bad dies can't be sorted cheaply | scan insertion, SRAM self-test | commercial tool or OpenROAD's DFT module |
| G6 | No formal gate-to-RTL equivalence | simulation covers only what the tests exercise | an equivalence checker that handles merged flip-flops | tool work |
| G7 | Foundry steps | a shuttle needs them | own JTAG ID, chip label, foundry DRC, submission | days, plus the seat |
| G8 | Abstract sensors | real parts have start-up sequences, FIFOs and errata | firmware drivers for chosen parts; board test | firmware |

G1, G2 and G3 were fixed together in v2.0.

## Final numbers against the Croc baseline

| Metric | Croc as imported (Phase 0) | WSH-1 | Change |
|---|---|---|---|
| Logic | 57.5 kGE | 103.7 kGE (sensor hub ≈ 48) | +80 % |
| SRAM | 4 KiB, 0.159 mm² | 16 KiB, 0.528 mm² | 4× the bits, 3.3× the area |
| Chip | 2.0 × 2.0 mm | 2.0 × 2.0 mm | none |
| Core utilization | 26.2 % | 58.0 % | the same silicon, better used |
| Clock signed off (typical corner) | 100 MHz | 50 MHz | half: chosen for area and power |
| Wire model behind that clock | router's estimate | extracted from layout | stricter |
| Power, same crude estimate (default activity) | 23.8 mW at 100 MHz | 12.9 mW at 50 MHz | not a measurement of real use |
| DRC | reduced rule set, 0 | **full rule set**, 0 required | stricter |
| LVS | not run | run | new |

(**kGE**: thousand gate equivalents, area divided by that of a 2-input NAND gate.)

## Bring-up plan

**Bring-up** is the first power-on of a new chip: small steps, each proving one thing the next relies on.

| Step | Do | Pass when | If it fails |
|---|---|---|---|
| 0 | Unpowered: resistance between each supply and ground | no short | stop: bonding or fabrication |
| 1 | VDD 1.2 V at a 50 mA limit, then VDDIO 3.3 V; reset low, clock off | only leakage (µA) | short, swapped supply |
| 2 | 1 MHz clock, release reset, read the JTAG ID | `0x1C0C5DB3` | check clock, `rst_ni`, `jtag_trst_ni`, `testmode_i` = 0 |
| 3 | JTAG: write and read every SRAM word (march test) | no errors | lower the clock; raise VDD to 1.26 V |
| 4 | Read `0x2000_1008` | `0x57534831` ("WSH1") | sensor-hub bus |
| 5 | Load and start `helloworld` | text on the UART | rebuild for the actual clock |
| 6 | `test_wsh_reset`, Croc's tests | all pass | compare with the RTL simulation |
| 7 | Loop the SPI and I2S pins to an FPGA replaying our traces; `test_wsh_periph`, `_se`, `_vad` | same numbers as simulation | logic analyser on the pins |
| 8 | Raise the clock 1 → 50 MHz in steps, at 1.08, 1.2 and 1.32 V; repeat 3, 5, 7 | a frequency-voltage map (**shmoo plot**) | tells us where G1 bites |
| 9 | Current in the three power scenarios (`power_s1`-`s3`) | within 30 % of the table above | leakage or clock-tree error |
| 10 | Real sensors, then `hub` for a day, worn | steps and heart rate against a reference watch | firmware |

**Board needs:** a 50 MHz oscillator (socketed: steps 2 and 8 need a variable source), 32.768 kHz clock, JTAG
probe, USB-UART at 3.3 V, 100 nF at every supply pin, the pull resistors listed in `docs/08-pinout.md`, and a
jumper in each supply for current. **Firmware needs:** `sw/config.h` assumes the simulator's 20 MHz clock;
rebuild with the real one or the UART speed is wrong. An OpenOCD configuration (the JTAG probe's software) still has
to be written.

## What broke and what we learned

- **We had checked the wrong file.** Phase 7's LVS read the layout *before* fill and seal ring. DRC had covered the
  final file, LVS had not. `scripts/run_lvs.sh --layout` now takes the released GDS, and `scripts/gds_diff.py`
  proves that finishing changed no chip cell. Sign-off means the exact bytes that ship.
- **The slow corner was only half slow.** Phase 7 swapped in slow standard cells but left typical SRAMs and pads.
  With all three slow (`scripts/sta_slow.sh`) the main path is unchanged at −12.02 ns, because it never touches an SRAM,
  but a JTAG output miss appeared.
- **Layout costs power.** The idle scenario rose from 4.80 mW on the synthesized netlist to 5.97 mW routed: the
  clock tree and wires that Phase 6 had to leave out.
- **A placement-stage timing model had a hole.** Setting a wire's capacitance per layer in OpenROAD also zeroes its
  resistance, so timing repair saw wires that were too fast. The final numbers use extraction and are safe; fixed in Phase 12.

## What a real tape-out would still require

1. **A second layout** with G1-G3 fixed: done, v2.0.
2. **Commercial-grade sign-off**: slow, typical and fast corners with on-chip variation, noise, electromigration
   and dynamic IR drop, and the foundry's DRC and LVS decks.
3. **Test**: scan chains, SRAM self-test, and test time budgeted per part.
4. **Agreements**: the foundry's process documents, a shuttle seat (many customers share one mask set) and export and IP checks.
5. **Package and board**: bonding review, package drawing, evaluation board, and bring-up firmware *before* the
   chips arrive.
6. **People**: someone other than the designer reviews this checklist.

## Questions an engineering leader would ask

**Would you sign this?** For a shuttle run whose purpose is learning, yes: it is manufacturable, testable over
JTAG, and most likely works at reduced speed. For a product, no: G1-G3 are each a reason to stop.

**What is the likeliest reason for a dead chip?** Something our tools share a blind spot on: the pad ring and SRAMs,
which LVS treats as trusted foundry parts, or the supply connections to them. The mitigation is
precedent: Croc's MLEM chip, taped out in this process family in 2024, worked. It used an older version of these scripts and other
standard cells, so it lowers the risk rather than removing it.

**Why release with known gaps?** Because each is measured, ranked and has a price. In diligence on a chip company, ask for this table: a team that says "everything passed" either has not looked or is
not telling.
