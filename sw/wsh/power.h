// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Power scenarios (Phase 6, docs/06-synthesis-timing.md), at REAL-TIME rates for a
// 50 MHz chip: AON base tick 1 ms, IMU 50 Hz, PPG 100 Hz, I2S at 16.28 kHz.
// The CPU configures the scenario, raises gpio0 (the testbench's activity
// window), sleeps in wfi until the AON compare interrupt WINDOW_MS later, lowers
// gpio0 and ends. Included by power_s1.c / power_s2.c / power_s3.c, which set
// SCENARIO:
//   1 idle       CPU in wfi, SPI/SE/I2S/VAD clocks gated, AON running
//   2 sensing    + SPI auto-sampling IMU 50 Hz / PPG 100 Hz, signal engine
//   3 listening  + I2S at 16 kHz, VAD, ring writer

#include "config.h"
#include "gpio.h"
#include "uart.h"
#include "util.h"
#include "wsh_hal.h"

#ifndef WINDOW_MS
#define WINDOW_MS 20u // one IMU period, two PPG periods, 325 audio samples
#endif
#define GPIO_OUT (*(volatile uint32_t *)(GPIO_BASE_ADDR + GPIO_OUT_REG_OFFSET))

static volatile int window_done;

void croc_interrupt_handler(uint32_t cause) {
    if (cause == WSH_IRQ_AON) {
        WSH_AON_IRQ_STATUS = WSH_AON_IRQ_STATUS_CMP_MASK;
        window_done        = 1;
    }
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
    wsh_i2s_init(23, 1, 0); // SCK = 50 MHz / 48 = 1.04 MHz, fs = 16.28 kHz
    wsh_i2s_enable(1);
#endif
    wsh_aon_init(49999, 19, 9); // 1 ms base tick at 50 MHz; IMU every 20 ms, PPG every 10 ms
    WSH_AON_CMP    = WINDOW_MS;
    WSH_AON_IRQ_EN = WSH_AON_IRQ_EN_CMP_MASK;
    set_interrupt_enable(1, WSH_IRQ_AON);
    GPIO_OUT = 1;
    wsh_aon_start(SCENARIO >= 2, SCENARIO >= 2);
    while (!window_done) {
        asm volatile("csrci mstatus, 8" ::: "memory");
        if (!window_done) asm volatile("wfi");
        asm volatile("csrsi mstatus, 8" ::: "memory");
    }
    GPIO_OUT = 0;
    wsh_aon_stop();
    return 0;
}
