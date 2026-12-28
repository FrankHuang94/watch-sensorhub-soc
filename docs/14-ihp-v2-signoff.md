# 14 — The final v2 layout and its sign-off (IHP 130 nm)

**Phase 13 of WSH-1.** v1.0 was a chip you could manufacture but would not want in a watch: it used three to four times its power budget, slow parts ran at 31 MHz instead of 50, and it could not
start without a debugger. Phases 10 to 12 fixed all three in the design. This phase turns that design into the final layout, checks the exact file a foundry would get, and packages it as **v2.0**.

![The v2 layout](img/layout_v2_chip.png)

*2.0 × 2.0 mm, the same size as v1.0. The two memory banks are on the left; the logic fills the space between and beside them.*

## The result

| Criterion | Result | v1.0 |
|---|---|---|
| Wiring violations | **0** | 0 |
| Full design rules, all 33 rule tables | **0 required** (873 pad-spacing recommendations waived, as in v1.0) | 0 required |
| Layout matches the schematic (fill and seal ring included) | **match, 0 errors** | match |
| Setup margin, slow corner (1.08 V, 125 °C) | **+0.53 ns at 50 MHz** | −12.0 ns |
| Setup margin, typical / fast corner | +3.80 / +4.57 ns | +0.28 ns / not reported |
| Hold margin, fast / typical / slow corner | +0.026 / +0.108 / +0.228 ns | +0.02 ns fast |
| Antenna rule at every manufacturing step | **0 nets** over the limit | 192 nets |
| Power idle / sensing / listening | **1.07 / 1.07 / 1.66 mW** (limits 1.5 / 2.0 / 3.0) | 5.97 / 8.09 / 9.25 mW |
| Firmware on the routed gates | **18 of 18**, including boot from flash and watchdog restart | 3 of 3 |
| Drop in supply voltage, at 40 mW | **1.15 %** (13.8 mV) | 1.1 % |

**Setup** asks whether a signal arrives before the clock edge that needs it; a slower clock helps. **Hold** asks whether it stays long enough after the edge; no clock setting helps, so a hold miss is a dead chip.
A **corner** is a combination of manufacturing spread, voltage and temperature. Slow parts are worst for setup, fast parts for hold.

## What happened between the design and the file

1. **Synthesis and layout** as in Phase 12: 112 kGE, 61 % of the core used, 0 wiring violations after 15 passes.
2. **Measure the real wires** (extraction) and check timing at three corners. Two inputs missed hold by 5 and 4 picoseconds.
3. **Repair on the finished layout.** 16 small buffers, placed in existing gaps, for every input with less than 25 ps left. Nothing else moves. Such a late local change is called an **ECO**.
4. **Antenna repair** (next section): 611 protection diodes.
5. **Check timing again.** The diodes had moved some wires, and one input was 4 ps short. 12 more buffers, and everything passes.
6. **Fill and seal ring**, then every sign-off check on that one file.

To repeat it, after `openroad/run_backend.sh --all`:

```sh
cd openroad
WSH_SLOW_CORNER=1 CHECKPOINT=04_croc.routed STA_OUT=$PWD/../build/sta1 openroad -exit scripts/sta_postroute.tcl   # extracts the wires
WSH_ECO_SPEF=$PWD/../build/sta1/croc.spef openroad -exit scripts/04h_eco_hold.tcl                # if hold is below 0
./run_backend.sh --antenna --finishing                                                      # check antennas again, write the outputs
```

Another tool version can give a different layout, so a rebuilt file needs its own sign-off.

## The antenna problem

This is the most useful lesson of the phase, because we first got it wrong.

A chip is built layer by layer. While metal is etched, a plasma charges it, and a long wire collects charge like an **antenna**. If the only thing at its end is a transistor's gate, whose insulation is a few nanometres thick,
the charge can damage it. A **diode** (or the output of another gate) gives the charge a way out. The rule limits the ratio of wire area to gate area to 200 for gates without such a way out.

- **IHP's open rule deck** found nothing. It asks whether each gate has a way out in the *finished* chip. There every gate does, because every wire is driven by something.
- **The layout tool** listed 254 connections. It asks the same for *every step*. A gate can already hang on a long Metal3 wire while the Metal4 piece that leads to its driver has not been made yet.

Our first reading was that the tool is too strict. After reading the rule deck line by line we changed our minds: the tool describes how the chip is built, the deck only how it ends up. 175 of the 254 were less than 1.5 times over the limit, the worst five times.
That would not kill every chip, but nobody can repair it afterwards.

The cause is a missing step in the flow we inherited: it adds diodes on the *planned* wires, and the final wires differ. We added the repair after the final wiring. Four rounds (254 → 24 → 3 → 1 → 0) cost 65 minutes.
**v1.0 has the same weakness** (192 connections); its release notes now say so. **The GF180 version does not**: its flow already repairs after wiring.

## The trade-offs

| Choice | We get | We pay |
|---|---|---|
| Repair the finished layout instead of running it again | minutes, not 3 hours; nothing else changes | the released file cannot be rebuilt with one command |
| Hold margin of 0.026 ns at the fast corner | 28 extra buffers, not 6,000 | little reserve; commercial teams would want more, and would model variation inside one chip |
| Diodes on 254 connections | no gate over the limit at any step | 0.05 ns at the slow corner |
| Keep the 29.7 ms boot (D33) | no new layout, no new proofs | programs above about 6.9 KB miss the 50 ms goal |

## What broke

1. **"0.00" was not zero.** The timing report printed two digits, and a miss of 5 ps looked like a pass. Sign-off now prints four digits and fails on any negative total. We re-read v1.0's report: it was really zero.
2. **The timing repair crashed twice** inside the tool, at different places of the same function: a memory bug in OpenROAD. Asking for 0.6 ns of reserve instead of 0.8 gives the loop less work, and it went through. The bug itself is not fixed.
3. **The machine restarted** in the middle of the wiring. We taught that step to continue from the last saved point.
4. **Two firmware tests failed on the routed chip.** The chip was fine: the test bench lacked the resistors that a real board has on the chip-select pins, so the flash chip answered a request meant for the motion sensor. The bench now models them.
5. **Memory ran out.** Filling the transistor layer needs 13.4 GB of the machine's 15. It has to run alone.

## Questions an engineering leader would ask

**Is this ready to manufacture?** For a learning run, yes: every open check passes on the exact file. For a product, no. There is no production test, no foundry-run rule check, and no sample has been measured. The [readiness checklist](08-tapeout-readiness.md) lists what is left.

**How sure are you about the power figure?** It comes from the routed chip with its real wires and clock tree, running real firmware for 20 ms at real sensor rates. It covers typical parts at room temperature. Leakage rises with heat, and open cell models are not silicon.

**Why is sensing as cheap as idle?** The sensors deliver 50 to 100 samples a second, and the signal engine needs 14 clock ticks for each. The rest of the time those blocks have no clock.

**What uses the remaining power?** Mostly the clock network and the few registers that must keep running: timer, watchdog and wake logic at 50 MHz. The next step would be a slow 32 kHz clock for them, which the specification left out.

**You found a new problem in the last week. What else could be hiding?** Exactly the things we list as not checked: variation inside one chip, electromigration, noise between wires, and whatever the foundry's own deck knows that the open one does not. The antenna case shows why two independent checks are worth more than one:
the disagreement between them was the finding.

**Would you publish v1.0 at all?** As a teaching record, yes, with its gaps listed first. Anyone who wants to manufacture should take v2.0.

## For the next phase

- Phase 14 (optional, decision D29) would bring boot, clock gating and the bus register to GF180 as v2.1.
- Before a real tape-out: foundry rule check, a formal comparison of gates and RTL, and a decision on production test.
