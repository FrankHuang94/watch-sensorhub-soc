# 02 — Peripheral RTL: getting sensor data into the chip

**Phase 2 of WSH-1.** Phase 1 decided what the chip computes. This phase builds
the hardware that *moves data*: it talks to the accelerometer and heart-rate
front end over SPI, listens to a microphone over I2S, paces everything with an
always-on timer, gates clocks, and routes signals to pins. None of it does
signal processing yet (that's Phases 3-4), but after this phase real sample
streams arrive inside the chip without the CPU touching them.

## What we built

| Block | Job | Lines of RTL |
|---|---|---|
| `wsh_obi_reg` | Adapter: Croc's bus (OBI) → a simple register port | 67 |
| `wsh_clkctl` | Per-block clock gates, soft resets, chip ID | 71 |
| `wsh_pinmux` | Lets WSH functions take over GPIO pads; drives HOST_WAKE in hardware | 123 |
| `wsh_aon_timer` | 1 kHz base tick, two sample ticks, compare IRQ, watchdog | 173 |
| `wsh_spi_host` | SPI controller with two **auto-sample** channels | 366 |
| `wsh_i2s_rx` | I2S microphone receiver and FIFO | 174 |
| SoC integration | `user_domain.sv`, `croc_soc.sv`, address map, 6 IRQ lines, 16 KiB SRAM, RV32IMC | |
| Verification | 5 cocotb benches (18 tests) with Python device models; SV device models in the SoC testbench; firmware HAL; SoC test `test_wsh_periph` | |

Definitions, once:
- **RTL** (register-transfer level): the SystemVerilog description of the hardware.
- **OBI** (Open Bus Interface): the bus Croc's CPU uses to reach memory and peripherals.
- **SPI**: a 4-wire serial bus. The chip drives a clock (SCK), sends on MOSI,
  receives on MISO, and selects one device with a chip-select line (CS).
- **I2S**: a 3-wire audio bus. We drive the bit clock (SCK) and a word-select
  (WS: left/right channel), and the microphone sends bits on SD.
- **FIFO** (first-in, first-out): a small queue between two parties working at
  different times.
- **cocotb**: a Python framework that drives a simulated hardware block, so
  tests can be written in Python.

## The key idea: auto-sampling

A naive design wakes the CPU 150 times a second (50 Hz IMU + 100 Hz PPG) to
read the sensors. Instead, the always-on timer emits a pulse (`tick0` at
50 Hz, `tick1` at 100 Hz), and on each pulse the SPI controller replays a
stored read on its own: select the device, send one command byte (e.g. "read
from register 0x28"), clock in 6 bytes, assemble x/y/z, hand the sample to
the signal engine, deselect. The CPU can sleep through all of it. It's
programmable (command byte, byte count, byte order), so a different sensor
needs new register values, not new hardware.

The I2S receiver does the same for audio: it generates the clocks and pushes
every 16-bit sample straight to where the voice detector will sit (Phase 4),
plus a FIFO the CPU can read.

## Evidence

| Acceptance (brief) | Result | Evidence |
|---|---|---|
| Lint clean | PASS | `scripts/lint_wsh.sh`: Verilator `-Wall`, every block alone and the SoC integration; 4 waivers, each justified in `rtl/wsh/wsh_lint.vlt` |
| Unit tests pass | PASS | `python3 -m pytest tb/cocotb`: 5 benches, 18 tests (clkctl 3, pinmux 3, aon_timer 4, spi_host 5, i2s_rx 3) |
| SoC firmware test reads IMU and PPG IDs and samples, captures I2S audio | PASS | `test_wsh_periph`: IDs 0x6C/0x25 in SPI modes 0 and 3; 15 IMU and 30 PPG auto-samples, each equal to the trace value the device model streamed; 16 I2S samples equal to the audio trace |
| Croc's original tests still pass | PASS | 7/7 applicable (`test_idma` needs the iDMA build, as in Phase 0); helloworld PASS |
| Synthesis still runs | PASS | 285 s; 73.7 kGE std cells (Phase 0: 57.5) |

The device models are the trick that makes the SoC test meaningful. Simulated
sensors sit on the chip's pins and stream the *Phase 1 synthetic traces*
(`model/export_traces.py` writes the same samples to the models' data files and
to a C header). The firmware can then check every auto-sampled value against
the number the "sensor" actually sent.

## Tradeoffs, with numbers

**Area.** Synthesis puts all five Phase 2 blocks plus the bus demultiplexer at
**12.7 kGE**, under the ~17 kGE their share of the Phase 1 budget allowed. The
other changes this phase brought in: the CPU's multiply/divide unit
(ADR 0005) measured **+3.4 kGE**, and 16 KiB of SRAM (ADR 0002) **0.528 mm²**,
up from 0.159 mm². Standard-cell logic is now 73.7 kGE against 57.5 kGE for
plain Croc.

**Firmware size.** Switching the compiler to RV32IMC (compressed
instructions) shrank `helloworld` from 2,272 to 1,622 bytes (−29 %), which
matters with an 8 KiB code bank.

**Clock gating granularity (ADR 0006).** We gate whole blocks, but keep the
bus adapter on the free-running clock. A read from a sleeping block returns
its frozen registers instead of hanging the CPU. Writes to a sleeping block are
ignored, so firmware must enable a clock before configuring the block.
Splitting each block into an always-on register file and a gated datapath
would save more power at roughly twice the design complexity. Phase 6 will tell
us if it's worth it.

**Pin synchronizers cost speed.** Inputs from pins pass through two flip-flops
(a synchronizer, which prevents metastability: an undefined in-between voltage
when a signal changes right at a clock edge). So the SPI controller samples
MISO 2 cycles after its own clock edge, and each SCK half-period must be at
least 3 system clocks. SPI therefore tops out at clk/6 = 8.3 MHz at 50 MHz,
comfortably above the 5 MHz default.

**Bus timing budget.** A 7-byte IMU read takes ~1.6 µs at 5 MHz. At 50/100 Hz
that is under 0.02 % of the time, so the auto-sampler is idle 99.98 % of the
time and manual CPU transfers rarely wait.

## What broke and how we fixed it

1. **A missing cycle in the SPI receiver.** Self-review before simulating: the
   last MISO bit of a byte arrives one cycle *after* a minimum-length half
   period ends, because of the 2-cycle synchronizer. Minimum half period raised
   from 2+1 to 3+1 cycles.
2. **Tests that were wrong, not the hardware.** Twice the SPI bench "failed"
   because the *test* violated the timing it was checking. Once it fired a
   second tick while the first was pending, and once it spaced ticks closer than
   one IMU+PPG read pair (~700 cycles). Both times the hardware correctly
   reported an overrun. Lesson: when a test fails, check the test's
   assumptions before "fixing" the design.
3. **The SoC test then hit the same timing in firmware.** PPG ticks every 500
   cycles with a 670-cycle read pair produced a genuine overrun flag. Respacing
   the ticks fixed it, and the flag proved itself useful.
4. **Croc's tiny `printf` only knows `%x`.** It doesn't do decimal or strings
   (it saves code space). Messages were rewritten.
5. **The slow UART changed the test.** Printing one line (~3.5 ms at
   115200 baud) let the auto-sampler run 70 samples ahead, past the 64-entry
   trace. The device models wrap around; the check now does too.
6. **Lint gotchas.** A Verilator config-file comment that starts with the word
   "Verilator" is parsed as a command. File patterns like `*/rtl/...` didn't
   match relative paths. Both fixed in `wsh_lint.vlt`.
7. **A false pass guard.** The cocotb runner doesn't fail pytest on its own
   when a test fails. `wshtb.run()` now reads the results file, and a
   deliberately broken assertion proved the guard works.

## How to reproduce

```bash
scripts/run_unit_tests.sh                       # regmap/trace checks, model tests, lint, cocotb
cd sw && make && cd ../verilator && ./run_verilator.sh --build --run ../sw/bin/test/test_wsh_periph.hex
bash .github/scripts/run_tests.sh --sim obj_dir_rtl/Vtb_croc_soc   # Croc's tests (from verilator/)
cd yosys && ./run_synthesis.sh --synth && ../scripts/metrics.py synth
```

## Questions an engineering leader would ask

**Q: How do we know the SPI controller works with a real sensor, not just our model?**
We don't yet. The model implements the generic SPI protocol most sensors use
(read bit + address, auto-increment, modes 0/3), and the controller is
programmable. The risk is in details such as a chip's specific command format,
setup times and voltage levels. Those are checked against datasheets in the
Phase 8 bring-up plan and on the board. Board bring-up is where such mismatches
usually show up, which is why the auto-sampler is register-programmable rather
than hard-wired.

**Q: What did this phase cost in area?**
12.7 kGE for the peripherals, plus 3.4 kGE for the CPU multiplier. Logic is
now 73.7 kGE against Croc's 57.5, still in budget (Phase 1 projected ~110 kGE
when Phases 3-4 land).

**Q: Did we break anything in Croc?**
Croc's 7 applicable tests and helloworld pass after the changes we made to
shared files: SRAM size, CPU configuration, GPIO path through the pinmux,
interrupt count, and reset logic. The iDMA test needs a build variant we chose
not to use (ADR 0004).

**Q: What's the riskiest change?**
Routing all GPIO outputs through the new pinmux and the new watchdog-reset
logic, because both touch every pin and every reset. Both are covered: the GPIO
test passes through the pinmux, and the watchdog bark/bite is tested in cocotb.
Bite-to-SoC-reset isn't yet exercised end to end in the SoC sim (Phase 5
regression item).

**Q: Which decisions should the owner review?**
ADR 0006 (bus adapter, clock-gating granularity, pin plan mechanics, watchdog
reset, abstract sensor models), plus ADRs 0002/0005 from Phase 1, now
implemented.
