# 03 — The signal engine: steps, wrist raise and heart rate in hardware

**Phase 3 of WSH-1.** Phase 1 defined the step counter, wrist-raise detector and
heart-rate algorithms as integer Python programs (the golden models). Phase 2
made sensor samples arrive in the chip without the CPU. This phase builds the
hardware that runs those algorithms, `wsh_signal_engine`, and proves it computes
**exactly** what the models compute.

## What we built

| Item | Size / result |
|---|---|
| `rtl/wsh/wsh_signal_engine.sv` | ~900 lines of SystemVerilog (incl. formal properties): one time-shared datapath with an IMU and a PPG context (ADR 0003, ADR 0007) |
| Bit-exact bench `tb/cocotb/signal_engine/` | 8 tests; every Phase 1 suite trace, every intermediate stage, IMU and PPG interleaved |
| Formal proofs `formal/*.sby` | 4 jobs, all **unbounded** (k-induction): signal engine, OBI adapter, SPI and I2S FIFOs |
| SoC integration | engine on `0x2000_5000`, IRQ lines 6/7, wake events to HOST_WAKE; firmware test `test_wsh_se` |

A few terms:
- **Datapath**: the arithmetic hardware (adders, multiplier, comparators) that data flows through.
- **Context**: the state one channel needs between samples (filter memory, peak-detector state).
- **Time-sharing**: one datapath serves both channels, one sample at a time, switching contexts.

## How the engine works

Each new sample takes a short trip through a state machine:

```
IDLE --sample--> DC --> MAC x8 --> PEAK --> [DIV x24] --> FIN --> IDLE
       |          |        |          |          |           |
       |          |        |          |          |           +-- IRQs, wake events, debug trace
       |          |        |          |          +-- BPM = 768000 / avg IBI (PPG beats only)
       |          |        |          +-- peak detector, step rule / heart-beat lock rule
       |          |        +-- 8-tap low-pass filter on ONE shared multiplier
       |          +-- remove the slow baseline (gravity or the PPG DC level)
       +-- IMU: |a| without a square root, and the wrist-raise detector
           PPG: average pairs of samples (100 -> 50 Hz)
```

12 clock cycles per sample (36 when a heartbeat updates the BPM). Samples arrive
every 20 ms, so the engine works for 0.24 µs out of every 20,000 µs. That's why
one shared datapath is enough. The saving is a second multiplier and control
path, ~4.5 kGE (ADR 0003).

## Evidence against the acceptance criteria

| Criterion | Result | Evidence |
|---|---|---|
| Bit-exact on all traces | **PASS** | `python3 -m pytest tb/cocotb/signal_engine` (full suite, 283 s): **350,500 IMU + 288,000 PPG samples, 48 trace pairs, every stage, 0 differing bits**; 8/8 tests PASS. In the SoC, `sw/test/test_wsh_se.c` checks the engine fed by the real SPI auto-sampler against the model after 40 IMU / 80 PPG samples: PASS |
| Formal proofs pass (state the bound) | **PASS, unbounded** | `scripts/run_formal.sh`: signal engine F1-F4 by k-induction (depth 6, so the base case covers cycles 0-5 from reset and the induction step all later cycles); OBI adapter O1-O4 (depth 4); SPI and I2S FIFO safety (depth 12). All four: `DONE (PASS)` |
| ≥ 90 % line coverage on the block | **PASS** | Verilator line coverage over the full run: **100 %** of the 273 lines with coverage points (3 partially), `scripts/coverage_report.py`. One unreachable `default:` branch excluded with a justification comment |

What "bit-exact at every intermediate stage" means here: for each sample, the
bench compares 13 values for the IMU (magnitude, high-pass, low-pass, threshold,
envelope, trough, peak flag, interval, prominence, steps added, step count,
walking flag, wrist-raise event). It compares 15 for the PPG (sample, high-pass,
low-pass, threshold, envelope, beat flag, interval, prominence, refractory, IBI
accepted, last IBI, average IBI, lock, BPM, HR-range event). One differing bit
anywhere fails the test.

The brief's directed tests:

| Directed test | Result |
|---|---|
| Saturation | full-scale (±32768, 0/65535) and random inputs: bit-exact |
| FIFO full | a sample arriving while one is pending raises `IMU_OVF` / `PPG_OVF`; formal F3 proves a sample is never lost silently |
| Channel interleaving | every trace pair runs IMU and PPG together, 10 % arriving in the same cycle |
| Coefficient change mid-stream | new FIR taps and thresholds in both channels between samples: bit-exact with the model updated at the same point |
| Back-to-back IRQs | a walk with the CPU clearing STEP interrupts as they come: ≥ 10 interrupt edges, final count = model |
| Plus | register reset/read/write of all 27 configuration registers, soft reset, step goal, CLEAR while busy, result registers = model |

**Formal properties**, in plain words:
- **F1** Processing an IMU sample never changes any PPG state, and vice versa ("contexts never mix").
- **F2** Step count, beat count and wrist-raise count only go up (by at most 15, 1, 1 per sample) unless cleared or written by software.
- **F3** A sample that arrives is either processed or reported as an overrun.
- **F4** The engine always returns to idle within 40 cycles.
- **Plus** the OBI bus adapter always answers exactly one cycle after each request with the right ID. The SPI and I2S FIFOs can never be pushed when full or popped when empty.

A **bounded** proof checks the first N cycles after reset. **k-induction**
proves a property for *all* time: it shows the property holds in the first k
cycles, and that k good cycles in a row always imply a good next cycle.

## Area

Synthesis of the whole SoC (Yosys, 359 s):

| | Phase 2 | Phase 3 |
|---|---|---|
| Std-cell logic, whole chip | 73.7 kGE | **111.0 kGE** |
| WSH user domain | 12.7 kGE | 50.3 kGE |
| ... of which the signal engine | - | **≈ 37.6 kGE** |
| Phase 1 budget for the engine | 20 kGE | 20 kGE |

**The engine is ~18 kGE over its Phase 1 estimate.** The estimate counted the
multiplier, contexts and control, but underestimated three things.
- *Programmable shifts.* Every shift amount that is a register (baseline, envelope
  attack/decay, peak drop, three gravity filters, IBI gate and average) becomes a
  barrel shifter: about ten of them.
- *Debug-register multipliers.* Two extra 18 × 4 threshold multipliers exist only
  for the debug registers.
- *Configuration flops.* About 600 flip-flops of configuration.

All WSH logic is still under the 60 kGE cap (50.3 kGE), but the VAD (budget
9 kGE) would land at the cap. Phase 6 options, roughly 8-12 kGE in total:
- fix rarely-tuned shift amounts as constants;
- read `DBG_THR` from the last computed threshold instead of recomputing it;
- narrow fields (e.g. 12-bit FIR coefficients → 10 bits).

This is decision D9 for the owner.

## What broke and how we fixed it

1. **The bench didn't see half the samples.** In IMU-only stretches the driver
   raised and lowered `valid` in the same instant. The error report said "RTL
   produced fewer outputs" and no value ever mismatched, which pointed at the
   bench rather than the design.
2. **A sample lost to CLEAR.** If a sample arrived in the very cycle a pending
   CLEAR was applied, the clear's "drop pending sample" won. CLEAR now drops
   only older state.
3. **A real race found by formal, not simulation.** In the I2S receiver (a
   Phase 2 block), software clearing the overflow flag in the same cycle as a
   new overflow lost the new event. The k-induction proof came back
   "unknown", which pointed at it. Simulation would almost never hit it: the
   FIFO must be full and the write must land in exactly that cycle.
4. **Gated blocks never reset in simulation.** The SoC test read all-zero
   configuration registers from the signal engine. Gated blocks have their
   clock off during reset, and a reset that is low from time 0 has no edge for
   the simulator. The Phase 2 test had passed only because its firmware wrote
   every register it used. Fix: clock gates are held open during reset (ADR 0007).
   It was found only because the SoC test compared hardware results with the
   model.
5. **A weak check of my own.** One register test compared the debug register
   with the RTL's own internal signal instead of the model, so it couldn't fail
   for the bug above. It now compares with the model. Lesson: a test oracle must
   be independent of the thing it tests.
6. **Coverage gaps were real gaps.** The first full run reached 82-88 % line
   coverage. The misses were untested registers, the soft reset, and one
   step-rule branch reachable only after a configuration change mid-walk. A
   search over the model found settings that reach it.
7. **Speed.** The first bench woke Python on every clock edge. Waking only on
   the engine's "sample done" pulse made the full suite (~640,000 samples) run
   in about 5 minutes.

## Questions an engineering leader would ask

**Q: How confident are we that the hardware computes the same steps and heart rate as the model?**
Very confident for the traces we have: ~640,000 samples across every Phase 1
scenario (walking, running, rest, arm swing, wrist raises, 50-180 BPM, motion
artifacts), with zero differing bits at any stage. Combined with formal proofs of
the structural properties, the remaining risk is in inputs unlike our synthetic
data, and those would also differ in the model. Real-sensor recordings are the
next step for *accuracy*. For *equivalence* we're done.

**Q: Why bother with formal proofs if simulation passes?**
Simulation only checks the cases we thought of. Formal checks every input
sequence. It found a real bug (#3) that the simulations missed, in a block that
had already passed its tests.

**Q: What did the engine cost?**
≈ 37.6 kGE, ~18 kGE over the Phase 1 estimate (see Area). The chip's logic grew from 73.7 to 111.0 kGE. Phase 6 has a reduction plan of ~8-12 kGE, and it is listed for the owner as decision D9.

**Q: Is it fast enough?**
12-36 cycles per sample against a budget of 1,000,000. It could serve 1,000×
more sensors. The timing risk is the multiply-accumulate path at 50 MHz. That is
checked in Phase 6 synthesis timing.

**Q: What's left for the owner to decide?**
ADR 0007 items 3 (keep the newest sample on overrun) and 5 (clock gates open
during reset), plus the stacked decisions from Phases 1-2 in `docs/STATUS.md`.
