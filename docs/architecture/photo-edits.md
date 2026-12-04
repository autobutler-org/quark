# Photo edits: Save, Save as copy and Revert

<!-- cspell:ignore photorenderutil photoretouchutil -->

Every photo editing tool finishes the same way (#4163): the person chooses **Save**, which applies the edit to the
photo, or **Save as copy**, which writes it as a new photo. A saved edit is a real, rendered image file. The Quark
does not keep an edit as instructions to apply at view time, so every client, `/frame` and a share link show the
edit without knowing one was made. `pkg/util/photoeditutil` holds the logic, and `internal/server/api/v0/photos/`
serves it.

This page describes what each tool calls when the person is done, the render pipeline a tool that renders on the
Quark goes through, the tools built on it, and the viewer's **Revert to original** and **Download original**, which
work on any photo an edit was saved over.

## What is stored, and where

```text
Trip/
  beach.jpg                    ← the photo, holding the saved edit
  beach (edited).jpg           ← a Save as copy: an ordinary photo
  .quark-originals/
    beach.jpg                  ← the file beach.jpg held before its first Save
```

- **Save** puts the rendered file at the photo's own path and name. Albums, favorites, shares and the stored
  rotation are keyed on the path, so they stay with the photo. The file that was there is copied to
  `.quark-originals/<name>` beside it first, unless an original is already kept: a second Save replaces the photo
  again and leaves the first original, the camera's, alone.
- **Save as copy** writes `<name> (edited).<ext>` beside the photo, or in a folder on the same drive the person
  picks, as ` (1)`, ` (2)` and so on when the name is taken. It never replaces a file. The photo that was edited
  is not read or written. The copy is an upload like any other: it shows up in Photos and joins no album.
- **Revert** writes the kept original back over the photo, byte for byte, and then removes the kept copy.
- **`.quark-originals` is reserved** the way `.quark-versions` is: `storageutil.IsInternalName` names it, so the
  listings, the recursive walk, the file-name index, Photos, search and folder zips all skip it. Folder sizes
  count it, because it takes up real disk space. A path inside it is refused as a photo to edit.

## The rendered file

The request body of `POST /photos/edit` is the rendered image, streamed to disk and never held in memory. Whether a
tool renders on the client or on the Quark is that tool's choice: a renderer on the Quark calls
`photoeditutil.Store.Save` with its own reader.

- The first 512 bytes name the format: JPEG, PNG, WebP, GIF or BMP. Anything else is `415`.
- **Save** needs the photo's own format, because the photo keeps its name: a JPEG cannot take the place of
  `IMG_1.heic`. A mismatch is `422`, which a client answers by offering Save as copy.
- **Save as copy** keeps the photo's extension when the content is in that format and takes the content's own
  otherwise, so a JPEG rendered from a HEIC lands as `IMG_1 (edited).jpg`.

## Rendering on the Quark

A tool that renders its edit on the Quark goes through `pkg/util/photorenderutil`, so every such tool reads, orients
and writes a photo the same way, and only the pixels differ.

- **`Decode`** reads the photo's EXIF orientation and decodes it once through `photoutil.DecodeImage`, which refuses
  an image over the decode budget (`413`). A format it cannot decode, such as HEIC or camera RAW, is `415`. The tool
  sees the photo upright (`Photo.At`, `Photo.Size`), the way a person does, whatever orientation the file carries.
- **The tool is a `Renderer`**, whose `Render` fills a rectangle of the upright output. The pipeline asks for one
  band of stored rows at a time as the encoder reads them, so the output is never held whole beside the source. A
  tool that reads around each pixel asks for taller bands through `Output.BandRows`.
- **What is written.** A JPEG stays a JPEG in its stored frame, so its EXIF orientation still applies. It keeps its
  EXIF, ICC profile, JFIF and comments. The EXIF's embedded thumbnail (IFD1) and maker note are zeroed and IFD1 is
  unlinked, because both are pictures of the photo before the edit. XMP, the multi-picture index and Adobe's
  transform are dropped. A PNG stays a PNG with no metadata. Anything else is written as a JPEG, so only **Save as
  copy** can hold it (`422` on Save).
- **`Save`** pipes the encoder into `photoeditutil`'s `Save` or `SaveCopy`, so the kept original, Revert, events and
  backups work as for an uploaded edit.

The geometry editor (#4206) was written alongside this package with a private copy of the same pipeline. Moving it
onto `photorenderutil` is #4515.

## Retouch: blur and pixelate

`POST /photos/edit/retouch` (#4207) hides regions a person draws, to share a photo without a face or a house number.
The edit is a list of regions, each a rectangle, an ellipse or a freehand outline in fractions of the upright
photo, with an effect and a strength, applied in order. `pkg/util/photoretouchutil` renders it and
`quark_widgets`' `PhotoRetouchRenderer` previews it with the same integer math, held to the same bytes by
`pkg/util/photoretouchutil/testdata/vectors.json`.

- **Blur** is three box blurs approximating a Gaussian. **Pixelate** sets each pixel to the mean of its square block,
  on a grid from the photo's top-left corner. Only pixels whose centers lie inside the shape change.
- **The floor.** A region's blur standard deviation is at least 0.4% of the photo's long side and an eighth of the
  region's short side; a block is at least 0.8% of the long side and a sixth of the short side. A face or a line of
  text drawn around closely comes out as a smear or a few flat blocks, whatever its size. Strength raises that up to
  four times, capped at 3% (blur) and 6% (blocks) of the long side.
- **Tiles.** For each band, the renderer walks the regions from last to first to find the area each one has to read,
  applies only the regions that reach the band, and copies the band out. A region far from a band costs it nothing.
- **Undo, redo and removal** live in the editor (`PhotoRetouchController`): each region drawn and each removal is a
  step, and only the regions as they stand are sent on save.
- **Redaction and the original.** Save keeps the unedited photo in `.quark-originals`, which anyone who can read the
  folder can download. The editor says so under the tools: share the photo as it shows, never **Download original**.

## Order of writes

| Step           | What happens                                                                    | A crash here leaves                               |
| -------------- | ------------------------------------------------------------------------------- | ------------------------------------------------- |
| Save, 1        | Copy the photo to `.quark-originals/<name>`, refused if one is there            | The photo untouched, perhaps with a copy of itself kept |
| Save, 2        | Stream the edit over the photo through `vfs.Write` (temp file, fsync, rename)   | The old photo or the new one, never part of each  |
| Revert, 1      | Stream the kept original over the photo the same way                            | The edited photo, original still kept             |
| Revert, 2      | Delete the kept original                                                        | The reverted photo with its original still kept; a second Revert finishes |

Revert writes the original rather than renaming it into place, so the photo's modified time moves forward. The
thumbnail cache and the backup mirror both read a modified time that went backwards as "nothing changed", and a
rename would bring back the original's old time. The cost is that a reverted photo carries the time of the revert.

Save, Save as copy and Revert each publish `upload` for the file they wrote, so open clients, the photo index, the
thumbnail version and the backup mirror all see the change. Work on one photo runs under one lock, from a fixed
set of striped mutexes on the `photoeditutil.Store` in `deputil.Dependencies`.

## Following the photo

`Store.Watch` subscribes to the event bus, on every drive:

- **Rename or move** (`move`): the kept original moves to `.quark-originals/<new name>` beside the photo's new
  path. An original already there belonged to the file the move replaced, and gives way. A folder move needs
  nothing: its `.quark-originals` travels inside it.
- **Trash** (`delete`): the original stays where it is, so restoring the photo from the trash brings Revert back
  with it. A trashed folder takes its originals into the trash.
- **Permanent delete** (`trash_changed`): for each folder that has had a delete since startup, an original is
  removed when its photo no longer exists and no trash item would restore to that path.

## Backups

A kept original is the only copy of the camera's bytes, so a backup holds it although no listing shows it.
`storageutil.IsBackedUpInternalName` names the folder, and `walkBackedUp` in `pkg/backup` is the walk that visits
it. The snapshot run, its manifest, verify, restore and the live mirror's reconcile all use that walk, and the
mirror copies a folder's originals whenever it copies something in the folder. So a restored photo can still be
reverted. `.quark-versions` is not backed up: it is history that retention prunes anyway.

## Access

| Method | Route                 | Needs                                                              |
| ------ | --------------------- | ------------------------------------------------------------------ |
| `POST` | `/photos/edit` with `mode=replace` | write on the photo                                    |
| `POST` | `/photos/edit` with `mode=copy`    | read on the photo, write on the folder the copy goes to |
| `POST` | `/photos/edit/retouch` | as `/photos/edit`, by its `mode`                                  |
| `POST` | `/photos/edit/revert` | write on the photo                                                 |
| `GET`  | `/photos/metadata`    | read on the photo; `originalPath` is set once an edit was saved over it |
| `GET`  | `/files/download`     | read on the folder; this is how **Download original** fetches `originalPath` |

Access is granted on a path and everything under it, so whoever can read a photo's folder can read its kept
original, and nobody else can.

## Known gaps

| What happens                                                        | Result                                                                |
| ------------------------------------------------------------------- | --------------------------------------------------------------------- |
| A file is uploaded over an edited photo, or to the path of one waiting in the trash | The kept original stays, so the new file offers Revert to a photo it never was |
| A photo is moved to another drive                                   | Its original stays on the first drive, hidden, and Revert is gone     |
| A move event is missed (subscriber overflow, restart)               | The original is left at the old path until a delete in that folder sweeps it |
| An edited photo is renamed while live sync mirrors the drive        | The mirror keeps the original under the old name until its next full pass copies it under the new one |
| Revert                                                              | The stored rotation, which is an instruction and not part of the file, is kept |
| A redacted photo saved over                                         | Its kept original still shows what was hidden, to anyone who can read the folder, until **Revert** or the photo is deleted |
