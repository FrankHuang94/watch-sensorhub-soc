// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Phase 5 regression: the watchdog end to end. Kicks keep it quiet; without
// kicks it barks (interrupt + HOST_WAKE event), then bites: the whole SoC is
// reset. The testbench wakes the boot ROM after the reset (JTAG cannot); when booted
// from flash, the chip reloads the program by itself. The program restarts, finds the
// marker it left in SRAM bank 1 (SRAM is not cleared by reset) and checks that the hub
// came back in its reset state and that the reset cause says watchdog.

#include "config.h"
#include "print.h"
#include "uart.h"
#include "util.h"
#include "wsh_hal.h"

#define MARKER     (*(volatile uint32_t *)0x10003FFCu) // last word of SRAM bank 1
#define MARK_BITE  0xB17E0001u
#define BARK_TICKS 100u // base tick = 1000 cycles: the bark-to-bite gap (300k cycles)
#define BITE_TICKS 400u // leaves time to print one UART line (~1,740 cycles/character)

static volatile uint32_t barks;

void croc_interrupt_handler(uint32_t cause) {
    if (cause == WSH_IRQ_AON && (WSH_AON_IRQ_STATUS & WSH_AON_IRQ_STATUS_WDT_BARK_MASK)) {
        WSH_AON_IRQ_STATUS = WSH_AON_IRQ_STATUS_WDT_BARK_MASK;
        barks++;
    }
}

static int fail(int code, const char *msg) {
    printf("[WSH] FAIL %x: ", code);
    printf(msg);
    printf("\n");
    uart_write_flush();
    return code;
}

int main() {
    uart_init();
    if (MARKER == MARK_BITE) {
        MARKER = 0;
        // second boot, after the bite: the hub must be back in its reset state
        if (WSH_AON_CTRL != WSH_AON_CTRL_RESET || WSH_AON_IRQ_STATUS != 0 || WSH_PINMUX_EN != WSH_PINMUX_EN_RESET ||
            WSH_PINMUX_WAKE_STATUS != 0 || WSH_CLKCTL_CLK_EN != WSH_CLKCTL_CLK_EN_RESET)
            return fail(5, "hub registers not reset by the watchdog bite");
        if (!wsh_reset_by_watchdog()) return fail(6, "reset cause does not say watchdog");
        printf("[WSH] restarted after the watchdog bite; hub registers at reset values\n");
        printf("[WSH] PASS\n");
        uart_write_flush();
        return 0;
    }
    MARKER = 0;
    if (wsh_reset_by_watchdog()) return fail(7, "reset cause says watchdog after power-up");
    wsh_pins_enable(WSH_PINS_WAKE);
    WSH_PINMUX_WAKE_SRC_EN = WSH_PINMUX_WAKE_SRC_EN_WDT_BARK_MASK;
    WSH_AON_IRQ_EN         = WSH_AON_IRQ_EN_WDT_BARK_MASK;
    set_interrupt_enable(1, WSH_IRQ_AON);
    set_global_irq_enable(1);
    printf("[WSH] watchdog: bark 0x%x, bite 0x%x ticks\n", BARK_TICKS, BITE_TICKS);
    uart_write_flush();
    wsh_aon_init(999, 0, 0); // base tick = 1000 cycles
    wsh_wdt_start(BARK_TICKS, BITE_TICKS);

    // 1. kicked every ~50 ticks for 600 ticks: no bark
    for (int i = 0; i < 12; i++) {
        while (WSH_AON_WDT_COUNT < 50)
            ;
        wsh_wdt_kick();
    }
    if (barks || (WSH_PINMUX_WAKE_STATUS & WSH_PINMUX_WAKE_STATUS_WDT_BARK_MASK))
        return fail(1, "watchdog barked although kicked");

    // 2. no kicks (and no printing until the bark: a UART line outlasts the bark timeout): bark interrupt and HOST_WAKE event after BARK_TICKS
    while (!barks && WSH_AON_WDT_COUNT < BITE_TICKS)
        ;
    uint32_t at = WSH_AON_WDT_COUNT;
    if (!barks || at < BARK_TICKS) return fail(2, "no bark interrupt at the bark count");
    if (!(WSH_PINMUX_WAKE_STATUS & WSH_PINMUX_WAKE_STATUS_WDT_BARK_MASK)) return fail(3, "bark not a wake event");
    printf("[WSH] kicked: quiet for 600 ticks; unkicked: bark IRQ at 0x%x + wake event\n", at);
    uart_write_flush();

    // 3. bite: the SoC resets; execution continues in main() on the second boot
    MARKER = MARK_BITE;
    while (1) asm volatile("wfi");
    return fail(4, "unreachable");
}
