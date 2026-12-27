# Household handover

**Status: Proposed** (#4449). This needs sign-off from Brandon and James. Nothing here is built. The first slice is
#5223, #5224 and #5225, and #5226 is a gap found along the way.

## The problem

One person sets a Quark up. If that person is ill, away or has died, the family still needs its photos, its files
and perhaps the passwords in that person's vault. This page says how a Quark prepares a family for that while the
person who set it up can still help.

Three rules hold throughout:

- Nothing is held in escrow by Autobutler or anyone else, and no secret leaves the house.
- A household that never uses any of this has exactly the vault protection it has today.
- The steps work for someone who has never opened Settings.

## The answer in short

1. **A second adult** is a second admin. The app asks for one once there is someone to pick.
2. **A household sheet** is one printed page that anyone in the family can follow. It holds no secret, so losing it
   costs nothing.
3. **A sealed envelope** holds the admin's handwritten recovery phrase, if the admin wants their vault to be opened
   one day. A waiting period in the app is a possible later slice, with limits described below.

## What exists today

- **Files are not encrypted per account.** Only the vault and chat are. Any admin can already open every home folder
  through **All files**, and photos marked private are private only in their owner's own view
  ([Archive and private collection](../architecture/photo-visibility.md)). A second admin needs nothing more to reach
  the first one's files.
- **Every admin is equal.** One admin can demote, turn off or delete another (JN-USR-004, JN-USR-011, JN-USR-013).
  The Quark only insists that one active admin remains (JN-USR-005).
- **The vault opens two ways:** with the account's password, or with its recovery phrase if the vault key was wrapped
  under the phrase (JN-VT-020). Nobody else holds a key.
- **A recovery phrase takes over the account.** With the username it sets a new password, turns two-factor sign-in
  off, signs every other session out (JN-AUTH-024), and brings the chat history and vault along if they have a phrase
  wrap.
- **Deleting an account deletes its vault** and its chat keys. Its files stay and pass to an admin. Turning an
  account off keeps everything, but its phrase does not work until it is turned back on (JN-AUTH-014).

The weak spots in #3530 and #2784 are closed. What is left of them matters here: a vault set up without the phrase
still has no phrase wrap until its owner adds one, and nothing says so at the moment someone seals an envelope.

## 1. A second trusted adult

**Decision: ask, but not during setup, and add no new kind of account.**

At setup there is only one account, so there is nobody to name. The reminder comes later, in the bell, when the
Quark has exactly one active admin and another active account at least 7 days old. It says "Name a second adult" and
opens Settings > People. It can be turned off, and it goes away by itself once there are two admins. A person living
alone never sees it.

**From day one** the second adult can do everything an admin does: open every file, add people, add a drive, run a
backup, update the Quark. They cannot open anyone else's vault, or read private chats they are not in.

**Only after the admin is gone** does the sealed envelope come into it. No power switches on by itself, because the
Quark cannot tell a death from a long holiday.

**Make admin** has to say what it gives before it takes effect: this person can see all your files, including photos
marked private, can remove your account, and can reset the Quark. An admin who does not want that can skip the second
adult and rely on the envelope.

Considered and not chosen: a "deputy" role that wakes up when the admin goes quiet. It needs a second permission
model, and it would fail on the day it is needed if the wake-up rule is wrong. Two admins is something the Quark
already does, and the second adult can practice before it matters.

## 2. The printable household sheet

**Decision: one page, made on the admin's own device from Settings > People, with nothing on it that signs anyone
in.** The Quark stores no copy. Fields the admin types go on the paper and are not saved.

What it prints:

| Item | Where it comes from |
| --- | --- |
| "This is our Quark. It is a small computer in our house that keeps our photos and files." | fixed text |
| Its name, home address and Quark ID, with a QR code of the address | the link in JN-ST-045, which signs nobody in |
| Who can look after it | the admins' usernames |
| Where it sits, and where the backup drives are kept | typed, or left as a line to fill in |
| Where the sealed recovery phrase is kept, and whose it is | typed, or left as a line to fill in |
| Whose name the internet contract, the internet box login and any custom domain are in | typed, or left as a line to fill in; never a password |
| The away-from-home connection service, if it was changed from the default | typed, or left as a line to fill in; its name or web address, never a key |
| The date it was printed | the device |

The steps it prints:

1. Leave the Quark plugged in, and connected to the internet box. Do not reset it or erase its drives.
2. Your own account keeps working. Your photos and files are safe while the Quark is.
3. On the home Wi-Fi, scan the code or type the address, and sign in with your own username and password.
4. If you are named above, you can look after the Quark under Settings.
5. If nobody named above can sign in, open the sealed envelope. On the sign-in page tap **Forgot password**, then
   type the username and the words from the envelope, and choose a new password.
6. Do not delete the account of the person who is gone. That erases their saved passwords for good.

**Never printed**, and the dialog has no field for them:

- a password, or the recovery phrase
- anything from a vault
- a two-factor secret or code
- a one-time sign-in code, which is what **Connect a phone** shows
- the remote access address, the household's remote access token, or a key for the connection service
- the key to the backup drives

The recovery phrase goes on separate paper, written by hand, in a sealed envelope kept with the will or in a safe.
The sheet says where that is. Keep them apart: together they are everything needed to take over the account.

Someone who no longer has their phrase needs a new one before they can seal it. Today the app offers one only to
accounts with a short phrase, so #5225 opens it to everyone.

## 3. The admin's own files and vault

**Files:** a second admin can already open them. There is nothing to add.

**Vault, now: the sealed envelope.** It needs no new cryptography and no new trust in the Quark. Someone who uses it
cannot do so quietly: the admin's password stops working and their devices are signed out. It has no waiting period,
so whoever opens the envelope is in at once, and the seal is the protection. The admin should open their vault and
see that it does not ask for the recovery phrase before sealing the envelope.

**Vault, later: opening after a waiting period.** This is possible and is not in the first slice. The shape would be:

1. The admin picks one person and confirms that person's safety number face to face, as chat does already
   ([Identity verification](../chat-security.md#identity-verification-2748)). Without that check the Quark could swap
   in a key of its own.
2. The admin's app seals a copy of the vault key to that person's public key. The Quark stores the sealed copy, and
   cannot open it.
3. The person asks to open the vault. The admin is told on every device, and can refuse with one tap.
4. After 14 days with no refusal, the Quark hands over the sealed copy, and the person's app opens the vault to read.

**What stops it becoming a way around the vault:**

- It is off unless the vault's owner turns it on from an unlocked vault. No admin can turn it on for someone else,
  and with it off no sealed copy exists.
- Only the named person's key opens the copy. A stolen Quark or backup drive does not.

**What does not stop it.** The wait is a rule the Quark follows, and no cryptography enforces it. If the named person
can read the Quark's database, or set its clock, they can skip the wait. A second admin with SSH access can do both.
The vault then also rests on the named person's password as well as the owner's. Taking the choice back deletes the
stored copy, but a copy already taken still opens the vault until the vault gets a new key. The screen that turns
this on has to say plainly: choose someone you would trust with it today.

Before it is built it needs notices that reach a phone when the app is closed (#1150), a way to give a vault a new
key, and a security review. Until notices work, an admin on holiday could miss the request.

Considered and not chosen:

- **Opening by itself after months of silence.** A hospital stay looks the same as a death, and a phone still backing
  up looks the same as a person.
- **Splitting the key among several people.** Pieces get lost, and the family has to understand the scheme at the
  worst time.
- **Letting any admin open any vault.** It breaks the promise the vault makes to every account.

## 4. The Quark itself

**With a second admin, nothing stops.** They can add a drive, back up, restore, update, add people and restart the
Quark, with no help from the first admin's account.

**With no admin who can sign in,** the rest of the family keeps their own files, photos, vaults and chats, and
backups already on a schedule keep running. Nobody can mount a new drive, start or restore a backup, update the
Quark, or approve an account. The envelope is the way back. With neither a second admin nor an envelope there is no
way in through the app. The files on the Quark's own drives are not encrypted by Quark, so someone technical can
still copy them off. The vault and chats of the person who is gone stay closed.

**A replacement Quark** splits into two cases:

- **The old one still works.** `quark bundle` moves everything, vaults included
  ([Moving a whole Quark](../architecture/bundle.md)). It is a command-line job for a technical person, and it does
  not bring the backup drives' key along.
- **The old one is dead, stolen or burned.** Nobody can open its backup drives today, admin or not. The key that
  encrypts them lives only on the Quark that made them. This is wider than handover, and #5226 decides it. Until it
  does, the sheet must not promise that a backup drive can replace the Quark.

## 5. Remote access

**Nothing breaks when the admin's devices go away.** The pairing belongs to the household, and the Quark holds it.

- Phones already paired keep working away from home.
- Anyone with an account can pair a new phone while remote access is on, by signing in at home. No admin is needed.
- Turning remote access off or on, or fixing it when it says **Couldn't connect**, takes an admin.

Three things outside the Quark often are in one person's name, and the sheet leaves room to write them down: the
internet contract, the login for the internet box, and, for a household that set up a custom domain (JN-ST-047), the
account that pays for the domain. If the domain lapses, that address stops working and the app's own connection does
not.

A household can also move its Quark to another connection service (JN-ST-058). The sheet has an optional line for that
service's name or web address, so the family knows who to ask when away-from-home access stops. It is not a secret, and
the key that joins the service never goes on the sheet.

## Deliberately not covered

- **Proving a death.** No legal documents, no support process, no Autobutler staff who can let someone in.
- **Getting in with neither a second admin nor a phrase.** A button on the device that makes someone an admin would
  hand every file to whoever can touch the Quark, a visitor or a burglar included.
- **The person's chats as a thing of their own.** They hold other people's words too. The envelope opens them,
  because it opens the whole account. The waiting-period design covers the vault only.
- **Accounts outside the Quark,** such as email and banking, beyond what the person saved in their vault.
- **Members' vaults.** The envelope works for any account, but nothing prompts a member to make one.
- **Protection from the second adult.** Choosing them is a matter of trust, and the app says so before it happens.

## Build tickets

| Ticket | What | Touches encryption |
| --- | --- | --- |
| #5223 | Remind the only admin to name a second adult, and say what **Make admin** gives | No |
| #5224 | Print the household sheet | No |
| #5225 | Make a new recovery phrase at any time | No new scheme; it uses the existing re-wrap |
| #5226 | Design: open a backup drive on a replacement Quark | To be decided there |

The waiting-period vault has no ticket. It gets one if Brandon and James want it after the first slice ships.

## Questions for Brandon and James

1. Is a full second admin acceptable, given that they can see every file? The alternative is the envelope alone.
2. Is the envelope enough for the vault for now, with the waiting period left for later?
3. Is 7 days the right wait before the reminder?
