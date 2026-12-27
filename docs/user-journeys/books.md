# Books Journeys

<!-- cspell:ignore Queequeg -->

Covers the Books page (`/books`): every PDF, EPUB and audiobook (`.m4b` or one-book-per-folder audiobook) the Quark
holds, as a grid of covers or a list, in the order the reader picks (#1678, #4889, #4932), the book reader at
`/read/<path>`, where an EPUB is read (#4842) and moved around in (#4846), the audiobook player at `/listen/<path>`,
the books by author and by series (#4893), and the collections the reader makes to keep books together (#4895).

The page has six tabs with their own URLs: **Library** (`/books/library`), which `/books` opens, **Authors**
(`/books/authors`), **Series** (`/books/series`), **Collections** (`/books/collections`), **Notes** (`/books/notes`,
#5454), and **Insights** (`/books/insights`, #4918). An unknown tab opens the Library, keeping anything after `?`. Each author has a page at
`/books/authors/<name>`, each series at `/books/series/<name>`, and each collection at `/books/collections/<id>`.

---

### JN-BK-001: Browse books

**Preconditions:** User is logged in. At least one `.pdf` or `.epub` exists somewhere in Files.

**Steps:**

1. Open the drawer and tap **Books**, or navigate to `/books`.

**Expected result:**

- Every `.pdf`, `.epub` and audiobook (`.m4b` or audiobook folder) the user can read shows as a grid of covers,
  whatever folder it is in and whichever drive it is on, the internal drive and each attached drive.
- Files a computer backed up, in **Computer backup** in someone's home on any drive, are left out. They still show in
  Files and search. Moving a book out of that folder adds it to Books, and moving one in removes it.
- Each cover has the book's title and its authors under it. A book with no title of its own is called by its file or
  folder name.
- A book with no cover image shows a drawn cover instead: its title and author on a plain board, tinted by a color
  picked from the title, so the same book always looks the same.
- A book the user has started has a thin progress bar along the bottom of its cover; a finished book has a check
  in the corner instead. A PDF wears a small **PDF** badge and an audiobook wears an **AUDIO** badge.
- Started EPUBs and PDFs appear in a **Continue reading** shelf (`book_shelf`) at the top, and started audiobooks
  appear in a separate **Continue listening** shelf (`book_listening_shelf`) beside it (#4932). **More filters**
  includes **Audiobooks** alongside **Books** and **PDFs**.
- A phone shows two covers to a row; a wider screen shows more, up to eight.
- On first visit the books are in **Recently read** order (JN-BK-007).
- The app bar's refresh button, beside the brand button, fetches the books again. A phone, whose bar has no
  refresh button, pulls the grid down instead.

**Notes:** The listing is `GET /api/v1/books?sort=<order>`. A file the user cannot read is left out, per drive.
The backup folder is `users/<name>/Computer backup`; a folder of that name anywhere else is not left out (#5586).
The cover image is the book's thumbnail (`GET /api/v1/thumbnails/<path>`, #4888), asked for only when the book
index recorded a cover. Book tiles keep the keys the old rows had, in the grid and the list alike: a book on the
internal drive is `book_tile_<path>`, and one on another drive `book_tile_<serial>_<path>`. On the cover,
`book_cover_placeholder` is the drawn board, `book_cover_progress` the bar, `book_cover_finished` the check,
`book_cover_pdf` the PDF badge, and `book_cover_audiobook` the audiobook badge.

---

### JN-BK-002: Open a book

**Preconditions:** JN-BK-001 passes.

**Steps:**

1. On `/books`, tap a book.
2. Close the viewer with its back button.

**Expected result:**

- The book opens on the drive it is on, from the grid or the list: an `.epub` in the book reader at its
  `/read/<path>` URL (JN-BK-015), a `.pdf` in the PDF viewer at its `/view/<path>` URL (JN-FB-043, JN-FB-045), and an
  audiobook in the audio player at its `/listen/<path>` URL (JN-MU-017, #4932).
- Closing the book returns to `/books`, not to the book's folder in Files. The page is where it was left, with its
  search and scroll position kept, and shows how far the book was read (#5728). The same goes for a collection's, an
  author's and a series' page.

**Notes:** Books opens `/view/<path>?from=/books`, which sends an EPUB on to `/read/<path>` with `from` kept, so
Books, Files, search results and pasted links all reach the reader the same way. The URL carries `?serial=` when
the book is on an attached drive. Opened without `from` (from a pasted link) the book closes into its folder in
Files; opened from Files, it closes back to that folder.

---

### JN-BK-003: No books yet

**Preconditions:** User is logged in. No `.pdf` or `.epub` exists in Files.

**Steps:**

1. Navigate to `/books`.

**Expected result:**

- An empty state reads "No books yet", with "Add PDF, EPUB and M4B books from this device. Books you put in Files show
  up here too." under it, and an **Add books** button below that (JN-BK-026).
- On a wide screen the bar also has an **Add books** chip; on a phone an **Add books** button floats over the page.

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
  "45% listened", "Finished"). A PDF row says **PDF** and an audiobook row says **Audiobook**.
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
`title`, `author` or `added`, as `GET /api/v1/books?sort=` takes it. The order is stored on the device under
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

**Notes:** The shelf comes from the same `GET /api/v1/books` listing, which carries each book's `lastRead`. The row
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

**Notes:** This is `PUT /api/v1/reading/finished` with `finished: true`; the user's place in the book is kept. The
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

**Notes:** This is `PUT /api/v1/reading/finished` with `finished: false`, which forgets the user's place in the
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

**Notes:** The Quark does the searching, `GET /api/v1/books?q=<words>`, so it covers the whole library, not just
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

**Notes:** This is `GET /api/v1/books?status=unread|reading|finished`. The chips are `book_filter_all`,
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

**Notes:** This is `GET /api/v1/books?format=pdf|epub`. The chip is `book_filter_more` and the entries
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

---

### JN-BK-015: Read a book

**Preconditions:** JN-BK-001 passes, with an `.epub` such as `books/treasure-island.epub`.

**Steps:**

1. Open the book from Books, from Files, from a search result, or by pasting its `/read/<path>` URL.
2. Scroll down through a chapter and into the next.
3. Reload the page, or copy the address and open it on another device.

**Expected result:**

- A loader shows while the book opens, then the first chapter, in large, well-spaced text that grows with the
  device's text size setting.
- The top bar shows a back button, the book's own title (its file name when it has none), and a **More** menu
  holding **Download** and, off web, **Open with…**.
- The chapters follow one another in one long scroll; each loads as it comes near, with a loader in its place
  meanwhile. Pictures in the book show in the text.
- A chapter that fails to load says so in its place, with a **Retry** button for that chapter.
- After step 3 the same book opens again, at the place the user left it.
- If the book cannot be opened, the page says so in plain words, such as "This drive isn't connected to your
  Quark.", with a **Retry** button, never the Quark's raw error. With the Quark unreachable, the disconnected view
  shows instead.

**Notes:** The page is `/read/<path>`, with `?serial=` for a book on an attached drive. It reads
`GET /api/v1/books/manifest`, then each chapter from `GET /api/v1/books/chapter` as it scrolls near, and keeps a
few chapters loaded besides the ones on screen. Pictures come from `GET /api/v1/books/part`. The menu button is
`book_reader_menu`, its entries `book_reader_download` and `book_reader_open_with`. An account with Books and not
Files can read the books Books lists.

---

### JN-BK-016: Pick up where you left off

**Preconditions:** JN-BK-015 passes.

**Steps:**

1. Read a book some way in, and stay on one place for a few seconds.
2. Close the book, and open it again, on this device or another one signed in to the same account.

**Expected result:**

- The book opens at the paragraph where the user stopped, not at its start.
- On Books, the book is on the Continue reading shelf (JN-BK-008) with how far along it is.
- A book never opened, or marked unread (JN-BK-010), opens at its start.

**Notes:** The place is saved through `PUT /api/v1/reading` a few seconds after the user stops scrolling
(`BookReaderConfig.saveDelay`), on close, and when the app goes to the background; never on every scroll. The locator
is the reader's own, `{"chapter":3,"block":12,"offset":40}`; progress is measured in the chapters' sizes. See
JN-BK-031, JN-BK-032 and JN-BK-033 for background saving, picking up from another device, and reading through a
dropped connection (#4849).

---

### JN-BK-017: Hide the bars to read

**Preconditions:** JN-BK-015 passes.

**Steps:**

1. With a book open, tap the middle of the page.
2. Tap the middle of the page again.

**Expected result:**

- After step 1 the top bar goes away and the book fills the screen. The text stays where it was.
- After step 2 the bar comes back, with every action in it.
- Tapping the left or right side of the page, selecting text, or scrolling does not hide or show the bar.
- With a screen reader on, the bar stays: tapping the middle does nothing, so no action is ever out of reach.

---

### JN-BK-018: A book locked by its store

**Preconditions:** A protected (DRM) `.epub`, such as one bought from an online store, is in Files.

**Steps:**

1. Open the book.
2. Tap **Download**.

**Expected result:**

- In place of pages the reader reads "This book is locked by the store it came from, so Quark can't open it." under
  a lock.
- A **Download** button saves the file to the device, so it can be read in the store's own app.
- The top bar's menu still offers **Download** and, off web, **Open with…**.

**Notes:** The manifest answers with `unreadable.code` `protected`. The button is `book_refusal_download`.

---

### JN-BK-019: A book with a fixed page design

**Preconditions:** A fixed-layout `.epub`, such as a picture book or a comic, is in Files.

**Steps:**

1. Open the book.
2. Tap **Download**, or off web **Open with…**.

**Expected result:**

- In place of pages the reader reads "This book has a fixed page design that Quark can't show yet."
- **Download** saves the file; **Open with…** hands it to another app on the device.

**Notes:** The manifest answers with `unreadable.code` `fixedLayout`. The buttons are `book_refusal_download` and
`book_refusal_open_with`. A damaged book reads "This book's file is damaged, so Quark can't open it." and one
too large to read "This book is too large for Quark to open.", each with **Download** only.

---

### JN-BK-020: See what a book is about

<!-- cspell:ignore Earthsea -->

**Preconditions:** JN-BK-001 passes, with an EPUB whose own details give a description, a publisher and a language,
which the user has started reading, kept in a folder.

**Steps:**

1. On `/books`, tap the book's three-dot button, or press and hold the book.
2. Choose **About this book**.
3. If the description ends in **More**, tap it; then tap **Less**.
4. Tap **Show in Files**.
5. Open About this book again, and tap **Continue**.

**Expected result:**

- On a phone a sheet rises from the bottom; on a wider screen a panel opens along the right edge. Either is titled
  "About this book".
- It shows the cover, the title, the authors and the series with the book's number in it ("Earthsea, book 2").
- The description reads as plain text, with no tags or symbols from the book's own formatting. A long one shows
  its first lines and **More**, which shows the rest, then **Less**.
- Under Publication: the publisher, the date and the language in words ("English").
- Under File: "EPUB book" or "PDF document" with the size, and the drive and folder it is kept in, with
  **Show in Files**.
- Under Your reading: how far the user has got ("45% read"), and the dates they started and finished it.
- A detail the book does not have is left out, and a section with none of its details is not shown. A PDF with only
  a title shows its title, its kind and size, where it is, and "Not started yet".
- The buttons read **Continue** for a started book and **Read** otherwise, then **Mark as finished** or
  **Mark as unread** as JN-BK-009 and JN-BK-010 describe, and **Download**. Marking the book from here updates the
  sheet in place.
- Someone who can change the book also sees **Edit details** (JN-BK-074).
- **Show in Files** closes the sheet and opens the book's folder in Files; **Continue** opens the book where the user
  left off.

**Notes:** The details come from `GET /api/v1/books/details`, read from the library index. The Quark removes any
markup from a book's description before storing it (#4884), and the app never shows it as a web page. A book the
Quark has not indexed yet shows what the listing holds. The menu entry is `book_about_<id>`; the sheet's parts are
`book_details_read`, `book_details_mark_finished`, `book_details_mark_unread`, `book_details_download`,
`book_details_show_in_files`, `book_details_add_to_collection` and `book_details_more`, and the wide panel
`quark_sheet_side_panel`. **Add to collection…** opens the sheet JN-BK-022 describes. Tapping an author or the
series waits for #4893.

---

### JN-BK-021: Make a collection

**Preconditions:** JN-BK-001 passes.

**Steps:**

1. On `/books`, tap the **Collections** tab.
2. Tap **New collection** in the bar (on a phone, the button with the plus; its tooltip reads "Make a new
   collection"). With no collections yet, the button in the middle of the page does the same.
3. Type `Book club` and tap **Create**.
4. Tap the way back in the bar, then make another called `book club`.

**Expected result:**

- With no collections, the tab says **No collections yet** and that the books stay where they are.
- After step 3 the collection's own page opens at `/books/collections/<id>`, titled **Book club**, reading
  **No books** with **Rename** and **Delete collection** above an empty list that says how to add a book.
- Back on the tab, **Book club** is a card with a drawn cover, its name, and **No books**. Cards are in name order,
  two to a row on a phone.
- In step 4 the dialog stays open and says a collection with that name already exists. Names are compared without
  case.

**Notes:** `POST /api/v1/books/collections`. The bar's chip is `books_new_collection`, the empty state's button
`book_collections_new_first`, and each card `book_collection_<id>`. A person keeps at most 200 collections, and a
name holds 1 to 100 characters.

---

### JN-BK-022: Add a book to a collection from its menu

**Preconditions:** JN-BK-021 passes, so **Book club** exists.

**Steps:**

1. On `/books/library`, open a book's menu (its three dots, or a long press on it) and choose **Add to
   collection…**.
2. Tap **Book club**, then tap **Done**.
3. Open the same book's menu and **Add to collection…** again. Tap **Book club** once more, then **Done**.
4. Open the **Collections** tab.

**Expected result:**

- The sheet is titled with the book's name and lists every collection with how many books it holds, with
  **New collection** at the bottom.
- After step 2, **Book club** has a check, and its count goes up by one. The sheet stays open until **Done**.
- In step 3 the sheet opens with **Book club** already checked; tapping it takes the book out again and clears the
  check.
- **New collection** asks for a name and makes a collection that holds the book, already checked.
- In step 4 the card's count matches.
- The book itself does not move: it stays in its folder in Files.

**Notes:** `POST` and `DELETE /api/v1/books/collections/{id}/books`. The checks come from
`GET /api/v1/books/collections/{id}/books` for each collection that is not empty. The menu entry is
`book_add_to_collection_<id>`; the sheet's rows are `book_collection_sheet_<id>`, then
`book_collection_sheet_new` and `book_collection_sheet_done`. The Continue reading shelf's menus offer it too.

---

### JN-BK-023: Add several books to a collection at once

**Preconditions:** JN-BK-021 passes, with at least three books in the library.

**Steps:**

1. On `/books/library` on a wide screen, tap **Select** in the bar. On a phone, open a book's menu and choose
   **Select**.
2. Tap two books (on a wide screen; a phone's first book is already picked, so tap one more).
3. Tap **Add to collection** in the bar, tap **Book club**, then **Done**.

**Expected result:**

- While selecting, every cover has a round check, the books' menus are gone, and tapping a book picks it rather
  than opening it. The bar reads how many are selected, with **Select all**, a close button, and **Add to
  collection**, which does nothing until a book is picked.
- The sheet is titled **Add 2 books to a collection**. A collection is checked only when it already holds every
  picked book.
- After **Done**, both books are in **Book club** and selecting ends.
- The close button in the bar ends selecting without adding anything. Switching to the Collections tab ends it too.

**Notes:** One `POST /api/v1/books/collections/{id}/books` carries every picked book. The bar's Select is
`books_select`, each book's menu entry `book_select_<id>`, each check `book_check_<id>`, and the bar's action
`books_selection_add_to_collection`.

---

### JN-BK-024: Inside a collection, and deleting it

**Preconditions:** JN-BK-022 passes, so **Book club** holds at least two books.

**Steps:**

1. On the **Collections** tab, tap **Book club**.
2. Change the order and switch between covers and the list (JN-BK-006, JN-BK-007).
3. Open a book's menu and choose **Remove from collection**.
4. Tap **Rename**, type `Reading group`, and tap **Rename**.
5. Tap **Delete collection**, read the question, and tap **Delete collection**.

**Expected result:**

- The page shows the collection's books in the order and view the library uses; changing either here changes it
  in the library too. **Recently added** means added to this collection. A phone's bar has room for the order but
  not the view switch, so a phone shows the view the library chose.
- Tapping a book opens it in the viewer; closing the viewer comes back to the collection.
- Step 3 takes the book out of the collection at once and lowers the count. The file stays in Files and in the
  library.
- After step 4 the title in the bar reads **Reading group**.
- Step 5 asks **Delete "Reading group"?** and says plainly that only the collection is deleted, and the books in it
  stay in the library and in Files. **Cancel** changes nothing. Confirming deletes it and goes back to the
  Collections tab, where its card is gone.
- A collection deleted on another device says **This collection is gone**, with a button back to the Collections
  tab.

**Notes:** `GET /api/v1/books/collections/{id}/books` sends the books oldest added first; the page sorts them.
`PATCH` and `DELETE /api/v1/books/collections/{id}` rename and delete. The keys are `book_collection_back`,
`book_collection_rename`, `book_collection_delete`, `book_collection_delete_confirm`,
`book_collection_delete_cancel`, `book_remove_from_collection_<id>`, and `book_collection_missing_back`.

---

### JN-BK-025: Make the text larger or bolder

**Preconditions:** JN-BK-015 passes.

**Steps:**

1. Tap the **Aa** button, "Text and page", in the reader's top bar.
2. Tap **A+** or **A−**, or drag the slider between them.
3. Tap one of the four **Aa** buttons under **Boldness**.
4. Close the panel, open another book, and tap **Aa** again.
5. Tap **Reset to defaults**, then **Reset**.

**Expected result:**

- On a phone the panel rises from the bottom and never takes more than half the screen; on a wider screen it opens
  at the side. The page stays in view beside it.
- Each tap moves the text one size, out of thirteen, from small to very large print. The page re-lays out as the
  size changes and the paragraph at the top of the screen stays there.
- The text gets heavier with each boldness step.
- Every book opens at the size and boldness picked, for this person on this device. Someone else signed in on the
  same device keeps their own.
- The first time, before anything is picked, the size starts from the device's own text size.
- Reset asks first. It puts the boldness back to normal and the size back to where it started.

**Notes:** The settings are kept on the device in the account's personal slot of `AppSettings` and are not sent
to the Quark. The keys are `reader_settings` on the bar button, `reader_size_down`, `reader_size_up`,
`reader_size_slider`, `reader_bold_<n>`, `reader_reset`, `reader_reset_confirm` and `reader_settings_close`.

---

### JN-BK-026: Add books from the Books page

**Preconditions:** User is logged in as an admin. The device holds `Dune.epub`, `Manual.pdf` and a photo,
`holiday.jpg`.

**Steps:**

1. Navigate to `/books` and tap **Add books**: the chip in the bar on a wide screen, the floating button on a phone,
   or the button in the empty library (JN-BK-003).
2. In the device's file picker, choose `Dune.epub` and `Manual.pdf`, and confirm.
3. Tap **Add books** again and choose `holiday.jpg`, where the picker lets it be chosen.
4. With a USB drive enabled as well as built-in storage, tap **Add books** again and choose `Dune.epub`.
5. Log in as an account that is not an admin, `ada`, and repeat step 2.

**Expected result:**

- The picker offers PDF and EPUB files only; where the platform cannot narrow it, any other file chosen is turned
  away in step 3.
- After step 2 a message reads "Adding 2 books. They show up here as they are ready." The files upload into a
  **Books** folder at the top of built-in storage, made the first time, through the same upload queue Files uses;
  the jobs badge counts any large one while it goes. Each book shows up in the library as it lands, without a
  refresh.
- When the queue drains, a message reads "Added 2 books." If any failed, it reads "Couldn't add 1 of 2 books.",
  followed by the reason, such as "There's already a file with that name here."; a name already in the Books folder
  asks first whether to keep both or replace it.
- Step 3 adds nothing and reads "1 file isn't a book, so it wasn't added. Books are EPUB or PDF files."
- Step 4 opens the **Upload to device** sheet with **Built-in storage** picked. Choosing the USB drive puts the book
  in a **Books** folder there; closing the sheet adds nothing.
- Step 5 reads the same messages as step 2, with no drive sheet even with a USB drive enabled. The books go into a
  **Books** folder in `ada`'s home, `users/ada/Books` on built-in storage, which is the only place that account may
  write, and show up in `ada`'s library.

**Notes:** The books go through `POST /api/v1/files/folder/` (`POST /api/v1/files/folder/users/<name>` for an
account that is not an admin) and the upload routes Files uses; the Quark reads each
book once it lands, so the app does not open them. The keys are `books_add` (the chip, or the phone's floating
button) and `books_add_empty`.

---

### JN-BK-027: Drop books onto the Books page

**Preconditions:** User is logged in in a web browser on a computer. A folder on the computer holds `Dune.epub`,
`Manual.pdf` and `notes.txt`.

**Steps:**

1. Navigate to `/books` on the **Library** tab.
2. Drag `Dune.epub`, `Manual.pdf` and `notes.txt` from the computer onto the page and let go.

**Expected result:**

- While the files are over the page, it shows an outline.
- On letting go, a message reads "Adding 2 books. They show up here as they are ready. 1 file isn't a book, so it
  wasn't added. Books are EPUB or PDF files."
- The two books upload into the **Books** folder as in JN-BK-026 and show up in the library as they land.
- A dropped folder's books keep the folders they were in, under **Books**.

**Notes:** Dropping is taken on the web, as on Files and Photos; the desktop apps do not take drops yet.

---

### JN-BK-028: Browse books by author

**Preconditions:** JN-BK-001 passes, with books by at least two authors and one book that names no author, such
as a PDF of scanned letters.

**Steps:**

1. On `/books`, tap the **Authors** tab.
2. Tap an author.
3. Tap one of their books, then close it.
4. Tap the way back in the bar, then tap **Unknown author**.

**Expected result:**

- The address reads `/books/authors`. Each author is a row with a cover from one of their books, their name, and
  how many books they wrote ("1 book", "6 books"), in name order. Names that differ only in capital letters are
  one author.
- **Unknown author** is the last row and holds the books that name no author.
- Step 2 opens `/books/authors/<name>`, titled with the author's name, showing their books in title order as
  covers or a list, as the library shows them. A book with two authors is under both.
- Closing the book in step 3 comes back to the author's page.
- With no books at all, the tab says **No authors yet**.

**Notes:** `GET /api/v1/books/authors`, which leaves out books with no author; the app counts those itself. An
author's page lists `GET /api/v1/books` and keeps that author's books. **Rename author** is JN-BK-076. **Unknown author** is
`/books/authors/-`. Each row is `book_author_<name in lower case>`, **Unknown author** `book_author_-`, and the way
back `book_group_back`.

---

### JN-BK-029: Browse books by series

**Preconditions:** JN-BK-001 passes, with books 1, 2 and 4 of one series, and a book in no series.

**Steps:**

1. On `/books`, tap the **Series** tab.
2. Tap the series.

**Expected result:**

- The address reads `/books/series`. Each series is a card with its first cover on a small pile, its name, and how
  many of its books there are, in name order. The book in no series is not here.
- Step 2 opens `/books/series/<name>` with the books in series order, each titled with its number: **Book 1: …**,
  **Book 2: …**, **Book 4: …**. A book of the series with no number comes last.
- With no series at all, the tab says **No series yet**.

**Notes:** `GET /api/v1/books/series`. Each card is `book_series_<name in lower case>`.

---

### JN-BK-030: Go on to the next book in a series

**Preconditions:** JN-BK-029 passes. Books 1, 2 and 4 of the series are EPUBs.

**Steps:**

1. Open book 2 from the Library and scroll to the end of the book.
2. Tap **Next: <title of book 4>**.
3. Close the book.

**Expected result:**

- After the last page, the book says **You've reached the end**, that the next book in the series is ready, and shows
  book 4's cover with the button, above **Mark as finished** (while not yet finished) and **Back to Books**
  (JN-BK-035). Book 3 is missing, so book 4 is next.
- Step 2 opens book 4 where the reader left it, or at its start.
- Step 3 goes back to the Library, where book 2 was opened.
- The last book of a series, and a book in no series, show **You've reached the end** with **Back to Books** and no
  next-book card.

**Notes:** The reader asks `GET /api/v1/books` once, when the last chapter comes near. The button is
`book_next_<id>`, where the id is the book's path, after its drive's serial and `_` on a USB drive.

---

### JN-BK-031: Change the page color

**Preconditions:** JN-BK-025 passes.

**Steps:**

1. Tap **Aa**, then under **Page color** tap each swatch in turn: **White**, **Paper**, **Sepia**, **Gray**,
   **Dark** and **Black**.
2. Tap **Match the app**, then switch the app between light and dark.
3. Tap **Your own**. Pick a text color and a page color, first a pair that is close, such as **Soft yellow** on
   **Pale yellow**, then **Black** text.
4. Pick **Dark**, open a book with a picture in it, and turn **Dim pictures on dark pages** off and on.
5. Pick **White**. Turn on **Dark at night** and set **From** a minute from now. Wait for it.

**Expected result:**

- Each swatch recolors the page at once, and the top bar and the panel take the same colors, so a dark page
  never sits under a white bar. The place in the book stays.
- With **Match the app** the book follows the app's light or dark theme. Any other swatch keeps its color
  whatever the app's theme is.
- With **Your own**, each color is one tap on a large circle; nothing needs dragging. A pair that is hard to read
  shows a note saying so, and the colors are kept anyway. A readable pair takes the note away.
- Pictures are never inverted. On a dark page they are drawn a little dimmer, unless the switch is off.
- At the start time the page turns Dark, or Black if Black was the last of the two picked, and at the end time
  it goes back. The device's own clock decides; nothing asks where you are.
- Every book opens in the color picked, for this person on this device. **Reset to defaults** goes back to
  **Match the app**.

**Notes:** Each built-in color is a `QuarkReaderPalette` on `QuarkReaderPalettes`, which a test holds to WCAG AA
(4.5 to 1) for text and links. The keys are `reader_color_match`, `reader_color_<id>`, `reader_color_custom`,
`reader_custom_text_<n>`, `reader_custom_page_<n>`, `reader_contrast_note`, `reader_dim_pictures`,
`reader_night`, `reader_night_start` and `reader_night_end`.

---

### JN-BK-032: Find a chapter in the table of contents

**Preconditions:** JN-BK-015 passes, with a book that has a table of contents, such as one in parts and chapters.

**Steps:**

1. Tap **Contents** in the reader's top bar.
2. Look for the chapter being read.
3. Tap another chapter.

**Expected result:**

- On a phone the contents rise from the bottom; on a wider screen they open at the side, with the page beside them.
- Every entry shows, the ones inside a part indented under it. Each is a large target.
- The chapter being read is marked, in bold with a bar beside it, and is already scrolled into view. A screen reader
  reads it as "where you are now".
- Tapping a chapter closes the contents and shows that chapter at the top of the page. A **Back to …** chip appears
  (JN-BK-034).
- A book without a table of contents says so in the panel.

**Notes:** The contents come from `contents` in `GET /api/v1/books/manifest`. An entry that points inside a chapter
opens at the paragraph it names. The keys are `reader_contents` on the bar button, `book_contents_panel`,
`book_contents_entry_<n>` (numbered in reading order, nested entries counted), `book_contents_empty` and
`book_contents_close`.

---

### JN-BK-033: Move far through a book with the scrubber

**Preconditions:** JN-BK-015 passes.

**Steps:**

1. With the bars showing, find the bar along the bottom of the page.
2. Drag its round thumb, and watch the words above it before letting go.
3. Let go.
4. Tap somewhere on the bar, then tap **Previous chapter** or **Next chapter** at its ends.

**Expected result:**

- The bar spans the whole book, with a small tick where each chapter starts. The thumb sits at the reader's place.
- Above the thumb a label names the chapter and how far through the book it is, such as "Black Dog · 43%". While
  dragging, the label follows the thumb and the page does not move.
- Letting go, or tapping the bar, shows that place in the book. **Previous chapter** and **Next chapter** go to the
  start of the chapter before or after, so the bar works without dragging at all. Each move offers the way back
  (JN-BK-034).
- Hiding the bars (JN-BK-017) hides the scrubber too, and it makes way while **Contents** or **Aa** is open.
- With a screen reader, the bar is a slider whose up and down move a chapter at a time.

**Notes:** The place is measured in the chapters' sizes, as the saved progress is. The keys are `book_scrubber`,
`book_scrubber_label`, `book_scrubber_previous` and `book_scrubber_next`.

---

### JN-BK-034: Go back after a jump

**Preconditions:** JN-BK-015 passes.

**Steps:**

1. Jump somewhere: a chapter from **Contents**, a place on the scrubber, or a link in the text to another part of
   the book.
2. Tap the **Back to …** chip at the bottom of the page.
3. Jump again, then press the phone's back button. Press it once more.
4. Jump again, and read on a few pages.
5. Tap a link in the text that goes to a website.

**Expected result:**

- After a jump a chip reads **Back to** and the name of the chapter the reader came from. Tapping it returns to the
  paragraph they were on, so looking ahead is safe.
- The cross on the chip dismisses it and leaves the reader where they are.
- The phone's back button returns from the jump first; only the next back closes the book.
- Reading on about three pages from where the jump landed forgets the way back, and the chip goes.
- A link to a website asks **Open this link?**, showing the address. **Open** opens it in the web browser;
  **Cancel** stays in the book.

**Notes:** The jumps are remembered while the book is open (`BookReaderController`), up to
`BookReaderConfig.keptJumps`; reading on is measured in characters (`BookReaderConfig.readOnCharacters`). The keys
are `book_back`, `book_back_dismiss`, and `book_link_open_confirm` and `book_link_open_cancel` on the question.

---

### JN-BK-035: Read in a different font

**Preconditions:** JN-BK-015 passes. The book has some words in italics.

**Steps:**

1. Tap the **Aa** button, "Text and page", in the reader's top bar.
2. Under **Font**, look at the five choices: Newsreader, Literata, Atkinson Hyperlegible, OpenDyslexic and Geist.
3. Tap **Literata**, then **OpenDyslexic**.
4. Find a word in italics on the page.
5. Close the panel and open another book.

**Expected result:**

- Each font's name is written in that font, with a few words on what it is for. The one in use is filled in and
  has a check mark. A first-time reader sees Newsreader chosen.
- The page changes to the font tapped straight away and keeps its place.
- Italic words are real italics, with their own letter shapes, not upright letters leaned over. Bold words are
  bold.
- Every book opens in the font picked, for this person on this device.
- **Reset to defaults** puts the font back to Newsreader.

**Notes:** The fonts ship with the app under the SIL Open Font License, each license beside its files in
`packages/quark_widgets/fonts/`. They are not downloaded when the app starts: the font in use loads before the book
shows, and each font's regular face loads when the panel opens. Literata, Atkinson Hyperlegible and OpenDyslexic
come in regular and bold only, so their middle boldness steps look like the nearest of those two. The keys are
`reader_font_newsreader`, `reader_font_literata`, `reader_font_atkinsonHyperlegible`, `reader_font_openDyslexic`
and `reader_font_geist`.

---

### JN-BK-036: Resume a book on the same device

**Preconditions:** JN-BK-015 passes.

**Steps:**

1. Open an EPUB and scroll through several paragraphs without pausing long between turns.
2. Rest on one paragraph for a few seconds, or leave the app to the background, or close the book.
3. Open the same book again on this device.

**Expected result:**

- Scrolling through the book does not send a save on every turn; one save goes out once reading pauses, when the
  book closes, or when the app moves to the background.
- On step 3 the book opens directly at the paragraph where the user stopped, with no notice or prompt.
- A book that has never been opened, or was marked unread (JN-BK-010), opens at its beginning.

**Notes:** `BookReaderController` loads both the Quark's state (`GET /api/v1/reading`) and the device-local cache
(`ReadingPlaceStore`) before the first page is shown. Debounce timing lives in `BookReaderConfig.saveDelay`, and
`BookReaderPage` flushes on background transitions through `WidgetsBindingObserver`.

---

### JN-BK-037: Resume a book from another device, or go back

**Preconditions:** JN-BK-036 passes, with the same account signed in on two devices (for example, a phone and an
iPad named "Dana's iPad"). The book has already been opened on this device.

**Steps:**

1. Read further ahead in the book on Dana's iPad and let the place save.
2. Open the book on this device.
3. Tap **Go back** on the notice at the bottom of the screen.
4. Repeat steps 1 and 2, and tap the close button on the notice instead.

**Expected result:**

- After step 2 the book opens straight to the newer place from Dana's iPad, without a dialog or blocking question.
- A quiet notice at the bottom reads "Picked up where you left off on Dana's iPad" (or "Picked up where you left off
  on another device" if the other device gave no name) with a **Go back** button.
- After step 3 the notice clears, the reader jumps back to this device's previous place, and that place is saved as
  the new current spot.
- After step 4 the notice clears and the reader stays at Dana's iPad's place.

**Notes:** `PUT /api/v1/reading` carries this device's human-readable name (`readingDeviceName`). The notice keys
are `book_resume_notice`, `book_resume_go_back` and `book_resume_dismiss`.

---

### JN-BK-038: Read through a dropped connection

**Preconditions:** JN-BK-015 passes.

**Steps:**

1. Open a book and read a few paragraphs after the connection to the Quark drops.
2. Wait for the connection to the Quark to come back while the book is open, or close and reopen the book once the
   Quark is reachable again.

**Expected result:**

- Turning pages while disconnected keeps the latest place safely on this device without error dialogs.
- Once the Quark is reachable again, the unsynced place is retried and saved automatically.
- If the book is reopened while the local device holds a newer unsynced place than the Quark, the book opens at the
  local place and pushes it to the Quark so every other device catches up.

**Notes:** `ReadingPlaceStore` keeps each book's latest locator, progress, timestamp, device name, and pending-sync
flag in `SharedPreferences`, keyed by Quark host, account, drive serial, and book path. Failed saves back off from
`BookReaderConfig.saveRetryBase` up to `BookReaderConfig.saveRetryCap` and retry immediately when the Quark
reconnects.

---

### JN-BK-039: Read a footnote without losing your place

**Preconditions:** JN-BK-015 passes, with an EPUB that has footnotes or endnotes (note references pointing at note
blocks, and one reference whose note body is missing).

**Steps:**

1. Tap a footnote number in the text.
2. Read the note in the sheet over the bottom of the page, then tap the close button (or tap the page above the sheet,
   or press the phone's back button).
3. Tap a long footnote number, then tap **Go to note**.
4. Tap the **Back to …** chip.
5. Tap a footnote number whose note is missing.

**Expected result:**

- After step 1 a compact sheet opens over the bottom of the page showing the note in the reader's own font and page
  colors. On a phone it never covers the whole page, and the page underneath does not move.
- Closing the sheet in step 2 leaves the reader on the exact same paragraph and does not toggle the top bar.
- **Go to note** in step 3 closes the sheet and jumps to the note's full place in the book, showing the **Back to …**
  chip (JN-BK-034).
- Step 4 returns to the paragraph the reader came from.
- In step 5, when the referenced note has no note blocks, tapping it falls back to behaving as a plain in-book link.

**Notes:** Note content comes from the chapter's blocks whose `note` matches the reference's anchor (#4837).
Cross-chapter endnotes fetch their chapter on demand without scrolling the page. The keys are `book_note_sheet`,
`book_note_close`, `book_note_go_to`, `book_note_barrier`, `book_note_block_<n>`, and `book_note_link_<n>`.

---

### JN-BK-040: Zoom in on a picture in a book

**Preconditions:** JN-BK-015 passes, with an EPUB that holds an illustration with alt text.

**Steps:**

1. Switch the page color to **Dark** with **Dim pictures on dark pages** turned on (JN-BK-031).
2. Scroll to an illustration and tap it.
3. Pinch, scroll, or double-tap to zoom in and drag around the picture.
4. Read the caption along the bottom.
5. Tap the close button (or press Escape, or the phone's back button). On a phone, zoomed out, swipe down instead.

**Expected result:**

- Step 2 opens the picture full screen, shown at full brightness (undimmed) even though pictures are dimmed on the
  dark page.
- Step 3 zooms in smoothly and lets the reader drag around the picture; double-tapping again resets to 1x.
- Step 4 shows the picture's description (alt text) from the book as a caption; a long description scrolls without
  crowding the picture, and a picture with no alt text omits the caption strip.
- Step 5 returns to the exact same paragraph in the book, without toggling the top bar.

**Notes:** The viewer is `QuarkBookPictureViewer` over `QuarkZoomView`, reusing the cached
`BookReaderPicture` without the dimming `Opacity` wrapper. The keys are `book_picture_viewer`, `book_picture_close`,
`book_picture_interactive`, and `book_picture_caption`.

---

### JN-BK-041: Adjust line spacing, margins, paragraphs, alignment and spacing

**Preconditions:** JN-BK-025 passes.

**Steps:**

1. Open an EPUB and scroll partway into a chapter, then tap the **Aa** button in the reader's top bar.
2. Scroll to **Layout** and pick a wider step under **Line spacing** and **Margins**.
3. Under **Paragraphs**, switch from **Gap** to **Indent**.
4. Under **Alignment**, switch from **Left** to **Justified**.
5. Pick a wider step under **Letter spacing** and **Word spacing**.
6. Close the panel and open another EPUB on a wide window and on a phone.
7. Tap **Aa**, then **Reset to defaults** and **Reset**.

**Expected result:**

- Every control previews its effect visually (spaced lines, page margins, paragraph shapes, alignment icons, and
  spaced letter and word samples) and lays out cleanly on a phone and in the desktop side panel.
- Each change re-lays out the page live while keeping the paragraph at the top of the screen in place.
- **Line spacing** offers five steps from tight to double; **Margins** offers five steps. On a wide screen the text
  column stays capped at a comfortable line length of about 70 characters for the current text size, while on a phone
  it fills the width inside the chosen margins.
- **Indent** removes the blank gap between consecutive paragraphs and indents the first line of each; **Gap** restores
  the gap with flush-left first lines.
- **Left** is the default alignment; **Justified** straightens both edges of body paragraphs.
- **Letter spacing** and **Word spacing** open up the space between letters and between words for easier reading.
- The layout choices apply to every book for this account on this device and survive a restart. Reset restores all of
  them to their defaults along with text size and boldness.

**Notes:** Stored in the account's personal slot of `AppSettings` alongside text size and boldness; never sent to the
Quark. The keys are `reader_line_spacing_<n>`, `reader_margin_<n>`, `reader_paragraph_gap`, `reader_paragraph_indent`,
`reader_align_left`, `reader_align_justify`, `reader_letter_spacing_<n>`, and `reader_word_spacing_<n>`.

---

### JN-BK-042: Switch reading styles with one tap, and use a saved style on another device

**Preconditions:** JN-BK-041 passes. The user is signed in to the same account on two devices (for example a phone and a
computer).

**Steps:**

1. On the first device, open an EPUB and tap the **Aa** button in the reader's top bar.
2. Under **Styles** at the top of the panel, tap **Large print**, **High contrast**, **Compact**, **Night**, and
   **Standard** in turn.
3. Adjust font, size, line spacing, margins and page color to a preferred combination, then tap **Save this as a style…**.
4. Type `Evening` and tap **Save**.
5. Change one control (for example bump text size up one step).
6. Tap **Update style**.
7. Open the three-dot menu on **Evening**, choose **Rename**, change it to `Bedtime`, and tap **Rename**.
8. On the second device, open an EPUB and tap **Aa**.
9. Check the page before tapping any style, then tap **Bedtime**.
10. Open the three-dot menu on **Bedtime**, choose **Delete**, and confirm **Delete**.

**Expected result:**

- **Styles** sits at the top of the **Aa** panel with five built-in choices (**Standard**, **Large print**,
  **High contrast**, **Compact**, and **Night**), each with a miniature preview swatch.
- Each built-in style applies its full set of text, layout and color choices in one tap while keeping the reader's place:
  **Large print** uses much larger Atkinson Hyperlegible text with wider line spacing and one step bolder weight;
  **High contrast** uses bold black on white in light mode or bold white on black in dark mode; **Compact** packs more
  words per page with smaller text, tighter line spacing, narrower margins and indented paragraphs; **Night** uses warm
  dim text on a pure black page; **Standard** restores the defaults.
- After step 4, **Evening** appears in the **Styles** row as the selected style.
- After step 5, **Evening** shows an **Edited** label and an **Update style** button appears.
- After step 6, the updated settings replace **Evening** on the account and the **Edited** label clears.
- After step 7, the style chip reads **Bedtime**.
- On the second device in step 8–9, the book still opens with that device's own local reading settings (unchanged by the
  first device), while **Bedtime** appears in the **Styles** row and applies the saved choices in one tap.
- After step 10, **Bedtime** is removed from the account on every device, while the second device's current reading
  settings stay as they are.

**Notes:** Saved styles travel with the account in `readerStyles` on `GET` / `PUT /api/v1/settings/me` (at most 20
styles, unique non-empty names up to 100 bytes), while each device's currently active `ReaderSettings` stays local in
`AppSettings`. The keys are `reader_style_<id>`, `reader_style_menu_<id>`, `reader_style_rename_<id>`,
`reader_style_delete_<id>`, `reader_style_edited`, `reader_style_update`, `reader_style_save`, and
`reader_style_delete_dialog_confirm` / `reader_style_delete_dialog_cancel`.

---

### JN-BK-043: Turn pages by tapping or using the page buttons

**Preconditions:** JN-BK-015 passes, with a book open at `/read/<path>` that spans several pages.

**Steps:**

1. Tap the right third of the page.
2. Tap the left third of the page.
3. Tap the middle third of the page to hide the bars, then tap the middle third again to bring them back.
4. With the bars showing, tap the **Next page** button in the bottom right, then the **Previous page** button in the
   bottom left.
5. Repeat on a wide screen and with reduced motion turned on.

**Expected result:**

- The book opens in pages by default: one page on a phone or narrow window, and two pages side by side on a wide
  screen.
- Step 1 turns forward one page (or one two-page spread on a wide screen) with a short horizontal slide; step 2 turns
  back. No text is lost or repeated where a paragraph splits across pages, and a heading stays with the paragraph
  after it.
- Tapping a link in the right third follows the link instead of turning the page.
- After hiding the bars in step 3, the **Previous page** and **Next page** buttons disappear along with the top bar;
  bringing the bars back shows both buttons again. **Previous page** is disabled on the first page of the book, and
  **Next page** is disabled on the last.
- With reduced motion on (system reduce motion or browser `prefers-reduced-motion`), the page switches immediately
  without sliding.
- Changing text size, boldness, margins, or rotating the screen re-cuts the pages and keeps the reader on the page
  holding the same text.

**Notes:** `QuarkBookView` defaults to paged mode (`BookReadingMode.paged`), with two pages side by side from
`QuarkBookView.twoPageBreakpoint` (900 dp) up. Chapters are paginated lazily in frame-chunked slices and cached per
chapter, style, and page size, so turning forward through a long chapter never blocks or shows a loader after the
first page. The page buttons are `book_page_previous` and `book_page_next`. Switching between pages and scrolling
joins the Aa panel in #4864.

---

### JN-BK-044: Turn pages by swiping

**Preconditions:** JN-BK-015 passes, with a book open at `/read/<path>` that spans several pages, including a page
with a table wider than the screen.

**Steps:**

1. Swipe left across the page.
2. Swipe right across the page.
3. On a page with a wide table, drag sideways across the table.

**Expected result:**

- Step 1 turns forward one page (or one two-page spread on a wide screen); step 2 turns back.
- Under reduced motion, swiping still turns pages and switches immediately with no slide.
- In step 3, the table scrolls sideways inside the page without turning to the next or previous page.

---

### JN-BK-045: Turn pages with the keyboard

**Preconditions:** JN-BK-015 passes, with a book open at `/read/<path>` on a device with a keyboard.

**Steps:**

1. Press **Right**, then **Space**, then **Page Down**.
2. Press **Page Up**, then **Shift+Space**, then **Left**.

**Expected result:**

- Each key in step 1 turns forward one page (or spread).
- Each key in step 2 turns back one page (or spread), returning to the starting page.
- Pressing a modifier shortcut such as **Ctrl+Right** or **Cmd+Right** is left to the browser or system and does not
  turn the page.

---

### JN-BK-046: Select text and copy it

**Preconditions:** JN-BK-015 passes, with a book open at `/read/<path>` that has at least two paragraphs on screen.

**Steps:**

1. Press and hold a word on a touch screen, or drag across a word with a mouse.
2. Drag the end handle down into the next paragraph (or, in paged mode, hold it against the right edge to extend onto
   the next page).
3. Tap the right third of the page while the selection is active.
4. Select a passage again and tap **Copy** in the menu beside the selection.
5. Select a word again and tap **Search the web**. On iOS or Android, also tap **Share**.

**Expected result:**

- Step 1 highlights the word in the reader palette's selection color, shows start and end handles, and opens the
  selection menu beside the text without covering it or overflowing a 360dp phone screen.
- Step 2 extends the selection cleanly across both paragraphs (and onto the next page when dragged to the edge), keeping
  the exact text across the break.
- Step 3 clears the selection and hides the menu without turning the page.
- Step 4 puts the selected text on the clipboard, shows a brief **Copied to clipboard** confirmation, and clears the
  selection.
- Step 5 opens the browser with the selected text only when **Search the web** is tapped. **Share** hands the selected
  text to the device's share sheet on iOS and Android only, and does not appear on desktop or web.

**Notes:** `QuarkBookView` reports the selection as a `BookSelection` (`BookLocatorRange` + plain text) through
`onSelectionChanged` and draws `QuarkBookSelectionMenu` (`book_selection_menu`, entries `book_selection_action_highlight`,
`book_selection_action_note`, `book_selection_action_copy`, `book_selection_action_search_in_book`,
`book_selection_action_search_web`, and on iOS/Android `book_selection_action_share`; handles
`book_selection_handle_start` and `book_selection_handle_end`). Highlight and Note joined in #4870 (JN-BK-049,
JN-BK-050); Search in book joined in #4876 (JN-BK-047); Look up joins in #4879.

---

### JN-BK-047: Find a word or phrase in the book

**Preconditions:** JN-BK-015 passes, with an EPUB open at `/read/<path>` that spans multiple chapters.

**Steps:**

1. Tap the **Search in book** button in the reader's top bar (`reader_search`).
2. Type a word or phrase that occurs several times across chapters and submit or pause typing.
3. Scroll to the bottom of a long result list (for a word with more than 200 occurrences).
4. Tap a result in the list.
5. Tap **Next match** (`book_search_next`) and **Previous match** (`book_search_previous`) in the match bar, stepping
   past the last and first matches.
6. Tap the **Back to …** chip (`book_back`) to return to where you were reading.
7. Clear the search and enter a word that does not appear in the book.
8. Close search, select a word in the text (JN-BK-046), and choose **Search in book** from the selection menu.

**Expected result:**

- Step 1 opens the search panel as a bottom sheet on a phone and a side panel on a wide screen, with a search input
  (`book_search_field`).
- Step 2 lists matches grouped under their chapter titles, each showing a snippet with the matched text in bold. While
  more pages remain on the Quark, the count reads `200+ matches` (or `<n>+ matches`).
- Step 3 loads further pages seamlessly as the list scrolls until the final page arrives and the exact match count
  shows.
- Step 4 closes the search panel, jumps to that location with the match highlighted on the page (in both paged and
  scrolling modes), shows the **Back to …** chip from JN-BK-018, and shows the compact match navigation bar above the
  page.
- Step 5 steps forward and backward through matches without reopening the results list, wrapping cleanly between the
  last and first matches.
- Step 6 returns to where the reader was before jumping to the search results.
- Step 7 shows **No matches** (`book_search_empty`).
- Step 8 opens the search panel pre-populated with the selected text and runs the search immediately.
- Nothing is remembered when the book is closed: there is no search history.

**Notes:** Searches run on the Quark via `GET /api/v1/books/search` (#4874) with cursor pagination. Starting a newer
query cancels any in-flight request. `QuarkBookSearchResults` owns keys `book_search_panel`, `book_search_close`,
`book_search_field`, `book_search_clear`, `book_search_count`, `book_search_chapter_<n>`, `book_search_result_<n>`,
`book_search_empty`, `book_search_error`, `book_search_retry`, `book_search_stepper`, `book_search_reopen`,
`book_search_previous`, `book_search_next`, and `book_search_dismiss`.

---

### JN-BK-048: Bookmark a page

**Preconditions:** JN-BK-015 passes, with an `.epub` open at `/read/<path>`.

**Steps:**

1. Tap the bookmark button (**Bookmark this page**) in the reader's top bar.
2. Turn forward a page, then turn back.
3. Reload the book, or open it on another device signed in to the same account.
4. Change the text size under **Aa** (JN-BK-025).
5. Tap **Bookmark this page** again.

**Expected result:**

- Step 1 marks the current page at once: the bar button fills in and a small ribbon appears in the top corner of the
  bookmarked page, in both paged and scrolling modes.
- Step 2 hides the ribbon on the next page (which is not bookmarked) and shows it again on returning.
- Step 3 still shows the ribbon on the bookmarked page when the book reopens.
- Step 4 keeps the ribbon on whichever page now holds the bookmarked text at the new text size.
- When the book file is replaced by a revised edition, the ribbon follows the bookmarked text to the page that now
  holds it (#5447). A bookmark whose text is gone from the new edition draws no ribbon and stays in the notebook as
  "not found in this edition".
- Step 5 removes the bookmark and its ribbon at once. If saving or removing still fails after automatic retries, the
  mark reverts and a plain message says what failed.

**Notes:** Bookmarks are stored through `GET /api/v1/reading/annotations`, `PUT /api/v1/reading/annotations/{id}`, and
`DELETE /api/v1/reading/annotations/{id}` (`ReadingAnnotationsService`, #4868, #4870). The bar action is
`reader_bookmark` (`QuarkBarIconButton`, tooltip "Bookmark this page") and the corner ribbon is `book_bookmark_ribbon`
(`book_bookmark_ribbon_1` on the second column of a wide two-page spread).

---

### JN-BK-049: Highlight a passage and edit it

**Preconditions:** JN-BK-046 passes, with an `.epub` open at `/read/<path>`.

**Steps:**

1. Select a passage (including one that crosses a page break) and tap **Highlight** in the selection menu.
2. Switch page colors under **Aa** (White, Paper, Sepia, Gray, Dark, Black, and Your own) and change text size.
3. Tap the highlighted passage.
4. In the highlight menu, tap **Green** (or **Blue** or **Pink**), then select another passage and tap **Highlight**.
5. Tap the highlight again and choose **Copy**, then tap it once more and choose **Remove**.

**Expected result:**

- Step 1 highlights the passage at once in the last color used (**Yellow** the first time) and clears the selection. A
  highlight spanning a page break is drawn on both pages, and highlights appear in both paged and scrolling modes.
- Step 2 keeps the highlighted text readable across every reader palette and at any text size.
- Step 3 opens a compact highlight menu beside the passage—staying inside a 360dp phone screen without hiding the top
  bar or turning the page—offering the four colors (**Yellow**, **Green**, **Blue**, **Pink**), **Note**, **Copy**,
  and **Remove**.
- Step 4 recolors the highlight at once and remembers that color for the next **Highlight** tap.
- Step 5 puts the passage on the clipboard for **Copy** and removes the highlight at once for **Remove**. When the book
  reopens, saved highlights load with it; if a revised edition shifted the text, the highlight re-anchors near its
  stored locator, and if the text is gone it stays tracked as "not found in this edition" rather than disappearing.

**Notes:** Highlight colors come from `QuarkReaderPalette.highlights` (#4859). The edit menu is
`QuarkBookHighlightMenu` (`book_highlight_menu`, swatches `book_highlight_color_yellow`, `book_highlight_color_green`,
`book_highlight_color_blue`, `book_highlight_color_pink`, actions `book_highlight_action_note`,
`book_highlight_action_copy`, and `book_highlight_action_remove`). Failed saves retry automatically before rolling back
and showing `Errors.message(error, 'save your highlight')`.

---

### JN-BK-050: Add a note to a passage

**Preconditions:** JN-BK-046 passes, with an `.epub` open at `/read/<path>`.

**Steps:**

1. Select a passage and tap **Note** in the selection menu.
2. Type a note into the field and tap **Save**.
3. Tap the small marker in the margin beside the passage (or tap the highlight and choose **Note**).
4. Edit the note and tap **Save**.
5. Reopen the book.

**Expected result:**

- Step 1 opens the note dialog showing the quoted passage and a text field. Tapping **Cancel** closes it without
  creating a highlight.
- Step 2 highlights the passage in the last color used, saves the note optimistically, and shows a small note marker in
  the margin beside the first line of the passage in both paged and scrolling modes.
- Step 3 opens the same dialog pre-filled with the saved note.
- Step 4 updates the note at once (clearing the text and saving removes the margin marker while keeping the highlight).
- Step 5 reloads the highlight, its note, and its margin marker with the book.

**Notes:** Notes are stored in the `note` field of a highlight annotation (`PUT /api/v1/reading/annotations/{id}`). The
margin marker is `book_note_marker_<id>` and the note dialog (`QuarkBookNoteDialog`) uses `book_note_field`,
`book_note_cancel`, and `book_note_save`.

---

### JN-BK-051: Browse your notebook and export it to Files

**Preconditions:** JN-BK-048, JN-BK-049, and JN-BK-050 pass, with an `.epub` open at `/read/<path>` and an account that
holds Files.

**Steps:**

1. Mark three things across at least two chapters: bookmark a page, highlight a passage, and add a note to another
   passage.
2. Tap the **Notebook** button in the reader's top bar.
3. Tap **Bookmarks**, **Highlights**, **Notes**, and then **All** in the filter chips.
4. Tap the edit button on a mark, edit its note in place, and tap **Save**. Tap **Remove** on a mark you no longer
   want, or add a fourth mark first if you want three exported.
5. Tap an anchored mark in another chapter, then tap the **Back to …** chip.
6. Open the notebook again and tap **Copy all**.
7. Tap **Save as a file**, pick a folder in Files, and tap **Save here**.
8. Open Files and navigate to the chosen folder; tap `<book title> - notes.md`.

**Expected result:**

- Step 2 opens the notebook as a bottom sheet on a phone and a side panel on a wide screen, showing every mark in
  reading order grouped under its chapter heading, with its color indicator or bookmark marker, truncated excerpt, and
  note. Any mark whose text disappeared in a revised edition reads "not found in this edition" and does not jump when
  tapped. A book with no marks reads "Nothing marked yet".
- Step 3 narrows the list to bookmarks, highlights, marks carrying a note, and all marks in turn.
- Step 4 saves the edited note in place without leaving the notebook and removes a deleted mark at once.
- Step 5 closes the notebook, jumps to the mark's place in the book, and shows the **Back to …** chip; tapping it
  returns to where the reader was before jumping.
- Step 6 copies the exported Markdown (title, author, chapters, excerpts, highlight colors, and notes) to the clipboard
  with a brief **Copied to clipboard** confirmation.
- Step 7 writes `<book title> - notes.md` into the picked folder through the normal file-creation path and confirms
  with **Saved as `<book title> - notes.md`**.
- Step 8 finds `<book title> - notes.md` in Files as an ordinary file the user owns and opens it cleanly in the
  Markdown viewer.

**Notes:** The bar button is `reader_notebook` (`QuarkBarIconButton`, tooltip "Notebook") and the panel is
`QuarkBookNotebook` (`book_notebook_panel`, `book_notebook_close`, filter chips `book_notebook_filter_all`,
`book_notebook_filter_bookmarks`, `book_notebook_filter_highlights`, `book_notebook_filter_notes`, rows
`book_notebook_entry_<id>`, inline actions `book_notebook_edit_<id>` and `book_notebook_remove_<id>`, inline note
editor `book_notebook_note_field_<id>`, `book_notebook_note_save_<id>`, `book_notebook_note_cancel_<id>`, and export
buttons `book_notebook_copy_all` and `book_notebook_save_file`). The Markdown is built by `buildBookNotebookMarkdown`
and saved via `FilesService.uploadBytes` (`POST /api/v1/files/upload/{rootDir}`, `keepBoth: true`).

---

### JN-BK-052: Choose what the reading progress footer shows

**Preconditions:** JN-BK-015 passes, with an EPUB open at `/read/<path>` that spans several pages across multiple
chapters.

**Steps:**

1. Look at the quiet footer line at the bottom of the page.
2. Tap the footer line six times in turn.
3. Turn several pages forward while reading at a steady pace, pause for more than three minutes, and turn another page.
4. Tap **Aa** in the top bar, scroll to **Progress**, and tap **Time left in chapter**, then **Nothing**, then
   **Page in book**.
5. Close the book and open another book.

**Expected result:**

- The book opens with a single quiet footer line at the bottom of the page showing the current page in the book
  (such as **Page 1 of 412**). In paged mode the page numbers are the real pages at the current text size; in
  scrolling mode a page is a fixed number of characters so the count does not jump while scrolling.
- Each tap in step 2 steps the footer to the next choice in order: **Page in book**, **Percent** (such as **21%**),
  **Time left in chapter** (such as **6 min left in chapter**), **Time left in book** (such as
  **2 hr 14 min left in book**), **Clock** (the device's local time), and **Nothing** (blank footer), and tapping once
  more returns to **Page in book**. Tapping the footer never turns the page or hides the top bar, and the line never
  overflows on a phone.
- In step 3, time left falls as pages turn and adapts to the reader's own pace on this device once enough turns have
  been observed, ignoring the pause longer than three minutes. Before enough turns are recorded, an average adult
  reading pace is used.
- In step 4, every choice is available under **Progress** in the **Text and page** panel, so choosing **Nothing**
  never traps the reader from picking another display.
- In step 5, the chosen footer display is remembered on this device for every book this person opens (never sent to
  the Quark). **Reset to defaults** returns it to **Page in book**.

**Notes:** The footer is `QuarkBookFooter` (key `book_footer`, label `book_footer_text`), and the **Progress**
section in the Aa panel is `QuarkReaderProgressControl` (keys `reader_progress_page`, `reader_progress_percent`,
`reader_progress_chapterTimeLeft`, `reader_progress_bookTimeLeft`, `reader_progress_clock`, and
`reader_progress_none`). Both the footer preference (`ReaderSettings.progressDisplay`) and the on-device pace
estimator (`ReadingPaceEstimator`) stay on the device and are never sent to the Quark.

---

### JN-BK-053: Read hands-free with auto page turn and auto-scroll

**Preconditions:** JN-BK-015 and JN-BK-052 pass, with an EPUB open at `/read/<path>` that spans several pages across
multiple chapters.

**Steps:**

1. Tap the **Auto-advance** play button in the reader's top bar, or open **Aa** → **Page turning** and tap **Start auto
   page turn** (or **Start auto-scroll** in scrolling mode).
2. Watch the page move on its own: in paged mode, watch the thin countdown line along the bottom fill and turn the page;
   in scrolling mode, watch the text move upward steadily.
3. Tap **Faster** and **Slower** on the compact on-screen control pill.
4. Touch anywhere on the page to pause; touch the page again to resume.
5. Open **Aa** → **Page turning**, turn on **Stop at chapter end**, and read to the end of the chapter.
6. Repeat with reduced motion enabled on the device or browser.
7. Tap **Stop** on the control pill (or the active stop button in the top bar), or let the book reach its final page.

**Expected result:**

- Auto-advance starts at the reader's own measured pace (`ReadingPaceEstimator`) when enough reading turns have been
  recorded on this device, and otherwise at the default adult reading pace (`BookReaderConfig.defaultAutoAdvanceWpm`).
- In paged mode, each page stays on screen for the time needed to read its word count at the chosen words-per-minute
  speed while a thin countdown line along the bottom shows progress toward the next turn. Under reduced motion, pages
  turn immediately with no slide animation.
- In scrolling mode, text moves upward smoothly at the chosen speed; under reduced motion, the view steps one line at a
  time instead of gliding.
- The compact on-screen pill offers **Slower**, the current words-per-minute readout, **Faster**, **Pause** /
  **Resume**, and **Stop**, and fits cleanly without overflow on both a phone and a wide screen.
- Touching the page pauses auto-advance without accidentally turning the page or toggling the top bar; touching again
  resumes cleanly from the paused position.
- With **Stop at chapter end** enabled, hands-free reading stops automatically at the chapter boundary. Reaching the end
  of the book always stops hands-free reading regardless of that setting.
- The device screen stays awake while auto-advance is actively running and is allowed to sleep again as soon as it is
  paused, stopped, or closed.

**Notes:** The top-bar button is `reader_auto_advance`. The Aa **Page turning** section is
`QuarkReaderPageTurningControl` (keys `reader_auto_advance_toggle` and `reader_stop_at_chapter_end`). The floating
controls are `QuarkBookAutoAdvanceBar` (keys `book_auto_advance_bar`, `book_auto_advance_slower`,
`book_auto_advance_speed`, `book_auto_advance_faster`, `book_auto_advance_pause_resume`, and `book_auto_advance_stop`),
and the paged countdown line is `QuarkBookCountdownLine` (key `book_auto_advance_countdown`). **Stop at chapter end**
is stored locally on this device in `ReaderSettings.stopAtChapterEnd` and never sent to the Quark.

---

### JN-BK-054: Keep your place with the reading ruler

**Preconditions:** JN-BK-025 and JN-BK-043 pass, with a book open at `/read/<path>` that spans several pages.

**Steps:**

1. Tap the **Aa** button, "Text and page", in the reader's top bar, scroll to the **Comfort** section, and turn on
   **Reading ruler**.
2. Switch between **Tinted band** and **Dim outside**, try **1 line**, **2 lines**, and **3 lines**, and pick a
   different color and strength.
3. Close the panel and tap the right third of the page several times until the ruler reaches the bottom line, then tap
   the right third once more.
4. Drag the band up and down on the page, and tap the up and down arrow buttons at its edge.
5. Tap the middle third of the page to hide and show the bars.
6. Open **Aa**, make the text larger, and check the band height.
7. Close and reopen the book, then open **Aa** and tap **Reset to defaults**.

**Expected result:**

- The band appears over the page snapped to the text's real rendered lines. **Tinted band** tints the active lines;
  **Dim outside** dims everything above and below the band while keeping the active lines bright. Every color choice
  stays readable on the active page color.
- Each tap in the right third moves the band down one line step (moving across to the right page first in a two-page
  spread); tapping once more from the bottom turns the page and starts the ruler at the top line of the next page.
- Dragging the band snaps it to the nearest rendered line, and the visible up and down arrow buttons nudge it one line
  at a time.
- Tapping the middle third still toggles the bars without conflicting with the ruler.
- Changing text size re-snaps the ruler to the new rendered line metrics while keeping the chosen 1-, 2-, or 3-line
  height.
- In scrolling mode, the band stays at a fixed position on screen while the text scrolls underneath it.
- Under reduced motion, moving the band is instant with no glide animation.
- Reading ruler settings stay on this device across restarts; **Reset to defaults** turns the ruler off and restores
  its default style, height, color, and strength.

**Notes:** Reading ruler settings are stored locally per account inside `ReaderSettings` in `AppSettings` and are not
sent to the Quark. Colors are derived from the active `QuarkReaderPalette`. The keys are `reader_ruler` on the switch,
`reader_ruler_style_<name>`, `reader_ruler_lines_<n>`, `reader_ruler_color_<name>`, `reader_ruler_strength_<name>`,
`reading_ruler_overlay`, `reading_ruler_band`, `reading_ruler_up`, and `reading_ruler_down`.

---

### JN-BK-055: Read a book with a screen reader

**Preconditions:** JN-BK-015 passes, with an EPUB that has chapters, section headings, pictures with descriptions,
in-book links, footnote references, and a web link. A screen reader (VoiceOver, TalkBack, or a desktop screen reader)
is turned on.

**Steps:**

1. Open the book at `/read/<path>`.
2. Move through the page item by item, and move by heading across chapters and sections.
3. Move past the last item on the page in paged mode, and also invoke the **Next page** and **Previous page** actions.
4. Reach a picture, an in-book link, a footnote reference, and a web link in the text.
5. Tap the middle of the page, then inspect every button in the top and bottom bars.
6. Jump to another chapter from **Contents**, from the scrubber, or from an in-book link, then activate the **Back to
   …** chip.
7. Open **Text and page** (**Aa**) and adjust the text size slider and boldness buttons.

**Expected result:**

- Opening the book announces its title, current chapter, and percent read (such as "Treasure Island, The Old Sea-dog,
  0%").
- Every paragraph is one item in reading order (left column before right column on a wide two-page spread). Headings
  are marked as headings with their level, so heading navigation moves by chapter and section. Pictures announce their
  description (or "Picture" when a picture has none).
- Moving focus past the last item on a page turns to the next page and moves focus to its first item. **Next page** and
  **Previous page** are also exposed as screen-reader actions (alongside three-finger horizontal page turns).
- Links and footnote references are individually reachable items that announce what they are: footnote references read
  as "Note …", in-book links hint "In-book link", and web links hint "External link".
- Tapping the page does not hide the top bar, page-turn buttons, or bottom scrubber; if the bars were hidden before
  the screen reader turned on, they reappear. Every bar control has a spoken label or tooltip.
- Every jump announces where the reader landed ("Moved to …"), and returning via **Back to …** announces "Back to …".
- In the **Text and page** panel, the text size slider announces its label and value in words (such as "Text size, 7 of
  13"), and each boldness, font, and color button announces its label and selected state.

**Notes:** Screen-reader support is built directly onto the reader's `Semantics` nodes in `packages/quark_widgets`
(`QuarkBookView`, `BookPagedView`, `BookPageColumn`, `DocumentBlockView`, `DocumentLink`, `DocumentImageSlot`,
`QuarkReaderTextSizeControl`, `QuarkBookBackChip`) and announcements in `BookReaderPage` / `BookReaderController`
(#4914). On the web it relies on Flutter's semantics tree being enabled (#2599, #4674).

---

### JN-BK-056: First-time reading tips

**Preconditions:** JN-BK-015 passes. The user has not opened a book on this device yet.

**Steps:**

1. Open an `.epub` book at `/read/<path>`.
2. Tap anywhere on the reading tips overlay.
3. Close the book and open it (or another `.epub`) again.
4. Tap the **Aa** button in the top bar and tap **Show reading tips**.
5. Open a `.pdf` for the first time in the PDF viewer, then tap anywhere to dismiss its overlay.
6. Repeat step 1 with a screen reader (`accessibleNavigation`) turned on, and again with reduced motion turned on.

**Expected result:**

- In step 1, an overlay divides the reading surface into its tap areas in plain words — **Tap here to go back**, **Tap
  here for the menu**, and **Tap here to go forward** (reflecting the chosen tap-area layout when left-handed or
  forward-anywhere is set) — with an arrow pointing at the **Aa** button: "Change the text size and colors here."
- Step 2 dismisses the overlay in one tap without hiding the bars or turning the page.
- In step 3, the overlay does not appear automatically again.
- In step 4, the **Aa** panel closes and the reading tips overlay appears over the page again.
- In step 5, the PDF viewer shows its own areas (scrolling/zooming and the right-edge scroll thumb) without the **Aa**
  callout, dismisses on one tap, and does not return automatically on the next PDF.
- With reduced motion on, the overlay appears and dismisses immediately without fading.
- With a screen reader on, the visual overlay is not shown; instead, the same navigation tips are announced once when
  the book opens.

**Notes:** Seen state is kept on the device beside `readerSettings` (`readerTipsSeen` for EPUBs and
`pdfReaderTipsSeen` for PDFs in `AppSettings`), never sent to the Quark, and is preserved when **Reset to defaults**
resets text and page settings. The overlay is `QuarkReaderTips` (`reader_tips_overlay`, `reader_tips_area_<id>`,
`reader_tips_appearance`, `reader_tips_dismiss_hint`), and the **Aa** panel action is `reader_show_tips`.

---

### JN-BK-057: Navigate a PDF with Contents and page thumbnails

**Preconditions:** JN-BK-002 passes, with one PDF that has a nested outline and one scanned PDF that has no outline.

**Steps:**

1. Open the outlined PDF and tap **Contents** (`reader_contents`) in the top bar.
2. Tap an outline entry, then tap **Back to page …** (`book_back`).
3. Open **Contents** again, switch to **Pages** (`book_contents_tab_pages`), and tap a page thumbnail
   (`book_page_thumbnail_<n>`).
4. Open the PDF with no outline and tap **Contents** (`reader_contents`).

**Expected result:**

- Step 1 opens the contents panel as a bottom sheet on a phone and a side panel on a wide screen, showing the PDF's
  nested outline with the current section marked and a **Contents / Pages** switch at the top.
- Step 2 closes the panel, jumps to the chosen page, and shows the **Back to page …** chip; tapping it returns to the
  exact page and scroll offset where the reader started.
- Step 3 shows a grid of rendered page thumbnails with the current page highlighted; tapping a thumbnail closes the
  panel, jumps to that page, and leaves a **Back to page …** chip.
- Step 4 opens straight to the page thumbnails grid and **Go to page** controls without showing an empty contents
  notice or switcher.

**Notes:** `PdfViewerPage` maps `PdfDocument.loadOutline()` into `QuarkBookContents` and passes a decoupled
`QuarkBookPageThumbnails` grid backed by pdfrx's `PdfPageView`. `PdfViewerPage.bytes` (version previews) omits the
Contents and Search buttons.

---

### JN-BK-058: Jump directly to a PDF page

**Preconditions:** JN-BK-057 passes, with a multi-page PDF open.

**Steps:**

1. Open **Contents** and go to **Pages** (or open **Contents** on a PDF without an outline).
2. Type `0` or a number larger than the page count into **Go to page** (`book_go_to_page_field`) and tap **Go**
   (`book_go_to_page_submit`).
3. Type a valid page number and press Enter or tap **Go**.
4. Drag or tap the bottom page scrubber (`book_scrubber`), or tap **Next page** / **Previous page**.
5. Tap **Back to page …** (`book_back`), or dismiss it with its close button (`book_back_dismiss`).

**Expected result:**

- Step 2 keeps the panel open and shows an inline validation hint (`book_go_to_page_error`) naming the valid `1..N`
  range.
- Step 3 closes the panel, jumps to that page, and shows the **Back to page …** chip.
- Step 4 moves to the chosen page and also records the origin page for **Back to page …**; the scrubber and Back chip
  both make way while **Contents** or **Search** is open.
- Step 5 restores the exact saved `PdfLocator` (page and vertical offset), or clears the chip when dismissed.

---

### JN-BK-059: Search inside a PDF on-device

**Preconditions:** JN-BK-002 passes, with one PDF that has a text layer and one scanned/image-only PDF without a text
layer.

**Steps:**

1. Open the text PDF and tap **Search in book** (`reader_search`) in the top bar.
2. Type a word that appears on multiple pages and submit or pause typing.
3. Tap a result in the list (`book_search_result_<n>`).
4. Step through matches with **Next match** (`book_search_next`) and **Previous match** (`book_search_previous`),
   reopen the list (`book_search_reopen`), and dismiss search (`book_search_dismiss`).
5. Open the scanned PDF, open **Search in book**, and search for a word.

**Expected result:**

- Step 2 runs on-device through pdfrx (never the server EPUB search route) and lists matches grouped under `Page <n>`
  with bold single-line snippets.
- Step 3 closes the panel, scrolls to the match, highlights all matches on the page with the active match emphasized,
  shows the compact match stepper bar above the page, and shows the **Back to page …** chip.
- Step 4 steps cleanly through matches with wrap-around while keeping the original **Back to page …** target; dismissing
  clears the query, highlights, and stepper bar.
- Step 5 reports **This PDF has no searchable text** (`book_search_empty`).

---

### JN-BK-060: Select and copy text in a PDF

**Preconditions:** JN-BK-002 passes, with a text PDF and a scanned PDF.

**Steps:**

1. In the text PDF, drag across a phrase (or press and hold on a touch screen).
2. Tap **Copy** (`book_selection_action_copy`) in the floating selection menu (`book_selection_menu`).
3. Select a word again and tap **Search in book** (`book_selection_action_search_in_book`), or **Search the web** (and
   **Share** on iOS or Android).
4. Try selecting on the scanned PDF.

**Expected result:**

- Step 1 highlights the text and opens `QuarkBookSelectionMenu` beside the selection; tapping the selection or menu
  never toggles the reader bars.
- Step 2 puts the selected text on the clipboard, confirms with **Copied to clipboard**, and clears the selection.
- Step 3 opens the Search panel pre-populated with the selected text and runs an on-device search immediately (or opens
  web search / the system share sheet).
- Step 4 selects nothing and opens no selection menu.

---

### JN-BK-061: Read a FictionBook (FB2)

**Preconditions:** User is logged in with Books (or Files) access. At least one `.fb2`, `.fb2.zip`, or `.fbz` file exists in Files, including one with a cover image, nested sections, a poem, a footnote, and a non-UTF-8 encoding such as `windows-1251`.

**Steps:**

1. Open `/books` and locate the FictionBook file (plain `.fb2`, `.fb2.zip`, or `.fbz`).
2. Tap the book to open it in the reader at `/read/<path>`.
3. Scroll through its nested sections, poems, epigraphs, citations, tables, and embedded pictures.
4. Search inside the book or open **About this book** to inspect its series, authors, and annotation.

**Expected result:**

- The book appears in the library with its title, authors, series and sequence number, annotation description, and embedded cover thumbnail, decoded cleanly even when the XML declares `windows-1251` or another non-UTF-8 encoding.
- Tapping the book opens it in the book reader at `/read/<path>` using the same manifest, chapter stream, and picture endpoints as EPUB.
- Nested `<section>` titles populate the table of contents and chapter headings; `<epigraph>` and `<cite>` render as quotes; `<poem>` stanzas keep their verse line breaks; `<empty-line/>` inserts vertical spacing; tables and embedded `<binary>` pictures stream on demand without buffering the whole file or picture.
- Note bodies from `<body name="notes">` are linked from footnote references for pop-up footnote display.

**Notes:** `GET /api/v1/books` accepts `format=fb2` alongside `epub`, `pdf`, `cbz`, and `audiobook`, and `GET /api/v1/books/manifest`, `/chapter`, `/part`, and `/search` all accept `.fb2`, `.fb2.zip`, and `.fbz` under the Books app grant (`#4121`, `#4908`).

---

### JN-BK-062: Read a plain text file as a book

**Preconditions:** User is logged in with Files and Books access. A `.txt` file such as `novels/pride-and-prejudice.txt`
exists in Files.

**Steps:**

1. Open `/books` and check the library listing.
2. Open Files and tap `novels/pride-and-prejudice.txt` directly.
3. Return to Files, open the file's three-dot menu (or long-press the row), and choose **Read as a book**.
4. Scroll down partway through the text, wait a few seconds for the reading place to save, and close the reader.
5. Open `/books`, find the text file on the **Continue reading** shelf, and tap it.

**Expected result:**

- In step 1, `novels/pride-and-prejudice.txt` is not listed automatically in the Books library.
- In step 2, tapping the `.txt` file directly still opens it in the text/code viewer (`/code/<path>`).
- In step 3, the menu offers **Read as a book** for `.txt` files (and not for folders, archives, or other file types).
  Choosing it opens the book reader at `/read/novels/pride-and-prejudice.txt` (carrying `?serial=` on an attached
  drive), with paragraphs separated by blank lines, short all-caps and "Chapter" headings promoted into the table of
  contents, and long files split into chapter-sized parts.
- In step 5, `pride-and-prejudice` appears on the **Continue reading** shelf (while remaining absent from the main
  Books library grid/list), and tapping it resumes in the book reader at `/read/novels/pride-and-prejudice.txt`.

**Notes:** The menu action is `file_menu_readAsBook` (hidden when the account lacks Books access). The backend streams
`.txt` files through `GET /api/v1/books/manifest`, `GET /api/v1/books/chapter`, and `GET /api/v1/books/search`,
decoding UTF-8 (with or without BOM), UTF-16 LE/BE with BOM, and Windows-1252 fallback without loading the file whole.
Reading progress is stored via `PUT /api/v1/reading` and surfaced on the Continue reading shelf via
`GET /api/v1/reading/recent`. An account granted Books without Files still cannot read arbitrary `.txt` files.

---

### JN-BK-063: Read a Kindle book

**Preconditions:** User is logged in. At least one unprotected `.mobi`, `.azw3`, or `.azw` file and one DRM-protected
Kindle file exist somewhere in Files.

**Steps:**

1. Open `/books`.
2. Tap the unprotected Kindle book to open it in the reader.
3. Scroll through its chapters, open **Contents** when the book has a table of contents, and close the reader with its
   back button.
4. Tap the DRM-protected Kindle book.

**Expected result:**

- Every `.mobi`, `.azw3`, and `.azw` the user can read appears in the library with its title, author, and cover image
  from its metadata, alongside EPUB and PDF books.
- Step 2 opens the Kindle book in the book reader at `/read/<path>`, streaming chapters and embedded pictures in the
  same layout as an EPUB (JN-BK-015).
- Closing the reader in step 3 returns to `/books`, and reading progress is saved as in JN-BK-016.
- Step 4 opens the reader and shows the locked-book refusal ("This book is locked by the store it came from, so Quark
  can't open it.") with a **Download** button (JN-BK-018), without attempting decryption.

**Notes:** `GET /api/v1/books/manifest`, `GET /api/v1/books/chapter`, `GET /api/v1/books/part`, and
`GET /api/v1/books/search` serve unprotected Kindle files through `pkg/util/mobiutil` using the same NDJSON block
stream as EPUB. A Kindle header with a non-zero encryption type answers `unreadable.code` `protected` on the manifest
and HTTP 422 `protected` on chapter, part, and search requests.

---

### JN-BK-064: Read a comic

**Preconditions:** User is logged in. A `.cbz`, `.cbr`, `.cb7`, or `.cbt` comic archive with numbered image pages (`page1.jpg`, `page2.jpg`, …, `page10.jpg`) exists in Files.

**Steps:**

1. Open `/books` and locate the comic (its cover is its first page in natural order).
2. Tap the comic to open it at `/read/<path>`.
3. Turn pages by tapping the outer thirds, swiping horizontally, or pressing `Right`/`Space`/`PageDown` and `Left`/`Shift+Space`/`PageUp`.
4. Double-tap or pinch to zoom in, drag to pan, and tap an outer third while zoomed in.
5. Open the **Page layout** menu and switch between **Single page**, **Fit width**, **Two pages**, and **Continuous**.
6. Open a password-locked `.cbr` or `.cb7` archive from `/books` or Files.

**Expected result:**

- Pages appear in natural order (`page2` before `page10`), with any non-image archive entries skipped.
- Sequential and solid archives (`.cbr`, `.cb7`, `.cbt`) are unpacked once into a bounded on-disk LRU cache on the Quark, so reading forward through a 300-page comic serves subsequent pages immediately without re-decompressing earlier pages.
- Single page fits one page to the screen; tapping the middle third hides and restores the top bar.
- While zoomed in, outer-third turn taps are ignored so dragging pans the zoomed page; double-tapping again returns to 1x zoom.
- **Fit width** fits the page to the viewport width with vertical scrolling.
- **Two pages** shows the cover (page 1) alone, then pairs of pages side by side on wide screens (falling back to single page on narrow screens).
- **Continuous** scrolls vertically through pages as a continuous strip.
- The next page is preloaded ahead; any image exceeding the stated byte limit is refused before client decoding.
- Step 6 refuses the password-locked archive with the same locked refusal state (`protected`) as a DRM-protected EPUB, offering **Download**.

**Notes:** The manifest comes from `GET /api/v1/books/comic` and each page streams from `GET /api/v1/books/comic/page`. The layout menu is `comic_layout_menu` with entries `comic_layout_singlePage`, `comic_layout_fitWidth`, `comic_layout_twoPage`, and `comic_layout_continuous`.

---

### JN-BK-065: Switch a comic to right-to-left

**Preconditions:** JN-BK-064 passes.

**Steps:**

1. Open a `.cbz`, `.cbr`, `.cb7`, or `.cbt` comic whose `ComicInfo.xml` has `<Manga>Yes</Manga>` (or `<Manga>YesAndRightToLeft</Manga>`).
2. Open a regular left-to-right comic and tap the **Right to left** button in the top bar.
3. Turn pages by tapping the left third, swiping right, and viewing a two-page spread on a wide screen.

**Expected result:**

- A comic marked as manga in `ComicInfo.xml` opens with **Right to left** on by default.
- Tapping **Right to left** toggles right-to-left reading order on or off for any comic.
- With right-to-left on, tapping the left third and swiping right advance to the next page, tapping the right third and swiping left go back, and two-page spreads place the earlier page on the right and the later page on the left (with the cover still alone).

**Notes:** The toggle button is `comic_rtl_toggle`.

---

### JN-BK-066: Resume a comic where the user left off

**Preconditions:** JN-BK-064 passes, with a multi-page `.cbz`, `.cbr`, `.cb7`, or `.cbt` comic.

**Steps:**

1. Open the comic from `/books` and turn forward several pages (e.g. to page 4).
2. Pause briefly or close the comic with the back button.
3. Reopen the same comic from `/books` (or from the **Continue reading** shelf).

**Expected result:**

- Turning pages saves the comic's page locator (`{"page": 3}`) and progress through `PUT /api/v1/reading`.
- Reopening the comic restores the saved page directly instead of starting back at the cover.
- The comic's progress bar updates in the library and appears on **Continue reading** until the final page is reached.

**Notes:** Reading state uses the same `GET`/`PUT /api/v1/reading` endpoints as EPUB books, authorized by the Books or Files app grant.

---

### JN-BK-067: Finish a book from its last page

**Preconditions:** JN-BK-015 passes, with an unfinished `.epub` book.

**Steps:**

1. Open the book and scroll to the end of the last chapter.
2. Tap **Mark as finished** (or rest on the last page until the reading place saves).
3. Tap **Back to Books**.
4. Reopen the finished book and scroll to the end of the last chapter again.

**Expected result:**

- After step 1, the end of the book shows **You've reached the end** with **Mark as finished** and **Back to Books**
  (alongside **Next: <title>** when another book follows in the series, JN-BK-030).
- Reaching the end saves the reading place with progress 1.0, which marks the book finished on the Quark.
- After step 2, **Mark as finished** disappears.
- After step 3, the app navigates to `/books`, where the book shows as finished and no longer sits on the Continue
  reading shelf (JN-BK-008).
- After step 4, **You've reached the end** and **Back to Books** still show, and **Mark as finished** is hidden
  because the book is already finished.

**Notes:** Auto-marking rides on `PUT /api/v1/reading` with `progress: 1.0` (which marks finished on the server);
**Mark as finished** calls `PUT /api/v1/reading/finished` (`BooksService.setFinished`). The end-of-book buttons are
`book_end_finish` and `book_end_back`.

---

### JN-BK-068: See a week of reading

**Preconditions:** JN-BK-015 passes. The user has read at least one book over the past week with reading history on
(the default), and has finished a book this year.

**Steps:**

1. Open `/books` and tap the **Insights** tab, or navigate to `/books/insights`.
2. Scroll through the cards on a phone and on a wide screen.
3. Tap the current book under **Right now**, or a finished book under **This year**.

**Expected result:**

- **This week** shows one vertical bar per day over the last seven days, with each day's minutes and the weekly total.
- **Streak** shows consecutive days in a row and the all-time longest streak.
- **Right now** shows the most recently read unfinished book with the active time spent in it.
- **This year** shows the covers of books finished this calendar year and their count.
- A privacy note plainly states "Only you can see your reading history."
- For someone who has not read yet, the tab shows "Your reading will show up here." alongside the privacy note.
- Tapping a book opens it in the viewer.

**Notes:** Active reading time is sent in batches by `POST /api/v1/reading/time` while a book is open in the foreground
and a page was turned or scrolled within 2 minutes (`BookReaderConfig.readingIdleCutoff`), flushed when the app moves
to the background or the book closes, and retried locally if a send fails. The Insights tab reads
`GET /api/v1/reading/stats`. The keys are `reading_week_bars`, `reading_week_total`, `reading_week_bar_<YYYY-MM-DD>`,
`reading_streak_tile`, `reading_streak_current`, `reading_streak_longest`, `reading_insights_right_now`,
`reading_insights_right_now_time`, `finished_books_row`, `finished_books_count`, `finished_book_tile_<id>`, and
`books_insights_privacy_note`.

---

### JN-BK-069: Turn reading history off

**Preconditions:** JN-BK-068 passes.

**Steps:**

1. On `/books/insights`, open the **Settings** menu in the top bar.
2. Uncheck **Keep my reading history**.
3. Open a book and read for several minutes, then return to `/books/insights`.
4. Open **Settings** again and re-check **Keep my reading history**.

**Expected result:**

- **Keep my reading history** starts checked by default.
- After step 2, a note states that reading history is off and new reading time is not being recorded.
- During step 3, no reading time requests are sent and totals do not increase.
- After step 4, reading history is recorded again for new sessions.

**Notes:** Stored on the account via `PUT /api/v1/settings/me` (`readingHistoryEnabled`). The menu button is
`books_insights_menu`, the checkbox `books_insights_keep_history`, and the paused-history notice
`books_insights_history_off`.

---

### JN-BK-070: Clear reading history

**Preconditions:** JN-BK-068 passes, with recorded reading time and streaks.

**Steps:**

1. On `/books/insights`, open the **Settings** menu in the top bar and choose **Clear my reading history**.
2. Tap **Cancel** in the confirmation dialog.
3. Choose **Clear my reading history** again and tap **Clear history**.

**Expected result:**

- The dialog asks "Clear your reading history?" and explains that daily reading times and streaks are removed while
  book positions, finished books, and notes are kept.
- **Cancel** changes nothing.
- **Clear history** removes recorded daily reading times and resets streaks to zero. If no books were finished this
  year, the page returns to the empty state "Your reading will show up here."

**Notes:** Calls `DELETE /api/v1/reading/history`. The menu item is `books_insights_clear_history` and the dialog
buttons are `reading_history_clear_confirm` and `reading_history_clear_cancel`.

---

### JN-BK-071: Set optional reading goals

**Preconditions:** JN-BK-068 passes, or the user opens `/books/insights` before recording any reading.

**Steps:**

1. On `/books/insights`, confirm neither reading goal is active by default.
2. Tap **Set goals** (or **Set reading goals** on an empty Insights tab, or open **Settings** in the top bar and
   choose **Reading goals**).
3. Enter `30` for **Daily goal (minutes)** and `12` for **Yearly goal (books)**, then tap **Save**.
4. Read a book until today's reading reaches 30 minutes, then return to `/books/insights`.
5. Tap **Edit** on the **Reading goals** card, clear both fields using their clear buttons, and tap **Save**.

**Expected result:**

- Both goals start off; no ring or yearly target appears until the reader sets one.
- Entering a value outside 1–1440 minutes or 1–1000 books keeps the dialog open with a plain range error.
- After step 3, **Reading goals** shows today's circular progress ring (`X of 30 min`) and this year's progress
  (`X of 12 books`) with a progress bar. Today's ring fills smoothly as reading accumulates, or snaps directly to its
  current fill when reduced motion is enabled.
- After step 4, once today's reading meets or exceeds the daily goal, the card shows a small, quiet
  "Daily goal reached." acknowledgment on the Insights page, with no popup, sound, reminder, or notification.
- After step 5, both goals return to off and the ring and yearly progress bar disappear.

**Notes:** Stored per account on `PUT /api/v1/settings/me` as `readingDailyGoalMinutes` (1–1440) and
`readingYearlyGoalBooks` (1–1000), both omitted when off and excluded when copying settings to new accounts. The keys
are `books_reading_goals_card`, `books_insights_edit_goals`, `books_insights_set_goals_empty`,
`books_insights_goals_menu_item`, `reading_goal_ring`, `reading_goal_ring_value`, `reading_daily_goal_summary`,
`reading_daily_goal_reached`, `reading_yearly_goal_summary`, `reading_yearly_goal_progress`,
`reading_goals_daily_field`, `reading_goals_daily_clear`, `reading_goals_yearly_field`, `reading_goals_yearly_clear`,
`reading_goals_cancel`, and `reading_goals_save`.

---

### JN-BK-072: Switch between pages and scrolling

**Preconditions:** JN-BK-015 passes, with an `.epub` book open in pages (the default), a few pages in.

**Steps:**

1. Tap **Aa** in the reader's top bar and find **Page turning**.
2. Under **Read in**, tap **Scrolling**.
3. Close the panel and scroll down a little.
4. Open **Aa** again and tap **Pages**.

**Expected result:**

- After step 2 the book becomes one long scroll at the same text that was at the top of the page; **Page animation**,
  **Tap areas** and **Volume buttons turn pages** disappear from the panel, since they belong to pages.
- If hands-free reading was running, it stops when the mode changes.
- After step 4 the book is cut into pages again, opening on the page that holds the text at the top of the scroll,
  and the page-only choices come back.
- The choice is kept on this device: closing and reopening any book opens it in the mode last picked.
- With **Keep the screen on** (on by default) the screen stays awake while reading and turns off by itself after ten
  minutes without a page turn or scroll; closing the book lets it go at once.
- On a phone or tablet, **Screen direction** holds the page **Upright** or **Sideways**, or lets it **Turn with the
  device**; closing the book lets the screen turn freely again. The row is not shown on a computer or in a browser.

**Notes:** Stored in `ReaderSettings` (`readingMode`, `pageAnimation`, `keepScreenOn`, `rotationLock`) on the device
only. The idle timeout is `ReaderConfig.keepScreenOnIdleTimeout`. Under reduced motion **Page animation** shows **None**
and cannot be changed, with a line saying the device is set to reduce motion. The keys are `reader_mode_paged`,
`reader_mode_scrolling`, `reader_page_animation_<slide|fade|none>`, `reader_page_animation_reduced_note`,
`reader_keep_screen_on`, and `reader_rotation_<followDevice|portrait|landscape>`.

---

### JN-BK-073: Change the tap areas for one-handed or left-handed reading

**Preconditions:** JN-BK-043 passes, with a book open in pages, a few pages in.

**Steps:**

1. Tap **Aa** and, under **Page turning**, look at the **Tap areas** drawing.
2. Tap **Left-handed**, close the panel, and tap the left side of the page, then the right side.
3. Open **Aa**, tap **Forward on both sides**, close the panel, and tap either side of the page.
4. Swipe the page to the right.
5. Tap the middle of the page.
6. On Android, open **Aa**, turn on **Volume buttons turn pages**, close the panel, and press volume down, then volume
   up.

**Expected result:**

- After step 1 the drawing shows **Back** on the left, **Menu** in the middle and **Next** on the right (Standard).
- After step 2 the drawing is mirrored; the left side goes forward a page and the right side goes back.
- After step 3 the drawing shows **Next** on both sides, a line says to swipe right to go back, and a tap on either
  side goes forward.
- After step 4 the page goes back, whatever the tap areas.
- After step 5 the bars hide (and a second tap brings them back) with every choice; the middle never turns a page.
- After step 6 volume down goes forward and volume up goes back, and the volume does not change. Holding a button
  turns one page. The switch is not shown on iPhone, iPad, a computer or in a browser, nor while scrolling.

**Notes:** Stored in `ReaderSettings` (`tapLayout`, `volumeKeysTurnPages`) on the device only; each side area is
`ReaderConfig.tapEdgeFraction` of the page's width. The first-time reading tips (JN-BK-056) follow the same tap areas.
The keys are `reader_tap_layout_<standard|forwardAnywhere|leftHanded>`, `reader_tap_diagram`,
`reader_tap_diagram_<left|center|right>`, `reader_tap_back_hint`, and `reader_volume_keys`.

---

### JN-BK-074: Correct a book's title, authors and series

<!-- cspell:ignore Atuan -->

**Preconditions:** JN-BK-020 passes, with an EPUB the user can change whose own title is "Unknown" and which names no
series. Another book in the library is by Ursula K. Le Guin. A second account can read the book's folder but not change
it.

**Steps:**

1. Open **About this book** on the book and tap **Edit details**.
2. Change the title to "The Tombs of Atuan". Under **Authors**, clear the box, type "le guin", and tap the name
   suggested.
3. Type "Earthsea" as the series and "2" as its number, and tap **Save**.
4. Search the library for "atuan", look at the **Authors** and **Series** tabs, and open the book.
5. Sign in as the second account and open About this book on it.
6. As the first account, rename the book in Files, move it to the trash, and restore it. Look at Books again.
7. Open **Edit details**, tap **Use the book's own details**, and confirm.

**Expected result:**

- Step 1 shows the title, the authors one on each line, the series and the number in the series, and says the file
  stays as it is.
- In step 2, a line under a changed field says what the book itself says: "The book says: Unknown". **Save** waits
  while the title is empty or the number is not one.
- After step 3 the form closes and the sheet shows the new details at once.
- In step 4 the search finds the book by its new title, it sorts under it, it is listed under the author and as
  Earthsea, book 2, and the reader shows the new title. The file itself is unchanged: its size and date in Files are
  what they were.
- In step 5 the second account sees the corrected details, and no **Edit details**.
- In step 6 the book keeps its corrected details after the rename, and comes back from the trash with them.
- After step 7 the book shows "Unknown" and no series again, for both accounts.
- Clearing the series takes the book out of it. A field set back to what the book says is no longer a correction.
- If the Quark refuses the change, the form stays open with what was typed and says why.

**Notes:** The API is `GET`, `PUT` and `DELETE /api/v1/books/edits`, and each needs write access to the book: 403 for
someone who can only read it, 404 for someone who cannot see it. Corrections are kept in `book_edits`, not in the
book ([design](../design/book-corrections.md)), and beat a Calibre `metadata.opf`. They work on every kind of book, a
folder audiobook included. The button is `book_details_edit`; the form's parts are `book_edit_title`,
`book_edit_authors`, `book_edit_series`, `book_edit_number`, each with `_own` and `_suggestion_<index>`,
`book_edit_use_own`, `book_edit_cancel` and `book_edit_save`; the question is `book_use_own_confirm` and
`book_use_own_cancel`. **Use the book's own details** drops a chosen cover (JN-BK-075) as well.

---

### JN-BK-075: Choose a cover for a book

**Preconditions:** JN-BK-074 passes. The book has a cover of its own, is in a collection, and has an author and a
series. A second device is signed in to the same Quark with Books open. The user has a photo, a text file renamed to
end in `.jpg`, and a picture over 10 MB on their device.

**Steps:**

1. Open **About this book** on the book, tap **Edit details**, then **Change cover**, and pick the photo.
2. Tap **Save**.
3. On the second device, look at the Library, the collection, the **Authors** and **Series** tabs, and the book's
   pages under them.
4. Open **Edit details** and try the renamed text file, then the picture over 10 MB.
5. Rename the book in Files, then move it to another drive.
6. Open **Edit details**, tap **Use the book's own cover**, and **Save**.

**Expected result:**

- In step 1 the form shows the photo at once, and nothing is sent until **Save**. **Cancel** leaves the old cover.
- After step 2 the sheet and the Library show the new cover.
- In step 3 the second device shows it everywhere, without clearing a cache.
- In step 4 the form stays open and says that the file isn't a picture the Quark can read, or that the picture is too
  large, and the cover stays as it was.
- The cover follows the book through step 5.
- In step 6 the form says the book's own cover comes back when it is saved. After that the own cover shows again. A
  book without one shows a drawn cover. Corrections to the title, authors and series stay.

**Notes:** The API is `PUT` and `DELETE /api/v1/books/cover`, and each needs write access to the book: 403 for someone
who can only read it, 404 for someone who cannot see it, 413 for a picture that is too large, 415 for a file that is
not one. The Quark keeps its own JPEG in `book_edits`, at most 1,600 pixels on the long side, and the book file is
never changed. Nothing is looked up on the internet. The form's parts are `book_edit_cover`,
`book_edit_change_cover`, `book_edit_use_own_cover` and `book_edit_own_cover_note`.

---

### JN-BK-076: Rename an author, or merge two spellings

<!-- cspell:ignore Atuan -->

**Preconditions:** JN-BK-028 passes, signed in as an account that is not an admin. It can change two books by "Le Guin,
Ursula", one of them with Alan Lee as a second author, and can only read a third. Another book is by "Ursula K. Le
Guin".

**Steps:**

1. On `/books/authors`, open **Le Guin, Ursula** and tap **Rename author** in the bar.
2. Type "Ursula K. Le Guin", read the dialog, and tap **Rename**.
3. Tap **Undo** in the message.
4. Rename the author again, this time to "Le Guin, URSULA".
5. Open **Unknown author**, then a series.

**Expected result:**

- In step 2 the dialog says "Ursula K. Le Guin is already an author. This moves 3 books there."
- After step 2 the page is `/books/authors/Ursula%20K.%20Le%20Guin` and shows the two books beside the one that was
  there. The message reads "2 books are now by Ursula K. Le Guin. 1 book is in a folder you can't change." The third
  book is still by "Le Guin, Ursula". Alan Lee is still the second author of the book he is on.
- After step 3 the page is back at the old name, and each book reads exactly as it did, one with an earlier
  correction included.
- In step 4 the dialog does not call it a merge, and the name's capital letters change.
- Step 5 shows no **Rename author**.
- Someone who can change none of the author's books is told so, and nothing changes.

**Notes:** The API is `POST /api/v1/books/authors/rename`, and `/undo` under it takes back the `before` of the answer.
Both change only the books the caller can write to, in one transaction, and open no book file. A rename of more than
1,000 books is refused. The result is a correction to each book (JN-BK-074), so **Use the book's own details** works on
one of them. A book added later with the old spelling shows as a second author again. The button is
`book_group_rename`; the dialog's parts are `name_dialog_field`, `name_dialog_notice`, `name_dialog_cancel` and
`name_dialog_submit`.

---

### JN-BK-077: Browse and download books from an e-reader or reading app (OPDS)

<!-- cspell:ignore opds OPDS KOReader PocketBook Paperwhite opensearch -->

**Preconditions:** User is signed in to an account with the Books app grant, has readable books (EPUB, PDF, comic,
Kindle, or FB2) in the library, and is on home Wi-Fi or Quark Remote Access.

**Steps:**

1. Create a **Reading app password** (scope `books:opds`) with a device label such as `Paperwhite`, confirming the
   account's current password (`POST /api/v1/auth/device-passwords`), and read the catalog addresses and setup steps
   (`GET /api/v1/opds/info`).
2. In an OPDS 1.2 reading app (such as KOReader on Kindle or Kobo, PocketBook, or Moon+ Reader), add a catalog at
   `https://<quark>/opds` using the Quark username and the one-time reading app password (hyphens and letter case are
   optional).
3. Browse **Continue reading**, **Recently added**, **All books**, **By author**, **By series**, **My collections**,
   and **By format**, search for a book by title, author, or series, view a book's cover, and download the book file.
4. Revoke the `Paperwhite` reading app password (`DELETE /api/v1/auth/device-passwords/{id}`), then try to browse
   `/opds` again from that device.

**Expected result:**

- The catalog shows only the books that account can read, excluding audiobooks and excluding other household members'
  private books and collections.
- Covers load as server-re-encoded JPEGs, and book downloads stream with byte-range resume support.
- Requests using the account's main password, `authKey`, or session cookie are refused on `/opds/*`, and the reading
  app password is never accepted on `/api/v1/*`.
- Requests from public internet IP addresses are refused with `403 Forbidden`.
- After step 4, the revoked reading app loses access immediately (`401 Unauthorized`) without locking the owner out
  of Quark's main sign-in.

**Notes:** The OPDS 1.2 Atom catalog is mounted at `/opds` (and `/opds/*`: `/continue`, `/recent`, `/all`, `/authors`,
`/series`, `/collections`, `/formats`, `/opensearch.xml`, `/search`, `/books/{id}/cover`, `/books/{id}/thumbnail`,
`/books/{id}/download/{filename}`). Every acquisition and navigation feed paginates at 50 entries per page via
`?cursor=` and `<link rel="next">`. Device passwords are managed at `/api/v1/auth/device-passwords` (interactive
session only, `authKey` re-confirmation on create, auto-revoked on account recovery or disable) and setup addresses
and plain-language instructions come from `GET /api/v1/opds/info`. See JN-BK-084 for the in-app setup flow (#4921).

---

### JN-BK-078: Adjust page warmth in the reader

**Preconditions:** JN-BK-043 passes, with an EPUB open in `/read/<path>` that includes at least one inline picture.

**Steps:**

1. Tap **Aa** to open the **Text and page** panel.
2. Under **Warmth** at the top of the panel, tap **Warmer** several times (or drag the slider) and watch the page,
   top bar, and panel.
3. Switch the page color between **Sepia**, **Dark**, and **Black** (JN-BK-044).
4. Tap an inline picture in the book to view it full screen (JN-BK-052), then close the picture viewer.
5. Close the book and return to `/books`, then open a different EPUB.
6. Reopen **Aa**, scroll to **Reset to defaults**, and confirm.

**Expected result:**

- **Warmth** starts at **Off** and is visible immediately at the top of the **Aa** panel on a phone without scrolling.
- Tapping **Warmer** or moving the slider warms the page, top bar, panel, scrubber, and footer immediately in one frame
  (honoring reduced motion) without re-paginating or losing the reader's place, while showing the current level
  (**1 of 10** through **10 of 10**). Tapping **Cooler** steps back down to **Off**, where Cooler is disabled.
- **Warmth** stays active across **Sepia**, **Dark**, and **Black** themes; on **Black**, pure black `#000000` stays
  true black while light text turns softly amber with readable contrast.
- Tapping an inline picture opens it full screen in its true colors, outside the warmth filter.
- Leaving the reader restores normal colors across the rest of the app; opening another EPUB on this device remembers
  the chosen warmth level.
- **Reset to defaults** mentions warmth in its confirmation dialog and resets warmth back to **Off**.

**Notes:** Stored locally on the device per account in `ReaderSettings.warmth` (11 steps from `0.0` to `1.0`, default
`0.0`, never sent to the Quark and left untouched when applying a synced `ReaderStyle`), and shared across both the
EPUB reader (`BookReaderPage`) and the PDF reader (`PdfViewerPage`, #5482). The filter is `QuarkReaderWarmthFilter`
(`reader_warmth_filter`, bypassed when `0.0`); the panel control is `QuarkReaderLightControl` (`reader_warmth_down`,
`reader_warmth_slider`, `reader_warmth_up`, plus on iOS and Android the hardware Brightness row
`reader_brightness_down`, `reader_brightness_slider`, `reader_brightness_up`, and `reader_brightness_auto` backed by
session-scoped `ReaderBrightnessService` on `org.autobutler.quark/screen_brightness` with `[0.05, 1.0]` floor and
automatic restore on exit or background). Optional clock-based evening warmth follows in a separate ticket
([design](../design/reader-brightness.md), #4861).

---

### JN-BK-079: Keep reading place in step with KOReader (Progress sync)

<!-- cspell:ignore kosync KOReader opds OPDS Paperwhite Boox Kobo PocketBook XPointer -->

**Preconditions:** User is signed in to an account with the Books app grant, has readable books (EPUB, PDF, comic,
Kindle, or FB2) indexed in Quark, and is on home Wi-Fi or Quark Remote Access.

**Steps:**

1. In Quark, create a **Reading app password** with scope `books:koreader` (or `books:opds,books:koreader` so one
   password covers both the OPDS catalog and Progress sync) and a friendly device name such as `Kobo Clara`,
   confirming the account's current password (`POST /api/v1/auth/device-passwords`). Fetch the sync addresses and
   plain-language instructions (`GET /api/v1/kosync/info`).
2. On the e-reader (Kindle, Kobo, PocketBook, Boox, or Android running KOReader), open any book, tap the top of the
   screen to open the menu, then tap **Tools** (the wrench icon) -> **Progress sync**.
3. Tap **Custom sync server**, enter `https://<quark>/kosync` (your home Wi-Fi or Quark Remote Access address), and
   tap **OK**.
4. Tap **Register / login**, enter your Quark **Username** and the one-time **Reading app password** (lowercase
   without dashes or uppercase with dashes both work), and tap **Login** *(do not tap **Register** — Quark accounts
   are managed only in Quark)*.
5. Turn on **Auto sync** if you want KOReader to sync on open, close, and sleep, and keep **Document matching
   method** on **Binary** for books downloaded from Quark's OPDS catalog (or **Filename** if you converted a file
   outside Quark while keeping the same filename).
6. Read a chapter on KOReader and push progress (close the book, sleep, or tap **Push progress from this device
   now**), then open the book in Quark — and read further in Quark, then pull progress on KOReader.
7. Revoke the `Kobo Clara` reading app password (`DELETE /api/v1/auth/device-passwords/{id}`), then try to sync
   again from that e-reader.

**Expected result:**

- Step 4 succeeds with *"Logged in to KOReader server."* Tapping **Register** instead returns `402` with plain
  guidance pointing to Quark Settings.
- Reading progress updates Quark's `reading_state` under the friendly device name (`Kobo Clara`): PDFs and comics
  sync to the exact page in both directions, EPUB and other reflowable books convert by whole-book percentage (with
  an EPUB chapter hint) and stay lossless between two KOReader devices.
- Opening an EPUB or other reflowable book in Quark after KOReader pushed a newer place lands in the chapter and
  near the paragraph that far through the book (within a few pages), with *"Picked up where you left off on Kobo
  Clara"* and **Go back** when this device had its own place. Opening it without reading on does not replace
  KOReader's place.
- Opening and immediately closing a reflowable book in KOReader without turning pages does not degrade an exact
  Quark reading position or bump its timestamp.
- Each household account sees and writes only its own reading progress (account B never reads account A's matched or
  sideloaded progress, nor private books).
- Requests from public internet IP addresses are refused with `403 Forbidden`, and OPDS-only passwords or main
  Quark credentials are refused on `/kosync/*`.
- After step 7, the revoked e-reader immediately loses sync access (`401 Unauthorized`) without locking the owner
  out of Quark's main sign-in.

**Notes:** KOReader's `kosync` HTTP protocol is mounted outside `/api/v1` at `/kosync/*` (`GET /healthcheck`,
`POST /users/create` -> `402`, `GET /users/auth`, `PUT /syncs/progress`, `GET /syncs/progress/{document}`, and `403`
refusals on `DELETE /users/me` and `PUT /users/password`), with Huma-documented setup info at `GET /api/v1/kosync/info`.
Books are matched by KOReader's 12 KiB partial-MD5 hash first, then unambiguous filename MD5, with a per-account
500-entry fallback store for sideloaded books. Reflowable percentage-locator resolution in `BookReaderController`
and the Settings UI toggle follow in separate frontend tickets (#4922).

---

### JN-BK-080: Hyphenate long words in justified text

**Preconditions:** JN-BK-043 passes, with an English EPUB (carrying `en` or `en-US` metadata) open in `/read/<path>`
on a native app (Android, iOS, or Linux).

**Steps:**

1. Tap **Aa** to open the **Text and page** panel and scroll to **Layout**.
2. Observe **Hyphenate words** while **Alignment** is **Left**, then tap **Justified**.
3. Read a justified page and long-press a hyphenated word, copy a selection, and search for a word that wraps across a
   line break.
4. Reopen **Aa** and turn **Hyphenate words** off, then turn it back on.
5. Open a book whose language has no bundled patterns (such as a Japanese book or a plain `.txt` book with no language
   metadata) with **Justified** selected, and open **Aa**.

**Expected result:**

- While **Left** is selected, **Hyphenate words** stays muted with *"Used when alignment is Justified"* and does not
  load any hyphenation patterns or insert soft hyphens into ragged-right text.
- Tapping **Justified** lazily loads the book's language patterns from its metadata, activates **Hyphenate words**
  (*"Split long words at the end of a line"*), and breaks long prose words cleanly at syllable boundaries without
  breaking headings, code, URLs, numbers, or ALL-CAPS acronyms.
- Selecting, copying, highlighting, searching, and keeping reading place (`BookLocator`) remain exact: copied text
  never contains invisible soft hyphens, and a word split across a page boundary draws a clean trailing `-` while
  copying as one unbroken word.
- Turning **Hyphenate words** off immediately stops automatic hyphenation and keeps the reader at the same place;
  turning it back on restores hyphenation without reloading the dictionary.
- For a book without bundled patterns, **Hyphenate words** shows *"Not available for this book's language"* and never
  guesses English breaks. On Flutter Web, while the pinned SDK lacks web soft-hyphen glyph rendering, it shows
  *"Not available in the browser yet"*.

**Notes:** Driven by the in-repo pure-Dart Knuth-Liang engine in `packages/quark_hyphenation` with 13 permissive-only
`hyph-utf8` Tier 1 dictionaries (`en-us`, `en-gb`, `de-1996`, `fr`, `es`, `it`, `pt`, `nl`, `pl`, `da`, `nb`, `fi`,
`uk`), loaded lazily per language with an LRU cap of 3. Stored locally in `ReaderSettings.hyphenate` (default `true`).
The Aa panel control is `QuarkReaderHyphenationControl` (`reader_hyphenate_switch`) inside `QuarkReaderLayoutSection`.
Server-side `&shy;` search folding, syncing `hyphenate` in saved `ReaderStyle`s, and lifting the web gate once the
pinned Flutter SDK renders web soft hyphens follow in separate tickets ([design](../design/book-hyphenation.md),
#4858).

---

### JN-BK-081: Look up a word without leaving the book or the house

**Preconditions:** JN-BK-043 passes, with an EPUB open in `/read/<path>` (or a PDF open in `/view/<path>`).

**Steps:**

1. Before any dictionary pack is installed on the Quark, select a single word (1 to 4 words, <= 60 characters) and tap
   **Look up** in the floating selection menu.
2. Observe the lookup sheet as an admin (and separately as a non-admin member), then dismiss it with **×**, tapping the
   page behind it, or pressing `Escape`.
3. Install a per-language `.qdict` dictionary pack (for example `en`, built from Wiktionary/Kaikki under CC-BY-SA 4.0)
   into `<data dir>/dictionaries/` via the admin install route (`POST /api/v1/books/dictionaries`).
4. Select an inflected word such as `"running"` (or a word with outer punctuation/footnote superscripts such as
   `"“whaling,”¹"` or a possessive `"Captain’s"`), and tap **Look up**.
5. Tap **More** in the lookup sheet to expand remaining senses, examples, synonyms, and license attribution.
6. Tap **Search in book** from the lookup sheet footer; repeat with an unknown proper noun (such as `"Queequeg"`) and
   verify **Search the web** remains an explicit tap only.
7. Select a full paragraph (more than 4 words) and check the selection menu.

**Expected result:**

- With no dictionary installed yet, the sheet opens in the reader's own font and page colors without moving the text
  behind it and says plainly `"No English dictionary installed yet."` with the install step in plain words: admins see
  **Open Settings** (navigating to **Settings > Maintenance > Keep it running**) alongside **Search the web**; regular
  members see guidance to ask their Quark admin and **Search the web**.
- With an English `.qdict` pack installed, **Look up** sends `POST /api/v1/books/dictionary/lookup` to the household's
  Quark with zero external network requests, `Cache-Control: no-store`, and no queried word in URLs, access logs, or
  server logs.
- Inflected words resolve to their base lemma (for example `"running"` shows **run** with IPA and
  `"Form of run (from \"running\")"`), showing the first 3 senses in compact mode and revealing all senses, examples,
  synonyms, and `"Wiktionary · CC-BY-SA 4.0"` attribution when **More** is tapped.
- Unknown words show `"No entry for \"Queequeg\" in English."` with **Search in book** and explicit **Search the web**
  buttons.
- Selections longer than 4 words or 60 characters omit **Look up** from the selection menu.

**Notes:** Dictionary packs live outside the repository and binary under `<data dir>/dictionaries/<lang>.qdict`
(single-file sorted index + gzip blocks, zero new Go or Dart dependencies, CC-BY-SA 4.0 external data boundary).
Streaming bounded import (`BuildBookLookupPackFromKaikki`), pure normalization functions, lookup/installed/admin
pack API routes, `QuarkBookLookupSheet`, `BookLookupController`, and EPUB + PDF reader integration ship in this first
slice; the Settings > Maintenance UI card and optional on-device offline mirroring follow in separate tickets
([design](../design/book-lookup.md), #4879).

---

### JN-BK-082: Save a book on this phone, read offline, and sync reading position

**Preconditions:** JN-BK-043 passes on a native platform (iOS, Android, Linux, macOS, or Windows), signed in with at
least one EPUB, PDF, or comic book in `/books`.

**Steps:**

1. Open `/books`, open a book's menu (or **About this book**, or the reader's **More** menu), and choose **Save on
   this phone** (or **Save on this device** on desktop).
2. Watch the download progress indicator until the book finishes saving, then note the **Saved on this phone** badge
   and the plain-words storage usage bar above the library.
3. Tap the **Saved** filter chip to list only saved books.
4. Turn off network connectivity (airplane mode) and reopen `/books`, then open the saved book and read forward
   several pages.
5. Reconnect to the Quark and open `/books` (or another device signed into the same account).
6. Open the saved book's menu and choose **Remove from this phone** (or tap **Remove all** in the storage bar).

**Expected result:**

- While downloading, the book shows determinate progress; if the connection drops partway through, retrying resumes
  from the last completed chapter, page, or byte offset without re-downloading finished parts.
- Low disk space (below 200 MiB headroom or OS disk full) or exceeding the 2 GiB soft storage cap cancels the new
  download with a plain-language message and never evicts previously saved books.
- Once saved, the book wears a plain **Saved on this phone** badge, and the storage bar shows count and space used in
  plain words (for example, `1 book · 4.2 MB of 2 GB used on this phone`).
- While offline, `/books` shows a quiet **Offline — showing books saved on this phone** banner with pending reading
  position count and **Retry**; saved EPUBs, PDFs, and comics open locally from private app storage with no network.
- When connectivity returns, reading positions sync back to `PUT /api/v1/reading` with `clientUpdatedAt` using
  Last-Write-Wins: a newer offline read updates the Quark, while a newer read made on another device wins and is
  adopted locally without overwriting the newer place. If a book was deleted on the Quark while offline, its stale
  pending position is cleared cleanly.
- Removing the saved book frees local storage immediately while leaving the book on the Quark untouched (and keeping
  any unsynced reading position queued if removed while offline). Signing out removes that account's saved books from
  the device.
- On web (`kIsWeb`), **Save on this phone**, the **Saved** filter, and the storage bar stay hidden (online-only in v1).

**Notes:** Storage lives privately under `<appSupport>/offline_books/<scopeHash>/` (excluded from iOS iCloud via
`excludeFromBackup` and Android Auto Backup via `book_offline_backup_rules.xml` /
`book_offline_data_extraction_rules.xml`). Core download and merge logic are `BookOfflineDownloadManager` and
`BookOfflineSyncManager`; UI widgets are `BookOfflineBadge`, `BookOfflineBanner`, and `BookOfflineStorageBar`
([design](../design/offline-books.md), #4920).

---

### JN-BK-083: Read a book aloud with the words highlighted

**Preconditions:** JN-BK-043 passes, with an EPUB open in `/read/<path>` on iOS, Android, or a browser that provides at
least one on-device (local) speech voice.

**Steps:**

1. Tap **Read aloud** (`reader_read_aloud`) in the reader's top bar.
2. Watch the sentence and word highlights follow the voice as it reads, and let it cross a page boundary (both in
   paged mode and in scrolling mode, with reduced motion off and on).
3. Tap **Previous sentence**, **Next sentence**, **Pause**, and **Play** in the bottom Read Aloud bar.
4. Open the speed menu (`book_read_aloud_speed`) and switch speed (for example `1.5x`).
5. Open the sleep timer (`book_read_aloud_sleep`), pick `15 minutes` or **End of chapter**, and confirm **Turn off
   timer** clears it.
6. Open the voice picker (`book_read_aloud_voice`), tap **Play sample** beside a voice, toggle **Show all languages**,
   and pick a voice.
7. Tap a word elsewhere on the page while Read Aloud is open, or select text during normal reading and tap **Read from
   here**.
8. Unplug headphones (or receive a call interruption), or manually swipe to a different page, or start Music, then close
   the book reader.

**Expected result:**

- Only strictly on-device voices are used (`localService == true` on Web, `network_required == false` on Android,
  `AVSpeechSynthesisVoice` on iOS); no book text ever leaves the device. On Linux, or in a browser with zero local
  voices, the **Read aloud** button is hidden.
- Tapping **Read aloud** stops Auto-advance and pauses Music if either was running, starts reading from the top of the
  current page in the best local voice matching the book's language (`metadata.language`), keeps the screen awake while
  speaking, and replaces the bottom scrubber with `QuarkBookReadAloudBar`.
- Each spoken sentence gets a soft behind-text highlight immediately; when the platform emits word boundaries, the
  current word gets a crisper highlight on top (without re-laying out the page or flashing). On devices or voices
  without word-boundary events, the sentence highlight leads cleanly on its own.
- Pages turn (or scroll into the upper third) automatically to follow the voice, switching immediately with no slide
  or scroll animation when reduced motion is enabled.
- Inline footnote markers, footnote body blocks, and scene breaks are handled cleanly without reading superscript
  numbers or shifting word highlights.
- Speed (`0.5x`–`3.0x`) takes effect immediately and is remembered on this device separately from audiobook speed;
  chosen voices are remembered per language on this device.
- A timed sleep timer finishes the current sentence before pausing; **End of chapter** pauses cleanly after the last
  sentence of the current chapter.
- Unplugging headphones, an OS audio interruption, starting Music, or manually navigating pauses Read Aloud cleanly and
  saves the current sentence locator. Leaving the reader stops speech immediately and releases the wakelock.

**Notes:** Built from [docs/design/read-aloud.md](../design/read-aloud.md) (#4912): pure-Dart segmentation in
`lib/utils/read_aloud_plan.dart`, platform-split `ReadAloudEngine` (`flutter_tts` MIT on iOS/Android + `package:web`
local-only on Web), `audio_session` interruption handling, repaint-only `BookReadAloudHighlight` in `QuarkBookView`,
`QuarkBookReadAloudBar` (`book_read_aloud_bar`, `book_read_aloud_previous`, `book_read_aloud_play_pause`,
`book_read_aloud_next`, `book_read_aloud_speed`, `book_read_aloud_sleep`, `book_read_aloud_voice`,
`book_read_aloud_stop`, `book_read_aloud_retry`), and `QuarkBookReadAloudVoiceSheet` (`book_read_aloud_voice_sheet`).
Screen-off playback and lock-screen controls are JN-BK-085.

---

### JN-BK-084: Create and revoke a reading app password for OPDS in Settings

<!-- cspell:ignore opds OPDS KOReader Kobo Paperwhite -->

**Preconditions:** User is signed in to an account granted the Books app (JN-AUTH-002).

**Steps:**

1. Open **Books** on a wide window and tap **Read on another device** (`books_read_on_device`), or open
   **Settings > Account** directly and scroll to **Reading apps & e-readers** (`opds_setup_card`).
2. Tap **Add reading app** (`opds_setup_add`), enter a device name (for example `Kindle Paperwhite`) and the
   account's current Quark password, and tap **Create password** (`opds_setup_create_submit`).
3. In the one-time setup dialog, switch between available catalog addresses (Home Wi-Fi, LAN IP, Remote access),
   toggle **Show address QR code** (`opds_setup_qr_toggle`), copy the catalog address, username, and reading app
   password, switch between the **KOReader**, **Moon+ Reader**, and **Kobo** setup tabs, and tap **Done**.
4. Tap the **Remove** button (`opds_setup_remove_<id>`) beside `Kindle Paperwhite` and confirm.

**Expected result:**

- **Reading apps & e-readers** is visible only when the account holds the Books app grant.
- Submitting the wrong current Quark password shows an inline error without creating a credential.
- The one-time setup dialog shows the grouped Crockford Base32 password once (with a note that lowercase without
  dashes works and that it only opens Books), plain-words setup steps for KOReader, Moon+ Reader, Kobo, and other
  apps, and a QR code that encodes only the catalog URL and never the password.
- Closing the dialog lists `Kindle Paperwhite` with its 4-character prefix, creation time, and last-used status.
- Confirming **Remove** revokes the credential immediately and removes it from the list.

**Notes:** Backed by `OpdsSetupService`, `OpdsSetupController`, `OpdsSetupSection`, and the `quark_widgets`
components `OpdsSetupSectionCard`, `OpdsSetupCreateDialog`, and `OpdsSetupRevealDialog` (#4921).

### JN-BK-085: Keep a book reading aloud with the screen off

**Preconditions:** JN-BK-083 passes in the iOS or Android app, with Read Aloud playing.

**Steps:**

1. Lock the phone, or switch to another app, and listen across a sentence and a chapter boundary.
2. On the lock screen or the media notification, press **Pause**, **Play**, **Next** and **Previous**; press a
   headset's play/pause button.
3. Unlock the phone and return to the book.
4. With Read Aloud paused, start a song in Music, then stop Read Aloud and look at the lock screen again.

**Expected result:**

- The voice keeps reading with the screen off or the app in the background, and the place is saved as it goes.
- The lock screen and the Android media notification show the book's title, its author, the chapter being read and
  the cover. **Pause** and **Play** pause and resume the voice; **Previous** and **Next** go back and forward one
  sentence.
- Returning to the app shows the page the voice has reached, with the spoken sentence highlighted; no pages turn
  while the screen is off.
- Music and Read Aloud never show at once: whichever started playing last has the controls, and when it stops the
  other's paused item comes back.
- In a browser Read Aloud stays a foreground feature and shows no system controls.

**Notes:** Phase 2 of [docs/design/read-aloud.md](../design/read-aloud.md) (#5429). `MediaSessionCoordinator` shares
the one `audio_service` handler between `MusicPlayerController` and `ReadAloudController`, which both report a
`MediaSessionItem` to their own `MediaSession`.

---

### JN-BK-086: Find the books you have marked

**Preconditions:** JN-BK-048 and JN-BK-049 pass. The account has bookmarked or highlighted in at least one EPUB and
one PDF.

**Steps:**

1. Open Books and tap **Notes**.
2. Tap an EPUB in the list.
3. Close the book.
4. Tap a PDF in the list.
5. Sign in as an account that has marked nothing and open **Notes**.

**Expected result:**

- Step 1 lists every book the account has bookmarked, highlighted or written a note in, the one marked most recently
  first. Each row shows the cover, title and author, and how many marks it holds, such as "12 highlights · 3 notes ·
  1 bookmark"; a count at zero is left out, and "notes" counts the marks that carry a note. A phone pulls the list to
  refresh.
- Step 2 opens the book in the reader with its notebook already showing (JN-BK-051), so a mark is one tap away.
- Step 3 returns to the Notes tab.
- Step 4 opens the PDF in the PDF viewer with its notebook showing.
- Step 5 reads "No notes yet" and says how a mark is made.
- A book that was deleted, is on a drive that is not attached, or that the account can no longer read is left out of
  the list. Its marks are kept and the book returns to the list when it can be read again.
- Another account's marks are never counted, an admin's included.

**Notes:** `GET /api/v1/reading/annotations/books` (`ReadingAnnotationsService.listMarkedBooks`, #5454) answers at
most 200 books with `bookmarks`, `highlights`, `notes` and `lastMarkedAt`. The tab is `BookNotesBody` over
`BookNotesController`; rows are `QuarkBookListRow` (`book_tile_<id>`), and the empty state is `book_notes_empty`. A
book opens at `/read/<path>?notebook=1`, a PDF at `/view/<path>?notebook=1`, both with `from=/books/notes`.
