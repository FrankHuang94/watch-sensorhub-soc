#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Collect the GF180 release assets in build/gf180/release/ (nothing is uploaded). Refuses unless
# gf180/signoff.sh passed on this very run and GDS. The GDS is the precheck's output file, i.e. the
# one wafer.space's checks ran on.
# Usage: gf180/package_release.sh <layout run tag> [version]      default v1.1
set -euo pipefail
cd "$(dirname "$0")/.."
RUN=build/gf180/ll/runs/${1:?run tag}; V=${2:-v1.1}
N=wsh1_gf180_$V OUT=build/gf180/release SO=build/gf180/signoff F=$RUN/final
G=/foss/tools/gf180
gds=$(ls "$F"/klayout_gds/*.gds 2>/dev/null || ls "$F"/gds/*.gds); gds=$(head -1 <<< "$gds")
grep -q "$(sha256sum < "$gds" | cut -d' ' -f1)" $SO/gds.sha256 || { echo "signoff.sh ran on another GDS"; exit 1; }
grep -q "^SIGN-OFF PASS" $SO/summary.txt || { echo "sign-off did not pass: $SO/summary.txt"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT/reports"/{signoff,timing,power,drc,lvs,precheck} "$OUT/licenses"
gzip -9cn "$gds" > "$OUT/$N.gds.gz"
gzip -9cn "$F"/nl/croc_chip.nl.v > "$OUT/${N}_netlist.v.gz"
gzip -9cn build/gf180/syn/out/croc_flat.v > "$OUT/${N}_synth_netlist.v.gz"
cp gf180/librelane/croc_chip.sdc "$OUT/$N.sdc"
gzip -9cn "$(ls "$F"/spef/nom*/*.spef)" > "$OUT/$N.spef.gz"
R=$OUT/reports
cp $SO/summary.txt $SO/cdc_*.log "$R/signoff/"; cp "$F/metrics.json" "$R/signoff/"
cp "$RUN"/*stapostpnr*/summary.rpt "$R/timing/"
for c in nom_tt_025C_3v30 max_ss_125C_3v00 min_ff_n40C_3v60; do
  mkdir "$R/timing/$c"; cp "$RUN"/*stapostpnr*/$c/{max,min,checks,skew.max}.rpt "$R/timing/$c/"
done
cp build/gf180/power/s?.rpt build/gf180/power/s?.rpt.annotation "$R/power/"
find "$RUN" -path "*klayout-drc*" -name "*.lyrdb" -size -5M -exec cp {} "$R/drc/" \;
cp "$RUN"/*netgen-lvs*/reports/*.rpt "$R/lvs/"
cp $SO/precheck.log "$R/precheck/"
sed -i "s#$PWD/##g" $(grep -rlI "$PWD/" "$R" || true) 2>/dev/null || true
tar --sort=name --owner=0 --group=0 --numeric-owner -C "$OUT" -czf "$OUT/${N}_reports.tar.gz" reports; rm -rf "$R"
cp LICENSE.md "$OUT/licenses/"; cp $G/template/LICENSE "$OUT/licenses/LICENSE.wafer_space_template"
cat > "$OUT/licenses/README" <<TXT
The GDS contains cells from these open libraries, all Apache-2.0 (LICENSE.wafer_space_template holds the text):
  gf180mcu_fd_sc_mcu7t5v0, gf180mcu_fd_io, gf180mcu_fd_ip_sram   GlobalFoundries PDK Authors
  gf180mcu_ws_ip identification cells, seal ring, fill           wafer.space / GlobalFoundries PDK Authors
The WSH-1 and Croc design itself is under the Solderpad Hardware License 0.51 (LICENSE.md).
TXT
tar --sort=name --owner=0 --group=0 --numeric-owner -C "$OUT" -czf "$OUT/LICENSES.tar.gz" licenses; rm -rf "$OUT/licenses"
(cd "$OUT" && sha256sum -- * > SHA256SUMS && cat SHA256SUMS && ls -la)
