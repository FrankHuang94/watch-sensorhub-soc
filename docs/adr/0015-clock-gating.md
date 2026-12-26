# ADR 0015: Automatic clock gating

- Status: accepted (Phase 11, 2026-12-25). Implements D27, approved with `docs/10-v2-plan.md`; answers D13.

## Context

On the v1.0 layout about 90 % of the power goes into clocking registers that do not change. The CPU sleeps 99 % of the time with its clock running, and so do the bus, the debug module and the sensor blocks.

## Decisions

1. **The CPU's clock stops in `wfi`,** with one gate in `core_wrap.sv`. It is open while the core reports busy, for one more cycle after that, and as soon as an enabled interrupt or a debug request is pending.
   The core's own files are unchanged (D27).
2. **One gate for everything behind the bus** (`clk_bus`): crossbar, memory interface, debug module, boot ROM, SoC control and the sensor hub's register adapters. A bus request can only come from a manager that
   is awake, so the gate is open while the CPU, the debug module or the voice detector's ring writer is. *Changed from the plan,* which had separate gates for the debug module and the registers, and the bus
   only as a fallback. One condition is simpler to prove, saves more, and is made of a few registers: no address path ends in a clock gate, which matters for the slow corner (Phase 12).
3. **SPI, signal engine and voice detector ask for their own clock.** Each has an output `clk_need_o`: "I change state this cycle". The gate is `CLK_EN and (need or bus awake or forced)`.
   `CLK_EN` keeps its v1 meaning as the master switch. I2S keeps only that switch: its bit clock is made from the main clock, so it is never idle while on.
4. **UART, GPIO and Croc's timer:** `CLKCTL.PERIPH_EN`, on after reset, so v1 firmware behaves as before. With a bit cleared the block still works while the CPU is awake and stops when it sleeps.
5. **`CLKCTL.GATE_FORCE`:** one bit per automatic gate holds it open. It is the way out if a gate turns out to be wrong in silicon.
6. **All gates are open during reset** and in test mode.
7. **The microphone and SPI inputs get their own synchronizers** in the user domain. In v1 they shared the GPIO block's, which would have kept the GPIO clock running.
8. **Not gated:** the always-on timer and watchdog, CLINT, the clock and pin control registers, and the JTAG interface's side of the main clock. They must notice events while everything else sleeps.

## How we know that no gate closes too early

`formal/gate_check.py` takes the block without its gate and adds one claim per register: *whenever the gate would be closed, this register would keep its value anyway*. A solver then proves all of them for any
input and any length of time. If that holds, stopping the clock cannot be noticed. The script finds the registers itself, so none can be forgotten.

Registers left out, each because its value is used only right after a new clock edge has renewed it: response tags and read data that are valid only in the cycle after a request (memory interface, boot ROM, SoC control,
debug module), and the CPU controller's `enter_debug_mode_prio_q`. `mcycle` is left out because it is meant to stop.

What the proof rests on:

- The CPU, the voice detector and the bus are proven separately. The bus proof uses stand-ins for the first two that obey only three rules: a request stays, with its address, until it is granted;
  at most two answers are outstanding; and nothing is requested or outstanding once the block no longer calls itself awake. The CPU (`gate_core.sby`) and the ring writer (`vad.sby`) are proven to keep them.
- One assumption about the debugger: no new command while the debug module's previous bus request still waits for its grant. A command takes more than 40 JTAG clocks, a grant a few system clocks.
- Not covered: a soft reset of the voice detector (`SOFT_RST`) while a ring write is in flight. The CPU or debugger that writes `SOFT_RST` is awake at that moment, so the bus clock runs.
- The `closes` tasks show that each gate does close, and four broken versions of the bus condition were each rejected.

## Consequences

- **`mcycle` does not count while the CPU sleeps.** Firmware that measures time must use the always-on timer.
- With its `PERIPH_EN` bit cleared, the UART cannot receive or finish sending during sleep, GPIO edges are not seen and Croc's timer pauses. Firmware must call `uart_write_flush()` before `wfi`.
- While a debugger is attached (`dmactive` = 1), the bus stays clocked. Power must be measured without one.
- **The layout script limits flip-flop merging to groups of 80** (`cluster_flops -max_split_size 80`, default 500). The tool solves each group exactly, without a time limit; with the new clock branches one group never
  finished, and GitHub's layout job ran into its 5-hour limit on PR #15. Run time depends on luck above about 100: size 350 took over 300 s, 250 took 51 s, 150 took 191 s, 80 took 35 s. Merging is about as good
  (2,583 flip-flop cells, against 2,497 in the Phase 10 layout).
- **Placement density 0.50 instead of 0.55** (ADR 0011 item 5), and two free sites instead of one on each side of `AOI221` and `AND4` gates. With 0.55 the next run on PR #15 stopped at 7 routing violations after 42 passes, all in one spot
  of about 25 µm in the signal engine's configuration selector: 188 pins in a tile whose median is 86. The hold buffers for the new clock branches (398, Phase 10: 110) are not involved: none is near that spot.
  At 0.50 the tile has 155 pins. Wider spacing alone did not help, because global placement ignores it.
- **Room kept free at the SRAM corners in global routing** (`04_routing.tcl`). At 0.50 that spot routed, but
  the run stopped at 3 violations after 45 passes, on GitHub and on the VM alike. At pass 15, 156 of the 189
  violations left were at one corner of the lower SRAM, where its power ring turns. The global router does
  not see how little room is left there. `set_global_routing_region_adjustment` now marks 60 % of
  Metal2-4 as used in a 25 µm square at each SRAM corner that faces the logic. In the wiring plan, 119 nets
  instead of 151 pass the bad corner; timing before detailed routing is unchanged (+0.01 ns setup, 0 hold
  violations).
- **No double-spacing rule on clock nets** (`clock_tree_synthesis -apply_ndr none` in `03_cts.tcl`). With room
  at the corners the run went further, but stopped at 5 violations from pass 28 on, all of them between an
  ordinary signal and a clock net that carries the tool's default rule for the top of a clock tree
  (0.44 um spacing on Metal2-4). Every gated branch is a tree of its own with its own top, so 25 nets had
  the rule (v1: 17), some of them short nets inside dense cell rows. Without the rule the clock tree has the
  same 326 buffers, and timing before detailed routing is unchanged (+0.01 ns setup, 0 hold violations).
  The cost: a clock wire may now run next to a switching signal, which can shift its edges slightly.
  Phase 13's timing sign-off, with extracted wires, has to cover that.
- A layout now has ten clock branches instead of five; the clock tree must balance them (Phases 12 and 13).
