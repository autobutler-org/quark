# Public holidays on the calendar

<!-- cspell:ignore vacanza commenthol holidata Nager Calendarific rickar hebcal hijri OGL Länder settingsutil usersettingsutil eventbus holidaysdata hideHolidays Elrond caldata Licence Juneteenth Rosh Hashanah Fitr Adha Ashura Holi Maha Shivaratri Janmashtami Navaratri -->

**Status: Proposed** (#4887, part of #4812 under #4806). The owner delegated the tool choice; no app code is changed
in this pull request, and the product and licensing calls at the end wait for sign-off from Brandon, James, and
Elrond before the follow-up build tickets are worked.

## The problem

Today, Quark's calendar shows no public holidays unless someone hunts down an outside calendar link and follows it by
hand. Every other calendar a family has ever used shows them, and *"is the doctor's office or bank open on Monday?"*
is one of the most common reasons a person opens a calendar at all.

Four rules from #4806 govern how holidays fit Quark:

- **Works with no internet and no outside account.** Nothing leaves the home, no third-party service is contacted at
  runtime, and no subscription is required.
- **Plain language everywhere.** The people using Quark are not engineers. The interface never says iCal, ICS,
  ISO 3166, RRULE, or feed — it says **Public holidays**, **Country or region**, and **Show holidays**.
- **A household calendar is sparse and calm.** Holidays are quiet background context, never clutter that buries a
  family's real plans or makes an empty week look busy.
- **No new database tables and no new runtime dependencies.** Holidays are reference data, not household events.

## The decision in short

1. **Where the data comes from — bundled per-country compressed files embedded in the Quark binary, generated from
   `vacanza/holidays` (MIT).** Following Quark's existing offline place-name table (`scripts/generate-places.bash`
   and `internal/photos/places.tsv.gz`), a pinned generation script exports a rolling 10-year window of holiday dates
   into tiny per-country gzipped files embedded via `//go:embed`. At runtime the Quark needs no internet, no Python,
   no new Go modules, and no new Dart packages, and decompresses only the country or countries the household picked.
   The Go provider sits behind one small interface so pure-Go rule calculations (Option 2 in #4887) can replace any
   country's data file later without touching the API or the app.
2. **How the household picks them — once in Settings, with an optional state or province, plus opt-in religious and
   observance calendars.** Off until turned on so Quark never silently guesses the wrong country. When an admin opens
   **Settings > Apps > Calendar > Holidays**, the app pre-selects the country from the device's region so turning it
   on is one tap, with an optional **State, province, or region** picker underneath and room for up to five countries
   (for cross-border households). Optional country observances and standalone religious or cultural calendars sit in
   the same screen, all off by default. Any household member can hide or show holidays for themselves with one switch.
3. **How holidays show — a separate read-only layer, never editable and never counted as household events.** Holidays
   never live in `calendar_events`, cannot be edited, dragged, or deleted, never appear in **Recently deleted**, never
   export in `quark.ics`, never fire reminders or empty-day morning summaries, and never turn an empty day, week, or
   month into a busy one. They draw in their own quiet outlined style using dedicated `QuarkTokens`, never reusing
   household person colors.
4. **Search, agenda, Upcoming, and Print.** Searching *"Thanksgiving"* or *"Easter"* finds matching holidays in a
   quiet **Holidays** section beneath **Coming up** so household events always stay first. List view shows holidays
   as a subtle banner without adding event dots or hiding the jump link to the next real appointment. Upcoming does
   not list empty holiday days as cards — it only annotates days that already have a household event. Printing adds an
   **Include holidays** switch so anyone can print a clean schedule without them.

## What exists today on `origin/main`

All five earlier child epics of #4806 (#4807–#4811) and all six build tickets of #4812 (#4872–#4885) have already
landed on `origin/main`, including James's calendar PRs (#4982, #5003, #5009, #5020, #5021, #5025, #5026, #5027,
#5037, #5042, #5043, #5044, #5213). There are no open calendar PRs on GitHub with overlapping changes.

| Area | Shipped on `origin/main` | Where it lives |
| --- | --- | --- |
| Household & followed events | One shared calendar plus followed read-only external calendars (`ReadOnly: true`, up to 20 per account, refreshed on a schedule) | `internal/calendar/events.go`, `followed.go`, `routes.go` |
| Calendar link & `.ics` export | `GET /api/v1/calendar/ical` exports household events only; followed calendars are explicitly left out (`ExportICal`, `events.go:801`) | `internal/calendar/handlers.go`, `events.go`, `ical.go` |
| Search | `GET /api/v1/calendar/events/search?q=` (min 2 chars, max 50 events, `nextOccurrence`/`previousOccurrence`); grouped into **Coming up** and **Earlier** | `internal/calendar/search.go`, `lib/controllers/calendar_search_controller.dart`, `packages/quark_widgets/lib/src/calendar/calendar_search_results.dart` |
| Five calendar views & empty states | List (phone default, `AgendaEmptyWeek` + `nextAfterWeek`), Day (`"Free day"`), Week, Month (wide empty notice; phone dots capped at 3 + `MonthDayList`), Upcoming (`upcomingPageSize = 20`, `"Nothing coming up"`) | `lib/controllers/calendar_controller.dart`, `lib/widgets/calendar/calendar_body.dart`, `packages/quark_widgets/lib/src/calendar/` |
| Reminders & morning summary | Due reminder bar, notifications bell, phone local alerts, and daily morning summary (skips days with no events) | `internal/calendar/reminders.go`, `lib/controllers/calendar_alerts_controller.dart`, `morning_summary_controller.dart` |
| Printing | Month grid (landscape) and List (portrait) PDF with Large print, black-and-white friendly | `lib/utils/calendar_print_document.dart`, `lib/widgets/calendar/calendar_print_dialog_host.dart`, `packages/quark_widgets/lib/src/calendar/calendar_print_dialog.dart` |
| Settings & theme tokens | Household settings in `settings` (`settingsutil`), per-account settings in `user_settings` (`usersettingsutil`), Settings > Apps > Calendar (`SettingsAppsTab`), 6 person colors + `householdEventColor` | `pkg/util/settingsutil/`, `pkg/util/usersettingsutil/`, `lib/widgets/settings/settings_apps_tab.dart`, `packages/quark_widgets/lib/src/theme/quark_tokens.dart` |
| Photo frame | Display session polls `GET /api/v1/calendar/events` for today and tomorrow | `internal/server/frame/assets/frame.js`, `internal/calendar/handlers.go` |
| Offline embedded data precedent | `scripts/generate-places.bash` builds `internal/photos/places.tsv.gz` (88 KiB), embedded via `//go:embed` and parsed once on first use | `scripts/generate-places.bash`, `internal/photos/locations.go:409` |

## 1. Where holiday data comes from (no cloud dependency)

Issue #4887 frames three paths: **(1) ship holiday data with Quark**, **(2) compute holidays from rules in code**,
or **(3) follow a curated list of outside holiday calendar links**.

### Candidate comparison

| Candidate | Model | License | Coverage (countries, regions, religious) | Runtime deps & footprint | Verdict |
| --- | --- | --- | --- | --- | --- |
| **Generated per-country `.tsv.gz` from `vacanza/holidays`** **(recommended)** | Option 1 (shipped data, Option 2 ready) | **MIT** | **250 countries** (ISO 3166-1), **ISO 3166-2 states/provinces**, public/bank/optional/observance categories, Christian/Hebrew/Islamic/Hindu/Chinese/Buddhist calendars; updated 1st & 3rd Tuesday each month | **Zero runtime deps** (Python used only at manual regen time); ~200–450 KiB compressed in binary for 10 years; ~5–20 KiB RAM for 1–3 active countries | **Choose.** Best coverage, clean MIT license, exact match for `places.tsv.gz` pattern |
| **Pure Go `github.com/rickar/cal/v2`** | Option 2 (Go rules) | BSD-3-Clause | **~49 countries**, national level **only** (no US states, Canadian provinces, German Länder, UK nations); no Hebrew, Islamic, Chinese, or Hindu calendars; no proclamation holidays | Small Go module, zero external files | **Not enough alone.** Breaks UK, Canada, Germany, Australia, and cross-border homes; useful reference if pure-Go fallback rules are added later |
| **Pure Dart (`world_holidays` on pub.dev, etc.)** | Client-side data/rules | MIT / Apache-2.0 | **~10 countries** in `world_holidays`; fragmented single-country packages | Dart dependency; logic lives in app instead of Quark | **Rejected.** Thin coverage and wrong architectural layer — server search, photo frame, and all clients need one shared source of truth on the Quark |
| **Bundled ICS files (Thunderbird `media/caldata/autogen/*.ics`)** | Option 1 (ICS per country) | Website repo is MPL-2.0, **but files are generated from commercial Calendarific API** | ~100 countries, national only, inconsistent regional/religious support | Larger & noisier than TSV (full VCALENDAR/VEVENT boilerplate per holiday) | **Rejected.** Calendarific provenance creates commercial redistribution and ToS risk |
| **`commenthol/date-holidays`** | Option 1/2 (YAML/JSON rules) | ISC code, **CC BY-SA 3.0 / 4.0 data** (derived from Wikipedia) | 200+ countries, ISO 3166-2 subdivisions, Hebrew/Islamic/Chinese rules | Node/JS ecosystem (would still need build-time export or Go port) | **Rejected.** ShareAlike data license adds copyleft friction in an MIT-0 repository |
| **`Nager.Date`** | Option 1/2 (.NET library / API) | MIT source, **GitHub Sponsors commercial license key** required for offline NuGet/Docker | 200+ countries, subdivisions, public/bank/observance | .NET ecosystem | **Rejected.** Sponsor-gated offline licensing terms are a poor fit |
| **`holidays/definitions` (Ruby YAML)** | Option 1/2 (YAML rules) | MIT | ~50–60 countries, limited non-Western and lunar coverage | Needs Go rule interpreter or build-time export | **Rejected.** Narrower coverage than `vacanza/holidays` for the same build-time effort |
| **`hebcal-go`** (for Jewish calendar) | Option 2 (Go rules) | **GPL-2.0** | Comprehensive Jewish calendar | Direct Go module | **Rejected.** GPL-2.0 is incompatible with linking into Quark's MIT-0 Go binary |
| **Option 3: Followed public holiday links (#4882)** | Online subscription | **Varies — mostly restrictive** (see below) | Broad, varies by provider | Needs internet; depends on external uptime & URLs | **Not default.** Users remain free to paste any link into **Follow a calendar** on their own |

### Option 3 sources and terms (explicit check requested in #4887)

If Quark curated or shipped links to outside holiday calendars, every source carries a catch:

- **Google Calendar public holiday `.ics` feeds** (`group.v.calendar.google.com`): Google states its holiday data is
  sourced from third-party commercial providers. Google's Terms of Service permit personal subscription, not
  redistribution, scraping, or bundling as a product data pipeline, and automated polling risks rate limits or blocks.
- **Apple iCloud holiday calendars:** Governed by Apple Media Services terms; not licensed for third-party
  redistribution or embedding.
- **Thunderbird holiday `.ics` calendars** (`thunderbird.net/calendar/holidays`): Auto-generated by
  `build_calendar.py` against the commercial **Calendarific** API; redistribution rights for downstream commercial
  products are unsettled and have been raised in upstream issues.
- **Government feeds (such as GOV.UK `gov.uk/bank-holidays.json`):** Cleanly licensed (Open Government Licence v3.0
  with attribution), but exist only for a handful of countries in incompatible formats — maintaining per-government
  scrapers would be brittle and still require internet access.

**Conclusion on Option 3:** Quark should not hardcode or endorse outside holiday calendar links. Because #4882 and
#4885 already shipped, any household that wants a specific external holiday, school-term, or municipal calendar can
still paste its link into **Sync with other calendar apps > Follow a calendar**.

### Why `vacanza/holidays` build-time generation + `//go:embed` wins

1. **Zero runtime cloud, zero runtime dependencies.** A pinned script (`scripts/generate-holidays.py`, run manually via
   `make generate/backend/holidays`, never by CI — the exact workflow of `scripts/generate-places.bash`) runs
   `vacanza/holidays` at a pinned version and writes deterministic, sorted, gzipped files under
   `internal/calendar/holidaysdata/`. The Quark appliance never installs Python, never talks to the internet, and
   adds zero new Go or Dart runtime dependencies to `go.mod`, `pubspec.yaml`, or `govulncheck`.
2. **Tiny memory and binary footprint.** Storing one small `.tsv.gz` file per country inside `//go:embed data/*.tsv.gz`
   means the Quark only decompresses the 1–5 countries a household actually enabled (a few kilobytes of heap), instead
   of loading all 250 countries into memory on a 2–4 GiB SBC. Across a 10-year window, a single country's national +
   subdivision table compresses to roughly 1–6 KiB; all 250 countries together sit around 200–450 KiB compressed
   (comparable to `places.tsv.gz` at 88 KiB).
3. **Handles real-world quirks that pure rules miss.** Government-proclaimed one-off holidays (elections, coronations,
   new statutory days like Juneteenth's 2021 adoption or Canada's National Day for Truth and Reconciliation), country-
   specific weekend substitute rules, and lunar/lunisolar holidays are maintained upstream by `vacanza/holidays`
   contributors across 250 countries.
4. **Built for Option 2's hybrid upgrade path (#4887).** `internal/calendar` reads holidays through a single
   `HolidayProvider` interface (`Occurrences(from, to time.Time) []Holiday`). If Quark ever wants pure-Go rule
   calculators for fixed/Easter/Nth-weekday countries (for example, as an indefinite fallback past the bundled year
   horizon), any country can switch from embedded data to Go rules without changing the API, settings, or Flutter app.

### License check (for Elrond)

- **Quark's license:** MIT No Attribution (`LICENSE`).
- **Upstream tool and definitions:** `vacanza/holidays` is **MIT** — permissive, commercial-friendly, no ShareAlike
  obligation, no commercial sponsor key, and no GPL/LGPL runtime linkage.
- **Generated data:** The committed files contain factual statutory holiday dates, standard English holiday names,
  ISO country/subdivision codes, and category labels. While factual dates are generally not copyrightable, curated
  names, groupings, and translations may carry copyright — so `internal/calendar/holidaysdata/` should include a
  `NOTICE` file (and an entry in Quark's third-party notices) carrying `vacanza/holidays`'s MIT copyright and
  permission notice.
- **Rejected license risks avoided:** `commenthol/date-holidays` (CC BY-SA 3.0/4.0 ShareAlike data), Thunderbird's
  autogenerated `.ics` files (Calendarific API provenance), `Nager.Date` (commercial sponsor key for offline use),
  and `hebcal-go` (GPL-2.0).

Elrond should confirm that build-time generation from MIT-licensed `vacanza/holidays` with retained MIT attribution is
approved for Quark releases.

### How holiday data updates (and ages offline)

- **Bundled horizon:** Every refresh exports a **rolling 10-year window**: `currentYear - 2` through
  `currentYear + 8` (for example, **2024–2034** in a 2026 release). That covers looking back at recent years,
  planning several years ahead, and capturing newly proclaimed holidays without bloating the binary.
- **Refresh cadence:** `vacanza/holidays` cuts stable releases on the 1st and 3rd Tuesday of each month. Maintainers
  bump the pinned version in `scripts/generate-holidays.py` and run `make generate/backend/holidays` on a calm
  cadence (for example, once a quarter or before a release when a major holiday change happens), committing the
  deterministic diff. CI does not hit the network or run Python.
- **Reaching devices in the field:** NixOS appliances receive updated data automatically on their next signed OTA
  update (`nix/modules/ota.nix`); container hosts get it when they pull the next image.
- **Graceful offline aging:** If a home never updates its Quark and scrolls past the last bundled year (e.g., into
  2035 on a 2026 release), the calendar never errors or breaks — dates beyond the window simply show no holidays.
  Once the device's clock is within 12 months of the last bundled year, **Settings > Apps > Calendar > Holidays**
  shows a calm note: *"Holiday dates are included through 2034. Update your Quark for later years."*

### Holiday names and language

Quark's interface is currently English across all devices (`lib/controllers/calendar_controller.dart:69`). In v1, the
generator exports English holiday names (`en_US`) so every holiday reads naturally alongside English calendar headings
and labels. The embedded format includes a versioned catalog header so per-locale name files can sit beside English
without changing settings or API contracts once Quark adds app localization.

## 2. How the household picks countries, regions, and religious or observance calendars

### Plain-language user flow

A family should never have to learn what a "calendar subscription" or "country code" is to see holidays.

- **Off until turned on, one tap to start.** A brand-new Quark does not guess and silently enable US holidays for a
  family in Toronto or Dublin whose phone happens to be set to `en_US`. Instead, when an admin opens **Settings >
  Apps > Calendar > Holidays**, the app reads the device's region (`locale.countryCode`, the same source
  `firstWeekdayForLocale` already uses in `lib/controllers/calendar_controller.dart:73`) and offers a one-tap start:
  **"Turn on public holidays for United States"** (or whatever region the device reports), with **"Choose another
  country"** right beside it.
- **Optional state, province, or region (included in v1).** In many countries — the UK (England & Wales, Scotland,
  Northern Ireland), Canada (provinces), Germany (states), Australia (states), Switzerland (cantons), and the US
  (states) — regional statutory holidays are the whole point of asking *"is it open on Monday?"*. Right beneath a
  chosen country, if that country has regional holidays in the dataset, Settings shows an optional **State, province,
  or region** picker defaulting to **"Whole country only"** (national holidays). Picking e.g. **Scotland** or
  **Ontario** adds that region's statutory holidays automatically without duplicating national ones.
- **More than one country (cross-border households).** Many households span two countries (family abroad, border
  commuters, dual nationals). Settings offers **Add another country** up to **5** entries.
  - When **one** country is enabled, holidays show their clean title: `"Thanksgiving Day"`, `"Boxing Day"`.
  - When **two or more** countries are enabled and a holiday comes from only one of them (or differs by country), the
    holiday detail sheet always names the country, and on the calendar grid a compact country suffix appears only when
    needed to tell them apart (for example, `"Thanksgiving Day (Canada)"` vs `"Thanksgiving Day (United States)"`, or
    each holiday carries its country name in its accessible label).
- **Country observances (optional, off by default).** Days that are widely noted but not bank/public holidays (such
  as Valentine's Day, Mother's Day, Father's Day, or Halloween, where the dataset marks them as `observance` /
  `optional`) are kept **off by default** behind a simple **"Include non-public observances"** switch per country, so
  statutory public holidays stay trustworthy for answering *"is the bank open?"*.
- **Religious and cultural calendars (optional, off by default).** In the same Settings screen, under a separate
  **Religious and cultural calendars** section, admins can turn on standalone opt-in calendars using the exact same
  read-only holiday layer:
  - **Christian (Western)** — Ash Wednesday, Palm Sunday, Good Friday, Easter, Ascension, Pentecost, Christmas, etc.
  - **Christian (Orthodox)** — Orthodox Good Friday, Orthodox Easter, Epiphany, etc.
  - **Jewish** — Rosh Hashanah, Yom Kippur, Sukkot, Hanukkah, Passover, Shavuot, etc.
  - **Islamic** — Ramadan start, Eid al-Fitr, Eid al-Adha, Islamic New Year, Ashura, etc.
  - **Hindu** — Diwali, Holi, Maha Shivaratri, Janmashtami, Navaratri, etc.
  - **Lunar / Chinese** — Lunar New Year, Lantern Festival, Dragon Boat Festival, Mid-Autumn Festival, etc.
  - **Lunar date disclosure:** For Islamic calendars (and any holiday whose date shifts with local moon sighting),
    both Settings and the holiday detail sheet show a quiet one-line note: *"Dates follow the standard lunar calendar
    and may shift by a day based on local moon sighting."*
  - **Phasing:** Issue #4887 notes that religious and cultural calendars share the same shape and can follow public
    holidays. Designing them into the exact same settings schema and data pipeline now lets statutory public holidays
    (country + state/province) ship first in Tickets 1–5 and religious/observance calendars land cleanly as Ticket 6.

### Who changes what (household vs personal)

| Control | Who can change it | Where it lives | Sync scope |
| --- | --- | --- | --- |
| Which countries, regions, and religious/observance calendars are turned on | **Admin** (members see the active list read-only, matching `Shared library` in `SettingsAppsTab`) | **Settings > Apps > Calendar > Holidays** | Whole household (`settings` table, publishes `calendar_changed`) |
| **Show holidays** (on/off) | **Every signed-in person**, independently | **Settings > Apps > Calendar > Holidays** *and* inside Calendar's **Sync with other calendar apps** dialog (right beside followed calendars) | That person's own account across all their devices (`hideHolidays` in `/settings/me`, matching `hiddenCalendars`) |

Putting the one-tap **Show holidays** switch in both Settings and Calendar's Sync/Calendars dialog means a person
looking at a busy month can turn holidays off in two taps without leaving Calendar, and their choice follows them to
their phone and laptop.

## 3. How holidays show on the calendar

### Separate read-only layer (the core invariant)

Holidays are **never** stored as rows in `calendar_events` and **never** treated as the household's events.

- **Never editable or movable:** Holidays have no Edit, Delete, or Move actions. `CalendarTimeGrid` ignores drags and
  keyboard moves on them. They never appear in **Recently deleted** (#4828) and can never be marked private.
- **Calm detail view on tap (`CalendarHolidayView`):** Tapping a holiday opens a small read-only sheet showing:
  - the holiday's title and date;
  - where it comes from and what kind it is (for example, *"United States · Public holiday"*, *"Scotland · Regional
    public holiday"*, or *"Jewish calendar · Observance"*);
  - the quiet moon-sighting note for lunar holidays, when applicable;
  - **Close** and **Add an event on this day** (opens the new-event form pre-filled for that date). Unlike a followed
    school calendar (`CalendarFollowedEventView`), holidays do **not** offer **Copy to my calendar** — nobody wants an
    editable duplicate of *"Labor Day"*; they want to add *"Cookout with the neighbors"* on Labor Day.
- **Never exported in `quark.ics`:** Directly answering #4887, `GET /api/v1/calendar/ical` never includes holidays.
  Apple Calendar, Google Calendar, and Thunderbird already have built-in holiday layers, so exporting holidays would
  create duplicate holidays in every subscribed app.
- **Never fires reminders, bell notices, or empty-day morning summaries:** `ListReminders`,
  `CalendarController.dueReminder`, `CalendarAlertsController`, and `MorningSummaryController` ignore holidays. A day
  with only a holiday never triggers a morning summary notification.

### Visual design (distinct in shape and color)

Holidays must never compete with a family's own plans or borrow any person's calendar color:

- **Dedicated semantic tokens on `QuarkTokens`:** Never use `eventColors[0..5]` or `householdEventColor`. Add quiet
  holiday tokens (`holidaySurface`, `holidayBorder`, `holidayForeground`) to `QuarkTokens.light`, `QuarkTokens.dark`,
  `QuarkTokens.highContrastLight`, `QuarkTokens.highContrastDark`, and `QuarkThemeColor.tokensFor` — a soft, muted
  neutral/slate tint that clears WCAG AA text contrast and WCAG 1.4.11 non-text border contrast in every theme.
- **Different shape as well as color (accessible for color blindness):** Household all-day events are solid tinted
  bars (`color.withValues(alpha: 0.24)` with medium-weight text). Holidays render as a **quiet outlined pill** (thin
  hairline border, subtle recessed surface, secondary-weight text, and a small subdued holiday/flag icon where room
  allows), sitting in a compact slot at the top of the day's all-day area.
- **Large text and touch targets:** Holiday pills follow `CalendarEventChip.barHeightOf` (#4869) so large system font
  sizes never clip text, and honor `wantsTouchTargets` (#2939) for 48 dp touch targets on phones.
- **Screen readers:** Spoken label reads `"<Title>, public holiday"` (or `"<Title>, observance"`), never just
  `"<Title>, all day"`.

### Behavior across every view, filter, and surface

| View / surface | How holidays show | Empty-state & counting rule |
| --- | --- | --- |
| **Month (desktop / tablet)** | Quiet outlined pill at the top of the day cell, above household events | **Not counted as household events.** A month with only holidays still shows `"Nothing planned this month"` + **Add an event**. |
| **Month (phone)** | No solid event dot (never counted toward `CalendarMonthGrid.maxDots = 3`). A subtle muted outline ring or quiet date-number accent marks holiday dates on the grid; tapping the date shows the holiday banner at the top of `MonthDayList` | A holiday-only date still shows `"Nothing on this day"` + **Add an event** under the quiet holiday banner. |
| **Week & Day (`CalendarTimeGrid`)** | Quiet outlined pill in the all-day row above household all-day events; never draggable | A Day with only a holiday still shows `"Free day"` + **Add an event** over the timeline. |
| **List (`CalendarAgendaList`, phone default)** | Quiet single-line banner directly under `AgendaDayHeader`, above household events; no solid event dot in `AgendaWeekStrip` | A day with only a holiday still says `"No events"`. A week with only holidays still shows `AgendaEmptyWeek` (`"Nothing this week"` + `"Next: …"` jump link) with a compact one-line holiday note inside it (e.g., *"Holidays this week: Mon · Memorial Day"*) so the user sees the holiday *and* keeps the jump link to their next real appointment. |
| **Upcoming (`CalendarUpcomingList`)** | **Does not create cards for empty holiday days.** When a day *already* appears in Upcoming because the household has an event on it, the day header quietly appends the holiday name (e.g., `"Thu, Nov 26 · Thanksgiving Day"`). | Never steals slots from `upcomingPageSize` (20) and never suppresses `"Nothing coming up"`. |
| **Person filter (`Everyone` / `My events` / `<Person>`)** | Holidays stay visible under every person filter (knowing Monday is a bank holiday still matters when viewing only Sam's week), and hide everywhere when **Show holidays** is off. | Never belongs to a person and never shows person avatars. |
| **Print (`CalendarPrintDialog` & PDF)** | Adds an **`Include holidays`** switch to `CalendarPrintDialog` (shown only when holidays are enabled and visible; defaults to on when visible, off/hidden when hidden). Prints in smaller italic/muted type with a hairline rule and no solid color bar (black-and-white friendly). | Unchecking **Include holidays** strips holidays completely from the PDF. In List printouts, holiday-only days do not stop `"Nothing planned."` from showing when the household has no events. |
| **Photo frame (`/frame`)** | Unchanged in v1 because `/frame` reads `GET /api/v1/calendar/events` and holidays live on their own endpoint. | Never crowds the frame's today/tomorrow agenda. A later optional polish can read today's holiday name as a quiet subtitle beside the date. |

## 4. Search behavior

Asking *"when is Thanksgiving this year?"* or *"when is Easter?"* is a natural calendar search. Holidays should answer
those questions without drowning out household events:

- **API:** `GET /api/v1/calendar/events/search?q=...` gains an optional additive `holidays` field alongside `results`
  (old clients ignore unknown JSON fields). When the household has holidays enabled and the caller has not set
  `hideHolidays`, the Quark searches enabled holiday calendars across **`[today - 1 year, today + 2 years]`**,
  matching `q` case-insensitively against the holiday title and region/calendar label.
- **Separate cap:** Holiday matches are capped separately at **10** (deduplicated by holiday name + source, each
  carrying `nextOccurrence` and `previousOccurrence`, mirroring `SearchResultJSON`) so holidays never displace any of
  the up to 50 household event matches (`MaxSearchResults`).
- **UI (`CalendarSearchResults`):** Holidays appear in their own quiet **`Holidays`** section placed **below**
  **`Coming up`** and **above** **`Earlier`**. Searching *"Thanksgiving"* shows *"Thanksgiving dinner at Mom's"* first
  under **Coming up**, then *"Thanksgiving Day · Thu, Nov 26, 2026"* under **Holidays**. Searching *"Easter"* when no
  household event mentions Easter returns the holiday cleanly instead of `"No events match"`.
- **Tap action:** Tapping a holiday search result closes search and opens that date in Day view (matching
  `_openSearchResult` in `lib/pages/calendar_page.dart:386`), where the user sees the holiday and can add an event.

## 5. Storage, data format, and API shape

### No new database tables

- **Household setting:** One existing-table row in `settings` (`pkg/util/settingsutil`), key `calendar.holidays`,
  stored as compact JSON:
  ```json
  {
    "countries": [
      {"code": "US", "subdivision": "CA", "observances": false}
    ],
    "calendars": ["jewish"]
  }
  ```
  Unset or empty means holidays are off. Validated strictly against the embedded catalog (at most 5 countries, no
  duplicate country+subdivision pairs, known calendar IDs only). Included in Quark's settings export/backup
  automatically alongside the other `settings` rows.
- **Per-account hide switch:** One optional boolean `hideHolidays` on `usersettingsutil.Settings` (`GET`/`PUT
  /api/v1/settings/me`, omitted when false). Keeping hide state client-applied (identical to `hiddenCalendars` in
  `FollowedCalendarsController`) lets toggling **Show holidays** update the calendar immediately with zero loading
  spinner while saving behind it; the server also reads `hideHolidays` during `GET /api/v1/calendar/events/search`.

### Embedded dataset layout (`internal/calendar/holidaysdata/`)

```text
internal/calendar/holidaysdata/
  NOTICE                 # MIT copyright notice for vacanza/holidays
  catalog.json           # Generator metadata, bundled firstYear/lastYear, countries, subdivisions, standalone calendars
  data/
    US.tsv.gz            # Sorted tab-separated lines, gzip -9n
    GB.tsv.gz
    CA.tsv.gz
    ...
    rel_jewish.tsv.gz    # Standalone religious/cultural calendars (Ticket 6)
```

Each `.tsv.gz` line has four tab-separated fields:

```text
YYYY-MM-DD<TAB><subdivision or empty><TAB><category><TAB><name>
```

- `subdivision`: empty for national holidays, or the ISO 3166-2 suffix (e.g., `CA`, `SCT`, `ON`, `BY`) for regional
  holidays.
- `category`: `public` (default statutory/bank holiday) or `observance` (non-statutory cultural/optional day).
- **Memory & streaming discipline:** Files are fixed at build time (never user-supplied). Each country's `.tsv.gz` is
  decompressed lazily on first request and cached in memory, so a household using one country keeps only a few
  kilobytes in RAM.
- **Provider abstraction:** `internal/calendar/holidays.go` defines `type HolidayProvider interface { Occurrences(from,
  to time.Time) []Holiday }`. The default provider reads `holidaysdata`, while future pure-Go rule providers (Option
  2) can plug in per country behind the same interface.

### HTTP endpoints

All routes register Huma OpenAPI 3.1 specs in `internal/calendar/routes.go` (or `internal/settings/routes.go` for the
settings route) and matching `/// api:` tags in `lib/services/`. Following `AGENTS.md`, backend API changes stack
with the frontend PR that consumes them.

| Route | Auth | Purpose |
| --- | --- | --- |
| `GET /api/v1/calendar/holidays/catalog` | Signed-in | Returns supported countries, subdivisions, standalone calendars, and bundled `firstYear`–`lastYear`. |
| `GET /api/v1/calendar/holidays?from=&to=` | Signed-in | Returns holidays in `[from, to)` (max 400-day span, matching `GET /calendar/events`) for the household's active selection. Each item carries `date` (`YYYY-MM-DD`), `title`, `source` (country/region or calendar display name), `category` (`public` or `observance`), and `lunarNote` (optional string). |
| `GET /api/v1/settings/calendar-holidays` | Signed-in | Returns the household's current `calendar.holidays` selection and bundled `firstYear`–`lastYear`. |
| `PUT /api/v1/settings/calendar-holidays` | Admin only | Validates and saves the household's selection, then publishes `calendar_changed` over `eventbus`. |
| `GET /api/v1/calendar/events/search?q=` | Signed-in | Adds optional `holidays: []HolidaySearchResultJSON` alongside existing `results` (skipped when caller has `hideHolidays`). |

## 6. Deliberately out of scope

- **Editing, renaming, or deleting individual holidays.** Holidays are shared reference facts; personal traditions
  belong in yearly household events (already supported by #4814/#4820).
- **School-term calendars or local municipal schedules.** These vary by district and change every term; households
  already connect them via **Follow a calendar** (#4882/#4885).
- **Exporting holidays in `quark.ics` or firing reminders for them.** External apps have their own holiday layers,
  and a holiday is not an appointment.
- **Non-English holiday names.** Deferred until Quark itself adds app localization.
- **Hardcoded third-party subscription links (Option 3).** Avoids external uptime and licensing dependencies.

## 7. Follow-up build tickets

Each ticket is scoped to one reviewable PR (or stacked backend + frontend pair per `AGENTS.md`). Sizes are rough
effort bands: **Small** (~0.5–1 day), **Medium** (~1–2 days), **Large** (~2–3 days).

1. **`calendar: generate and embed offline public holiday dataset`** — **Size: Medium.**
   Add `scripts/generate-holidays.py` (pinned `vacanza/holidays` version, `make generate/backend/holidays`), commit
   `internal/calendar/holidaysdata/` (`NOTICE`, `catalog.json`, and per-country `.tsv.gz` files for the rolling
   10-year window with national and ISO 3166-2 regional public holidays), and implement lazy-loaded `HolidayProvider`
   and `HolidaysInRange` in `internal/calendar/holidays.go` with unit tests (leap years, year boundaries, subdivisions,
   multi-country deduplication, and out-of-horizon dates).
   **Difficulty: standard (build-time data generator, compact embedded reader, and deterministic Go unit tests).**

2. **`backend: calendar holidays settings, range endpoint, and search`** — **Size: Medium.** Waits for Ticket 1;
   stacked under Ticket 3.
   Add `calendar.holidays` to `pkg/util/settingsutil`, add `hideHolidays` to `pkg/util/usersettingsutil`
   (`/settings/me`), and mount `GET /api/v1/calendar/holidays/catalog`, `GET /api/v1/calendar/holidays`,
   `GET`/`PUT /api/v1/settings/calendar-holidays` (publishing `calendar_changed`), and the additive `holidays` field
   on `GET /api/v1/calendar/events/search`. Add HTTP and integration tests proving holidays never appear in
   `ExportICal`, `ListReminders`, `GET /calendar/events`, or `GET /calendar/events/deleted`.
   **Difficulty: standard (settings persistence, Huma OpenAPI routes, search wiring, and Go HTTP tests).**

3. **`frontend: holiday picker in Settings and per-account show/hide toggle`** — **Size: Medium.** Stacked on
   Ticket 2.
   Add `CalendarService` holiday methods (`/// api:` tags) and `CalendarHolidaysController`. Add the **Holidays**
   section under **Settings > Apps > Calendar** (`SettingsAppsTab`) with device-locale country pre-selection,
   searchable country picker, optional state/province picker, multi-country support (up to 5), out-of-horizon update
   notice, and the per-account **Show holidays** switch (also exposed in `CalendarSyncDialog` beside followed
   calendars). Cover with controller and widget tests.
   **Difficulty: standard (Settings UI, locale pre-selection, controller state, and Flutter tests).**

4. **`frontend: show read-only holiday layer across calendar views, agenda, and search`** — **Size: Large.** Stacked
   on Ticket 3.
   Add `holidaySurface`, `holidayBorder`, and `holidayForeground` tokens across all four `QuarkTokens` sets and
   `QuarkThemeColor.tokensFor`. Add `CalendarHolidayItem`, `CalendarHolidayChip`, and `CalendarHolidayView` (with
   **Add an event on this day**) in `packages/quark_widgets` with gallery entries, regenerated `docs.g.dart`, and
   reduced-motion / large-text / touch-target tests. Wire into `CalendarController`, `CalendarBody`, Month (wide and
   phone), Week, Day, List (`CalendarAgendaList` and `AgendaEmptyWeek`), Upcoming (header annotation only), and Search
   (`Holidays` section in `CalendarSearchResults`). Add tests proving holidays never alter empty states, phone event
   dots, reminders, morning summaries, drag/move, or person filters, and add a new journey to
   `docs/user-journeys/calendar.md`.
   **Difficulty: hard (cross-view calendar UI, theme tokens across all contrast sets, empty-state invariants, and widget gallery coverage).**

5. **`frontend: optional holiday layer in calendar printing`** — **Size: Small.** Stacked on Ticket 4.
   Add the **Include holidays** switch to `CalendarPrintDialog` / `CalendarPrintDialogHost` (visible when holidays are
   enabled and shown, defaulting to on) and render holidays quietly in `buildCalendarPrintDocument` (black-and-white
   friendly, both Month grid and List layouts, excluded cleanly when switched off). Cover with pure-function PDF
   layout and dialog widget tests.
   **Difficulty: standard (print dialog option, PDF layout styling, and focused unit/widget tests).**

6. **`calendar: add optional religious and cultural observance calendars`** — **Size: Medium.** Stacked on Ticket 4.
   Extend `scripts/generate-holidays.py` and `internal/calendar/holidaysdata/` with opt-in country observances and
   standalone religious/cultural calendars (Western Christian, Orthodox Christian, Jewish, Islamic, Hindu, and
   Lunar/Chinese) behind the existing `HolidayProvider` contract. Add their opt-in switches under **Settings > Apps >
   Calendar > Holidays** and display the quiet moon-sighting note in Settings and `CalendarHolidayView` for lunar
   calendars.
   **Difficulty: standard (extending the pinned generator, catalog, Settings switches, and disclosure copy).**

## 8. Questions waiting for sign-off

1. **Data source and license (Elrond and Brandon):** Approve generating embedded per-country holiday data at build
   time from a pinned `vacanza/holidays` (MIT) release with MIT attribution carried in `NOTICE`, instead of a Go
   library or third-party `.ics` feeds?
2. **Country scope in Ticket 1 (Brandon):** Ship all 250 ISO 3166-1 countries generated by `vacanza/holidays`
   (~200–450 KiB compressed in the binary, lazy-loaded per country) from day one, or limit v1 to a curated first set
   of ~20–30 countries?
3. **States, provinces, and regions in v1 (Brandon and James):** Confirm including optional state/province/region
   selection in the first release (recommended so UK, Canada, Germany, Australia, Switzerland, and US regional
   holidays work properly from day one)?
4. **Religious and cultural calendars scope (Brandon and James):** Confirm shipping statutory public holidays first
   (Tickets 1–5) and religious/cultural and observance calendars as Ticket 6 on the same schema — and confirm whether
   religious/cultural calendars should be household-wide (admin sets, anyone hides) or per-account opt-in?
5. **Upcoming and Print defaults (Brandon and James):** Confirm that Upcoming only annotates days that already have
   household events (never creating cards for holiday-only days), and that Print defaults **Include holidays** to on
   when holidays are visible on screen (with one switch to omit them)?
