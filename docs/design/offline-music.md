# Offline music: downloading songs to this device

<!-- cspell:ignore iTunSMPB ENOSPC EDQUOT NSFileProtectionCompleteUntilFirstUserAuthentication NSFileProtectionComplete MediaBrowserService NSURLIsExcludedFromBackupKey -->

**Status: Proposed** (#6088). This pull request adds the design document only and changes no app code. It answers the
questions #6088 leaves to the design step — whether music shares the books store, encryption at rest, the storage cap,
and how a downloaded playlist or artist stays in step — and splits the build into the five pull requests that follow.
The [open questions](#open-questions-for-the-owner) at the end record what still needs the owner's sign-off.

## The decision in short

Someone listening in the car over Bluetooth should not lose the music when the cell signal drops. With songs saved on
the phone, nothing depends on the connection.

1. **Tap *Download to this device* on a song, album, artist, or playlist.** While it runs the same place says
   **Cancel download**, and once done **Remove from this device**. A small ring shows progress; a small mark shows
   what will play offline.
2. **One copy of each song, in music's own folder.** Songs live under `<appSupport>/offline_music/<scopeHash>/`, a
   sibling of books' `offline_books/`, scoped per Quark and account, and left out of iCloud and Google backups. Each
   song is stored once, keyed by which file it is on the Quark, however many downloaded albums, artists, and playlists
   include it; removing one of them frees only the songs nothing else needs.
3. **The original file, plus what the player needs to sound the same.** The song's own file (so its gapless
   information comes with it), its cover, its lyrics (`GET /api/v1/music/lyrics`), and its ReplayGain values
   (`GET /api/v1/music/gain`).
4. **Plain files, protected by the phone's own encryption.** No app-level encryption in v1. On iOS the files keep the
   default "until first unlock" protection, so music keeps playing with the screen locked in the car.
5. **Polite downloads.** Two at a time, resuming with byte ranges, Wi-Fi only unless **Download music over mobile
   data** is on, a 2 GB soft cap that warns and never silently removes anything, and a 200 MB free-space floor.
6. **Kept in step on every check, not only on events.** Live events while the app is connected, and a full check
   whenever Music opens or the connection comes back, remove deleted songs, fetch replaced ones, follow playlists,
   smart playlists, and artists, and delete everything if access was taken away. A phone with no connection cannot know
   about any of that until it reconnects.
7. **Offline, Music opens to what is downloaded.** Downloaded songs always play from the device, online or off. Plays
   counted offline are kept and sent when the Quark is back. Lock screen, notification, Bluetooth, and headset controls
   work exactly as today. iPhone, iPad, and Android in v1; hidden on the web; Android Auto and CarPlay are separate work.

## Context: what already exists on `main`

| Area | What exists today | What offline music reuses — and what differs |
| --- | --- | --- |
| **Offline books** (#4920, [design](./offline-books.md), built in #5360) | `IoBookOfflineStore` (`lib/services/book_offline_store_io.dart`) keeps bundles under `<appSupport>/offline_books/<scopeHash>/` with an atomic `index.json`, a `<bookHash>.staging/` directory swapped in on completion, `bookOfflineHash` (sha256) for directory names, path-safe child files, and `ENOSPC`/`EDQUOT` detection. `BookOfflineDownloadManager` (`lib/services/book_offline_download_manager.dart`) caps requests at `maxConcurrentParts = 2`, checks `availableDiskBytes` against `minFreeDiskHeadroomBytes`, and `BookOfflineFetcher` resumes with a `Range: bytes=<offset>-` header and reads `Content-Range`. `BookOfflineConfig` (`lib/utils/book_offline_config.dart`) holds the 2 GiB cap and 200 MiB floor. Sign-out (`_forgetOfflineBooks` in `lib/services/auth_service.dart`) and `AppSettings.removeHost` (`lib/services/app_settings.dart`) wipe it. Android excludes `offline_books` in `res/xml/book_offline_backup_rules.xml` and `book_offline_data_extraction_rules.xml`. | **Reuse:** the scope hash, staging-then-rename commit, resumable fetch, disk-full detection, the two-at-a-time limit, the cap and floor values, the wipe hooks, and the conditional `_io`/`_web` store split. **Differs:** a book is one self-contained bundle; music needs a shared pool of songs referenced by many collections, so its index is a reference graph rather than a list of bundles. |
| **Kept albums in Photos** (#4221, #4222, #4522) | `KeptAlbumsController` (`lib/controllers/kept_albums_controller.dart`) follows an album as it changes, listening to `EventsService` and app resume; `isOnMeteredNetwork()` (`lib/utils/metered_network.dart`) gates mobile data; `KeptAlbumsText` uses "device", not "phone". | **Reuse:** following a changing collection, the metered-network check, and the wording. |
| **Phone backup's mobile data question** (#5565, `lib/controllers/phone_backup_controller.dart`) | Asks once whether backup may use mobile data. | **Reuse:** the one-time question and its two buttons. |
| **Backup exclusion** (`lib/utils/backup_exclusion.dart`) | `excludeFromBackup(path)` marks an iOS/macOS folder with `NSURLIsExcludedFromBackupKey` over the `org.autobutler.quark/backup_exclusion` channel. | **Reuse** on the `offline_music` root; Android needs one more `<exclude>` line per rules file. |
| **The player** (`lib/controllers/music_player_controller.dart`, `lib/services/media_kit_music_engine.dart`) | `MusicPlayerController` takes an injectable `mediaUrl` (default `FilesService.constructMediaUrl`, which builds `GET /api/v1/files/download`) and an injectable `gainOf` (default `MusicService.gain`). `MediaKitMusicEngine.load(Uri)` opens any URI in libmpv; `mediaNeedsLocalProxy` returns false for anything that is not `https`, so a `file:` URI plays directly. `setNext` queues the next track on libmpv's playlist with `gapless-audio` (#4804). | **Reuse unchanged:** a downloaded song is a `file:` URI handed to the same engine, and gapless keeps working because the file is the original. The two injection points are exactly where the local file and the local gain values plug in. |
| **System controls** (`lib/services/music_audio_handler.dart`, #4802) | `audio_service` gives background playback, the lock screen, notification controls, and headset and Bluetooth buttons. | **Unchanged.** Nothing here knows where the bytes come from. |
| **Play counts** (`lib/services/play_history_reporter.dart`, `POST /api/v1/music/plays`) | `PlayHistoryReporter` posts once a play crosses 30 seconds (or half a short track) and logs errors without retrying. The request carries `serial` and `relPath`; the server stamps the time (`RecordPlayParams.PlayedAt` exists in `internal/music/history.go` but the handler never sets it). | **Gap:** an offline play is lost today, and a play sent late would be stamped with the wrong time. See [Decision 7](#decision-7-playing-with-no-connection). |
| **Music listings** (`internal/music/routes.go`, `lib/services/music_service.dart`) | `GET /music/tracks` filters by `albumKey` or `artist`; `GET /music/playlists/:name` returns its tracks (with a `missingCount` for entries not in the library); `GET /music/smart-playlists/:name` evaluates its rules with `offset`, `limit`, and an optional `seed`. `Track` carries `serial`, `relPath`, and `hasCover`. Tag edits publish `music_library_changed`. The music router is mounted with `mountAppRouters` for any of Music, Files, Photos, or Books, so the account's `apps` list in `GET /api/v1/auth/status` — not a `403` — is what says Music is turned off. | **Gap:** a track listing has no change fingerprint. The `music_tracks` table already stores `size` and `mtime` for the scanner; exposing them on `Track` is the one backend change [Decision 6](#decision-6-keeping-in-step-with-the-quark) needs. |

## Decision 1: what a downloaded song is

**The original file, untouched, plus four small sidecars.**

| File | Source | Why |
| --- | --- | --- |
| `audio.<ext>` | `GET /api/v1/files/download?filePath=<relPath>&serial=<serial>` (the URL the player already streams), streamed to disk | The exact bytes the player plays online. Gapless information (the LAME header's encoder delay and padding in an MP3, `iTunSMPB` in an AAC file, exact sample counts in FLAC) lives inside the file, so libmpv's `gapless-audio` keeps working offline with nothing extra. Keeping the original extension lets libmpv probe the format the same way it does online. |
| `cover.jpg` | `GET /api/v1/thumbnails/<relPath>` (what `MusicCover` shows), only when `hasCover` | The album art on the song rows, the player, and the lock screen. Stored once per song; songs of one album will repeat the same small thumbnail, which costs tens of kilobytes per song and keeps each song self-contained (removing a song never has to ask whether another song shares its cover). |
| `gain.json` | `GET /api/v1/music/gain` | ReplayGain track and album values, so the ReplayGain setting sounds the same offline. |
| `lyrics.json` | `GET /api/v1/music/lyrics` (#4767, [design](./music-lyrics.md)) | The lyrics the Quark already serves, synced or plain. A `404` means no lyrics and is stored as such, so offline shows "No lyrics" rather than an error. |
| `meta.json` | The `Track` JSON from the listing that asked for it, plus `size`, `mtime`, `bytes`, `downloadedAt` | What the Downloaded view lists and sorts by with no connection, and the fingerprint [Decision 6](#decision-6-keeping-in-step-with-the-quark) compares. |

Considered and rejected: **transcoding on the Quark to a smaller format** to save phone space. It puts an encode per
song on a small home server, needs a new endpoint and a cache, loses gapless information unless done carefully, and
plays differently from online. A per-download quality choice can come later if phones fill up; v1 stores what the
Quark has.

## Decision 2: where it lives — its own folder, one copy per song

### Music's own folder beside books, not inside it

| Option | Trade-offs |
| --- | --- |
| **Option F1: `offline_music/`, a sibling of `offline_books/`** *(recommended)* | **For:** Its own index shape (a shared pool of songs with references, where books keep independent bundles), its own cap (a music library fills 2 GB far faster than books, and one shouldn't crowd the other out silently), its own Settings section, and removing all music never risks a book. Sign-out and host removal add one more `forget` call next to books'. The code that is worth sharing — the scope hash, staging-and-rename, the ranged fetcher, disk-full detection — is shared as code, not as a directory. **Against:** Two Android `<exclude>` lines instead of one, and two totals in Settings. |
| **Option F2: one `offline/` root with `books/` and `music/` inside** | **For:** One backup exclusion entry, one wipe. **Against:** Moving `offline_books/` means a migration of data already on phones for no user benefit, and the two stores still need separate indexes and caps. |
| **Option F3: songs inside the books store** | **Against:** The book index is a list of self-contained bundles; a song shared by five playlists does not fit it without rewriting books. |

**Recommendation: Option F1.** The backup rule files grow one line each (and, when the music exclusion is added, are
renamed to something not book-specific, such as `offline_backup_rules.xml`):

```xml
<exclude domain="file" path="offline_books" />
<exclude domain="file" path="offline_music" />
```

On iOS, `excludeFromBackup` is called on the `offline_music` root when it is first created, as
`IoBookOfflineStore._root` does. Files go under `getApplicationSupportDirectory()`, never `getTemporaryDirectory()`
(which the system may purge before a trip) and never the shared Music or Downloads folder.

Audiobooks, which [offline books](./offline-books.md#audiobooks-m4b-and-folder-audiobooks-4932) deferred to a later
ticket "aligning with future offline Music support", are audio files played by the same engine; when that ticket is
built it should reuse this store's song layer rather than grow a third. That is noted here, not decided.

### On-disk layout

```text
<appSupport>/offline_music/
  <scopeHash>/                       # sha256(activeHost + "\0" + username), as books
    index.json                       # songs, collections, references, settings snapshot (atomic .tmp -> rename)
    plays.json                       # plays counted offline, waiting to be sent (atomic)
    songs/
      <songKey>/                     # sha256(serial + "\0" + canonical relPath)
        audio.<ext>
        cover.jpg                    # only when the track has a cover
        gain.json
        lyrics.json
        meta.json
      <songKey>.staging/             # in-progress download or replacement; renamed over <songKey>/ when complete
```

### One copy per song, with references

A song is addressed by **which file it is on the Quark** — its device serial and canonical path — the same identity
the server uses for plays, ratings, and playlists, and the same one books use for `<bookHash>`. Every downloaded thing
is a **collection** in `index.json`:

| Collection kind | Identity | Members come from |
| --- | --- | --- |
| Song | `song:<songKey>` | itself |
| Album | `album:<albumKey>` | `GET /music/tracks?albumKey=` |
| Artist | `artist:<name>` | `GET /music/tracks?artist=` (every song the account can play) |
| Playlist | `playlist:<name>` | `GET /music/playlists/:name`, skipping entries counted in `missingCount` |
| Smart playlist | `smart:<name>` | `GET /music/smart-playlists/:name`, every page |

Each collection stores its member `songKey`s. A song stays on the device while **at least one collection lists it**;
its reference set is derived from the collections rather than kept as a counter, so it can never drift. Removing a
collection recomputes the set and deletes only the songs nothing else lists. A song playing at that moment is deleted
when it stops, not mid-song.

Considered and rejected: **addressing songs by a hash of their bytes.** It would merge two copies of the same file at
different paths, which is rare in a music library, but the key is only known after the whole download, the Quark
exposes no content hash to check against, and a tag edit (which rewrites the file) would orphan the old key instead of
replacing it in place. File identity gives the deduplication #6088 asks for — a song on three downloaded playlists is
stored once — without those costs.

## Decision 3: encryption at rest

**Plain files in private app storage, protected by the phone's own encryption.** This follows the recommendation in
#6088 and the decision books made.

- **Both platforms already encrypt app-private storage** on any phone with a passcode: iOS Data Protection, and
  Android's file-based encryption of the app's credential-encrypted storage, where `getApplicationSupportDirectory()`
  lives.
- **Locked-screen playback decides the iOS class.** Music in the car plays with the screen off. The strictest class,
  `NSFileProtectionComplete`, makes files unreadable a few seconds after the phone locks, and the song stops. The app
  container's default, `NSFileProtectionCompleteUntilFirstUserAuthentication`, keeps files encrypted until the first
  unlock after a restart and readable after that. Offline music uses that default and never sets a stricter class on
  its files. Android's credential-encrypted storage behaves the same way: unreadable after a reboot until the first
  unlock, readable while locked afterwards.
- **Deferred: an app-level encryption layer.** It would need a key in the keychain or keystore and a decrypting local
  server in front of the player — `LocalMediaProxy` (`lib/services/local_media_proxy.dart`) already serves bytes to
  libmpv over loopback and could be extended to decrypt. That is real work, costs battery on every song, and on an
  unlocked phone the key is as reachable as the files, so it protects against little the phone's own encryption
  doesn't already cover. If the owner later wants it, the store's read path is the one place it would go.

## Decision 4: downloading

### What the user sees

- **Song, album, artist, playlist, and smart playlist pages and menus:** **Download to this device**, then **Cancel
  download** while it runs, then **Remove from this device**. "Device", not "phone", following `KeptAlbumsText`
  (#4522).
- **On the item:** a small progress ring while downloading, a small downloaded mark when every song is on the device.
- **Overall:** "12 of 40 songs" on the item's page and in Settings.
- **States:** *Downloading*, *Waiting for Wi-Fi*, *Waiting for your Quark* (unreachable), *Not enough space*, *Ready*.

### How a download runs

1. **Resolve members.** Fetch the collection's tracks (Decision 2's table) and work out which songs are not already on
   the device. Only those count toward the size.
2. **Pre-flight checks.** The estimate is the sum of the new songs' `size` (from the listing once Decision 6's field
   is added). Refuse with a plain message if it would go over the soft cap (Decision 5) or leave less than 200 MB free
   on the device (`availableDiskBytes`, as books).
3. **Mobile data.** See below. If it has to wait, the collection is recorded with its members and shows *Waiting for
   Wi-Fi*; nothing is fetched.
4. **Download, two songs at a time.** A queue shared by every collection runs at most **2 songs at once** (the value of
   `BookOfflineConfig.maxConcurrentParts`, in a new `MusicOfflineConfig`), so the Quark stays responsive for everyone
   else in the house. Each song writes into `songs/<songKey>.staging/`: the sidecars first (small), then `audio.<ext>`
   streamed straight to a file sink, never held in memory.
5. **Resume.** If the connection drops, the partial `audio.<ext>` stays in staging. On retry (backoff, and on
   `EventsService.reconnects`) the fetcher asks for `Range: bytes=<length>-`; `GET /files/download` serves files with
   `http.ServeContent`, which honors ranges. If the file changed meanwhile (`Content-Range` total differs from the
   expected size, or the server answers `200` instead of `206`), staging is discarded and the song starts over.
6. **Commit.** When every file is present, write `meta.json`, rename `<songKey>.staging/` to `<songKey>/`, and update
   `index.json` atomically. A song is either fully there or not there; the player never sees half a file.
7. **Errors.** `403`/`404` on a song skips it and marks it unavailable on that collection (Decision 6 decides whether
   to delete). Disk full (`ENOSPC`/`EDQUOT`, detected as books do) stops the whole queue cleanly: staging for the
   songs in flight is deleted, every finished song stays, and the user sees "This device is full. 18 of 40 songs were
   downloaded."

### Mobile data

- A setting, **Download music over mobile data**, **off by default**.
- With it off, `isOnMeteredNetwork()` true means downloads wait and say *Waiting for Wi-Fi*; they start by themselves
  when Wi-Fi returns (checked on connectivity changes and app resume).
- Starting a **large** download on mobile data with the setting off asks once: *"Download over mobile data (480 MB)?"*
  with **Download now** and **Wait for Wi-Fi**, following phone backup's question (#5565). "Large" uses the same
  threshold as books (`BookOfflineConfig.meteredConfirmBytes`, 10 MiB), so a single song usually just waits for Wi-Fi
  unless the person taps **Download now**. **Download now** applies to that one download, not the setting.
- Background work from Decision 6 (new songs in a followed playlist, replaced files) always follows the setting and
  never asks.

## Decision 5: storage cap and free space

- **Soft cap, default 2 GB**, matching books, with the same choices: `512 MB`, `1 GB`, `2 GB`, `4 GB`, `8 GB`,
  `No limit`. Two gigabytes is roughly 400–500 songs at typical MP3 or AAC bitrates, or 60–70 albums' worth of FLAC.
- **Checked before starting**, using the new songs' sizes. If it would go over: *"Music on this device would go over
  your 2 GB limit (needs 480 MB more). Remove something or raise the limit in Settings."* with a link to Settings.
- **Never silent eviction.** Nothing downloaded is removed to make room, and lowering the limit removes nothing; it
  only blocks new downloads until usage is under it.
- **Followed collections growing past the cap** (a playlist gains songs while the person is away) download what fits,
  then stop and show *"Over your storage limit"* on the collection, rather than removing other music.
- **200 MB free-space floor** on the device, checked before each song as well as before the download, so a device
  that fills from other apps stops cleanly between songs.

## Decision 6: keeping in step with the Quark

### Two ways the app learns about changes

1. **Live events while connected.** The downloader listens to `EventsService`: `music_library_changed` (tag edits, a library
   rescan), `upload`, `delete`, `move`, `trash_changed`, `devices_changed`, and `resync`. An event never deletes
   anything on its own; it schedules a check of the collections that could be affected.
2. **A full check on open and on reconnect.** When Music opens, when the app resumes, and on `EventsService.reconnects`,
   each collection is re-listed (one request per collection, paged) and compared with the index. This is what catches
   everything that happened while the phone was offline or the app was closed, and it is the path the events only
   speed up. It is throttled (no more than once per 15 minutes per collection unless an event asks) so opening Music
   twice does not re-list a 2,000-song artist twice.

**The one backend change:** `Track` gains `size` and `mtime`, read from the `music_tracks` columns the scanner
already keeps. Those two numbers are the song's fingerprint; with them a check is one listing per collection instead of
a `HEAD` per song. Per the stacking rule in `AGENTS.md`, that change goes in the same stack as the client that reads
it (Piece 2 below).

### What happens in each case

| What changed on the Quark | How the app tells | What happens on the device |
| --- | --- | --- |
| **Song deleted or moved to the trash** | Missing from its collections on the next check, and `404` on `GET /music/gain` for that `(serial, relPath)`; a `delete` or `trash_changed` event schedules the check. | Removed from every collection, and the file deleted once nothing lists it. A song playing right then finishes first. |
| **Song moved or renamed** | A `move` event, or the old path missing and a new path appearing in the same collection. | The file is deleted and the new path downloaded (file identity changed). v1 does not try to re-key a file in place; a move inside a music library is rare and re-downloading on Wi-Fi is simple and correct. |
| **Song's file replaced, or its tags edited** (`PATCH /music/tags` rewrites the file) | `size` or `mtime` differs from `meta.json`; `music_library_changed` schedules the check. | The new version downloads into `<songKey>.staging/` in the background, following the Wi-Fi rule, and is renamed over the old one when complete. Until then the old copy keeps playing; a song playing at the moment of the swap finishes on the old file. |
| **Song added to a downloaded playlist or smart playlist, or a new album by a downloaded artist** | New members in the collection's listing. | Downloaded in the background, following the Wi-Fi rule and the cap. |
| **Song taken out of a downloaded playlist or smart playlist** | Missing from that collection's listing. | Removed from that collection; deleted only if nothing else downloaded lists it. |
| **Smart playlist with a random order and a limit** | Its members change on every evaluation. | Downloading it keeps the set of songs it had when downloaded (the listing is read once with a fixed `seed`), and a **Refresh downloaded songs** action re-picks. Otherwise each check would churn songs in and out. Smart playlists ordered by anything else follow their rules like a playlist. |
| **Playlist or smart playlist deleted** | `404` on its listing. | The collection is removed and its songs freed unless something else lists them. |
| **USB drive unplugged from the Quark** | The song's `serial` is missing from `devices_changed` / `StorageService.listDevices()`, or listings for that drive come back empty with the drive absent. | **Keep the songs and keep playing them.** They show *"Drive not connected"* in Settings. An empty listing for a drive that is not mounted is never read as "every song was deleted". |
| **Access taken away** — the Music app turned off for the account in Settings > People, or a folder no longer readable | App turned off: `music` missing from the account's `apps` in `GET /api/v1/auth/status`, read on every check (an `account_changed` event schedules one). A `403` is not enough on its own: `internal/server/routes.go` mounts the music router for any of Music, Files, Photos, or Books, so an account with Files still reaches it. Folder no longer readable: the song missing from its listings and `GET /files/download` answering `404`. | App turned off: **all downloaded music for the account is deleted**, along with queued plays. A folder no longer readable: those songs are deleted; the rest stay. **A phone with no connection cannot know access was taken away until it reaches the Quark again.** Until then it keeps playing what it has; this is the same honest limit offline books states. |
| **Signed out, or the Quark removed from the app** | `_forget…` in `auth_service.dart`, `AppSettings.removeHost`. | Decision 8. |

## Decision 7: playing with no connection

### Local first, always

- `MusicPlayerController`'s `mediaUrl` becomes a lookup: if the song is committed in the store, `Uri.file(audioPath)`,
  otherwise `FilesService.constructMediaUrl` as today. This applies online too, so a downloaded song never touches the
  network, and `setNext` gets the same answer, so gapless transitions between downloaded songs stay gapless.
  `MediaKitMusicEngine` needs no change: `mediaNeedsLocalProxy` is false for a `file:` URI.
- `gainOf` reads `gain.json` for a downloaded song, the cover builder reads `cover.jpg`, and the lyrics controller reads
  `lyrics.json`, each falling back to the network when the song is not downloaded.
- The play queue (`PlayQueueStore`) is unchanged; it already stores tracks as `MusicTrack.toJson()`, so a saved queue
  of downloaded songs restores offline.

### The Music page offline

- **A Downloaded view** (a filter beside the existing ones, built from `index.json`) lists what is on this device by
  song, album, artist, and playlist, and opens and plays in airplane mode.
- **Music opens offline.** When the library request fails with `isQuarkUnreachableError` (`lib/utils/connection_error.dart`),
  Music shows the Downloaded view instead of an error, with a quiet note: *"Your Quark can't be reached. Showing music
  on this device."* and **Retry**. With nothing downloaded it says so and explains **Download to this device**.
- **Marks and graying.** Songs on a downloaded item carry the downloaded mark. While offline, songs that are not
  downloaded are grayed out and can't be played or queued. Online, they look as they do today.
- **Unchanged offline:** shuffle, repeat, the queue, the lock screen and notification controls, Bluetooth and headset
  buttons. They run through `MusicPlayerController` and `audio_service`, which never knew where the bytes came from.
- **Reports that need the Quark** — now playing (`PUT /music/now-playing`), rating, tag edits — are skipped quietly
  offline, not queued. A rating or tag edit offers *"Connect to your Quark to change this."*

### Plays counted offline

- `PlayHistoryReporter` keeps its threshold. When the post fails with a connection error, the play goes into
  `plays.json` — `serial`, `relPath`, the time it was counted, and a client-made id — instead of being dropped.
- On reconnect (and on app resume when reachable), queued plays are sent oldest first. A `403`/`404` drops that play
  (the song is gone or no longer readable); a connection error stops and waits for the next reconnect.
- **Backend change, small and additive:** `recordPlayRequest` gains an optional `playedAt` (RFC 3339), passed to the
  `PlayedAt` field `RecordPlayParams` already has, so a play sent hours later lands at the time it happened in history.
  The server rejects a `playedAt` in the future or older than a bound (for example 90 days). The queue also keeps
  each play's id until the server confirms, and removes it only after a `204`, so a crash mid-flush may resend at most
  the one play in flight. Full server-side idempotency (a unique play id column) is not worth a migration for a play
  counter; this is noted as a possible follow-up, not built.
- `plays.json` is capped (for example 5,000 plays) so a phone offline for months does not grow it without bound.

## Decision 8: signing out, removing a Quark, two accounts

- **Scope.** Everything lives under `<scopeHash>` = `sha256(activeHost + "\0" + username)`, the scope books use
  (`quarkAccountScope` in `app_settings.dart`). Switching between home Wi-Fi and remote access keeps the same scope;
  two accounts or two Quarks on one phone get different directories and never see each other's downloads.
- **Sign-out:** an `_forgetOfflineMusic()` beside `_forgetOfflineBooks()` in `auth_service.dart` cancels downloads,
  tries a quick flush of queued plays if the Quark is reachable, and deletes the account's `<scopeHash>` directory —
  files, index, and queued plays — before the username is forgotten.
- **Removing a Quark:** `AppSettings.removeHost` deletes every `<scopeHash>` belonging to that host, next to the
  existing `bookOfflineStorage.forget(host:)` call.
- **Leftovers.** On startup, any `<scopeHash>` not belonging to an account configured in the app is deleted (a crash
  mid-sign-out must not leave one person's music behind).

## Decision 9: Settings > Device

A **Music on this device** section in Settings > Device (`lib/widgets/settings/settings_device_tab.dart`), hidden on
the web:

- **Summary:** *"86 songs · 612 MB of 2 GB used. Kept private to this app and left out of cloud backups."*
- **Each downloaded album, artist, playlist, and smart playlist** with its size and state (*Ready*, *12 of 40 songs*,
  *Waiting for Wi-Fi*, *Drive not connected*, *Over your storage limit*) and a **Remove**. A collection's size counts
  each of its songs; because songs can be shared, the list notes *"Songs in more than one item are counted once in the
  total."*
- **Remove all downloads**, with a confirmation.
- **Storage limit** dropdown and the **Download music over mobile data** switch.

## Decision 10: platforms, privacy, and what is out of scope

- **iPhone, iPad, and Android in v1.** The store is behind a conditional import (`music_offline_store.dart` exporting
  `_io` or a `_web` stub that reports `isSupported == false`), as `book_offline_store.dart` does. The web app hides
  every download control, the Downloaded view, and the Settings section. The desktop apps get the same `dart:io` store
  for free; they may show it, but it is not required or tested for v1.
- **Privacy.** Songs come straight from the Quark over the connection the app already uses, at home or over remote
  access. No CDN, relay cache, or third-party service ever holds the audio, nothing leaves the phone except requests to
  the person's own Quark, and nothing is analyzed or recommended by AI.
- **Cars.** Over Bluetooth, downloaded songs play through the existing player and the car shows the song and its
  buttons through the system media controls (#4802); nothing extra is needed. It is worth one check in a real car once
  built. **Android Auto and CarPlay are out of scope for v1**: the car's screen browsing the library needs a published
  `MediaBrowserService` tree (declared by `audio_service` but empty today) and, for CarPlay, Apple's audio entitlement
  and templates. A follow-up only if someone asks.
- **Also not in v1:** per-download quality or transcoding (Decision 1), app-level encryption (Decision 3), downloading
  genres, composers, or works, and automatic removal of anything.

## Implementation slices

Matching #6088's suggested split. Each is one reviewable pull request; all say `Part of #6088`, and the last
`Closes #6088`.

| Piece | Pull request | Depends on | Contents | Tests |
| --- | --- | --- | --- | --- |
| 1 | **This design doc** | — | `docs/design/offline-music.md`, linked from `docs/index.md`. | cspell. |
| 2 | **Store and downloader** (no UI) | 1 | Backend: `size` and `mtime` on `Track` and the optional `playedAt` on `POST /music/plays`, with swagger and handler tests. Client: `MusicOfflineConfig` (`lib/utils/`), `MusicOfflineStore` with `_io`/`_web` (layout, atomic index, collections and references, staging and commit, path-safe children, `ENOSPC`), the downloader (shared two-song queue, ranged resume, the Wi-Fi rule, cap and floor checks), the offline play queue, `MusicTrack` reading `size`/`mtime`, the `offline_music` backup exclusions (Android rules files, `excludeFromBackup`), and the sign-out, remove-host, and leftover wipes. Shares the scope hash, fetcher, and disk-full detection with the books code rather than copying them. | Unit tests with a temporary-directory store and fake fetchers: dedupe across two collections, removal frees only unreferenced songs, resume from a partial file, restart when the file changed, disk full stops cleanly, cap refusal, floor refusal, Wi-Fi wait, wipe per scope. Go handler tests for the two fields. |
| 3 | **Download and remove from pages, plus progress** | 2 | **Download to this device** / **Cancel download** / **Remove from this device** on song, album, artist, playlist, and smart playlist pages and menus; the ring and mark (package widgets in `quark_widgets` with gallery entries); "12 of 40 songs"; the one-time mobile data question. | Widget tests at both viewports; controller tests with fakes. |
| 4 | **Playing offline** | 2 | Local-first `mediaUrl`, `gainOf`, cover, and lyrics; the Downloaded view; Music opening offline with the quiet note; grayed-out songs offline; queued plays flushed on reconnect. | Controller tests: downloaded song plays from `file:`, `setNext` gets the local file, offline queue flushes oldest first and drops `404`s; widget test for the offline page. |
| 5 | **Settings > Device** | 2 | **Music on this device**: total, per-collection sizes and states, **Remove**, **Remove all downloads**, the cap dropdown, the mobile data switch. | Widget tests at both viewports. |
| 6 | **Keeping in step with the Quark** | 2, 3 | Event listening, the check on open and reconnect with its throttle, and every row of Decision 6's table: deletes, moves, replaced files with the atomic swap, followed playlists, smart playlists (with the random-order rule), and artists, unplugged drives, lost access. `Closes #6088`. | Controller tests driving fake listings and events through each row; a test that an empty listing for an unmounted drive deletes nothing. |

Pieces 2 and 5 are the most self-contained; 4 depends on 2; 6 depends on 2 and 3.

## Open questions for the owner

1. **Music's own folder (Option F1)?** Confirm `offline_music/` beside `offline_books/` with its own cap, rather than
   one shared root.
2. **Encryption:** confirm plain files relying on the phone's encryption, with iOS's default "until first unlock"
   class so playback continues with the screen locked, and app-level encryption deferred.
3. **Cap:** confirm a separate 2 GB default for music (not shared with books' 2 GB), never silently evicting.
4. **Random smart playlists:** confirm a downloaded smart playlist with a random order and a limit keeps the songs it
   had until **Refresh downloaded songs**, rather than changing on every check.
5. **Backend changes in Piece 2:** confirm adding `size` and `mtime` to the track listing and an optional `playedAt` to
   `POST /music/plays`, with no migration.
6. **Desktop:** confirm the desktop apps may show music downloads if the shared store works there unchanged, without
   being a v1 requirement.
