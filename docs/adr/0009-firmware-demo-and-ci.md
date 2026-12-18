# ADR 0009: Hub firmware demo, end-to-end checking, and CI

- Status: accepted (Phase 5, 2026-12-18). **Owner review requested** for items 3 and 6.

## Context

Phase 5 runs the whole chip with real firmware: `sw/wsh/hub.c` configures the
sensors, engines and VAD, sleeps in `wfi`, and handles events. Acceptance needs
end-to-end results equal to the golden models, the CPU asleep ≥ 90 % of the
time (measured), documented wake latencies, and green CI. Several choices were
not fixed by the spec.

## Decisions

1. **Time compression: 6×, the same for every stream.** Simulating 6 s of
   scenario in real time at 50 MHz would be 300 M cycles (~1 hour of Verilator).
   The I2S receiver's fastest bit clock gives 512 cycles per audio sample
   instead of 3,072, so everything is scaled by 6: AON base tick 8,333 cycles
   (prescaler 8,332, 0.004 % slow) = 1 ms of scenario time, IMU every 20 ticks,
   PPG every 10. Ratios between streams stay physical, so the CPU's duty cycle is
   *over*-stated, not under: real events are 6× further apart. The models count
   samples, not time, so the results don't depend on the factor.
2. **End-to-end equality is checked outside the chip.** The firmware and its
   data must fit in 8 KiB (SRAM bank 0), so it cannot carry expected-result
   tables for 6 s of sensor data. It reports what a product would report over
   UART: each event with its sample index, and the final register values.
   `scripts/check_hub.py` runs the golden models on exactly the samples the
   hardware processed and requires every value to match.
3. **Host-wake policy.** Wrist raise, VAD onset, HR out of range, step goal and
   watchdog bark assert HOST_WAKE in hardware (2 cycles, no CPU). The CPU
   releases HOST_WAKE at its next 1 s housekeeping tick, a stand-in for the
   application processor's (AP's) acknowledge. So HOST_WAKE stays high for up
   to 1 s, and events in that time add no new edge (the AP reads
   `WAKE_STATUS` to see all of them). *Open:* a real AP link (acknowledge
   register over SPI/I2C) is out of scope (spec §12).
4. **Sleep is measured by the testbench, not by the firmware.**
   `rtl/test/wsh_tb_monitor.sv` counts cycles in which CVE2's `core_busy_o`
   is low, inside a window the firmware marks on gpio0. The same monitor times
   each event to the HOST_WAKE pad, the interrupt line, the core waking and the
   first instruction of the C handler (gpio1).
5. **Testbench additions (Croc's `tb_croc_soc.sv`, test code only).**
   - `+nowave`: Croc dumps a VCD by default, 6 GB per 80 ms of simulation.
   - Run-time trace files for the device models (`+imu_file=`, `+imu_n=`, …).
   - The monitor (item 4).
   - Watchdog resets: a bite resets the whole SoC, the debug module
     included, so JTAG can no longer restart the program or poll for its end.
     After a bite the testbench raises the boot ROM's wake-up interrupt itself,
     reads CORESTATUS and reports in the JTAG host's words, so Croc's own test
     runner also handles `test_wsh_wdt` (it now passes `+nowave` too).
6. **CI scope.** GitHub Actions runs in a plain `ubuntu:24.04` container as
   root (like the cloud VM) and installs the toolchain with
   `scripts/setup_cloud.sh --tools`. It runs the register-map and trace
   freshness checks, model tests, lint, every cocotb bench on its quick trace
   subset, all formal proofs, and one SoC firmware test (`test_wsh_vad`).
   Measured: 7.8-9.7 min. It runs once per push (a pull request shows that
   run). Docker Hub fetches are retried with backoff and the tool layers are
   cached between runs (key: the setup script, i.e. the pinned digests): one
   early run failed when Docker Hub answered every download with HTTP 400. The
   full trace suites, the 6 s hub demo and Croc's
   tests run in `scripts/regress.sh` on the development VM (~18 min).
   *Alternative:* the full suites in a nightly CI job; easy to add later.
7. **Register-map corrections found by the new reset test.** `SE_IMU_DBG_THR`
   and `SE_PPG_DBG_THR` read THR_MIN (410, 16) after reset, not 0 as
   documented, because the threshold is max(envelope fraction, THR_MIN). The
   hardware is right, so the documentation changed. `I2S_CTRL.SCK_DIV` values
   below 3 act as 3; that is now documented.
