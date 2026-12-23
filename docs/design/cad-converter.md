# STEP and IGES converter and device delivery

<!-- cspell:ignore IGES NURBS OCCT opencascade gmsh mesher assimp freecad freecadcmd cadquery cascadio linkrods fltk libglvnd qtbase qttranslations libocct llvmlite vtkmodules stepio DRAWEXE BRep BRepMesh StlAPI STEPControl IGESControl TKDESTEP TKDEIGES TKDESTL TKXSBase TKMesh TKShHealing TKTopAlgo TKGeomAlgo TKBRep TKGeomBase TKMath TKernel TKXCAF TKVCAF TKService libheif exiftool dcraw hostpath iosemutil buildx aarch narinfo binutils scipy Defl listext Numba tessellator hschendel XLIB -->

**Status: Decided, not yet built** (#4672, follow-up to #3230 under epic #2994). The owner delegated the converter
choice. Nothing is wired in this PR: STEP and IGES keep the generic file view until the follow-up build tickets
below land.

## The decision in short

1. **Converter:** a small purpose-built C++ CLI (`quark-cad`, ~150 lines, MIT-0) linking dynamically against Open
   CASCADE Technology (`opencascade-occt`, LGPL-2.1 with the OCCT exception) through `STEPControl_Reader`,
   `IGESControl_Reader`, `BRepMesh_IncrementalMesh`, and `StlAPI_Writer`.
2. **NixOS appliance delivery:** a Nix package (`nix/packages/quark-cad.nix`) linked against stock
   `pkgs.opencascade-occt` (prebuilt in `cache.nixos.org` for `aarch64-linux`, `x86_64-linux`, and `aarch64-darwin`)
   and added to `systemd.services.quark.path` in `nix/modules/appliance.nix`. Existing appliances receive it
   through the signed NixOS OTA closure pull (`nix/modules/ota.nix`) — a one-time +46.1 MiB zstd download
   (+218.6 MiB NAR on disk), and 0 bytes of delta on subsequent Quark-only releases.
3. **Container and developer hosts:** a multi-stage build in `Dockerfile` (compiled against Debian 13's
   `libocct-data-exchange-dev`, linked at runtime to `libocct-data-exchange-7.8`), or omitted until parity is
   wanted because the backend checks `exec.LookPath("quark-cad")` and degrades cleanly to `501`. The `quark` Go
   binary stays `CGO_ENABLED=0` and keeps plain cross-compilation for `linux/arm64` and `darwin/arm64`.
4. **Why not an existing CLI:** every existing tool we evaluated either cannot read mechanical STEP/IGES (`assimp`),
   violates the patent-free closure guard by pulling `ffmpeg` and `x265` (`freecad`, 5.4 GiB), explodes RAM and
   disk (`cadquery`, 1.9 GiB and 538 MiB peak RSS on an 88 KiB file), drags in Qt 6 + GTK 3 (`mayo`, 676 MiB NAR,
   absent from Debian 13), or drags in GCC + Python + FLTK while using a finite-element mesher unsuitable for
   display (`gmsh`, 890 MiB NAR / +207 MiB zstd OTA, 540 triangles for a 6-face cube, 1.3×–5× slower and +20–27 MiB
   higher RSS than direct OCCT).

## Context: what exists today and what changed since #4672 was opened

- **3D model viewing today.** `modelFormatForName` (`lib/utils/model_viewer_files.dart`) maps `.stl`, `.obj`,
  `.ply`, `.gltf`/`.glb`, and `.3mf` to pure-Dart parsers (`packages/quark_widgets/lib/src/model_viewer/quark_model_parser.dart`)
  that return a `QuarkModelMesh` within `QuarkModelLimits` (64 MiB, 1,000,000 triangles, 10 s). `.step`, `.stp`,
  `.iges`, and `.igs` return null and fall back to the generic file view.
- **3D model thumbnails today.** The server never renders 3D models: `internal/thumbnails/routes.go` answers `404`
  with `"clientRender": true`, and the client renders a 400 px PNG off-screen (`lib/services/model_thumbnails.dart`)
  from the parsed `QuarkModelMesh` and uploads it via `PUT /api/v0/thumbnails/*`.
- **Agreed CAD pipeline (#3230).** [`docs/architecture/cad-formats.md`](../architecture/cad-formats.md) settled the
  contract: the viewer stays on `QuarkModelMesh` fed binary STL, and tessellation runs on the Quark in a short-lived
  child process writing to `<data>/cache/models/`, served with `http.ServeContent`, bounded on input size, output
  bytes (`84 + 50 × maxTriangles`), time, and concurrency (one `iosemutil` slot).
- **Host delivery changed.** When #4672 was opened, Quark targeted Armbian and `quark install`, so any new OS
  package meant an `armbian-build` image change that reached only freshly flashed devices. Since #4683, Armbian and
  `quark install` are gone: Quark ships as a declarative NixOS appliance (`flake.nix`, `nix/modules/appliance.nix`)
  updated atomically in the field via signed Nix closure pulls (`nix/modules/ota.nix`), alongside a Debian 13
  container image (`Dockerfile`). `nix/modules/appliance.nix` already puts runtime helper tools on
  `systemd.services.quark.path` (`postgresql`, `restic`, `exiftool`), sets `MemoryHigh=80%` and `MemoryMax=90%`
  on `quark.service`, and enforces `system.forbiddenDependenciesRegexes = [ "ffmpeg" "x265" ]` (#2378).

## Candidate comparison

### Footprint, license, and platform support

NixOS sizes were queried from `cache.nixos.org` for `aarch64-linux` at the exact `nixpkgs` revision pinned in
`flake.lock` (`39b5f66b5e5b20ccd09f8bb68dfb44126068fe94`). Incremental Nix figures subtract the `bashInteractive`
+ `glibc` base closure already present on every appliance. Debian sizes were measured with
`apt-get -s install --no-install-recommends` on `debian:13-slim` (Quark's `Dockerfile` base).

| Candidate | Reads STEP + IGES? | License | NixOS `aarch64-linux` closure (total / inc. NAR / inc. zstd OTA) | Debian 13 size (installed / download) | `ffmpeg` / `x265` in closure? | `linux/arm64` & `darwin/arm64` |
| --- | --- | --- | --- | --- | --- | --- |
| **Custom OCCT CLI (`quark-cad`)** (recommended) | Yes (AP203/214/242 + IGES) | MIT-0 + LGPL-2.1 (OCCT exception) | 265.9 MiB / +218.6 MiB / **+46.1 MiB** (`opencascade-occt` 7.9.3; binary 35 KiB) | 385.1 MiB / 89.3 MiB (`libocct-data-exchange-7.8`, 80 pkgs; ~50–60 MiB if headless OCCT) | No | Prebuilt OCCT in nixpkgs for both; `brew install opencascade` on macOS; `quark` stays `CGO_ENABLED=0` |
| **`gmsh`** (`gmsh -2 -format stl -bin`) | Yes | GPL-2.0-or-later | 890.2 MiB / +838.3 MiB / **+207.2 MiB** (4.15.2; pulls `gcc-16.2.0` 267 MiB + `python3` 141 MiB + `binutils` 37 MiB + FLTK) | 436.1 MiB / 104.5 MiB (120 pkgs; pulls FLTK, X11, Mesa) | No | Prebuilt in nixpkgs for `aarch64-linux` and `aarch64-darwin` |
| **`mayo`** (`mayo-conv`) | Yes | BSD-2-Clause + LGPL-2.1 (OCCT) | 676.2 MiB / +628.9 MiB / **+129.5 MiB** (0.9.0; pulls `qtbase` 87 MiB, `gtk+3` 43 MiB, `icu4c` 40 MiB, `assimp`) | Not packaged in Debian 13 | No | Prebuilt in nixpkgs for `aarch64-linux` and `aarch64-darwin` |
| **FreeCAD CLI** (`freecadcmd`) | Yes | LGPL-2.1-or-later | **5.4 GiB** (1.1.4) | 1,608.7 MiB / 384.5 MiB (291 pkgs) | **Yes** (`ffmpeg-9.0.2`, `x265-4.3`) | `aarch64-linux` only; `aarch64-darwin` fails eval in pinned nixpkgs |
| **`assimp`** (`assimp-utils`) | **No** (rejects mechanical STEP; no IGES) | BSD-3-Clause | 70.6 MiB / +23.3 MiB / +5.7 MiB (6.0.5) | 14.1 MiB / 3.6 MiB (5 pkgs) | No | Both |
| **CadQuery** (`cadquery` 2.8.0 / `OCP`) | STEP only (no built-in IGES importer) | Apache-2.0 + LGPL-2.1 (OCCT) | Not in nixpkgs | Not in Debian; `pip` installs **1.9 GiB** (`vtkmodules` 639 MB, `llvmlite` 173 MB, `OCP` 264 MB, `scipy` 138 MB) | N/A | PyPI wheels exist for `aarch64-linux` and `macosx_arm64` |
| **`cascadio`** (Python OCCT wrapper) | 0.1.1: STEP -> GLB only (0.2rc adds IGES, still GLB-only) | MIT + LGPL-2.1 (static OCCT) | Not in nixpkgs | Not in Debian; ~99 MB installed + Python 3 runtime | N/A | PyPI wheels for `aarch64-linux` and `macosx_arm64` |
| **OCCT `DRAWEXE`** (`occt-draw`) | Yes (via Tcl script) | LGPL-2.1 (OCCT exception) | Same as `opencascade-occt` (265.9 MiB) | Included in OCCT (0.3 MiB wrapper) | No | Same as OCCT; unsafe Tcl interpreter surface |
| **Pure Go libraries** | **No** (no B-rep STEP/IGES kernel exists in Go) | — | — | — | — | — |
| **Rust `truck-stepio`** | Partial STEP only (no IGES) | Apache-2.0 / MIT | Custom build | Custom build (adds Rust toolchain) | No | Cross-compiles, but lacks IGES and full NURBS coverage |
| **Dart AP242 tessellation-only** | AP242 tessellated faces only; **no IGES** | MIT-0 (in-repo) | 0 | 0 | No | All client platforms |

### Measured speed, memory, and mesh output

All timings and peak RSS values were measured on an x86_64 Linux host (30 GiB RAM) inside `debian:13-slim`
containers (`python:3.12-slim` for CadQuery and `cascadio`) using `/usr/bin/time -f`. Inputs are Open CASCADE's
public test models (`screw.step`, `linkrods.step`, `bearing.iges`, `hammer.iges`), Mayo's `cube.step` and
`cube.iges`, and a 10× arrayed compound of `linkrods.step` (`large_assembly.step`, 18.91 MiB).

| Sample file | `quark-cad` prototype (`relDefl=0.002`) | `gmsh -2 -format stl -bin -v 0` | `freecadcmd` (`Relative=True, 0.1`) | `cadquery` 2.8.0 (`tol=0.1`) | `assimp` 5.4.3 |
| --- | --- | --- | --- | --- | --- |
| `cube.step` (15.5 KiB) | **0.08 s**, **46.4 MiB**, 12 triangles | 0.21 s, 72.2 MiB, **540 triangles** | — | — | error (IFC schema) |
| `screw.step` (86.5 KiB) | **0.05 s**, **48.2 MiB**, 920 triangles | 0.11 s, 74.6 MiB, 288 triangles | 0.63 s, 122.8 MiB, 328 triangles | 2.41 s, **537.8 MiB**, 328 triangles | error (IFC schema) |
| `linkrods.step` (1.71 MiB) | **0.36 s**, **62.8 MiB**, 3,382 triangles | 0.55 s, 85.7 MiB, 792 triangles | 0.55 s, 135.3 MiB, 2,938 triangles | 3.40 s, **551.0 MiB**, 2,938 triangles | error (IFC schema) |
| `cube.iges` (12.1 KiB) | **0.04 s**, **44.8 MiB**, 12 triangles | 0.10 s, 70.0 MiB, **540 triangles** | — | — | error (no reader) |
| `bearing.iges` (1.23 MiB) | **0.21 s**, **56.1 MiB**, 6,340 triangles | 1.06 s, 77.2 MiB, 2,148 triangles | 0.58 s, 127.0 MiB, 787 triangles | unsupported | error (no reader) |
| `hammer.iges` (1015 KiB) | **0.12 s**, **48.9 MiB**, 1,645 triangles | 0.29 s, 73.6 MiB, 574 triangles | 0.38 s, 125.1 MiB, 1,491 triangles | unsupported | error (no reader) |
| `large_assembly.step` (18.91 MiB, 10× `linkrods`) | **4.69 s**, **135.3 MiB**, 10,452 triangles (4× finer `relDefl=0.0005`: 4.67 s, 135.5 MiB, 17,712 triangles) | 6.05 s, 154.8 MiB, 6,006 triangles | — | — | error |

Notes on specific candidates from the runs:

- **`assimp`:** `assimp listext` advertises `*.step;*.stp`, but routes them exclusively to its architectural IFC
  loader (`ERROR: Failed to load file: IFC: Unrecognized file schema: AUTOMOTIVE_DESIGN_CC1 ...`). IGES is not
  recognized at all. Disqualified.
- **`freecad`:** Disqualified on NixOS by `services.quark-appliance.enforcePatentFreeClosure`: its 5.4 GiB closure
  pulls both `ffmpeg-9.0.2` and `x265-4.3`, which `nix/modules/appliance.nix` forbids. It is also 1.6 GiB on Debian
  and fails evaluation on `aarch64-darwin`.
- **`cadquery`:** Unusable on a 2–4 GiB SBC. Importing CadQuery + OCP + VTK + Numba/LLVM consumes 538 MiB peak RSS
  and 2.4 s before meshing an 86 KiB screw, takes 1.9 GiB of Python packages, and lacks a built-in IGES importer.
- **`cascadio`:** 0.1.1 converted `screw.step` (0.30 s, 93.5 MiB RSS) and `linkrods.step` (0.74 s, 107.1 MiB RSS)
  to GLB, failed on `bearing.iges` and `hammer.iges`, requires a Python 3 runtime, and is absent from nixpkgs and
  Debian.
- **`gmsh`:** Works on both STEP and IGES and passes the patent-free check, but fails on three practical counts:
  1. **Closure bloat in NixOS:** stock `pkgs.gmsh` drags `gcc-16.2.0` (267.3 MiB), `python3` (140.8 MiB), `binutils`
     (36.6 MiB), and `fltk` into the runtime closure — **890.2 MiB NAR / +207.2 MiB zstd OTA**, 4.5× the OTA cost
     of `opencascade-occt`. Overriding `gmsh` headless would drop `cache.nixos.org` hits and force CI to compile
     Gmsh on every nixpkgs bump.
  2. **Wrong mesher for display:** Gmsh generates finite-element meshes rather than display tessellations. It split
     a 6-face cube into 540 triangles (90 per flat face) while leaving `screw.step` and `linkrods.step` coarsely
     faceted (288 and 792 triangles), and offers no built-in pre-write cap matching `QuarkModelLimits.maxTriangles`.
  3. **Higher RSS and latency:** +19–27 MiB higher peak RSS and 1.3×–5× slower than direct OCCT across all seven
     files, plus unsolicited entity counts written to stdout on IGES even with `-v 0`.
- **`mayo` (`mayo-conv`):** Uses OCCT's display tessellator and carries a clean BSD-2-Clause license, but pulls
  Qt 6, GTK 3, ICU, and Assimp (676.2 MiB NAR / +129.5 MiB zstd OTA), is not packaged in Debian 13, and still lacks
  a pre-write triangle cap.
- **`occt-draw` (`DRAWEXE`):** Running an interactive Tcl interpreter against untrusted file paths and names adds an
  unnecessary command-injection surface and offers no structured cap enforcement.
- **Pure Go / Rust / Dart AP242:** No pure-Go STEP/IGES B-rep kernel exists (packages like `github.com/hschendel/stl`
  handle polygonal meshes only). Rust's `truck-stepio` has no IGES support and incomplete STEP coverage. The
  pure-Dart AP242 tessellation reader remains a zero-dependency fallback if OCCT is ever declined, but draws only
  AP242 files with embedded tessellation and zero IGES files.

## Why `quark-cad` over `opencascade-occt` wins

Writing ~150 lines of C++ over OCCT's four stable public classes (`STEPControl_Reader`, `IGESControl_Reader`,
`BRepMesh_IncrementalMesh`, `StlAPI_Writer`) is the smallest, fastest, and safest option:

- **Smallest NixOS footprint with zero OCCT compilation in CI.** Linking against stock `pkgs.opencascade-occt`
  pulls prebuilt binaries straight from `cache.nixos.org` (`+46.1 MiB` zstd one-time OTA download, `+218.6 MiB` NAR
  on disk, zero `ffmpeg`/`x265`). Only the ~150-line `quark-cad` source compiles in CI (~2 seconds).
- **Clear future shrinking path without breaking the contract.** If 218.6 MiB NAR ever matters on tight SD cards,
  building a headless `opencascade-occt` override (`BUILD_MODULE_Visualization=OFF`, `BUILD_MODULE_Draw=OFF`,
  `USE_TK=OFF`, `USE_XLIB=OFF`, `USE_OPENGL=OFF`, `USE_FREEIMAGE=OFF`) and caching it in `nixos/cache/` (the way
  CI already caches the Raspberry Pi kernel) shrinks the linked OCCT libraries to ~50–60 MiB uncompressed
  (~15–20 MiB zstd) with zero change to `quark-cad` or the Go backend.
- **Best memory and speed.** 45–63 MiB peak RSS on single parts and 1.7 MiB assemblies, 135 MiB peak RSS on an
  18.9 MiB 10× assembly, and 0.04–4.69 s wall time on x86_64.
- **Exact control over caps and output.** `quark-cad` computes linear deflection relative to the model's bounding-box
  diagonal (`max(diag × relDefl, 1e-4)`), counts triangles across all faces **before** writing STL so an oversized
  mesh aborts with exit code `3` without writing 50 MiB to disk, always writes binary STL, silences OCCT stdout
  chatter, and accepts only fixed positional arguments (no shell or script interpreter).
- **Clean licensing.** `quark-cad` itself is MIT-0 and links dynamically to OCCT (LGPL-2.1 with the OCCT exception,
  which explicitly permits dynamic linking and use across a subprocess boundary). `quark` invokes it via `os/exec`
  and never links OCCT.

## How it reaches every host

### NixOS appliance (primary target)

- Add `nix/packages/quark-cad.nix`, a tiny `stdenv.mkDerivation` compiling `tools/quark-cad/main.cpp` against
  `pkgs.opencascade-occt` (both `x86_64-linux` and `aarch64-linux`, plus `aarch64-darwin` for dev shells).
- Export `quark-cad` from `flake.nix` and add it to `systemd.services.quark.path` in `nix/modules/appliance.nix`
  beside `cfg.postgresql.package`, `pkgs.restic`, and `pkgs.exiftool`.
- **Why `nix/` is justified (`AGENTS.md`, "OS image changes are a last resort"):** evaluating trimmed NURBS B-rep
  geometry requires a C++ geometry kernel, and `quark` stays `CGO_ENABLED=0` and runs unprivileged without network
  self-downloads. Declaring `quark-cad` in `nix/modules/appliance.nix` delivers it automatically to existing
  appliances on their next signed NixOS OTA update (`nix/modules/ota.nix`) — no re-flash and no manual install —
  while keeping `enforcePatentFreeClosure` intact.

### Container image (`Dockerfile`)

- Add a short multi-stage build step in `Dockerfile` (installing `g++` and `libocct-data-exchange-dev` in a build
  stage, compiling `quark-cad`, and copying only the stripped ~35 KiB binary into the final `debian:13-slim` stage
  with `libocct-data-exchange-7.8`). That costs +89.3 MiB apt download / +385.1 MiB uncompressed in the container
  image — still smaller than `gmsh` (+104.5 MiB / +436.1 MiB) — and gives parity between appliances and containers.
- Because the backend checks `exec.LookPath("quark-cad")` and degrades to `501` when missing, container support can
  also be deferred or split into its own PR if the container image size budget is tighter than the appliance's.

### `darwin/arm64` and `linux/arm64` cross-compilation

- The `quark` Go binary stays `CGO_ENABLED=0`; `GOOS=darwin GOARCH=arm64` and `GOOS=linux GOARCH=arm64` builds are
  completely unaffected.
- `aarch64-linux` appliances build `quark-cad` natively on `ubuntu-26.04-arm` in `nixos-build.yml` and
  `nixos-ota-publish.yml`. In this evaluation, the prototype compiled cleanly inside a `linux/arm64`
  `debian:13-slim` container (67 KiB stripped) and converted both `screw.step` (920 triangles) and `bearing.iges`
  (6,270 triangles) to binary STL under QEMU user emulation.
- `aarch64-darwin` developers can compile `quark-cad` locally against `brew install opencascade` (or `nix build
  .#quark-cad`); without it installed, STEP/IGES requests return `501` and fall back to the generic file view.

## Streaming, memory, and safety contract (unchanged from #3230)

Nothing in [`docs/architecture/cad-formats.md`](../architecture/cad-formats.md) or `AGENTS.md`'s streaming/memory
rules is weakened:

- **No buffering in Go.** The source file is passed to `quark-cad` by host path via `vfs.HostPather` (one of its
  two permitted uses in `AGENTS.md`) after checking `Stat().Size()` against the input cap (starting at 64 MiB,
  matching `QuarkModelLimits.maxBytes`). The Go server never reads the STEP/IGES file or the output STL into heap.
- **Bounded output and disk cache.** `quark-cad` writes binary STL to a temporary file under
  `<data>/cache/models/`, keyed by namespace, path, size, and modification time, then atomically renames it into
  place. Output size is bounded both inside `quark-cad` (`maxTriangles = 1,000,000`) and by the Go parent
  (`84 + 50 × maxTriangles` bytes ≈ 47.7 MiB). Cached files are served directly with `http.ServeContent`.
- **Bounded time, concurrency, and memory.** One `iosemutil` slot (`cad` or `raw`) ensures at most one conversion
  runs at a time. Each invocation runs under `exec.CommandContext` with a hard timeout (starting at 30 s) and
  `WaitDelay`. On the NixOS appliance, the child inherits `quark.service`'s cgroup (`MemoryHigh=80%`,
  `MemoryMax=90%`), so a pathological model kills only `quark-cad` while the server keeps serving.
- **Board spike before locking production caps.** All timings above are x86_64 host measurements (plus `linux/arm64`
  QEMU compile/smoke verification). Before fixing the production input-size cap, timeout, and default deflection,
  the first build ticket must run `quark-cad` on a real 4-core ARM board (Raspberry Pi 4 / ODROID-N2+) against a
  large assembly (20–50 MiB) and record peak RSS and wall time.

## Why this PR stops at the design doc

Implementing `quark-cad` means introducing a new C++ source directory, a Nix derivation that adds +218.6 MiB NAR
(+46.1 MiB OTA) to `nix/modules/appliance.nix`, and `Dockerfile` runtime libraries before any backend endpoint or
viewer path uses it. Shipping dead weight in the appliance closure before the Go handler exists goes against
one-item, reviewable PRs. The work splits cleanly into four follow-up tickets:

## Follow-up tickets

1. **`cad: add quark-cad CLI, Nix package, and ARM board RSS spike`** — Add `tools/quark-cad/main.cpp` (~150 lines)
   and `nix/packages/quark-cad.nix`, export `quark-cad` from `flake.nix`, test against STEP and IGES fixtures
   (including triangle-cap abort and malformed input), and measure peak RSS and wall time on a real 4-core ARM
   board against a large assembly to finalize the input cap, deflection, and timeout.
   **Difficulty: standard (small C++ tool, Nix derivation, and hardware RSS measurement).**
2. **`backend: convert STEP and IGES to cached binary STL via quark-cad`** — Add the `GET` conversion endpoint
   under `internal/files` (with access checks, `vfs.HostPather`, `iosemutil` single-slot gate, `<data>/cache/models/`
   disk cache with bounded eviction, `http.ServeContent`, `501` when `quark-cad` is absent, `422` on conversion or
   cap failure, and `.golangci.yml` `depguard` allowlist entries). Waits for ticket 1.
   **Difficulty: standard (bounded subprocess orchestration, disk cache, and HTTP integration tests).**
3. **`nix & docker: ship quark-cad on NixOS appliances and container images`** — Add `quark-cad` to
   `systemd.services.quark.path` in `nix/modules/appliance.nix`, verify `nix/checks/appliance-eval.nix` (including
   `enforcePatentFreeClosure`), and wire the multi-stage build into `Dockerfile` and `docs/container.md`. Waits for
   ticket 1 (can land with or right after ticket 2).
   **Difficulty: standard (NixOS module wiring, eval checks, and multi-stage Dockerfile update).**
4. **`frontend: open STEP and IGES in the 3D model viewer`** — Update `modelFormatForName`
   (`lib/utils/model_viewer_files.dart`), route `.step`/`.stp`/`.iges`/`.igs` through the conversion endpoint in
   `ModelViewerController` (mapping `501`/`422` to the generic file fallback), and enable client-rendered model
   thumbnails for converted CAD files. Stacked on ticket 2.
   **Difficulty: standard (controller routing, error fallback, and widget/controller tests).**
