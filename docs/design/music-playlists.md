# Music playlists: import, export, smart playlists, and library search

<!-- cspell:ignore m3u8 M3U8 xspf XSPF isrc ISRC Exportify exportify Navidrome navidrome unaccent trgm tsvector tsquery phraseto websearch regconfig tsrc TSRC popm POPM mtime relPath albumKey albumArtist playCount lastPlayed addedAt durationSec extinf EXTINF extm3u EXTM3U Dvořák Dvorak Dvor dvor beeth Björk Bjork Rachmaninov Rachmaninoff Tchaikovsky Tschaikowsky Coltrane Coltrain Mötley Motley Sigur Rós Łódź Lodz Beethovan foobar2000 Poweramp poweramp hashtext regclass gin_trgm_ops pg_trgm pg_catalog sqlc searchutil accessutil authutil eventbus jobutil storageutil serverutil musicutil playlistsutil audiotagutil relinker relink cp1252 CP1252 rtsp RTSP plist plists pushdown Jellyfin Winamp MusicBrainz ListenBrainz Soundiiz SMALLINT ILIKE heapsort oversample USSM AcoustID Chromaprint subtrees unrated unplayed -->

**Status: Proposed, not yet built** (#3001, part of #2982 under #2993). The owner delegated the tool choice; this pull
request adds the design document only and changes no app code. The
[open questions](#open-questions-for-the-owner) at the end record what still needs the owner's sign-off before the
follow-up build tickets are filed.

## The decision in short

Quark already ships user-owned `.m3u8` playlists (`users/<username>/Playlists/*.m3u8`), per-user play history
(`music_play_history`), and PostgreSQL full-text music search (`internal/db/music_search.go`). Rather than replacing
any of those, this design builds directly on them — strictly local-first, with zero cloud lookups and bounded memory
on every file read:

1. **Keep `.m3u8` on disk as the native static playlist format, and add lossless import and export for M3U/M3U8, PLS,
   XSPF, and CSV.** Export streams directly through `io.Writer` with POSIX relative paths so playlists survive moving
   the library onto another drive or opening them in VLC, foobar2000, or Poweramp.
2. **Resolve relocated or re-encoded files through a deterministic 4-tier matching ladder and an explicit review step.**
   Imports try (1) exact relative path, (2) normalized path suffix (`artist/album/file` down to unique filename),
   (3) exact ISRC match, and (4) normalized artist/title/album + duration fuzzy scoring. Anything ambiguous is held for
   confirmation, and anything missing produces a downloadable unmatched CSV report — never silent mismatches and never
   cross-account leaks.
3. **Import Spotify / Exportify CSVs and Apple Music / iTunes `Library.xml` locally with bounded streaming parsers.**
   No Spotify or Apple network APIs. Large `Library.xml` plists stream through Go's `encoding/xml.Decoder` token loop
   (never DOM-buffered into heap), optionally merging play counts (higher-of-two so re-imports are idempotent) and star
   ratings into per-user database state.
4. **Store smart playlists as portable JSON rule files (`.nsp`, Navidrome-compatible subset) beside `.m3u8` playlists
   in `users/<username>/Playlists/`.** Rules compile in Go through a strict field/operator allowlist into one
   parameterized PostgreSQL query — zero new tables for smart playlist definitions, automatic inclusion in user file
   backups, and one-tap snapshot export to `.m3u8`/`.pls`/`.xspf`/`.csv`. Per-user star ratings (1–5) and favorites
   live in PostgreSQL beside play history so household members never overwrite each other's ratings or mutate read-only
   shared audio files.
5. **Design smart playlist evaluation for 100,000 tracks from day one.** Targeted B-tree and `pg_trgm` indexes, a
   conditional `LEFT JOIN` on per-user listening state, SQL path-prefix pushdown for non-admin access rules, lazy
   summary loading on `GET /api/v1/music/playlists`, deterministic seeded shuffling instead of `ORDER BY RANDOM()`, and
   true server-side pagination in Flutter instead of eager full-list fetching.
6. **Upgrade Quark's existing PostgreSQL full-text search (`internal/db/music_search.go`) instead of reverting to SQLite
   FTS5.** Fix plain multi-word non-adjacent matching and search-as-you-type prefix matching (`:*`), add structured
   operators (`year:`, `folder:`, `format:`, `rating:`, `loved:`, `unplayed:`, `isrc:`) plus catalog-number
   normalization (`BWV 1007`, `K525` / `K. 525` / `KV 525`) and clean hooks for #2995's `composer:` and `work:` columns,
   and layer a `pg_trgm` fuzzy fallback (reusing the already-installed `067_file_index_trgm` extension) when exact
   full-text hits fall short.

## Context: what already exists on `origin/main`

Issue #3001 was written before Quark's music library, static playlists, play history, and PostgreSQL migration (#4606)
landed. Grounding this design in what is already shipped on `origin/main` prevents duplicating work or regressing
existing contracts.

| Area | What exists today on `origin/main` | Where it lives & what to build on (or fix) |
| --- | --- | --- |
| **Static `.m3u8` playlists (#4371)** | Per-user UTF-8 `.m3u8` files at `users/<username>/Playlists/<name>.m3u8` on the internal drive (no DB rows). Stores POSIX relative paths (`RelativePlaylistPath`), `#EXTINF:<sec>,<Artist - Title>`, and `#EXT-QUARK-SERIAL:<serial>` for USB drives. Enforces `MaxPlaylistBytes = 4 << 20` (4 MiB) and `MaxPlaylistEntries = 10000`. Preserves missing/unreadable tracks greyed out (`missing: true`) and rewrites paths on file/folder moves (`RewritePlaylistsOnMove`). | `internal/music/m3u8.go:29-34,158,186,240,327`, `internal/music/playlists.go:93,472,718`, `internal/music/routes.go:359-410`, `internal/files/files.go:764`, `internal/server/ingestion.go:378`, `lib/pages/music_playlist_page.dart`, `lib/widgets/music/music_playlist_list.dart`, `lib/widgets/music/music_playlist_header.dart`, `docs/user-journeys/music.md` (JN-MU-022). **Note:** `ResolvePlaylistPath` currently drops absolute, Windows, and `file://` paths; `ListPlaylists` currently `Stat`s every track in every `.m3u8` on list load. |
| **Music library schema & tag reader (#2982, #4370)** | `music_tracks` stores `id`, `serial`, `rel_path`, `size`, `mtime` (Unix seconds), `scanner_version` (`ScannerVersion = 2`), `title`, `artist`, `album_artist`, `album`, `album_key`, `genre`, `track_no`, `disc_no`, `year`, `duration_ms`, `duration_exact`, `cover_source`, `cover_key`. Indexes exist on `(serial, rel_path)`, `(album_key)`, `(LOWER(album_artist))`, `(LOWER(genre))`. Tag reader (`dhowden/tag` + custom readers, `MaxTagBytes = 16 MiB`) reads MP3, FLAC, Ogg, Opus, M4A/AAC, WAV, WMA; tag editor (`PATCH /api/v1/music/tags`) writes tags safely with version snapshots. | `internal/db/migrations/036_music_library.up.sql`, `internal/music/tags.go`, `internal/music/library.go:30,555,792`, `internal/music/tags_edit.go`. **Gaps to add:** `isrc` (not read or stored yet), `added_at` (`ListMusicTracks` currently sorts `added` by `id` in `sql/queries/music.sql:237`), and B-tree indexes on `year`, `added_at`, and `duration_ms` for smart playlists. |
| **Per-user play history (#3284)** | `music_play_history` stores `(user_id, serial, rel_path)` PK with `play_count` (`BIGINT`) and `last_played_at` (`TIMESTAMPTZ`), indexed by `(user_id, last_played_at DESC, serial, rel_path)` and `(user_id, play_count DESC, last_played_at DESC, serial, rel_path)`. Exposed via `POST /api/v1/music/plays` and `GET /api/v1/music/history`. | `internal/db/migrations/081_music_play_history.up.sql`, `sql/queries/music.sql:296-323`, `internal/music/history.go`. **Gaps to add:** No per-user `rating` (1–5 stars) or `loved` (favorite) flag exists yet, and file moves (`MovePath` / `RewritePlaylistsOnMove`) do not yet rewrite `music_play_history.(serial, rel_path)`. |
| **PostgreSQL music search (#4606)** | `066_music_search.up.sql` installs `unaccent` in `public`, defines text search config `music_search` (`unaccent, pg_catalog.simple` — folds `Dvořák` -> `Dvorak` without stemming artist names), and builds GIN expression index `idx_music_tracks_search_vector` (`title` weight A, `artist`/`album_artist` B, `album` C, `genre` D). `internal/db/music_search.go` translates plain text to `phraseto_tsquery`, boolean syntax to `websearch_to_tsquery`, and `title:`/`artist:`/`album_artist:`/`album:`/`genre:` filters, ranked by `ts_rank` and excerpted by `ts_headline`. `067_file_index_trgm.up.sql` already installs `pg_trgm` in `public`. | `internal/db/migrations/066_music_search.up.sql`, `internal/db/migrations/067_file_index_trgm.up.sql`, `internal/db/music_search.go:30,64,74,97`, `internal/db/content_search.go:98,120`, `internal/music/library.go:1288`. **Gaps to fix:** Plain multi-word queries require adjacent words (`phraseto_tsquery`), no prefix matching while typing (`:*`), no `pg_trgm` typo fallback, and no `year:` / `folder:` / `format:` / `rating:` / `unplayed:` / catalog-number operators. |
| **Music UI & client paging** | Five tabs under `/music/<tab>` (`Songs`, `Albums`, `Artists`, `Genres`, `Playlists`), search bar above tabs (`FileTypeSearchBar`), playlist detail page at `/music/playlists/<name>` with drag-to-reorder, remove, play, rename, delete. `MusicService._pages` currently fetches every page up to `total` into memory (marked with a `ponytail:` note). | `lib/pages/music_page.dart`, `lib/pages/music_playlist_page.dart`, `lib/widgets/music/music_library_body.dart`, `lib/services/music_service.dart:417`, `lib/router.dart:180,212,786`. **Constraint:** Smart playlists and 100k-track views must paginate on the server rather than calling `_pages`. |
| **Sibling music work** | Queue, shuffle, repeat, offline lyrics (`.lrc`/tags/`.txt`), ReplayGain, gapless playback, equalizer, and audiobooks have already shipped (JN-MU-010 through JN-MU-022). Classical music data model (`composer`, `work`, `movement`, `recording`, CUE sheets) is a separate open spike (#2995). | `docs/user-journeys/music.md`, `docs/architecture/music-library.md`, #2995. **Boundary:** This design defines clean extension points for `composer:`, `work:`, and catalog numbers without blocking on #2995. |

## Decision 1: playlist import and export formats

### Format matrix

Every format below is parsed and written in pure Go standard library (`bufio`, `encoding/xml`, `encoding/csv`,
`net/url`) — **zero new Go dependencies** and zero external binaries.

| Format | Direction | Encoding & relative paths | Metadata carried | Typical source / target |
| --- | --- | --- | --- | --- |
| **M3U8 (`.m3u8`)** *(native)* | Import & Export | UTF-8; POSIX relative paths (`../Music/...`), plus optional `#EXT-QUARK-SERIAL:` for USB drives | `#EXTINF` duration (sec) and `"Artist - Title"` | Quark native on-disk format (`users/<username>/Playlists/`), VLC, foobar2000, Poweramp, Plex, Jellyfin, Navidrome |
| **M3U (`.m3u`)** | Import & Export | UTF-8 on export (or Windows-1252 fallback on import when bytes are not valid UTF-8); relative paths | Same `#EXTINF` lines as M3U8 | Older car stereos, Winamp, legacy players, Windows exports |
| **PLS (`.pls`)** | Import & Export | INI-style `[playlist]`, `FileN=`, `TitleN=`, `LengthN=`, `NumberOfEntries=`, `Version=2`; relative paths | Title and duration (sec) per numbered slot | VLC, Winamp, foobar2000, Audacious, internet-radio/classic players |
| **XSPF (`.xspf`)** | Import & Export | UTF-8 XML 1.0 (`http://xspf.org/ns/0/`); URI-encoded relative `<location>` | `<title>`, `<creator>`, `<album>`, `<duration>` (ms), `<identifier>` (`urn:isrc:...`), playlist `<title>` | Clementine, Strawberry, VLC, MusicBrainz / ListenBrainz, archival backups with rich metadata |
| **CSV (`.csv`)** | Import & Export | RFC 4180 UTF-8 | Export: `Title,Artist,Album,Album Artist,Genre,Year,Duration (ms),ISRC,Relative Path`. Import also recognizes Spotify / Exportify columns (`Track Name`, `Artist Name(s)`, `Album Name`, `Track Duration (ms)`, `ISRC`) | Spreadsheets, Spotify via Exportify, TuneMyMusic / Soundiiz CSV exports |
| **Apple Music / iTunes `Library.xml`** | Import only *(Phase 2 / Ticket 4)* | Apple XML plist (`<plist><dict>`) | `Location` (`file://...`), `Name`, `Artist`, `Album Artist`, `Album`, `Total Time`, `Play Count`, `Play Date UTC`, `Rating` (0–100), `Loved`, plus all user `Playlists` | Migrating an Apple Music or legacy iTunes library onto Quark |

### Export rules

1. **Relative paths by default (so playlists survive library moves):**
   - For tracks on the internal drive, export emits POSIX paths relative to `users/<username>/Playlists/` (the exact
     output of `RelativePlaylistPath` in `internal/music/m3u8.go:158`, e.g., `../Music/Miles Davis/01 So What.flac` or
     `../../../shared/Jazz/01 So What.flac`).
   - For **M3U8**, the default export matches Quark's on-disk format. If a playlist includes tracks on an attached USB
     drive (`entry.Serial != ""`), export includes `#EXT-QUARK-SERIAL:<serial>` on M3U8 (so re-importing into Quark
     restores the exact drive) and uses the drive-relative path in PLS/XSPF/CSV, with a quiet warning in the export
     dialog (*"3 songs are on an attached USB drive; other players may need those files in the same folder tree"*).
2. **XSPF richness:** Emit `<playlist version="1" xmlns="http://xspf.org/ns/0/">` with `<title>`, `<date>`, and each
   track's `<location>` (percent-encoded relative path, preserving `/` separators), `<title>`, `<creator>` (artist),
   `<album>`, `<duration>` (milliseconds), and `<identifier>urn:isrc:...</identifier>` when `music_tracks.isrc` is
   present. Missing tracks export with their preserved `<location>` and fallback `<title>` so nothing is lost on round
   trip.
3. **Exporting a smart playlist:** Offers two choices:
   - **Export current songs** as `.m3u8`, `.m3u`, `.pls`, `.xspf`, or `.csv` (evaluates the smart playlist up to its
     configured limit and streams the frozen track list).
   - **Export smart playlist rules (`.nsp`)** — downloads the JSON rule file directly so the user can copy it to
     another Quark or Navidrome instance.
4. **Streaming and safety:** All exports stream through `bufio.Writer` / `xml.Encoder` / `csv.Writer` straight to the
   HTTP response (`Content-Disposition: attachment; filename="<sanitized>.<ext>"`), never buffering unbounded data in
   RAM.

### Import rules and bounded parsing limits

Quark's streaming and untrusted-input rules (`AGENTS.md`, #2378, #2380, #2382) apply to every imported playlist file:

| Guard | Rule |
| --- | --- |
| **Size caps** | `.m3u` / `.m3u8` / `.pls` / `.xspf` / `.csv`: **`MaxPlaylistBytes = 4 MiB`** (`io.LimitReader(r, MaxPlaylistBytes+1)`), matching `internal/music/m3u8.go:31`. Apple Music / iTunes `Library.xml`: **`64 MiB`** streaming limit (an XML plist for a 50,000-track library is typically 30–55 MiB). Reject anything larger with `413 Request Entity Too Large`. |
| **Entry caps** | **`MaxPlaylistEntries = 10,000`** tracks per playlist (`internal/music/m3u8.go:34`). For iTunes `Library.xml`, cap at `200,000` track definitions and `500` playlists per import, running files `> 4 MiB` through a background `jobutil` job so the HTTP request never times out. |
| **Streaming XML (no DOM, no XXE)** | Both XSPF and iTunes `Library.xml` use Go's streaming `encoding/xml.Decoder` token loop (`dec.Strict = false` avoided; `dec.Entity = map[string]string{}` so external/custom entities are never expanded; reject `xml.Directive` DTD expansion). Never `xml.Unmarshal` a 64 MiB plist into a giant nested `map[string]any`. |
| **Character encoding** | Strip UTF-8 BOM (`\xef\xbb\xbf`). For `.m3u` / `.pls` / `.csv`, if a line is not valid UTF-8, decode it as Windows-1252 (covering legacy Windows Media Player / Winamp Latin-1 exports so `Dvořák`, `Björk`, and `Café` survive). |
| **Local-first (no SSRF)** | Reject any remote URL (`http://`, `https://`, `rtsp://`, `mms://`). Quark never fetches remote streams, cover URLs, or Spotify links during import; remote entries are reported cleanly as `skipped_remote` in the preview. |
| **Two import sources** | (a) Upload from the user's device via multipart form on the Playlists tab, or (b) pick an existing playlist file already in Quark's Files tree (`{serial, relPath}`), which avoids re-uploading and gives the path-matcher the source file's folder as an immediate relative-path hint. |

### Apple Music / iTunes `Library.xml` specifics

Apple Music's exported `Library.xml` is an Apple XML property list with two top-level keys that matter: `Tracks` (a
dictionary mapping integer Track ID -> metadata dict) and `Playlists` (an array of playlist dicts referencing those
Track IDs):

- **Streaming two-pass / single-pass parse:** `Tracks` always appears before `Playlists` in Apple's format. A single
  streaming `xml.Decoder` pass reads each `<dict>` under `Tracks` into a compact Go struct (`~160 B/track` — ~8 MiB for
  50,000 tracks) holding only `ID`, normalized `Location` (`file://localhost/...`), `Name`, `Artist`, `AlbumArtist`,
  `Album`, `DurationMs` (`Total Time`), `PlayCount`, `LastPlayedAt` (`Play Date UTC`), `Rating` (only when
  `Rating Computed` is **absent/false**, converting Apple's `0..100` scale via `rating / 20` -> `1..5` stars), and
  `Loved`. Then it streams `Playlists` and skips built-in system playlists (`Master`, `Distinguished Kind`, `Music`,
  `Movies`, `TV Shows`, `Podcasts`, `Audiobooks`, `Downloaded`, `Genius`, or `Smart Info` playlists that cannot be
  faithfully translated — though we note their track snapshot is still selectable if the user wants it as a static
  playlist!).
- **Idempotent play-count and rating merge:**
  - **Play counts:** Default to **keep the higher count** (`GREATEST(existing.play_count, imported.play_count)`) and
    the later `last_played_at` (`GREATEST(existing.last_played_at, imported.last_played_at)`). Re-importing an updated
    `Library.xml` never double-counts listens.
  - **Ratings & favorites:** Default to **fill unrated tracks only** (`COALESCE(existing.rating, imported.rating)`),
    with an explicit opt-in checkbox to overwrite existing Quark ratings.

## Decision 2: path-matching and metadata-matching rules when file locations differ

A playlist exported from a laptop (`/Users/alice/Music/Miles Davis/Kind of Blue/01 So What.flac`), a Windows PC
(`D:\Audio\Miles Davis\Kind of Blue\01 So What.flac`), a transcoded archive (`.mp3` replaced by `.flac`), or Spotify /
Exportify (no paths at all) almost never matches Quark's internal folder layout verbatim.

### Step 0: Path pre-normalization and security boundary

Before matching any entry:

1. **Normalize the raw path:**
   - Trim whitespace and strip BOM.
   - If the line is a `file://` URI (common in XSPF and iTunes `Library.xml`), strip `file://localhost` or `file://`
     and URL-decode `%XX` sequences (leaving a literal `%` intact if not followed by two hex digits).
   - If the line has any other URI scheme (`http://`, `https://`, `smb://`, etc.), classify as `skipped_remote` and
     stop.
   - Replace `\` with `/`, strip leading Windows drive letters (`C:/`) and UNC prefixes (`//host/share/`), collapse
     repeated slashes, and normalize Unicode to **NFC** (critical when importing playlists created on macOS, where
     filenames are often stored in NFD decomposition such as `Dvor` + combining caron, against Linux/Quark NFC paths).
2. **Hard security boundary (`accessutil.Access`):**
   - Every candidate table or suffix map built during import contains **only** `music_tracks` rows where
     `access.Check(row.Serial, row.RelPath, accessutil.Read).Readable` is true for the authenticated caller.
   - An imported playlist can **never** match, reference, or probe another household member's private audio files —
     not by exact path, not by suffix, not by ISRC, and not by tags.

### The 4-tier matching ladder

Each imported entry walks four deterministic tiers in order and stops at the first confident match:

```text
Incoming entry (rawPath?, isrc?, title?, artist?, album?, durationMs?)
   │
   ├─► Tier 1: Exact relative / canonical path
   │     Resolve against users/<user>/Playlists (or source file's folder if imported from Files),
   │     honoring #EXT-QUARK-SERIAL if present.
   │     Match readable track? ──► YES: Auto-matched (exact_path)
   │
   ├─► Tier 2: Path suffix match (when rawPath is present)
   │     Walk right-to-left segments (4 -> 3 -> 2 -> 1 segment, then extension-less stem).
   │     Unique match (or 2+ segments unique, or non-generic filename + duration ±5s)?
   │     ──► YES: Auto-matched (relocated_path)
   │     ──► 2+ candidates tie: Hold for review (top 3 ranked by folder/duration)
   │
   ├─► Tier 3: Exact ISRC match (when isrc is present)
   │     Normalized 12-char uppercase ISRC against readable music_tracks.isrc.
   │     Unique match (or tie broken by album match)?
   │     ──► YES: Auto-matched (by_isrc)
   │     ──► 2+ editions tie: Hold for review (studio vs compilation)
   │
   ├─► Tier 4: Normalized tag + duration fuzzy match (when title & artist are present)
   │     Normalize (NFC, unaccent, lowercase, strip "(Remastered ...)" / "feat." noise).
   │     Score candidates (0..100): Title (45) + Artist (35) + Duration (15) + Album (5).
   │     Score >= 85 and margin >= 10 over #2 ──► Auto-matched (by_tags)
   │     Score 65..84 or margin < 10          ──► Hold for review (top 3 candidates)
   │     Score < 65                           ──► Unmatched
   │
   └─► Unmatched (included in preview & downloadable unmatched CSV report)
```

#### Tier 2 details (relocated paths without false positives)

- **Why right-to-left segment suffixes work:** Almost every personal music collection keeps `Artist/Album/Track` or
  `Album/Track` intact even when the root moves from `C:\Users\Alice\Music` to `users/alice/Music` or a USB drive
  (`files:<serial>/Music`).
- **Generic filename guard:** Filenames matching `^\d{1,3}[\s._-]*(track|audio|song)?[\s._-]*\d{0,3}$` (like
  `01.flac` or `Track 01.mp3`) are **never** matched by 1-segment basename alone — they require at least 2 matching
  segments (`Kind of Blue/01.flac`) or fall through to Tier 3/4.
- **Format-upgrade match (`.mp3` -> `.flac`):** If the exact extension misses, Tier 2 checks the extension-less suffix
  at `>= 2` segments (`Miles Davis/Kind of Blue/01 So What.*`). If exactly one readable audio track matches and
  (when known) duration agrees within `±5 s`, it auto-matches — letting users who re-ripped MP3s to FLAC keep all
  their old playlists working.

#### Tier 4 details (Spotify / Exportify CSV and tag-only matching)

- **Text normalization (applied symmetrically to imported metadata and library tracks):**
  - Unicode NFC -> diacritics folding (`Dvořák` -> `dvorak`, `Sigur Rós` -> `sigur ros`) -> lowercase.
  - Normalize punctuation: `&` -> `and`, strip smart/straight quotes and brackets, strip leading `"the "` on artist
    names for comparison.
  - Strip common streaming-catalog suffixes from titles and albums for scoring (while retaining the raw text for
    tie-breaking): `"(Remastered 2011)"`, `"[2009 Digital Remaster]"`, `"- 2015 Remaster"`, `"(Deluxe Edition)"`,
    `"(Album Version)"`, `"(feat. ...)"` / `"ft. ..."`.
  - Split multi-artist CSV fields (Exportify joins artists with `;`, e.g., `"Miles Davis;John Coltrane"`) and score
    against both the full artist string and the primary artist.
- **Candidate generation & scoring:**
  - Rather than O(M × N) brute-force scanning 100,000 tracks in Go for every row of a 500-track CSV, the matcher queries
    PostgreSQL's indexed `music_tracks` (first exact normalized `(title, artist)`, then `pg_trgm` top-10 candidates per
    entry). Even a 500-song Exportify CSV resolves in ~1–2 seconds against a 100,000-track library.
  - **Duration guardrail:** Duration is a powerful false-positive killer. Agreement within `<= 2 s` awards `15 pts`;
    `<= 5 s` awards `10 pts`; `<= 10 s` awards `4 pts`; disagreement `> 30 s` applies a **`-25 pt` penalty** so a
    3-minute studio single is never auto-matched to a 12-minute live version.

### Preview-then-commit flow and unmatched report

Imports never silently write a half-broken playlist:

1. **Preview (`POST /api/v1/music/playlists/import/preview`):** Parses and matches the file without modifying disk or
   database. Returns a structured preview with a short-lived server-side preview token (or stateless client-submitted
   resolved list on commit) showing:
   - Counts by bucket: `matchedExactPath`, `matchedRelocated`, `matchedByIsrc`, `matchedByTags`, `needsReview`,
     `unmatched`, `skippedRemote`.
   - For `needsReview` entries: the original imported metadata plus the top 3 readable library candidates (title,
     artist, album, duration, match reason) so the user can tap the right one or skip.
   - For `unmatched` entries: original title, artist, album, duration, raw path, and plain reason (`"Not in your
     library"`, `"Remote stream URL not supported"`).
2. **Commit (`POST /api/v1/music/playlists/import`):** Writes the final `.m3u8` file to
   `users/<username>/Playlists/<name>.m3u8` using the existing `CreatePlaylist` / `FormatM3U8` pipeline and publishes
   `EventUpload`.
   - **Unmatched handling toggle:** Defaults to **Keep as missing placeholders** for file-based playlists (`.m3u8`,
     `.m3u`, `.pls`, `.xspf` — matching JN-MU-022 so track order is preserved if the user uploads those albums later)
     and **Skip unmatched** for metadata-only lists (Spotify/Exportify CSV, where there is no file path to re-link).
   - **Download unmatched report:** One tap downloads `<name>-missing.csv` (`Title,Artist,Album,Duration,Original Path,Reason`)
     generated directly from the preview response (zero extra server storage).
3. **Bonus win — "Fix missing songs" on existing playlists:** Reuse the exact same 4-tier matcher on
   `POST /api/v1/music/playlists/{name}/relink` so if a user moved music outside Quark (e.g., on a USB drive plugged
   into a laptop) and an existing `.m3u8` shows missing tracks, one tap re-matches them in place.

## Decision 3: smart playlists — rule model, storage, ratings, and 100k performance

### Per-user ratings and favorites (prerequisite for `rating` rules)

Today `origin/main` has per-user play counts and last-played timestamps (`music_play_history`,
`081_music_play_history.up.sql`), but **no track rating or favorite flag**.

- **Why ratings must live in PostgreSQL per user (not in audio file `POPM` tags):**
  1. Multiple household accounts share the same music folders (`groups/everyone` or shared albums). Alice's 5-star
     rating cannot overwrite Bob's 2-star rating.
  2. Regular members often have read-only access to shared music folders and cannot write embedded tags.
  3. Changing a star rating should take milliseconds without rewriting a 50 MiB FLAC file and snapshotting versions.
- **Recommended schema change (backward-compatible expand migration):**
  Extend `music_play_history` (keeping its existing `(user_id, serial, rel_path)` primary key) rather than adding a
  second per-user table:
  ```sql
  -- Expand music_play_history into per-user track listening & preference state.
  -- Backward-compatible: previous release still writes play_count and last_played_at.
  ALTER TABLE music_play_history
      ALTER COLUMN play_count SET DEFAULT 0,
      ALTER COLUMN last_played_at DROP NOT NULL,
      ALTER COLUMN last_played_at DROP DEFAULT,
      ADD COLUMN rating   SMALLINT CHECK (rating BETWEEN 1 AND 5),
      ADD COLUMN loved    BOOLEAN  NOT NULL DEFAULT FALSE,
      ADD COLUMN rated_at TIMESTAMPTZ;

  CREATE INDEX idx_music_play_history_rating
      ON music_play_history (user_id, rating DESC) WHERE rating IS NOT NULL;

  CREATE INDEX idx_music_play_history_loved
      ON music_play_history (user_id) WHERE loved = TRUE;
  ```
  - **Why extending `music_play_history` beats a second table:** Every smart playlist that filters or sorts by
    `playCount`, `lastPlayed`, `rating`, or `loved` performs **at most one `LEFT JOIN`** per user instead of two, and
    moving a track updates one table!
  - **Move-path cleanup:** Wire `MoveMusicPlayHistory` alongside `MoveMusicTracks` (`internal/music/library.go`) and
    `RewritePlaylistsOnMove` (`internal/files/files.go:764`, `internal/server/ingestion.go:378`) so renaming an album
    folder preserves play counts, last-played dates, ratings, and favorites.
- **Companion `music_tracks` columns (same migration, bumping `ScannerVersion` from `2` to `3`):**
  - `isrc TEXT NOT NULL DEFAULT ''` (read from ID3 `TSRC`, Vorbis `ISRC`, MP4 `----:com.apple.iTunes:ISRC`), indexed
    with partial index `CREATE INDEX idx_music_tracks_isrc ON music_tracks (isrc) WHERE isrc <> '';`.
  - `added_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP` (backfilled from `to_timestamp(mtime)` on existing rows,
    preserved across `UpsertMusicTrack` re-scans so re-scanning never resets "Recently added"), indexed with
    `CREATE INDEX idx_music_tracks_added_at ON music_tracks (added_at DESC, id DESC);`.

### Rule model

A smart playlist is a small, declarative JSON rule document — expressive enough for real listening habits, strict
enough to compile cleanly to indexed SQL without arbitrary scripting:

```json
{
  "version": 1,
  "match": "all",
  "rules": [
    {
      "match": "any",
      "rules": [
        { "field": "genre", "op": "is", "value": "Jazz" },
        { "field": "genre", "op": "is", "value": "Soul" }
      ]
    },
    { "field": "year", "op": "between", "value": [1958, 1975] },
    { "field": "rating", "op": "gte", "value": 4 },
    { "field": "lastPlayed", "op": "notInLastDays", "value": 30 }
  ],
  "sort": { "field": "random", "order": "asc" },
  "limit": { "tracks": 100 }
}
```

- **Nesting & bounds:** Top-level `match` is `"all"` (AND) or `"any"` (OR). One level of nested rule groups (`maxDepth
  = 2`) and at most **50 leaf rules** per smart playlist cover complex mixes like `(Jazz OR Soul) AND 1958–1975 AND 4+
  stars` without allowing pathological query trees.
- **Supported fields and operators:**

| Field | Type | Backing column | Operators | Notes |
| --- | --- | --- | --- | --- |
| `title`, `artist`, `albumArtist`, `album`, `genre` | Text | `music_tracks.*` | `is`, `isNot`, `contains`, `notContains`, `startsWith`, `endsWith`, `in` | Case-insensitive and diacritic-folded (`immutable_unaccent(lower(...))`). `contains` uses the `pg_trgm` GIN index. |
| `year` | Integer | `music_tracks.year` | `is`, `isNot`, `gte`, `lte`, `between`, `isEmpty` | `isEmpty` matches `year IS NULL`. |
| `durationSec` | Integer (seconds) | `music_tracks.duration_ms` | `gte`, `lte`, `between` | Converted to milliseconds in SQL (`value * 1000`). |
| `addedAt` | Date / relative days | `music_tracks.added_at` | `inLastDays`, `notInLastDays`, `after`, `before` | Relative days evaluated against `NOW() - ($n * INTERVAL '1 day')`. |
| `folder` | Path prefix | `music_tracks.rel_path` (optional `serial`) | `under`, `notUnder` | Uses `substr` prefix match (never raw `LIKE` wildcards, matching `sql/queries/music.sql:5`). Lets a user scope a smart playlist to `Music/Jazz` or an external USB drive. |
| `format` | Enum | `music_tracks.rel_path` extension | `is`, `in` | Allowlisted audio extensions (`flac`, `mp3`, `opus`, `ogg`, `m4a`, `aac`, `wav`, `wma`). |
| `playCount` | Integer | `COALESCE(h.play_count, 0)` | `is`, `gte`, `lte`, `between` | Triggers conditional `LEFT JOIN music_play_history`. `is 0` matches unplayed tracks (including rows not yet in `music_play_history`). |
| `lastPlayed` | Date / relative days | `h.last_played_at` | `inLastDays`, `notInLastDays`, `after`, `before`, `never` | `notInLastDays` **includes** never-played tracks (`h.last_played_at IS NULL OR h.last_played_at < ...`), matching user expectation for "Forgotten favorites". |
| `rating` | Integer (`1..5`) | `h.rating` | `is`, `gte`, `lte`, `unrated` | Triggers conditional `LEFT JOIN`. `unrated` matches `h.rating IS NULL`. |
| `loved` | Boolean | `COALESCE(h.loved, FALSE)` | `is` (`true` / `false`) | Triggers conditional `LEFT JOIN`. |
| *(Future — #2995)* `composer`, `work`, `catalogNumber` | Text | Added by #2995 | Same text operators | Plug straight into the allowlist map once #2995 lands columns on `music_tracks`. |

- **Sorting & limits:**
  - `sort.field`: `albumOrder` (default, matching `ListMusicTracks`), `title`, `artist`, `album`, `year`, `addedAt`,
    `durationSec`, `playCount`, `lastPlayed`, `rating`, or `random`. Every deterministic sort ends with `t.id` so page
    boundaries are completely stable.
  - `limit.tracks`: default `500`, hard max `MaxPlaylistEntries = 10,000`. Optional `limit.minutes` (e.g., *"60
    minutes of workout tracks"*) enforced cleanly in Go while reading rows from the sorted cursor (stopping once
    cumulative `duration_ms` crosses the target, never scanning the rest of the library).

### Storage options: portable `.nsp` files vs. PostgreSQL table

| Option | Where smart playlists live | Trade-offs |
| --- | --- | --- |
| **Option S1: Portable `.nsp` JSON files in `users/<username>/Playlists/`** *(recommended)* | `users/<username>/Playlists/<name>.nsp` on the internal drive, right beside `<name>.m3u8` (capped at `64 KiB`). | **For:** Zero new DB table (honors `AGENTS.md`'s "Minimizing Database Usage"); keeps every playlist a user owns in one folder visible in Files and included in file backups; directly fulfills #3001's *"saved rules that are portable queries"*; supports Navidrome `.nsp` interoperability (a user can drop a Navidrome `.nsp` file into `Playlists/` and Quark reads common fields automatically, translating Navidrome's `all`/`any` operators on load). **Against:** Listing playlists reads the small `.nsp` files from VFS (sub-millisecond for dozens of `< 2 KiB` files); case-insensitive name uniqueness must check both `.m3u8` and `.nsp`. |
| **Option S2: PostgreSQL `music_smart_playlists` table** | One table `(id, user_id, name, rules_jsonb, updated_at)` in PostgreSQL. | **For:** Single SQL query to list smart playlists; natural if shared multi-user smart playlists are ever added. **Against:** Splits a user's playlists across two stores (disk for `.m3u8`, DB for smart), hides smart playlists from Files and simple folder backups, and adds a DB table when files already work cleanly for static playlists. |

**Recommendation: Option S1 (`.nsp` JSON files in `users/<username>/Playlists/`).** Enforce case-insensitive name
uniqueness across both `.m3u8` and `.nsp` so a user never sees two playlists with the same name. On load, accept both
Quark's clean v1 schema and standard Navidrome `.nsp` syntax (e.g. `{"all": [{"is": {"genre": "Jazz"}}], "sort":
"lastPlayed", "order": "desc", "limit": 50}`), normalizing internally so dropped-in `.nsp` files work out of the box.

### Evaluation and performance on a 100,000-track library

Quark runs on modest home hardware — typically a 4-core ARM board or mini-PC with 2–4 GiB RAM, PostgreSQL 16, and a
16-connection pool (`docs/architecture/capacity.md`). At 100,000 tracks, `music_tracks` is roughly **35–40 MiB** of
table heap plus **~25–30 MiB** of B-tree and GIN indexes — small enough to sit warmly in PostgreSQL's `shared_buffers`
and the Linux page cache, **provided** we avoid four specific scaling traps.

#### How the query compiles safely

`internal/db/music_smart_playlist.go` compiles a validated rule tree into one parameterized PostgreSQL query (a
documented dynamic-query exception to sqlc, identical to `internal/db/music_search.go` per `AGENTS.md`):

- Every field name and operator is looked up in a static Go allowlist map; unknown fields or operators fail validation
  with `400 Bad Request` before any SQL is built.
- Every literal value is bound as a positional parameter (`$1`, `$2`, …); zero string concatenation of user input.
- `LEFT JOIN music_play_history h ON h.user_id = $1 AND h.serial = t.serial AND h.rel_path = t.rel_path` is emitted
  **only** when a rule or sort references `playCount`, `lastPlayed`, `rating`, or `loved`.
- Query timeout: every smart playlist evaluation runs with a `5 s` context deadline so a pathological rule on a cold
  spinning USB/HDD box can never tie up the 16-connection pool.

#### Indexes required for 100,000 tracks

| Index | Table | Smart playlist / search workload it accelerates |
| --- | --- | --- |
| `idx_music_tracks_genre` *(exists)* | `music_tracks (LOWER(genre))` | `genre is / in` |
| `idx_music_tracks_artist` *(exists)* | `music_tracks (LOWER(album_artist))` | `albumArtist is` |
| `idx_music_tracks_year` *(new)* | `music_tracks (year)` | `year is / gte / lte / between` |
| `idx_music_tracks_added_at` *(new)* | `music_tracks (added_at DESC, id DESC)` | `addedAt inLastDays`, "Recently added" sort |
| `idx_music_tracks_duration` *(new)* | `music_tracks (duration_ms)` | `durationSec gte / lte / between` |
| `idx_music_tracks_serial_path_prefix` *(new)* | `music_tracks (serial, rel_path text_pattern_ops)` | `folder under` + non-admin readable prefix pushdown |
| `idx_music_tracks_search_trgm` *(new, shared with Search)* | `music_tracks USING GIN (immutable_unaccent(lower(title \|\| ' ' \|\| artist \|\| ' ' \|\| album_artist \|\| ' ' \|\| album)) public.gin_trgm_ops)` | `contains` rules + fuzzy Library Search |
| `idx_music_play_history_recent` & `_most` *(exist)* | `music_play_history (user_id, last_played_at DESC, ...)` / `(user_id, play_count DESC, ...)` | `lastPlayed`, `playCount` rules & sorts |
| `idx_music_play_history_rating` & `_loved` *(new, partial)* | `music_play_history (user_id, rating DESC) WHERE rating IS NOT NULL` / `(user_id) WHERE loved = TRUE` | `rating >= 4`, `loved = true` (tiny partial indexes!) |

#### Estimated query performance at 100,000 tracks

> **Honest verification note:** These latency estimates are derived from PostgreSQL 16 index selectivity and row sizes
> (`~35–40 MiB` warm table heap on a 4-core SBC) rather than live measurements in this docs-only session. **Follow-up
> Ticket 5** includes a seeded 100,000-row PostgreSQL benchmark (`go test -bench`) that measures p50/p95 timings and
> `EXPLAIN (ANALYZE, BUFFERS)` plans for every row below before merging.

| Smart playlist example (100k-track library) | Expected PostgreSQL plan | Estimated warm p95 | Notes |
| --- | --- | --- | --- |
| **Favorites** (`loved = true`, sort `lastPlayed DESC`, limit 500) | Index scan on `idx_music_play_history_loved` -> nested loop PK lookup into `music_tracks` | **~2–6 ms** | Drives from the small per-user `music_play_history` subset (typically 100–2,000 rows). |
| **Recently added** (`addedAt inLastDays 30`, sort `addedAt DESC`, limit 200) | Index scan backward on `idx_music_tracks_added_at`, stops at `LIMIT` | **~1–4 ms** | Touches only the newest matching rows. |
| **1970s Jazz** (`genre is Jazz AND year between 1970 and 1979`, limit 500) | BitmapAnd of `idx_music_tracks_genre` + `idx_music_tracks_year` -> bitmap heap scan | **~3–12 ms** | Zero `music_play_history` join emitted. |
| **Forgotten favorites** (`rating >= 4 AND lastPlayed notInLastDays 90`, limit 100) | Index scan on `idx_music_play_history_rating` -> filter `last_played_at` -> PK join to `music_tracks` | **~3–10 ms** | Selective per-user partial index avoids touching 98% of the library. |
| **Unplayed songs** (`playCount is 0`, sort `addedAt DESC`, limit 200) | Index scan on `idx_music_tracks_added_at` + `NOT EXISTS` anti-join into `music_play_history` | **~5–15 ms** | Stops as soon as 200 unplayed rows are found; never scans all 100k tracks! |
| **Contains text** (`title contains "acoustic"`, limit 200) | GIN bitmap index scan on `idx_music_tracks_search_trgm` + recheck | **~5–20 ms** | Avoids full sequential scan on unanchored `ILIKE '%acoustic%'`. |
| **Random 100 songs across whole library** (`sort: random`, limit 100) | Seeded hash sample / ID-range oversampling (see Trap 3 below) | **~8–25 ms** | Avoids sorting all 100k rows with `ORDER BY RANDOM()`. |
| **Worst-case unselective scan** (`durationSec >= 180` matching 80k rows, sort `title ASC`, limit 200) | Parallel/sequential heap scan + top-N heapsort (in memory, `~2 MiB`) | **~30–70 ms** | Still well inside interactive budget (< 100 ms) and zero heap blow-up in Go. |

#### Four 100,000-track scaling traps prevented by design

1. **Trap 1 — Evaluating every smart playlist on `GET /api/v1/music/playlists`:**
   - Today `ListPlaylists` (`internal/music/playlists.go:93`) parses every `.m3u8` and `Stat`s every track inside it.
     If a user has 15 smart playlists on a 100k-track library, running 15 SQL queries on every tab open would stall the
     Playlists tab.
   - **Fix:** `GET /api/v1/music/playlists` returns smart playlist summaries straight from their small `.nsp` files
     (`kind: "smart"`, `ruleSummary`, `updatedAt`, `trackCount: null` until evaluated or served from a tiny per-user
     in-memory TTL cache invalidated on `music_library_changed` / play / rating mutations). Full evaluation runs only
     when the user opens or plays that smart playlist. (As a companion cleanup in Ticket 5, batch `GetMusicTrack` calls
     for large static `.m3u8` playlists instead of querying one track at a time.)
2. **Trap 2 — Streaming 100,000 rows through Go for non-admin access checks:**
   - `internal/music/library.go:1243` (`streamReadable`) currently walks `music_tracks` in Go batches for non-admins.
     That works at 2,000 tracks but would read 100,000 rows over the DB pool on every smart playlist open for a
     household member.
   - **Fix:** Derive the caller's readable `(serial, rel_path prefix)` roots from `accessutil.Access` (typically 2–20
     prefixes such as `users/bob/%` and `groups/family/%`) and emit them as an indexed SQL pre-filter using
     `idx_music_tracks_serial_path_prefix`, then keep `access.Check` in Go on every returned row (via
     `searchutil.ReadablePage`) as the final authoritative gate so permissions can never diverge — including any
     denied sub-folder inside a readable root!
3. **Trap 3 — `ORDER BY RANDOM()` full-table sort and unstable pagination:**
   - `ORDER BY RANDOM()` forces PostgreSQL to compute a random float for all 100,000 rows and sort them (~80–150 ms)
     and breaks pagination (page 2 returns duplicates from page 1).
   - **Fix:** Accept a client/session integer `seed` (defaulting to a per-open random int64) and order by
     `hashtext(t.id::text || ':' || $seed)` for deterministic, duplicate-free pagination. When there are no selective
     filters and `limit <= 500` on a table `> 10,000` rows, use a fast two-step random ID-window sample (oversample
     `3×` random `id` ranges from `[min_id, max_id]` and filter) before falling back to `hashtext` if fewer than
     `limit` rows match.
4. **Trap 4 — Eager full-list loading in Flutter (`MusicService._pages`):**
   - `lib/services/music_service.dart:417` fetches every page of a listing into memory up front. On a 10,000-track
     smart playlist that would issue 50 sequential HTTP requests before rendering row 1.
   - **Fix:** `GET /api/v1/music/smart-playlists/{name}?offset=0&limit=100&seed=...` returns one page plus `total`
     (capped/exact) so the Flutter playlist detail view paginates lazily with `ListView.builder`. Tapping **Play** loads
     a bounded playback snapshot (first `500` tracks by default, up to `2,000`) into `PlayQueueController`.

## Decision 4: library search — upgrading PostgreSQL full-text search

### Why PostgreSQL (`unaccent` + `tsvector` + `pg_trgm`) — not SQLite FTS5

Issue #3001 asked about SQLite FTS5 (`unicode61 remove_diacritics 2`). Since #3001 was filed, Quark moved completely
to PostgreSQL (#4606) and already shipped `066_music_search.up.sql` and `internal/db/music_search.go`:

- `066_music_search.up.sql` already installs `unaccent`, creates the `music_search` text search configuration
  (`unaccent, pg_catalog.simple` — folding accents without stemming artist names), and builds the weighted GIN index
  `idx_music_tracks_search_vector` (`title` A, `artist` B, `album_artist` B, `album` C, `genre` D).
- `067_file_index_trgm.up.sql` already installs `pg_trgm` in `public`.

PostgreSQL gives us everything FTS5 offered **plus** real trigram typo tolerance (`pg_trgm`), which SQLite FTS5 does
not have natively.

### Four concrete gaps in `internal/db/music_search.go` today — and how to fix each

| Gap in `origin/main` today | User-visible symptom | Fix in `internal/db/music_search.go` |
| --- | --- | --- |
| **1. Plain multi-word text uses `phraseto_tsquery`** (`internal/db/content_search.go:123`) | Typing `miles blue` requires `"miles"` and `"blue"` to be adjacent (`miles <-> blue`), so it **misses** `Miles Davis` — `Kind of Blue`! | For unquoted plain input, split into sanitized lexemes joined with `&` (`AND`), so words can match across `title`, `artist`, `album`, and `genre` in any order. Reserve exact adjacency (`<->`) for `"quoted phrases"`. |
| **2. No prefix matching while typing** (`internal/db/content_search.go:130` even strips `*`) | Typing `dvor` or `beeth` returns **zero** hits until the whole word is typed. | Append `:*` to the last unquoted token (after stripping any punctuation that could break `to_tsquery` syntax, using safe lexeme quoting/splitting). PostgreSQL's GIN `tsvector` index accelerates `:*` prefix scans natively! |
| **3. No typo or transliteration tolerance** | `"Dvorak"` matches `"Dvořák"` (good!), but `"Beethovan"` misses `"Beethoven"`, `"Rachmaninov"` misses `"Rachmaninoff"`, and `"Tchaikovsky"` misses `"Tschaikowsky"`. | Add a **two-stage search** with a `pg_trgm` GIN index (details below): Stage 1 runs fast exact/prefix `tsvector` search; Stage 2 runs `pg_trgm` fuzzy fallback **only** when Stage 1 returns fewer than `limit` hits and the free-text term is `>= 3` characters. |
| **4. Missing structured operators & catalog numbers** | Only `title:`, `artist:`, `album_artist:`, `album:`, `genre:` exist; `year:1959`, `year:1960-1969`, `folder:jazz`, `format:flac`, `rating:>=4`, `unplayed:true`, `k525` vs `K. 525` do not work. | Replace the single regex in `buildPostgresMusicQuery` (`internal/db/music_search.go:85`) with a small structured tokenizer supporting typed SQL predicates + catalog-number normalization (and ready-made hooks for #2995's `composer:` and `work:`). |

### Two-stage search with `pg_trgm` fuzzy fallback

PostgreSQL rejects `public.unaccent(...)` directly inside an expression index because `unaccent` is marked `STABLE`
rather than `IMMUTABLE` (its dictionary can theoretically be altered). Follow the standard PostgreSQL pattern in a
backward-compatible migration:

```sql
-- Immutable wrapper pinned to public.unaccent so expression GIN indexes can use it.
CREATE OR REPLACE FUNCTION music_norm_text(input TEXT)
RETURNS TEXT
LANGUAGE SQL
IMMUTABLE
PARALLEL SAFE
AS $$
    SELECT public.unaccent('public.unaccent', lower(COALESCE(input, '')));
$$;

-- Shared by Library Search fuzzy fallback and Smart Playlist "contains" rules.
CREATE INDEX idx_music_tracks_search_trgm
    ON music_tracks
    USING GIN (
        music_norm_text(title || ' ' || artist || ' ' || album_artist || ' ' || album)
        public.gin_trgm_ops
    );
```

*(Note: following `066_music_search.up.sql` and `067_file_index_trgm.up.sql`, the migration resolves the installed
schema of `unaccent` and `pg_trgm` via `pg_extension` inside a `DO $$` block so parallel test schemas work cleanly.)*

**Query execution flow:**

1. **Stage 1 — Full-text search (`idx_music_tracks_search_vector`, ~1–5 ms at 100k tracks):**
   - Applies all structured `WHERE` filters (`year`, `folder`, `format`, `rating`, `loved`, `unplayed`, `isrc`, plus
     column-scoped `artist:` / `title:` / `album:` / `genre:`).
   - Matches free-text terms via `music_search` (`unaccent` + `simple`, `&`-joined with `:*` on the trailing token;
     `"quoted"` phrases via `phraseto_tsquery`; `OR` / `-exclude` / `NOT` preserved).
   - Ranks by `ts_rank(vector, q, 1)` (title A > artist/album_artist B > album C > genre D), with a small boost when
     all tokens match inside `title` or `artist`.
2. **Stage 2 — Fuzzy trigram fallback (`idx_music_tracks_search_trgm`, ~5–20 ms at 100k tracks):**
   - Runs **only** when Stage 1 returns `< limit` readable hits, the free-text portion has `>= 3` characters, and the
     user did not wrap the entire query in exact quotes.
   - Queries `music_norm_text(...) %> music_norm_text($q)` (PostgreSQL `pg_trgm` `word_similarity` operator, threshold
     `0.38` for 3–5 char terms and `0.32` for `>= 6` char terms, applied with `SET LOCAL pg_trgm.word_similarity_threshold`
     inside a short read-only transaction — or explicit `word_similarity(...) >= $thresh` combined with the `%` / `<%`
     index operator so the GIN index is always used!).
   - Still enforces every structured operator (`year:`, `folder:`, `format:`, etc.) and `accessutil.Access`.
   - Deduplicates any track IDs already returned by Stage 1, ranks fuzzy hits by `word_similarity DESC`, and marks them
     `fuzzy: true` in `SearchResult` so the UI can show a quiet *"Closest matches"* notice.

### Search fields, operators, and classical catalog-number normalization

| Operator | Example | SQL translation | Status |
| --- | --- | --- | --- |
| `title:`, `artist:`, `album_artist:` (`albumartist:`), `album:`, `genre:` | `artist:"Nina Simone"` | Existing `music_search` column-scoped `tsvector` match (plus `:*` on single unquoted token) | Exists; upgraded with `albumartist:` alias and prefix |
| `year:` | `year:1959`, `year:1960-1969`, `year:>=2020`, `year:<=1980` | Indexed `t.year = $1` / `BETWEEN $1 AND $2` / `>= $1` / `<= $1` | New (Ticket 2) |
| `folder:` / `path:` | `folder:Classical/Bach` | Safe `substr` prefix or case-insensitive path segment match on `t.rel_path` | New (Ticket 2) |
| `format:` | `format:flac` | Extension match on `LOWER(t.rel_path)` against allowlisted audio extensions | New (Ticket 2) |
| `isrc:` | `isrc:USSM15900113` | Exact uppercase match on `t.isrc` (after Ticket 1) | New (Ticket 2 after Ticket 1) |
| `rating:`, `loved:`, `unplayed:` | `rating:>=4`, `loved:true`, `unplayed:true` | Conditional `LEFT JOIN music_play_history` for caller's `user_id` | New (Ticket 2 after Ticket 1) |
| **Catalog numbers** | `BWV 1007`, `bwv1007`, `K. 525`, `K525`, `KV 525`, `Op. 27`, `Opus 27`, `D. 960`, `Hob. XVI:52` | Deterministic query normalizer expands compact/punctuated catalog tokens into `(bwv <-> 1007 \| bwv1007)` / `((k \| kv) <-> 525 \| k525 \| kv525)` / `((op \| opus) <-> 27 \| op27)` so all common spellings match existing track/album titles today and dedicated catalog columns after #2995 | New (Ticket 2 — works immediately, no dependency on #2995) |
| `composer:`, `work:` | `composer:dvorak work:"new world"` | Reserved in the parser; activates automatically once #2995 adds `composer` and `work` columns to `music_tracks` and adds them at weight `B` to `idx_music_tracks_search_vector` | Deferred to #2995 |

### Diacritics and punctuation notes

- PostgreSQL's built-in `unaccent.rules` already folds `Dvořák` -> `Dvorak`, `Björk` -> `Bjork`, `Café` -> `Cafe`,
  `Mötley` -> `Motley`, `Sigur Rós` -> `Sigur Ros`, `Łódź` -> `Lodz`, `Ø` -> `O`, and `ß` -> `ss`.
- Punctuated band names (`R.E.M.`, `AC/DC`, `P!nk`, `B-52's`) are handled safely by letting PostgreSQL's own
  `to_tsvector('music_search', ...)` tokenizer parse sanitized terms (and never injecting raw punctuation into
  `to_tsquery` syntax). A plain query like `AC/DC` or `P!nk` never throws a PostgreSQL syntax error.
- **Keep songs out of global file-content search** (consistent with `docs/architecture/music-library.md`). Music search
  stays scoped to `/music` and `GET /api/v1/music/search`.

## Decision 5: plain wording for the UI

People using Quark should never have to know what `M3U8`, `PLS`, `XSPF`, `ISRC`, `NSP`, `tsvector`, or `pg_trgm` mean
just to move their playlists over or find a song. File extensions appear only as quiet secondary labels in the import
and export pickers.

### Playlists tab (`/music/playlists`)

- **Top actions:**
  - Wide layout: **New playlist** (primary chip) · **New smart playlist** · **Import**
  - Compact phone layout (`QuarkAppBar.isCompact`, honoring `AGENTS.md` #4150): **New playlist** stays visible;
    **New smart playlist** and **Import** sit in a labeled **More** menu beside it.
- **List rows:**
  - Static playlist: `"Road Trip"` · `"42 songs · 2 hr 48 min"` (plus `"2 missing"` badge when `missingCount > 0`).
  - Smart playlist: `"Forgotten favorites"` with a small sparkle/auto icon · `"Auto-updated · Rated 4+ stars, not played in 90 days"`.
- **Empty state:** *"No playlists yet. Create one, set up a smart playlist that updates itself, or import one from another app."*

### Playlist detail page (`/music/playlists/<name>`)

- **Static playlist header (`MusicPlaylistHeader`):**
  - **Play** · **Export** · **Rename** · **Delete**
  - When `missingCount > 0`, show a quiet banner above the list:
    > *"3 songs couldn't be found where this playlist expects them."*  **[ Find moved songs ]**
- **Smart playlist header:**
  - Plain rule summary line (e.g. *"Matches all rules: Genre is Jazz · Year is 1958–1975 · Rated 4 stars or higher"*)
  - Actions: **Play** · **Edit rules** · **Save as playlist** *(freezes current songs into a regular playlist)* ·
    **Export** · **Rename** · **Delete**

### Import flow (dialog / sheet)

```text
┌─────────────────────────────────────────────────────────────┐
│ Import playlist                                        [×]  │
├─────────────────────────────────────────────────────────────┤
│ Playlist name: [ Road Trip                              ]   │
│                                                             │
│ 48 of 52 songs matched your library                         │
│   · 41 matched by file path   · 7 matched by song info      │
│                                                             │
│ Needs a quick check (2)                                     │
│   "So What" — Miles Davis (9:22)                            │
│   ● Kind of Blue · Miles Davis (9:22)            [ Change ] │
│   ○ Kind of Blue (Legacy Edition) · Miles Davis (9:25)      │
│                                                             │
│ Not found on your Quark (2)                                 │
│   · "Blue in Green" — Bill Evans Trio                       │
│   · "Flamenco Sketches (Alt)" — Miles Davis                 │
│   [ ] Keep missing songs as placeholders                    │
│   [ Download missing list (.csv) ]                          │
├─────────────────────────────────────────────────────────────┤
│                                      [ Cancel ] [ Import ]  │
└─────────────────────────────────────────────────────────────┘
```

- **File picker copy:**
  - Title: **Import playlist**
  - Helper text: *"Pick a playlist file from your device or your Quark files (.m3u8, .m3u, .pls, .xspf, .csv, or Apple Music XML)."*
- **Apple Music / iTunes XML extra step:**
  - Shows a checklist of the user's playlists found in the file (system playlists like "Music" and "Downloaded" hidden
    by default under *"Show built-in playlists"*).
  - Two checkboxes:
    - `[x]` **Import play counts** — *"Keeps whichever count is higher, so importing again won't double-count."*
    - `[x]` **Import star ratings** — *"Only fills in songs you haven't rated on Quark yet."* (plus an optional
      *"Replace ratings I already set on Quark"* sub-option, off by default).

### Export sheet

- Title: **Export "Road Trip"**
- Radio choices (plain name first, extension and short explanation second):
  - **Standard playlist (.m3u8)** *(default)* — *"Works in VLC, foobar2000, Poweramp, and most music players."*
  - **Classic playlist (.pls)** — *"For older players and car stereos."*
  - **Detailed playlist (.xspf)** — *"Keeps full song details so another app can match moved files."*
  - **Spreadsheet list (.csv)** — *"Open in Sheets or Excel, or bring into another app."*
  - *(Smart playlists only)* **Smart playlist rules (.nsp)** — *"Saves the rules themselves for another Quark or Navidrome."*
- Action button: **Download**

### Smart playlist rule builder

- Title: **New smart playlist** / **Edit smart playlist**
- Quick starter chips at the top when creating: **Favorites** · **Recently added** · **Forgotten favorites** · **Never
  played** · **Long listens** (one tap populates editable rules).
- Rule header: *"Include songs that match **[ all v ]** of these rules"* (`all` / `any`), with **+ Add rule** and
  **+ Add rule group**.
- Plain field labels: **Title**, **Artist**, **Album artist**, **Album**, **Genre**, **Year**, **Length**, **Date
  added**, **Play count**, **Last played**, **Rating**, **Favorite**, **Folder**, **File format**.
- Plain operator labels: **is**, **is not**, **contains**, **does not contain**, **starts with**, **is at least**,
  **is at most**, **is between**, **in the last … days**, **not in the last … days**, **never played**, **is in
  folder**, **is not in folder**.
- Order & cap row: *"Sort by **[ Recently added v ]**"* · *"Limit to **[ 500 ]** songs"* (optional checkbox: *"Limit
  total length to [ 60 ] minutes"*).
- Live footer: *"Matches 142 songs"* (debounced 300 ms) · **[ Cancel ]** **[ Save ]**.

### Library search & filter chips

- Search bar placeholder: *"Search songs, artists, albums…"* (existing `FileTypeSearchBar`).
- Tappable filter chips shown right beneath the search bar once focused:
  **Artist** · **Album** · **Genre** · **Year** · **4+ stars** · **Favorites** · **Unplayed**
  - Tapping a chip either toggles a filter (`loved:true`, `unplayed:true`, `rating:>=4`) or opens a tiny inline prompt
    / inserts the prefix (`year:`) so non-technical listeners never have to memorize operator syntax, while power users
    can still type `artist:dvorak year:1960-1980` or `bwv 1007` directly.
- When results come from Stage 2 fuzzy fallback, show a quiet line above those hits:
  *"Closest matches for \"Beethovan\""*.
- Track row actions & player bar gain a compact **Favorite** heart toggle and **Rate song (1–5 stars)** menu item so
  ratings are easy to set while listening.

## API sketch

All new routes mount on the existing `internal/music` router (`internal/music/routes.go`) with Huma OpenAPI 3.1
operation specs, scoped strictly to the authenticated caller's own playlists, listening state, and `accessutil.Access`
readable files:

| Method & path | Purpose | Notes |
| --- | --- | --- |
| `GET /api/v1/music/playlists/{name}/export` | Stream playlist download in `?format=m3u8\|m3u\|pls\|xspf\|csv\|nsp` | Works for both static `.m3u8` and smart `.nsp` playlists (`format=nsp` valid for smart only). |
| `POST /api/v1/music/playlists/import/preview` | Parse & run 4-tier matcher on an uploaded file or `{serial, relPath}` from Files | No side effects; bounded to `4 MiB` sync (or `64 MiB` Apple Music XML via `music_playlist_import` job). Returns matched, `needsReview` (with top 3 candidates), `unmatched`, and `skippedRemote`. |
| `POST /api/v1/music/playlists/import` | Commit resolved import into `users/<username>/Playlists/<name>.m3u8` (and optional play counts / ratings for Apple Music XML) | Publishes `EventUpload` + `music_library_changed`. Enforces `409 Conflict` on case-insensitive duplicate name unless `overwrite` is false/auto-renamed by UI. |
| `POST /api/v1/music/playlists/{name}/relink` | Re-run 4-tier matcher on `missing: true` entries of an existing `.m3u8` | Supports `?dryRun=true` preview before rewriting the `.m3u8`. |
| `GET /api/v1/music/playlists` *(extended)* | List both static `.m3u8` and smart `.nsp` playlists in one unified list | Adds `kind: "static" \| "smart"` and `ruleSummary` on `PlaylistSummary`; never evaluates smart playlist SQL on list load. |
| `POST /api/v1/music/smart-playlists` | Create `users/<username>/Playlists/<name>.nsp` | Validates rule tree against allowlist, enforces case-insensitive uniqueness across `.m3u8` and `.nsp`. |
| `GET /api/v1/music/smart-playlists/{name}` | Evaluate smart playlist with `?offset=0&limit=100&seed=...` | Returns rule definition, paginated readable tracks, and `total`. |
| `PUT /api/v1/music/smart-playlists/{name}` | Rename and/or update rules of a smart playlist | Atomic VFS write; publishes `EventUpload` / `EventMove`. |
| `DELETE /api/v1/music/smart-playlists/{name}` | Delete `.nsp` file without touching audio files | Publishes `EventDelete`. |
| `POST /api/v1/music/smart-playlists/preview` | Return live match count + first 10 sample tracks for unsaved rules | Used by the rule builder (debounced, 5 s query timeout). |
| `POST /api/v1/music/smart-playlists/{name}/snapshot` | Materialize current smart playlist matches as a static `.m3u8` playlist | Body `{targetName}`; standard `409` conflict checks. |
| `PUT /api/v1/music/tracks/rating` | Set or clear the caller's 1–5 star `rating` and/or `loved` flag on `{serial, relPath}` | Requires `accessutil.Read` on the track; updates caller's own row in `music_play_history`. |
| `GET /api/v1/music/search` *(extended)* | Upgraded PostgreSQL FTS + operators + `pg_trgm` fuzzy fallback | Adds `fuzzy: bool` on each `SearchResult`; preserves existing `{results: [{track, snippet}]}` shape so older clients keep working. |

## Deliberately not covered in v1

- **Cloud playlist sync (Spotify, Apple Music, Tidal, YouTube Music APIs):** Strictly local-first — no OAuth, no
  phone-home, no third-party API keys. Users bring Exportify CSVs or Apple Music `Library.xml` exports.
- **Writing star ratings into audio file tags (`POPM` / `RATING`):** Ratings are per-user in PostgreSQL so household
  members have independent ratings and read-only shared folders still work.
- **Shared / collaborative household playlists:** Static and smart playlists remain private to
  `users/<username>/Playlists/` in v1 (matching JN-MU-022). Sharing playlists across household accounts can be a later
  feature once playlist ACLs are designed.
- **Classical music data model (`composer`, `work`, `movement`, `recording`) and CUE sheets:** Owned by #2995. This
  design ensures search and smart playlists can add `composer:` and `work:` in a few lines once #2995 lands those
  columns.
- **Audio fingerprinting (AcoustID / Chromaprint) or online metadata lookup:** Excluded by Quark's local-first and
  no-server-decoding constraints (#2378).

## Follow-up build tickets

Ordered in landing order so each pull request is focused, testable, and independently reviewable (Backend API PRs stack
with their Flutter consumers per `AGENTS.md`):

1. **`music: index track ISRC and added_at, add per-user ratings/favorites, and follow file moves in play history`** — **Size: M.**
   *Waits for: nothing (schema and tag foundation).*
   Add a backward-compatible migration adding `isrc` and `added_at` (backfilled from `to_timestamp(mtime)`) plus
   B-tree indexes (`year`, `added_at`, `duration_ms`, `(serial, rel_path text_pattern_ops)`, partial `isrc`) on
   `music_tracks`, and extending `music_play_history` with nullable `rating` (1–5), `loved`, `rated_at`, and partial
   indexes (making `last_played_at` nullable and `play_count` default 0). Read `ISRC` in `internal/music/tags.go`
   (ID3 `TSRC`, Vorbis `ISRC`, MP4 freeform) and bump `ScannerVersion` to `3`. Add `MoveMusicPlayHistory` alongside
   `MoveMusicTracks` (`internal/music/library.go`, `internal/files/files.go:764`, `internal/server/ingestion.go:378`),
   add `PUT /api/v1/music/tracks/rating`, regenerate sqlc and OpenAPI artifacts, and cover with unit and Postgres tests.
   **Difficulty: standard (backward-compatible migration, bounded ISRC tag reading, move-path propagation, and rating endpoint).**

2. **`music: upgrade PostgreSQL library search with prefix matching, structured operators, catalog-number normalization, and pg_trgm fuzzy fallback`** — **Size: M.**
   *Waits for: Ticket 1 (for `isrc:`, `rating:`, `loved:` operators; core search fixes can start immediately).*
   Add the `music_norm_text` immutable `unaccent` wrapper and `idx_music_tracks_search_trgm` GIN index in a
   backward-compatible migration (reusing the `pg_trgm` extension from `067_file_index_trgm.up.sql`). Rewrite
   `buildPostgresMusicQuery` in `internal/db/music_search.go` to support `&`-joined plain multi-word search, trailing
   `:*` prefix matching, `"quoted"` phrases, typed operators (`year:` including ranges, `folder:`/`path:`, `format:`,
   `albumartist:`, `isrc:`, `rating:`, `loved:`, `unplayed:`), catalog-number query normalization (`BWV`, `K`/`KV`,
   `Op`/`Opus`, `D`, `Hob`), and Stage 2 `pg_trgm` `word_similarity` fallback returning `fuzzy: true` only when Stage 1
   falls short. Add unit tests (`internal/db/music_search_test.go`) and Postgres integration tests covering diacritics,
   typos, punctuated artist names (`AC/DC`, `R.E.M.`), and non-admin access isolation.
   **Difficulty: hard (PostgreSQL immutable unaccent + pg_trgm expression index, query parser edge cases, and relevance ranking without regressing exact search speed).**

3. **`music: playlist export (M3U8, M3U, PLS, XSPF, CSV) and 4-tier path/tag import matcher with preview API`** — **Size: L.**
   *Waits for: Ticket 1 (for ISRC matching) and Ticket 2 (for `music_norm_text` / `pg_trgm` candidate lookup).*
   Implement streaming exporters (`.m3u8`, `.m3u`, `.pls`, `.xspf`, `.csv`) and bounded streaming parsers (`.m3u8`,
   `.m3u` with CP1252 fallback, `.pls`, `.xspf`, Spotify/Exportify `.csv`) in `internal/music/` using Go stdlib only.
   Build the 4-tier matcher (exact relative path -> normalized path suffix with NFC + generic-filename guard + format
   upgrade -> exact ISRC -> normalized tag + duration composite scorer) strictly bounded to `accessutil.Access`
   readable tracks. Mount `GET /api/v1/music/playlists/{name}/export`, `POST /api/v1/music/playlists/import/preview`,
   `POST /api/v1/music/playlists/import`, and `POST /api/v1/music/playlists/{name}/relink`, with fuzz tests on every
   parser and cross-account isolation tests.
   **Difficulty: hard (untrusted-file parser safety, 4-tier matching accuracy without false positives, and strict per-user access isolation).**

4. **`music: Apple Music / iTunes Library.xml streaming importer with play counts and ratings`** — **Size: M.**
   *Waits for: Tickets 1 and 3.*
   Add a streaming `encoding/xml.Decoder` plist parser capped at `64 MiB` (zero full-DOM allocation, DTD/XXE disabled)
   extracting `Tracks` (`Location`, tags, `Total Time`, `Play Count`, `Play Date UTC`, non-computed `Rating`, `Loved`)
   and non-system `Playlists`, feeding tracks through Ticket 3's 4-tier matcher. Queue imports `> 4 MiB` as a
   `music_playlist_import` `jobutil` job with progress events, and apply idempotent `GREATEST` play-count/date merges
   and fill-empty (or opt-in overwrite) star ratings into `music_play_history`.
   **Difficulty: hard (bounded streaming plist XML parser under memory limits, system-playlist filtering, and idempotent play-count/rating merge).**

5. **`music: smart playlists (.nsp storage, allowlist SQL compiler, 100k-track benchmarks, and API)`** — **Size: L.**
   *Waits for: Tickets 1 and 2.*
   Implement `.nsp` JSON rule parsing/writing (supporting both Quark v1 and Navidrome `.nsp` syntax, capped at
   `64 KiB`, case-insensitive name uniqueness across `.m3u8` and `.nsp` in `users/<username>/Playlists/`), the strict
   allowlist SQL compiler (`internal/db/music_smart_playlist.go`) with conditional `music_play_history` `LEFT JOIN`,
   SQL prefix pushdown for non-admin access checks, deterministic seeded `hashtext` / sampled random sort, and 5 s
   query timeout. Mount smart playlist CRUD, paginated evaluation, live preview, and `.m3u8` snapshot routes; update
   `ListPlaylists` to return smart playlist metadata without evaluating SQL (and batch static `.m3u8` DB lookups).
   Include a 100,000-track PostgreSQL benchmark (`go test -bench`) verifying p95 latency and query plans.
   **Difficulty: hard (SQL allowlist compiler safety, non-admin access pushdown, and verified performance at 100,000 tracks).**

6. **`music: Flutter playlist import/export UI, unmatched review sheet, and missing-track relinker`** — **Size: M.**
   *Waits for: Ticket 3 (and extends cleanly once Ticket 4 lands).*
   Add export format sheet (**Standard .m3u8**, **Classic .pls**, **Detailed .xspf**, **Spreadsheet .csv**) in
   `MusicPlaylistHeader` / `MusicPlaylistPage`, **Import** action on `MusicPlaylistList` (device file picker + Files
   picker), the plain-language import preview & unmatched review sheet (candidate picker for `needsReview`, missing
   placeholder toggle, downloadable missing `.csv`, and Apple Music play-count/rating checkboxes), and **Find moved
   songs** banner when a playlist has missing tracks. Stacked with Ticket 3/4 API changes.
   **Difficulty: standard (well-scoped Flutter dialogs, service calls, and widget tests matching existing playlist UI).**

7. **`music: Flutter smart playlist rule builder, paginated view, and track rating/favorite controls`** — **Size: M.**
   *Waits for: Tickets 1 and 5.*
   Add **New smart playlist** in `MusicPlaylistList` (with one-tap starter templates: Favorites, Recently added,
   Forgotten favorites, Never played, Long listens), the plain-language rule builder with live debounced match count,
   a paginated smart playlist detail view (no eager `_pages` loading; bounded Play snapshot + **Save as playlist** +
   **Export**), and compact favorite heart + 1–5 star rating controls in track menus and the audio player. Stacked with
   Ticket 5.
   **Difficulty: standard (plain-language rule builder UI, paginated playlist controller, and star/favorite controls across Music pages).**

8. **`music: Flutter search filter chips, fuzzy-match notice, and user journeys update`** — **Size: S.**
   *Waits for: Ticket 2 (and Ticket 7 for rating/favorite chips).*
   Add tappable filter chips (**Artist**, **Album**, **Genre**, **Year**, **4+ stars**, **Favorites**, **Unplayed**)
   under the Music search bar, display the quiet *"Closest matches"* line when Stage 2 fuzzy hits are returned, and
   add `JN-MU-*` user journeys in `docs/user-journeys/music.md` covering playlist import/export, smart playlists,
   ratings, and upgraded search.
   **Difficulty: standard (search filter chips, controller wiring, widget tests, and user-journey documentation).**

## Open questions for the owner

1. **Smart playlist storage (`.nsp` files on disk vs. a PostgreSQL table):** Confirm storing smart playlist rules as
   portable `.nsp` JSON files in `users/<username>/Playlists/` beside `.m3u8` files (zero new DB table for rules,
   Navidrome-compatible, automatically included in user file backups) rather than a `music_smart_playlists` database
   table.
2. **Per-user ratings & favorites in `music_play_history` (never writing `POPM` file tags):** Confirm storing 1–5 star
   ratings and favorites per user in PostgreSQL — extending `music_play_history` so smart playlist queries need only
   one per-user `LEFT JOIN` — rather than creating a separate `music_track_ratings` table or writing `POPM` tags back
   into shared audio files.
3. **Adding `isrc` and `added_at` to `music_tracks` (`ScannerVersion = 3`):** Confirm indexing `isrc` (ID3 `TSRC` /
   Vorbis `ISRC` / MP4 freeform) and `added_at` on `music_tracks` for exact Spotify/Exportify matching and accurate
   "Recently added" smart playlists, accepting that bumping `ScannerVersion` triggers one incremental tag re-read on
   the next library scan.
4. **Apple Music / iTunes `Library.xml` merge defaults:** Confirm defaulting to **keep the higher play count**
   (idempotent on re-import) and **fill unrated tracks only** (with an opt-in checkbox to overwrite existing Quark
   ratings).
5. **Search result layout in v1:** Confirm keeping the existing flat Songs results list with plain-language filter
   chips (**Artist**, **Album**, **Genre**, **Year**, **4+ stars**, **Favorites**, **Unplayed**) in v1, or say if
   grouped **Artists / Albums / Playlists** rows above **Songs** should be included in Ticket 8 as well.
6. **Ticket breakdown and #2995 boundary:** Confirm Tickets 1–8 in landing order (attached to #2982 or a dedicated
   playlists/search epic), and confirm keeping classical `composer:` / `work:` columns deferred to #2995 while shipping
   catalog-number query normalization immediately in Ticket 2.
