# ADR 0005: Enable CVE2's M extension (RV32MSlow) so the core is RV32IMC

- Status: accepted (Phase 1, 2026-12-17); implemented in Phase 2. **Owner review requested.**

## Context

The brief describes the CPU as "CVE2, RV32IMC, unchanged". Reading the imported
Croc shows `rtl/core_wrap.sv` instantiates CVE2 with `RV32M = cve2_pkg::RV32MNone`
(no hardware multiply/divide), and `sw/Makefile` compiles for `rv32i_zicsr`.
CVE2 always decodes compressed (C) instructions. So Croc's core today is
effectively **RV32IC**, and its firmware doesn't use C either.

CLAUDE.md: "Don't modify the core; record any core configuration change in an
ADR." Changing a top-level parameter of the unmodified core is a configuration
change, not a code change.

## Measurement (Yosys, EZ130 8T, same flow as Phase 0)

| Configuration | `core_wrap` local area | Chip total (synthesis) |
|---|---|---|
| RV32MNone (Croc) | 48,921 µm² | 1,405,497 µm² |
| RV32MSlow (multi-cycle mul/div) | 68,327 µm² | 1,424,314 µm² |
| Δ | **+19,406 µm² = +3.4 kGE** | +18,817 µm² |

`RV32MFast` / `RV32MSingleCycle` add a 32×32 multiplier (~8-9 kGE by
extrapolating the 2.1 kGE measured for 16×16) and aren't justified: the hardware
engines do all the DSP.

## Options

1. Keep RV32I(C), no M: smallest. `*`, `/` and `%` in firmware go through libgcc
   soft routines (~30-40 instructions per multiply, hundreds per divide).
2. **RV32MSlow** (chosen): +3.4 kGE (~1 % of chip logic incl. WSH), multiply
   ~33 cycles, divide ~37 cycles; matches the brief's RV32IMC.
3. Fast/single-cycle M: +8-9 kGE for speed we don't need.

## Decision

Set `RV32M = RV32MSlow` in `core_wrap.sv` (parameter only, core RTL untouched)
and compile firmware with `-march=rv32imc_zicsr` (C halves typical instruction
size, which helps the 8 KiB code bank of ADR 0002). Croc's existing tests must
still pass with the new `-march`.

## Consequences

- Firmware code size drops ~20-25 % from C, and UART number formatting and
  any firmware statistics get cheaper.
- The multilib picks `rv32i/ilp32` libgcc for `rv32imc` objects, which is
  ABI-compatible (ilp32). No toolchain change.
- If an area crunch appears in Phase 6, reverting to RV32MNone is a
  one-line change that saves 3.4 kGE.
