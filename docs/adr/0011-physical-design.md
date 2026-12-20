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

1. **Floorplan: SRAM banks in the top-left and bottom-left corners.** Two 784 µm macros
   don't fit side by side in the 1,394 µm core of Croc's 1,916 µm die.
   - Bank 0 stays where Croc puts it (top left, pins facing down). Bank 1 is mirrored (`MX`) in the bottom-left corner, pins facing up. Both sit 6 rows from the core edge (the tap-cell rule).
   - The pins face each other across a 678 µm logic band that also opens onto the 589 µm logic column on the right, so no SRAM net has to cross a macro (over a macro only TopMetal1 is free).
   - *Rejected:* stacking the banks with a 47 µm shared pin channel (first two backend runs, see `docs/07-physical-design.md`): at Croc's 0.70 density the cells packed at 68-84 % beside the SRAMs and detailed routing stalled at 9,418 violations; at 0.55 the placer put read-data logic below the lower bank and global routing overflowed 4,736 times over the macros.
   - *Rejected:* a 2.2 mm die with the banks side by side: +32 % silicon.
2. **Power grid for the new macro.** The 1024×64 macro has the same
   power-pin pattern as the 512×32: logic power in the bottom 38.8 µm, array
   power above. So Croc's TopMetal1 stripe offsets (27 and 125 µm from the
   macro origin) still land in the right windows.
   - Each bank gets its own pair of stripe sets. The mirrored bank uses mirrored offsets.
   - Croc's general TopMetal1 straps keep Croc's pad-aligned grid but now cover the band between the banks (7 straps); offset and count are computed from the bank positions, no longer hard-coded.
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
5. **Placement density 0.55 (Croc: 0.70).** `WSH_PLACE_DENSITY` in
   `02_placement.tcl`. With 2.3× Croc's logic, 0.70 packed cells so tightly
   next to the SRAMs that detailed routing could not converge; 0.55 spreads them
   over the whole free core (core utilization 57.5 % with the SRAMs).
6. **Staged detailed routing.** Detailed routing takes hours on 4 vCPUs and
   saves nothing until it ends; a container restart lost a 5.7 h route.
   `WSH_DRT_END_ITER` caps the passes of the first stage, which is then saved;
   `scripts/04b_drt_continue.tcl` reloads the routed checkpoint and continues,
   because OpenROAD's detailed router keeps existing wires when run again
   (checked on the Phase 0 layout: 52 violations after one pass from a clean
   route, versus about 75,000 from scratch).
   Measured cost: each restart replays the router's early passes, which
   re-disturb clean wiring (50 → 128 → 58 in one stage), so stages converge
   much more slowly than one continuous run.
7. **Hotspot ECO script (tried, did not close routing).**
   `openroad/scripts/04x_eco_hotspot.tcl` loads the routed checkpoint, takes the
   cells inside `WSH_ECO_BOX`, pads them by `WSH_ECO_PAD` sites and re-legalises
   (or, with pad 0, moves nothing), deletes the wiring of their nets, runs a
   fresh global route and detailed-routes. With pad 2 it moved 100 cells (max
   18 µm) and unrouted 328 nets, but the router stopped with DRT-0206
   (checkConnectivity) after 4 passes; with pad 0 it re-routed 478 nets to 393
   violations. Kept in the repository because the mechanics work and a smaller
   box may suit a future, isolated hotspot. Open blocker: STATUS.md B1.
8. **Calibrated wire RC for every pre-route estimate.** OpenRCX with IHP's
   pattern rules (`ihp13/sg13cmos5l/libs.tech/librelane/IHP_rcx_patterns.rules`,
   a link to the SG13G2 file; our 5-layer stack shares Metal1-4 with it and
   uses TopMetal1 for under 0.3 % of wiring) measured 0.185 fF/µm and
   3.76 Ω/µm (vias included) on the routed chip, against the 0.092 fF/µm and
   0.52 Ω/µm Croc takes from the Metal3 LEF entry. `setDefaultParasitics` now
   uses the measured values for placement estimates (`set_wire_rc`) and for
   global-routing estimates (`set_layer_rc` on Metal2-4); `WSH_WIRE_RC=lef`
   restores Croc's. Post-route sign-off uses OpenRCX directly
   (`scripts/sta_postroute.tcl`). Alternative rejected: keep Croc's estimate
   and fix timing after routing, which needs an ECO route on a nearly full
   design and gave −6.6 ns to recover.
9. **Pin-access padding.** One empty site on each side of the 58 standard-cell
   types with four or more inputs (`wsh_apply_padding` in
   `floorplan_util.tcl`, called by stages 02-04; `WSH_PAD_SITES`), +4.5 % cell
   area. It removed the routing hotspot of blocker B1; alternatives were an RTL
   change to the signal engine or an uninterrupted 6-8 h route with no
   guarantee of zero.
10. **Sign-off: DRC waivers and LVS scope.** DRC runs IHP's full deck, recommended
    rules included; the `Pad.fR_*`, `Pad.dR`, `Pad.d1R` markers are recommended rules
    at Croc's unchanged pad ring and are waived. LVS uses a patched copy of IHP's deck
    (`scripts/lvs_deck.patch`, applied by `scripts/run_lvs.sh` to `build/lvs/deck`;
    the vendored PDK is untouched): the RF-MOS mapping skips its `Netlist#purge` when
    no RF device exists (> 4 h otherwise), and three switches flatten, drop or
    black-box cells. Scope: pad-ring cells and SRAM macros are dropped on both sides
    (foundry IP; their layout pins carry no labels the deck reads), the double-height
    `DFFRQ4X*` cells are flattened. Result: match, 0 errors. Alternative rejected:
    labelling the macro pins from LEF in a GDS copy (more code, and the foundry
    already verifies those cells). `run_finishing.sh` defaults `PDK_ROOT`/`PDK` for
    the PDK filler, and `run_drc.sh` takes `DRC_GDS`/`DRC_RUN_DIR`.
11. **Gap fill for Metal1-4 density.** IHP's filler places fixed 1 µm squares on a
    grid, which left the logic column at 22.8-25.9 % metal coverage against the 25 %
    `MxFil.h` minimum. `klayout/scripts/gap_fill.py` (`run_finishing.sh --gap-fill`)
    fills the space the PDK macro also allows (same exclusions, 0.42 µm from metal)
    with shapes cut to ≤ 5 µm (slit rule) and opened to ≥ 1 µm (`MxFil.a1`), only
    until each ~401 µm tile reaches 38 %, so the 60 % global and 75 % window maxima
    hold. Result: every 800 µm window at 31-58 %. Alternatives rejected: lower
    placement density (re-layout, 2.5 h, and fewer cells per window does not add
    metal) and OpenROAD `density_fill` (also grid-based).
    Every piece must also pass the fill-shape rules on its own: Manhattan edges only,
    all corners on the 5 nm drawing grid (`3.1 Offgrid`), width 1-5 µm (`MxFil.a1/a2`),
    0.42 µm to other fill (`MxFil.b`) and to wiring (`MxFil.c`). The first version
    failed these with about 3,300 markers, because its clean-up cut around check
    markers whose edges are angled and end between grid points. The cut-outs are now
    bounding boxes snapped to the grid, and any piece still off-grid or non-Manhattan
    is dropped. `klayout/scripts/fill_check.py` re-runs these rules in about 5 minutes,
    before the 4-hour deck.
