# Videos Journeys

Covers the Videos page (`/videos`): a theater over the folders named **Movies** and **TV**, with a poster per
film, each show's seasons and episodes in order, and the signed-in account's watched state on every tile
(#4709). Playing a video is the video viewer's (JN-FB-016); resuming and marking watched are JN-FB-047.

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
- A tile opens the film in the video viewer; closing the viewer comes back to `/videos/movies`.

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
- The listing is `GET /api/v0/playback/theater`. Folders and files the account cannot read are left out, on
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
