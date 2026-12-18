# ADR 0010: Synthesis recipe, 50 MHz constraints, pre-layout timing and power method

- Status: accepted (Phase 6, 2026-12-18). **Owner review requested** for items 1, 3 and 5.

## Context

Phase 6 synthesizes the full chip, closes timing at WSH-1's 50 MHz clock (spec
§8) and estimates power. Decision D9 was open: in Croc's flow the WSH logic was
61.4 kGE against a 60 kGE cap. ADR 0008 had found that Croc's ABC script is
delay-oriented whatever the clock. ABC is the logic-mapping tool inside Yosys.

## Decisions

1. **Area-oriented mapping at 50 MHz is the default; Croc's recipe stays one
   switch away.** `yosys/scripts/abc-area.script` follows ABC's standard
   liberty flow: structural choices, area-recovering mapping to the delay
   target, then buffering and gate sizing. Croc's `abc-opt.script` iterates
   high-effort delay optimization.

   Measured on the whole chip (standard-cell logic only; SRAM and pads excluded):

   | Recipe | Whole chip | WSH blocks (kept hierarchical) | `clk_sys` setup slack @ 50 MHz |
   |---|---|---|---|
   | Croc (delay) | 122.1 kGE | 66.6 kGE | (not run at 50 MHz; −0.53 ns @ 100 MHz) |
   | **Area** | **103.7 kGE** | **51.9 kGE** (≈ 48 flat) | **+6.72 ns** |

   Synthesis also drops from ~6 min to ~1 min. `WSH_SYN_ABC=delay` and
   `WSH_SYN_PERIOD_PS` restore Croc's settings. **This resolves D9 without RTL
   changes:** the WSH logic is ~48 kGE in the production (flat) netlist and
   51.9 kGE even with each block kept separate, both under the 60 kGE cap.
   The signal-engine reductions listed in ADR 0008 stay available but are not
   needed. *Risk:* slower gates shrink the margin for place and route. One third
   of the clock period is left, and Phase 7 confirms after routing.
2. **Constraints (`openroad/src/constraints.sdc`).**
   - `clk_sys` is 20 ns (`TCK_SYS_NS` overrides). The I/O delays scale with it (Croc's 10 %/30 % of the period).
   - `set_case_analysis 0 testmode_i`: test mode bypasses the reset synchronizer and the clock gates. WSH-1 has no design-for-test (spec §12), so the pin is tied low and timing is checked in functional mode.
   - **No generated clocks for SPI or I2S.** SCK and WS are ordinary flop outputs leaving through GPIO pads, not clocks inside the chip. The returning MISO/SD enter through Croc's two-flop GPIO synchronizers and are sampled by `clk_sys`. So the GPIO input/output delays cover them.
   - Clock gating uses the library's integrated clock-gating cells (`CGTSX2`), whose enable setup/hold checks STA applies automatically.
   - The AON timer's 1 kHz "clock" is an enable, not a clock.
   - Croc's asynchronous groups (JTAG, 32 kHz reference) and its JTAG CDC max-delays are unchanged.
   - No multicycle paths: none are needed with 6.7 ns of slack.
3. **What "post-synthesis slack" means here.** `openroad/scripts/sta_synth.tcl`
   times the synthesized netlist with the backend's libraries and SDC, ideal
   clocks and no wires. Two things have no meaning before layout, so they are
   handled explicitly and reported both raw and handled.
   - **The reset tree:** one net from the reset synchronizer to ~7,400 reset
     pins, unbuffered until the backend builds it like a clock tree. Raw, its
     recovery check fails by −121 ns. It is modelled as a buffered tree with
     2.0 ns insertion delay and 0.3 ns transition: +17.4 ns. Phase 7 replaces
     the model with the real tree.
   - **Hold at the SRAM inputs:** 148 paths into the two SRAM macros fail hold
     by up to −0.16 ns (the macro's input hold time exceeds a short path). The
     backend's standard hold repair (`repair_timing -hold`, run here on the
     unplaced netlist) inserts 460 delay buffers, leaving +0.05 ns everywhere.
4. **Power from simulated activity, at real-time rates.** `scripts/power.sh`
   runs firmware scenarios S1-S3 (`sw/wsh/power_s*.c`: 50 Hz IMU, 100 Hz PPG,
   16 kHz audio, CPU in `wfi`) on the gate-level netlist. It records a 20 ms
   window as SAIF (toggle counts per net) and runs OpenROAD `report_power` on
   the typical corner. The testbench clock is 20 MHz, so the time values are
   rescaled ×0.4 to the chip's 50 MHz: same work per cycle, 2.5× the rate.
   Standard-cell and SRAM model internals are not traced; their pins are.
   OpenSTA annotates *cell pins*, not nets, and rejects names containing ':'
   or starting with '$'. So `scripts/saif_window.py` renames them (and the
   simulated netlist the same way), and `scripts/saif_to_pins.py` puts each
   net's activity on every pin it connects: 193,052 of 193,955 pins come from
   simulation. For power only, the JTAG clock is idle and the reference clock
   is the real 32.768 kHz.
   *Not included before layout:* clock-tree buffers and wire capacitance,
   which add to the clock power after Phase 7.
5. **Power result and the decision it raises (D13).** S1/S2/S3 = 4.80 / 6.58 /
   7.58 mW (≈ 4.2 / 6.0 / 7.0 without the testbench's busy JTAG port), against
   targets of 1.5 / 2.0 / 3.0 mW. Over 80 % is clock power in idle flip-flops:
   - the CPU core keeps its clock during `wfi` (1.6 mW): CVE2 has no clock gate;
   - Croc's UART, GPIO, timers and debug module are always clocked (~1.6 mW);
   - whole-block WSH gates run the datapaths at 50 MHz while they are busy
     ~0.01 % of the time (up to 3 mW).

   Proposed fixes, in order:
   1. gate the core clock in `core_wrap` while the core sleeps (a core
      configuration change, so it gets its own ADR);
   2. enable each WSH datapath clock only while a sample is in flight;
   3. gate idle Croc peripherals and the debug module;
   4. a slower idle clock.

   Not done in Phase 6, whose task is to measure. The owner decides whether
   to do them before layout (Phase 7) or after.
