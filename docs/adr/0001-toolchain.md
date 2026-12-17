# ADR 0001: Native EDA toolchain from single layers of the reference container

- Status: accepted (Phase 0, 2026-12-17)
- Deciders: lead engineer (Claude), owner review via PR

## Context

Croc's flow scripts are written for one environment: the IIC-OSIC-TOOLS container.
The brief names release 2025.12, but the imported Croc (`docker-compose.yml`, README
"Getting started") now pins **`hpretl/iic-osic-tools:2026.09`** and says no other
version is supported. We therefore target 2026.09.

Our Claude Code cloud VM is Ubuntu 24.04 x86_64, 4 vCPU, 16 GB RAM, with a ~30 GB
writable allowance. The container is ~20 GB unpacked, and the Docker daemon is not
running in the VM, so "just use the container" is not an option.

Croc's scripts call, at minimum (read from `yosys/`, `openroad/`, `klayout/`,
`verilator/`, `sw/Makefile`, `scripts/*.sh`):

| Script | Tools it calls |
|---|---|
| `yosys/run_synthesis.sh` | `yosys` + `slang` plugin (`yosys plugin -i slang.so`), `gawk`, `bender` (`--flist`) |
| `openroad/run_backend.sh` | `openroad` (Qt offscreen for report PNGs) |
| `klayout/run_finishing.sh` | `klayout` batch mode (`-zz -rx -r`) |
| `klayout/run_drc.sh` | `python3` + IHP `run_drc.py` (imports `klayout.db`), which spawns `klayout` |
| `verilator/run_verilator.sh` | `verilator` (links with `mold`), `bender`, `g++`, `make` |
| `sw/Makefile` | `riscv64-unknown-elf-gcc/objcopy/objdump` with an `rv32i/ilp32` multilib |
| `scripts/update_pdk.sh`, `download_gds.sh` | `curl`, `unzip`, `patch`, `sha256sum` |
| `scripts/run_checks.sh` (optional) | `verible-verilog-lint`, `clang-format` |

## Options considered

| Option | Verdict |
|---|---|
| OSS CAD Suite (Yosys, Verilator, sby) + KLayout .deb + Precision Innovations OpenROAD .deb | No OpenROAD .deb for Ubuntu 24.04 exists; the newest Precision Innovations build is 2023 (Ubuntu ≤ 22.04). OpenROAD 26Q4 publishes source only. Versions would also differ from Croc's reference. |
| Build OpenROAD from source | ~1 h on 4 cores plus SWIG/OR-Tools/spdlog builds; can't fit a < 5 min setup script. |
| `openroad/orfs` Docker image | Built on Ubuntu 26.04: its glibc is newer than the VM's. |
| Nix (LibreLane cache) | Works, but adds a package manager and a different OpenROAD commit. |
| **Fetch individual layers of the reference image** | **Chosen.** Each tool is one `COPY /foss/tools/<tool>` layer built on Ubuntu 24.04, the same OS as the VM. |

## Decision

`scripts/setup_cloud.sh` talks to the Docker Hub registry API directly (stdlib
Python, no daemon), downloads only the tool layers it needs, **pinned by sha256
digest** and verified while streaming, and unpacks them at the original prefix
`/foss/tools` so compiled-in paths keep working. OR-Tools (an OpenROAD dependency,
RUNPATH `/opt/or-tools/lib`) is streamed out of the 1.7 GB base layer by path
filter (93 MB kept). Shared libraries the binaries link against (Qt5/Qt6, Tcl,
Boost 1.83 serialization, yaml-cpp, toml++, libgit2, Ruby) come from apt; the list
was derived with `ldd`. Tools go on `PATH` through small `exec` wrappers in
`/usr/local/bin` (symlinks break `sby`, which finds its modules relative to itself).

Measured: full install **~25 s** on a warm VM (layers ~3 s, base-layer filter ~22 s,
apt ~14 s, all in parallel); `--check` < 1 s; tools 1.1 GB + 93 MB OR-Tools, plus
~0.9 GB of PDK submodules (well under the 12 GB budget).

## Versions in use vs the reference

| Tool | Reference 2026.09 (tool_metadata.yml) | Ours | Match |
|---|---|---|---|
| Yosys (+ sby, eqy, mcy, yices) | v0.69 | 0.69 (9f75ca1f9) | same binary |
| yosys-slang plugin | 43a93f4 (slang 31a2960) | same | same binary |
| OpenROAD | 50432012f | 26Q3-2443-g50432012f | same binary |
| KLayout | v0.30.12 | 0.30.12 | same binary |
| Verilator | v5.052 | 5.052 | same binary |
| RISC-V GCC (riscv-gnu-toolchain) | 2026.08.27 (GCC 16.1.0, multilib rv32i/ilp32, rv32e, rv32imcb) | same | same binary |
| Bender / sv2v | e800209 (0.32.1) / v0.0.13-13 | same | same binary |
| Icarus Verilog | d1982fc | 14.0 (devel) | same binary |
| Verible | v0.0-4294-gc1d8f5e8 | same | same binary |
| OR-Tools | 9.14 | 9.14 | same files |
| Python | 3.12 (Ubuntu) | **3.13.18** (VM default `/usr/local/bin/python3`) | differs |
| `klayout` Python module (DRC runner) | from container | PyPI `klayout==0.30.12` | same version |
| cocotb / numpy / scipy | n/a (container has its own) | 2.1.0 / 2.5.5 / 1.18.1 | pinned |
| SMT solvers | yices (bundled) | yices + z3 + boolector (apt) | superset |
| Shared libs (Qt, Boost, Tcl, …) | Ubuntu 24.04 apt | Ubuntu 24.04 apt | same distro; patch levels may differ |
| IHP KLayout tech | submodules `ihp13/sg13cmos5l` @43ac621, `ihp13/sg13g2` @c1d6f49 | same, shallow clones | same |
| PDK views | `ihp13/pdk` + `scripts/download_gds.sh` | same, digests verified | same |

## Consequences

- Flow errors are unlikely to be tool-version problems, which was the main risk
  CLAUDE.md flagged. The remaining differences are Python 3.13 (only our own scripts
  and the DRC runner use it) and apt patch levels.
- Docker Hub becomes a dependency of every fresh VM. Anonymous pulls are rate-limited
  (100 manifests per 6 h per IP); we only fetch blobs by digest, so one setup costs
  one token request and no manifest pulls. If the 2026.09 tag is ever deleted, the
  pinned digests still resolve as long as the image exists; otherwise rerun
  `scripts/setup_cloud.sh --list-layers <new tag>` and update the digests here.
- `/foss/tools` is a non-standard path on a normal Ubuntu box. That's intentional:
  it mirrors the reference container one-to-one.
- OpenROAD's scripts set `set_thread_count 8`; the VM has 4 vCPUs. We leave Croc's
  scripts unmodified for the baseline (oversubscription only costs a little speed).
- To upgrade: change `REF_TAG`, run `--list-layers`, paste the new digests and
  apt libs (`ldd` on each binary), and record the change here.
