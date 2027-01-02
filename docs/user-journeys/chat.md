<!-- cspell:ignore gstatic shortcode shortcodes tada thumbsup -->
# Chat Journeys

Covers chat (#2414): opening a channel, sending and receiving
end-to-end encrypted messages, staying unlocked across reloads, new tabs, and
restarts while signed in (#6119), waiting
for a channel key, and creating, sharing, renaming, leaving and deleting
channels (#2422), reacting to messages (#2426), a message's menu (#2631),
searching a channel on the device (#2429), mentioning a member (#2623) or everyone (#4293), polls (#3894),
attaching a file and saving it (#2425), resizing or hiding the channel and member panes (#4294), anonymous
channels (#2949), side conversations branched from one message (#3561), slow mode (#4434), hiding a channel's earlier messages from new members (#4426), seeing who is online (#4636), link previews (#4637), formatting a message with Markdown (#4408), deleting messages automatically after a chosen number of days (#4361), putting emoji in messages (#4409), saving messages to a private list (#3562), pinning standing facts in a channel (#3493), attaching standing links to the household's own files and photo albums in a channel (#3565), sending stickers from a pack bundled with the app (#4410), adding custom emoji (#5366), getting alerts for new messages on a phone while the app is open (#2427), scheduling a message on the device to deliver later (#5499), asking to be brought back to a message with a private on-device reminder (#5500), organizing channels into collapsible household areas (#3560), running household chat admin remedies for channel health, bounded activity, and member handovers without weakening end-to-end encryption (#3555), receiving labeled local system notices in chat from the Quark itself (#3566), and talking in the voice room of a channel or direct message (#5842).

---

### JN-CHAT-001: Open general

**Preconditions:** Signed in (JN-AUTH-002).

**Steps:**

1. Open the drawer from the brand button.
2. Tap **Chat**.

**Expected result:**

- On a wide window the app goes to `/chat`, which lands on `general` and the address bar settles on
  `/chat/<general's id>`. The header reads `# general`, and the channels, messages and members sit side by side,
  `general` first in the channel list.
- On a narrow window (#4232) `/chat` stays put and shows the channel list full screen: each channel with its `#`,
  its name in bold and an unread count when it has unread messages. A channel with messages shows its newest one
  under the name, on one line, and when it was posted at the end of the row (#4675), on a wide window too. The
  device decrypts that line itself; until it holds the channel's key, or while chat is locked, the row shows only
  the time. Tapping `general` opens it full screen at
  `/chat/<general's id>`, with a back button, `# general` and its member count, the voice room's button, and
  a **More** menu (#5985). The menu holds search, pinned messages, side conversations, **Members**, which opens as a
  sheet, and the channel's settings. The back button or system back returns to the list at `/chat`.
- On a phone, **New channel** and **Message someone** are not in the bar: the `+` button over the channel list
  opens a sheet with both.

**Notes:**

- A link to a channel the account can't open, or one that no longer exists, lands on `general` rather than an error page.
- Reloading `/chat/<id>` reopens that channel.

---

### JN-CHAT-002: Send a message

**Preconditions:** JN-CHAT-001. The account can write in the channel.

**Steps:**

1. Type a message in the composer at the bottom.
2. Press Enter (desktop) or tap the send button.

**Expected result:**

- The message appears at the bottom straight away, before the Quark has answered.
- It stays in place once the Quark stores it.
- When sending fails, a row above the composer says the message wasn't sent, with **Retry** and **Discard**. Retry sends it again; Discard drops it.

**Notes:**

- A channel where the account can read but not send shows "You can read this channel but not send messages in it" in place of the composer.
- A channel the account only manages, holding `manage_members` or `manage_channel` without `read_messages`, shows "You are not a member of this conversation" in place of the messages and the composer. Its members are still listed.
- The author of a message, or a member with `delete_messages`, can delete it from the message's menu after confirming (JN-CHAT-017).
- The Quark stores ciphertext only; the text is encrypted on the device.

---

### JN-CHAT-003: Receive a message live

**Preconditions:** Two accounts in the same channel, each with it open (JN-CHAT-001), on two devices or browsers.

**Steps:**

1. On the first, send a message (JN-CHAT-002).
2. Watch the second.

**Expected result:**

- The message appears on the second within a moment, without a refresh, under the sender's name and picture.

**Notes:**

- If the second device was offline, the messages it missed arrive when it reconnects.
- Membership and key changes show as system lines, such as "ada gave bob Moderator". One whose signature can't be checked is marked unverified.

---

### JN-CHAT-004: Stay unlocked across tabs and restarts, and re-authenticate once if session keys are missing

**Preconditions:** Signed in on the web or native app with chat open (JN-CHAT-001).

**Steps:**

1. Reload the browser tab, open `/chat` in a second browser tab, or restart the browser or app while still signed in.
2. Now simulate a session without locally cached keys (for example by signing in on a phone with a QR connect code
   from JN-AUTH-009, or clearing browser storage while a session cookie remains) and open `/chat`.
3. On **Confirm your Quark password** (`session_reauth_prompt`), enter a wrong password and tap **Continue**, then
   enter your account password and tap **Continue**.

**Expected result:**

- In step 1, `/chat` opens immediately on the channel and its decrypted messages without asking for your password
  again.
- In step 3, a wrong password shows an error and leaves chat locked; the right password unlocks and caches both Chat
  and Vault for the rest of the session.

**Notes:**

- On mobile and desktop apps the unwrapped chat identity and vault key live in the platform secure keystore while
  signed in; on the web they live encrypted in `IndexedDB` under a non-extractable Web Cryptography `AES-GCM` wrapping
  key (#6119). Signing out or session expiration deletes them immediately.
- The password never leaves the device or browser for this; it only derives the local keys that unwrap what the client
  fetches from the Quark.

---

### JN-CHAT-005: Wait for a channel key

**Preconditions:** An owner has just added the account to a private channel, and no other member has been online since.

**Steps:**

1. Open the channel from the channel list.

**Expected result:**

- Messages from before the account had the key read "Waiting for the key to read this message".
- The composer is replaced by "Waiting for a member to share the key to this channel."
- Once any member who has the key opens the app, the messages open and the composer returns, without a reload.

**Notes:**

- An admin who can read the channel sees a key button on that notice, named **Regenerate channel keys**. Confirming makes a new key and shares it with every member who has set up chat, so the channel opens without the member who created the current key. Messages already sent stay unreadable until that member opens Quark.

---

### JN-CHAT-007: Create a private channel shared with a group

**Preconditions:** Signed in, chat unlocked (JN-CHAT-001). A group, say `Family`, exists (JN-USR-016).

**Steps:**

1. On the chat page, tap **New channel** in the top bar.
2. Enter a name, say `family`, and a topic, then tap **Create**.
3. Tap the channel's settings (the gear beside its name), then **Members**.
4. Search for `Family`, leave **Member** chosen, and tap **Add**.

**Expected result:**

- Step 2 closes the dialog and goes to `/chat/<id>` for `# family`, with a lock and **Owner** in the channel list. The first line reads "<you> set up encryption for this channel".
- Step 4 lists `Family` as **Member** beside you as **Owner**, and the timeline reads "<you> gave Family Member".
- Members of `Family` see the channel in their list; one who opens it before they have the key sees JN-CHAT-005.

**Notes:**

- A name another channel already has, ignoring case, keeps the dialog open with "A channel with that name already exists. Pick another name."
- What a member may do is a set of permissions, picked with a preset: **Viewer** reads, **Read and react** also reacts and answers polls, **Member** also sends and reacts, **Moderator** also deletes other people's messages and manages members, and **Owner** also renames and deletes the channel. **Custom** opens a checkbox per permission; any set that matches no preset shows as Custom.
- Checkboxes and presets with permissions you don't hold are disabled, with "You can't grant a permission you don't have".

---

### JN-CHAT-008: Add a user to a channel

**Preconditions:** You hold **Manage members** on a private channel (JN-CHAT-007).

**Steps:**

1. Open the channel's settings, then **Members** (or the add button in the member list).
2. Search for an account, choose **Viewer**, and tap **Add**.

**Expected result:**

- The account is listed as **Viewer**, and the timeline reads "<you> gave <them> Viewer".
- They see the channel, can read it once their key arrives, and find the composer closed with "You can read this channel but not send messages in it".

---

### JN-CHAT-009: Remove a user and see the key rotate

**Preconditions:** You hold **Manage members** on a channel with another account in it (JN-CHAT-008).

**Steps:**

1. Open the channel's settings, then **Members**.
2. Tap the **x** on the account's row, then **Remove**.

**Expected result:**

- Before removing, the sheet says the channel's key will change and that they keep whatever they already downloaded.
- The row goes, and the timeline reads "<you> removed <them>".
- A moment later it reads "<you> made a new key for this channel": messages from now on are under a key the removed account never had.
- The removed account's channel list no longer has the channel.

**Notes:**

- You can remove or lower only someone who holds less than you do, unless you hold **Manage channel**. The channel's creator can be removed or lowered only by an admin. Rows you can't change show without controls.
- Clearing every box on a row removes it rather than saving an empty set.

---

### JN-CHAT-010: Give a user Moderator and watch them delete a message

**Preconditions:** You own a channel with two other accounts in it as **Member**, say `bob` and `carol`, and `carol` has sent a message.

**Steps:**

1. Open the channel's settings, then **Members**.
2. On `bob`'s row, choose **Moderator**.
3. As `bob`, open the channel, open the menu on `carol`'s message (JN-CHAT-017), choose **Delete**, and confirm.

**Expected result:**

- Step 2 shows `bob` as **Moderator**, and the timeline reads "<you> gave bob Moderator".
- In step 3 the message becomes "This message was deleted" for everyone in the channel.

**Notes:**

- Anyone can delete their own messages while they can read the channel. Without **Delete messages**, the menu on other people's messages has no **Delete**.

---

### JN-CHAT-011: Demote a user to Viewer and see the rotation line

**Preconditions:** A channel with `bob` as **Moderator** (JN-CHAT-010).

**Steps:**

1. Open the channel's settings, then **Members**.
2. On `bob`'s row, choose **Viewer**.
3. Then choose **Custom**, and clear **Read messages**, keeping **Manage members**. Confirm the warning.

**Expected result:**

- Step 2 needs no warning: `bob` keeps reading. The timeline reads "<you> gave bob Viewer", and `bob`'s composer closes with "You can read this channel but not send messages in it".
- Step 3 warns that the key will change first. The timeline reads "<you> changed what bob can do", then "<someone> made a new key for this channel".
- `bob` still sees the channel and its members, as a delegated manager, but its messages are replaced with "You are not a member of this conversation".

---

### JN-CHAT-012: Rename a channel and change its topic

**Preconditions:** You hold **Manage channel** on a channel, or are an admin.

**Steps:**

1. Open the channel's settings, then **Edit name and topic**.
2. Change either, then tap **Save**.

**Expected result:**

- The header and the channel list show the new name and topic, for every member, without a reload.

---

### JN-CHAT-013: Leave a channel

**Preconditions:** You were added to a channel yourself, not only through a group, and it isn't `general`.

**Steps:**

1. Open the channel's settings, then **Leave channel**.
2. Tap **Leave**.

**Expected result:**

- The app goes to `general`, and the channel is gone from your list.
- The members who stay see "<you> left the channel", then a new key.

**Notes:**

- `general` has no **Leave channel**, and neither does a channel you are in only through a group.
- The last holder of **Manage channel** can't leave while anyone else is still in it; the Quark says to give someone else **Manage channel** first.

---

### JN-CHAT-014: Delete a channel

**Preconditions:** You hold **Manage channel** on a channel other than `general`, or are an admin.

**Steps:**

1. Open the channel's settings, then **Delete channel**.
2. Type the channel's name, then tap **Delete**.

**Expected result:**

- **Delete** stays off until the name is typed exactly.
- The app goes to `general`, and the channel, its messages and its keys are gone for everyone.

**Notes:**

- `general` has no **Delete channel**, and its `everyone` row is shown in **Members** but can't be removed or changed there.

---

### JN-CHAT-015: An admin manages a channel they are not in

**Preconditions:** Signed in as an admin. Someone else owns a private channel the admin isn't in.

**Steps:**

1. Open the chat page's channel list.
2. Under **Other channels**, open the channel.

**Expected result:**

- The header, settings and members show, but no messages: the message pane and the composer read "You are not a member of this conversation".
- Settings offer **Edit name and topic**, **Members** and **Delete channel**.

---

### JN-CHAT-016: React to a message

**Preconditions:** Two accounts, `bob` and `carol`, are **Member**s of a channel, and `carol` has sent a message.
Both have the channel open.

**Steps:**

1. As `bob`, with a mouse click the add-reaction button on `carol`'s message, or on a touch screen hold the message,
   and pick 👍.
2. As `carol`, tap the 👍 chip under the message.
3. As `bob`, tap the 👍 chip again.
4. As `carol`, delete the message.

**Expected result:**

- After step 1, both see "👍 1" under the message, highlighted for `bob`.
- After step 2, both see "👍 2", highlighted for each of them.
- After step 3, both see "👍 1", highlighted only for `carol`.
- After step 4, the message reads "This message was deleted" with no reactions.

**Notes:**

- The Quark stores each reaction encrypted: it sees who reacted when, not with which emoji
  ([`docs/chat-security.md`](../chat-security.md)).
- A **Viewer**, without **Add reactions**, sees the chips but gets no add-reaction button, and tapping a chip does
  nothing.
- **Add reaction** in the message's menu (JN-CHAT-017) offers the same emoji as the add-reaction button.
- **More emoji** also offers custom emoji (JN-CHAT-062).

---

### JN-CHAT-017: Copy a message from its menu

**Preconditions:** A channel open (JN-CHAT-001) with a text message in it.

**Steps:**

1. Open the message's menu: long-press the message on a phone or tablet, right-click it on a computer, or use the
   three-dot button at its end, which the Tab key reaches.
2. Choose **Copy text**.

**Expected result:**

- The menu opens beside the message with **Copy text**, **Reply** (JN-CHAT-033), **Add reaction**, **Edit** on
  your own (JN-CHAT-032) and, on a message you may delete (JN-CHAT-010), **Delete**.
- After step 2, "Copied to clipboard" shows and the message's text is on the clipboard.

**Notes:**

- **Add reaction** opens the emoji in the same place (JN-CHAT-016). A **Viewer**, without **Add reactions**, does not
  get it.
- On a computer, dragging across messages selects their text, double-clicking a word selects it, and the copy shortcut
  copies the selection. A click elsewhere clears it, and double-clicking blank space selects nothing. Double-clicking a
  link opens it once and does not select it. On a phone
  or tablet a long press opens the menu instead, so **Copy text** is how a message is copied.
- A deleted message, a message waiting for its key, and a system line have no menu.

---

### JN-CHAT-018: Search a channel's messages on this device

**Preconditions:** The phone or desktop app, signed in, with a channel open (JN-CHAT-001) that has more messages
than it loads at first, some containing "lunch", a few of them far back.

**Steps:**

1. Tap **Search messages**, the magnifier in the channel's header, or on a phone the first item of its **More** menu.
2. Type `lunch`.
3. Tap **Save older messages** under the search field.
4. Tap one of the oldest matches.
5. Close the app, open it again, and search the channel for `lunch`.
6. Tap **Close search**.
7. Sign out and back in, open the channel, and search for `lunch`.

**Expected result:**

- After step 1, a search field opens above the messages with the line "Search runs on this device, over the
  messages saved here. The Quark never sees what you search for."
- After step 2, the messages containing "lunch", in any letter case, are listed newest first, each with who sent
  it and the day, and the line reads, say, "2 matches in the messages saved on this device." When nothing
  matches, the list reads "No saved message matches".
- During step 3 the line reads, say, "2 matches so far. Still checking older messages." The count grows as older
  messages are saved, and the button goes away once the channel's whole history is.
- After step 4, the search closes and the channel shows that message, tinted, however far back it is.
- After step 5, the same messages are found, the old ones too, without saving them again.
- After step 6, the field closes and the channel's messages are listed again.
- After step 7, only the messages loaded since signing in are found, and **Save older messages** is back.

**Notes:**

- Chat is end-to-end encrypted, so the Quark can't search it. The phone and desktop apps save the messages they
  open in one encrypted file on the device, which only opens while chat is unlocked; what you type and what it
  finds never go to the Quark ([`docs/chat-security.md`](../chat-security.md)).
- Signing out deletes the saved messages. A channel you have left is dropped from them, and so is a message that
  was deleted or passed the channel's auto-delete period.
- In a browser, and on a Linux desktop with no keyring, nothing is saved. The line says "messages loaded here",
  the button is **Load older messages**, which loads one more page, and the channel's own list narrows to the
  messages that match. A reload, opening another channel or signing out leaves nothing behind.
- A message waiting for its key (JN-CHAT-005), a deleted message and a system line are never matches.
- It searches one channel at a time.
- If saving older messages fails partway, the bar says so. What was saved stays, and the button tries again.
- An admin looking at a channel they are not in (JN-CHAT-015) has no messages, so no **Search messages** button.

---

### JN-CHAT-019: See what is unread and clear it by reading

**Preconditions:** Two accounts, `bob` and `carol`, are **Member**s of a channel, say `family`. `bob` is signed in
on two devices or browsers, one with `general` open and one on **Files**.

**Steps:**

1. As `carol`, send two messages in `family`.
2. As `bob`, on the device showing **Files**, open the drawer.
3. As `bob`, on the device showing `general`, look at the channel list, then open `family`.
4. As `bob`, on the first device, open the drawer again.

**Expected result:**

- After step 2, the drawer's **Chat** row carries a dot.
- After step 3, `family` is listed in bold with a "2" beside it. Once it is open and showing its newest message,
  the name goes back to normal and the count goes away.
- After step 4, the dot is gone: reading the channel on one device clears it on the others without a reload.

**Edge cases:**

- When one of `carol`'s messages says `@bob`, `family` also carries an "@1" beside its count on the device
  showing `general`, before `bob` has opened it (#3157). It goes away with the count. The Quark can't read a
  message, so this device opens the unread ones itself: there is no "@" while chat is locked, and it looks no
  further back than the channel's newest 200 messages.

**Notes:**

- A channel is read once its newest message is in view. Scrolled up into its history, new messages keep
  counting until you return to the bottom.
- Only other people's messages count, and a deleted one stops counting. A count over 99 reads "99+".
- A channel never opened counts its whole history.
- The Quark stores how far each account has read in each channel, as a message id; it learns nothing about what
  a message says ([`docs/chat-security.md`](../chat-security.md)).
- Nothing is marked read while chat is locked (JN-CHAT-004) or while a search is filtering the channel
  (JN-CHAT-018).
- A message that mentions you (JN-CHAT-020) counts like any other: there is no separate badge for it.
- When the connection to the Quark drops and comes back, the counts are read again, so messages that arrived while
  it was down are counted without a reload.

---

### JN-CHAT-020: Mention a member

**Preconditions:** Two accounts, `bob` and `carol`, are **Member**s of a channel, each with it open.

**Steps:**

1. As `carol`, type `lunch @b` in the composer.
2. Tap `@bob` in the list above the composer, then send.
3. As `bob`, look at the message.

**Expected result:**

- After step 1, a list above the composer offers the members whose names start with `b`.
- After step 2, the composer reads `lunch @bob `, with `@bob` in the primary color on a tint of it. The message
  is sent as that text.
- After step 3, `@bob` is drawn the same way in the message, and for `bob` the whole message stands on a tint
  with a bar down its leading edge. For `carol` it is not highlighted.

**Notes:**

- On a desktop the arrow keys move through the list, Enter or Tab picks, and Escape closes it. While the list
  is open Enter picks instead of sending.
- Only accounts that read the channel are offered, whether they were added alone or through a group. Text after
  an `@` that names none of them is sent and shown as plain text.
- The `@` has to start a word, so an email address is not a mention.
- Chat is end-to-end encrypted, so a mention is only the text `@name` inside the message. The app finds it after
  decrypting; the Quark is never told who was mentioned ([`docs/chat-security.md`](../chat-security.md)).
- A member with a nickname (JN-CHAT-064) is offered, typed and drawn by it, and typing the start of their username
  finds them too. The message still carries the username, so an app from before nicknames shows `@username`.
- A mention sends no alert of its own in a channel at **All messages**, where any new message may. A channel set to
  **Mentions only** alerts for nothing else (JN-CHAT-058).

---

### JN-CHAT-021: Create a poll

**Preconditions:** Two accounts, `bob` and `carol`, are **Member**s of a channel, each with it open.

**Steps:**

1. As `carol`, tap **New poll**, the poll button beside the composer. Where an event can be planned too
   (JN-CHAT-076) it reads **New poll or event**; pick **Poll**. On a phone, or anywhere else the message field would be
   too narrow to write in, the buttons beside it are in one **More** menu, the plus: **File**, **Photo or video**,
   **Emoji**, **Poll**, **Event** and **Deliver later**. Tap it and pick **Poll**.
2. Type `Where for lunch?` as the question, and `Tacos` and `Pho` as the two options.
3. Tap **Post poll**.
4. As `bob`, look at the channel.

**Expected result:**

- After step 1, a form titled "New poll" opens: a sheet on a phone, a dialog on a wider screen. It offers **One
  choice**, **Several choices**, **Written answer**, **Number**, **Date** and **Rating**, **Add question** for
  another question on the same poll, and the settings **Close at a set time**, **Allow changing an answer**,
  **Anonymous** and **Show results after it closes**.
- **Post poll** stays disabled until every question has a prompt and, for a choice question, two options.
- After step 3, the form closes and the poll shows in the channel as a card with its question and options.
- After step 4, `bob` sees the same card, with nobody's answer yet.

**Notes:**

- The question and options are encrypted like any message; the Quark sees only that the message is a poll and
  its settings, which it enforces ([`docs/chat-security.md`](../chat-security.md)).
- The poll button is there only where the composer is: not for a **Viewer** without **Send messages**, and not
  while waiting for the channel's key (JN-CHAT-005).
- A failed post keeps the form open with the reason above **Post poll**.
- **Close at a set time** has to be later than the post and at most a year away. The Quark refuses any other
  time, and the form stays open with the reason.

---

### JN-CHAT-022: Answer a poll and change the answer

**Preconditions:** `carol` posted a one-choice poll with **Allow changing an answer** on (JN-CHAT-021). `bob`
and `carol` have the channel open.

**Steps:**

1. As `bob`, pick `Tacos` and tap **Answer**.
2. As `bob`, pick `Pho` and tap **Change answer**.

**Expected result:**

- After step 1, both see `Tacos` with one answer of one, and `bob`'s pick stays selected for him.
- After step 2, both see `Pho` with one answer of one and `Tacos` with none: the answer was replaced, not added.

**Edge cases:**

- With **Allow changing an answer** off, the inputs lock once `bob` has answered.
- On an **Anonymous** poll the card says so, and nobody, `carol` included, sees who gave which answer. `bob`
  still sees his own pick.
- With **Show results after it closes** on, `bob` sees only his own answer and the line "Results appear when
  the poll closes." until it closes. `carol`, its author, sees the tally all along.
- A **Viewer** without **Add reactions** sees the card but can't answer.

**Notes:**

- Each answer is encrypted and padded to one size, so the Quark learns who answered and when, never what. The
  tally is counted on each device from the answers it can open
  ([`docs/chat-security.md`](../chat-security.md)).

---

### JN-CHAT-023: Close a poll

**Preconditions:** `carol` posted a poll that `bob` has answered (JN-CHAT-022). Both have the channel open.

**Steps:**

1. As `carol`, tap **Close poll** on the card.
2. As `bob`, try to answer.

**Expected result:**

- After step 1, both cards read "Closed" and take no more answers. On a poll that shows results after it
  closes, `bob` now sees every answer.
- After step 2, the inputs are disabled.

**Notes:**

- Only the poll's author gets **Close poll**.
- A poll with **Close at a set time** closes on its own then. Nothing announces it: a card shows it closed the
  next time it is drawn, and a results-after-close poll shows everyone's answers once the channel is refreshed.

---

### JN-CHAT-024: Export poll results

**Preconditions:** `carol` posted a poll that `bob` and `dave` have answered (JN-CHAT-022). `carol` has the
channel open.

**Steps:**

1. As `carol`, tap **Export** on the card.
2. Pick **CSV** and tap **Download**.
3. Tap **Export** again, pick **Sheet** and tap **Save to Quark**.

**Expected result:**

- After step 1, a dialog titled "Export results" offers **CSV**, **JSON** and **Sheet**, then **Download** and
  **Save to Quark**, and says a copy saved to your Quark is not end-to-end encrypted.
- After step 2, `Where for lunch.csv` downloads, named after the question, (the browser's download, or the save dialog in the app), with a
  `Name` column and one column for the question, and one row each for `bob` and `dave`, their choices by label.
  Nothing is sent to the Quark.
- After step 3, `Where for lunch.qsheet` lands in `carol`'s home folder, beside any file of that name rather than
  over it, and opens in Sheets with the same rows on a `Results` tab. A message says where it went.

**Notes:**

- **Export** shows only to someone who can see the results: on a poll that shows results after it closes, its
  author, or anyone once it closes.
- An anonymous poll's export has no `Name` column: nobody is named, the exporter included.
- A poll with several questions has one column per question, in the poll's order (JN-CHAT-025). The file is
  named after the first question. Two questions worded the same get a number on the later column.
- Someone with a nickname (JN-CHAT-064) is named by it, as on screen.
- The export is a snapshot of the answers this device has opened. Nothing tracks the file afterward.
- The saved copy is a plain file on the Quark ([`docs/chat-security.md`](../chat-security.md)).

---

### JN-CHAT-025: A poll with several questions

**Preconditions:** JN-CHAT-021. `carol` and `bob` have the channel open.

**Steps:**

1. As `carol`, tap **New poll**.
2. Type `How many people?` as the question and choose **Number**.
3. Tap **Add question**. Type `Which day?` and choose **Date**.
4. Tap **Add question**. Type `How was it?` and choose **Rating**. Leave the scale at 5.
5. Tap **Post poll**.
6. As `bob`, enter `4`, pick a date, tap the fourth star, and tap **Answer**.

**Expected result:**

- After step 5, the card shows the three questions.
- After step 6, the number lists `4` and an average, the date lists the day, and the rating shows one answer
  on 4 of 5. **Answer** stays disabled until every question has an answer.
- **Export** has a `Name` column and then one column per question.

**Notes:**

- A rating's scale runs from 2 to 10. The answer is a whole number from 1 up to that scale.
- A number may be a whole number or a decimal. A date is a calendar day.
- One person still has one answer. Changing it replaces every question at once.
- A later question cannot depend on an earlier answer.

---

### JN-CHAT-026: Send an image

**Preconditions:** JN-CHAT-001. The account can attach files. Another account is in the channel.

**Steps:**

1. Tap the attach button, or **More** on a phone (JN-CHAT-021), and choose an image.
2. Send it. A caption in the composer goes with the image, and the composer may be empty.
3. As the other account, open the channel.

**Expected result:**

- The image appears for the sender under the message: the picture itself, whole and in its own shape, with no card,
  border, file name, size or buttons.
- After the other account opens the channel, the same image is there.
- Tapping the image opens a larger view.

**Notes:**

- The picture is at most about 400 dp wide and 480 dp tall and is never scaled up. One longer than 3:1, such as a long screenshot or a panorama, is cropped to that in the thread, and full screen shows all of it.
- A video is its picture too, with a play mark over it, and a tap plays it. Swiping down on the open video closes it, and **Small window** keeps it playing over the rest of Quark (JN-VID-008).
- The message carries the picture's size, so the messages around it don't move while it loads. A picture in a message from before that takes its shape once it is decoded.
- Any other file is a card with its name, its size and its save buttons. So is the file waiting in the composer, without the buttons.
- An image larger than 20 MiB, or in a format the device can't decode, is a card as well. It can be sent and saved. Opening one over 20 MiB in the viewer is refused, because the viewer reads it into memory. Saving does not use that cap.
- A screen reader reads out `Photo` or `Video` with the file's name, and offers both save actions on it.

---

### JN-CHAT-027: Save an attachment to the device

**Preconditions:** A message with an attachment is on screen (JN-CHAT-026).

**Steps:**

1. For a photo or a video, press and hold it (with a mouse, hold the button down on it) and choose **Save to device**.
   The message's menu has it too, from the three-dot button or a right-click on a desktop, and so does the open photo
   or video: in the top bar, or in the photo's **More options** menu on a phone.
2. For any other file, tap **Save to device** on its card.

**Expected result:**

- An image or a video on a phone is added to the photo library.
- Any other file, and every file on the web, is saved through the platform download: the browser's download, or the save dialog in the app.

**Notes:**

- Canceling the save dialog leaves the file where it was.
- In a message with several files, holding one saves that one, and the menu opened any other way saves them all.
- The file is decrypted on this device. The Quark only stored the ciphertext.
- This is the same save other downloads use (#3334).

---

### JN-CHAT-028: Save an attachment to my files

**Preconditions:** A message with an attachment is on screen (JN-CHAT-026).

**Steps:**

1. Choose **Save to my files**, which is everywhere **Save to device** is (JN-CHAT-027).
2. Open a folder, or stay where the picker opened, and tap **Save here**.

**Expected result:**

- A folder picker opens on My files.
- The file is uploaded into the chosen folder under its own name.
- A file of that name already in the folder is kept, and the new one lands beside it.

**Notes:**

- The file is decrypted on this device and uploaded as a normal file. The Quark does not decrypt it.
- Up goes to the parent folder. It is absent at the top, which is the same place the file browser opens for this account.
- Any kind of file can be saved this way, including an image or a video.
- An account without the Files app is offered only **Save to device**.

---

### JN-CHAT-029: Restore chat from a backup drive

**Preconditions:** A snapshot backup (JN-SD-008) on an attached drive holds the database dump
(`postgres_backup.dump`), and the drive has the `snapshot-backup` role. Chat on this Quark is empty: no message, and no channel
but general. The accounts whose chat should come back are the ones the backup was taken from, and none of them is
waiting for approval; so are the groups its channels are shared with. The caller is an admin.

**Steps:**

1. The admin opens Storage and taps **Restore chat** on the backup drive.
2. The dialog is titled **Restore chat from this drive**. It says the restore replaces an empty chat and is refused,
   changing nothing, if chat already has messages or channels. It says the restore only goes back onto the accounts
   the backup was taken from, and is refused, changing nothing, if an account was renamed or made again in a
   different order since, or is still waiting for approval, and the same for a group a channel is shared with; an
   account made again in the same order, with the same username, is taken as the same account. It says anyone whose account was deleted since is named, and their messages show no author. It names the backup it reads, the newest on the
   drive; on a drive with more than one, the admin can pick another from the **Backup** menu.
3. The admin enters their login password and taps **Restore**.

**Expected result:**

- The snack bar says how many channels and messages came back and from which backup, "Restored 3 channels and 12
  messages, backed up Nov 2, 09.00.".
- When an account in the backup was deleted here since, the snack bar names its username. That person's messages
  and channels show no author, and their memberships, reactions, poll answers and chat keys are not restored.
- A chat key an account made here since the backup is replaced by the backup's.
- Every channel, message, channel key and grant comes back as it was, ciphertext and all. Each person unlocks chat
  with the password they had when the backup was taken.
- Open chat pages reload their channels, and members missing a channel key are handed it again.

**Notes:**

- Canceling restores nothing.
- A chat that already has messages or channels is refused, and nothing changes. There is no merge.
- When an account here holds another account's place in the backup (it was renamed, or made again in a different
  order, since), or is still waiting for approval, the restore is refused, the snack bar names the backup's
  usernames, and nothing changes. A disabled account still gets its chat back. Accounts are never remapped: a key
  grant is signed for its recipient's account.
- An account deleted and made again in the same order, with the same username, cannot be told apart from the old
  one, and gets its chat back.
- When a group a channel is shared with was renamed, or made again in a different order, since, the restore is
  refused, the snack bar names the groups, and nothing changes. A channel shared with a group that is no longer here
  comes back without that group.
- A drive without the `snapshot-backup` role, or a backup another Quark wrote, or one changed since, is refused, and nothing changes. A drive that holds no backup yet says so and to back up onto it
  first. A wrong password is refused.
- Attachments are files the snapshot already copies; the restore brings back only the chat's rows.
- `POST /api/v1/storage/devices/snapshot-backup/restore-chat`, admin-only (#2428).

---

### JN-CHAT-030: Mention everyone

**Preconditions:** `ada` is an **Owner** of a channel, and `bob` and `carol` are **Member**s of it, each with it
open.

**Steps:**

1. As `ada`, type `@e` in the composer, tap `@everyone`, add `dinner at 7`, and send.
2. As `bob`, look at the message.
3. As `carol`, type `@e` in the composer, then send `@everyone hello`.
4. As `bob`, look at `carol`'s message.

**Expected result:**

- After step 1, `everyone` is the first suggestion, above any member whose name starts with `e`.
- After step 2, `@everyone` is drawn as a mention, and the message stands on a tint with a bar down its leading
  edge for `bob` as it does for `carol`.
- After step 3, `carol` is not offered `everyone`.
- After step 4, `@everyone` is plain text and the message is not highlighted.

**Notes:**

- Using `@everyone` takes the `mention_everyone` permission, which the Moderator and Owner presets carry and the
  Member preset does not. An owner can grant it on its own.
- Chat is end-to-end encrypted, so the Quark cannot enforce it: each reader's app honors `@everyone` only from an
  author whose permissions on the channel include it.
- An unread `@everyone` counts as a mention of every member but its author.
- No account can be created with the username `everyone`.

---

### JN-CHAT-031: Resize and hide the side panes

**Preconditions:** JN-CHAT-001, on a window at least 900 pixels wide.

**Steps:**

1. Drag the edge between the channel list and the messages to the right.
2. Tap **Hide channels** beside the channel name.
3. Reload the page.
4. Tap **Show channels**.
5. Drag the edge between the messages and the member list toward the messages, then double-click it.

**Expected result:**

- During step 1 the channel list widens with the pointer, up to 480 pixels or a quarter of the window, whichever is
  smaller, and long channel names show more of themselves.
- After step 2 the channel list is gone, with no rail left behind, and the messages take its room.
- After step 3 the channel list is still hidden; after step 4 it is back at the width from step 1.
- In step 5 the member list widens while dragging and goes back to its default width on the double-click.

**Notes:**

- Dragging a pane below 100 pixels hides it; dragging its edge back out shows it again.
- The edge takes the keyboard: arrow keys resize, Enter or Space hides and shows.
- Widths and hidden panes are remembered per device, not per account.
- On a phone nothing changes: the channel list is a drawer and the members a sheet.

---

### JN-CHAT-032: Edit a message

**Preconditions:** Two accounts, `bob` and `carol`, in a channel, each with it open. `carol` sent "Dinner at 7", and
`bob` reacted to it with 👍 (JN-CHAT-016).

**Steps:**

1. As `carol`, open the message's menu (JN-CHAT-017) and choose **Edit**.
2. Change the text in the composer to "Dinner at 6, traffic" and send.
3. As `bob`, open the menu on the same message.

**Expected result:**

- After step 1 a strip above the composer says "Editing message" with the old text, and the composer holds that
  text. Its close button stops editing and brings back whatever was being written before.
- After step 2 both see "Dinner at 6, traffic" with "(edited)" under it, and the 👍 is still there.
- In step 3 `bob`'s menu has no **Edit**: only the author edits, whatever their permissions.

**Notes:**

- No earlier version is kept. The Quark learns that the message was edited and when, not what changed
  ([`docs/chat-security.md`](../chat-security.md)).
- An author removed from the channel, or left with only management permissions, can no longer edit. An author who
  can read but not send still can.
- A poll can't be edited, nor can a deleted message or one still waiting for its key. Editing a message with a
  file changes its caption and keeps the file.
- An edit never adds to anyone's unread count, and a mention added by editing is drawn like any other.

---

### JN-CHAT-033: Reply quoting a message

**Preconditions:** Two accounts, `bob` and `carol`, in a busy channel, each with it open. `carol` asked "Dentist at
10?" this morning, and other messages followed.

**Steps:**

1. As `bob`, open the menu on `carol`'s question (JN-CHAT-017) and choose **Reply**.
2. Write "Yes, 10am" and send.
3. As `carol`, tap the quote above `bob`'s reply.
4. As `carol`, delete the question.

**Expected result:**

- After step 1 a strip above the composer says "Replying to carol" with the question; its close button makes the
  next message an ordinary one again.
- After step 2 both see `bob`'s message with `carol`'s name and "Dentist at 10?" quoted above it.
- In step 3 the list goes to the question and tints it for a moment, loading older messages first when it is
  further back than what is loaded.
- After step 4 the quote reads "Original message unavailable"; the reply itself is unchanged.

**Notes:**

- A reply quotes; it does not start a thread. Everything stays in the one channel.
- The quote is taken from each reader's own decrypted copy. Only the quoted message's id travels with the reply,
  inside the encryption, so the Quark can't tell a reply from any other message.
- A quoted message still waiting for its key, or from another channel, also reads as unavailable.
- A **Viewer**, who can't send, gets no **Reply**. Attaching a file is offered again once the reply is sent or
  stopped.

---

### JN-CHAT-034: See who is typing

**Preconditions:** Two accounts, `bob` and `carol`, are **Member**s of a channel, each with it open.

**Steps:**

1. As `carol`, start writing a message and keep typing.
2. Stop typing without sending, and wait.
3. Type again and send.

**Expected result:**

- During step 1 `bob` sees "carol is typing" just above the composer; `carol` sees nothing about herself.
- A few seconds into step 2 the line goes away by itself.
- After step 3 the line goes away as `carol`'s message arrives.

**Notes:**

- Two people typing read "carol and dave are typing"; three or more, "Several people are typing".
- It says who, never what: nothing of the text leaves `carol`'s device until she sends, and the Quark keeps no
  record that she typed ([`docs/chat-security.md`](../chat-security.md)).
- A **Viewer** can't send, so is never shown typing. Someone who can't read the channel never sees who types in it.
- Editing a message (JN-CHAT-032) isn't typing a new one and says nothing.

---

### JN-CHAT-035: Message someone from the member list

**Preconditions:** `ada` and `bob` both have accounts and have opened chat once, so both have chat keys. Both are in
`general`. `carol` is an admin who is not `ada` or `bob`.

**Steps:**

1. As `ada`, open `general` and, in the member list, open the `everyone` group and tap **Message** on `bob`.
2. Send `hi bob`.
3. As `bob`, open chat.
4. As `bob`, tap **Message** on `ada` in `general`'s member list.
5. As `ada`, in the conversation with `bob`, open its settings, tap **Add people**, pick `carol`, and tap
   **Message**.
6. As `carol`, look at the channel list, and at the list with every channel an admin can manage.
7. As `bob`, open the `ada, carol` conversation.

**Expected result:**

- After step 1, chat opens a conversation with no name. The channel list shows it under **Direct messages**,
  called `bob`, drawn with a person rather than a `#`.
- After step 3, `bob` has the conversation under **Direct messages**, called `ada`, with `hi bob` in it and its
  unread count.
- After step 4, `bob` lands in the same conversation, not a new one.
- After step 5, a second conversation opens, called `bob, carol`. `hi bob` is not in it. Its first line reads
  "ada started this conversation by adding people to an earlier one. Messages from before stay there."
- After step 6, `carol` sees the conversation she is in, called `ada, bob`, with the same first line. The one
  between `ada` and `bob` is nowhere, as an admin or otherwise.
- After step 7, `bob` sees the same first line, whether or not he had chat open in step 5. The line adds
  nothing to the conversation's unread count.

**Notes:**

- The same people always get the same conversation. Adding someone means starting a new conversation with
  everyone, so a newcomer never reads what was said before they were in it.
- Someone with a nickname (JN-CHAT-064) is called by it in the conversation's name and first line.
- A conversation's only setting is **Add people**: no name, no members to change, and no leaving or deleting
  it.
- **Message** is offered on every account but your own, and on Settings › People in each account's menu.
- On a Quark where you are the only account, **Message someone** says that no one else has an account yet, and
  there is no one to pick.
- Private channels named for two people, the way people messaged each other before this, stay as they are:
  they are ordinary private channels.

---

### JN-CHAT-036: Create an anonymous channel

**Preconditions:** Signed in as `ada` (JN-AUTH-002), chat unlocked.

**Steps:**

1. Open Chat and tap **New channel**.
2. Name it `whispers`, leave it **Private**, and turn on **Anonymous**.
3. Tap **Create**.
4. Open `whispers`' settings and tap **Edit name and topic**.

**Expected result:**

- After step 2, the switch says members see each other only by an alias, that admins and people who manage
  members still see who is who, and that it can't be changed later.
- After step 3, chat opens `# whispers`, with a crossed-out eye beside its name whose tooltip says it is
  anonymous. Its first key is set up as in any new channel.
- In step 4, **Edit name and topic** has no **Anonymous** switch: a channel stays anonymous, or not, for good.

**Notes:**

- A direct message is never anonymous; **Message someone** has no switch.
- Anonymity is from the other members, not from the Quark or its admins
  ([`docs/chat-security.md`](../chat-security.md#anonymous-channels)).

---

### JN-CHAT-037: See aliases as a member of an anonymous channel

**Preconditions:** `ada` made `whispers` anonymous (JN-CHAT-036) and gave `bob` and `carol` the **Member** set.
All three have opened chat once.

**Steps:**

1. As `bob`, open `whispers` and send `hi`.
2. As `carol`, open `whispers`, look at the member list, and react to `bob`'s message.
3. As `carol`, start typing `@` in the composer.
4. As `bob`, look at the reaction on `hi`.

**Expected result:**

- After step 2, `carol` sees every member by an alias, such as `Anonymous 4821`, and never a username. Nobody
  has a profile picture, only initials, and no one has a **Message** button. `hi` shows `bob`'s alias as its author.
- In step 3, the mention suggestions are aliases.
- After step 4, `bob` sees `carol`'s reaction counted, and his own messages and reactions are marked as his.

**Notes:**

- Members are listed by alias, so their order says nothing about who they are.
- A line about someone joining or leaving names them by the alias they had when it happened.
- Each member's app seals and signs in `whispers` with keys of its own for that channel, which it publishes once
  it sees the channel in its list. A member is shared the channel's key only after that, by a member who holds it
  and is online; until then `whispers` waits for a member to share the key.

---

### JN-CHAT-038: Change an alias as a member manager

**Preconditions:** `whispers` as in JN-CHAT-037. `ada` created it, so she holds `manage_members`.

**Steps:**

1. As `ada`, open `whispers` and look at the member list.
2. Tap the pencil on `bob`'s row, type `Fox`, and tap **Save**.
3. Tap the pencil on `carol`'s row, type `Fox`, and tap **Save**.
4. As `carol`, look at `whispers`' member list and at `bob`'s message.

**Expected result:**

- After step 1, each row shows its alias with the username behind it beside the permission set.
- After step 2, the dialog closes and `bob`'s row reads `Fox`.
- After step 3, the dialog stays open and says someone in the channel already goes by that name.
- After step 4, `carol` sees `bob` as `Fox` everywhere, and still never sees `bob`.

**Notes:**

- An admin can change aliases in any anonymous channel, member or not. A member without `manage_members` sees the
  pencil only on their own row (JN-CHAT-039).
- An alias has 1 to 32 characters and no line breaks.

---

### JN-CHAT-039: Change your own alias

**Preconditions:** `whispers` as in JN-CHAT-037. `carol` holds the **Member** set, without `manage_members`.

**Steps:**

1. As `carol`, open `whispers` and look at the member list.
2. Tap the pencil on her own row, type `Wren`, and tap **Save**.
3. As `bob`, look at `whispers`' member list.

**Expected result:**

- After step 1, only `carol`'s own row has a pencil.
- After step 2, the dialog closes and her row reads `Wren`.
- After step 3, `bob` sees `carol` as `Wren`, and still never sees `carol`.

**Notes:**

- The alias follows the same rules as a manager's rename (JN-CHAT-038): unique in the channel in any case, and
  never a username.
- A member may pick a name that hints at who they are, even their real name. That is their choice.

---

### JN-CHAT-040: Start a side conversation

**Preconditions:** `bob` and `carol` are **Member**s of a channel, each with it open. `carol` wrote "The sink is
leaking".

**Steps:**

1. As `bob`, open the menu on `carol`'s message (JN-CHAT-017) and choose **Start side conversation**.
2. Close it without writing anything.
3. Open it again, write "Under the kitchen one?" and send.

**Expected result:**

- After step 1 a panel opens beside the channel, in the members' place, or as a sheet over the channel on a
  phone. Its header reads "The sink is leaking", `carol`'s message sits at its top, and its composer says
  **Reply**. The address bar gains `?branch=<the message's id>`.
- After step 2 the panel and the `?branch=` are gone, and nothing changed for `carol`: a side conversation exists
  only once it has a reply.
- After step 3 the reply shows in the panel, not in the channel.

**Notes:**

- Only text messages offer it, and only to someone who can send there. A **Viewer** can still read one.
- Side conversations are one level deep: a reply in one offers no **Start side conversation**.
- Deleting the message a side conversation branches from keeps its replies. The panel then reads "Original
  message unavailable" at its top.

---

### JN-CHAT-041: Reply in a side conversation

**Preconditions:** JN-CHAT-040, with `bob`'s side conversation open for both `bob` and `carol`.

**Steps:**

1. As `carol`, reply "Yes, that one".
2. As `bob`, edit his reply, then react to `carol`'s.
3. As `bob`, with the network off, send another reply, then turn it back on and tap **Retry**.
4. As `carol`, delete her reply.
5. As `bob`, tick **Also send to channel** under the panel's composer and reply "Plumber booked for Tuesday".

**Expected result:**

- After step 1 `bob` sees `carol`'s reply in his panel as it arrives. Neither channel timeline shows it.
- Edits and reactions in step 2 show for both, as in the channel.
- In step 3 the reply waits above the panel's composer with **Retry** and **Discard**, and sends once, however
  many times it is retried.
- After step 4 the reply is a tombstone in both panels.
- After step 5 the reply is in the side conversation and the same text is in `general` as an ordinary message
  quoting `bob`'s first message, which counts as unread for `carol` and taps through to it as any quote does. The
  box is clear again. Had the channel copy failed, it alone would wait under the channel's composer with
  **Retry** and **Discard**; the reply is not sent twice.

**Notes:**

- Replies are encrypted under the channel's key, bound to the message they branch from, so the Quark can't move
  one to another side conversation ([`docs/chat-security.md`](../chat-security.md)).
- After the connection drops and comes back, the panel reads its replies again and catches up on what it missed.
- Search, files and polls stay in the channel. **Also send to channel** is only under the panel's composer, which
  takes no files, and not while editing (#4350). The channel copy is not linked to the reply: editing or
  deleting one leaves the other as it is. Unread replies are JN-CHAT-044.

---

### JN-CHAT-042: Open a side conversation from its chip

**Preconditions:** A message in the channel has a side conversation with replies (JN-CHAT-041).

**Steps:**

1. Look under the message.
2. Tap the line under it.

**Expected result:**

- Step 1 shows "2 replies, last 5m ago" under the message.
- Step 2 opens the side conversation as in JN-CHAT-040.

**Notes:**

- The reply count and last reply come from the Quark with the channel's messages (#4346), and move live as
  anyone posts or deletes a reply, whether or not the side conversation is open. Deleted replies are not counted,
  and a message whose replies are all deleted shows no chip.

---

### JN-CHAT-043: Open a side conversation from a link

**Preconditions:** `bob` has a side conversation open (JN-CHAT-040).

**Steps:**

1. Copy the address bar and open it in another tab, or reload.
2. Change the `?branch=` number to one that is not a message in this channel, and open it.

**Expected result:**

- Step 1 opens the channel with the same side conversation beside it.
- Step 2 opens the channel alone, and the address bar drops `?branch=`.

**Notes:**

- A link works in a direct message as in a channel.

---

### JN-CHAT-044: See unread replies in a side conversation and clear them by reading

**Preconditions:** `bob`, `carol` and `dave` are **Member**s of `family`. `bob` started a side conversation on
his message there (JN-CHAT-040). `bob` is signed in on two devices, both on `general`; `dave` has never opened
it.

**Steps:**

1. As `carol`, reply "Yes, that one" in `bob`'s side conversation.
2. As `carol`, reply "@dave can you check?" there too.
3. As `bob`, on one device, open `family`, then tap the line under his message.
4. As `bob`, look at the other device.

**Expected result:**

- After step 1, `bob`'s devices list `family` in bold with a "1", and the line under his message in `family` has
  a dot before it. `dave` sees no count and no dot: he is not in that side conversation.
- After step 2, `bob`'s count is "2". `dave` sees `family` in bold with "1" and "@1", and a dot on the line.
- After step 3, once the side conversation shows its newest reply, the dot and the count go away.
- After step 4, the other device has cleared them too, without a reload.

**Edge cases:**

- A side conversation counts toward your badge once you have written the message it branches from or replied in
  it. Your own replies are never unread.
- Reading the channel does not read its side conversations, and reading a side conversation does not read the
  channel.
- As in JN-CHAT-019, a mention is found on the device: it looks at the newest page of each side conversation with
  unread replies, among the side conversations of the channel's newest messages, and not while chat is locked.

**Notes:**

- The Quark keeps a read marker per side conversation and counts from message ids alone
  ([`docs/chat-security.md`](../chat-security.md)). The drawer's **Chat** dot does not yet light for a mention in a
  side conversation you are not in.

---

### JN-CHAT-045: Find an old side conversation from the list

**Preconditions:** In `family`, `bob`'s "The sink is leaking" has a reply from today and "Holiday plans" has none
newer than a month ago. Another message's side conversation had every reply deleted.

**Steps:**

1. Tap **Side conversations** in the channel's header, or on a phone in its **More** menu.
2. Tap **Quiet** at the bottom of the list.
3. Tap "Holiday plans".
4. As `carol`, reply in "Holiday plans", then as `bob` open the list again.

**Expected result:**

- Step 1 lists "The sink is leaking" with its author and "1 reply, last 2h ago". "Holiday plans" is folded under
  **Quiet (1)**, and the side conversation whose replies are all deleted is not listed.
- Step 2 unfolds the quiet ones; step 3 closes the list and opens that side conversation beside the channel, as
  the chip does (JN-CHAT-042), with `?branch=` in the address bar.
- After step 4 "Holiday plans" is at the top, above the fold. With the list still open it moves there as the
  reply arrives.

**Notes:**

- The list is a sheet on every window size. A message that is deleted or still waiting for its key reads "Original
  message unavailable" and its side conversation still opens.
- Folding is only drawing: a side conversation is quiet a week after its last reply (`ChatConfig`), and nothing
  hides or deletes one on the Quark (#4351).

---

### JN-CHAT-046: Slow a busy channel down

**Preconditions:** `bob` owns `family`; `carol` is a **Member** there and `dave` a **Moderator**.

**Steps:**

1. As `bob`, open `family`'s settings, choose **Edit**, set **Slow mode** to "One message every minute" and save.
2. As `carol`, send "On my way".
3. As `carol`, type "Running late" and press Enter.
4. As `dave`, send two messages in a row.
5. A minute after step 2, as `carol`, press Enter again.

**Expected result:**

- After step 2 the message is sent, and under the field the composer reads "Slow mode is on. You can send again in
  1m 00s.", counting down each second. The send button is off and says the same.
- In step 3 the draft stays in the field and nothing is sent.
- In step 4 both of `dave`'s messages are sent: a **Moderator** can delete messages, so slow mode leaves them out.
  The same goes for `bob`, who manages the channel, and for an admin.
- In step 5 the countdown is gone and "Running late" is sent.

**Edge cases:**

- A reply in a side conversation counts as a post: after one, the channel's composer waits too, and the other way
  round. While slow mode holds `carol`, a side conversation does not offer **Also send to channel**, since the
  channel copy would come right after the reply.
- Reactions, poll answers and edits never wait.
- Reloading the app, or opening the channel on another device, keeps the countdown: the Quark says when `carol` may
  post next. A send it refuses anyway, say from a device that hadn't heard, waits in the failed-send bar for retry.
- Setting **Slow mode** back to **Off** lets everyone post at once. A new channel starts with it off.

### JN-CHAT-047: Hide a channel's earlier messages from new members

**Preconditions:** You hold **Manage channel** on `board`, a channel with messages in it that `carol` reads.
`dave` has signed in to chat but is not in `board`.

**Steps:**

1. Open the channel's settings, then **Edit name and topic**.
2. Turn off **New members see earlier messages**, then tap **Save**.
3. Add `dave` as **Member** (JN-CHAT-008).
4. Once the timeline reads "<someone> made a new key for this channel", send "Welcome, dave".
5. As `dave`, open `board`.
6. Turn **New members see earlier messages** back on and save.

**Expected result:**

- Under the switch, the dialog says people you add see only what is sent after they join, and that anyone already
  here keeps what they can read. `carol` still reads the whole channel.
- After step 3 a member's app makes a new key: `dave` joining starts a key version, and nobody grants him an
  earlier one.
- In step 5 `dave` sees "Welcome, dave" and nothing from before he joined, not even as messages waiting for a key.
  His unread badge counts only what came after.
- After step 6 a member who holds the earlier keys shares them with `dave`, and the earlier messages appear for
  him.

**Notes:**

- Someone added through a group already in the channel, or through `everyone`, joins the moment they are added to
  the group or their account is made, and is treated the same.
- Turning the setting off takes nothing back: whoever was already in keeps the earlier messages.
- Someone who leaves and is added again starts from the key made after they come back.
- A direct message has no such setting: it never takes new members (#2423).

---

### JN-CHAT-048: See who is online

**Preconditions:** `bob` and `carol` are both in `family`, and have a direct message together. `dave` shares no
channel or direct message with `bob`. `bob` has Quark open on `family`; `carol` and `dave` have it closed
everywhere.

**Steps:**

1. As `carol`, open Quark on any page.
2. As `bob`, look at `family`'s member list and at the direct message with `carol` in the channel list.
3. As `carol`, switch her phone from Wi-Fi to mobile data, or reload the page.
4. As `carol`, close Quark on every device, and wait half a minute.
5. As `dave`, open Quark.

**Expected result:**

- Within a few seconds of step 1, `carol`'s avatar in `bob`'s member list and the person on their direct message
  each get a small dot. Hovering or long-pressing it reads "Online", and a screen reader says "Online" on the row.
- Step 3 never clears the dot.
- About 30 seconds into step 4 the dot goes away, without `bob` refreshing.
- In step 5 nothing changes for `bob`: he and `dave` share nothing, so `bob` never learns whether `dave` is around.

**Notes:**

- Online means Quark is open somewhere, on any page, not that the person is reading chat. There is no "away", no
  "last seen", and no way to appear offline.
- An anonymous channel's member list shows no dots at all, and sharing only an anonymous channel shares no presence:
  a dot beside an alias that comes and goes with a known person's dot would give them away.
- An admin who doesn't read a channel sees no one's presence through it.
- Nothing about who was online is stored or logged ([`docs/chat-security.md`](../chat-security.md)).

---

### JN-CHAT-049: Send a link with a preview

**Preconditions:** `carol` and `dave` are members of `family`. `carol` uses the phone or desktop app; `dave` reads
on the web app, iOS or Android.

**Steps:**

1. As `carol`, open `family` and paste "Look at this https://www.example.com/recipes/soup" into the composer.
2. Wait a moment.
3. Tap **Send**.
4. As `dave`, open `family` and tap the card under the message.
5. As `carol`, paste another address, then tap the **x** on its card before sending.

**Expected result:**

- After step 2 a card sits above the composer with the page's title, the site's name beside the address's real
  host, and, when the page offers one, a small picture.
- After step 3 the message shows the same card under its text, for `carol` and for `dave`.
- In step 4 the page opens the same way a tap on the link in the text opens it.
- In step 5 the card goes away and the message is sent as plain text, with no card.

**Edge cases:**

- Only the first address in a message gets a card.
- A slow or broken page, or one with no title, gives no card and no error, and never holds the send up.
- The web app makes no cards: a message sent from it is plain text. It shows cards sent from the other apps.
- Editing the message (JN-CHAT-032) keeps the card while the first address is unchanged and drops it when the
  address changes.
- Searching (JN-CHAT-018), copying and quoting (JN-CHAT-033) use the message text, not the card.

**Notes:**

- Only `carol`'s device fetches the page, once, before sending. Reading a message never contacts the linked site,
  and the Quark never fetches pages (`docs/chat-security.md`, Link previews).

---

### JN-CHAT-050: Forward a message to another channel or person

**Preconditions:** `carol` is a **Member** of `family` and of `hiking`, and has a direct message with `dave`.
`erin` is in `hiking` but not in `family`. In `family`, `bob` posted a photo of the trail map with "Closes at dusk
this weekend".

**Steps:**

1. As `carol`, open `family`, open the menu on `bob`'s message (JN-CHAT-017) and choose **Forward**.
2. Choose `#hiking`.
3. As `erin`, open `hiking` and open the photo.
4. As `bob`, edit his message in `family`, then delete it.
5. As `carol`, forward a text message to `dave`'s direct message.

**Expected result:**

- After step 1 a list of every channel and direct message `carol` can write in opens, and says the copy is from
  her and won't say who wrote it or where.
- After step 2 the list closes and the app says "Forwarded to #hiking". In `hiking` a new message from `carol`
  says **Forwarded** above "Closes at dusk this weekend" and the photo.
- In step 3 the photo opens for `erin`, who can't read `family`.
- After step 4 the copy in `hiking` is unchanged.
- In step 5 the copy lands in the direct message, marked **Forwarded**, and the app says "Forwarded to dave".

**Edge cases:**

- A poll, a system line, a deleted message, a message still waiting for its key, and one that couldn't be opened
  have no **Forward**.
- The list leaves out channels where `carol` can't send, and, for a message with files, those where she can't
  attach files. A channel whose slow mode (JN-CHAT-046) has her waiting is listed but disabled, with the time
  she can post again.
- `carol` can edit or delete her copy like any message of hers; it stays marked **Forwarded**.
- An older app shows the copy's text and files without the **Forwarded** mark.

**Notes:**

- The copy names neither `bob` nor `family`: naming them would tell `hiking` that a private channel exists and
  who is in it.
- The forward happens on `carol`'s device. The Quark sees an ordinary message from her in `hiking`
  (`docs/chat-security.md`, Forwarding).

---

### JN-CHAT-051: Send a formatted message

**Preconditions:** `carol` and `dave` are **Members** of `family`. `carol` is on a computer or the web app.

**Steps:**

1. As `carol`, open `family` and type `**Wi-Fi** for _guests_, @dave:`, then press Shift+Enter, type
   ```` ``` ````, Shift+Enter, `ssid: cabin-guest`, Shift+Enter, ```` ``` ```` and press Enter.
2. Send `> Closes at dusk`, then on new lines `- headlamp` and `- water`, and then
   `Map: [park site](https://example.com/trails)`.
3. Type `lunch at noon`, select `lunch`, press Ctrl+B (Cmd+B on a Mac), select `noon`, press Ctrl+I, and send.
4. Send `# Not a heading`, `![pixel](https://example.com/p.png)`, and `\*not italic\*`.
5. As `dave`, open `family`, press **Copy** on the code block and paste somewhere.
6. As `dave`, tap **park site**.
7. As `dave`, search `family` for `lunch`, and reply to the message from step 3.
8. As `carol`, open the menu on her first message and choose **Copy text**, then **Edit**.

**Expected result:**

- In step 1 everyone in `family` sees **Wi-Fi** in bold, *guests* in italic, `@dave` as a mention, and
  `ssid: cabin-guest` in a monospace box with a copy button. A line longer than the screen scrolls sideways in its
  box rather than wrapping or widening the message.
- In step 2 "Closes at dusk" has a bar on its left, the two items are a bulleted list, and **park site** is a link.
- In step 3 the composer reads `**lunch** at *noon*`, and the message shows **lunch** in bold and *noon* in italic.
- In step 4 each message shows exactly what was typed except the last, which reads `*not italic*`. No picture
  appears, and nothing is fetched from `example.com`.
- In step 5 the clipboard holds `ssid: cabin-guest` and nothing else.
- In step 6 the address opens the way an address typed into a message does (JN-CHAT-049).
- In step 7 the search finds the message from step 3, and the reply's quote reads "lunch at noon" with no
  asterisks.
- In step 8 the clipboard and the edit field both hold the message as `carol` typed it, Markdown included.

**Edge cases:**

- Bold, italic, strikethrough (`~~gone~~`), inline code, fenced code blocks, quotes, bulleted and numbered lists,
  and `[label](address)` links are formatted. Headings, tables, rules, raw HTML and images are left as typed.
- A link whose address is not `http` or `https` (`javascript:`, `file:`, `mailto:`) is left as typed and can't
  be tapped. A message from an unverified sender shows a written link's label, not as a link.
- A mention or a web address inside code is left alone.
- A message sent before formatting existed is formatted by the same rules, so a stray `*` can start italics.
- On a phone there is no shortcut and no toolbar; Markdown typed by hand is formatted the same way.

**Notes:**

- Chat is end-to-end encrypted, so the Quark never sees the Markdown or the formatting. The message travels as
  the text typed and each reader's app formats it; nothing changes on the Quark, in the API or in the database.
- An image in Markdown is never loaded, since loading it would tell the image's server who read the message and
  when. Pictures go through attachments (JN-CHAT-026), which are encrypted.

### JN-CHAT-052: Have a channel delete old messages on its own

**Preconditions:** `bob` owns `family`; `carol` is a **Member** there. `family` has messages from the last few
months, some with photos.

**Steps:**

1. As `bob`, open `family`'s settings and choose **Auto-delete messages**.
2. Choose **After 30 days** and tap **Save**.
3. Read the warning, then tap **Cancel**.
4. Do steps 1 and 2 again, and this time tap **Yes, delete older messages**.
5. As `carol`, open `family`'s settings.
6. As `bob`, choose **Auto-delete messages** again, pick **After 90 days** and save.
7. As `bob`, pick **Custom**, type `14` and save; then pick **Off** and save.

**Expected result:**

- The dialog in step 1 starts on **Off**, which every channel starts on, and offers **After 7 days**,
  **After 30 days**, **After 90 days** and **Custom**.
- In step 2 a warning opens before anything changes. It says, in plain words, that messages older than 30 days,
  including the ones already here, will be deleted for everyone in the channel, that photos and files sent with
  them go too, that this can't be undone, and that it can't reach copies kept elsewhere: a backup drive keeps what
  it already saved, and anything someone saved or copied out of the chat stays where they put it.
- In step 3 nothing changes: the channel still keeps messages forever.
- After step 4 the header under `family` reads "Messages here are deleted after 30 days" for everyone, and the
  timeline reads "bob set messages to delete after 30 days". Within about an hour the messages older than 30 days,
  and their photos, disappear from every open app without a reload (JN-CHAT-053).
- In step 5 `carol` sees the line under the header, but her menu has no **Auto-delete messages**: only someone with
  **Manage channel**, or an admin, can change it.
- In step 6 no warning opens: keeping messages longer deletes nothing more. The same goes for **Off**.
- In step 7 the shorter period opens the warning again before it is saved, and **Off** saves straight away. The
  timeline announces each change, and with **Off** the line under the header goes away.

**Edge cases:**

- **Custom** takes a whole number of days from 1 to 3650; anything else keeps **Save** off.
- In a direct message either person can set it from the conversation's settings, the same way.

**Notes:**

- Age counts from when a message was sent, so editing it does not make it last longer. Polls, open or closed, go
  the same way as any message.
- The Quark does the deleting, every hour, whether or not anyone has the app open.

### JN-CHAT-053: See old messages go

**Preconditions:** `family` deletes messages after 7 days (JN-CHAT-052). `carol` has it open on her phone, and
`dave`'s laptop has been switched off for two weeks.

**Steps:**

1. Wait until a message `carol` can see is more than 7 days old, and up to an hour more.
2. Switch `dave`'s laptop on and open `family`.

**Expected result:**

- In step 1 the message disappears from `carol`'s screen on its own, the same way as a deleted message
  (JN-CHAT-010), and its reactions, its poll and its photos go with it.
- In step 2 `dave` never sees the old messages again: the Quark tells his app they were deleted.

**Notes:**

- The Quark keeps nothing of a deleted message but the fact that something was there, so it can't be brought
  back.
- A backup taken before the message expired still holds it, and restoring that backup brings it back.

---

### JN-CHAT-054: Put an emoji in a message from the picker

**Preconditions:** `carol` and `dave` are **Members** of `family`. `carol` is on a desktop or the web app.

**Steps:**

1. As `carol`, type `Dinner ` into the composer, then tap the **Emoji** button beside the attach button, or **More**, then **Emoji**, on a phone.
2. Search for `party` (or `tada`) and pick `🎉`.
3. Pick a second emoji (`👍`), press Escape to close the picker, and send the message.
4. Send a message containing only `🎉 👍 ❤️`.
5. Send a message containing `🎉 👍 ❤️ 🔥`.
6. As `carol` on a phone, tap **Emoji**, pick an emoji, and observe the picker and keyboard.

**Expected result:**

- In step 1 the emoji button sits beside the attach button, or in **More** where space is tight, and is hidden whenever the composer is
  disabled.
- In steps 2–3 each picked emoji goes in at the cursor; on desktop the picker stays open so several can be picked in a
  row, and Escape (or a click outside) closes it and puts focus back in the field.
- In step 4 everyone sees `🎉 👍 ❤️` drawn large (~3x normal text size); the same holds for 1–3 skin-tone or
  multi-codepoint family emoji (`👍🏽`, `👩‍👩‍👧`).
- In step 5 four or more emoji draw at normal size, just like mixed text and emoji (`Dinner 🎉 👍`).
- In step 6 picking an emoji on a phone inserts it at the cursor, closes the picker right away, and returns focus to
  the field.

**Notes:**

- Reactions (JN-CHAT-016) continue to open the same picker with the **Add reaction** title.
- On the web build the Quark bundles and serves its own color emoji font so emoji render offline without calling
  `fonts.gstatic.com` or any other external host.

---

### JN-CHAT-055: Type an emoji with a :shortcode

**Preconditions:** `carol` is a **Member** of `family`.

**Steps:**

1. Type `Great work :ta` in the composer.
2. Press the down/up arrow keys to move through the suggestions, then press Tab or Enter (or tap a row).
3. Type `:thumbs` and press Escape.
4. Type `See you :tada:`.
5. Type `` `:tada:` `` and a fenced code block containing `:tada:`, then send.

**Expected result:**

- In step 1 a single `:t` suggests nothing; after two characters (`:ta`), a suggestion card opens above the composer
  offering `:tada:` (`🎉`) and matching Unicode names and aliases.
- In step 2 arrows move the highlight, and Tab, Enter, or tapping a row replaces `:ta` with `🎉` and closes the list
  (Enter confirms the suggestion instead of sending the message).
- In step 3 Escape closes the suggestion list for that `:`; pressing Enter sends rather than picking.
- In step 4 completing the closing colon of `:tada:` converts it on the spot to `🎉` (same for common aliases such
  as `:+1:`, `:thumbsup:`, `:heart:`, `:joy:`, and `:smile:`).
- In step 5 shortcodes inside inline code spans or fenced code blocks stay literal text and do not trigger suggestions
  or auto-conversion.

**Notes:**

- Sent messages hold plain Unicode emoji inside the encrypted payload, so nothing changes on the Quark or in the
  protocol.

---

### JN-CHAT-056: Save a message to find it again

**Preconditions:** `carol` and `dave` are **Members** of `family`. `dave` has posted `The new address is 12 Elm
Street` and, earlier, `Grandma's apple pie: 6 apples, 1 cup sugar`, far enough back that it is above what `family`
loads first.

**Steps:**

1. As `carol`, open the menu of `dave`'s address message (long press on a phone, the three-dot button or a
   right-click on a desktop) and choose **Save message**. Do the same for the recipe after scrolling
   up to it.
2. Open the menu of the address message again.
3. Tap the **Saved messages** button in the top bar.
4. Open `general`, then tap **Saved messages** again and tap the recipe.
5. Reload the app, unlock chat if asked, and open **Saved messages**.
6. Sign in as `dave` on another device and open **Saved messages**; sign in as an admin and do the same.
7. As `dave`, delete the address message for everyone.
8. As an owner of `family`, remove `carol` from it, then add her back.

**Expected result:**

- In step 2 the entry reads **Remove from saved**; choosing it takes the message off the list.
- In step 3 a sheet titled **Saved messages** says `Only you can see what you save.` and lists both messages, the most
  recently saved first, each on one line over `#family` and the day it was sent.
- In step 4 the sheet closes, `family` opens, older messages load until the recipe is reached, and it is scrolled
  into view and tinted for a moment.
- In step 5 the list is unchanged: saves are kept by the Quark for `carol`'s account, on every device she signs in on.
- In step 6 neither `dave` nor the admin sees `carol`'s saves; each sees only their own, or **Nothing saved yet**.
- In step 7 the address message leaves `carol`'s list, on every device, without a reload.
- In step 8 `carol`'s list loses everything she saved in `family`, and adding her back does not bring it back.

**Notes:**

- The Quark stores which messages an account saved and when, never their text: the list serves each message as the
  channel holds it, encrypted, and the device opens it with the channel's key. A message whose key the device does not
  hold yet reads `Waiting for the key to this message`.
- Saving is not a pin: nobody else in the channel sees it. A reply in a side conversation can be saved too, and
  choosing it opens its side conversation and goes to it there.

---

### JN-CHAT-057: Send a sticker

**Preconditions:** `carol` and `dave` are **Members** of `family`. `dave` has posted `Good morning!`.

**Steps:**

1. As `carol`, type `On my way` into the composer without sending it, then tap the **Emoji** button.
2. Tap the **Stickers** tab.
3. Type `cat` into **Search stickers**, then clear it.
4. Tap the waving cat.
5. As `dave`, open the menu on the sticker and choose **Reply**, then send `Morning!`. Add a 👍 reaction to the sticker.
6. As `carol`, search the channel for `waving`.
7. As `carol`, delete the sticker for everyone.
8. Open `family` on a device with no network beyond the Quark (or with the Quark on a network that blocks the
   internet) and look at an older sticker.

**Expected result:**

- In step 2 the picker has two tabs, **Emoji** and **Stickers**. The Stickers tab shows large pictures under
  **Greetings**, **Reactions**, **Family**, **Food** and **Pets**, each with its name as a tooltip.
- In step 3 only the cats show, found by name or by a word they are tagged with; clearing the search shows them all.
- In step 4 the picker closes and the sticker is sent at once as its own message, with no caption. Everyone sees the
  picture itself, about the size of a large thumbnail, with no bubble and no download or save buttons. `On my way`
  is still in `carol`'s composer, unsent.
- In step 5 the reply quotes a small picture of the sticker and its name, `waving cat`, and the reaction sits under
  the sticker like any other. The sticker's menu has no **Copy text**, **Edit** or **Forward**.
- In step 6 the sticker is found by its name.
- In step 7 it becomes **This message was deleted** for everyone.
- In step 8 the sticker draws the same as before: the pictures are part of the app on the web, iOS and Android, and
  showing one makes no network request.

**Notes:**

- A sticker is sent the way a message is, encrypted: the message names the pack and the sticker (`quark`,
  `waving-cat`) and nothing is uploaded. The Quark stores it like any other message.
- An app that does not have the sticker, such as an older one after a newer app sent a new sticker, draws a gray
  square with the sticker's name. An app from before stickers shows the text `[Sticker: waving cat]`.
- The stickers were drawn for Quark and ship under the repository's license (MIT No Attribution), listed in the
  app's software bill of materials. Animated stickers, stickers made from your own photos, and downloading more packs
  are not part of this.

---

### JN-CHAT-058: Get an alert for a new message, and quiet a channel

**Preconditions:** `carol` and `dave` are **Members** of `family` and `garden`. `carol` is signed in on an iPhone or
Android phone that has not yet allowed Quark to show alerts.

**Steps:**

1. As `carol`, open Chat on the phone. On **Get chat alerts on this device?**, tap **Allow alerts**, then allow them
   when the phone asks.
2. Open Files. As `dave`, send `Dinner at 7` in `family`.
3. As `carol`, tap the alert.
4. With `family` on screen, as `dave`, send another message there.
5. As `carol`, open the `family` header's settings and choose **Muted** under **Alerts**, then open Files. As
   `dave`, send a message in `family` and one in `garden`.
6. As `carol`, turn on **Settings > Notifications > Chat alerts > Do Not Disturb**. As `dave`, send a message in
   `garden`.
7. Turn **Do Not Disturb** off. In the `family` header's settings choose **Mentions only**, then open Files. As
   `dave`, send `Dinner at 7` in `family`, then `@carol are you in?`.
8. Close the app fully. As `dave`, send a message in `garden`.

**Expected result:**

- In step 1 the question on an iPhone says that alerts arrive even when the app is closed. On Android it says they can
  be 15 minutes late or more while the app is closed, and to turn on **Instant chat alerts** in Settings to get them
  right away.
- In step 2 the phone shows **New message in #family**. `Dinner at 7` is nowhere in the alert.
- In step 3 the app opens on `family`.
- In step 4 there is no alert: the channel is on screen.
- In step 5 the menu lists **All messages**, **Mentions only** (with a note that closed-app alerts stay off because
  messages are end-to-end encrypted) and **Muted** under **Alerts**, with the one in force ticked. Only `garden` alerts. `family` still counts its unread
  message in the channel list, but lights no dot on **Chat** in the drawer; `garden`'s message does.
- In step 6 there is no alert. The settings section says that alerts arrive even when Quark is closed on an iPhone, and
  that they can be late while it is closed on Android.
- In step 7 only the second message alerts: **You were mentioned in #family**, and none of its text.
- In step 8 an iPhone alerts within moments. It shows **New message in #garden**, or **Quark** with **New
  activity** when it can't reach the Quark. Android alerts at its next background check, which can take 15 minutes or
  more, or right away with **Instant chat alerts** on.

**Notes:**

- While the app is open, the alert comes from the app itself, off the events socket it already holds open. A phone soon
  pauses an app in the background, iOS within seconds, and a paused app is alerted the way a closed one is.
- A closed iPhone app is woken by a push through the relay and Apple, which carries no message, sender, channel or Quark
  address (#5526). The phone then asks the Quark for the channel's name. The phone registers for that push as soon as
  notifications are allowed, in the app or in iOS Settings.
- On Android nothing goes through Google or a relay. The phone checks for unread messages in the background, at most
  every 15 minutes (#5524). **Settings > Notifications > Instant chat alerts** keeps the connection open instead, behind
  a quiet status icon (#5525).
- **Settings > Notifications > Chat alerts > Hide names** makes every alert say only **You have chat updates**, on all
  the account's phones (`chatAlertsHideNames`).
- A direct message's alert names the other people in place of a channel. It offers only **All messages** and
  **Muted**.
- At **Mentions only** the phone opens each new message itself to look for the mention, and the Quark is not told what
  it found. When the phone can't open it, because chat is locked or the channel's key has not arrived, there is no
  alert, and the unread count still shows the message. A check that runs while the app is closed is always such a case.
  At the other levels no message is opened to alert.
- `@everyone` counts as a mention from someone allowed to use it. Editing a message to add a mention raises no alert,
  and Muted and Do Not Disturb silence mentions too.
- Each channel has one alert: a newer message replaces it. The account's own messages, messages it already read on
  another device, and replies in side conversations it is not part of raise none.
- Levels and Do Not Disturb belong to the account (`mutedChatChannels`, `mentionsOnlyChatChannels` and
  `chatDoNotDisturb` in `PUT /settings/me`), so they hold on every phone it signs in on. The phone's permission is each phone's own.
- **Not now** in step 1 is remembered on that phone; **Allow alerts on this device** in the same settings section asks
  again. When the phone refuses, the section says to allow notifications in the phone's settings.
- The Mac app alerts the same way (#5901): with Quark open but behind another window, a message in any channel alerts, and
  clicking the alert brings Quark to the front on that conversation. Installed from the App Store, it also alerts after
  Quark is quit: clicking that alert starts Quark on the conversation. Muted, **Mentions only**, Do Not Disturb and quiet
  hours hold there as on an iPhone, and signing out ends it.
- The web, Linux and Windows apps show no alerts, and leave out both the settings section and the menu item.
- Keys: `chat_alerts_ask_confirm`, `chat_alerts_ask_cancel`, `chat_channel_alerts_all`,
  `chat_channel_alerts_mentions`, `chat_channel_alerts_muted`, `settings_chat_do_not_disturb`,
  `settings_chat_alerts_allow`.

---

### JN-CHAT-059: Send messages while offline and reconnect

**Preconditions:** Signed in on the phone or desktop app with `family` open (JN-CHAT-001). The device has already
opened `family`, so it holds the channel's key.

**Steps:**

1. Disconnect the device from the Quark (for example, turn on airplane mode or leave home Wi-Fi without remote access).
2. Type `Picking up milk` and tap send, then type `Need anything else?` and tap send.
3. Tap **Copy to draft** on `Need anything else?`, edit it to `Need bread or anything else?`, and send it again.
4. Close the app completely, then open it again and return to `family` while still offline.
5. Reconnect to the Quark.

**Expected result:**

- In step 1 a subtle banner above the channel reads "Can't reach your Quark. Messages you send will wait until you
  reconnect." with **Try again**.
- In step 2 the composer clears only after each message is saved safely on the device. Neither message appears in the
  sent timeline yet; instead each sits above the composer reading **Waiting to send** with **Copy to draft** and
  **Discard**.
- In step 3 `Need anything else?` leaves the outbox and returns to the composer so it can be edited before sending;
  sending places `Need bread or anything else?` back in the outbox in order after `Picking up milk`.
- In step 4 both queued messages are still there, reading **Waiting to send** — closing the app did not drop them.
- In step 5 the offline banner clears and both messages flush in compose order (`Picking up milk`, then
  `Need bread or anything else?`). Each lands once in the channel, with no duplicates even if a response drops
  mid-send.

**Edge cases:**

- Switching to another channel or leaving Chat while messages are waiting or sending lets them keep flushing; they
  never fail just because another channel is on screen.
- If one queued message hits a permanent refusal (for example, lost permission or channel removed), it switches to a
  warning row with a plain sentence and **Retry**, **Copy to draft**, and **Discard**, while later valid messages in
  the channel still go out. A temporary error (no connection, server busy, or slow mode) holds the channel's queue in
  order so later messages never overtake an earlier one.
- A message that waits more than 7 days unconfirmed moves to failed ("This message waited too long to send.") instead
  of firing unexpectedly into an older conversation; tapping **Retry** sends it deliberately.
- In the web app, queued messages live in `sessionStorage` and survive reloading the tab while it stays open; the
  banner notes that they send as long as the tab stays open.
- Signing out or removing the Quark from Backend hosts deletes the outbox key first and wipes the encrypted outbox
  file.

**Notes:**

- Outbox messages are encrypted under the channel's key at compose time and stored inside an authenticated per-file
  envelope sealed with a key derived from both the device keystore and the unlocked chat identity, so plaintext never
  sits on disk ([`docs/design/chat-offline.md`](../design/chat-offline.md)).
- Keys: `chat_outbox_offline_banner`, `chat_outbox_offline_pending`,
  `chat_outbox_offline_try_again`, `chat_outbox_delivery_mark_<id>`,
  `chat_outbox_delivery_tap_<id>`, `chat_outbox_row_<id>`,
  `chat_outbox_queued_<id>`, `chat_outbox_sending_<id>`,
  `chat_outbox_sent_<id>`, `chat_outbox_failed_<id>`,
  `chat_outbox_paused_<id>`, `chat_outbox_tap_retry_<id>`,
  `chat_outbox_progress_<id>`, `chat_outbox_attachment_<attachmentId>`,
  `chat_outbox_retry_<id>`, `chat_outbox_edit_<id>`, `chat_outbox_draft_<id>`,
  `chat_outbox_cancel_<id>`, `chat_outbox_discard_<id>`.

---

### JN-CHAT-060: Queue attachments while offline, edit or cancel while waiting, and read delivery marks

**Preconditions:** Signed in on the phone or desktop app with `family` open (JN-CHAT-001) and `attach_files` permission. The device holds the channel's key.

**Steps:**

1. Disconnect the device from the Quark.
2. Attach a photo (`beach.jpg`), type `Sunny afternoon`, and tap send.
3. Type a second message `Bringing snacks` and tap send.
4. Tap **Edit** on the waiting photo row, change the caption to `Sunny afternoon at the pier`, and save.
5. Tap **Cancel** on `Bringing snacks`.
6. Reconnect to the Quark (and simulate a brief drop mid-upload or closing the app before the upload finishes, then reconnecting again).

**Expected result:**

- In step 1 a clear offline banner appears across Chat reading "Can't reach your Quark. Messages you send will wait until you reconnect." with **Try again**, and once messages are queued it also shows the waiting count (for example, `2 waiting to send`).
- In step 2 the device checks the 4 GB attachment size limit and available free disk space, encrypts `beach.jpg` under a fresh per-file key, copies the sealed ciphertext into app storage, and clears the composer. The row above the composer shows `beach.jpg`, its size, the caption, and the delivery mark **Waiting to send** with **Edit** and **Cancel**.
- In step 4 the waiting row updates in place to `Sunny afternoon at the pier` without losing its queue position or staged attachment.
- In step 5 `Bringing snacks` leaves the outbox immediately and is never sent.
- In step 6 the upload starts (showing determinate upload progress and allowing **Cancel** until the message posts), resumes cleanly after an interruption or restart without duplicating the attachment or message, deletes the staged copy from app storage once stored, and the stored message in the timeline carries the plain-word delivery mark **Sent** (or **Written 2:14 PM · Sent 3:02 PM** when delayed by more than a minute).

**Edge cases:**

- If the device is low on free disk space or the file exceeds the attachment size limit (4 GB on native, or 2 MB in a browser's `sessionStorage`), queuing is refused before anything is written and the composer keeps the staged file and caption with a plain-language reason.
- If a staged attachment file is removed from device storage before flushing, that entry fails cleanly ("The attached file is no longer on this device.") without blocking later queued messages in the channel.
- If a send fails permanently with a retryable error, its row shows **"Couldn't send. Tap to try again"**; tapping the row (or **Retry**) re-queues it.
- Canceling while an attachment is uploading aborts before the message is posted and deletes the staged attachment copy from app storage.

**Notes:**

- Attachments copied to app storage are always stored as sealed per-file ciphertext (never plaintext on disk) under `<ApplicationSupport>/chat/<host-hash>/<userId>/attachments/<attachmentId>.bin`, and are wiped alongside `outbox.bin` on sign-out or host removal ([`docs/design/chat-offline.md`](../design/chat-offline.md)).
- Keys: `chat_outbox_offline_banner`, `chat_outbox_offline_pending`,
  `chat_outbox_delivery_mark_<id>`, `chat_outbox_delivery_tap_<id>`,
  `chat_outbox_attachment_<attachmentId>`, `chat_outbox_progress_<id>`,
  `chat_outbox_edit_<id>`, `chat_outbox_cancel_<id>`,
  `chat_outbox_tap_retry_<id>`.

---

### JN-CHAT-061: Add an emoji of your own

**Preconditions:** `carol` is a **Member** of `family` and not an admin. Her device has a photo of the dog, 4 MB and
taken with location on. The Quark has an emoji called `:grandma:`.

**Steps:**

1. As `carol`, tap the **Emoji** button in the composer, then **Add emoji** under **Custom**.
2. Tap **Choose a picture** and pick the photo.
3. Type `tada`, then `grandma`, then `d` as the name.
4. Type `Our Dog`, then tap **Add**.
5. Try to add a picture larger than 10 MB, and a file that isn't a picture.

**Expected result:**

- In step 1 the dialog says `Your Quark can see the picture and its name, and so can everyone who uses Chat on it. It
  can't see which messages use it.`
- In step 2 the dialog shows the picture at the size it has in a message.
- In step 3 each name is refused with its reason and **Add** stays off: `:tada:` is a built-in emoji, the household
  already has `grandma`, and one letter is too short.
- In step 4 the name turns into `our-dog` as it is typed. The dialog closes and `our-dog` is under **Custom** in the
  picker, for everyone with Chat, without a reload.
- In step 5 the dialog stays open and says why. The one over 10 MB is not sent.

**Notes:**

- Anyone with Chat can add one. The Quark holds up to 200 and says so when it is full.
- The Quark shrinks the picture and drops its location. An animated picture becomes a still.
- A Quark that predates this has no **Custom** group and shows no error.
- Keys: `message_composer_emoji`, `household_emoji_add`, `add_emoji_pick`, `add_emoji_name`, `add_emoji_submit`,
  `add_emoji_cancel`.

---

### JN-CHAT-062: Use a custom emoji in a message

**Preconditions:** `carol` and `dave` are **Members** of `family`. The household has `:our-dog:` (JN-CHAT-061).

**Steps:**

1. As `carol`, tap **Emoji** and pick `our-dog` under **Custom**. Type ` is home` after it and send.
2. Type `:our` and pick `our-dog` from the suggestions. Send it alone.
3. Send `` `:our-dog:` `` and `:no-such-dog:`.
4. As `dave`, on a desktop, select the first message with the mouse and copy it. Then use **Copy text** in its menu.
5. As `dave`, read the first message with a screen reader.
6. As `dave`, open **Add reaction** on it, then **More emoji**, and pick `our-dog` under **Custom**.
7. As `dave`, switch to a different Quark whose household also uses `:our-dog:` in chat, for another picture.

**Expected result:**

- In step 1 the field holds `:our-dog:` and the message shows the picture in the line of text, for everyone.
- In step 2 the picture is drawn large, as one to three emoji alone are (JN-CHAT-054).
- In step 3 both stay text: code is never drawn as emoji, and nobody has added `:no-such-dog:`.
- In step 4 both copies hold `:our-dog: is home`.
- In step 5 the emoji is read as its name, `our-dog`.
- In step 6 both see the picture and `1` under the message, and a screen reader reads `our-dog 1`. A tap on it adds or
  takes back a reaction, as with any other (JN-CHAT-016).
- In step 7 each Quark's chat shows that Quark's own picture.

**Notes:**

- The message holds only `:our-dog:`, inside its ciphertext. The app downloads every custom emoji when Chat opens
  and after each change, and never asks the Quark for one because a message, a reaction, the picker or a suggestion
  shows it. That request would tell the Quark which emoji the message holds ([`docs/chat-security.md`](../chat-security.md)).
- Until the pictures have arrived, and when offline from the start, names show as text.
- The channel list's previews, quotes, search results, saved messages, the list of side conversations, waiting
  messages and the bar over the composer draw the picture too, and none of them asks the Quark for it. They draw it
  even where the message had it as code. A side conversation's title on a phone shows `:our-dog:` as text.
- The picker for a reaction has **Add emoji** too, in a side conversation as well. It stays open, and the new emoji is
  in it to react with. **Remove** is only in the composer's.
- An app from before custom emoji shows the reaction as `:our-dog:`.
- Keys: `message_react_composer_:<name>:` in the picker, `message_react_<messageId>_:<name>:` in a reaction's,
  `message_reaction_<messageId>_:<name>:` on the reaction, `emoji_suggestion_<name>` in the suggestions.

---

### JN-CHAT-063: Remove a custom emoji

**Preconditions:** `ada` is an admin and in `family`. `carol` is not an admin. Messages in `family` use `:our-dog:`.

**Steps:**

1. As `carol`, open the emoji picker.
2. As `ada`, open the emoji picker, tap **Remove** under **Custom**, then tap `our-dog`.
3. Tap **Cancel**, then tap `our-dog` again and tap **Remove**.
4. As `carol`, look at the messages, then add a different picture as `our-dog`.

**Expected result:**

- In step 1 `carol` sees **Add emoji** and no **Remove**.
- In step 2 a dialog says that messages and reactions using it will show `:our-dog:` as text, and that if someone later
  adds another picture with this name, those old messages and reactions will show the new picture.
- In step 3 **Cancel** changes nothing. **Remove** takes it out of the picker for everyone, without a reload.
- In step 4 the messages, and any reactions with it, show `:our-dog:` as text, then the new picture once it is added.

**Notes:**

- Keys: `household_emoji_remove` to start and stop removing, `household_emoji_remove_<name>`, `remove_emoji_confirm`.

---

### JN-CHAT-064: Choose a chat nickname

**Preconditions:** `ada` and `bob` are in `general`, and share a direct message. Each has Chat open on their own
device. `whispers` is an anonymous channel both are in. `bob` has posted in all three.

**Steps:**

1. As `bob`, open **Settings** › **Apps and notifications** and tap **Choose a nickname** under **Chat nickname**.
2. Type `Ada` and tap **Save**.
3. Type `Bobby Lee` instead and tap **Save**.
4. As `ada`, look at `general`, its member list, and the direct message.
5. As `ada`, type `lunch @bobby` in `general`, tap the suggestion, and send.
6. As `ada`, open `whispers`.
7. As `bob`, in `general`'s member list, open the menu on his own row, tap **Change your nickname**, empty the field
   and tap **Save**.

**Expected result:**

- In step 1 the section says where a nickname shows and that it is stored on the Quark unencrypted.
- In step 2 the dialog stays open and says that name is already in use, since it is `ada`'s username.
- In step 3 the dialog closes and the section shows `Bobby Lee`.
- In step 4, without a reload, `ada` sees `Bobby Lee` on `bob`'s messages, old ones included, on quotes of them, in
  the direct message's name, and when `bob` types. The member list shows `Bobby Lee` with `bob` under it.
- In step 5 the suggestion reads `@Bobby Lee`, with `bob` beside it, and the message shows `lunch @Bobby Lee`. It
  stands out for `bob`, as any mention of him does.
- In step 6 `bob` still goes by his alias, and nothing there shows `Bobby Lee`, not even to an admin.
- In step 7 the dialog is the one Settings opens, and everyone sees `bob` again.

**Notes:**

- A nickname has up to 32 letters, numbers, spaces, and `.`, `'`, `-` and `_`. It can't be anyone else's username or
  nickname, ignoring case, or a word chat uses, such as `everyone`. An alias somebody goes by in an anonymous channel
  is refused with the same words, which don't say whose the name is
  ([`docs/chat-security.md`](../chat-security.md)).
- A person's own username is allowed, so `bob` can go by `Bob`.
- Settings and the member list's menu, which reads **Choose a nickname** until there is one, set the same nickname. An
  anonymous channel's member list doesn't offer it. Key: `member_edit_nickname_<id>`.
- Nobody can create an account whose username is somebody's nickname.
- A search finds a mention by `@nickname` once the whole nickname is typed.
- Picking who to message shows `Bobby Lee (bob)`. A chat alert for a direct message names the person by nickname.
- The safety number and the warning that somebody's identity key changed always say the username. So does the sheet
  that adds and removes a channel's members, which every kind of sharing uses.
- Keys: `settings_chat_nickname`, then `name_dialog_field` and `name_dialog_submit`.

---

### JN-CHAT-065: Clear someone's nickname as an admin

**Preconditions:** `ada` is an admin and `carol` is not. `bob`'s nickname is `Bobby Lee` (JN-CHAT-064). All are in
`general`.

**Steps:**

1. As `carol`, open `general`'s member list and look at `bob`'s row.
2. As `ada`, open the menu on `bob`'s row, then **Clear nickname**, and tap **Clear**.

**Expected result:**

- In step 1 there is no **Clear nickname**.
- In step 2 a dialog says `bob` goes by their username until they choose another nickname. After **Clear**, everyone
  sees `bob`, without a reload.

**Notes:**

- An admin can't choose a nickname for anyone else, and `bob` can choose another one, or the same one, at any time.
- On a row with the menu, **Remove** is in it.
- An anonymous channel's member list never offers it, since it shows no nickname.
- Keys: `member_more_<id>`, `member_clear_nickname_<id>`, `clear_nickname_confirm`.

---

### JN-CHAT-066: Label yourself in a chat

**Preconditions:** `ada` is an admin. `ada`, `bob` and `carol` are in `family` and `garden`, and have them open on
their own devices. `bob` has posted in both. `whispers` is an anonymous channel `bob` is in.

**Steps:**

1. As `bob`, open `family`'s member list, open the menu on his own row, and tap **Add a label**.
2. Type `Treasurer` and tap **Save**.
3. As `carol`, look at `family`, then `garden`.
4. As `bob`, open `whispers`' member list.
5. As `ada`, in `family`'s member list, open the menu on `bob`'s row, tap **Clear label**, then **Clear**.

**Expected result:**

- In step 1 the dialog, once something is typed, says that everyone in the chat sees the label and that it is stored
  unencrypted.
- In step 3, without a reload, `Treasurer` is in a thin outline after `bob`'s name on his messages in `family`, and
  under his name in its member list. `garden` shows no label. `carol` has no menu for `bob`'s label.
- In step 4 there is no menu to add a label.
- In step 5 the label goes for everyone.

**Notes:**

- A label has up to 32 characters, may hold emoji, and can be the same as somebody else's. It gives no permission.
  Saving it empty takes it away.
- It works the same in a direct message, side conversations included.
- An admin can clear a label and never write one. The label stays stored if its owner leaves the channel, and shows
  again if they come back ([`docs/chat-security.md`](../chat-security.md)).
- Keys: `member_more_<id>`, `member_edit_label_<id>`, `member_clear_label_<id>`, `clear_label_confirm`.

### JN-CHAT-067: Read chat while offline

**Preconditions:** Signed in on the phone or desktop app. `carol` has opened `family` while connected, and it has
messages from `bob`. She has never opened `garden` on this device.

**Steps:**

1. Close the app, disconnect the device from the Quark (airplane mode, or away from home with no remote access), and
   open the app again.
2. Open Chat, then `family`.
3. Scroll up to the oldest message shown.
4. Open `garden`.
5. While `carol` is away, `bob` edits one of his messages in `family`, deletes another and posts a new one.
6. Reconnect, or tap **Try again**.

**Expected result:**

- In step 2 the channel list shows as it last was, and `family` shows its most recent messages, up to 500, readable,
  with who wrote them. A banner reads "Can't reach your Quark. Showing messages saved on this device. Messages you
  send will wait until you reconnect." with **Try again**. Nobody shows as online.
- In step 3 the top of the list says the Quark can't be reached and offers a retry, rather than loading forever.
- In step 4 `garden` shows no messages and says the Quark can't be reached: nothing was saved for it.
- In step 6 the banner goes. `family` shows `bob`'s edit, the deleted message as deleted, and his new message, without
  leaving the channel.

**Notes:**

- A message typed while offline waits and sends on reconnecting (JN-CHAT-059).
- Editing, deleting and reacting need the Quark and fail with the usual "not connected" message while offline.
- Signing out removes everything saved for the account from the device, as does removing the Quark from the app.
  Leaving a channel removes what was saved of it.
- Side conversations are not saved yet: opening one offline says the Quark can't be reached.
- The web app saves nothing: offline, a browser tab shows only the messages it had already loaded.
- After more than 500 new messages, the channel opens at its newest messages and older ones load on scrolling up.
- Messages past a channel's auto-delete period are not shown offline.

---

### JN-CHAT-068: Pin standing facts in a channel and jump back to them

**Preconditions:** `bob` owns `family`, `carol` is a **Member**, and `dave` is a read-only **Viewer**. `bob` posted
`Guest Wi-Fi: cabin-guest / cedar-brook-42` far back in `family`'s history and, more recently, `Gate code: 4819`.

**Steps:**

1. As `carol`, open the menu on `bob`'s gate code message and choose **Pin message**; scroll up to the Wi-Fi message
   and choose **Pin message** on it too.
2. Scroll back to the bottom of `family`, tap **Pinned messages** (badged `2`) in the channel header, and tap the
   Wi-Fi entry.
3. As `dave` (read-only **Viewer**), open a message's menu in `family`, then tap **Pinned messages** in the header.
4. Add a new member `erin` to `family` while every key holder is offline, open `family` as `erin`, and tap **Pinned
   messages**; then bring `bob` online so `erin` receives the channel key.
5. As `bob`, delete the gate code message for everyone.
6. As `carol`, open **Pinned messages** and tap the unpin button on the Wi-Fi message (or choose **Unpin message**
   from its message menu).

**Expected result:**

- In step 1 both messages gain a **Pinned** mark in the timeline, their menu item changes to **Unpin message**, and
  the channel header's **Pinned messages** button shows a `2` badge for everyone in `family` without a reload.
- In step 2 a sheet titled **Pinned messages** lists both pins, most recently pinned first, each showing its author,
  date, decrypted preview, and `Pinned by carol`. Tapping the Wi-Fi row closes the sheet, loads older pages as needed,
  scrolls the original message into view, and tints it briefly.
- In step 3 `dave`'s message menu has no **Pin message** / **Unpin message**, and **Pinned messages** lists the channel's
  pins read-only with no unpin buttons.
- In step 4 `erin` sees the pinned rows reading `Waiting for the channel key`; as soon as `bob`'s app grants the key,
  the rows decrypt in place without reloading.
- In step 5 the deleted gate code message disappears from everyone's **Pinned messages** list at once and frees its
  slot toward the 25-pin cap.
- In step 6 the Wi-Fi message leaves the pin list and the empty state reads **No pinned messages yet** — *Pin Wi-Fi
  details, codes, or standing household notes to keep them one tap away.*

**Edge cases:**

- Each channel holds up to 25 pinned messages. At `25 / 25`, the sheet shows a notice (`This channel has 25 pinned
  messages (the maximum). Unpin one to add another.`), and trying to pin a 26th message shows `This channel already
  has 25 pinned messages. Unpin one to add another.` until one is unpinned or deleted.
- On a channel with **Hide history from new members** on (JN-CHAT-047), pins sealed before a newcomer joined are
  withheld from that newcomer.
- In an anonymous channel (JN-CHAT-035), `Pinned by` names the pinner's alias rather than their account.

**Notes:**

- The Quark stores only which message is pinned, who pinned it, and when — never plaintext
  ([`docs/chat-security.md`](../chat-security.md)).
- Keys: `chat_channel_pins`, `chat_channel_pins_badge`, `message_pin_<id>`, `message_pinned_<id>`, `pinned_row_<id>`,
  `pinned_unpin_<id>`, `pinned_list_count`, `pinned_list_capacity_notice`, `pinned_list_empty`.

---

### JN-CHAT-069: Schedule a chat message to deliver later

**Preconditions:** Signed in with `family` open (JN-CHAT-001) and `send_messages` permission. The device holds the channel's key.

**Steps:**

1. Type `Don't forget your keys` in the composer and tap **Deliver later** (the schedule button beside Send, or in **More** on a phone).
2. In the **Deliver later** sheet, review the household presets (**In 1 hour**, **Tonight at 20:00** when before 20:00, **Tomorrow morning at 08:00**) and tap **Pick date and time…**.
3. Pick a time earlier today (in the past), then pick a future date and time (or tap **Tomorrow morning at 08:00**).
4. Above the composer, inspect the scheduled outbox row, tap **Edit**, update the text to `Don't forget your keys and lunch`, and save.
5. Schedule a second message, then tap **Send now** on the first scheduled row and **Cancel** on the second.
6. Schedule a third message for `21:00`, take the device offline until `07:10` the next morning, and reconnect.

**Expected result:**

- In step 1 the **Deliver later** sheet notes that the message stays on this device until it sends and the Quark never sees it early. Dismissing the sheet leaves the draft untouched in the composer.
- In step 3 choosing a past time shows `Pick a time in the future.` and keeps **Schedule** disabled; confirming a future time seals the message under the channel key into the encrypted on-device outbox, clears the composer, and sends nothing to the Quark yet.
- In step 4 the row above the composer shows `Scheduled for tomorrow, 08:00` with **Send now**, **Edit**, **Copy to draft**, and **Cancel**, and editing updates the sealed draft in place without sending early or blocking immediate messages in the channel.
- In step 5 **Send now** clears the scheduled wait and delivers the first message right away; **Cancel** deletes the second from the outbox without sending it.
- In step 6 when the device reconnects at `07:10`, the overdue scheduled message flushes automatically and carries its original scheduled time inside the end-to-end encrypted payload so channel readers see `Scheduled 21:00 · Sent 07:10`, while the Quark sees only ciphertext and the `07:10` send time.

**Notes:**

- Scheduled messages live strictly on the sender's device inside `outbox.bin` (or `sessionStorage` while the browser tab stays open on web) until delivery time ([`docs/chat-security.md`](../chat-security.md)).
- Keys: `message_composer_deliver_later`, `chat_schedule_subtitle`, `chat_schedule_preset_<id>`, `chat_schedule_custom_toggle`, `chat_schedule_custom_date`, `chat_schedule_custom_time`, `chat_schedule_custom_submit`, `chat_schedule_error`, `chat_outbox_scheduled_<id>`, `chat_outbox_send_now_<id>`.

---

### JN-CHAT-070: Ask to be brought back to a chat message

**Preconditions:** Signed in with `family` open (JN-CHAT-001) and at least one message on screen.

**Steps:**

1. Open the menu on a message and choose **Remind me…**.
2. In the **Remind me** sheet, pick **In 30 minutes** (or **In 2 hours**, **Tonight at 20:00**, **Tomorrow morning at 08:00**, or **Pick date and time…**).
3. Open the same message's menu again while the reminder is waiting.
4. Wait until the reminder time arrives (or open the phone's local notification when Quark is in the background).
5. On the due-reminder banner at the top of Chat, tap **Open message** (or **Dismiss** on another reminder).

**Expected result:**

- In step 2 the reminder is saved locally on this device for the active Quark and account, storing only `(id, channelId, messageId, remindAt, createdAt)` with zero message text. On iOS and Android, the phone schedules a local alert with generic privacy-preserving copy (`Chat reminder` / `Open Quark to view the message you asked to come back to`) and no sender, channel, or message text on the lock screen.
- In step 3 the message's menu shows **Cancel reminder**; choosing it removes the reminder and cancels the phone's scheduled alert.
- In step 4 when the reminder comes due while Quark is open (on phone, desktop, or web), a calm banner appears at the top of Chat reading `You asked to come back to a message in #family.` with **Open message** and **Dismiss**.
- In step 5 tapping **Open message** (or tapping the phone notification, which deep-links to `/chat?channel=<channelId>&message=<messageId>`) opens `#family`, scrolls directly to that message (loading older history if needed), highlights it, and clears the reminder.

**Notes:**

- Reminders are scoped strictly per `(normalizedHost, accountId)` on the device and are wiped (with any scheduled local alerts canceled) on sign-out or when removing the Quark ([`docs/chat-security.md`](../chat-security.md)).
- Keys: `message_remind_<id>`, `chat_due_reminder_banner`, `chat_due_reminder_open`, `chat_due_reminder_dismiss`.

---

### JN-CHAT-071: Organize channels into collapsible household areas

**Preconditions:** Signed in as an admin or a member holding `manage_channel` on at least one channel (JN-CHAT-001), with channels `#school` and `#bills` created, and a second household member `carol` who is a reader in `#school` and holds no channel-management permission.

**Steps:**

1. In the channel list header, tap **Manage areas**, then tap **New area** and create `Home`, `Kids`, and `Projects`.
2. In **Household areas**, move `Kids` above `Home`, rename `Kids` to `School & Kids`, and close the sheet.
3. Open `#school`, choose **Edit name and topic**, set **Area** to `School & Kids`, and save; put `#bills` into `Home` the same way.
4. Check `carol`'s channel list, tap the `School & Kids` header to collapse it while `#school` has unread messages, and reload or reopen Chat as `carol`.
5. Back as the manager, open **Manage areas**, tap **Delete** on `Home`, read the confirmation, and confirm.

**Expected result:**

- In steps 1–2 the areas appear in the manager's sidebar in the chosen order (`School & Kids`, `Home`, `Projects`), including the empty `Projects` area so channels can be moved into it, while `general` always stays ungrouped at the top (`general` and direct messages never offer an **Area** field).
- In step 3 `#school` moves under `School & Kids` and `#bills` moves under `Home`; `chat_areas_changed` updates connected sessions live without granting access to any private channel inside an area.
- In step 4 `carol` sees `general` and `School & Kids` (with `#school`), and never sees `Home` (where she is in no channel), `Projects` (empty), or **Manage areas**. Collapsing `School & Kids` folds `#school` away for `carol` alone, keeps an unread/mention pill on the collapsed header for non-muted channels inside it, and remembers her collapsed state on this device for that Quark and account.
- In step 5 the confirmation explains `Channels in this area are not deleted; they move back to the main list.` Confirming removes `Home` and returns `#bills` intact to the ungrouped list at the top.

**Notes:**

- Area names and channel-to-area grouping are server-visible metadata, like channel names today ([`docs/chat-security.md`](../chat-security.md)).
- Keys: `chat_manage_areas`, `chat_area_header_<id>`, `chat_area_unread_<id>`, `chat_area_mention_<id>`, `chat_areas_create`, `chat_area_manage_row_<id>`, `chat_area_move_up_<id>`, `chat_area_move_down_<id>`, `chat_area_rename_<id>`, `chat_area_delete_<id>`, `delete_chat_area_confirm`, `channel_dialog_area`.

---

### JN-CHAT-072: Attach standing household resources to a channel and open them with live permission checks

**Preconditions:** `ada` owns `family`, `carol` is a **Member** who shares the `/files` folder `Household` and the `.qsheet` spreadsheet `Household/Budget 2026.qsheet` with `ada`, and `dave` is a read-only **Viewer** in `family` who was not shared `ada`'s private document `users/ada/Taxes.qdoc`.

**Steps:**

1. As `ada`, open `family`, tap **Channel resources** in the channel header, and tap **Attach resource**.
2. Browse **Files**, pick `Household/Budget 2026.qsheet`, then attach `users/ada/Taxes.qdoc` and switch to **Photo albums** to attach a shared album.
3. Export a poll in `family` to Quark as a `.qsheet`, and tap **Add to resources** on the export snack bar.
4. As `carol`, open `family`, tap **Channel resources** (badged with the count), and tap `Budget 2026`.
5. As `dave`, open **Channel resources** in `family` and tap `Taxes`.
6. Add a new member `erin` to `family` while every key holder is offline, open **Channel resources** as `erin`, then bring `ada` online so `erin` receives the channel key.
7. As `ada`, open **Channel resources** and tap **Remove from channel** on `Taxes`.

**Expected result:**

- In step 1 the empty state reads **No channel resources yet** — *Attach household docs, sheets, folders, or photo albums to keep them one tap away.*, and managers see **Attach resource** plus the note *Removing a resource takes it off this channel without changing the file or album.*
- In steps 2–3 each reference (`kind`, path or album id, and title) is encrypted on the device under `family`'s active channel key and signed with `ada`'s signing key before upload; the channel header's **Channel resources** button updates its count badge live across open devices.
- In step 4 `carol` sees no **Attach resource** or remove buttons (those require `manage_channel`); tapping `Budget 2026` verifies her live access, closes the sheet, and opens `/sheets` on `Household/Budget 2026.qsheet`. Closing the spreadsheet uncovers the channel as it was; a message that arrived meanwhile counts as unread until then (#5728).
- In step 5 `dave`'s open-time check against Files returns 403/404, marks `Taxes` with *Unavailable — you don't have access or it was moved*, and shows *This item isn't available to your account, or it was moved.* without revealing `users/ada/Taxes.qdoc` or its contents.
- In step 6 `erin` sees `Waiting for the channel key` on each row until `ada`'s app grants the key, after which the titles decrypt in place without reloading.
- In step 7 `Taxes` leaves `family`'s resource list while `users/ada/Taxes.qdoc` in Files remains untouched.

**Notes:**

- Each channel holds up to 25 standing resources (`409` when full). The Quark stores zero plaintext paths, album ids, or titles in `chat_channel_resources`, and attaching an item never grants Files or Photos permissions ([`docs/chat-security.md`](../chat-security.md)).
- Keys: `chat_channel_resources`, `chat_channel_resources_badge`, `channel_resources_attach`, `channel_resources_empty`, `channel_resources_count`, `channel_resources_capacity_notice`, `channel_resources_footer_hint`, `channel_resource_row_<id>`, `channel_resource_remove_<id>`, `channel_resource_unavailable_<id>`, `attach_resource_tab_files`, `attach_resource_tab_albums`.

---

### JN-CHAT-073: Receive labeled local system notices from the Quark and configure notice categories

**Preconditions:** `ada` is a household admin, `carol` is a non-admin **Member** of `general` and not a member of a private channel `#ops`, and both have Chat open (JN-CHAT-001).

**Steps:**

1. As `ada`, open `general`, tap **System notices** in the channel header (or under **Channel settings** on a narrow screen), and tap **Notice settings**.
2. Turn on **Post local Quark notices in chat**, leave **Target channel** on `# general (default)`, turn off **Sharing**, leaving **Backups**, **Updates**, and **Calendar** on, and tap **Save**.
3. Run a snapshot backup to completion on the Quark, and update a public share link in Files.
4. Watch `general` on `carol`'s open app, tap the latest-notice banner above the messages, and inspect the notice list.
5. As `ada`, open **Notice settings** again, switch **Target channel** to private `#ops`, save, and trigger a staged system update check.

**Expected result:**

- In steps 1–2 `ada` sees **Notice settings** while `carol` does not. Direct messages and anonymous channels never appear as target channel options and never offer system notices.
- In step 3 the completed snapshot backup posts one local system notice to `general` and announces `chat_system_notice` to `general`'s readers; the public share link change posts nothing because **Sharing** is turned off. Repeated identical events within 15 minutes are deduplicated, and a channel never receives more than 20 system notices in an hour.
- In step 4 `carol` sees a subtle latest-notice banner above the timeline reading `Snapshot backup completed…` with `System notice · Not end-to-end encrypted`. Tapping the banner opens **System notices**, where each notice card shows its category icon (`Backups`, `Updates`, `Sharing`, or `Calendar`), summary, timestamp, and `System notice · Not end-to-end encrypted`, visually distinct from member chat bubbles.
- In step 5 the staged update notice lands only in `#ops` and reaches only accounts holding `read_messages` on `#ops`; `carol` hears nothing and does not learn `#ops`'s name.

**Notes:**

- Local system notices live in `chat_system_notices` outside `chat_messages`, have no inbound webhook or external HTTP POST route, never carry private file paths, share tokens, passwords, or private calendar titles, and are swept after 90 days (or sooner when the channel's `retentionDays` is shorter) ([`docs/chat-security.md`](../chat-security.md)).
- Keys: `chat_channel_notices`, `chat_channel_notices_badge`, `chat_system_notice_banner`, `chat_system_notice_banner_badge`, `chat_system_notice_banner_dismiss`, `chat_system_notices_settings`, `chat_system_notices_info`, `chat_system_notices_empty`, `chat_system_notices_load_older`, `system_notice_row_<id>`, `system_notice_badge_<id>`, `chat_notice_settings_enabled`, `chat_notice_settings_channel`, `chat_notice_settings_category_backup`, `chat_notice_settings_category_updates`, `chat_notice_settings_category_sharing`, `chat_notice_settings_category_calendar`, `chat_notice_settings_save`, `chat_notice_settings_cancel`.

---

### JN-CHAT-074: Inspect household chat health, bounded activity, and hand over or remove channel memberships as an admin

**Preconditions:** Signed in as a household admin (JN-CHAT-001). Named channels `#general`, `#family-budget` (where a newcomer is still waiting for a key holder to grant the latest key), and `#old-trip` (whose original creator's account was deleted, leaving no active `manage_channel` holder) exist alongside a private direct message between `bob` and `carol`.

**Steps:**

1. Check the channel list header as a non-admin member `carol`, then sign in as an admin and tap **Household chat** (`chat_household_admin`) in the channel list header.
2. Review the privacy guardrail notice, the household summary strip, and the **Channels** tab.
3. On `#old-trip`, tap **Transfer ownership**, choose `carol`, and confirm.
4. Switch to the **Activity** tab and inspect recent channel events across named channels, including an unsigned server-recorded handover event and an event from an anonymous channel.
5. Switch to the **Members** tab, tap **Remove from all channels** on `bob`, first try confirming with **No handover** while `bob` is sole owner of `#family-budget`, then select `carol` as the handover owner and confirm.

**Expected result:**

- In step 1 non-admin accounts never see **Household chat** (and `/api/v1/chat/admin/*` refuses non-admins with `403`). Opening **Household chat** as an admin opens the panel as a side sheet on wide screens or bottom sheet on phones.
- In step 2 the notice reads *Admins see channel metadata and key health, never message text, direct messages, or reading activity.* The summary and **Channels** list include `#general`, `#family-budget` (*Waiting for key grant (1)*), and `#old-trip` (*No owner*) with their member counts and formatted storage totals, while `bob` and `carol`'s direct message, message texts, and private read markers never appear.
- In step 3 `#old-trip` grants `carol` full **Owner** permissions, records a visible `member_set` event in `#old-trip`'s timeline (never a silent join), updates `#old-trip` to *Keys healthy*, and refreshes the admin's channel sidebar.
- In step 4 the **Activity** tab notes that channel events are kept for 90 days, marks unsigned events explicitly with an **Unverified** badge, and omits actor identity on events from anonymous channels.
- In step 5 confirming without a handover owner when `bob` is sole owner of `#family-budget` keeps the dialog open and names `#family-budget`; choosing `carol` transfers `#family-budget` to `carol`, removes `bob` from all non-default named channels (dropping his sealed key grants and history join points there while leaving `#general` and his direct message untouched), and refreshes the channel list.

**Notes:**

- An admin never receives decryption keys, message plaintext, direct messages, or private reading activity ([`docs/chat-security.md`](../chat-security.md#household-admin-controls)).
- Keys: `chat_household_admin`, `chat_admin_guardrail_notice`, `chat_admin_summary`, `chat_admin_attention_count`, `chat_admin_tab_channels`, `chat_admin_tab_activity`, `chat_admin_tab_members`, `chat_admin_channel_row_<id>`, `chat_admin_keys_healthy_<id>`, `chat_admin_waiting_keys_<id>`, `chat_admin_no_owner_<id>`, `chat_admin_transfer_<id>`, `chat_admin_event_row_<id>`, `chat_admin_unverified_<id>`, `chat_admin_member_row_<userId>`, `chat_admin_remove_member_<userId>`, `chat_transfer_owner_dropdown`, `chat_transfer_owner_confirm`, `chat_remove_handover_dropdown`, `chat_remove_member_confirm`.

---

### JN-CHAT-075: Make a noticeboard everyone reads and few post on

**Preconditions:** Signed in as `ada`, chat unlocked (JN-CHAT-001). Another account, `bob`, exists.

**Steps:**

1. Tap **New channel**, enter `notices`, and under **Who can see it** choose **Noticeboard**.
2. Tap **Create**, then post "Boiler service on Friday" and a poll.
3. As `bob`, open `notices`, react to the message, and answer the poll.
4. As `ada`, open the channel's settings, then **Members**, add `bob`, and choose **Moderator**.

**Expected result:**

- Step 1 says that every account can read it and react, and that only you, and people you make moderators, can post.
- Step 2 goes to the new channel, and the timeline reads "ada gave everyone Read and react".
- In step 3 `bob` sees the channel without being added. The composer is closed with "You can read this channel but
  not send messages in it", and the reaction and the answer both count.
- After step 4 `bob` can post.

**Notes:**

- A noticeboard is a starting point, not a kind of channel: it sets what `everyone` may do, and **Members** changes it
  later. Giving `everyone` **Read and react** there turns any channel but `general` into one.
- Nothing posted on it is sent to any other channel.

---

### JN-CHAT-076: Plan an event and see who is coming

**Preconditions:** `ada` and `bob` both have Chat and Calendar, with chat unlocked, and have `general` open.

**Steps:**

1. As `ada`, tap **New poll or event** beside the composer, then **Event**.
2. Type `Picnic`, pick a day and time, and tap **Post**.
3. As `bob`, choose **Coming** on the card and tap **Answer**.
4. As `ada`, open the event in Calendar and move it to the next day.
5. As `ada`, delete the event.

**Expected result:**

- Step 1 opens Calendar's event form, titled "Plan an event", without **Repeat**, **Privacy** or the birthday and
  anniversary choices. It starts out for everyone.
- After step 2 the event is in Calendar, and the channel shows a card with its title, time and place, and
  **Coming**, **Maybe** and **Can't**.
- After step 3 both see "Coming: bob". `bob` can change the answer later.
- After step 4 the card shows the new time, "Moved", and when it was first planned for. No new message is posted.
- After step 5 the card says "Canceled" and takes no more answers. Restoring the event in Calendar undoes that.
- **Open in Calendar** on the card opens the event's day.

**Notes:**

- An event is offered only in a channel every account reads, because every account with Calendar sees the event. A
  private channel, a direct message and an anonymous channel offer only a poll, and so does an account without Calendar.
- Someone without Calendar sees the time that was planned, and can still answer, but not whether it moved.
- An event made private later reads as canceled to everyone but its owner.
- Reminders are Calendar's own, for the people the event is for, whatever they answered.
- If the event is saved but posting fails, the form stays open and says so. **Post** again uses the same event.
- Who is coming is encrypted ([`docs/chat-security.md`](../chat-security.md#polls)). The event is stored in Calendar like
  any other.
- Keys: `chat_ask`, `chat_plan_event`, `poll_plan_title_<id>`, `poll_plan_when_<id>`, `poll_plan_was_<id>`,
  `poll_plan_moved_<id>`, `poll_plan_canceled_<id>`, `poll_plan_open_<id>`, `poll_plan_names_<id>_<option>`.

---

### JN-CHAT-077: Record a voice message and send it

**Preconditions:** `ada` and `bob` are both in `general`, with chat unlocked. The device has a microphone.

**Steps:**

1. As `ada`, play a song in Music, then open `general`. The message field is empty.
2. Tap the microphone button where Send usually is. Allow the microphone if asked.
3. Speak for a few seconds, then tap **Send**.
4. Tap the microphone button again, speak, and tap **Discard**.
5. Type a letter in the message field, then delete it.

**Expected result:**

- In step 2 the song pauses, and the composer shows that it is recording, the running time and how loud it is.
- After step 3 the message appears with a play button, a waveform and its length. There is no file name and there are
  no save buttons. The channel list says "Voice message", as do the pinned and saved lists and a reply that quotes it.
- After step 4 nothing is sent.
- In step 5 Send is there while the field holds text, and the microphone comes back once it is empty.
- If the microphone is refused, a message says how to allow it, and nothing is recorded.

**Notes:**

- A keyboard and a screen reader do all of this with the same buttons. Focus goes to **Send** when recording starts.
- On Linux, recording needs `parecord` and `ffmpeg` on `PATH`. Without them the Linux app leaves the microphone button
  out and plays voice messages like the others.
- A sound file somebody attaches stays an ordinary file.
- The song stays paused afterwards.
- The recording is encrypted like any file ([`docs/chat-security.md`](../chat-security.md#voice-messages)). It is not
  transcribed, and search does not cover it.
- Keys: `message_composer_record`, `message_composer_recording`, `message_composer_record_time`,
  `message_composer_record_level`, `message_composer_record_discard`, `message_composer_send`.

---

### JN-CHAT-078: Hold the microphone to record on a touch screen

**Preconditions:** Signed in as `ada` on a phone, with `general` open and the message field empty.

**Steps:**

1. Press and hold the microphone button, speak, and let go.
2. Hold it again, speak, and slide the finger away to the side.
3. Hold it again, slide the finger up, and let go. Keep speaking, then tap **Send**.

**Expected result:**

- Step 1 sends the voice message as the finger lifts.
- Step 2 sends nothing and keeps nothing.
- In step 3 recording carries on after the finger lifts, with **Discard** and **Send** in the composer.

**Notes:**

- While the finger is down, the composer says what letting go and sliding do.
- Letting go after less than half a second sends nothing.

---

### JN-CHAT-079: Come back to a recording that was interrupted

**Preconditions:** Signed in as `ada`, with `general` open and the message field empty. Another channel, `random`, exists.

**Steps:**

1. Tap the microphone button and speak.
2. Open `random` without sending.
3. Go back to `general`.
4. Tap **Send**.

**Expected result:**

- After step 2 recording has stopped, and `random`'s composer is empty.
- In step 3 the recording waits in `general`'s composer, with its length and a button that discards it.
- Step 4 sends it.

**Notes:**

- The same happens on starting a reply or an edit, on opening another page, when a phone call comes in, and when the app
  goes to the background or the browser tab is hidden.
- A recording that was not sent is gone once the app closes or the browser tab reloads.

---

### JN-CHAT-080: Record a voice message without a connection

**Preconditions:** Signed in as `ada`, with `general` open. The Quark can't be reached.

**Steps:**

1. Record a short voice message and tap **Send**.
2. In a browser, record one of more than about four minutes and tap **Send**.
3. Bring the connection back.
4. In the browser, tap **Send** again.

**Expected result:**

- After step 1 the message is shown as waiting to send.
- After step 2 a message says the file is too large to wait in the browser, and the recording stays in the composer.
- In step 3 the message from step 1 is sent, once.
- Step 4 sends the long one.

**Notes:**

- A browser tab keeps files of up to 2 MiB until it is back online. A browser that can't record AAC, such as Firefox,
  records WAV, which reaches that in about a minute.

---

### JN-CHAT-081: Listen to a voice message

**Preconditions:** `bob` is signed in, and `general` holds two voice messages from `ada`.

**Steps:**

1. Tap play on the first one.
2. Drag along its waveform.
3. Tap play on the second one, then on the first again.
4. Open the first message's menu and choose **Save to device**.

**Expected result:**

- In step 1 it plays, the waveform fills as it goes, and the button turns into pause. Music that was playing pauses.
- Step 2 moves playback to where the finger is.
- In step 3 the first one stops as the second starts, and later carries on from where it was.
- Step 4 saves a sound file named with the date and time it was recorded.

**Notes:**

- On an app from before voice messages, the message is a sound file that can be saved.
- Keys: `voice_message_<id>`, `voice_message_play_<id>`, `voice_message_wave_<id>`, `voice_message_time_<id>`.

---

### JN-CHAT-082: Play several voice messages in a row while using other pages

**Preconditions:** `bob` is signed in, and music is playing. `general` holds three voice messages in a row from `ada`
and `cleo`, then a text message, then another voice message.

**Steps:**

1. Tap play on the first voice message.
2. Open **Files**.
3. Wait for the first message to end.
4. In the bar at the bottom, tap the speed button, then **Next**.
5. Tap the bar beside the buttons.
6. Wait for the third message to end.

**Expected result:**

- In step 1 the music pauses, and the bar at the bottom shows who the message is from and how far along it is.
- In step 2 it keeps playing, and the bar stays.
- In step 3 the second message plays by itself, and the bar shows its sender.
- In step 4 the button reads **1.5×** and speech is faster. The third message plays at that speed, and so do later ones,
  after a restart too.
- Step 5 opens `general` at the message playing.
- After step 6 the voice message past the text doesn't play. The music picks up again, and the bar is the music's.

**Notes:**

- A message that can't be downloaded or opened is skipped, and the bar says **Skipped a message**.
- Closing the bar stops the voice messages and leaves the music paused. Starting music or a video pauses them.
- From a keyboard, Tab goes from the end of the page to the bar.
- Keys: `chat_voice_bar`, `music_mini_player`, `music_mini_player_play`, `music_mini_player_next`,
  `music_mini_player_speed`, `music_mini_player_close`.

---

### JN-CHAT-083: Control voice messages from the lock screen

**Preconditions:** `bob` is signed in on a phone, and `general` holds two voice messages in a row.

**Steps:**

1. Play the first one and lock the phone.
2. On the lock screen, tap pause, play, then next.

**Expected result:**

- The lock screen says **Voice message**, with no name and no channel.
- Pause, play and next do what they say.

---

### JN-CHAT-084: Voice messages stop at sign-out

**Preconditions:** `bob` is signed in and a voice message is playing.

**Steps:**

1. Sign out, or switch to another Quark.

**Expected result:**

- Playback stops, the bar goes away and the paused music doesn't pick up. No decrypted recording is left on the device.
- Chat locking does the same.

---

### JN-CHAT-085: Save a range of voice messages as one audio file

**Preconditions:** `bob` is signed in, and `general` holds several voice messages from `ada` and `bob` with other
messages between them.

**Steps:**

1. Open the menu of an early voice message and choose **Save voice messages from here…**.
2. Tap a later voice message.
3. Tap **Save to device**, and pick a place if asked.
4. Do steps 1 and 2 again, tap **Save to my files**, and pick a folder.

**Expected result:**

- In step 1 a bar over the message field shows the range, from that message to the latest: "14 voice messages, 1 h
  5 min". The voice messages in it are outlined in the primary color, and tapping one picks it instead of playing it.
- Step 2 ends the range there, and the count and length follow. Tapping one before the first runs the range back to it.
- In steps 3 and 4 the bar shows how far it is, then the app says "Saved" and the bar closes.
- The file is called `Voice messages 2026-12-12 to 2026-12-14.m4a`, with one date when all are from one day. It plays
  every voice message in the range, everyone's, in the order of the thread, at the quality they were recorded in.

**Notes:**

- A voice message that arrives while the range runs to the latest joins it. One that is deleted leaves it.
- Only voice messages the app has loaded can be picked: scroll back for older ones.
- Opening another channel, locking chat or leaving Chat stops the save and closes the bar.
- Keys: `message_save_voices_<id>`, `voice_message_pick_<id>`, `voice_range`, `voice_range_device`,
  `voice_range_files`, `voice_range_progress`, `voice_range_cancel`.

---

### JN-CHAT-086: Save a range with a voice message in another format

**Preconditions:** As JN-CHAT-085, and two of the voice messages were recorded in Firefox, which records WAV.

**Steps:**

1. Save a range of 14 with those two in it.
2. Save a range of only those two.

**Expected result:**

- Step 1 saves the other 12 as one `.m4a` file, and the app says "Saved 12 of 14. 2 were recorded in another format.
  Save those from their own menus."
- Step 2 joins and saves those two as one `.wav` file (`Voice messages 2026-12-12 to 2026-12-14.wav`). When none of the
  picked messages can be read, nothing is saved, the app says none of them can be joined, and the range stays picked.

**Notes:**

- Voice messages with different sample rates or containers can't share a file. The largest group that match is saved.

---

### JN-CHAT-087: Cancel saving a range of voice messages

**Preconditions:** As JN-CHAT-085, with a range long enough to take a few seconds.

**Steps:**

1. Tap **Save to device**, then **Cancel** while it runs.
2. Tap **Save to my files**, pick a folder, then **Cancel** while it runs.
3. Tap **Cancel** again.

**Expected result:**

- Steps 1 and 2 stop at once and the range stays picked. No file is left where it was going, or in temporary storage.
- Step 3 closes the bar.

**Notes:**

- If the file reached the Quark just as **Cancel** was tapped, the app deletes it there, so it can be in Trash.

---

### JN-CHAT-088: Join a channel's voice room and talk

**Preconditions:** Ada and Ben are both signed in at home, with keys to `#family`, and chat is unlocked. The Quark has
`livekit-server`, as the appliance and the container image do. Nobody is in voice.

**Steps:**

1. Ada opens `#family` and taps **Join voice** in the header, then allows the microphone if asked.
2. Ben looks at the channel list, opens `#family` and taps **Join voice**.
3. Ada talks, then goes to **Photos**.
4. Ada taps **Mute** in the bar at the bottom, and taps it again once it reads **Muted**.
5. Ada taps the bar's title.
6. Ada taps who is in voice in the header. On a phone that is **In voice (2)** in the channel's menu.
7. Ada taps **Leave voice**.

**Expected result:**

- Nothing rings on Ben's side. `#family` shows Ada's picture in his channel list and in its header.
- After step 2 they hear each other.
- In step 3 Ben sees a ring around Ada's picture and "Ada is talking" in his bar. The bar with the channel's name stays
  on every page of the app, and the sound goes on.
- In step 4 Ben stops hearing Ada, and his app doesn't say she is muted. Whether you are muted is remembered on this
  device for the next room.
- Step 5 goes back to `#family`.
- Step 6 lists everyone in the room and who is talking. At the foot it says "Voice rooms can't call phone numbers or
  reach emergency services."
- After step 7 the bar is gone and Ben's app shows him alone in the room.

**Notes:**

- Music, videos, voice messages, Read Aloud and a slideshow's music pause on joining and don't start again by
  themselves. One started in the room keeps playing (#5943).
- Recording a voice message or a memo is refused in a room. Joining while recording a voice message asks "Stop recording
  and join voice?" and keeps what was recorded, ready to send.
- With the microphone refused, you still join and hear the others, and the app says how to allow it.
- An account that may read but not send in the channel joins to listen. Its bar says **Listening** in place of mute.
- A member still waiting for the channel's key sees **Waiting for key** and can't join yet.
- You are in one room at a time. Joining another leaves the first, and joining from another device says here "You joined
  a voice room on another device, so you left this one."
- Anonymous channels have no voice room.
- Someone whose encryption key can't be confirmed stays in the list with "You can't hear them: Quark couldn't confirm
  their encryption key." and isn't played.
- What the Quark can and can't tell: [Voice rooms](../chat-security.md#voice-rooms) in Chat security.
- Keys: `room_button`, `chat_channel_room_people`, `channel_room_<id>`, `room_bar`, `room_bar_open`, `room_bar_mute`,
  `room_bar_listening`, `room_bar_leave`, `room_panel`, `room_panel_person_<id>`, `room_panel_talking_<id>`,
  `room_panel_unplayable_<id>`, `room_panel_no_phone`.

---

### JN-CHAT-089: See in a direct message that someone is in voice

**Preconditions:** Ada and Ben have a direct message, and nobody is in its voice room.

**Steps:**

1. Ada opens the direct message and taps **Join voice**.
2. Ben opens his alert, or the direct message, and taps **Join** beside "Ada is in voice".
3. Both leave. Ada joins again within five minutes of the first time.

**Expected result:**

- Step 1 posts "Ada is in voice" to the direct message. Ben is alerted as for any other message.
- Step 2 puts Ben in the room. The button joins the room as it is now, however old the message is.
- Step 3 posts no second message.

**Notes:**

- A channel gets no such message: its header and the channel list show who is in voice.
- An app from before voice rooms shows the message as text, with no button.
- Keys: `message_join_room_<id>`.

---

### JN-CHAT-090: Find a voice room full

**Preconditions:** As many people are in `#family`'s voice room as it holds, and Ada is not one of them.

**Steps:**

1. Ada opens `#family` and looks at the header.
2. Someone leaves the room.
3. Ada taps **Join voice**.

**Expected result:**

- In step 1 the button says **Voice is full** and can't be pressed, with "You can join when someone leaves." in its
  tooltip.
- After step 2 it says **Join voice**, and step 3 joins.

**Notes:**

- The Quark enforces the limit, so someone who takes the last place at the same moment gets it and the other is refused.
- How many people a room should hold has not been measured on the supported boards yet (#5844), so nothing promises a
  number.

---

### JN-CHAT-091: Lose the connection in a voice room

**Preconditions:** Ada and Ben are in `#family`'s voice room.

**Steps:**

1. Ada's Wi-Fi drops for ten seconds and comes back.
2. It drops again, for three minutes.
3. An admin restarts the Quark while both are in the room again.
4. An admin removes Ada from `#family`.

**Expected result:**

- In step 1 Ada's bar says **Reconnecting**, then the sound comes back by itself. Ben sees her in the room throughout.
- In step 2 Ada leaves Ben's list after 30 seconds. After two minutes Ada's app gives up and says that the voice room was
  disconnected.
- In step 3 the room empties, and both apps join again by themselves once the Quark answers, if that is within two
  minutes. They hear a gap.
- Step 4 takes Ada out at once, with "You're no longer in the voice room."

**Notes:**

- Coming back keeps the microphone as it was, muted or not.
- **With the phone locked or another app open, a room can stop.** Keeping it going isn't built yet (#5942).

---

### JN-CHAT-092: Join a voice room away from home

**Preconditions:** Ada is away from home and reaches the Quark through Remote Access in the Quark app. The connection
server's rules allow UDP 41911, and the Quark uses that port for voice.

**Steps:**

1. Ada opens `#family` and taps **Join voice**.
2. In a room at home, Ada walks out and the phone moves to mobile data.

**Expected result:**

- Step 1 joins as at home. The sound goes through the app's own tunnel, with no port opened on the router.
- In step 2 the app joins again through the tunnel, with a gap.

**Notes:**

- **It depends on the connection server.** One you run yourself allows voice with the `policy.hujson` in
  `deploy/headscale/`. Where the rules don't allow it, as on Autobutler's hosted connection service when this was
  written, joining fails with "Can't reach voice on this Quark." and voice rooms work at home only.
- A Quark with another port in `QUARK_VOICE_PORT` has no voice rooms through remote access.
- Without remote access, at a public web address, voice needs the port open or forwarded
  ([Voice rooms at a public web address](../container.md#voice-rooms-at-a-public-web-address)).
- Another app using UDP 41911 on the same device gets a message saying to close it.
- In a browser that can't reach voice away from home, the error points to the Quark app without naming a networking
  vendor; on a local address it gives the same network advice as the apps.

---

### JN-CHAT-093: Open a voice room where it can't be used

**Preconditions:** Chat is unlocked in a browser.

**Steps:**

1. Open a Quark at a plain `http://` address other than `localhost`, and open `#family`.
2. Open it at its `https://` address in a browser that can't encrypt sound before sending it.
3. Open it at its `https://` address in a current browser, join, and reload the page.
4. Open a Quark that runs in multi-instance mode.

**Expected result:**

- In step 1 a line under the header takes the place of the button: "To join voice here, use the Quark app. A browser
  needs a secure (https) address to use your microphone."
- In step 2 the line says "This browser can't encrypt voice, so you can't join from here. Update it, or use the Quark
  app." A room is never joined unencrypted.
- In step 3 joining works. After the reload you are out of the room.
- In step 4 nothing about voice rooms shows.

**Notes:**

- An operator whose Quark runs two instances only while it updates can turn voice rooms on with
  `QUARK_VOICE_SINGLE_SERVING=true` ([Voice rooms](../container.md#voice-rooms) in the container guide).
- Keys: `room_notice`.

---

### JN-CHAT-094: Choose the microphone in a voice room

**Preconditions:** Ada and Ben are in `#family`'s voice room (JN-CHAT-088). Ada uses any of the apps or a browser, on a
device with a built-in microphone and a wired, USB or Bluetooth headset.

**Steps:**

1. Ada presses the arrow next to **Mute** in the bar and picks the headset.
2. Ada mutes, picks the built-in microphone, and unmutes.
3. Ada picks the headset, leaves the room, restarts Quark and joins again.
4. Ada unplugs the headset, and then plugs it in again.
5. Ada picks a microphone that can't be opened.

**Expected result:**

- Step 1 lists **System default** and each microphone, with a check beside the one in use. Ben hears Ada through the
  headset, with a short gap at most, and nobody leaves the room.
- In step 2 Ben hears nothing until Ada unmutes.
- In step 3 the headset is in use again.
- In step 4 the room goes on with the system default and says "Your microphone was disconnected, so you're now using the
  system default." Plugging the headset in again puts it back in the list, and the room doesn't move back by itself.
  The next room uses it.
- In step 5 the microphone from before stays in use, and a message says "Couldn't use that microphone. Check that it's
  connected and that no other app is using it."

**Notes:**

- Everyone starts with **System default**. The choice is kept on the device, not in the account. When the chosen
  microphone isn't there on joining, the system default is used.
- With one microphone the button isn't there, nor for someone who may only listen. A browser lists the microphones once
  it is allowed to use one.
- On an iPhone or Android phone, picking a Bluetooth headset for the microphone or for the sound output
  (`room_bar_output`) moves the other with it. On Linux the list refreshes when you open it.
- If no microphone is left at all, you are muted and told. Pressing **Muted** tries again.
- Keys: `room_bar_microphones`, `microphone_list`, `microphone_default`, `microphone_<id>`.

---

### JN-CHAT-095: Take someone out of a voice room

**Preconditions:** Ada and Ben are in `#family`'s voice room (JN-CHAT-088), and Ben walked away without leaving. Cal may
talk in `#family` and isn't in the room. Dee may only read it.

**Steps:**

1. Cal opens who is in voice in the header, taps **Remove Ben from voice** and confirms.
2. Ben comes back and taps **Join voice**.
3. Ben's Wi-Fi drops. While his app says **Reconnecting**, Ada takes him out.
4. Dee opens who is in voice.

**Expected result:**

- In step 1 it asks "Remove Ben from voice?" once. Then Ben's sound and microphone stop at once, whichever device he was
  on, his app says "You were taken out of the voice room." and it doesn't rejoin by itself. Everyone's list updates.
- Step 2 joins as usual.
- In step 3 Ben's app stays out, and says so once it reaches the Quark again.
- In step 4 there is no button, and the Quark refuses Dee too.

**Notes:**

- Nobody has the button beside their own name. In a direct message both people have it.
- Taking out someone who has just left does nothing. Someone who left and joined again before you confirmed stays in.
- It is not a ban. To keep someone out, change what they may do in the channel.
- Keys: `room_panel_remove_<id>`, `remove_from_voice_confirm`, `remove_from_voice_cancel`.

---

### JN-CHAT-096: Turn the camera on in a voice room

**Preconditions:** Ada and Ben are in `#family`'s voice room (JN-CHAT-088) with `#family` open. Ada uses a phone, and Ben
a computer with two cameras.

**Steps:**

1. Ada taps the camera button in the bar, and allows the camera if asked.
2. Ben turns his camera on too.
3. Ada taps the button on their own picture.
4. Ben presses the button on his own picture and picks the other camera.
5. Ada opens **Photos**. Ben talks.
6. Ada closes the small window, goes back to `#family`, and then to **Photos** again.
7. Ada switches to another app for a moment and comes back.
8. Ada turns the camera off.

**Expected result:**

- Each picture shows above the messages of `#family`, with the person's name on it and an edge around it while they
  talk. Ada sees her own mirrored, and Ben sees it the right way round.
- Step 3 changes from the front camera to the back one. Step 4 lists Ben's cameras with a check beside the one in use.
  The sound goes on through both.
- In step 5 a small window over the page shows Ben. With more people in the room it shows whoever is talking, and keeps
  the last one while nobody is. Expanding it goes to `#family`.
- In step 6 the window stays closed until Ada has seen the channel again.
- In step 7 Ben sees Ada's picture instead of her camera while she is away, and hears her throughout. The camera comes
  back by itself.
- After step 8 Ada's picture is gone and she is still in the room.

**Notes:**

- The camera is off at every join. After a lost connection it comes back as it was.
- Everyone in the room can have a camera on. A slow connection first gets smaller pictures and then fewer. Whoever isn't
  shown has their avatar in place of the picture, and the sound goes on.
- Someone who may only listen has no camera button. Losing the right to talk turns the camera off.
- With the camera refused, missing, or in use by another app, a message says which, and you stay in the room talking.
- A video in the small window pauses on joining, and the room's pictures take the window. A video you play again has it
  back.
- A phone starts with the front camera. A computer's choice is kept on the device, not in the account. With one camera
  the button on your picture isn't there.
- A Quark from before cameras has no camera button.
- Everyone else's picture is encrypted like their voice: [Voice rooms](../chat-security.md#voice-rooms) in Chat security.
- Keys: `room_bar_camera`, `room_pictures`, `room_picture_<id>`, `room_picture_avatar_<id>`, `room_picture_camera`,
  `camera_list`, `camera_<id>`, `floating_window_expand`, `floating_window_close`.
