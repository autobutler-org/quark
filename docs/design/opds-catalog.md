# Book catalog for other reading apps and e-ink devices (OPDS)

<!-- cspell:ignore opds OPDS opensearch OpenSearch opensearchdescription KOReader kosync LuaSec PocketBook Boox Librera MapleRead KyBook Yomu Cantook Aldiko Thorium EDRLab Readest Mihon Tachiyomi Readium RWPM Rakuten Crockford CSPRNG ABCDEFGHJKMNPQRSTVWXYZ iosemutil ratelimitutil serverutil accessutil authutil tlsutil storageutil mobipocket fictionbook comicbook Calibre Kavita Komga Paperwhite Kobo Clara CGNAT Tailscale tailnet MagicDNS atompub -->

**Status: Proposed** (#4921, part of #4832 under #4817). The owner delegated the tool choice; this pull request adds
the design document only and changes no app code. The [open questions](#open-questions-for-the-owner) at the end
record what still needs the owner's sign-off before the implementation tickets are filed and attached to #4832.

## The decision in short

A person who owns a Kindle or Kobo running KOReader, a PocketBook, an Onyx Boox, or a tablet reading app should be
able to add their Quark once, browse their books with covers, search by title, author, or series, and download a book
to read there — without weakening Quark's account security or per-account file permissions.

1. **Serve OPDS 1.2 (Atom XML) in v1; layer OPDS 2.0 (JSON) on top later.** OPDS 1.2 is the only version spoken by
   KOReader, PocketBook, Moon+ Reader, Librera, and every iOS/Android reading app. Mount it at the short path `/opds`
   (outside `/api/v0`) so it is easy to type on an e-ink keyboard and cleanly separated from Quark's app API. Keep the
   catalog queries format-agnostic in Go so OPDS 2.0 (`application/opds+json`) can be added later at `/opds/v2` as a
   second serializer over the same data.
2. **Expose the exact same books `GET /api/v0/books` gives that person.** Include **Continue reading**, **Recently
   added**, **All books**, **By author**, **By series**, **My collections** (#4894), **By format**, OpenSearch
   metadata search, safe server-re-encoded covers, and streamed book downloads with `Range` resume support. Leave
   audiobooks out of OPDS 1.2 in v1.
3. **Never accept an account password or `authKey` over OPDS HTTP Basic.** Introduce revocable, server-generated
   **device passwords** (named **Reading app passwords** in Settings) — 20 characters of Crockford Base32 (100 bits
   of entropy), shown once after confirming the account's current password, scoped strictly to `/opds/*`, compatible
   with TOTP 2FA, and stored as per-row salted SHA-256 hashes. `/api/v0/auth/*`, `/api/v0/vault/*`, and
   `internal/server/extension_contract_test.go` do not change at all.
4. **Private networks only by default (home Wi-Fi and Quark Remote Access, never the public internet).** Reject
   requests from public client IPs with `403 Forbidden`, keep HTTPS-only (no weakening TLS 1.3), and be upfront in the
   setup sheet about which apps accept Quark's self-signed home certificate versus needing a trusted cert.
5. **Separate failed-auth lockout from authenticated browsing.** Use a dedicated `OpdsLoginGuard` (so a mistyped or
   revoked password on an e-reader never locks the owner out of Quark's web or mobile app) and generous authenticated
   limits so loading a 50-book page with 50 covers never trips `429 Too Many Requests`.
6. **Leave KOReader progress sync (#4922) as a clean follow-on.** Carry a `scope` column on `device_passwords` so
   #4922 can extend the same credential management UI later without painting it into a corner over KOReader's
   `x-auth-key: md5(password)` quirk.

## Context: what already exists on `origin/main`

Quark already has nearly every piece an OPDS catalog needs on the books, covers, streaming, and auth sides. Grounding
the design in what is already shipped avoids duplicating logic and protects existing contracts.

| Area | What exists today | What OPDS reuses — and what must stay untouched |
| --- | --- | --- |
| **Book library & shelves** (`internal/books/routes.go`, `library.go`, `collections.go`, `sql/queries/books.sql`, `090_book_library.up.sql`) | `book_library` indexes EPUB, PDF, FB2, MOBI, AZW3/AZW, CBZ, CBR, CB7, CBT, and audiobooks across internal and USB drives with a stable `id` (preserved across re-scans and `MoveBooks`), `title`, `sort_title`, `authors`, `author_sort`, `series`, `series_index`, `language`, `publisher`, `published`, `description`, `identifiers`, `cover_kind`, `cover_path`, `size`, `mtime`. `ListLibrary` pages with opaque cursors and joins `reading_state`; `ListAuthors`, `ListSeries`, and `ListCollections` (#4894) enforce `accessutil.Access`; `book_edits` (#5228, #5229) overlay corrected metadata and chosen covers directly onto `book_library`. | **Reuse:** `ListLibrary`, `ListAuthors`, `ListSeries`, `ListCollections`, `ListCollectionBooks`, and `book_library.id`. **Small gap to add:** `ListLibrary` filters by substring `q`, not exact author or series name, and does not yet sort a series feed by `series_index ASC`. Adding exact `Author` / `Series` filters and `SortSeries` in Ticket 2 gives clean author and series feeds. |
| **Book covers** (`internal/photos/book_covers.go`, `internal/thumbnails/routes.go:519-581`) | `PrepareBookCover` and `GenerateBookCover` extract covers (EPUB package, Calibre sidecar, or user-chosen cover) under `iosemutil.Decode`, always re-encode them to safe on-disk cached JPEGs (`SizeMd` = 240 px, `SizeLg` = 400 px), and serve them with ETag and version. PDFs without a sidecar cover reuse client-rendered thumbnails (`photos.FromClientThumbnail`) when available, or return `errPDFNeedsClient`. | **Reuse:** `photos.PrepareBookCover`, `GenerateBookCover`, `FromClientThumbnail`, and `iosemutil.Decode` directly from the OPDS cover handler — so device passwords never need access to `/api/v0/thumbnails/*`, and untrusted cover bytes inside books are never served raw. |
| **File downloads** (`internal/files/handlers_transfer.go:210`, `pkg/vfs/`) | Downloads open the file through `vfs.FilesFS` and stream via `http.ServeContent`, supporting `HEAD` and RFC 7233 `Range` requests with zero full-file RAM buffering. | **Reuse:** Same `vfs.FilesFS` + `http.ServeContent` streaming pattern directly from the OPDS download handler — so device passwords never need access to `/api/v0/files/download`. |
| **Auth, Basic auth & extension contract** (`internal/server/middleware/middleware.go`, `pkg/util/authutil/authutil.go:1290-1356`, `internal/server/extension_contract_test.go`, `internal/auth/totp.go`, `internal/auth/connect_code.go`) | Quark never accepts raw passwords (`/auth/login` and `AuthenticateBasic` return HTTP `426` `ErrAppTooOld`); clients derive `authKey = HKDF(Argon2id(password, salt), "auth")`. `AuthenticateBasic` takes `authKey` as the Basic password, refuses accounts with TOTP 2FA (`ErrTotpRequired`), and sends no `WWW-Authenticate` challenge. `TestExtensionContract` pins `/api/v0/auth/salt`, `/auth/login`, `/auth/logout`, `/vault/key`, `/vault/items` (including the exact `"authentication required"` 401 text). Sensitive auth actions (`setupTotp`, `PUT /auth/password`) require a signed-in session plus re-confirming `authKey`; `issueConnectCode` requires a real session (`sessionID`). | **Keep untouched:** Every `/api/v0/auth/*` and `/api/v0/vault/*` route pinned by `TestExtensionContract`, plus `requireAuth`'s chain for `/api/*`. **Reuse patterns:** Session-only + `authutil.VerifyPassword` confirmation when creating a device password, and `middleware.RequireApp(AppBooks)` on OPDS requests. |
| **Scoped third-party credential precedent** (`pkg/util/authutil/calendar_key.go`, `internal/calendar/link.go`, `088_calendar_link_keys.up.sql`, `pkg/util/serverutil/helpers.go:40`) | Calendar subscriptions (#4872) use a single revocable per-account `<selector>.<secret>` key hashed with SHA-256 (constant-time compare), throttled `last_used_at` updates (`calendarKeyTouchInterval = time.Minute`), shown once, scoped strictly to `GET /calendar/ical`. | **Reuse patterns:** SHA-256 constant-time verification for high-entropy server-generated secrets, 1-minute `last_used_at` throttling, show-once creation UX. **What differs:** OPDS needs **multiple named credentials per account** (one per reading device) sent via **HTTP Basic**, not a single query-string token. |
| **Rate limiting & lockout** (`pkg/util/ratelimitutil/ratelimitutil.go`) | `Limiter` provides per-key token buckets; `LoginGuard` tracks failures per `(account, IP)`, per `IP`, and per `account` (default thresholds `5 / 20 / 50`, backoff `30s..15m`), backed by PostgreSQL using SHA-256 key digests so thresholds hold across instances without storing plaintext usernames or IPs. | **Reuse:** A dedicated `LoginGuard` instance (with isolated key namespace) for failed OPDS auth, plus per-IP/per-credential `Limiter` buckets sized for OPDS browsing and search. |
| **Network reach & TLS** (`internal/server/server.go:970-1087`, `internal/settings/remote.go:735`, `docs/custom-domain.md`, `pkg/util/tlsutil/tlsutil.go:54`) | Quark serves HTTPS with `tls.VersionTLS13` minimum and a self-signed cert by default (`EnsureSelfSignedCert`), or an operator cert (`--tls-cert`), or plain HTTP in `--insecure` / `--multi-instance` mode. Remote access is a private Tailscale tailnet (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`); custom domains are tailnet-only CNAMEs. `tlsutil.LANAddresses()` returns `.local` names and private IPv4 addresses. | **Reuse:** Private-network classification (`IsLoopback`, `IsPrivate`, `IsLinkLocalUnicast`, IPv6 ULA, `100.64.0.0/10`) to keep OPDS off the public internet, and `LANAddresses()` + `Remote.Status()` to display copyable catalog URLs. |
| **Non-`/api` routes** (`internal/server/routes.go:262,482`, `internal/sites/routes.go`, `internal/server/frame/frame.go`) | `/sites/<slug>/*` and `/frame` are mounted directly on the Gin engine ahead of the SPA `NoRoute` fallback, outside `requireAuth`'s `/api/` prefix check (`middleware.go:148`). | **Reuse:** Mount `/opds` and `/opds/*` directly on the Gin engine ahead of the SPA fallback, guarded by its own dedicated OPDS middleware stack. |

## Decision 1: OPDS version (1.2 Atom now, 2.0 JSON later)

### The three real options

| Option | Wire format | Trade-offs |
| --- | --- | --- |
| **Option V1: OPDS 1.2 (Atom XML) in v1, OPDS 2.0 (JSON) additive later** *(recommended)* | Atom 1.0 XML (`application/atom+xml;profile=opds-catalog`) + OpenSearch 1.1 XML in v1; OPDS 2.0 (`application/opds+json`, Readium Web Publication Manifest) added later at `/opds/v2` over the same Go catalog service. | **For:** Works immediately with **100%** of target e-ink devices and reading apps (KOReader, PocketBook, Moon+ Reader, Librera, Panels, MapleRead, KyBook, Cantook, Thorium). Smallest Go surface (stdlib `encoding/xml`, zero new Go dependencies). Leaves a clean, non-breaking path to OPDS 2.0 when richer features (grouped facets, audiobook manifests, OPDS Auth Document) matter. **Against:** XML feeds are slightly more verbose than JSON (mitigated by 50-entry pagination and gzip). |
| **Option V2: OPDS 2.0 (JSON) only** | JSON (`application/opds+json`) only. | **For:** Cleaner modern JSON schema. **Against:** **Breaks the primary target.** KOReader, stock PocketBook, Moon+ Reader, Librera, and KyBook 3 do **not** speak OPDS 2.0 (KOReader's OPDS browser is strictly Atom 1.2). Shipping 2.0 alone leaves Kindle/Kobo e-ink readers unable to connect. |
| **Option V3: Ship both 1.2 and 2.0 in v1** | Dual serializers, dual schemas, dual test suites from day one. | **Against:** Doubles specification surface, edge cases, and review size in v1 for almost no user gain (every OPDS 2.0 app — Thorium, Panels, Cantook, Readest — also speaks OPDS 1.2). |

**Recommendation: Option V1.** Ship rock-solid OPDS 1.2 in v1; structure `internal/opds/` as two thin layers — a
protocol-neutral catalog query service (wrapping `internal/books`) and an Atom 1.2 XML renderer — so OPDS 2.0 is a
self-contained follow-up (Ticket 6, shipped in #5483) at `/opds/v2` and via `Accept: application/opds+json` on `/opds`.

### Route prefix: `/opds` vs `/api/v0/opds`

| Option | Root URL a person types on an e-ink keyboard | Trade-offs |
| --- | --- | --- |
| **Option R1: `/opds`** *(recommended)* | `https://quark.local/opds` (24 chars) | **For:** Short enough to type accurately on a Kindle/Kobo touch keyboard; matches industry convention (Calibre-Web `/opds`, Komga `/opds/v1.2/catalog`, Kavita `/api/opds`); lives outside `/api/v0` just like `/frame` and `/sites`, so it uses its own dedicated OPDS auth middleware with zero chance of changing `requireAuth` or `TestExtensionContract`, and does not distort Huma OpenAPI 3.1 JSON schemas with Atom XML endpoints. **Against:** Must be registered ahead of the Flutter SPA `NoRoute` fallback (exact same pattern as `/frame` and `/sites`, plus verify `/opds` is not a Flutter route in `lib/router.dart`). |
| **Option R2: `/api/v0/opds`** | `https://quark.local/api/v0/opds` (31 chars) | **Against:** Longer to type on e-ink, forces special-casing inside `requireAuth`'s `/api/` middleware chain (which has to remain exact for `TestExtensionContract`), and ties a standard external protocol URL to Quark's internal `/api/v0` versioning. |

**Recommendation: Option R1 (`/opds`).** Keep the management endpoints (creating, listing, and revoking device
passwords from Settings) under `/api/v0/auth/device-passwords` as normal authenticated Huma JSON endpoints, and mount
the OPDS catalog itself at `/opds` and `/opds/*` ahead of `setupStaticRoutes`.

## Decision 2: what the catalog exposes (shelves, series, authors, search, covers, downloads)

### Visibility rule and format scope

- **Exact parity with `GET /api/v0/books`:** Every feed, group count, search result, cover, and download includes only
  books on mounted drives (`vfs.FilesNamespaces`) that pass `access.Check(serial, relPath, accessutil.Read).Readable`
  for the authenticated account, with `book_edits` metadata and chosen-cover corrections (#5228, #5229) already
  applied in `book_library`. Trash and backup folders are never exposed.
- **Supported formats in OPDS 1.2:** Every readable book and comic format Quark indexes:
  `epub`, `pdf`, `fb2` (`.fb2`, `.fbz`, `.fb2.zip`), `mobi` (`.mobi`, `.azw`), `azw3`, and comics (`cbz`, `cbr`,
  `cb7`, `cbt`).
- **Audiobooks (`format = 'audiobook'`) excluded in v1:** `.m4b` files and multi-file folder audiobooks (#4932) are
  filtered out of OPDS 1.2 feeds. OPDS 1.2 has no standard way to represent a folder of 40 MP3 chapters as one
  downloadable book, and e-ink OPDS clients cannot play `.m4b` audiobooks. Filtering `format <> 'audiobook'` avoids
  broken entries on Kindles and Kobos; OPDS 2.0 (which supports Readium Audiobook Manifests) can revisit audiobooks
  later.
- **While a drive's first backfill is still running:** `GET /api/v0/books` temporarily appends not-yet-indexed files titled
  from filenames without stable `book_library.id` rows. OPDS lists only drives whose `book_library` backfill has
  completed (so every entry has a stable `book_library.id`, real metadata, and working covers); if no drive has
  finished backfilling yet, feeds return valid empty Atom XML with a plain subtitle (*"Your library is still being
  indexed"*).

### Complete OPDS 1.2 route map

Every Atom feed sets `Content-Type: application/atom+xml;profile=opds-catalog;kind=<navigation|acquisition>;charset=utf-8`
and `Cache-Control: private, no-store` on feeds (so shared caches never cross-serve household accounts).

| Route | Kind | Backing Quark query & ordering |
| --- | --- | --- |
| `GET /opds` (and `/opds/`) | Navigation | Root catalog linking to: **Continue reading**, **Recently added**, **All books**, **By author**, **By series**, **My collections** (only shown if the account has >= 1 collection), **By format**, plus `<link rel="search" type="application/opensearchdescription+xml" href="/opds/opensearch.xml"/>`. |
| `GET /opds/continue` | Acquisition | `books.ListLibrary` with `Status: StatusReading`, `Sort: SortRecent`, excluding `audiobook`. Matches Quark's **Continue reading** shelf for that account. |
| `GET /opds/recent` | Acquisition | `books.ListLibrary` with `Sort: SortAdded` (newest indexed first), excluding `audiobook`, cursor-paginated. |
| `GET /opds/all` | Acquisition | `books.ListLibrary` with `Sort: SortTitle`, excluding `audiobook`, cursor-paginated. |
| `GET /opds/authors` | Navigation | `books.ListAuthors` (excluding audiobook-only authors): one navigation entry per author with book count and representative cover thumbnail, ordered alphabetically case-insensitively. |
| `GET /opds/authors/:author` | Acquisition | Exact case-insensitive author match (new `Author` filter on `ListLibraryParams`, Ticket 2), ordered by `sort_title`, cursor-paginated. |
| `GET /opds/series` | Navigation | `books.ListSeries` (excluding audiobook-only series): one navigation entry per series with book count and representative cover thumbnail. |
| `GET /opds/series/:series` | Acquisition | Exact case-insensitive series match (new `Series` filter on `ListLibraryParams`, Ticket 2), ordered by `series_index ASC, sort_title ASC`, cursor-paginated. |
| `GET /opds/collections` | Navigation | `books.ListCollections` (#4894): the authenticated account's own private collections, each with its readable book count and cover thumbnail. Another account's collections never appear. |
| `GET /opds/collections/:id` | Acquisition | `books.ListCollectionBooks` (filtered to exclude audiobooks), ordered oldest-added-first (matching Quark Books). An ID belonging to another account answers `404 Not Found`. |
| `GET /opds/formats` | Navigation | Fixed navigation links for formats that have at least one readable book for this account: **EPUB**, **PDF**, **Comics** (`cbz`/`cbr`/`cb7`/`cbt`), **Kindle** (`mobi`/`azw3`), **FictionBook** (`fb2`). |
| `GET /opds/formats/:format` | Acquisition | `books.ListLibrary` filtered by `Format`, ordered by `SortTitle`, cursor-paginated. |
| `GET /opds/opensearch.xml` | OpenSearch 1.1 | Declares `<Url type="application/atom+xml;profile=opds-catalog;kind=acquisition" template="/opds/search?q={searchTerms}"/>` (relative URLs or scheme+host resolved from the incoming request's `Host`, never hardcoded). |
| `GET /opds/search?q=...` | Acquisition | `books.ListLibrary` with `Query: q` (`LikePattern` over `title`, `authors`, `series`, case-insensitive), excluding `audiobook`, cursor-paginated. Note: searches library metadata, **not** full-text chapter contents (`GET /books/search`), keeping searches fast (< 20 ms) and safe from CPU exhaustion. |
| `GET /opds/books/:id/cover` | Image (`image/jpeg`) | Full-size OPDS cover (`photos.SizeLg`, 400 px) served via `photos.PrepareBookCover` + `GenerateBookCover` (or `FromClientThumbnail` for PDFs), bounded by `iosemutil.Decode`, with `ETag`, `Cache-Control: private, max-age=86400`, `X-Content-Type-Options: nosniff`. |
| `GET /opds/books/:id/thumbnail` | Image (`image/jpeg`) | Grid/list thumbnail (`photos.SizeMd`, 240 px) via the same safe JPEG pipeline. |
| `GET` & `HEAD /opds/books/:id/download/:filename` | Binary book file | Opens the file via `vfs.FilesFS` after `accessutil.Access` check and streams via `http.ServeContent` (zero full-file RAM buffering, full `Range` resume support, `Content-Disposition: attachment`, `X-Content-Type-Options: nosniff`). |

### Atom entry details, opaque IDs, pagination, and MIME types

- **Opaque, stable book IDs:** Every `<entry>` uses `<id>urn:quark:book:<book_library.id></id>` and URLs keyed by
  `book_library.id` (e.g. `/opds/books/412/download/Dune.epub`) rather than `(deviceSerial, relPath)`. Because
  `UpsertBook` and `MoveBooks` (`sql/queries/books.sql:11,81`) preserve `book_library.id`, IDs survive metadata
  corrections and folder moves — and Quark never leaks internal folder paths or USB drive serial numbers into OPDS
  XML. Every cover and download request resolves `id -> (device_serial, rel_path)` in SQL and immediately enforces
  `access.Check(serial, relPath, accessutil.Read).Readable`; an unknown or unreadable ID returns `404 Not Found`
  (never `403`, so IDs cannot be probed across accounts).
- **Rich Atom metadata from `book_library`:**
  - `<title>`: `book.Title` (in a series feed, optionally include `#<seriesIndex>` in subtitle or `belongsTo` so
    readers that ignore custom series tags still show reading order clearly).
  - `<author><name>...</name></author>`: one element per author in `book.Authors`.
  - `<updated>`: RFC 3339 from `max(book.ModTime, book.IndexedAt)`.
  - `<summary type="text">`: `book.Description` (already stripped to plain text in `ScannerVersion >= 2`, XML-escaped
    by `encoding/xml` so no raw HTML from an untrusted EPUB ever reaches a reading app).
  - `<dc:language>`, `<dc:publisher>`, `<dc:issued>`, `<dc:identifier>` (from `book.Identifiers` — e.g. ISBNs).
  - Series metadata: `schema:Series` / Calibre `meta` or OPDS 1.2 `<category>` + subtitle (`"Dune #1"`) so both
    KOReader and mobile apps display series order cleanly.
- **Pagination:** Default **50 entries per page** (`?cursor=<opaque>`), emitting `<link rel="next" ...>` whenever
  `ListLibraryResult.NextCursor != ""`, plus `<link rel="start" href="/opds"/>` and `<link rel="self" .../>`. Keeping
  pages to 50 entries keeps Atom XML payloads around 40–80 KiB — fast to parse on a 256 MiB Kindle — and bounds cover
  request bursts.
- **Covers:** Emit `<link rel="http://opds-spec.org/image" type="image/jpeg" href="/opds/books/412/cover?v=..."/>` and
  `<link rel="http://opds-spec.org/image/thumbnail" type="image/jpeg" href="/opds/books/412/thumbnail?v=..."/>` only
  when the book has a cover (`book.Cover.Kind != CoverNone`, or for PDFs a known client thumbnail). The `?v=` query
  carries `book.Cover.Version()` or `book.ModTime.Unix()` so reading apps refresh cached covers after a user picks a
  new cover (#5229).
- **Acquisition download URL & MIME types:** Include the sanitized original filename in the final path segment
  (`/opds/books/412/download/Dune.epub`), because KOReader, Moon+ Reader, and PocketBook rely on the URL's filename
  extension when saving the downloaded file. Exact `type` attributes and `Content-Type` headers:

| Book format | OPDS `type` & HTTP `Content-Type` |
| --- | --- |
| `epub` | `application/epub+zip` |
| `pdf` | `application/pdf` |
| `fb2` (`.fb2`) | `application/x-fictionbook+xml` |
| `fb2` (`.fbz` / `.fb2.zip`) | `application/x-zip-compressed-fb2` |
| `mobi` (`.mobi` / `.azw`) | `application/x-mobipocket-ebook` |
| `azw3` | `application/vnd.amazon.mobi8-ebook` |
| `cbz` | `application/vnd.comicbook+zip` |
| `cbr` | `application/vnd.comicbook-rar` |
| `cb7` | `application/x-cb7` |
| `cbt` | `application/x-cbt` |

## Decision 3: authentication, per-account visibility, and security review

### Hard constraint: `extension_contract_test.go` does not change

`internal/server/extension_contract_test.go` pins the request/response shapes, status codes, exact error strings
(`"authentication required"`), 426 raw-password refusal, TOTP/pending refusals, and CORS rules that
`autobutler-org/quark-browser-extensions` relies on across `/api/v0/auth/salt`, `/api/v0/auth/login`,
`/api/v0/auth/logout`, `/api/v0/vault/key`, and `/api/v0/vault/items`.

**Design invariant:** OPDS does not modify any of those endpoints, does not alter `requireAuth`'s behavior on
`/api/v0/*`, and never lets a device password authenticate any `/api/v0/*` route. `TestExtensionContract` stays
byte-for-byte unchanged.

### Comparing sign-in mechanisms for third-party OPDS clients

| Option | How the reading app signs in | Trade-offs |
| --- | --- | --- |
| **Option A1: Per-device scoped app password over HTTP Basic** *(recommended)* | User creates a named password in Settings (e.g. *"Paperwhite"*), shown once; enters `username` + device password in KOReader / Moon+ / Panels. Quark verifies it on `/opds/*` only. | **For:** Native HTTP Basic works in **every** OPDS client; works cleanly with TOTP 2FA enabled; never exposes the account's real password or `authKey`; individually revocable if a Kindle is lost or sold; credentials travel in `Authorization` header (never in URLs, Atom `<link>` attributes, or access logs); generalizes cleanly to #4922 and future third-party protocols via a `scope` column. **Against:** Requires a small new `device_passwords` table and management UI in Settings. |
| **Option A2: Account password or `authKey` over HTTP Basic** | Reuse existing `AuthenticateBasic` (`authutil.go:1337`). | **Rejected (dangerous & broken).** Quark rightly refuses raw passwords with `426`. Handing out `authKey` would grant full account access (Files, Photos, Vault ciphertext, Chat, Settings) to a third-party app that stores passwords in plaintext (`opds.lua`), breaks completely for every user with TOTP 2FA (`ErrTotpRequired`), and cannot be revoked per device without rotating the account password and re-wrapping Chat and Vault keys. |
| **Option A3: Secret token in the URL** (like `?calendarKey=`, #4872) | Embed a secret in the root URL (`/opds/<token>/...`), propagated into every `<link href>` in the XML. | **Rejected for OPDS.** Unlike calendar apps (which often lack Basic auth headers for `.ics` subscriptions), every OPDS client supports HTTP Basic. Putting a secret in URLs means every `<link>` inside cached Atom XML, client download histories, crash reports, and proxy logs contains a live credential — and some OPDS clients strip query parameters when resolving OpenSearch templates or relative pagination links. |

**Recommendation: Option A1 (Per-device scoped app passwords over HTTP Basic).**

### Credential format, generation, and storage

A person setting up KOReader on a Kindle or Kobo has to type the password on a slow e-ink keyboard. Security and
usability both win when the password is **server-generated** (never user-chosen) and **e-ink friendly**:

- **Format:** **20 characters of Crockford Base32** (alphabet `0123456789ABCDEFGHJKMNPQRSTVWXYZ` — omits visually
  ambiguous `I`, `L`, `O`, `U`), displayed in 5 groups of 4:
  ```text
  K7M9-P2XQ-4VN8-R3WT-6BHY
  ```
- **Entropy:** `20 × 5 = 100 bits` of CSPRNG entropy (`crypto/rand`), yielding `~1.26 × 10^30` possibilities — completely
  infeasible to guess online or offline even if the database were stolen.
- **Forgiving input normalization:** Before hashing/comparing, the server strips hyphens (`-`) and whitespace and
  uppercases ASCII letters (and rejects any string whose normalized length is not 20 or contains characters outside
  the Crockford Base32 alphabet — immediately distinguishing a device password from a mistakenly typed account
  password). A person typing `k7m9p2xq4vn8r3wt6bhy` in lowercase without dashes on a Kindle signs in on the first try
  with zero Shift key taps.
- **Why fast per-row salted SHA-256 (not bcrypt / Argon2id) is the right hash:**
  - Because every device password is a **100-bit CSPRNG secret** (never a human-chosen password), a fast cryptographic
    hash with a per-row 16-byte random salt (`SHA-256(salt || canonicalSecret)`) is already immune to offline cracking
    (the exact same cryptographic reasoning Quark uses for `authKey` hashes in `docs/auth.md` and `calendar_link_keys`
    in `pkg/util/authutil/calendar_key.go`).
  - Crucially, HTTP Basic is stateless: loading one 50-book OPDS page triggers **1 feed request + up to 50 parallel
    cover requests**, every single one carrying `Authorization: Basic`. Running bcrypt or Argon2id on every cover
    request would burn 50 CPU-seconds per page turn and stall a Raspberry Pi home server.
- **Lookup without exposing a secret selector:** Each account is capped at **20 active device passwords** (far more
  reading devices than any person owns). On an OPDS request for `username`, the server loads that account's active,
  non-revoked `books:opds` rows (at most 20 small rows) and runs constant-time `subtle.ConstantTimeCompare` against
  every row's `SHA-256(salt || canonicalSecret)` without short-circuiting early (or against a dummy 32-byte digest when
  the user does not exist or has zero device passwords, keeping timing uniform).
- **Schema (`device_passwords` table):**
  ```sql
  CREATE TABLE device_passwords (
      id           BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
      user_id      BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
      label        TEXT NOT NULL,                -- user-chosen name, e.g. "Paperwhite", 1..64 chars
      scope        TEXT NOT NULL,                -- 'books:opds' in v1; extensible for #4922
      prefix       TEXT NOT NULL,                -- first 4 chars (e.g. 'K7M9') for UI identification only
      salt         BYTEA NOT NULL,               -- 16 random bytes per row
      secret_hash  BYTEA NOT NULL,               -- 32-byte SHA-256(salt || canonical_secret)
      created_at   TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
      last_used_at TIMESTAMPTZ,
      revoked_at   TIMESTAMPTZ                   -- NULL while active; set on revoke (or hard-deleted)
  );
  CREATE INDEX idx_device_passwords_user_scope
      ON device_passwords (user_id, scope) WHERE revoked_at IS NULL;
  ```
- **Throttled `last_used_at`:** Update `last_used_at` at most once per minute (`time.Minute`, matching
  `calendarKeyTouchInterval` in `pkg/util/authutil/calendar_key.go:34`) so 50 parallel cover fetches never trigger 50
  database writes.

### Management API (`/api/v0/auth/device-passwords`)

All management routes live under `/api/v0/auth/device-passwords` as standard Huma-documented JSON routes:

| Route | Auth & guards | Behavior |
| --- | --- | --- |
| `GET /api/v0/auth/device-passwords` | Session only (`sessionID` present; refuses Basic, display, and device passwords). | Lists the caller's own active device passwords: `id`, `label`, `scope`, `prefix`, `createdAt`, `lastUsedAt`. Never returns `secret`, `salt`, or `secretHash`. |
| `POST /api/v0/auth/device-passwords` | Session only + `WithAuthRateLimit()` + requires caller's current `authKey` (`password` field verified via `authutil.VerifyPassword`, matching `setupTotp` in `internal/auth/totp.go:116`: `403` on wrong key, `426` on raw password) + requires `AppBooks` grant when `scope == "books:opds"`. | Validates `label` (trimmed, 1–64 chars, no control chars), checks active cap (`<= 20`), generates 20-char Crockford Base32 secret, stores salted SHA-256 hash, returns `201 Created` with the metadata plus one-time `password` (`"K7M9-P2XQ-4VN8-R3WT-6BHY"`). |
| `DELETE /api/v0/auth/device-passwords/:id` | Session only (owned by caller). | Immediately revokes (deletes) that device password; returns `204 No Content` (`404` if not owned by caller). |
| `DELETE /api/v0/auth/device-passwords` | Session only. | Revokes all of the caller's device passwords (optionally filtered by `?scope=books:opds`). |

### Request-time authentication and per-account visibility on `/opds/*`

Every request to `/opds` or `/opds/*` passes through a dedicated OPDS middleware chain (never `requireAuth`):

1. **Private-network guard** (Decision 4): reject public client IPs with `403 Forbidden` (no `WWW-Authenticate` header).
2. **Setup & DB guard:** if setup is not complete or DB is unavailable, fail closed (`503 Service Unavailable`).
3. **Challenge when absent:** if no `Authorization: Basic ...` header is present, reply `401 Unauthorized` with
   `WWW-Authenticate: Basic realm="Quark Books", charset="UTF-8"` (without counting a failure against `OpdsLoginGuard`).
4. **Lockout check:** check `OpdsLoginGuard` for `(username, clientIP)`; if locked out, reply `429 Too Many Requests`
   with `Retry-After` before touching the database.
5. **Credential check:** normalize password and verify against active `books:opds` rows for `username` in constant
   time. Never accept an account's raw password, `authKey`, session token, cookie, or calendar key. On mismatch, record
   failure in `OpdsLoginGuard` and reply `401 Unauthorized` with `WWW-Authenticate: Basic realm="Quark Books", charset="UTF-8"`.
6. **Account status & app grant checks (only after credential matches):**
   - Account must be `authutil.StatusActive` (disabled, pending, or deleted accounts fail with `401` — never leaking
     account status to unauthenticated callers).
   - Account must hold the `authutil.AppBooks` grant (`apiutil.RequireApp(c, db, authutil.AppBooks)` — if an admin
     removes Books access from a household member, their e-reader is immediately refused with `403 Forbidden`).
7. **Per-account file visibility:** build `accessutil.Access` for `Principal{UserID, IsAdmin}` via `apiutil.LoadAccess`
   and enforce it on every feed, author/series count, collection, cover, and download. Private folders belonging to
   other household accounts are completely invisible.
8. **Lifecycle revocation rules:**
   - **Device password deleted in Settings:** next request fails immediately with `401`.
   - **Account disabled or deleted:** immediately refused (`ON DELETE CASCADE` deletes rows on account deletion).
   - **Books app grant removed:** immediately refused with `403`.
   - **Account recovered (`POST /auth/recover`):** automatically revokes all `device_passwords` for that account in the
     same transaction (recovery assumes potential compromise or full credential reset).
   - **Voluntary password change (`PUT /auth/password`):** recommend revoking all `device_passwords` only when the user
     ticks an opt-in checkbox (or keeping them independent by default so rotating your main password does not force
     re-typing on every Kindle in the house — flagged as Open Question 2 for the owner).
   - **TOTP 2FA enabled:** device passwords continue to work normally, because the user already completed full login
     (including TOTP) to reach Settings and re-confirmed their `authKey` to mint the password.
   - **Admins:** an admin cannot view, create, or retrieve another household member's device passwords — only manage
     the account's active status and Books app grant.

### Security review (threat model)

| Threat | Mitigation in this design | Residual risk & honest boundary |
| --- | --- | --- |
| **E-reader lost, stolen, or sold** (KOReader saves OPDS password in plaintext `settings/opds.lua`) | Credential is valid **only** on `/opds/*` (read-only books catalog, covers, book downloads). Attacker cannot reach Files, Photos, Chat, Calendar, Vault, or Settings. Owner revokes that single device in one tap from Settings without changing their Quark password or affecting other devices. | Until revoked, whoever holds the e-reader can download books that account can read (and already has any books downloaded on the device). |
| **User mistakenly types their real Quark password into KOReader** | OPDS middleware checks only `device_passwords` (and rejects strings outside 20-char Crockford Base32). Real password is rejected with `401`, never stored, never logged, and never checked against `users.auth_key_hash`. | None on the Quark side (the user should clear the mistyped entry in the reading app). |
| **Stolen browser session tries to mint a persistent device password** | `POST /api/v0/auth/device-passwords` requires re-confirming the account's `authKey` (`authutil.VerifyPassword`), matching TOTP setup and password change. | Same trust boundary as changing a password or enabling TOTP. |
| **Online brute force or credential stuffing against `/opds`** | 100-bit CSPRNG secret (`2^100` space) + dedicated `OpdsLoginGuard` exponential lockout (`30s..15m`) + private-network-only guard blocking public internet scanners. | Negligible; online guessing cannot succeed within the lifetime of the universe. |
| **Offline cracking if Postgres backup leaks** | Per-row 16-byte random salt + SHA-256 over 100-bit CSPRNG secret. | Infeasible (`2^100` work per password). |
| **Misconfigured e-reader locks user out of main Quark app** | `OpdsLoginGuard` uses its own isolated key namespace (`opds:`), separate from `deps.LoginGuard` used by `/api/v0/auth/login`. | Worst case: that e-reader IP is temporarily throttled on `/opds` until the user updates or removes the old password. |
| **Cross-account book/collection/cover leakage** | `accessutil.Access` enforced on every feed, author/series group, collection, cover, and download; `Cache-Control: private, no-store` on feeds; unreadable or nonexistent `book_library.id` always answers `404 Not Found`. | Same guarantees as `GET /api/v0/books` and `GET /api/v0/thumbnails`. |
| **Secret leakage in logs or XML** | HTTP Basic uses the `Authorization` header (never logged by `serverutil.AccessLogger`), never a query parameter; Atom XML contains zero credentials. | None in Quark logs. |
| **Hostile book / archive / image bytes or OOM DoS** | Downloads stream via `pkg/vfs` + `http.ServeContent` (zero full-file RAM buffering); covers are always server-re-encoded JPEGs under `iosemutil.Decode`; XML is escaped by `encoding/xml`; descriptions are plain text; pagination caps pages at 50 entries. | Bounded by existing `iosemutil` and download concurrency caps. |

## Decision 4: network reach and TLS

### Reach: home Wi-Fi and Quark Remote Access only (never public internet)

Quark's security posture is private-by-default: there is no built-in port forwarding or Tailscale Funnel, and even
custom domains are tailnet-only CNAMEs (`docs/custom-domain.md`). Still, some operators run Quark behind a reverse
proxy or in Docker/Kubernetes (`--multi-instance`).

- **Default rule (hardened):** `/opds/*` enforces a **private-network-only guard**, allowing requests only when the
  resolved client IP (`c.ClientIP()`, which honors `serverutil.TrustedProxies()` when behind a reverse proxy) falls
  inside:
  - Loopback (`127.0.0.0/8`, `::1`)
  - RFC 1918 private LAN (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`)
  - Link-local (`169.254.0.0/16`, `fe80::/10`)
  - IPv6 Unique Local (`fc00::/7`, which includes Tailscale IPv6 `fd7a:115c:a1e0::/48`)
  - Tailscale / CGNAT (`100.64.0.0/10`, matching `internal/settings/remote.go:735`)
- **Public client IP behavior:** Any request from outside those ranges is immediately rejected with `403 Forbidden`
  and **no** `WWW-Authenticate` header, before touching auth or the database.
- **Zero surface when unused:** No OPDS credential works until a user explicitly creates a reading app password in
  Settings, and an admin toggle (or default-on private-only switch — see Open Question 1) keeps household behavior
  predictable. Do **not** ship a "expose OPDS to the public internet" toggle in v1.

### TLS and self-signed certificates (honest compatibility note)

Quark's default HTTPS listener uses **TLS 1.3 minimum** with a **self-signed certificate** (`internal/server/server.go:981,1080`).
Quark's own Flutter apps pin that certificate on first use (#2721), whereas third-party OPDS clients rely on their own
TLS stacks:

- **KOReader (Kindle, Kobo, PocketBook, Boox, Android):** Bundles OpenSSL/LuaSec with TLS 1.3 support and accepts
  self-signed HTTPS certificates on home Wi-Fi out of the box.
- **Moon+ Reader & Librera (Android):** Support self-signed HTTPS via an in-app *"Trust self-signed certificates"*
  option (or on trusted certs with no extra step).
- **iOS / iPadOS reading apps (Panels, MapleRead, KyBook 3, Cantook) & some stock PocketBook firmware:** Apple's
  `URLSession` (ATS) rejects self-signed HTTPS unless the Quark presents a publicly trusted certificate (for example,
  an operator-supplied certificate via `--tls-cert` / reverse proxy, or a Tailscale `*.ts.net` certificate once
  Tailscale HTTPS cert minting is enabled) or the user installs the cert on iOS.
- **Decision:** **Do not downgrade Quark's HTTPS listener below TLS 1.3 and do not serve HTTP Basic over plaintext
  HTTP by default.** Sending reusable HTTP Basic credentials over unencrypted Wi-Fi exposes them to anyone on the
  network. Instead, keep HTTPS-only (matching the rest of Quark), serve over whatever scheme Quark is already
  configured to run (`https` by default, or `http` only when the operator explicitly runs `--insecure` / behind a
  TLS-terminating load balancer), and include a clear, plain-language troubleshooting note in the setup sheet for
  iOS/PocketBook users explaining certificate trust. (Flagged in Open Question 3 in case the owner wants to consider
  an opt-in LAN-only plain-HTTP listener for older e-ink hardware later.)

## Decision 5: rate limits and resource protection

A single page turn in an OPDS browser is burst-heavy by nature: fetching `/opds/all` (50 entries) immediately triggers up
to **50 concurrent cover requests** from the same device IP, all carrying `Authorization: Basic`. Reusing Quark's
`AuthRateLimiter` (`5 req/s`, burst `10`) on `/opds/*` would immediately break every catalog shelf with `429`.

OPDS therefore splits rate limiting into five targeted controls:

| Layer | Key | Limit & burst | Status on excess | Why |
| --- | --- | --- | --- | --- |
| **Unauthenticated Basic probe** (no `Authorization` header) | Client IP | `10 req/s`, burst `20` (`Limiter`) | `429` + `Retry-After` | Standard OPDS clients send one unauthenticated `GET /opds` to receive `401 + WWW-Authenticate`. Must **never** count toward `OpdsLoginGuard`. |
| **Failed Basic auth** (`OpdsLoginGuard`) | `(opds:account, IP)`, `opds:IP`, `opds:account` | `5 / 20 / 50` failures -> `30s..15m` exponential backoff (PostgreSQL-backed `ratelimitutil.LoginGuard`) | `429` + `Retry-After` | Stops online guessing while keeping a separate key prefix (`opds:`) so a stale revoked password on an e-reader never locks the owner out of Quark's web or mobile login. |
| **Authenticated feeds & covers** | Device password ID (fallback: client IP) | `30 req/s`, burst `100` (`Limiter`) | `429` + `Retry-After: 1` | Lets a 50-book page + 50 cover thumbnails render smoothly while preventing runaway client polling loops from starving the server. |
| **Catalog search** (`/opds/search`) | Device password ID | `2 req/s`, burst `10` (`Limiter`), query `<= 100` chars | `429` + `Retry-After: 1` | Matches `books.searchRate` (`internal/books/handlers_reader.go:38`) so repeated `LIKE` queries stay cheap. |
| **Cover rendering & downloads** | Server-wide / per-account | Covers share `iosemutil.Decode` semaphore; book downloads cap at **4 concurrent streams per account** | `503` + `Retry-After: 5` (if busy) | Prevents an app bulk-downloading a 20-book series or warming 50 uncached covers from exhausting RAM or disk I/O on a home appliance. |

## Decision 6: adding Quark to a reading device (UX without jargon)

### Plain-language naming

Non-technical readers should never have to know what "OPDS", "Atom XML", or "HTTP Basic" mean just to put books on
their Kindle or Kobo, while power users looking for OPDS should spot it immediately.

- **Where it lives:** **Settings > Account** (right beside **Two-factor authentication** and **Sessions** in
  `SettingsAccountTab`, `lib/pages/settings_page.dart`), plus a quiet **Read on another device** item in the Books
  page overflow menu that navigates directly to that section.
- **Section title:** **Reading apps & e-readers**
- **Subtitle:** *"Browse and download your books from KOReader, PocketBook, Moon+ Reader, and other reading apps
  that support OPDS catalogs."*
- **Credential name:** **Reading app password** (never *"API key"*, *"Basic token"*, or *"OPDS secret"*).
- **Empty state:** *"No reading apps connected yet. Add a device to get a catalog address and a password just for your
  books."* + **Add reading app** button.

### Step-by-step setup flow

1. **Name the device & confirm your Quark password:** Tap **Add reading app**, enter a friendly name (placeholder:
   *"Kindle Paperwhite"*, *"Kobo Clara"*, *"iPad"*), and confirm your current Quark password (reusing the exact
   password-confirmation modal pattern from `TotpPasswordPromptDialog`).
2. **One-time setup card (shown once):**
   - **Catalog address:** `https://quark.local/opds` with a **Copy** button. If the device cannot resolve `.local`
     names, a compact selector switches between:
     - **Home Wi-Fi:** `https://quark.local/opds` (and LAN IP fallback, e.g. `https://192.168.1.42/opds`, from
       `tlsutil.LANAddresses()`)
     - **Remote access** *(shown when enabled & connected)*: `https://<magicdns-or-custom-domain>/opds`
   - **Username:** `<account username>` with **Copy**
   - **Reading app password:** `K7M9-P2XQ-4VN8-R3WT-6BHY` in large high-contrast monospace with **Copy**, plus:
     *"Type this in lowercase without dashes if you like — both work. Shown once; you can remove this device anytime.
     It only opens your books, never your files, photos, chat, or vault."*
   - **Quick steps** (collapsible tabs right inside the sheet):
     - **KOReader (Kindle / Kobo):** *Top menu -> Search -> OPDS catalog -> `+` -> enter Catalog name ("Quark"), URL,
       Username, and Reading app password -> Save.*
     - **PocketBook / Phone / Tablet apps:** *Open your reading app -> Add OPDS catalog / Network library -> paste or
       type the Catalog address, Username, and Reading app password.*
3. **Ongoing management list:** Each connected device shows its **label** (*"Paperwhite"*), **prefix** (`K7M9••••`),
   **Created** date, **Last used** relative time (or *"Never used"*), and a **Remove** button (with a confirmation
   dialog: *"Remove Paperwhite? That device won't be able to browse or download books from your Quark until you add it
   again."*).

### Can a QR code or short code replace typing?

Honest answer: **partly for phones/tablets, not for camera-less e-ink readers.**

- **Kindle and Kobo e-ink devices have no camera**, and standard OPDS 1.2 has **no device-code pairing flow** (unlike
  Quark's `/frame` display sign-in, where Quark controls both the screen and the server). Every standard OPDS client
  simply asks for three text fields: URL, Username, and Password.
- **How we minimize typing on e-ink anyway:**
  1. Short root URL (`/opds` — `https://quark.local/opds` is 24 characters).
  2. Grouped, unambiguous Crockford Base32 password where lowercase without hyphens is accepted (`k7m9p2xq4vn8r3wt6bhy`
     — no Shift key or symbol switching on e-ink).
- **QR code for tablets and phones (URL-only, never the password):** Show a small optional QR code encoding only the
  catalog address (`https://quark.local/opds` or `opds://quark.local/opds`), useful when a person has Quark open on a
  laptop and is configuring an iPad or Android tablet. Never encode the device password inside the QR code so a stray
  screenshot or camera preview cannot leak the secret.

## Decision 7: e-readers and reading apps reasoned about

The catalog wire format, URL layout, auth headers, and TLS notes were designed specifically against these real clients:

| Device / Reading app | Platform | OPDS version | Auth & TLS behavior | Formats & practical quirks accounted for |
| --- | --- | --- | --- | --- |
| **KOReader** *(primary e-ink target)* | Kindle, Kobo, PocketBook, Onyx Boox, Android | **1.2** | HTTP Basic (prompts after `401 + WWW-Authenticate`); LuaSec/OpenSSL accepts self-signed TLS 1.3; stores OPDS password in plaintext `settings/opds.lua`. | Supports EPUB, PDF, FB2, MOBI, CBZ, CBR. Uses OpenSearch 1.1; infers saved filename from download URL path segment (`/download/Title.epub`); low-RAM Kindles need <= 50 entries/page. Also the target of #4922 progress sync. |
| **PocketBook** (stock Reader app) | PocketBook e-ink | **1.2** | Built-in OPDS client (no jailbreak needed); HTTP Basic. Older firmware can reject self-signed TLS certs. | EPUB, PDF, FB2, MOBI, CBZ, CBR. Requires standard `application/atom+xml;profile=opds-catalog` and clean `rel="http://opds-spec.org/acquisition"` links. |
| **Onyx Boox / Android e-ink** (KOReader, Moon+, Librera, Readest) | Android e-ink | **1.2** (Readest also 2.0) | HTTP Basic; KOReader & Moon+ handle self-signed TLS; Android apps without a trust override need a trusted cert. | EPUB, PDF, CBZ, CBR, MOBI, FB2. Android often cannot resolve `.local` mDNS names, so Settings shows the LAN IP fallback beside `quark.local`. |
| **Moon+ Reader** | Android phones & tablets | **1.2** | HTTP Basic; includes an explicit *"Trust self-signed SSL"* option. | EPUB, PDF, MOBI, FB2, CBZ, CBR. Uses OpenSearch 1.1 and `image/thumbnail` links; expects `Content-Disposition` and filename extension on download URL. |
| **Librera Reader** | Android | **1.2** | HTTP Basic. | EPUB, PDF, FB2, MOBI, CBZ, CBR. Standard Atom 1.2 + OpenSearch + pagination (`rel="next"`). |
| **Panels** | iOS / iPadOS | **1.2 & 2.0** | HTTP Basic; Apple `URLSession` (ATS) enforces trusted TLS certs (rejects self-signed certs unless installed/trusted). | Comics focus (CBZ, CBR, PDF). Benefits directly from Quark serving comics with `application/vnd.comicbook+zip` and `application/vnd.comicbook-rar` plus `Range` downloads. |
| **MapleRead / KyBook 3 / Cantook (Aldiko)** | iOS / iPadOS | **1.2** (Cantook also 2.0) | HTTP Basic; iOS ATS enforces trusted TLS certs (some offer manual cert trust). | EPUB, PDF. Expect `dc:language`, `summary`, cover `image` + `image/thumbnail`, and clean RFC 3339 `<updated>` timestamps. |
| **Thorium Reader** | Windows, macOS, Linux | **1.2 & 2.0** | HTTP Basic (and OPDS Auth Document in 2.0); OS cert store. | EDRLab's reference client for EPUB/PDF. Useful automated/manual conformance reference for both OPDS 1.2 and future OPDS 2.0. |
| **Stock Kindle & Stock Kobo** *(without KOReader)* | Kindle OS, Kobo OS | **None** | Neither stock OS ships an OPDS client. | Explicitly documented in setup help: Kindle and Kobo owners use **KOReader** to browse OPDS (stock Kobo's proprietary sync API and Amazon Send-to-Kindle email are out of scope for v1). |

## Decision 8: read-position sync with KOReader (#4922) as a follow-on

Issue #4922 (*keep your place in step with KOReader*) is blocked on #4921 because it needs device passwords. This
design keeps #4921 small and self-contained while ensuring #4922 slots in cleanly without a schema rewrite:

1. **Shared credential table with explicit scopes:** `device_passwords.scope` holds `'books:opds'` in v1. Issue #4922
   can introduce `'books:koreader'` (or a multi-scope toggle *"Also sync reading place with KOReader"* in the same
   Settings card) without inventing a second password table or UI section.
2. **Important KOReader `kosync` authentication quirk accounted for ahead of time:** KOReader's built-in progress-sync
   plugin (`kosync`) does **not** send HTTP Basic — it sends `x-auth-user: <username>` and `x-auth-key: md5(<password>)`
   (the hex MD5 of the password the user typed in KOReader's sync dialog). Because `device_passwords` stores
   `SHA-256(salt || canonicalSecret)`, a server cannot verify `md5(secret)` from `secret_hash` alone. When #4922 is
   designed and built, it has two clean choices on the same table:
   - Add a nullable `koreader_verifier BYTEA` column storing `SHA-256(salt || md5(canonicalSecret))` populated **only**
     for passwords created with KOReader sync enabled (never storing raw MD5, and verifying `SHA-256(salt || headerKey)`
     in constant time), **or**
   - Issue a separate KOReader sync key scoped solely to `/kosync/*`.
   Leaving `device_passwords` scoped and extensible today avoids any conflict with either option.
3. **Document matching & position mapping preview (detailed in #4922):**
   - KOReader identifies books by a fast partial MD5 (`util.partialMD5`: 1024-byte samples at `1024 << (2*i)` offsets,
     ~12 KiB of seeks via `vfs.File.ReadAt`, never reading whole files). `book_library` can gain an optional
     `koreader_hash` column in #4922 without affecting OPDS.
   - KOReader syncs `{document, progress, percentage, device, device_id, timestamp}`. Quark's `reading_state`
     (`internal/reading/reading.go`) already tracks `progress` (`0..1`), `locator`, `device_name`, and `updated_at`,
     and offline books (#4920) adds timestamp-based Last-Write-Wins guards to `reading_state`. Mapping KOReader's
     percentage onto Quark's whole-book progress (and handling "within a page" precision + conflict notices) stays
     scoped to #4922.
4. **Sequencing recommendation:** Agree with #4922 — ship OPDS (#4921) first, gather real usage from KOReader owners,
   and then finalize and build #4922 if cross-device KOReader sync is requested.

## Deliberately not covered in v1

- **OPDS 2.0 JSON (`application/opds+json`)** — scoped as follow-up Ticket 6 once OPDS 1.2 is shipped and tested.
- **KOReader read-position sync** — separate design issue (#4922) under #4832.
- **Public internet exposure** (port-forwarding mode, Tailscale Funnel, or ACME DNS-01 public certs) — OPDS stays
  private-network-only (home Wi-Fi + Quark Remote Access tailnet) in v1.
- **Audiobooks over OPDS 1.2** — `.m4b` and folder audiobooks do not fit OPDS 1.2 acquisition feeds cleanly.
- **Proprietary e-reader sync protocols** (Kobo Sync API, Amazon Send-to-Kindle email, Kindle WhisperSync).
- **Full-text inside-book search over OPDS** — OpenSearch searches library metadata (title, authors, series) only.
- **Write actions over OPDS** — no uploading books, editing metadata, or changing collections from third-party OPDS
  clients; OPDS is strictly read-only.

## Follow-up build tickets

Ordered in landing order so each pull request is focused, testable, and independently reviewable; all attach to epic
#4832.

1. **`auth: scoped per-device passwords table, hashing, and management API`** — **Size: M.**
   *Waits for: nothing (backend auth foundation).*
   Add a backward-compatible migration for `device_passwords`, sqlc queries in `sql/queries/device_passwords.sql`, and
   `pkg/util/authutil/device_password.go` implementing CSPRNG 20-char Crockford Base32 generation (100 bits),
   case/hyphen-insensitive normalization, per-row 16-byte salted SHA-256 constant-time verification across up to 20
   active rows per account, and 1-minute throttled `last_used_at` updates. Add `/api/v0/auth/device-passwords`
   (`GET`, `POST`, `DELETE /:id`, `DELETE`) in `internal/auth/`: session-only (`sessionID` required), `authKey`
   re-confirmation via `authutil.VerifyPassword` on creation, `AppBooks` grant check for `books:opds`, auto-revocation
   on `POST /auth/recover` (and account delete/disable). Verify `internal/server/extension_contract_test.go` passes
   unchanged, and regenerate sqlc and OpenAPI artifacts.
   **Difficulty: hard (security-sensitive credential storage, constant-time verification, re-auth enforcement, and
   lifecycle revocation).**

2. **`books: exact author and series filtering and series-order sort for catalog queries`** — **Size: S.**
   *Waits for: nothing (can develop in parallel with Ticket 1).*
   Extend `ListLibraryParams` (`internal/books/library.go`) and `ListBooks` (`sql/queries/books.sql`) with optional
   case-insensitive exact `Author` and `Series` filters, an `ExcludeAudiobooks` filter (or format set), and a
   `SortSeries` ordering (`series_index ASC, sort_title ASC, id ASC`) with cursor pagination. Add unit and
   access-control tests confirming private books are excluded from exact author/series listings and counts.
   **Difficulty: standard (well-scoped sqlc query and domain filter extension with access-control tests).**

3. **`opds: OPDS 1.2 Atom catalog, OpenSearch, covers, and streamed downloads`** — **Size: L.**
   *Waits for: Tickets 1 and 2.*
   Create `internal/opds/` mounted at `/opds` and `/opds/*` ahead of `setupStaticRoutes` in `internal/server/routes.go`:
   dedicated middleware enforcing the private-network-only guard (`403` on public IPs), HTTP Basic `WWW-Authenticate`
   challenge, isolated `OpdsLoginGuard` (`opds:` prefix on `ratelimitutil.LoginGuard`), per-credential browse/search
   rate limits, `StatusActive` + `AppBooks` grant checks, and `accessutil.Access` per-account visibility. Implement
   protocol-neutral catalog service + Atom 1.2 XML renderer for `/opds`, `/opds/continue`, `/opds/recent`, `/opds/all`,
   `/opds/authors`, `/opds/authors/:author`, `/opds/series`, `/opds/series/:series`, `/opds/collections`,
   `/opds/collections/:id`, `/opds/formats`, `/opds/formats/:format`, `/opds/opensearch.xml`, `/opds/search`, safe
   JPEG covers (`/opds/books/:id/cover`, `/thumbnail` via `photos.PrepareBookCover` / `GenerateBookCover` /
   `FromClientThumbnail` under `iosemutil.Decode`), and streamed downloads (`/opds/books/:id/download/:filename` via
   `vfs.FilesFS` + `http.ServeContent` with `Range` support and 4-stream per-account cap). Add integration tests
   covering auth rejection of raw passwords / `authKey` / session cookies, cross-account isolation, lockout isolation
   from `/api/v0/auth/login`, private-network blocking, and XML conformance.
   **Difficulty: hard (new external protocol surface with dedicated auth middleware, isolated lockout/rate limits,
   private-network guard, per-account visibility, and streaming downloads).**

4. **`settings: Reading apps & e-readers device password management UI`** — **Size: M.**
   *Waits for: Ticket 1 (can develop in parallel with Ticket 3 once API shape lands).*
   Add `DevicePasswordsService` (`lib/services/`), controller (`lib/controllers/`), and the **Reading apps &
   e-readers** section in **Settings > Account** (`lib/pages/settings_page.dart`) beside Two-factor authentication and
   Sessions: list connected reading apps (label, 4-char prefix, created, last used, **Remove**), **Add reading app**
   dialog with device label + Quark password confirmation, one-time reveal sheet showing copyable Home Wi-Fi / LAN IP
   / Remote Access `/opds` address, username, grouped Crockford Base32 password, URL-only QR toggle for tablets, and
   plain-language setup steps for KOReader and other apps. Hide when the account lacks the Books app grant.
   **Difficulty: standard (Settings Account section, one-time reveal dialog, and widget/controller tests matching TOTP
   and Sessions patterns).**

5. **`books: Read on another device shortcut in Books menu`** — **Size: S.**
   *Waits for: Ticket 4.*
   Add a quiet **Read on another device** item in the Books page overflow menu that navigates via `context.go` to
   `Settings > Account` (scrolled/focused on **Reading apps & e-readers**), giving readers a natural discovery path
   inside Books without cluttering the library bar.
   **Difficulty: mechanical (well-specified navigation shortcut from Books overflow menu to Settings > Account).**

6. **`opds: OPDS 2.0 JSON feed serializer (follow-up)`** — **Size: M.** *(Shipped in #5483)*
   *Waits for: Ticket 3.*
   Add an OPDS 2.0 (`application/opds+json; charset=utf-8`, Readium Web Publication Manifest) serializer mounted at
   `/opds/v2` (`/`, `/continue`, `/recent`, `/all`, `/authors`, `/authors/:author`, `/series`, `/series/:series`,
   `/collections`, `/collections/:id`, `/formats`, `/formats/:format`, `/search{?q}`) and optional
   `Accept: application/opds+json` content negotiation on `/opds`, backed by the same `internal/opds` `CatalogService`,
   cover/download routes (`/opds/books/:id/...`), and security middleware stack, unlocking OPDS 2.0 navigation feeds
   and Readium publication manifests for Thorium, Panels, Cantook, and Readest.
   **Difficulty: standard (additive JSON serializer over an existing catalog service with conformance tests).**

## Open questions for the owner

1. **Private-network-only guard & admin switch:** Confirm that `/opds/*` should answer **only** on home Wi-Fi and
   Quark Remote Access (loopback, RFC 1918, link-local, IPv6 ULA, and Tailscale `100.64.0.0/10`) and refuse public
   client IPs with `403`, with **no** public-internet toggle in v1. Also confirm whether OPDS should be available
   automatically to any account with the Books grant once they create a reading app password, or also sit behind an
   admin-level enable/disable switch in Settings.
2. **What happens to device passwords on voluntary password change (`PUT /auth/password`)?** This design revokes all
   device passwords automatically on account recovery (`POST /auth/recover`), disable, or delete. For a voluntary
   password change, should Quark keep existing reading app passwords working (with an optional *"Also remove reading
   app passwords"* checkbox), or revoke them automatically alongside other sessions?
3. **Self-signed TLS on home Wi-Fi for strict iOS / PocketBook apps:** Confirm keeping `/opds/*` strictly on Quark's
   existing HTTPS TLS 1.3 listener (never adding a LAN-only plaintext HTTP OPDS port), relying on KOReader/Moon+'s
   self-signed support on LAN and Tailscale/operator certificates for strict Apple ATS clients.
4. **Excluding audiobooks from OPDS 1.2 in v1:** Confirm omitting `format = 'audiobook'` (`.m4b` and folder
   audiobooks) from OPDS 1.2 feeds so e-ink readers never see unplayable entries, revisiting audiobooks in OPDS 2.0
   (Ticket 6).
5. **Confirm UI naming:** Confirm **Reading apps & e-readers** (section in **Settings > Account**), **Reading app
   password** (credential name), and **Read on another device** (Books overflow shortcut), keeping "OPDS" in the quiet
   subtitle and help text only.
6. **Confirm follow-up scope & KOReader sequencing:** Confirm Tickets 1–5 for v1, Ticket 6 (OPDS 2.0) as a follow-up,
   and holding KOReader progress sync (#4922) until #4921 ships and users ask for it.
