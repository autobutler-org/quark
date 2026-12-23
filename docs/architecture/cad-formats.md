# STEP and IGES in the 3D model viewer

<!-- cspell:ignore IGES NURBS OCCT opencascade gmsh mesher emscripten -->

**Status: approved design, converter chosen (#4672), nothing built yet.** Decision for #3230, a follow-up to the 3D
model viewer (#2988) under the viewer epic #2994. It answers the two questions the issue asks: what the model viewer
hands a CAD reader, and where the tessellation runs. Both decisions below are agreed. The follow-up converter and
delivery decision — a small purpose-built Open CASCADE CLI (`quark-cad`) shipped via `nix/modules/appliance.nix` and
NixOS OTA — is recorded in [`docs/design/cad-converter.md`](../design/cad-converter.md) (#4672). Until the build
tickets there land, a `.step`, `.stp`, `.iges` or `.igs` file opens in the generic file view, as it does today
(`modelFormatForName` in `lib/utils/model_viewer_files.dart` returns null for them).

## Why these two are different

STL, OBJ, PLY, glTF and 3MF store triangles. The viewer reads them in pure Dart
(`packages/quark_widgets/lib/src/model_viewer/quark_model_parser.dart`) into a `QuarkModelMesh`, on the client,
within `QuarkModelLimits`.

STEP (ISO 10303) and IGES store a boundary representation: faces are trimmed NURBS, cylinders, cones and tori,
bounded by edge loops, and nothing in the file says where the triangles go. Drawing one means evaluating those
surfaces, intersecting them with their trims, and meshing the result to a tolerance: the work of a geometry
kernel. The open-source one is Open CASCADE Technology (OCCT), C++, LGPL-2.1 with an exception. Arch's
`opencascade` 7.9.3 package installs 156 MiB and depends on VTK and Tk (`pacman -Si opencascade`). There is no
Dart or Go kernel to reach for, and writing one is not a ticket, it is a product.

A STEP AP242 file *can* carry tessellated geometry beside the B-rep (`TRIANGULATED_FACE`,
`TRIANGULATED_SURFACE_SET`). A pure-Dart reader of those entities would need no kernel, but most exporters
write the B-rep alone, so it would draw a minority of real files and fall back on the rest. IGES has no
equivalent. That is noted as Option D, not offered as the answer.

## Decision 1: what the viewer exposes

**The viewer's surface stays `QuarkModelMesh`, and a CAD file reaches it as a format the viewer already reads.**
Whatever tessellates a STEP file writes binary STL, and the client parses it with the STL reader it has.

- `QuarkModelMesh` is already the hand-off: typed lists, no Flutter types, crosses an isolate as plain data.
  `QuarkModelViewer`, the measurements (#3228), the moving preview (#3231) and the thumbnail upload (#3227) all
  take one, so a converted model gets all four for nothing.
- Binary STL is the smallest contract that works: an 84-byte header, then 50 bytes a triangle, written
  front to back. A converter can stream it, the server can serve it with `http.ServeContent`, and its size
  bounds its triangle count before a byte is parsed. CAD files are Z-up by convention, and so is
  `QuarkModelFormat.stl`.
- glTF would keep colors and part names, which STL drops. That is a later upgrade through the same endpoint,
  and the glTF reader already exists; it is not needed to show the shape.
- There is no new Dart interface, registry or plugin hook. Nothing else would implement one today
  (`AGENTS.md`, "Build what was asked").

## Decision 2: where the tessellation runs

### Option A: on the Quark, in a child process, cached on disk (recommended)

The server runs a converter executable against the file's host path, which is one of the two permitted uses of
`vfs.HostPather` (handing a path to an external process). It is the pattern `internal/photos/decode.go`
already uses for a RAW with no embedded preview: find the tool with `exec.LookPath`, run it under a context,
and degrade when it is missing.

- **Endpoint.** One `GET` under the files router that answers `model/stl` (or `application/sla`) for a STEP or
  IGES path the caller can read, through the usual access check. It answers `501` when no converter is
  installed and `422` when the converter fails or the result is over the caps; the client maps both to the
  viewer's existing fallback (the file's details).
- **Streaming.** The converter writes to a temporary file in `<data>/cache/models/`, keyed like the thumbnail
  cache by namespace, path, size and modification time, then renames it into place. The response is
  `http.ServeContent` over that file. Nothing is read into the heap; the source is never copied.
- **Bounds.** The source is refused over a size cap from `Stat` (the viewer's 64 MiB is the starting point).
  The output is refused over `84 + 50 × maxTriangles` bytes, checked while it is written, which kills the
  child. A timeout kills it too. One semaphore slot (a new `cad` class in `pkg/util/iosemutil`, or the `raw`
  class) means two models never mesh at once.
- **Memory.** OCCT's meshing grows with the model's face count and the chosen deflection, and a large
  assembly can take hundreds of MiB; this has not been measured on a board in this session, and a spike must
  measure it before the caps are fixed. What makes it safe is where it runs: a child process inside the
  service's cgroup, which the appliance's unit (`nix/modules/appliance.nix`) already caps at `MemoryHigh` 80% and `MemoryMax` 90% of RAM
  (`docs/architecture/capacity.md`). The kernel kills the child and the Go server keeps serving; a failed
  mesh is one fallback, not an outage.
- **Cross-compilation.** None changes. The `quark` binary stays `CGO_ENABLED=0` (`.goreleaser.yaml`) and
  builds for `darwin/arm64` and `linux/arm64` as it does now. The converter is a separate executable.
- **Client.** `modelFormatForName` learns the four extensions, and `ModelViewerController` reads the bytes from
  the conversion endpoint instead of `CodeViewerService.readRange` for them, then parses them as
  `QuarkModelFormat.stl`. Roughly the size of the glTF sibling-file change (#3225).

This is also where the deferred plugin design (#1086, closed as not planned) would have put it: a subprocess on
the server. Doing it as a plain child process needs none of that design's host, tokens or registry, and if a
plugin host ever lands, the converter moves behind it without the endpoint changing.

**What it costs: a converter on the device.** That is the dependency question for the owner:

| Converter | What it is | Cost |
| --------- | ---------- | ---- |
| `gmsh` from the distribution | GPL mesher that reads STEP and IGES through OCCT and writes STL (`gmsh in.step -2 -format stl -o out.stl`) | an apt package plus OCCT, well over 100 MiB installed; GPL is fine across a process boundary; its own mesher, tuned for simulation meshes rather than display |
| A small converter of our own | a few hundred lines of C++ over OCCT's `STEPControl_Reader`, `IGESControl_Reader`, `BRepMesh_IncrementalMesh` and `StlAPI_Writer` | the most control over deflection and memory, but a C++ build per architecture in CI and a second release artifact |
| FreeCAD headless | full CAD application | far too heavy for the board |

Whichever it is, it has to reach the device. `AGENTS.md` keeps the OS image as a last resort, and the audience
for Quark does not install packages from a terminal. The honest options are: put it in the image as a base
package (an image change), have the server fetch it (a download outside the package manager), or ship
nothing and light the feature up only where an admin installed the converter, as dcraw is today.

### Option B: on the client (not recommended)

On the web, OCCT compiled to WebAssembly with emscripten (`occt-import-js`, `opencascade.js`, both LGPL)
tessellates in the browser. It is a multi-megabyte module to download, and the phone, not the Quark, pays the
meshing memory. iOS and Android have no equivalent short of building OCCT natively for each and binding it over
FFI, which `tailnet_flutter` shows is a heavy build to carry. A web-only viewer for these formats would split
the app's behavior by platform, which the Flutter rules here avoid.

### Option C: OCCT inside the `quark` binary through cgo (not recommended)

It ends `CGO_ENABLED=0` and the plain cross-compile to `darwin/arm64` and `linux/arm64`, needs a C++ toolchain
and OCCT for each target in CI, and puts a C++ parser of untrusted files in the server's own address space: a
crash or a runaway allocation takes the whole Quark with it rather than one conversion.

### Option D: read only STEP's embedded tessellation, in Dart (not recommended as the answer)

No dependency, and the client does it like the other formats. It draws only AP242 files whose exporter chose
to write tessellated faces, and no IGES file. Worth revisiting if Option A is declined and users turn out to
have such files.

## Outcome

Agreed: Decision 1 as written, the viewer's surface is `QuarkModelMesh`, reached through binary STL. Decision 2
is Option A, a child process on the Quark with its cache and caps. The converter and device-delivery choice is
settled in [`docs/design/cad-converter.md`](../design/cad-converter.md) (#4672): a small C++ CLI (`quark-cad`) over
stock `opencascade-occt`, delivered to NixOS appliances through `nix/modules/appliance.nix` and signed OTA pulls.
Until its build tickets land, STEP and IGES keep the generic file view, which is a calm fallback the epic already
accepts.
