# 13: Making the worst chip fast enough (Phase 12, v2)

**In one paragraph.** Chips from the same factory are not equally fast. v1 ran at 50 MHz as a typical chip, but a weak chip at low voltage and high temperature managed only about 32 MHz. A trial layout of the new design now reaches
**50 MHz in that worst case too, with 0.80 ns to spare**. It took three things together: showing the layout tools the worst case, building the CPU from faster gates, and cutting the longest paths with registers.
The cost is 7 % more logic and one extra clock cycle when firmware talks to a peripheral. Sensor results did not change by a single bit, and neither did power. A trial is not yet a chip: the final proof is the full sign-off in Phase 13.

## Terms

- **Corner**: one combination of transistor strength, voltage and temperature. We use three: *typical* (1.2 V, 25 °C), *fast* (strong transistors, high voltage, cold) and *slow* (weak transistors, 1.08 V, 125 °C).
- **Path**: the logic between two registers. Its signal has one clock period, 20 ns at 50 MHz, to get through.
- **Slack**: the time left over. Negative slack means that the path is too slow.
- **Setup and hold**: data must arrive before the clock tick (setup, critical at the slow corner) and must not change too soon after it (hold, critical at the fast corner).
- **Synthesis recipe**: the script that turns the design into gates, aiming at small area or at high speed.
- **Trial layout**: placement, clock tree and planned wiring, but not every final wire. It takes about 20 minutes to an hour, not 3 to 5 hours.
- **kGE**: area, in thousands of simple logic gates.

## Why it matters

A gate at the slow corner takes about 1.6 times as long as in a typical chip. If the product promises 50 MHz, there are only two honest options for weak chips: make them pass, or test every chip and throw the slow ones away.
A slower clock for everyone was our fallback (decision D28). It turned out not to be needed.

## Results

| Acceptance criterion | Result | Evidence |
|---|---|---|
| 1. Trial layout at 50 MHz: setup ≥ +0.5 ns at the slow corner, hold ≥ 0 at the fast one | PASS | **+0.80 ns** setup, **+0.04 ns** hold, no violations at any corner |
| 2. Sensor hub ≤ 60 kGE, whole chip ≤ 115 kGE | PASS | 49.3 and 112.2 kGE |
| 3. Full regression and gate-level tests pass; added registers have an ADR | PASS | `scripts/regress.sh --gl`: 44 chip-level runs and the unit suite; ADR 0016 |

One check has slightly less room than 0.5 ns: signals that cross from the debugger's clock to ours have 0.499 ns left of a 6 ns allowance. That allowance is our own choice, not the clock. Against the 20 ns clock period, the same path has 6.5 ns to spare.

**How the slow corner improved** (worst system-clock slack, 50 MHz):

| Design | Slack | Whole chip |
|---|---|---|
| Phase 11 layout | −11.4 ns | 104.9 kGE |
| Tools see the slow corner, faster gates for CPU and bus | about −2 ns when stopped, hardly improving any more | 111.8 kGE |
| + register on the bus, signal engine split once | −0.25 ns | 111.4 kGE |
| + signal engine split again, tools aim at a margin | **+0.80 ns** | 112.2 kGE |

The first row is measured with the real wires. The others are estimates from the planned wiring. We checked the method on the Phase 11 layout: the estimate said −12.1 ns where the real wires gave −11.4, so it errs on the safe side.

Power before layout stays at 0.63 / 0.63 / 1.16 mW (idle / sensing / listening).

## What we changed

**1. The tools now see the worst case.** Until now the layout tool only knew typical and fast chips. It had no reason to repair a path that was fine in both. Now it places, builds the clock tree and wires with all three corners in view.

**2. Speed where it helps, small gates elsewhere.** The CPU, the bus and the peripherals use the speed recipe, and an adder that computes its carries in parallel. The sensor hub works for a few ticks per sample and keeps the small gates.

**3. A stop on the way to the peripherals.** The worst path went from the CPU's adder, through the bus, to a sensor-hub register and back to the CPU, all in one tick:

```mermaid
flowchart LR
  A[CPU adds<br/>an address] --> B[Bus picks<br/>the target] --> R[[new register]] --> C[Sensor hub or<br/>peripheral answers]
  B --> M[Memory]
```

The new register splits it in two. Memory does not pass it, so the program itself runs as fast as before. The boot ROM does: loading the demo from flash takes 29.7 ms instead of 15.8 ms (found in Phase 13).

**4. The signal engine does less per step.** Rounding, finding a peak and deciding whether it is a real step or heartbeat were one long step. They are three now. A sample takes 14 ticks, not 12, out of a million between two samples.

## The trade-offs

| Choice | We get | We pay |
|---|---|---|
| Speed recipe for the CPU only, not for everything | most of the speed | 7 kGE. The speed recipe for the whole chip costs far more (Phase 6) |
| Register on the bus | the longest path is gone | peripheral accesses take one tick more; the interrupt handler starts 65 ticks after an event, not 54 (0.2 µs) |
| Hold margin of 0.13 ns, not 0.2 | 910 extra delay buffers, not 6,272 | less reserve for the final wires |
| JTAG debugger at 25 MHz, not 40 | the debug port also works in a weak chip | loading a program over JTAG takes longer |

The wake pin does not go through the bus. It still reacts within 2 ticks.

**The limits we relaxed.** Two of the numbers became easier because we changed the requirement, not the chip: the debugger's clock (40 to 25 MHz) and the crossing allowance (3 to 6 ns).
Neither touches the 50 MHz clock. The crossing is safe up to a full period (20 ns); 3 ns was Croc's own goal for a 100 MHz chip.

## What broke

1. **Tools alone were not enough.** The first trial had only changes 1 and 2. Its final repair started at −3.75 ns and hardly gained any more at about −2, where we stopped it.
2. **A harmless path drew all the effort.** A repair run stayed at −1.4 ns on a debug crossing that has 20 ns in reality, but whose limit said 3. The tool works on what the constraints say, not on what matters.
3. **Too much safety is expensive.** We raised the hold margin to 0.2 ns, and the tool added 6,272 buffers. A histogram showed why: from 0.14 ns on, thousands of ordinary paths count as "too close".
4. **The bus proof had to learn about waiting.** Phase 11 proved that the bus clock never stops while a request is open, assuming each answer comes one tick later. With the new register it can be two. The proof now covers both, and passes.
5. **Wires had no resistance.** After the wiring plan, one setting made the three most used wire layers look perfect. That was already known from Phase 8, and is now fixed. Earlier estimates at that stage were too optimistic.

## Questions an engineering leader would ask

**Is 50 MHz now guaranteed for every chip?** Not yet. A trial layout uses planned wires. Phase 13 repeats the check with the final ones, at three corners. The 0.8 ns are the reserve for that.

**Why not simply run slower? The CPU sleeps 99 % of the time.** That was the fallback, and it would have worked. But it changes the dividers for the microphone and the sensors, and it costs response time. Since 7 % more logic was enough, the simpler product story wins.

**What limits the speed now?** A noise calculation in the voice detector, then memory accesses by the CPU. Several blocks are now about equally slow, so there is no single cheap fix left. Going far beyond 50 MHz would need a different CPU pipeline.

**Did the extra gates cost power?** Not measurably before layout: gates that are not clocked hardly use any. More area means longer wires, so Phase 13 measures it again.

**How do we know that the algorithms still give the same answers?** Every motion and pulse test trace runs through the hardware and the Python model, and every result must match exactly. All do. The complete demo also gives the same steps, heart rate and events.

**What about the GF180 version?** It does not have these changes yet. It runs at 10 MHz at all corners, so it does not need the faster gates. It would take over the bus register and the signal engine in Phase 14.

## For the next phase

- Lay out the final version, extract the wires, and check all three corners. If hold falls short at the fast corner, raise `-hold_margin` a little, not to 0.2.
- Check the clock wires for coupling, since they no longer get double spacing.
- D30 (tell the watch that booting failed) must be decided before that layout, because the boot program becomes fixed.
