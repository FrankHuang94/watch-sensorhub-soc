// Copyright 2026 WSH-1 contributors
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0
//
// WSH-1 sensor-hub demo (Phase 5). The hardware does the sensing: the AON timer
// paces SPI auto-sampling of the IMU and PPG, the signal engine counts steps,
// detects wrist raises and tracks heart rate, the VAD listens to the I2S
// microphone and records 512 ms of mu-law pre-roll. HOST_WAKE is asserted by
// hardware (no CPU) for wrist raise, VAD onset, HR out of range, step goal and
// watchdog bark. The CPU sleeps in `wfi` and wakes only to log events, re-arm
// the step goal, kick the watchdog once per second and acknowledge HOST_WAKE.
//
// UART protocol (hex, parsed by scripts/check_hub.py against the golden models):
//   HUB EV <type> <a> <b> [<c>]   one per event, in order of handling
//   HUB T <ms> <steps> <bpm_q4>   once per scenario second
//   HUB END k=v ...               final register values
// GPIO markers for the testbench monitor (rtl/test/wsh_tb_monitor.sv):
//   gpio0 = measurement window, gpio1 = inside the interrupt handler.
//
// Time base: every stream runs 6x faster than real time in simulation
// (model/hub_scenario.py); 1 AON base tick = 1 ms of scenario time. 6x is the
// fastest the I2S receiver allows (SCK half period >= 4 cycles: 512 cycles per
// 16-bit sample vs 3,072 at 16 kHz and 50 MHz).

#include "config.h"
#include "gpio.h"
#include "print.h"
#include "uart.h"
#include "util.h"
#include "wsh_hal.h"

#define COMPRESS   6u                       // simulation time compression
#define AON_PRESC  (50000u / COMPRESS - 1u) // 8332: 1 ms base tick at 50 MHz / 6 (0.004 % slow)
#define T_END_MS   6000u                    // scenario length
#define T_HOUSE_MS 1000u                    // housekeeping period
#define GOAL_FIRST 4u                       // = model/hub_scenario.py
#define GOAL_STEP  4u
#define HR_LO_Q4   (40u * 16u)
#define HR_HI_Q4   (65u * 16u)
#define RING_BASE  0x10002000u // SRAM bank 1
#define RING_SIZE  8192u       // 512 ms of mu-law at 16 kHz

#define GPIO_OUT   (*(volatile uint32_t *)(GPIO_BASE_ADDR + GPIO_OUT_REG_OFFSET))
#define MARK_WIN   0x1u
#define MARK_ISR   0x2u

enum { EV_GOAL, EV_WRIST, EV_HR, EV_LOCK, EV_ONSET, EV_TICK };

typedef struct {
    uint32_t type, a, b, c;
} event_t;

#define LOG_N 16u
static volatile event_t ev_log[LOG_N];
static volatile uint32_t log_w, log_r, log_lost;
static volatile uint32_t goal = GOAL_FIRST, wraps, t_ms, done;

static void log_event(uint32_t type, uint32_t a, uint32_t b, uint32_t c) {
    if (log_w - log_r >= LOG_N) {
        log_lost++;
        return;
    }
    volatile event_t *e = &ev_log[log_w % LOG_N];
    e->type             = type;
    e->a                = a;
    e->b                = b;
    e->c                = c;
    log_w++;
}

// called by the boot ROM trap handler with mcause (interrupt bit stripped)
void croc_interrupt_handler(uint32_t cause) {
    GPIO_OUT = MARK_WIN | MARK_ISR;
    if (cause == WSH_IRQ_SE_IMU) {
        uint32_t st       = WSH_SE_IRQ_STATUS & (WSH_SE_IRQ_STATUS_STEP_GOAL_MASK | WSH_SE_IRQ_STATUS_WRIST_RAISE_MASK);
        WSH_SE_IRQ_STATUS = st;
        uint32_t n        = WSH_SPI_AUTO0_COUNT;
        if (st & WSH_SE_IRQ_STATUS_STEP_GOAL_MASK) {
            log_event(EV_GOAL, WSH_SE_IMU_STEP_COUNT, n, 0);
            goal += GOAL_STEP;
            WSH_SE_IMU_STEP_GOAL = goal;
        }
        if (st & WSH_SE_IRQ_STATUS_WRIST_RAISE_MASK) log_event(EV_WRIST, WSH_SE_IMU_WR_COUNT, n, 0);
    } else if (cause == WSH_IRQ_SE_PPG) {
        uint32_t st       = WSH_SE_IRQ_STATUS & (WSH_SE_IRQ_STATUS_HR_RANGE_MASK | WSH_SE_IRQ_STATUS_PPG_LOCK_MASK);
        WSH_SE_IRQ_STATUS = st;
        uint32_t m        = WSH_SPI_AUTO1_COUNT;
        uint32_t bpm      = WSH_SE_PPG_BPM;
        if (st & WSH_SE_IRQ_STATUS_PPG_LOCK_MASK)
            log_event(EV_LOCK, (WSH_SE_STATUS & WSH_SE_STATUS_PPG_LOCKED_MASK) ? 1 : 0, bpm, m);
        if (st & WSH_SE_IRQ_STATUS_HR_RANGE_MASK) log_event(EV_HR, bpm, m, 0);
    } else if (cause == WSH_IRQ_VAD) {
        uint32_t st        = WSH_VAD_IRQ_STATUS;
        WSH_VAD_IRQ_STATUS = st;
        if (st & WSH_VAD_IRQ_STATUS_RING_WRAP_MASK) wraps++;
        if (st & WSH_VAD_IRQ_STATUS_ONSET_MASK) log_event(EV_ONSET, WSH_VAD_ONSET_COUNT, WSH_VAD_RING_ONSET_PTR, 0);
    } else if (cause == WSH_IRQ_AON) {
        WSH_AON_IRQ_STATUS = WSH_AON_IRQ_STATUS_CMP_MASK;
        wsh_wdt_kick();
        WSH_PINMUX_WAKE_STATUS = 0x1F; // stand-in for the AP's acknowledge: release HOST_WAKE
        t_ms += T_HOUSE_MS;            // = AON COUNT now
        if (t_ms >= T_END_MS)
            done = 1;
        else
            WSH_AON_CMP = t_ms + T_HOUSE_MS;
        log_event(EV_TICK, t_ms, WSH_SE_IMU_STEP_COUNT, WSH_SE_PPG_BPM);
    }
    GPIO_OUT = MARK_WIN;
}

static void drain_log(void) {
    while (log_r != log_w) {
        volatile event_t *e = &ev_log[log_r % LOG_N];
        uint32_t a = e->a, b = e->b, c = e->c;
        switch (e->type) { // the boot printf has no %s
        case EV_GOAL:
            printf("HUB EV GOAL %x %x\n", a, b);
            break;
        case EV_WRIST:
            printf("HUB EV WRIST %x %x\n", a, b);
            break;
        case EV_HR:
            printf("HUB EV HR %x %x\n", a, b);
            break;
        case EV_LOCK:
            printf("HUB EV LOCK %x %x %x\n", a, b, c);
            break;
        case EV_ONSET:
            printf("HUB EV ONSET %x %x\n", a, b);
            break;
        default:
            printf("HUB T %x %x %x\n", a, b, c);
            break;
        }
        log_r++;
    }
}

int main() {
    uart_init();
    printf("HUB start\n");
    gpio_set_direction(MARK_WIN | MARK_ISR, MARK_WIN | MARK_ISR);
    gpio_enable(MARK_WIN | MARK_ISR);
    GPIO_OUT = 0;

    wsh_clk_enable(WSH_CLK_SPI | WSH_CLK_SE | WSH_CLK_I2S | WSH_CLK_VAD);
    wsh_periph_keep_awake(0); // UART, GPIO and Croc's timer sleep with the CPU (flush before wfi)
    wsh_pins_enable(WSH_PINS_SPI | WSH_PINS_I2S | WSH_PINS_WAKE);

    // host-wake policy: these events raise HOST_WAKE in hardware, no CPU involved
    WSH_PINMUX_WAKE_SRC_EN = WSH_PINMUX_WAKE_SRC_EN_WRIST_RAISE_MASK | WSH_PINMUX_WAKE_SRC_EN_VAD_ONSET_MASK |
                             WSH_PINMUX_WAKE_SRC_EN_HR_RANGE_MASK | WSH_PINMUX_WAKE_SRC_EN_STEP_GOAL_MASK |
                             WSH_PINMUX_WAKE_SRC_EN_WDT_BARK_MASK;
    WSH_PINMUX_WAKE_STATUS = 0x1F;

    // signal engine: steps + wrist raise (IMU), heart rate (PPG)
    WSH_SE_IMU_STEP_GOAL   = goal;
    WSH_SE_PPG_HR_RANGE    = HR_LO_Q4 | (HR_HI_Q4 << WSH_SE_PPG_HR_RANGE_HI_Q4_LSB);
    WSH_SE_IRQ_EN = WSH_SE_IRQ_EN_STEP_GOAL_MASK | WSH_SE_IRQ_EN_WRIST_RAISE_MASK | WSH_SE_IRQ_EN_HR_RANGE_MASK |
                    WSH_SE_IRQ_EN_PPG_LOCK_MASK;
    WSH_SE_CTRL = WSH_SE_CTRL_IMU_EN_MASK | WSH_SE_CTRL_PPG_EN_MASK;

    // SPI auto-sampling: IMU 6 bytes from 0x28 (LE), PPG 2 bytes from 0x0C (BE)
    wsh_spi_init(3, 0);
    wsh_spi_auto_config(0, 0xA8, 6, 0);
    wsh_spi_auto_config(1, 0x8C, 2, 1);
    wsh_spi_auto_enable(1, 1);

    // VAD + pre-roll ring; wraps are counted to report the audio sample count
    wsh_vad_start(RING_BASE, RING_SIZE, 1, WSH_VAD_IRQ_EN_ONSET_MASK | WSH_VAD_IRQ_EN_RING_WRAP_MASK);
    wsh_i2s_init(3, 1, 0); // SCK = clk/8: 512 cycles per sample = 16 kHz x 6

    set_interrupt_enable(1, WSH_IRQ_SE_IMU);
    set_interrupt_enable(1, WSH_IRQ_SE_PPG);
    set_interrupt_enable(1, WSH_IRQ_VAD);
    set_interrupt_enable(1, WSH_IRQ_AON);

    // AON: 1 ms base tick, IMU every 20 ms, PPG every 10 ms, housekeeping every 1 s, watchdog
    wsh_aon_init(AON_PRESC, 19, 9);
    WSH_AON_CMP    = T_HOUSE_MS;
    WSH_AON_IRQ_EN = WSH_AON_IRQ_EN_CMP_MASK;
    uart_write_flush();
    GPIO_OUT = MARK_WIN;
    wsh_i2s_enable(1);
    wsh_wdt_start(1500, 3000);
    wsh_aon_start(1, 1);

    // sleep until an event; the handler runs when interrupts are re-enabled
    for (;;) {
        asm volatile("csrci mstatus, 8" ::: "memory");
        if (log_r == log_w && !done) asm volatile("wfi");
        asm volatile("csrsi mstatus, 8" ::: "memory");
        drain_log();
        uart_write_flush(); // the UART has no clock during wfi
        if (done && log_r == log_w) break;
    }

    // stop sampling, let the engines finish, then freeze the audio path
    set_global_irq_enable(0);
    wsh_periph_keep_awake(WSH_PERIPH_UART | WSH_PERIPH_GPIO | WSH_PERIPH_TIMER); // for the final wfi
    wsh_aon_stop();
    while ((WSH_SPI_STATUS & WSH_SPI_STATUS_BUSY_MASK) || (WSH_SE_STATUS & WSH_SE_STATUS_BUSY_MASK))
        ;
    uint32_t wptr = wsh_vad_stop();
    if (WSH_VAD_IRQ_STATUS & WSH_VAD_IRQ_STATUS_RING_WRAP_MASK) wraps++;
    wsh_i2s_enable(0);
    GPIO_OUT = 0;

    printf("HUB END imu=%x ppg=%x aud=%x steps=%x wr=%x walking=%x lp=%x\n", WSH_SPI_AUTO0_COUNT, WSH_SPI_AUTO1_COUNT,
           wraps * RING_SIZE + wptr, WSH_SE_IMU_STEP_COUNT, WSH_SE_IMU_WR_COUNT,
           WSH_SE_STATUS & WSH_SE_STATUS_WALKING_MASK, WSH_SE_IMU_DBG_LP);
    printf("HUB END beats=%x bpm=%x locked=%x onsets=%x nf=%x fl=%x vadst=%x lost=%x\n", WSH_SE_PPG_BEAT_COUNT,
           WSH_SE_PPG_BPM, (WSH_SE_STATUS & WSH_SE_STATUS_PPG_LOCKED_MASK) ? 1 : 0, WSH_VAD_ONSET_COUNT,
           WSH_VAD_NOISE_FLOOR, WSH_VAD_FRAME_L, WSH_VAD_STATUS, log_lost);
    uart_write_flush();
    return 0;
}
