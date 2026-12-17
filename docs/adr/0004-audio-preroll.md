# ADR 0004: Audio pre-roll via a dedicated ring-buffer writer, not Croc's iDMA

- Status: accepted (Phase 1, 2026-12-17); RTL in Phase 4

## Context

When the VAD flags speech onset, the application processor (AP) wakes and runs
a wake-word model. The model needs the audio from *before* the onset, because
the VAD fires 50-280 ms after speech starts (golden model, p50/p95 at 10 dB SNR,
`docs/01-model-results.md`). So WSH-1 must continuously record the last ~0.5 s of
audio into SRAM without waking its own CPU.

Data rate: 16 kHz × 16 bit = 32 KB/s (16 KB/s as 8-bit μ-law).

## Options

| Option | Area | CPU wake-ups | Notes |
|---|---|---|---|
| A. CPU copies samples from the I2S FIFO | 0 | FIFO watermark IRQ every 4-8 samples = **2-4 kHz** | CPU never sleeps; defeats the product |
| B. Croc's iDMA (`iDMAEnable = 1`) | **+15.9 kGE** measured (iDMA 13.7 kGE + 2 extra crossbar managers; synthesis 1.405 → 1.496 mm² incl. pads) | one reprogramming per block: every 32-64 ms (512-1024 B transfers) = **16-31 Hz** | iDMA does linear transfers; a ring needs the CPU to re-arm it at each wrap or block |
| **C. Ring writer inside `wsh_vad`** on the user domain's existing OBI manager port (`user_mgr_obi_req_o`, tied to 0 in Croc today) | **~1.5 kGE** (estimate: 16-bit write pointer, 32-bit pack register, G.711 μ-law encoder ~0.3 kGE, OBI request FSM) | **zero** | writes one 32-bit word per 4 μ-law samples = 4 kHz, i.e. one bus write every 12,500 cycles |

## Decision

**Option C.** `wsh_vad` packs samples (default 8-bit G.711 μ-law, optional
16-bit PCM) into 32-bit words and writes them round-robin into a ring at
`RING_BASE`/`RING_SIZE` (default: all of SRAM bank 1, 8 KiB = 512 ms μ-law,
ADR 0002). At each onset it latches the write pointer (`RING_ONSET_PTR`) and
raises the VAD IRQ and HOST_WAKE. The AP (or the CPU) then reads the ring
backwards from that pointer. iDMA stays disabled (`iDMAEnable = 0`), saving
~16 kGE.

μ-law over PCM: it halves memory for 0.5 s of pre-roll. Its ~38 dB SNR (about
13-bit-linear quality for speech) is the telephony standard and fine for
wake-word front ends. A register bit selects 16-bit PCM if the AP prefers it,
at 256 ms of pre-roll.

## Consequences

- `user_domain.sv` drives `user_mgr_obi_req_o` (one manager) from `wsh_vad`.
  Croc's crossbar already connects that port to the SRAM banks (Phase 2 checks
  `XbarConnectivity`).
- Bus errors (bad `RING_BASE`) raise `VAD.IRQ_STATUS.BUS_ERR` and stop the ring.
- A bit-exact μ-law encoder joins `model/vad.py` in Phase 4 (G.711 is itself
  integer-defined).
- If a future product needs DMA for other peripherals, iDMA can be re-enabled
  then; this decision doesn't block it.
