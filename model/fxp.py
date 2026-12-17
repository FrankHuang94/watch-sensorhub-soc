# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Integer helpers that define the hardware arithmetic of WSH-1.

Every golden model uses only these operations on Python ints, so each line
maps 1:1 onto SystemVerilog:

  asr(x, k)   arithmetic shift right  ==  x >>> k on a signed value (floor)
  sat(x, w)   clamp to signed w-bit   ==  saturating truncation
  usat(x, w)  clamp to unsigned w-bit
  rshr(x, k)  round-half-up shift     ==  (x + (1 << (k-1))) >>> k

Python's >> on negative ints already floors, exactly like SystemVerilog >>>.
Never use / or float() inside a model's step() function.
"""


def asr(x: int, k: int) -> int:
    return x >> k


def rshr(x: int, k: int) -> int:
    return (x + (1 << (k - 1))) >> k if k > 0 else x


def sat(x: int, w: int) -> int:
    lo, hi = -(1 << (w - 1)), (1 << (w - 1)) - 1
    return lo if x < lo else hi if x > hi else x


def usat(x: int, w: int) -> int:
    hi = (1 << w) - 1
    return 0 if x < 0 else hi if x > hi else x


def check_range(x: int, w: int, signed: bool = True) -> int:
    """Assert a value fits its declared register width (catches model bugs)."""
    if signed:
        assert -(1 << (w - 1)) <= x < (1 << (w - 1)), f"{x} overflows s{w}"
    else:
        assert 0 <= x < (1 << w), f"{x} overflows u{w}"
    return x


def log2_q4(e: int) -> int:
    """Piecewise-linear log2 in Q4 (1/16 octave): position of the leading one
    times 16 plus the next 4 bits below it. log2_q4(0) == 0. Hardware: a
    priority encoder plus a 4-bit barrel-shifted slice."""
    if e <= 0:
        return 0
    p = e.bit_length() - 1
    mant = (e << 4 >> p) & 0xF if p < 4 else (e >> (p - 4)) & 0xF
    return (p << 4) | mant


def udiv(num: int, den: int, w: int) -> int:
    """Unsigned integer division as done by a restoring divider; den==0 -> all ones."""
    if den == 0:
        return (1 << w) - 1
    return usat(num // den, w)
