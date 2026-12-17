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

---

### JN-BK-008: Continue a book from the shelf

**Preconditions:** JN-BK-001 passes. The user has opened at least one book and not finished it.

**Steps:**

1. Open `/books`.
2. On a wide screen, tap the arrows beside **Continue reading**; on a phone, swipe the row sideways.
3. Tap a book on the shelf.

**Expected result:**

- A **Continue reading** row sits above the books, holding the books the user has opened and not finished, the one
  read most recently first, at most ten. Each has a large cover, its title and author, and how far along it is
  ("45% read").
- The row scrolls with the rest of the page, in the grid and the list alike, whatever order the books are in.
- A wide screen shows back and forward arrows beside the heading; each is greyed out at its end of the row. With
  reduced motion on, the arrows jump rather than glide.
- Tapping a book opens it as JN-BK-002 does.
- With no book in progress the row is not there at all.

**Notes:** The shelf comes from the same `GET /api/v0/books` listing, which carries each book's `lastRead`. The row
is `book_shelf`, the arrows `book_shelf_back` and `book_shelf_forward`, each book `book_shelf_tile_<id>` and its
menu button `book_shelf_menu_<id>`, where `<id>` is the id `book_tile_` uses. Opening the book where the user
stopped comes with the reader (#4849).

---

### JN-BK-009: Mark a book finished

**Preconditions:** JN-BK-001 passes, with a book that is not finished.

**Steps:**

1. On `/books`, tap a book's three-dot button, or press and hold the book.
2. Choose **Mark as finished**.

**Expected result:**

- The book's cover shows a check, and the list row reads "Finished".
- The book leaves the Continue reading shelf (JN-BK-008).
- A finished book's menu no longer offers **Mark as finished**, only **Mark as unread**.

**Notes:** This is `PUT /api/v0/reading/finished` with `finished: true`; the user's place in the book is kept. The
three-dot button is `book_menu_<id>` (`book_shelf_menu_<id>` on the shelf) and the entry
`book_mark_finished_<id>`. A book never opened offers only **Mark as finished**.

---

### JN-BK-010: Mark a book unread

**Preconditions:** JN-BK-001 passes, with a book that is started or finished.

**Steps:**

1. On `/books`, tap the book's three-dot button, or press and hold the book.
2. Choose **Mark as unread**.
3. Read the question, and tap **Mark as unread**. Repeat with **Cancel** instead.

**Expected result:**

- A question asks "Mark "<title>" as unread?" and says "This forgets where you stopped reading."
- **Mark as unread** clears the check and the progress bar, and takes the book off the Continue reading shelf. The
  next time it is opened it starts at the beginning.
- **Cancel** changes nothing.
- If the Quark refuses, a message reads "Couldn't mark the book unread." and nothing changes.

**Notes:** This is `PUT /api/v0/reading/finished` with `finished: false`, which forgets the user's place in the
book; bookmarks and notes are kept. The entry is `book_mark_unread_<id>`; the question's buttons are
`book_unread_confirm` and `book_unread_cancel`.

---

### JN-BK-011: Search the books

**Preconditions:** JN-BK-001 passes, with several books by different authors.

**Steps:**

1. On `/books`, type part of a book's title, an author's name or a series into **Search by title, author or
   series**, under the app bar.
2. Clear the field with its **×** button.
3. Type something no book matches.

**Expected result:**

- After step 1, shortly after typing pauses, only the books whose title, authors or series contain the words show,
  whatever their case, in the order picked (JN-BK-007). The Continue reading shelf steps aside while searching.
- After step 2 every book shows again, with the shelf.
- After step 3 the page reads "No books match", with **Clear search and filters**, which empties the field, turns
  every filter off and shows every book.
- The search is kept while Books is open, and starts empty when Books is opened again.

**Notes:** The Quark does the searching, `GET /api/v0/books?q=<words>`, so it covers the whole library, not just
the books already on screen. One request goes out once typing has paused for 300 ms; a newer search replaces one
still on its way. The field is `books_search`, its clear button `books_search_clear`, and the no-match button
`books_clear_filters`.

---

### JN-BK-012: Filter the books by how far the user has read

**Preconditions:** JN-BK-001 passes, with a book never opened, one started and one finished.

**Steps:**

1. On `/books`, tap **Unread**, then **Reading**, then **Finished**, then **All**, in the row of chips under the
   search field.
2. With **Reading** picked, type a search (JN-BK-011) and change the order (JN-BK-007).

**Expected result:**

- **Unread** shows only the books never opened, **Reading** the ones started and not finished, **Finished** the
  finished ones, and **All** every book. The picked chip is tinted.
- The Continue reading shelf steps aside while any chip but **All** is picked.
- In step 2 the chip, the search and the order all apply together.
- On a phone the chips wrap onto a second line rather than running off the screen, and each is easy to tap.
- The chip is kept while Books is open, and is back to **All** when Books is opened again.

**Notes:** This is `GET /api/v0/books?status=unread|reading|finished`. The chips are `book_filter_all`,
`book_filter_unread`, `book_filter_reading` and `book_filter_finished`.

---

### JN-BK-013: Show only books or only PDFs

**Preconditions:** JN-BK-001 passes, with at least one `.epub` and one `.pdf`.

**Steps:**

1. On `/books`, tap **More filters** at the end of the chips.
2. Choose **PDFs**. Open the menu again and choose **Books**, then **All kinds**.

**Expected result:**

- The menu offers **All kinds**, **Books** and **PDFs**, with a check beside the current one.
- **PDFs** shows only PDF files and **Books** only EPUB books; **All kinds** shows both.
- While a kind is picked the chip reads **More filters (1)** and is tinted.

**Notes:** This is `GET /api/v0/books?format=pdf|epub`. The chip is `book_filter_more` and the entries
`book_filter_kind_all`, `book_filter_kind_epub` and `book_filter_kind_pdf`. Comics join this menu when Books
reads them.

---

### JN-BK-014: Show the books on one drive

**Preconditions:** JN-BK-001 passes, with books on the internal drive and on an attached USB drive.

**Steps:**

1. On `/books`, tap **More filters**.
2. Under the kinds, choose the USB drive by its name. Open the menu again and choose **All drives**.

**Expected result:**

- The menu lists **All drives**, **Built-in storage** and each attached drive with books on it. With every book on
  one drive, the menu offers no drive at all.
- Choosing a drive shows only the books on it, at once, and the chip counts it as on. **All drives** shows every
  book again.

**Notes:** The Quark's listing has no drive filter; the page narrows the whole library it already fetched. The
entries are `book_filter_drive_all`, `book_filter_drive_internal` for the internal drive and
`book_filter_drive_<serial>` for another.
