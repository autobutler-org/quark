# Music Journeys

<!-- cspell:ignore MPRIS iTunSMPB alimiter SYLT USLT UNSYNCEDLYRICS Synchronised MOVEMENTNAME MOVEMENTNUMBER MUSICBRAINZ WORKID COMPOSERSORT -->

Covers the Music page (`/music/<tab>`): the songs, albums, artists and genres the Quark found in the audio files
the user can read, search over their tags, and the album and artist pages (#3283). The library is built by a scan
of every drive; see [`docs/architecture/music-library.md`](../architecture/music-library.md).

---

### JN-MU-001: Browse songs

**Preconditions:** User is logged in. The Quark has scanned at least one audio file the user can read.

**Steps:**

1. Open the drawer and tap **Music**, beside **Photos**, or navigate to `/music`.

**Expected result:**

- The app lands on `/music/songs`, the **Songs** tab, with **Albums**, **Artists** and **Genres** beside it.
- Each song shows its cover (or a disc placeholder), its title, its artist and album, and its length.
- Songs a computer backed up, in **Computer backup** in someone's home on any drive, are left out. They still show in
  Files and search. Moving a song out of that folder adds it to Music, and moving one in removes it (#5586).
- The app bar's refresh button, beside the brand button, fetches the library again. On a phone, where the bar has
  no refresh button, pulling the list down does.

**Notes:** The list is `GET /api/v1/music/tracks`, every page of it, in album order. Each tab has its own URL
(`/music/songs`, `/music/albums`, `/music/artists`, `/music/genres`), so reload and Back keep the tab. Rows are
keyed `music_track_<path>`.

---

### JN-MU-002: Play a song

**Preconditions:** JN-MU-001 passes.

**Steps:**

1. On any Music list, tap a song.
2. Close the player with its back button.

**Expected result:**

- The song opens in the audio player at its `/view/<path>` URL (JN-FB-043), on the drive it is on.
- Closing the player returns to the Music page it was opened from, where it was left: the search, scroll position and
  loaded songs are kept (#5728).

**Notes:** The viewer's URL carries `?from=` the Music URL, and `?serial=` for a song on an attached drive. The
songs after it in the list it was tapped in play next (JN-MU-010).

---

### JN-MU-003: Open an album

**Preconditions:** JN-MU-001 passes.

**Steps:**

1. Tap the **Albums** tab.
2. Tap an album.
3. Tap the back arrow in the app bar.

**Expected result:**

- Albums show as a grid of cards: the cover, the title, the album artist and year, and the track count.
- Step 2 opens `/music/albums/<albumKey>`, titled with the album, listing its songs in disc and track order.
- Step 3 returns to `/music/albums`.

**Notes:** The album URL deep-links: pasting it or reloading opens the same album. Cards are keyed
`music_album_<albumKey>`, the back arrow `music_back`.

---

### JN-MU-004: Open an artist

**Preconditions:** JN-MU-001 passes.

**Steps:**

1. Tap the **Artists** tab.
2. Tap an artist.
3. Tap **Songs** on the artist's page.

**Expected result:**

- Each artist row shows how many albums and songs credit them.
- Step 2 opens `/music/artists/<name>`, titled with the artist, on an **Albums** tab of their albums. Tapping one
  opens it as in JN-MU-003.
- Step 3 lists the artist's songs.

**Notes:** Artists are album artists: a song with no album artist tag is credited to its track artist. Rows are
keyed `music_artist_<name>`.

---

### JN-MU-005: Filter songs by genre

**Preconditions:** JN-MU-001 passes, with songs in at least two genres.

**Steps:**

1. Tap the **Genres** tab.
2. Tap a genre.
3. Tap the clear button on the **Genre:** chip.

**Expected result:**

- Each genre row shows how many songs carry it.
- Step 2 moves to `/music/songs`, showing only that genre's songs under a **Genre: <name>** chip.
- Step 3 lists every song again.

**Notes:** Rows are keyed `music_genre_<name>`; the chip `music_genre_filter`, its clear button
`music_genre_filter_clear`.

---

### JN-MU-006: Search music

**Preconditions:** JN-MU-001 passes.

**Steps:**

1. Type a word from a title, artist, album or genre into the search field above the tabs.
2. Tap a result.
3. Clear the field.

**Expected result:**

- Once typing pauses, the matching songs replace the tabs, best match first, each with the tag that matched under
  it. Nothing matching says "No matches".
- Step 2 plays the song as in JN-MU-002.
- Step 3 brings the tabs back.

**Notes:** `GET /api/v1/music/search`. The field is keyed `music_search`.

---

### JN-MU-007: An empty or scanning library

**Preconditions:** User is logged in. The Quark has no audio files the user can read, or is scanning.

**Steps:**

1. Navigate to `/music`.
2. When the library is empty and not scanning, tap **Upload music** (or, on the web, drop audio files onto the
   page) and pick one or more songs.

**Expected result:**

- While a scan is under way the page reads "Scanning your music" with no upload or scan buttons; otherwise "No music
  yet", with "Upload songs from this device. Music you put in Files shows up here too." under it.
- Every account gets a primary **Upload music** button. Tapping it opens the file picker filtered to supported audio
  formats (MP3, FLAC, M4A, AAC, OGG, OPUS, WAV, WMA; `.m4b` audiobooks belong to Books). Non-audio files picked or
  dropped are skipped and the page reports how many were left out.
- Uploads go to a `Music` folder through the Files upload queue (at the top of a chosen drive for an admin, or in
  `users/<username>/Music` on built-in storage for a member; name clashes ask as in Files). As songs land and are
  indexed, the page leaves the empty state and lists them without a refresh (JN-MU-009).
- An admin also gets a secondary **Scan music** button beside **Upload music**, which queues a scan (JN-MU-008) and
  shows the scanning state. A member does not see **Scan music**.
- When the scan finishes and finds music, the page lists it without a refresh (JN-MU-009).

**Notes:** `GET /api/v1/music/status`: `trackCount` 0 is the empty state, and a `scanJobId` means scanning. The
buttons are keyed `music_empty_upload` and `music_scan`.

---

### JN-MU-008: Rescan the music library (admin)

**Preconditions:** User is logged in as an admin.

**Steps:**

1. Navigate to `/settings/maintenance`.
2. Under **Keep it running**, in **Music library**, tap **Rescan music library**.

**Expected result:**

- The card reads "Scan queued. Its progress shows in Jobs." and the jobs badge shows the scan running.
- A member can't open Settings › Maintenance, so has no rescan.

**Notes:** `POST /api/v1/music/rescan` (admin only), which answers 202 with the queued job. The button is keyed
`rescan_music_button`, the line under it `rescan_music_status`.

---

### JN-MU-009: The page follows the library

**Preconditions:** JN-MU-001 passes, with the Music page open.

**Steps:**

1. In another window, upload an audio file to Files, or delete one.

**Expected result:**

- Once the Quark has read the file, the Music page lists it (or drops it) without a refresh.

**Notes:** The Quark publishes `music_library_changed`, debounced, when the library changes; the page fetches
again on it, and on a `resync` after its socket reconnects.

---

### JN-MU-010: Play through a queue

**Preconditions:** JN-MU-001 passes, with at least three songs listed.

**Steps:**

1. On Songs, an album or an artist, tap the first song.
2. Let it end, or tap **Next**.
3. Tap **Previous** within three seconds of the song's start.
4. Tap **Shuffle**, then tap **Repeat** until it reads "Repeat all", then "Repeat one".
5. Tap the **Queue** button in the player's bar.

**Expected result:**

- At the end of a song, or on **Next**, the next song in the list plays in the same player, and the address bar
  moves on to its `/view/<path>` URL, so a reload plays it. A photo frame showing Now playing follows it.
- **Previous** goes back a song near a song's start, and to the start of the song past three seconds.
- **Shuffle** plays the rest of the list in a random order. **Repeat all** goes back to the first song after the
  last; **Repeat one** plays the same song again when it ends. With repeat off, the player stops after the last
  song, and **Next** is disabled there.
- **Queue** lists the song playing, the songs queued by hand, and what plays after them.

**Notes:** #2983. The queue is kept on this device, for the account signed in, and comes back when the app
starts again (JN-MU-014); signing out or into another account stops the music and starts an empty one. An audio
file opened from Files plays as a queue of one. Buttons are keyed
`music_queue_shuffle`, `music_queue_previous`, `music_queue_next`, `music_queue_repeat` and `audio_player_queue`.

---

### JN-MU-011: Queue a song by hand

**Preconditions:** JN-MU-010's first step passes, and a song is playing.

**Steps:**

1. Go back to a Music list. On a song's menu (⋮), tap **Play next**; on another's, tap **Add to queue**.
2. Open a song from that list, then tap **Queue** in the player's bar.
3. Tap a queued song's remove button, then **Clear queue**.

**Expected result:**

- Each pick says so in a snack bar.
- The song picked with **Play next** plays straight after the song playing, then the one added to the queue, and
  then the rest of the list. Starting another song keeps them queued.
- Remove takes one song out of the queue, and **Clear queue** takes them all; the rest of the list still plays.

**Notes:** The menu is keyed `music_track_menu_<path>`, its rows `music_track_play_next_<path>` and
`music_track_add_to_queue_<path>`. In the queue sheet: `music_queue_queued_<index>`, `music_queue_remove_<index>`
and `music_queue_clear`.

---

### JN-MU-012: Play history

**Preconditions:** JN-MU-001 passes.

**Steps:**

1. Open a song from the library and let playback pass 30 seconds (or half its length for a song shorter than 60 seconds).
2. Close the player and return to `/music/songs`.
3. Tap a song in **Recently played** or **Most played**.

**Expected result:**

- Once playback crosses the threshold, the player records one play for the signed-in account.
- **Songs** shows **Recently played** and **Most played** strips at the top, with play counts shown on **Most played** cards.
- Tapping a history card opens the song in the player with that strip's tracks queued.

**Notes:** #3284. `POST /api/v1/music/plays` records plays per account; `GET /api/v1/music/history?sort=recent|most`
lists readable played tracks. The strips are keyed `music_recent_section` (`music_recent_<id>`) and
`music_most_section` (`music_most_<id>`).

---

### JN-MU-013: Read a song's lyrics

**Preconditions:** JN-MU-010's first step passes. The song playing has a `.lrc` file with the same name beside it
(`Song.mp3` and `Song.lrc`), or lyrics in its tags.

**Steps:**

1. Tap **Lyrics** in the player's bar.
2. Let the song play, scroll ahead through the lyrics, then tap **Back to current line**.
3. Tap a line further down.
4. Tap **Next**, then tap **Lyrics** again.

**Expected result:**

- On a phone, the lyrics fill the screen above a compact playback bar (play/pause, scrubber, previous, next). On a
  tablet or desktop (`>= 840 dp`), the controls sit on the left and the full-height lyrics sit beside them on the
  right.
- Timed lyrics (an `.lrc` file, or timed lyrics in the tags) highlight the line being sung and keep it centered as
  the song plays; tapping a line jumps the song there. Lyrics without times are plain text to scroll.
- Scrolling ahead in timed lyrics pauses auto-follow so the page does not yank back, and shows a **Back to current
  line** button. Tapping **Back to current line**, tapping any line, or leaving the scroll idle for five seconds
  returns to following playback.
- A song without lyrics says "No lyrics for this song yet" in plain English.
- On **Next** the lyrics move on to the next song. **Lyrics** again hides them.
- With reduced motion on, the lyrics jump to the current line instead of scrolling to it.

**Notes:** #4767, #3002. The Quark reads lyrics only from its own files, in this order: the `.lrc` beside the song,
then its tags (ID3 `SYLT`/`SLT` millisecond frames across all frames, ID3 `USLT`/`ULT`, Vorbis `LYRICS` and
`UNSYNCEDLYRICS`, MP4 `©lyr`, WAV embedded ID3 tags, and WMA `WM/Lyrics_Synchronised` and `WM/Lyrics`), then a
`.txt` beside it. Reading lyrics looks nothing up online (JN-MU-027 is the lookup a person asks for). A sidecar above 256 KiB is passed over. `GET /api/v1/music/lyrics`
also reports `editable` and `canEmbed`; `editable` is what offers the editor (JN-MU-029). The button is keyed `audio_player_lyrics`, the
layout `music_player_lyrics_sheet` (narrow) or `music_player_lyrics_split` (wide), the compact bar
`music_compact_playback_bar` (`music_compact_play`), the panel `audio_player_lyrics_view`, its lines
`music_lyrics_line_<index>`, and the resume pill `music_lyrics_resume_follow`.

---

### JN-MU-014: Keep listening from any page

**Preconditions:** JN-MU-010's first step passes, and a song is playing.

**Steps:**

1. Close the player with its back button, and go to another page, such as Files or Photos.
2. In the bar at the bottom of the page, tap **Pause**, then **Play**, then **Next**.
3. Tap the song's title in the bar.
4. Close the player again, and close the app. Open it again.
5. Tap **Stop** in the bar.

**Expected result:**

- Closing the player leaves the music playing. A bar at the bottom of every page shows the song's cover, title and
  artist and how far through it is, with **Play**/**Pause**, **Next** and **Stop**.
- The bar's buttons pause, play and move on to the next song, as the player's do.
- Tapping the title opens the full player on the song playing, without starting it again; the bar is hidden there,
  and while the keyboard is open.
- After a restart the bar shows the song the queue was on, paused, and **Play** plays it with the rest of the
  queue after it.
- **Stop** stops the music, empties the queue and puts the bar away.
- Signing out, signing in as someone else or switching Quark stops the music, puts the bar away and forgets the
  queue saved on this device.

**Notes:** #4764. The queue is saved in this device's app storage, tagged with a hash of the Quark and session it
belongs to, never sent to the Quark. The bar is `MusicMiniPlayer`, keyed `music_mini_player` (open the player),
`music_mini_player_play`, `music_mini_player_next` and `music_mini_player_close`.

---

### JN-MU-015: Control the music from the keyboard and the system

**Preconditions:** JN-MU-014's preconditions.

**Steps:**

1. On any Music page (`/music`, album, artist, playlist, smart playlist, composer or work) or in the open full
   player, press **Space**, **←** / **→**, **Shift+←** / **Shift+→**, **↑** / **↓**, **M**, **S**, **R** and **?**.
2. Focus the Music search field (or open a dialog such as **Edit info**), type letters including `m`, `s`, `r`,
   spaces and `?`, press **↑** / **↓**, then focus a button and press **Space**.
3. Navigate to another page such as Photos or a video player and press **Space** or the arrow keys.
4. In a browser, switch to another tab, then press the keyboard's play/pause, next and previous media keys.
5. Open the browser's or the operating system's media controls.
6. On a phone, switch to another app, or turn the screen off, then use the controls on the lock screen, in the
   notification (Android) or in Control Center (iOS).
7. On a Linux or macOS desktop, use the desktop's media controls (Control Center on a Mac) or the keyboard's media keys with the app in the
   background.

**Expected result:**

- On Music pages and in the full player (whenever a song is loaded):
  - **Space** pauses and plays (holding it toggles once; in a browser it does not scroll the page).
  - **←** / **→** seeks back and forward 10 seconds (15 seconds back and 30 seconds forward for long audio);
    holding an arrow keeps seeking.
  - **Shift+←** / **Shift+→** moves to the previous or next song (previous goes to the start of the song first past
    three seconds; at the end of the queue with repeat off, next does nothing and shows no error).
  - **↑** / **↓** turns the volume up or down 10% (see JN-MU-016); holding one keeps stepping. While a button or
    list row has keyboard focus, the arrows move focus as before instead.
  - **M** mutes and unmutes, **S** toggles shuffle, and **R** cycles repeat (off, all, one).
  - **?** (and the keyboard button in the full player's top bar on wider screens) opens the music shortcuts dialog.
  - Each player button's tooltip names its key (for example, "Pause (Space)", "Next (Shift+→)", "Mute (M)").
- Typing in any text field or while a dialog, menu or drawer is open never fires a shortcut. Pressing **Space** on
  a focused button activates that button once without double-toggling playback. When no song is loaded, playback
  shortcuts do nothing.
- Outside Music pages and the full player, in-app music keys do not fire so the photo viewer, video player and
  Slides keep **Space** and the arrow keys.
- The keyboard's media keys pause and play the song, move on to the next one in the queue and go back, as the bar's
  buttons do.
- The system media controls show the song's title, artist and album and how far through it is, and their buttons and
  seek bar control the player.
- The music keeps playing with the app in the background.
- A song with cover art shows it on the lock screen and in the notification.
- For long audio, the system controls skip back 15 seconds and forward 30 instead of only changing songs.

**Notes:** #4768, #4802, #5678, #6087. In-app shortcuts are handled by `MusicKeyboardShortcuts`; the help dialog is
keyed `music_shortcuts_dialog` (Close: `music_shortcuts_close`) and the full player's bar button is keyed
`audio_player_shortcuts` (hidden on compact phone widths). In the browser, background media keys use the Media
Session API. In the apps they use `audio_service`: on Android a media notification and a media foreground service,
so the system does not stop the app while music plays; on iOS the lock screen and Control Center; on macOS Control
Center; on Linux MPRIS over D-Bus. The Windows app plays music with no system media controls yet. Nothing leaves the
device but the cover, which comes from the Quark's thumbnails. Swiping the paused music's notification away ends it.

---

### JN-MU-016: Even out the volume between songs

**Preconditions:** JN-MU-010's first step passes. The library has songs tagged with ReplayGain values (a tagger
such as foobar2000 wrote them), from at least two albums, one much louder than the
other.

**Steps:**

1. In **Settings**, on **General**, under **Music volume leveling**, pick **Each song**.
2. Play a quiet song, then a loud one from another album.
3. Pick **Automatic**, then play an album from its first song, then shuffle it.
4. In the player, tap the mute button twice.
5. On a computer (the desktop app, or the web app in a browser window wider than a phone), drag the volume slider
   beside the mute button to about half, press **M**, press **↑**, then drag the slider to the far left and press
   **M** again. Reload the app, or close and reopen it, and open the player.
6. Open the player on a phone or tablet.
7. Pick **Off**.

**Expected result:**

- With **Each song**, the loud song plays about as loud as the quiet one. The change applies to the song playing at
  once, without restarting it.
- With **Automatic**, an album played in order keeps its own quiet and loud songs; shuffled, each song is leveled on
  its own.
- Turning mute off goes back to the leveled volume, not to full, and mute holds from song to song.
- The volume slider sets how loud the player plays on top of the leveling: a leveled song at half volume plays at
  half its leveled loudness. Muting keeps the slider's level and shows the slider at zero; **↑** or moving the
  slider unmutes. A level of zero reads as muted, and turning mute off at zero goes to half. The level is remembered on
  this device across reloads and restarts, and is not sent to the Quark.
- A phone or tablet, and a phone-width browser window, show the mute button without a slider; the device's own
  volume buttons set the volume.
- A song without ReplayGain values plays as it is. A song that would need turning up plays at full volume: the
  section says leveling only turns loud songs down.
- **Off** plays every song at the volume it was made.

**Notes:** #4765. The choice is this device's, kept in its app storage; it starts **Off**. The Quark reads the
values from each song's own tags (`GET /api/v1/music/gain`) and never measures loudness itself. The options are
keyed `settings_replay_gain_<off|track|album|auto>`. When one song runs straight into the next (JN-MU-019), the
next song's leveling applies a moment after it starts, not on its first sample.

The volume slider is #6087's `MusicVolumeControl`, keyed `music_volume_slider` beside the `music_volume_mute`
button. It shows on macOS, Windows and Linux (the apps, and a browser on those systems) at 600 dp wide or more.
The level is this device's (`musicVolume` in its app storage) and starts at full.

---

### JN-MU-017: Pick up an audiobook where you stopped

**Preconditions:** JN-MU-010's first step passes. Files holds an audiobook: an `.m4b`, or an `.mp3` of 20 minutes or
more, ideally with chapters in its tags (or a `Book.chapters.txt` beside `Book.mp3`). Two accounts can read it.

**Steps:**

1. Open the audiobook from Files and let it play for a minute, then pause it.
2. Close the player, then open the same file again, on this device or another signed in as the same account.
3. Tap the chapter's name under the controls, and pick a chapter. Tap the arrows either side of the name.
4. Sign in as the other account and open the same file.
5. Open a song shorter than 20 minutes, play a little, close it and open it again.

**Expected result:**

- The audiobook starts again where it was paused, give or take ten seconds when the app was closed without
  pausing.
- The row under the controls says which chapter is playing ("Chapter 3 of 12") and its name. Its arrows go to the
  next chapter, and back to the start of this one (or, within three seconds of it, the one before). Tapping the
  name lists every chapter, the one playing highlighted.
- The other account starts the audiobook from the beginning: each account has its own place.
- Played to the end, the audiobook starts from the beginning next time.
- A song always starts from the top, and nothing is remembered for it.

<!-- cspell:ignore chpl -->

**Notes:** #2984, #4932. `.m4b` files and detected audiobook folders are excluded from the music library and appear
in **Books** instead; a folder of audio files that makes one audiobook plays seamlessly across files in deterministic
natural order via `GET /api/v1/playback/audiobook`, with unified chapters and one account-level resume position stored
against the folder path. Positions are stored per account on the Quark (`/api/v1/playback`), and started audiobooks
appear in **Continue listening** (`GET /api/v1/playback/in-progress?kind=audio`), separate from videos' **Continue
watching**. Chapters come from a `.chapters.xml`, `.chapters.txt` or `.chapters.vtt` file beside the audio first, then
from its tags: ID3 chapter frames in an MP3, the Nero `chpl` chapter list of an M4A or M4B, or an M4B's QuickTime
chapter track (`tref`/`chap`) when no `chpl` list is present (`GET /api/v1/playback/chapters`). The row is keyed
`audio_player_chapter_bar`, its parts `music_chapter_bar_previous`, `music_chapter_bar_next` and
`music_chapter_bar_title`.

### JN-MU-018: Listen to an audiobook at your own pace

**Preconditions:** JN-MU-017's preconditions. The audiobook has chapters.

**Steps:**

1. Open the audiobook. Under the controls, tap the back 15 and forward 30 buttons.
2. Open the speed menu beside the mute button and pick 1.5x. Close the player, open a different audiobook, then a
   song.
3. Tap the moon and pick 15 minutes. Play, pause for a while, then play again.
4. Tap the moon again and pick **End of chapter**.
5. Tap the bookmark button, write a note, and tap **Add**. Play on a little, then tap the bookmarks button and pick
   the bookmark. Sign in as the other account and open the bookmarks.
6. On the web, use the browser's or the system's media controls to skip back and forward.

**Expected result:**

- The skips move back 15 seconds and forward 30, no further than the start or the end.
- Every long file on this device plays at 1.5x, up to 3x if picked; the song plays at normal speed. A song has the
  ten-second skips and no audiobook row.
- The moon shows the time left, counting only while playing, and playback pauses when it runs out. **End of chapter**
  pauses at the start of the next chapter, or at the end of the book in the last one, without moving on in the queue.
- The bookmark lists with its time and note, and picking it jumps there. The other account sees none of them.
- The system's skip controls move back 15 and forward 30 seconds.

**Notes:** #4931. Bookmarks are stored per account on the Quark (`/api/v1/playback/bookmarks`), at most 500 a file,
with notes of up to 500 characters. The speed is kept on the device. The row is keyed
`audio_player_audiobook_controls`, its buttons `music_audiobook_skip_back`, `music_audiobook_skip_forward`,
`music_audiobook_sleep`, `music_audiobook_add_bookmark` and `music_audiobook_bookmarks`.

---

### JN-MU-019: Play an album without gaps

**Preconditions:** JN-MU-010's first step passes. The library holds an album whose songs run into each other, a live
or classical album, as MP3 or Opus files.

**Steps:**

1. Open the album and play its first song. Seek to a few seconds before its end.
2. Listen as it moves on to the second song.
3. Queue another song with **Play next**, and seek to the end of the song playing.
4. Turn repeat to **one**, and seek to the end of the song playing.
5. Do the same in the browser.

**Expected result:**

- On Android, iOS and Linux, the second song starts on the sample after the first ends, with no silence and no
  click between them. The player and the mini bar move on to it without showing a load.
- The song queued with **Play next** follows the song playing the same way. With repeat one, the song starts
  over without a gap.
- In the browser there is a short gap between songs: shorter than loading each song at its end, but a gap.

**Notes:** #4804. Native builds play through libmpv, which is handed the next song while one plays and reads it
ahead (`prefetch-playlist`). FFmpeg drops the encoder delay and padding a file declares, such as an MP3's LAME
header or an Opus file's pre-skip. An AAC file's delay comes from its MP4 edit list or its iTunes `iTunSMPB`
tag, both of which FFmpeg's MP4 reader parses. Two songs with different sample rates or channel counts reopen the audio output
between them, which can leave a short gap. A browser's audio element cannot start a file on a given sample or trim
encoder padding, so the web only buffers the next song in a second element and starts it when the one before ends.
**End of chapter** on the sleep timer queues nothing, so playback stops there.

---

### JN-MU-020: Shape the sound with the equalizer

**Preconditions:** JN-MU-010's first step passes. Signed in.

**Steps:**

1. In **Settings**, on **General**, under **Equalizer**, turn on **Use the equalizer**.
2. Play a song and pick **More bass**, then drag the 31 and 62 sliders up and down while it plays.
3. Drag **Overall level** up.
4. Tap **Reset to normal**, then turn the equalizer off.
5. Sign in as another account on the same device and open the same section.
6. Do the same in the browser.

**Expected result:**

- Every change applies to the song playing at once, without restarting it, and to every song after it.
- While a band is turned up, the section says the music plays that many dB quieter so boosted sounds have room.
  Dragging **Overall level** above 0 dB never makes the music louder than it was made.
- **Reset to normal** puts every slider back to the middle; off, the music plays as it was made.
- The other account starts with the equalizer off: each account's equalizer is its own, on this device only.
- On Android, iOS and Linux the help text says the device has no limiter yet. In the browser it says a limiter
  softens any peak that is still too loud.

**Notes:** #4766. Ten bands an octave apart, 31 Hz to 16 kHz, each a peaking filter up to 12 dB either way, with
presets **Normal**, **More bass**, **Less bass**, **More treble**, **Clearer voices** and **Small speakers**. The
settings sit in the account's slot in this device's app storage and are never sent to the Quark. Native builds chain
one FFmpeg `equalizer` filter per band through libmpv's `af` property and fold the preamp into libmpv's volume; the
audio-only libmpv builds have no `alimiter`, so there is no limiter there yet. The browser runs the song through a
Web Audio graph (preamp, ten filters, a compressor set as a limiter), which it can only do for a song served from the
page's own origin, as a Quark serves its web app. Keys: `settings_music_eq`, `settings_music_eq_preset_<name>`,
`settings_music_eq_band_<0-9>`, `settings_music_eq_preamp`, `settings_music_eq_reset`.

### JN-MU-021: Scrub a voice memo on its waveform

**Preconditions:** JN-MU-010's first step passes. Files holds a recording as a `.wav`, an `.m4a` and an `.opus`, each
a minute or two long, in a folder the account may write. A second account may only read it.

**Steps:**

1. Open the recording from Files.
2. Tap two thirds of the way along the waveform, then drag along it.
3. Tab to the waveform and press the left and right arrow keys.
4. Close the player and open the recording again, on this device or another.
5. Sign in as the reading account and open it.
6. As the first account, open the `.m4a`, then the `.opus`, in a browser and on a phone.
7. Open a compressed recording nobody has measured in a desktop app.

**Expected result:**

- After a moment the progress bar becomes the recording's waveform, louder stretches taller, the part played in
  the accent color.
- A tap jumps playback to the moment under it, and a drag follows the finger. The arrow keys step five seconds back
  and forward, as a screen reader's increase and decrease do, and the ten-second buttons still work.
- Opened again, the waveform is there at once: the Quark kept it, so the recording is not measured twice.
- The reading account sees the waveform the Quark kept.
- A compressed recording gets its waveform the same way wherever the browser or phone can decode it.
- The desktop apps keep the plain progress bar until another device has measured the recording. So does a browser or
  phone with no decoder for the format, and a browser given a compressed recording longer than 15 minutes.

**Notes:** #4929. The Quark decodes no audio (#2378), so the app measures a WAV itself, streaming it once and
keeping only 512 peaks, and uploads them as the file's `peaks` part (`PUT /api/v1/thumbnails/{filePath}`). It reads
them back with `GET /api/v1/thumbnails/{filePath}?size=peaks`, which answers 404 with `clientRender` until someone
who may write the file has measured it. A reading account that opens a WAV nobody measured measures it for itself and
keeps nothing. An `.m4a` or `.opus` of up to 32 MiB is measured with the decoder the platform ships, not a bundled
one: `decodeAudioData` in a browser, `AVAudioFile` on iOS and `MediaCodec` on Android. The waveform is keyed
`music_waveform`.

---

### JN-MU-022: Build and play playlists

**Preconditions:** JN-MU-001 passes.

**Steps:**

1. Navigate to `/music` and tap the **Playlists** tab.
2. Tap **New playlist**, enter a name, and tap **Create**.
3. Open **Songs**, an album, or an artist's songs. On a song's menu (⋮) or an album card's menu (⋮), tap **Add to playlist** and pick the playlist.
4. Return to **Playlists** and tap the playlist to open `/music/playlists/<name>`.
5. Drag a track by its handle to reorder it, remove a track with its delete button, tap **Play**, then **Rename** and **Delete** the playlist.
6. Sign in as another account and open `/music/playlists` or visit `/music/playlists/<name>` directly.

**Expected result:**

- Step 2 creates `<name>.m3u8` under `users/<username>/Playlists/` on the internal drive and lists it on `/music/playlists`.
- Step 3 appends the selected song (or album's songs in order) as relative paths in the `.m3u8` file.
- Step 5 persists the new order and removal to disk, plays the available tracks in order through the audio player queue, renames the file and URL, and deletes only the `.m3u8` file without deleting any audio files.
- A track whose file is later deleted or unreadable stays in the playlist greyed out ("Missing file") rather than disappearing, and can still be reordered or removed. Moving a track or album folder inside Quark rewrites its path in the `.m3u8` file.
- Step 6 shows none of the first account's playlists and returns 404 on direct URL access.

**Notes:** #4371. Playlists live per user at `users/<username>/Playlists/*.m3u8` on the internal drive (no database rows), managed through `/api/v1/music/playlists`. Keys: `music_new_playlist`, `music_playlist_<name>`, `music_playlist_play`, `music_playlist_rename`, `music_playlist_delete`, `music_playlist_track_<index>`, `music_playlist_track_drag_<index>`, `music_playlist_track_remove_<index>`, `music_track_add_to_playlist_<path>`, and `music_album_add_to_playlist_<albumKey>`.

---

### JN-MU-023: Import and export playlists

**Preconditions:** JN-MU-022 passes. The user has a playlist file (`.m3u`, `.m3u8`, `.pls`, or `.xspf`) exported from another music player, containing songs on this Quark (some moved to different folders, some with Windows paths or URL-encoded names) as well as one or two songs not on this Quark.

**Steps:**

1. Open `/music/playlists`, tap **Import**, pick the playlist file, confirm or adjust its name, and tap **Import**.
2. Read the result dialog and tap **Open playlist**.
3. On the playlist page, tap **Export**, pick **Classic playlist (.pls)** (or **Standard playlist (.m3u8)** or **Detailed playlist (.xspf)**), and tap **Download**.
4. Return to `/music/playlists`, open a playlist's menu (⋮), and tap **Export**.

**Expected result:**

- Step 1 matches each song in the file against the signed-in user's readable library — first by relative path, then by moved folder/filename (with duration disambiguation and format upgrades), then by normalized title, artist, and duration tags — and never matches another account's private tracks. Remote stream URLs are skipped cleanly without making outbound network requests.
- Step 2 displays a plain summary (for example, `"14 of 16 songs found; 2 are not on this Quark"`) together with each unmatched song, and **Open playlist** opens the newly saved `.m3u8` playlist with any missing songs preserved in order.
- Steps 3 and 4 stream the playlist download in the chosen format with relative paths for internal-drive songs so other players can open it directly.

**Notes:** #3001. `POST /api/v1/music/playlists/import` caps uploaded playlist files at 4 MiB and 10,000 tracks, disables XML DTD/entity expansion on `.xspf`, and decodes legacy CP1252 `.m3u`/`.pls` lines safely. `GET /api/v1/music/playlists/{name}/export?format=m3u8|m3u|pls|xspf` streams the export directly from the caller's own `Playlists/` folder. Keys: `music_import_playlist`, `music_playlist_export`, `music_playlist_export_<name>`, `playlist_io_export_dialog`, `playlist_io_export_option_<id>`, `playlist_io_export_confirm`, `playlist_io_result_dialog`, `playlist_io_result_summary`, `playlist_io_result_missing_<index>`, `playlist_io_result_open`, and `playlist_io_result_close`.

---

### JN-MU-024: Listen with Symfonium, Amperfy, or another OpenSubsonic player

<!-- cspell:ignore opensubsonic OpenSubsonic subsonic Subsonic Symfonium Amperfy DSub scrobble formPost apiKeyAuthentication -->

**Preconditions:** User is signed in to an active account, has readable songs in the music library, and is on home
Wi-Fi or Quark Remote Access.

**Steps:**

1. Create a **Music app password** (scope `music:subsonic`) with a device label such as `Phone`, confirming the
   account's current password (`POST /api/v1/auth/device-passwords`), and read the server addresses and setup steps
   (`GET /api/v1/opensubsonic/info`).
2. Connect a third-party OpenSubsonic player:
   - **Symfonium (Android):** Open **Manage media providers**, tap **Add media provider**, choose **Subsonic**, and
     enter your Quark server address (for example `https://quark.local`, without `/rest`), your Quark username, and
     the one-time music app password (with or without dashes). On home Wi-Fi with Quark's self-signed certificate,
     turn on **Trust self-signed certificate** in the server settings.
   - **Amperfy (iPhone / iPad / Mac):** On the login screen, choose **Subsonic**, enter your Quark server address
     (using a trusted certificate such as Remote access or a custom certificate, without `/rest`), your Quark
     username, and the one-time music app password, and tap **Login**.
3. Browse artists, albums, folders, genres, and your playlists, search for a song, view album covers, play a song
   and scrub to the middle of the track.
4. Revoke the `Phone` music app password (`DELETE /api/v1/auth/device-passwords/{id}`), then try to refresh or play
   a song in that app.

**Expected result:**

- The music app shows only the songs, albums, artists, genres, folders, covers, and playlists that account can read;
  another household member's private music and playlists never appear and direct ID requests return OpenSubsonic
  error `70`.
- Audio streams directly in its original format with byte-range seeking (no server-side transcoding), covers load as
  server-re-encoded cached JPEGs, and plays recorded by the player appear in Quark's play history and Now Playing.
- Requests using the account's real password, `authKey`, session cookie, Bearer token, plaintext `p=` parameter, or
  an OPDS password are refused on `/rest/*`, and a `music:subsonic` password is never accepted on `/api/v1/*`.
- Requests from public internet IP addresses are refused with `403 Forbidden`.
- After step 4, the revoked music app loses access immediately without locking the owner out of Quark's main sign-in.

**Notes:** #3003. The OpenSubsonic v1.16.1 REST API is mounted outside `/api/v1` at `/rest/<method>` (also accepting
`/rest/<method>.view`), supporting XML and JSON (`f=json`), `formPost`, token+salt (`u`/`t`/`s`) and
`apiKeyAuthentication` (`apiKey`), and endpoints `ping`, `getLicense`, `getOpenSubsonicExtensions`, `tokenInfo`,
`getMusicFolders`, `getIndexes`, `getMusicDirectory`, `getGenres`, `getArtists`, `getArtist`, `getAlbumList2`,
`getAlbum`, `getSong`, `search3`, `stream`, `download`, `getCoverArt`, `scrobble`, `getPlaylists`, and `getPlaylist`.
Device passwords are managed at `/api/v1/auth/device-passwords` (reusing the shared `device_passwords` store from
#4921) and setup addresses and plain-language instructions come from `GET /api/v1/opensubsonic/info`. In the app
this is the **Music player apps** card on Settings > Account (#5424): **Add music app** asks for a device name and
the current Quark password, then shows the server address, username, one-time password and setup steps once;
**Setup instructions** shows the same without a password; the bin on a row removes that device after a
confirmation. Keys: `music_apps_card`, `music_apps_add`, `music_apps_show_guides`, `music_apps_device_<id>`,
`music_apps_remove_<id>`, `music_apps_revoke_confirm`, `music_apps_label_field`, `music_apps_password_field`,
`music_apps_create_submit`, `music_apps_address`, `music_apps_copy_address`, `music_apps_username`,
`music_apps_password`, `music_apps_copy_password`, `music_apps_guide_tab_<index>`, and `music_apps_reveal_done`.

---

### JN-MU-025: Browse classical music by composer, work, and recording

**Preconditions:** JN-MU-001 passes. The library holds audio files tagged with classical metadata (`COMPOSER`, `WORK` or shared `GROUPING`, `MOVEMENTNAME` / `MOVEMENTNUMBER`, `CONDUCTOR`, `ENSEMBLE`, `SOLOIST`, and optionally `MUSICBRAINZ_WORKID`) — including at least two recordings of the same work and one composer whose tracks carry `COMPOSER` with no `WORK` tag. A non-classical library holds only tracks with no `COMPOSER` or `WORK` tags.

**Steps:**

1. Open `/music` on a non-classical library and inspect the tab bar.
2. Open `/music` on the classical library, tap the **Composers** tab, and tap a composer with grouped works.
3. Tap a work on the composer's page to open `/music/works/<workKey>`.
4. Compare the recordings side by side and tap **Play whole work** on one recording (or tap movement 2 directly).
5. Use the breadcrumb (`Composers > <Composer> > <Work>`) to return to the composer, then open a composer whose files have `COMPOSER` tagged without `WORK`.
6. Open an album containing a grouped classical work on `/music/albums/<albumKey>`.

**Expected result:**

- Step 1 keeps the five existing tabs (**Songs**, **Albums**, **Artists**, **Genres**, **Playlists**) with zero classical clutter when `GET /api/v1/music/status` reports `hasClassical: false`.
- Step 2 reveals the **Composers** (`/music/composers`) and **Works** (`/music/works`) tabs automatically when `hasClassical: true`, sorting composers by `COMPOSERSORT` when tagged (and alphabetically by display name otherwise) while always showing natural names and plain counts.
- Step 3 opens the work page with a plain breadcrumb (`Composers > <Composer> > <Work>`) and lists every readable recording of that work — unifying recordings across albums by `MUSICBRAINZ_WORKID` first and conservative normalized `(composer, work_title)` second, with zero online lookups.
- Step 4 queues that recording's movements in playback order with shuffle turned off, playing seamlessly into the audio player. Recordings with more than eight movements collapse behind **Show all N movements**.
- Step 5 lists tracks lacking a `WORK` tag under **Albums & other tracks**, so a composer page never comes back empty.
- Step 6 groups movements under a work header with **Play work** and a link to the work comparison page, while untagged tracks render normally.

**Notes:** #2995. All classical metadata is derived strictly from embedded file tags (ID3v2, Vorbis/FLAC/Ogg/Opus, MP4/M4A, WAV `id3 `, and WMA) into `music_tracks` and `music_track_credits` (`ScannerVersion = 3`), with per-user read isolation on `GET /api/v1/music/composers`, `GET /api/v1/music/works`, `GET /api/v1/music/works/{workKey}`, and `GET /api/v1/music/people/{name}`, plus full-text search filters (`composer:`, `work:`, `conductor:`, `ensemble:`, `soloist:`, `catalog:`). Keys: `classical_composer_<name>`, `classical_work_<workKey>`, `classical_breadcrumb`, `classical_breadcrumb_<index>`, `classical_recording_<recordingKey>`, `classical_recording_play_<recordingKey>`, `classical_recording_expand_<recordingKey>`, `classical_movement_<path>`, `classical_work_header_<workKey>`, and `classical_work_header_play_<workKey>`.

---

### JN-MU-026: Create and listen to a smart playlist

**Preconditions:** JN-MU-022 passes. The user has played, rated, or favorited several readable songs across different genres and years.

**Steps:**

1. Open `/music/playlists` and tap **New smart playlist**.
2. Pick the **Played in the last month** quick starter (or combine rules such as **Genre is Jazz**, **Year is between 1958 and 1975**, **Rating is at least 4 stars**, and **Last played not in the last 30 days** with **all** or **any** matching, a sort order, and a song limit), check the live match count, and tap **Save**.
3. On `/music/smart-playlists/<name>`, review the plain-English rule summary and tap **Play** (or **Load more** on a large smart playlist).
4. Tap **Edit rules** to refine the criteria, tap **Save as playlist** to freeze the current songs into a regular `.m3u8` playlist, or tap **Export** and pick **Smart playlist rules (.nsp)** or a track-list format.
5. Sign in as another account and open `/music/playlists` or visit `/music/smart-playlists/<name>` directly.

**Expected result:**

- Step 2 writes a portable `.nsp` JSON rule file (up to 64 KiB, compatible with Quark v1 and Navidrome `.nsp` rules) inside `users/<username>/Playlists/`, enforces case-insensitive uniqueness across both `.m3u8` and `.nsp` names (409 on conflict), and opens `/music/smart-playlists/<name>`.
- Step 3 evaluates the rules on the server using indexed PostgreSQL queries scoped strictly to the signed-in account's readable tracks and per-user listening state (play history, `music_ratings`, and `music_favorites`), paginating lazily from the server rather than fetching every track up front.
- Step 4 updates the `.nsp` file, creates a frozen static `.m3u8` snapshot, or streams the requested export format cleanly.
- Step 5 shows none of the first account's smart playlists and returns 404 on direct URL access.

**Notes:** #3001. Smart playlist endpoints live at `POST /api/v1/music/smart-playlists`, `POST /api/v1/music/smart-playlists/preview`, `GET/PUT/DELETE /api/v1/music/smart-playlists/{name}`, and `POST /api/v1/music/smart-playlists/{name}/snapshot`, with per-account track ratings and favorites via `PUT /api/v1/music/tracks/rating` (sharing `music_ratings` and `music_favorites` with OpenSubsonic, #3003) and export support on `GET /api/v1/music/playlists/{name}/export?format=m3u8|m3u|pls|xspf|nsp`. Keys: `music_new_smart_playlist`, `smart_playlist_editor`, `smart_playlist_name_input`, `smart_playlist_preset_<id>`, `smart_playlist_match_mode`, `smart_playlist_rule_<index>`, `smart_playlist_add_rule`, `smart_playlist_plain_summary`, `smart_playlist_preview_count`, `smart_playlist_save`, `smart_playlist_header`, `smart_playlist_play`, `smart_playlist_edit`, `smart_playlist_snapshot`, `smart_playlist_export`, `smart_playlist_rename`, `smart_playlist_delete`, and `smart_playlist_load_more`.

---

### JN-MU-027: Look up a song's lyrics online

**Preconditions:** JN-MU-010's first step passes. Signed in as an admin. The song playing has a title and artist in
its tags, no lyrics in its tags, and no `.lrc` or `.txt` file beside it. The Quark can reach the internet.

**Steps:**

1. Play the song, tap **Lyrics**, and look for a way to find lyrics online.
2. Open **Settings > Apps**, find **Online lyrics**, and turn on **Look up lyrics online**.
3. Play the song again, tap **Lyrics**, then tap **Find lyrics online**.
4. Read what will be sent, correct the title or artist if needed, and tap **Send and search**.
5. Read the lyrics found, then tap **Save**.
6. Tap **Lyrics** on a song the service does not know, tap **Find lyrics online**, then **Send and search**.

**Expected result:**

- Step 1 shows only "No lyrics for this song yet": the lookup is off until an admin turns it on, and nothing is
  sent anywhere.
- Step 2's switch starts off and says in plain words what turning it on allows: "Quark will send the song title,
  artist, album, and length to LRCLIB (lrclib.net)". Only an admin sees it. Turning it on sends nothing.
- Step 3 sends nothing. It shows the song title, artist and album in fields the person can edit, the song's length,
  and a line saying the audio file and its file name are never sent. A file with no real tags starts with the title
  blank, so a private file name is never offered. **Send and search** stays off until there is a title and an artist.
- Step 4 shows "Looking for lyrics…", then the lyrics found, marked "Not saved yet". Nothing has been written to
  the person's files.
- Step 5 saves the lyrics as a `.lrc` file beside the song, and the player shows them as in JN-MU-013 from then on,
  with no further request. In a folder the person can only view, there is no **Save**, only **Close**.
- Step 6 says "No lyrics found" with **Check the details** to try other wording and **Close**.
- Asking again for the same song with the same details sends nothing: the Quark remembers the answer.
- When the service is slow or the Quark is asked too often, the details stay on screen with a plain sentence
  ("The lyrics service didn't answer. Try again in a little while." or "Too many lyrics searches just now. Wait a
  minute, then try again.").

**Notes:** #3002, design in [`docs/design/music-lyrics.md`](../design/music-lyrics.md) section 5 (Option L1). The
switch is the household setting `music.lyricsLookup` (`GET`/`PUT /api/v1/music/lyrics/lookup/settings`, `PUT`
admin-only). `POST /api/v1/music/lyrics/lookup` makes the Quark send one HTTPS `GET` to `lrclib.net/api/get` with
`track_name`, `artist_name`, `album_name` and `duration` and a `User-Agent` naming the Quark software: no cookie,
account, device id, path or file name, a 5-second timeout, a 256 KiB answer cap, redirects not followed, and a
per-account and whole-Quark rate limit (`429` with `Retry-After`, which also honors the service's own). Answers are
remembered per track under `cache/lyrics-lookup` in the data directory ("not found" for a week).
`POST /api/v1/music/lyrics/lookup/save` writes `<song>.lrc` and refuses to replace one (`409`). Nothing runs on a
scan, on play, or on opening the lyrics panel. Keys: `settings_lyrics_lookup`, `audio_player_lyrics_lookup`,
`lyrics_lookup_find`, `lyrics_lookup_title`, `lyrics_lookup_artist`, `lyrics_lookup_album`, `lyrics_lookup_send`,
`lyrics_lookup_cancel`, `lyrics_lookup_preview`, `lyrics_lookup_save`, `lyrics_lookup_retry`, `lyrics_lookup_close`
and `lyrics_lookup_error`.

---

### JN-MU-028: See everything one musician composed, conducted, and performed

**Preconditions:** JN-MU-025 passes. The library holds one person credited in more than one part — for example `COMPOSER` on one album and `CONDUCTOR` on another — and one conductor or soloist who is no album's `ALBUMARTIST`.

**Steps:**

1. Open a work at `/music/works/<workKey>` and look under a recording's **Play whole work** button.
2. Tap a performer's name beside **More from**.
3. Tap the **Recordings** tab, then a recording.
4. Open the person credited as both composer and conductor at `/music/artists/<name>`.
5. Open an album artist with no classical tags at `/music/artists/<name>`.

**Expected result:**

- Step 1 lists each tagged soloist, ensemble, and conductor of that recording once, as a link. A recording with no performer tags shows no links.
- Step 2 opens `/music/artists/<name>` for that musician. A conductor or soloist with no album of their own sees only the classical tabs, never an empty **Albums** tab.
- Step 3 lists each recording with the musician's part beside it (**Conductor**, **Ensemble**, **Soloist**, or the tagged instrument such as **Piano**), then the composer, year, and album. Tapping one opens its work page, or its album when the tracks carry no work.
- Step 4 shows **Works composed** and **Recordings** on the same page, after **Albums** and **Songs** when the person is also an album artist.
- Step 5 shows **Albums** and **Songs** exactly as before, with no classical tabs.

**Notes:** #2995. Reads `GET /api/v1/music/people/{name}`; a 404 means the name has no credits and is not an error. Keys: `classical_recording_performer_<recordingKey>_<name>`, `classical_person_recording_<role>_<recordingKey>`, and `classical_work_<workKey>`.

---

### JN-MU-029: Add, fix or remove a song's lyrics

**Preconditions:** JN-MU-010's first step passes. Signed in as someone who may change the folder the songs are in.
One song has no lyrics; another has lyrics in its tags with a typo.

**Steps:**

1. Play the song with no lyrics, tap **Lyrics**, then tap **Add lyrics**.
2. Type or paste the words, one line at a time, and tap **Save**.
3. Play the song with the typo, tap **Lyrics**, then tap the edit button in the corner of the lyrics.
4. Fix the word and tap **Save**.
5. Tap the edit button on the first song's lyrics again, tap **Remove lyrics**, then **Remove**.
6. Sign in as someone who can only view the folder and open **Lyrics** on the same songs.

**Expected result:**

- Step 1 opens **Add lyrics** with the song's title under the heading and an empty box. **Save** stays off until
  something is typed.
- Step 2 closes the editor and shows the lyrics straight away, as in JN-MU-013. Pasting lyrics that carry a time
  before each line (the contents of a `.lrc` file) saves timed lyrics that follow the song.
- Step 3 opens **Edit lyrics** with the lyrics as they are. Timed lyrics show each line's time in brackets, with a
  note that leaving the times alone keeps the timing. **Save** stays off until something changes.
- Step 4 shows the corrected lyrics. The audio file is not changed: the lyrics are saved in a lyrics file beside
  it, which the Quark reads ahead of the song's own tags from then on.
- Step 5 asks "Remove lyrics from this song?" and says the lyrics go to the trash. After **Remove** the song shows
  "No lyrics for this song yet", and the lyrics file is in the trash to restore. **Remove lyrics** is offered only
  for lyrics saved beside the song, not for lyrics inside the audio file.
- Step 6 shows no **Add lyrics** and no edit button.
- A save that fails keeps the editor open with a plain sentence ("These lyrics are too long to save. Shorten them,
  then try again." above 256 KiB).
- With the online lookup on (JN-MU-027), a song with no lyrics offers **Add lyrics** beside **Find lyrics online**.

**Notes:** #5445, design in [`docs/design/music-lyrics.md`](../design/music-lyrics.md) section 3 (the sidecar half
of Option W1). `PUT /api/v1/music/lyrics` takes `{serial, relPath, text}`, reads `text` as it would a `.lrc` file
(a `[mm:ss.xx]` time before a line makes the lyrics timed), and writes `<song>.lrc`, replacing the one there; a
lyrics file on the internal drive is kept in version history first. `DELETE /api/v1/music/lyrics` moves
`<song>.lrc` to the trash. Both need write access on the audio file and the lyrics file (`403`), and publish
`upload` or `delete` for the lyrics file. Not built yet: the **Sync timing** tab, saving inside the audio file, and
**Edit lyrics** in a song's menu. Keys: `music_lyrics_add`, `lyrics_lookup_add`, `music_lyrics_edit`,
`music_lyrics_editor_dialog`, `music_lyrics_editor_text`, `music_lyrics_editor_save`, `music_lyrics_editor_cancel`,
`music_lyrics_editor_remove`, `music_lyrics_editor_error`, `music_lyrics_remove_confirm` and
`music_lyrics_remove_cancel`.

---

### JN-MU-030: Play music on a photo frame during the slideshow

**Preconditions:** A screen showing `/frame` and signed in (JN-PH-026), playing an album. The account showing has
music with albums, artists and at least one playlist.

**Steps:**

1. On the screen, tap the picture, then **Play music**.
2. Tap an album.
3. On the strip at the bottom, tap pause, play, next and previous.
4. Tap the song's title on the strip, then **−** and **+**.
5. Tap **Artists**, pick one, then **Play everything by** that artist. Open the player again, tap **Playlists**, and
   pick one.
6. On a screen several people share (JN-PH-082), tap the picture, then **Someone else**.

**Expected result:**

- Step 1 opens a list over the photos with **Albums**, **Artists**, **Playlists** and **Shuffle**. It needs no phone,
  because the slideshow goes on underneath.
- After step 2 the list closes, the first song plays from the screen itself, and a strip shows its cover, title and
  artist. The photos keep changing. The clock and a due reminder move up so the strip hides neither.
- Step 3 acts on this screen only. The phone's player, and **Now playing** (JN-PH-084), do not change.
- Step 4 opens the player in full, with the volume in steps of 10%. The screen remembers the volume and **Shuffle**.
- **Stop music** ends the music and the strip goes away, as it does after the last song.
- Step 6 stops the music at once, and nothing of the last person's songs or lists is left on the screen. Signing out,
  or a sign-in that ends, does the same.
- At night the photos go dark and the strip hides, but the music plays on. A tap wakes the screen and the strip.
- A song the browser cannot play, such as a WMA file, is passed over. If none of them play, the screen says so.
- If the Quark can't be reached, the screen says so and tries again every 30 seconds from the same place in the song.

**Notes:** #5675, design in [`docs/design/frame-bluetooth-audio.md`](../design/frame-bluetooth-audio.md). The player,
`player.js` and `player.css`, loads only when someone taps **Play music**. A Bluetooth speaker is paired in the
screen's own settings. A song whose tags say it is louder than the rest is turned down. The queue is kept in memory
only, so a reload stops the music. Element ids: `menu-player`, `player-strip`, `player-open`, `player`,
`player-albums`, `player-artists`, `player-playlists`, `player-shuffle`, `player-stop` and `player-close`.
