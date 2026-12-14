# Notifications Journeys

Covers the notifications a Quark has for an account: the bell in every main page's top bar, the list it opens, and
the Settings switch that turns a type off. The types today are the backup reminders, `backup_due`, `backup_stale`
and `backup_check_failed`, and `camera_card`.

The bell shows whenever someone is signed in. It wears a count while the account has notifications and no count
while it has none. Push delivery waits on #1150; this is in-app only (#2493, under the epic #1145).

---

### JN-NT-001: An admin is told a backup is due

**Preconditions:** User is signed in as an admin. This Quark has never completed a snapshot backup.

**Steps:**

1. Open any main page, such as Files.
2. Tap the bell in the top bar.
3. Tap **Back up this Quark**.

**Expected result:**

- After step 1, the bell shows a count of 1 and its tooltip reads "1 notification".
- After step 2, a **Notifications** sheet opens with one row, **Back up this Quark**, saying this Quark has never
  been backed up.
- After step 3, the sheet closes and the Quark admin page opens on its Storage tab, where a backup is started
  (JN-SD-008).

**Notes:**

- The list comes from `GET /api/v0/notifications`: one entry with `type` `backup_due`, `link` `/admin/storage`
  and no `lastBackupAt`. The Quark sends no text; the app writes the row from the type.
- A Quark whose last snapshot backup ran before this feature shipped also reads as due, because the completion
  time was not recorded then. Its next snapshot backup records it.
- Opening the bell again shows the same single row. Nothing is stored for each request, so the reminder cannot
  pile up.
- Keys: `notifications_bell`, `notification_tile_backup_due`.

---

### JN-NT-002: An admin is told the last backup is stale

**Preconditions:** User is signed in as an admin. The last snapshot backup completed 30 or more days ago.

**Steps:**

1. Tap the bell in the top bar.

**Expected result:**

- The sheet has one row, **Your backup is out of date**, naming the date the last backup finished.
- Tapping the row opens the Quark admin page's Storage tab.

**Notes:**

- The entry's `type` is `backup_stale` and its `lastBackupAt` is when that backup completed.
- The 30 days are `notificationutil.BackupStaleAfter`. The trigger policy is provisional until product settles it
  (#2493).
- A backup younger than 30 days produces no row. A backup crosses the 30 days with no event, so the app asks
  again each time the bell is opened and each time the app comes back to the foreground.
- Key: `notification_tile_backup_stale`.

---

### JN-NT-003: The reminder clears after a snapshot backup

**Preconditions:** User is signed in as an admin and the bell shows a backup reminder. A drive with the
snapshot-backup role is connected.

**Steps:**

1. Start a snapshot backup (JN-SD-008) and wait for it to complete.
2. Tap the bell in the top bar.

**Expected result:**

- After step 1, the bell's count goes away without a reload.
- After step 2, the sheet says **You're all caught up**.

**Notes:**

- A backup that fails or is canceled records nothing, so the reminder stays.
- The Quark publishes `backup_completed` on the event stream when the backup finishes; that is the app's cue to
  ask again.
- The completion time is kept on the Quark, not on the backup drive, so unplugging the drive afterwards does not
  bring the reminder back.

---

### JN-NT-004: Turn a notification type off

**Preconditions:** User is signed in as an admin and the bell shows the **Back up this Quark** reminder.

**Steps:**

1. Open Settings. On the General tab, find **Notifications**.
2. Turn **No backup yet** off.
3. Tap the bell in the top bar, then close the sheet.
4. Pick a different theme color on the same tab.
5. Turn **No backup yet** back on.

**Expected result:**

- After step 1, there is one switch for each type, **No backup yet**, **Backup out of date**, **Camera card
  connected** and **Backup failed its check**, all on.
- After step 2, the bell's count goes away.
- After step 3, the sheet says **You're all caught up**.
- After step 4, the switch is still off and the bell still has no count.
- After step 5, the bell's count is back.

**Notes:**

- The setting belongs to the account. Another admin still gets the reminder.
- Each type is turned off separately.
- The switches are saved as `disabledNotifications` in `PUT /api/v0/settings/me`, next to `themeColor`. That
  request replaces the settings whole, so the app reads the settings and sends them all back with the one change.
  This is what step 4 checks: a color save that sent only `themeColor` would turn every type back on.
- An unknown type, or the same type listed twice, is refused with 400 and nothing is saved. If a save is refused,
  the switch flips back and the reason shows under the switches.
- Keys: `notification_toggle_<type>`, such as `notification_toggle_backup_due` and
  `notification_toggle_backup_check_failed`.

---

### JN-NT-005: A non-admin gets no backup reminder

**Preconditions:** User is signed in as a non-admin. This Quark has never completed a snapshot backup.

**Steps:**

1. Tap the bell in the top bar.
2. Open Settings and look through the General tab.

**Expected result:**

- After step 1, the bell has no count and the sheet says **You're all caught up**.
- After step 2, there is no **Notifications** section.

**Notes:**

- Only an admin can start a backup (JN-SD-010), so only admins are reminded, and `GET /api/v0/notifications`
  answers a non-admin with an empty list.
- Every type today goes to admins only, so a non-admin has nothing to switch. The section will show for everyone
  once there is a type every account receives. A non-admin reads whether the files are safe from the drawer instead
  (JN-SD-023).

---

### JN-NT-006: An admin is told a backup failed its check

**Preconditions:** User is signed in as an admin. The Quark's own check of a backup drive found its newest backup
damaged (JN-SD-022).

**Steps:**

1. Tap the bell in the top bar.
2. Tap **A backup failed its check**.
3. Back up onto the drive again, and wait for the Quark to check the new backup.

**Expected result:**

- After step 1, the sheet has a row **A backup failed its check**: "On Dec 8, 2026, the Quark found a backup it
  could not read. It no longer counts as a copy. Open Storage to back up again."
- After step 2, the Quark admin page opens on its Storage tab, where the drive's card says its backup failed a check.
- After step 3, once the new backup passes its check, the row is gone.

**Notes:**

- One entry per backup drive whose last check failed: `type` `backup_check_failed`, `deviceSerial` the drive's
  serial, `checkedAt` when the check ran, and `link` `/admin/storage`.
- A drive that is unplugged keeps its last result, so the row stays until the drive is back and passes a check.
- The app asks again when a check finishes (`backup_checked`), as well as on the events JN-NT-002 lists.
- It can be turned off in Settings under **Backup failed its check** (JN-NT-004).
- Key: `notification_tile_backup_check_failed`.
