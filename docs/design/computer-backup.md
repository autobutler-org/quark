# Backing up folders from a computer

<!-- cspell:ignore DATALESS crdownload opdownload inotify UPower venv pycache CACHEDIR pyvenv rebuildable -->

**Status: Accepted, partly built** (#5573, part of #5562): the Linux app backs up chosen folders on **Back up now**
(#5574) and by itself while it runs (#5575), also with its window closed when the person chooses that (#5578), and every
device shows how it stands (#5579). The macOS app does the same (#5683), and so does the Windows app while it is open
(#5684). The owner answered the three
[questions](#what-the-owner-decided) on 2026-12-26. The work is in the tickets under [Tickets](#tickets).

## The problem

Someone downloads a tax form or saves a letter on their computer, and it stays there. If the computer dies, it is
gone. A document made inside Quark is already on the Quark, but a file saved by any other app gets there only when
somebody drags it in. No code watches a folder.

The owner's decision (2026-12-26): this should exist, be **off by default**, and be **separate from every other
setting**.

## The design in short

1. **It is a copy, not a sync.** Files go from the computer to the Quark. Deleting a file on the computer never
   deletes it on the Quark, and nothing is ever copied back, changed or deleted on the computer.
2. **Only folders the person adds.** Downloads and Documents are suggested, and neither is chosen for them. Nothing is
   read before a folder is added.
3. **Files land in `Computer backup/<computer name>/<folder>/…`** in the account's home, laid out as they are on the
   computer.
4. **Nothing is lost when a file changes.** The newest copy takes the file's place and the older ones become versions,
   or, where the Quark cannot keep versions, both copies stay.
5. **What was left out is listed.** Skipped files are counted with a reason, so "up to date" never hides a file that
   was not copied.

## What exists to build on

Read from `main` at `de2e74c`, before any of this was built. Nothing was run on a device for this document.

| Piece | What it gives | What is missing for this |
| --- | --- | --- |
| Upload sessions (`internal/files/upload.go`, `lib/services/resumable_upload_service.dart`) | Resume after an interruption, a SHA-256 check before the file lands, and name-clash rules that never overwrite unless asked (#4160, #4212) | `overwrite` cannot name the copy it expects to replace: `baseSha256` exists only on `POST /files/upload`. A session also refuses an empty file. |
| Phone backup (`lib/controllers/phone_backup_controller.dart`, `lib/services/phone_backup_ledger.dart`) | The model for the record of what was sent, the runs, the status and the wording | It lists a photo library, not folders, and runs only on phones (`runsOnPhone`) |
| Version history (`internal/versions/store.go`) | `BeforeSave` already takes `AllFiles`, which the network drive uses, and `Force`, which skips the 10-minute limit | A failed snapshot is logged and the save goes ahead. Built-in storage only. 256 MiB of versions per file. |
| Known hashes (`internal/photos/duplicates_backup.go`) | Skips what the Quark already holds | Photos and videos only |
| Folder picker (`lib/utils/folder_picker_io.dart`) | A folder chooser on Linux, macOS and Windows, and a walk that does not follow links | It stops at 2,000 files, which is right for an upload and wrong for a backup |
| Metered network check (`lib/utils/metered_network.dart`) | Phones know when they are on mobile data | On a computer it always answers "not metered" |

## Setting it up

**Settings → This device → Back up folders from this computer**, shown only in the desktop app and off on a new
install. It shares no switch with phone backup.

1. The person turns it on. The section says what it does: "Copies new and changed files from the folders you choose to
   your Quark. Deleting a file here doesn't delete it there."
2. They choose **Add folder**. Downloads and Documents are offered as shortcuts to the folder chooser, using the
   system's own location for each, since both can be moved and are named differently in other languages.
3. Before the first copy, the app counts: "12,400 files, 38 GB. Your Quark has 410 GB free." The copy starts when they
   confirm. This is the one moment where a surprise is cheap to avoid.
4. They can change the computer's name, which starts as its host name.

An admin of the Quark can open every home in Files today (JN-FB-034), and these folders are more personal than most.
The section says so in one line. Changing that is `admin-access-to-accounts.md`'s job, not this one's.

### Folders that can't be added

- The file system root, the person's whole home folder, or a system folder. These are mostly caches and settings.
- A folder inside one already added, or one that contains it.
- Quark's own data folder, or a Quark mounted as a network drive (JN-FB-066), which would copy the Quark into itself.

### Names on the Quark

- Two added folders with the same name get a number: `Documents`, `Documents_(1)`. The name is fixed when the folder is
  added.
- If `Computer backup/<computer name>` already exists and this computer did not make it, the app asks: **Use this
  folder** (the same computer after a reinstall) or choose another name. Files already there with the same content are
  recognized and not sent again.
- Names a drive cannot hold are cleaned by the upload rules, as for phones. Two files on a Linux computer whose names
  differ only by case become two numbered files, and the record keeps which is which.

## What is skipped

The rules are the same for every folder and are not settings in the first version.

| Skipped | Rule | Shown to the person |
| --- | --- | --- |
| Hidden files and folders | A name starting with `.`, or the hidden attribute on Windows. This keeps out keys, tokens and `.git`. | In the section's description |
| Unfinished downloads | `.part`, `.partial`, `.crdownload`, `.download`, `.opdownload`, `.!ut`, `.aria2` | No, they are copied when they finish |
| Temporary files | `~$*`, `*~`, `*.tmp`, `*.swp`, `Thumbs.db`, `desktop.ini` | No |
| Folders tools rebuild | `node_modules`, `__pycache__`, and a `target` or `venv` folder that holds its tool's marker file (`CACHEDIR.TAG`, `pyvenv.cfg`) | Counted: "3 folders of rebuildable files skipped" |
| Links | Never followed, so a link cannot pull in a folder nobody chose | Counted |
| Empty files | An upload session refuses them, and there is nothing to lose | Counted |
| Files over 4 GiB | Mostly installers and virtual machines, which can fill a small Quark in a day | **Listed by name**, with "Too large to back up" |
| Files that can't be read | No permission, or locked by another app. Tried again on the next run. | **Listed by name** |
| Files that are only in the cloud | iCloud and OneDrive placeholders. Reading one would download it. | Counted: "240 files are only in OneDrive" |

## What happens to a file over time

The record on the computer keeps, for each file: its folder and path, size, modified time, SHA-256, and where it is on
the Quark. It is one append-only file per Quark and account, like phone backup's.

| On the computer | On the Quark |
| --- | --- |
| **New file** | Uploaded with `keepBoth`, so an existing file is never replaced. The same name with the same bytes is recognized and not sent. Its modified date is kept. |
| **Touched, not changed** (new time, same SHA-256) | Nothing is sent. The record is updated. |
| **Changed** | The new copy replaces the old one, which becomes a version. See below. |
| **Renamed or moved inside an added folder** | The Quark's copy is moved to match, not uploaded again. See below. |
| **Moved out, or deleted** | Nothing. The copy stays on the Quark for good, until a person deletes it there. |

### A changed file

The app opens an upload session with `overwrite` and
the SHA-256 of the copy it sent last. Three things have to hold, and the Quark enforces them, not the app:

1. **The copy on the Quark is still the one this computer sent.** If someone edited it on the Quark, the session is
   refused, and the computer's file lands beside it under a numbered name. From then on the computer updates its own
   copy and leaves the edited one alone. This is what `baseSha256` on upload sessions is for.
2. **The old copy was kept first.** `BeforeSave` logs a failed snapshot and lets the save go ahead, which suits an
   editor. A backup must refuse instead.
3. **The snapshot is not skipped for being too soon.** Automatic versions are limited to one per file every 10
   minutes. The computer sends one file at most once every 10 minutes, and the snapshot also uses `Force`, so two clocks
   that disagree cannot drop a version.

Versions follow the folder's own retention: 50 versions and 90 days unless the person changed it (JN-FB-055). So **an
old version of a changed file is not kept forever**, and the copy never says it is.

Where the Quark cannot keep a version, on a USB drive or for a file over 256 MiB, both copies stay under numbered names.
A large file that changes daily would fill the drive that way, so a file over 256 MiB is sent at most once a day, and
after three copies it is listed as "Changes too often to back up" until the person deletes a copy or chooses **Retry**.
The three-copy limit holds for every file on a USB drive too, where nothing else would stop the copies from piling up.

### A renamed or moved file

Treating a rename as a new file would double the space every time someone tidies up a folder. So, in a full scan, when
one recorded file is gone and one new file has the same size and SHA-256, the app moves the Quark's copy with the
existing `PUT /files`. Its versions follow it.

It does this only when the match is one to one, the Quark's copy is unchanged, and the new name is free there. Anything
else is uploaded as a new file. A folder that is missing or unreadable, such as one on an unplugged drive, is never read
as "everything was deleted".

### A file deleted on the Quark

It is **not sent again**, the same as phone backup (#4736): someone who removes a file from the Quark meant it. The
computer's list shows it as "Deleted on Quark" and **Back up again** sends it. If the file later changes on the
computer, that is new content and it is sent.

One case is different. If the whole `Computer backup/<computer name>` folder is gone, the Quark may have been reset or
replaced. The app stops, says so, and asks whether to back everything up again.

### A file the Quark already has somewhere else

A PDF in Downloads may already sit in the person's Documents on the Quark. Skipping it saves space, but the backup then
depends on that other file. So a match counts only when it is **in the account's own home**, not in a folder someone
else shared and could delete. The record says where the match is, and if it later goes away, the computer's file is
sent. A match has to be on the drive the backup goes to, and not inside `Computer backup`, where another computer's
copy could go away with that computer. A match is never replaced: when the computer's file changes, it is sent as a new
file.

## When it runs

- **When the person presses Back up now** (#5574). That run does not wait for a file to be left alone, or for a battery
  to charge.
- **By itself while the app runs** (#5575), for folders whose first copy the person agreed to. A changed file is sent once its size and time have held still for 30
  seconds. If it changes while being sent, the SHA-256 check refuses it and it is tried again later.
- **A full scan** at start, after waking from sleep, and every 6 hours, because folder watching misses events. Only
  files whose size or time changed are read again.
- **With the window closed** when the person turns that on (#5578). See [below](#with-the-window-closed).

On Linux, Dart's `Directory.watch` does not watch subfolders, so each one needs its own watch and the system limits how
many there are. When the limit is reached the app gives its watches back, since other programs share the limit, scans
every 15 minutes instead, and says so in the log. The watches live in an isolate, which reports once a second. A change
is looked up by its path, so one saved file does not read every folder: with 100,000 files in 5,000 folders, setting up
the watches took half a second, a scan that found nothing to send about one, and one changed file under 50 ms.

**Stop** also stops the runs that start by themselves, until **Back up now** or until the app is started again.

### With the window closed

**Keep backing up when Quark is closed** is off until chosen, and works only while folder backup is on.

- **Closing the window hides it.** The app goes on without its pages: only the backup runs. Opening Quark again shows
  the window of the one that is running, since the app is one instance per login session.
- **A desktop notification says it is running**, with **Open Quark** and **Quit Quark**. Settings has **Quit Quark** as
  well. A tray icon was not used because GNOME shows none, and GNOME's own list of background apps holds only sandboxed
  ones. The notification at login is a quiet one.
- **Quark starts at login** from `org.autobutler.quark.desktop` in `$XDG_CONFIG_HOME/autostart`, with `--background` for
  no window. The entry names the AppImage file itself, not the folder it is mounted at, and is put right at each start,
  so it follows an AppImage that was moved or updated once Quark has been opened from its new place. It is removed when
  either setting is turned off or the person logs out of the Quark.
- **An update takes over.** Opening another version while an old one runs without a window makes the old one exit.
- **Not offered in the quark-de session**, where Quark always runs and is started again when it exits. The entry carries
  `NotShowIn=Quark` for a computer that has both.

### Network and battery

| Situation | What happens |
| --- | --- |
| At home | Runs |
| Away, over remote access, on ordinary Wi-Fi | Runs |
| On a phone's hotspot or another metered connection | Waits, and says "Waiting for a network that isn't metered". **Back up now** goes ahead after asking. |
| Quark out of reach | Waits and carries on where it stopped |
| On battery below 20%, or in the system's power-saving mode | Waits |
| Asleep | Nothing. Backup never keeps a computer awake. |

On Linux both answers come over D-Bus: NetworkManager's `Metered` property, where "yes" and "guess-yes" both count, and
UPower. NetworkManager recognizes an Android hotspot from a hint the phone sends; an iPhone hotspot may not be
recognized, and this has to be tried. A computer without NetworkManager counts as not metered.

## Staying within a small Quark

- **Free space.** A run stops when the chosen drive has less than 10 GiB or 10% free, whichever is smaller, and says
  "Your Quark is almost full". Ordinary upload sessions have no free-space check today; the network drive keeps 64 MiB.
  A backup that runs by itself needs a wider margin, because nobody is watching when it fills the drive the database is
  on.
- **Number of files.** At most 100,000 files per computer. Each file is a row in the Quark's file index and an entry
  held in the app's memory. Past the limit, the folder's row says how many files were left out. #5574
  measured 100,000 small files on a busy desktop: the record and the list take about 50 MiB, a run with no changes takes
  under 20 seconds, and the record is a 32 MiB file. So the number stays.
- **Load.** Two uploads at a time, like phone backup. An account may hold 32 upload sessions, so phones and computers
  can run together.
- **Which drive.** Built-in storage, or for an admin a chosen USB drive, as phone backup does it. Version history does
  not exist on USB drives, so there changed files are kept as separate copies.

## In the other apps

Everything on the Quark feeds the apps that read files. Without a rule, memes from Downloads join the family photo
timeline, and every PDF invoice shows up in Books. So backed-up files show only in Files and search.

- **Photos** can already leave folders out, per account (**Folders in Photos**, JN-PH-041). When backup is turned on, the
  app adds `Computer backup` to that list. The person sees the entry and can remove it. An account that uses **Only these
  folders** needs no entry.
- **Books and Music** have no such setting. #5586 leaves `Computer backup` out of both. Videos only
  shows folders named Movies and TV, so most backups never reach it.
- **Files and search** show everything, as they should.

## How it stands

The computer keeps the counts and sends them to the Quark after a run (#5579), at most once an hour while they stay the
same: how many files are safe, left, failed or deleted on the Quark, how many were skipped and why, and how many folders
could not be read. No name of a file or folder is sent. The Quark decides what matters most, by its own clock, for the
account's other devices. The computer decides the same for itself, since it also knows whether it has looked yet.

A file counts as deleted on the Quark when the Quark has nothing at its place and does not know its content anywhere in
the account's home. Each **Back up now** checks that, and so does a full scan every 6 hours.

## Turning it off

- Turning backup off, removing a folder or signing out stops the copying. **Nothing on the Quark is deleted**, and the
  confirmation says so.
- The record stays on the computer, so turning it back on does not send everything again.
- Removing a computer from the status list (#5579) removes its status, not its files.

## macOS and Windows

Both back up folders: macOS since #5683, Windows since #5684.

- **macOS.** The Mac App Store requires the sandbox (`desktop-app.md`). The app can read a folder only after the person
  picks it in the system's folder chooser, so the Downloads and Documents shortcuts open the chooser at that folder
  rather than adding it. To keep access after a restart the app stores a security-scoped bookmark for reading only, and
  if that stops working the folder shows "Choose this folder again". The sandbox still says whether a folder is there,
  so one that is shut is never taken for one that is gone.
  - **iCloud.** A file or folder that is only in iCloud has the flag `SF_DATALESS`, which is read without opening it. It
    is skipped and counted, a folder as one. The same goes for the `.name.icloud` files macOS 13 and earlier leave
    behind. A backed-up file that macOS later moves to iCloud counts as skipped too; its copy stays on the Quark.
  - **Watching** is one FSEvents watch per added folder, which covers everything inside it. There is no limit to reach.
  - **Network and battery.** A phone's hotspot and Low Data Mode count as metered, and Low Power Mode as power saving.
  - **With the window closed.** Quark starts at login through `SMAppService`, which needs macOS 13; on macOS 12 the
    switch is not shown. There is no notice: the Dock icon shows that Quark runs, opens the window, and has Quit. Quit
    there or in the menu always quits.
- **Windows.** No permission prompt is expected for ordinary folders.
  - **OneDrive.** Documents is often redirected into OneDrive, and reading a cloud-only file downloads it. The scan
    lists folders through the Win32 API, which gives the attributes `OFFLINE`, `RECALL_ON_OPEN` and
    `RECALL_ON_DATA_ACCESS` without opening the file, and counts the files that have one. They are checked again right
    before a file is read. A folder is always listed, so each file in it is counted by itself.
  - **Paths** go to Windows in the long `\\?\` form, so one over 260 characters works. The app keeps them with `/`
    between names and shows them with `\`.
  - **Case.** Windows finds `Report.docx` under `report.docx`, so names are compared exactly. A file whose name changed
    only by case is a renamed file, and two files in a folder that tells case apart are two files.
  - **A locked file** is listed as unreadable and tried again on the next run.
  - **Watching.** One watch covers an added folder with everything in it, so there is no limit to reach.
  - **Network and battery.** Windows says whether the network costs money, whether the battery is low and whether battery
    saver is on. It is asked once a minute.
  - **Network drives** are all refused.
  - **With the window closed** is not offered. The owner decided on 2026-12-27 that backing up while Quark is open is
    enough on Windows. Settings says that closing Quark pauses backup, and the scan at start finds what changed.

## Tickets

The order does not change. Each ticket has been corrected to match this document.

| Ticket | What this design adds or changes |
| --- | --- |
| #5574 Choose folders, **Back up now** | The count before the first copy, the skip list, the folders that can't be added, the 100,000-file and free-space limits, moves for renamed files, and the Photos entry. **Until #5576 lands, a changed file is kept as a second, numbered copy.** |
| #5575 Notice new files | 30 seconds of quiet, 10 minutes between sends of one file, the 6-hour scan, and the metered and battery rules |
| #5576 Earlier versions | `baseSha256` on upload sessions, refusing when the snapshot fails, `Force`, and the three-copy limit over 256 MiB. The generic snapshot already exists: the network drive uses `AllFiles`. |
| #5577 Recognize any file | A match counts for folder backup only in the account's own home, so the answer has to say where the file is |
| #5578 Window closed | No change |
| #5579 Status | "Deleted on Quark", the skipped counts, and the listed files |
| #5580 macOS and Windows | Cloud-only files are skipped, and the "Choose this folder again" state |
| #5586 Books and Music | New. Leaves `Computer backup` out of both. |

## Deliberately not covered

- **Sync**, or keeping two computers the same.
- **Putting everything back on a new computer with one button.** Until then, download the computer's folder from Files.
- **Backing up a whole computer**, its apps or its settings.
- **Custom skip rules** per folder.

## What the owner decided

On 2026-12-26:

1. **When a backed-up file changes**, the newest copy takes its place and older ones go to version history. Keeping
   every copy as its own numbered file was turned down.
2. **Backed-up files show only in Files and search**, not in Photos, Books or Music. A person can turn Photos back on for
   them.
3. **Backup runs away from home** over remote access on ordinary Wi-Fi, and never by itself on a hotspot or other metered
   network. This differs from phones, which may use mobile data once the person agrees, because a download folder can be
   tens of gigabytes.
