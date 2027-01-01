# Vault Journeys

Covers the Vault (`/vault`) — password manager setup, entry management, folders, import/export, face or fingerprint
unlock, and mobile password autofill.

Every account has a vault of its own (#3456), and every journey here works the same for a member and an admin. The
vault is encrypted and decrypted in the app with a key that opens with the account's login password, so there is no
second password, and the Quark stores only ciphertext. Nobody else can open an account's vault, an admin included,
and there is no admin recovery: losing both the password and the recovery phrase loses the vault.

---

### JN-VT-000: A member has their own vault

**Preconditions:** Two accounts, an admin and a member who is not an admin. Each has set up a vault (JN-VT-001) and
saved an entry in it (JN-VT-006).

**Steps:**

1. Signed in as the member, open the navigation drawer and tap **Vault**.
2. Unlock the vault with the member's password (JN-VT-003).
3. Sign out, sign in as the admin, and open `/vault`.

**Expected result:**

- The drawer has a **Vault** row for the member, and `/vault` opens for them.
- The member sees only their own entries, and the admin only theirs. Neither vault shows the other's.

**Notes:**

- The vault page asks the Quark for the signed-in account's own vault only. Another account's item id reads as not
  found, for an admin too.
- A change saved in one session reaches the same account's other open sessions, which read the vault again. No
  other account hears of it.

---

### JN-VT-001: Set up the vault for the first time

**Preconditions:** The signed-in account has no vault yet.

**Steps:**

1. Navigate to `/vault`.
2. The app shows **Set up your vault** (not the unlock form or the entry list).
3. Enter your Quark password (the password you sign in to Quark with) in **Quark password**.
4. Optionally, enter the account's recovery phrase in **Recovery phrase (optional)**.
5. Tap **Set up vault**.

**Expected result:**

- The vault opens on the empty entry list (**No logins yet**, with an example login).
- A password that is not the account's login password shows "That isn't your Quark password. The vault opens with
  the password you sign in to Quark with." and sets nothing up.

**Notes:**

- The app makes a random vault key and stores it on the Quark wrapped under a key the password derives. The
  password itself is never sent. The same derivation gives the password's auth key, which the Quark checks before
  it stores anything, so the vault is always wrapped under the login password and a later password change
  (JN-VT-020) keeps it.
- With the recovery phrase filled in, the Quark confirms its recovery key against the account's stored recovery
  key before writing anything: a mistyped phrase shows "That isn't your account's recovery phrase. Nothing was
  changed." and leaves no vault behind. When valid, the key is stored wrapped under a key the phrase derives, so a
  recovery with that phrase keeps the vault (JN-VT-020).
- A vault set up without the phrase has no phrase wrap. When unlocked, the app prompts **Add recovery phrase**
  to confirm your Quark password and recovery phrase and add that wrap before a recovery leaves it behind. If you lock
  or recover before adding it, the locked vault form warns that recovery will not carry it over and offers **Start
  over**.

---

### JN-VT-002: Vault requires device — no device connected (retired)

Retired by #3456: the vault lives in the main database, not on a storage device, so it never waits for a drive.

---

### JN-VT-003: Unlock the vault

**Preconditions:** The account has a vault (JN-VT-001), and it is locked.

**Steps:**

1. Navigate to `/vault`.
2. The app shows **Your vault is locked**.
3. Enter your Quark password (the password you sign in to Quark with) in **Quark password**.
4. Tap **Unlock**.

**Expected result:**

- The vault unlocks and the entry list is displayed.
- Folders and entries are visible.

**Notes:**

- The vault stays unlocked across pages until it is locked (JN-VT-005), sits untouched for 15 minutes, or the
  account signs out.

---

### JN-VT-004: Unlock with wrong password

**Preconditions:** The account has a vault, and it is locked.

**Steps:**

1. Navigate to `/vault`.
2. Enter a password other than the login password.
3. Tap **Unlock**.

**Expected result:**

- "That Quark password doesn't unlock your vault." appears under the field.
- The vault stays locked.

**Notes:**

- The password is checked in the app, against the wrapped key, so a wrong one sends nothing to the Quark.

---

### JN-VT-005: Lock the vault

**Preconditions:** The vault is unlocked.

**Steps:**

1. Navigate to `/vault`.
2. Tap **Lock vault** in the top bar.

**Expected result:**

- The vault goes back to **Your vault is locked**.
- The entry list is no longer visible.

**Notes:**

- Locking forgets the key and every decrypted entry on this device. Fifteen minutes without use does the same.

---

### JN-VT-006: Add a new vault entry

**Preconditions:** The vault is unlocked.

**Steps:**

1. Navigate to `/vault`.
2. Tap **New entry** in the top bar.
3. Fill in: **Name for this login**, **Website**, **Username or email for this login**, **Password for this login**,
   **Two-factor secret**, and **Notes** (at minimum **Name for this login**).
4. Tap **Save**.

**Expected result:**

- The new entry appears in the entry list.
- Entry details match what was entered.

---

### JN-VT-007: View an existing vault entry

**Preconditions:** The vault is unlocked and has at least one entry (JN-VT-006).

**Steps:**

1. Tap an entry in the list.

**Expected result:**

- The entry's details open, showing its fields.
- The password is masked until revealed.
- **Username or email**, **Password** and **Website** each have a copy button, which copies the value to the
  clipboard.

---

### JN-VT-008: Edit a vault entry

**Preconditions:** The vault is unlocked and has at least one entry.

**Steps:**

1. Open an entry's details (JN-VT-007).
2. Tap **Edit entry**.
3. Modify one or more fields.
4. Tap **Save**.

**Expected result:**

- Updated values are reflected in the entry list and the details.

---

### JN-VT-009: Delete a vault entry

**Preconditions:** The vault is unlocked and has at least one entry.

**Steps:**

1. Open an entry's details (JN-VT-007).
2. Tap **Delete entry**.
3. Confirm the deletion prompt.

**Expected result:**

- The entry is removed from the list.
- It cannot be recovered from the UI.

---

### JN-VT-010: Generate a password for a new entry

**Preconditions:** The vault is unlocked. The new entry form is open.

**Steps:**

1. Tap **Generate password** on the password field.

**Expected result:**

- A strong random password is inserted into the password field.
- Tapping again replaces it with another.

---

### JN-VT-011: Create a vault folder

**Preconditions:** The vault is unlocked.

**Steps:**

1. Navigate to `/vault`.
2. Tap **New folder** in the top bar.
3. Enter a folder name.
4. Tap **Create**.

**Expected result:**

- The dialog closes and the new folder appears as a chip above the entry list.
- The folder is empty.
- **Create** stays disabled while the name is blank.

**Notes:**

- The folder is saved as an encrypted item, like an entry. Its name never reaches the Quark in the clear.
- If the save fails, the dialog stays open with the name and says why.
- An import also makes the folders its file names (JN-VT-017).

---

### JN-VT-012: Assign an entry to a folder

**Preconditions:** The vault has a folder (JN-VT-011). At least one entry exists.

**Steps:**

1. Open the entry form (new or edit).
2. Select the target folder in the **Folder** field.
3. Tap **Save**.

**Expected result:**

- The entry appears under the selected folder when filtered (JN-VT-013).
- It is still listed when no folder is chosen.

**Notes:**

- With no folders the form has no **Folder** field.

---

### JN-VT-013: Filter entries by folder

**Preconditions:** The vault is unlocked. Entries exist in at least one folder.

**Steps:**

1. Navigate to `/vault`.
2. Tap a folder chip above the list.

**Expected result:**

- Only entries in the selected folder are shown.
- Entries in other folders are hidden.
- The **All** chip shows every entry again.

---

### JN-VT-014: Search vault entries

**Preconditions:** The vault is unlocked and has multiple entries.

**Steps:**

1. Type a search query into the search field.

**Expected result:**

- The list is filtered to entries whose name, URL host or username holds the query, ignoring case.
- Clearing the query restores the full list.

**Notes:**

- Search runs in the app over the decrypted entries. Nothing is sent to the Quark.

---

### JN-VT-015: Export vault entries as JSON

**Preconditions:** The vault is unlocked and has at least one entry.

**Steps:**

1. Tap **Export** in the top bar.
2. Select **Export as JSON**.

**Expected result:**

- `quark_vault.json` is downloaded or saved to the client device, and a snack bar says so.
- The file holds every entry and folder in plaintext, and an import reads it back (JN-VT-017).

**Notes:**

- The export is written in the app from the unlocked vault and is not encrypted. Keep the file somewhere safe.

---

### JN-VT-016: Export vault entries as CSV

**Preconditions:** The vault is unlocked and has at least one entry.

**Steps:**

1. Tap **Export** in the top bar.
2. Select **Export as CSV**.

**Expected result:**

- `quark_vault.csv` is downloaded or saved to the client device.
- The file holds one row per entry under a `name,url,username,password,notes,totp_secret,folder` header, in
  plaintext.

---

### JN-VT-017: Import vault entries

**Preconditions:** The vault is unlocked. An export file is available: a Quark JSON export, a Bitwarden CSV, a Proton
Pass CSV (Settings › Export › CSV), a Google Password Manager CSV (`chrome://password-manager/settings` › Export
passwords), or another manager's CSV.

**Steps:**

1. Tap **Import** in the top bar.
2. Choose the import file.

**Expected result:**

- Imported entries appear in the vault list.
- Entries that already exist (same name and site) are skipped, not duplicated or overwritten.
- Folders the file names are made as they are needed.
- From Proton Pass, a login saved with only an email keeps the email as its username, and its one-time-code secret
  and Proton vault (as a folder) come along. Notes, aliases and cards are left out and counted in the summary, not
  reported as errors.
- The snack bar reads, for example, "Imported 2 entries, 1 skipped (duplicates), 3 non-login items left out".

**Notes:**

- The format is recognized from the file: JSON by its first character, Bitwarden and Proton Pass by their CSV
  headers, and any other CSV by its column names.
- The file is read and encrypted in the app. The Quark receives each entry as ciphertext.

---

### JN-VT-018: Change vault password (retired)

Retired by #3456: the vault has no password of its own. It opens with the login password, and changing that keeps
the vault (JN-VT-020).

---

### JN-VT-019: Restore the vault from a backup drive

**Preconditions:** A snapshot backup (JN-SD-008) on an attached drive holds the database dump
(`postgres_backup.dump`), and the drive has the `snapshot-backup` role. No account on this Quark has a vault item, no
account whose vault is in the backup has a vault key here, and every account whose vault is in the backup has an
account here of the same username, letter for letter. The caller is an admin.

**Steps:**

1. The admin opens Storage and taps **Restore vaults** on the backup drive.
2. The dialog says each vault goes to the account with exactly the same username (`Carol` is not `carol`), that every
   vault in the backup must have its account here first or nothing is restored, and that after a move to new hardware
   each person unlocks their vault with the Quark password they had when the backup was taken. It names the backup it
   reads, "From the backup of Nov 2, 09.00.", the newest on the drive; on a drive with more than one, the admin can
   pick another from the **Backup** menu.
3. The admin enters their login password and confirms.
4. The snack bar reports how many vaults and entries were restored and from which backup, and names anyone who must
   unlock with the Quark password they had when the backup was taken.
5. Each of those accounts opens `/vault`, enters **Quark password from the backup** and **Current Quark password**.
   The vault then opens with the current Quark password. The prompt says to use only a password they chose themselves,
   and to use **Start over** rather than type one someone else gave them.

**Expected:** Every backed-up vault comes back under its account, its items as they were. The answer counts the
accounts and items and names, in `backupPasswordAccounts`, every account whose vault opens with its backup-time
password rather than the one it signs in with now, which is every account after a move to new hardware. The app wraps
that vault again under the sign-in password when the account unlocks it. A vault already holding items is a 409 and
nothing changes. An account that already has a vault key, even an empty vault, is a 409 naming it, and nothing
changes: the account deletes its empty vault first. A backed-up vault with no account of its username is a 409 naming
the usernames, and nothing changes. A drive without the `snapshot-backup` role, a backup this Quark did not write
(another Quark's, one changed since, or one with no `.mac` file beside it), or backed-up items whose vault key is not
in the backup is a 400 naming the account when one is at fault,
and nothing changes. A drive that is gone, or whose chosen backup holds no vault backup, is a 404; a drive that holds
no backup yet says so and to back up onto it first. Backups taken before the restic repository, in folders on the
drive, are not read. A wrong password is a 403.
Every restored account's open sessions get `vault_changed`, and the restore is written to the server log.

The old `POST /api/v1/vault/import-backup` is gone (#3460), and a `vault_backup.db` from an older snapshot cannot be
restored.

---

### JN-VT-020: Changing the login password keeps the vault

**Preconditions:** The account has a vault with at least one entry.

**Steps:**

1. Navigate to `/settings/account` and tap **Change password**.
2. Enter the current password and a new one, and confirm.
3. Navigate to `/vault`, lock the vault if it is unlocked (JN-VT-005), and unlock it with the new password.
4. Lock it again and try the old password.

**Expected result:**

- Step 3 unlocks the vault, and every entry is still there.
- Step 4 shows "That Quark password doesn't unlock your vault."

**Notes:**

- The app opens the vault key with the current password and sends it back wrapped under the new one, in the same
  request that changes the password. The entries themselves are not touched.
- A recovery with the recovery phrase (JN-AUTH-005) keeps the vault the same way, as long as the vault key has a
  phrase wrap: the phrase was typed at setup (JN-VT-001), added afterwards from the **Add recovery phrase** prompt
  in Vault or Chat, or the account was given a new phrase. Without one, nothing the account still holds opens the
  vault; the recovery screen says so and JN-VT-021 is the way out.

---

### JN-VT-021: Start over when the password no longer opens the vault

**Preconditions:** The account has a vault that its current login password does not open, such as one set up before
a recovery that could not carry it over.

**Steps:**

1. Navigate to `/vault`.
2. Tap **Start over** under the unlock form.
3. Read the confirmation, enter **Quark password**, then tap **Delete vault**.

**Expected result:**

- The confirmation says every saved login is deleted, on every device, and nobody can get them back.
- After confirming, the app shows **Set up your vault** (JN-VT-001).
- Canceling leaves the vault as it was.

**Notes:**

- Nobody, an admin included, can recover a vault the account's password and recovery phrase no longer open. This is
  the only way out.
- The account's other open sessions lock and show the setup screen too.

---

### JN-VT-022: Delete a vault folder

**Preconditions:** The vault is unlocked and has a folder with at least one entry in it (JN-VT-012).

**Steps:**

1. Navigate to `/vault`.
2. Tap the folder's chip.
3. Tap **Delete folder** at the end of the chip row.
4. Confirm with **Delete**.

**Expected result:**

- The confirmation says the folder is removed on every device and the logins in it are kept, in no folder.
- After confirming, the folder's chip is gone and the filter is back on **All**.
- The folder's entries are still listed, and their details no longer name a folder.
- Canceling leaves the folder as it was.

**Notes:**

- **Delete folder** shows only while a folder is chosen.

---

### JN-VT-023: View, edit, and export/import a vault entry with a passkey

**Preconditions:** The vault is unlocked and contains a passkey-only entry or a combined login+passkey entry saved by
a browser extension or imported from a Quark JSON export.

**Steps:**

1. Navigate to `/vault` and locate the entry in the list.
2. Tap the entry to open its details.
3. Tap **Edit entry**, change its name, notes, or folder, and tap **Save**.
4. Export the vault as JSON (JN-VT-015) and as CSV (JN-VT-016), then import the JSON export into a vault that does
   not yet hold the entry (JN-VT-017).

**Expected result:**

- The entry row shows a **Passkey** badge beside its title, and searching by relying party ID or passkey user name
  finds it.
- The entry details show a read-only **Passkey** section with the relying party, passkey user, algorithm, creation
  date, and **Synced** badge when backed up. The raw private key is never displayed.
- Saving edits to the entry's name, URL, username, password, notes, or folder preserves the attached passkey intact.
- Quark JSON export and import round-trip every passkey field cleanly, while CSV export never writes raw private keys.

**Notes:**

- Passkeys are encrypted client-side inside Plaintext Layout 1 alongside the entry's other fields; the Quark server
  never sees relying party IDs, credential IDs, or private keys. Relying-party filtering runs locally after
  decryption.

---

### JN-VT-024: Turn on and turn off face or fingerprint unlock for the vault

**Preconditions:** Signed in on an iPhone or iPad with Face ID or Touch ID set up, or an Android phone running
Android 10 or newer with a face or fingerprint lock set up. The account has a vault (JN-VT-001).

**Steps:**

1. Open Quark, go to **Vault**, and unlock it with your Quark password (JN-VT-003).
2. On the banner near the top that says "Unlock your vault with your face or fingerprint on this device.", tap
   **Turn on** (or tap **More** / **Export** in the top bar and tap **Turn on face or fingerprint unlock**).
3. Confirm with your face or fingerprint when your phone asks.
4. Tap **Lock vault** in the top bar (JN-VT-005), then open **Vault** again.
5. Confirm with your face or fingerprint (or tap **Use Quark password instead** to type your Quark password).
6. To turn it off later, open the unlocked vault, tap **More** / **Export** in the top bar, and tap **Turn off face
   or fingerprint unlock**.

**Expected result:**

- After step 3, a message says "Face or fingerprint unlock turned on for this device."
- After step 4, the locked vault shows "Use your face or fingerprint to open your vault on this device." with
  **Unlock** and **Use Quark password instead**.
- After step 5, your saved logins appear without typing your Quark password.
- After step 6, a message says "Face or fingerprint unlock turned off on this device." The next time the vault locks,
  it asks for your Quark password again, and mobile password autofill stops until you turn it back on.

**Notes:**

- This setting is off by default and applies only to this phone or tablet. Web browsers and desktop apps always use
  your Quark password.
- Your phone's passcode is never accepted as a shortcut here — only your face or fingerprint.
- If you add or remove a face or fingerprint in your phone's settings, Quark clears the saved unlock and says "Your
  fingerprints or face changed, so unlock with your Quark password once." If you replace your vault from another
  device (JN-VT-021), Quark says "Your vault changed on another device, so unlock with your Quark password once."
- Changing your Quark login password (JN-VT-020) keeps face or fingerprint unlock working.
- Hardware biometric unlock has been tested via automated unit and widget tests, and still needs hands-on
  verification on physical iOS and Android devices before release.

---

### JN-VT-025: Turn on Quark password autofill on iPhone or iPad, fill a login, and turn it off

**Preconditions:** Signed in to Quark on an iPhone or iPad (iOS 15 or newer) using an iOS build that includes the
wired and signed AutoFill extension (see Notes). Face or fingerprint unlock is turned on (JN-VT-024), and the vault
has at least one saved login with a website address (JN-VT-006).

**Steps:**

1. Open your iPhone or iPad's **Settings** app:
   - On iOS 18 and later: tap **General** › **AutoFill & Passwords**.
   - On iOS 17 and earlier: tap **Passwords** › **Password Options**.
2. Turn on **AutoFill Passwords and Passkeys** (if off) and turn on **Quark**.
3. Open **Safari** (or another app that asks you to sign in) and go to a website saved in your vault.
4. Tap the username or password box, tap **Passwords** above the keyboard, and choose **Quark**.
5. Confirm with Face ID or Touch ID when asked.
6. Tap the suggested login under **Suggested for &lt;site&gt;** (or type a website or name in **Search by website or
   name** to pick another saved login).
7. To turn Quark autofill off later, return to your phone's **Settings** › **AutoFill & Passwords** (or **Password
   Options**) and turn off **Quark**, or turn off face or fingerprint unlock inside Quark (JN-VT-024).

**Expected result:**

- Quark asks for Face ID or Touch ID every time before showing or filling a login.
- Tapping the login fills both your username and password into Safari or the app, even when your phone is offline.
- Turning Quark off in iPhone Settings (or turning off face or fingerprint unlock in Quark) stops Quark from filling
  logins.

**Notes:**

- **Not yet shipped in iOS builds:** The Swift extension code lives in `ios/CredentialProvider/`, but
  `ios/Runner.xcodeproj/project.pbxproj` is intentionally not wired yet until the Apple Developer Portal capabilities
  and provisioning profiles (#3662) and Xcode target steps in `ios/CredentialProvider/README.md` are completed, and
  until end-to-end AutoFill and Instruments memory usage are tested on a physical iPhone or iPad. See
  [Native password autofill](../architecture/native-autofill.md#what-is-not-done-yet).
- Saving a brand-new login from the iOS AutoFill sheet is not built yet; add new logins inside Quark's Vault
  (JN-VT-006).

---

### JN-VT-026: Show (and stop showing) saved logins above the keyboard on iPhone or iPad

**Preconditions:** Quark is turned on as an iOS AutoFill provider (JN-VT-025), face or fingerprint unlock is turned
on (JN-VT-024), and the vault has at least one saved login with a website and username.

**Steps:**

1. Open Quark and go to **Settings** › **Apps and notifications**.
2. Under **Password autofill**, read the note under **Show my logins above the keyboard**.
3. Turn **Show my logins above the keyboard** on. (If the note says "Open Vault and unlock it once so your saved
   logins can appear.", open **Vault** and unlock it once.)
4. Open **Safari** on a website saved in your vault and tap the username or password box.
5. Tap your Quark login directly above the keyboard and confirm with Face ID or Touch ID.
6. To stop showing logins above the keyboard, return to Quark's **Settings** › **Apps and notifications** and turn
   **Show my logins above the keyboard** off.

**Expected result:**

- The switch starts off by default and explains plainly: "Quark lists the sites and usernames on this phone so you
  can tap one; passwords stay locked until you confirm. To do this, iOS stores site addresses and usernames
  unencrypted on this phone."
- When turned on, matching Quark logins appear right above the keyboard, and tapping one still requires Face ID or
  Touch ID before filling the password.
- Turning the switch off clears those keyboard suggestions immediately.

**Notes:**

- Depends on the same Apple Developer Portal (#3662) and Xcode wiring (`VaultAutofillQuickTypeChannel.swift` and
  `Runner.entitlements`) and physical-device testing described in `docs/architecture/native-autofill.md`.
- Entries with no website or username, folders, and entries set to never match are never listed above the keyboard.
  Signing out or turning off face or fingerprint unlock also clears the list immediately.

---

### JN-VT-027: Turn on Quark password autofill on Android, fill a login in a browser, and turn it off

**Preconditions:** Signed in to Quark on an Android phone running Android 10 (API 29) or newer with a strong face or
fingerprint lock. Face or fingerprint unlock is turned on (JN-VT-024), and the vault has at least one saved login
with a website address (JN-VT-006).

**Steps:**

1. Open Quark and go to **Settings** › **Apps and notifications**.
2. Under **Password autofill**, tap **Autofill passwords**.
3. In Android's chooser screen, select **Quark** and return to Quark.
4. Open **Chrome** (or Firefox, Brave, Samsung Internet, Microsoft Edge, DuckDuckGo, or Vivaldi) and go to a website
   saved in your vault.
5. Tap the username or password box, then tap **Unlock Quark** when Android offers it.
6. Read the confirmation line ("Fill your &lt;site&gt; login into &lt;browser&gt;?") and confirm with your face or
   fingerprint.
7. If more than one login matches the website, tap the login you want from the list.
8. To turn Quark autofill off later, return to Quark's **Settings** › **Apps and notifications** › **Password
   autofill**, tap **Autofill passwords**, and choose **None** (or another service) in Android's chooser — or turn
   off face or fingerprint unlock in **Vault** (JN-VT-024).

**Expected result:**

- After step 3, the **Autofill passwords** switch turns on and says "Quark is your autofill service on this device."
- After step 6 (or step 7), your username and password are filled into the browser form, even when your phone is
  offline.
- Turning Quark off in Android's chooser (or turning off face or fingerprint unlock in Quark) stops Quark from
  offering or filling logins.

**Notes:**

- Before trusting a website address from a browser, Quark checks that the browser is a genuine release of a supported
  browser so a fake app cannot pretend to be your bank's website.
- Phones running Android 7–7.1 (API 24–25) keep the autofill service disabled and hide the **Password autofill**
  setting; phones running Android 8–9 (API 26–28) cannot enable strong biometric vault unlock and continue unlocking
  the vault inside Quark with a password.
- The Android autofill code is compiled into the APK and covered by automated Dart and contract tests, but has not
  yet been verified end-to-end on a physical Android phone. See
  [Native password autofill](../architecture/native-autofill.md#what-is-not-done-yet).

---

### JN-VT-028: Fill a login in another Android app (and unlink it later)

**Preconditions:** Quark is turned on as the Android autofill service (JN-VT-027), face or fingerprint unlock is
turned on (JN-VT-024), and the vault has a saved login you use in another Android app.

**Steps:**

1. Open another Android app on its sign-in screen, tap the username or password box, and tap **Unlock Quark**.
2. Read the prompt ("Fill a login into &lt;app name&gt;?") and confirm with your face or fingerprint.
3. If Quark already recognizes the app (because you linked it before, or the app's own website confirms it), your
   matching login fills directly (or appears in the picker if more than one matches).
4. If no saved login is linked to that app yet, use **Search saved logins** to find your login and tap it.
5. On the confirmation screen ("Use this login for &lt;app name&gt;?"), tap **Use and remember** so Quark recognizes
   this app next time, or tap **Just this once** to fill without saving the link.
6. To remove a remembered app link later, open Quark, unlock **Vault**, tap the login entry, scroll to **Linked
   Android apps**, tap **Unlink** beside the app, and confirm **Unlink**.

**Expected result:**

- Quark fills the username and password into the app.
- Choosing **Use and remember** makes the login match that app automatically next time (even offline), and saves the
  encrypted link back to your vault the next time you open and unlock Quark.
- After tapping **Unlink** on the entry details screen, the app disappears from **Linked Android apps** and Quark no
  longer offers that login automatically for that app.

**Notes:**

- Quark checks each Android app's digital signing certificate before matching or remembering it, so a look-alike fake
  app with the same name cannot steal your login. If an app cannot be verified, Quark refuses to fill and says "Quark
  couldn't verify &lt;app name&gt;, so it won't fill a login there."
- Automatic website-to-app checks contact the website's own `/.well-known/assetlinks.json` directly over HTTPS and
  never query Google's Digital Asset Links API.
- End-to-end verification on a physical Android device (including live app links and look-alike APK rejection) is
  still pending.

---

### JN-VT-029: Save a new login from Android autofill

**Preconditions:** Quark is turned on as the Android autofill service (JN-VT-027), you are signed in to Quark, and
your account has a vault (JN-VT-001). Your phone can reach your Quark server.

**Steps:**

1. In a supported Android browser (JN-VT-027) or a verified native Android app, type a new username and password that
   are not saved in Quark yet and sign in.
2. When Android asks whether to save the password with Quark, tap **Save**.
3. On Quark's **"Save this login to Quark?"** prompt, check the website or app name and username shown (your
   password is never displayed).
4. Tap **Unlock and save** and confirm with your face or fingerprint — or tap **Use password**, type your Quark
   password, and tap **Save**. (To skip saving, tap **Not now**.)

**Expected result:**

- After step 4, a short confirmation says **"Saved to Quark"**.
- The new login appears in Quark's **Vault** (JN-VT-007) and is ready to autofill the next time you visit that site
  or app, even offline.
- Tapping **Not now** or canceling stores nothing and immediately discards the password from memory.
- If you are signed out, have not set up a vault yet, or cannot reach your Quark server, Quark explains why in plain
  words (for example, "You're signed out of Quark. Open Quark and sign in to save this login.") and saves nothing.

**Notes:**

- Works both when Quark is open in the background and when Quark is closed.
- Two-step login forms (username on the first screen, password on the next) carry your username forward when the site
  or app matches.
- Updating an existing login's password from Android autofill is not built yet — edit existing passwords inside
  Quark's Vault (JN-VT-008).
- End-to-end verification on a physical Android device (with Quark open and closed) is still pending.

---

### JN-VT-030: Autofill when the vault is locked, not set up, or has no matching login

**Preconditions:** Quark is turned on as the phone's autofill provider on iOS (JN-VT-025) or Android (JN-VT-027).

**Steps:**

1. Try to autofill a website when face or fingerprint unlock is turned off, when no vault has been set up, or right
   after adding or removing a face or fingerprint in your phone's settings.
2. With face or fingerprint unlock turned on, visit a website that has no matching entry in your vault and trigger
   autofill.
3. On another visit, tap **Cancel** on the Face ID, Touch ID, or fingerprint prompt.

**Expected result:**

- In step 1, Quark fills nothing and explains the next step in plain words (such as "Open Quark and unlock your vault
  to use autofill.", "Open Quark, unlock your vault with your Quark password, and turn on Face ID unlock.", or "Your
  fingerprints or face changed, so unlock with your Quark password once."), with an **Open Quark** button.
- In step 2, Quark fills nothing automatically and shows "No saved login for &lt;site&gt;." You can still search your
  other saved logins or tap **Open Quark** to add one.
- In step 3, canceling the face or fingerprint check fills nothing and shows no alarming error.

**Notes:**

- If your phone has not connected to your Quark server for more than 7 days, the bottom of the autofill list shows
  "Last updated &lt;date&gt;. Open Quark to refresh."
- On iOS, if the operating system does not allow the autofill sheet to open Quark directly, Quark replaces the button
  with a plain instruction: "Switch to the Quark app on your Home Screen and unlock your vault with your Quark
  password."

---

### JN-VT-031: Signing out clears what autofill can open

**Preconditions:** Signed in to Quark on iOS or Android with face or fingerprint unlock (JN-VT-024) and native
password autofill (JN-VT-025 or JN-VT-027) turned on, and optionally iOS keyboard suggestions (JN-VT-026).

**Steps:**

1. Open Quark, go to **Settings** › **Account**, and tap **Sign out**.
2. Open a browser or another app on a sign-in screen and trigger password autofill.

**Expected result:**

- Quark does not offer or fill any saved logins from the signed-out account, and shows no logins above the iOS
  keyboard.
- Opening Quark from autofill prompts to sign in again; nothing from the previous account remains readable by the
  extension or autofill service.

**Notes:**

- Switching to a different account or Quark server, removing a saved Quark, deleting the account, choosing **Start
  over** on the vault (JN-VT-021), or turning off face or fingerprint unlock (JN-VT-024) performs the same cleanup
  immediately.
- Because autofill works offline from an encrypted copy on the phone, signing that phone out remotely from another
  device clears its autofill copy the next time Quark connects on that phone.

---

### JN-VT-032: The vault looks older than it was after a restore

**Preconditions:** On this device the vault has been unlocked at least once since #5355 (JN-VT-003), so the device
remembers the newest version of the vault it checked. Since then the Quark went back to an older copy of the vault,
for example because its database was restored from a backup taken before the latest entry was saved (JN-VT-006).

**Steps:**

1. Open **Vault** and unlock it.
2. Read the banner above the list, and open and copy an entry.
3. Try to edit or delete an entry, and look at **New entry**, **New folder** and **Import**.
4. Tap **Refresh** on the banner.
5. Tap **Keep this version**, then **Keep this version** again in the "Keep this version?" dialog.

**Expected result:**

- In step 2 the banner says "Your vault looks older than it was" and "Only continue if you restored it yourself. The
  entries shown here are from &lt;date&gt;. If your Quark was restored from a backup, that explains it." The date is
  when that older copy was saved. Every entry the Quark sent still opens, copies and exports (JN-VT-015).
- In step 3 editing or deleting says "Saving changes is paused until you review your vault.", and **New entry**,
  **New folder** and **Import** are turned off. Native autofill (JN-VT-025, JN-VT-027) has nothing to fill until the
  warning is settled.
- In step 4 the banner stays while the Quark still sends the older copy.
- In step 5 the dialog says "Only continue if you restored your vault yourself. This device will treat the entries
  shown now as current and resume saving changes." Confirming removes the banner and saving and autofill resume.
  **Cancel** leaves everything as it was.

**Notes:**

- The check runs every time the app loads the vault, and nothing is ever accepted without the dialog. Each device
  that had seen the newer copy asks on its own.
- When the Quark sends a vault with no check at all, the message instead ends "Your Quark sent a vault without its
  history check, which is older than what this device last saw." Until the browser extension writes the check, an
  entry saved from the extension does this too.
- The memory survives signing out and an expired session. Removing the Quark from the app, deleting the account,
  setting up a new vault or starting over (JN-VT-021), and uninstalling the app forget it.
- Banner keys: `vault_integrity_banner`, `vault_integrity_banner_primary` (**Keep this version**),
  `vault_integrity_banner_secondary` (**Refresh**); dialog buttons `vault_integrity_confirm_confirm` and
  `vault_integrity_confirm_cancel`. [Chat security](../chat-security.md#rollback-swap-and-omission-3617) covers what
  is checked.

---

### JN-VT-033: Some entries don't match what was saved

**Preconditions:** The vault has been unlocked on this device before. On the Quark, an entry has since been changed,
swapped with another entry, put back to an older copy, or removed, without going through the app.

**Steps:**

1. Open **Vault** and unlock it.
2. Look at the banner and the list.
3. Open an entry marked **Changed**.

**Expected result:**

- The banner says "Some entries in your vault don't match what was saved" and names what it found, for example "1
  saved entry is missing and 2 look different from what was saved. You can still view, copy, and export your
  entries, while saving changes is paused."
- Each entry that looks different carries a **Changed** badge (`vault_entry_flagged_<id>`) and still opens. A
  missing entry is counted but not listed, because the Quark did not send it.
- Saving and autofill are paused as in JN-VT-032. **Keep this version** accepts the entries shown as current and
  resumes saving.

**Notes:**

- If the Quark sends a version this device already checked but with different contents, the banner says "Your vault
  doesn't match what this device last saved" instead, with the same choices.
- A device that has never opened this vault catches entries that disagree with what the Quark sends with them, but
  it cannot tell that the whole vault was put back to an older copy (JN-VT-036).

---

### JN-VT-034: The vault was replaced with a different one

**Preconditions:** Two devices have opened the vault. On the first, the vault is started over (JN-VT-021) and set up
again (JN-VT-001).

**Steps:**

1. On the second device, open **Vault** and unlock it with the password.
2. Tap **Use this vault**, then **Use this vault** in the "Use this vault?" dialog.

**Expected result:**

- In step 1 the banner says "Your vault was replaced with a different one" and "If you started your vault over on
  another device, that explains it. You can still view, copy, and export your entries, while saving changes is
  paused."
- In step 2 the dialog says "Only continue if you started your vault over on another device. This device will trust
  this vault and resume saving changes." Confirming removes the banner and saving resumes. Face or fingerprint
  unlock asks for the password once (JN-VT-024).

---

### JN-VT-035: Entries that can't be opened are counted

**Preconditions:** The vault holds an item this app cannot open: one saved by a newer app version in a layout this one
does not read, or one whose encryption does not open.

**Steps:**

1. Open **Vault** and unlock it.

**Expected result:**

- A calm notice (`vault_unopenable_notice`) says "1 item couldn't be opened" (or "&lt;n&gt; items couldn't be
  opened") and "Your other entries are still available to view, copy, and export."
- Every other entry is listed and works as usual, and saving is not paused for this alone.

---

### JN-VT-036: A new or reinstalled device trusts the vault it first sees

**Preconditions:** The account has a vault with entries. This device has never opened it: a new phone, a reinstall,
or a Quark just added to the app.

**Steps:**

1. Sign in, open **Vault** and unlock it.
2. Save an entry on another device, then refresh the vault here.

**Expected result:**

- In step 1 no warning appears and every entry is listed. From then on this device remembers the vault and warns as
  in JN-VT-032 to JN-VT-034.
- In step 2 the new entry appears with no warning.

**Notes:**

- On a first visit the app can only check that the entries agree with what the Quark sends with them. A vault put
  back as a whole to an older copy looks current to a device that never saw the newer one.
- In the web app the memory is kept in the browser and the checking code comes from the Quark itself, so it catches
  mistakes and restores, not a Quark that means harm.
