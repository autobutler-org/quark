# Docs Journeys

Covers the Docs page (`/docs`), the document editor for `.qdoc` files, and the read-only document viewer (`/document/<path>`) for office text documents.

---

### JN-DOC-001: Browse documents list

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/docs`.

**Expected result:**

- A list of `.qdoc` files stored on the quark is displayed.
- Empty state is shown if no documents exist.

---

### JN-DOC-002: Open an existing document

**Preconditions:** At least one `.qdoc` file exists in Files.

**Steps:**

1. Navigate to `/docs`.
2. Tap a document in the list.

**Expected result:**

- Document editor opens (`DocumentEditorPage`) with the file contents rendered.
- URL updates to `/docs/<path-to-file>?from=/docs`.
- The editor's back arrow, or a system back, returns to the Docs list. A document opened from Files returns to its
  folder, as a deep link does (#2403). The list keeps its search and scroll position, and shows what changed: a new
  document, a new name (#5728).

---

### JN-DOC-003: Create a new document

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/docs`.
2. Tap the **New document** FAB or button.
3. Enter a filename/title.
4. Confirm.

**Expected result:**

- New `.qdoc` file is created on the quark.
- Editor opens for the new file.

---

### JN-DOC-004: Edit and save a document

**Preconditions:** A document is open in the editor (JN-DOC-002 or JN-DOC-003).

**Steps:**

1. Make changes to the document content.
2. Trigger save (explicit save button, or autosave).

**Expected result:**

- Double-clicking a word selects it, and dragging on from that double-click selects by whole words, both ways and across
  paragraphs. An ordinary drag selects by letter (#5716).
- Changes are persisted to the quark.
- Re-opening the document shows the saved content.
- The status bar on a wide screen, and the line under the name on a phone, say where the document stands: **Unsaved**
  after an edit, **Saving**, then **Saved**. In reading mode a saved document reads **Read-only**.
- An edit made while a save is on its way stays **Unsaved** and is saved next.

---

### JN-DOC-005: Deep-link directly to a document

**Preconditions:** A `.qdoc` file exists at `reports/q1.qdoc`.

**Steps:**

1. Navigate directly to `/docs/reports/q1.qdoc`.

**Expected result:**

- Document editor opens with the correct file.
- No intermediate navigation step required.

---

### JN-DOC-006: Open document from a specific storage device

**Preconditions:** Multiple devices are connected. A document exists on a non-default device.

**Steps:**

1. Navigate to `/docs/<path>?serial=<device-serial>`.

**Expected result:**

- Editor opens the file from the specified device.

---

### JN-DOC-007: Read a Word, OpenDocument, or RTF document and open it as a Quark doc

**Preconditions:** User is logged in with the Files app grant, and a `.docx`, `.docm`, `.odt`, or `.rtf` file exists on the quark.

**Steps:**

1. Tap the document in Files, or navigate directly to `/document/<path>` (or `/view/<path>`, which redirects there).
2. Scroll through headings, paragraphs, lists, tables, and embedded images; tap a web or `mailto:` link.
3. Tap **Properties** (the info icon button) in the app bar.
4. Close the sheet and tap **Open as Quark doc** in the app bar (when the account holds the Docs app grant).
5. Tap **Download** in the app bar.

**Expected result:**

- The read-only document viewer (`DocumentViewerPage`) opens at `/document/<path>` (keeping `?serial=<device-serial>` for another drive) and renders headings, styled runs, lists, tables, and embedded images streamed via `GET /api/v1/previews/document` and `GET /api/v1/previews/part`.
- `http`, `https`, and `mailto` links open outside the app; other link schemes do nothing.
- **Properties** opens a bottom sheet showing saved metadata from `GET /api/v1/previews/properties` (such as title, author, subject, dates, saved page count, and application) with the viewer's parsed word and character counts taking precedence, labeled "Counts from this preview.". If loading fails, a plain error message and **Retry** are shown.
- **Open as Quark doc** writes a sibling `<name>.qdoc` without modifying the original and opens it in the editor (back returns to `/document/<path>`). If that `.qdoc` already exists, a dialog offers **Open existing**, **Replace**, or **Cancel**; if anything was left out or truncated, a summary dialog offers **Open** or **Not now** first.
- **Download** saves the original file.

**Notes:**

- **Open as Quark doc** is hidden when the account does not hold the Docs app grant.
- Macros in `.docm` files are never opened, and external linked images are never fetched.
- See JN-FB-050 and JN-FB-059 for how Files routes office formats to their viewers.

---

### JN-DOC-008: A document save fails

**Preconditions:** A document is open for editing (JN-DOC-004) with auto-save on.

**Steps:**

1. Take the Quark off the network and type in the document.
2. Bring the Quark back.
3. Open a document in a folder you may read but not change, and type in it.
4. Tap **Save** (on a phone, **More** > **Save now**).

**Expected result:**

- With the Quark away, the status reads **Waiting for Quark** and stays. The save tries again by itself, waiting longer
  between tries up to a minute, and at once when the app reaches the Quark again. It then reads **Saved**, with
  everything typed in the meantime.
- When the Quark refuses the save (no permission, too large, signed out, or the folder or drive is gone), the status
  reads **Couldn't save**. It stays, and nothing tries again, until the user saves.
- Auto-save shows no passing message. On a wide screen, hovering the status says why the save failed; a save the user
  asks for also says why in a message.
- Screen readers announce **Waiting for Quark** and **Couldn't save** when they appear.

**Notes:**

- With auto-save off, only a save the user asked for (**Save**, **Done**, or renaming) is retried, with the text it had
  when they asked. Later edits stay **Unsaved**.
- After **Done**, a save that did not land keeps its status and **Save** instead of **Read-only**.
- Nothing is retried while "Leave without saving?" is open. Leaving drops the retry.

---

### JN-DOC-009: Unsaved edits leave a device with their account or Quark

**Preconditions:** A phone or desktop app holds a draft: unsaved edits to a document, kept on the device until the
save lands (JN-DOC-010). A second account exists on the same Quark.

**Steps:**

1. Sign out, then sign in again with the same account.
2. With a new draft, let the session expire (for example, revoke it from another device), then sign in with the same
   account.
3. With the session expired again, sign in with the second account.
4. With a new draft, remove the Quark from Backend hosts.

**Expected result:**

- After step 1 the draft is gone.
- After step 2 the draft is still there. The user did not choose to sign out, and the edits have not been saved.
- After step 3 the first account's draft is gone, and it stays gone when that account signs in again.
- After step 4 every account's drafts for that Quark are gone, whether or not anyone was signed in.

**Notes:**

- Drafts are encrypted files under a random key per Quark and account, kept in the platform keystore and deleted
  before the files. File names are hashes. Drafts are kept out of device backups.
- A draft is kept for 30 days. One document's draft is at most 10 MiB and all of them together 50 MiB; the oldest go
  first.
- Deleting the account erases its drafts too. Switching between saved Quarks erases nothing.
- Drafts follow a Quark whose `.local` name changed, and one whose address is edited when its Quark ID is pinned and
  unchanged. Any other change of address erases them.
- A damaged draft is deleted and treated as no draft. When the keystore cannot be read the draft is left for later.
- The web app keeps drafts in memory only, and never writes document text to browser storage.

---

### JN-DOC-010: Get unsaved edits back after the app closed

**Preconditions:** A phone or desktop app has a document open for editing (JN-DOC-004), and the Quark is off the network.

**Steps:**

1. Type in the document, then close the app, or let the system close it.
2. Bring the Quark back and open the document again.
3. Tap **Restore**.
4. Repeat steps 1 and 2, and tap **Discard**.
5. Type again with the Quark away, go back, and tap **Leave**. Open the document again once the Quark is back.

**Expected result:**

- After step 2 the document loads, and **Restore unsaved edits?** says when the edits were made. It waits for an answer.
- After step 3 the document holds the edits and is open for editing. They count as unsaved: auto-save sends them, and with
  auto-save off they stay **Unsaved** until the user saves.
- After step 4 the document is as it is on the Quark, and the edits are gone.
- After step 5 nothing is offered. **Leave** gives the edits up.

**Notes:**

- The draft is written within a second of an edit, and at once when the app goes to the background or the document closes
  without **Leave**, such as when another file is picked in the Files split view. Keeping a draft is not a save, so it
  happens with auto-save off too.
- The draft is removed once a save lands with nothing newer unsaved. A draft that says the same as the document on the
  Quark is removed without asking.
- Renaming or moving the document in the app takes its draft along. A draft does not follow a document inside a folder
  that is renamed or moved while the document is closed, or a document renamed on another device.
- Restored edits go through the same check as any others when the document changed in the meantime (JN-DOC-011).
- The web app keeps drafts in memory only, so they last until the tab closes.
- With the Quark away, opening the document shows the usual error and offers nothing. The draft waits.

---

### JN-DOC-011: A document changed or went away while it was being edited

**Preconditions:** The same document is open for editing on two devices (JN-DOC-004), with auto-save on.

**Steps:**

1. Change the document on the second device and let it save. Then type in it on the first.
2. Tap **Decide later**, type some more, then tap **Save** (on a phone, **More** > **Save now**).
3. Tap **Keep mine as a copy**.
4. Repeat step 1, and tap **Use newer version**.
5. Delete the document on the second device. Type in it on the first, and tap **Save as new file**.

**Expected result:**

- After step 1 the first device asks, under **This document changed elsewhere**. The document on the Quark still holds the
  second device's version.
- After step 2 the status reads **Changed elsewhere** and stays, and nothing is saved while the user types. **Save** brings
  the question back.
- After step 3 the edits are in a new document beside the original, named like "Budget (my copy)", or the next free name.
  The editor goes on in that copy, and the original is untouched.
- After step 4 the editor shows the second device's version, and the edits are gone.
- After step 5 the question reads **This document was deleted or moved**, and the status **Document is gone**. The edits
  land in the same folder under the document's name, or the next free one if something took it.

**Notes:**

- No save replaces a copy its edits did not start from: not auto-save, **Save**, **Done**, the save before a rename, or
  edits restored from a draft (JN-DOC-010).
- Closing the question decides later. The edits stay in the editor and in the draft.
- **Use newer version** gives the edits up only once the newer version has been read. If it can't be, the edits stay.
- A save that reached the Quark while its answer got lost is not a conflict, and is not asked about. That holds while the
  document stays open.
- Going back with unsaved edits asks "Leave without saving?" first.
- Restoring a version of the document shown in the Files split view (JN-FB-046) opens it afresh. Edits that were not saved
  are offered back.
- An unplugged drive reads **Couldn't save** (JN-DOC-008), not **Document is gone**.

---

### JN-DOC-012: Download a document as Word

**Preconditions:** A document is open in the editor (JN-DOC-002) with headings, a list and some bold text.

**Steps:**

1. Type something, and before it saves, open **More** and tap **Download as Word**.
2. Open the file that was saved in Word, Google Docs, Pages or LibreOffice.
3. Back in Quark, tap **Change** in the message and pick **PDF**.
4. Open **More** again, and download the document again.
5. Open **More**, tap **Other formats…** under the Download row, and pick **Plain text**.

**Expected result:**

- The **More** sheet names what Download saves: **Download as Word** until another format is picked. **Other formats…**
  sits right under it, and both fit a 360 dp phone with their full tap targets.
- Step 1 saves the document first, then a Word file named after it (`Trip.qdoc` saves as `Trip.docx`), with no question
  about the format. The message reads **Saved as Word**. If the edits cannot be saved, it says so and downloads nothing,
  and when the Quark cannot be reached **Change** still offers **PDF**.
- Step 2 shows what was on screen: headings, bold, italic, underline, strikethrough, colors, sizes, links, alignment,
  quotes, code, and bulleted, numbered and checked lists with their nesting.
- Step 3 saves it again as a PDF, built on this device from what is on screen without needing the Quark (#6036).
  **Plain text**, **Markdown**, **Web page** and the Quark file are offered too (#6095). Markdown keeps headings, bold,
  italic, strikethrough, code, quotes, lists and links; a web page is one `.html` file that opens in any browser with
  nothing else to fetch, and keeps colors and alignment too. A Quark too old for Markdown or a web page says it may
  need an update, with **Change** still offered. If the document has characters a PDF cannot show, such as Chinese
  or Arabic, the message says so, and **Change** goes back to Word. Printing one says so too.
- Step 4's row reads **Download as PDF**, and it saves a PDF straight away: the choice is remembered on this device for
  documents (JN-FB-008).
- Step 5 lists Word, PDF, Plain text and "Quark file, to open in another Quark", with PDF checked. Tapping **Plain
  text** saves unsaved edits first, as Word does, then saves `Trip.txt`, and the row reads **Download as Plain text**
  from then on. Closing the list saves nothing.
- Someone who can only view the document can download it.
