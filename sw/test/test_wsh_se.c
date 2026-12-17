// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Phase 3 SoC test: the AON timer paces SPI auto-sampling of the IMU and PPG
// models; the signal engine processes every sample without the CPU. Its results
// must equal the golden model run on the same (wrapped) sample streams.

#include "config.h"
#include "print.h"
#include "uart.h"
#include "util.h"
#include "wsh_hal.h"
#include "wsh_traces.h"

static int fail(int code, const char *msg) {
    printf("[WSH] FAIL %x: ", code);
    printf(msg);
    printf("\n");
    uart_write_flush();
    return code;
}

int main() {
    uart_init();
    wsh_clk_enable(WSH_CLK_SPI | WSH_CLK_SE);
    wsh_pins_enable(WSH_PINS_SPI);
    WSH_SE_CTRL = WSH_SE_CTRL_IMU_EN_MASK | WSH_SE_CTRL_PPG_EN_MASK;
    WSH_SE_IRQ_EN = 0xFF;

    wsh_spi_init(3, 0);
    wsh_spi_auto_config(0, 0xA8, 6, 0);
    wsh_spi_auto_config(1, 0x8C, 2, 1);
    wsh_aon_init(99, 19, 9);              // IMU every 2000 cycles, PPG every 1000
    wsh_spi_auto_enable(1, 1);
    wsh_aon_start(1, 1);
    while (wsh_spi_auto_count(0) < 40)
        ;
    wsh_aon_stop();
    while ((WSH_SPI_STATUS & WSH_SPI_STATUS_BUSY_MASK) || (WSH_SE_STATUS & WSH_SE_STATUS_BUSY_MASK))
        ;
    uint32_t n = wsh_spi_auto_count(0), m = wsh_spi_auto_count(1);
    if (n == 0 || n > WSH_EXP_N_IMU || m == 0 || m > WSH_EXP_N_PPG)
        return fail(1, "sample counts out of range");

    const int32_t *e = wsh_exp_imu[n - 1];
    if ((int32_t)WSH_SE_IMU_DBG_MAG != e[0])
        return fail(2, "IMU magnitude != model");
    if ((int32_t)WSH_SE_IMU_DBG_LP != e[1]) {
        printf("[WSH] n=0x%x lp=0x%x exp=0x%x thr=0x%x st=0x%x irq=0x%x ppglp=0x%x beats=0x%x fir01=0x%x\n", n,
               WSH_SE_IMU_DBG_LP, e[1], WSH_SE_IMU_DBG_THR, WSH_SE_STATUS, WSH_SE_IRQ_STATUS, WSH_SE_PPG_DBG_LP,
               WSH_SE_PPG_BEAT_COUNT, WSH_SE_IMU_FIR01);
        return fail(3, "IMU filtered sample != model");
    }
    if ((int32_t)WSH_SE_IMU_STEP_COUNT != e[2])
        return fail(4, "step count != model");
    if ((int32_t)WSH_SE_PPG_DBG_LP != wsh_exp_ppg[m - 1][0])
        return fail(5, "PPG filtered sample != model");
    if ((int32_t)WSH_SE_PPG_BEAT_COUNT != wsh_exp_ppg[m - 1][1])
        return fail(6, "PPG beat count != model");
    if (WSH_SE_IRQ_STATUS & (WSH_SE_IRQ_STATUS_IMU_OVF_MASK | WSH_SE_IRQ_STATUS_PPG_OVF_MASK))
        return fail(7, "signal engine overrun");
    printf("[WSH] SE matches the golden model after 0x%x IMU and 0x%x PPG samples\n", n, m);
    printf("[WSH] steps 0x%x, beats 0x%x, IMU lp 0x%x\n", WSH_SE_IMU_STEP_COUNT, WSH_SE_PPG_BEAT_COUNT,
           WSH_SE_IMU_DBG_LP);
    printf("[WSH] PASS\n");
    uart_write_flush();
    return 0;
}
