# ADR 0014: Boot from SPI flash

- Status: accepted (Phase 10, 2026-12-25). Implements D25 and D26, approved with `docs/10-v2-plan.md`; replaces the proposal in ADR 0012 item 5.

## Context

v1.0 and v1.1 wait for a JTAG debugger after power-up and after a watchdog reset. A product has no debugger.

## Decisions

1. **The boot ROM reads the flash by toggling GPIO pins.** 125 more instructions, no new hardware block. *Rejected:* `wsh_spi_host`: every manual transfer
   selects the motion or the heart-rate sensor, so it would need a third select, a pinmux change and new register bits. It would be up to 3× faster on the wire, but
   boot time is already well inside the target.
2. **Strap on gpio31, read once after reset.** High: flash. Low: JTAG wait, as in v1. The ROM enables the pin's input, reads it and restores the register.
3. **The same path after a watchdog reset.** The program is reloaded, because a crash may have damaged the copy in SRAM. SRAM bank 1 is not overwritten by images up to 8 KB, so firmware can leave notes there.
4. **Image:** marker "WSH1", length, start address, program, CRC-32; 32-bit words, most significant byte first (`scripts/make_flash_image.py`). The checksum covers the
   header too: a damaged start address would otherwise run bad code. The length is range-checked *before* it is used, because it limits what gets written. The CRC is the
   non-reflected kind (CRC-32/MPEG-2), which takes bits in the order SPI delivers them.
5. **Three attempts, then an error code and the JTAG wait.** `CORESTATUS` = `0xB007_00n0`: 1 no flash, 2 empty, 3 not our image, 4 bad length, 5 bad checksum. Bit 0 stays 0, because 1 there means "program finished".
   "No flash" is decided by the chip's ID command, since a missing and an empty flash can both read as all ones.
6. **Each attempt starts with "release from power-down" and a wait of 131,000 cycles** (2.6 ms at 50 MHz): firmware may have put the flash to sleep before a watchdog reset, and a flash needs time after power-up.
7. **Only the software interrupt starts a program.** v1's boot ROM left its sleep for any reason, including a debugger that halts and resumes the CPU. After a failed boot, SRAM may hold a damaged image, so the ROM now
   checks the interrupt and goes back to sleep otherwise. When JTAG does start a program, the ROM first clears the error code.
8. **Reset cause:** one flip-flop in `croc_soc`, set by a watchdog bite and cleared only by the reset pin, read at `AON.RST_CAUSE`. These are the only two reset sources, so one bit is complete.
9. **`scripts/gen_bootrom.py` writes the ROM words from `bootrom.S`,** and the unit tests check that they match. Before any change it reproduced Croc's 64 words exactly.

## Consequences

- The board needs pull-ups on gpio19, gpio23 and gpio24 (chip selects float until something drives them) and a fixed level on gpio31.
- The checksum finds accidents, not attackers: anyone who can write the flash can run code. Signed images are outside v2.
- The watchdog is off until firmware starts it, so a program that passes the checksum but hangs before that point needs a power cycle.
- The error code is visible over JTAG only.

## Amendment, Phase 13 (D30, approved by the owner 2026-12-27)

After the third failed attempt the boot ROM drives gpio28 (`HOST_WAKE`) high as a plain GPIO output and keeps it high until a debugger starts a program or the chip is reset. Six instructions.

- **A level, not a pulse:** the watch processor may still be asleep or starting, and cannot miss a level. A working hub releases the pin within about a second, so a pin that stays high right after reset, with nothing on the UART, means "no valid program". The watch can then rewrite the flash and reset the hub.
- **Clean edge:** the ROM enables the pin low first, then sets it high. It is never driven during a good boot.
- *Rejected:* a UART line. It could carry the error code, but the baud rate depends on the board's clock, which the ROM does not know.
- +0.9 kGE.
