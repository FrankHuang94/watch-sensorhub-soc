# ADR 0006: How WSH peripherals plug into Croc (bus, clocks, pins, reset)

- Status: accepted (Phase 2, 2026-12-17, overnight run). **Owner review requested.**

## Context

Phase 2 adds `wsh_clkctl`, `wsh_pinmux`, `wsh_aon_timer`, `wsh_spi_host` and
`wsh_i2s_rx` to Croc's user domain. Several integration choices weren't fixed by
the brief or the spec, and I made them without the owner, per the overnight-run
instructions. Each is small and reversible, but together they set conventions
that Phases 3-5 follow.

## Decisions

1. **Register bus.** Each block has a flat, single-cycle register port
   (`reg_req/we/addr/wdata/wmask` in, `reg_rdata/err` out, read data
   combinational). One generic adapter, `wsh_obi_reg`, maps Croc's OBI onto it
   with Croc's handshake (gnt = 1, response one cycle later).
   *Why:* blocks have no OBI structs in their ports, so cocotb can drive them
   directly. The protocol logic lives in one place.
   *Alternative:* each block speaks OBI like Croc's `obi_timer` (more code, harder unit tests).

2. **Register offsets come from `docs/regmap.yml`.** `scripts/gen_regmap.py`
   also emits `rtl/wsh/wsh_regs_pkg.sv` (offsets, field positions, reset values),
   so RTL, C header and documentation cannot drift apart. `--check` runs in
   `scripts/run_unit_tests.sh`.

3. **Clock gating granularity.** A gated block runs *entirely* on its gated
   clock. Its bus adapter stays on the free-running clock, so register reads of a
   gated block still return (frozen) values and never hang the CPU. Writes and
   read side effects (FIFO pops, W1C) to a gated block are ignored: **firmware
   must enable a block's clock before configuring it.**
   *Alternative:* split every block into an always-on register file plus a
   gated datapath. Better for power, but twice the clocking complexity. The
   Phase 6 power analysis will show whether the register files matter.

4. **Pins.** The pinmux sits between Croc's GPIO block and the pads. The
   `croc_domain` GPIO outputs now go through `user_domain`, which is a
   `croc_soc.sv` change; the padframe is unchanged. Inputs (MISO, I2S SD)
   use Croc's existing 2-flop synchronized GPIO inputs. The SPI host and I2S
   receiver therefore sample 2 cycles after their own rising SCK edge, which
   needs a half-period of at least 3 clock cycles (`CLKDIV`/`SCK_DIV` < 2 is
   clamped). That caps SPI at clk/6 (8.3 MHz at 50 MHz), above the 5 MHz default.

5. **Watchdog reset.** A watchdog bite sets a 15-cycle stretcher in
   `croc_soc` that only the pad reset can clear, and its output gates the
   input of Croc's `rstgen`. This avoids a loop through asynchronous resets
   (bite flop → reset → bite flop), which static timing tools flag.

6. **Interrupts.** `croc_soc` `NumExternalIrqs` 4 → 6 (fast IRQ lines 4-9,
   mcause 20-25), one line per source as in `docs/regmap.md`. The SE and VAD lines
   are tied to 0 until Phases 3-4.

7. **Sensor device models are abstract.** The IMU/PPG models use a common
   "bit 7 = read, 7-bit address, auto-increment" SPI protocol with
   LSM6DSO-like (IMU, WHO_AM_I = 0x6C) and MAX86141-like (PPG, ID = 0x25) IDs,
   not exact datasheet register maps. The auto-sampler is programmable
   (command byte, byte count, endianness), so a real part needs only register
   values, not RTL changes. MAX86141's two-byte command format would need
   `NBYTES` + a 2-byte command; that is noted as a Phase 5 HAL item.

8. **Firmware memory.** `sw/link.ld` uses only SRAM bank 0 (8 KiB) for code,
   data and stack, keeping bank 1 free for the audio ring (ADR 0002/0004).

## Consequences

- Croc's own tests still pass (7/7 applicable; `test_idma` needs the iDMA build).
- Firmware sees one more rule: enable a block's clock (`wsh_clk_enable`) before
  touching its registers. The HAL documents it.
- Area: see `docs/02-peripherals.md` (synthesis numbers per block).
