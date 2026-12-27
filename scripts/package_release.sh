#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 8: collect the release assets in build/release_<version>/ (nothing is uploaded).
# Needs a finished layout, scripts/signoff.sh, scripts/power_routed.sh and the full DRC.
# Refuses to package unless DRC and LVS were run on the very GDS being packaged.
# Usage: scripts/package_release.sh [version]      default v2.0; v1.0 was packaged at its own tag
set -euo pipefail
cd "$(dirname "$0")/.."
V=${1:-v2.0}
N=wsh1_ihp130_$V
OUT=build/release_$V
GDS=klayout/out/croc.gapfilled.gds.gz
DRC=klayout/drc-full-final
SO=build/signoff
rm -rf "$OUT"; mkdir -p "$OUT/reports"

lyrdb=$(ls $DRC/*_full.lyrdb)
[[ $lyrdb -nt $GDS ]] || { echo "DRC results are older than $GDS"; exit 1; }
grep -q "$(sha256sum < $GDS | cut -d' ' -f1)" $SO/gds.sha256 || { echo "signoff.sh ran on another GDS"; exit 1; }
[[ -s $SO/lvs.txt ]] || { echo "no LVS result in $SO"; exit 1; }

cp $GDS "$OUT/$N.gds.gz"
gzip -9cn openroad/out/croc.v > "$OUT/${N}_netlist.v.gz"
gzip -9cn yosys/out/croc_yosys.v > "$OUT/${N}_synth_netlist.v.gz"
cp openroad/out/croc.sdc "$OUT/$N.sdc"
gzip -9cn $SO/sta/croc.spef > "$OUT/$N.spef.gz"

R=$OUT/reports
mkdir -p "$R"/{timing,power,ir_drop,lvs,drc,layout,synthesis}
cp $SO/sta.txt $SO/sta/*.rpt "$R/timing/"    # corners tt, ff, ss (slow: 1.08 V, 125 C)
cp build/power_routed/summary.md build/power_routed/s?.rpt build/power_routed/s?.rpt.annotation "$R/power/"
cp $SO/ir.txt $SO/ir/*.loc "$R/ir_drop/"
cp $SO/lvs.txt "$R/lvs/"; gzip -9cn build/lvs/run/croc_lvs_layout.log > "$R/lvs/lvs_run.log.gz"
cp "$lyrdb" "$R/drc/"; cp $DRC/resumable.log "$R/drc/drc_run.log"
python3 - "$lyrdb" > "$R/drc/summary.txt" <<'PY'
import sys
import xml.etree.ElementTree as ET
from collections import Counter
c = Counter(i.findtext("category").strip("'") for i in ET.parse(sys.argv[1]).getroot().iter("item"))
rec = {k: v for k, v in c.items() if k.startswith("Pad.") and "R" in k}
req = {k: v for k, v in c.items() if k not in rec}
print(f"required-rule markers: {sum(req.values())} {req or ''}")
print(f"recommended-rule markers (waived, Croc's pad ring): {sum(rec.values())} {rec}")
sys.exit(bool(req))
PY
cp $SO/gds_diff.rpt openroad/reports/05_croc.final.rpt "$R/layout/"
# last detailed-routing reports of the route, the antenna repair and the hold ECO: empty = no violations
for f in 04 04a 04h; do
    [[ -s openroad/reports/${f}_croc_route_drc.rpt ]] && { echo "routing violations in ${f}_croc_route_drc.rpt"; exit 1; }
done
echo "0 routing violations (stages 04, 04a, 04h)" > "$R/layout/routing_violations.rpt"
grep antenna_nets $SO/sta.txt > "$R/layout/antenna.txt"
cp yosys/reports/croc_area.rpt "$R/synthesis/"
sed -i "s#$PWD/##g" $(grep -rlI "$PWD/" "$R" || true) 2>/dev/null || true
tar --sort=name --owner=0 --group=0 --numeric-owner -C "$OUT" -czf "$OUT/${N}_reports.tar.gz" reports
rm -rf "$R"

mkdir "$OUT/licenses"
cp ihp13/pdk/licenses/* LICENSE.md "$OUT/licenses/"
cp ihp13/sg13g2/LICENSE "$OUT/licenses/LICENSE.sg13g2_sram"
cat > "$OUT/licenses/README" <<TXT
The GDS contains cells from these open libraries, all Apache-2.0:
  EZ130 8T standard cells      (ETH Zurich)  LICENSE.ez130_8t, NOTICE.ez130_8t (please cite)
  SG13CMOS5L I/O cells, seal ring, fill (IHP) LICENSE.sg13cmos5l
  SG13G2 SRAM macros           (IHP)         LICENSE.sg13g2_sram
The WSH-1 and Croc design itself is under the Solderpad Hardware License 0.51 (LICENSE.md).
TXT
tar --sort=name --owner=0 --group=0 --numeric-owner -C "$OUT" -czf "$OUT/LICENSES.tar.gz" licenses
rm -rf "$OUT/licenses"
(cd "$OUT" && sha256sum -- * > SHA256SUMS && cat SHA256SUMS && ls -la)
