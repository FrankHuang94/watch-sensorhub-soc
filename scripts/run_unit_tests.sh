#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# All unit-level checks: register-map and boot ROM consistency, golden-model tests, RTL lint,
# every cocotb block test (tb/cocotb/<block>/) and the formal proofs. Exit 1 on any failure.
set -uo pipefail
cd "$(dirname "$0")/.."
rc=0
step() { echo "== $1"; shift; "$@" || rc=1; }
step "regmap generated files up to date" scripts/gen_regmap.py --check
step "boot ROM words match the assembly source" scripts/gen_bootrom.py --check
step "trace exports up to date" python3 -m model.export_traces --check
step "golden-model tests" python3 -m pytest -q model/tests
step "RTL lint" scripts/lint_wsh.sh
# the VAD bench runs its 13-trace quick suite here; the full 129-trace suite
# (~2.5 h) is the Phase 4 acceptance run: WSH_VAD_QUICK=0 WSH_COV=1
export WSH_VAD_QUICK=${WSH_VAD_QUICK:-1}
step "cocotb block tests" python3 -m pytest -q tb/cocotb
step "formal proofs" scripts/run_formal.sh
[[ $rc -eq 0 ]] && echo "ALL UNIT TESTS PASS" || echo "UNIT TESTS FAILED"
exit $rc
