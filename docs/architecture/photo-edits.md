# Photo edits: Save, Save as copy and Revert

Every photo editing tool finishes the same way (#4163): the person chooses **Save**, which applies the edit to the
photo, or **Save as copy**, which writes it as a new photo. A saved edit is a real, rendered image file. The Quark
does not keep an edit as instructions to apply at view time, so every client, `/frame` and a share link show the
edit without knowing one was made. `pkg/util/photoeditutil` holds the logic, and `internal/server/api/v0/photos/`
serves it.

This page describes what each editing tool calls when the person is done, and the viewer's **Revert to original**
and **Download original**, which work on any photo an edit was saved over. The first tool, perspective and lens
correction, is under [Geometry](#geometry-perspective-and-lens) below.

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

## Geometry: perspective and lens

**More** › **Fix perspective and lens** in the photo viewer (#4206) straightens a photo's perspective and corrects its
lens, and the Quark renders the result: `POST /photos/edit/geometry` takes the settings as JSON, not an image.
`pkg/util/photogeometryutil` holds the math and the renderer; `PhotoGeometry` in `quark_widgets` is the same math in
Dart for the preview.

### The settings

Every slider runs from -1 to 1. Points are fractions of the photo's upright width and height, and inside the math a
point is measured from the center in units of half the diagonal, so a corner is at radius 1 whatever the photo's
shape and size. That is why a preview 2048 px wide and a 50 MP original give the same result.

| Setting       | What it does                                                                                       |
| ------------- | -------------------------------------------------------------------------------------------------- |
| `vertical`    | Above 0 the top edge of the photo is drawn in by up to 35% each side and stretched to fill the frame; below 0 the bottom |
| `horizontal`  | The same for the right edge, above 0, or the left                                                  |
| `corners`     | Four points, top-left clockwise, that become the photo's corners; they take the place of the sliders |
| `distortion`  | The lens model `r_d = r_u (1 - k + k r_u²)` with `k = -0.2 × distortion`: above 0 removes barrel distortion |
| `vignette`    | A gain of `1 / (1 + k r²)` with `k = -0.5 × vignette`: at 1 a corner is brightened twice over       |
| `cropToClean` | Crops to the largest centered rectangle, in the photo's proportions, with nothing empty in it     |

The keystone sliders and the corners are one mechanism: each describes the quadrilateral of the photo that a
projective transform (a homography, solved from the four point pairs) stretches onto the frame. A slider only ever
draws an edge in, so it never reaches outside the photo. The corners editor starts from the quadrilateral the sliders
describe, and moving a slider afterwards goes back to the sliders.

### Order

The corrections apply in a fixed order, from the camera's side out:

1. The EXIF orientation, so every setting is in the photo as it is shown.
2. Lens distortion and vignetting, which belong to the lens that took the photo.
3. Perspective, so the corners are placed on the lens-corrected photo.
4. The crop to the clean rectangle.

The editors that come later in the epic (#4157) slot in after this: straighten, the crop a person draws, and the
quarter turn come after the crop to the clean rectangle. The stored rotation (#1014) still applies on top when the
photo is shown, as it does to any photo; the editor works on the photo as the file shows it.

### Rendering on the Quark

Each output pixel is mapped back to the point of the source it comes from and sampled bilinearly. The source is
decoded once, through `photoutil.DecodeImage` and its limits, and the output is an `image.Image` whose pixels are
rendered 16 rows at a time as the encoder asks for them, so the result never exists whole in memory. The encoder
streams into `Store.Save` or `Store.SaveCopy` through a pipe, so everything above (the kept original, the atomic
write, the events) applies unchanged.

- A JPEG is written as a JPEG at quality 92, in its stored frame with its EXIF orientation, so its JFIF, EXIF and ICC
  profile segments and comments are copied over as they were. XMP is not: a motion photo's XMP points at a video the
  new file does not carry. Nor are the multi-picture index, gain maps and Adobe's color transform segment.
- A PNG is written as a PNG, upright, without its metadata.
- Anything else the Quark decodes (WebP, GIF, BMP, TIFF) is written as a JPEG, so only **Save as copy** can keep it,
  and Save is `422`. HEIC and RAW do not decode and are `415`.

### Preview and save agree

The preview draws the photo as a triangle mesh on a 48 × 48 grid, each vertex textured from the source point the
same mapping gives; between vertices the mapping is linear, within a pixel of the exact one on a 2048 px preview. The
vignette gain is a per-vertex color, with a second, additive pass where it is above 1.
`pkg/util/photogeometryutil/testdata/vectors.json` holds mapping vectors both the Go and the Dart tests check, and the
Go tests photograph a grid of straight lines through a lens model and a tilted view, correct it through the whole
save path, and require every line to come out straight within 1 px on a 600 × 400 photo.

### Not yet

- **Automatic lens profiles.** The lensfun database (CC-BY-SA, as files beside the binary, credited on the About
  page) is the decided source; it is a follow-up.
- A JPEG's embedded EXIF thumbnail and its EXIF pixel dimensions are copied as they were, so after a crop they
  describe the photo before it.

## Access

| Method | Route                 | Needs                                                              |
| ------ | --------------------- | ------------------------------------------------------------------ |
| `POST` | `/photos/edit` with `mode=replace` | write on the photo                                    |
| `POST` | `/photos/edit` with `mode=copy`    | read on the photo, write on the folder the copy goes to |
| `POST` | `/photos/edit/geometry` | as `/photos/edit` for the same `mode`                            |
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
