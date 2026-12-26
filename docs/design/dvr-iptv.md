# Live TV, the TV guide and recording (IPTV and whole-home DVR)

<!-- cspell:ignore IPTV iptv XMLTV xmltv HDHomeRun hdhomerun Tvheadend tvheadend Jellyfin NextPVR MythTV Threadfin xTeVe ErsatzTV gohlslib bluenviron grafov ATSC PSIP livetv Xtream timeshift timeshifting remuxed remuxes remuxing transmux MPTS SPTS CMAF Widevine FairPlay PlayReady ExoPlayer libmpv AVPlayer jobutil iosemutil storageutil authutil transcodeutil eventbus sqlc Huma libav Kodi -->

**Status: Proposed** (`#2892`, `#2893`). Both issues are feature requests from outside the team, labeled low
priority. The owner delegated tool choice. This pull request adds the design document only and changes no app
code. The [open questions](#open-questions-for-the-owner) at the end are what Brandon and James need to answer
before any of the [ticket drafts](#first-build-slices-ticket-drafts) is filed.

Overlap check, run 2026-12-25: `gh pr list --search iptv` and `--search dvr` return no pull request, open or
closed, and no other issue covers live TV, a guide, a tuner or recording.

## What this is, in household words

Some households get television over the internet from their TV or broadband provider, as a list of channels
they can open in an app. Others have an antenna on the roof. Either way they want three things, and they want
them in the same place as the films and shows they already keep on the Quark:

1. **Watch a channel** on the phone, the tablet or the computer, at home or away.
2. **See what is on** now and later tonight, the way a printed TV guide shows it.
3. **Record a program** so it is waiting in the Videos page tomorrow, for everyone in the house, with nobody
   needing to remember which device recorded it.

This document proposes one new app, **Live TV**, with three tabs: **Channels**, **Guide** and **Recordings**. A
finished recording is an ordinary video file in the household's `TV` or `Movies` folder, so the Videos page,
resume, watched state and the next-episode countdown already work on it.

## The decision in short

1. **Build it inside Quark, in Go, on top of `sprocket`.** No existing DVR server is embedded. Every candidate
   either needs ffmpeg, which the appliance forbids (#2378), or brings its own accounts, its own settings pages
   and its own library next to Quark's. See [Recommended tools](#recommended-tools).
2. **Copy, never convert.** The Quark relays and records the bytes a channel sends and changes only the wrapper
   around them, which `sprocket` already does for uploaded videos. It never decodes or re-encodes a picture.
   This keeps the patent position of #2378 and keeps a small board cool. The cost is stated plainly under
   [What will not play](#what-will-not-play): a channel in a format a phone cannot decode stays unwatchable on
   that phone.
3. **Every stream goes through the Quark.** A client never talks to the TV provider. That hides the provider's
   address and password from every device, makes live TV work away from home through the access the household
   already has, and lets one provider connection serve the whole house.
4. **Internet playlists first, an antenna second.** Slices 1 to 6 need no hardware. The antenna path is a
   network tuner box (HDHomeRun), which needs no driver and nothing in `nix/`. Tuner cards and USB sticks are
   not planned.
5. **A recording is a file.** Recordings land in `TV/<Show>/Season NN/` or `Movies/<Title> (<Year>)/`, where the
   theater already looks (JN-VID-001, JN-VID-002). There is no second "recordings library" to browse or back up.
6. **Live TV is its own app with its own grant** (`livetv`), so an admin can leave Movies on for a child and
   Live TV off. It is designed so it can become one tab of the single Media app the owner described on #2893,
   if that app is built.
7. **Quark ships no channels.** No playlist, no provider list and no "find channels" button. The household
   brings the address its provider gave it.

## Scope

**Covered, from #2892:** adding, refreshing and removing playlists (M3U and M3U8); a channel list with search,
filtering by the playlist's own groups, country and language, hiding and favorites; a guide where the playlist
or the household supplies guide data (XMLTV); playing a channel in Quark's own video viewer.

**Covered, from #2893:** recording now, recording a program picked from the guide, recording by channel and
time, recording every new episode of a show; one recording pipeline for every kind of source; conflicts and a
full disk handled in plain words; choosing where recordings go; a network antenna tuner as a second source.

**Already built, and reused as it is:** "import existing media" is uploading into Files; "a common storage
location" is the `Movies` and `TV` folders; "whole-home access" is every Quark client plus remote access;
"browse and delete recordings" is the Videos page and the trash.

**Not covered here:**

- **The Media app.** James's comment on #2893 asks for one iTunes-like app with a tab per format, and his triage
  comment asks whether the DVR should move to its own issue. This document designs only live TV and recording.
  The Media app needs an issue of its own; see open question 1.
- **Converting a channel** to a smaller size or another format. That needs an encoder on the device.
- **Pausing and rewinding live TV.** The first build plays at the live edge. See open question 7.
- **Protected (DRM) channels,** tuner cards and USB tuner sticks, provider logins other than a playlist
  address, and skipping advertisements.

## What exists today that this reuses

- **The video viewer and its players.** `video_player` drives AVPlayer on iOS and ExoPlayer on Android, the web
  build uses the browser's `<video>` element, and Linux uses libmpv
  ([`docs/architecture/video-playback-matrix.md`](../architecture/video-playback-matrix.md)). Live TV adds no
  second player.
- **`sprocket`, the container library** (`internal/videos`). It reads a transport stream, the format nearly
  every TV channel arrives in, and rewrites one as a fragmented MP4 without decoding (`sprocket.Probe`,
  `sprocket.Remux`). That is the step that turns a raw recording into a file an iPhone and a browser will open.
  `pkg/util/transcodeutil` already says what such a rewrite keeps and drops.
- **The theater** (`internal/playback/theater.go`, `theater_names.go`). A folder named `Movies` or `TV` is a
  library by its name alone, on any drive, down to the account's own `users/<name>/TV`. Episodes are grouped
  from `S01E03` in the file name. Watched state, resume, chapters and the next-episode countdown come with it
  (JN-VID-003, JN-VID-006, JN-FB-047).
- **The job queue** (`pkg/util/jobutil`). A job survives a restart, can be canceled and retried, shows on the
  Jobs page (JN-JOB-001 to JN-JOB-004), and is picked up by another instance when its owner stops beating
  (#2966). A recording is a job.
- **The file layer** (`pkg/vfs`). Recordings are written and renamed through the namespace of the drive they
  land on, so a USB drive works as a recording drive, and a deleted recording goes to that drive's trash.
- **The feeds fetcher** (`internal/feeds/fetch.go`). `checkAddress` and `safeFetcher` already refuse an address
  that resolves inside the home network, pin the address they checked, bound what they read and keep the
  address out of every error message. A playlist or a guide is fetched the same way, and `SyncEngine` is the
  pattern for refreshing on a schedule with back-off.
- **The periodic runner** (`runPeriodically` in `internal/server/server.go`), which already starts due backups
  and feed syncs. It starts due recordings.
- **Free space and bounded work** (`storageutil.FreeBytes`, `pkg/util/iosemutil`), the event bus for the file
  tree, notifications, and per-account app grants (`pkg/util/authutil/apps.go`, #5325).
- **Finding a device on the home network.** `internal/cast` already discovers TVs. Finding a tuner box follows
  it, and the cast listener is the starting point for putting a channel on the living-room TV later.

## Recommended tools

### An existing DVR server: considered and not used

| Candidate                  | License                    | Why not                                                                                                                          |
| -------------------------- | -------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| Tvheadend                  | GPL-3.0                    | The most complete fit, but as packaged it links ffmpeg, which `system.forbiddenDependenciesRegexes` rejects (#2378). Its own web interface, accounts and recording rules are written for hobbyists. |
| Jellyfin                   | GPL-2.0                    | Live TV and recording depend on its own ffmpeg build. A second media server with its own users and library.                       |
| MythTV                     | GPL-2.0                    | Its own database server and front ends; far too heavy for a small board.                                                          |
| NextPVR, Plex, Channels    | closed                     | Not open source. Plex and Channels need a paid plan to record, and Quark's households are promised no subscriptions.             |
| Threadfin, xTeVe           | MIT                        | They only re-present a playlist to Plex or Jellyfin as if it were a tuner. They neither play nor record.                          |

Running any of them beside Quark would also mean a second sign-in, a second place where recordings live, and a
second thing to back up and update. The household would be asked to learn two products. The parts Quark lacks
are small next to the parts it already has: the player, the library, jobs, storage, accounts and remote access
are all built.

### What is used

- **`sprocket`** (already a dependency) for reading transport streams and rewriting them as MP4. Any gap the
  spike in slice 0 finds is fixed in `sprocket`, in its own repository.
- **Go's standard library** for the rest of the first build: an M3U channel list is a text file with one
  `#EXTINF` line per channel, and XMLTV is XML read one element at a time with `encoding/xml`. Neither needs a
  dependency. The relay is `net/http` and `io.Copy`.
- **`gohlslib`** (MIT, pure Go, from the MediaMTX author) is the one library worth a look, and only for slice 7,
  which has to cut a continuous stream into pieces. Slice 0 decides between it and a small in-repo cutter. A
  new dependency is the owner's call (open question 8).
- **`iptv-org/iptv`**, named on #2892, is used as a reference for the playlist format and as a source of test
  fixtures written by hand in its style. Quark never downloads it, bundles it or links to it from the app.

## How it works

### Sources and channels

A **source** is where channels come from. An admin adds one in the Live TV app: a playlist address, a playlist
file picked from Files, or (slice 7) a tuner box found on the home network. The provider's address often
carries the household's password, so it is stored for the server only, is never sent to a non-admin client and
is scrubbed from errors, as feed addresses are.

Reading a playlist produces **channels**: a name, a logo, a group, and where present a country, a language and
the id that matches the guide. Channels keep a stable identity across refreshes so that favorites, hidden
channels and scheduled recordings survive the provider reordering its list.

- **Hidden** is the household's choice, made by an admin: a hidden channel is gone for everyone. A playlist
  with more than 200 channels arrives with every group switched off and the admin ticks the groups to keep, so
  nobody faces ten thousand channels on first open.
- **Favorites** are each account's own.
- Search and the group, country and language filters work on what the playlist says. Quark looks nothing up
  online.

### Watching

The client asks the Quark for a channel and plays the address it gets back in the existing video viewer. The
Quark fetches the stream and passes the bytes on.

- **A channel that already comes in pieces** (HLS, which most internet channels are): the Quark relays the
  playlist with every address rewritten to point at itself, and copies each piece through as it is asked for.
- **A channel that comes as one endless stream** (a tuner, and some providers): the Quark cuts it into pieces
  at picture boundaries it can find without decoding, and serves the same kind of playlist (slice 7).

One connection to the provider is shared by everyone watching that channel, and it closes shortly after the
last viewer leaves, so a tablet left on a channel does not hold the household's only provider connection
overnight. Memory per channel is a fixed buffer; nothing is held whole (`AGENTS.md`, Streaming and memory).

### What will not play

Because the Quark never converts, a channel plays only where the device can decode it.

- Internet channels are almost always H.264 video with AAC sound, which every client plays.
- **Antenna television in the United States is MPEG-2 video.** iPhones, iPads and browsers do not decode it.
  It plays on the Linux client and on most Android devices, and it records fine. This is the main reason the
  antenna path comes second and is labeled honestly in the app: "This channel can't be shown on this device."
- Browsers differ on live streams. Safari plays them; recent desktop Chrome does too; Firefox does not. Slice 0
  measures this on real devices before the app promises anything on the web.

### The guide

Guide data is an XMLTV file: the playlist names one, or the admin pastes an address. Files run to hundreds of
megabytes, so the Quark reads one as a stream with a hard size limit and keeps only what it will show:
programs for channels the household kept, from yesterday to seven days ahead. It refreshes twice a day.

A channel with no matching guide entry says "No guide for this channel" and can still be watched and recorded
by time. Quark does not buy guide data and does not ask the household to.

### Recording

One pipeline serves every source. A recording has a channel, a start, an end and a name.

1. **Scheduling.** Record now, pick a program in the guide, or enter a channel and times. "Record every new
   episode" (slice 6) is a rule that turns matching guide entries into scheduled recordings as the guide
   refreshes. Recordings start one minute early and end three minutes late, because broadcasts run over.
2. **Running.** The periodic runner queues a recording job when its time comes. The job opens the channel
   through the same relay a viewer uses and copies the stream into a partial file on the drive the recording
   will live on. If the Quark restarts, or another instance takes the job over, it carries on into the same
   recording and the gap is noted on it.
3. **Finishing.** A second job rewrites the transport stream as MP4 with `sprocket.Remux`, moves it into the
   library through the VFS, publishes the file event and sends a notification: "Recorded: Antiques Roadshow".
   When the rewrite is not possible the original `.ts` file is kept and placed instead; nothing is thrown away.
4. **Naming.** A program the guide marks as a film goes to `Movies/<Title> (<Year>)/`. Everything else goes to
   `TV/<Show>/Season NN/<Show> S01E03.mp4` when the guide gives a season and episode, and to
   `TV/<Show>/<Show> 2026-12-25.mp4` when it does not. The theater does not group dated names yet; slice 6
   teaches it to.
5. **Where.** By default the `TV` and `Movies` folders in the shared `groups/everyone` space, created on first
   use. An admin can point recordings at another folder or a USB drive.

**Conflicts.** Each source has a number of streams it allows at once: one by default for a playlist, the tuner
count for a tuner box. Scheduling a recording that would exceed it says so at once ("The TV service allows one
channel at a time, and News at Ten is already being recorded then") and offers to keep one or the other. At
run time a recording wins over someone watching, who is told why the channel stopped.

**A full disk.** A recording is not scheduled or started when the drive is below a reserve, and a running one
stops cleanly at the reserve and keeps what it has. The household is told which drive is full and what was not
recorded. Quark never deletes a household's own files to make room. The only automatic deletion is the opt-in
"keep the latest N episodes" on a series rule, which removes only that rule's own recordings, to the trash.

### What the database holds

Sources, channels, favorites, scheduled recordings and series rules are small, change under more than one
instance and are needed for a claim that must not double-start a recording, so they are tables. The guide is a
bounded cache that can be rebuilt and is also a table, because the guide page, search and series rules all query it by
time and title. The raw XMLTV file is never stored in the database. Recorded video is files only. Migrations
only add (#2970).

### The app

`AppLiveTV = "livetv"` in `grantableApps`, routes under `/livetv/<tab>` through `tabbedRoutes`, endpoints under
`/api/v1/livetv` mounted with `mountAppRouters`. The upgrade migration grants it to nobody: a household that
never adds a TV source never sees a new drawer entry. An admin switches it on per account in Settings > People.

## Legal and household caveats

None of this is legal advice, and the rules differ by country. They shape the design as follows.

- **Where channels come from is the household's responsibility, and Quark stays out of it.** Many playlists
  passed around online carry channels without the right to. Quark ships no playlist, suggests no provider and
  has no directory. The add-a-source screen says once, in plain words, to use only a service the household is
  entitled to.
- **Recording for the household's own later viewing** is permitted in many countries and narrower in others,
  and a provider's terms can forbid it regardless. Quark records only what a signed-in household member asked
  for, on the household's own device.
- **Recordings are for the home.** A recording is a file, so Quark's share links could send it to anyone.
  Passing recordings outside the household is where personal use usually ends. See open question 5.
- **Protected channels are never unlocked.** A stream protected by Widevine, FairPlay or PlayReady, or a tuner
  channel flagged as protected, is shown as "This channel is protected and can't be played here." Working
  around that protection is unlawful in most places and is out of scope for good.
- **Watching away from home** uses the provider's service from another place, which some providers and some
  national TV licenses restrict. It also uses the home's upload speed: an HD channel needs about 5 to 8 megabits
  a second leaving the house.
- **No decoder is added to the device.** The patent position of #2378 is unchanged, at the cost described
  under [What will not play](#what-will-not-play).
- **One connection.** Most internet TV services allow one channel at a time per account. In a household that
  means a recording can stop someone's viewing. The app says so before it happens, not after.
- **Storage.** An hour of HD internet television is roughly 2 to 4 GB, and an hour from a US antenna can reach
  9 GB. A nightly series fills a small drive within weeks. The Recordings tab shows how much room is left in
  hours of television, not gigabytes.
- **Backups.** Recordings can be recorded again or lived without; family photos cannot. Recordings should not
  crowd them out of a backup drive. See open question 4.
- **Children.** Live TV has no age ratings Quark can trust. The controls are the app grant per account and the
  household's hidden channels.
- **Guide data** belongs to whoever publishes it. Quark fetches only the address the household or its
  provider supplies, and keeps it on the device.
- **A dead channel is normal.** Public playlists are full of them. The app says "This channel isn't answering
  right now," not an error code, and never blames the household's setup.

## First build slices (ticket drafts)

Each is one reviewable pull request unless it says it is a stack. Backend and the app that consumes it are
stacked, backend at the bottom (`AGENTS.md`). Every app slice adds its journeys to a new
`docs/user-journeys/livetv.md`.

0. **`spike: measure live TV streams through sprocket and on every player`** — With hand-made fixtures and a
   handful of real public channels: does `sprocket.Remux` turn a recorded stream into an MP4 that plays
   (including one with an advertisement break, where the clock jumps); what each of the four players does with
   a relayed live stream, filled in as a table like the video playback matrix; peak memory of one relayed
   channel on a real board. Ends with a recommendation on `gohlslib` versus an in-repo cutter, and files
   `sprocket` issues for any gap. No app code merges.
   **Difficulty: hard (design judgment: the result decides the shape of slices 2, 5 and 7).**
1. **`feat: live TV sources and channels`** — Stack of two. Backend: `internal/livetv` with the `livetv` grant,
   the source and channel tables, M3U parsing behind a size limit, fetching through the feeds fetcher's address
   checks (shared, not copied), refresh on a schedule, hide, favorites, search and filters, Huma operations.
   App: the Live TV app with its Channels tab, add-a-source flow, the keep-these-groups step and empty states.
   **Difficulty: standard (a new domain package and page on established patterns).**
2. **`feat: watch a live channel through the Quark`** — Stack of two. Backend: the relay for channels that
   arrive in pieces, one shared upstream per channel, closing when idle, a per-source stream limit, protected
   and dead channels reported as such. App: play from the Channels tab in the video viewer, with the plain
   messages for a channel that will not play here.
   **Difficulty: hard (streaming under a memory bound, shared upstream lifetime, careful review).**
3. **`feat: the TV guide`** — Stack of two. Backend: streaming XMLTV import with limits, the bounded guide
   table, matching channels to guide entries, now-and-next and a time-window query. App: the Guide tab as a
   grid on a wide screen and a per-channel list on a phone, with now-and-next on each channel row.
   **Difficulty: standard (bounded parsing and a new layout widget in `quark_widgets`).**
4. **`feat: record a program`** — Backend only. The recordings table, the periodic start, the recording and
   finishing job kinds, restart and takeover, the free-space reserve, conflict detection, naming and placement
   in `TV` and `Movies`, file events and notifications.
   **Difficulty: hard (design judgment on failure handling; cross-package: jobs, VFS, storage, playback).**
5. **`feat: the Recordings tab and record from the guide`** — App, stacked on slice 4. Record now, record from
   a guide entry, record by channel and time, upcoming and in-progress recordings, cancel, the conflict choice,
   the room-left-in-hours line, and where recordings go.
   **Difficulty: standard (a page and controller over the slice 4 API).**
6. **`feat: record every new episode`** — Stack of two. Backend: series rules matched as the guide refreshes,
   skipping repeats where the guide marks them, opt-in keep-the-latest-N, and dated episode names grouped by
   the theater. App: the rule on a guide entry and a list of rules.
   **Difficulty: standard (rule matching and one new name pattern in `theater_names.go`).**
7. **`feat: an antenna tuner box as a TV source`** — Stack of two. Backend: cut a continuous transport stream
   into pieces without decoding, find an HDHomeRun on the home network, read its channel list and tuner count.
   App: "Find a tuner" in the add-a-source flow. Needs the hardware on a desk; see open question 3.
   **Difficulty: hard (stream cutting without a decoder; real hardware to verify).**
8. **`feat: put a channel on the living-room TV`** — Extend `internal/cast` from photos to a live channel on a
   DLNA television, which typically plays transport streams itself, MPEG-2 included. Depends on slice 2.
   **Difficulty: standard (extends the existing cast listener and session).**

Slices 0 to 5 are the first release worth announcing: watch, see what is on, record, find it in Videos.

## Open questions for the owner

1. **Is this the work wanted on #2893?** James's comment there asks for one Media app; his triage asks whether
   the DVR should move to its own issue. Recommendation: narrow #2893 to the Media app, track live TV and
   recording under #2892 and a new recording issue, and make Live TV a tab of Media if Media is built.
2. **Should this be built at all, given both issues are low priority and from outside the team?** It adds a
   domain package, five or more tables and a relay that runs for hours. Recommendation: run slice 0, then
   decide.
3. **The antenna.** Slice 7 needs an HDHomeRun bought and tested, and in the United States its channels will
   not play on iPhones or in most browsers. Recommendation: defer it until a household asks, and say so on
   #2893.
4. **Recordings and backups.** Recommendation: leave recording folders out of drive and offsite backups by
   default, with one switch to include them.
5. **Sharing recordings.** Should a share link to a recording be blocked, warned about or left alone?
   Recommendation: leave it alone in the first build and state the household rule once on the add-a-source
   screen.
6. **Who gets the app.** The design grants Live TV to nobody on upgrade. The alternative is admins only, so the
   add-a-source screen is one tap away. Which?
7. **Pause and rewind live TV.** It means writing every watched channel to disk continuously. Wanted in a later
   slice, or never?
8. **A web player.** If slice 0 finds a browser that cannot play a relayed channel, the fix is a web-only
   player library, which `AGENTS.md` asks to be requested explicitly. Accept that, or tell web users of that
   browser to use the phone app? The same answer covers whether `gohlslib` may be added as a Go dependency.
9. **Where recordings go by default.** The design uses `TV` and `Movies` in the shared `groups/everyone` space.
   Is a separate top-level `Recordings` folder preferred, at the cost of the theater not seeing it?
