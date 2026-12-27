# Copyright (c) 2026 ETH Zurich and University of Bologna.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Authors:
# - Philippe Sauter <phsauter@iis.ee.ethz.ch>
# - WSH-1 contributors (boot from SPI flash, 2026)
#
# Bootrom for the Croc SoC
# Located at 0x0200_0000
#
# After editing this file run scripts/gen_bootrom.py: it writes the words into bootrom.sv.
#
# Boot flow:
# 0. Read the strap pin gpio31. High: load the program from SPI flash (_flash_boot),
#    then continue at step 3. Low: continue at step 1. No good image: raise gpio28, step 1.
# 1. Enable MSIE, WFI (wait until woken by JTAG via msip)
# 2. Wake: clear msip, disable interrupts
# 3. Clear registers x1, x3-x15 (x2/SP set by SRAM stub)
# 4. Set mtvec to bootrom trap handler
# 5. Read boot address from soc_ctrl, jump there with jalr zero
#    (ra is set to &_eoc so main() returning goes to _eoc)
# 6. _eoc: pack return value, write CORESTATUS, WFI
#
# Trap handling:
# The bootrom trap handler saves/restores caller-saved registers and dispatches
# to user handlers via a function pointer vector table at fixed addresses:
# - 0x1000_0000: j _start (skip table)
# - 0x1000_0004: .word croc_exception_handler (function pointer)
# - 0x1000_0008: .word croc_interrupt_handler (function pointer)
#
# Fixed section offsets (from base 0x0200_0000):
# 0x000  _start                 (WFI trampoline + boot)
# 0x100  _eoc                   (end of computation)
# 0x200  _trap_handler_wrapper  (trap entry, save regs, dispatch)
# 0x300  _trap_exit             (restore regs, mret)
# 0x400  _flash_boot            (load and check the program from SPI flash)

# -----------------------------------------------------------------------------
# Boot source (entry point after reset): strap pin gpio31, high = SPI flash.
# GPIO_IN reads 0 until the pin is enabled as an input; the pin is given back afterwards.
# -----------------------------------------------------------------------------
.section .text
.globl _start
_start:
  lui     s0, 0x03005        # s0 = GPIO base (0x0300_5000)
  lui     t0, 0x80000        # gpio31
  sw      t0, 0x080(s0)      # GPIO_EN: input
  nop                        # let the input register follow the enable
  nop
  lw      t1, 0x100(s0)      # GPIO_IN
  sw      zero, 0x080(s0)
  blt     t1, zero, _flash_boot

# -----------------------------------------------------------------------------
# WFI Trampoline (strap low, or no good image in flash)
# -----------------------------------------------------------------------------
_jtag_wait:
  csrwi   mie, 8       # Enable M-mode software interrupt
1:
  wfi                  # Sleep until interrupt
  csrr    t0, mip      # Only the software interrupt may start a program: a debugger that
  andi    t0, t0, 8    # halts and resumes the core also ends the wfi
  beq     t0, zero, 1b
  lui     t0, 0x02040  # t0 = CLINT base (0x0204_0000)
  sw      zero, 0(t0)  # Clear msip
  csrwi   mie, 0       # Disable all interrupts
  lui     t0, 0x03005  # t0 = GPIO base (0x0300_5000): end the failure signal on gpio28, if any
  sw      zero, 0x080(t0)
  sw      zero, 0x000(t0)
  sw      zero, 0x180(t0)
  lui     t0, 0x03000  # t0 = SOC_CTRL base (0x0300_0000)
  sw      zero, 8(t0)  # Clear CORESTATUS: a boot error must not look like the program's end

_start_program:
# -----------------------------------------------------------------------------
# Register Initialization
# Clear x1, x3-x15. Skip x2 stack pointer, set by main sw (needs SRAM size)
# -----------------------------------------------------------------------------
# addi    x1,  zero, 0 # x1 is ra, used later, so we can skip clearing it
# addi    x2,  zero, 0 # x2 is sp, set by SRAM stub, so we can skip clearing it
  addi    x3,  zero, 0
  addi    x4,  zero, 0
# addi    x5,  zero, 0 # x5 is t0, used later, so we can skip clearing it
  addi    x6,  zero, 0
  addi    x7,  zero, 0
  addi    x8,  zero, 0
  addi    x9,  zero, 0
  addi    x10, zero, 0
  addi    x11, zero, 0
  addi    x12, zero, 0
  addi    x13, zero, 0
  addi    x14, zero, 0
  addi    x15, zero, 0

# -----------------------------------------------------------------------------
# CSR Initialization
# Set mtvec to bootrom trap handler
# -----------------------------------------------------------------------------
  la      t0, _trap_handler_wrapper
  csrw    mtvec, t0

# -----------------------------------------------------------------------------
# Boot software
# Read address from soc_ctrl register and jump
# -----------------------------------------------------------------------------
  lui     t0, 0x03000  # t0 = SOC_CTRL base (0x0300_0000)
  lw      t0, 0(t0)    # t0 = boot address (BOOTADDR register)
  la      ra, _eoc     # ra = &_eoc (return address for main)
  jalr    zero, 0(t0)  # Jump to boot address (rd=zero, ra preserved)

# -----------------------------------------------------------------------------
# End of Computation (_eoc)
# Reached when main() returns (via ra set above)
# Pack return value and write to CORESTATUS register
# -----------------------------------------------------------------------------
.org 0x100
.globl _eoc
_eoc:
  slli    t0, a0, 1    # Shift return code left by 1
  ori     t0, t0, 1    # Set bit 0 (EOC flag)
  lui     t1, 0x03000  # t1 = SOC_CTRL base (0x0300_0000)
  sw      t0, 8(t1)    # Write to CORESTATUS (offset 0x08)
  wfi                  # Halt

# -----------------------------------------------------------------------------
# Trap Handler Wrapper
# Saves caller-saved registers, reads mcause,
# dispatches to interrupt/exception handler in SRAM via function pointer table
# -----------------------------------------------------------------------------
.org 0x200
_trap_handler_wrapper:
  addi    sp, sp, -80
  sw      ra, 72(sp)
  sw      t0, 64(sp)
  sw      t1, 56(sp)
  sw      t2, 48(sp)
  sw      a0, 40(sp)
  sw      a1, 32(sp)
  sw      a2, 24(sp)
  sw      a3, 16(sp)
  sw      a4,  8(sp)
  sw      a5,  0(sp)

  # Read trap cause
  # mcause[31] == 1 -> Interrupt
  # mcause[31] == 0 -> Exception
  lui     t0, 0x10000  # t0 = SRAM base (0x1000_0000)
  csrr    a0, mcause
  blt     a0, zero, _handle_interrupt

  # Exception: call handler via SRAM vector table
  lw      t1, 4(t0)    # t1 = *(0x1000_0004)
  jalr    ra, 0(t1)    # Call exception handler
  j       _trap_exit

# -----------------------------------------------------------------------------
# Interrupt Handler
# Strips mcause MSB to get interrupt ID, dispatches to user handler in SRAM
# -----------------------------------------------------------------------------
_handle_interrupt:
  slli    a0, a0, 1    # Strip MSB (shift left)
  srli    a0, a0, 1    # Restore (shift right) -> a0 = interrupt ID
  lw      t1, 8(t0)    # t1 = *(0x1000_0008)
  jalr    ra, 0(t1)    # Call interrupt handler
  j       _trap_exit

# -----------------------------------------------------------------------------
# Trap Exit
# Restore caller-saved registers and return from trap
# -----------------------------------------------------------------------------
.org 0x300
_trap_exit:
  lw      ra, 72(sp)
  lw      t0, 64(sp)
  lw      t1, 56(sp)
  lw      t2, 48(sp)
  lw      a0, 40(sp)
  lw      a1, 32(sp)
  lw      a2, 24(sp)
  lw      a3, 16(sp)
  lw      a4,  8(sp)
  lw      a5,  0(sp)
  addi    sp, sp, 80
  mret

# -----------------------------------------------------------------------------
# Boot from SPI flash (WSH-1 Phase 10, ADR 0014)
# The flash shares SCK/MOSI/MISO (gpio20-22) with the sensors and has its own select
# on gpio19. The pins are driven as plain GPIOs, SPI mode 0; the sensor selects
# (gpio23, gpio24) are held inactive.
#
# Image at flash address 0 (scripts/make_flash_image.py), 32-bit words, first bit = bit 31:
#   marker 0x57534831 ("WSH1"), program length in bytes, start address, program, CRC-32.
# The CRC (polynomial 0x04C11DB7, start value all ones, no reflection, no final inversion)
# covers everything before it, so running it over the whole image leaves 0.
#
# Three attempts; then CORESTATUS = 0xB007_00n0 and the core waits for JTAG:
#   n = 1 no flash answers, 2 flash is empty, 3 not a WSH-1 image, 4 bad length, 5 bad checksum
# and gpio28 (HOST_WAKE) is driven high to tell the watch's main processor (D30). It stays high
# until a debugger starts a program or the chip is reset.
# Nothing is started before the checksum of the whole image is right.
#
# s0 GPIO base     s1 SCK mask        a0 shift data    a1 bits left     a2 CRC
# a3 polynomial    a4 SRAM pointer    a5 bytes left    t2 pins with the flash selected
# gp start address, then the pins to drive high after boot     tp attempts left     t0, t1 scratch
# -----------------------------------------------------------------------------
.org 0x400
_flash_boot:
  lui     s1, 0x00100        # gpio20
  lui     t2, 0x01800        # gpio23, gpio24 high; gpio19-21 low
  li      a3, 0x04C11DB7
  li      tp, 3
  lui     t0, 0x01880        # all selects inactive ...
  sw      t0, 0x180(s0)      # GPIO_OUT
  lui     t0, 0x01B80        # ... before gpio19, 20, 21, 23, 24 start driving
  sw      t0, 0x000(s0)      # GPIO_DIR
  lui     t0, 0x01F80        # and gpio22 is an input
  sw      t0, 0x080(s0)      # GPIO_EN

_flash_try:
  # Wake the flash (the program may have put it into power-down), then give it time:
  # 32768 x 4 cycles = 2.6 ms at 50 MHz, also enough after power-up
  lui     a0, 0xAB000
  li      a1, 8
  jal     ra, _flash_send
  lui     t0, 0x01880
  sw      t0, 0x180(s0)      # deselect
  lui     t0, 0x00008
2:
  addi    t0, t0, -1
  bne     t0, zero, 2b

  # Is there a flash? Its ID (3 bytes) is neither all zeros nor all ones
  lui     a0, 0x9F000
  li      a1, 8
  jal     ra, _flash_send
  li      a0, 0
  li      a1, 24
  jal     ra, _flash_recv
  lui     t0, 0x01880
  sw      t0, 0x180(s0)      # deselect
  li      t1, 0x10
  slli    a0, a0, 8
  srai    a0, a0, 8
  addi    a0, a0, 1          # 1 or 0: no flash
  sltiu   a0, a0, 2
  bne     a0, zero, _flash_fail

  # Read from address 0
  lui     a0, 0x03000
  li      a1, 32
  jal     ra, _flash_send
  li      a2, -1             # CRC start value
  jal     ra, _flash_recv32  # marker
  li      t1, 0x20
  addi    t0, a0, 1
  beq     t0, zero, _flash_fail
  li      t1, 0x30
  li      t0, 0x57534831
  bne     a0, t0, _flash_fail
  jal     ra, _flash_recv32  # length: 4 to 16384 bytes, whole words
  addi    a5, a0, 0
  li      t1, 0x40
  andi    t0, a5, 3
  bne     t0, zero, _flash_fail
  addi    a0, a5, -4
  lui     t0, 0x00004
  bgeu    a0, t0, _flash_fail
  jal     ra, _flash_recv32  # start address
  addi    gp, a0, 0
  lui     a4, 0x10000        # SRAM base
3:
  jal     ra, _flash_recv32
  sw      a0, 0(a4)
  addi    a4, a4, 4
  addi    a5, a5, -4
  bne     a5, zero, 3b
  jal     ra, _flash_recv32  # checksum
  li      t1, 0x50
  bne     a2, zero, _flash_fail

  # Good image: hand its start address to the common start-up code
  lui     t0, 0x03000        # SOC_CTRL base
  sw      gp, 0(t0)          # BOOTADDR
  li      gp, 0              # release all pins
  lui     ra, %hi(_start_program)
  addi    ra, ra, %lo(_start_program)
  j       _flash_release

_flash_fail:                 # t1 = error code << 4
  lui     t0, 0x01880
  sw      t0, 0x180(s0)      # deselect
  addi    tp, tp, -1
  bne     tp, zero, _flash_try
  lui     t0, 0xB0070
  add     t0, t0, t1
  lui     t1, 0x03000        # SOC_CTRL base
  sw      t0, 8(t1)          # CORESTATUS
  lui     gp, 0x10000        # gpio28 (HOST_WAKE): keep it high
  lui     ra, %hi(_jtag_wait)
  addi    ra, ra, %lo(_jtag_wait)

_flash_release:              # drive only the pins in gp (none after a good boot: the GPIO block
  lui     t0, 0x01880        # is back in its reset state), then return to ra
  sw      t0, 0x180(s0)      # deselect
  sw      gp, 0x080(s0)      # GPIO_EN first: the flash pins are not driven any more
  sw      gp, 0x000(s0)      # GPIO_DIR: gpio28 low ...
  sw      gp, 0x180(s0)      # ... then high, one clean edge
  jalr    zero, 0(ra)

# Send the top a1 bits of a0, first bit = bit 31. Selects the flash; leaves it selected.
_flash_send:
  srli    t0, a0, 31
  slli    t0, t0, 21         # MOSI
  or      t0, t0, t2
  sw      t0, 0x180(s0)      # SCK low, data out
  slli    a0, a0, 1
  addi    a1, a1, -1
  sw      s1, 0x200(s0)      # GPIO_TOGGLE: SCK high, the flash samples
  nop                        # keep the clock high for about as long as low
  nop
  sw      s1, 0x200(s0)      # SCK low
  bne     a1, zero, _flash_send
  jalr    zero, 0(ra)

# Receive a1 bits into a0 (first bit ends up highest) and run them through the CRC in a2.
# GPIO_IN lags the pin by 4 cycles; the flash drove this bit when SCK fell in the previous round.
_flash_recv32:
  li      a1, 32
_flash_recv:
  addi    a1, a1, -1
  sw      s1, 0x200(s0)      # SCK high
  lw      t0, 0x100(s0)      # GPIO_IN
  sw      s1, 0x200(s0)      # SCK low: the flash puts out the next bit
  slli    t0, t0, 9          # MISO (gpio22) to bit 31
  srli    t1, t0, 31
  slli    a0, a0, 1
  or      a0, a0, t1
  xor     t0, t0, a2
  slli    a2, a2, 1
  bge     t0, zero, 4f
  xor     a2, a2, a3
4:
  bne     a1, zero, _flash_recv
  jalr    zero, 0(ra)
