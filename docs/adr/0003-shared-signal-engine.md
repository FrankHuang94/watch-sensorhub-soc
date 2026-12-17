# ADR 0003: One shared signal-engine datapath for IMU and PPG; VAD separate

- Status: accepted (Phase 1, 2026-12-17)

## Context

The IMU channel (steps, wrist raise) and the PPG channel (beats, heart rate) run
the same chain: baseline (DC) removal → 8-tap FIR → adaptive peak detector, then
channel-specific post-processing (step cadence qualification / IBI lock, BPM).
The golden models (`model/engine.py`) already share that code.

Workload at 50 MHz:

| Channel | Rate into the engine | Work per sample | Cycles available per sample |
|---|---|---|---|
| IMU | 50 Hz | magnitude (shift-add), DC, 8 MACs, peak, steps, 3 gravity EMAs ≈ 16 cycles | 1,000,000 |
| PPG | 100 Hz in, 50 Hz after pair averaging | DC, 8 MACs, peak, IBI gate, divider (24 cycles, rare) ≈ 14 cycles | 1,000,000 |
| VAD | 16 kHz | high-pass, 2-tap average, square, accumulate | 3,125 |

So one datapath is busy about 0.003 % of the time.

Measured building-block areas (Yosys + EZ130 8T, `abc -D 20000`, i.e. 50 MHz;
1 GE = NAND2X1 = 5.645 µm²):

| Block | Area |
|---|---|
| 16 × 16 signed multiplier | 11,704 µm² = 2.07 kGE |
| 16 × 16 MAC with 40-bit accumulator | 15,519 µm² = 2.75 kGE |
| 40-bit adder | 259 GE |
| one flip-flop (16-bit register / 16) | 4.0 GE |

## Options

1. **Separate engines** for IMU and PPG: two MACs, two control FSMs, two peak
   detectors. ≈ 2 × (2.75 + ~1.5 control + ~0.6 peak) kGE.
2. **Shared datapath with per-channel context** (chosen): one MAC, one control
   FSM, one peak detector; each channel keeps only its *state* (FIR delay line
   8 × 18 b, DC accumulator, peak trough/candidate/envelope/age, counters) and
   its *configuration* registers. A 2-input arbiter serves whichever channel has
   a pending sample (the auto-sampled SPI ticks never coincide for long: a
   sample is done in < 1 µs).
3. Also share with the VAD: rejected. The VAD runs every 62.5 µs and would keep
   the engine's clock running whenever audio is on, which defeats per-block
   clock gating (`wsh_clkctl`). It needs only a 16 × 16 squarer, which is cheaper
   than the arbitration and context switching.

State and configuration registers are needed in both options 1 and 2, so the
saving of option 2 is the duplicated datapath: **≈ 4.5-5 kGE** (one MAC, control and
peak logic), minus ~0.5 kGE of context multiplexers. That's roughly 15-20 % of the
signal engine and ~2 % of the whole chip.

## Decision

`wsh_signal_engine` = one datapath, two contexts (IMU, PPG), arbitrated per
sample. Context switching is invisible to software: each channel's registers and
results stay independent. Phase 3's formal properties prove the "contexts never
mix" invariant. `wsh_vad` keeps its own small datapath.

## Consequences

- Golden models are written per channel but call the same `engine.py` stages,
  mirroring the hardware.
- If one channel's sample arrives while the other is being processed it waits
  (< 1 µs); if a second sample of the *same* channel arrives before the first
  was taken, `IMU_OVF`/`PPG_OVF` flags the drop (never expected at 50-100 Hz).
- A future third sensor channel costs only its context.
