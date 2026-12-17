# Books Journeys

Covers the Books page (`/books`): every PDF and EPUB the Quark holds, as a grid of covers or a list, in the order
the reader picks, each opening in the file viewer Files uses (#1678, #4889).

---

### JN-BK-001: Browse books

**Preconditions:** User is logged in. At least one `.pdf` or `.epub` exists somewhere in Files.

**Steps:**

1. Open the drawer and tap **Books**, or navigate to `/books`.

**Expected result:**

- Every `.pdf` and `.epub` the user can read shows as a grid of covers, whatever folder it is in and whichever
  drive it is on, the internal drive and each attached drive.
- Each cover has the book's title and its authors under it. A book with no title of its own is called by its file
  name.
- A book with no cover image shows a drawn cover instead: its title and author on a plain board, tinted by a color
  picked from the title, so the same book always looks the same.
- A book the user has started has a thin progress bar along the bottom of its cover; a finished book has a check
  in the corner instead. A PDF wears a small **PDF** badge.
- A phone shows two covers to a row; a wider screen shows more, up to eight.
- On first visit the books are in **Recently read** order (JN-BK-007).
- The app bar's refresh button, beside the brand button, fetches the books again. A phone, whose bar has no
  refresh button, pulls the grid down instead.

**Notes:** The listing is `GET /api/v0/books?sort=<order>`. A file the user cannot read is left out, per drive.
The cover image is the book's thumbnail (`GET /api/v0/thumbnails/<path>`, #4888), asked for only when the book
index recorded a cover. Book tiles keep the keys the old rows had, in the grid and the list alike: a book on the
internal drive is `book_tile_<path>`, and one on another drive `book_tile_<serial>_<path>`. On the cover,
`book_cover_placeholder` is the drawn board, `book_cover_progress` the bar, `book_cover_finished` the check, and
`book_cover_pdf` the badge.

---

### JN-BK-002: Open a book

**Preconditions:** JN-BK-001 passes.

**Steps:**

1. On `/books`, tap a book.
2. Close the viewer with its back button.

**Expected result:**

- The book opens at its `/view/<path>` URL (JN-FB-043), on the drive it is on, from the grid or the list: a `.pdf` in the PDF viewer
  (JN-FB-045), an `.epub` in the generic viewer (JN-FB-019), which offers **Download** and, off web, **Open with…**.
- Closing the viewer returns to `/books`, not to the book's folder in Files.

**Notes:** The viewer's URL carries `?from=/books`, and `?serial=` when the book is on an attached drive. Opened
without `from` — from Files, a pasted link — the viewer closes into the book's folder as before.

---

### JN-BK-003: No books yet

**Preconditions:** User is logged in. No `.pdf` or `.epub` exists in Files.

**Steps:**

1. Navigate to `/books`.

**Expected result:**

- An empty state reads "No books yet", with "PDF and EPUB files you add to Files show up here." under it.

---

### JN-BK-004: The book list fails to load

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/books` while the Quark answers the listing with an error.
2. Tap **Retry**.

**Expected result:**

- The page reads "Couldn't load your books." with a **Retry** button, and never shows the Quark's raw error.
- With the Quark unreachable, the disconnected view shows instead, as on Slides.
- Retry fetches the list again.

---

### JN-BK-005: An added PDF shows up

**Preconditions:** User is logged in. Auto-refresh may be off.

**Steps:**

1. Add a `.pdf` or `.epub` in Files, on the internal drive or an attached drive.
2. Open `/books`, or stay there if it is already open.

**Expected result:**

- The file appears in the list without waiting for the next poll and without a manual refresh, including when
  auto-refresh is off.
- Tapping it opens that file on the drive it was added to (JN-BK-002).

**Notes:** An upload, move, delete or restore anywhere in Files refreshes the list. A file the user cannot read
on that drive stays off it.

---

### JN-BK-006: Show the books as a list

**Preconditions:** JN-BK-001 passes.

**Steps:**

1. On `/books`, tap **List** in the app bar. On a phone, tap the list button (tooltip "Show as a list").
2. Leave Books, close the app or reload the page, and open `/books` again.
3. Tap **Grid**, or on a phone the covers button (tooltip "Show as covers").

**Expected result:**

- Each book is a row: a small cover, the title, the authors, and how far along the book is ("45% read",
  "Finished"). A PDF row says **PDF**.
- When the books span more than one drive, each row names its drive after the authors — "Built-in storage", or
  the USB drive's name, or "USB drive" for one without a name (#3980).
- After step 2 the books are still a list: the choice is remembered on this device.
- Step 3 brings the covers back, and that is remembered too.

**Notes:** The wide toggle is `bar_segment_grid` and `bar_segment_list`; the phone's button is
`books_view_toggle`. The view is stored on the device under `books_view`, not on the Quark, so another device keeps
its own.

---

### JN-BK-007: Sort the books

**Preconditions:** JN-BK-001 passes, with several books.

**Steps:**

1. On `/books`, tap the sort button in the app bar. It names the current order, **Recently read** at first.
2. Choose **Title**, **Author** or **Recently added**.
3. Leave Books and open it again.

**Expected result:**

- The menu offers **Recently read**, **Title**, **Author** and **Recently added**, with a check beside the current
  one.
- After step 2 the books are fetched again in that order, in the grid and the list alike. **Recently read** puts the
  book last read first, then the newest added; **Recently added** puts the newest first.
- After step 3 the chosen order is still in use: it is remembered on this device.

**Notes:** The sort button is `books_sort` and each entry `books_sort_<order>`, where the order is `recent`,
`title`, `author` or `added`, as `GET /api/v0/books?sort=` takes it. The order is stored on the device under
`books_sort`.
