# Feeds

RSS and Atom reader for each authenticated account. Navigation and layout match the rest of the app
([Navigation](navigation.md)): **Feeds** appears in the drawer for every signed-in account with at least
one granted app (`AppDrawer.apps`), opens `/feeds` (`FeedsPage`), renders three resizable panes on wide
screens (`>= 900dp`), and drills down (`Library -> Articles -> Reader`) on phones.

Remote content stays private: article HTML is sanitized on the backend (`internal/feeds/sanitize.go`)
before persistence, rendered by a pure-Dart widget tree with zero WebView and zero direct third-party
`<img src>` requests, and rewritten `<img data-quark-image="<key>">` images load exclusively through
Quark's authenticated SSRF-safe proxy (`GET /api/v0/feeds/entries/{id}/images/{key}`).

## JN-FD-001 — Browse library folders and smart views

- **Preconditions:** User is signed in.
- **Trigger:** Open **Feeds** from the navigation drawer (`/feeds`).
- **Outcome:** The library sidebar displays smart views (**All Unread** with total unread badge, **All Articles**, and **Starred**), alphabetical folders with aggregated unread counts and collapse/expand toggles, and unfiled feeds. Selecting any view loads its entries newest-first (`publishedAt ?? fetchedAt`).

## JN-FD-002 — Subscribe by site or feed URL

- **Preconditions:** User is on `/feeds`.
- **Trigger:** Activate **Subscribe** (`feeds_subscribe`), enter a website or RSS/Atom URL (plus optional custom label and folder), and submit.
- **Outcome:** Quark creates the subscription (using site HTML `<link rel="alternate">` discovery) and runs an initial sync. If a webpage advertises multiple feeds (`HTTP 409`), the dialog presents each candidate so the user picks the desired feed in one tap.

## JN-FD-003 — Filter articles and mark read on open

- **Preconditions:** At least one subscription has synced entries.
- **Trigger:** Switch the entry list filter pills (`Unread`, `All`, `Starred`) or select an unread article.
- **Outcome:** Unread titles appear bold with an unread indicator dot; read titles mute. Opening an unread article immediately renders it in the reading pane and marks it read via `FeedStateController`, updating the feed, folder, and **All Unread** badges optimistically.

## JN-FD-004 — Mark all read per feed, folder, or library

- **Preconditions:** Unread articles exist in a feed, folder, or **All Unread**.
- **Trigger:** Choose **Mark all read** from a feed's menu, **Mark folder read** from a folder's menu, or the header **Mark all read** action in the entry list.
- **Outcome:** A single `POST /api/v0/feeds/entries/mark-all-read` call (or queued offline op) marks all matching entries read and resets the corresponding unread counts to `0`.

## JN-FD-005 — Surface failing feeds and retry sync

- **Preconditions:** One or more feeds report `failing == true` after consecutive sync errors.
- **Trigger:** View the library or select the failing feed or its folder.
- **Outcome:** The library row shows a warning icon and consecutive failure count badge; the entry list shows a calm callout banner naming the failure count, scrubbed `lastError`, and a **Retry sync** button that triggers an immediate re-poll.

## JN-FD-006 — Read cached articles offline and sync queued changes

- **Preconditions:** Articles were synced at least once while online (`FeedOfflineCache` stores a bounded host-and-user-scoped snapshot in `SharedPreferences`).
- **Trigger:** Open `/feeds` when the Quark server is unreachable, and toggle read/starred states while offline.
- **Outcome:** Synced subscriptions and sanitized articles hydrate immediately with a subtle `"Offline — showing cached articles"` banner and queued-change counter. Read/starred toggles persist in `FeedStateController`'s durable queue and flush automatically once reconnected.

## JN-FD-007 — Load proxied remote images or block per feed

- **Preconditions:** An article contains sanitized `<img data-quark-image="...">` images.
- **Trigger:** Open the article with the default policy (`proxy`), or switch the feed to `"Block remote images"` from the feed's menu or the article toolbar.
- **Outcome:** By default, Quark fetches images solely via `/api/v0/feeds/entries/{id}/images/{key}` with auth headers and never makes third-party requests. When blocked for a feed, zero remote image requests occur until the user taps `"Load via Quark proxy"` inline on an image.

## JN-FD-008 — Open original article externally and manage subscriptions

- **Preconditions:** An article has a valid `http`/`https` source URL, or the user wants to rename, move folders, or unsubscribe.
- **Trigger:** Tap **Open original** in the article header/footer, or open a feed's menu for **Sync now**, **Rename / Move folder**, or **Unsubscribe**.
- **Outcome:** **Open original** launches the canonical URL externally via `url_launcher`; edit updates label/folder metadata; unsubscribe asks for confirmation via `ConfirmDeleteDialog` before deleting the subscription.

## JN-FD-009 — Import subscriptions from an OPML file

- **Preconditions:** User is on `/feeds` and has an OPML 1.0 or 2.0 `.opml` / `.xml` subscription export (for example from Feedly, Inoreader, NewsBlur, or Reeder).
- **Trigger:** Choose **Import OPML…** from the **SUBSCRIPTIONS** menu (`feeds_opml_menu`) or the empty-library **Import OPML** button, pick the OPML file, inspect the folder-grouped preview, and confirm **Import**.
- **Outcome:** Quark parses nested `<outline>` folders (`Parent/Child`), validates every `xmlUrl` and optional `htmlUrl` against SSRF rules, flags duplicates against existing subscriptions and earlier file entries, shows counts and per-item reasons before saving anything, and inserts valid subscriptions with staggered `next_fetch_at` schedules and `last_fetched_at = NULL` (`FirstSync: true` on initial poll). Partial failures are reported cleanly without aborting valid subscriptions.

## JN-FD-010 — Export subscriptions as OPML 2.0

- **Preconditions:** User is signed in on `/feeds`.
- **Trigger:** Open the **SUBSCRIPTIONS** menu (`feeds_opml_menu`) and choose **Export OPML**.
- **Outcome:** Quark streams an OPML 2.0 XML file (`quark-feeds.opml`) scoped solely to the caller's subscriptions, grouping feeds assigned to a folder inside folder `<outline>` elements and leaving unfiled feeds at top level, served with `Cache-Control: private, no-store` and saved via the platform save/download dialog.

## JN-FD-011 — Configure per-feed notifications and inspect dedupe anomalies

- **Preconditions:** User is signed in on `/feeds`.
- **Trigger:** Open a subscription's menu (`feed_menu_<id>`) -> **Rename / Move folder** (or **Notifications: ...**), choose **Off** (default), **All new articles**, or **Digest only**, and save (`PATCH /api/v0/feeds/{id}`).
- **Outcome:** New subscriptions and OPML imports default to `off`. Opted-in feeds emit one batched notification per sync run (`feed_new_entries`) carrying only entry/feed counts and optional single-feed display name — never article titles or feed URLs. First syncs (`FirstSync`) never notify. If a non-first sync on a feed with existing entries sees a GUID regeneration spike (`dedupeAnomaly == true`), notifications for that feed are suppressed for that sync and a calm notice appears in the library row and entry list banner until a normal or `304 Not Modified` sync clears the flag. Opening `/feeds`, `/feeds?feedId=<id>`, or marking feeds read dismisses matching notification batches (`POST /api/v0/feeds/notifications/dismiss`).

## JN-FD-012 — Publish a feed to groups (admin)

- **Preconditions:** An admin is signed in on `/feeds`.
- **Trigger:** In **Subscribe** (`feeds_subscribe`), pick one or more groups under **Publish to groups** (`feed_publish_groups_help`, one option per group, `principal_option_group_<id>`, `everyone` first) and submit (`POST /api/v0/feeds` with `groupIds`); or open one of the admin's own subscriptions' menu (`feed_menu_<id>`), choose **Publish to groups** (`feed_menu_publish_<id>`), pick groups in the edit dialog, and save (`PATCH /api/v0/feeds/{id}` with `groupIds`).
- **Outcome:** The feed is published with notifications off: it appears, without anyone subscribing, for every account in a picked group, including accounts that join later, in the folder and under the name the admin gave it. Picking `everyone` reaches every account. The publisher always sees it. An address that is already published is refused with "that feed is already published; add groups to it instead" (`409`), and so is publishing an address the admin also follows as their own feed. A group id the Quark does not know is refused with `404`. A non-admin never sees the group picker or **Publish to groups**, and the Quark refuses either request from one with `403`.

## JN-FD-013 — See, hide and show a published feed (any account)

- **Preconditions:** An admin published at least one feed to a group the account is in (JN-FD-012), and the account is signed in on `/feeds`.
- **Trigger:** Look at the library, open the published feed's menu (`feed_menu_<id>`) and choose **Hide** (`feed_menu_hide_<id>`); later expand the **Hidden** section at the bottom of the library (`feed_hidden_section`) and choose **Show** (`feed_show_<id>`).
- **Outcome:** The feed's row carries a **Published** badge (`feed_published_badge_<id>`; its tooltip names the groups for an admin and reads "Published by this Quark" for anyone else), and its articles keep the account's own read and starred state. **Hide** (`PUT /api/v0/feeds/{id}/hidden`) takes the feed, its articles and its unread count out of the library, the smart views and every badge for that account only, and lists it under the collapsed **Hidden** section, which shows only while at least one feed is hidden. **Show** (`DELETE /api/v0/feeds/{id}/hidden`) puts it back. A non-admin's menu on a published feed offers only **Mark all read**, the remote image toggle and **Hide**: no **Sync now**, **Rename / Move folder**, **Notifications** or **Remove feed**, and neither its address nor its groups are shown, since the Quark sends a non-admin an empty `url` and no groups. A published feed that is published, changed or removed appears, updates or disappears without a refresh in the open clients of its publisher and of the members of its groups, and no one else's (`feed_changed` / `feed_synced`).

## JN-FD-014 — Change, regroup, unpublish or remove a published feed (admin)

- **Preconditions:** An admin is signed in on `/feeds` and a published feed exists. The admin sees every published feed, including ones published to groups they are not in.
- **Trigger:** Open the published feed's menu (`feed_menu_<id>`) and choose **Sync now**, **Rename / Move folder** (`feed_menu_edit_<id>`), **Published to: <groups>** (`feed_menu_publish_<id>`), or **Remove feed** (`feed_menu_remove_<id>`) and confirm (`feed_remove_confirm`) the dialog saying it removes the feed for everyone it is published to.
- **Outcome:** The edit dialog offers the label, folder and groups but no notification options, and saving (`PATCH /api/v0/feeds/{id}`) renames or refiles the feed for everyone who sees it, or replaces its groups: accounts in an added group gain it and accounts only in a removed group lose it. Picking no groups (`groupIds: []`) unpublishes it: it becomes its publisher's own feed again with its articles, the publisher's read state and notifications off. **Sync now** polls it (`POST /api/v0/feeds/{id}/sync`). **Remove feed** (`DELETE /api/v0/feeds/{id}`) deletes it and its articles for everyone. A non-admin is never offered these actions, and the Quark refuses each from one with `403`; OPML export (JN-FD-010) and the OPML import duplicate check never include a published feed.

## JN-FD-015 — A group is deleted, or an account leaves one (admin)

- **Preconditions:** An admin published a feed to one or more groups (JN-FD-012).
- **Trigger:** On the people tab, delete a group the feed is published to (JN-USR-019), or remove an account from it (JN-USR-018).
- **Outcome:** A feed published only to the deleted group returns to its publisher as their own feed, with its articles and read state intact; a feed published to other groups as well just loses that group. An account removed from a group stops seeing feeds published only to that group. In each case the affected accounts' open feed libraries reload (`feed_changed`). When an admin deletes the account that published a feed, the feed passes to that admin with its groups; the Quark refuses the delete with `409` while the admin follows the same address as their own feed.
