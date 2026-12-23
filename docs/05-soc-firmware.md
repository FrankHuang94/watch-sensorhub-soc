# 05 — The whole chip at work: hub firmware, regression and CI

**Phase 5 of WSH-1.** Phases 2-4 built and verified each sensor-hub block on its
own. This phase runs them together, as a product would: firmware on the RISC-V
CPU configures everything, then sleeps while the hardware senses. We check that
the whole chip computes exactly what the Python models compute, measure how
much the CPU sleeps and how fast the chip reacts, and make all of it repeatable:
one regression script, and a continuous-integration (CI) job on GitHub.

## What we built

| Item | Size / result |
|---|---|
| `sw/wsh/hub.c` | the demo firmware, 3.8 KB: configuration, `wfi` sleep loop, interrupt handlers, host-wake policy, UART event log |
| `model/hub_scenario.py` | the 6 s scenario the testbench plays, and the golden-model results for it |
| `scripts/check_hub.py` | compares the firmware's UART report with the models; reports sleep and latencies |
| `rtl/test/wsh_tb_monitor.sv` | testbench monitor: CPU sleep cycles and per-event wake latency, independent of the firmware |
| `sw/test/test_wsh_reset.c`, `test_wsh_wdt.c` | reset values of all 90 readable registers; the watchdog end to end, including the chip reset |
| `scripts/regress.sh` | the SoC regression: 5 WSH firmware tests, the demo, 8 Croc tests, all unit tests |
| `.github/workflows/wsh-ci.yml` | CI: lint, unit tests, one SoC test; **< 10 min**, green |

A few terms:
- **`wfi` (wait for interrupt)**: a RISC-V instruction that stops the CPU until an interrupt arrives. The CPU uses almost no dynamic power while it waits.
- **Wake latency**: the time from a detector's event to the reaction: the HOST_WAKE pin, or the CPU running its handler.
- **Regression**: the full set of tests, re-run after every change to catch anything that broke ("regressed").
- **CI (continuous integration)**: GitHub runs a test set automatically on every push.

## The demo scenario

The testbench's device models play 6 seconds of synthetic sensor data from the
Phase 1 generators:
- **IMU:** walking, with one wrist raise at 4.3 s.
- **PPG:** a 72 BPM pulse.
- **Microphone:** pink noise with two speech bursts at 15 dB SNR.

The seeds are fixed and chosen so every detector fires within the 6 seconds.

Simulating 6 real seconds at 50 MHz would be 300 million clock cycles, about an
hour of simulation. So the whole scenario runs **6× faster**: every stream,
and the always-on timer that paces them, is scaled by the same factor. Six is
the fastest the I2S receiver allows. The models count samples, not seconds, so
equality doesn't depend on the factor. The sleep measurement gets *harder*: in
reality events are 6× further apart, so the CPU sleeps even more.

The firmware sets everything up and then does almost nothing:
- **Hardware does:** the always-on timer paces SPI reads of the IMU (50 Hz) and
  PPG (100 Hz); the signal engine counts steps, detects wrist raises and tracks
  heart rate; the VAD listens and records pre-roll.
- **HOST_WAKE (the pin to the application processor):** raised by hardware for
  wrist raise, speech onset, heart rate out of range, step goal and watchdog
  bark. No CPU involved.
- **The CPU wakes for:** each event (log it, re-arm the step goal) and once per
  scenario second (kick the watchdog, release HOST_WAKE, print a status line).

## Evidence against the acceptance criteria

| Criterion | Result | Evidence |
|---|---|---|
| End-to-end results in SoC sim equal the golden models exactly | **PASS** | `scripts/check_hub.py` on `scripts/regress.sh` output: all 9 events (2 step goals, 1 wrist raise, 1 PPG lock, 3 HR alerts, 2 speech onsets) with their sample indices, and 12 final values (steps, wrist raises, walking, IMU filter output, beats, BPM, lock, onsets, noise floor, frame energy, VAD state). 300 IMU + 600 PPG + 97,710 audio samples |
| CPU asleep ≥ 90 % of simulated time (measured) | **PASS** | **99.12 %** of 50.0 M cycles (testbench monitor, CVE2 `core_busy_o` low) |
| Wake latencies documented | **PASS** | table below; HOST_WAKE 2 cycles (spec R13: ≤ 2) |
| CI green | **PASS** | `wsh-ci` on GitHub, 7 min 50 s (toolchain 43 s, unit tests 5 min 15 s, SoC test 44 s); Croc's own `simulation` job green again too |
| Regression covers reset values, each peripheral, steps/BPM/VAD wake, wake latency, watchdog | **PASS** | `scripts/regress.sh`: reset, periph, se, vad, watchdog, hub, 8 Croc tests, unit tests |

### Wake latency, measured

Clock cycles after the detector's one-cycle event pulse, from the testbench
monitor (identical for every event in the demo):

| Step | Cycles | at 50 MHz | What happens |
|---|---|---|---|
| HOST_WAKE pin | **2** | 40 ns | the pinmux latches the event, then registers the pin (no CPU) |
| interrupt line | 1 | 20 ns | the block's IRQ_STATUS bit is set |
| core leaves `wfi` | 1 | 20 ns | CVE2 restarts fetching |
| first instruction of the C handler | **54** | 1.1 µs | trap into the boot ROM, which saves 18 registers and calls `croc_interrupt_handler` |

So the application processor learns of an event in 40 ns. The hub's own CPU
needs about a microsecond to start reacting. That is negligible next to the
detectors' own latency (a speech onset is detected 36-49 ms after it starts,
median).

## What the regression checks

- **Reset values:** every readable register right after power-on, against a
  table generated from `docs/regmap.yml`. Found two documentation bugs (below).
- **Each peripheral:** the Phase 2-4 firmware tests (`test_wsh_periph`,
  `test_wsh_se`, `test_wsh_vad`).
- **Watchdog:**
  - kicked, it stays quiet for 600 ticks;
  - unkicked, it barks at exactly tick 100, with an interrupt and a HOST_WAKE event;
  - then it bites, resetting the whole chip. The program restarts from SRAM and finds the hub back in its reset state.
    *(Correction, Phase 8: in the test it is the testbench that wakes the boot ROM after the reset, as a JTAG host would. On a real chip the core waits in the boot ROM until a host raises that interrupt; see `docs/08-tapeout-readiness.md`, gap G3.)*
- **End to end:** the demo (above).
- **Croc:** Croc's own 8 firmware tests still pass with the hub attached.
- **Unit:** register-map freshness, model tests, lint, all cocotb benches (full trace suites), formal proofs.

`scripts/regress.sh` runs everything in about 18 minutes on the 4-CPU VM. CI
runs a 10-minute subset: the cocotb benches use their quick trace sets, and
one SoC test.

## What broke and how we fixed it

1. **Gigabytes of waveforms.** Croc's testbench records every signal change to
   a file by default: 6 GB for 80 ms of simulation, so the 6 s demo would have
   filled the disk. A `+nowave` switch turns it off, which also made the
   simulation 2.3× faster.
2. **Housekeeping that never came back.** The first demo run rearmed the timer
   compare to the moment that had just passed, so no further ticks came. The
   watchdog, no longer kicked, barked at 2.5 s and reset the chip at 4 s. A
   bug, but also a free watchdog test.
3. **No `%s` in the boot `printf`.** Event names came out as numbers; each
   event now has its own format string.
4. **The I2S clock floor.** The receiver silently clamps the bit-clock divider
   to at least 3. So the first demo ran audio 6× fast while the timer ran 8×,
   and 25 % fewer audio samples were processed than planned. The model check
   still passed, because it uses the sample count the hardware reports. The
   time base is now 6× everywhere, and the register map documents the clamp.
5. **Documentation bugs found by the reset test.** Two debug threshold
   registers read their minimum threshold after reset, not 0. The hardware is
   right; the register map changed.
6. **A watchdog test that the UART outran.** At 115,200 baud one printed line
   takes ~90,000 cycles, longer than the test's first bite timeout, so the chip
   reset in mid-sentence and nothing appeared. The test now uses timeouts sized
   for printing, and prints nothing while a timeout can expire.
7. **CI is not the VM.** On GitHub, the plain Ubuntu container lacked libraries
   that yosys, openroad and klayout need, and the `click` package sby needs.
   The VM image happened to have them. The setup script now installs every
   library the tool binaries load (from `ldd`, mapped to packages), so CI and
   VM get the same toolchain from the same script. Later one run failed
   because Docker Hub refused every download (HTTP 400), and this VM saw
   "429 Too Many Requests": anonymous downloads are rate-limited per IP
   address, which CI runners share. Downloads are now retried with backoff and
   CI caches the tools between runs.
8. **Croc's own CI had been red since Phase 2.** Its simulation job expected
   the original core string (`RV32CIU`) and SRAM size. Both changed on purpose
   (decisions D1, D2), so the expected lines were updated. It also needed the
   new tests to fit its 120 s limit (`+nowave`) and to work without a special
   switch after a watchdog reset. Croc's *backend* job still fails: its
   floorplan names the old 512-word SRAM macro. That is physical-design work
   for Phases 6-7.

## Questions an engineering leader would ask

**Q: Does the chip work as a system, not just block by block?**
Yes, in simulation. The firmware runs on the real RISC-V core and drives the
real buses. The result agrees with the models: every event lands on the same
sample, and every final value matches. The remaining system risk is in the
physical chip (timing, power), which Phases 6-8 address.

**Q: Why trust a 99 % sleep figure?**
It is measured by the testbench from the core's own busy signal, not reported
by the firmware. And the 6× compression makes events 6× more frequent than in
reality, so the true figure is higher. What it doesn't capture: the clock tree
keeps toggling while the core sleeps. That's a power question (Phase 6), not a
duty-cycle one.

**Q: What happens if the firmware hangs?**
The watchdog. The test shows the full chain: no kick → interrupt and HOST_WAKE
(the AP is told) → full chip reset → firmware restarts. The reset clears the
hub but not SRAM, so firmware could log why it restarted.

**Q: How do we know CI and the VM test the same thing?**
Both install the toolchain with the same script, pinned to the same tool builds
(SHA-256 digests). CI runs a 10-minute subset for every push; the full
regression runs before each phase's pull request.

**Q: What's left for the owner to decide?**
ADR 0009 item 3, the host-wake policy: HOST_WAKE is released after up to 1 s
instead of on an AP acknowledge, because the AP link is out of scope. And item 6:
quick suites in CI, full suites only in the regression.
