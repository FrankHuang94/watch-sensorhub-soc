# WSH-1 status

_Last updated: 2026-12-18, Phase 5 session (PRs #5, #6 merged into `main`)._

## Current phase
**Phase 5: SoC integration, firmware, CI: complete** (branch `phase5-soc-firmware`, PR to `main`). Next:
**Phase 6: Synthesis and timing closure**, branch from `main` once the Phase 5 PR is merged.

## Done
- Phase 0: native toolchain (IIC-OSIC-TOOLS 2026.09 tool layers), Croc baseline to DRC-clean GDS.
- Phase 1: `docs/01-spec.md` (requirements, maps, algorithms, budgets), `docs/regmap.yml` → `docs/regmap.md` +
  `sw/include/wsh_regs.h` (95 registers, `scripts/gen_regmap.py --check`), bit-exact golden models
  `model/{activity,ppg,vad,engine,fxp}.py`, generators `model/gen_{gait,ppg,audio}.py`, accuracy suite
  `python3 -m model.evaluate` → `docs/01-model-results.md` (all 5 acceptance criteria PASS),
  `docs/verification-plan.md`, ADRs 0002-0005, phase doc `docs/01-specification-and-models.md`.

- Phase 2: `rtl/wsh/` `wsh_obi_reg`, `wsh_clkctl`, `wsh_pinmux`, `wsh_aon_timer`, `wsh_spi_host` (two-channel
  auto-sample), `wsh_i2s_rx`; `rtl/wsh/wsh_regs_pkg.sv` generated from the regmap; user-domain + `croc_soc`
  integration (6 IRQ lines, GPIO via pinmux, watchdog reset); 16 KiB SRAM and RV32MSlow applied; SV device models
  (`rtl/test/wsh_*_model.sv`) streaming Phase 1 traces; firmware HAL `sw/lib/*/wsh_hal.*`; SoC test
  `sw/test/test_wsh_periph.c`; cocotb benches `tb/cocotb/*`; `scripts/lint_wsh.sh`, `scripts/run_unit_tests.sh`;
  ADR 0006; phase doc `docs/02-peripherals.md`.

- Phase 3: `rtl/wsh/wsh_signal_engine.sv` (shared datapath, IMU + PPG contexts), bit-exact bench
  `tb/cocotb/signal_engine` (all Phase 1 traces, every stage), formal `formal/*.sby` + `scripts/run_formal.sh`
  (4 unbounded k-induction proofs), coverage `scripts/coverage_report.py` (100 %), SoC integration + firmware test
  `sw/test/test_wsh_se.c`; fixes to `wsh_i2s_rx` (W1C vs overflow race) and `wsh_clkctl` (gates open during reset);
  ADR 0007; phase doc `docs/03-signal-engine.md`.

- Phase 4: `model/vad.py` + G.711 μ-law encoder, `PrerollRing`, `run_system`; `rtl/wsh/wsh_vad.sv` (VAD + pre-roll
  ring writer, the user domain's OBI manager); bit-exact bench `tb/cocotb/vad` (all 129 audio traces, sharded:
  `WSH_VAD_SHARD=k/3`, then `python3 tb/cocotb/vad/test_vad.py --aggregate`); formal `formal/vad.sby`; SoC
  integration (IRQ 9 / mcause 25, HOST_WAKE onset event) + firmware test `sw/test/test_wsh_vad.c`, HAL
  `wsh_vad_*` + C μ-law codec; ADR 0008; phase doc `docs/04-vad.md`.

- Phase 5: hub demo firmware `sw/wsh/hub.c` (`wfi` loop, IRQ handlers, hardware host-wake policy, UART event log);
  scenario + expectations `model/hub_scenario.py`, checker `scripts/check_hub.py`; testbench monitor
  `rtl/test/wsh_tb_monitor.sv` (sleep, wake latency), device-model plusargs, `+nowave`, watchdog-reset handling; firmware tests
  `test_wsh_reset` (generated `sw/test/wsh_reset_table.h`) and `test_wsh_wdt`; `scripts/regress.sh`; CI
  `.github/workflows/wsh-ci.yml` (setup_cloud.sh `--tools`); ADR 0009; phase doc `docs/05-soc-firmware.md`.

## Next (Phase 6)
Read only the brief's Phase 6 section. D9 (area) belongs there: WSH logic is 61.4 kGE against the 60 kGE cap in
Croc's flow; ADR 0008 item 8 lists the levers (area-oriented ABC mapping first, then a 50 MHz timing check).
Run `scripts/regress.sh` after any RTL change (≈ 18 min; CI covers a 10-min subset).
Known red check: Croc's GitHub `backend` job has failed since Phase 2. `openroad/scripts/01_floorplan.tcl`
hard-codes the 512 × 32 SRAM macro, and the chip now uses 2048 × 32 banks (D2). Fix it with the floorplan
(Phase 6/7). Croc's `simulation` job failed for the same reason plus the M extension (D1) in its expected
`print_config` output; fixed in Phase 5 (`.github/scripts/check_sim.sh`).

## Blockers
None.

## Decisions for owner review
| # | Decision | Where | Why it needs you |
|---|---|---|---|
| D1 | Enable CVE2 `RV32MSlow` (Croc ships `RV32MNone`, i.e. RV32IC), firmware `-march=rv32imc_zicsr` | ADR 0005 | core configuration change; +3.4 kGE |
| D2 | SRAM 16 KiB (2 × 2048 × 32), bank 1 = audio pre-roll | ADR 0002 | +0.368 mm² SRAM, ~63 % core utilization |
| D3 | Pre-roll by a dedicated ring writer on the user-domain OBI manager port; iDMA stays off | ADR 0004 | changes `user_domain` from slave-only to also bus master |
| D4 | VAD "onset detected" = rising edge within 500 ms (ties the metric to the 512 ms pre-roll); 300 ms figure also reported (92.5-100 %) | verification-plan §4 | defines the acceptance metric |
| D5 | Shared IMU/PPG datapath, separate VAD | ADR 0003 | architecture |
| D6 | Pin plan on GPIO 20-28 via pinmux, no padframe change; 6 user IRQ lines (`NumExternalIrqs` 4 → 6) | spec §6-7 | board/firmware contract |
| D7 | Peripheral integration conventions: flat register bus + one OBI adapter; whole-block clock gating (writes to a gated block are ignored); MISO/SD through Croc's GPIO synchronizers (SPI ≤ clk/6); watchdog bite → stretched reset in `croc_soc`; abstract sensor register maps | ADR 0006 | touches `croc_soc.sv`, every pin and the reset path |
| D8 | Signal engine: keep the newest sample on overrun; clock gates held open during reset (changes `wsh_clkctl`) | ADR 0007 items 3, 5 | policy + a change to a Phase 2 block |
| D9 | **Area: WSH logic 61.4 kGE vs the 60 kGE cap** (Croc flow). Signal engine ≈ 37.6 kGE (est. 20); VAD 11.1 kGE (budget 9). New finding: Croc's ABC script is delay-oriented whatever the clock (whole chip at 50 MHz = identical area); the VAD maps to 8.6 kGE with ABC's area script (−35 %). Levers for Phase 6: area-oriented mapping of the user domain + 50 MHz timing check; SE reductions (~8-12 kGE); VAD serial squarer (~1-2 kGE). Alternative: raise the cap by ADR | `docs/04-vad.md` §Area, ADR 0008 item 8 | budget call |
| D11 | Host-wake policy: hardware asserts HOST_WAKE for wrist, VAD onset, HR range, step goal, WDT bark; the CPU releases it at the next 1 s housekeeping tick (stand-in for an AP acknowledge, link out of scope) | ADR 0009 item 3 | product behaviour |
| D12 | CI runs quick cocotb suites + one SoC test (< 10 min); full suites, hub demo and Croc tests only in `scripts/regress.sh` | ADR 0009 item 6 | CI scope |
| D10 | VAD ring: configuration latched when RING_EN goes 0→1; overflow drops one word (+BUS_ERR) and keeps running, a bus error stops the ring; partial word discarded on stop; firmware stops the ring before gating `clk_vad` | ADR 0008 items 4, 6, 7 | bus-master policy |

## Facts that differ from the brief (follow the code)
- Croc targets **2.0 × 2.0 mm, 100 MHz**, EZ130 8T cells on SG13CMOS5L, container **2026.09** (brief: 2.24 mm,
  80 MHz, 2025.12).
- Croc's CVE2 has **no M extension** (brief: RV32IMC) → ADR 0005.
- `test_idma` needs `iDMAEnable=1` (off by default).
- OpenROAD scripts hard-code `set_thread_count 8` (VM has 4 vCPU); left unmodified.

## Metrics trend
| Metric | Phase 0 (Croc) | Phase 1 (models) | Phase 2 (peripherals) | Phase 3 (signal engine) | Phase 4 (VAD) | Phase 5 (firmware) |
|---|---|---|---|---|---|---|
| Std-cell area (synth) | 57.5 kGE | budget: +50 kGE WSH (cap 60) + 3.4 kGE M ext | 73.7 kGE (peripherals 12.7, M ext 3.4) | 111.0 kGE (WSH 50.3: peripherals 12.7, SE ≈ 37.6) | 122.1 kGE (WSH 61.4: + VAD 11.1; VAD alone 8.6 with area mapping) | (no RTL change) |
| SRAM | 4 KiB, 0.159 mm² | decided: 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² (bank 1 = pre-roll ring) | firmware ≤ 3.8 KB of bank 0 |
| Core utilization | 26.2 % | projected ~63 % | (no P&R this phase) | (no P&R) | (no P&R) | (no P&R) |
| Setup WNS / hold WS (post-route, 100 MHz) | 0.00 / +0.10 ns | (WSH target 50 MHz) | (Phase 6/7) | (Phase 6/7) | (Phase 6/7) | (Phase 6/7) |
| Power (OpenROAD default activity) | 23.8 mW @100 MHz | targets S1/S2/S3 ≤ 1.5/2.0/3.0 mW @50 MHz | - | - | - | CPU asleep 99.12 % of the demo |
| DRC minimal | 0 | - | - | - | - | - |
| Step error walk/run | - | −0.42 … 0 % | - | RTL = model (bit-exact) | - | SoC = model (end to end) |
| False steps at rest | - | 0 /min | - | RTL = model | - | - |
| BPM ±5 (clean) | - | 100 % of readings, MAE 0.62 | - | RTL = model | - | SoC = model (end to end) |
| VAD detection ≥ 10 dB / false triggers | - | ≥ 98.5 % / 0 per 241 min | - | - | RTL = model (bit-exact): ≥ 98.5 % / 0 per 241 min (= model) | SoC = model; wake: pin 2 cycles, C handler 54 |
| Model suite runtime | - | 51 s (4 procs) | 51 s | SE bench 283 s (638,500 samples) | VAD bench: 129 traces, 478 M samples, 3 shards ≈ 45 min | regress.sh ≈ 18 min; CI 7.8 min (cached) |
| Runtime synth / backend / DRC | 198 s / 80 min / 845 s | iDMA-on synth 271 s, M-on synth 237 s | synth 285 s | synth 359 s | synth ≈ 7 min (shared CPU with sims); 50 MHz re-run ≈ 7 min | hub demo sim 438 s (50 M cycles) |
| Disk used (VM `/`) | 13 GB | 14 GB | 14 GB | 14 GB | 14 GB | 13 GB |

## Session log
| Session | Phase | Result |
|---|---|---|
| 1 (2026-12-17) | 0 | Toolchain + baseline GDS, DRC-minimal clean; PR #1 merged |
| 2 (2026-12-17, overnight) | 1 | Spec, regmap, golden models: all acceptance PASS (PR #2) |
| 2 (cont.) | 2 | Peripherals RTL + SoC integration: all acceptance PASS (PR #3) |
| 2 (cont.) | 3 | Signal engine: bit-exact, unbounded formal proofs, 100 % line coverage |
| 3 (2026-12-17) | 4 | VAD + pre-roll ring: bit-exact on all audio traces, k-induction, 100 % line coverage |
| 4 (2026-12-18) | 5 | Hub firmware: end to end = models, CPU asleep 99.12 %, regression + CI green |

## Phase 2 test status
| Check | Result |
|---|---|
| `scripts/run_unit_tests.sh` (regmap/trace freshness, 23 model tests, lint, 18 cocotb tests) | PASS |
| SoC `test_wsh_periph` (IDs, auto-samples == traces, I2S capture) | PASS |
| Croc tests | 7/7 applicable PASS (`test_idma` needs iDMA build) |
| Synthesis | PASS, 285 s |

## Phase 3 test status
| Check | Result |
|---|---|
| Bit-exact, full Phase 1 suite (`tb/cocotb/signal_engine`, 8 tests) | PASS: 350,500 IMU + 288,000 PPG samples, 0 differing bits |
| Formal (`scripts/run_formal.sh`) | 4/4 PASS, unbounded (k-induction) |
| Line coverage `wsh_signal_engine` | 100 % (273/273) |
| SoC `test_wsh_se`, `test_wsh_periph`, Croc tests | PASS (`test_idma` N/A) |
| Lint (`scripts/lint_wsh.sh`) | PASS (all blocks + SoC integration) |
| Synthesis | PASS, 359 s, 111.0 kGE |

## Phase 4 test status
| Check | Result |
|---|---|
| Bit-exact, full Phase 1 audio suite (`tb/cocotb/vad`, 6 tests, 3 shards) | PASS: 129 traces, 477.7 M samples, 1.87 M frames, 142.5 M ring writes, 0 differences |
| VAD accuracy from the RTL's onsets | ≥ 98.5 % / 0 per 241 min (= model) |
| Formal (`scripts/run_formal.sh`) | 6/6 PASS, unbounded (incl. `vad`) |
| Line coverage `wsh_vad` | 100 % (93/93) |
| Model tests (incl. firmware μ-law codec vs model, all inputs) | 37 PASS |
| SoC `test_wsh_vad`, `test_wsh_periph`, `test_wsh_se`, Croc tests | PASS (`test_idma` N/A) |
| Lint (`scripts/lint_wsh.sh`) | PASS (all blocks + SoC integration) |
| Synthesis | PASS, 122.1 kGE |

## Phase 5 test status
| Check | Result |
|---|---|
| End to end (`sw/wsh/hub.c` + `scripts/check_hub.py`) | PASS: 9 events + 12 final values = models (300 IMU, 600 PPG, 97,710 audio samples) |
| CPU asleep (testbench monitor, `core_busy_o`) | 99.12 % of 50.0 M cycles |
| Wake latency (event → HOST_WAKE / IRQ / core / C handler) | 2 / 1 / 1 / 54 cycles |
| `scripts/regress.sh` (reset, periph, se, vad, watchdog, hub, 8 Croc tests, unit) | PASS, ≈ 18 min |
| CI `wsh-ci` (GitHub, ubuntu:24.04 container, cached tools) | PASS, 7 min 50 s (first uncached run 9 min 42 s) |
| Croc GitHub jobs | `simulation` PASS (fixed this phase); `backend` FAIL since Phase 2 (floorplan names the 512 × 32 SRAM, Phase 6/7) |
