// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// WSH-1 hardware abstraction layer: thin helpers over wsh_regs.h (generated
// from docs/regmap.yml). Register-level access stays available via WSH_* macros.

#pragma once

#include <stdint.h>
#include "wsh_regs.h"

// ---- clocks and pins
#define WSH_CLK_SPI (1u << 0)
#define WSH_CLK_SE  (1u << 2)
#define WSH_CLK_I2S (1u << 3)
#define WSH_CLK_VAD (1u << 4)
#define WSH_PINS_SPI  (1u << 0)
#define WSH_PINS_I2S  (1u << 1)
#define WSH_PINS_WAKE (1u << 2)

uint32_t wsh_chip_id(void);
void wsh_clk_enable(uint32_t mask);
void wsh_clk_disable(uint32_t mask);
void wsh_pins_enable(uint32_t mask);

// ---- always-on timer
// base tick = clk / (prescale + 1); tickN every (periodN + 1) base ticks
void wsh_aon_init(uint32_t prescale, uint16_t period0, uint16_t period1);
void wsh_aon_start(int tick0, int tick1);
void wsh_aon_stop(void);
void wsh_wdt_start(uint32_t bark, uint32_t bite);
void wsh_wdt_kick(void);

// ---- SPI host
void wsh_spi_init(uint8_t clkdiv, int mode3);
// full-duplex manual transfer of n (1..8) bytes on chip select cs (0 = IMU, 1 = PPG)
void wsh_spi_xfer(int cs, const uint8_t *tx, uint8_t *rx, int n);
uint8_t wsh_spi_read_reg(int cs, uint8_t addr);
void wsh_spi_write_reg(int cs, uint8_t addr, uint8_t val);
void wsh_spi_auto_config(int ch, uint8_t cmd_byte, uint8_t nbytes, int big_endian);
void wsh_spi_auto_enable(int ch0, int ch1);
uint32_t wsh_spi_auto_count(int ch);
// consistent snapshot of the last auto sample; returns its index (count - 1), or -1 if none
int32_t wsh_spi_last_imu(int16_t xyz[3]);
int32_t wsh_spi_last_ppg(uint16_t *sample);

// ---- I2S receiver
void wsh_i2s_init(uint8_t sck_div, int frame64, int right_slot);
void wsh_i2s_enable(int en);
uint32_t wsh_i2s_level(void);
int16_t wsh_i2s_pop(void);
