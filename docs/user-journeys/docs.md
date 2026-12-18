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
  folder, as a deep link does (#2403).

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

- Changes are persisted to the quark.
- Re-opening the document shows the saved content.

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

- The read-only document viewer (`DocumentViewerPage`) opens at `/document/<path>` (keeping `?serial=<device-serial>` for another drive) and renders headings, styled runs, lists, tables, and embedded images streamed via `GET /api/v0/previews/document` and `GET /api/v0/previews/part`.
- `http`, `https`, and `mailto` links open outside the app; other link schemes do nothing.
- **Properties** opens a bottom sheet showing saved metadata from `GET /api/v0/previews/properties` (such as title, author, subject, dates, saved page count, and application) with the viewer's parsed word and character counts taking precedence, labeled "Counts from this preview.". If loading fails, a plain error message and **Retry** are shown.
- **Open as Quark doc** writes a sibling `<name>.qdoc` without modifying the original and opens it in the editor (back returns to `/document/<path>`). If that `.qdoc` already exists, a dialog offers **Open existing**, **Replace**, or **Cancel**; if anything was left out or truncated, a summary dialog offers **Open** or **Not now** first.
- **Download** saves the original file.

**Notes:**

- **Open as Quark doc** is hidden when the account does not hold the Docs app grant.
- Macros in `.docm` files are never opened, and external linked images are never fetched.
- See JN-FB-050 and JN-FB-059 for how Files routes office formats to their viewers.
