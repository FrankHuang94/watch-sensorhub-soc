# 04 — The audio front end: voice-activity detection and pre-roll in hardware

**Phase 4 of WSH-1.** The watch must notice when someone starts speaking and wake
the application processor (AP, the big chip that runs the wake-word model). It
must also hand the AP the audio from *before* that moment, because detection
always comes a little late. This phase builds `wsh_vad`, which does both without
the WSH-1 CPU. It proves the hardware computes exactly what the Python model
computes.

## What we built

| Item | Size / result |
|---|---|
| `model/vad.py` extensions | G.711 μ-law encoder, `PrerollRing` (bit-exact ring-writer model), `run_system()` |
| `rtl/wsh/wsh_vad.sv` | ~475 lines of SystemVerilog incl. formal properties: detector + ring writer (ADR 0004, ADR 0008) |
| Bit-exact bench `tb/cocotb/vad/` | 6 tests; all 129 Phase 1 audio traces (8.3 h of audio, 478 million samples), every frame and every bus write |
| Formal proof `formal/vad.sby` | ring pointers and bus protocol, **unbounded** (k-induction) |
| SoC integration | registers at `0x2000_7000`, IRQ line 9 (`mcause` 25), HOST_WAKE event, the user domain's bus-manager port |
| Firmware | HAL `wsh_vad_start/stop`, C μ-law codec; SoC test `sw/test/test_wsh_vad.c` |

A few terms:
- **VAD (voice-activity detector)**: decides, every 16 ms, whether the sound is speech-like or background.
- **Onset**: the moment the VAD switches from "no speech" to "speech".
- **Pre-roll**: audio recorded before the onset, kept in a **ring buffer**, a memory area written in a circle so it always holds the most recent half second.
- **μ-law (G.711)**: the telephone standard that squeezes a 16-bit sample into 8 bits, keeping fine steps for quiet sounds and coarse steps for loud ones.
- **Bus manager**: a block that starts its own memory transactions, as opposed to only answering the CPU.

## How it works

The microphone delivers one 16-bit sample every 62.5 μs (16 kHz). At the chip's
50 MHz clock that is one sample every 3,125 cycles. So the hardware can be
simple: it handles each sample in a few cycles and then waits. Three pipeline
stages, each one register apart:

1. **Filter and pack.** A one-pole high-pass filter (corner ≈ 160 Hz) removes
   rumble and DC offset, and a 2-tap average removes the top of the band. At the
   same time the *raw* sample is μ-law coded, and four codes are packed into a
   32-bit word for the ring.
2. **Square and accumulate.** One 16 × 16 multiplier squares the filtered
   sample. A 39-bit accumulator sums 256 of them: the frame's energy.
3. **Decide, once per frame.** The energy's logarithm (base 2, in 1/16 steps of
   0.19 dB) is compared with a tracked **noise floor**. The floor falls fast
   when it is quieter and rises slowly during non-speech. A frame is "speech" if
   it is ≥ 6 dB above the floor and above an absolute minimum. Two speech frames
   in a row make an **onset**. Twenty quiet frames (320 ms of "hangover") end it.

The **ring writer** sends each full word over the bus into SRAM bank 1:
8 KiB = 512 ms of μ-law audio. At each onset it latches the write position
(`RING_ONSET_PTR`), raises the interrupt and pulses HOST_WAKE. The AP then
reads the half second before that pointer. With one write every 12,500 cycles
the bus is busy < 0.1 % of the time.

The ring writer is about the smallest possible bus manager. It holds one word
waiting for the bus and one in flight. Its configuration (where, how big, μ-law
or 16-bit) is copied when the ring is switched on, so software can't corrupt a
running ring. Errors are reported, never hidden: a bad address stops the ring
and raises `BUS_ERR`.

## Evidence against the acceptance criteria

| Criterion | Result | Evidence |
|---|---|---|
| Bit-exact with `model/vad.py` | **PASS** | all 129 Phase 1 audio traces (80 speech scenes, 49 noise-only), 477.7 M samples, 1,865,850 frames, 142.5 M ring writes: 0 differing frame values, write checksums and ring contents equal (`build/logs/vad_shard{0,1,2}.log`, 3 × ~45 min) |
| VAD accuracy targets met in simulation | **PASS** | from the RTL's onsets: onset detection at ≥ 10 dB min **98.5 %** (white/hum 10 dB; 4,000 bursts), false triggers **0** in 241 min of noise (49 traces); identical to the Phase 1 model, onset counts equal on all 129 traces (4,249 onsets). `python3 tb/cocotb/vad/test_vad.py --aggregate` |
| ≥ 90 % line coverage | **PASS** | `wsh_vad.sv` 100 % (93/93 lines; Verilator `--coverage-line`, 13-trace suite + directed tests, `scripts/coverage_report.py`) |
| Formal for the ring pointers | **PASS** | `formal/vad.sby`: pointer < size, addresses word-aligned and inside the ring, request held until granted, ≤ 1 outstanding; k-induction, any register sequence |
| SoC firmware regression | **PASS** | `test_wsh_vad` (7 frames, 1,792 ring bytes, onset frame and pointer, `mip[25]`, wake event = model), `test_wsh_periph`, `test_wsh_se`, 7/7 Croc tests |
| Lint | **PASS** | `scripts/lint_wsh.sh`: `wsh_vad` and the SoC integration; one inline waiver (the unused bit 0 of the 2-tap sum, a deliberate divide by 2) |

What "bit-exact" covers here: for each frame, the energy (39 bits), log energy,
noise floor, speech/active/onset flags and both ring pointers are compared with
the model. For the ring, every bus write goes into an address-and-data checksum
weighted by its position, and the final ring contents are compared word by word.
A checksum mismatch therefore catches a single wrong, missing, duplicated or
reordered write anywhere in a trace of up to 5 minutes. Each trace runs a different
configuration: μ-law or 16-bit, ring sizes from 1,002 to 8,192 bytes, sample
spacing of 3-6 cycles, with and without random bus stalls.

Accuracy is computed from the **hardware's** onsets, not the model's, with the
same definitions as Phase 1. Since the hardware is bit-exact, the numbers equal
the model's, which is the point.

The directed tests add what traces don't reach. All 65,536 inputs go through
the μ-law and 16-bit paths. The filter output is checked sample by sample,
including full-scale square waves (saturation) and other filter settings.
Also covered: every register and the soft reset, the wrap, bus-error and
overflow interrupts, restarting the ring, the minimum ring size, and changing
thresholds in mid-stream.

## Area

| | Phase 3 | Phase 4 |
|---|---|---|
| Std-cell logic, whole chip (Croc flow, 100 MHz) | 111.0 kGE | **122.1 kGE** |
| WSH user domain | 50.3 kGE | **61.4 kGE** (cap 60) |
| ... of which the VAD, SoC delta | - | **11.1 kGE** (budget 9) |
| Whole chip, Croc flow with a 50 MHz target | - | 122.1 kGE (identical) |
| VAD alone, Croc's ABC script (100 or 50 MHz) | - | 11.6 kGE |
| VAD alone, ABC's default area-oriented script, 50 MHz | - | **8.6 kGE** |

**kGE** (thousand gate equivalents) measures logic area in units of one
2-input NAND gate. 530 of the VAD's 4,400 cells are flip-flops (2.7 kGE). The
rest is mostly the squarer, the 39-bit accumulator, the log/priority encoder,
the noise-floor arithmetic and the register read multiplexer.

**The VAD is 23 % over its 9 kGE budget in Croc's flow, and within it (8.6 kGE)
when mapped for area.** I expected the clock target to explain the gap, so I
re-ran the whole chip at 50 MHz: the area came out *identical* to the square
micrometre. The lever is the mapping recipe instead. Croc's ABC script (ABC
is the tool that turns logic equations into library gates) does
high-effort *delay* optimization and buffering whatever the clock period. ABC's
default recipe optimizes for area. For the VAD the difference is 3 kGE (35 %).
Whether the area recipe still meets 50 MHz with margin is a Phase 6 timing
question. With the VAD added, the WSH logic is 61.4 kGE, 1.4 kGE over the
60 kGE cap in Croc's flow.

This updates decision D9 for the owner. The options, cheapest first:
1. map the WSH user domain with an area-oriented ABC script (the VAD alone: −3 kGE; likely −25-35 % across WSH if it behaves like the VAD), then check timing at 50 MHz;
2. the Phase 3 signal-engine reductions (constant shifts, no recomputed debug thresholds, narrower coefficients: ~8-12 kGE);
3. a serial squarer in the VAD (one bit per cycle over 16 cycles; ~1-2 kGE);
4. raise the cap by ADR.

## What broke and how we fixed it

1. **A 3-bit sum in the μ-law encoder.** The shift amount `seg + 3` was computed
   at the width of `seg`, 3 bits, so for the three loudest segments 8, 9 and 10
   wrapped to 0, 1 and 2. Lint is silent on this, because the width rule is legal
   SystemVerilog. The first trace failed with "write checksum differs"
   while the final ring contents matched. The wrong words had been overwritten
   on later passes around the ring. That's why the bench checks every write,
   not just the end state. A test of all 65,536 inputs now guards it.
2. **The same encoder, wrong again, in C.** The firmware encoder used `0xFF << seg`
   as the segment end, which is off by one bit for every segment above 0
   (`0x1FE` instead of `0x1FF`). The SoC test failed at byte 0x207 of the ring.
   A host-compiled check of the C code against the model on all inputs is now
   part of the model test suite.
3. **An impossible bus.** The first bench stalled the bus at random for
   unbounded time, so some words were dropped (the overflow path working as
   designed). Real hardware has ~12,500 cycles between words. The bench now
   caps random stalls at 3 cycles, every trace asserts "no BUS_ERR", and
   overflow gets its own directed test.
4. **The first microphone word is empty.** On a fresh chip the I2S receiver
   delivers one all-zero sample before the microphone is first addressed. The
   firmware test now searches for the stream's start in `[0] + audio`.
5. **A proof that needed help.** k-induction first failed on "every address is
   word aligned". The solver started from unreachable states with a misaligned
   shadow base. Adding the facts the design maintains (shadow base aligned,
   shadow size ≥ 4) as extra assertions made the proof go through.
6. **Speed.** The full suite with coverage instrumentation would take ~4 hours
   on one CPU. The bench now splits the traces over three processes (`WSH_VAD_SHARD`),
   merges the per-trace onset results for the accuracy metrics, and measures
   coverage on the quick suite. The routine regression runs the 13-trace suite.

## Questions an engineering leader would ask

**Q: How do we know the hardware detects speech as well as the model?**
It's bit-exact on every Phase 1 audio trace: every frame value and every byte
written to memory match. The accuracy numbers above come from the hardware's own
onsets. What remains is whether synthetic audio stands in for real rooms and
voices. That is a model question, to be answered with recordings, and it applies
equally to model and hardware.

**Q: Why μ-law instead of raw 16-bit audio?**
It halves the memory for the same pre-roll: 512 ms in 8 KiB instead of 256 ms.
Telephone-quality speech is enough for wake-word front ends. A register bit
switches to 16-bit if the AP team disagrees, and the bench tests both.

**Q: What does the ring writer risk for the rest of the chip?**
It is a second bus manager next to the CPU, so a bug could overwrite CPU memory.
Hardware limits every write to the configured ring, and formal proof shows that
holds for any register sequence. The ring defaults to SRAM bank 1, which the
firmware does not use. If software points it at a bad address, the ring stops
and raises an interrupt.

**Q: How quickly does it react, and what is lost?**
Model and hardware detect a 10 dB-SNR onset 36-49 ms after it starts (median)
and ≤ 339 ms (95th percentile). The 512 ms pre-roll covers that, so the AP sees
the start of the word.

**Q: What did it cost?**
8.6-11.6 kGE depending on the synthesis recipe (see Area). The chip's logic grew
from 111.0 to 122.1 kGE in Croc's flow. The area cap question (D9) is now
concrete, with numbers for each option.

**Q: What's left for the owner to decide?**
ADR 0008 items 4 (latch the ring configuration at enable), 6 (overflow drops a
word, errors stop the ring) and 8 (area), plus D9 in `docs/STATUS.md`.
