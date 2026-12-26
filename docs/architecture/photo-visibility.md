# Archive and private collection

Each account can take photos out of its everyday view without deleting anything (#3499). The marks live in
`photo_visibility`, one row per account, photo and mark, and `pkg/util/visibilityutil` reads them. A mark only ever
changes the view of the account that made it. Every other account, an admin included, sees the photo exactly as
before, so hiding a photo from someone else is still the job of folder access (`accessutil`).

## The rules

| | Archived | Private |
| --- | --- | --- |
| The account's library, month sections and photo search (`GET /photos`, `q=`) | out | out |
| The account's albums and album counts, Favorites included | **stays** in the albums it is already in, until the account removes it there | out |
| The account's favorites listing, duplicates review, album and library exports | out of duplicates and of the export's "not in an album" folder; in its albums' folders | out |
| Its thumbnail, preview, metadata, download, stat, video routes, folder and selection zips, Files recent, by type and search | served | 404 to the account until it unlocks |
| Listed in | `GET /photos?collection=archived` | `GET /photos?collection=private`, 403 until unlocked |
| Files folder listing | listed where it was filed | listed where it was filed (name only; opening it is the 404 above) |

A photo can carry both marks. It is then listed in the private collection only, and removing the private mark
leaves it archived. Removing a mark deletes its row, so the photo's visibility is exactly what it was before the
mark. Marking never touches the file, its album rows or any other account's rows.

## Unlocking

`POST /photos/private/unlock` re-checks the account's auth key with `authutil.VerifyPassword`, spending from the
sign-in rate limit, and opens the private collection on that one session for `visibilityutil.UnlockWindow`
(10 minutes). The open sessions live in memory on `Dependencies` (`PhotoUnlocks`), keyed by session id and bound to
the account, so a restart locks everything and HTTP Basic, which has no session, never unlocks.
`POST /photos/private/lock` closes it early. A download token remembers whether the session that asked for it was
unlocked, so a zip fetched with a token minted while locked never carries a private photo.

Putting a photo in the private collection never needs the unlock. Taking one out does, so a signed-in device left
lying around cannot reveal one.

## Derived data

- **Thumbnails and previews** share one on-disk cache keyed by file, not by account. That is safe because the
  read check, and now the private check, run before the cache is consulted (`thumbnails/get_thumbnail.go`). A
  private photo's thumbnail is never sent `immutable`: it gets `no-cache`, so a browser or proxy cache asks again,
  and the lock answers, every time it is shown. The app clears its own copies (#4487): marking a photo private,
  and locking or leaving the Private view, runs `purgeCachedPhotos` (`lib/services/private_photo_purge.dart`),
  which forgets the thumbnails on disk and decoded, the bytes held in memory, both renditions on disk (kept albums'
  too), the photo in the list kept for the next visit, every album's cached items and Flutter's image cache. On the
  web the browser's HTTP cache is the browser's; the `no-cache` above is what keeps it honest.
- **Copies** a locked account cannot make: copy, save-as-copy, clip export, trim, transcode, collage and
  animation all need the photo served first.
  An unlocked account's copy, edited copy, exported clip, collage or animation carries the source photo's marks.
- **Moves, the trash and permanent deletes** carry or drop the marks with the access rows, in the same transaction
  (`accessutil.MoveRows`, `accessutil.DeleteRows`), so a private photo stays private in the trash and after a
  restore.
- **Backups.** `library_backup.db` carries `photo_visibility`, so a restore brings the marks back.
- **Not filtered:** `POST /photos/known-hashes` and `POST /files/known-hashes`, so a backup does not upload a hidden
  photo again, and the `/events` stream, which carries paths and no content.
