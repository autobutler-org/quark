# Photos Journeys

<!-- cspell:ignore PCHIP Lightroom -->

Covers the Photos page (`/photos`), including Quark photos, mobile device photos, albums, and favorites.

---

### JN-PH-001: Browse Quark photos

**Preconditions:** Image files exist on the Quark device.

**Steps:**

1. Navigate to `/photos`.
2. Ensure the **Quark** or **All** category tab is selected.

**Expected result:**

- Thumbnail grid of images stored on the quark is displayed.
- Images load with correct thumbnails.
- The pictures a PowerPoint import copied out of a presentation (JN-SL-028), in the `Talk_media` folder beside
  `Talk.qslide` or a numbered `Talk_(1).qslide`, are not listed: they stay in Files and in the presentation. Moving or
  renaming the `.qslide` away from that folder lists them again.

---

### JN-PH-002: Browse mobile device photos (mobile only)

**Preconditions:** Running on mobile (iOS or Android). Photo library permission is granted.

**Steps:**

1. Navigate to `/photos`.
2. Select the **Mobile** category tab.

**Expected result:**

- Thumbnails from the device photo library appear.
- Permission prompt appears if permission has not yet been granted; granting it shows photos.

---

### JN-PH-003: Open a photo in the image viewer

**Preconditions:** Photos are visible in the grid (JN-PH-001).

**Steps:**

1. Tap a photo thumbnail.

**Expected result:**

- Full-resolution image opens in the image viewer.
- User can pan and zoom. Taps, swipes and pinches on a phone work as in JN-FB-015.
- Navigating back returns to the photos grid.
- A Live Photo shows a LIVE badge. Pressing and holding the photo, or resting a mouse on the badge, plays its
  motion once with sound, faded in over the still in the same place and orientation, then settles back on the
  still. Letting go or moving off early fades back to the still. It never loops.
- Stepping onto a Live Photo from another photo plays the last moment of its motion once, muted. With reduced
  motion on, it does not.
- When the motion cannot be played (for example an iPhone's HEVC video in a browser that cannot decode it), the
  badge is disabled and its tooltip says so; pressing and holding does nothing.
- In the grid a Live Photo only carries the LIVE badge; nothing plays there.
- An HDR photo (a gain map from a recent Pixel, iPhone or editor: Ultra HDR, Apple's HDR gain map, or ISO 21496-1)
  shows an **HDR** badge. In a browser on an HDR screen the viewer loads the original and shows its highlights
  brighter than SDR; tapping the badge switches the photo to SDR and back. On an SDR screen, for a HEIC in a
  browser, and in the iOS and Android apps for now, the badge only marks the photo, its tooltip says it shows in
  SDR, and the photo looks as it always has. Thumbnails stay SDR. See
  [HDR photos](../architecture/frontend.md#hdr-photos).
- A panorama or a 360 photo opens to look around in instead of as a flat image (JN-PH-045).

---

### JN-PH-004: Paginate through Quark photos

**Preconditions:** More than one page of Quark photos exists (> page size, default 50).

**Steps:**

1. Navigate to `/photos`.
2. Scroll to the bottom of the grid.

**Expected result:**

- Additional photos load automatically (infinite scroll / pagination).
- No duplicate items appear.

---

### JN-PH-005: Adjust grid column count

**Preconditions:** User is on the Photos page.

**Steps:**

1. Use the column-count slider or pinch-to-zoom gesture to increase/decrease columns.

**Expected result:**

- Grid reflows with the new column count (min 1, max 8).
- Thumbnails resize proportionally.

---

### JN-PH-006: Upload a photo from the device

**Preconditions:** Running on mobile with photo library permission granted.

**Steps:**

1. Navigate to `/photos`.
2. Tap the upload/FAB button.
3. Select one or more photos from the device library.

**Expected result:**

- With more than one enabled storage device, the photos go to the default storage device (JN-SD-011) without
  asking. With no default storage device connected, or with it not enabled, an **Upload to device** sheet asks
  where the photos go and says why it opened. It starts on the device chosen last time (in Files or Photos) when
  that is still offered, and dismissing it uploads nothing.
- With more than one storage device listed, the **▾** beside **Upload**, or a long press on it on a phone, picks
  the photos and then opens the **Upload to device** sheet whatever the default is.
- A drive that is connected but not enabled is listed in that sheet as unavailable, with a note to mount it
  under Settings > Storage, and cannot be chosen. One such drive beside a single enabled device is enough for the
  sheet to open.
- If the storage devices cannot be listed, nothing is uploaded and a message says so.
- Upload progress is shown.
- After completion, the uploaded photo(s) appear in the Quark category. An admin's land in the top level of the
  chosen device.
- Signed in as an account that is not an admin, no device is asked for and there is no **▾**, even with several
  devices: the photos land in the account's home, `users/<name>` on built-in storage, which is the only place it
  may write (#5140).

---

### JN-PH-007: Mark a photo as a favorite

**Preconditions:** At least one photo is visible in the grid.

**Steps:**

1. Long-press a photo (or open its context menu).
2. Select **Favorite** (or tap the heart icon).

**Expected result:**

- Photo is added to your own Favorites category.
- Favorite indicator (heart icon) is visible on the thumbnail.
- Favorites belong to each account. Another account, an admin included, does not see your favorite and can favorite
  the same photo independently.

---

### JN-PH-008: View favorites

**Preconditions:** At least one photo has been favorited (JN-PH-007).

**Steps:**

1. Navigate to `/photos`.
2. Select the **Favorites** category tab.

**Expected result:**

- Only the photos you favorited are shown, not another account's favorites.
- Non-favorited photos are not visible.
- Each account has its own Favorites album, created the first time it is needed.

---

### JN-PH-009: Remove a photo from favorites

**Preconditions:** At least one photo is favorited (JN-PH-007).

**Steps:**

1. Navigate to `/photos` → Favorites.
2. Long-press the favorited photo (or open context menu).
3. Select **Remove from favorites**.

**Expected result:**

- Photo is removed from your Favorites listing. Another account that favorited it keeps its favorite.
- It still appears under its original category (Quark / Mobile / All).

---

### JN-PH-010: Create an album

**Preconditions:** User is on the Photos page.

**Steps:**

1. Open the album sidebar.
2. Tap **New album**.
3. Enter an album name.
4. Confirm.

**Expected result:**

- New album appears in the sidebar.
- Album is initially empty.
- Albums belong to the account that created them. Only you see your albums, an admin included; deleting an account
  deletes its albums but not the photos in them.
- Album names are unique within their folder among your own albums, ignoring case, and cannot contain `/`. Another
  account can have its own `Trips`. Top-level albums share one
  folder with Favorites and Inbox. A name already taken there (`trips` next to `Trips`) or containing `/` cannot be
  saved: the dialog says why ("There's already an album with that name here." or "Album names can't contain a
  slash.") and **Save** stays disabled.
- If the Quark still refuses the name, because another device took it first, a snack bar shows the same message and
  the sidebar is unchanged.
- Renaming an album from its actions (**Rename**) follows the same rules. The actions open from the album's menu
  button in the sidebar, a right-click, or a long press; Favorites and Inbox have none. Changing only the case of its
  own name is allowed.

---

### JN-PH-011: Add photos to an album

**Preconditions:** You own a user album (JN-PH-010). Photos are visible.

**Steps:**

1. Open the album from the sidebar (JN-PH-012).
2. Tap **Add Photos** in the app bar. The grid switches to All photos in "adding to album" mode, with the album
   named in the header.
3. Select one or more photos from the grid.
4. Confirm the selection.

**Expected result:**

- Selected photos are associated with the album. Another account's albums are never offered.
- The grid returns to the album, now showing the added photos, and the sidebar shows its new count.
- While picking, the photos the album already holds show checked and cannot be picked again.
- Adding a photo the album already holds changes nothing and says "Already in "<name>"", never "1 photo added".
- Canceling the selection (or pressing Escape) also returns to the album, with nothing added.
- System albums (Favorites, Inbox) show no **Add Photos** action.
- Photos can also be added from plain selection mode: **Select**, pick photos, then **Add to album** in the bottom bar.
- Picking many at once works here too (JN-PH-028), and a range or drag skips the photos the album already holds just
  as a tap does.
- On a computer a photo can also be dragged onto the album (JN-PH-102).

---

### JN-PH-012: View an album

**Preconditions:** You own an album with at least one photo (JN-PH-011).

**Steps:**

1. Open the album sidebar.
2. Tap an album.
3. Tap **All photos**, the first row of the album list.

**Expected result:**

- The album opens in place: the user stays on the Photos page, the grid shows only the album's photos, and the
  album's row is highlighted. The column slider, sidebar, and app bar stay put; the "Showing" categories hide while
  an album is showing.
- The URL names the album: `/photos?album=Trips` for a top-level album, `/photos?album=Trips/Japan` for one nested
  inside it. Reloading or sharing it lands on the same album.
- Links by album id (`/photos?album=12`) and names in a different case (`/photos?album=trips`) open the album too, and
  the URL is rewritten to the album's name. A name wins over an id, so an album named `2024` opens before the album
  whose id is 2024.
- Album names are unique within their folder, ignoring case, and cannot contain `/` (JN-PH-010), so the URL is a
  name path. Only an album from before that rule, one that shares its path with another or has `/` in its name, is
  linked by its id instead. An unknown name or id shows All photos at `/photos`, and so does another account's album
  id.
- Renaming the showing album updates the URL to its new name; deleting it returns to All photos.
- On a narrow screen, where the sidebar sits above the grid, tapping a row scrolls the grid back into view once the
  album's photos have loaded: one movement that stops at the top of the grid, or at the end of an album too short
  to fill the screen, with no overshoot or bounce. Under reduced motion it is a jump.
- Tapping a photo opens the viewer over the album's photos only.
- Each photo has a menu button; it opens, like a long press or a right-click on the photo, at the pointer. The menu
  offers **Add to another album**, plus **Make cover photo** and **Remove from album** (with a confirmation) in a user
  album or **Remove from favorites** in Favorites.
- **Make cover photo** makes that photo the album's cover (#4194): the album's row in the sidebar and its card among
  another album's sub-albums show it in place of the album glyph, on every device signed in to the account. Until
  one is chosen the cover is the photo added to the album last. A cover that moves stays the cover; one that is
  deleted or taken out of the album gives way to the photo added last again. Favorites, the inbox and collections
  keep their glyphs and offer no cover choice.
- An empty album says so: "Star a photo to add it here." for Favorites, and "Add photos to "<name>" from All
  photos." for a user album. An unreachable quark shows the disconnected view instead.
- Tapping **All photos** returns the grid to the library, in the category that was showing before, at `/photos`.
- The album chips in the photo viewer's metadata panel open the album the same way.

---

### JN-PH-013: View photo metadata and its caption

**Preconditions:** A Quark photo is open in the image viewer.

**Steps:**

1. Open the info panel or tap the info icon.
2. Type a caption in the **Caption** field at the top of the panel, and press Enter or click away.

**Expected result:**

- Metadata is shown: filename, date, dimensions, size, etc.
- The **Caption** section comes first. A caption the file already carries, written by a camera, Lightroom, Apple
  Photos or a Google Takeout export, shows in the empty field, marked **From the file**, without anyone typing it.
- The caption is saved when the field loses focus or Enter is pressed, never on each key. A typed caption replaces
  the file's in the panel and in search; clearing the field removes it, and the file's caption shows again. The
  photo file itself is never changed.
- A caption belongs to the photo, not the account: everyone who can open the photo sees the same one, in every
  album that holds it. An account that can only read the photo sees the caption as text, with no field; a photo
  with no caption shows no Caption section to that account.
- Moving or renaming the photo keeps its caption; deleting it removes the caption.

**Notes:**

- GET /photos/metadata carries `caption`, `embeddedCaption` and `canEditCaption`; PUT /photos/caption saves one,
  needs write access to the photo, and takes at most 2,000 characters (#4176).
- The file's caption is read once by the background index pass and kept with the photo's other indexed facts, so
  search never opens a file.
- While typing in the caption field, the viewer's keyboard shortcuts are off.

---

### JN-PH-014: Rotate a Quark photo

**Preconditions:** A Quark photo is open.

**Steps:**

1. Open the rotate action (toolbar or context menu).
2. Tap rotate left or rotate right.

**Expected result:**

- Photo is rotated and the change is persisted on the quark.
- Thumbnail in the grid reflects the new orientation.

---

### JN-PH-015: Copy a Quark photo

**Preconditions:** A Quark photo exists.

**Steps:**

1. Open context menu on the photo.
2. Select **Copy**.
3. Choose a destination folder.

**Expected result:**

- A copy of the photo appears in the destination.
- Original is unchanged.

---

### JN-PH-016: Share a photo

**Preconditions:** A Quark photo is in a folder the user owns, or the user is an admin.

**Steps:**

1. Open the photo in the image viewer.
2. Open the more menu and select **Share…**.
3. Pick an account or group, choose a level, and tap **Share**.

**Expected result:**

- The share sheet opens for that photo, the same as **Share…** in Files (JN-FB-027).
- The account or group can open the photo.

**Notes:**

- A photo from the device, rather than the Quark, has no **Share…**.
- To share a photo album with another household account, use **Share…** from the album's menu (JN-PH-094).

---

### JN-PH-017: Upload photos via drag-and-drop (web)

**Preconditions:** Running Quark in a web browser.

**Steps:**

1. Navigate to `/photos`.
2. Drag one or more photos, or a folder of them, from the OS file manager onto the page.

**Expected result:**

- The page highlights while the drag is over it.
- The photos upload on drop the same way as the upload button (JN-PH-006) — the same device choice with more
  than one device enabled, and the same stop when the devices cannot be listed — and appear in the grid.
- A dropped file that is not a photo is left out, and a message says how many were not uploaded. A drop with
  no photos in it uploads nothing and shows only that message.

**Notes:**

- Photos are recognized by extension: JPEG, PNG, GIF, WebP, HEIC and HEIF, TIFF, BMP, AVIF, JPEG XL (`.jxl`), and
  every camera RAW format in `rawImageMIMETypes` in `pkg/util/storageutil/storageutil.go` (#4200): `.raw`, `.cr2`,
  `.cr3`, `.nef`, `.nrw`, `.arw`, `.srf`, `.sr2`, `.orf`, `.rw2`, `.pef`, `.dng`, `.raf`, `.rwl`, `.x3f`, `.3fr`,
  `.iiq`, `.erf`, `.mrw`, `.srw`, `.kdc`, `.dcr` and `.mos`. SVG and video files are not photos here.
- The Quark decodes both AVIF (JN-PH-072) and JPEG XL up to 24 megapixels (JN-PH-088) itself. A JPEG XL over
  24 megapixels stays listed: a client whose platform decodes JPEG XL can render its thumbnail and view the
  original, while any other client reads **No preview on this device** on the tile and **This photo can't be
  shown here. You can still download it.** in the viewer.

---

### JN-PH-089: See a HEIC photo no app has made a thumbnail for

**Preconditions:** Logged in (JN-AUTH-002), with a HEIC photo (`.heic` or `.heif`) that reached the Quark without
an app uploading it, such as one copied onto a USB drive or extracted from an archive.

**Steps:**

1. Open `/photos` in a browser that cannot decode HEIC (most besides Safari), or on an Android phone.
2. Find the photo in the grid and tap it.

**Expected result:**

- The tile shows a thumbnail of the photo, the right way up.
- The viewer shows the photo upright, at screen size.

**Notes:**

- The Quark decodes the HEIC itself with libheif (#4202) and makes the thumbnail and preview from the file. One an
  app sent is used only when the Quark cannot decode the file. The Docker and NixOS images carry libheif.
- A Quark installed without libheif (`libheif-dev` on Debian and Ubuntu, `libheif` in Homebrew) uses a built-in
  decoder, which is slower, needs more memory and stops at 16 megapixels. A larger HEIC then waits for an app that
  can decode it, as every HEIC did before.
- An animated HEIC (an image sequence) and one over 64 MiB are not decoded.

---

### JN-PH-072: See an AVIF photo

**Preconditions:** Logged in (JN-AUTH-002), with an AVIF photo (`.avif`) on the Quark, such as one saved by an
Android phone. A fresh Quark is enough: nothing extra is installed.

**Steps:**

1. Navigate to `/photos` and find the photo in the grid.
2. Tap it to open it in the viewer.
3. Open the folder that holds it in Files, in the grid view.
4. Add it to an album and open the album, or show that album on `/frame` (JN-PH-026).

**Expected result:**

- The tile shows a thumbnail of the photo, the right way up, in Photos, Files, the album and Duplicates.
- The viewer shows the photo full size, upright, on the web, Android and iOS alike.
- `/frame` shows it in the slideshow like any JPEG.
- A copy of the same photo in another format is found as its duplicate.

**Notes:**

- The Quark decodes the AVIF itself, with a pure Go decoder, and sends the viewer a JPEG of it (#4201). An AVIF
  stored on its side with a rotation in the file is turned upright by that rotation alone, never twice by its
  EXIF orientation as well.
- An AVIF over 64 megapixels, or a 10- or 12-bit one whose decoded pixels would pass 256 MiB, has no thumbnail
  and no full view, as for any other format the Quark refuses as too large to decode.
- Editing an AVIF is not offered (#4207).

---

### JN-PH-088: See a JPEG XL photo

**Preconditions:** Logged in (JN-AUTH-002), with a JPEG XL photo (`.jxl`) on the Quark, up to 24 megapixels.
A fresh Quark is enough: nothing extra is installed.

**Steps:**

1. Navigate to `/photos` and find the photo in the grid.
2. Tap it to open it in the viewer.
3. Open the folder that holds it in Files, in the grid view.
4. Add it to an album and open the album, or show that album on `/frame` (JN-PH-026).

**Expected result:**

- The tile shows a thumbnail of the photo, the right way up, in Photos, Files, the album and Duplicates.
- The viewer shows the photo full size, upright, on the web, Android and iOS alike.
- `/frame` shows it in the slideshow like any JPEG.
- A copy of the same photo in another format is found as its duplicate.

**Notes:**

- The Quark decodes the JPEG XL itself, with a pure Go decoder, and sends the viewer a JPEG of it (#4653). A
  JPEG XL stored on its side with an orientation in its codestream is turned upright by that orientation alone,
  never twice by its EXIF orientation as well.
- A JPEG XL over 24 megapixels (or over 64 MiB) is refused on the Quark before pixel decoding to keep peak
  memory bounded on low-RAM boards. Its listing is unaffected; its grid thumbnail falls back to client
  rendering (showing **No preview on this device** where the platform cannot decode JPEG XL), and the viewer
  falls back to the original file so platforms that decode JPEG XL natively still show it.
- Editing a JPEG XL is not offered (#4207).

---

### JN-PH-018: Change the sort order

**Preconditions:** Photos are visible in the grid (JN-PH-001), an album (JN-PH-012), or a category tab.

**Steps:**

1. Tap the sort button in the app bar.
2. Choose **Taken, newest first**, **Taken, oldest first**, **Added, newest first**, **Added, oldest first**,
   **Name (A-Z)**, or **Name (Z-A)**. In a user album, **Custom** leads the list.

**Expected result:**

- The grid reloads in the chosen order: All photos, every category tab (Quark, Mobile, Favorites), and every
  album view.
- The choice is remembered across navigation and app restart, defaulting to **Taken, newest first** the first
  time.
- **Taken** goes by the capture date in the photo's EXIF data. A photo with none, or one the Quark has not read
  yet, goes by its date added instead. The Quark reads a photo's date the first time its thumbnail is made, and
  reads the rest of the library when it starts.
- **Added** goes by when the file arrived on the Quark, or, in an album, when the photo joined the album.
- A device photo has no filename to sort by, so a Mobile-tab name sort leaves those photos in the device's own
  order. Both date sorts order device photos by when the device took or saved them.
- **Custom** (#4194) shows the album in its own order and lets you rearrange it: drag a photo onto another with the
  mouse, or on a phone hold a photo a moment and drag it. The photo takes the other's place, and the order is kept on
  the Quark, so it holds after a reload and on another device. Until you move one, Custom lists the photos in the
  order they were added, oldest first; a photo added later goes at the end. There are no month headers or timeline
  in Custom, as under a name sort. Custom is that album's alone: the library and other albums keep the sort above,
  picking another sort in the album leaves Custom, and picking Custom again brings the order back. Favorites, the
  inbox and collections have no Custom order.

---

### JN-PH-019: Change the album sort order

**Preconditions:** The album sidebar lists at least one user album (JN-PH-010).

**Steps:**

1. Tap the sort button beside **New album** in the sidebar's **Albums** header.
2. Choose **A–Z**, **Z–A**, **Newest**, or **Oldest**.

**Expected result:**

- The user's albums reorder at once, sub-albums included, without reloading. Newest and Oldest go by when the
  album was created; names ignore case.
- The system albums (Favorites and the inbox) stay at the top in every order.
- The choice is remembered across navigation and app restart, defaulting to **A–Z** the first time.

---

### JN-PH-020: Browse photos by year, month and day

**Preconditions:** Photos are visible in the grid (JN-PH-001), an album (JN-PH-012), or a category tab, sorted
by date (JN-PH-018).

**Steps:**

1. Scroll through the grid.
2. Drag the thumb of the timeline down the grid's right edge, and let go.
3. Pinch the grid closed, twice, then tap a year, then a month. On a wider window, the **Years**, **Months**
   and **Days** toggle in the top bar does the same from the keyboard.

**Expected result:**

- **Days**, the level Photos opens at, puts photos under day headers such as **Saturday, March 15, 2025**, in
  the grid's sort order, headed by the date that sort goes by: a photo taken in 2019 and uploaded today is under
  its 2019 day when sorted by date taken, and under today when sorted by date added. The header of the day in
  view stays pinned to the top of the grid until the next one pushes it out.
- The whole library is laid out at once, however large: a stretch whose photos have not arrived yet shows plain
  squares under its month's header (**March 2025**), and fills in as it comes into view. Only what comes into
  view is fetched.
- The timeline down the right edge marks each year, with a busy year taking more of it. Dragging its thumb jumps
  straight to that point of the library; a card beside the thumb names the month under it, and shows only while
  the thumb is held, never while the grid scrolls on its own. Letting go fetches the photos where it landed, and
  nothing between there and where it started: with 20,000 photos over ten years, 2017's photos show within a
  second. Focused from the keyboard, the arrow, Page Up/Down, Home and End keys move it a month at a time or to
  either end, and a screen reader hears it as a slider naming the month.
- A pinch closed goes from **Days** to **Months**, one row of small photos per month with its count, and then to
  **Years**, one cover per year with its count. Spreading the fingers goes back. Tapping a year opens **Months**
  at that year, and tapping a month opens **Days** at that month. Zooming out from **Days** opens **Months** at
  the month that was on screen. With reduced motion the levels swap without the zoom animation.
- Nothing floats over the photos while the grid scrolls: the pinned header is the only date indicator.
- In an album sorted by date added, a photo is filed under the day it was added to the album. A photo with no
  date sits under **Unknown date**.
- Under a name sort there are no headers, no timeline and no zoom levels. A search, and the library while the Quark
  is still organizing dates (**Organizing dates…**), show **Days** alone, without the timeline.
- The **All** tab lists Quark photos before device photos, so a day, and a month on the timeline, can appear once
  for each.

---

### JN-PH-021: Act on a library photo from its menu

**Preconditions:** Quark photos are visible under All photos (JN-PH-001), outside any album, and Demo mode is off.

**Steps:**

1. Tap a photo's menu button, or right-click the photo.
2. Choose **Add to album**, **Favorite** (or **Unfavorite**), **Download**, **Share…**, **Copy**, **Duplicate**,
   or **Delete**. With one photo selected, Ctrl+C (Cmd+C on a Mac) does what **Copy** does.

**Expected result:**

- The menu opens at the pointer, or under the button, and the action runs as it does from the image viewer's
  More options. **Duplicate** and **Delete** reload the grid; **Delete** asks first and moves the photo to the
  trash.
- **Copy** puts the photo on the system clipboard as a PNG at most 2048 px on its longest side, ready to paste into
  another app, and confirms with "Copied to clipboard". It works in the web app over HTTPS; elsewhere the entry is
  disabled, and Ctrl+C says why.
- A long press on the photo still starts selecting, as before. A device photo has no menu, since there is nothing on
  the Quark to act on.
- A HEIC or HEIF photo downloads in the format chosen under Settings > General > **Photo downloads** (#4188):
  **Original** (the default) saves `IMG_0001.HEIC` byte for byte, and **Most compatible (JPEG)** saves `IMG_0001.jpg`
  at full size, upright, and keeping the photo's EXIF (capture date, camera). Each option carries a short note saying
  what it means. The choice follows the account, so every phone and browser it signs in on downloads the same way.
  This applies to **Download** here, in the image viewer, and in Files (Drive); other formats always download as
  stored.
- Beside **Download**, a HEIC photo's menu, here and in the image viewer's More options, offers the other format for
  that one photo: **Download as JPEG** under Original, **Download as HEIC** (or HEIF) under Most compatible. Settings
  stays as it is.
- The phone or browser doing the download converts it; the Quark sends the file as stored. The
  choice and the entry show on iOS, Android and the web app, and not in the desktop apps, which cannot decode HEIC.
  A browser that cannot decode HEIC either (most besides Safari) saves the original and says that it could not
  convert it. Downloading a selection or a folder zip gives the files as stored, less their location (JN-PH-042).

---

<!-- cspell:ignore CMYK -->

### JN-PH-022: Clear out duplicate photos

**Preconditions:** Demo mode is off, and the library holds copies of the same photo. Quark hashes a photo when it
renders or receives its thumbnail, and hashes the rest of the library in the background each time it starts, so a copy
added outside Quark shows up once its thumbnail loads or after the next restart.

**Steps:**

1. On All photos, tap **Duplicates** in the app bar (`/photos/duplicates`).
2. Tap a copy to switch it between **Keep** and **Delete**, or tap **Select suggested** to mark every identical copy
   but one.
3. Optionally, when a picture is saved in more than one format, pick a format from **Keep: Any** in the app bar.
4. Tap **Delete N photos**, check the copies the confirmation lists, and confirm.

**Expected result:**

- Photos are grouped as **Identical copies** (the same file) or **Similar photos** (alike, but maybe edited or
  resized). Each copy shows its name and folder, and its drive when it is not on the internal one.
- Every copy starts marked **Keep**, and no delete bar shows until a copy is marked **Delete**. **Select suggested**
  marks every copy but one in each identical group and never touches similar photos; it is offered while an identical
  group still has a spare copy unmarked. A group always keeps at least one copy.
- While copies are marked, the bar at the bottom counts them and the groups they are in (**5 copies in 4 groups**), so
  marks scrolled out of view are still counted, and **Clear** clears every mark. The confirmation names every marked
  copy with its folder.
- The page refreshes itself now and then without losing the marks; a group that appears for the first time starts
  with none marked.
- Every copy's thumbnail loads, in identical and similar groups alike: one the Quark refused while busy is asked for
  again, and one it lacks is rendered on this device where it can be.
- **Keep: Any** appears only when a similar group is one picture saved in several formats: every copy is a
  different format (`IMG_1.HEIC` and an exported `IMG_1.jpg`), and their perceptual hashes are all within a few bits
  of each other. Names play no part, so a renamed export still counts and two shots that merely share a name do not.
  Picking a format marks the other formats' copies in each such group that has one, and leaves identical and other
  similar groups alone. Picking **Any** clears those marks. The choice lasts until you leave the page, applies to
  groups that appear later, and a copy tapped afterwards stays as tapped until the choice changes.
- Confirming moves the marked copies to the trash and reloads the groups. A copy that could not be deleted is named
  in a snack bar by count.
- Deleting a copy does not lose what was done with it (#4185). Its favorites, album memberships and rotation move to
  the copy its group keeps, the first copy marked **Keep** when several are. The confirmation says what moves where
  (**2 album memberships and a favorite move to IMG_1.jpg.**). An album that held both copies holds the kept one
  once, and the kept copy's own rotation wins. Another account's favorite or album membership moves too when that
  account can read the kept copy, and is dropped otherwise; the confirmation counts only your own. A copy that could
  not be deleted keeps its favorites and albums. Deleting from Files or the trash is unchanged.
- A photo appears in one group at most, and a photo that was deleted, moved or trashed stops appearing.
- An admin sees the library index above the groups (#3556). While the background pass is running, paused, or has
  not reached every photo, it reads **Still indexing, so results may be incomplete** (or **Indexing paused, ...**),
  with how many photos have been checked for duplicates out of the library and how many dates have been read. Once
  every photo is indexed it reads **All N photos indexed** with when the last pass finished. **Pause indexing** holds
  the pass after the photo it is reading, and **Resume indexing** carries on from there; a restart of the Quark
  forgets a pause. When photos could not be read, **N photos couldn't be read** lists each by name and folder with a
  plain reason: it can't be read as a photo, it is a camera RAW photo with no embedded preview and this Quark
  can't convert RAW files (#4198), it is
  too large to check, or it couldn't be opened. Since #4199 a large TIFF is checked from a smaller copy, so "too
  large to check" is left to images over 64 megapixels in other formats, 16-bit images that would need more than
  256 MiB in other formats, and large TIFFs saved with JPEG compression, separate color planes, CMYK, or
  floating-point samples. The status updates as the pass moves, without a refresh.
- Anyone who is not an admin sees no index status: the Quark tells only admins whether indexing is done, so an empty
  page for them may still mean "not indexed yet".

---

### JN-PH-023: Search photos by file name, caption or tag

**Preconditions:** Photos are visible in the grid (JN-PH-001), an album (JN-PH-012), or a category tab.

**Steps:**

1. Tap **Search** (the magnifying glass) in the app bar. A search field opens under the bar, ready to type in.
2. Type part of a file name, a word of a caption (JN-PH-013), or part of one of your tags.
3. Tap the **✕** at the end of the field, or press Escape, to leave the search.

**Expected result:**

- The grid narrows as you type to the photos whose file name, caption or one of your own tags contains the text,
  ignoring case. What is already loaded narrows at once by file name; a moment after typing pauses, the Quark
  answers with the first page of matches, and scrolling loads the next pages until every match is shown. The tile
  does not say which of the three matched.
- The search applies to whatever the grid shows: All photos, a category tab, or the album that is open. An open
  album asks the Quark for its matching items too, since only the Quark knows the captions. The Mobile tab is
  filtered on the device by name, since device photos have no captions or tags on the Quark.
- A photo you cannot open is never found, whatever its caption says. Another account's tags never match.
- The matches keep the chosen sort order (JN-PH-018). The Quark orders them, including by capture date under
  **Taken**. Changing the sort asks for the matches again in that order.
- When nothing matches, the grid reads **No photos match "…"**. When the Quark cannot be asked, it says the search
  could not be done instead of claiming nothing matches.
- Leaving the search brings the whole grid back.

**Notes:**

- File names, captions (the typed one, or else the file's own) and your own tags are searched (#4176). Searching by
  capture date, camera or other metadata is deferred (#2059).
- GET /photos and GET /albums/{id}/items take `q` and page every match: each page's total is the match count.
  The app follows those pages, so a search is not cut off at 500 (#3523).
- A device photo is matched by its title, which iOS does not always report.
- Demo mode searches the sample library on the device.

---

### JN-PH-024: Photos stay current without a refresh

**Preconditions:** Photos is open on a Quark connection (JN-PH-001), and a second client can reach the same Quark.

**Steps:**

1. From the second client, upload a photo, or delete or move one.
2. Watch the grid.
3. Lose the connection to the Quark (switch the device offline), change a photo from the second client, then
   reconnect.

**Expected result:**

- After step 1 the grid reloads itself with the change, without a manual refresh. A sharing change reloads it too.
- After step 3 the grid reloads once the connection is back, so the change made while it was down shows.

**Notes:**

- The page's own upload reloads the grid once it finishes, not on each file's event.
- A reconnect reaches the page as a `resync` event the app sends itself, the same one the Quark sends when it
  dropped events a slow client missed.

---

### JN-PH-025: Collapse the albums list

**Preconditions:** Photos is open (JN-PH-001).

**Steps:**

1. Tap **Albums**, the heading with a chevron at the top of the album sidebar.
2. Tap it again.

**Expected result:**

- After step 1 the whole list folds away under its header: All photos, Favorites and the inbox, and every album.
  On a narrow screen the grid moves up into the space; the wide layout's sidebar keeps its width.
- After step 2 the list is back as it was: the same album highlighted, the same sub-albums open, in the same order.
- The grid shows the same photos throughout, and stays at a position its content can hold, with no bounce.
- The sort button and **New album** stay in the header and work while the list is folded; neither folds or opens it.
- The list starts open, and stays folded through an album pick, a sort, and a refresh for as long as Photos is open.

**Notes:**

- The heading is a button: it takes keyboard focus, answers Enter and Space, and a screen reader announces it as
  expanded or collapsed. Folded rows cannot be reached by Tab or a screen reader.
- Under reduced motion the chevron changes without turning.

---

### JN-PH-026: Show an album as a slideshow on a dedicated screen

**Preconditions:** An account with at least one album that has photos (JN-PH-012). A screen with a browser, such as a
photo frame or a tablet, on the same network as the Quark.

**Steps:**

1. On the screen, open `/frame` on the Quark's address, for example `http://quark.local:8080/frame`.
2. Point the camera of a phone that is signed in to Quark at the square on the screen, open the link it shows, and
   tap **Sign in the screen** (#3435). Or tap **Use a username and password instead** on the screen and sign in
   there, which takes about ten seconds on a small screen.
3. Tap one or more albums, such as **Favorites**, so each shows a tick, then tap **Play**.
4. Tap the picture to open the menu, then **Albums** to change the choice. The screen shows a square: scan it with
   the phone that signed the screen in, or an admin's, and tap **Unlock the screen** on the phone (#4722).

**Expected result:**

- After step 2 the page lists your own albums with their photo counts, and nobody else's. With the phone, the
  screen notices within a few seconds of the tap, and the phone says the screen is signed in.
- A screen signed in from a phone can show photos, your own calendar events (JN-PH-083) and what you are playing,
  play, pause or skip that music (JN-PH-084), and play your music library itself (JN-MU-030), and nothing else: it
  cannot open documents, change or delete anything, or sign in another screen. It is listed with your other sign-ins in Settings, where you can sign it
  out, and turning your account off or changing your password signs it out too.
- The square on the screen works once and for five minutes; the screen puts up a new one when it runs out. A photo
  of the square does not sign in any other screen.
- A screen shows one person's photos. When someone else signs it in from their phone, you are signed out of it, unless
  an admin has let several people use one photo frame (JN-PH-082).
- After step 3 the screen goes fullscreen where the browser allows it and shows the chosen albums' photos together
  in one random order, a photo in more than one of them only once (#4721), a new one about every fifteen seconds,
  fading from one to the next. A photo is shown whole, never cropped.
- The next time `/frame` opens, it starts the albums you last picked without asking, and **Albums** opens with them
  ticked. On a shared frame each person keeps their own choice. The sign-in lasts as long as an app sign-in does (30
  days, renewed as the screen uses it).
- A photo arrives as a screen-sized copy, its long edge at most 2048 px, a few hundred KB instead of the several MB
  of the original. A photo the Quark cannot make that copy of is shown from the original instead, and a GIF always is.
- RAW photos are shown as JPEG, from the preview the camera embedded in the file (#4198). A HEIC is shown whole at
  screen size from the copy the Quark makes of it (#4202), or when the Quark cannot decode it, from one an app made
  (#4470); a HEIC with neither is skipped. Videos and other files in the album are skipped.
- If the Quark cannot be reached, the screen keeps the picture it has, says so at the bottom, and tries again every
  thirty seconds. If the sign-in has ended, the screen goes back to the sign-in form.
- The menu has **Albums**, **Calendar** (JN-PH-083), **Now playing**, **Show clock**, **Turn off reminders**
  (JN-PH-086), **Full screen**, **How to leave**, **Sign out** and **Close**, and closes itself after ten seconds. On a shared frame it also has **Someone
  else** (JN-PH-082).
- **Albums**, **Calendar**, **Now playing** and **Sign out** ask for a phone first (#4722), so a child or a guest
  tapping the picture cannot take the screen off its album. The screen shows a square, and only a phone signed in to
  the account on the screen, or an admin's, can unlock it; the phone says it is unlocking the screen, not signing one
  in. Another account's phone changes nothing, and the screen says so and shows a new square. Nobody scanning for
  five minutes takes the screen back to its photos. Once unlocked, the screen stays unlocked until it shows an album, the calendar
  or what is playing again. Signing in on the screen counts as unlocking it.
- While the page is in full screen, the menu's button reads **Leave full screen** and always works without a phone.
  **How to leave** says how to leave full screen, that a phone is needed to change the album or sign out, and that a
  kiosk app that opens Quark by itself has its own way out. **Back to the photos** returns to the slideshow.
- **Show clock** puts the time and date in large type in the corner over the photos, and **Hide clock** takes them
  away again. The screen remembers the choice.
- From 10 at night to 7 in the morning the photos go dark and only a dim clock shows in the middle of the screen; no
  new photos load until morning. A tap brings the photos back for five minutes. Over HTTPS the page keeps the screen
  on while photos show and lets go of it at night, so a device set to turn its screen off can.

**Notes:**

- `/frame?album=<id>` plays one album and `?album=<id>,<id>` several; an album the signed-in account cannot see is
  left out, `&interval=<seconds>` changes the pace, and `&order=newest` or
  `&order=oldest` plays in date order instead of shuffling. `&night=23-6` changes the dark hours and `&night=off`
  keeps the photos showing all night.
- The page is plain HTML, CSS and JavaScript with no framework, about 62 KB, so it runs on a screen too weak for the
  app's web client. It uses the signed-in account, so what it can show is what that account can read.
- The phone opens the link in its browser, so the browser has to be signed in to Quark too; if it is not, it asks
  for the username and password first and then comes back to the approval.
- Under reduced motion the photos change, and go dark at night, without fading. The clock never moves.

---

### JN-PH-027: Act on a selection of photos

**Preconditions:** Quark photos are visible under All photos (JN-PH-001), or an album is open (JN-PH-012), and Demo
mode is off.

**Steps:**

1. Long-press a photo, or tap **Select**, then tap more photos to add them to the selection.
2. In the bar at the bottom, choose **Add to album**, **Favorite** (or **Unfavorite**), **Download**, **Share…**,
   **Make copies**, or **Delete**. In a user album, **Remove from album** is there too; in Favorites,
   **Remove from favorites** takes the place of **Favorite**.

**Expected result:**

- **Favorite** stars every selected photo that is not yet a favorite. When every selected photo already is one, the
  action reads **Unfavorite** and takes them all out of Favorites.
- **Download** saves the selected photos as one zip, `selection.zip`, whichever folders and drives they are on. On
  the web the browser saves it to its downloads; on iOS and Android the save dialog asks where it goes. Two photos
  with the same name are kept as `IMG_0001.jpg` and `IMG_0001 (1).jpg`. A photo the Quark could not read is left
  out of the zip and named in a `skipped.txt` inside it. More than 2,000 photos come as one zip per 2,000.
- **Share…** shows only while exactly one photo is selected, since the share sheet shares one item.
- **Make copies** copies each photo beside itself, four at a time.
- **Delete** asks once ("Move 37 photos to the trash?"), then moves them all to the trash, where they can be
  restored (JN-TR-003); they leave the grid.
- While there is a shared library, **Add to shared library** and **Remove from shared library** are there too
  (JN-PH-091).
- **Remove from album** asks once, then takes the photos out of that album only; the files stay where they are.
- The grid reloads once when the action finishes, not once per photo. When the action worked for every photo,
  selection ends.
- When some photos fail, one message says how many ("Couldn't download 3 of 50 photos."), the failed photos stay
  selected to try again, and the rest are deselected. A zip the Quark refuses fails every photo in it.
- When the selection holds a photo only on this phone (the Mobile category), every action but **Add to album** is
  off, and its tooltip says why.

**Notes:**

- On a phone the bar keeps the count and **Add to album** in the row, and the other actions move into a menu labeled
  **More**.

---

### JN-PH-028: Select many photos in one gesture

**Preconditions:** Photos are visible in the grid (JN-PH-001), an album (JN-PH-012), a category tab, or search
results (JN-PH-023).

**Steps:**

1. On a computer, click a photo, then hold Shift and click another.
2. Or, on a computer, press on a photo's selection circle, which appears when the mouse is over the photo, and drag
   across others. Starting beside the photos works too.
3. Or, on a phone, long-press a photo and, without lifting the finger, swipe across others.

**Expected result:**

- A shift-click selects every photo from the one picked last to the one clicked, in the order the grid shows them,
  month headers and search results included. With nothing picked yet, it starts selecting at the clicked photo.
- A mouse drag selects the photos in the rows and columns between where it started and the pointer, like a file
  manager's rubber band. Dragging back over them leaves them out again.
- On a phone, the swipe selects every photo between the long-pressed one and the finger, in grid order, so a swipe
  across a row selects that row and a swipe down takes whole rows. Swiping back gives them back.
- A range or a drag only adds: photos selected before it stay selected.
- Holding a drag near the top or bottom of the grid scrolls it, so one drag can cover more than a screen.
- A range or drag stops at the last loaded photo; it never selects photos the grid has not fetched yet.
- A swipe that does not follow a long press scrolls the grid and selects nothing.
- The selection bar's count and actions (JN-PH-027) apply to everything selected this way.

---

### JN-PH-029: Resize and hide the library sidebar

**Preconditions:** JN-PH-001, on a window at least 900 pixels wide.

**Steps:**

1. Drag the edge between the library sidebar and the grid to the right.
2. Tap **Hide sidebar** at the top of the grid.
3. Reload the page, then tap **Show sidebar**.

**Expected result:**

- During step 1 the sidebar widens with the pointer, up to 480 pixels or half the window, whichever is smaller,
  and the grid drops columns to fit what is left.
- After step 2 the sidebar is gone and the grid gains columns.
- After step 3 the sidebar was still hidden after the reload, and comes back at the width from step 1.

**Notes:**

- Dragging the edge below 100 pixels hides the sidebar; dragging it back out shows it. A double-click on the edge
  resets the default width.
- The edge takes the keyboard: arrow keys resize, Enter or Space hides and shows.
- The width and the hidden sidebar are remembered per device.
- On a phone the library stays in the bar's picker (JN-PH-001 is unchanged there).
- The photo viewer's details sidebar, at 600 pixels and wider, resizes from its inner edge the same way, and dragging
  it below 100 pixels hides it as the info button does. Its width is remembered per device too.

---

### JN-PH-030: Play photos as a slideshow in the app

**Preconditions:** JN-PH-001, with an album that has photos (JN-PH-012).

**Steps:**

1. Open the album and tap **Slideshow** in the bar.
2. Move the mouse or tap the photo, then tap the interval button until it reads **10s**, and tap **Shuffle**.
3. Tap **Music** and pick an album.
4. Press Escape, or tap **Exit**.

**Expected result:**

- After step 1 the album's photos play full screen in the grid's order, each shown whole on black, a new one every
  five seconds, fading from one to the next. The next photo is already loaded, so the change is instant.
- The controls show on a tap or a mouse move and hide after three seconds. They are pause, previous, next, the
  interval (3, 5, 10 or 15 seconds), shuffle, music and exit, with the photo's place ("3 / 24") at the top.
- After step 2 each photo shows for ten seconds, and the rest of the album plays in a shuffled order, every photo
  once a round, starting from the one showing.
- After step 3 the music album plays behind the photos, pauses with the slideshow, and stops when it ends.
- After step 4 the album is back where it was, at the same scroll position.

**Notes:**

- With photos selected, **Slideshow** in the selection bar plays only the selection, in the grid's order. A photo that is only on this phone plays from the phone.
- **Slideshow** in the library, a category, and search results plays the photos that grid shows, in its order. On a phone it is in the Tools menu.
- **Slideshow** in the photo viewer's menu starts at the photo that is open.
- On a desktop, the arrow keys step, space pauses and Escape exits.
- Videos are skipped. Photos show as their screen-sized preview (#4220); RAW and HEIC
  show as JPEG, as in the viewer.
- After the last photo it starts over.
- The music button is hidden when the Quark has no music. It lists the music library's albums.
- The screen stays on during the slideshow on a phone.
- With reduced motion on (Android's "Remove animations", iOS Reduce Motion, or the browser's setting), the photos
  change at once, with no fade, and the controls appear without fading.
- `/frame` (JN-PH-026) is the slideshow for a dedicated screen; this one runs inside the app.

---

### JN-PH-089: Cast photos to a TV

**Preconditions:** JN-PH-001, with an album that has photos (JN-PH-012). A TV that supports DLNA is on, on the same
home network as the Quark.

**Steps:**

1. Open the album. After a few seconds **Cast** shows in the bar, or under **Tools** on a phone. Tap it.
2. Pick the TV.
3. On the remote that opens, tap next, previous, then pause.
4. Go back, tap **Cast** again, and tap **Casting to …**.
5. Tap **Stop casting**.

**Expected result:**

- After step 2 the TV shows the album's first photo full screen, and moves on every five seconds in the grid's order,
  starting over after the last. The remote shows the same photo, the TV's name and the photo's place ("3 / 24").
- In step 3 each tap moves the TV, and pause keeps the photo on it until play.
- After step 4 the remote is back; the TV carried on meanwhile. It carries on with the app closed too.
- After step 5 the photo leaves the TV, the remote closes, and the TV can no longer fetch any of the photos.

**Notes:**

- **Cast** is hidden while the Quark finds no TV that shows photos. Speakers are left out.
- With photos selected, **Cast** in the selection bar casts only the selection. **Cast** in the in-app slideshow
  (JN-PH-030) carries on on the TV from the photo showing, with its interval and shuffled order.
- Videos, and photos that are only on the phone, are skipped. HEIC and RAW are sent as JPEG, and a photo rotated in
  Quark is sent rotated.
- The Quark drives the TV over DLNA on the home network; nothing goes through a cloud service. The TV fetches each photo
  from the Quark over plain HTTP on port 41910, open only while something is cast, with a random token that opens those
  photos and nothing else, and ends with the cast or after six hours.
- An account casts to one TV at a time, and a new cast to a TV replaces the one on it.
- A Quark behind a firewall needs TCP and UDP port 41910 open to the home network. The appliance image opens it. A Quark
  in a container finds TVs only with host networking (`docs/container.md`).

---

### JN-PH-031: Export albums or the library

**Preconditions:** Quark photos are visible (JN-PH-001), at least one user album exists (JN-PH-010), Demo mode is
off, and a drive to export to is connected, such as a USB stick.

**Steps:**

1. Open an album's menu (its `more_vert` button, a long press or a right-click) and choose **Export…**. Or, to
   export the library, choose **Export** in the Photos bar (under **Tools** on a phone).
2. Read the three points at the top of the dialog.
3. Choose **Albums I choose** and tick one or more albums, or choose **The whole photo library**.
4. Under **Where it goes**, choose a drive, then **Choose folder**, open a folder and tap **Save here**.
5. Tap **Export**.
6. Wait for the export to finish, or close the dialog and follow it under **Jobs** (Settings).

**Expected result:**

- Step 2 says plainly that the export makes real copies, not links, so they open anywhere; that a photo in several
  albums is copied into each album's folder; and that it is not a backup of the Quark, because the photos and
  albums stay as they are and only the copies leave.
- After step 5 the dialog says which folder on which drive the export is going to, shows its progress, and says it
  can be followed in Jobs, where it is listed while it runs.
- The new folder holds one folder per album, with a sub-album's folder inside its parent's, and a `manifest.csv`
  naming, for each copy, the drive and path it came from, when it was taken, and every album holding it. A library
  export also has a "Not in an album" folder for the photos in none.
- When every photo was copied, the dialog says the export is finished and where it went. When some were not, it
  says how many were not copied and lists them by name with why; it never says the export finished.
- Nothing in Photos changes: the albums, the original photos and their folders are as they were, and the copies
  do not appear in the Photos library.

**Notes:**

- A folder the account can't add files to is refused before anything is copied, and the dialog says so.
- An export goes into a new folder named after the album ("Photo albums export" for several, "Photo library
  export" for the library), never into one that is already there.

---

### JN-PH-032: Back up this phone automatically

**Preconditions:** Running on iOS or Android, logged in (JN-AUTH-002), Demo mode off, and **Back up this phone**
turned on in Settings (JN-ST-040). The phone holds photos or videos the Quark does not.

**Steps:**

1. Open the app, or return to it from another app.
2. Navigate to `/photos` and watch the line under the bar.
3. Wait for it to finish, then leave the app and come back.
4. Edit a photo in the phone's own photo app and return to Quark.

**Expected result:**

- Step 1 starts a backup run by itself. With **Wi-Fi only** on and the phone on mobile data, nothing is uploaded
  and the line says "Phone backup is waiting for Wi-Fi".
- During the run the line counts it: "Backing up 120 of 3,400". After it, the line says "Backed up just now", or
  "3 couldn't be backed up" when some failed.
- Every photo and video the phone lets Quark read is copied, screenshots included, to
  `Phone backup/<phone name>/<year>/<month>/<original file name>` in the account's home on the chosen storage
  device, which is always built-in storage for an account that is not an admin (JN-ST-040). With **Add new photos from
  this phone to the shared library** on they go to the shared library instead (JN-PH-092). The files are the originals: HEIC stays HEIC, nothing is re-encoded, and the dates and GPS in the EXIF
  are intact.
- A Live Photo arrives as its still and its video under the same base name. When either name is taken, both take
  the same number: `IMG_0001_(1).HEIC` and `IMG_0001_(1).MOV`.
- Each file's modified date on the Quark is the day the photo was taken, not the day it was backed up, so Files
  and the **Added** sort show it in its place. Files backed up before this was added get their dates on the next
  run.
- A photo the Quark already holds anywhere the account can read is not uploaded again; it is only recorded as
  backed up.
- Step 3 uploads nothing: the phone remembers what it backed up.
- Step 4 uploads the edited photo again as a new file beside the first, named with `_(1)` before the extension. A
  name that is already taken always gets a number, never an overwrite.
- A photo whose name is taken by a file with the same bytes is not sent again, and no `_(1)` copy appears: a retried
  upload, or a second run after the phone forgot what it sent, finds the file already there.
- Names are compared without case and in one Unicode form, so `IMG_0001.heic` and `IMG_0001.HEIC` never sit side by
  side, on the internal drive or a USB one. A name a USB drive cannot hold is cleaned: `: * ? " < > | \` become `_`,
  trailing dots and spaces go, and a name over 255 bytes is shortened, keeping its extension.
- Two phones given the same phone name share a folder, and every photo from both is kept.
- Closing the app or losing the connection in the middle of a file leaves it for the next run, which carries on
  from where the Quark has it. The line then says "Phone backup will carry on when your Quark is back in reach".
- On an iPhone with Optimize Storage on, originals that are only in iCloud come after everything already on the
  phone, newest first. The line says "Getting 12 photos from iCloud" and counts down. At most two are downloaded at a
  time, and each temporary copy is deleted once it is sent or has failed.
- **Wi-Fi only** holds for those downloads too. Leaving Wi-Fi cancels one in the middle, and the line says "Phone
  backup is waiting for Wi-Fi".
- When the phone would be left with less than 512 MB free, the downloads stop and the line says "Backed up just now ·
  12 waiting on iCloud until this phone has more space". A later run carries on once there is room.
- An original iCloud does not hand over is listed on the Phone backup screen (JN-PH-038) as "It couldn't be
  downloaded from iCloud", with **Retry**. After three failures in a row the rest wait for the next run.
- With Quark left open, that next run starts by itself once the Quark is back in reach, at home or over remote
  access. A run waiting for Wi-Fi starts within about 30 seconds of the phone joining one. A run that finished is not
  repeated when the connection changes.
- Opened away from home, the run waits until the app has settled on the remote address, 15 seconds at most, instead of
  failing against the home one.
- Nothing is deleted, on the phone or the Quark. Removing phone copies is JN-PH-040, and only on request.

**Notes:**

- At most two files upload at a time. Each is sent with its SHA-256 and counts as backed up only once the Quark
  has verified it; a file that fails that check is sent once more and then counted as not backed up.
- Backup also runs while Quark is closed: on iOS (JN-PH-036) and on Android (JN-PH-037).
- The uploads are listed under **Jobs** (Settings) like any other, and canceling one there leaves that file not
  backed up until the next run.
- With the chosen drive unplugged or not enabled, nothing is uploaded and the line says "Phone backup is waiting
  for its storage device".
- Tapping the line opens the Phone backup screen (JN-PH-038).
- Originals only in iCloud are downloaded while Quark is open or in the long background run, never in a short wake
  (JN-PH-036). Opening Quark again while they download sends new photos first, then goes back to them.

### JN-PH-033: Play the moving part of a photo

**Preconditions:** JN-PH-001, with a photo taken on an Android phone that stores a short video in the same file as
the picture (Pixel "Motion", Samsung "Motion photo"), uploaded as it came off the phone.

**Steps:**

1. Open Photos and find the photo in the grid.
2. Open it.
3. Press and hold on the photo, then let go.

**Expected result:**

- In the grid the photo carries the same **LIVE** chip as an iPhone Live Photo, once the Quark has looked at the
  file: at the latest when its library check has passed over it.
- In the viewer the still shows as any photo does, with the **LIVE** badge at the top left. Its dot lights when the
  video is ready.
- While the photo is held the video plays in its place; on letting go the still is back.
- The photo is one photo everywhere: one tile, one favorite, one album entry, one file to download. The file is
  never changed.

**Notes:**

- A photo that says it has a video which is not in the file, as some apps leave it after editing or sharing, shows
  no chip in the grid. In the viewer the badge stays dim and a sentence under it says the moving part is missing.
  The same goes for a video that is damaged, in a format the Quark can't read, or that this device can't play.
  The still is shown normally in every case.
- A Live Photo with its video in a second file beside it (`IMG_1.HEIC` and `IMG_1.MOV`) works as before, and its
  companion video is the one played.
- The video plays as it is stored. Nothing is converted, so a browser without the video's codec says so instead.

### JN-PH-034: Check which devices' photos are safely on the Quark

**Preconditions:** Signed in, Demo mode off. For a device to be listed it has uploaded photos from Photos
(JN-PH-006 or JN-PH-017) since this page existed, or it is a phone or tablet that has opened the page with access
to its whole photo library allowed.

**Steps:**

1. In Photos, choose **Backup** in the Photos bar (**Backup check** under **Tools** on a phone). The page opens at
   `/photos/backup`.
2. On a phone or tablet, allow access to all photos if asked.
3. Read the card for each device. The device in hand is first and marked "(this device)".
4. Pull down to check again.
5. On a device no longer used, tap **Remove from this list** and confirm.

**Expected result:**

- Each card lists when the device last copied photos to the Quark, how many of its photos are on the Quark, the
  date the newest of them was taken ("not known yet" until the library index has read it), and, when the device
  can say, how many photos are on the device itself and when it last said so.
- A device whose library holds a photo made after its last copy, or that has photos and has copied none, shows a
  warning that it has photos not yet on the Quark.
- A device that has not copied a photo for 30 days, and whose library could not be checked in that time, shows a
  warning naming the date of its last copy.
- A device that cannot say what its library holds — a web browser, a computer, or a phone without access to all
  its photos — shows "Can't check this device's photo library", never a claim that everything is copied.
- A device whose library has nothing made since its last copy says so, and adds that older photos left out of an
  upload are not counted.
- A photo deleted from the Quark stops counting toward its device; a photo moved or renamed still counts.
- Step 5 asks first, says the photos stay on the Quark, and then drops the card. If the device uploads again it
  comes back, counting from then.
- With no device listed, the page says a device shows up once it uploads photos.

**Notes:**

- The page reports what uploads already did. It starts no upload and copies nothing.
- Only uploads made from Photos are recorded. A photo put on the Quark through Files, or before this page
  existed, is on the Quark but does not count toward a device.
- A device is an app install or a browser profile, named by its kind ("iPhone or iPad", "Web browser"). Two
  phones of one kind read alike; a private browser window is a new device each time.

### JN-PH-035: Play, mute and export a photo's paired clip

**Preconditions:** Quark photos are visible (JN-PH-001), and a HEIC or JPEG photo has a short clip beside it in the
same folder under the same name, such as `IMG_0001.HEIC` with `IMG_0001.MOV`.

**Steps:**

1. Open the photo in the image viewer.
2. Tap **Play clip** in the photo's bottom left corner, or press and hold the photo.
3. Tap **Mute**, then **Unmute**.
4. Tap **Stop clip**, or lift the finger.
5. Open More options, choose **Export clip…**, open a folder and tap **Save here**.

**Expected result:**

- The clip plays once over the still, in the same place and orientation, and settles back on the still when it ends or
  is stopped (JN-PH-003). **Play clip** is dimmed until the clip has loaded, and stays dimmed for a clip that cannot
  be played.
- **Mute** turns the clip's sound off at once and stays as it was set for the next photos, until the viewer closes.
- After step 5 a copy of the clip is in the chosen folder under the clip's own name, numbered when that name is
  taken (`IMG_0001_(1).MOV`), and the viewer says "Clip saved as" with the name. The photo and its clip are as they
  were.

**Notes:**

- A photo with no clip beside it has no buttons and no **Export clip…**.
- The folder is on the drive the photo is on. A folder the account can't add files to is refused, and the viewer
  says the clip could not be exported.
- Choosing a different frame of the clip as the still is #4159, and video held inside a single photo file is #3502;
  neither is here. Nothing exports the clip as an animated image yet.

### JN-PH-036: Back up this iPhone while Quark is closed

**Preconditions:** JN-PH-032 on an iPhone, with Background App Refresh allowed for Quark in the phone's settings.

**Steps:**

1. Take a few photos, leave Quark closed, and wait.
2. Plug the phone in on Wi-Fi overnight with Quark closed.
3. In Settings > Phone backup, turn on **Only while charging**, unplug the phone, and wait with Quark closed.
4. Take a long video, open Quark until the Photos line shows the run has started, then leave it.
5. With remote access set up on this phone (JN-ST-011), repeat step 2 away from home, on somebody else's Wi-Fi.
6. Pause remote access on this phone and repeat step 5.
7. At home, take or save 50 ordinary photos (with Live Photo off, or screenshots), open Quark until the Photos line
   shows the run has started, then leave it. Open Quark again a minute later.

**Expected result:**

- iPhone decides when Quark may run, so none of these happen at a set time. When it does run, it is the same backup
  as JN-PH-032: the same folders, the same check of each file's SHA-256, and nothing deleted.
- Step 1: a short wake now and then backs up the newest few photos.
- Step 2: a longer run, which iPhone usually allows while the phone charges on Wi-Fi, backs up the rest of the
  library.
- Step 3: nothing runs in the background until the phone is plugged in again. Opening Quark still backs up right
  away.
- **Wi-Fi only** holds in the background too: on mobile data nothing is sent.
- Step 4: a large video keeps uploading after Quark leaves the screen. The next run records it as backed up once
  the Quark has confirmed its checksum, and does not send it again.
- Step 5: the longer run looks for the Quark at home first, then connects over remote access, backs up, and
  disconnects when it ends or iPhone takes the time back. The short wakes of step 1 only look at home.
- Step 6: nothing is sent until the phone is home again or remote access is turned back on.
- Step 7: up to 12 photos at a time are with the phone's own uploader, which finishes them after Quark leaves the
  screen. Opening Quark again records each one once the Quark has confirmed its checksum, sends none of them a second
  time, and carries on with the rest.

**Notes:**

- A run never starts while another is going. Opening Quark during a background run ends the background one before
  its next file.
- Opening Quark while a background run is connected over remote access closes the run's connection and starts the
  app's own. The phone never holds two at once.
- Photos and videos go on uploading by themselves only over the Quark's home address. Over remote access they wait
  for Quark to be open, and so do those already with the phone's uploader when the phone leaves home.
- The longer runs also work while the phone is locked, as it is overnight. The exception is a phone that restarted
  and was not unlocked since: Quark cannot read the saved sign-in, so nothing is sent until the first unlock (#5602).
  A phone updated from an earlier version needs Quark opened once first.
- The saved sign-in stays on this phone. Moving to a new iPhone from a backup means signing in to Quark again.
- Live Photos and files under 512 KiB are always sent by Quark itself, and so is everything else once the phone's
  uploader holds 12 files, four of them large, or the phone has less than 512 MiB free.

### JN-PH-038: See what this phone has backed up and retry what failed

**Preconditions:** Running on iOS or Android, logged in (JN-AUTH-002), Demo mode off, and **Back up this phone**
turned on in Settings (JN-ST-040). At least one run has gone through the library (JN-PH-032).

**Steps:**

1. Navigate to `/photos` and tap the phone backup line under the bar. Or navigate to `/settings/general` and tap
   **Backup status** in the Phone backup section.
2. Read the screen.
3. Tap **Retry** beside one item that couldn't be backed up.
4. Tap **Retry all**.

**Expected result:**

- Step 1 opens **Phone backup** at `/photos/phone-backup`, with a back button rather than the drawer.
- The screen shows when the last backup finished ("2 hours ago", or "Not yet" before one has), how many photos
  and videos are backed up and how many are left, the capture date of the newest photo that is safely on the
  Quark, and on iOS how many are waiting on iCloud, when any are.
- While a run is going the screen counts it the way the Photos line does, and the numbers move as it goes.
- Each item that couldn't be backed up is listed with the phone's thumbnail, its file name and a plain reason,
  such as "This phone couldn't open it" or "Your Quark didn't accept it". An item since deleted from the phone is
  not listed.
- Step 3 backs up that one item and nothing else; it leaves the list when it lands. Step 4 does the same for every
  listed item. The buttons are disabled while a run is going, since a run tries every failed item anyway.
- With backup on and no run finished in 7 days (counted from when backup was turned on, until the first run
  finishes), a warning above the summary says "This phone hasn't backed up in 7 days. Open Quark on Wi-Fi to
  catch up." It goes away once a run gets through the whole library.
- With backup off the screen says so and points to Settings.

**Notes:**

- Opening or pulling to refresh the screen checks the phone's recorded hashes against the Quark so photos or videos
  trashed or deleted on the Quark stop counting as backed up. When the Quark is out of reach, the screen falls back to
  the phone's last local record and notes that the counts could not be confirmed. That record is kept separately for each
  Quark and account, like the backup.
- A retry is not a run through the whole library, so it does not change "Last backup".
- Photos recorded as backed up before this screen existed count toward the numbers but not toward the newest
  capture date.
- A row under the summary counts what is not on the Quark yet and opens the photos themselves (JN-PH-070).

### JN-PH-039: Put photos from the Quark back on this phone

**Preconditions:** Running on iOS or Android, logged in (JN-AUTH-002), Demo mode off, with photos on the Quark: in
the library (JN-PH-001), in an album (JN-PH-012), or in a `Phone backup` folder another phone filled (JN-PH-032), in
a home or in the shared library (JN-PH-092).

**Steps:**

1. Open a photo, tap **More options**, and choose **Save to phone**.
2. Select several photos (JN-PH-027) and choose **Save to phone** in the selection bar.
3. Open an album's menu and choose **Restore to this phone**.
4. In Files, open the account's home, open the menu of `Phone backup` or a folder inside it, and choose **Restore to
   this phone**.
5. Start a long restore and tap **Cancel**.

**Expected result:**

- The first time, the phone asks for access to Photos. On iOS, when Quark was not given full access, it asks only
  to add photos. Declining saves nothing and the dialog says how to allow it in Settings.
- A dialog shows how many photos have been tried, how many were saved and how many were already on the phone,
  with a progress bar. It cannot be closed while the run is going, only canceled.
- Each photo or video lands in Apple Photos or the Android gallery as the original file, on its original date: the
  EXIF stays in the file, and the photo's date in the library is its capture date.
- An iPhone Live Photo stored on the Quark as its still and its `.MOV` under the same name goes back as one Live
  Photo on iOS. Android, which has no Live Photos, gets the still and the video.
- A photo the phone already has is skipped and counted, not saved twice. Each file of a selection is saved once.
- Step 5 stops once the photos being saved are done; the dialog says how many were saved before stopping.
- When it finishes, the dialog says how many were saved and lists each photo that wasn't, with why: a format the
  photo library does not take (a camera RAW file Apple Photos refuses, say), or the Quark out of reach.
- Nothing is deleted, on the phone or the Quark.

**Notes:**

- At most two files download at a time, each streamed to a temporary file that is removed once the photo library
  has it.
- On the phone that made a backup, a photo is recognized from the backup's own record, by where it was uploaded
  and by its SHA-256. Anywhere else, a photo in the library taken at the same moment with the same size in bytes
  counts as already there. With add-only access the app cannot look at the library, so nothing is skipped that
  way.
- The web has no **Save to phone** or **Restore to this phone**: **Download** is there instead.
- The run lives in its dialog: closing the app stops it. Starting it again skips what was saved, as long as Quark
  may look at the library or the phone made the backup.

### JN-PH-040: Free up space on this phone

**Preconditions:** JN-PH-032 has backed up photos and videos from this phone, Demo mode off. iOS, or Android 11
or later.

**Steps:**

1. Open Settings > General > Phone backup and tap **Free up space on this phone**.
2. Leave **Older than 30 days** chosen, then switch to **Everything backed up**.
3. Turn on **Include favorites**, then off again.
4. Tap **Delete from this phone**.
5. Say no to the phone's own prompt, then tap **Delete from this phone** again and allow it.

**Expected result:**

- Step 1 checks the phone against what it backed up and confirms live against the Quark (by each file's SHA-256)
  that the Quark still holds it. Only photos and videos backed up from this phone, unchanged since, and still held on
  the Quark are offered: an item edited after its backup, never backed up, or trashed/deleted on the Quark is not
  offered, and when the Quark cannot be reached nothing is offered.
- The dialog names the count and size of what is offered: "Delete 1,240 photos and videos (8.2 GB) from this
  phone? They stay on your Quark. The phone keeps them in its recently deleted items for 30 days."
- **Older than 30 days**, the default, offers only items taken more than 30 days ago. **Everything backed up**
  offers them all.
- Favorites on the phone are left out until **Include favorites** is on.
- Step 4 first asks the Quark again, by each file's SHA-256, whether it still holds it. Anything it no longer
  confirms is left on the phone. When none is confirmed, or the Quark cannot be reached, nothing is deleted and the
  dialog says so.
- Then the phone asks in its own words (iOS) or asks to move the items to its trash (Android). Saying no deletes
  nothing and the dialog says "Nothing was deleted."
- Allowing it removes them, and the dialog reports what the phone actually removed: "Removed 1,238 photos and
  videos (8.1 GB) from this phone." It names the count and size only afterwards, never as a promise.
- The removed items are in the phone's Recently Deleted (iOS) or trash (Android) for 30 days and can be restored
  there. They stay in `Phone backup/<phone name>/` on the Quark, in the home or the shared library they were backed up
  to.

**Notes:**

- Nothing is ever matched by name or date: only the SHA-256 the phone recorded when the Quark accepted the file.
- A Live Photo is removed only when the Quark holds both its still and its video.
- Items in the iPhone's Hidden album are never backed up, so they are never offered.
- Android 10 and earlier have no trash, so the dialog says freeing up space needs Android 11 or later and deletes
  nothing.
- On iOS with iCloud Photos on, the phone's prompt says the items leave iCloud too. They stay on the Quark either
  way.

### JN-PH-041: Choose which folders feed Photos

**Preconditions:** JN-PH-001, logged in (JN-AUTH-002), with pictures in `Camera` and in `Downloads/icons` on the
internal drive.

**Steps:**

1. Open Settings, General, and find **Folders in Photos**.
2. Leave **Photos shows** on **Everything except these folders**, choose **Add folder**, open `Downloads`, open
   `icons`, and choose **Choose this folder**.
3. Open Photos, then search for the name of a picture in `Downloads/icons`.
4. Open Files and rename `Downloads/icons` to `Downloads/app icons`, then open Photos again.
5. Back in Settings, set **Photos shows** to **Only these folders**, remove `Downloads/app icons`, and add `Camera`.
6. Open Photos, then sign in as another account and open Photos there.
7. Remove every folder from the list.

**Expected result:**

- After step 2 the folder is listed under its drive's name. The choice is saved to the account at once and follows
  it to every device it signs in on.
- In step 3 the pictures in `Downloads/icons` and its subfolders are gone from All photos, from the month headers
  and from the search. A line under the bar says "Some folders are not shown in Photos." and its **Change** button
  opens the setting. The pictures are still in Files, and in any album that already held them.
- In step 4 the rule follows the folder: Settings lists `Downloads/app icons`, and its pictures stay out of Photos.
- In step 6 the first account's Photos shows only the pictures in `Camera` and its subfolders on the internal
  drive; a `Camera` folder on a USB drive is a different folder and is not shown. The other account's Photos is
  unchanged: each account's list is its own.
- After step 7 every folder shows again and the line under the bar is gone, whichever mode is chosen.

**Notes:**

- A folder on a USB drive names that drive, so it can be chosen from the **Drive** list when more than one drive
  is connected. A rule for a drive that is unplugged lists the drive's serial and takes effect again when it is
  back.
- The duplicates page (JN-PH-022) still looks at every folder, since it is a cleanup tool for the whole drive.
- An album always shows what it holds, whatever this setting says.

---

### JN-PH-042: Photos leave the Quark without their location

**Preconditions:** JN-PH-001, with a JPEG, PNG or WebP photo whose EXIF or XMP records where it was taken (any phone
photo with location services on).

**Steps:**

1. In the web, phone or desktop app, open the photo's menu or the image viewer's More options and choose
   **Download**.
2. Select a few photos and download them as a zip (JN-PH-027), or download their folder from Files.
3. Open a downloaded photo in an app that shows location (a phone's photo info, `exiftool`).
4. Choose **Download with location** from the same menu, and open that copy too.
5. In Settings > General, under **Photo details in downloads**, turn on **Also remove camera details** and download
   the photo again.
6. Download a HEIC photo, or a video.

**Expected result:**

- The downloaded copy has no GPS position. It looks the same as the original: same pixels, same size, the same
  way up, and still carries its capture date and camera.
- The photo stored on the Quark is never changed. The Quark itself, its map and its search still know where it
  was taken.
- **Remove location from photos I download** is an account setting, on by default, and follows the account to
  every device it signs in on. Turned off, a download is the stored file byte for byte.
- **Download with location** (or **Download without location**, while the setting is off) does the other thing for
  that one download and leaves the setting as it is. It is offered for JPEG, PNG and WebP photos, and for a HEIC
  that Download saves as a JPEG (JN-PH-021).
- **Also remove camera details**, off by default, also takes the make, model, lens and serial numbers off.
- **Download as JPEG** of a HEIC, which this device converts, writes the JPEG's EXIF without the location (and
  without the camera details when that is on).
- **Open with** in a viewer hands the other app a copy without the location too.
- **Send with another app** in the share sheet (JN-PH-072) does the same, and says when a file may still hold its
  location.
- A HEIC, TIFF, camera RAW or video goes out unchanged, since its location cannot be removed yet. The download then
  says "Location could not be removed from this file type". A zip holding one ends with `location-not-removed.txt`
  naming it. A photo whose metadata the Quark cannot read is left out of a zip rather than sent with its location,
  and the same file says so.

**Notes:**

- The phone and desktop apps learn whether the location went from the Quark's answer. On the web the browser saves
  the file and the app never sees that answer, so it goes by the extension: JPEG, PNG and WebP can lose it.
- **Save to phone** (JN-PH-039) puts the photo in this phone's own library as stored, location included.
- Removal works in place: GPS tags and camera details are blanked inside the file rather than cut out, so the copy
  is the same length, and a download that stops partway can resume.
- **Share…** (JN-PH-016) gives another account access to the same file and copies nothing, so nothing is removed
  there.
- The video in a motion photo (JN-PH-033) goes out as it is stored. Videos are not stripped yet.

### JN-PH-043: See a burst or a RAW+JPEG pair as one tile

**Preconditions:** JN-PH-001, with a folder holding a camera's RAW+JPEG pair (`DSC_0412.NEF` and `DSC_0412.JPG`)
and a burst: fifteen frames of the same scene taken within three seconds. The Quark has looked at the burst's
frames, which it does when their thumbnails first render or when its library check passes over them.

**Steps:**

1. Open Photos and find the pair and the burst in the grid.
2. Tap the badge in the corner of the burst's tile.
3. Open the menu of a frame other than the first and choose **Show on the stack**.
4. Open the pair's menu and choose **Unstack**.
5. Open **Sort** and switch off **Stack bursts and RAW+JPEG**.

**Expected result:**

- The pair is one tile showing the JPEG, with a **RAW** badge. The burst is one tile showing its first frame, with
  a stack badge reading **15**.
- Tapping the badge opens the stack: every frame takes its own tile in place, each with the badge, and tapping any
  of those badges folds it back up. **Expand stack** in the tile's menu does the same.
- After **Show on the stack**, the stack folds and its tile shows the frame chosen.
- After **Unstack**, the NEF and the JPEG are separate photos, and stay so.
- With the setting off, every photo is its own tile. Switching it back on folds the stacks again, but not the one
  unstacked.
- Month headers fall where the tile's photo falls, and the library's counts count every photo, a stack of 15 as 15.
- Two different photos taken a second apart stay two tiles.

**Notes:**

- A stack is a way of showing photos. No file moves, no album changes, and an album holding two frames of a burst
  shows them as a stack of two.
- Favorite, Add to album, Download and Delete on a folded stack's tile reach the photo it shows, and its menu says
  so; **Select all in stack** selects every frame for the selection's actions. **Review duplicates** opens the
  duplicates review (JN-PH-022), the place to delete extra frames.
- A pair is a RAW file and a JPEG or HEIC in the same folder with the same name. A burst is frames in the same folder
  taken within about a second of the one before, whose thumbnails look almost the same. Nothing reads what is in a
  photo beyond the fingerprint the duplicates review already uses.
- The picks chosen and the stacks unstacked are kept on this device.

### JN-PH-044: See what takes the space

**Preconditions:** Demo mode is off, and the library holds photos and videos.

**Steps:**

1. On Photos, tap **Storage** in the second bar row, or **Tools › Storage** on a phone (`/photos/storage`).
2. Read the totals at the top.
3. Scroll to **Biggest items** and tap one.
4. Go back, tap the circle at the end of one or more items, tap **Delete N items** and confirm.

**Expected result:**

- **Your photos and videos** shows, for each drive holding any, how much space photos take and how many there are,
  and the same for videos: with 10 GB of photos and 30 GB of videos on the internal drive, it reads **Photos: 10 GB**
  and **Videos: 30 GB** under **Inside your Quark**. A plugged-in drive is shown under its own name.
- "Photos" are what Photos lists. "Videos" are every video in the same folders, a Live Photo's own video included,
  since it takes space even though it is shown with its photo.
- Only what the account can read is counted. An admin also sees **By account**: each account's photos and videos,
  counted by who owns the folder they are in rather than by who can read them, with folders nobody owns under
  **No owner**. Anyone else sees only their own numbers.
- When the trash holds anything, a line says how much (**2.1 GB in the trash**) and **Open trash** goes to the trash,
  where it can be emptied. Space in the trash is not counted with the photos and videos.
- **Review** beside **Duplicates** opens the duplicates review (JN-PH-022).
- **Review** beside **Clean up** opens the cleanup review of bursts, screenshots and very large videos (JN-PH-079).
- **Biggest items** lists the largest photos and videos first, each with its size, date and folder, and a video
  marked as one. **Show more** loads the next page, so the view stays quick on a large library.
- Tapping an item opens it in the viewer; closing the viewer comes back to the storage view, with the items loaded and
  marked before still there (#5728).
- While items are marked, the bar at the bottom counts them and adds up their size. Nothing is deleted before the
  confirmation. After the delete, a message says how much moved to the trash and that emptying the trash frees it;
  space is never promised beforehand.

**Notes:**

- The totals and the list are read when the page opens, so a file added while it is open shows on the next visit or
  refresh.

### JN-PH-047: See a camera RAW photo on a Quark with no RAW tools

**Preconditions:** JN-PH-001, on a Quark with neither `dcraw` nor `exiftool` installed, with a camera RAW photo
(`.cr2`, `.cr3`, `.nef`, `.arw`, `.dng`, `.orf`, `.rw2`, `.raf`, `.mrw` and the other formats in JN-PH-001's notes)
uploaded as it came off the camera.

**Steps:**

1. Open Files and find the RAW photo.
2. Open Photos and find it in the grid.
3. Open it.

**Expected result:**

- In Files the row shows a thumbnail of the photo rather than the plain image icon, and in Photos the tile does.
- The viewer shows the photo as a JPEG, the right way up.
- Both come from the JPEG preview the camera embedded in the file, read on the Quark with nothing extra installed
  (#4198). The file is never changed.

**Notes:**

- The preview is what the camera rendered when it took the photo, not a fresh development of the sensor data.
- A RAW with no preview the Quark can find still goes to `dcraw`, then `exiftool`, when one is installed. Without
  either it has no thumbnail, and the library index lists it as a RAW photo this Quark can't convert (JN-PH-022).
- A RAW inside an archive still has no thumbnail and downloads as it is (#1851).

### JN-PH-037: Back up this Android phone while Quark is closed

**Preconditions:** JN-PH-032 on an Android phone, with notifications allowed when the phone asked on turning backup
on.

**Steps:**

1. Close Quark, or switch to another app.
2. Take a photo with the phone's camera app and wait a few minutes on Wi-Fi.
3. Open Quark and navigate to `/photos`.
4. With Quark closed again, add a few hundred photos to the phone, for example by copying them from a computer.
5. In Settings > Phone backup, turn on **Only while charging**, unplug the phone, and repeat step 2.
6. With **Only while charging** off again and remote access set up on this phone (JN-ST-011), take a photo away from
   home on somebody else's Wi-Fi, with Quark closed.
7. Pause remote access on this phone and repeat step 6.

**Expected result:**

- After step 2 the new photo is on the Quark in the backup folder (JN-PH-032) without Quark being opened. It is
  the same backup: the same folders, the same check of each file's SHA-256, and nothing deleted. Android also wakes
  a run about every hour.
- Step 3 shows "Backed up just now", or carries on from where the background run stopped. Nothing is sent twice.
- During step 4 a notification says "Backing up 120 of 3,400 to your Quark" and counts up. Tapping it opens Quark.
  It goes away when the run ends.
- Step 5: nothing runs in the background until the phone is plugged in again. Opening Quark still backs up right
  away.
- **Wi-Fi only** holds in the background too: Android waits for an unmetered network, and on mobile data nothing is
  sent.
- Step 6: the photo is on the Quark without Quark being opened. The run looks for the Quark at home first, then
  connects over remote access, and disconnects when it ends.
- Step 7: nothing is sent until the phone is home again or remote access is turned back on.

**Notes:**

- Android decides when a run actually starts and may delay it to save battery. A run Android stops early is picked
  up by the next one.
- A wake while Quark is open but in the background runs in the app itself. Opening Quark during a background run
  ends the background one before its next file.
- Opening Quark while a background run is connected over remote access closes the run's connection and starts the
  app's own. The phone never holds two at once.
- A phone that cannot reach its Quark at home or over remote access waits for the next run.
- Turning backup off, or signing out, cancels the background runs.

### JN-PH-045: Look around in a panorama or a 360 photo

**Preconditions:** JN-PH-001, with a phone panorama (a photo more than two and a half times as wide as it is tall)
and a 360 photo (a Photo Sphere from an Android phone, or a photo from an Insta360 or Ricoh Theta camera) on the
Quark.

**Steps:**

1. Open the panorama, and drag or swipe left and right.
2. Tap **View flat**, then **Look around**.
3. Open the 360 photo, and drag in every direction, all the way round.
4. Pinch, or scroll the mouse wheel, to zoom in and out.

**Expected result:**

- The panorama opens filling the screen's height, on the middle of the picture, with a **PANO** badge at the top
  right. Dragging pans along it; a quick swipe keeps it sliding for a moment.
- **View flat** shows the whole picture as an ordinary photo, which pans and zooms as any photo does (JN-PH-003),
  and the button becomes **Look around**, which brings the panorama back.
- The 360 photo opens with a **360°** badge, seen from inside: straight ahead is the middle of the picture,
  dragging turns the view the way the finger moves and goes all the way round without an edge, and looking up or
  down stops at straight up and straight down. A photo sphere that left out the sky or the ground shows black
  there.
- Pinching or the mouse wheel zooms between a close view and a wide one. **View flat** shows the plain image, as
  for the panorama.
- An ordinary photo opens as before, with no badge.
- With reduced motion on, a drag stops where the finger lifts, in both views.
- On iOS and Android, a **Move phone** toggle beside the badge (tooltip "Move phone to look around") turns the
  gyroscope on for the photo on screen so turning the phone pans a panorama or turns a 360 photo. It is off by
  default, including under reduced motion, and can be toggled on at any time while looking around. Dragging still
  works while it is on, and the two add together. Switching to **View flat**, rotating the photo, or moving to
  another photo turns it off. Web and desktop do not show the control.
- In the grid, the panorama's thumbnail carries a small **PANO** chip and the 360 photo's a **360°** chip in the
  bottom right corner, above the favorite star, clear of the **LIVE** badge and the selection checkbox. An ordinary
  photo carries neither. A screen reader hears "Panorama" or "360 photo" before the file name.

**Notes:**

- The Quark tells the two apart from the photo's own metadata (its Photo Sphere tags), or for a panorama without
  them from its shape. A photo cropped to 2:1 without the tags opens as an ordinary photo.
- A photo rotated in the viewer opens flat.
- While looking around, a swipe does not move to the next photo: the arrows, the keyboard, or **View flat** do.
- The grid marks a photo once the Quark has read it: a fresh upload carries its chip after its thumbnail is first
  drawn or the background index reaches it, and a library from before this release is read by the index.

### JN-PH-052: Adjust a photo's light and color

**Preconditions:** JN-PH-001, with a JPEG or PNG photo on the Quark in a folder you can write to, and a HEIC photo.

**Steps:**

1. Open the JPEG and tap **Edit**. The editor opens on the **Adjust** tab.
2. Drag **Shadows** to the right, **Highlights** to the left, and **Local contrast** to the right.
3. Drag **Vibrance** and **Tint** a little either way, then tap **Reset**.
4. Set **Shadows** again and tap **Save**.
5. Open **More options** and choose **Revert to original**.
6. Adjust the photo again and tap **Save as copy**.
7. Open the HEIC photo and tap **Edit**.

**Expected result:**

- The editor shows the photo with **Light** (highlights, shadows, whites, blacks, local contrast) and **Color**
  (vibrance, tint) sliders, each from -100 to 100 at 0. **Save** and **Save as copy** stay off until a slider
  moves.
- While a slider moves the photo stays on screen; a moment after it rests the picture updates, with a small
  loader in its corner while the Quark draws it. Lifting the shadows brightens the dark parts; local contrast
  brightens parts whose surroundings are dark and holds back bright ones.
- **Reset** puts every slider back to 0 and the photo back as it was.
- **Save** replaces the photo with the adjusted one in the viewer, the grid, its albums and `/frame`, and the
  viewer shows "Saved". The saved photo looks like the editor's preview.
- **Revert to original** brings back the camera's photo byte for byte.
- **Save as copy** writes `<name> (edited).jpg` beside the photo and says so; the photo itself is unchanged.
- The HEIC photo offers only **Save as copy**, which saves the adjusted photo as a JPEG.
- **Cancel**, or the back gesture, with a slider moved asks "Discard your changes?" first.

**Notes:**

- The Quark draws the preview and the saved photo with the same formula (`docs/architecture/photo-edits.md`), so
  they match. Each preview decodes the whole photo on the Quark, so a large photo can take a second or two to update.
- A photo the Quark cannot decode (a camera RAW file, or a damaged one) says it cannot
  be shown instead of a blank editor.
- Levels and curves are JN-PH-071, per-color hue, saturation and luminance JN-PH-072, and sharpening, noise
  reduction, clarity, vignette and grain JN-PH-073.

---

### JN-PH-071: Set a photo's levels and curves

**Preconditions:** JN-PH-052, with a JPEG photo on the Quark in a folder you can write to that looks flat, its
darkest parts gray rather than black.

**Steps:**

1. Open the JPEG and tap **Edit**. The editor opens on the **Adjust** tab.
2. Scroll to **Levels**. With **RGB** picked, drag **Black point** to the right until the darkest parts are black,
   then drag **Gamma** to the right.
3. Pick **Blue** under **Levels** and drag its **White point** to the left.
4. Scroll to **Curves**. With **RGB** picked, tap the square a quarter of the way along and a little below the
   line, then three-quarters along and a little above it.
5. Drag the upper point's handle up and down, then double-tap the lower one.
6. Pick **Red** under **Curves**, tap the square in the middle above the line, and tap **Save**.
7. Open **More options** and choose **Revert to original**.

**Expected result:**

- **Levels** shows a channel picker (RGB, Red, Green, Blue) over **Black point** and **White point**, from 0 to
  255, and **Gamma**, from 0.10 to 10.00 at 1.00. The black point never reaches the white point.
- Raising the black point deepens the shadows; gamma above 1.00 brightens the middle tones. Lowering blue's white point
  turns the photo toward blue, and the RGB sliders keep their values when you switch back.
- **Curves** shows a square with the straight line from black at the bottom left to white at the top right.
  Each tap places a point and the line bends smoothly through it, never overshooting a point; an S of two points
  adds contrast. A handle moves its point between its neighbors, and a double-tap removes it. A curve takes at
  most 16 points; the two ends cannot be removed.
- The preview updates a moment after each change, as for the sliders. Undo steps back one change at a time:
  "Levels RGB", "Levels Blue", "Curve RGB", "Curve Red".
- **Save** writes the photo as the preview showed it, and **Revert to original** brings back the original byte
  for byte.

**Notes:**

- Levels run after the light and color sliders, and curves after levels, each channel's own before the RGB one.
  The curve is a monotone cubic (PCHIP); `docs/architecture/photo-edits.md` writes out every formula.
- A preset (JN-PH-061) saves levels and curves along with the sliders.

---

### JN-PH-072: Change one color's hue, saturation and luminance

**Preconditions:** JN-PH-052, with a JPEG photo on the Quark in a folder you can write to that shows blue sky, green
leaves and a gray or white wall.

**Steps:**

1. Open the JPEG and tap **Edit**. The editor opens on the **Adjust** tab.
2. Scroll to **Color by hue**. Tap the blue swatch and drag **Luminance** to the left and **Saturation** to the
   right.
3. Tap the green swatch and drag **Hue** to the left, then drag **Saturation** all the way to the left.
4. Tap the blue swatch again.
5. Tap **Save**, then open **More options** and choose **Revert to original**.

**Expected result:**

- **Color by hue** shows eight swatches (red, orange, yellow, green, aqua, blue, purple, magenta) with the picked
  one ringed and named, over **Hue**, **Saturation** and **Luminance** sliders, each from -100 to 100 at 0.
- Darkening and saturating blue deepens the sky and leaves the leaves and the wall alone. Turning green's hue to
  the left moves the leaves toward yellow; its saturation at -100 turns them gray. The gray wall does not change
  color whatever the bands are set to.
- Going back to blue shows its sliders where you left them; a swatch with a band set shows a dot.
- The preview updates a moment after each change. Undo steps back one change at a time, "HSL Blue" then
  "HSL Green".
- **Save** writes the photo as the preview showed it, and **Revert to original** brings back the original byte
  for byte.

**Notes:**

- The bands run after levels and curves. A color between two bands' centers takes a smooth blend of both, and
  near-gray colors move less; `docs/architecture/photo-edits.md` writes out the band centers and the formula.
- A preset (JN-PH-061) saves the color bands along with the sliders, levels and curves.

---

### JN-PH-073: Sharpen a photo, reduce its noise, and add clarity, a vignette and grain

**Preconditions:** JN-PH-052, with a JPEG photo on the Quark in a folder you can write to, taken in low light so
it shows grainy noise in a dark area.

**Steps:**

1. Open the JPEG and tap **Edit**. The editor opens on the **Adjust** tab.
2. Scroll to **Detail**. Drag **Luminance noise** and **Color noise** to the right.
3. Drag **Sharpening** to the right, then **Sharpening threshold** a little to the right.
4. Drag **Clarity** to the right.
5. Scroll to **Effects**. Drag **Vignette** to the left, then **Vignette midpoint** and **Vignette feather**.
6. Drag **Grain** to the right and **Grain size** to the left.
7. Tap **Save**, then open **More options** and choose **Revert to original**.

**Expected result:**

- **Detail** holds **Clarity**, **Sharpening**, **Sharpening radius**, **Sharpening threshold**, **Luminance
  noise** and **Color noise**; **Effects** holds **Vignette**, **Vignette midpoint**, **Vignette roundness**,
  **Vignette feather**, **Grain** and **Grain size**. Sharpening, the threshold, the two noise sliders and grain
  run from 0 to 100; the rest from -100 to 100, all at 0.
- Noise reduction smooths the grainy dark area while edges stay sharp, and color noise loses its colored blotches.
  Sharpening crisps edges; the threshold leaves smooth areas alone. Clarity makes textures and middle tones punchier.
- The vignette darkens the corners and edges; moving the midpoint moves where it starts, and the feather softens
  or hardens its edge. Grain adds a fine, even film grain, which looks the same each time the preview redraws.
- The preview updates a moment after each change, and Undo steps back one change at a time, such as
  "Sharpening 40" or "Vignette -35".
- **Save** writes the photo as the preview showed it, at full size, and **Revert to original** brings back the
  original byte for byte.

**Notes:**

- Every radius and the grain's size are shares of the photo's long side, so the preview, drawn smaller, shows what
  the save will look like at that size. Sharpening works at the scale of the photo's own pixels, so on a large
  photo the preview shows only part of it; the saved photo, viewed full size, shows all of it.
- Noise reduction and sharpening read around each pixel, so saving a large photo with them set takes longer than
  with light and color alone. `docs/architecture/photo-edits.md` writes out each formula.
- A preset (JN-PH-061) saves the detail and effects along with everything else.

---

### JN-PH-053: See what arrived recently, and get back what was deleted

**Preconditions:** JN-PH-001, with some photos uploaded or backed up from a phone (JN-PH-032) in the last 30 days,
and some photos deleted from Photos or Files.

**Steps:**

1. Open Photos and pick **Recently added** in the library sidebar (on a phone, from the library picker in the bar).
2. Pick **Recently deleted**.
3. Tap **Restore** on a photo.
4. Tap **Delete forever** on another, and confirm.

**Expected result:**

- Both rows sit under Favorites and the inbox, above the user's own albums. Like Favorites, neither can be renamed,
  deleted, or given photos.
- **Recently added** shows a count beside it and lists the photos that arrived on the Quark in the last 30 days, by
  the same date as the **Added** sort (JN-PH-018). It is the same grid as All photos: the sort button, selection,
  favorites, search and the photo menu all work there. A photo added 31 days ago is not in it.
- **Recently deleted** is the photos in the trash (the Trash page, JN-TR-001), with thumbnails: each one deleted on its
  own, and each one inside a deleted folder. Under each photo it says when it was deleted ("Deleted yesterday") and
  how many days are left before the trash empties it.
- **Restore** puts the photo back where it was, the same as restoring it from the Trash page, and it shows in All
  photos again. Something already at that spot stops the restore and says so; nothing is overwritten.
- **Delete forever** asks first, then removes the photo from the trash for good.
- An account sees only the trashed photos the Trash page would show it.

**Notes:**

- A restored photo comes back without its albums, favorite or rotation: deleting a photo drops those.
- Neither view is in the URL: reloading the page shows All photos.

---

### JN-PH-048: Gather photos into a collection by rules

**Preconditions:** JN-PH-001, logged in (JN-AUTH-002), with a few screenshots named `Screenshot_…png` in
`Pictures/Screenshots` and a scan in a folder named `Scans` on the internal drive.

**Steps:**

1. In Photos, open the **+** beside **Albums**, choose **New collection**, and choose **Screenshots**.
2. Open the new **Screenshots** collection, then open one photo's menu and remove it from the collection.
3. Open the collection's menu, choose **Edit rules**, read the rules, find the photo under the photos taken out,
   and choose **Put back**. Then add `png` under **File types** and save.
4. Choose **New collection** again, name it `Summer 2024`, set the **From** and **To** dates to cover the summer,
   and choose **Create**. Then try **Create** on another with no rule set. Then choose **New collection**, name
   it `Garden`, turn on one of your tags under **Tags**, and choose **Create**. Then choose **New collection**,
   name it `Phone screens`, choose **Tall phone screen** under **Size and shape**, type `640` in **Min width**, and
   choose **Create**.
5. Upload a new screenshot named `Screenshot_new.png` into `Pictures/Screenshots`, then open **Screenshots** again.
6. Open the **Screenshots** menu and choose **Convert to album**, then **Convert**.

**Expected result:**

- After step 1 **Screenshots** sits among the albums with a filter glyph, and shows the screenshots by their names
  and their folder. No file moved: Files shows every one where it was. Choosing **Screenshots** again opens the
  same collection rather than a second one.
- In step 2 the photo leaves the collection and stays in All photos and in Files.
- In step 3 the rules read the file names `Screenshot*`, `Screen Shot*` and `Screen_Shot*` and the folder name
  `Screenshots`, matching any one. The photo put back is shown again.
- In step 4 the dated collection holds the photos taken in that range, or added then when **Date added** is
  chosen. A collection without a rule is refused with "Add at least one rule, so the collection knows which photos
  to show." **Garden** holds the photos carrying that tag, and still does after the tag is renamed; another
  account's tag of the same name on a photo does not count. **Phone screens** holds the photos at least 640 pixels
  wide and shaped like a portrait phone screen, from 9:16 to 9:21, whatever they are named or wherever they are
  filed. A photo Quark has not indexed yet is left out until its headers have been read, as for the media type views
  (JN-PH-073).
- In step 5 the new screenshot is already in the collection: a collection follows its rules every time it opens.
- After step 6 **Screenshots** is an ordinary album holding the photos it showed. A screenshot added later is not
  added to it, and photos can now be added and removed by hand.

**Notes:**

- A collection only shows photos the account can already open, and leaves archived and private photos out. Another
  account sees none of it.
- The rules read only what Quark already knows about a file: its name, type, folder, drive, dates, whether it
  is a favorite, which of your own tags (JN-PH-067) it carries, and its width and height as the photo shows,
  read from its headers when Quark indexes it. The size and shape rule bounds the width and height in pixels and
  can ask for a shape: a tall or wide phone screen, square, portrait 3:4 or landscape 4:3. The **Screenshots**
  preset does not use it, so a preset collection reads only names and folders. A photo carrying any one of the tags chosen
  matches the tag rule. Nothing reads what the picture shows. **Documents** gathers files named `Scan_…`, `Scan …` or
  `CamScanner…` and folders named `Documents`, `Scans` or `Receipts`.
- A collection takes no photos by hand and no sub-albums, and Export leaves it out; convert it to do either.

---

### JN-PH-049: Hide part of a photo before sharing it

**Preconditions:** JN-PH-001, with a JPEG or PNG photo on the Quark that shows something to hide, such as a house
number or a face. The person can change the folder it is in.

**Steps:**

1. Open the photo in the viewer.
2. Tap **Edit** and pick the **Retouch** tab.
3. Pick **Pixelate** and **Rectangle**, and drag across the house number.
4. Pick **Blur** and **Ellipse**, and drag around the face. Drag **Strength** right first for a stronger blur.
5. Tap **Undo**, then **Redo**.
6. Tap the rectangle, then **Remove**, then **Undo**.
7. Tap **Save**.
8. Download the photo, and share it.

**Expected result:**

- Each area shows hidden as soon as it is drawn: in blocks of one flat color for **Pixelate**, smeared for **Blur**.
  Nothing outside the drawn shapes changes.
- Even at the lowest strength the number and the face cannot be read: the blocks and the blur grow with the size of
  the area drawn.
- Undo takes back the last area or removal and Redo puts it back. A tapped area is outlined in the theme color and
  **Remove** takes it out.
- A note under the tools says that Save keeps the unedited photo so it can be reverted, and that the photo is shared
  as it looks there, never through **Download original**.
- After **Save** the viewer shows the photo with the areas hidden. The grid, albums, the download and a share link
  all give the hidden version. The photo keeps its albums and favorite.
- **More › Revert to original** puts back the photo exactly as it was.

**Notes:**

- **Save as copy** writes `<name> (edited).<ext>` beside the photo instead and leaves the photo alone.
- A photo in another format (WebP, GIF, BMP) offers only **Save as copy**, which is a JPEG. A HEIC or camera RAW
  photo cannot be edited, and the editor says so.
- The saved JPEG keeps its date, camera details and orientation, but not the small preview picture cameras put
  inside the file, which would still show what was hidden.
- Leaving with areas drawn asks "Discard your changes?" first.

---

### JN-PH-064: Take the red out of eyes lit by a flash

**Preconditions:** JN-PH-001, with a JPEG or PNG photo on the Quark of a face taken with a flash, whose pupils show
red. The person can change the folder it is in.

**Steps:**

1. Open the photo in the viewer.
2. Tap **Edit** and pick the **Retouch** tab.
3. Pick **Red eye**.
4. Drag a circle around the left eye, then another around the right eye.
5. Tap **Undo**, then **Redo**.
6. Tap the first circle, then **Remove**, then **Undo**.
7. Tap **Save**.

**Expected result:**

- With **Red eye** picked, the **Shape** row and the **Strength** slider are gone, since a red eye is always a
  circle, and the hint under the tools reads "Drag a circle around each red eye."
- Each circle shows its pupil dark as soon as it is drawn. Only the strongly red pixels inside the circle change:
  skin, the iris and the white of the eye inside it keep their color, and nothing outside it changes.
- Each eye is one step: Undo takes back the last circle or removal and Redo puts it back. A tapped circle is outlined
  in the theme color and **Remove** takes it out.
- After **Save** the viewer shows the photo with the eyes fixed, and **More › Revert to original** puts back the photo
  exactly as it was.

**Notes:**

- Nothing finds the eyes: the person draws each circle. A red that is not much redder than its green and blue, or a
  dark one, is left alone, so a circle drawn loosely around the eye does not tint the skin around it.
- **Save as copy**, the formats that can be saved over, and what the saved JPEG keeps are as in JN-PH-049. Red eye and
  blur or pixelate areas can be drawn in the same session.

---

### JN-PH-065: Paint over a blemish with the clone stamp

**Preconditions:** JN-PH-001, with a JPEG or PNG photo on the Quark that has a small spot to cover (a speck of dust,
a blemish, a stray wire) next to plain background. The person can change the folder it is in.

**Steps:**

1. Open the photo in the viewer.
2. Tap **Edit** and pick the **Retouch** tab.
3. Pick **Clone**.
4. Tap the plain background beside the spot.
5. Drag **Size** until the brush is a little wider than the spot, and leave **Hardness** and **Opacity** as they are.
6. Paint over the spot with one drag.
7. Tap **Pick source**, tap another patch of background, and paint over the spot again.
8. Tap **Undo**, then **Redo**.
9. Tap the stroke, then **Remove**, then **Undo**.
10. Tap **Save**.

**Expected result:**

- With **Clone** picked, the shapes and the **Strength** slider are gone. **Pick source** and the **Size**, **Hardness**
  and **Opacity** sliders show instead, and the hint reads "Tap the photo where to copy from." until a place is
  tapped.
- While painting, a ring the size of the brush moves over the source, the same way the brush moves. Each stroke
  starts copying at the source picked, wherever it starts.
- When the drag ends, the spot is covered with the background copied from the source. The edge of the brush blends
  into what was there, and nothing outside the brush changes.
- The second stroke copies from the new source, over what the first one left.
- Each stroke is one step: Undo takes back the last stroke or removal and Redo puts it back. Tapping on a stroke
  picks it, its path is drawn in the theme color, and **Remove** takes it out.
- After **Save** the viewer shows the photo with the spot covered, and **More › Revert to original** puts back the
  photo exactly as it was.

**Notes:**

- Nothing is filled in by guesswork: every pixel painted is copied from the place the person picked, so the source
  has to look like what should be there.
- A stroke whose source runs off the edge of the photo leaves the pixels whose source is outside the photo as they
  were.
- **Save as copy**, the formats that can be saved over, and what the saved JPEG keeps are as in JN-PH-049. Clone
  strokes, red eye circles and blur or pixelate areas can be made in the same session, and each works on what the
  ones before it left.

---

### JN-PH-066: Heal a spot from a nearby patch

**Preconditions:** JN-PH-001, with a JPEG or PNG photo on the Quark that has a small spot (a speck of dust on the
sky, a pimple on a cheek) on a smooth area whose brightness changes across the photo. The person can change the
folder it is in.

**Steps:**

1. Open the photo in the viewer.
2. Tap **Edit** and pick the **Retouch** tab.
3. Pick **Heal**.
4. Drag **Size** until the brush is a little wider than the spot.
5. Brush over the spot with one short drag.
6. Tap the heal, then drag the ring that appears to another patch of the smooth area.
7. Tap **Undo**, then **Redo**.
8. Tap the heal, then **Remove**, then **Undo**.
9. Tap **Save**.

**Expected result:**

- With **Heal** picked, the shapes, the **Strength** slider and **Pick source** are gone; the **Size**, **Hardness**
  and **Opacity** sliders show, and the hint says to brush over a spot.
- When the drag ends, the spot is gone: it is painted over from a patch nearby whose surroundings look most like the
  spot's, with its colors shifted to match the area around the spot, so no lighter or darker patch shows. The edge
  blends into what was there, and nothing outside the brush changes.
- Tapping the heal draws its path in the theme color and a ring where its patch comes from, joined to the path.
  Dragging the ring takes the patch from there instead, as a step of its own, and the heal stays picked.
- Each heal and each move of its ring is one step: Undo takes back the last and Redo puts it back. **Remove** takes
  the picked heal out.
- After **Save** the viewer shows the photo healed exactly as the editor showed it, and **More › Revert to original**
  puts back the photo exactly as it was.

**Notes:**

- The patch is found by comparing the ring of pixels around the spot with rings nearby; nothing is detected,
  generated or sent anywhere. Brushing again over the same spot finds the same patch.
- A spot so large that no patch of its size fits beside it on the photo adds nothing.
- **Save as copy**, the formats that can be saved over, and what the saved JPEG keeps are as in JN-PH-049. Heals,
  clone strokes, red eye circles and blur or pixelate areas can be made in the same session, and each works on what
  the ones before it left.

---

### JN-PH-072: Draw on a photo with markup

**Preconditions:** JN-PH-001, with a JPEG or PNG photo on the Quark. The person can change the folder it is in.

**Steps:**

1. Open the photo in the viewer.
2. Tap **Edit** and pick the **Markup** tab.
3. With **Pen** picked, draw a line on the photo with a finger, a stylus or the mouse.
4. Pick **Highlighter** and a yellow swatch, and drag across part of the photo, crossing back over the line.
5. Pick **Arrow** and drag from empty space to something in the photo.
6. Pick **Rectangle**, then **Ellipse**, and drag across something each time. Move **Width** before one of them.
7. Pick **Text** and a white swatch, move **Text size**, and tap the photo above something. Type two lines, pressing
   Enter between them, and tap **Done**. Tap the text, change a word and tap **Done**, then drag the text a little
   to one side.
8. Pick **Eraser** and tap the rectangle.
9. Tap **Undo**, then **Redo**.
10. Tap **Save**.

**Expected result:**

- Each mark appears as it is drawn, in the color and width picked: the pen line solid, the highlighter see-through
  and no darker where it crosses itself, the arrow with a head at the end the drag finished, and the rectangle and
  ellipse as outlines.
- With **Text** picked, **Text size** takes the place of **Width** and each text box shows a thin outline. A tap off
  every box asks for the text, which appears with its top-left where the tap was, in the color and size picked,
  one line per Enter and never wrapped. An emoji or another character the text cannot show is not typed at all.
  A tap on a box opens it to change, and clearing it there turns **Done** into **Remove**. A drag moves the box.
- With **Eraser** picked, the swatches and **Width** are gone, and tapping a mark takes the whole mark away.
- Each mark drawn and each mark erased is one step, as is placing, changing or moving a text box: Undo takes back
  the last and Redo puts it back.
- After **Save** the viewer shows the photo with the marks exactly where the editor showed them, the text in the
  same letters at the same size, and
  **More › Revert to original** puts back the photo exactly as it was.
- **Save as copy** instead leaves the photo as it was and adds `<name> (edited).<ext>` beside it with the marks drawn
  in.

**Notes:**

- Nothing is recognized: a rough circle stays a rough line, and handwriting stays a drawing.
- With a stylus that senses pressure (an Apple Pencil, a Samsung S Pen), a pen or highlighter line is thinner where
  it was pressed lightly and as wide as **Width** where it was pressed hardest, in the editor and in the saved photo
  alike (#4643). A finger or a mouse draws at **Width** all along.
- A text box holds up to 500 characters on 20 lines, and one markup up to 2,000 characters of text in all.
- Placing a saved signature is JN-PH-077, and reopening a saved markup to change its marks is JN-PH-081.
- **Save as copy**, the formats that can be saved over, and what the saved JPEG keeps are as in JN-PH-049.

---

### JN-PH-077: Sign a photo with a saved signature

**Preconditions:** JN-PH-072, signed in to an account that has not saved a signature yet.

**Steps:**

1. Open a photo in the viewer, tap **Edit** and pick the **Markup** tab.
2. Pick **Signature**. The signature pad opens.
3. Sign in the box with a finger, a stylus or the mouse, then tap **Save**.
4. Pick a color, then tap the photo where the signature should go.
5. Drag from another spot on the photo to place a second, larger signature.
6. Tap **Undo**, then **Save**.
7. Open another photo's markup editor, on this or another device signed in to the same account, and pick
   **Signature**.
8. Tap **Change signature**, sign again and tap **Save**.

**Expected result:**

- The pad starts empty with **Save** off; **Clear** wipes what was drawn.
- After the pad's **Save** the hint reads "Tap the photo to place your signature, or drag to size it.", and the
  button below the colors reads **Change signature**. There is no **Width**: the line grows with the signature.
- A tap places the signature centered where it was tapped, in the color picked. A drag shows the signature growing
  from where the drag started, keeping its shape, and it never runs off the photo.
- One **Undo** takes the whole second signature away.
- After **Save** the photo carries the signature, and **More › Revert to original** puts back the photo exactly as it
  was, as with any markup.
- In step 7 the pad does not open: the saved signature is placed with a tap straight away. Another account never
  sees it and is asked to draw its own.
- After step 8 new placements use the new signature; photos already saved keep the old one.

**Notes:**

- The signature is kept in a hidden file in the account's home, not shown in Files.
- If saving the signature fails, the pad stays open and says so.

---

### JN-PH-081: Reopen a saved markup and change its marks

**Preconditions:** JN-PH-072, saved with **Save** over the photo.

**Steps:**

1. Open the same photo in the viewer, tap **Edit** and pick the **Markup** tab again.
2. Pick **Eraser** and tap one of the marks saved before.
3. Pick **Pen** and draw a new line.
4. Tap **Save**.
5. Open **Markup** a third time, erase every mark, and tap **Save**.

**Expected result:**

- The editor opens with the saved marks drawn on the photo as they were saved, and **Save** stays off until
  something changes. Undo does not reach past them.
- The erased mark is gone from the saved photo, not painted over: the photo shows what was under it.
- After step 5 the photo is exactly as it was before the first markup, and **More › Revert to original** is gone.
- Renaming or moving the photo keeps its marks for the next reopen. Deleting it for good removes them.

**Notes:**

- **Save as copy** writes a copy with the marks drawn in; the copy opens in **Markup** with no marks of its own.
- Saving another kind of edit over the photo (light and color, retouch, and so on) draws the marks in for good: the
  next **Markup** starts from the photo as it stands, with no marks to change.

---

### JN-PH-054: Straighten a photo's perspective and lens

**Preconditions:** JN-PH-001, with a JPEG or PNG photo of a building taken looking up, so its sides lean in toward
the top, or one taken with a wide lens that bows straight lines out.

**Steps:**

1. Open the photo, tap **Edit** and pick the **Straighten** tab.
2. On **Perspective**, drag **Vertical** right until the building's sides stand straight.
3. Or choose **Corners** and drag the four corners onto lines that should be straight, such as the edges of a wall or
   a sign.
4. On **Lens**, drag **Distortion** until lines near the edges stop bowing, and **Dark corners** to lift corners the
   lens left dark.
5. Turn on **Crop empty edges**.
6. Choose **Save**, or **Save as copy**.

**Expected result:**

- A moment after a slider or a corner rests, the photo on screen updates to what Save writes, with a small loader
  in its corner while the Quark draws it.
- On **Corners** the photo shows with only its lens corrections and the four corners over it; the perspective
  shows again on the other tools.
- With **Crop empty edges** on, no empty area shows at the edges; the photo keeps its proportions.
- **Save** shows the corrected photo in the viewer at once and everywhere else, in the same albums and still a
  favorite. **More** › **Revert to original** then puts back the photo exactly as it was.
- **Save as copy** says where the copy went, `<name> (edited)` beside the photo. The photo itself is unchanged.
- A JPEG keeps its date taken, camera details and orientation.

**Notes:**

- Cancel with changes asks **Discard your changes?** first.
- The Quark draws the preview and the saved photo with the same mapping (`docs/architecture/photo-edits.md`), so
  they match. Each preview decodes the whole photo on the Quark, so a large photo can take a second or two to update.
- Any other format, such as WebP, offers only **Save as copy**, which is written as a JPEG. A HEIC or a camera RAW
  photo cannot be corrected yet and says it could not load the photo.
- For a photo whose camera and lens match a profile in the offline lensfun database, **Lens** starts with **Automatic
  lens correction** on (JN-PH-087); otherwise only the manual sliders appear.

---

### JN-PH-046: Make a collage or an animated GIF from photos

**Preconditions:** JN-PH-001, with at least four photos on the Quark in a folder the account can write to.

**Steps:**

1. Open Photos, select four photos, and choose **Make a collage** in the selection bar (under **More** on a
   phone).
2. Pick the two-by-two layout and the **Square** shape. Drag one photo inside its tile to move it, and pinch or
   scroll over it to zoom. Press and hold another tile and drop it on a third to swap their photos. Set a border
   width and a color.
3. Choose **Save**.
4. Select ten photos and choose **Make an animated GIF**.
5. Hold a photo in the strip and drag it to a new place. Set the speed, and choose **Loop** or **Bounce**.
6. Choose **Save**.

**Expected result:**

- The collage editor previews the collage as it will be saved, and the GIF editor plays the photos in the order
  and at the speed set; with reduced motion on, the preview waits for **Play**.
- Each save closes the editor, leaves selection, and says the new file's name: `<first photo> collage.jpg` or
  `<first photo> animation.gif` beside the first photo, numbered when the name is taken. It appears in Photos
  without a refresh.
- The collage is one JPEG, 4096 pixels on its long side, with each photo where it was put. The GIF plays every
  photo in the order chosen, each for the time chosen, forever, at most 1080 pixels on its long side.
- The photos it was made from are not changed.

**Notes:**

- A collage takes 2 to 9 photos and a GIF 2 to 30; outside that the actions do not show. Videos in the selection
  are left out, and a selection holding a photo only this phone has turns both actions off.
- A photo the Quark can't open, such as a damaged file, is left out: its collage tile is the border color, and the message
  after saving names it. When too few are left to make anything, the save says so and nothing is written.
- A photo the account has rotated is used as the library shows it, turned.

---

### JN-PH-055: Archive photos

**Preconditions:** JN-PH-001, with a photo in a user album and two more photos in the library.

**Steps:**

1. Open a photo, open **More options**, and choose **Archive**.
2. Back in the library, tap **Select**, pick the other two photos, and tap **Archive** in the selection bar (under
   **More** on a phone).
3. Open the library sidebar (the title chip on a phone) and tap **Archive**.
4. Open the album the first photo is in.
5. Sign in as another account that can see the same photos and open Photos.

**Expected result:**

- Before anything is archived, a dialog states the rules: archived photos leave your library and search, stay in
  the albums they are already in, nothing is deleted, and other people's views don't change. **Archive** goes ahead.
- The viewer closes and says "Archived 1 photo"; the selection says "Archived 2 photos". All three leave the grid,
  its month sections and a search by name at once, and stay gone after a reload.
- The Archive view shows the same rules at the top and lists exactly the three photos, newest first.
- The album still shows the first photo.
- The other account's library still shows all three.

**Notes:**

- The marks are per account (`docs/architecture/photo-visibility.md`). An admin's library is not changed by anyone
  else's archive, and an admin's own archive hides photos only from that admin.

---

### JN-PH-056: Unarchive photos

**Preconditions:** JN-PH-055.

**Steps:**

1. In the Archive view, open a photo, open **More options**, and choose **Unarchive**.
2. Tap **Select**, pick the other two, and tap **Unarchive** in the selection bar.
3. Go back to the library.

**Expected result:**

- **Unarchive** asks nothing. The viewer closes, and each photo leaves the Archive view as it goes, with
  "Unarchived" saying how many.
- The library lists all three again where they were before.

---

### JN-PH-057: Move photos to private

**Preconditions:** JN-PH-001 on iOS or Android, with a photo in a user album that you have opened in the viewer
before (so this phone has cached it), and a second photo in the library.

**Steps:**

1. Open the first photo, open **More options**, and choose **Move to private**.
2. Tap **Select**, pick the second photo, and tap **Move to private** in the selection bar.
3. Open the album the first photo was in, and start a slideshow of the library.
4. Turn on airplane mode and look for either photo in the library, the album and Files' recent list.

**Expected result:**

- Before anything moves, a dialog states the rules: private photos leave your library, search, albums and
  slideshows until you enter your password, nothing is deleted, and other people's views don't change.
- The viewer closes and says "Moved 1 photo to private"; both photos leave the library and search at once.
- The album no longer shows the first photo, and its count drops by one. The slideshow never shows either photo.
- Offline, no screen shows either photo: their thumbnails, previews and full-size copies were cleared from this
  phone when they were made private.
- Another account's view of both photos is unchanged.

---

### JN-PH-058: Open the private collection

**Preconditions:** JN-PH-057.

**Steps:**

1. Open the library sidebar (the title chip on a phone) and tap **Private**.
2. Enter a wrong password and tap **Unlock**.
3. Enter the password you sign in with and tap **Unlock**.
4. Open one of the photos.

**Expected result:**

- The Private view states the rules at the top and asks for your password; nothing in the collection shows before
  it is entered.
- A wrong password says "That password isn't right. Your private photos stay locked."
- The right password lists both private photos, newest first, and the viewer opens them.
- After ten minutes without locking, the Quark closes the collection by itself: the next action asks for the
  password again.

**Notes:**

- The password never leaves the phone; the app sends the same key it signs in with. Wrong attempts count toward
  the sign-in rate limit.

---

### JN-PH-059: Lock the private collection

**Preconditions:** JN-PH-058, with the collection open.

**Steps:**

1. Tap **Lock**.
2. Unlock again, then go back to Photos with the back button.
3. Return to the Private view.

**Expected result:**

- **Lock** closes the collection at once and shows the password prompt.
- Leaving the view locks it the same way: coming back asks for the password again.
- Each lock clears from this phone the thumbnails and photos the view showed while it was open.

---

### JN-PH-060: Remove photos from private

**Preconditions:** JN-PH-058, with the collection open.

**Steps:**

1. Open a private photo, open **More options**, and choose **Remove from private**.
2. Tap **Select**, pick the other one, and tap **Remove from private** in the selection bar.
3. Go back to the library and open the album the first photo was in.

**Expected result:**

- Each photo leaves the Private view, with "Took 1 photo out of private".
- The library and search list both photos again, and the album shows the first photo again.
- With the collection locked (from the viewer opened in Files, say), **Remove from private** is refused with "Your
  private photos are locked. Enter your password to open them, then try again."

---

### JN-PH-050: Export a photo as a new file

**Preconditions:** JN-PH-001, with a JPEG or PNG photo on the Quark, ideally one taken on a phone with its
location on.

**Steps:**

1. Open the photo and choose **Export…** in the viewer's **More** menu.
2. Under **Size** choose **2048 px**. Under **Format** keep **JPEG** and leave **Quality** at 90. Under **Metadata**
   keep **Remove location**. Under **Where** keep **Beside the original**.
3. Tap **Export**.
4. Export the same photo again, this time choosing **PNG**, **Original**, and **Choose a folder…** to pick another
   folder.
5. Export it once more with **Download to this device**.

**Expected result:**

- The sheet offers WebP, AVIF and HEIC but they cannot be picked, and one line under the formats says the Quark
  can't save photos in them yet. Quality only shows for JPEG.
- After step 3 the sheet closes and says the photo was exported. Beside the photo is a new file named
  `<name> (export).jpg`, 2048 px on its long edge (or the photo's own size if it is smaller, since an export never
  makes a photo larger), upright, and with no location in its details. A second export beside the same photo is
  `<name> (export) (1).jpg`, and so on.
- After step 4 the chosen folder holds `<name> (export).png`, the photo at its own size and pixel for pixel the same.
- After step 5 the export is saved to this device and nothing new appears on the Quark.
- The original photo is never changed. A photo an edit was saved over (JN-PH-021) exports with the edit.

**Notes:**

- **Remove location and camera details** also drops the camera's make, model, lens and serial numbers. **Keep all**
  keeps the location. Every choice turns the photo upright, including a turn saved in the viewer.
- A RAW photo, or one over 64 megapixels, can't be exported yet, and the sheet says so.

---

### JN-PH-051: Export a selection of photos

**Preconditions:** JN-PH-027, with several Quark photos selected.

**Steps:**

1. In the selection bar choose **Export…** (under **More** on a phone).
2. Pick a size, format and metadata, keep **Beside the originals**, and tap **Export 3 photos**.
3. Open **Jobs**.

**Expected result:**

- The sheet offers the same choices as for one photo, without **Download to this device**.
- After step 2 the sheet closes and says the photos are exporting and can be followed in Jobs; the selection ends.
- Jobs lists one export job with its progress. When it finishes, each photo has its export beside it. A photo that
  could not be exported is counted, the rest are exported, and the job ends as failed rather than finished.

---

### JN-PH-061: Save a preset, compare, and undo and redo an edit

**Preconditions:** JN-PH-052, signed in on two clients (a phone and a browser) with the same account, and a second
account.

**Steps:**

1. On the phone, open a JPEG and tap **Edit**.
2. Drag **Shadows** to the right, then **Tint** a little, and apply nothing else.
3. Tap **Save as preset**, name it "Warm", and save.
4. Press and hold the eye button, then let go. Tap it once, then tap it again.
5. Tap **Undo** twice, then **Redo** twice.
6. In **History**, tap **Start**, then tap the last step.
7. In the browser, open another photo's editor and tap **Warm**, then move **Blacks**. Press Ctrl+Z (Cmd+Z on a
   Mac), Ctrl+Shift+Z, and `\`.
8. From the preset's menu, rename it "Golden", then delete it.
9. Sign in as the second account and open the editor.

**Expected result:**

- **Save as preset** is off until a slider moves. "Warm" appears under **Presets** at once, and in the browser's
  editor without saving it again there.
- Holding the eye button shows the photo as it opened until you let go; a tap shows it until the next tap.
- History lists **Start**, **Shadows +…** and **Tint +…** (one step per drag, however far it went). Undoing twice
  returns the photo and every slider to how the session opened, and **Save** turns off; two redos bring both
  steps back. Tapping a step in **History** goes straight to it.
- Tapping **Warm** sets its sliders and adds **Preset Warm** to the history; the sliders can be moved on from
  there. The keys undo, redo, and switch to the original and back.
- Rename and delete change the list on both clients the next time each opens the editor. Photos that used the
  preset keep their edit.
- The second account sees no presets.

**Notes:**

- A preset holds the light and color sliders, levels, curves and color bands only. Detail, crop, geometry,
  retouch and markup are not part of one.
- History lasts for the editing session. After **Save** the saved photo is where the next session starts, and
  **Revert to original** still works.

---

### JN-PH-062: Apply a preset to a selection of photos

**Preconditions:** JN-PH-061 with a preset saved, and a folder you can write to holding several JPEGs and one HEIC.

**Steps:**

1. In Photos, tap **Select** and pick the photos in that folder.
2. Choose **Apply preset** (under **More** on a phone).
3. Pick the preset, keep **Save over photos**, and tap **Apply**.
4. Open the jobs list and watch the job.
5. Open one of the photos and choose **Revert to original**.
6. Select a few photos again, choose **Apply preset**, pick **Save as copies**, and apply.

**Expected result:**

- The dialog lists your presets and says each original is kept, so every photo can be reverted on its own.
- Selection ends and a message says the preset is being applied and to follow it in Jobs. The jobs list shows
  "Apply "<preset>" to N photos" with its progress, and it completes.
- Every selected JPEG shows the edit, in the grid and the viewer, on every client. The HEIC gets an
  `(edited).jpg` copy beside it instead, as the editor would offer.
- Reverting one photo brings back its original byte for byte and leaves the others edited.
- With **Save as copies**, each photo gets `<name> (edited).<ext>` beside it and the photos themselves are
  unchanged.

**Notes:**

- A selection holding a photo only the phone has cannot apply a preset, as with the other Quark actions.
- A photo you can see but not change makes the Quark refuse the whole request before anything is edited; choose
  **Save as copies** into a folder you can write to instead.

---

### JN-PH-063: Let an album fill itself by date, folder or tag

**Preconditions:** JN-PH-001, logged in (JN-AUTH-002), with an album named `Garden` holding a photo or two, and
photos in a folder `DCIM/Garden` on the internal drive. For step 7, a tag `Roses` of your own (JN-PH-067) on one
photo outside `DCIM/Garden`, and another account that also has a `Roses` tag on a photo you can see.

**Steps:**

1. In Photos, open the **Garden** album's menu and choose **Fill automatically…**.
2. Choose **Add folder or drive**, pick `DCIM/Garden`, set **From** to a day before those photos were taken, and
   choose **Save**. Then try **Save** with no date, no folder and no tag.
3. Open **Garden**, then open one photo the rule added and remove it from the album.
4. Upload a new photo into `DCIM/Garden` and wait a few seconds, then open **Garden** again.
5. Open **Fill automatically…** again, read **Added by the rule** and **Taken out by hand**, turn **Paused** on,
   and save. Upload another photo into `DCIM/Garden`.
6. Open **Fill automatically…** once more and choose **Stop filling**.
7. Open **Fill automatically…** on another album, pick **Roses** under **With any of your tags**, and save. Tag one
   more photo **Roses** and wait a few seconds, then take **Roses** off the first photo.

**Expected result:**

- After step 2 **Garden** holds the photos it held before and every photo in `DCIM/Garden` taken on or after that
  day. No file moved or was copied: Files shows each where it was. A rule with no date, folder or tag is
  refused with "Choose a date, a folder or a tag, so the album knows which photos to add."
- In step 3 the photo leaves the album and stays in All photos and in Files.
- In step 4 the new photo is in **Garden**; the one removed in step 3 is not back.
- In step 5 the log lists the photos the rule added, newest first, and the photo removed in step 3 is under the
  photos taken out, with **Put back**. With the rule paused, the second upload is not added.
- After step 6 the album keeps every photo the rule added, and new photos are no longer added.
- In step 7 the album fills with your photos tagged **Roses**, and the one tagged a moment later joins it. The
  other account's **Roses** photo does not. Taking the tag off leaves the photo in the album.

**Notes:**

- The rule adds only photos the album's owner can open and keeps in their library: archived and private photos
  stay out. It reads where a file is, when it was taken and the tags you typed on it, never what the picture
  shows; a photo with no date taken goes by the day it arrived. Several parts together must all match; several
  tags match a photo carrying any one of them.
- A collection (JN-PH-048) cannot also fill itself: its rules already choose everything it holds.
- Sharing the album with other accounts waits on #1952.

---

### JN-PH-067: Tag photos

**Preconditions:** JN-PH-001, logged in (JN-AUTH-002), with a few photos on the Quark. A second account can open
one of them (a shared folder).

**Steps:**

1. In Photos, choose **Select**, select one photo, and choose **Tag…** in the selection bar (under **More** on a
   phone).
2. Type `garden` and choose **Add tag**. Close the sheet.
3. Select three photos, choose **Tag…**, start typing `gar`, and choose **garden** from the suggestions. Then add
   `receipts`, and take **receipts** off again with the **✕** on its chip.
4. Open one of the tagged photos, and open its info panel (**Info** on a phone).
5. Choose **Edit tags** there, take **garden** off, and close the sheet.
6. Sign in as the second account, tag the shared photo `allotment`, then sign back in as the first and open that
   photo's info panel.

**Expected result:**

- After step 2 the tag sheet for that photo lists **garden**. After step 3 all three photos carry **garden**, and
  **receipts** went on and came off all three. A name you already have, ignoring case, is not made twice.
- The info panel's **Tags** section lists the photo's tags. After step 5 it no longer lists **garden**.
- In step 6 the panel lists **allotment · <the other account's username>**. That tag has no **✕**, in the panel or
  in **Edit tags**: only its owner can change it. The first account's tag list and suggestions never offer it.
- The photo files are never changed: no tag is written into a file.

**Notes:**

- Tags are typed by people. Nothing is suggested from what a picture shows.
- A device photo has no Quark record, so it cannot be tagged: **Tag…** is off while the selection holds one.
- With many photos selected the sheet lists the tags added while it is open, not every tag the photos already
  carry.
- Tags follow a photo when it is renamed or moved inside Quark, and are kept in the library backup.

---

### JN-PH-068: Filter photos by tags and favorites

**Preconditions:** JN-PH-067, with some of the tagged photos starred as favorites (JN-PH-005).

**Steps:**

1. In Photos, choose **Filter** (the three lines in the app bar; in the **Tools** menu on a phone).
2. Turn on **garden** and **Favorites**, and close the sheet.
3. Choose **Search** and type part of a tagged photo's file name.
4. Choose **Taken** in the sort, then clear the **Favorites** chip under the bar, then choose **Clear all**.
5. Open an album, choose **Filter**, and turn on **garden**.

**Expected result:**

- After step 2 the grid lists only favorites tagged **garden**, and chips under the bar name **Favorites** and
  **garden**. The **Filter** button shows as on.
- Step 3 narrows those further to the names that match. Every filter applies at once: a photo shows only when it
  passes all of them.
- The filtered grid keeps the chosen sort. Clearing a chip drops just that filter; **Clear all** drops favorites and
  tags and keeps the search.
- In step 5 the album lists only its photos tagged **garden**.
- When nothing passes, the grid reads **No photos match these filters**.

**Notes:**

- Only your own tags filter. Device photos have no tags or favorites on the Quark, so a filter shows Quark photos
  only.
- The search (JN-PH-023), a kind of media (JN-PH-073) and the **Shared library** view narrow the grid together with
  these filters. The sheet has no date, camera or place filter.
- Demo mode filters its sample library by its sample tags on the device.

---

### JN-PH-069: Rename or remove a tag

**Preconditions:** JN-PH-067.

**Steps:**

1. In Photos, choose **Filter**, then **Manage tags**.
2. Choose the pencil beside **garden**, type `allotment`, and choose **Save**.
3. Try renaming another tag to `Allotment`.
4. Choose the bin beside **allotment** and confirm **Remove**.

**Expected result:**

- The list shows each of your tags with how many photos carry it.
- After step 2 every photo that carried **garden** carries **allotment**, and a filter chip for it reads the new
  name.
- Step 3 is refused with "You already have a tag with that name." Renaming never merges two tags.
- After step 4 the tag is gone from the list, from every photo, and from the filter if it was on. The photos
  themselves stay where they were.

**Notes:**

- Only your own tags are listed. Another account's tags on a photo you can open are theirs to rename or remove.

---

### JN-PH-070: See the photos on this phone that are not on the Quark yet

**Preconditions:** Running on iOS or Android, logged in (JN-AUTH-002), Demo mode off, and **Back up this phone**
turned on in Settings (JN-ST-040), with some photos or videos on the phone not backed up yet.

**Steps:**

1. Navigate to `/photos` and tap the "N not on the Quark yet" banner above the grid. Or open the Phone backup screen
   (JN-PH-038) and tap the "N not on the Quark yet" row.
2. Read the list.
3. Tap an item that couldn't be backed up.
4. Tap **Back up now**.
5. Once everything has landed, read the screen again.

**Expected result:**

- Step 1 opens **Not on the Quark yet** at `/photos/phone-backup/pending`, with a back button rather than the
  drawer.
- The screen shows the photos and videos themselves, newest first, as a grid of the phone's own thumbnails, under a
  count and **Back up now**. Each carries a plain state: "Waiting", "Uploading", on an iPhone "Waiting on iCloud",
  "Deleted on Quark" for items previously backed up then removed on the Quark, or, in red, why it couldn't be backed up
  ("This phone couldn't open it").
- Step 3 backs up that one item and nothing else. Tapping an item that has not failed does nothing.
- Step 4 backs up everything shown, including items marked "Deleted on Quark". Automatic backup runs skip items
  marked "Deleted on Quark" so deleting a photo or video on the Quark does not silently re-upload it. The item being
  sent reads "Uploading", and each leaves the grid as it lands. Both are disabled while a backup is going.
- When nothing is left the screen says so in a full sentence with the date the newest photo on the Quark was
  taken: "Every photo and video on this phone is on your Quark. The newest one there was taken on Thursday,
  December 3, 2026."
- The Photos banner shows only while something is left, and photos already on the Quark carry no badge.

**Notes:**

- Opening or pulling to refresh the screen reads the phone's library and confirms recorded hashes against the Quark so
  photos and videos trashed or deleted on the Quark appear here. When the Quark cannot be reached, it falls back to the
  phone's last local record and notes that the counts could not be confirmed. Full backup runs reconcile recorded hashes
  the same way.
- When the phone lets Quark see only some photos, the screen says it can only check those, and the empty sentence
  speaks only for them. With no access at all it says so and lists nothing.
- With backup off the screen still lists what is not on the Quark, says backup is off, and **Back up now** is
  disabled. The Photos banner shows only while backup is on.
- When the phone is too full to get more from iCloud, a note above the list says so.
- "Waiting on iCloud" is known once a run this session has found the original only in iCloud; until then such an
  item reads "Waiting".
- Albums are not touched.

---

### JN-PH-071: Bring in a Google Photos export from Google Takeout

**Preconditions:** Logged in (JN-AUTH-002), Demo mode off. The zips Google Takeout made of Google Photos
(`takeout-<date>-001.zip`, `-002.zip` and so on) are in one folder on the Quark: uploaded through Files (JN-FB-006)
or already there. The account can add files to that folder.

**Steps:**

1. Navigate to `/files` and open the folder holding the zips.
2. Open the menu of any one of them and tap **Import into Photos**.
3. Watch the jobs badge until the import finishes.
4. Open Photos, then the albums list.
5. Open the new **Google Photos** folder beside the zips in Files and open **Import summary.txt**.
6. Run **Import into Photos** on the same zip again.

**Expected result:**

- Step 2 says the import has started. The menu item shows only on a zip whose name starts with `takeout-`, and
  never inside an archive.
- Every zip of the export is read as one import, whichever of them was chosen. Another export in the same folder is
  left alone.
- Step 3 shows the job's progress, and photos appear in Photos while it runs.
- Each photo and video is in the **Google Photos** folder, in a folder named after the one Takeout put it in
  ("Photos from 2019", or an album's name).
- A photo shows the date it was taken in Google Photos, including a date the person corrected there, rather than
  the date its camera wrote. A photo Takeout gave no date keeps its camera's date. The file itself is not rewritten.
- Each Takeout album is an album of the same name in step 4, holding its photos. A photo in several albums is
  stored once and is in each. An album the account already had by that name is added to rather than doubled.
- No `.json` file from the export is in the **Google Photos** folder, and nothing from the Google Photos trash is
  imported.
- The summary in step 5 counts the photos and videos imported, the albums created, and the items skipped, and names
  each skipped item and why: already on the Quark, in the Google Photos trash, or unreadable.
- Step 6 imports nothing and creates no album. Its summary lists every photo as already on the Quark.

**Notes:**

- A photo the Quark already held before the import, such as one phone backup sent (JN-PH-038), is not stored a
  second time. It goes into its Takeout albums where it already is.
- The date a person set in Google Photos stays with the photo until it is moved or renamed. After that the camera's
  date shows again.
- The zips can be deleted once the import has finished.

### JN-PH-073: Browse photos by kind of media

**Preconditions:** The library holds a video, a Live Photo, a screenshot, a camera RAW file, a panorama, a selfie
taken on an iPhone's front camera, and a video recorded in slow motion (120 frames per second or more).

**Steps:**

1. Open Photos. On a phone, open the library picker.
2. Find the **Media types** section, below **Archive** and **Private** and above the albums.
3. Choose **Screenshots**.
4. Choose **Filter**, turn on **Favorites**, and close the sheet.
5. Choose **Slow motion**, then **All photos**.

**Expected result:**

- The section lists **Videos**, **Live Photos**, **Screenshots**, **RAW**, **Panoramas**, **Selfies** and **Slow
  motion**, each with how many it holds. A kind with nothing in it has no row, and with none the section is not
  shown at all.
- After step 3 the grid lists only screenshots, in the chosen sort, under the title **Screenshots**, and the row is
  highlighted in place of **All photos**. A phone's picker closes.
- Step 4 narrows the screenshots to the favorite ones; **Clear all** on the chips keeps the view.
- **Slow motion** lists only the slow-motion videos. **All photos** goes back to the whole library.

**Notes:**

- Nothing is recognized from the picture. Each kind comes from the file's name, type and headers:
  - **Videos**: a video file, other than a Live Photo's companion clip.
  - **Live Photos**: a photo with its companion video beside it, or a motion photo.
  - **Screenshots**: a file named like `Screenshot_…` or `Screen Shot …`, or in a `Screenshots` folder (the same
    clues as the **Screenshots** collection preset, JN-PH-048), an iOS screenshot's EXIF comment, or a PNG with no
    camera in its headers and a screen's shape.
  - **RAW**: a camera RAW file (JN-PH-017 lists them).
  - **Panoramas**: the photos the grid badges as a panorama or 360 photo.
  - **Selfies**: a photo whose lens is named as a front camera. iPhones write that; many Android phones write no
    lens, so their selfies are not found.
  - **Slow motion**: a video whose container says 120 frames per second or more.
- The library index (the background pass behind duplicate detection) reads each file's headers once. Until it
  reaches a file, that file counts only under the kinds its name and type give it, and the section reads **Still
  sorting some photos**.
- Only photos you can read are counted or listed. Device photos have no kinds on the Quark; choosing a view while
  **Showing** is **Mobile** moves the phone to **Quark**.
- A view is not in the URL, like **Recently added**.

---

---

### JN-PH-074: Browse photos on a map

**Preconditions:** Some photos were taken by a camera that saved its GPS position in the photo's EXIF data, and
**Show photos on a map** is on in Settings › General › Photo map (it is by default).

**Steps:**

1. In Photos, tap **Locations** in the bar's second row (on a phone, in its **Tools** menu), or under **Archive** and
   **Private** in the library sidebar (on a phone, in the **Library** picker).
2. Zoom and pan the map: pinch, scroll wheel or touchpad, the **+** and **−** buttons, or, with the map focused,
   the `+` and `-` keys and the arrow keys.
3. Tap a marker. On a phone its photos rise in a sheet you can drag up to a full grid; on a wide screen they open in
   a pane beside the map. Double-tap a marker to zoom into it.
4. Tap a photo to open it in the viewer, or long-press to select some and tap **Add to album**.
5. Tap **List** in the bar for the same places as rows, which a keyboard or screen reader can walk.
6. In the viewer's info panel, tap the small map above a photo's coordinates to open Locations centered there.

**Expected result:**

- Each marker shows the newest photo of the ones it stands for, and a count when there is more than one. Markers
  merge as the map zooms out and split as it zooms in, down to single photos.
- A marker's photos are exactly those it counts, newest first. Nothing is copied or created by looking; Add to album
  adds each photo where it already is, as the library's own Add to album does.
- Under the map, a line reads "N of M photos have a location · K have none", and says how many the Quark is still
  reading while the library index runs.
- "© OpenStreetMap contributors" is on every map, linking to OpenStreetMap's copyright page.
- A photo another account keeps private never shows up in a marker, a count or a thumbnail.

**Notes:**

- Positions come only from each photo's own EXIF GPS. There is no recognition, and markers carry no place names: a
  photo with no position, or a 0,0 one, is not placed.
- Map tiles come from the Quark's own offline tile pack, a `z/x/y.png` tree under `maps/tiles` in its data
  directory, by default. Settings can switch them to OpenStreetMap's public servers or a household tile server
  instead. Whichever serves them learns only which area is on screen: no photo's position is ever part of a
  request.
- Turning the photo map off hides Locations and the viewer's preview, and no tile is fetched. The choice belongs to the
  account, so it follows the person to every device they sign in on (JN-ST-042).

### JN-PH-075: Change or remove where a photo was taken

**Preconditions:** Logged in (JN-AUTH-002), Demo mode off, with write access to a folder holding a photo whose
file has a GPS position, and a second photo with none.

**Steps:**

1. Open the photo with a position and open its info.
2. Under **Location**, choose **Edit location**, type `51.5007, -0.1246`, and choose **Save**.
3. Choose **Edit location** again and choose **Remove location**.
4. Choose **Edit location** again and choose **Revert to original**.
5. Back in the grid, select both photos and choose **Location…**, type `48.8584, 2.2945`, and choose **Save**.
6. Open the photo that had no position.

**Expected result:**

- After step 2 the info shows the place nearest the pin, "Set by hand" under it, and **Open in Maps** opens that
  pin.
- After step 3 the section reads "Location removed", with no maps link, though the file still holds its GPS.
- After step 4 the info shows the place from the file again, without "Set by hand".
- After step 5 the selection ends and both photos are at the pin; step 6 shows it with "Set by hand".
- The file on disk is never changed: downloading the original keeps the GPS it was taken with.

**Notes:**

- A location is a pin, typed as latitude and longitude. Quark looks up no place names, so it makes no request
  to anyone else; the place shown is the nearest town from its own offline list.
- In the United States, Canada and Australia the place includes the state, province or territory: "Portland, Oregon,
  United States of America". Everywhere else it is the town and country: "Paris, France". Near a state line the
  nearest town, and so the state, can be the neighbor's.
- The change belongs to the photo, so every account that can see it sees it, on the info panel and on the map.
  An account that can only read the photo sees the location in use and has no **Edit location**.
- Moving or renaming the photo keeps the change; deleting it drops it.
- Save stays off until the field holds a latitude within ±90 and a longitude within ±180 that is not 0, 0.
- A selection may mix photos and videos; only the photos change.

---

---

### JN-PH-076: Fix when a photo was taken

**Preconditions:** Logged in (JN-AUTH-002), Demo mode off, with write access to a folder holding photos: one whose
camera clock was an hour off, a few from a trip whose camera stayed on home time, and a few scanned prints with no
date.

**Steps:**

1. Open the photo whose clock was off and open the info panel (JN-PH-013). Under **Date & Time** choose **Edit date
   and time**, move the time an hour back, and choose **Save**.
2. Choose **Undo** in the message that follows.
3. In All photos, select the trip photos (JN-PH-027) and choose **Adjust date…** (under **More** on a phone).
   Choose **Time zone**, pick where they were taken, and apply.
4. Select the scanned prints, choose **Adjust date…**, choose **Set one date**, pick a day in summer 1994, and apply.
5. Open one of the prints, choose **Edit date and time**, then **Revert to original**.
6. Open a photo in a folder you can only read, and open its info panel.

**Expected result:**

- After step 1 the panel shows the new date and time, on the clock where the photo was taken when its time zone is
  known ("14:02 · UTC+1"), with "Camera said 15:02" beneath it. The photo moves to its new place under the Taken sort
  and into the right month.
- Step 2 puts the date back as it was.
- After step 3 the trip photos keep the moments they were taken and show the clock of the zone picked; the gaps
  between them do not change. Open grids reload once, not once per photo.
- After step 4 the prints sort together in July 1994, in the order they were selected, a second apart. A shift
  leaves a photo with no date at all alone and says how many it skipped.
- After step 5 the print shows the date it had before, or the file date with "Estimated from file date" if it never
  had one.
- In step 6 the date shows with no **Edit date and time**.

**Notes:**

- The photo file is never changed: the correction is kept beside the photo on the Quark, so everyone who can open
  the photo sees it, and only someone who can write to its folder can make it.
- A correction moves and renames with the photo, and goes when the photo is deleted.
- Writing the corrected date into a downloaded or exported copy is not built yet.

---

### JN-PH-077: Look back at photos from this day in earlier years

**Preconditions:** Logged in (JN-AUTH-002), Demo mode off, with photos on the Quark whose capture dates the Quark
has read, some taken on today's date (or within three days of it) in earlier years, one of them archived.

**Steps:**

1. Navigate to `/photos` with no album, filter or search open.
2. Read the **Looking back** row above the grid, and tap a photo in it.
3. Close the viewer and tap the close button in a photo's corner.
4. Refresh Photos.
5. In Settings, General, turn off **Show photos from this day in earlier years**, and go back to Photos.

**Expected result:**

- The row is headed **Looking back** and groups the photos by year, the most recent first: "1 year ago",
  "3 years ago". Only photos taken within three days of today's date in an earlier year appear. Nothing else is
  pulled in.
- Photos you cannot open, archived photos and private photos never appear.
- Step 2 opens the photo in the viewer, which steps through the row's other photos.
- Step 3 removes the photo from the row, and after step 4 it stays gone.
- After step 5 the row is gone completely. Turning the switch back on brings it back, without the photos you
  dismissed.

**Notes:**

- The photos are picked by the date they were taken and nothing else: no faces, places or picture content. A photo
  whose capture date has not been read yet does not appear until it has, and videos never do.
- The row shows only on the whole library. An album, a filter, a media type, a search, Favorites and the phone's
  own photos show exactly what they ask for.
- On the 29th of February a year without one looks back to the 28th.
- A photo moved or renamed after it was dismissed can come back.

---

### JN-PH-078: Choose a Live Photo's key photo

**Preconditions:** A Live Photo on the Quark (its still with the `.MOV` beside it, or a motion photo whose video
plays here) open in the image viewer (JN-PH-003), on iOS, Android, Linux or a browser. For step 8, a second account
that can view the photo but not change it.

**Steps:**

1. Open **More options** and choose **Choose key photo**.
2. Drag along the strip of frames under the photo, then tap **Next frame** and **Previous frame**.
3. With a keyboard, focus the strip and press Right, Shift+Right, Home and End.
4. Tap **Make key photo**.
5. Tap **Undo** on the message that follows.
6. Choose a key photo again and go back to the grid.
7. Open **Choose key photo** again and tap **Reset to original**.
8. Signed in as the second account, choose a different key photo for the same photo, then sign back in as the
   first.

**Expected result:**

- Step 1 opens **Key photo** with the photo where the viewer showed it and its motion paused over it, the strip
  under it. While the motion loads the strip shows placeholders and nothing moves. A motion that cannot be played
  here says so, and **Make key photo** stays disabled; the menu entry is disabled when this device cannot read
  frames or the motion did not load.
- Step 2 moves the picture a frame at a time under the handle, ticking on a phone at each frame. While dragging, a
  larger copy of the frame under the finger shows above the strip.
- Step 3 moves one frame, ten frames, and to either end. A screen reader reads the strip as a slider, "Frame 34 of
  90, 1.1 seconds".
- Step 4 shows the chosen frame in the viewer in place of the camera's still, fading over it, with "Key photo
  updated." and **Undo**. A dot under the strip marks the key photo the next time the picker opens, and **Make key
  photo** is disabled while the handle sits on it.
- Step 5 puts the previous key photo back, or the camera's still.
- Step 6 shows the chosen frame as the photo's thumbnail in the grid, in albums and everywhere else it appears.
- Step 7 puts the camera's still back everywhere, for every account that has not made a choice of its own.
- Step 8: the first account, which can change the photo, still sees its own choice, and so does everyone else. The
  second account sees the frame it chose. An account that can only view a photo chooses for itself alone.
- **Cancel** after moving the handle asks **Discard your change?**, with **Keep editing** and **Discard**. Without a
  move it leaves at once.

**Notes:**

- The photo and its video are never changed. The Quark keeps the frame's time and the frame this device rendered,
  so the choice follows the photo when it is moved or renamed, goes when it is deleted, and comes back with a
  restore from a backup drive (JN-SD-020). A choice restored without its frame is rendered again the next time
  its account opens the photo.
- **Download** and **Export…** still save the original still.

---

### JN-PH-079: Clean up bursts, screenshots and very large videos

**Preconditions:** Demo mode is off, and the library holds a burst (several photos taken a moment apart that look
alike), some screenshots, or videos of 256 MB or more. Photos has looked through the library (JN-PH-022's index).

**Steps:**

1. Open the storage view (JN-PH-044, `/photos/storage`) and tap **Review** beside **Clean up** (`/photos/cleanup`).
2. In a burst, tap the frames to delete, until one is left.
3. Tap the last frame left.
4. Tap the circle beside a screenshot and beside a video, then tap **Delete N items**.
5. Confirm.

**Expected result:**

- Step 1 opens **Clean up**, with a back button rather than the drawer. It lists, in this order and only when each
  has anything: **Bursts**, newest first, each burst one card; **Screenshots**, newest first; **Very large videos**,
  largest first. Each heading says how many there are, and a long section says it shows the first 200.
- Nothing starts marked, and nothing is suggested. Each burst frame reads **Keep** until tapped, then **Delete**.
- Step 3 does nothing: a burst always keeps at least one frame. Its heading counts the frames kept.
- Tapping a screenshot or video row opens it in the viewer; closing the viewer comes back here, with the
  same items marked (#5728).
- While items are marked, the bar at the bottom counts them and adds up their size.
- The confirmation says everything moves to Trash and can be restored, and, when a deleted burst frame was a
  favorite or in an album, that the favorite or album membership moves to the frame kept.
- After the delete, a message says how much moved to the trash and that emptying the trash frees it. Space is never
  promised beforehand. Only the items marked are touched.

**Notes:**

- Nothing is chosen by what a picture shows. A burst is the frames Photos stacks as a burst (JN-PH-043): taken
  within a second of each other in one folder, with stored perceptual hashes alike. A screenshot is whatever the
  **Screenshots** media view lists (JN-PH-073), told by its name, folder or headers. A very large video is one of
  256 MB or more.
- A burst frame that is also a screenshot is shown only in its burst, so the burst keeps its frame.
- The review covers what Photos lists to the account: their archived and private photos and the folders they keep
  out of Photos are left out.

### JN-PH-080: See your photos grouped into trips

**Preconditions:** The photo map is on for your account (Settings), and the Quark holds photos with a GPS position
in their EXIF: some taken at home, and at least 10 taken more than 50 km away over a day or more, with no gap of
more than two days between them. The index has read their dates and positions.

**Steps:**

1. Open the library sidebar (the title chip on a phone) and tap **Trips**.
2. Read the card at the top, and tap **Yes, that is home**.
3. Tap a trip.
4. Tap the pencil, name the trip, and save.
5. Tap **Save as album**, keep or change the name, and save.
6. Tap the eye to hide the trip, then go back to Trips.

**Expected result:**

- Step 1 opens **Trips** at `/photos/trips`, with a back button rather than the drawer.
- Until home is set, the card says where most of your photos were taken ("near Edinburgh, United Kingdom") and asks
  whether that is home. No trips are listed yet. **Choose home** sets it by hand instead: a latitude, a longitude
  and a radius.
- Once home is set, the card says where home is and the radius, and the trips are listed newest first, each with a
  cover photo, the nearest town ("Lisbon, Portugal", or "Portland, Oregon, United States of America") or its dates, and a line such as "12–19 Jun 2025 · 340 photos".
  Photos taken at home before and after are not on a trip, and a lunch or an evening out nearby is not a trip.
- A trip opens at `/photos/trips/<the day it started>` with its photos oldest first, including photos without a
  position taken during it. Tapping one opens the viewer.
- The new name shows in the bar and on Trips.
- **Save as album** makes a normal album holding every photo on the trip, and says how many went in. No file moves.
- A hidden trip leaves the list; the eye in the Trips bar shows hidden trips again, marked.

**Notes:**

- Trips are worked out on the Quark from capture times and positions alone, each time the view opens, so a photo
  added later joins its trip. Place names come from the Quark's own place table; no third party is asked.
- With the photo map off there is no **Trips** row, and `/photos/trips` says how to turn it on.
- Home, names and hides are kept in your account's settings; other accounts have their own.
- The rules (50 km, two days, 10 photos over a day) are defaults, not settings yet.

---

### JN-PH-072: Send a copy of a photo to someone outside the Quark

**Preconditions:** A Quark photo is open in the image viewer, or is the one photo selected on the Photos page. The app
runs on Android, iOS, macOS or Windows; a browser and the Linux app differ as in JN-FB-067.

**Steps:**

1. Tap **Share** in the viewer, or **Share…** with one photo selected.
2. Tap **Send with another app**.
3. Pick an app in the system share menu, such as Messages or email, and send.

**Expected result:**

- The share sheet shows the people on this Quark as faces, as in JN-PH-016, with **Send with another app** under them.
- Step 2 opens the system share menu right away with the photo as a file under its own name. A photo over 10 MiB
  shows progress on the button first, with **Cancel** beside it. On an iPad the menu points at the button.
- The photo loses what the account chose to remove from downloads, by default its location (JN-PH-042).
- When the location cannot be removed from that file type (HEIC, TIFF, RAW, video), or the account keeps it, a line
  under the button says **May include where it was taken**, and nothing is asked. A photo that turns out to have kept
  its location without that line asks **Send `<name>` with its location?** first.
- A failed download says why in the sheet, the way a refused change does, and nothing is sent.

**Notes:**

- Nothing passes through AutoButler: the file goes from the Quark to this device, then to the app the user picks.
- A browser holds the file in memory until it is sent, which is why a very big one is saved instead.
- A link that someone outside the household can open is not available yet; it waits on how outsiders reach a
  Quark (#4211, #1338).
- Covered by `test/widgets/sharing/show_share_sheet_test.dart`, `test/utils/file_viewer_actions_test.dart`, and
  `packages/quark_widgets/test/sharing/quick_share_sheet_test.dart`.

---

### JN-PH-082: Share one photo frame between several people

**Preconditions:** Two accounts, each with an album that has photos, and each with a phone signed in to Quark. A
screen showing `/frame` (JN-PH-026). An admin account.

**Steps:**

1. As an admin, go to `/settings/people` and turn on **Let several people use one photo frame**.
2. Sign the screen in from the first person's phone (JN-PH-026, step 2) and pick an album.
3. On the screen, tap the picture, then **Someone else**, then **Add someone**, and sign it in from the second
   person's phone.
4. Tap the picture, then **Someone else**, and tap the first person's name.
5. Tap the picture, then **Sign out**.
6. As the admin, turn **Let several people use one photo frame** off, then reload the screen.

**Expected result:**

- The setting is off until an admin turns it on. Off, a frame keeps one person: whoever signs it in from their
  phone signs the person before them out of it, and their photos are no longer on it.
- Before step 2, the phone's approval says that other people can sign the screen in too, and that anyone in front
  of it can show your albums.
- After step 3 the screen shows the second person's albums. **Someone else** lists both people by name, with
  **Add someone** below.
- After step 4 the screen goes back to the first person's album; each person's last album is kept for them.
- Step 5 signs out only the person showing. The screen asks **Who's looking?** if more than one person is left, or
  goes straight to the one who is.
- After step 6 the screen keeps only the person it was showing and signs everyone else out of it.

**Notes:**

- The screen shows one person's albums at a time, never a mix. Each person sees only their own albums, as on their
  own phone; an admin's sign-in on the screen shows the admin's own albums too.
- A person is added from their phone only. Typing a username and password on the screen is offered while nobody is
  signed in to it.
- Each person can also sign the screen out from Settings on their phone, where it is listed with their other
  sign-ins, and turning an account off signs it out of every screen.
- Signing in again from the same phone replaces that person's earlier sign-in on the screen rather than adding them
  twice.

---

### JN-PH-083: Show today's calendar on a photo frame

**Preconditions:** A screen showing `/frame` and signed in (JN-PH-026). Events on the calendar for today and tomorrow,
some made by you and one made by someone else in the household.

**Steps:**

1. On the screen, tap the picture, then **Calendar**, and unlock the screen with your phone (#4722). (On the album
   list, **Show my calendar instead** does the same without a phone.)
2. Wait until 10 at night.
3. Tap the screen, then the picture again, then **Albums**, and unlock the screen with your phone.

**Expected result:**

- Before step 1, the phone's approval says the screen can show your photo albums and your own calendar events, and
  nothing else.
- After step 1 the photos give way to the time and date at the top and two columns below, **Today** and
  **Tomorrow** (one above the other on a tall screen), in large type. Each event shows its time, or **All day**, its
  title and its place. An event that began yesterday shows **Until** and the time it ends. Today leaves out what has
  already ended, and a day with nothing on it says **Nothing planned**.
- Only the events you made show. Someone else's event on the household calendar never does, even on a shared frame
  (JN-PH-082), and neither do any event's notes. Repeating events show on the days they fall on, as in the app.
- The list refreshes every five minutes. The screen remembers the choice for you, and on a shared frame each person
  keeps their own.
- In step 2 the events go dark with the photos' night rules and only the dim clock shows; a tap brings them back
  for five minutes, refreshed.
- Step 3 goes back to the album list, and **Play** shows photos again.

**Notes:**

- The calendar part of the page, `agenda.js`, loads only when someone picks **Calendar** or one of your events has
  a reminder (JN-PH-086), so a screen that only shows photos does not download it.
- Nothing on the calendar moves, so reduced motion changes nothing here.
- The screen asks the Quark only for today and tomorrow, and a screen signed in from a phone is sent only your own
  events, without their notes.

---

### JN-PH-084: Play, pause and skip what is playing from a photo frame

**Preconditions:** A screen showing `/frame` and signed in (JN-PH-026). Quark open on your phone, playing a song from
an album, so there is a next song in the queue.

**Steps:**

1. On the screen, tap the picture, then **Now playing**, and unlock the screen with your phone (#4722).
2. Tap **Pause** on the screen.
3. Tap **Play**.
4. Tap **Next**.

**Expected result:**

- Before the screen is signed in, the phone's approval says the screen can show your photo albums and your own
  calendar events, and see what you're playing and control it: play, pause or skip to the next song.
- After step 1 the screen shows the song's cover, title, artist and album in large type, with a progress bar, and
  **Pause** and **Next** buttons under it.
- After step 2 the music stops on the phone within a few seconds, and the screen says **Paused** and its button
  reads **Play**. Step 3 starts it again.
- After step 4 the phone plays the next song in its queue, and the screen shows it within a few seconds. At the end
  of the queue **Next** does nothing.
- Tapping the buttons does not open the frame's menu, and they need no phone: anyone in front of the screen can
  pause or skip. On a shared frame (JN-PH-082) they control only the music of the person showing.

**Notes:**

- The screen sends the command with the sign-in of the person showing, and only for the song it shows. If the phone
  has moved on to another song since, the command is refused and the screen catches up on its next look. Another
  account's music, an admin's included, can never be controlled from it.
- The phone hears the command over its live connection to the Quark, so the Quark app has to be open and playing.
  A phone of the same account playing a different song ignores it.
- Nothing on the buttons moves, so reduced motion changes nothing here.

---

### JN-PH-085: Look through new photos in To-Do

**Preconditions:** JN-PH-001, logged in (JN-AUTH-002), with Quark on your phone set to back up its photos
(JN-PH-032), or a Google Photos export ready to import.

**Steps:**

1. Let the phone back up a few new photos, or import the Google Photos export.
2. In Photos, look at the top of **Albums**.
3. Open **To-Do**, then open one photo's menu and remove it from the album.
4. Open the **To-Do** menu and choose **How long photos stay…**, then choose **2 weeks** and **Save**.
5. Upload a photo by hand from **Upload**.

**Expected result:**

- After step 2 **To-Do** sits right under **Favorites** with an inbox glyph and the number of photos waiting in it.
  It holds the photos that arrived on their own, and only yours: another person's backed-up photos never show in
  your To-Do.
- In step 3 the photo leaves To-Do and stays in All photos and in Files.
- The **To-Do** menu has no **Rename**, **Delete** or **Convert to album**. Step 4 offers 1 week, 2 weeks, 1 month,
  2 months, 3 months and **Until I remove them**, with 1 month chosen at first.
- A photo leaves To-Do on its own once it has been there longer than that. Nothing is deleted: it stays in All
  photos and in Files.
- The photo uploaded by hand in step 5 does not appear in To-Do.

**Notes:**

- Quark makes To-Do the first time photos arrive on their own; until then there is none. A photo that was already on
  the Quark before To-Do existed never lands in it.
- If you already have an album called To-Do, yours keeps its name and the new one is called **To-Do (2)**.
- **Edit rules** on To-Do shows the same choice under **Arrived on their own**, and any collection can use that rule
  (JN-PH-048).

---

### JN-PH-086: See a calendar reminder on a photo frame

**Preconditions:** A screen showing `/frame` and signed in (JN-PH-026), in any mode: photos, the clock, Calendar
(JN-PH-083) or Now playing (JN-PH-084). An event of yours today with **Remind me** set to **15 min** (JN-CA-007).

**Steps:**

1. Wait until 15 minutes before the event.
2. Touch the reminder at the bottom of the screen.
3. Set another reminder, tap the picture, then **Turn off reminders**.

**Expected result:**

- After step 1, within a minute, a band across the bottom of the screen says "Dentist · in 15 minutes" in large
  type, readable from across the room, and counts down each minute. An event more than an hour away says when it
  starts instead, "Ada's recital · today at 6:30 PM", and an all-day event says "today" or "tomorrow". With several
  due, each has its own line. A clock showing in the corner moves to the top out of the band's way.
- It makes no sound, and stays until the event starts, then goes by itself. An all-day event's reminder stays until
  the day ends.
- After step 2 that reminder goes, for that occurrence only; the next time a repeating event comes round, its
  reminder shows again. Touching the band does not open the menu.
- After step 3 no reminder shows on this screen and the menu reads **Turn on reminders**, which brings them back.
  The choice belongs to the screen, so on a shared frame it holds for everyone.
- Only the reminders of events that are for you show (JN-CA-007), never a housemate's, even on a shared frame
  (JN-PH-082) and even when you asked to be reminded of everyone's events: when someone else is chosen, theirs show
  instead of yours. An event you entered for someone else reminds them, not you.
- At night the band stays, as dim as the night clock, so it does not light up the room.

**Notes:**

- The screen asks the Quark for the coming week of your events every 15 minutes and whenever it changes mode, so a
  reminder set from a phone shows within 15 minutes. It uses the access a screen already has to your events and
  works out what is due itself, by the same rule as the bell (JN-NT-008).
- The calendar part of the page, `agenda.js`, loads only once one of your events has a reminder.
- Under reduced motion the band appears without sliding up.

---

### JN-PH-087: Correct a photo's lens automatically from its lens profile

**Preconditions:** JN-PH-001, with a JPEG photo whose EXIF records a camera, lens, and focal length present in the
offline lensfun lens database (such as a Canon, Nikon, Sony, Fujifilm, or iPhone lens), plus a second photo without
matching lens EXIF.

**Steps:**

1. Open the photo with matching lens EXIF, tap **Edit** and pick the **Straighten** tab.
2. Open the **Lens** tool.
3. Toggle **Automatic lens correction** off, adjust **Distortion** or **Dark corners** if desired, then toggle
   **Automatic lens correction** back on.
4. Choose **Save**, or **Save as copy**.
5. Repeat step 1–2 on the photo without matching lens EXIF.

**Expected result:**

- On the photo with a matching profile, **Automatic lens correction** starts on, names the matched lens beneath the
  switch, and hides the manual sliders. The preview immediately reflects the profile's distortion and vignetting
  correction.
- Turning **Automatic lens correction** off restores the uncorrected lens in the preview and reveals the manual
  **Distortion** and **Dark corners** sliders; turning it back on clears the manual sliders and reapplies the profile.
- **Save** and **Save as copy** render the exact same automatic lens correction as the preview.
- On the photo with no matching profile, no **Automatic lens correction** switch appears and only the manual
  **Distortion** and **Dark corners** sliders are shown.

**Notes:**

- Profiles are looked up offline on the Quark from the external lensfun XML database shipped beside the binary
  (CC-BY-SA 3.0, credited under Settings › About). No request leaves the household.

---

### JN-PH-090: Turn on the household's shared library and see everyone's photos in it

**Preconditions:** Logged in as an admin (JN-AUTH-002), with a second account that is not an admin.

**Steps:**

1. Open Settings > General, find **Shared library**, and turn on **Turn on**.
2. Open Photos and choose **Shared library** in the library sidebar (on a phone, from the library picker in the bar).
3. As the second account, add a photo to it (JN-PH-091), then look at the first account's **Shared library** and
   **All photos** again.
4. Back in Settings, open **Choose who** and pick a smaller set of people.
5. Turn the switch off.

**Expected result:**

- The section shows for an admin only. It says "Everyone on this Quark can add photos to one family library and see
  everything in it. Each person's other photos stay private." **Choose who** appears once the library is on and reads
  **Everyone on this Quark** at first.
- **Shared library** sits right under **All photos**. It is not there at all while the library is off, or for an
  account that is not in it.
- The view lists every photo in the library, whoever added it, and nothing else. It is the same grid as All photos:
  sort, filters, search, selection, the scrubber and the photo menu all work inside it. Empty, it says how to add
  photos.
- **All photos** still shows everything the account can see. There, and in albums and **Recently added**, a photo in
  the shared library carries a small two-people mark, which a screen reader reads as "In the shared library". The
  mark is left out inside the **Shared library** view, where every photo would have it.
- After step 4, an account that was not picked loses the view and the photos in it. An admin can read every folder, so
  an admin keeps the view either way.
- After step 5 the view, the marks and the actions are gone. The photos stay where they are, and are still in **All
  photos** for the people they were shared with.

**Notes:**

- The library is on the Quark's built-in storage, in Files at `groups/<name>/Shared library`.
- Favorites and albums stay each account's own, for shared photos too.
- Anyone in the library can delete a photo from it. It goes to the trash, where everyone in the library sees it and
  can restore it.
- Uploading while the view shows puts the photos where an upload from All photos goes, not in the shared library.
- The view is not in the URL, like **Recently added**.

### JN-PH-091: Add photos to the shared library, and take them out

**Preconditions:** JN-PH-090, with photos of the account's own.

**Steps:**

1. In All photos, select a few photos and choose **Add to shared library**.
2. Open another photo, open **More options**, and choose **Add to shared library**. The menu on a photo in the grid
   has the same entry.
3. Open **Shared library**, select a photo, and choose **Remove from shared library**.
4. Select photos that include one you may only view, and choose **Add to shared library**.

**Expected result:**

- Steps 1 and 2 move the photos into the library, filed by the year and month they were taken, and a message says how
  many: "Added 3 photos to the shared library". The viewer closes, since the photo is now somewhere else. Favorites,
  albums, captions and edits come along, and so does a Live Photo's video or the RAW beside a JPEG.
- Step 3 moves the photo to the account's own `Photos/<year>/<month>`, and everyone else stops seeing it there.
- Step 4 moves what it can. The message says how many stayed and why: "Couldn't add 1 of 4 photos to the shared
  library. You can only move photos you have permission to change." The ones that stayed are still selected.
- A selection with photos on both sides offers both actions, each for the photos it applies to.

**Notes:**

- There is one copy of each photo: adding it moves the file. A name already taken gets a number.
- Removing does not remember where a photo came from, or who added it: it goes to whoever removes it.

### JN-PH-092: Back up this phone to the shared library

**Preconditions:** Running on iOS or Android, with phone backup on (JN-ST-040) and the account in the shared library
(JN-PH-090).

**Steps:**

1. Open Settings > General > **Phone backup**.
2. Turn on **Add new photos from this phone to the shared library**.
3. Take a photo and open Quark.
4. Turn the switch off, take another photo, and open Quark again.

**Expected result:**

- The switch is off until someone turns it on, on each phone, and shows only while the account has a shared library.
- The photo of step 3 lands in the library, in `Phone backup/<phone name>/<year>/<month>`, and everyone in it sees
  it. It goes to built-in storage, whatever **Storage device** says, and does so with that drive unplugged.
- The photo of step 4 lands in the account's home, as in JN-PH-032. No photo goes to the shared library while the
  switch is off.
- Photos backed up before either change stay where they are.
- When the Quark cannot be reached to ask about the library, nothing is uploaded and the next run tries again. When it
  says the library is off, new photos go to the account's home.

**Notes:**

- An upload cut off before the switch was flipped starts again in the other place; it is never finished in the first.
- A photo the Quark already holds anywhere the account can read is not uploaded again, so turning the switch on does
  not copy older photos into the library. Add those by hand (JN-PH-091).
- **Free up space on this phone** (JN-PH-040) and the pending list (JN-PH-070) treat both places alike.

---

### JN-PH-093: Edit a video clip (rotate, flip, crop and color)

**Preconditions:** A video clip exists on the Quark in a folder the account can write to.

**Steps:**

1. Open the video in the video viewer and open the **More options** menu.
2. Choose **Edit video**.
3. Under **Rotate**, turn the clip left or right by quarter turns, or flip it sideways or upside down.
4. Switch to **Crop**, pick an aspect preset (**Free**, **Original**, **Square (1:1)**, **4:3**, **3:2**, **16:9**,
   or **9:16**), or drag the corners on the video to frame it.
5. Switch to **Color** and adjust **Brightness**, **Contrast**, **Color**, and **Warmth**.
6. Tap **Show original** to compare against the unedited clip, then tap **Save** or **Save as copy**.
7. To undo saved edits later, open **More options** → **Revert to original** and confirm.

**Expected result:**

- **Save** queues a background job showing progress and a **Cancel** chip in the top bar.
  - On MP4, MOV, M4V, 3GP, and 3G2 clips, quarter-turn rotation is written losslessly into the video track's display
    matrix without re-encoding, so every player shows the turned clip, and the untouched original is preserved in
    `.quark-originals`.
  - Crop, flip, and color adjustments (and rotation for containers like MKV or WebM) are saved as playback
    instructions beside the clip and applied live inside Quark in both inline and full-screen playback.
- **Save as copy** writes `<name> (edited).<ext>` (numbered if taken) with the edits applied and leaves the original
  clip byte-for-byte untouched.
- Canceling with unsaved changes asks **Discard your changes?**.
- **Revert to original** restores the kept original bytes (identical SHA-256) and clears saved playback instructions.

---

### JN-PH-094: Share a photo album with another household account

**Preconditions:** Signed in (JN-AUTH-002), with an ordinary photo album you own (JN-PH-010) and at least one other
active account on the Quark.

**Steps:**

1. Open the album's menu in the sidebar (or tap **Share album** in the top bar while viewing the album) and select
   **Share…**.
2. Pick a person in the household from the **Person** dropdown.
3. Leave **Can view** selected (the default) or explicitly choose **Can add photos**, then tap **Share**.
4. Sign in as that household account and open `/photos`.
5. Open the album under **Shared with me** in the sidebar.
6. As the album owner, open **Share…** again and tap **Stop sharing** beside that person.

**Expected result:**

- The share dialog states plainly that people you share the album with will see every photo in it.
- The album appears under **Shared with me** in the recipient's sidebar, labeled **Shared by \<owner\>**, and displays
  a **Shared by \<owner\>** banner above its grid showing **View only** or **Can add photos**.
- The recipient can browse, view thumbnails, open full-size photos, view read-only metadata, and download photos in
  the shared album, even when those photos live in folders the recipient cannot otherwise open. Sibling photos and
  enclosing folders stay hidden in Files and Photos, and photos the owner keeps in their Private collection stay
  hidden.
- A **Can view** recipient cannot add, remove, reorder, rename, move, share, or delete the album. A **Can add photos**
  recipient can add photos they can read and remove photos from the album, while album settings, renaming, sharing,
  and deletion stay with the owner.
- Favorites, To-Do, and rule-based collections cannot be shared. Admins do not see another account's albums unless
  explicitly shared with them (#3437).
- Tapping **Stop sharing**, removing a photo from the album, deleting the album, or deleting either account
  immediately revokes access. Photo files on disk are never copied, moved, or modified.

---

### JN-PH-095: Check whether each phone's photos are safe on your Quark

**Preconditions:** Signed in (JN-AUTH-002), with at least one phone backing up photos to the Quark (JN-ST-040) or
uploading photos from a device.

**Steps:**

1. On a phone with automatic photo backup turned on, open **Photos** and open **Photo backup** (`/photos/backup`) or
   **Phone backup** (`/photos/phone-backup`).
2. Take a new photo without backing it up yet and refresh **Photo backup**.
3. Tap the **"1 not yet"** chip on this phone's card.
4. Let backup finish (or tap **Back up now**) and return to **Photo backup**.
5. Open **Photo backup** from a browser or second device signed into the same account.
6. Unplug a USB drive that holds backed-up photos from that phone and refresh.

**Expected result:**

- Step 1 checks the phone's recorded content hashes in batches against the Quark (verifying disk presence, file size,
  and modification time, and honoring pre-edit hashes whose kept original still exists in `.quark-originals/`) and
  publishes the phone's reconciled counts to the Quark.
- When full photo access is granted and every item is confirmed safe on the Quark, the card says in plain words:
  **"All 4,212 photos on this phone are safe"** (using the phone's actual count).
- Step 2 updates the card to **"1 not yet on your Quark"** with a tappable **"1 not yet"** chip. Step 3 opens the
  pending thumbnails list (`/photos/phone-backup/pending`).
- Step 5 lists each of the account's phones by its chosen name with its last verified status, a **"Checked …"**
  timestamp, and a warning if photos copied from that phone were deleted on the Quark after its last check-in.
- Step 6 keeps the unplugged drive's hash rows intact, reports them as unavailable rather than deleted, and shows
  **"Waiting for \<drive\> to be plugged in"** instead of falsely marking photos deleted on the Quark.
- Under limited photo access, while offline, or while the Quark's library hash index pass is still running, the
  screen states the exact boundary and never claims completeness it cannot prove.

---

### JN-PH-096: Develop a camera RAW photo

**Preconditions:** Signed in (JN-AUTH-002), with at least one camera RAW photo (`.dng`, `.cr2`, `.cr3`, `.nef`,
`.arw`, `.raf`, `.orf`, `.rw2`, `.pef`, etc.) in the photo library.

**Steps:**

1. Open a camera RAW photo in the full-screen photo viewer, and tap **Edit**. The editor opens on the **Develop** tab.
2. Tap **Auto**, or move the **Brightness**, **Warmth**, and **Bring back bright areas** sliders and watch the
   preview update.
3. Toggle **Show original** to compare the developed look against the camera's as-shot photo.
4. Tap **Save** to keep the small non-destructive recipe beside the RAW photo, then reopen **Edit** to confirm
   the sliders reload where they were left.
5. Tap **Save as copy** to export a full-size JPEG copy beside the RAW photo.

**Expected result:**

- The **Develop** tab appears only for camera RAW photos (never for JPEGs, PNGs, or videos).
- The editor presents plain controls (**Brightness**, **Warmth**, **Bring back bright areas**, one-tap **Auto**,
  **Reset**, undo/redo, and **Show original**) and states plainly that the original RAW photo is never changed.
- When `dcraw_emu` (LibRaw) or `dcraw` is available on the Quark, previews and full-size exports stream 16-bit
  linear sensor data under `MaxDecodePixels` / `MaxDecodeBytes` and one-at-a-time serialization; otherwise the
  Quark falls back cleanly to the embedded RAW preview with the same linear development math.
- **Save** stores only `.quark-originals/<name>.json` beside the RAW photo (which moves with the photo and is swept
  on trash purge) without modifying or duplicating the RAW file.
- **Save as copy** streams a full-size `<name> (edited).jpg` copy into the folder, leaving the original RAW file
  byte-for-byte untouched.

---

### JN-PH-097: Collect photos from guests with an upload link

**Preconditions:** Signed in (JN-AUTH-002), with an ordinary photo album you own (JN-PH-010).

**Steps:**

1. Open the album's menu in the sidebar (or tap **Guest upload link** in the top bar while viewing the album) and
   select **Guest upload link…**.
2. Leave the default album folder (`users/<you>/Photos/Guest uploads/<album>`), expiry (**7 days**), and photo limit
   (**200 photos**) or adjust them, then tap **Create upload link**.
3. Copy the `/u/<token>` link and open it in a browser without signing in to Quark.
4. Enter an optional name (for example, `Aunt Linda`), choose one or more photos or videos, and tap **Add photos**.
5. Return to the album in Quark as the owner and reopen **Guest upload link…**.
6. Tap **Extend** (or **Renew** after expiry) to change the expiry, or tap **Remove** and confirm to revoke the link.

**Expected result:**

- The guest page reads **"Add photos to \<album\>"** with no account or sign-in prompt and never lists, previews, or
  exposes any existing photos, other guests' uploads, or owner folder paths.
- Only photos and videos (verified by both file extension and file header bytes) are accepted; non-media or spoofed
  files are refused with **415** and leave nothing on disk.
- Uploads stream straight to the owner's chosen album folder without buffering in memory, never overwrite an existing
  file (renaming collisions to `name_(1).ext`), and enforce per-file, per-request, per-link count/size, and rate
  limits.
- When the drive is nearly full, the guest is told the Quark is out of room (**507**) and nothing is left behind. The
  internal drive always keeps 64 MB free.
- Each uploaded photo appears in the album attributed **"Added by a guest"** (with the guest's typed name when given),
  and the owner sees total upload counts and per-guest breakdowns in **Guest upload link…**.
- Expired links answer **410 Gone** with a plain-language page and refuse uploads; revoked links answer **404**
  immediately while keeping every photo already uploaded in the album and folder.
- Favorites, To-Do, rule-based collections, and shared-with-me albums refuse guest upload links (**403**), and
  non-members (including admins) receive **404**.

---

### JN-PH-098: Review per-library backup status, see why items are not yet safe, and retry

**Preconditions:** Signed in (JN-AUTH-002), with automatic phone backup configured on a phone that uses multiple
libraries or shares a household library (JN-PH-092) or shared album (JN-PH-094).

**Steps:**

1. Open **Photo backup** (`/photos/backup`) on a phone with photos across its personal library, household shared
   library, or a shared album.
2. Edit a backed-up photo on the Quark (in-place replace edit), then revert it, and check **Photo backup**.
3. Trash a backed-up photo on the Quark, check **Photo backup**, then restore the photo from Trash and check again.
4. On the phone, take a new photo while away from Wi-Fi (with Wi-Fi only enabled) and edit another previously
   backed-up photo on the phone.
5. Open **Photo backup**, tap a library or shared album card under **Libraries**, inspect the **Not yet on your Quark**
   list, and tap **Retry** on an item (or **Retry all**).
6. Refresh **Photo backup** on a large library (50,000–100,000 photos) when the library hash epoch has not changed,
   and again after a change triggers a batched hash check.

**Expected result:**

- Step 1 lists each library and shared album under **Libraries** (personal library, household shared library when
  enabled, and each shared album) with its own plain-English status and count, strictly scoped to photos the
  signed-in account can read.
- Step 2 keeps the phone's original content hash recognized via `original_content_hash` while `.quark-originals/`
  exists and restores direct matching on revert, so editing on the Quark never falsely flags **"Deleted on your
  Quark"**.
- Step 3 drops trashed hashes and upload provenance synchronously on delete (immediately showing **"Deleted on your
  Quark"** and incrementing remote `deletedSinceReport`) and re-indexes restored photos immediately on restore.
  Moving or merging exact duplicates on the Quark preserves backup status without a full rescan.
- Step 4 recomputes counts locally without a full rescan, listing each pending item with a plain reason such as
  **"Waiting for Wi-Fi"** or **"File changed since upload"**.
- Step 5 filters the not-yet list to the selected library or shared album, and tapping **Retry** retries that item and
  updates its status in place.
- Step 6 skips re-sending hashes when `hashEpoch` is unchanged within 24 hours; when a batched check runs, requests
  stay bounded to 1,000 hashes each and the screen displays a plain progress message (such as **"Checking 12,000 of
  100,000 photos…"**) with a determinate bar instead of an indeterminate spinner.

---

### JN-PH-099: Comment on and react to a photo in a shared album

**Preconditions:** Signed in (JN-AUTH-002), with a photo album shared between at least two accounts (JN-PH-094): you
own it, or it is shared with you as **Can view** or **Can add photos**.

**Steps:**

1. Open the shared album and open a photo's menu (its menu button, a right-click or a long press), then choose
   **Comments**.
2. Tap one of the four reactions: **Love**, **Like**, **Smile** or **Wow**. Tap another to change it, or the same one
   again to take it back.
3. Type a short comment (up to 500 characters) in **Write a comment** and tap **Send**.
4. Tap **Edit** on your own comment, change the text and tap **Save** (or **Cancel**).
5. Tap **Delete** on your own comment, or on anyone's comment in an album you own, and confirm.
6. As another member, look at the bell in the top bar, open the notification, and open the photo's comments.
7. As the owner, stop sharing the album with a member (JN-PH-094), or delete an account (JN-USR-013).

**Expected result:**

- Comments and reactions belong to the photo within that album: the same photo in another album, or in the library,
  shows none, and an album that is not shared offers no **Comments** entry.
- Everyone who can see the album can read, comment and react, view-only members included: **Can view** limits
  changing which photos the album holds, not talking under them. Each person has one reaction per photo.
- Only the author sees **Edit** on a comment, and an edited comment says **edited**. The author sees **Delete** on
  their own, and the album's owner sees it on every comment; the Quark refuses anyone else with **403**.
- Other members with the photo's comments open see a new comment or reaction arrive without refreshing, and a badge
  on the photo in the album counts its comments, with a dot when some are new to you.
- Step 6 shows **New comments on photos** with only a count and the album's name ("3 new comments in Summer 2026"),
  never what was written or by whom; tapping it opens the album, and looking at a photo's comments clears them from
  the count. Your own comments never notify you, and comments written before the album was shared with you are not
  new. **Settings → General** turns the type off, and quiet hours hold it back.
- An account outside the album, an admin included, gets **404** from every comment route and receives no events or
  notifications about it. A photo the owner marks **Private** takes its comments out of members' reach too.
- Step 7: a member the album is no longer shared with loses the album and its comments at once, while what they wrote
  stays under their name for the people still in it. Deleting an account removes the comments and reactions it made.
- Taking a photo out of the album, or deleting the album or the photo, removes its comments. Comment text is stored
  on the Quark as written and never appears in logs, events or notifications.

---

### JN-PH-100: Hear from the phone when a week goes by without a backup

**Preconditions:** Running on iOS or Android, logged in (JN-AUTH-002), with **Back up this phone** on (JN-PH-032).

**Steps:**

1. Turn on **Back up this phone** on a phone that has not been asked about notifications, and allow them.
2. Let a backup finish, then keep the phone from finishing another for 7 days: close Quark and keep the phone out of
   the Quark's reach.
3. Tap the notification.
4. Open **Settings → Notifications** and turn off **Backup reminders** under **This phone**.

**Expected result:**

- Step 1 asks once for the phone's notification permission, the same one calendar and chat alerts use.
- In step 2 the phone shows **"Your photos haven't backed up in 7 days"** with "Open Quark on Wi-Fi to catch up."
  ("Open Quark to catch up." with **Wi-Fi only** off), at the first 10:00 AM after 7 full days. It needs neither Quark
  to be running nor the Quark to be in reach.
- With still no finished backup, another comes each week and says 14, 21 and then 28 days. Four wait at a time;
  opening Quark adds the weeks after them.
- Step 3 opens **Phone backup** (JN-PH-038), and opening Quark starts a backup.
- A backup that gets through the whole library, in the app or in the background, starts the 7 days over. Backing up
  some items with **Retry** does not.
- Step 4 cancels every reminder waiting. So do turning backup off and signing out.

**Notes:**

- The 7 days count from the last finished backup or from when backup was turned on, whichever is later, like the
  warning in JN-PH-038.
- With notifications not allowed for Quark, none is scheduled, and **Settings → Notifications** shows how to allow
  them. Allowing them later schedules the reminder.
- The phone shows the reminder itself. No push service is involved.
- On Android it has its own **Phone backup reminders** entry in the phone's notification settings for Quark.

---

### JN-PH-101: Be offered phone backup after signing in

**Preconditions:** The app runs on an iPhone, iPad or Android phone. The account holds the Photos app, and phone backup
has never been on for it on this phone.

**Steps:**

1. Sign in with a username and password, connect with a QR code, or finish setting up a new Quark as its owner.
2. On **Back up your phone's photos?**, tap **Not now**.
3. Sign out and sign in again as the same account.
4. Navigate to `/photos` and look at the card at the top.
5. Tap **Turn on photo backup** on the card and answer the questions.
6. Turn backup off in Settings, go back to `/photos`, and tap the card's dismiss button. Close and open the app.

**Expected result:**

- Step 1 opens the offer once the Quark has said which apps the account holds. It is the step an invitation shows
  (JN-USR-026), with **Turn on photo backup** and **Not now**. Turning it on asks what Settings asks (JN-ST-040), shows
  how the backup is going, and **Go to Photos** opens Photos.
- Step 2 goes on to where signing in was headed. Backup stays off.
- Step 3 does not offer it again: the offer is made once for each account on each phone, however it was answered.
- Step 4 shows a card, "Back up this phone's photos?", while backup is off.
- Step 5 turns backup on and the card goes away. When the phone does not allow Quark to see its photos, backup stays off
  and the card says so.
- Step 6 brings the card back while backup is off, and dismissing it puts it away for good for this account on this
  phone.

**Notes:**

- Backup is never turned on without a tap on **Turn on photo backup**.
- Nothing is offered in a browser or on a computer, in Demo mode, or to an account without the Photos app. Opening Quark
  while already signed in shows only the card, never the page.
- The card is hidden while photos are selected or the search bar is open.

---

### JN-PH-102: Drag photos onto an album

**Preconditions:** JN-PH-001 on a computer, with a user album named `Summer`. Demo mode is off.

**Steps:**

1. Drag a photo from the grid and let go of it over `Summer` in the library sidebar.
2. Choose **Undo** in the message.
3. Select three photos (JN-PH-027), drag one of them onto `Summer`, and let go.
4. Drag a photo onto **New album**, which leads the list while a photo is carried. Type `Garden` and press Enter.

**Expected result:**

- The photo lifts as soon as the mouse moves, without being selected first, and fades where it was.
- While it is carried, the albums that can take it are tinted and everything else in the list fades: Favorites, To-Do,
  collections, albums shared as view only, and the album showing.
- After step 1 the photo shrinks into the album, its count goes up by one, and a message says so with **Undo**.
- After step 2 the photo is out of the album again. Only what that drop added comes out.
- In step 3 the three photos travel as a stack with a **3** on it, all three go in, and the selection ends.
- After step 4 there is an album named `Garden` with the photo in it, and no dialog was shown. Its row holds the name
  **New album**, selected, until something else is typed; Escape or clicking away keeps it. A name already taken or
  with a slash is refused as in JN-PH-010. **Undo** takes the album away again.
- Pausing over a folded album opens it onto the ones inside. Nearing the top or bottom of the list scrolls it.
- With the sidebar hidden, or in a window too narrow for one, the library slides in over the grid when the drag starts
  and leaves shortly after it ends.
- Letting go anywhere else, or pressing Escape, floats the photos back and changes nothing.
- With reduced motion on, the same things happen without the movement.

**Notes:**

- A mouse carries; a finger does not. On a phone or tablet, hold and drag still selects (JN-PH-028), and **Add to
  album** is in the menus.
- In an album sorted by **Custom**, dragging inside the grid still rearranges it.
- A photo only on this device cannot be carried.
