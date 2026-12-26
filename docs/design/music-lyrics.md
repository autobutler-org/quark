# Offline lyrics for the music library

<!-- cspell:ignore USLT SYLT UNSYNCEDLYRICS LRCLIB tranxuanthang Musixmatch LyricFind Navidrome Spotifast Poweramp Foobar Jellyfin Elrond libmpv timeupdate LRCID audiotagutil musicutil settingsutil eventbus accessutil playbackutil vfs_metadata mvhd ilst stco chpl APIC Vorbis OpusTags vorbis Synchronised -->

**Status: Proposed** (#3002, part of #2983 under #2993). Baseline offline lyrics reading and synced playback already
landed on `origin/main` in #4767, and in-place streaming tag editing merged in #5067. This spike audits what exists
today, specifies the full offline lyrics design — source order, synced scrolling upgrades, editing and saving back,
storage and indexing cost, and the license and privacy review for an optional lookup — and scopes follow-up build
tickets. No app code is changed in this pull request; the [questions at the end](#9-questions-waiting-for-sign-off)
wait for sign-off from Brandon, James, and Elrond before follow-up tickets are filed.

**Update:** Tickets 5 and 6 (the optional lookup, Option L1) are built: an admin switch that starts off, a per-song
lookup against `lrclib.net` after the person confirms what is sent, and saving to a `.lrc` file only on **Save**
(`docs/user-journeys/music.md`, JN-MU-027). The custom server URL from Option L1 is not built; the host is fixed.

**Update (#5445):** The sidecar half of Tickets 3 and 4 is built: `PUT` and `DELETE /api/v1/music/lyrics` save and
trash the `.lrc` beside a track, and the player has an editor for typing, pasting, fixing and removing lyrics
(JN-MU-029). The request carries the lyrics as `text` rather than `lines`, so the Quark's one LRC parser reads what
a person pastes. Still open from those tickets: the **Sync timing** tab, saving inside the audio file (`target`,
`removeSidecar`), carrying a `.lrc` along on rename, and **Edit lyrics** in track menus.

## The problem

Reading lyrics while a song plays is one of the most repeated requests across self-hosted and commercial music
players (#3002 notes lyrics as a top-ten user complaint and cites Spotify's offline-lyrics request with 1,673 likes).
Quark already reads local lyrics in the audio player (#4767), which covers listeners who already maintain `.lrc`
files or tagged tracks — but it leaves three real gaps:

1. **Listening ergonomics and plain wording:** Scrolling ahead in synced lyrics fights the auto-scroll on the very
   next line, the lyrics box is trapped inside a fixed 320 px nested scroll region, and the empty state tells
   non-technical household members to *"Put a .lrc file with the same name beside the track, or add lyrics to its
   tags."*
2. **Adding, fixing, and timing lyrics:** There is no way in Quark to paste lyrics, fix a typo, adjust timing when a
   file has a longer intro, or sync plain lyrics while listening.
3. **The optional lookup question:** Issue #3002 explicitly asks whether Quark should offer an optional lookup from
   LRCLIB (an open lyrics service), what its license and terms allow, and what a lookup reveals about a household's
   music library against Quark's no-phone-home promise.

Four rules from #2983, #3002, [`docs/privacy-policy.md`](../privacy-policy.md), and `AGENTS.md` govern the design:

- **Offline-first and no phone-home.** Everything works with the internet unplugged. No automatic network call ever
  fires on library scan, on track play, or on opening the lyrics panel. Any optional lookup must be off by default
  and send nothing without the person's explicit say.
- **Plain language everywhere.** Household listeners think about *"lyrics for this song"*, *"sync timing"*, and
  *"find lyrics online"* — never `USLT`, `SYLT`, `LRC`, `sidecar`, `offset`, or `tags`.
- **Pure Go, bounded memory, and zero audio decoding (#2378, #2380, #2382).** All reads and writes go through
  `pkg/vfs` with strict byte caps (`MaxLyricsBytes = 256 KiB`, `MaxTagBytes = 16 MiB`, `maxLyricLines = 2000`) and
  stream audio payloads without buffering them in heap. No `ffmpeg`, no `cgo`.
- **No new database tables unless truly unavoidable.** Audio files and adjacent lyrics files remain the source of
  truth; `music_tracks` stays a lean derived cache.

## The decision in short

1. **Source order — local files first, optional lookup strictly last and manual-only.** Keep #4767's local chain —
   sidecar `.lrc` beside the track, then embedded tags (ID3 `SYLT` millisecond frames, then ID3 `USLT` / Vorbis
   `LYRICS` & `UNSYNCEDLYRICS` / MP4 `©lyr` / WAV `id3 ` / newly added WMA `WM/Lyrics`), then sidecar `.txt` — so a
   user's edited `.lrc` or synced override always wins over stale or plain embedded text. An optional lookup, if
   approved, is never part of automatic playback resolution; it runs only when enabled by an admin **and** triggered
   one song at a time by the listener with a preview of what will be sent.
2. **Synced display and scrolling — stop fighting the reader, give lyrics room, speak plain English.** Pause
   auto-follow whenever the listener drags the lyrics list and show a calm **Back to current line** pill; move lyrics
   out of the 320 px nested scroll box into an expandable sheet on phones and a side-by-side split on wide screens;
   keep line-level sync (which fits both `MediaKitMusicEngine` and `WebMusicEngine`'s ~250 ms `timeupdate` cadence);
   preserve reduced-motion instant jumps and 48 dp tap targets; and replace the technical empty-state copy with plain
   wording and clear actions.
3. **Editing and saving back — built-in editor with tap-to-time sync, saving to `.lrc` by default (with optional
   in-file embedding via #5067).** Anyone with write access can edit text, shift all lines earlier or later by 0.5 s,
   or tap **Mark line** (`Space`/`Enter`) as the song plays to build synced lyrics. Saving to a sidecar `.lrc` by
   default costs ~2 KiB instead of rewriting and snapshotting a 60 MiB FLAC, works on every format (including WAV,
   WMA, and ADTS AAC), and never touches audio bytes. Reusing #5067's streaming `RewriteTags` + `BeforeSave` pipeline
   to optionally save inside MP3/FLAC/Ogg/Opus/M4A tags is designed alongside it so the owner can choose between
   sidecar-first (Option W1) and embedded-first (Option W2).
4. **Zero database or scan-index cost.** Do not add lyric text (or a `has_lyrics` column) to `music_tracks` or
   `idx_music_tracks_search_vector`. Storing lyrics in PostgreSQL would bloat a 20,000-track library index by
   ~100–200 MiB (10×–20× its current ~10 MiB size), pollute title/artist search rankings, and double `Stat` I/O on
   spinning USB drives during `music_rescan`. On-demand bounded reads keep DB and scan overhead at zero.
5. **Optional LRCLIB lookup — off by default, human-gated, and pending legal/product sign-off.** LRCLIB's server
   code is MIT and free to call, but the lyrics text it serves is user-contributed copyrighted work without music
   publisher licenses, and every lookup reveals track metadata plus the caller's IP to `lrclib.net`. This doc lays
   out three clean policy options for sign-off: **Option L0** (strictly local-only, no lookup), **Option L1**
   (off-by-default admin opt-in + manual per-track LRCLIB lookup with pre-send confirmation and local save), and
   **Option L2** (same opt-in workflow, but the admin provides their own compatible server URL with no hardcoded
   third-party host).

## What exists today on `origin/main`

Auditing `internal/music/`, `lib/`, `packages/quark_widgets/`, `sql/queries/music.sql`, and `docs/` shows that
roughly half of the local lyrics foundation is already shipped and tested.

| Area | Shipped on `origin/main` | Where it lives | Gaps found in audit |
| --- | --- | --- | --- |
| **Lyrics resolution & parser** (#4767) | `GET /api/v1/music/lyrics` calls `FindLyrics`: checks `.lrc`/`.LRC` sidecar, then embedded tags (ID3 `SYLT`/`SLT` ms format, `USLT`, Vorbis `LYRICS`/`UNSYNCEDLYRICS`, MP4 `©lyr`, WAV `id3 ` chunk), then `.txt`/`.TXT` sidecar. Parses `[mm:ss.xx]`, repeated timestamps, `[offset:]`, strips `<mm:ss.xx>` word timestamps, decodes UTF-8/UTF-16 BOM/Latin-1, enforces `accessutil.Read`, `MaxLyricsBytes` (256 KiB), and `maxLyricLines` (2000). | `internal/music/lyrics.go`, `internal/music/routes.go:240,716`, `internal/music/lyrics_test.go`, `docs/user-journeys/music.md` (JN-MU-013) | (1) WMA/ASF (`readASF` / `asfExtendedTags`, `tags_formats.go:110-163`) does not read `WM/Lyrics` or `WM/Lyrics_Synchronised`. (2) `libraryLyrics` (`lyrics.go:193-205`) reads only `m.Lyrics()` and the first `SYLT` key via `dhowden/tag`, ignoring secondary `USLT`/`SYLT` frames when the first is empty or uses MPEG-frame timestamps. (3) Response does not tell the client whether the caller can edit (`accessutil.Write`) or embed (`CanWriteTags`). |
| **In-place tag reading & writing** (#2982, #5067) | `GET /api/v1/music/tags` and `PATCH /api/v1/music/tags` rewrite title, artist, album artist, album, genre, track/disc, and year in MP3 (ID3v2.2/2.3/2.4 + ID3v1 seeding), FLAC, Ogg Vorbis/Opus, and M4A/M4B (`moov/udta/meta/ilst` + `stco`/`co64` offset adjustment). Validates all targets before writing, snapshots internal-drive files via `versions.Store.BeforeSave(..., Force: true)`, streams untouched audio via `io.ReaderAt` + `vfs.Write`, reindexes, and publishes `music_library_changed`. Preserves untouched lyrics/ReplayGain/cover frames byte-for-byte. | `internal/music/tags_write.go`, `tags_write_formats.go`, `tags_edit.go`, `lib/controllers/music_tag_editor_controller.dart`, `lib/widgets/music/music_tag_editor_dialog_host.dart`, `packages/quark_widgets/lib/src/music/music_tag_editor_dialog.dart` | `TagPatch` does not include lyrics (intentionally scoped to short tags capped at `maxTextBytes = 1024`). WAV, WMA, and raw ADTS AAC are read-only (`CanWriteTags` returns false). |
| **Music library index & search** (#2982, #4606) | `music_tracks` table (migration `036_music_library`) + PostgreSQL `music_search` GIN `tsvector` index (`066_music_search`). `libraryLyrics` stays unparsed on `parsed.lyrics`; `IndexTrack` never parses or stores lyrics. | `internal/music/library.go`, `internal/db/migrations/036_music_library.up.sql`, `066_music_search.up.sql`, `sql/queries/music.sql`, [`docs/architecture/music-library.md`](../architecture/music-library.md) | Clean by design — zero lyrics overhead in PostgreSQL or during `music_rescan`. |
| **Audio playback engines** (#4766, #4804) | `MediaKitMusicEngine` (libmpv via `media_kit` on iOS, Android, Linux) streams frequent position updates and supports true gapless playback (`setNext`). `WebMusicEngine` uses HTML5 `<audio>` driven by browser `timeupdate` events (~250 ms cadence). | `lib/services/music_engine.dart`, `media_kit_music_engine.dart`, `music_engine_web.dart`, `lib/controllers/music_player_controller.dart` | Web `timeupdate` cadence (~4 Hz) is great for line-level sync but too coarse for word-by-word karaoke without a client-side clock interpolator. |
| **Now-playing screen & lyrics UI** (#4764, #4767) | `AudioPlayerPage` has a Lyrics toggle (`audio_player_lyrics`) showing `AudioLyricsPanel` -> `MusicLyricsView` below `MusicQueueControls`. `LyricsController` drops stale loads when the queue advances. `MusicLyricsView` highlights active line, centers via `Scrollable.ensureVisible` (300 ms, or instant under `reduceMotionOf`), and seeks on tap with 48 dp targets. | `lib/pages/audio_player_page.dart`, `lib/controllers/lyrics_controller.dart`, `lib/widgets/audio_player/audio_lyrics_panel.dart`, `packages/quark_widgets/lib/src/music/music_lyrics_view.dart`, `packages/quark_widgets/lib/src/models/music_lyric_line.dart` | (1) Manual scrolling is yanked back on the next line change. (2) Fixed `height: 320` scroll box nested inside `AudioPlayerPage`'s `SingleChildScrollView` fights touch scroll on phones and wastes space on desktop. (3) Empty state uses technical jargon (`".lrc"`, `"tags"`). (4) No edit, sync, timing nudge, or clear actions. (5) Linear scan in `_lineAt` (easy to replace with binary search). |
| **Music pages, track menus & Settings** | Track context menus offer Play next, Add to queue, Add to playlist, and Edit info (#5067). `AudioPlayerPage` More menu offers Rename and Trim (#4930). Music settings live under **Settings > Apps** (`SettingsAppsTab`: volume leveling and equalizer). | `lib/pages/music_page.dart`, `music_album_page.dart`, `music_artist_page.dart`, `lib/widgets/music/music_track_list.dart`, `lib/widgets/settings/settings_apps_tab.dart` | Renaming a track in `AudioPlayerPage` (`AudioEditController.rename`) moves only the audio file and leaves a sibling `.lrc`/`.txt` orphaned. |
| **Offline storage & privacy precedent** | Music has no on-device audio file cache yet (only the saved play queue in `SharedPreferences`). Optional external requests (photo map tiles, chat link previews, RSS feeds, followed calendars) are all opt-in and documented in `docs/privacy-policy.md` Section 5. | `lib/services/play_queue_store.dart`, [`docs/design/offline-books.md`](./offline-books.md), [`docs/privacy-policy.md`](../privacy-policy.md) | Home-network offline lyrics work today; airplane-mode offline lyrics await on-device music downloads and need only a tiny companion file beside each downloaded track. |

## 1. Lyric sources and resolution order

### Order the app tries them

When a listener opens lyrics for a track at `<dir>/<stem>.<ext>`, the Quark resolves local sources in one
deterministic order — never touching the network during normal playback:

```mermaid
flowchart TD
    A["Request lyrics for track (dir/song.ext)"] --> B{"1. Sidecar song.lrc or .LRC\n(readable, <= 256 KiB, non-empty)?"}
    B -->|"Yes"| R1["Return lyrics (source: lrc)\nSynced if timestamps present, else plain"]
    B -->|"No"| C{"2. Embedded audio tags\n(bounded <= 16 MiB tag region)?"}
    C -->|"ID3 SYLT (ms)"| R2["Return synced lyrics (source: embedded)"]
    C -->|"ID3 USLT / Vorbis LYRICS /\nMP4 ©lyr / WAV id3 / WMA"| R3["Parse as LRC if timed, else plain\n(source: embedded)"]
    C -->|"None"| D{"3. Sidecar song.txt or .TXT\n(readable, <= 256 KiB, non-empty)?"}
    D -->|"Yes"| R4["Return lyrics (source: txt)\nSynced if LRC timestamps, else plain"]
    D -->|"No"| E["Return lyrics: null\n(Show plain empty state)"]
    E -.->|"Only if admin enabled lookup\nAND person taps 'Find lyrics online'\nAND confirms track details"| F["4. Optional manual lookup\nPreview -> Save locally to step 1 or 2"]
```

### Why sidecar `.lrc` stays ahead of embedded tags (and the alternative)

Two local precedence rules are reasonable, and it is worth being explicit about the trade-off because #4767 already
shipped Order A on `origin/main`:

| Order | Chain | Trade-offs |
| --- | --- | --- |
| **Order A (shipped in #4767, recommended)** | Sidecar `.lrc` -> Embedded (`SYLT`, then `USLT`/`LYRICS`/`©lyr`/`WM/Lyrics`) -> Sidecar `.txt` -> Optional manual lookup | **For:** Matches Plex, Jellyfin, Navidrome, and foobar2000. Dropping a synced `.lrc` file beside an MP3 with plain `USLT` lyrics overrides it immediately without rewriting the audio file; works on read-only USB drives and WAV/WMA files; matches saving user edits to `.lrc` without leaving stale embedded tags in control. **Against:** If a user edits embedded tags outside Quark while forgetting an old `.lrc` beside the file, the old `.lrc` still wins until removed. |
| **Order B (synced-first / embedded-first)** | Embedded synced (`SYLT` or LRC-in-tag) -> Sidecar `.lrc` -> Embedded plain (`USLT`/etc.) -> Sidecar `.txt` -> Optional manual lookup | **For:** Self-contained synced audio tags win over stale sidecars, while a synced `.lrc` still beats plain `USLT`. **Against:** A user cannot override a mistimed embedded `SYLT` frame by dropping a corrected `.lrc` next to a read-only file, and editing lyrics on a track with embedded `SYLT` would have to modify the audio file (or delete `SYLT`) for the edit to take effect. |

**Recommendation: keep Order A.** It is already live in `internal/music/lyrics.go:103-118`, matches what listeners
coming from other self-hosted servers expect, and pairs cleanly with sidecar `.lrc` save-back (Section 3). If the
user explicitly saves lyrics *inside* an audio file while a `.lrc` sidecar exists, the save endpoint removes (trashes)
the superseded sidecar after confirming, so the edit is never shadowed.

### Format coverage and closing today's two tag-reading gaps

| Container / source | Tag / file read | Status on `origin/main` | Needed work |
| --- | --- | --- | --- |
| **Sidecar LRC** | `<stem>.lrc`, `<stem>.LRC` | Shipped (#4767) | Keep. Supports UTF-8 (with/without BOM), UTF-16LE/BE BOM, Latin-1; repeated timestamps `[00:10.00][01:20.00]`; `[offset:ms]`; enhanced `<mm:ss.xx>` stripped cleanly. |
| **MP3 (ID3v2.2/2.3/2.4)** | `SYLT` / `SLT` (millisecond format `0x02`) ahead of `USLT` / `ULT` | Shipped (#4767) | **Gap to close (Ticket 1):** Inspect all `SYLT`/`SYLT_N` and `USLT`/`USLT_N` frames so a track whose first `SYLT` uses MPEG-frame timestamps (`0x01`) or whose first `USLT` is blank still falls back to a valid second frame. |
| **FLAC / Ogg Vorbis / Opus** | `LYRICS`, fallback `UNSYNCEDLYRICS` (Vorbis comments) | Shipped (#4767) | Keep. Already parses LRC timestamps if stored inside `LYRICS`. |
| **M4A / M4B (MP4)** | `©lyr` (`\xa9lyr`) atom inside `moov/udta/meta/ilst` | Shipped (#4767) | Keep. Already parses LRC timestamps if stored inside `©lyr`. |
| **WAV (RIFF)** | Embedded `id3 ` / `ID3 ` chunk (`SYLT` / `USLT`) | Shipped (#4767, `tags_formats.go:844`) | Keep (inherits Ticket 1's multi-frame ID3 improvement). |
| **WMA (ASF)** | `WM/Lyrics` (UTF-16LE string) and `WM/Lyrics_Synchronised` (binary UTF-16LE + ms timestamp records) | **Missing** (`tags_formats.go:110-163`) | **Gap to close (Ticket 1):** Add bounded `WM/Lyrics` and `WM/Lyrics_Synchronised` cases in `asfExtendedTags`, capped by `MaxLyricsBytes`. |
| **Sidecar plain text** | `<stem>.txt`, `<stem>.TXT` | Shipped (#4767) | Keep as lowest-priority local fallback (after embedded tags, so an unrelated `notes.txt` never beats real embedded lyrics, while `<song>.txt` still works for untagged WAV/MP3 files). |

### Security, access control, and decoding bounds

Every path honors Quark's decoding and streaming rules (#2378, #2380, #2382, `AGENTS.md`):

- **Per-file access checks:** `GET /api/v1/music/lyrics` checks `accessutil.Read` on the audio file (answering `404`
  when unreadable or missing, never leaking existence) and checks `accessutil.Read` on every candidate `.lrc`/`.txt`
  sidecar before `Stat` or `Open`.
- **Bounded reads:** Sidecars are checked against `MaxLyricsBytes` (256 KiB) both on `Stat` and via
  `io.LimitReader(f, MaxLyricsBytes+1)`. Embedded tags stay behind `MaxTagBytes` (16 MiB), `budgetReader`,
  `maxBoxes` (4096), and `recover()`. Output is capped at `maxLyricLines` (2000).
- **Zero audio decoding:** Audio payloads are never buffered or decoded on the server.

## 2. Synced-lyrics display, scrolling, and offline behavior

### Fixing the five UX gaps in `MusicLyricsView` and `AudioPlayerPage`

Baseline display shipped in #4767 (`MusicLyricsView` + `AudioLyricsPanel`), but real listening exposes five concrete
friction points:

1. **Stop fighting manual scrolling.** Today `MusicLyricsView.didUpdateWidget` (`music_lyrics_view.dart:97-105`)
   calls `Scrollable.ensureVisible` whenever `_current` changes. If a listener scrolls ahead to read the bridge or
   scrolls back to check a line, the next sung line yanks them right back.
   - **Design:** Attach a `ScrollController` and `NotificationListener<UserScrollNotification>` to `MusicLyricsView`.
     When the user starts dragging or scrolling (`ScrollDirection.forward` or `ScrollDirection.reverse`), enter
     `_userScrolling = true` and pause auto-follow.
   - Show a compact, non-intrusive floating pill at the bottom of the lyrics pane: **Back to current line** (keyed
     `music_lyrics_resume_follow`).
   - Auto-follow resumes immediately when the user taps **Back to current line**, taps any synced line to seek, or
     automatically after **5 seconds** of scroll idle once the song advances (whichever comes first — or stays paused
     until tapped; see design note below: **a 5-second idle resume plus immediate tap-to-resume** handles both quick
     glances ahead and accidental brush touches without stranding the listener).
2. **Escape the 320 px nested scroll trap.** Today `AudioPlayerPage` (`audio_player_page.dart:497-564`) wraps its
   entire body in `SingleChildScrollView` and places `MusicLyricsView(height: 320)` at the bottom. On a phone,
   scrolling lyrics conflicts with scrolling the player; on a laptop or tablet, lyrics sit cramped in a short box under
   the controls.
   - **Phone / narrow viewport (`< 840 dp`):** Tapping **Lyrics** opens a full-height expandable lyrics view (or swaps
     the middle viewport above a compact anchored play/pause + scrubber bar) so the listener gets the full screen for
     lyrics while keeping play/pause and scrubbing one thumb-tap away — no nested scroll view.
   - **Tablet / desktop (`>= 840 dp`):** Tapping **Lyrics** opens a calm side-by-side split view — cover art and
     controls on the left, full-height lyrics on the right — using a package layout widget so both stay visible at
     once.
3. **Sync precision across `MusicEngine` backends.**
   - Replace `_lineAt`'s linear loop (`music_lyrics_view.dart:79-87`) with binary search (`O(log n)`), and keep
     empty timed lines (`[00:45.00]`) rendered as a quiet musical-note pause (`♪`) rather than disappearing.
   - On native platforms (`MediaKitMusicEngine`, libmpv), `stream.position` ticks smoothly and line transitions feel
     instant. On web (`WebMusicEngine`), HTML5 `<audio>` fires `timeupdate` roughly every ~250 ms (~4 Hz). For
     line-level lyrics, 250 ms is well within human reading comfort; word-by-word karaoke (`<mm:ss.xx>`) would jitter
     visibly on web and is intentionally stripped (`stripWordTimes`, `lyrics.go:367`).
   - When the song is before the first timestamp (`_current == -1`), scroll calmly to the top with a subtle muted
     state on all lines rather than jumping abruptly.
4. **Accessibility and reduced motion.**
   - Keep `reduceMotionOf(context)` instant-jump (`Duration.zero` instead of 300 ms ease-out).
   - Keep `kMinInteractiveDimension` (48 dp) minimum tap height on every synced line and all action buttons.
   - Use `QuarkTokens` exclusively (`tokens.primary`, `tokens.foreground`, `tokens.mutedForeground`,
     `tokens.surface`) so contrast clears WCAG AA in light, dark, high-contrast light, and high-contrast dark themes.
   - **Screen readers:** Never wrap the active line in a live-region announcement (`liveRegion: true`), which would
     talk over the music on every sung line. Instead, give each synced line a clear semantic label (`"Jump to 1:24,
     <line text>"`, with `selected: i == _current`) so VoiceOver/TalkBack users can browse and seek on demand.
5. **Plain-language empty state and quiet controls.**
   - Replace `"Put a .lrc file with the same name beside the track, or add lyrics to its tags."` with:
     - Headline: **`No lyrics for this song yet`**
     - Subtext (when writable): **`You can add lyrics yourself and match them to the music.`**
     - Subtext (when read-only): **`No lyrics are saved with this song.`**
     - Buttons (only shown when permitted): **`Add lyrics`** (if `editable`) and **`Find lyrics online`** (only if the
       optional lookup is approved and turned on by the admin).
   - In the lyrics header bar (not crowding the lines), offer a single compact **Edit** icon button (when `editable`)
     so fixing a typo or syncing timing is one tap away.

### Offline behavior (Spotify's offline-lyrics benchmark in #3002)

Issue #3002 points to Spotify's offline-lyrics request (1,673 likes) as the benchmark. There are two kinds of
"offline" for a self-hosted personal cloud, and Quark should be completely honest about both:

- **Offline from the internet (home LAN / Tailscale with WAN down) — works 100% today.** Because lyrics live on the
  Quark itself (inside the audio file or in a `.lrc`/`.txt` file beside it), turning off the household's internet
  connection changes nothing. Lyrics load in a few milliseconds from local storage with zero cloud dependency.
- **Offline away from home (airplane mode / subway, phone disconnected from the Quark).** As audited in
  [`docs/design/offline-books.md`](./offline-books.md), Quark's Music player does **not** have an on-device audio
  download cache yet (only the play queue is saved locally in `SharedPreferences`). A phone in airplane mode cannot
  play a track until offline music downloads ship. When on-device offline music lands, each downloaded track's folder
  in `getApplicationSupportDirectory()` simply stores one companion `lyrics.json` (the normalized `GET
  /api/v1/music/lyrics` payload, typically **2–8 KiB**, capped at `MaxLyricsBytes = 256 KiB` — about **2–4 MiB** for
  500 downloaded songs). `LyricsController` checks the local offline bundle first, so downloaded tracks get instant
  synced lyrics in airplane mode with no extra service or parser in Dart.

## 3. Editing and saving lyrics back

### User flow: two clean modes in plain English

Tapping **Edit** in the lyrics view (or **Edit lyrics** in a track's context menu on `MusicPage`, `MusicAlbumPage`,
`MusicArtistPage`, or `AudioPlayerPage`'s More menu) opens the lyrics editor (`MusicLyricsEditorDialog` on desktop,
full-height bottom sheet on phones). The action is hidden (or disabled with *"You can only view this folder"*) when
the caller lacks `accessutil.Write` on the track.

1. **Write or paste lyrics (default tab: `Text`)**
   - A clean multi-line text field pre-filled with the current lyrics (timestamps hidden in `Text` mode so normal
     editing feels like editing notes, while preserving existing timestamps on untouched lines if the user only fixes
     a word — or editing raw `[mm:ss.xx]` lines if they paste an existing `.lrc` directly, which Quark detects
     automatically).
   - **Clear lyrics** button (destructive confirmation: *"Remove lyrics from this song?"*) when lyrics already exist.
2. **Match timing to the song (second tab: `Sync timing`)**
   - Uses the active `MusicPlayerController` (or starts playing the track paused at `0:00` right inside the editor)
     with a compact play/pause + 5-second skip-back bar at the top.
   - Displays every lyric line in a list with the next line to time highlighted.
   - One large, thumb-friendly **`Mark line`** button (plus `Space` or `Enter` on desktop keyboards) stamps the
     player's current playback position onto the highlighted line and steps to the next line.
   - **`Undo last`** steps back one line and rewinds 3 seconds so a mistimed tap is effortless to fix.
   - **`Shift all timing`** (`Earlier 0.5 s` / `Later 0.5 s` buttons, with live preview of the first timestamp) fixes
     whole-song drift in two taps — the most common problem when lyrics came from a radio edit and the user owns the
     album version. On save, the shift is folded directly into each line's timestamp (clamped at `00:00.00`) so every
     external player reads exact times without depending on LRC `[offset:]` support.

### Where edited lyrics are saved back

Now that #5067 merged pure-Go streaming tag writing (`internal/music/tags_write.go`, `tags_write_formats.go`,
`tags_edit.go`), Quark has three concrete save-back strategies. The trade-off is real and centers on large lossless
files (FLAC) and version history (`internal/versions`):

| Option | Where edits write | Pros | Cons |
| --- | --- | --- | --- |
| **Option W1: Sidecar `.lrc` by default, with optional *"Save inside the audio file"* for supported formats** *(recommended)* | Default writes `<stem>.lrc` (UTF-8, standard `[mm:ss.xx]` if synced, plain lines if unsynced) beside the track via `vfs.Write` after `versions.Store.BeforeSave`. An optional choice in the editor (*"Also save inside the song file"*, shown only when `canEmbed` is true) writes embedded tags via #5067's `RewriteTags` and trashes any old `.lrc`. | (1) Fast and tiny: fixing one typo writes **2–8 KiB** instead of copying a **60 MiB FLAC** and adding a 60 MiB snapshot to `internal/versions`. (2) Works identically for **every** audio format, including WAV, WMA, and raw ADTS AAC. (3) Never touches audio bytes unless the user asks for it. (4) Interoperates directly with Navidrome, Jellyfin, Plex, VLC, and Poweramp. | Adds a visible `<stem>.lrc` file in Files beside the track (same as `cover.jpg` or `.chapters.txt`). Moving a single track outside Quark without moving its `.lrc` detaches them (moving a folder keeps them together). |
| **Option W2: Embedded tags by default via #5067's `RewriteTags`, falling back to `.lrc` for WAV/WMA/ADTS** | Writes MP3 `USLT` (+ optional `SYLT`), FLAC/Ogg/Opus `LYRICS`, M4A/M4B `©lyr` through `RewriteTags` + `BeforeSave`; falls back to `<stem>.lrc` for formats where `CanWriteTags` is false. | No extra `.lrc` files cluttering Files; lyrics travel automatically when copying or renaming a single audio file. | (1) Fixing a lyric typo on a 60 MiB FLAC rewrites 60 MiB on disk **and** stores a 60 MiB version-history snapshot (`BeforeSave(..., Force: true)`). (2) Two different behaviors depending on file extension (`.mp3`/`.flac` embed, `.wav`/`.wma` create `.lrc`). (3) If a `.lrc` already existed beside the file, Order A would shadow the embedded edit unless the `.lrc` is also removed. |
| **Option W3: Sidecar `.lrc` only (never rewrite audio files for lyrics)** | Always writes `<stem>.lrc` beside the track. | Smallest implementation; zero tag-writer changes; zero risk to audio files; zero large snapshots. | Cannot remove or update lyrics embedded inside an MP3/FLAC itself — clearing a `.lrc` would cause old embedded lyrics to reappear unless an explicit "clear embedded" path exists. |

**Recommendation: Option W1.** Defaulting to a sidecar `.lrc` keeps lyric edits instantaneous and cheap on small
home storage, protects version-history disk budgets on FLAC libraries, and works across every audio format. Offering
embedded save-back (and embedded clear) through #5067's proven streaming rewriter gives power users who want
self-contained MP3/FLAC/M4A files a clean path without punishing everyone else with 60 MiB rewrites.

### Extending #5067's streaming tag writer for embedded lyrics (if W1 or W2 is chosen)

`internal/music/tags_write.go` and `tags_write_formats.go` already handle every supported container cleanly without
buffering audio bytes. Extending them for lyrics is well-bounded:

- **Validation boundary:** Keep `TagPatch`'s existing short-text fields capped at `maxTextBytes = 1024`, and validate
  the lyrics field separately against `MaxLyricsBytes` (256 KiB), valid UTF-8, and no embedded NUL bytes.
- **MP3 (`ID3v2.2` / `2.3` / `2.4`):**
  - Write `USLT` (or `ULT` for v2.2): 1-byte encoding (`3` UTF-8 for v2.4; `0` Latin-1 if pure ASCII else `1` UTF-16LE
    with BOM for v2.3/v2.2, matching `encodeID3TextFrame` in `tags_write_formats.go:383`), 3-byte language code
    (preserving the existing `USLT` frame's language code when updating, else `und`), empty NUL-terminated content
    descriptor, and the lyric text (standard `[mm:ss.xx]` lines when synced, plain text when unsynced).
  - **Optional `SYLT` frame for synced MP3:** When synced, Quark can also emit one millisecond-timed `SYLT` frame
    (timestamp format `0x02`, content type `0x01` lyrics, one entry per line with `\n` separators) so strict ID3v2
    players that only read `SYLT` see synced lines too. When saving unsynced lyrics or clearing lyrics, drop all
    existing `USLT`/`ULT`/`SYLT`/`SLT` frames so stale timed lyrics never linger.
- **FLAC / Ogg Vorbis / Opus (`patchVorbisComment`, `tags_write.go:181`):** Drop both `LYRICS` and `UNSYNCEDLYRICS`
  (case-insensitive), then append `LYRICS=<text>` when non-empty.
- **M4A / M4B (`patchMP4Ilst`, `tags_write_formats.go:1124`):** Drop existing `\xa9lyr`, then append
  `buildMP4Box("\xa9lyr", buildMP4DataBox(1, []byte(text)))` when non-empty. `adjustMP4ChunkOffsets` already shifts
  `stco`/`co64` offsets automatically when `moov` precedes `mdat`.
- **Shadowing rule:** Whenever a user saves lyrics **inside** the audio file and a sibling `<stem>.lrc` (or `.txt`
  when saving plain lyrics) exists, the editor explicitly warns (*"Replace the separate lyrics file beside this
  song?"*) and trashes the superseded sidecar via `vfs.Trasher` on commit so Order A never masks the saved embedded
  lyrics.

### Rename, move, and delete lifecycle

- **Moving a folder** already moves audio files and their sibling `.lrc`/`.txt` files together automatically.
- **Renaming a single track in `AudioPlayerPage`** (`AudioEditController.rename`, `lib/controllers/audio_edit_controller.dart:126`):
  check for a matching `<oldStem>.lrc`/`.LRC` (and `.txt`/`.TXT` only if it parses as lyrics? Better: carry `.lrc`/`.LRC`
  automatically when writable and destination does not exist, leaving generic `.txt` alone so unrelated text notes are
  never unexpectedly moved).
- **Clearing lyrics:** Trashing a sidecar `.lrc` goes through `vfs.Trasher` so an accidental clear is recoverable from
  Trash. Clearing embedded lyrics snapshots the audio file through `versions.Store.BeforeSave` first, matching #5067.

### HTTP API shape (`internal/music/routes.go`)

All routes carry Huma OpenAPI 3.1 specs in `routeOps` and matching `/// api:` tags in `lib/services/music_service.dart`.

| Route | Auth & access | Request / response |
| --- | --- | --- |
| `GET /api/v1/music/lyrics?relPath=&serial=` *(extended, additive)* | Signed-in + `accessutil.Read` | Adds `editable` (`bool`: caller has `accessutil.Write` on the track) and `canEmbed` (`bool`: `editable && CanWriteTags(relPath)`) alongside existing `lyrics`. Old clients ignore the new fields. |
| `PUT /api/v1/music/lyrics` *(new)* | Signed-in + `accessutil.Write` | Body: `{serial, relPath, synced, lines: [{timeMs, text}], target?: "sidecar"\|"embedded", removeSidecar?: bool}`. Validates UTF-8, `MaxLyricsBytes`, `maxLyricLines`, monotonic non-negative `timeMs` when `synced`. Snapshots internal-drive target via `versions.Store.BeforeSave`, writes atomically via `vfs.Write`, reindexes track if embedded tags changed, publishes `upload` / `music_library_changed`, and returns `LyricsResponse`. |
| `DELETE /api/v1/music/lyrics?relPath=&serial=&target=` *(new)* | Signed-in + `accessutil.Write` | `target` is `sidecar` (default: trashes sibling `.lrc`), `embedded` (strips embedded lyrics frames via `RewriteTags`), or `all` (both). Returns `204 No Content`. |

## 4. Storage and indexing cost

A key question for home appliances running on 2–4 GiB SBCs and spinning USB drives is whether lyrics should be cached
or full-text indexed in PostgreSQL (`music_tracks` / `066_music_search`).

| Strategy | PostgreSQL footprint (20,000 tracks) | Scan & runtime cost | Verdict |
| --- | --- | --- | --- |
| **On-demand bounded reads only** *(current + recommended)* | **0 bytes** in PostgreSQL; **0 migrations**. `music_tracks` stays ~10 MiB total. | **0 extra `Stat` calls** during `music_rescan`. One track lookup takes 1–2 `Stat` calls + 1 bounded read (`2–8 KiB` for `.lrc`, or `<= MaxTagBytes` tag header), typically `< 5 ms`, peak heap `<= 256 KiB` for sidecar text. | **Choose.** Zero impact on scan speed, RAM, or DB size; files stay the single source of truth. |
| **Add a `has_lyrics` boolean column to `music_tracks`** | ~0 bytes extra per row, but requires a migration pair and `ScannerVersion` bump (forcing a one-time re-read of every track on every device). | Adds **20,000–40,000 extra `Stat` calls** per `music_rescan` (checking `.lrc`/`.txt` beside every track on slow USB drives) and forces `music-indexer` to watch `.lrc`/`.txt` upload/delete/move events — all just to dim a Lyrics icon before the user taps it. | **Skip.** Too much scan and event-wiring complexity for negligible UI benefit. |
| **Store and full-text index lyrics in `music_tracks` (`GIN tsvector`)** | Typical song lyrics are 1.5–4 KiB. Across 20,000 tracks: **~40–80 MiB** table data + **~60–120 MiB** GIN `tsvector` index = **~100–200 MiB** (**10×–20×** the entire existing `music_tracks` table). | Forces reading every `.lrc` and parsing every embedded lyric frame during `music_rescan`; bloats backups (`quark bundle`); and floods song/artist search (`GET /api/v1/music/search`) with noisy word hits (*"love"*, *"night"*, *"time"*). | **Skip in v1.** If *"search by a line you remember"* is ever requested later, build it as a separate opt-in index and a dedicated filter so it never degrades title/artist search or default storage budgets. |

**On-disk cost of user-saved lyrics:**
- Sidecar `.lrc`: **2–8 KiB** per track (~40–160 MiB only if every track in a 20,000-track library had one). Version
  snapshot per edit on internal drive: **~2–8 KiB**.
- Embedded tag rewrite: **+2–8 KiB** inside the audio file, plus **one full-file snapshot** in `internal/versions`
  (5 MiB for an MP3, 40–80 MiB for a FLAC) on the internal drive per edit — another strong reason Option W1 keeps
  sidecar `.lrc` as the default.

## 5. Optional online lookup: license, privacy, and no-phone-home analysis

Issue #3002 specifically asks to evaluate **LRCLIB** (`https://lrclib.net`) — its license, terms, and what a lookup
reveals about a user's library — against Quark's no-phone-home promise.

### Candidate lookup services compared

| Service | Synced `.lrc`? | Software / API license & terms | Content copyright & privacy reality | Verdict |
| --- | --- | --- | --- | --- |
| **LRCLIB** (`lrclib.net`, by `tranxuanthang`) | Yes (`syncedLyrics` + `plainLyrics` + `instrumental`) | Server & client code are **MIT**. Free public API, no API key required; requests a descriptive `User-Agent` header (e.g., `Quark/<version> (https://github.com/autobutler-org/quark)`). Can be self-hosted. | **Important legal caveat:** The *software* is MIT, **not** the lyrics text — lyrics in LRCLIB are user-contributed copyrighted works owned by music publishers and songwriters, without publisher redistribution licenses. Privacy policy logs IP, `User-Agent`, URL/query parameters, and timestamps in access logs; `/api/search` queries are also aggregated for analytics/autocomplete/popular searches. | **Only viable public candidate** if an optional lookup is offered — **requires Elrond's legal sign-off** and strict opt-in + privacy guardrails below. |
| **Self-hosted LRCLIB** (user's own URL) | Yes | MIT server (`tranxuanthang/lrclib`) run by the user | Zero third-party exposure; user controls their own logs and database. | Clean power-user option (fits Option L1 as an overridable URL, or standalone Option L2). |
| **Musixmatch / LyricFind** | Yes (licensed) | Commercial B2B contracts only; per-track/per-MAU fees; require proprietary API keys and attribution; **prohibit local saving/caching** into user files. | Violates offline-first requirement (cannot save `.lrc` locally) and cannot ship inside an open-source self-hosted binary. | **Rejected.** |
| **Genius** | No (plain only) | Terms prohibit scraping and caching lyrics; commercial licensing required. | No synced lyrics, restrictive terms. | **Rejected.** |

### What a lookup reveals about a household's library

Even a single polite HTTPS request to `https://lrclib.net/api/get` reveals concrete data to a third party:

```http
GET /api/get?track_name=The+Chain&artist_name=Fleetwood+Mac&album_name=Rumours&duration=269 HTTP/1.1
Host: lrclib.net
User-Agent: Quark/1.x (https://github.com/autobutler-org/quark)
```

- **Revealed per request:** the household's public WAN IP address (when sent from the Quark) or the phone's IP, the
  fact that the caller runs Quark (`User-Agent`), the timestamp, and the song's title, artist, album, and duration.
- **Logged by LRCLIB:** per LRCLIB's privacy policy, standard server/proxy logs record IP address, `User-Agent`,
  requested URL (including query parameters), and timestamp for operations and rate limiting. In addition,
  `/api/search` queries are aggregated into hit counts for autocomplete and popular-search features — meaning sending a
  private filename or home recording title to `/api/search` could leak private text into public search analytics.
- **Why automatic lookup is completely unacceptable:** Calling any external lyrics server automatically during
  `music_rescan`, on track play, or when tapping **Lyrics** would stream the household's listening history (or entire
  music catalog, plus potentially personal voice memos or untagged recordings) to a third party. That directly breaks
  Quark's core promise in [`docs/privacy-policy.md`](../privacy-policy.md) and #2983.

### Three policy options for sign-off

| Option | Behavior | Risk & fit with Quark |
| --- | --- | --- |
| **Option L0: Strictly offline — no online lookup at all** | Keep Quark 100% local. Users get embedded tags, sidecar `.lrc`/`.txt` files, and the built-in lyrics editor + tap-to-time sync tool (Tickets 1–4). | **Lowest legal and privacy risk.** Matches #2983 (*"No online lookup (Spotifast uses LRCLIB; we do not)"*). Zero new external host in `docs/privacy-policy.md`. Trade-off: users with untagged/lyric-less libraries must paste lyrics or import `.lrc` files themselves. |
| **Option L1: Optional manual LRCLIB lookup, off by default** *(recommended if lookup is wanted)* | Off by default behind an admin switch in **Settings > Apps > Music > Online lyrics search**. Never automatic. Only runs when a person clicks **Find lyrics online** on one song and confirms the exact fields about to be sent. Saves the result locally so future plays are 100% offline. Also lets admins enter a custom compatible server URL. | Matches Quark's existing opt-in precedent in `docs/privacy-policy.md` Section 5 (OpenStreetMap map tiles, followed calendars, RSS feeds — all off until turned on). **Requires Elrond's sign-off** on pointing a built-in toggle at `lrclib.net` given publisher copyright on lyrics content. |
| **Option L2: Bring-your-own lookup URL only (no hardcoded `lrclib.net`)** | Same Settings card and manual per-song workflow as Option L1, except the server URL starts **blank** — Quark never hardcodes or names `lrclib.net` as a built-in default. An admin who runs their own LRCLIB instance (or explicitly types a compatible server URL) enables it. | Avoids shipping a commercial product pre-wired to a third-party lyrics database with unlicensed publisher content, while still giving power users the exact workflow. Trade-off: less approachable for non-technical households. |

### Mandatory privacy and safety guardrails (if Option L1 or L2 is approved)

1. **Two-gate opt-in (off by default):** Admin switch in **Settings > Apps > Music > Online lyrics search** (`settings`
   key `music.lyricsLookup`, defaulting to `enabled: false`), mirroring the admin gate on external photo map tiles in
   `docs/privacy-policy.md`. Even when enabled, **zero background or on-play calls ever happen**.
2. **Pre-send confirmation with editable fields:** Tapping **Find lyrics online** opens a small confirmation sheet
   showing the exact four fields about to leave the home (`Song title`, `Artist`, `Album`, `Length`) and the server
   name, with a plain-language note: *"Quark will send only this song's title, artist, album, and length to find
   lyrics. Your audio file and file name are never sent."* If a track has no real `title` or `artist` tags (for
   example, a voice memo titled only from its filename), the fields start blank so a private filename is **never**
   pre-filled or leaked.
3. **Use `/api/get` exact match, not `/api/search`:** Calling `/api/get` avoids LRCLIB's public popular-search /
   autocomplete query log and matches tightly on `track_name`, `artist_name`, `album_name`, and `duration`.
4. **Preview, then save locally once:** Returned lyrics (preferring `syncedLyrics`, falling back to `plainLyrics`, or
   noting `"This track is marked instrumental"`) appear in a preview pane. Tapping **Save** writes them through
   Ticket 3's local save endpoint (`.lrc` sidecar or embedded tag), so every subsequent play is 100% offline with zero
   network requests.
5. **Server-side bounded fetch:** The Quark server executes the HTTPS `GET` (avoiding browser CORS issues and keeping
   cookies/accounts completely stripped), enforcing:
   - `HTTPS` scheme only (and SSRF host checks matching followed calendars/feeds unless an explicit local URL rule is
     set for self-hosted instances),
   - 5-second request timeout,
   - `io.LimitReader` capped at `MaxLyricsBytes` (256 KiB),
   - no cookies, no auth headers, no Quark serial/account IDs, no raw file paths,
   - no info-level logging of song titles or artist queries in server logs,
   - per-user rate limit so a buggy client cannot spam the upstream server.
6. **Privacy policy update:** Document the opt-in feature clearly in [`docs/privacy-policy.md`](../privacy-policy.md)
   Section 5 ("Optional External Requests") in the same PR that ships the lookup UI.

## 6. Plain wording guide

Household users should never have to decode audio-tag acronyms to read, fix, or sync song lyrics.

| Avoid (technical jargon) | Use instead (plain English) | Where it appears |
| --- | --- | --- |
| *"Put a .lrc file with the same name beside the track, or add lyrics to its tags."* | *"No lyrics for this song yet. You can add lyrics yourself and match them to the music."* | `MusicLyricsView` empty state |
| *"Source: lrc / embedded / txt"* | *"Saved beside this song"* / *"Saved inside this song"* | Lyrics editor subtitle / info |
| *"Write sidecar .lrc"* vs *"Rewrite USLT/SYLT frame"* | *"Save beside this song (recommended)"* vs *"Save inside the song file"* | Lyrics editor save option (if W1 embed toggle is shown) |
| *"Set LRC [offset:] in ms"* | *"Shift all timing"* with **`Earlier 0.5 s`** and **`Later 0.5 s`** | Sync timing editor |
| *"Auto-scroll locked"* | **`Back to current line`** | Floating pill when user scrolls synced lyrics |
| *"Query LRCLIB API"* | **`Find lyrics online`** (and in Settings: *"Online lyrics search — Off by default. When you ask Quark to find lyrics for a song, it sends only that song's title, artist, album, and length to \<service\>."*) | Lyrics empty state / editor & Settings > Apps > Music |

## 7. Deliberately out of scope

- **Word-by-word karaoke highlighting (`<mm:ss.xx>`):** Needs high-frequency client clock interpolation on web (where
  HTML5 `timeupdate` runs at ~4 Hz) and adds visual complexity for minimal benefit over clean line sync. Enhanced LRC
  word tags stay cleanly stripped (`stripWordTimes`).
- **Automatic or bulk library lyrics fetching:** Directly conflicts with Quark's no-phone-home promise and risks
  leaking private filenames and rate-limiting the household's IP.
- **Full-text search inside lyrics (`music_tracks`):** Would add ~100–200 MiB of DB/index overhead at 20,000 tracks
  and degrade title/artist search precision.
- **Uploading or publishing lyrics back to LRCLIB:** Quark is strictly read-only toward any optional external service;
  a household's edits stay on their Quark.
- **On-device offline audio download engine:** Tracked separately from this spike; once offline music lands (mirroring
  [`docs/design/offline-books.md`](./offline-books.md)), lyrics travel along as a tiny companion `lyrics.json` per
  downloaded track.

## 8. Follow-up build tickets

Each ticket is sized for one reviewable PR (or stacked backend + frontend pair per `AGENTS.md`). Sizes are rough
effort bands: **Small** (~0.5–1 day), **Medium** (~1–2 days), **Large** (~2–3 days). Tickets 1–4 are strictly local
and have no external network dependencies; Tickets 5–6 are filed **only** if Option L1 or L2 is approved.

1. **`backend: expand embedded lyrics reading and edit-access flags`** — **Size: Small.**
   Extend `asfExtendedTags` (`internal/music/tags_formats.go`) to read bounded `WM/Lyrics` and
   `WM/Lyrics_Synchronised` tags from WMA files; update `libraryLyrics` (`internal/music/lyrics.go`) to inspect all
   `SYLT`/`SLT` and `USLT`/`ULT` frames rather than stopping at an empty or frame-counted first frame; and add
   additive `editable` (`accessutil.Write`) and `canEmbed` (`editable && CanWriteTags`) fields to
   `GET /api/v1/music/lyrics` with unit and route tests.
   **Difficulty: standard (bounded pure-Go tag parsing, access checks, and Go unit/route tests).**

2. **`frontend: upgrade synced lyrics view, expandable layout, and plain copy`** — **Size: Medium.**
   Update `MusicLyricsView` (`packages/quark_widgets`) to pause auto-follow on manual drag (`UserScrollNotification`)
   with a **Back to current line** pill (resuming on tap, seek, or 5 s scroll idle), replace `_lineAt`'s linear loop
   with binary search, replace technical empty-state copy with plain wording, and audit screen-reader semantics and
   high-contrast tokens. Update `AudioPlayerPage` and `AudioLyricsPanel` so lyrics open in a full-height sheet with
   anchored controls on phones and a side-by-side split on wide viewports (`>= 840 dp`), eliminating the 320 px nested
   scroll box. Update widget gallery entries, regenerated `docs.g.dart`, narrow/wide + reduced-motion tests, and
   `docs/user-journeys/music.md` (JN-MU-013).
   **Difficulty: standard (responsive Flutter layout, scroll-follow ergonomics, accessibility, and gallery tests).**

3. **`backend: save and clear track lyrics (sidecar .lrc and optional embedded tags)`** — **Size: Medium.** Waits for
   Ticket 1; stacked under Ticket 4.
   Add `PUT /api/v1/music/lyrics` and `DELETE /api/v1/music/lyrics` in `internal/music/` enforcing `accessutil.Write`,
   UTF-8 / `MaxLyricsBytes` / `maxLyricLines` bounds, monotonic timestamp checks, `versions.Store.BeforeSave`
   snapshots, atomic `vfs.Write`, and `vfs.Trasher` deletes for sidecar `.lrc` files. If Option W1 or W2 embedded
   save-back is approved, extend `internal/music/tags_write.go` and `tags_write_formats.go` to write MP3 `USLT` (and
   optional `SYLT`), Vorbis/Opus `LYRICS`, and MP4 `©lyr` via the existing streaming rewriter, with safe sidecar
   cleanup so edits are never shadowed. Carry sibling `.lrc` files when `AudioEditController.rename` renames a track.
   **Difficulty: hard (streaming container tag writes, sidecar precedence and shadowing invariants, versioning, and fuzz/unit tests).**

4. **`frontend: lyrics editor and tap-to-time sync tool`** — **Size: Large.** Stacked on Ticket 3.
   Add `MusicService.saveLyrics` / `deleteLyrics` (`/// api:` tags), `LyricsEditorController`, and
   `MusicLyricsEditorDialog` / sheet in `packages/quark_widgets` (with gallery entry and regenerated `docs.g.dart`).
   Support **Text** mode (write/paste plain or `.lrc` lyrics, clear with confirmation) and **Sync timing** mode
   (inline playback controls, **Mark line** button + `Space`/`Enter` shortcut, **Undo last**, and **Earlier 0.5 s** /
   **Later 0.5 s** whole-track timing shift). Wire **Edit** in `AudioLyricsPanel` and **Edit lyrics** in track menus
   (`MusicTrackList`, `AudioPlayerPage`), gated on `editable`. Cover with controller, widget, and keyboard/narrow/wide
   tests, plus a new journey in `docs/user-journeys/music.md`.
   **Difficulty: hard (live playback timing UX, keyboard and touch accessibility, responsive editor layouts, and full test coverage).**

5. **`backend: optional opt-in online lyrics lookup` *(only if Option L1 or L2 is approved)*** — **Size: Medium.**
   Waits for Ticket 3; stacked under Ticket 6.
   Add household setting `music.lyricsLookup` (off by default, optional custom URL) in `pkg/util/settingsutil`,
   admin `GET`/`PUT /api/v1/settings/music-lyrics-lookup`, and `POST /api/v1/music/lyrics/lookup` calling
   `<baseUrl>/api/get` with HTTPS/SSRF validation, 5 s timeout, 256 KiB `io.LimitReader`, descriptive `User-Agent`,
   per-user rate limiting, zero info-level query logging, and refusal when the request lacks explicit song title and
   artist. Add mocked HTTP unit and route tests proving zero outbound requests occur when disabled.
   **Difficulty: standard (SSRF-safe bounded HTTP client, settings persistence, Huma OpenAPI routes, and HTTP tests).**

6. **`frontend: opt-in online lyrics search UI and privacy disclosure` *(only if Option L1 or L2 is approved)*** —
   **Size: Medium.** Stacked on Ticket 5.
   Add the off-by-default **Online lyrics search** admin section under **Settings > Apps > Music** (`SettingsAppsTab`),
   the per-song **Find lyrics online** button in `AudioLyricsPanel` / `MusicLyricsEditorDialog`, the pre-send
   confirmation modal showing the exact editable fields (`Song title`, `Artist`, `Album`, `Length`) before any request
   leaves the Quark, the preview-and-save step writing through Ticket 3, and the corresponding disclosure in
   [`docs/privacy-policy.md`](../privacy-policy.md) Section 5.
   **Difficulty: standard (Settings UI, explicit consent flow, controller wiring, privacy docs, and Flutter tests).**

## 9. Questions waiting for sign-off

1. **Optional online lookup policy and legal call (Elrond, Brandon, and James):** Choose between **Option L0**
   (strictly local-only, no online lookup — matches #2983), **Option L1** (off-by-default admin opt-in + manual
   per-song LRCLIB lookup with pre-send confirmation and local save), or **Option L2** (same opt-in lookup workflow,
   but the admin enters their own compatible server URL with no hardcoded `lrclib.net`).
2. **Default save-back target for edited lyrics (Brandon and James):** Confirm **Option W1** (save sidecar `.lrc` by
   default, with optional *"Save inside the song file"* using #5067's streaming tag writer), **Option W2** (embed
   inside the audio file by default for MP3/FLAC/Ogg/Opus/M4A with `.lrc` fallback for WAV/WMA/AAC), or **Option W3**
   (sidecar `.lrc` only, never rewriting audio files for lyrics).
3. **Precedence when both embedded lyrics and a sidecar `.lrc` exist (Brandon and James):** Confirm keeping #4767's
   shipped order (Order A: `.lrc` -> embedded `SYLT`/`USLT`/`LYRICS`/`©lyr`/`WM/Lyrics` -> `.txt`) so sidecar edits
   and read-only-drive overrides always win, or switch to Order B (embedded synced ahead of `.lrc` ahead of embedded
   plain).
4. **Database and search indexing scope (Brandon):** Confirm keeping zero database migrations and zero lyrics columns
   in `music_tracks` / `idx_music_tracks_search_vector` in v1 (relying on fast on-demand bounded reads).
5. **Writing ID3 `SYLT` alongside `USLT` for synced MP3s (James):** If embedded save-back (W1 or W2) is approved,
   confirm whether writing LRC-formatted text into `USLT` is sufficient or whether Quark should also emit a binary
   millisecond `SYLT` frame for strict ID3v2 players.
