# Offline books: keeping books on this device

<!-- cspell:ignore epubutil fb2util mobiutil txtbookutil docreadutil iosemutil cbzutil pdfrx PDFium CanvasKit sqflite isar objectbox libsqlite3 unrar ENOSPC OPFS OPDS reflowable Moby NSURLIsExcludedFromBackupKey webtoon -->

**Status: Proposed** (#4920, part of #4832 under #4817). The owner delegated the tool choice; this pull request adds
the design document only and changes no app code. The [open questions](#open-questions-for-the-owner) at the end
record what still needs the owner's sign-off before the implementation tickets are filed and attached to #4832.

## The decision in short

A person boarding a flight or stepping onto a train with no signal should be able to open Books, pick up a book they
saved ahead of time, read as usual, and trust that their page, highlights, notes, and reading time will catch up with
their Quark once they reconnect.

1. **Tap *Keep on this device*, then read anywhere.** Any book's menu (and **About this book**, and the reader's
   **More** menu) offers **Keep on this device**. Saved books carry a small mark on their cover or row, and a
   **Downloaded** filter in Books lists them.
2. **Store what each reader actually draws, in private app storage.** Reflowable books (EPUB, Kindle, FictionBook,
   plain text) save the exact manifest, chapter block streams, and pictures from Quark's native reader
   ([How Quark renders a book](./book-reader.md)). PDFs save the `.pdf` file itself for `pdfrx`. Comics (CBZ, CBR,
   CB7, CBT) save their comic manifest and page images. Everything lives as plain files in the app's private support
   directory — never in OS cache folders that iOS or Android can wipe before a flight, and always excluded from iCloud
   and Google Drive backups.
3. **Sync quietly on reconnect, with no lost highlights or double-counted time.** Your reading place resolves by newest
   timestamp (extending #4849), bookmarks and highlights merge by client UUID with server tombstones so offline
   deletions stick (closing the gap in #4868), and reading time adds up in idempotent chunks per local day (hardening
   #4918).
4. **Honest limits, never silent eviction.** Downloaded books stay until you remove them. A configurable soft limit
   (default **2 GiB**) warns before a new download rather than deleting a book you already kept. Automatic removal of
   finished books is **off by default**, with an optional Settings rule. Signing out removes that account's downloaded
   books from the device.
5. **Native apps first; web stays online-only in v1.** iOS, Android, Linux, macOS, and Windows share one plain-file
   implementation with zero new dependencies. The web app stays online-only in v1 because a browser cannot even boot
   Flutter Web without a full offline PWA Service Worker; the storage interface stays platform-abstracted so web can
   plug in later.

## Context: what already exists on `origin/main`

Quark already has several on-device caches and offline stores across Feeds, Photos, Files, Music, and Books. Designing
offline books alongside them lets us reuse proven patterns and close four concrete sync gaps that already exist in
the reading API.

| Area | What exists today | What offline books reuse — and what differs |
| --- | --- | --- |
| **Feed reader offline cache** (`lib/services/feed_offline_cache.dart`, `lib/controllers/feed_state_controller.dart`, `lib/widgets/feeds/feed_offline_banner.dart`, #3716, #3719) | Stores up to 200 sanitized articles and a pending read/starred queue in `SharedPreferences`, strictly scoped by `host + username` and capped at 4 MiB JSON. Shows a quiet banner with queued count and **Retry** when offline. | **Reuse:** host+account scoping (`quarkAccountScope`), durable offline queue + reconnect flush, and the quiet offline banner pattern. **Why books cannot use `SharedPreferences`:** `SharedPreferences` loads and rewrites one whole JSON blob in RAM and caps out at a few megabytes; a single illustrated EPUB, PDF, or manga volume runs 50–300 MB and must live as streamed files on disk. |
| **Photos & kept albums** (`lib/services/photo_disk_cache.dart`, `lib/services/photo_disk_store_io.dart`, `lib/controllers/kept_albums_controller.dart`, `lib/utils/backup_exclusion.dart`, `lib/utils/metered_network.dart`, `lib/widgets/settings/kept_albums_setting.dart`, #4221, #4222, #4522) | Keeps pinned album photos outside cache LRU eviction, excludes iOS folders from iCloud (`org.autobutler.quark/backup_exclusion`), guards mobile data (`isOnMeteredNetwork`), listens to `EventsService` and app resume, wipes on sign-out (`auth_service.dart:1832`) and host removal (`app_settings.dart:2160`), and hides on web (`kIsWeb`). | **Reuse:** backup exclusion channel, metered-network check, event/lifecycle sync triggers, sign-out wipe, `Settings > Device` placement, and "device" copy rule (#4522). **What differs:** `PhotoDiskStore` puts bytes in `getTemporaryDirectory()`, which iOS and Android may silently purge under storage pressure; explicitly kept books must live in `getApplicationSupportDirectory()` so a flight never starts with missing books. |
| **Files & backup ledgers** (`lib/controllers/file_browser_cache.dart`, `lib/utils/listing_snapshot_store_io.dart`, `lib/services/phone_backup_ledger_io.dart`, #1781) | Writes scoped JSON files in `getApplicationSupportDirectory()` atomically via `.tmp` + rename, and clears them immediately when `sessionTokenNotifier` changes. | **Reuse:** atomic `.tmp`-then-rename metadata writes in `getApplicationSupportDirectory()` and immediate scope-change cleanup. |
| **Music & audiobooks** (`lib/services/play_queue_store.dart`, `lib/services/playback_position_service.dart`, `lib/pages/audiobook_player_page.dart`, #4764, #4932) | Music has **no** offline audio file cache yet — only a scoped play queue in `SharedPreferences` and server-side playback positions/bookmarks. Audiobooks already appear in Books (`Book.isAudiobook`). | **Implication:** Offline books should not block on building an offline audio engine first; audiobooks fit cleanly as a follow-up slice (Ticket 7) once the book store is in place. |
| **Books reading place, marks & time** (`lib/services/reading_place_store.dart`, `lib/controllers/book_reader_controller.dart`, `lib/controllers/reading_annotations_mixin.dart`, `lib/controllers/reading_time_tracker.dart`, `internal/reading/`) | `ReadingPlaceStore` already caches up to 500 books' places with `pendingSync` and compares timestamps on open (#4849). `book_annotations` already uses client-generated UUIDs (#4868). `ReadingTimeTracker` already queues daily seconds in `SharedPreferences` and chunks sends to 600 s (#4918). | **Four real gaps found in audit:** (1) `PUT /api/v1/reading` stamps server `now()` unconditionally — a stale offline push can overwrite a newer online read; (2) `PdfReaderController` and `ComicReaderController` do not use `ReadingPlaceStore` yet; (3) `book_annotations` hard-deletes rows with no tombstones or LWW timestamp guard, and `ReadingAnnotationsMixin` rolls back after 3 retries instead of queueing offline; (4) `ReadingTimeTracker`'s pending key is not scoped by host+account, only flushes while a book is open, and `POST /reading/time` has no retry idempotency key. |

## Decision 1: what is stored on the device

Books in Quark fall into four format families. The right thing to store on the device is whatever each shipped reader
actually consumes, so Quark never has to maintain a second set of book parsers in Dart.

### Reflowable text books (EPUB, Kindle MOBI/AZW3/AZW, FictionBook FB2/FBZ, plain text TXT)

| Option | What is stored | Trade-offs |
| --- | --- | --- |
| **Option S1: Rendered book bundle** *(recommended)* | `manifest.json` (`GET /books/manifest`), every chapter's NDJSON block stream (`GET /books/chapter`), every referenced raster picture (`GET /books/part`), plus `cover.jpg` and `meta.json`. | **For:** Matches the native engine in [How Quark renders a book](./book-reader.md). Zero Dart EPUB/MOBI/FB2/CSS parsers; untrusted container bytes never touch the phone (preserving #4817 Principle 6); chapter locators (`chapter`, `block`, `offset`) are byte-for-byte identical online and offline; NDJSON is often smaller than raw XHTML (`moby-dick.epub` `spine[3]` is 158.2 KiB NDJSON vs 160.0 KiB XHTML); offline in-book search can scan the local NDJSON files directly. **Against:** Requires one request per chapter and picture during download (bounded to 2 concurrent so the home server's `iosemutil.Decode` semaphore stays responsive). |
| **Option S2: Raw original file** | The `.epub`, `.mobi`, `.azw3`, `.fb2`, or `.txt` file as stored on the Quark. | **For:** Single HTTP download. **Against:** Forces re-implementing four Go parsers (`epubutil`, `mobiutil`, `fb2util`, `txtbookutil`) plus `docreadutil`'s XHTML/CSS sanitizer in Dart, moves the untrusted-file attack surface onto every phone, and risks subtle locator drift between Go and Dart block indices. |
| **Option S3: Hybrid** (raw EPUB, rendered bundle for other formats) | Raw `.epub` parsed in Dart; NDJSON bundles for MOBI/FB2/TXT. | **Against:** Still requires writing and maintaining a full Dart EPUB + XHTML + CSS sanitizer and splits the reader into two code paths. |

**Recommendation: Option S1.** During download, the client reads `manifest.json`, fetches chapters `0..N-1`, scans
each chapter's `QuarkDocumentImage` blocks (plus `manifest.coverPart`) for unique `part` identifiers, and downloads
each referenced picture via `GET /api/v1/books/part`. No new backend download endpoint is needed for reflowable books.

### PDFs (`.pdf`)

**Store the original `.pdf` file (`book.pdf`), plus `cover.jpg` and `meta.json`.** Quark already renders PDFs on the
device with `pdfrx` (`^3.0.0`, backed by bundled PDFium). Today `PdfViewerPage` opens `PdfViewer.uri(...)` using HTTP
byte ranges; for a downloaded PDF, it opens `PdfViewer.file(localPath)` instead. Outline, page thumbnails, text
selection, margin trim, dark/sepia recoloring, highlights, and on-device search already run locally inside `pdfrx`
with zero network calls.

### Comics (`.cbz`, `.cbr`, `.cb7`, `.cbt`)

| Option | What is stored | Trade-offs |
| --- | --- | --- |
| **Option C1: Comic manifest + page images** *(recommended)* | `comic_manifest.json` (`GET /books/comic`) plus each raster page image `pages/<index>.<ext>` (`GET /books/comic/page`), plus `cover.jpg` and `meta.json`. | **For:** Works identically for **all four** comic formats (`.cbz`, `.cbr`, `.cb7`, `.cbt`) with zero Dart RAR/7z/TAR libraries; keeps server-side archive bomb checks, password checks, and `maxPageBytes` caps on the Quark; plugs directly into `ComicReaderController`'s injected `loadManifest` and `loadPageBytes` callbacks. **Against:** One HTTP request per page during download (typically 20–200 requests, quick over Wi-Fi; a single-bundle endpoint can be added later if needed). |
| **Option C2: Raw `.cbz` archive** | The original `.cbz` file, unzipped on demand in Dart. | **For:** One HTTP request. **Against:** Only works for ZIP (`.cbz`) — `.cbr` (RAR) and `.cb7` (7z) still need native C unpackers or fallback to C1 — and exposes the phone to hostile zip entries. |

**Recommendation: Option C1.** One code path for every comic format Quark supports, with zero new dependencies.

### Shared data stored beside every downloaded book

Regardless of format, every kept book folder holds three small companion files:

- **`meta.json`**: The `Book` listing record (title, authors, series, series number, format, drive serial, `relPath`,
  file `size`, file `mtime`, `coverVersion`), download timestamp, total on-disk `bundleBytes`, and `status`
  (`downloading`, `ready`, `stale`).
- **`cover.jpg`**: A pinned copy of the book's cover thumbnail. Today `BookCoverImage` reads through
  `ThumbnailCacheManager`, a bounded LRU cache that can evict covers while offline; keeping a small copy inside the
  book's folder guarantees offline shelves always show real covers.
- **`annotations.json`**: The reader's latest synced bookmarks, highlights, and notes for this book, so opening the
  book offline shows every existing highlight on the page and populates the Notebook.

### Audiobooks (`.m4b` and folder audiobooks, #4932)

Audiobooks already appear in Books (`Book.isAudiobook`), but they are 200 MB–2 GB per title, play through `media_kit`,
and track progress and bookmarks through `/api/v1/playback` rather than `/api/v1/reading`. **Recommendation:** leave
audiobooks out of v1 (do not show **Keep on this device** on audiobooks yet) and add them in follow-up Ticket 7,
sharing the same on-device store layout and aligning with future offline Music support.

## Decision 2: where it lives and which storage tools to use

### Private app storage, protected from OS purges and cloud backups

Downloaded books must satisfy three promises at once: **private to Quark** (never dropped into shared Downloads or
media galleries), **never silently deleted by the OS before a trip**, and **never uploaded to iCloud or Google Drive
backups** (which breaks Quark's self-hosted privacy promise and wastes cloud backup quota).

- **Do not use `getTemporaryDirectory()` / OS Caches.** `PhotoDiskCache` uses `getTemporaryDirectory()` because a
  photo cache can be re-fetched if iOS or Android clears caches under storage pressure. A book a person explicitly
  saved for a flight must not vanish at the airport gate.
- **Use `getApplicationSupportDirectory()` with backup exclusion:**
  - **iOS / macOS:** `Library/Application Support/offline_books/...`, marked with `NSURLIsExcludedFromBackupKey` via
    the existing `excludeFromBackup(root.path)` helper (`lib/utils/backup_exclusion.dart`,
    `ios/Runner/AppDelegate.swift`).
  - **Android:** `files/offline_books/...` inside the app's private internal directory, excluded from Android Auto
    Backup by adding `android:dataExtractionRules` (`res/xml/data_extraction_rules.xml`) and `android:fullBackupContent`
    (`res/xml/backup_rules.xml`) excluding `<exclude domain="file" path="offline_books"/>`. (Today
    `android/app/src/main/AndroidManifest.xml` has no backup exclusion rules, so adding them ensures books never reach
    Google Drive Auto Backup.)
  - **Linux / Windows:** `$XDG_DATA_HOME/quark/offline_books/...` and `%APPDATA%/.../offline_books/...` via
    `getApplicationSupportDirectory()`.

### On-disk layout

```text
<appSupport>/offline_books/
  <scopeHash>/                         # sha256(activeHost + "\0" + username)
    index.json                         # all kept books for this Quark + account (atomic .tmp -> rename)
    sync_queue.json                    # durable pending annotation & finished-state mutations (atomic)
    <bookId>/                          # sha256(deviceSerial + "\0" + canonicalRelPath)
      meta.json                        # Book listing snapshot, (size, mtime, coverVersion), bundleBytes
      cover.jpg                        # pinned cover thumbnail (optional)
      annotations.json                 # cached bookmarks, highlights, and notes
      manifest.json                    # [reflowable] GET /books/manifest body
      chapters/                        # [reflowable] 0.ndjson, 1.ndjson, ...
      parts/                           # [reflowable] <sha256(part)>.bin
      book.pdf                         # [PDF] streamed original PDF
      comic_manifest.json              # [comic] GET /books/comic body
      pages/                           # [comic] 0.jpg, 1.png, ...
    <bookId>.staging/                  # in-progress download or update; atomically swapped on completion
```

### Real tool options compared

| Option | Packages | Trade-offs |
| --- | --- | --- |
| **Option T1: Plain files via `path_provider` + `dart:io` + atomic JSON index** *(recommended)* | Already in `pubspec.yaml` (`path_provider`, `crypto`); **zero new dependencies**. | **For:** Identical Dart code on Android, iOS, Linux, macOS, and Windows; matches `IoListingSnapshotStore` and `FilePhoneBackupLedger`; atomic staging directories (`rename`) make partial downloads impossible to expose; exact storage accounting is a direct sum of written file sizes; deleting a book or wiping on sign-out is one recursive directory delete. **Against:** Index lookup is in-memory over JSON (trivial for 1–1,000 kept books, < 200 KiB JSON). |
| **Option T2: `sqflite` / `drift` SQLite index + plain files** | Needs `sqflite` + `sqflite_common_ffi` + native `libsqlite3` on Linux/Windows. | **For:** Relational queries over metadata. **Against:** Heavy native desktop setup and schema migrations on the client for an index that typically holds 5–50 kept books; book payloads still have to live as files anyway (`pdfrx`'s `PdfViewer.file` needs a file path). |
| **Option T3: `flutter_cache_manager` (`PhotoDiskStore`)** | Already in `pubspec.yaml`. | **For:** Reuses photo cache wrapper. **Against:** Designed for flat single-blob LRU caches in `getTemporaryDirectory()`; cannot group a 40-chapter + 80-image book bundle into one atomic unit that downloads, verifies, sizes, and deletes cleanly. |
| **Option T4: `hive` / `isar` / `objectbox`** | New third-party package + code generation. | **Against:** Adds a heavy dependency with no advantage over plain files + atomic JSON for a small catalog of kept books. |

**Recommendation: Option T1.** Zero new dependencies, works identically on all five native platforms, and matches the
repository's existing file-based persistence style (`IoListingSnapshotStore`, `FilePhoneBackupLedger`).

## Decision 3: platforms (and why web differs)

- **iOS & Android:** Primary target. Full offline download, reading, search, annotations, reading time, and Settings
  management, with metered-network prompts and backup exclusions.
- **Linux, macOS, Windows:** Same `dart:io` implementation works out of the box with no extra platform code, letting
  laptop users keep books for travel just like phones and tablets.
- **Web — three real options:**

| Option | How it works | Trade-offs |
| --- | --- | --- |
| **Option W1: Online-only on web in v1** *(recommended)* | Hide **Keep on this device**, the **Downloaded** filter, and the Settings section when `kIsWeb` (exact same policy as `PhotoDiskCache` and `KeptAlbumsSetting`). Keep `ReadingPlaceStore` and pending reading time in `SharedPreferences` (`localStorage`) for brief drops while a tab stays open. | **For:** Honest with users — today Quark Web has no offline Service Worker, so opening the URL with no network fails before Flutter even boots (HTML, JS, CanvasKit WASM, and `pdfrx` WASM are all fetched over HTTP). Avoids Safari's 7-day storage eviction, silent browser quota evictions, and leaving household books cached on shared computers. **Against:** People reading only in a browser cannot save books offline yet (they can still use **Download** for a copy, or install the native Quark app). |
| **Option W2: Browser OPFS / IndexedDB + offline PWA Service Worker** | Store bundles in the Origin Private File System (via `package:web`) and add a custom Service Worker caching the app shell, CanvasKit WASM, and `pdfrx` WASM ahead of time. | **For:** Enables offline reading in Chrome/Edge/installed Safari PWAs. **Against:** Turning Quark Web into a full offline PWA is a large cross-app project (asset versioning, auth/session handling offline, cache busting on Quark upgrades), and Safari still evicts non-installed site data after 7 days and disables OPFS in private browsing. |
| **Option W3: Browser `CacheStorage` for API responses only** | Cache `/books/*` responses in browser Cache API without an app-shell Service Worker. | **Against:** Misleading — works only if the reader never closes or reloads the tab while offline; closing the tab on a plane loses access until reconnect. |

**Recommendation: Option W1 for v1.** Keep `OfflineBookStore` behind a conditional import (`offline_book_store_io.dart`
/ `offline_book_store_web.dart` no-op stub, matching `photo_disk_store` and `listing_snapshot_store`) so an OPFS + PWA
Service Worker implementation can plug in cleanly later if web offline becomes a dedicated epic.

## Decision 4: downloading, removing, and what the user sees

### Plain-language labels and visual cues

Matching `KeptAlbumsText` (`lib/utils/kept_albums_text.dart`, #4522 — which uses *"device"* rather than *"phone"* so
tablets and laptops read naturally), every screen uses consistent, plain wording:

- **Book menu / About this book / Reader More menu:** **Keep on this device** (when not downloaded), **Cancel
  download** (while downloading), and **Remove from this device** (once downloaded).
- **On each book cover or list row:** A subtle downloaded mark (small check-circle / offline-pin badge) when ready, or
  a compact progress ring while downloading. Tapping the badge or opening **About this book** shows *"Saved on this
  device · 14.2 MB"* (or *"Saved on this phone"* on phones — see Open Question 4).
- **Books filter bar (`QuarkBookFilterBar`):** A **Downloaded** chip alongside reading status and format filters,
  listing every book ready on this device.

### How a download runs

1. **Pre-flight checks:** Verify the book is not already queued, is a supported format, and fits within the user's
   storage cap (Decision 7) and device free space (leaving at least 200 MiB headroom).
2. **Mobile data guard:** Check `isOnMeteredNetwork()` (`lib/utils/metered_network.dart`). Small books (< 10 MiB — most
   EPUB/FB2/TXT novels) download right away so a reader at an airport gate is not blocked. Larger books (>= 10 MiB —
   illustrated EPUBs, PDFs, comics) ask once: *"Download over mobile data (48 MB)?"* with **Download now** and **Wait
   for Wi-Fi**, unless the user enabled *"Download large books over mobile data"* in Settings.
3. **Atomic staging & resumable fetch:** Write all files into `<bookId>.staging/`:
   - Fetch the book's cover (`cover.jpg`), current `ReadingState`, and `List<ReadingAnnotation>` (`annotations.json`)
     first so existing progress and highlights come along.
   - Stream chapters/parts (at most **2 concurrent requests** so downloading a 50-chapter book never saturates the home
     server's `iosemutil.Decode` semaphore) or stream `book.pdf` directly to a file sink (never holding a 200 MB PDF in
     RAM).
   - If the connection drops partway through (e.g., chapter 12 of 30), keep completed chapter/page files in
     `.staging/` and retry with backoff and on reconnect, resuming at chapter 13.
   - If the server returns a `422` refusal (DRM-locked, fixed-layout, malformed, or too large), abort immediately,
     delete `.staging/`, and show the reader's standard plain-language refusal message.
4. **Commit:** Compute actual `bundleBytes`, write `meta.json` (`status: "ready"`), rename `<bookId>.staging/` to
   `<bookId>/`, and atomically update `index.json`.

### Removing a download

- **Remove from this device** (single book) or **Remove all downloads** (Settings) cancels any active transfer and
  deletes `<bookId>/` and `<bookId>.staging/` immediately, freeing the disk space.
- **Never discard unsynced reading work when removing a book file:** Any pending reading place (`ReadingPlaceStore`),
  pending annotation changes (`sync_queue.json`), or pending reading time batches stay queued and still sync when the
  Quark is reachable. If the user removes a book while offline and has unsynced highlights, the confirmation note
  reassures them: *"Your reading place and notes will still sync when you reconnect."*

## Decision 5: syncing back and conflict resolution

In plain language: *read two chapters and highlight three passages on a plane; when you land and your Quark comes back
into reach, your progress, highlights, notes, and reading minutes flow back automatically — without erasing anything
you read on another device while you were away.*

| Data type | Merge rule | What already exists | What needs to be added |
| --- | --- | --- | --- |
| **Reading place** (`reading_state`) & finished/unread | **Newer timestamp wins** (Last-Write-Wins on `updatedAt`). | `ReadingPlaceStore` + `BookReaderController.load` already compare local vs server `updatedAt` (#4849) and show *"Picked up where you left off on…"* with **Go back**. | (1) Add optional `clientUpdatedAt` to `PUT /api/v1/reading` (clamped to `<= serverNow` to neutralize fast clocks) so PostgreSQL enforces `WHERE reading_state.updated_at <= excluded.updated_at` atomically and returns the winning state. (2) Wire `ReadingPlaceStore` into `PdfReaderController` and `ComicReaderController`. (3) Queue offline **Mark finished / Mark unread** toggles with timestamps. |
| **Bookmarks, highlights & notes** (`book_annotations`) | **Merge by client UUID**; per-ID **Last-Write-Wins** with **delete tombstones**. | Every mark already uses a client-generated UUID (`PUT /reading/annotations/{id}` is idempotent, #4868). Creating marks on two offline devices produces distinct UUIDs that both survive. | (1) Add nullable `deleted_at TIMESTAMPTZ` tombstone column to `book_annotations` (pruned after 90 days) and optional `updatedAt` (clamped `<= serverNow`) LWW guard on `PUT` and `DELETE /reading/annotations/{id}`. (2) Replace `ReadingAnnotationsMixin`'s 3-retry rollback when offline with a durable per-account `PendingAnnotationQueue` applied over local `annotations.json`. |
| **Reading time** (`reading_days`) | **Additive** per `(book, local YYYY-MM-DD day)`. | `ReadingTimeTracker` (#4918) already splits midnight crossings, persists pending batches, and chunks sends to `<= 600` s (`reading.MaxReadingTimeCallSeconds`). | (1) Scope `ReadingTimeTracker`'s pending storage by `quarkAccountScope` (currently global — would cross-leak on account switch!). (2) Drain pending batches from the app-wide sync controller on reconnect, not only while a book is open. (3) Add a client-generated `batchId` UUID to `POST /reading/time` (with a 30-day deduplication table) so retrying a chunk after a dropped response never double-counts seconds. |

### Why annotation tombstones matter (concrete conflict walk-through)

Without tombstones, three ordinary offline scenarios break:

1. **Delete offline, reconnect later:** Phone A deletes highlight `H1` offline while Tablet B is untouched. On
   reconnect, Phone A sends `DELETE /reading/annotations/H1`. (`404` counts as already deleted.)
2. **Edit offline vs delete online (resurrection bug):** Phone A edits the note on `H1` offline at 10:00 AM. Tablet B
   deletes `H1` online at 11:00 AM. At 12:00 PM Phone A reconnects and pushes `PUT /annotations/H1` (`updatedAt: 10:00`).
   Because the server kept a `deleted_at = 11:00` tombstone for `H1`, the server sees `10:00 < 11:00`, ignores the
   stale upsert, and returns `410 Gone` (or the deleted tombstone record) so Phone A drops `H1` instead of resurrecting it.
   Conversely, if Phone A edited `H1` at 11:30 AM (after the 11:00 AM delete), `11:30 > 11:00` restores `H1` with the
   newer note.
3. **Create and delete in the same offline session:** Phone A creates `H2` on page 10 and deletes it on page 12 before
   reconnecting. `PendingAnnotationQueue` collapses `upsert(H2)` + `delete(H2)` locally into a no-op so nothing is
   ever sent.
4. **Two offline edits to the same highlight:** Phone A changes `H1`'s note at 10:00; Tablet B changes `H1`'s note at
   10:30. `updatedAt` LWW keeps the 10:30 version cleanly without corrupting the mark.

`GET /api/v1/reading/annotations` continues to return only non-deleted rows (`WHERE deleted_at IS NULL`) for full
backward compatibility. After flushing its own pending queue for a book, the client fetches the server list and updates
its local `annotations.json` — any mark absent from the server list is dropped locally.

### Background sync triggers and flush order

A single app-level `OfflineBookSyncController` (started alongside `KeptAlbumsController` in `main.dart` when `!kIsWeb`)
runs whenever:

- `EventsService` reconnects or `ConnectionController` reports the Quark reachable,
- the app returns to the foreground (`AppLifecycleState.resumed`), or
- a retry timer fires (e.g., every 5 minutes while pending work remains, matching `KeptAlbumsConfig.retryInterval`).

Each sync pass runs in a deterministic order:

1. **Reading time batches** (additive, idempotent by `batchId`; if the server replies `recorded: false` because
   *"Keep my reading history"* was turned off elsewhere, discard the remaining time queue).
2. **Reading places & finished/unread toggles** (LWW; if a server place is newer, adopt it locally so Books shows the
   right progress right away).
3. **Annotation upserts & deletes** (LWW + tombstones, then refresh `annotations.json` for kept books).
4. **Staleness & access reconciliation** (Decision 6).

## Decision 6: staleness, edits, moves, deletes, and revoked access

### How the app detects changes without extra polling

`GET /api/v1/books` (`internal/books/routes.go:257`) **already returns `size`, `mtime`, and `coverVersion`** on every
`BookJSON`, though `lib/models/book.dart` currently ignores `mtime`. Parsing `mtime` on the client gives every kept
book a zero-cost change fingerprint `(size, mtime, coverVersion)` on every online Books refresh — plus real-time
awareness from `EventsService` (`upload`, `delete`, `move`, `book_library_changed`), the same stream
`KeptAlbumsController` already listens to.

### What happens in each case

| What changed on the Quark | How the app tells | What happens on the device |
| --- | --- | --- |
| **Book file replaced with a new edition** | `size` or `mtime` changed in `GET /api/v1/books` (or `upload` event on that path). | Re-download into `<bookId>.staging/` in the background (respecting Wi-Fi rules for large books; on mobile data, keep reading the old copy and show a quiet *"Update available"* note). Atomically swap on completion. Existing highlights re-anchor onto the new edition via `resolveHighlightAnchor` (`lib/utils/book_annotation_anchoring.dart`). |
| **Title, author, series, or cover corrected** (`book_edits`, #5228, #5229) | `title`, `authors`, `series`, `seriesIndex`, or `coverVersion` changed while `(size, mtime)` stayed the same. | Update `meta.json`, re-fetch `cover.jpg` and (for reflowable books) `manifest.json` only — no need to re-download chapters or a 100 MB PDF. |
| **Book moved or renamed** | Live `move` WebSocket event while connected, or old path missing on next listing. | On a live `move` event, re-key the local folder and `index.json` entry to the new `(deviceSerial, relPath)` without re-downloading bytes. If moved while offline, the server (`reading.MovePath`) already moved the user's progress and annotations to the new path; the old path is cleaned up as missing below. |
| **External USB drive unplugged** | `deviceSerial` is non-empty and absent from `StorageService.listDevices()` (or `404 storage device not found`). | **Keep the downloaded book on the device.** Do not delete it just because the drive is unplugged! Mark it *"Drive not connected — readable offline"* and hold any pending syncs until the drive returns. |
| **Book deleted or moved to trash** (on a mounted drive) | Book absent from a full `GET /api/v1/books` listing on a mounted drive, confirmed by `404` on `/books/details` or `/books/manifest`. | Flush any pending reading time first (the server archives past reading seconds under the book's title). If the user has unsynced highlights/notes created offline for that deleted book, notify them once with **Copy notes** so notes are not silently lost, then delete the local book folder. |
| **Access revoked** (folder permission removed, folder made private, or Books app grant removed) | Same signal as deletion on a mounted drive (`authorizeReaderAccess` intentionally returns `404 ErrNoBook` on unauthorized paths so paths do not leak) or `403` on any endpoint. | **Immediately delete the local book folder, cover, cached annotations, and pending place/annotation queues**, enforcing Epic #4832's rule (*"Nothing about offline reading or catalogs weakens who can read what"*). **Honest offline boundary:** while a device has zero network connection, it cannot know access was revoked until it next contacts the Quark. |

## Decision 7: storage limits, device full, auto-removal, and Settings

### Storage cap: soft limit enforced before downloading, never silent eviction

Downloaded books are deliberate choices — unlike `PhotoDiskCache`'s automatic LRU preview cache, silently deleting a
book the person chose to keep breaks trust.

- **Default limit:** **2 GiB** (roughly 500–1,000 typical EPUB novels, or 20–40 large PDFs/comics).
- **Configurable choices in Settings:** `512 MB`, `1 GB`, `2 GB` *(default)*, `4 GB`, `8 GB`, and `No limit` (matching
  `PhotoCacheSetting`'s clean dropdown pattern).
- **Enforcement:** Checked **before** starting a new download (using the book's `Book.size` as an upfront estimate, and
  re-checked on completion). If adding a book would exceed the limit, do not delete existing books — show a clear
  message: *"Downloaded books are at your 2 GB limit. Remove a book or raise the limit in Settings."* with a direct
  link to Settings. Lowering the limit in Settings never auto-deletes existing books either; it simply blocks new
  downloads until usage drops below the new limit.

### When the device itself is full

- Before downloading, check available device storage and refuse if the download would leave less than **200 MiB** free.
- During streaming writes, catch `FileSystemException` (including `ENOSPC`). Immediately delete `<bookId>.staging/`,
  leave every already-downloaded book untouched, and tell the reader plainly: *"Not enough space on this device to keep
  <Title>. Free up some space and try again."*

### Automatic removal of finished books

- **Default: Off (Never).** Readers frequently re-open finished books to re-read a favorite scene, check a reference
  PDF, or copy highlights on the way home. Silently wiping a book the moment page 100% is reached is jarring.
- **Optional Settings choice:** *"Remove finished books from this device"* — **Never** *(default)*, **After 7 days**,
  or **After 30 days**.
- **Safety invariant:** Automatic cleanup never removes a finished book until **all** pending reading place,
  annotation, and reading time changes for that book have synced cleanly to the Quark.

### Settings UI (`Settings > Device`)

Placed in `Settings > Device` right below `PhotoCacheSetting` and `KeptAlbumsSetting` (`lib/pages/settings_page.dart`,
hidden when `kIsWeb`):

- **Section title:** **Books kept on this device** (matching `KeptAlbumsText.settingsTitle`).
- **Summary line:** *"4 books · 148 MB of 2 GB used. Kept private to this app and left out of cloud backups."*
- **Controls:**
  - Storage limit dropdown (`Up to 512 MB` … `Up to 8 GB`, `No limit`).
  - Toggle: *"Download large books over mobile data"* (off by default).
  - Dropdown: *"Remove finished books"* (`Never`, `After 7 days`, `After 30 days`).
- **Per-book list:** Each kept book's title, format, exact size, and status (*"Ready offline"*, *"Downloading 8 of 24
  chapters"*, *"Waiting for Wi-Fi"*, *"Drive not connected"*), with a **Remove** button.
- **Bulk action:** **Remove all downloads** button (disabled when empty; asks for confirmation, and warns if offline
  with unsynced changes that changes stay queued to sync).

## Decision 8: signing out and switching accounts

Quark already guarantees that signing out of a Quark — or removing a Quark — leaves none of that account's cached
photos on the device (`PhotoDiskCache.forget` in `lib/services/auth_service.dart:1832` and
`lib/services/app_settings.dart:2160`). Offline books follow the exact same rule:

1. **Strict directory isolation:** Every offline file lives under `<appSupport>/offline_books/<scopeHash>/`, where
   `<scopeHash>` is `sha256(activeHost + "\0" + username)`. Using `activeHost` (not `apiBaseUrl`, matching
   `quarkAccountScope` in `lib/services/app_settings.dart:127`) keeps downloads intact when switching between home
   Wi-Fi and remote access, while ensuring two Quarks or two household accounts on the same tablet never see each
   other's files.
2. **On sign-out:**
   - If the account has unsynced offline changes and the Quark is reachable, run a quick best-effort sync flush first
     (short timeout, e.g., 5 s).
   - If unsynced changes remain (for example, signing out while offline), include a clear warning in the sign-out
     confirmation: *"You have unsynced reading progress or notes on this device. Signing out will discard them."*
   - Delete `<appSupport>/offline_books/<scopeHash>/`, clear that account's entries in `ReadingPlaceStore`, and clear
     its scoped pending reading time batches before `_forgetLocalSession()` clears the username.
3. **When another person signs in on the same device:** Person A's books, covers, reading places, and highlights are
   already gone. Even if the app crashed mid-sign-out, Person B's `<scopeHash>` is a completely different directory
   and never reads Person A's data. (On next startup, any directory belonging to an account not currently signed in on
   any configured Quark can be garbage-collected.)
4. **On removing a Quark from Settings:** Delete every `<scopeHash>` directory belonging to that `host`, matching
   `PhotoDiskCache.forget(host: ...)`.

Considered and rejected: leaving Person A's books on disk (encrypted or hidden) after sign-out so they return if
Person A signs back in later. That eats device storage Person B cannot see or reclaim and weakens the clean-device
expectation on shared household tablets.

## Decision 9: the Books page offline

Today, opening Books with no connection hits `BooksService.list` and shows an error/disconnected view. With offline
books, Books detects a connection failure (`isConnectionError`) and switches cleanly to offline mode whenever
`!kIsWeb`:

| Surface / Action | Offline behavior | What the user sees |
| --- | --- | --- |
| **Top banner** | Shown across Books tabs while disconnected (reusing `FeedOfflineBanner`'s visual pattern). | *"Offline — showing books saved on this device"* + queued count if non-zero (*"3 changes will sync when reconnected"*) + **Retry**. |
| **Library tab** (with >= 1 kept book) | Lists all downloaded books from `index.json` using local `cover.jpg` and merged local progress from `ReadingPlaceStore`. | Grid or list view as usual, **Continue reading** shelf built locally from kept in-progress books, local search (title/author/series), sort, status filter, format filter, and **Downloaded** filter all work normally. |
| **Library tab** (with 0 kept books) | Helpful offline empty state rather than a generic network error. | *"You're offline. No books are saved on this device yet. When you're back online, open a book's menu and choose Keep on this device."* + **Retry**. |
| **Add books** & **Select -> Add to collection** | Disabled / unavailable offline. | Disabled with plain tooltip/message: *"Connect to your Quark to add books"* / *"Connect to your Quark to change collections."* |
| **Book menu & About this book** | **Open**, **Mark finished / unread** (queued), and **Remove from this device** work. | About sheet shows locally cached details and saved size; remote-only actions (**Edit details**, **Add to collection**, **Show in Files**) say *"Available when connected to your Quark."* |
| **Authors & Series tabs** | Grouped locally from the downloaded books in `index.json` (tiny code, very handy when you saved a trilogy). | Authors/Series of kept books, with a subtle subtitle *"Showing downloaded books only"* (or the same empty offline message when none are saved). |
| **Collections tab** | Server-managed shelves are not cached in v1. | *"Collections need a connection to your Quark."* + **Retry**. |
| **Insights tab** | Streaks and historical charts live on the Quark. | *"Reading insights need a connection to your Quark. Reading time you log offline will sync when you reconnect."* + **Retry**. |
| **EPUB / MOBI / AZW3 / FB2 / TXT reader** | Opens from local `manifest.json`, `chapters/*.ndjson`, `parts/*` (`FileImage`), and `annotations.json`. | Full reading experience: paged/scroll modes, Aa controls & bundled fonts, TOC, scrubber, jump-back chip, footnote popups, picture zoom, bookmarks, highlights, notes, Notebook viewing + **Copy all**, reading time tracking, and **on-device in-book search** scanning local NDJSON chapters. Only **Save notes to Files**, saving new synced Aa styles, and opening a **Next in series** book that is not downloaded show *"Available when connected to your Quark."* |
| **PDF reader** | Opens local `book.pdf` via `PdfViewer.file(...)`. | Full reading experience: outline, thumbnails, View settings, Trim margins, page colors, on-device search, bookmarks, highlights, notes, and Notebook **Copy all**. |
| **Comic reader** | Opens local `comic_manifest.json` and `pages/*`. | Full reading experience: single/double/webtoon layout, RTL/manga toggle, zoom, and local reading place. |

When online, opening a book that is **already downloaded** still reads its content (`manifest`, chapters, images, PDF,
or comic pages) from local disk for instant zero-latency opening, while fetching/syncing reading state and annotations
against the Quark as usual.

## Deliberately not covered in v1

- **Offline audiobooks** — scoped as follow-up Ticket 7 (larger multi-file payloads, `media_kit` local playback, and
  `/api/v1/playback` offline queue).
- **Bulk rules** such as *"Keep an entire collection"* or *"Auto-download my Continue reading shelf"* — easy to layer
  on top of `OfflineBookStore` later once single-book downloads are proven.
- **Offline web PWA** — requires a cross-app Service Worker strategy (Option W2 above).
- **OPDS catalogs and KOReader sync** — separate design tickets (#4921 and #4922) under #4832.
- **Peer-to-peer phone-to-tablet sync without the Quark** — the Quark remains the single source of truth.

## Follow-up build tickets

Ordered in landing order so each pull request is small, testable, and reviewable on its own; all attach to epic #4832.

1. **`reading: conflict-safe offline sync for reading places, annotations, and reading time`** — **Size: M.**
   *Waits for: nothing (backend foundation).*
   Add a migration and domain updates in `internal/reading/` and `sql/queries/reading.sql`:
   (a) accept optional `clientUpdatedAt` on `PUT /api/v1/reading` (clamped to `<= serverNow`) with an SQL LWW guard so
   a stale offline read never overwrites a newer place and the response returns the winning state;
   (b) add a nullable `deleted_at` tombstone column to `book_annotations` (pruned after 90 days by maintenance) and
   optional `updatedAt` LWW guards on `PUT` and `DELETE /api/v1/reading/annotations/{id}` so offline deletes stick and
   stale edits never resurrect deleted marks;
   (c) accept an optional `batchId` UUID on `POST /api/v1/reading/time` backed by a 30-day deduplication table so
   retried 600-second offline chunks never double-count. Update generated sqlc and Swagger docs.
   **Difficulty: hard (schema migration, LWW conflict invariants, and idempotent sync semantics).**

2. **`books: on-device offline storage, downloader, staleness, and sign-out cleanup`** — **Size: L.**
   *Waits for: nothing (can develop in parallel with Ticket 1).*
   Build the platform-abstracted `OfflineBookStore` (`_io.dart` under `getApplicationSupportDirectory()/offline_books`
   with iOS `excludeFromBackup` and Android Auto Backup XML exclusions in `android/app/src/main/res/xml/`; `_web.dart`
   no-op stub) and `OfflineBooksController`: atomic `.staging/` downloads for reflowable bundles (manifest + NDJSON
   chapters + unique picture parts, max 2 concurrent), streamed PDFs (`book.pdf`), and comic bundles (manifest + pages),
   plus `cover.jpg` and `annotations.json`; resumable retry; `isOnMeteredNetwork` guard for books >= 10 MiB; soft
   storage cap (default 2 GiB) and 200 MiB free-space / `ENOSPC` checks; parse `mtime` in `lib/models/book.dart` for
   staleness detection; unplugged-drive check before purge; immediate wipe on access revocation, sign-out
   (`auth_service.dart`), and host removal (`app_settings.dart`).
   **Difficulty: hard (atomic multi-format download lifecycle, account isolation, and access-revocation guarantees).**

3. **`books: durable offline queues and background sync for place, marks, and reading time`** — **Size: M.**
   *Waits for: Tickets 1 and 2.*
   Extend `ReadingPlaceStore` to `PdfReaderController` and `ComicReaderController`; scope
   `ReadingTimeTracker.pendingBatchesPrefKey` by `quarkAccountScope` and emit per-chunk `batchId`s; replace
   `ReadingAnnotationsMixin`'s 3-retry rollback when offline with a durable per-account `PendingAnnotationQueue`
   layered over `annotations.json` (collapsing offline create+delete locally); queue offline finished/unread toggles;
   and add `OfflineBookSyncController` triggered on `EventsService` reconnect, `ConnectionController` reachability,
   app resume, and periodic retry to flush time -> places -> annotations -> staleness checks in order.
   **Difficulty: hard (stateful conflict reconciliation across three data types without data loss or cross-account leaks).**

4. **`books: open downloaded EPUB, PDF, and comic books offline (with on-device search)`** — **Size: M.**
   *Waits for: Tickets 2 and 3.*
   Wire `BookReaderPage` / `BookReaderController` to read local `manifest.json`, `chapters/*.ndjson`, local `parts/*`
   via `FileImage`, and `annotations.json` when a book is kept locally (including fast local loads while online), and
   add a pure-Dart local search pass over downloaded NDJSON chapters when offline. Wire `PdfViewerPage` to open local
   `book.pdf` via `PdfViewer.file(...)` and `ComicReaderPage` / `ComicReaderController` to read local
   `comic_manifest.json` and `pages/*`.
   **Difficulty: standard (well-scoped reader data-source switching and local NDJSON search with unit/widget tests).**

5. **`books: offline library browsing, Downloaded filter, and Keep on this device actions`** — **Size: M.**
   *Waits for: Tickets 2 and 4.*
   Add **Keep on this device** / **Cancel download** / **Remove from this device** to book menus, **About this book**,
   and reader **More** menus; show the downloaded badge and progress ring on covers/rows; add the **Downloaded** filter
   chip to `QuarkBookFilterBar`; and wire `BooksPage` / `BooksController` offline mode (offline banner with queued
   count + Retry, local Library grid/list/Continue reading/search/sort/filters, locally grouped Authors & Series tabs,
   helpful empty offline state, and honest offline messages for Collections, Insights, and online-only actions).
   **Difficulty: standard (UI integration across Books page, filter bar, menus, and offline states).**

6. **`settings: Books kept on this device section, storage controls, and sign-out warning`** — **Size: S.**
   *Waits for: Tickets 2 and 3.*
   Add `KeptBooksSetting` in `Settings > Device` beside `KeptAlbumsSetting` (hidden when `kIsWeb`): space-used summary,
   storage limit dropdown (default 2 GiB), mobile-data toggle for large books, optional finished-books auto-removal
   dropdown (default Never, guarded by sync completion), per-book list with status and **Remove**, and **Remove all
   downloads**. Add the sign-out warning when unsynced offline reading changes remain while offline.
   **Difficulty: standard (Settings section matching `KeptAlbumsSetting` and `PhotoCacheSetting` patterns).**

7. **`books: offline audiobooks support (follow-up)`** — **Size: M.**
   *Waits for: Tickets 2, 3, and 5.*
   Extend `OfflineBookStore` to download `AudiobookManifest` and audio track files for `media_kit` local playback, and
   add offline queueing + conflict resolution to `PlaybackPositionService` (playback position, watched state, and audio
   bookmarks).
   **Difficulty: standard (extends the existing offline book store and playback API to audio tracks).**

## Open questions for the owner

1. **Keep web online-only in v1 (Option W1)?** Confirm that **Keep on this device**, the **Downloaded** filter, and
   the Settings section stay hidden on web (matching `PhotoDiskCache` and `KeptAlbumsSetting`), leaving an offline PWA
   Service Worker + OPFS store for a separate effort if web offline is ever wanted.
2. **Store comics as manifest + page images (Option C1)?** Issue #4920 assumed raw files for comics, but Quark now
   supports `.cbr`, `.cb7`, and `.cbt` alongside `.cbz`. Confirm Option C1 so all four comic formats work offline with
   zero new archive libraries.
3. **Storage cap and finished-book cleanup defaults:** Confirm **2 GiB** default soft cap (configurable up to No limit,
   never silently evicting kept books) and **finished-book auto-removal off by default** (opt-in 7 or 30 days in
   Settings, only after sync completes).
4. **User-facing wording ("device" vs "phone"):** Confirm whether to use *"Keep on this device"* / *"Saved on this
   device"* / *"Books kept on this device"* everywhere (matching `#4522`'s `KeptAlbumsText` rule across phones,
   tablets, and desktops), or show *"Saved on this phone"* specifically on phones and *"Saved on this device"*
   elsewhere.
5. **Defer offline audiobooks to Ticket 7 and wipe downloads on sign-out?** Confirm audiobooks wait for Ticket 7, and
   confirm signing out deletes that account's downloaded books from the device (matching `PhotoDiskCache.forget`) with
   a warning if unsynced changes remain offline.
6. **Confirm `docs/design/offline-books.md` as the home for this doc.** Issue #4920 originally named
   `docs/architecture/books-offline.md`; this PR places it in `docs/design/offline-books.md` alongside
   `book-reader.md` and `book-corrections.md` and links it from `docs/index.md`.
