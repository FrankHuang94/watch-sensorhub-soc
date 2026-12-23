#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 Phase 8: collect the release assets in build/release/ (nothing is uploaded).
# Needs a finished layout, scripts/signoff.sh, scripts/power_routed.sh and the full DRC.
# Refuses to package unless DRC and LVS were run on the very GDS being packaged.
# Usage: scripts/package_release.sh [version]      default v1.0
set -euo pipefail
cd "$(dirname "$0")/.."
V=${1:-v1.0}
N=wsh1_ihp130_$V
OUT=build/release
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
gzip -9cn $SO/sta_tt/croc.spef > "$OUT/$N.spef.gz"

R=$OUT/reports
mkdir -p "$R"/{timing_typical_fast,timing_slow,power,ir_drop,lvs,drc,layout,synthesis}
cp $SO/sta_tt.txt $SO/sta_tt/*.rpt "$R/timing_typical_fast/"
cp $SO/sta_ss.txt $SO/sta_ss/*.rpt "$R/timing_slow/"
mv "$R/timing_slow/setup_tt.rpt" "$R/timing_slow/setup_slow.rpt"    # corner "tt" holds the slow libraries
sed -i 's/_tt\b/_slow/; s/^Corner: tt/Corner: slow/' "$R/timing_slow/setup_slow.rpt"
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
cp openroad/reports/04_croc_route_drc.rpt "$R/layout/routing_violations.rpt"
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
