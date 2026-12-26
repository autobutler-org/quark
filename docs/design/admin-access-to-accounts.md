# Admin access to other accounts

**Status: Proposed** ([#3437](https://github.com/autobutler-org/quark/issues/3437), revisiting
[#1912](https://github.com/autobutler-org/quark/issues/1912)). This pull request adds the design decision document
only and changes no app code. Nothing here is built until the owner confirms the recommendation in
[Decision for the owner](#decision-for-the-owner).

## The decision in short

Quark is a home server shared by family members, not a corporate network managed by an IT department. An admin is
usually whichever person plugged the box in and set up the accounts.

**Recommendation: Privacy by default (Option 1 + Option 2 for everyday help + Options 3 and 4 for audited
break-glass).**

1. **Keep `#1912` permanently: admins never read other accounts' albums, favorites, or personal state.** Do not add
   an "all albums" admin view, and do not mix another person's favorites, albums, tags, reading notes, playlists, or
   private calendar events into an admin's account. Both features that motivated `#3437` — multi-person shared photo
   frames ([#3438](https://github.com/autobutler-org/quark/issues/3438) /
   [#4703](https://github.com/autobutler-org/quark/pull/4703)) and household album sharing
   ([#1952](https://github.com/autobutler-org/quark/issues/1952) /
   [#5337](https://github.com/autobutler-org/quark/pull/5337)) — have now merged on `origin/main` and solve the
   living-room frame use case with explicit consent instead of an admin bypass.
2. **Stop silently exposing other people's private files and private-marked photos in an admin's everyday views.**
   Today `accessutil` grants every admin `Owner` on every path, which quietly pulls every family member's home folder
   (`users/<name>`) — including photos they marked **Private** — into the admin's **All photos** timeline and
   **All files** view. Under this design, an admin's everyday **Photos** and **Files** views show only what the admin
   owns or was explicitly shared with, matching every other member.
3. **Helping a living family member requires their consent.** Family members already share folders (`#1911`), albums
   (`#5337`), and the household shared library (`#4181`). For troubleshooting ("please help me sort my photos"), an
   account owner can turn on a time-limited, one-tap-revocable **Support access** grant from their own Settings.
4. **Helping a deceased, incapacitated, or permanently locked-out member uses explicit, audited break-glass aligned
   with `household-handover.md`.**
   - **Vault and Chat** remain cryptographically unreadable by the server and every admin. Only the person's sealed
     recovery-phrase envelope (or a future opt-in waiting-period vault handover) opens them.
   - **Unencrypted files** use an explicit **Break-glass access** flow in **System > People**: the admin re-enters
     their password, records a reason, notifies the account on every signed-in device, and waits through a **7-day
     waiting period** during which a living member can cancel with one tap. Disabling an account never shortens or
     skips the wait.
5. **Every cross-account and administrative action is recorded in a member-visible audit log.** Each person sees an
   **Account activity** feed in Settings written in plain household words, and receives an immediate bell notice when
   an admin requests break-glass, accesses their files, changes their account status, or alters sharing on their
   items.
6. **Household perimeter controls stay with admins.** Admins keep full control over drives, backups, updates,
   per-account storage byte totals (`#4189`, without filenames or thumbnails), account lifecycle, and outward-facing
   links (expiring public share links `#1338`, published folders `#1754`, and future guest upload links
   `#4183`/`#4211`), because links that face outside the house are a household security boundary.

---

## Why `#3437` is being revisited now

`#3437` was opened during the smart photo frame work (`#3016`, `#3438`) to ask whether admins should always be able
to read everything — including other accounts' photo albums and favorites — reversing the explicit `#1912` boundary:

- `#1912` ("feat: make photo favorites and albums per user") established: *"Admins see only their own favorites and
  albums. The admin bypass covers files, not personal photo state."*
- `docs/user-journeys/photos.md` (`JN-PH-007`) and `GET /api/v1/albums` (`internal/albums/routes.go:47-51`) pin that
  rule, along with `TestAlbums_Access` (`internal/albums/access_integration_test.go:34`) and `TestFavorites_Access`
  (`internal/favorites/access_integration_test.go:19`).

Two important things shipped on `origin/main` after `#3437` was opened:

1. **Multi-account shared photo frames merged (`#4703`, `#4728`, closing `#3438`).** When an admin turns on **Let
   several people use one photo frame**, each person signs in from their own phone, picks their own albums (including
   several at once), and switches with **Who's looking?** without handing an admin account to the frame or letting an
   admin read anyone else's albums.
2. **Household album sharing merged (`#5337`, closing `#1952`).** An album owner can share any ordinary album with
   another household account as **Can view** (default) or **Can add photos**, granting read-only access to the exact
   photos in that album without exposing enclosing folders or photos the owner marked **Private**. Non-members —
   admins included — still receive `404` on every album route and receive no `albums_changed` WebSocket events.

Because both features already exist, the original frame argument for letting admins silently read everyone's albums no
longer requires breaking personal privacy. Instead, `#3437` exposes a deeper inconsistency in Quark today: **personal
curation is private from admins, while raw files and private-marked photos in another person's home folder are wide
open to every admin by default.**

---

## Context: what exists on `origin/main` today

Verified against `origin/main`:

| Surface | Member sees | Admin sees today | Where enforced |
| --- | --- | --- | --- |
| **Files & home folders** (`users/<name>`, `groups/<Group>`) | Own home, own groups, and explicit shares (`Shared with me`) | **Every file and folder on every drive** (`All files`), bypassing `path_access` as `Owner` | `pkg/util/accessutil/accessutil.go:153-159`, `:277-281`; `internal/files/routes.go:735` |
| **Photos timeline** (`GET /api/v1/photos`) | Photos in folders the member can read, minus their own `archived`/`private` marks | **Every photo in every member's home folder**, including photos *another* account marked **Private** | `internal/photos/library.go:764`; `pkg/util/visibilityutil/visibilityutil.go` (`photo_visibility` filters only the caller's own marks) |
| **Photo storage usage** (`#4189`) | Byte totals for photos/videos the member can read | Byte totals broken down per account owner | `internal/photos/library.go:1569-1595` |
| **Photo albums** (`#1912`, `#5337`) | Own albums + albums explicitly shared with them | **Same as member.** Non-member admins get `404` and no `albums_changed` events | `internal/albums/shares.go:108-145`; `pkg/util/accessutil/accessutil.go:794-797` |
| **Photo favorites** (`#1912`) | Own favorites only | **Same as member.** Own favorites only | `internal/favorites/routes.go:84-142` |
| **Photo tags** (`#4550`) | Own tags only | **Same as member.** Own tags only, `photo_tags_changed` filtered to owner | `internal/photos/tags.go`; `pkg/util/accessutil/accessutil.go:790-793` |
| **Trash & background jobs** | Items/jobs they created or can read | **All trash items** (can restore or permanently delete) and **all jobs** (including host error strings) | `pkg/util/accessutil/accessutil.go:886-960` |
| **File/folder sharing** (`#1911`) | Manage sharing only on paths they own | Manage sharing on **any** path, including another person's home folder | `pkg/util/accessutil/helpers.go:110-124`; `pkg/util/accessutil/accessutil.go:1214` |
| **Expiring public share links (`#1338`) & published folders (`#1754`)** | Own share links; publish folders they own | **All share links** across the Quark (with creator username) and can extend/revoke any link | `internal/shares/shares.go:180-195`, `:349`; `JN-ST-052` |
| **Guest upload links (`#4183`, `#4211`)** | Not yet built (host creates link for an album + target folder) | Not yet built; design expects outbound perimeter limits and revocability | Issues `#4183`, `#4211` |
| **Calendar** | Household events + own private events | **Same as member** for private events (`404` on others' private events); can edit anyone's calendar color | `internal/calendar/events.go:237-238`; `internal/calendar/colors.go:135` |
| **Books & reading state** | Readable books + own collections, reading progress, highlights, and reading time | Readable books (all drives) + **own** collections, reading progress, annotations, and reading time only | `internal/books/collections.go:83`; `internal/reading/` |
| **Music** | Readable audio + own playlists and play history | Readable audio (all drives) + **own** playlists and play history | `internal/music/library.go`; `internal/music/history.go` |
| **RSS/Atom feeds** | Own subscriptions + group-published feeds | **Same as member** for personal feeds; manages group-published feeds and sees their URLs | `internal/feeds/feeds.go:176`, `:215-278`; `pkg/util/accessutil/accessutil.go:753-789` |
| **Chat (DMs, private channels, anonymous channels)** | Only channels/DMs they belong to; end-to-end encrypted | **Cannot decrypt messages** or read DMs (`404`). Can list private channel names/topics (`?all=1`), manage channel membership, view anonymous channel pseudonym mappings, and regenerate keys *only* in channels where they hold `read_messages` (for future messages only) | `docs/chat-security.md`; `internal/chat/service.go:427`, `:3762`; `pkg/util/accessutil/accessutil.go:701-748` |
| **Password Vault** | Own vault only; end-to-end encrypted + rollback/swap/drop manifest (`#5355`) | **Cannot open, read, or recover** (`404` / isolated by `user_id` + client-side `vaultKey`) | `internal/vault/handlers.go`; `docs/chat-security.md` ("The vault") |
| **Request / audit logging** | None (only `Settings > Account > Sessions` for own sessions) | Pending + last 100 approved/denied account requests (`account_request_history`); stdout HTTP `AccessLogger` only | `internal/admin/requestlog.go`; `pkg/util/serverutil/serverutil.go:376` |

Notice the fault line in that table. Over the past year, almost every new personal feature — albums, favorites, photo
tags, private calendar events, reading annotations, book collections, feeds, chat DMs, and the password vault — was
built **private from admins**. Only the original `accessutil` path bypass (`IsAdmin` returning `Owner` in
`accessutil.go:278`) still treats every admin as the owner of every family member's home folder, raw photos, trash,
and private-marked photos.

---

## Threat model for a family household in plain words

Enterprise security models assume a paid administrator bound by HR policy, employment law, and a ticketing system. A
household Quark has none of those. The admin is Dad, an older sibling, a spouse, or the tech-savvy adult child who
bought the device.

### Realistic household scenarios we are designing for

1. **Ordinary family privacy.** A teenager keeps journal drafts, personal selfies, or a **Favorites** list of photos
   they like. A spouse stores medical records, therapy notes, financial statements, or surprise birthday gift photos in
   their own home folder. None of these people expect "the person who runs software updates" to casually scroll through
   their personal photos or star lists.
2. **Accidental exposure on shared screens and everyday timelines.** Today, because an admin's **All photos** timeline
   includes every member's home folder — even photos another member marked **Private** — an admin opening Photos on a
   living-room TV, casting photos, or browsing beside a child can unexpectedly display someone else's private photo.
   An admin picking albums for a hallway frame (`#3016`) could easily include a personal album if "all albums" were
   mixed into their picker.
3. **Relationship strain, divorce, or coercive control.** Families are not always harmonious forever. If two adults
   share a Quark and one holds the admin toggle, silent read access to the other person's private files, albums, and
   favorites turns a home convenience appliance into a surveillance tool. Even when physical access to the box cannot
   be solved in software, the Quark app itself should never make silent snooping a one-tap feature.
4. **Compromised, borrowed, or wall-mounted admin devices.** If an admin signs into a shared family iPad, leaves a
   laptop unlocked, or (against `docs/guides/frame-owner-safety.md`) signs a rooted photo frame into an admin account,
   every silent privilege that admin holds expands the blast radius to the whole household.
5. **The opposite failure: real emergencies and non-technical relatives.** An aging parent forgets their password or
   needs help finding a tax PDF they uploaded to the wrong folder. Worse, a family member dies or becomes
   incapacitated, and the family needs their family photos and household documents without losing them forever. A
   design that ignores these two realities will force families either to share one single login or to make everyone an
   admin — both of which destroy privacy completely.

### What software boundaries can and cannot stop (honest limits)

A Quark sits on a shelf in the home. Being honest about the boundary matters as much as building it:

- **What app-level access control and an audit log stop:**
  - Casual browsing or snooping through the Quark web, mobile, desktop, WebDAV, OPDS, or OpenSubsonic interfaces.
  - Accidental mixing of another person's personal photos or albums into an admin's timeline, search results, or
    living-room frame.
  - Silent access: any administrative or break-glass entry leaves a visible trace and alerts the affected person on
    their devices.
  - Blast radius from a stolen session cookie, a shared tablet, or a compromised photo frame.
- **What only client-side end-to-end encryption stops:**
  - Someone with physical access to the Quark's drives, an SSH shell, root access on the host OS, or direct access to
    PostgreSQL or an unencrypted disk image. Files, photos, albums, favorites, and audit log rows are stored in
    plaintext on the Quark so the server can generate thumbnails, index search, stream media, serve WebDAV, and run
    photo frames. Anyone who takes the drive out or opens `psql` can read them and can edit or clear database tables.
- **Why this distinction is still worth enforcing:** Most family members — and even most home admins — use Quark
  through the app, not `psql`. Making the app respect personal boundaries by default, requiring an explicit step to
  cross them, and notifying the person when it happens matches how locks on bedroom doors work: a lock does not stop a
  crowbar, yet every home still puts locks on bedroom doors and tells you plainly where the safe is.

---

## What the Vault and Chat already guarantee

Quark already ships two domains that are **cryptographically unreadable by the Quark server and every admin**, even
with full database, disk, or backup access (`docs/chat-security.md`, `docs/privacy-policy.md`):

- **Split-key authentication (`#2430`, `docs/auth.md`):** The client runs `Argon2id` once over the user's login
  password (or 16-word, 128-bit recovery phrase) with the account's salt and splits it via `HKDF-SHA256` into
  `auth`/`recovery-auth` (sent to the Quark, stored only as SHA-256 digests) and `chat-wrap`/`vault-wrap`/
  `recovery-wrap`/`recovery-vault-wrap` (which never leave the device). The Quark never receives a secret that can
  unwrap an account's keys.
- **Password Vault (`internal/vault/`, `#3456`, `#5355`):**
  - Each account holds a random 32-byte `vaultKey`, wrapped client-side under `vaultWrapKey` and optionally
    `phraseVaultKey`. Every entry and folder is encrypted with `XChaCha20-Poly1305` and domain-separated additional
    data (`"quark-vault-item-v1" || 0x00 || formatVersion`).
  - Every route is strictly scoped to the caller's `user_id` (`internal/vault/handlers.go`); another account's vault
    returns not found, and `vault_changed` reaches only the owner's sessions.
  - **No admin recovery exists.** Neither an admin nor AutoButler can open or recover a vault.
  - **Rollback, swap, and drop detection (`#5355`, migration `117`):** Every vault commit stores a MACed binary
    manifest authenticated under a `vaultKey`-derived key, pinned on each native device's platform keystore across
    sign-out, so even a malicious server or an admin restoring an old database snapshot cannot silently revert, swap,
    or hide vault items.
- **End-to-end encrypted Chat (`internal/chat/`, `#2416`–`#2426`, `#2748`, `#5244`):**
  - Channel keys are sealed to each member's post-quantum hybrid **X-Wing** (`X25519` + `ML-KEM-768`) public key and
    signed with `Ed25519`. Local safety-number pinning (`#2748`) stops silent key substitution after first contact or
    out-of-band verification.
  - Messages, attachments, reactions, and poll answers are encrypted on the device with `XChaCha20-Poly1305`.
  - Direct messages give admins no pass at all (`404` on every route, omitted from `?all=1`, excluded from events).
  - In named channels, an admin who is not a reader gets `404` on message and key routes. An admin who *already* holds
    `read_messages` can regenerate a channel key for *future* messages (`POST .../keys/regenerate`, `#3455`), which
    posts a signed `key_created` event and never opens past messages.
- **Honest cryptographic limits (unchanged):**
  - The web app is served by the Quark itself; only native apps (iOS, Android, desktop) and the browser extension run
    cryptography outside the server's reach.
  - Server-visible metadata remains: vault item counts/sizes/timestamps; chat channel membership, names/topics in the
    admin channel list (`?all=1`), message timestamps/sizes, and anonymous channel pseudonym-to-account mappings for
    admins and `manage_members`.

**Why files, photos, albums, and favorites are not encrypted the same way:** End-to-end encrypting every photo and
document would break server-side thumbnails, EXIF/location search, media transcoding, video streaming, WebDAV, OPDS,
OpenSubsonic, photo frames, and cross-account sharing without a complex shared-key architecture. Those surfaces stay
server-readable for functionality, which makes clear **policy, consent, and auditability** the right defense for them.

---

## The real options

Every real answer to `#3437` falls into one of four models (or a deliberate combination of them):

### Option 1: Admins can never read other accounts' private data (strict privacy by default)

Admins manage the appliance (drives, backups, updates, accounts, groups, outbound public links, aggregate storage byte
counts) but have **no** bypass into another account's home folder, private photos, albums, favorites, tags, calendar,
reading state, playlists, feeds, chat, or vault.

- **For:**
  - Simple, honest rule every family member can understand: *"Being the admin means you look after the Quark box, not
    that you can open everyone else's private things."*
  - Eliminates accidental exposure on admin timelines and shared frames.
  - Matches `#1912`, `#5337` (shared albums), `#4703` (shared frames), calendar private events, reading notes, vault,
    and chat.
  - Shrinks the blast radius of a compromised or borrowed admin device.
- **Against:**
  - On its own, gives no in-app way to rescue unencrypted family photos if a member loses their password and never
    saved their recovery phrase, or dies without leaving a sealed envelope (forcing someone to pull the hard drive or
    SSH in).
  - Makes helping a non-technical relative ("can you look at my folder and tell me which photo is duplicated?") take an
    extra sharing step unless paired with consent.

### Option 2: Admins can read after the person agrees (consent-based access)

Private data stays closed to admins by default, and an account owner can explicitly grant an admin read access —
either item by item (sharing a folder via `#1911` or an album via `#5337`) or through a temporary, owner-initiated
**Support access** grant ("Let `<admin>` view my files for 24 hours", revocable with one tap).

- **For:**
  - Preserves privacy by default while solving the real "please help me organize my stuff" household need cleanly.
  - Works with the exact album-sharing (`#5337`) and folder-sharing (`#1911`) flows already built.
  - Zero ambiguity about consent: the person knows who can see what and when access ends.
- **Against:**
  - Only works when the account owner is alive, present, and able to sign in. Does not cover a deceased or permanently
    locked-out member on its own.

### Option 3: Admins can read with an audit trail the person can see (transparent admin access)

Admins keep (or gain, for albums and favorites) read access to other accounts' data, but every read is gated behind
an explicit "View as admin" action (never silently mixed into the admin's own library) and logged to an audit log the
account owner can see, with a notification.

- **For:**
  - Gives admins immediate access for troubleshooting or family curation without waiting periods.
  - Much better than today's silent **All files** bypass because snooping is visible rather than hidden.
- **Against:**
  - Still lets an admin read a teenager's favorites, a spouse's private photos, or a personal album **without asking
    first** — notifying someone *after* their private data has already been read cannot un-see it.
  - Reverses `#1912` and undermines the privacy guarantee of `#5337` (where an owner explicitly chooses which albums to
    share and keeps private-marked photos hidden).
  - In a strained household, seeing "Admin opened your Private folder at 2:14 AM" after the fact is cold comfort if
    the person had no way to prevent it.

### Option 4: Break-glass for a deceased or locked-out member (with the household handover rules)

Day to day, admins cannot read other accounts' private data. When a member dies, becomes incapacitated, or is
permanently locked out, recovery follows the rules in [`docs/design/household-handover.md`](household-handover.md):

1. **Primary path (opens everything, including Vault and Chat):** The person's **sealed recovery-phrase envelope**
   (kept with a will or in a safe). Using it resets the password and signs out every other session — impossible to do
   silently.
2. **Secondary path (opens unencrypted files when no envelope exists):** An admin initiates **Break-glass file
   access** from **System > People**, re-authenticates their own password, enters a plain reason, and starts a
   **7-day waiting period**. The Quark immediately notifies the target account on every signed-in device and logs the
   request. If the person is alive and signed in, they cancel with one tap. If 7 days pass with no refusal, the admin
   receives read-only (and export/re-assign) access to the account's unencrypted files and non-vault data, with every
   session logged.

- **For:**
  - Solves the real bereavement and permanent-lockout scenarios without normalizing silent day-to-day snooping.
  - Honors `household-handover.md`'s core insight: *"the Quark cannot tell a death from a long holiday."* A waiting
    period with loud notification distinguishes a living person who can tap **Cancel** from an unreachable account.
  - Keeps Vault and Chat cryptographically untouched.
- **Against:**
  - Like the waiting-period vault in `household-handover.md`, the 7-day timer is enforced by the Quark server, not
    cryptography — someone with root SSH or database access on the box can bypass it.
  - Until off-app push notifications (`#1150`) land, an inactive user who does not open the Quark app for 7 days could
    miss the in-app bell warning (mitigated by extending or clearly disclosing the wait, and by alerting every active
    admin too so a second adult sees the request).

### Side-by-side comparison

| Criterion | Option 1: Never read | Option 2: Consent only | Option 3: Read + audit | Option 4: Break-glass + handover | **Recommended: 1 + 2 + audited 4** |
| --- | --- | --- | --- | --- | --- |
| Keeps `#1912` (albums & favorites private) | Yes | Yes | No (if extended to albums) | Yes | **Yes** |
| Stops silent admin snooping | Yes | Yes | No (detects after the fact) | Yes | **Yes** |
| Stops accidental exposure on admin timelines & frames | Yes | Yes | Partial (requires separate view) | Yes | **Yes** |
| Supports helping a living non-technical relative | Friction (manual share) | **Yes** | Yes | No (too heavy) | **Yes** (Option 2) |
| Rescues family photos after death or permanent lockout | No (requires disk/SSH) | No | Yes | **Yes** | **Yes** (Option 4) |
| Preserves Vault & Chat cryptographic guarantees | Yes | Yes | Yes | Yes | **Yes** |
| Honest about physical/SSH limits | Yes | Yes | Yes | Yes | **Yes** |

---

## Recommendation: privacy by default, consent to help, audited break-glass

**Choose privacy by default (Option 1) as the permanent baseline, paired with owner-initiated consent (Option 2) for
everyday help and an audited, waiting-period break-glass flow (Options 3 + 4) for emergencies.**

### Why this is the right decision for Quark

1. **Privacy is the product.** Quark's core pitch (`docs/privacy-policy.md`, `#4211`) is that a family's personal
   cloud should protect privacy better than big-tech clouds, not worse. If becoming an admin silently opens every
   family member's private photos, albums, and favorites, then Quark is less private inside a household than separate
   Apple or Google accounts.
2. **The original trigger (`#3016`/`#3438`) is already solved better.** Multi-account shared frames (`#4703`, `#4728`)
   and album sharing (`#5337`) now exist on `origin/main`. Putting Grandma's and Dad's albums on the kitchen frame does
   not require giving Dad silent access to Grandma's private favorites. Either both sign into the frame, or both share
   a "Kitchen frame" album with the frame's ordinary account.
3. **One coherent rule across the whole app.** Today Quark has an accidental split: an admin cannot see Bob's
   `Summer 2026` album or his starred photos (`#1912`, `#5337`), cannot see his private calendar events or reading
   highlights, and cannot open his vault or DMs — yet silently sees every single photo in `users/bob` (including photos
   Bob explicitly locked in his **Private** collection) mixed right into the admin's own **All photos** timeline! No
   non-technical household member expects that. Removing the silent path bypass from everyday views makes the mental
   model consistent everywhere: **personal means personal, shared means shared.**
4. **Administering the box does not require reading private files.** An admin can still:
   - view per-account disk usage totals (`#4189`, bytes and counts only — no filenames or thumbnails),
   - manage drives, backups, restores, updates, remote access, and restarts,
   - approve/deny account requests, create/disable/enable/delete accounts, manage groups and default app grants,
   - inspect and revoke outward-facing **public share links** (`#1338`), **published folders** (`#1754`), and future
     **guest upload links** (`#4183`/`#4211`), because anything reachable outside the household is a household
     security surface.
5. **Real family emergencies still have an honest, non-technical path.** When someone is alive and wants help, they
   share the folder/album or turn on **Support access** for 24 hours. When someone has died or permanently lost access
   without leaving a sealed recovery-phrase envelope, **Break-glass access** gives the family an in-app way to recover
   unencrypted photos and files after a loud 7-day wait — without requiring a screwdriver or `psql`.

### Exact rules under the recommended model

| Data category | Everyday admin view | With owner consent (Option 2) | Under Break-glass (Option 4) |
| --- | --- | --- | --- |
| **Vault & Chat content** | **Never** (cryptographically sealed) | Owner shares individual chat channel or vault item explicitly (when supported) | **Never via server.** Only the sealed recovery-phrase envelope (or future opt-in waiting-period vault per `household-handover.md`) |
| **Albums, favorites, photo tags** | **Own + explicitly shared albums (`#5337`) only.** `#1912` stands permanently. | Owner shares specific albums (`#5337`) | Read-only export of the account's ordinary album lists allowed *only* after break-glass activates (so family photo albums survive bereavement without manual re-sorting); favorites and private-collection marks remain excluded unless explicitly opted into recovery |
| **Photos marked Private (`photo_visibility`)** | **Hidden from all other accounts, admins included**, in Photos, Files, search, thumbnails, and exports | Still hidden by default unless owner explicitly unlocks and removes the mark | Excluded by default during break-glass file recovery; remains unencrypted on disk (disclosed honestly) |
| **Home folder files (`users/<other>`)** | **Not visible** in admin's `All photos`, `My files`, `Search`, `Trash`, or `WebDAV` | Visible read-only (or read-write if chosen) during an active **Support access** window or via explicit folder share (`#1911`) | Visible read-only in a dedicated **Break-glass view** (and exportable or transferable) after the 7-day waiting period completes with no cancellation |
| **Group folders (`groups/<Group>`) & Shared library (`#4181`)** | Visible to admins **if they are a member of the group**; admins can still manage group membership in **System > People** (logged in audit log) | N/A (add to group, logged) | Accessible via group management (logged) |
| **Orphaned folders** (from a deleted account or deleted group) | Reassigned to the acting admin on deletion (`authutil.DeleteUser`, `JN-USR-013`), explicitly logged | N/A | N/A |
| **Outbound perimeter** (public share links `#1338`, published folders `#1754`, future guest upload links `#4183`) | **Admin-visible metadata + kill switch** (path label, creator, expiry, access count, revoke) | N/A | N/A |

### Guardrails on Break-glass so it cannot be abused quietly

1. **Password re-confirmation required.** Starting a break-glass request calls `authutil.VerifyPassword` under the
   sign-in rate limit (just like `PUT /auth/password` and `POST /photos/private/unlock`), so a borrowed unlocked admin
   device cannot start one.
2. **Disabling an account never bypasses the wait.** A snooping admin must not be able to click **Disable** on a
   living spouse's account and immediately trigger break-glass. The **7-day waiting period** runs identically for
   active and disabled accounts, and any **Disable** event itself triggers an immediate audit entry and alert to all
   admins (including a second trusted adult if one exists per `household-handover.md`).
3. **Deleting an account never bypasses the wait to read private files.** Today `authutil.DeleteUser`
   (`pkg/util/authutil/authutil.go:1815-1827`) reassigns the deleted account's owned `path_access` rows to the
   deleting admin immediately. Under privacy by default, deleting an active account must warn clearly, log a
   high-severity audit entry visible to all other admins, and require either (a) the member's own self-deletion, or
   (b) for admin-initiated deletion of an account with a non-empty home folder, placing the home folder into the same
   7-day quarantine before ownership transfers (or confirming explicit permanent erasure of the home folder when
   removing a departed guest/roommate). That closes the "delete account to instantly inherit their home folder"
   loophole.
4. **One-tap owner cancellation.** While a break-glass request is pending, the target account sees a prominent banner
   at the top of the app (*"`<admin>` requested emergency access to your files on `<date>`. Access starts on
   `<date>` unless you cancel."*) with a single **Cancel request** button and a bell notification on every device.
   Canceling immediately closes the request, logs the cancellation, and notifies all admins.
5. **Time-boxed window.** Once activated after 7 days with no refusal, a break-glass grant is read-only, opens in a
   separate view with a prominent banner (never mixed into the admin's own Photos or Files), and expires
   automatically after **30 days** (renewable only by a new logged request).
6. **Honest push-notification dependency.** Until off-app push notifications (`#1150`) ship, a living member only sees
   the pending banner when they open Quark. Break-glass should therefore notify **every active admin** (so a second
   adult sees it too) and display a plain warning when initiated if the target account has signed in within the last 30
   days.

---

## Interaction with album sharing, guest uploads, shared frames, and household handover

### 1. Album sharing (`#5337` / `#1952`)

No behavioral regression — `#5337` already matches this design:

- `ResolveAlbumAccess` (`internal/albums/shares.go:108`) gives non-member admins `RoleNone` (`404`).
- `ownerPrivateFilter` (`internal/albums/shares.go:319`) hides photos the owner marked **Private** from shared-album
  recipients.
- `EventAlbumsChanged` is audience-filtered before the admin pass (`pkg/util/accessutil/accessutil.go:794`).

### 2. Shared photo frames (`#3016`, `#3438`, `#4703`, `#4728`)

- Frames stay signed in as **ordinary accounts**, never admins (`docs/guides/frame-owner-safety.md`).
- **One person's frame:** works as today.
- **Several people on one frame:** works via `#4703` ("Who's looking?") for switching people, or by sharing a chosen
  household album (`#5337`) with the frame's account so multiple contributors can add photos to one slideshow without
  any admin bypass.

### 3. Expiring public share links (`#1338`), published folders (`#1754`), and guest upload links (`#4183`, `#4211`)

- Anything that exposes the household's Quark to people *outside* the household is a security perimeter, not personal
  curation. Admins keep the ability to list all active public share links (`internal/shares/shares.go:180`,
  `JN-ST-052`), published folders, and future guest upload links (`#4183`), and to revoke any of them immediately.
- When an admin revokes another member's public link or guest upload link, the audit log records it and notifies the
  link's creator.
- Guest uploads (`#4183`) land in the host's chosen folder and album. If the host chooses a folder inside their own
  home, those photos follow the host's home-folder privacy; if the host chooses the shared library or a shared album,
  the shared audience sees them. The host's album stays private to the host and whoever the host shared it with.

### 4. Household handover (`docs/design/household-handover.md`, `#4449`)

`household-handover.md` was written against `origin/main`'s current behavior, where a second admin immediately sees
every file through **All files**. Once this design is confirmed, `household-handover.md` needs one clean update (in
Ticket 6 below):

- **A second trusted adult (second admin)** still keeps the entire Quark running on day one — drives, backups,
  updates, remote access, adding people, and managing groups — without seeing the first admin's private home folder
  or private photos on day one.
- **Reaching the first admin's files after they are gone** works in three clear layers:
  1. Family photos and household documents placed in the **Shared library** (`#4181`) or a shared group folder (such as
     `groups/Parents`) are already accessible to the second adult on day one.
  2. The **sealed recovery-phrase envelope** opens the account immediately (and loudly) including its Vault, Chat,
     albums, and private files.
  3. If there is no envelope, **Break-glass file access** opens the account's unencrypted files and ordinary albums
     after the 7-day wait, logged in the audit log.
- The **Make admin** confirmation dialog (`#5223`) updates its plain-language disclosure to say accurately: *"This
  person can manage accounts, drives, backups, updates, and public links, and can request emergency break-glass access
  to files (with a 7-day notice). They cannot browse your private files, albums, favorites, chat, or vault."*

---

## What the audit log shows

Today Quark records only the last 100 approved/denied account requests (`internal/admin/requestlog.go`) and ephemeral
stdout HTTP logs (`serverutil.AccessLogger`). There is no durable, user-visible record of administrative or
cross-account actions.

### Two views over one append-only table (`audit_events`)

1. **For every member — `Settings > Account > Account activity`:**
   - Shows every event where `target_user_id = caller.UserID` (actions an admin, break-glass flow, consent grant, or
     account recovery took on *this person's* account, files, shares, or links).
   - Never reveals other household members' private actions or file paths.
   - Written in plain household sentences, e.g.:
     - *"Alex requested emergency access to your files. Access starts Jan 14 unless you cancel. Reason: Mom's tax
       documents."*
     - *"Alex viewed 12 files in your Home › Taxes folder (Support access)."*
     - *"Alex removed your public link for Vacation 2026."*
     - *"Your password was reset using your recovery phrase."*
2. **For admins — `System > People > Activity log`:**
   - Shows household-wide security and administration events across all accounts (subsuming and preserving
     `account_request_history` from `#2482`).
   - Shows folder-level scope for cross-account access, never file contents, never private photo thumbnails, and never
     vault or chat payloads.

### Schema and recorded fields

One new PostgreSQL table `audit_events` (backed up inside `postgres_backup.dump`):

| Column | Type | Purpose |
| --- | --- | --- |
| `id` | `BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY` | Monotonic event ID for cursor paging |
| `occurred_at` | `TIMESTAMPTZ NOT NULL DEFAULT NOW()` | Exact UTC timestamp |
| `actor_user_id` | `BIGINT NULL` (`ON DELETE SET NULL`) | Who performed the action (`NULL` for system/timer events) |
| `actor_username` | `TEXT NOT NULL` | Username snapshot at the time of the event (survives account deletion or rename) |
| `target_user_id` | `BIGINT NULL` (`ON DELETE SET NULL`) | Account affected (`NULL` for appliance-wide events like Quark reset or group creation) |
| `target_username` | `TEXT NOT NULL DEFAULT ''` | Target username snapshot |
| `action` | `TEXT NOT NULL` | Enumerated event kind (see table below) |
| `scope` | `TEXT NOT NULL DEFAULT ''` | Plain scope summary (e.g. `users/mom/Taxes`, `share_link:Vacation 2026`, `group:Parents`) |
| `reason` | `TEXT NOT NULL DEFAULT ''` | Optional human note (required for break-glass requests, capped at 500 chars) |
| `metadata_json` | `JSONB NOT NULL DEFAULT '{}'::jsonb` | Structured details (e.g. `{"fileCount": 12, "windowEndsAt": "..."}`); never secrets or tokens |

### Events recorded

| Category | `action` values | Visible to target member? | Triggers bell notice? |
| --- | --- | --- | --- |
| **Account lifecycle** | `account.created`, `account.approved`, `account.denied`, `account.promoted_admin`, `account.demoted_admin`, `account.disabled`, `account.enabled`, `account.deleted`, `account.apps_changed`, `group.member_added`, `group.member_removed` | Yes (for own account) | Yes for role, disable/enable, and delete (plus all admins on admin promote/demote/disable/delete) |
| **Account recovery & security** | `auth.password_changed`, `auth.recovery_completed`, `auth.recovery_key_rotated` | Yes | Yes (immediately alerts the account if a sealed envelope was used) |
| **Consent-based support access** | `support_access.granted`, `support_access.revoked`, `support_access.expired`, `support_access.folder_opened`, `support_access.file_downloaded` | Yes | Yes on start and download/export |
| **Break-glass emergency access** | `break_glass.requested`, `break_glass.canceled`, `break_glass.activated`, `break_glass.expired`, `break_glass.folder_opened`, `break_glass.file_downloaded`, `break_glass.exported` | Yes | **Yes — high-priority notice + top banner on every target session, plus notice to all active admins** |
| **Cross-account sharing & perimeter** | `path_access.admin_changed`, `share_link.admin_revoked`, `published_folder.admin_unpublished`, `guest_link.admin_revoked` | Yes (owner of the item) | Yes |

### Coalescing, retention, and tamper-resistance rules

- **Coalescing high-volume reads:** Opening a folder with 500 photos should not spam 500 identical rows. Read events
  under Support access or Break-glass coalesce per `(actor_user_id, target_user_id, action, parent_folder)` within a
  5-minute window, incrementing `metadata_json.itemCount` and updating `last_at` — so the member sees *"Alex viewed
  42 photos in Home › 2025 Vacation (10:12–10:15 AM)"* cleanly.
- **Append-only through the API:** No HTTP endpoint allows editing or deleting rows in `audit_events`, not even for
  admins. Only an automated daily retention sweep trims rows older than **365 days** (keeping at least the most recent
  10,000 rows, never pruning pending or active break-glass records).
- **Honest host-access limit:** Because `audit_events` lives in PostgreSQL on the Quark box, someone with root SSH or
  `psql` access can still alter it. The UI should never claim the log is cryptographically tamper-proof; its job is
  honest, un-erasable visibility within the Quark app and automatic alerts to every affected device.

---

## Follow-up build tickets

Ordered by dependency. Each ticket is scoped to one reviewable PR. Do not start building until the owner confirms the
decision below.

1. **`backend: add append-only audit_events table, store, and admin/auth write hooks`** — **Size: M.**
   Add PostgreSQL migration for `audit_events` (indexed on `(target_user_id, id DESC)` and `(id DESC)`), sqlc queries
   in `sql/queries/audit.sql`, a new `internal/audit/` package (append, coalesced read logging, cursor-paged list for
   member and admin, 365-day retention sweep, inclusion in `pkg/backup/db_backup.go`), and write hooks in
   `internal/admin/` (account lifecycle, groups, app grants), `internal/auth/` (password change, recovery, recovery key
   rotation), `internal/shares/` (admin revocation of another account's share link), and `pkg/util/accessutil/` (admin
   share changes on another user's owned path). Preserve existing `account_request_history` compatibility.
   **Difficulty: standard (clean vertical backend package with migration, sqlc queries, and well-defined hook sites).**

2. **`api & frontend: add Account activity (member) and Activity log (admin) views with bell notices`** — **Size: M.**
   *Waits for: Ticket 1.*
   Expose `GET /api/v1/account/activity` (any signed-in user, scoped strictly to `target_user_id = caller`) and
   `GET /api/v1/admin/activity` (admin-only, filterable by action category and account) with OpenAPI specs; wire
   `internal/notifications/` bell alerts for high-priority audit events; add plain-language **Account activity** under
   **Settings > Account** and **Activity log** under **System > People** (reusable `quark_widgets` list tiles +
   controller and widget tests).
   **Difficulty: standard (straightforward read-only API, notification wiring, and Flutter list UI).**

3. **`backend & frontend: stop mixing other accounts' homes and private photos into admin everyday views`** — **Size: L.**
   *Waits for: Ticket 1 (so admin perimeter/group/orphan actions remain logged).*
   Separate everyday file/photo access from appliance admin privileges in `pkg/util/accessutil/accessutil.go`:
   - Remove the unconditional `IsAdmin -> Owner` bypass from `Access.Level`, `Access.Check`, `Access.Visible`,
     `Access.CanSeeTrash`, and `FilterEvent` (retaining explicit `accessutil.System` for internal background jobs and
     explicit admin-only routes for storage usage `#4189`, share-link kill switch `#1338`, and system maintenance).
   - Ensure an admin's own **Files** (**My files**, **Groups**, **Shared with me**), **Photos** (**All photos**),
     **Search**, **Trash**, **WebDAV**, **OPDS**, and **OpenSubsonic** show only what the admin owns or was explicitly
     shared with.
   - Ensure `photo_visibility` private marks (`pkg/util/visibilityutil/`) exclude an owner's private-marked photos from
     all other accounts (including admins) in shared/all-file paths, matching `#5337`'s `ownerPrivateFilter`.
   - Keep `GET /api/v1/photos/storage-usage` (`internal/photos/library.go:1569`) returning aggregate per-account byte
     totals for admins via `accessutil.System` without exposing filenames or thumbnails.
   - Update affected Go integration tests across `pkg/util/accessutil`, `internal/files`, `internal/photos`,
     `internal/trash`, `internal/webdav`, and Flutter `FileBrowserPage` (removing the silent **All files** shortcut).
   **Difficulty: hard (cross-package access-control refactor touching Photos, Files, Trash, Search, WebDAV, events, and integration tests).**

4. **`backend & frontend: add owner-initiated Support access for helping a living household member`** — **Size: M.**
   *Waits for: Tickets 2 and 3.*
   Add `support_access_grants` table (owner, admin, scope `read` or `write`, `expires_at` default 24h max 7d,
   `revoked_at`), routes under `/api/v1/account/support-access` (only the account owner can create or revoke; admins
   can list grants given to them and open the owner's home in a scoped view with a prominent banner), audit-log
   recording with 5-minute folder-read coalescing, and **Settings > Account > Let an admin help** UI with one-tap
   **Stop now**.
   **Difficulty: standard (scoped consent grant table, explicit scoped `accessutil` overlay, and Settings UI).**

5. **`backend & frontend: add audited Break-glass emergency file access with 7-day wait and owner cancel`** — **Size: L.**
   *Waits for: Tickets 2 and 3.*
   Add `break_glass_requests` table (`target_user_id`, `requested_by`, `reason`, `status IN ('pending','canceled','active','expired')`,
   `activates_at = created_at + 7 days`, `expires_at = activates_at + 30 days`), password-reconfirmed initiation route
   `POST /api/v1/admin/users/:username/break-glass`, one-tap owner cancel `POST /api/v1/account/break-glass/:id/cancel`,
   dedicated read-only file & ordinary-album export view with a prominent banner once `active`, high-priority bell notifications +
   persistent app banner for the target account and all active admins, and anti-bypass guards (disabling an account
   never skips the 7-day wait; admin-deleting an account with a non-empty home folder requires either explicit erase or
   7-day quarantine before ownership transfer).
   **Difficulty: hard (security state machine, anti-bypass invariants across disable/delete, waiting-period enforcement, and cross-session alerting).**

6. **`docs & ux: update household handover, accounts guide, privacy policy, journeys, and Make admin copy`** — **Size: S.**
   *Waits for: Tickets 3 and 5 (or can update design docs immediately upon owner sign-off, and user-facing docs as
   Tickets 3 and 5 ship).*
   Update `docs/design/household-handover.md`, `docs/guides/accounts-and-sharing.md`, `docs/privacy-policy.md`,
   `docs/architecture/photo-visibility.md`, `docs/user-journeys/file-browser.md`, `docs/user-journeys/photos.md`,
   `docs/user-journeys/users.md`, and the **Make admin** confirmation text (`#5223`) so every document and dialog
   describes the privacy-by-default model, Support access, Break-glass, and honest host/SSH limits consistently.
   **Difficulty: mechanical (documentation and copy alignment once behavior lands).**

---

## Decision for the owner

**Confirm the privacy-by-default model:** keep `#1912` permanently (admins never read other accounts' albums or
favorites; shared frames use `#4703` and `#5337`), remove the silent admin bypass into other people's home folders and
private-marked photos in everyday views, and replace it with owner-initiated **Support access**, a member-visible
**Audit log**, and a password-confirmed **7-day Break-glass** recovery path aligned with `household-handover.md` — or
say if you instead want admins to retain silent **All files** browsing (keeping `#1912` only for albums and
favorites) or to reverse `#1912` with an audited "all albums" view.
