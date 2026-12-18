# ADR 0011: Physical design: SRAM floorplan, post-route checks and their tooling

- Status: accepted (Phase 7, 2026-12-18). **Owner review requested** for items 1 and 4.

## Context

Phase 7 takes the Phase 6 netlist (area-oriented synthesis, 50 MHz) through
Croc's backend on IHP SG13CMOS5L. Croc's backend scripts were written for its
original SRAM: 2 × 512 × 32, one 416 × 191 µm macro per bank. The 16 KiB SRAM
of ADR 0002 has two banks of 2048 × 32 words, each folded by `tc_sram_impl`
into one RM_IHPSG13_1P_1024x64 macro of 784 × 336 µm. That broke Croc's
floorplan (and its GitHub backend job) in Phase 2. D13 (clock gating) was
deferred until after layout by the owner.

## Decisions

1. **Floorplan: stack the two SRAM banks at the top left.** Two 784 µm macros
   don't fit side by side in the 1,394 µm core of Croc's 1,916 µm die.
   - Bank 0 stays where Croc puts it (top left, pins facing down). Bank 1 is mirrored (`MX`) just below it, pins facing up. The two pin rows face one shared 47 µm (14-row) channel.
   - The logic gets the full-height 589 µm column to the right and the area below the banks.
   - The die size is unchanged. *Alternative:* a 2.2 mm die with the banks side by side: +21 % silicon, rejected.
2. **Power grid for the new macro.** The 1024×64 macro has the same
   power-pin pattern as the 512×32: logic power in the bottom 38.8 µm, array
   power above. So Croc's TopMetal1 stripe offsets (27 and 125 µm from the
   macro origin) still land in the right windows.
   - Each bank gets its own pair of stripe sets. The mirrored bank uses mirrored offsets.
   - Croc's general TopMetal1 straps stop below the lower bank. The count is computed, no longer hard-coded at 13.
   - The macro type comes from `openroad/src/instances.tcl` (`SramMaster`).
3. **Gate-level simulation of the routed chip needs simulation-only cell models.**
   - Placement merges flip-flops into multi-bit cells (`DFFRQ4X1`: 927 instances; `DFFRQ2X1`; …). Their PDK models are sequential primitive tables, which Verilator does not simulate correctly. Croc's patch only covers `DFFQX1` and `DFFRQX1`, the flops synthesis emits.
   - `scripts/ez130_sim_models.py` writes a simulation copy of the cell library where every edge-triggered flip-flop has a plain behavioural body with the same ports.
   - `rtl/test/wsh_io_sim.sv` gives the input-only and output-only pads a directed `pad` pin.
   - Fillers, bond pads and corner/filler pads (no logic) are dropped.
   - `scripts/sim_routed.sh` runs firmware on the routed `croc_chip` through its pins.
   - Like Croc's other netlist simulation, it ignores delays: it checks the routed logic (every buffer, hold and clock-tree cell) while post-route STA checks the timing.
4. **Sign-off additions beyond Croc's flow.** `scripts/fetch_pdk_extras.sh`
   takes two files from the pinned EZ130 8T archive (same SHA-256 as the PDK
   manifest; kept out of git as PDK files):
   - **the transistor netlist (CDL) of every standard cell**, for LVS. With the IHP SRAM and I/O CDLs and `scripts/verilog2spice.py` (routed Verilog → SPICE), IHP's KLayout LVS deck for SG13CMOS5L can compare the whole chip;
   - **the slow-corner library** (1.08 V, 125 °C) for a post-route setup check at the worst case. Croc's flow times only the typical and fast corners. SRAM and I/O have typical/fast libraries only, so they stay typical in that check.
