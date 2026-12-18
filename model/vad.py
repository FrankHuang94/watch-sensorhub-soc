# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""Bit-exact golden model of wsh_vad (voice-activity detector).

Input : 16 kHz, 16-bit signed PCM from wsh_i2s_rx.
Output: per-frame energy (log domain), adaptive noise floor, VAD state,
        onset events (VAD IRQ / host wake).

Per sample (first-order IIR high-pass, fc ~ fs / (2*pi*2**hp_shift) = 160 Hz,
flat above, removes DC, hum and rumble; HP_FRAC fraction bits of state):
  h  += ((x - x_prev) << HP_FRAC) - (h >> hp_shift)                    (s22)
  y   = sat(h >> HP_FRAC, 16)                                          (s16)
  z   = (y + y_prev) >> 1                 2-tap average: zero at 8 kHz  (s16)
        (band ~160 Hz - 4 kHz: cuts hum/rumble and the top half of white noise)
  acc += z * z                            over a 256-sample frame (16 ms)
Per frame (every 256 samples):
  L   = log2_q4(acc)                      Q4 log2 of frame energy       (u10)
        (1 LSB = 1/16 octave = 0.19 dB of energy)
  floor tracking (Q8 = L << 4 precision, nf = nf_acc >> 4):
        first frame: nf_acc = L << 4
        L < nf          : nf_acc += ((L<<4) - nf_acc) >> nf_down   (fast down)
        else, not speech: nf_acc += ((L<<4) - nf_acc) >> (nf_up [+2 if active])
  speech = L >= nf + thr_on  and  L >= l_min
  onset  : on_cnt consecutive speech frames >= n_on  -> active (IRQ on rise)
  release: hang consecutive non-speech frames >= hangover -> inactive

The recursive high-pass is evaluated sample by sample (integer-exact); the
squares and frame sums use numpy int64, which is exact for these widths.

Pre-roll ring (ADR 0004), recorded from the raw input samples x:
  ULAW=1: each sample -> one G.711 mu-law byte; ULAW=0: two bytes (s16 LE)
  bytes are packed little-endian into 32-bit words; every completed word is
  written to RING_BASE + (word offset). RING_WPTR = byte offset of the next byte
  to produce (wraps at RING_SIZE, raising RING_WRAP). RING_ONSET_PTR = RING_WPTR
  right after the last sample of the frame that declared an onset.
  RING_BASE / RING_SIZE are latched when the ring is enabled; the size is
  rounded down to a multiple of 4 (minimum 4).
"""
from dataclasses import dataclass

import numpy as np

from .fxp import asr, check_range, log2_q4

FRAME = 256
HP_FRAC = 4
ULAW_BIAS = 0x84
ULAW_CLIP = 32635
_SEG_END = (0xFF, 0x1FF, 0x3FF, 0x7FF, 0xFFF, 0x1FFF, 0x3FFF, 0x7FFF)


def ulaw_encode(x: int) -> int:
    """ITU-T G.711 mu-law encoder (16-bit linear in, 8-bit code out), integer
    reference algorithm (as in the classic Sun g711.c linear2ulaw)."""
    if x < 0:
        mag, mask = -x, 0x7F
    else:
        mag, mask = x, 0xFF
    if mag > ULAW_CLIP:
        mag = ULAW_CLIP
    mag += ULAW_BIAS
    seg = 0
    while seg < 8 and mag > _SEG_END[seg]:
        seg += 1
    if seg >= 8:                       # cannot happen after clipping; kept for fidelity
        return 0x7F ^ mask
    return ((seg << 4) | ((mag >> (seg + 3)) & 0xF)) ^ mask


def ulaw_encode_np(x: np.ndarray) -> np.ndarray:
    """Vectorized ulaw_encode, bit-identical (tested)."""
    x = np.asarray(x, dtype=np.int64)
    mask = np.where(x < 0, 0x7F, 0xFF)
    mag = np.minimum(np.abs(x), ULAW_CLIP) + ULAW_BIAS
    seg = np.searchsorted(np.array(_SEG_END), mag, side="left")      # first seg_end >= mag
    code = (seg << 4) | ((mag >> (seg + 3)) & 0xF)
    return (code ^ mask).astype(np.int64)


def ulaw_decode(u: int) -> int:
    """G.711 mu-law decoder (for tests and the AP side)."""
    u = ~u & 0xFF
    t = (((u & 0x0F) << 3) + ULAW_BIAS) << ((u & 0x70) >> 4)
    return ULAW_BIAS - t if u & 0x80 else t - ULAW_BIAS


class PrerollRing:
    """Bit-exact model of the wsh_vad ring writer."""

    def __init__(self, base=0x10002000, size=8192, ulaw=True):
        self.base = base & ~3
        self.size = max(4, size & ~3)
        self.ulaw = ulaw
        self.wptr = 0          # byte offset of the next byte to produce
        self.wraps = 0
        self.mem = {}          # word address -> data (final contents)
        self.n_writes = 0
        self.chk = 0           # sum over writes of ((addr ^ data) * index) mod 2^32, index from 1
        self._carry = []       # bytes of the partial word (pack register)

    def _bytes(self, x):
        x = np.asarray(x, dtype=np.int64)
        if self.ulaw:
            return ulaw_encode_np(x)
        u = x & 0xFFFF
        return np.stack([u & 0xFF, u >> 8], axis=1).reshape(-1)

    def push(self, x) -> np.ndarray:
        """Feed raw samples; returns RING_WPTR after each sample (int64 array)."""
        b = self._bytes(x)
        full = np.concatenate([np.array(self._carry, dtype=np.int64), b])
        w0 = self.wptr - len(self._carry)                 # word-aligned offset of full[0]
        m = len(full) // 4
        if m:
            q = full[:4 * m].reshape(m, 4)
            words = q[:, 0] | (q[:, 1] << 8) | (q[:, 2] << 16) | (q[:, 3] << 24)
            offs = (w0 + 4 * np.arange(m, dtype=np.int64)) % self.size
            addrs = self.base + offs
            idxs = np.arange(self.n_writes + 1, self.n_writes + 1 + m, dtype=np.uint64)
            mixed = ((addrs ^ words) & 0xFFFFFFFF).astype(np.uint64)
            self.chk = int((self.chk + int((mixed * idxs).sum(dtype=np.uint64))) & 0xFFFFFFFF)
            self.mem.update(zip(addrs.tolist(), words.tolist()))
            self.n_writes += m
        self._carry = full[4 * m:].tolist()
        step = 1 if self.ulaw else 2
        after = (self.wptr + step * np.arange(1, len(b) // step + 1, dtype=np.int64))
        self.wraps += int((self.wptr + len(b)) // self.size)
        self.wptr = int((self.wptr + len(b)) % self.size)
        return after % self.size

    def push_ref(self, x) -> list:
        """Per-byte reference implementation (slow); used by tests to validate push()."""
        out = []
        step = 1 if self.ulaw else 2
        for v in np.asarray(x, dtype=np.int64).tolist():
            bs = [ulaw_encode(v)] if self.ulaw else [v & 0xFF, (v >> 8) & 0xFF]
            for byte in bs:
                self._carry.append(byte)
                if (self.wptr & 3) == 3:
                    w = sum(c << (8 * k) for k, c in enumerate(self._carry))
                    a = self.base + (self.wptr & ~3)
                    self.n_writes += 1
                    self.chk = (self.chk + ((a ^ w) & 0xFFFFFFFF) * self.n_writes) & 0xFFFFFFFF
                    self.mem[a] = w
                    self._carry = []
                self.wptr += 1
                if self.wptr == self.size:
                    self.wptr = 0
                    self.wraps += 1
            out.append(self.wptr)
        return out


@dataclass
class VadParams:
    hp_shift: int = 4        # IIR high-pass pole 1 - 2**-4 -> fc ~ 160 Hz
    lp2: bool = True         # 2-tap average after the high-pass: zero at 8 kHz
    thr_on: int = 32          # 2 octaves of energy = 6.0 dB above the noise floor
    l_min: int = 320         # absolute floor: log2(E) >= 20 (frame mean square >= 16 LSB^2)
    n_on: int = 2            # consecutive speech frames to declare onset (32 ms)
    hangover: int = 20       # non-speech frames before release (320 ms)
    nf_down: int = 3          # floor falls with tau = 8 frames (tracks ~median, not minimum)
    nf_up: int = 5            # floor rises with tau = 32 frames (0.5 s); x4 slower while active


class VadModel:
    def __init__(self, p: VadParams = VadParams()):
        self.p = p
        self.x_prev = 0
        self.y_prev = 0
        self.h = 0
        self.acc = 0
        self.n = 0
        self.nf_acc = None
        self.active = False
        self.on_cnt = 0
        self.hang = 0
        self.onsets = 0

    def highpass(self, x: np.ndarray) -> np.ndarray:
        k, F = self.p.hp_shift, HP_FRAC
        h, xp, yp = self.h, self.x_prev, self.y_prev
        out = np.empty(len(x), dtype=np.int64)
        lo, hi = -32768, 32767
        for i, v in enumerate(x.tolist()):
            h += ((v - xp) << F) - (h >> k)
            xp = v
            y = h >> F
            y = lo if y < lo else hi if y > hi else y
            out[i] = (y + yp) >> 1 if self.p.lp2 else y
            yp = y
        self.h, self.x_prev, self.y_prev = h, xp, yp
        check_range(h, 23)
        return out

    def frame(self, energy: int) -> dict:
        """Per-frame decision. energy = sum of y^2 over the frame (u39)."""
        p = self.p
        check_range(energy, 39, signed=False)
        L = log2_q4(energy)
        if self.nf_acc is None:
            self.nf_acc = L << 4
        nf = self.nf_acc >> 4
        speech = L >= nf + p.thr_on and L >= p.l_min
        onset = False
        if speech:
            self.on_cnt = min(self.on_cnt + 1, 255)
            self.hang = 0
            if not self.active and self.on_cnt >= p.n_on:
                self.active, onset = True, True
                self.onsets += 1
        else:
            self.on_cnt = 0
            if self.active:
                self.hang += 1
                if self.hang >= p.hangover:
                    self.active, self.hang = False, 0
        # noise floor update (after the decision, with this frame's L)
        if L < nf:
            self.nf_acc += asr((L << 4) - self.nf_acc, p.nf_down)
        elif not speech:
            # slow rise; 4x slower while active so non-stationary noise cannot
            # hold the detector active forever
            self.nf_acc += asr((L << 4) - self.nf_acc, p.nf_up + (2 if self.active else 0))
        check_range(self.nf_acc, 15, signed=False)
        return {"energy": energy, "L": L, "nf": nf, "speech": int(speech),
                "active": int(self.active), "onset": int(onset)}

    def run(self, pcm: np.ndarray):
        """pcm: int16 array. Returns a list of per-frame dicts (incomplete tail dropped)."""
        pe = self.highpass(np.asarray(pcm, dtype=np.int64))
        nfr = len(pe) // FRAME
        e = (pe[:nfr * FRAME].reshape(nfr, FRAME) ** 2).sum(axis=1)
        return [self.frame(int(v)) for v in e]

    # sample-by-sample reference (mirrors RTL one sample per call)
    def step_sample(self, x: int):
        k, F = self.p.hp_shift, HP_FRAC
        self.h += ((x - self.x_prev) << F) - (self.h >> k)
        self.x_prev = x
        y = max(-32768, min(32767, self.h >> F))
        z = (y + self.y_prev) >> 1 if self.p.lp2 else y
        self.y_prev = y
        self.acc += z * z
        self.n += 1
        if self.n == FRAME:
            e, self.acc, self.n = self.acc, 0, 0
            return self.frame(e)
        return None


def run_system(pcm, p: VadParams = VadParams(), ring: PrerollRing = None):
    """VAD + pre-roll ring as wsh_vad implements them. Returns per-frame dicts with
    the frame decision plus `wptr` (ring pointer after the frame's last sample) and
    `onset_ptr` (RING_ONSET_PTR after this frame), and the ring (or None)."""
    pcm = np.asarray(pcm, dtype=np.int64)
    m = VadModel(p)
    frames = m.run(pcm)
    if ring is not None:
        ptrs = ring.push(pcm)
    else:
        ptrs = np.zeros(len(pcm), dtype=np.int64)
    onset_ptr = 0
    for k, f in enumerate(frames):
        f["wptr"] = int(ptrs[FRAME * k + FRAME - 1])
        if f["onset"]:
            onset_ptr = f["wptr"]
        f["onset_ptr"] = onset_ptr
    return frames, ring

