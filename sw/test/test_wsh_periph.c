// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// Phase 2 SoC test: reads the IMU and PPG IDs over SPI, auto-samples both
// sensors paced by the AON timer and checks the samples against the traces the
// testbench models stream, and captures I2S audio.

#include "config.h"
#include "print.h"
#include "uart.h"
#include "util.h"
#include "wsh_hal.h"
#include "wsh_traces.h"

static int fail(int code, const char *msg) {
    printf("[WSH] FAIL %x: ", code);
    printf(msg);   // Croc's printf supports %x only
    printf("\n");
    uart_write_flush();
    return code;
}

int main() {
    uart_init();
    if (wsh_chip_id() != 0x57534831u)
        return fail(1, "chip id");

    wsh_clk_enable(WSH_CLK_SPI | WSH_CLK_I2S);
    wsh_pins_enable(WSH_PINS_SPI | WSH_PINS_I2S);

    // ---- SPI: device IDs (mode 0, then mode 3)
    wsh_spi_init(3, 0);
    uint8_t imu_id = wsh_spi_read_reg(0, 0x0F);
    uint8_t ppg_id = wsh_spi_read_reg(1, 0x0F);
    printf("[WSH] IMU id 0x%x, PPG id 0x%x\n", imu_id, ppg_id);
    if (imu_id != 0x6C)
        return fail(2, "IMU WHO_AM_I");
    if (ppg_id != 0x25)
        return fail(3, "PPG PART_ID");
    wsh_spi_init(3, 1);
    if (wsh_spi_read_reg(0, 0x0F) != 0x6C)
        return fail(4, "IMU id in mode 3");
    wsh_spi_write_reg(1, 0x20, 0x5A);
    if (wsh_spi_read_reg(1, 0x20) != 0x5A)
        return fail(5, "PPG register write/read");

    // ---- auto-sampling: IMU every 2000 cycles, PPG every 1000 (sim scale; an IMU+PPG
    //      read pair takes ~670 cycles at CLKDIV 3, so ticks never overrun)
    wsh_spi_auto_config(0, 0xA8, 6, 0);
    wsh_spi_auto_config(1, 0x8C, 2, 1);
    wsh_aon_init(99, 19, 9);
    wsh_spi_auto_enable(1, 1);
    wsh_aon_start(1, 1);
    while (wsh_spi_auto_count(0) < 6 || wsh_spi_auto_count(1) < 10)
        ;
    int16_t xyz[3];
    uint16_t p;
    for (int k = 0; k < 4; k++) {
        int32_t i = wsh_spi_last_imu(xyz);
        // the models wrap around their trace
        if (i < 0 || xyz[0] != wsh_trace_imu[i % WSH_TRACE_N_IMU][0] ||
            xyz[1] != wsh_trace_imu[i % WSH_TRACE_N_IMU][1] ||
            xyz[2] != wsh_trace_imu[i % WSH_TRACE_N_IMU][2])
            return fail(6, "IMU auto sample != trace");
        int32_t j = wsh_spi_last_ppg(&p);
        if (j < 0 || p != wsh_trace_ppg[j % WSH_TRACE_N_PPG])
            return fail(7, "PPG auto sample != trace");
        for (volatile int d = 0; d < 300; d++)
            ;
    }
    wsh_aon_stop();
    printf("[WSH] auto samples match traces; counts IMU 0x%x, PPG 0x%x\n", wsh_spi_auto_count(0),
           wsh_spi_auto_count(1));
    if (WSH_SPI_IRQ_STATUS & WSH_SPI_IRQ_STATUS_AUTO_OVF_MASK)
        return fail(8, "auto-sample overrun");

    // ---- I2S: capture 16 samples; the first may be partial (enable mid-frame)
    wsh_i2s_init(2, 1, 0);
    wsh_i2s_enable(1);
    int16_t got[17];
    for (int k = 0; k < 17;) {
        if (wsh_i2s_level())
            got[k++] = wsh_i2s_pop();
    }
    wsh_i2s_enable(0);
    int base = -1;
    for (int k = 0; k < 8; k++)
        if (wsh_trace_audio[k] == got[1]) {
            base = k;
            break;
        }
    if (base < 0)
        return fail(9, "I2S stream not found in trace");
    for (int k = 1; k < 17; k++)
        if (got[k] != wsh_trace_audio[base + k - 1])
            return fail(10, "I2S sample != trace");
    printf("[WSH] I2S: 16 samples match the trace from index 0x%x\n", base);
    printf("[WSH] PASS\n");
    uart_write_flush();
    return 0;
}
