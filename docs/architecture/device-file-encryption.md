# Device file encryption

<!-- cspell:ignore LUKS fscrypt QRKFILE bindfs -->

How Quark encrypts files at rest: what is covered, which keys do it, where they live, how the files already on a drive
are converted, and what has to hold for the work to be called done. [Encryption keys](keys.md) places these keys beside
the account keys, and [One account key hierarchy](../design/account-key-hierarchy.md) has the reasons files are
encrypted at rest and not end to end.

**Status: specified, not built** ([#2625](https://github.com/autobutler-org/quark/issues/2625)). Files are plaintext on
disk today. The build is split into three issues, and this page names which one owns each part:

| Issue | Builds |
| --- | --- |
| [#2626](https://github.com/autobutler-org/quark/issues/2626) | the keys, the encrypted namespace, the plaintext view for restic, the conversion |
| [#2627](https://github.com/autobutler-org/quark/issues/2627) | caches, scratch files, database dumps, and everything else outside `files/` |
| [#2628](https://github.com/autobutler-org/quark/issues/2628) | the power-cut, recovery and leftover-plaintext tests |

## What it protects

| What someone has | Files |
| --- | --- |
| A USB data drive, without the Quark | Protected |
| The disk holding built-in storage, when the [key directory](#the-key-directory) is on another disk | Protected |
| The disk holding both built-in storage and the key directory, such as a Raspberry Pi's SD card | **Not protected** |
| The whole Quark, switched off | **Not protected** |
| A shell on the running Quark, or the Quark's own software | **Not protected** |

The third row is the default install. Built-in storage and the device key sit on one disk there, because neither
supported board has a TPM to hold the key. Built-in storage is encrypted all the same, so there is one storage format,
and so that the later **Stay locked after restart** mode has something to lock.

The Storage page has to say this when encryption ships. The text for a USB drive:

> The files on this drive are encrypted. Without this Quark or your Backup Key, nobody can read them. This does not
> protect you if someone takes the whole Quark.

Even on a protected drive, a thief can count the files and folders, see how folders nest, and read each file's size and
modification time. They cannot read a name or any content. Someone who can write to the drive can delete files, put back
an older copy of one, or swap two of them. They cannot make a changed file open.

## The boundary

Encryption happens in the backend, in `pkg/vfs`, below the `VFS` interface. Everything above `VFS.Open` and `VFS.Write`
works as it does now. LUKS and fscrypt were not chosen: both need root, LUKS needs the drive reformatted, and fscrypt
does not work on the exFAT drives people plug in.

### Covered

| Data | Where it is today | Issue |
| --- | --- | --- |
| User files and folder names on every managed drive | `<data dir>/files` | #2626 |
| Hidden stores among them: `.quark-originals`, `.quark-versions`, `.quark-avatars`, `.quark-emoji`, `.quark-client-thumbnails`, photo presets and signatures, the Google Drive checkpoint | `<data dir>/files` | #2626 |
| The trash and its `.meta.json` sidecars | `<data dir>/trash` | #2626 |
| Writes in flight (`.vfs-write-*`) | beside their destination | #2626 |
| Upload and transcode staging | `<data dir>/tmp/<instance id>`, `files/.quark-uploads` | #2627 |
| Thumbnail, comic page and lyrics caches | `<state dir>/cache` | #2627 |
| Older copies that reads fall back to: avatars, client thumbnails | `<data dir>/avatars`, `<data dir>/cache/thumbnails` | #2627 |
| The database dump staged for a backup | `<data dir>/quark-db-dump*` | #2627 |
| Google Drive refresh tokens | `<data dir>/gdrive-tokens` | #2627 |
| What a restore or a RAW fallback unpacks in `$TMPDIR`: `quark-restic-restore-*`, `quark-restic-db-*`, `quark-db-restore-*`, `quark-pg-restore-*`, `quark-raw-*` | `$TMPDIR` | #2627 |

`<data dir>` is each drive's own: `<mount point>/quark/data` on a USB drive. What belongs to no drive, such as the
caches, the dump and the tokens, uses the same [content format](#content) under built-in storage's volume key. The last
row is fixed by streaming (`restic dump`, `pg_restore` from standard input, `exiftool` to standard output). Where a
tool insists on a file, the scratch file is encrypted and the tool reads it through the [plaintext
view](#backups-read-a-plaintext-view).

### Not covered

| Data | Why |
| --- | --- |
| **PostgreSQL** | It holds file names (`file_index`), text extracted from documents (`file_content`), and small images (`photo_key_frames`, `book_edits`). Search has to read them, and the database's disk is the operator's to encrypt. On the appliance it is on the same disk as the device key, so encrypting it with that key would protect nothing. It is never on a USB drive |
| What an older Quark archived: `quark.db`, `*.imported` | The same content as the database, on the same disk |
| `files/backups/restic` and `files/backups/quark-backup.json` | restic already encrypts the repository, and a replacement Quark has to find both without a key |
| `<data dir>/chat-attachments` | Already end-to-end ciphertext |
| Keys and certificates: `restic.key`, `secrets/`, `server-identity.pem`, `certs/`, the tailnet state | The Quark needs them to start. They stay `0600` |
| Map packs, `lensfun/`, `dictionaries/` | Public downloads |
| The rest of a USB volume, outside `quark/data` | Not Quark's. A camera card is read and never written |
| `quark bundle export` | An export someone asked for. It decrypts through the VFS, holds no key, and the new install encrypts under its own |
| Logs, which can name a path | On the system disk, like the database |

Swap on the appliance is zram, so it is never written to a disk. #2626 sets `LimitCORE=0` on the service, so a crash
does not write the keys to disk either.

## Keys

```mermaid
flowchart TD
    deviceKey["Device key<br/>32 random bytes, on the Quark"] -->|"device slot"| volumeKey["Volume key<br/>32 random bytes, one per drive"]
    backupKey["Household Backup Key<br/>16 words"] -->|"backup slot"| volumeKey
    volumeKey -->|"HKDF + the file's salt"| fileKey["File key"] --> content["File content"]
    volumeKey -->|"HKDF"| nameKeys["Two name keys"] --> names["File and folder names"]
```

There are no account keys here, and no key per account, home folder or private photo collection.

### The device key

32 random bytes in `device.key` in the key directory, `0600`, written once with `WriteFileAtomicExclusivePerm`. It wraps
volume keys and encrypts nothing else. It is in no snapshot, no database dump and no bundle.

At start the Quark reads the key and opens every attached volume with nobody signed in, so a power cut needs no one at
home. The keys are held in memory only.

**A missing key is never quietly replaced.** If `device.key` is gone and any known volume has a header, the Quark makes
no key. It starts with those drives [locked](#a-locked-drive). Chat, the vault and settings still work.

### The key directory

`device.key` and the existing `backup-recovery.key` both open every volume, so neither may be on the disk they protect.
`QUARK_KEY_DIR` names the directory that holds them. Unset, it is the data directory. The two NixOS modules set it to
`/var/lib/quark/keys` when `dataDir` is moved to another disk. A `backup-recovery.key` left in the old place is copied,
flushed and read back before the old file is deleted.

Several instances sharing one data directory share one key directory.

### The volume header

Each volume has `volume.json` in its data directory, beside `files/`:

```json
{
  "format": 1,
  "volumeId": "<16 random bytes, base64>",
  "slots": [
    { "kind": "device", "nonce": "<24 bytes>", "wrapped": "<48 bytes>" },
    { "kind": "backup", "nonce": "<24 bytes>", "wrapped": "<48 bytes>" }
  ]
}
```

- **Wrapping.** Each slot holds the volume key sealed with XChaCha20-Poly1305. The wrapping key is HKDF-SHA256 over the
  device key or the Backup Key's 16 bytes, with the volume id as salt and `quark-volume-wrap-v1` as info. The associated
  data is that label, the volume id and the slot kind, so a slot cannot be moved to another volume or relabeled. Both
  inputs are random and at least 128 bits, so neither needs Argon2id.
- **Losing the header loses the drive,** so there is a second copy in the `settings` row `volumeHeader:<volume id>`. The
  copy is only wrapped keys. A damaged `volume.json` is rewritten from it.
- **Creating one.** Write the device key, then the header, then the database copy. Read the header back from the disk
  and open every slot. Only then may a file be encrypted.
- **Replacing the device key or the Backup Key** rewrites one slot per volume, and no file. The old key file is kept
  until every known volume has the new slot. A drive that is unplugged gets it the next time it is attached.
- **An unknown `format`** leaves the drive locked with a message to update. Nothing on it is changed.

### The backup slot

The approved rules put a device key over the volume keys and say nothing of a second way in. This specification adds
one, because without it encryption would lose files that are safe today. If the Quark's system disk dies now, its USB
drives still open on a replacement. Encrypted under the device key alone, they never would again.

The slot uses the [Backup Key](backup.md#restoring-onto-a-replacement-quark) the household already has for its backup
drives, so there are no new words to keep. It makes nothing weaker on the Quark, where both keys are in one directory.
It does mean that someone with a data drive and the 16 words can read it, which is already true of a backup drive.

For the slot to help, someone has to have the words. **A volume on a different disk from the key directory is not
encrypted until an admin has been shown the Backup Key** (`POST /storage/backup-key`). Until then the drive stays as it
is and the Storage page asks for it. A volume on the same disk does not wait, since the key and the files would be lost
together anyway.

## Storage format

Encrypted files live in a tree of their own, and a file's location is what says how to read it. Nothing guesses from a
file's first bytes, which an uploader controls.

```text
<data dir>/
  volume.json
  sealed/
    files/       encrypted user files
    trash/       encrypted trash
    tmp/         encrypted staging, one folder per instance
    moves/       records of folder moves under way
  files/         plaintext not converted yet, and backups/
```

### Content

| Part | Bytes |
| --- | --- |
| Magic, `QRKFILE1` | 8 |
| File salt, random | 32 |
| Chunks: nonce (24, random), ciphertext (up to 65,536), tag (16) | 40 more than the plaintext, each |

- **File key:** HKDF-SHA256 over the volume key, with the file salt and the info `quark-file-content-v1`.
- **Chunks** are sealed with XChaCha20-Poly1305. The associated data is the chunk's index as a big-endian `uint64` and
  one byte that is 1 on the last chunk, so chunks cannot be reordered, and a truncated file does not pass for a whole
  one. Every chunk but the last is full. An empty file is one empty chunk.
- **Any offset opens on its own,** so `vfs.File` still seeks and reads at an offset, with one chunk in memory.
- **Size:** for `n` bytes on disk, the plaintext is `n - 40 - 40 * ceil((n - 40) / 65576)`. `Stat` needs no read.
- **A chunk that does not open is an error** to the reader. Its bytes are never returned, and a response that has begun
  is cut off, not finished short.
- **Why XChaCha20-Poly1305.** The Raspberry Pi 4 has no AES instructions. With them turned off on an Apple laptop, Go
  sealed 64 KiB chunks at 20 MB/s with AES-256-GCM and 155 MB/s with XChaCha20-Poly1305. #2626 measures it on the Pi.
  Random 24-byte nonces also make it safe to seal a chunk again, which appending does. `golang.org/x/crypto` is already
  a dependency.

The content is not bound to its path, so a rename or a hard link rewrites nothing.

### Names

A name is encrypted under its folder's id, so equal names in two folders look different:

- Each folder holds a `.d` file with 16 random bytes, its id. The root's id is the volume id. A folder is built under a
  temporary name with its `.d` inside, flushed, and renamed into place, so no folder is ever without one.
- `tag` is the first 24 bytes of HMAC-SHA256 over the folder id and the name. The stored name is `tag` and the name
  encrypted with XChaCha20 using `tag` as the nonce, in lowercase unpadded base32hex. Reading recomputes `tag` and
  refuses a mismatch. The two keys are HKDF-SHA256 over the volume key, salted with the volume id, with the infos
  `quark-file-name-mac-v1` and `quark-file-name-enc-v1`.
- Base32 and not base64, because exFAT ignores case.
- Names up to 135 bytes fit the 255-character limit. A longer one is stored as `.n-<SHA-256 of the stored name>`, with
  the full stored name in a `.name` file beside it, written first.
- Stored names never begin with a dot, so `.d`, `.n-*` and `.vfs-write-*` cannot collide with one.

Losing a `.d` file loses the names in that folder and none of the content.

### Writing

A write keeps the four steps in [Durability](durability.md#files): stream into a temporary file, flush it, rename or
link it into place, flush the folder. The temporary file holds ciphertext from its first byte. Renames, exclusive
creates and trashing stay single atomic operations, because a stored name is worked out before the rename.

Two things grow a file in place: a resumable upload's staged file and `vfs.Appender`. Each seals the last chunk again
with a new nonce. A power cut can tear that chunk, so these two, and nothing else, may read up to the last chunk that
opens:

- **An upload** moves its offset back to that point and answers with the `OffsetMismatchError` clients already handle.
  When it finishes, the staged file is renamed into place without being encrypted twice, as it is on the same volume.
- **The Google Drive checkpoint** loses its last lines, and the import checks those files again.

## Backups read a plaintext view

restic is a separate program that reads host paths, so left alone it would archive ciphertext. That would make a backup
useless without the volume key, end "restic and 16 words open it on any computer", and copy the whole library again
after conversion, over the household's uplink for an off-site copy.

So restic runs inside a **plaintext view**: a read-only FUSE file system mounted over the drive's `files` path, in a
user and mount namespace that holds only that restic process.

- **Nobody else sees it.** On the host, the same path still shows what is on the disk.
- **The keys stay in the server.** A helper opens `/dev/fuse` inside the namespace, mounts it, passes the descriptor back
  over a socket pair, and executes restic. The server answers the reads.
- **Paths, sizes and modification times are the plaintext ones.** restic finds its earlier snapshots and stores
  nothing twice, and a run from before conversion restores the same way as one from after. The exclusions in
  [What a snapshot holds](backup.md#what-a-snapshot-holds) are unchanged.
- **The staged database dump** gets the same view once #2627 encrypts it.
- **During conversion** the view shows both trees as one.
- **`dcraw` and `exiftool`,** the other programs given a host path, run in it too. `vfs.HostPath` is then valid only
  inside a view, and #2626 changes its callers.

It needs no root. In a Linux container with every capability dropped and no-new-privileges set, `bindfs` stood in for
the server: restic read plaintext, the path outside still showed ciphertext, and a 19 MiB file backed up before and
after conversion added 2 KiB to the repository. Passing the descriptor back to the server is not tested yet. A Go FUSE
library would be a new dependency, which #2626 has to propose for approval.

**No view, no encryption.** At start the Quark tries to mount an empty view. Where that fails it converts nothing and
the Storage page says files are not encrypted on this machine, because an encrypted drive that cannot be backed up is
worse than a plaintext one. A drive that is already encrypted still opens, and its backup fails with that reason.

| Host | View |
| --- | --- |
| Appliance | Expected to work. The service has no namespace or device restrictions |
| Beside other services on NixOS (`services.quark`) | `RestrictNamespaces` and `PrivateDevices` block it. #2626 relaxes them to user and mount namespaces and `/dev/fuse` |
| Container | A default Docker container refuses it, with or without `--device /dev/fuse`. The operator has to pass the device and allow user namespaces, or encrypt the volume underneath |
| macOS, for development | No. Tests use the fake restic runner |

## Converting existing files

Conversion is a background job, one per volume, on a drive that is in use the whole time.

### When it starts

All of these have to hold:

1. The view works on this host.
2. The release can already be rolled back from. One release ships reading and writing encrypted volumes with conversion
   turned off, and the next turns it on, so the release before can read what this one wrote. On the appliance the update
   must also be marked healthy ([Blessing](nixos-ota.md#atomic-staging-health-check-and-rollback)), since a device that
   skipped a release could otherwise fall back to one that sees an empty library.
3. The header has been written and read back, and an admin has seen the Backup Key if the volume
   [needs it](#the-backup-slot).
4. The drive is writable. One mounted read-only for a restore is left alone.

A new, empty drive goes through the same checks and has nothing to convert.

### One file

1. Take the path's lock. Writes, moves and deletes take it too. It is a PostgreSQL advisory lock, so instances sharing a
   drive exclude each other.
2. Check that the file fits in the free space with 1 GiB to spare. If not, skip it, report it, and try again later.
3. Stream the plaintext into an encrypted temporary file under `sealed/`, hashing it on the way. Copy its modification
   time and permissions. Flush.
4. Read the temporary file back, decrypt it, and compare the hash. Check that the source still has the size and
   modification time it had at the start.
5. Link it into `sealed/files` under its stored name, refusing a taken one. Flush the folder.
6. Delete the plaintext. Flush its folder.

**The plaintext is deleted only after its encrypted copy is durable and has been read back.** A power cut at any step
leaves the plaintext, the encrypted copy, or both, and never neither. Hard links to one file, met in one run of the
job, become hard links to one encrypted file. After a restart they can become separate copies, which costs space only.
The trash goes the same way, and plaintext staging and caches are deleted, not converted.

The job reads one file at a time and rests as long as it worked, as `files.HashFiles` does. There is no progress record
to get out of step: what is left in `files/` is what is left to do, so a restart walks it again.

### Using a drive meanwhile

- **Reading** looks in `sealed/files`, then in `files`. A listing is both, and the encrypted entry wins.
- **Writing** always goes to `sealed/files`, then deletes any plaintext at that path.
- **Deleting** removes the plaintext first, so a crash cannot bring back an older version.
- **Moving a folder** can take two renames, one per tree. An encrypted record of the move is flushed to
  `sealed/moves` before the first and removed after the second, and one found at start is finished before any file is
  served. Trashing and restoring a folder are moves.

### When both copies exist

If the contents match, the job stopped before step 6, and the plaintext is deleted. If they differ, the encrypted file
stays where it is and the plaintext is converted beside it under the next free name, `name (2)`. Nothing is overwritten.

That also covers a drive someone filled on a laptop: anything found in `files/` when a drive is attached is converted by
the same job. Under `backups/`, only `restic/` and `quark-backup.json` stay as they are, so the plaintext folder backups
from [before restic](backup.md#older-snapshots) are converted too.

A symbolic link or a special file is left alone and reported.

### When it is done

A volume is **encrypted** when `files/` holds nothing but the two exempt backup paths. Until then it is **encrypting**,
and the Storage page shows what is left and names anything skipped. It never says encrypted early.

**Deleting a file does not wipe it.** The old blocks stay until the disk reuses them, and flash storage can keep them
longer. A converted drive may give up old plaintext to someone with recovery tools. A drive that was encrypted from its
first file never held any. The Storage page says so once conversion ends, and suggests starting on a new drive to anyone
who needs that certainty.

## Recovery and data loss

| What happened | What opens the files |
| --- | --- |
| Restart or power cut | The Quark, by itself |
| A forgotten password | Nothing is needed. No account key is involved |
| `device.key` lost or damaged | The Backup Key, once. The Quark makes a new device key and rewrites its slot |
| A data drive moved to a replacement Quark | The Backup Key, once |
| `volume.json` damaged | The copy in the database, by itself. On another Quark, the copy in a backup's database dump and the Backup Key |
| The Quark and its data drives lost, with a backup drive left | The Backup Key and [a restore](backup.md#restoring-onto-a-replacement-quark). New drives get new volume keys |
| A damaged block | Every other 64 KiB chunk of that file, and every other file. The file itself comes from a backup |

**It is data loss** when both the device key and the Backup Key are gone and no backup opens, or when both copies of a
header are gone and no backup opens. Nobody can undo either one, Autobutler included.

### A locked drive

A drive whose header opens with no key this Quark has is **locked**. It is listed, and nothing on it is read, written,
converted, indexed or backed up. The Quark never writes a new header over one it cannot open, and never treats the drive
as empty: rows about its files, such as favorites, albums and access grants, stay as they do for an unplugged drive.

An admin unlocks it by typing the drive's Backup Key. The Quark opens the backup slot and rewrites both slots under its
own keys, so the drive then opens by itself. The words are used for that request and never stored.

**Stay locked after restart** is a later mode and not part of this work. It would lock every drive at start until an
allowed account unlocks the device key.

## What must hold

#2626, #2627 and #2628 each prove the rows they own. "Plaintext scan" means: write files, folders and metadata with a
known marker in the content and the names, use them, then search every byte Quark wrote for the marker.

| # | Invariant | Proved by | Issue |
| --- | --- | --- | --- |
| 1 | After a write, no file under a volume contains its content or its name in plaintext | Plaintext scan of the volume | #2626 |
| 2 | An encrypted namespace behaves as a plaintext one | `pkg/vfs/conformance_test.go` run against it, with 0, 1, 65,535, 65,536 and 65,537 byte files, and 135, 136 and 255 byte names | #2626 |
| 3 | The formats do not drift | Fixed test vectors for a header slot, a content file and a name | #2626 |
| 4 | A flipped bit, a truncated file, swapped chunks and a slot from another volume are all errors, and no unauthenticated byte is returned | Unit tests, one per case | #2626 |
| 5 | A file is never held in memory whole | A 4 GiB write and read within a fixed heap | #2626 |
| 6 | The device key is in no snapshot, dump, bundle or log | Search each for the key | #2626 |
| 7 | A missing device key or an unknown header never leads to a new key, a new header or a write | Start with each, and compare the drive before and after | #2626 |
| 8 | Backups hold plaintext inside restic, the view is invisible outside its namespace, and converting a library adds almost nothing to the repository | A real restic run on Linux, before and after | #2626 |
| 9 | Where the view does not work, nothing is converted | Start with the check failing | #2626 |
| 10 | After an upload, a transcode, a thumbnail, a trash and restore, a backup and a file restore, no plaintext is left in the data, state or temporary directories | Plaintext scan of all three, exempting only what [Not covered](#not-covered) lists | #2627 |
| 11 | A power cut during a write leaves the old file or the new one, whole | `make test/chaos/powercut`, extended | #2628 |
| 12 | A power cut at each of the six conversion steps, and between the two renames of a folder move, loses no file and duplicates none | The same, one cut per step, then a restart to the end | #2628 |
| 13 | Plaintext is deleted only after its encrypted copy was read back | Damage the copy between steps 3 and 4: the plaintext stays | #2628 |
| 14 | After a restart every volume opens with nobody signed in | Restart test | #2628 |
| 15 | Every row of [Recovery and data loss](#recovery-and-data-loss) ends as it says | One test per row | #2628 |
| 16 | A finished conversion leaves only the exempt paths in `files/` | Plaintext scan of the volume, deleted blocks not included | #2628 |
