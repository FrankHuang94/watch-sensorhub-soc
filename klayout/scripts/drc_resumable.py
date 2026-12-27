# Copyright 2026 WSH-1 contributors
# Solderpad Hardware License, Version 0.51, see LICENSE for details.
# SPDX-License-Identifier: SHL-0.51
#
# Resumable full DRC: the same decks and switches as `run_drc.sh --full`, but
# one table at a time, each recorded as done when it finishes. Re-running the
# same command skips finished tables, so a VM restart costs only the table that
# was running. Tables run one after another because two of IHP's fill tables
# together exceed 15 GB of memory. At the end the per-table results are merged
# into <gds>_<top>_full.lyrdb exactly as run_drc.py does.
#
# DRC_TABLES=a,b runs only these tables and DRC_SKIP=a,b all but these; neither merges. So a second
# process can work through the small tables next to a big one. A final run without them merges.
#
# Usage: [DRC_TABLES=...|DRC_SKIP=...] python3 klayout/scripts/drc_resumable.py <gds> <run_dir> [topcell]
# Exit status: 0 = no violations, 1 = violations (see the merged lyrdb).
import logging
import os
import sys
import time
from pathlib import Path

gds, run_dir = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
topcell = sys.argv[3] if len(sys.argv) > 3 else "croc_chip_sealed"
pdk = Path(__file__).resolve().parents[2] / "ihp13/sg13cmos5l/libs.tech/klayout/tech/drc"
sys.path.insert(0, str(pdk))
import run_drc  # noqa: E402  (IHP's runner, used as a library)

run_dir.mkdir(parents=True, exist_ok=True)
logging.basicConfig(level=logging.INFO, format="%(asctime)s | %(levelname)-7s | %(message)s",
                    handlers=[logging.FileHandler(run_dir / "resumable.log"), logging.StreamHandler()])

sys.argv = ["run_drc.py", f"--path={gds}", f"--topcell={topcell}", f"--run_dir={run_dir}",
            "--mp=2", "--density_thr=1", "--antenna"]
args = run_drc.parse_args()
layout_path = run_drc.check_layout_path(args.path)
switches = run_drc.generate_klayout_switches(args, layout_path)

# Same deck list as run_drc.run_parallel_run (full mode).
decks = {"antenna": pdk / "rule_decks/antenna.drc",
         "density": pdk / "rule_decks/density.drc",
         "sg13cmos5l_maximal": pdk / "rule_decks/sg13cmos5l_maximal.drc"}
for table in run_drc.get_list_of_tables(pdk, switches):
    decks[table] = pdk / "ihp-sg13cmos5l.drc"
for key in ("no_feol", "no_beol", "no_forbidden", "no_pin"):
    switches[key] = "true"

only = [t for t in os.environ.get("DRC_TABLES", "").split(",") if t]
skip = [t for t in os.environ.get("DRC_SKIP", "").split(",") if t]
if unknown := set(only + skip) - set(decks):
    sys.exit(f"unknown tables {sorted(unknown)}; known: {sorted(decks)}")

results = []
for i, (name, deck) in enumerate(decks.items(), 1):
    if (only and name not in only) or name in skip:
        continue
    done = run_dir / f".{name}.done"
    if done.exists():
        results.append(done.read_text().strip())
        logging.info(f"[{i}/{len(decks)}] {name}: done earlier, skipped")
        continue
    t0 = time.time()
    logging.info(f"[{i}/{len(decks)}] {name}: running")
    report = run_drc.run_check(deck, [name], layout_path, run_dir, switches)
    done.write_text(report + "\n")
    results.append(report)
    logging.info(f"[{i}/{len(decks)}] {name}: finished in {time.time() - t0:.0f} s")

if only or skip:
    sys.exit(0)
sys.exit(run_drc.check_drc_results(results, run_dir, layout_path, switches))
