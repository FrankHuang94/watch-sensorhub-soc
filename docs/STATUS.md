# WSH-1 status

_Last updated: 2026-12-29 (PR #18, Phase 14, merged by the owner's order; D34 and D35 answered)._

## Current phase
**Phase 14 (GF180 layout of v2, release v2.1): done, all criteria PASS, merged (PR #18, `41b732f`).**
10 MHz at all 9 corners with extracted wires (worst setup +2.85 ns, hold +0.29 ns), 5.73 / 5.75 / 7.53 mW after layout (v1.1: 24.4 / 33.2 / 37.3), 18 of 18 firmware tests on the routed gates, boot from flash included.
This is the last phase of the v2 plan. None of the releases is published yet (B4-B7, owner actions).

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

- Phase 7: corner SRAM floorplan + rewritten power grid (`openroad/scripts/01_floorplan.tcl`, `power_grid.tcl`),
  pin-access padding (`floorplan_util.tcl`), calibrated wire RC (`init_tech.tcl`), post-route STA with OpenRCX
  (`openroad/scripts/sta_postroute.tcl`), gap fill (`klayout/scripts/gap_fill.py`, `fill_check.py`,
  `run_finishing.sh --gap-fill`), resumable full DRC (`klayout/scripts/drc_resumable.py`), LVS
  (`scripts/run_lvs.sh`, `scripts/lvs_deck.patch`, `scripts/verilog2spice.py`), routed-netlist simulation
  (`scripts/sim_routed.sh`, `scripts/ez130_sim_models.py`), layout images `docs/img/`; ADR 0011; phase doc
  `docs/07-physical-design.md`.

- CI (PR #10): watchdog test runs on the synthesized netlist, PDK downloads retry, `backend` job limit 300 min (≈ 4 h run, passes).

- Phase 8: `docs/08-tapeout-readiness.md`, `docs/08-pinout.md` + `docs/img/bonding.svg` (`scripts/gen_pinout.py`); sign-off on the
  released file `scripts/signoff.sh` (timing, slow corner `scripts/sta_slow.sh`, IR drop `openroad/scripts/ir_drop.tcl`, layout comparison
  `scripts/gds_diff.py`, LVS `scripts/run_lvs.sh --layout`); post-layout power `scripts/power_routed.sh`; release packaging
  `scripts/package_release.sh`; README rewritten (Croc's kept as `docs/croc-README.md`); ADR 0012.

- Phase 9: GF180 port in `gf180/` behind Bender target `gf180`: setup `scripts/setup_gf180.sh`, synthesis, LibreLane layout
  (`gf180/run_layout.sh`), sign-off (`gf180/signoff.sh`: 9 corners, library limits, crossings, DRC, LVS, GDS comparison, wafer.space precheck),
  routed-gate firmware (`gf180/sim_gate.sh`), power (`gf180/power.sh`), release packaging; ADR 0013; phase doc `docs/09-gf180-port.md`. No shared RTL changed.

- Phase 10 (v2): boot from SPI flash in the boot ROM (`rtl/bootrom/bootrom.S`, `scripts/gen_bootrom.py`), reset cause `AON.RST_CAUSE`, image builder
  `scripts/make_flash_image.py`, flash model `rtl/test/wsh_spi_flash_model.sv`, testbench `+flash_boot`; `scripts/regress.sh` runs 4 tests at a time and has 11 boot tests
  (10 on gates with `--gl`); CI runs three SoC tests; ADR 0014; phase doc `docs/11-flash-boot.md`.
- Phase 11 (v2): automatic clock gates for the CPU (`core_wrap.sv`), the bus with everything behind it, SPI, signal engine, voice detector, UART, GPIO and Croc's timer; registers
  `CLKCTL.PERIPH_EN` and `CLKCTL.GATE_FORCE` (98 registers); proofs `formal/gate_check.py` + `gate_{core,bus,blocks}.sby`, `scripts/run_formal.sh` now runs 4 tasks at a time; tests `sleep` and `attach`
  (RTL, gates, CI); power window moved so that it contains every sensor read; ADR 0015; phase doc `docs/12-clock-gating.md`.
- Phase 12 (v2): slow corner in the layout flow (`WSH_SLOW_CORNER`, `WSH_SETUP_MARGIN`; `WSH_STOP_AFTER_GRT=1` stops after a trial layout), mixed synthesis recipe (`WSH_SYN_ABC=mixed`, now the IHP default), bus register stage
  `rtl/wsh/wsh_obi_req_cut.sv`, signal-engine peak logic in three steps, JTAG timed at 25 MHz, no double spacing on clock nets, wire resistance after global routing fixed (ADR 0012 item 7); ADR 0016; phase doc `docs/13-slow-corner.md`.
- Phase 13 (v2): final layout `klayout/out/croc.gapfilled.gds.gz` (sha256 `b35d9028...`); boot-failure signal on gpio28 (D30); hold ECO `openroad/scripts/04h_eco_hold.tcl`, antenna repair on the final wires
  `04a_antenna.tcl` (`run_backend.sh --antenna`, part of `--all` and CI); `scripts/signoff.sh` covers three corners, antennas per step and the finished GDS; routed-gate tests with flash boot and watchdog restart;
  `scripts/package_release.sh v2.0`; ADR 0017; phase doc `docs/14-ihp-v2-signoff.md`, notes `docs/release-notes-v2.0.md`. Antenna finding added to v1.0's notes.
- Phase 14 (v2): GF180 layout of the v2 design (run `g1`, one layout run, no new flow steps); one test table for both chips `scripts/routed_tests.sh`; `gf180/sim_gate.sh` takes test names, `gf180/package_release.sh`
  writes one folder per version; phase doc `docs/15-gf180-v2.md`, notes `docs/release-notes-v2.1.md`. No RTL changed. Found: the memory clock runs in sleep, 1.6 mW on GF180 (D35).

## Next
Owner publishes the four releases (B4-B7). The v2 plan has no further phase; before a real GF180 order, reopen D35.
 To rebuild v1.0 see `docs/08-tapeout-readiness.md`; to rebuild v2.1 (or v1.1 from commit `06216de`): `scripts/setup_gf180.sh`,
`gf180/run_synthesis.sh`, `gf180/run_layout.sh <tag> --skip Magic.DRC` (≈ 4 h), `gf180/signoff.sh <tag>` (≈ 4.5 h), `gf180/sim_gate.sh`, `gf180/power.sh <tag>`,
`gf180/package_release.sh <tag>`. Run the design-rule checks with nothing else on the machine (up to 5.6 GB per worker).

## Blockers
**B4: the GitHub Release is not published (open, owner action).** Cloud sessions get HTTP 403 "Creating, editing, or deleting
releases is not permitted for this session type", so neither the release nor its tag exists. To close: after merging the Phase 8 PR, on GitHub
choose Releases → Draft a new release, new tag `v1.0-ihp-tapeout-ready` on commit `562fe20` (or `main`), paste `docs/release-notes-v1.0.md` (corrected on 2026-12-27: antenna finding), attach the 8 files that
`scripts/package_release.sh` made (sent to the owner on 2026-12-23), publish. If the files are lost, rebuild the layout from the tag; the
checksums may then differ, so repeat the sign-off.

**B5: the v1.1 GF180 release is not published (open, owner action),** for the same reason as B4. Tag `v1.1-gf180-tapeout-ready` on commit `06216de` (the Phase 9 merge), text
`docs/release-notes-v1.1.md`, files from `gf180/package_release.sh` (sent to the owner on 2026-12-24).

**B6: the v2.0 release is not published (open, owner action),** for the same reason as B4. Tag `v2.0-ihp-tapeout-ready` on commit `387992a` (the Phase 13 merge), text `docs/release-notes-v2.0.md`,
files from `scripts/package_release.sh v2.0` (sent to the owner on 2026-12-27; checksums in the notes).

**B7: the v2.1 GF180 release is not published (open, owner action),** for the same reason as B4. Tag `v2.1-gf180-tapeout-ready` on commit `41b732f` (the Phase 14 merge), text `docs/release-notes-v2.1.md`,
files from `gf180/package_release.sh g1 v2.1` (sent to the owner on 2026-12-28; checksums in the notes).

**B1 (routing hotspot): resolved 2026-12-19** by pin-access padding (ADR 0011 item 9); detailed routing 0 violations.

**B2: metal density in the logic column: resolved 2026-12-20** by gap fill (ADR 0011 item 11): Metal1-4 at
31.3-58.4 % per 800 µm window, 40.7-55.3 % global; full DRC 0 required-rule markers. Original report: `M1Fil.h`-`M4Fil.h`: Metal1-4 plus fill must cover ≥ 25 % of any
800 µm window; the two windows over the right-hand logic column measure 22.8-25.9 % after IHP's filler (smallest
fill shape 1 µm, cannot fit between dense routes). Options in D18.

**B3: whole-chip LVS: resolved 2026-12-20** by a deck patch (`scripts/lvs_deck.patch`, ADR 0011 item 10):
netlists match, 0 errors, 171,184 devices, 140,402 nets; pads and SRAM macros are foundry IP outside the
comparison. Original report: IHP's deck extracts the layout in 6 min, then stays in its RF-MOS
model-mapping pass (Ruby, ~1 M transistors) past a 4 h limit on 4 vCPU / 15 GB. Substitutes: router 0 opens/shorts,
antenna 0, routed-netlist firmware tests pass. Options in D19. Also: DRC tables `activfiller`/`gatpolyfiller` were
OOM-killed and are not yet run.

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
| D13 | **Done in Phase 11 (ADR 0015), confirmed after layout in Phase 13: 1.07 / 1.07 / 1.66 mW.** **Post-layout power is 5.97 / 8.09 / 9.25 mW (ADR 0012 item 4). Answered "after layout" (2026-12-18):** Phase 7 lays out today's netlist; clock gating comes afterwards with a second layout run. Original question: **Power: 4.8 / 6.6 / 7.6 mW (S1/S2/S3) vs targets 1.5 / 2.0 / 3.0 mW** before layout. > 80 % is clock power in idle flops. Proposed: gate the CVE2 clock in `core_wrap` during `wfi` (~1.6 mW, core config change → ADR), clock WSH datapaths only while a sample is in flight (~2 mW), gate idle Croc peripherals + debug (~1.5 mW), slower idle clock. When: before Phase 7 layout or after? | ADR 0010 item 5, `docs/06-synthesis-timing.md` §Power | design change + schedule |
| D14 | Area-oriented ABC recipe + 50 MHz as the synthesis default; pre-layout reset-tree model (2.0 ns) and hold repair in post-synthesis STA | ADR 0010 items 1, 3 | flow + sign-off assumptions |
| D15 | Corner floorplan: SRAM bank 0 top-left (R0), bank 1 bottom-left (MX), logic between them and in a 589 µm column on the right; stacked banks and a 2.2 mm die rejected; placement density 0.55 | ADR 0011 items 1, 5 | floorplan |
| D16 | LVS and slow-corner inputs (EZ130 CDL, SS 1.08 V/125 °C library) fetched at run time from the pinned PDK archive, not committed | ADR 0011 item 4 | sign-off inputs |
| D17 | **Answered in Phase 12 (ADR 0016), confirmed after layout in Phase 13: +0.53 ns at 50 MHz.** Slow corner (SS 1.08 V/125 °C cells): setup −12.0 ns at 50 MHz, i.e. ~31 MHz worst case (Phase 8: same with slow SRAMs and pads; JTAG output −1.5 ns at 40 MHz). Sign-off stays tt/ff (Croc's corners). Options: run at 32 MHz (CPU asleep 99 % in Phase 5, likely fine), a register stage on the bus into `user_domain`, or delay-oriented synthesis of the long paths | `docs/07-physical-design.md` §Timing | product spec vs area/schedule |
| D18 | **Chosen (owner: "close B2 and B3 first"):** gap fill, i.e. our own Metal1-4 fill pieces (1-5 µm, Manhattan, 5 nm grid, ≤ 38 % per tile) between IHP's fill grid, instead of re-placing at lower density or `density_fill`; recommended-rule DRC markers (`Pad.*R`, 873) waived as Croc's unchanged pad ring | ADR 0011 items 10-11 | tape-out readiness: a custom fill script, not IHP's |
| D19 | **Chosen:** patch a copy of IHP's LVS deck to skip RF-MOS mapping (no RF devices here); LVS scope = all standard cells and wiring, SRAM and pad instances compared as foundry IP (pins only), 4-bit flip-flops flattened | ADR 0011 item 10 | sign-off method and scope |
| D20 | Release this layout as `v1.0-ihp-tapeout-ready` with three known gaps (power, slow corner, boot), listed first, instead of waiting for a second layout; bundle their fixes into one later layout run | ADR 0012 items 1-2 | what the release claims; schedule |
| D22 | GF180 slot: wafer.space **full slot 1x1** ($8,000 at Run 3 prices, Run 3 closed, no next run announced on 2026-12-23), not the quarter slot in the brief: 16 KiB of SRAM alone is 6.7 mm² | ADR 0013 item 1 | cost |
| D23 | GF180 memory: 32 of the foundry's own SRAM macros instead of the 2.7× denser community macro that is only partially silicon-verified | ADR 0013 item 2 | risk vs area |
| D24 | GF180 clock: 10 MHz met at all 9 corners, instead of 50 MHz at the typical corner; microphone at 15.6 kHz | ADR 0013 item 4 | performance |
| D21 | **Resolved in Phase 10 by D25 (reload from flash in both cases).** Original: The CPU waits in the boot ROM for a JTAG host after power-up and after a watchdog reset. Proposal: restart from SRAM after a watchdog reset (sticky reset-cause bit), and boot from SPI flash on a strap | ADR 0012 item 5, readiness gap G3 | product behaviour; RTL change |
| D25-D29 | **Approved by the owner 2026-12-25 with the v2 plan (D25, D26 done in Phase 10, ADR 0014):** boot from SPI flash, also after a watchdog reset (changes D21); boot pins gpio19/gpio31; CPU clock gated in sleep; slow corner needs tools, synthesis recipe and registers together (widens D17), 50 MHz not assured, slower clock as fallback; when to do GF180 v2.1 (D29: built in Phase 14) | `docs/10-v2-plan.md` | scope of v2 |
| D30 | **Answered yes (2026-12-27), done in Phase 13:** after a failed boot the boot ROM holds gpio28 (HOST_WAKE) high until JTAG starts a program or the chip is reset | ADR 0014, amendment | product behaviour |
| D31 | One clock gate for the bus and everything behind it (debug module, boot ROM, registers), not separate gates as planned; UART, GPIO and Croc's timer keep running in sleep unless firmware clears `PERIPH_EN`; `mcycle` stops while the CPU sleeps | ADR 0015 |
| D32 | Phase 12 choices: 50 MHz kept (D28's slower clock is not needed); JTAG timed at 25 MHz instead of 40; debug crossing allowance 6 ns instead of 3; peripheral and sensor-hub accesses take one cycle more, so the C interrupt handler starts 65 cycles after an event instead of 54 | ADR 0016 | product behaviour, constraints |
| D33 | Booting from flash takes 29.7 ms for the 3.9 KB demo, not 15.8: Phase 12's bus register also slows down fetches from the boot ROM. Kept, because the 50 ms target holds (up to about 6.9 KB) and a fix needs new proofs and a new layout | ADR 0016 | boot time vs schedule |
| D34 | **Accepted by the owner 2026-12-29.** v2.0 sign-off: hold and antennas repaired on the finished layout instead of a new layout run (28 buffers, 611 diodes); hold margin +0.026 ns at the fast corner accepted; the released file therefore needs three commands to rebuild, not one | ADR 0017 | sign-off method, margin |
| D35 | **Accepted by the owner 2026-12-29: leave it as is, reopen before a real GF180 order.** The memory clock keeps running while the chip sleeps: about 1.6 of 5.73 mW idle on GF180 (32 memory blocks), little on IHP (2 blocks). Gating it changes the shared RTL and needs a proof, a regression and new layouts. Do it only before a real GF180 order | `docs/15-gf180-v2.md` | power vs another layout round |
| D12 | CI runs quick cocotb suites + one SoC test (< 10 min); full suites, hub demo and Croc tests only in `scripts/regress.sh` | ADR 0009 item 6 | CI scope |
| D10 | VAD ring: configuration latched when RING_EN goes 0→1; overflow drops one word (+BUS_ERR) and keeps running, a bus error stops the ring; partial word discarded on stop; firmware stops the ring before gating `clk_vad` | ADR 0008 items 4, 6, 7 | bus-master policy |

## Facts that differ from the brief (follow the code)
- Croc targets **2.0 × 2.0 mm, 100 MHz**, EZ130 8T cells on SG13CMOS5L, container **2026.09** (brief: 2.24 mm,
  80 MHz, 2025.12).
- Croc's CVE2 has **no M extension** (brief: RV32IMC) → ADR 0005.
- `test_idma` needs `iDMAEnable=1` (off by default).
- OpenROAD scripts hard-code `set_thread_count 8` (VM has 4 vCPU); left unmodified.

## Metrics trend
| Metric | Phase 0 (Croc) | Phase 1 (models) | Phase 2 (peripherals) | Phase 3 (signal engine) | Phase 4 (VAD) | Phase 5 (firmware) | Phase 6 (synthesis) | Phase 7 (layout) | Phase 8 (sign-off) | Phase 9 (GF180) | Phase 10 (flash boot) | Phase 11 (clock gating) | Phase 12 (slow corner) | Phase 13 (v2 sign-off) | Phase 14 (GF180 v2) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Std-cell area (synth) | 57.5 kGE | budget: +50 kGE WSH (cap 60) + 3.4 kGE M ext | 73.7 kGE (peripherals 12.7, M ext 3.4) | 111.0 kGE (WSH 50.3: peripherals 12.7, SE ≈ 37.6) | 122.1 kGE (WSH 61.4: + VAD 11.1; VAD alone 8.6 with area mapping) | (no RTL change) | **103.7 kGE** (area recipe; WSH ≈ 48, 51.9 hier.) | 103.7 kGE (Phase 6 netlist) | 103.7 kGE (same layout) | 1.483 mm² same recipe (≈ 135 kGE); 1.749 mm² delay recipe (used) | **104.6 kGE** (+0.9: boot ROM +0.7) | **104.9 kGE** | **112.2 kGE** (WSH 49.3) | **112.3 kGE** | 1.788 mm² (delay recipe; v1.1 1.749) |
| SRAM | 4 KiB, 0.159 mm² | decided: 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² | 16 KiB, 0.528 mm² (bank 1 = pre-roll ring) | firmware ≤ 3.8 KB of bank 0 | 16 KiB, 0.528 mm² | 16 KiB, corner floorplan | - | 16 KiB, 6.70 mm² (32 macros) | - | - | - | - | 16 KiB, 6.70 mm² (32 macros) |
| Core utilization | 26.2 % | projected ~63 % | (no P&R this phase) | (no P&R) | (no P&R) | (no P&R) | (no P&R) | 58.0 % incl. SRAM macros (density 0.55, +4.5 % padding) | - | 75 % incl. SRAM (47 % outside it) | - | - | 61 % incl. SRAM macros (trial layout, density 0.50) | 61.4 % incl. SRAM macros | 74 % incl. SRAM (46 % outside it) |
| Setup WNS / hold WS (post-route, 100 MHz) | 0.00 / +0.10 ns | (WSH target 50 MHz) | (Phase 6/7) | (Phase 6/7) | (Phase 6/7) | (Phase 6/7) | post-synth @50 MHz: +0.555 (clk_sys +6.72) / +0.050 after hold repair (raw −0.160) | **post-route (OpenRCX) @50 MHz: +0.28 ns tt / +0.02 ns ff hold, TNS 0**; SS corner −12.0 ns | same, re-run: +0.28 / +0.02 ns; true slow corner −12.02 ns | **@10 MHz, worst of 9 corners: +2.16 / +0.35 ns** | post-synth: clk_sys +6.57 ns, worst +0.555 / hold +0.050 after repair | post-synth @50 MHz: +0.569 (clk_sys +6.78) / +0.052 after hold repair (raw −0.250) | **trial layout (planned wires) @50 MHz: slow corner +0.80 ns, fast hold +0.04 ns**; before layout, typical: clk_sys +9.40 ns | **post-route (OpenRCX) @50 MHz: setup +0.53 ss / +3.80 tt / +4.57 ff, hold +0.228 / +0.108 / +0.026 ns** | **@10 MHz, worst of 9 corners: +2.85 / +0.29 ns** |
| Power (OpenROAD default activity) | 23.8 mW @100 MHz | targets S1/S2/S3 ≤ 1.5/2.0/3.0 mW @50 MHz | - | - | - | CPU asleep 99.12 % of the demo | SAIF, pre-layout: S1 4.80, S2 6.58, S3 7.58 mW @50 MHz | - | **post-layout, SAIF: S1 5.97, S2 8.09, S3 9.25 mW**; static IR drop 7.6 + 6.1 mV | SAIF, post-layout: S1 24.4, S2 33.2, S3 37.3 mW @10 MHz; IR drop 3.9 + 4.1 mV | - | **SAIF, pre-layout: S1 0.63, S2 0.63, S3 1.15 mW @50 MHz** | SAIF, pre-layout: 0.63 / 0.63 / 1.16 mW | **SAIF, post-layout: 1.07 / 1.07 / 1.66 mW @50 MHz**; IR drop 7.5 + 6.3 mV at 40 mW | **SAIF, post-layout: 5.73 / 5.75 / 7.53 mW @10 MHz**; IR drop 1.6 + 1.6 mV |
| DRC minimal | 0 | - | - | - | - | - | - | route 0; **full DRC 0 required-rule markers** (873 recommended `Pad.*R` waived); **LVS match** | **LVS match on the released GDS** (fill + seal ring) | **full KLayout DRC 0; LVS match** (cell level) | - | - | - | route 0; antennas per step 0; **LVS match on the final GDS**; full DRC: **0 required-rule markers** (873 recommended `Pad.*R` waived) | **full KLayout DRC 0; LVS match** (cell level) |
| Step error walk/run | - | −0.42 … 0 % | - | RTL = model (bit-exact) | - | SoC = model (end to end) | gate-level SE test PASS | - | - | - | - | - | - | routed-gate SE test PASS | routed-gate SE test PASS |
| False steps at rest | - | 0 /min | - | RTL = model | - | - | - | - | - | - | - | - | - | - | - |
| BPM ±5 (clean) | - | 100 % of readings, MAE 0.62 | - | RTL = model | - | SoC = model (end to end) | gate-level SE test PASS | - | - | - | - | - | - | - | - |
| VAD detection ≥ 10 dB / false triggers | - | ≥ 98.5 % / 0 per 241 min | - | - | RTL = model (bit-exact): ≥ 98.5 % / 0 per 241 min (= model) | SoC = model; wake: pin 2 cycles, C handler 54 | gate-level VAD test PASS | - | - | - | - | wake: C handler 54 cycles | wake: pin 2 cycles, C handler 65 cycles | routed-gate VAD test PASS | routed-gate VAD test PASS |
| Model suite runtime | - | 51 s (4 procs) | 51 s | SE bench 283 s (638,500 samples) | VAD bench: 129 traces, 478 M samples, 3 shards ≈ 45 min | regress.sh ≈ 18 min; CI 7.8 min (cached) | power flow ≈ 20 min (3 parallel gate-level sims) | - | - | - | - | - | - | - | - |
| Runtime synth / backend / DRC | 198 s / 80 min / 845 s | iDMA-on synth 271 s, M-on synth 237 s | synth 285 s | synth 359 s | synth ≈ 7 min (shared CPU with sims); 50 MHz re-run ≈ 7 min | hub demo sim 438 s (50 M cycles) | synth 57 s (was ~6 min); STA 30 s | place 7 min, CTS 2 min, GRT+repair 4 min, DRT 1 h 41 min; full DRC 7 h 8 min sequential (resumable) | signoff.sh ≈ 40 min; routed power ≈ 20 min | layout ≈ 4 h incl. DRC; power 12 min | - | - | synth 2.5 min; trial layout 20 min | backend ≈ 3 h + antenna repair 65 min; signoff.sh 34 min; routed power 9 min | layout 3 h 15 min incl. DRC (wiring 11 min); power 4 min; precheck precheck 3 h 14 min |
| Disk used (VM `/`) | 13 GB | 14 GB | 14 GB | 14 GB | 14 GB | 13 GB | 13 GB | 15 GB → 17 GB | 17 GB | 47 GB (two tool sets, two PDK versions) | 46 GB | 46 GB | 48 GB | 50 GB | 53 GB |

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
| 5 (cont., 2026-12-19) | 7 | Padding fixed B1 (0 violations); wire-RC calibration fixed −6.6 ns → +0.28 ns post-route; DRC density (B2) and LVS (B3) open |
| 5 (cont., 2026-12-20) | 7 | LVS match (B3); gap fill + resumable DRC: full DRC 0 required-rule markers (B2); PR opened |
| 6 (2026-12-20 to 22) | CI | Watchdog gate-level test, download retries, backend job limit: all 9 GitHub checks pass (PR #10) |
| 7 (2026-12-23) | 8 | Sign-off repeated on the released GDS, post-layout power, IR drop, checklist, pinout, release v1.0 packaged (publishing blocked, B4); found D21 |
| 8 (2026-12-23 to 24) | 9 | GF180 port: 6 layout runs (wire calibration, SRAM clock edges, pad edges, one Metal3 rule, unseen nets), final run `f6` signed off |
| 9 (2026-12-25) | plan | PR #12 merged; v2 plan from measurements on the v1.0 layout: power by block, slow-corner causes |
| 9 (cont.) | 10 | Plan approved and merged (PR #13); boot from flash: all acceptance PASS on RTL and gates, +0.9 kGE |
| 9 (cont.) | 11 | Clock gating with unbounded proofs; found: SPI select stuck when switched off mid-transfer, power window that missed two of three sensor reads |
| 9 (2026-12-26) | 12 | PR #15 merged; slow corner −11.4 → +0.80 ns in a trial layout: three corners in the flow, faster gates for CPU and bus, bus register stage, signal engine split |
| 10 (2026-12-26 to 27) | 13 | PR #16 merged; final v2 layout: three corners, power and firmware pass; found and repaired 254 antenna nets that IHP's open deck does not see (v1.0 has 192) |
| 10 (2026-12-28) | 14 | PR #17 merged; GF180 layout of v2 in one run, all sign-off checks incl. wafer.space's precheck PASS; v2.1 packaged; PR #18 merged; owner accepted D34 and D35 (2026-12-29) |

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

## Phase 7 test status
| Check | Result |
|---|---|
| Detailed routing (`openroad/run_backend.sh --all`) | PASS, 0 violations, 58.0 % utilization |
| Post-route STA, OpenRCX (`openroad/scripts/sta_postroute.tcl`) | setup +0.28 ns tt, hold +0.02 ns ff, TNS 0; reset tree +14.1 ns; SS corner −12.0 ns (D17) |
| Routed-netlist firmware (`scripts/sim_routed.sh`) | PASS: helloworld, `test_wsh_se`, `test_wsh_vad` |
| Fill pre-check (`klayout/scripts/fill_check.py`) | 0 on Metal1-4 (a1, a2, b, c, off-grid, angle) |
| Full DRC (`klayout/scripts/drc_resumable.py`, 33 tables) | 0 required-rule markers; 873 recommended (`Pad.fR_M2/M3/M4/TM1` 797, `Pad.dR`/`Pad.d1R` 76) waived |
| LVS (`scripts/run_lvs.sh`) | match, 0 errors (core scope, ADR 0011 item 10) |
| `scripts/regress.sh` | PASS, 15/15 |

## Phase 8 test status
| Check | Result |
|---|---|
| Timing re-run (`scripts/signoff.sh`) | PASS: +0.28 ns tt setup, +0.02 ns ff hold, TNS 0 |
| True slow corner (`scripts/sta_slow.sh`) | −12.02 ns `clk_sys`, −1.50 ns JTAG output (D17, not a sign-off corner) |
| Layout comparison (`scripts/gds_diff.py`) | PASS: 501 cells identical, finishing added only fill and seal ring |
| LVS on the released GDS (`scripts/run_lvs.sh --layout`) | PASS: netlists match, 0 errors, 0 warnings, 32 min |
| Full DRC on the released GDS | PASS (Phase 7 run; file unchanged since, `package_release.sh` checks the order): 0 required-rule markers |
| Static IR drop (`openroad/scripts/ir_drop.tcl`) | PASS: VDD 7.6 mV, VSS 6.1 mV at 39 mW |
| Post-layout power (`scripts/power_routed.sh`, 99.3 % of pins annotated) | 5.97 / 8.09 / 9.25 mW: targets missed (D13) |
| `scripts/regress.sh --quick` | PASS: 5 firmware tests, hub demo (CPU asleep 99.12 %), unit tests |

## Phase 9 test status
Final run `f6` = run `f4` up to post-CTS repair, then from `WSH.PadDrivers` on with the final step; a fresh run executes the same steps.

| Check | Result |
|---|---|
| Routing, antenna (router) | PASS: 0 / 0 |
| Timing with extracted wires, 9 corners, 10 MHz | PASS: setup +2.16 ns, hold +0.35 ns |
| Library limits (`gf180/check_limits.tcl`), clock crossings (`gf180/check_cdc.tcl`), 3 corners | PASS |
| KLayout antenna, density; KLayout/Magic layout comparison | PASS: 0 / 0 / 0 |
| Full KLayout DRC | PASS: 0 violations, 162 of 162 rule groups completed, on the released GDS (same SHA-256) |
| LVS (Netgen) | PASS: 80,772 instances, 79,809 nets, circuits match uniquely; library cells, SRAMs and pads are black boxes |
| Released GDS = checked layout + fill + seal ring (`gf180/gds_diff.py`) | PASS |
| wafer.space precheck | PASS: slot 1x1, chip-on-board, 0 violations in density, antenna and all 162 rule groups (4.5 h; informational Magic DRC skipped) |
| Firmware on the synthesized / routed gates (`gf180/sim_gate.sh`) | PASS 12/12 / PASS 13/13; `test_wsh_wdt` reconnects over JTAG after the bite (`+wdt_bite`) |
| Power (`gf180/power.sh`, 97.8 % of pins annotated) | 24.4 / 33.2 / 37.3 mW |
| IHP unchanged: netlist byte-identical, `scripts/regress.sh`, SAIF converter output byte-identical | PASS |

## Phase 11 test status
| Check | Result |
|---|---|
| `scripts/regress.sh --gl` | PASS: 44 chip-level runs (RTL and synthesized gates, incl. 2 hub demos: CPU asleep 98.98 %, C handler 54 cycles) + unit suite |
| Formal (`scripts/run_formal.sh`) | 16 of 16 tasks PASS; the longest takes about 2 min |
| VAD bench | 13-trace quick suite (the 129-trace suite was not repeated: the block's detection logic did not change) |
| Power (`scripts/power.sh`) | 0.63 / 0.63 / 1.15 mW against 1.2 / 1.6 / 2.4 (99.5 % of pins annotated) |
| Synthesis, STA | 104.9 kGE; clk_sys +6.78 ns; hold clean after repair |

## Phase 12 test status
| Check | Result |
|---|---|
| Trial layout (`run_backend.sh`, through global routing) | 0 setup and 0 hold violations; slow corner setup +0.80 ns on the system clock, +1.23 ns JTAG, +0.499 ns of 6 ns on the debug crossing; fast corner hold +0.04 ns |
| `scripts/regress.sh --gl` | PASS: 44 chip-level runs (RTL and synthesized gates; hub demo: CPU asleep 98.98 %, C handler 65 cycles) + unit suite |
| Signal engine | bit-exact on every IMU and PPG trace after the split; F1-F4 proofs pass |
| Formal (`scripts/run_formal.sh`) | 16 of 16 tasks PASS; the bus gate proof covers requests held in the register stage |
| VAD bench | 13-trace quick suite (block unchanged) |
| Power (`scripts/power.sh`) | 0.63 / 0.63 / 1.16 mW (99.6 % of pins annotated) |
| Not done here | GF180 build with these changes (Phase 14); full sign-off (Phase 13) |

## Phase 13 test status
All on the final GDS (`b35d9028...`) or the routed netlist behind it.

| Check | Result |
|---|---|
| Detailed routing (stages 04, 04a, 04h) | 0 violations |
| Antenna rule per manufacturing step | 0 nets above the limit (254 before the repair) |
| Setup / hold, extracted wires, 50 MHz | tt +3.80 / +0.108, ff +4.57 / +0.026, ss +0.53 / +0.228 ns; total negative slack 0 |
| Full DRC (33 of 33 tables) | 0 required-rule markers; 873 recommended `Pad.*R` (waived, pad ring) |
| LVS (fill and seal ring included) | netlists match, 0 errors |
| Layout comparison (`scripts/gds_diff.py`) | finishing added only fill and the seal ring |
| Static IR drop | 7.5 + 6.3 mV = 1.15 % at 40 mW |
| Routed-gate firmware (`scripts/sim_routed.sh`) | 18 of 18 PASS, incl. flash boot, failed boot and watchdog restart |
| Post-layout power (`scripts/power_routed.sh`) | 1.067 / 1.070 / 1.661 mW against 1.5 / 2.0 / 3.0 |
| `scripts/regress.sh --gl` after the boot ROM change | PASS |

## Phase 14 test status
Final run `g1`, GDS `123d0766...`.

| Check | Result |
|---|---|
| Routing, antenna (router) | PASS: 0 / 0 |
| Timing with extracted wires, 9 corners, 10 MHz | PASS: setup +2.85 ns (max_ss), hold +0.29 ns (min_ff) |
| Library limits, clock crossings, 3 corners | PASS: 0 slew, 0 load |
| KLayout antenna, density; KLayout/Magic layout comparison | PASS: 0 / 0 / 0 |
| Full KLayout DRC | PASS: 0 violations, 733 of 733 rules run |
| LVS (Netgen) | PASS: 79,009 instances, 78,095 nets, circuits match uniquely; library cells, SRAMs and pads are black boxes |
| Released GDS = checked layout + fill + seal ring | PASS (`gf180/gds_diff.py`) |
| wafer.space precheck (`f4fd988`, identical to the current one on 2026-12-28) | PASS: 0 violations, 733 of 733 rules; optional Magic check skipped |
| Firmware on the synthesized / routed gates (`gf180/sim_gate.sh`) | PASS 18/18 / PASS 18/18 |
| Power (`gf180/power.sh`, 97.8 % of pins annotated) | 5.73 / 5.75 / 7.53 mW |
| IHP | no RTL or IHP flow file changed except `scripts/sim_routed.sh` (shared test table), re-run on the v2.0 netlist: 18 of 18 PASS |
