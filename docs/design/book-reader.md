# How Quark renders a book

<!-- cspell:ignore epubutil fb2util mobiutil txtbookutil docreadutil officezip iosemutil reflowable epubjs foliate Readium Pdfium WebPub WebKitGTK WPEWebKit OEBPS xhtml Moby Noteref noteref rearnote dingbat CanvasKit Cortex OpenDyslexic Literata Newsreader Hyperlegible ODROID -->

**Status: Built (native block stream), with follow-up hardening proposed** (#4834, part of #4819 under #4817). The
owner delegated the tool choice ("use your best judgment given the goals of the epic; if existing tools do this,
great"). While #4834 remained open, all ten build tickets in #4819 (#4836–#4851), most of #4821 and #4822, and the
additional formats in #4827 landed on `origin/main` using the native architecture recommended in #4819.

This document records the four core design decisions (rendering engine, locator, block model, pagination) plus the
chapter wire format, API routes, and unsupported-content rules; verifies the upstream claims for the rejected
alternatives; audits the shipped reader's real costs on low-end phones and large chapters; removes the obsolete
`docs/epub/index.md` (`epub.js`) note; and sets out a numbered list of follow-up hardening tickets. No app code is
changed in this pull request.

## The decision in short

For someone opening a book in Quark, four promises matter most: **tap a book and read**, **your place and notes stay
put when you change text size or pick up another device**, **nothing inside a book file can run code or contact the
internet**, and **the same reader works on the web, iPhone, Android, and Linux**.

1. **Rendering engine — keep the native engine (Go reads the book, Flutter draws the page).** The Quark opens the
   book file in place without loading it whole, turns each chapter into a simple stream of blocks, and the Flutter
   app draws those blocks directly with the reader's chosen font, size, spacing, and page colors. Neither a web
   engine (`foliate-js` / `epub.js`) nor `flutter_readium` covers Linux cleanly, keeps untrusted scripts impossible
   by construction, or avoids downloading 300 MB picture-heavy books whole to a phone.
2. **Chapter wire format — stream NDJSON blocks (`pkg/util/docreadutil`), not sanitized HTML.** One JSON object per
   block streams directly from disk with bounded server memory, carries per-block character counts and anchors needed
   by locators and search, and already feeds EPUB, Kindle (MOBI/AZW3), FictionBook (FB2), plain text, DOCX, ODT, and
   RTF through one shared widget stack.
3. **Locator — address text, not pixels or page numbers.** A saved place is `{"chapter": 3, "block": 12, "offset": 40}`
   (a chapter's position in reading order, a block index, and a character offset inside that block) paired with a
   whole-book `progress` from `0` to `1` weighted by each chapter's uncompressed byte size from the zip directory.
   Changing font size, margins, or screen width keeps the reader on the exact same sentence; highlights also store a
   short excerpt (up to 1,000 characters) so they re-anchor if the book file is replaced with a newer edition.
4. **Pagination — incremental line-metric pagination in Flutter, hardened for low-end phones.** `BookChapterPaginator`
   uses Flutter's `TextPainter` line metrics to split paragraphs across pages cleanly (no clipped lines, no single-line
   widows or orphans, headings kept with the text below them) in 6 ms / 4-page background chunks so forward page
   turns never wait on layout. Auditing the shipped implementation found two specific low-end-phone risks —
   synchronous full-chapter layout when turning backward into an uncached chapter, and repeated synchronous
   re-pagination while dragging the text-size slider deep inside a long chapter — plus atomic tall tables and
   bookmark re-anchoring, all scoped as follow-up tickets below.

## Context: what already exists on `origin/main`

When #4834 was filed, EPUBs fell through to `GenericFileViewerPage` and `docs/epub/index.md` claimed Quark used
`epub.js` (which was never in the repository). Since then, the native reader shipped across the Books epics:

| Area | Shipped on `origin/main` | Where it lives |
| --- | --- | --- |
| Bounded EPUB package reader (#4836) | Opens zip in place via `officezip`, reads OPF metadata, spine sizes, EPUB 3 nav / EPUB 2 NCX table of contents, cover, raster images, fixed-layout flag, and DRM detection (ignoring harmless font obfuscation) | `pkg/util/epubutil/` |
| Streaming chapter converter (#4837) | Lenient XHTML tokenizer (`golang.org/x/net/html`) with bounded semantic CSS subset, streaming NDJSON blocks with `quote`, `note`, `anchors`, `characters`, `sceneBreak`, `smallCaps`, `locator`, and `noteRef` | `pkg/util/docreadutil/xhtml.go`, `xhtml_css.go`, `docreadutil.go` |
| Additional text formats (#4907, #4908, #4911) | Kindle (`.mobi`, `.azw3`, `.azw`), FictionBook (`.fb2`, `.fb2.zip`, `.fbz`), and plain text (`.txt`) emit the same manifest and NDJSON block stream | `pkg/util/mobiutil/`, `pkg/util/fb2util/`, `pkg/util/txtbookutil/` |
| Reader HTTP API & search (#4839, #4874) | `GET /api/v0/books/manifest`, `/chapter`, `/part`, and `/search` under the Books app grant (#4121), bounded by `iosemutil.Decode`, deadlines, search rate limits, and image sandboxing headers | `internal/books/reader.go`, `handlers_reader.go`, `routes.go`, `search.go` |
| Reading state & annotations (#4847, #4868) | Per-account `reading_state` and `book_annotations` tables (`GET`/`PUT /api/v0/reading`, `GET`/`PUT`/`DELETE /api/v0/reading/annotations`) with opaque 512-byte locators that follow file moves and renames | `internal/reading/reading.go`, `annotations.go`, `routes.go` |
| Scrolling & paged reader widgets (#4841, #4844, #4864) | `QuarkBookView` with `BookPagedView` (default, 2-page spread at >= 900 px, taps/swipes/keys/volume buttons, slide/fade/none respecting reduced motion) and `BookScrollView` | `packages/quark_widgets/lib/src/books/quark_book_view/` |
| Reader page, navigation & progress (#4842, #4846, #4849, #4851) | `/read/<path>` page, cross-device resume with quiet "Picked up from…" notice and **Go back**, table of contents, whole-book scrubber, jump-back chip, and footer (page, percent, time left, clock) | `lib/pages/book_reader_page.dart`, `lib/controllers/book_reader_controller.dart`, `lib/services/book_reader_service.dart` |
| Aa "Text and page" panel (#4853, #4854, #4856, #4859, #4863) | 13 text sizes (14–54 px), 4 weights, 5 bundled fonts with true italics (`Newsreader`, `Literata`, `Geist`, `Atkinson Hyperlegible`, `OpenDyslexic`), line height, margins, paragraph gap/indent, alignment, letter/word spacing, 6 page palettes + custom + Dark at night, and account-synced saved styles | `lib/models/reader_settings.dart`, `lib/utils/reader_config.dart`, `packages/quark_widgets/lib/src/books/quark_reader_*` |
| Selection, marks, notebook & popups (#4866, #4870, #4871, #4876, #4877) | Cross-slice text selection with floating menu, 4-color highlights, page bookmarks with corner ribbon, notes, searchable/exportable notebook, excerpt re-anchoring on replaced files, in-book search, footnote popup sheet, and full-screen picture zoom | `lib/utils/book_annotation_anchoring.dart`, `packages/quark_widgets/lib/src/books/quark_book_view/book_selection_*.dart` |

## Decision 1: rendering engine

### The three real options

| Criterion | Option N: Native Go block stream + Flutter `QuarkBookView` **(chosen & shipped)** | Option W: Web engine (`foliate-js` or `epub.js`) in iframe / `webview_flutter` | Option R: Readium via `flutter_readium` |
| --- | --- | --- | --- |
| **Platforms (Web, iOS, Android, Linux)** | **All four**, identical renderer | **No official Linux.** `webview_flutter` supports Android, iOS, and macOS only (`MermaidFrame.isSupported` excludes Linux). Community `webview_flutter_linux` is pre-release `0.1.0-dev` and requires host `libWPEWebKit-2.0.so.1` >= 2.52 | **No Linux.** Wraps Readium Swift (iOS), Readium Kotlin (Android), and Readium TypeScript (web) |
| **License & release model** | In-repo Go + Dart, zero new runtime dependencies | `foliate-js` is **MIT** (the Foliate desktop app is GPLv3), but publishes **no tagged GitHub releases** — the author recommends embedding it as a git submodule, which conflicts with `AGENTS.md`'s no-vendoring rule. `epub.js` is effectively unmaintained | BSD-3-Clause, but pulls three separate native/web libraries and large platform SDKs |
| **Security against hostile books** | **Safe by construction.** No script, frame, font, or remote URL ever reaches the client; Go enforces strict zip, XML, and CSS bounds | `foliate-js`'s own docs warn that WebKit Bug 218086 requires `allow-scripts` on its iframes, so iframe `sandbox` alone does not safely isolate untrusted scripts — apps must layer a strict CSP. It also calls `window.crypto` for font deobfuscation, which breaks over plain HTTP (`:8080` LAN mode) | Native WebViews on iOS/Android still execute a browser engine over EPUB XHTML; defense relies on Readium's own filters |
| **Large books (e.g. 300 MB illustrated EPUB)** | Server reads zip in place (`io.ReaderAt`); client fetches one chapter (~150 KiB) and only visible images | Whole EPUB must download to the client before opening (or requires a custom HTTP range/unzip proxy) | Whole EPUB downloaded or served via a Readium WebPub server adapter |
| **Aa controls, selection, highlights, read-aloud** | Plain Flutter state and widgets; fully covered by `flutter test` widget tests | Every Aa knob, highlight overlay, selection menu, and tap zone becomes a JavaScript bridge message that `flutter test` cannot exercise | Three different native/web engines to style and debug for identical Aa behavior and highlight rendering |
| **Other text formats (MOBI, AZW3, FB2, TXT)** | Plug in as Go parsers writing the same block stream (already shipped) | `foliate-js` covers EPUB/MOBI/FB2/CBZ; `epub.js` is EPUB-only | EPUB, WebPub, PDF, comics, audiobooks; no MOBI/AZW3 or FB2 |
| **Publisher CSS & fixed-layout EPUBs** | Keeps semantic styling only; fixed-layout EPUBs get a clear refusal screen | Full publisher CSS and fixed-layout support | Full publisher CSS and fixed-layout support |

### Why Option N stays the decision

Option N matches the architecture Quark already chose for read-only office documents (`docs/architecture/read-only-documents.md`,
Decisions P1 and R3) and the feed reader (`#3716`). It satisfies every principle in #4817 — especially Principle 6
("nothing a book contains is executed or fetched") and Principle 7 ("one reader on web, iOS, Android and Linux") —
with zero new dependencies and one testable widget tree.

Switching to Option W or Option R would drop Linux support, introduce a browser-engine attack surface over untrusted
book files, break plain-HTTP LAN reading (`foliate-js` Web Crypto), require downloading whole books to phones, and
throw away more than twenty merged reader features across EPUB, Kindle, FB2, and plain text. The real costs of
Option N — dropping decorative publisher CSS, refusing fixed-layout EPUBs, maintaining our own paginator, and adding
hyphenation separately (#4858) — are explicit, bounded trade-offs that fit a Kindle-like personal reader where the
reader's own typography controls are supposed to win over publisher styling anyway.

## Decision 2: the form a chapter travels in

Two native precedents exist in Quark:

- **Option F1 — `docreadutil` NDJSON block stream (chosen & shipped):** `GET /api/v0/books/chapter` streams one JSON
  block per line (`application/x-ndjson`), framed by a `meta` line and a mandatory `end` line.
- **Option F2 — sanitized HTML parsed in Dart (`internal/feeds/sanitize.go` + `lib/utils/feed_html_parser.dart`):**
  The server sanitizes XHTML to an allowlisted HTML subset and sends it to the client, where a pure-Dart parser
  turns it into widgets.

### Why F1 wins

1. **True streaming on the server.** `docreadutil.ConvertXHTML` writes each finished block directly to the HTTP
   response and never buffers the chapter whole (except one table at a time), stopping cleanly at `MaxBlocks`
   (50,000) or `MaxOutputBytes` (16 MiB). On Moby-Dick's longest spine item (160.0 KiB XHTML), the emitted NDJSON is
   158.2 KiB — smaller than the raw XHTML.
2. **Carries locator and pagination data natively.** Every block carries its `characters` count, `anchors`, `quote`
   depth, and `note` id, and runs carry typed internal `locator` and `noteRef` fields. Sending sanitized HTML would
   force Dart to re-parse HTML, resolve relative EPUB links, match CSS rules, and count characters on every device —
   and would duplicate that logic for FB2, MOBI/AZW3, and plain text.
3. **One security boundary.** The feed sanitizer's allowlist rule is enforced inside `docreadutil/xhtml.go`: only a
   closed set of semantic tags survives; scripts, frames, embedded objects, forms, audio, video, canvas, and MathML
   become `omitted` blocks; external URLs survive only for `http`, `https`, and `mailto`; and no raw HTML ever
   reaches the client.

## Decision 3: the locator

### Plain-language model

Paper books use page numbers because the paper never changes size. On a phone, tablet, or laptop, making the letters
bigger turns one page into three. So Quark never saves a page number or a scroll pixel position for a reflowable
book. Instead, it saves **which chapter**, **which paragraph (block)**, and **how many characters into that
paragraph** sit at the top of the screen.

### Storage and wire shape

- **Stored reading place and annotations (`reading_state.locator`, `book_annotations.start_locator`,
  `book_annotations.end_locator`):** The server treats the locator string as opaque (capped at
  `reading.MaxLocatorBytes = 512`). This lets EPUB/Kindle/FB2/TXT, PDF (`{"page":12,"y":0.4}`), and comics
  (`{"page":12}`) share the same database tables, sync API, and notebook.
- **Reflowable book spelling (`ReadingState.encodeBookLocator`):**
  ```json
  {"chapter": 3, "block": 12, "offset": 40}
  ```
  - `chapter` is the 0-based index into the manifest's `spine` (its reading order). Issue #4834 drafted this key as
    `spine`; the shipped app stores `chapter` in `reading_state` and `book_annotations` while backend search hits
    and internal `docreadutil.Locator` links use `spine`. Both name the exact same 0-based spine index. **Decision:
    keep `chapter` in stored client locators** so no existing user's saved place or highlights break, and document
    the mapping (`spine` on server APIs <-> `chapter` in `BookLocator`).
  - `block` is the 0-based index in that chapter's block stream (excluding the `meta` and `end` lines).
  - `offset` is the character offset into that block's concatenated text runs.
- **Whole-book `progress` (`0.0` to `1.0`):** Every `SpineJSON` entry carries `size`, the uncompressed byte length
  declared in the zip directory (or byte span for FB2/MOBI/TXT). Progress is:
  ```text
  progress = (sum(size[0 .. chapter-1]) + size[chapter] * fractionWithinChapter) / sum(size[0 .. N-1])
  ```
  Computing progress never opens or parses any chapter other than the one on screen. Inside the active chapter,
  `fractionWithinChapter` uses the exact sum of `block.characters` before `locator` divided by the chapter's total
  characters.

### How a locator survives font changes, device switches, and replaced files

1. **Font, spacing, margin, theme, window, or mode changes:** `BookPagedView` and `BookScrollView` hold the current
   `_anchorLocator`. When `BookPageLayoutKey` changes (font size, family, weight, line height, margins, alignment,
   letter/word spacing, viewport dimensions, or text scale), the view re-anchors onto that exact `(chapter, block,
   offset)`. Color-only changes (switching from Paper to Dark or Sepia) leave `BookPageLayoutKey` unchanged and do
   not even re-paginate.
2. **Opening on another device:** `BookReaderController.load` compares the Quark's saved place against this device's
   local cache (`ReadingPlaceStore`, up to 500 books). Whichever timestamp is newer wins; when another device is
   newer, the book opens there and shows a quiet notice ("Picked up where you left off on…") with **Go back**.
3. **Replacing the book file with a revised edition:** Every highlight saves up to 1,000 characters of its plain
   text in `book_annotations.excerpt`. When the chapter loads, `resolveHighlightAnchor`
   (`lib/utils/book_annotation_anchoring.dart`) checks whether the text at the stored range matches the saved
   excerpt. If the edition shifted paragraphs, it searches the same chapter and loaded adjacent chapters for the
   closest exact or whitespace-normalized match and draws the highlight there (`reAnchored`). If the passage no
   longer exists in the new file, the highlight and its note stay intact in the notebook labeled `"not found in this
   edition"` (`unanchored`) rather than being silently deleted.

### Two locator gaps found in the audit

Both were closed by Ticket 4 (#5447).

1. **Bookmarks did not re-anchor on replaced files.** `toggleBookmark` already saved up to 200 characters of leading
   text in `excerpt`, but `_resolveAnchorFor` (`lib/controllers/book_reader_controller.dart`) skipped bookmarks and
   only resolved highlights. `resolveBookmarkAnchor` (`lib/utils/book_annotation_anchoring.dart`) now resolves a
   bookmark the way a highlight is resolved: at its stored place when the text there still matches the excerpt, at the
   closest match in the same chapter or a loaded neighboring one when it moved, and kept in the notebook as `"not
   found in this edition"` when the text is gone. A bookmark with no excerpt (a picture, a comic page) stays at its
   stored place.
2. **Offset unit consistency (UTF-16 code units vs Unicode code points).** Go's `docreadutil` (`Block.Characters`)
   and `GET /books/search` count Unicode code points (runes), whereas Dart's `BookLocator.offset`, `TextPosition`,
   and `BookChapterPaginator` count UTF-16 code units. For ASCII and almost all Latin/European/common CJK text they
   are identical, and search hits already convert runes to UTF-16 via `BookSearchHit.utf16OffsetForRune`.
   `_charactersBefore` used to clamp a UTF-16 `offset` against Go's rune `characters`. **Decision:** `BookLocator.offset`
   is UTF-16 code units on the client (matching Flutter's `TextPosition`), the rune-to-UTF-16 conversion stays at the
   Go search boundary, and `_charactersBefore` clamps the offset against the block's UTF-16 length and then counts the
   text before it the way `Block.Characters` does (code points, line breaks left out), so progress through non-BMP
   text is not skewed.

## Decision 4: the block model

The read-only office document viewer (`docs/architecture/read-only-documents.md`) introduced seven block types:
`heading`, `paragraph`, `listItem`, `table`, `image`, `pageBreak`, and `omitted`. Books extended that stream in
`pkg/util/docreadutil/docreadutil.go` with the smallest set of additions real books need:

| Addition | Where | Purpose |
| --- | --- | --- |
| `sceneBreak` block | `BlockSceneBreak` | Renders `<hr>` or ornament-only paragraphs (such as `***`, up to 32 runes) as a centered break between scenes |
| `quote` field (`int`) | `Block.Quote` | Block-quote nesting depth (`0` to `8`) for letters, epigraphs, and nested quotations |
| `note` field (`string`) | `Block.Note` | Marks blocks belonging to a footnote or endnote body (`<aside epub:type="footnote">`, etc.) so the reader can open them in a popup sheet |
| `anchors` field (`[]string`) | `Block.Anchors` | Element `id`s (up to 16 per block, 128 bytes each) targeted by table-of-contents entries, cross-references, and footnote links |
| `characters` field (`int`) | `Block.Characters` | Per-block character count excluding line breaks (now emitted for all formats) for intra-chapter progress and pace estimates |
| Heading `align` | `Block.Align` | Preserves centered or right-aligned chapter headings and epigraph titles |
| `smallCaps` run flag | `Run.SmallCaps` | Preserves semantic small caps (`font-variant-caps: small-caps`, often used for chapter openings and acronyms) |
| `locator` & `noteRef` run fields | `Run.Locator`, `Run.NoteRef` | Internal links (`{"spine": 3, "anchor": "n1"}`) and footnote references distinct from external `http`/`https`/`mailto` links |

**Bounded semantic stylesheet subset (`pkg/util/docreadutil/xhtml_css.go`):** A book's stylesheets are parsed only
for declarations that carry meaning — `font-style`, `font-weight` (>= 600), `text-decoration`, `font-variant-caps`,
`vertical-align` (`super`/`sub`), `text-align` (`center`/`right`), `display: none`, and `page-break-before` /
`break-before` — matched by type, class, id, and descendant selectors. Hard caps prevent CSS denial-of-service:
512 KiB total stylesheet bytes, 16 linked sheets, 4,096 rules, 6 compounds per selector, and 16,777,216 matching
operations per chapter. Publisher colors, font families, font sizes, floats, and positioning are intentionally
dropped so Quark's Aa panel and dark/sepia themes always work cleanly.

**Growth rule (retained from #4834):** The block model is not a general HTML/CSS DOM. A new block type or field is
added only when a concrete reader feature needs it and cannot express it with existing fields.

## Decision 5: pagination and performance on low-end phones

### How pages are cut in Flutter

`BookChapterPaginator` (`packages/quark_widgets/lib/src/books/quark_book_view/book_chapter_paginator.dart`) cuts a
chapter's blocks into screen-sized `BookPage`s:

- **Exact line splitting:** Each paragraph or list item is measured once with `TextPainter.layout(maxWidth: ...)`,
  `computeLineMetrics()`, and `getLineBoundary()`. When a block crosses the bottom of a page, `sliceDocumentRuns`
  cuts its styled runs at the exact UTF-16 boundary of the last fitting line — never clipping a line in half and
  never losing or repeating a character. Continuation slices suppress first-line indent and repeat list indentation
  without duplicating the bullet or number.
- **Widows, orphans, and headings:** `_chooseSplitLineCount` avoids leaving a single line alone at the bottom of a
  page (orphan) or top of the next page (widow) whenever the page is non-empty. `_headingRunFits` keeps consecutive
  headings together with at least two lines of the following paragraph (or scales a following image into the
  remaining room if at least 35% of the page height remains).
- **Page breaks, images, and tables:** Explicit `pageBreak` blocks start a new page. Images scale to fit inside the
  page bounds (with tap-to-zoom via `QuarkBookPictureViewer`). Wide tables scroll horizontally inside
  `DocumentTableView`; tall tables are currently bounded to `pageHeight` inside a vertical `SingleChildScrollView`
  (`book_page_column.dart:191-206`) rather than split across pages by row (see Ticket 3).
- **Two-page spreads and measure:** Line width caps at roughly 70 characters (`QuarkBookView.maxLineCharacters = 70`)
  minus side margins. At `twoPageBreakpoint = 900` px wide and above (provided each column keeps at least 200 px),
  paged mode renders two pages side by side.
- **Incremental background layout & caching:** Opening a chapter cuts the visible spread plus 2 lookahead pages
  (`_immediateLookaheadPages = 2`) immediately, then paginates the remainder of `[chapter, chapter + 1, chapter - 1]`
  in post-frame chunks capped at **4 pages or 6 ms** (`paginateChunk`). Results live in a 16-entry LRU cache keyed
  by `BookPageLayoutKey`.

### Measured server costs (`moby-dick.epub`)

Measured on an x86_64 Linux host (`go1.27.5`) against the repository fixture
`datalinks/example/data/files/books/moby-dick.epub` (628,083 bytes, 12 spine items, 141 table-of-contents entries):

| Operation | Measured input / output | Wall time (x86_64 host) | Notes |
| --- | --- | --- | --- |
| `epubutil.Open` | 613 KiB EPUB, 12 spine items, 141 TOC entries | **1.9 ms** | Reads `container.xml`, `content.opf`, `toc.xhtml`/`toc.ncx` in place |
| `epubutil.WriteChapter` on longest spine item (`spine[3]`, `2701-h-2.htm.xhtml`) | 159,987 B XHTML -> 158,235 B NDJSON (254 blocks, 138,470 chars, 24,084 words) | **9.6 ms** avg (10 runs) | 2.4 MiB transient allocations per run; never buffers chapter whole |
| Estimated on 4-core ARM SBC (Raspberry Pi 4 / ODROID-N2+) | Same longest spine item (~3–5× x86_64 single-core factor) | **~30–50 ms** (reasoned) | Far below the 30 s chapter deadline (`handlers_reader.go:27`) |

### Reasoned client costs on low-end phones and web

This docs-only session did not run a live benchmark on physical Android hardware or in a browser (the local host SDK
differs from `pubspec.yaml`'s pinned Flutter `3.50.4`), so client timings below are **reasoned from the shipped code**
and must be confirmed by a real device/browser run in Follow-up Ticket 1. Target low-end device: a budget Android
phone (quad- or eight-core Cortex-A53/A55, 2–3 GiB RAM, 60 Hz / 16.6 ms frame budget).

- **Steady-state memory (~15–40 MiB total reader heap, independent of book file size):**
  `BookReaderController` keeps the active chapter window (`[chapter-1, chapter+1]`) plus up to `keptChapters = 6`
  LRU chapters (`book_reader_config.dart:28`). For Moby-Dick (~150 KiB NDJSON per spine item), 9 loaded chapters
  hold ~2,500–3,000 `QuarkDocumentBlock` objects (~2–5 MiB in Dart heap). `BookPagedView` caches up to 16
  `BookChapterPaginator` instances, whose `BookPage` slices share references to those same block objects plus compact
  `ReadingRulerLine` coordinates (< 1 MiB across 16 chapters). Images are never decoded until visible on screen and
  evict through Flutter's `ImageCache`. A 300 MB illustrated EPUB therefore uses nearly the same phone RAM as a 600 KB
  novel.
- **Chapter decode (`BookReaderService.chapter`):**
  On Android/iOS/Linux, NDJSON parsing runs off the UI thread via `compute(_parseChapter, ...)` (~5–15 ms on a budget
  phone for 158 KiB). On Flutter Web, `compute` executes synchronously on the UI thread (~10–25 ms for 158 KiB; could
  drop frames on chapters over ~1 MiB unless chunked — Ticket 5).
- **Normal forward page turns (0 ms layout wait):**
  A 138,470-character chapter (~24,000 words) cuts into roughly 100–130 phone pages at default settings (20 px
  Newsreader, 1.6 line height). Background chunking cuts up to 4 pages or 6 ms per frame (fitting cleanly inside a
  16.6 ms budget), finishing the entire chapter in roughly 30–60 frames (~0.5–1.5 s on a low-end phone) while the
  reader is still on page 1. Every subsequent forward turn reads a pre-cut `BookPage` in O(1).
- **Specific low-end-phone bottlenecks found in the shipped code:**
  1. **Synchronous `paginateAll()` when turning backward into an uncached chapter**
     (`packages/quark_widgets/lib/src/books/quark_book_view/book_paged_view.dart:869`, `:1431`):
     If a reader opens chapter `N` directly (for example from the table of contents or search) and taps **Previous**
     from page 0 into chapter `N-1`, `prevPaginator.paginateAll()` lays out *every single block* of chapter `N-1`
     synchronously on the UI thread to find its last page. For a 254-block / 138k-character chapter like Moby-Dick's
     `spine[3]`, calling `TextPainter.layout()` + `computeLineMetrics()` + `getLineBoundary()` for ~2,500 lines in
     one frame costs roughly **250–600 ms on a budget Android phone** (and over 1–2 seconds on an unusually large
     single-chapter EPUB or `.txt` book) — visibly freezing the turn.
  2. **Synchronous `paginateUpToLocator()` on live Aa slider scrubs deep in a chapter**
     (`book_paged_view.dart:674`, `:1437`):
     Every step of the text-size, margin, or line-spacing slider changes `BookPageLayoutKey`, discarding the current
     chapter's cached pages and running `paginateUpToLocator(_anchorLocator)` synchronously from block 0 up to the
     reader's current block. Near page 100 of a long chapter on a low-end phone, scrubbing smoothly across 5 slider
     steps triggers 5 consecutive 200–500 ms frames.
  3. **Redundant heading + follow-block measurement**
     (`book_chapter_paginator.dart:444-483`):
     `_headingRunFits` measures consecutive headings and the following paragraph/list item to decide whether they fit
     together, then discards those `_MeasuredText` objects and measures the exact same blocks a second time when
     placing them. Negligible in prose novels, noticeable in heading-heavy reference books or poetry anthologies.

All three bottlenecks have clean, local fixes inside `BookChapterPaginator` and `BookPagedView` without changing the
block model or locator format (Ticket 2).

## Decision 6: API routes and access control

Two route homes were compared in #4834:

- **Option A — `/api/v0/books/*` in `internal/books` (chosen & shipped):**
  - `GET /api/v0/books/manifest` — metadata, table of contents, spine with byte sizes, layout, cover part, refusal
  - `GET /api/v0/books/chapter` — NDJSON block stream for one spine index
  - `GET /api/v0/books/part` — raster image stream (`PNG`, `JPEG`, `GIF`, `WebP` only) with `X-Content-Type-Options: nosniff` and `Content-Security-Policy: default-src 'none'; sandbox`
  - `GET /api/v0/books/search` — paginated full-book text search (2 req/s, burst 20, 10 s per-page deadline)
  - Paired with `internal/reading` (`/api/v0/reading` and `/api/v0/reading/annotations`) for per-account progress,
    bookmarks, highlights, notes, and reading time.
- **Option B — beside `GET /previews/document` in `internal/files/previews.go` (rejected):**
  Putting book endpoints under `/files` would either leak Files permissions to Books-only accounts or require
  special-casing Books app grants inside the Files router.

### Why `/api/v0/books/*` wins

Keeping all book reader endpoints in `internal/books` lets `authorizeReaderAccess` (`internal/books/handlers_reader.go:238`)
enforce the Books app grant (`#4121`, `apiutil.FileTypeReadApps`) consistently — a Books-only household account can
read EPUB, FB2, Kindle, PDF, and comic files without gaining access to arbitrary Files folders or `.txt` files —
while sharing `iosemutil.Decode` so concurrent opens queue gracefully instead of stacking parsers on a small home
server.

## Decision 7: what is not drawn, and what the reader sees

Quark never silently drops whole books or executes untrusted content. Every unsupported construct has an explicit,
plain-language behavior:

| Unsupported construct | Server / parser behavior | What the reader sees |
| --- | --- | --- |
| **DRM-protected book** (`META-INF/rights.xml`, or `encryption.xml` encrypting anything other than an obfuscated font; `epubutil/protect.go`) | `GET /books/manifest` returns `unreadable.code: "protected"`; `/chapter`, `/part`, `/search` return `422` | *"This book is locked by the store it came from, so Quark can't open it."* + **Download** (`BookReaderRefusal`) |
| **Fixed-layout EPUB / Kindle** (`rendition:layout pre-paginated`) | `unreadable.code: "fixedLayout"`; `/chapter` returns `422` | *"This book has a fixed page design that Quark can't show yet."* + **Download** and (off web) **Open with…** |
| **Damaged or oversized book** (zip bomb, bad OPF, part > 64 MiB, ratio > 200×) | `422` with `code: "malformed"` or `"tooLarge"` | *"This book's file is damaged, so Quark can't open it."* or *"This book is too large for Quark to open."* + **Download** |
| **Scripts (`<script>`)** | Never executed; emitted as `omitted` (`"script"`). `<noscript>` content *is* rendered (`xhtml.go:160`) | Compact inline placeholder: *"script not shown"* |
| **Audio & video (`<audio>`, `<video>`)** | Never fetched or played; emitted as `omitted` | Inline placeholder: *"audio clip not shown"* or *"video not shown"* |
| **MathML (`<math>`)** | Emitted as `omitted` (`"equation"`) | Inline placeholder: *"equation not shown"* |
| **Embedded objects, frames, forms, canvas** | Emitted as `omitted` | Inline placeholder (*"embedded object"*, *"embedded document"*, *"form"*, or *"drawing"* *"not shown"*) |
| **Ruby annotations (`<rt>`, `<rp>`)** | `<rt>` and `<rp>` are skipped (`hiddenTags`, `xhtml.go:41`); base text inside `<ruby>` is kept | Readable base text without broken inline phonetic parentheses |
| **External linked images (`http://`/`https://` `<img src>`)** | Never fetched; emitted as `image` with `external: true` | Placeholder box showing alt text + *"External image not shown"* |
| **Publisher fonts (`@font-face`), colors, and fixed sizes** | Dropped by `xhtml_css.go` | Drawn with the reader's chosen Aa font, size, and page palette |

## Migration path from what exists today

Because the native engine is already live on `origin/main`, "migration" means cleaning up legacy docs, hardening the
shipped implementation without breaking any stored user data, and landing the remaining Books design decisions:

1. **Immediate docs cleanup (this PR):**
   - Record the design in `docs/design/book-reader.md` and link it from `docs/index.md`.
   - Delete `docs/epub/index.md` and its `epub.js` link in `docs/index.md`.
2. **Zero-downtime data compatibility:**
   - Keep `{"chapter": N, "block": B, "offset": O}` in `reading_state.locator` and `book_annotations.*_locator` and
     keep `StreamVersion = 1` in `docreadutil`. Every hardening ticket below is strictly backward-compatible with
     existing PostgreSQL rows and existing devices; no database migration is needed.
3. **Incremental pagination and locator hardening (Tickets 1–5 below):**
   - Measure first (Ticket 1) so every optimization targets real frame times on a budget Android device and browser.
   - Replace synchronous `paginateAll()` on backward chapter turns and coalesce live Aa slider re-pagination
     (Ticket 2) — the highest-impact user-visible smoothness fix.
   - Split tall tables across pages by row (Ticket 3), unify locator offset clamping + bookmark re-anchoring
     (Ticket 4), and chunk large NDJSON decodes on Flutter Web (Ticket 5).
4. **Remaining Books epic features plug straight into this engine:**
   - `#4858` (hyphenation for justified text) feeds soft hyphens directly into `BookChapterPaginator` and
     `DocumentRunText` with no wire-format change.
   - `#4861` (in-reader brightness and warmth) layers over `BookReaderPage` without invalidating
     `BookPageLayoutKey`.
   - `#4879` (offline dictionary) attaches as one more action in `QuarkBookSelectionMenu`.
   - `#4920` (offline reading) can cache the exact same manifest JSON, NDJSON chapter streams, and raster images on
     the device, reusing `QuarkBookView` unchanged.

## Status of original Books epic tickets (#4819, #4821, #4822)

Most sub-tickets across the three core reading epics are already merged and require no rewrite under Option N:

- **#4819 (Read EPUBs in Quark):** 10 of 11 closed (`#4836`, `#4837`, `#4839`, `#4841`, `#4842`, `#4844`, `#4846`,
  `#4847`, `#4849`, `#4851`). Only **#4834** (this design doc) remains open.
- **#4821 (Make the page yours):** 6 of 8 closed (`#4853`, `#4854`, `#4856`, `#4859`, `#4863`, `#4864`). Open design
  tickets: `#4858` (hyphenation) and `#4861` (brightness and warmth).
- **#4822 (Bookmarks, highlights, notes, lookups, search):** 8 of 9 closed (`#4866`, `#4868`, `#4870`, `#4871`,
  `#4874`, `#4876`, `#4877`, `#4881`). Open design ticket: `#4879` (offline dictionary).

## Follow-up build tickets

Ordered by impact and dependency; all five build on the shipped native reader with no database migrations or breaking
API changes.

1. **`books: benchmark pagination on Moby-Dick and a 500 KiB chapter on low-end Android and web`** — **Size: S.**
   Add a repeatable benchmark harness (test or `tools/` script) that runs `BookChapterPaginator` over the actual
   `epubutil.WriteChapter` NDJSON for `moby-dick.epub` `spine[3]` (254 blocks, 138k chars) and a synthetic 500 KiB
   single-chapter fixture, recording first-page time, 95th-percentile chunk time, backward-turn `paginateAll()` pause,
   live font-size-scrub frame time, and RSS on a mid-range/low-end Android phone and in Chrome/Firefox web. Record
   the baseline numbers back into this doc.
   **Difficulty: standard (self-contained benchmark harness and real-device/web timing capture).**

2. **`books: eliminate synchronous pagination stalls on backward chapter turns and Aa slider scrubs`** — **Size: M.**
   Fix the three layout bottlenecks identified in `BookPagedView` and `BookChapterPaginator`:
   (a) pre-chunk chapter `N-1` eagerly in the background while on chapter `N` and, if the reader turns backward
   before `N-1` finishes, finish `N-1` in frame-budgeted chunks (showing a brief subtle placeholder only past a 100 ms
   threshold) or paginate backward from the last block instead of blocking the UI thread in `paginateAll()`
   (`book_paged_view.dart:869`, `:1431`);
   (b) coalesce live Aa slider drags (text size, margins, spacing) onto one layout per frame (or paginate only around
   the active block first, then backfill earlier pages in background chunks) instead of re-paginating pages `0..P`
   synchronously on every tick (`book_paged_view.dart:674`, `:1437`);
   (c) cache the `_MeasuredText` computed inside `_headingRunFits` (`book_chapter_paginator.dart:444`) so headings
   and their following paragraph are never laid out twice.
   Waits for Ticket 1's baseline so the speedup is verified.
   **Difficulty: hard (stateful incremental paginator invariants and frame-budget scheduling without breaking anchor
   stability).**

3. **`books: split tall tables across pages by row in paged mode`** — **Size: M.**
   Update `BookChapterPaginator._measureTableHeight` (`book_chapter_paginator.dart:870`) and `BookPageColumn`
   (`book_page_column.dart:191-206`) so a table taller than one page splits cleanly on row boundaries across
   consecutive `BookPageSlice`s (keeping horizontal scroll for wide tables and repeating header rows when present)
   instead of trapping multi-page reference tables inside a nested vertical scroll box on one page. Add widget tests
   for multi-page tables and locator round-tripping across table splits.
   **Difficulty: standard (well-scoped extension to `BookPageSlice`, paginator row-splitting, and widget tests).**

4. **`books: re-anchor bookmarks on replaced editions and align UTF-16 locator clamping`** — **Size: S.**
   **Built (#5447).**
   Extend `book_annotation_anchoring.dart` and `BookReaderController._resolveAnchorFor`
   (`lib/controllers/book_reader_controller.dart:2322`) so saved bookmarks use their existing 200-character `excerpt`
   to re-anchor when a book file is replaced with a revised edition (mirroring highlights), and fix
   `_charactersBefore` (`book_reader_controller.dart:3166`) to clamp UTF-16 `BookLocator.offset` against the block's
   UTF-16 text length rather than Go's rune count so non-BMP characters (emojis, rare CJK, math symbols) never skew
   chapter progress.
   **Difficulty: standard (focused logic change with unit tests for non-BMP text and revised-edition bookmarks).**

5. **`books: chunk large chapter NDJSON decoding on Flutter Web`** — **Size: S.**
   In `BookReaderService.chapter` (`lib/services/book_reader_service.dart:72`), `compute(_parseChapter, ...)` runs
   synchronously on the main thread on Flutter Web. On web, decode NDJSON lines in small time-sliced batches (e.g.,
   <= 6 ms per event-loop turn via `Future<void>.delayed(Duration.zero)`) when a chapter exceeds ~256 KiB so opening
   or pre-fetching a multi-megabyte chapter never drops web animation frames.
   **Difficulty: mechanical (straightforward web-only async line chunking with unit tests).**

## Open questions for the owner

1. **Stay on the native engine (Option N)?** Everything in #4819, #4821, #4822, and #4827 is already built on it,
   and neither `foliate-js` nor `flutter_readium` covers Linux cleanly. Confirm that Option N is accepted as the
   long-term renderer and that fixed-layout EPUBs remain a clear refusal screen (with Download / Open with…) rather
   than adding a separate WebView engine solely for fixed-layout books.
2. **Keep `{"chapter", "block", "offset"}` as the stored locator spelling?** Confirm we keep the shipped JSON field
   name `chapter` (matching existing `reading_state` and `book_annotations` rows) rather than renaming it to `spine`
   from the original #4834 draft.
3. **Prioritize the hardening tickets (Tickets 1–5)?** Confirm whether Tickets 1 and 2 (real-device benchmark and
   removing synchronous backward-turn / Aa-slider pagination stalls) should be filed and scheduled next before
   offline reading (#4920) and hyphenation (#4858).
4. **Accept `docs/design/book-reader.md` as the home for this doc?** Issue #4834 originally named
   `docs/architecture/book-reader.md`; this PR places it in `docs/design/book-reader.md` alongside the other design
   records (`household-handover.md`, `book-corrections.md`, `cad-converter.md`). Confirm whether a short pointer in
   `docs/architecture/README.md` is also wanted.
