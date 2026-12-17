# 01 — Specification and golden models

**Phase 1 of WSH-1.** Before writing any hardware, we decided exactly what the
chip must do, wrote the algorithms as small Python programs that use only the
integer arithmetic the hardware will have, and tested them against synthetic
sensor data whose right answers we know. The formal spec is `docs/01-spec.md`;
this document explains the reasoning, the numbers, and what went wrong.

## What we built

| Output | What it is |
|---|---|
| `docs/01-spec.md` | Use cases, 17 requirements, block diagram, memory/IRQ/pin maps, clocks, algorithms with number formats, area and power budgets |
| `docs/regmap.yml` → `docs/regmap.md`, `sw/include/wsh_regs.h` | 95 registers in 7 blocks from one source file; a script renders both and checks for overlaps |
| `model/activity.py`, `ppg.py`, `vad.py` (+ shared `engine.py`, `fxp.py`) | **Golden models**: the reference implementation the hardware must match bit for bit |
| `model/gen_*.py` | Synthetic data generators with ground truth (no downloaded datasets) |
| `model/evaluate.py` → `docs/01-model-results.md` | The accuracy test suite: 29 gait, 6 rest, 45 PPG, 80 audio and 49 noise traces, 51 s on 4 cores |
| ADRs 0002-0005 | SRAM size, shared engine, audio pre-roll, CPU multiply extension |
| `docs/verification-plan.md` | How every later phase proves correctness |

A **golden model** is a software version of a hardware block that defines the
correct output for every input. **Bit-exact** means the hardware must produce
the same integers, not merely "close" values. That only works if the model
avoids floating point and spells out every rounding: shifting right by k
rounds towards minus infinity, exactly like the hardware shift. A
**fixed-point** number is an integer with an agreed scale. For example, the
accelerometer reports 4096 per g, so 2048 means 0.5 g; we write that format as
Q3.12 (3 integer bits, 12 fraction bits).

## Results against the acceptance criteria

| Criterion (brief) | Result |
|---|---|
| Steps within ±3 % on walk/run | −0.42 % … 0 % on 29 traces (7,580 counted / 7,582 true) |
| < 5 false steps/min at rest | 0 in 60 minutes |
| BPM within ±5 on clean PPG | 100 % of readings within ±5 BPM, 50-180 BPM; mean error 0.62 BPM, worst 4.2 |
| VAD ≥ 95 % onset detection at ≥ 10 dB SNR | ≥ 98.5 % for every noise type (white, pink, brown, fan hum) |
| VAD < 1 false trigger/min on noise | 0 in 241 minutes |
| Register map complete; ADRs for SRAM, engine, pre-roll | 95 registers; ADRs 0002, 0003, 0004 (+0005) |

Documented, not targets: PPG during motion artifacts (33 % of readings within
±5 BPM; the beat detector can't tell arm motion at 1.4-2.6 Hz from a pulse),
wrist raise (100 % standing, 92 % while walking, no false raises in 2.15 h),
and arm swing without walking (counted as ~69 steps/min).

## How each detector works

**Steps.** Three accelerometer axes are combined into one magnitude, so the
watch's orientation doesn't matter. A true magnitude needs a square root; we
use (30·largest + 13·middle + 9·smallest) / 32 of the absolute values, which a
search over every direction showed is within ±6.2 % of the truth (the simpler
|x|+|y|+|z| is off by up to 73 %). Gravity is subtracted with a slowly moving
average, a short 8-tap filter smooths the result, and a peak detector finds
footfalls. Counting starts only after 4 evenly spaced peaks and includes those
4; a 2-second pause ends the walk. That rule is why fidgeting at a desk
produced zero false steps.

**Heart rate.** The PPG sensor shines light into the wrist; each heartbeat
pushes blood through and dims the light a little. We average pairs of 100 Hz
samples to 50 Hz, remove the slow baseline, smooth, and find peaks. The time
between beats (the **inter-beat interval, IBI**) is averaged, and a small
hardware divider turns it into beats per minute: BPM = 768000 / (IBI in
1/16 samples), with the result in 1/16 BPM.

**Voice activity.** For each 16 ms frame (256 samples) we compute the energy,
take an approximate log2 (position of the leading bit plus 4 more bits, so
addition replaces multiplication), and compare with an adaptive estimate of the
background noise. Two loud frames in a row raise the alarm; 20 quiet frames end
it. **SNR** (signal-to-noise ratio) is speech power over noise power in dB;
10 dB means speech is 10× the noise power.

## Key tradeoffs, with our numbers

**One shared datapath vs one per sensor (ADR 0003).** Our synthesis of
building blocks: a 16×16 multiplier is 2.1 kGE, a full multiply-accumulate
(MAC) 2.75 kGE, a flip-flop 4 GE. (A **kGE** is a thousand NAND2-gate
equivalents, a process-independent area unit.) The IMU and PPG each need ~15
clock cycles per sample, out of the 1,000,000 cycles available between samples
at 50 MHz. One time-shared datapath with a small memory of each channel's state
saves ~4.5 kGE. The VAD stays separate because it runs 16,000 times a second,
and sharing would keep the engine's clock from ever being switched off.

**SRAM: 16 KiB (ADR 0002).** The VAD fires 50-330 ms after speech starts, and
a wake-word recognizer on the main processor needs the start of the word. So we
keep the last 512 ms of audio in a ring buffer, which needs 8 KiB as 8-bit μ-law
(the telephone-standard 8-bit audio coding). IHP's SRAM blocks for 2 × 8 KiB cost
0.53 mm² against 0.16 mm² for Croc's 4 KiB. That's still about 63 % of the core
area once our logic is added, at the same 2 × 2 mm die. 32 KiB would have needed a
bigger die.

**Pre-roll without waking the CPU (ADR 0004).** Croc's DMA engine measured
**+15.9 kGE**, and the CPU would still have to re-arm it 16-31 times a second.
A dedicated ring writer in the VAD, using a bus-master port the user domain
already has, is estimated at ~1.5 kGE and needs no CPU at all.

**Hardware multiply (ADR 0005).** We found Croc's CPU is configured *without*
multiply/divide (the brief assumed RV32IMC). The slow multiplier option measured
+3.4 kGE; we enable it to match the brief. This one is flagged for owner review.

## What broke and how we fixed it

1. **Heart-rate "beats" below zero.** At high heart rates, breathing-induced
   baseline wander kept real pulse peaks below zero, under the absolute
   threshold: 68 of 360 beats missed at 180 BPM. Fix: judge a peak by its
   **prominence** (rise above the lowest point since the previous peak), which
   ignores the baseline.
2. **Dicrotic double counting.** At 50 BPM the secondary "dicrotic" wave
   (pressure reflection ~0.3 s after the main pulse) counted as a beat: 125
   detected for 100 true. Fix: once locked, the dead time after a beat grows to
   10/16 of the average interval.
3. **The lock trap.** Start-up noise produced a few short intervals, the
   average locked at ~140 BPM, and every correct interval afterwards was then
   rejected as an outlier (worst trace 65 % → fixed to 100 %). Fix: lock only after
   4 consecutive intervals that agree, the same idea as the step rule, and
   ignore too-early peaks instead of letting them restart the timer.
4. **False peaks on rising edges.** A flat spot on the way up after a deep
   valley looked like a prominent peak, and the dead time then hid the real
   one. Fix: a **hysteresis** detector that confirms a peak only after the
   signal has fallen back by a quarter of its rise. Worst trace went 89 % → 100 %.
5. **The VAD heard less speech than noise.** I started with "pre-emphasis"
   (subtracting 97 % of the previous sample), a speech-processing habit. It
   weakens 300-700 Hz, where vowel energy lives, by ~11 dB and boosts white
   noise, costing ~14 dB of SNR: only 52 % detection even at 20 dB SNR. Fix: a
   gentle high-pass at 160 Hz that removes hum and rumble but leaves speech flat.
6. **Our synthetic speech was unrealistic.** Some syllables came out 20 dB
   quieter than others because filter gain depends on the vowel. Real
   syllables vary ~±5 dB. Fix: normalize each syllable, then add ±4 dB.
7. **VAD stuck "on" in noise.** The noise-floor tracker chased the *minimum* of
   the noise, so ordinary fluctuations looked like speech and the VAD sat active
   40-85 % of the time in some noise. Fix: track nearer the median (fall slower)
   and let the floor creep up even while active. Active time on noise is now 0 %.
8. **Level changes caused false alarms.** With ±6 dB noise-level steps (a door,
   a passing car), brown noise triggered 0.4 times/min. Fix: the floor follows
   rises in 0.5 s instead of 1 s. The result is 0 triggers in 241 min.
9. **Tooling.** A noise generator used a 32,000-point convolution over 4.8 M
   samples (an hours-long computation hidden in one line); a moving-average
   filter made it 0.4 s. YAML read our register key `off` as the boolean
   *false*; renamed to `offset`.

Lesson: every algorithm fix came from looking at *where* errors happened (a
printout of the samples around one missed beat), not from tuning parameters
blindly. Parameter sweeps confirmed fixes; they never found them.

## What is honest to say about these numbers

The data is synthetic. Our generators encode our own assumptions about gait,
pulses and speech, so an algorithm tuned on them can look better than it would
on real recordings. We reduced the risk with randomized seeds, mounting tilt,
noise and drift, physically motivated shapes, and parameters chosen from the
middle of the passing range rather than at the edge. But Phase 1 proves the
algorithms are *consistent and implementable*, not that they're clinically
accurate. Real-data validation is a recommended future step.

## Questions an engineering leader would ask

**Q: Why build Python models before hardware?**
A bug in Python takes seconds to find and fix; a bug in silicon takes a new
mask set. The model also becomes the test oracle: in Phase 3 the hardware is
checked against it on every sample and every intermediate value.

**Q: What does the spec commit us to that's expensive to change later?**
The memory map, interrupt lines and pin assignments (firmware and the board
depend on them), the SRAM size (it drives the floorplan), and the number
formats (the RTL is built around them). Thresholds are registers, so tuning
after tape-out is cheap.

**Q: How much chip area will this add?**
Budget: about 50 kGE of new logic, capped at 60 kGE, plus 0.37 mm² of extra
SRAM. Croc's logic is 57.5 kGE, so WSH-1 roughly doubles the logic and triples
the memory, and still fits the existing 2 × 2 mm die at ~63 % core use.

**Q: Will it actually be low power?**
Not like a commercial hub. Our targets are 1.5-3 mW because everything runs from
one 50 MHz clock. Real hubs reach tens of µW with a 32 kHz always-on domain and
power gating, which the brief puts out of scope. The architecture (hardware
detectors, CPU asleep) is the right shape. The power numbers are a teaching
baseline.

**Q: Where are the known weaknesses?**
Arm swinging without walking counts as steps; heart rate during vigorous
motion is unreliable (33 % of readings within ±5 BPM); the VAD can be ~0.3 s late
on speech that starts with a soft "s" sound. All three are documented with
numbers, and the first two are typical industry problems solved with sensor
fusion (using the accelerometer to clean the PPG), a natural follow-on.

**Q: Which decisions should the owner review?**
ADR 0005 (turn on the CPU's multiplier, +3.4 kGE) changes the core
configuration. ADR 0002 (16 KiB SRAM) commits area. The 500 ms VAD detection
window ties the accuracy metric to the pre-roll length (ADR 0004).
