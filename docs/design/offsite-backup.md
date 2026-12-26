# Off-site backup: a private copy outside the house

<!-- cspell:ignore GOMAXPROCS bufferbloat -->

**Status: Proposed** ([#4448](https://github.com/autobutler-org/quark/issues/4448), parent epic
[#517](https://github.com/autobutler-org/quark/issues/517), closely tied to
[#5226](https://github.com/autobutler-org/quark/issues/5226) and
[Household handover](./household-handover.md)). This pull request adds the design document only and changes no app
code. Nothing here is built until Brandon and James sign off on the
[open questions](#open-questions-for-the-owner).

## The problem

A house fire, a flood, or a burglary takes the Quark and the USB backup drive sitting beside it at the same time.

Today the Storage and backups page already tells the household: *"Every drive is on two backup drives. Keep one
somewhere else."* ([Storage Devices Journeys](../user-journeys/storage-devices.md), JN-SD-012). As that journey
notes, *"keeping a drive somewhere else is a sentence on the card, not a place the page stores."* The Quark gives
good advice and then has no way to know whether anyone followed it, no way to remind you when the away copy gets old,
no automatic off-site target for families who do not want to carry drives across town, and — most importantly — no
way to open any backup on a brand-new replacement Quark if the original Quark is gone (#5226).

This document lays out the real options for keeping an encrypted copy of a Quark's data outside the house, recommends
a phased path built on the `restic` engine Quark already ships (#4686), explains encryption, key custody, restore,
home-internet behavior, cost, and alerts in plain language, and breaks the build into numbered tickets for owner
sign-off.

## The answer in short

Four rules hold across every option:

1. **Autobutler hosts no household data and puts no subscriptions in the app.** There is no Autobutler cloud storage
   plan, no upgrade banner, no referral link, and no gigabyte bill inside Quark.
2. **Everything is encrypted on your Quark before it leaves the house.** Whoever holds the away copy — a relative,
   a friend's Quark, or your own cloud storage bucket — sees only scrambled blocks. Without your household's Backup
   Recovery Key, the copy is useless.
3. **One backup format (`restic`), three ways to keep it off-site.** Ship in phases using the same encrypted
   repository format already in `pkg/backup`:
   - **Phase 1 (ship first, zero cloud, zero monthly bill):** Track a **rotated away USB drive** — mark a backup
     drive as kept away from home, remind you when it is time to swap, back up automatically the moment it is plugged
     in, and count it as off-site only while it is actually away and fresh. Pair this with the **portable Backup
     Recovery Key** and **new-Quark restore** foundation (#5226).
   - **Phase 2 (opt-in automatic off-site, pending sign-off on BYO cloud):** Allow **your own S3-compatible bucket or
     Backblaze B2** via `restic`'s built-in `s3:` backend — off by default, paid directly to your chosen provider,
     with an honest monthly cost estimate calculated from your Quark's real size.
   - **Phase 3 (automatic off-site with zero monthly bill):** Allow backing up to a **friend's or family member's
     Quark** over an encrypted peer connection, with a strict disk quota, append-only protection, and optional USB
     seeding for the first copy.
4. **Restoring onto a brand-new Quark is part of day one, not an afterthought.** Setup requires writing down your
   Backup Recovery Key, and the app offers a two-minute **Test recovery** drill so you know your envelope works while
   your Quark is still healthy.

## What exists today on `origin/main`

Every code reference below is verified against `origin/main`:

- **Encrypted restic snapshots (`pkg/backup/restic.go`, `pkg/backup/snapshot.go`, #4686):** Each drive with the
  `snapshot-backup` role holds one encrypted [restic](https://restic.net) repository at `backups/restic`
  (`ResticRepoDir`). `restic` (BSD-2-Clause) is already bundled in the appliance image (`nix/modules/appliance.nix`)
  and verified by `quark doctor` (`bin.restic`).
- **One snapshot holds files plus the whole database (`pkg/backup/postgres_backup.go`,
  [Backup](../architecture/backup.md)):** `SnapshotBackup` dumps the entire PostgreSQL database with
  `pg_dump --format=custom --no-owner --no-acl` into `<data dir>/quark-db-dump-<serial>/postgres_backup.dump`,
  writes its HMAC-SHA256 binding (`postgres_backup.dump.mac`), and archives it alongside every selected data drive's
  `files/` directory (including `.quark-originals` for photo revert; excluding top-level `backups/`,
  `.quark-versions`, and `.quark-gdrive-checkpoint.jsonl`).
- **Schedules, retention, and automatic checks (`pkg/backup/schedule.go`, `pkg/backup/retention.go`,
  `pkg/backup/check.go`):** Each backup drive has a `backupSchedule:<serial>` settings row (`off`, `daily`, `weekly`,
  `monthly`, `sourceSerials`, `lastStartedAt`, 6-hour retry backoff). `StartDueBackups` runs every 15 minutes and on
  every USB change (`OnDevicesChanged`), so an overdue USB drive starts backing up within moments of being plugged
  in. After each backup, `ForgetExpired` (`pkg/backup/restic.go`, using `expiredRuns` in `pkg/backup/retention.go`)
  keeps 7 daily, 4 weekly, and 6 monthly UTC buckets per drive-set using `restic forget --prune --max-unused 10%`
  (with a clock guard). `CheckDueBackups` (`pkg/backup/check.go`) runs `restic check` (metadata and structure) within
  15 minutes of a backup and every 7 days (`CheckEvery`), storing `backupCheck:<serial>`.
- **Protection status and alerts (`internal/storage/protection.go`, `internal/notifications/notifications.go`):**
  `GET /api/v1/storage/protection` computes `unprotected`, `basic` (1 counting copy), or `protected` (2+ counting
  copies on different physical disks, inside 30 days, healthy/watch/unknown, check passed), using cached
  `backupRuns:<serial>` rows when a backup drive is unplugged (`away`). Admins see derived bell alerts for
  `backup_due`, `backup_stale` (30 days), and `backup_check_failed` (push delivery to closed phones is tracked in
  #1150).
- **Remote access (`internal/settings/remote.go`, [Remote access path](../remote-access-path.md)):** Opt-in
  WireGuard/Tailscale network coordinated by Autobutler's Headscale (`https://quark.ts.autobutler.org`), with each
  Quark enrolled in its own isolated Headscale user ("household") and TLS 1.3 (`X25519MLKEM768`) inside the tunnel
  (#5245). Today two different households' Quarks cannot see or reach each other on Headscale, and symmetric NATs
  fall back to shared public relays.

### Gaps on `origin/main` that block off-site recovery today

1. **The backup key dies with the Quark (#5226):** `EnsurePasswordFile` (`pkg/backup/restic.go`) writes 32 random
   bytes to `<data dir>/restic.key` (`0600`) and never shows it to anyone or exports it in `quark bundle export`. If
   the house burns down, every local and off-site restic backup is permanently locked.
2. **The database dump is bound to the old Quark (#5226):** `postgres_backup.dump.mac` is keyed by this install's
   `authSaltSecret` (`pkg/backup/db_backup.go`). A replacement Quark starts with a new `authSaltSecret` and refuses
   the dump (`ErrBackupNotFromThisQuark`), and there is no full-database restore route or first-boot restore screen.
3. **Encrypted chat attachments and avatars are not in snapshots:** `SnapshotBackup` archives each managed drive's
   `files/` folder plus `postgres_backup.dump`, but not `<data dir>/chat-attachments` (already end-to-end encrypted)
   or `<data dir>/avatars` ([Backup](../architecture/backup.md), "The database dump").
4. **Database dumps include derived search indexes:** `db.ExportDatabase` (`internal/db/bundle.go`) excludes
   derived `rebuiltTables` (`file_content`, `file_index`), whereas `pgDumpArgs` (`pkg/backup/postgres_backup.go`)
   dumps every table's data — inflating daily off-site upload sizes unnecessarily.
5. **No tracking of whether a backup is actually off-site:** Two USB drives plugged into the same USB hub show
   **Protected** with the same green meter as a drive stored at a relative's house.

## The real options for an encrypted off-site copy

Four real approaches exist. All three non-Autobutler options use the **exact same encrypted `restic` repository
format**, so a family can start with one and add or switch to another later without changing how their data or
recovery key works.

| Option | Who holds the encrypted copy | Monthly cost | Maintenance for the family | Works on slow home upload? | Needs third-party cloud? | Complexity to build |
| --- | --- | --- | --- | --- | --- | --- |
| **1. Rotated away USB drive** | Your family (relative's house, office, safe deposit box) | **$0/mo** (buy a second USB drive once) | Bring drive home and plug it in on a rhythm (e.g. monthly) | **Yes** (local USB speed; zero internet used) | **No** | **Low** — extends existing USB backup drives |
| **2. Your own S3-compatible bucket or Backblaze B2** | Storage provider you choose directly (Backblaze B2, Cloudflare R2, Hetzner, Scaleway, Wasabi, or your own MinIO/Garage) | **~$6–$15/TB/mo** paid directly to your provider | **Zero** after 10-minute setup | **Yes after seeding** (overnight incremental uploads) | **Yes** (chosen and owned by the user; encrypted before upload) | **Medium** — `restic` speaks `s3:` natively |
| **3. Friend or family member's Quark** | A second Quark you trust to stay plugged in | **$0/mo** (spare drive space at both homes) | **Near zero** after pairing (seed by USB once, then automatic) | **Yes after USB seed** (prefers direct peer link) | **No** (optional Headscale coordination only) | **High** — needs cross-household peering, quotas, append-only server |
| **4. Autobutler-hosted cloud storage** | Autobutler | Recurring subscription | Zero | Yes after seeding | Yes (Autobutler) | **Rejected** — breaks no-subscriptions and privacy rules |

### Option 1: Rotated "away" USB drive (recommended first slice)

A household buys two ordinary USB backup drives — say **Backup A** (stays plugged into the Quark at home for daily
automatic backups) and **Backup B** (marked **"Kept away from home"** in Settings, kept at a parent's house, office,
or safe deposit box).

- **How it feels to a non-engineer:**
  1. Plug in **Backup B**, assign the **Backup drive** role, and switch on **Keep this drive away from home** with a
     swap rhythm (default **Monthly**; options: **Weekly**, **Monthly**, **Every 3 months**).
  2. Quark backs up onto it right away, runs its integrity check, and tells you: **"Backup B is up to date. Eject it
     and take it to its away spot."**
  3. While **Backup B** is unplugged and fresh, Quark shows your off-site copy as **Current**.
  4. If you forget and leave **Backup B** plugged into the Quark for more than 3 days after its backup finishes, Quark
     stops calling it off-site and reminds you gently to eject it and take it away.
  5. When the month is up, the bell reminds you: **"Time to swap Backup B."** The next time you visit, you bring it
     home and plug it in. `OnDevicesChanged` (`pkg/backup/schedule.go`) starts the backup automatically — no buttons to
     tap. Once it finishes and passes its check, Quark tells you it is safe to eject and take back.
- **Strengths:** Completely satisfies every constraint in #4448 (zero third-party servers, zero subscriptions, zero
  monthly bill, works with a 5 Mbps rural internet connection, handles 4 TB libraries in minutes over USB, and builds
  on code that already ships).
- **Limits:** Up to one swap interval (e.g. up to 30 days) of brand-new files could be lost if a fire happens the day
  before a swap — though recent phone photos usually still sit on family phones. It also requires a human to remember
  to carry the drive.

### Option 2: Encrypted `restic` to your own S3-compatible bucket or Backblaze B2 (recommended second slice, opt-in)

For families who will not reliably carry a hard drive across town — or who live far from relatives and want nightly
automatic off-site protection — Quark can back up directly to an S3-compatible object-storage bucket the household
owns.

- **Why `s3:` over HTTPS is the right protocol:** `restic` has a mature, first-party `s3:` backend with zero extra Go
  SDK dependencies in Quark. Backblaze B2 supports the S3-compatible API (`s3:https://s3.<region>.backblazeb2.com/<bucket>`)
  using bucket-scoped Application Keys, and the exact same `s3:` backend also works with Cloudflare R2, Hetzner Object
  Storage, Scaleway, Wasabi, AWS S3, and self-hosted S3 servers like Garage or MinIO.
- **Setup stays plain and provider-neutral:** Settings offers **Cloud storage (bring your own)**, off by default. It
  includes quick endpoint templates for well-known S3-compatible providers (starting with Backblaze B2, Cloudflare R2,
  and Custom S3-compatible) purely to save the person from mistyping an endpoint URL — never affiliate links, never
  sponsored badges, never an account-creation paywall inside Quark. A plain guide explains how to create a single
  private bucket and a **key restricted to that one bucket**.
- **Ransomware / compromised-Quark protection (optional Object Lock):** Because S3-compatible providers like Backblaze
  B2 support **Object Lock** (immutable retention for N days), an advanced tip in the guide explains how to turn on a
  bucket retention lock if desired, or at minimum use a scoped key that can only touch that one bucket.
- **Important policy tension to settle with the owners:** Issue #4448 originally wrote *"No user data is cached or
  stored on a CDN or any third-party service."* Strictly read, that forbids Option 2 even when encrypted client-side
  and chosen by the user. Practically, every byte is encrypted by `restic` on the Quark before leaving the home
  network, nothing goes to a CDN, nothing is on by default, and [Privacy Policy](../privacy-policy.md) already
  distinguishes user-chosen optional external connections (like custom map tiles, RSS feeds, or Google Drive import)
  from Autobutler cloud hosting. **Open Question 1** asks Brandon and James to rule explicitly on whether opt-in BYO
  S3/B2 is allowed.

### Option 3: A friend's or family member's Quark as the target (recommended third slice)

Two households that each own a Quark — for example, parents and adult children, or two close friends — give each
other a slice of spare USB drive space so each Quark backs up encrypted copies to the other automatically.

- **How it works technically:**
  - The host Quark mounts a dedicated backup drive (or allocates a hard byte cap, e.g. 2 TB, on a drive) and serves
    `restic`'s official HTTP **REST repository protocol** (`rest:https://...`), implemented either by embedding
    restic's minimal REST server semantics behind a scoped Quark route or running `rest-server` (BSD-2-Clause) in
    **`--append-only` mode**.
  - **Append-only by default:** The sending Quark can upload new encrypted packs and snapshots, and read packs for
    restore or verification, but **cannot delete or overwrite existing packs directly** (preventing a compromised
    sender from wiping its own off-site history). Pruning runs only under an explicit, rate-limited host-side or
    co-signed retention window.
  - **Quota enforcement:** The host Quark enforces a strict byte cap per paired guest so one family's 4K video spree
    can never fill the host's own drives.
  - **Pairing and trust:** Both admins pair their Quarks with a short one-time pairing code and confirm a **safety
    number** (reusing the same verification model as [Chat security](../chat-security.md)) so neither the network nor
    the coordination server can substitute a peer. The host family can see **only** how many gigabytes are used and
    when the last backup landed — never a single filename, photo, or account name.
  - **Initial USB seed (strongly recommended):** Rather than pushing 1 TB over two home internet connections, the
    sender can take a USB drive once to the friend's house, seed the encrypted repository locally into the peer slot,
    and let nightly incremental deltas run over the internet afterward.
- **Why this comes after Options 1 and 2 (honest engineering tradeoffs):**
  1. **Cross-household networking does not exist yet:** Today Autobutler's Headscale (`internal/settings/remote.go`)
     isolates every household into its own Headscale user; two Quarks cannot address each other without an `iac`
     cross-household peering change (or a dedicated WireGuard peer config).
  2. **Relay limits:** As [Remote access path](../remote-access-path.md) shows, routers with symmetric NAT fall back
     to shared public relays. Bulk backup traffic must stay off shared relays (capping or pausing when the path is
     `relay` and preferring `direct` UDP 41641).
  3. **Two homes must stay reliable:** If the friend's Quark is turned off, moves ISP, or fills its disk, the backup
     stalls until both sides coordinate.

### Option 4: Should Autobutler host encrypted storage? (No — rejected)

**Decision: Autobutler does not host off-site backups and never puts subscriptions in the UX.**

Even though `restic` encrypts everything client-side so Autobutler could never read a file, operating a hosted backup
service conflicts with Quark's core design for four concrete reasons:

1. **Hard constraint — no subscriptions in the UX:** Hosting gigabytes costs Autobutler real money every month per
   household, which forces recurring billing, storage tiers, payment failures, grace periods, and upgrade prompts
   inside the app.
2. **Privacy policy promise:** [Privacy Policy](../privacy-policy.md) promises plainly: *"AutoButler does not host,
   copy, or store household files in an AutoButler cloud."* Keeping that statement unconditionally true is far
   stronger than adding fine print about encrypted buckets.
3. **Operational and legal liability:** Running durable multi-terabyte storage makes Autobutler responsible for
   billing disputes, expired credit cards leading to data deletion, 24/7 availability SLAs, and legal preservation
   requests.
4. **No lock-in:** Because Option 2 uses standard S3-compatible APIs, any household that wants cloud storage gets
   competitive raw-storage pricing (~$6/TB/month directly from a provider) and can move providers at any time. If
   Autobutler ever offered an optional external storage service years from now, it would remain outside Quark's UX
   and plug into the exact same standard S3 interface as any other provider.

## Client-side encryption and who holds the key

```mermaid
flowchart LR
    subgraph home["Your Quark at home"]
        files["Household files & photos"]
        db["PostgreSQL dump\n(accounts, albums, calendars,\nencrypted Vaults & Chats)"]
        restic["restic client-side encryption\n(AES-256-CTR + Poly1305-AES)"]
        slot1["Key Slot 1: restic.key\n(stays on Quark for unattended runs)"]
        files --> restic
        db --> restic
        slot1 -.->|"unlocks automatically"| restic
    end

    subgraph offsite["Off-site copy (untrusted holder)"]
        repo["Encrypted restic repository\n(USB away drive / BYO S3 or B2 / Peer Quark)\nOpaque chunks only — no filenames or contents"]
    end

    subgraph envelope["Sealed Envelope (kept separate from both)"]
        card1["Card 1: Backup Recovery Key (16 words)\nKey Slot 2 — opens repository on a new Quark\nDoes NOT open personal Vaults or Chats"]
        card2["Card 2: Admin Account Recovery Phrase (16 words)\nFrom Household handover — signs in & opens admin Vault"]
    end

    restic -->|"ciphertext only"| repo
    card1 -.->|"unlocks on replacement Quark"| repo
```

### How the data is encrypted

- **Layer 1 — Repository encryption (`restic`):** Before any chunk is written to a USB drive, uploaded to S3/B2, or
  sent to a friend's Quark, `restic` splits files with content-defined chunking, encrypts every data pack, directory
  tree, snapshot header, and database dump with **AES-256-CTR** and authenticates it with **Poly1305-AES** under a
  random 256-bit repository master key. Filenames, folder trees, photo counts, and database contents are all hidden
  inside ciphertext.
- **Layer 2 — Personal Vault and Chat encryption (already shipped):** Inside `postgres_backup.dump` (and
  `chat-attachments/`), every account's Password Vault and End-to-End Encrypted Chat remain sealed under
  `XChaCha20-Poly1305` keys wrapped by each person's own login password and 16-word account recovery phrase
  ([Authentication](../auth.md), [Chat security](../chat-security.md)). Opening the restic backup never opens
  anyone's personal vault or private messages.
- **Transport encryption (for online targets):** S3/B2 uploads travel over HTTPS (TLS 1.2/1.3) on top of `restic`'s
  ciphertext. Peer-Quark backups travel over WireGuard + TLS 1.3 (`X25519MLKEM768`, #5245) on top of `restic`'s
  ciphertext.

### Who holds the key (and how it ties to Household handover)

To make an off-site copy actually recoverable after a fire — without making unattended nightly backups impossible —
every backup repository uses **two restic key slots** (`restic key add`, shared with #5226):

1. **Key Slot 1 — Device key (`<data dir>/restic.key`):** The existing 32-byte random key on the Quark (`0600`). It
   lets the Quark run scheduled nightly backups, retention pruning, and weekly integrity checks without asking a human
   for a password.
2. **Key Slot 2 — Household Backup Recovery Key (16 words):** A human-writable 16-word phrase (~128 bits of entropy,
   using the same clean word list style as Quark's 16-word account recovery phrases from #3141/#3183 so households do
   not have to transcribe error-prone base64).
   - Generated once on the admin's device when setting up portable recovery or the first off-site target.
   - Added to the repository via `restic key add` and **never saved to disk on the Quark**.
   - Setup asks the admin to write it down by hand and confirm three randomly chosen words before enabling off-site
     backup.
   - **If you lose the paper while your Quark is still alive:** An admin opens **Settings > Storage and backups >
     Backup Recovery Key > Replace key**, re-confirms their password, writes down a brand-new 16-word phrase, and the
     Quark uses Slot 1 to add the new slot and remove the old one across every connected/reachable target — with
     **zero re-upload** of your backups.
   - **When adding a second backup target later:** The admin enters the existing 16-word Backup Recovery Key once so
     **one** envelope opens every backup drive and off-site copy (or rotates to a new key across all targets).

*Alternative considered (Sub-option B, listed in Open Question 3):* Store the 16-word phrase itself inside
`<data dir>/restic.key` so every new target gets it automatically and an admin can re-confirm their password to view
it again. That reduces friction when adding a second backup drive, at the cost of keeping the human recovery key on
disk and exposing a "reveal key" endpoint. Two key slots (Sub-option A) is recommended because it allows clean key
rotation without re-encrypting terabytes and never needs a reveal endpoint.

### How this connects to the Household sheet and Sealed envelope

[Household handover](./household-handover.md) already splits family instructions into two separate pieces of paper:
a **Household sheet** (safe to lose, holds zero secrets) and a **Sealed envelope** (kept in a fireproof safe, with
the will, or with a trusted relative). Off-site backup fits straight into that model without breaking its rule that
the Household sheet never prints any key:

- **On the printable Household sheet (still zero secrets):** Add two fill-in/printed lines under where the backup
  drives are kept:
  - *"Where our off-site copy is kept"* (for example: *"USB drive 'Backup B' at Aunt Sarah's house"*, *"Backblaze B2
    bucket `smith-family-quark`"*, or *"Paired with Uncle Mark's Quark"*).
  - *"Where the Backup Recovery Key envelope is kept."*
- **In the Sealed envelope — two clearly labeled handwritten cards:**
  - **Card 1 — Backup Recovery Key:** The 16-word Backup Recovery Key, plus (if using BYO S3/B2) the provider name,
    bucket endpoint/name, and a read-only restore access key (or where that account login is kept). **What it opens:**
    every family photo, file, album, calendar, and the Quark's encrypted database on a brand-new Quark. **What it does
    not open:** anyone's personal Password Vault or End-to-End Encrypted Chats.
  - **Card 2 — Admin Account Recovery Phrase** (already defined in [Household handover](./household-handover.md)):
    Signs in to the admin's account and unwraps their personal Password Vault and Chat.

Keeping Card 1 and Card 2 distinct lets a household store Card 1 with a second adult or trusted relative so family
photos survive a house fire **without** handing that person access to the admin's personal passwords.

**Plain placement rule shown in the app:** *"Never tape this key to your away drive, and never save it in the same
cloud bucket. Keep it separate from both your Quark and your off-site copy — for example, in a fireproof safe or a
sealed envelope at a different address."*

## What is backed up (and what is not)

Every off-site snapshot uses the same `SnapshotBackup` payload as a local backup drive, with two targeted fixes so a
brand-new Quark restores cleanly:

| Category | Included? | How it is stored | Plain-language detail |
| --- | --- | --- | --- |
| **Household files, photos, videos, documents, books, music** | **Yes** | Each selected data drive's `files/` tree, restic-encrypted | Built-in storage and every attached USB data drive, including `groups/<name>/Shared library` and `.quark-originals` so edited photos can still be reverted. |
| **Database (`postgres_backup.dump`)** | **Yes** | Custom-format `pg_dump`, restic-encrypted | Accounts (auth key hashes & salts, never raw passwords), groups, folder permissions, photo albums, favorites, tags, captions, photo edits, calendars, reading progress, book annotations & edits, feeds, and Quark settings. |
| **Password Vaults (`vault_keys`, `vault_items`)** | **Yes** | Inside `postgres_backup.dump`, **double-encrypted** | Already end-to-end encrypted under each account's password/recovery-phrase-wrapped vault key before it ever reaches PostgreSQL or restic. |
| **Encrypted Chat (`chat_*` tables + `chat-attachments/`)** | **Yes** *(after Ticket 1)* | Messages in `postgres_backup.dump`; attachment ciphertexts from `<data dir>/chat-attachments` | Already end-to-end encrypted per channel. Ticket 1 closes the current `origin/main` gap where `chat-attachments/` is not yet included in `SnapshotBackup`. |
| **Profile avatars (`<data dir>/avatars`)** | **Yes** *(after Ticket 1)* | Archived alongside files | Small image files; closes parity gap with `quark bundle export`. |
| **Trash (`trash/`)** | **No** | Excluded | Trashed items sit beside `files/` (`TrashDir`) and auto-expire after 30 days; older snapshots already keep files deleted before the snapshot. |
| **File version history (`.quark-versions`) & temp checkpoints** | **No** | Excluded (`--exclude`) | Snapshots themselves provide point-in-time history across 7 days / 4 weeks / 6 months. |
| **Derived search indexes (`file_content`, `file_index`)** | **Schema only** *(after Ticket 1)* | `--exclude-table-data` in `pg_dump` | Rebuilt automatically on startup (`internal/db/bundle.go` already excludes these); cuts daily off-site DB upload size sharply. |
| **Anonymous poll voter key (`secrets/chat-poll-voter.key`)** | **No** | Intentionally excluded (#3942) | Keeps anonymous poll votes unlinked from accounts in every backup copy. |
| **Machine keys & caches (`restic.key`, `certs/`, `tsnet/`, `cache/`, `tmp/`)** | **No** | Intentionally excluded | Machine-specific or regenerated; never place `restic.key` inside the backup it encrypts. |

**Unplugged USB data drives:** If your Quark has a second USB drive that holds photos and that drive is unplugged when
a scheduled off-site backup runs, Quark skips it (as `StartDueBackups` already does) and shows **that specific drive**
as missing from the off-site copy on the Storage page so nothing is overstated.

## Restore and test-restore in plain steps

A backup nobody has ever tested is a hope, not a backup. This design treats both routine testing and full disaster
recovery as first-class screens in the app — no command line required for a normal family.

### 1. Routine test-restore (2 minutes, changes nothing on your Quark)

Two checks work together:

- **Automatic weekly integrity check (hands-off):** Every week (and after every backup on USB), the Quark runs
  `restic check` to verify repository indexes, trees, and snapshot structure. On S3/B2 this reads only small metadata
  files (negligible download cost) and never downloads your whole library. On USB drives and Peer Quarks, an optional
  quarterly sampled check (`restic check --read-data-subset=1%`) also reads real encrypted data blocks to catch
  silent disk rot; on S3/B2, sampled data reads are capped at **50 MiB/month** by default so egress fees stay near
  zero.
- **Guided "Test your recovery" drill (human-run once after setup, then a quiet yearly reminder):**
  1. Open **Settings > Storage and backups > Off-site backup** and tap **Test recovery**.
  2. Go get your sealed **Backup Recovery Key** envelope — this confirms you actually know where it is and can read
     what you wrote.
  3. Type the 16-word Backup Recovery Key into the prompt.
  4. Quark opens the off-site copy using **only** the key you typed (ignoring local `restic.key`), checks the newest
     snapshot, decrypts one small recent file into memory (discarded immediately) and checks that
     `postgres_backup.dump` unpacks cleanly.
  5. Quark tells you plainly: **"Recovery test passed — opened the backup of Nov 8 with your key and read a file
     cleanly. Nothing on your Quark was changed."**
  6. If the key does not work, Quark tells you immediately while your Quark is still healthy and offers **Replace
     Backup Recovery Key** so you can write a fresh card without re-uploading anything.

### 2. Disaster restore onto a brand-new Quark (when the old Quark is gone)

This flow implements the off-site half of #5226. It runs on first boot of any uninitialized Quark (`setup: false`):

1. Plug your replacement Quark into power and your home internet box, connect on home Wi-Fi, and open Quark.
2. On the welcome screen, tap **Restore from a backup** (instead of **Set up a new Quark**).
3. Choose where your off-site copy lives:
   - **A backup drive plugged into this Quark** (your rotated away USB drive),
   - **Your own cloud storage (S3 / Backblaze B2)** — enter the bucket address and restore key from Card 1, or
   - **A friend's or family member's Quark** — enter a one-time restore code from their Quark (or plug in a USB drive
     they copied your encrypted folder onto so you do not have to download terabytes over the internet).
4. Type the **16-word Backup Recovery Key** from Card 1 of your sealed envelope.
5. Quark opens the repository and shows the available backup dates and sizes (for example: *"Nov 8, 2026 · Built-in
   storage, Photos (1.2 TB)"*). Pick the newest one (or an earlier date if recovering from accidental deletion).
6. **Map drives if you had an extra USB data drive:** If the backup includes a USB drive like *Photos (USB 90C82C65)*,
   plug in a new USB drive large enough to hold it and pick it — or choose built-in storage if it fits.
7. Tap **Restore this Quark** and wait while Quark restores:
   - First, the full PostgreSQL database (`pg_restore --single-transaction`, followed by migrations if the new Quark
     runs a newer version — matching `quark bundle import`). Because this is a brand-new uninitialized Quark, it
     restores the whole database including the original `authSaltSecret` and `users` table instead of hitting
     `ErrBackupNotFromThisQuark`.
   - Next, all household files, `.quark-originals`, `chat-attachments/`, and `avatars/`, streaming directly from
     `restic` onto the target drives with live progress.
   - Finally, Quark generates a fresh local `restic.key` (Slot 1) for future backups, marks search indexes for
     background rebuild, and restarts into normal service.
8. **Sign in as usual:** Every household member signs in with the **same username and password** they used before.
   Because the original `authSaltSecret`, `users`, `vault_keys`, and `chat_*` rows came back intact, every account's
   Password Vault and encrypted Chat unlock normally — and if the admin is gone, Card 2 (the Admin Account Recovery
   Phrase from [Household handover](./household-handover.md)) works right away. If Remote Access was on before, an
   admin simply toggles it back on once so phones reconnect.

### 3. Restoring a single deleted file, vault, chat, or album on a living Quark

When your Quark is still alive and you only need something from an older off-site snapshot, open **Settings > Storage
and backups > Off-site backup**, pick a backup date, and use the existing **Restore files** (restores without
overwriting existing files, JN-SD-015), **Restore vaults**, **Restore chat**, or **Restore albums and favorites**
(JN-SD-020) flows. `restic restore --include` pulls only the requested files or database dump rather than downloading
the entire repository.

## Bandwidth and schedule on a home connection

Most home internet plans are lopsided: 300–1,000 Mbps down, but only **10–40 Mbps up** (1.25–5 MB/s). Saturating a
home upload link ruins video calls, online games, and web browsing for the whole family. Off-site online backups
(Options 2 and 3) therefore treat home upload bandwidth as a scarce shared resource.

### Realistic timing expectations (shown plainly during setup)

| Household library size | First upload at 10 Mbps (~1.25 MB/s) | First upload overnight only (8 hr/night at 10 Mbps) | Typical nightly update (~1 GB/day at 10 Mbps) |
| --- | --- | --- | --- |
| **100 GB** | ~22 hours | ~3 nights | ~13 minutes |
| **500 GB** | ~4.6 days | ~14 nights | ~13 minutes |
| **2 TB** | ~19 days | ~8 weeks | ~13 minutes |

- **Resumable initial upload:** Because `restic` writes deduplicated pack files and periodic index checkpoints as it
  uploads, an interrupted multi-day first backup (power cut, overnight window closing, ISP drop) does not start over
  from zero — the next pass skips chunks already stored in the repository and continues with what remains.
- **No multi-week upload for Option 1 or seeded Option 3:** A rotated USB drive copies locally at USB speed (500 GB in
  ~1–2 hours). For a friend's Quark (Option 3), carrying a USB drive once to seed the encrypted repository avoids
  uploading terabytes over home internet completely.

### Plain-language controls

- **Schedule presets (Options 2 and 3):**
  - **Overnight (default, recommended):** Starts at **01:00**, pauses cleanly at **06:00** local time so daytime
    internet stays untouched.
  - **Daily (any time):** Runs once every 24 hours with a gentle background speed cap.
  - **Weekly:** Runs once a week overnight.
- **Upload speed limit (`restic --limit-upload`):**
  - **Gentle (default during daytime / background):** **4 Mbps (500 KiB/s)** — small enough that Zoom calls and
    streaming stay smooth on a 10–20 Mbps cable uplink.
  - **Overnight window:** **25 Mbps (3,125 KiB/s)** default cap (prevents router bufferbloat while finishing quickly
    on faster connections), adjustable in an **Advanced** row (Mbps slider or Unlimited).
- **Optional monthly upload cap (for metered ISPs):** Off by default. A household on a 1.2 TB ISP cap can set a
  monthly budget (for example, **200 GB/month** during the initial seed) so Quark pauses automatically before
  triggering ISP overage fees and resumes on the first of the next month.
- **Retention pruning frequency and board limits:** On low-power ARM boards (4 cores, 2–8 GB RAM,
  [Capacity](../architecture/capacity.md)), running `restic forget --prune` on a remote repository after every single
  nightly run wastes API calls and RAM. Online targets run `ForgetExpired` **weekly** (keeping the same 7 daily / 4
  weekly / 6 monthly UTC policy, `--max-unused 10%`) with `GOMAXPROCS=2` and bounded memory (`GOMEMLIMIT` scaled to
  half of available RAM, capped at 1 GiB) inside the existing `copy` `IOSemaphore` lane so interactive Photos and
  Files stay responsive.
- **Peer Quark relay guard (Option 3):** Before starting a scheduled peer upload, Quark checks the peer's path
  (`direct` vs. `relay`, [Remote access path](../remote-access-path.md)). Direct peer links use the normal speed cap;
  relayed links cap at **1 Mbps** for small deltas (<500 MB) and pause larger uploads with a plain hint to enable
  router port mapping (UPnP / UDP 41641).

## Cost shown to the person

There are **no subscriptions, no plan tiers, and no Autobutler billing anywhere in Quark**. When an admin chooses an
off-site option, Quark shows the real money involved in plain numbers computed from **this Quark's actual used
space** (plus ~15% headroom for 6 months of deduplicated snapshot history):

### Reference comparison (estimates, not vendor quotes)

| Data on Quark | Rotated away USB drive | Friend / family Quark | Backblaze B2 (~$6/TB/mo, 3× free egress) | Cloudflare R2 (~$15/TB/mo, $0 egress) |
| --- | --- | --- | --- | --- |
| **250 GB** | $0/mo (~$50–$70 drive once) | $0/mo | ~$1.75/mo | ~$4.30/mo |
| **500 GB** | $0/mo (~$60–$80 drive once) | $0/mo | ~$3.45/mo | ~$8.60/mo |
| **1 TB** | $0/mo (~$60–$90 drive once) | $0/mo | ~$6.90/mo | ~$17.25/mo |
| **2 TB** | $0/mo (~$80–$110 drive once) | $0/mo | ~$13.80/mo | ~$34.50/mo |
| **4 TB** | $0/mo (~$110–$140 drive once) | $0/mo | ~$27.60/mo | ~$69.00/mo |

*Note on cold archive tiers (such as AWS S3 Glacier Deep Archive):* Setup copy explicitly warns **against** Glacier
or deep-archive storage classes. `restic` reads index and metadata packs during checks, prunes, and restores; cold
storage classes either fail those reads or trigger steep retrieval and minimum-duration fees.

### What the app displays

- **Before setup (chooser screen):** Each of the three options shows one honest line:
  - *Rotated USB drive:* **"$0/month — uses a second USB drive you already own."**
  - *Friend or family Quark:* **"$0/month — uses spare space on a Quark you trust."**
  - *Your own cloud storage:* **"Paid directly to your storage provider — Autobutler charges nothing. For your
    420 GB of files, typical storage costs roughly $2.50–$3.00/month (estimate)."**
- **After setup (on the Off-site backup card for S3/B2):** Displays the real compressed/deduplicated size reported by
  `restic stats --mode raw-data` (cached in `settings` after each backup so no extra API requests run on page load)
  plus an optional estimated monthly cost using a rate the user can edit or hide, labeled *"Estimate based on your
  entered rate — check your provider for exact billing."* Also shows a one-line reminder about restore download fees
  when the provider charges egress.

## Protection status and failure alerts

### Honest off-site status on the Storage page

Today `GET /api/v1/storage/protection` (`internal/storage/protection.go`) reports `unprotected`, `basic`, or
`protected` without knowing whether any copy is outside the house.

**Recommended update:** Keep the three familiar meter levels (`Unprotected`, `Basic`, `Protected`) and add an
explicit `offsite` summary (`none`, `current`, `at-home`, `behind`, `failed`) shown right on the Protection card:

- A **rotated away USB drive** counts as `offsite: current` **only when** its newest copy is inside its swap window
  (plus 7 days grace), its last check passed, its health is not `replace-soon`, **and it is currently unplugged**.
  While it is plugged in at home after a fresh backup, it still counts as a *local* copy, and the card reads:
  **"Backup B is up to date — eject it and take it away from home."**
- A **BYO S3/B2 bucket** or **Peer Quark** counts as `offsite: current` when its newest snapshot covers every current
  data drive within its staleness window (14 days for daily schedules, 35 days for weekly) and its last check passed.
- A counting off-site copy also counts as a distinct physical disk toward the overall `Protected` level (so a
  household with one local backup drive plus one healthy off-site copy reaches **Protected · Off-site copy current**).

### Failure and swap alerts

All off-site alerts follow Quark's existing derived, admin-only notification design
(`internal/notifications/notifications.go`, [Notifications Journeys](../user-journeys/notifications.md)), so alerts
never pile up and clear automatically the moment the problem is fixed:

| Notification type | When it appears (admins only) | Plain-language message | When it clears |
| --- | --- | --- | --- |
| `offsite_swap_due` | Away USB drive's newest copy is older than its swap rhythm (e.g. 30 days) | *"Time to swap Backup B — last updated Oct 4. Bring it home and plug it in."* | As soon as a new backup completes on that drive |
| `offsite_drive_still_home` | Away USB drive finished a fresh backup more than 3 days ago and is still plugged in | *"Backup B is still plugged in at home. Eject it and take it to its away spot."* | As soon as the drive is ejected / unplugged |
| `offsite_backup_failed` | 2 consecutive scheduled online backups fail, or 1 permanent error (bad credentials, bucket/quota full) | Plain cause without raw stack traces, e.g. *"Off-site backup couldn't sign in to your storage bucket."* or *"Uncle Mark's Quark hasn't been reachable for 3 days."* | As soon as an off-site backup succeeds |
| `offsite_backup_stale` | Online off-site copy is older than 14 days (daily) or 35 days (weekly) | *"Your off-site copy is out of date — last updated Oct 18."* | As soon as a new off-site backup succeeds |
| `offsite_check_failed` | Periodic `restic check` on the off-site target reports damaged or missing data | *"Your off-site backup failed its check on Dec 8. Open Storage and backups to fix it."* | As soon as a later check passes |
| `offsite_key_untested` | 12 months since the last successful **Test recovery** drill (dismissible, can be turned off) | *"Check that you can still find and open your Backup Recovery Key (takes 2 minutes)."* | As soon as Test recovery passes |

- Every new type gets its own switch under **Settings > General > Notifications** (JN-NT-004).
- Once push notifications (#1150) ship, `offsite_backup_failed`, `offsite_check_failed`, and `offsite_swap_due` send
  generic, privacy-preserving push pings to admin phones (*"Quark: off-site backup needs attention"*) with no bucket
  names, hostnames, or file details in the push payload.

## Threat model: what this covers and what it does not

| Threat | Covered? | How / why |
| --- | --- | --- |
| **House fire, flood, or burglary taking Quark + local USB drives** | **Yes** | Off-site copy survives outside the house and restores onto a brand-new Quark with Card 1 (Backup Recovery Key). |
| **Stolen away USB drive, breached S3/B2 provider, or curious peer-Quark host** | **Yes** | Client-side `restic` encryption (AES-256-CTR + Poly1305-AES) hides all files, filenames, and database contents. Vaults and chats have a second E2EE layer. |
| **Compromised Quark trying to erase off-site history** | **Partially / Yes with lock** | Peer Quark runs append-only by default; S3/B2 supports optional provider Object Lock so old snapshots cannot be deleted during their retention lock. |
| **Silent corruption on the off-site copy** | **Yes** | Periodic `restic check` + sampled read checks + guided Test recovery drill detect damage early and alert admins. |
| **Losing both the Quark and the Backup Recovery Key** | **No** | Zero escrow: neither Autobutler, the cloud provider, nor a friend can unlock the repository without the key. |
| **Attacker steals both the off-site copy AND Card 1 (Backup Recovery Key)** | **Files: No; Vault & Chat: Yes** | Card 1 opens household files and non-E2EE tables, but never opens personal Password Vaults or E2EE Chats without each account's password or Card 2. |
| **Files added since the last swap or nightly run** | **No** | RPO equals the swap rhythm (rotated USB) or up to 24 hours (nightly online). |
| **Storage metadata (total size, upload schedule, home IP)** | **No** | The cloud provider or peer host sees encrypted byte counts, backup times, and network connection metadata. |
| **Unplugged USB data drives during a backup** | **No** | Skipped during that run and flagged per drive on the Storage page. |

## Technical architecture sketch

To avoid duplicating `pkg/backup`, local USB drives and off-site targets share one narrow repository abstraction:

- **`ResticTarget` (`pkg/backup/restic.go`):** Refactor `ResticRunner`'s `target vfs.VFS` parameter into a small
  `ResticTarget` struct describing:
  - `Kind`: `local-drive`, `s3`, or `peer-quark`
  - `RepositoryURI`: local path (`<mount>/backups/restic`), `s3:https://...`, or `rest:https://...`
  - `Env`: target-specific environment variables (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION`,
    or `RESTIC_REST_USERNAME` / `RESTIC_REST_PASSWORD`) passed **only** via `cmd.Env`, never command-line flags or
    logs
  - `UploadLimitKiB`, `ReadDataSubset`, `PruneEvery`
- **Credentials at rest (Option 2 & 3):** Bucket access keys and peer tokens are stored in `settings` encrypted under
  a key derived from a machine secret in `<data dir>/secrets/offsite-creds.key` (`0600`) — **excluded from
  `postgres_backup.dump` / snapshots** (or cleared on restore) so an off-site backup never stores live write
  credentials to itself inside the dump.
- **No new database tables in Phase 1 or Phase 2:** Away-drive metadata (`awayDrive:<serial>`), off-site target
  config (`offsiteTarget:<id>`), cached stats (`offsiteStats:<id>`), failure counters (`offsiteState:<id>`), and last
  recovery test timestamp live as JSON rows in the existing `settings` table (`settingsutil`), matching
  `backupSchedule:<serial>`, `backupRuns:<serial>`, and `backupCheck:<serial>`.

## Follow-up build tickets

Numbered in landing order under epic [#517](https://github.com/autobutler-org/quark/issues/517). Phases 2 and 3 wait
on owner sign-off on the open questions below.

### Foundation and Phase 1: Portable key + Rotated away USB drive

1. **`backup: archive encrypted chat-attachments and avatars in snapshots and exclude rebuilt search tables from pg_dump`** — **Size: S.**
   **Difficulty: standard (narrow `pkg/backup` snapshot/dump update matching `bundleutil` and `db.ExportDatabase`).**
   Include `<data dir>/chat-attachments` and `<data dir>/avatars` in `SnapshotBackup` (`pkg/backup/restic.go`,
   `snapshot.go`) and pass `--exclude-table-data` for `rebuiltTables` (`file_content`, `file_index`) in `pgDumpArgs`
   (`pkg/backup/postgres_backup.go`), keeping restore parity with `quark bundle`.
   **Built in #5444.** Avatars needed nothing: they already live in `files/.quark-avatars` (#2968).

2. **`backup: portable Backup Recovery Key (restic multi-key) and Test recovery API`** *(coordinates with #5226)* — **Size: M.**
   **Difficulty: hard (key lifecycle, restic multi-key add/rotate, admin password re-auth, and zero-storage secret handling).**
   Add `AddKey`, `RemoveKey`, and `TestRecovery` (unlocking with caller-supplied phrase only, verifying newest
   snapshot + decrypting one sample file and dump header in memory) to `ResticRunner`, with admin-only HTTP endpoints
   and a 16-word phrase generator + 3-word confirmation flow in Settings.

3. **`backup: full-Quark restore onto an uninitialized replacement Quark`** *(implements #5226)* — **Size: L.**
   **Difficulty: hard (first-boot full `pg_restore`, `authSaltSecret` continuity, drive serial remapping, and atomic failure cleanup).**
   Add first-boot **Restore from a backup** flow when `setup == false`: unlock a plugged-in restic backup drive (and
   later any `ResticTarget`) with the Backup Recovery Key, run full `pg_restore --single-transaction` + schema
   migrations, stream files, `.quark-originals`, `chat-attachments`, and `avatars` onto mapped drives, regenerate
   local `restic.key`, and trigger search-index backfill.

4. **`backup: rotated "away" USB drive setting, swap schedule, and honest off-site protection status`** — **Size: M.**
   **Difficulty: standard (additive settings row, `internal/storage/protection.go` off-site status rules, and derived notifications).**
   Store away-drive flag and swap rhythm (`weekly` / `monthly` / `quarterly`) per `snapshot-backup` serial, extend
   `GET /api/v1/storage/protection` with an `offsite` status (`none`, `current`, `at-home`, `behind`, `failed`) that
   counts an away drive as off-site only while unplugged after a fresh checked backup, and add `offsite_swap_due`,
   `offsite_drive_still_home`, and `offsite_key_untested` in `internal/notifications/notifications.go`.

5. **`frontend: away-drive controls, updated Protection card, Test recovery drill, and Household sheet off-site lines`** — **Size: M.**
   **Difficulty: standard (Storage UI cards/dialogs, `quark_widgets` Protection card update, notification tiles, and printable sheet update).**
   Wire the **Keep this drive away from home** switch, swap cadence picker, "safe to eject and take away" banner,
   guided **Test recovery** dialog, notification toggles, and non-secret off-site location lines on the printable
   Household sheet (#5224).

### Phase 2: Bring-your-own S3-compatible / Backblaze B2 target *(gated on Open Question 1)*

6. **`backup: ResticTarget abstraction, encrypted remote credentials, upload throttling, and overnight scheduling`** — **Size: L.**
   **Difficulty: hard (cross-package `pkg/backup` refactor, secret-at-rest isolation from DB dumps, `--limit-upload`, overnight window pausing, monthly byte cap, and weekly remote prune with ARM memory bounds).**
   Refactor `ResticRunner` to accept `ResticTarget`, store S3 credentials encrypted under `<data dir>/secrets/offsite-creds.key`
   (excluded from backups), wire `--limit-upload`, quiet-hour windows, optional monthly upload budget, weekly remote
   pruning, and `restic check` (with 50 MiB/month cap on sampled data reads).

7. **`backup: BYO S3/Backblaze B2 endpoints, connection test, cost stats cache, and failure alerts`** — **Size: M.**
   **Difficulty: standard (admin-only CRUD/test endpoints, `restic stats --mode raw-data` caching, and derived notification types).**
   Add admin routes to configure, test, run, verify, and remove an S3-compatible target; cache stored raw bytes for
   cost estimation; emit `offsite_backup_failed`, `offsite_backup_stale`, and `offsite_check_failed` notifications
   with plain-language error classification (auth error, bucket full, unreachable).

8. **`frontend: Off-site backup chooser, BYO S3/B2 setup with honest cost display, and first-boot cloud restore`** — **Size: M.**
   **Difficulty: standard (plain-language setup flow with zero subscriptions or upgrade prompts, live cost calculator, bandwidth presets, and first-boot S3 restore).**
   Build the **Add off-site backup** chooser comparing all paths honestly, BYO S3/B2 setup with endpoint presets
   (Backblaze B2, Cloudflare R2, Custom S3) and Glacier warning, live monthly cost estimate from Quark storage usage,
   bandwidth/window presets, and cloud restore option on first boot.

### Phase 3: Friend or family member's Quark target *(gated on Open Question 6)*

9. **`remote/iac: scoped cross-household Quark-to-Quark peering for off-site backup`** — **Size: M.**
   **Difficulty: hard (Headscale / WireGuard peering across isolated households without exposing general file/API access, plus direct-path enforcement).**
   Design and ship explicit mutual peering between two households' Quarks restricted to the backup port/route, with
   direct-vs-relay path awareness (`docs/remote-access-path.md`).

10. **`backup: append-only restic REST receiver, per-peer storage quota, and USB seed handoff`** — **Size: L.**
    **Difficulty: hard (scoped peer auth, strict byte quotas, append-only tamper resistance against compromised senders, and local USB seed import/export).**
    Serve a quota-enforced, append-only `restic` REST repository target on a host Quark, support exporting/importing
    an initial encrypted seed on a USB drive, and integrate peer health into `internal/storage/protection.go` and notifications.

11. **`frontend: pair with a friend's Quark, safety-number check, and host quota controls`** — **Size: M.**
    **Difficulty: standard (two-household pairing wizard, safety-number confirmation, and host storage-allocation card).**
    Add the friend/family Quark pairing flow, safety-number verification screen, host-side quota slider and revoke
    button, and peer reachability status on the Off-site backup card.

### Documentation wrap-up

12. **`docs: record settled off-site backup behavior in architecture, privacy policy, and storage journeys`** — **Size: S.**
    **Difficulty: mechanical (moves shipped behavior into existing reference and user-journey docs).**
    Update `docs/architecture/backup.md`, `docs/privacy-policy.md` (adding optional BYO S3/B2 under Optional External
    Requests if Phase 2 ships), `docs/user-journeys/storage-devices.md`, and `docs/user-journeys/notifications.md`,
    and mark this design doc `Status: Built`.

## Open questions for the owner

1. **Allow opt-in BYO S3 / Backblaze B2 (Phase 2) alongside rotated USB and peer Quark?** Issue #4448 wrote *"No user
   data is cached or stored on a CDN or any third-party service."* Recommended: ship Phase 1 (rotated away USB drive)
   first with zero cloud, and approve Phase 2 as an **off-by-default, user-chosen BYO bucket** encrypted client-side
   by `restic` with zero Autobutler hosting or subscriptions — or reject Phase 2 and keep off-site strictly to rotated
   USB + peer Quark.
2. **Confirm Autobutler will not host off-site storage or add paid subscriptions in the UX.** Recommended: confirm.
3. **Backup Recovery Key custody (shared with #5226):** Confirm **Sub-option A** (two restic key slots: on-disk
   `restic.key` for unattended runs + 16-word Backup Recovery Key never saved on the Quark, rotatable while alive) vs.
   **Sub-option B** (single 16-word key stored on disk and re-viewable after password check). Also confirm keeping
   Card 1 (Backup Recovery Key) separate from Card 2 (Admin Account Recovery Phrase) so family files can be restored
   without opening personal vaults.
4. **Protection card wording and levels:** Keep the existing three meter levels (`Unprotected`, `Basic`, `Protected`)
   plus an explicit **Off-site copy** badge/line (recommended), or add a fourth meter level? Confirm that an away USB
   drive counts as off-site only while unplugged after a fresh backup.
5. **Default away-drive rhythm and "still at home" reminder:** Confirm **Monthly** default swap cadence and **3 days**
   plugged in after a fresh backup before nudging the admin to eject and take the away drive off-site.
6. **Phase 2 vs. Phase 3 priority:** If both BYO S3/B2 and Peer Quark are approved, confirm shipping Phase 2 ahead of
   Phase 3 (because `restic` speaks `s3:` natively today while Peer Quark needs cross-household Headscale peering and
   an append-only receiver) — or prioritize Peer Quark first if zero-cloud automatic backup matters more.
7. **Snapshot payload fixes (Ticket 1):** Confirm adding `<data dir>/chat-attachments` and `<data dir>/avatars` to
   `SnapshotBackup` and excluding derived `file_content` / `file_index` data from `postgres_backup.dump`.
