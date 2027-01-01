# Settings Journeys

<!-- cspell:ignore EFGH IJKL MNOP -->

Covers the Settings page (`/settings`): this device and this account (host management, theme, this device's own
remote access, and sign out), and what an admin looks after for the whole Quark (its remote access, connected
devices, SSH, version, upkeep and beta features). The whole Quark's sections were a page of their own, Quark admin,
from #4152 until #5166 brought them back into Settings; their journeys keep their IDs here.

Settings is one list of sections, each with its own URL (#2350, #5166, #5170). The list opens with a summary card
(signed-in person and a one-line Quark health status) and a search field that finds a setting by name. On a phone
`/settings` is the list, and tapping a row opens that section with a back button to the list. On a wide window the
list is a sidebar beside the open section, and `/settings` opens Appearance. An unknown section lands on the list.
Old links still work: `/settings/general` opens `/settings/device` (where backend hosts live), `/settings/updates`
and `/settings/features` open `/settings/maintenance`, and `/admin/<tab>` opens `/settings/<tab>`.

The list has three groups, with live status lines and count badges drawn from local state and one lightweight summary
call (`GET /api/v1/settings/summary`). **For you**: Account, Appearance, Notifications, Apps, and This device.
**This Quark**, under the line "Changes here apply to the whole household.": People ([users.md](users.md)), Storage
and backups ([storage-devices.md](storage-devices.md)), Health ([health.md](health.md)), Jobs ([jobs.md](jobs.md)),
Network and remote access, and Updates and maintenance. **Help**: About. Every **This Quark** section but Jobs is
admin-only, and a member's list shows Jobs alone there.

| Section | URL | Holds |
| --- | --- | --- |
| **Account** | `/settings/account` | Profile card (avatar, username, role, picture controls, and **Sign out**), **Chat nickname** ([JN-CHAT-064](chat.md)), two-factor authentication, **Sign-in & security** (Connect a phone, Change password, New recovery phrase), Sessions, Share links, Users and groups / admin note, then an **Account and data** row at the bottom that leads to **Import from cloud provider** and Delete account |
| **Appearance** | `/settings/appearance` | Theme (System, Light, Dark), high contrast, left-handed mode, personal theme color, and (for admins) this Quark's default theme color |
| **Notifications** | `/settings/notifications` | Unified phone notification permission banner on mobile, **This phone** (**Calendar alerts**, **Morning summary** and **Backup reminders** ([JN-PH-100](photos.md)) on mobile), account-wide **Chat alerts** (Do Not Disturb on all platforms), in-app bell toggles with **Quiet hours**, and admin alerts (consolidated **Backup alerts**, camera card, and only one admin) |
| **Apps** | `/settings/apps` | Grouped by feature: **Navigation** (**Quark opens on**, **Pinned apps**), **Calendar** defaults ([JN-CA-011](calendar.md), [JN-CA-023](calendar.md)), **Photos** defaults (download format, download privacy, photo folders, look-back, shared library, photo map with admin shortcut to Offline map), **Music** defaults (volume leveling, equalizer, online lyrics, **Music player apps** / OpenSubsonic), **Books** (**Reading apps & e-readers** / OPDS), **Vault** (**Password autofill** on mobile), and **Import** (**Import from cloud provider** and **Import from Google Drive**) |
| **This device** | `/settings/device` | Grouped into **Connection** (backend hosts and this device's remote access), **Photos on this device** (phone backup, photo cache, and kept albums), and **App** (auto-refresh interval and demo mode) |
| **About** | `/settings/about` | The app's version, Help & Support, Terms of Service, Privacy Policy, API Explorer, data attributions, and the software bill of materials |

The admin-only sections under **This Quark** that this file covers:

| Section | URL | Holds |
| --- | --- | --- |
| **Network** | `/settings/network` | Connect a device, the Quark's remote access, connected devices, the device name and SSH access |
| **Maintenance** | `/settings/maintenance` | **Updates** (the Quark's version, a note that updates are managed for you), **Keep it running** (Restart, Rescan music library, Offline map), **Beta features** (only while a beta exists), and last **Reset this Quark** in a red-tinted box |

---

### JN-ST-001: View settings page

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/settings`.
2. Open each section in turn: on a phone, tap its row and then the back button; on a wide window, tap its row in
   the sidebar.
3. Use the browser's Back button.
4. Reload the page.

**Expected result:**

- Step 1 shows the list of sections on a phone. On a wide window it shows the list beside Appearance.
- Each section in step 2 changes the address bar to its own URL (the tables above) and shows that section.
- On a phone, the back button and the system back button return to the list at `/settings`.
- Back returns to the previous section.
- A reload, or opening any section's URL directly, shows that same section.
- Nothing destructive is on any tab. Delete account sits behind the **Account and data** row at the bottom of the
  Account tab, below Sign out (JN-ST-026). Reset this Quark is the last entry on Settings › Maintenance (JN-ST-027).
- While the Quark cannot be reached, a banner at the top of the list, and of Appearance, This device, Apps and
  notifications, Account and About, says so.

---

### JN-ST-002: Add a new quark host

**Preconditions:** User is on the This device section of Settings (`/settings/device`).

**Steps:**

1. Tap **Add host** (or the `+` button in the hosts section).
2. Enter the host URL.
3. Confirm.

**Expected result:**

- New host appears in the hosts list.
- App can be switched to connect to the new host.
- Saving makes the new host the active one, so its terms come next (JN-AUTH-008). The terms page opens with a
  line naming the Quark just added and saying every Quark asks for this the first time you connect to it (#2064).

---

### JN-ST-003: Switch active host

**Preconditions:** Multiple hosts are configured.

**Steps:**

1. Navigate to `/settings/device`.
2. Tap a non-active host in the list.

**Expected result:**

- Active host changes.
- App begins using the new host for all API calls.

---

### JN-ST-004: Edit an existing host

**Preconditions:** At least one host is configured.

**Steps:**

1. Navigate to `/settings/device`.
2. Tap the edit action on a host entry.
3. Modify the URL or label.
4. Confirm.

**Expected result:**

- Host entry reflects the updated values.

---

### JN-ST-005: Remove a host

**Preconditions:** At least two hosts are configured (to avoid removing the only one).

**Steps:**

1. Navigate to `/settings/device`.
2. Tap the remove/delete action on a non-active host.
3. Confirm.

**Expected result:**

- Host is removed from the list.
- Active host is unchanged.

---

### JN-ST-006: Toggle app theme (light / dark / system)

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/settings/appearance` and find **Theme**.
2. Pick **System**, **Light** or **Dark**.
3. Tap the theme toggle in the app bar, on Settings or on any other page.

**Expected result:**

- **Theme** in Settings is the full control: it is the only place to choose **System**.
- The app bar toggle is the shortcut between light and dark. Its icon and tooltip name the mode a tap switches to; on
  **System** it shows the automatic icon and a tap picks **Light**.
- Both change the same setting: after step 3 the **Theme** selection has moved to match, and after step 2 the toggle
  offers the other mode.
- UI theme changes immediately.
- Setting is persisted across app restarts.
- The theme belongs to the account (#1914): signing in to the same account on another device picks it up there. The
  sign-in page and an offline start show the last theme for that Quark and account on this device, and switching
  hosts (JN-ST-003) or accounts switches it at once, before the Quark answers. A change made while signed out is kept
  for that Quark and account until the next sign-in, which takes the account's theme if it has one.

---

### JN-ST-007: View installed version

**Preconditions:** An admin is on Settings › Maintenance (`/settings/maintenance`).

**Steps:**

1. Find the **Quark version (installed)** card.

**Expected result:**

- Installed version string is displayed.

---

### JN-ST-008: Check for available updates

**Preconditions:** An admin is on Settings › Maintenance (`/settings/maintenance`). Quark can reach the update source.

**Steps:**

1. Find the **Quark version (installed)** card.
2. Tap **Check for updates** (or wait for it to load automatically).

**Expected result:**

- A list of available versions is shown.
- The current installed version is indicated.

---

### JN-ST-009: Update to a new version

**Preconditions:** User is signed in as an admin. A newer version is available (JN-ST-008).

**Steps:**

1. Select the target version from the dropdown or list.
2. Tap **Update**.

**Expected result:**

- Update process begins with a progress indicator.
- On completion, the installed version reflects the new version.
- An app newer than its Quark can't use it when the Quark is older than v0.75.0, at home or away. Every page then says
  that the Quark needs an update and that an admin can do it from a web browser (`quark_too_old_banner`), not that the
  Quark is out of reach. It goes away once the Quark is updated (#5792).

---

### JN-ST-010: Enable auto-update (retired)

Retired by #2792: the switch stored a setting nothing read, so a Quark never updated itself. The Maintenance tab now
says updates are manual, and an admin starts each one (JN-ST-009). Automatic updates came back with #3113: see
JN-ST-059.

---

### JN-ST-011: Enable remote access

**Preconditions:** User is signed in as an admin and on Settings › Network (`/settings/network`). Remote access is currently off.

**Steps:**

1. Find the Remote access section.
2. Tap **Set up remote access**.
3. Tap **Turn on remote access** in the sheet.
4. Wait, or close the sheet partway.

**Expected result:**

- Step 2 opens a sheet saying what remote access does, with **Turn on remote access** and **Not now**, and that it
  comes with the Quark: no extra account, no subscription, nothing else to install. Nothing in the flow names
  Tailscale, a tailnet, a key, or an address (#2857).
- The Quark fetches its own key from the provisioning service; the user never sees or enters a key
  (#1876). The first enable creates the Quark's own household on the tailnet and joins it under a hostname
  unique to the device; enabling again after a disable rejoins the same household (#2358).
- After step 3 the sheet shows a checklist: *Preparing a private connection*, then *Connecting your Quark*, then
  every step ticked and **Remote access is on** with **Done**. It moves by itself as the Quark reports its state,
  every few seconds, with no reload.
- Closing the sheet partway leaves setup running. The section reads **Connecting…**, then **On**, with *Reachable
  away from home*. The remote address is never shown (the app keeps it for its own routing, #1880).
- A non-admin sees what remote access is and that an admin turns it on for the household, with no button and no
  directions to the page they are already on (#2901).
- If the Quark cannot start remote access, at boot or on enable, or the tailnet rejects its key, the sheet closes
  and the section says **Couldn't connect**: it is still switched on, the Quark keeps trying, and it lists what to
  try, with **Try again**, **Turn off** and **Get help**, which opens the support page in the browser and leaves the
  section where it is (#2902). The reason is in the Quark's log, never on screen.
- After a restart the Quark reconnects with its saved enrollment and does not fetch a new key.
- If the connection service was replaced and no longer knows the Quark, the Quark joins it again by itself, within
  about ten minutes and with no restart. For 30 days the section then says that phones have to be opened at home
  once, where each one pairs again on its own (#5903).

---

### JN-ST-012: Disable remote access

**Preconditions:** User is signed in as an admin. Remote access is currently enabled.

**Steps:**

1. Navigate to `/settings/network`, the Remote access section.
2. Turn the **Your Quark** switch off.
3. Tap **Cancel**, then turn the switch off again and tap **Turn off**.

**Expected result:**

- Step 2 asks **Turn off remote access for everyone?** and says what that does: devices away from home lose the
  Quark, home keeps working, and added devices stay added.
- **Cancel** leaves remote access on.
- **Turn off** turns remote access off, says so in a snack bar, and the section offers **Set up remote access**
  again.
- The Quark logs its node out of the tailnet and keeps its machine key, so enabling again rejoins as the same node.
- A non-admin sees the switch on but cannot move it.

---

### JN-ST-013: Copy remote access URL (retired)

Retired by #2857: Settings no longer shows the remote address. The app keeps it for its own routing (#1880), and
nobody needs to type or paste it.

---

### JN-ST-014: View connected client devices

**Preconditions:** At least one device has connected to the quark.

**Steps:**

1. Navigate to `/settings/network`.
2. Find the Connected devices section.

**Expected result:**

- Each device is named for what it is ("Chrome on macOS", "Safari on iPhone", "Quark app") with when it was last
  active. No IP address, User-Agent string or request count is shown.
- The device showing the list is named "This browser", or "This device" in the app.

---

### JN-ST-015: Remove a connected device from the list

**Preconditions:** User is signed in as an admin. A device other than the one in use is listed (JN-ST-014).

**Steps:**

1. Tap **Remove from this list** on a device. The device in use has no such button.
2. Confirm.

**Expected result:**

- Device is removed from the list.
- It is not signed out, and it is listed again the next time it talks to the quark. Signing a device out is
  JN-ST-029.

---

### JN-ST-016: Open storage devices from settings

**Preconditions:** A Quark is configured.

**Steps:**

1. Navigate to `/settings/apps`.
2. Tap **Storage devices**.

**Expected result:**

- Settings opens on its Storage section (`/settings/storage`), listing the drives (JN-SD-001).
- Settings keeps no drive list of its own (#2350): viewing, mounting and renaming drives happen on Settings' Storage section.

---

### JN-ST-017: Mount a storage device from settings

**Status:** Retired (#2350). Mounting is on Settings' Storage section, JN-SD-003.

---

### JN-ST-018: Rename a storage device from settings

**Status:** Retired (#2350). Renaming is on Settings' Storage section, JN-SD-006.

---

### JN-ST-020: View Software Bill of Materials (SBOM)

**Preconditions:** User is on the About tab of Settings (`/settings/about`).

**Steps:**

1. Find the **Software Bill of Materials** section.
2. Expand the Go dependencies tile.
3. Expand the Flutter packages tile.

**Expected result:**

- Both sections list their respective packages with version numbers.

---

### JN-ST-021: Adjust auto-refresh interval

**Preconditions:** User is on the This device section of Settings (`/settings/device`).

**Steps:**

1. Find the refresh interval setting.
2. Change the interval (e.g. from 15 s to 30 s).

**Expected result:**

- The new interval is applied to auto-refreshing pages (health, devices, etc.).
- The interval belongs to the account (#1914), like the theme (JN-ST-006): the same account on another device uses
  it too, and it is restored per Quark and account the same way. Pages already open, and the control here, switch to
  the account's interval as soon as it arrives. A refused save says so ("Couldn't save your settings…") and the new
  interval still applies on this device.

---

### JN-ST-022: Sign out from settings

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/settings/account`.
2. Tap **Sign out**, the first entry on the tab.
3. Confirm if prompted.

**Expected result:**

- Session is cleared.
- App redirects to `/login`.
- On a phone, its remote-access connection to this Quark stops and is forgotten. Whoever signs in next is set up
  afresh the next time the phone is home, and does not inherit the last person's (#3785).
- See also JN-AUTH-007.

---

### JN-ST-023: Toggle demo mode

**Preconditions:** User is on the This device section of Settings (`/settings/device`), signed in to a Quark.

**Steps:**

1. Find the **Demo mode** toggle.
2. Enable it.
3. Open Files, Photos, Calendar and Music.

**Expected result:**

- The whole app shows the bundled samples (`assets/demo/`) instead of the Quark, as in JN-AUTH-026, and
  **Exit demo** heads the Settings list.
- Sample photos open in the image viewer, can be starred (locally only), and their albums open in place on the
  Photos page from the sidebar (JN-PH-012), with **All photos** returning to the sample library.
- Album creation, renaming, deletion, and adding sample photos to albums are disabled.
- This device shows only its **App** group; the saved Quarks and the phone backup are hidden until the demo ends.
- The setting persists across app restarts.
- Switching the toggle off returns the app to the saved Quark, still signed in, with nothing from the sample set
  rendered.

---

### JN-ST-024: Turn SSH access on and off

**Preconditions:** Logged in as an admin (JN-AUTH-002). The Quark runs the NixOS appliance image, where Quark runs as
a systemd service and the image ships an SSH server. SSH access starts off.

**Steps:**

1. Navigate to `/settings/network` and find **SSH access**.
2. Tap **Add key**, paste a public key (the contents of `~/.ssh/id_ed25519.pub`), and tap **Add key**.
3. Switch **SSH access** on and confirm **Turn on**.
4. From a computer on the same network, run `ssh quark@quark.local`.
5. Try `ssh root@quark.local`.
6. Back in settings, remove the key with its delete button and switch **SSH access** off.

**Expected result:**

- The key appears under **Allowed keys** by its comment, with its SHA256 fingerprint.
- Step 3 asks for confirmation first; cancelling leaves SSH off.
- Step 4 signs in as `quark` with the key. Sign-in is by key only: the SSH server accepts no password, and `quark`
  is the only account it lets in.
- Step 5 is refused: root can never sign in over SSH.
- After step 6, port 22 is closed and nothing answers `ssh`. The switch stays where it was left across a reboot: the
  SSH server only starts when the switch's flag file, `/var/lib/quark/ssh-enabled`, exists.
- On a Quark that can't manage SSH, the section shows the reason instead of the controls: it isn't running Linux,
  Quark isn't running as a systemd service, the `quark` account has no login shell, or the server runs in
  multi-instance mode, where host access is managed by the infrastructure instead.
- On a Quark that runs beside other services on a computer it does not manage (`QUARK_SHARED_HOST`, which the NixOS
  `services.quark` module sets), there is no **SSH access** section and no device name field at all, and the Storage
  tab says the Quark does not manage the computer's drives instead of offering to mount, eject or assign them.

Access takes both admin actions: a key with the switch off lets no one in, and the switch with no key lets no one
in. There is no password login on the appliance, at the console or over SSH: the image sets no password for `quark`
or `root`, so a keyboard and monitor give no way to sign in.

**Notes:** Admin-only; other accounts don't see the section, and `/api/v1/ssh/*` answers them 403. Keys live in
`/var/lib/quark/.ssh/authorized_keys`.

### JN-ST-025: Repair the installation

**Retired.** #4683 removed **Repair installation**, the `/api/v1/admin/repair` routes and `quark install`,
whose setup the repair reapplied. Nothing replaces it: a NixOS appliance's system is declarative and changes only
through an OTA update. The steps below describe the removed feature.

**Preconditions:** Logged in as an admin (JN-AUTH-002). The Quark runs on Linux as its installed service
(`sudo quark install`), with a unit from after #2120.

**Steps:**

1. Navigate to `/settings/maintenance` and find **Repair installation**.
2. Tap **Repair installation**, then **Cancel** in the confirmation.
3. Tap **Repair installation** again and confirm **Repair**.
4. Wait a few seconds, then reload the settings page.

**Expected result:**

- Step 2 does nothing; the confirmation says Quark will restart and be unavailable for a few seconds.
- Step 3 shows "Quark is restarting". The service exits, systemd starts it again, and the restart reapplies the
  system setup as root (the sudoers rule and the unit are rewritten).
- After step 4 the page loads normally again.
- On a Quark whose unit predates #2120, the section shows no button but the one-time command to run on the device,
  `sudo quark install`. After running it, the button appears.
- On a Quark that is not Linux or not the installed service, the section does not appear at all.

**Notes:** Admin-only; other accounts don't see the section, and `/api/v1/admin/repair` answers them 403. The button
asks for a restart and nothing more: no new privileges or sudoers entries.

### JN-ST-026: Delete your account

**Preconditions:** Logged in (JN-AUTH-002), as any account.

**Steps:**

1. Navigate to `/settings/account`. Below **Sign out**, tap **Account and data**.
2. Tap **Delete account**.
3. Type a wrong password and tap **Delete my account**.
4. Tap **Delete account** again, type your password and tap **Delete my account**.

**Expected result:**

- The Account tab shows no Delete account or Reset entry itself, only the **Account and data** row. It opens
  a page with a back button, not the drawer.
- Step 2 asks for your password, hidden with a show/hide toggle, and says your files stay on the Quark. The button
  stays disabled until something is typed.
- Step 3 shows "That password isn't right. Nothing was deleted." You stay signed in and nothing is deleted.
- Step 4 deletes the account, signs you out everywhere, and goes to `/login`, or to `/setup` when it was the last
  account.

**Notes:** Required by App Store Review Guideline 5.1.1(v): deletion starts in the app and is easy to find (#1762).
The password travels in the request body, never the URL, and attempts share the sign-in rate limit (#2346).

### JN-ST-027: Reset this Quark

**Preconditions:** Logged in as an admin (JN-AUTH-002).

**Steps:**

1. Navigate to `/settings/maintenance`.
2. Tap **Reset this Quark**, the last entry on the tab, in its own red-tinted box.
3. Choose what to erase, type your password and tap **Reset this Quark**.

**Expected result:**

- The entry sits after **Keep it running** and **Beta features**, not beside **Delete account** under Account and
  data: it wipes the household's whole device, not one account (#4151, #4152). Other accounts can't open the tab.
- Each entry says how far it reaches before it is tapped: **Delete account** removes only your account and leaves
  your files and other accounts; **Reset this Quark** erases every account, and names the **Quark data on attached
  drives** box as where attached drives are included.
- Step 2 offers **Accounts and settings** and **Stored files** checked, and **Quark data on attached drives**
  unchecked, and reads back what the reset erases and keeps. Nothing can be sent without a password and at least
  one box.
- A wrong password shows "That password isn't right. Nothing was deleted."
- The right one erases what was chosen and returns the Quark to first-boot setup. **Stored files** takes the trash and
  the cached thumbnails with it. **Accounts and settings** takes profile pictures, chat files and emoji, and any
  Google Drive sign-in with it.
- Every instance of the Quark serving this install then restarts within a few seconds, the one that handled the
  request included, so requests can fail briefly after the reset goes through. Nothing the old install left in
  memory (caches) survives the restart, and the file index is walked again from the disk.

**Notes:**

- A reset of only **Stored files** or **Quark data on attached drives** restarts the Quark too. Deleting just your
  own account (JN-ST-026) is not a reset and restarts nothing.

---

### JN-ST-028: Turn a beta feature off

**Preconditions:** Logged in as an admin (JN-AUTH-002). A second, non-admin account is signed in on another device.
The Quark has at least one feature still in beta.

**Steps:**

1. Navigate to `/settings/maintenance`.
2. Under **Beta features**, turn off a feature marked **Beta**.
3. On the member's device, open the drawer, then open the feature's page directly.

**Expected result:**

- Each beta shows its name, a **Beta** badge, what turning it off does, and a switch. The switch holds still until the
  Quark has saved it.
- The member's drawer loses the feature's row without a reload, and a member already on its page is moved to Files.
- Opening the page directly goes to Files.
- Turning it back on brings the row back for everyone. The copy says so plainly: turning a beta off hides it and keeps
  its stored data.

**Notes:**

- Slides is not a beta (#2869). It stays in the drawer and at `/slides`. An admin cannot turn it off, and stored
  presentations stay.
- Non-admins can't open Settings › Maintenance, and `/settings/features` or `/settings/maintenance` sends them to Files.
  With no feature in beta, admins get no **Beta features** section either.
- A refused change says so ("Couldn't change the feature…") and leaves the switch where it was.

---

### JN-ST-029: See and sign out your sessions

**Preconditions:** User is logged in.

**Steps:**

1. Navigate to `/settings/account`.
2. Find the **Sessions** card under **Sign out**.
3. Tap the sign-out button on a session other than **This session** and confirm.
4. Tap **Sign out everywhere else** and confirm.
5. Tap the sign-out button on **This session** and confirm.

**Expected result:**

- The card lists every session of the account with when it signed in and when it was last used, and marks the one
  in use as **This session**.
- After step 3 that session is gone from the list, and whoever was using it has to sign in again.
- After step 4 only **This session** is left, and **Sign out everywhere else** is disabled.
- Step 5 signs out the same way **Sign out** does (JN-ST-022): the session is cleared and the app goes to `/login`.
- A failure shows a "Couldn't ..." sentence in the card and leaves the list as it was.

---

### JN-ST-030: Add a Quark by name on a router that appends `.lan`

**Preconditions:** The Quark is on the same Wi-Fi as the phone. The router registers it in its own DNS as
`quark.lan`, and the phone cannot resolve `quark.local` (Android before 12, for one).

**Steps:**

1. Open **Add host** (JN-ST-002), or the first-run **Connect to your Quark** form on the login page.
2. Type `quark.local`, `quark.lan`, `quark.local.lan` or plain `quark`, and save.

**Expected result:**

- The Quark is added whichever of those forms was typed, as long as one of `quark.local`, `quark.lan` or `quark`
  answers. The address saved is the one that answered, so a typed `quark.local` is stored as `https://quark.lan`.
- The typed address is tried first; the other names are only tried when it does not answer (#2518).
- An IP address, a public name and `localhost` are tried exactly as typed.
- When no name answers, the form says it couldn't connect and keeps what was typed, so the user can enter the IP
  address shown on the device instead.

---

### JN-ST-031: Pick a theme color

**Preconditions:** Logged in as an admin (JN-AUTH-002). A second, non-admin account is signed in on another device.

**Steps:**

1. As the member, navigate to `/settings/appearance` and find **Theme color**, below **Theme**.
2. Tap a swatch, then drag the hue slider for a custom color.
3. As the admin, find **This Quark's default** on the same tab and tap a swatch.
4. As the member, tap **Use this Quark's default**.
5. Sign out as the member.

**Expected result:**

- The whole theme follows the picked color at once, in light and dark mode: the app bar and the drawer take a
  clearly colored tone of it, page backgrounds and cards a faint tint, and buttons, selection and switches a
  stronger tone of the same hue. The focus ring stays the site blue, off the button fill. Only the hue of a
  custom color is kept, so every surface stays legible.
- **Classic**, the first swatch, is Quark as it ships: bone and warm-black surfaces with ink for buttons,
  selection and links. A Quark where nobody has picked a color looks that way.
- After step 3 the member's color does not change: their own choice wins. After step 4 it becomes the admin's
  choice, and later changes to the Quark's default reach them without a reload.
- The sign-in page keeps the color the member last saw on this Quark. A Quark the app has never signed in to shows
  that Quark's default.
- The theme color belongs to the account and the Quark: the same account on another device gets the same color, and
  switching hosts (JN-ST-003) switches color with it. Light, dark and system mode follow the account too (JN-ST-006).

**Notes:**

- Non-admins get no **This Quark's default** section, and the Quark refuses the change from them.
- A refused change says so ("Couldn't save your theme color…") and puts the previous color back.

---

### JN-ST-032: See how the app reaches the Quark from any page

**Preconditions:** The mobile or desktop app is signed in to a Quark (the indicator never shows on web).

**Steps:**

1. On any main page, tap the connection indicator at the end of the app bar (home, cloud, or crossed-out cloud).
2. Read the sheet, then tap **Your Quark**.

**Expected result:**

- Step 1 opens a **Connection** sheet saying, in plain words, whether the app is talking to the Quark on the home
  network, through remote access, or can't reach it at all, with what that means (#2857).
- The **Your Quark** row says whether remote access is on, off, connecting, or couldn't connect. When the Quark
  is still being asked it says *Checking remote access…*, and when it can't be asked it says it couldn't load the
  status (#2904).
- Step 2 closes the sheet. For an admin it opens `/settings/network`, the Quark's remote access; for anyone else
  `/settings/device`, where **This device** holds this device's own (#4152).
- Nothing in the sheet names Tailscale, an address, or a raw error.

**Notes:**

- On iOS, Android, Linux, macOS, and Windows (#4097, #5676, #5677), the app embeds its own userspace remote-access node
  (no root, TUN device, or system install required). Signing in at home pairs the device automatically and heals itself when needed; signing
  out stops the node and forgets the pairing (#3785). Both the connection sheet and **This device** on Settings › This
  device offer a switch that pauses or resumes remote access on this device only (worded **Remote access on this
  phone** on mobile and **Remote access on this computer** on Linux, macOS and
  Windows) alongside **Details for support**. A member reaches it there too.
- On a computer, the connection is checked again within a few seconds of it waking from sleep, also with the window
  left open (#5679). A laptop closed at home and opened somewhere else finds its Quark over remote access.

---

### JN-ST-033: Turn on left-handed mode

**Preconditions:** User is logged in, on a phone or a narrow window.

**Steps:**

1. Navigate to `/settings/appearance` and turn on **Left-handed mode**, below **Theme**.
2. Tap the brand button, now at the right end of the app bar.
3. Open Files, then the Vault with the vault unlocked.
4. Turn **Left-handed mode** off again.

**Expected result:**

- Step 1 mirrors the app bar at once, on Settings and on every other drawer page: the brand button sits against the
  right edge with the refresh button inside it, and the page's actions run in from the left (#1812).
- Step 2 slides the drawer in from the right edge. A swipe in from that edge opens it too.
- The floating **Create** button on Files sits at the bottom left, and the Vault's **New entry** runs in from the
  left with the rest of its top bar.
- Only the controls change sides. Text, lists and the inside of each button read the way they always do.
- Step 4 puts everything back.
- Setting is persisted across app restarts. It is per device, unlike the theme (JN-ST-006).

**Notes:**

- Off by default.
- Drill-down pages (editors, viewers) keep their back button on the left, and overlays inside a page, such as the
  controls on a photo, do not move yet.

---

### JN-ST-034: Send, save or copy the app logs for a bug report

**Preconditions:** User is on the About tab of Settings (`/settings/about`), in the iOS, Android or desktop app.

**Steps:**

1. Find the **Help & Support** section.
2. Tap **View app logs**.
3. Read what the logs include, what they never include, and where they go (`support@autobutler.org`), and optionally tap
   **Show exactly what's in them** to see every line.
4. Tap **Send to support** (on iOS, Android, macOS and Windows) to open the system share menu with `quark-app-logs.txt`,
   or tap **Save to a file** to pick where to save it, or tap **Copy**.
5. Pick an email or messaging app (or attach the saved file / paste the text) to send it to support.

**Expected result:**

- Nothing is sent, saved or copied until step 4. **Close** leaves without doing any of them.
- **Send to support** hands a scrubbed copy (`quark-app-logs.txt`) to the device's own share menu so the user sends it
  with their own email or messaging app; nothing is uploaded to any server by Quark (#4927). Dismissing the share menu
  shows nothing; a share failure shows a plain "Couldn't send the app logs" message.
- After a save a snack bar reads **App logs saved**; canceling the save dialog shows nothing. After a copy it reads
  **App logs copied**.
- With nothing logged yet, the preview reads **There is nothing in the app logs yet.** and Send, Save and Copy are off.
- The text is the app's own log from this device, oldest entry first: a timestamped line for each app start, how
  long startup took, and each error the app did not handle, with its stack trace (#1822).
- The log is still there after the app crashes or is closed, and whether or not the Quark can be reached: it is kept
  on this device's own disk, never on the Quark.

**Notes:**

- The log is capped at 1 MiB: one file of 512 KiB plus the one rotated out before it, and `AppLog.readForSharing()`
  enforces the same 1 MiB cap before anything leaves the app.
- Before an entry is written, and again before it is sent, saved or copied, `redactLogText` replaces anything shaped
  like a credential (a token, a password, an `Authorization` header, or an API/auth/vault/private key) with
  `[redacted]`, quoted text with `"[text]"`, a folder path with `[path]`, a URL's path after `/api/v1/<area>` with
  `/[path]`, and a file name with a known extension with `[file]`. A secret with no label, quotes or extension cannot be
  recognized.
- Only `AppLog.readForSharing()` output is ever shared or saved, never the raw log file. Nothing is sent in the
  background, on a crash, or on a schedule.
- On Linux, where the system share menu takes only text, **Send to support** is hidden and the preview points to
  **Save to a file** and **Copy** for sending to `support@autobutler.org`.
- The web app keeps no log and shows no **View app logs** button; the browser console has what was printed.

---

### JN-ST-035: Turn on high contrast

**Preconditions:** Logged in. A theme color other than **Classic** is picked (JN-ST-031).

**Steps:**

1. Navigate to `/settings/appearance` and turn on **High contrast**, below **Theme**.
2. Pick another theme color.
3. Turn **High contrast** off.

**Expected result:**

- After step 1 the app switches to its high-contrast theme in light or dark mode, whichever **Theme** (JN-ST-006)
  selects: stronger colors and bolder outlines.
- High contrast follows the theme color: buttons, selection, links and switches take the picked color's hue,
  darkened or lightened until they stay at least 7:1 against every surface. The focus ring stays off the fill.
  Surfaces, text and outlines stay neutral. After step 2 the accent changes with the color and stays high
  contrast.
- With **Classic**, the shipped high-contrast colors show untouched.
- After step 3 the everyday theme returns, in the same theme color.

**Notes:**

- The setting belongs to this device, unlike the theme color (JN-ST-031), and survives an app restart.
- A platform that has its own contrast setting (an OS high-contrast mode) selects the same high-contrast theme, in
  the picked theme color, with the switch off.

---

### JN-ST-036: Re-trust a Quark whose certificate changed

**Preconditions:** The mobile or desktop app, with a Quark saved at a local address (`https://quark.local`, a LAN
IP) that it has connected to before.

**Steps:**

1. Reset or reinstall the Quark so it issues itself a new certificate, then open the app.
2. Navigate to `/settings/device`, or open the host list on the sign-in page.
3. Open the Quark's menu and choose **Forget certificate**.
4. Connect again.

**Expected result:**

- After step 1 the app refuses to connect to the Quark. Its row in the host list says its security certificate
  has changed, and an action that needed the Quark reports the same thing.
- **Forget certificate** shows only for a Quark that has a certificate pinned.
- After step 3 the notice is gone, and step 4 connects and pins the certificate the Quark presents now.

**Notes:**

- The app pins the SHA-256 of a saved Quark's self-signed certificate the first time it connects (#2721), per
  `host:port`. Renaming the saved entry keeps the pin; changing its address or removing it drops the pin.
- There is no "connect anyway": a changed certificate is also what a network impersonating the Quark looks like.
- Nothing is pinned in the browser, which owns TLS there, or for a remote-access or public address, whose
  certificate is verified the ordinary way.

---

### JN-ST-037: A new account starts with the admin's settings

**Preconditions:** An admin is signed in. They have picked **Dark** theme (JN-ST-006), a 60 s auto-refresh interval
(JN-ST-021), and turned the document editor's dark page on and auto-save off.

**Steps:**

1. The admin creates an account, or approves one that signed up.
2. Sign in to the new account on another device.

**Expected result:**

- After step 2 the new account starts on the admin's theme, theme color, auto-refresh interval, and document editor
  dark page and auto-save, whatever that device had before.
- From then on the account's settings are its own: changing one does not touch the admin's.

**Notes:**

- The copy is taken once, when the account is created or approved (#1914).
- An account that existed before the upgrade, or whose settings the Quark has never held, sends this device's
  values the first time it signs in, so the first device used after the upgrade sets them.

---

### JN-ST-038: The admin changing their theme does not change an existing account's

**Preconditions:** An admin and a member account both exist and have each signed in once (JN-ST-037).

**Steps:**

1. As the admin, switch **Theme** to **Light** and change the auto-refresh interval.
2. Sign in as the member, on any device.

**Expected result:**

- After step 2 the member keeps the theme and interval they had. Only an account created or approved after step 1
  starts with the admin's new values.

**Notes:**

- The Quark's default theme color (JN-ST-031) is the exception: a member who follows it sees the admin's change.

---

### JN-ST-039: Restart

**Preconditions:** Logged in as an admin (JN-AUTH-002). Either Quark runs on an appliance, where a restart reboots the
whole device, or something starts Quark again after it exits, where only Quark restarts: the
[NixOS service](../nixos-service.md), or a container with a restart policy and `QUARK_RESTART_SUPERVISED=1`
([container.md](../container.md#updating)).

**Steps:**

1. Navigate to `/settings/maintenance` and find **Restart** under **Keep it running**.
2. Tap **Restart**, then **Cancel** in the confirmation.
3. Tap **Restart** again and confirm **Restart**.
4. Wait.

**Expected result:**

- Step 2 restarts nothing. On an appliance the confirmation says the device will be off for a few minutes, and that a
  waiting update will finish installing. Elsewhere it says Quark will be away for a few seconds. It adds a line when
  uploads or other tasks are running.
- Step 3 shows "Restarting…" with a loader, and the button is disabled. The device reboots, or Quark exits about two
  seconds later and its supervisor starts it again.
- After step 4 the section says "The device is back." or "Quark is back." and the button is enabled again. When an
  update was waiting, it says whether the update was installed or undone.
- If the device is not back within 10 minutes, or Quark within 90 seconds, the section says so and what to check.
- A second restart while one is under way, and a restart while an update is being checked for or downloaded, are
  refused with the reason.
- When the device refuses to reboot, the section shows an error, and Quark keeps running.
- On a Quark nothing would start again (a container without `QUARK_RESTART_SUPERVISED`, `quark serve` by hand), the
  section does not appear at all.

**Notes:** Admin-only; other accounts don't see the section, and `/api/v1/admin/restart` answers them 403.

---

### JN-ST-040: Turn on phone backup

**Preconditions:** Running on iOS or Android and logged in (JN-AUTH-002).

**Steps:**

1. Navigate to `/settings/device` and find **Phone backup**.
2. Turn on **Back up this phone**, answer the phone's question about photo access, then answer **Also use mobile data
   when you're away?**
3. Read **Storage device** and tap it to choose another.
4. Change **Phone name** and press done.
5. Turn **Wi-Fi only** off, then on again.
6. On an iPhone, turn **Only while charging** on.

**Expected result:**

- The section appears on iOS and Android only; the web and desktop apps do not show it.
- Step 2 asks the phone for access to the whole photo library. Allowed, the switch turns on, the rows of steps 3
  to 5 appear, and a backup run starts (JN-PH-032). Refused, the switch stays off and the section says Quark isn't
  allowed to see the photos.
- The first time backup is turned on for an account on this phone, step 2 asks **Also use mobile data when you're
  away?** and says "Photos and videos can use a lot of data. You can change this later in Settings." Nothing is
  uploaded until it is answered. **Use mobile data** turns **Wi-Fi only** off. **Wi-Fi only**, or closing the
  question, keeps it on. It is not asked again after a restart or when backup is turned off and on, nor of an account
  whose backup was already on when this was added (#5565).
- With access to only some photos, the section says "Only the photos you allowed Quark to see will be backed up."
  and **Change which photos** opens the phone's own picker.
- The storage device is chosen the way an upload's is (JN-PH-006): the only enabled device, else the default
  storage device (JN-SD-011), else the **Upload to device** sheet. Dismissing that sheet leaves backup off. Step 3
  opens the sheet whatever the default is.
- For an account that is not an admin, the storage device is always built-in storage, which holds its home, the
  only place it may write (#5140). No sheet opens at step 2 or step 3, and step 3 moves a backup that was set to a
  drive back to built-in storage.
- While the account is in the household's shared library (JN-PH-090), **Add new photos from this phone to the shared
  library** sits under **Phone name**, off by default (JN-PH-092).
- **Phone name** starts as the phone's model and names the folder under `Phone backup`. A name loses `/` and `\`,
  and an empty one is put back as it was.
- **Wi-Fi only** is on unless step 2 was answered with **Use mobile data**. Turning it off starts a run if one was waiting for Wi-Fi.
- On an iPhone or an Android phone, **Only while charging** sits under **Wi-Fi only** and is off by default. Below
  it an iPhone says "iPhone decides when background backup runs, usually while charging on Wi-Fi. Opening Quark
  always backs up right away." and an Android phone says "With Quark closed, backup runs about every hour and soon
  after you take a photo, when Android allows. Opening Quark always backs up right away." Turned on, step 6 keeps
  background runs to when the phone is plugged in (JN-PH-036, JN-PH-037).
- On Android 13 and later, turning backup on also asks to allow notifications, which a long run with Quark closed
  uses to show its progress (JN-PH-037).
- **Backup status** opens the Phone backup screen (JN-PH-038).
- **Free up space on this phone** opens the dialog of JN-PH-040.
- If the storage devices cannot be listed, nothing changes and a message says so.

**Notes:**

- These settings are kept on the phone, separately for each Quark and each account on it, so signing in as someone
  else on the same phone starts with backup off.
- Turning backup off stops future runs. Nothing already on the Quark is removed.

---

### JN-ST-041: Download the offline map

**Preconditions:** Logged in as an admin (JN-AUTH-002). The Quark can reach the internet.

**Steps:**

1. Navigate to `/settings/maintenance` and find **Offline map** under **Keep it running**.
2. Pick a region from **Region** and tap **Download map**.
3. Leave the page and open Jobs (JN-JOB-001), then come back.
4. Once the download finishes, open the photo map.
5. Tap **Remove map**, then confirm **Remove**.

**Expected result:**

- Step 1 says "No map is downloaded yet, so Locations shows your photos on a blank background." and lists the
  catalog's regions by name with each one's size. The region is chosen by name, never from where photos were taken.
- Step 2 shows a progress bar and says the progress also shows in Jobs; the region list and buttons are disabled
  while it runs.
- In step 3 the download is a job in Jobs, named "Download the <region> map", and the card shows its progress again
  on return.
- When it finishes the card says "Installed: <region> (<size>)." and **Download map** reads **Up to date**. The
  photo map draws its tiles from the Quark, so no request leaves the household.
- When the catalog has a newer version of the installed region, the card says so and the button reads
  **Update map**. Updating keeps the old map until the new one is whole.
- A download that fails, is canceled, or does not match the catalog's size and checksum leaves the installed map as
  it was, and the card says it couldn't download the map.
- Step 5 removes the map and the card goes back to the step 1 wording.
- If the Quark cannot reach the catalog, the card says "Your Quark couldn't reach the map download site. Check its
  internet connection and try again."

**Notes:** Admin-only; other accounts don't see the card, and `/api/v1/photos/map-packs` and the install and remove
calls answer them 403. Anyone may read which map is installed (`GET /api/v1/photos/map-pack`).

---

### JN-ST-042: Choose the photo map for your account, and its default for everyone

**Preconditions:** Logged in (JN-AUTH-002). For the last two steps, as an admin.

**Steps:**

1. Navigate to `/settings/apps` and find **Photo map**.
2. Turn **Show photos on a map** off, then on.
3. Pick **Map from my own tile server**, type an address with `{z}`, `{x}` and `{y}` in it, and tap **Save**.
4. Sign in as the same account on another device and open **Photo map** there.
5. As an admin, under **For everyone on this Quark**, turn **Show photos on a map by default** off.
6. As an admin, turn **Offer maps from OpenStreetMap** off.

**Expected result:**

- After step 2's off, Photos has no **Locations** in its bar or library sidebar and the viewer's info panel has no map
  preview, at once and with no map tile fetched. On again brings them back.
- Step 3's **Save** stays off until the address starts with http or https and holds all three placeholders. The map
  draws from this Quark's own tiles until a server address is saved.
- Step 4 shows the choices from steps 2 and 3: they belong to the account, not the device.
- After step 5, an account that never turned the map on or off itself has no map; one that chose keeps its choice.
- After step 6, **Map from OpenStreetMap** is shown but cannot be picked, and an account that had picked it draws from
  this Quark's own tiles instead.

**Notes:**

- Both defaults are on until an admin changes them. Another device picks up a changed default the next time it
  signs in or reconnects.
- A member sees only their own choices; the defaults are not shown to them.

---

### JN-ST-043: Choose the app Quark opens on

**Preconditions:** Logged in (JN-AUTH-002), with more than one app enabled on the account (such as **Files** and **Chat**).

**Steps:**

1. Navigate to `/settings/apps` and find **Quark opens on** under **Navigation**.
2. Pick **Chat** from the dropdown.
3. Reload the app or sign in on another device.
4. Open a direct link (such as `/files` or a photo URL) while signed out, then sign in.
5. Return to `/settings/apps` and pick **Automatic**.

**Expected result:**

- Step 1 lists **Automatic** followed by only the apps the account can currently open.
- Picking **Chat** in step 2 saves without redirecting away from Settings.
- Step 3 opens directly on `/chat` instead of `/files`.
- In step 4, the direct link still opens where it points after sign-in.
- Step 5 clears the choice back to **Automatic**, opening the first enabled app in drawer order.

**Notes:**

- Admins can also pick an initial **Opens on** app when adding an account (JN-USR-006) or approving a request
  (JN-USR-008), and change it later alongside the account's apps.
- If an admin later turns off the chosen app on the account, sign-in falls back cleanly to **Automatic**, Settings
  shows the saved choice as unavailable while explaining what opens instead, and re-enabling that app restores the
  saved behavior automatically.

---

### JN-ST-044: Pin apps to the top of the menu

**Preconditions:** Logged in (JN-AUTH-002), with multiple apps enabled on the account.

**Steps:**

1. Navigate to `/settings/apps`, find **Pinned apps** under **Navigation**, and turn on a few switches.
2. Open the navigation drawer, open the **More apps** row at the bottom of the Apps section, then restart the app on the same device.
3. Right-click an app row in the drawer, or long-press one under **More apps**, and choose **Put first in the menu** or **Remove from the top**.
4. Back in **Pinned apps**, turn switches on or off and reorder the pinned apps (by dragging or with the move up/down buttons).
5. Sign out and sign back in on another device.
6. Remove every pin by turning off every switch in **Pinned apps**.

**Expected result:**

- With no pins, every enabled app appears in the top list and **More apps** is not shown.
- With one or more pins, the drawer shows the pinned apps in pin order and places all other enabled apps under **More apps**. The opening app comes first when it is not pinned; when it is, it sits where its pin puts it.
- No row in the drawer has a menu button.
- Apps the account cannot open never appear in the drawer or in **Pinned apps**, even if pinned before access was revoked.
- The open/closed state of **More apps** persists locally on the device across restarts, without syncing across devices.
- Pinned apps and their order belong to the account: they survive sign-out and appear on the account's other devices.

---

### JN-ST-045: Connect a device without typing the Quark's address

**Preconditions:** User is signed in as an admin and on Settings › Network (`/settings/network`).

**Steps:**

1. Find the **Connect a device** section at the top of the tab.
2. Scan the code with the camera of an iPhone or Android phone that has the Quark app, from a closed app, from the
   app in the background, and while the app shows another Quark.
3. Scan it with a phone that does not have the app, and tap **Get it here** under the code.
4. On a computer, copy the link instead and open it there.
5. Tap **Copy a note for your household** and send the note to someone in the house.

**Expected result:**

- The section shows **Your Quark is at** with the Quark's home address (its name under `.local`, such as
  `https://quark.local`), a QR code with "Scan with the Quark app on your phone. No app yet? **Get it here**" under
  it, the link for a computer written out, and the **Quark ID**, a short code in four groups of four such as
  `ABCD-EFGH-IJKL-MNOP` (#3217).
- The address, the link and the note each have a copy button; on a plain-HTTP web page, where the browser blocks the
  clipboard, the buttons are off and the text can still be selected.
- The code is a link in the app's own scheme, `quark://app/connect?h=<home host>&id=<Quark ID>` (with `s=http` and
  `p=<port>` only when the Quark serves plain HTTP or on another port), so the phone's camera offers to open it in the
  Quark app rather than a browser (#6091). A phone never hands a `.local` web address to an app, which is why the
  code is not the web link.
- Step 2 opens the Quark app on its pairing screen for that Quark every time, whether the app was closed, in the
  background or showing another Quark. The app checks the Quark ID before saving the Quark, as a pasted pairing link
  does (#4873), then goes on to terms and sign-in. A code whose host is not on the home network saves nothing and
  says the link cannot be used.
- In step 3 the camera finds nothing it can open. The section still shows the address and the link as text, and
  **Get it here** opens the page the Quark app is downloaded from.
- The written-out link is the home address followed by `/connect?id=` and the Quark ID. Opening it in a browser
  lands on the account's first app, after signing in when needed.
- Neither the code nor the link carries anything that signs anyone in: no password, session, key or one-time code,
  only the home address and the Quark ID.
- The ID is the same every time and on every device. It comes from a key the Quark makes once and keeps in its data
  directory, and the section says not to sign in on a device that shows a different ID for the Quark.
- The note reads "Our Quark is at … Its ID is …" with the same warning, and holds no link to scan.
- The remote access address is never shown, as in JN-ST-011.
- On a Quark too old to say how to connect, the section is not shown at all.

**Notes:**

- `GET /api/v1/identity` lets a client check the ID: it signs a random challenge the client sends with the Quark's
  key, needs no session, and shares the sign-in rate limit. The apps check it when they pair (#4873); the browser
  extension does not yet.
- On Android the app's intent filter names the `/connect` path beside `/add-quark` and `/invite`, because a release
  build ignores a scanned link that no filter covers (#6018). iOS registers the `quark` scheme for every path.

---

### JN-ST-046: Read the Privacy Policy and permission disclosures

**Preconditions:** None — `/privacy` is reachable before connecting a Quark, before accepting Terms, before signing in, and after signing in.

**Steps:**

1. On **Settings > About** (`/settings/about`), tap **Privacy Policy**, directly below **Terms of Service**.
2. Use the section chips (**Overview**, **Permissions**, **Security**, **External**) to jump between sections.
3. On **Terms & Conditions** (`/terms`), tap **Privacy Policy & Security Disclosures** below the plain-English summary.
4. On **Settings > This device > Phone backup** (iOS/Android), tap **How Quark uses photo permissions**.
5. On **Settings > Network**, under **Remote access**, tap **Remote access privacy & security**.

**Expected result:**

- Step 1 opens `/privacy` with a plain-language summary covering zero telemetry, local-only storage, OS permissions, household security, and optional external requests.
- Step 2 jumps directly to each section without leaving the page.
- **External** says that device updates are off by default, come from `quark.releases.autobutler.org` through an outside
  CDN, and what that network can see. It lists Google Drive import and casting to a TV as well. The page and
  `docs/privacy-policy.md` say the same things and carry the same **Last updated** date.
- Step 3 opens `/privacy` even before Terms are accepted or the user has signed in, and Back returns to `/terms`.
- Step 4 opens `/privacy?section=permissions` positioned at the **Permissions** disclosure section.
- Step 5 opens `/privacy?section=security` positioned at the **Household Security** disclosure section.

---

### JN-ST-047: Configure a custom subdomain for remote access

**Preconditions:** Logged in as an admin (JN-AUTH-002) with remote access turned on and connected on Settings ›
Network (`/settings/network`).

**Steps:**

1. Under **Remote access**, find the **Custom domain** card.
2. Type a bare root domain such as `mydomain.com` into **Subdomain**.
3. Replace it with a subdomain you own such as `home.mydomain.com` and tap **Save**.
4. Copy the `Name` and `Target` values from the CNAME record instructions and create the `CNAME` record at your DNS
   provider.
5. Tap **Check DNS** to verify propagation.
6. Tap **Clear** to remove the custom subdomain.

**Expected result:**

- Step 2 displays an inline validation message explaining that a subdomain is required (root domains cannot use CNAME)
  and keeps **Save** disabled.
- Step 3 normalizes and saves the subdomain, shows the exact `CNAME` record (`Type: CNAME`, `Name: home.mydomain.com`,
  `Target: <magic-dns-name>`) with copy buttons, and shows the **DNS not propagated yet** badge until DNS updates.
- Step 5 re-checks live DNS on demand; once propagated, the badge updates to **Verified**, or **Mismatch** if the CNAME
  points to a different target.
- Step 6 clears the saved subdomain and returns the card to **Not set**.
- The card notes that the custom subdomain is tailnet-only and does not expose the Quark to the public internet.

**Notes:**

- Admin-only; non-admin accounts do not see the card, and `/api/v1/settings/custom-domain` answers them 403.
- On an older Quark that does not serve `/api/v1/settings/custom-domain` (404), the card hides cleanly.
- Live verification runs on demand (`GET /api/v1/settings/custom-domain`) with a short timeout rather than caching past
  results, so later DNS changes are detected immediately.

---

### JN-ST-048: Import data from Google Takeout via the cloud import wizard

**Preconditions:** User is logged in (JN-AUTH-002) and has downloaded one or more Google Takeout `.zip` archives (`takeout-...-001.zip`, `takeout-...-002.zip`, and so on).

**Steps:**

1. Navigate to `/settings/apps` and tap **Import from cloud provider** (or open `/settings/account`, tap **Account and data**, and tap **Import from cloud provider**).
2. On Step 1 (**Choose provider**), select **Google Takeout** and tap **Next: Export instructions**.
3. On Step 2 (**Export instructions**), review the numbered steps, optionally tap **Open Google Takeout** to open `takeout.google.com`, read the multi-zip tip, and tap **Next: Choose files**.
4. On Step 3 (**Upload & import**), confirm or pick the destination storage drive (internal storage by default) and the dated destination folder (such as `Google Takeout 2026-12-17`).
5. Drag and drop the `.zip` archives into the drop zone or tap **Choose .zip files** to queue multiple parts, review the upfront disclosure describing sidecar date preservation, sidecar cleanup, deduplication, and album creation, and tap **Start import**.
6. Wait on Step 4 while the archives upload and the Google Takeout import job runs.
7. Once complete, tap **Open in Photos**, **Open in Files**, or **Import more**.

**Expected result:**

- Step 1 opens `/settings/import` with a back button and shows six selectable providers: Google Takeout, Apple iCloud, Amazon Photos, Microsoft OneDrive, Dropbox, and Other .zip archive.
- Step 3 lists each queued `.zip` with its human-readable size and a remove button, warns if any non-zip file is dropped or picked, and explains Google Takeout handling before starting.
- Step 4 streams large archives in chunks with file count and byte/percent progress, then dispatches the Quark's Google Takeout importer (`POST /api/v1/photos/takeout-imports`) and tracks the job's live progress.
- When finished, Step 4 shows the destination folder (`<folder>/Google Photos`) and offers **Open in Photos**, **Open in Files**, and **Import more**.
- An admin's folder is at the top of the chosen drive. An account that is not an admin is offered built-in storage alone, and its folder goes in its home, `users/<name>/<folder>`, the only place it may write (#5140); Step 4 shows that path and **Open in Files** opens it.

**Notes:**

- Even if the user picks **Other .zip archive** (or another provider), archives named `takeout-*.zip` or containing a `Takeout/` folder or JSON sidecars alongside photos are detected automatically and dispatched through the Google Takeout importer (#904).

---

### JN-ST-049: Import archives from Apple iCloud, Amazon Photos, OneDrive, Dropbox, or another zip

**Preconditions:** User is logged in (JN-AUTH-002) and has downloaded one or more `.zip` archives from Apple iCloud, Amazon Photos, Microsoft OneDrive, Dropbox, or another cloud service.

**Steps:**

1. Open `/settings/import` from Settings -> Apps or Settings -> Account -> Account and data.
2. Select the matching provider (for example **Apple iCloud** or **Microsoft OneDrive**) and tap **Next: Export instructions**.
3. Read the provider-specific export steps and tap **Next: Choose files**.
4. Choose the destination drive and dated folder, queue one or more `.zip` archives, review the provider handling disclosure, and tap **Start import**.
5. Wait for upload and sequential extraction to finish, then tap **Open in Files** or **Open in Photos**.

**Expected result:**

- Each `.zip` archive uploads into the chosen destination folder and extracts in order with per-archive progress. For an account that is not an admin, that folder is in its home on built-in storage, as in JN-ST-048.
- Apple iCloud archives preserve HEIC originals and paired Live Photos; OneDrive, Dropbox, Amazon Photos, and generic zips keep their folder hierarchy.
- If one archive fails to extract, already-extracted archives remain intact, the error is shown clearly, and tapping **Try again** retries only the archives that did not finish.

---

### JN-ST-050: Import a Google Drive library onto the Quark

**Preconditions:** Logged in (JN-AUTH-002), with Files access on the account.

**Steps:**

1. Open Settings › Apps and tap **Import from Google Drive** (or navigate to `/settings/google-drive-import`).
2. Review the one-time snapshot notice, conversion limits, and Google Photos Takeout note.
3. Choose a destination drive (internal drive by default, or an attached USB drive with available free space shown).
4. Authorize read-only Google Drive access (`drive.readonly`) via PKCE using either the operator relay (when configured)
   or a user-supplied Desktop OAuth client (opening the consent URL and pasting the loopback redirect URL or code),
   then start the import.
5. Watch the listing phase and live file/byte progress, optionally pause on disk full and tap **Resume import** after
   freeing space, or tap **Cancel import** to stop and revoke the Google credential.
6. When complete, tap **Open folder** or **Open Import report.txt**.

**Expected result:**

- Files land in a dated folder (`Google Drive YYYY-MM-DD`, numbered on same-day repeats) on the chosen drive with the
  Google Drive folder hierarchy preserved from parent IDs.
- Binary blobs download via `alt=media` with `Range` resume and MD5 verification; Google Docs, Sheets, Slides,
  Drawings, and Vids export via `files.download` as `.docx`, `.xlsx`, `.pptx`, `.svg`, and `.mp4`.
- Forms, Sites, Maps, Jamboard, Apps Script, `appDataFolder`, Shared with me, and Shared drives are excluded; shortcuts
  are never duplicated or followed outside My Drive; name collisions and unsafe names get short file-ID suffixes.
- `Import report.txt` summarizes counts, bytes, exports, skipped types, failed conversions, renames, and shortcuts.
- The import survives more than three restarts or power cuts via `.quark-gdrive-checkpoint.jsonl`, pauses cleanly if
  the drive fills while preserving the checkpoint and refresh token, and revokes at Google + deletes the token on
  completion or cancellation.
- Accounts enrolled in Google Advanced Protection (`policy_enforced`) receive an actionable error pointing to Google
  Takeout import (#904).

---

### JN-ST-051: Restart the device to finish an update

**Preconditions:** Logged in as an admin (JN-AUTH-002) on a Quark appliance with automatic updates available. An update
is downloaded: Settings › Maintenance › Updates (`/settings/maintenance/updates`) says **Update ready**.

**Steps:**

1. Tap **Restart**, then **Cancel** in the confirmation.
2. Tap **Restart** again and confirm **Restart**.
3. Leave the page open and wait a few minutes.

**Expected result:**

- Step 1 restarts nothing. The confirmation is the one in JN-ST-039: the device will be off for a few minutes, anything
  in progress will stop, and the waiting update will finish installing. It adds a line when uploads or other tasks are
  running.
- Step 2 shows "Restarting the device", and the page's other buttons are disabled.
- After step 3 the status is **Up to date** with the new version as the current one, or **Returned to previous version**
  when the new version did not start properly.
- With automatic updates on, the page also says when the device will restart by itself instead (JN-ST-059).
- If the update is still unfinished after 10 minutes, the page says the device hasn't finished restarting and to check
  that it's plugged in and turned on.
- **Restart** does not appear on this page when no update is ready. The one in **Keep it running** (JN-ST-039) is the
  same restart and is always there.

**Notes:** Admin-only; `/api/v1/admin/restart` answers other accounts 403. How updates are staged and undone is
in [nixos-ota.md](../architecture/nixos-ota.md).

---

### JN-ST-052: Review, extend, or remove share links

**Preconditions:** Logged in (JN-AUTH-002), with at least one expiring public share link created from Files (JN-FB-065).

**Steps:**

1. Open Settings › Account and scroll to **Share links**.
2. Inspect each link's item name, location, expiry status (for example "Expires in 6 days", "Never expires", or "Expired"), password indicator, and open count.
3. Tap **Copy** on an active link.
4. Open **Extend** (or **Renew** on an expired link) and pick **7 days**, **30 days**, or **Never expire**.
5. Tap **Remove** on a link and confirm **Remove**.

**Expected result:**

- Each account sees the share links it created; an admin sees all share links on the Quark with who created each one.
- Extending or removing a link updates the list immediately and syncs to any other open session via `share_links_changed`.
- Removing a link stops it from working at once.

---

### JN-ST-053: Check how fast this device reaches the Quark

**Preconditions:** Logged in (JN-AUTH-002), on Settings › This device (`/settings/device`), with a Quark saved. Works at
home and away, on every platform; a member can run it.

**Steps:**

1. Under **This device**, open **Connection speed**.
2. Pick the network the device is on right now: **Home Wi-Fi**, **Other Wi-Fi**, **Mobile data** or **Phone hotspot**.
3. Tap **Check this connection** and wait up to half a minute.
4. Move to another network, pick it, and check again.
5. Tap **Copy results**.

**Expected result:**

- Before the first check the section says a check takes up to half a minute and uses about 10 MB of data. Until the
  person picks, the choice is **Home Wi-Fi** on the home network and **Other Wi-Fi** away from it.
- While it runs, the button reads **Checking…**, the choices are locked, and one line says what it is doing: seeing how
  quickly the Quark answers, finding the route, timing a download.
- The result is in plain words, under the network's name and the time: how the device reached the Quark (**On your home
  network**, **Straight to your Quark**, **Through a helper server**, or **Through remote access** where the device
  cannot tell), how quickly the Quark answers with the milliseconds, and the speed in Mbps with what it is good for
  (photos, music, video). A connection through a helper server, a slow answer or a slow speed shows a warning mark, and
  the helper-server case says the device couldn't reach the Quark directly on this network and that this is normal on
  some mobile and public networks.
- Each network keeps its last result, on this device and per Quark, so the four can be compared side by side and are
  still there after a restart. Checking a network again replaces its result.
- **Copy results** copies a report for support with one line per network: the path before and after the download
  (`relay (nyc) -> direct (internet)`), the round-trip times, the download size, time and speed, and the device's
  network check. An admin's report also carries the Quark's network check. It holds no keys, names or addresses.
- A check that fails says it couldn't check the connection, and keeps the earlier results.

**Notes:** The download is `GET /api/v1/settings/remote-access/measure`, random bytes the app counts and throws away,
stopped after 20 seconds on a slow connection. The route and the round trips inside remote access come from the device's
own node, so a browser reports the speed and the answer time only. This is the in-app form
of the measurement in [remote-access-path.md](../remote-access-path.md) (#4469).

---

### JN-ST-054: Turn the network drive on and give a device its own password

**Preconditions:** Logged in (JN-AUTH-002) to an account granted the Files app, on Settings › Apps. An admin for the
switch; any member for the device passwords.

**Steps:**

1. As an admin, scroll to **Network drive** under **Files** (`network_drive_switch_card`) and turn on **Let people connect a network
   drive** (`network_drive_switch`).
2. Under **Device passwords** (`network_drive_card`), tap **Add device password** (`network_drive_add`).
3. Enter a device name (for example `Work laptop`), choose **Can view and change files** or **View only**
   (`network_drive_access_<scope>`), enter the account's current Quark password, and tap **Create password**
   (`network_drive_create_submit`).
4. Copy the server address, username and device password from the one-time dialog, and tap **Done**.
5. Under **Connect a computer or phone** (`webdav_mount_guide_card`), pick the network the device is on
   (`webdav_server_<index>`) and the kind of device, and follow the steps (JN-FB-066).
6. Tap the **Remove** button (`network_drive_remove_<id>`) beside `Work laptop` and confirm.

**Expected result:**

- **Network drive** shows only for an account holding the Files app grant. A member sees **Turned on** or **Turned off**
  with a line saying an admin can change it, and no switch.
- While the drive is off, the section is the one card: no device passwords and no guide. Turning it off leaves every
  device password in place, so turning it back on reconnects the same devices.
- The device password is shown once, with a copy button. Closing the dialog lists the device with **Can view and change
  files** or **View only**, its 4-character prefix, when it was added and when it was last used.
- A wrong current Quark password shows an inline error and creates nothing.
- The guide's addresses are the Quark's own: one choice per way of reaching it (home Wi-Fi, its IP address at home,
  remote access when connected), with the address for all folders, the personal folder, and each attached USB drive.
- Confirming **Remove** cuts that device off at once and leaves the others working.
- Nothing a person reads says WebDAV, Basic auth or a vendor's name, apart from the menu item an Android file app
  itself calls **WebDAV server**.

**Notes:** `GET /api/v1/webdav/info`, `PUT /api/v1/settings/network-drive` (admin only) and
`/api/v1/auth/device-passwords` with the scopes `dav:read-write` and `dav:read` (#5438). Backed by
`NetworkDriveService`, `NetworkDriveController`, `NetworkDriveSection`, `OpdsSetupSection` with
`DeviceAppSetupConfig.networkDrive`, `WebdavMountGuideCard`, and the `quark_widgets` components
`NetworkDriveSwitchCard`, `OpdsSetupSectionCard`, `OpdsSetupCreateDialog` and `OpdsSetupRevealDialog` (#5442). A USB
drive is named by its serial.

### JN-ST-055: Back up folders from a computer

**Preconditions:** Logged in (JN-AUTH-002) in the Linux, macOS or Windows app, on Settings › This device. A folder with a
few files in it, such as Documents.

**Steps:**

1. Under **Files on this computer**, find **Back up folders from this computer** and turn on **Back up my folders**
   (`computer_backup_enabled`). An admin whose Quark has several drives and no default one picks a drive.
2. Tap **Add Documents** (`computer_backup_shortcut_documents`), or **Add folder** (`computer_backup_add`), and choose
   the folder.
3. Tap **Back up now** (`computer_backup_now`).
4. Read how many files there are, how big they are and how much room the Quark has, and tap **Start copying**
   (`computer_backup_accept`).
5. When it is done, open `Computer backup/<computer name>/Documents` in Files.
6. Change one file, rename another, save a new one, and leave the app open for a minute or two.
7. Tap **Back up now** while the computer is on a phone's hotspot or another network marked as metered.
8. Tap **Name of this computer** (`computer_backup_name`) and give it another name.
9. Tap **Remove** beside the folder (`computer_backup_remove_<path>`) and confirm.

**Expected result:**

- Backup is off on a new install, and the section is not shown in a browser or on a phone. No folder is read before one
  is added.
- The first copy from a folder starts only after **Start copying**. **Not now** copies nothing.
- The files are on the Quark in the same folders as on the computer, with their own modified dates. Two are sent at a
  time, and **Stop** (`computer_backup_stop`) ends the run. The next run carries on, also inside a large file.
- While the app is open, new and changed files are sent by themselves once they have been left alone for 30 seconds,
  and one file at most every 10 minutes. Every folder is also read when the app starts, after the computer wakes, and
  every 6 hours, or every 15 minutes when the system allows no more watched folders. A run with no changes sends
  nothing.
- The changed file has taken the place of the old copy, which is in its version history (JN-FB-055). The renamed file
  is moved on the Quark, not sent again. A file somebody changed on the Quark is left alone, and the computer's own
  copy lands beside it under a numbered name and is the one updated from then on.
- A file deleted on the Quark is not sent again until it changes on the computer, or the person asks (JN-ST-056).
- A file the account already has somewhere else on the same drive is not sent. If that one goes away, it is.
- On a USB drive, and for files over 256 MiB, a changed file is a second, numbered copy. A file over 256 MiB is sent at
  most once a day. After three copies the file is listed as **Changes too often to back up** until a copy is deleted or
  **Retry** (`computer_backup_skipped_retry`) is tapped.
- Nothing runs by itself on a metered network, on a battery below 20%, in the power-saving mode, or while the Quark is
  out of reach. The section says what it waits for and carries on by itself afterwards. **Back up now** on a metered
  network asks first, and goes ahead on a low battery.
- **Stop** also keeps it from starting by itself until **Back up now** is tapped or the app is started again.
- Hidden files, unfinished downloads and temporary files are left out. Links, empty files and folders that apps can make
  again are counted on the status card. Files over 4 GiB and files that could not be read are listed with the reason under **Show files
  that were not copied** (`computer_backup_show_skipped`).
- On Windows, files that are only in OneDrive are not downloaded and not copied. The status card counts them as **only in
  the cloud, not on the computer**. A file another app has locked is listed as one that could not be opened and is tried
  again on the next run. Files with a path over 260 characters are copied like any other, and a file whose name changed
  only by case is moved on the Quark.
- The whole home folder, a system or hidden folder, a folder that overlaps one already added, a Quark's own data and a
  network drive are refused, each with a sentence saying why.
- A folder that is missing or can't be opened says so on its row, and the other folders are still backed up.
- On a Mac the added folders are still backed up after Quark is started again. One that macOS no longer lets Quark open
  offers **Choose this folder again** (`computer_backup_choose_again_<path>`). Choosing the same folder carries on with
  it, and choosing another one says that it is a different folder.
- On a Mac, files that are only in iCloud are not downloaded and not copied. The status card counts them.
- The run stops when the Quark's drive has less than 10 GiB or a tenth of its space free, whichever is less. It asks
  first when the Quark already has a backup under this computer's name, and when this computer's whole backup is gone.
- Renaming the computer renames its folder on the Quark and sends nothing again. A name another backup has is refused.
- Removing a folder, or turning backup off, deletes nothing on the Quark or on the computer, and the confirmation says
  so.
- Nothing is copied while the app is closed, unless the person chose that (JN-ST-057). Where that is not offered, as on
  Windows, the section says that closing Quark pauses backup (`computer_backup_only_open`), and what changed in the
  meantime is copied after Quark is opened again.
- `Computer backup` is added once to **Folders in Photos** (JN-PH-041), so these files stay out of Photos unless the
  person removes the entry.

**Notes:** Backed by `ComputerBackupController`, `ComputerBackupFiles`, `ComputerBackupLedger`, `VerifiedUploader`,
`ComputerBackupSection`, and the `quark_widgets` components `ComputerBackupPanel` and `ComputerBackupSkippedDialog`
(#5574). `ComputerBackupScheduler`, `ComputerFolderWatcher` and `ComputerConditions` run it by itself while the app is
open (#5575). On a Mac, `MacComputerBackupFiles` and `ComputerFolderAccess` keep access to the folders, and
`ComputerBackupChannel.swift` answers for macOS (#5683). `WindowsFiles` and `WindowsComputerConditions` are the Windows
half (#5684). The record of what was sent is on the computer, one file per Quark and account. At most 100,000 files are
backed up from one computer.

### JN-ST-056: See whether a computer's folders are backed up

**Preconditions:** A computer backs up at least one folder (JN-ST-055). A second device, such as a phone, is logged in to
the same account.

**Steps:**

1. On the computer, open Settings › This device and read the status card (`backup_status_card_this_computer`) under
   **Back up folders from this computer**.
2. Make a file unreadable, or fill it with something the Quark refuses, and tap **Back up now**. Tap **Retry all**
   (`backup_status_retry_this_computer`) after putting it right.
3. Delete a backed-up file on the Quark in Files, then tap **Back up now** on the computer.
4. Tap **Show files deleted on your Quark** (`computer_backup_show_deleted`) and **Back up again**
   (`computer_backup_skipped_retry_<path>`) beside the file.
5. Unplug a drive that holds one of the folders and tap **Back up now**.
6. On the second device, open Settings › This device and find **Computers that back up folders**.
7. Tap **Remove from this list** (`backup_status_forget_<id>`) and confirm (`computer_backup_forget_confirm`).

**Expected result:**

- The card says in one sentence what matters most, such as **All 1,200 files in these folders are safe**, **3 not yet on
  your Quark**, **2 couldn't be backed up** or **Waiting for the storage device to be plugged in**, and when the last
  backup finished.
- It never says everything is safe while a folder is missing, can't be opened or was not looked into yet. A missing
  folder reads **1 folder couldn't be checked**.
- Before the folders were read after a start, and while the Quark is out of reach, it says how many files **were safe as
  of** the last backup.
- After 7 days without a finished backup it says **This computer hasn't backed up in 9 days**.
- What was skipped is counted by reason. With files that are too large, unreadable or changing too often, or deleted on
  the Quark, the card says how many files are safe and how many are not copied or were deleted, never **All**.
- The deleted file is listed under **Deleted on your Quark** and is not sent again by itself. **Back up again** sends it
  as a new file. A file that was moved or edited on the Quark is not listed.
- The second device shows each of the account's own computers by name, how it was doing, and when it was last heard from,
  with the date. One that has not reported for a day reads **Den hasn't checked in for 3 days**. Other accounts' computers
  are never shown, and neither are the names of files or folders. An account with no computers sees nothing.
- On a computer that backs up folders itself, the list is called **Your other computers** and leaves that computer out.
- Removing a computer takes it off the list and keeps its files. It comes back when it backs up again.

**Notes:** `ComputerBackupController` counts, looks for deleted files with every full look through the folders at most
every 6 hours and on each **Back up now**, and sends the counts to `PUT /api/v1/computer-backups/{id}` after a run, at
most once an hour while they stay the same (#5579). `computerBackupVerdict` words them for both places. The other
devices read `GET /api/v1/computer-backups` through `ComputerBackupStatusController` and `ComputerBackupStatusSection`.
The id is the one phone backup uses for the install.

### JN-ST-057: Keep backing up with the window closed

**Preconditions:** The Linux app backs up at least one folder (JN-ST-055), on a desktop other than the quark-de session, or
the macOS app does, on macOS 13 or later.

**Steps:**

1. In Settings › This device, under **Back up folders from this computer**, turn on **Keep backing up when Quark is
   closed** (`computer_backup_keep_running`).
2. Close the window and read the notice.
3. Save a file into the folder, wait a minute, and look for it from another device.
4. Open Quark again from the applications menu.
5. Close the window and choose **Quit Quark** on the notice, or open Quark and tap **Quit Quark**
   (`computer_backup_quit`) in Settings.
6. Log out of the computer and in again.
7. Turn **Keep backing up when Quark is closed**, or **Back up my folders**, off.

**Expected result:**

- It is off until chosen. While it is off, closing the window quits Quark.
- Closing the window hides it, and a notice reads **Quark is still backing up**, with **Open Quark** and **Quit Quark**.
- The file reaches the Quark with the window closed.
- Opening Quark again shows the window of the one that is running, and the notice goes away. There are never two.
- **Quit Quark** ends it. It starts again at the next login, or when the person opens it.
- After logging in to the computer Quark runs without a window, and the notice is in the list of notices without
  showing up on the screen.
- With either setting off, or after logging out of the Quark, it no longer starts at login. When its window is closed at
  that moment it quits.
- An AppImage that was moved or updated starts at login again once Quark has been opened from its new place. Opening a
  new version while the old one runs without a window makes the old one exit.
- In the quark-de session the switch is not shown and closing the window behaves as before.
- On a Mac there is no notice. The Dock icon stays, a click on it shows the window, and **Quit** there or in the menu ends
  Quark. macOS lists Quark under its login items, and one turned off there stays off. On macOS 12 the switch is not shown.

**Notes:** Backed by `ComputerBackgroundController`, `ComputerBackground` and the Linux runner's `my_application.cc`
(#5578). The start-at-login entry is `org.autobutler.quark.desktop` in `$XDG_CONFIG_HOME/autostart`, or
`~/.config/autostart`. On a Mac it is an `SMAppService` login item (#5683).

### JN-ST-058: Switch the connection service

**Preconditions:** An admin is on the home Wi-Fi. For another service, they have its address or its QR code. For their own
network, the phone is already signed in to it.

**Steps:**

1. Open Settings › Network and find **Connection service** under **Remote access**.
2. Tap **Switch connection service** (`connection_service_switch`) and paste the address, with a key if the service gave
   one. Or scan the service's QR code with the phone's camera, which opens the same dialog filled in.
3. Confirm.
4. Open Quark on another phone at home, then leave the house with it.
5. Go back and tap **Use my own Tailscale network** (`connection_service_own_network`), and confirm.
6. If **Sign in** (`connection_service_sign_in`) appears, tap it and sign the Quark in to the network.
7. Tap **Use Autobutler's service** (`connection_service_standard`) and confirm.

**Expected result:**

- The section names the service in use. A member does not see it, and neither does an admin of a Quark too old to say.
- Scanning a code changes nothing until the admin confirms. An address that isn't `https` can't be sent.
- When the switch fails, the dialog stays open and says why, and the section shows where the Quark is now.
- Another phone moves over by itself the next time it opens Quark at home. If it can't join, it keeps its old
  connection.
- On the household's own network the app connects straight to the Quark, on macOS and Windows too, and only if the Quark
  shows the certificate this device saved at home. A device that never saved one does not connect that way.
- Away from home, a phone that still reaches the Quark and learns of a new service shows **Update remote access now**
  (`remote_access_update_now`). If the update fails the phone keeps the connection it has.
- Away from home, after three checks in a row in which neither the Quark nor the service answered, a banner says to open
  Quark on the home Wi-Fi to fix it.

**Notes:** Backed by `ConnectionServiceCard`, `RemoteAccessController`, `ConnectionController` and
`PUT /api/v1/settings/remote-access/config` (#5656, #5660). The Quark is on one service at a time, so a phone that is away
when its Quark leaves the old service usually has to come home. The QR code holds
`quark://app/settings/network?connect=<address>`.

### JN-ST-059: Have Quark update itself at a chosen hour

**Preconditions:** Logged in as an admin (JN-AUTH-002) on a Quark appliance with automatic updates available, at
Settings › Maintenance › Updates (`/settings/maintenance/updates`).

**Steps:**

1. Turn on **Automatic updates** (`updates_auto_switch`).
2. Choose an hour in **Quiet time** (`updates_quiet_hour_picker`).
3. Come back after that hour, once a newer version is out.

**Expected result:**

- The switch says that Quark restarts the device around that hour to finish an update and is away for a few minutes.
- The hour is in the admin's own time zone and stays there when the clocks change. The desktop apps send a fixed offset
  instead of a zone, so an hour chosen there is an hour off after a clock change.
- At that hour the device downloads the new version, restarts, and comes back on it. Nobody has to touch it. The page
  then says **Up to date**, or **Returned to previous version** when the new version did not start properly. A version
  that was undone is not tried again.
- While an update waits, the page says when the device will restart.
- Uploads, backups and other jobs are not cut off. If they are still running half an hour later, the update waits for
  the same hour the next day.
- The device restarts by itself at most once a day, and never with automatic updates off. **Check for updates** downloads
  an update and leaves the restart to the admin (JN-ST-051) or to the next chosen hour.
- A schedule saved before Quark kept a time zone still runs in UTC. The page names the hour as UTC and offers
  **Use my time zone** (`updates_use_local_time`). Nothing changes until an admin taps it, turns automatic updates on
  again, or picks an hour.

**Notes:** Admin-only. Backed by `UpdatesController`, `AutoUpdater` and `PUT /api/v1/updates/settings` (#3113, #5931).
See [nixos-ota.md](../architecture/nixos-ota.md).
