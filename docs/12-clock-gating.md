# 12: Stopping idle clocks (Phase 11, v2)

**In one paragraph.** v1 used 3 to 4 times its power target, and about 90 % of that went into clocking circuits that had nothing to do. Now every large block gets a clock only while it has work.
Before layout, power falls from 4.80 / 6.58 / 7.58 mW to **0.63 / 0.63 / 1.15 mW** (idle / sensing / listening), about half of this phase's limits. The CPU still wakes in 54 clock cycles, no detector result
changed, and a mathematical proof shows that no clock ever stops too early. The cost is about 0.3 kGE (0.3 % of the logic). The real test, a layout with its clock wiring, comes in Phases 12 and 13.

## Terms

- **Clock**: the signal that ticks 50 million times a second and tells every memory cell when to take its next value.
- **Register** (flip-flop): a one-bit memory cell. It uses energy on every tick, even if its value stays the same.
- **Clock gate**: a small cell that lets ticks through or holds them back.
- **`wfi`** ("wait for interrupt"): the instruction that puts the CPU to sleep until something needs it.
- **Bus**: the shared connection through which the CPU, the debugger and the voice recorder reach memory and all blocks.
- **Formal proof**: a program shows that a claim holds for every possible input and any length of time, not only for the cases we simulated.
- **kGE**: area, in thousands of simple logic gates.

## The idea

A sleeping watch hub does very little: a sensor read takes a few hundred ticks, a hundred times a second. In v1 all registers were ticking anyway.

```mermaid
flowchart LR
  CLK([50 MHz clock]) --> AON[Always on:<br/>timer, watchdog, interrupts]
  CLK --> G1{gate} --> CPU[CPU]
  CLK --> G2{gate} --> BUS[Bus, debug module,<br/>boot ROM, registers]
  CLK --> G3{gate} --> P[UART, GPIO, timer]
  CLK --> G4{gate} --> S[SPI]
  CLK --> G5{gate} --> E[Signal engine]
  CLK --> G6{gate} --> V[Voice detector]
```

| Gate | Open while |
|---|---|
| CPU | it runs, or an interrupt or the debugger calls |
| Bus and everything that only answers it | the CPU, the debugger or the voice recorder is awake |
| UART, GPIO, Croc's timer (one each) | the bus is awake, or firmware asks for it (`PERIPH_EN`, the default) |
| SPI, signal engine, voice detector (one each) | a transfer or a sample is in progress, or the bus is awake |

Firmware can hold any automatic gate open with `CLKCTL.GATE_FORCE`. If a gate turned out to be wrong in silicon, one register write would work around it. All gates are open during reset.

## Results

| Acceptance criterion | Result | Evidence |
|---|---|---|
| 1. Before layout ≤ 1.2 / 1.6 / 2.4 mW | PASS | 0.63 / 0.63 / 1.15 mW, `scripts/power.sh` |
| 2. Bit-exact benches, demo and full regression pass; wake-up ≤ 56 cycles | PASS | `scripts/regress.sh --gl`; 54 cycles |
| 3. Proofs: nothing lost behind a closed gate, every gate reopens | PASS | `scripts/run_formal.sh`, `formal/gate_*.sby` |
| 4. A debugger attaches to a sleeping chip; gates open during reset | PASS | tests `attach`, `gl_attach`; check in the testbench |

**Where the power went** (mW at 50 MHz, typical chip, before layout, simulated on the synthesized gates over 20 ms at real sensor rates):

| | Idle v1 | Idle now | Sensing v1 | Sensing now | Listening v1 | Listening now |
|---|---|---|---|---|---|---|
| Sensor-hub blocks | 0.46 | 0.26 | 2.25 | 0.26 | 2.97 | 0.50 |
| CPU | 1.59 | 0.003 | 1.59 | 0.003 | 1.59 | 0.003 |
| Bus, UART, GPIO, timers | 1.06 | 0.15 | 1.06 | 0.15 | 1.06 | 0.15 |
| Debug module and JTAG | 1.09 | 0.10 | 1.09 | 0.10 | 1.09 | 0.10 |
| Memory, clock pin, other pins | 0.59 | 0.12 | 0.59 | 0.12 | 0.87 | 0.40 |
| **Total** | **4.80** | **0.63** | **6.58** | **0.63** | **7.58** | **1.15** |

About 0.56 mW of each v1 figure came from the test setup, which kept the debug port busy. It now releases the port first, as in a real watch. Without that artifact v1 was at about 4.2 / 6.0 / 7.0 mW, so
the chip itself improved about 6 to 9 times.

**Sensing costs almost nothing extra,** which looked wrong at first. It is right: in 20 ms the SPI block ran for 980 ticks and the signal engine for 137, out of a million.

| Synthesis, IHP | Phase 10 | Phase 11 |
|---|---|---|
| Whole-chip logic | 104.6 kGE | 104.9 kGE |
| System-clock slack before layout, typical corner | +6.57 ns | +6.78 ns |

## The trade-offs

**One gate for the whole bus.** The plan had separate gates for the debug module and for the sensor hub's registers. But only three parts of the chip can start a bus request. If all three sleep, nothing on the
bus can happen. One simple condition covers it all, saves more, and depends on a handful of registers instead of on an address. That keeps the clock gates out of the slowest paths, which Phase 12 has to shorten.

**Let hardware decide, not firmware.** v1 already had gates that firmware could switch. Firmware would have to switch them around each sample, and a mistake would lose data silently. Now each block says itself when it needs ticks.

**What still ticks.** Of the 0.63 mW at idle, the always-on timer and watchdog take about 0.2, Croc's second timer (CLINT) 0.1, the debug port's crossing logic 0.1 and the clock pin 0.08. These would be next, but the target is met without them.

**What firmware has to know:**
- The CPU's cycle counter (`mcycle`) stops during sleep. Use the always-on timer to measure time.
- If firmware lets the UART sleep, it must send everything before `wfi` (`uart_write_flush()`). A sleeping UART cannot receive.

## How we know that no clock stops too early

This is the dangerous part. A gate that closes one tick early could lose a sample, or leave a chip that never wakes. Simulation cannot rule that out, because it only tries some cases.

So `formal/gate_check.py` turns the question round. It takes the block *without* its gate, and claims for every register: "whenever the gate would be closed, your value would not have changed anyway". If that is
true, nobody can notice that the clock stopped. A solver proves it for every possible input. The script finds the registers by itself, so none can be forgotten.

| Gate | Register bits covered | Time |
|---|---|---|
| CPU | 1,906 | about 2 min |
| Bus, with the real crossbar, debug module and memory interface | 1,196 | 30 s |
| Signal engine | 2,135 | about 2 min |
| Voice detector | 632 | 5 s |
| SPI | 425 | 2 s |

Two checks on the proof itself: extra runs show that every gate does close after being open, so the claims are not empty; and four deliberately broken versions of the bus gate all failed.

A few registers are left out by name, each with its reason in the `.sby` file. Most hold read data that is only looked at one tick after a request, when it is fresh. The bus proof makes one assumption:
the debugger sends no new command during the few ticks in which its own previous request waits for the bus. Over JTAG a command takes more than 40 debug-clock ticks.

## What broke

1. **SPI: switching the block off mid-transfer left the sensor selected.** The block needed one more tick to release its select wire, and no longer got it. No simulation had tried this; the proof found it.
2. **Debug module: the same kind of mistake, twice.** Switching it off is itself a reset that needs one more tick, and a bus access still in flight needs its answer. Both now hold the gate open.
3. **The power measurement missed two of three sensor reads.** Its 20 ms window closed on exactly the tick at which the motion sensor is read. It has been like that since Phase 6. The effect on v1's numbers was negligible, because v1 burned the
   same power with or without a sample. The window now starts 1 ms later and contains all three.
4. **The GPIO block could not sleep,** because the microphone and SPI data came in through its input stage. They now have their own.
5. **The layout tool got stuck.** To save clock power, it merges neighbouring flip-flops into cells of two or four, and looks for the best grouping without a time limit. With the new clock branches one group was too hard, and
   GitHub's layout check ran for 5 hours without a result. Smaller groups (80 instead of 500 flip-flops) finish in half a minute and are about as good.
6. **Then one spot would not route.** The next run got down to 7 wiring violations, all within about 25 µm in the signal engine, where a selector packs twice the usual number of pins. The remedy was to place all cells a little
   less densely (50 % instead of 55 %).
   That moved the problem: three violations stayed at a corner of the lower memory block, where its power
   ring leaves little room for wires. The wiring plan now treats the area around those corners as mostly
   full, so fewer wires go there (119 instead of 151).
7. **The last five violations were our own clock wires.** By default the layout tool keeps double spacing around
   the top wires of every clock tree. Each gated branch counts as a tree, so 25 wires now had that rule, some of
   them in cell rows too dense for it. All five violations left were on those wires, so we switched the rule off.
   Timing before detailed routing did not change. The cost is that a neighbouring signal can now disturb a clock
   wire slightly, which the final timing check (Phase 13) has to cover.

## What is not covered

- **Layout.** These numbers have no wires and no clock tree. In v1, layout added 1.2 to 1.7 mW. There are now ten clock branches to balance. Phase 13's limits are 1.5 / 2.0 / 3.0 mW after layout.
- **Leakage at high temperature.** Power is for a typical chip at 25 °C.
- **GF180.** Its gates have not been rebuilt with this change (Phase 14).

## Questions an engineering leader would ask

**Is 0.63 mW good?** It meets our target. Commercial sensor hubs idle at microwatts, because they switch off the 50 MHz clock altogether and wait on a 32 kHz one. Ours has only the fast clock.

**Could a gate still fail in silicon?** The logic is proven, but a layout can add timing problems the proof does not see. Sign-off checks those, and each automatic gate has a bit that holds it open.

**Why didn't v1 do this?** v1 took Croc as it was and had gates only around our own blocks, switched by firmware. Measuring v1 showed where the power really went.

**Does it make the chip slower?** No. Wake-up takes 54 ticks, about 1 µs, as before.

**Can a developer still debug a sleeping chip?** Yes. A debugger request wakes the bus and the CPU, and that is tested on the synthesized gates. The bus then stays clocked, so measure power without a debugger attached.
