# Hyphenation for justified text

<!-- cspell:ignore epubutil fb2util mobiutil txtbookutil docreadutil hyphenatorx hyphenator Hyphenator Liang Plass dauhashei novelplotter Skwasm CanvasKit Minikin Kuiken Dominik Wujastyk Toal Deutschsprachige Trennmustermannschaft Flipo Gaulle Reutenauer Bezos CervanTeX Beccari Rezende Almeida Araujo Benevides Tutelaers Lebedev Kolodziejska Jackowski Rycko Rynning Kleveland Selberg Hufthammer Bokmål Kauko Saarinen Maksym Polyakov Pavel Sevecek Bence MacKay leftmin rightmin ushyphmax hyph dbebawy renderSoftHyphens setRenderSoftHyphens Moby Cortex reflowable noteref OpenDyslexic Newsreader Literata Hyperlegible usersettingsutil omitempty derstanding -->

**Status: Proposed, not yet built** (#4858, part of #4821 under #4817). The owner delegated the tool choice ("if
there's existing tools to do this that's great"). This document sets out the hyphenation engine options and tradeoffs,
records Flutter 3.50's real soft-hyphen support across native and web renderers, audits `hyph-utf8` pattern
dictionary licenses and sizes per language, explains language detection from book metadata, evaluates performance on
a long chapter, designs the exact interaction with justified text, page splits, selection, search, and locators,
specifies the plain-language off switch in the Aa panel, and lists numbered follow-up build tickets. No app code is
changed in this pull request.

## The decision in short

A reader who picks **Justified** alignment and large print on a phone should see an even, book-like page instead of
wide white "rivers" between words — without waiting on chapter loads, without breaking highlights or search, without
shipping 13 MB of unaudited dictionaries, and with one plain-language switch to turn it off.

1. **Engine — Option A: an in-repo pure-Dart Liang hyphenator (`packages/quark_hyphenation`).** Neither `hyphenator`
   (abandoned, pre-null-safety), `hyphenatorx` (its declared GitHub repository returns HTTP 404, its `pubspec.yaml`
   unconditionally bundles ~13.3 MB of uncompressed JSON across 71 languages plus a test font, and its single
   BSD-3-Clause `LICENSE` omits upstream TeX copyright notices while bundling GPL and MPL patterns), nor
   `auto_hyphenating_text` (a plain-`Text` widget replacement incompatible with `BookChapterPaginator` and pinning a
   newer `material_ui`) fits Quark's MIT-0 license, SBOM, bundle budget, and custom paginator. The Knuth–Liang
   algorithm is ~150–200 lines of pure Dart with zero native or third-party runtime dependencies.
2. **Rendering — Unicode soft hyphens (`U+00AD`) inserted at layout and paint time, never mutating canonical chapter
   blocks.** Flutter has no automatic language-aware hyphenation (`TextStyle` / `ParagraphStyle` has no `Hyphens.auto`),
   but Flutter 3.50 (`pubspec.yaml` pins `3.50.4`) ships native `Hyphens.manual` (default) on Android, iOS, and Linux,
   drawing a visible `-` at `U+00AD` line breaks while keeping `U+00AD` invisible mid-line. **Critical web finding:**
   Flutter 3.50.0's web renderers (`CanvasKit` and `Skwasm`) still ignore `Hyphens.manual` and break at `U+00AD`
   without drawing a `-` glyph until upstream Flutter PRs `#193850` and `#194339` land in Quark's pinned SDK. Ticket 1
   verifies both native and web on `3.50.4`; automatic soft-hyphen insertion stays gated off on web until web renders
   the hyphen glyph cleanly.
3. **Curated, license-audited `hyph-utf8` dictionaries loaded lazily as plain UTF-8 assets.** Every bundled pattern
   file is inspected individually from `hyphenation/tex-hyphen` (`hyph-utf8`) with its upstream copyright notice
   preserved. Phase 1 ships English (`en-us` + `en-gb`: 86.5 KiB raw, ~27 KiB compressed in APK/IPA/web transfer) or
   a 13-language permissive-only Tier 1 bundle (all MIT, BSD-3-Clause, or GNU All-Permissive: ~760 KiB raw, ~200 KiB
   compressed — roughly 65× smaller than `hyphenatorx`). GPL-only patterns (`cs`) stay excluded; LPPL data files
   (`ru`, `sv`, `tr`) are flagged for owner sign-off.
4. **Language comes from the book's metadata (`metadata.language`), never guessed.** `GET /api/v0/books/manifest`
   already returns `metadata.language` for EPUB, Kindle (MOBI/AZW3), and FictionBook (FB2). Missing, `"und"`,
   unsupported, or non-hyphenating languages (CJK, Arabic, Hebrew, Thai, plain `.txt`) silently skip automatic
   hyphenation so Quark never inserts wrong English breaks into another language.
5. **Canonical blocks, locators, selection, search, copy, and Read Aloud stay 100% invariant — and publisher `&shy;`
   is honored.** Extending the existing offset-mapping pattern in `BookChapterPaginator._measureRuns` (`smallCaps`)
   and `BookSelectableSlice` (`WidgetSpan` links/indent) maps rendered `TextPainter` indices back to canonical UTF-16
   `BookLocator` offsets, adds a non-selectable `BookPageSlice.trailingHyphen` when a page breaks mid-word, and fixes
   three small gaps where publisher-authored `U+00AD` currently disrupts server search, word-tap selection, and
   excerpts.
6. **One plain-language off switch in the Aa panel, on by default for justified text.** **`Hyphenate words`**
   (*"Split long words at the end of a line"*) sits in `QuarkReaderLayoutSection` directly under **Alignment**, active
   when **Justified** is chosen (default `true` in `ReaderSettings`, optional field in saved `ReaderStyle`s), keeping
   `BookTextAlign.left` as the initial reader default unless the owner chooses to switch it.

## Context: what already exists on `origin/main`

Almost every surrounding piece of the reader — metadata language extraction, incremental line-metric pagination,
offset-mapped selection and highlights, and the Aa panel's Layout section — is already built on `origin/main`:

| Area | Already on `origin/main` | Where it lives |
| --- | --- | --- |
| Flutter SDK `Hyphens` API | `pubspec.yaml` pins Flutter `3.50.4` (`sdk: ^3.11.0`). Flutter 3.50's `dart:ui` exposes `Hyphens.manual` (default, renders `-` at `U+00AD` line breaks on native SkParagraph) and `Hyphens.hidden`, with **no** `Hyphens.auto`. In Flutter 3.50.0, both `canvaskit/text.dart` and `skwasm_impl/paragraph.dart` carry `TODO(dbebawy)` and do not yet render the hyphen glyph on web | `pubspec.yaml:6-7`, Flutter SDK `sky_engine/lib/ui/text.dart`, `painting/text_painter.dart` |
| Book layout & pagination (#4834, #4844) | `BookChapterPaginator` measures blocks with `TextPainter`, cuts lines in 4-page / 6 ms chunks (`paginateChunk`), already maintains a `painterToSource` offset map for `smallCaps`, and caches up to 16 chapters keyed by `BookPageLayoutKey`. `BookPageColumn` draws paged `BookPageSlice`s; `BookChapterSliver` draws scrolling mode; both render runs through `DocumentRunText` | `packages/quark_widgets/lib/src/books/quark_book_view/book_chapter_paginator.dart:138,591`, `book_page.dart:17,156`, `book_page_column.dart:140`, `book_chapter_sliver.dart:102`, `document_view/quark_document_view/document_run_text.dart:14` |
| Selection, highlights, copy & anchoring (#4866, #4870) | `BookSelectableSlice` maps `RenderParagraph` indices <-> canonical UTF-16 `BookLocator` offsets (`_paragraphIndexToBlockOffset`, `_blockOffsetToParagraphIndex`) and paints saved highlights + search `highlightedRange` via `BookSliceHighlightPainter`. `extractBookSelectionText` copies directly from canonical `block.runs`; `bookWordRangeAt` snaps long-press taps to word boundaries; `resolveHighlightAnchor` re-anchors excerpts on replaced files | `packages/quark_widgets/lib/src/books/quark_book_view/book_selectable_slice.dart:25,260,280`, `book_selection_text.dart:36,80,93`, `lib/utils/book_annotation_anchoring.dart:117,206` |
| Full-book search (#4874) | `GET /api/v0/books/search` streams chapters through `docreadutil` and folds text in `folder.foldRune` (lowercase, NFD accent strip, curly quotes, whitespace collapse), emitting rune offsets converted to UTF-16 by `BookSearchHit.utf16OffsetForRune`. Currently does **not** strip publisher `U+00AD` | `internal/books/search.go:502`, `lib/controllers/book_reader_controller.dart:1062` |
| Book language metadata (#4836, #4839, #4907, #4908) | EPUB reads first `<dc:language>` (`opf.go:148`), Kindle reads EXTH 524 or header `localeTag` (`mobiutil.go:523,613`), FB2 reads `<lang>` (`parse.go:239`), TXT has none. `GET /api/v0/books/manifest` **already emits** `metadata.language`; `BookManifest.fromJson` does not parse it yet | `pkg/util/epubutil/opf.go:148`, `pkg/util/mobiutil/mobiutil.go:523,613`, `pkg/util/fb2util/parse.go:239`, `internal/books/reader.go:604,690`, `lib/models/book_manifest.dart:45` |
| XHTML & CSS pipeline (#4837) | `docreadutil/xhtml.go:575` (`collapse`) folds only ASCII HTML space bytes, so `&shy;` / `U+00AD` already survives intact in `Run.Text`. `xhtml_css.go:258` drops `hyphens`, `-epub-hyphens`, `-webkit-hyphens`, and `adobe-hyphenate` alongside publisher fonts and sizes | `pkg/util/docreadutil/xhtml.go:516,575`, `pkg/util/docreadutil/xhtml_css.go:258` |
| Aa panel, alignment & saved styles (#4853, #4856, #4863) | `ReaderConfig.defaultTextAlign` is `BookTextAlign.left` with an explicit comment: *"left stays default until hyphenation exists (#4858)"*. `QuarkReaderLayoutSection` hosts **Alignment** (`Left` / `Justified`). `ReaderSettings` persists locally; `ReaderStyle` syncs saved styles via `usersettingsutil.ReaderStyle` | `lib/utils/reader_config.dart:103`, `lib/models/reader_settings.dart:288,563`, `lib/models/reader_style.dart:23`, `packages/quark_widgets/lib/src/books/quark_reader_layout_section.dart:210`, `pkg/util/usersettingsutil/reader_styles.go:15` |

## Decision 1: hyphenation engine (Options A, B, and C)

Issue #4858 asks for a recommendation among our own pure-Dart Liang hyphenator (Option A), an existing pub.dev
package (Option B), and no hyphenation (Option C).

### Comparing the real options

| Criterion | Option A: In-repo `packages/quark_hyphenation` (pure-Dart Liang + audited `hyph-utf8` assets) **(recommended)** | Option B1: `hyphenatorx` (`1.5.11`, publisher `novelplotter.com`) | Option B2: `hyphenator` (`0.0.3`, publisher `dauhashei.dev`) | Option B3: `auto_hyphenating_text` (`0.3.3`) + `hyphenator_impure` (`0.1.4`) | Option C: No hyphenation (note in Aa panel) |
| --- | --- | --- | --- | --- | --- |
| **Maintenance & Dart 3** | Owned in Quark's Dart workspace (`sdk: ^3.11.0`), zero third-party runtime dependencies | Listed on pub.dev (`sdk: >=3.0.0`), **but declared GitHub repo (`github.com/xErik/hyphenatorx`) returns HTTP 404** (no public upstream tracker or source audit trail) | Last published ~6 years ago; **pre-null-safety, incompatible with Dart 3** | Active (`github.com/impure/auto_hyphenating_text`), Dart 3, **but pins `material_ui: ^1.14.0`** vs Quark's `^1.2.0` | N/A |
| **License & pattern provenance** | **100% audited.** Every bundled `hyph-utf8` file is checked per language with its upstream copyright notice preserved; GPL-only patterns excluded | **Fails audit.** Declares BSD-3-Clause (`Copyright 2019 Nikita Dauhashei`) only, drops upstream TeX copyright headers, and bundles GPL (`cs`), MPL/GPL (`hu`), and LPPL (`ru`, `sv`, `tr`) patterns together | Same unattributed TeX pattern bundling; unusable on Dart 3 anyway | `hyphenator_impure` is a null-safe fork of `hyphenator` (BSD-3-Clause) with the same unaudited TeX pattern provenance | Zero license cost |
| **App bundle size** | **~27 KiB** compressed (English `en-us` + `en-gb`) or **~200 KiB** compressed (13 permissive Tier 1 languages), loaded lazily one language at a time | **`pubspec.yaml` declares `assets: - assets/`** — unconditionally ships **~13.3 MB** of uncompressed JSON for all 71 languages in every APK/IPA/web build, plus a bundled `test/Roboto-Regular.ttf` font | Unusable | Pulls bundled language assets and widget layer | 0 B |
| **Fit with `QuarkBookView`** | Plugs directly into `BookChapterPaginator._measureRuns`, `DocumentRunText`, and `BookSelectableSlice` without mutating canonical `QuarkDocumentBlock` runs | Engine API (`hyphenateWord`) could be wrapped, though its bundled widget (`TextHyphenated`) cannot replace `DocumentRunText` | N/A | Widget-level replacement for plain `Text(String)` — cannot drive `BookChapterPaginator`, multi-run styled spans, `WidgetSpan` links, small caps, or `BookSelectableSlice` | Leaves justified text with wide rivers on phones |
| **Reading quality on phones** | Eliminates white-space rivers on justified large-print pages across Android, iOS, Linux (and Web once SDK lands) | Same Liang breaks, at unacceptable bundle and license cost | N/A | Plain-text only; breaks Quark's paginator architecture | Poor justified typography at 20–54 px on 360–412 px phone screens |

### Why Option A wins

- **Why not Option B (`hyphenator`, `hyphenatorx`, `auto_hyphenating_text`):**
  Every existing pub.dev option fails at least two hard requirements: `hyphenator` does not even compile under Dart 3;
  `hyphenatorx` has a dead upstream GitHub URL (`404`), bloats every build by **13.3 MB** via `assets: - assets/`,
  and redistributes mixed-license TeX patterns (including GPL Czech and MPL/GPL Hungarian) under a single BSD-3-Clause
  file without preserving upstream notices; and `auto_hyphenating_text` is a single-string widget replacement with a
  `material_ui` version mismatch.
- **Why not OS-native platform channels (Android `Minikin` / iOS `CFStringGetHyphenationLocationBeforeIndex`):**
  OS hyphenation APIs do not exist uniformly on Linux or Flutter Web (forcing a Dart implementation anyway), require
  platform-channel round trips per word or chapter, and produce different break points on Android vs iOS vs Linux.
- **Why not Option C (no hyphenation):**
  Quark's target audience includes older readers using 24–54 px text on phones (#4817, #4821). Without hyphenation,
  **Justified** alignment at 24–38 px on a 375 px screen stretches 2–4 words across a full line into distracting
  rivers — making a standard button in the Aa panel look broken compared to Kindle, Apple Books, Kobo, and KOReader.
- **Why Option A is small and safe:**
  Frank Liang's 1983 TeX hyphenation algorithm is one of the simplest, most stable algorithms in typesetting: a
  lowercase word wrapped in dots (`.example.`) is scanned against a compact prefix trie of numeric patterns (e.g.,
  `1ex`, `m2p`), taking the maximum digit at each inter-letter position and permitting breaks at odd numbers subject
  to `leftmin` and `rightmin` plus an exception table. The entire pure-Dart engine is **~150–200 lines of code** with
  zero external runtime dependencies, lives cleanly as a workspace member in `packages/quark_hyphenation` (matching
  `packages/quark_formula`), works identically on Android, iOS, Linux, and Web, and is trivial to unit-test against
  TeX golden word lists.

## Decision 2: how hyphenation renders in Flutter (and the Web caveat)

### What Flutter 3.50 actually supports

Flutter's `TextStyle` and `ParagraphStyle` still have **no automatic language-aware hyphenation** on any platform
(`Hyphens` has only two values: `Hyphens.manual` and `Hyphens.hidden` — there is no `Hyphens.auto`).

However, Flutter 3.50 (Quark pins `3.50.4`) **did** finally resolve the long-standing native soft-hyphen bug
(`flutter/flutter#18443`):

- **Android, iOS, Linux (native SkParagraph):** `TextPainter`, `Text.rich`, and `RenderParagraph` default to
  `Hyphens.manual`, which wires `SkParagraph::setRenderSoftHyphens(true)`. When a string contains `U+00AD` (soft
  hyphen), SkParagraph keeps it invisible mid-line, treats it as a legal line-break opportunity, and **renders a
  visible hyphen glyph (`-`)** at the end of the line when it breaks there.
- **Flutter Web (`CanvasKit` and `Skwasm`) — verified gap in Flutter 3.50.0:**
  Inspecting the Flutter 3.50.0 web SDK directly confirms that both
  `flutter_web_sdk/lib/_engine/engine/canvaskit/text.dart:78-81` and
  `flutter_web_sdk/lib/_engine/engine/skwasm/skwasm_impl/paragraph.dart:853-856` still carry:
  `TODO(dbebawy): hyphens is accepted and stored but not honored here yet. Neither Hyphens.manual nor Hyphens.hidden takes effect ... until a renderSoftHyphens setter is exposed`.
  On Flutter Web without that binding, `U+00AD` **still breaks the line, but draws no `-` glyph**, leaving words split
  in half (`un` / `derstanding`)! Upstream Flutter PRs `#193850` (Skwasm) and `#194339` (CanvasKit) add web parity
  on newer Flutter builds.
- **Native edge case to verify (`flutter/flutter#194582`):**
  Early SkParagraph soft-hyphen builds had an edge case where the width of the synthesized `-` glyph was not always
  accounted for cleanly against `maxWidth`, occasionally letting a hyphenated line nudge slightly past the right edge
  or interact oddly with `TextAlign.justify` and `getBoxesForSelection`.

### Rendering strategy: layout-time `U+00AD`, gated on Web until SDK parity

| Approach | How it works | Verdict |
| --- | --- | --- |
| **Layout-time `U+00AD` insertion (memoized) + `Hyphens.manual`** *(recommended)* | Keep canonical `QuarkDocumentBlock` runs untouched. At layout (`BookChapterPaginator._measureRuns`) and paint (`DocumentRunText`), transform eligible prose runs by inserting `U+00AD` at Liang break points via a cached `BookHyphenator`. On Flutter Web, gate automatic insertion off if `3.50.4` lacks web soft-hyphen rendering (re-enable in Ticket 6 once the Flutter pin includes `#193850`/`#194339`) | **Chosen.** Works in both paged and scrolling modes, preserves native shaping/kerning/ligatures/justification, keeps canonical locators/selection/copy exact, and avoids throwing away a custom Dart line breaker once Flutter Web ships parity |
| **Mutate `QuarkDocumentBlock` runs at chapter load time** | Insert `U+00AD` directly into `QuarkDocumentRun.text` when NDJSON arrives | **Rejected.** Corrupts `BookLocator.offset`, breaks saved highlights and server search hit offsets, pollutes clipboard copy and highlight excerpts with invisible `U+00AD`, breaks `bookWordRangeAt`, and leaks soft hyphens into Read Aloud |
| **Custom Dart line breaker inserting literal `'-'`** | Measure word fragments manually in `BookChapterPaginator` and splice literal `'-'` characters into line strings | **Rejected.** Doubles or triples `TextPainter.layout()` calls per paragraph, does not work in `BookScrollView`, fights `TextAlign.justify` and mixed-style `QuarkDocumentRun`s (`italic`, `bold`, `smallCaps`, `WidgetSpan` links), and becomes dead code as soon as Flutter Web finishes `#193850`/`#194339` |

**Why Ticket 1 runs first:** Before writing production integration code, Ticket 1 runs a small Flutter verification
harness on `3.50.4` (native Android/Linux + Web CanvasKit/Skwasm) checking: (1) whether `3.50.4` already includes
web soft-hyphen rendering or still needs the web gate, (2) whether `TextAlign.justify` + `U+00AD` triggers any
right-margin overflow (`#194582`) or stray end-of-paragraph hyphens, and (3) exact `getLineBoundary` and
`getBoxesForSelection` behavior around broken `U+00AD` positions.

## Decision 3: pattern dictionaries, licenses, and size per language

### Source and license audit (`hyphenation/tex-hyphen` / `hyph-utf8`)

All TeX hyphenation patterns are curated upstream in the TeX Users Group repository
[`hyphenation/tex-hyphen`](https://github.com/hyphenation/tex-hyphen) (`hyph-utf8`). While the repository's
infrastructure defaults to MIT, **each individual `hyph-<lang>.tex` file carries its own author copyright and
license** — and several European languages are GPL or MPL/GPL. Because Quark is licensed under **MIT-0** (`LICENSE`)
and ships a generated SBOM (`assets/sbom_flutter.json`), every language file must be audited individually before
bundling.

The table below reports exact uncompressed byte sizes verified from `hyph-utf8/tex/generic/hyph-utf8/patterns/txt/`
(`.pat.txt` + `.hyp.txt` when present), estimated compressed contribution inside an APK/IPA/AppImage/gzipped web
transfer (~25–33% of raw ASCII/UTF-8 text), standard TeX `leftmin`/`rightmin`, and the exact upstream license header
verified from each `hyph-<lang>.tex` file:

#### Tier 1 — Permissive-only bundle (MIT / BSD-3-Clause / GNU All-Permissive)

| BCP-47 tag | Language | Raw `.pat.txt` (+ `.hyp.txt`) | Est. compressed | `leftmin`/`rightmin` | Verified upstream license & copyright |
| --- | --- | --- | --- | --- | --- |
| `en-us` | English (US) | 31.5 KiB (+ 0.2 KiB) | ~10 KiB | 2 / 3 | GNU All-Permissive notice (Gerard D.C. Kuiken / Liang) |
| `en-gb` | English (UK) | 54.8 KiB (+ 0.1 KiB) | ~17 KiB | 2 / 3 | **MIT** (Dominik Wujastyk, Graham Toal) |
| `de-1996` | German (1996 reform) | 271.7 KiB | ~80 KiB | 2 / 2 | **MIT** (Deutschsprachige Trennmustermannschaft) |
| `fr` | French | 9.7 KiB | ~3 KiB | 2 / 2 | **MIT** (Daniel Flipo, Bernard Gaulle, Arthur Reutenauer) |
| `es` | Spanish | 40.0 KiB | ~12 KiB | 2 / 2 | **MIT / X11** (Javier Bezos, CervanTeX) |
| `it` | Italian | 1.8 KiB | ~1 KiB | 2 / 2 | **MIT** / LPPL dual (Claudio Beccari) |
| `pt` | Portuguese | 2.1 KiB (+ 20 B) | ~1 KiB | 2 / 3 | **BSD-3-Clause** (Rezende, Almeida, Araujo, Benevides) |
| `nl` | Dutch | 83.1 KiB (+ 0.7 KiB) | ~25 KiB | 2 / 2 | **MIT** (Piet Tutelaers) |
| `pl` | Polish | 30.3 KiB (+ 0.2 KiB) | ~9 KiB | 2 / 2 | **MIT** / LPPL dual (Kolodziejska, Jackowski, Rycko) |
| `da` | Danish | 6.2 KiB | ~2 KiB | 2 / 2 | **MIT** / LPPL dual (Frank Jensen) |
| `nb` | Norwegian Bokmål | 192.7 KiB (+ 17 B) | ~55 KiB | 2 / 2 | GNU All-Permissive notice (Kleveland, Selberg, Hufthammer) |
| `fi` | Finnish | 1.5 KiB | ~1 KiB | 2 / 2 | Permissive free-distribution notice (Kauko Saarinen) |
| `uk` | Ukrainian | 43.7 KiB | ~14 KiB | 2 / 2 | **MIT** / LPPL dual (Maksym Polyakov) |
| **Total (English only)** | `en-us` + `en-gb` | **86.5 KiB** | **~27 KiB** | — | 100% permissive |
| **Total (All 13 Tier 1)** | 13 languages | **~760 KiB** | **~230 KiB** | — | 100% permissive (vs `hyphenatorx`'s 13.3 MB) |

#### Tier 2 — LPPL-only data files (optional, requires owner sign-off)

| BCP-47 tag | Language | Raw `.pat.txt` (+ `.hyp.txt`) | Est. compressed | `leftmin`/`rightmin` | Verified upstream license |
| --- | --- | --- | --- | --- | --- |
| `ru` | Russian | 63.3 KiB (+ 3.2 KiB) | ~20 KiB | 2 / 2 | **LPPL** (Alexander I. Lebedev) |
| `sv` | Swedish | 29.4 KiB | ~9 KiB | 2 / 2 | **LPPL** (Jan Michael Rynning) |
| `tr` | Turkish | 2.8 KiB | ~1 KiB | 2 / 2 | **LPPL** (Pierre A. MacKay, TUG) |

LPPL (LaTeX Project Public License) is **not** copyleft on the surrounding application: bundling unmodified pattern
data files under their original filenames with preserved copyright notices is compatible with an MIT-0 app. Still,
because LPPL is a distinct license family from MIT/BSD, adding Tier 2 is flagged as an explicit owner choice below.

#### Excluded — Copyleft patterns (do not bundle)

| BCP-47 tag | Language | Raw size | Verified upstream license | Reason excluded |
| --- | --- | --- | --- | --- |
| `cs` | Czech | 21.7 KiB | **GPL** (Pavel Sevecek) | Strong copyleft; incompatible with bundling inside an MIT-0 / App Store binary without GPL obligations |
| `hu` | Hungarian | 528.1 KiB | **MPL-1.1 / GPL-2.0 / LGPL-2.1** (Bence Nagy) | Weak copyleft (MPL/LGPL) and very large (528 KiB raw) |

### Storage format and attribution

- **Store as plain UTF-8 Flutter assets** inside `packages/quark_hyphenation/assets/patterns/<tag>.pat.txt` (and
  optional `<tag>.hyp.txt`), loaded lazily on demand via `rootBundle.loadString`. Android APK/AAB (ZIP), iOS IPA
  (ZIP), Linux AppImage (SquashFS), and HTTP/Brotli web responses already compress plain UTF-8 assets automatically —
  avoiding `dart:io` gzip incompatibilities on Web and keeping assets human-auditable in git.
- **Preserve every upstream copyright notice** in `packages/quark_hyphenation/LICENSES.md` (one section per bundled
  language copied verbatim from its `hyph-<lang>.tex` header) and surface it through Quark's Flutter license / SBOM
  pipeline (`make generate/frontend/sbom`).

## Decision 4: language detection from book metadata and fallback rules

### Where the book's language comes from

Quark's server **already extracts and sends** `metadata.language` in `GET /api/v0/books/manifest`
(`internal/books/reader.go:604,690`) across every structured format:

| Book format | Server extractor | What it produces |
| --- | --- | --- |
| **EPUB** (`.epub`) | `pkg/util/epubutil/opf.go:148` | First `<dc:language>` element (BCP-47 tag such as `en`, `en-US`, `en-GB`, `de`, `fr-CA`), clipped to `MaxLanguageBytes` (64 B) |
| **Kindle** (`.mobi`, `.azw3`, `.azw`) | `pkg/util/mobiutil/mobiutil.go:523,613` | EXTH record 524 (`Language`), falling back to the MOBI header's `localeTag` map (e.g. `en-US`, `fr`, `de`) |
| **FictionBook** (`.fb2`, `.fb2.zip`, `.fbz`) | `pkg/util/fb2util/parse.go:239` | `<title-info><lang>` (e.g. `en`, `ru`) |
| **Plain text** (`.txt`) | `pkg/util/txtbookutil/` | Empty string `""` (plain text files carry no language header) |

On the client, `BookManifest` (`lib/models/book_manifest.dart:45`) only needs a `final String language;` field parsed
from `metadata['language']` (the exact same 2-line addition `docs/design/read-aloud.md` also needs).

### BCP-47 normalization and fallback chain

Given `manifest.language`, `HyphenationLanguage.resolve(String tag, {Locale? deviceLocale})` applies a strict,
deterministic chain:

1. **Normalize:** Trim whitespace, lowercase, replace `_` with `-`, split into BCP-47 subtags (`language`, optional
   4-letter `script`, optional 2-letter/3-digit `region`). Drop script subtags when matching Latin/Cyrillic tags
   (e.g., `en-Latn-GB` -> `en-gb`).
2. **Exact `language-region` match:**
   - `en-gb`, `en-au`, `en-nz`, `en-ie`, `en-za` -> `en-gb`
   - `en-us`, `en-ca` -> `en-us`
   - `de-de`, `de-at`, `de-ch`, `de-1996`, `de-1901` -> `de-1996`
   - `pt-br`, `pt-pt` -> `pt`
   - `nb`, `no`, `nb-no` -> `nb`
3. **Bare primary language match:**
   - `en` -> `en-gb` if `deviceLocale.countryCode` is in `{GB, AU, NZ, IE, ZA}`, otherwise `en-us`.
   - `de` -> `de-1996`, `fr` -> `fr`, `es` -> `es`, `it` -> `it`, `pt` -> `pt`, `nl` -> `nl`, `pl` -> `pl`,
     `da` -> `da`, `fi` -> `fi`, `uk` -> `uk` (and `ru`/`sv`/`tr` if Tier 2 is approved).
4. **Missing, `"und"`, `"mul"`, or unsupported language -> return `null` (no auto-hyphenation):**
   - **Never guess English when metadata is blank or unknown.** Inserting English hyphenation patterns into an
     untagged French, Polish, or Japanese `.txt`/EPUB produces visibly broken syllable splits.
   - Scripts that do not hyphenate with Latin dashes — Chinese (`zh`), Japanese (`ja`), Korean (`ko`), Thai (`th`),
     Arabic (`ar`), Hebrew (`he`) — resolve to `null` and lay out untouched.
   - Publisher-authored `&shy;` (`U+00AD`) inside the book text is **still honored** even when `resolve(...)` returns
     `null`.
5. **Inline `xml:lang` / `lang` attributes:** `docreadutil/xhtml.go:167` does not currently read `lang` or `xml:lang`
   into the NDJSON block stream. Book-level `metadata.language` handles >99% of books cleanly (matching Kindle and
   Kobo); per-run language overrides can be added later only if multilingual books prove to need them.

## Decision 5: EPUB `hyphens` CSS and publisher soft hyphens (`&shy;`)

### Publisher-authored soft hyphens (`&shy;` / `U+00AD`) — always honored

Issue #4858 asks explicitly whether soft hyphens the publisher already placed in the book are honored. **Yes:**

1. `golang.org/x/net/html` decodes `&shy;`, `&#173;`, and `&#xAD;` to UTF-8 `U+00AD`, and
   `docreadutil/xhtml.go:575` (`collapse`) preserves `U+00AD` intact in `Run.Text`.
2. When the Liang hyphenator processes a word that **already contains `U+00AD`**, it leaves that word untouched
   (respecting the publisher's explicit break points rather than stacking extra ones on top).
3. **Three small publisher-`&shy;` bugs found in this audit (fixed in Ticket 3):**
   - **Server search (`internal/books/search.go:502`):** `folder.foldRune` does not currently skip `U+00AD`, so
     searching `"encyclopedia"` misses a publisher-hyphenated `en&shy;cy&shy;clo&shy;pe&shy;dia`. Skipping `U+00AD`
     inside `foldRune` (without advancing `f.text`, while keeping `f.orig` mapping every matched rune back to the
     original block index) fixes search hits and highlight spans cleanly.
   - **Word-tap selection (`book_selection_text.dart:80`):** `_isInternalJoiner` accepts `'`, `\u2019`, and `-`, but
     not `U+00AD`. Adding `U+00AD` ensures long-pressing a publisher-hyphenated word selects the whole word instead
     of one syllable.
   - **Clipboard copy and highlight re-anchoring (`book_selection_text.dart:36`, `book_annotation_anchoring.dart:206`):**
     Strip `U+00AD` when copying selected text to the clipboard and inside `_excerptMatches` normalization so copied
     passages paste cleanly into notes/messages and re-anchor even if a revised edition adds or removes `&shy;`.

### EPUB CSS `hyphens` (`hyphens`, `-epub-hyphens`, `-webkit-hyphens`, `adobe-hyphenate`)

Today `pkg/util/docreadutil/xhtml_css.go:258` ignores all `hyphens` CSS declarations, just as it ignores publisher
`font-family`, `font-size`, `line-height`, and `text-align: justify` so the reader's Aa panel wins.

- **What Quark already refuses to auto-hyphenate regardless of CSS:**
  - All headings (`QuarkDocumentHeading`, `h1`–`h6`)
  - Centered and right-aligned blocks (`QuarkDocumentAlignment.center`, `QuarkDocumentAlignment.right`)
  - Inline code and preformatted blocks (`run.code`, `<code>`, `<pre>`)
  - Links/URLs, email addresses, file paths, words containing digits, and ALL-CAPS acronyms (`NASA`, `HTML`)
  - Table cells (`QuarkDocumentTable`) — kept unhyphenated in v1 because narrow table columns already scroll
    horizontally inside `DocumentTableView`
- **What about `p.poetry { hyphens: none }` or `body { hyphens: none }`?**
  - **Option C1 — Defer CSS `hyphens: none` in v1 (recommended):** Keep `docreadutil`'s block schema (`StreamVersion
    = 1`) untouched in v1. Many real-world EPUBs (especially older Calibre or InDesign exports) put
    `body { -webkit-hyphens: none; hyphens: none; }` globally to work around buggy older e-readers; honoring
    body-level `hyphens: none` would silently disable hyphenation on books where the reader explicitly turned it on.
    Quark's automatic exclusions (headings, centered/right-aligned blocks, code, short words) already cover 95%+ of
    legitimate `hyphens: none` uses.
  - **Option C2 — Preserve non-body `hyphens: none` as `Block.NoHyphen`:** Extend `xhtml_css.go` to parse `hyphens`,
    `-epub-hyphens`, `-webkit-hyphens`, and `adobe-hyphenate` (`none` vs `auto`/`manual`), ignoring rules on `html`
    or `body`, and emit an optional `noHyphen: true` boolean on `Block`. This is strictly backward-compatible if real
    poetry/epigraph EPUBs ever prove to need it later, without complicating v1.

## Decision 6: performance on a long chapter

As in `docs/design/book-reader.md`, this docs-only PR reasons from the shipped codebase and real `moby-dick.epub`
dimensions (`datalinks/example/data/files/books/moby-dick.epub` `spine[3]`, `2701-h-2.htm.xhtml`: **254 blocks,
138,470 characters, 24,084 words**, roughly **4,500–5,000 unique words**, of which ~2,000–2,500 are >= 5 letters);
real device and web timings will be measured in Ticket 1 before merging the integration.

### Budget on a low-end Android phone (Cortex-A53/A55, 2–3 GiB RAM, 16.6 ms frame budget)

| Phase | Expected cost (reasoned) | Memory footprint | How it stays off the UI stutter path |
| --- | --- | --- | --- |
| **Load pattern asset + build Liang trie** (once per language per session) | `en-us` (31.5 KiB, ~4,450 patterns): **~3–8 ms**. `de-1996` (271.7 KiB, ~31,000 patterns): **~15–40 ms** | `en-us`: **~0.4 MiB**; `de-1996`: **~2.5–3.5 MiB** (compact flat `Uint32List`/array trie). Registry caps at **3 languages** in LRU | Loaded asynchronously via `rootBundle.loadString`; on native platforms, dictionaries > 64 KiB (like `de-1996` or `nb`) can build their trie via `compute(...)` off the UI thread. Book opens immediately and re-paginates seamlessly if the dictionary finishes after frame 1 (in practice it finishes during the manifest/chapter network fetch) |
| **Hyphenate `moby-dick.epub` `spine[3]`** (254 blocks, 24,084 words, ~4,800 unique words) | First chapter in a session: **~5–15 ms total** (~1–3 µs per unique word >= 5 letters in Dart AOT, O(1) map lookup for repeats). Later chapters in the same book: **~2–5 ms total** (warm word cache) | Per-language bounded word cache (**8,192 words**, LRU/FIFO reset): **~300–500 KiB** | **Never runs across the whole chapter at once.** Hyphenation runs per block lazily inside `BookChapterPaginator._measureRuns` as `paginateChunk` cuts 4 pages / 6 ms per frame -> **< 0.3 ms added per frame**. In `BookScrollView`, `SliverList.builder` only hyphenates blocks as they scroll onto screen |
| **`TextPainter.layout()` overhead from `U+00AD`** | Slight increase (~5–15%) in SkParagraph line-break checks for justified paragraphs; still fits inside `paginateChunk`'s 6 ms frame budget | Zero extra block copies; `BookPageLayoutKey` caches up to 16 chapters as today | `BookPageLayoutKey` adds `hyphenationKey` (effective language id or `null`). Turning **Hyphenate words** on/off invalidates cached pages and re-paginates around `_anchorLocator`; color/palette changes leave the key unchanged and do zero re-hyphenation |

Note also the synergy with `docs/design/book-reader.md` Ticket 2: once backward-turn `paginateAll()` and Aa-slider
scrubs are made incremental, hyphenation adds effectively zero perceptible latency even on the longest chapters.

## Decision 7: interaction with justified text, page splits, selection, search, and locators

### Typographic hygiene rules

Raw TeX patterns alone can still produce ugly breaks if applied blindly. `quark_hyphenation` enforces standard book
typesetting guards:

- **Minimum lengths:** Respect each language's TeX `leftmin` / `rightmin` (e.g., `2` / `3` for English, `2` / `2` for
  German/French/Spanish) and never hyphenate words shorter than **5 letters** (`minWordLength = 5`).
- **Word tokenization & exclusions:**
  - Operate only on contiguous Unicode letter runs (`\p{L}`, including accented letters and apostrophes only as part
    of elision rules where appropriate; never break right before or after an apostrophe).
  - Skip **ALL-CAPS** words of 2+ letters (`NASA`, `UNESCO`), words containing digits (`20th`, `B2B`), and tokens
    looking like URLs, domains, or email addresses (`://`, `@`, `www.`).
  - For hard-hyphenated compounds (`well-known`, `self-hosted`), split on `-`/`\u2010` and hyphenate each component
    independently (applying `leftmin`/`rightmin` per component so no soft hyphen ever lands adjacent to a hard
    hyphen).
  - Never re-hyphenate a word that already contains `U+00AD` (honoring publisher `&shy;`).
- **Block & run exclusions:** Never hyphenate `QuarkDocumentHeading`, `QuarkDocumentTable`,
  `QuarkDocumentAlignment.center`/`right`, or `run.code` spans. For `run.smallCaps`, hyphenate the original word
  first, then map soft hyphens through the small-caps case split so visual small caps break cleanly too.
- **Words split across styled runs (e.g., drop-cap or partial-italic words like `<i>un</i>derstanding`):**
  Hyphenate across the concatenated plain text of adjacent non-code, non-link runs within a paragraph, then insert
  each `U+00AD` back into the owning run at its local index — so an italic prefix never blocks or corrupts
  hyphenation of the word it belongs to.
- **Line-breaking quality note:** Flutter's `SkParagraph` uses greedy line breaking rather than TeX's Knuth–Plass
  whole-paragraph optimization and does not expose CSS `hyphenate-limit-lines` (limiting consecutive hyphenated lines
  to 2–3). In practice, greedy soft-hyphen breaking matches web browsers (`hyphens: auto`) and Android `StaticLayout`
  fast mode, and eliminates the wide white-space rivers that make unhyphenated justified text hard to read on phones.

### Justified-only vs always-on

- **Recommended behavior:** Automatic hyphenation runs **only when effective block alignment is `TextAlign.justify`**
  (i.e. `BookReaderStyle.textAlign == BookTextAlign.justify` and `BookReaderStyle.hyphenate == true`, and the block
  is not centered or right-aligned). When **Left** alignment is chosen, ragged-right prose keeps clean unbroken word
  endings while still honoring any publisher-authored `&shy;`.
- **Alternative (owner choice):** Allow **Hyphenate words** to apply to both Left and Justified text (some readers
  at 38–54 px large print on narrow phones appreciate hyphenation even with ragged-right text). Both options share
  the exact same engine; the difference is a single `if` condition and the Aa panel's caption.

### Mid-word page splits (`BookPageSlice.trailingHyphen`)

Auditing `BookChapterPaginator` (`book_chapter_paginator.dart:351-368`) and `BookPageColumn`
(`book_page_column.dart:152-180`) uncovered two subtle paged-mode interactions with justified hyphenated text:

1. **A paragraph splitting across a page boundary mid-word:**
   When `BookChapterPaginator._measureRuns` lays out a whole paragraph, line `lastLine` of Page N may end on an
   inserted (or publisher) `U+00AD` (e.g., `un-` at the bottom of Page N, `derstanding` at the top of Page N+1). Once
   `sliceDocumentRuns` cuts `runs` at `endOffset`, Page N's `DocumentRunText` now ends right after `un` — it is the
   last line of that widget, so Flutter will **not** wrap after `un` and will **not** render the trailing `-`!
   - **Fix:** Add `final bool trailingHyphen;` (default `false`) to `BookPageSlice` (`book_page.dart:17`). When
     `BookChapterPaginator` detects that `rawRanges[lastLine]` ended on a `U+00AD` (and `lastLine < totalLines - 1`),
     it sets `trailingHyphen: true`. `DocumentRunText` appends a trailing `TextSpan(text: '-')` (marked outside
     canonical offsets in `BookSelectableSlice`, and wrapped in `ExcludeSemantics` or stripped from semantic labels)
     so Page N shows `un-` cleanly while `startOffset`/`endOffset` and selection/copy see the exact unbroken word
     `understanding` across the page turn!
   - *(Note on page-turn hyphenation aesthetics: traditional print avoids breaking words across a page turn where
     possible, though in reflowable readers at 38–54 px pushing an entire line to the next page can create a
     noticeable gap at the bottom of the page. Rendering `trailingHyphen` guarantees visual correctness with zero
     line-count drift against `TextPainter`.)*
2. **Pre-existing split-paragraph last-line justification note:**
   In `BookPageColumn`, a split paragraph's Page N slice is rendered as its own `DocumentRunText(textAlign:
   TextAlign.justify)`. Because Flutter's `TextAlign.justify` never justifies the *final* line of a `Text` widget,
   the last line of Page N is left-aligned rather than flush-right whenever a paragraph splits across pages. This is
   already true today without hyphenation; Ticket 4 should check during implementation whether appending a zero-height
   forced continuation break (or leaving Flutter's behavior as-is) produces cleaner visual alignment without shifting
   `RenderParagraph` height or selection boxes.

### Zero drift for locators, selection, highlights, search, copy, Read Aloud, and screen readers

Because **canonical `QuarkDocumentBlock` and `QuarkDocumentRun` strings are never modified**:

| Feature | How it stays exact with hyphenation on |
| --- | --- |
| **Reading place (`BookLocator`)** | `BookChapterPaginator._measureRuns` (`book_chapter_paginator.dart:610`) already allocates `painterToSource` when `smallCaps` changes string length. Extending `painterToSource` to skip inserted `U+00AD` code units guarantees every `_MeasuredLine.start` / `.end`, `BookPageSlice.startOffset` / `.endOffset`, and `BookPage.startLocator` stays an **exact canonical UTF-16 offset** matching `reading_state.locator` across all devices |
| **Text selection & drag handles (`BookSelectableSlice`)** | `BookSelectableSlice` (`book_selectable_slice.dart:260-299`) already translates `RenderParagraph` indices <-> canonical block offsets for `hasFirstLineIndent` and `run.isLink`. Extending that translation with the same deterministic run hyphenation (and clamping out `trailingHyphen`) maps every tap, drag handle, and `getBoxesForSelection` rectangle pixel-for-pixel onto the rendered hyphenated lines |
| **Saved highlights & search match highlight (`BookSliceHighlightPainter`)** | Uses `BookSelectableSlice._blockOffsetToParagraphIndex`, so saved highlights (`book_annotations`) and server search hits (`GET /api/v0/books/search` -> `BookSearchHit.utf16OffsetForRune`) paint over the exact hyphenated syllables — even when a highlighted word wraps across two lines |
| **Copy to clipboard & highlight excerpts** | `extractBookSelectionText` (`book_selection_text.dart:36`) reads canonical `block.runs` directly, so zero engine-inserted `U+00AD` ever reaches the clipboard or `book_annotations.excerpt` (and any publisher `U+00AD` is stripped on copy and normalized in `_excerptMatches`) |
| **Scrolling mode (`BookScrollView`)** | `BookChapterSliver` (`book_chapter_sliver.dart:102`) passes the same `DocumentTextStyle` (carrying the active `BookHyphenator`) to `DocumentBlockView` -> `DocumentRunText` and `BookSelectableSlice`, so scrolling mode and paged mode behave identically with zero split-page edge cases |
| **Read Aloud (`docs/design/read-aloud.md`) & screen readers** | Read Aloud reads canonical `QuarkDocumentBlock` text, so TTS engines never see injected soft hyphens. Ticket 1 verifies VoiceOver and TalkBack do not pause or stutter on `U+00AD` inside `Text.rich`; if any screen reader does, `DocumentRunText` can attach a canonical plain-text `semanticsLabel` when hyphenation is active |

## Decision 8: the Aa panel control and saved styles

Epic #4821 requires: *"Every control has a label a non-technical reader understands, and works with a screen reader
and a keyboard."* No user-facing copy should mention "Liang", "TeX", "soft hyphens", or "BCP-47".

### Placement and plain-language copy

Place the toggle inside **`QuarkReaderLayoutSection`**
(`packages/quark_widgets/lib/src/books/quark_reader_layout_section.dart:210`) immediately below the **Alignment**
(`Left` / `Justified`) choice group:

- **Control:** A standard accessible switch row (>= 48 dp tall, key `reader_hyphenate_switch`)
- **Label:** **`Hyphenate words`**
- **Subtitle (when active):** *"Split long words at the end of a line"*
- **Honest quiet caption when inactive on the current screen (never a silent no-op):**
  - If **Left** alignment is active (under the recommended justified-only rule): show the toggle disabled or muted
    with subtitle *"Used when alignment is Justified"* (or hide it cleanly until **Justified** is tapped — put to the
    owner below).
  - If the open book's language has no bundled patterns (e.g., Japanese, or a `.txt` book with no language metadata):
    keep the reader's preference interactive, with quiet caption *"Not available for this book's language"*.
  - On Flutter Web, only if Ticket 1 confirms `3.50.4` still lacks web soft-hyphen rendering: hide or note
    *"Not available in the browser yet"* rather than showing a toggle that does nothing.

### Defaults, settings persistence, and saved reading styles (#4863)

- **`ReaderConfig.defaultHyphenate = true`** (`lib/utils/reader_config.dart`): Turning on **Justified** immediately
  gives clean, river-free pages without making the reader hunt for a second switch; readers who dislike hyphenated
  words can flip it off in one tap.
- **`ReaderConfig.defaultTextAlign`:** Today `ReaderConfig.defaultTextAlign` is `BookTextAlign.left`
  (`lib/utils/reader_config.dart:103`) with a comment referencing `#4858`. **Recommendation:** keep
  `BookTextAlign.left` as the out-of-the-box default (ragged right is widely recommended for accessibility, dyslexia,
  and low-vision comfort alongside Quark's generous 20 px default) and make **Justified** look genuinely great the
  moment a reader taps it. Flagged in Open Questions in case the owner prefers switching the default to `justify`.
- **`ReaderSettings` (`lib/models/reader_settings.dart`):** Add `final bool hyphenate;` (default `true`, stored
  locally per device, cleared by **Reset to defaults**, mapped into `BookReaderStyle.hyphenate`). Missing keys in
  existing saved JSON read as `true`.
- **Saved reading styles (`lib/models/reader_style.dart`, `pkg/util/usersettingsutil/reader_styles.go`):** Add an
  optional `hyphenate` boolean (`*bool` with `json:"hyphenate,omitempty"` on the Go side so existing saved styles
  without the key continue to validate and read as `true`, requiring no database migration).

## Follow-up build tickets

Ordered by dependency. Tickets 1–5 deliver complete native hyphenation with full Aa panel control and tests; Ticket 6
lifts the web gate once Quark's pinned Flutter SDK includes CanvasKit/Skwasm soft-hyphen rendering (skipped if
Ticket 1 finds `3.50.4` already renders them on web).

1. **`books: verify Flutter 3.50 soft-hyphen rendering, justification, selection, and benchmark Liang on Moby-Dick`** — **Size: S.**
   Build a small verification harness/golden test on Quark's pinned Flutter `3.50.4` across native (Linux/Android)
   and Web (CanvasKit and Skwasm) testing: (a) whether `U+00AD` renders a visible `-` at line breaks on native and
   on Web, (b) `TextAlign.justify` + `U+00AD` for `#194582` overflow or stray hyphens at paragraph ends,
   (c) `TextPainter.getLineBoundary` and `RenderParagraph.getBoxesForSelection` behavior around broken `U+00AD`,
   (d) VoiceOver/TalkBack pronunciation of soft-hyphenated words, and (e) a prototype Liang timing run on
   `moby-dick.epub` `spine[3]` (254 blocks, 24,084 words). Record findings back in `docs/design/book-hyphenation.md`.
   **Difficulty: standard (self-contained SDK verification spike and timing capture with clear pass/fail criteria).**

2. **`packages: add pure-Dart quark_hyphenation Liang engine and audited pattern assets`** — **Size: M.**
   *Waits for: owner sign-off on Tier 1 vs English-only vs Tier 2 LPPL languages (can run in parallel with Ticket 1).*
   Create workspace package `packages/quark_hyphenation` (pure Dart + Flutter asset bundle, zero external runtime
   dependencies): implement the Knuth–Liang prefix-trie hyphenator (~150–200 lines) with language `leftmin`/`rightmin`,
   exception tables, minimum word length 5, hard-hyphen compound handling, URL/digit/ALL-CAPS/existing-`U+00AD`
   guards, a bounded per-language word cache (8,192 entries), and an async LRU `HyphenationRegistry` (cap 3
   languages) with BCP-47 `HyphenationLanguage.resolve`. Bundle the owner-approved audited `hyph-utf8` `.pat.txt` /
   `.hyp.txt` assets, preserve verbatim upstream copyright headers in `packages/quark_hyphenation/LICENSES.md`, update
   SBOM generation (`make generate/frontend/sbom`), and add unit tests covering TeX golden word lists across every
   bundled language.
   **Difficulty: standard (well-specified pure-Dart algorithm, asset packaging, and thorough unit tests).**

3. **`books: parse manifest language and handle publisher soft hyphens in search, selection, and excerpts`** — **Size: S.**
   *Waits for: nothing (can run in parallel with Tickets 1 and 2).*
   Add `language` to `BookManifest` (`lib/models/book_manifest.dart:45`, reading `metadata.language` already emitted
   by `internal/books/reader.go:690`); skip `U+00AD` inside `folder.foldRune` (`internal/books/search.go:502`) while
   preserving exact `orig` rune offsets; treat `U+00AD` as an internal word joiner in `bookWordRangeAt`
   (`book_selection_text.dart:80`); strip `U+00AD` in clipboard copy and `_excerptMatches`
   (`lib/utils/book_annotation_anchoring.dart:206`). Add Go and Dart unit tests for publisher `&shy;` passages.
   **Difficulty: standard (focused cross-stack polish with clear unit tests and no schema changes).**

4. **`books: wire layout-time hyphenation into BookChapterPaginator, DocumentRunText, and BookSelectableSlice`** — **Size: M.**
   *Waits for: Tickets 1 and 2.*
   Pass an optional `BookHyphenator` through `BookReaderStyle` / `DocumentTextStyle` (active when justified + enabled
   + supported language + platform supports soft-hyphen rendering); hyphenate across adjacent non-code/non-link runs
   without mutating canonical `QuarkDocumentBlock`s; skip headings, centered/right-aligned blocks, code, and tables;
   extend `BookChapterPaginator._measureRuns` (`painterToSource`) and `BookPageLayoutKey` (`book_page.dart:156`) for
   exact canonical offsets; add `BookPageSlice.trailingHyphen` so mid-word page splits render a clean non-selectable
   `-`; update `BookSelectableSlice` (`_paragraphIndexToBlockOffset` / `_blockOffsetToParagraphIndex`) so selection
   handles, saved highlights, and search highlights align pixel-for-pixel in both `BookPagedView` and
   `BookScrollView`. Add widget and golden/layout tests including mid-word page splits, cross-run italic words, and
   locator stability on toggle.
   **Difficulty: hard (offset-mapping invariants across paginator slicing, small caps, links, and selection hit-testing).**

5. **`books: add Hyphenate words switch to the Aa panel, ReaderSettings, and saved styles`** — **Size: S.**
   *Waits for: Tickets 3 and 4.*
   Add `defaultHyphenate = true` to `ReaderConfig` (`lib/utils/reader_config.dart`), `hyphenate` to `ReaderSettings`
   (`lib/models/reader_settings.dart`), and optional `hyphenate` (`*bool`, `omitempty`) to `ReaderStyle`
   (`lib/models/reader_style.dart`, `pkg/util/usersettingsutil/reader_styles.go` + `make generate/backend` for OpenAPI
   schema); add the plain-language **`Hyphenate words`** switch and honest inactive captions to
   `QuarkReaderLayoutSection` (`packages/quark_widgets/lib/src/books/quark_reader_layout_section.dart`) and wire it
   in `BookReaderPage` / `BookReaderController` (plus widget gallery entry and `make generate/frontend/widget-docs`).
   Add controller, widget, and Go validation tests.
   **Difficulty: standard (UI control, settings wiring, and backward-compatible schema addition following #4856/#4863).**

6. **`books: enable automatic hyphenation on Flutter Web once pinned SDK renders soft hyphens`** — **Size: S.**
   *Waits for: Ticket 4 and a Flutter SDK bump carrying CanvasKit/Skwasm soft-hyphen support (`#193850`/`#194339`);
   skip if Ticket 1 confirms `3.50.4` already passes on web.*
   Remove the `kIsWeb` gate on automatic `U+00AD` insertion, remove the web-only Aa caption, and verify CanvasKit and
   Skwasm rendering on a justified chapter in Chrome, Firefox, and Safari.
   **Difficulty: mechanical (small gate removal and browser verification after an SDK upgrade).**

## Open questions for the owner

1. **Approve Option A (`packages/quark_hyphenation`, pure-Dart Liang + audited `hyph-utf8` assets)?** Confirm
   building a small in-repo pure-Dart Liang hyphenator (~150–200 lines, zero runtime dependencies) rather than
   depending on `hyphenatorx` (dead upstream repo, 13.3 MB unconditional asset bundle, unattributed GPL/MPL/LPPL
   patterns) or skipping hyphenation (Option C).
2. **Which language bundle should ship in Ticket 2?**
   - **Recommended:** All **13 permissive-only Tier 1 languages** (`en-us`, `en-gb`, `de-1996`, `fr`, `es`, `it`,
     `pt`, `nl`, `pl`, `da`, `nb`, `fi`, `uk`: ~760 KiB raw / ~230 KiB compressed, 100% MIT / BSD-3-Clause / GNU
     All-Permissive).
   - **Smaller alternative:** Start with **English only** (`en-us` + `en-gb`: 86.5 KiB raw / ~27 KiB compressed) and
     add languages as requested.
   - **Tier 2 LPPL question:** Also include **Russian (`ru`), Swedish (`sv`), and Turkish (`tr`)** (+99 KiB raw /
     ~30 KiB compressed, LPPL data files with preserved notices), or keep the bundle strictly MIT/BSD/All-Permissive?
3. **Justified-only automatic hyphenation, and keep `Left` as the initial alignment default?**
   - Confirm automatic hyphenation activates **only when Alignment is Justified** (while publisher `&shy;` works in
     both Left and Justified), or tell us if you want **Hyphenate words** to hyphenate Left-aligned text too.
   - Confirm keeping `ReaderConfig.defaultTextAlign = BookTextAlign.left` out of the box (vs switching new readers
     to `BookTextAlign.justify` once hyphenation lands).
   - Confirm whether **Hyphenate words** stays visible (muted with *"Used when alignment is Justified"*) or hides
     when **Left** is selected.
4. **Confirm gating automatic hyphenation off on Flutter Web if Ticket 1 confirms `3.50.4` omits the web `-` glyph**
   (so web readers never see words broken without a hyphen), re-enabling it in Ticket 6 once the Flutter pin includes
   upstream `#193850`/`#194339`?
5. **Confirm deferring EPUB CSS `hyphens: none` (`docreadutil`) from v1** (Option C1: headings, centered/right
   blocks, code, tables, URLs, and ALL-CAPS are already skipped automatically; reader's Aa toggle wins for normal
   prose without changing `StreamVersion = 1`)?
