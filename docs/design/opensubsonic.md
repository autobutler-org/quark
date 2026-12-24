# OpenSubsonic-compatible API for the music library

<!-- cspell:ignore opensubsonic OpenSubsonic subsonic Subsonic Symfonium Amperfy DSub Navidrome Gonic Sonora Airsonic Ampache Jellyfin ListenBrainz MusicBrainz Lastfm LRCLIB ExoPlayer VLCKit FFmpeg ffmpeg Crockford CSPRNG ABCDEFGHJKMNPQRSTVWXYZ AEAD HKDF Argon2id totputil authutil accessutil storageutil ratelimitutil serverutil iosemutil settingsutil tlsutil visibilityutil transcodeutil audiotagutil jobutil sqlc Huma apiutil getLicense getMusicFolders getIndexes getMusicDirectory getGenres getArtists getArtist getAlbumList2 getAlbum getSong search3 getCoverArt getPlaylists getPlaylist createPlaylist updatePlaylist deletePlaylist getOpenSubsonicExtensions tokenInfo getLyricsBySongId getTranscodeDecision getArtistInfo2 getAlbumInfo2 getStarred2 formPost apiKeyAuthentication transcodeOffset songLyrics maxBitRate coverArt albumList2 searchResult3 artistCount artistOffset albumCount albumOffset songCount songOffset bitRate playCount openSubsonic serverVersion scrobble scrobbling CGNAT Tailscale tailnet MagicDNS restapi jsonp JSONP opds OPDS webdav WebDAV delucks mdlayher sentriz raloonsoc SYLT USLT strconv kbps GORM gosubsonic httptest unstar -->

**Status: Proposed** (`#3003`, part of `#2983`). The owner delegated tool choice; this pull request adds the design
document only and changes no app code. The [open questions](#open-questions-for-the-owner) at the end record what
still needs Brandon and James's sign-off before any build tickets are filed and attached to `#2983`.

Overlap check against `origin/main`: `internal/music/` (library index, tags, lyrics, ReplayGain, play history,
`.m3u8` playlists, and Now Playing), `docs/design/opds-catalog.md` (OPDS, `#5300`), and `docs/design/webdav.md`
(WebDAV, `#5302`) are all merged on `origin/main`. Both OPDS and WebDAV propose per-device app passwords; this design
aligns with both so Quark builds one shared app-password subsystem rather than three.

## The decision in short

Quark ships its own Flutter music player (`#2983`), so third-party Subsonic clients are a **bonus, not a requirement**
— and as `#3003` notes, self-hosted music users regularly run into uneven third-party client quality. Still, people
who already love **Symfonium** (Android), **Amperfy** or **play:Sub** (iOS), or **DSub** (Android) often ask whether
they can point their existing player at Quark.

If Brandon and James choose to support third-party music players, the right design is a **thin, read-mostly
OpenSubsonic v1 layer** built directly in-repo with zero new Go dependencies:

1. **Recommendation: build Option 2 (thin direct-stream OpenSubsonic v1 slice) only as a low-priority bonus after
   core `#2983` player work — or pick Option 1 (no OpenSubsonic) to keep zero third-party protocol surface.** The
   OpenSubsonic specification (`opensubsonic.netlify.app`, Apache License 2.0) is clean-room compatible with Quark's
   MIT-0 license and requires zero network calls or external metadata services.
2. **Ship the exact 17-endpoint first slice that Symfonium, Amperfy, DSub, and play:Sub actually need.** Mount at
   `/rest/*` (accepting both `/rest/<method>` and `/rest/<method>.view`, outside `/api/v0`) with both XML and JSON
   (`f=json`) responses plus OpenSubsonic `formPost`: `ping`, `getLicense`, `getOpenSubsonicExtensions`, `tokenInfo`,
   `getMusicFolders`, `getIndexes`, `getMusicDirectory`, `getGenres`, `getArtists`, `getArtist`, `getAlbumList2`,
   `getAlbum`, `getSong`, `search3`, `stream` (and `download`), `getCoverArt`, `scrobble`, `getPlaylists`, and
   `getPlaylist`. Reject legacy JSONP (`f=jsonp`).
3. **Reuse one shared per-device app-password system with OPDS (`#4921`) and WebDAV (`#3619`), with AES-256-GCM
   sealing only for `music:subsonic` credentials.** Standard Subsonic token auth (`t = md5(password + s)`) requires
   the server to verify a fresh client-salted MD5 hash on every request, which a one-way SHA-256 hash cannot do.
   Never accept the user's real account password, `authKey`, session cookie, or Bearer token on `/rest/*`. Instead,
   store server-generated 100-bit Crockford Base32 app passwords scoped strictly to `music:subsonic`, sealed at rest
   with AES-256-GCM derived from `Settings.AuthSaltSecret()` (the exact same pattern Quark already uses for TOTP
   secrets in `pkg/util/totputil/totputil.go:219-258`), and also support OpenSubsonic's `apiKeyAuthentication`
   (`?apiKey=...`) hashed with SHA-256 for modern clients. `TestExtensionContract` (`/api/v0/auth/*`,
   `/api/v0/vault/*`) does not change by a single byte.
4. **Enforce Quark's exact per-account visibility everywhere.** Every browse list, album/artist/genre aggregate,
   search hit, folder node, stream, cover fetch, scrobble, and playlist enforces `accessutil.Access` and maps
   unreadable or missing IDs identically to OpenSubsonic error `70` (no existence leaks). Playlists stay scoped to
   the caller's own `users/<username>/Playlists/*.m3u8`. Vault data is structurally unreachable.
5. **Direct-stream only, zero buffering, zero `ffmpeg`.** Honor `AGENTS.md` (stream via `vfs.FilesFS` +
   `http.ServeContent` with RFC 7233 `Range` support and zero full-file RAM buffering) and `#2378`/`#2380`/`#2382`
   (no `ffmpeg` on the appliance or container). Serve original audio bytes unchanged, serve covers exclusively through
   Quark's cached JPEG cover pipeline (`photos.PrepareCover` + `GenerateCover` under `iosemutil.Decode`), and do not
   advertise server-side transcoding extensions.
6. **Write a thin in-repo `internal/opensubsonic/` package (~1,200–1,600 LoC) rather than adding a dependency.** No
   standalone Go OpenSubsonic server library exists; the prominent Go servers (`navidrome`, `gonic`) are monolithic
   GPL-3.0 applications (license-incompatible with MIT-0).
7. **Keep `/rest/*` private-network-only by default** (home Wi-Fi and Quark Remote Access tailnet, `403` on public
   client IPs), protected by an isolated `SubsonicLoginGuard` so a stale phone player never locks the owner out of
   the Quark web or mobile app.

## Strategic options considered

| Criterion | Option 1: Quark Flutter player only (no OpenSubsonic) | Option 2: Thin, direct-stream OpenSubsonic v1 slice **(recommended if built)** | Option 3: Full Subsonic + transcoding + write APIs |
| --- | --- | --- | --- |
| **User value** | Single cohesive player (`#2983`) with ReplayGain, EQ, synced lyrics, offline cache, and photo-frame integration. | Lets enthusiasts keep using Symfonium, Amperfy, DSub, or play:Sub against Quark's library without duplicating files. | Adds cellular bitrate transcoding, starring, ratings, playlist editing, and podcasts from third-party clients. |
| **Server & maintenance cost** | Zero new protocol code, zero third-party client quirks to triage. | Moderate (~1,200–1,600 LoC in `internal/opensubsonic/`, small `music` query helpers, shared app-password UI). | High (50+ endpoints, client-specific workarounds, server-side audio encoding pipeline). |
| **Compliance with `#2378` (no `ffmpeg`)** | Full compliance. | **Full compliance** (direct-stream only; original audio bytes served via `http.ServeContent`). | **Violates `#2378`** (real-time MP3/Opus/AAC transcoding needs `ffmpeg` or native encoders + high ARM CPU). |
| **Security & auth impact** | Zero new auth surface. | Bounded: scoped `music:subsonic` app passwords sealed via existing `AuthSaltSecret()` pattern; private-network-only; isolated lockout; `/api/v0/*` and Vault untouched. | Larger write surface (playlist/rating/star mutations, transcode process execution). |
| **Local-first guarantee** | Full compliance. | **Full compliance** (zero external lookups, zero Last.fm/MusicBrainz/LRCLIB calls). | Clients expect external artist bios/similar artists unless stubbed. |

**Recommendation:** Quark does **not** need OpenSubsonic to have a great music experience (`#2983` owns the primary
experience). If Brandon and James want third-party player compatibility as a bonus, **Option 2** is cleanly bounded,
reuses 90% of `internal/music/`, fits Quark's memory and decoding rules, and shares its credential architecture with
OPDS (`#4921`) and WebDAV (`#3619`). **Option 3** is rejected.

## Context: what already exists on `origin/main`

Almost every piece OpenSubsonic needs is already built and tested on `origin/main`:

| Area | What exists today on `origin/main` | Where it lives | What OpenSubsonic reuses — and small gaps |
| --- | --- | --- | --- |
| **Music library index** | PostgreSQL `music_tracks` table with stable `id` (`BIGINT GENERATED BY DEFAULT AS IDENTITY`, preserved across `ON CONFLICT (serial, rel_path) DO UPDATE` and `MoveMusicTracks`), `serial`, `rel_path`, `size`, `mtime`, `title`, `artist`, `album_artist`, `album`, `album_key` (16-byte SHA-256 hex of `lower(album_artist)\0lower(album)\0serial\0folder`), `genre`, `track_no`, `disc_no`, `year`, `duration_ms`, `duration_exact`, `cover_source`, `cover_key`. Excludes `.trash`, backups, `.quark-*`, `.m4b`, and audiobook folders (`ScannerVersion = 2`, `#4932`). | `internal/db/migrations/036_music_library.up.sql`, `sql/queries/music.sql`, `internal/music/library.go` | **Reuse:** `music_tracks`, `album_key`, `ListTracks`, `ListAlbums`, `ListArtists`, `ListGenres`. **Small gaps:** `music.Track` struct does not yet expose `ID int64`; need `GetMusicTrackByID`, `GetAlbum`, and `getAlbumList2` sort orders (`newest`, `recent`, `frequent`, `random`, `byYear`, `byGenre`). |
| **Full-text search** | PostgreSQL GIN `tsvector` index (`music_search` config with `unaccent`) weighted `title` (A), `artist`/`album_artist` (B), `album` (C), `genre` (D), with `accessutil` readable-page filtering. | `internal/db/migrations/066_music_search.up.sql`, `internal/db/music_search.go`, `internal/music/library.go:1265` | **Reuse:** `music.Search` for `search3` songs. **Small gap:** add lightweight access-filtered artist and album name matching for `search3`'s `artist` and `album` result lists. |
| **Play history & Now Playing** | Per-user `music_play_history (user_id, serial, rel_path, play_count, last_played_at)` with `RecordPlay` and `ListHistory` (`recent` / `most`). In-memory `NowPlayingStore` (stale after 2 min playing / 30 min paused), shared with photo frames (`#4720`). | `internal/db/migrations/081_music_play_history.up.sql`, `internal/music/history.go`, `internal/music/now_playing.go` | **Reuse directly:** `scrobble?submission=true` -> `music.RecordPlay`; `scrobble?submission=false` -> `music.DescribeNowPlaying` + `NowPlayingStore.Set` (third-party playback shows on the household photo frame for free!). |
| **Playlists** | Per-user `.m3u8` files stored in `users/<username>/Playlists/` on the internal drive; `ListPlaylists` and `GetPlaylist` resolve entries against `music_tracks` and `accessutil.Access`, preserving order and marking missing/unreadable entries. | `internal/music/playlists.go`, `internal/music/m3u8.go` | **Reuse directly** for read-only `getPlaylists` and `getPlaylist` (skipping `Missing == true` entries on the wire). |
| **Cover art** | `photos.PrepareCover` + `photos.GenerateCover` extract embedded pictures (via bounded `music.ReadPicture`, `MaxTagBytes = 16 MiB`) or folder covers (`cover`/`folder`/`front`/`album` `.jpg`/`.png`), decode under `iosemutil.Decode`, and serve cached JPEGs (`SizeSm` 96 px, `SizeMd` 240 px, `SizeLg` 400 px) keyed by `cover_key` + size. | `internal/photos/thumbnails.go:973-1070`, `internal/thumbnails/routes.go:459-515`, `internal/music/tags.go:108-145` | **Reuse directly** for `getCoverArt` — never serve raw untrusted bytes from audio tags, and never allow arbitrary uncached pixel sizes. |
| **Audio streaming & MIME types** | `vfs.FilesFS(registry, serial).Open` returns a seekable `vfs.File`; `internal/files/handlers_transfer.go:210` serves with `http.ServeContent` (RFC 7233 `Range` + `HEAD`, zero buffering). `storageutil.AudioMIMETypeFromExtension` maps `.mp3`, `.wav`, `.flac`, `.aac`, `.ogg`, `.m4a`, `.wma`, `.opus`. Quark's `http.Server` has no `WriteTimeout` (`internal/server/server.go:1075-1089`). | `internal/files/handlers_transfer.go:195-215`, `pkg/util/storageutil/storageutil.go:139-167`, `pkg/vfs/` | **Reuse exact pattern** inside `/rest/stream` and `/rest/download` so OpenSubsonic credentials never need `/api/v0/files/*`. |
| **Decoding / transcoding policy** | No `ffmpeg` and no `x265` on the container or NixOS appliance (`Dockerfile:63`, `nix/modules/appliance.nix:73,354`, verified by `nix/checks/appliance-vm.nix:145`). `pkg/util/transcodeutil` is strictly stream-copy video remuxing via `sprocket`. | `Dockerfile:63`, `nix/modules/appliance.nix:73`, `pkg/util/transcodeutil/transcodeutil.go` | Enforces **direct-stream only** in `/rest/stream`. |
| **Auth, TOTP sealing, & extension contract** | Derived auth keys (`HKDF(Argon2id)`), `426` on raw passwords, `TestExtensionContract` pinning `/api/v0/auth/*` and `/api/v0/vault/*`. `totputil.SealSecret`/`OpenSecret` seals per-user secrets at rest in PostgreSQL using AES-256-GCM keyed via HKDF from `Settings.AuthSaltSecret()` with `userID` AAD. `music.NewRouter` is mounted in `apiRouters` (there is no `AppMusic` grant in `pkg/util/authutil/apps.go:18-40`). | `docs/auth.md`, `internal/server/extension_contract_test.go`, `pkg/util/totputil/totputil.go:191-258`, `internal/auth/totp.go:132-137`, `internal/server/routes.go:187` | **Keep untouched:** `/api/v0/auth/*`, `/api/v0/vault/*`, `requireAuth`. **Reuse patterns:** `AuthSaltSecret()` + AES-256-GCM sealing, session-only + `authKey` re-confirm for credential creation, `ratelimitutil.LoginGuard`. |
| **Non-`/api` route mounting** | `/sites/<slug>/*` (`internal/sites/routes.go`) and `/frame` (`internal/server/frame/frame.go`) mount directly on `*gin.Engine` ahead of the Flutter SPA `NoRoute` fallback, outside `requireAuth`'s `/api/` prefix check (`internal/server/middleware/middleware.go:148`). | `internal/server/routes.go:262,482`, `internal/server/middleware/middleware.go:148` | **Reuse:** Mount `/rest/*` directly on `*gin.Engine` ahead of `setupStaticRoutes` with its own dedicated OpenSubsonic middleware stack. |
| **Bonus already built for Phase 2** | `internal/music/lyrics.go` reads sidecar `.lrc`, embedded ID3 `SYLT`/`USLT`, Vorbis `LYRICS`, MP4 lyrics, and `.txt` sidecars locally (`MaxLyricsBytes = 256 KiB`, zero online lookup); `internal/music/gain.go` reads ReplayGain/R128 tags. | `internal/music/lyrics.go`, `internal/music/gain.go` | Makes OpenSubsonic's `songLyrics` (`getLyricsBySongId`) and `replayGain` fields trivial Phase 2 additions later. |

## Decision 1: OpenSubsonic specification, license, and first-slice endpoints

### Specification and license check

- **Specification:** OpenSubsonic (`https://opensubsonic.netlify.app/`, maintained at
  `github.com/opensubsonic/open-subsonic-api`) is the community-maintained, backwards-compatible successor to the
  Subsonic 1.16.1 REST API. It preserves legacy `/rest/<endpoint>` compatibility while adding clean JSON
  conformance, `POST` form bodies (`formPost`), capability discovery (`getOpenSubsonicExtensions`), and optional
  extensions (`apiKeyAuthentication`, `songLyrics`, `transcodeOffset`, etc.).
- **License:** The OpenSubsonic API specification and documentation repository is licensed under **Apache License
  2.0**. Implementing an open wire protocol clean-room in Quark (MIT-0) introduces no copyleft obligation, no
  licensing fee, and no third-party trademark dependency.
- **Protocol version advertised:** `version="1.16.1"`, `type="quark"`, `serverVersion="<quark version>"`,
  `openSubsonic="true"` (`openSubsonic: true` in JSON).
- **Local-first rule:** Zero outbound network calls. Endpoints that Subsonic servers traditionally populate from
  Last.fm or MusicBrainz (`getArtistInfo2`, `getAlbumInfo2`, `getSimilarSongs2`, `getTopSongs`) are omitted from v1
  (or return local-only empty shells if a client requires a non-error response).

### Popular client matrix (what Symfonium, Amperfy, DSub, and play:Sub actually call)

| Client | Platform | Wire format | Auth methods used | Browse mode | Key endpoints called in normal use |
| --- | --- | --- | --- | --- | --- |
| **Symfonium** | Android | Prefers `f=json`; uses `POST` (`formPost`) when advertised | `u/t/s` token+salt; also supports OpenSubsonic `apiKey` | ID3-first (`getAlbumList2` pagination or `getArtists` -> `getArtist` -> `getAlbum`) | `ping`, `getOpenSubsonicExtensions`, `getLicense`, `getMusicFolders`, `getGenres`, `getArtists`, `getArtist`, `getAlbumList2`, `getAlbum`, `getSong`, `search3`, `stream`, `getCoverArt`, `scrobble`, `getPlaylists`, `getPlaylist` |
| **Amperfy** | iOS / iPadOS / macOS | XML default (also supports `f=json` on OpenSubsonic) | `u/t/s` token+salt; supports `p=enc:` fallback | ID3 full sync (`getGenres`, `getArtists`, `getArtist`, `getAlbum`, `getAlbumList2`) | `ping`, `getOpenSubsonicExtensions`, `getLicense`, `getMusicFolders`, `getGenres`, `getArtists`, `getArtist`, `getAlbumList2`, `getAlbum`, `getSong`, `search3`, `stream`, `getCoverArt`, `scrobble`, `getPlaylists`, `getPlaylist` |
| **DSub** | Android | XML or `f=json` | `u/t/s` token+salt (and legacy `p=enc:` option) | Supports both **ID3** (`getArtists`/`getAlbum`) and **Folder** (`getIndexes`/`getMusicDirectory`) | `ping`, `getLicense`, `getMusicFolders`, `getIndexes`, `getMusicDirectory`, `getGenres`, `getArtists`, `getArtist`, `getAlbumList2`, `getAlbum`, `getSong`, `search3`, `stream`, `getCoverArt`, `scrobble`, `getPlaylists`, `getPlaylist` |
| **play:Sub** | iOS | XML (and `f=json`) | `u/t/s` token+salt (legacy `p=enc:` option) | Supports both **ID3** and **Folder** browse | `ping`, `getLicense`, `getMusicFolders`, `getIndexes`, `getMusicDirectory`, `getGenres`, `getArtists`, `getArtist`, `getAlbumList2`, `getAlbum`, `getSong`, `search3`, `stream`, `getCoverArt`, `scrobble`, `getPlaylists`, `getPlaylist` |

### Complete v1 endpoint slice (mounted at `/rest/<name>` and `/rest/<name>.view`)

Every endpoint accepts `GET` query parameters and `POST` `application/x-www-form-urlencoded` bodies (capped at
1 MiB in v1; advertised via `formPost` version `1`). Responses default to XML (`application/xml; charset=utf-8`,
`xmlns="http://subsonic.org/restapi"`), return JSON (`application/json; charset=utf-8`, wrapped in
`{"subsonic-response": {...}}`) when `f=json`, and reject `f=jsonp` with Subsonic error `0` (JSONP is a legacy
cross-origin script-injection vector that no native music client needs).

| Category | Endpoint | Required params | v1 behavior |
| --- | --- | --- | --- |
| **System** | `ping` | Auth + `v`, `c` | Returns empty `status="ok"` envelope with OpenSubsonic metadata. |
| **System** | `getLicense` | Auth + `v`, `c` | Returns `valid="true"` (standard for open-source Subsonic servers; never exposes an email address). |
| **System** | `getOpenSubsonicExtensions` | **None** (unauthenticated per OpenSubsonic spec; still subject to private-network guard + per-IP rate limit) | Returns `[{"name": "formPost", "versions": [1]}, {"name": "apiKeyAuthentication", "versions": [1]}]` (only includes `apiKeyAuthentication` if API-key auth is enabled). |
| **System** | `tokenInfo` | `apiKey` + `v`, `c` | Required when advertising `apiKeyAuthentication`; returns `{"username": "<caller>"}`. |
| **Browsing (Folder)** | `getMusicFolders` | Auth | Returns one unified folder `{id: 1, name: "Quark Music"}` covering all readable mounted drives (see Decision 2). |
| **Browsing (Folder)** | `getIndexes` | Auth; optional `musicFolderId`, `ifModifiedSince` | Groups the caller's readable top-level music folders (or album-artist buckets when library is flat) alphabetically into A–Z `#` index buckets; honors `ifModifiedSince` against the newest readable track `mtime`. |
| **Browsing (Folder)** | `getMusicDirectory` | Auth + `id` | Returns child folders and readable audio tracks under folder `id` (`dir-...`); essential so DSub and play:Sub can drill into `getIndexes` results. |
| **Browsing (ID3)** | `getGenres` | Auth | Wraps `music.ListGenres`, returning `genre` entries with `songCount` and `albumCount`. |
| **Browsing (ID3)** | `getArtists` | Auth; optional `musicFolderId` | Wraps `music.ListArtists`, grouped into A–Z + `#` `index` buckets (`ignoredArticles="The El La Los Las Le Les"`). |
| **Browsing (ID3)** | `getArtist` | Auth + `id` (`ar-...`) | Returns the artist plus all readable `AlbumID3` albums for that artist (essential drill-down from `getArtists`). |
| **Browsing (ID3)** | `getAlbumList2` | Auth + `type`; optional `size` (default 10, max 500), `offset`, `fromYear`, `toYear`, `genre` | Supports `alphabeticalByName`, `alphabeticalByArtist`, `newest`, `recent`, `frequent`, `random`, `byYear`, `byGenre` (returns empty list for `starred`/`highest` in v1 since Quark has no music stars/ratings yet). |
| **Browsing (ID3)** | `getAlbum` | Auth + `id` (`al-...`) | Returns `AlbumID3` metadata plus ordered `song` children (disc, track, title order) filtered by `accessutil.Access`. |
| **Browsing (ID3)** | `getSong` | Auth + `id` (`tr-...`) | Returns one `Child` song object; error `70` if missing or unreadable. |
| **Search** | `search3` | Auth + `query`; optional `artistCount`/`Offset`, `albumCount`/`Offset`, `songCount`/`Offset` (defaults `20`/`0`, clamped to `200`) | Searches readable artists, albums, and songs. Special OpenSubsonic rule: an empty query `""` or `""` quoted returns paginated artists/albums/songs (Symfonium and other sync clients rely on `search3?query=""` for full catalog sync!). |
| **Media** | `stream` (and `download` alias) | Auth + `id` (`tr-...`); optional `maxBitRate`, `format` (ignored — direct play only) | Opens via `vfs.FilesFS`, streams raw audio bytes via `http.ServeContent` with `Range` and `HEAD` support, zero RAM buffering (see Decision 5). |
| **Media** | `getCoverArt` | Auth + `id` (`co-...` or item ID); optional `size` | Serves server-re-encoded cached JPEG via `photos.PrepareCover` + `photos.GenerateCover` under `iosemutil.Decode`, clamped to Quark's size tiers (see Decision 5). |
| **Activity** | `scrobble` | Auth + `id` (`tr-...`, repeatable); optional `time` (Unix ms), `submission` (`true` default / `false`) | `submission=true` records a play via `music.RecordPlay`; `submission=false` updates `NowPlayingStore` via `music.DescribeNowPlaying` + `Set`. Returns empty `status="ok"`. |
| **Playlists** | `getPlaylists` | Auth; optional `username` (rejected with error `50` if naming another account) | Wraps `music.ListPlaylists` for the caller's own `users/<username>/Playlists/*.m3u8`. |
| **Playlists** | `getPlaylist` | Auth + `id` (`pl-...`) | Wraps `music.GetPlaylist` for the caller's own playlist, emitting readable, non-missing `entry` songs in order. |

**Why `getMusicDirectory`, `getArtist`, and `getPlaylist` are included alongside the prompt's list:** `getIndexes`
is useless in DSub/play:Sub without `getMusicDirectory` to open an index entry; `getArtists` is useless without
`getArtist` to list an artist's albums; and `getPlaylists` is useless without `getPlaylist` to fetch the tracks inside
a playlist. Together, those 19 handler routes (counting `download` as an alias of `stream`) form the smallest truly
working slice across all four target clients.

## Decision 2: mapping OpenSubsonic onto Quark's music model

### Typed opaque IDs (no cross-entity collisions)

OpenSubsonic passes IDs from multiple entity types into shared endpoints (`getCoverArt?id=...` accepts a song, album,
artist, or playlist cover ID; `getMusicDirectory?id=...` accepts folder or artist IDs). Prefixing every ID by kind
makes parsing unambiguous and prevents type confusion:

| OpenSubsonic entity | ID format | Source in Quark | Stability |
| --- | --- | --- | --- |
| **Music folder** | `1` (single unified folder `"Quark Music"`) | All mounted drives (`vfs.FilesNamespaces`) filtered by `accessutil.Access` | Constant. Avoids splitting a user's artist or album catalog across internal + USB drives in clients that only display one selected music folder at a time. |
| **Song** | `tr-<music_tracks.id>` (e.g. `tr-4821`) | `music_tracks.id` (`BIGINT` primary key) | Stable across incremental re-scans, tag edits, and same-drive moves (`UpsertMusicTrack` and `MoveMusicTracks` preserve `id`). |
| **Album (ID3)** | `al-<album_key>` (e.g. `al-9f3c...`) | `music_tracks.album_key` (32-char hex SHA-256 prefix) | Stable across re-scans; changes only if tags or folder move change the album identity (matching Quark's own Music page). |
| **Artist (ID3)** | `ar-<hex16(sha256(lower(album_artist)))>` | `LOWER(music_tracks.album_artist)` | Deterministic, case-insensitive, URL-safe, requires no new `music_artists` table. Lookups resolve via an indexed `LOWER(album_artist)` scan or small query helper. |
| **Directory (folder browse)** | `dir-<base64url(serial + "\x00" + relPath)>` | Real VFS directory containing at least one readable track | Re-canonicalized via `accessutil.Canonical` and re-checked via `access.Check(..., Read)` on every `getMusicDirectory` call; paths outside readable music subtrees return error `70`. |
| **Playlist** | `pl-<base64url(playlistName)>` | Stem of `users/<username>/Playlists/<name>.m3u8` | Validated by `music.ValidatePlaylistName`; scoped strictly to the authenticated account's own Playlists directory. |
| **Cover art** | `co-tr-<id>` (and `al-...`, `ar-...`, `pl-...` resolve to their representative track's `CoverSerial`/`CoverPath`) | `music_tracks.cover_source` + `cover_key` | Every cover request re-checks `access.Check` on the resolved track before touching the thumbnail cache. |

### Field-by-field mapping

| OpenSubsonic `Child` (Song) field | Quark source | Notes |
| --- | --- | --- |
| `id` | `"tr-" + strconv.FormatInt(row.ID, 10)` | Stable integer ID from `music_tracks.id`. |
| `parent` | `"al-" + row.AlbumKey` (ID3) or `dir-...` (folder mode) | Matches client expectations in each browse view. |
| `isDir` | `false` | Always `false` for tracks. |
| `title` | `row.Title` | Already falls back to filename stem when untagged. |
| `album` | `row.Album` | Empty string omitted if untagged. |
| `artist` | `row.Artist` | Falls back to `row.AlbumArtist` when `Artist == ""`. |
| `track` / `discNumber` / `year` | `row.TrackNo` / `row.DiscNo` / `row.Year` | Omitted when `0`/null. |
| `genre` | `row.Genre` | Omitted when empty. |
| `coverArt` | `"co-tr-" + id` when `row.CoverSource != ""` | Omitted when the track has no cover so clients skip unnecessary `getCoverArt` 404s. |
| `size` | `row.Size` | Exact byte length from `music_tracks.size`. |
| `contentType` / `suffix` | `storageutil.AudioMIMETypeFromExtension(ext)` / `strings.TrimPrefix(ext, ".")` | Exact match to Quark's audio MIME table (`audio/mpeg`, `audio/flac`, `audio/mp4`, `audio/ogg`, `audio/opus`, `audio/wav`, `audio/aac`, `audio/x-ms-wma`). |
| `duration` | `row.DurationMs / 1000` (integer seconds) | Omitted when `0`. |
| `bitRate` | Omitted (or estimated `int((size * 8) / durationMs)` kbps when `durationMs > 0`) | `music_tracks` does not store exact bitrate; an integer estimate satisfies clients that display kbps without adding a scanner column. |
| `path` | `row.RelPath` (prefixed with `<serial>/` only for non-internal drives) | Informational display path only; never used to open files directly. |
| `created` | `time.Unix(row.Mtime, 0).UTC().Format(time.RFC3339)` | Derived from file mtime. |
| `albumId` / `artistId` | `"al-" + row.AlbumKey` / `artistID(row.AlbumArtist)` | Links every song cleanly back to ID3 album and artist views. |
| `type` / `mediaType` | `"music"` / `"song"` | Required OpenSubsonic fields for Symfonium/Amperfy. |
| `playCount` / `played` | From `music_play_history` (for authenticated `user_id`) when joined | Optional in v1 browse; already present for `recent`/`frequent` album lists and `getSong`. |

**Honest gaps in Quark's current schema:**

- **No music favorites/stars or 1–5 star ratings:** Quark's `photo_favorites` table is photo-scoped. In v1,
  `starred` and `userRating` are omitted, and `getAlbumList2?type=starred` or `highest` returns an empty list rather
  than failing.
- **No multi-artist or MusicBrainz IDs:** `music_tracks` stores single `artist` and `album_artist` strings (no
  `musicBrainzId`). OpenSubsonic treats `musicBrainzId` and `artists[]` as optional.
- **Small query additions needed in `sql/queries/music.sql` and `internal/music/`:**
  1. Add `ID int64` to `music.Track` (or an OpenSubsonic-facing lookup) and `GetMusicTrackByID`.
  2. Add `GetAlbumByKey` and `ListAlbumList2` queries supporting `newest` (ordered by `MAX(mtime) DESC, MAX(id) DESC`),
     `recent` and `frequent` (joined against `music_play_history` for `user_id`), `byYear`, `byGenre`, and `random`,
     with the same non-admin `accessutil` streaming fallback `internal/music/library.go:1084-1255` already uses.
  3. Add lightweight access-filtered artist and album substring matching for `search3` (including the `query=""`
     paginated full-catalog case used by Symfonium).

## Decision 3: authentication, app passwords, vault isolation, and security review

### Hard constraint: `/api/v0/auth/*`, `/api/v0/vault/*`, and `TestExtensionContract` do not change

Quark never stores or accepts raw account passwords (`docs/auth.md`, `#2430`, `#2687`): the app derives
`authKey = HKDF-SHA256(Argon2id(password, salt), "auth")` client-side, and `internal/server/extension_contract_test.go`
pins `/api/v0/auth/salt`, `/auth/login`, `/auth/logout`, `/vault/key`, and `/vault/items` for
`autobutler-org/quark-browser-extensions`.

Third-party Subsonic apps **cannot** run Quark's Argon2id+HKDF derivation, **cannot** answer TOTP 2FA challenges,
and **must never** receive the user's real account password or `authKey` (which would hand a third-party mobile app
full access to Files, Photos, Chat, Settings, and Vault ciphertext, with no per-device revocation).

**Design invariant:** `/rest/*` runs behind its own dedicated middleware stack outside `/api/v0/`. No OpenSubsonic
credential is ever accepted on `/api/v0/*`, `/api/v0/vault/*`, `/api/v0/events`, or `/api/v0/files/*`. Conversely,
`/rest/*` never accepts Quark's account password, `authKey`, session cookie, Bearer token, download token, or
calendar link key. `TestExtensionContract` stays byte-for-byte untouched.

### The OpenSubsonic cryptographic constraint — and aligning with OPDS (`#5300`) and WebDAV (`#5302`)

The merged OPDS (`docs/design/opds-catalog.md`, `#5300`, `device_passwords`, `scope: 'books:opds'`) and WebDAV
(`docs/design/webdav.md`, `#5302`, `app_passwords`, `scope: 'read' | 'read-write'`) designs both specify **per-device,
server-generated, 20-character Crockford Base32 (100-bit) app passwords** created in Settings after re-confirming
`authKey`. Both OPDS and WebDAV authenticate over HTTP Basic, so storing only a one-way **SHA-256 hash** in PostgreSQL
suffices.

OpenSubsonic adds one unavoidable cryptographic constraint:

- **Every target client (Symfonium, Amperfy, DSub, play:Sub) uses Subsonic token+salt auth by default:**
  ```text
  u = <username>
  s = <client-generated random salt, >= 6 chars>
  t = hex(md5(password + s))
  ```
- **Mathematical consequence:** Because `s` is chosen freshly by the client on every request, the server **cannot**
  verify `t == md5(secret + s)` from a one-way hash of `secret`. The server must be able to recover `secret` in
  plaintext during verification.
- **OpenSubsonic's newer `apiKeyAuthentication` extension (`?apiKey=<key>`)** *can* be verified with a one-way
  SHA-256 hash — **but** DSub and play:Sub (and older/default configurations of Amperfy) do not support `apiKey`
  authentication. Supporting `apiKey` alone would fail two of the four target clients immediately.

### Comparing credential options for OpenSubsonic

| Option | Client compatibility | At-rest storage | Trade-offs |
| --- | --- | --- | --- |
| **Option A1: Unified per-device app passwords with AES-256-GCM sealed secret for `music:subsonic` rows + optional `apiKey` support** *(recommended)* | **100%** (Symfonium, Amperfy, DSub, play:Sub all work out of the box via `u/t/s`; modern clients can also use `apiKey`). | Reuses the **same** per-device app-password table as OPDS & WebDAV (`scope = 'music:subsonic'`), adding one nullable `sealed_secret BYTEA` column populated **only** for `music:subsonic` rows (NULL for WebDAV/OPDS rows). Sealed with AES-256-GCM using a key derived via `HKDF-SHA256(Settings.AuthSaltSecret(), "quark-subsonic-password-v1")` + fresh 12-byte random nonce + `(user_id, row_id, scope)` AAD — identical to `totputil.SealSecret` (`pkg/util/totputil/totputil.go:219-258`). | **For:** Works with every Subsonic client; compatible with TOTP 2FA; individually revocable per phone/tablet; blast radius strictly bounded to read-only music + scrobbling (never touches account password, `authKey`, Files, Photos, Chat, or Vault); zero new master-key infrastructure needed. **Against:** If an attacker obtains *both* the PostgreSQL dump *and* `authSaltSecret` (which also lives in PostgreSQL `settings`), they can unseal `music:subsonic` app passwords — though with a full DB dump they already have all metadata and TOTP seeds too. |
| **Option A2: `apiKeyAuthentication` only (SHA-256 hashed, no sealed secret)** | **Partial (~50%)** — works in Symfonium and newer OpenSubsonic-only apps; **breaks DSub and play:Sub** (and default Amperfy configs). | One-way salted SHA-256 only (`sealed_secret` not needed). | **For:** Zero recoverable secrets in Postgres. **Against:** Breaks half the named target clients, producing immediate setup failures. |
| **Option A3: Plaintext `p=` / `p=enc:` over TLS only (SHA-256 hashed, refuse `t`+`s`)** | **Poor** — Symfonium, Amperfy, DSub, and play:Sub all default to `t`+`s`; forcing legacy plaintext mode requires hunting for hidden "Force legacy auth" toggles (which some clients removed) and puts the raw app password into every URL query string. | One-way SHA-256 only. | **Rejected as primary mode.** Breaks default client setup and leaks reusable secrets into URL query strings. |

**Recommendation: Option A1**, unifying the table and management API across OPDS (`#5300`), WebDAV (`#5302`), and
OpenSubsonic (`#3003`):

- **One shared table (`app_passwords` / `device_passwords`):** Whichever of OPDS, WebDAV, or OpenSubsonic lands first
  creates the table; subsequent protocols add a `scope` value (`dav:read`, `dav:read-write`, `books:opds`,
  `music:subsonic`) and, for OpenSubsonic, one backward-compatible nullable column `sealed_secret BYTEA` (NULL for
  non-Subsonic scopes).
- **Secret format & hyphen ergonomics:** 20 characters of Crockford Base32 (`100` bits of CSPRNG entropy, e.g.
  `K7M9-P2XQ-4VN8-R3WT-6BHY`). Because Subsonic clients compute `md5(exact_typed_password + s)` before sending,
  Settings displays the canonical unhyphenated form beside a one-tap **Copy** button **and** the
  verifier checks `md5(secret + s)` against both the grouped form (`K7M9-P2XQ-...`) and normalized form
  (`K7M9P2XQ...` and lowercase `k7m9p2xq...`) in constant time (`subtle.ConstantTimeCompare`), iterating all active
  `music:subsonic` rows for that user (capped at 20 per account) without short-circuiting early. That way, whether a
  user pastes the grouped string or types it lowercase without hyphens, it works on the first try.
- **API key mode (`?apiKey=...`):** When a client supplies `apiKey`, verify against `secret_hash` (salted SHA-256)
  with no unsealing required. Enforce OpenSubsonic error `43` if `apiKey` is combined with any of `u`, `p`, `t`, `s`,
  and error `44` if `apiKey` is invalid.
- **Legacy `p=` / `p=enc:` parameter:** Default recommendation is to **refuse `p=` / `p=enc:`** with OpenSubsonic
  error `41` / `40` so a raw app password never appears in query logs or browser history (and never against an account
  password). If the owner prefers maximum compatibility with ancient clients, `p=` can optionally be accepted over TLS
  only against `music:subsonic` app passwords — flagged in [Open question 3](#open-questions-for-the-owner).
- **Creation & revocation lifecycle (identical to OPDS and WebDAV):**
  - Creating a `music:subsonic` app password requires an active Quark session (`sessionID` present) plus re-confirming
    the caller's `authKey` (`authutil.VerifyPassword`, `403` on wrong key, `426` on raw password).
  - Listing (`GET`) and revoking (`DELETE`) require a normal signed-in session and only touch the caller's own rows
    (admins cannot view or mint another member's app passwords).
  - `last_used_at` updates are throttled to at most once per minute (matching `calendarKeyTouchInterval`).
  - Revocation sets `revoked_at = NOW()` (taking effect immediately on the next request) and retains the row for a
    **90-day revoked-credential grace window** (pruned by periodic maintenance, matching WebDAV `#5302`): if a
    background music player on an old phone keeps polling with a revoked app password, Quark recognizes the revoked
    credential for that user and returns Subsonic error `40` **without incrementing lockout counters**.
  - Account recovery (`POST /api/v0/auth/recover`), disable, and delete (`ON DELETE CASCADE`) automatically revoke all
    `music:subsonic` app passwords in the same transaction. Voluntary password changes (`PUT /api/v0/auth/password`)
    keep device passwords independent (or follow the single policy the owner picks across OPDS/WebDAV/OpenSubsonic).

### Rate limiting, lockout, and network reach

| Guard | Key & scope | Limit | Response on excess | Why |
| --- | --- | --- | --- | --- |
| **Private-network-only guard** | Client IP (`c.ClientIP()`, honoring `TrustedProxies`) | Allow only loopback, RFC 1918, link-local, IPv6 ULA (`fc00::/7`), and Tailscale CGNAT (`100.64.0.0/10`) | HTTP `403 Forbidden` (no Subsonic envelope) | Keeps `/rest/*` off the public internet by default (matching OPDS `#5300`). |
| **Optional admin feature toggle** | `opensubsonicEnabled` in `settingsutil.Store` | Default `false` (owner call #4) | HTTP `404 Not Found` when disabled | Zero attack surface on Quarks whose owners never use third-party music apps (matching WebDAV `#5302`). |
| **Unauthenticated `getOpenSubsonicExtensions`** | Client IP | `10 req/s`, burst `20` (`Limiter`) | HTTP `429` + `Retry-After` | Endpoint is unauthenticated per spec; prevents flood abuse. |
| **Failed auth lockout (`SubsonicLoginGuard`)** | Separate key prefix `subsonic:` on PostgreSQL `ratelimitutil.LoginGuard` (`(account, IP)`, `IP`, `account`) | `5 / 20 / 50` failures -> `30s..15m` exponential backoff (excluding 90-day revoked-row grace) | HTTP `429` + `Retry-After` (or Subsonic error `40`? Return HTTP `429` + `Retry-After` so clients back off cleanly) | Isolated from `deps.LoginGuard` so a misconfigured phone player never locks the owner out of Quark web or mobile login. |
| **Authenticated browse & covers** | App-password ID | `30 req/s`, burst `100` (`Limiter`) | HTTP `429` + `Retry-After: 1` | Initial Amperfy/Symfonium library sync fires bursts of `getAlbum` + `getCoverArt` requests; `AuthRateLimiter` (`5 req/s`) would break every sync. |
| **Search (`search3`)** | App-password ID | `2 req/s`, burst `10` (`Limiter`), query `<= 100` chars | HTTP `429` + `Retry-After: 1` | Bounds PostgreSQL `tsvector` + artist/album search cost. |
| **Concurrent audio streams** | Per-account stream semaphore | **4 concurrent streams per account** | HTTP `503` + `Retry-After: 5` | Allows playback + next-track preload + 2 offline cache downloads without exhausting home-appliance disk I/O. |

### TLS and self-signed home certificates (honest client note)

Quark serves **TLS 1.3 minimum** with a self-signed certificate by default (`internal/server/server.go:1080`), or an
operator-supplied cert (`--tls-cert`), or plain HTTP only under `--insecure` / `--multi-instance`.

- **Do not weaken TLS 1.3 or add a plaintext LAN-only HTTP port by default.**
- **Android clients (Symfonium, DSub):** Support trusting a self-signed certificate on home Wi-Fi directly in server
  connection settings.
- **iOS clients (Amperfy, play:Sub):** Apple's App Transport Security (`URLSession`) rejects self-signed HTTPS unless
  the Quark presents a trusted certificate (Tailscale HTTPS `*.ts.net` cert, operator `--tls-cert` / reverse proxy,
  or the user manually installs and trusts the Quark cert on iOS — or future name-constrained per-Quark root CA
  discussed in WebDAV Ticket 9).
- **Remote Access:** Because Quark's built-in Remote Access (`tailnet_flutter`) runs an embedded `tsnet` node inside
  the Quark app, third-party music players away from home need either the system Tailscale app connected to the
  household tailnet or a reverse proxy with a trusted cert. State this plainly in the Settings setup sheet.

### Threat model summary

| Threat | Mitigation | Residual risk |
| --- | --- | --- |
| **Phone with Symfonium/Amperfy lost or stolen** | Credential is valid **only** on `/rest/*` (read-only music + scrobbling). Cannot read Files, Photos, Chat, Calendar, Vault, or Settings. Owner revokes that single device in one tap from Settings. | Until revoked, holder can stream/download music that account can read. |
| **User types real Quark password into a Subsonic app** | `/rest/*` only checks `music:subsonic` app passwords; real password is never verified against `users.auth_key_hash`, never stored, and never logged (and `t=md5(password+s)` never sends the plaintext password anyway). | None on Quark side. |
| **Stolen browser session tries to mint a persistent music password** | `POST` requires `sessionID` + `authutil.VerifyPassword` (`authKey` re-confirmation). | Same trust boundary as TOTP setup or password change. |
| **URL query-string secret leakage in logs** | Token auth sends only `t = md5(secret + s)` with fresh `s` (reusable only with that same `s`, never reveals `secret`). Rejecting `p=` keeps raw passwords out of URLs; if `apiKey` is used, scrub `apiKey` query parameter in `serverutil.AccessLogger` before writing access logs. | Scrubbing `apiKey` in access logs is an explicit acceptance criterion of Ticket 3. |
| **Cross-account library, playlist, or cover leakage** | `accessutil.Access` checked on every endpoint; unreadable or missing IDs always return error `70`; playlists read only `users/<username>/Playlists/`; `Cache-Control: private, no-store` on API responses. | Same boundary as `GET /api/v0/music/*`. |
| **Malicious audio tags or cover images** | Covers are always decoded under `iosemutil.Decode` and re-encoded as cached JPEGs (`MaxTagBytes = 16 MiB`); XML/JSON serialized via stdlib `encoding/xml` and `encoding/json`. | Bounded by existing `iosemutil` and tag size limits. |

## Decision 4: per-account visibility and app grants

Every authenticated `/rest/*` handler runs the exact same visibility rules as `internal/music/`:

1. **Account status:** Account must be `authutil.StatusActive`. Disabled, pending, or deleted accounts fail with
   OpenSubsonic error `40` (never leaking whether the account exists or is disabled).
2. **App grant check:** On `origin/main`, `pkg/util/authutil/apps.go:18-40` defines `AppFiles`, `AppPhotos`,
   `AppCalendar`, `AppDocs`, `AppSheets`, `AppSlides`, `AppBooks`, `AppChat`, and `AppVault` — there is **no**
   `AppMusic` grant yet, and `music.NewRouter` is mounted in `apiRouters` (`internal/server/routes.go:187`) for every
   active signed-in account. By default, `/rest/*` matches `GET /api/v0/music/*` (available to any active account,
   strictly filtered by `accessutil.Access`). If Brandon and James prefer gating third-party music streaming behind
   `AppFiles` (or adding an `AppMusic` grant), that is a one-line middleware check — flagged in
   [Open question 5](#open-questions-for-the-owner).
3. **File & library access (`accessutil.Access`):** Load `accessutil.Access` once per request via
   `apiutil.LoadAccess`. Every track, album track count/duration/cover, artist album/track count/cover, genre count,
   `getIndexes`/`getMusicDirectory` entry, `search3` result, `stream`, `getCoverArt`, and `scrobble` checks
   `access.Check(serial, relPath, accessutil.Read).Readable`.
4. **No existence leaks:** Any nonexistent or unreadable `tr-`, `al-`, `ar-`, `dir-`, `pl-`, or `co-` ID returns
   OpenSubsonic error `70` (`"The requested data was not found"`).
5. **Per-user isolation for state:**
   - `getPlaylists` / `getPlaylist` only read `users/<caller>/Playlists/*.m3u8` (never another user's playlists, even
     for an admin, matching `internal/music/playlists.go:100`). Passing `?username=<someone-else>` returns error `50`.
   - `scrobble` writes only to `(caller.UserID, serial, relPath)` in `music_play_history` and `caller.UserID` in
     `NowPlayingStore`.
6. **Trash, backups, internal paths, audiobooks, and Vault:** Excluded automatically (`music_tracks` never indexes
   `.trash`, backups, `.quark-*`, `.m4b`, or audiobook folders, and the Vault lives in PostgreSQL outside `pkg/vfs`).

## Decision 5: streaming, cover art, and transcoding rules

### Zero-buffering audio streaming (`AGENTS.md`)

`AGENTS.md` forbids materializing user-controlled files in RAM (`io.ReadAll`, `os.ReadFile`, full-body `bytes.Buffer`)
and forbids direct `os.Open` / `HostPather` in domain handlers. `/rest/stream` (and `/rest/download`) strictly obeys
every rule:

1. Resolve `tr-<id>` via `GetMusicTrackByID`, verify `access.Check(row.Serial, row.RelPath, accessutil.Read).Readable`
   (else return Subsonic error `70`).
2. Acquire a slot from the per-account concurrent stream semaphore (cap: 4; `503` + `Retry-After: 5` if full).
3. Open via `vfs.FilesFS(registry, row.Serial).Open(ctx, row.RelPath)` (returns a seekable `vfs.File` with no memory
   buffering), `defer f.Close()`, and `Stat` the file for `ModTime` and `Name`.
4. Set `Content-Type: storageutil.AudioMIMETypeFromExtension(path.Ext(row.RelPath))`, `Accept-Ranges: bytes`,
   `Cache-Control: private, max-age=3600` (and `Content-Disposition: attachment` on `/rest/download` only).
5. Stream directly with `http.ServeContent(c.Writer, c.Request, info.Name, info.ModTime, f)` — matching
   `internal/files/handlers_transfer.go:210`. `http.ServeContent` handles `HEAD`, `If-Modified-Since`, and RFC 7233
   `Range` seeking natively. A 500 MiB FLAC costs kilobytes of copy buffer, never 500 MiB of heap.
6. Return `nil` from the handler after writing, and never hold DB transactions open while streaming.

### Direct-stream only (no server-side transcoding in v1)

- `#2378`, `#2380`, and `#2382` explicitly removed `ffmpeg` from Quark (`Dockerfile:63`,
  `nix/modules/appliance.nix:73,354`, enforced by `nix/checks/appliance-vm.nix:145`). `pkg/util/transcodeutil` is
  pure-Go video container remuxing via `sprocket` — it performs zero audio decoding or re-encoding.
- Therefore `/rest/stream` **never transcodes**: `maxBitRate` and `format` query parameters are ignored (equivalent
  to `format=raw`), and the server always streams the original file bytes with their true `Content-Type` and exact
  `Content-Length`.
- `getOpenSubsonicExtensions` does **not** advertise `transcodeOffset` or `getTranscodeDecision`.
- **Honest client impact:** Symfonium, Amperfy, DSub, and play:Sub all support direct play for MP3, AAC/M4A, FLAC,
  WAV, and (on Android and modern iOS players with bundled decoders) Ogg/Opus. The real limitations of no
  transcoding are: (a) lossless FLAC streams at full bitrate (~800–1,200 kbps) over cellular connections, and
  (b) legacy `.wma` files may not play in iOS clients that lack a bundled WMA decoder. Any future low-bitrate
  transcoding would require a separate design decision and ARM CPU budget check without violating `#2378`.

### Safe, bounded cover art (`getCoverArt`)

- Never stream raw embedded picture bytes directly from untrusted audio tags.
- Resolve `id` (`co-tr-<id>`, `al-<key>`, `ar-<hash>`, `pl-<name>`) to the representative track (`serial`, `relPath`),
  verify `access.Check(serial, relPath, accessutil.Read).Readable`, and call `photos.PrepareCover` +
  `photos.GenerateCover` under `iosemutil.Decode` (exact same pipeline as `internal/thumbnails/routes.go:459-515`).
- **Clamp OpenSubsonic `?size=<px>` to Quark's fixed cache tiers** so an attacker or buggy client requesting
  `size=1..9999` cannot blow up the thumbnail cache or CPU:
  - `size` present and `<= 120` -> `photos.SizeSm` (96 px)
  - `size` present and `<= 280` -> `photos.SizeMd` (240 px)
  - `size` absent or `> 280` -> `photos.SizeLg` (400 px)
- Stream the cached JPEG via `http.ServeContent` (zero buffering) with `Content-Type: image/jpeg`. If the track has
  no cover (`photos.ErrNoCover`), return HTTP `404` / Subsonic error `70`.

## Decision 6: existing Go libraries vs. writing a thin in-repo layer

| Option | License | Reusable as a Go server library? | Verdict |
| --- | --- | --- | --- |
| **`navidrome/navidrome`** | GPL-3.0 | No — monolithic server with its own SQLite/GORM models, scanner, router, and `ffmpeg` transcoder. | **Rejected** (not a library, and GPL-3.0 is incompatible with Quark's MIT-0). |
| **`sentriz/gonic`** | GPL-3.0 | No — monolithic server with its own SQLite schema, tagger, and `ffmpeg` transcoder. | **Rejected** (not a library, and GPL-3.0 is incompatible with Quark's MIT-0). |
| **`raloonsoc/sonora`** | Open-source standalone server | No — full standalone application with its own database/scanner. | **Rejected** (not a reusable library). |
| **`delucks/go-subsonic` / `supersonic-app/go-subsonic` / `mdlayher/gosubsonic`** | MIT / Apache-2.0 | **Client libraries only** (designed to *call* Subsonic servers, not *serve* them). | **Not needed in production `go.mod`.** Standard `encoding/xml`, `encoding/json`, and `net/http/httptest` keep tests self-contained with zero new dependencies. |
| **Thin in-repo `internal/opensubsonic/` package (Go stdlib only)** *(recommended)* | MIT-0 (Quark) | Yes — tailors directly to `internal/music`, `internal/photos`, `pkg/vfs`, `accessutil`, `ratelimitutil`, and `AGENTS.md` zero-buffering rules. | **Recommended.** ~1,200–1,600 LoC across ~7 files + tests, zero new `go.mod` dependencies, full control over security and memory bounds. |

**Proposed package layout (`internal/opensubsonic/`):**

- `routes.go` — `Deps` struct, `Register(engine *gin.Engine, deps Deps)` mounting `/rest/:method` (stripping optional
  `.view` suffix) ahead of `setupStaticRoutes` in `internal/server/routes.go`.
- `middleware.go` — private-network guard, optional `opensubsonicEnabled` gate, `SubsonicLoginGuard`, 90-day
  revoked-row grace, token+salt / `apiKey` verification, per-credential rate limits, `accessutil.LoadAccess`.
- `envelope.go` — `Response`, `Error`, XML + JSON dual serializer (using Go stdlib `encoding/xml` and `encoding/json`,
  rejecting `f=jsonp`), `formPost` parameter extractor (`1 MiB` body cap).
- `ids.go` — typed ID encoding/decoding (`tr-`, `al-`, `ar-`, `dir-`, `pl-`, `co-`).
- `handlers_system.go` — `ping`, `getLicense`, `getOpenSubsonicExtensions`, `tokenInfo`.
- `handlers_browse.go` — `getMusicFolders`, `getIndexes`, `getMusicDirectory`, `getGenres`, `getArtists`,
  `getArtist`, `getAlbumList2`, `getAlbum`, `getSong`, `search3`.
- `handlers_media.go` — `stream`, `download`, `getCoverArt` (zero-buffering `http.ServeContent` + per-account stream
  semaphore + `photos.PrepareCover`/`GenerateCover`).
- `handlers_activity.go` — `scrobble`, `getPlaylists`, `getPlaylist`.

## Deliberately not covered in v1

- **Server-side audio transcoding (`maxBitRate`, `format`, `transcodeOffset`, `getTranscodeDecision`)** — ruled out
  by `#2378`/`#2380`/`#2382` (no `ffmpeg`).
- **Playlist mutations (`createPlaylist`, `updatePlaylist`, `deletePlaylist`)** — playlists are read-only in v1;
  can be added in Phase 2 over `internal/music/playlists.go` (`CreatePlaylist`/`UpdatePlaylist`/`DeletePlaylist`
  already exist!).
- **Starring, ratings, and bookmarks (`star`, `unstar`, `getStarred2`, `setRating`, `getBookmarks`)** — Quark has no
  music favorites or ratings table yet.
- **Synced lyrics over OpenSubsonic (`getLyricsBySongId` / `songLyrics` extension)** — straightforward Phase 2
  follow-up once v1 ships (`internal/music/lyrics.go` already provides local synced `.lrc` and embedded lyrics).
- **Play-queue sync (`getPlayQueue`, `savePlayQueue`, `getPlayQueueByIndex`)** — deferred until `#2983`'s own
  cross-device queue persistence design settles.
- **External metadata enrichment (`getArtistInfo2`, `getAlbumInfo2`, `getSimilarSongs2`, `getTopSongs`)** — local-first
  rule forbids Last.fm/MusicBrainz lookups.
- **Podcasts, internet radio, video streaming, shares, chat, jukebox, and user-management Subsonic endpoints** — out
  of scope.
- **Public internet exposure** — `/rest/*` stays private-network-only (home Wi-Fi + Tailscale tailnet) in v1.

## Follow-up build tickets

Filed and attached to `#2983` **only after** Brandon and James confirm going ahead with Option 2. Ordered in landing
order so each PR is small, testable, and independently reviewable:

1. **`auth: shared per-device app passwords with optional AES-GCM sealed secret for OpenSubsonic`** — **Size: M.**
   *Waits for: nothing (if OPDS `#4921` or WebDAV `#3619` lands first, extend that single `app_passwords` /
   `device_passwords` table with a backward-compatible nullable `sealed_secret BYTEA` column and `music:subsonic`
   scope rather than creating a second table).*
   Implement `pkg/util/authutil/` support for `music:subsonic` scoped 100-bit Crockford Base32 app passwords sealed
   at rest with AES-256-GCM via `HKDF-SHA256(Settings.AuthSaltSecret(), "quark-subsonic-password-v1")` and
   `(user_id, row_id, scope)` AAD (matching `totputil.SealSecret`), constant-time token+salt verification
   (`md5(secret + s)` across grouped and normalized forms) plus SHA-256 `apiKey` verification, 1-minute throttled
   `last_used_at`, 90-day revoked-row grace, and automatic bulk revocation on `POST /auth/recover`, disable, and
   delete. Wire `/api/v0/auth/device-passwords` (or `/app-passwords`) management routes with session-only + `authKey`
   re-confirmation and confirm `TestExtensionContract` passes unchanged.
   **Difficulty: hard (security-sensitive credential sealing, constant-time token+salt verification, and lifecycle
   revocation).**

2. **`music: track ID lookups, album-list sorts, and artist/album search helpers`** — **Size: S.**
   *Waits for: nothing (can develop in parallel with Ticket 1).*
   Expose `ID int64` on `music.Track`, add `GetMusicTrackByID` and `GetAlbum` queries in `sql/queries/music.sql`
   (regenerating `internal/db/`), add access-filtered `ListAlbumList` sort modes (`newest`, `recent`, `frequent` via
   `music_play_history`, `random`, `byYear`, `byGenre`), and add access-filtered artist/album search helpers (including
   paginated empty-query listing for `search3?query=""`). Cover admin and non-admin partial-access cases in Go tests.
   **Difficulty: standard (well-scoped sqlc queries and access-filtered helpers following existing `internal/music`
   patterns).**

3. **`opensubsonic: /rest/* middleware, XML/JSON envelope, system, browse, and search3 endpoints`** — **Size: L.**
   *Waits for: Tickets 1 and 2.*
   Create `internal/opensubsonic/` mounted at `/rest/*` (supporting optional `.view` suffix) ahead of
   `setupStaticRoutes` in `internal/server/routes.go`: private-network-only guard (`403` on public IPs), optional
   `opensubsonicEnabled` admin setting gate, isolated `SubsonicLoginGuard` (`subsonic:` prefix) with 90-day revoked
   grace, per-credential browse/search rate limits, `apiKey` query-param scrubbing in `serverutil.AccessLogger`, XML +
   JSON envelope serializer (rejecting `f=jsonp`), `formPost` (`1 MiB` body cap), and handlers for `ping`,
   `getLicense`, `getOpenSubsonicExtensions`, `tokenInfo`, `getMusicFolders`, `getIndexes`, `getMusicDirectory`,
   `getGenres`, `getArtists`, `getArtist`, `getAlbumList2`, `getAlbum`, `getSong`, and `search3`. Add comprehensive
   integration tests for auth rejection (raw password, `authKey`, cookies, Bearer, Error `43`/`44`), cross-account
   isolation (Error `70`), lockout isolation from `/api/v0/auth/login`, and XML/JSON conformance.
   **Difficulty: hard (new external protocol surface with dedicated auth middleware, isolated lockout, private-network
   guard, and dual XML/JSON conformance).**

4. **`opensubsonic: direct-stream audio, cached cover art, scrobbling, and read-only playlists`** — **Size: M.**
   *Waits for: Ticket 3.*
   Add `/rest/stream`, `/rest/download`, `/rest/getCoverArt`, `/rest/scrobble`, `/rest/getPlaylists`, and
   `/rest/getPlaylist` inside `internal/opensubsonic/`: stream audio via `vfs.FilesFS` + `http.ServeContent` (RFC 7233
   `Range` + `HEAD`, zero RAM buffering, 4-stream per-account semaphore, no transcoding); serve covers via
   `photos.PrepareCover` + `photos.GenerateCover` under `iosemutil.Decode` with tier clamping (`sm`/`md`/`lg`); wire
   `scrobble` to `music.RecordPlay` (`submission=true`) and `NowPlayingStore` (`submission=false`); serve the caller's
   own `.m3u8` playlists via `music.ListPlaylists`/`GetPlaylist`. Add range-request, streaming-memory, cover-tier,
   scrobble/NowPlaying, and cross-account playlist isolation tests.
   **Difficulty: hard (zero-buffering streaming invariants, concurrency caps, cover-cache safety, and cross-account
   isolation).**

5. **`settings: Music app passwords UI and plain-language setup sheet (Flutter)`** — **Size: M.**
   *Waits for: Ticket 1 (and Ticket 3 if an admin enable/disable toggle is included; stacked backend + frontend PRs per
   `AGENTS.md`).*
   Expose **Music player apps** under **Settings > Account** (unified with OPDS/WebDAV app-password management UI if
   already landed): list active music app passwords (label, 4-char prefix, created, last used, **Remove**), **Add
   music app** dialog with device label + Quark password confirmation, one-time reveal sheet with copyable server URL
   (Home Wi-Fi / LAN IP / Remote Access), username, password (plus optional API key note), and plain-language setup
   notes for Symfonium, Amperfy, DSub, and play:Sub — including an honest TLS note for iOS clients. Add widget and
   controller tests.
   **Difficulty: standard (Settings Account section, one-time reveal sheet, and widget/controller tests matching
   existing Settings patterns).**

6. **`docs: OpenSubsonic client compatibility matrix and user journeys`** — **Size: S.**
   *Waits for: Tickets 4 and 5.*
   Record a tested client verification matrix (Symfonium, Amperfy, DSub, play:Sub), add a `JN-MU-*` journey in
   `docs/user-journeys/music.md` for connecting and revoking a third-party music app, and mark this design document
   Built.
   **Difficulty: mechanical (documentation update once Tickets 4 and 5 land).**

*(Optional Phase 2, unscheduled: `songLyrics` (`getLyricsBySongId`) backed by `internal/music/lyrics.go` [Size S,
Difficulty: standard], playlist write endpoints `createPlaylist`/`updatePlaylist`/`deletePlaylist` [Size M,
Difficulty: standard], and `star`/`unstar`/`getStarred2` once Quark adds music favorites.)*

## Open questions for the owner

1. **Go / no-go (Option 2 vs. Option 1):** Confirm whether Quark should plan for this thin OpenSubsonic v1 bonus
   layer (Option 2, queued after/beside `#2983`) or close `#3003` as Option 1 (Quark Flutter client only, zero
   third-party Subsonic API surface).
2. **Unified per-device app-password table & AES-GCM sealed `music:subsonic` secrets:** Confirm unifying WebDAV
   (`#3619`), OPDS (`#4921`), and OpenSubsonic (`#3003`) onto **one** shared app-password table (`scope` column) and
   confirm sealing `music:subsonic` secrets at rest with AES-256-GCM derived from `Settings.AuthSaltSecret()`
   (matching `totputil.SealSecret`) so standard `t = md5(password + s)` clients (Symfonium, Amperfy, DSub, play:Sub)
   all work — versus supporting `apiKeyAuthentication` only (which drops DSub and play:Sub).
3. **Legacy `p=` / `p=enc:` password parameter:** Confirm refusing `p=` / `p=enc:` (requiring token+salt `u/t/s` or
   `apiKey`) — or allowing `p=` over TLS only against scoped `music:subsonic` app passwords for maximum legacy client
   compatibility.
4. **Private-network-only guard & default-off admin toggle:** Confirm keeping `/rest/*` strictly private-network-only
   (`403` on public IPs, matching OPDS `#5300`), and confirm whether `/rest/*` should also sit behind a default-off
   admin toggle in Settings (`opensubsonicEnabled`, matching WebDAV `#5302`) or activate per account as soon as a user
   creates a music app password.
5. **App-grant requirement:** Confirm whether `/rest/*` matches `GET /api/v0/music/*` (available to any `StatusActive`
   account, strictly filtered by `accessutil.Access`) or should also require `AppFiles` (or a future `AppMusic`
   grant).
6. **Direct-stream only & read-only playlists in v1:** Confirm shipping direct-stream only (no server-side audio
   transcoding, honoring `#2378`) and read-only playlists (`getPlaylists`/`getPlaylist`) in v1, deferring playlist
   writes and `getLyricsBySongId` to Phase 2.
