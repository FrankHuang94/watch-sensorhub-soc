#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 7: files from the pinned EZ130 8T v1.1 release that Croc's flow does
# not import but sign-off needs:
#   build/pdk_extra/ez130_8t.cdl               transistor netlist of every cell (LVS)
#   build/pdk_extra/ez130_8t_ss_1p08v_125c.lib slow corner, 1.08 V / 125 C (worst-case setup)
# Same archive and SHA-256 as technology/pdk_manifest.csv. Kept out of git (PDK files).
# Usage: scripts/fetch_pdk_extras.sh   (idempotent)
set -euo pipefail
cd "$(dirname "$0")/.."
URL=https://iis-people.ee.ethz.ch/~iisdatasets/iip/ezlib/ihp130_8t/v1p1/ez130_8t_v1p1.zip
SHA=4c072bae2089f13d258f7c8a9b2bdb4e74002791cc30be89f6d2beac3069d517
OUT=build/pdk_extra
grep -q "$SHA" technology/pdk_manifest.csv || { echo "archive digest not in pdk_manifest.csv"; exit 1; }
if [[ -f $OUT/ez130_8t.cdl && -f $OUT/ez130_8t_ss_1p08v_125c.lib ]]; then
  echo "pdk extras: present"; exit 0
fi
mkdir -p "$OUT"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl --fail --location --silent --show-error --connect-timeout 30 --max-time 300 --retry 5 --retry-delay 20 --retry-all-errors "$URL" --output "$tmp/ez.zip"
echo "$SHA  $tmp/ez.zip" | sha256sum --check --quiet
python3 -I - "$tmp/ez.zip" "$OUT" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
for member, name in (("ez130_8t_v1p1/cdl/ez130_8t.cdl", "ez130_8t.cdl"),
                     ("ez130_8t_v1p1/lib/ez130_8t_ss_1p08v_125c.lib", "ez130_8t_ss_1p08v_125c.lib")):
    with z.open(member) as f, open(f"{sys.argv[2]}/{name}", "wb") as g:
        g.write(f.read())
    print("extracted", name)
PY
