# WSH-1 status

_Last updated: 2026-12-17, end of the Phase 0 session._

## Current phase
**Phase 0: Cloud toolchain and baseline: complete**, PR open ("Phase 0: Cloud toolchain and
baseline"). Next: **Phase 1: Specification and golden models** (start only after the Phase 0 PR
is merged).

## Done in Phase 0
- `scripts/setup_cloud.sh`: native install of the exact IIC-OSIC-TOOLS **2026.09** tool builds
  (single Docker Hub layers pinned by sha256), apt runtime libs, Python packages, IHP KLayout
  submodules (incl. nested PyCell API) and PDK GDS. ~25 s; `--check` < 1 s. ADR 0001.
- `.claude/settings.json` SessionStart hook: `--check`, install if it fails.
- `scripts/metrics.py` (synth / backend / drc / runtime → Markdown or JSON).
- Unmodified Croc run end to end: firmware → Verilator → Yosys → OpenROAD → KLayout GDS + seal
  ring → DRC minimal. Explained in `docs/00-flow-walkthrough.md`.

## Next (Phase 1)
Spec `docs/01-spec.md`, `docs/regmap.md`, golden models `model/{activity,ppg,vad}.py`, synthetic
data generators, `docs/verification-plan.md`, ADRs for SRAM size, shared-vs-separate engine and
iDMA pre-roll. Inputs from Phase 0: the core is 26 % utilized at 2.0 × 2.0 mm, so there is room for
WSH blocks; WSH clock target 50 MHz vs Croc's met 100 MHz gives ~2× timing headroom.

## Blockers
None.

## Facts that differ from the brief (follow the code)
- Croc now targets **2.0 × 2.0 mm, 100 MHz**, **EZ130 8T** std cells on **SG13CMOS5L** (5 metal),
  reference container **2026.09** (brief says 2.24 mm / 80 MHz / 2025.12).
- `test_idma` needs `iDMAEnable=1` (off by default); Croc's CI runs it in a separate build.
- OpenROAD scripts hard-code `set_thread_count 8` (VM has 4 vCPU); left unmodified.

## Metrics trend
Source: `scripts/metrics.py all` (reports under `yosys/reports`, `openroad/reports`,
`klayout/drc-minimal`, runtimes in `build/logs`). Corner: typical (tt, 1.20 V, 25 °C).

| Metric | Phase 0 baseline (unmodified Croc) |
|---|---|
| Std-cell area after synthesis | 0.324 mm² = **57.5 kGE** (NAND2 = 5.645 µm²) |
| SRAM macros | 2 × 512×32 (4 KiB), 0.159 mm² |
| IO pads | 64 cells (synth: 0.922 mm²; layout incl. corners/fill: 1.149 mm²) |
| Die (with seal ring) | 2000 × 2000 µm (OpenROAD die 1916 × 1916 µm) |
| Core area / utilization | 1.94 mm² / **26.2 %** (std cells 19.6 %) |
| Clock target | clk_sys 10 ns (100 MHz) |
| Setup WNS / TNS (post-route) | **0.00 / 0.00 ns**, worst slack +0.01 ns, 0 violations |
| Hold worst slack (post-route) | **+0.10 ns**, 0 violations |
| Power (OpenROAD, default activity) | 23.8 mW |
| Wire length / vias | 1.32 m / 230,349 |
| Routing DRC | 0 (8 detailed-route iterations) |
| KLayout DRC minimal | **0 violations** |
| Sim: helloworld | PASS ("Hello World from Croc!", 3.70 ms sim time) |
| Sim: Croc tests | 7/7 applicable PASS (`test_idma` N/A without iDMA) |
| Runtime: synth / backend / DRC-min | 198 s / 4807 s (80 min) / 845 s |
| Runtime: Verilator build / helloworld | 25 s / 1.6 s |
| Peak RAM | 2.9 GB (detailed routing) |
| Disk used (VM `/`) | 13 GB total; tools 1.2 GB, PDK submodules 0.9 GB, flow outputs 0.45 GB |

## Session log
| Session | Phase | Result |
|---|---|---|
| 1 (2026-12-17) | 0 | Toolchain + baseline GDS, DRC-minimal clean |
