// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Power scenarios (Phase 6, docs/06-synthesis-timing.md), at REAL-TIME rates for a
// 50 MHz chip: AON base tick 1 ms, IMU 50 Hz, PPG 100 Hz, I2S at 16.28 kHz.
// The CPU configures the scenario, starts the AON timer, raises gpio0 (the testbench's
// activity window) at the first compare interrupt, sleeps in wfi until the next one
// WINDOW_MS later, lowers gpio0 and ends. Included by power_s1.c / power_s2.c / power_s3.c, which set
// SCENARIO:
//   1 idle       CPU in wfi, SPI/SE/I2S/VAD clocks gated, AON running
//   2 sensing    + SPI auto-sampling IMU 50 Hz / PPG 100 Hz, signal engine
//   3 listening  + I2S at 16 kHz, VAD, ring writer

#include "config.h"
#include "gpio.h"
#include "uart.h"
#include "util.h"
#include "wsh_hal.h"

#ifndef CLK_MHZ
#define CLK_MHZ 50u // GF180 (ADR 0013): 10
#endif
// SCK half period in cycles for ~1.024 MHz: 24 at 50 MHz (16.28 kHz), 5 at 10 MHz (15.63 kHz)
#define I2S_HALF ((CLK_MHZ * 1000u + 1024u) / 2048u)

#ifndef WINDOW_MS
#define WINDOW_MS 20u // one IMU period, two PPG periods, 325 audio samples
#endif
// The window opens 1 ms after the timer starts, so the IMU read (at 20 ms) and both PPG reads (at 10
// and 20 ms) lie inside it. Until Phase 11 it closed exactly at 20 ms and missed two of the three.
#define WINDOW_START_MS 1u
#define GPIO_OUT        (*(volatile uint32_t *)(GPIO_BASE_ADDR + GPIO_OUT_REG_OFFSET))

static volatile int window_done;

void croc_interrupt_handler(uint32_t cause) {
    if (cause == WSH_IRQ_AON) {
        WSH_AON_IRQ_STATUS = WSH_AON_IRQ_STATUS_CMP_MASK;
        window_done        = 1;
    }
}

static void wait_compare(void) {
    while (!window_done) {
        asm volatile("csrci mstatus, 8" ::: "memory");
        if (!window_done) asm volatile("wfi");
        asm volatile("csrsi mstatus, 8" ::: "memory");
    }
    window_done = 0;
}

int main() {
    uart_init();
    gpio_set_direction(1, 1);
    gpio_enable(1);
    GPIO_OUT     = 0;
    uint32_t clk = 0;
#if SCENARIO >= 2
    clk |= WSH_CLK_SPI | WSH_CLK_SE;
#endif
#if SCENARIO >= 3
    clk |= WSH_CLK_I2S | WSH_CLK_VAD;
#endif
    wsh_clk_enable(clk);
    wsh_periph_keep_awake(0); // Phase 11: UART, GPIO and Croc's timer sleep with the CPU
#if SCENARIO >= 2
    wsh_pins_enable(WSH_PINS_SPI);
    WSH_SE_CTRL = WSH_SE_CTRL_IMU_EN_MASK | WSH_SE_CTRL_PPG_EN_MASK;
    wsh_spi_init(3, 0);
    wsh_spi_auto_config(0, 0xA8, 6, 0);
    wsh_spi_auto_config(1, 0x8C, 2, 1);
    wsh_spi_auto_enable(1, 1);
#endif
#if SCENARIO >= 3
    wsh_pins_enable(WSH_PINS_SPI | WSH_PINS_I2S);
    wsh_vad_start(0x10002000u, 8192u, 1, 0);
    wsh_i2s_init(I2S_HALF - 1, 1, 0);
    wsh_i2s_enable(1);
#endif
    uart_write_flush();
    wsh_aon_init(CLK_MHZ * 1000 - 1, 19, 9); // 1 ms base tick; IMU every 20 ms, PPG every 10 ms
    WSH_AON_CMP    = WINDOW_START_MS;
    WSH_AON_IRQ_EN = WSH_AON_IRQ_EN_CMP_MASK;
    set_interrupt_enable(1, WSH_IRQ_AON);
    wsh_aon_start(SCENARIO >= 2, SCENARIO >= 2);
    wait_compare();
    WSH_AON_CMP = WINDOW_START_MS + WINDOW_MS;
    GPIO_OUT    = 1;
    wait_compare();
    GPIO_OUT = 0;
    wsh_aon_stop();
    return 0;
}
