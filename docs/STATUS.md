# WSH-1 status

_Last updated: 2026-12-18, Phase 6 session (PR #7 merged into `main`)._

## Current phase
**Phase 7: Physical design, IHP 130 nm: BLOCKED in detailed routing** (branch `phase7-physical-design`, no PR yet).
Phase 6 is merged (PR #8). Floorplan, placement, CTS and global routing are done and clean; detailed routing stalls
at ~50 shorts/spacing violations in one pin-dense hotspot. See Blockers.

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

- Phase 6: area-oriented synthesis at 50 MHz (`yosys/scripts/abc-area.script`, env knobs `WSH_SYN_*`), area by block;
  SDC review (`openroad/src/constraints.sdc`: 20 ns, test mode tied off, SRAM instance name fixed); post-synthesis
  STA `openroad/scripts/sta_synth.tcl`; gate-level firmware tests (`scripts/regress.sh --gl`); power flow
  `scripts/power.sh` (`sw/wsh/power_s{1,2,3}.c`, SAIF → `scripts/saif_window.py` → `scripts/saif_to_pins.py` →
  OpenROAD); ADR 0010; phase doc `docs/06-synthesis-timing.md`.

## Next (Phase 7, resume)
Read only the brief's Phase 7 section and the Blockers entry below. Owner picks the routing fix (B1 options), then:
finishing (`./run_backend.sh --finishing`, `klayout/run_finishing.sh --gds --seal`), post-route STA
(`openroad/scripts/sta_postroute.tcl`, plus the slow corner via `WSH_STDCELL_TT_LIB`; the first try on the
53-violation checkpoint exited early after EST-0026 "missing route" warnings, expected while nets are unfinished),
`klayout/run_drc.sh --full`, LVS (`scripts/verilog2spice.py` + IHP `run_lvs.py`), routed gate-level sims
(`scripts/sim_routed.sh helloworld test/test_wsh_se test/test_wsh_vad`), screenshots, then fill the placeholders in
`docs/07-physical-design.md` and ADR 0011 and open the PR. D13 (clock gating) was answered "after layout".

## Blockers
**B1: detailed routing does not converge in one hotspot (stuck rule hit, 2026-12-18).**
- Where: a ~25 × 70 µm patch at x 1462-1485, y 1030-1100 µm in the signal engine (`i_user/i_se`): 42 of the
  remaining 53 violations (Metal2-4 shorts and spacing between `i_se.cfg_*` configuration nets and the AOI221/NOR/NAND
  read/select logic around them). Two small spots elsewhere: 9 at (1022, 892) next to clock net
  `clknet_1_0__leaf_soc_clk_i`, 2 Metal1 spacing at (348, 1022). Local cell utilization there is only 44 %, so it is
  pin-access density (many 5-input AOI221 cells fed by ~300 configuration bits), not area.
- Global routing is clean (0 overflow, 20 % of capacity used); detailed routing goes 75,052 → 2,099 (pass 5) → 369
  (pass 10) → 169 → 50, then stalls. The lost continuous run 3 reached 7 at pass 46 after 5.7 h before a container
  restart killed it, so a very long uninterrupted run might finish, but this VM restarts.
- Three distinct fixes tried: (1) checkpointed continuation stages (`04b_drt_continue.tcl`): 369 → 169 → 50 → 53,
  each restart re-disturbs wiring (50 → 128 → 58); (2) local ECO that pads and re-legalises the ~175 hotspot cells and
  re-routes their 328 nets (`04x_eco_hotspot.tcl`, `WSH_ECO_PAD=2`): first stale guides (DRT-0218, fixed with a fresh
  global route), then DRT-0206 checkConnectivity on `i_croc/_3884_/A` after 4 passes; (3) rip-up and re-route of the
  478 hotspot nets without moving cells (`WSH_ECO_PAD=0`): 393 violations after 10 passes.
- Best hypothesis: placement packs the signal engine's configuration-mux cells too tightly for Metal2 pin access;
  the router can only fix it by moving cells, which it cannot do.
- Options for the owner (recommended first):
  a. Re-place with padding on the pin-dense multi-input cells (`set_placement_padding -masters {AOI221X1 OAI221X1
     AOI222X1 OAI2BB2X2 ...} -left 1 -right 1` in `02_placement.tcl`) and re-route in one stage; ≈ 4-6 h of compute,
     ideally in a session that does nothing else so a restart costs less.
  b. RTL: fewer configuration bits in the signal engine (also the Phase 6 area lever in ADR 0010), e.g. fixed
     shift amounts; changes the design and needs regression.
  c. Keep the current placement and run detailed routing uninterrupted for 6-8 h (run 3 reached 7); 0 is not proven.
- State kept on the VM only (build outputs are not committed): `openroad/save/04_croc.routed.zip` = 53-violation
  routing; `openroad/save/03_croc.cts.zip`, `04-01_croc.grt_repaired.zip` for a re-run. Re-creating the routed
  checkpoint from scratch takes ≈ 4 h (`./run_backend.sh --all` then `04b` stages).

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
| D9 | **Resolved in Phase 6 (ADR 0010 item 1):** area-oriented mapping at 50 MHz gives WSH ≈ 48 kGE (51.9 kept hierarchical) < 60 kGE cap, whole chip 103.7 kGE, setup +6.72 ns on `clk_sys`. History: **WSH logic 61.4 kGE vs the 60 kGE cap** (Croc flow). Signal engine ≈ 37.6 kGE (est. 20); VAD 11.1 kGE (budget 9). New finding: Croc's ABC script is delay-oriented whatever the clock (whole chip at 50 MHz = identical area); the VAD maps to 8.6 kGE with ABC's area script (−35 %). Levers for Phase 6: area-oriented mapping of the user domain + 50 MHz timing check; SE reductions (~8-12 kGE); VAD serial squarer (~1-2 kGE). Alternative: raise the cap by ADR | `docs/04-vad.md` §Area, ADR 0008 item 8 | budget call |
| D11 | Host-wake policy: hardware asserts HOST_WAKE for wrist, VAD onset, HR range, step goal, WDT bark; the CPU releases it at the next 1 s housekeeping tick (stand-in for an AP acknowledge, link out of scope) | ADR 0009 item 3 | product behaviour |
| D13 | **Answered "after layout" (2026-12-18):** Phase 7 lays out today's netlist; clock gating comes afterwards with a second layout run. Original question: **Power: 4.8 / 6.6 / 7.6 mW (S1/S2/S3) vs targets 1.5 / 2.0 / 3.0 mW** before layout. > 80 % is clock power in idle flops. Proposed: gate the CVE2 clock in `core_wrap` during `wfi` (~1.6 mW, core config change → ADR), clock WSH datapaths only while a sample is in flight (~2 mW), gate idle Croc peripherals + debug (~1.5 mW), slower idle clock. When: before Phase 7 layout or after? | ADR 0010 item 5, `docs/06-synthesis-timing.md` §Power | design change + schedule |
| D14 | Area-oriented ABC recipe + 50 MHz as the synthesis default; pre-layout reset-tree model (2.0 ns) and hold repair in post-synthesis STA | ADR 0010 items 1, 3 | flow + sign-off assumptions |
| D15 | Corner floorplan: SRAM bank 0 top-left (R0), bank 1 bottom-left (MX), logic between them and in a 589 µm column on the right; stacked banks and a 2.2 mm die rejected; placement density 0.55 | ADR 0011 items 1, 5 | floorplan |
| D16 | LVS and slow-corner inputs (EZ130 CDL, SS 1.08 V/125 °C library) fetched at run time from the pinned PDK archive, not committed | ADR 0011 item 4 | sign-off inputs |
| D12 | CI runs quick cocotb suites + one SoC test (< 10 min); full suites, hub demo and Croc tests only in `scripts/regress.sh` | ADR 0009 item 6 | CI scope |
| D10 | VAD ring: configuration latched when RING_EN goes 0→1; overflow drops one word (+BUS_ERR) and keeps running, a bus error stops the ring; partial word discarded on stop; firmware stops the ring before gating `clk_vad` | ADR 0008 items 4, 6, 7 | bus-master policy |

## Facts that differ from the brief (follow the code)
- Croc targets **2.0 × 2.0 mm, 100 MHz**, EZ130 8T cells on SG13CMOS5L, container **2026.09** (brief: 2.24 mm,
  80 MHz, 2025.12).
- Croc's CVE2 has **no M extension** (brief: RV32IMC) → ADR 0005.
- `test_idma` needs `iDMAEnable=1` (off by default).
- OpenROAD scripts hard-code `set_thread_count 8` (VM has 4 vCPU); left unmodified.

## Metrics trend
| Metric | Phase 0 (Croc) | Phase 1 (models) | Phase 2 (peripherals) | Phase 3 (signal engine) | Phase 4 (VAD) | Phase 5 (firmware) | Phase 6 (synthesis) | Phase 7 (layout, blocked) |
|---|---|---|---|---|---|---|---|---|
| Std-cell area (synth) | 57.5 kGE | budget: +50 kGE WSH (cap 60) + 3.4 kGE M ext | 73.7 kGE (peripherals 12.7, M ext 3.4) | 111.0 kGE (WSH 50.3: peripherals 12.7, SE ≈ 37.6) | 122.1 kGE (WSH 61.4: + VAD 11.1; VAD alone 8.6 with area mapping) | (no RTL change) | **103.7 kGE** (area recipe; WSH ≈ 48, 51.9 hier.) | 103.7 kGE (Phase 6 netlist) |
| SRAM | 4 KiB, 0.159 mm² | decided: 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² (bank 1 = pre-roll ring) | firmware ≤ 3.8 KB of bank 0 | 16 KiB, 0.528 mm² | 16 KiB, corner floorplan |
| Core utilization | 26.2 % | projected ~63 % | (no P&R this phase) | (no P&R) | (no P&R) | (no P&R) | (no P&R) | 57.5 % incl. SRAM macros (density 0.55) |
| Setup WNS / hold WS (post-route, 100 MHz) | 0.00 / +0.10 ns | (WSH target 50 MHz) | (Phase 6/7) | (Phase 6/7) | (Phase 6/7) | (Phase 6/7) | post-synth @50 MHz: +0.555 (clk_sys +6.72) / +0.050 after hold repair (raw −0.160) | after global route + repair: WNS +0.10 ns (TNS 0); post-route STA pending (B1) |
| Power (OpenROAD default activity) | 23.8 mW @100 MHz | targets S1/S2/S3 ≤ 1.5/2.0/3.0 mW @50 MHz | - | - | - | CPU asleep 99.12 % of the demo | SAIF, pre-layout: S1 4.80, S2 6.58, S3 7.58 mW @50 MHz | - |
| DRC minimal | 0 | - | - | - | - | - | - | routing: 53 violations (B1) |
| Step error walk/run | - | −0.42 … 0 % | - | RTL = model (bit-exact) | - | SoC = model (end to end) | gate-level SE test PASS | - |
| False steps at rest | - | 0 /min | - | RTL = model | - | - | - | - |
| BPM ±5 (clean) | - | 100 % of readings, MAE 0.62 | - | RTL = model | - | SoC = model (end to end) | gate-level SE test PASS | - |
| VAD detection ≥ 10 dB / false triggers | - | ≥ 98.5 % / 0 per 241 min | - | - | RTL = model (bit-exact): ≥ 98.5 % / 0 per 241 min (= model) | SoC = model; wake: pin 2 cycles, C handler 54 | gate-level VAD test PASS | - |
| Model suite runtime | - | 51 s (4 procs) | 51 s | SE bench 283 s (638,500 samples) | VAD bench: 129 traces, 478 M samples, 3 shards ≈ 45 min | regress.sh ≈ 18 min; CI 7.8 min (cached) | power flow ≈ 20 min (3 parallel gate-level sims) | - |
| Runtime synth / backend / DRC | 198 s / 80 min / 845 s | iDMA-on synth 271 s, M-on synth 237 s | synth 285 s | synth 359 s | synth ≈ 7 min (shared CPU with sims); 50 MHz re-run ≈ 7 min | hub demo sim 438 s (50 M cycles) | synth 57 s (was ~6 min); STA 30 s | place 8 min, CTS 1 min, GRT+repair ≈ 15 min, DRT ≈ 2 h to pass 10, 20-25 min per late pass |
| Disk used (VM `/`) | 13 GB | 14 GB | 14 GB | 14 GB | 14 GB | 13 GB | 13 GB | 15 GB |

## Session log
| Session | Phase | Result |
|---|---|---|
| 1 (2026-12-17) | 0 | Toolchain + baseline GDS, DRC-minimal clean; PR #1 merged |
| 2 (2026-12-17, overnight) | 1 | Spec, regmap, golden models: all acceptance PASS (PR #2) |
| 2 (cont.) | 2 | Peripherals RTL + SoC integration: all acceptance PASS (PR #3) |
| 2 (cont.) | 3 | Signal engine: bit-exact, unbounded formal proofs, 100 % line coverage |
| 3 (2026-12-17) | 4 | VAD + pre-roll ring: bit-exact on all audio traces, k-induction, 100 % line coverage |
| 4 (2026-12-18) | 5 | Hub firmware: end to end = models, CPU asleep 99.12 %, regression + CI green |
| 4 (cont.) | 6 | 103.7 kGE (D9 resolved), timing met at 50 MHz post-synthesis, power measured (D13 open) |
| 5 (2026-12-18) | 7 | Corner floorplan routes globally clean; detailed routing stuck at ~50 violations in one hotspot: B1, stuck rule, no PR |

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

## Phase 6 test status
| Check | Result |
|---|---|
| Synthesis (area recipe, 50 MHz) | PASS, 57 s, 103.7 kGE (WSH ≈ 48 kGE < 60 cap) |
| Post-synthesis STA (`openroad/scripts/sta_synth.tcl`) | setup +0.555 ns (clk_sys +6.72), hold +0.050 ns after repair (raw −0.160, 148 SRAM-input paths); only power pins unconstrained |
| Gate-level firmware tests (`scripts/regress.sh --gl`) | PASS: reset, periph, se, vad on the synthesized netlist |
| `scripts/regress.sh --gl` (RTL + gate level + hub + Croc + unit) | PASS (≈ 20 min) |
| Power (`scripts/power.sh`, SAIF, 193,052/193,955 pins annotated) | S1 4.80, S2 6.58, S3 7.58 mW (targets 1.5/2.0/3.0: D13) |
