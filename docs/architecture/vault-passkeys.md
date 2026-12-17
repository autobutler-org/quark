# Vault passkeys (WebAuthn)

<!-- cspell:ignore AQIDBAUG Nlci -->

How Quark stores, syncs, and serves WebAuthn passkeys in the per-account end-to-end encrypted vault (#3206),
for both the Quark Flutter app and browser extensions (`autobutler-org/quark-browser-extensions#39`).

## Zero-knowledge E2EE design

Since #3456, every vault item in `vault_items` is encrypted client-side under the account's vault key
(XChaCha20-Poly1305 with `formatVersion` bound as additional authenticated data). The Quark server stores only
opaque `ciphertext`, `nonce`, and `formatVersion`.

Passkeys follow the same zero-knowledge contract as `matchMode` (#3207):

- **No plaintext `rpId` on the wire or in the database.** Sending `?rpId=example.com` to the server would
  reveal every relying party a user holds passkeys for, weakening the vault's E2EE guarantee. Instead, clients
  fetch the encrypted vault via `GET /api/v0/vault/items`, decrypt in memory using the unlocked vault key, and
  filter matching passkeys locally by `rpId` (exact match or registrable-domain / subdomain match per WebAuthn
  relying-party scoping rules).
- **No separate item `kind` or new `formatVersion`.** Passkeys live inside Plaintext Layout 1 as an optional
  `passkey` object on a `kind: "entry"` item. This supports both passkey-only entries (empty `username` /
  `password`) and combined login+passkey entries (one entry per account) while remaining 100% backward
  compatible with older clients that ignore unknown JSON fields.
- **No new database migrations or dependencies.** The existing `vault_items` schema and HTTP endpoints carry
  passkeys directly.

## Plaintext Layout 1 `passkey` schema

Inside a decrypted `kind: "entry"` JSON object (`formatVersion: 1`), an entry with a passkey includes a
`passkey` object:

```json
{
  "kind": "entry",
  "name": "Example",
  "url": "https://example.com",
  "username": "alice@example.com",
  "passkey": {
    "rpId": "example.com",
    "rpName": "Example Inc.",
    "credentialId": "AQIDBAUGBwgJCgsMDQ4PEA",
    "userHandle": "dXNlci0xMjM0",
    "userName": "alice@example.com",
    "userDisplayName": "Alice Example",
    "privateKey": "MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg...",
    "algorithm": -7,
    "signCount": 0,
    "createdAt": "2026-04-01T12:00:00Z",
    "backupEligible": true,
    "backupState": true
  }
}
```

### Field specification

| Field             | Type    | Required | Default | Description |
| ----------------- | ------- | -------- | ------- | ----------- |
| `rpId`            | string  | Yes      | —       | Relying party identifier (effective domain, lowercase, e.g. `example.com`). |
| `rpName`          | string  | No       | `""`    | Human-readable relying party display name. |
| `credentialId`    | string  | Yes      | —       | Credential identifier encoded as base64url without `=` padding. |
| `userHandle`      | string  | Yes      | —       | Relying party user ID (`user.id`) encoded as base64url without `=` padding. |
| `userName`        | string  | No       | `""`    | User account name (`user.name`), typically an email or handle. |
| `userDisplayName` | string  | No       | `""`    | User display name (`user.displayName`). |
| `privateKey`      | string  | Yes      | —       | Private key encoded as base64url (without padding) PKCS#8 DER bytes. Never shown in UI or CSV exports. |
| `algorithm`       | integer | Yes      | —       | COSE algorithm identifier (`-7` ES256, `-8` EdDSA, `-257` RS256, `-35` ES384, `-36` ES512). |
| `signCount`       | integer | No       | `0`     | WebAuthn signature counter (unsigned 32-bit integer). |
| `createdAt`       | string  | Yes      | —       | Credential creation timestamp in RFC 3339 UTC format (`YYYY-MM-DDTHH:MM:SSZ`). |
| `backupEligible`  | boolean | No       | `true`  | WebAuthn `BE` authenticator data flag (multi-device credential eligibility). |
| `backupState`     | boolean | No       | `true`  | WebAuthn `BS` authenticator data flag (currently backed up / synced). |

When an entry has no passkey, the `passkey` property is omitted from the serialized plaintext JSON.

## Signature counter (`signCount`) and `If-Match` concurrency

### Synced passkeys SHOULD keep `signCount: 0`

Per WebAuthn Level 2/3 synced-credential guidance (and industry practice across Apple iCloud Keychain, Google
Password Manager, 1Password, and Bitwarden), multi-device synced passkeys SHOULD report and store
`signCount: 0` on every assertion rather than incrementing a monotonic counter. When a relying party receives
`signCount == 0` with `BE=1` / `BS=1`, it does not treat the credential as cloned even when assertions are
issued offline or concurrently from multiple devices.

### Optimistic concurrency with `ETag` and `If-Match`

For clients that choose to update an item conditionally (for example, incrementing `signCount` or editing an
entry that another device may also be modifying), the vault item API provides RFC 9110 strong entity-tags:

- `GET /api/v0/vault/items/{id}`, `POST /api/v0/vault/items`, and `PUT /api/v0/vault/items/{id}` each return
  a strong `ETag` response header (quoted SHA-256 hex digest of the stored item revision: `id`, `updatedAt`,
  `formatVersion`, `nonce`, and `ciphertext`).
- `PUT /api/v0/vault/items/{id}` accepts an optional `If-Match` request header:
  - **Omitted:** replaces the item unconditionally (full backward compatibility with existing clients).
  - **Matching strong ETag (or `*`):** locks the row (`SELECT ... FOR UPDATE`), verifies the ETag inside the
    transaction, replaces the ciphertext, commits, publishes `vault_changed`, and returns `200 OK` with the
    new `ETag`.
  - **Stale or non-matching ETag (including weak `W/"..."` tags):** returns `412 Precondition Failed` without
    modifying the stored ciphertext and without publishing `vault_changed`. The client should fetch the latest
    item (or refresh the vault list), merge its change, re-encrypt with a fresh nonce, and retry with the new
    `ETag`.
  - **Unknown item ID or another account's item ID:** always returns `404 Not Found` before evaluating
    `If-Match`, preserving cross-account isolation.

## Browser extension contract examples

### 1. Create a passkey entry (`navigator.credentials.create`)

1. Generate the WebAuthn keypair locally in the browser extension (for example, P-256 / COSE `-7` ES256).
2. Export the private key as PKCS#8 DER and encode it (along with `credentialId` and `userHandle`) using
   unpadded base64url.
3. Build a Plaintext Layout 1 JSON payload with `kind: "entry"` and the `passkey` object (or attach `passkey`
   to an existing login entry).
4. Encrypt the UTF-8 JSON with the unlocked vault key (`formatVersion: 1`) and send:

```http
POST /api/v0/vault/items HTTP/1.1
Authorization: Bearer <session-token>
Content-Type: application/json

{
  "ciphertext": "<base64-xchacha20poly1305-ciphertext>",
  "nonce": "<base64-24-byte-nonce>",
  "formatVersion": 1
}
```

Response:

```http
HTTP/1.1 201 Created
ETag: "9f2c..."
Content-Type: application/json

{
  "id": 42,
  "ciphertext": "<base64>",
  "nonce": "<base64>",
  "formatVersion": 1,
  "createdAt": "2026-04-01T12:00:00Z",
  "updatedAt": "2026-04-01T12:00:00Z"
}
```

### 2. List and match passkeys (`navigator.credentials.get` / conditional UI)

1. Call `GET /api/v0/vault/items` (or read from the unlocked in-memory cache refreshed on `vault_changed` SSE
   events).
2. Decrypt each `formatVersion: 1` item locally.
3. Filter entries where `entry.passkey != null` and `entry.passkey.rpId` matches the page's effective relying
   party ID (and `allowCredentials`, if provided).
4. Sign the WebAuthn clientDataHash + authenticatorData locally using `entry.passkey.privateKey`.

### 3. Conditional compare-and-set update (optional `signCount` increment)

```http
PUT /api/v0/vault/items/42 HTTP/1.1
Authorization: Bearer <session-token>
Content-Type: application/json
If-Match: "9f2c..."

{
  "ciphertext": "<base64-re-encrypted-with-new-signCount>",
  "nonce": "<base64-fresh-24-byte-nonce>",
  "formatVersion": 1
}
```

- On success: `200 OK` with a new `ETag` header.
- On concurrent edit: `412 Precondition Failed` with `{"error": "vault item changed since it was last read"}`.
  The extension fetches `GET /api/v0/vault/items/42`, re-applies the increment, and retries.
