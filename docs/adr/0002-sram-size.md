# ADR 0002: SRAM size: 16 KiB in two 8 KiB banks

- Status: accepted (Phase 1, 2026-12-17); implemented in Phase 2/5
- Context owner: spec `docs/01-spec.md` §5 (memory map)

## Context

Croc ships 4 KiB of SRAM: 2 banks × 512 words × 32 bit, each bank one
`RM_IHPSG13_1P_512x32` macro. WSH-1 needs room for:

| Use | Size | Source of the number |
|---|---|---|
| Firmware code + data (`sw/wsh/hub.c`, drivers for 7 blocks, IRQ handlers, UART reports) | ~5-7 KiB | Croc's `helloworld` is 2.3 KB and each Croc test 2.4-2.7 KB of rv32i `-Os` code; we budget ~3× for the hub firmware |
| Stack | 1 KiB | |
| Audio pre-roll ring (ADR 0004) | ≥ VAD onset latency + margin | Golden model: p95 onset latency 0.17-0.28 s at 10 dB SNR (`docs/01-model-results.md`); a wake-word model wants the word start, so ≥ 0.5 s |

At 16 kHz, 0.5 s of audio is 16 KiB as 16-bit PCM or **8 KiB as 8-bit μ-law**.

## Options (IHP SRAM macros, areas from the Liberty files)

`ihp13/tc_sram_impl.sv` already maps 32-bit banks of 512, 1024 and 2048 words onto
macros, so only `croc_pkg::SramBankNumWords` changes.

| Total | Banks × words | Macro per bank | Macro area (2 banks) | Δ vs Croc | Pre-roll left (μ-law) |
|---|---|---|---|---|---|
| 4 KiB (Croc) | 2 × 512 | 512x32, 416.6 × 191.3 µm | 0.159 mm² | — | none |
| 8 KiB | 2 × 1024 | 512x64, 784.5 × 191.3 µm | 0.300 mm² | +0.141 mm² | ~0.1 s |
| **16 KiB** | **2 × 2048** | **1024x64, 784.5 × 336.5 µm** | **0.528 mm²** | **+0.368 mm²** | **0.5 s (8 KiB, bank 1)** |
| 32 KiB | 4 × 2048 | 1024x64 | 1.056 mm² | +0.897 mm² | 1.5 s |

Phase 0 measured a core of 1394 × 1394 µm (1.94 mm²) at 26 % utilization. Adding
16 KiB of SRAM plus the WSH logic budget (≤ 60 kGE ≈ 0.34 mm², see spec §10) gives
≈ 0.35 + 0.34 + 0.53 = **1.22 mm² ≈ 63 % of the core**: tight but routable, and the
die stays 2.0 × 2.0 mm. 32 KiB would put the core near 90 %, which would force a
bigger die (more cost, ADR) for audio we don't need.

The 784 µm-wide macros no longer fit side by side under the top pad row
(2 × 784 > 1394 µm), so Phase 7 stacks them along one edge of the core
(2 × 336 µm tall).

## Decision

**16 KiB: 2 banks × 2048 words × 32 bit** (`SramBankNumWords = 2048`).
- Bank 0 (`0x1000_0000`-`0x1000_1FFF`): firmware code, data and stack.
- Bank 1 (`0x1000_2000`-`0x1000_3FFF`): the VAD pre-roll ring (8 KiB = 512 ms
  μ-law, or 256 ms of 16-bit PCM). The ring writer and the CPU's instruction
  fetch then use different banks, so the 4 kHz ring writes never stall the core.

## Consequences

- SRAM area +0.368 mm² (×3.3); utilization ~63 % at the same die.
- `sw/link.ld` grows to 16 KiB and must keep code/stack in bank 0.
- SRAM leakage scales with bits; Phase 6 reports it per scenario.
- Changing banks is cheap until Phase 7 floorplanning; after that it's an ADR.
