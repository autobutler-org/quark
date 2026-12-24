# Carrying a PowerPoint file's embedded fonts into the deck

<!-- cspell:ignore fntdata fsType sfnt deobfuscate deobfuscated deobfuscation obfuscatedFont fontdata libeot subsetted subsetting CanvasKit skwasm FreeType Montserrat Lato odttf Skia Noto mtxutil officezip LZCOMP glyf maxp cmap head hhea loca ttcf usWeightClass fsSelection macStyle CTFontManager CTFontManagerRegisterFontsForURL TTEMBED XORENCRYPTDATA TTCOMPRESSED gstatic OTFs TTFs Familjen Grotesk OpenDyslexic Literata GoRegular Newsreader Geist Impeller CoreText FontMgr FontFace iosemutil accessutil eventbus storageutil -->

**Status: Proposed** ([#3699](https://github.com/autobutler-org/quark/issues/3699), originally relocated from #3697
as a design sub-issue of [#3657](https://github.com/autobutler-org/quark/issues/3657)). No app code is changed in
this pull request.

This document audits the embedded-font import and loading code that has since landed on `origin/main`
([#4667](https://github.com/autobutler-org/quark/pull/4667),
[#4689](https://github.com/autobutler-org/quark/pull/4689), and the read-only presentation viewer in
[#5066](https://github.com/autobutler-org/quark/pull/5066)), specifies the full PPTX/OOXML embedded-font format and
licensing boundary, identifies the concrete gaps remaining across import, Flutter font registration, the read-only
viewer, user-facing fallback copy, and `.pptx` export round-tripping, and breaks the remaining work into numbered
follow-up build tickets. Decisions marked **Owner call** are summarized in
[Open questions for the owner](#open-questions-for-the-owner) for sign-off before implementation begins.

## The design in short

A person who imports a PowerPoint presentation — or opens one in the read-only presentation viewer — should see the
deck's own typography whenever the font's license allows it, without installing fonts on their device, without
one deck's subsetted font breaking another deck, and without risking server or client memory on hostile files.

Six rules govern the design:

1. **Honor the font's own embedding license (`OS/2` `fsType`), fail closed when unsure.** Every embedded font
   carries a 16-bit `fsType` permission field. For editable `.qslide` decks, Quark keeps only **Installable**
   (`0x0000`) and **Editable** (`0x0008`) outline fonts. Restricted (`0x0002`), Preview & Print (`0x0004`),
   bitmap-only (`0x0200`), reserved bits, ambiguous multi-bit flags, or unreadable `OS/2` tables are refused with a
   plain-language warning.
2. **Read every real-world PPTX embedded-font encoding.** Handle plain TrueType/OpenType (`sfnt`), Embedded
   OpenType (EOT v1/v2.1/v2.2, plain, XOR-`0x50`, and MicroType Express LZCOMP+CTF), and ECMA-376 Part 2 GUID-XOR
   obfuscated fonts (`.odttf` / `obfuscatedFont`). Always store plain deobfuscated/decompressed `.ttf`/`.otf`
   bytes beside the deck.
3. **Keep fonts strictly per deck, never installed system-wide.** Extracted fonts live in `<stem>_media` beside
   `<stem>.qslide` (not in a database table, not in a global font directory, and never registered persistently with
   the OS). In Flutter, fonts load via `FontLoader` into process memory only, scoped by a **content-hash family
   name** so a subsetted font from Deck A can never collide with or corrupt Deck B.
4. **Bound every byte on both server and client.** Zip entry counts, per-face caps, per-deck total font caps,
   compressed MTX decode caps, sfnt structural checks, and a client-side `FontLoader` session budget keep
   low-memory Quark hardware and mobile/web renderers safe.
5. **Plain words when a font cannot be used.** Import summaries, viewer banners, and runtime fallback notices name
   the missing font (and style, when partial) in everyday language — never `fsType`, `OS/2`, `EOT`, `ODTTF`, or
   `MTX`.
6. **Round-trip cleanly on `.pptx` export.** Exporting a `.qslide` back to `.pptx` re-checks `fsType`, streams
   referenced carried fonts as uncompressed EOT 2.2 `.fntdata` parts under `<p:embeddedFontLst>` with
   `embedTrueTypeFonts="1"`, and warns rather than failing if a font file was removed or changed.

## What exists today on `origin/main`

When #3699 was filed, Quark dropped every embedded font with one generic warning. Since then, three major PRs
shipped the first half of the feature and the read-only presentation viewer:

| Area | Shipped on `origin/main` | Where it lives |
| --- | --- | --- |
| Embedded font importer (#4667) | Reads `p:embeddedFontLst` -> `p:embeddedFont` (`p:regular`, `p:bold`, `p:italic`, `p:boldItalic` via `/font` rels). Supports raw `sfnt` (`0x00010000`, `true`, `OTTO`) and EOT v1/v2.1/v2.2 (plain and XOR `0x50`). Checks EOT `fsType` and sfnt `OS/2` `fsType` within `maxFontHeadBytes` (256 KiB), capped at `MaxFontBytes` (32 MiB) per face and `MaxMediaBytes` (1 GiB) overall. Deduplicates repeated parts. | `pkg/util/pptxutil/import_fonts.go`, `pkg/util/pptxutil/import_xml.go`, `pkg/util/pptxutil/import_qslide.go`, `pkg/util/pptxutil/pptxutil.go` |
| MicroType Express decoder (#4689) | Pure-Go MTX (LZCOMP + Compact Table Format 3-block) decompressor bounded by `MaxFontBytes`, with fuzz targets (`FuzzDecode`, `FuzzBuildSfnt`) and Apache-2.0 Google Slides fixture (`Roboto-Regular.fntdata`). Wired into `openFont` when `eotFlagCompressed` (`0x4`) is set. | `pkg/util/mtxutil/mtx.go`, `lzcomp.go`, `ctf.go`, `glyf.go`, `metrics.go` |
| Disk storage & import API (#4667) | `ImportPptxToQslide` passes the same `storeMedia` closure for `StoreMedia` and `StoreFont`. Fonts land in `<stem>_media/<Family>-<Style>.<ext>` with `KeepBoth`, are marked with `photos.MarkDocumentMedia` (hidden from Photos), get ownership via `accessutil.RecordOwner`, and are cleaned up by `discardImport` on failure. | `internal/files/office.go:580-660`, `internal/files/handlers_office.go:180-242` |
| `.qslide` schema & codec (#4667) | `DeckFont(family, bold, italic, source, extra)` and `Presentation.fonts`, additive at schema version 6 (older readers preserve it in `extra` and render fallback fonts). Importer writes `fonts` in the `.qslide` header ahead of `slides`. | `packages/quark_slides/lib/src/model/deck_font.dart`, `presentation.dart`, `qslide_codec.dart` |
| App font handling & `DeckFontRegistry` (#4667) | Root `pubspec.yaml` bundles no slide fonts. `packages/quark_widgets/pubspec.yaml` bundles `Geist`, `Newsreader`, and `GoRegular` in its font manifest and keeps book-reader fonts (`Literata`, `OpenDyslexic`, etc.) as plain assets loaded lazily via `BookFonts.load` (`FontLoader`). `SlidesService.load` awaits `DeckFontRegistry.instance.register(deck.fonts, serial: serial)` using `FontLoader(font.family)` before returning. `SlideTextLayout` and `SlideChartPainter` pass `fontFamily` straight to `TextStyle`. | `pubspec.yaml`, `packages/quark_widgets/pubspec.yaml`, `packages/quark_widgets/lib/src/books/book_fonts.dart`, `lib/services/deck_font_registry.dart`, `lib/services/slides_service.dart:141-158`, `packages/quark_slides/lib/src/canvas/slide_text_layout.dart`, `slide_chart_painter.dart:85` |
| Slide toolbar font picker | `SlideEditorController.defaultFontFamilies` is hardcoded to `['sans-serif', 'serif', 'monospace']`. `SlideToolbarActions.fontFamilies` lists only those three generic families. | `lib/controllers/slide_editor_controller.dart:257`, `lib/widgets/slides/toolbar/slide_toolbar_actions.dart:154-177` |
| Read-only presentation viewer & presenter (#5066) | `/presentation/<path>` (`PresentationViewerController`, `QuarkPresentationView`) and presenting `.pptx`/`.pptm`/`.ppsx` in `SlidePresentPage` call `GET /api/v0/previews/slides` (`PreviewSlides`), which sets `StoreFont: nil`, and `GET /api/v0/previews/part` (`OpenDocumentPart`), which serves only `ppt/media/` images. | `internal/files/previews.go:478-634`, `lib/controllers/presentation_viewer_controller.dart`, `lib/pages/slide_present_page.dart:62-75` |
| `.pptx` export (#1172) | `walkQslide` (`pkg/util/pptxutil/qslide.go:130`) hits `default:` and skips `"fonts"`. `ExportQslideParams` has `OpenImage` only, `presentationPart()` writes `saveSubsetFonts="1"` with no `<p:embeddedFontLst>`, and exported `.pptx` files carry no fonts. | `pkg/util/pptxutil/export.go`, `qslide.go`, `package.go`, `media.go`, `internal/files/office.go:434-466` |

### Gaps found by auditing `origin/main`

1. **No ECMA-376 GUID-XOR obfuscation (`.odttf` / `obfuscatedFont`).** `openFont`
   (`pkg/util/pptxutil/import_fonts.go:220`) recognizes only raw `sfnt` and EOT (`0x504C`). Any `.pptx` that uses
   ECMA-376 Part 2 §14.2.9 GUID-XOR obfuscated fonts fails with `errBadFont`.
2. **Permissive `fsType` multi-bit check.** `embeddingAllowed` (`pkg/util/pptxutil/import_fonts.go:331`) returns
   `usage == 0 || usage&fsTypeEditable != 0`. That accepts `0x000A` (Restricted + Editable, explicitly tested in
   `import_fonts_test.go:123`) and even `0x0009` (Reserved bit 0 + Editable), and ignores high reserved bits
   (`0xFC00`). Under OpenType `OS/2` v3+, bits 0–3 are mutually exclusive; ambiguous flags conflict with Quark's
   "when unsure, refuse and warn" rule.
3. **Unscoped global `FontLoader` registration breaks subsetted fonts across decks.** `DeckFontRegistry`
   (`lib/services/deck_font_registry.dart:61-78`) calls `FontLoader(font.family)` with the raw family name (such as
   `"Montserrat"`) and deduplicates by `serial + path`, not content hash. PowerPoint and Google Slides embed
   **subsetted** fonts by default (`saveSubsetFonts="1"`). Opening Deck A registers Deck A's subset globally under
   `"Montserrat"`; opening Deck B (with a different subset or full font under `"Montserrat"`) collides with Deck A's
   already-registered faces or drops glyphs that Deck A did not use. Identical font bytes in two different folders
   also get loaded into Skia memory twice.
4. **Sequential, blocking font downloads with no client memory cap.** `SlidesService.load` awaits every font
   download serially inside `DeckFontRegistry.register` with no timeout; a deck with 8 faces over a slow remote
   connection stalls opening the editor. Registered fonts stay in Skia/CanvasKit RAM until process exit or tab
   reload, with no session cap.
5. **Missing per-deck font caps and heavy MTX peak RAM on the server.** `import_fonts.go` caps each face at
   `MaxFontBytes` (32 MiB), but has no per-deck font-count cap (`MaxEmbeddedFaces`) or total font-byte cap
   (`MaxFontsBytes`) below the 1 GiB `MaxMediaBytes`. Because MTX decompression holds compressed bytes + 3 decoded
   CTF blocks + rebuilt `sfnt` simultaneously (`import_fonts.go:258`, `mtxutil/mtx.go:42`), a single hostile 32 MiB
   MTX part can spike server heap to ~96 MiB on a small home device. In addition, `openSfnt` does not validate that
   sfnt table records stay within bounds or do not overlap, and fails if `OS/2` lies past 256 KiB.
6. **Read-only presentation viewer (#5066) and `.pptx` presenter carry no fonts and over-warn.** `PreviewSlides`
   passes `StoreFont: nil`, so `/presentation/<path>` and presenting a `.pptx` directly always draw fallback fonts
   and increment `X-Quark-Import-Warnings` even for decks with legally usable fonts.
7. **No round-tripping on `.pptx` export.** Importing a `.pptx`, editing a slide, and exporting back to `.pptx`
   silently drops every carried font because `ExportQslide` skips `"fonts"`.
8. **Editor UI and warning copy gaps.**
   - `SlideToolbarActions.fontFamilies` does not list the deck's carried families, so the user cannot apply an
     imported font like `Montserrat` to new text in that deck.
   - `fontsWarning` (`import_fonts.go:118`) does not distinguish "too large" from "unreadable", uses plural
     "Embedded fonts (Lato) were..." for a single font, and does not name a missing style (e.g. `"Lato Bold"`) when
     Regular succeeded and Bold failed.
   - `ImportPptxResult` (`internal/files/office.go:515`) and `ImportPptxJSON` (`internal/files/routes.go:47`) drop
     `pptxutil.ImportPptxResult.Fonts`.
   - `DeckFontRegistry` silently swallows runtime fetch/load failures (`catch (_) {}`), giving the user no notice
     if a font file in `<stem>_media` was deleted, moved, or rejected by Skia.

## 1. What the PPTX/OOXML format stores and how to read it

### PresentationML structure

In an OOXML presentation package (`.pptx`, `.pptm`, `.ppsx`), embedded fonts are declared once at the presentation
root (`ppt/presentation.xml`, ECMA-376 Part 1 §19.2.1.10–13):

```xml
<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
                xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                embedTrueTypeFonts="1" saveSubsetFonts="1">
  ...
  <p:embeddedFontLst>
    <p:embeddedFont>
      <p:font typeface="Montserrat" panose="02000503000000000000" pitchFamily="34" charset="0"/>
      <p:regular r:id="rId10"/>
      <p:bold r:id="rId11"/>
      <p:italic r:id="rId12"/>
      <p:boldItalic r:id="rId13"/>
    </p:embeddedFont>
  </p:embeddedFontLst>
</p:presentation>
```

- Each `<p:embeddedFont>` names a typeface in `<p:font typeface="..."/>` and up to four style references:
  `<p:regular>`, `<p:bold>`, `<p:italic>`, and `<p:boldItalic>`.
- Each `r:id` resolves through `ppt/_rels/presentation.xml.rels` to an internal relationship whose `Type` ends with
  `/font` (covering both Transitional `http://schemas.openxmlformats.org/officeDocument/2006/relationships/font`
  and Strict `http://purl.oclc.org/ooxml/officeDocument/relationships/font`). External targets
  (`TargetMode="External"`) are already dropped by `importer.rels` (`import.go:240`).
- Individual text runs (`a:rPr/a:latin typeface="..."`) and theme font schemes (`a:majorFont`, `a:minorFont`)
  already resolve to that same typeface name in `slideReader.typeface` (`import_text.go:274`).

### Binary encodings inside `ppt/fonts/`

The zip entry's extension (`.fntdata` or `.odttf`) does **not** reliably tell the reader which binary encoding is
inside. In the wild, four encodings appear:

| Encoding | Typical `[Content_Types].xml` type | How to recognize it | Producers observed / known | Quark handling |
| --- | --- | --- | --- | --- |
| **1. Plain `sfnt` (TrueType / OpenType)** | `application/x-fontdata` or `application/x-font-ttf` | First 4 bytes are `0x00010000` (TrueType), `0x74727565` (`true`), or `0x4F54544F` (`OTTO`, CFF OpenType) | Third-party OOXML writers, simplified exports | **Shipped (#4667).** Validate directory + `OS/2` `fsType`, stream directly. |
| **2. Uncompressed / XOR EOT** | `application/x-fontdata` | `uint16le(head[34:36]) == 0x504C`, version in `{0x00010000, 0x00020001, 0x00020002}`, `Flags & 0x4 == 0`. Optional `TTEMBED_XORENCRYPTDATA` (`0x10000000`) | LibreOffice Impress, older PowerPoint builds | **Shipped (#4667).** Check EOT `fsType` at offset 32, skip `EOTSize - FontDataSize`, XOR payload with `0x50` if flagged, then parse inner `sfnt`. |
| **3. Compressed EOT (MicroType Express / MTX)** | `application/x-fontdata` | Same EOT header with `TTEMBED_TTCOMPRESSED` (`0x00000004`) set (often alongside `0x10000000`) | **Microsoft PowerPoint (Windows & Mac), Google Slides** | **Shipped (#4689).** Check EOT `fsType`, skip header, undo `0x50` XOR if flagged, decode 3-block LZCOMP+CTF via `pkg/util/mtxutil.Decode`, then validate inner `sfnt`. |
| **4. ECMA-376 GUID-XOR obfuscated (`ODTTF`)** | `application/vnd.openxmlformats-officedocument.obfuscatedFont` | Content type is `obfuscatedFont` (or `.odttf` extension) and the part's basename holds a GUID (`{XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX}` or 32 hex digits with dashes) | ECMA-376 Strict / XPS-derived writers, some Keynote / third-party exporters | **Gap — add in Ticket 1.** Derive 16-byte key from GUID, reverse byte order (`key[15-i]`), XOR bytes `0..15` and `16..31`, then parse as plain `sfnt`. |
| **TrueType collections (`ttcf`) or unknown** | Any | Magic `0x74746366` (`ttcf`) or unrecognized bytes | Rare / damaged | **Refuse** with plain-language unreadable-font warning. |

#### Exact ECMA-376 GUID-XOR deobfuscation rule (Gap 1)

Per ECMA-376 Part 2 §14.2.9 (*Font Obfuscation*, symmetric XOR):

1. Read `[Content_Types].xml` once per import (bounded by `MaxXMLPartBytes`) to map both `<Override PartName="...">`
   and `<Default Extension="...">` to content types, or detect an `.odttf` part basename containing a GUID.
2. Parse the GUID from the part's basename (stripping optional `{}` braces and `-` hyphens -> 32 hex digits -> 16
   bytes `g[0..15]`). PresentationML `CT_EmbeddedFontDataId` carries `r:id` only (unlike WordprocessingML's
   `w:fontKey`), so the GUID lives in the part name (for example `ppt/fonts/{001B70DC-AA60-4AD5-90EC-18A0948E1EAE}.odttf`
   or `.fntdata`). If a writer puts an optional `fontKey` attribute on `p:regular`/`p:bold`/`p:italic`/`p:boldItalic`,
   accept it as a fallback key source.
3. Reverse the 16 GUID bytes: `k[i] = g[15 - i]` for `0 <= i < 16`.
4. XOR bytes `0..15` with `k[0..15]` and bytes `16..31` with `k[0..15]`. Bytes `32..EOF` are untouched.
5. Pass the resulting stream into `openSfnt`, which checks the `sfnt` magic (`0x00010000`, `true`, `OTTO`) right
   away — if the key was wrong or the part was corrupt, the magic fails immediately after 32 bytes.

```mermaid
flowchart TD
    Part["ppt/fonts/* part<br/>(officezip.PartLimited)"] --> CT{"Content-Type == obfuscatedFont<br/>or .odttf with GUID?"}
    CT -->|"Yes"| XOR32["XOR bytes 0..15 & 16..31<br/>with reversed 16-byte GUID"]
    XOR32 --> SFNT
    CT -->|"No"| Magic{"First 4 bytes == sfnt?"}
    Magic -->|"Yes (0x00010000 / true / OTTO)"| SFNT
    Magic -->|"No"| EOT{"EOT magic 0x504C<br/>at offset 34?"}
    EOT -->|"No"| Bad["Refuse: unreadable font<br/>(warn user)"]
    EOT -->|"Yes"| EotPerm{"EOT header fsType<br/>permitted?"}
    EotPerm -->|"No"| Lic["Refuse: license<br/>(warn user)"]
    EotPerm -->|"Yes"| Skip["Skip EOT header<br/>(optional XOR 0x50)"]
    Skip --> Comp{"Flags & 0x4<br/>(MTX compressed)?"}
    Comp -->|"No"| SFNT
    Comp -->|"Yes"| MTX["mtxutil.Decode<br/>(bounded compressed + decoded caps)"]
    MTX -->|"Error"| Bad
    MTX -->|"OK"| SFNT["Validate sfnt directory,<br/>bounds & OS/2 fsType"]
    SFNT -->|"Invalid / past cap"| Bad
    SFNT -->|"Disallowed fsType"| Lic
    SFNT -->|"Permitted"| Store["Stream plain .ttf / .otf<br/>to StoreFont"]
```

## 2. Licensing & embedding permissions (`OS/2` `fsType`)

A font's license belongs to its foundry, not to the person who received the `.pptx`. Every compliant OpenType /
TrueType font encodes its embedding rights in the 16-bit `fsType` field at byte offset 8 of the `OS/2` table (and
EOT repeats a copy at byte offset 32 of the EOT header):

| Bit / Mask | Value | OpenType name | Legal meaning | Editable import (`.qslide`) | Read-only viewer (`/presentation/`) |
| --- | --- | --- | --- | --- | --- |
| Bits 0–3 = `0` | `0x0000` | **Installable** | May be embedded, extracted, and permanently installed for any use. | **Allow** | **Allow** |
| Bit 1 | `0x0002` | **Restricted License** | Must not be modified, embedded, or exchanged in any manner. | **Refuse** | **Refuse** |
| Bit 2 | `0x0004` | **Preview & Print** | May be loaded temporarily to view or print this document read-only; must not be used to edit. | **Refuse** | **Owner call** (see Options below) |
| Bit 3 | `0x0008` | **Editable** | May be loaded temporarily to view and edit this document; must not be installed permanently. | **Allow** | **Allow** |
| Bit 0 | `0x0001` | Reserved | Must be zero. | **Refuse** | **Refuse** |
| Bit 8 | `0x0100` | **No Subsetting** | Font must not be subsetted when embedded. | **Allow** (Quark stores whole as received and never subsets) | **Allow** |
| Bit 9 | `0x0200` | **Bitmap Embedding Only** | Only embedded bitmaps may be embedded; outlines may not. | **Refuse** (Quark renders outlines) | **Refuse** |
| Bits 4–7, 10–15 | `0x00F0`, `0xFC00` | Reserved | Must be zero. | **Refuse** | **Refuse** |

### Tightening `embeddingAllowed` (Gap 2)

On `origin/main`, `embeddingAllowed` (`pkg/util/pptxutil/import_fonts.go:331`) is:

```go
if fsType&fsTypeBitmapOnly != 0 {
    return false
}
usage := fsType & fsTypeUsageMask
return usage == 0 || usage&fsTypeEditable != 0
```

That has two subtle defects:

- It accepts `0x000A` (`0x0002 | 0x0008`, Restricted + Editable). In OpenType `OS/2` versions 0–2, an old clause
  said "the least restrictive bit wins", but starting in `OS/2` version 3 (2001), Microsoft and the OpenType spec
  made bits 0–3 **strictly mutually exclusive** because combining Restricted and Editable is ambiguous/invalid.
- It accepts `0x0009` (`0x0001 | 0x0008`, reserved bit 0 set) and ignores non-zero reserved bits in `0x00F0` and
  `0xFC00`.

### Options for multi-bit `fsType` and Preview & Print

| Decision | Options | Tradeoffs | Recommendation |
| --- | --- | --- | --- |
| **Multi-bit & reserved `fsType` bits** | **A. Strict single-bit check** (`fsType & 0xFCFE` checked: reserved bits `0xFC00`, `0x00F0`, `0x0001` must be 0; bit 9 must be 0; low nibble must be **exactly** `0x0000` or **exactly** `0x0008`).<br>**B. Version-aware `OS/2` check** (allow least-restrictive bit only when `OS/2` table `version <= 2`, require mutual exclusivity for `version >= 3`; reject reserved bits in all versions). | **A** is simpler, matches #3657's "anything unclear keeps the warning" rule, and refuses malformed combinations like `0x000A` unconditionally.<br>**B** rescues very old pre-2001 fonts that accidentally set multiple bits, at the cost of accepting a font whose Restricted bit is set. | **Option A (strict)** — Owner call #1. |
| **Preview & Print (`0x0004`) in the read-only viewer (`/presentation/<path>`)** | **A. Installable & Editable only everywhere** (same rule for import and preview).<br>**B. Also allow Preview & Print (`0x0004`) in read-only preview only**, streamed via `GET /api/v0/previews/font` with `Cache-Control: no-store`, never written to disk, never exposed in the editor or export. | **A** has one single policy and zero risk of a preview-only font leaking into an editable deck.<br>**B** makes read-only `.pptx` viewing match PowerPoint's own read-only viewer for commercial Preview & Print fonts (many Adobe/Monotype corporate fonts use `0x0004`), and legally honors the Preview & Print license because the viewer cannot edit or save and `FontLoader` keeps bytes in process RAM only. | **Option A** as the conservative default, with **Option B** cleanly isolated in Ticket 5 if the owner wants full read-only fidelity — **Owner call #2**. |

### Mandatory license invariants (non-negotiable)

- **Both headers must agree.** For EOT parts, both the EOT header's `fsType` (offset 32) and the inner `sfnt` `OS/2`
  `fsType` (offset 8) must pass. A forged EOT header claiming `0x0000` around a restricted inner font is refused.
- **No system-wide installation.** Quark never writes fonts into OS font directories or calls persistent OS font
  registration APIs (such as `CTFontManagerRegisterFontsForURL` with persistent scope).
- **Per-deck scope only.** Carried fonts are never added to a household/global font picker for other decks, and
  never exposed as a standalone "Download font" action.
- **Re-check on export.** When exporting a `.qslide` back to `.pptx`, Quark re-checks `OS/2` `fsType` before
  embedding so a file manually swapped into `<stem>_media` cannot bypass licensing rules.

## 3. Where fonts live once extracted & `.qslide` schema

### Disk storage (shipped in #4667, kept as-is)

Fonts stay beside the deck in `<stem>_media`, using the exact lifecycle already established for imported pictures:

- **Path:** `<rootDir>/<stem>_media/<Family>-<Style>.<ext>` (for example `Talk_media/Montserrat-Regular.ttf`,
  `Talk_media/Lato-BoldItalic.otf`), where `<Family>` keeps letters and digits (`fontFileStem`), `<Style>` is
  `Regular`, `Bold`, `Italic`, or `BoldItalic`, and `<ext>` is `ttf` or `otf` from the sfnt magic.
- **Format on disk:** always the plain, deobfuscated, decompressed `sfnt` bytes — never EOT, MTX, or ODTTF — so the
  client needs zero format decoders and `FontLoader` reads the file directly.
- **Collision & cleanup:** written with `KeepBoth` (`Montserrat-Regular_(1).ttf`), listed in
  `ImportPptxResult.Media`, marked with `photos.MarkDocumentMedia` so Photos ignores the folder, assigned ownership
  via `accessutil.RecordOwner`, and removed by `discardImport` if the import fails partway.
- **Why not a global hash cache, separate `<stem>_fonts` folder, or base64 in `.qslide`?**
  - A separate `<stem>_fonts` folder doubles folder cleanup, rename, and `MediaDirsOf` bookkeeping for no user
    benefit.
  - A global content-addressed cache outside the user's files breaks Quark's filesystem-first rule, needs garbage
    collection, and loses fonts when a deck and its media folder are copied to another Quark or USB drive.
  - Base64 inside `.qslide` bloats JSON by ~33% and forces the editor to re-serialize megabytes of font data on
    every 2-second autosave.

### `.qslide` schema & deduplication

`Presentation.fonts` is already shipped as an additive root field at schema version 6:

```json
{
  "schemaVersion": 6,
  "title": "Quarterly Review",
  "size": {"width": 1920, "height": 1080},
  "fonts": [
    {"family": "Montserrat", "source": "Quarterly Review_media/Montserrat-Regular.ttf"},
    {"family": "Montserrat", "bold": true, "source": "Quarterly Review_media/Montserrat-Bold.ttf"}
  ],
  "slides": [...]
}
```

Two small schema refinements belong in the follow-up tickets:

1. **Deduplicate `(family, bold, italic)` on decode** in `Presentation.fromJson` (keeping the first entry for a
   given `(family, bold, italic)` tuple) so hand-edited or malformed `.qslide` files cannot feed duplicate faces to
   `FontLoader`.
2. **Support `part:` references on `DeckFont.source` for read-only previews.** Just as `ImageSource.parse`
   distinguishes `QuarkFileImage` from `PackagePartImage` (`part:ppt/media/...`), `PreviewSlides` can emit
   `part:ppt/fonts/font1.fntdata` when Ticket 5 wires preview fonts. `SlideEditorController` only saves editable
   decks imported to `<stem>_media`, never preview decks.
3. **Expose `fonts` count in `ImportPptxResult` and `ImportPptxJSON`.** `pptxutil.ImportPptxResult.Fonts` already
   exists (`pptxutil.go:250`) but is dropped in `internal/files/office.go:647` and `handlers_office.go:235`. Exposing
   `"fonts": N` beside `"pictures": N` is strictly additive and lets the import summary or logs report carried
   fonts accurately.

### Lifecycle edge cases

- **Deck moved or copied without `<stem>_media`, or a `.ttf` deleted in Files:** The `.qslide` still opens cleanly;
  missing font files trigger the runtime fallback notice (Section 6) instead of an error screen.
- **Version history restore (`version_qslide_view.dart`):** An older `.qslide` version references the same
  `<stem>_media` paths; if a font file is still there it renders in that font, otherwise it falls back gracefully.
- **No `DeckFont` edits in the editor:** Editing slide text never mutates `Presentation.fonts`, so carried fonts
  survive every autosave untouched.

## 4. Loading fonts in Flutter (`FontLoader`) on every platform

Flutter's `FontLoader(family)..addFont(Future.value(ByteData))..load()` works identically across **all four Quark
targets** (Web, iOS, Android, Linux) using a single Dart code path with no `dart:io` or conditional imports.

### Platform mechanics and constraints

| Platform | Engine path | Persistence / lifetime | Key constraints for Quark |
| --- | --- | --- | --- |
| **Web (CanvasKit / skwasm)** | Passes `ByteData` straight into Skia's WASM `FontMgr` (`loadFontFromList`). Does **not** pass through the browser's CSS `FontFace` / OTS sanitizer. | Lives in WASM linear memory until tab reload; **cannot be unregistered**. | Never makes external CDN calls for loaded fonts. However, if a **subsetted** embedded font is missing a character (for example, a user types a new word), CanvasKit's fallback engine may look for system/Noto fallback fonts; on an offline home LAN, missing glyphs fall back to bundled/local fonts. |
| **iOS** | Registers bytes in Flutter engine's Skia/Impeller typographer RAM (`loadFontFromList`). Never calls persistent `CTFontManagerRegisterFontsForURL`. | Process lifetime only; unloaded on app exit. | Mobile RAM pressure matters if many font-heavy decks are opened in one session -> needs a client session cap. |
| **Android** | Registers bytes in Skia/Impeller FreeType `FontMgr` RAM. | Process lifetime only; unloaded on app exit. | Same mobile RAM pressure; style matching relies on each face's internal `OS/2` `usWeightClass` / `fsSelection` and `head.macStyle`. |
| **Linux** | Registers bytes in Skia FreeType `FontMgr` RAM. | Process lifetime only; unloaded on app exit. | Same single Dart code path; no `fontconfig` or system directory writes. |

### Fixing cross-deck subset collisions: content-hash-scoped family names (Gap 3)

Because `FontLoader` registrations are **global and permanent** for the process/tab lifetime, registering a
subsetted font under its plain name (`FontLoader("Montserrat")`, as shipped on `origin/main`) causes real bugs:

- Deck A embeds a 40-glyph subset of `Montserrat` ("Q3 Review"). `DeckFontRegistry` registers it under
  `"Montserrat"`.
- Deck B uses `Montserrat` with different text ("Budget Forecast") — either without embedding it or embedded with a different
  subset. Because `"Montserrat"` is already globally registered, Flutter resolves Deck B's runs against Deck A's
  subset and renders missing letters in a fallback face or mixes styles unpredictably.
- Deck C embeds the exact same full `Lato-Regular.ttf` bytes from another folder. Because `DeckFontRegistry`
  deduplicates by `serial + path`, it downloads and registers the same font into Skia memory a second time.

#### Options compared

| Option | For | Against |
| --- | --- | --- |
| **A. Content-hash-scoped family names + `fontFamilies` map in `quark_slides`** (recommended) | Two decks never collide unless their family's face bytes are identical; identical bytes across decks register **once**; `TextRun.fontFamily` stays `"Montserrat"` so toolbar labels, `.qslide` JSON, and `.pptx` export stay clean. | Small additive `Map<String, String> fontFamilies` input on `SlideCanvas`, `SlideTextLayout`, and `SlideChartPainter`. |
| B. Keep global plain family names (current `origin/main`) | Zero changes to `quark_slides`. | Broken whenever two decks in one session embed different subsets of the same typeface (PowerPoint's default!). |
| C. Rewrite `TextRun.fontFamily` to `Montserrat#a1b2c3` at import | No lookup map at draw time. | Pollutes `.qslide` files, toolbar labels, and `.pptx` exports with hash suffixes; breaks older readers. |

**Recommendation: Option A.**

#### How Option A works end to end

1. **In `packages/quark_slides` (pure presentation, zero I/O):**
   - Add `final Map<String, String> fontFamilies` (default `const {}`) to `SlideTextLayout`, `SlideCanvas` (both
     editable and `SlideCanvas.readOnly`), `SlideCanvasStyle` (or directly on `SlideCanvas`, matching
     `imageBuilder`), and `SlideChartPainter`.
   - `SlideTextLayout` adds one helper `String? _resolveFamily(String? family) => family == null ? null : (fontFamilies[family] ?? family);`
     and applies it in both `runStyle` (`run.fontFamily`) and `rootStyle` (resolved theme `fontFamily`).
   - `SlideChartPainter._text` applies the same map to `theme.fontOf(theme.body)`.
   - Thumbnails (`SlideThumbnail`), `SlidePresentPage`, and `QuarkPresentationView` pass the same `fontFamilies`
     map to their `SlideCanvas` builders so every surface draws identically.
2. **In `lib/services/deck_font_registry.dart`:**
   - Group a deck's `List<DeckFont>` by `font.family`.
   - Download faces in parallel with bounded concurrency (max 4 in flight) through an injected fetcher (using
     `FilesService.downloadFileBytes` for `.qslide` files and `PreviewsService.fontBytes` for read-only `.pptx`
     previews).
   - For each family with at least one downloaded face, sort its faces deterministically by `(bold, italic)` and
     compute a single SHA-256 over the ordered `(bold, italic, length, bytes)` tuples (using `package:crypto`,
     already in `pubspec.yaml:38`).
   - Scoped name: `'${family}#${digestHex.substring(0, 12)}'`.
   - If that scoped name is already in `_registeredByHash`, skip `FontLoader.load()` completely and immediately
     return `family -> scopedName` (deduplicating identical fonts across decks and devices!).
   - Otherwise, verify the session byte budget (Section 5), register **all** faces of that family together in one
     `FontLoader(scopedName)` call (so Skia/Impeller resolves `FontWeight.bold` and `FontStyle.italic` within the
     same family cleanly), record its byte size, and return `family -> scopedName`.
   - Return a structured `DeckFontLoadResult({required Map<String, String> fontFamilies, required List<String> failedFamilies, required bool budgetExceeded})`.
3. **Non-blocking startup with a 2-second grace window (Gap 4):**
   - Stop blocking `SlidesService.load` indefinitely on sequential font downloads.
   - Instead, `SlideEditorController.load` (and `PresentationViewerController.load` in Ticket 5) starts
     `DeckFontRegistry.loadDeckFonts(...)` as soon as the `.qslide` JSON decodes, awaits it with a **2-second**
     grace timeout (`Future.any` / `.timeout`), and then reveals the canvas immediately:
     - On home LAN (typical < 100 ms), fonts finish well inside 2 seconds and the first frame paints in the real
       typefaces with zero flash of unstyled text.
     - Over slow WAN/Tailscale or large CJK fonts, the deck opens after 2 seconds in fallback fonts; when the
       in-flight load completes, the controller updates `fontFamilies` and calls `notifyListeners()`, triggering a
       clean re-layout.
4. **Deck fonts in the editor toolbar (Gap 8):**
   - `SlideEditorController` exposes `availableFontFamilies`: `defaultFontFamilies` (`['sans-serif', 'serif', 'monospace']`)
     followed by the deduplicated clean family names carried by the currently open deck (`presentation.fonts`),
     scoped to this deck only.
   - `SlideToolbarActions.fontFamilies` reads `controller.availableFontFamilies` so the user can format new text
     boxes in an imported deck's carried fonts. Runs still store the clean family name (`"Montserrat"`).
5. **Read-only presentation viewer (`/presentation/<path>`, #5066) and `.pptx` presenter (Gap 6):**
   - Add `GET /api/v0/previews/font?filePath=...&part=...` in `internal/files/previews.go` (under `iosemutil.Decode`
     and `previewDeadline`), restricted to `ppt/fonts/` entries referenced by `ppt/presentation.xml`'s
     `p:embeddedFontLst`. It runs the same `openFont` validation + deobfuscation/decompression in place, sets
     `Content-Type: font/ttf` or `font/otf`, `X-Content-Type-Options: nosniff`, and `Cache-Control: no-store`,
     and streams the plain font bytes without writing anything to disk.
   - `PreviewSlides` passes a lightweight `StoreFont` callback that checks the font (or validates its eligibility)
     and emits `part:ppt/fonts/...` references in `Presentation.fonts` — stopping valid embedded fonts from
     inflating `X-Quark-Import-Warnings`.
   - `PresentationViewerController` and `SlidePresentPage` (when presenting `.pptx`/`.pptm`/`.ppsx`) pass
     `DeckFontRegistry` a preview fetcher pointing at `/api/v0/previews/font` and thread the resulting
     `fontFamilies` map into `QuarkPresentationView` / `SlideCanvas.readOnly`.

### Relationship to bundled app fonts and fallbacks

- The root app (`pubspec.yaml`) bundles no slide fonts. `packages/quark_widgets/pubspec.yaml` bundles `Geist`,
  `Newsreader`, and `GoRegular` (UI chrome + markup) and keeps the book-reader fonts (`Literata`, `Source Serif 4`,
  `Atkinson Hyperlegible`, `OpenDyslexic`) as lazy assets loaded via `BookFonts.load`.
- Slides intentionally do **not** pull in `Geist` or `BookFonts` as implicit slide defaults: unstyled slide text
  uses generic `sans-serif`, `serif`, or `monospace` (matching `pptxutil`'s `genericFonts` export mapping to
  `Arial`, `Times New Roman`, and `Courier New`), and imported runs keep their explicit PowerPoint `fontFamily`.
- When a glyph is missing from a **subsetted** embedded font (e.g., the user edits an imported heading and types a
  letter not present in the subset), Flutter falls back per glyph to the platform fallback chain. On Web
  (CanvasKit), if the user is offline on a home LAN without internet access, CanvasKit cannot fetch remote Noto
  fallbacks from `fonts.gstatic.com`. Providing `fontFamilyFallback: const ['Geist']` (already bundled in
  `quark_widgets` for Latin scripts) on `SlideTextLayout` when a scoped embedded font is active ensures Latin edits
  to subsetted fonts always have a local, zero-network fallback on Web — flagged as **Owner call #6**.

## 5. Memory, streaming, size bounds, and untrusted font safety

Every `.pptx` is user-supplied and untrusted. Zip declared sizes are treated as fast-reject hints only; every byte
is enforced against what is **actually read** via `officezip.Package.PartLimited` and `countingReader`.

### Server-side bounds: shipped vs. recommended

| Bound | Shipped on `origin/main` | Proposed hardened bound | Why / what happens past it |
| --- | --- | --- | --- |
| Zip entries (`MaxImportEntries`) | `20,000` | `20,000` (keep) | Checked against central directory before reading (`officezip`). Fails import with `ErrTooLarge`. |
| Central directory (`maxCentralDirectoryBytes`) | `16 MiB` | `16 MiB` (keep) | Bounds `archive/zip` directory allocation. |
| Whole package unpacked (`MaxImportBytes`) | `2 GiB` | `2 GiB` (keep) | Shared budget across every part read (`officezip`). Fails import with `ErrTooLarge`. |
| All media + fonts (`MaxMediaBytes`) | `1 GiB` | `1 GiB` (keep) | Counts bytes actually stored. |
| Single font face (`MaxFontBytes`) | `32 MiB` | **`16 MiB`** (or keep `32 MiB` with `8 MiB` compressed cap — **Owner call #4**) | 16 MiB covers every Latin/Cyrillic/Greek face and most CJK faces; a single face larger than 16 MiB is rare in slides and costly on phones/web WASM. Past it: skip face with "too large" warning. |
| Compressed MTX input (`MaxCompressedFontBytes`) | None (uses `32 MiB`) | **`8 MiB`** (new) | MTX cannot stream (`mtxutil.Decode` holds compressed input + 3 decoded CTF blocks + rebuilt sfnt). Capping compressed MTX input at 8 MiB and decoded output at `MaxFontBytes` (16 MiB) drops worst-case MTX peak RAM from **~96 MiB** down to **≤ 40 MiB** per face. |
| All fonts in one deck (`MaxFontsBytes`) | None (up to 1 GiB) | **`64 MiB`** (new) | Prevents a deck with 50 huge fonts from exhausting phone/browser RAM on open. Past it: remaining faces are skipped with "too large" warning. |
| Embedded faces per deck (`MaxEmbeddedFaces`) | None | **`32`** (8 families × 4 styles, new) | Bounds both import work and client `FontLoader` requests. Faces past 32 are skipped and named in the warning. |
| `sfnt` table count (`sfntMaxTables`) | `1,024` | **`128`** | Real OpenType fonts have 10–35 tables; 128 leaves generous headroom while bounding directory validation work. |
| Streaming head / `OS/2` discovery | Single-pass `maxFontHeadBytes = 256 KiB` | Keep single-pass up to 256 KiB, **plus two-pass fallback** when `OS/2` offset > 256 KiB (for plain/ODTTF/uncompressed EOT) | Avoids buffering > 256 KiB while still reading valid fonts whose `OS/2` table was placed after `glyf`. Two-pass opens the part once to discard forward to `OS/2` and check `fsType`, then opens a second time to stream to `StoreFont` (both passes charged to `MaxImportBytes`). |

### Untrusted font parsing & structural validation

Any font Quark stores is eventually handed to **Skia / FreeType / Impeller** on native platforms and **CanvasKit /
skwasm** on the web (bypassing the browser's OpenType Sanitizer). On `origin/main`, `openSfnt` verifies only the
4-byte magic, table count, and `OS/2` offset within 256 KiB.

**Proposed server-side structural hardening (Ticket 1, pure Go, zero new dependencies):**

- Verify `numTables` (`1..128`), `searchRange` / `entrySelector` / `rangeShift` sanity, and unique 4-byte ASCII
  table tags.
- Verify every table record's `offset >= headerEnd`, `offset + length` does not overflow `uint32` or exceed
  `MaxFontBytes`, and no two table byte ranges overlap (after sorting records by offset).
- Verify required core tables exist in the directory (`head`, `hhea`, `maxp`, `cmap`, `OS/2`; plus `glyf`+`loca`
  for TrueType or `CFF `/`CFF2` for `OTTO`).
- Add Go fuzz targets (`FuzzOpenFont`, covering raw sfnt, ODTTF GUID-XOR, EOT plain/XOR, and EOT+MTX) alongside
  existing `mtxutil` fuzzers, plus an allocation test proving a zip part claiming 1 GiB fails without allocating
  1 GiB.

**Full OpenType Sanitizer (OTS) on the server?** Re-implementing or binding C++ OTS (cgo) is a large dependency
tradeoff. Quark's threat model narrows exposure: fonts come from `.pptx` files a household member chose to upload
and open, and are served only to accounts with read access to that deck. Whether structural directory validation +
`mtxutil` bounds + fuzzing is sufficient or whether a full sanitizer should be added is flagged as **Owner call #3**.

### Client-side memory bound (`DeckFontRegistry`)

Because Flutter's `FontLoader` cannot unload registered fonts until app exit or browser tab reload:

- `DeckFontRegistry` tracks `totalRegisteredBytes` across the session against a soft cap of **`128 MiB`** (about
  two maximum-size font-heavy decks).
- Before calling `FontLoader.load()` for a new content-hash family, if `totalRegisteredBytes + familyBytes > 128 MiB`,
  the registry skips registration, sets `budgetExceeded = true`, and lets the deck render in fallback fonts with a
  quiet notice — protecting mobile devices and web CanvasKit tabs from OOM kills.

## 6. What the person sees when a font cannot be used

All user-facing messages follow Quark's plain-words rule: name the font (and style if partial) and explain the
visible effect ("so text may look different"). Never expose `fsType`, `OS/2`, `EOT`, `ODTTF`, `MTX`, or `sfnt`.

### Import summary (`PowerPointImportSummaryDialog`)

Warnings are grouped by reason into at most one line per reason at the deck level (`slide: 0`):

| Cause | Single font | Multiple fonts |
| --- | --- | --- |
| **License refused** (restricted, preview & print, bitmap-only, ambiguous `fsType`) | `"The font Montserrat doesn't allow copying, so text set in it may look different."` | `"The fonts Montserrat and Lato don't allow copying, so text set in them may look different."` |
| **Past size or count limit** (`MaxFontBytes`, `MaxCompressedFontBytes`, `MaxFontsBytes`, `MaxEmbeddedFaces`) | `"The font Noto Sans CJK is too large to bring in, so text set in it may look different."` | `"The fonts Noto Sans CJK and Source Han Serif are too large to bring in, so text set in them may look different."` |
| **Unreadable / damaged / unsupported** (bad header, `ttcf`, failed MTX decode, missing `OS/2`, broken rel) | `"The font Montserrat couldn't be read, so text set in it may look different."` | `"The fonts Montserrat and Lato couldn't be read, so text set in them may look different."` |
| **Fonts not carried at all** (`StoreFont == nil`) | `"Embedded font (Montserrat) was not carried over, so text may look different."` | `"Embedded fonts (Montserrat and Lato) were not carried over, so text may look different."` |

- **Partial style failures:** If `Lato` Regular is carried over and `Lato` Bold is restricted, the warning names
  `"Lato Bold"` (not `"Lato"`), while Regular still renders on screen. If all embedded styles of `Lato` fail for
  the same reason, the warning collapses to `"Lato"`.

### Runtime fallback in editor & read-only viewer

- **Missing file, network failure, or engine load rejection:** The deck still opens and renders in fallback fonts.
  `SlideEditorController` and `PresentationViewerController` expose a non-blocking, dismissible inline notice built
  through `Errors` (or matching the presentation viewer's `PresentationWarningsBanner` style):
  - Single font: `"Couldn't load the font Montserrat, so some text may look different."`
  - Multiple fonts: `"Couldn't load the fonts Montserrat and Lato, so some text may look different."`
  - Client memory cap reached: `"Too many deck fonts are loaded in this session to load Montserrat. Reload the app to use it."`
- **Read-only presentation viewer warnings banner:** Once Ticket 5 serves valid embedded fonts through
  `/previews/font`, decks whose fonts all load show **zero** font warnings. When a font in a read-only preview
  cannot be used, `PresentationWarningsBanner` shows its warning count and (if extended with a detail header or
  popover) names the skipped fonts.
- **Typing into a subsetted font:** If the user edits text set in an imported subsetted font and types a glyph the
  subset does not include, that character falls back cleanly to the fallback font — the same behavior PowerPoint
  exhibits when editing a subset-embedded file. No modal interruption is shown.

## 7. Round-tripping on `.pptx` export

Today, importing `Talk.pptx` (which carries `Montserrat` and `Lato`) into `Talk.qslide`, editing one slide, and
clicking **Export to PowerPoint** strips every embedded font because `walkQslide` ignores `"fonts"` and
`ExportQslide` writes no `<p:embeddedFontLst>`.

### Export wire format choice

| Option | Format written in `ppt/fonts/` | Compatibility | Streaming & complexity |
| --- | --- | --- | --- |
| **A. Uncompressed EOT 2.2 `.fntdata`** (`application/x-fontdata`, `Flags = 0x00000000`, `embedTrueTypeFonts="1"`) (recommended) | Standard 82+ byte EOT 2.2 header (UTF-16LE `FamilyName`, `StyleName`, `VersionName`, `FullName`, matching `fsType`, `MagicNumber = 0x504C`, `Flags = 0`) followed by raw TTF/OTF bytes, zip-deflated | **Best.** Native format expected by Microsoft PowerPoint (Windows & Mac), LibreOffice Impress, and Google Slides for `ppt/fonts/*.fntdata`. | **Streams cleanly.** Header is a few hundred bytes built from the font's `name` + `OS/2` tables; raw font bytes copy directly into the zip entry. No MTX compressor needed. |
| B. ECMA-376 GUID-XOR `.odttf` (`application/vnd.openxmlformats-officedocument.obfuscatedFont`) | GUID-named file with first 32 bytes XORed | WordprocessingML / XPS standard; PowerPoint on Windows historically expects EOT `.fntdata` and may ignore `.odttf` in `ppt/fonts/`. | Streams cleanly (32-byte XOR), but poorer PowerPoint compatibility. |
| C. Raw TTF/OTF as `.fntdata` | Unwrapped sfnt bytes | Works in some third-party readers; PowerPoint Windows expects an EOT header on `.fntdata` and may ignore raw TTF. | Simplest, but unreliable in PowerPoint. |

**Recommendation: Option A (uncompressed EOT 2.2 `.fntdata`)**, verified against real Microsoft PowerPoint
(Windows & Mac), LibreOffice Impress, Apple Keynote, and Google Slides in Ticket 6.

### Export pipeline design

```mermaid
flowchart LR
    QS[".qslide JSON<br/>(walkQslide)"] -->|"Reads root fonts[]<br/>(<= 32 faces)"| Used["Track families referenced<br/>by runs + theme across slides"]
    Used -->|"After slides written"| Open["ExportQslideParams.OpenFont<br/>(gated by access.CanRead)"]
    Open --> Check["Verify sfnt + OS/2 fsType<br/>(Installable / Editable, non-bitmap)<br/>+ read name table (< 256 KiB)"]
    Check -->|"Missing / refused / past cap"| Warn["Append ExportWarning<br/>(continue export)"]
    Check -->|"Permitted"| EOT["Write EOT 2.2 header + stream<br/>raw font into ppt/fonts/fontN.fntdata"]
    EOT --> XML["Emit embedTrueTypeFonts='1' +<br/><p:embeddedFontLst> in presentation.xml,<br/>rels, and [Content_Types].xml"]
```

1. **Read `"fonts"` in `walkQslide` (`pkg/util/pptxutil/qslide.go`):** Parse root `"fonts"` into `header.fonts`
   (capped at `MaxEmbeddedFaces` = 32; excess entries skipped with an export warning).
2. **Track referenced families while streaming slides:** As each slide is written, record every `run.FontFamily`
   plus the theme's `headingFont` and `bodyFont` into a `usedFamilies` set (case-insensitive match). Only fonts
   actually used by the deck are embedded, so deleting slides or switching themes does not bloat the exported
   `.pptx` with unused fonts (**Owner call #5**).
3. **`OpenFont` hook on `ExportQslideParams`:** Add `OpenFont OpenImageFunc` (same `(io.ReadCloser, int64, error)`
   signature). `ExportQslideToPptx` (`internal/files/office.go:434`) wires it identically to `OpenImage`, checking
   `slideImagePath` (no `..` climbing, no `asset:` or `part:`) and `params.CanRead(fontPath)`. When `OpenFont` is
   nil, export embeds no fonts (backward compatible).
4. **Re-verify license and caps before embedding:** For each eligible face (bounded by `MaxFontBytes` and
   `MaxFontsBytes`), verify sfnt structure, re-check `OS/2` `fsType` (Installable or Editable, non-bitmap), and read
   the `name` table strings needed for the EOT 2.2 header (`FamilyName`, `StyleName`, `VersionName`, `FullName`).
   Write the EOT 2.2 header + stream the raw bytes into `ppt/fonts/fontN.fntdata` (zip `Deflate` at `BestSpeed`,
   matching `copyImage` so LibreOffice accepts streaming data descriptors).
5. **Update PresentationML parts (`pkg/util/pptxutil/package.go`):**
   - Only emit `embedTrueTypeFonts="1"` on `<p:presentation>` when at least one font was embedded; omit the
     currently hardcoded `saveSubsetFonts="1"` (or set `saveSubsetFonts="0"`) because Quark does not re-subset fonts
     on export.
   - Write `<p:embeddedFontLst>` with each embedded family's `<p:font typeface="..."/>` and `<p:regular>` /
     `<p:bold>` / `<p:italic>` / `<p:boldItalic>` `r:id`s.
   - Add `<Relationship Id="rId..." Type=".../relationships/font" Target="fonts/fontN.fntdata"/>` in
     `ppt/_rels/presentation.xml.rels` (after slide rels so existing slide rId numbering stays untouched).
   - Add `<Default Extension="fntdata" ContentType="application/x-fontdata"/>` in `[Content_Types].xml` when at
     least one font is embedded.
6. **Non-fatal export failures:** If a font file was deleted, cannot be read, or fails the `fsType` re-check, skip
   it, increment `ExportQslideResult.MissingFonts`, and append an `ExportWarning` (`Slide: 0`,
   `"The font Montserrat couldn't be included in the PowerPoint file, so it may look different there."`). Export
   still succeeds.

## 8. Follow-up build tickets

Ordered in landing sequence; each ticket is one reviewable PR. Because core import (#4667), MTX decompression
(#4689), and the read-only presentation viewer (#5066) are already merged on `origin/main`, these tickets cover
**only the remaining gaps and round-trip work**. Backend API changes land before the Flutter PRs that consume them.

1. **`pptxutil: support GUID-XOR obfuscated fonts (ODTTF), harden fsType/sfnt validation, and add per-deck font caps`** — **Size: M.**
   **Difficulty: hard (parser of untrusted binary font headers, license boundary, and fuzzing).**
   Parse `[Content_Types].xml` in `pptxutil` to detect `application/vnd.openxmlformats-officedocument.obfuscatedFont`
   (and `.odttf` part basenames with GUIDs, plus optional `fontKey`), implement ECMA-376 Part 2 §14.2.9 32-byte
   reversed-GUID XOR deobfuscation, tighten `embeddingAllowed` per Owner call #1 (rejecting multi-bit `0x000A` and
   reserved bits `0x0001`/`0x00F0`/`0xFC00`), add structural `sfnt` directory validation (max 128 tables, sorted
   non-overlapping bounds, core table presence), add two-pass `OS/2` lookup when `OS/2` sits past 256 KiB, and
   enforce `MaxCompressedFontBytes` (8 MiB), `MaxFontsBytes` (64 MiB), and `MaxEmbeddedFaces` (32) plus
   `MaxFontBytes` per Owner call #4. Add `FuzzOpenFont` and a 1 GiB declared-size allocation test.
   Paths: `pkg/util/pptxutil/import_fonts.go`, `pkg/util/pptxutil/import_fonts_test.go`,
   `pkg/util/pptxutil/import_xml.go`, `pkg/util/pptxutil/import.go`, `pkg/util/pptxutil/pptxutil.go`.

2. **`files/pptxutil: refine font import warnings and expose carried font count on import API`** — **Size: S.**
   **Difficulty: mechanical (well-specified warning copy, style-level tracking, and one additive response field).**
   Split `fontFate` into `fontStored`, `fontRestricted`, `fontTooLarge`, and `fontUnreadable`; format plain-words
   singular/plural messages naming the missing style when a typeface only partially failed (e.g. `"Lato Bold"`).
   Wire `Fonts int` onto `files.ImportPptxResult`, `files.ImportPptxJSON` (`json:"fonts"`), and regenerate swagger
   and `api_explorer_registry.g.dart`. Stacked on Ticket 1.
   Paths: `pkg/util/pptxutil/import_fonts.go`, `pkg/util/pptxutil/import_fonts_test.go`, `internal/files/office.go`,
   `internal/files/handlers_office.go`, `internal/files/routes.go`, `internal/files/pptx_import_test.go`,
   `docs/swagger/**`, `lib/generated/api_explorer_registry.g.dart`.

3. **`quark_slides: deduplicate DeckFont on decode and thread fontFamilies map through canvas, text layout, and charts`** — **Size: S.**
   **Difficulty: standard (additive package API threaded through text and chart layout).**
   Deduplicate `(family, bold, italic)` entries (first wins) in `Presentation.fromJson`. Add optional
   `Map<String, String> fontFamilies = const {}` to `SlideCanvas`, `SlideCanvas.readOnly`, `SlideTextLayout`, and
   `SlideChartPainter` so clean `TextRun.fontFamily` and theme font names resolve to scoped `FontLoader` names
   without mutating the model or adding I/O to `quark_slides`. Optionally include `fontFamilyFallback` per Owner
   call #6. Add unit and widget tests covering mapped runs, mapped theme fonts, chart labels, and unmapped fallbacks.
   Independent of Tickets 1–2 (can run in parallel).
   Paths: `packages/quark_slides/lib/src/model/presentation.dart`,
   `packages/quark_slides/lib/src/canvas/slide_canvas.dart`,
   `packages/quark_slides/lib/src/canvas/slide_text_layout.dart`,
   `packages/quark_slides/lib/src/canvas/slide_chart_painter.dart`,
   `packages/quark_slides/test/format/qslide_fonts_codec_test.dart`, `packages/quark_slides/test/canvas/**`.

4. **`frontend: scope DeckFontRegistry by content hash, add non-blocking load with 2s grace window, client memory cap, toolbar deck fonts, and fallback notice`** — **Size: M.**
   **Difficulty: standard (stateful font registry refactor, non-blocking controller loading, and toolbar/notice UI).**
   Refactor `DeckFontRegistry` (`lib/services/deck_font_registry.dart`) to download faces concurrently (max 4),
   compute `<family>#<12-hex-sha256>` across each family's sorted faces, deduplicate by content hash across decks
   and devices, enforce a 128 MiB session byte budget, and return `DeckFontLoadResult` with `fontFamilies`,
   `failedFamilies`, and `budgetExceeded`. Move font loading out of blocking `SlidesService.load` into
   `SlideEditorController.load` (and `SlidePresentController` for `.qslide`) with a 2-second grace window and live
   re-layout on late arrival. Pass `fontFamilies` to the editor canvas, slide thumbnails, and presenter. Append
   carried deck families to `SlideToolbarActions.fontFamilies` for that deck only, and show a dismissible inline
   notice when a carried font fails to load or hits the memory cap. Stacked on Ticket 3.
   Paths: `lib/services/deck_font_registry.dart`, `lib/services/slides_service.dart`,
   `lib/controllers/slide_editor_controller.dart`, `lib/controllers/slide_present_controller.dart`,
   `lib/widgets/slides/**`, `lib/pages/slide_editor_page.dart`, `lib/pages/slide_present_page.dart`,
   `test/services/deck_font_registry_test.dart`, `test/controllers/slide_editor_controller_test.dart`.

5. **`files/previews + frontend: serve read-only presentation viewer fonts via /previews/font`** — **Size: M.**
   **Difficulty: hard (preview-only license boundary, on-the-fly streaming/deobfuscation under decode semaphore, and viewer/presenter wiring).**
   Add `GET /api/v0/previews/font` in `internal/files/previews.go` (gated by read access, `iosemutil.Decode`,
   `previewDeadline`, `Cache-Control: no-store`, restricted to `ppt/fonts/` parts declared in `p:embeddedFontLst`)
   streaming plain deobfuscated/decompressed font bytes after license checks (including Preview & Print `0x0004`
   only if Owner call #2 approves Option B). Update `PreviewSlides` to emit `part:ppt/fonts/...` in
   `Presentation.fonts` so eligible fonts no longer inflate `X-Quark-Import-Warnings`. Wire
   `PreviewsService.fontBytes` into `PresentationViewerController` and `SlidePresentPage` (for `.pptx`/`.pptm`/`.ppsx`)
   using the content-hash-scoped `DeckFontRegistry` and `fontFamilies` map. Stacked on Tickets 1 and 4.
   Paths: `internal/files/previews.go`, `internal/files/preview_slides_test.go`,
   `internal/files/fileutil_preview_slides_test.go`, `docs/swagger/**`,
   `lib/generated/api_explorer_registry.g.dart`, `lib/services/previews_service.dart`,
   `lib/controllers/presentation_viewer_controller.dart`, `lib/pages/presentation_viewer_page.dart`,
   `lib/pages/slide_present_page.dart`, `lib/widgets/presentation_viewer/**`,
   `test/controllers/presentation_viewer_controller_test.dart`, `test/services/previews_service_test.dart`.

6. **`pptxutil/files: round-trip carried fonts on .pptx export as uncompressed EOT 2.2 .fntdata`** — **Size: M.**
   **Difficulty: hard (binary EOT 2.2 writer, sfnt name/OS2 reader, re-verification of fsType on export, and cross-suite compatibility).**
   Parse `"fonts"` in `walkQslide`, track families referenced by runs and theme, add `ExportQslideParams.OpenFont`
   (wired through `CanRead` in `ExportQslideToPptx`), re-verify `sfnt` structure and `fsType` before embedding,
   write uncompressed EOT 2.2 headers + stream raw font bytes into `ppt/fonts/fontN.fntdata`, emit
   `embedTrueTypeFonts="1"`, `<p:embeddedFontLst>`, presentation font rels, and `.fntdata` content type, and add
   `Fonts` / `MissingFonts` + deck-level `ExportWarning` on skipped fonts. Verify exported decks in PowerPoint,
   LibreOffice Impress, Keynote, and Google Slides (recording any quirks). Stacked on Ticket 1.
   Paths: `pkg/util/pptxutil/export_fonts.go`, `pkg/util/pptxutil/export_fonts_test.go`,
   `pkg/util/pptxutil/export.go`, `pkg/util/pptxutil/qslide.go`, `pkg/util/pptxutil/package.go`,
   `pkg/util/pptxutil/pptxutil.go`, `internal/files/office.go`, `internal/files/pptx_export_test.go`.

7. **`docs: update slides user journeys and architecture docs for complete embedded-font lifecycle`** — **Size: S.**
   **Difficulty: mechanical (updating journeys and architecture docs to reflect what Tickets 1–6 built).**
   Update `JN-SL-028` (import warnings, ODTTF support, toolbar deck fonts), `JN-SL-043` (read-only presentation
   viewer fonts), and `JN-SL-026` (export font round-tripping) in `docs/user-journeys/slides.md`, update the
   embedded-fonts section in `docs/architecture/read-only-documents.md`, and mark `docs/design/pptx-embedded-fonts.md`
   as Accepted/Implemented once Tickets 1–6 land.
   Paths: `docs/user-journeys/slides.md`, `docs/architecture/read-only-documents.md`,
   `docs/design/pptx-embedded-fonts.md`.

## Open questions for the owner

1. **Strict `fsType` multi-bit refusal vs. legacy `OS/2` v0–2 rule:** Should Quark tighten `embeddingAllowed` to
   strictly require `usage == 0 || usage == 0x0008` with zero reserved bits (refusing `0x000A` Restricted+Editable,
   **recommended**), or keep `origin/main`'s least-restrictive rule (`usage & 0x0008 != 0`) for `OS/2` v0–2 fonts
   and enforce mutual exclusivity only on `OS/2` v3+?
2. **Preview & Print (`0x0004`) fonts in the read-only presentation viewer (`/presentation/<path>`):** Should the
   read-only viewer use the same **Installable + Editable only** policy as import (**Option A, recommended
   default** for one simple rule), or also allow **Preview & Print (`0x0004`)** strictly in memory via
   `GET /api/v0/previews/font` with `Cache-Control: no-store`, never persisted to disk or exported (**Option B**,
   higher visual fidelity for commercial decks)?
3. **Server-side font sanitizer:** Is strict structural `sfnt` validation (bounded table directory, sorted
   non-overlapping table ranges, required table checks, `mtxutil` bounds, and Go fuzz targets) sufficient for
   household-imported `.pptx` files (**recommended**), or should Quark add a full OpenType sanitizer (new Go/cgo
   dependency) before fonts reach Skia/FreeType/CanvasKit?
4. **Per-face and compressed-MTX memory caps:** Confirm tightening `MaxFontBytes` from `32 MiB` to `16 MiB`
   alongside `MaxCompressedFontBytes = 8 MiB`, `MaxFontsBytes = 64 MiB`, and `MaxEmbeddedFaces = 32`
   (**recommended**, cutting worst-case MTX peak RAM from ~96 MiB to ≤ 40 MiB on small home hardware), or keep
   `MaxFontBytes = 32 MiB` and add only the compressed/deck caps?
5. **Round-trip `.pptx` export scope:** Confirm re-embedding only families actually referenced by slides or the
   deck theme as uncompressed EOT 2.2 `.fntdata` (**recommended**), vs. re-embedding every entry in
   `Presentation.fonts`, vs. deferring export font embedding altogether.
6. **Web CanvasKit offline fallback for subsetted fonts:** When a user edits text set in a subsetted embedded font
   on Web without internet access, should `SlideTextLayout` include `fontFamilyFallback: const ['Geist']` (already
   bundled in `quark_widgets`) so Latin characters never depend on CanvasKit fetching remote fallback fonts, or
   leave `fontFamilyFallback` unset and rely on platform defaults?
