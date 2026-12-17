# Setup guide: WSH-1 in Claude Code cloud sessions

Everything runs in the cloud: GitHub holds the repo, and each Claude Code session runs on an
Anthropic cloud VM that clones the repo, does one phase, pushes a branch and opens a pull request.
Nothing needs installing on your computer, and you can follow sessions from the Claude mobile app.

**Use your personal GitHub and Claude accounts** and only public open-source material, so this stays
clearly separate from your employer.

## 1. Create the repo by importing Croc (3 min)
1. Go to **github.com/new/import**.
2. Source URL: `https://github.com/pulp-platform/croc` (no credentials needed).
3. Owner: you. Name: `watch-sensorhub-soc`. Visibility: **Public** recommended (a learning
   showcase, and Croc's licenses allow it). Private also works.
4. Click *Begin import* and wait for the email or the "Import complete" page.

The import keeps Croc's full history. If the importer is unavailable, **Fork** pulp-platform/croc
instead and rename the fork to `watch-sensorhub-soc` (forks of public repos stay public).

## 2. Connect Claude Code to GitHub (3 min)
1. Open **claude.ai/code** and follow onboarding.
2. When asked, install the **Claude GitHub App** and choose *Only select repositories* →
   `watch-sensorhub-soc`. That lets sessions clone the repo, push branches and open PRs.

## 3. Create the cloud environment `wsh-eda` (3 min)
On the claude.ai/code start screen, open the environment selector under the message box →
*Add environment*:
- **Name:** `wsh-eda`
- **Network access:** **Full** (simplest: the toolchain downloads come from several sites).
  If you prefer **Limited**, keep *Allow package managers* checked and add domains as Session 1
  reports them.
- **Environment variables:**
  ```
  BASH_DEFAULT_TIMEOUT_MS=600000
  BASH_MAX_TIMEOUT_MS=1800000
  ```
- **Setup script:** leave empty for now. Session 1 writes it, and you paste it in afterwards (step 6).

What the VM gives you: Ubuntu 24.04 x86_64, 4 vCPU, 16 GB RAM, 30 GB disk, with Docker available.
It pauses when idle and can be reclaimed later, which is why every session pushes its work as it goes.

## 4. Add the kit files to the repo (2 min)
**Option A, easiest:** tell Claude (in the chat where you got this kit) your repo name. It can push
the kit files for you.

**Option B, by hand:** unzip `wsh-kit.zip` on your computer. On the repo page on GitHub: *Add file →
Upload files* → drag in `CLAUDE.md` and the whole `docs` folder → *Commit directly to main*.

Check the repo shows `CLAUDE.md` at the top level and `docs/PROJECT_BRIEF.md`.

## 5. Run Session 1 (Phase 0, roughly 1–3 hours, mostly tool runtime)
1. claude.ai/code → select repo `watch-sensorhub-soc`, environment `wsh-eda`, branch `main`.
2. Send `/model opus`, then `/effort high`.
3. Paste **Prompt A** from `docs/PROMPTS.md`.

You can close the tab. The session keeps running, and you can check on it from the Claude app.
If it asks you something, answer. If it loops on the same error, press Stop and send **Prompt D**.

## 6. After Session 1 (10 min)
1. Open the PR "Phase 0: …" on GitHub. Read `docs/00-flow-walkthrough.md`, then **Merge**.
2. Open the `wsh-eda` environment → **Setup script** → paste the full contents of
   `scripts/setup_cloud.sh` from the repo → *Save changes*. Future sessions then start with tools
   preinstalled, as long as the script finishes in about 5 minutes. If it doesn't, the session's
   start-up hook installs the tools anyway, which is slower but works.

## 7. Every later session (one per phase)
New session → same repo and environment, branch `main` → `/model opus`, `/effort high` → paste the
"next session" prompt the previous session printed (or **Prompt B**). Afterwards, review and merge
the PR before the next session.

| # | Phase | Sessions | What lands in the PR |
|---|---|---|---|
| 0 | Cloud toolchain + Croc baseline to GDS | 1 | `setup_cloud.sh`, flow walkthrough, baseline metrics |
| 1 | Spec + golden models (steps, heart rate, VAD) | 1–2 | `01-spec.md`, `regmap.md`, `model/` |
| 2 | Peripherals: SPI auto-sample, timer, I2S, clock gating, pinmux | 1–2 | `rtl/wsh/`, sensor/mic models, tests |
| 3 | Signal engine: steps, wrist-raise, heart rate | 1–2 | bit-exact tests, formal proofs |
| 4 | Audio voice-activity detector | 1 | VAD RTL + tests |
| 5 | SoC integration + firmware + CI | 1–2 | `sw/wsh/hub.c`, regression, CI badge |
| 6 | Synthesis + timing + power estimate | 1 | area/timing/power report |
| 7 | Physical design IHP 130 nm | 1–2 | layout images, DRC-clean GDS |
| 8 | Sign-off + release `v1.0-ihp-tapeout-ready` | 1 | checklist, GitHub Release |
| 9 | GF180 port for wafer.space | 1–2 | `v1.1-gf180-tapeout-ready` |

## 8. Keeping usage in check
- Cloud sessions count toward the same plan limits as everything else. Check usage after each
  session and spread the phases over 4–6 weeks to stay near 30% of your weekly limit.
- High effort matters most in Phases 1, 3, 4, 6 and 7. Use `/effort medium` for Phase 5's CI work
  and Phase 8's docs if usage is running hot.
- Long tool runs cost almost nothing in tokens because Claude polls them every few minutes.
- Biggest waste: a session looping on one error. Stop it and send Prompt D.

## Troubleshooting
| Symptom | What to do |
|---|---|
| Session says the previous PR isn't merged | Merge it on GitHub, then send "continue" |
| Disk full (30 GB) | Ask Claude to delete old `build/` runs and the downloaded archives in the tools cache |
| Job killed for memory | Ask Claude to rerun with fewer threads (16 GB RAM limit) |
| Session expired mid-phase | Start a new session with **Prompt C**. Pushed work is safe |
| Blocked download (Limited network) | Add the domain Claude names to the environment's allowed domains |
