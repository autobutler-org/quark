# Keeping your place in step with KOReader

<!-- cspell:ignore kosync koplugin KOReader opds OPDS LuaSec crengine CREngine xpointer XPointer XPointers DocFragment docreadutil epubutil fb2util mobiutil txtbookutil accessutil authutil ratelimitutil serverutil tlsutil storageutil iosemutil Crockford CSPRNG Paperwhite Kobo Clara PocketBook Boox OpenResty Tailscale tailnet MagicDNS CGNAT WhisperSync reflowable lshift tostring atoi strconv Itoa sideloads userkey preimage -->

**Status: Proposed** (#4922, part of #4832 under #4817; blocked on #4921, [Book catalog for other reading apps](./opds-catalog.md)). The owner delegated the tool
choice; this pull request adds the design document only and changes no app code. The
[open questions](#open-questions-for-the-owner) at the end record what still needs the owner's sign-off — starting
with whether to hold building this until OPDS (#4921) ships and KOReader owners ask for it.

## The decision in short

Someone who downloads a book from their Quark onto a Kindle or Kobo running KOReader, reads a chapter there, and
later opens the same book in Quark on their phone should land right where they left off — and vice versa — without
installing extra plugins on the e-reader or weakening Quark's account security.

1. **Wait for OPDS (#4921) to ship first; when built, speak KOReader's `kosync` protocol natively at `/kosync`.**
   KOReader already ships a built-in **Progress sync** plugin (`kosync.koplugin`) that talks a tiny 4-endpoint JSON
   API over HTTPS. Answering it directly inside Quark (outside `/api/v1`, just like `/opds`) requires zero e-reader
   plugins, zero extra containers or Redis, and keeps PostgreSQL's `reading_state` as the single source of truth.
   Because OPDS (#4921) already solves getting books onto e-ink devices for *every* reading app, the recommendation
   is to **decide whether to build this only after #4921 ships and people ask**.
2. **Match books by KOReader's 12 KiB `partialMD5` hash (with filename MD5 fallback) indexed in `book_library`.**
   KOReader identifies a book by sampling at most twelve 1 KiB chunks (`util.partialMD5`), never hashing the whole
   file. Computing it inside Quark's existing background `book_library` indexer via `vfs.File.ReadAt` adds ~12 KiB of
   I/O per book once per `(size, mtime)` — a few seconds on SSD for a 10,000-book library.
3. **Exact page sync for PDFs and comics; honest lossy percentage conversion (with an EPUB chapter hint) for
   reflowable books.** PDFs and comics map page-for-page in both directions. Reflowable books (EPUB, FB2, MOBI,
   AZW3) convert via whole-book `progress` (`0..1`) — landing within roughly 1–4 pages on typical novels — while
   preserving KOReader's raw XPointer alongside `reading_state` so **KOReader-to-KOReader sync stays 100% lossless**.
4. **Reuse #4921's per-device passwords in Settings > Account (`device_passwords`).** Never accept a Quark account
   password or `authKey`. Because KOReader hashes the entered password client-side (`x-auth-key: md5(password)`),
   store salted SHA-256 verifiers of the MD5 of the four canonical spellings of the 100-bit Crockford Base32 device
   password — never storing raw MD5, letting e-ink users type lowercase without dashes and tablet users paste with
   dashes, and letting one device entry cover both OPDS and Progress sync.
5. **Newer timestamp wins, with Quark's existing *"Picked up where you left off on…"* notice and Go back.** Keep
   the exact conflict rule from #4849 and #4920, add a close-echo guard so opening and immediately closing a book in
   KOReader never degrades an exact Quark locator into a rounded percentage, and be transparent about KOReader's
   timestamp-less offline retry queue.
6. **Private networks only (home Wi-Fi and Quark Remote Access), HTTPS TLS 1.3 only.** Match OPDS (#4921)'s network
   and lockout boundaries so a mistyped or revoked sync password on an e-reader never locks the owner out of Quark.

## Context: what already exists on `origin/main` (and in #4920 / #4921)

Everything needed to connect KOReader's sync protocol to Quark's books is either already shipped on `origin/main` or
already designed in its two sibling documents under #4832.

| Area | What exists today (or is proposed in #4920 / #4921) | What KOReader sync reuses — and what needs extending |
| --- | --- | --- |
| **Book library index** (`internal/books/library.go`, `metadata.go`, `090_book_library.up.sql`, `sql/queries/books.sql`) | `book_library` indexes EPUB, PDF, FB2, MOBI, AZW3/AZW, CBZ, CBR, CB7, CBT, and audiobooks across internal and USB drives, skipping unchanged `(size, mtime, scanner_version)` rows (`ScannerVersion = 3`). `vfs.File` (`pkg/vfs/vfs.go:41`) guarantees `io.ReaderAt` on every namespace. | **Reuse:** Background backfill worker pool (`DeviceScan`), `indexFile`, `MoveBooks`, and `vfs.File.ReadAt`. **Extend:** Bump `ScannerVersion` to `4` and store `koreader_hash` (`partialMD5`) and `filename_md5` on non-audiobook rows. |
| **Reading state & locators** (`internal/reading/reading.go`, `093_reading_state.up.sql`, `lib/models/reading_state.dart`, `lib/models/pdf_locator.dart`, [How Quark renders a book](./book-reader.md)) | `reading_state` stores one row per `(user_id, device_serial, rel_path)` with opaque 512-byte `locator`, `progress` (`0..1`), sticky `finished`, `device_name` (128 bytes), and `updated_at`. EPUB/FB2/MOBI/AZW3 store `{"chapter":C,"block":B,"offset":O}`; PDFs store `{"page":P,"y":Y}` (1-based); comics store `{"page":P}` (0-based). | **Reuse:** `reading_state` as the single source of truth for progress and timestamps. **Extend:** Add a companion `koreader_sync_state` table (or nullable columns) to hold KOReader's raw `progress` (XPointer), `device_id`, and close-echo guard without breaking Quark's 512-byte locator cap, and teach `BookReaderController.load` to resolve percentage-only locators (`{"progress":P}`). |
| **Cross-device resume & offline LWW** (`lib/controllers/book_reader_controller.dart:2743`, `pdf_reader_controller.dart:541`, `lib/widgets/book_reader/book_resume_notice.dart`, [Offline books](./offline-books.md)) | `BookReaderController.load` compares local vs server `updatedAt`, opens at the newer place, and shows *"Picked up where you left off on <device>"* with **Go back**. Offline books (#4920) adds `clientUpdatedAt` LWW guards on `PUT /api/v1/reading` and wires `ReadingPlaceStore` into `PdfReaderController` and `ComicReaderController`. | **Reuse:** Existing `BookResumeNotice`, `ReadingPlaceStore`, and #4920's LWW `reading_state` semantics so KOReader updates feel identical to reading on another phone or tablet. |
| **Per-device passwords & private-network guard** ([Book catalog for other reading apps](./opds-catalog.md), #4921) | Proposes `device_passwords` (20-char Crockford Base32, 100 bits CSPRNG, salted SHA-256, `scope` column, max 20 active per account), management routes `/api/v1/auth/device-passwords`, **Settings > Account > Reading apps & e-readers**, private-network-only guard (`403` on public IPs), isolated `LoginGuard`, and untouched `extension_contract_test.go`. | **Reuse:** Same `device_passwords` table, management UI, private-network guard, and isolated lockout pattern. **Extend:** Add `books:koreader` scope support and salted SHA-256 verifiers over `md5(password)` for `x-auth-key`. |

## Decision 1: should Quark speak `kosync` itself — and when is it worth building?

### Protocol architecture options

| Option | How KOReader talks to Quark | Trade-offs |
| --- | --- | --- |
| **Option K1: Quark speaks `kosync` natively at `/kosync/*`** *(recommended when built)* | Mount a thin `internal/kosync/` package directly on Quark's Gin engine ahead of `setupStaticRoutes` (matching `/opds`, `/frame`, `/sites`). Reads and writes PostgreSQL `reading_state` directly under the user's `device_passwords` credential and `accessutil.Access`. | **For:** Works out of the box with KOReader's built-in **Progress sync** plugin on Kindle, Kobo, PocketBook, Boox, and Android — zero plugin installation or maintenance. Single binary, zero Redis or sidecar containers, exact reuse of #4921's device passwords, private-network guard, and per-account file visibility. **Against:** Quark owns a small foreign HTTP contract (4 active endpoints) and must handle `kosync`'s client-side MD5 header and missing client timestamps. |
| **Option K2: Run upstream `koreader-sync-server` as a sidecar + sync bridge** | Ship upstream OpenResty/Lua + Redis beside Quark and poll or mirror changes into PostgreSQL. | **Rejected.** Adds two runtime services (OpenResty + Redis) to a single-binary home appliance, splits credentials across two databases, bypasses Quark's per-account folder visibility and revocation, and still requires writing all the book-matching and locator-conversion code anyway. |
| **Option K3: Write a custom KOReader Lua plugin talking to `/api/v1/reading`** | Build and distribute a `quark.koplugin` that authenticates with Quark's API and sends exact timestamps or custom locators. | **Rejected.** Forces non-technical Kindle/Kobo owners to connect over USB and manually copy Lua files into `koreader/plugins/` (and re-test after KOReader updates), defeating the point of pointing an existing e-reader at Quark. |

**Recommendation: Option K1** — if and when KOReader sync is built, Quark should speak `kosync` natively at
`/kosync`.

### The documented `kosync` HTTP protocol (verified from upstream KOReader)

Verified directly against `koreader/koreader` (`plugins/kosync.koplugin/api.json`, `KOSyncClient.lua`, `main.lua`)
and `koreader/koreader-sync-server` (`config/routes.lua`, `config/errors.lua`,
`app/controllers/1/syncs_controller.lua`):

- **Headers sent by KOReader on every authenticated request:**
  - `Accept: application/vnd.koreader.v1+json` (set by `Spore.Middleware.GinClient` — Quark should accept both this
    media type and `application/json`, and reply `Content-Type: application/json`).
  - `x-auth-user: <username>`
  - `x-auth-key: <lowercase 32-char hex md5(entered_password)>`
- **Custom server URL joining:** When a user sets **Custom sync server** in KOReader to `https://quark.local/kosync`
  (with or without a trailing slash), KOReader's `Spore` client joins `base_url` with each method's path below. Quark
  accepts both `/kosync/...` and `/kosync//...` (Gin normalizes double slashes or trims cleanly) so a trailing slash
  never breaks setup.
- **Exact endpoint table:**

| Method & path | Expected by KOReader (`api.json`) | Quark's response |
| --- | --- | --- |
| `GET /kosync/healthcheck` | `200 {"state":"OK"}` | `200 {"state":"OK"}` (after private-network guard, no auth required, matching upstream). |
| `POST /kosync/users/create` | `expected_status: [201, 402]`. Body: `{"username":..., "password": md5(...)}`. | Always refuse with **`402`** + `{"message": "User registration is disabled. Create a reading app password in Quark Settings."}` — matching upstream error `2005` so KOReader displays that plain guidance if someone taps **Register** instead of **Login**. |
| `GET /kosync/users/auth` | `expected_status: [200, 401]`. Validates `x-auth-user` + `x-auth-key`. | `200 {"authorized":"OK"}` on valid active credential with `books:koreader` scope and `AppBooks` grant; `401 {"message":"Unauthorized"}` otherwise (or `429` if locked out by `KosyncLoginGuard`). |
| `PUT /kosync/syncs/progress` | `expected_status: [200, 202, 401]`. Body: `{"document": "<hash>", "progress": "<xpointer or page>", "percentage": 0.4235, "device": "Kobo Clara", "device_id": "<hex>", "metadata": {...}}` (`metadata` optional, sent only when *"Send document metadata"* is enabled in KOReader). | Validate `document` (`^[A-Za-z0-9_]{1,128}$`, matching upstream `is_servable_document`), `percentage` (`0..1`), `progress` (`<= 1024` bytes), `device` (`<= 128` bytes), `device_id` (`<= 128` bytes). Update matched book's `reading_state` (or fallback store), reply `200 {"document":"<hash>","timestamp":<unix_seconds>}`. Invalid fields return `403 {"message":"Invalid request"}`. |
| `GET /kosync/syncs/progress/:document` | `expected_status: [200, 401]`. | If progress exists for this user + document: `200 {"document":"<hash>","progress":"...","percentage":0.4235,"device":"Dana's iPhone","device_id":"quark","timestamp":1766520000}`. If unread / no progress yet: **`200 {}`** (empty JSON object — matching `syncs_controller.lua:196` and `main.lua:862`, which checks `if not body.percentage` and displays *"No progress found for this document"* without treating it as an error). |
| `DELETE /kosync/users/me` & `PUT /kosync/users/password` | Present on upstream server (`routes.lua`), not used by `kosync.koplugin` today. | Always refuse with `403 {"message":"Manage reading app passwords in Quark Settings."}` so an e-reader can never delete an account or rotate credentials. |

### Whether it is worth building next to OPDS (#4921) alone

Answering #4922 Question 4 directly: **recommendation — hold implementation until OPDS (#4921) ships and KOReader
users ask for progress sync.**

- **Why wait:**
  1. **OPDS (#4921) delivers most of the e-ink value for every app, not just KOReader.** Getting books from Quark onto
     a Kindle, Kobo, PocketBook, Boox, or iPad is the hard blocker today; reading-position sync only serves readers
     who actively split the *same* book back and forth between KOReader and Quark's own app.
  2. **Reflowable sync is inherently approximate.** Because KOReader (CREngine) and Quark (`docreadutil`) paginate
     differently, EPUB sync lands within a few pages rather than on the exact word — and highlights/bookmarks never
     sync over `kosync`.
  3. **Foreign auth & offline quirks carry ongoing support cost.** Explaining `x-auth-key` MD5 credentials, KOReader's
     custom server URL, and timestamp-less offline queue drains is worth doing only when real readers want it.
- **Why designing it now still pays off:** Recording the exact `device_passwords` verifier approach, `book_library`
  hash columns, and `reading_state` conversion rules now ensures #4921 (OPDS) and #4920 (offline books) do not paint
  #4922 into a corner — and once #4920 and #4921 have landed, building #4922 is only five small, low-risk tickets.

## Decision 2: matching the book (partial-MD5, filename fallback, and large-library cost)

### How KOReader identifies a document

KOReader's `kosync.koplugin` (`main.lua:672-698`) offers two **Document matching method** settings:

1. **Binary (`CHECKSUM_METHOD.BINARY`, default):** Reads `partial_md5_checksum` computed by `util.partialMD5`
   (`frontend/util.lua:1094-1111`):
   ```text
   md5 := crypto/md5.New()
   for i := -1; i <= 10; i++ {
       offset := int64(1024) << (2 * i)   // i = -1 -> offset 0; i = 0 -> 1024; ... i = 10 -> 1 GiB
       n, err := file.ReadAt(buf[:1024], offset)
       if n > 0 { md5.Write(buf[:n]) }
       if n < 1024 || err == io.EOF { break }
   }
   ```
   (Note: in LuaJIT `bit.lshift(1024, -2)` evaluates to `0` on `i = -1` because `1024 << -2` shifts right or masks to
   offset 0 in KOReader's `file:seek("set", 0)` — in Go, compute `offset = 0` explicitly for `i == -1` and
   `int64(1024) << (2 * uint(i))` for `i = 0..10`, verified against real KOReader sidecar checksums in unit tests!)
   The twelve sampled offsets are:
   `0`, `1 KiB`, `4 KiB`, `16 KiB`, `64 KiB`, `256 KiB`, `1 MiB`, `4 MiB`, `16 MiB`, `64 MiB`, `256 MiB`, `1 GiB`.
   Total bytes read: **at most 12 KiB**, regardless of whether the file is a 300 KB novel or a 600 MB scanned PDF.
2. **Filename (`CHECKSUM_METHOD.FILENAME`, opt-in):** Lowercase 32-char hex `md5(path.Base(relPath))` — the exact
   filename including its extension (for example, `md5("Dune.epub")`), matching what OPDS (#4921) puts in
   `/opds/books/:id/download/Dune.epub`.

### Cost on a large library

Because `book_library` already scans every book asynchronously in `internal/books/library.go` (`indexFile` +
`DeviceScan` bounded by `backfillWorkers`) and skips unchanged `(size, mtime, scanner_version)` rows on subsequent
runs:

- **Where it runs:** Inside `ReadMetadata` / `indexFile` when indexing a new or changed non-audiobook file (bumping
  `ScannerVersion` from `3` to `4` triggers one lazy background backfill after upgrading). HTTP requests to `/kosync`
  **never** scan disk or hash files on the fly — they run one indexed SQL lookup (`< 1 ms`).
- **I/O and wall-clock cost:**
  - Every `vfs.File` (`pkg/vfs/vfs.go:41`) already implements `io.ReaderAt` and the file is already open during
    `ReadMetadata`.
  - **Per book:** <= 12 × 1 KiB `ReadAt` calls = **<= 12 KiB** (~0.05–0.2 ms on SSD/NVMe; ~1–3 ms on a spinning USB
    HDD).
  - **10,000-book library (one-time backfill):** <= 120 MiB total reads -> roughly **1–3 seconds** on SSD or
    **15–40 seconds** in background workers on a spinning USB drive. Never repeated unless the file's `(size, mtime)`
    changes.
- **Database footprint:** Add two `TEXT NOT NULL DEFAULT ''` columns to `book_library`:
  - `koreader_hash` (32-char lowercase hex `partialMD5`, empty for `format = 'audiobook'`)
  - `filename_md5` (32-char lowercase hex `md5(path.Base(rel_path))`, updated on `UpsertBook` and `MoveBooks` when a
    book is renamed)
  - Two partial indexes (`WHERE koreader_hash <> ''` and `WHERE filename_md5 <> ''`), adding ~1.2 MB total for 10,000
    books.
- **Plain-text files (`.txt`) and audiobooks:** `book_library` currently indexes EPUB, PDF, FB2, MOBI, AZW3/AZW,
  comics (CBZ/CBR/CB7/CBT), and audiobooks — not `.txt` files (`internal/books/books.go:116`). Audiobooks are
  excluded (`koreader_hash = ''`, as KOReader does not read `.m4b` audiobooks). `.txt` books are not matched in v1
  (and fall into the unmatched-document rule below).

### Lookup priority, duplicates, and unmatched books

On every `GET` or `PUT /kosync/syncs/progress`:

1. **Exact binary match first (`koreader_hash = :document`):** Query `book_library` rows on currently mounted drives
   (`vfs.FilesNamespaces`), then filter with `access.Check(serial, relPath, accessutil.Read).Readable` for the
   authenticated account. Private folders belonging to other household accounts are completely invisible.
   - **Duplicate identical copies readable by the same account** (e.g., the same file exists in both a shared folder
     and a personal folder): prefer the copy that already has a `reading_state` row for this user (most recently
     updated); if neither has `reading_state`, pick the lowest `book_library.id` deterministically.
2. **Filename fallback second (`filename_md5 = :document`):** Only if binary lookup finds zero readable matches, check
   `filename_md5 = :document` across mounted, readable books.
   - **Ambiguity guard:** If `filename_md5` matches **more than one** distinct readable book (for example, two
     different books both named `book.epub` in different folders), **do not guess** — treat it as unmatched rather
     than corrupting the wrong book's reading place.
3. **Unmatched documents (books sideloaded onto KOReader that are not in Quark):**
   Compare two options:

   | Option | Behavior for a `:document` not in `book_library` | Trade-offs |
   | --- | --- | --- |
   | **Option U1: Small capped fallback table (`koreader_unmatched_progress`, <= 500 rows/user)** *(recommended)* | Store `{user_id, document, progress, percentage, device, device_id, updated_at}` for unmatched hashes; answer `GET` and `PUT` normally. If a matching book is later uploaded to Quark, the next sync links cleanly (or promotes on lookup). | **For:** Two KOReader devices (e.g., Kindle + Kobo) still sync sideloaded books seamlessly through Quark; KOReader never gets stuck retrying failed pushes in `KOSyncQueue` for 28 days. **Against:** One small extra table (~500 rows max per account, LRU-evicted beyond 500). |
   | **Option U2: Ignore unmatched books (`GET -> 200 {}`, `PUT -> 200` no-op)** | Accept `PUT` with `200` without storing anything so KOReader clears `KOSyncQueue`, and return `200 {}` on `GET`. | **For:** Zero storage for books outside Quark. **Against:** Misleading if someone uses Quark as their KOReader sync server across two e-readers — KOReader says *"Progress has been pushed"* on Device A, then *"No progress found"* on Device B. |

   **Recommendation: Option U1** (capped at 500 unmatched documents per account, purged on account deletion; flagged in
   Open Question 4).

## Decision 3: converting progress to and from Quark's locator (lossy conversion rules)

### What each side actually stores

- **KOReader (`kosync.koplugin`):**
  - **Reflowable documents (EPUB, FB2, MOBI, AZW3 — CREngine / `ReaderRolling`):**
    - `progress`: a proprietary CREngine XPointer string, e.g.
      `/body/DocFragment[5]/body/div[1]/p[12]/text()[1].40` (where `DocFragment[N]` is 1-based over CREngine's
      flattened spine fragments and the rest addresses CREngine's internal DOM tree).
    - `percentage`: `current_page / number_of_pages` in paged mode (or `y_pos / doc_height` in scroll mode), floored
      to 4 decimal places by `Math.roundPercent` (`0.0001` = 0.01% steps).
  - **Fixed-page documents (PDF, CBZ, CBR, CB7, CBT — MuPDF / `ReaderPaging`):**
    - `progress`: 1-based integer page number formatted as a string, e.g. `"42"` (`ReaderPaging:getLastProgress()` ->
      `tostring(progress)`).
    - `percentage`: `current_page / number_of_pages`, floored to 4 decimal places.
- **Quark (`reading_state` + [How Quark renders a book](./book-reader.md)):**
  - **Reflowable documents:** `locator = '{"chapter":3,"block":12,"offset":40}'` (0-based spine index, 0-based
    `docreadutil` block index, UTF-16 character offset) + `progress` (`0..1`) weighted by chapter uncompressed byte
    sizes from the zip directory (`chapterStarts`) and exact `block.characters` inside the active chapter.
  - **PDFs:** `locator = '{"page":42,"y":0.4}'` (1-based page, `0..1` vertical scroll offset) + `progress`.
  - **Comics:** `locator = '{"page":41}'` (0-based page) + `progress`.

### Bidirectional conversion rules

| Format | KOReader -> Quark (`PUT /kosync/syncs/progress`) | Quark -> KOReader (`GET /kosync/syncs/progress/:doc`) | Precision |
| --- | --- | --- | --- |
| **PDF** (`.pdf`) | Parse integer `p = atoi(progress)` (fallback `round(percentage * pageCount)` if `progress` is non-numeric); clamp `1..pageCount` (if `pageCount > 0`). Store `locator = {"page": p, "y": 0}` and `progress = percentage`. | Parse `PdfLocator.page` (1-based). Send `progress = strconv.Itoa(page)` and `percentage = round4(state.Progress)` (or `page / pageCount`). | **Exact page match** in both directions. Only sub-page vertical scroll `y` is lost going to KOReader (`GotoPage` resets vertical pan to page top). |
| **Comics** (`.cbz`, `.cbr`, `.cb7`, `.cbt`) | Parse 1-based `p = atoi(progress)`; convert to 0-based `quarkPage = max(0, p - 1)` (clamped to `pageCount - 1` when known). Store `locator = {"page": quarkPage}` and `progress = percentage`. | Parse 0-based `comicPage`; convert to 1-based `koreaderPage = comicPage + 1`. Send `progress = strconv.Itoa(koreaderPage)` and `percentage = round4(state.Progress)`. | **Exact page match** in both directions (zero loss). |
| **Reflowable** (`.epub`, `.fb2`, `.mobi`, `.azw3`) | Store `reading_state.progress = percentage` and a percentage locator in `reading_state.locator`: `{"progress": 0.4235}` (or `{"progress": 0.4235, "chapterHint": 4}` for EPUBs when `progress` starts with `/body/DocFragment[N]/`, with `chapterHint = N - 1`). Also save KOReader's raw `progress` string (XPointer) and `device_id` in `koreader_sync_state`. | **If KOReader was the last writer** (stored XPointer is still current): return the exact saved `progress` XPointer, `percentage`, `device`, and `device_id`. **If Quark was the last writer** (XPointer cleared on Quark save): send `progress: ""` (empty string), `percentage: round4(state.Progress)`, `device: state.DeviceName` (fallback `"Quark"`), `device_id: "quark"`. | **Lossless** KOReader <-> KOReader; **lossy (~1–4 pages on typical novels)** across KOReader <-> Quark. |

### Why sending `progress: ""` works cleanly on KOReader (verified in source)

In KOReader's `plugins/kosync.koplugin/main.lua:711-719`:

```lua
function KOSync:syncToProgress(progress, percentage)
    if not progress or progress == "" then
        self.ui:handleEvent(Event:new("GotoPercent", percentage * 100))
    elseif self.ui.document.info.has_pages then
        self.ui:handleEvent(Event:new("GotoPage", tonumber(progress)))
    else
        self.ui:handleEvent(Event:new("GotoXPointer", progress))
    end
end
```

When Quark was the last writer of a reflowable book, Quark cannot fabricate a valid CREngine DOM XPointer without
re-implementing CREngine's HTML DOM tree. Sending `progress: ""` with `percentage` explicitly triggers KOReader's own
`GotoPercent` fallback (`ReaderRolling:_gotoPercent`), which jumps to `floor(percentage * number_of_pages)` without
emitting any error. And in `KOSync:getProgress` (`main.lua:878`), KOReader checks
`body.progress and body.progress ~= "" and body.progress == progress`, so an empty `progress` never falsely matches
an existing XPointer.

### How Quark resolves a KOReader percentage on open (`BookReaderController.load`)

Today, `BookReaderController.load` (`lib/controllers/book_reader_controller.dart:2743`) only decodes
`{"chapter", "block", "offset"}` (`ReadingState.bookLocator`); if `locator` is anything else, it treats the server as
having no locator.

Under this design, `ReadingState` adds a small percentage-locator decoder (`{"progress": 0.4235, "chapterHint": 4}`):

1. **Locate the chapter:** Walk `manifest.chapterSizes` (`chapterStarts`, weighted by uncompressed chapter byte
   sizes) to find the chapter containing `progress` and the fractional offset `share` inside that chapter.
2. **Apply the guarded EPUB `chapterHint` (when present):** If `chapterHint` is a valid spine index `0..N-1` and
   differs from the byte-weighted chapter by **at most 1 chapter** (e.g., byte weighting landed at 99% of chapter 3
   while KOReader's `DocFragment[5]` confirms the reader is already at the start of chapter 4), snap to `chapterHint`
   (clamping `share` to `0.0` if moved forward a chapter or `0.95` if moved backward). Guarding the hint to `±1`
   chapter prevents bad jumps on EPUBs where cover pages or non-linear spine items offset CREngine's `DocFragment`
   numbering.
3. **Locate the block by `block.characters` (not raw block count):** Fetch the target chapter's blocks and advance
   until cumulative `block.characters / totalChapterCharacters >= share`, returning `BookLocator(chapter: c, block: b,
   offset: 0)`. (This also improves `BookReaderController.goToFraction`, which currently uses raw block count at
   `book_reader_controller.dart:2490`.)
4. **Show the normal resume notice:** Pass the resolved `BookLocator` into `BookReaderController.load`'s existing
   timestamp comparison so the reader lands there and sees *"Picked up where you left off on Paperwhite"* with
   **Go back**.

### How close do the two land — and is it good enough?

Comparing options for reflowable precision:

| Option | Mechanism | Expected drift (Quark <-> KOReader) | Complexity & risk |
| --- | --- | --- | --- |
| **Option L1: Whole-book percentage + guarded `DocFragment` chapter hint + `block.characters` resolution** *(recommended)* | Uses `percentage` (`0.0001` resolution) + `DocFragment[N]` chapter sanity check + Quark's existing chapter byte weights and per-block character counts. | **Typical prose novel:** ~0.5–1.5% (**~1–4 phone pages**, usually the same scene; chapter boundaries snapped cleanly on EPUBs). **Image- or table-heavy EPUB:** ~2–5%+ (**5–15+ pages**), because a full-page illustration is ~100 bytes of `<img>` XHTML in Quark's spine weight but 1 full page in KOReader. | Small, format-agnostic (works for EPUB, FB2, MOBI, AZW3), zero extra EPUB parsing on the server during `PUT /kosync/syncs/progress`. |
| **Option L2: Full server-side CREngine XPointer <-> `BookLocator` DOM translator** | Re-implement CREngine's XHTML DOM normalization (`DocFragment`, implicit `<tbody>`, whitespace/text-node rules) in Go to walk both trees on every sync. | Exact paragraph/sentence on EPUBs when CREngine's version matches; breaks silently whenever CREngine updates its parser or on FB2/MOBI/AZW3. | High complexity, fragile coupling to CREngine internals, requires parsing the EPUB zip on every `PUT` and `GET`. |

**Honest verdict:** "Within a couple of pages" (Option L1) **is good enough** for picking up a novel on your phone
after reading on a Kindle or Kobo — flipping one or two taps to spot the paragraph you just read is effortless
compared to losing your place completely — and for PDFs and comics it is **exact to the page**. It is *not* exact
enough for sentence-level highlights, which is one more reason annotations stay out of `kosync` scope.

### Preventing rounding ping-pong (the KOReader close-echo guard)

Reading `kosync.koplugin/main.lua:955` reveals a subtle trap: when a person closes a book in KOReader,
`_onCloseDocument` **always** pushes current progress to the server — even if they just pulled Quark's place and
turned **zero** pages!

Trace what would happen without a guard:
1. Reader stops in Quark at an exact sentence (`{"chapter":5,"block":18,"offset":42}`, `progress = 0.4235`).
2. Reader opens the book on Kobo; KOReader pulls `0.4235` and lands on page 127 of 300 (`0.4233`).
3. Reader glances at the page and closes the book without reading. KOReader's `_onCloseDocument` sends `PUT` with
   `percentage = 0.4233` and `progress = "/body/DocFragment[6]/..."`.
4. Naively overwriting `reading_state` would replace Quark's exact `BookLocator` with a lossy `{"progress":0.4233}`
   and bump `updated_at`, causing Quark on the phone to jump back a page and show a bogus *"Picked up where you left
   off on Kobo"* notice!

**Guard rule:** Keep a tiny `koreader_sync_state` row keyed by `(user_id, device_serial, rel_path)` recording
`last_served_percentage` and `last_served_device_id` (plus the last KOReader `xpointer` and `device_id`). When a `PUT
/kosync/syncs/progress` arrives for a reflowable book whose current `reading_state` has an exact Quark `BookLocator`
(not a KOReader percentage locator) and `|incoming.percentage - reading_state.progress| <= 0.005` (0.5%) while
`incoming.progress` is the first push since Quark wrote (or unchanged from the last XPointer):
- Store the incoming `xpointer` and `device_id` in `koreader_sync_state` (so a second KOReader device gets it),
- **Do not overwrite** `reading_state.locator`, `reading_state.progress`, `reading_state.device_name`, or
  `reading_state.updated_at`, and
- Reply `200 {"document": doc, "timestamp": reading_state.updated_at.Unix()}`.

As soon as the reader actually reads forward (or backward) by more than 0.5% (~1–2 pages in a 300-page book) — or
pushes a different XPointer on a second turn — `PUT` updates `reading_state` normally.

### Finished state behavior

On the last page of a book in KOReader, `ReaderRolling:getLastPercent()` and `ReaderPaging:getLastPercent()` send
`percentage = 1.0`. Passing `progress == 1.0` to `reading.Save` marks `finished = true` (sticky once set — reading an
earlier page later keeps `finished = true`, matching Quark's own reader in `internal/reading/reading.go:155`).

## Decision 4: account, credentials, and security (consistent with OPDS #4921)

### One device password per e-reader, shared with OPDS

[Book catalog for other reading apps](./opds-catalog.md) (#4921) introduces:
- The `device_passwords` table (`id`, `user_id`, `label`, `scope`, `prefix`, `salt`, `secret_hash`, `created_at`,
  `last_used_at`, `revoked_at`),
- 20-character Crockford Base32 server-generated secrets (`100` bits of CSPRNG entropy, e.g.
  `K7M9-P2XQ-4VN8-R3WT-6BHY`), capped at 20 active per account,
- Management routes at `/api/v1/auth/device-passwords` (session-only + `authKey` re-confirmation), and
- The **Reading apps & e-readers** section in **Settings > Account**.

KOReader sync extends that exact system with zero duplicate Settings sections:

- **One device entry, optional sync toggle:** In the **Add reading app** dialog, add an opt-in checkbox:
  - *"Also keep reading place in step with KOReader"* (off by default for generic OPDS apps; easy one-tap toggle when
    adding a Kindle or Kobo).
  - Or, if someone sideloads books without OPDS, allow choosing **Progress sync only** (`books:koreader`) or **Catalog
    + Progress sync** (`books:opds,books:koreader`).
  - Storing scopes on `device_passwords` (e.g., `scopes TEXT[]` or normalized comma-separated set `'books:opds'` /
    `'books:koreader'` / `'books:opds,books:koreader'`) lets one entry (*"Paperwhite"*) cover both OPDS and Progress
    sync and revoke both in a single tap if the Kindle is lost.

### Solving the `x-auth-key: md5(password)` vs Crockford Base32 normalization trap

In OPDS (#4921), HTTP Basic sends the raw password to Quark, so the server strips hyphens and uppercases letters
before hashing — letting someone shown `K7M9-P2XQ-4VN8-R3WT-6BHY` type `k7m9p2xq4vn8r3wt6bhy`.

In KOReader `kosync` (`plugins/kosync.koplugin/main.lua:612`), the e-reader computes `userkey = md5(password)` **on
the device** and sends only that 32-char hex digest in `x-auth-key`. The server never sees the plaintext string, and
`md5("k7m9p2xq4vn8r3wt6bhy")` != `md5("K7M9-P2XQ-4VN8-R3WT-6BHY")`!

**Clean solution:** When a device password is created with `books:koreader` enabled, compute and store **salted
SHA-256 verifiers** over the MD5 of the **four canonical spellings** of the generated 20-char Crockford Base32 secret
(using the row's 16-byte random `salt`):

1. `SHA-256(salt || hex(md5("k7m9p2xq4vn8r3wt6bhy")))` — lowercase, no hyphens *(what we show for e-ink typing)*
2. `SHA-256(salt || hex(md5("K7M9-P2XQ-4VN8-R3WT-6BHY")))` — uppercase, grouped *(what Copy puts on the clipboard)*
3. `SHA-256(salt || hex(md5("K7M9P2XQ4VN8R3WT6BHY")))` — uppercase, no hyphens
4. `SHA-256(salt || hex(md5("k7m9-p2xq-4vn8-r3wt-6bhy")))` — lowercase, grouped

Store these four 32-byte digests in a `koreader_verifiers BYTEA` column (128 bytes when enabled, `NULL` for OPDS-only
passwords) on `device_passwords`.

Why this holds up under security review:
- **Raw MD5 is never stored** in PostgreSQL (every stored verifier is salted SHA-256).
- **100-bit entropy is preserved:** Because the input to MD5 is a 100-bit CSPRNG secret (never a human-chosen
  password), MD5's speed and collision weaknesses do not yield a preimage attack (`2^100` search space still holds
  against a leaked database or eavesdropped header).
- **Constant-time verification:** Reject any `x-auth-key` that is not 32 lowercase hex characters (`[0-9a-f]{32}`),
  then run `subtle.ConstantTimeCompare` across all active `books:koreader` rows for `x-auth-user` (`<= 20` rows × 4
  digests = at most 80 SHA-256 checks, `< 0.05 ms`), running a dummy compare when the user has none.
- **Zero breakage for users:** Typing `k7m9p2xq4vn8r3wt6bhy` on a Kindle keyboard *and* copy-pasting
  `K7M9-P2XQ-4VN8-R3WT-6BHY` on an Android Boox both succeed on the first try.
- **Zero exposure of real account passwords:** Quark's real account password and `authKey` are never hashed into
  `koreader_verifiers`. `internal/server/extension_contract_test.go` remains byte-for-byte unchanged, and accounts
  with TOTP 2FA work without friction.

### Network reach, TLS, rate limits, and threat model

`/kosync/*` inherits the exact same security perimeter designed for `/opds/*` in #4921:

- **Private networks only:** Same client-IP guard (`127.0.0.0/8`, `::1`, RFC 1918, link-local, IPv6 ULA `fc00::/7`,
  Tailscale `100.64.0.0/10`); public IPs are rejected with `403 Forbidden` before touching auth or the database.
- **HTTPS TLS 1.3 only:** Same Quark listener; KOReader bundles OpenSSL/LuaSec and handles Quark's self-signed LAN
  certificate out of the box (no plaintext HTTP downgrade).
- **Isolated lockout (`KosyncLoginGuard`):** Dedicated `ratelimitutil.LoginGuard` with key prefix `kosync:`
  (`5 / 20 / 50` failures -> `30s..15m`), so a revoked or mistyped sync password on a Kindle never locks the owner
  out of Quark web/mobile or OPDS.
- **Authenticated rate limits:** Per device-password token bucket of `5 req/s`, burst `20` (enough to drain
  `KOSyncQueue` cleanly after a trip while blocking buggy sync loops).
- **Strict account & book authorization:** Every request verifies `StatusActive`, `AppBooks` grant (returning `403`
  if revoked), and `accessutil.Access` read permission on the matched book. Removing Books access or revoking a folder
  immediately stops sync for that book.
- **Lifecycle revocation:** Identical to #4921 — deleting the device password in Settings, disabling/deleting the
  account, or recovering the account (`POST /auth/recover`) revokes `/kosync/*` access immediately.
- **Honest client-side boundary:** KOReader saves `userkey = md5(password)` in plaintext in `settings/kosync.lua` on
  the e-reader. If the e-reader is lost or sold, the blast radius is strictly limited to reading progress (and OPDS
  downloads if enabled on that credential) — never Files, Photos, Chat, Calendar, Vault, or Settings — and one tap
  on **Remove** in Settings cuts it off.

## Decision 5: conflicts and the "picked up where you left off" experience

### Newer timestamp wins (matching #4849 and #4920)

| Scenario | What happens | What the reader sees |
| --- | --- | --- |
| **Read on KOReader, then open in Quark** | `PUT /kosync/syncs/progress` writes `reading_state` with `updated_at = serverNow` and `device_name`. When Quark opens the book, `BookReaderController.load` (and `PdfReaderController` / `ComicReaderController` once #4920 adds `ReadingPlaceStore` there) sees `serverTime > localTime` and adopts the newer place. | Opens at the synced place and shows Quark's existing quiet `BookResumeNotice`: *"Picked up where you left off on Paperwhite"* with **Go back** and dismiss. |
| **Read in Quark, then open in KOReader** | Quark saves via `PUT /api/v1/reading`, clearing any stale `koreader_sync_state.xpointer` and bumping `reading_state.updated_at`. When KOReader pulls `GET /kosync/syncs/progress/:doc`, Quark returns `timestamp = updated_at.Unix()`, `percentage`, `progress` (exact page for PDF/comic, `""` for reflowable), `device = device_name`, `device_id = "quark"`. KOReader (`main.lua:908-946`) checks `body.timestamp > self.last_page_turn_timestamp` (`self_older == true`). | KOReader follows its **Sync to a newer state** setting: by default **Prompt** (*"Sync to latest location 42% from device 'Dana's iPhone'?"*), or jumps silently if set to **Silently**. |
| **Read in Quark offline (#4920) AND on KOReader online** | Suppose the phone was offline at 10:00 AM (queued `clientUpdatedAt = 10:00`), and KOReader pushed at 11:00 AM (`updated_at = 11:00`). When the phone reconnects at 12:00 PM, #4920's LWW guard on `PUT /api/v1/reading` sees `10:00 < 11:00`, keeps KOReader's 11:00 AM place, and returns it to the phone. Conversely, if the phone read at 11:30 AM (`11:30 > 11:00`), the phone wins. | Newer timestamp wins cleanly; whichever device lost sees the resume notice on next open. |
| **Read on KOReader A, then KOReader B (no Quark open in between)** | KOReader A's exact XPointer, `device`, and `device_id` remain intact in `koreader_sync_state`. KOReader B pulls the exact XPointer and `timestamp`. | **100% lossless** XPointer sync between KOReader devices. |

### Friendly device name on the resume notice

KOReader defaults its `device` field to `Device.model` (strings like `Kobo_clara_hd` or `KindlePaperwhite4`), unless
the user explicitly sets **Hostname for sync** (`kosync_hostname`). Meanwhile, the user already typed a clean friendly
label (*"Paperwhite"*, *"Kobo Clara"*) when creating the device password in Quark Settings.

- **Recommendation:** Store the friendly `device_passwords.label` as `reading_state.device_name` by default when
  `PUT /kosync/syncs/progress` arrives — unless the user explicitly customized KOReader's **Hostname for sync** (or
  always prefer `device_passwords.label` for Quark's notice while echoing KOReader's raw `device` back to KOReader so
  KOReader's own `body.device == Device.model and body.device_id == self.device_id` self-check at `main.lua:871`
  stays exact!).
- **Why echoing raw `device` back to KOReader matters:** Look at `kosync.koplugin/main.lua:871`:
  `if body.device == Device.model and body.device_id == self.device_id then ... "Latest progress is coming from this device."`
  If Quark replaced `body.device` with `"Paperwhite"` on `GET /kosync/syncs/progress/:doc`, KOReader would fail that
  equality check and think its *own* last push came from another device! Keeping `koreader_sync_state.raw_device` for
  `GET /kosync/...` while writing `device_passwords.label` to `reading_state.device_name` satisfies both sides cleanly.

### Honest protocol limitation: KOReader's offline queue carries no client timestamp

Verified in `plugins/kosync.koplugin/KOSyncQueue.lua` and `api.json`: when KOReader is offline (for example, on a
flight with Wi-Fi off), it records `queued_at` locally in `kosync_queue.lua`, **but `PUT /syncs/progress` has no
`timestamp` field**. When Wi-Fi reconnects, `KOSync:drainQueue` sends the queued progress as an ordinary `PUT`, and
any `kosync` server can only stamp `serverNow`.

- **Concrete edge case:** You read to 30% on an offline Kindle at 9:00 AM, read ahead to 50% on your phone at 11:00 AM,
  and reconnect the Kindle at 12:00 PM. In `onReaderReady` (`main.lua:192`), KOReader drains its offline queue *before*
  pulling, so the 9:00 AM `30%` push arrives at 12:00 PM and overwrites `50%`.
- **Why we should not silently reject backward percentages:** Rejecting `incoming.percentage < current.progress` would
  break legitimate re-reading or jumping back to check an earlier chapter.
- **Practical mitigation:** Accept standard `kosync` arrival-time LWW, document this clearly in setup help (*"Sync
  KOReader before switching away when possible"*), and rely on Quark's **Go back** button on `BookResumeNotice` for
  one-tap recovery if a delayed Kindle drain ever rolls your phone back.

## Decision 6: what the person does on the e-reader (plain steps)

Setup is designed to take under two minutes with zero jargon, reusing the exact one-time setup card from #4921.

### Step 1 — In Quark (phone or computer)

1. Open **Settings > Account > Reading apps & e-readers** (or tap **Read on another device** in the Books menu).
2. Tap **Add reading app**, give your e-reader a friendly name (such as *"Kobo Clara"* or *"Paperwhite"*), tick
   **Keep reading place in step with KOReader**, and confirm your Quark password.
3. Quark shows your one-time setup card with:
   - **Catalog address (OPDS):** `https://quark.local/opds` *(plus LAN IP / Remote Access selector)*
   - **Progress sync address:** `https://quark.local/kosync` *(same host selector)*
   - **Username:** `<your Quark username>`
   - **Reading app password:** `k7m9p2xq4vn8r3wt6bhy` *(shown in lowercase without dashes for fast e-ink typing, or
     copyable with dashes as `K7M9-P2XQ-4VN8-R3WT-6BHY`)*

### Step 2 — On the e-reader (KOReader)

With any book open in KOReader (KOReader's **Progress sync** menu appears while a document is open):

1. Tap the top of the screen to open the menu, then tap **Tools** (the wrench icon) -> **Progress sync**.
2. Tap **Custom sync server**, type `https://quark.local/kosync` (or the LAN IP / Remote Access address shown by
   Quark), and tap **OK**.
3. Tap **Register / login**, enter your **Username** and **Reading app password**, and tap **Login** *(do not tap
   Register — Quark accounts are managed only in Quark)*. You should see *"Logged in to KOReader server."*
4. Recommended switches in the same **Progress sync** menu:
   - **Auto sync:** turn **On** if you want KOReader to sync automatically when you open, close, or sleep a book.
   - **Document matching method:** keep **Binary** *(default)* when you downloaded the book from Quark's OPDS catalog.
     Switch to **Filename** only if you converted or re-packed the file outside Quark while keeping the same filename.
   - **Sync to a newer state:** keep **Prompt** *(default — asks before jumping)* or choose **Silently** to jump
     automatically.

### Step 3 — Everyday reading

- **E-reader -> Phone:** Read a chapter on KOReader, then close the book or put the e-reader to sleep (or tap **Tools
  -> Progress sync -> Push progress from this device now**). Open the same book in Quark on your phone — it opens
  right where you left off with *"Picked up where you left off on Kobo Clara"* and a **Go back** button.
- **Phone -> E-reader:** Read in Quark on your phone. Open the book on KOReader (while on home Wi-Fi or Quark Remote
  Access) — KOReader asks *"Sync to latest location 42% from device 'Dana's iPhone'?"* Tap **Yes**.

### Plain-language expectations shown in Settings help

- Works on **home Wi-Fi** and **Quark Remote Access** (never over the public internet).
- Keeps your **reading place** in step — highlights, bookmarks, notes, and reading time stay in Quark.
- **PDFs and comics** land on the exact page; **EPUBs and other reflowable books** land within a page or two.

## Deliberately not covered in v1

- **Highlights, bookmarks, and notes from KOReader** (`.sdr` sidecar files — `kosync` only syncs current position,
  never annotations).
- **Reading statistics from KOReader** (`statistics.sqlite3` — separate plugin, not part of `kosync`).
- **Public internet exposure** — `/kosync/*` stays strictly private-network-only like `/opds/*` (#4921).
- **Server-side CREngine DOM XPointer emulation** — Option L2 above; revisit only if real users report unacceptable
  drift on illustrated EPUBs.
- **Plain-text (`.txt`) matching** — `.txt` files are not indexed in `book_library` today.
- **Proprietary e-reader sync protocols** — Amazon Kindle WhisperSync, Kobo Sync API, PocketBook Cloud.

## Follow-up build tickets

> **Gating note:** Do not file or schedule these tickets until OPDS (#4921) ships, real KOReader users ask for
> progress sync, and the owner signs off on the [open questions](#open-questions-for-the-owner) below. All five attach
> to epic #4832; Tickets 1–5 also build on #4921 (`device_passwords`, private-network guard) and #4920 (LWW
> `reading_state`, `ReadingPlaceStore` on PDF/comics).

1. **`books: index KOReader partial-MD5 and filename hashes in book_library`** — **Size: S.**
   *Waits for: nothing (independent schema & scanner work).*
   Add a migration adding `koreader_hash` and `filename_md5` (with partial indexes) to `book_library`, implement
   `partialMD5` over `vfs.File.ReadAt` (at most 12 × 1 KiB reads at offsets `0`, `1024 << (2*i)` for `i = 0..10`)
   with test vectors verified against KOReader's `util.partialMD5`, populate both during `indexFile` (skipping
   `format = 'audiobook'`) and bump `ScannerVersion` to `4`, update `MoveBooks` to recompute `filename_md5` on rename,
   and add sqlc lookup queries by `koreader_hash` and `filename_md5`.
   **Difficulty: standard (well-scoped migration, deterministic hash utility with fixture tests, and scanner update).**

2. **`auth: extend device_passwords with books:koreader scope and salted MD5 verifiers`** — **Size: S.**
   *Waits for: #4921 Ticket 1 (`device_passwords` table & management API).*
   Add `books:koreader` scope support and nullable `koreader_verifiers BYTEA` (4 × 32-byte `SHA-256(salt || hex(md5(form)))`
   covering lowercase/uppercase with and without hyphens) to `device_passwords`, add constant-time
   `VerifyKOReaderDevicePassword` in `pkg/util/authutil/device_password.go` with 1-minute throttled `last_used_at`,
   accept `scopes` on `POST /api/v1/auth/device-passwords`, and confirm `internal/server/extension_contract_test.go`
   passes unchanged.
   **Difficulty: hard (security-sensitive verifier derivation, constant-time multi-form comparison, and scope isolation).**

3. **`reading: percentage-fallback locator resolution and KOReader sync state storage`** — **Size: M.**
   *Waits for: #4920 Ticket 1 (LWW `reading_state`) and Ticket 1 above.*
   Add a migration for `koreader_sync_state` (preserving KOReader's raw XPointer, `raw_device`, `device_id`, and
   close-echo guard beside `reading_state`, cleared when Quark writes a newer place) and capped
   `koreader_unmatched_progress` (if Option U1 is approved). Teach `ReadingState` (`lib/models/reading_state.dart`)
   and `BookReaderController.load` (`lib/controllers/book_reader_controller.dart`) to decode
   `{"progress": P, "chapterHint": C}` locators using `chapterStarts`, guarded `±1`-chapter `DocFragment` snapping,
   and `block.characters` weighting — surfacing `BookResumeNotice` with **Go back** just like native Quark sync.
   **Difficulty: hard (cross-engine locator conversion, close-echo invariant, and resume-notice integration).**

4. **`kosync: KOReader Progress sync HTTP endpoints at /kosync/*`** — **Size: M.**
   *Waits for: Tickets 1, 2, and 3.*
   Create `internal/kosync/` mounted at `/kosync` and `/kosync/*` ahead of `setupStaticRoutes` in
   `internal/server/routes.go`: reuse #4921's private-network-only guard (`403` on public IPs), enforce
   `x-auth-user` / `x-auth-key` against `books:koreader` device passwords with isolated `KosyncLoginGuard` (`kosync:`
   prefix), `5 req/s` burst `20` per-credential rate limit, `StatusActive` + `AppBooks` grant + `accessutil.Access`
   checks. Implement `GET /healthcheck`, `POST /users/create` (`402` disabled), `GET /users/auth`,
   `PUT /syncs/progress`, `GET /syncs/progress/:document`, and `403` refusals for `/users/me` and `/users/password`.
   Include integration tests for EPUB/PDF/comic conversion, KOReader-to-KOReader XPointer round-trip, close-echo
   guard, filename ambiguity refusal, cross-account isolation, lockout isolation, and private-network blocking.
   **Difficulty: hard (external wire protocol, bidirectional format conversion, close-echo guard, and security tests).**

5. **`settings: KOReader progress sync toggle and setup steps in Reading apps & e-readers`** — **Size: S.**
   *Waits for: #4921 Ticket 4 (Settings UI) and Tickets 2 & 4 above.*
   Add the *"Also keep reading place in step with KOReader"* checkbox (and optional *"Progress sync only"* choice) to
   the **Add reading app** dialog, display the copyable `/kosync` Progress sync address and lowercase-without-dashes
   password hint on the one-time setup card, and add plain-language KOReader Progress sync steps and accuracy caveats
   to the collapsible help section.
   **Difficulty: standard (focused extension to the existing Reading apps & e-readers Settings UI with widget tests).**

## Open questions for the owner

1. **Hold implementation until OPDS (#4921) ships and people ask?** Confirm recording this design now and leaving
   Tickets 1–5 unscheduled until #4921 is out in real use and KOReader owners ask for progress sync.
2. **One shared device password for OPDS + KOReader sync, or always separate?** Confirm allowing a single **Reading
   app password** per e-reader to cover both `/opds/*` and `/kosync/*` via an opt-in checkbox (with **Progress sync
   only** also available), rather than forcing Kindle/Kobo owners to create and manage two separate passwords for the
   same device.
3. **Is "within a few pages" (Option L1) acceptable for reflowable books?** Confirm percentage + guarded EPUB
   `DocFragment` chapter hint + `block.characters` resolution (~1–4 pages on typical novels; exact page on PDFs and
   comics; lossless KOReader-to-KOReader) rather than building a fragile server-side CREngine DOM parser (Option L2).
4. **Sideloaded books not stored in Quark (Option U1 vs U2):** Confirm keeping a small capped fallback table (<= 500
   entries/account, Option U1) so two KOReader devices still sync sideloaded books and never stall in `KOSyncQueue`,
   or prefer ignoring unmatched books (`200` no-op, Option U2).
5. **Display name on Quark's *"Picked up where you left off on…"* notice:** Confirm showing the friendly device label
   from Settings (e.g., *"Paperwhite"*) in Quark while echoing KOReader's raw `device` field back to KOReader so its
   own same-device check stays intact.
