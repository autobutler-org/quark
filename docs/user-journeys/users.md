# Users Journeys

Covers the admin-only **People** section of Settings (`/settings/people`): the accounts on a Quark, and what an
admin can do with each. It was the Users page until #4152 and a tab of Quark admin until #5166; `/users` and every
path under it now open `/settings/people`, as do the old `/admin/people` and `/system/people`. The section is one list: **Requests**, **People**, **Groups**, **Recent decisions**, then **Activity log**.

Every journey assumes the user is signed in as an admin unless its preconditions say otherwise.

---

### JN-USR-001: Open the People section

**Preconditions:** User is signed in as an admin.

**Steps:**

1. Open the navigation drawer.
2. Tap **Settings**, then **People** under **This Quark**.

**Expected result:**

- App navigates to `/settings/people`. **Groups** follow the people further down the same list (JN-USR-015).
- The drawer has no **Users** row of its own (#4152).
- The **People** section lists every account on the Quark. Admins are marked **Admin**, and disabled accounts
  **Disabled**.
- The signed-in account is marked **You** and has no actions menu.

**Notes:**

- The list refreshes on its own when any admin, on any client, changes an account.

---

### JN-USR-002: A non-admin has no People tab

**Preconditions:** User is signed in to an account that is not an admin.

**Steps:**

1. Open the navigation drawer.
2. Type `/settings/people` into the address bar, then an old link, `/users`.

**Expected result:**

- The drawer has no **Users** entry, and Settings lists no **People** row.
- Both addresses land on `/files`, with a note that the page is for admins.

**Notes:**

- The redirect asks the Quark whether the account is an admin, so an admin opening a `/settings/people` or `/users`
  link lands on the tab.
- The Quark refuses every account request from a non-admin with 403 either way.

---

### JN-USR-003: Make someone an admin

**Preconditions:** Another active account exists that is not an admin.

**Steps:**

1. Navigate to `/settings/people`.
2. Tap the actions menu on that account's row.
3. Tap **Make admin**.
4. Read the dialog, then tap **Cancel**.
5. Repeat steps 2 and 3, then tap **Make admin** in the dialog.

**Expected result:**

- After step 3, a dialog asks **Make <name> an admin?** and says what it gives: "They can open everyone's files and
  photos, including photos marked private, remove accounts, including yours, and reset this Quark. They can't open
  your vault or your private chats."
- After step 4, the dialog closes and nothing changes: the account is not an admin.
- After step 5, the row is marked **Admin**.
- That person's Settings gains the **This Quark** sections, **People** among them, without signing out.

**Notes:**

- Only promoting asks first; **Remove admin** (JN-USR-004) does not.
- A second admin clears the **Name a second adult** reminder (JN-NT-009).
- Keys: `promote_user_confirm`, `promote_user_cancel`.

---

### JN-USR-004: Remove an admin

**Preconditions:** Another admin exists besides the signed-in one.

**Steps:**

1. Navigate to `/settings/people`.
2. Tap the actions menu on the other admin's row.
3. Tap **Remove admin**.

**Expected result:**

- The row is no longer marked **Admin**.
- That person loses every **This Quark** section of Settings but Jobs without signing out, and is moved to `/files`
  if they were on one.
  Their own vault stays theirs.

---

### JN-USR-005: The last admin stays an admin

**Preconditions:** The signed-in account is the only admin on the Quark.

**Steps:**

1. Navigate to `/settings/people`.
2. Find your own row.

**Expected result:**

- Your row, marked **You · Admin**, has no actions menu, so nothing on this page can leave the Quark without an admin.

**Notes:**

- The Quark enforces the same rule: removing the last active admin is refused with 409, which the app shows as "This
  Quark needs at least one admin. Make someone else an admin first."

---

### JN-USR-006: Add a user

**Preconditions:** No account named `dee` exists.

**Steps:**

1. Navigate to `/settings/people`.
2. Tap **Add user**.
3. Enter `dee` as the username, and an initial password twice.
4. Tap **Add user** in the dialog.

**Expected result:**

- The dialog closes and `dee` appears in **People**.
- A folder `users/dee` exists in Files, owned by `dee`.
- `dee` can sign in with that password, and sees their recovery phrase once (JN-AUTH-013). The app makes that
  phrase at `dee`'s first sign-in.

**Notes:**

- The admin never sees the recovery phrase.
- Homes live under `users/`, so a top-level folder named `dee` is a different thing and does not stop the account
  being created.
- A username must be up to 32 lowercase letters, numbers, dots, dashes or underscores, starting with a letter or
  number. The dialog says so before sending.
- **Opens on** lets the admin pick an initial app for the new account from the apps turned on for it, or leave it on
  **Automatic** (#4120).

---

### JN-USR-007: Adding a user whose folder already exists

**Preconditions:** A folder `users/eli` exists with files in it. No account is named `eli`.

**Steps:**

1. Navigate to `/settings/people`.
2. Tap **Add user**, and enter `eli` with a password.
3. Tap **Add user** in the dialog.

**Expected result:**

- The account is created, and `users/eli` becomes its home with everything already in it.
- `eli` owns `users/eli` and can upload to it.

**Notes:**

- The accounts, not the folders, decide whether a username is taken. An admin can make `users/eli` and fill it
  before the account exists; whoever gets the name `eli` gets that folder.
- A taken username shows "That username is taken." and the dialog stays open with what was typed.

---

### JN-USR-008: Approve an account request

**Preconditions:** Someone has requested an account (JN-AUTH-009).

**Steps:**

1. Navigate to `/settings/people`.
2. In **Requests**, find the requested username.
3. Tap **Approve**.

**Expected result:**

- The request leaves **Requests** and the account appears in **People**.
- The requester can sign in (JN-AUTH-011).
- A folder `users/<username>` exists in Files, owned by them, so their first upload lands somewhere.
- **Recent decisions**, after **Groups**, lists the username first: "Approved by <admin>" and how long ago.

**Notes:**

- The list refreshes on its own when a new request arrives, on any client.
- A home of that name that already exists becomes theirs, with whatever is in it. An account is never approved
  without a home it owns.
- **Recent decisions** keeps the last 100 approvals and denials, newest first, and every admin sees the same
  list. Before any decision it reads "No decisions yet".
- The approval dialog lets the admin choose which apps the account can open and which enabled app it opens on
  (**Opens on**), and edit both later from the account's menu. It starts from the default apps (JN-USR-023).

---

### JN-USR-009: Deny an account request

**Preconditions:** Someone has requested an account (JN-AUTH-009).

**Steps:**

1. Navigate to `/settings/people`.
2. In **Requests**, find the requested username.
3. Tap **Deny**.

**Expected result:**

- The request leaves **Requests** and no account is created.
- The username is free again at once: a new request or an admin-created account can take it.
- **Recent decisions**, after **Groups**, lists the username first: "Denied by <admin>" and how long ago.

---

### JN-USR-010: Turn account requests off

**Preconditions:** Account requests are on (the default).

**Steps:**

1. Navigate to `/settings/people`.
2. Turn off **Allow account requests**.

**Expected result:**

- The switch stays off after a refresh.
- The sign-in page no longer offers to request an account (JN-AUTH-012).
- Requests already waiting stay in **Requests** and can still be approved or denied.

---

### JN-USR-011: Disable an account

**Preconditions:** Another active account exists.

**Steps:**

1. Navigate to `/settings/people`.
2. Tap the actions menu on that account's row.
3. Tap **Disable**.

**Expected result:**

- The row is marked **Disabled**.
- That person is signed out everywhere, and signing in shows "This account is turned off. Ask an admin of this
  Quark." (JN-AUTH-014).
- Their files and shares stay as they were.

---

### JN-USR-012: Enable an account again

**Preconditions:** JN-USR-011 complete.

**Steps:**

1. Navigate to `/settings/people`.
2. Tap the actions menu on the disabled account's row.
3. Tap **Enable**.

**Expected result:**

- The row is no longer marked **Disabled**.
- That person can sign in again, with everything they had.

---

### JN-USR-013: Delete an account

**Preconditions:** Another account exists that owns a folder.

**Steps:**

1. Navigate to `/settings/people`.
2. Tap the actions menu on that account's row.
3. Tap **Delete**.
4. Read the confirmation, and tap **Delete**.

**Expected result:**

- The account leaves **People** and can no longer sign in.
- The folders it owned stay where they are, and the signed-in admin now owns them, including anything of theirs in
  the trash.
- Tapping **Cancel** in step 4 changes nothing.

---

### JN-USR-014: Your own account has no actions here

**Preconditions:** User is signed in as an admin.

**Steps:**

1. Navigate to `/settings/people`.
2. Find your own row.

**Expected result:**

- Your row, marked **You**, has no actions menu: turning off or deleting your own account happens from Settings.

**Notes:**

- The Quark refuses an admin action on the caller's own account with "Use Settings to change your own account."

---

### JN-USR-015: See the groups

**Preconditions:** User is signed in as an admin.

**Steps:**

1. Navigate to `/settings/people`.
2. Scroll to **Groups**, below the people.

**Expected result:**

- **everyone** is listed first and reads **Every account**. It has no actions menu: every account is in it, so it
  can't be renamed or deleted, and its members can't be changed.
- Every other group is listed by name, with how many members it has.

**Notes:**

- The list refreshes on its own when any admin, on any client, changes a group or who is in one.

---

### JN-USR-016: Create a group

**Preconditions:** User is on Settings › People, at **Groups**.

**Steps:**

1. Tap **New group**.
2. Type `Family` and tap **Create**.
3. Tap **New group** again, type `family`, and tap **Create**.

**Expected result:**

- After step 2 the dialog closes, and **Family** is listed with **No members**.
- A folder named `Family` is made in `groups`, which the group can write to. Everyone added to the group reaches it
  (JN-FB-035); nobody else does.
- After step 3 the dialog stays open and reads "A group with that name already exists.": names are unique ignoring
  case.

**Notes:**

- A name has 1 to 64 characters, isn't `.` or `..`, and has no slashes, line breaks or tabs. It is also the name of
  the group's folder, so it has to be one folder name.
- A folder of that name already sitting in `groups` is adopted, with its content, rather than refused.

---

### JN-USR-017: Rename a group

**Preconditions:** A group named `Family` exists.

**Steps:**

1. Under **Groups**, tap the actions menu on **Family**'s row.
2. Tap **Rename**, change the name to `Household`, and tap **Rename**.
3. Make a folder called `Neighbors` in `groups` (JN-FB-009), then rename **Household** to `Neighbors`.

**Expected result:**

- The row reads **Household**, with the same members.
- Whatever was shared with the group is still shared with it.
- The group's folder is renamed to match, the way any other move goes: what is shared on it, the favorites in it and
  its album items all follow, and open clients see the move without a refresh (JN-FB-024).
- Step 3 is refused with "a folder with that name is already in groups; move or rename it first", and the group keeps
  the name it had.

---

### JN-USR-018: Add and remove group members

**Preconditions:** A group named `Family` exists, along with an active account `bob` and a disabled account `cy`.

**Steps:**

1. Under **Groups**, tap the actions menu on **Family**'s row, then **Members**.
2. Search for `bob` and tap his row.
3. Tap the remove button on **bob**'s row in the members list.

**Expected result:**

- The picker lists only accounts that can sign in and aren't already members, so `cy` isn't offered.
- After step 2 **bob** is listed as a member, the picker stops offering him, and **Family**'s row reads **1 member**.
- Whatever is shared with **Family** appears in bob's Files without a refresh (JN-FB-024).
- After step 3 bob is no longer a member, and what was shared with **Family** leaves his Files.

**Notes:**

- If the account stops being able to sign in before it is added, the sheet reads "That account can't join a group.
  Only accounts that can sign in can be added."
- A disabled account that was already a member stays one.

---

### JN-USR-019: Delete a group

**Preconditions:** A group named `Family` exists, and a folder is shared with it.

**Steps:**

1. Under **Groups**, tap the actions menu on **Family**'s row, then **Delete**.
2. Read the confirmation, and tap **Delete**.

**Expected result:**

- **Family** leaves the list.
- Its members lose what was shared with **Family**. Their accounts and their own files stay.
- The group's folder in `groups`, and everything in it, stay too. With the group gone only an admin reaches that
  folder, to hand it to someone else (JN-FB-027) or to remove it.
- Tapping **Cancel** in step 2 changes nothing.

---

### JN-USR-020: The everyone group has a folder

**Preconditions:** User is signed in as an admin. A second account, `bob`, is not an admin.

**Steps:**

1. Navigate to `/files` and open `groups`.
2. Open `everyone` and upload a file into it (JN-FB-006).
3. Sign in as `bob` and tap **Groups**.

**Expected result:**

- `groups/everyone` exists without anyone having made it, and every account can read and write in it — a shared
  drawer nobody has to be added to.
- bob sees `everyone` among his group folders and can open the uploaded file.

**Notes:**

- The quark gives any group with no folder one at startup, so a Quark upgraded from before group folders gets
  `everyone` and a folder for each group it already had.
- A group named before names had to be one folder name — one holding a slash — keeps no folder rather than being
  given one somewhere else in the tree.

---

### JN-USR-021: Set and remove your profile picture

**Preconditions:** User is signed in. A photo is on the device, such as one taken with location turned on.

**Steps:**

1. Navigate to `/settings/account`.
2. In the **Profile** card, tap **Choose picture** and pick the photo.
3. Tap **Choose picture** again and pick a different photo.
4. Tap **Remove**.

**Expected result:**

- Before step 2 the circle shows the user's initials on a color of their own, and there is no **Remove** button.
- After step 2 the circle shows the photo, cropped square around its center, and **Remove** appears. Every other
  signed-in app refreshes to the new picture without reloading.
- After step 3 the new photo replaces the old one everywhere, with no stale copy left in any image cache.
- After step 4 the initials are back and **Remove** is gone.
- Picking a file over 10 MB says the picture is too large, and picking a file that isn't an image says the Quark
  can't read it. The picture already set stays in both cases.

**Notes:**

- The Quark keeps only a 256x256 copy it re-encoded itself, so the photo's EXIF, location included, is not stored.
- Pictures are not end-to-end encrypted: any signed-in account can see anyone's, as it can see their username.
- Deleting an account deletes its picture (JN-USR-013), and resetting the Quark deletes them all.

---

### JN-USR-022: See where people, clients, disks and access are managed

**Status:** Retired (#4213). The **Where things live** card explained the old split between Settings, System and
Users. People, clients and disks are now sections of Settings under **This Quark**, a group whose first line says
changes there apply to the whole household (#5166). Folder access is still set from **Share…** in Files (JN-FB-027).

---

### JN-USR-023: Set the default apps for every account

**Preconditions:** User is signed in as an admin. `bob` follows the default apps; `cy` has apps of their own.

**Steps:**

1. Navigate to `/settings/people`.
2. In **People**, tap **Default apps**.
3. Turn **Photos** off and tap **Save**.

**Expected result:**

- The **Default apps** row names the apps that are on, or reads **Every app** (#5132).
- `bob`'s row reads **Default apps**, and `bob` can no longer open Photos, without signing out.
- `cy`'s row reads **Own apps:** and the apps they have, which do not change.

**Notes:**

- A fresh Quark defaults to every app. Upgrading changes nobody's access: an account that held every app follows
  the default, and any other keeps the apps it had as its own.
- Every app in the drawer has a switch, **Music**, **Videos** and **Feeds** included (#5325). Without Files, Music
  and Videos still play what they list from folders the account can open. Upgrading gave Music to every account
  with Files, Videos to every account with Files or Photos, and Feeds to every account with any app.
- An account whose opening app or pinned apps leave the default keeps opening: it falls back to the first app it
  can still open, and the pin is left out of its drawer.
- **Add user** and **Approve** start from the default apps. Leaving them as they are makes an account that follows
  the default; changing them gives it apps of its own.
- **Edit apps** on an account that follows the default works the same way: saving it with the default apps, or
  changing only **Opens on**, leaves it following the default.
- An admin always reaches Settings and its **This Quark** sections, even with no apps at all, so the default can be put back.

---

### JN-USR-024: Give one account its own apps, then put it back on the default

**Preconditions:** User is signed in as an admin. `bob` follows the default apps.

**Steps:**

1. Navigate to `/settings/people`.
2. Open `bob`'s menu, tap **Edit apps**, turn **Chat** off and tap **Save**.
3. Open `bob`'s menu again and tap **Use default apps**.

**Expected result:**

- After step 2 `bob`'s row reads **Own apps:** and the apps left on. A later change to the default apps does not
  reach `bob`.
- After step 3 the app says "bob uses the default apps now.", `bob`'s row reads **Default apps**, and `bob` can open
  exactly the default apps again.

**Notes:**

- **Use default apps** is offered only on an account with apps of its own, including the admin's own row.
- `bob`'s opening app and pinned apps are kept through both changes.

---

### JN-USR-025: Print a household sheet

**Preconditions:** User is signed in as an admin.

**Steps:**

1. Navigate to `/settings/people`.
2. In **People**, tap **Print household sheet**.
3. If there is only one active admin, read the notice and optionally tap **Name a second adult** to return to the
   **People** list.
4. Fill in any of the optional notes (where this Quark sits, where the backup drives are kept, where the Backup Key
   is kept — the place only, somewhere other than where the backup drive is kept, never the words — where the sealed
   recovery phrase is kept and whose it is, whose name the internet contract, internet box login, and any custom
   domain are in, and the away-from-home connection service if it was changed (JN-ST-058)) or leave them blank to fill
   in by hand.
5. Tap **Print**.

**Expected result:**

- The dialog shows the Quark's name, home address, Quark ID, and active admins, has no field for passwords or secrets,
  and reminds the admin to write their recovery phrase by hand on separate paper in a sealed envelope kept apart from
  the sheet.
- When only one active admin exists, the dialog says so and offers **Name a second adult**.
- Tapping **Print** builds a one-page A4 or Letter PDF on the device and opens the platform print dialog, then closes
  the sheet dialog once printing finishes.
- The printed page holds: what the Quark is, its name, home address, Quark ID, a QR code of the `/connect?id=` home
  link (JN-ST-045), who can look after it (the active admins), the filled-in notes or blank lines to write by hand,
  the six steps to follow, and the date it was printed.
- Nothing typed in the dialog is saved on the Quark or on the device, and no password, recovery phrase, vault data,
  two-factor secret or code, one-time sign-in link (`quark://app/add-quark`), remote-access address or household token,
  or backup key is ever printed.
- A non-admin member never sees **Print household sheet**, in Settings or in Settings search (JN-USR-002).

**Notes:**

- No new backend endpoint is used: the Quark's home address, ID, and `/connect?id=` link come from
  `GET /api/v1/identity/connect`, and its name comes from `GET /api/v1/hostname` when available.
- Keys: `household_sheet_tile`, `household_sheet_one_admin_notice`, `household_sheet_name_second_adult`,
  `household_sheet_quark_location`, `household_sheet_backup_drives`, `household_sheet_backup_key`,
  `household_sheet_recovery_phrase`, `household_sheet_internet_contract`, `household_sheet_internet_box`,
  `household_sheet_custom_domain`, `household_sheet_connection_service`, `household_sheet_cancel`,
  `household_sheet_print`, `household_sheet_retry`.

---

### JN-USR-026: Join a household Quark from an invitation and turn on photo backup

**Preconditions:** An admin is signed in on the household Quark and invites a new family member (`grandma`) from
Settings › People by tapping **Invite**. The family member has the Quark app on their phone, is on the home Wi-Fi,
and has no account session yet.

**Steps:**

1. Point the phone's camera at the invitation QR code the admin showed (or open the shared invitation link, or tap
   **Have an invitation?** on the sign-in screen and paste the link or code).
2. Wait while the phone connects to the household Quark automatically and greets you with **Welcome, grandma**.
3. Choose a password of at least 8 characters, enter it a second time to confirm, and tap **Continue**.
4. Write down, copy, or save the 16 recovery words to a file (`quark-recovery-phrase-<username>.txt`, plain unprotected
   text, as in JN-AUTH-001), check **I have written down or saved my recovery words.**, and tap **Continue**.
5. On **Back up your phone's photos?**, read that your photos and videos stay on your Quark at home, and tap
   **Turn on photo backup**.
6. Allow photo library access when the phone asks, answer **Also use mobile data when you're away?**, read the plain progress line (such as "Checking the photos on this
   phone" or "Backing up 12 of 480"), and tap **Go to Photos**.

**Expected result:**

- After step 1, the app finds the Quark on the home network, pins its certificate, and checks the invitation without
  asking the family member to type an address or username.
- After step 3, the account `grandma` is created with a home folder `users/grandma`, and the admin never sees the
  password or the recovery words.
- After step 4, the phone is signed in and starts automatic per-device remote access setup in the background (#2876)
  so Quark keeps working away from home when remote access is on.
- After step 5 and 6, phone photo backup is on (#4162), shows a plain progress message, and tapping **Go to Photos**
  lands in **Photos** (`/photos`), not Settings.
- The mobile data question in step 6 comes before anything is uploaded, and works as in Settings (JN-ST-040).
- Tapping **Not now** on step 5 skips photo backup for now and still lands in **Photos**, where a card offers it again
  (JN-PH-101). The page after an ordinary sign-in does not open as well.
- Opening an invitation that is older than 7 days, was canceled by an admin, or has already been used shows
  "This invitation has expired or has already been used. Ask the person who invited you to send a new invitation." with
  a **Sign in** button.

**Notes:**

- Invitations last 7 days, are single use, and work even when **Allow account requests** (JN-USR-010) is turned off.
- While an invitation is waiting, admins see it under **Pending invitations** in Settings › People with its remaining
  time and a **Cancel** button. Canceling frees the username immediately and makes the link stop working.
- Only the SHA-256 hash of the invitation code is stored on the Quark, so the QR code and link are shown once when
  created; if lost, an admin cancels the pending invitation and sends a new one.
- Keys: `users_invite`, `invite_user_username`, `invite_user_submit`, `share_invitation_qr`,
  `share_invitation_copy_link`, `share_invitation_copy_code`, `pending_invitation_<id>`,
  `pending_invitation_cancel_<id>`, `sign_in_have_invitation`, `invite_code_input`, `invite_password_field`,
  `invite_confirm_password_field`, `invite_password_submit`, `invite_phrase_copy`, `invite_phrase_save`,
  `invite_phrase_save_status`, `invite_phrase_save_error`, `invite_phrase_ack`, `invite_phrase_continue`,
  `invite_backup_enable`, `phone_backup_mobile_data_confirm`, `phone_backup_mobile_data_cancel`, `invite_backup_skip`, `invite_backup_progress`, `invite_open_photos`.

---

### JN-USR-027: Read what was done to your own account

**Preconditions:** Signed in as any account, admin or not. An admin has turned the account off and on again, or
changed who can open one of its folders.

**Steps:**

1. Navigate to `/settings/account`.
2. Scroll to **Account activity**.
3. Tap **Show older**, when it is offered.

**Expected result:**

- Each event is one sentence, newest first, with how long ago it happened: "alex turned off your account.",
  "alex turned your account back on.", "alex changed who can open your folder Home › Taxes.", "Your password was
  changed."
- An event with a reason shows it underneath as "Reason: ...".
- Nothing about any other account is listed, for an admin either.
- **Show older** adds the next 50 events under the ones showing, and goes away on the last page.
- An account nothing has happened to reads "Nothing has been done to your account".

**Notes:**

- The list is `GET /api/v1/account/activity`, which only ever returns events whose target is the caller (#5448).
  It is the audit log of `docs/design/admin-access-to-accounts.md`; nobody can edit or delete an entry, an admin
  included.
- Events older than 365 days are removed, though the newest 10,000 on the Quark are always kept.
- Opening the section clears the bell's notice about these events (JN-NT-011).
- Keys: `activity_row_<id>`, `activity_show_older`.

---

### JN-USR-028: An admin reads the Activity log

**Preconditions:** Signed in as an admin. Accounts have been created, approved, made admin or turned off.

**Steps:**

1. Navigate to `/settings/people`.
2. Scroll to **Activity log**, after **Recent decisions**.

**Expected result:**

- Every account's events are listed newest first, naming who did it and to whom: "alex made mom an admin.",
  "alex deleted sam's account.", "mom's password was changed.", "alex added sam to the group Parents."
- What the admin reading did reads "You ...", and what was done to them reads "... you ...".
- A change to someone's sharing names the folder and nothing inside it.
- **Recent decisions** above it is unchanged.

**Notes:**

- The list is `GET /api/v1/admin/activity`, admin-only, which also takes `category` (`accounts`, `security` or
  `sharing`) and `account`; the app does not offer those filters yet (#5448).
- A non-admin has no People section (JN-USR-002), and the route answers them 403.
- Keys: `activity_row_<id>`, `activity_show_older`.
