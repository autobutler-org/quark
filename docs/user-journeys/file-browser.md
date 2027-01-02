# File Browser Journeys

Covers browsing, uploading, downloading, and managing files via the file browser at `/files`.

---

### JN-FB-001: Browse root file listing

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/files`.

**Expected result:**

- A list (or grid) of files and folders at the root of the quark's storage is shown.
- Empty state widget is displayed if no files exist yet.
- Storage usage footer is visible.

---

### JN-FB-002: Navigate into a folder

**Preconditions:** At least one folder exists in Files (JN-FB-001 passes).

**Steps:**

1. Navigate to `/files`.
2. Tap a folder in the listing.

**Expected result:**

- File listing updates to show the contents of that folder.
- URL updates to `/files/<folder-name>`.
- Breadcrumb updates to reflect the current path.

---

### JN-FB-003: Navigate up via breadcrumb

**Preconditions:** User is inside a subfolder (JN-FB-002 complete).

**Steps:**

1. Tap a parent segment in the breadcrumb.

**Expected result:**

- File listing updates to show the parent folder's contents.
- URL updates to match the parent path.

---

### JN-FB-004: Toggle between list view and grid view

**Preconditions:** User is at `/files`.

**Steps:**

1. Tap the grid/list toggle button in the top bar.

**Expected result:**

- View switches from list to grid (or vice versa).
- File names and icons remain correct in the new layout.

---

### JN-FB-005: Toggle unified vs. per-device view

**Preconditions:** Multiple storage devices are connected.

**Steps:**

1. Navigate to `/files`.
2. Tap the unified/device-grouped toggle.

**Expected result:**

- In unified mode: files from all devices are shown interleaved without section headers.
- In device-grouped mode: files are grouped under per-device section headers.

---

### JN-FB-006: Upload a file via file picker

**Preconditions:** User is logged in. A file is available on the client device.

**Steps:**

1. Navigate to `/files` (or any subfolder).
2. Tap the **upload** FAB or button.
3. Select a file from the system file picker.

**Expected result:**

- Upload progress indicator is shown.
- On completion, the file appears in the current directory listing.
- With more than one enabled storage device, the upload goes to the default storage device (JN-SD-011) without
  asking. With no default storage device connected, or with it not enabled, an **Upload to device** sheet asks
  where the upload goes and says why it opened. It starts on the device chosen last time when that is still
  offered, and dismissing it uploads nothing. A view filtered to one device uploads to that device without asking.
- With more than one storage device listed, the upload control also uploads to a device the user picks: the **▾**
  beside the **Upload** chip on a wide screen, or a long press on it, or on an upload row of the **Create** sheet, on
  a phone. Where **Upload** opens a source menu, the **▾** opens the same menu, and the source picked there opens the
  **Upload to device** sheet after its picker. With one device there is no **▾** and no long press.
- A drive that is connected but not enabled is listed in that sheet as unavailable, with a note to mount it
  under Settings > Storage, and cannot be chosen. One such drive beside a single enabled device is enough for the
  sheet to open.
- If the storage devices cannot be listed, nothing is uploaded and a message says so.
- You can add more files while an upload is running. The **Upload** chip shows the combined count
  (`completed/total`) and its menu still offers the sources (and **Choose device** with more than one device), above
  **Show progress** and **Cancel upload**. On a phone the upload rows of the **Create** sheet stay enabled, and on
  the web a drop on the page adds too. Files picked or dropped mid-run join the running upload: they go to the
  folder and device open when they were picked, the count grows by what was added, and one message at the end
  counts every file. **Cancel upload** drops everything not yet started, files added mid-run included. Each pick
  keeps the 2,000-file cap, and "Do the same for the rest of this upload" on a name clash covers only the files
  picked with it: a later pick is asked again.

---

### JN-FB-007: Upload a file via drag-and-drop (desktop/web)

**Preconditions:** User is on a platform that supports drag-and-drop.

**Steps:**

1. Navigate to `/files`.
2. Drag a file from the OS file manager onto the file browser drop zone.

**Expected result:**

- Drop zone highlights when file is hovered over it, while an upload is running too: the drop joins it (JN-FB-006).
- File uploads on drop. A drop always takes the plain destination: there is no second action to choose a device.
- With more than one enabled storage device, the upload goes to the default storage device (JN-SD-011) without
  asking. With no default storage device connected, or with it not enabled, an **Upload to device** sheet asks
  where the upload goes and says why it opened. It starts on the device chosen last time when that is still
  offered, and dismissing it uploads nothing. A view filtered to one device uploads to that device without asking.
- A drive that is connected but not enabled is listed in that sheet as unavailable, with a note to mount it
  under Settings > Storage, and cannot be chosen. One such drive beside a single enabled device is enough for the
  sheet to open.
- If the storage devices cannot be listed, nothing is uploaded and a message says so.
- File appears in the listing after upload completes.
- Dropping a folder walks its nested subfolders and preserves their structure; see JN-FB-068 for large-folder
  confirmation and skip reporting.

---

### JN-FB-008: Download a file

**Preconditions:** At least one file exists in Files.

**Steps:**

1. Navigate to `/files`.
2. Open the file's menu: its three-dot button, a long press, or a right-click, which opens it at the pointer.
3. Select **Download**. On a Quark document, spreadsheet or presentation the entry names its format, such as
   **Download as Word**, with **Other formats…** under it.

**Expected result:**

- File download begins.
- File is saved to the client device's downloads location.
- A Quark document saves as Word, a spreadsheet as Excel and a presentation as PowerPoint, with no question first, since
  nothing but Quark opens the files it stores. The message reads **Saved as Word**, with **Change** beside it. Change
  offers the other formats (a document: Word, PDF, Plain text, Markdown, Web page, "Quark file, to open in another
  Quark"; a spreadsheet: Excel, CSV, Quark file), saves again in the one picked, and is remembered on this device for
  that kind of file. A spreadsheet's CSV holds its first tab (JN-SH-009).
- **Other formats…** opens the same list before saving, with the remembered format checked. The one tapped is saved
  and remembered, so the menu's entry then reads, say, **Download as Plain text**. Closing the list saves nothing.
- If one of those cannot be saved, the message says why and still offers **Change**.
- Every other file, a folder, and a selection download exactly as stored, from a plain **Download** with no
  **Other formats…**.

---

### JN-FB-009: Create a new folder

**Preconditions:** User is logged in, at any path in `/files`.

**Steps:**

1. Tap the **New folder** button or FAB action.
2. Enter a folder name in the dialog.
3. Confirm.

**Expected result:**

- New folder appears in the current directory listing.
- Folder is navigable (JN-FB-002).
- The folder is created on the device an upload would go to (JN-FB-006): the default storage device without
  asking, or the **Upload to device** sheet when there is no enabled default. With more than one storage device
  listed, the **▾** beside **New folder**, or a long press on it on a phone, opens that sheet first.

---

### JN-FB-010: Rename a file or folder

**Preconditions:** At least one file or folder exists in Files.

**Steps:**

1. Open the context menu on a file or folder.
2. Select **Rename**.
3. Enter a new name.
4. Confirm.

**Expected result:**

- Item appears in the listing with the new name.
- Old name no longer appears.

---

### JN-FB-011: Move a file or folder

**Preconditions:** At least two folders exist in Files.

**Steps:**

1. Open the context menu on a file or folder.
2. Select **Move**.
3. Choose a destination folder in the picker.
4. With more than one mounted storage device, optionally choose a **Destination device**; the picker starts on
   the device the item is on. The folder list shows that device's folders, and goes to its top level when it
   has no folder at the path being browsed.
5. Confirm.

**Expected result:**

- Item disappears from the source directory listing.
- Item appears in the destination directory, on the chosen device.
- The same folder on another device is a move; the same folder on the same device changes nothing.

---

### JN-FB-012: Delete a single file

**Preconditions:** At least one file exists in Files.

**Steps:**

1. Open the context menu on a file.
2. Select **Delete**.
3. Confirm the **Move to Trash?** prompt.

**Expected result:**

- The prompt says the file moves to Trash and can be restored for 30 days — it never calls the delete
  permanent, because it is not (#2049).
- File no longer appears in the listing.
- File appears in the trash, where it can be restored (JN-TR-001, JN-TR-003).

---

### JN-FB-013: Batch delete multiple files

**Preconditions:** Multiple files exist in Files.

**Steps:**

1. Navigate to `/files`.
2. Enter multi-select mode with the **Select files** button in the toolbar.
3. Select two or more files.
4. Tap **Delete selected**.
5. Confirm the deletion prompt.

**Expected result:**

- All selected files are removed from the listing and moved to the trash (JN-TR-001).
- Unselected files remain.
- App exits selection mode after deletion.

---

### JN-FB-048: Move a multi-selection into a folder or onto a device

**Preconditions:** Several files and folders exist in Files, on more than one mounted storage device (JN-FB-011,
JN-FB-013).

**Steps:**

1. Enter multi-select with **Select files** and select two or more items.
2. Tap **Move selected**.
3. Choose a destination folder. With more than one mounted device, optionally choose a **Destination device**.
   The top of a device is a destination too.
4. Confirm **Move**.
5. Repeat, and instead of confirming choose **New folder**, name it, and confirm that name.
6. Repeat once more and choose **Cancel**.

**Expected result:**

- Each selected item lands in the folder on screen, on the chosen device, under its own name. Nothing is renamed.
  The top of a device receives the items directly.
- **New folder** creates that folder in the folder on screen and moves the selection into it. One confirm. A name
  that is taken, or a create that fails, moves nothing.
- **Cancel** moves nothing and leaves the selection as it was.
- An item **Move/Rename** would not offer stays put, and the message names it: inside an archive, and the
  `users` or `groups` folder, a home folder, or a group's own folder unless the viewer is an admin (JN-FB-037).
- A folder is not moved into itself or one of its subfolders on the same device. The same path on another device
  is a move.
- A file whose name is already in the destination replaces that file. A folder whose name is taken is refused.
- When some moves fail, the ones that succeeded stay moved and the message says how many failed. Selection mode
  ends only when every selected item moved. Unselected items stay.
- The single-item **Move/Rename** dialog is unchanged, name field included (JN-FB-011).

---

### JN-FB-014: Search for a file by name

**Preconditions:** At least one file exists in Files.

**Steps:**

1. Navigate to `/files`.
2. Tap the search icon.
3. Enter a partial or full filename.

**Expected result:**

- Results update in real time (or on submit) to show matching files.
- Non-matching files are hidden.
- Clearing the search restores the full listing.

---

### JN-FB-015: Open an image file in the image viewer

**Preconditions:** An image file (jpg, png, etc.) exists in Files.

**Steps:**

1. Navigate to the folder containing the image.
2. Tap the image file.
3. Press the previous and next arrows, or the left and right arrow keys. On a phone, swipe left or right.
4. On a phone, tap **Info**.

**Expected result:**

- Image viewer opens (`ImageViewerPage`) at `/view/<path>`.
- The opened photo is on screen before the folder listing returns. If that listing fails, the viewer stays on
  the one photo.
- The arrows then step through that folder's images by file name. They do not follow a custom column sort
  (JN-FB-044).
- Image is displayed correctly.
- On a phone (narrower than 600) the image fills the screen on black with no details sheet (#4235). The top bar
  holds close, the file name with "3 of 12 · Nov 10" under it, and More. Share, Favorite, Edit, Info and
  Delete sit in a row under the image. **Edit** opens the photo editor, its tools as tabs (Adjust, Straighten,
  Retouch, Markup, and Develop for a camera RAW photo), and **Info** opens the details sheet: the file name, size
  and date, even for an image with no metadata. More options lists what is left under Save, Organize, Edit and
  View headings.
- On a phone a tap on the image hides the bars, and another shows them; the image does not move. With a screen
  reader on, the bars stay (#5723).
- A swipe down takes the image with the finger, shrinking it a little while the bars and the backdrop fade. Let go
  early, or flicked back up, it springs home; let go further down, or flicked down, it closes the viewer, as the
  close button does. A swipe up opens the details sheet, as **Info** does. While the sheet is open, a swipe down on
  the image, or dragging the sheet down, closes the sheet and not the viewer. A mouse drag does none of this.
- A double-tap zooms in around the point tapped until the image fills the screen, at least 2x and at most 4x, and
  another zooms back out. A pinch goes up to 8x. A zoomed image pans only to its own edges, and neither pages nor
  closes; a pinch that ends just above 1x settles back.
- The next image shows as a swipe drags it in once it has been downloaded ahead; before that its page is black, with
  a loader once the swipe lands.
- With reduced motion on, the image still follows the finger, and everything else lands at once.
- User can navigate back to the file browser.

**Notes:** An archive preview (JN-FB-020) and the versions sheet (JN-FB-046) stay a single image.

---

### JN-FB-016: Open a video file in the video viewer

**Preconditions:** A video file exists in Files.

**Steps:**

1. Tap the video file in the file browser.
2. On a phone or tablet, swipe down on the picture.

**Expected result:**

- Video viewer opens (`VideoViewerPage`).
- Video is playable.
- The swipe takes the picture with the finger and closes the viewer, or springs home, as an image does (JN-FB-015),
  and the video stops, as with the back button. A drag that starts on the player's controls does not, nor does a mouse
  drag, nor any swipe while trimming or editing (#5729).
- In full screen the same swipe leaves full screen, and the video plays on in the viewer.
- **Small window** in the player's controls closes the viewer and keeps the video playing (JN-VID-007).

---

### JN-FB-017: Open and play an audio file

**Preconditions:** An audio file exists in Files.

**Steps:**

1. Tap the audio file in the file browser.

**Expected result:**

- Audio player opens (`AudioPlayerPage`).
- Playback controls are functional.
- Hovering a button shows its name, and a screen reader says it: **Back 10 seconds**, **Play** or **Pause**,
  **Forward 10 seconds**, **Mute** or **Unmute**, and the playback speed.

---

### JN-FB-018: Open a plaintext file in the plaintext editor

**Preconditions:** A `.txt` (or similar plaintext) file exists in Files.

**Steps:**

1. Tap the file in the file browser.

**Expected result:**

- Plaintext editor opens (`PlaintextEditorPage`) at the correct path.
- File contents are displayed and editable.

---

### JN-FB-019: Open a generic/unsupported file (native open)

**Preconditions:** A file of a type without a dedicated viewer (e.g. `.bin`, `.ods`, `.ppt`, or `.xls`) exists in Files.

**Steps:**

1. Tap the file.
2. Tap **Download**, or off web **Open with…**.

**Expected result:**

- The generic viewer opens at the file's `/view/<path>` URL, showing its name, type, and size (plus embedded document properties for supported office formats; see JN-FB-059).
- **Download** saves the file to the device. **Open with…** hands it to the OS native handler.
- If no handler is available, a clear error or fallback message is shown.

**Notes:** A `.pdf` has its own viewer (JN-FB-045), an `.epub` opens in the book reader (JN-BK-015), and Word/ODT/RTF, PowerPoint/ODP (`.pptx`, `.pptm`, `.ppsx`, `.odp`), workbooks (`.xlsx`, `.xlsm`, `.ods`, `.xls`), and Markdown files open in their read-only viewers (JN-FB-059).

---

### JN-FB-020: Browse inside an archive

**Preconditions:** A `.zip` or other supported archive file exists in Files.

**Steps:**

1. Navigate to the archive file in the file browser.
2. Tap the archive.

**Expected result:**

- File browser enters archive navigation mode.
- Contents of the archive are listed.
- User can navigate subfolders within the archive.

---

### JN-FB-021: Extract an archive

**Preconditions:** A supported archive file exists in Files.

**Steps:**

1. Open the context menu on the archive file.
2. Select **Extract**.

**Expected result:**

- Archive is extracted on the quark.
- Extracted contents appear in the current directory.

---

### JN-FB-022: View recent files

**Preconditions:** User has opened or uploaded files previously.

**Steps:**

1. Navigate to `/files` root.

**Expected result:**

- A "Recent files" section is visible above the main listing.
- Recently accessed files are shown with correct names.

---

### JN-FB-023: Filter files by storage device

**Preconditions:** Multiple storage devices are connected.

**Steps:**

1. Navigate to `/files`.
2. Open the device filter (header or filter UI).
3. Deselect one or more devices.

**Expected result:**

- Only files from the selected devices are shown.
- Re-selecting a device restores its files.

---

### JN-FB-024: Real-time file update via WebSocket

**Preconditions:** User has `/files` open. Another client or the quark uploads a file concurrently.

**Steps:**

1. Have a second client (or the quark itself) upload a new file.
2. As the owner of a folder, share it with the user, then stop sharing it.

**Expected result:**

- New file appears in the file listing without a manual refresh.
- The shared folder appears in the user's listing, then leaves it, without a manual refresh.
- If the user had the folder open when it stopped being shared, the page shows **Folder not found** with a way back
  to `/files`.

**Notes:** Uploads, deletes, moves and new folders each publish their own event. A sharing change, or a change to a
group the user is in, publishes `access_changed`.

When the connection to the Quark drops and comes back, the app sends itself a `resync`, since events published
while it was down are gone. The open listing refreshes at once, once, and takes any pending debounced refresh with
it, so what changed while the client was away shows without a manual refresh.

---

### JN-FB-025: Deep-link directly to a subfolder

**Preconditions:** A subfolder `photos/2024` exists in Files.

**Steps:**

1. Navigate directly to `/files/photos/2024`.

**Expected result:**

- File browser opens at `photos/2024`.
- Breadcrumb shows the correct path.

---

### JN-FB-026: Upload photos from the Camera Roll on iOS

**Preconditions:** User is on iOS (Safari, the installed PWA, or the native app). Photos or videos exist in the Camera Roll.

**Steps:**

1. Navigate to `/files` (or any subfolder).
2. Tap the upload control (the **Create** FAB on a phone, the **Upload** chip on iPad).
3. Choose **Upload photos** / **Photos** — it is the first option.
4. Select one or more photos or videos from the Photos library.

**Expected result:**

- The Photos library opens, not the Files app.
- Selected items upload to the current directory.
- With more than one enabled storage device, the upload goes to the default storage device (JN-SD-011) without
  asking. With no default storage device connected, or with it not enabled, an **Upload to device** sheet asks
  where the upload goes and says why it opened. It starts on the device chosen last time when that is still
  offered, and dismissing it uploads nothing. A view filtered to one device uploads to that device without asking.
- With more than one storage device listed, the upload control also uploads to a device the user picks: the **▾**
  beside the **Upload** chip on a wide screen, or a long press on it, or on an upload row of the **Create** sheet, on
  a phone. Where **Upload** opens a source menu, the **▾** opens the same menu, and the source picked there opens the
  **Upload to device** sheet after its picker. With one device there is no **▾** and no long press.
- A drive that is connected but not enabled is listed in that sheet as unavailable, with a note to mount it
  under Settings > Storage, and cannot be chosen. One such drive beside a single enabled device is enough for the
  sheet to open.
- If the storage devices cannot be listed, nothing is uploaded and a message says so.
- **Upload files** remains available as a separate source for documents.

**Notes:** iOS's document picker is the Files app and cannot see the Camera Roll. Photos is a distinct source for that reason. Other platforms keep a single Files picker, which already includes the gallery.

---

### JN-FB-027: Share a folder with an account

**Preconditions:** User owns the folder `Recipes`, or is an admin. Another account, `bob`, can sign in.

**Steps:**

1. Open the context menu on `Recipes` and select **Share…**.
2. Tap **bob** in the row of faces.
3. Tap **Undo**.
4. Open **Manage access**, search for `bob` under **Share with**, choose **Can edit** and tap **Share**.

**Expected result:**

- The share sheet opens, titled **Share Recipes**, with everyone else on the Quark as a row of faces, people before
  groups. Nothing about levels, links or access shows until **Manage access** is opened.
- Step 2 shares at once at **Can view**: his face gets a check and a line reads **bob can view this**, with **Undo**.
  Step 3 takes it back.
- After step 4 **bob** is listed under **Who has access** as **Can edit**.
- `Recipes` appears in bob's Files without a refresh (JN-FB-024), and bob can add, rename and delete inside it.

**Notes:**

- Tapping the face of someone who already has access opens **Manage access**, where it can be changed.
- **Can view** lets someone open and download; **Owner** also lets them change who has access, including making other
  owners.
- **Share…** isn't offered inside an archive or in the trash.

---

### JN-FB-028: Share with a group, or with everyone

**Preconditions:** User owns the folder `Recipes`. A group `Family` exists (JN-USR-016).

**Steps:**

1. Open **Share…** on `Recipes`, then **Manage access**.
2. Pick **Family**, keep **Can view**, and tap **Share**.
3. Pick **everyone** and tap **Share**.

**Expected result:**

- Groups are listed ahead of accounts among the choices, **everyone** first, reading **Every account**.
- After step 2 every member of **Family** can open `Recipes`; after step 3 every account can.
- Someone added to **Family** later gets the same access (JN-USR-018).

---

### JN-FB-029: Change or remove access

**Preconditions:** User owns `Recipes`, which is shared with `bob` at **Can edit** and with `cy` as **Owner**.

**Steps:**

1. Open **Share…** on `Recipes`, then **Manage access**.
2. Open bob's level menu and choose **Can view**.
3. Tap the remove button on bob's row.
4. Tap the remove button on cy's row, read the confirmation, and tap **Remove**.

**Expected result:**

- After step 2 bob can still open `Recipes` but no longer change it.
- After step 3 bob is no longer listed, and `Recipes` leaves his Files.
- Step 4 asks first, because an item with no owner left can only be managed by admins. **Cancel** changes nothing.
- Giving an owner a lower level asks the same way.

---

### JN-FB-030: Access inherited from a folder

**Preconditions:** The folder `Family` is shared with `bob` at **Can edit** and holds a subfolder, `Recipes`. User owns
`Family`.

**Steps:**

1. Open **Share…** on `Family/Recipes`, then **Manage access**.
2. Move `Recipes` out of `Family`, then open **Share…** on it again.

**Expected result:**

- After step 1 bob is listed under **Inherited access**, reading "Can edit · From Family", with no level menu and no
  remove button: that access can only be changed on `Family`.
- The same account can also have access set on `Recipes` itself, listed separately under **Who has access**.
- After step 2 the inherited row is gone: an item moved out of a shared folder no longer has that folder's access.

**Notes:**

- Access adds up through the folders an item is in, so a subfolder can't be more private than the folder that holds
  it.
- Access set on a drive's root folder reads "From /".

---

### JN-FB-031: Only owners and admins manage sharing

**Preconditions:** `Recipes` is shared with `bob` at **Can edit**. User is signed in as `bob`, who is not an admin.

**Steps:**

1. Open the context menu on `Recipes` and select **Share…**.

**Expected result:**

- The sheet offers **Send with another app** (JN-FB-067) and nothing else.
- On Linux and the web, which have no share menu to send to, it reads "Only the owner or an admin can change
  sharing."

**Notes:**

- The same happens at **Can view**. Only an owner of the item, or of a folder that holds it, or an admin, sees and
  changes who has access.

---

### JN-FB-032: Your own ownership stays yours

**Preconditions:** User owns `Recipes` through access set on it, and is not an admin.

**Steps:**

1. Open **Share…** on `Recipes`, then **Manage access**.
2. Find your own row under **Who has access**.

**Expected result:**

- Your row reads **Owner**, and its level menu and remove button are turned off, so you can't lock yourself out.
- Another owner, or an admin, can still change or remove it.

---

### JN-FB-033: A member lands in their own files

**Preconditions:** Signed in as `bob`, who is not an admin and whose home, `users/bob`, has files in it.

**Steps:**

1. Navigate to `/files`.
2. Read the breadcrumb.
3. Tap **Up**, then **Back**.
4. Navigate directly to `/files/users/bob/Trip`.

**Expected result:**

- The listing opens on bob's own files, not on a root holding nothing but `users` and `groups`.
- A row of shortcuts is shown: **My files** and **Groups**, so nobody walks through `users` or `groups` to get
  anywhere.
- The breadcrumb reads `users` / `bob`, and the `users` crumb is plain text rather than a link: it is a waypoint bob
  can't open.
- **Up** and **Back** are turned off in bob's own files, so neither strands him in `users`.
- Step 4 opens `users/bob/Trip`: a path in the URL always wins, so deep links and reloads are untouched.

**Notes:**

- The address bar still reads `/files` after step 1. Tapping a shortcut or a folder updates it as usual (JN-FB-002).
- Recent files, on a screen wide enough for it (JN-FB-022), is shown on the folder the account lands on.
- A session recorded before the app kept a username lands at the real root instead.

---

### JN-FB-034: An admin lands at the real root

**Preconditions:** Signed in as an admin.

**Steps:**

1. Navigate to `/files`.
2. Tap **My files**, then **All files**.

**Expected result:**

- The listing opens at the real root, holding `users`, `groups` and whatever else is on the quark: an admin can reach
  everything, so the root is a real place for them.
- The shortcuts read **My files**, **Groups** and **All files**.
- **My files** opens the admin's own home, `users/<username>`; every admin has one. **All files** returns to the root.

**Notes:**

- Whether the account is an admin is answered by the quark after the page is built, so a reload can show an admin
  their own files for a moment before moving them to the root. It only moves them if they haven't navigated yet.

---

### JN-FB-035: Open a group's folder

**Preconditions:** Signed in as `bob`, who is not an admin and is a member of the group `Family` (JN-USR-018).

**Steps:**

1. Navigate to `/files` and tap **Groups**.
2. Open `Family`.
3. Upload a file into it (JN-FB-006).

**Expected result:**

- **Groups** opens `groups`, listing `Family` and `everyone` — the group folders bob's groups reach, not every group
  on the quark.
- `Family` holds what the group shares, and bob can add, rename and delete inside it.
- `everyone` is listed for every account (JN-USR-020).

**Notes:**

- One folder per group, and membership alone decides who reaches it, so adding someone to a group gives them the
  folder and removing them takes it away (JN-USR-018).
- Move/Rename and Delete aren't offered on `groups` or on a group's own folder (JN-FB-037).

---

### JN-FB-036: Open what someone has shared with you

**Preconditions:** Signed in as `bob`, who is not an admin. `alice` has shared `Recipes` with him (JN-FB-027).

**Steps:**

1. Navigate to `/files` and tap **Shared with me**.
2. Have alice share a second folder, `Photos`, then reload and tap **Shared with me** again.

**Expected result:**

- **Shared with me** is offered only when something has been shared. Tapping it opens a **Shared with me** sheet
  listing what has been shared, one share or many, each reading "Shared by alice". Tapping an entry opens it.
- After step 2 the sheet lists both folders.
- bob's own files and his groups' folders aren't listed there: **My files** and **Groups** open those.

**Notes:**

- An admin is never offered the shortcut. They reach the same folders through **All files** (JN-FB-034).
- A share reads by the group that owns it when a group does, the same way.
- Only the top of each share is listed: a folder inside one already shared isn't listed again, and the trash is never
  listed.

---

### JN-FB-037: A home or a group's folder can't be deleted or moved

**Preconditions:** Signed in as `bob`, who is not an admin, has a home at `users/bob`, and is a member of `Family`.

**Steps:**

1. Open the context menu on `users`, on `users/bob`, on `groups` and on `groups/Family`.
2. Open a folder inside `users/bob` and open its context menu.
3. Sign in as an admin and repeat step 1.

**Expected result:**

- None of the four offers **Move/Rename** or **Delete** to bob.
- The folder in step 2 keeps the full menu: everything inside a home or a group folder is ordinary content.
- For the admin all four keep **Move/Rename** and **Delete**.
- The quark refuses the same delete, move or rename on its own, telling a member that a home folder, or a group's
  folder, can't be deleted or moved.

**Notes:**

- **Share…** stays offered on bob's own home, so he can share his own folder (JN-FB-027).
- A folder named `users` or `groups` on a USB drive is an ordinary folder; only the quark's own are protected.

---

### JN-FB-038: The users and groups folders can't be shared

**Preconditions:** Signed in as an admin.

**Steps:**

1. Open the context menu on `users`, then on `groups`.

**Expected result:**

- **Share…** is offered on neither, for an admin as much as for anyone else.
- The quark refuses such a share even when asked for it directly, answering that the users and groups folders can't be
  shared and to share a folder inside them instead.

**Notes:**

- Access adds up down the tree (JN-FB-030), so a share on `users` would hand over every home at once, and one on
  `groups` every group folder.

---

### JN-FB-039: Upload a file whose name is taken

**Preconditions:** The folder `Recipes` holds `soup.txt`, and the user can write there.

**Steps:**

1. Open `Recipes` and upload a file named `soup.txt` (JN-FB-006).
2. Tap **Keep both**.
3. Upload `soup.txt` again and tap **Replace**.
4. Upload `soup.txt` again and tap **Cancel**.
5. Upload several files at once, more than one of whose names is taken, tick **Do the same for the rest of this
   upload**, and answer once.

**Expected result:**

- A dialog titled **That name is taken** names the file and offers **Keep both**, **Replace** and **Cancel**. The
  quark never renames a file quietly.
- **Keep both** lands the new file beside the old one under the first free numbered name, `soup_(1).txt`. When the
  file holds exactly the bytes of the `soup.txt` already there (or of a numbered copy of it), no copy is made and the
  upload counts as done.
- **Replace** overwrites what is there, and the file keeps the owner it already had, so re-uploading never hands
  ownership over (JN-FB-032).
- **Cancel** leaves both files alone and sends nothing for that one. The rest of the upload carries on, and it isn't
  counted as a failure.
- In step 5 the question is asked once and the answer stands for every later clash in that upload.

**Notes:**

- Both upload routes answer the same way: the single request that carries a small file, and the resumable session a
  large one uses.
- Clashes are asked about one at a time, so a batch that hits several doesn't stack dialogs.
- Names clash without case and across Unicode forms, `Soup.TXT` with `soup.txt`, on every drive. A name a USB drive
  cannot hold is cleaned before it is checked: `: * ? " < > | \` and control characters become `_`, trailing dots
  and spaces go, and a name over 255 bytes loses the end of its stem.
- Importing from the Photos page never asks. Camera names like `IMG_0001.jpg` clash routinely and carry nothing the
  person chose, so an import always keeps both.

---

### JN-FB-040: Misspellings are underlined in a prose file

**Preconditions:** The app is running on iOS or Android. Files holds `notes.txt` containing `Teh meeting`, and
`config.json`.

**Steps:**

1. Open `notes.txt` in the plaintext editor (JN-FB-018).
2. Tap the underlined word.
3. Open `config.json` in the plaintext editor.

**Expected result:**

- `Teh` is underlined as a misspelling, and tapping it offers suggestions from the platform's spell checker.
- Nothing in `config.json` is underlined. Only prose files are checked: `.txt`, `.md`, `.markdown` and `.rst`,
  not code, `.log` or `.env`.
- On web and desktop nothing is underlined in either file, because those platforms give Flutter no spell
  checker. The Docs editor is not covered yet (#2210).

---

### JN-FB-041: A new owner is welcomed on Files

**Preconditions:** First-boot setup has just been finished with **Get started** (JN-AUTH-001), as `alice`.

**Steps:**

1. Read the welcome card.
2. Reload the app.
3. Open a folder, then go back to where Files opened.
4. Tap **Dismiss** on the card.
5. Reload the app.

**Expected result:**

- The card reads "Welcome, alice" and "Your files stay on your Quark. Start by adding something.", and offers
  **Upload**, **New folder** and **Open Vault**. Each does what the same action does elsewhere: the first two act on
  the folder on screen, and **Open Vault** goes to `/vault`.
- The card is still there after the reload: it stays until it is dismissed.
- It shows only where Files opens, not inside other folders or over search results, and at every width.
- Once dismissed it does not come back, on this device, for this Quark.

**Notes:**

- **Open Vault** is offered to every account, since each has a vault of its own (JN-VT-000).
- The card is owed from **Get started**. Leaving the wizard before that, by reloading on the recovery phrase or theme
  step, lands on Files without it.
- What is remembered is per device and per Quark, so another browser signed in to the same Quark shows no card.

---

### JN-FB-042: Signing in says welcome back

**Preconditions:** Quark is set up. Signed out.

**Steps:**

1. Sign in as `bob` (JN-AUTH-002).
2. Read the greeting.
3. Reload the app.

**Expected result:**

- One line reads "Welcome back, bob", with a **Dismiss** button and no other actions.
- After the reload there is no greeting: a session the app already held is not a sign-in.

**Notes:**

- A session old enough to have no stored username is greeted with "Welcome back" alone.
- An owner who has not dismissed their card (JN-FB-041) sees that card after signing in, not this line.

---

### JN-FB-043: Open, reload and share a file by its URL

**Preconditions:** A photo, an SVG, a video, an audio file and a `.pdf` exist in a folder in Files.

**Steps:**

1. From the folder, the home folder included, tap each file in turn.
2. Reload the page with the file open, or paste its URL into another signed-in browser.
3. Press browser back, then close a file with the viewer's back button instead.
4. Sign out, then open the file's URL.

**Expected result:**

- Each file opens at its own `/view/<path>` URL, a new history entry. `/files/<path>` to a file lands there too.
- A reload or a pasted URL reopens the same viewer.
- Browser back closes the viewer and returns to the folder.
- Closing the viewer returns to the folder, and browser back from there does not reopen the viewer.
- Either way the file slides away, as going back, and Files is where it was left: the search, tag filter, scroll
  position and selection are kept (#5724). After a reload, or from a link, closing opens the file's folder afresh.
- Signed out, the URL goes to sign-in, and signing in returns to the file.

**Notes:** Docs, sheets and text have their own `/docs`, `/sheets` and `/edit` URLs, and `/view/<path>` to one of
them goes there. Files inside an archive still open over the browser and have no URL of their own (#2328).

---

### JN-FB-044: Choose the columns the file list shows, and sort by them

**Preconditions:** User is at `/files` in list view (JN-FB-004), in a folder holding files and folders.

**Steps:**

1. Open the column picker: the **Columns** button beside the list/grid toggle on a wide screen, or the
   **Columns** section of the **Views** menu on a phone.
2. Check and uncheck **Kind**, **Modified**, **Device** and **Size**.
3. Tap a column's header, then tap it again.
4. Reload the page, or close and reopen the app.

**Expected result:**

- **Name** always shows. A fresh install also shows **Modified** and **Size**; **Kind** and **Device** start
  hidden.
- Each checked column appears at once as a header and a cell in every row, in the order Kind, Modified, Device,
  Size, and each unchecked one disappears. The picker stays open, so several can change in one visit.
- **Kind** names what a file is — Image, Video, Spreadsheet, Document, Folder — and **Modified** shows the date
  it last changed, such as `Oct 6, 2026`, in the viewer's time zone.
- A file the Quark sent no modification time for (some entries inside an archive) shows `--`, the same
  placeholder a folder's size shows.
- Tapping a header sorts by that column, and tapping it again reverses the order. Folders stay above files.
  Files that tie — the same kind, the same device — are ordered by name. A file with no modification time sorts
  as the oldest.
- The chosen columns are still the chosen columns after the reload or restart.

**Notes:**

- The choice is kept on the device, not on the Quark: another browser or phone starts from the default.
- The grid has no columns, so the picker is disabled there. The grid's sort row still offers Name, Kind,
  Modified, Size and Device. Per device (JN-FB-005) the listing is always a list, so the picker stays live.
- The trash and the folder picker do not offer the choice; they show Device and Size.
- A 360-pixel-wide phone has room for about two columns beside Name. More than that still fit without
  overflowing, but each one is cut short.

---

### JN-FB-045: Read a PDF in the app, and pick up where you left off

**Preconditions:** A `.pdf` of several pages exists in a folder in Files or on the Books page. The same account
is signed in on a computer's web browser and on a phone.

**Steps:**

1. In the web browser, tap the PDF, or open its `/view/<path>` URL directly.
2. Scroll through the pages and zoom in and out. Drag along the bar at the bottom, or tap **Previous page** and
   **Next page** at its ends.
3. Tap the middle of the page, then tap it again.
4. Stop a few pages in for a few seconds, then close the PDF.
5. On the phone, open the same PDF.
6. Open the **More** menu (⋮) in the top bar.

**Expected result:**

- The PDF opens in Quark's own reader at its `/view/<path>` URL (JN-FB-043) on every platform: web, iOS and
  Android. The pages are a scrolling column that can be zoomed, with a thumb on the right edge that shows the
  page number. A loader shows until the first pages are ready, and a PDF that cannot be loaded shows a
  "Couldn't open the file" message in place of the pages.
- The reader wears the book reader's bars (JN-BK-015): back and the file's name across the top, and along the
  bottom a bar through the whole PDF whose label reads "Page 12 · 30%". Dragging it or tapping it moves to that
  page; the buttons at its ends move one page.
- Step 3 hides both bars so the page fills the screen, and brings them back. With a screen reader on they stay.
- After step 5 the phone opens the PDF on the page, and at the place on it, where the browser left off, with a
  note at the top: "Picked up where you left off on Chrome on macOS" (the browser's name). The cross closes the
  note, and turning the page does too. A PDF opened again on the device that left off there shows no note.
- On the Books page, the PDF's progress is the page reached over the page count.
- The **More** menu offers **Download**, which saves the file to the device, and off web **Open with…**, which
  hands it to another app. On web, in a browser that shows PDFs itself, it also offers **Open in the browser's
  viewer**, which opens the PDF in a new tab for printing or filling in a form.

**Notes:**

- The PDF is never fetched whole to read it: the reader asks the Quark for the parts it needs as pages are
  shown, on the web too (#4901).
- The place is saved through `PUT /api/v1/reading` a few seconds after the user stops scrolling, and again when
  the PDF closes, as a book's is (JN-BK-016). A place that cannot be read opens the PDF at its first page.
- The viewer needs no internet connection: the PDF engine ships inside the app, the web build included.
- A saved version of a PDF (JN-FB-046) shows its pages with none of the reader around it, and nothing to
  download.
- A PDF inside an archive (JN-FB-020) still downloads; it has no viewer there.
- `.ods`, legacy `.ppt`, and legacy `.xls` open in the generic viewer (JN-FB-019, JN-FB-059). Word, ODT,
  and RTF documents (JN-FB-050, JN-DOC-007), PowerPoint and OpenDocument presentations (JN-SL-043), and Excel workbooks (JN-SH-007)
  each have a read-only viewer of their own, and an EPUB opens in the book reader (JN-BK-015).

---

### JN-FB-046: See a file's version history, preview a version and restore it

**Preconditions:** `notes.md` sits in a folder on the internal drive and has been saved at least twice, so the
Quark holds an earlier version of it.

**Steps:**

1. Open the file's menu, with its three-dot button or a long press on its row, and tap **Version history**.
2. Tap **Preview** on an earlier version.
3. Go back to the sheet and tap **Restore** on that version.
4. Read the confirmation and tap **Restore**.

**Expected result:**

- A sheet titled "Version history · notes.md" lists the versions newest first. Each row shows when the version
  was saved, its name or "Automatic", its size and who saved it: "You" for the signed-in account, a username
  for anyone else, "System" for one the Quark saved on its own.
- A loader shows only until the first listing arrives. The sheet's refresh button reloads the list with the
  rows still on screen.
- **Preview** opens that version read-only: a picture in the image viewer, an SVG in the SVG viewer, a PDF in
  the PDF viewer with no Download or Open with, a text, code or CSV file as plain text, a Quark doc on the
  document page with no toolbar, a Quark sheet in the grid with its sheet tabs to switch between, and Quark
  slides as a column of numbered slides. A Word, ODT or RTF document shows as the document viewer draws it,
  pictures included, and a PowerPoint file as a column of numbered slides, both read from that version.
  Nothing in the preview can save over the file.
- The confirmation says the file goes back to that version and that what it holds now is saved first as
  "Before restore", so the restore can be undone.
- After **Restore** the sheet says "Restored", the list reloads with a "Before restore" version at the top,
  and the file in Files holds the restored content. **Cancel** changes nothing.
- While a restore or a preview is loading, that row shows a loader and every other row's buttons are dimmed.

**Notes:**

- **Version history** is offered on files and folders on the internal drive only: not on a USB drive, an
  entry inside an archive (JN-FB-020), or anything in the trash. On a folder it opens the folder's settings
  (JN-FB-055).
- A kind with no read-only viewer here, such as an Excel workbook or a ZIP archive, says "A preview isn't available
  for this kind of file." A version over 25 MB says it is too large to preview, except an office document,
  which the Quark reads in place. Either can still be restored.
- A refusal shows as a sentence in the sheet, where a snack bar would be hidden: restoring into a folder the
  account can only read, for one.
- Comparing a version with the file, and naming or deleting a version, are JN-FB-052. How long a folder keeps
  versions is JN-FB-055.
- Above the list the sheet says how much space the file's versions take: "These versions use 2.1 KB."

---

### JN-FB-047: Resume a video where you left off, and mark it watched

**Preconditions:** A video several minutes long exists in Files. The account has not played it before.

**Steps:**

1. Open the video (JN-FB-016), let it play for a minute or so, and go back to Files.
2. Open the same video again.
3. Play or seek to the last few seconds, pause, and go back.
4. Open the video a third time, open **More options** and tap **Mark as unwatched**.
5. Open **More options** again and tap **Mark as watched**.

**Expected result:**

- The second time, the video opens at the position it was left at instead of the start.
- A video left in its last 5% counts as watched: the third time it opens from the start, and **More options**
  offers **Mark as unwatched**.
- **Mark as unwatched** forgets both the watched state and the saved position, and the menu then offers **Mark
  as watched**. **Mark as watched** sets it back, and the video opens from the start next time.
- The position and the watched state belong to the signed-in account. Another account opening the same video
  starts from the beginning with it unwatched.

**Notes:**

- The position is saved every few seconds while the video plays, when it is paused and when the viewer closes.
  A save that fails is silent and never interrupts playback; a failed **Mark as watched** or **Mark as
  unwatched** shows a snack bar.
- The Quark stores the state against the file's path, with `GET` and `PUT /api/v1/playback` and
  `PUT /api/v1/playback/watched`. Moving or renaming the video starts it over.
- A watched video stays watched while it is played again, until **Mark as unwatched**.
- The **Continue watching** row on the Files landing lists videos left part way (JN-FB-053). Subtitles beside
  or inside a video are JN-FB-054. The Videos theater over Movies and TV folders is `videos.md` (#4709); chapters
  from a file beside a video or inside it and the next episode are JN-VID-005 and JN-VID-006 (#4711, #4742).

---

<!-- cspell:ignore CMYK -->

### JN-FB-049: A TIFF or BMP shows a thumbnail and opens in the viewer

**Preconditions:** A `.tif`, `.tiff` or `.bmp` exists in a folder in Files or in the photo library.

**Steps:**

1. Open the folder in Files, or All photos.
2. Tap the image.

**Expected result:**

- The row or tile shows a thumbnail of the picture, not the plain image icon.
- The image opens in the photo viewer, turned the way its EXIF orientation says.
- A very large scan or panorama TIFF (over 256 MiB once decoded, such as a 200 MP scan) still shows a thumbnail and
  opens: the viewer shows it at 4096 pixels on its long side. The Quark reads it from a smaller copy stored inside
  the file when there is one, and otherwise shrinks it as it reads, so it never holds the whole picture in memory.

**Notes:**

- **Download** still saves the original file, at full size.
- A large TIFF saved with JPEG compression, separate color planes, CMYK or floating-point samples keeps the plain
  icon, as does a BMP over 256 MiB decoded.

---

### JN-FB-050: Read a Word document and open it as a Quark doc

**Preconditions:** A `.docx`, `.docm`, `.odt` or `.rtf` file exists in a folder in Files.

**Steps:**

1. Tap the document, or open its `/view/<path>` URL directly.
2. Scroll through it.
3. Tap **Open as Quark doc** in the top bar.

**Expected result:**

- The document opens read-only at its `/document/<path>` URL, under a top bar naming the file: its headings,
  lists, tables and pictures, with bold, italic, underline and links kept. Nothing is downloaded to the device to
  read it.
- A link to a web page or an email address opens in the browser or the mail app. No other link does anything.
- **Open as Quark doc** saves a copy beside the document with the same name ending in `.qdoc`, and opens that
  copy in the document editor. The original is not changed. Back from the editor returns to the document.
- When the copy could not hold everything, a message lists what was left out before it opens, with **Open** and
  **Not now**.
- When a `.qdoc` of that name is already there, the app asks first: **Open existing**, **Replace** or **Cancel**.
- **Properties** (info icon button) opens a bottom sheet showing the document's saved metadata with the viewer's
  parsed word and character counts taking precedence (JN-FB-059).
- **Download** saves the original file to the device.
- A document that cannot be read shows a "Couldn't open the document" message with **Retry**. **Download**
  still works.

**Notes:**

- The Quark reads the document; the app only draws what it sends. Macros never run, and a picture the document
  links to on the web is never fetched.
- The copy leaves pictures out and turns each table row into one line, because a Quark doc cannot hold either
  yet.
- Text color and highlighting are not shown, so a document stays readable in the dark theme.
- A very long document is shown up to a limit, with a notice at the top saying so.
- A document inside an archive (JN-FB-020) still downloads; it has no viewer there.

---

### JN-FB-051: See a Mermaid diagram in a Markdown file

**Preconditions:** A `.md` file in Files holds a fenced ```` ```mermaid ```` block, such as a flowchart or a
sequence diagram.

**Steps:**

1. Tap the file, or open its `/markdown/<path>` URL directly.
2. Scroll to the block.
3. Switch the app between the light and dark themes.
4. Tap the source toggle.

**Expected result:**

- On web, iOS and Android the block shows as the diagram it describes, as wide as the text and in the app's
  colors. A small loader holds its place until it is drawn. A wide diagram shrinks to fit rather than running off
  the screen, and the page scrolls over it as over the rest of the text.
- Switching theme redraws the diagram in the new colors.
- The source toggle shows the block's text, as for any other part of the file.
- A block Mermaid cannot read shows its text as code, with "Couldn't draw this diagram, so its source is shown
  instead." under it. A very long one says it is too long to draw.
- Other code blocks are unchanged.

**Notes:**

- Diagrams draw without an internet connection: Mermaid ships inside the app. The diagram cannot fetch anything,
  run a click action, or reach the rest of the app.
- The desktop apps show the block as code, without a note.

---

### JN-FB-052: Name a version, compare a version with the file, and delete a named version

**Preconditions:** `notes.md` sits in a folder on the internal drive and has been saved at least twice, so the
Quark holds an earlier version of it. The account can change the file.

**Steps:**

1. Open the file's version history (JN-FB-046) and tap **Name current version**.
2. Type `Final draft` and tap **Save**.
3. Tap **Compare** on an earlier version.
4. Go back to the sheet and tap **Delete** on the "Final draft" version, then confirm.

**Expected result:**

- **Name current version** asks for a name of up to 100 characters. After **Save** the sheet says
  `Saved this version as "Final draft".` and the list reloads with "Final draft" at the top, marked with a label
  icon. Naming a file whose content matches the newest version names that version rather than adding a copy.
- **Compare** opens "Compare · notes.md": the version's lines that are gone are marked `−` on red, the lines
  the file has now are marked `+` on green, and a few unchanged lines sit around each change. Longer unchanged
  runs fold into one "N unchanged lines" row. The header names both sides and counts the lines removed and
  added. A version that matches the file says there are no differences. When at least two versions exist,
  **Compare two versions** lets you pick any two saved versions and compares them the same way, with the earlier
  version first.
- For a picture or an SVG, **Compare** shows the version and the file side by side on a wide screen, stacked on a
  phone, each with pinch and scroll zoom. A PDF is shown the same way, each side scrolling on its own.
- For a Quark doc, sheet or slides, **Compare** diffs their text: a doc's paragraphs; a sheet's tab names and
  rows, cells joined by `|`; and each slide's number, text and speaker notes. A Word, ODT or RTF document diffs
  its headings, paragraphs, list items and table rows, and a PowerPoint file its slides as Quark slides do.
- **Delete** is offered only on named versions, since the Quark removes automatic ones on its own. It asks
  first and says the file itself does not change. After it, the sheet says "Deleted the named version." and the
  row is gone. **Cancel** changes nothing.

**Notes:**

- Compare downloads the version and the file, so a kind with no comparison here, such as a video, says
  "Comparing isn't available for this kind of file.", and either side over 5 MB says it is too large to compare.
  An office document is read by the Quark and only its text is downloaded, so its size does not stop a
  comparison.
- A named version the file's history has no room for, even after the automatic ones, says the history is full
  and to delete a named version.
- Nothing on the comparison page can save over the file.

---

### JN-FB-053: Pick up a video from Continue watching

**Preconditions:** Two videos several minutes long exist in Files. The account has not played either.

**Steps:**

1. Open the Files landing. There is no **Continue watching** row.
2. Open the first video (JN-FB-016), let it play for a minute, and go back to Files.
3. Open the second video, play it for a minute, and go back.
4. Tap the first video's card in **Continue watching**.
5. Play or seek to the last few seconds of it, pause, and go back.

**Expected result:**

- After step 3 the landing shows a **Continue watching** row with both videos, the one played last first. Each
  card shows the file name, its folder, a bar for how far in it is, and roughly how much is left.
- The card opens the video at the position it was left at.
- After step 5 the first video counts as watched (JN-FB-047) and leaves the row.
- The row shows at every width, phones included, and is gone again once nothing is part way through.

**Notes:**

- The row is per account: another account sees only the videos it started itself.
- A video that was deleted, moved or renamed, sits on a drive that is not plugged in, or is in a folder the
  account can no longer read is left out. The Quark lists videos with `GET /api/v1/playback/in-progress?kind=video`,
  keeping started audiobooks and long audio out of **Continue watching** and listing them in a separate **Continue
  listening** row (`GET /api/v1/playback/in-progress?kind=audio`, keyed `continue_listening_row`, #4932).
- A video whose length the player never reported shows where it stopped (`Stopped at 3:04`) and no bar.

---

<!-- cspell:ignore VobSub -->

### JN-FB-054: Turn on subtitles from beside or inside a video

**Preconditions:** A folder in Files holds `Movie.mp4` with `Movie.en.srt` and `Movie.fr.vtt` beside it, or an
`.mkv` / `.mp4` carrying embedded subtitle tracks, each with a line a few seconds in. The account has never
chosen subtitles.

**Steps:**

1. Open the video (JN-FB-016). Subtitles are off.
2. Tap the **Subtitles** button in the player's controls.
3. In the sheet, tap **English**, then **Large**, **Yellow** and **Box**, and close the sheet.
4. Play to the first line.
5. Close the video and open it again, or open another video with an English sidecar or embedded subtitle track.
6. Open the sheet again and tap **Off**.

**Expected result:**

- The sheet lists **Off**, then any subtitle files beside the video (each with its file name under it), then
  any subtitle tracks stored inside the video (marked **In video**, with any flags or track title), and the
  size, color and background choices. Picture-based tracks inside the video (such as Blu-ray PGS or DVD VobSub)
  appear disabled with a plain explanation that they are stored as pictures and cannot be shown here.
- After step 3 each line shows over the picture while it is spoken, large, yellow, on a dark box, and lifts
  above the controls while they show. It looks and times the same on the web, iOS and Android, and in full
  screen.
- After step 5 English is on again with the same look: the choice belongs to the account, so it follows it to
  other devices and matches either a sidecar file or an embedded text track (skipping unavailable picture
  tracks). Another account starts with subtitles off.
- After step 6 no lines show, and the next video opens with subtitles off.

**Notes:**

- A sidecar file counts when its name is the video's without the extension, alone or followed by a dot:
  `Movie.srt`, `Movie.en.srt` and `Movie.forced.en.vtt` all belong to `Movie.mp4`; `Movie 2.srt` does not. The
  language comes from the name (`en`, `eng` and `english` are all English; `pt-BR` is Portuguese (BR)). A name
  with no language is listed as **Unknown language**. `forced`, `sdh` and `cc` show under the track's name.
- Sidecar `.srt`, `.vtt`, `.ass` and `.ssa` files and embedded text tracks in `.mkv`, `.webm` and `.mp4`
  (SRT/UTF-8, ASS/SSA, WebVTT and `mov_text`) are read; embedded tracks are extracted on demand and streamed
  as WebVTT. Styling, positions and ASS effects are dropped; the text keeps its line breaks.
- A subtitle file the account cannot read is not listed. A sidecar file over 8 MiB is refused with a snack bar.
- The Quark lists both sidecar files and embedded tracks with `GET /api/v1/playback/subtitles` and serves one
  with `GET /api/v1/playback/subtitles/file` (passing `track` for an embedded track). The choice is `subtitles`
  in `/api/v1/settings/me`.

---

### JN-FB-055: Choose how long a folder keeps automatic versions, and see the space they use

**Preconditions:** `Documents` on the internal drive holds a few `.qdoc` files, each saved many times, so the
Quark holds dozens of automatic versions. The account can change the folder.

**Steps:**

1. Open the folder's menu and tap **Version history**.
2. Under **Keep up to**, pick "5 automatic versions per file".
3. Read the sentence under the choices and tap **Remove N versions and save**.
4. Read the confirmation and tap **Remove**.
5. Open Storage.

**Expected result:**

- The sheet "Version history · Documents" says what the folder's versions use: "Versions of files in this
  folder use 12 MB: 48 versions of 6 files." The two choices show what the folder keeps now, the default
  marked "(default)": 50 versions per file for 90 days.
- After step 2 the sheet works out what the change removes, then says it plainly: "Saving removes 34 versions
  from 3 files and frees 9.1 MB. This cannot be undone." The button names the count. A change that removes
  nothing says "Saving removes nothing now." and the button is a plain **Save** that does not ask.
- The confirmation repeats that sentence. **Cancel** changes nothing.
- After **Remove** the sheet says the older versions are being removed in the background, and a "Apply version
  history settings to Documents" job appears in the jobs list. Once it finishes, each file keeps its 5 newest
  automatic versions; every named version, and each file's newest version, are still there.
- Storage shows a **Versions** chip with the space version history takes on the whole drive.

**Notes:**

- The choice covers the files directly in the folder, not its subfolders. It travels with the folder when it is
  moved, trashed or restored.
- A file in the trash keeps its history untouched, so restoring it brings the history back. A file deleted for
  good loses its whole history, named versions included; the sentence says "That includes every version of
  N files deleted for good." when that applies.
- An account that can only read the folder sees the settings but saving is refused with a sentence.
- The Quark uses `GET /api/v1/versions/retention`, `GET /api/v1/versions/retention/preview` and
  `PUT /api/v1/versions/retention`; see docs/architecture/versions.md.

---

### JN-FB-056: Browse and preview files in the wide-screen tree split view

**Preconditions:** User is logged in on a viewport at least 900 pixels wide (`QuarkSplitView.collapseBreakpoint`). Folders and files of various types (such as code, Markdown, images, PDFs, `.qdoc`/`.qsheet`/`.qslide`, and generic binary files) exist in Files.

**Steps:**

1. Navigate to `/files` on a wide window and switch the view toggle in the top bar (or in the **Views** menu on medium-wide windows) to **Tree**.
2. Inspect the right pane before selecting any file.
3. Click a folder in the left tree to expand it, then click a nested file.
4. Drag the divider handle between the tree and the viewer, and click the sidebar collapse/expand button in the embedded header.
5. Switch rapidly between different file types (code/Markdown with inline **Edit** and **Preview**, `.qdoc`/`.qsheet`/`.qslide` when their app is granted, images/PDFs/audio/video, and generic files with **Download**).
6. Click the **Open in full page** button in the embedded header.
7. Return to `/files` in **Tree** mode and resize the viewport narrower than 900 pixels, then widen it back to at least 900 pixels.

**Expected result:**

- **Tree** appears alongside **List** and **Grid** only on viewports at or above 900 pixels wide; narrow/mobile viewports never show or offer **Tree**.
- Before a file is chosen, the right pane displays the empty state **Select a file to preview**.
- Expanding a folder lazily fetches its children from the Quark and renders them indented beneath it with an expand/collapse chevron; **Collapse all folders** collapses expanded branches back to the root.
- Dragging the handle resizes the tree sidebar, and the header toggle collapses and restores the tree sidebar cleanly.
- Each selected file opens directly inside the right pane with its compact header bar (filename, file actions, download, and **Open in full page**) and no nested navigation drawer or back-to-root chrome. `.qdoc`, `.qsheet`, and `.qslide` open their embedded editors only when the account holds the matching app grant (`docs`, `sheets`, `slides`), falling back to the generic download viewer otherwise.
- Tapping **Open in full page** navigates to the file's canonical standalone viewer or editor URL.
- Narrowing the viewport below 900 pixels while **Tree** is active falls back cleanly to the normal list/grid view without crashing or losing the folder listing, and widening back restores the split tree view with expanded folders and selection intact.

**Notes:**

- The view mode preference is stored locally per device; narrow viewports ignore `tree` at render time and fall back to list/grid.
- Tree folder listings respect the active device filter and current sort order, and refresh on file mutations (upload, new folder, rename, move, delete) and real-time server events.

### JN-FB-057: Walk the file tree from the keyboard and see which drive holds what

**Preconditions:** User is logged in on a viewport at least 900 pixels wide with Files in **Tree** mode (JN-FB-056). The Quark has its internal drive and at least one USB drive attached, with files on each.

**Steps:**

1. Press Tab until the file tree takes focus.
2. Press Down and Up, then Home and End.
3. On a collapsed folder press Right, press Right again, then press Left twice.
4. Press Enter on a file.
5. Press Shift+F10 (or the context-menu key) on a row.
6. Expand a folder that holds tens of thousands of files and scroll through it.

**Expected result:**

- The tree is one tab stop; a focus outline marks the row the keyboard is on, and Up, Down, Home and End move it, scrolling the row into view.
- Right expands a collapsed folder (fetching its children on the drives in view), then steps into its first child; Left collapses an expanded folder, or steps out to the parent.
- Enter or Space opens a file in the right pane, or toggles a folder.
- Shift+F10 opens the same file menu as the row's menu button, so **Delete** moves the item to the trash of the drive it is on.
- Each row shows one colored dot per drive it is on, in the same color as that drive's tag in the list and grid views; a Quark with a single drive shows no dots. A screen reader reads the row's name, whether it is expanded or selected, and "On" followed by the drive names.
- A huge folder expands and scrolls smoothly: only the rows on screen are built.

---

### JN-FB-058: Read a PDF one page at a time, two side by side, or scrolling

**Preconditions:** JN-FB-045 passes, with a PDF of at least five pages, opened on a tablet or a computer whose
window can be wider than it is tall.

**Steps:**

1. Tap the **Aa** button (tooltip "View") in the reader's top bar.
2. Under **View**, tap **One page**. Under **Fit**, tap **Whole page**.
3. Tap the right third of the page, then the left third. Swipe left, then right. Press Right, Left, Page Down and
   Space.
4. Double-tap the page, then tap its right third. Double-tap again.
5. Under **View**, tap **Two pages** with the window wider than it is tall. Turn **Cover on its own** off, then on.
6. Turn the tablet upright, or make the window taller than it is wide.
7. Under **View**, tap **Scrolling**, and under **Fit**, tap **Page width**.
8. Close the PDF and open it again, held the same way.

**Expected result:**

- Step 1 opens the **View** panel under the page on a phone and beside it on a wide screen. It shows only what
  applies to a PDF: no text size or font. The bar along the bottom hides while the panel is open.
- Step 2 shows one whole page at a time, on the page the reader was already on.
- Step 3 turns forward on the right third, a left swipe, Right, Page Down and Space, and back on the left third,
  a right swipe, Left and Page Up. A tap in the middle still hides and shows the bars.
- Step 4 zooms in where it was tapped. While zoomed in, the tap on the right third does not turn the page, so
  moving about the page never turns it by accident. The second double-tap zooms back out. Pinching zooms freely.
- Step 5 shows two pages side by side and turns them two at a time. With **Cover on its own** on, the first page
  stands alone and pages 2 and 3 face each other, as a printed book opens; off, pages 1 and 2 face.
- Step 6 shows one page at a time again, since two would be too small to read, and the panel says two pages need
  a screen wider than it is tall. The choice made held sideways is kept apart from the one made upright.
- Step 7 shows the pages as one column filling the width, as the reader always has.
- After step 8 the PDF opens in the view last picked for that way of holding the device, on the page it was left.
- **Reset to defaults** goes back to a scrolling column at page width.

**Notes:** The layouts are pdfrx's own (`SequentialPagesLayout`, `FacingPagesLayout` and its page turning), so
pages still arrive in parts as they are shown (#4901). With **Fit** at **Page width**, one page at a time lays the
pages in a column, so a swipe up or down turns them and a tall page scrolls to its foot first; two pages always
turn with an up or down swipe. With reduced motion on, pages and zoom jump rather than slide. The view is kept on
the device, not on the Quark. The keys are `reader_settings` on the button, `reader_pdf_mode_<mode>`,
`reader_pdf_fit_<fit>` and `reader_pdf_cover_alone` in the panel.

---

### JN-FB-059: Open read-only office and Markdown viewers and inspect document properties

**Preconditions:** User is logged in with the Files app grant. Files holds a `.docx`/`.odt`/`.rtf` document, a `.pptx`/`.pptm`/`.ppsx`/`.odp` presentation, an `.xlsx`/`.xlsm`/`.ods`/`.xls` workbook, a `.md` Markdown file, an office template file (such as `.ots`), and a non-office file (such as `.bin` or `.iso`).

**Steps:**

1. Tap each file in Files (or navigate to its `/view/<path>` URL) to confirm which viewer opens.
2. In `/document/<path>`, `/presentation/<path>`, `/workbook/<path>`, and `/markdown/<path>`, tap **Properties** (the info icon button) in the app bar.
3. Open an office template file on `/view/<path>` (`GenericFileViewerPage`) and read the details card below the action buttons.
4. Open a non-office file (such as `.bin` or `.iso`) on `/view/<path>`.

**Expected result:**

- Each file kind routes to its matching viewer:
  - `.docx`, `.docm`, `.odt`, and `.rtf` open at `/document/<path>` (`DocumentViewerPage`, JN-DOC-007).
  - `.pptx`, `.pptm`, `.ppsx`, and `.odp` open at `/presentation/<path>` (`PresentationViewerPage`, JN-SL-043).
  - `.xlsx`, `.xlsm`, `.ods`, and `.xls` open at `/workbook/<path>` (`WorkbookViewerPage`, JN-SH-007).
  - `.md` and `.markdown` open at `/markdown/<path>` (`MarkdownViewerPage`, with **Source**/**Rendered**, **Edit**, and **Properties**).
  - Office templates (`.dotx`, `.dotm`, `.potx`, `.xltx`, `.xltm`, `.ott`, `.otp`, `.ots`), legacy binary `.ppt`, and unclassified files stay on `/view/<path>` (`GenericFileViewerPage`).
- In `/document/<path>`, `/presentation/<path>`, and `/workbook/<path>`, **Properties** (not shown for an `.xls`, whose metadata the Quark does not read) opens a bottom sheet backed by `GET /api/v1/previews/properties` that shows saved metadata (title, author, subject, created/modified dates, application, saved pages) and overlays the viewer's parsed counts (words/characters, slides, or sheets), labeled "Counts from this preview.", with loading, plain-error, and **Retry** states.
- In `/markdown/<path>`, **Properties** opens the same sheet showing word and character counts computed locally from the Markdown already loaded, labeled "Counts from this preview.", without calling `/api/v1/previews/properties`.
- On `GenericFileViewerPage`, office files supported by `GET /api/v1/previews/properties` (office templates) display non-empty embedded metadata rows beneath **Download** and **Open with…**, labeled "Counts as last saved in <application>." (or "Counts as last saved."), with loading, error, and **Retry** states.
- Non-office files on `GenericFileViewerPage` make no properties request and show only file details, **Download**, and **Open with…**.

**Notes:**

- Files has no separate global file-info panel; document properties appear only in the four viewers' **Properties** sheets and in `GenericFileViewerPage`'s details section.
- In wide-screen Tree split view (JN-FB-056), the same viewers and generic fallback render inside the embedded right pane.

---

### JN-FB-060: Read a PDF on a dark or sepia page

**Preconditions:** JN-FB-058 passes, with a PDF containing black text on white paper and at least one colored
photograph or diagram.

**Steps:**

1. Tap the **Aa** button (tooltip "View") in the reader's top bar.
2. Under **Page color**, tap **Sepia**.
3. Tap **Dark**.
4. Close the PDF and open it again, then tap **Original**.

**Expected result:**

- Step 1 shows a **Page color** section with three swatches: **Original**, **Sepia** and **Dark**, matching the
  book reader's swatches (JN-BK-019).
- Step 2 tints the PDF pages warm sepia while keeping the top bar, panel and scroll thumb unfiltered.
- Step 3 inverts the pages' lightness so black text on white becomes light text on a dark page while colored
  photographs and diagrams keep their hues instead of turning into color negatives. The viewer backdrop behind the
  pages darkens to match.
- After step 4 the PDF reopens in **Dark** — the choice is kept on this device across orientations — and tapping
  **Original** returns the pages to their untouched colors. **Reset to defaults** also returns to **Original**.

**Notes:** Both **Sepia** and **Dark** are drawn as `PdfViewerParams.pageImageColorFilter` matrices over pdfrx's
pages; the PDF file on the Quark is never modified. The keys are `reader_pdf_color_original`,
`reader_pdf_color_sepia` and `reader_pdf_color_dark`.

---

### JN-FB-061: Trim the white margins of a PDF

**Preconditions:** JN-FB-058 passes on a phone or narrow window, with a multi-page PDF that has noticeable white
margins around its text (including alternating inner/outer margins on left-hand and right-hand pages) and at least
one full-page figure or title page.

**Steps:**

1. Open the PDF and tap the **Aa** button (tooltip "View") in the top bar.
2. Turn **Trim margins** on.
3. Scroll or turn across several left-hand (even) and right-hand (odd) text pages.
4. Navigate to the full-page figure or title page.
5. Close the PDF and reopen it, then turn **Trim margins** off.

**Expected result:**

- The PDF opens without waiting for margin analysis; once the background low-resolution sample finishes, the text
  block zooms to fill the screen width and cuts off the white borders.
- Left-hand and right-hand pages align cleanly on their own measured ink bounds so alternating margins do not shift
  text off-center, and pinch-zoom, double-tap zoom and page turns keep working.
- The full-page figure or title page is detected as an outlier and shown whole instead of being clipped.
- Reopening the PDF applies the cached margin measurements right away without re-measuring, and turning **Trim
  margins** off restores the full paper margins.

**Notes:** Sample count, render resolution, ink luminance, quantile robustness and outlier tolerances live in
`BookReaderConfig`. Measurements run asynchronously at low render priority off the first frame and are cached per
book on the device. The key is `reader_pdf_trim_margins`.

### JN-FB-062: Bookmark a page of a PDF

**Preconditions:** JN-FB-058 passes, with a PDF of several pages.

**Steps:**

1. Open the PDF and go to page 5.
2. Tap **Bookmark this page** (`reader_bookmark`) in the top bar.
3. Turn to page 6, then back to page 5.
4. Tap **Notebook** (`reader_notebook`) in the top bar, then tap the bookmark listed under "Page 5".
5. Tap **Bookmark this page** again while page 5 is showing.

**Expected result:**

- The bookmark button fills on page 5, is empty on page 6, and fills again on page 5.
- The Notebook lists the bookmark under "Page 5"; tapping it closes the Notebook and returns to page 5 with a "Back to
  page…" chip.
- Tapping the filled button removes the bookmark, and it leaves the Notebook.
- The same bookmark shows on another device signed in to the same account, as an EPUB bookmark does.

**Notes:** Bookmarks are stored with the EPUB reader's in `/api/v1/reading/annotations` (#4868, #4906), with the page
as the locator. Nothing is written into the PDF.

### JN-FB-063: Highlight text in a PDF and add a note

**Preconditions:** JN-FB-058 passes, with a PDF that has a text layer (not a scanned image).

**Steps:**

1. Open the PDF and select a sentence that runs over two lines.
2. Tap **Highlight** in the selection menu.
3. Select another passage and tap **Note**, type a note, and tap **Save**.
4. Tap the first highlight; in the menu, pick green, then tap **Note** and add a note.
5. Pinch to zoom in, then open the **Aa** panel and turn **Trim margins** on and choose the **Dark** page color.
6. Tap **Notebook** (`reader_notebook`), then **Copy all**, and **Save to Files** into a folder.
7. Tap the second highlight and tap **Remove**.

**Expected result:**

- Each highlight covers exactly the selected words on every line, in the last color chosen (yellow at first).
- Tapping a highlight opens the highlight menu with the four colors, **Note**, **Copy** and **Remove**; recoloring and
  notes take effect at once.
- Zoomed in, with margins trimmed and on a dark page, the highlights stay on the same words, drawn in the dark
  reader palette's colors.
- The Notebook lists both highlights under their page with their notes; Copy all and Save to Files produce the same
  Markdown as an EPUB's notebook, saved as "<file name> - notes.md".
- Removing a highlight takes it off the page and out of the Notebook, on this and other devices.
- A selection that spans two pages becomes one highlight on each page, with the note on the first.

**Notes:** A highlight's locator holds the page, the character range in pdfrx's page text, and its lines as fractions
of the page, so it draws over pdfrx's pages at any zoom, layout or margin trim (#4906). Highlights the PDF itself
carries are shown as the PDF draws them and are not imported. The highlight colors follow the page color (#4904).

---

### JN-FB-064: Publish a folder as a website

**Preconditions:** User owns the folder `My Blog`, which holds `index.html`, `cat.jpg` and a folder `notes` with no
`index.html`.

**Steps:**

1. Open **Share…** on `My Blog`, then **Manage access**, and turn on **Publish as a website**.
2. Copy the address under the switch and open it in a private browser window, with no Quark session.
3. Add `notes/` to the address.
4. Rename `My Blog` to `Journal` and reload the private window.
5. Open **Share…** on `Journal`, turn **Publish as a website** off, and reload the private window.

**Expected result:**

- The address ends in `/sites/my-blog/` and shows `index.html` without asking for a sign-in.
- `notes/` lists the files in the folder.
- After the rename the same address still works. After step 5 it answers "404 page not found".

**Notes:**

- The switch is offered on folders only, to an owner or an admin. A home, a group's folder and the `users` and `groups`
  folders are refused.
- Names starting with a dot, photos in anyone's private collection and links out of the folder are neither listed nor
  served. Moving the folder to the trash takes the site down; restoring it brings the site back.
- Pages run in a sandbox with an origin of their own, so they can't use `localStorage` or cookies.

---

### JN-FB-065: Share a file or folder with an expiring link

**Preconditions:** User owns a file `beach.jpg` or folder `Summer Photos`.

**Steps:**

1. Open **Share…** on `beach.jpg`, then **Manage access**, and scroll to **Share link**.
2. Leave **Link expires after** on **7 days** (or pick **1 day**, **30 days**, or **Never**), optionally enter a password, and tap **Create link**.
3. Copy the link and open it in a private browser window with no Quark session.
4. Once the link has passed its expiry time, open the same link again in a private window.
5. In the Share sheet, open the **Renew** / **Extend** menu on the link and pick **30 days**, then open the link again.
6. Tap **Remove** on the link, confirm **Remove**, and reload the private window.

**Expected result:**

- Step 2 creates a link at `/s/<token>` expiring in 7 days by default and lists it under **Share link** with its expiry status and **Copy**, **Extend**, and **Remove** controls.
- Step 3 downloads the file (or a `.zip` archive for a folder) without asking for a Quark sign-in. When a password was set, the browser shows a plain password prompt first.
- Step 4 answers `410 Gone` with a plain message ("This link has expired") and returns no file data.
- Step 5 revives the link with a new 30-day expiry so it works again immediately.
- Step 6 revokes the link immediately; reloading the private window answers `404 Not Found`.

**Notes:**

- Only an owner of the item or an admin can create a link. Whole drives, home roots, group roots, `users`, `groups`, and items in the trash are refused.
- Private photos are never served through a share link (individually or inside a shared folder's `.zip`), and photo GPS location metadata is stripped on download.
- Moving or renaming the item keeps the link pointing at it; deleting the item permanently removes the link.
- Expired links stay listed (answering `410 Gone` and renewable) for 30 days before hourly cleanup removes them permanently. Every create, extend, remove, or cleanup publishes `share_links_changed`.

---

### JN-FB-067: Send a file or folder to someone outside the Quark

**Preconditions:** User can view a file or folder in Files.

**Steps:**

1. Open **Share…** on a video, and tap **Send with another app**.
2. Pick an app in the system share menu, such as Messages or email, and send.
3. Do the same with a folder.

**Expected result:**

- The other app gets the video itself, under its own name, and not a link. The person receiving it needs no Quark.
- The folder goes out as `<name>.zip`.
- The same sheet opens from the file itself: **Share** is in the bar of an open document, spreadsheet, presentation,
  Office, text, code, SVG or 3D file, and under **More** for a book, a PDF, a video, a song, and a document or
  spreadsheet on a phone. An editor saves unsaved edits first, and does not share when that fails.
- With several items selected in Files or Photos, **Share** gets them ready one after another and opens the system
  share menu by itself. The other app gets separate files, not a zip; a folder still goes as a zip, and a Quark file as
  a PDF, Word, Excel or PowerPoint file. Cancel stops all of them. On Linux they are all on the clipboard. A browser
  with no share menu saves plain files as one zip, and a selection with a folder or a Quark file one by one.
- Someone who can only view the item can send it too, since they can already download it.
- A Quark document goes out as a PDF, a spreadsheet as an Excel file and a presentation as a PowerPoint file, since
  nothing but Quark opens the files it stores. A small **As PDF** chip under the button says which, and changes it to
  "Quark file, to open in another Quark", or for a document to Word. Every other file goes out as it is, with no chip.
- A document with characters a PDF cannot show (Chinese, Japanese, Korean, Arabic, Hebrew, Hindi or Thai, say) goes out
  as Word, and the sheet says why. Picking **PDF** still works, with the line "Some characters won't show in the PDF."
  Emoji come out in black and white in a PDF.
- For a file of 10 MiB or less, the system share menu opens right away: the app fetches the file when the sheet opens.
- A bigger file shows how far along it is on the button ("Getting it ready… 42%"), with **Cancel** beside it. Cancel
  stops the download, leaves nothing on the device, and puts the button back.
- The rest is as for a photo (JN-PH-072): the line about a location that cannot be removed, and a failure shown in the
  sheet.
- In a phone's browser, over HTTPS, the browser's own share menu opens. After a long fetch the button turns into
  **Choose an app** and wants one more tap, because a browser opens the menu only shortly after one. A file type the
  browser refuses, or a file over 100 MiB, is saved to the device instead, and the sheet says to attach it from there.
- In the Linux app the button reads **Copy it to send**. The file is then on the clipboard, and pasting into an email or
  a chat attaches the file itself, never its path. One that cannot be copied is saved instead.
- In a browser with no share menu for files (most computer browsers, and any browser over plain HTTP), the button reads
  **Save a copy to send** and saves the file.

---

### JN-FB-066: Mount Quark as a network drive

**Preconditions:** Logged in (JN-AUTH-002) to an account granted the Files app. An admin has turned **Network drive** on in Settings › Apps, and the user has added a device password there (**Can view and change files** or **View only**) for the device they are connecting (JN-ST-054). The device is on the home Wi-Fi (or connected via Quark remote access).

**Steps:**

1. Open Settings › Apps and scroll to **Connect a computer or phone** under **Network drive**. Note your Quark **username**, the one-time **device password**, and the **Server address** (`https://<quark>/dav/files/` for all accessible folders, `https://<quark>/dav/files/users/<username>/` for your personal folder only, or `https://<quark>/dav/drives/<serial>/` for an attached USB drive).
2. **On a Mac (Finder):**
   1. Open **Finder**, click **Go** in the top menu bar, and choose **Connect to Server…** (or press **⌘K**).
   2. Paste the **Server address** and click **Connect**.
   3. On first connection, click **Continue** to trust your Quark's certificate.
   4. Choose **Registered User**, enter your Quark **username** and the **device password**, check **Remember this password in my keychain**, and click **Connect**.
3. **On Windows (File Explorer):**
   1. Trust your Quark's certificate on this PC (Windows File Explorer requires a trusted certificate and does not show a first-use prompt for self-signed certificates).
   2. Open **File Explorer**, select **This PC**, and click **Map network drive**.
   3. Pick a drive letter (for example `Q:`), paste the **Server address**, check **Connect using different credentials**, and click **Finish**.
   4. Enter your Quark **username** and the **device password**, check **Remember my credentials**, and confirm.
4. **On Android (file apps such as Material Files or DAVx5):**
   1. Install a file app with network-drive support (such as **Material Files** or **DAVx5**).
   2. Open the app's menu, tap **Add storage**, and choose **WebDAV server** (making sure **HTTPS** is selected).
   3. Paste the **Server address**, enter your Quark **username** and the **device password**, and tap **Save**.
   4. On first connection, tap **Trust** when prompted to accept your Quark's certificate.
5. Browse folders, open a file, save a new or edited file, rename or move a file, and delete a file from the mounted drive.
6. Remove that device's password in Settings › Apps when the device is no longer needed (JN-ST-054).

**Expected result:**

- The mounted drive shows the exact folders and files the account can access in the Quark Files app — another household member's private folders, locked private photos, the Vault, and Quark internal directories are never visible or reachable.
- Opening, saving, renaming, and moving files streams directly without buffering whole files in memory and updates open Quark app views live.
- Deleting a file from the mounted drive moves it to Quark's **Trash**, where it can be restored from the app, instead of deleting it permanently.
- A read-only device password allows browsing and opening files while refusing edits, uploads, moves, and deletes.
- Revoking a device password cuts off that computer or phone immediately without locking the account out of the Quark app or affecting other devices.

**Notes:**

- Plain `http://` connections over the network are refused (`403`) with no password prompt; use `https://`.
- Account passwords, auth keys, session cookies, and Bearer tokens are never accepted on `/dav/` — only per-device passwords.
- Windows File Explorer caps individual network-drive downloads at 50 MB by default (`FileSizeLimitInBytes`); for larger transfers or flaky connections, use the Quark app.
- Desktop metadata sidecars (`._*`, `.DS_Store`, `desktop.ini`, `Thumbs.db`) are stored cleanly for Finder and File Explorer without triggering unnecessary app refresh events.

---

### JN-FB-068: Upload a folder

**Preconditions:** User is logged in on web or desktop (JN-AUTH-002). Two folders are available on the client device:
one with 2,000 files or fewer, and one with more than 2,000 files (for example 51,204 photos and PDFs across nested
subfolders).

**Steps:**

1. Navigate to `/files` (or any subfolder).
2. Open **Upload** and choose **Folder** (or drag the smaller folder onto the file browser on web, JN-FB-007), then
   select the folder of 2,000 files or fewer.
3. Once that upload finishes, open **Upload** › **Folder** again (or drop the larger folder) and select the folder of
   more than 2,000 files.
4. Dismiss the confirmation dialog with **Cancel**.
5. Select the large folder again, confirm **Upload**, watch the upload chip in the top bar, and tap **Upload** ›
   **Cancel upload** partway through.

**Expected result:**

- In step 2, the upload begins right away with no confirmation dialog, preserving every file's nested folder structure
  on the target storage device (JN-FB-006).
- In step 3, before any file is sent, a confirmation dialog asks **Upload 51,204 files?** and notes that it can take
  several hours and can be canceled at any time.
- In step 4, **Cancel** closes the dialog and uploads nothing.
- In step 5, **Upload** queues every file and the top bar upload chip counts progress against the real total
  (`44/51204`).
- **Cancel upload** drops the remaining queued files and shows a final report naming how many uploaded and how many
  were not attempted.
- Files are read and streamed only as each file's turn comes, never buffered all at once when the folder is picked or
  dropped.
- Nothing is dropped silently: any folder nested deeper than 16 levels, unreadable entry, or file past the 200,000-file
  ceiling is counted in a message before or at the start of the upload (inside the confirmation dialog when one opens,
  or in a notice as the upload starts) and repeated in the final upload report.

**Notes:** Mobile clients do not offer a folder picker; iOS offers **Photos** alongside **Files** instead (JN-FB-026).
