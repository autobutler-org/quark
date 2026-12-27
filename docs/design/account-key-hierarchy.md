# One account key hierarchy for chat, the vault and file encryption

**Status: Accepted** ([#2633](https://github.com/autobutler-org/quark/issues/2633)). The owner's decisions are recorded
on [#2625](https://github.com/autobutler-org/quark/issues/2625) and listed under [The owner's
answers](#the-owners-answers). Chat and the vault already ship the account tree. The device tree is not built: files
are still plaintext on disk until the work under [#2622](https://github.com/autobutler-org/quark/issues/2622) lands.
The rules in force are in [Encryption keys](../architecture/keys.md); this document keeps the reasoning behind them.

## The decision in short

#2633 was written when only chat had a key model. Since then the vault was rebuilt on the same account secrets
(#3456, #3457), so half of the issue's questions are answered in code. This document records those answers, and
decides the rest:

1. **There are two key trees, and they never cross.** The **account tree** holds what only a person may open: chat
   and the vault. It is rooted in the account's password and recovery phrase, and the Quark cannot open any of it.
   The **device tree** holds what the Quark has to read to do its job: files, thumbnails, the search index, backups.
   It is rooted in a key the Quark holds. No account key opens a device key's data, and no device key opens an
   account's.
2. **One identity per account, not one per feature.** The X-Wing, X25519 and Ed25519 keys chat calls the "chat
   identity" are the account's identity. A new feature does not make a keypair of its own.
3. **The password and the phrase wrap two things today: the identity seeds and the vault key.** The list is open, so a
   later feature may add a wrap, but a grant is the default. A new end-to-end encrypted feature gets a resource key,
   and reaches each account that may read it through a **grant** sealed to that account's identity, the owner's own
   account included.
4. **The vault keeps what it shipped with:** one vault per account, opened by the login password, no master
   password, no sharing inside the vault, no admin recovery. Its key stays wrapped directly, not granted, which is
   also what `internal/server/extension_contract_test.go` pins.
5. **Files are encrypted at rest, not end to end.** They unwrap on the Quark, under the device tree. What file
   encryption defends is a drive or a Quark that leaves the house, not the Quark itself.
6. **No escrow key and no admin recovery anywhere in the account tree.** The recovery phrase, kept in a sealed
   envelope ([Household handover](household-handover.md)), is the only way back in. Files need no key recovery,
   because the Quark holds their key; who may read them is a matter of access rules
   ([Admin access to other accounts](admin-access-to-accounts.md)).
7. **The login and vault API does not change.** Every shape and status code pinned by
   `internal/server/extension_contract_test.go` stays as it is. Nothing here needs a browser extension release.

## What exists today on `origin/main`

The details are in [Authentication](../auth.md) and [Chat security](../chat-security.md). In outline:

- **Account secrets.** The app runs Argon2id once over the password, and once over the 16-word recovery phrase, with
  the account's auth salt. HKDF-SHA256 splits each result by purpose: `auth` and `recovery-auth` are sent to the
  Quark in the secret's place, and `chat-wrap`, `vault-wrap`, `recovery-wrap` and `recovery-vault-wrap` never leave
  the device (`AccountCrypto.deriveAuthKeys` and `deriveRecoveryKeys` in `lib/services/account_crypto.dart`).
- **Identity.** Two random 32-byte seeds give the X25519 and Ed25519 keys, and the X-Wing key is derived from the
  box seed (#5244). The seeds are stored wrapped under the password and under the phrase in `user_chat_keys`, with
  the public keys beside them.
- **Chat.** Each channel has a versioned symmetric key (`chat_channel_keys`). A member holds a version through a
  grant: the key sealed to their X-Wing key and signed by the granter (`chat_key_grants`). Leaving rotates the key.
  Devices pin each other's public keys and can compare safety numbers (#2748).
- **Vault.** One random 32-byte key per account, wrapped under `vault-wrap` and, when the account has one, under
  `recovery-vault-wrap` (`vault_keys`). Items are ciphertext (`vault_items`). A MACed manifest catches rollback
  (#5355). Password change, recovery and a new phrase re-wrap the identity and the vault key in one transaction
  (`chatKeys` and `vaultKey` on `PUT /auth/password`, `POST /auth/recover` and `PUT /auth/recovery-key`).
- **Files.** Plaintext on disk. Any admin can open every home folder today, and the private photo collection is an
  access rule, not encryption ([Archive and private collection](../architecture/photo-visibility.md)).
- **Device secrets.** The Quark already keeps keys of its own on disk so it can work with nobody signed in:
  `<DataDir>/restic.key` for snapshot backups, the TLS key, the auth salt secret, and the tailnet state.
  [Opening a backup drive on a replacement Quark](backup-drive-restore.md) and [Off-site backup](offsite-backup.md)
  add a household Backup Key beside `restic.key`, and both keep it apart from every account's keys.

What the issue described as open and is now settled:

| Question in #2633 | Where it was answered |
| --- | --- |
| The vault master password | Gone. The login password opens the vault (#3456) |
| Where the vault unwraps | On the client, like chat (#3459, #3461) |
| Migration of the old single vault | There was none. Its data was dropped, since nobody used it (#3456) |
| Admin recovery for the vault | None (#3456), restated in [Household handover](household-handover.md) |
| Sharing inside the vault | None. A secret is shared in a chat direct message (#3456) |

## The hierarchy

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
        deviceKey["Device key"] --> volumeKey["Volume keys, one per drive"]
        volumeKey --> files["Files, thumbnails, search index, staging"]
        resticKey["restic.key + household Backup Key"] --> snapshots["Backup snapshots"]
    end
```

### Layer 1: account secrets

One Argon2id run per secret, then one HKDF expand per purpose. This is shipped and does not change. Two rules come
with it:

- **The purpose list is open, and adding to it is expensive.** `auth`, `chat-wrap`, `vault-wrap` and their three
  recovery twins are the set today. The owner chose not to freeze it. Every wrap under the password has to be redone
  on a password change, a recovery and a new phrase, and each of those routes already carries one field per wrapped
  thing. A third wrapped thing would add a field to three routes and a re-wrap step to four clients (the app, the
  browser extension, and native autofill on iOS and Android), and a client that forgets a step loses data. A new
  feature hangs off the identity (Layer 3) unless its design shows why it needs a wrap of its own.
- **Separate purposes are not separate defenses.** HKDF keeps a vault wrap from opening as a chat wrap. It does not
  keep someone who learns the password from deriving both. See the [threat model](#threat-model-in-plain-words).

### Layer 2: the account identity

The identity is how an account receives a key (X-Wing) and proves it sent one (Ed25519). Chat owns the code and the
names today. The rules:

- **Call it the account identity** in documents and in new code. `AccountCrypto` and `lib/models/account_keys.dart`
  already do.
- **Do not rename what is stored or served.** `user_chat_keys`, `/api/v1/chat/keys/*`, and the `quark-chat-*` labels
  inside signatures and key derivations stay. A rename is an expand-and-contract migration, a change in every client,
  and for the labels a break of every stored grant, and it changes nothing a person can see.
- **One identity for every feature.** A second keypair per feature would need its own wrap (with the cost
  above), its own safety number to compare, and its own recovery path. The cost of one identity is that losing
  it loses every grant made to it, which is already true for chat.

### Layer 3: resource keys and grants

A resource key is a random symmetric key for one thing that is encrypted end to end. It reaches an account in one of
two ways:

| | Wrapped directly | Granted |
| --- | --- | --- |
| Reaches the account through | a password wrap and a phrase wrap | a copy sealed to the account's X-Wing key, signed by the granter |
| Used by | the identity seeds, the vault key | chat channel keys, and by default every resource key added from now on |
| Survives a new identity | yes | no: grants to the old identity are deleted, and holders refill them |
| Can reach a second account | no | yes, with one more grant |

- **The vault stays wrapped directly.** It shipped that way, `GET` and `PUT /api/v1/vault/key` are pinned by the
  extension contract, and it has a property worth keeping: a vault opens with nothing but the password, even on an
  account whose identity was replaced.
- **Something new is a grant by default, even when only its owner reads it.** A private resource is a resource with
  one grant, to its owner. It then needs no new wrap and no change to the password, recovery or phrase routes, and
  sharing it later is one more grant, not a redesign.
- **A grant binds what it is for.** Chat's grant signature covers the channel, the version and the recipient under
  the label `quark-chat-grant-v2`, so it cannot be replayed elsewhere. A second kind of granted resource uses the
  same construction (`ChatCrypto.seal`, a signature over label, resource id, version, recipient and the sealed
  bytes) under its own label, `quark-<kind>-grant-v1`. A grant never verifies under another kind's label.
- **No generic resource table yet.** `chat_channel_keys` and `chat_key_grants` stay chat's. The second granted
  resource gets its own tables, and a shared one is worth extracting only when there are two to compare.
- **Grants need a verified key.** Sealing to a public key the Quark handed over trusts the Quark until the two
  people compare safety numbers. Chat accepts first-contact trust. A grant that hands over something as valuable as
  a vault, such as the waiting-period handover sketched in [Household handover](household-handover.md), must require
  a verified safety number first.

### The device tree

The Quark needs a key of its own for anything it must read with nobody signed in: making thumbnails, indexing,
serving WebDAV, OPDS and the photo frame, accepting a phone backup at night, and coming back after a power cut. That
key cannot hang off an account, because no account is present. So:

- **The device key opens files and everything derived from them, and nothing in the account tree.** A vault or a
  chat message on a Quark whose device key is known is still ciphertext.
- **Account keys do not depend on it.** A replacement Quark makes a new device key, and every account's password and
  phrase still open their chat and vault from the restored database.
- **It wraps a volume key per drive and does not encrypt files itself.** Replacing the device key then rewrites one
  small header per drive and no file.
- **It is not in a backup.** Snapshots are made from the unlocked files and encrypted by restic under `restic.key`
  and the household Backup Key, as the two backup designs already say. A backup drive therefore opens on a
  replacement Quark with the Backup Key alone.

The Quark unlocks the device key by itself after a restart. Neither supported board (`nix/boards/`) has a TPM, so a key
the Quark can read by itself at boot can also be read by whoever takes the whole Quark. See [answer
2](#the-owners-answers). [Device file encryption](../architecture/device-file-encryption.md) says where the key is
stored and specifies the rest of this tree. It differs from the diagram above in two ways: the household Backup Key can
also open a volume key, and the search index stays with the database, outside file encryption.

## Each decision the issue asked for

### One account keypair, or one per feature

One. Chat and the vault already share the password and the phrase, and the identity is the only keypair. What this
costs is stated in the issue: a known login password opens chat and the vault together. That was accepted in #3456,
for one password, one phrase and one password-change path. Two things limit the damage: the Quark never receives a
secret that opens a wrap (#2430), and a new phrase has 128 bits, so the wraps on a stolen disk fall only to a weak
password.

### The vault master password

None, as shipped. Auto-lock is the app forgetting the open key after 15 minutes idle, not a server session.

### Where the vault unwraps

On the client, as shipped. Search runs in the app over decrypted items, and the Quark stores no name or host.

### Where files unwrap

**On the Quark, as encryption at rest.** #2625 specifies the exact boundary. The reasons for this side:

- **What breaks end to end.** Thumbnails, photo search by place and date, video transcoding and streaming, document
  conversion, the knowledge graph, WebDAV, OPDS, OpenSubsonic, photo frames, guest links and the shared library all
  read plaintext on the Quark. [Admin access to other accounts](admin-access-to-accounts.md) gives the same list as
  the reason files rely on access rules.
- **Unattended work.** A phone backup at 3 a.m. and a restart after a power cut have no client present to unwrap
  anything.
- **Revocation.** With per-folder keys held by accounts, taking a person off a shared folder means a new key and
  re-encrypting the tree, or tracking which files are still under the old key. Under one device tree, taking someone
  off a folder is a change to an access row, as it is now.
- **Who uses a Quark.** A family that forgets a password today loses a vault. With end-to-end files it would lose
  its photos.

**Per-account file keys on the Quark** (a home folder that only unlocks while its owner is signed in) were
considered and rejected. Shared folders, albums and frames would need a key per share, the nightly backup
could not read a signed-out account's files, and an admin with a shell could still read memory. The private photo
collection stays an access rule.

**An end-to-end folder** for the few files that need it is possible later without a new layer: a resource key
granted to its owner, with no thumbnails and no search, the way chat attachments already work. It is not proposed
here.

### A device key

Yes, as described under [The device tree](#the-device-tree). It relates to account keys in exactly one optional way:
if the later **Stay locked after restart** mode is built, the device key is granted to the
accounts allowed to unlock it, sealed to their identities like any other grant, and the app hands the opened key to
the Quark, which keeps it in memory only. That link points one way. An account can open the device; the device can
never open an account.

### Admin recovery

**No escrow key, and no admin grant, for chat or the vault.** This is already the rule (#3456, and both handover
documents), and this design gives no way to add one quietly: an extra holder of a key is always a grant, a grant is
made by the owner's own app, and the owner can list them.

- **Files** need no key recovery. The Quark holds the device key, so reaching another account's files is an access
  decision, and [Admin access to other accounts](admin-access-to-accounts.md) sets it: not in everyday views, with
  consent to help, and an audited break-glass with a waiting period.
- **A vault handed to a named person** after a waiting period is the one recovery-like feature on the table
  ([Household handover](household-handover.md)). In this model it is a grant of the vault key that the owner turns
  on. It needs a verified safety number, and a way to give a vault a new key so the choice can be taken back.
- **The recovery phrase** stays the only general recovery. An account that loses both secrets loses its chat history
  and its vault, and keeps its files.

### Revocation

| Resource | When a holder is removed | Cost |
| --- | --- | --- |
| Chat channel | The next member online makes the next key version and grants it to those remaining (shipped) | One small key per member |
| Vault | Nobody else holds it. A handover grant, if built, is revoked by giving the vault a new key | Every item re-encrypted once; a vault is small |
| Account identity | A new identity deletes the grants to the old one, and holders refill them (shipped) | One grant per channel version |
| Files | No key changes. The access row is removed | None |
| Device key | Replaced by rewriting each drive's wrapped volume key | One header per drive |

Lazy rotation of a file tree, which the issue expected to be needed, is not: no person holds a file key, so removing
a person never requires one to change. Rotation never takes back what a removed holder already copied, for chat as
for anything else.

One gap is real today: **the vault key cannot be replaced.** Changing the password re-wraps the same key, so someone
who once had both an old password and a copy of the database can open items written later if they get a newer copy. A
vault key rotation, which re-encrypts the items and commits a manifest with the new key fingerprint, is the fix, and
it is built only with the household waiting-period handover ([answer 4](#the-owners-answers)). The manifest already
expects the fingerprint to change (#5355).

### Backups

- **Wrapped keys and grants travel in the database.** `user_chat_keys`, `vault_keys`, `chat_channel_keys` and
  `chat_key_grants` are tables like any other, so a snapshot's database dump carries them, sealed, and the Backup
  Key that opens the drive opens none of them ([Backup](../architecture/backup.md)).
- **A restored wrap opens with the secret of its day.** A vault restored from a snapshot opens with the password
  the account had when the snapshot was taken, and the restore never brings old sign-in credentials back with it.
  That is shipped and is the rule for any wrapped key.
- **The device key is never in a backup.** A replacement Quark makes its own.
- **An older Quark and a newer backup.** The Quark treats every wrap, grant and item as bytes with a size limit, so
  there is no key format for it to misread. It decides by schema version: a dump from a newer migration is refused
  whole, with a message to update, and nothing is written
  ([Opening a backup drive on a replacement Quark](backup-drive-restore.md)).
- **An older app and newer keys.** Every wrapped or sealed thing carries a label of its scheme: `kdf_params.alg` on
  a wrap, `formatVersion` on a vault item, a fixed length and a `format` marker on a grant. An app that does not know
  a label leaves the bytes alone, shows "update the app", and never overwrites or deletes them. The grant delete that
  requires `?format=2` (#5244) is the pattern. Every new resource follows it from its first version.

### Migration

There is no data migration in the account tree. The single household vault was dropped, not moved, and chat's keys
are already the account's. See [the migration path](#migration-path) for what does change.

## Threat model in plain words

### Who we are defending against

- **Someone holding a drive, a backup, or the whole Quark, switched off.**
- **Another person in the house,** an admin included, reading the database or the disk.
- **A Quark that has been tampered with** and lies to the apps.

### What each tree protects

| Against | Account tree (chat, vault) | Device tree (files) |
| --- | --- | --- |
| A stolen backup drive | Protected twice: restic, then the account's own wrap | Protected by restic and the Backup Key (shipped) |
| A data drive pulled from the Quark, or thrown away | Protected | Protected once files are encrypted at rest |
| The whole Quark stolen | Protected | Not protected by default, since the Quark unlocks itself |
| Another admin with the database | Protected | Not protected. Access rules and the audit log apply |
| A tampered Quark, native app | Protected, apart from the limits below | Not protected. The Quark reads files by design |

### Honest limits

- **One password opens chat and the vault.** Two-factor sign-in does not help against someone who has the database,
  because the wraps are opened by the password alone. A long password, and a 16-word phrase in place of an old
  six-word one, are the defense.
- **The web app comes from the Quark.** A tampered Quark can serve a page that sends the password. Only the native
  apps and the browser extension are outside its reach.
- **A public key the Quark swapped before anyone compared safety numbers** receives grants meant for someone else.
  This is why a grant of a vault must require a verified number.
- **An unlocked device.** Phones and desktops keep the open identity in the platform keystore while signed in, and
  the vault key too when biometric unlock is on. Whoever can use the unlocked app can read both.
- **The device key is in the Quark's memory while it runs.** Encryption at rest does nothing against someone with a
  shell on a running Quark, or against the Quark's own software.
- **Device passwords and app passwords** (WebDAV, OPDS, OpenSubsonic) sign in to things the Quark can read. They
  derive no key and open no wrap, and must stay that way.
- **Metadata.** The Quark sees who is in which channel, how many vault items an account has, and sizes and times.

## Migration path

Each step can ship by itself, and none of them changes a route the extension contract pins.

1. **Words (docs only), done in #5657.** "Chat identity" became "account identity" in `docs/chat-security.md` and
   `docs/auth.md`, and [Encryption keys](../architecture/keys.md) holds the hierarchy diagram and the rules. Stored
   names and routes do not move.
2. **Update the dependent issues.** #2625 takes the device tree as its starting point and keeps its own questions:
   where the device key is stored, what is covered, and the move of existing plaintext files. #1913 is closed and
   needs nothing.
3. **Vault key rotation, with the handover.** A new key, every item re-encrypted, the wraps and the manifest replaced
   in one commit. The ticket has to confirm it fits within the existing vault routes, and adds a route only if it does
   not; either way the pinned shapes stay.
4. **The device key, with #2626.** A Quark that upgrades makes a device key and a volume key per drive, then
   encrypts existing files in the background, picking up where it stopped after a restart, with the plaintext
   readable until its ciphertext is verified. That plan belongs to #2625 and #2626; the constraint from here is
   only that it reads no account key.
5. **The first grant outside chat,** if one is built. Whichever feature it is, it also has to move the identity
   routes out from under the Chat app: `/api/v1/chat/keys/*` is mounted with chat (`internal/server/routes.go`), so
   an account with Chat hidden cannot publish or fetch a public key today. Serving the same handlers to every signed-in
   account, at the paths they have now, is enough.

### Follow-up tickets

| Ticket | What | Difficulty |
| --- | --- | --- |
| A (#5657) | Docs: "account identity" wording and a `docs/architecture/` keys page | mechanical: wording and one diagram, no design left |
| B (#2625) | Specify file encryption around the device tree and the restart decision | standard: the constraints are in this document |
| C | Vault key rotation in the app, the extension and native autofill, only with the waiting-period handover | hard: four clients, the manifest, and a failure halfway must not lose a vault |
| D | Serve the identity routes to accounts without the Chat app | standard: one mount and its tests; only when step 5 is wanted |

## The owner's answers

Recorded on [#2625](https://github.com/autobutler-org/quark/issues/2625).

1. **Files are encrypted at rest under the device tree, not end to end.** Server-side search, thumbnails and backups
   keep working. The reasons are under [Where files unwrap](#where-files-unwrap).
2. **A restarted Quark unlocks itself by default.** With no TPM on either board, this protects a drive that leaves the
   house and not a Quark that is stolen whole, and the Storage page has to say so. A home server that stays dark after
   a power cut is the worse failure for this audience. An optional **Stay locked after restart** mode, built as a
   device-key grant, comes later.
3. **No per-account file keys.** The private photo collection and home folders stay access rules under the device key,
   with [Admin access to other accounts](admin-access-to-accounts.md) covering who may read.
4. **Vault key rotation (ticket C) is built only alongside the household waiting-period handover.** Until then the gap
   is documented in [Encryption keys](../architecture/keys.md#known-gap-the-vault-key-does-not-rotate) and
   [Chat security](../chat-security.md#the-vault).
5. **`user_chat_keys` and `/chat/keys/*` keep their names.** Only the words in the documents change.
6. **The list of things the password and phrase wrap stays open.** This differs from the proposal, which asked to
   freeze it. A grant is still the default for a new end-to-end key, because of what each extra wrap costs
   ([Layer 1](#layer-1-account-secrets)).
7. **This document stays in `docs/design/`,** and the architecture page is
   [`docs/architecture/keys.md`](../architecture/keys.md).
