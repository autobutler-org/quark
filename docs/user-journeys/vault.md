# Vault Journeys

Covers the Vault (`/vault`) — password manager setup, entry management, folders, import/export.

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
3. Enter the password you sign in to Quark with.
4. Optionally, enter the account's recovery phrase in **Recovery phrase (optional)**.
5. Tap **Set up vault**.

**Expected result:**

- The vault opens on the empty entry list.
- A password that is not the account's login password shows "That isn't your account password. The vault opens with
  the password you sign in with." and sets nothing up.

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
  to confirm your password and recovery phrase and add that wrap before a recovery leaves it behind. If you lock or
  recover before adding it, the locked vault form warns that recovery will not carry it over and offers **Start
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
3. Enter the password you sign in to Quark with.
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

- "That password doesn't unlock your vault." appears under the field.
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
3. Fill in: name, website, username, password, notes (at minimum the name).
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
- Username, password and website each have a copy button, which copies the value to the clipboard.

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

**Preconditions:** The Quark runs on SQLite, and a snapshot backup (JN-SD-008) on an attached drive holds
`vault_items_backup.db`, and the drive has the `snapshot-backup` role. No account on this Quark has a vault item, no
account whose vault is in the backup has a vault key here, and every account whose vault is in the backup has an
account here of the same username, letter for letter. The caller is an admin.

**Steps:**

1. The admin opens Storage and taps **Restore vaults** on the backup drive.
2. The dialog says each vault goes to the account with exactly the same username (`Carol` is not `carol`), that every
   vault in the backup must have its account here first or nothing is restored, and that after a move to new hardware
   each person unlocks their vault with the password they had when the backup was taken. It names the backup it
   reads, "From the backup of Nov 2, 09.00.", the newest on the drive; on a drive with more than one, the admin can
   pick another from the **Backup** menu.
3. The admin enters their login password and confirms.
4. The snack bar reports how many vaults and entries were restored and from which backup, and names anyone who must
   unlock with the password they had when the backup was taken.
5. Each of those accounts opens `/vault`, enters the password they had when the backup was taken and the password
   they sign in with now. The vault then opens with the sign-in password. The prompt says to use only a password
   they chose themselves, and to use **Start over** rather than type one someone else gave them.

**Expected:** Every backed-up vault comes back under its account, its items as they were. The answer counts the
accounts and items and names, in `backupPasswordAccounts`, every account whose vault opens with its backup-time
password rather than the one it signs in with now, which is every account after a move to new hardware. The app wraps
that vault again under the sign-in password when the account unlocks it. A vault already holding items is a 409 and
nothing changes. An account that already has a vault key, even an empty vault, is a 409 naming it, and nothing
changes: the account deletes its empty vault first. A backed-up vault with no account of its username is a 409 naming
the usernames, and nothing changes. A drive without the `snapshot-backup` role, a backup this version cannot read,
a backup this Quark did not write (another Quark's, one changed since, or one with no `.mac` file beside it),
or a backed-up key or item this Quark would refuse from the app is a 400 naming the account when one is at fault,
and nothing changes. A drive that is gone, or whose chosen backup holds no vault backup, is a 404; a drive that holds
no backup yet says so and to back up onto it first. Backups taken before the dated `backups/` folders, at the drive's
root, are not read. A wrong password is a 403.
Every restored account's open sessions get `vault_changed`, and the restore is written to the server log.

The old `POST /api/v0/vault/import-backup` is gone (#3460), and a `vault_backup.db` from an older snapshot cannot be
restored.

On PostgreSQL the vault is in the operator's database backup instead, and the route answers 501.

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
- Step 4 shows "That password doesn't unlock your vault."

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
3. Read the confirmation, then tap **Delete vault**.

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
