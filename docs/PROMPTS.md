# Prompts for Claude Code cloud sessions: WSH-1

Start each session at **claude.ai/code** (or the Claude app → Code): pick the repo
`watch-sensorhub-soc` and the environment `wsh-eda`. Type these first, as separate messages:
```
/model opus
/effort high
```
Then paste the prompt for that session. Each phase is a **new session**. Before starting the next
one, review and **merge the previous phase's pull request** on GitHub.

---

## Prompt A: Session 1 (Phase 0: cloud toolchain + baseline)

```
You are the lead engineer on WSH-1, a wearable sensor-hub SoC with a RISC-V CPU (Croc's CVE2),
built on the PULP Croc SoC: IHP 130nm first, then a GF180 port, from spec to tape-out-ready GDS.
This repo is an import of pulp-platform/croc plus our kit files. You're in a Claude Code cloud VM.

Read CLAUDE.md (standing rules) and docs/PROJECT_BRIEF.md sections 1-5 now. In later sessions
you'll read only docs/STATUS.md plus the current phase section.

Preflight, reported in ≤ 10 lines: CPU/RAM/disk (nproc, free -g, df -h /), git remote and
branch, whether submodules are populated (init them if not), outbound access to github.com and
pypi.org, and what Croc's scripts and docker-compose.yml expect (tools, versions, PDK path/env vars).

Then execute Phase 0 as specified in the brief. The hardest part is getting a working native
toolchain inside 30 GB of disk: read Croc's scripts to find every tool they call before installing
anything, prefer prebuilt binaries, and record versions in docs/adr/0001-toolchain.md. Run long
flows detached and poll them as CLAUDE.md describes. Push at every green checkpoint.

Finish with the CLAUDE.md end-of-session checklist: acceptance table with evidence, STATUS.md,
push, PR "Phase 0: Cloud toolchain and baseline", summary, and the exact prompt for the next
session. Remind me to paste scripts/setup_cloud.sh into the environment's setup script.
Don't start Phase 1.
```

## Prompt B: Every later session (Phases 1 → 9)

```
Continue WSH-1. Check that the previous phase's PR is merged into main; if it isn't, tell me and
stop. Run scripts/setup_cloud.sh --check. Read docs/STATUS.md, then only the
docs/PROJECT_BRIEF.md section for the next (or unfinished) phase. Restate its goal and acceptance
criteria in ≤ 5 lines, then execute it under CLAUDE.md's rules on a new phase branch. End with the
CLAUDE.md end-of-session checklist (push + PR) and stop. Don't start the following phase.
```
(Each session prints a tailored version of this at the end. Use that one if it's there.)

## Prompt C: A phase needs a second session

```
Continue WSH-1, same phase as in docs/STATUS.md. Check out that phase's branch from origin, pick up
from "Next" in STATUS.md, and don't redo finished work. Re-run only the checks needed to confirm the
current state (rebuild what's missing, since build/ isn't in git). Same rules, same end-of-session
checklist; update the existing PR instead of opening a new one.
```

## Prompt D: Stuck or looping (press Stop/Esc first)

```
Stop. Don't try another fix yet. In ≤ 15 lines: what is failing, the exact error (from the log via
grep), what you've tried, and your top 2 hypotheses with how to test each cheaply. Then record it
under Blockers in docs/STATUS.md, push, and wait for my go-ahead.
```

## Prompt E: Learning check-in (optional, after a phase)

```
/effort medium
Using only docs/ and the PR for the last phase (don't run tools), quiz me with 8 questions on that
phase, the kind an engineering VP would ask in a design review. After I answer, grade each answer
briefly and point me to the file that explains it.
```

## Prompt F: Independent review before the tape-out tag (after Phase 8)

```
Act as an independent tape-out reviewer who did not build this chip. Using docs/, reports and tests
(don't modify RTL), write docs/review-findings.md: the top risks ranked by severity, acceptance
criteria whose evidence is weak, and claims in the docs that the reports don't support. Be
skeptical. Push and open a PR.
```
