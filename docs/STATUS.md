# WSH-1 status

_Last updated: 2026-12-17, overnight run (Phases 1-3 stacked; owner merges in the morning)._

## Current phase
**Phase 3: Signal engine: complete** (branch `phase3-signal-engine`, PR stacked on the Phase 2 PR #3).
Overnight run ends here. Merge order: #2 (Phase 1) → #3 (Phase 2) → Phase 3 PR. Next: **Phase 4: Audio
front end (VAD)**, branch from `main` once all three are merged.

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

## Next (Phase 4)
`wsh_vad` RTL bit-exact with `model/vad.py` (add the μ-law encoder and ring writer to the model first, ADR 0004);
pre-roll ring writer on the user-domain OBI manager port; formal for ring pointers; ≥ 90 % coverage. Watch the area:
the WSH logic is at 50.3 kGE of the 60 kGE cap (D9).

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
| D9 | **Area: signal engine ≈ 37.6 kGE vs 20 kGE Phase 1 estimate**; WSH total 50.3 of the 60 kGE cap, VAD (9 kGE) would hit the cap. Proposed Phase 6 reduction (~8-12 kGE): constant shift amounts for rarely-tuned parameters, no recomputed debug thresholds, narrower coefficients. Alternative: raise the cap by ADR | `docs/03-signal-engine.md` §Area | budget call |

## Facts that differ from the brief (follow the code)
- Croc targets **2.0 × 2.0 mm, 100 MHz**, EZ130 8T cells on SG13CMOS5L, container **2026.09** (brief: 2.24 mm,
  80 MHz, 2025.12).
- Croc's CVE2 has **no M extension** (brief: RV32IMC) → ADR 0005.
- `test_idma` needs `iDMAEnable=1` (off by default).
- OpenROAD scripts hard-code `set_thread_count 8` (VM has 4 vCPU); left unmodified.

## Metrics trend
| Metric | Phase 0 (Croc) | Phase 1 (models) | Phase 2 (peripherals) | Phase 3 (signal engine) |
|---|---|---|---|---|
| Std-cell area (synth) | 57.5 kGE | budget: +50 kGE WSH (cap 60) + 3.4 kGE M ext | 73.7 kGE (peripherals 12.7, M ext 3.4) | 111.0 kGE (WSH 50.3: peripherals 12.7, SE ≈ 37.6) |
| SRAM | 4 KiB, 0.159 mm² | decided: 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² |
| Core utilization | 26.2 % | projected ~63 % | (no P&R this phase) | (no P&R) |
| Setup WNS / hold WS (post-route, 100 MHz) | 0.00 / +0.10 ns | (WSH target 50 MHz) | (Phase 6/7) | (Phase 6/7) |
| Power (OpenROAD default activity) | 23.8 mW @100 MHz | targets S1/S2/S3 ≤ 1.5/2.0/3.0 mW @50 MHz | - | - |
| DRC minimal | 0 | - | - | - |
| Step error walk/run | - | −0.42 … 0 % | - | RTL = model (bit-exact) |
| False steps at rest | - | 0 /min | - | RTL = model |
| BPM ±5 (clean) | - | 100 % of readings, MAE 0.62 | - | RTL = model |
| VAD detection ≥ 10 dB / false triggers | - | ≥ 98.5 % / 0 per 241 min | - | - |
| Model suite runtime | - | 51 s (4 procs) | 51 s | SE bench 283 s (638,500 samples) |
| Runtime synth / backend / DRC | 198 s / 80 min / 845 s | iDMA-on synth 271 s, M-on synth 237 s | synth 285 s | synth 359 s |
| Disk used (VM `/`) | 13 GB | 14 GB | 14 GB | 14 GB |

## Session log
| Session | Phase | Result |
|---|---|---|
| 1 (2026-12-17) | 0 | Toolchain + baseline GDS, DRC-minimal clean; PR #1 merged |
| 2 (2026-12-17, overnight) | 1 | Spec, regmap, golden models: all acceptance PASS (PR #2) |
| 2 (cont.) | 2 | Peripherals RTL + SoC integration: all acceptance PASS (PR #3) |
| 2 (cont.) | 3 | Signal engine: bit-exact, unbounded formal proofs, 100 % line coverage |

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
