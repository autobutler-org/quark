# Photo edits: Save, Save as copy and Revert

Every photo editing tool finishes the same way (#4163): the person chooses **Save**, which applies the edit to the
photo, or **Save as copy**, which writes it as a new photo. A saved edit is a real, rendered image file. The Quark
does not keep an edit as instructions to apply at view time, so every client, `/frame` and a share link show the
edit without knowing one was made. `pkg/util/photoeditutil` holds the logic, and `internal/server/api/v0/photos/`
serves it.

This page describes what each editing tool calls when the person is done, the viewer's **Revert to original** and
**Download original**, which work on any photo an edit was saved over, and the light and color adjustments
(#4204), the first tool, which the Quark renders.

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

`pkg/util/photorenderutil` is the pipeline a tool that renders on the Quark finishes through. It decodes the photo
once, through `photoutil.DecodeImage` and its decode budget, and shows it to the tool upright by its EXIF
orientation. The tool draws its output a band of rows at a time, and the pipeline encodes each band as it comes and
streams the result into `photoeditutil`'s Save or Save as copy, so the result is never held whole beside the
decoded photo. A JPEG stays a JPEG in its stored frame and keeps its EXIF (without the embedded thumbnail and maker
note, which would show the photo before the edit), its color profile, JFIF and comments; a PNG stays a PNG;
anything else is written as a JPEG, so it can only be saved as a copy.

## Light and color (#4204)

`pkg/util/photoadjustutil` applies seven sliders, each a number from -1 to 1 that the person sets, 0 leaving the
photo alone: highlights, shadows, whites, blacks, local contrast, vibrance and tint. There are no automatic values.
`POST /photos/edit/adjust/preview` draws the editor's preview, a JPEG no larger than 1280 pixels on its long side
by default; `POST /photos/edit/adjust` renders the photo at full size and saves it. Both run the code below, so the
preview is what Save writes. Each takes an IO semaphore decode slot, since each decodes the whole photo.

Each channel is sRGB-encoded, from 0 to 1, and transparent pixels pass through. The luminance L is
0.2126 R + 0.7152 G + 0.0722 B. For each pixel, in this order:

1. **Tint** scales red and blue by 1 + 0.1 × tint and green by 1 − 0.1 × tint.
2. **Tone curve.** L moves to T(L), the clamp to 0 to 1 of
   L + blacks × 0.15 (1 − L)³ + shadows × 0.945 L (1 − L)² + highlights × 0.945 L² (1 − L) + whites × 0.15 L³,
   made to never fall as L rises. Shadows and highlights move the tone by at most 0.14, at one-third and
   two-thirds luminance; blacks and whites move the ends by 0.15. The curve is tabulated at 1025 points and read
   with linear interpolation.
3. **Local contrast** adds 0.4 × localContrast × (0.5 − M) × 4 T (1 − T), clamped to 0 to 1. M is the
   luminance of the pixel's surroundings: the photo's upright luminance averaged onto a grid 128 cells on its long
   side, blurred by three box blurs of radius 5 cells each way (about 5% of the photo's long side), and read
   bilinearly at the pixel's center. The mask is built from the full photo for the preview too.
4. The color is scaled by the new luminance over L, which keeps its hue, and each channel is clamped to 0 to 1. A
   black pixel becomes the gray of its new luminance.
5. **Vibrance** moves each channel away from the luminance Y of the result by a factor of
   1 + vibrance × (1 − S), S being its largest channel minus its smallest, and clamps it.

A preview pixel is the average of the photo pixels it covers, adjusted, so it differs from the full render
averaged down only where the adjustment bends sharply inside one preview pixel.
`pkg/util/photoadjustutil/testdata/vectors.json` holds test vectors: a uniform photo, its settings and the color
it must become within 1 of 255, worked out from the formula above by a separate implementation. The tests run each
through the save and the preview, and compare a scaled-down preview of a varied photo with its full render.

A 50 MP JPEG save peaked at 143 MiB of heap above what the process held before it (the decoded photo is most of
it), measured by `TestSaveHeapAt50MP` with `QUARK_HEAP_TEST=1`.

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
