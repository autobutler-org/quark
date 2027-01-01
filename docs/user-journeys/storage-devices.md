# Storage Devices Journeys

Covers Settings' Storage section (`/settings/storage`) — listing, mounting, renaming, assigning roles to, backing up onto, listing and deleting the backups on, restoring files from, and importing camera photos from storage devices connected to the quark.

---

### JN-SD-001: View connected storage devices

**Preconditions:** User is logged in. At least one storage device is connected to the quark.

**Steps:**

1. Navigate to `/settings/storage`.

**Expected result:**

- List of storage devices is displayed.
- Each device shows: name, serial, mount status, and storage usage bar.

**Notes:**

- The **Storage and backups** section of Settings, under **This Quark** (JN-ST-001). The old `/devices` address
  redirects here.
- Admins only (#4151). Other accounts get no **Storage and backups** row in Settings, and a link here lands them in Files
  with the note "Only an admin can open that page." shown.

---

### JN-SD-002: View storage devices page with no devices

**Preconditions:** No storage devices are connected to the quark.

**Steps:**

1. Navigate to `/settings/storage`.

**Expected result:**

- Empty state or informational message is shown (not a crash).

---

### JN-SD-003: Mount an unmounted device

**Preconditions:** User is signed in as an admin. A storage device is connected but not yet mounted.

**Steps:**

1. Navigate to `/settings/storage`.
2. Find the unmounted device in the list.
3. Tap **Mount**.

**Expected result:**

- Device status changes to mounted.
- A success snackbar or confirmation is shown.
- Files on the device become accessible in the file browser.

---

### JN-SD-004: Auto-refresh device list

**Preconditions:** User is on `/settings/storage`.

**Steps:**

1. Wait for the auto-refresh interval to elapse.

**Expected result:**

- Device list refreshes without manual intervention.
- Status changes (e.g. a newly connected device) are reflected.

---

### JN-SD-005: Manually refresh device list

**Preconditions:** User is on `/settings/storage`.

**Steps:**

1. Tap the **Refresh** button.

**Expected result:**

- Device list reloads immediately.

---

### JN-SD-006: Rename a storage device

**Preconditions:** User is signed in as an admin. At least one storage device is listed.

**Steps:**

1. Navigate to `/settings/storage`.
2. Tap the rename action on a device (or long-press for context menu).
3. Enter a new name.
4. Confirm.

**Expected result:**

- Device appears in the list with the new name.

---

### JN-SD-007: View storage usage bar

**Preconditions:** At least one mounted storage device is connected.

**Steps:**

1. Navigate to `/settings/storage`.

**Expected result:**

- Each device shows a visual storage usage bar indicating used vs. total capacity.
- Used and total sizes are shown as human-readable values (GB, TB).

---

### JN-SD-008: Back up onto a backup drive

**Preconditions:** User is signed in as an admin. A drive with the **Backup drive** role is connected, and at least
one other drive holds files.

**Steps:**

1. Navigate to `/settings/storage`.
2. Tap **Back up onto this drive** on the backup drive's card.
3. Read the dialog, uncheck any data drive to leave out, then tap **Start Backup**.
4. Watch the backup drive's card until the backup finishes.

**Expected result:**

- The dialog is titled **Back up onto this drive**, says "Choose the drives to copy onto Backup A.", and lists a
  checkbox for each data drive, every attached drive that is not a backup drive. Another backup drive is never
  listed, and never copied. Every drive starts checked, and **Start Backup** is off while none is.
- With every drive checked the backup copies every data drive, as **Back up now** does (JN-SD-012). With one
  unchecked it copies only the checked drives, and the progress names only those.
- No password is asked. The dialog says chat and every account's vault are backed up still encrypted.
  Everyone's albums, favorites and personal settings are backed up the same way, and come back with JN-SD-020.
- The progress shows on the backup drive's card and names the drives: "Preparing to back up onto Backup A",
  "Scanning Built-in storage, Photos", then "Copying Built-in storage onto Backup A · 42%" with file and byte
  counts. The drive it names changes as each data drive is copied. After the copy it reads "Removing old backups from
  Backup A" while old backups go (JN-SD-018).
- On completion a snack bar says the backup completed, and the progress goes. The card then reads what the drive
  holds, such as "Holds copies of Built-in storage, Photos. Newest Nov 8.", its backups list gains the new one
  (JN-SD-016), and each data drive's chip shows the new copy (JN-SD-012).
- On failure a snack bar says the backup failed and why, and the progress goes. What the drive held before stays on
  its card.
- While any backup runs, **Back up onto this drive**, **Verify**, **Restore vaults**, **Restore chat**, **Restore
  albums and favorites**, **Restore files** and **Eject** are disabled on every drive card. That holds for a backup started in another tab, on another device, or by another
  admin: the page finds it in the device list, shows its progress, and follows it to the end.

**Notes:**

- A backup is a job on the Quark's job queue, so the Quark, not the page, owns it. Any instance of the Quark can
  answer the status poll, and reloading the page does not stop the backup.
- Only one backup per target drive runs at a time, whichever instance or admin started it. A second start onto the
  same drive is refused with a snack bar saying a backup is already running for it.
- **Back up now** on the protection card (JN-SD-012) starts the same backup onto every connected backup drive that is
  not already receiving one and is not **Replace soon**, without the dialog. A Replace soon drive is backed up from
  its own card, which asks for the acknowledgment first (JN-SD-013).
- Each backup is a new snapshot in the encrypted restic repository at `backups/restic` on the backup drive, named
  after the time it started, such as `2026-11-08 07.10`. It holds every data drive's files and a dump of the
  database (`postgres_backup.dump`). Files unchanged since an earlier backup are stored once. A backup that does not
  finish leaves no snapshot behind.
- The drive chips and the backup drive's card read what the snapshots on the drive hold. When the backup drive
  is unplugged, they read what the Quark found the last time it was attached.
- A finished backup removes the old backups the drive no longer keeps (JN-SD-018), never the one it just made.
  One that runs out of room fails with "Not enough space on Backup A for this backup: delete old backups or use a bigger drive."
- A backup the Quark restarted in the middle of is queued again and runs from the start. Only one that was
  running through three crashes reads as **Backup failed**, with the snack bar "Backup failed: interrupted by
  restart". Start a new backup.
- If the status poll gets a 404, the job is gone for good: polling stops, the progress card clears and a snack bar
  says the backup couldn't be checked. Any other poll error keeps polling.
- **Verify** checks the newest backup on the drive and names it: "Verified the backup of Nov 8, 07.10: 1204 files
  OK.", or how many files are missing or corrupted. On a backup drive that has never been backed up onto it says
  there is nothing to verify yet: back up onto this drive first.
- Backups taken before the restic repository, in folders on the drive, are not verified or restored. Take a new
  backup after upgrading; the old folders can then be deleted by hand.
- The backup is also listed on the Jobs tab (JN-JOB-001), with Cancel and Retry. Its name says which drives it copies
  and onto which drive, such as **Back up Quark, Photos onto Built-in storage**; past two drives it counts the rest
  ("and 2 more").

---

### JN-SD-009: Vault storage location indicator (retired)

Retired by #3456: each account's vault lives in the main database, not on a drive, so no device is marked as
holding it.

---

### JN-SD-010: A non-admin sees drives without drive actions

**Preconditions:** User is signed in to an account that is not an admin. At least one storage device is connected,
including one that is not mounted.

**Steps:**

1. Navigate to `/settings/storage`.

**Expected result:**

- The device list, usage bars and badges are shown as they are for an admin.
- No **Mount**, **Set Role**, **Back up onto this drive**, **Verify** or **Restore files** button is offered on any
  device, a backup drive's card has no backups list (JN-SD-016), and the protection card offers no **Back up now**.

**Notes:**

- Every drive action is admin-only on the Quark (#1899). The page hides the buttons (#1928), and the Quark still
  refuses the requests.

---

### JN-SD-011: Set a device's role

**Preconditions:** User is signed in as an admin. Built-in storage and at least one mounted USB drive are listed.

**Steps:**

1. Navigate to `/settings/storage`.
2. Tap **Set Role** on a device.
3. Choose **Default Storage**, **Backup drive** or **Unassigned**.
4. Confirm your credentials.

**Expected result:**

- A snack bar names the new role and the device's badge changes. Only one device holds **Default Storage**: giving
  it to one takes it from the other.
- With more than one enabled device, an upload (JN-FB-006, JN-PH-006) and a New folder (JN-FB-009) go to the
  default storage device without opening the **Upload to device** sheet. When the sheet does open, the default
  storage device's row reads **Default**. The **▾** beside **Upload** or **New folder**, or a long press on a phone,
  opens the sheet anyway, starting on the default, so any other enabled device can be chosen.
- On a USB drive, **Backup drive** reads "Your other drives are copied onto it when you back up. Keep it somewhere
  safe between backups." The badge on its card reads **Backup drive**.
- **Set Role** on built-in storage offers **Default Storage**, **Backup drive**, and **Unassigned**.
  **Backup drive** makes built-in storage the drive other drives are copied onto. That backup does not copy
  built-in storage onto itself, and a copy on built-in storage protects the other drives and never built-in
  storage's own files. **Default Storage** and **Unassigned** are how built-in storage takes the default role back
  from a USB drive.
- A drive that becomes a backup drive stops being a data drive: its chip goes, and it is not copied onto the other
  backup drives. A drive that stops being a backup drive becomes a data drive, starts at **Not backed up**, and is
  copied by the next backup.

**Notes:**

- With no device holding the role, built-in storage is where a request naming no device lands, but an upload or a
  New folder opens the sheet, which reads "No default storage device is connected." No row reads **Default** and
  the sheet starts on the device chosen last time, then on the first one listed.
- When the default storage drive is not enabled it is listed as unavailable, still reading **Default**, and the
  sheet opens reading "The default storage device is not enabled." and starts on the fallback above. When it is
  unplugged it is not listed at all, and the sheet reads as it does with no device holding the role.
- A view filtered to one device still uploads to that device without asking (JN-FB-006).
- The app resolves the default storage device itself and names it in the request: a request that names no device
  still writes to built-in storage.

---

### JN-SD-012: Read how protected the files are

**Preconditions:** User is logged in. The Quark answers the protection status for the files.

**Steps:**

1. Navigate to `/settings/storage`.
2. Read the protection card at the top of the drive list.
3. Read the chip on each data drive's card, then tap one that has copies.
4. Read a backup drive's card.
5. Tap **Why two backup drives?**, dismiss the sheet, and tap it again.
6. Dismiss the sheet. As an admin, tap the card's next step or **Back up now**.

**Expected result:**

- Each data drive (built-in storage, the main storage drive, and any other drive that is not a backup drive) carries
  a chip with its own state: **Not backed up**, **Backed up Nov 2 · Backup A** with one counting copy, or
  **Protected · Nov 2** with counting copies on two different disks. Tapping a chip that has copies opens one line
  per backup drive, such as "Backup A · Nov 2", followed by the Quark's reason when that copy does not count: it is
  more than 30 days old, it failed its last check (JN-SD-022), it is on the same disk as the drive, it is on the same
  disk as another copy, or the drive holding it should be replaced soon.
- A backup drive carries no protection badge or chip. Its card says what it holds, "Holds copies of Built-in
  storage, Photos. Newest Nov 2.", or "No copies yet." Once the Quark has checked it, it adds "Checked Dec 8.", or
  "Its backup failed a check on Dec 8." (JN-SD-022). A drive that is missing a data drive, or whose copies are
  more than 30 days old or failed their check, adds "Back up onto this drive to bring it up to date." A **Replace soon** backup drive adds
  "Replace this drive soon. Its copies no longer count."
- The protection card names the whole Quark's level, which is its weakest data drive's: **Unprotected** when any
  data drive has no counting copy, **Basic** when every one has at least one, and **Protected** when every one has
  two on different disks. The meter is filled through that level.
- The card shows the Quark's sentence, written from the weakest data drive: "Built-in storage is only on this
  Quark.", "Photos has no recent backup." or "The backup of Photos failed its last check." followed by what to do, "Every drive has a copy on one backup drive.",
  or "Every drive is on two backup drives. Keep one somewhere else."
- For an admin the card has **Back up now** while a connected backup drive can take a backup. It starts a backup
  onto every connected backup drive that is not already receiving one and is not Replace soon (JN-SD-008), and the
  progress shows on each of their cards.
- **Assign the backup role** opens the Set Role dialog on a drive that is neither a backup drive nor the main storage
  drive. When no such drive is attached, the step is not offered. **Keep one backup drive somewhere else** opens the
  sheet.
- The sheet is titled **Why two backup drives?** and shows what a fire, a theft, or a failed drive does to one
  copy versus three, plus the reminder to keep one backup drive somewhere else. Dismissing it closes it, and the
  card opens it again.
- A non-admin sees the card, the chips, the backup drives' text, and the sheet, and does not see **Assign the backup
  role** or **Back up now**.

**Notes:**

- The page shows the levels and reasons the Quark sent. It does not count copies again. A copy counts only when it
  is inside 30 days, its backup drive is not Replace soon, and the backup drive is on a different physical disk from
  the data drive. Two partitions of one backup disk count once for a drive.
- A backup drive that is unplugged keeps its copies on record, so the data drives it backed up keep their chips.
- Copies are read from the snapshots on each backup drive. Deleting a backup (JN-SD-017) or a backup pruning
  old ones (JN-SD-018) can move a chip back to **Not backed up** or **Backed up**. Backups in the old folder layouts do
  not count, so a Quark last backed up before the restic repository reads **Not backed up** until its next backup.
- Keeping a drive somewhere else is a sentence on the card, not a place the page stores.
- The page refresh reloads the card and the chips. They also reload when a backup finishes or fails, and when the
  Quark finishes checking a backup drive.

---

### JN-SD-013: Read a drive's health before committing to it

<!-- cspell:words reallocated -->

**Preconditions:** User is logged in. At least one storage device is connected, and the Quark reports a health verdict for it.

**Steps:**

1. Navigate to `/settings/storage`.
2. Read the health on a drive and the sentence under it.
3. Tap **Show details**.
4. As an admin, tap **Set Role** on a **Replace soon** drive, choose **Default Storage** or **Backup drive**, and read the acknowledgment.
5. Confirm the acknowledgment, then confirm your credentials.
6. On a **Replace soon** backup drive, tap **Back up onto this drive** and read the acknowledgment before the backup starts.

**Expected result:**

- Every drive shows one verdict in words: **Healthy**, **Watch**, **Replace soon**, or **Unknown**, plus the one sentence the Quark sent.
- **Unknown** reads as Unknown. It does not read as Healthy. The sentence is the one the Quark sent, including when the health tool is not installed.
- **Show details** lists only the readings the Quark sent: SMART status, reallocated sectors, pending sectors, power-on hours, temperature, spinning or solid-state, link speed, and the speed class. A reading the Quark left out is not shown.
- Power-on hours are a count of hours. When the Quark calls the drive heavily used, the sentence says that. The page never states a manufacture year.
- Choosing default storage or the backup role, or starting a backup, on a **Replace soon** drive asks for an acknowledgment first. Confirming sends it. Canceling leaves the role and the backup unchanged. The acknowledgment says files already on the drive stay. Assigning the backup role or starting a backup also says the backup is added beside them.
- **Watch** does not ask for that acknowledgment. Switching default storage to a drive the Quark marked as worse than the current default storage shows the stronger warning. Continuing does not send an acknowledgment.
- A non-admin sees the verdict, the sentence, and the details, and is not offered **Set Role** or **Back up onto this drive**.

**Notes:**

- The page shows the verdict, the sentence, and whether the drive is worse than the current default storage, as the Quark sent them. It does not score the drive again.
- A future action that formats or erases a drive has to come through this same health check and acknowledgment. This journey does not erase a drive.

---

### JN-SD-014: Eject a plugged-in drive

**Preconditions:** User is signed in as an admin. A USB storage drive is connected and mounted.

**Steps:**

1. Navigate to `/settings/storage`.
2. Tap **Eject** on the drive.
3. Read the confirmation, then tap **Eject**.

**Expected result:**

- The confirmation says Quark stops using the drive and its files leave Files until it is mounted again. On the default storage drive it also warns that new uploads will fail until then.
- Canceling leaves the drive mounted.
- After **Eject**, a message says the drive is safe to unplug, and its card reads **Not mounted · safe to unplug** with a **Mount** button.
- **Eject** is disabled while a backup runs. When the drive's files are still in use, the Quark refuses and the page shows the error.
- A non-admin is not offered **Eject**.

---

### JN-SD-015: Restore files from a snapshot drive

**Preconditions:** User is signed in as an admin. A drive with the **Backup drive** role is connected and holds a snapshot. The drives those files came from are attached.

**Steps:**

1. Navigate to `/settings/storage`.
2. Tap **Restore files** on the backup drive.
3. Read which backup the dialog names. On a drive with more than one, pick another from the **Backup** menu.
4. Read the confirmation, then tap **Restore**.

**Expected result:**

- The dialog is titled **Restore files from this drive**. It says each drive's files go back onto that drive, and that a file already there is kept as it is. It also says a snapshot keeps files that were deleted since, so the restore brings them back.
- The dialog names the backup it reads, "From the backup of Nov 2, 09.00.", which is the newest on the drive until another is picked. The menu lists every backup on the drive by its time and size.
- Canceling restores nothing.
- After **Restore**, a snack bar says how many drives' files are being restored and from which backup, "Restoring files from 2 drives, backed up Nov 2, 09.00.". Each drive's files come back onto that drive. Files already there are kept, and files deleted since the snapshot return.
- The copy runs as a job named after the snapshot drive, such as **Restore files from Backup**. The Jobs tab follows
  it.

**Notes:**

- **Restore files** is offered only on a drive with the **Backup drive** role, and only to an admin (JN-SD-010). It is disabled while any backup runs, including one started elsewhere.
- When a drive the files came from is not attached, tick **Put the files of a drive that is not attached on built-in storage**, then tap **Restore**. Those files land in a folder named after the snapshot folder on built-in storage, and the snack bar names that folder as going to built-in storage.
- With that box left clear, those files stay on the backup drive. The snack bar names the folder and says its drive is not attached. When every drive in the snapshot is gone, the Quark refuses and says to restore them to built-in storage instead.
- On a backup drive that holds no backup yet, the restore says there are no backups on this drive yet and to back up onto it first.
- While the restore runs, no backup on the drive can be deleted (JN-SD-017), verified or pruned (JN-SD-018), and a
  backup onto the drive waits for the restore to finish. A restore started during a scheduled backup waits for the
  backup the same way.
- Backups taken before the dated folders, which sit at the drive's root, are not offered.

---

### JN-SD-016: List the backups on a backup drive

**Preconditions:** User is signed in as an admin. A drive with the **Backup drive** role is connected and mounted, and
at least one backup onto it has completed (JN-SD-008).

**Steps:**

1. Navigate to `/settings/storage`.
2. Read the backups line on the backup drive's card.
3. Tap it to open the list, then tap it again.

**Expected result:**

- The line sums up the drive's backups, "2 backups · newest Nov 2", or reads "No backups yet" on a drive that has
  none. The list starts closed.
- Opened, it shows one row per backup, newest first: its time, such as "Nov 2, 09.00", then its size and the drives
  it holds, "1.2 GB · Built-in storage, Photos". Each row has a **Delete backup** action (JN-SD-017).
- Tapping the line again closes the list.
- When the backups can't be listed, the card says so in place of the rows; the rest of the card still shows.

**Notes:**

- Each backup is a snapshot in the drive's restic repository, named after the time it started in the Quark's local
  time, such as `2026-11-02 09.00`. A second backup started in the same minute reads "Nov 2, 09.00 (2)".
- A backup still being written is not listed, and neither are backups in the old folder layouts.
- A backup's size counts every file it holds, including the files it shares with other backups, so the sizes can add
  up to more than the drive holds.
- The list reloads when a backup completes or a backup is deleted, here or elsewhere, and on the page's refresh.
- A non-admin's card has no backups line (JN-SD-010). The Quark refuses the listing to a non-admin too.
- Rows are keyed `backup_runs_<drive>` (the line), `backup_run_<drive>_<index>`, and
  `backup_run_delete_<drive>_<index>`.

---

### JN-SD-017: Delete a backup from a backup drive

**Preconditions:** User is signed in as an admin. A connected backup drive holds at least one backup, and no backup
onto it is running.

**Steps:**

1. Navigate to `/settings/storage` and open the backup drive's backups list (JN-SD-016).
2. Tap **Delete backup** on a row.
3. Read the confirmation, then tap **Delete**.

**Expected result:**

- The confirmation is titled **Delete this backup?**. It says the backup of that time is deleted for good and can't
  be undone, and that deleting it may free less space than its size, because backups share the files that did not
  change between them.
- **Cancel** deletes nothing.
- After **Delete**, a snack bar says "Deleted the backup of Nov 2, 09.00.", the row goes, and the protection card,
  the backup drive's card and the data drives' chips reload. A data drive whose only fresh copy was in that backup
  moves back a level (JN-SD-012).
- Every other backup on the drive stays whole and can still be verified and restored.

**Notes:**

- The backup's folder is deleted from the drive for good. It does not go to the trash.
- While a backup onto that drive is running, or a restore, check, verify or another delete is using the drive, the
  Quark refuses and the snack bar says a backup or restore is using this drive and to try again once it finishes.
  Nothing is deleted.
- Other open pages see the delete: their lists and protection status reload.
- Any backup can be deleted, the newest included. Only the automatic removal after a backup keeps the newest of each set of drives (JN-SD-018).

---

### JN-SD-018: A backup removes old backups after it finishes

**Preconditions:** User is signed in as an admin. A connected backup drive holds backups from more than 7 different
days, or two backups from one day.

**Steps:**

1. Navigate to `/settings/storage`.
2. Tap **Back up onto this drive** on the backup drive, then **Start Backup** (JN-SD-008).
3. Watch the card until the backup finishes, then open its backups list (JN-SD-016).

**Expected result:**

- The backup copies as in JN-SD-008. Before the card shows it finished, it removes the backups the drive no longer
  keeps. For each set of drives backed up together, the drive keeps the newest backup of each of the 7 most recent
  days that have a backup, of each of the 4 most recent weeks (Monday to Sunday) that have one, and of each of the 6
  most recent months that have one. Days, weeks and months are counted in UTC and over the backups the set has, not
  back from today, so a set backed up once a month keeps 6 months of them. The rest are removed.
- The list no longer shows the removed backups and shows the new one. The new backup and the newest backup of every
  set of drives are still there.
- When the drive runs out of room during a backup, the backup fails, and the snack bar says "Not enough space on
  Backup A for this backup: delete old backups or use a bigger drive." Nothing is removed.

**Notes:**

- The policy is fixed: there is no setting for it.
- A set of drives is the drives themselves, by serial: renaming the Quark or mounting a drive somewhere else does not
  start a new set.
- When the Quark's clock looks wrong, nothing is removed: the new backup is stamped earlier
  than a backup already on the drive (a board without a clock that booted with the wrong time, or a clock set back),
  or any backup is stamped more than 5 minutes in the future. Old backups go after a later backup taken with the
  right time. The reason is in the server log too.
- While the drive holds a backup dated in the future, its card says so under the backups line: "Old backups are not
  being removed, because the backup of Nov 2, 09.00 is dated in the future. Check the Quark's date and time. If they
  are right, delete that backup." Deleting it (JN-SD-017) turns removal back on from the next backup. When the clock
  is what is wrong, fix the clock and keep the backup. The line is keyed `backup_runs_kept_<drive>`.
- Nothing is removed while a restore is waiting to read the drive. Those backups go after the next backup.
- A failed removal is logged and does not fail the backup it followed. The next backup tries again.
- A backup that fails removes nothing, so a full drive stays full until an admin deletes old backups (JN-SD-017) or
  gives it more room.
- While it happens the card reads "Removing old backups from Backup A". Each removed backup is announced like a
  delete, so open pages reload their lists and protection status.
- Backups taken before this change belong to the set of drives they copied, like any other.

---

### JN-SD-019: Back up onto a backup drive on a schedule

**Preconditions:** User is signed in as an admin. A drive with the **Backup drive** role is connected, and at least
one other drive holds files.

**Steps:**

1. Navigate to `/settings/storage`.
2. Tap **Schedule** on the backup drive's card.
3. Choose **Daily**, **Weekly** or **Monthly**, uncheck any data drive to leave out, then tap **Save**.

**Expected result:**

- The dialog is titled **Back up on a schedule**. It offers **Off**, **Daily**, **Weekly** and **Monthly**, starting
  on the drive's current schedule (**Off** when it has none), and a checkbox for each data drive, as in JN-SD-008.
  Every drive starts checked unless the schedule names some, and **Save** is off while none is.
- After **Save** the card says how often the drive backs up, such as "Backs up weekly.". **Off** says nothing.
- When a backup is already due, it starts at once: the card shows its progress and follows it to the end, as in
  JN-SD-008.
- From then on the Quark starts a backup onto the drive on its own whenever the newest backup on it is older than
  the schedule (a day, a week, or 30 days), copying the checked drives.
- A due drive that is listed but not mounted says "Backs up weekly. Due, will run when plugged in." on its card. The
  backup starts once the drive is attached. An unplugged drive has no card, so it shows nothing until it is back.

**Notes:**

- With every drive checked the schedule copies every data drive, a drive plugged in later included.
- A data drive the schedule names but that is unplugged stays in the dialog, and is left out of a backup until it is
  back.
- The schedule belongs to the drive and outlives it being unplugged. Plugging an overdue drive back in starts its
  backup within moments.
- A **Replace soon** drive is never backed up on a schedule; back it up from its card, which asks for the
  acknowledgment first (JN-SD-013).
- A scheduled backup is a job like any other: it shows on the backup drive's card and on the Jobs tab (JN-JOB-001),
  and only one backup per drive runs at a time.
- Other open pages see the change: their cards reread the schedule.
- Only admins see **Schedule** and the schedule line.

---

### JN-SD-020: Restore albums and favorites from a backup drive

**Preconditions:** A snapshot backup (JN-SD-008) on an attached drive holds the database dump
(`postgres_backup.dump`), and the drive has the **Backup drive** role. Nobody on this Quark has an album of their own or
a favorite yet. The accounts whose albums should come back are the ones the backup was taken from, and none of them
is waiting for approval. The caller is an admin.

**Steps:**

1. Navigate to `/settings/storage` and tap **Restore albums and favorites** on the backup drive.
2. The dialog is titled **Restore albums and favorites from this drive**. It says the restore brings back everyone's
   albums, favorites and personal settings, and is refused, changing nothing, if anyone already has albums or
   favorites. It says the restore only goes back onto the accounts the backup was taken from, and is refused,
   changing nothing, if an account was renamed or made again in a different order since, or is still waiting for
   approval; an account made again in the same order, with the same username, is taken as the same account. It says
   anyone whose account was deleted since
   is named, and their albums and favorites are left out. It says to restore the files as well. It names the backup it reads, the newest on the
   drive; on a drive with more than one, the admin can pick another from the **Backup** menu.
3. Enter the admin's login password and tap **Restore**.

**Expected result:**

- The snack bar says how many albums and favorites came back and from which backup, "Restored 3 albums and 12
  favorites, backed up Nov 2, 09.00.".
- Each person's albums, the albums inside them, the photos in each, their favorites and their personal settings
  (theme, notifications) are as they were when the backup was taken.
- When photos in an album or among the favorites are on a drive that is not plugged in, the snack bar says how
  many: "2 photos are on a drive that is not plugged in, and show again once it is."
- When an account in the backup was deleted here since, the snack bar names its username, and that person's
  albums, favorites and settings are left out.
- When an account here holds another account's place in the backup (it was renamed, or made again in a different
  order, since), or is still waiting for approval, the restore is refused, the snack bar names the backup's
  usernames, and nothing changes. A disabled account still gets its albums back. An account deleted and made again
  in the same order, with the same username, cannot be told apart from the old one, and gets its albums back.
- A phone that has backed up photos here since the backup keeps what it has already sent, so it does not send those
  photos again.
- When someone already has an album or a favorite, the snack bar says "An account already has albums or
  favorites." and nothing changes.

**Notes:**

- The empty **Favorites** album every account starts with does not count as an album of their own.
- A person's settings are replaced by the backup's, even when they chose a theme on this Quark first.
- An album only shows photos whose files are here: restore the files too (JN-SD-015).
- A photo keeps the drive it was backed up from. One on a drive that was swapped for another waits for the
  original drive; the restore does not move it to the new one.
- **Restore albums and favorites** is offered only on a drive with the **Backup drive** role, and only to an admin
  (JN-SD-010). It is disabled while any backup runs.

---

### JN-SD-021: Import photos from a camera card

**Preconditions:** The caller is an admin. A camera's SD card, in a card reader, or a camera in mass-storage mode is
plugged into the Quark and mounted. It has a `DCIM` folder at the top. Some of its photos may already be on the
Quark.

**Steps:**

1. Plug the card in. The notification bell shows **Camera card connected**: "It holds 214 photos and 6 videos.
   Open Storage to import them."
2. Tap the notification, or navigate to `/settings/storage`, and tap **Import photos** on the card.
3. The dialog, **Import from** the card's name, says what the card holds and offers the folder the last import
   used, **Camera imports** on built-in storage the first time. Choose another drive from the menu, or tap
   **Change folder** to pick a folder.
4. Optionally tick **Eject the card when done**, then tap **Import**.

**Expected result:**

- A message says the import started and where its summary goes. The import runs as a job: the jobs badge shows
  its progress, and it can be canceled there.
- Each photo and video is copied into `<folder>/<YYYY>/<YYYY-MM-DD>/`, by the day its EXIF says it was taken, or
  by its file date when it has none, as a video does.
- A photo already on the Quark, by content rather than name, is skipped, so a renamed copy is skipped too. Running
  the import again copies nothing.
- A RAW+JPEG pair and a Live Photo's video stay together in one day folder. When a name is taken there, the whole
  pair gets the same number: `IMG_0001_(1).JPG` and `IMG_0001_(1).CR2`.
- When it finishes, `Import summary.txt` in the folder says how many were imported, how many were already on the
  Quark, and names every file that could not be imported and why.
- The new photos show in Photos and in **Recently added**.
- With **Eject the card when done**, the card is ejected once the import completes and can be unplugged.
- The notification goes away once the card is imported, and comes back when new photos are taken on it.

**Notes:**

- The card is never written to: it is read through a read-only view of the whole drive.
- A USB stick without a `DCIM` folder offers no import and brings no notification.
- A file lands under its name only once it is whole, so a failed or canceled import leaves no half file.
- Only one import runs from a card at a time; a second is refused.
- Cameras that connect over PTP/MTP, not as a drive, are not supported.
- Admin-only, like every drive action. The notification can be turned off in Settings under **Camera card
  connected**.

---

### JN-SD-022: The Quark checks its backups on its own

**Preconditions:** A drive with the **Backup drive** role is plugged in and holds at least one backup (JN-SD-008),
for example from a schedule (JN-SD-019).

**Steps:**

1. Let a backup onto the drive finish, then wait up to 15 minutes.
2. As an admin, navigate to `/settings/storage` and read the backup drive's card.
3. Leave the drive plugged in for a week with no new backup.

**Expected result:**

- After step 1, the Quark has checked the newest backup on the drive, the same check **Verify** runs, without anyone
  tapping anything.
- After step 2, the card says "Checked Dec 8." after what the drive holds.
- After step 3, the Quark checks the drive again: at most once a week while nothing new is backed up onto it.
- When a check finds the backup damaged, the card says "Its backup failed a check on Dec 8. Back up onto this drive
  to bring it up to date.", the copies on it stop counting (each one's line reads "This copy failed its last
  check."), the protection level drops with them (JN-SD-012), and admins are told (JN-NT-006).
- The next backup onto the drive is checked in turn, and once a check passes the copies count again and the reminder
  goes.

**Notes:**

- A drive that is unplugged is not checked and keeps its last result, passed or failed.
- A drive is not checked while a backup onto it or a restore from it is waiting or running. A backup that starts
  during a check waits for it to finish.
- Tapping **Verify** still checks on demand. It does not change the recorded result.
- The check reads what restic needs to confirm the backup is whole; it does not copy any file into memory.

---

### JN-SD-023: Anyone can see whether their files are safe (retired)

Retired by #5327: the drawer no longer shows a line about backups. An admin reads the backup status in Settings'
Storage section (JN-SD-012).

---

### JN-SD-024: Keep a locked copy away from home

**Preconditions:** User is signed in as an admin. The household has an account with a storage provider that works
with S3, such as Backblaze B2 or Cloudflare R2, a private bucket there, and a key that can use only that bucket.

**Steps:**

1. Navigate to `/settings/storage`.
2. On the **A copy away from home** card, tap **Set up**.
3. Choose the provider, read its three steps, and enter the storage address, the bucket name, the key ID and the
   key. Choose when to copy and how much of the internet connection it may use, then tap **Continue**.
4. Write the 16 words of the **Backup Recovery Key** on paper, tap **I wrote it down**, type the three words asked
   for, then tap **Finish**.
5. Enter the login password and tap **Save**.

**Expected result:**

- Before step 2 the card says "Not set up" and offers only **Set up**.
- The form says, before anything else, that Quark locks everything before it leaves home, that the provider only
  holds a locked copy, and that the household pays the provider directly. **Continue** is off until the address,
  the bucket and both keys are filled in. The key is hidden as it is typed.
- The schedule offers **Every night (recommended)**, between 1 and 6 in the morning, **Once a day, at any time**
  and **Once a week**. The speed offers **Gentle**, **Faster** and **No limit**; it follows the schedule until one
  is picked by hand.
- The words are shown once, numbered, with where to keep them. A wrong word at the check says which one, such as
  "Word 8 does not match. Check your paper and try again.", and goes no further.
- After **Save** the Quark signs in to the bucket, which can take a minute. When the provider refuses, the dialog
  says why in a sentence, such as "Your storage provider did not accept those keys.", and **Back** returns to the
  form with what was typed still there. A wrong login password says so and saves nothing.
- Once saved, the card says "No copy yet" and when the first copy starts, then "Making the first copy", then
  "Last copy: today at 3:12 AM" with the next copy's time under it.

**Notes:**

- The copy is encrypted on the Quark before upload. The provider cannot read it, and neither can Autobutler.
- The Backup Recovery Key is made in the app, sent to the Quark once to be added to the copy, and stored by
  neither. Without the Quark, those words are the only way to open the copy. It is not the account recovery phrase.
- The bucket's keys are kept sealed on the Quark and are never sent back to the app: **Change** shows the bucket
  and the schedule, with both key boxes empty to keep the saved keys.
- The first copy sends everything and can take days or weeks on a home connection. An **Every night** copy stops
  when its window closes and picks up the next night: the card says "The first copy is partly done".
- **Back up now** starts a copy at once, whatever the schedule. **Turn off** asks for the login password, then
  forgets the bucket and its keys; what is already in the bucket stays until it is deleted with the provider. A
  wrong password says so and leaves the copy on.
- A copy that fails says why and what to do: the keys were not accepted, the bucket is gone, the storage is full,
  or the provider could not be reached. One the Quark can retry reads "The last copy did not finish"; one that
  needs a person reads "The copy has stopped", and admins are told (JN-NT-010).
- Changing only the schedule or the speed of a saved bucket asks for the login password and no new key. A
  different bucket gets a new Backup Recovery Key.
- Restoring from the off-site copy inside the app is not built yet (#5387 lists what is left).
- Only admins see the card. It is hidden on a Quark that shares its storage with other instances.
- Keys: `offsite_backup_card`, `offsite_backup_headline`, `offsite_backup_detail`, `offsite_backup_set_up`,
  `offsite_backup_back_up_now`, `offsite_backup_change`, `offsite_backup_turn_off`,
  `offsite_setup_provider_<name>`, `offsite_setup_endpoint`, `offsite_setup_bucket`, `offsite_setup_key_id`,
  `offsite_setup_key`, `offsite_setup_schedule_<name>`, `offsite_setup_speed_<name>`, `offsite_setup_submit`,
  `backup_recovery_key_word_<n>`, `backup_recovery_key_continue`, `backup_recovery_key_check_<n>`,
  `backup_recovery_key_confirm`, `offsite_setup_password`, `offsite_setup_save`, `offsite_turn_off_password`,
  `offsite_turn_off_error`, `offsite_turn_off_cancel`, `offsite_turn_off_confirm`.

---

### JN-SD-025: Write down the Backup Key

**Preconditions:** Signed in as an admin.

**Steps:**

1. Complete a first backup onto a backup drive (JN-SD-008) — or navigate to `/settings/storage` and tap
   **Write down Backup Key** on the protection card, or tap **Backup Key** below it.
2. Read the one-sentence explanation ("If this Quark is ever lost, these words bring everything back on a new one"),
   type your password, and tap **Show Backup Key**.
3. Write the 16 numbered words down on paper in order, then tap **I wrote it down**.
4. Type back the three sampled words at the positions asked, then tap **Confirm**.

**Expected result:**

- After a first backup finishes onto any backup drive while the Backup Key is still unconfirmed, the prompt opens
  automatically for admins. **Not now** closes it for the current visit and it returns on a later visit.
- Until confirmation passes, admins receive the `backup_key_unconfirmed` notification (linking to `/settings/storage`,
  controllable under Settings → Notifications) and the Storage protection card shows a one-line notice ("Your Backup
  Key isn't written down yet.") with a **Write down Backup Key** button.
- After step 2, a wrong password shows "That password is not right. Try again." and no words.
- After step 3, the 16 words are hidden and three random word positions are checked. Typing a wrong word names that
  word ("Word 8 does not match. Check your paper and try again.") and refuses to mark the key confirmed.
- Once all sampled words match, confirmation is recorded on the Quark (without ever storing the words in settings),
  the `backup_key_unconfirmed` notification clears, and the Storage protection card notice disappears.
- Opening **Backup Key** again after confirmation shows the same 16 words after re-entering your password, with
  **Done** to close.

**Notes:**

- The words open a backup drive on a new Quark if this one is lost (JN-SD-026). Anyone who has both the words and
  a backup drive can read the backup.
- Confirmation is bound to the active Backup Key; generating or rotating a new Backup Key clears confirmation so the
  reminder returns.
- The app keeps the words only while the dialog is open.
- Someone who is not an admin sees no **Backup Key** row, no prompt, no protection card line, and no notification.
- A drive whose last backup finished before this feature has no Backup Key on it until its next backup finishes.

---

### JN-SD-026: Restore a lost Quark from a backup drive onto a new one

**Preconditions:** A new Quark that nobody has set up. A backup drive the old Quark backed up onto (JN-SD-008)
after its Backup Key existed, and the 16 words written down (JN-SD-025).

**Steps:**

1. Plug the backup drive into the new Quark and open the app on its setup page, `/setup`.
2. On the card "We found a backup drive", tap **Restore everything from this drive**.
3. Type the 16 words of the Backup Key, with a space between each, and tap **Continue**.
4. Read "This is what comes back". If a drive in the backup is not plugged in, choose with the switch whether its
   files are copied onto this Quark.
5. Tap **Restore everything from this drive** and wait.
6. On the sign-in page, sign in with the name and password you used on the old Quark.
7. Navigate to `/settings/storage` and watch "Copying your files back" until it reads "Your files are back".
8. Work through the four-step post-restore checklist on the finished card (or tap **Dismiss for now** and reopen it
   later from **After-restore checklist** in Settings → Storage until every item is ticked off).

**Expected result:**

- After step 1, the card appears within a few seconds of plugging the drive in, names the drive and says when it
  was last backed up onto. The form to set up a new Quark stays below it.
- During step 3, the page counts the words ("3 of 16 words") and names any word that is not one of the list.
  **Continue** works only once all 16 are words of the list.
- After step 3, the page says how many accounts and how much the backup holds, lists the drives in it, and marks
  one that is not plugged in. Nothing has been changed yet, on the Quark or the drive.
- During step 5, the page says "Bringing your Quark back" and to keep the drive plugged in.
- After step 5, the sign-in page says "Your Quark is back. Sign in with the name and password you used before.
  Your files are still being copied."
- After step 6, every account, album, vault, chat and setting is as it was when the backup was made. Everyone signs
  in again: the old Quark's sign-ins do not come back.
- During step 7, the card shows how far the copy is. The Quark can be used meanwhile, and files appear as they are
  copied.
- When the copy is done, the card says how many files came back, names any drive whose files were left on the
  backup drive, states in one line what did not come back (trash, version history, and anything newer than the
  backup), and shows the admin a four-step checklist:
  - **Turn backups back on** — explains that backups are paused on the old drives so the restored backup is not
    written over, notes that the restored drive is now the only copy and suggests backing up onto a second drive
    before reusing it, and opens backup schedules.
  - **Everyone signs in again** — explains that old sign-ins do not come back and phone auto-backup stops until each
    phone signs in, and links to Settings → People.
  - **Turn remote access back on** — explains that pairing does not come back, and links to Settings → Network.
  - **Check the Backup Key** — explains that the restored Quark keeps the same 16 words, opens the Backup Key check,
    and confirms JN-SD-025 when completed or ticked off.
- Each checklist item can be ticked off. Tapping **Dismiss for now** hides the banner and shows an
  **After-restore checklist** entry in Settings → Storage with the remaining step count until all four items are
  done; once all four are ticked off, tapping **Done** removes it permanently.

**Notes:**

- The backup drive is never written to: not when it is plugged in, not when it is checked, and not by the restore.
- Words that do not open the drive show "Those words do not open this drive. Check each word against your written
  copy and try again. Nothing on the drive was changed." Nothing is restored.
- A backup made by a newer Quark is refused with the version that made it and "Update this Quark, then try again."
- When the newest backup on the drive is damaged, the page says so and offers **Try the backup from …** for each
  earlier one.
- A drive with no finished backup, a drive from before Backup Keys, and a Quark without room for the files are each
  refused in a sentence, before anything is changed.
- If the drive is unplugged while files are copied, the card reads "Copying your files stopped". Plug it back in
  and tap **Carry on copying**: files already copied are kept and none is copied twice or overwritten.
- Backups onto the old Quark's drives do not run until an admin chooses a schedule again (JN-SD-019), so the backup
  that was restored from is not written over.
- **Set up as a brand-new Quark instead** leaves the wizard with nothing changed. Once any account exists, the
  Quark refuses to restore over it.
- A missing drive's files can be copied to built-in storage or left on the backup drive. Putting them on a
  different USB drive is not offered yet.
