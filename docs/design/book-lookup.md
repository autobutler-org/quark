# Looking up a word without leaving the book or the house

<!-- cspell:ignore epubutil fb2util mobiutil txtbookutil docreadutil iosemutil ratelimitutil dictutil dictpack reflowable Moby Queequeg Pequod Wiktextract Kaikki OEWN GCIDE FreeDict WikDict StarDict dictzip dicthtml qdict synsets morphy lemmatizer lemmatization UIReferenceLibraryViewController Siri interwiki guillemets allons häuser haus sqflite libsqlite3 lensfun map_packs MapPacks AccessLogger journald duckduckgo pdfrx -->

**Status: Proposed, not yet built** (#4879, part of #4822 under #4817). The owner delegated the tool choice ("if
there's existing tools to do this that's great"). This document evaluates offline, no-cloud dictionary sources, their
licenses, and per-language pack sizes; compares Quark-hosted dictionary packs against OS dictionaries and web search;
specifies how packs are stored and queried on the Quark and (optionally) on the phone; defines the "without leaving
the house" privacy boundary plus opt-in Wikipedia and translation behavior; walks through the lookup card UI and
offline experience in plain words; and lists numbered follow-up build tickets. No app code is changed in this pull
request.

## The decision in short

A reader who hits an unfamiliar word should be able to tap it, choose **Look up**, see a clear definition in a compact
card at the bottom of the page without losing their place, and know that **nothing about what they are reading leaves
their home — or is even visible to other accounts or admins on the same Quark.**

1. **Primary approach — Option A: compact dictionary packs on the Quark, downloaded once by an admin.** Mirroring
   Quark's existing offline map packs (`internal/photos/map_packs.go`, #4278), an admin installs English (or any other
   supported language) with one tap in **Settings > Maintenance > Keep it running**. The Quark downloads the pack once
   from GitHub Releases, verifies its size and SHA-256 checksum, and answers lookups in pure Go with zero runtime
   requests to any outside service.
2. **Data source — Wiktionary extracts via Kaikki / Wiktextract (CC-BY-SA 4.0).** Wiktionary covers everyday modern
   vocabulary, idioms, IPA pronunciations, 100+ languages, and explicit inflected-form mappings (`"running" -> "run"`,
   `"went" -> "go"`, `"children" -> "child"`), whereas Open English WordNet omits pronouns, prepositions, and other
   languages and GCIDE is GPLv3 and rooted in the 1913 Webster's dictionary. Packs live as separate data files under
   `<data dir>/dictionaries/` — never embedded in the binary — matching Quark's existing `lensfun` (CC-BY-SA 3.0)
   license boundary so Quark's Go and Dart code stays MIT.
3. **Storage and query format — one single-file `.qdict` pack (sorted index + 32 KiB gzip blocks), zero new
   dependencies.** Using Go's stdlib `compress/gzip` + `io.ReaderAt` and Dart's stdlib `dart:io` `RandomAccessFile` +
   `gzip`, the exact same ~15–30 MB file runs in < 1 ms on the Quark (with ~1–2 MiB RAM) **and** can be mirrored from
   the Quark onto a phone for airplane-mode offline reading (#4920) with zero new dependencies in `go.mod` or
   `pubspec.yaml` and without touching `.golangci.yml`'s SQLite driver ban.
4. **"Without leaving the house" — and invisible even inside the house.** By default, looking up a word makes zero
   external requests. To satisfy Epic #4822's rule (*"Nothing a reader marks or looks up is visible to another
   account, admins included"*), lookups use `POST /api/v1/books/dictionary/lookup` with a JSON body rather than a
   `GET ?word=...` query string — keeping queried words out of `serverutil.AccessLogger()` (`internal/server/server.go:1006`),
   reverse-proxy logs, and PostgreSQL.
5. **Plain-language lookup card modeled on `QuarkBookNoteSheet`.** Tapping **Look up** in `QuarkBookSelectionMenu`
   (in both EPUB/reflowable and PDF readers) opens a compact bottom sheet in the reader's own font and page colors
   showing the headword (plus `"Form of run"` when inflected), part of speech, the first 2–3 senses, and **More** to
   expand examples, remaining senses, and attribution.
6. **Wikipedia and translation are strictly opt-in.** **Search the web** (#4866) stays an explicit tap. An optional
   **"Open in Wikipedia"** button is off by default and only opens the browser when tapped — never fetched in the
   background. For translation, compact offline bilingual packs (e.g., `es-en`, `fr-en`, ~4–10 MB each) keep word
   translation 100% inside the house; an external browser translator link for full phrases is strictly opt-in and off
   by default.

## Context: what already exists on `origin/main`

Most of the surrounding reader UI, pack-installer plumbing, and license-boundary patterns are already shipped:

| Area | Already on `origin/main` | Where it lives |
| --- | --- | --- |
| **Selection menu (#4866, #4870, #4876)** | `QuarkBookSelectionMenu` + `buildBookSelectionActions` already build Highlight, Note, Copy, Search in book, **Search the web** (DuckDuckGo via `url_launcher`), and mobile Share — wired identically in EPUB/reflowable and PDF readers | `lib/utils/book_selection_actions.dart:84`, `packages/quark_widgets/lib/src/books/quark_book_selection_menu.dart`, `lib/pages/book_reader_page.dart:717`, `lib/pages/pdf_viewer_page.dart:612` |
| **Bottom-sheet reader popup (#4877)** | `QuarkBookNoteSheet` sits over the bottom of the page (`defaultMaxHeightFactor = 0.45`, `maxWidth = 600`) in the reader's `BookReaderStyle` font and palette without moving the text behind it | `packages/quark_widgets/lib/src/books/quark_book_note_sheet.dart`, `lib/widgets/book_reader/book_reader_body.dart:300` |
| **Book language metadata (#4836, #4839)** | `GET /api/v1/books/manifest` already emits `metadata.language` (BCP-47 or ISO-639 tag) for EPUB, MOBI/AZW3, and FB2; `GET /api/v1/books/details` emits `language` (`BookDetails.language`). `BookManifest.fromJson` just needs to parse it (shared with Read Aloud #4912) | `internal/books/reader.go:604`, `internal/books/metadata.go:170`, `lib/models/book_details.dart:33`, `lib/models/book_manifest.dart:34` |
| **Admin-installed offline packs (#4278)** | Offline map packs already use a GitHub Releases `catalog.json` (`https://github.com/autobutler-org/quark/releases/download/map-packs/catalog.json`), background `jobutil.Queue` streaming install, exact byte-size + SHA-256 verification, atomic `.staging-` swap under `<data dir>/`, `EventBus` refresh, and a Settings card under **Settings > Maintenance > Keep it running** | `internal/photos/map_packs.go:49`, `internal/photos/handlers_map_packs.go`, `lib/services/map_pack_service.dart`, `lib/widgets/settings/offline_map_section.dart`, `lib/widgets/settings/settings_updates_tab.dart:189` |
| **External CC-BY-SA data boundary (#4510)** | `lensfun` (CC-BY-SA 3.0) lives on disk outside the Go binary (never `//go:embed`) so Quark's source stays MIT, with an attribution row in **Settings > About > Data & Attributions** and disclosure in `docs/privacy-policy.md` | `docs/architecture/photo-edits.md:287`, `lib/widgets/settings/settings_about_tab.dart:144`, `docs/privacy-policy.md:104` |
| **Request logging & linter boundaries** | `internal/server/server.go:1006` mounts `serverutil.AccessLogger()` (logs paths and query strings, redacting only `?token=`). `.golangci.yml` restricts `modernc.org/sqlite` to the legacy migrator (`no-direct-sqlite-driver`) and allowlists `<data dir>` files (`no-direct-os-filesystem`) | `internal/server/server.go:1006`, `.golangci.yml:23`, `.golangci.yml:66`, `docs/architecture/multi-instance-audit.md:183` |
| **Offline book storage design (#4920)** | Plain files under `getApplicationSupportDirectory()/offline_books/` with iOS `excludeFromBackup` and Android Auto Backup XML exclusions, zero SQLite/native DB dependencies, web online-only in v1 | `docs/design/offline-books.md` |

## Decision 1: lookup architecture (Options A, B, and C)

Issue #4879 lays out three options. Comparing them against Quark's cross-platform and privacy goals makes the split
clear:

| Criterion | Option A: Dictionary packs on the Quark *(recommended)* | Option B: Device's built-in dictionary | Option C: "Search the web" only *(already shipped in #4866)* |
| --- | --- | --- | --- |
| **Platforms covered** | **Web, iOS, Android, Linux** — identical lookup card everywhere | **iOS only** (`UIReferenceLibraryViewController`). Android has no standard offline definition sheet (`ACTION_PROCESS_TEXT` only forwards to whatever third-party dictionary app happens to be installed). Web and Linux have none | All four (opens external browser) |
| **Privacy ("without leaving the house")** | **100% private.** Zero per-word requests leave the home; `POST` body stays out of server logs too | Private on iOS once Apple's system dictionaries are downloaded (Apple's full "Look Up" sheet includes Siri Knowledge web results; `UIReferenceLibraryViewController` itself stays local) | **Leaves the house.** Sends the selected word to DuckDuckGo on every tap |
| **Stays inside the book & matches reader theme** | **Yes.** Compact bottom card in the reader's font, size, and Paper/Sepia/Dark/Custom palette | **No.** Opens Apple's full modal sheet in iOS system styling, covering the page | **No.** Switches apps / opens a browser tab |
| **Works offline (flight / commute)** | **Yes** once mirrored onto the device alongside Offline Books (#4920); works on home LAN with no internet immediately | Works offline on iOS *only* if the user already downloaded that language in iOS Settings | **No** |
| **Setup cost** | One tap by an admin in Settings (~15–30 MB per language); zero storage on phones unless opted in | Zero setup for English on iOS; extra languages require iOS Settings | Already shipped |

### Recommendation: Option A, keeping Option C as an explicit fallback (and Option B optional at most)

- **Option A is the only option that works on all four Quark platforms** (Web, iOS, Android, Linux), matches the
  reader's typography and dark/sepia themes, keeps every word inside the house, and handles multilingual books
  consistently.
- **Option B (`UIReferenceLibraryViewController` on iOS) is at most an optional complement, not a replacement.** It
  cannot help Android, Web, or Linux readers, cannot render inside Quark's bottom card, and requires a Swift
  `MethodChannel`. If desired later (Ticket 7), it can appear as a quiet *"Use iPhone dictionary"* fallback button on
  iOS *only* when the Quark has no pack installed for the book's language. In v1, shipping Option A first avoids
  maintaining an iOS-only side path.
- **Option C ("Search the web") stays right where #4866 put it** — an explicit action in both the selection menu and
  the lookup card's footer for proper nouns, historical references, or words not in the dictionary. It never runs
  automatically.

## Decision 2: dictionary data sources, licenses, and pack sizes

### Comparing open, no-cloud dictionary sources

| Source | License | Languages | Coverage & quality | Inflections (`running -> run`) | Upstream size | Verdict |
| --- | --- | --- | --- | --- | --- | --- |
| **Wiktionary extracts via Kaikki / Wiktextract** | **CC-BY-SA 4.0** (dual-licensed with GFDL via Wiktionary) | **100+ languages** (full definitions for major languages + multilingual entries) | Modern everyday vocabulary, literary/archaic terms (important for classics like *Moby-Dick*), idioms, IPA pronunciation, and short example sentences | **Built-in:** Kaikki senses explicitly carry `form_of` and `alt_of` pointers across every language | Raw English JSONL is ~3.2–3.4 GB uncompressed (~500–535 MB `.gz`, ~1.8M senses); trimmed e-reader builds (`reader.dict` / StarDict) compress to **~15–30 MB** | **Recommended** |
| **Open English WordNet (OEWN)** (forked from Princeton WordNet 3.1) | **CC-BY 4.0 + Princeton WordNet License** (permissive, no share-alike) | **English only** | ~153k entries / ~120k synsets (Plus edition adds proper nouns). Omits closed-class words (pronouns, prepositions, articles, conjunctions); terse NLP-style glosses; no IPA | Partial: legacy `*.exc` irregular lists + English suffix rules only; no non-English coverage | ~9–11 MB compressed (`wn-lmf.xml.gz` / `-json.zip`); Plus ~10–12 MB | **Fallback only** (too narrow for a general book reader, English-only) |
| **GCIDE** (GNU Collaborative International Dictionary of English) | **GPLv3** | **English only** | ~130k headwords, heavily based on the 1913 Webster's dictionary; dated definitions and missing modern words | None built-in | ~15 MB `.tar.xz` / ~19 MB `.tar.gz` | **Rejected** (GPLv3 copyleft, English-only, dated definitions) |
| **FreeDict / WikDict** (Wiktionary bilingual pairs) | Varies per pair (**CC-BY-SA 3.0/4.0** for WikDict; mix of CC-BY-SA and GPL in FreeDict) | Dozens of bilingual pairs (`es-en`, `fr-en`, `de-en`, …) | Concise word-to-word translations, not full monolingual definitions | Varies by build (WikDict leverages Wiktionary forms) | **~1–10 MB** per typical pair (`es-en`, `fr-en` ~4 MB; huge `de-en` up to ~40 MB) | **Recommended for optional Phase 2 bilingual translation packs** (strictly filtering to CC-BY-SA pairs) |

### Why Wiktionary (Kaikki / Wiktextract) wins

1. **Books use real, messy language.** Readers tap words like *"whaling"*, *"whereupon"*, *"albeit"*, *"scrimshaw"*,
   *"queer"*, and *"ain't"* — plus foreign loanwords and modern slang. WordNet leaves out function words (prepositions,
   conjunctions, pronouns) and modern senses; GCIDE reads like 1913. Wiktionary covers both literary classics and
   contemporary fiction across dozens of languages from one unified schema.
2. **Multilingual inflections come for free.** Kaikki's Wiktextract JSONL marks inflected entries directly with
   `"form_of": [{"word": "run"}]` and `"tags": ["form-of", ...]`. Extracting those pairs into each pack's alias table
   solves English irregulars (`"went" -> "go"`, `"children" -> "child"`, `"better" -> "good"`) **and** Spanish,
   French, and German verb conjugations and noun declensions without shipping language-specific stemmers.
3. **License boundary is already proven in Quark.** Quark's `lensfun` database (`docs/architecture/photo-edits.md:287`)
   uses the exact same CC-BY-SA license family:
   - Dictionary packs are **separate downloadable data files** stored under `<data dir>/dictionaries/` — never
     committed to the Quark repository and never embedded with `//go:embed`.
   - Quark's Go backend and Flutter frontend remain **MIT-licensed**; they read the open `.qdict` schema at runtime.
   - Each `.qdict` pack is published under **CC-BY-SA 4.0** (matching Wiktionary and Kaikki's ShareAlike obligation),
     carries its source, license, license URL, and build date inside its header, displays *"Wiktionary · CC-BY-SA 4.0"*
     in the expanded lookup card, and adds an entry under **Settings > About > Data & Attributions** right below
     `lensfun` (`lib/widgets/settings/settings_about_tab.dart:144`).

### Estimated pack sizes per language (and honest measurement plan)

> **Honest verification note:** Issue #4879 asks for measured pack sizes. This docs-only session did not download
> multi-gigabyte Kaikki dumps or run a pack compiler locally; the figures below are **derived from documented
> upstream Wiktionary / `reader.dict` / StarDict compact builds** and trimmed-field size estimates. **Follow-up
> Ticket 1** builds the reproducible `.qdict` generator, runs it against real Kaikki snapshots for English, Spanish,
> French, and German, and records the exact measured byte counts, entry counts, and p95 lookup timings back into this
> table before any pack release is published.

When Kaikki's raw English JSONL (~3.3 GB uncompressed) is stripped to what a reading lookup card actually shows —
headword, part of speech, IPA pronunciation, concise glosses (capped at ~8–10 senses per POS), at most one short
example sentence per sense, up to 5 synonyms, and the `form_of` alias table (dropping full etymology paragraphs,
interwiki translations, audio URLs, rhyme tables, and wiki markup) — and block-compressed with gzip (32 KiB blocks),
target pack sizes are:

| Language | Code | Target compact `.qdict` size (estimated) | What's inside |
| --- | --- | --- | --- |
| **English** | `en` | **~18–30 MB** *(full)* / **~8–12 MB** *(concise, no examples)* | ~300k–500k lemmas + ~600k–900k `form_of` inflections, IPA, POS, concise senses |
| **German** | `de` | **~15–25 MB** | Lemmas + declension/conjugation aliases |
| **French** | `fr` | **~12–22 MB** | Lemmas + verb/agreement aliases |
| **Spanish** | `es` | **~10–18 MB** | Lemmas + conjugation/plural aliases |
| **Italian / Portuguese / Dutch** | `it`, `pt`, `nl` | **~8–15 MB** each | Lemmas + inflected-form aliases |
| **Japanese / Chinese** | `ja`, `zh` | **~12–25 MB** each | Readings (kana/pinyin) + senses (note: CJK selection passes the user-selected compound directly) |
| **Bilingual translation pair** *(Phase 2 opt-in)* | e.g. `es-en`, `fr-en`, `de-en` | **~4–10 MB** each | Concise word-to-word translations from WikDict/Wiktionary (CC-BY-SA) |

These sizes are tiny compared to Quark's existing offline map packs (hundreds of megabytes to gigabytes) and download
in 2–5 seconds over home broadband.

### Hosting and one-tap admin installation

Mirror `internal/photos/map_packs.go:49` directly:

- **Catalog URL:** `https://github.com/autobutler-org/quark/releases/download/dictionary-packs/catalog.json`
  (overridable via `QUARK_DICTIONARY_CATALOG_URL` for tests or self-hosted mirrors).
- **Build cadence:** Rebuilt periodically (e.g., quarterly or on demand) by a small standalone Go CLI tool in
  `tools/dictpack/` (Ticket 1) and uploaded as release assets alongside a verified `catalog.json` manifest with SHA-256
  checksums.
- **Catalog entry schema:**
  ```json
  {
    "id": "en",
    "name": "English",
    "nativeName": "English",
    "kind": "monolingual",
    "version": "2026-12-01",
    "url": "en-2026-12-01.qdict",
    "bytes": 24117248,
    "sha256": "...",
    "entries": 420000,
    "forms": 780000,
    "source": "Wiktionary (via Kaikki.org)",
    "license": "CC-BY-SA 4.0",
    "licenseUrl": "https://creativecommons.org/licenses/by-sa/4.0/"
  }
  ```
- **Admin UX (`Settings > Maintenance > Keep it running > Dictionaries`):** Placed directly beside `OfflineMapSection`
  (`lib/widgets/settings/settings_updates_tab.dart:189`). Lists installed languages at the top (with size, version,
  **Update** when newer, and **Remove**) and available languages below with a one-tap **Install** button (English
  listed first). Installing queues a `dictionary-pack-install` background job (`jobutil.Queue`), streams to a staging
  file beside the live pack, verifies exact byte length, SHA-256 checksum, and `.qdict` header, atomically renames it
  into place, and publishes `dictionary_packs_changed` on `EventBus`. Unlike map packs (which keep one active region),
  **an admin can install multiple language packs at once** for a multilingual household.
- **On-demand download vs. pre-bundled English:** Recommend **downloaded on demand** (one tap in Settings, or via a
  direct **Open Settings** button in the reader's missing-pack card for admins). That keeps Quark binaries, Docker
  images, and NixOS OTA closures lean and completely free of CC-BY-SA assets. (Confirmed in Open Question 2 in case
  the owner prefers English pre-installed on appliance images.)

## Decision 3: pack format, storage, and querying — Quark vs. phone

### Comparing pack file formats

| Criterion | Option F1: Single-file `.qdict` (sorted index + gzip blocks) *(recommended)* | Option F2: StarDict (`.ifo` + `.idx` + `.dict.dz` + `.syn`) | Option F3: Read-only SQLite (`.sqlite`) |
| --- | --- | --- | --- |
| **Go dependencies** | **Zero new dependencies** (`compress/gzip`, `encoding/binary`, `encoding/json`, `io.ReaderAt`) | Zero new dependencies, but custom binary parser + dictzip header parser + HTML/Pango stripper | **Blocked by `.golangci.yml`** (`no-direct-sqlite-driver` restricts `modernc.org/sqlite` to the legacy migrator) |
| **Dart / mobile dependencies (for offline books #4920)** | **Zero new dependencies** (`dart:io` `RandomAccessFile` + `gzip`) — same exact file runs on Quark and phone! | Pure Dart reader feasible, still has to parse 4 files and scrape HTML definitions | Requires adding `sqflite` + `sqflite_common_ffi` + native `libsqlite3` (explicitly rejected in `docs/design/offline-books.md`) |
| **Structured card rendering (POS, 2–3 senses, More, IPA)** | **Native.** Entries store clean structured JSON/fields (`pos`, `ipa`, `senses`, `examples`, `synonyms`) — zero HTML scraping | **Fragile.** StarDict bodies are arbitrary HTML/Pango/plain text that vary wildly across dumps; hard to slice reliably into "first 2–3 senses + More" | Native SQL columns |
| **Disk size & atomic swap** | **Smallest** (compressed blocks, single file = one atomic `os.Rename`) | Compact, but 3–4 separate files per language | **2–3× larger** on disk unless stored compressed (which defeats random-access queries) |
| **Server RAM on 2–4 GiB ARM SBC** | **~1–2 MiB per open pack** (small top-level prefix directory in memory; binary search reads <= 2 pages from disk) | ~2–5 MiB per pack | ~4–10 MiB SQLite page cache per pack |

### Inside a `.qdict` file (simple, boring, read-only)

A `.qdict` file is a single immutable binary file laid out for O(log N) lookup with zero full-file loading:

```text
[ 64-byte Header ]          magic "QDICT\x01", flags, metadata offset/len, index offset/len,
                            alias-index offset/len, block-table offset/len, entry count, form count
[ Metadata JSON ]           language code, version, build date, source, license, licenseUrl, attribution
[ Entry Index ]             sorted array of (utf8_key, block_id, offset_in_block, entry_len)
                            + tiny 4 KiB coarse stride directory (every 256th key) kept in RAM
[ Form-of Alias Index ]     sorted array of (utf8_form, target_entry_indices[])
                            + coarse stride directory kept in RAM
[ Gzip Entry Blocks ]       N independent gzip-compressed blocks (~16–32 KiB uncompressed each),
                            each holding ~40–80 compact JSON entry records
```

- **Lookup path (both Go and Dart):**
  1. Binary-search the in-memory coarse directory to narrow to a single 256-entry disk slice (~4–8 KiB).
  2. Read that slice via `io.ReaderAt` (Go) or `RandomAccessFile.setPosition` (Dart) and binary-search for the key.
  3. Read and `gzip`-decompress **one** compressed block (~6–12 KiB compressed -> ~24 KiB uncompressed) and slice out
     the entry's JSON record.
  4. Total cost: **2 small reads, < 1 ms on SSD/eMMC, < 2 ms on a budget phone, ~1–2 MiB RAM**.
- **Safety bounds:** Validate header offsets, cap decompressed block reads at 256 KiB, and reject corrupt files at
  install time and open time.

### Where packs live: Quark vs. phone

| Aspect | On the Quark (primary) | On the phone / native app (optional offline copy) | On the web |
| --- | --- | --- | --- |
| **Storage path** | `<data dir>/dictionaries/<lang>.qdict` (instance-local, outside `FilesDir` and outside user backups — same tier as `<data dir>/map-tiles/` in `docs/architecture/multi-instance-audit.md:183`; allowlisted in `.golangci.yml` beside `internal/photos/map_packs.go`) | `<appSupport>/offline_books/dictionaries/<lang>.qdict` (private app storage, excluded from iCloud and Android Auto Backup, matching `docs/design/offline-books.md`) | None (online-only in v1) |
| **How packs arrive** | Admin taps **Install** -> Quark downloads from GitHub Releases, checks SHA-256, atomically swaps | User opts in under `Settings > Device` -> app downloads `.qdict` **directly from the household's Quark** (`GET /api/v1/books/dictionaries/:lang/pack`, never from GitHub) | N/A |
| **Default phone storage** | N/A | **0 MB** (only downloaded if the user opts in for offline reading) | **0 MB** |
| **How lookups run** | `POST /api/v1/books/dictionary/lookup` (pure Go, < 1 ms server time, ~5–20 ms over LAN) | When a local `.qdict` is present, pure Dart queries it directly in < 2 ms (both offline and online!); otherwise calls the Quark | Calls the Quark over HTTP |

## Decision 4: "without leaving the house" — privacy guarantees & opt-in Wikipedia / translation

### What "without leaving the house" means in practice

1. **Zero per-word external network requests by default.** Tapping **Look up** talks only to your Quark (or your
   phone's local `.qdict` copy). No word, book title, author, or IP address is ever sent to Wiktionary, Apple, Google,
   DuckDuckGo, or AutoButler.
2. **Pack downloads reveal nothing about your books.** Just like offline map packs download by admin-chosen region name
   (never photo coordinates, `docs/privacy-policy.md:102`), dictionary packs download once by admin-chosen language
   code (never triggered automatically by opening a book in a new language). Phones mirroring a pack for offline use
   fetch it only from the household's Quark.
3. **Private even from admins and other household accounts (Epic #4822).** Epic #4822 states: *"Nothing a reader marks
   or looks up is visible to another account, admins included."*
   - **Why `POST /api/v1/books/dictionary/lookup` instead of `GET ?word=...`:** `internal/server/server.go:1006`
     attaches `serverutil.AccessLogger()`, which logs every request's path and query string (redacting only `?token=`).
     A `GET ?word=embolism` request would record looked-up words in Quark's server logs and any reverse proxy in front
     of it. Sending `{"word": "embolism", "lang": "en"}` in a **`POST` JSON body** keeps the queried word completely
     out of access logs.
   - **No lookup history stored anywhere on the Quark:** The server never writes looked-up words to PostgreSQL, never
     logs them via `slog`, and returns `Cache-Control: no-store`.
   - **Access control:** Available to any signed-in user with Books access (or any signed-in reader; no file path is
     sent in the lookup request so the server doesn't even learn *which* book the word came from!). Bounded by a
     generous per-account rate limit (e.g., 10 req/s, burst 30 via `ratelimitutil`).

### Wikipedia and translation as strict opt-ins

Some readers occasionally want an encyclopedia entry for a historical figure (*"Cromwell"*, *"Nantucket"*) or a
translation for a foreign phrase. Both must remain strictly opt-in so Quark's default privacy promise never erodes:

| Feature | Default state | How it works when enabled | Leaves the house? |
| --- | --- | --- | --- |
| **Local monolingual dictionary** (`en`, `es`, `fr`, …) | **On** (once admin installs a pack) | Queries the Quark's (or device's) `.qdict` pack | **Never** |
| **Offline bilingual word translation** (`es-en`, `fr-en`, … — Phase 2) | **Available when admin installs a bilingual pack** | Queries the bilingual `.qdict` pack on the Quark / device; card offers a *"Translate (ES → EN)"* tab or toggle | **Never** |
| **Search the web** (already shipped in #4866) | **Explicit tap only** | Opens DuckDuckGo (`bookWebSearchUri`, `lib/utils/book_selection_actions.dart:20`) in the external browser only when tapped | Only on explicit tap |
| **Open in Wikipedia** (opt-in) | **Off by default** (per-account / device Reader setting) | Adds an explicit **"Open in Wikipedia"** button in the lookup card footer (`https://<lang>.wikipedia.org/wiki/<term>` via `url_launcher`). **Never** fetches Wikipedia summaries automatically when opening the card | Only when enabled **and** explicitly tapped |
| **Open in translator** (opt-in, for full phrases/sentences) | **Off by default** (per-account / device setting; admin can also disallow external lookup links globally, matching the OpenStreetMap admin guard in `docs/privacy-policy.md:102`) | Adds an explicit **"Translate on the web"** button for multi-word selections (opening a user-configured or neutral web translator in the external browser). Never sends selected text automatically | Only when enabled **and** explicitly tapped |

Implementation PRs will also add a clear disclosure bullet for dictionary packs and opt-in external links in
`docs/privacy-policy.md` and `lib/pages/privacy_page.dart`.

## Decision 5: word forms, normalization, and language selection

### Making `"running"` find `"run"` across languages

1. **Input cleanup (client + server):**
   - Trim whitespace and strip leading/trailing punctuation, curly/straight quotes, guillemets, brackets, em-dashes,
     and trailing footnote superscripts (`"“whaling,”¹"` -> `"whaling"`).
   - Remove embedded soft hyphens (`U+00AD`, relevant once hyphenation #4858 lands).
   - Normalize Unicode to NFC, normalize typographic apostrophes (`’` -> `'`), and lowercase (`strings.ToLower`).
   - Reject queries longer than 128 UTF-8 bytes or 4 words (`400`) — accidental paragraph selections are not dictionary
     words.
2. **Three-step lookup resolution inside the `.qdict` reader:**
   - **Step 1 — Exact headword lookup:** Look up the normalized term in the Entry Index. This matches base lemmas
     (`"whale"`), idioms (`"make up"`), and words that carry their own standalone definitions (`"running"` as a noun
     or adjective).
   - **Step 2 — Pre-computed `form_of` alias table:** Look up the term in the Form-of Alias Index (built directly from
     Kaikki's `form_of` and `alt_of` records). This resolves `"running" -> "run"`, `"went" -> "go"`,
     `"children" -> "child"`, `"better" -> "good"`, `"fui" -> "ir"/"ser"`, `"allons" -> "aller"`, `"häuser" -> "haus"`
     with zero language-specific stemmers in Go or Dart.
     - *Smart merging:* If the exact word *only* had stub `"form of ..."` senses (e.g. `"whaled"` -> `"past tense of
       whale"`), follow the alias and display `"whale"` with a quiet header subtitle `"Form of whale"`. If the word has
       both rich standalone senses and a lemma (e.g. `"running"`), show the lemma `"run"` first with `"Form of run"`
       (or show its own top sense plus a one-tap `"See run"` link when distinct).
   - **Step 3 — Lightweight fallback (only on a miss):**
     - Strip English possessives (`"captain's"` -> `"captain"`, `"whalers'"` -> `"whalers"` -> `"whaler"`).
     - Try hyphen-to-space (`"well-known"` -> `"well known"`).
     - Try diacritic-folded match (helpful for OCR'd PDFs where `"café"` became `"cafe"`).

### Choosing the right language automatically

1. **Read the book's language (#4836):**
   - `GET /api/v1/books/manifest` already emits `metadata.language` (`internal/books/reader.go:604`) for EPUB,
     MOBI/AZW3, and FB2. Add `language` to `BookManifest` (`lib/models/book_manifest.dart:34`, shared with Read Aloud
     #4912).
   - For PDFs (`PdfViewerPage`), read `BookDetails.language` (`lib/models/book_details.dart:33`) when available.
   - Normalize tags to primary ISO-639-1 codes (`"en-US"`, `"en-GB"`, `"eng"` -> `"en"`; `"pt-BR"` -> `"pt"`; `"zh-Hant"`
     -> `"zh"`).
2. **Fallback chain when the book declares no language (e.g., `.txt` or untagged PDF/EPUB):**
   - (a) The reader's last manual dictionary-language pick for this book (saved locally for the session),
   - (b) the device's app locale (`Localizations.localeOf(context).languageCode`),
   - (c) the single installed pack on the Quark, if only one is installed.
3. **One-tap language switch in the card:** When more than one dictionary pack is installed on the Quark, the card
   header shows a small language pill (e.g. `EN`) that switches languages in one tap — handy when an English novel
   contains a French or Latin phrase, or when a book's metadata tag is wrong.

### What the card says when there is no pack for that language

- **If the reader is an admin:**
  > *"No English dictionary is installed on your Quark yet."*
  > Buttons: **Open Settings** (navigates to `Settings > Maintenance > Keep it running`) · **Search the web** *(plus
  > optional iOS **Device dictionary** if Ticket 7 is enabled)*
- **If the reader is a regular member (non-admin):**
  > *"No English dictionary is installed on your Quark yet. Ask your Quark admin to add English in Settings."*
  > Buttons: **Search the web** *(and if another pack is installed, the header language chip still lets them pick it)*

## Decision 6: the lookup UI in plain words

### In the selection menu (`QuarkBookSelectionMenu`)

`buildBookSelectionActions` (`lib/utils/book_selection_actions.dart:84`) already feeds `QuarkBookSelectionMenu` in both
`BookReaderPage` (`lib/pages/book_reader_page.dart:717`) and `PdfViewerPage` (`lib/pages/pdf_viewer_page.dart:612`):

- Add an optional `ValueChanged<String>? onLookUp` callback.
- Show **Look up** whenever the trimmed selection is **1 to 4 words and <= 60 characters** (covers single words,
  hyphenated words, phrasal verbs like `"give in"`, and short idioms, while staying out of the way when someone selects
  a whole paragraph to highlight).
- Action order in the floating menu: **Highlight**, **Note**, **Look up**, **Copy**, **Search in book**, **Search the
  web**, and (on iOS/Android) **Share**.

### The lookup card (`QuarkBookLookupSheet`)

Modeled directly on `QuarkBookNoteSheet` (`packages/quark_widgets/lib/src/books/quark_book_note_sheet.dart`) so
footnotes and word definitions feel like one cohesive reader:

- **Placement and styling:** Anchored at the bottom of the page (`defaultMaxHeightFactor = 0.45`, `maxWidth = 600` on
  wide screens), drawn in the reader's active `BookReaderStyle` font, size, and palette (Paper, Warm, Sepia, Sage,
  Slate, Night, or Custom). Opening the card never shifts or re-paginates the book behind it, keeping the selected word
  in view above. Dismiss by tapping **×**, pressing `Escape`, or tapping outside on the page.
- **Compact view (what appears first):**
  ```text
  ┌──────────────────────────────────────────────────────────┐
  │ run   /ɹʌn/                                 [EN]    [×]  │
  │ Form of run (from "running")                             │
  ├──────────────────────────────────────────────────────────┤
  │ verb                                                     │
  │ 1. To move quickly on foot, faster than a walk.          │
  │ 2. To operate or function, as a machine or program.      │
  │ 3. To manage or direct an organization or activity.      │
  │                                                          │
  │ [ More (14 senses) ]   [ Search in book ] [ Search web ] │
  └──────────────────────────────────────────────────────────┘
  ```
  - **Header:** Bold headword, muted IPA pronunciation when present, `"Form of <lemma>"` subtitle when matched via
    inflection, compact language chip (only when >= 2 packs are installed), and a >= 48 dp **×** close button.
  - **Body:** Part-of-speech heading(s) + the **first 2 to 3 senses** (plain, scannable numbered lines).
  - **Footer actions:**
    - **More** (shown when additional senses, examples, synonyms, or other parts of speech exist) — expands the card up
      to ~70% of the viewport height with smooth internal scrolling, revealing all parts of speech, remaining senses,
      short example sentences, synonyms, and a quiet attribution footer (*"Wiktionary · CC-BY-SA 4.0"*).
    - **Search in book** — jumps straight into in-book search (#4876) for that word (especially handy for recurring
      nautical terms, character names, or places).
    - **Search the web** — explicit browser handoff (#4866).
    - *(Opt-in only, hidden by default)* **Wikipedia** / **Translate** buttons when the user turned them on.
- **Word not found (e.g., `"Queequeg"` or `"Pequod"`):**
  > *"No entry for \"Queequeg\" in English."*
  > Buttons: **Search in book** · **Search the web** *(plus **Wikipedia** if opted in)*
- **Latency & accessibility:** Defer showing a loading spinner for 150 ms so typical 5–20 ms LAN lookups (and < 2 ms
  on-device lookups) appear cleanly without a loading flash. Every control meets the 48 dp touch-target minimum
  (#2605), announces cleanly to screen readers (#4914), and needs no animation under reduced motion.

## Decision 7: offline behavior

Lookup is designed to pair seamlessly with [Offline books](./offline-books.md) (#4920):

1. **Online (home LAN or Remote Access) — default, 0 MB on phone:**
   - Every client (Web, iOS, Android, Linux) sends `POST /api/v1/books/dictionary/lookup` to the Quark and gets a
     structured answer in ~5–20 ms. No internet connection is required on the Quark itself once the pack is installed.
2. **Offline without a local copy (Phase 1 / before opting in on device):**
   - If the Quark is unreachable (`isQuarkUnreachableError`), the card first checks a small in-memory recent-lookups
     cache for the current session; on a miss, it says plainly:
     > *"You're offline. Connect to your Quark to look up \"<word>\", or keep the English dictionary on this device in
     > Settings."*
     *(plus optional iOS **Device dictionary** if Ticket 7 is enabled).*
3. **Offline with an on-device dictionary copy (Ticket 5, native apps only):**
   - In **Settings > Device** (right beside `KeptBooksSetting` from #4920, hidden when `kIsWeb`), a reader can toggle
     **Keep dictionaries on this device** (off by default so phones spend 0 MB unless asked).
   - The app fetches the Quark's installed `.qdict` file directly from the Quark
     (`GET /api/v1/books/dictionaries/:lang/pack`, verified by SHA-256, respecting `isOnMeteredNetwork()` for packs
     >= 10 MB) into `<appSupport>/offline_books/dictionaries/<lang>.qdict` (excluded from iCloud and Android Auto
     Backup).
   - Whenever a local `.qdict` exists on the device, **Look up** reads it directly in pure Dart (`RandomAccessFile` +
     `gzip`) — answering in **< 2 ms** both on a flight and at home, with zero network calls.
   - When the Quark updates a pack's version, the app refreshes its local copy quietly on Wi-Fi. Signing out or
     removing the Quark cleans up the local dictionaries alongside offline books (`docs/design/offline-books.md`,
     Decision 8).
4. **Web:** Online-only in v1 (queries the Quark, matching `docs/design/offline-books.md` Decision 3).

## API sketch (for Tickets 2 and 5)

All routes mount under `internal/books` (user routes on the authenticated router; pack management on
`internal/server/routes.go`'s `adminGroup` with `RequireAdmin`), matching `internal/photos/routes.go` for map packs:

| Route | Auth | Purpose |
| --- | --- | --- |
| `POST /api/v1/books/dictionary/lookup` | Signed-in (Books access) | Body: `{"word": "running", "lang": "en"}` (no word in URL/logs; `Cache-Control: no-store`). Returns matched headword, `matchedFrom`, `lang`, `ipa`, grouped `entries[]` (`pos`, `senses[]`, `examples`, `synonyms`), `attribution`, or `found: false` / `packMissing: true`. |
| `GET /api/v1/books/dictionaries` | Signed-in | Lists installed packs on disk (language code, name, version, bytes, attribution) — disk-only, never touches the network. |
| `GET /api/v1/books/dictionaries/:lang/pack` | Signed-in (native offline sync, Ticket 5) | Streams `<lang>.qdict` with `ETag` / `X-Quark-SHA256` so phones mirror packs from the Quark over LAN without contacting GitHub. |
| `GET /api/v1/books/dictionaries/catalog` | **Admin only** | Fetches the remote `catalog.json` (30 s timeout, 1 MiB cap) and returns available packs alongside installed packs. `503` if catalog unreachable. |
| `POST /api/v1/books/dictionaries` | **Admin only** | Body: `{"packId": "en"}`. Queues a `dictionary-pack-install` job (`202 Accepted` + `jobId`), streams to staging, verifies size + SHA-256 + `.qdict` header, atomically swaps, emits `dictionary_packs_changed`. |
| `DELETE /api/v1/books/dictionaries/:lang` | **Admin only** | Removes an installed `.qdict` pack and emits `dictionary_packs_changed`. |

## Follow-up build tickets

Ordered in landing order so each pull request is focused, testable, and reviewable on its own; all attach to epic
#4822 (with Ticket 5 building on #4920).

1. **`tools: build compact .qdict dictionary pack generator from Kaikki/Wiktionary and measure per-language sizes`** — **Size: M.**
   *Waits for: nothing (data pipeline & real size verification).*
   Create a small standalone Go tool under `tools/dictpack/` that streams Kaikki / Wiktextract `.jsonl.gz` dumps,
   extracts lemmas, POS, IPA, concise senses, optional short examples, synonyms, and `form_of` / `alt_of` inflection
   aliases, and writes the single-file `.qdict` binary format (header + metadata + sorted entry/alias indexes + 32 KiB
   gzip blocks) plus a `catalog.json` manifest with exact byte sizes and SHA-256 checksums. Run it on real Kaikki
   snapshots for English, Spanish, French, and German, record the measured sizes, entry/form counts, and lookup
   latencies back into `docs/design/book-lookup.md`, and publish the initial `dictionary-packs` GitHub Release.
   **Difficulty: hard (binary format design, Kaikki schema edge cases across languages, and reproducible pack build).**

2. **`books: pure-Go .qdict reader, admin dictionary pack installer, and POST /api/v1/books/dictionary/lookup`** — **Size: M.**
   *Waits for: Ticket 1 (pack format finalized).*
   Add a pure-Go `.qdict` reader (`pkg/util/dictutil/` or `internal/books/dictionaries.go`) using only Go stdlib
   (`compress/gzip`, `io.ReaderAt`) with Unicode NFC/case normalization, `form_of` resolution, and possessive/diacritic
   fallback; add the catalog fetcher and background `dictionary-pack-install` job mirroring
   `internal/photos/map_packs.go` (allowlisting `<data dir>/dictionaries/` in `.golangci.yml` and updating
   `docs/architecture/multi-instance-audit.md`); mount `POST /api/v1/books/dictionary/lookup` (verifying in tests that
   queried words never appear in `serverutil.AccessLogger` or `slog`), `GET /api/v1/books/dictionaries`, and admin
   catalog/install/delete routes. Include unit and HTTP integration tests using a tiny synthetic `.qdict` fixture.
   **Difficulty: hard (binary reader bounds safety, atomic pack swap, and no-log privacy guarantees).**

3. **`books: add QuarkBookLookupSheet and Look up action in EPUB and PDF readers`** — **Size: M.**
   *Waits for: Ticket 2.*
   Parse `metadata.language` in `BookManifest` (`lib/models/book_manifest.dart`), add `BookDictionaryService` calling
   `POST /api/v1/books/dictionary/lookup` and `GET /api/v1/books/dictionaries`, build `QuarkBookLookupSheet` in
   `packages/quark_widgets/lib/src/books/` modeled on `QuarkBookNoteSheet` (headword, `"Form of …"`, IPA, language
   pill, POS + first 2–3 senses, **More** expansion with attribution, **Search in book**, **Search the web**, not-found
   state, and admin vs. member missing-pack states), and wire **Look up** (shown for 1–4 word / <= 60 char selections)
   into `buildBookSelectionActions` (`lib/utils/book_selection_actions.dart`), `BookReaderPage`, and `PdfViewerPage`.
   Add widget tests across light/sepia/dark palettes and keyboard/screen-reader states.
   **Difficulty: standard (well-scoped Flutter widget, service, and reader integration following `QuarkBookNoteSheet`).**

4. **`settings: admin Dictionaries pack manager in Settings > Maintenance and attribution/privacy disclosures`** — **Size: S.**
   *Waits for: Ticket 2.*
   Add `DictionariesSection` and `DictionariesController` mirroring `OfflineMapSection` / `OfflineMapController` under
   **Settings > Maintenance > Keep it running** (`lib/widgets/settings/settings_updates_tab.dart`), supporting multiple
   installed languages, one-tap install with job progress bar, update, and remove; add the Wiktionary / Kaikki
   CC-BY-SA 4.0 row in **Settings > About > Data & Attributions** (`lib/widgets/settings/settings_about_tab.dart`)
   beside `lensfun`; and update `docs/privacy-policy.md` and `lib/pages/privacy_page.dart`.
   **Difficulty: standard (follows the shipped `OfflineMapSection` and `lensfun` attribution patterns directly).**

5. **`books: optional on-device .qdict offline lookup synced from the Quark`** — **Size: M.**
   *Waits for: Tickets 2 and 3, and Offline Books storage foundation (#4920).*
   Add `GET /api/v1/books/dictionaries/:lang/pack` streaming `.qdict` files with `ETag`/SHA-256; build a pure-Dart
   `.qdict` reader (`dart:io` `RandomAccessFile` + `gzip`, zero new dependencies); add **Dictionaries on this device**
   (off by default) under **Settings > Device** storing packs in `<appSupport>/offline_books/dictionaries/` (excluded
   from cloud backups, respecting Wi-Fi guards and cleared on sign-out); and wire `BookDictionaryService` to query
   local packs directly before falling back to the Quark.
   **Difficulty: standard (pure-Dart binary reader mirroring Ticket 2's Go reader plus `OfflineBookStore` wiring).**

6. **`books: opt-in Wikipedia and Translate external links plus offline bilingual dictionary packs`** — **Size: S.**
   *Waits for: Tickets 3 and 4.*
   Add per-account/device opt-in toggles (off by default) for **"Show Wikipedia link in Look up"** and **"Show
   Translate link"** (with an optional admin disable toggle matching OpenStreetMap tiles), wire explicit browser-only
   handoff buttons in `QuarkBookLookupSheet` (zero background requests), and support bilingual `.qdict` packs
   (`kind: "bilingual"`, e.g. `es-en`, `fr-en`) from the same catalog and lookup sheet.
   **Difficulty: standard (settings toggles, explicit URL launchers, and bilingual pack display in the lookup card).**

7. *(Optional, pending owner sign-off)* **`books: optional iOS system dictionary fallback when no Quark pack is installed`** — **Size: S.**
   *Waits for: Ticket 3.*
   Add a small Swift `MethodChannel` exposing `UIReferenceLibraryViewController.dictionaryHasDefinition` / modal
   presentation on iOS, surfaced only as a secondary *"Device dictionary"* button in the missing-pack card when the
   Quark has no pack for the book's language.
   **Difficulty: mechanical (small iOS-only platform channel behind a fallback button).**

## Open questions for the owner

1. **Confirm Option A (Quark-hosted `.qdict` packs from Wiktionary/Kaikki under CC-BY-SA 4.0)?** Confirm we use
   Wiktionary/Kaikki extracts in the single-file `.qdict` format (zero new Go or Dart dependencies, external data
   boundary matching `lensfun` and `map-packs`) rather than Open English WordNet, StarDict, or SQLite.
2. **Download English on demand vs. pre-install English on Quark appliances?** This design recommends one-tap admin
   install in **Settings > Maintenance** (matching offline map packs) so Quark binaries, Docker images, and NixOS OTA
   closures stay small and free of CC-BY-SA data. Confirm whether English should stay on-demand or ship pre-installed
   on appliance images.
3. **Skip iOS `UIReferenceLibraryViewController` (Option B / Ticket 7) in v1, or include it as a missing-pack fallback?**
   Option A already covers iOS cleanly with Quark's own themes; confirm whether Ticket 7 is worth maintaining an
   iOS-only channel for the no-pack case.
4. **Confirm the opt-in model for Wikipedia and translation:** both **off by default**, opening external links only on
   explicit tap (never automatic background fetches), alongside optional offline bilingual packs (`es-en`, `fr-en`,
   etc.) on the Quark.
5. **Confirm on-device `.qdict` mirroring (Ticket 5) for offline reading (#4920):** opt-in per device (0 MB by
   default), downloaded directly from the household's Quark so lookups keep working on a flight without ever contacting
   GitHub from a phone.
