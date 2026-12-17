# WSH-1 Wearable Sensor-Hub SoC: Project Brief and Master Plan

> Read `docs/STATUS.md` first, then only the section for the current phase.
> Acceptance criteria are the definition of done. Don't start the next phase in the same session.

## 1. Product concept

**Problem.** In a smartwatch, the main application processor (AP) and its radio draw a lot of power when
awake. Most of the day the watch only needs to: count steps, track heart rate, notice a wrist raise,
and listen for the user starting to speak. Waking the AP for each of those drains the battery.

**Solution.** WSH-1 is a small always-on companion chip with a RISC-V CPU and dedicated low-power
hardware. It:
1. Reads a 3-axis accelerometer (IMU) and a PPG heart-rate front end over SPI, **without CPU
   involvement** (hardware auto-sampling paced by an always-on timer).
2. Runs a hardware **signal engine** that filters both sensor streams, counts steps, and detects
   heartbeats (beat-to-beat interval, which gives BPM).
3. Receives a digital microphone stream over **I2S** and runs a hardware **voice-activity detector
   (VAD)** that flags speech onset, so the AP can wake and run a full wake-word model.
4. Raises a **host-wake** pin to the AP on wrist-raise, voice activity, or programmable conditions
   (e.g. HR out of range).
5. Lets its own **CVE2 RISC-V core** sleep (`wfi`) between events and wake only on interrupts.
6. Reports step count, heart rate and events over UART/registers. A proper SPI-target or I2C link to
   the AP is documented as future work.

**Scope honesty.** This is a learning chip. Out of scope, and listed as gaps in Phase 9: a separate
32 kHz always-on power/clock domain, real power gating, on-chip analog/ADC/PDM decimation, BLE, PMIC,
DFT/scan, foundry-grade multi-corner sign-off, and a neural-network wake-word engine.

## 2. Starting point (Croc, verify each in Phase 0)
- **CPU: CVE2** (RV32I/E + M/C, 2-stage, from lowRISC Ibex). OBI interconnect. SRAM at `0x1000_0000`
  (default 2 banks × 512 words = 4 KiB). Debug module (JTAG), bootrom, CLINT, SoC control, UART, GPIO,
  timer, optional iDMA.
- User-domain address window `0x2000_0000`–`0x8000_0000` (user ROM at `0x2000_0000`). All WSH blocks go here.
- Flow scripts: `yosys/run_synthesis.sh`, `openroad/run_backend.sh`, `klayout/run_finishing.sh`,
  `klayout/run_drc.sh`, `verilator/run_verilator.sh`, `sw/` Makefile. Every `run_` script has `--help`.
  The reference environment is IIC-OSIC-TOOLS 2025.12; we install equivalent tools natively.
- Silicon-proven reference: MLEM (Croc) in IHP 130 nm, 2.24 × 2.24 mm, ~350 kGE, 80 MHz.

## 3. Target architecture

| Block | Function | Key parameters (finalize in Phase 1) |
|---|---|---|
| CVE2 core (Croc) | Control, configuration, event handling, reporting | RV32IMC, unchanged |
| `wsh_spi_host` | SPI controller: CS0 = IMU, CS1 = PPG front end | Mode 0/3, divider, 8-deep FIFOs, IRQ; **auto-sample**: on a timer tick, run a stored per-channel read sequence and push samples to the signal engine |
| `wsh_aon_timer` | Wake timer, sample ticks, watchdog | Prescaler from the system clock (note that real chips use a 32.768 kHz RTC domain), 2+ tick outputs, compare IRQ, watchdog |
| `wsh_signal_engine` | Steps + wrist-raise (IMU), beats (PPG) | Shared fixed-point datapath with per-channel context (ADR: shared vs separate). IMU: magnitude without sqrt, DC removal, FIR low-pass (≤ 8 taps), adaptive-threshold peak detector + refractory → 32-bit step count; wrist-raise detector. PPG: DC removal, band-pass ~0.5–4 Hz, beat detector → inter-beat interval register and BPM averaging; HR-range IRQ |
| `wsh_i2s_rx` | Microphone input | I2S controller (SoC drives SCK/WS), 16 kHz, 16-bit mono, FIFO |
| `wsh_vad` | Voice-activity detector | Frame energy (sum of squares over ~16 ms), adaptive noise floor, threshold + hangover → VAD IRQ / host wake; optional pre-roll ring buffer to SRAM via Croc's iDMA (decide in Phase 1) |
| `wsh_clkctl` | Per-block clock enables | Clock gates from the tech-cells library Croc already uses |
| `wsh_pinmux` | Map SPI (5), I2S (3), host-wake (1) to pads | Prefer reusing GPIO pads; change the padframe only with an ADR |

Memory: raise SRAM to **≥ 16 KiB** if the IHP SRAM macros and area allow (audio pre-roll needs space).
Decide in Phase 1 with numbers. Clock target: **50 MHz**, positive setup/hold slack at the flow's corners;
also report the max frequency reached. Area: set a gate budget in Phase 1 from Phase 0's measured
utilization. Keep Croc's die size if possible; otherwise record the die-size change in an ADR.

## 4. Repository layout (added on top of Croc)
```
rtl/wsh/            new RTL                 model/      golden models + synthetic data generators
tb/cocotb/<block>/  unit tests              formal/     SymbiYosys properties
sw/wsh/, sw/include firmware, HAL, regs     scripts/    setup_cloud.sh, metrics.py, regress.sh
docs/               phase docs, regmap.md, adr/, STATUS.md, PROJECT_BRIEF.md
.github/workflows/  CI                      .claude/settings.json  SessionStart hook
```

## 5. Phases, tasks, acceptance criteria

### Phase 0: Cloud toolchain and baseline (1 session)
Tasks:
- Write `scripts/setup_cloud.sh` (idempotent, `--check` mode, parallel downloads, aim < 5 min, prints
  versions and disk use). Install natively: Yosys + yosys-slang (or the SystemVerilog front end Croc
  needs), Verilator, SymbiYosys, Icarus (optional), OpenROAD (prebuilt for Ubuntu 24.04), KLayout,
  RISC-V GCC (rv32), Bender, Python + cocotb + numpy + scipy, the IHP open PDK at the version Croc
  expects, and anything Croc's scripts call (read them, don't guess). Prefer official prebuilt
  binaries (OSS CAD Suite, release .debs) over source builds. Keep the total under ~12 GB.
- Add a `.claude/settings.json` SessionStart hook that runs `scripts/setup_cloud.sh --check || scripts/setup_cloud.sh`.
- Build `sw` helloworld, run the Verilator sim, then synthesis, backend, finishing and `run_drc.sh --minimal`
  on **unmodified** Croc. Use the long-job pattern from CLAUDE.md.
- Write `scripts/metrics.py`, `.gitignore`, `docs/STATUS.md`, `docs/adr/0001-toolchain.md` (versions vs
  2025.12 reference), and `docs/00-flow-walkthrough.md` (each flow stage explained with our numbers).
Acceptance: helloworld prints over UART in sim; GDS produced; DRC-minimal result recorded; baseline
metrics in STATUS.md (area, utilization, WNS/TNS, runtimes, peak RAM, disk); `setup_cloud.sh --check`
passes on a fresh shell. Tell the owner in the summary to paste `scripts/setup_cloud.sh` into the cloud
environment's setup script.

### Phase 1: Specification and golden models (1–2 sessions)
Tasks: `docs/01-spec.md`: use cases, requirements table (sample rates, wake latency, step / beat /
VAD accuracy targets vs ground truth), block diagram (Mermaid), memory map, interrupt map, pin plan,
clock/reset/gating plan, area and power budgets, SRAM decision, algorithm choices with fixed-point
formats (Q-notation) justified. `docs/regmap.md`. Python bit-exact golden models: `model/activity.py`,
`model/ppg.py`, `model/vad.py`. Synthetic data generators: gait (walk 1.6–2.2 Hz, run ~2.8 Hz,
sitting/noise, arm swing without steps, wrist raise), PPG (50–180 BPM with motion artifacts and
baseline wander), audio (silence, noise at several SNRs, speech-like bursts: synthesized voiced
segments, no downloaded datasets). `docs/verification-plan.md`.
Acceptance: steps within ±3% of ground truth on walk/run, < 5 false steps/min at rest; BPM within
±5 BPM on clean PPG traces (document artifact behavior); VAD ≥ 95% onset detection at ≥ 10 dB SNR with
< 1 false trigger/min on noise; regmap complete; ADRs for SRAM size, shared-vs-separate engine, and
iDMA pre-roll.

### Phase 2: Peripheral RTL (1–2 sessions)
Tasks: `wsh_spi_host` (two-channel auto-sample), `wsh_aon_timer`, `wsh_i2s_rx`, `wsh_clkctl`,
`wsh_pinmux`; OBI register interfaces; user-domain integration; Bender and file lists; behavioral
simulation models for the IMU (SPI), PPG front end (SPI) and I2S microphone that stream the Phase 1
synthetic traces; cocotb unit tests per block; firmware HAL + `wsh_regs.h`.
Acceptance: lint clean; unit tests pass; a SoC sim firmware test reads IMU and PPG IDs and samples and
captures I2S audio; Croc's original tests still pass; synthesis still runs.

### Phase 3: Signal engine: steps, wrist-raise, heart rate (1–2 sessions)
Tasks: RTL per spec; cocotb tests driving golden-model vectors **bit-exactly** at every intermediate
stage; random + directed tests (saturation, FIFO full, channel interleaving, coefficient change
mid-stream, back-to-back IRQs); SymbiYosys properties (OBI protocol, FIFO safety, counters monotonic
unless cleared, channel contexts never mix).
Acceptance: bit-exact on all traces; formal proofs pass (state the bound); ≥ 90% line coverage on the block.

### Phase 4: Audio front end: VAD (1 session)
Tasks: `wsh_vad` RTL; pre-roll path if chosen; bit-exact cocotb tests vs `model/vad.py`; formal for
FIFO / ring-buffer pointers.
Acceptance: bit-exact; VAD accuracy targets met in simulation; ≥ 90% line coverage.

### Phase 5: SoC integration, firmware, CI (1–2 sessions)
Tasks: firmware demo `sw/wsh/hub.c`: configure sensors, auto-sample, engines, VAD; `wfi` sleep; IRQ
handlers; host-wake policy; UART reports. `scripts/regress.sh` (reset values, each peripheral, end-to-end
steps, BPM, VAD wake, wake latency, watchdog). GitHub Actions CI: lint + unit tests + one short SoC test,
≤ 20 min, installing tools with the same setup script.
Acceptance: end-to-end results in SoC sim equal the golden models exactly; CPU asleep ≥ 90% of
simulated time in the demo (measured); wake latencies documented; CI green.

### Phase 6: Synthesis and timing closure (1 session)
Tasks: synthesis; area by hierarchy (Croc base vs each WSH block vs SRAM); SDC review (clocks, generated
SPI/I2S clocks, IO delays, false/multicycle paths justified); close timing at 50 MHz; power estimate for
three scenarios (all idle + gated, IMU+PPG sampling, audio VAD active), using simulation activity if
practical, otherwise default toggle rates, and say which.
Acceptance: positive setup/hold slack post-synthesis; area within budget or ADR; `docs/06-synthesis-timing.md`.

### Phase 7: Physical design, IHP 130 nm (1–2 sessions)
Tasks: floorplan (die/core, SRAM macros, pins), placement, CTS, routing, fill, sealring using Croc's
scripts; iterate density for timing and congestion; `run_drc.sh --full`; LVS if a deck exists for this
PDK (verify; if not, document the gap and the nearest substitute check); gate-level simulation of the
routed netlist running the step + VAD test (`run_verilator.sh --build-netlist --run-netlist`); layout
images (KLayout batch screenshots).
Acceptance: routed; setup + hold met post-route; full DRC clean or each waiver justified; gate-level
test passes; images in docs.

### Phase 8: Sign-off and tape-out package (1 session)
Tasks: `docs/08-tapeout-readiness.md` industry-style checklist (functional, timing, physical, power,
IO/ESD, DFT, packaging, bring-up), each item done / not done / out of scope with evidence; pinout and
bonding table; bring-up plan; final metrics vs Croc baseline; "what a real tape-out would still require".
Tag `v1.0-ihp-tapeout-ready` and create a GitHub Release with gzipped GDS, netlist, SDC, key reports.
Rewrite README as a landing page (diagram, results table, how to reproduce, doc index).
Acceptance: release published; checklist complete; README done.

### Phase 9: GF180 port for wafer.space (1–2 sessions)
Tasks: port to `gf180mcuD` with LibreLane (or OpenROAD scripts adapted from Croc); GF180 SRAM macros;
padframe and slot size per wafer.space's current run (quarter slot ~4.9 mm² if it fits, otherwise the
next size); DRC/LVS/antenna; gate-level test; compare area, timing, power and density vs IHP. Tag
`v1.1-gf180-tapeout-ready` with a release.
Acceptance: DRC-clean GF180 GDS sized for a named wafer.space slot; `docs/09-gf180-port.md`.

## 6. Session budget guidance
Expected ~13–17 sessions. After each session the owner checks usage. If a session runs heavy, the next
one lowers effort for routine work (lint fixes, file lists, docs) and keeps high effort for architecture,
bit-exact verification debugging, and timing/DRC closure.
