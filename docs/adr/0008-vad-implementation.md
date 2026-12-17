# ADR 0008: VAD and pre-roll ring writer: implementation details

- Status: accepted (Phase 4, 2026-12-17). **Owner review requested** for items 4, 6 and 8.

## Context

ADR 0003 kept the voice-activity detector (VAD) as its own block, and ADR 0004
put a ring-buffer writer inside it on the user domain's OBI manager port (the
"pre-roll" recorder). Phase 4 implements `rtl/wsh/wsh_vad.sv` bit-exactly against
`model/vad.py`, and had to settle details the spec left open. The model was
extended first (`ulaw_encode`, `PrerollRing`, `run_system`), so every choice
below is also written down as executable Python.

## Decisions

1. **One sample per cycle, three pipeline stages, no FSM.** S1 = high-pass +
   2-tap average + ring packing; S2 = square and accumulate (one 16 × 16
   squarer); S3 = at the end of each 256-sample frame, log2 energy, noise floor,
   speech/onset/hangover. A sample at 16 kHz arrives every 3,125 cycles at
   50 MHz, so the block is idle > 99.9 % of the time and its clock can be gated
   between samples later (Phase 6). *Alternative:* a serial shift-add squarer
   (16 cycles/sample) saves the multiplier's area; see item 8.
2. **The ring records the raw microphone sample, not the filtered one.** The
   application processor (AP) runs its own wake-word front end and wants the
   original audio. The high-pass filter only serves the energy detector.
3. **Ring layout.** Bytes (one μ-law byte, or two little-endian PCM bytes per
   sample) are packed little-endian into 32-bit words. A word is written to
   `RING_BASE + (byte offset of its first byte)` when it is complete.
   `RING_WPTR` is the byte offset of the next byte, wrapping at `RING_SIZE`.
   `RING_ONSET_PTR` latches `RING_WPTR` right after the last sample of the
   onset frame. So the AP reads the pre-roll backwards from `RING_ONSET_PTR`.
4. **Configuration is latched when RING_EN goes 0 → 1.** Base, size (rounded
   down to a multiple of 4, minimum 4) and the μ-law/PCM mode are copied into
   shadow registers and the write pointer restarts at 0. Software can rewrite
   `RING_BASE`/`RING_SIZE` at any time without corrupting a running ring.
   Formal proof R1-R5 (k-induction) shows the pointer stays inside the ring and
   every address is word aligned and inside `[base, base + size)` for any
   register sequence. *Cost:* 3 × 16-34 flops (~0.4 kGE).
5. **Bus protocol: one word of buffering, one outstanding write.** The writer
   holds at most one word waiting for grant and one in flight. A new word every
   4 samples (μ-law) or 2 samples (PCM) means one write every 12,500 or 6,250
   cycles, against a bus latency of a few cycles: the buffer can only overflow if
   the crossbar stalls the user manager for thousands of cycles.
6. **Errors stop the ring; overflows drop a word.** An error response (address
   not in SRAM) clears `CTRL.RING_EN`, stops the ring and raises `BUS_ERR`. A word
   that completes while the previous one is still waiting is dropped and also
   raises `BUS_ERR`, but the ring keeps running, so the pointer arithmetic stays
   right and only that word of audio is stale.
   *Alternative:* stall the VAD. Rejected: the detector must never lose samples.
7. **Stopping.** Clearing `RING_EN` discards the bytes of a partly filled word
   (at most 3 samples, 0.2 ms). Firmware must stop the ring before it gates
   `clk_vad`, or a write in flight would never see its response; the HAL's
   `wsh_vad_stop()` does that.
8. **Area (D9 follow-up): accept 11.1 kGE for now, decide in Phase 6.** In
   Croc's flow the VAD adds 11.1 kGE (budget 9) and the WSH logic reaches
   61.4 kGE (cap 60). The same block is 8.6 kGE with ABC's area-oriented
   mapping script instead of Croc's delay-oriented one; the clock target makes
   no difference (whole chip at 50 MHz: identical area). Levers, in order:
   area-oriented mapping for the user domain (needs a timing check at 50 MHz),
   the Phase 3 signal-engine reductions, a serial squarer here (~1-2 kGE).
   The debug-only `dbg_*` ports cost nothing: they are unconnected in the SoC
   and synthesis removes them. Numbers: `docs/04-vad.md` §Area.
9. **The first I2S word is empty.** The receiver delivers one all-zero sample
   before the microphone is first addressed by WS. The firmware test treats the
   stream as `[0] + audio` and finds the start by matching ring bytes. This
   costs the detector nothing: a zero sample adds zero energy.

## Verification (Phase 3 patterns)

- cocotb `tb/cocotb/vad`: every frame (energy, L, noise floor, speech, active,
  onset, write pointer, onset pointer) and every ring write (address-data
  checksum over all writes, then the final ring contents) equal the model on
  all 129 Phase 1 audio traces. Run with μ-law and PCM, ring sizes 1,002-8,192
  bytes, sample periods 3-6 cycles and random bus stalls. The onset metrics
  are computed from the RTL's own onsets. Directed tests cover all 65,536 μ-law
  inputs, saturation, registers and soft reset, wrap, bus error, overflow,
  restart, minimum size, and changing thresholds mid-stream.
- Formal `formal/vad.sby`: ring-pointer safety and the OBI rules (request held
  until grant, at most one outstanding) proven by k-induction.
- SoC `sw/test/test_wsh_vad.c`: the CPU checks 7 frames, 1,792 ring bytes, the
  onset frame/pointer, the interrupt at the core (`mip[25]`) and the HOST_WAKE
  event against `model/vad.py`.
