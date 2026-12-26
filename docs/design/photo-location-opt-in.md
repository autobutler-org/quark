# Photo locations are opt-in

**Status: Proposed** (#3572). The first slice is built with this document: the Locations list honors the
switch on the Quark itself, and a new account no longer starts with an admin's choice. The rest is listed
under [Slices](#slices) and waits on the [open questions](#open-questions).

## The problem

Many photos carry the place they were taken, saved by the phone or camera inside the file. That is useful: it
puts photos on a map and groups them into trips. It is also sensitive: it shows where someone lives, works and
goes to school.

The owner's decision on #3572 (2026-11-14, the revised one) is:

- Every account starts with photo locations **off**. Quark does not store where an account's photos were taken
  until that person turns it on in Settings. No admin can turn it on for someone else.
- The first time someone opens Photos, a one-time message says locations are off and how to turn them on.
- While it is off, the map, trips, location editing and location search are hidden for that account. Turning
  it off again removes what Quark had stored.
- The photo files themselves are never changed either way.

The issue was written before any location was stored. Since then the map (#3557), trips (#4187), location
edits (#4175), place names (#4334), removing location from downloads (#4177) and a per-account map switch
(#4277) have all shipped. So this is no longer "decide before the first column exists". It is "bring what
exists in line with the decision".

## What exists today

### Where a photo's location is read, kept and shown

| Place | What happens | Honors the switch today |
| --- | --- | --- |
| `photo_hashes.latitude`, `longitude` (migration 061) | The library index reads each photo's position once and keeps it, one row per photo, for every photo in the library. | No. Stored for everyone. |
| `photo_edits` (migration 072) | A location someone set or removed by hand (#4175). Applies to everyone who can see the photo. | No |
| `user_settings.tripHome` | The home point trips are measured from, per account. | It is only used when trips are. |
| `GET /photos/locations` | Every placed photo the caller can read, with counts. | **Yes, from this change.** Before it, only the app hid the view. |
| `GET /photos/trips`, `/photos/trips/:id` | Trips worked out from stored positions. | Yes |
| `GET /photos/metadata` | Reads the position from the file each time, adds the nearest town, and returns both. Works through shared albums too. | No |
| `POST /photos/location` | Sets, removes or reverts a hand edit. | No |
| The viewer's info panel | Shows the place, a small map, **Open in Maps** (which hands the position to an outside maps app when tapped) and **Edit location**. | Only the small map |
| Downloads, zips, **Send a copy** | Remove location by default (`removeDownloadLocation`, JN-PH-042). | Separate setting, already privacy-first |
| Original files on the drive | Never changed. Anyone who opens the file in Files, or copies the drive, gets what the camera wrote. | Not applicable |
| Place names | Looked up in a table inside Quark (`internal/photos/places.tsv.gz`). Nothing is sent anywhere. | Not applicable |

Not confirmed in this spike, and listed so the build checks them: whether cached thumbnails keep any position
(they are decoded and re-encoded, so probably not), whether videos carry a position anywhere Quark reads, and
whether any log line prints a position.

### The switch that exists

`photoMapEnabled` in an account's settings, shown as **Settings › Photo map › Show photos on a map** (#4277):

- An account that never chose follows an admin default, and that default is **on** unless an admin turned it
  off (`settingsutil.GetPhotoMapDefaults`). This is the opposite of the decision.
- Off hides Locations and Trips in the app and makes `/photos/trips` answer with nothing. Until this change
  `/photos/locations` still answered in full.
- It decides nothing about storage. Positions are stored for every photo whatever anyone chose.
- A new account started with a copy of the settings of the admin who created it, this switch included.

### Photos have no owner, but folders do

A row in `photo_hashes` is "this file", not "this person's photo". Two accounts that can both read a folder
share its rows. What Quark does know is who owns a **folder**: `ListPathOwners`, already used to split storage
use by person (`usageByOwner` in `internal/photos/library.go`). That is the only honest meaning of "an
account's photos" available without a new table: **the photos in folders that account owns.**

## Options

### Option A: the switch only hides, storage stays

Flip the default to off and make every endpoint honor the switch. Positions stay stored for the whole library.

- **For:** small, and it can ship now. Turning it on is instant.
- **Against:** it does not do what was decided. "Quark does not store where your photos were taken" would be
  untrue, and the wording in Settings would have to say something weaker.

### Option B: store positions only for folders whose owner opted in (recommended)

The switch is per account and off unless that person turned it on. The index keeps a position only for a photo
in a folder owned by an account whose switch is on. A person sees a location only when **their own switch is
on and the photo's position is stored**, which means the owner's switch is on too.

- **For:** it is the decision, said in terms the code already has. No new table: folder owners exist, and the
  position columns stay where they are. One rule answers "who can see what": both sides opted in.
- **Against:** turning it on is not instant, because the photos have to be read again. Folders owned by a
  group need their own rule (see open questions). The index has to re-check when a folder changes owner.

### Option C: one household switch decides storage, accounts can only hide

What the first technical read on the issue proposed. The owner replaced it the same day: nobody should be
able to turn location on for someone else. Not recommended.

## Recommendation

**Option B, reached through Option A's steps**, so each step is safe to ship on its own:

1. Make the switch honest everywhere it already exists (this change, and slice 2).
2. Make it off by default, with the one-time message (slice 2).
3. Stop storing, and remove what is stored, for accounts that are off (slice 3).

### Answers to the issue's questions

1. **Where location is read and kept:** the table above.
2. **Default:** off, on a new install and after an upgrade. An account that already turned the switch **on by
   its own choice** stays on. An account that never chose becomes off, even where the admin default was on,
   because following a default is not opting in. The one-time message tells them where it went.
3. **Scope:** per account only. The admin default for on/off goes away. An admin keeps the one household
   choice that is about the outside world: whether OpenStreetMap may be offered for map pictures.
   A viewer sees a photo's location only when both the viewer and the folder's owner have it on.
4. **Turning it off:** takes effect at once and removes the stored positions for that account's folders, and
   any location that was **set by hand** on those photos. A hand-made "location removed" mark is kept, since
   it holds no position and keeps the photo unplaced if the switch comes back on. The account's trip home
   point is removed too. Turning it on reads the photos again in the background, and the Locations view
   already shows "still reading" counts for that.
5. **Original files:** never changed. The switch is about what Quark stores and shows.
6. **Sharing and export:** unchanged. Downloads, zips and **Send a copy** already remove location unless the
   person chose to keep it (JN-PH-042). **Open in Maps** disappears with the rest of the location row when
   the switch is off.
7. **Location features when off:** Locations, Trips, the small map, the place line, **Edit location** and any
   future location search are hidden, and their endpoints answer with nothing. Counts are left out too:
   "2 of 3 photos have a location" says something on its own.

### Wording

The audience is not technical. No "GPS", "EXIF", "index" or "metadata" in anything a person reads.

- **Setting:** rename the section from **Photo map** to **Photo locations**. Switch: **Use where my photos
  were taken**. Under it: "Off, Quark does not keep or show where your photos were taken. On, your photos
  appear on a map and are grouped into trips. Your photo files are not changed either way."
- **One-time message, first visit to Photos** (from the issue): title **Photo locations are off**. Body:
  "Quark doesn't use where your photos were taken until you turn it on. Turn it on in Settings to see your
  photos on a map." Buttons: **Open Settings** and **Not now**. Shown once per account and remembered on the
  Quark, so it does not come back on a second phone.
- **Turning it off:** "Turn off photo locations? Quark will forget where your photos were taken, including
  places you set by hand. Your photo files are not changed." Buttons: **Turn off** and **Cancel**.

## Slices

Each is one reviewable pull request. Difficulty follows the ticket convention.

1. **Built here.** `GET /photos/locations` answers with no points and no counts for an account whose switch is
   off, the way `/photos/trips` already does. A new account no longer copies `photoMapEnabled` from the admin
   who made it. Backend only, no change to what anyone sees in the app.
2. **Off by default, and the switch covers the viewer.** `ResolvePhotoMap` ignores the admin on/off default.
   `GET /photos/metadata` leaves out the position and place, and `POST /photos/location` is refused, when the
   caller's switch is off. The app hides the location row and **Edit location**, drops the admin "on by
   default" switch, renames the section, and shows the one-time message (a new `photoLocationsNoticeSeen`
   account setting). Backend at the bottom of a stack, app above it.
   **Difficulty: standard (well-scoped, but it touches the viewer, Settings and Photos).**
3. **Store only for accounts that opted in.** The index keeps a position only when the photo's folder owner
   has the switch on. Turning it off clears the columns and the hand-set positions for those folders. Turning
   it on clears `taken_checked` for them so they are read again. A migration clears stored positions for
   every account that is off at upgrade.
   **Difficulty: hard (design judgment: folder ownership, group folders, and moves between owners).**
4. **Tidy up.** Retire `photoMapDefaults.enabled` from the API a release after slice 2. Stop copying
   `tripHome` and `tripOverrides` to a new account: a home point is a location too.
   **Difficulty: mechanical.**

## Risks

- **A feature people use goes quiet after the upgrade.** The map and trips disappear for anyone who never
  touched the switch. The one-time message is what makes that acceptable, which is why the default does not
  flip in slice 1.
- **Slice 3 deletes data.** Stored positions can be read again from the files. Hand-set positions cannot, so
  the turn-off message says so.
- **Between slices 2 and 3 the wording must not promise too much.** Until storage follows the switch, the setting
  says "does not show", and gains "does not keep" with slice 3.
- **The files still hold the location.** Anyone with access to the folder in Files can read it from the file.
  The setting text says the files are not changed, and removing it from copies that leave is JN-PH-042.

## Open questions

1. **Folders owned by a group**, the household shared library included. Proposed: no position is stored for
   them until this is decided. The alternatives are "stored when every member has opted in" (surprising when
   someone joins) or "stored when the person who added the photo has opted in" (Quark does not record who
   added a photo).
2. **Photos outside any owned folder**, such as a USB drive's top level. Proposed: treated like a group
   folder, so not stored.
3. **An account that used the map under the old default.** Proposed above: off, with the message. The
   alternative is to keep it on for accounts that opened Locations before, which Quark does not record.
4. **Does turning it off need a second confirmation** when the account has hand-set locations, or is the one
   message enough? Proposed: one message that names them.
