# Chat that keeps working offline

<!-- cspell:ignore keypair keypairs keystores xchacha blake2b subkey subkeys workmanager BGTaskScheduler NSURLIsExcludedFromBackupKey IndexedDB -->

**Status: Proposed** ([#3702](https://github.com/autobutler-org/quark/issues/3702), part of
[#3552](https://github.com/autobutler-org/quark/issues/3552) under
[#2414](https://github.com/autobutler-org/quark/issues/2414)). No app code is changed in this pull request. Each
section states the options and recommends one; the numbered build tickets at the end start from those recommendations,
and the open questions at the bottom wait for owner sign-off before implementation begins.

This document updates and completes the original #3702 draft against what has since shipped on `origin/main`: the
vertical `internal/chat/` backend on PostgreSQL, post-quantum X-Wing key grants (#5244), on-device encrypted search
storage (#2429), local identity key pinning (#2748), message editing (#2426), side conversations (#4345–#4351), slow
mode (#4434), auto-delete retention (#4361), hidden history for new members (#4426), anonymous channels (#2949), link
previews (#4637), stickers (#4410), and multi-instance event delivery (#2965).

## The design in short

When a phone leaves the home Wi-Fi, goes through a tunnel, or hits a Quark reboot, chat should keep three plain
promises: **you can read what you already opened**, **anything you send waits safely and lands once when you reconnect**,
and **the app tells you plainly what is happening instead of guessing or silently dropping messages**.

| Question | Recommendation |
| --- | --- |
| **What works offline** | Native: read cached channels, members, history, and drafts; compose text, quote-replies, stickers, and side-conversation replies; queue sends; search saved messages. Web: read the open tab's memory; queue sends in `sessionStorage` across reloads. |
| **What is stored on disk** | Server-shaped ciphertext rows (messages, tombstones, reactions, polls, sealed X-Wing grants) inside authenticated per-file envelopes — never decrypted history on disk. |
| **Store key** | Two-half derivation matching `ChatCrypto.searchIndexKey` (#2429): 32 random bytes per `(host, userId)` in `flutter_secure_storage` (`first_unlock_this_device`) combined with unlocked `ChatIdentity.seeds` via keyed BLAKE2b. |
| **Where files live** | `outbox.bin` in `getApplicationSupportDirectory()` (never OS-purged). The read cache (`channels.bin`, `channel_<id>.bin`) in `getApplicationCacheDirectory()` (auto-excluded from iCloud/Android backups, matching `IoChatSearchStorage`). |
| **Outbox encryption** | Channel-key ciphertext sealed once at compose time (with `rootId` v2 AAD for side-conversation replies), wrapped in the store envelope. Re-encrypted under the new version on key rotation while keeping the same `clientMessageId`. |
| **Outbox ordering & failures** | Per-channel FIFO (one in flight per channel), independent across channels. Hold on transient errors (offline, 5xx, 401, rate-limit 429 globally, slow-mode 429 per channel); skip on permanent errors (400, 403, 404, 413, 409) so one bad message never blocks the channel. |
| **Duplicate prevention** | Existing 128-bit `clientMessageId` (#3531) and server unique index `(channel_id, author_id, client_message_id)` (`internal/chat/service.go` `PostMessage` / `repeatedPost` returns `200 OK` with the stored row before slow-mode checks). |
| **Ordering & edits during a gap** | Queued sends land at server arrival order; sender sees *"Written 2:14 PM, sent 3:02 PM"* when compose and server times differ by > 1 minute. Remote edits, deletes, reactions, and branch updates converge on reconnect via bounded window re-read (<= 500 messages). Editing/deleting already-stored messages is disabled offline; queued entries can be discarded or copied back to draft. |
| **Storage ceilings** | Read cache: newest 500 messages per channel, channels opened in the last 30 days, 50 MiB total per account. Outbox: 200 entries / 4 MiB on native (7-day expiry), 50 entries in `sessionStorage` on web. |
| **Server & dependency changes** | Zero new Flutter dependencies and zero required server changes. One optional server hardening ticket (refuse posts under a superseded key version). |

## What is fixed

These constraints come from #2414, #3552, and [`docs/chat-security.md`](../chat-security.md). The design works within
them.

1. **The Quark never reads a message (#2414).** Nothing here sends a key, plaintext, or search term to the server.
2. **History and outbox stay ciphertext on disk.** [`docs/chat-security.md`](../chat-security.md) holds chat plaintext in
   memory only (with the explicit owner-approved exception of the encrypted on-device search index in #2429). The
   offline read cache and outbox keep that rule: what reaches disk is ciphertext the Quark already stores (or is about
   to receive), sealed inside an authenticated per-file envelope that also hides metadata.
3. **Nonce uniqueness and idempotent retry are already built.** A nonce is taken once per `(channel_id, key_version)`
   (#2487), and a send is identified by `clientMessageId` (up to 64 bytes; migration `039_chat_message_client_id`,
   unique index `idx_chat_messages_client_message_id` on `(channel_id, author_id, client_message_id)`). Repeating
   `(channel_id, author_id, client_message_id)` in `internal/chat/service.go` (`PostMessage` -> `repeatedPost`) returns
   `200 OK` with the stored row (or tombstone if deleted), stores nothing new, publishes no `chat_message_created`
   event, and bypasses slow-mode and poll-close checks.
4. **Two distinct `429` limits exist on the server:**
   - **Per-account write rate limiter (#2485):** burst of 100, then 10 requests/second per route (`ChatWriteRate` and
     `ChatWriteBurst` in `pkg/util/deputil`), in memory, returning `429` with **no** `Retry-After` header.
   - **Per-channel slow mode (#4434):** `SlowModeError` on `POST /api/v1/chat/channels/:id/messages`, returning `429`
     **with** a `Retry-After` header (`handlers_messages.go`), scoped to that channel only.
5. **The events socket has no replay.** `EventsService` emits a local `resync` on every reconnect, and the Quark emits
   `resync` when a subscriber falls behind. Multi-instance event delivery (#2965) is already shipped. Clients always
   converge over REST.
6. **PostgreSQL is the database.** Two concurrent posts on PostgreSQL can commit in the opposite order from their
   assigned sequence IDs, so a strict `after > newestId` cursor without overlap can miss a lower-ID row that committed
   a moment later.
7. **Non-goals from #3552:** delivering messages to a Quark that is powered off (messages only queue), cross-Quark
   federation, editing a queued message's recipients, or any cloud relay.

## What exists today on `origin/main`

| Area | Current behavior on `origin/main` | Where it lives |
| --- | --- | --- |
| **Pending sends** | In-memory `_pending` list of `ChatPendingSend` (carrying `clientMessageId`, `channelId`, `text`, `sentAt`, `replyTo`, `rootId`, `alsoToChannel`, `preview`, `sticker`, `error`). `_deliver` encrypts afresh and posts only for the channel currently on screen; switching away fails with `StateError('left')`. `dispose` moves failed channel sends into static `_sessionDrafts`. Nothing survives an app restart. | `lib/controllers/chat_controller.dart` (`ChatPendingSend`, `_queue`, `_deliver`, `retry`, `discard`, `_keepAsDraft`) |
| **Outbound UI** | `ChatFailedSendBar` draws "Sending …" or an error sentence + **Retry** / **Discard** above the composer. No "Waiting to send" queued state. | `lib/widgets/chat/chat_failed_send_bar.dart`, `lib/pages/chat_page.dart` |
| **Timeline & catch-up** | `ChatMessagesController` holds a `SplayTreeMap<int, ChatTimelineMessage>` in memory and drops everything on `dispose`. `open` loads 50 messages and `?after=` newest. `catchUp` re-reads the entire loaded window from `oldestId - 1` in pages of 200 (flagged with a `ponytail:` note). | `lib/controllers/chat_messages_controller.dart` (`open`, `catchUp`, `loadOlder`, `_sync`, `_catchUp`) |
| **Identity keys** | Native caches the two 32-byte seeds in `flutter_secure_storage` (`chat_identity:<host>`); web caches them in `sessionStorage` (#3257). `ChatKeysController._restore()` waits up to `ChatConfig.keyPublishTimeout` (5 s) to publish a missing X-Wing key (#5244), then unlocks offline anyway. Sign-out calls `lock(forget: true)`. | `lib/controllers/chat_keys_controller.dart`, `lib/utils/chat_identity_cache_io.dart`, `lib/utils/chat_identity_cache_web.dart` |
| **Channel keys** | `ChatChannelKeysController` opens sealed 1168-byte X-Wing grants (`?format=2`) into in-memory `SecureKey`s and derives anonymous per-channel identities via `ChatCrypto.channelIdentity`. Nothing is cached on disk; a restart fetches grants again. | `lib/controllers/chat_channel_keys_controller.dart`, `lib/services/chat_crypto.dart` |
| **Local trust pins (#2748)** | `ChatIdentityTrustStore` pins members' X25519, Ed25519, and X-Wing public keys in `SharedPreferences` per `(host, selfUserId)`, surviving sign-out. Refuses grants on key mismatch and surfaces `QuarkIdentityWarningBanner`. | `lib/services/chat_identity_trust_store.dart`, `packages/quark_widgets/lib/src/chat/quark_identity_warning_banner.dart` |
| **On-device search (#2429)** | `ChatSearchIndexController` persists opened message text on native in `getApplicationCacheDirectory()/chat_search/<sha256(host)[0..16]>.bin` under `ChatCrypto.searchIndexKey` (keyed BLAKE2b of `identity.seeds` under a 32-byte `first_unlock_this_device` keystore secret), pruned on `keepChannels` (including `retentionDays` #4361) and deleted on sign-out. Null on web. | `lib/controllers/chat_search_index_controller.dart`, `lib/utils/chat_search_storage_io.dart`, `lib/utils/chat_search_storage_web.dart` |
| **Read markers** | `ChatUnreadController` tracks forward-only markers and ignores out-of-order server snapshots (#4425). Channel list carries `lastReadMessageId` (#3543) and branch unread counts (#4349). | `lib/controllers/chat_unread_controller.dart` |
| **Reachability & errors** | `ConnectionController.mode` reports `ConnectionMode.local`, `remote`, or `offline`. `isQuarkUnreachableError` maps `http.ClientException` and `TimeoutException` to `Errors.quarkDisconnectedInline`. | `lib/controllers/connection_controller.dart`, `lib/utils/connection_error.dart`, `lib/utils/error_text.dart` |
| **Server messages & tests** | `PostMessage` accepts any existing `keyVersion` on the channel, enforces idempotent `clientMessageId`, checks slow mode, binds attachments/polls/branches. `send_delivery_test.go` and `converge_clients_test.go` already test lost-response retries, resync overlap, and multi-session offline catch-up. | `internal/chat/service.go`, `internal/chat/handlers_messages.go`, `internal/chat/send_delivery_test.go`, `internal/chat/converge_clients_test.go` |
| **Dependencies** | `flutter_secure_storage`, `shared_preferences`, `path_provider`, `sodium`. No SQLite, IndexedDB, or background-task plugin. | `pubspec.yaml` |

## What works with no connection (and what waits)

| Action | Native (iOS, Android, desktop) | Web | Notes |
| --- | --- | --- | --- |
| **Open Chat and read channel list** | Works (from cached `channels.bin`) | Open tab only (in memory) | Shows cached names, direct messages, members, topics, and last-known previews/timestamps. Presence dots are hidden offline so stale green dots never mislead. |
| **Read message history** | Works (newest cached window, up to 500 messages per opened channel) | Open tab only (already-loaded window) | Decrypted on open from cached rows and cached grants. Scrolling older than the cached window says you are offline instead of spinning forever. |
| **Read side conversations (branches)** | Works for cached branches and cached parent summaries | Open tab only | Opening an uncached branch offline shows the offline notice rather than an error. |
| **Search messages** | Works (`ChatSearchIndexController` #2429) | Open tab's loaded messages only | Queued (unsent) messages are never returned as search results. |
| **Compose & keep drafts** | Works across all channels | Works for the open session | Switching channels keeps each channel's draft; queued sends never clobber another channel's draft. |
| **Send text, quote-reply, bundled sticker, or side-conversation reply** | Queues durably in `outbox.bin`; survives restart | Queues in `sessionStorage`; survives tab reload | Needs a cached channel key (already held for any previously opened channel). `alsoToChannel` queues cleanly (see below). Link preview fetches fail quietly offline and never hold up sending. |
| **Discard or copy a queued message back to draft** | Works | Works | Removes the entry from the outbox before it flushes. Editing a queued message's recipients is a non-goal (#3552). |
| **Move read markers** | Kept locally; one `PUT /read` sent on reconnect | Kept in memory; sent on reconnect | Never counts queued sends as read or unread. |
| **Edit or delete an already-stored message** | Disabled offline | Disabled offline | Explained in [Ordering and edits during a gap](#ordering-and-edits-during-a-gap). |
| **Add or remove reactions** | Disabled offline | Disabled offline | Explained in [Ordering and edits during a gap](#ordering-and-edits-during-a-gap). |
| **Send file attachments, create/answer/close polls, forward messages with files** | Disabled offline | Disabled offline | Attachments stream up to 4 GiB to `PUT .../attachments/:id` before posting; polls enforce server close times and rules. Queuing large file uploads is out of scope for #3552. |
| **Create, rename, leave, or delete channels; manage members or keys** | Disabled offline | Disabled offline | Membership and key changes require server ordering and signatures. |
| **Unlock chat with password** | Not needed on native (seeds already in keystore) | Requires connection if `sessionStorage` is empty | Opening a brand-new browser tab while offline cannot fetch `GET /chat/keys/me`; shown explicitly as locked + offline. |

## The durable outbox and its states

### What an outbox entry holds

Each queued message is one record inside `outbox.bin` (native) or `sessionStorage` (web):

```text
clientMessageId   128-bit random hex (#3531), unique per send, never regenerated on retry
channelId         target channel
rootId            optional parent message id for a side-conversation reply (#4345)
alsoToChannel     optional boolean + followUpClientMessageId (128-bit random hex) for #4350
keyVersion        channel key version the ciphertext was sealed under
ciphertext        nonce(24) || XChaCha20-Poly1305 under the channel key (exact bytes to POST)
writtenAt         device UTC timestamp when the user tapped Send (for display & 7-day expiry only)
state             queued | sending | failed
failureKind       enum for failed rows (never raw exception text); null unless failed
attempts          consecutive transient failure count (for backoff)
nextAttemptAt     optional UTC timestamp (backoff or slow-mode Retry-After deadline)
```

Because `ciphertext` is already sealed under the channel key (using `ChatCrypto.messageAad` v1 for channel messages or
v2 with `rootId` for branch replies), the outbox holds the exact bytes `POST /api/v1/chat/channels/:id/messages` will
send — including quote-reply `replyTo`, bundled `sticker`, and any already-fetched link `preview` inside the existing
v1 JSON message payload. The UI reads the row's display text in memory by opening `ciphertext` with the channel key on
demand (just as it opens cached history rows), so plaintext never sits on disk.

### Options for encrypting outbox entries

| Option | When encrypted under channel key | On key rotation while queued | Plaintext at rest? |
| --- | --- | --- | --- |
| **A. Channel-key ciphertext at compose time (recommended)** | Once, when the user taps Send | Open locally with the older version this device still holds, re-seal under the new `currentVersion` with a fresh nonce and the **same** `clientMessageId` | **No.** Keeps `docs/chat-security.md`'s rule intact for the entire store. |
| **B. Plaintext under store envelope, sealed at flush** | On every flush attempt | Nothing to re-encrypt | **Yes** (under the device store key). Slightly less code, but introduces a second plaintext-at-rest surface beside #2429. |

**Recommendation: Option A.** One rule across the whole offline store: no plaintext history and no plaintext outbox on
disk. Re-encryption on rotation is a small, well-contained step because this device necessarily holds the older key
version it sealed the entry under.

### State machine and durability promise

```text
                write + rename           flusher picks head            201 Created / 200 OK
  (composed) ─────────────────▶ queued ─────────────────────▶ sending ──────────────────────▶ (stored row replaces it;
                                  ▲                              │                             entry deleted from outbox)
                                  │   transient failure          │ permanent failure
                                  │   (or app restart)           │ or 7-day expiry
                                  └──────────────────────────────┤
                                                                 ▼
                                        Retry ◀─────────────── failed ──────▶ Copy to draft / Discard
```

- **`queued`:** The app seals the message, writes the updated `outbox.bin` to `outbox.bin.tmp` with `flush: true`, and
  atomically renames it over `outbox.bin` **before** clearing the composer. Once the row reads *"Waiting to send"*, it
  is guaranteed to survive an app kill or phone reboot.
- **`sending`:** One HTTP request is in flight for that channel. On startup after an app kill or crash, any entry found
  in `sending` is immediately reset to `queued`. That is safe because the retry reuses `clientMessageId`.
- **`stored` (terminal):** The Quark responds `201 Created` or `200 OK` with the stored `ChatMessage`. The controller
  inserts the stored row into the timeline and channel read cache, deletes the entry from `outbox.bin`, and — if
  `alsoToChannel` was set — enqueues the pre-assigned `followUpClientMessageId` channel quote-reply. If the live
  `chat_message_created` socket event arrives before the HTTP response completes, both carry the same server message
  ID and deduplicate cleanly by ID.
- **`failed`:** Waits for the user. **Retry** clears `failureKind`, resets `attempts` and `writtenAt` (if expired), and
  moves the entry back to `queued` at the tail of its channel's queue. **Copy to draft** decrypts its text back into
  that channel's composer draft (omitting stickers, matching `_keepAsDraft`) and deletes the entry. **Discard** deletes
  the entry.

### Failure classification: hold on transient, skip on permanent

Issue #3481's third test scenario requires an explicit ordering policy when message 2 of 3 fails during a flush. The
policy is **hold on transient, skip on permanent**: holding on permanent failures would wedge a channel forever behind
one oversized or unauthorized message, while skipping on transient failures would reorder messages 2 and 3 over a brief
Wi-Fi hiccup.

| Outcome | Class | What the outbox does |
| --- | --- | --- |
| `isQuarkUnreachableError` (socket error, DNS miss, timeout, dropped response) | **Transient** | Return entry to `queued`. Hold this channel's queue; pause flushing until reconnect or backoff. |
| `5xx` server error | **Transient** | Return entry to `queued`. Hold this channel's queue with exponential backoff. |
| `429` **without** `Retry-After` (per-account rate limiter #2485) | **Transient (global)** | Return entry to `queued`. Pause **every** channel's queue for the backoff interval so a burst never starves other channels or another device. |
| `429` **with** `Retry-After` (channel slow mode #4434) | **Transient (channel)** | Return entry to `queued`. Hold **only this channel** until `Retry-After` elapses; other channels keep flushing. |
| `401` (expired/revoked session) | **Transient (auth)** | Return entry to `queued`. Hold all queues while the session refreshes or until the user signs back in; never silently discard. |
| `400` (malformed body, unknown key version after `ensureKeys`, nested reply), `403` (`ErrReadOnly` — lost `send_messages`), `404` (removed from channel, deleted channel, or missing branch root), `413` (over 16 KiB cap) | **Permanent** | Move this entry to `failed` with a plain-language `failureKind`. Advance to the next entry in the channel's queue. (For `404` on the channel itself, fail all entries for that channel so it does not spam the server.) |
| `409` (`ErrDuplicateMessage` nonce conflict on a *different* `clientMessageId`) | **Permanent** | Impossible for a random 24-byte nonce unless corrupted or replayed; fail visibly with Retry (which re-seals under a fresh nonce if the user confirms). |
| Chat locked, channel `isWaiting` for key, or `hasKeyMismatch` (#2748) | **Not sent (held)** | Entry stays `queued` with a clear status reason; queue does not attempt network POSTs until unlocked, granted, or re-verified. |

### Pacing, triggers, and expiry

- **Flush triggers:** `EventsService.instance.reconnects`, `ConnectionController.mode` transitioning from
  `ConnectionMode.offline` to `local` or `remote`, app returning to foreground (`AppLifecycleState.resumed`),
  `ChatKeysController` unlocking, `ChatChannelKeysController` receiving a waited-for grant (`chat_key_granted`), and
  `ChatIdentityTrustStore` clearing a channel key mismatch. No background polling loop while unreachable beyond
  exponential backoff.
- **Backoff:** Exponential with full jitter from `1s` to `60s` per channel, reset to `0` on any successful send.
- **Rate-limiter headroom:** Across all channels combined, the flusher dispatches at most **5 posts/second** — half of
  the Quark's steady-state `ChatWriteRate` (10/s, burst 100) — so flushing a 100-message offline backlog never trips
  `429` for the user's other devices or other chat actions.
- **Expiry:** An entry still unconfirmed **7 days** after `writtenAt` transitions to `failed` (`failureKind.expired`,
  *"This message waited too long to send."*) instead of firing unexpectedly into a week-old conversation. The user can
  still tap **Retry** to send it deliberately, or **Discard**.

### Where the outbox lives in the code

Today `_pending` lives inside `ChatController`, which is disposed when leaving `/chat`, and `_deliver` fails with
`StateError('left')` whenever the user switches channels mid-send (`lib/controllers/chat_controller.dart:3126`).

This design moves the queue, flusher, and persistence into a single app-scoped `ChatOutboxController` (one active
scope per `(host, userId)`), started alongside `ChatChannelKeysController.instance.start()`. It does not depend on
which channel is on screen, which eliminates `StateError('left')` completely: switching channels or leaving `/chat`
lets queued messages keep flushing in the background while the app is open. `ChatController.outboundSends` and
`ChatController.branchOutboundSends` become filtered views over `ChatOutboxController` for the selected channel/branch,
keeping the page's wiring minimal.

## Reconnect flush with no duplicates

### How server-side idempotency works today

The backend contract required for duplicate-free reconnect flushing is **already built and tested** on `origin/main`:

1. Every outbox entry generates one 128-bit random hex `clientMessageId` (`ChatController._newClientMessageId`) at
   compose time and keeps it across restarts, backoff retries, and key-rotation re-encryptions.
2. PostgreSQL enforces `CREATE UNIQUE INDEX idx_chat_messages_client_message_id ON chat_messages (channel_id, author_id, client_message_id)`
   (migration `039_chat_message_client_id`). Different authors or channels never collide; a device's own 128-bit random
   IDs never collide across devices.
3. On `POST /api/v1/chat/channels/:id/messages`, `internal/chat/service.go` (`PostMessage`) inserts inside a transaction.
   If the unique index triggers, `repeatedPost` looks up `(channel_id, author_id, client_message_id)` first:
   - Returns the existing stored row (including its original `id`, `createdAt`, `ciphertext`, or tombstone if the user
     already deleted it) with `Repeated: true` -> HTTP **`200 OK`**.
   - Publishes **no** `chat_message_created` event, so other clients never hear a duplicate.
   - Runs **before** `checkSlowMode` and `pollClosesAt`, so a slow-mode window or elapsed time never rejects an
     idempotent replay of an already-stored message.
   - Covered by `TestChatDelivery_LostResponseRetry`, `TestChatDelivery_RetryEncryptedAgainStoresOnce`, and
     `TestChatDelivery_ClientIDScope` in `internal/chat/send_delivery_test.go`.

### Lost acknowledgments and key rotation races

- **Accept-then-drop (lost ack):** The phone posts `clientMessageId = "a1..."`, the Quark commits and broadcasts
  `chat_message_created`, and the tunnel drops before the phone reads the `201`. On restart or reconnect, the entry
  resets from `sending` to `queued` and posts the exact same `clientMessageId`. The Quark answers `200 OK` with the
  already-stored row, the outbox deletes the entry, and the timeline merges by server `id`. Exactly one row exists.
- **Key rotation while queued:** Before flushing a channel's queue on reconnect, `ChatOutboxController` calls
  `ChatChannelKeysController.ensureKeys(channelId)`. If `currentVersion > entry.keyVersion`:
  1. The outbox opens `entry.ciphertext` locally with `keyFor(channelId, entry.keyVersion)` (passing `entry.rootId` in
     the AAD if it is a branch reply).
  2. It re-seals the plaintext under `currentVersion` with a **fresh random 24-byte nonce** (respecting #2487) and
     persists the updated ciphertext in `outbox.bin` under the **same `clientMessageId`**.
  3. It posts. If the earlier attempt before the disconnect had actually been stored under the old version,
     `repeatedPost` matches `clientMessageId` and returns `200 OK` with that original row — no duplicate, no `409`
     loop. Otherwise the Quark stores the new ciphertext under `currentVersion` and returns `201 Created`.
  - *Optional server hardening (Ticket 9):* Today `PostMessage` accepts any existing `keyVersion` on the channel
    (`slices.ContainsFunc(versions, ...)` in `internal/chat/service.go:2172`). Rejecting a new post under a superseded
    version with `409` (while still answering `200 OK` for a repeated `clientMessageId`) protects against an outdated
    client posting under a removed member's key, at the cost of an API contract change. Left for owner sign-off.
- **Side-conversation "Also send to channel" (#4350):** Today, `ChatController._deliver` queues the channel quote-reply
  only after the branch reply succeeds. In the durable outbox, the branch entry records `alsoToChannel: true` plus a
  pre-generated `followUpClientMessageId`. When the branch reply receives its `201`/`200` (even on a lost-ack retry),
  the outbox atomically replaces the branch entry with the channel quote-reply entry carrying `replyTo: rootId` and
  `clientMessageId: followUpClientMessageId` (skipping it when `slowModeApplies`, matching current behavior). Retrying
  either entry can never duplicate the other.
- **Multi-device and multi-instance convergence:** Each device owns its own outbox; another signed-in device sees a
  queued message only once it is stored on the Quark, via `chat_message_created` or catch-up. Multi-instance event
  delivery (#2965) is already live, and REST catch-up on every `resync` guarantees convergence regardless of which
  instance handled the `POST`.

## Ordering and edits during a gap

### Message ordering

1. **Within one channel on one device:** Strict FIFO, one request in flight at a time. Because the next entry starts
   only after the previous is `stored` or `failed`, the Quark assigns monotonically increasing IDs matching the order
   the person wrote them.
2. **Across channels:** Independent queues, one request in flight per channel, subject to the global 5 posts/second
   pacing cap. A slow-mode hold or error in `#random` never stalls `#family`.
3. **Against messages sent by other people during the gap:** Queued messages land at server arrival order (`id` /
   `createdAt`), after whatever others posted while this device was offline. Server ID order remains the single
   canonical timeline order every member sees; back-dating messages by an untrusted phone clock would break pagination
   cursors, read markers, and reply context.
4. **Honest timestamps for delayed sends:** Because `writtenAt` is stored locally on the outbox entry, once a delayed
   message is stored and its `createdAt` differs from `writtenAt` by more than 1 minute, the sender's own device can
   annotate the row quietly (e.g., *"Written 2:14 PM, sent 3:02 PM"*). Carrying `writtenAt` to other readers would
   require putting a client timestamp inside the encrypted payload (and clarifying how it interacts with any future
   per-message signature format under #3553); left as an open question.

### Catch-up during a gap (and PostgreSQL commit ordering)

Today `ChatMessagesController.catchUp()` re-reads every message from `oldestMessageId - 1` to the end in pages of 200
(`lib/controllers/chat_messages_controller.dart:593`), which grows without bound during a long scroll-back session
(noted by its `ponytail:` comment).

**Recommended catch-up protocol (bounded window re-read, zero server changes):**

Keep the existing `?after=` + window re-read protocol — pinned by `TestChatDelivery_ResyncOverlap` and
`TestChatConverge_Offline` — and **bound the re-read to the cached window** (at most **500 messages**, i.e., 3 pages of
200):

| Situation on reconnect | What happens |
| --- | --- |
| **Up to 500 new messages since newest cached ID** | 1. Run `ensureKeys(channelId)` and reload channel list/members.<br>2. Page forward with `?after=<newestId>&limit=200` (at most 3 pages).<br>3. Re-read the cached window from `windowOldestId - 1` up to `newestId` (at most 3 pages) so missed **edits**, **deletions (tombstones)**, **reactions**, **poll updates**, and **branch summaries** land.<br>4. Reload channel events (`GET /chat/channels/:id/events`) and flush the channel's outbox. |
| **More than 500 new messages (long offline gap)** | Stop forward paging after 500, drop the stale cached window for that channel, fetch the newest page (50 messages), and rebuild the window from there. Earlier messages remain reachable via `loadOlder()`. |
| **Channel removed or access revoked while offline** | Channel is absent from `GET /chat/channels`; wipe its cached window, prune it from `ChatSearchIndexController`, and fail any queued outbox entries for it with the removal copy. |
| **Cached channel that is not currently open** | Do not fetch on reconnect. Refresh its unread count from `GET /chat/channels`, flush any outbox entries it has, and catch up its window when the user opens it. |

**Why the overlap re-read matters on PostgreSQL:** On PostgreSQL, transaction A (`id = 101`) can commit slightly after
transaction B (`id = 102`). A pure `?after=102` cursor would step past `101` forever. Re-reading the bounded window
from `windowOldestId - 1` (or at minimum overlapping the last few IDs before `newestId`) guarantees `101` is picked up
without adding a server-side sequence column.

**Alternatives considered for later:**
- **Option B (server change-sequence column):** Adds a migration and a monotonic `change_seq` updated on
  edit/delete/reaction/poll. Unnecessary at a 500-message window (at most 3 requests per reconnect) and violates
  `AGENTS.md`'s rule to avoid database changes unless truly required. Worth revisiting only if the cached window grows
  to thousands of messages per channel.
- **Option C (separate deletions/edits route):** Fixes tombstones/edits but still misses reaction and poll updates.

### Edits and deletions during a gap

Three distinct cases happen around a connection drop:

1. **Another member (or your other device) edits or deletes a message while you are offline:**
   - Reconnect catch-up re-reads the bounded window. `GET /chat/channels/:id/messages` always returns the latest
     `ciphertext`, `editedAt`, and `deletedAt` (tombstone) for every message in the window.
   - `ChatMessagesController` applies the updated rows in place, and `ChatSearchIndexController` updates edited text
     and drops deleted messages in the same pass.
   - **Privacy rule for tombstones:** When a deletion arrives (live via `chat_message_deleted`, via catch-up, or via
     auto-delete `retentionDays` #4361), the read cache rewrites `channel_<id>.bin` **immediately** (no 2-second
     debounce) so deleted ciphertext is removed from disk right away.
   - **Auto-delete (#4361) while offline:** `channels.bin` caches each channel's `retentionDays`. When opening a cached
     channel offline, the app filters out messages older than `retentionDays` by `createdAt` (mirroring
     `ChatSearchIndexController._cutoff`), and when reconnecting `keepChannels` purges them from disk.
2. **You want to change or cancel a message that is still queued in your outbox:**
   - While an entry is `queued` or `failed`, it has not left the device. The user can tap **Discard** to cancel it, or
     **Copy to draft** to pull its text back into the composer, edit it, and send again.
   - Direct inline editing of a `queued` entry (re-sealing in place while keeping its queue slot) is possible, but
     **Copy to draft + Discard** is simpler, avoids racing a flush that just picked up the entry, and matches how
     failed sends already work (`_keepAsDraft`). Editing a queued message's recipients is explicitly out of scope (#3552).
3. **You want to edit or delete an already-stored message while offline:**
   - **Recommendation: disable Edit, Delete, and Reactions on stored messages while offline**, with a clear tooltip or
     notice (*"Connect to your Quark to edit or delete sent messages."*).
   - Why not queue them in v1? `PUT /api/v1/chat/messages/:id` (`EditMessage`) replaces ciphertext in place with no
     idempotency key or conflict check, so a delayed offline edit could silently overwrite a newer edit made from
     another device or collide with a deletion/auto-delete; deleting a message is a privacy action whose completion
     should be confirmed honestly rather than appearing deleted locally while remaining live on the Quark for hours;
     and queuing reactions/edits against messages that may themselves still be queued adds ordering complexity for
     minimal day-to-day benefit. Listed as an open question if the owner wants offline edit/delete queuing later.

### Read markers offline

Read markers are **not** queued as individual requests. `ChatUnreadController` already tracks the furthest message ID
reached and only moves forward (#4425). While offline, viewing the bottom of a cached channel updates the local target
marker in memory (and in `channels.bin` on native); on reconnect, the controller sends a single `PUT /read` (and one
`PUT /messages/:rootId/read` for an open branch) for the newest ID reached, and reconciles against the standing
`lastReadMessageId` from `GET /chat/channels` (#3543) — whichever is further wins.

## What the person sees in plain words

Epic #3552 explicitly requires separating **Quark unreachable**, **chat locked**, and **waiting for a channel key** —
plus the new outbox states — in plain household language. Every string below lives as a constant or helper in
`lib/utils/error_text.dart` (`Errors`), never interpolated with raw exception objects.

| State | How the app knows | What the person sees (banner or row) | Composer |
| --- | --- | --- | --- |
| **Quark out of reach (with cached history)** | `ConnectionController.mode == ConnectionMode.offline` (or initial load hits `isQuarkUnreachableError`) and cached rows exist | Subtle top banner (matching `FeedOfflineBanner` styling): *"Can't reach your Quark — showing messages saved on this device. Messages you send will wait until you reconnect."* + **Try again** | **Enabled** (when channel key is cached and user has `send_messages`). Sends queue to outbox. |
| **Quark out of reach (no cache for this channel)** | Offline and no `channel_<id>.bin` exists | *"Can't reach your Quark. Messages you send will wait until you reconnect."* (or *"Open this channel while connected to save recent messages on this device."* in the empty timeline) | **Enabled** if channel key is cached; otherwise disabled with *"Can't reach your Quark to load this channel's key."* |
| **Chat locked** | `ChatController.isLocked` (web reload with cleared `sessionStorage`, or fresh sign-in) | Existing `ChatUnlockPrompt` (*"Unlock your messages"*). If **also** offline: *"Can't reach your Quark to unlock your messages. Try again when you're connected."* | **Disabled.** |
| **Waiting for a channel key** | `ChatController.isWaitingForKey` | Existing `QuarkEncryptionNotice` / `Errors.chatWaitingForKey` (*"Waiting for a member to share the key…"*), with **Check again** and (for admins) **Regenerate channel keys** (#3455) | **Disabled** (as today). |
| **Member identity key changed (#2748)** | `ChatController.keyMismatches.isNotEmpty` | Existing `QuarkIdentityWarningBanner` (*"<name>'s encryption key changed"* + **Review**). Queued messages for this channel show *"Paused until you review <name>'s encryption key."* | **Disabled / held** on flush until reviewed or discarded. |
| **Store unavailable** | Keystore unavailable on native (`Errors.keyringUnavailable`, e.g., Linux desktop without Secret Service) or blocked `sessionStorage` on web | *"Messages you send while offline won't survive closing the app."* | **Enabled** (in-memory queue for the session). |
| **Queued message** | Outbox entry `state == queued` | Outbox row below the timeline: message preview + **"Waiting to send"** (and written time if > 1 min old), with **Copy to draft** and **Discard** actions | — |
| **Sending message** | Outbox entry `state == sending` | Outbox row with `QuarkLoader(size: 18)` + **"Sending…"** | — |
| **Failed message** | Outbox entry `state == failed` | Warning-tinted row with one plain sentence per `failureKind`:<br>- Too long: `Errors.chatMessageTooLong`<br>- No permission: *"You can't send messages in this channel anymore."*<br>- Removed / gone: *"This channel is no longer available."*<br>- Expired (7 days): *"This message waited too long to send."*<br>- Other permanent error: *"Couldn't send this message."*<br>+ **Retry**, **Copy to draft**, **Discard** | — |
| **Web offline honesty** | `kIsWeb` when offline or when outbox is non-empty | *"Messages you send while offline will send when you reconnect, as long as this tab stays open."* Closing the tab with unsent entries triggers the browser's leave-page confirmation. | **Enabled.** |
| **Signing out with unsent messages** | User initiates sign-out while `ChatOutboxController.pendingCount > 0` | Confirmation dialog adds: *"You have N unsent chat messages. Signing out will discard them."* | — |

### State precedence and honesty rules

- **Precedence:** Do not stack three banners on a phone screen. When multiple states apply, **Chat locked** wins (the
  user cannot read or send anything until unlocked, and its copy notes if the Quark is also unreachable), then
  **Identity key mismatch** / **Waiting for a key**, then **Quark out of reach**.
- **State honesty (#3481 scenario 5):** A queued, sending, or failed message is **never** inserted into
  `ChatController.messageItems`, never shown with a sent timestamp or delivered styling, never counted toward unread
  badges, never advances the read marker, never appears in `ChatSearchIndexController` search results, and never
  overwrites another channel's composer draft. Other members see nothing until the Quark stores the row.

## Storage limits, layout, and wiping

### Ceilings (all on `ChatConfig`)

All tuning values live as `static const` fields on `ChatConfig` (`lib/utils/chat_config.dart`, alongside the existing
`searchIndexMaxChars` and `searchIndexSaveDelay` constants) rather than hardcoded literals:

| Limit | Recommended default | Rationale |
| --- | --- | --- |
| **Cached messages per channel (native)** | **500** (contiguous window ending at newest known ID) | Worst-case 500 × 16 KiB = 8 MiB; typical household chat is 50–250 KiB. Catch-up re-read is at most 3 pages of 200. `loadOlder()` still works online past 500 without writing older pages to disk. |
| **Channel cache age (native)** | **30 days** since channel last opened | Drops stale channels automatically; channel list (`channels.bin`) is always kept. |
| **Total read-cache ceiling (native)** | **50 MiB** per `(host, userId)` | Least-recently-opened `channel_<id>.bin` evicted first when exceeded. |
| **Native outbox cap** | **200 entries** or **4 MiB** | Prevents unbounded disk growth if a device is offline for weeks; composer warns when full. |
| **Outbox expiry** | **7 days** from `writtenAt` | Prevents week-old queued messages from firing silently into a moved-on conversation. |
| **Web read cache** | **0** (in-memory only for open tab) | A browser's code comes from the Quark (`docs/chat-security.md`), so IndexedDB adds durable copies without a stronger trust anchor (same call as #2429). |
| **Web outbox cap** | **50 entries** in `sessionStorage` | Fits safely inside the ~5 MiB per-origin `sessionStorage` budget; composer says when full. |
| **Write debounce** | **Immediate** for outbox mutations and tombstones; **2 seconds** for normal read-cache updates | Outbox durability and deletion privacy cannot wait; normal cache updates match `ChatConfig.searchIndexSaveDelay`. |

### Directory layout and device backups

Keeping the outbox and the read cache in the right OS directories solves two opposite failure modes:

- **Durable outbox — `getApplicationSupportDirectory()`:**
  ```text
  <applicationSupportDirectory>/chat/<sha256(host)[0..16]>/<userId>/
    outbox.bin            every outbox entry for this account across all channels
  ```
  The OS never silently evicts `ApplicationSupport` under storage pressure, so unsent family messages cannot disappear
  overnight. On iOS and Android, `ApplicationSupport` is included in device backups by default, but `outbox.bin` holds
  only double-encrypted ciphertext whose keystore secret uses `KeychainAccessibility.first_unlock_this_device` (never
  synced to iCloud Keychain or restored onto another device). A restored file fails authentication and is deleted on
  first open. Explicitly excluding `chat/` from backups requires a small iOS `NSURLIsExcludedFromBackupKey` call and an
  Android backup rules XML; listed as an open question rather than assumed.

- **Read cache — `getApplicationCacheDirectory()`:**
  ```text
  <applicationCacheDirectory>/chat_cache/<sha256(host)[0..16]>/<userId>/
    channels.bin          channel list, members, read markers, retentionDays, slowMode, sealed X-Wing grants
    channel_<id>.bin      one channel's cached message window (and latest channel events)
    branch_<rootId>.bin   optional cached side-conversation replies for recently opened branches (counted in 50 MiB cap)
  ```
  This follows the exact precedent set by `IoChatSearchStorage` (`lib/utils/chat_search_storage_io.dart`): the cache
  directory is **automatically excluded from iCloud and Android Auto Backup**, and if the OS reclaims cache space when
  a phone is nearly full, the history rebuilds cleanly from the Quark on the next connection.
  *(Alternative: put `channels.bin` and `channel_<id>.bin` beside `outbox.bin` in `ApplicationSupport` so the OS never
  evicts cached history during a long flight; flagged in Open questions.)*

Every file write is serialized per store, written to `<file>.tmp` with `flush: true`, and atomically renamed over
`<file>` so a crash mid-write leaves either the old valid file or the new valid file, never a half-written file.
Hashing `host` in the directory name keeps a filesystem listing from revealing which Quarks the device connects to.

### Settings control

On native, **Settings -> Account** (beside `ChatAlertsSettingSection` and mirroring `PhotoCacheSetting`) adds:
- Switch: **"Keep recent messages on this device"** (recommended **on by default**, with off-by-default listed as an
  open question for privacy stance). Turning it off deletes the read cache (`chat_cache/`) immediately; the outbox
  remains active while signed in so offline sends still work.
- Button: **"Remove saved messages"** (shows current cache size and clears `chat_cache/` immediately).

### Wiping rules

| Event | What is deleted |
| --- | --- |
| **Sign-out** (`ChatKeysController.lock(forget: true)`) | Store keystore secret deleted **first** (cryptographic shred), then both `chat/` and `chat_cache/` directories for that `(host, userId)`. |
| **Sign-out with unsent outbox** | Confirmation dialog states how many unsent messages will be discarded; confirming wipes as above. |
| **Leaving or removed from a channel** | That channel's `channel_<id>.bin`, any `branch_*.bin` under it, and its outbox entries (removed-from-channel outbox entries fail visibly first if the user has Chat open, or are dropped when the user leaves deliberately). |
| **Account recovery with a new identity** | Whole store wiped (cached grants cannot open under the new X-Wing key). |
| **Any file that fails AEAD authentication or decode** | That single file is deleted; next fetch rebuilds a cache file, or surfaces a one-time notice if `outbox.bin` was corrupted. |
| **Host removed from app** (`AppSettings.removeHost`) | Every directory and keystore entry for that host across all `userId`s. |
| **Auto-delete expiry (#4361)** | Messages past `retentionDays` filtered on offline open and pruned on `keepChannels`. |

## Key handling while offline

### Account identity and offline startup

- **Native:** `lib/utils/chat_identity_cache_io.dart` already persists the account's two 32-byte seeds in
  `flutter_secure_storage` (`chat_identity:<host>`). `ChatKeysController._restore()` already tolerates starting
  offline: `_publishMissingKem` waits at most `ChatConfig.keyPublishTimeout` (5 s) and then unlocks chat locally
  without network access. When `ConnectionController.mode` is already known to be `offline` on startup, `_restore()`
  should skip waiting the 5-second timeout so offline cold start is instant.
- **Web:** `lib/utils/chat_identity_cache_web.dart` persists seeds in `sessionStorage` across reloads within the same
  tab. A new tab while offline has no seeds and cannot fetch wrapped keys from `GET /chat/keys/me`, so it shows the
  locked-and-offline prompt honestly.

### Store envelope key construction (two-half key derivation)

Rather than encrypting disk files directly under a standalone keystore secret, the store follows the stronger two-half
construction already shipped for the search index (`ChatCrypto.searchIndexKey` in `lib/services/chat_crypto.dart:555`):

1. On first write for `(host, userId)`, generate 32 random bytes from libsodium (`storeDeviceKey`) and store them in
   `flutter_secure_storage` under `chat_store_key:<host>:<userId>` with
   `IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device)` and matching `MacOsOptions`.
2. Derive the 32-byte AEAD envelope key in memory from **both** `storeDeviceKey` and the unlocked `ChatIdentity.seeds`:
   ```text
   envelopeKey = BLAKE2b-256(key = storeDeviceKey, message = "quark-chat-store-key-v1" 0x00 || identity.seeds)
   ```
   - While chat is locked, the app holds neither `envelopeKey` nor any opened channel keys.
   - Deleting `chat_store_key:<host>:<userId>` on sign-out makes every file unreadable immediately, even if a filesystem
     delete is interrupted.
   - On web, the same envelope format is used for the `sessionStorage` outbox with a random per-tab key stored beside it
     in `sessionStorage` so one serialization and test path covers every platform.
3. Each file is sealed with XChaCha20-Poly1305 and a fresh random 24-byte nonce:
   ```text
   file = nonce(24) || XChaCha20-Poly1305(envelopeKey, nonce, jsonBytes, ad)
   ad   = "quark-chat-store-v1" 0x00 || sha256(host) || be64(userId) || kind 0x00 || be64(channelOrRootId)
   ```
   A file copied to another account's directory, renamed to another channel, or swapped between `outbox` and `channel`
   fails authentication and is deleted.

### Channel keys, X-Wing grants (#5244), and anonymous channels (#2949)

- `channels.bin` caches each channel's metadata (`id`, `name`, `kind`, `anonymous`, `selfId`, `retentionDays`,
  `slowModeSeconds`, `permissions`, `lastReadMessageId`) plus the raw `ChatChannelKeys` payload (`currentVersion`,
  `versions`, and this account's signed 1168-byte X-Wing `ChatKeyGrant`s).
- On offline open, `ChatChannelKeysController` hydrates from `channels.bin`:
  - For normal channels, it verifies each cached grant's signature (against `granterSignKey` and `ChatIdentityTrustStore`)
    and opens the sealed X-Wing key with the unlocked account `ChatIdentity`.
  - For **anonymous channels (#2949)**, `ChatCrypto.channelIdentity(account, channelId)` derives the per-channel
    identity deterministically from `identity.seeds` + `channelId` — zero network requests needed — and opens the
    cached pseudonym grants using `selfId`. (A brand-new anonymous channel whose keys were never published online yet
    has no grants and cannot be written to offline.)
- Every historical key version the member holds stays in `channels.bin`, so cached messages from before a rotation
  remain readable offline. Any message under a version with no cached grant renders as `ChatMessageState.waiting` and
  opens automatically once reconnect fetches the grant.
- If a cached grant ever fails signature verification or opening (for example, after an identity change), it is dropped
  from cache; online, `ChatChannelKeysController` rejects it via `DELETE /chat/channels/:id/keys/grants/:version?format=2`
  so another member refills it.

### Key rotation, hidden history (#4426), and admin regeneration (#3455)

When a member is removed, a newcomer joins a `hideHistory` channel (#4426), or an admin runs **Regenerate channel keys**
(#3455) while this device has entries queued in `outbox.bin`:

1. On reconnect, `ChatOutboxController` calls `ensureKeys(channelId)` before flushing that channel.
2. If `currentVersion` advanced and this device holds the new key, each queued entry still under an older `keyVersion`
   is opened locally under its old key, re-sealed under `currentVersion` with a fresh random nonce (preserving `rootId`
   v2 AAD if present), persisted to `outbox.bin` with the **same `clientMessageId`**, and posted.
3. If `isWaiting(channelId)` is true (for example, an admin regenerated keys and no holder has granted this device yet),
   the channel's outbox stays `queued` — never failing prematurely — and flushes automatically when `chat_key_granted`
   lands.

### Interaction with local identity key pinning (`ChatIdentityTrustStore` #2748, #3553)

- **Pin storage stays separate:** `ChatIdentityTrustStore` already stores pins in `SharedPreferences` per
  `(host, selfUserId)` and intentionally survives sign-out (so TOFU pinning does not reset on every sign-in). Keeping
  pins outside the offline chat store preserves that guarantee while sign-out still wipes `chat/` and `chat_cache/`.
- **Flush gate on key mismatch:** If `ensureKeys(channelId)` on reconnect detects a pinned-key mismatch
  (`ChatChannelKeysController.hasKeyMismatch(channelId)`), the channel's outbox holds in `queued` with the
  verification warning banner rather than silently sending under keys shared with an unverified key change. Once the
  user compares safety numbers and marks the member verified (or discards the queued messages), flushing resumes.
- **Future per-message signatures (#3553):** If #3553 later adds per-message Ed25519 signatures, an outbox entry gains
  a `signature` field computed at seal time (and recomputed on rotation re-encryption), and the store format tag bumps
  from `quark-chat-store-v1` to `v2`, failing any unreadable unsigned v1 outbox entries visibly rather than sending them
  unsigned.

### Updates to `docs/chat-security.md`

Ticket 1 adds a dedicated **Offline store and outbox** section to [`docs/chat-security.md`](../chat-security.md)
documenting the two-half key derivation, file AAD, wipe table, web `sessionStorage` boundary, and two lines in the
Threat model:
- A removed member's native device keeps up to the cached window (500 messages) until the app next reaches the Quark,
  matching the existing note for the search index (#2429).
- Anyone who can use the signed-in native app can read cached history and queued messages offline, as they can already
  read them online and in the search index.

## Test plan

Every acceptance scenario in [#3481](https://github.com/autobutler-org/quark/issues/3481) maps to deterministic tests
with no real network and no sleeps (backoff and 7-day expiry take an injectable clock):

### Flutter (`test/` and `packages/quark_widgets/test/`)

Extend `test/support/fake_chat.dart` with a controllable transport (`online`, `offline`, `acceptThenDrop`, custom HTTP
status including `429` with and without `Retry-After`) and an in-memory `ChatStore` + fake secure storage:

- **`test/services/chat_store_test.dart`:** AEAD round-trip; cross-account / cross-channel / cross-kind AAD tamper
  rejection and auto-delete; truncated file deletion; two-half key shredding when keystore secret is deleted; atomic
  temp-and-rename durability; 50 MiB LRU channel eviction and 30-day expiry.
- **`test/controllers/chat_outbox_controller_test.dart`** (#3481 scenarios 1–4):
  1. *Queue & flush:* offline, send 3 -> all `queued`; go online -> 3 posts in exact compose order, each
     `clientMessageId` once.
  2. *Restart durability:* queue 2 offline, dispose and recreate `ChatOutboxController` over the same store (including
     one entry left in `sending`) -> both restore as `queued`, none vanish.
  3. *Partial failure & hold-vs-skip:* message 2 of 3 hits permanent `413` -> 1 and 3 store once, 2 stays `failed` with
     Retry/Discard, retrying 2 never duplicates 1 or 3. Message 2 hits transient socket error or slow-mode `429` -> 3
     is held until 2 succeeds. Global rate-limit `429` (no `Retry-After`) pauses every channel; flusher stays <= 5/s.
  4. *Duplicate guard (lost ack):* `acceptThenDrop` on flush, then reconnect -> replay reuses `clientMessageId`, single
     stored row, entry removed.
  5. *Key rotation & branch replies:* queue channel message + branch reply (with `alsoToChannel`) under version 1,
     rotate to version 2, flush -> re-encrypted under version 2 with v1/v2 AAD and same `clientMessageId`; channel copy
     uses its own `followUpClientMessageId`.
  6. *Removal, mismatch, and 7-day expiry:* `404` fails that channel's entries without blocking other channels; active
     `hasKeyMismatch` holds flush until cleared; injectable clock +7 days fails entry with Retry.
- **`test/controllers/chat_messages_controller_test.dart`:** Offline open renders cached rows from cached X-Wing grants
  (normal and anonymous channels); reconnect catch-up over <= 500 new messages picks up missed edits, tombstones, and
  reactions; > 500 new messages resets window to newest page; tombstone writes are un-debounced; expired
  `retentionDays` rows are hidden offline and pruned on reconnect.
- **`test/controllers/chat_controller_test.dart`** (#3481 scenario 5): Queued messages never appear in `messageItems`,
  never appear in `ChatSearchIndexController` results, never move read markers, and never disturb another channel's
  draft; state precedence (locked > waiting/mismatch > offline); sign-out unsent-count warning and store wipe;
  switching channels mid-send no longer triggers `StateError('left')`.
- **Widget tests (`packages/quark_widgets/test/chat/`):** Narrow (`360x640`) and wide (`1280x800`) viewport tests via
  `testBothViewports` for queued (*"Waiting to send"*), sending (*"Sending…"*), and failed outbox rows plus the offline
  banner.

### Go (`internal/chat/`)

Run with PostgreSQL (`make test/db/postgres`), where commit order and ID order can differ:

- **`internal/chat/send_delivery_test.go` (`TestChatDelivery_QueuedBurstInOrder`):** A session posts 5 queued messages
  with distinct `clientMessageId`s after a disconnect, loses 2 responses, and replays all 5 (including one re-encrypted
  with a fresh nonce under the same `clientMessageId`); server holds 5 rows in post order, each announced once.
- **`internal/chat/converge_clients_test.go` (`TestChatConverge_OfflineQueue`):** Carol's second session disconnects
  and queues 3 messages while Bob posts 2 and edits 1; after reconnect Carol flushes and catches up; every session
  converges on the server page with Bob's edit applied and Carol's 3 messages after Bob's 2.
- If optional Ticket 9 lands: posting under a superseded `keyVersion` returns `409`, while a repeated `clientMessageId`
  under that old version still returns `200 OK` with the stored row.

## Follow-up build tickets

Ordered by landing dependency. Each ticket is one reviewable PR; no two unblocked tickets edit the same files.

1. **`docs: document the on-device chat store and outbox in chat-security.md`** — **Size: S.**
   Add the **Offline store and outbox** section (two-half key derivation, file AAD, directory split, wipe table, web
   `sessionStorage` boundary) and the two threat-model bullets to `docs/chat-security.md`. Lands first so code review
   has a written security target.
   - **Paths:** `docs/chat-security.md`.
   - **Difficulty: mechanical (transcribes the approved sections of this design doc with no code changes).**

2. **`feat: add encrypted on-device chat store (ChatStore)`** — **Size: M.**
   Implement `ChatStore` with two-half key derivation (`ChatCrypto.storeKey`), `flutter_secure_storage`
   (`first_unlock_this_device`), split `ApplicationSupport` (outbox) / `ApplicationCache` (read cache) layout,
   per-file XChaCha20-Poly1305 envelopes with AAD, serialized atomic temp-and-rename writes, 50 MiB LRU / 30-day
   eviction, `ChatConfig` constants, wipe hooks on sign-out and `AppSettings.removeHost`, and unit tests. Not wired
   into chat UI yet.
   - **Paths:** `lib/services/chat_store.dart`, `lib/services/chat_store_io.dart`, `lib/services/chat_store_web.dart`,
     `lib/services/chat_crypto.dart`, `lib/utils/chat_config.dart`, `lib/controllers/chat_keys_controller.dart`,
     `lib/services/app_settings.dart`, `test/services/chat_store_test.dart`.
   - **Blocked by:** Ticket 1.
   - **Difficulty: hard (cryptographic key derivation, AAD construction, atomic platform storage, and wipe invariants).**

3. **`feat: add durable ChatOutboxController with reconnect flush and hold-or-skip ordering`** — **Size: L.**
   Build `ChatOutboxController` (channel-key ciphertext entries, state machine, per-channel FIFO, hold-on-transient /
   skip-on-permanent including slow-mode vs rate-limit `429`, 5 posts/s global pacing, exponential backoff with
   injectable clock, rotation re-encryption under same `clientMessageId`, `alsoToChannel` follow-up ID, pinned-key
   mismatch hold, 7-day expiry). Wire `ChatController.outboundSends` / `branchOutboundSends` to it and remove the
   `StateError('left')` path. Extend `test/support/fake_chat.dart` and cover Flutter scenarios 1–5 of #3481.
   - **Paths:** `lib/controllers/chat_outbox_controller.dart`, `lib/controllers/chat_controller.dart`,
     `test/support/fake_chat.dart`, `test/controllers/chat_outbox_controller_test.dart`,
     `test/controllers/chat_controller_test.dart`.
   - **Blocked by:** Ticket 2.
   - **Difficulty: hard (concurrent state machine, ordering guarantees, key-rotation re-sealing, and restart durability).**

4. **`test: add Go offline queue burst and convergence tests (closes Go half of #3481)`** — **Size: S.**
   Add `TestChatDelivery_QueuedBurstInOrder` and `TestChatConverge_OfflineQueue` (including an edit during the gap) and
   verify on PostgreSQL (`make test/db/postgres`). Independent of Flutter tickets and can land immediately.
   - **Paths:** `internal/chat/send_delivery_test.go`, `internal/chat/converge_clients_test.go`.
   - **Difficulty: standard (well-scoped Go tests extending existing delivery and convergence harnesses).**

5. **`feat: add queued, sending, failed outbox rows and offline banner widgets`** — **Size: M.**
   Add reusable presentational widgets in `packages/quark_widgets` for outbound rows (*"Waiting to send"*,
   *"Sending…"*, failed with **Retry** / **Copy to draft** / **Discard**, optional *"Written …"* sub-label) and the
   chat offline status banner, with widget gallery entries, regenerated `docs.g.dart`, and `testBothViewports` tests.
   Independent of Tickets 2–4.
   - **Paths:** `packages/quark_widgets/lib/src/chat/quark_outbox_row.dart`,
     `packages/quark_widgets/lib/src/chat/quark_chat_offline_banner.dart`,
     `packages/quark_widgets/lib/quark_widgets.dart`, `packages/quark_widgets/test/chat/`,
     `packages/quark_widgets/examples/widget_gallery/lib/registry.dart`,
     `packages/quark_widgets/examples/widget_gallery/lib/docs.g.dart`.
   - **Difficulty: standard (presentational package widgets following existing token, key-prefix, and gallery rules).**

6. **`feat: cache chat history and channel keys for offline reading and bounded catch-up`** — **Size: L.**
   Wire `ChatMessagesController`, `ChatChannelKeysController`, `ChatUnreadController`, and `ChatKeysController._restore`
   to `ChatStore`: hydrate channels, members, cached X-Wing grants (including anonymous channels), and newest 500
   messages offline; skip the 5-second `_publishMissingKem` wait when already offline; write tombstones immediately
   without debounce; enforce `retentionDays` offline; replace unbounded whole-window re-read in `catchUp()` with
   bounded 500-message catch-up; flush single forward read marker on reconnect.
   - **Paths:** `lib/controllers/chat_messages_controller.dart`, `lib/controllers/chat_channel_keys_controller.dart`,
     `lib/controllers/chat_unread_controller.dart`, `lib/controllers/chat_keys_controller.dart`,
     `test/controllers/chat_messages_controller_test.dart`, `test/controllers/chat_channel_keys_controller_test.dart`.
   - **Blocked by:** Ticket 2.
   - **Difficulty: hard (catch-up convergence, anonymous/X-Wing grant hydration, tombstone privacy, and retention pruning).**

7. **`feat: wire offline chat states, plain-language copy, sign-out warning, and Settings toggle`** — **Size: M.**
   Add the plain-language `Errors` constants, wire the offline / locked / waiting / key-mismatch / store-unavailable
   banner precedence and `QuarkOutboxRow` in `ChatPage` (replacing `ChatFailedSendBar`), disable edit/delete/reactions/
   attachments/polls offline with clear hints, add the unsent-count warning to sign-out, and add **"Keep recent
   messages on this device"** + **"Remove saved messages"** under Settings -> Account. Unblocks and completes #3481.
   - **Paths:** `lib/utils/error_text.dart`, `lib/pages/chat_page.dart`,
     `lib/widgets/chat/chat_failed_send_bar.dart` (remove once replaced), `lib/widgets/settings/chat_cache_setting.dart`,
     `lib/pages/settings_page.dart`, `test/pages/chat_page_test.dart`, `test/utils/error_text_test.dart`.
   - **Blocked by:** Tickets 3, 5, and 6.
   - **Difficulty: standard (UI wiring, error-copy constants, and page/widget tests across well-defined surfaces).**

8. **`feat: persist web chat outbox across tab reloads with leave-page guard`** — **Size: S.**
   Implement the `sessionStorage`-backed `ChatStore` outbox for web (50-entry cap, honest composer/banner copy when
   full or offline) and a conditional `leave_page_guard` (`_io` no-op / `_web` `beforeunload`) active only while the
   outbox is non-empty.
   - **Paths:** `lib/services/chat_store_web.dart`, `lib/utils/leave_page_guard.dart`,
     `lib/utils/leave_page_guard_io.dart`, `lib/utils/leave_page_guard_web.dart`,
     `test/services/chat_store_web_test.dart`.
   - **Blocked by:** Ticket 3.
   - **Difficulty: standard (web-only conditional import storage and `beforeunload` wiring).**

9. **`fix (optional): refuse new chat posts under a superseded key version`** — **Size: M.**
   Update `PostMessage` in `internal/chat/service.go` to return `409` when `keyVersion < currentVersion` unless
   `clientMessageId` matches an existing stored row (`200 OK`), regenerate swagger, add integration tests in
   `internal/chat/messages_integration_test.go`, and stack the client PR so `ChatOutboxController` treats that `409` as
   "refresh keys, re-encrypt, and retry once". Only filed if the owner approves Open Question 2.
   - **Paths:** `internal/chat/service.go`, `internal/chat/handlers_messages.go`,
     `internal/chat/messages_integration_test.go`, `docs/swagger/`, `lib/controllers/chat_outbox_controller.dart`.
   - **Blocked by:** Ticket 3.
   - **Difficulty: standard (stacked backend + client API contract change).**

10. **`docs: add offline chat user journeys`** — **Size: S.**
    Add `JN-CHAT-*` journeys in `docs/user-journeys/chat.md` covering offline reading, offline send queue & reconnect
    flush, restart durability, partial failure recovery, and the web reload boundary.
    - **Paths:** `docs/user-journeys/chat.md`.
    - **Blocked by:** Ticket 7.
    - **Difficulty: mechanical (straightforward user-journey documentation matching shipped behavior).**

## Open questions for the owner

1. **Offline reading defaults and ceilings:** Should **"Keep recent messages on this device"** be **on by default** on
   native (recommended, so household members who never open Settings still get offline reading) or **off by default**
   (stricter privacy stance)? Are **500 messages/channel**, **30 days**, and **50 MiB** (plus **200 entries / 7 days**
   for the outbox) the right starting ceilings?
2. **Read cache directory (`ApplicationCache` vs `ApplicationSupport`):** Keeping `outbox.bin` in `ApplicationSupport`
   (never OS-purged) and the read cache (`channels.bin`, `channel_<id>.bin`) in `ApplicationCache`
   automatically excludes cached history from iCloud/Android backups, matching `IoChatSearchStorage` (#2429). Confirm
   this split, or prefer keeping both in `ApplicationSupport` so the OS never evicts history on a long flight (and if
   so, whether to add native backup-exclusion platform code for iOS `NSURLIsExcludedFromBackupKey` and Android backup
   rules)?
3. **Refuse superseded key versions on the server (Ticket 9)?** Today `PostMessage` accepts any existing `keyVersion`
   on the channel. The outbox re-encrypts under `currentVersion` before flushing either way; adding the server `409`
   check also defends against outdated clients at the cost of a stacked API contract change. Want Ticket 9 or skip it?
4. **Background flushing while the app is closed:** As designed, the outbox flushes only while Quark is running (no new
   dependencies). Flushing while the app is completely closed requires adding a background-task plugin (such as
   `workmanager` + iOS `BGTaskScheduler`) and keeping the keystore secret readable after first unlock. Defer for later,
   or worth adding a dependency now?
5. **Outbox across app updates:** Proposed: `outbox.bin` survives app updates; if a future format version cannot read
   an older file, entries fail visibly rather than vanishing silently. Confirm this over clearing queued messages on
   update.
6. **Offline edits and deletions of already-stored messages:** Proposed: disabled offline in v1 (only new sends queue;
   queued sends can be discarded or copied back to draft). Confirm, or should offline edit/delete queuing be scoped as
   a follow-up?
7. **Delayed send timestamps (`writtenAt`) for other readers:** Proposed: show *"Written 2:14 PM, sent 3:02 PM"* on the
   sender's own device only. Carrying `writtenAt` inside the encrypted message payload for other readers requires
   expanding the plaintext format (which may also be touched by #3553 per-message signatures). Defer until #3553?
