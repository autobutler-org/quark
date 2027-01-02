# Encryption keys

Which key opens what on a Quark, who holds it, and the rules a new encrypted feature follows. The reasoning, the
alternatives and the owner's decisions are in
[One account key hierarchy](../design/account-key-hierarchy.md). How chat and the vault use their keys, down to the
byte layouts, is in [Chat security](../chat-security.md), and how a password becomes keys is in
[Authentication](../auth.md#deriving-the-keys).

**Status:** the account tree and the backup keys are built. The device key and volume keys are approved and not built:
files are plaintext on disk today. [Device file encryption](device-file-encryption.md) specifies that part.

## Two trees

```mermaid
flowchart TD
    subgraph account["Account tree: only the person opens it"]
        pw["Login password"] --> master["Argon2id + HKDF, one purpose per key"]
        phrase["Recovery phrase"] --> master
        master -->|"chat-wrap, recovery-wrap"| identity["Account identity<br/>box seed, signing seed"]
        master -->|"vault-wrap, recovery-vault-wrap"| vaultKey["Vault key"]
        identity -->|"grant"| channelKey["Chat channel key, versioned"]
        identity -.->|"grant"| future["A later end-to-end resource key"]
        vaultKey --> items["Vault items"]
        channelKey --> messages["Messages, attachments, reactions"]
    end
    subgraph device["Device tree: the Quark opens it"]
        deviceKey["Device key (not built)"] -.-> volumeKey["Volume keys, one per drive (not built)"]
        backupKey["Household Backup Key"] -.->|"recovery slot (not built)"| volumeKey
        volumeKey -.-> files["Files, thumbnails, staging"]
        resticKey["restic.key"] --> snapshots["Backup snapshots"]
        backupKey --> snapshots
    end
```

- **The account tree** holds what only a person may open: chat and the vault. It is rooted in the account's password
  and recovery phrase. The app does the unwrapping, and the Quark stores only wrapped keys and ciphertext.
- **The device tree** holds what the Quark has to read to do its job with nobody signed in: files, thumbnails, the
  search index and backups. It is rooted in keys the Quark holds.

## Rules

### Both trees

- **The trees never cross.** No account key opens the device tree's data, and no device key opens an account's. The one
  link allowed later is an account unlocking the device key (see [Restarts](#restarts)), never the reverse.
- **No escrow and no admin recovery for chat or the vault.** The recovery phrase is the only way back in. Files need no
  account's key to recover them, because the Quark and the household Backup Key open them.

### Account keys

- **One identity per account.** Its X-Wing, X25519 and Ed25519 keys receive keys and sign grants for every feature. A
  new feature does not make a keypair of its own.
- **Say "account identity", and leave the stored names alone.** `user_chat_keys`, `/api/v1/chat/keys/*` and the
  `quark-chat-*` labels date from when only chat used the identity. The labels are inside signatures and key
  derivations, so renaming one would break every stored grant.
- **The password and the phrase wrap the identity seeds and the vault key.** That list is open: a later feature may add
  a wrap. Each one has to be redone on a password change, a recovery and a new phrase, in the app, the browser
  extension and native autofill, so a design that adds one says why a grant will not do.
- **A grant is the default for a new end-to-end key.** The feature makes a random resource key and seals a copy to each
  account that may read it, its owner included. It uses chat's construction under a label of its own,
  `quark-<kind>-grant-v1`, so a grant for one kind of thing never verifies as another.
- **Sign-in unlocks and caches both account keys for the session (#6119).** Account setup, password sign-in, invitation
  acceptance, and recovery derive `AccountCrypto.deriveAuthKeys` once and unwrap (or provision) both the account
  identity seeds and the vault key before returning. While signed in, native apps persist both unwrapped keys in the
  platform keystore (`signInStorage`), and the web app persists both in `IndexedDB` encrypted under a non-extractable
  Web Cryptography `AES-GCM` 256-bit `CryptoKey` so reloads, new tabs, and browser restarts never ask for the password
  a second time. Sign-out, account or host removal, and `401 Unauthorized` session expiration immediately delete all
  cached keys (and destroy the browser wrapping key when the last cached key is removed). Pre-existing or QR-paired
  sessions lacking cached keys prompt once (`SessionReauthPrompt` -> `AuthService.unlockSessionKeys`) to unlock and
  cache both together.

### Files and the device key

- **Files are encrypted at rest under the device tree, not end to end.** They unwrap on the Quark, so server-side
  search, thumbnails and backups keep working. This protects a drive that leaves the house. It does not protect files
  from the running Quark or from someone with a shell on it.
- **The device key wraps one volume key per drive and encrypts no file itself.** Replacing it rewrites a small header
  per drive.
- **The household Backup Key wraps the volume key too,** so a data drive still opens when the Quark that encrypted it is
  gone ([The backup slot](device-file-encryption.md#the-backup-slot)).
- **The database is outside file encryption.** It holds file names and the search index, and on the appliance it shares a
  disk with the device key ([Not covered](device-file-encryption.md#not-covered)).
- **There are no per-account file keys.** Home folders and the
  [private photo collection](photo-visibility.md) are access rules under the device key. Taking someone off a folder
  changes an access row and no key.
- **The device key is not in a backup.** A replacement Quark makes a new one. Snapshots are encrypted by restic, and
  open with `restic.key` or the household Backup Key ([Backup](backup.md#restoring-onto-a-replacement-quark)).

## Restarts

Once files are encrypted, a Quark unlocks itself after a power cut or a reboot by default, so phone backups and photo
frames come back with nobody signed in. Neither supported board (`nix/boards/`) has a TPM, so a key the Quark can read
by itself is also readable by whoever takes the whole Quark:

| What is stolen | Files | Chat and the vault |
| --- | --- | --- |
| A data drive removed from the Quark | Protected, once built | Protected |
| The whole Quark, switched off | Not protected | Protected |

The Storage page has to say this when file encryption ships. An optional **Stay locked after restart** mode, which
protects the second case too, is left for later. It would grant the device key to the accounts allowed to unlock it.

## Known gap: the vault key does not rotate

A password change, a recovery and a new phrase all re-wrap the same vault key. Someone who has an old password and a
copy of the database from when it worked can take the vault key from it, and with a newer copy of the database can read
items saved after the password changed. Starting the vault over makes a new key, but erases every item.

The fix is a rotation that makes a new vault key, re-encrypts every item and commits a new manifest in one step. It
will be built with the household waiting-period handover ([Household handover](../design/household-handover.md)), which
needs it to take a handover back, and not before.
