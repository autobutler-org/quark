# Notifications Journeys

Covers the notifications a Quark has for an account: the bell in every main page's top bar, the list it opens, and
the Settings switch that turns a type off. The types today are the admin-only backup and camera reminders
(`backup_due`, `backup_stale`, `backup_check_failed`, `backup_key_unconfirmed`, `camera_card`), the admin-only reminders about the copy kept
away from home (`offsite_backup_failed`, `offsite_backup_stale`), the admin-only reminder to name a second admin
(`one_admin`) and the admin-only notice of what another admin did to an account (`household_activity`), plus
per-account batched feed notifications (`feed_new_entries`), shared-album photo comment notifications
(`photo_comments`), due calendar reminders (`calendar_reminder`) and the notice of what was done to the account
itself (`account_activity`).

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
- After step 3, the sheet closes and Settings opens on its Storage section, where a backup is started
  (JN-SD-008).

**Notes:**

- The list comes from `GET /api/v1/notifications`: one entry with `type` `backup_due`, `link` `/settings/storage`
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
- Tapping the row opens Settings' Storage section.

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

1. Open Settings and select **Notifications** (`/settings/notifications`).
2. Turn **No backup yet** off.
3. Tap the bell in the top bar, then close the sheet.
4. Pick a different theme color on the same tab.
5. Turn **No backup yet** back on.

**Expected result:**

- After step 1, admins see switches for **No backup yet**, **Backup out of date**, **Camera card connected**, **Backup failed its check**, **New feed articles**, **Calendar reminders**, **Only one admin**, **Copy away from home stopped**, **Copy away from home out of date**, and **Comments on shared albums**, plus a **Quiet hours** control, all enabled by default (Quiet hours off by default).
- After step 2, the bell's count goes away.
- After step 3, the sheet says **You're all caught up**.
- After step 4, the switch is still off and the bell still has no count.
- After step 5, the bell's count is back.

**Notes:**

- The setting belongs to the account. Another admin still gets the reminder.
- Each type is turned off separately.
- The switches are saved as `disabledNotifications` in `PUT /api/v1/settings/me`, next to `themeColor`. That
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
2. Open Settings and select **Notifications** (`/settings/notifications`).

**Expected result:**

- After step 1, the bell has no backup count and the sheet shows no backup or camera notifications (saying **You're all caught up** when no feed notifications are active).
- After step 2, **Notifications** shows **New feed articles**, **Calendar reminders**, **Comments on shared albums**, and **Quiet hours**, and hides all admin-only backup and camera switches (`notification_toggle_backup_due` etc.).

**Notes:**

- Only an admin can start a backup (JN-SD-010), so only admins receive backup or camera reminders, and `GET /api/v1/notifications` excludes them for non-admins.
- Feed notifications (`feed_new_entries`) are scoped per account and available to every signed-in account.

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
- After step 2, Settings opens on its Storage section, where the drive's card says its backup failed a check.
- After step 3, once the new backup passes its check, the row is gone.

**Notes:**

- One entry per backup drive whose last check failed: `type` `backup_check_failed`, `deviceSerial` the drive's
  serial, `checkedAt` when the check ran, and `link` `/settings/storage`.
- A drive that is unplugged keeps its last result, so the row stays until the drive is back and passes a check.
- The app asks again when a check finishes (`backup_checked`), as well as on the events JN-NT-002 lists.
- It can be turned off in Settings under **Backup failed its check** (JN-NT-004).
- Key: `notification_tile_backup_check_failed`.

---

### JN-NT-007: Receive batched notifications for new feed articles

**Preconditions:** User is signed in (admin or non-admin) and opted at least one feed subscription into `all` or `digest` notifications in `/feeds`.

**Steps:**

1. Wait for or trigger a non-first feed sync (`POST /api/v1/feeds/sync`) that adds new entries.
2. Tap the bell in the top bar.
3. Tap the **New feed articles** or **Feed digest** row.
4. Optionally configure **New feed articles** global mute or **Quiet hours** in Settings -> Notifications.

**Expected result:**

- After step 1, all qualifying `all`-mode feeds in the sync run combine into one notification row, and `digest`-mode feeds coalesce into a single pending **Feed digest** row.
- After step 2, the row displays only entry and feed counts (and the feed's display name when a single feed triggered it, e.g. `"3 new articles in Tech Blog"` or `"12 new articles in 4 feeds"`), never article titles or feed URLs.
- After step 3, tapping a single-feed notification navigates to `/feeds?feedId=<id>`, tapping a multi-feed notification opens `/feeds` (**All Unread**), and active batches are dismissed (`POST /api/v1/feeds/notifications/dismiss`).
- While global mute (`disabledNotifications` containing `feed_new_entries`) or `notificationQuietHours` covers the current time, `GET /api/v1/notifications` omits `feed_new_entries`.

**Notes:**

- First syncs (including OPML bulk imports) never generate feed notifications, and non-first syncs with GUID regeneration anomalies (`dedupeAnomaly`) suppress notifications.
- Clients refetch automatically on `feed_synced` and `feed_state_changed` SSE events.
- Keys: `notification_tile_feed_new_entries`, `notification_tile_feed_new_entries_digest`, `notification_toggle_feed_new_entries`, `notification_quiet_hours_toggle`, `notification_quiet_hours_start`, `notification_quiet_hours_end`.

---

### JN-NT-008: Be reminded of a calendar event on any page

**Preconditions:** User is signed in (admin or non-admin) and has added a timed event starting within the week, with
**Remind me** set to **15 min** (JN-CA-007).

**Steps:**

1. Open any page other than Calendar, such as Files, and wait until 15 minutes before the event.
2. Tap the bell in the top bar.
3. Tap the reminder's row.
4. Wait until the event starts.

**Expected result:**

- After step 1, the bell wears a count without a reload.
- After step 2, the row reads "Dentist · starts in 15 min", with the day and time under it, and counts down each
  minute. An all-day event's reads "Ada's recital · today" or "· tomorrow", with "All day" and its date under it.
- After step 3, the calendar opens on the event's day, in the view chosen in Settings.
- After step 4, the row is gone. An all-day event's stays until its last day ends.

**Notes:**

- A reminder is due from its time until a timed event starts, or until an all-day event's last day ends: the rule the
  Calendar page's reminder bar uses, so the two always agree. The Calendar page keeps its own bar.
- Derived, not stored: there is nothing to dismiss. Turn the type off under **Calendar reminders** (JN-NT-004).
  Quiet hours do not hold a calendar reminder back.
- An account gets the reminders of the events it is reminded of (#4857, JN-CA-007): those that name it, those for the
  whole household, those that name nobody which it added, and those that name nobody which nobody added. An event it
  added for someone else reminds that person, not it, unless it turned on **Also remind me about everyone else's
  events** in Settings > Apps > Calendar. A followed calendar it hid on the Calendar page (#4885) sends it none.
- The entry carries `eventId`, `eventTitle`, `startsAt` and `allDay`. The answer's `refreshAt` says when the list next
  changes, and the app asks again then; it also asks on `calendar_changed`.
- Keys: `notification_tile_calendar_reminder_<eventId>_<start in ms>`, `notification_toggle_calendar_reminder`.

---

### JN-NT-009: The only admin is asked to name a second adult

**Preconditions:** User is signed in as this Quark's only active admin. At least one other active account was
created 7 or more days ago.

**Steps:**

1. Tap the bell in the top bar.
2. Tap **Name a second adult**.
3. Make another account an admin (JN-USR-003).
4. Remove that admin (JN-USR-004), or disable their account.

**Expected result:**

- After step 1, the sheet has a row **Name a second adult**: "You're the only person who can look after this Quark.
  Choose someone who could take over."
- After step 2, Settings opens on its People tab.
- After step 3, the row is gone.
- After step 4, the row is back.

**Notes:**

- A household of one never sees it: it needs another active account at least 7 days old. Pending requests and
  disabled accounts do not count, and neither does an account made less than 7 days ago.
- Only an admin gets it; the other accounts do not.
- Derived on each request, not stored: there is nothing to dismiss. Turn it off under **Only one admin**
  (JN-NT-004); that hides it for that account only.
- The entry is `type` `one_admin` with `link` `/settings/people`.
- Keys: `notification_tile_one_admin`, `notification_toggle_one_admin`.

---

### JN-NT-010: An admin is told the copy away from home has stopped

**Preconditions:** User is signed in as an admin. The off-site copy is set up (JN-SD-024), and its copies keep
failing or it has not finished one for two weeks.

**Steps:**

1. Tap the bell in the top bar.
2. Tap **The copy away from home has stopped**.
3. Fix what the card says, then tap **Back up now** and let the copy finish.

**Expected result:**

- After step 1, the sheet has a row **The copy away from home has stopped** saying why and what to do, such as
  "Your storage provider did not accept the keys. Choose Change and enter them again. Open Storage to see it."
- A copy that has only gone quiet reads **The copy away from home is out of date**: "The last copy finished on
  12/1/2026. Leave your Quark on and connected, or open Storage to copy now."
- After step 2, Settings opens on its Storage section, where the **A copy away from home** card says the same.
- After step 3, once a copy finishes, the row is gone.

**Notes:**

- A failure the Quark cannot retry past (keys refused, bucket gone, storage full) raises the row at once; one it can
  (the provider was unreachable) raises it after two failures in a row. One slow night raises nothing.
- The entry is `type` `offsite_backup_failed` with `failure` (`sign-in`, `bucket`, `full`, `unreachable`, `key` or
  `other`) and `checkedAt` when it failed, or `offsite_backup_stale` with `lastBackupAt`. Both link to
  `/settings/storage`.
- Out of date means no finished copy for 14 days, or 35 on a weekly schedule.
- Each can be turned off in Settings under **Copy away from home stopped** and **Copy away from home out of date**
  (JN-NT-004).
- Keys: `notification_tile_offsite_backup_failed`, `notification_tile_offsite_backup_stale`,
  `notification_toggle_offsite_backup_failed`, `notification_toggle_offsite_backup_stale`.


---

### JN-NT-011: Be told when something is done to your account

**Preconditions:** Signed in as `mom`. An admin, `alex`, has just made `mom` an admin. A second admin, `sam`, is
signed in on another device.

**Steps:**

1. As `mom`, tap the bell.
2. Tap **A change to your account**.
3. As `sam`, tap the bell, then tap **A change to who uses this Quark**.

**Expected result:**

- After step 1, the sheet has a row **A change to your account**: "alex made you an admin. Open Settings to see it."
  Several unread events read as a count instead: "3 changes were made to your account. Open Settings to see them."
- After step 2, Settings opens on **Account**, where **Account activity** lists the events (JN-USR-027), and the row
  is gone from the bell.
- After step 3, `sam`'s row reads "alex made mom an admin. Open People to see it.", Settings opens on **People**,
  where the **Activity log** lists it (JN-USR-028), and the row is gone from `sam`'s bell.
- `alex`, who did it, gets neither row.

**Notes:**

- `account_activity` goes to the account an event was done to: made or removed as an admin, turned off or on, an
  admin changing its sharing or removing its public link, and any change to its password or recovery phrase, the
  last three even when the account made the change itself. `household_activity` goes to the other admins when an
  account is made or removed as an admin, turned off or deleted (#5448).
- Each entry carries `activityCount` and the newest event's `activityAction` and `activityActor`
  (`household_activity` also `activityTarget`), never a path or a reason. An event older than 30 days raises no
  notice.
- Opening the list is what clears the notice: the app sends `PUT /api/v1/account/activity/seen` or
  `PUT /api/v1/admin/activity/seen` with the newest event shown. Quiet hours do not hold these back.
- Each can be turned off in Settings under **Changes to my account** and **Changes to other accounts**
  (JN-NT-004).
- Keys: `notification_tile_account_activity`, `notification_tile_household_activity`,
  `notification_toggle_account_activity`, `notification_toggle_household_activity`.
