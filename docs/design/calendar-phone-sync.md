<!-- cspell:ignore caldav CalDAV webdav WebDAV davx DAVx eventkit EventKit calendarcontract CalendarContract workmanager WorkManager tailnet tsnet rrule RRULE exdate EXDATE valarm VALARM vevent VEVENT bymonthday BYMONTHDAY byday BYDAY syncadapter SYNCADAPTER eventbus mpris plist xcprivacy Siri MKCALENDAR -->

# Two-way sync between Quark's calendar and the phone's own calendar

**Status: Proposed** (`#4890`, part of `#4812` under `#4806`). This document needs owner sign-off from Brandon and
James before any build ticket starts. No app code is changed in this pull request.

Overlap check against `origin/main`: child epics `#4807`–`#4811` and the read-only/import/follow tickets of `#4812`
(`#4872`, `#4875`, `#4878`, `#4880`, `#4882`, `#4885`) are all merged; public holidays (`#4887`) is in open design PR
`#5294`; there are no open calendar pull requests from James with overlapping work.

## The problem

Today Quark's calendar connects to other calendar apps in two one-way paths (`JN-CA-014`, `JN-CA-015`, `JN-CA-018`):
another app can read Quark's calendar through a calendar link, and Quark can import a calendar file or follow an
outside calendar link. Neither brings changes back.

For many people in a household — especially older or non-technical family members — the calendar app that came with
their iPhone or Android phone is the calendar they already check every morning. They tap **+** in Apple Calendar or
Google Calendar, or they ask Siri or Google Assistant to put an appointment on Tuesday at 3 PM. Right now, none of
those events ever reach Quark, which turns Quark's calendar into a second place to remember and maintain.

Every rule from `#4806` holds here:

- **Plain words on every screen.** The app never says CalDAV, iCal, ICS, feed, RRULE, EventKit, CalendarContract, or
  sync adapter.
- **Nothing to install but the Quark app.** No separate sync app on Android, no profile file to trust on iPhone, no
  third-party account or subscription, and nothing hosted outside the home.
- **Built for a sparse, shared household calendar.** Five events a month and five people, large readable controls, and
  safe recovery if someone taps Delete by mistake.

## The answer in short

For someone reading this without an engineering background, here is the recommendation in five points:

1. **Have the Quark app bridge to the phone's own calendar first (Option 2).** When a person turns on **Sync with
   this phone's calendar**, Quark creates one calendar called **Quark** inside Apple Calendar or Google/Samsung
   Calendar and keeps it in step in both directions. Nothing else is installed on either iPhone or Android, voice
   assistants work as soon as the person picks **Quark** as their default calendar, and it works both on home Wi-Fi
   and away from home over Quark's built-in Remote Access.
2. **Keep calendar links and files as the read-only path, and save CalDAV (Option 1) for later.** A CalDAV server
   on the Quark cannot meet the "nothing else to install" rule on Android (Android has no built-in CalDAV support)
   and cannot be reached by Apple Calendar away from home while Quark's Remote Access lives inside the Quark app's
   own private tunnel. CalDAV stays a worthwhile Phase 2 for desktop computers (Mac Calendar, Thunderbird) once
   `#3700` (WebDAV) settles shared app passwords and certificates.
3. **Sync only the events for that person by default, and keep private events off by default.** Each phone gets the
   same events that appear under **My events** (the person's own events plus events for **Everyone**), with an
   optional switch for **Include everyone else's events**. Events marked **Only I can see this** stay inside the
   Quark app unless the person explicitly turns on **Include my private events** — and are never written to a
   cloud-backed iCloud calendar. Quark never reads the person's other phone calendars.
4. **Never lose an edit or wipe the household calendar.** Non-overlapping changes merge automatically while keeping
   Quark-only details (who the event is for, color, birthday/anniversary kind, privacy). An edit always beats a
   delete. If the title or time changed in both places before a sync, Quark keeps its version and saves the phone's
   version as a clearly labeled copy so no appointment is silently overwritten. Deleting an event on the phone moves
   it to Quark's 30-day **Recently deleted** instead of erasing it for good, and if the phone's **Quark** calendar
   disappears all at once, sync pauses instead of deleting household events.
5. **Ask for permission only when turned on, and explain every state in everyday words.** The app never asks for
   calendar permission at sign-in. While sync is on, the phone's own calendar handles event reminders so the person
   is never alerted twice, while Quark keeps its optional morning summary.

## What exists today on `origin/main`

Most of the household calendar foundation that `#4890` depended on has now shipped:

| Area | Shipped on `origin/main` | Where it lives |
| --- | --- | --- |
| Household calendar schema & rules | One default `Personal` household calendar plus followed calendars (`url <> ''`); `calendar_events` stores `starts_at`, `ends_at`, `all_day`, `time_zone`, `repeat` (`none`/`daily`/`weekly`/`monthly`/`yearly`), `repeat_interval` (1–99), `repeat_weekdays`, `repeat_monthly_by`, `repeat_until`, `excluded_starts`, `reminder_minutes`, `color_index` (nullable for Automatic), `for_household`, `kind` (`''`/`birthday`/`anniversary` with sentinel year `1604`), `private`, `external_uid`, `deleted_at`/`deleted_by`, `created_at`, `updated_at` | `internal/db/migrations/032_baseline.up.sql`, `040`, `088`, `089`, `091`, `094`, `100`, `101`, `102`, `103`; `sql/queries/calendar.sql` |
| Calendar HTTP API & live updates | `GET/POST/PUT/DELETE /api/v0/calendar/events`, scoped `PUT/DELETE /calendar/events/:id/occurrence`, `POST /calendar/events/:id/move`, `GET /calendar/events/deleted`, `POST /calendar/events/:id/restore`, `GET /calendar/events/search`; writes publish `eventbus.EventCalendarChanged` (carrying ID `0` for private events so nothing leaks on the shared bus) | `internal/calendar/routes.go`, `handlers.go`, `events.go` |
| Private events (`#4840`) | Per-event `private` flag; `Event.VisibleTo` hides private events from every other account (admins included) across views, search, reminders, deleted list, and `GET /calendar/ical` | `internal/calendar/events.go:235`, `routes.go:812` |
| Soft delete (`#4828`) | User deletes set `deleted_at` and stay restorable for 30 days in **Recently deleted** (`JN-CA-027`, `JN-CA-028`) | `internal/calendar/events.go:531-638` |
| Read-only link, `.ics` import, followed calendars (`#4872`–`#4885`) | Dedicated revocable `?calendarKey=` feed (`GET /calendar/ical`) with `RRULE`, `EXDATE`, and `VALARM`; `POST /calendar/ical` matches `UID` + `RECURRENCE-ID` and reports skipped repeats; followed external calendars are read-only (`403` on edits) and excluded from export | `internal/calendar/ical.go`, `link.go`, `followed.go`, `lib/widgets/calendar/calendar_sync_dialog.dart` |
| Phone alerts & morning summary (`#4845`, `#4852`) | Native platform channel (`org.autobutler.quark/local_alerts`) schedules up to 50 local reminders over 14 days plus 14 morning summaries without a cloud push service; syncs on start, resume, and `calendar_changed` | `lib/controllers/calendar_alerts_controller.dart`, `lib/services/local_alerts_io.dart`, `android/app/src/main/kotlin/org/autobutler/LocalAlertsChannel.kt`, `ios/Runner/AppDelegate.swift` |
| Background execution & Remote Access (`#1880`, `#1881`, `#4164`, `#4165`) | Native iOS `BGTaskScheduler` (`BGAppRefreshTask` + `BGProcessingTask`) and Android `WorkManager` (periodic + `ContentUriTrigger`) wake a headless Flutter engine (`phoneBackupBackgroundMain`, `lib/main.dart:60`); `ConnectionController` probes home LAN (pinned self-signed TLS) then an in-app embedded `tsnet` proxy (`tailnet_flutter`). Custom domains (`docs/custom-domain.md`) are also tailnet-only with self-signed TLS. | `ios/Runner/PhoneBackupBackground.swift`, `android/app/src/main/kotlin/org/autobutler/PhoneBackupScheduler.kt`, `lib/controllers/connection_controller.dart` |
| CalDAV support | None in the repository today | Verified across `internal/`, `pkg/`, and `go.mod` |

Three small backend gaps matter for reliable two-way sync:

1. `GET /api/v0/calendar/events` is range-bounded (`MaxListRange = 400 days`) and omits deleted events, so a phone
   cannot cheaply ask "what changed or was deleted since my last sync?"
2. `PUT /api/v0/calendar/events/:id` and `/occurrence` overwrite unconditionally — there is no optimistic concurrency
   check (`expectedSyncVersion` or `If-Match`) to catch an edit made on another device in between.
3. `POST /api/v0/calendar/events` does not accept a client-generated idempotency UID, so an offline mobile create
   retried after a dropped connection could create a duplicate event.

## The real options compared

Issue `#4890` lists four strategic paths. Below is how they stack up against Quark's real networking model and a
household of non-technical users.

| Criterion | Option 1: CalDAV server on the Quark | Option 2: Quark app bridges to the phone's calendar **(ship first)** | Option 3: Both — Option 2 first, Option 1 later **(recommended roadmap)** | Option 4: ICS links and `.ics` files only (status quo) |
| --- | --- | --- | --- | --- |
| **Nothing to install but the Quark app** | **Fails on Android.** Android has no built-in CalDAV client; users must install and configure a separate app (such as DAVx5, paid on Google Play). | **Passes on iOS and Android.** Built directly into the Quark app. | **Passes on phones immediately**; desktop users gain native CalDAV later. | Passes, but remains read-only. |
| **Setup for an older, non-technical user** | High friction: iOS configuration profile or manual server URL + app password + trusting a self-signed certificate; Android requires installing DAVx5, granting permissions to two apps, and copying a URL and password. | **One switch** inside Quark (**Sync with this phone's calendar**), one plain-language explanation, and the OS calendar permission prompt. | Same one-switch setup on phones; optional desktop setup later for people who want it. | Already requires copying/pasting a link into another app, and never syncs edits back. |
| **Works away from home with Quark Remote Access** | **No, not with Quark's current Remote Access.** Quark's Remote Access (`#1881`) runs an embedded `tsnet` tunnel *inside* the Quark app — Apple Calendar and DAVx5 cannot reach `*.ts.net` unless the user also installs a separate Tailscale VPN app or exposes a public domain with a CA-signed certificate. | **Yes.** The Quark app already talks over home Wi-Fi (with certificate pinning) and switches automatically to its embedded `tsnet` tunnel away from home. | **Yes on phones immediately.** CalDAV would work at home (or over a system VPN / future public TLS story). | Works at home; away from home only if the subscribing app can reach the Quark (Google Calendar cannot reach a private tailnet). |
| **Works with Siri / Google Assistant and phone widgets** | Yes, once configured (and only while reachable). | **Yes.** Events live in the phone's native calendar store, so Apple Calendar, Google Calendar, Samsung Calendar, lock-screen widgets, and voice assistants all see and create them natively. | **Yes.** | Read-only; voice-created events never reach Quark. |
| **Sync immediacy** | Fast (native OS sync engine + CalDAV `sync-collection` / push on supported servers). | Instant while Quark is open (`calendar_changed` WebSocket); near-real-time on Android via WorkManager `ContentUriTrigger`; opportunistic on iOS (`BGAppRefreshTask` + foreground resume). | Fast enough for a sparse household calendar on phones now; instant on desktops later. | Polling only (Apple/Google poll every 15 min to 24 hours), one-way. |
| **Desktop calendars (Mac Calendar, Thunderbird)** | **Yes (two-way).** Strongest advantage of CalDAV. | **No.** Web and desktop users continue using Quark's web/desktop Calendar page or the read-only calendar link. | **Yes, in Phase 2** when desktop users ask for it. | Read-only link only. |
| **Server & security surface** | Largest: WebDAV/CalDAV XML (`PROPFIND`, `REPORT`, `MKCALENDAR`, `PUT`/`DELETE` with `ETag`, `sync-token`), separate app passwords + lockout (shared with `#3700`), and full RFC 5545 round-tripping of arbitrary client properties. | Small backend delta endpoint + optimistic concurrency check on existing JSON routes; reuses existing auth sessions and `Event.VisibleTo`. | Spread across two independent phases; Phase 2 reuses `#3700`'s credential and lockout work. | Already shipped (`#4872`–`#4885`). |

### Why Option 2 ships first — and why Option 4 is not enough

Option 4 (keeping ICS links and files only) leaves the core complaint unsolved: a parent who adds a doctor's visit in
Apple Calendar or asks Google Assistant to set a reminder still discovers later that it never appeared on the family
calendar or the kitchen photo frame.

Option 1 (CalDAV) looks attractive on paper because it is an open standard, but two concrete facts of Quark's
architecture disqualify it as the *first* answer for phones:

1. **Android has no native CalDAV client.** Asking a non-technical Android user to buy or install DAVx5, paste a
   server URL, create an app password, and troubleshoot why Android put DAVx5 to sleep violates `#4806`'s core
   promise ("nothing to install but the Quark app").
2. **Quark's Remote Access is embedded inside the Quark app.** Because `tailnet_flutter` runs a userspace `tsnet`
   node inside Quark (`lib/controllers/connection_controller.dart:33`) and local/custom-domain TLS uses a
   self-signed certificate pinned inside the Quark app (`docs/custom-domain.md`), Apple Calendar on an iPhone cannot
   connect to a Quark away from home — and even on home Wi-Fi, iOS refuses a self-signed HTTPS certificate unless
   the user installs and manually trusts a custom root certificate in iOS Settings.

Option 2 solves all three problems at once on both iOS and Android, using the connection, trust pin, and sign-in
session the Quark app already holds. Option 1 remains a clean Phase 2 for laptops and desktops (and power users on
LAN/VPN) after `#3700` lands shared app-password authentication.

### Implementation choice inside Option 2: Flutter plugin vs. in-repo native channels

Two ways exist to talk to iOS EventKit and Android `CalendarContract` from Flutter:

| Approach | Pros | Cons |
| --- | --- | --- |
| **Third-party Flutter plugin (`device_calendar` or maintained forks like `device_calendar_plus` / `device_calendar_kit`)** | Quickest way to prototype basic read/write of events in Dart; avoids writing initial Swift/Kotlin boilerplate. | The original `device_calendar` package on pub.dev has gone largely unmaintained and broke on iOS 17 EventKit permission changes. Even active replacements (`device_calendar_plus`) do not expose the low-level controls two-way sync needs: Android's `CALLER_IS_SYNCADAPTER` query parameter, `DIRTY` / `DELETED` / `SYNC_ID` columns, WorkManager `ContentUriTrigger` on `CalendarContract.Events.CONTENT_URI`, iOS `EKSourceType.local` vs. iCloud source inspection, `EKEventStoreChangedNotification`, or clean detached-occurrence (`ORIGINAL_INSTANCE_TIME`) editing. Adding a plugin also risks transitive dependency conflicts (such as the `cross_file` override already documented in `pubspec.yaml:143`). |
| **In-repo native platform channel (`org.autobutler.quark/phone_calendar`) in Swift (`EventKit`) + Kotlin (`CalendarContract`) — recommended** | Matches Quark's established architecture: `LocalAlertsChannel.kt` + `AppDelegate.swift` (`#4852`), `PhoneBackupBackground.swift` + `PhoneBackupScheduler.kt` (`#4164`, `#4165`), `GyroscopeChannel.kt`, `AudioPeaksChannel.kt`. Gives full, exact control over local-only calendar creation (`EKSourceType.local` detection, Android `ACCOUNT_TYPE_LOCAL` + `CALLER_IS_SYNCADAPTER`), `DIRTY`/`DELETED` tracking, recurring exceptions, and zero third-party abandonment or web-bundle bloat (behind `phone_calendar_stub.dart` / `phone_calendar_io.dart`). | Roughly 350–500 lines of Swift and 400–550 lines of Kotlin to write, test, and maintain in-repo. |

**Recommendation:** Use a focused **in-repo native platform channel** (`org.autobutler.quark/phone_calendar`),
following `lib/services/local_alerts.dart` and `lib/services/local_alerts_io.dart`. Keep the sync state machine,
diffing, conflict rules, and recurrence mapping in pure, unit-testable Dart (`lib/controllers/` + `lib/services/`),
leaving Swift and Kotlin as thin CRUD + change-observer adapters over `EKEventStore` and `CalendarContract`.

## Tradeoffs for older, non-technical users

Designing for a 72-year-old family member who uses their phone every day but has never opened a technical settings
screen drives five deliberate choices:

1. **No setup steps outside Quark.** Turning sync on is a single switch and one permission tap. The person never
   copies a URL, picks a server type, installs a certificate, or downloads a second app.
2. **One obvious calendar named `Quark`.** Quark does not create five separate calendars (one per family member) or
   dump household events into the user's existing iCloud/Gmail calendar where they could never be untangled. One
   dedicated **Quark** calendar means turning sync off cleanly removes only Quark's events and never touches a
   single event the user already had on their phone.
3. **Works with voice assistants with one optional tip.** Once the **Quark** calendar exists on the phone, if the
   person wants "Hey Siri, add Doctor on Friday" to land in Quark automatically, they only need to pick **Quark** as
   the default calendar in their phone's Calendar settings — a short, optional 2-line tip shown after sync turns on,
   not a required step.
4. **No technical error modals or scary conflict popups.** A phone off Wi-Fi simply says *"Waiting to reach your
   Quark"* and catches up quietly later. If the same appointment was changed in two places, keeping both copies on
   that day is safer for an older user than silently erasing one or blocking sync behind a "Resolve 3 merge
   conflicts" screen.
5. **No double buzzing.** Getting two separate reminders for the same appointment — one from Quark and one from
   Apple Calendar — feels broken and noisy. When phone sync is active and healthy, Quark lets the phone's own
   calendar fire event reminders and pauses its own duplicate per-event local alerts automatically (see below).

## How two-way sync works (Option 2)

### What goes to the phone (scope and reminders)

- **Dedicated calendar:** One calendar on the phone titled **`Quark`** (if a phone is connected to more than one
  Quark server, title it `Quark — <Quark name>`).
- **Quark never reads other phone calendars.** Every query and observer on iOS and Android is scoped strictly to the
  calendar identifier Quark created. Personal iCloud, Gmail, work Exchange, and holiday calendars on the phone are
  never read, modified, or uploaded.
- **Default event filter (`forMe`):** By default, sync includes the events that are for this account — the exact same
  rule Quark already uses for **My events** (`JN-CA-009`), reminders (`JN-CA-007`), and the morning summary
  (`JN-CA-022`):
  - events that name this account in `people`,
  - events for **Everyone** (`household: true`), and
  - events that name nobody and were created by this account.
- **Optional whole-household switch:** **Include everyone else's events** (off by default, mirroring **Also remind me
  about everyone else's events** in `JN-CA-007`). Useful for a parent or caregiver who wants every family member's
  schedule in their phone's calendar app. Turning this switch off removes other people's events from the phone's
  **Quark** calendar without deleting them on the Quark.
- **Followed external calendars and public holidays stay out:** Events with `readOnly: true` (followed calendars,
  `JN-CA-018`) and read-only public holidays (`#4887`) are not synced to the phone's editable **Quark** calendar. They
  cannot be edited back anyway, and followed calendars are already excluded from `GET /calendar/ical`
  (`internal/calendar/routes.go:214`).
- **Events created on the phone inside `Quark`:** Synced up to Quark's household calendar owned by the signed-in
  account, assigned to that account (`people: [username]`, `household: false`, `private: false`, `autoColor: true`),
  matching Quark's own new-event form (`JN-CA-003`, `JN-CA-024`).
- **Reminders and double-alert prevention:** Each synced event carries its `reminderMinutes` to the phone's native
  alarm (`EKAlarm` / `CalendarContract.Reminders`), so reminders fire natively even if Quark has not been opened for
  more than 14 days (avoiding iOS's 64-pending-notification limit noted in `CalendarAlertsController`,
  `lib/controllers/calendar_alerts_controller.dart:33`). While phone sync is on, allowed, and has synced
  successfully, `CalendarAlertsController` pauses scheduling duplicate per-event local notifications for synced
  events and notes under **Calendar alerts**: *"Your phone's Calendar app is handling event alerts while calendar
  sync is on."* Turning phone sync off — or revoking Calendar permission — automatically re-enables Quark's own
  local alerts on the next tick. **Morning summary** (`MorningSummaryController`, `JN-CA-022`) stays active in Quark
  because Apple Calendar and Google Calendar do not provide Quark's morning summary.

### Privacy of private events (`#4840`, `JN-CA-029`)

Private events (**Only I can see this**) exist only for their owner on the Quark (`Event.VisibleTo`,
`internal/calendar/events.go:235`). Putting them into a phone's built-in calendar introduces two risks Quark itself
does not have: lock-screen/widget exposure on a shared phone or tablet, and **cloud leakage if the phone stores the
calendar in iCloud**.

Four strict rules protect them:

1. **Private events are off by default in phone sync.** A separate toggle under Phone calendar sync — **Include my
   private events** (off by default) — explains in plain words: *"Events marked 'Only I can see this' stay in Quark
   unless you turn this on. They may appear on your lock screen or in your phone's Calendar app."*
2. **Never write private events to a cloud-backed calendar source.**
   - On **Android**, `CalendarContract.ACCOUNT_TYPE_LOCAL` is strictly on-device and never uploads to Google.
   - On **iOS**, when iCloud Calendar is turned on (the default on most iPhones), iOS frequently hides or suppresses
     `EKSourceType.local` (and hides empty local calendars until an event is saved in them). Quark must always
     attempt `EKSourceType.local` first. If iOS exposes **no usable local source**, Quark must **never silently fall
     back to iCloud**:
     - Before creating the calendar, Quark tells the user plainly: *"Your iPhone keeps calendars in iCloud, so
       Apple Calendar would copy synced Quark events into your iCloud account. Your private events will stay in Quark
       only."*
     - The user chooses **Use iCloud calendar** or **Cancel** (staying in Quark only).
     - Whenever the phone's **Quark** calendar sits on a non-local `EKSource` (such as iCloud), **Include my private
       events** is forced off and disabled with a plain explanation: *"Private events stay in Quark while your iPhone
       keeps calendars in iCloud."*
3. **Never leak another account's private events.** Already enforced server-side by `Event.VisibleTo(caller)`. If an
   event flips from shared to private on Quark, the delta sync endpoint includes its ID in `removedIds` for every
   other account so those phones remove it on their next sync.
4. **Immediate cleanup on sign-out or account switch.** Signing out (or switching accounts/Quarks) deletes the local
   **Quark** calendar and its local sync ledger from the phone — never touching the Quark server — so private events
   cannot linger on a shared family device. (If an iPhone was using an iCloud-backed calendar, deleting that calendar
   removes the synced Quark copy from iCloud too, leaving Quark's server copy untouched.)

### Conflict rules

The phone keeps a small local **sync ledger** (per Quark host and account) mapping each synced Quark `eventId` to its
native phone event identifier, the Quark `syncVersion` (and `updatedAt`), the phone's last-seen revision/fingerprint,
and a snapshot of the synced fields (`title`, `location`, `notes`, `start`, `end`, `allDay`, `timeZone`, repeat rule,
`excludedStarts`, `reminderMinutes`).

Because we store the **last-synced snapshot (`base`)**, every sync pass performs a **three-way comparison** between
`base`, `server` (Quark), and `phone` (the phone's **Quark** calendar):

| Situation since last sync | What happens | Why |
| --- | --- | --- |
| **Only Quark changed** | Update the phone's event to match Quark. | Normal downward sync. |
| **Only the phone changed** | Send the phone's changed fields to Quark with `expectedSyncVersion`, **preserving all Quark-only fields** (`people`, `household`, `colorIndex`/`autoColor`, `kind`, `private`). | Editing a title or address in Apple Calendar never wipes who the event is for or its color. |
| **Both changed *different* fields** (for example, Mom changed the time in Quark and Dad added the address on the phone) | Merge the changed fields from both sides automatically, update Quark and the phone, and record the new snapshot. | No conflict at all; both people's work is kept. |
| **One side edited while the other deleted** | **Edit wins over delete.** If the phone edited an event that was soft-deleted in Quark, restore it (`POST /calendar/events/:id/restore`) and apply the edit. If Quark edited an event that was deleted on the phone, recreate it on the phone. | Never throw away an edit someone just took time to type. |
| **Both changed the *same* minor field** (`notes`, `location`, or `reminderMinutes`) | Newer modification timestamp wins (`updatedAt` on Quark vs. `lastModifiedDate` on iOS / sync-pass detection time on Android; ties go to Quark). | Avoids duplicate calendar entries for minor wording tweaks. |
| **Both changed the *title* or *date/time* before syncing** | Keep Quark's version on the original event, save the phone's version as a clearly labeled copy on the same day (`"<Title> (from phone)"`), and show a quiet note in Sync (*"1 event was changed in both places, so both versions were kept."*). | In a sparse household calendar, a duplicate you can delete in one tap is far safer than silently overwriting the wrong doctor's time — and never blocks sync behind a technical merge screen. *(Owner sign-off call below: confirm this vs. pure newest-timestamp-wins.)* |
| **Both created the same event offline** (retry after dropped connection) | `POST /calendar/events` accepts an optional idempotent `clientUid` (stored in `external_uid`); retrying the same create returns the existing event instead of duplicating it. | Prevents duplicates on flaky mobile connections. |

### Recurring events and deletes

Quark's repeat model (`internal/calendar/events.go:25-60`, migration `100_calendar_repeat_rules.up.sql`) maps cleanly
to both EventKit (`EKRecurrenceRule`) and Android `CalendarContract` (`RRULE` + `EXDATE`), with four edge cases
handled explicitly:

1. **Direct two-way repeat mapping:**
   - `daily`, `weekly` (including `repeatWeekdays`), `monthly` (`date`, `weekday` ordinal 1st–5th, `last_weekday`),
     `yearly`, `repeatInterval` (1–99), `repeatUntil`, `excludedStarts`, and `timeZone` round-trip directly.
   - **Birthdays and anniversaries (`kind: birthday | anniversary`, `NoBirthYear = 1604`):** When `starts_at` uses
     Quark's sentinel year `1604` (`events.go:67`), project it to the phone as an all-day yearly event anchored in a
     modern year (e.g., the year before today, or `2000`, which is also a leap year so February 29 stays valid), while
     remembering in the local ledger that the Quark master uses `1604`. Editing the title or reminder on the phone
     updates the Quark birthday without changing its `1604` sentinel or `kind`.
2. **Scoped edits and deletes (`This event`, `This and following`, `All events`):**
   - **Quark → Phone:**
     - `one` (excluded start + new one-off row): add `EXDATE` / cancel that single phone instance and insert the new
       one-off event.
     - `following` (old series shortened via `repeatUntil` + new series): update the old master's `UNTIL` and create
       the new master series on the phone.
     - `all`: update or remove the master series on the phone.
   - **Phone → Quark:**
     - **All events edited/deleted:** calls `PUT /calendar/events/:id` or `DELETE /calendar/events/:id`.
     - **Single occurrence deleted** (Android `STATUS_CANCELED` exception with `ORIGINAL_INSTANCE_TIME`, or iOS
       removed occurrence): calls `DELETE /calendar/events/:id/occurrence?scope=one&occurrenceStart=...`.
     - **Single occurrence edited** (iOS detached `EKEvent` with `occurrenceDate`, or Android exception row with
       `ORIGINAL_ID` / `ORIGINAL_INSTANCE_TIME`): calls `PUT /calendar/events/:id/occurrence?scope=one&occurrenceStart=...`
       and maps the newly returned Quark one-off `created.id` to that detached phone event in the ledger.
     - **This and following edited/deleted:** both iOS and Android represent this by shortening the old series' `UNTIL`
       and (for edits) inserting a new series starting on that date — which syncs cleanly as updating the old series'
       `repeatUntil` and creating the new series in Quark.
3. **Unsupported repeat rules created on the phone:**
   - If the user creates an event in Apple Calendar or Google Calendar with a rule Quark cannot represent yet (for
     example, hourly, `INTERVAL > 99`, `BYMONTHDAY=1,15`, or a custom yearly weekday rule), Quark **never deletes or
     corrupts the phone's event**.
   - The ledger records that phone event as `skipped_repeat`, skips pushing it until edited into a supported rule,
     and reports it in Sync using the exact same plain words `JN-CA-015` already uses: *"1 event repeats in a way
     Quark can't show yet."* (tappable to list the title and date).
4. **Deletes, 30-day recovery, and the bulk-wipe safety guard:**
   - Deleting an event on the phone calls Quark's normal soft-delete (`DELETE /calendar/events/:id` or `/occurrence`),
     never a hard delete. Every accidental delete on a phone lands in **Recently deleted** (`JN-CA-028`) for 30 days
     where anyone in the household can tap **Restore**.
   - Restoring an event in Quark brings it back in the next delta sync and puts it back on the phone.
   - **Bulk-wipe circuit breaker:** If the **Quark** calendar ID itself disappears from the phone (for example, the
     user deleted the calendar in iOS Settings or cleared Android Calendar Storage), or if a single sync pass sees a
     sudden mass disappearance (at least 10 synced events and >= 50% of the synced calendar gone at once without
     individual `DELETED=1` user actions), **sync refuses to delete anything on Quark**, pauses, and shows: *"Your
     phone's Quark calendar was removed. Nothing was deleted from your Quark."* with **Put events back** and **Keep
     sync off**.

### iOS and Android permissions and store disclosures

Quark currently targets **`IPHONEOS_DEPLOYMENT_TARGET = 15.0`** on iOS and **`minSdk = 24` / `targetSdk = 36`** on
Android.

| Platform | Manifest / `Info.plist` entries | Runtime prompt timing & behavior | Platform-specific details |
| --- | --- | --- | --- |
| **iOS** | `NSCalendarsFullAccessUsageDescription` (required on iOS 17+ for read + write) and `NSCalendarsUsageDescription` (iOS 15–16 fallback); `BGTaskSchedulerPermittedIdentifiers` adds `org.autobutler.quark.calendar-sync-refresh`; update `ios/Runner/PrivacyInfo.xcprivacy` if any new required-reason API is touched. | **Never asked at sign-in.** Shown only after the user taps **Turn on** and reads Quark's own plain-language sheet (*"Quark will make one calendar called 'Quark' in your phone's Calendar app..."*). Runtime branches on `@available(iOS 17.0, *)` to call `EKEventStore.requestFullAccessToEvents` (or `requestAccess(to: .event)` on iOS 15–16). | **App Store review note:** explain plainly why Full Access (not Write-Only) is requested: two-way sync must read events the user creates or edits inside the dedicated **Quark** calendar. Handle **Write-Only** or **Denied** cleanly as "Calendar access needed" with an **Open phone settings** button. |
| **Android** | `android.permission.READ_CALENDAR` and `android.permission.WRITE_CALENDAR` in `android/app/src/main/AndroidManifest.xml`. | **Never asked at sign-in.** Requested only when the user taps **Turn on** after Quark's pre-permission explanation. | Create the calendar with `CalendarContract.ACCOUNT_TYPE_LOCAL`, `VISIBLE = 1`, `SYNC_EVENTS = 1`, and perform sync reads/writes with `CALLER_IS_SYNCADAPTER=true`, `ACCOUNT_NAME`, and `ACCOUNT_TYPE` query parameters. That unlocks `DIRTY`, `DELETED`, `SYNC_ID`, and `SYNC_DATA1` **without** needing an Android `AccountManager` account, `AUTHENTICATE_ACCOUNTS`, or system sync-adapter boilerplate, and keeps events strictly on-device (never uploaded to Google). |

Both platforms also require adding a **Calendar** row to Section 3 of `docs/privacy-policy.md` explaining that Quark
reads and writes only its own **Quark** calendar and only when the user turns calendar sync on.

### Away from home, Remote Access, and background sync

- **While Quark is open (home or away):** Sync uses `ConnectionController` (`lib/controllers/connection_controller.dart`),
  which picks the home LAN address first (with local certificate pinning) and falls back automatically to the app's
  embedded `tsnet` Remote Access tunnel when away from home. While open, `EventsService` delivers live
  `calendar_changed` WebSocket events, triggering an immediate sync within seconds. On iOS, `EKEventStoreChangedNotification`
  triggers a push as soon as the user switches back from Apple Calendar.
- **While Quark is closed (background):**
  - **Android:** `WorkManager` runs a lightweight periodic calendar sync (every 30 minutes when `NetworkType.CONNECTED`)
    plus a `ContentUriTrigger` on `CalendarContract.Events.CONTENT_URI` (the exact pattern `PhoneBackupScheduler.kt:91-103`
    already uses for `MediaStore`), settling for 30–60 seconds so edits or voice-added events in Google/Samsung
    Calendar reach the Quark within a few minutes.
  - **iOS:** `BGAppRefreshTask` (`org.autobutler.quark.calendar-sync-refresh`, `earliestBeginDate` 15 minutes) wakes
    the headless Dart engine opportunistically. Apple controls the real cadence (typically every 30 minutes to a few
    hours depending on battery and app usage), and iOS does not wake closed apps immediately when Apple Calendar
    changes. Opening Quark always triggers an immediate sync on resume. Later, if silent push (`#1150`) ships as an
    optional enhancement, a silent notification can also wake iOS to pull a household change sooner.
  - **Headless Remote Access note:** Today `phoneBackupBackgroundMain()` (`lib/main.dart:60`) loads `AppSettings` and
    local TLS pins, but does not start `ConnectionController`. For away-from-home background calendar sync to work
    over Remote Access, the background calendar runner needs a short probe that tries the home address first and, if
    unreachable and Remote Access is paired and not paused, warms the embedded `tsnet` proxy (bounded to ~15 seconds so
    it stays inside iOS's ~30-second `BGAppRefreshTask` budget).
- **No connection (airplane mode, or away from home with Remote Access off):** The phone's **Quark** calendar remains
  100% readable and editable offline. Any event added or changed on the phone stays safely in the phone's calendar
  database and syncs automatically the next time the phone reaches home Wi-Fi or Remote Access.

## What a person sees (plain-language UI states)

Phone calendar sync appears in two natural places on iOS and Android (and is hidden on web and desktop, where the Sync
dialog keeps the existing calendar link, download, import, and followed calendars):

1. Top of **Calendar › Sync** (`CalendarSyncDialog`), above the read-only calendar link.
2. **Settings › General › Phone calendar**, right beside **Calendar alerts** (`CalendarAlertsSettingSection`) and
   **Morning summary** (`MorningSummarySection`).

| State | What the screen shows (plain language) | Actions |
| --- | --- | --- |
| **Off** | **Phone calendar** — *"Keep your Quark calendar in your phone's Calendar app. Events you add or change in either app stay in sync."* | **Turn on** |
| **Pre-permission sheet** (shown before the OS dialog) | **Sync with this phone's calendar?** — *"Quark will make one calendar called 'Quark' in your phone's Calendar app. Quark only reads and changes events inside that calendar — it never reads your other calendars."* | **Continue** · **Not now** |
| **iCloud-only iPhone notice** (only when iOS hides local calendars) | **Your iPhone keeps calendars in iCloud** — *"Apple Calendar on this iPhone stores calendars in your iCloud account. Synced Quark events would also be stored in iCloud. Your private events will stay in Quark only."* | **Use iCloud calendar** · **Cancel** |
| **On and synced** | **On** · *"Synced 5 minutes ago"* · Switches: **Include everyone else's events** (off by default), **Include my private events** (off by default; disabled with explanation on iCloud-backed iOS). Quiet tip: *"Tip: To add events by voice, choose Quark as your default calendar in your phone's Calendar settings."* | **Sync now** · **Turn off** |
| **Syncing** | *"Syncing with your phone's calendar…"* (small inline spinner) | — |
| **Waiting / Offline** (away from home without Remote Access, or no signal) | **Waiting to reach your Quark** · *"Last synced Tuesday at 4:15 PM. Events you add on your phone will sync as soon as you're connected."* | **Try now** · **Turn off** |
| **Permission turned off in phone settings** | **Calendar access is off** · *"Your phone isn't letting Quark reach the Calendar app. Allow Calendar access in your phone's Settings to keep syncing."* | **Open phone settings** · **Turn off** |
| **Skipped repeat on phone** | **Synced** · *"1 event on your phone repeats in a way Quark can't show yet."* (tapping opens a simple list of titles and dates, matching `CalendarImportSummary`) | **View** · **Sync now** |
| **Both-sides conflict copy created** | **Synced** · *"1 event was changed in both places, so both versions were kept."* | **Dismiss** |
| **Phone's Quark calendar removed (safety guard)** | **Sync paused** · *"Your phone's Quark calendar was removed. Nothing was deleted from your Quark."* | **Put events back** · **Keep sync off** |
| **Turning off** (confirmation) | **Turn off phone calendar sync?** — *"This removes the Quark calendar from this phone. Your events stay safe on your Quark."* | **Turn off** · **Cancel** |

## Backend and data shape

Keep the backend footprint small, additive, and compatible with every existing client:

1. **Monotonic `sync_version` column on `calendar_events` (one small migration):**
   - Add a `sync_version BIGINT NOT NULL DEFAULT 0` column backed by a PostgreSQL sequence (or atomic `nextval`) bumped
     on every create, update, soft-delete, restore, and privacy/people change on `calendar_events`.
   - Why a monotonic integer instead of `updated_at` timestamps: a Quark box on a home network can experience NTP
     clock adjustments or brief RTC drift after a power outage; a monotonic integer never goes backward and never
     misses two writes in the same millisecond.
   - Keep a lightweight tombstone or rely on existing 30-day soft-delete rows (`deleted_at`) plus a small
     `calendar_sync_tombstones (event_id, sync_version, hidden_from_non_owner, recorded_at)` table (purged after 30
     days alongside `PurgeDeletedEvents`) so the delta endpoint can report hard-purged rows and events that flipped
     to `private = true` cleanly without leaking any private event details.
2. **Delta sync endpoint — `GET /api/v0/calendar/sync?cursor=<token>&includeEveryone=<bool>&includePrivate=<bool>`:**
   - First sync omits `cursor` and returns all current household events matching the caller's visibility and requested
     scope (never followed calendars) plus the current `cursor`.
   - Subsequent syncs pass `cursor` and receive:
     - `cursor`: new opaque cursor (`sync_version` + scope hash),
     - `reset`: `true` if the cursor is older than the 30-day tombstone window or the scope changed (telling the phone
       to do a safe full reconcile without deleting anything on Quark),
     - `events`: `EventJSON[]` created or changed since `cursor` (carrying `syncVersion`),
     - `removedIds`: `int64[]` of event IDs deleted, purged, flipped to private by another owner, or no longer
       matching the requested scope since `cursor`.
3. **Optimistic concurrency guard on updates:**
   - Add optional `expectedSyncVersion` (`*int64`) to `PUT /api/v0/calendar/events/:id` and
     `PUT /api/v0/calendar/events/:id/occurrence`. Existing callers omit it and keep current behavior; the phone sync
     engine passes the last-synced `syncVersion` and receives `409 Conflict` with the current `EventJSON` when the
     server moved ahead, triggering the three-way merge cleanly.
4. **Idempotent creates:**
   - Add optional `clientUid` (`string`, max 255 chars, prefixed/namespaced per client) to `POST /api/v0/calendar/events`,
     stored in the existing `external_uid` column (which already has the live-event unique index
     `idx_calendar_events_external_uid`, migration `102_calendar_soft_delete.up.sql`). Re-sending the same `clientUid`
     returns `200 OK` with the existing event instead of creating a duplicate.
5. **Local sync ledger on the phone:**
   - Stored in the app's private application-support directory (excluded from iOS iCloud backup, matching
     `PhoneBackupUploads`, `ios/Runner/PhoneBackupBackground.swift:243`), keyed by `(host, account)`, deleted on
     sign-out or when sync turns off.

## What ships first (and when CalDAV makes sense)

- **Phase 1 — Ship first (Tickets 1–6 below):** Two-way phone calendar sync via the Quark app's in-repo EventKit and
  CalendarContract bridge (Option 2). Delivers two-way sync on both iOS and Android with nothing else to install,
  works over home Wi-Fi and Remote Access, protects private events, and keeps deletes safely inside **Recently
  deleted**.
- **Phase 2 — Optional later (not scheduled yet):** A CalDAV server inside `quark` (Option 1), only if desktop users
  (Apple Calendar on Mac, Thunderbird) ask for two-way desktop sync. It should wait for `#3700` (WebDAV) so both
  protocols share one per-app password model, brute-force lockout, and LAN/TLS setup story rather than building a
  second authentication scheme.
- **Unchanged companion features:** The revocable read-only calendar link (`#4872`, `#4875`), `.ics` import/export
  (`#4878`, `#4880`), and followed external calendars (`#4882`, `#4885`) stay as they are.

## Deliberately not covered

- **Reading or importing the person's other phone calendars (iCloud, Gmail, work).** One-time `.ics` import
  (`JN-CA-015`) and followed links (`JN-CA-018`) already cover bringing outside calendars into Quark without asking
  Quark to read every private calendar on a user's phone.
- **Signing in to Google Calendar or Microsoft Outlook cloud APIs from Quark.** Ruled out by `#4812` ("no account
  with anyone else").
- **Creating multiple calendars on Quark.** `#4806` keeps one shared household calendar with **Who** labels.
- **Attendees, RSVPs, and email invitations.** Quark has no mail server (`#4806`); event RSVPs in chat are `#3564`.
- **Two-way sync on web or desktop apps.** Web and desktop users use Quark's Calendar page or the read-only calendar
  link until Phase 2 (CalDAV) is requested.

## Follow-up build tickets

Stacked backend-first so each pull request is small, testable, and independently reviewable:

1. **`backend: add calendar delta-sync endpoint, idempotent client UIDs, and optimistic concurrency checks`** —
   **Size: M.**
   Add the `sync_version` column/sequence and 30-day sync tombstone tracking migration, `GET /api/v0/calendar/sync`
   (scoped by `Event.VisibleTo`, `includeEveryone`, `includePrivate`, never followed calendars, with `reset` fallback
   past 30 days), optional `expectedSyncVersion` (`409 Conflict` with current `EventJSON`) on
   `PUT /calendar/events/:id` and `/occurrence`, and optional idempotent `clientUid` on `POST /calendar/events`.
   Cover private-event flip tombstones, soft-delete/restore round-trips, `409` conflicts, and retry idempotency in Go
   unit and integration tests.
   **Difficulty: standard (well-scoped schema migration, SQL queries, and HTTP handlers following existing
   `internal/calendar` patterns).**

2. **`mobile: add native phone calendar bridge channels for iOS (EventKit) and Android (CalendarContract)`** —
   **Size: L.**
   Add the `org.autobutler.quark/phone_calendar` method channel behind `lib/services/phone_calendar.dart`
   (`_io.dart` / `_stub.dart`), matching `local_alerts_io.dart`: permission status/request (iOS 17+ full access with
   iOS 15–16 fallback; Android `READ_CALENDAR` + `WRITE_CALENDAR`), dedicated **Quark** calendar create/find/delete
   (iOS `EKSourceType.local` detection with explicit source reporting; Android `ACCOUNT_TYPE_LOCAL` +
   `CALLER_IS_SYNCADAPTER` + `VISIBLE=1` + `SYNC_EVENTS=1`), event/recurrence/exception CRUD, `DIRTY`/`DELETED`
   inspection on Android, `EKEventStoreChangedNotification` on iOS, and `Info.plist` / `AndroidManifest.xml` entries.
   **Difficulty: hard (platform-specific EventKit iCloud-source behavior, Android `CALLER_IS_SYNCADAPTER` and
   recurring-exception quirks across iOS 15–18+ and Android 7–16).**

3. **`mobile: build two-way calendar sync engine, conflict handling, and local sync ledger`** — **Size: L.**
   Implement the pure-Dart sync engine and per-`(host, account)` local ledger (with injectable `PhoneCalendar` and
   `CalendarService` interfaces for thorough unit tests): three-way diffing, Quark-only metadata preservation,
   edit-beats-delete, title/time conflict copy creation, recurrence and `1604`-year birthday/anniversary mapping,
   scoped occurrence edits/deletes, unsupported-repeat skip list, soft-delete propagation, bulk-wipe circuit breaker,
   iCloud-source private-event guard, and sign-out cleanup. Stacked on Tickets 1 and 2.
   **Difficulty: hard (stateful three-way sync, recurrence-exception edge cases, and data-loss safety invariants).**

4. **`frontend: add Phone calendar sync UI, plain-language status, scope switches, and alert deduplication`** —
   **Size: M.**
   Add the Phone calendar sync section to `CalendarSyncDialog` and **Settings › General**, the pre-permission sheet,
   the iCloud-only iPhone confirmation dialog, the **Include everyone else's events** and **Include my private
   events** switches, skipped-repeat and conflict-copy notices, bulk-wipe recovery prompt, and `CalendarAlertsController`
   coordination so per-event local alerts pause automatically while phone sync is healthy and resume if sync stops.
   Add widget and controller tests covering every state and large text scaling. Stacked on Ticket 3.
   **Difficulty: standard (UI states, Settings/Sync wiring, and `CalendarAlertsController` coordination with widget
   tests).**

5. **`mobile: add background phone calendar sync wakes (iOS BGAppRefreshTask and Android WorkManager)`** —
   **Size: M.**
   Register `org.autobutler.quark.calendar-sync-refresh` on iOS (`BGAppRefreshTask`) and a periodic +
   `CalendarContract.Events.CONTENT_URI` `ContentUriTrigger` worker on Android (mirroring
   `PhoneBackupBackground.swift` and `PhoneBackupScheduler.kt`), with a bounded home-then-remote probe so background
   sync works over embedded Remote Access when away from home. Stacked on Ticket 3.
   **Difficulty: standard (reuses Quark's existing headless Flutter background-wake architecture on iOS and Android).**

6. **`docs: update privacy policy and calendar user journeys for phone calendar sync`** — **Size: S.**
   Add the Calendar permission row to `docs/privacy-policy.md` Section 3, add `JN-CA-031` (Turn on two-way phone
   calendar sync, add an event in the phone's calendar, recover from a deleted event, and turn sync off) to
   `docs/user-journeys/calendar.md`, and mark this design doc Built. Stacked on Tickets 4 and 5.
   **Difficulty: mechanical (straightforward documentation update once Tickets 4 and 5 land).**

*(Optional Phase 2, unscheduled: `backend: CalDAV server for desktop calendar clients`, Size L, Difficulty: hard —
only if requested after `#3700` WebDAV lands shared app passwords and TLS guidance.)*

## Open questions for Brandon and James

1. **Option 2 first, with in-repo native channels (`EventKit` + `CalendarContract`)?** Confirm shipping the in-app
   phone calendar bridge first (and deferring CalDAV until after `#3700`), and confirm writing focused Swift/Kotlin
   channels matching `LocalAlertsChannel` / `PhoneBackupBackground` rather than depending on `device_calendar` or a
   community fork.
2. **iPhones where iCloud Calendar hides local calendars:** When iOS exposes no `EKSourceType.local` source, confirm
   showing the plain-language iCloud warning and allowing opt-in to an iCloud-backed **Quark** calendar (with private
   events hard-blocked on that source) — vs. refusing phone sync altogether on iCloud-enabled iPhones.
3. **True same-field time/title conflicts:** Confirm keeping Quark's version on the original event and saving the
   phone's version as `"<Title> (from phone)"` so no appointment is ever silently overwritten — vs. simpler
   newest-timestamp-wins with no duplicate copy.
4. **Default scope (`forMe` + private events off):** Confirm starting phone sync on the person's own + household
   events (with **Include everyone else's events** and **Include my private events** both off by default).
5. **Double-alert handling:** Confirm letting the phone's Calendar app deliver event reminders (and automatically
   pausing duplicate per-event local alerts in `CalendarAlertsController`, while keeping **Morning summary** in
   Quark) whenever phone sync is on and healthy.
6. **Backend delta sync migration:** Confirm adding `sync_version` + 30-day sync tombstones (`Ticket 1`) so phone
   sync handles offline deletes, privacy flips, and appliance clock jumps cleanly.
