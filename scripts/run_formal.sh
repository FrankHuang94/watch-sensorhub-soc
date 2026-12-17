#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Runs every SymbiYosys job in formal/ and prints PASS/FAIL per task.
set -uo pipefail
cd "$(dirname "$0")/../formal"
rc=0
for f in *.sby; do
  out=$(sby -f "$f" 2>&1)
  while read -r line; do
    echo "$line"
    [[ "$line" == *"DONE (PASS"* ]] || rc=1
  done < <(echo "$out" | grep -E "\] DONE \(")
done
exit $rc
