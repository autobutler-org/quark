# Vault rollback, swap, and omission detection

<!-- cspell:ignore generichash outlen unopenable ciphertexts unkeyed strongbox biometry -->

**Status: Partly built** ([#3703](https://github.com/autobutler-org/quark/issues/3703), design for
[#3617](https://github.com/autobutler-org/quark/issues/3617)). [#5355](https://github.com/autobutler-org/quark/pull/5355)
built the server side and the app; the shipped guarantees and their limits are in the vault section of
[`docs/chat-security.md`](../chat-security.md#rollback-swap-and-omission-3617), which follows the code where it
differs from this document. By [build ticket](#follow-up-build-tickets):

| Ticket | State |
| --- | --- |
| 1, threat model in `docs/chat-security.md` | Built (#3617), together with ticket 12's chat-security half |
| 2, count unopenable items | Built (#5355) |
| 3, manifest format and verifier | Built (#5355) in `lib/services/vault_integrity.dart`; shared manifest autofill vectors added to `test/testdata/vault_autofill_vectors.json` (#5486) |
| 4, random per-account ids, manifest columns, staged restore | Built (#5355); `vault_items.id` keeps its identity default for rolling upgrades |
| 5, `GET /vault/state`, `POST /vault/commit`, optional create id | Built (#5355) |
| 6, head pins in the platform keystore | Built (#5355) as `VaultIntegrityPinStore` |
| 7, verify and commit in the app, with the rollback warnings | Built (#5355) |
| 8, browser extension | Not built |
| 9, native autofill checks the manifest | Built (#5486) across `VaultAutofillCache`, `VaultAutofillController`, `VaultAutofillSaveController`, iOS `VaultAutofillReader.swift`, and Android `org.autobutler.vault` |
| 10, refuse legacy item writes | Not built; until then a legacy write clears the vault's manifest |
| 11, item id in the additional data (`formatVersion` 2) | Not built; deferred (Q3) |
| 12, settled guarantees in the docs | Built (#3617): `docs/chat-security.md` and JN-VT-032 to JN-VT-036 in `docs/user-journeys/vault.md` |

#5355 took the recommended answer to each of the [open questions](#open-questions-for-the-owner). For Q4, accepting
a restored or replaced vault asks for confirmation on each device but not for the password again.

## The decision in short

Today Quark's per-account password vault keeps entries confidential from the Quark server, but a client cannot tell
when the server rolls an entry or the whole vault back to an older state, swaps ciphertexts between item IDs, or
silently leaves items out. Sequential global item IDs also let one account infer how many items other household
accounts created.

1. **Authenticate the whole vault list with a MACed binary manifest.** Every write commits an updated manifest — a
   sorted list of every live `(id, itemDigest)` plus the vault key fingerprint, a monotonic counter, and a timestamp —
   authenticated with keyed BLAKE2b (`crypto_generichash`) under a key derived from the account's vault key. The Quark
   stores the manifest opaquely on `vault_keys` and enforces compare-and-swap on the counter.
2. **Keep a per-vault head pin in the platform keystore, surviving sign-out.** Each native device stores the last
   verified `(keyFp, counter, headHash, writtenAtMillis)` (65 bytes, non-secret) in a device-only, non-biometric slot
   on the platform keystore (extending #5291's `org.autobutler/vault_keystore` channel on iOS and Android, and using
   `flutter_secure_storage` on desktop). Keeping it across sign-out and `401 Unauthorized` prevents a malicious Quark
   from wiping rollback memory by revoking the user's session.
3. **Add atomic routes and random per-account IDs without changing the extension contract.** Two strictly additive
   routes (`GET /api/v1/vault/state` and `POST /api/v1/vault/commit`) carry the manifest and apply edits in one
   PostgreSQL transaction. New item IDs become random safe integers below `2^53` under a composite primary key
   `(user_id, id)`. Every login and vault API shape pinned by `internal/server/extension_contract_test.go` stays
   unchanged.
4. **Tell the person plainly what changed, and never accept silently.** When a vault looks older than what this device
   last saw, the app says *"Your vault looks older than it was"* with the date inside the manifest, lets the person
   read and copy their entries rather than locking them out, pauses writes and autofill, and lowers the local pin only
   when the person confirms **Keep this version**. Unopenable items are counted instead of silently skipped.
5. **Handle restores, multiple devices, and reinstalled phones honestly.** Backup restores trigger the rollback prompt
   with the backup date; multi-device edits advance monotonically and retry on `409` concurrency conflicts; a
   reinstalled phone starts fresh under Trust On First Use (catching swaps, drops, and tampering immediately, and whole-
   vault rollbacks after its first verified sync).

## What we kept and changed from PR #3827

Earlier closed PR [#3827](https://github.com/autobutler-org/quark/pull/3827) proposed
`docs/design/vault-integrity.md` (its body was copied into `#3703`). This design builds on that proposal and updates
it to match `origin/main` and close two security gaps we found on review.

| Area | What PR #3827 proposed | What this design keeps or changes |
| --- | --- | --- |
| **Manifest construction** | Flat binary manifest sorted by `id`, keyed BLAKE2b MAC under a `vaultKey`-derived key, `keyFp`, monotonic `counter`, `writtenAtMillis`. | **Kept** the flat binary MACed manifest, `keyFp`, monotonic `counter`, and `writtenAtMillis`. **Changed** `itemDigest` to add an explicit domain separator (`quark-vault-item-digest-v1`) and length-prefix `nonce` and `ciphertext` (`be32`), and added a domain-separated `headHash` (`quark-vault-head-v1`) so there is no field-boundary ambiguity for any future format version. |
| **Where the client stores its head pin** | Plain local app storage, wiped at sign-out. | **Changed.** Stored in the **platform keystore** (non-biometric, device-only, excluded from cloud backups), extending #5291's `org.autobutler/vault_keystore` channel and `acct_<sha256(...)>` keying on iOS/Android. **Crucially, the pin now survives sign-out and `401 Unauthorized`** (matching #2784's keyed-account pin) so a malicious Quark cannot defeat rollback detection simply by revoking the device's session token. |
| **Database engine and backend layout** | Dual SQLite + PostgreSQL migrations, `pkg/util/vaultutil/`, `internal/server/api/v0/vault/`, and SQLite `vault_items_backup.db` (`VaultItemsBackupVersion` 2). | **Changed to match `origin/main`.** Quark is now PostgreSQL-only (`internal/db/migrations/`, highest `109`), backend vault logic and handlers live together in `internal/vault/`, and vault backup/restore uses staged `pg_restore` from `postgres_backup.dump` (`pkg/backup/vault_restore.go`) — which loads pre-migration dumps with NULL manifest columns automatically without a backup format bump. |
| **Biometric keystore & native autofill state** | Referenced `ios/QuarkVaultCrypto`, `org.autobutler.vaultcrypto`, `vault_cache_controller.dart`, and `test/fixtures/vault_vectors.json` as already present. | **Changed to match `origin/main`.** Only #5291 (`#3595` biometric unlock, `VaultKeystoreChannel`, `AccountCrypto.vaultKeyFingerprint`) has merged. The ciphertext cache (#3596), shared test vectors (#3597), iOS Credential Provider (#3598), and Android `AutofillService` (#3600) are still pending; this doc anchors to #5291 and defines how those upcoming slices read the manifest and keystore head pin. |
| **Passkeys & `ETag`/`If-Match` (#3206)** | Predated passkey support and item `ETag`/`If-Match` headers. | **Added.** Preserves `ETag`/`If-Match` on `PUT /vault/items/:id` and explains how `POST /vault/commit`'s `expectedCounter` subsumes item-level compare-and-set cleanly for passkey updates. |
| **Atomic routes & legacy write refusal** | `GET /vault/state`, `POST /vault/commit`, and `409` when refusing old-route writes after transition. | **Kept** both routes and the staged rollout. **Changed** `GET /vault/state` to return `404` when an account has no vault (never confusing "no vault" with "pre-manifest vault"), and recommends **`426 Upgrade Required`** (matching Quark's `ErrAppTooOld` convention in `extension_contract_test.go`) when refusing old-route writes on a manifest-bearing vault after the extension ships commit support. |
| **Random per-account IDs & AD v2** | Random IDs `< 2^53`, PK `(user_id, id)`, keep existing IDs, defer AD v2 (`formatVersion: 2`). | **Kept** as proposed. |
| **Failure UX & silent skip fix** | Warn-and-show recommended, plain language, separate early ticket for unopenable items. | **Kept**, expanded with concrete multi-device, restore, and reinstall flows, explicit allowed user actions while warned, and sized build tickets mapped to current paths. |

## Context: what exists on `origin/main`

All references below are verified against `origin/main`:

- **Account key hierarchy (#2633, resolved for the vault in #3456 / #3457):** `AccountCrypto`
  (`lib/services/account_crypto.dart:41-106`) runs Argon2id13 once over the login password (or recovery phrase) and
  splits the result via HKDF-SHA256 into `auth`, `chat-wrap`, and `vault-wrap` (and `recovery-*`). There is no
  separate vault master password and no admin recovery. Each account's vault key is a random 32-byte
  XChaCha20-Poly1305 key wrapped under `vaultWrapKey` and optionally `phraseVaultKey`.
- **Item encryption:** `AccountCrypto.encryptVaultItem` (`lib/services/account_crypto.dart:257-293`) seals each item
  with XChaCha20-Poly1305, a fresh 24-byte random nonce, and additional data
  `utf8("quark-vault-item-v1") || 0x00 || formatVersion` (1 byte). Entries reference their folder by item ID inside
  plaintext (`VaultItemData.folderId`, `lib/models/vault_item.dart`), and passkeys live inside Plaintext Layout 1
  (`docs/architecture/vault-passkeys.md`).
- **Vault key fingerprint & platform keystore (#5291 / #3595):** `AccountCrypto.vaultKeyFingerprint`
  (`lib/services/account_crypto.dart:226-231`) computes a 16-byte keyed BLAKE2b-128 fingerprint over
  `"quark-vault-key-fingerprint-v1"`. `VaultBiometricKeystore` (`lib/services/vault_biometric_keystore*.dart`) talks
  over `org.autobutler/vault_keystore` to `ios/Runner/VaultKeystoreChannel.swift` (iOS Keychain with
  `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` + `.biometryCurrentSet` + a `UserDefaults` fresh-install wipe
  marker) and `android/app/src/main/kotlin/org/autobutler/VaultKeystoreChannel.kt` + `VaultKeyFile.kt` (AES-256-GCM in
  hardware-backed `AndroidKeyStore` over files in `noBackupFilesDir`, API 29+). Accounts are keyed by the opaque hash
  `acct_<hex(sha256(normalizedHost + "\0" + username))>`.
- **Native autofill design (#3633 / #3706):** Native autofill runs libsodium natively with no Flutter engine, unlocks
  the cached vault key behind biometrics, and reads an app-refreshed local ciphertext cache (`#3596`), pinned to Dart
  by shared test vectors (`#3597`). Those slices (`#3596`–`#3603`) have not merged yet.
- **Backend storage and routes (`internal/vault/`):** PostgreSQL tables `vault_keys` and `vault_items`
  (`internal/db/migrations/037_per_account_vault.up.sql`). `vault_items.id` is
  `BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY` — one global sequence shared across every account.
  `ListVaultItems` (`sql/queries/vault.sql:55-62`) orders by `id`. `GET/POST/PUT /api/v1/vault/items[/:id]` emit strong
  `ETag` headers and `PUT` honors optional `If-Match` (`412 Precondition Failed`, `#3206`). Every change publishes
  `eventbus.EventVaultChanged` (`pkg/util/eventbus/eventbus.go:75`, `:499`) only to the owner's sessions.
- **Backup and restore (`pkg/backup/vault_restore.go`, `docs/architecture/backup.md`, `JN-VT-019`):** Snapshot backups
  archive a full custom-format `pg_dump` (`postgres_backup.dump`) inside an encrypted restic repository. Vault restore
  stages `users`, `vault_keys`, and `vault_items` into an ephemeral PostgreSQL schema, validates rows with
  `vault.ValidateKey` and `vault.ValidateItem`, refuses to overwrite non-empty vaults, and copies rows preserving item
  IDs while remapping `user_id` by exact username. `quark bundle` (`docs/architecture/bundle.md`) moves the full
  PostgreSQL dump to a new install. When restored onto new hardware where the auth salt changed,
  `VaultController._unlockRestored` (`lib/controllers/vault_controller.dart:1115-1166`) unwraps with the backup
  password and re-wraps under the new sign-in password.
- **Silent skipping today:** `VaultController._fetchItems` (`lib/controllers/vault_controller.dart:965-999`) silently
  skips items whose `formatVersion != 1` or that fail to decrypt, logging only via `debugPrint`.
- **Client-side pin precedent (#2784):** `AppSettings.recordKeyedAccount` (`lib/services/app_settings.dart:1199-1223`)
  pins keyed auth and recovery per `(host, username)` across sign-out so a compromised Quark cannot downgrade a device
  by forcing a sign-out.

## Threat model in plain words

### Who we are defending against

A **compromised or malicious Quark**: the running server process, someone with write access to its PostgreSQL database
or a copied disk, or an admin who restores an older database snapshot (intentionally or by mistake).

### What a bad Quark can do today that this design closes

Because each item's encryption does not bind its ID or version and nothing authenticates the list of items as a whole,
a Quark can manipulate stored rows and the app will decrypt and display them as if nothing happened:

| Attack | What the person sees today | Real-world harm |
| --- | --- | --- |
| **Roll back one item** (serve an older ciphertext for the same ID) | The superseded password, note, passkey, or TOTP secret, shown as current | A password the person changed after a breach comes back and gets filled by autofill; a deleted entry reappears. |
| **Swap two items' ciphertexts** between IDs | Both entries appear, under each other's IDs | Entries end up in the wrong folder (`folderId` names an item ID), and editing one entry silently overwrites the other's row. |
| **Drop an item** (leave a row out of the list) | Nothing — the entry simply vanishes | The person thinks their login is lost, creates a duplicate, or gets locked out of an account. |
| **Duplicate an item** under a second ID | The same entry appears twice | Confusion; editing one copy leaves the stale copy behind. |
| **Roll back the whole vault** to an older consistent snapshot | An older version of the entire vault, shown as current | All of the above at once — rotated passwords revert, newly saved logins vanish. |
| **Leak other accounts' activity through item IDs** | Any account sees gaps between its own sequential IDs | One household member can tell how many vault entries other accounts created, and roughly when. |

Today `VaultController._fetchItems` also silently hides any item that fails to decrypt, so a corrupted or mismatched
row disappears with no notice at all.

### What a bad Quark already cannot do (and this design relies on)

- **Read or forge an item:** it does not hold the account's random 32-byte `vaultKey`.
- **Copy another account's item into your vault:** every account has its own random `vaultKey`, so another account's
  ciphertext fails XChaCha20-Poly1305 authentication. Account binding is already enforced by the key.
- **Replace your vault key with one of its own:** it cannot produce a valid wrap under `vaultWrapKey` without knowing
  your login password (or recovery phrase). It *can*, however, replay a previously deleted vault of yours that was
  wrapped under the same password — which our `keyFp` check below catches.

### What stays outside this threat model (honest limits)

- **The web app is served by the Quark.** In a browser, the Quark serves the JavaScript that runs every check
  (`docs/chat-security.md`, "The web app comes from the Quark"). The web app still runs these checks to catch honest
  bugs and out-of-band database restores, but real protection against a malicious Quark applies only to clients whose
  code the Quark does not serve: the iOS, Android, macOS, Linux, and Windows apps, and the browser extension.
- **Denial of service.** A malicious Quark can always refuse requests or erase the database.
- **Metadata.** The Quark must store rows, so it still sees how many items an account has, their ciphertext sizes, and
  when commits happen.
- **A compromised client holding `vaultKey`.** Any device holding the unwrapped vault key can write arbitrary valid
  manifests.
- **First sync on a brand-new or reinstalled device (TOFU).** A device with no prior local pin checks that the served
  manifest and items agree with each other, but cannot tell that the whole snapshot is the newest ever written.
- **Permanent split-view forks.** If a malicious Quark shows Device A one independent history and Device B another and
  never lets either see the other's commits, neither device alone can tell. As soon as either device sees a conflicting
  commit at the same counter (or an older counter), it is caught.

## Decision 1: the vault manifest

### Options considered

| Option | For | Against |
| --- | --- | --- |
| **A. Per-item version counter in AEAD additional data** | Each item carries its own version. | Detects nothing on its own without a trusted list of current versions; cannot detect dropped items; requires a breaking `formatVersion` bump and re-encryption of every existing item. |
| **B. Flat binary manifest, MACed under a vault-derived key** *(recommended)* | Catches rollback, swap, drop, and duplicate in one check. Touches no existing item ciphertexts, so existing decryption stays intact. Vaults are small (dozens to a few thousand items) and clients already fetch the whole list, so hashing every item takes a few milliseconds. | Every write rewrites the manifest, requiring compare-and-swap on the server. Legacy clients that write via old routes leave the manifest stale until refused. |
| **C. Merkle tree over items** | Allows verifying one item with an `O(log n)` proof. | No Quark client fetches or verifies a single item in isolation — the app, browser extension, and autofill cache all sync the full list. Adds tree complexity across four languages for zero gain. |
| **D. Signed hash chain (each manifest embeds previous manifest hash)** | Lets a device prove ancestry across skipped counters if every intermediate manifest is replayed. | Requires the Quark to store and serve unbounded manifest history; still does not stop a malicious Quark from permanently partitioning two devices into separate chains without out-of-band comparison. |

**Recommendation: Option B.** A per-item digest over `(id, formatVersion, nonce, ciphertext)` already rejects any
reverted ciphertext without adding a separate per-item version counter.

**Why a MAC instead of an Ed25519 signature?** Every account's vault is single-owner: every authorized verifier already
holds `vaultKey` and can also write. A signature would require generating, storing, and migrating an extra Ed25519
keypair in `vault_keys` without providing any security property a keyed BLAKE2b MAC does not already provide. If
read-only shared vaults are ever added in the future, a `v2` manifest can introduce asymmetric signing then.

### Binary construction

Every primitive uses libsodium's BLAKE2b (`crypto_generichash`), already linked by Dart (`sodium_sumo`), the browser
extension (`libsodium-wrappers`), and planned native autofill (`#3597`):

```text
keyFp       = BLAKE2b-128(key = vaultKey, message = utf8("quark-vault-key-fingerprint-v1"))   // 16 bytes (already in AccountCrypto)
manifestKey = BLAKE2b-256(key = vaultKey, message = utf8("quark-vault-manifest-key-v1"))      // 32 bytes

itemDigest  = BLAKE2b-256(
  message = utf8("quark-vault-item-digest-v1") || 0x00
         || be64(id)
         || be32(formatVersion)
         || be32(len(nonce)) || nonce
         || be32(len(ciphertext)) || ciphertext
)                                                                                             // 32 bytes

body = utf8("quark-vault-manifest-v1") || 0x00   // 24 bytes
    || keyFp                                     // 16 bytes
    || be64(counter)                             // 8 bytes (unsigned; 1 for first manifest, +1 per commit)
    || be64(writtenAtMillis)                     // 8 bytes (UTC epoch ms from writer's clock; display copy only)
    || be32(n)                                   // 4 bytes (number of live items)
    || n * (be64(id) || itemDigest)              // n * 40 bytes, strictly ascending by id (unique, sorted)

mac      = BLAKE2b-256(key = manifestKey, message = body)                                     // 32 bytes
manifest = body || mac                                                                        // 92 + 40*n bytes

headHash = BLAKE2b-256(message = utf8("quark-vault-head-v1") || 0x00 || manifest)             // 32 bytes
```

Design properties:

- **Canonical binary layout, not JSON:** eliminates canonicalization drift across Dart, Swift, Kotlin, and TypeScript.
- **Length-prefixed, domain-separated `itemDigest`:** binding `be64(id)` inside `itemDigest` catches ciphertext swaps
  between IDs without changing item AEAD additional data, and length-prefixing `nonce` and `ciphertext` guarantees an
  unambiguous encoding even if a future `formatVersion` uses a different nonce length.
- **`keyFp` inside the MAC:** reuses `AccountCrypto.vaultKeyFingerprint` from `#5291`, binding every manifest to one
  specific vault key so a manifest from a deleted vault never verifies against a replacement vault.
- **Unencrypted by design:** the manifest reveals only item IDs, item count, and opaque hashes — nothing the Quark does
  not already see on `vault_items`.
- **Small footprint:** 92 bytes fixed overhead + 40 bytes per item (~20 KiB for 500 items, ~100 KiB for 2,500 items).
  The server enforces `MaxManifestBytes = 1 << 20` (1 MiB, covering > 26,000 items).

### Verification algorithm

Whenever an unlocked client loads `GET /api/v1/vault/state` (on unlock, manual reload, `vault_changed`, or `resync`):

1. **Check presence:** if `manifest` is `null` and the client has a stored head pin for this account, flag a
   **rollback / stripped manifest** (unless the client is still in the pre-enforcement rollout window before Ticket 10).
   If `manifest` is `null` and no head pin exists yet, this is a pre-manifest vault: the client builds and commits the
   initial manifest (`counter = 1`, `expectedCounter = 0`).
2. **Parse and verify MAC:** verify exact byte length (`92 + 40 * n`), header prefix `"quark-vault-manifest-v1\0"`,
   `counter >= 1`, strictly ascending unique IDs, constant-time MAC check under `manifestKey`, and `keyFp` equal to the
   open vault key's `AccountCrypto.vaultKeyFingerprint`. Any failure here is **tampering**.
3. **Compare served items against manifest:** recompute `itemDigest` for every returned item and diff against the
   manifest's `(id, itemDigest)` map:
   - ID in manifest but absent from `items` -> **dropped item**
   - ID in `items` but absent from manifest -> **unexpected / duplicated item**
   - ID present in both with different digest -> **altered, swapped, or rolled-back item**
   - Also check that the server's plaintext `counter` field matches the `counter` inside the MAC.
4. **Compare against the local keystore head pin** (if one exists for this account):
   - `pin.keyFp != keyFp` -> **vault replaced** (different vault key than this device last trusted)
   - `counter < pin.counter` -> **whole-vault rollback**
   - `counter == pin.counter && headHash != pin.headHash` -> **same-version conflict / fork**
   - `counter > pin.counter` (or `counter == pin.counter && headHash == pin.headHash`) -> **valid**
5. **Update the local head pin only if every check passed.** A failed check never lowers or overwrites the stored pin.

## Decision 2: what the client stores in the platform keystore

### What is stored

Per `(host, username)`, the client stores one fixed 65-byte **vault head pin**:

```text
byte 0:       version = 1
bytes 1..16:  keyFp           (16 bytes, keyed BLAKE2b-128 of vaultKey)
bytes 17..24: counter         (be64, highest verified manifest counter)
bytes 25..56: headHash        (32 bytes, BLAKE2b-256 of that verified manifest)
bytes 57..64: writtenAtMillis (be64, UTC epoch ms from that manifest, for copy)
```

- **Keyed identically to `#5291`:** `accountKey = "acct_" + hex(sha256(normalizedHost + "\0" + username))` using
  `AppSettings.activeHost` (not `apiBaseUrl`), so switching between home Wi-Fi and remote access hits the same pin
  while keeping multiple Quarks and multiple household accounts strictly isolated.
- **No sensitive plaintext:** contains zero usernames, passwords, item titles, or item counts.

### Where it lives on each platform

A crucial distinction from `#5291`'s cached biometric vault key: biometric unlock is **opt-in**, requires a biometric
prompt, and is wiped whenever Face ID or fingerprint enrollment changes. Rollback detection must protect **every**
user — including people who never enable biometric unlock or who re-enroll a finger — and must update silently after
every verified sync or commit without popping a biometric sheet.

Therefore the head pin lives in a **non-biometric, device-only keystore slot** alongside `#5291`:

| Platform | Storage location | Protection & backup behavior |
| --- | --- | --- |
| **iOS** | Keychain generic-password item via `VaultKeystoreChannel.swift` (`org.autobutler/vault_keystore`), service `org.autobutler.quark.vault_head`, account `accountKey`. | `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — no `.biometryCurrentSet` ACL (no prompt, survives Face ID/Touch ID changes); `ThisDeviceOnly` keeps it out of iCloud Keychain and device backups. Wiped on fresh install by the existing `UserDefaults` install marker in `VaultKeystoreChannel.swift:120-126`. Future iOS autofill extension (`#3598`) reads it via the shared Keychain access group `$(AppIdentifierPrefix)org.autobutler.quark`. |
| **Android** | `<noBackupFilesDir>/vault-head/<accountKey>.bin` via `VaultKeystoreChannel.kt` (`VaultHeadFile.kt`). | AES-256-GCM wrapped under a dedicated non-biometric `AndroidKeyStore` key (`quark_vault_head_v1`, `setUserAuthenticationRequired(false)`), with `accountKey` bound as AAD so files cannot be swapped across accounts. Uses StrongBox/TEE when available and works on all supported Android versions (`minSdk = 24`, unlike biometric unlock's API 29 floor). `noBackupFilesDir` excludes it from Android Auto Backup and uninstall wipes it. Future Android `AutofillService` (`#3600`) reads it directly with no Flutter engine. |
| **macOS / Windows / Linux desktop** | Platform keystore via `flutter_secure_storage` (already a dependency used by `AppSettings`, `ChatIdentityCache`, `ChatSearchStorage`), key `vault_head_<accountKey>`. | Keychain / Credential Locker / libsecret. On headless Linux desktops with no keyring, falls back to an atomic `.tmp`-then-rename file in `getApplicationSupportDirectory()` (matching `ChatSearchIndexController`). |
| **Browser extension** | `chrome.storage.local` / `browser.storage.local`, key `vault_head_<accountKey>`. | Device-local (never `storage.sync`) and isolated in the extension origin outside the Quark's control. |
| **Web app** | `localStorage`, key `vault_head_<accountKey>`. | Best-effort only (catches honest server bugs and out-of-band DB restores; not a defense against a malicious Quark serving the web JS). |

### Lifecycle: why the head pin must survive sign-out

Unlike `#5291`'s cached biometric vault key (which is a secret and *must* be deleted on sign-out), **the head pin must
survive sign-out and `401 Unauthorized` session expiry**:

- **Closing the 401-wipe bypass:** When a Quark returns `401 Unauthorized`, `AuthService._forgetLocalSession()`
  (`lib/services/auth_service.dart:1822-1826`) signs the device out. If sign-out wiped the head pin, a malicious Quark
  could trivially bypass rollback detection by invalidating the session token, waiting for the user to sign back in,
  and serving an arbitrarily old vault to a "clean" device. Keeping the pin across sign-out follows the exact precedent
  of `#2784`'s keyed-account pin (`AppSettings.recordKeyedAccount`).
- **Safe on shared devices:** Because the key is `acct_<sha256(...)>` and the 65-byte value holds only opaque hashes
  and a counter, another household member signing into the same tablet sees nothing of the first person's pin.
- **When the head pin IS deleted:**
  1. Removing that Quark host in Settings (`AppSettings.removeHost`), wiping all pins for that host.
  2. Deleting the account (`DELETE /api/v1/auth/account`).
  3. Uninstalling and reinstalling the app (iOS install marker; Android app uninstall).
  4. Explicitly accepting a replacement vault or restored version (which overwrites the pin with the accepted head).

## Decision 3: atomic commits, random per-account IDs, and API compatibility

### Atomic writes (`GET /vault/state` and `POST /vault/commit`)

Today's item routes write one row per request, whereas the manifest must move atomically with every change.

| Option | For | Against |
| --- | --- | --- |
| **A. Write item, then `PUT /vault/manifest`** | Leaves item routes untouched. | Two HTTP requests; any crash or network drop in between produces a real mismatch that looks like tampering, and concurrent writers race. |
| **B. Optional `manifest` field on `POST`, `PUT`, `DELETE /vault/items`** | One request for single edits. | `DELETE` with a JSON body is non-standard and dropped by some proxies; bulk imports still need one request per item. |
| **C. New `GET /api/v1/vault/state` and `POST /api/v1/vault/commit`** *(recommended)* | One PostgreSQL transaction for reads and one for writes (including batched imports and folder+entry creates). Single compare-and-swap point. Leaves every existing extension route untouched. | Checking clients adopt the two new routes. |

**Recommendation: Option C.**

```http
GET /api/v1/vault/state
```

Runs inside one read transaction (`REPEATABLE READ` or single snapshot) reading `vault_keys` and `vault_items` for the
caller's `user_id`:

- **`404 Not Found`** (`ErrKeyNotFound`) if the account has no vault yet (so a missing vault is never mistaken for a
  pre-manifest vault).
- **`200 OK`**:
  ```json
  {
    "counter": 5,
    "manifest": "<base64>" | null,
    "items": [
      {
        "id": 812345678901234,
        "ciphertext": "<base64>",
        "nonce": "<base64>",
        "formatVersion": 1,
        "createdAt": "2026-12-23T12:00:00Z",
        "updatedAt": "2026-12-23T12:00:00Z"
      }
    ]
  }
  ```

```http
POST /api/v1/vault/commit
```

Request body (bounded, e.g. 16 MiB cap and max 250 operations per commit so large imports commit in batches):

```json
{
  "expectedCounter": 5,
  "manifest": "<base64>",
  "put": [
    {
      "id": 812345678901234,
      "ciphertext": "<base64>",
      "nonce": "<base64>",
      "formatVersion": 1
    }
  ],
  "delete": [17, 42]
}
```

Server transaction behavior in `internal/vault/vault.go`:

1. Lock the caller's `vault_keys` row (`SELECT manifest_counter FROM vault_keys WHERE user_id = $1 FOR UPDATE`). If no
   row exists, return `409 Conflict` (`ErrKeyNotFound`, matching `POST /vault/items`).
2. Check `manifest_counter == expectedCounter`. On mismatch, roll back and return `409 Conflict` with
   `{"error": "vault changed on another device", "counter": <current>}` — writing nothing.
3. Validate `manifest` (`len > 0 && len <= MaxManifestBytes`), validate every `put` item with `ValidateItem` and
   `1 <= id < 2^53`, and reject duplicate IDs across `put` and `delete`.
4. Upsert every `put` row for `(user_id, id)` (`INSERT ... ON CONFLICT (user_id, id) DO UPDATE SET ciphertext = ...,
   nonce = ..., format_version = ..., updated_at = NOW()`), delete every `delete` ID for `user_id`, and update
   `vault_keys` with `manifest = $manifest, manifest_counter = expectedCounter + 1, updated_at = NOW()`.
5. Commit, publish one `vault_changed` event (`ItemID` set when exactly one item changed, `0` otherwise), and return
   `200 OK` with `{"counter": expectedCounter + 1}`.

The Quark never parses or verifies the manifest's MAC; `manifest_counter` on `vault_keys` is purely a plaintext CAS
guard, and clients trust only the `counter` authenticated inside the MAC.

### Random per-account item IDs (closing global ID leakage)

Today `vault_items.id` is `BIGINT GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY`
(`internal/db/migrations/037_per_account_vault.up.sql:18`). Any account sees gaps created by other accounts.

| Option | For | Against |
| --- | --- | --- |
| **A. Per-account sequence, PK `(user_id, id)`** | Small integers. | Server still assigns the ID after insert, which prevents client-side manifest construction before a one-request commit. |
| **B. Random integers in `[1, 2^53 - 1]`, PK `(user_id, id)`** *(recommended)* | Leaks nothing about any account's activity. Stays a positive JSON number exact in JavaScript and Dart Web (`Number.MAX_SAFE_INTEGER = 2^53 - 1`), so the browser extension needs zero changes. Clients can draw IDs locally before encrypting and committing a manifest in one request. Per-account PK means collisions are scoped to one account only (at 10,000 items, collision probability is `< 10^-11`). | No implicit creation order in `id`, so `ListVaultItems` changes to `ORDER BY created_at, id`. |
| **C. Random UUID string IDs** | Standard for client-generated IDs. | Breaks `internal/server/extension_contract_test.go`, which pins `id` as a JSON number (`expectNumber`). |

**Recommendation: Option B.**

- **PostgreSQL migration** (single migration pair in `internal/db/migrations/`, numbered above `109`):
  - On `vault_keys`: add `manifest BYTEA` and `manifest_counter BIGINT NOT NULL DEFAULT 0`, with
    `CHECK ((manifest IS NULL) = (manifest_counter = 0))`.
  - On `vault_items`: drop the `GENERATED BY DEFAULT AS IDENTITY` default and replace `PRIMARY KEY (id)` with
    `PRIMARY KEY (user_id, id)`. Existing rows keep their existing IDs untouched.
  - Down migration: drops `manifest` and `manifest_counter`, and restores `PRIMARY KEY (id)` with identity sequence
    (failing cleanly if two accounts already share an identical `id`, which it checks first).
- **Existing IDs are kept.** Renumbering existing rows would invalidate every `VaultItemData.folderId` stored inside
  ciphertext the Quark cannot open. Old IDs stop leaking new activity as soon as random IDs ship. (**Owner call Q10**
  if client-driven renumbering is wanted later.)
- **`POST /api/v1/vault/items`** accepts an optional `id` (`*int64`). When omitted (as the browser extension does
  today), the server generates a cryptographically random ID in `[1, 2^53 - 1]` via `crypto/rand` (retrying on
  same-account collision). When supplied, an out-of-range ID is `400` and a same-account collision is `409`.
- **Clients draw IDs** using `sodium.randombytes` (53 random bits, rejecting 0) when creating items via
  `POST /api/v1/vault/commit`, retrying if a commit collides.

### Staying 100% compatible with `internal/server/extension_contract_test.go`

`TestExtensionContract` (`internal/server/extension_contract_test.go`) pins every login and vault API shape used by
`autobutler-org/quark-browser-extensions`. This design keeps **every pinned route, JSON shape, status code, and header
untouched**:

| Pinned surface in `extension_contract_test.go` | Compatibility guarantee |
| --- | --- |
| `GET /api/v1/auth/salt`, `POST /api/v1/auth/login`, `POST /api/v1/auth/logout` | **Untouched.** No auth route, field, or status code changes. |
| `GET /api/v1/vault/key`, `PUT /api/v1/vault/key` | **Untouched.** `manifest` and `manifest_counter` live in `vault_keys` in PostgreSQL but are **not** added to `vault.Key`'s JSON response; they are served only by `GET /api/v1/vault/state`. `expectKey` passes unchanged. |
| `DELETE /api/v1/vault` | **Untouched.** Deletes `vault_items` and `vault_keys` (including manifest columns) in one transaction. |
| `POST /api/v1/vault/items` | **Additive only.** Request gains optional `id`; omitted by the extension, which receives a random numeric `id` in `[1, 2^53 - 1]`. Response keeps exact `Item` JSON, `201 Created`, and `ETag` header. `expectItem` checks `id` is a JSON number and passes unchanged. |
| `GET /api/v1/vault/items` | **Untouched.** Stays a bare JSON array `[]Item`, `200 OK`, ordered by `created_at, id`. |
| `GET/PUT/DELETE /api/v1/vault/items/:id` | **Untouched.** Exact shapes, `200`/`204`/`404`/`412`, `ETag`/`If-Match` (`#3206`), and cross-account `404` isolation preserved. |
| CORS preflight (`OPTIONS /api/v1/vault/items`) & Vault app-grant `403` | **Untouched.** New `/vault/state` and `/vault/commit` routes inherit the same auth middleware, Vault app-grant gate, and CORS policy. |
| **Legacy write refusal (Ticket 10, after extension updates)** | Applies **only** to vaults that already have a manifest (`manifest_counter > 0`). In `TestExtensionContract`, the existing flow creates a fresh vault (`manifest_counter == 0`) and never calls `POST /vault/commit`, so every existing assertion continues to pass unchanged; Ticket 10 adds a separate sub-case verifying that a manifest-bearing vault refuses legacy writes with `426 Upgrade Required` (or `409`, see Q2). |

### Working alongside passkeys and `ETag`/`If-Match` (#3206)

Passkeys live inside Plaintext Layout 1 JSON (`formatVersion: 1`) and need no manifest format changes. For clients that
use `POST /vault/commit`, whole-vault `expectedCounter` compare-and-swap is strictly stronger than per-item `If-Match`:
if two devices update the same passkey (for example incrementing `signCount`) concurrently, the second receives `409`,
re-fetches `GET /vault/state`, verifies the newer manifest, merges its edit, and commits with the new counter. Existing
`PUT /vault/items/:id` keeps its `ETag`/`If-Match` behavior unchanged for unmigrated vaults.

### Transition while older clients still exist

Until the browser extension ships `POST /vault/commit` support (Ticket 8), an older extension writing through
`POST/PUT/DELETE /vault/items[/:id]` would leave `manifest` stale:

1. **Before Ticket 10 (rollout window):** Old-route writes continue to succeed on all vaults. When an old-route write
   lands on a vault that has a manifest, the server resets `manifest = NULL, manifest_counter = 0` (or flags the write
   stale) only during the pre-enforcement window so an old extension never causes false tampering alarms. Because a
   malicious Quark could abuse that transition window, the docs state plainly that full enforcement begins only once
   Ticket 10 turns refusal on.
2. **After Ticket 10 (enforced):** Once `manifest_counter > 0`, `POST/PUT/DELETE /vault/items[/:id]` return
   **`426 Upgrade Required`** (`{"error": "update Quark or the browser extension to save changes to this vault"}`,
   consistent with `ErrAppTooOld` on login). Reads via `GET /vault/items` keep working. **Owner call (Q2):** confirm
   timing and status code (`426` vs `409`).

### Decision 4: binding the item ID into AEAD additional data (`formatVersion: 2`)

Issue `#3617` also suggested binding the item ID into AEAD additional data:
`ad = utf8("quark-vault-item-v2") || 0x00 || formatVersion || be64(id)`.

With the manifest in place, the account is already bound by `vaultKey`, and each item's ID, `formatVersion`, nonce, and
ciphertext are already bound by `itemDigest` inside the MACed manifest. Binding `id` into item AEAD additional data
only adds value if a client ever decrypts an item completely without checking a manifest — which no Quark client does
once this design ships. Meanwhile, bumping `formatVersion` to `2` makes migrated items invisible to every older app and
extension (`vault_controller.dart:976` skips `formatVersion != 1`) until every client supports reading v2 first.

**Recommendation:** Defer `formatVersion: 2` AD binding out of this round. Revisit only if a future client opens items
without verifying the manifest (**Owner call Q3**).

## Real-world scenarios

### 1. Legitimate restores from backup

A backup restore (`pkg/backup/vault_restore.go`, `JN-VT-019`, or `quark bundle import`) is a legitimate rollback, and
devices that saw newer edits **must** notice it so the person knows entries saved after the backup are missing.

- **How backups carry the manifest:** Because `ExportDatabaseDump` runs `pg_dump --format=custom` over the whole
  PostgreSQL database, `vault_keys.manifest` and `vault_keys.manifest_counter` are archived automatically in every new
  snapshot. In `pkg/backup/vault_restore.go`:
  - `applyStagedVaultRestore` copies `manifest` and `manifest_counter` alongside the existing `vault_keys` columns.
  - `invalidStagedVaultAccounts` adds bounds checks on `manifest` (`len <= MaxManifestBytes`,
    `(manifest IS NULL) = (manifest_counter = 0)`).
  - Pre-migration dumps (whose `COPY vault_keys (...)` column list omits `manifest` and `manifest_counter`) load into
    the staging table with `manifest = NULL, manifest_counter = 0` automatically — no backup version bump required.
  - Because `vault_items` drops its identity sequence, `AdvancePostgresIdentities` skips `vault_items` cleanly.
- **Same-Quark restore:** The restored vault has a valid manifest with `counter < pin.counter` (or `manifest == null`
  for a pre-migration dump). Every device that previously synced a higher counter opens the vault, verifies the
  restored manifest's MAC and item digests (so an attacker cannot slip tampered rows inside a restore), and displays
  *"Your vault looks older than it was"* with the date from `writtenAtMillis` inside the MAC.
- **Restore onto new hardware:** If the phone pairs with a new Quark ID, it is a different host/Quark or goes through
  `VaultController._unlockRestored` (`opensWithBackupPassword`). Once unwrapped and re-wrapped under the new sign-in
  password, the client still runs the manifest check against any pin recorded for that host and username.
- **Accepting the restore:** Accepting is an explicit per-device confirmation (**Keep this version**, optionally asking
  for the password again — **Owner call Q4**). On acceptance, the device updates its keystore head pin to the restored
  head (and if the dump was pre-manifest, commits a fresh manifest at `counter = 1`).
- **Why the Quark's own "restored on `<date>`" metadata never skips the check:** A server could record a restore
  timestamp, but a malicious Quark could set that flag too. At most it can inform supporting copy; it never bypasses
  the user's confirmation (**Owner call Q8**).

### 2. Multi-device use

A person typically uses Quark on a phone, a desktop app, and a browser extension against the same Quark.

- **Normal sequential edits:** Phone commits counter `5 -> 6` via `POST /vault/commit` and immediately updates its own
  keystore head pin to `(keyFp, 6, headHash_6, ts_6)`. Quark broadcasts `vault_changed`. Desktop receives the event,
  fetches `GET /vault/state`, verifies MAC and all item digests, sees `6 > 5`, and advances its keystore head pin to
  `6`.
- **Concurrent edits (two devices editing at once):** Both start at counter `5`. Phone commits first (`5 -> 6`).
  Desktop sends `expectedCounter: 5` and gets `409 Conflict` with `{"counter": 6}`. Desktop fetches `GET /vault/state`,
  verifies counter `6` (advancing its pin only if counter `6` verifies cleanly), checks whether the specific entry the
  user edited also changed in counter `6`:
  - If a *different* entry changed, Desktop automatically re-applies its local put/delete on top of counter `6`, builds
    manifest `7`, and retries `POST /vault/commit` (up to 3 retries).
  - If the *same* entry changed, Desktop surfaces the existing conflict copy (*"This entry changed on another device.
    Refresh your vault and try again."*) rather than silently overwriting the other device's edit.
- **Offline device catching up:** Tablet was offline at counter `5` while Phone made ten edits (now counter `15`). When
  Tablet reconnects, `GET /vault/state` returns counter `15` with a valid MAC and matching items. Because `15 > 5`,
  Tablet smoothly advances its pin from `5` to `15` with zero warning.
- **Replacing the vault ("Start over"):** User runs **Start over** (`DELETE /vault` + `PUT /vault/key`) on Phone. That
  generates a brand-new `vaultKey` with a new `keyFp_new`. When Desktop next unlocks, its keystore head pin still names
  `keyFp_old`. Desktop does **not** silently accept `keyFp_new` — because a malicious Quark that saved an older deleted
  vault wrapped under the same password could serve that old vault back! Desktop shows *"Your vault was replaced with a
  different one"*, explains that starting over on another device causes this, and adopts `keyFp_new` only after the
  user confirms **Use this vault** (and clears any stale biometric key per `#5291`).
- **Split-view fork:** If a malicious Quark serves Phone a valid counter-6 manifest `A` and Desktop a different valid
  counter-6 manifest `B`, the moment either device sees the other's counter-6 state it detects
  `counter == pin.counter && headHash != pin.headHash` and raises *"Your vault doesn't match what this device last
  saved"*. If the Quark keeps them permanently partitioned on separate histories, neither device knows without
  comparing out of band (**Owner call Q9**).

### 3. A reinstalled phone, new device, or cleared storage

- **What happens on uninstall / reinstall:** On iOS, `VaultKeystoreChannel.swift`'s `UserDefaults` install marker sees
  a fresh install and deletes both `org.autobutler.quark.vault` (biometric key) and `org.autobutler.quark.vault_head`
  (head pin). On Android, uninstall deletes `noBackupFilesDir` and the `AndroidKeyStore` key. A brand-new phone has no
  pin either.
- **What is still caught on first unlock (immediately):**
  - Bad MAC or forged manifest
  - Wrong `keyFp` inside the manifest
  - Swapped ciphertexts between item IDs
  - Dropped items, extra/duplicated items, or rolled-back individual items whose digest disagrees with the manifest
  - Unopenable items
- **What is NOT caught on first unlock (Trust On First Use):**
  - A whole-vault rollback to an older self-consistent snapshot (older valid manifest + matching older items)
  - A downgrade to a pre-manifest vault (`manifest == null`)
- **After first verified unlock:** The phone writes `(keyFp, counter, headHash, writtenAtMillis)` into its platform
  keystore. Every subsequent unlock, refresh, and autofill check on that phone is now protected against whole-vault
  rollbacks and stripped manifests.
- **First-sync UX:** No warning banner on a clean first sync (recommended, **Owner call Q5**), because alarming every
  person who gets a new phone teaches users to click past warnings.

### 4. Native autofill integration (upcoming `#3596`, `#3598`, `#3600`)

Once the shared ciphertext cache (`#3596`) and native autofill providers (`#3598`, `#3600`) land:

- The cache file carries `"manifest"` and `"counter"` from `GET /api/v1/vault/state` alongside `"items"`. Because the
  cache updates while the vault is locked, the app writes the server's bytes verbatim without verifying yet.
- Whenever the app verifies a list while unlocked, it updates the keystore head pin (`org.autobutler.quark.vault_head`
  on iOS shared Keychain access group; `<noBackupFilesDir>/vault-head/` on Android).
- When the iOS Credential Provider extension or Android `AutofillService` unlocks `vaultKey` behind biometrics, it
  verifies the cached manifest MAC, every item digest, and the keystore head pin **before** decrypting or filling any
  credential.
- On **any** failure (bad MAC, digest mismatch, rollback, `keyFp` mismatch, or missing manifest when a head pin exists),
  autofill **fails closed**: it fills nothing and tells the person *"Open Quark to check your vault."*

## What the person sees and may do

### Copy and UX principles

All app copy goes through `Errors` in `lib/utils/error_text.dart`, and native autofill strings follow the same rules:

1. **Plain words, no crypto jargon.** Never say "manifest", "MAC", "BLAKE2b", "digest", "rollback", or "counter".
2. **Do not lock people out of their own passwords on a suspicion (recommended, Owner call Q1).** People rely on the
   vault to get into email, banking, and recovery tools. Show the entries clearly with a prominent top banner and mark
   affected items, rather than hiding the whole vault — while **always** pausing autofill and blocking silent writes.
3. **Never accept silently.** A device never lowers its keystore head pin on its own; only an explicit user confirmation
   updates it.
4. **Name the likely benign cause without claiming it is true.** *"If your Quark was restored from a backup, that
   explains it."*
5. **One clear next step per state.**

### States, copy, and allowed actions

| Detected condition | Banner headline | Plain-language detail | What the person may do |
| --- | --- | --- | --- |
| **Whole-vault rollback** (`counter < pin.counter`, or manifest missing when pinned) | **Your vault looks older than it was** | *"The entries shown here are from `<date from writtenAtMillis>`, which is older than the last time you opened your vault on this device. If your Quark was restored from a backup, that explains it."* (If manifest is missing: *"Your Quark sent a vault without its history check, which is older than what this device last saw."*) | **View and copy** entries, **Export** a copy, **Refresh**, or choose **Keep this version** (confirmation dialog lowers the local pin; for a pre-manifest restore, commits counter 1). Saving new edits and native autofill stay paused until confirmed. |
| **Item tampering or mismatch** (bad MAC, missing items, unexpected items, swapped/reverted item digests) | **Some entries in your vault don't match what was saved** | Names concrete counts in plain words (for example: *"2 saved entries are missing and 1 looks different from what was saved."*). Marks affected rows in the list. | **View and copy** entries, **Export** a copy, **Refresh**. Saving edits and native autofill are paused so the device does not accidentally commit over tampered data. A secondary **Save a clean copy** / **Keep what is here** escape hatch sits behind an explicit confirmation dialog so a user hit by an honest bug is never permanently stuck. |
| **Same-version conflict / fork** (`counter == pin.counter`, `headHash != pin.headHash`) | **Your vault doesn't match what this device last saved** | *"Your Quark sent a different set of entries for the same version this device last checked."* | Same as tampering: **View and copy**, **Export**, **Refresh**, or explicitly confirm **Keep this version**; autofill paused. |
| **Vault replaced** (`keyFp != pin.keyFp`) | **Your vault was replaced with a different one** | *"If you started your vault over on another device, that explains it."* | **View and copy**, **Export**, or confirm **Use this vault** (adopts `keyFp` and updates the local pin; clears any stale biometric key). |
| **Unopenable items** (fixing today's silent skip in `_fetchItems`) | **2 items couldn't be opened** | Shown as a calm inline notice above the list (no raw exception text). | **View and copy** all readable entries normally, **Refresh**, **Export**. |
| **Outdated client refused on write** (`426` / `409` on legacy routes after Ticket 10) | **Update required to save changes** | *"Update the Quark app (or browser extension) to save changes to your vault."* | Continue viewing/copying existing entries; update client to write. |

## Migration and rollout plan

1. **Threat model & silent skip first (Tickets 1–2):** Document today's limits honestly in `docs/chat-security.md` and
   stop silently skipping unopenable items in `VaultController._fetchItems`. Zero breaking changes.
2. **Pure manifest format & vectors (Ticket 3):** Land `lib/services/vault_manifest.dart` and manifest vectors in
   `test/fixtures/vault_vectors.json` (coordinating with `#3597`), shared by Dart, TypeScript, Swift, and Kotlin.
3. **PostgreSQL schema, random IDs, staged restore, and additive API (Tickets 4–5):** Migrate `vault_keys` and
   `vault_items` in `internal/db/migrations/`, update `pkg/backup/vault_restore.go`, add `GET /api/v1/vault/state`,
   `POST /api/v1/vault/commit`, and optional `id` on `POST /api/v1/vault/items`. Existing clients and extension keep
   working unchanged.
4. **Platform keystore head pin & Flutter app integration (Tickets 6–7):** Extend `VaultKeystoreChannel` on iOS/Android
   and add desktop/web stores; switch `VaultController` to `/vault/state` and `/vault/commit` (batching imports),
   writing counter `1` on first unlock of any pre-manifest vault and rendering the rollback/mismatch banners.
5. **Browser extension & native autofill (Tickets 8–9):** Port manifest verification, `POST /vault/commit`, and
   `storage.local` head pins to `quark-browser-extensions`; wire manifest + keystore head verification into native
   autofill once `#3596`, `#3598`, and `#3600` land.
6. **Enforce commit writes (Ticket 10):** Once the updated browser extension is released and Q2 is signed off, refuse
   legacy-route writes on manifest-bearing vaults (`manifest_counter > 0`).
7. **Optional AD v2 (Ticket 11) and architecture doc closure (Ticket 12):** Only run Ticket 11 if Q3 is approved; close
   by moving settled guarantees into `docs/chat-security.md` and `docs/user-journeys/vault.md`.

## Test plan

- **Shared cryptographic vectors (`test/fixtures/vault_vectors.json`):** Valid manifest for a fixed `vaultKey` and item
  set, plus rejection vectors for bad MAC, wrong `keyFp`, counter `0`, unsorted/duplicate IDs, missing item, extra
  item, swapped pair, and rolled-back item ciphertext. Verified by Dart, TypeScript (extension), and native Swift/Kotlin
  suites.
- **Dart manifest & head-store tests:** Every attack in the threat model table, `counter < pin.counter`,
  `counter == pin.counter` with differing `headHash`, missing manifest with and without a pin, changed `keyFp`, first
  sync with no pin, and pin persistence across sign-out / `401` vs deletion on host removal and account deletion.
- **VaultController & widget tests:** `409` commit retry on unrelated concurrent edit vs conflict notice on same-item
  edit; failed commit leaves local items and head pin untouched; rollback banner wording and **Keep this version**
  confirmation; vault-replaced confirmation; unopenable item counter; batched import commits.
- **Go unit & integration tests (`internal/vault/`):** CAS `409` writes nothing; mid-commit validation failure rolls
  back cleanly; random IDs stay in `[1, 2^53 - 1]` and retry on same-account collision; two accounts may hold the same
  ID; `POST /vault/items` optional `id` (`400` out of range, `409` duplicate); `GET /vault/state` `404` before setup
  and snapshot isolation; `vault_changed` fires once per commit.
- **Extension contract test (`internal/server/extension_contract_test.go`):** Every existing assertion remains
  unchanged; additive assertions cover `id < 2^53`, `GET /vault/state`, `POST /vault/commit`, and (in Ticket 10)
  refusal of legacy-route writes on a manifest-bearing vault.
- **PostgreSQL migrations & staged backup restore (`pkg/backup/`):** Migration up/down preserves every existing item ID
  and passes `make check/migrations`; staged restore round-trips `manifest` and `manifest_counter`; pre-migration
  `postgres_backup.dump` restores cleanly with `manifest = NULL, manifest_counter = 0`.
- **Native keystore & autofill tests:** iOS/Android channel tests for `readHead`/`writeHead`/`deleteHead`, fresh-install
  wipe on iOS, AAD account isolation on Android `VaultHeadFile`, and fail-closed autofill on every manifest or head
  rejection.

## Follow-up build tickets

Ordered in landing order so each pull request is small, testable, and reviewable on its own; all attach under `#3617`.

1. **`docs: document vault rollback, swap, omission, and id leakage in the threat model`** — **Size: S.**
   *Waits for: nothing.*
   Update the vault section and "What it doesn't protect against" in `docs/chat-security.md` to state today's limits
   honestly before any code lands.
   **Difficulty: mechanical (transcribing the threat model section into `docs/chat-security.md`).**

2. **`fix: count and report vault items that fail to open instead of skipping silently`** — **Size: S.**
   *Waits for: nothing.*
   Track failed-decryption and unsupported-version counts in `VaultController._fetchItems`
   (`lib/controllers/vault_controller.dart`), add plain-language copy to `lib/utils/error_text.dart`, surface a calm
   inline notice on `VaultPage`, and add controller/widget tests.
   **Difficulty: standard (scoped controller and UI notice with tests).**

3. **`feat: vault manifest binary format, verifier, and shared test vectors`** — **Size: M.**
   *Waits for: design sign-off (can develop in parallel with Tickets 2 and 4).*
   Add pure Dart manifest builder, parser, and verifier (`lib/services/vault_manifest.dart`) using `AccountCrypto`'s
   BLAKE2b (`crypto_generichash`) and `vaultKeyFingerprint`, add full positive/negative test vectors to
   `test/fixtures/vault_vectors.json` (coordinating with `#3597`), and write exhaustive unit tests in
   `test/services/vault_manifest_test.dart`.
   **Difficulty: hard (permanent cross-language cryptographic wire format and verification invariants).**

4. **`feat: random per-account vault item ids, manifest columns, and staged backup restore`** — **Size: L.**
   *Waits for: design sign-off.*
   Add PostgreSQL migration pair in `internal/db/migrations/` (composite PK `(user_id, id)` on `vault_items` without
   identity sequence; `manifest` and `manifest_counter` on `vault_keys` with consistency check), update
   `sql/queries/vault.sql` (ordering by `created_at, id`, `FOR UPDATE` key lock, upsert/commit queries) and regenerate
   `internal/db/`, add random safe-integer ID generation, `GetState`, and transactional `Commit` in
   `internal/vault/vault.go`, and update `pkg/backup/vault_restore.go` to copy/validate manifest columns and handle
   pre-migration dumps and sequence-less `vault_items`.
   **Difficulty: hard (primary-key rebuild migration, transactional CAS invariants, and PostgreSQL staged restore compatibility).**

5. **`feat: add GET /api/v1/vault/state, POST /api/v1/vault/commit, and optional create id`** — **Size: M.**
   *Waits for: Ticket 4.*
   Wire `GET /api/v1/vault/state`, `POST /api/v1/vault/commit`, and optional `id` on `POST /api/v1/vault/items` in
   `internal/vault/handlers.go` and `internal/vault/routes.go`, regenerate Swagger docs, add HTTP integration tests in
   `internal/vault/vault_integration_test.go`, and add strictly additive assertions in
   `internal/server/extension_contract_test.go` (preserving every existing assertion unchanged).
   **Difficulty: standard (HTTP handlers, Swagger specs, and contract tests over Ticket 4's service methods).**

6. **`feat: store per-vault head pins in the platform keystore`** — **Size: M.**
   *Waits for: design sign-off (can develop in parallel with Tickets 3–5).*
   Add `VaultHeadStore` (`lib/services/vault_head_store.dart`, `_io.dart`, `_web.dart`) storing the 65-byte head pin
   keyed by `acct_<sha256(normalizedHost\0username)>`: extend `ios/Runner/VaultKeystoreChannel.swift`
   (`org.autobutler.quark.vault_head`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, fresh-install wipe) and
   `android/app/src/main/kotlin/org/autobutler/VaultKeystoreChannel.kt` + `VaultHeadFile.kt` (`noBackupFilesDir`,
   non-biometric `AndroidKeyStore` AES-256-GCM key `quark_vault_head_v1`, API 24+); use `flutter_secure_storage` (with
   app-support fallback) on desktop and `localStorage` on web. Keep pins across sign-out / `401`, and clear them in
   `AppSettings.removeHost` and account deletion.
   **Difficulty: hard (cross-platform native keystore integration, account isolation, and persistence invariants).**

7. **`feat: verify and commit vault manifests in the app with rollback UX`** — **Size: L.**
   *Waits for: Tickets 2, 3, 5, 6, and answers to Q1, Q4–Q6.*
   Add `fetchState` and `commit` to `lib/services/vault_service.dart`, wire manifest verification, head-pin checks,
   initial manifest bootstrap, `409` CAS retry/conflict handling, batched import commits, and **Keep this version** /
   **Use this vault** confirmation flows into `lib/controllers/vault_controller.dart`, add reusable integrity banner
   widgets in `packages/quark_widgets`, add plain-language copy in `lib/utils/error_text.dart`, and add unit/widget
   tests.
   **Difficulty: hard (stateful security verification, concurrency retries, and user-facing failure recovery UX).**

8. **`feat (quark-browser-extensions): verify and commit vault manifests`** — **Size: M.**
   *Waits for: Tickets 3 and 5.*
   In `autobutler-org/quark-browser-extensions`: implement manifest verification against the shared vectors, switch
   reads/writes to `GET /vault/state` and `POST /vault/commit`, persist head pins in `storage.local`, refuse autofill
   on mismatch, and show matching plain-language banners.
   **Difficulty: standard (ports Ticket 3 and Ticket 7 behavior into TypeScript against the shared test vectors).**

9. **`feat: verify vault manifest and head pin in native autofill`** — **Size: M.**
   *Waits for: Tickets 3, 5, 6 and native autofill slices `#3596`, `#3598`, `#3600`.*
   Include `manifest` and `counter` in the shared ciphertext cache (`#3596`), verify manifest MAC, item digests, and
   keystore head pin natively in iOS (`#3598`) and Android (`#3600`) against the shared vectors, and fail closed
   (fill nothing; prompt to open Quark) on any mismatch.
   **Difficulty: hard (security verification parity across Swift, Kotlin, and Dart with fail-closed autofill).**

10. **`feat: refuse legacy vault item writes once a vault carries a manifest`** — **Size: S.**
    *Waits for: Ticket 8 release and answer to Q2.*
    Make `POST /vault/items`, `PUT /vault/items/:id`, and `DELETE /vault/items/:id` return `426 Upgrade Required` (or
    `409`, per Q2) when the caller's vault has `manifest_counter > 0`, and add a manifest-bearing vault sub-case to
    `internal/server/extension_contract_test.go` beside the unchanged legacy flow.
    **Difficulty: standard (guarded status check on three existing write paths plus contract test coverage).**

11. **`feat: bind item id into vault item AEAD additional data (formatVersion 2)`** *(conditional — only if Q3 is
    approved)* — **Size: L.**
    *Waits for: Q3 approval and every client supporting `formatVersion: 2` reads.*
    Add `quark-vault-item-v2` AD with `be64(id)` across Dart, TypeScript, Swift, and Kotlin, update vectors, and
    re-encrypt items through `POST /vault/commit`.
    **Difficulty: hard (breaking ciphertext format bump coordinated across four clients).**

12. **`docs: record settled vault integrity guarantees in chat-security and vault journeys`** — **Size: S.**
    *Waits for: Tickets 7, 8, and 10.*
    Move the shipped guarantees into `docs/chat-security.md`, add rollback/restore verification journeys to
    `docs/user-journeys/vault.md`, and mark this design doc `Status: built`.
    **Difficulty: mechanical (records shipped behavior in existing architecture and journey docs).**

## Open questions for the owner

1. **What should a failed check do in the app?** Recommended: **warn and show** entries (marking affected items,
   pausing writes and autofill) so people are never locked out of their passwords on a suspicion or honest bug.
   Alternatives: hide flagged items, or lock the entire vault until confirmed.
2. **Legacy-route write refusal timing and status code.** Recommended: turn on refusal in Ticket 10 only after the
   browser extension release with `POST /vault/commit` ships, answering with **`426 Upgrade Required`** (matching
   Quark's `ErrAppTooOld` login behavior) rather than `409 Conflict`. Confirm both the rollout timing and status code.
3. **Skip `formatVersion: 2` AD item-ID binding for now?** Recommended: yes — the manifest already catches item swaps
   without a breaking format bump across four clients. Confirm deferring Ticket 11.
4. **Accepting a restored or replaced vault:** Confirm that each device noticing a lower counter or new `keyFp` asks
   the user before updating its local keystore head pin, and decide whether **Keep this version** should also ask the
   user to re-enter their login password.
5. **First sync on a new or reinstalled phone:** Recommended: say nothing alarming on a clean first sync (TOFU).
   Alternatives: add a quiet note in Vault details, or show a one-time info notice explaining that this device will
   detect changes from now on.
6. **Tone of mismatch wording:** May tampering copy say *"Your Quark may have been tampered with"*, or should it stick
   strictly to observable facts (*"Your vault looks older than it was"* / *"Some entries don't match what was saved"*)
   so benign restores do not train non-technical users to ignore alarms? Recommended: observable facts.
7. **Keep the head pin across sign-out and `401 Unauthorized`?** Recommended: yes (matching `#2784`'s keyed-account
   pin) so a malicious Quark cannot clear rollback memory by revoking the user's session token, wiping only on host
   removal, account deletion, or uninstall. Confirm.
8. **Server-reported restore timestamp:** Should the Quark stay completely out of the rollback wording (using only
   `writtenAtMillis` inside the MAC), or may an honest restore record a server timestamp to add *"This Quark was
   restored on `<date>`"* while still requiring confirmation? Recommended: rely on `writtenAtMillis` inside the MAC
   only.
9. **Cross-device fork detection:** Accept that permanent split-view forks across two devices are out of scope for v1
   (recommended), or add an optional short verification code derived from `headHash` so two devices can compare side by
   side (similar to chat safety numbers)?
10. **Existing global item IDs:** Recommended: keep existing item IDs untouched so encrypted `folderId` links stay
    valid, and generate random IDs `< 2^53` for all new items. Confirm rather than building a client-side renumbering
    pass.
