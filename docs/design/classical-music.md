# Classical music data model (composer, work, movement, recording)

<!-- cspell:ignore audiotagutil accessutil musicutil audiobookutil jobutil storageutil searchutil eventbus sqlc tsvector tsquery regconfig ts_rank ts_headline unaccent phraseto_tsquery jsonb_array_elements_text Navidrome Spotifast Picard Mp3tag Kid3 Yate Roon Discogs AcoustID Acoust dhowden TCOM TPE1 TPE2 TPE3 TIT1 TSOC TXXX TMCL TIPL IPLS MVNM MVIN GRP1 UFID APIC REPLAYGAIN ALBUMARTIST COMPOSERSORT MOVEMENTNAME MOVEMENTNUMBER MOVEMENTTOTAL MOVEMENTCOUNT CATALOGNUMBER MUSICBRAINZ WORKID RECORDINGID RELEASEGROUPID CONTENTGROUP shwm soco covr mvhd udta ilst moov chpl trkn INAM IART IPRD IGNR ICRD ITRK IPRT vorbis opus Vorbis Karajan Kleiber Bernstein Berliner Philharmoniker Wiener Grammophon Symphonie Symph Rachmaninoff Mahler Mozart Haydn Vivaldi Handel Liszt Bartok Scarlatti Schubert Schumann Brahms Chopin Debussy Dvorak Tchaikovsky Stravinsky Argerich Maisky Mutter Zauberflöte Allegro Andante moto Scherzo Adagio Clair Lune BWV HWV WoO Hob MBID MBIDs CUEs -->

**Status: Proposed, not yet built** (#2995, part of #2982). The owner delegated the tool choice; this pull request adds
the design document only and changes no app code. The [open questions](#open-questions-for-the-owner) at the end record
what still needs the owner's sign-off before follow-up build tickets are filed.

## The decision in short

A listener who owns classical recordings — symphonies, concertos, string quartets, operas, and solo piano works —
should be able to browse **Beethoven > Symphony No. 5 > Berliner Philharmoniker · Karajan (1963)**, play all four
movements in order with one tap, compare every recording they own of that work side by side, and see every role a
musician plays (composer, conductor, soloist, orchestra) — using **only the tags already inside their files**, with
zero cloud guessing and zero clutter for non-classical libraries.

1. **File tags are the single source of truth — zero cloud lookups, zero silent overrides.** Unlike Roon (which
   overrides embedded tags even when set to "prefer file") and unlike streaming apps that flatten everything into
   Artist and Album, Quark derives its classical model strictly from local file tags read in pure Go under the existing
   `MaxTagBytes` (16 MiB) and decoding limits (#2378, #2380, #2382). Nothing phones home.
2. **Extend `internal/music`'s bounded pure-Go tag readers without forking `github.com/dhowden/tag`.** Keep
   `dhowden/tag` pinned for standard tags, and add small bounded readers in `internal/music/` where `dhowden/tag` has
   verified gaps for classical metadata: multi-value Vorbis comments (where `dhowden/tag` overwrites repeated keys and
   wrongly falls back `Composer()` to `PERFORMER`/`ARTIST`), Apple MP4 classical atoms (`©wrk`, `©mvn`, `©mvi`, `©mvc`,
   `shwm`, `©con`), and ID3v2 `MVNM`, `MVIN`, `IPLS`, and multi-value v2.4 text frames.
3. **Hybrid PostgreSQL-only schema (Option S1): additive classical columns on `music_tracks` plus one derived
   `music_track_credits` table.** Avoid heavy `music_composers` / `music_works` / `music_recordings` entity tables;
   everything remains a derived cache rebuilt by re-scanning files (`ScannerVersion` bumped `2 -> 3`). Partial B-tree
   indexes (`WHERE work_key <> ''`) cost zero index space for non-classical libraries, while `music_track_credits`
   cleanly supports multi-role people (e.g. Leonard Bernstein as both composer and conductor) and multi-soloist
   recordings without ever producing an empty composer page.
4. **Deterministic work and recording grouping, with honest degradation when tags are missing.** Group tracks into a
   **Recording** of a **Work** from explicit `WORK` tags (falling back to `GROUPING` when shared across tracks on the
   same album with the same `COMPOSER`), and match recordings of the same **Work** across albums using
   `MUSICBRAINZ_WORKID` first and conservative normalized `(composer, work_title)` second. Tracks tagged with
   `COMPOSER` but no `WORK` still appear under that composer's page (under **Albums & other tracks**), so a composer
   page never comes back empty. Untracked pop/rock files are untouched.
5. **Plain-language browsing built for clarity, hidden until classical tags exist.** When a library has no `COMPOSER` or
   `WORK` tags, the Music page stays on its five existing tabs. Once classical tags are present, listeners get clear
   **Composers** and **Works** views with plain breadcrumbs (**Beethoven > Symphony No. 5 > this recording**), large
   scannable cards, one-tap **Play whole work** (queueing movements I–IV in order with shuffle off), grouped work
   headers inside `MusicAlbumPage`, and role-grouped credits on `MusicArtistPage`.
6. **Bulk cleanup of messy titles (`"Bach: Suite - Prelude"`) is explicit, local, and previewed.** Instead of guessing
   silently during a scan, add an opt-in **Split classical titles** action in the existing tag editor (`PATCH
   /api/v0/music/tags`), showing a side-by-side preview and writing real embedded tags back to the files after taking a
   `FileVersions` snapshot (#4370).
7. **Defer single-file `.cue` CD rip support to an optional follow-up (Ticket 6).** CUE sheets never split or decode
   audio on the server (#2378); supporting them requires pure-Go `.cue` parsing plus client-side `[startMs, endMs]`
   playback boundaries in `MusicEngine`. Core classical browsing for per-track files should not wait on CUE playback.

## Context: what already exists on `origin/main`

Issue #2995 was written before #2982 landed. Since then, Quark has shipped its PostgreSQL-only music library, bounded
tag reader, tag editor with version snapshots, full-text search, gapless queue, and Music UI. Grounding this design in
what is already on `origin/main` avoids rebuilding solved plumbing and exposes exact constraints.

| Area | What exists on `origin/main` | Where it lives & what matters for classical |
| --- | --- | --- |
| **Database engine & migrations** | Quark runs **exclusively on PostgreSQL** (#4609). Migrations live in `internal/db/migrations/` (currently `032_baseline` through `109_book_edit_covers`), each pair running inside a single PostgreSQL transaction with an advisory lock. sqlc compiles `sql/queries/` into `internal/db/` using `database/sql` (no `lib/pq`). Rolling upgrades (#2970) expect additive migrations. | `internal/db/AGENTS.md`, `sql/queries/AGENTS.md`, `internal/db/migrations/036_music_library.up.sql`, `066_music_search.up.sql`, `081_music_play_history.up.sql` |
| **Indexed music columns today** | `music_tracks` indexes: `title`, `artist`, `album_artist`, `album`, `album_key` (SHA-256 of `lower(album_artist) NUL lower(album) NUL serial NUL folder`), `genre`, `track_no`, `disc_no`, `year`, `duration_ms`, `duration_exact`, `cover_source`, `cover_key`. **Not indexed today:** `composer`, `work`, `movement`, `conductor`, `ensemble`, `soloist`, `grouping`, `catalog_no`, or MusicBrainz IDs. | `internal/db/migrations/036_music_library.up.sql`, `internal/music/library.go:555-628`, `sql/queries/music.sql` |
| **Music indexes & full-text search** | B-tree indexes on `(album_key)`, `(LOWER(album_artist))`, `(LOWER(genre))`, unique `(serial, rel_path)`. Full-text search uses PostgreSQL text search config `music_search` (`unaccent` + `simple`, no stemming so proper names match cleanly) and an expression GIN index `idx_music_tracks_search_vector` over `title` (A), `artist`/`album_artist` (B), `album` (C), `genre` (D). Supports `column:value` filters (`title:`, `artist:`, `album_artist:`, `album:`, `genre:`). | `internal/db/migrations/066_music_search.up.sql`, `internal/db/music_search.go:64-86` |
| **Tag reading (`internal/music`)** | Pure-Go bounded reader (`MaxTagBytes = 16 MiB`, `maxTextBytes = 1024`, `maxBoxes = 4096`) supporting MP3 (ID3v1/v2.2–2.4), FLAC, Ogg Vorbis/Opus, MP4/M4A, WAV (RIFF INFO + `id3 `), and WMA (ASF). Wraps `github.com/dhowden/tag` (`v0.0.0-20240417053706-3d75831295e8`) behind pre-checks (`checkVorbisComment`, `checkMP4Tags`, `id3v2Len`) and `recover()`. `gain.go` already extracts extra tags (`REPLAYGAIN_*`, `R128_*`) from `m.Raw()` (`TXXX` + Vorbis + MP4 `----`). `chapters.go` already reads raw ID3 `CHAP` and MP4 `chpl`/QuickTime chapters directly from `io.ReaderAt`. | `internal/music/tags.go`, `internal/music/tags_formats.go`, `internal/music/gain.go`, `internal/music/chapters.go` |
| **Tag writing & version snapshots** | `GET /music/tags` and `PATCH /music/tags` already edit embedded tags (`title`, `artist`, `albumArtist`, `album`, `genre`, `trackNo`, `discNo`, `year`) on up to 500 tracks at once (or an entire `albumKey`) across MP3, FLAC, Ogg, Opus, M4A, and M4B. Preserves all unedited frames/atoms/comments verbatim, snapshots internal-drive files via `FileVersions.BeforeSave` before writing, rewrites atomically via VFS, reindexes synchronously, and emits `music_library_changed`. | `internal/music/tags_edit.go`, `internal/music/tags_write.go`, `internal/music/tags_write_formats.go`, `internal/music/routes.go:262-284` |
| **Incremental scan & access control** | `DeviceScan` skips files whose `(size, mtime, ScannerVersion)` match (`ScannerVersion = 2` today). `MovePath` updates `rel_path` and recomputes `album_key` in one transaction without opening files. Admin browse queries run SQL `GROUP BY` aggregates; non-admin requests stream `ListMusicTracksAfter` in 500-row batches, enforce `accessutil.Check(..., Read)`, and aggregate in Go so private folders never leak counts or names. | `internal/music/library.go:30`, `internal/music/library.go:984-1260` |
| **Flutter Music UI & gapless playback** | Five top-level tabs (`MusicTab`: `songs`, `albums`, `artists`, `genres`, `playlists` at `/music/<tab>`) plus `/music/albums/:albumKey`, `/music/artists/:name`, and `/music/playlists/:name`. `PlayQueueController` holds context queue + shuffle + repeat; `MusicEngine.setNext` (#4804) provides gapless transitions on native (libmpv) and buffered handoff on web. | `lib/router.dart:178-213,786`, `lib/pages/music_page.dart`, `lib/pages/music_album_page.dart`, `lib/pages/music_artist_page.dart`, `lib/controllers/music_controller.dart`, `lib/controllers/play_queue_controller.dart`, `packages/quark_widgets/lib/src/music/` |

### Critical `github.com/dhowden/tag` pitfalls verified in this spike

Inspecting the pinned `github.com/dhowden/tag` (`v0.0.0-20240417053706-3d75831295e8`) source revealed four concrete
behaviors that would break classical indexing if overlooked:

1. **`metadataVorbis.Composer()` fabricates composers for pop/rock files.** In `dhowden/tag`'s `vorbis.go:193-204`,
   `Composer()` returns `COMPOSER`, then falls back to `PERFORMER`, and then falls back to `ARTIST`. Calling
   `m.Composer()` on a FLAC or Opus pop album with no `COMPOSER` tag would silently index every band as a classical
   composer. Quark must read explicit `COMPOSER` tags only — never `m.Composer()` on Vorbis.
2. **Vorbis comments drop repeated keys.** `metadataVorbis` stores comments in a single `map[string]string`, so repeated
   comments (`PERFORMER=Anne-Sophie Mutter (violin)`, `PERFORMER=Berliner Philharmoniker (orchestra)`, multiple
   `COMPOSER` or `SOLOIST` tags) overwrite each other (last wins). Because Quark's `checkVorbisComment`
   (`internal/music/tags.go:578`) already walks every length-checked Vorbis comment entry, collecting multi-value
   comments directly during that bounded walk costs ~40 lines of pure Go and avoids forking `dhowden/tag`.
3. **MP4 skips Apple's classical atoms.** `dhowden/tag`'s `mp4.go:26-46` allowlists 19 atoms (`©alb`, `©art`, `aART`,
   `©wrt`, `©grp`, etc.) and seeks past everything else — silently dropping Apple's classical atoms `©wrk` (Work),
   `©mvn` (Movement Name), `©mvi` (Movement Number), `©mvc` (Movement Count), `shwm` (Show Work & Movement), and
   `©con` (Conductor). Because Quark's `checkMP4Tags` (`internal/music/tags_formats.go:353`) already walks
   `moov/udta/meta/ilst`, extracting those six atoms directly in `internal/music/` is ~80 lines of bounded pure Go and
   requires zero new dependencies.
4. **ID3v2 multi-value frames and non-`T*` classical frames.** In `dhowden/tag`'s `id3v2.go:346-402`:
   - `MVNM` (Movement Name), `MVIN` (Movement Number/Total), and `IPLS` (ID3v2.3 Involved People List) do not start
     with `'T'`, so `m.Raw()` returns their raw `[]byte` (leading text-encoding byte + payload) rather than decoded
     strings.
   - `readTFrame` (`id3v2frames.go:313`) joins NUL-separated ID3v2.4 multi-value strings with `""`
     (`"Bach\x00Vivaldi"` becomes `"BachVivaldi"`!), breaking multi-composer `TCOM`, multi-conductor `TPE3`, and
     role-pair `TMCL` / `TIPL` frames (`"violin\x00Hilary Hahn\x00orchestra\x00LSO"`).
   - Parsing `TCOM`, `TPE3`, `TMCL`, `TIPL`, `IPLS`, `MVNM`, and `MVIN` from the already-bounded ID3v2 frame slice in
     `internal/music/` preserves NUL-separated values cleanly without forking `dhowden/tag` (`AGENTS.md` forbids
     forking upstream dependencies without owner approval).

## Decision 1: how audio tags carry classical metadata

Classical music taggers in the wild — MusicBrainz Picard, Apple Music / iTunes, Mp3tag, Kid3, Yate, beets, foobar2000,
and MinimServer — do not agree on one container or one tag name. Quark should read every widely used convention with a
clear, deterministic precedence order and zero ambiguity.

### Cross-format tag mapping table

| Classical concept | ID3v2 (MP3, WAV `id3 `) | Vorbis Comments (FLAC, Ogg, Opus) | MP4 / M4A (`ilst` atoms) | WMA (ASF Extended) | Notes & precedence |
| --- | --- | --- | --- | --- | --- |
| **Composer** *(multi-value)* | `TCOM` (v2.3/2.4), `TCM` (v2.2) | `COMPOSER` *(repeated keys)* | `©wrt` | `WM/Composer` | Split ID3v2.4 NUL-separated values; also split `; ` or ` / ` when unambiguously multi-value (never split `,` since `"Beethoven, Ludwig van"` uses a comma). |
| **Composer sort** | `TSOC` (v2.3/2.4), `TXXX:COMPOSERSORT` | `COMPOSERSORT` | `soco` | `WM/ComposerSortOrder` | Used for A–Z composer sorting (e.g. `"Beethoven, Ludwig van"`). |
| **Work** *(primary)* | `TXXX:WORK`, then `TIT1` (see Grouping rule below) | `WORK` | `©wrk`, then `----:com.apple.iTunes:WORK` | `WM/ContentGroupDescription` *(see Grouping)* | Explicit `WORK` / `©wrk` always wins over grouping tags. |
| **Grouping** *(fallback)* | `GRP1` (iTunes), `TIT1` (Content Group Description) | `GROUPING`, `CONTENTGROUP` | `©grp` | `WM/ContentGroupDescription` | Used as Work **only** when `WORK` is empty and the same grouping value spans >= 2 tracks on an album with `COMPOSER` set (or when `MOVEMENTNAME` / `MOVEMENTNUMBER` is also set). |
| **Movement name** | `MVNM` (iTunes/Picard), `TXXX:MOVEMENTNAME`, `TXXX:MOVEMENT` *(if non-numeric)* | `MOVEMENTNAME`, `MOVEMENT` *(if non-numeric)* | `©mvn`, `----:com.apple.iTunes:MOVEMENTNAME` | `WM/MovementName` | **Picard Vorbis quirk:** Picard writes movement *number* in `MOVEMENT` and name in `MOVEMENTNAME`; Mp3tag/foobar2000 sometimes write movement *name* in `MOVEMENT`. Inspect value: pure integer or `N/M` goes to Movement Number; otherwise Movement Name. |
| **Movement number & total** | `MVIN` (`"2/4"` or `"2"`), `TXXX:MOVEMENTNUMBER`, `TXXX:MOVEMENTTOTAL` | `MOVEMENTNUMBER` (or numeric `MOVEMENT`), `MOVEMENTTOTAL` / `MOVEMENTCOUNT` | `©mvi` (uint16), `©mvc` (uint16), `----:com.apple.iTunes:MOVEMENTNUMBER` | `WM/MovementNumber` | Clamped to `1..999` (0 when absent). `MVIN` `"2/4"` parses to `movementNo=2`, `movementTotal=4`. Also inspect `shwm` (`1` = Apple "Use Work and Movement") as a positive signal that `©wrk`/`©mvn` are intentional. |
| **Conductor** *(multi-value)* | `TPE3`, `TXXX:CONDUCTOR`, `TIPL`/`IPLS` (`conductor` pair) | `CONDUCTOR`, `PERFORMER` with `(conductor)` role | `----:com.apple.iTunes:CONDUCTOR`, `©con` | `WM/Conductor` | Deduped case-insensitively per track. |
| **Ensemble / Orchestra** *(multi-value)* | `TXXX:ENSEMBLE`, `TXXX:ORCHESTRA`, `TMCL`/`TIPL`/`IPLS` (`orchestra`/`ensemble`/`choir`/`quartet` pairs) | `ENSEMBLE`, `ORCHESTRA`, `PERFORMER` with `(orchestra)`/`(ensemble)`/`(choir)`/`(chorus)` role | `----:com.apple.iTunes:ENSEMBLE`, `----:com.apple.iTunes:ORCHESTRA` | `WM/Ensemble` | Do **not** blindly copy `TPE2` / `ALBUMARTIST` into `ensemble` — on solo piano or mixed recital albums `ALBUMARTIST` is the pianist or `"Various Artists"`. |
| **Soloist / Performer** *(multi-value)* | `TXXX:SOLOIST`, `TMCL` (`instrument` -> `person` pairs), `TIPL`/`IPLS` (non-conductor/producer performer pairs) | `SOLOIST`, `PERFORMER` (`"Name (instrument)"`, repeated keys) | `----:com.apple.iTunes:SOLOIST`, `----:com.apple.iTunes:PERFORMER` | `WM/Performer` | Preserves optional instrument label (e.g., `name="Martha Argerich"`, `instrument="piano"`). |
| **MusicBrainz Work ID** | `TXXX:MusicBrainz Work Id`, `TXXX:MUSICBRAINZ_WORKID` | `MUSICBRAINZ_WORKID` | `----:com.apple.iTunes:MusicBrainz Work Id` | `MusicBrainz/Work Id` | Validated as canonical 36-char lowercase UUID (`xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx`); malformed values are ignored, never errors. |
| **MusicBrainz Recording ID** *(optional anchor)* | `UFID` with owner `http://musicbrainz.org`, `TXXX:MusicBrainz Recording Id` | `MUSICBRAINZ_RECORDINGID` | `----:com.apple.iTunes:MusicBrainz Recording Id` | `MusicBrainz/Track Id` | Useful for distinguishing two recordings of the same work when present; never required. |
| **Catalog number** | `TXXX:CATALOGNUMBER` *(note: Picard puts label catalog here; classical opus/BWV is usually inside `WORK`)* | `OPUS`, `CATALOG` *(if work-scoped)*, or parsed from `WORK` | `----:com.apple.iTunes:OPUS` or parsed from `©wrk` | — | See Catalog Number rule below: extract work-catalog tokens (`BWV`, `K.`, `KV`, `Op.`, `D.`, `Hob.`, `RV`, `HWV`, `S.`, `WoO`, `Sz.`, `L.`) from `WORK` / `TITLE` into a searchable `catalog_no` field without confusing record-label catalog numbers (like `"DG 447 400-2"`). |

### Subtle tag edge cases handled explicitly

- **`TIT1` vs `GRP1` vs `WORK` (the Apple/Picard grouping split):**
  - Before iTunes 12.5, Apple Music stored classical Work in `TIT1` (ID3) and `©grp` (MP4). Today, Apple writes Work to
    `TIT1` (ID3) / `©wrk` (MP4) and Grouping to `GRP1` (ID3) / `©grp` (MP4), while Picard writes Work to `TXXX:WORK`
    (ID3) / `WORK` (Vorbis) / `©wrk` (MP4) and uses `TIT1` / `GROUPING` / `©grp` for arbitrary user groupings (like
    `"Late Night"` or `"Vinyl Rip"`).
  - **Rule:**
    1. If explicit `WORK` (`TXXX:WORK`, Vorbis `WORK`, MP4 `©wrk`, or `----:WORK`) is non-empty → `work_title = WORK`,
       `work_source = 'work'`.
    2. Else if `TIT1` / `©grp` / `GROUPING` is non-empty **and** either (a) `MOVEMENTNAME` or `MOVEMENTNUMBER` is set
       on the track, **or** (b) `COMPOSER` is set and >= 2 tracks in the same album share that exact grouping value →
       `work_title = grouping`, `work_source = 'grouping'`.
    3. Otherwise → `work_title = ''` (treat the grouping tag as non-work metadata so a pop album tagged `GROUPING =
       "Road Trip"` never creates a bogus classical work).
- **Multi-value parsing and delimiters:**
  - Native multi-value containers (repeated Vorbis comments, ID3v2.4 NUL-separated frames, multiple MP4 `data` sub-atoms)
    always split cleanly without guessing.
  - Single-string tags (ID3v2.3 `TCOM` or `TPE3`) split on `;` or ` / ` (spaced slash, so `"AC/DC"` is safe), trim
    whitespace, and never split on `,` (so `"Bach, Johann Sebastian"` stays one person).
  - Cap extracted credits at **32 entries per track** (and `maxTextBytes = 1024` per string) so a hostile file cannot
    balloon `music_track_credits`.
- **Work catalog numbers (`BWV`, `K.`, `Op.`, `D.`, `Hob.`, `RV`, `HWV`, `S.`, `WoO`, `Sz.`, `L.`):**
  - Record-label catalog numbers (e.g. `CATALOGNUMBER = "419 745-2"`) identify a CD pressing, **not** a composition.
    Work catalog numbers identify the composition (*BWV 1007*, *K. 550* / *KV 550*, *Op. 67*, *Op. 27 No. 2*, *D. 960*,
    *Hob. XVI:52*, *RV 269*, *HWV 56*, *S. 178*, *WoO 59*).
  - During indexing, Quark runs a small, pure-Go, zero-backtracking regex over `work_title` (and `title` when
    `composer` is set and `work_title` is empty) to extract normalized work catalog tokens into `catalog_no` (e.g.
    `"Op. 67"`, `"BWV 1007"`, `"K. 550"`). This lets a listener search `bwv 1007` or `op 67` and find every recording
    even when one album writes `"Op.67"` and another writes `"op. 67"`. The display `work_title` stays exactly what the
    file tags say.

## Decision 2: mapping tags to Composer, Work, Movement, and Recording

### The four entities — and how they relate to `Track` and `Album`

Classical music does not replace `Album` and `Track`; it adds a parallel, file-derived hierarchy beside them:

```text
Composer (person with role='composer')
  └── Work (one composition, matched across albums)
        └── Recording (one performance of that work, typically on one album)
              └── Movement 1..N (each backed by a Track file in music_tracks)
```

Meanwhile, an **Album** (a CD rip or digital release) often holds **several Works** (for example, one Deutsche
Grammophon CD containing Beethoven's *Symphony No. 5* on tracks 1–4 and *Symphony No. 7* on tracks 5–8), and a **Person**
can hold **several roles** across the library (for example, *Leonard Bernstein* as `composer` on *West Side Story* and
as `conductor` on *Mahler: Symphony No. 5*).

### Canonical keys and grouping several files into one Work and one Recording

Every grouping key is a deterministic, case-insensitive, accent-folded hash computed in Go during indexing (the exact
same pattern as `albumKey` in `internal/music/library.go:555`):

1. **Person identity (`name_lower`):**
   - Normalized by Unicode NFC, trimmed whitespace, and `LOWER(name)` (keeping display casing from the lowest `track_id`
     row, matching `ListMusicArtists` in `sql/queries/music.sql:157`).
   - **Canonical name form (`"Beethoven, Ludwig van"` vs `"Ludwig van Beethoven"`):** If one file tags `COMPOSER =
     "Beethoven, Ludwig van"` and another tags `"Ludwig van Beethoven"`, should Quark merge them? Recommend **keeping
     file tags literal by default** (no silent rewriting of names), while using `COMPOSERSORT` solely for sort order —
     and letting the optional bulk tag cleanup tool (Ticket 5) normalize `"Last, First"` into `"First Last"` +
     `COMPOSERSORT` with the user's approval. This preserves the "file tags are source of truth" promise.
2. **Work identity (`work_key` — groups all recordings of the same piece across the whole library):**
   - Computed **only** when `work_title != ''` (from explicit `WORK` or confirmed `GROUPING`).
   - **Rule W1 (MusicBrainz Work ID present):**
     `work_key = "mb:" || mb_work_id`
     Two recordings tagged with the same `MUSICBRAINZ_WORKID` merge onto the same Work page even if one album spells
     the title in German (*"Symphonie Nr. 5 c-Moll, op. 67"*) and another in English (*"Symphony No. 5 in C minor,
     Op. 67"*).
   - **Rule W2 (No MusicBrainz Work ID):**
     `work_key = "nm:" || hex(sha256(primary_composer_norm NUL work_title_norm)[:16])`
     where `work_title_norm` lowercases, folds accents, collapses whitespace, normalizes `op.`/`no.` punctuation spacing
     (`"Op.67"` and `"Op. 67"` both normalize to `"op 67"`), and strips leading composer prefixes if the user repeated
     the composer name inside `WORK` (e.g. `"Beethoven: Symphony No. 5"` when `composer = "Beethoven"`).
     - *Conservative by design:* Never collapse distinct titles just because they share a catalog prefix or number
       (*"Piano Sonata No. 1"* and *"Violin Sonata No. 1"* stay completely separate).
   - **Single-track works:** A standalone work like Barber's *Adagio for Strings* with `WORK = "Adagio for Strings, Op.
     11"` gets a `work_key` just like a four-movement symphony, so multiple recordings of *Adagio for Strings* still
     appear together on its Work page — while the UI omits movement numbers when a recording has only 1 track and no
     `movement_name`.
3. **Recording identity (`recording_key` — groups the movement files of one performance together):**
   - Given tracks with a non-empty `work_key`, how do several files (e.g. `01 Allegro.flac`, `02 Andante.flac`,
     `03 Scherzo.flac`, `04 Finale.flac`) group into **one Recording**?
   - **Base rule:**
     `recording_key = hex(sha256(album_scope NUL work_key NUL performer_sig)[:16])`
     where:
     - `album_scope` is normally `album_key` (`serial + folder + album_artist + album`).
     - **Multi-disc folder edge case (`CD1/` and `CD2/`):** Many ripped operas and box sets store Disc 1 in
       `Opera/CD1/` and Disc 2 in `Opera/CD2/` with `disc_no = 1` and `disc_no = 2` and identical `album` +
       `album_artist` tags. Because `album_key` embeds `folderOf(relPath)` (`library.go:555`), using raw `album_key`
       would split *Die Zauberflöte* into two recordings (Act I and Act II)! To prevent that, when `disc_no > 0` and
       the track's immediate parent folder matches a standard disc folder name (`CD1`, `CD 2`, `Disc 1`, `Disk 2`),
       `album_scope` uses `parentOf(folderOf(relPath))` alongside `serial`, `lower(album_artist)`, and `lower(album)` so
       all discs of one opera stay in **one Recording**, ordered by `disc_no, movement_no, track_no`!
     - `performer_sig` is empty in the normal case where all tracks of that work on that album share the same
       conductor/ensemble (or have none). If a compilation album contains **two different performances of the same work**
       (e.g. Karajan's and Bernstein's recordings of the same overture on one sampler CD), differing
       `(conductor, ensemble, soloist)` tags produce a different `performer_sig` and keep the two recordings apart.
   - **Movement ordering inside a Recording:**
     `ORDER BY COALESCE(disc_no, 0), COALESCE(movement_no, 0), COALESCE(track_no, 0), LOWER(rel_path), id`
     Wait: if a multi-disc work numbers movements continuously across discs (`1..24`) and sets `disc_no = 1, 2`,
     `disc_no` then `movement_no` then `track_no` orders Act I then Act II cleanly. On a single disc, `disc_no` is
     equal, so `movement_no` (when tagged) wins, falling back seamlessly to `track_no` when `movement_no` is untagged.
4. **Multi-role people (#2995 Q2 & Q3):**
   - Every track emits credit rows into `music_track_credits` with an explicit `role`:
     - `composer` (from `COMPOSER` / `TCOM` / `©wrt`)
     - `conductor` (from `CONDUCTOR` / `TPE3` / `TIPL` conductor)
     - `ensemble` (from `ENSEMBLE` / `ORCHESTRA` / `PERFORMER` orchestra/choir/quartet)
     - `soloist` (from `SOLOIST` / `TMCL` / `PERFORMER` with instrument)
     - `performer` (general `PERFORMER` / `ARTIST` fallback when no narrower role applies)
   - Because roles live on the credit link rather than on a single "person type" enum, **Leonard Bernstein** naturally
     appears in **Composers** (for *West Side Story* and *Symphony No. 2*) **and** in **Artists / Performers** (for
     his New York Philharmonic recordings of Mahler and Beethoven). Opening Leonard Bernstein's person page shows
     labeled sections: **Works composed**, **Conducted**, and **Performed** — answering #2995 Q2 and Q3 directly.

### Comparing data model options (Schema Decision)

| Option | Schema shape | Trade-offs |
| --- | --- | --- |
| **Option S1: Additive columns on `music_tracks` + one derived `music_track_credits` table** *(recommended)* | Add scalar classical/grouping columns (`composer`, `composer_sort`, `work_title`, `work_key`, `work_source`, `mb_work_id`, `catalog_no`, `movement_name`, `movement_no`, `movement_total`, `recording_key`, `conductor`, `ensemble`, `soloist`) to `music_tracks` with partial B-tree indexes, plus one child table `music_track_credits (track_id ON DELETE CASCADE, role, name, sort_name, instrument, position)`. | **For:** Stays 100% a derived cache rebuilt on rescan — zero orphan-entity GC on delete/move/unmount; mirrors `album_key` and `ListMusicAlbums`'s exact SQL-for-admin / stream-for-non-admin access model; partial indexes (`WHERE work_key <> ''`) add **0 index bytes** for non-classical libraries; handles multi-composer, multi-soloist, and multi-role people cleanly via `music_track_credits`. **Against:** Work and recording pages aggregate over `music_tracks` (`GROUP BY work_key` / `recording_key`) rather than reading a pre-materialized `music_works` row — trivial at personal library sizes (< 5 ms for 50k tracks with partial B-tree indexes). |
| **Option S2: Full normalized entity tables (`music_people`, `music_works`, `music_recordings`, `music_recording_tracks`)** | Four+ new tables with foreign keys, canonical person IDs, and recording rows maintained by the indexer. | **For:** Textbook relational normalization; easy place to hang user-edited composer bios or manual recording notes later. **Against:** Violates Quark's "cache, not a record" rule from `docs/architecture/music-library.md`; every `DeletePath`, `MovePath`, `DropDevice`, and `UpsertMusicTrack` must run multi-table garbage collection for orphaned works/recordings/people; non-admin `accessutil.Access` filtering STILL has to check readable tracks on every browse query (you cannot trust stored counts on `music_works` without leaking private folders across household accounts!). Much higher migration, query, and bug surface for no query-time win. |
| **Option S3: Flat text columns on `music_tracks` only (no credits table)** | Add `composer`, `work`, `movement`, `conductor`, `ensemble`, `soloist` `TEXT` columns to `music_tracks` with no child table. | **For:** Simplest single-table migration. **Against:** Breaks immediately on multi-soloist concertos (`"Anne-Sophie Mutter; Yo-Yo Ma"` becomes one unsearchable artist), multi-composer works, and multi-role person views (`LOWER(conductor) = $1 OR LOWER(composer) = $1 OR LOWER(soloist) = $1` defeats clean index scans and still fails on semicolon-joined values). |

**Recommendation: Option S1.** It solves every classical browsing requirement — multi-value tags, multi-role people,
cross-album work comparison, fast indexed queries, and strict per-user access isolation — while keeping the database
layer small, idiomatic, and completely rebuilt from files on any full rescan.

## Decision 3: browsing UX in plain words (built for older listeners)

Classical metadata fails in most apps because it exposes librarian jargon or buries the music under cramped tables.
Quark's UX follows four plain rules: **zero jargon**, **zero clutter for non-classical libraries**, **clear breadcrumbs
(`Beethoven > Symphony No. 5 > this recording`)**, and **one tap to play a whole work in order**.

### 1. Progressive disclosure: zero impact on non-classical libraries

- `GET /api/v0/music/status` adds a small boolean `hasClassical` (true when the caller can read at least one track with
  a `composer` credit or non-empty `work_key`).
- **When `hasClassical == false`:** The Music page shows its exact five existing tabs (**Songs**, **Albums**,
  **Artists**, **Genres**, **Playlists**). People with pop, jazz, or podcast libraries see zero extra tabs.
- **When `hasClassical == true`:** Two new tabs — **Composers** and **Works** — appear in the Music tab bar (using a
  scrollable tab strip on compact phone screens so 7 tabs never squeeze or truncate text; keeping 48 dp touch targets
  throughout).
- Deep-link URLs follow `lib/router.dart`'s existing conventions:
  - `/music/composers` and `/music/composers/:name`
  - `/music/works` and `/music/works/:workKey`
  - `/music/people/:name` (or enhanced `/music/artists/:name` showing all roles for that person)

### 2. The core journey: `"Beethoven > Symphony No. 5 > this recording"`

Walk through how an older listener finds and plays Karajan's 1963 recording of Beethoven's Fifth:

1. **Composers tab (`/music/composers`):**
   - Clean, generous A–Z list with readable names and plain counts — no MBIDs, no raw tag names:
     ```text
     Johann Sebastian Bach              14 works · 48 tracks
     Ludwig van Beethoven                9 works · 36 tracks
     Wolfgang Amadeus Mozart            12 works · 41 tracks
     ```
   - Sorted by `composer_sort` when tagged (e.g. `"Beethoven, Ludwig van"` sorts under **B**), while always displaying
     the natural readable name `"Ludwig van Beethoven"`. (See Open Question 3 for fallback sort when `COMPOSERSORT` is
     missing.)
2. **Composer page (`/music/composers/Ludwig%20van%20Beethoven`):**
   - Header: **Ludwig van Beethoven** with a clear **Back to Composers** button.
   - Section 1 — **Works** (when the composer has >= 1 grouped work):
     ```text
     Symphony No. 5 in C minor, Op. 67              3 recordings
     Piano Sonata No. 14 in C-sharp minor, Op. 27   2 recordings
     Violin Concerto in D major, Op. 61             1 recording
     ```
   - Section 2 — **Albums & other tracks** (always shown for any Beethoven tracks that lack a `WORK` tag — and if
     *none* of Beethoven's tracks carry `WORK` tags yet, this section appears immediately at the top!). **Result: a
     composer page can never come back empty**, directly fixing the Navidrome bug called out in #2995.
3. **Work page (`/music/works/:workKey`):**
   - Clear breadcrumb at the top: **Composers > Ludwig van Beethoven > Symphony No. 5 in C minor, Op. 67**.
   - Lists every **Recording** the listener owns of this work as distinct, high-contrast cards so comparing recordings
     takes a glance:
     ```text
     ┌───────────────────────────────────────────────────────────────────┐
     │ [Cover]  Berliner Philharmoniker · Herbert von Karajan            │
     │          1963 · 4 movements · 33 min · From "Beethoven: Symph. 5" │
     │                                             [ ▶ Play whole work ] │
     │  1. I. Allegro con brio                                    7:21   │
     │  2. II. Andante con moto                                   9:48   │
     │  3. III. Scherzo. Allegro                                  5:12   │
     │  4. IV. Allegro                                           10:52   │
     └───────────────────────────────────────────────────────────────────┘

     ┌───────────────────────────────────────────────────────────────────┐
     │ [Cover]  Wiener Philharmoniker · Carlos Kleiber                   │
     │          1975 · 4 movements · 33 min · From "Symphonies 5 & 7"    │
     │                                             [ ▶ Play whole work ] │
     │  1. I. Allegro con brio                                    7:22   │
     │  2. II. Andante con moto                                   9:58   │
     │  3. III. Scherzo. Allegro                                  5:15   │
     │  4. IV. Allegro                                           10:49   │
     └───────────────────────────────────────────────────────────────────┘
     ```
   - **What a recording card displays when performer tags vary:**
     - Primary line joins available performer roles in plain English: `Soloist · Ensemble · Conductor` (e.g. *"Anne-Sophie
       Mutter · Berliner Philharmoniker · Herbert von Karajan"*).
     - When `conductor`, `ensemble`, and `soloist` are all blank, it falls back cleanly to `albumArtist` (or `album` if
       even `albumArtist` is blank) — never showing blank bullets or `"Unknown Conductor"`.
     - Recordings with > 8 movements (such as a 32-track opera) show the first few movements with a clear **"Show all
       32 movements"** expand toggle so the page stays easy to scroll.
4. **Playing a recording (`Play whole work` or tapping movement 1):**
   - Queues **only the movements of that recording** in movement order (`PlayQueueController.playFrom(recordingTracks,
     firstTrack)`), turning **shuffle off** for that work launch so movements play I → II → III → IV seamlessly through
     `MusicEngine.setNext` (#4804).
   - Tapping movement 3 starts at movement 3 and queues movement 4 after it.
   - **Now Playing bar & AudioPlayerPage:** When a track has `work_title`, show the movement name (or title) on the
     primary line and `Composer · Work · Performer` on the secondary line so the listener never sees a truncated
     60-character filename.
5. **Inside `MusicAlbumPage` (`/music/albums/:albumKey`):**
   - When an album contains grouped works, render each work under a quiet section header (**Symphony No. 5 in C minor,
     Op. 67** · *Ludwig van Beethoven* · **Play work**) with its movements listed underneath using their clean movement
     names (*I. Allegro con brio*) instead of repeating `"Beethoven: Symphony No. 5 in C minor, Op. 67 - ..."` on every
     line. Tracks without a `work_key` render identically to today.
6. **Multi-role Performer / Artist page (`/music/artists/:name`):**
   - If the person appears only as a standard `albumArtist` (pop/rock), `MusicArtistPage` renders **Albums** and
     **Songs** exactly as it does today.
   - If the person also holds classical roles (`composer`, `conductor`, `ensemble`, `soloist`), the page adds clean,
     plain-language tabs or sections: **Works composed**, **Recordings** (with a quiet role label like *Conductor* or
     *Piano* beside each recording), and **Albums** — delivering #2995 Q2 and Q3 without duplicating pages.

## Decision 4: what happens when tags are missing (no cloud guessing) & bulk title cleanup

### Strict local-first degradation matrix

Quark **never** queries MusicBrainz, Discogs, AllMusic, Apple, or any acoustic fingerprinting service by default. When
tags are incomplete — which is common for older CD rips — every level degrades predictably without hiding files:

| What is in the file's tags | What Quark indexes & shows | What Quark refuses to do |
| --- | --- | --- |
| **Full classical tags** (`COMPOSER`, `WORK`, `MOVEMENTNAME`/`MOVEMENTNUMBER`, `CONDUCTOR`/`ENSEMBLE`/`SOLOIST`, optional `MUSICBRAINZ_WORKID`) | Full **Composer > Work > Recording > Movement** hierarchy, grouped work headers on albums, multi-role performer pages, rich search. | Never overrides embedded tags with outside data. |
| **`COMPOSER` tagged, no `WORK` / `MOVEMENT`** | Track appears under **Composers > `<Composer>` > Albums & other tracks** (and in Albums, Artists, Songs, Search). | Never drops the composer or shows an empty composer page; never invents fake works from album titles. |
| **`WORK` (or shared `GROUPING`) tagged, no `COMPOSER`** | Movements still group under a work header on `MusicAlbumPage` and appear in **Works** (labeled with album artist or *"Composer not tagged"*). | Never copies `ARTIST` or `CONDUCTOR` into `COMPOSER` (explicitly avoiding `dhowden/tag`'s `metadataVorbis.Composer()` bug!). |
| **`COMPOSER` + `WORK` tagged, no `MOVEMENTNAME` / `MOVEMENTNUMBER`** | Groups into Work & Recording normally; displays each track's `title` (trimming an exact leading `work_title + separator` only in the display label if desired, never mutating the tag) ordered by `disc_no, track_no`. | Never fabricates movement numbers that aren't tagged. |
| **Badly formatted titles only** (e.g. `TITLE = "Bach: Cello Suite No. 1 - I. Prelude"`, `COMPOSER = ""`, `WORK = ""`) | Stays cleanly in Songs, Albums, Artists, Genres (and searchable as text) — **zero silent guessing at scan time**. User can fix the whole album in seconds with the previewed **Split classical titles** tool below. | Never silently splits titles during scan (prevents false splits on pop songs like `"Shine On You Crazy Diamond (Pts. 1-5)"`). |
| **Unreadable / oversized tags (`> 16 MiB`)** | Existing `indexFile` behavior holds: row is still written titled from the filename (`TagsUnreadable = true`), all classical fields empty, playable from Songs/Albums. | Never crashes the server or exhausts memory. |

### Fixing common bad titles in bulk (#2995 Q5): explicit, previewed tag write-back

Issue #2995 asks how to fix common bad titles like `"Bach: Suite - Prelude"` in bulk. Because Quark already shipped
safe embedded tag editing (`PATCH /api/v0/music/tags` in `internal/music/tags_edit.go`, backed by `FileVersions`
snapshots and atomic VFS writes for MP3, FLAC, Ogg, Opus, and M4A), the cleanest, safest solution is **an explicit,
local-only bulk helper inside the tag editor — never silent database-only overrides**:

1. **Entry point:** On `MusicAlbumPage` (or a multi-track selection in Songs), **Edit album info** gains an optional
   **Split classical titles…** action (available when the caller has write permission and the files are editable formats).
2. **Deterministic local parser (pure Go or Dart, zero network, zero AI):** Recognizes the three most common messy
   ripping patterns across an album's tracks:
   - Pattern A — `Composer: Work - Movement` (e.g. `"Bach: Cello Suite No. 1 in G major, BWV 1007 - I. Prelude"` →
     `Composer: Bach`, `Work: Cello Suite No. 1 in G major, BWV 1007`, `Movement: 1 · Prelude`).
   - Pattern B — `Work: Movement` or `Work - Movement` (when `COMPOSER` is already tagged or chosen once at the top of
     the dialog — detects the longest common work prefix shared by >= 2 consecutive tracks on the album!).
   - Pattern C — Roman or Arabic movement prefixes (`"I. Allegro"`, `"II - Andante"`, `"3. Scherzo"` → sets
     `MovementNo = 1, 2, 3` and `MovementName = "Allegro"`, `"Andante"`, `"Scherzo"`).
3. **Mandatory side-by-side preview:** Shows a table of every track's **Before** (`Title`) and **Proposed tags**
   (`Composer`, `Work`, `Movement #`, `Movement name`), with every field editable and a checkbox per track so the user
   has 100% control before tapping **Save to files**.
4. **Safe, reversible write-back:** Calls `PATCH /api/v0/music/tags` (extended in Ticket 5 with classical fields), which
   pre-flights every file, snapshots internal-drive files into `FileVersions`, rewrites the standard embedded tags
   (`COMPOSER`, `WORK`, `MOVEMENTNAME`, `MOVEMENTNUMBER`, `CONDUCTOR`, `ENSEMBLE`, `SOLOIST`) while preserving cover
   art, ReplayGain, lyrics, and unknown frames, reindexes immediately, and broadcasts `music_library_changed`. Because
   the fix lives in the files, it survives full re-scans and transfers to any other player.

## Decision 5: CUE sheet support for single-file CD rips (#2995 Q6)

Classical CD collectors frequently rip discs with Exact Audio Copy (EAC) or XLD into a single lossless file
(`Beethoven_Symphony5.flac` or `.wav`) paired with a text `.cue` sheet naming each track/movement's `TITLE`,
`PERFORMER`, `REM COMPOSER`, `REM DATE`, `REM GENRE`, and `INDEX 01 MM:SS:FF` timestamp.

### Options evaluated

| Option | How it works | Trade-offs |
| --- | --- | --- |
| **Option C1: Defer CUE sheets to a dedicated follow-up (Ticket 6); keep v1 one-file-per-track** *(recommended)* | Ship core classical metadata, schema, browsing, and tag editing (Tickets 1–5) first. In Ticket 6, add a bounded pure-Go `.cue` text parser (`<= 256 KiB` sidecar limit, matching `lyrics.go`) that indexes virtual tracks (pointing at the backing audio file with `start_ms` / `end_ms`) and plays them via client-side seek/boundary clamping in `MusicEngine` — **zero server-side ffmpeg splitting or decoding** (#2378). | **For:** Keeps v1 focused and low-risk; avoids holding up Composer/Work/Recording browsing for the much trickier client-side virtual-track playback, queue progress, play-history keying, and range-seek edge cases across Web, iOS, Android, and Linux. Leaves a clean, well-understood extension point. **Against:** Users with single-file FLAC+CUE rips see one long track until Ticket 6 ships (or they split files with an external tool). |
| **Option C2: Build CUE virtual tracks in v1** | Change `music_tracks`'s unique key from `(serial, rel_path)` to `(serial, rel_path, cue_track_no)`, add `cue_path`, `start_ms`, `end_ms`, update `music_play_history`, `PlayQueueController`, `AudioPlayerPage`, and `MusicEngine` across all four platforms before classical browsing ships. | **Against:** Touches every music table (`music_tracks`, `music_play_history`, playlists `.m3u8`, `NowPlaying`, tag editor — which cannot write tags into individual CUE tracks) and doubles the scope and risk of v1. |
| **Option C3: Surface `.cue` tracks only as chapters inside `AudioPlayerPage`** | Parse `.cue` sidecars on demand in `ReadChapters` (`internal/music/chapters.go`) so the player shows movement markers, without indexing them as separate library tracks. | **For:** Tiny pure-Go change (~150 lines) with zero schema impact! **Against:** Movements inside a single-file CD rip still cannot appear as separate Works on the Composers/Works pages when one CD holds two symphonies. Good stopgap if full virtual tracks (Option C1/Ticket 6) are not prioritized soon. |

**Recommendation: Option C1** (with Option C3 noted as a tiny optional stepping stone if the owner wants immediate
movement markers inside `AudioPlayerPage` before full virtual tracks). Under all options, Quark **never** runs ffmpeg
or decodes/splits audio on the server (#2378).

## Decision 6: PostgreSQL schema, indexes, and search impact

Quark runs exclusively on PostgreSQL (#4609). Following `internal/db/AGENTS.md` and `sql/queries/AGENTS.md`, all new
columns use `BIGINT` / `TEXT`, all indexes use `LOWER(...)` expression indexes where case-insensitive, migrations are
paired `.up.sql` / `.down.sql` files numbered contiguously above `109_book_edit_covers`, and every migration stays
inside a single transaction.

### Additive migration sketch (`110_classical_music.up.sql`)

```sql
-- Classical music metadata columns on music_tracks (#2995).
-- All columns are derived cache rebuilt from audio file tags on rescan
-- (ScannerVersion 2 -> 3) and default cleanly for non-classical tracks.

ALTER TABLE music_tracks
    ADD COLUMN composer       TEXT   NOT NULL DEFAULT '',
    ADD COLUMN composer_sort  TEXT   NOT NULL DEFAULT '',
    ADD COLUMN work_title     TEXT   NOT NULL DEFAULT '',
    ADD COLUMN work_key       TEXT   NOT NULL DEFAULT '',
    ADD COLUMN work_source    TEXT   NOT NULL DEFAULT '',
    ADD COLUMN mb_work_id     TEXT   NOT NULL DEFAULT '',
    ADD COLUMN catalog_no     TEXT   NOT NULL DEFAULT '',
    ADD COLUMN movement_name  TEXT   NOT NULL DEFAULT '',
    ADD COLUMN movement_no    BIGINT,
    ADD COLUMN movement_total BIGINT,
    ADD COLUMN recording_key  TEXT   NOT NULL DEFAULT '',
    ADD COLUMN conductor      TEXT   NOT NULL DEFAULT '',
    ADD COLUMN ensemble       TEXT   NOT NULL DEFAULT '',
    ADD COLUMN soloist        TEXT   NOT NULL DEFAULT '';

-- Partial B-tree indexes: zero storage and zero write overhead for tracks
-- without classical work tags (pop, rock, jazz, podcasts).
CREATE INDEX idx_music_tracks_work
    ON music_tracks (work_key) WHERE work_key <> '';

CREATE INDEX idx_music_tracks_recording
    ON music_tracks (recording_key) WHERE recording_key <> '';

CREATE INDEX idx_music_tracks_mb_work
    ON music_tracks (mb_work_id) WHERE mb_work_id <> '';

-- Normalized per-track person/role credits derived from file tags.
-- Supports multi-value tags (two composers, multiple soloists) and
-- multi-role people (e.g. Leonard Bernstein as composer and conductor).
CREATE TABLE music_track_credits (
    track_id   BIGINT NOT NULL REFERENCES music_tracks (id) ON DELETE CASCADE,
    role       TEXT   NOT NULL, -- 'composer', 'conductor', 'ensemble', 'soloist', 'performer'
    name       TEXT   NOT NULL,
    sort_name  TEXT   NOT NULL DEFAULT '',
    instrument TEXT   NOT NULL DEFAULT '',
    position   BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (track_id, role, position)
);

CREATE INDEX idx_music_track_credits_role_name
    ON music_track_credits (role, LOWER(name), track_id);

CREATE INDEX idx_music_track_credits_name
    ON music_track_credits (LOWER(name), role, track_id);

-- Rebuild PostgreSQL full-text search index (from 066_music_search) to cover
-- classical fields alongside existing song/artist/album/genre tags.
DROP INDEX idx_music_tracks_search_vector;

CREATE INDEX idx_music_tracks_search_vector ON music_tracks USING GIN ((
    setweight(to_tsvector('music_search'::regconfig, title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, work_title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, movement_name), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, composer), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, album_artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, conductor), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, ensemble), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, soloist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, album), 'C') ||
    setweight(to_tsvector('music_search'::regconfig, catalog_no), 'C') ||
    setweight(to_tsvector('music_search'::regconfig, genre), 'D')
));
```

### Operational, query, and rolling-upgrade details

- **Rolling-upgrade awareness (#2970):** `internal/db/AGENTS.md` notes that release N can run against schema N+1 during
  rolling upgrades. Existing queries in `sql/queries/music.sql` (`GetMusicTrack`, `ListMusicTracksAfter`,
  `UpsertMusicTrack RETURNING *`, `ListMusicTracks sqlc.embed(music_tracks)`) currently use `SELECT *` / `RETURNING *`.
  In Ticket 2, verify whether rolling-upgrade compatibility requires replacing `SELECT *` with explicit column lists in
  release N first (or accepting that `music_tracks` schema extensions align with single-instance / coordinated
  upgrades). Note also that `internal/db/music_search.go:64` (`postgresMusicVector`) must match
  `idx_music_tracks_search_vector` verbatim so PostgreSQL's planner uses the GIN index — and `musicSearchColumns` /
  `musicColumnFilterPattern` (`internal/db/music_search.go:74-86`) gain `composer`, `work`, `conductor`, `ensemble`,
  `soloist`, and `catalog` column filters!
- **Incremental rescan (`ScannerVersion` bump `2 -> 3`):** Bumping `ScannerVersion` (`internal/music/library.go:30`)
  causes the next backfill to re-read each track's tags once, populating the new columns and `music_track_credits`
  inside `db.InTx` (`UpsertMusicTrack` -> `DeleteMusicTrackCredits` -> batch insert credits). Because
  `UpsertMusicTrack` keeps `music_tracks.id` stable on `ON CONFLICT (serial, rel_path) DO UPDATE`, existing rows update
  in place without churning IDs.
- **Move, delete, and drive unmount:**
  - `DeleteMusicTrack`, `DeleteMusicTracksUnder`, and `DeleteMusicTracksBySerial` automatically cascade-delete
    `music_track_credits` via `ON DELETE CASCADE`.
  - `MovePath` (`internal/music/library.go:984`) currently recomputes `album_key` for every moved track without opening
    the file; Ticket 2 extends `ListMusicTracksUnder` to also select `work_key`, `disc_no`, `conductor`, `ensemble`,
    and `soloist` so `MovePath` recomputes `recording_key` in the same transaction with zero disk reads!
- **Per-user access control (`accessutil.Access`):**
  - **Admin callers:** Run indexed SQL `GROUP BY` queries (`ListMusicComposers`, `ListMusicWorks`,
    `ListMusicWorkRecordings`, `ListMusicPersonCredits`) directly in PostgreSQL.
  - **Non-admin callers:** Stream readable tracks via `streamReadable` (`ListMusicTracksAfter`) and join/batch-load
    credits only for readable `track_id`s (passing IDs via JSON array + `jsonb_array_elements_text` per
    `sql/queries/AGENTS.md` to stay off `lib/pq`), aggregating Composers, Works, Recordings, and Performers in Go. No
    private folder's composer name, work title, or recording count can ever leak to another household member.
- **Disk and memory footprint:**
  - **Non-classical library (20,000 tracks):** ~0.6 MB extra table bytes, **0 bytes** in the three partial work/recording
    indexes, **0 rows** in `music_track_credits`, ~1–2 s one-time GIN rebuild during migration.
  - **Classical library (20,000 tracks, ~3.5 credits/track = 70,000 credit rows):** ~12–18 MB total PostgreSQL storage
    including all B-tree and GIN indexes, **0 bytes** of resident Go heap.
- **No `music_play_history` changes:** Play history (`081_music_play_history`) keys on `(user_id, serial, rel_path)`
  and continues working unchanged for movements.

## API sketch (for Tickets 3 and 4)

All endpoints live on the existing authenticated `internal/music` router (`/api/v0/music/...`), enforcing
`accessutil.Access` on every response:

| Route | Purpose & key fields |
| --- | --- |
| `GET /music/status` *(extended)* | Adds `hasClassical: bool` (true when caller can read >= 1 track with a composer or work) so the UI hides classical tabs on non-classical libraries. |
| `GET /music/tracks` *(extended)* | Adds `composer`, `workKey`, `recordingKey`, `workTitle`, `catalogNo`, `movementName`, `movementNo`, `movementTotal`, `conductor`, `ensemble`, `soloist` to `Track`, plus optional `?workKey=`, `?recordingKey=`, `?composer=` query filters. |
| `GET /music/composers` | Paged list of composers (`name`, `sortName`, `workCount`, `recordingCount`, `trackCount`, `coverSerial`, `coverPath`), ordered by `LOWER(COALESCE(NULLIF(sort_name, ''), name))`. |
| `GET /music/works` | Paged list of works (`workKey`, `title`, `composer`, `catalogNo`, `recordingCount`, `trackCount`, `coverSerial`, `coverPath`), filterable by `?composer=`, ordered by composer then title. |
| `GET /music/works/:workKey` | Work detail + every **Recording** the caller can read (`recordingKey`, `albumKey`, `albumTitle`, `year`, `conductor`, `ensemble`, `soloist`, `albumArtist`, `durationMs`, `coverSerial`, `coverPath`, and ordered `movements: Track[]`). |
| `GET /music/people/:name` *(or extended artist detail)* | Multi-role view for one person: `roles[]` (`composer`, `conductor`, `ensemble`, `soloist`, `albumArtist`), `worksComposed[]`, `recordingsPerformed[]` (with role & instrument label), and `albums[]`. |
| `GET /music/search?q=` *(extended)* | Searches classical fields automatically via rebuilt `idx_music_tracks_search_vector` and supports `composer:`, `work:`, `conductor:`, `ensemble:`, `soloist:`, `catalog:` filters. |
| `GET /music/tags` & `PATCH /music/tags` *(extended in Ticket 5)* | Reads and writes `composer`, `composerSort`, `work`, `movementName`, `movementNo`, `movementTotal`, `conductor`, `ensemble`, `soloist` alongside existing fields, preserving all other frames/atoms/comments and snapshotting via `FileVersions`. |

## Deliberately not covered in v1

- **Online metadata lookup or acoustic fingerprinting** (MusicBrainz API, AcoustID, Discogs, Apple Music, Roon-style
  cloud graphs) — strictly local-first; file tags remain the sole source of truth.
- **Silent title guessing at scan time** — messy titles like `"Bach: Suite - Prelude"` are cleaned only through the
  explicit, previewed **Split classical titles** tool (Ticket 5).
- **Composer biographies, portraits, era timelines, or editorial liner notes** — stay out of v1 so Quark never needs
  a bundled encyclopedia or external fetches.
- **Multi-level nested works** (e.g. an opera's Act > Scene > Aria three-level tree) — v1 models a clean two-level
  **Work > Movement** hierarchy (with `disc_no` keeping multi-disc operas together in one Recording). Nested
  sub-works can be layered later if needed without breaking `work_key`.
- **Single-file `.cue` CD rip virtual tracks** — scoped as optional Ticket 6 after core classical browsing lands.
- **Server-side audio splitting or transcoding** — permanently ruled out by #2378.

## Follow-up build tickets

Ordered in landing order so each pull request is focused, testable, and independently reviewable; all attach to #2982
(or a new classical-music milestone after owner sign-off).

1. **`music: read classical metadata tags across ID3v2, Vorbis/FLAC/Ogg/Opus, MP4, WAV, and WMA`** — **Size: M.**
   *Waits for: nothing (pure-Go tag-reading foundation).*
   Extend `Tags` in `internal/music/tags.go` with classical fields (`Composers`, `ComposerSort`, `Work`, `WorkSource`,
   `Grouping`, `MovementName`, `MovementNo`, `MovementTotal`, `Conductors`, `Ensembles`, `Soloists`, `Performers`,
   `MBWorkID`, `CatalogNo`) while keeping `MaxTagBytes`, `maxTextBytes`, `maxBoxes`, and `io.ReaderAt` offset bounds
   strictly enforced. Add bounded pure-Go extraction for multi-value Vorbis comments (never calling
   `metadataVorbis.Composer()`), Apple MP4 classical atoms (`©wrk`, `©mvn`, `©mvi`, `©mvc`, `shwm`, `©con`), ID3v2
   `MVNM`/`MVIN`/`IPLS` and multi-value v2.4 `TCOM`/`TPE3`/`TMCL`/`TIPL`, `TXXX` / `----` freeform tags, `WORK` vs
   `GROUPING` precedence, Picard numeric-`MOVEMENT` disambiguation, and work catalog-number extraction (`BWV`, `K.`,
   `Op.`, `D.`, `Hob.`, `RV`, `HWV`, `S.`, `WoO`). Add fixture tests for every format plus fuzz seeds and allocation
   tests.
   **Difficulty: hard (bounded binary parsing of untrusted ID3v2/Vorbis/MP4 structures, multi-value edge cases, and
   working cleanly around `dhowden/tag` gaps without forking).**

2. **`db: PostgreSQL classical music columns, track credits table, indexes, and search update`** — **Size: M.**
   *Waits for: Ticket 1 (finalized Go tag fields and grouping keys).*
   Add contiguous PostgreSQL migration pair (`NNN_classical_music.{up,down}.sql`) adding the derived classical columns
   and partial B-tree indexes to `music_tracks`, creating `music_track_credits` with `ON DELETE CASCADE` and role/name
   expression indexes, and rebuilding `idx_music_tracks_search_vector` to include classical fields. Implement
   deterministic `workKey`, `recordingKey` (with multi-disc `CD1/`/`CD2/` parent-folder scope), and credit extraction
   in `internal/music/library.go`; bump `ScannerVersion` (`2 -> 3`); update `UpsertMusicTrack`, `MovePath` (recomputing
   `recording_key` without reading files), `sql/queries/music.sql`, and `internal/db/music_search.go` (adding
   `composer:`, `work:`, `conductor:`, `ensemble:`, `soloist:`, `catalog:` filters). Regenerate sqlc and verify with
   `make check/migrations`, `make check/lint/sqlc`, and PostgreSQL tests.
   **Difficulty: hard (PostgreSQL schema/GIN rebuild, sqlc query design, rolling-upgrade care, and transactional
   `MovePath` / `UpsertMusicTrack` credit sync).**

3. **`music: composer, work, recording, and multi-role performer browse API`** — **Size: M.**
   *Waits for: Ticket 2.*
   Add `ListComposers`, `ListWorks`, `GetWork` (returning grouped recordings with ordered movements), and
   `GetPerson` (multi-role view covering composer, conductor, ensemble, soloist, album artist) in `internal/music/`,
   implementing both SQL aggregates for admins and batched `streamReadable` Go aggregation for non-admins so private
   folders never leak across accounts. Expose `hasClassical` on `GET /music/status`, extend `Track` and
   `GET /music/tracks` filters, mount `GET /music/composers`, `GET /music/works`, `GET /music/works/:workKey`, and
   `GET /music/people/:name` in `internal/music/routes.go`, regenerate OpenAPI specs, and add HTTP integration tests
   covering multi-role people, cross-album work matching, non-empty composer pages without `WORK` tags, and
   cross-account access isolation.
   **Difficulty: hard (dual admin/non-admin access-filtered aggregation, cross-album work grouping, and API contract
   design).**

4. **`music: Composers, Works, Recording, and multi-role Performer browsing UI`** — **Size: L.**
   *Waits for: Ticket 3.*
   Add Flutter models (`MusicComposer`, `MusicWork`, `MusicRecording`, `MusicPerson`), service methods in
   `MusicService`, controller state in `MusicController`, and reusable widgets in `packages/quark_widgets/lib/src/music/`
   (composer tile, work tile, recording card with **Play whole work** and expandable movements, album work-group
   header). Wire progressive disclosure on `MusicPage` (showing **Composers** and **Works** tabs when `hasClassical` is
   true), deep-link routes in `lib/router.dart`, **Composer > Work > Recording** drill-down with plain breadcrumbs,
   work-grouped track lists on `MusicAlbumPage`, multi-role sections on `MusicArtistPage`, movement/work display in the
   player bar and `AudioPlayerPage`, and shuffle-off whole-work queueing in `PlayQueueController`. Add widget tests
   (narrow and wide) and update `docs/user-journeys/music.md`.
   **Difficulty: standard (well-scoped Flutter pages, widgets, routing, and tests following existing Music UI
   patterns).**

5. **`music: classical tag editing and previewed bulk "Split classical titles" cleanup`** — **Size: M.**
   *Waits for: Tickets 1 and 4.*
   Extend `TagPatch`, `TrackTags`, `tags_write.go`, and `tags_write_formats.go` to write `composer`, `composerSort`,
   `work`, `movementName`, `movementNo`, `movementTotal`, `conductor`, `ensemble`, and `soloist` cleanly across MP3
   (ID3v2 `TCOM`/`TSOC`/`TXXX:WORK`/`MVNM`/`MVIN`/`TPE3`/`TXXX:ENSEMBLE`/`TXXX:SOLOIST`), FLAC/Ogg/Opus (Vorbis
   comments), and M4A (MP4 `©wrt`/`soco`/`©wrk`/`©mvn`/`©mvi`/`©mvc`/`shwm`/`----`), preserving all other tags and
   snapshotting via `FileVersions` first. Add classical fields to `MusicTagEditorDialog` and implement the local-only,
   previewed **Split classical titles…** bulk helper for fixing `"Composer: Work - Movement"` and shared-prefix titles
   across an album.
   **Difficulty: standard (binary tag writer extension over existing `tags_write_formats.go` architecture plus a
   previewed bulk-edit dialog).**

6. *(Optional, pending owner sign-off)* **`music: read-only CUE sheet support for single-file CD rips`** — **Size: L.**
   *Waits for: Ticket 4 (or independent if scoped as chapters-only Option C3).*
   Add a bounded pure-Go `.cue` sheet parser (`<= 256 KiB` sidecar, UTF-8 / Latin-1 / Shift-JIS safe handling) and
   either (a) virtual movement tracks with `(serial, rel_path, cue_track_no, start_ms, end_ms)` and client-side
   boundary playback in `MusicEngine` (full Option C1), or (b) on-demand chapter markers via `ReadChapters` in
   `AudioPlayerPage` (lightweight Option C3). Zero server-side decoding or ffmpeg (#2378).
   **Difficulty: hard (sidecar lifecycle sync, virtual-track identity across history/playlists, and cross-platform
   client-side range playback).**

## Open questions for the owner

1. **Confirm Schema Option S1 (additive columns on `music_tracks` + one derived `music_track_credits` table):** Confirm
   keeping classical data as a file-derived cache on `music_tracks` + `music_track_credits` rather than introducing
   separate `music_composers` / `music_works` / `music_recordings` entity tables (Option S2).
2. **Confirm progressive disclosure on the Music page:** Confirm showing the **Composers** and **Works** tabs
   automatically only when the caller's readable library contains at least one track with `COMPOSER` or `WORK` tags
   (leaving non-classical libraries on the existing five tabs), rather than always showing them or putting them behind
   a manual Settings toggle.
3. **Confirm Composer display & fallback sorting:** When `COMPOSERSORT` is tagged, sort by it (*"Beethoven, Ludwig
   van"*) while displaying the natural name (*"Ludwig van Beethoven"*). When `COMPOSERSORT` is absent, should Quark
   sort strictly alphabetically as tagged (*"Ludwig van Beethoven"* under **L**), or use a last-word surname fallback
   (**B**)?
4. **Confirm explicit, previewed bulk title cleanup (Ticket 5) over silent scan-time guessing:** Confirm that badly
   tagged titles like `"Bach: Suite - Prelude"` are never silently split during library scans, and are fixed instead
   through the previewed **Split classical titles…** tag editor flow that writes real tags back to the files.
5. **Confirm CUE sheet priority (Ticket 6):** Confirm deferring single-file `.cue` CD rip support until after core
   classical browsing (Tickets 1–4) ships — and whether full virtual tracks (Option C1) or lightweight player chapters
   (Option C3) is preferred when we get there.
6. **Confirm MusicBrainz Work ID & conservative normalized title matching:** Confirm matching recordings into one Work
   using `MUSICBRAINZ_WORKID` first and conservative normalized `(composer, work_title)` second, with zero online
   MusicBrainz lookups by default.
