# Correcting a book's details

**Status: Accepted** (#4899, part of #4824). The owner chose Option B, and the [answers](#the-owners-answers) are at the
end. Correcting the title, authors and series (#5228) and choosing a cover (#5229) are built. Renaming an author (#5230)
is not yet.

## The problem

Books shows what a book says about itself, and real libraries are messy: a book titled "Unknown", an author spelled
two ways, a series with no numbers, a missing cover. A person should be able to fix that from **About this book**
(JN-BK-020), and one rule holds throughout: the book file is never changed (#4817).

## The answer in short

1. **A correction is a row in a new `book_edits` table**, keyed by drive and path (Option B).
2. **It belongs to the book.** Everyone who can see the book sees it, and only someone who can change the book's file
   can make one.
3. **Two spellings of an author can be merged** in one step, from the author's page, with **Undo**.
4. **It survives the trash.** A book put back from the trash comes back corrected.

## What exists today

- **`book_library` is derived** (#4884). `ReadMetadata` (`internal/books/metadata.go`) takes the book's own metadata,
  lays a Calibre `metadata.opf` over it, and falls back to the file name. The table can be dropped and rebuilt, so a
  correction stored only there would be lost at the next read of the file.
- **Everything reads that table.** The grid, search, sort, the author and series pages, and the cover route
  (`PrepareBookCover`) all use the one row per book.
- **A move does not re-read the book.** `MoveBooks` rewrites the row's path and keeps its values.
- **The reader does not use the table.** Its title comes from the EPUB, through the book's manifest, and an
  audiobook's comes from its tags.
- **Photos met the same question three times.** Corrected dates and places (`photo_edits`, #4174 and #4175), captions
  (#4176) and Live Photo key frames (#4159) are all rows that describe the photo, move with it and are deleted with
  it. Key frames were first proposed as files. They were built as rows, picture included, so that no second store had
  to be kept in step.

## Where a correction lives

### Option A: Calibre files beside the book

Write `metadata.opf` and `cover.jpg` in the book's folder, the form Quark already reads.

- **For:** it needs no table, it travels with the folder, and Calibre understands it.
- **Against:**
  - It puts files the person did not make into their folders, and could overwrite the ones Calibre made.
  - It works only when the folder holds one book. A flat folder of 200 EPUBs, the messy library this is for, could
    not be corrected at all.
  - `ReadMetadata` skips empty fields, so an OPF cannot say "this book is in no series".

### Option B: a `book_edits` table (recommended)

One row per corrected book, keyed by `(device_serial, rel_path)` like `photo_edits`.

- **For:**
  - It works for any book on any drive, whatever else is in the folder, a read-only drive included.
  - `reading.MovePath` already carries a book's rows through every move and rename, between drives too. This is one
    more table in it.
  - Merging an author across 80 books is one transaction. It happens or it does not.
  - The database dump in every backup holds it, and so does `quark bundle export`.
- **Against:**
  - It is a table, which `AGENTS.md` asks us to avoid.
  - A drive moved to another Quark, or a folder copied off with a laptop, leaves its corrections behind. So does a
    book renamed outside Quark.
  - The rows about a file are dropped when it goes to the trash, as reading progress and photo edits are today, so
    keeping corrections takes work of its own. See [In the trash](#in-the-trash).

### Option C: write into the book

- **Against:** it breaks the rule that a book file is never changed, makes every backup store the book again, cannot
  work on a read-only drive, and needs a writer for each format Quark reads. Rejected.

### Option D: a hidden folder beside the book

The ticket asks whether `pkg/util/sidecarutil` already gives this a home. It nearly does. It keeps
`.quark-originals` and `.quark-versions` beside the files they belong to, moves them with the file, and keeps them
while the file waits in the trash. Corrections could go in `.quark-books/<file name>`, with the cover beside it.

- **For:** no table, no visible files, any number of books per folder. A correction goes with the drive to another
  Quark, and comes back with a book restored from the trash.
- **Against:**
  - A move to another drive leaves the hidden file behind. The version history has this gap today
    ([Version history](../architecture/versions.md)).
  - `Follow` handles files only, so renaming an audiobook that is a folder loses its correction.
  - A move whose event is missed, over a restart for example, leaves the file behind too.
  - A merge is one file write per book, with no way to make all of them or none.
  - It still needs the write to be mirrored into `book_library`, so there are two stores to keep in step.

### Why B

`AGENTS.md` allows the database for data that cannot be managed reliably in files. Option A cannot hold a correction
for most messy folders, and Option D loses one in two ordinary moves unless `sidecarutil` learns both. Option B is
right in those cases with code that already exists, and it is the answer this repository has reached each time for
photos.

Option D is the one to pick if corrections must travel with a drive. The rest of this page holds for either.

## How a correction works

```sql
CREATE TABLE book_edits (
    device_serial TEXT NOT NULL DEFAULT '',
    rel_path      TEXT NOT NULL,
    title         TEXT,              -- NULL in any column: not corrected
    authors       TEXT,              -- a JSON array, as in book_library
    series        TEXT,              -- '' is "in no series"
    series_index  DOUBLE PRECISION,  -- 0 is "no number"
    cover         BYTEA,             -- a JPEG the Quark encoded
    cover_version TEXT,              -- a hash of it, for the thumbnail address
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_by    BIGINT REFERENCES users (id) ON DELETE SET NULL,
    PRIMARY KEY (device_serial, rel_path)
);
```

- **It is laid over the book's own details when the row in `book_library` is written**, as the last and most trusted
  source. The grid, search, sort, authors, series and next-in-series then follow with no change to their queries.
  `book_library` can still be dropped and rebuilt, from the files and `book_edits` together.
- **Saving updates `book_library` at once** and publishes `book_library_changed`, so open screens follow. A scan that
  is reading the same book at that moment must not put the old title back, so the scan takes the correction in the
  same transaction that writes its row.
- **Only the fields a person changed are stored.** A corrected title does not freeze the author. A field set back to
  what the book says is cleared, and a row with nothing left in it is deleted.
- **A correction beats Calibre.** Someone who later fixes the same field in Calibre sees Quark's value until they
  choose **Use the book's own details**.
- **Replacing the file keeps the correction,** because it is about the book at that path. A copy of a book starts from
  its own details.
- **The reader and the audiobook player show the corrected title and authors,** which needs the manifest to apply the
  correction too.
- **A drive that is unplugged keeps its corrections.** Only its `book_library` rows go.

### In the trash

A trashed file is addressed as `.trash/<trash name>/...`, so a correction can follow the book there and back, a whole
folder of books included.

- **Trashing** moves the rows to the trash path before the delete is answered (`trash.FinishDelete`). The cleanup that
  drops reading progress and the rest leaves `book_edits` alone.
- **Restoring** moves them to wherever the book lands, before the event that has the book indexed again, so it never
  shows its old title in between.
- **Deleting from the trash**, emptying it, and the purge after 30 days drop them. A new book later saved at the old
  path starts from its own details.

### On the screen

**About this book** gains **Edit details**, shown only to someone who can change the file. It opens a form with the
cover, the title, the authors (one per line, in order), the series and the number in the series. Under a corrected
field it says what the book itself says: "The book says: Unknown". **Use the book's own details** drops every
correction after asking.

The author and series fields suggest names already in the person's library. That stops most second spellings before
they start.

### The cover

A person picks a picture from their device. The Quark decodes it within its usual limits and keeps its own JPEG, at
most 1,600 pixels on the long side, so nothing from the upload is served as it came. The thumbnail cache serves it
like any other cover. The listing has to send a cover version for the thumbnail address, or phones would go on
showing the old cover from their own cache. That version is a hash of the picture, and is empty for a book that
shows its own cover.

Nothing is looked up on the internet. A cover or title search would tell a third party what the household reads.

## Who can correct, and for whom

**Everyone sees one correction, and it takes write access to the book to make it.** That is `accessutil.Write` on the
book's path, the check photo rotation and photo dates use. A title is a fact about the book, so two people sharing a
library should not see it under two names.

The alternative, a correction per person, would let a child with read access fix their own view. It would also make
the author list, series counts and search different work for every account, and nobody else would gain from the fix.
Each person's own shelves already have a place in collections (#4894).

## Merging two spellings of an author

**Yes, from the author's page.** **Rename author** asks for the new name. If the library already has that author, it
says so: "Move 12 books to Ursula K. Le Guin?" The same action corrects a misspelled name that has no twin.

- It writes a corrected author list for each book, replacing only that name and keeping co-authors and their order. A
  book that ends up with the same name twice keeps it once.
- It changes the books the person can write to. If others stay behind, it says how many of the books they can see
  were left: "3 books are in folders you can't change."
- It ends with **Undo**, which puts back exactly what each book had. This matters because two merged authors cannot
  be told apart afterwards by name.
- It is one request and one transaction, for at most 1,000 books, and reads no book files.

Considered and not chosen: a rule that every "Le Guin, U." is always shown as "Ursula K. Le Guin". It would catch
books added later, but it reaches books the person cannot change, it joins two real people who share a name, and it
needs a screen of its own to find and undo. A book added later with the old spelling shows as a second author again,
and one more rename fixes it.

## Deliberately not covered

- **Publisher, date, language and description.** The table can gain columns when someone asks.
- **Editing the title or series of many books at once.** Numbering a series is one book at a time.
- **Writing corrections out for Calibre** or into a downloaded copy.
- **Removing a cover** so the drawn one shows. Picking a better one covers it.

## Build tickets

| Ticket | What | Waits for |
| --- | --- | --- |
| #5228 | Correct a book's title, authors and series | built |
| #5229 | Choose a cover for a book | built |
| #5230 | Rename an author, or merge two spellings, across books | #5228 |

## The owner's answers

1. **Is a new table acceptable?** Yes, Option B.
2. **Is a correction for everyone, and does making one need write access to the book?** Yes to both.
3. **Is it acceptable that a book restored from the trash comes back without its corrections?** No. It must come back
   with them.
