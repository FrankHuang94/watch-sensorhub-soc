// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Clock gating (Phase 11, ADR 0015): the CPU, the bus and Croc's peripherals lose their clock in
// wfi, and nothing is lost by it.
//   1. sleep and wake with the always-on timer; Croc's timer stops or runs as CLKCTL.PERIPH_EN says
//   2. peripheral registers work and GPIO outputs hold with PERIPH_EN = 0
//   3. the same sleep with every gate forced open (CLKCTL.GATE_FORCE)
//   4. a long sleep: with +attach_sleeping the testbench halts the sleeping core over JTAG and
//      writes the wake word; without it the test ends by itself

#include "config.h"
#include "gpio.h"
#include "obi_timer.h"
#include "util.h"
#include "wsh_hal.h"

#define GPIO_OUT    (*(volatile uint32_t *)(GPIO_BASE_ADDR + GPIO_OUT_REG_OFFSET))
#define DBG_WORD    (*(volatile uint32_t *)0x10003000u) // SleepFlagAddr in rtl/test/tb_croc_soc.sv
#define SLEEPING    0x51337000u
#define ATTACHED    0x0A77AC4Du

static volatile uint32_t woken;

void croc_interrupt_handler(uint32_t cause) {
    if (cause == WSH_IRQ_AON) {
        WSH_AON_IRQ_STATUS = WSH_AON_IRQ_STATUS_CMP_MASK;
        woken++;
    }
}

// sleep for `ticks` AON base ticks; returns how far Croc's timer moved meanwhile
static uint32_t sleep_ticks(uint32_t ticks) {
    uint32_t n  = woken;
    WSH_AON_CMP = WSH_AON_COUNT + ticks;
    uint32_t t0 = obi_timer_get_count();
    while (woken == n) {
        asm volatile("csrci mstatus, 8" ::: "memory");
        if (woken == n) asm volatile("wfi");
        asm volatile("csrsi mstatus, 8" ::: "memory");
    }
    return obi_timer_get_count() - t0;
}

int main() {
    DBG_WORD = SLEEPING;
    CHECK_ASSERT(1, WSH_CLKCTL_PERIPH_EN == WSH_CLKCTL_PERIPH_EN_RESET);
    CHECK_ASSERT(2, WSH_CLKCTL_GATE_FORCE == 0);

    wsh_aon_init(99, 0, 0); // base tick = 100 cycles
    WSH_AON_IRQ_EN = WSH_AON_IRQ_EN_CMP_MASK;
    set_interrupt_enable(1, WSH_IRQ_AON);
    wsh_aon_start(0, 0);
    obi_timer_set_count(0);
    obi_timer_set_compare(0xFFFFFFFFu);
    obi_timer_set_enable(1);

    // 1. 2000 cycles of sleep: Croc's timer keeps up after reset, and stops with PERIPH_EN = 0
    uint32_t d = sleep_ticks(20);
    CHECK_ASSERT(3, d > 1800 && d < 2600);
    wsh_periph_keep_awake(0);
    d = sleep_ticks(20); // stops, unless a JTAG host keeps the bus awake: +attach_sleeping checks it
    CHECK_ASSERT(4, d < 2600);
    wsh_periph_keep_awake(WSH_PERIPH_TIMER);
    d = sleep_ticks(20);
    CHECK_ASSERT(5, d > 1800 && d < 2600);
    wsh_periph_keep_awake(0);

    // 2. register access and outputs while the peripherals sleep with the bus
    gpio_set_direction(0xF, 0xF);
    gpio_enable(0xF);
    GPIO_OUT = 0xA;
    sleep_ticks(5);
    CHECK_ASSERT(6, (GPIO_OUT & 0xF) == 0xA);

    // 3. every automatic gate forced open: same behaviour as v1
    WSH_CLKCTL_GATE_FORCE = 0xFFFFFFFF;
    CHECK_ASSERT(7, WSH_CLKCTL_GATE_FORCE == 0x315);
    d = sleep_ticks(20);
    CHECK_ASSERT(8, d > 1800 && d < 2600);
    WSH_CLKCTL_GATE_FORCE = 0;
    CHECK_ASSERT(9, woken == 5);

    // 4. long sleep; a debugger may attach
    for (int i = 0; i < 2 && DBG_WORD != ATTACHED; i++) {
        WSH_AON_CMP = WSH_AON_COUNT + 600;
        asm volatile("csrci mstatus, 8" ::: "memory");
        asm volatile("wfi");
        asm volatile("csrsi mstatus, 8" ::: "memory");
    }
    CHECK_ASSERT(10, DBG_WORD == ATTACHED || woken == 7);
    wsh_periph_keep_awake(WSH_PERIPH_UART | WSH_PERIPH_GPIO | WSH_PERIPH_TIMER);
    return 0;
}
