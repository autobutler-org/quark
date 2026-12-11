# Photo media type views

**Status: Built** (#4178), backend and app in one pull request. The owner delegated the open questions; each
choice and its reason is under [Decisions](#decisions). Covers ready-made views by kind of media: videos, Live
Photos, screenshots, RAW, panoramas, selfies, slow motion.

## The problem

A household library mixes every kind of picture a phone makes. Someone looking for "that slow-motion video of the
dog" or "the panorama from the lake" has to scroll the whole timeline. Phones answer this with fixed views by kind
of media. Quark has the facts to do the same without looking at a single pixel: the file name, the file type, and
the camera's own notes in the file's headers.

The ticket asks for seven views, listed under a **Media types** heading in the album sidebar, each shown only when
it has something in it. They are fixed views, not rules the person writes. #3570 (rule-based collections) has a
**Screenshots** preset and #3500 (cleanup review) also looks for screenshots, so "screenshot" has to mean the same
thing in all three places.

## What existed before

- **Listing.** `photos.ListPhotos` (`internal/photos/library.go`) walks the library, through the in-memory file
  index when one is built, and keeps `image/*` files. With `IncludeVideos` it lists videos too, each with
  `IsVideo` and `DurationMs` (#3428), and the app already asks for them, so videos sit in the main timeline.
- **Live Photos.** The same walk pairs `IMG_1.HEIC` with `IMG_1.MOV` and sets `HasLiveVideo`, and a motion photo
  with the clip inside it sets it too (#3502). The companion clip is never listed on its own.
- **Headers.** `ExifData` (`internal/photos/library.go`) has `LensModel`, `Width`, `Height` and the `GPano`
  tags. `videos.ProbeSource` returns a video's `Framerate` from its container header, with no decoding.
- **Panoramas.** `DetectProjection` (#4505) marks a panorama or a 360 photo from its `GPano` tags or its aspect
  ratio, and the backfill stores it in `photo_hashes.projection` for the grid's badge.
- **The library index.** `photo_hashes` holds one row per library photo: hashes, `taken_at`, `taken_checked`,
  `motion_video_bytes` and `projection`. It is a **cache** of what the file says. The backfill (`BackfillHashes` in `internal/photos/library.go`)
  fills it in the background, and a move or delete drops the row.
- **Sidebar.** `PhotoLibrarySidebar` in `packages/quark_widgets/lib/src/photos/`, shown as the wide layout's pane
  and in a phone's library sheet (`PhotoLibrarySheet`).

## How each view decides

Every rule reads only the file name, the file type, and headers. Nothing is recognized from the picture.

| View | Rule | Needs headers? |
| --- | --- | --- |
| **Videos** | file type `video/*`, not a Live Photo's companion | no |
| **Live Photos** | `HasLiveVideo` | no |
| **RAW** | `storageutil.IsRawImageExtension`, the RAW list Quark already keeps | no |
| **Screenshots** | the file name or a folder says so (the Screenshots preset's clues), **or** iOS's `UserComment` "Screenshot", **or** a PNG with no camera `Make`/`Model` whose long side over its short side is 1.6 to 2.34 and whose short side is at least 640 pixels | name and folder: no; comment and size: yes |
| **Panoramas** | `DetectProjection` finds a panorama or a 360 photo: `GPano` tags, or wider than 2.5:1 once turned upright | yes |
| **Selfies** | `LensModel` names a front camera ("front camera", "FaceTime") | yes |
| **Slow motion** | a video whose container says 120 frames per second or more | yes (video header) |

### One matcher, three callers

The rules live in one place, `photos.MediaKinds(MediaFacts) MediaKind`, returning a bit set
(`internal/photos/media_kinds.go`). It takes values already read, never a path to open, so it is a pure
function with a table test per rule over real fixture bytes. The screenshot name and folder clues
(`photos.ScreenshotNamePatterns`, `ScreenshotFolderNames`) and the glob and folder matchers moved there from
the collections code in `internal/albums`, whose **Screenshots** preset now starts from them, so a screenshot is the same file in the preset
and the view. #3500's cleanup queue calls `MediaKinds` when it is built.

## Where the kinds are stored

A `media_kinds` column on `photo_hashes` (migration `070_photo_media_kinds`, `INTEGER` on SQLite and `BIGINT` on
PostgreSQL), the `MediaKind` bit set, NULL until the file has been read:

- `readExifFacts` computes it wherever the EXIF is already read: the hashing backfill (`StorePhotoHashes`), the
  header-only pass (`backfillHeaders`), and the taken-date sort reading a fresh upload (`recordTakenAt`). A row
  whose `projection` or `media_kinds` is NULL has its headers read once more, so every existing photo is sorted on
  the first pass after the upgrade without rehashing.
- `BackfillHashes` now lists videos too and gives each video (not a Live Photo's companion) a row with no hashes,
  holding the kinds its container's frame rate gives it. Videos are not counted in `Scanned` or the index status,
  which are about photos. Duplicate detection reads only rows with a hash, and
  `TestMediaKinds_StoredListedAndCounted` checks the video rows stay out of it.
- The listing ORs what the walk knows (name, type, Live Photo flag) with the stored bits, so a view is a filter
  over values in memory and one query, never a header read.

## API

- **`GET /api/v0/photos?kind=<kind>`** filters the existing listing: `videos`, `live`, `screenshots`, `raw`,
  `panoramas`, `selfies`, `slow-motion`. Sort, paging, search (`q`), tags, favorites and the access filter work
  unchanged. `kind=videos` and `kind=slow-motion` list videos whatever `includeVideos` says. An unknown kind is a
  400. `GET /photos/timeline` takes it too, since it shares the listing's parameters.
- **`GET /api/v0/photos/kinds`** returns `{counts, pending}`: a count per kind for the calling account, counting
  only what it can read in its library (folders setting and `collection` apply), and how many files have not had
  their headers read. A file not read yet counts only under the kinds its name and type give it.

## Frontend

- **Sidebar.** `PhotoMediaTypeList` (keys `photo_media_type_<kind>`, `photo_media_type_pending`) in a new
  `mediaTypes` slot of `PhotoLibrarySidebar`, below Archive and Private and above the albums. Its rows are the
  sidebar's own `AlbumSidebarViewTile`, so they look like **All photos** and **Recently added**. It draws nothing
  when every count is zero. While `pending` is above zero it reads "Still sorting some photos".
- **Phone.** The library sheet shows the same sidebar, so the section is there with no extra code.
- **State.** The view is `PhotoFilter.kind`, the filter that already narrows the library by tag and favorite
  (#3567): the library listing, its paging, the timeline and the search all send `kind=` with no new code path.
  `PhotosController.showMediaType` sets it, and leaves a smart album; opening an album, a smart album or **All
  photos** clears it. The grid's title reads the view's label.
- **Copy.** **Videos**, **Live Photos**, **Screenshots**, **RAW**, **Panoramas**, **Selfies**, **Slow motion**.

## Decisions

The owner delegated these; each is the simplest option that satisfies the ticket.

1. **Videos join the main timeline.** Already true: the app has asked for `includeVideos=true` since #3428's
   frontend landed, so nothing changed here. **Videos** and **Slow motion** are filters over that same listing.
2. **A column on `photo_hashes`, with video rows in it, not a new table.** `photo_hashes` is already the one
   derived row per file with the move and delete bookkeeping; a second table with the same key and lifetime for one
   integer is what AGENTS.md calls a last resort.
3. **Selfies ship with the lens rule**, iPhones and Macs only in practice, and the row hides when nothing matches,
   which on an Android-only household is always. Leaving it out would drop one of the ticket's seven views for a
   rule that is right whenever it fires.
4. **A panorama is what the grid's badge already calls one** (`DetectProjection`, #4505: `GPano` tags or wider
   than 2.5:1), not the proposed 2:1 and 4,000 pixels. The badge shipped after this doc was written; one rule
   means the view and the badge never disagree. 360 photos count as panoramas.
5. **A screenshot by size alone counts only for a PNG**, and only one with no camera named in its headers and a
   screen's shape (16:10 to 21:9, short side 640 pixels or more). A JPEG at a phone's size is more often a saved
   picture. A list of exact phone resolutions would need upkeep with every new phone.
6. **No section collapse, and no `?view=` URL.** **Recently added**, the closest existing view, has neither, and
   seven rows at most do not need folding. A view in the URL would be a second page-to-controller sync path beside
   `?album=`; it can come later for smart albums and media types together.

## Stacking

Shipped as one pull request in two commits, backend then app, rather than the three tickets first proposed: the
matcher, the storage and the routes are one reviewable backend change, and the app change is a widget, a filter
field and a controller method.
