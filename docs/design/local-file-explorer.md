# Browsing the photos and files on this phone

<!-- cspell:ignore persistable UTType -->

**Status: Proposed** (#5671, part of #1581). Nothing here is built. The owner has already settled the scope on #1581:
iOS and Android, entirely in the Flutter app, no backend, and nothing on the web. This document covers how that works,
and ends with the build tickets and the questions left for the owner.

## The design in short

1. **A page called On this phone.** It has two tabs, **Photos** and **Files**, at `/this-phone/photos` and
   `/this-phone/files`. It opens with no Quark, no account and no network.
2. **It shows what the phone lets it show.** Photos come from the phone's photo library. Files come from folders the
   person picks, because neither iOS nor Android lets an app like this one browse the whole disk.
3. **It only looks.** Version 1 opens, plays and shares. It does not edit, move, rename or delete.
4. **Nothing leaves the phone.** The page makes no network request, builds no index and records nothing about what it
   showed. The two exceptions are the phone's own iCloud download and a share, and both need a tap.
5. **It is separate from demo mode.** The demo (#5668) shows samples and pretends to be a Quark. This page shows real
   things and does not.

## What exists to build on

Read from `main` at `0396bd47a`, and from the open pull request for #5668 (#5693). Nothing was run on a phone for this
document.

| Piece | What it gives | What is missing for this |
| --- | --- | --- |
| `photo_manager` | The photo library on both systems: permission, albums, paged listing, thumbnails, media URLs | Its iOS thumbnail request allows an iCloud download (`fetchThumb` in `PMManager.m`). See [Privacy](#privacy). |
| `PhotosController.deviceAssets` | The phone's own photos beside the Quark's in Photos | It stops at 200 items, lists images only, and returns nothing when the person allowed only some photos (`isAuth` is false for a limited grant) |
| `PhoneBackupLibrary` | A full paged listing, the limited-access state and the sheet that changes it | It builds the whole list before returning, asks for photo location, and keeps one shared map of the last listing. All three are right for backup and wrong here. |
| `PhotoGrid`, `PhotoGridSection` (`quark_widgets`) | The grid with day headers, video badges and a `thumbnailBuilder` | Nothing |
| `ImageViewerPage`, `VideoViewerPage`, `PdfViewerPage` | The viewers for files on a Quark | They call services throughout. A small viewer for local items costs less than separating them. |
| `file_picker` | One-time picks for uploads | Folder picking is used on desktops only (`folder_picker_io.dart`), and a pick does not last past the session |
| `authRedirect` (`lib/router.dart`) | Lets `/terms` and `/privacy` through before it asks for a Quark | The new route needs the same pass |

## Platforms

| | Photos tab | Files tab |
| --- | --- | --- |
| iOS and iPadOS 15 and later | Yes | Folders the person picks |
| Android 7 (API 24) and later | Yes | Folders and files the person picks |
| Web | No entry, and `/this-phone` redirects to the sign-in page | Same |
| Linux, and later macOS and Windows | Same as the web | Same |

The platform code sits behind a conditional import with a stub, as `phone_backup_library.dart` does. The stub answers
"not supported", and every entry point and the route check that one answer. A browser never loads `photo_manager` or the
folder channel, and no page has its own `kIsWeb` test.

A desktop already has a file manager, so nothing is planned there.

## Permissions

The app asks for photo access when the person opens the Photos tab and taps **Show my photos**, never at launch. The
line above the button says what will happen: "Quark will ask to see your photos. They stay on this phone." The Files
tab needs no permission at all, because picking a folder is the grant.

### Photos

| | iOS | Android |
| --- | --- | --- |
| What is asked | Photo library access, `NSPhotoLibraryUsageDescription` | `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO` and `READ_MEDIA_VISUAL_USER_SELECTED` on 13 and 14 or later; `READ_EXTERNAL_STORAGE` before that |
| New declarations | None. The purpose text mentions only a Quark server and has to cover this use. | None |
| All photos allowed | The library and its albums | The same |
| Some photos allowed | Those photos, a line saying so, and **Choose more photos** (`presentLimited`) | The same, on Android 14 and later |
| Refused | An explanation and **Open Settings** | The same. The Files tab still works. |
| Changed while away | The page checks again when the app resumes | The same |

- **Location is not requested.** Backup asks for `ACCESS_MEDIA_LOCATION` to keep a photo's GPS position. This page never
  shows where a photo was taken, so it uses a request without it.
- **iOS shows its own reminder** when access is limited, the first time the app reads the library after a launch. Set
  `PHPhotoLibraryPreventAutomaticLimitedAccessAlert` in `Info.plist`, since the page has its own button. Phone backup
  has one too, so nothing is lost there.

### Files

**Android** uses the Storage Access Framework, which
[needs no manifest permission](https://developer.android.com/training/data-storage/shared/documents-files).

- **Add a folder** opens `ACTION_OPEN_DOCUMENT_TREE`. The app keeps the grant with `takePersistableUriPermission`, for
  reading only, so the folder is still there after a restart.
- Android 11 and later refuse three choices: the top of the phone's storage, the top of most SD cards, and the
  **Download** folder itself. A folder inside Download can be picked.
- Many people will be looking for Download. **Open a file** (`ACTION_OPEN_DOCUMENT`) reaches single files there, and the
  empty Files tab says so on Android.
- Grants end when the folder is moved or deleted. The page then shows the folder as unavailable, with **Remove**.

**iOS** uses `UIDocumentPickerViewController` for `UTType.folder`, as
[Apple describes](https://developer.apple.com/documentation/uikit/providing-access-to-directories).

- The app saves a bookmark for each folder and resolves it at the next launch. It calls
  `startAccessingSecurityScopedResource` around each read, with a matching stop, and reads through `NSFileCoordinator`.
- A stale bookmark is saved again. One that no longer resolves shows the folder as unavailable.
- People can also take access back in the phone's Settings, so every read can fail and has to say so.
- Whether a bookmark lasts across a restart is reported differently on Apple's own forums. The iOS ticket tests that on
  a real phone before the rest is built.

### Why not all files access on Android

`MANAGE_EXTERNAL_STORAGE` would show the whole disk. Google Play
[allows it for file managers](https://support.google.com/googleplay/android-developer/answer/10467955), subject to a
declaration and a review. This design does not use it. Quark is a client for a home server with a local page, so the
claim that managing files is its core purpose is weak, and a rejection would hold up every release of the app. It would
also ask a new person to trust the app with everything before it has shown them anything.

Quark already declares `READ_MEDIA_IMAGES` and `READ_MEDIA_VIDEO` for backup. Google Play
[limits them](https://support.google.com/googleplay/android-developer/answer/14115180) to apps whose core function needs
broad access to photos, and asks for a declaration. A gallery is one of its examples, so the declaration should name
this page beside phone backup.

## The page

### Getting in

- **From the sign-in page.** When no Quark is saved, **Browse this phone** sits under the connect form, above
  **Try demo**, with the line "No Quark needed. Your photos and files stay on this phone." With a Quark saved but signed
  out, it is a plain text link under the sign-in form.
- **From Settings, This device,** as a row called **On this phone**, for someone who is signed in. The row uses `push`,
  so the back button returns to Settings.
- **At launch.** Someone with no Quark should not pass the connect form each time. Entering from the sign-in page with
  no Quark saved stores a flag, `openOnThisPhone`. While it is set and no Quark is saved, the router opens `/this-phone`
  instead of `/login`. **Connect a Quark** or saving a Quark clears it.

It is not in the drawer. An app there needs a grant an admin can switch off (#5325), and an admin has no say over the
photos on someone's phone. The drawer also belongs to a signed-in account, which this page may not have.

### Layout

The top bar holds the title and, when no Quark is saved, a **Connect a Quark** chip. That is the only promotion on the
page: no banner, no pop-up and no counting of visits. `QuarkTabView` holds the two tabs.

**Photos** is a `PhotoGrid`, newest first under day headers, with an album picker above it. A tap opens the viewer, and a
swipe moves to the next item. Live Photos show their still. There is no search in version 1: iOS gives no useful file
names, and searching by content would need an index.

**Files** lists the folders the person added, then **Add a folder** and **Open a file**. Inside a folder it lists
folders first, then files by name, with size and date, and a breadcrumb back up.

| State | What the page shows |
| --- | --- |
| Loading | `QuarkLoader`, only before the first items arrive |
| No photos | "No photos on this phone yet." |
| No folders added | One sentence on what adding a folder does, and the two buttons |
| Folder unavailable | The folder's name, "Quark can't open this folder any more", and **Remove** |
| Item only in iCloud | A cloud mark; opening it offers **Download from iCloud** |
| Read failed | A sentence from `Errors.message`, and **Try again** |

### What opens in the app

| Kind | Version 1 |
| --- | --- |
| Photos, including HEIC | The phone's own decoder makes a picture sized for the screen, and a larger one on zoom |
| Videos | `video_player`, from the content URI on Android and the file on iOS |
| PDF | `pdfrx`, from a file |
| Plain text and Markdown source | Read-only text, up to 1 MiB |
| Everything else | Name, size and date, with **Open in another app** and **Share** |

Files are not bounded in size. The native side never sends a whole file over the platform channel. Video plays from its
own URI. A PDF is streamed to a temporary file, with a check for free space first. Text stops at its limit and offers
**Open in another app**.

## Privacy

This is the promise on the sign-in page, so it has to hold exactly.

- **No requests.** Code for this page may not import a service that talks to a Quark, or `package:http`. A test walks
  the imports from `lib/pages/this_phone_page.dart` and fails on one. A second test opens every state of the page and
  fails if an `HttpClient` is created.
- **The rest of the app keeps running.** For someone signed in, backup, music and events go on as they do on any page.
  They learn nothing from this page. With no Quark saved there is nothing for them to reach.
- **Finding a Quark is a separate thing.** The connect form looks for Quarks on the home network, which is what makes
  iOS ask about local devices. That is the sign-in page's work and stops when the person leaves it. A launch that goes
  straight to this page never starts it.
- **iCloud.** An iPhone may hold only a small copy of a photo and fetch the original from Apple. That is the phone's own
  traffic, to the person's own account. The page still waits for a tap before downloading an original.
  `photo_manager` allows the network for thumbnails too, with no setting to stop it that this review found. Ticket 1
  measures whether browsing the grid downloads anything. If it does, the thumbnail call goes through a small channel of
  our own that forbids it, not a fork of the plugin.
- **Folders in someone else's cloud.** On Android the picker is asked for local storage only (`EXTRA_LOCAL_ONLY`). iOS
  has no such filter, so an iCloud Drive file that is not on the phone gets the same mark and the same tap.
- **What is kept.** The folder grants with their names, the last tab, and `openOnThisPhone`. The folder list is left out
  of iCloud and Android backups, like offline books. No thumbnails on disk, no list of recent items, no hashes and no
  index.
- **What is cleaned up.** Temporary copies are deleted when the viewer closes, and any left behind at the next launch.
- **The app log** never gets a file name, a folder name or a photo id from this page. It records the kind of failure.
- **Shared phones.** Anyone who can open the app can open this page, as they can the phone's own gallery. It has no lock
  of its own.

`docs/privacy-policy.md` says photo access is used only for backup, uploads, freeing up space and downloads. The ticket
that adds the entry points updates that row in the same pull request, with the folder access added beside it. The
"we collect nothing" answers in both stores stay true.

## Demo mode

| | Demo mode (#5668) | On this phone |
| --- | --- | --- |
| Shows | Bundled samples | The person's own photos and files |
| For | Store reviewers, and seeing what a Quark does | Someone with no Quark, or away from it |
| How it works | A stand-in Quark whose requests `DemoHttpClient` answers | No Quark, no session, no requests |
| Pages | The whole app | One page |
| Permissions | None, and it hides the phone's photos | Photo access or a folder, after a tap |
| Network | Refused for the whole app | Not used by this page |

They share the place they start from, and nothing under it. Building this page as another stand-in Quark would mean
answering the Files and Photos API from the phone. Every feature a Quark has and a phone lacks would then need hiding:
sharing, tags, trash, versions, accounts. A mistake there could also send a real photo's name to a real Quark.

Two rules keep them apart:

1. **Never both at once.** The demo's banner says "sample data only", which would be false over someone's own photos.
   `/this-phone` joins the routes that end the demo in `authRedirect`, beside `/add-quark`. The Settings row is hidden
   during the demo.
2. **Reviewers get both.** The review notes point at **Try demo** for the app and at **Browse this phone** for the photo
   permission, which the demo never asks for.

## When the person gets a Quark

Nothing has to be moved out of this page, because it stores nothing. After the first sign-in the phone backup offer
(#5571) covers the photos, and the usual upload covers files. The folders stay in the list, on the phone.

A **Copy to my Quark** action is a natural next step once this has shipped. It is not in version 1, because it brings
the upload services into a page whose promise is that it has none.

## Code layout

- `lib/pages/this_phone_page.dart`: the page. A `ThisPhoneTab` enum implements `RouteTab`, and `tabbedRoutes` declares
  the route.
- `lib/controllers/this_phone_photos_controller.dart` and `this_phone_files_controller.dart`: state, paging and
  permission. Their platform calls are parameters, so tests pass fakes.
- `lib/services/this_phone_photos.dart` and `this_phone_files.dart`, each with an `_io` and a `_stub`. Photos are read
  200 at a time as the grid scrolls, so a library of 50,000 opens as quickly as one of 200.
- `ThisPhoneFilesChannel` in Kotlin and in Swift, with six calls: pick a folder, pick a file, list the grants, remove
  one, list a folder, and prepare an item for viewing or sharing. A small channel is preferred to a new plugin: it is
  the pattern the calendar and vault channels follow, and no dependency gains access to the person's files.
- Paths never cross the channel as free text. Dart holds a grant id and a document id, and the native side refuses an id
  outside the grant.
- New visual parts go in `packages/quark_widgets`, with gallery entries and tests.

## Build tickets

Drafts, in dependency order, each one reviewable pull request. File them as sub-issues of #1581 once this is approved.
Photos (1 to 3) can ship before Files (4 to 6).

| # | Ticket | Blocked by | Size | Difficulty |
| --- | --- | --- | --- | --- |
| 1 | Photos grid at `/this-phone/photos` | | M | standard |
| 2 | Viewer for local photos and videos | 1 | M | standard |
| 3 | Entry points, privacy policy and journeys | 2, #5668 | S | standard |
| 4 | Folder access on Android | | M | hard |
| 5 | Folder access on iOS | | M | hard |
| 6 | Files tab and file viewers | 2, 4, 5 | M | standard |
| 7 | Store declarations and review notes | 3 | S | mechanical |

### 1. feat: show the phone's photos without a Quark

- The route, its pass through `authRedirect` before the host and terms checks, and the redirect on other platforms. No
  entry point yet, so nobody reaches a half-built page.
- The photos service and controller: full, limited and refused access, albums, paging, and a check on resume.
- `PHPhotoLibraryPreventAutomaticLimitedAccessAlert`, and the two network tests from [Privacy](#privacy).
- Measure on an iPhone with **Optimize iPhone Storage** on whether thumbnails download anything, and write the result
  on #1581.
- Done when: with no Quark saved, the grid shows every allowed photo and video at both test viewports. In a web build
  the route lands on the sign-in page.

### 2. feat: view and share the phone's photos and videos

- A pager with zoom, video playback, **Share**, and the iCloud mark with its download button.
- Temporary files deleted on close and at launch.
- Done when: a HEIC, a Live Photo, a 4 GiB video and an iCloud-only photo each open or say why not, and memory stays
  flat while the video plays.

### 3. feat: offer Browse this phone on the sign-in page

- The sign-in button and link, the Settings row, `openOnThisPhone`, and the rule that ends the demo.
- The iOS purpose text, `docs/privacy-policy.md` with the in-app privacy page, and a new
  `docs/user-journeys/this-phone.md`.
- Done when: a person with no Quark reaches their photos in one tap and the permission prompt, relaunches straight into
  them, and gets back to the connect form with **Connect a Quark**.

### 4. feat: read folders the person picks on Android

- The Kotlin channel over the Storage Access Framework, with local-only picking, read-only persisted grants, and the
  check that a document belongs to its grant.
- Leave the stored folder list out of both backup rule files.
- Done when: a folder survives a phone restart, a deleted folder reports as unavailable, and an id from outside the
  grant is refused in a test.

### 5. feat: read folders the person picks on iOS

- First, on a real iPhone: does a saved bookmark still open the folder after the app is killed, and after a restart? If
  it does not, stop and report on #1581.
- The Swift channel with the same six calls, coordinated reads, stale bookmarks, and `isExcludedFromBackup` on the list.
- Done when: the ticket 4 checks pass on iOS, and access taken back in Settings shows as unavailable.

### 6. feat: browse picked folders on this phone

- The Files tab, breadcrumb, viewers for PDF and text, **Open in another app** and **Share**.
- Journeys and the privacy policy row for folder access.
- Done when: every row of [What opens in the app](#what-opens-in-the-app) works on both systems from a picked folder.

### 7. docs: update the store declarations for local browsing

- `docs/ios-release.md` and `docs/android-release.md`: the photo permission declaration, the Data safety answers, and
  the review notes naming both entry points.
- File an issue for the wording on the marketing site, which is not in this repository.

## Deliberately not covered

- **Editing, deleting, moving and renaming.** Each needs write grants and an undo story.
- **Search, faces, places and duplicates.** They need an index of the person's photos on the phone.
- **Music and books from the phone.** The players and readers are built around a Quark's library.
- **The web, through the browser's file access.** Decided on #1581.
- **The Mobile category in Photos.** `deviceAssets` stops at 200 photos and shows none under limited access. That is
  worth its own issue, and it could then use the service from ticket 1.

## Open questions for the owner

1. **The name.** Recommended: **On this phone** for the page and **Browse this phone** for the button. "Phone" matches
   the backup screens, though an iPad shows it too.
2. **Opening straight into it.** Recommended: yes, for someone with no Quark who chose it. The other choice is the
   sign-in page at every launch.
3. **Ship Photos before Files?** Recommended: yes. Photos needs no new native code and is most of the value.
4. **Terms of service.** They are accepted for each Quark, so this page has none to accept. Recommended: show links to
   the terms and the privacy policy and ask for nothing. Someone should confirm that is enough.
5. **All files access on Android.** Recommended: no, for the reasons above. Saying yes later changes only ticket 4's
   service.
