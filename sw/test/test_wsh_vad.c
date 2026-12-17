// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Phase 4 SoC test: the I2S microphone model plays noise then speech; the VAD
// runs on the stream without the CPU and its ring writer masters the bus to put
// every sample, mu-law coded, into SRAM bank 1. Checks, against model/vad.py
// (sw/test/wsh_vad_exp.h): the per-frame energy, noise floor and state, the
// onset frame and pointer, the ONSET interrupt line to the core (mip bit 25),
// the HOST_WAKE event, and every ring byte against the C encoder.

#include "config.h"
#include "print.h"
#include "uart.h"
#include "util.h"
#include "wsh_hal.h"
#include "wsh_vad_exp.h"

#define RING_BASE 0x10002000u
#define RING_SIZE 4096u
#define FRAME     256u

static int fail(int code, const char *msg) {
    printf("[WSH] FAIL %x: ", code);
    printf(msg);
    printf("\n");
    uart_write_flush();
    return code;
}

static uint16_t got[WSH_VAD_N_FRAMES][3];

int main() {
    uart_init();
    wsh_clk_enable(WSH_CLK_I2S | WSH_CLK_VAD);
    wsh_pins_enable(WSH_PINS_I2S);
    WSH_PINMUX_WAKE_SRC_EN = WSH_PINMUX_WAKE_SRC_EN_VAD_ONSET_MASK;
    WSH_PINMUX_WAKE_STATUS = 0x1F;

    // the VAD sees the stream from the I2S receiver's first sample on
    wsh_vad_start(RING_BASE, RING_SIZE, 1, WSH_VAD_IRQ_EN_ONSET_MASK);
    wsh_i2s_init(2, 1, 0);
    wsh_i2s_enable(1);

    // after frame k completes, RING_WPTR passes FRAME * (k + 1); the next frame
    // needs another 255 samples, so the registers are stable while we read them
    for (unsigned k = 0; k < WSH_VAD_N_FRAMES; k++) {
        while (WSH_VAD_RING_WPTR < FRAME * (k + 1) + 1)
            ;
        got[k][0] = (uint16_t)WSH_VAD_FRAME_L;
        got[k][1] = (uint16_t)WSH_VAD_NOISE_FLOOR;
        got[k][2] = (uint16_t)WSH_VAD_STATUS;
    }
    uint32_t mip;
    asm volatile("csrr %0, mip" : "=r"(mip));
    uint32_t wptr = wsh_vad_stop();
    wsh_i2s_enable(0);
    printf("[WSH] VAD ran %x frames, RING_WPTR 0x%x, onsets %x\n", WSH_VAD_N_FRAMES, wptr,
           WSH_VAD_ONSET_COUNT);

    // which microphone sample did the VAD start on? (ring bytes vs. the C encoder)
    volatile uint8_t *ring = (volatile uint8_t *)RING_BASE;
    int base = -1;
    for (int b = 0; b < WSH_VAD_N_BASES && base < 0; b++) {
        base = b;
        for (int i = 0; i < 16; i++)
            if (ring[i] != wsh_ulaw_encode(wsh_vad_audio[b + i])) {
                base = -1;
                break;
            }
    }
    if (base < 0)
        return fail(1, "ring start not found in the trace");
    for (unsigned i = 0; i < WSH_VAD_N_FRAMES * FRAME; i++)
        if (ring[i] != wsh_ulaw_encode(wsh_vad_audio[base + i])) {
            printf("[WSH] byte 0x%x: ring 0x%x C 0x%x\n", i, ring[i], wsh_ulaw_encode(wsh_vad_audio[base + i]));
            return fail(2, "ring byte != mu-law(trace)");
        }
    printf("[WSH] ring: 0x%x mu-law bytes match the trace from index %x\n", WSH_VAD_N_FRAMES * FRAME, base);

    for (unsigned k = 0; k < WSH_VAD_N_FRAMES; k++) {
        const uint16_t *e = wsh_vad_exp[base][k];
        if (got[k][0] != e[0] || got[k][1] != e[1] || got[k][2] != e[2]) {
            printf("[WSH] frame %x: L 0x%x/0x%x NF 0x%x/0x%x ST %x/%x\n", k, got[k][0], e[0], got[k][1], e[1],
                   got[k][2], e[2]);
            return fail(3, "frame result != model");
        }
    }
    printf("[WSH] %x frames match model/vad.py (L, noise floor, state)\n", WSH_VAD_N_FRAMES);

    if (WSH_VAD_ONSET_COUNT != 1 || WSH_VAD_RING_ONSET_PTR != FRAME * (WSH_VAD_ONSET_FRAME + 1))
        return fail(4, "onset count/pointer != model");
    if (!(WSH_VAD_IRQ_STATUS & WSH_VAD_IRQ_STATUS_ONSET_MASK) || !(mip & (1u << 25)))
        return fail(5, "ONSET interrupt not pending at the core (mip[25])");
    if (!(WSH_PINMUX_WAKE_STATUS & WSH_PINMUX_WAKE_STATUS_VAD_ONSET_MASK))
        return fail(6, "VAD onset wake event not latched");
    if (WSH_VAD_IRQ_STATUS & WSH_VAD_IRQ_STATUS_BUS_ERR_MASK)
        return fail(7, "ring bus error");
    WSH_VAD_IRQ_STATUS = 0xF;
    asm volatile("csrr %0, mip" : "=r"(mip));
    if (mip & (1u << 25))
        return fail(8, "VAD interrupt still pending after W1C");
    printf("[WSH] onset at frame %x, RING_ONSET_PTR 0x%x, IRQ 25 + HOST_WAKE event seen\n", WSH_VAD_ONSET_FRAME,
           FRAME * (WSH_VAD_ONSET_FRAME + 1));
    printf("[WSH] PASS\n");
    uart_write_flush();
    return 0;
}
