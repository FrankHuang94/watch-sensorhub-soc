# CLAUDE.md — WSH-1 Wearable Sensor-Hub SoC

You are building **WSH-1**, an always-on wearable sensor-hub SoC with a **RISC-V CPU (CVE2, RV32IMC)**,
from spec to tape-out-ready GDS, on top of the PULP **Croc** SoC: IHP 130 nm first, then a GF180 port.
The owner is a semiconductor M&A professional learning chip design. The repo is both a working chip and
a teaching record.

Master plan: `docs/PROJECT_BRIEF.md`. Live state: `docs/STATUS.md`. Every session, read STATUS.md first,
then ONLY the brief section for the current phase.

## Environment: Claude Code cloud session
- Fresh Ubuntu 24.04 **x86_64** VM: **4 vCPU, 16 GB RAM, 30 GB disk**. Docker exists, but disk is too
  small to rely on the ~20 GB IIC-OSIC-TOOLS image. The EDA toolchain is installed natively by
  `scripts/setup_cloud.sh` (idempotent; written in Phase 0; the owner also pastes it into the cloud
  environment's setup script so it's cached).
- Start of every session: run `scripts/setup_cloud.sh --check` (prints tool versions, exits 0 if ready).
  If it fails, run `scripts/setup_cloud.sh` and keep going.
- Watch disk: `df -h /` at session start and after big runs. Delete `build/` subdirectories you no
  longer need, and never keep more than 2 P&R runs.
- The VM pauses when idle and can be reclaimed. **Anything not pushed can be lost**, so push at every
  green checkpoint, not just at the end.

## Long-running jobs (synthesis, P&R, DRC, long sims)
Launch them detached and poll; don't wait in the foreground:
`nohup <cmd> > build/logs/<step>.log 2>&1 & echo $! > build/logs/<step>.pid`
then `sleep 240; tail -n 20 build/logs/<step>.log` (repeat), and check the pid with `kill -0`.
Use 4 threads/jobs. If a job is killed for memory, lower parallelism before anything else.

## Token discipline (hard rules)
1. **Never print full EDA logs.** Read them with `tail -n 40`, `grep -nE "ERROR|Error|WARN|violation|slack|area"`,
   or `scripts/metrics.py`.
2. Put repeated metric extraction in `scripts/metrics.py` and use it, instead of reading reports by hand.
3. Don't re-read large files you already understood this session. Don't open vendored IP
   (`rtl/<ip>/`, `.bender/`) beyond the interface you need.
4. Use subagents only for genuinely parallel, independent work, and say when you do.
5. **Stuck rule:** if the same error survives 3 distinct fix attempts, stop, record it under "Blockers"
   in STATUS.md with your best hypothesis, push, and end the session.
6. One phase per session. When its acceptance criteria pass: docs, push, open the PR, STOP.

## Engineering rules
- SystemVerilog, matching Croc's style (`_q/_d` registers, `_ni` active-low resets). New blocks live in
  `rtl/wsh/` and connect through OBI in `rtl/user_domain/`. Update `Bender.yml` and regenerate file
  lists with the `--flist` options of Croc's run scripts.
- The CPU stays Croc's **CVE2**. Don't modify the core; record any core configuration change in an ADR.
- Reuse open IP (PULP, OpenTitan, X-HEEP) when adaptation is cheaper than writing; otherwise write small
  and readable. Every reuse-vs-build choice gets an ADR in `docs/adr/NNNN-title.md`.
- Every register goes in `docs/regmap.md`, mirrored in `sw/include/wsh_regs.h`.
- Hardware fixed-point math must be **bit-exact** with the Python golden models in `model/`.
- Merge gate for new RTL: Verilator lint clean (waivers justified), its cocotb tests pass, and the SoC
  firmware regression passes.
- Keep license headers: Croc HW is Solderpad 0.51 and SW Apache-2.0; new files use the same licenses.
- Tool versions differ from Croc's reference container (IIC-OSIC-TOOLS 2025.12). Record the versions you
  use in `docs/adr/0001-toolchain.md`, and treat a version mismatch as a likely cause of odd flow errors.

## Git and GitHub
- Work on branch `phaseN-<short-name>` created from up-to-date `main`. Commit at each green
  checkpoint (`phaseN: <what>`) and push immediately.
- End of phase: open a PR to `main` titled `Phase N: <name>`, with the acceptance table in the body.
  The owner reviews and merges it before the next session. If the previous phase's PR isn't merged
  yet, say so and stop.
- Never commit build outputs, logs, PDK files, tool binaries or downloaded GDS. The final GDS ships
  gzipped as a **GitHub Release** asset. Never force-push `main`. Never commit secrets.

## Docs (the learning output)
Each phase writes `docs/NN-<phase>.md` (≤ 2,500 words): what we built, the key tradeoffs with numbers
from *our* runs, what broke and how it was fixed, and "Questions an engineering leader would ask",
with answers. The reader is smart, non-engineer, aiming at BSEE level, so define each term once.

## End-of-session checklist
1. Acceptance criteria table: PASS/FAIL plus evidence (metric, test name, report path).
2. Update `docs/STATUS.md` (phase, done, next, blockers, metrics trend table, disk used).
3. Push and open the PR. 4. Print a ≤ 15-line summary and the exact prompt for the next session.
