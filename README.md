# WSH-1: an open-source wearable sensor-hub chip

WSH-1 is the small always-on chip that sits beside a smartwatch's main processor. It counts steps, detects a wrist
raise, measures heart rate and listens for speech **in hardware**, while its own RISC-V CPU sleeps 99 % of the time and
the big processor stays off until something worth waking for happens.

It goes from a written specification to a finished chip layout with **open tools only**, on IHP's open 130 nm process, built on
[Croc](https://github.com/pulp-platform/croc), the teaching SoC from ETH Zurich and the University of Bologna.
The repository is also a record of learning chip design: every phase has a plain-language write-up.

![WSH-1 layout](docs/img/layout_v2_chip.png)

*The 2 × 2 mm layout (v2.0): pads around the edge, two SRAM banks on the left, logic between and beside them.*

> **Status: laid out and checked, not fabricated.** The second version (v2.0) starts by itself from a flash chip, meets its power
> targets and reaches 50 MHz even on slow, hot parts. The first (v1.0) did none of the three. There is no production test yet; the
> [readiness checklist](docs/08-tapeout-readiness.md) lists every gap.

**Download the chip** (GDS, netlist, constraints, reports): `v2.0-ihp-tapeout-ready` on the
[releases page](https://github.com/FrankHuang94/watch-sensorhub-soc/releases), once published ([release notes](docs/release-notes-v2.0.md);
[v2.1 for GF180](docs/release-notes-v2.1.md); first versions: [v1.0](docs/release-notes-v1.0.md), [v1.1 for GF180](docs/release-notes-v1.1.md)).

## How it works

```mermaid
flowchart LR
  IMU[Accelerometer] -- SPI --> SPI[SPI host<br/>auto-sampling]
  PPG[Heart-rate sensor] -- SPI --> SPI
  MIC[Microphone] -- I2S --> I2S[I2S receiver]
  subgraph WSH-1
    AON[Timer + watchdog] -- paces --> SPI
    SPI --> SE[Signal engine<br/>steps, wrist raise, heart rate]
    I2S --> VAD[Voice detector<br/>+ audio pre-roll]
    VAD -- last 512 ms --> SRAM[(16 KiB SRAM)]
    CPU[CVE2 RISC-V CPU<br/>asleep 99 %] --- SRAM
    SE -- interrupt --> CPU
    VAD -- interrupt --> CPU
  end
  SE -- wake pin --> AP[Watch processor]
  VAD -- wake pin --> AP
```

## Results

| | Measured | Target | |
|---|---|---|---|
| Step count error, walking and running | −0.42 to 0 % | ± 3 % | ✅ |
| Heart rate within 5 BPM (clean signal) | 100 % of readings | 95 % | ✅ |
| Speech detected at ≥ 10 dB signal-to-noise | ≥ 98.5 %, 0 false triggers in 241 min of noise | 95 %, < 1 per min | ✅ |
| Hardware versus Python model | bit-exact on every test trace | bit-exact | ✅ |
| CPU asleep in the 6-second demo | 98.98 % | ≥ 90 % | ✅ |
| Event to wake pin | 2 clock cycles (40 ns) | ≤ 2 | ✅ |
| Sensor-hub logic / whole chip | 49.3 / 112.3 kGE | ≤ 60 kGE for the hub | ✅ |
| Clock after layout, slow / typical corner | 50 MHz, +0.53 / +3.80 ns to spare (v1.0: about 31 / 50 MHz) | 50 MHz | ✅ |
| Start-up from a flash chip, without a debugger | 29.7 ms for the demo (v1.0: not possible) | ≤ 50 ms | ✅ |
| Design rules (full deck) / layout versus schematic | 0 required-rule violations / match | clean | ✅ |
| Power after layout: idle / sensing / listening | 1.07 / 1.07 / 1.66 mW (v1.0: 5.97 / 8.09 / 9.25) | 1.5 / 2.0 / 3.0 mW | ✅ |

Accuracy is measured on synthetic motion, pulse and audio signals, not on people. (kGE = thousand 2-input NAND gates of area.)

### The same chip on a second process

The design is also laid out for GlobalFoundries' open 180 nm process, in the size of a wafer.space shuttle slot. Only three small technology
files differ. It is the affordable way to get real silicon, not a better chip (write-ups: [first port](docs/09-gf180-port.md), [v2](docs/15-gf180-v2.md)).

| | IHP 130 nm (v2.0) | GF180 (v2.1) |
|---|---|---|
| Die | 2.0 × 2.0 mm | 3.93 × 5.12 mm (fixed slot size) |
| Clock | 50 MHz at slow, typical and fast corners | 10 MHz at all nine corners |
| Power after layout: idle / sensing / listening | 1.07 / 1.07 / 1.66 mW | 5.73 / 5.75 / 7.53 mW |
| Starts by itself from flash (demo program) | yes, 30 ms | yes, about 149 ms |
| Design rules / layout versus schematic | clean / match | clean / match (cell level) |

## Reproduce it

You need an x86_64 Ubuntu 24.04 machine with 4 cores, 16 GB of RAM and 30 GB of disk. The first command installs every tool.

```sh
git submodule update --init --recursive
scripts/setup_cloud.sh                 # toolchain, about 1.2 GB
scripts/regress.sh                     # all tests, about 20 min

cd yosys    && ./run_synthesis.sh --synth                               # RTL to gates, 1 min
cd ../openroad && ./run_backend.sh --all                                # gates to layout, about 4 h with the antenna repair
cd ../klayout  && ./run_finishing.sh --gds --seal --fill --gap-fill     # final GDS
```

Then the sign-off checks, from the repository root:

```sh
scripts/signoff.sh                     # LVS, timing, IR drop, layout comparison, about 40 min
python3 klayout/scripts/drc_resumable.py klayout/out/croc.gapfilled.gds.gz build/drc   # full DRC, about 7 h
```

The GF180 version has its own tools and flow (about 5 GB more disk, 5 h):

```sh
scripts/setup_gf180.sh && gf180/run_synthesis.sh && gf180/run_layout.sh my_run --skip Magic.DRC
gf180/signoff.sh my_run                # timing, limits, design rules, LVS, wafer.space precheck
```

To check the released files instead, download them and run `sha256sum -c SHA256SUMS`.

## Read about it

Each write-up explains what was built, the trade-offs with numbers, what broke, and the questions an engineering leader would ask.

| | Topic |
|---|---|
| [00](docs/00-flow-walkthrough.md) | The chip-design flow, walked through once |
| [01](docs/01-specification-and-models.md) | Specification and golden models ([spec](docs/01-spec.md), [model results](docs/01-model-results.md)) |
| [02](docs/02-peripherals.md) | Getting sensor data into the chip |
| [03](docs/03-signal-engine.md) | Steps, wrist raise and heart rate in hardware |
| [04](docs/04-vad.md) | Voice detection and the audio pre-roll |
| [05](docs/05-soc-firmware.md) | Firmware, regression and CI |
| [06](docs/06-synthesis-timing.md) | Area, timing and power |
| [07](docs/07-physical-design.md) | From gates to layout |
| [08](docs/08-tapeout-readiness.md) | Sign-off, readiness checklist and bring-up plan ([pinout](docs/08-pinout.md)) |
| [09](docs/09-gf180-port.md) | The same chip on GlobalFoundries 180 nm |
| [10](docs/10-v2-plan.md) | Plan for the second design version (v2): boot, power, slow corner |
| [11](docs/11-flash-boot.md) | v2: starting without a debugger, from a flash chip |
| [12](docs/12-clock-gating.md) | v2: stopping the clocks of idle blocks |
| [13](docs/13-slow-corner.md) | v2: 50 MHz for the slowest chips too |
| [14](docs/14-ihp-v2-signoff.md) | v2: the final layout and its sign-off |
| [15](docs/15-gf180-v2.md) | v2 on GlobalFoundries 180 nm |

Reference: [register map](docs/regmap.md) · [verification plan](docs/verification-plan.md) ·
[decision records](docs/adr) · [project status](docs/STATUS.md) · [Croc's own README](docs/croc-README.md)

## Where things are

| Path | Contents |
|---|---|
| `rtl/wsh/` | the sensor-hub blocks (SystemVerilog); the rest of `rtl/` is Croc and PULP IP |
| `model/` | golden models and synthetic signal generators (Python) |
| `sw/wsh/`, `sw/test/` | demo firmware and chip-level tests |
| `tb/cocotb/`, `formal/` | block-level tests and formal proofs |
| `yosys/`, `openroad/`, `klayout/` | synthesis, layout and finishing |
| `gf180/` | the GF180 port: technology files, layout, sign-off |
| `scripts/` | setup, regression, power, sign-off and release scripts |

## Credits and licence

WSH-1 is built on [Croc](https://github.com/pulp-platform/croc) and other PULP Platform IP, lowRISC's Ibex lineage through CVE2, the
[EZ130 8T](https://iip.ethz.ch/ez-library/ihp130-8t.html) standard cells and the [IHP Open PDK](https://github.com/IHP-GmbH/IHP-Open-PDK).
Hardware is under the Solderpad Hardware License 0.51 ([LICENSE.md](LICENSE.md)), software under Apache 2.0, unless a file header
says otherwise. Work that uses the EZ130 cells should cite the reference in `ihp13/pdk/licenses/NOTICE.ez130_8t`.
