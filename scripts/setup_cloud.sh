#!/usr/bin/env bash
# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# WSH-1 native EDA toolchain for a Claude Code cloud VM (Ubuntu 24.04 x86_64).
#
# Croc's reference environment is the IIC-OSIC-TOOLS container (2026.09). That
# image is ~20 GB, too big for the VM, but it ships each tool in its own image
# layer built on Ubuntu 24.04. We fetch only the layers we need, pinned by
# sha256 digest, straight from Docker Hub (no docker daemon), and install the
# shared libraries they link against from apt. Result: exactly the reference
# tool builds, natively, in about one minute and ~2.5 GB.
#
# Usage:
#   scripts/setup_cloud.sh            install everything (idempotent), then --check
#   scripts/setup_cloud.sh --check    print versions + disk, exit 0 only if ready
#   scripts/setup_cloud.sh --tools    install + check tools only (no repo/PDK steps; used by CI)
#   scripts/setup_cloud.sh --list-layers [image:tag]   show an image's layers
#
# The script is self-contained so it can also be pasted into the cloud
# environment's "Setup script" box. It then runs in the directory that holds
# the repository checkouts and finds the repo itself (or set WSH_REPO=<path>).

set -uo pipefail

T0=$(date +%s)
REF_REPO="hpretl/iic-osic-tools"
REF_TAG="2026.09"
TOOLS=/foss/tools                 # same prefix as the reference image, so
                                  # compiled-in paths (share dirs) just work
BIN=/usr/local/bin                # tools are symlinked here: no env needed
LOGDIR=/tmp/wsh-setup
MARKDIR=$TOOLS/.wsh-layers

# Tool layers of hpretl/iic-osic-tools:2026.09 (from `--list-layers`).
LAYERS=(
  "openroad            2be25d2c557de210187ec1ff20a005381cb380816222b1ee29d0fb604d903c03"
  "yosys               773fd7ba5766b2eda3721d3d91c0745193d5f3d04ceac98dd6d192d92a82eb9e"
  "slang-yosys-plugin  9068d71ae6b58b36d24293588a18bbef024330df6e16e9cfdb607cdd776c3e0d"
  "verilator           4db4b2b8fcc3f21df2a1c798d43590ba21b97f8739bb3eaf2194df58bf7777bb"
  "klayout             35f12804e0dfca62c6400572d64f7f0fd01997b25c58eae09eac724b2add40ef"
  "riscv-gnu-toolchain 82e935f7ab8763c52d1685fe75ef7c00b75dccdedaeb65e2113b05b32876f5d9"
  "pulp                aeeb2c6fba2631b58239fa57521ee75527ef82fbe7681b1fcf35d702e3822eea"
  "iverilog            da63b348ca76683d386e7d4bf188e128da13cb53eb03ebedfc6ad9b8a550fba8"
  "verible             a22e23cc389ef22fea9375183a370fa1075d98b598c51c70ab1623d164644b16"
)
# The base layer (1.7 GB) carries OR-Tools 9.14 (OpenROAD's RUNPATH is
# /opt/or-tools/lib). We stream it and extract only that directory (~93 MB).
BASE_LAYER="2db0ece94b8ca1c3fa89818a0470f096ba0ba6590a76d23a5754a3f7564273b4"

# Ubuntu 24.04 runtime libraries the layers link against (found with ldd).
APT_PKGS=(
  gawk make g++ perl git curl unzip patch time ccache mold   # verilator links with mold
  tcl8.6 libtcl8.6 libopengl0 libboost-serialization1.83.0 libyaml-cpp0.8
  libtomlplusplus3t64 libqt5core5t64 libqt5gui5t64 libqt5widgets5t64 libqt5charts5
  libqt6core6t64 libqt6gui6t64 libqt6widgets6t64 libqt6network6t64 libqt6core5compat6
  libqt6multimedia6 libqt6printsupport6t64 libqt6sql6t64 libqt6svg6 libqt6uitools6
  libqt6xml6t64 libgit2-1.7 libruby3.2
  python3-tk                       # KLayout embeds Python 3.12; IHP PyCell API imports tkinter
  z3 boolector                     # extra SMT solvers for SymbiYosys (yices ships with yosys)
  # every other library package the tool binaries load (ldd over /foss/tools and
  # /opt/or-tools, mapped with dpkg -S): a bare ubuntu:24.04 container (CI) lacks
  # some that a full VM image has. apt skips the ones already installed.
  libapparmor1 libasyncns0 libb2-1 libblkid1 libboost-iostreams1.83.0 libboost-thread1.83.0 libbrotli1
  libbsd0 libbz2-1.0 libc6 libcap2 libcom-err2 libcrypt1 libcurl3t64-gnutls libdbus-1-3 libdouble-conversion3
  libduktape207 libegl1 libexpat1 libffi8 libflac12t64 libfontconfig1 libfreetype6 libgcc-s1 libgcrypt20
  libgl1 libglib2.0-0t64 libglvnd0 libglx0 libgmp10 libgnutls30t64 libgomp1 libgpg-error0 libgraphite2-3
  libgssapi-krb5-2 libharfbuzz0b libhogweed6t64 libhttp-parser2.9 libicu74 libidn2-0 libk5crypto3
  libkeyutils1 libkrb5-3 libkrb5support0 libldap2 liblz4-1 liblzma5 libmd0 libmd4c0 libmount1 libmp3lame0
  libmpc3 libmpfr6 libmpg123-0t64 libncursesw6 libnettle8t64 libnghttp2-14 libogg0 libopus0 libp11-kit0
  libpcre2-16-0 libpcre2-8-0 libpng16-16t64 libproxy1v5 libpsl5t64 libpulse0 libpython3.12t64 libqt6dbus6t64
  libqt6opengl6t64 libqt6openglwidgets6t64 libreadline8t64 librtmp1 libsasl2-2 libselinux1 libsndfile1
  libssh-4 libssh2-1t64 libssl3t64 libstdc++6 libsystemd0 libtasn1-6 libtinfo6 libunistring5 libvorbis0a
  libvorbisenc2 libx11-6 libx11-xcb1 libxau6 libxcb1 libxdmcp6 libxkbcommon0 libzstd1 zlib1g
)

PY_PKGS=(
  cocotb==2.1.0 numpy==2.5.5 scipy==1.18.1 pytest==9.2.0 PyYAML==6.0.5
  matplotlib==3.11.2
  click==8.5.0                      # SymbiYosys (sby) imports it
  klayout==0.30.12                 # klayout.db for the IHP DRC runner; match the binary
)

log()  { echo "[setup_cloud] $*"; }
fail() { echo "[setup_cloud][ERROR] $*" >&2; }

usage() { sed -n '2,24p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

find_repo() {
  local here cand
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd || true)"
  for cand in "${WSH_REPO:-}" "$here" "$PWD" "$PWD/watch-sensorhub-soc" "$PWD"/*; do
    [[ -n "$cand" && -f "$cand/Bender.yml" && -f "$cand/docs/PROJECT_BRIEF.md" ]] \
      && { (cd "$cand" && pwd); return 0; }
  done
  return 1
}

as_root() { if [[ $EUID -eq 0 ]]; then "$@"; else sudo "$@"; fi; }

# --- minimal registry client (stdlib Python), written to a temp file --------
write_fetcher() {
  FETCHER="$LOGDIR/oci_fetch.py"
  cat > "$FETCHER" <<'PYEOF'
import hashlib, json, os, sys, tarfile, time, urllib.error, urllib.request
REG = "https://registry-1.docker.io"
def retry(fn, *a, tries=5):
    """Docker Hub answers the odd request with 400/429/5xx or drops it; back off and retry."""
    for k in range(tries):
        try:
            return fn(*a)
        except (urllib.error.URLError, ConnectionError, TimeoutError, tarfile.ReadError, EOFError) as e:
            if k == tries - 1:
                raise
            print(f"retry {k + 1}/{tries - 1} after {type(e).__name__}: {e}", flush=True)
            time.sleep(5 * 2 ** k)
ACCEPT = ("application/vnd.oci.image.index.v1+json,"
          "application/vnd.docker.distribution.manifest.list.v2+json,"
          "application/vnd.docker.distribution.manifest.v2+json,"
          "application/vnd.oci.image.manifest.v1+json")
def token(repo):
    u = ("https://auth.docker.io/token?service=registry.docker.io"
         f"&scope=repository:{repo}:pull")
    return json.load(urllib.request.urlopen(u, timeout=60))["token"]
def req(url, tok, accept="*/*"):
    r = urllib.request.Request(url, headers={"Authorization": "Bearer " + tok,
                                             "Accept": accept})
    return urllib.request.urlopen(r, timeout=300)
class HR:
    def __init__(s, f): s.f, s.h, s.n = f, hashlib.sha256(), 0
    def read(s, k=-1):
        b = s.f.read(k); s.h.update(b); s.n += len(b); return b
def ls(ref):
    repo, tag = ref.rsplit(":", 1); tok = token(repo)
    m = json.load(req(f"{REG}/v2/{repo}/manifests/{tag}", tok, ACCEPT))
    if "manifests" in m:
        d = [x for x in m["manifests"]
             if x.get("platform", {}).get("architecture") == "amd64"][0]["digest"]
        m = json.load(req(f"{REG}/v2/{repo}/manifests/{d}", tok, ACCEPT))
    cfg = json.load(req(f"{REG}/v2/{repo}/blobs/{m['config']['digest']}", tok))
    hist = [h for h in cfg["history"] if not h.get("empty_layer")]
    for h, l in zip(hist, m["layers"]):
        print(f"{l['size']:>11} {l['digest']} {h.get('created_by', '')[:100]}")
def get(repo, digest, dest, inc):
    tok = token(repo); hr = HR(req(f"{REG}/v2/{repo}/blobs/{digest}", tok))
    inc = [p.strip("/") for p in inc]; n = 0
    with tarfile.open(fileobj=hr, mode="r|*") as tf:
        for m in tf:
            name = m.name.lstrip("./")
            if inc and not any(name == p or name.startswith(p + "/") for p in inc):
                continue
            if os.path.basename(name).startswith(".wh."):
                continue
            tgt = os.path.join(dest, name)
            if os.path.lexists(tgt) and not os.path.isdir(tgt):
                os.unlink(tgt)
            tf.extract(m, dest, set_attrs=True, filter="fully_trusted"); n += 1
        while hr.read(1 << 20):
            pass
    got = "sha256:" + hr.h.hexdigest()
    if got != digest:
        sys.exit(f"digest mismatch {digest} != {got}")
    print(f"{digest[:19]}: {hr.n/1e6:.0f} MB, {n} entries")
if sys.argv[1] == "ls":
    retry(ls, sys.argv[2])
else:
    retry(get, sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:])
PYEOF
}

# --- install steps (each runs in the background, logs to $LOGDIR) -----------
step_apt() {
  local missing=() p
  for p in "${APT_PKGS[@]}"; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || missing+=("$p")
  done
  [[ ${#missing[@]} -eq 0 ]] && { echo "apt: all present"; return 0; }
  echo "apt: installing ${missing[*]}"
  as_root env DEBIAN_FRONTEND=noninteractive apt-get update -qq || return 1
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "${missing[@]}"
}

step_layer() {   # $1 = tool name, $2 = digest
  local mark="$MARKDIR/$1.$2"
  [[ -f "$mark" ]] && { echo "$1: present"; return 0; }
  as_root rm -rf "${TOOLS:?}/$1"
  as_root python3 -I "$FETCHER" get "$REF_REPO" "sha256:$2" / "foss/tools/$1" || return 1
  as_root touch "$mark"
}

step_ortools() {
  local mark="$MARKDIR/or-tools.$BASE_LAYER"
  [[ -f "$mark" && -d /opt/or-tools/lib ]] && { echo "or-tools: present"; return 0; }
  as_root python3 -I "$FETCHER" get "$REF_REPO" "sha256:$BASE_LAYER" / opt/or-tools/lib || return 1
  as_root touch "$mark"
}

step_python() {
  local args=(-q --disable-pip-version-check --root-user-action=ignore)
  python3 -m pip install "${args[@]}" "${PY_PKGS[@]}" 2>&1 && return 0
  echo "retrying with --break-system-packages (PEP 668 interpreter)"
  python3 -m pip install "${args[@]}" --break-system-packages "${PY_PKGS[@]}"
}

step_pdk() {     # needs the repo: KLayout tech submodules + downloaded GDS
  git -C "$REPO" submodule update --init --depth 1 --jobs 2 \
      ihp13/sg13cmos5l ihp13/sg13g2 || return 1
  # nested: the seal-ring generator imports cni from pycell4klayout-api
  git -C "$REPO/ihp13/sg13g2" submodule update --init --depth 1 \
      ihp-sg13g2/libs.tech/klayout/python/pycell4klayout-api \
      ihp-sg13g2/libs.tech/klayout/python/pypreprocessor || return 1
  (cd "$REPO" && scripts/download_gds.sh)
}

link_tools() {
  # Small exec wrappers (not symlinks): scripts such as sby locate their
  # modules relative to their own path, which a symlink would break.
  local f
  as_root ln -sfn "$TOOLS/slang-yosys-plugin/slang.so" "$TOOLS/yosys/share/yosys/plugins/slang.so"
  for f in "$TOOLS"/{openroad,yosys,verilator,riscv-gnu-toolchain,pulp,iverilog,verible}/bin/* \
           "$TOOLS"/klayout/klayout "$TOOLS"/klayout/strm*; do
    [[ -f "$f" && -x "$f" ]] || continue
    # rm first: never write through an old symlink into the real binary
    as_root rm -f "$BIN/$(basename "$f")"
    printf '#!/bin/sh\n# generated by WSH-1 scripts/setup_cloud.sh\nexec "%s" "$@"\n' "$f" \
      | as_root tee "$BIN/$(basename "$f")" > /dev/null
    as_root chmod 755 "$BIN/$(basename "$f")"
  done
  as_root ldconfig
}

run_bg() {       # name, function, args...
  local name=$1; shift
  ( "$@" ) > "$LOGDIR/$name.log" 2>&1 &
  PIDS+=("$!"); NAMES+=("$name")
}

do_install() {
  mkdir -p "$LOGDIR"; as_root mkdir -p "$MARKDIR"
  write_fetcher
  # apt and python3 must exist before the registry fetches; python3 is in the base image.
  PIDS=(); NAMES=()
  run_bg apt step_apt
  local l
  for l in "${LAYERS[@]}"; do
    read -r name digest <<< "$l"
    run_bg "layer-$name" step_layer "$name" "$digest"
  done
  run_bg or-tools step_ortools
  run_bg python step_python
  [[ "$WITH_REPO" -eq 1 && -n "$REPO" ]] && run_bg pdk step_pdk
  local i rc=0
  for i in "${!PIDS[@]}"; do
    if wait "${PIDS[$i]}"; then
      log "ok    ${NAMES[$i]}"
    else
      rc=1; fail "${NAMES[$i]} failed; last lines of $LOGDIR/${NAMES[$i]}.log:"
      tail -n 15 "$LOGDIR/${NAMES[$i]}.log" >&2
    fi
  done
  link_tools
  log "install finished in $(( $(date +%s) - T0 )) s"
  return $rc
}

# --- check -------------------------------------------------------------------
ver() {          # label, command...  -> prints first line of output
  local out
  if out=$("${@:2}" 2>&1 | grep -v '^\s*$' | head -n 1) && [[ -n "$out" ]]; then
    printf "  %-12s %s\n" "$1" "$out"
  else
    printf "  %-12s MISSING (%s)\n" "$1" "$("${@:2}" 2>&1 | grep -v '^\s*$' | tail -n 1 | cut -c1-120)"; BAD=1
  fi
}

do_check() {
  BAD=0
  echo "WSH-1 toolchain check (reference: $REF_REPO:$REF_TAG)"
  ver yosys      yosys -V
  ver slang      bash -c 'yosys -q -p "plugin -i slang" && echo "yosys-slang plugin loads"'
  ver sby        bash -c 'sby --help >/dev/null && echo "SymbiYosys (bundled with yosys $(yosys -V | cut -d" " -f2)), solvers: $(for s in yices-smt2 z3 boolector; do command -v $s >/dev/null && printf "%s " $s; done)"'
  ver openroad   bash -c 'v=$(openroad -version 2>/dev/null | tail -n 1); [[ -n $v ]] && echo "OpenROAD $v"'
  ver klayout    bash -c 'QT_QPA_PLATFORM=offscreen klayout -v'
  ver verilator  verilator --version
  ver iverilog   bash -c 'iverilog -V 2>/dev/null | head -n 1'
  ver bender     bender --version
  ver riscv-gcc  riscv64-unknown-elf-gcc --version
  ver verible    bash -c 'verible-verilog-lint --version | head -n 1'
  ver python     python3 --version
  ver py-pkgs    python3 -c 'import cocotb, numpy, scipy, klayout.db as k; print("cocotb", cocotb.__version__, "numpy", numpy.__version__, "scipy", scipy.__version__, "klayout.db", k.__version__ if hasattr(k,"__version__") else "ok")'
  if [[ -n "$REPO" && $WITH_REPO -eq 1 ]]; then
    local sub=OK g
    for g in ihp13/sg13cmos5l/libs.tech/klayout/tech/drc/run_drc.py ihp13/sg13g2/ihp-sg13g2/libs.tech/klayout \
             ihp13/sg13g2/ihp-sg13g2/libs.tech/klayout/python/pycell4klayout-api/source/python/cni; do
      [[ -e "$REPO/$g" ]] || sub=MISSING
    done
    printf "  %-12s %s\n" "pdk-klayout" "$sub (ihp13 submodules)"; [[ $sub == OK ]] || BAD=1
    if (cd "$REPO" && scripts/download_gds.sh --check >/dev/null 2>&1); then
      printf "  %-12s %s\n" "pdk-gds" "OK (manifest digests match)"
    else
      printf "  %-12s %s\n" "pdk-gds" "MISSING (run scripts/download_gds.sh)"; BAD=1
    fi
  elif [[ $WITH_REPO -eq 0 ]]; then
    printf "  %-12s %s\n" "pdk" "skipped (--tools)"
  else
    printf "  %-12s %s\n" "repo" "not found: PDK checks skipped"
  fi
  printf "  %-12s %s\n" "tools-size" "$(du -sh "$TOOLS" /opt/or-tools 2>/dev/null | awk '{print $1}' | paste -sd+)"
  printf "  %-12s %s\n" "disk /" "$(df -h / | awk 'NR==2 {print $3" used, "$4" free ("$5")"}')"
  if [[ $BAD -eq 0 ]]; then echo "READY"; else echo "NOT READY"; fi
  return $BAD
}

# --- main ----------------------------------------------------------------------
MODE=install; WITH_REPO=1
case "${1:-}" in
  --check) MODE=check ;;
  --tools) WITH_REPO=0 ;;
  --list-layers) mkdir -p "$LOGDIR"; write_fetcher; exec python3 -I "$FETCHER" ls "${2:-$REF_REPO:$REF_TAG}" ;;
  -h|--help) usage; exit 0 ;;
  "") ;;
  *) fail "unknown argument $1"; usage; exit 2 ;;
esac
REPO="$(find_repo || true)"

if [[ $MODE == check ]]; then
  do_check; exit $?
fi
do_install; rc=$?
do_check || rc=1
log "total $(( $(date +%s) - T0 )) s"
exit $rc
