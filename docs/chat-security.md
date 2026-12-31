# Chat security

Chat messages are end-to-end encrypted: only the members of a channel can read them, and the Quark stores
ciphertext it can't open. This page covers the identity keys that make that possible (#2416) and what they
protect against, then the channel keys and key grants built on them (#2417), then the messages encrypted under
those keys (#2418), the direct messages that use the same path (#2423), the files attached to them (#2425), the reactions on them (#2426) and the answers to polls (#3893), the
[voice rooms](#voice-rooms) of channels and direct messages, the
[nicknames and labels](#nicknames-and-labels) people go by, and the
[household admin controls](#household-admin-controls) that keep channels healthy without weakening end-to-end encryption. The password vault is
encrypted with the same account keys, and [The vault](#the-vault) covers it.

## Identity keys

Each account has one **account identity**, generated in the app, never on the Quark. Chat was the first feature to use
it, so the stored names still say chat: the `user_chat_keys` table, the `/api/v1/chat/keys/*` routes and the
`quark-chat-*` labels. [Encryption keys](architecture/keys.md) shows where it sits among the Quark's other keys. It is:

- an **X-Wing** keypair (#5244), the hybrid of X25519 and ML-KEM-768 (FIPS 203). Channel keys are sealed to it, so
  only this account can open them, and a grant stays closed unless both halves are broken: a copy of the database
  taken today can't be opened later by a quantum computer.
- an **X25519** keypair, published beside it. Grants were sealed to it before #5244.
- an **Ed25519** keypair. It signs key grants and channel events, so a grant the Quark forged is rejected. Signatures
  stay classical: forging one needs a quantum computer at the time of the attack, not later.

The private halves come from two random 32-byte seeds, the box seed and the signing seed. The X-Wing seed is derived
from the box seed, so nothing new is stored or wrapped and the recovery phrase restores it with the rest:

```text
kemSeed = HKDF-Expand(HKDF-Extract(boxSeed), "quark-chat-kem-v1", 32)
```

An account whose keys were stored before #5244 has no X-Wing key on the Quark. The app publishes it with
`PUT /api/v1/chat/keys/me`, wraps unchanged, the next time it unlocks the identity, and until then the account is
not pending for any grant.

The two seeds, 64 bytes, leave the device only encrypted, and they
are encrypted twice:

1. under a key derived from the **login password**
2. under a key derived from the **recovery phrase**. Recovery is the only way to reset a password, so this wrap is
   what keeps chat history through a recovery.

Each wrap is XChaCha20-Poly1305 with a random 24-byte nonce. All of it runs on libsodium in the app, through the
`sodium` package: native libsodium on phones and desktop, and `web/sodium.js` (the sumo build, since Argon2id needs
it) in the browser.

### Split keys (#2430)

The app never sends the Quark a secret that opens a wrap, apart from the one move of a legacy account to keys (see
[The legacy claim](#what-it-doesnt-protect-against)). Each secret goes through one Argon2id run over the
account's 16-byte auth salt (`GET /api/v1/auth/salt`), and HKDF-SHA256 splits the result into a key the Quark is
sent and keys that wrap what the account encrypts and stay on the device:

```text
master          = Argon2id13(password, authSalt)
authKey         = HKDF-SHA256(master, info = "auth")                       sent in the password's place
wrapKey         = HKDF-SHA256(master, info = "chat-wrap")                  the password wrap's key
vaultWrapKey    = HKDF-SHA256(master, info = "vault-wrap")                 the vault key's password wrap

phraseMaster    = Argon2id13(normalize(phrase), authSalt)
recoveryKey     = HKDF-SHA256(phraseMaster, info = "recovery-auth")        sent in the phrase's place
phraseKey       = HKDF-SHA256(phraseMaster, info = "recovery-wrap")        the phrase wrap's key
phraseVaultKey  = HKDF-SHA256(phraseMaster, info = "recovery-vault-wrap")  the vault key's phrase wrap
```

Each purpose is its own HKDF expand of one Argon2id run, so the vault costs no second Argon2id and no key opens
another purpose's wrap. The vault keys are described under [The vault](#the-vault).

`normalize` trims and lowercases, as the Quark always has. The Quark stores only SHA-256 digests of `authKey` and
`recoveryKey` (#2765). `AccountCrypto.deriveAuthKeys` and `deriveRecoveryKeys` in `lib/services/account_crypto.dart` are
the construction, pinned by fixed test vectors.

The recovery phrase is generated in the app now, not on the Quark: sixteen words from the Quark's own 256-word
list (`lib/utils/recovery_phrase.dart`, checked word for word against `pkg/util/authutil/wordlist.go`), one
random byte per word, so 16 × log2(256) = 16 × 8 = 128 bits (#2783). So the Quark never sees it, only
`recoveryKey`. A phrase made before #2783 has six words and still works: nothing checks a phrase's length, and
the keys come from whatever was typed.

`kdf_params.alg` records which scheme each wrap is in:

| `alg`                             | Password wrap               | Phrase wrap                     |
| --------------------------------- | --------------------------- | ------------------------------- |
| `argon2id13`                      | `Argon2id(password, saltPw)` | `Argon2id(phrase, saltRp)`      |
| `argon2id13+hkdf-sha256`          | `wrapKey`, `saltPw` = auth salt | `Argon2id(phrase, saltRp)`  |
| `argon2id13+hkdf-sha256+recovery` | `wrapKey`, `saltPw` = auth salt | `phraseKey`, `saltRp` = auth salt |

In the first two the salt is a fresh random one per wrap, used directly as the key's. Wraps in the older schemes
still open, and move forward as described under Lifecycle.

The Quark stores one `user_chat_keys` row per account: the two public keys, the two wraps and their salts, and
`kdf_params`, the Argon2id cost and scheme in the client's own JSON. That's ciphertext and public keys only.

### Argon2id cost

New wraps use 3 passes over 64 MiB (`KdfParams.standard` in `lib/models/account_keys.dart`). With the shipped
sodium.js in Chrome on an Apple M2 Pro:

| Passes | Memory  | Time   |
| ------ | ------- | ------ |
| 2      | 64 MiB  | 68 ms  |
| 3      | 64 MiB  | 100 ms |
| 3      | 128 MiB | 220 ms |
| 3      | 256 MiB | 456 ms |

A mid-range phone's browser is several times slower than that, so 64 MiB keeps an unlock under the one-second
budget with room to spare, and it doesn't ask a phone's browser for a large WebAssembly allocation. The cost is
stored with each wrap, so it can go up later without breaking existing ones.

The stored cost is bounded (#3648), because the Quark could lower it before a password change and get the next
wrap at a cost far cheaper to guess offline. The app refuses a stored cost below `KdfParams.standard` or above
`KdfParams.ceiling` (10 passes, 1 GiB) before deriving anything, and a re-wrap never copies a cost below the
standard. `vaultutil.ValidateKey` holds a vault key to the same schemes and bounds, so an honest Quark never
stores a weaker one.

### Lifecycle

| When                          | What the app does                                                                     |
| ----------------------------- | ------------------------------------------------------------------------------------- |
| Setup                         | Generates the phrase and sends only its `recoveryKey`, then generates the identity, wraps it under the password and the phrase it shows, and uploads it |
| Sign-in, no keys yet          | An account from before chat: generates and uploads, wrapped under the password only; Chat then prompts **Add recovery phrase** until a phrase wrap is added |
| Sign-in                       | Downloads the wraps and opens the password one with the password from the form. A first-scheme password wrap is re-wrapped under `wrapKey` |
| Sign-in, no recovery key      | `POST /auth/login` answers `legacyRecovery: true`, as for an admin-created account's first sign-in: the app opens or makes the identity, generates a phrase, wraps the identity under it, and sends `recoveryKey` and the new row to `PUT /api/v1/auth/recovery-key`. Only after its 204 does it show the phrase |
| Add missing phrase wrap       | Prompts for the password and existing recovery phrase from Chat or Vault; derives `recoveryKey` and re-wrapped `chatKeys` / `vaultKey`, sends `currentRecoveryKey` to `PUT /api/v1/auth/recovery-key`, which verifies the stored key hash before writing anything and leaves the recovery key unchanged |
| Recovery                      | Sends `recoveryKey`, never the phrase, to fetch the wraps and to reset the password; opens the phrase wrap with the phrase's `wrapKey`, or an older one with Argon2id of the phrase, and sends both re-wrapped |
| Recovery, Quark-made phrase   | The Quark answers `legacyRecovery: true`, so the app has to send the phrase, once. Generates a new one, sends its key as `newRecoveryKey` with the reset, wraps the identity under it, and shows it after the reset |
| Restart on a phone or desktop | Reads the unwrapped seeds back from the platform keystore (`flutter_secure_storage`)  |
| Reload on the web             | Nothing is kept, so chat asks for the password again before it can read               |
| Sign-out                      | Forgets the identity and deletes the cached seeds                                    |
| Account deleted               | The Quark deletes the row                                                            |

Keys made at a later sign-in start without a phrase wrap, because the app has no phrase to wrap under until the
user confirms it. That covers accounts someone requested (#1908) from an app that generates the phrase (shown at
request time, before there is a session to upload keys with). When such an identity (or vault key) unlocks without a
phrase wrap, Chat and Vault surface an **Add recovery phrase** banner; submitting the password and existing recovery
phrase confirms `currentRecoveryKey` via `PUT /api/v1/auth/recovery-key` and stores both wraps atomically without
rotating the phrase. If recovery runs before that backup is added, chat creates a fresh identity (leaving earlier
history sealed) and the recovery screen warns that any unwrapped vault could not be carried forward. Accounts from
setup get their chat keys while the phrase is on screen. An account with no recovery key, an admin-created one or one
whose phrase the Quark made before #2430, is given a phrase at its next sign-in, and that adds the phrase wrap it was
missing.

### Identity verification (#2748)

Each account's device can verify another member's account identity out of band and pin their public keys locally, so a
malicious Quark cannot silently substitute a member's public key after first contact:

- **Safety numbers.** Two accounts derive the same deterministic 60-digit safety number (twelve 5-digit groups) from
  their account ids and published public keys (`ChatCrypto.safetyNumber`):

  ```text
  enc(u)  = be64(u.userId) || u.boxPublicKey || u.signPublicKey || u.kemPublicKey
  digest  = BLAKE2b-512("quark-chat-safety-number-v2" 0x00 || enc(first) || enc(second))
  ```

  The two tuples are ordered canonically (ascending by `userId`, breaking ties by key bytes) so both sides compute the
  same digits. Each of the twelve groups reads five consecutive digest bytes as an unsigned 40-bit big-endian integer
  modulo 100,000, zero-padded to five digits. Comparing those digits in person or over another trusted channel proves
  both sides hold the same public keys.
- **Local pinning (TOFU and verified).** `ChatIdentityTrustStore` stores pins locally per `(host, selfUserId)` on the
  device and never uploads them to the Quark. The first time a member's X25519, X-Wing or Ed25519 key is seen, the
  device pins it on trust-on-first-use (`verified: false`). Confirming the safety number marks all three keys verified
  (`verified: true`).
- **Key-change enforcement.** When a later pending grant (`kemPublicKey`), incoming grant (`granterSignKey`), or
  fetched key differs from a member's pinned key, the device keeps the older pin intact, records a mismatch warning on
  the channel and in the member list, and refuses to seal or accept channel keys with that member until the user
  reviews and explicitly re-verifies the new safety number. Channel events (`verifyEvent`) signed by a key that
  disagrees with the actor's pinned signing key also fail verification.
- **What this still does not cover.**
  - There is no global key transparency log; pins live locally on each device, so verifying someone on a phone does not
    sync to a laptop or browser.
  - Anonymous channel pseudonyms (`userId <= 0`) are excluded from account identity pins, because anonymous channels
    derive per-channel keys specifically so pseudonyms cannot be linked to accounts.
  - A malicious Quark that substitutes a member's public key *before* first contact and before the members compare
    safety numbers out of band is not caught until they compare safety numbers.

### Routes

- `GET /api/v1/chat/keys/me`: the caller's row, wraps included, or 404 before it has one.
- `PUT /api/v1/chat/keys/me`: create or replace it. The Quark checks sizes and caps the body at 8 KiB.
- `GET /api/v1/chat/keys/:userId`: an active account's public keys (`kemPublicKey` only once it has published one), to any signed-in account. Never a wrap.
- `POST /api/v1/auth/recover/keys`: no session, rate-limited like sign-in. Checks the `recoveryKey`, or for an
  account that has none yet the raw phrase, and returns the wraps, so the app can open them before it resets the
  password.
- `POST /api/v1/auth/recover` takes an optional `chatKeys` with the re-wrapped row and stores it in the password
  reset's transaction.
- `PUT /api/v1/auth/recovery-key`: with a session and the `authKey` re-confirmed, either stores a new `recoveryKey`
  (clearing any Quark-made phrase), or confirms `currentRecoveryKey` against the account's stored hash without
  rotating it (#3530), storing the re-wrapped `chatKeys` and/or `vaultKey` in one transaction.
- `PUT /api/v1/auth/password`: with a session and the current `authKey` re-confirmed, stores the new password's
  `authKey` and the row re-wrapped under it in one transaction.

## Channel keys

Each channel has a symmetric XChaCha20-Poly1305 key with a version number. A member holds a version through a
**key grant**: the key sealed to their X-Wing key and signed with the Ed25519 key of the member who granted it.
Clients make keys and grants; the Quark stores them and can open neither.

### How a grant is sealed (#5244)

```text
(ct, ss)  = X-Wing.Encapsulate(kemPublicKey)                  ct is 1120 bytes, ss 32
k         = HKDF-Expand(ss, "quark-chat-grant-v2", 32)
sealedKey = ct || XChaCha20-Poly1305(k, nonce = 24 zero bytes, aad = "quark-chat-grant-v2", channelKey)
```

`ChatCrypto.seal` and `ChatCrypto.openSealed` are the construction. Every grant encapsulates afresh, so each key `k`
encrypts exactly one message and a fixed nonce is safe. A sealed key is always 1168 bytes, and the Quark refuses
any other length, the 80-byte `crypto_box_seal` grants from before included.

Chats from before #5244 were not carried over: migration 107 deleted every channel key version, which took the
old grants with it, and every message, reaction, poll and attachment record sealed under those keys. Channels,
direct messages and their members stayed, and each starts its key again at version 1. Re-sealing the old keys
would not have helped, since a database copy taken before the change already holds them sealed the old way.

### What a signature covers

A grant's signature covers these bytes, so it can't be replayed to another account, version or channel:

```text
"quark-chat-grant-v2" 0x00 || be64(channelId) || be64(version) || be64(recipientUserId) || BLAKE2b-256(sealedKey)
```

The Quark copies the granter's published signing key into the grant when it's uploaded (`granterSignKey`), and the
recipient verifies against that and against any locally pinned signing key for that granter (#2748). A grant from an
account that was later deleted, or that recovered with a new identity, still verifies cryptographically, though a
different key for an already-pinned account is refused until the user explicitly re-verifies the new safety number (see
[Identity verification](#identity-verification-2748)). A grant whose signature fails is dropped, and the channel stays
waiting.

The Quark checks the signature too, against the uploader's published signing key and over the same bytes, before it
stores a grant or creates a version, and refuses a bad one with 400 (#2486). That keeps garbage out of the table
and off the event bus. It is defense in depth, not the trust boundary: the recipient's own check is what stops a
Quark that lies about keys.

A grant is first-write-wins, so a member holding the key could get in first with a grant that is signed but sealed
to nothing useful. When the app can't verify or open a grant addressed to it, it deletes it with
`DELETE /chat/channels/:id/keys/grants/:version`, which only the recipient can do for their own grant. The account
is pending again, and the holders hear `chat_key_needed` and refill it. The bad grant's `grantedBy` names who sent it.

The request must carry `?format=2`, the grant format the app reads. An app from before #5244 can't open an X-Wing
grant, and without the marker the Quark refuses its delete with 400, so an outdated device can't wipe a grant the
account's updated devices can open. A stored grant of another length counts as no grant: its member is pending
again and a refill replaces it, while a usable grant stays first-write-wins. When the current version has grants and
none of them is the right length, it is due for rotation. A rejected grant leaves no row, so rejecting your own grant
never lets you mint a version (#2485).

### Rolling out the X-Wing key

An account's row from before #5244 has no `kemPublicKey`. An updated app publishes it on its next start, waiting up
to 5 seconds for the Quark before it opens chat anyway (creating a key version then republishes it once if the Quark
still lacks it). It publishes only when the stored X25519 and Ed25519 keys are its own, and adding it to the same X25519 and Ed25519 keys keeps the account's grants and its anonymous
pseudonyms' keys, since the identity hasn't changed. A `PUT` without `kemPublicKey`, as an outdated app sends when it
changes the password or recovers the account, is accepted only with the stored X25519 key and keeps the stored X-Wing
key, even when a newer device published it at the same moment; any other identity change must include one, and a
new X25519 key never inherits the old identity's X-Wing key. Creating a key version needs the caller's X-Wing key (their
pseudonym's, in an anonymous channel), and a pseudonym stored without one can add it once, with the X25519 and
Ed25519 keys it already has.

Migration 107 deleted the attachment rows, and the server's daily orphan sweep removes the files on disk that no row
names any more. It trusts the database only where it can tell the files are that database's. It leaves alone a
channel directory with no `chat_channels` row, and any file older than its channel's row, so a fresh or wrong database
pointed at a real data directory removes nothing. That rests on file times being newer than the channel's row, so it
doesn't protect a fresh database made while the clock is behind, such as an appliance without a clock battery before
time sync, against an old data directory. And a file left over from the migration that is under 24 hours old stays if
its channel is deleted before the next sweep.

### Distribution

- **Who is pending.** The Quark resolves the channel's members (direct, through a group, or through `everyone`),
  keeps those whose effective permissions include `read_messages`, and lists each one who has published chat keys
  but lacks a version. `read_messages` is the only permission that maps to the key: a delegated manager, holding
  `manage_members` or `manage_channel` without it, is never pending and never gets a grant. New members are pending
  for **every** version, so they can read the history, unless the channel hides it (see below).
- **Telling holders.** A watcher on the Quark reruns that check on every `access_changed` (a group gained or lost an
  account), `account_changed` (an account was created, approved, turned off or deleted) and `chat_channel_changed`.
  It also runs when an account publishes or replaces its keys. For each channel with pending grants it publishes
  `chat_key_needed` to the members who hold a version. Any of them that is online seals the key to each pending
  member, signs, and uploads. The first grant for a member and version wins, and later ones are ignored.
  `chat_key_granted` then tells the recipients.
- **Waiting.** Until its grant lands, a member sees "Waiting for a member to share the key". The Quark can't end
  that wait itself. An admin who already holds `read_messages` can: their client creates the next version and
  grants it to every member with published keys, so the channel opens while the original holder stays offline
  (#3455). Messages already sent under the old version stay unreadable until a holder of that version comes
  back and fills its grants. An admin without `read_messages` is still a stranger to the key routes.
- **The first key.** A channel starts with no version. The first member client to open it, `general` on a new
  Quark included, creates version 1. Creating a version must name the next number, so two clients racing leave
  one winner.
- **A new identity.** When an account uploads a different X-Wing key, its grants are deleted, since nothing can
  open them now. It becomes pending again and members refill them, history included.

### Hiding history from new members (#4426)

A holder of `manage_channel`, or an admin, can turn on `hideHistory` (`PATCH /api/v1/chat/channels/:id`). Then
someone added to the channel reads only what is sent from when they joined, and the keys enforce it, not the app:

- **Join points.** `chat_channel_joins` holds, for each member, the first version they may hold. Turning the
  setting on gives everyone already reading version 1, so they keep the history. Creating a version gives every
  member without a join point that version, and drops the join points of accounts no longer in, so coming back
  starts later.
- **Who is a newcomer.** A member who reads the channel and has published keys but has no join point joined after
  the current version was made: directly, through a group already on the channel, or through `everyone`, it is
  all the same to the Quark, which resolves membership as it always does. Their join point is the next version.
- **Rotation.** A newcomer makes `rotationNeeded` true, so the next member client online, the newcomer's own
  included, creates the next version. The newcomer is pending only for versions from their join point on, and
  `POST .../keys/grants` refuses a grant of an earlier one with 400. Messages sent under the old version between
  the join and the rotation stay closed to them.
- **Messages.** The Quark serves a member of such a channel, channel pages and side conversations alike, only the
  messages sealed under a version from their join point on, and counts only those as unread. A newcomer before the
  rotation is served none of the history.
- **Turning it off** drops every join point. Nothing is taken back, and anyone who joined while it was on becomes
  pending for the earlier versions, which members holding them fill as for any new member.

It narrows who holds a key, not what a holder does with it. A member who already holds an earlier version can
still share the messages, or the key, outside the Quark. A direct message never sets it, since it takes no new
members.

### Rotation

The key needs rotating when anyone without `read_messages` holds the current version: a member removed or who left,
someone who left a group on the channel, a member demoted to a set without `read_messages` (a manage-only set
included), a turned-off account, or a deleted one. Changing any other permission needs no crypto work. A grant to a deleted account is
kept with no recipient for this purpose. The Quark reports `rotationNeeded` and sends `chat_key_needed`, and the
next member client online creates the next version and grants it to the remaining members. That member doesn't
have to hold the old version. Messages from then on use the new key. The Quark refuses any version after the first
unless `rotationNeeded` is true, with 409, so a member can't bury the channel under versions nobody needs (#2485).

An admin who holds `read_messages` may create the next version anyway, with
`POST /api/v1/chat/channels/:id/keys/regenerate` (#3455). That is how a channel opens when its only holder has
not been online since the other members published keys. Another member gets 403. The route records the same
`key_created` event and shares the key-version rate limit, so an admin cannot flood versions either. It does
not hand anyone the previous version: the admin's client grants only the new key.

### Channel events

Membership changes, new key versions and auto-delete changes are stored in `chat_channel_events`. Each row has a
kind (`member_set`, `member_removed`, `key_created`, `retention_set`), the actor, and a JSON payload the Quark
builds. The actor's client then signs:

```text
"quark-chat-event-v1" 0x00 || be64(channelId) || be64(eventId) || be64(actorId) || kind 0x00 || payload
```

The client signs only an event whose payload matches what it just did. An event nobody signed is shown as
unverified. That covers an admin who adds themselves to a channel without signing, and anything the Quark made up.
Storing a signature sends the members `chat_channel_changed`, so an event they are showing as unverified turns
verified without the channel being reopened.

### What the Quark sees

- Which versions of which channel's key exist, who created each one, and when.
- Who holds each version, who granted it to them, and when. The sealed keys and signatures are opaque to it.
- The membership and key events in plain text.

It can refuse to store a grant, drop one, or serve a stale list. It can't hand a member a key of its own without
the signature check or local identity key pinning (#2748) catching it once the granter's key has been pinned or
verified out of band.

### Routes

All need `read_messages`: anyone else gets 404, delegated managers and admins included. Regenerating a key also needs an admin.

- `GET /api/v1/chat/channels/:id/keys` returns the versions, the current one, the caller's own grants, and
  `rotationNeeded`.
- `POST /api/v1/chat/channels/:id/keys` creates the next version with the caller's own grant.
- `POST /api/v1/chat/channels/:id/keys/regenerate` does the same when `rotationNeeded` is false. Admin only;
  another member with `read_messages` gets 403. It shares the key-version rate limit.
- `GET /api/v1/chat/channels/:id/keys/pending` returns the grants the caller can fill.
- `POST /api/v1/chat/channels/:id/keys/grants` uploads grants for versions the caller holds.
- `DELETE /api/v1/chat/channels/:id/keys/grants/:version?format=2` deletes the caller's own grant of a version.
- `GET /api/v1/chat/channels/:id/events` returns the channel's events.
- `PUT /api/v1/chat/channels/:id/events/:eventId/signature` lets the actor sign an event, once.

## Messages

A message is encrypted on the sender's device under the channel's current key version, and only ciphertext
reaches the Quark (#2418). It is XChaCha20-Poly1305 with a random 24-byte nonce, stored as `nonce || ciphertext`,
and at most 16 KiB. Larger bodies are refused with 413, and files are shared separately (#2425).

### What the additional data binds

Each message is encrypted with this additional data:

```text
"quark-chat-msg-v1" 0x00 || be64(channelId) || be64(keyVersion)
```

The reader rebuilds it from the channel it is reading and the `keyVersion` the Quark reports. So a ciphertext
the Quark copies into another channel, or relabels with another key version, fails to decrypt, and the app shows
it as unreadable rather than as a message. The message id and author aren't bound: the Quark assigns the id after
encryption, and binding the author would make a deleted account's history unreadable once its `authorId` is
cleared.

A ciphertext's nonce is taken once per channel and key version (#2487). The Quark stores it beside the message,
keeps it when the message is deleted, and holds it to a unique index, so a member who re-posts a ciphertext they
have seen, deleted messages included, gets 409, however many race. The one exception is a retry: the author
repeating their own live post byte for byte gets the stored message back with 200, and nothing new is stored or
announced. The app encrypts each send afresh, with a new nonce, so a message typed twice is two messages.

That index is the Quark's to keep, though. The additional data still doesn't stop the Quark itself replaying a
ciphertext within the same channel and version, reordering messages, or claiming a different author. Any member holding the key could also write a message that looks like
it came from someone else, since the key is shared. Per-message signatures would close both gaps, and are left
for later.

### Quote-replies

A reply quotes another message (#2426) by carrying that message's id inside its own ciphertext:
`{"v":1,"text":"…","attachments":[],"replyTo":<id>}`, the shape of an attachment message with no files, so an app
that knows nothing of replies still shows the text. Each reader quotes the original from their own decrypted copy,
so nothing of it is copied into the reply, and a quote of a message that was deleted, is waiting for its key, or
isn't in this channel reads as unavailable. The Quark can't tell a reply from any other message.

### Forwarding

Forwarding a message (#4638) posts a copy of it in another channel or direct message, from the account that
forwards it. The device does it all: it has the plaintext, so it encrypts the copy under the destination's key
and posts it as an ordinary message. There is no endpoint, table or event for it, and the Quark can't tell a
forward from any other message.

The copy says it was forwarded with `"forwarded":true` inside its ciphertext, the shape of an attachment message,
so an app that knows nothing of forwards shows the text and files alone. It carries no id, author or channel of
the original. The destination's members may not be in the source, and naming either would tell them a private
channel exists and who is in it, or tie an alias in an anonymous channel to a place.

An attachment's ciphertext is bound only to its own key, but the Quark serves it only to readers of the channel
it was uploaded to. So each file is decrypted on the device and sealed again under a fresh key and id, chunk by
chunk as it downloads, and uploaded to the destination as it goes. A member of the destination who can't read the
source opens it, no whole file is held in memory, and the Quark never sees the same ciphertext twice.

Forwarding needs `send_messages` on the destination, and `attach_files` for a message with files. The
destination's slow mode applies. The copy is its own message: editing or deleting the original leaves it alone.

### Voice messages

A voice message (#5837) is an attachment with one more field in its encrypted record:
`"voice":{"durationMs":4200,"levels":[10,100,0]}`, its length and up to 64 loudness percentages for the waveform. The
recording itself is sealed and uploaded like any file, so the Quark can't tell a voice message from one, except by
guessing from its size. An app from before voice messages ignores the field and shows a sound file that can be saved.
A `voice` that does not read, or on a file that is not audio, is dropped and the message shows the file. Nothing is
transcribed. A recording not sent yet is held in memory only, for the account that
made it, and is gone when the app closes. To play one, the app
decrypts it to a temporary file on the device, or a blob in a browser, and deletes that when it lets go of the message.

Saving several as one file (#5839) happens on the device too, since the Quark can't read them. The app decrypts one
message at a time and copies its audio, unconverted, into a temporary file, or a blob in a browser. That goes to the
save dialog, or to the reader's files on the Quark, where it is a file like any other and no longer end-to-end
encrypted. The temporary file is deleted afterwards, and when the save is canceled or fails.

Voice messages that follow each other play one after another, on any page of the app (#5838). For that the app keeps the
ids, sender names and file keys of the messages still to play in memory, and decrypts one message ahead. All of it is
dropped when the last one ends, when the player bar is closed, on sign-out, on a switch to another Quark, and when chat
locks. The lock screen and media keys are told "Voice message" and the times, never the sender or the channel.

### Stickers

A sticker (#4410) is a message that names a picture bundled with the app, never the picture itself:
`{"v":1,"text":"[Sticker: waving cat]","attachments":[],"sticker":{"pack":"quark","id":"waving-cat","name":"waving cat"}}`,
the shape of an attachment message with no files, so an app from before stickers shows the text. The art ships
inside the app, so drawing a sticker fetches nothing from the Quark or anywhere else, and nobody learns that one was
sent but the channel's members. A reader that lacks the sticker draws a placeholder with its name. A `sticker` that
does not read (a pack or id that is not lowercase words joined by `-`, or a field past 100 characters) is dropped and
the message opens as its text. There is no endpoint, table or event for stickers, and the Quark can't tell one from
any other message.

### Household emoji

People can add emoji pictures of their own (#5366). A message or a reaction holds only the name, `:our-dog:`, as plain
text inside the ciphertext, and the app draws the picture when the library has that name. The library itself is **not** end-to-end
encrypted. Like a profile picture, each emoji is a plain PNG on the Quark, in `<files dir>/.quark-emoji/<name>.png`,
and backups include it.

What the Quark sees:

- **Every emoji's picture, name and when it was added.** So does anyone with the disk or an unencrypted backup, and
  any account with Chat can fetch them all.
- **Who adds or removes one, as it happens.** The request comes from a signed-in account. The Quark doesn't store who
  added an emoji, and the list doesn't say, since that could hint at who is behind an alias in an anonymous channel.
  The access log records the request's path, which has the name in it, and the address it came from, as it does for
  every request.
- **Not which emoji a message or a reaction uses, or that it uses one.** The name stays in the ciphertext. Fetching a
  picture because a message, a preview, a reaction or the picker shows it would give it away, so an app downloads the whole set ahead of time, draws
  from its own copy, and shows a name it has no picture for as text.

The Quark takes an upload of at most 10 MiB and 64 million pixels, shrinks it to fit 128x128 and keeps only the
re-encoded PNG, so EXIF and location data are dropped. It holds at most 200. Anyone with Chat may add one, which never
replaces another. Only an admin may remove one. If its name is used again, old messages and reactions show the new picture. A
database reset deletes the library.

`chat_emoji_changed` goes to every signed-in app when an emoji is added or removed. It carries no name, only the cue
to fetch the list again.

- `GET /api/v1/chat/emoji` lists every emoji's name and version.
- `GET /api/v1/chat/emoji/:name?v=<version>` serves its PNG.
- `PUT /api/v1/chat/emoji/:name` adds one from the multipart field `file`.
- `DELETE /api/v1/chat/emoji/:name` removes one. Admins only.

### Side conversations

A side conversation (#4345) is a set of replies to one channel message, its root. Unlike a quote-reply, a branch
reply names its root in the clear: `root_id` on the stored row, `rootId` on the post, the message and its events.

- **What the Quark learns:** which messages branch from which, how many replies each root has, and who posted
  them and when. Never what they say. It is the metadata a reply count or a branch's unread count needs, and
  nothing more.
- **What the additional data binds.** A branch reply is sealed under its own tag, with the root as well:

  ```text
  "quark-chat-msg-v2" 0x00 || be64(channelId) || be64(keyVersion) || be64(rootId)
  ```

  A channel message keeps the v1 tag. The reader rebuilds the additional data from the `rootId` the Quark
  reports, so a Quark that moves a reply to another branch, or into the channel by clearing its root, makes it
  fail to open. An edit of a reply is sealed under the same root again. The tag binds no account, so a reply in
  an anonymous channel is sealed the same way, under that channel's key, and is served with its author's
  pseudonym as `authorId`, as every message there is.
- **One level deep.** A root has to be a message in the same channel (404 otherwise, as any message the caller
  can't read), and it can't itself be a reply (409). A poll can't be posted in a branch (400).
- **Also sending to the channel is two messages** (#4350). Ticking "Also send to channel" posts the reply, sealed
  under the v2 tag, and once it is stored an ordinary channel message with the same text, sealed under the v1 tag
  and quoting the root through `replyTo` inside its ciphertext, as any quote-reply does. Each has its own client
  message id, so a retry of either never stores the other twice. The Quark sees a branch reply and a channel
  message from the same author moments apart, and nothing that ties them together; no reply is ever re-sealed
  for the channel, and editing or deleting one leaves the other as it is.
- **Deleting the root keeps the branch.** The root becomes a tombstone like any deleted message, and its replies
  stay readable and open to new ones.
- **Older clients never see a branch.** The channel's message list, its live `chat_message_created` events as the
  app reads them, and its unread count all leave branch replies out. `GET /api/v1/chat/messages/:id/replies`
  pages a branch, with the channel route's `before`, `after` and `limit`, and only for holders of
  `read_messages`.
- **The parent shows a summary.** Each message in a channel page carries `branch`, `{replyCount, lastReplyAt}`,
  when it has at least one reply that is not deleted (#4346). Posting or deleting a reply sends
  `chat_branch_changed` (`channelId`, `messageId` of the root, `replyCount`, and `lastReplyAt` unless the count is
  0) to the channel's readers, and, like every message event, never to an admin who is not one. The count and the
  time follow from `root_id` and `created_at`, so they reveal nothing the `root_id` column did not.
- **A channel's branches are listed** (#4351). `GET /api/v1/chat/channels/:id/branches` pages the roots with at
  least one live reply, each with its summary, newest last reply first, by a `before` cursor on that reply's id. It
  needs `read_messages`, as the channel's messages do, so a non-member admin of a direct message gets 404. It
  says nothing the summaries on the channel's pages did not. A quiet branch folding away is the app's drawing: no
  job, column or setting hides or deletes one on the Quark.
- **A branch has its own read marker** (#4349), and its replies are unread for the caller only past it. The
  summary also carries, for the caller, `unreadCount` and `involved`: whether they wrote the root or have a live
  reply there. Unread replies count toward the channel's badge only in a branch the caller is involved in, or one
  that mentions them, which only their device can tell (see [Read markers](#read-markers)).
- **Repeated quote-replies are noticed on the device** (#4435). Quote-reply links (`replyTo`) live inside each
  message's ciphertext, so the Quark never sees them. The app walks those links across the channel's loaded,
  decrypted messages in memory to offer opening a side conversation on the original message; dismissing or
  accepting makes no server request until the user actually posts a reply in the side conversation.

### Editing

Its author may replace a message's text (#2426). The app encrypts the new text afresh, under the channel's
current key version and a new random nonce, with the same additional data as a post, and the Quark swaps the
ciphertext, the key version and the nonce in place and sets `edited_at`. No earlier version is kept, on the
Quark or in the app, so the readers see "(edited)" and the text as it is now.

- Only the author edits, and only while they hold `read_messages`: an author who was removed, or demoted to a
  manage-only set, cannot reach back in. It is authorship, not a permission, so no set lets anyone else edit,
  and an author who lost `send_messages` can still fix what they wrote.
- The new nonce is held to the same unique index as a post's, so an edit cannot copy another message's
  ciphertext, and a post cannot repeat what an edited message says now. The nonce a message had before an edit
  is let go with its ciphertext, so the index no longer holds that earlier text.
- A poll can't be edited, since its answers were given to the question as it was posted, and neither can a
  tombstone. An edit keeps a message's reactions, its attachments and its quote: the app carries the attachment
  keys and the quoted message's id over into the new plaintext, and the Quark keeps the attachment rows bound.
- Mentions are found again in the new text, as for any message. An edit never moves a read marker or an unread
  count, which count messages, not versions.

### What the Quark sees

- Who posted in which channel, when, under which key version, and how long the ciphertext is.
- Edits: that a message was edited, when it last was, and the new ciphertext's length. Not what changed, and not
  how many times.
- Deletions. A deleted message keeps its row as a tombstone: the ciphertext is wiped and `deleted_at` is set.

### Delivery

- **Live.** `chat_message_created` and `chat_message_edited` carry the whole stored row, the edit without its
  reactions, and `chat_message_deleted` carries the id and channel. All three go to the channel's readers, the
  members holding `read_messages`, over the existing
  `/api/v1/events` socket, and **only** to them. A delegated manager hears neither, and neither does an admin who
  isn't a reader, unlike every other event.
- **Catch-up.** The socket drops events when a client falls behind, and it has no replay. So the app never
  trusts it alone: when a channel opens, and on every reconnect, it fetches `?after=` the newest id it holds.
- **Waiting.** A message under a key version this account has no grant for yet is shown as waiting. It opens by
  itself once a member shares that version.
- **Plaintext** is held in memory only, and is dropped when the channel is closed or chat locks.

### Typing

While someone writes, their app tells the channel so (#2426): `POST /api/v1/chat/channels/:id/typing`, with no
body, at most every few seconds, and the Quark passes `chat_typing` with the channel and the account to the
channel's other readers. Their apps show it for a few seconds and let it lapse unless another arrives.

- It needs `send_messages`, so only someone who could post is shown typing. A reader without it gets 403, and
  anyone without `read_messages` 404.
- It reaches the holders of `read_messages` but the typist, and no one else: not a delegated manager, not an admin
  who isn't a reader.
- It is never stored or logged, and carries nothing of what is being typed. It is rate-limited per account by the
  same limiter as the other chat writes.
- **What the Quark learns:** that an account was typing in a channel, and when. That is metadata it did not see
  before, like a read marker, though it keeps none of it.

### Presence (#4636)

The app shows a dot on a person who has Quark open, in a channel's member list and on a direct message. An account
is **online** while it has at least one live `/api/v1/events` socket, and for about 30 seconds after its last one
closes, so a phone changing networks doesn't flicker offline and back.

- **Who sees it:** an account sees the presence of the accounts it shares at least one channel or direct message
  with, where both hold `read_messages`, and nobody else's. A delegated manager who doesn't read, and an admin who
  isn't a reader, get nothing through that channel.
- **Never through an anonymous channel.** Sharing one shares no presence, and its member list shows none: a dot
  beside an alias that comes and goes with a known person's dot elsewhere would unmask them.
- `GET /api/v1/chat/presence` gives the ids of the online accounts the caller may see, for the first paint and to
  catch up after a reconnect. `chat_presence_changed`, with the account and whether it is online, reaches the same
  accounts when someone comes or goes, and no one else.
- It lives in memory only: no table, nothing logged. A restart starts with everyone offline, and the sockets
  reconnecting fill it back in.
- **What the Quark learns:** nothing new. It already holds every open socket; presence only counts them.
- **What other members learn:** when an account they share a chat with has Quark open, on any page, to within the
  grace period. Not what it is doing, not which page, and nothing about when it was last there.

### Slow mode (#4434)

A channel's managers can hold each member to one post every so often, from 5 seconds to 6 hours:
`PATCH /api/v1/chat/channels/:id` with `slowModeSeconds`, 0 for off. It needs `manage_channel`, like the name and
topic. The Quark enforces it on `POST /api/v1/chat/channels/:id/messages`: a post sooner than that after the
poster's previous one in the channel, a side-conversation reply or a deleted message included, is 429 with
`Retry-After` and is not stored. A retry of a post it already stored is still answered with that post. Reactions,
poll answers and edits are not posts and never wait. Admins and holders of `manage_channel` or `delete_messages`
are exempt.

- The channel list tells each member `slowModeSeconds`, whether they are exempt, and `nextPostAt` when they still
  have to wait, so the app counts the wait down instead of letting a send fail.
- **What the Quark learns:** nothing new. The setting is plaintext beside the name and topic, and the wait is
  worked out from the `created_at` of the poster's previous message, which the Quark already stores.

### Auto-delete (#4361)

A channel can delete its messages once they are a set number of days old: `PUT
/api/v1/chat/channels/:id/retention` with `{days}`, 1 to 3650, or 0 to keep them forever, which every channel
starts on. It needs `manage_channel` or an admin, like the name and topic; in a direct message either member may,
and nobody else. Every member reads the period as `retentionDays` on the channel list. A change records a
`retention_set` channel event with payload `{"days"}`, which the actor's client signs like any other.

The Quark enforces it, not the clients: an hourly job finds every live message older than its channel's period,
counted from `created_at`, and deletes it through the same path as `DELETE /api/v1/chat/messages/:id`. The
ciphertext is wiped and the row stays as a tombstone, the attachment rows and ciphertext files go, the reactions
and the poll go with the tombstone, and `chat_message_deleted` tells every open client. A client that was offline
reads the tombstones on its next fetch. An edit doesn't reset the age.

What it does guarantee:

- After the period and up to about an hour more, the Quark no longer holds the message's ciphertext or its
  attachments, on either engine, whether or not any client is online.

What it doesn't:

- It can't reach copies outside this Quark. A backup or snapshot taken before a message expired still holds it,
  and restoring one brings it back. A file someone saved out of the chat, a screenshot, or a copy on another
  device stays where it is.
- A client that has already opened a message may hold its plaintext in memory until it hears the delete.
- Deleting is not secure erasure: the Quark removes the files and wipes the column, and what the disk or the
  database leaves behind until it is overwritten is the same as for a delete by hand.
- **What the Quark learns:** nothing new. The period is plaintext beside the name and topic, and the sweep reads
  only `created_at`, which the Quark already stores.

### Search (#2429)

The Quark can't index text it can't read, so its file search doesn't cover chat. A channel's search runs in the
app instead: on phones and desktops over the messages the device has saved, and in a browser over the messages
that channel has loaded and decrypted in memory.

What is typed, and what it matches, never leave the device, and no request depends on either. A message still
waiting for its key has no text, so it isn't searched. The app says how far the search reached.

**What a phone or desktop saves.** This is the one place chat plaintext is kept on a disk, by the owner's decision
on #2429. `ChatSearchIndexController` keeps the text, author, time and id of each channel message the app opens,
one file per Quark, sealed whole with XChaCha20-Poly1305.

- **The key takes two halves:** 32 random bytes in the platform keystore, kept for this device only, and the
  unlocked account identity (`ChatCrypto.searchIndexKey`, keyed BLAKE2b). The file alone, or the file with the
  keystore's search key, opens nothing. While chat is locked the app holds neither the text nor the key.
- **Where:** the app's cache directory, which iCloud and Android backups leave out. The host is hashed in the
  file's name. The system may clear the file to free space; it fills again as messages are read.
- **Never sent anywhere:** no route takes it, and it isn't synced between devices. Each device covers what it has
  read, plus the rest of a channel after **Save older messages**.
- **Signing out,** or removing the Quark from the app, deletes the key and then the file.
- **Leaving a channel,** or losing `read_messages` in it, drops its messages the next time the channel list loads.
- **Deletes, edits and auto-delete.** An event drops the old text at once, whichever page is open. An event missed
  while the device was away is caught when the channel is next read or searched: opening the search first compares
  the saved messages with the Quark's, and shows only the ones compared so far. A device that is offline can't
  compare, so it can still find a message deleted since. Messages past a channel's auto-delete period aren't
  found, and are dropped when the channel list loads.
- **Size:** past `ChatConfig.searchIndexMaxChars` the oldest messages are dropped first.
- **No keystore,** as on a Linux desktop without a keyring: nothing is saved, and search works as in a browser.

**In a browser** nothing is written. A reload, closing the channel, locking chat or signing out leaves nothing
behind, and the search reaches only as far back as the channel has loaded.

It searches one channel at a time; searching every channel at once is #3494.

### Reading and sending offline (#5430, #3702)

A phone or desktop keeps enough of chat to open it with the Quark out of reach, and holds what is sent meanwhile.
A browser keeps neither across a closed tab.

**What is kept for reading** (`ChatReadCacheController`): the channel list, and for each channel the account has
opened, its member list, the account's key grants, its membership and key events, and its newest
`ChatConfig.readCacheMessagesPerChannel` (500) messages.

- **No message text and no channel key are in a file.** A message is kept as the ciphertext the Quark served, a
  reaction and a poll answer too, and a grant is kept sealed to the account's X-Wing key, as the Quark holds it.
  Offline the app verifies and opens the kept grants exactly as it does fetched ones, in memory, and opens the
  messages under them. In an anonymous channel the identity that opens them is derived from the account's seeds
  and the channel id, with no request. What a file does hold in the clear, before it is sealed, is what the Quark
  already sees plus the names: channel names and topics, member names, who wrote when.
- **Each file is sealed again.** XChaCha20-Poly1305 under a key that takes two halves: 32 random bytes in the
  platform keystore, kept for this device only (`chat_cache_key:<host>:<userId>`), and the unlocked account identity
  (`ChatOutboxCodec.deriveEnvelopeKey`, keyed BLAKE2b over `"quark-chat-store-key-v1" 0x00 || seeds`). The files
  alone, or the files with the keystore's key, open nothing, and while chat is locked the app holds no key to
  them.
- **A file is bound to where it belongs.** The additional data is
  `"quark-chat-store-v1" 0x00 || sha256(host) || be64(userId) || kind 0x00 || be64(channelId)`, the kind being
  `channels`, `members`, `keys` or `window`. A file copied to another account or Quark, renamed to another channel
  or swapped for another kind fails authentication, and a file that doesn't open is deleted.
- **Where:** `chat_cache/<sha256(host)[0..16]>/<userId>/` under the app's cache directory, which iCloud and
  Android backups leave out. The system may clear it to free space; it fills again from the Quark. Each write goes
  to a temporary file and is renamed into place.
- **Signing out** deletes the keystore key first, then the files. Removing the Quark from the app, or changing its
  address, does the same for every account of it.
- **Leaving a channel,** deleting it, or no longer being listed in it drops its files, the last of these the next
  time the channel list loads.
- **Deletes, edits and auto-delete.** A deletion rewrites the channel's file at once, so the deleted ciphertext
  leaves the disk; other changes are written within `ChatConfig.readCacheSaveDelay` (2 s). What happened while the
  device was away lands when it next reaches the Quark: the app reads the kept messages again, applies edits,
  deletions and reactions, and drops any message the Quark no longer lists. Until then an offline device still
  shows a message deleted since. Messages past a channel's auto-delete period are not shown offline.
- **Size and age:** a channel's messages are dropped 30 days after they were last written, and past 50 MiB for the
  account the channels written longest ago go first (`ChatConfig.readCacheMaxAge`, `readCacheMaxBytes`).
- **Catch-up is bounded.** A reconnect reads again at most the newest 500 messages a channel has loaded and what
  came after them. More than 500 new messages starts the channel over at its newest page. Messages loaded further
  back are dropped from memory rather than left unchecked, and load again on scrolling back.
- **No keystore,** as on a Linux desktop without a keyring: nothing is kept, and chat needs the Quark as it does
  in a browser.

**What is held for sending** (`ChatOutboxController`, #3702): each message written while the Quark is out of
reach, encrypted under the channel key when it is written, and any files with it, encrypted under their own keys.
They sit in `chat/<sha256(host)[0..16]>/<userId>/` under the app's support directory, which the system never
clears, sealed the same way under a keystore key of their own (`chat_outbox_key:<host>:<userId>`) with the kind
`outbox`. Signing out or removing the Quark deletes them, key first. A browser holds them in `sessionStorage`,
sealed under a key beside them, until the tab closes.

### Scheduled messages (Deliver later, #5499)

A message scheduled with **Deliver later** rides in the same on-device encrypted outbox (`ChatOutboxEntry.scheduledFor`)
and never touches the Quark before its scheduled delivery time:

- **Zero plaintext or timers on the Quark.** The message and any staged files are sealed under the channel key and
  per-file keys on the sender's device at compose time and held inside `outbox.bin` (or `sessionStorage` in a
  browser tab) alongside `scheduledFor`. The Quark holds no scheduled-message table, sees no timer, and cannot read
  or announce a scheduled draft early; editing, **Send now**, or **Cancel** happens purely on the device.
- **What the Quark sees when it sends.** Once `scheduledFor` arrives and the device is online with chat unlocked,
  the outbox flushes the entry as an ordinary `POST /api/v1/chat/channels/:id/messages` (re-encrypting under the
  channel's latest key version first if the channel key rotated while it waited). The Quark sees only the actual
  send timestamp and ciphertext length.
- **Late delivery while offline.** If the sender's device was offline, asleep, or locked when `scheduledFor` passed
  and sends at least two minutes late (`ChatConfig.scheduledLateThreshold`), the device stamps `"scheduledFor"`
  into the end-to-end encrypted v1 message JSON (`{"v":1,"text":"…","attachments":[…],"scheduledFor":"…"}`) before
  sealing and posting. Channel readers see `"Scheduled HH:mm · Sent HH:mm"`, an older app ignores the field and
  shows the text, and the Quark still learns nothing of the scheduled time.

### Message reminders (#5500)

Asking to be brought back to a message (**Remind me…**) runs strictly on the reader's device (`ChatRemindersStore`
and `ChatRemindersController`):

- **Zero plaintext stored or sent off the device.** Local storage (`SharedPreferences`, scoped per
  `(normalizedHost, accountId)`) holds only `(id, channelId, messageId, rootId, remindAt, createdAt)`. No message
  text, author name, or channel name is written to `SharedPreferences`, sent to the Quark, or passed to any push
  service.
- **Privacy-preserving lock-screen alerts.** On iOS and Android, the phone schedules a `LocalAlert` in a dedicated
  non-overlapping ID range (`2_100_000_000 .. 2_139_999_999`) with generic copy (`"Chat reminder"` /
  `"Open Quark to view the message you asked to come back to"`) and the deep link
  `quark://app/chat?channel=<channelId>&message=<messageId>`. While Quark is open on any platform (including web
  and desktop), an in-app timer surfaces a banner on `ChatPage` when due.
- **Wiped on sign-out or host removal.** Signing out or forgetting the Quark cancels scheduled `LocalAlerts` and
  deletes the stored reminder keys for that scope.

### Saved messages (#3562)

Each account keeps a private list of messages it wants to find again. The Quark stores a row per save naming
the message, not a copy of it: the list serves the message's ciphertext as the channel holds it, and the
account's device opens it with the channel key it already has.

- **Private to the account.** Only the account's own requests read or change its list. No route takes another
  account's id, an admin's included, and `chat_saved_changed` reaches the account's own sessions alone. Whether
  a message is saved shows only on the account's own message pages (`saved`), never in an event.
- **A message deleted for everyone leaves every list**, by hand or by auto-delete.
- **Leaving a channel drops the account's saves there.** A save in a channel the account can no longer read,
  or sealed before the history it is served there, is left out of the list either way.
- **What the Quark learns:** which messages an account saved and when. Never the text.

### Pinned messages (#5497, #5498)

Each channel keeps a shared list of up to 25 pinned messages (`chat_pinned_messages`) so standing household
facts — Wi-Fi details, gate codes, shared schedules — stay one tap away for everyone in the channel. The Quark
stores `(channel_id, message_id, pinned_by, pinned_at)` and zero plaintext: each entry serves the message's
ciphertext exactly as the channel holds it, and each member's device opens it under the channel key.

- **Who reads and who pins.** Listing pins needs `read_messages` on the channel (`404` otherwise, delegated
  managers and non-member admins included). Pinning and unpinning need `read_messages` together with at least
  one of `send_messages`, `delete_messages` or `manage_channel`, so any `Member`, `Moderator` or `Owner` can
  pin or unpin standing facts while a read-only `Viewer` receives `403`.
- **25-pin cap and deletions.** A channel holds at most 25 live pins, enforced under a row lock on the channel
  (`409` when full). Deleting a pinned message for everyone (by hand or by auto-delete) removes its pin row in
  the same transaction, frees its slot, and publishes `chat_pins_changed` to the channel's readers.
- **Late joiners and hidden history.** On a normal channel (`hideHistory` off), a newly added member receives
  the sealed pin entries immediately; until another member grants them the required `keyVersion`, their device
  shows an honest key-waiting state and opens the pins automatically once the grant arrives. On a channel with
  `hideHistory` on (#4426), pins sealed before the newcomer's join point are withheld, matching the timeline.
- **Anonymous channels.** In an anonymous channel (#2949), `pinnedBy` and `pinnedByName` carry the pinner's
  per-channel pseudonym and alias, never their account id or username.
- **What the Quark learns:** which messages in a channel are pinned, who pinned them, and when. Never the text.

### Channel resources (#5537, #5538)

Each channel can also hold up to 25 standing resources (`chat_channel_resources`) pointing at items the household
keeps on the Quark — docs, sheets, folders, files, or shared photo albums — so recurring links stay at the top
of the channel without pasting file paths into chat.

- **Zero plaintext in chat.** A resource's reference (`{"v":1,"kind":…,"path":…,"albumId":…,"label":…}`) is
  encrypted on the client with XChaCha20-Poly1305 under the channel's current `keyVersion` (24-byte random
  `nonce`, up to 8 KiB `ciphertext`), bound to additional data
  `"quark-chat-resource-v1" 0x00 || be64(channelId) || be64(keyVersion)`, and optionally signed with the
  attacher's Ed25519 signing key over
  `"quark-chat-resource-v1" 0x00 || be64(channelId) || be64(keyVersion) || nonce || BLAKE2b-256(ciphertext)`.
  The Quark stores zero plaintext paths, album ids, or titles.
- **Who reads and who manages.** Listing resources needs `read_messages` on the channel (`404` otherwise,
  delegated managers and non-member admins included). Attaching (`POST`) and removing (`DELETE`) a resource need
  `read_messages` together with `manage_channel` (or an admin who already reads a non-DM channel); a `Viewer`,
  ordinary `Member`, or `Moderator` without `manage_channel` receives `403`. Removing a resource deletes only
  the `chat_channel_resources` row and never modifies or deletes the underlying file, folder, or album.
- **Access enforced at open time.** Attaching an item to a channel never grants access to that file or album.
  When a reader opens a resource, Files (`path_access`) or Photos (`photo_album_shares`) checks the reader's own
  account permissions independently; an item the reader cannot read or that was moved shows a calm unavailable
  notice without leaking file contents.
- **Key versions, late joiners, and anonymous channels.** Every current reader of the channel receives the
  channel's sealed resource rows. Newcomers open resources sealed under key versions they hold and show a
  key-waiting state for any older version they lack (on a `hideHistory` channel, managers can re-attach a
  standing resource under the current key version so newcomers open it). In an anonymous channel (#2949),
  `addedBy` and `addedByName` carry the attacher's pseudonym and alias, and any signature must verify against
  their per-channel anonymous signing key rather than their account key.
- **What the Quark learns:** how many standing resources a channel holds (up to 25), who attached each one and
  when, its `keyVersion`, and its ciphertext length. Never which file, folder, or album it points to.

### Local system notices (#3566, #5550)

An admin can turn on local system notices so the Quark posts short household status lines — backup completions
or failures, staged or failed system updates, public share link updates, and shared calendar updates — to one
named, non-anonymous channel (`general` by default).

- **Stored outside `chat_messages`, never end-to-end encrypted.** System notices originate on the Quark itself,
  which holds no channel key, so they live in their own table (`chat_system_notices`) rather than
  `chat_messages`, carry no `keyVersion` or `ciphertext`, and are always served with `"encrypted": false` so the
  client renders them distinctly as **System notice · Not end-to-end encrypted**. Member messages remain strictly
  end-to-end encrypted, and the Quark never holds or receives a channel key.
- **Local-only origin (no external ingress).** No HTTP endpoint, webhook, or unauthenticated route accepts an
  inbound system notice. Notices are posted only in-process from local Quark events when household notices and
  the matching category (`backup`, `updates`, `sharing`, `calendar`) are turned on in `settings`
  (`chat_system_notices`, disabled by default).
- **Rate limits and retention.** Notices enforce a 15-minute cooldown per `(channelId, category, dedupeKey)` when
  `dedupeKey` is non-empty and a 20-notices-per-hour cap per channel so a flapping background job cannot flood
  chat. Notices never carry private file paths, share tokens, passwords, or private calendar titles. The hourly
  retention sweep deletes notices older than 90 days, and sooner in any channel whose `retentionDays` is shorter.
- **Who reads and who configures.** `GET /api/v1/chat/channels/:id/notices` and `chat_system_notice` events
  reach only accounts holding `read_messages` on the channel (`404` otherwise, delegated managers and non-member
  admins included; `400` on direct messages). `GET /api/v1/chat/notices/settings` returns the household notice
  settings to any signed-in Chat user (omitting `channelName` if a non-admin is not in a private target channel),
  and `PUT /api/v1/chat/notices/settings` is admin-only (`403` otherwise) and refuses direct messages and
  anonymous channels (`400`).

### Routes

All need `read_messages`: anyone else gets 404, delegated managers and admins included.

- `POST /api/v1/chat/channels/:id/messages` takes `{ciphertext, keyVersion}`, and `rootId` for a branch reply,
  and needs `send_messages`. A reader without it gets 403.
- `GET /api/v1/chat/channels/:id/messages?before=<id>&limit=50` pages backward, and `?after=<id>` pages forward.
  Branch replies are left out.
- `GET /api/v1/chat/messages/:id/replies` pages the replies to a message the same way.
- `PUT /api/v1/chat/messages/:id` takes `{ciphertext, keyVersion}` and is allowed for the author alone, while
  they hold `read_messages`. Another reader gets 403.
- `DELETE /api/v1/chat/messages/:id` is allowed for the author or a holder of `delete_messages`, while they hold
  `read_messages`.
- `PUT /api/v1/chat/messages/:id/saved` saves a live message to the caller's list. `DELETE` on the same path
  takes it off, and needs no access to the channel, since it only touches the caller's own list.
  `GET /api/v1/chat/saved?before=<save id>&limit=50` pages the list, most recently saved first.
- `GET /api/v1/chat/channels/:id/pins` lists the channel's live pinned messages, most recently pinned first,
  capped at 25. `POST /api/v1/chat/channels/:id/pins` with `{messageId}` pins a live message in the channel
  (`409` at 25 pins), and `DELETE /api/v1/chat/channels/:id/pins/:messageId` unpins it; both writes need
  `send_messages`, `delete_messages` or `manage_channel` alongside `read_messages` (`403` for a read-only
  `Viewer`).
- `GET /api/v1/chat/channels/:id/resources` lists the channel's standing resources, most recently attached
  first, capped at 25. `POST /api/v1/chat/channels/:id/resources` with
  `{keyVersion, ciphertext, nonce, signature?, signingPubKey?}` attaches a sealed resource (`409` at 25
  resources), and `DELETE /api/v1/chat/channels/:id/resources/:resourceId` removes the link from the channel
  without touching the underlying file or album; both writes need `manage_channel` alongside `read_messages`
  (or an admin reading a non-DM channel; `403` for readers without `manage_channel`).
- `GET /api/v1/chat/channels/:id/notices?before=<id>&limit=50` lists the channel's local system notices, newest
  first, capped at 100, each explicitly marked `encrypted: false`. Needs `read_messages` (`404` otherwise,
  non-member admins included; `400` on a direct message). `GET /api/v1/chat/notices/settings` reads household
  system notice settings, and `PUT /api/v1/chat/notices/settings` updates them (admins only, `403` otherwise).

## Attachments

A file attached to a message is encrypted on the sender's device under its own key, not under the channel key
(#2425). The channel key encrypts the message, and that message carries the file key, so anyone who can read
the message can open the file and a channel-key rotation leaves old files alone: their keys sit in messages
that were already sealed under the old version.

The file is split into 64 KiB chunks (the last one shorter). Each chunk is XChaCha20-Poly1305. Its 24-byte
nonce is a 16-byte prefix, random per file, followed by the chunk index as 8 big-endian bytes, so the nonce
is never stored beside the ciphertext. The additional data is:

```text
"quark-chat-file-v1" 0x00 || be64(chunkIndex) || be64(totalBytes)
```

`totalBytes` is the plaintext size. The bytes on disk are the chunks one after another, each ciphertext then
its 16-byte tag, and nothing else. Opening rebuilds each nonce from the prefix and the position, and checks
the result is exactly `totalBytes` long. A chunk swapped with another fails its tag. A file the Quark shortens
ends before the last chunk, or fails the last tag, and is refused. An empty file is zero chunks.

The prefix and the file key travel inside the message ciphertext. The Quark stores the sealed chunks and sees
how many bytes they are. It does not see the name, the media type, the thumbnail or the key.

The ciphertext is one file per attachment, addressed by an id the client chooses (64 lowercase hex characters):

- `PUT /api/v1/chat/channels/:id/attachments/:attachmentId` writes that file. It needs `attach_files`, which the
  Member preset carries and which needs `read_messages`. A reader without it gets 403. Anyone without
  `read_messages` gets 404, delegated managers and admins included. The same id a second time is 409.
- `GET` on the same path serves the ciphertext and honors a `Range` request. While `message_id` is null, only the
  account that uploaded the file can read it; anyone else gets 404. Once a row is bound, reading it needs
  `read_messages`, and anyone without that gets 404 too.

The Quark sees the ciphertext length and which channel and account uploaded it. It does not see the name, the
media type, or the key.

Posting a message carries its attachment ids in the clear: the server has to know which files to delete, while
the name, the media type and the key stay inside the ciphertext. Deleting a channel deletes its attachment
files. Deleting a message deletes the files bound to it. The chat SQL backup copies the `chat_attachments`
rows. The ciphertext files under `chat-attachments` in the data directory are archived beside the dump in the same
snapshot, as they are on disk, and come back when a backup drive is restored onto a replacement Quark (#5444).

4 GiB is the server's disk cap. It is not a limit on decrypting in the browser: the app opens one chunk at a time.

Saving an attachment to this device decrypts it here and hands the file to the same save other downloads use: the photo library for a picture or video on a phone, and the platform download otherwise (#3334). Saving it to my files decrypts it on the device and uploads the plaintext through the normal files upload, keeping both when the name is already taken. The Quark does not decrypt the attachment. The copy in my files is an ordinary file, not ciphertext.

## Link previews

A web address in a message can carry a small card: the page's title, its site name, a line of its
description and a small picture (#4637). The card is made once, by the sender's own device, and travels
inside the encrypted message like an attachment's thumbnail. A device that only reads the message never
contacts the linked site: fetching the page on display would tell that site who read the message, from which
network and when, which is what end-to-end encryption is there to prevent. #4408 sets the same rule for
Markdown images.

Who fetches the page:

- **The phone and desktop apps.** When the composer's first web address has stayed the same for a moment, the
  sender's device asks for that page with a plain GET: no cookies, no credentials, no referrer. It follows at
  most five redirects, reads at most 256 KiB and stops at the end of the page's `<head>`, and reads only the
  `<title>` and the Open Graph tags (`og:title`, `og:site_name`, `og:description`, `og:image`). It runs no
  script: the page is matched as text, with `<script>`, `<style>` and comments cut out before anything is
  read. If there is a picture, at most 2 MiB of it is downloaded and downscaled on the device to a PNG no
  wider or taller than 96 pixels and no larger than 6 KiB. The whole fetch gives up after five seconds. Any
  failure, slow page, huge page, error status or non-HTML answer means no card, never an error, and a fetch
  still out when the message is sent is dropped rather than waited for.
- **The web app makes none.** A browser will not let one site read another's pages, so a message sent from the
  web app carries no card. The web app shows cards made elsewhere.
- **The Quark never fetches pages.** No endpoint takes an address to fetch, so the Quark learns nothing about
  what is linked, and cannot be pointed at the home network.

The sender sees the card above the composer and can remove it with its **x**; the message then goes out as plain
text.

On the wire, a message with a card is the attachment JSON of [Attachments](#attachments) with no files and a
`preview` object:

```json
{"v": 1, "text": "read https://example.com/a", "attachments": [],
 "preview": {"url": "https://example.com/a", "title": "...", "site": "...", "description": "...",
             "image": "<base64 PNG>"}}
```

It is encrypted and bound like any message ([What the additional data binds](#what-the-additional-data-binds)),
so the Quark sees a ciphertext a little longer than the text alone and nothing else: the stored row and the API
are unchanged. An app from before previews reads it as a message with no files and shows its text. The whole
plaintext still has to fit in 16344 bytes; when the card would push it past that, its picture is dropped
first, then the card, and the text always goes.

Everything in the card but the address came from the page, so a reader treats it as untrusted:

- Text is cleaned on the reader's device as well as the sender's: control characters and the direction
  overrides that could reorder it are removed, whitespace is folded, and the title, site name and description
  are cut to 200, 80 and 300 characters. It is drawn as plain text, never as Markdown or a mention.
- The card always names the real host of its address beside the site's own name for itself, so a page that
  calls itself a bank still says where it is.
- A reader shows the card only while `preview.url` is the first web address in the message's text, found by
  the same rules the composer and the link styling use. A card for any other address is dropped, so a sender
  cannot attach one site's card to another site's link.
- The picture is drawn from the bytes in the message. A tap on the card opens the address the same way a tap
  on the link in the text does.

Editing a message (#2426) keeps its card while the text's first address stays the same, and drops it when that
address changes; an edit makes no new card. Search, copying and quote-replies read the message text, never the
card.

## Reactions

A reaction is encrypted like a message (#2426): XChaCha20-Poly1305 under the channel's current key, a random
nonce, `nonce || ciphertext` on the Quark. So the Quark knows *that* someone reacted, not with what. That is also
why the Quark can't restrict which emoji are allowed, now or later: the app's short list is the only curation.

The plaintext is the emoji in UTF-8, zero-padded to 64 bytes, so every reaction's ciphertext is the same 104
bytes and its length doesn't give the emoji away. A [household emoji](#household-emoji) is its `:name:`, at most 34
bytes, padded the same way; an app that has no picture for the name shows the name. The additional data binds a
reaction to where it was made:

```text
"quark-chat-reaction-v1" 0x00 || be64(channelId) || be64(keyVersion) || be64(messageId) || be64(userId)
```

So the Quark can't move a reaction to another message or channel, or pin it on another account, without it
failing to open. A reaction is deleted with the account that made it, so its user id is never cleared and can
be bound, unlike a message's author. Like a message, it doesn't stop the Quark dropping or replaying one.

### What the Quark sees

- **Who reacted to which message, and when.** Each reaction is its own row, so the Quark also sees how many
  reactions an account put on a message, and when one was taken back.
- Not which emoji, and not whether two reactions carry the same one.

### Rules

- Adding one needs `add_reactions`, and so does taking back your own. Removing someone else's needs
  `manage_reactions`, which the Moderator and Owner presets carry; like the other message permissions, both need
  `read_messages`, and anyone without it gets 404.
- An account may hold at most 20 reactions on one message, since the Quark can't tell a repeat from a new
  emoji. The app sends each emoji once and taps it again to take it back.
- Deleting a message deletes its reactions in the same statement that tombstones it, and a deleted message takes
  no new ones.

### Delivery

`chat_reaction_changed` carries the stored row when a reaction is added and only its id when it is removed. It
goes to the channel's readers alone, like the message events. There is no separate catch-up route: a page of
messages carries each message's reactions, and on every reconnect the app reads its loaded messages again from
the oldest, which also picks up deletions the socket dropped.

### Routes

- `POST /api/v1/chat/messages/:id/reactions` takes `{ciphertext, keyVersion}`.
- `DELETE /api/v1/chat/reactions/:id` removes one.

## Polls

A poll is a message (#3893): its question and options are in the message's ciphertext like any text, and a
`chat_polls` row beside it holds the settings the Quark enforces, in plaintext, because it has to read them.

- `closesAt`, optional: answers after it are refused. It has to be after the post and at most a year later;
  a time in the past, or further ahead, is refused when the poll is posted, so it is not born closed. Nothing
  runs at that time; an answer is checked when it arrives.
- `allowChange`: a second answer from the same account replaces the first, or is refused.
- `anonymous`: answers are served without the account that gave them, to every member, the author included.
- `resultsAfterClose`: until the poll closes, the author sees every answer and everyone else only their own.

A poll is closed once its author closes it by hand or `closesAt` has passed.

An answer is encrypted like a reaction: XChaCha20-Poly1305 under the channel's current key, a random nonce,
`nonce || ciphertext` on the Quark. The plaintext is padded to 4 KiB, so every answer's ciphertext is exactly
4136 bytes and the Quark refuses any other size: its length doesn't say which options were picked or how much
was written. The additional data binds it to its poll:

```text
"quark-chat-poll-answer-v1" 0x00 || be64(channelId) || be64(keyVersion) || be64(messageId) [|| be64(userId)]
```

On a poll that isn't anonymous, the answering account's id ends it, so the Quark can't pin an answer on
another account. An anonymous poll leaves it out, because its readers don't know whose answer they are
opening. So the Quark can't move any answer to another poll or channel, but on an anonymous poll it could swap
answers between the accounts that answered.

The plaintext is JSON keyed by the question's id, `{"q1":[0,2]}` for the options picked, `{"q1":"text"}`
for a written answer, `{"q1":3}` for a number or a rating, or `{"q1":"2026-11-04"}` for a date, zero-padded.
A poll with several questions carries one key per question. The question itself is the poll message's text:
`{"quark":"poll/1","questions":[{"id":"q1","type":"single","prompt":"…","options":["…"]}]}`, where `type` is
`single`, `multiple`, `text`, `number`, `date` or `rating`. A rating also carries `scale`, how many steps it
has, from 2 to 10. The app treats a message as a poll only when its text parses as that and the
Quark holds settings for it; anything else shows as text. It tallies the answers on the device.

A poll that asks who is coming to a calendar event (#5639) has one `single` question and an `event` beside
`questions`: `{"id":14,"title":"…","start":"…","end":"…","allDay":false,"location":"…"}`. The id names the event in
Calendar, and the rest is how it stood when it was posted. Each reader's app reads the event from Calendar with that
reader's own access and shows how it stands now. Calendar events are not end-to-end encrypted and every account with
Calendar sees one that isn't private, so the app offers this only in a channel every account reads, and never in an
anonymous one, where the event would name who planned it.

### What the Quark sees

- **That a message is a poll, its settings and its close time**, and when its author closed it.
- **Who answered which poll, and when**, and when an answer was changed. One row per account and poll. On an
  anonymous poll the row holds a voter tag in place of the account (see below).
- Never the question, the options, or what anyone answered.
- **For a poll about a calendar event, the event itself**, as Calendar stores it, and that an app reads that event when
  its channel is open. The Quark is not told which message it belongs to, but the timing gives a strong hint. Who is
  coming stays encrypted.
- **Anonymity hides names from the members, the author included, never from the running Quark.** It knows
  which account is asking while it handles an answer, because it has to refuse a second one and serve each
  account its own. Before #3942 it also stored the account beside each anonymous answer, so a member of the
  channel who could read the database or a chat backup, a household admin for one, could see who answered
  **and what**: every member can open every answer.

### Voter tags

An anonymous poll's answer stores no account id (#3942). The row holds a voter tag instead:

```text
HMAC-SHA256(voterKey, "quark-chat-poll-voter-v1" || be64(messageId) || be64(userId))
```

`voterKey` is 32 random bytes the Quark makes the first time it needs it, at
`<data dir>/secrets/chat-poll-voter.key` (directory `0700`, file `0600`). It is never in the database. It is
outside the files directory, so no snapshot copies it, it is not in `chat_backup.db`, and a bundle does not
carry it. The tag is unique per poll, which keeps one answer per account, and the Quark finds the caller's own
answer, `mine`, by computing the caller's tag. The `id` an anonymous answer is served under comes from its tag.

What the tag hides, and what it does not:

- **The database alone, a chat backup, a bundle, or a PostgreSQL dump no longer ties an anonymous answer to
  an account.** With the tag and no key, trying every account id does not help.
- **The database and the key file together do.** Anyone who holds both, someone with a shell on the device or
  its disk in hand, can compute every account's tag for every poll and match the answers. The key sits beside
  the database in the data directory, so this protects the copies of the data, not the device.
- **The running Quark still sees who is answering**, as above.
- **Older copies keep what they had.** Snapshots taken before the upgrade still hold the account ids, and on
  SQLite the converted rows' old bytes can stay in the database file's free pages until SQLite reuses them.
- **Answers stored before the upgrade** named their account. The server gives each its tag and clears the
  account id at start, before it serves anything, and logs how many it changed.
- **A deleted account's anonymous answers go too.** No cascade can find them, so the delete computes the
  account's tag for every anonymous poll and removes those rows; an account given the same id later does not
  inherit them.
- **A restore onto another Quark, or after the key file is lost, forgets who answered.** The answers come back
  and still count, but the tags no longer match anyone: nobody sees their own as `mine`, and an account that
  had answered a poll still open can answer it again. A restore onto the Quark that wrote the backup keeps all
  of it. Several servers sharing one PostgreSQL database need the same key file.
- **A saved export is plaintext on the Quark.** When a member saves a poll's results as a file, the app has
  decrypted them, and the file in their Quark files is as readable to the Quark as any other file.

### Rules

- Posting a poll needs `send_messages`, as any post does; the settings go in the same transaction as the message.
  A field of the wrong type, or a field the Quark does not know, is refused. Single or multiple choice lives in
  the ciphertext, and the app checks it when it tallies, so the Quark does not pretend to have accepted it.
- Answering needs `read_messages` and `add_reactions`. A closed poll answers 409, and so does a second answer
  when `allowChange` is off.
- Reading the answers needs `read_messages`, and follows `anonymous` and `resultsAfterClose`. The caller's own
  answer is marked `mine`.
- An anonymous poll's answers omit `createdAt` and `updatedAt`. Their `id` stays put when that account changes
  its answer, and it is not the row id, so it does not show who arrived first. The list is ordered by
  ciphertext, not by arrival.
- Only the author closes a poll, and closing it again changes nothing.
- Deleting a poll message deletes its settings and its answers in the statement that tombstones it.

### Delivery

`chat_poll_answer_changed` carries the stored answer, never marked `mine`, for a poll that names who answered.
It goes only to the readers who may see that answer: every reader, or while a `resultsAfterClose` poll is open
only its author and whoever answered. An anonymous poll sends `chat_poll_answers_changed` instead, naming the
poll and not the answer, so a client reads the answers again; while a `resultsAfterClose` anonymous poll is
open, that note waits for a clock boundary a minute or two out before it reaches the author, and the person
who answered hears it at once so their other devices catch up. The note still says that the set of answers
changed around the time it arrives. `chat_poll_closed` goes to the channel's readers when the author closes
it; a poll that closes by time sends nothing. A page of messages carries each poll's settings, whether it is
closed, and the answers the caller may see.

### Routes

- `POST /api/v1/chat/channels/:id/messages` takes an optional
  `poll: {closesAt?, allowChange, anonymous, resultsAfterClose}`.
- `PUT /api/v1/chat/messages/:id/answer` takes `{ciphertext, keyVersion}`.
- `GET /api/v1/chat/messages/:id/answers` lists the answers the caller may see.
- `POST /api/v1/chat/messages/:id/close` closes a poll for its author.

## Read markers

A read marker is how far an account has read in a channel (#2424): one row per account and channel, holding the
id of the newest message read. The app moves it when a channel is viewed at the bottom, and it never moves
backward. Unread counts come from it: the channel list carries, for each channel the caller holds `read_messages`
on, how many messages after their marker someone else wrote and nobody deleted.

### What the Quark sees

- **Which message each account has read up to in each channel.** That is new metadata: roughly when someone last
  looked at a channel, never what they read.
- Counting needs ids, authors and tombstones, all of which the Quark already holds. It opens no ciphertext.
- **Which reply each account has read up to in each side conversation** (#4349), in
  `chat_branch_read_markers`, one row per account and root. Like a channel's marker, it says roughly when someone
  last looked at a branch, and with it, which branches an account has opened at all.
- **Who is involved in a branch** is computed, not stored: the root's author and whoever has a live reply there,
  both of which `author_id` and `root_id` already said.
- A chat backup (#2428) leaves read markers out, both kinds, so a restored Quark starts with everything unread.

### Delivery

`chat_read_marker_changed` carries the channel, where the marker stands, and the unread count past it. It goes to
the sessions of the account whose marker moved and to no one else, admins included, so reading on a phone clears
the count on the web without telling the channel who has read what. A message arriving or being deleted changes
a count too; the app hears those through the message events and adjusts, or reads the channel list again.
A branch's marker moving sends the same event with `rootId`, and `unreadCount` is then the branch's.

### Mentions

A mention (#2623) is the text `@name` inside the encrypted message, and nothing else. No list of mentioned
accounts travels beside the ciphertext, so the Quark never learns who was mentioned, and a client that knows
nothing of mentions shows the text as it was typed.

- The app finds mentions after decrypting, by matching `@name` against the names of the channel's readers. The
  composer suggests those names, and a message that mentions the signed-in account is highlighted.
- A name is matched as the member list spells it now. Renaming or removing an account stops its old mentions
  from being drawn as mentions; the text stays.
- A mention is not authenticated beyond the message it sits in, so the limits on authorship above apply to it
  too.
- `@everyone` (#4293) mentions every member, but only from an author holding `mention_everyone` on the channel,
  which the Moderator and Owner presets carry. The Quark stores the permission and never enforces it, since it
  cannot see the text: each reading device checks the author's set in the member list it already loads and
  otherwise shows `@everyone` as plain text. No new account may be named `everyone`.

A mention badge on a channel that isn't open is counted on the app alone (#3157): it decrypts the newest page of
each channel with unread messages and counts the ones that mention the account, and keeps nothing it decrypted.
Side conversations (#4349) keep the same trust model: the Quark reports how many unread replies each channel has
in branches the account is involved in and in all the others, and the app decrypts the newest page of each branch
with unread replies to count mentions. A mention there counts toward the channel's badge even in a branch the
account never touched. The Quark still never learns who was mentioned.

A channel can alert on mentions only (#5629). The Quark stores that choice in the account's settings
(`mentionsOnlyChatChannels`), so it knows which channels are set that way, but not which messages mention anyone. The
device opens each new message itself and alerts when it finds the account's name, or its alias in an anonymous channel.
The alert says **You were mentioned in #family**, naming the channel, and never the text. A message the device can't open raises no
alert, and the Quark sends no push for such a channel, since it could only wake the phone for every message.

### Routes

- `PUT /api/v1/chat/channels/:id/read` takes `{messageId}` and needs `read_messages`: anyone else gets 404,
  delegated managers and admins included, and so does an id that names no message in the channel.
- `PUT /api/v1/chat/messages/:id/read` takes `{messageId}`, a reply in the side conversation of message `:id`,
  under the same rules (#4349).
- `GET /api/v1/chat/channels` carries `unreadCount`, `branchUnreadCount` (involved branches) and
  `otherBranchUnreadCount` (every other branch) on each channel.

## Direct messages

A direct message (#2423) is a channel of kind `dm`: no name, and a fixed set of accounts, each holding the Member
set (`read_messages`, `send_messages`, `add_reactions`, `attach_files`). Its keys, grants, events and messages take
the channel path above unchanged, so everything said there holds. `POST /api/v1/chat/dms` opens the one for a set
of accounts, or makes it.

### What the Quark sees

- Who is in a direct message with whom, and when it was opened. `dm_key` stores the accounts' ids, sorted, so the
  same people always land in the same conversation. It keeps the id of an account since deleted.
- Whether a direct message was started by adding people to another one (`forked`). The request that opens it
  names the one it came from, and the Quark checks the opener is in it and that everyone in it stays, but stores
  only the flag. The app draws the line that says so from the flag and the opener; nobody can write it into a
  conversation as a message, and it is not counted as unread.
- Everything the channel sections list: who posts when, key versions and grants.

### Rules

- **Members never change.** Nobody is added, removed, or leaves, and a direct message has no name to change and
  can't be deleted: those routes answer 400. Adding someone means opening a new direct message with the bigger set,
  so a newcomer never holds a key to history written before they were in it.
- **Admins get no pass.** An admin outside a direct message gets the same 404 as anyone else on every channel
  route, editing and typing included, it is left out of `GET /chat/channels?all=1`, and its
  `chat_channel_changed` events skip them, as its message, edit and typing events do. Since this
  change, `chat_key_needed` and `chat_key_granted` skip every admin outside the audience too, for any channel: they
  hold no key to act on.
- **A deleted account** drops out of the member rows. The others keep the conversation and its history. Opening one
  with the same people who are left starts a new conversation, because the stored key still names the deleted one.
- **A restore** leaves `forked` out, so a restored conversation loses that line. It works `dm_key` out again from the restored members' new ids. A direct message that lost an account
  the restoring Quark doesn't have keeps no key: its people keep its history but can't reopen it by picking them.

## Voice rooms

Every channel and direct message has one voice room (#5842), except [anonymous channels](#anonymous-channels), where a
voice would give a person away. Sound, and the picture of anyone whose camera is on (#5845), go through the Quark, never
straight from one device to another, and the Quark can't play or show them: each app encrypts its own before sending it,
frame by frame, with a key only the channel's members can derive. Nothing is recorded: the Quark keeps no sound and no
picture, and the app has no way to record a room.

The Quark passes the sound along with LiveKit, which it runs itself (see
[the backend architecture](architecture/backend.md#voice-rooms)). WebRTC's own encryption ends there, so what keeps the
Quark out is the frame encryption. There is no unencrypted fallback: an app or browser that can't encrypt doesn't join.

### Frame encryption

This is the frame encryption of the WebRTC plugin (`FrameCryptor`), with AES-GCM. It does what SFrame does, in a format
of its own. The key comes from the channel key (`lib/services/chat_crypto.dart`, `chat_room_keys.dart`):

```text
frameKey = HKDF-SHA256(channelKey[version],
             info = "quark-chat-room-v1" 0x00 || be64(channelId) || be64(version) || be64(userId) || joinId)
keyIndex = version mod 16
```

The plugin runs that through HKDF once more for the AES key.

- **Each person sends under a key of their own, and a new one each time they join.** `joinId` is 16 random bytes, new
  for every join. The plugin builds its nonces from the stream and its timestamps, so a key used for a second stay
  could repeat one. For the same reason the app joins again under a new `joinId` after a dropped connection, and after
  12 hours in a room.
- **When the channel key rotates**, each app sends under the new version as soon as its grant arrives. Listeners keep
  the keys of the newest 16 versions, so sound under the old key plays until everyone has moved. Someone removed from
  the channel is cut off by the Quark at once, and can't decrypt what is sent under the new version.
- **Every stream gets its encryption before the connection may send or play anything**
  (`lib/services/chat_room_peer_connection.dart`). If one can't, the connection fails. The microphone stays off until
  the first encrypted frame has gone out.
- **Switching microphones keeps the stream and its encryption.** Only what is recorded into it changes, and a new
  microphone is silent until it is in place.
- **A camera is one more stream under the same key** (#5845), or two: a small and a large size of the same picture. Each
  has a number of its own, which is part of every nonce, so no nonce is used twice. Turning the camera off and on again,
  or moving to another one, keeps the streams and their encryption, so their timestamps go on counting. A camera's
  timestamps repeat after about 13 hours, which is why nobody stays under one `joinId` for more than 12.
- **A camera is dark until the first encrypted frame has gone out**, as the microphone is silent.
- **A picture that doesn't decrypt is never shown.** The person's avatar covers it. That says nothing about their voice,
  which goes on if it decrypts.
- **Nothing the Quark sends plays unless it decrypts.** LiveKit's own client accepts a marker from the server for frames
  to play as they are. Quark's app doesn't use that code, since a hostile Quark could play sounds into a room with it.
- **The first byte of each frame is not encrypted**, only protected against changes. It describes how the sound is
  encoded, such as the length of the frame. Of a picture it is the first 10 bytes of a frame that stands on its own, with
  its width and height, and the first 3 of any other, which the Quark reads to know which size to pass on.

### Announcements

The Quark says who is in a room, so an app needs proof of whose sound it is about to play. Each join carries a signed
announcement, sealed under the channel key:

```text
body         = JSON {joinId, joinedAt}
signature    = Ed25519("quark-chat-room-join-v1" 0x00 || be64(channelId) || be64(userId) || BLAKE2b-256(body))
announcement = nonce || XChaCha20-Poly1305(channelKey, signature || body,
                       aad = "quark-chat-room-join-v1" 0x00 || be64(channelId) || be64(keyVersion) || be64(userId))
```

An app plays someone only when their announcement opens, is signed by the identity key this device has pinned for them,
names the `joinId` the Quark lists, and is dated within 24 hours. So comparing safety numbers in Chat
([Identity verification](#identity-verification-2748)) covers voice rooms too. Anyone who fails the check stays in the
list with "You can't hear them: Quark couldn't confirm their encryption key."

<!-- cspell:ignore Insertable -->

### In a browser

- **A page needs `https` or `localhost`** before a browser lets it use a microphone, and the browser has to let a page
  encrypt sound before it is sent (`RTCRtpScriptTransform` or `createEncodedStreams`). Where either is missing, a line
  under the channel's header says so and there is no button.
- **The encryption runs in a worker**, `web/e2ee.worker.dart.js`, compiled from the plugin and served by the Quark.
- **Every connection asks for `encodedInsertableStreams`.** Some Chromium versions otherwise accept the encryption step,
  never run it, and send and play the stream unencrypted. With the setting, a stream nothing encrypts is silent.
- The page and the worker come from the Quark, so in a browser a malicious Quark is as able to listen as it is to read
  messages. See [the threat model](#what-it-doesnt-protect-against-1).

### What the Quark sees

- **Who is in a room, since when, and the address each connects from.** Its list of who is in each room is in memory
  only and is gone when the Quark restarts. No table holds it.
- **Joins and leaves in the access log.** Like every request, `POST /chat/channels/:id/room/join` and `/leave` are
  logged with the channel's id, the time and the address they came from. The account is not in the line. The room's token
  is taken out of the logged address of the audio connection, and what LiveKit prints is thrown away because it names
  accounts and addresses.
- **Roughly who is talking, and when.** Apps send next to nothing during silence, so the size and timing of what each
  person sends gives it away. The header that would say outright how loud each packet is gets left out.
- **Whose camera is on**, who is being shown whose picture and how large, and roughly how much moves in it.
- **Not who is muted or what is said.** Mute isn't announced: each app works out who is talking from the sound it
  decrypted, and a muted person looks like a quiet one.

The channel's readers see who is in its room, whether they join it or not (`chat_room_changed` carries the account ids).
Nobody else does, and that includes an admin who can't read the channel. No other company's server is asked to find a
route, so none learns a caller's address that way. Away from home the sound goes through the same tunnel as everything
else, whose operator sees addresses, times and amounts of data, as it does for the rest of Quark.

### Rules

- `read_messages` lets an account listen and `send_messages` lets it talk. Losing the first removes it from the room at
  once, as turning off or deleting the account does, and losing the second stops its sound.
- An account is in one room at a time. Joining from another device leaves the first.
- A room that is full refuses the next join with 409, as an anonymous channel does. So does multi-instance mode, unless
  `QUARK_VOICE_SINGLE_SERVING` says that one instance serves at a time.

### "Ada is in voice"

The first person into a direct message's empty voice room also posts an ordinary encrypted message (#5944):
`{"v":1,"text":"Ada is in voice","attachments":[],"room":{}}`. An app from before voice rooms shows the text. The Quark
asks for the message in its answer to the join, because it knows the room was empty, but the app writes and encrypts it,
and the Quark can't tell it from any other message. It is a notice and proves nothing about who is in the room. The app
draws the name of the account that sent it, not the name in the text, so nobody can say that someone else is in voice.

### What it does not stop

- **A member who works with a hostile Quark can imitate another member's voice stream**, because every member can
  derive every frame key of the room.
- **A hostile Quark can play back sound it kept from a room**, without knowing what it says, to someone who joins later.
  The announcement has to come with it, so it can be at most 24 hours old.
- **A hostile Quark can drop or delay sound, refuse a join, and leave someone out of the list.**
- **A member can record what they hear and see** with something other than Quark.

### Routes

| Route | Purpose |
| --- | --- |
| `GET /chat/rooms` | The rooms with someone in them, of the channels the caller reads, and whether this Quark has rooms at all |
| `GET /chat/channels/:id/room` | Who is in one room, each with their `joinId` and announcement |
| `POST /chat/channels/:id/room/join` | Join with a `joinId` and an announcement; answers with a token that opens this one room for a minute |
| `POST /chat/channels/:id/room/leave` | End the join named by `joinId` |
| `POST /chat/channels/:id/room/remove` | Take another account out by its `joinId`; needs `send_messages`. Their app can't rejoin by itself, but they can |
| `GET /chat/rooms/signal/*path` | The audio connection's signaling, passed on to LiveKit after checking the session and the token |

## Anonymous channels

A channel created with `anonymous: true` (#2949) shows its members to each other only by pseudonym. Each account
that appears in it gets a per-channel pseudonym the first time the Quark needs one: an opaque id, random and
negative so it never names an account, and an alias, `Anonymous 4821` until someone renames it. Both live in
`chat_channel_pseudonyms`. The flag is set when the channel is created and never changes, so nothing written under
an account is ever served under a pseudonym, or the other way round. A direct message is never anonymous.

### Who sees what

- **A member without `manage_members`** never gets another account's id or username from the channel. The member
  list gives each account its pseudonym as `userId`/`id` and its alias as `name`/`username`, with no
  `avatarUpdatedAt`, ordered by alias. A group row carries no `users`: every active account the rows reach is
  its own account row instead, with its effective set, so a group of one, or the groups a pseudonym is in, never
  points at an account listed by its id in a channel that isn't anonymous. The channel list gives `createdBy` as
  the creator's pseudonym and the caller's own pseudonym as `selfId`.
- **An admin, and a holder of `manage_members`,** see the account beside its `pseudonymId` and `alias` in the
  member list, and may rename any alias with `PUT /api/v1/chat/channels/:id/members/alias`, by account id or
  pseudonym.
- **Every member may rename themselves** on the same route, naming their own `selfId` (or account id). Naming
  anyone else without `manage_members` is 403, whether or not the id is someone's, so it says nothing about who
  is in the channel. Aliases are unique in a channel whatever their case, and are never an account's username or
  [nickname](#nicknames-and-aliases) in any case, drawn ones included; a rename sends `chat_channel_changed`.
- **Everything else carries the pseudonym, for every viewer, privileged ones included:** a message's `authorId`,
  a reaction's and a poll answer's `userId`, a key version's `createdBy`, a grant's `userId` and `grantedBy`, a
  pending grant's `userId`, an event's `actorId` and payload, and `chat_typing`'s `userId`, on the routes and on
  the socket alike. One value per field is what lets a signature or additional data verify for everyone. A
  privileged viewer reads who is behind it off the member list.
- **Ids the Quark takes back** (a grant's recipient, the account to set, remove or rename) may be a pseudonym. A
  pseudonym nobody holds names no one and is answered like a stranger's id; a member renaming anyone but
  themselves gets the same 403 for both. A grant must name the pseudonym: an
  account id there is 400, so a member cannot probe account ids through grants.

### What changes on the wire

In an anonymous channel the app puts its `selfId` wherever it would put its own account id:

```text
grant:        ... be64(recipientPseudonym) ...       signed by the granter, verified by the recipient
reaction:     ... be64(messageId) || be64(pseudonym)  additional data
poll answer:  ... be64(messageId) || be64(pseudonym)  additional data, when the poll isn't anonymous
event:        ... be64(eventId) || be64(actorPseudonym) || kind 0x00 || payload
```

The constructions themselves are unchanged; only the id in them is the pseudonym. A message's additional data,
a side conversation's reply's included, binds no account, so it is the same in an anonymous channel. A member event's payload is
written with the pseudonym as `userId` and the alias at that time as `name`, so the signed bytes never hold an
account. Creating a key version checks the caller's own grant against their pseudonym, and uploading grants checks
each against the recipient pseudonym it names. A pseudonym never changes, even when its account leaves and comes
back, so what it bound stays verifiable; renaming changes only the alias, so an event keeps the alias it was
signed with.

This is a break, which Quark takes because it is pre-release: an app from before #2949 binds its account id in an
anonymous channel, so its reactions and answers there fail to open for everyone else, its grants and events fail
to verify, and the Quark refuses its own grant of a new key version. Channels that aren't anonymous are unchanged.

Mentions are `@username` inside the ciphertext, which the Quark never reads; in an anonymous channel the app
mentions by alias.

### Per-channel keys

Identity keys are per account, so in an anonymous channel the app never uses them. It derives a second identity
for each anonymous channel from the account's seeds, keyed on the channel id, with HKDF-SHA256:

```text
prk      = HKDF-Extract(boxSeed || signSeed)
boxSeed' = HKDF-Expand(prk, "quark-chat-anon-box-v1:<channelId>", 32)
signSeed' = HKDF-Expand(prk, "quark-chat-anon-sign-v1:<channelId>", 32)
```

The channel identity's X-Wing key comes from `boxSeed'` exactly as the account's comes from `boxSeed`.

`ChatCrypto.channelIdentity` is the construction. Every device holding the account's seeds derives the same keys,
so nothing new is stored, wrapped or synced. Channel ids are never reused, so no two channels share keys.

The app publishes the public halves with `PUT /api/v1/chat/channels/:id/keys/me`
(`{boxPublicKey, signPublicKey, kemPublicKey}`, 32, 32 and 1216 bytes, base64), which answers the caller's `selfId` and makes the
pseudonym if it is the first. It publishes for every anonymous channel it lists, once per session, and for a
channel it manages without being listed in it, as an admin outside a channel does. The Quark keeps the keys on the
pseudonym's row, `box_public_key`, `sign_public_key` and `kem_public_key` in `chat_channel_pseudonyms`. Publishing the same keys again
does nothing; other keys are 409 until the account's identity changes, which clears them on every channel and the
app publishes again. A channel that isn't anonymous is 400. Anyone the channel's rows give a set may publish, and an
admin in any channel but a direct message; anyone else gets 404.

In an anonymous channel the Quark then reads those keys wherever it would read the account's: a pending grant's
`kemPublicKey` is the recipient's channel X-Wing key, and a member is pending only once they have published one. A
grant, an own grant of a new version, and an event are checked against, and stored with, the caller's channel
signing key as `granterSignKey` or `signerSignKey`. A caller who has not published gets 404, and a signature made
with the account key is 400. `GET /api/v1/chat/keys/:userId` is unchanged and serves account keys only, which
nothing in an anonymous channel matches.

The app trusts the Quark for this binding exactly as it does for account keys: a grant or event verifies against
the key the Quark copied in beside it, and nothing proves that key is the actor's.

### What it does not hide

- **The Quark knows everything.** It maps every pseudonym to its account and sees who posts, reacts and answers,
  as in any channel. Anonymity is from the other members, not from the server or its operator, nor from anyone
  with the database or a backup, which carry `chat_channel_pseudonyms`.
- **The Quark still knows each pseudonym's account.** Per-channel keys keep public keys from linking a pseudonym to
  an account for the members; the Quark holds the pseudonym's row, keys included, beside its account.
- **The account's seeds unlock every channel key.** Anyone holding an account's seeds, its unlocked app or its
  password, can derive the keys for every anonymous channel it is in and match them against what those channels
  show.
- **A member is granted the key only once their app has published channel keys.** Someone added while every
  device of theirs is offline, or running an app from before per-channel keys, stays pending and reads nothing.
- **Privileged members see through it.** Whoever holds `manage_members`, and every admin, can read the mapping.
  Being given `manage_members` reveals every member to you.
- **Sets and later accounts.** Each account's effective set is visible, so a set only one group gives can still
  hint which group an account is in. An alias is checked against usernames when it is set or drawn; an account
  created afterwards may take a username an alias already is.
- **The names people pick.** A member may rename themselves to anything unique that isn't a username, including
  a name that hints at who they are, or their real name. That is their choice; the Quark only stops an alias from
  being an account's username.
- **What people write.** How someone writes, when they are online, or what they know can give them away. The
  Quark hides ids, not behavior.

## Nicknames and labels

A person may choose a **nickname** (#5386), which chat shows in place of their username in every channel and direct
message, and a **label** for each chat, a short line beside their name in that chat only. Both are theirs to set.
An admin can clear someone's nickname or label and can never set one. Neither grants anything, and neither shows in
an [anonymous channel](#anonymous-channels).

### What the Quark sees

- **Both, in plain text**, as it sees usernames and channel names: `chat_nicknames` holds one nickname an account,
  and `chat_channel_labels` one label an account and channel. They are in the database, its backups and its bundles.
  Reading them is what lets the Quark refuse a nickname somebody else has. The previous nickname is not kept, and
  deleting the account deletes both. A label stays stored when its account leaves the channel, and shows again if
  they come back.
- Restoring chat alone from a backup brings labels back and leaves nicknames as they are on the Quark it goes to.
  Restoring the whole database brings both.

### Who sees what

- `GET /api/v1/chat/nicknames` gives every active account's nickname, beside its id and username, to anyone with
  Chat. Any signed-in account can already list those ids and usernames. **No other route or event carries a
  nickname**: the app puts them over the ids and usernames it already has.
- A label comes with its account in the member list of that one channel, so only those who can read the list see it.
- `chat_nicknames_changed` says a nickname changed, and nothing of whose, to every open app.
  `chat_channel_changed` tells a channel's members a label did.

### What a name may be

The Quark checks a nickname before storing it, and the app shows it as the Quark answers.

- It is normalized (NFKC), so a full-width `Ｂｏｂ` is `Bob`, trimmed, and runs of spaces become one. What is left
  has 1 to 32 characters.
- It holds letters, their marks, numbers, spaces, and `.`, `'`, `-` and `_`, with a letter or number among them. That
  leaves out control characters and line breaks, bidirectional overrides, zero-width and other invisible characters,
  `@`, the comma between people in a direct message's name, and symbols that could pass for a badge.
- At most three combining marks follow one another, so a name can't be drawn over its neighbors.
- A word doesn't mix Latin letters with Cyrillic or Greek ones, which have letters that look the same.
- `everyone`, alone or as the first word, is refused, since `@everyone` [mentions everyone](#mentions). So are the
  words the app shows in place of a name (`You`, `Someone`, `Former member`, `Deleted account`) and `Anonymous 4821`,
  which is what an anonymous channel calls people.
- It can't be, ignoring case, another account's username, waiting, disabled and invited accounts included, or another
  account's nickname. One's own username is allowed, so `james` can go by `James`. The other way round, a new account can't take a username that is somebody's nickname. Whoever
  asks for it, signed in or not, gets the answer a taken username gets.

A label has at most 32 characters, with no line breaks and nothing invisible. It may hold symbols and emoji, and two
people may have the same one, since it names nobody and the app draws it apart from the name.

### Nicknames and aliases

An alias must not give its account away, and a nickname must not help. Each path was looked at both ways:

- **A nickname shown in the channel.** The routes and events of an anonymous channel never hold one, for any viewer.
  An admin or a holder of `manage_members`, who sees the account behind an alias, sees its username there.
- **The change event.** Publishing `chat_channel_changed` to the channels of whoever changed their nickname would
  tell an anonymous channel's members that one of them is the account whose nickname just changed. The event goes to
  everyone instead and names nothing.
- **An alias equal to a nickname** would let its holder pass for that account, so it is refused, whoever asks and
  whether or not the account is in the channel, by the same answer as an alias somebody there already has. Nicknames
  are no secret, so that says nothing new. It includes one's own nickname, as it includes one's own username.
- **A nickname equal to an alias** would let someone claim to be the person behind it, or make the channel take a
  bystander for them. It is refused, by the same answer as a username or nickname that is taken. The account that
  goes by the alias gets that answer too: were its own alias allowed, taking it would prove whose it is.
- **What the refusal gives away.** Someone who tries a name that is in no list of usernames or nicknames and is
  refused can guess that it is an alias in some anonymous channel, or the username of an account that is waiting,
  disabled or invited. They don't learn which, in which channel, or whose. Letting the nickname through instead
  would hide that and allow the false claim above, which does more harm. Default aliases can't be counted this way:
  `Anonymous 4821` is refused before any alias is looked at. Trying names is
  [rate-limited](#rate-limits).
- **Labels** are refused in an anonymous channel, `400` whatever account is named, since `Treasurer` can say who an
  alias is.
- **Two requests at once** can't get a nickname and the same alias or username through: every write of one of the
  three takes the same lock.

### Mentions and identity

- A [mention](#mentions) stays `@username` inside the ciphertext, so the message format is unchanged and an older app
  reads it. The app turns `@nickname` into `@username` before it encrypts, and draws the nickname. A message holding
  the text `@nickname` mentions nobody.
- Safety numbers, key-change and identity warnings name the account by its username, so a nickname can't be used to
  pose as someone there.

### What it doesn't protect against

- **Names that look alike.** A nickname one letter away from yours, or written wholly in another alphabet that looks
  like it, is allowed. The member list shows the username beside each nickname, and a username can't be copied.
- **A name let go.** A cleared or changed nickname can be taken by somebody else, and older messages show the current
  one.
- **What someone picks.** A nickname much like one's own alias is a hint. The Quark only refuses the same one.

### Routes

- `GET /api/v1/chat/nicknames`, and `PUT /api/v1/chat/nickname` with `{nickname}` for one's own; blank clears it.
- `DELETE /api/v1/chat/nicknames/:userId` clears someone's, for an admin.
- `PUT /api/v1/chat/channels/:id/label` with `{label}` sets one's own label in a chat one is in; blank clears it.
- `DELETE /api/v1/chat/channels/:id/labels/:userId` clears someone's, for an admin. A direct message is 404 to an
  admin outside it.

## Household admin controls

Running chat for a household needs calm maintenance remedies — unsticking a channel waiting for a key grant,
handing over a channel whose creator left, or removing a departing member from private channels — without
turning a household admin into a content moderator or breaking end-to-end encryption (#3555, #5552).

### What a household admin sees

- **Named channel metadata and storage.** For each named channel (`kind = 'channel'`), the admin overview reports
  the channel's name, privacy and anonymity flags, active member and owner (`manage_channel`) counts, live message
  count, aggregate ciphertext bytes, and attachment bytes, plus household totals summed across named channels only.
- **Key-grant and ownership health.** For each named channel, the overview reports the latest key version (`0`
  before any key exists), how many active readers (`read_messages`) hold a valid current-format grant (#5244) for
  that version, how many active readers are still missing it (`waitingForKeyHolder`), and whether a non-default
  channel has zero active `manage_channel` holders (`needsOwner`, for example after a sole owner's account was
  deleted).
- **Bounded 90-day channel activity record.** Admins can page recent system events (`member_set`,
  `member_removed`, `key_created`, `retention_set`) across named channels, newest first. Any event stored without a
  client Ed25519 signature reports `verified: false` so server-recorded or unsigned actions are shown explicitly as
  unverified. On an anonymous channel, the cross-channel admin event feed omits `actorId` and `actorName` so it
  does not unmask pseudonymous actors. The hourly retention sweep trims `chat_channel_events` rows older than 90
  days so household metadata retention stays bounded.

### Privacy guardrails (what an admin never gets)

- **Never plaintext or decryption keys.** No admin endpoint decrypts message ciphertext, attachments, reactions,
  standing resources, or poll answers, and being an admin grants no channel key.
- **Never direct messages.** Direct messages (`kind = 'dm'`) are excluded from the admin overview, storage totals,
  channel events feed, ownership handover, and multi-channel removal, so neither their existence nor their byte
  totals leak through household summaries.
- **Never private reading activity.** Admin routes never read or expose `chat_read_markers`,
  `chat_branch_read_markers`, or another account's saved messages.
- **Never a silent join.** Handing over ownership of a channel records a `member_set` event in
  `chat_channel_events` and publishes `chat_channel_changed`, and removing an account across non-default channels
  records `member_removed` events (plus `member_set` when ownership is handed over first), drops that account's key
  grants and join points on each removed channel, and notifies channel members visibly.

### Routes

All require a household admin (`403` otherwise):

- `GET /api/v1/chat/admin/overview` returns named channel storage, member/owner counts, key health, household
  totals, and active household members with their direct non-default channel counts.
- `GET /api/v1/chat/admin/events?before=<id>&limit=50` pages named-channel system events newest first, with
  `verified` and `retentionDays: 90`.
- `POST /api/v1/chat/admin/channels/:id/transfer-ownership` with `{userId}` grants full Owner permissions on a
  named channel to an active account under the channel lock and records a visible `member_set` event.
- `POST /api/v1/chat/admin/users/:userId/remove-from-channels` with `{transferOwnershipToUserId?}` removes the
  account's direct membership rows, key grants, and join points from all non-default named channels, refusing with
  `409` if any channel would be left without an owner unless `transferOwnershipToUserId` names another active
  account to take ownership first.

## The vault

The password vault (#3456) is end-to-end encrypted with the same two secrets, one vault per account. The app makes
a random 32-byte vault key and stores it on the Quark only wrapped, in the format of an identity wrap: under
`vaultWrapKey` and, when the app has the phrase, under `phraseVaultKey`, both over the auth salt, in a
`vault_keys` row beside `kdf_params` (`argon2id13+hkdf-sha256+recovery` with a phrase wrap,
`argon2id13+hkdf-sha256` without). Each item, entry or folder alike, is XChaCha20-Poly1305 under the vault key
with a fresh random nonce, and its additional data binds what it is and the layout of its plaintext:

```text
ad = utf8("quark-vault-item-v1") || 0x00 || formatVersion as one byte
```

So a chat wrap does not open as an item, and an item re-labeled with another `formatVersion` does not open at all.
`AccountCrypto.encryptVaultItem` in `lib/services/account_crypto.dart` is the construction. The Quark stores the
ciphertext, the nonce and `formatVersion`, and nothing else about an item.

- **Unlock.** The vault opens with the login password, which derives `vaultWrapKey` in the app; there is no
  separate vault password. A wrong password fails to open the wrap and sends nothing. The open key and the
  decrypted items live in memory only, and are forgotten on lock, after 15 minutes idle, and at sign-out.
- **Credential changes.** A password change, a recovery and a new recovery phrase send the vault key re-wrapped as
  `vaultKey` beside `chatKeys`, stored in the same transaction. The phrase wrap is kept across a password change.
  Setup sends the login password's auth key beside the wraps, and the Quark re-confirms it before storing the key,
  so the password wrap is always under the login password that these flows re-wrap from. Setup takes the recovery
  phrase as an optional field and, when it is filled in, sends its derived `recoveryKey` beside the phrase wrap with
  `PUT /api/v1/vault/key`; the Quark verifies that key against the account's stored hash before writing anything,
  refusing a mistyped phrase before any vault key is stored (#3530). A vault set up without the phrase has no phrase
  wrap until the user adds one from the Vault/Chat **Add recovery phrase** prompt (`PUT /api/v1/auth/recovery-key`
  with `currentRecoveryKey`) or rotates the recovery phrase; until then a recovery cannot open it, and the recovery
  and locked-vault screens warn the user accordingly.
- **The vault key is never replaced.** A credential change re-wraps the same key. Someone who has an old password and
  a copy of the database from when it worked can take the vault key from it, and with a newer copy can read items
  saved after the password changed. Starting the vault over makes a new key, but erases every item. Rotating the key
  in place waits for the household waiting-period handover ([Encryption
  keys](architecture/keys.md#known-gap-the-vault-key-does-not-rotate)).
- **No admin recovery.** Nobody holds a copy of the vault key. An account that loses both its password and its
  phrase wrap loses the vault, and `DELETE /api/v1/vault` lets it start a new one. That delete re-confirms the
  login password's auth key, which the user always knows (after a recovery it is the new one), so a signed-in
  device alone cannot erase the vault (#3615).
- **Isolation.** Every vault route acts on the caller's own rows, and `vault_changed` reaches only the owner's
  sessions. An admin reads another account's vault as not found.

### Rollback, swap and omission (#3617)

Item encryption keeps an entry secret, but on its own it does not stop the Quark from serving an older copy of an
item, putting one item's ciphertext under another item's id, or leaving items out. Since #5355 the app signs the
whole vault list with a manifest and checks it every time it loads the items, on unlock and on refresh.

- **What the manifest covers.** One manifest per vault, kept on the `vault_keys` row (`manifest` and
  `manifest_counter`). It holds a fingerprint of the vault key, a counter that goes up by one on every write, the
  writing device's clock time, and every live item's id with a digest of its `formatVersion`, nonce and ciphertext.
  The whole thing is a keyed BLAKE2b MAC under a key derived from the vault key, so only a device that has opened
  the vault can make one. The byte layout and domain strings are in `VaultIntegrityCodec` in
  `lib/services/vault_integrity.dart`. The manifest does not cover the wrapped vault key itself, the item ETags or
  the timestamps the Quark keeps.
- **Writes are atomic.** The app writes through `POST /api/v1/vault/commit`: the items to put and delete, the new
  manifest, and the counter it expects. The Quark applies all of it in one transaction or, when the counter has
  moved, nothing, and answers 409. It never reads or checks the manifest; it stores the bytes (at most 1 MiB) and
  hands them back from `GET /api/v1/vault/state` with every item, read in one snapshot. A commit carries at most 250
  changes, so an import commits in batches.
- **A pin on each device.** After a check passes, the app keeps a 65-byte head pin for the account: the key
  fingerprint, the counter, a hash of the manifest and its time. It is not secret. On iOS it is a Keychain item
  readable after first unlock and only on this device, wiped on the first launch of a new install; on Android it
  sits under `noBackupFilesDir`, sealed with an AES-256-GCM key in the Android keystore; on desktop it is in the
  platform's secure storage, or a file in the app's support folder where there is none; on the web it is in
  `localStorage`. The pin outlives sign-out and an expired session, so a Quark cannot erase it by revoking the
  device's token. It goes when the Quark is removed from the app, when the account is deleted from this device,
  when this device sets up a new vault or starts over, and when the app is uninstalled.
- **What the app checks.** `verifyVaultIntegrity` checks, in order: that a manifest is there, that its MAC and
  key fingerprint are right and its counter matches the one the Quark reports, that every served item matches its
  digest with none missing, extra or repeated, and last that it is not behind the pin. Each failure is one of four
  warnings, worded in `Errors`:

  | What happened | What it means | Warning |
  | --- | --- | --- |
  | Counter below the pin, or no manifest where the device had a pin | A rollback, such as a restored backup | "Your vault looks older than it was", with the manifest's date when there is one |
  | Bad MAC, wrong key fingerprint, counter mismatch, an item missing, extra, repeated or changed | Swapped, dropped, altered or single-item rolled-back entries | "Some entries in your vault don't match what was saved", with counts |
  | Same counter as the pin, different manifest | Two versions of one write | "Your vault doesn't match what this device last saved" |
  | A different key fingerprint from the pin | The vault was started over, here or elsewhere | "Your vault was replaced with a different one" |

- **What the app does when it warns.** It never locks the person out: every entry still opens, copies and
  exports, and the affected rows are marked. Saving is paused, and so is native autofill, whose cached copy is
  wiped until the warning is settled. The pin is never lowered or replaced on its own. Only **Keep this version**
  (or **Use this vault** for a replaced vault), after a confirmation, adopts what the Quark served; when there was
  no valid manifest to adopt, it commits a fresh one over the entries shown.
- **Unopenable items are counted.** An item that fails to decrypt, or uses a newer layout than this app reads, is
  reported as "N items couldn't be opened" instead of disappearing from the list.
- **A first sync trusts what it sees.** A device with no pin, a new phone or a reinstall, takes the served
  manifest as long as it checks out, without asking, and pins it. A vault with no manifest yet gets one on such a
  device's first load: the app signs whatever items the Quark served and commits it as counter 1.

### Item ids

New items get a random id from 1 to 2^53 − 1, drawn by the app for a commit and by the Quark (`RandomItemID` in
`internal/vault/vault_integrity.go`) when `POST /api/v1/vault/items` arrives without one. The primary key of
`vault_items` is `(user_id, id)`, so two accounts may hold the same id and an id says nothing about how many items
anyone else made. Items made before #5355 keep the sequential ids they had, because encrypted folder references
point at them; those still tell the order in which they were made across the household. The column keeps its
identity default only so a Quark one release older can still write during an upgrade.

### What the checks cannot catch

- **A device that has never seen the vault.** With no pin there is nothing to compare against. A first sync still
  catches a bad MAC, a manifest made under another key, and items swapped, dropped, added or changed against the
  manifest it was sent. It cannot tell a consistent older copy, manifest and items rolled back together, from the
  current one. Nor can it tell that a manifest was stripped: it signs the items it was served, so anything left out
  before that is left out for good.
- **Clients that do not check yet.** The browser extension and app versions before #5355 still read and write
  through the item routes without a manifest. The Quark accepts those writes, and each one clears the vault's
  manifest, so the next app device that has a pin warns that the vault looks older than it was even when the write
  was honest. Refusing those writes (design ticket 10) waits for the extension to commit manifests. Native
  autofill on iOS and Android (#5486) verifies the cached manifest's MAC, every item's digest, and the
  keystore head pin offline before opening any login, and refuses to fill (asking the person to open Quark and
  check their vault) when any check fails; only an unpinned vault that has never carried a manifest yet opens
  without one until its first unlock in the app commits counter 1.
- **Two devices shown different histories.** A device notices a fork only when it is shown a different manifest
  at the counter it pinned. A Quark that keeps two devices on separate branches from then on, each moving forward,
  is not caught, because the devices never compare pins with each other.
- **The item's own encryption does not name its id.** The additional data binds `formatVersion` but not the id,
  so the manifest is what catches a swap. Binding the id (a `formatVersion` 2) is deferred.
- **The web app comes from the Quark.** In a browser the checking code is served by the Quark it checks, and the
  pin sits in `localStorage` that page can read and clear. On the web the checks catch honest bugs and a restore
  done behind the app's back, not a malicious Quark.

The threat model below applies as it does to chat: someone with the disk, a backup or the database reads only
ciphertext, and a malicious running Quark, or the web app it serves, can still capture the password.

## Rate limits

Posting a message, creating a key version, uploading key grants, moving a read marker, joining a
[voice room](#voice-rooms), and setting a nickname or a label are each limited per
account (#2485), with a separate bucket per route, so a member can't flood a channel with ciphertext or grant rows. Regenerating a key version shares the creating-a-version bucket. The limit is a burst of
100 and then 10 a second (`ChatWriteRate` and `ChatWriteBurst` in `pkg/util/deputil`), far above what the app
sends: a grant upload carries up to 256 grants, so one burst refills a rotation for thousands of members. Going
over gets 429, which the app shows as "wait a moment and try again". The limits live in memory and reset when the
Quark restarts.

## Threat model

### What this protects against

- **Someone with the disk or a backup.** Messages and channel keys are ciphertext, and the identity keys are
  wrapped under secrets the disk doesn't hold. The pictures and names of [household emoji](#household-emoji), and
  [nicknames and labels](#nicknames-and-labels), are not encrypted.
- **Another admin reading the database.** Being an admin, or adding yourself to a channel, gives you no key to
  what was said before. An admin who holds `read_messages` can regenerate the channel key (#3455), which lets
  members write again, and that new version is a `key_created` event the admin's client signs. It does not
  open messages sent under an earlier version. Joining shows up to the members as an event, unverified unless the admin's client signed it.
- **The Quark process reading history at rest.** The server never decrypts anything; it stores and forwards
  bytes.

### What it doesn't protect against

- **A malicious running Quark.** Since #2430 the app sends the Quark `authKey` and `recoveryKey`, so recording a
  sign-in, a recovery or a rotation gives a Quark nothing that opens a wrap. The raw password or phrase goes out
  only to move an account the Quark marks `legacy` or `legacyRecovery` to keys, once each. A Quark too old for keys
  is refused before anything goes out, and the Quark refuses a raw password or phrase from an old app with 426. What
  is still open, now that chat is no longer behind a feature flag:
  - **Public keys before verification.** Once a device pins a member's key (on first contact or by comparing safety
    numbers out of band, #2748), it refuses to seal or accept channel keys if the Quark later substitutes a different
    public key. However, there is no global key transparency log and pins live per device locally: a malicious Quark
    that substitutes a member's public key *before* first contact is not caught until the two members compare their
    safety numbers out of band. Anonymous channel pseudonyms use per-channel keys and are excluded from account pins.
  - **The web app comes from the Quark.** In a browser, the code doing the crypto is served by the Quark it
    protects against, so a malicious one can serve code that sends the password. Only the native apps are
    outside its reach.
  - **The legacy claim.** Once a device has authenticated or recovered an account with derived keys on a Quark,
    it pins that per `(host, username)` (surviving sign-out) and refuses any later `legacy` or `legacyRecovery`
    claim from that Quark unless the user explicitly confirms in a warning dialog (#2784). Only a fresh device that
    has never seen that account on that Quark has no prior pin and cannot distinguish a reset or reinstalled Quark
    from a compromised one, which can harvest the password once at sign-in or the phrase once at recovery (the key
    still opens nothing).
  - **Six-word phrases, 48 bits.** A new phrase is sixteen words from 256: 16 × log2(256) = 128 bits, out of
    reach of guessing (#2783). A phrase made before that is six words, 6 × 8 = 48 bits, and nothing replaces it
    until the account is recovered, which issues a new one. Argon2id makes each guess cost about 100 ms of a fast
    machine's time, so 2^47 expected guesses are about 450,000 core-years, which parallel hardware can buy, and a
    Quark holding the phrase wrap can guess offline, without the sign-in rate limit.
- **A vault served stale to a device that has never seen it.** The vault manifest catches a rolled-back,
  swapped or shortened vault on a device that has checked it before, but a device with no pin trusts the first
  consistent copy it is shown, and the browser extension does not check at all yet. See
  [what the checks cannot catch](#what-the-checks-cannot-catch).
- **An old password beside an old copy of the database.** Together they give up the vault key, which a password change
  does not replace. See [The vault](#the-vault).
- **Metadata.** The Quark sees who is in which channel, when each message was sent, and how big it is, and
  who reacted to which message and when. For an attachment it sees the ciphertext length and which channel and
  account uploaded it, not the file's name, media type, or key.
  For a [voice room](#voice-rooms) it sees who is in it, when, and roughly who is talking.
  Household area names, their ordering, and which area a channel sits in (#3560) are server-visible metadata too,
  like channel names today; non-managers are listed only areas that hold at least one channel visible to them.
  Admins also see the names and topics of private channels they aren't in, through the admin channel list
  (`ListChannels` with `All`, #2488), and named-channel storage, key-grant health, and 90-day system events
  through the household chat admin overview (#3555, #5552) — never direct messages, message text, or private
  read markers.
- **A device that's already unlocked.** On phones and desktop the unwrapped seeds sit in the platform keystore
  while signed in, so anyone who can use the signed-in app can read chat. Whoever gets both the keystore and the
  app's files also reads the messages saved for [search](#search-2429), and the messages kept for
  [reading offline](#reading-and-sending-offline-5430-3702) and waiting to send, without the Quark.
- **A removed member's copies.** Removal rotates the channel key for future messages, but nothing takes back what
  a member already downloaded, and the messages their phone or desktop saved for [search](#search-2429) stay until
  the app next loads its channels. So do the up to 500 messages a channel, and the grants, it kept for
  [reading offline](#reading-and-sending-offline-5430-3702): a removed member's device can read those until it
  next reaches the Quark. The Quark also stops serving them grants and ciphertext.
