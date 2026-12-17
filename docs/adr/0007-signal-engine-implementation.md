# ADR 0007: Signal-engine implementation details and verification approach

- Status: accepted (Phase 3, 2026-12-17, overnight run). **Owner review requested** for items 3 and 5.

## Context

ADR 0003 chose one shared datapath for the IMU and PPG channels. Phase 3
implements it bit-exactly against `model/engine.py`, `model/activity.py` and
`model/ppg.py`, and had to settle details the spec left open.

## Decisions

1. **Schedule.** A sample flows IDLE → DC → 8 × MAC → PEAK → (DIV) → FIN: 12
   cycles, or 36 when a PPG beat updates BPM through the 24-cycle restoring
   divider. Samples arrive every 20 ms (1,000,000 cycles at 50 MHz), so the
   engine is busy ~0.002 % of the time. Any faster scheme would only cost area.
2. **Shared hardware vs context.** Shared: the 18 × 12 multiplier, the DC/round/
   saturate logic, the peak detector, the FSM. Per channel (`ch_ctx_t`): DC
   accumulator, 8-tap delay line, trough/candidate/age/since/envelope; plus each
   channel's own post-processing state (step qualification + wrist raise for IMU;
   pair averaging, IBI lock, BPM for PPG). Formal property F1 proves processing one
   channel never changes the other channel's context or state.
3. **Overrun policy: keep the newest sample.** Each channel has a one-sample
   input buffer. If a second sample arrives while one is still pending, the
   pending one is overwritten and `IMU_OVF`/`PPG_OVF` is raised (formal F3).
   Never expected at 50/100 Hz.
   *Alternative:* keep the oldest. For a pedometer, the newest data is more useful.
4. **Live configuration.** Coefficients and thresholds are read directly from the
   registers (no shadow copies, saving ~200 flops). Rule: change them between
   samples (`STATUS.BUSY = 0`) or with the channel disabled. Verified by the
   "coefficient change mid-stream" test.
5. **Clock gates open during reset** (change to `wsh_clkctl`, Phase 2 block). The
   SoC test showed gated blocks never reset in RTL simulation, because their clock was
   off and the reset had no edge. Silicon flops reset asynchronously, but gate-level
   simulation and any synchronous-reset logic would behave like the RTL sim.
   Holding the gates open while `rst_ni` is low makes reset robust everywhere, at the
   cost of a few cycles of clock activity during reset.
6. **CLEAR is a request.** Writing `CLEAR` while busy is latched and applied at the
   next idle cycle. A sample arriving in that same cycle is kept.
7. **Debug trace port.** The block exposes every intermediate stage (`dbg_*`) for
   the bit-exact bench. In the SoC these outputs are unconnected and synthesis
   removes them, along with the logic that only feeds them.
8. **Verification approach.**
   - *Bit-exact:* the bench replays every trace of the Phase 1 evaluation suite
     with IMU and PPG interleaved (10 % same-cycle arrivals, random gaps), and
     compares 13 IMU / 15 PPG stage values per sample with the model.
   - *Formal:* properties are immediate assertions over hand-registered past values
     inside `ifdef FORMAL` (the most portable form for SymbiYosys through
     yosys-slang). Proofs use k-induction, so they are **unbounded**. The latency
     property needed helper invariants tying the busy counter to the FSM position.
   - *Coverage:* Verilator line coverage. One unreachable `default` branch is
     excluded with a justification comment.

## Consequences

- Area (synthesis): ≈ 37.6 kGE, ~18 kGE over the Phase 1 estimate; reduction options and decision D9 in `docs/03-signal-engine.md` and `docs/STATUS.md`.
- Firmware: change filter configuration only when the engine is idle; read
  `STATUS.PPG_LOCKED` to know whether `PPG_BPM` is current.
