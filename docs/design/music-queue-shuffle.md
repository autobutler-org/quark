# Queue and shuffle behavior in the music player

<!-- cspell:ignore MPRIS Efraimidis Spirakis iTunSMPB Spotifast Navidrome Roon XSPF AVRCP crossfade nexttrack previoustrack seekto seekbackward seekforward playbackutil -->

**Status: Proposed** (`#3000`, part of `#2983`, beside sibling spikes `#2997` and `#3001`). Nothing new in this
design is built yet; this document audits the queue, shuffle, playback engine, lock-screen controls, gapless
playback, playlists, and audiobook integration that have already landed on `origin/main`, specifies the target
queue and shuffle behavior, and breaks the remaining work into numbered follow-up build tickets for owner
sign-off. No app code is changed in this pull request.

## The design in short

When someone plays music on their Quark, queue and shuffle behavior should feel predictable, forgiving, and
respectful of albums — never losing songs they lined up by hand, never repeating tracks three songs later, and
never destroying their music queue because they opened an audiobook.

Five rules hold throughout:

1. **Four clear layers, never muddled.** Every listening session has four distinct parts: **Session history**
   (what just played, powering **Previous**), **Now playing**, the **Manual queue** (**Play next** and **Add to
   queue**, always played in explicit order and never shuffled), and the **Source context** (the album, playlist,
   artist, genre, or library playback started from, labeled by name in the queue sheet).
2. **Honest shuffle with zero immediate repeats.** Default **True shuffle** uses a Fisher-Yates shuffle bag so
   every track in the context plays once before any track repeats, rolls a fresh bag on **Repeat all**
   wrap-around with a boundary guard (never repeating the closing track first), restores the original context
   order anchored on the current track when turned off, and remembers what already played in the current context
   if toggled off and back on. An optional **Fewer repeats** mode weights the bag locally using Quark's existing
   `music_play_history`, and **Album shuffle** shuffles whole albums as intact units in track order.
3. **Separate lanes for music, audiobooks, and podcasts.** Opening an audiobook (or a future podcast) parks the
   music queue untouched instead of clearing hand-queued songs or resetting shuffle. Switching back picks up
   music where it was parked.
4. **One source of truth drives gapless playback and lock-screen controls.** `PlayQueueController.upNext` is the
   sole authority for what `MusicEngine.setNext` prefetches. Every queue mutation, shuffle change, repeat toggle,
   file deletion, or drive disconnect updates `setNext` immediately, bounds libmpv's internal playlist, and keeps
   OS lock-screen / MPRIS controls honest about whether **Next** and **Previous** are available.
5. **Graceful on missing files, unplugged drives, and large libraries.** Deleted files skip cleanly with a
   bounded retry cap and a plain notice; unplugged USB drives mark their tracks temporarily unavailable instead
   of erasing them from the queue; transient network errors pause instead of burning through the queue; and local
   persistence scales to 20,000-track libraries without blowing web `localStorage` quotas.

## What exists today on `origin/main`

When `#3000` was filed, Quark had no persistent music player, no play queue, no playlists, and no native audio
engine. Since then, a large foundation has landed on `origin/main` across `#2983`, `#2984`, `#4371`, `#4764`–
`#4805`, `#4929`–`#4999`, and `#5056`–`#5067`:

| Area | Shipped on `origin/main` | Where it lives |
| --- | --- | --- |
| Play queue & shuffle (`#4770`, `#4779`) | Two-part queue (`_queued` manual list + `_context` list with `_order` and `_position`), Fisher-Yates `_shuffledFrom`, `MusicRepeatMode` (`off`, `all`, `one`), `playFrom`, `playOne`, `playOrdered`, `jumpToContext`, `playNext`, `addToQueue`, `removeQueued`, `clearQueue`, `upNext`, `playingAlbum`, `renamed`, and per-account `SharedPreferences` persistence (`PlayQueueStore`) tagged with SHA-256 of host + session token. | `lib/controllers/play_queue_controller.dart`, `lib/services/play_queue_store.dart`, `packages/quark_widgets/lib/src/models/music_repeat_mode.dart` |
| Persistent player & mini bar (`#4764`) | Singleton `MusicPlayerController` outliving pages, `MusicMiniPlayer` bar above the router, `restartAfter = 3s` Previous rule, ReplayGain leveling (`#4765`, `off`/`track`/`album`/`auto`, attenuation-only), 10-band equalizer (`#4766`), long-audio resume (`>= 20 min` or `.m4b`, `#2984`), sleep timer, and photo-frame `NowPlayingReporter` + `music_command` (`toggle`/`next`, `#4720`, `#4730`). | `lib/controllers/music_player_controller.dart`, `lib/widgets/layout/music_player_bar_host.dart`, `lib/utils/replay_gain.dart`, `internal/music/now_playing.go` |
| Dedicated audio engine & gapless (`#4766`, `#4804`, `#4989`, `#4995`) | `MusicEngine` interface with `MediaKitMusicEngine` (libmpv via `media_kit` + `media_kit_libs_audio` on Android/iOS, system libmpv on Linux, `gapless-audio=weak`, `prefetch-playlist=yes`, `setNext`, `advanced` stream) and `WebMusicEngine` (second `HTMLAudioElement` preload + Web Audio equalizer/limiter). | `lib/services/music_engine.dart`, `lib/services/media_kit_music_engine.dart`, `lib/services/music_engine_web.dart` |
| System & lock-screen controls (`#4768`, `#4802`, `#4994`) | `MediaSession` abstraction backed by `NativeMediaSession` + `MusicAudioHandler` (`audio_service`: Android media notification + foreground service, iOS lock screen + Control Center, Linux MPRIS) and `BrowserMediaSession` (`navigator.mediaSession`). | `lib/services/media_session.dart`, `lib/services/media_session_io.dart`, `lib/services/media_session_web.dart`, `lib/services/music_audio_handler.dart` |
| Queue UI (`#4770`) | `PlayQueueSheet` wrapping `MusicQueueList` (**Now playing**, **Next in queue** with per-row remove + **Clear queue**, **Next up** up to 50 tracks) and `MusicQueueControls` (shuffle, previous, next, repeat). Track context menus offer **Play next** and **Add to queue**. | `lib/widgets/audio_player/play_queue_sheet.dart`, `packages/quark_widgets/lib/src/music/music_queue_list.dart`, `packages/quark_widgets/lib/src/music/music_queue_controls.dart`, `lib/widgets/music/music_track_list.dart` |
| Per-user playlists (`#4371`, `#4984`, `#4985`) | File-backed `.m3u8` playlists at `users/<username>/Playlists/*.m3u8` with relative paths, drag-to-reorder, missing-track preservation, and move rewriting. API: `GET`/`POST`/`PATCH`/`DELETE /api/v0/music/playlists`. | `internal/music/playlists.go`, `internal/music/m3u8.go`, `lib/pages/music_playlist_page.dart`, `lib/controllers/music_playlist_controller.dart` |
| Play history (`#3284`, `#4775`) | Per-user `music_play_history` table (`play_count`, `last_played_at`) recorded via `POST /api/v0/music/plays` after 30 s (or half duration for tracks `< 60 s`) and listed via `GET /api/v0/music/history?sort=recent|most`. | `internal/db/migrations/081_music_play_history.up.sql`, `internal/music/history.go`, `lib/services/play_history_reporter.dart` |
| Audiobooks (`#4931`, `#4932`, `#5056`, `#5057`) | Single-file `.m4b` and folder-based audiobooks via `GET /api/v0/playback/audiobook`, unified chapter bar, account-level resume in `playback_state`, bookmarks, speed up to 3x, and sleep timer (**End of chapter**). | `lib/pages/audiobook_player_page.dart`, `lib/controllers/music_player_controller.dart`, `internal/playback/audiobook.go` |

### Relationship to sibling spikes `#2997` (engine) and `#3001` (playlists)

- **Engine (`#2997`, `#4804`):** Since `#2997` was written, Quark already chose and shipped `MediaKitMusicEngine`
  (libmpv / `media_kit_libs_audio`) for native gapless playback (`#4989`, `#4995`), `WebMusicEngine` for web,
  ReplayGain attenuation (`#4805`), and the 10-band equalizer (`#4999`). The two engine decisions still open in
  `#2997` that touch this spec are **optional crossfade** (must stay off by default and **never** fire between
  consecutive tracks of the same album) and **ReplayGain album-vs-track auto mode** (which reads
  `PlayQueueController.playingAlbum`). Both depend directly on this spec's album-unit contract.
- **Playlists (`#3001`):** Per-user `.m3u8` playlists already exist (`#4371`), which gives **Save queue as
  playlist** and **Add playlist to queue** a working backend API (`POST /api/v0/music/playlists`) with zero new
  server endpoints. When `#3001` later adds smart playlists and M3U/PLS/XSPF/CSV import, any smart playlist
  simply materializes a `List<MusicTrack>` and hands it to `PlayQueueController.playFrom` with
  `ContextKind.smartPlaylist`.

### Gaps found by auditing `origin/main`

1. **No session history stack — `Previous` skips played manual-queue tracks.** `PlayQueueController.next()`
   (`lib/controllers/play_queue_controller.dart:358`) removes `_queued.removeAt(0)` without recording it anywhere.
   When `_fromQueue` is `true`, `previous()` (`play_queue_controller.dart:382`) jumps straight back to
   `_context[_order[_position]]`. If you queued songs Q1 and Q2 and are listening to Q2, pressing **Previous**
   skips Q1 completely and drops back to the earlier context song; once you advance to the next context song
   after Q1, Q1 is unreachable by **Previous**.
2. **Missing queue editing actions.** `MusicQueueList` (`packages/quark_widgets/lib/src/music/music_queue_list.dart:33`)
   supports only removing one queued track and **Clear queue**. There is no drag-to-reorder, no tap-to-jump to a
   queued or upcoming track, no **Undo** after clearing/removing/replacing, and no **Save queue as playlist**.
3. **No source context identity or label.** `PlayQueueController` stores only raw `List<MusicTrack> _context`
   (`play_queue_controller.dart:56`), so `MusicQueueList` shows a generic **"Next up"** heading instead of
   **"Next from Abbey Road"** or **"Next from Road Trip"**.
4. **No album-level or playlist-level queue actions.** `MusicAlbumGrid` (`lib/widgets/music/music_album_grid.dart:49`),
   `MusicAlbumPage` (`lib/pages/music_album_page.dart:118`), and `MusicPlaylistPage`
   (`lib/pages/music_playlist_page.dart:210`) have **Add to playlist**, **Edit info**, and **Play**, but none of
   them offer **Play next**, **Add to queue**, or **Shuffle**.
5. **Shuffle limitations.**
   - Under `repeat == all` with `shuffle == on`, reaching the end of `_order` resets `_position = 0`
     (`play_queue_controller.dart:368`) and replays the **exact same shuffled sequence forever** instead of
     dealing a fresh bag with a boundary guard.
   - There is no **Fewer repeats** (recency-weighted) shuffle mode using `music_play_history`, no **Album
     shuffle** mode (shuffling albums as units), and no **Shuffle all** button on `/music`.
   - Turning shuffle off and immediately back on discards which tracks already played in that session, allowing
     just-heard songs to play again right away.
6. **Audiobooks wipe the user's music queue.** `MusicPlayerController.openAudiobook()`
   (`lib/controllers/music_player_controller.dart:507`) calls `queue.playOrdered(tracks)` on the shared
   `PlayQueueController.instance`, which sets `_shuffle = false` and calls `_queued.clear()`
   (`play_queue_controller.dart:325-326`), destroying the user's active music context and hand-queued tracks.
7. **Large-library persistence blows `SharedPreferences` / web `localStorage` quotas.** `PlayQueueStore.save()`
   (`lib/services/play_queue_store.dart:60`) JSON-encodes every `MusicTrack` in `_context` into a single
   `SharedPreferences` string (`play_queue_context`). A 20,000-track **Songs** shuffle serializes to ~6–7 MB of
   JSON — exceeding the browser's 5 MB `localStorage` limit and silently failing to persist. Music playback
   position is also not persisted locally across restarts.
8. **Deleted files, remote moves, and unplugged drives are not handled live.** `MusicPlayerController._onEvent`
   (`lib/controllers/music_player_controller.dart:405`) listens only to `music_command` and ignores `delete`,
   `move`, `devices_changed`, and `access_changed`. A deleted track or unplugged USB drive stalls playback on an
   error screen (`music_player_controller.dart:798-816`) instead of skipping cleanly or marking drive tracks
   temporarily unavailable.
9. **Lock-screen and gapless rough edges.**
   - `NativeMediaSession.update` (`lib/services/media_session_io.dart:85-91`) always advertises
     `MediaControl.skipToPrevious` and `MediaControl.skipToNext`, even at the end of a non-repeating queue.
   - `MusicAudioHandler` (`lib/services/music_audio_handler.dart:13`) does not wire `setShuffleMode`,
     `setRepeatMode`, `queue`, or `skipToQueueItem` for Android Auto, CarPlay, Bluetooth, or Linux MPRIS.
   - `MediaKitMusicEngine._advance()` (`lib/services/media_kit_music_engine.dart:235`) increments `_index++`
     without pruning earlier entries from libmpv's internal playlist, so long gapless sessions and overnight
     repeat-one grow libmpv's playlist unboundedly.
10. **Duplicate tracks break identity lookups.** `PlayQueueController.playFrom` (`play_queue_controller.dart:304`)
    uses `tracks.indexOf(track)` (object identity, because `MusicTrack` does not override `==`), and
    `MusicPlayerController._onAdvanced()` (`music_player_controller.dart:848`) uses `identical(moved, track)`. A
    playlist or manual queue containing the same song twice cannot disambiguate occurrences by track identity
    alone.

## 1. The queue model

### Four-layer architecture

Every playback lane (`music`, `audiobook`, `podcast`) owns an independent queue state composed of four layers:

```mermaid
flowchart LR
    H["1. Session history<br/>(played entries, capped at 200)<br/>&larr; Previous"] --> N["2. Now playing<br/>(active QueueEntry)"]
    N --> M["3. Manual queue<br/>('Next in queue')<br/>Explicit order, never shuffled"]
    M --> C["4. Source context<br/>('Next from &lt;Name&gt;')<br/>In order or shuffled"]
```

- **Unique `QueueEntry` wrapper:** Every item in history, now playing, manual queue, and context is wrapped in a
  lightweight `QueueEntry` carrying a monotonically increasing local `entryId` (`int`), the `MusicTrack`, an
  optional `albumGroupId` (set when tracks were added together via **Play album next** / **Add album to queue**),
  and `origin` (`QueueOrigin.manual` vs `QueueOrigin.context`). Using `entryId` fixes duplicate-track ambiguity in
  playlists and manual queues, makes drag-to-reorder keys stable, and gives `MusicPlayerController._onAdvanced()`
  an unambiguous match even when the same song repeats in a row.
- **Source context metadata (`QueueContextSource`):** Starting playback attaches a descriptor to the context:
  - `kind`: `album`, `playlist`, `artist`, `genre`, `library`, `search`, `history`, `smartPlaylist`, `files`.
  - `title`: human-readable label (e.g., `"Abbey Road"`, `"Road Trip"`, `"Miles Davis"`, `"Jazz"`, `"All songs"`,
    `"Search: coltrane"`, `"Recently played"`).
  - `id`: stable identifier where one exists (`albumKey`, playlist name, artist name, genre name) so the queue
    sheet header can read **"Next from Abbey Road"** and optionally link back to the source.

### Explicit queue actions

| Action | Entry points | Exact behavior |
| --- | --- | --- |
| **Play (tap a track / album / playlist)** | Songs, Album, Artist, Genre, Playlist, Search, History, Files | Replaces the **Source context** with the list tapped from (`startIndex` = tapped row, or `0` for album/playlist Play), sets **Now playing** to that track, pushes the previous **Now playing** onto **Session history**, and **keeps the Manual queue intact** (matching current `playFrom` and Spotify/Apple Music). Records an undo snapshot. |
| **Play next (single track)** | Track `⋮` menu anywhere | Inserts a new `QueueEntry(origin: manual)` at index `0` of the **Manual queue** (LIFO: tapping **Play next** on A then B plays B first, then A — matching Apple Music, VLC, and current `playNext`). If nothing is playing (`current == null`), starts playing the track immediately instead of leaving the player idle. |
| **Add to queue (single track)** | Track `⋮` menu anywhere | Appends a new `QueueEntry(origin: manual)` to the tail of the **Manual queue** (FIFO). If nothing is playing (`current == null`), starts playing it immediately. |
| **Play album / playlist next** | Album card `⋮`, Album page bar, Playlist page header | Inserts all readable tracks of the album (in `(discNo, trackNo, relPath)` order) or playlist (in playlist order, skipping `missing` tracks) **preserving their internal order** at index `0` of the **Manual queue**, tagged with a shared `albumGroupId` for albums. Shows a snackbar naming the album/playlist (and how many missing tracks were skipped, if any). |
| **Add album / playlist to queue** | Album card `⋮`, Album page bar, Playlist page header | Appends all readable tracks in order to the tail of the **Manual queue** (with shared `albumGroupId` for albums). |
| **Drag to reorder** | Queue sheet (`PlayQueueSheet`) | Supports dragging within **Next in queue** (reorders `_queued`) and dragging an item from **Next from \<Source\>** up into **Next in queue** (promotes that context entry into `_queued` at the drop index and removes it from remaining upcoming context so it does not play twice). Reordering inside **Next from \<Source\>** mutates `_order` for the active playback session without modifying the underlying album or `.m3u8` file on disk. |
| **Tap to jump** | Queue sheet (`PlayQueueSheet`) | Tapping a row in **Next in queue** pushes the current track to **Session history**, discards skipped manual-queue items ahead of the tapped row (matching Spotify/Apple Music; reversible via **Undo**), and plays the tapped item. Tapping a row in **Next from \<Source\>** jumps `_position` to that track in `_order` while keeping the **Manual queue** intact. |
| **Remove from queue** | Queue sheet row button / swipe | Removes one entry from **Next in queue** (or skips/removes one upcoming entry from `_order` in **Next from \<Source\>**). Offers a snackbar **Undo**. |
| **Clear queue** | Queue sheet header action | Empties **Next in queue** only; **Now playing** and **Next from \<Source\>** continue undisturbed (matching `PlayQueueController.clearQueue()`). Shows a snackbar with **Undo**. |
| **Save queue as playlist** | Queue sheet header action | Opens the existing `showPlaylistNameDialog` (`lib/widgets/music/playlist_name_dialog.dart`) and saves `[current, ...queued, ...upcomingRemaining]` (capped at a sensible limit, e.g., 2,000 tracks, with a clear note if truncated) to a new per-user `.m3u8` file via the existing `POST /api/v0/music/playlists` endpoint (`#4371`). Zero new backend API required. |
| **Undo** | Snackbar action (5 s) + Queue sheet Undo button | In-memory ring buffer of the last **10 queue mutations** (clear queue, remove track, replace context, tap-to-jump discard, reorder). Restores the exact previous queue snapshot (`_current`, `_queued`, `_context`, `_order`, `_position`, `_history`) and updates `engine.setNext`. If the current track did not change, playback continues uninterrupted without reloading audio! |

### Session playback history vs server play history

Quark has two distinct histories that serve different jobs and must stay clearly separated:

- **Server play history (`music_play_history`, `#3284`):** Durable PostgreSQL table per account storing
  `play_count` and `last_played_at` once a track crosses 30 s (or half duration for `< 60 s`). Powers the
  **Recently played** and **Most played** strips on `/music/songs` and the optional **Fewer repeats** shuffle
  weighting below.
- **Session playback history (in `PlayQueueController`, new):** An ordered list of `HistoryEntry` records
  (each storing the `QueueEntry` plus the context `_position` it was played at), capped at **200 entries** in
  memory (50 persisted locally).
  - Every time playback moves forward from a non-null `_current` track (via `next()`, gapless advance, `playFrom`,
    or tap-to-jump), the outgoing `_current` is pushed onto `_history`.
  - Pressing **Previous**:
    1. If `player.position > restartAfter` (`3 seconds`), seek to `0:00` of the current track (unchanged).
    2. Else if `_history` is non-empty, pop the most recent `HistoryEntry` and play it. If the track we are
       stepping back *from* came from the manual queue (`origin == manual`), push it back to index `0` of
       `_queued` so pressing **Next** immediately goes back forward to it instead of losing it! If we step back
       from a context track to a manual-queue track, restore `_position` cleanly so advancing forward replays the
       manual track and then resumes the context track.
    3. Else if `_history` is empty (for example, right after starting an album at track 5 or after restarting with
       empty history), fall back to `_position - 1` in `_order` (or `_order.last` when `repeat == all` and
       `_order.length > 1`), matching current `PlayQueueController.previous()`.
    4. Else return `null` and seek to `0:00` (cannot go before the start of a non-repeating queue).
  - The queue sheet can optionally show a collapsible **Recently played (this session)** section above **Now
    playing** (or a toggle tab in the sheet), letting the user see and tap any song they skipped past.

### Separate queues for music, audiobooks, and podcasts (`#3000` Q5)

Today, opening an audiobook via `AudiobookPlayerPage` calls `PlayQueueController.instance.playOrdered(tracks)`,
which overwrites the music context, turns off shuffle, and deletes every hand-queued song.

To fix this cleanly without multiplying audio engines:

- **One `MusicEngine`, multiple `PlaybackLane` queues.** `MusicPlayerController` continues to own one
  `MusicEngine` (only one audio stream plays at a time) and one `MediaSession`, but selects from named queue
  lanes held by a lightweight `PlaybackLaneManager`:
  - `PlaybackLane.music`: full music queue (context, manual queue, shuffle, repeat, session history, undo).
  - `PlaybackLane.audiobook`: strictly ordered chapter/file list (`shuffle` always disabled, no manual queue,
    repeat `off` only, backed by server `playback_state` resume + `AudiobookManifest`).
  - `PlaybackLane.podcast` *(reserved for future podcast playback)*: ordered episode queue (manual "Play next"
    / "Add to queue", per-episode server resume, speed `0.5x–3x`, skip `-15s / +30s`, shuffle disabled by
    default).
- **Switching lanes:**
  1. Opening an audiobook flushes the music lane's local playback position, pauses music, switches `activeLane`
     to `PlaybackLane.audiobook`, and loads the audiobook into its own lane. **The music lane's context, shuffle
     order, repeat mode, manual queue, and position stay intact on disk and in memory.**
  2. Closing the audiobook player stops/pauses the audiobook lane (flushing its server `playback_state` position).
     If the music lane still has a parked queue, the user can tap **Resume music** (or open any music track /
     tap the mini bar when returning to Music) to pick up their music queue exactly where they left it.
  3. Opening a single loose audio file from Files (`open(url, name)`):
     - If `remembersPosition` is true (`.m4b` or duration `>= 20 min`), treat it as the `audiobook` / long-audio
       lane so opening a long voice memo or single-file audiobook never wipes the music queue either!
     - Otherwise, open it in the `music` lane (as a 1-track context, keeping the manual queue intact and pushing
       an undo snapshot so accidental clicks from Files are reversible).
- **UI visibility:** The `MusicQueueControls` row on `AudioPlayerPage` hides **Shuffle** and **Repeat** (or
  shows chapter navigation only) when `activeLane == PlaybackLane.audiobook`, preventing a user from accidentally
  shuffling audiobook chapters (`playOrdered` only prevented it on start; today a user can still tap Shuffle on an
  open folder audiobook in `AudioPlayerPage`!).

## 2. Shuffle semantics people expect

People complain about shuffle in music players for four concrete reasons: (1) hearing the same song again before
the rest of the list has played, (2) hearing the same 50 songs every time they shuffle a 5,000-song library,
(3) hearing three tracks by the same artist back to back, and (4) hitting Shuffle off/on or wrapping around on
Repeat all and losing their place or replaying the exact same order.

### Core shuffle invariants (always true)

1. **No repeats within a pass (shuffle bag).** Shuffling a context of `N` tracks produces a permutation of all
   `N` indices. Every track plays exactly once before any track repeats.
2. **Anchor the playing track.** Turning shuffle on while track `k` is playing puts `k` at `_order[0]` with
   `_position = 0` so the current song keeps playing uninterrupted and does not reappear later in the same pass.
   Starting playback from a track while shuffle is already on does the same.
3. **Never shuffle the manual queue.** Tracks in `_queued` always play first in exact user order; shuffle applies
   only to the **Source context**.
4. **Fresh bag + boundary guard on `Repeat all` wrap-around.** When `_position` reaches `_order.length - 1` and
   advances under `repeat == all` with `shuffle == on`, the queue deals a **fresh** shuffled permutation for pass
   2 rather than looping the identical `_order` forever. To prevent an immediate repeat across the pass boundary:
   - For `N >= 2`, the first track of the new pass is guaranteed `!=` the last track of the previous pass.
   - For `N >= 4` with multiple artists, prefer a first track whose `albumArtist` differs from the previous pass's
     last track (and whose `albumKey` differs when multiple albums exist).
   - For gapless playback, the next pass's first track is pre-generated lazily (stored as `_nextCycleOrder`) as
     soon as playback enters the **last track** of the current pass, so `queue.upNext` is deterministic and
     `MusicEngine.setNext` can prefetch the first track of the next cycle without a gap and without double-shuffling!
5. **Turning shuffle off restores natural order.** Turning shuffle off rebuilds `_order = [0, 1, ..., N - 1]`
   and sets `_position` to the original index of the current context track (or, if currently on a manual-queue
   track, the original index of the last context anchor). `Next` then continues smoothly through the original
   album or playlist order from that point.

### Shuffle modes compared (`#3000` Q1)

| Mode | How it orders the bag | Local data used | Cost on 20,000 tracks | Best for / tradeoffs |
| --- | --- | --- | --- | --- |
| **True shuffle** *(recommended default)* | Uniform Fisher-Yates permutation over all `N` indices, with optional artist-spacing pass on multi-artist contexts. | None (pure `Random`). | `< 2 ms` | Completely unbiased, zero surprises, matches what audiophiles and Navidrome/Roon users demand. Every song gets an equal shot. |
| **Fewer repeats** *(recommended optional mode)* | Recency-weighted permutation without replacement using Efraimidis-Spirakis sampling (`key = u^(1/w)` sorted descending) where each track's weight `w` decays if played recently: `w = 0.1 + 0.9 * (1 - exp(-ageDays / 7))`, and unplayed tracks get `w = 1.0`. | Existing per-user `music_play_history` (`last_played_at`) already served by Quark; zero cloud, zero ML. | `< 10 ms` (single `O(N log N)` sort + 1 history map lookup). | Directly addresses Spotify's Nov 2025 "Fewer Repeats" shift: tracks you heard yesterday sink toward the back of the bag while unplayed or long-unheard library tracks rise to the front, **without ever hiding a track** (still a full bag of all `N` tracks). Needs a lightweight batch fetch of the user's `last_played_at` map when shuffling a large library. |
| **Album shuffle** *(recommended mode / action)* | Groups context tracks by `albumKey`, sorts each album internally by `(discNo, trackNo, relPath)`, shuffles the list of albums as a uniform (or fewer-repeats) bag, and flattens into `_order`. | Track metadata (`albumKey`, `discNo`, `trackNo`) already on `MusicTrack`. | `< 5 ms` | Plays full albums back-to-back in random album order — preserves album pacing, keeps gapless transitions intact, and keeps `playingAlbum == true` for ReplayGain album mode. |

**Lightweight artist-spacing pass (for True shuffle and Fewer repeats):** On multi-artist contexts (`N >= 10` and
at least 3 distinct `albumArtist` values), a single linear `O(N)` pass walks `_order` from index `1` to `N - 1`;
whenever `_order[i]` has the same non-empty `albumArtist` as `_order[i - 1]`, it swaps `_order[i]` with the
nearest forward index `j > i` (within a window of up to 32 tracks) whose `albumArtist` differs from both
`_order[i - 1]` and `_order[i + 1]`. This costs `< 1 ms`, never drops or duplicates a track, and eliminates
distracting back-to-back artist clusters in large library shuffles without feeling "rigged". (Single-album and
single-artist contexts automatically skip this pass.)

### Remembered shuffle order across Off -> On toggles (`#3000` Q1)

A common frustration is accidentally tapping **Shuffle** off and immediately tapping it back on, only to hear
songs you just listened to five minutes ago because the bag reset.

Two clean options:

- **Option R1 — Remember the session's played set within the same context (recommended):** While the user stays
  in the same context, `PlayQueueController` tracks `_playedContextIndices` (the set of original context indices
  already heard in the current pass).
  - Turning shuffle **off** restores natural order `[0..N-1]` anchored at the current track (and keeps
    `_playedContextIndices` plus the saved `_lastShuffleOrder`).
  - Turning shuffle **back on** while still in the same context splits the context into: `[current]` + shuffled
    **unplayed** tracks (`not in _playedContextIndices`) + shuffled **already-played** tracks (at the back). That
    way an accidental off -> on toggle immediately resumes through songs you have **not** heard yet in this
    session, and starting a new context or exhausting the bag clears `_playedContextIndices`.
- **Option R2 — Always deal a fresh bag on every Shuffle On toggle:** Simpler mental model (toggling Shuffle off
  and on is how some people intentionally "re-roll" a shuffle), at the cost of repeating recently played tracks
  after an accidental double-tap.

*Recommendation:* Ship **Option R1** by default, and expose a **Reshuffle** action (or long-press on Shuffle) if
someone explicitly wants to re-roll a fresh bag mid-session. Owner sign-off is requested in Open Questions.

## 3. Repeat modes

`MusicRepeatMode` keeps its three clear states (`off`, `all`, `one`), cycled `off -> all -> one -> off`:

| Repeat mode | Track ends naturally (`ended: true`) | User taps **Next** (`ended: false`) | User taps **Previous** (`position <= 3s`) | `upNext` (gapless prefetch) | Manual queue interaction |
| --- | --- | --- | --- | --- | --- |
| **`off`** | Plays next manual-queue track, else next context track, else stops at end of last track (remains paused at end, `current` stays on last track). | Same as natural end; **Next** button is disabled when `!hasNext`. | Pops session history (or `_position - 1`); at start with empty history, seeks to `0:00`. | First manual track, else next context track, else `null`. | Drained once in order, then context resumes. |
| **`all`** | Plays next manual-queue track, else next context track, else wraps to start of context (dealing a fresh boundary-guarded bag if `shuffle == on`). | Same as natural end; **Next** is always enabled when context or manual queue is non-empty (for `N == 1` with empty manual queue, restarts the single track). | Pops session history; when history is empty at `_position == 0`, wraps to `_order.last` (when `N > 1`). | First manual track, else next context track, else first track of next cycle (`_nextCycleOrder.first` if shuffled, else `_order.first`). | **Manual queue is consumed once and does NOT loop** under `repeat == all`; only the source context wraps. |
| **`one`** | Replays the **current track** from `0:00` (even if it came from the manual queue) and resets `PlayHistoryReporter` so repeat plays can count. | Advances to next manual-queue track, else next context track; disabled at the end of the context (see rule below). | If `position > 3s`, restarts current track; if `<= 3s`, goes to previous track (not trapped on the repeating track). | Returns `_current` so native libmpv loops without a gap! | While `repeat == one` is active, a queued track repeats until the user presses **Next** or changes repeat mode; pressing **Next** moves on to the next queued/context track. |

**Two subtle `repeat == one` edge cases to pin down:**

1. **Does manual **Next** keep `repeat == one` or drop it to `repeat == all`?**
   - Current Quark (`play_queue_controller.dart:356`), Apple Music, and VLC **keep `repeat == one`** on the new
     track (predictable: the repeat toggle never changes behind your back).
   - Spotify drops `repeat == one` to `repeat == all` when you manually skip.
   - *Recommendation:* Keep Quark's current behavior (**keep `repeat == one`** — toggles only change when the user
     toggles them), flagged in Open Questions for owner confirmation.
2. **Manual **Next** at the last track while `repeat == one`:** Today `hasNext` (`play_queue_controller.dart:245`)
   returns `false` on the last track when `repeat == one` (since only `repeat == all` wraps). That is clean and
   consistent: **Next** is disabled on the last track when `repeat` is `off` or `one`, and enabled on `all`.
3. **Single-track context (`N == 1`):** Under `repeat == all` or `repeat == one`, natural end replays the single
   track without a gap; under `repeat == off`, natural end stops cleanly and `hasNext` is `false`.

## 4. Albums as units

Music libraries on home servers are heavily album-centric (classical works, live concerts, concept albums, gapless
electronic LPs). Treating albums as first-class units closes three gaps at once:

### Album queue actions

Add **Play next** and **Add to queue** to:

- `AlbumGridTile` (`packages/quark_widgets/lib/src/music/album_grid_tile.dart`) and `MusicAlbumGrid`
  (`lib/widgets/music/music_album_grid.dart`) — in the album card's `⋮` menu alongside **Add to playlist** and
  **Edit info**.
- `MusicAlbumPage` (`lib/pages/music_album_page.dart`) — in the page header/overflow menu, plus **Play** and
  **Shuffle** buttons in an album header (matching `MusicPlaylistHeader`).
- `MusicPlaylistPage` (`lib/pages/music_playlist_page.dart`) — add **Shuffle**, **Play next**, and **Add to
  queue** beside **Play**, **Rename**, and **Delete** (automatically skipping `missing` entries).

When adding an album from `MusicAlbumGrid` (where only `MusicAlbum` summary is loaded), the client fetches
`MusicService.listAlbumTracks(album.key)` (already sorted by `discNo`, `trackNo`, `relPath`) and inserts the
whole list atomically in one `PlayQueueController.playAllNext(tracks, albumGroupId: ...)` or
`addAllToQueue(tracks, albumGroupId: ...)` call, emitting one listener notification and one undo snapshot.

### Album shuffle mode

On **Songs**, **Albums**, **Artist**, and **Genre** views, users can start **Album shuffle** (in addition to
standard track shuffle):

1. Group the context's tracks by `albumKey`.
2. Tracks with a non-empty `albumKey` form one album unit each, ordered internally by `(discNo, trackNo, relPath)`.
3. Tracks with an empty `albumKey` (untagged loose singles) become 1-track units by default so nothing in the
   library is silently omitted (alternatively, excluded from album shuffle — see Open Questions).
4. Shuffle the list of album units using the active bag algorithm (True shuffle or Fewer repeats, where an album's
   recency is the most recent `last_played_at` among its tracks), keeping the currently playing album first if
   toggled mid-album (starting from the current track through the rest of that album, then moving to the next
   shuffled album!).
5. Flatten the shuffled album units into `_order`.
6. **Next** and **Previous** still step track-by-track (never trapping the user inside a 20-track album), while
   turning shuffle **off** restores normal linear order anchored on the current track.

### Album-aware ReplayGain and crossfade contract (`#2997`, `#4765`)

Today `PlayQueueController.playingAlbum` (`play_queue_controller.dart:256`) returns `false` whenever `_fromQueue`
or `_shuffle` is `true`. That breaks album leveling in two real cases: **Album shuffle** and **Add album to
queue**.

Update the helper contract on `PlayQueueController` to two clear predicates:

- **`isConsecutiveAlbumTransition(QueueEntry a, QueueEntry b)`:** `true` iff:
  1. `a.track.albumKey` is non-empty and equals `b.track.albumKey`, AND
  2. Either both entries came from the **same context** in sequential mode or **Album shuffle** mode (not track
     shuffle), OR both entries share the same non-null `albumGroupId` (added together via **Play album next** /
     **Add album to queue**).
- **`playingAlbum`:** `true` when `isConsecutiveAlbumTransition(prev, current)` or
  `isConsecutiveAlbumTransition(current, upNext)` is `true` (so an album played in order, an album played inside
  **Album shuffle**, and an album queued as a unit all receive `ReplayGainMode.auto` **album gain** — while track
  shuffle and individual hand-queued songs still receive **track gain**).
- **Future crossfade (`#2997`):** When crossfade is later implemented on `MusicEngine`, `MusicPlayerController`
  passes `crossfade: !queue.isConsecutiveAlbumTransition(current, upNext)` alongside `setNext`, guaranteeing
  crossfade **never** bleeds across consecutive tracks of an album (even during album shuffle or queued albums).

## 5. What survives app restart (and cross-device sync)

### Local persistence v2 (surviving restart on this device)

Today `PlayQueueStore` (`lib/services/play_queue_store.dart`) persists two JSON strings in `SharedPreferences`:
`play_queue_state` and `play_queue_context`. It survives restart paused on the current track with its manual
queue, shuffle order, and repeat mode — but has three concrete shortcomings:

1. **Web `localStorage` 5 MB overflow on large libraries:** Shuffling a 20,000-track library writes ~6–7 MB of
   full `MusicTrack` JSON into `play_queue_context`, hitting browser quota errors and losing the queue on reload.
2. **Music playback position resets to `0:00` on restart:** Unlike audiobooks (`playback_state` on the server),
   pausing a 12-minute prog-rock track or live DJ mix and reopening the app resets it to `0:00`.
3. **Single-lane schema:** Cannot store parked music state alongside an active audiobook, nor source context
   labels, shuffle mode (`true` / `fewerRepeats` / `album`), played-set memory, or session history.

#### Proposed local persistence format (`schemaVersion: 2`)

| What is saved locally | Where & when | Notes |
| --- | --- | --- |
| Account owner tag (`sha256(activeHost + "\n" + sessionToken)`) | In every saved blob; checked before any read | Unchanged ironclad isolation (`#4764`): signing out, switching accounts, or switching Quark deletes all saved queue files/keys immediately. Never stores the raw token. |
| Active lane + per-lane state (`music`, `audiobook`, `podcast`) | Written on queue mutation (`state` key) | Stores `current` entry, `position` index, `fromQueue`, `shuffleMode` (`off`, `trueShuffle`, `fewerRepeats`, `album`), `repeat`, `queued` entries, `source` (`kind`, `title`, `id`), `playedIndices`, last 50 `history` entries, and `resumePositionMs` for the current track. |
| `resumePositionMs` (music lane) | Saved locally on **pause**, **app background / lifecycle inactive**, and every **15 s** while playing a track `>= 3 min` | Purely device-local (no server writes for music). On cold restart, the app restores **paused** at `resumePositionMs` (never auto-playing audio on boot); seeking or pressing **Next** resets it to `0`. |
| Compact context storage (`context` store) | Written only when context or shuffle order changes | Compact JSON array format: store a columnar/compact tuple per track (`[serial, relPath, title, artist, album, albumKey, durationMs, hasCover]`) instead of repeating 13 object key names 20,000 times (~60% smaller: ~1.8 MB vs ~6.5 MB for 20,000 tracks). On native platforms (Android/iOS/Linux/macOS), move `play_queue_context` out of `SharedPreferences` into an atomic app-support file (`<appSupport>/play_queue_context.json` via write-temp + rename), keeping `SharedPreferences` tiny. On web, use IndexedDB (or cap inline `localStorage` context at 5,000 tracks with a compact fallback to re-fetch from `source` descriptor if larger). |
| Backward compatibility | On `restore()` | Reads `schemaVersion: 1` (existing `origin/main` format with no `schemaVersion` field) cleanly into the `music` lane and upgrades on next write. Any corrupt payload is logged, wiped, and starts clean. |

### Cross-device queue handoff (`#3000` Q4) — options considered

Issue `#3000` asks whether the queue should follow the user across devices (for example, starting an album or
manual queue on a laptop at home and continuing on a phone in the car).

| Option | How it works | Effort | Pros | Risks / downsides |
| --- | --- | --- | --- | --- |
| **Option S1: Device-local only** *(status quo + v2 upgrades)* | Queue lives strictly on each device; only `music_play_history`, `.m3u8` playlists, `playback_state` (audiobooks/videos), and ephemeral `NowPlayingStore` (photo frames) touch the Quark. | **S** (local only) | Zero server load, zero conflict states when two devices are open (phone in pocket + desktop browser), works completely offline, simplest privacy model. | Users who switch from desktop to phone must manually re-pick their album/playlist or save the queue as a playlist first. |
| **Option S2: Server snapshot with explicit "Continue on this device" pull** *(recommended if cross-device is wanted)* | Add one small PostgreSQL table `music_queue_snapshots (user_id, lane, device_id, device_label, updated_at, payload_jsonb)` (1 row per account per lane; payload capped at e.g. 512 KiB / 2,000 track refs `(serial, relPath)` + order + manual queue + position). Devices push snapshots debounced (on pause, background, or every 30 s while playing) via `PUT /api/v0/music/queue`. Another device **never auto-hijacks** playback; instead, opening Music or the Queue sheet when a newer snapshot exists from another device offers a quiet banner: **"Continue listening from Brandon's iPhone (12 tracks)"** with one tap to pull it. | **M** (1 migration, 2 endpoints, 1 banner + hydration) | Gives true cross-device continuity without ever fighting two active players, works offline (local queue stays primary; pull happens when reachable), respects per-user access checks on hydration, and fits Quark's self-hosted architecture with ~50 KB per user. | Adds a server table (`AGENTS.md` treats DB tables conservatively) and requires resolving track metadata from `music_tracks` on pull. |
| **Option S3: Live multi-device real-time sync / Connect** | Push every queue edit, play/pause, and seek over WebSocket (`eventbus`) to all devices simultaneously, designating one "active output device". | **L–XL** | Spotify Connect feel. | High complexity, split-brain conflicts when phones sleep/disconnect, battery wake-ups on mobile, and unnecessary for a single-user device-local player (photo frame remote control `#4730` already handles living-room control). |

**Recommendation:** Land **Option S1** (local v2 persistence + **Save queue as playlist**) first in the core
queue tickets so every single-device gap is solved cleanly with zero DB migrations, and treat **Option S2**
(explicit pull-to-continue snapshot) as a separate opt-in follow-up ticket if Brandon and James want cross-device
queue handoff.

## 6. Interaction with lock-screen controls and gapless playback

### Lock-screen, notification, headset, and MPRIS controls

Every OS surface (`Android` media notification + lock screen + Android Auto, `iOS` lock screen + Control Center +
CarPlay, `Linux` MPRIS over D-Bus, `Web` Media Session API + hardware media keys, and Bluetooth AVRCP headsets)
routes through `MediaSession` -> `MusicPlayerController` -> `PlayQueueController`:

```mermaid
sequenceDiagram
    participant OS as Lock screen / Headset / MPRIS
    participant H as MusicAudioHandler / MediaSession
    participant P as MusicPlayerController
    participant Q as PlayQueueController
    participant E as MusicEngine (libmpv / Web)

    OS->>H: skipToNext()
    H->>P: actions.next()
    P->>Q: next(ended: false)
    Q-->>P: nextEntry (updates upNext)
    P->>E: load(nextEntry) + play()
    P->>E: setNext(queue.upNext)
    P->>H: update(track, playing, hasNext, hasPrevious, shuffle, repeat)
    H-->>OS: updated MediaItem + PlaybackState + controls
```

Specific rules to enforce:

1. **Honest button availability:** Extend `MediaSession.update(...)` with `bool hasNext`, `bool hasPrevious`,
   `bool shuffle`, and `MusicRepeatMode repeat`.
   - On `NativeMediaSession` (`lib/services/media_session_io.dart`), omit `MediaControl.skipToNext` (or leave
     `MediaAction.skipToNext` out of `systemActions`) when `!hasNext`, so the lock screen does not show a dead
     **Next** button at the end of an album with Repeat off.
   - Keep `MediaControl.skipToPrevious` active whenever `hasPrevious || position > restartAfter` (so tapping
     Previous mid-song on a single track still restarts at `0:00`).
   - On `BrowserMediaSession` (`lib/services/media_session_web.dart`), clear the `'nexttrack'` action handler when
     `!hasNext` and re-register it when `hasNext` becomes `true`.
2. **OS shuffle, repeat, and queue hooks (`MusicAudioHandler`):**
   - Implement `setShuffleMode(AudioServiceShuffleMode)` and `setRepeatMode(AudioServiceRepeatMode)` on
     `MusicAudioHandler` so Linux MPRIS (`LoopStatus`, `Shuffle`), Android Auto, and Bluetooth controllers stay
     in sync with `PlayQueueController`.
   - Publish a bounded `handler.queue` window (current track + manual queue + next 20 upcoming context tracks,
     updated on queue changes) and wire `skipToQueueItem(int index)` so CarPlay / Android Auto / MPRIS clients
     can inspect and jump in the queue.
3. **Headset double-tap Previous:** Bluetooth headphones send `skipToPrevious`. The existing `restartAfter = 3s`
   threshold (`music_player_controller.dart:168`) means a single press past 3 s restarts the current song, and a
   second press within 3 s pops **Session history** to the previous song (including previously played manual-queue
   songs).
4. **Lane-aware controls:** When `activeLane == PlaybackLane.audiobook`, `skips: true` continues to expose `-15s`
   and `+30s` on lock screens and disables shuffle/repeat controls; when `activeLane == PlaybackLane.music`,
   `skips: false` exposes standard Previous / Play-Pause / Next.
5. **Cold-start restraint:** After an app restart, `PlayQueueController.restore()` populates the mini player bar
   paused **without** calling `_session.update(...)` until the user explicitly presses Play, so opening Quark to
   check Calendar or Photos never hijacks the OS lock screen from another audio app.
6. **Photo-frame commands (`#4730`):** `MusicPlayerController._onEvent` continues to accept `toggle` and `next`
   only when the command matches the loaded track and `queue.hasNext` holds.

### Gapless playback (`MusicEngine.setNext`, `MediaKitMusicEngine`, `WebMusicEngine`)

Quark's native gapless pipeline (`#4804`, `#4995`) already works via `PlayQueueController.upNext` ->
`MusicPlayerController._queueNext()` -> `MusicEngine.setNext(url)`. Five invariants keep queue and shuffle
tightly aligned with gapless playback:

1. **Single source of truth (`upNext`):** Every state mutation that can alter what plays next — `playNext`,
   `addToQueue`, `playAllNext`, `addAllToQueue`, `removeQueued`, `reorder`, `clearQueue`, `undo`,
   `toggleShuffle`, `setShuffleMode`, `cycleRepeat`, live `delete` pruning, and `devices_changed` unavailability
   — notifies `MusicPlayerController._onQueueChanged()`, which recomputes `queue.upNext` and calls
   `engine.setNext(url)` immediately (and starts `_fetchGain(next)` early for ReplayGain).
2. **Pre-computed next cycle on `Repeat all` + `Shuffle`:** When playback reaches the final track of a shuffled
   context under `repeat == all`, `PlayQueueController` prepares `_nextCycleOrder` (a fresh boundary-guarded
   permutation) immediately so `upNext` returns `_context[_nextCycleOrder.first]` stably. `MediaKitMusicEngine`
   then prefetches the first track of pass 2 and transitions into it without a gap; when `next(ended: true)` runs,
   `_order` swaps to `_nextCycleOrder` with zero mismatch.
3. **Mid-handoff race guard:** In `MediaKitMusicEngine`, once libmpv's playlist index moves to `_index + 1`
   (`_advancing != null`), `setNext()` intentionally ignores replacements because the transition is already in
   flight (`media_kit_music_engine.dart:196`). When `_onAdvanced()` fires milliseconds later,
   `MusicPlayerController` checks `moved.entryId == prefetched.entryId` (replacing `identical(moved, track)` so
   duplicate tracks in a queue are also distinguished accurately). If the user tapped **Play next** or **Clear
   queue** during that tiny handoff window, `moved.entryId != prefetched.entryId` triggers `_play(moved)` so the
   user's edit always wins.
4. **Bound libmpv's internal playlist memory:** Today `MediaKitMusicEngine._advance()` (`media_kit_music_engine.dart:235`)
   increments `_index++` forever without removing played entries behind `_index`. On an 8-hour shuffle or
   overnight **Repeat one**, libmpv's playlist grows unboundedly. Fix: after `_advance()`, if `_index > 1`, call
   `player.remove(0)` and decrement `_index--`, keeping at most 2–3 entries in libmpv's playlist at all times.
5. **Sleep timer and Web behavior:**
   - When `_sleepAt != null` (**End of chapter** on audiobooks), `_queueNext()` passes `null` to `setNext` so
     playback stops cleanly at the chapter boundary instead of prefetching the next file (existing behavior,
     preserved).
   - On `WebMusicEngine`, `setNext` preloads the next track into a second `HTMLAudioElement` (`music_engine_web.dart:160`).
     Because HTML `<audio>` cannot schedule sample-accurate transitions or trim encoder padding, web keeps its
     short preload-and-swap gap while obeying the exact same `upNext` invalidation and race-guard rules.

## 7. Edge cases

Every edge case below follows one rule: **never loop forever, never silently eat a user's queue because a USB
drive was unplugged, and never blame the audio codec for a missing file or network drop.**

| Edge case | Detection path | Exact behavior |
| --- | --- | --- |
| **File deleted on Quark (upcoming or queued)** | Live `delete` event on `EventsService` (matching `deviceSerial` + `path`, or folder prefix) | Prune matching entries from `_queued`, `_context`/`_order`, and `_history` (adjusting `_position` and `_playedContextIndices` so playback stays on `_current`). If `upNext` changed, immediately call `_queueNext()` so libmpv drops the deleted file before the current track finishes. |
| **File deleted while currently playing** | `delete` event matching `_current`, or HTTP `404` on load / gapless `_failAdvance` | If audio is already buffered in memory, let it finish (or stop cleanly if read fails). When moving to a deleted track fails with HTTP `404` (`MediaUpstreamException(404)`), remove it from the queue, show a non-blocking snackbar (`"Skipped '<title>' — file no longer exists"`), and automatically advance to the next playable track. |
| **Consecutive broken/deleted tracks (skip-storm guard)** | Counter `_consecutiveFailures` in `MusicPlayerController` (reset to `0` on any successful load/play) | Auto-skip at most **5 consecutive** `404`/`403` failures; on the 6th failure (or if the queue runs out of playable tracks), stop auto-skipping, stay paused, and show `"Several songs in your queue are missing"` with a **Clear unavailable** action. Prevents tight network loops if an entire folder was deleted. |
| **USB drive unplugged / removed** | `devices_changed` event on `EventsService`, or HTTP `404`/`503` for a track with `serial != ''` whose drive is absent from `GET /api/v0/storage/devices` | **Do NOT delete these tracks from the queue!** Add `serial` to `_unavailableSerials` on `PlayQueueController`. Tracks on that drive stay visible in `PlayQueueSheet` grayed out with a **"Drive disconnected"** badge, are skipped by `upNext` and `next()`, and **automatically become playable again** when `devices_changed` reports the drive reconnected. If the currently playing track is on the unplugged drive, pause cleanly with `"Drive disconnected — plug it back in to keep listening"` (or skip to the next available internal-drive track with a snackbar if one exists; see Open Questions). |
| **File renamed or moved (in Files or from another device)** | Live `move` event on `EventsService` (`deviceSerial`, `path`, `newPath`, including folder moves!) | Wire `MusicPlayerController._onEvent` to call `queue.renamed(...)` (extended to handle folder-prefix moves as well as single-file moves, updating `_context`, `_queued`, `_history`, and `_current`). If `_current` moved, seamlessly reload at the current position (reusing `#4930`'s `MusicPlayerController.renamed` path); if `upNext` moved, re-run `_queueNext()`. |
| **Access revoked (`403` / `access_changed`)** | HTTP `403` on load or `access_changed` event | Treat the track like an unreadable/missing track for this account: prune from queue, show `"Skipped '<title>' — you no longer have access"`, and advance (subject to the 5-failure skip guard). |
| **Session expired (`401`) or account / Quark switch** | `401` / `AppSettings` host or token change | Existing ironclad rule (`play_queue_controller.dart:72`): stop playback immediately, clear `MediaSession` and `NowPlayingReporter`, drop **all** lanes, and delete persisted queue storage. |
| **Transient network drop / Quark unreachable** | `SocketException`, TLS/tunnel timeout, HTTP `502`/`504`, `MusicLoadException` with no `404`/`403` | **Never auto-skip!** Pause playback, keep `_current` and the entire queue intact, and show `"Can't reach your Quark — tap Play to try again"`. Auto-skipping on offline errors would burn through and ruin the user's queue in a subway tunnel. |
| **Duplicate tracks in a playlist or manual queue** | Same `(serial, relPath)` appearing 2+ times | Each occurrence gets its own unique `entryId`. `playFrom(tracks, startIndex: i)` anchors on exact index `i` (not `tracks.indexOf(track)`). Removing or reordering one copy leaves the other untouched. |
| **Empty or 1-track context** | `tracks.isEmpty` or `tracks.length == 1` | `playFrom([], ...)` is a safe no-op. A 1-track context allows `playNext`/`addToQueue`, disables `Next` under `repeat == off` and `one`, and loops under `repeat == all` and `one` on natural end. |
| **App restart with stale saved queue** | Cold boot `restore()` | Restores immediately from local store (paused, zero startup network blocking). When the user presses Play or opens the Queue sheet, any `404` or unplugged-drive serial follows the exact rules above. |
| **Corrupted or oversized local store** | JSON parse error, out-of-range index, or `QuotaExceededError` | Log warning, clear corrupted blob, start with an empty queue rather than crashing startup. On web `QuotaExceededError`, fall back to persisting current + manual queue + capped context window (500 tracks) so the user's queue still survives reload. |

## 8. Test table of behaviors

Every row maps directly to unit tests (`test/controllers/play_queue_controller_test.dart`,
`test/controllers/music_player_controller_test.dart`, `test/services/media_kit_music_engine_test.dart`,
`test/services/media_session_test.dart`) or widget tests (`packages/quark_widgets/test/music/music_queue_list_test.dart`):

| ID | Area | Initial state | Action | Expected result |
| --- | --- | --- | --- | --- |
| **T-01** | Manual queue (LIFO vs FIFO) | Playing `A` from `[A, B, C]` | `playNext(X)`, `playNext(Y)`, `addToQueue(Z)` | `queued` is `[Y, X, Z]`; `next()` yields `Y`, `X`, `Z`, then `B`, `C`. |
| **T-02** | Play album next | Playing `A` from `[A, B]`; `queued = [Q1]` | `playAllNext([Alb1, Alb2, Alb3], albumGroupId: 'g1')` | `queued` is `[Alb1, Alb2, Alb3, Q1]` (album's internal order preserved ahead of `Q1`). |
| **T-03** | Add album to queue | Playing `A`; `queued = [Q1]` | `addAllToQueue([Alb1, Alb2], albumGroupId: 'g1')` | `queued` is `[Q1, Alb1, Alb2]`. |
| **T-04** | New context preserves manual queue | Playing `A` from Album 1; `queued = [Q1, Q2]` | `playFrom(Album 2, startIndex: 0)` | `current` is `Album 2[0]`, `source.title` is `"Album 2"`, `queued` is still `[Q1, Q2]`, `A` pushed to `history`. |
| **T-05** | Queue reorder (within manual) | `queued = [Q1, Q2, Q3]` | Drag `Q3` to index `0` | `queued` is `[Q3, Q1, Q2]`; `upNext` updates immediately to `Q3`; `engine.setNext` called with `Q3`. |
| **T-06** | Promote upcoming to manual | `queued = [Q1]`, `upcoming = [B, C, D]` | Drag `C` from upcoming to `queued[1]` | `queued` is `[Q1, C]`, `upcoming` is `[B, D]` (`C` removed from remaining context so it does not play twice). |
| **T-07** | Tap to jump in manual queue | Playing `A`; `queued = [Q1, Q2, Q3]` | Tap `Q2` in queue sheet | `current` becomes `Q2`, `A` pushed to `history`, `queued` becomes `[Q3]`; Undo restores `A` + `[Q1, Q2, Q3]`. |
| **T-08** | Clear queue + Undo | Playing `A`; `queued = [Q1, Q2]`; `upcoming = [B]` | `clearQueue()`, then `undo()` | After clear: `queued = []`, `A` keeps playing without reload, `upNext = B`. After undo: `queued = [Q1, Q2]`, `upNext = Q1`, `A` still plays uninterrupted. |
| **T-09** | Duplicate tracks in playlist | Playlist `[A, B, A, C]` | `playFrom(playlist, startIndex: 2)` | `current` is index `2` (`A`), `upcoming` is `[C]` (not `[B, A, C]`), and each `A` has a distinct `entryId`. |
| **T-10** | Save queue as playlist | Playing `A`; `queued = [Q1]`; `upcoming = [B, C]` | Save queue as `"Night Mix"` | Calls `POST /api/v0/music/playlists` with `name: "Night Mix"` and tracks `[A, Q1, B, C]`. |
| **T-11** | Previous through manual queue | Playing `A` -> `next()` to `Q1` -> `next()` to `Q2` (position `<= 3s`) | Press `previous()` twice | First `previous()` plays `Q1` (and returns `Q2` to `queued[0]`); second `previous()` plays `A` (and returns `Q1` to `queued[0]`); pressing `next()` replays `Q1`, then `Q2`. |
| **T-12** | Previous past `3s` threshold | Playing `B` at `0:08` | Press `previous()` once, then again at `0:01` | First press seeks `B` to `0:00` (same track); second press moves to `A`. |
| **T-13** | True shuffle bag (zero repeats) | Context of 50 tracks; `shuffle = true`, `repeat = off` | Call `next()` 49 times | All 50 tracks play exactly once; 50th `next()` returns `null`; `current` was anchored at index 0. |
| **T-14** | Shuffle + Repeat all boundary guard | Context of 5 tracks; `shuffle = true`, `repeat = all` | Play through 2 full cycles (10 tracks) | Pass 1 and Pass 2 each contain all 5 tracks once; Pass 2's first track `!=` Pass 1's last track; Pass 2 order is freshly shuffled (not identical loop). |
| **T-15** | Shuffle + Repeat all gapless handoff | On last track of shuffled pass 1 (`repeat = all`) | Read `upNext`, then call `next(ended: true)` | `upNext` equals the exact track returned by `next(ended: true)` (Pass 2's pre-generated first track), so `MediaKitMusicEngine` transitions without a gap and with zero reload. |
| **T-16** | Fewer-repeats weighting | 100 tracks: 10 played 1 hour ago, 90 never played | Deal 100 trials of `fewerRepeats` shuffle | Recently played tracks appear significantly later on average than unplayed tracks, yet every trial still contains all 100 tracks with zero repeats. |
| **T-17** | Shuffle off restores order | Playing `C` (original index 2 of `[A, B, C, D, E]`) in shuffle | `toggleShuffle()` (off) | `current` stays `C`; `upcoming` becomes `[D, E]`. |
| **T-18** | Remembered shuffle order (Option R1) | Played `A`, `D`, `B` in shuffled `[A, B, C, D, E]` | Toggle shuffle off, then immediately back on (still on `B`) | Unplayed tracks (`C`, `E`) come before already-played (`A`, `D`) in the new shuffled order; neither `A` nor `D` repeats immediately. |
| **T-19** | Album shuffle integrity | Library with Album X (`X1, X2, X3`) and Album Y (`Y1, Y2`) | Start **Album shuffle** | Every album's tracks appear contiguously in `(discNo, trackNo)` order (`X1, X2, X3` together and `Y1, Y2` together); `playingAlbum` is `true` for all tracks; `isConsecutiveAlbumTransition(X1, X2)` is `true` and `(X3, Y1)` is `false`. |
| **T-20** | ReplayGain & crossfade on queued album | Added Album X (`X1, X2`) via **Add album to queue**; playing `X1` | Check `playingAlbum` and `isConsecutiveAlbumTransition(X1, X2)` | Both are `true` (album gain used, crossfade suppressed), whereas individually adding `X1` and `X2` sets `playingAlbum == false`. |
| **T-21** | Repeat one vs manual Next | Playing `Q1` from manual queue; `queued = [Q2]`; `repeat = one` | Natural end (`ended: true`), then manual `next()` | Natural end replays `Q1` and resets `PlayHistoryReporter`; manual `next()` advances to `Q2` (keeping `repeat = one`). |
| **T-22** | Repeat all does not loop manual queue | Context `[A, B]`; playing `A`; `queued = [Q1]`; `repeat = all` | Call `next()` 5 times | Yields `Q1`, `B`, `A`, `B`, `A` (`Q1` plays once and does not loop). |
| **T-23** | Music vs Audiobook lane isolation | Music playing `Song 2` with `shuffle = true`, `queued = [Song 9]` | Open audiobook `Dune` (3 chapter files), play, then close & resume music | Audiobook plays strictly in order (`shuffle` hidden/off, `skips: true` on lock screen). Music lane still holds `Song 2`, `shuffle = true`, `queued = [Song 9]`, and its saved playback position. |
| **T-24** | Restart persistence + large library | 20,000-track library shuffled + 3 queued tracks + paused at `1:42` | Simulate app restart and call `restore()` | Restores paused on exact track, `resumePositionMs = 102000`, same shuffle order, same 3 queued tracks, source label `"All songs"`, without exceeding storage quota or auto-playing. |
| **T-25** | Account switch / sign-out wipe | Active music + audiobook queues persisted | Switch account or sign out | Stops engine, clears `MediaSession` + `NowPlaying`, resets all lanes, deletes persisted store on disk. |
| **T-26** | Lock-screen control availability | On last track `C` of `[A, B, C]` with `repeat = off` | Inspect `NativeMediaSession` & `BrowserMediaSession` state | `skipToNext` control / `'nexttrack'` handler is omitted/cleared; enabling `repeat = all` or calling `playNext(X)` immediately re-enables it. |
| **T-27** | Gapless race during live edit | Track `A` transitioning without a gap to prefetched `B` (`_advancing != null`) | User taps `playNext(X)` right before `_onAdvanced()` fires | `_onAdvanced()` detects `moved.entryId (X) != prefetched.entryId (B)` and calls `_play(X)` so `X` plays instead of `B`. |
| **T-28** | libmpv playlist bounded memory | Gapless playback advances 50 consecutive tracks (or 50 repeat-one loops) | Inspect libmpv playlist length in `MediaKitMusicEngine` | Old played entries are pruned behind `_index`; playlist length stays `<= 3`. |
| **T-29** | Live file deletion | Playing `A`; `upNext` is `B`; `upcoming` is `[B, C]` | Server emits `delete` event for `B` | `B` is pruned from context; `upNext` immediately becomes `C`; `engine.setNext(C)` called before `A` ends. |
| **T-30** | Deleted file `404` + skip cap | Queue has 7 consecutive `404` tracks followed by valid `H` | Advance into broken stretch | Auto-skips at most 5 consecutive `404` tracks, then pauses with missing-tracks notice instead of looping endlessly. |
| **T-31** | Unplugged USB drive & reconnect | Playing internal `A`; `queued = [USB1, Int2]` | `devices_changed` drops `USB` serial; then `next()`; then `USB` reconnects | `USB1` is marked unavailable (not deleted!), skipped so `Int2` plays; when `USB` reconnects, `USB1` becomes available again in the queue sheet. |
| **T-32** | Transient network failure | Playing `A`; `next()` hits `SocketException` / timeout | Advance while Quark is unreachable | Does **not** skip or prune the track; stays on target track paused with retry message. |

## 9. Follow-up build tickets

Ordered in landing sequence; each ticket is one reviewable PR. No build tickets are filed until the owner signs
off on the open questions below.

1. **`music: add QueueEntry IDs, source metadata, session history, undo stack, and album-unit helpers`** — **Size: M.**
   **Difficulty: hard (core state-machine invariants across history, undo, duplicate tracks, and `upNext`).**
   Refactor `PlayQueueController` (`lib/controllers/play_queue_controller.dart`) to wrap tracks in `QueueEntry`
   (unique `entryId`, `origin`, optional `albumGroupId`), add `QueueContextSource` (`kind`, `title`, `id`),
   index-based `playFrom(tracks, startIndex: i, source: ...)`, `playAllNext` / `addAllToQueue`, bounded session
   `_history` (fixing `previous()` across manual-queue tracks), 10-step `undo()` stack, `reorderQueued`,
   `promoteUpcomingToQueued`, `reorderUpcoming`, `jumpToQueued`, `jumpToUpcoming`, and
   `isConsecutiveAlbumTransition` / updated `playingAlbum`. Update `test/controllers/play_queue_controller_test.dart`
   with T-01 through T-12, T-20 through T-22.

2. **`music: upgrade shuffle (fresh repeat-all bag, remembered order, artist spacing, fewer-repeats, and album shuffle)`** — **Size: M.**
   **Difficulty: hard (deterministic seeded shuffle invariants, gapless next-cycle pre-generation, and recency weighting).**
   Add `MusicShuffleMode` (`off`, `trueShuffle`, `fewerRepeats`, `album`) to `PlayQueueController` with
   pre-generated `_nextCycleOrder` and boundary-repeat guard on `repeat == all`, `_playedContextIndices`
   remembered-order logic across off -> on toggles, linear artist-spacing pass, Efraimidis-Spirakis
   recency-weighted shuffle fed by `MusicService.listHistory`, and album-unit grouping/shuffling. Add
   comprehensive seeded tests (T-13 through T-19). Stacked on Ticket 1.

3. **`music: isolate music, audiobook, and podcast playback lanes`** — **Size: M.**
   **Difficulty: hard (cross-controller coordination between `MusicPlayerController`, `PlayQueueController`, `AudiobookPlayerPage`, and `MusicPlayerBarHost`).**
   Introduce `PlaybackLane` (`music`, `audiobook`, `podcast`) and `PlaybackLaneManager` so
   `MusicPlayerController.openAudiobook()` (and long-audio single files from Files) switch to the `audiobook` lane
   without clearing the `music` lane's context, shuffle, or manual queue. Hide shuffle/repeat controls in
   `AudioPlayerPage` when on the `audiobook` lane, and add a clean resume path back to parked music. Cover T-23
   in controller and page tests. Stacked on Ticket 1.

4. **`music: upgrade PlayQueueStore v2 for large libraries, local music resume position, and multi-lane persistence`** — **Size: M.**
   **Difficulty: standard (versioned compact serialization, file/IndexedDB backing, and migration from v1).**
   Upgrade `lib/services/play_queue_store.dart` to `schemaVersion: 2`: persist all lanes, source metadata,
   shuffle mode, played indices, capped session history (50 entries), and local `resumePositionMs` (saved on
   pause/background and every 15 s for tracks `>= 3 min`), using compact tuple encoding plus file-backed context
   storage on native and IndexedDB / quota-safe fallback on web so 20,000-track shuffles survive restart. Keep
   backward-compatible v1 loading and instant wipe on sign-out/account switch (T-24, T-25). Stacked on Tickets 1–3.

5. **`music: handle live deletes, remote moves, unplugged USB drives, and skip-storm guards`** — **Size: M.**
   **Difficulty: hard (event-driven queue reconciliation, gapless error paths, and distinguishing missing vs offline).**
   Extend `MusicPlayerController._onEvent` (`lib/controllers/music_player_controller.dart`) to process `delete`,
   `move` (including folder moves), `devices_changed`, and `access_changed` from `EventsService`. Add
   `_unavailableSerials` tracking on `PlayQueueController`, auto-skip with a 5-failure consecutive cap on
   `404`/`403` (never skipping on transient network errors), and bound `MediaKitMusicEngine`'s internal playlist
   with `player.remove(0)` after `_advance()` plus `entryId` race checks in `_onAdvanced()`. Cover T-27 through
   T-32. Stacked on Tickets 1 and 2.

6. **`music: sync lock-screen controls, MPRIS/audio_service shuffle/repeat/queue, and dynamic Next availability`** — **Size: S.**
   **Difficulty: standard (plumbing `hasNext`, `shuffle`, `repeat`, and bounded queue window through `MediaSession` and `MusicAudioHandler`).**
   Update `MediaSession.update`, `NativeMediaSession`, `BrowserMediaSession`, and `MusicAudioHandler`
   (`lib/services/media_session*.dart`, `lib/services/music_audio_handler.dart`) to disable `skipToNext` when
   `!hasNext`, wire `setShuffleMode`, `setRepeatMode`, `handler.queue` (bounded to current + manual + next 20),
   and `skipToQueueItem` for Android Auto, CarPlay, Bluetooth, and Linux MPRIS. Cover T-26. Stacked on Tickets 1 and 2.

7. **`frontend: rich queue sheet (drag reorder, tap to jump, source heading, undo, save as playlist) and album/playlist queue actions`** — **Size: M.**
   **Difficulty: standard (decoupled `quark_widgets` queue list upgrades, snackbar undo, and library context menus).**
   Upgrade `MusicQueueList` (`packages/quark_widgets/lib/src/music/music_queue_list.dart`), `PlayQueueSheet`
   (`lib/widgets/audio_player/play_queue_sheet.dart`), `MusicAlbumGrid`, `MusicAlbumPage`, `MusicPlaylistPage`,
   and `MusicPage` with: **"Next from \<Source\>"** heading, drag-to-reorder handles, tap-to-jump, grayed-out
   **"Drive disconnected"** rows, **Save as playlist** (calling existing `POST /api/v0/music/playlists`),
   snackbar **Undo**, **Play next** / **Add to queue** on albums and playlists, and **Shuffle** / **Shuffle
   albums** entry points. Update `docs/user-journeys/music.md` and widget gallery/docs. Stacked on Tickets 1, 2, 5.

8. **`music: optional cross-device queue handoff ("Continue on this device")` *(only if Option S2 is approved)*** — **Size: M.**
   **Difficulty: standard (one small PostgreSQL snapshot table, two authenticated endpoints, and a pull banner).**
   Add migration `music_queue_snapshots`, `GET`/`PUT /api/v0/music/queue`, debounced snapshot push on pause/background,
   and an explicit non-hijacking **"Continue listening from \<Device\>"** banner when opening Music or the Queue
   sheet on another device signed into the same account. Independent of Ticket 7; stacked on Tickets 1–4.

## 10. Open questions for the owner

1. **Cross-device queue handoff (`#3000` Q4) — Option S1 vs Option S2:** Should v1 stay **device-local only**
   (Option S1, relying on **Save queue as playlist** for manual sharing between devices), or should we also
   schedule Ticket 8 for **Option S2** (server-stored per-account queue snapshot with an explicit *"Continue on
   this device"* banner that never auto-hijacks another playing device)?
2. **Default shuffle mode and Fewer repeats (`#3000` Q1):** Confirm shipping **True shuffle** (uniform bag +
   artist spacing) as the default and adding **Fewer repeats** (local `music_play_history`-weighted bag) as an
   opt-in setting/mode — or should **Fewer repeats** be the default once a user has play history?
3. **Remembered shuffle order across Off -> On toggles (Option R1 vs R2):** Confirm **Option R1** (remembering
   what already played in the current context so an accidental Shuffle off -> on tap doesn't replay just-heard
   songs, with a **Reshuffle** action to re-roll) vs **Option R2** (every Shuffle On rolls a completely fresh
   bag).
4. **Manual Next while `Repeat one` is active:** Confirm keeping Quark's current behavior (**Next** advances to
   the next track and **keeps** `repeat == one`, matching Apple Music/VLC) vs switching to Spotify's behavior
   (manual **Next** downgrades `repeat == one` to `repeat == all`).
5. **Untagged loose tracks in Album shuffle:** When a user starts **Album shuffle** on the whole library, should
   untagged songs (`albumKey == ""`) be included as 1-track units so no song is silently skipped, or excluded so
   Album shuffle plays only tagged albums?
6. **Currently playing track on an unplugged USB drive:** If the song playing right now lives on a USB drive that
   is unplugged while internal-drive tracks are still queued behind it, should the player **pause with a
   "Drive disconnected" message** (so the user notices right away) or **auto-skip to the next internal-drive
   track** with a snackbar?
7. **Saving local playback position for music on restart:** Confirm persisting the current song's local position
   on pause/background so reopening the app resumes paused where you stopped (never auto-playing), or keep
   music always restarting at `0:00` on cold boot.
