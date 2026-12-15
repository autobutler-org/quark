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
