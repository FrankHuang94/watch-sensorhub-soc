// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#include "wsh_hal.h"

uint32_t wsh_chip_id(void) {
    return WSH_CLKCTL_ID;
}
void wsh_clk_enable(uint32_t mask) {
    WSH_CLKCTL_CLK_EN |= mask;
}
void wsh_clk_disable(uint32_t mask) {
    WSH_CLKCTL_CLK_EN &= ~mask;
}
void wsh_periph_keep_awake(uint32_t mask) {
    WSH_CLKCTL_PERIPH_EN = mask;
}
void wsh_pins_enable(uint32_t mask) {
    WSH_PINMUX_EN |= mask;
}

// ---------------------------------------------------------------- AON
void wsh_aon_init(uint32_t prescale, uint16_t period0, uint16_t period1) {
    WSH_AON_PRESCALE     = prescale;
    WSH_AON_TICK0_PERIOD = period0;
    WSH_AON_TICK1_PERIOD = period1;
}
void wsh_aon_start(int tick0, int tick1) {
    WSH_AON_CTRL = (WSH_AON_CTRL & WSH_AON_CTRL_WDT_EN_MASK) | WSH_AON_CTRL_EN_MASK |
                   (tick0 ? WSH_AON_CTRL_TICK0_EN_MASK : 0) | (tick1 ? WSH_AON_CTRL_TICK1_EN_MASK : 0);
}
void wsh_aon_stop(void) {
    WSH_AON_CTRL = 0;
}
void wsh_wdt_start(uint32_t bark, uint32_t bite) {
    WSH_AON_WDT_BARK = bark;
    WSH_AON_WDT_BITE = bite;
    WSH_AON_WDT_KICK = 0x5EED;
    WSH_AON_CTRL |= WSH_AON_CTRL_EN_MASK | WSH_AON_CTRL_WDT_EN_MASK;
}
void wsh_wdt_kick(void) {
    WSH_AON_WDT_KICK = 0x5EED;
}

int wsh_reset_by_watchdog(void) {
    return (WSH_AON_RST_CAUSE & WSH_AON_RST_CAUSE_WDT_MASK) != 0;
}

// ---------------------------------------------------------------- SPI
void wsh_spi_init(uint8_t clkdiv, int mode3) {
    uint32_t c   = WSH_SPI_CTRL & (WSH_SPI_CTRL_AUTO0_EN_MASK | WSH_SPI_CTRL_AUTO1_EN_MASK);
    WSH_SPI_CTRL = c | ((uint32_t)clkdiv << WSH_SPI_CTRL_CLKDIV_LSB) | (mode3 ? WSH_SPI_CTRL_CPOL_CPHA_MASK : 0) |
                   WSH_SPI_CTRL_EN_MASK;
}

void wsh_spi_xfer(int cs, const uint8_t *tx, uint8_t *rx, int n) {
    for (int i = 0; i < n; i++) WSH_SPI_TXDATA = tx ? tx[i] : 0;
    WSH_SPI_CMD = (uint32_t)(cs & 1) | ((uint32_t)(n - 1) << WSH_SPI_CMD_LEN_LSB);
    while (WSH_SPI_STATUS & WSH_SPI_STATUS_BUSY_MASK)
        ;
    for (int i = 0; i < n; i++) {
        uint8_t b = (uint8_t)WSH_SPI_RXDATA;
        if (rx) rx[i] = b;
    }
    WSH_SPI_IRQ_STATUS = WSH_SPI_IRQ_STATUS_DONE_MASK;
}

uint8_t wsh_spi_read_reg(int cs, uint8_t addr) {
    uint8_t tx[2] = {(uint8_t)(0x80u | addr), 0}, rx[2];
    wsh_spi_xfer(cs, tx, rx, 2);
    return rx[1];
}

void wsh_spi_write_reg(int cs, uint8_t addr, uint8_t val) {
    uint8_t tx[2] = {(uint8_t)(addr & 0x7Fu), val};
    wsh_spi_xfer(cs, tx, 0, 2);
}

void wsh_spi_auto_config(int ch, uint8_t cmd_byte, uint8_t nbytes, int big_endian) {
    uint32_t v = cmd_byte | ((uint32_t)nbytes << WSH_SPI_AUTO0_CFG_NBYTES_LSB) |
                 (big_endian ? WSH_SPI_AUTO0_CFG_BIG_ENDIAN_MASK : 0);
    if (ch)
        WSH_SPI_AUTO1_CFG = v;
    else
        WSH_SPI_AUTO0_CFG = v;
}

void wsh_spi_auto_enable(int ch0, int ch1) {
    uint32_t c   = WSH_SPI_CTRL & ~(WSH_SPI_CTRL_AUTO0_EN_MASK | WSH_SPI_CTRL_AUTO1_EN_MASK);
    WSH_SPI_CTRL = c | (ch0 ? WSH_SPI_CTRL_AUTO0_EN_MASK : 0) | (ch1 ? WSH_SPI_CTRL_AUTO1_EN_MASK : 0);
}

uint32_t wsh_spi_auto_count(int ch) {
    return ch ? WSH_SPI_AUTO1_COUNT : WSH_SPI_AUTO0_COUNT;
}

int32_t wsh_spi_last_imu(int16_t xyz[3]) {
    uint32_t c0, c1, xy, z;
    do {
        c0 = WSH_SPI_AUTO0_COUNT;
        xy = WSH_SPI_AUTO0_LAST_XY;
        z  = WSH_SPI_AUTO0_LAST_Z;
        c1 = WSH_SPI_AUTO0_COUNT;
    } while (c0 != c1);
    xyz[0] = (int16_t)(xy & 0xFFFF);
    xyz[1] = (int16_t)(xy >> 16);
    xyz[2] = (int16_t)(z & 0xFFFF);
    return (int32_t)c0 - 1;
}

int32_t wsh_spi_last_ppg(uint16_t *sample) {
    uint32_t c0, c1, s;
    do {
        c0 = WSH_SPI_AUTO1_COUNT;
        s  = WSH_SPI_AUTO1_LAST;
        c1 = WSH_SPI_AUTO1_COUNT;
    } while (c0 != c1);
    *sample = (uint16_t)s;
    return (int32_t)c0 - 1;
}

// ---------------------------------------------------------------- I2S
void wsh_i2s_init(uint8_t sck_div, int frame64, int right_slot) {
    WSH_I2S_CTRL = ((uint32_t)sck_div << WSH_I2S_CTRL_SCK_DIV_LSB) | (frame64 ? WSH_I2S_CTRL_FRAME64_MASK : 0) |
                   (right_slot ? WSH_I2S_CTRL_SLOT_MASK : 0);
}
void wsh_i2s_enable(int en) {
    if (en)
        WSH_I2S_CTRL |= WSH_I2S_CTRL_EN_MASK;
    else
        WSH_I2S_CTRL &= ~WSH_I2S_CTRL_EN_MASK;
}
uint32_t wsh_i2s_level(void) {
    return WSH_I2S_STATUS & WSH_I2S_STATUS_LEVEL_MASK;
}
int16_t wsh_i2s_pop(void) {
    return (int16_t)WSH_I2S_RXDATA;
}

// ---- voice-activity detector and pre-roll ring
void wsh_vad_start(uint32_t ring_base, uint32_t size, int ulaw, uint32_t irq_en) {
    WSH_VAD_CTRL       = WSH_VAD_CTRL_LP2_MASK; // RING_EN 0 -> 1 below latches base/size/mode
    WSH_VAD_IRQ_STATUS = 0xF;
    WSH_VAD_IRQ_EN     = irq_en;
    WSH_VAD_RING_BASE  = ring_base;
    WSH_VAD_RING_SIZE  = size;
    WSH_VAD_CTRL =
        WSH_VAD_CTRL_EN_MASK | WSH_VAD_CTRL_LP2_MASK | WSH_VAD_CTRL_RING_EN_MASK | (ulaw ? WSH_VAD_CTRL_ULAW_MASK : 0);
}

uint32_t wsh_vad_stop(void) {
    WSH_VAD_CTRL = WSH_VAD_CTRL_LP2_MASK;
    return WSH_VAD_RING_WPTR;
}

uint8_t wsh_ulaw_encode(int16_t x) {
    int32_t mag  = x;
    uint8_t mask = 0xFF;
    if (mag < 0) {
        mag  = -mag;
        mask = 0x7F;
    }
    if (mag > 32635) mag = 32635;
    mag += 0x84;
    int seg = 0;
    while (seg < 7 && mag > (0x100 << seg) - 1) // segment ends 0xFF, 0x1FF, ... 0x7FFF
        seg++;
    return (uint8_t)(((seg << 4) | ((mag >> (seg + 3)) & 0xF)) ^ mask);
}

int16_t wsh_ulaw_decode(uint8_t u) {
    u         = (uint8_t)~u;
    int32_t t = ((((int32_t)u & 0x0F) << 3) + 0x84) << ((u & 0x70) >> 4);
    return (int16_t)((u & 0x80) ? (0x84 - t) : (t - 0x84));
}
