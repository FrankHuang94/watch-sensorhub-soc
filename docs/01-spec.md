# WSH-1 specification (v1.0, Phase 1)

WSH-1 is an always-on companion chip for a smartwatch. It samples a 3-axis
accelerometer (IMU) and a PPG heart-rate front end over SPI and a digital
microphone over I2S, runs fixed-function detectors in hardware, and wakes the
watch's application processor (AP) only when something worth waking for happens.
It is Croc (PULP, CVE2 RISC-V core, IHP 130 nm) plus seven WSH blocks.

Companion documents: register map `docs/regmap.md` (generated from
`docs/regmap.yml`), golden models `model/`, results `docs/01-model-results.md`,
verification plan `docs/verification-plan.md`, decisions `docs/adr/0002-0005`.

## 1. Use cases

| # | Use case | What happens in WSH-1 | Who is woken |
|---|---|---|---|
| U1 | Step counting all day | AON timer paces IMU reads at 50 Hz; signal engine counts steps | nobody (AP reads the count when it likes) |
| U2 | Look at the watch | Wrist-raise detector fires | AP via HOST_WAKE |
| U3 | Heart-rate tracking | PPG read at 100 Hz; beats, IBI and BPM in hardware | WSH CPU only if HR leaves the programmed range |
| U4 | "Hey watch…" | I2S mic at 16 kHz; VAD flags speech onset; last 512 ms of audio already in SRAM | AP via HOST_WAKE, reads pre-roll |
| U5 | Step goal / notifications | Step count reaches `STEP_GOAL` | AP or WSH CPU |
| U6 | Health of the hub itself | Watchdog; CPU sleeps in `wfi` between events | WSH CPU |

## 2. Requirements

"Model" = met by the Phase 1 golden model (`python3 -m model.evaluate`), to be
met bit-exactly by RTL. Metric definitions: `docs/verification-plan.md` §4.

| ID | Requirement | Target | Phase 1 status |
|---|---|---|---|
| R1 | IMU sampling without CPU | 50 Hz (±0.1 %), 3 × s16 | spec + regs (AON tick0 → SPI auto ch0) |
| R2 | PPG sampling without CPU | 100 Hz, u16 | spec + regs (tick1 → auto ch1) |
| R3 | Step-count accuracy, walk 1.6-2.2 Hz and run ~2.8 Hz | ±3 % of ground truth | model: −0.42…0 % (29 traces) |
| R4 | False steps at rest | < 5 /min | model: 0 in 60 min |
| R5 | Wrist raise | ≥ 95 % standing, ≥ 85 % walking, < 1 false/h | model: 100 %, 92 %, 0 in 2.15 h |
| R6 | Heart rate on clean PPG, 50-180 BPM | ±5 BPM on ≥ 95 % of 1 s readings after 10 s | model: 100 % of readings, MAE 0.62 BPM |
| R7 | HR out-of-range alert | IRQ / host wake when BPM ∉ [LO, HI] | model + regs |
| R8 | Audio input | I2S controller, 16 kHz (16.28 kHz with 50 MHz clock), 16-bit mono | spec + regs |
| R9 | VAD onset detection | ≥ 95 % at SNR ≥ 10 dB (white, pink, brown, hum) | model: ≥ 98.5 % |
| R10 | VAD false triggers | < 1 /min on noise only | model: 0 in 241 min |
| R11 | VAD onset latency | p95 ≤ 350 ms at 10 dB SNR | model: 86-327 ms |
| R12 | Audio pre-roll | ≥ 500 ms before the onset available to the AP | 8 KiB μ-law ring = 512 ms (ADR 0004) |
| R13 | Host-wake latency after a detector event | ≤ 2 clock cycles (hardware path, no CPU) | spec |
| R14 | CPU duty cycle in the demo | asleep ≥ 90 % of simulated time | Phase 5 |
| R15 | Clock | 50 MHz, positive setup/hold slack at the flow's corners; v2: typical, fast and slow (1.08 V, 125 °C). JTAG up to 25 MHz (v2) | Phase 6/7, v2: Phase 12/13 |
| R16 | Area | WSH logic ≤ 60 kGE; die stays 2.0 × 2.0 mm | budget §10 |
| R17 | Motion artifacts on PPG | documented, no accuracy target | model: 33 % of readings within ±5 BPM during/near artifacts, 100 % away from them |

## 3. Block diagram

```mermaid
flowchart LR
  subgraph Croc
    CPU[CVE2 RV32IMC] --- XBAR{{OBI crossbar}}
    XBAR --- SRAM0[SRAM bank0 8 KiB<br/>code+data]
    XBAR --- SRAM1[SRAM bank1 8 KiB<br/>audio pre-roll]
    XBAR --- PER[Croc periph: UART, GPIO,<br/>timer, CLINT, debug]
  end
  XBAR -- user sbr --> UD[user_domain OBI demux]
  UD --> CLK[wsh_clkctl] & PMX[wsh_pinmux] & AON[wsh_aon_timer] & SPI[wsh_spi_host] & SE[wsh_signal_engine] & I2S[wsh_i2s_rx] & VAD[wsh_vad]
  AON -- tick0 50 Hz --> SPI
  AON -- tick1 100 Hz --> SPI
  SPI -- IMU xyz --> SE
  SPI -- PPG sample --> SE
  I2S -- PCM 16 kHz --> VAD
  VAD -- ring writes (user mgr port) --> XBAR
  SE -- wrist raise, HR range, step goal --> PMX
  VAD -- onset --> PMX
  PMX -- HOST_WAKE --> AP((AP))
  IMU((IMU)) <-- SPI CS0 --> SPI
  PPG((PPG AFE)) <-- SPI CS1 --> SPI
  MIC((I2S mic)) --> I2S
  AON & SPI & SE & I2S & VAD -- IRQs 4-9 --> CPU
```

## 4. Data flow

1. `wsh_aon_timer` divides the 50 MHz clock to a 1 kHz base tick and emits
   tick0 every 20 ticks (50 Hz) and tick1 every 10 (100 Hz).
2. On a tick, `wsh_spi_host` runs that channel's stored read (`AUTOn_CFG`: one
   command byte, then 6 or 2 data bytes at 5 MHz SCK, ~1.6-3.2 µs) and hands the
   assembled sample to `wsh_signal_engine`. Manual CPU transfers wait for an
   auto read to finish.
3. The signal engine processes the sample in < 1 µs on its shared datapath
   (ADR 0003) and updates counts, BPM and events.
4. `wsh_i2s_rx` streams PCM samples to `wsh_vad` (and to a CPU FIFO). The VAD
   decides once per 256-sample frame (15.7 ms) and its ring writer stores μ-law
   bytes into SRAM bank 1 (ADR 0004).
5. Events set `IRQ_STATUS` bits (CPU interrupt if enabled) and, if enabled in
   `PINMUX.WAKE_SRC_EN`, assert HOST_WAKE directly in hardware.

## 5. Memory map

| Range | Size | Contents |
|---|---|---|
| `0x0000_0000`-`0x0FFF_FFFF` | | Croc peripherals (debug, boot ROM, CLINT, SoC ctrl, UART, GPIO, timer); unchanged |
| `0x1000_0000`-`0x1000_1FFF` | 8 KiB | SRAM bank 0: code, data, stack |
| `0x1000_2000`-`0x1000_3FFF` | 8 KiB | SRAM bank 1: VAD pre-roll ring (default) |
| `0x2000_0000`-`0x2000_0FFF` | 4 KiB | unmapped (OBI error; Croc's placeholder) |
| `0x2000_1000` | 4 KiB | CLKCTL |
| `0x2000_2000` | 4 KiB | PINMUX (incl. host wake) |
| `0x2000_3000` | 4 KiB | AON timer + watchdog |
| `0x2000_4000` | 4 KiB | SPI host |
| `0x2000_5000` | 4 KiB | Signal engine (IMU context `+0x100`, PPG context `+0x200`) |
| `0x2000_6000` | 4 KiB | I2S receiver |
| `0x2000_7000` | 4 KiB | VAD + pre-roll writer |
| `0x2000_8000`-`0x7FFF_FFFF` | | unmapped (OBI error) |

96 registers in total: every field, width, reset value and access type is in
`docs/regmap.md`; C definitions in `sw/include/wsh_regs.h`.

**SRAM decision (ADR 0002): 16 KiB**, 2 banks × 2048 × 32 bit (each one
RM_IHPSG13_1P_1024x64 macro, +0.368 mm² over Croc's 4 KiB).

## 6. Interrupts

CVE2 has 16 fast interrupts (`mcause` 16-31). Croc uses lines 0-3; WSH-1 raises
`croc_soc`'s `NumExternalIrqs` from 4 to 6 and uses lines 4-9:

| Line | mcause | Source | Events |
|---|---|---|---|
| 4 | 20 | AON | compare match, watchdog bark |
| 5 | 21 | SPI | manual transfer done, RX full, auto-sample overrun |
| 6 | 22 | SE (IMU) | step, step goal, wrist raise, IMU overrun |
| 7 | 23 | SE (PPG) | beat, HR out of range, lock change, PPG overrun |
| 8 | 24 | I2S | FIFO watermark, overflow |
| 9 | 25 | VAD | onset, release, ring wrap, bus error |

Every source has `IRQ_STATUS` (W1C) and `IRQ_EN`; the line is the OR of their AND.

## 7. Pin plan

No padframe change: WSH functions take over GPIO pads when `PINMUX.EN` bits are
set (the pad's output-enable and output come from the WSH block; the GPIO block
still sees the input).

| Pad | Function | Dir | Notes |
|---|---|---|---|
| gpio20 | SPI_SCK | out | 5 MHz default |
| gpio21 | SPI_MOSI | out | |
| gpio22 | SPI_MISO | in | |
| gpio23 | SPI_CS0_N | out | IMU |
| gpio24 | SPI_CS1_N | out | PPG front end |
| gpio25 | I2S_SCK | out | 1.042 MHz |
| gpio26 | I2S_WS | out | 16.28 kHz |
| gpio27 | I2S_SD | in | |
| gpio28 | HOST_WAKE | out | polarity programmable; high and staying high after reset = boot from flash failed (Phase 13); needs a board pull-down |
| gpio19 | FLASH_CS_N | out | boot flash select, driven by the boot ROM only (Phase 10); needs a board pull-up, as do gpio23 and gpio24 |
| gpio31 | BOOT_FLASH | in | strap read once after reset: high = boot from SPI flash, low = wait for JTAG (Phase 10) |
| gpio0-18, 29-30 | Croc GPIO | | unchanged |

Croc's `croc_soc` keeps the 32-bit GPIO interface; the pinmux sits between
`croc_domain`'s GPIO outputs and the pads (Phase 2 integration).

## 8. Clocks, resets, gating

- **One clock**, `clk_sys` = 50 MHz from the `clk_i` pad (Croc today: 100 MHz
  target). The AON timer derives its 1 kHz base tick by prescaling. A real
  product would run the AON timer, SPI pacing and wake logic from a 32.768 kHz
  RTC domain and gate everything else; that is listed as out of scope (§12).
- `ref_clk_i` (Croc's RTC input) stays connected to the CLINT only.
- **Clock gating** (v2, ADR 0015): clocks stop by themselves when a block has
  nothing to do. The CPU's stops in `wfi`. The bus and everything that only
  answers the bus stop while no bus manager (CPU, debugger, ring writer) is
  awake. SPI, SE and VAD run while they have work and `CLKCTL.CLK_EN` allows it;
  I2S runs while `CLK_EN` allows it. `CLKCTL.PERIPH_EN` = 0 lets UART, GPIO and
  Croc's timer sleep with the CPU. `CLKCTL.GATE_FORCE` holds a gate open.
  AON, PINMUX and CLKCTL are never gated. `mcycle` does not count during `wfi`.
- **Resets**: Croc's synchronized active-low `rst_ni` for everything;
  `CLKCTL.SOFT_RST` pulses a synchronous reset of one block. A watchdog bite
  requests a full SoC reset through `soc_ctrl` (Phase 2 detail).
- **CPU sleep**: firmware executes `wfi`; CVE2 stops fetching until an enabled
  interrupt.

## 9. Algorithms and fixed-point formats

Notation: sN/uN = signed/unsigned N-bit integer. Qm.n = n fraction bits.
`>>` is an arithmetic shift (floor), exactly as SystemVerilog `>>>`. No
division except the PPG BPM divider. The golden models in `model/` are the
normative definition; this section summarizes them.

### 9.1 Shared engine stages (`model/engine.py`)

| Stage | Operation | Format |
|---|---|---|
| DC removal | `acc += ((x << 8) − acc) >> k`; `y = x − (acc >> 8)`; first sample preloads `acc` | acc Q.8, y s18 (sat) |
| FIR | `y = sat((Σ c_i·x[n−i] + 128) >> 8, 18)`, 8 taps, c_i s12 Q.8, Σc = 256 | product s30, accumulator s34 |
| Peak detector | valley-to-peak hysteresis: track `trough` and running max `cand`; confirm when `cand − trough > thr`, the signal fell by `prom >> drop_shift`, and the peak-to-peak interval ≥ refractory. `thr = max(thr_min, env·frac >> 4)`, `env` = attack-on-peak / exponential-decay envelope of prominences | s18 / u18, interval u12 |

### 9.2 IMU channel (`model/activity.py`), 50 Hz

Input s16 per axis, **Q3.12 g** (4096 LSB = 1 g, ±8 g).

1. **Magnitude without sqrt**: sort |ax|, |ay|, |az| → max ≥ mid ≥ min;
   `mag = (30·max + 13·mid + 9·min) >> 5` (u17). The coefficients minimize the
   worst-case error over all directions: **±6.2 %** (the L1 norm |x|+|y|+|z| is
   up to +73 %, max-only −42 %). Implemented with shifts and adds.
2. DC removal, k = 6 (τ = 1.28 s). 3. FIR low-pass 5 Hz: [2, 12, 42, 72, 72, 42, 12, 2]/256.
4. Peak detector: thr_min 0.10 g, threshold 6/16 of the envelope, refractory 13 samples (0.26 s).
5. **Step qualification**: a bout starts after 4 regular peaks (interval within
   ±50 % of the previous one, 0.26-2 s apart); those 4 count retroactively, then
   every peak counts until a 2 s gap. This is what rejects fidgeting at rest.
6. **Wrist raise**: per-axis gravity EMA (τ = 0.16 s). Fires when the face-up
   axis goes from < 0.40 g to > 0.80 g within 1 s, with |gx|, |gy| < 0.5 g and
   | |a| − 1 g | < 0.2 g for 0.2 s. Re-arms after the face leaves "up".

Known limit: swinging the arm *without walking* produces step-like magnitude
peaks (69 false steps/min in the model); magnitude-only pedometers share this
weakness. A future fix could use the axis-resolved signal (see phase doc).

### 9.3 PPG channel (`model/ppg.py`)

Input u16 ADC counts at 100 Hz.
1. Average pairs → 50 Hz (`(a+b) >> 1`); invert (reflective PPG dips at systole).
2. DC removal k = 4 (fc ≈ 0.5 Hz) + FIR low-pass 4 Hz [3, 14, 42, 69, 69, 42, 14, 3]
   → a 0.5-4 Hz band-pass. 3. Peak detector: thr_min 16 counts, 8/16 of the envelope.
4. **Refractory**: 0.3 s, raised to 10/16 of the average IBI once locked (kills the dicrotic wave).
5. **IBI lock**: lock after 4 consecutive in-band IBIs (0.3-1.5 s) that agree
   within ±25 %; when locked, peaks earlier than avg·(1 − ¼) are *vetoed* (they
   don't restart the interval), IBIs within avg·(1 ± ¼) update
   `avg_q4 += ((ibi << 4) − avg_q4) >> 2` (u12, Q8.4 samples); 4 late IBIs in a
   row unlock.
6. **BPM** = `768000 // avg_q4` (u12, Q8.4 BPM; 768000 = 60·50·256, programmable)
   by a 24-cycle restoring divider, once per accepted beat; holds while relocking.
7. HR_RANGE IRQ when locked and BPM ∉ [40, 180] (programmable).

### 9.4 VAD (`model/vad.py`), 16 kHz

1. High-pass: `h += ((x − x_prev) << 4) − (h >> 4)`, `y = sat(h >> 4, 16)`
   (first-order IIR, fc ≈ 160 Hz; h s22).
2. `z = (y + y_prev) >> 1` (zero at 8 kHz: band ≈ 160 Hz-4 kHz).
3. Frame energy `E = Σ z²` over 256 samples (u39), `L = log2_q4(E)`: leading-one
   position × 16 + the next 4 bits (u10, Q6.4 log2; 1 LSB = 0.19 dB).
4. Noise floor (Q.4 extra precision): falls with τ = 8 frames when L < floor,
   rises with τ = 32 frames on non-speech frames (128 frames while active).
5. Speech frame: `L ≥ floor + 32` (6.0 dB) and `L ≥ 320`. Onset after 2
   speech frames in a row; release after 20 non-speech frames (hangover 320 ms).
6. Pre-roll: μ-law-encode each sample, pack 4 per word, write into the ring (ADR 0004).

## 10. Area budget

Phase 0 baseline: Croc logic 57.5 kGE (0.324 mm²), SRAM 0.159 mm², core
1.94 mm² at 26 % utilization. Budget for new logic (estimates from measured
MAC/multiplier/flop costs, ADR 0003):

| Block | Budget (kGE) | Basis |
|---|---|---|
| wsh_spi_host | 5 | 2 × 8-byte FIFOs (128 flops ≈ 0.5 kGE), shifter, auto-sample FSM, regs |
| wsh_aon_timer | 3 | 20-bit prescaler, 32-bit counter, 2 × 16-bit tick counters, 32-bit watchdog |
| wsh_signal_engine | 20 | MAC 2.75 + 2 contexts (~250 flops each ≈ 2 kGE) + peak/step/IBI logic + divider + ~40 regs |
| wsh_i2s_rx | 3 | shifter, 8 × 16-bit FIFO (0.5 kGE) |
| wsh_vad | 9 | 16×16 squarer (~2.1), 40-bit accumulator, log2, floor logic, μ-law + ring writer (~1.5) |
| wsh_clkctl + wsh_pinmux | 2 | |
| OBI demux, register glue | 4 | |
| CVE2 M extension (ADR 0005) | 3.4 | measured |
| **Total** | **≈ 50 (budget 60)** | |

Together with the larger SRAM: ≈ 1.22 mm² in a 1.94 mm² core (≈ 63 %), same
2.0 × 2.0 mm die. Exceeding 60 kGE needs an ADR.

## 11. Power budget (targets for Phase 6)

Phase 0: Croc at 100 MHz with default toggle rates estimates 23.8 mW (typ.);
leakage is only ~3 µW in this process. Dynamic power scales with clock and
activity, so at 50 MHz the same activity would be ~12 mW, and that's with every
flop assumed toggling, which a sleeping hub never does.

| Scenario | Active | Target (typ., 1.2 V, 50 MHz) |
|---|---|---|
| S1 idle | CPU in `wfi`, SPI/SE/I2S/VAD clocks gated, AON running | ≤ 1.5 mW |
| S2 sensing | + SPI auto-sampling at 50/100 Hz, signal engine | ≤ 2.0 mW |
| S3 listening | + I2S at 16 kHz, VAD, ring writer | ≤ 3.0 mW |

These are mW, not the µW of commercial hubs: without a 32 kHz domain and power
gating, the 50 MHz clock tree alone dominates. Phase 6 measures the real
numbers (simulation activity if practical).

## 12. Out of scope (listed again in Phase 9)

32 kHz always-on domain, power gating, on-chip analog/ADC/PDM decimation, BLE,
PMIC, DFT/scan, foundry-grade multi-corner sign-off, neural wake-word engine, a
proper SPI-target/I2C link to the AP (WSH-1 reports over UART/registers/HOST_WAKE).
