#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Runs every SymbiYosys task in formal/, 4 at a time (JOBS=<n>), and prints PASS/FAIL per task.
# Usage: scripts/run_formal.sh [<name>.sby ...]   Logs: build/formal/<name>_<task>.log
set -uo pipefail
cd "$(dirname "$0")/../formal"
LOG=$PWD/../build/formal
mkdir -p "$LOG"; rm -f "$LOG"/*.log
[[ $# -gt 0 ]] || set -- *.sby
one() {
  local f=$1 t=${2:-} n
  n=${f%.sby}${t:+_$t}
  # -d: a status database per task. By default the tasks of one .sby file share one, and tasks that
  # start together sometimes crash while creating it ("no result").
  sby -f -d "$n" "$f" $t >"$LOG/$n.log" 2>&1
  grep -E "\] DONE \(" "$LOG/$n.log" || echo "$n: no result (build/formal/$n.log)"
}
export -f one; export LOG
OUT=$(for f in "$@"; do
  tasks=$(sby --dumptasks "$f")
  if [[ -n $tasks ]]; then for t in $tasks; do echo "$f $t"; done; else echo "$f"; fi
done | xargs -P "${JOBS:-4}" -L 1 bash -c 'one "$@"' _ | tee /dev/stderr) 2>&1
echo "formal: $(grep -c 'DONE (PASS' <<<"$OUT") of $(wc -l <<<"$OUT") tasks pass"
! grep -qv "DONE (PASS" <<<"$OUT"
