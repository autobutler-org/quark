# Videos Journeys

Covers the Videos page (`/videos`): a theater over the folders named **Movies** and **TV**, with a poster per
film, each show's seasons and episodes in order, and the signed-in account's watched state on every tile
(#4709). Playing a video is the video viewer's (JN-FB-016); resuming and marking watched are JN-FB-047.
Chapters and the next episode, which the viewer shows, are JN-VID-005 and JN-VID-006 (#4711, #4742). The small window
a video plays on in while the rest of Quark is used is JN-VID-007 to JN-VID-009 (#5840), and the
system's picture-in-picture is JN-VID-010 and JN-VID-011 (#5841).

---

### JN-VID-001: Films from a Movies folder

**Preconditions:** User is logged in. Files holds a folder named `Movies` at its top, or up to two folders
down (`Media/Movies`, or the account's own `users/<name>/Movies`), with `Heist (2019)/Heist (2019).mkv`, `Heist (2019)/poster.jpg`, and
`The.Matrix.1999.1080p.BluRay.mkv`.

**Steps:**

1. Open the drawer and tap **Videos**, or navigate to `/videos`.

**Expected result:**

- The page opens on its **Movies** tab, at `/videos/movies`.
- There is one tile per film, in title order: **Heist** with **2019** under it and the `poster.jpg` as its
  picture, and **The Matrix** with **1999**, whose picture is a frame of the video.
- A tile opens the film in the video viewer; closing the viewer comes back to `/videos/movies` at the same scroll
  position, with how far the film was watched (#5728).

**Notes:**

- A folder counts by its name alone, case and separators ignored: `Movies` or `Films` hold films; `TV`,
  `TV Shows`, `TV Series`, `Shows` or `Television` hold shows. Renaming a folder is how it is marked. Nothing
  is stored and nothing is looked up online.
- The title and year come from the file name, or from the film's folder when the file name has no year
  (`Heist (2019)/heist-1080p.mkv`). Two files with one title and year are one film.
- Folders named `Extras`, `Trailers`, `Featurettes`, `Behind the Scenes` and the like, and `sample` files, are
  left out.
- A poster is `poster.jpg` or `folder.jpg` (or `.jpeg`, `.png`) in the film's own folder; one loose in
  `Movies` itself is not any film's. Without one, the app renders a frame on this device and uploads it as the
  video's thumbnail, as Files does; the Quark decodes no video itself.
- The listing is `GET /api/v1/playback/theater`. Folders and files the account cannot read are left out, on
  every attached drive.

---

### JN-VID-002: A show's seasons and episodes

**Preconditions:** User is logged in. Files holds `TV/Harbor/folder.jpg`,
`TV/Harbor/Season 1/Harbor S01E02.mkv`, `TV/Harbor/Season 1/Harbor S01E01.mkv`,
`TV/Harbor/Season 2/01 - Return.mkv` and `TV/Harbor/Specials/Harbor S00E01.mkv`.

**Steps:**

1. Navigate to `/videos` and tap the **TV** tab.
2. Tap **Harbor**.
3. Tap **1. Return** under **Season 2**.

**Expected result:**

- After step 1 the URL is `/videos/tv`, and **Harbor** shows its `folder.jpg` and **3 seasons**.
- After step 2 the URL is `/videos/show?path=TV%2FHarbor`. **Season 1** lists **Episode 1** then
  **Episode 2**, **Season 2** lists **1. Return**, and **Specials** comes last. Each heading says how many of
  its episodes are watched.
- Step 3 plays the episode; closing the viewer comes back to the show.
- The bar's back button returns to `/videos/tv`.

**Notes:**

- The show is the first folder under the TV folder. A file loose in it names its own show
  (`TV/Other.Show.1x03.mkv`).
- The season comes from the file name (`S01E03`, `1x03`), else a `Season N`, `S01` or `Specials` folder,
  else 1. The episode comes from the file name (`S01E03`, `1x03`, `Episode 3`), or, inside a show's folder, a
  leading number (`03 - Title`). Episodes with no number follow the numbered ones, by name.
- The title after the number, with release tags such as `720p` dropped, is the episode's title.

---

### JN-VID-003: Watched state on every tile

**Preconditions:** JN-VID-001 and JN-VID-002 pass.

**Steps:**

1. Play **The Matrix** for a minute and go back to `/videos/movies`.
2. Mark **Heist** watched from the video viewer's menu (JN-FB-047) and go back.
3. Open the **TV** tab, open **Harbor**, and mark **Episode 1** watched.

**Expected result:**

- **The Matrix** shows a bar for how far in it is, and sits in the **Continue watching** row at the top of
  both tabs. Its card resumes where it stopped.
- **Heist** shows a check and no bar.
- **Episode 1** shows a check, and **Season 1** reads **1 of 2 watched**. On the TV tab, **Harbor**'s bar
  shows how much of the show is watched; once every episode is, it shows a check instead.
- Signed in as another account, none of this shows: the state is per account.

---

### JN-VID-004: No Movies or TV folder yet

**Preconditions:** User is logged in. No folder in Files is named Movies or TV.

**Steps:**

1. Navigate to `/videos`.
2. Tap the **TV** tab.

**Expected result:**

- **Movies** says **No films yet** and that films put in a folder named Movies show up here.
- **TV** says **No shows yet** and that shows go in a folder named TV or TV Shows, one folder per show.
- On a phone, pulling either down fetches the theater again.

---

<!-- cspell:ignore mkvextract -->

### JN-VID-005: Chapters from a file beside a video or inside it

**Preconditions:** User is logged in. A folder in Files holds `Heist.mkv`, a film over half an hour long, and
beside it `Heist.chapters.txt`:

```text
CHAPTER01=00:00:00.000
CHAPTER01NAME=Opening
CHAPTER02=00:12:00.000
CHAPTER02NAME=The Plan
CHAPTER03=00:30:00.000
```

**Steps:**

1. Open `Heist.mkv` (JN-FB-016).
2. Tap the **Chapters** button in the player's controls.
3. Tap **Chapter 3**.

**Expected result:**

- The seek bar carries a thin tick at 12:00 and at 30:00. There is none at the very start.
- The sheet lists **0:00 Opening**, **12:00 The Plan** and **30:00 Chapter 3**, with the one playing
  highlighted.
- Step 3 closes the sheet and plays from 30:00. The same works in full screen.
- A video with no chapter file and no chapters inside it has no ticks and no **Chapters** button.

**Notes:**

- The chapter file is `<video name>.chapters.xml` (Matroska chapter XML, as `mkvextract` writes it),
  `.chapters.txt` (OGM chapter text, as above) or `.chapters.vtt` (WebVTT chapters), case ignored; with more
  than one, the XML wins, then the text. A `.chapters.vtt` is not offered as subtitles.
- From the XML, only the default edition's chapters that are not hidden or disabled count, and each chapter's
  first name. Sub-chapters are left out.
- A chapter file over 1 MiB, with over 1000 chapters, or that does not read as its format gives no chapters,
  as does one the account cannot read. The list is `GET /api/v1/playback/chapters`.
- A video with no chapter file the account can read shows the chapters stored inside it: an MP4's QuickTime
  chapter track, else its Nero chapter list, or a Matroska or WebM file's chapters, picked as the XML's are.
  A chapter file beside the video always wins, so a user can correct the chapters a file carries. Chapters
  inside a file that cannot be read within the reader's bounds (a truncated or damaged file) give none.

---

### JN-VID-006: The next episode plays after a countdown

**Preconditions:** JN-VID-002's `TV/Harbor` folder, with each episode at least a minute long.

**Steps:**

1. Open **Harbor**, play **Episode 1**, and seek to the last fifteen seconds.
2. Let it play.
3. Open **Episode 1** again, seek near the end, and tap **Cancel** on the card.
4. Open **Episode 2** and let it play to the end.

**Expected result:**

- With ten seconds left a card says **Up next**, **Harbor · S1 · E2** and **Playing in 10 s**, counting down,
  with **Play now** and **Cancel**. Pausing pauses the count.
- When Episode 1 ends, Episode 2 opens in the viewer and plays, and its URL is Episode 2's `/view` URL.
  Closing the viewer comes back to the show. Episode 1 is marked watched.
- After **Cancel** the card goes, and the video ends where it is.
- After Episode 2 the card offers **Harbor · S2 · E1** and **Return**: the last of a season goes on to the
  next season.
- **Season 2**'s last episode offers nothing: playback never moves on into **Specials**, and a special offers
  nothing after it.

**Notes:**

- A video is an episode when a folder above it, at the top of a drive or up to two folders down, is a TV
  folder (JN-VID-001's names). It does not matter whether it was opened from Videos or from Files.
- The order is the theater's (JN-VID-002), read from the show's own folder only. An episode the account cannot
  read is skipped. The lookup is `GET /api/v1/playback/next`.
- Under reduced motion the card's bar steps with each second instead of gliding.
- Opened from full screen, the next episode plays in the viewer rather than full screen.
- A video under a minute long never counts down.
- In the small window (JN-VID-007) a video ends where it is. No card shows, and the next episode doesn't open.

---

### JN-VID-007: Keep a video playing in a small window

**Preconditions:** User is logged in. Files holds two videos over a minute long.

**Steps:**

1. Open the first video from a folder and tap **Small window** in the player's controls.
2. Open Photos, Chat and Settings.
3. Drag the window by its picture, then press **Move to another corner** a few times.
4. Pause it and play it on.
5. Tap **Expand**, or the picture.
6. Tap **Small window** again, let it play, and tap **Close**.
7. Open the first video again, tap **Small window**, and open the second video.

**Expected result:**

- After step 1 the folder is back as it was, and the video plays on in the corner without a break.
- It keeps playing through step 2.
- In step 3 the window follows the finger and never leaves the screen. It stays below the app bar and clear of the music
  bar and the on-screen keyboard.
- Step 5 opens the video's page at the same moment, still playing. Closing that page goes back to the page it was
  expanded from.
- After step 6 the video stops. Its place is saved: **Continue watching** shows how far it got, and opening it
  again resumes there.
- In step 7 the second video opens on its page, and the first one stops with its place saved.

**Notes:**

- Videos opened from Photos and from Videos have the button too. A preview of an older version has none, and neither
  does a video being trimmed or edited.
- From a keyboard, Tab goes from the end of the page to the window's buttons. A screen reader reads the window as
  **Small window** with the file's name.
- Subtitles, chapters and the next episode are on the full page only.
- Signing out or switching to another Quark closes the window.
- Keys: `video_small_window_button`, `floating_window`, `floating_window_picture`, `floating_window_play`,
  `floating_window_move`, `floating_window_expand`, `floating_window_close`.

---

### JN-VID-008: Keep a chat video playing in a small window

**Preconditions:** User is logged in and chat is unlocked. A channel holds a video.

**Steps:**

1. Tap the video in the channel and tap **Small window**.
2. Open Files, then tap **Expand** on the window.
3. Tap **Small window** again and tap **Close**.

**Expected result:**

- The video plays on throughout, and step 2 opens its page over Files.
- After step 3 it stops, and its decrypted copy is deleted from the device.

**Notes:**

- Tapping the same video in the channel while it is in the window expands it.
- The save buttons show on the page only while the video's channel is open, since saving reads it from there.
- Locking chat closes the window on a chat video.

---

### JN-VID-009: One thing plays at a time

**Preconditions:** User is logged in. Files holds a video and music, and a channel holds a voice message.

**Steps:**

1. Play music, then open the video.
2. Tap **Small window**, and play the music from its bar.
3. Play the video from the window.
4. Play the voice message.

**Expected result:**

- Opening the video pauses the music. In step 2 the music pauses the video, and in step 3 the video pauses the music.
- In step 4 the voice message pauses the video. Playing the video pauses the voice message.
- The paused one keeps its place.

---

### JN-VID-010: Take a video out of Quark with picture-in-picture

**Preconditions:** User is logged in. Files holds a video over a minute long. The device is one of: Chrome or Edge,
Safari 13.1 or later, Firefox 153 or later on a computer, a phone with Android 8 or later, or an iPhone or iPad.

**Steps:**

1. Open the video, play it, and tap **Picture-in-picture** in the player's controls.
2. Use another app, or another window on a computer.
3. Bring the video back: from the system's window, or with **Exit picture-in-picture** in the player's controls.
4. Tap **Picture-in-picture** again, let it play, and close the system's window.
5. Open the video again.

**Expected result:**

- After step 1 the video plays in the system's own window, and it goes on playing through step 2.
- On Android the whole app shrinks into the window, which shows the video alone: no buttons, bars or pages.
- After step 3 the video's page is as it was, at the moment the window had reached.
- After step 4 the video is paused and its place is saved. Step 5 resumes there.

**Notes:**

- The button is also in full screen and on a chat video. It is hidden where there is no such window: Firefox on Android,
  Android 7, and the macOS, Windows and Linux apps.
- When the system refuses, Quark says **Couldn't open picture-in-picture. Play the video and try again.**
- Closing the video's page, or tapping **Small window**, ends picture-in-picture.
- Browsers and iPhones show the video without its crop, turns and colors from **Edit video**. Android shows them.
- Key: `video_picture_in_picture_button`.

---

### JN-VID-011: Go to the home screen while a video plays

**Preconditions:** User is logged in on an iPhone or iPad, or on a phone with Android 12 or later. A video plays on its
page or in the small window (JN-VID-007).

**Steps:**

1. Go to the home screen.
2. Open Quark again.
3. Pause the video and go to the home screen.

**Expected result:**

- After step 1 the video plays on in the system's window.
- After step 2 it can be brought back, still playing.
- In step 3 no window opens.

**Notes:**

- On Android 8 to 11, and where the user has turned picture-in-picture off for Quark, the video pauses as Quark goes to
  the background and plays on when it is back.
