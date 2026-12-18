// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Phase 5 regression: every readable WSH-1 register reads its documented reset
// value right after power-on (table generated from docs/regmap.yml), including
// the blocks whose clocks are gated off at reset.

#include "config.h"
#include "print.h"
#include "uart.h"
#include "util.h"
#include "wsh_regs.h"
#include "wsh_reset_table.h"

int main() {
    uart_init();
    int fails = 0;
    for (int i = 0; i < WSH_RESET_TABLE_N; i++) {
        uint32_t v = *(volatile uint32_t *)wsh_reset_table[i].addr;
        if (v != wsh_reset_table[i].reset) {
            printf("[WSH] reg 0x%x: read 0x%x, reset value 0x%x\n", wsh_reset_table[i].addr, v,
                   wsh_reset_table[i].reset);
            fails++;
        }
    }
    printf("[WSH] reset values: 0x%x registers checked, 0x%x differ\n", WSH_RESET_TABLE_N, fails);
    if (fails) return 1;
    printf("[WSH] PASS\n");
    uart_write_flush();
    return 0;
}
