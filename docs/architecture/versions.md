# File version history

Version history (#1173) keeps earlier copies of a file so a user can look back at one and put it back. It is
generic: any file on the internal device can carry versions. The slide, sheet and doc editors are the first to
use it, and they get automatic snapshots on save. `internal/versions` holds the logic and serves it at
`/api/v1/versions`.

## What is stored, and where

A file's versions sit in a hidden store beside it, one directory per file:

```text
Documents/
  pitch.qslide                         ← the file
  .quark-versions/
    .quark-version-policy.json         ← the folder's own retention, when it sets one
    pitch.qslide/
      index.json                       ← what the store holds
      20261005T101530Z-3f9a0c1d.snap   ← one snapshot: a byte-for-byte copy
      20261005T114502Z-81be22f0.snap
```

- **A snapshot is a copy of the file's bytes**, streamed with `io.Copy` through `pkg/vfs`. It is never held in
  memory. The `.snap` extension keeps the content search from indexing it as a second copy of the document.
- **`index.json` lists the snapshots**, newest first: `id`, `createdAt`, `size`, `sha256`, `kind` (`auto` or
  `named`), an optional `label`, and `authorId`, the account that made it. It is written through the VFS, so it
  lands with the same atomic temp-then-rename every other write uses. It is read through a 1 MiB limit, and an
  entry whose id is not in the shape the store mints is ignored, so a hand-edited index cannot point outside
  the store.
- **An id is a UTC timestamp plus 8 random hex digits** (`20261005T101530Z-3f9a0c1d`). Ids sort by time, and
  a snapshot's file name is derived from its id and nothing else. An id that does not match that pattern is
  refused before it touches a path, which shuts out traversal through the id (`../x`, `%2e%2e`, and so on).
- **`.quark-versions` is reserved** the way the old `.trash` is: `storageutil.IsInternalName` names it, so the
  listings, the recursive walk, the file-name index, by-type and recent, photos, books and folder zips all skip it.
  Folder sizes still count it, because it takes up real disk space.

## Snapshots

`Snapshot(path, kind, label)` copies the file's current bytes into its store.

- **Dedupe.** A file whose SHA-256 matches the newest snapshot's is not copied again. The call reports the
  existing snapshot with `created: false`.
- **Auto snapshots are rate-limited** to one per file every `AutoSnapshotInterval` (10 minutes, a constant in
  `versions`). The clock is the newest auto snapshot's `createdAt` in the index, so the limit survives a
  restart and needs no memory state.
- **Named snapshots** carry a label and skip the rate limit. Only named snapshots can be deleted by hand.
- **The save hook.** When something replaces a `.qslide`, `.qsheet` or `.qdoc` on the internal device, the old
  content is snapshotted (`auto`) *before* the new bytes replace it. So the history holds the states you saved
  over, and the live file is always the newest state. Four things replace a file, and all four run the hook
  (#2992): the multipart upload with `overwrite` (how all three editors save), the last chunk of an upload
  session opened with `overwrite`, a move or rename onto a taken name, and an XLSX conversion with `overwrite`
  onto an existing `.qsheet`. The PPTX import never replaces: it lands under a free name. The hook needs no client change. A
  failed snapshot is logged and never fails the save. It is an `auto` snapshot like any other, so the rate limit
  and the dedupe apply. Serial-addressed devices do not snapshot. Nothing copies a file over another one: the
  only copy, a photo's duplicate, always lands under a free name.

## Retention

`Prune` runs after every snapshot. It removes auto snapshots only, named ones are kept, and so is a file's
newest version whatever its age:

- beyond the newest `MaxVersions` of the folder's policy (default `MaxAutoVersions`, 50),
- older than its `MaxAgeDays` (default `MaxAutoAge`, 90 days),
- the oldest ones while the store is over `MaxStoreBytes` (256 MiB per file). No folder can raise this.

### Per-folder retention (#4713)

A folder can keep more or fewer automatic versions than the default: 1 to 200 per file, for 1 to 1825 days.
The policy covers the files directly in the folder, not its subfolders. It is a small JSON file,
`.quark-versions/.quark-version-policy.json`, beside the stores it governs, so it moves, trashes and restores
with the folder and needs no table. `storageutil.IsInternalName` reserves the name, so no file can have a store
that collides with it and the sweep never takes it for an orphan. A policy equal to the default removes the
file. A file that will not parse, or holds values outside the bounds, is ignored for the default.

Changing a policy removes nothing in the request. The flow is:

1. `GET /versions/retention/preview` walks the folder's stores under each file's lock and counts what the
   new policy would remove: files, versions and bytes. It deletes nothing.
2. The app says that in plain words, and asks before anything is removed.
3. `PUT /versions/retention` writes the policy and queues a `version-retention` job.
4. The job runs `ApplyRetention`: it reads the policy as it is when the job runs, and prunes each store under
   its file's lock through `commit`, which writes the index before deleting `.snap` files. Every delete goes
   through the VFS.

The job and the preview treat a store whose file is gone the same way the trash sweep does: one whose file
waits in the trash is left alone, so the file comes back with its history, and one whose file is gone for
good is removed whole, named versions included; the preview counts those files apart (`deletedFiles`), so
the app can say so. If the trash cannot be listed the job fails rather than guess.

### The space versions use

- **Per file**: the version history sheet adds up the sizes of the versions it lists.
- **Per folder**: `GET /versions/retention` returns the files, versions and bytes in the folder's stores,
  a trashed file's included, since it is all space on the disk.
- **In total**: the storage breakdown counts everything under a `.quark-versions` directory as `versions`,
  whatever kind of file it copies.

A named snapshot that would take the store over `MaxStoreBytes`, even with every auto snapshot gone, is refused
(`413`). Prune writes the index first and deletes `.snap` files after it. A crash in between leaves an
unreferenced `.snap`, never an index entry with no file, and the next prune removes the stray.

## Restore

`Restore(path, id)` puts a snapshot back:

1. Snapshot the current content as `auto`, labeled `Before restore`, bypassing the rate limit (dedupe still
   applies). So every restore can be undone by restoring that snapshot, and restoring a restore works the
   same way.
2. Stream the snapshot over the file through `vfs.Write`. For the `files` namespace that is
   `storageutil.WriteFileAtomic`: a temp file beside the target, fsynced, then renamed over it. A failed or
   interrupted restore leaves the old file whole.
3. Publish `upload` for the file on the event bus, so open clients, the content index and the file-name index see
   the change.

Snapshot, restore, delete and prune for one file run under one lock. The `versions.Store` on
`deputil.Dependencies` holds a fixed set of striped mutexes, so concurrent saves cannot interleave index
writes.

A save holds that lock from its snapshot until its write lands (#4716). The save hook returns a release, and
all four paths that replace a file call it once the write has landed or failed. So a save and a restore of one
file never interleave: a restore that starts while a save is streaming waits for it, then backs up what the
save wrote. The lock is held while the save's bytes stream in from the client. Only the versioned documents
take it, and they are small. A slow save delays a restore of that file, and the saves and restores of the
few other files whose paths share its stripe (one in 64).

### A backup replacing a changed file

Folder backup (#5576, [design](../design/computer-backup.md)) replaces files of any type, so it asks for more than an
editor's save does. It opens an upload session with `overwrite` and `baseSha256`, the SHA-256 of the copy it sent
last. Only a session with that field behaves this way; every other upload is as described above.

- **The old copy is kept, whatever the file type.** The last chunk runs `Store.KeepReplaced` in place of the save
  hook. It skips the 10-minute limit, so no change is lost to it. Dedupe and the folder's retention still apply.
- **A failed snapshot refuses the replacement** with a `500`, and the old file stays. The session stays open, so
  sending the last chunk again tries both steps again.
- **A file that is no longer the base is refused** with a `412`, when the session is opened and again at the last
  chunk, which ends the session. Nothing is written or snapshotted. The client then sends the file with `keepBoth`.
  If the file already holds the upload's own `sha256`, a replacement whose answer was lost, opening the session
  answers `existing` instead.
- **Where no version can be kept, both copies stay.** On a USB drive, or when the copy being replaced is over
  `MaxStoreBytes`, the session is opened as `keepBoth`: nothing is compared or replaced, and the new file lands under
  a free numbered name. Limiting how often such a file is sent is the client's job.

`upload_sessions.base_sha256` holds the base, and the row's `overwrite` is false. During a rolling upgrade the previous
release may take the last chunk; it then refuses the taken name with a `409` rather than replacing the file without
keeping it.

### A save from a known copy

`POST /files/upload` with `overwrite=true` takes an optional `baseSha256`, the SHA-256 of the copy an edit started
from (#5388). A file that no longer holds that content, or no longer exists, answers `412`, and nothing is
written, snapshotted or published. It works for any file on any device, versioned or not.

- **The save hook looks before it snapshots.** With `baseSha256` the hook hashes the file under the lock above
  and takes no snapshot when it differs, so a refused save adds nothing to the history.
- **The write is what refuses.** `vfs.WriteOptions.IfMatch` checks the hash before it reads the upload, and
  again when the new bytes are on disk, right before the rename. That second check and the rename hold a striped
  lock on the host path (`pkg/vfs/internal/hostfs`), which every replacing write, move, trash and delete in a
  device namespace also takes for its own rename or remove. It is never held while bytes stream in. So a
  WebDAV `PUT`, a chunked upload, a restore, or an upload without `baseSha256` cannot land between the check
  and the replacement.
- **What it does not cover.** The path lock is per process. Two instances sharing a files mount are serialized
  by the advisory lock behind the versions lock, which only `.qslide`, `.qsheet` and `.qdoc` on the internal
  device take, and a program writing to the disk outside Quark takes neither. If a document is trashed, deleted
  or moved away while a save of it is streaming, the save is refused, but the snapshot of the copy it matched
  has already been taken and stays.

The document editor names its base on every save (#5391). `DocumentSaveController` keeps the hash of the copy the edits
started from: the downloaded file, then the last save that landed. A `412` is not always someone else's change, since a
save can land while its answer is lost. So the controller reads the document back first. When it holds something sent
from this editor since the base, that becomes the base and the save goes on; otherwise auto-save stops and the user
chooses. The sheet and slide editors do not send `baseSha256` yet, so there the last save still replaces the file.

## Following the file

`Store.Watch` subscribes to the event bus:

- **Rename or move** (`move`, internal device): the store moves from
  `<old dir>/.quark-versions/<old name>` to `<new dir>/.quark-versions/<new name>`. A store already at the
  destination belonged to the file the move replaced, and holds the snapshot the save hook just took of it. The
  two are merged into one history, newest first, so the move can be undone by restoring that snapshot. A folder
  move needs nothing: its `.quark-versions` directories travel inside it.
- **Trash** (`delete`): the store stays where it is, so restoring the file from the trash brings its history
  back. A trashed folder takes its stores into the trash with it.
- **Permanent delete** (`trash_changed`, from emptying the trash, deleting one item, or the 30-day expiry):
  for each folder that has had a delete since startup, a store is removed when its file no longer exists and
  no trash item would restore to that path. So emptying the trash frees a trashed file's history. A folder
  whose delete came before a restart is swept by its next retention job instead.

## Failure modes

| What happens                                     | Result                                                                 |
| ------------------------------------------------ | ---------------------------------------------------------------------- |
| Crash mid-snapshot                               | The temp file is discarded; index and file untouched                   |
| Crash between index write and stale `.snap` delete | Stray `.snap`, removed by the next prune                             |
| Crash mid-restore                                | The atomic write leaves the old file; the pre-restore snapshot exists  |
| Snapshot fails during a save                     | Logged; the save goes through without a history entry                  |
| Snapshot fails while a backup replaces a file    | The replacement is refused and the old file stays                      |
| A save lands while a restore is running          | Cannot happen: the save holds the file's lock from its snapshot to its write, so the restore waits and backs the save up |
| `index.json` corrupt or hand-edited              | Read as empty or filtered to valid entries; the next snapshot rewrites it |
| Events missed (subscriber overflow, restart)     | A store can be left behind at an old path. Moves are not replayed; a store orphaned by a missed event lingers until a later delete in that folder, or the folder's next retention job, sweeps it |
| Crash mid retention job                          | Each store is committed on its own, index first; the rest are untouched, and a retry finishes them |
| Cross-device move                                | History stays on the internal device and is swept once the trash no longer holds the path |

## Access

The caller needs **read** access to a file to list its versions or download one, and **write** access to take a
snapshot, restore, or delete one. This is the same `accessutil` check every file endpoint makes. A file the
caller cannot see answers `404`, one they can see but not change answers `403`. Admin is not required.

| Method   | Route                              | Needs |
| -------- | ---------------------------------- | ----- |
| `POST`   | `/api/v1/versions`                 | write |
| `GET`    | `/api/v1/versions?path=`           | read  |
| `GET`    | `/api/v1/versions/:id/content?path=` | read |
| `POST`   | `/api/v1/versions/:id/restore?path=` | write |
| `DELETE` | `/api/v1/versions/:id?path=`       | write (named versions only) |
| `GET`    | `/api/v1/versions/retention?path=` | read on the folder |
| `GET`    | `/api/v1/versions/retention/preview?path=&maxVersions=&maxAgeDays=` | read on the folder |
| `PUT`    | `/api/v1/versions/retention`       | write on the folder |

## In the app

Files opens the history from a file's menu (`lib/widgets/file_versions/file_versions_sheet.dart`, journeys
JN-FB-046 and JN-FB-052). The slide editor opens the same sheet from its bar (#4714, JN-SL-042), so a version
means one thing in both: the file as the Quark saved it. The editor saves unsaved edits before it opens the
sheet, so the newest state is what is on screen. A restore reloads the deck and empties the editor's undo
history; the way back is the "Before restore" version, not undo, so the two histories never overlap. A folder's menu opens its retention instead
(`lib/widgets/file_versions/folder_versions_sheet.dart`, JN-FB-055). Previews and comparisons hold bytes, never a path, so nothing they show can write to
the file. A comparison downloads either one saved version and the live file, or any two saved versions picked in
the sheet (#3155), up to 5 MB each, and diffs text on the device
(`lib/utils/line_diff.dart`): a longest common subsequence after the shared first and last lines, bounded so a
large rewrite shows as removed then added rather than costing the device memory. A Quark doc, sheet or slides
is diffed as its text (`lib/utils/quark_document_text.dart`). Images, SVG and PDFs are shown side by side
instead. Previews reuse the editors' renderers in read-only form (`lib/widgets/file_versions/`): the document
page, the spreadsheet grid and the slide canvas, and pdfrx reading the bytes (`PdfViewerPage.bytes`).

Office documents are the exception to holding bytes (#4738): the app has no reader for them, so the Quark reads
the version. `GET /previews/document`, `/previews/part`, `/previews/slides` and `/previews/sheet` take an optional `version` id and
open that snapshot through `versions.Store.Open`, whose `vfs.File` the zip readers take as an `io.ReaderAt`, so
nothing is buffered. The read check is the live file's, and a version with a `serial` is refused because only
the internal drive keeps history. A Word, ODT or RTF version draws in `QuarkDocumentView` with its pictures
fetched from the version; a PowerPoint version is converted to slides and drawn like a `.qslide`. An Excel
version (#4745) is converted to the `.qsheet` "Open as Quark sheet" would write, streamed out as `xlsxutil` reads
its rows and stored nowhere, and drawn in the read-only spreadsheet grid. Compare diffs the text of both, read
the same way, so neither side's size limits it.

## Why not the database

AGENTS.md makes a table the last resort, and nothing here needs one. A snapshot is file content, so it belongs
on disk next to the file it copies, where it shares the file's device, backups, trash and moves. A row would
have to be kept in step with all of those. The index is small and only ever read per file, so a JSON file
beside the snapshots answers every query the API makes. Deleting the store directory removes the history
completely, with nothing left behind in the database.
