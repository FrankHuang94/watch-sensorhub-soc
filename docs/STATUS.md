# WSH-1 status

_Last updated: 2026-12-17, overnight run (Phases 1-3 stacked; owner merges in the morning)._

## Current phase
**Phase 1: Specification and golden models: complete**, PR "Phase 1: Specification and golden models"
(stacked on nothing; base `main`). Next: **Phase 2: Peripheral RTL**, on branch `phase2-peripherals` created
from `phase1-spec-models`.

## Done
- Phase 0: native toolchain (IIC-OSIC-TOOLS 2026.09 tool layers), Croc baseline to DRC-clean GDS.
- Phase 1: `docs/01-spec.md` (requirements, maps, algorithms, budgets), `docs/regmap.yml` → `docs/regmap.md` +
  `sw/include/wsh_regs.h` (95 registers, `scripts/gen_regmap.py --check`), bit-exact golden models
  `model/{activity,ppg,vad,engine,fxp}.py`, generators `model/gen_{gait,ppg,audio}.py`, accuracy suite
  `python3 -m model.evaluate` → `docs/01-model-results.md` (all 5 acceptance criteria PASS),
  `docs/verification-plan.md`, ADRs 0002-0005, phase doc `docs/01-specification-and-models.md`.

## Next (Phase 2)
RTL for `wsh_spi_host`, `wsh_aon_timer`, `wsh_i2s_rx`, `wsh_clkctl`, `wsh_pinmux` in `rtl/wsh/`, OBI register
interfaces, user-domain integration, Bender + file lists, SPI IMU/PPG and I2S mic device models streaming Phase 1
traces, cocotb unit tests, firmware HAL. Also apply ADR 0005 (RV32MSlow, `-march=rv32imc_zicsr`) and
ADR 0002 (16 KiB SRAM) since they're integration-level parameters.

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

## Facts that differ from the brief (follow the code)
- Croc targets **2.0 × 2.0 mm, 100 MHz**, EZ130 8T cells on SG13CMOS5L, container **2026.09** (brief: 2.24 mm,
  80 MHz, 2025.12).
- Croc's CVE2 has **no M extension** (brief: RV32IMC) → ADR 0005.
- `test_idma` needs `iDMAEnable=1` (off by default).
- OpenROAD scripts hard-code `set_thread_count 8` (VM has 4 vCPU); left unmodified.

## Metrics trend
| Metric | Phase 0 (Croc) | Phase 1 (models) |
|---|---|---|
| Std-cell area (synth) | 57.5 kGE | budget: +50 kGE WSH (cap 60) + 3.4 kGE M ext |
| SRAM | 4 KiB, 0.159 mm² | decided: 16 KiB, 0.528 mm² |
| Core utilization | 26.2 % | projected ~63 % |
| Setup WNS / hold WS (post-route, 100 MHz) | 0.00 / +0.10 ns | (WSH target 50 MHz) |
| Power (OpenROAD default activity) | 23.8 mW @100 MHz | targets S1/S2/S3 ≤ 1.5/2.0/3.0 mW @50 MHz |
| DRC minimal | 0 | - |
| Step error walk/run | - | −0.42 … 0 % |
| False steps at rest | - | 0 /min |
| BPM ±5 (clean) | - | 100 % of readings, MAE 0.62 |
| VAD detection ≥ 10 dB / false triggers | - | ≥ 98.5 % / 0 per 241 min |
| Model suite runtime | - | 51 s (4 procs) |
| Runtime synth / backend / DRC | 198 s / 80 min / 845 s | iDMA-on synth 271 s, M-on synth 237 s |
| Disk used (VM `/`) | 13 GB | 14 GB |

## Session log
| Session | Phase | Result |
|---|---|---|
| 1 (2026-12-17) | 0 | Toolchain + baseline GDS, DRC-minimal clean; PR #1 merged |
| 2 (2026-12-17, overnight) | 1 | Spec, regmap, golden models: all acceptance PASS |
