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
#define WSH_CLK_SPI      (1u << 0)
#define WSH_CLK_SE       (1u << 2)
#define WSH_CLK_I2S      (1u << 3)
#define WSH_CLK_VAD      (1u << 4)
// Croc peripherals whose clock keeps running while the CPU sleeps (all of them after reset)
#define WSH_PERIPH_UART  (1u << 0)
#define WSH_PERIPH_GPIO  (1u << 1)
#define WSH_PERIPH_TIMER (1u << 2)
#define WSH_PINS_SPI     (1u << 0)
#define WSH_PINS_I2S     (1u << 1)
#define WSH_PINS_WAKE    (1u << 2)

uint32_t wsh_chip_id(void);
void wsh_clk_enable(uint32_t mask);
void wsh_clk_disable(uint32_t mask);
// Choose which Croc peripherals stay clocked during wfi; the others stop with the bus. Before
// sleeping without WSH_PERIPH_UART call uart_write_flush(), or the byte being sent is stretched.
void wsh_periph_keep_awake(uint32_t mask);
void wsh_pins_enable(uint32_t mask);

// ---- always-on timer
// base tick = clk / (prescale + 1); tickN every (periodN + 1) base ticks
void wsh_aon_init(uint32_t prescale, uint16_t period0, uint16_t period1);
void wsh_aon_start(int tick0, int tick1);
void wsh_aon_stop(void);
void wsh_wdt_start(uint32_t bark, uint32_t bite);
void wsh_wdt_kick(void);
// 1 if the chip last restarted because of a watchdog bite, 0 after power-up or the reset pin
int wsh_reset_by_watchdog(void);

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

// ---- voice-activity detector and pre-roll ring (docs/04-vad.md)
// Starts the VAD with default thresholds; the ring writer streams every sample
// (8-bit G.711 mu-law if ulaw, else 16-bit PCM) into [ring_base, ring_base + size).
void wsh_vad_start(uint32_t ring_base, uint32_t size, int ulaw, uint32_t irq_en);
// Stops the detector and the ring; returns RING_WPTR (byte offset of the next write).
uint32_t wsh_vad_stop(void);
// G.711 mu-law encoder, bit-identical to the hardware (and model/vad.py ulaw_encode)
uint8_t wsh_ulaw_encode(int16_t x);
// G.711 mu-law decoder (model/vad.py ulaw_decode)
int16_t wsh_ulaw_decode(uint8_t u);
