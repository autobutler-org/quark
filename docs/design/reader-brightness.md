# Brightness and warmth inside the reader

<!-- cspell:ignore aaassseee pdfrx CanvasKit Skia gammastep Redshift WakelockPlus reflowable MIUI OLED -->

**Status: Proposed, not yet built** (#4861, part of #4821 under #4817). The owner delegated the tool choice; this pull
request adds the design document only and changes no app code. The [open questions](#open-questions-for-the-owner) at
the end record what still needs the owner's sign-off before the implementation tickets are filed and attached to #4821.

## The decision in short

For an older reader picking up a book in a dark bedroom or a bright sunroom, lighting controls should feel obvious and
never trap them on an unreadable screen: **open the Aa panel, adjust warmth or brightness with big buttons or a slider,
see the page respond right away without losing your place, and leave the rest of your phone untouched the moment you
close the book.**

1. **Warmth — ship a multiplicative color-temperature filter in Flutter (zero dependencies, every platform).** Rather
   than painting a translucent orange wash over the page (which turns Black and Dark themes into muddy glowing brown),
   Quark applies a channel-gain `ColorFilter.matrix` (`R' = R`, `G' = G * (1 - 0.16 * w)`, `B' = B * (1 - 0.48 * w)`)
   around the reader route whenever `warmth > 0`. It runs on the GPU across Web, iOS, Android, and Linux, keeps true
   OLED black `#000000` completely off, preserves WCAG AA (>= 4.5:1) contrast for body text and links on every built-in
   palette even at 100% warmth, and never re-paginates the book. **Warmth can be filed and built immediately (Ticket 1)
   even if the brightness decision waits.**
2. **Brightness — use real app-window hardware brightness on iOS and Android, hidden on Web and Linux (never fake it
   with a black dimming overlay).** An in-app black veil cannot brighten a screen in daylight, leaves LCD backlight
   panels burning full power, and leaves mobile status bars glaring. Hardware app-window brightness needs **zero new OS
   permissions** on iOS or Android (it modifies only the app window, never global `WRITE_SETTINGS`), clamps the minimum
   step at **5%** (`0.05`) so a budget phone screen can never go pitch black, and restores the system brightness on
   every exit path (closing the reader, moving to the background, or locking the screen). Two clean implementation paths exist:
   - **Option B1a (recommended if a plugin is preferred):** `screen_brightness` (v2.1.x, **MIT License**, maintained by
     Jack Liu / `aaassseee`), which wraps Android's `WindowManager.LayoutParams.screenBrightness` and iOS's
     `UIScreen.brightness` with built-in `isAutoReset` lifecycle handling.
   - **Option B1b (recommended if zero new dependencies are preferred):** a ~150-line in-repo Swift and Kotlin channel
     (`org.autobutler.quark/screen_brightness`), matching `HdrPhotoChannel`, `GyroscopeChannel`, and
     `LocalAlertsChannel`, reading `UIWindowScene.screen` directly through `SceneDelegate` without pulling desktop
     federated sub-packages Quark does not use.
   - **Option B3 (ship Warmth alone):** leave screen brightness to iOS Control Center and Android Quick Settings.
3. **Warmth schedule — manual slider first, with an optional clock-based "Warm at night" switch (no GPS, no sunset
   lookup).** Sunset calculation needs either live location (ruled out by `docs/privacy-policy.md` and #4859's *"No
   location and no sunset lookup"* rule) or an internet query (ruled out by #4817 Principle 6). If automatic evening
   warmth is wanted (Ticket 3), it reuses the exact clock-driven `QuarkReaderNightControl` pattern (`9:00 PM` to
   `7:00 AM` default).
4. **Scope — global across books on this device, per account (never per-book, never synced to the Quark).** Lighting
   depends on the room you are in, not which book is open. Warmth persists in `ReaderSettings` (`AppSettings.readerSettings`).
   To prevent an older reader who dimmed a book to 5% in bed from opening a book outdoors in sunlight on an unreadable
   screen, brightness defaults to **Match device** (`null`) on each app session (persisting across books within the
   session and restoring on exit, with a one-tap **Match device** button — or optionally persisted per device if the
   owner prefers).
5. **Big-target Aa controls, no hidden edge-swipe gesture.** Controls sit inside `QuarkReaderSettingsSheet` using
   `56 x 56 dp` step buttons flanking a stepped slider (matching `QuarkReaderTextSizeControl`). Placing **Screen
   light** near the top of the Aa panel lets a reader dim a glaring page in bed without scrolling through six sections.
   No left-edge vertical brightness swipe is added in v1: it collides with iOS and Android system back gestures and
   causes accidental dimming from unsteady hands.
6. **Instant under reduced motion.** All warmth, brightness, and scheduled changes apply cleanly in a single step with
   no animated cross-fades or brightness ramps, honoring `reduceMotionOf(context)`.

## Context: what already exists on `origin/main`

Most of the reader theme, scheduling, Aa panel, and hardware-lifecycle machinery is already shipped on `origin/main`
under #4821 and #4829:

| Area | Shipped on `origin/main` | Where it lives |
| --- | --- | --- |
| **Aa "Text and page" panel (#4853)** | `QuarkReaderSettingsSheet` lays out below the page (`maxHeightFactor = 0.5`) on phones and beside it (`sideWidth = 360`) on wide screens with zero open/close animation, keeping the live page visible and anchored. `QuarkReaderTextSizeControl` establishes the `56 x 56 dp` step-button + stepped-slider pattern. | `packages/quark_widgets/lib/src/books/quark_reader_settings_sheet.dart:54`, `quark_reader_text_size_control.dart:38`, `lib/pages/book_reader_page.dart:477` |
| **Page palettes & theme wrapping (#4859)** | Six built-in palettes (`White`, `Paper` `#F8F4EA`, `Sepia` `#F4E6C9`, `Gray` `#424245`, `Dark` `#1E1E1F`, `Black` `#000000`), `Your own` (with 4.5:1 WCAG AA contrast warning), and `Match the app`. `palette?.themeOver(appTheme)` themes the whole reader route (bars, panels, scrubber, footer) without invalidating `BookPageLayoutKey`. | `packages/quark_widgets/lib/src/theme/quark_reader_palette.dart:44`, `lib/pages/book_reader_page.dart:395` |
| **Dark at night & picture dimming (#4859, #4877)** | `QuarkReaderNightControl` (`56 dp` tall **From** / **Until** time pickers, default `9:00 PM` – `7:00 AM`) uses `ReaderSettings.isNightAt` / `nextChangeAfter` and `BookReaderController._scheduleNight` — explicitly device-clock only, with no location or sunset lookup. `dimPictures` dims inline pictures to `0.8` opacity on dark pages; tapping a picture opens it full-screen and undimmed in `QuarkBookPictureViewer`. | `packages/quark_widgets/lib/src/books/quark_reader_night_control.dart:43`, `lib/models/reader_settings.dart:344-370`, `lib/controllers/book_reader_controller.dart:1889`, `lib/pages/book_reader_page.dart:323` |
| **Device settings vs. synced styles (#4853, #4863, #4864)** | `ReaderSettings` lives locally on the device per `(host, username)` in `AppSettings.readerSettings` and is never sent to the Quark. Synced `ReaderStyle` presets (including `High contrast` and `Night` with warm `#C8A97E` text on `#000000`) intentionally omit device-bound settings (`readingMode`, `keepScreenOn`, `rotationLock`, `darkAtNight`). | `lib/models/reader_settings.dart:1-35`, `lib/services/app_settings.dart:2298`, `lib/models/reader_style.dart:164-215` |
| **Hardware lifecycle & native channels (#4503, #4864)** | `BookReaderPage` observes `WidgetsBindingObserver.didChangeAppLifecycleState` and `reduceMotionOf(context)`; `BookReaderController._applyDeviceSettings` and `dispose` manage `wakelock_plus` and `rotationLock` and release them cleanly on exit. `ios/Runner/AppDelegate.swift` (`AppChannels`) and `android/app/src/main/kotlin/org/autobutler/HdrPhotoPlatformView.kt` (`HdrPhotoChannel`) already manage small per-window native channels with zero extra dependencies. | `lib/pages/book_reader_page.dart:150-159`, `lib/controllers/book_reader_controller.dart:1482,3377,3514`, `ios/Runner/AppDelegate.swift:59`, `android/app/src/main/kotlin/org/autobutler/HdrPhotoPlatformView.kt:65` |
| **PDF & comic readers (#4904, #4909)** | `PdfViewerPage` uses the same `QuarkReaderSettingsSheet` ("View") and GPU `ColorFilter.matrix` filters (`pdfDarkPageColorMatrix`, `pdfSepiaPageColorMatrix`) for `Original`, `Sepia`, and `Dark`. `ComicReaderPage` has a top bar with layout/RTL menus and no Aa panel yet. | `lib/pages/pdf_viewer_page.dart`, `lib/utils/pdf_page_color_filter.dart:35-97`, `lib/pages/comic_reader_page.dart` |
| **Privacy & permissions** | `docs/privacy-policy.md` states Quark never tracks live GPS location. Android declares no `ACCESS_*_LOCATION` and no `WRITE_SETTINGS` permission; iOS `NSLocationWhenInUseUsageDescription` is strictly for reading photo EXIF metadata. | `docs/privacy-policy.md:54`, `android/app/src/main/AndroidManifest.xml`, `ios/Runner/Info.plist:67` |

## Decision 1: Brightness — hardware control vs. dimming overlay vs. leave to system

### Comparing the four real options

| Criterion | Option B1a: Hardware brightness via `screen_brightness` plugin | Option B1b: Hardware brightness via in-repo Swift & Kotlin channel | Option B2: In-app black dimming overlay in Flutter | Option B3: Leave brightness to the system (ship Warmth alone) |
| --- | --- | --- | --- | --- |
| **Can brighten in sunlight?** | **Yes** (0.05 to 1.0 hardware backlight) | **Yes** (0.05 to 1.0 hardware backlight) | **No** (can only darken, never brighten past OS setting) | Uses OS Control Center / Quick Settings |
| **Battery & contrast on LCD / OLED** | True backlight dimming saves power on both LCD and OLED; preserves full palette contrast | True backlight dimming saves power on both LCD and OLED; preserves full palette contrast | Wastes full LCD backlight power and turns dark/black pages into glowing gray; compresses contrast | Native OS efficiency |
| **Platforms supported** | iOS & Android (slider hidden on Web and Linux; plugin also bundles macOS/Windows code Quark does not target) | iOS & Android (slider hidden on Web and Linux) | Web, iOS, Android, Linux | Web, iOS, Android, Linux (warmth only) |
| **OS permissions required** | **None** (uses app-window brightness, never Android `WRITE_SETTINGS`) | **None** (uses app-window brightness, never Android `WRITE_SETTINGS`) | **None** | **None** |
| **Dependency, maintainer & license** | `screen_brightness` (`^2.1.x`), maintained by Jack Liu (`aaassseee`), **MIT License** | **Zero** new pub dependencies (~60 lines Kotlin + ~90 lines Swift under `org.autobutler.quark/screen_brightness`) | **Zero** new dependencies | **Zero** new dependencies |
| **iOS `SceneDelegate` & lifecycle risk** | Built-in `isAutoReset` handles `willResignActive` / `didBecomeActive` / `brightnessDidChangeNotification`; must verify on iOS 16–18+ (`UIScreen.main` deprecation vs. `UIWindowScene.screen`) | Uses `UIWindowScene.screen` directly (Quark already ships `SceneDelegate.swift`); we own and test the ~90 lines of Swift observers | Zero native lifecycle risk, but status bar and system dialogs stay bright | Zero native lifecycle risk |
| **Ease for older users in bed** | **High** — one tap on `Aa`, big `−`/`+` buttons right beside Warmth | **High** — identical UX to B1a | Confusing half-slider (cannot brighten, dims unevenly around system bars) | Requires swiping down Control Center / Quick Settings (small corner gesture) and remembering to turn it back up afterward |

### Why an in-app dimming overlay (Option B2) should NOT replace hardware brightness

Painting a translucent black box (`Colors.black.withValues(alpha: ...)`) over the reader is tempting because it works
on Web and Linux with zero native code, but it fails real reading scenarios in four ways:

1. **It cannot make the screen brighter.** Half of what Kindle and Kobo's brightness slider does is turning a dim phone
   up when stepping onto a bright porch. A black overlay is a dimmer only.
2. **It wastes battery and looks muddy on LCD phones.** Many budget Android phones and older iPads use LCD panels. A
   black overlay keeps the backlight shining at 80–100% power behind dark pixels, producing glowing gray haze and
   draining the battery.
3. **It leaves OS chrome glaring.** The iOS/Android status bar, navigation bar, and native time/confirm dialogs sit
   outside the reader body and remain at full system brightness, flashing bright white strips above a dimmed page.
4. **Hiding unsupported hardware controls is already Quark's rule.** `QuarkReaderPageTurningControl` already hides
   **Volume buttons turn pages** off Android (`hasVolumeKeys`) and hides **Screen direction** on desktops
   (`canLockRotation`). Hiding the Brightness row on Web and Linux (where browsers and Linux desktops expose no
   safe per-window display-brightness API) is honest and consistent; desktop and web users have dedicated brightness
   keys on their keyboard and monitor.

*(Note: an optional **"Extra dim"** checkbox below 5% hardware brightness — which layers a light `<= 0.35` black veil
only when hardware brightness is already at minimum on a too-bright cheap LCD phone — is easy to add later if readers
ask for it, without compromising the normal brightness slider.)*

### Permissions, platform APIs, and safe restoration on exit (Options B1a / B1b)

Neither Option B1a nor Option B1b requires any new entry in `AndroidManifest.xml` or `Info.plist`, and neither
changes `docs/privacy-policy.md`'s permission table:

- **Android (API 24+, zero permissions):**
  - Reading/setting **window** brightness uses `activity.window.attributes.screenBrightness` (`Float` in `0.05f..1.0f`).
    Unlike `Settings.System.SCREEN_BRIGHTNESS` (which mutates global device settings and requires the protected
    `WRITE_SETTINGS` permission), `WindowManager.LayoutParams.screenBrightness` is scoped strictly to Quark's
    `Activity` window and needs **no permission at all**.
  - **Restoring on exit:** Setting `screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE` (`-1.0f`)
    returns the window instantaneously to the system's manual or adaptive brightness. Because the override belongs only
    to Quark's window, switching to another app or pulling down notifications automatically uses system brightness even
    if the app crashes or is killed by the OS.
  - **Initial slider value when `"Match device"` is active:** Read `Settings.System.SCREEN_BRIGHTNESS` (read-only,
    needs no permission) scaled to `[0.05, 1.0]` so the slider thumb starts near where the screen actually sits rather
    than jumping when the user first taps `+` or `−`.
- **iOS (iOS 15+, zero permissions):**
  - iOS has no per-window brightness attribute; brightness lives on the active `UIWindowScene.screen.brightness`
    (`CGFloat` in `0.05..1.0`). Setting it requires **no permission**.
  - **Restoring on exit is critical on iOS:** Because `screen.brightness` affects the whole phone until restored, the
    native layer must:
    1. Snapshot the system brightness immediately before applying the first in-reader override.
    2. Restore that snapshot whenever the reader closes (`BookReaderController.dispose`), whenever the app resigns
       active (`UIApplication.willResignActiveNotification` — covers switching apps, Control Center, incoming calls,
       and locking the screen), and on `UIApplication.willTerminateNotification`.
    3. Re-apply the reader override on `UIApplication.didBecomeActiveNotification` only while a reader page is still
       mounted and active (re-snapshotting the current system brightness first, in case the user adjusted brightness
       in another app while away).
    4. Observe `UIScreen.brightnessDidChangeNotification`: if the user drags iOS Control Center brightness manually
       while reading, treat that as the user taking over — clear the override (revert to `"Match device"`) and update
       the snapshot instead of snapping the screen back to an old value.
- **Safety floor (`0.05` minimum):**
  - Some Android devices (notably certain Samsung, Xiaomi/MIUI, and budget models) turn the backlight **completely off
    (black screen)** at `screenBrightness = 0.0f`. An older reader who drags the slider all the way left could be
    locked out of seeing the screen to turn it back up.
  - Quark therefore clamps the lowest brightness step to **`0.05` (5%)**, never `0.0`.
- **No conflict with `HdrPhotoChannel`:** `HdrPhotoChannel` (`android/app/src/main/kotlin/org/autobutler/HdrPhotoPlatformView.kt:65`)
  only toggles `window.colorMode` inside the photo viewer, never `screenBrightness`, and books never open HDR photo
  platform views.

### Choosing between Option B1a (`screen_brightness`), Option B1b (in-repo channel), and Option B3 (warmth-only)

- **Warmth (Ticket 1) should not wait on this decision.** As #4861 notes, Warmth has zero platform dependencies and can
  be filed and built immediately.
- **If the owner wants in-reader brightness (recommended for bedtime comfort):**
  - **Option B1a (`screen_brightness`, MIT, Jack Liu / `aaassseee`)** is the standard Flutter brightness plugin,
    matches #4861's candidate-plugin path (like `wakelock_plus`), and ships battle-tested `isAutoReset` iOS lifecycle
    observers. Its downside is pulling federated macOS/Windows sub-packages Quark does not use and relying on upstream
    for `UIWindowScene` / `UIScreen.main` updates.
  - **Option B1b (in-repo `org.autobutler.quark/screen_brightness` channel)** is roughly ~150 lines total across one
    Kotlin file and one Swift helper, matching how Quark already implements `HdrPhotoChannel`, `GyroscopeChannel`,
    `LocalAlertsChannel`, and `BackupExclusion`, with zero new third-party dependencies and direct `UIWindowScene.screen`
    support through `SceneDelegate.swift`.
  - Both sit behind the exact same 4-method Dart interface (`ReaderBrightnessService`), so the Aa panel, controller,
    and tests are identical either way. **Recommendation: Option B1b (in-repo channel)** for zero dependencies and
    direct `SceneDelegate` control, or **Option B1a (`screen_brightness`, MIT)** if the owner prefers a pub.dev plugin;
    this choice is called out directly in [Open questions](#open-questions-for-the-owner).

## Decision 2: Warm-light filter (color temperature & schedule)

### Multiplicative color-temperature matrix instead of an orange `srcOver` tint

A naive warm overlay draws a translucent amber box (`Colors.amber.withValues(alpha: 0.25)`) over the screen using
normal `BlendMode.srcOver` compositing. That works acceptably on a white page, but **fails badly on Dark and Black
themes**: alpha-blending `0x40FF9800` over pure black `#000000` produces `#402600` — a bright, muddy brown haze that
destroys OLED true black, raises bedroom glare, and lowers text contrast.

Instead, Quark uses a **multiplicative color-temperature matrix** (`ColorFilter.matrix`), the exact same GPU primitive
`lib/utils/pdf_page_color_filter.dart` already uses for PDF Sepia and Dark modes. For warmth strength `w` in
`[0.0, 1.0]` (neutral ~6500 K at `0.0` to warm candlelight ~2700 K at `1.0`):

```text
R' = R * 1.00
G' = G * (1.00 - 0.16 * w)
B' = B * (1.00 - 0.48 * w)
```

As a Flutter 4×5 `ColorFilter.matrix`:

```text
[ 1.0,              0,                0,                0, 0,
  0,  1.0 - 0.16 * w,                 0,                0, 0,
  0,                0,  1.0 - 0.48 * w,                 0, 0,
  0,                0,                0,                1, 0 ]
```

**Why this matrix works cleanly on every platform and theme:**

1. **Pure black stays pure black.** Because `0 * gain = 0`, `#000000` on OLED screens stays `#000000` (pixels stay
   completely off) while `#C8C8C6` light-gray text shifts smoothly to soft warm `#C8A867` — virtually identical to
   Quark's hand-tuned `ReaderStyle.nightTextColor` (`#C8A97E`, `lib/models/reader_style.dart:170`).
2. **Zero overhead when off.** When `effectiveWarmth <= 0`, `QuarkReaderWarmthFilter` returns `child` directly without
   inserting a `ColorFiltered` `saveLayer`.
3. **Zero layout or pagination work.** Changing warmth repaints only a single GPU fragment pass over the reader
   subtree — `BookPageLayoutKey` never changes, so dragging the Warmth slider stays at 60 fps even on a budget Android
   phone or in CanvasKit web, and the reader never loses their place.
4. **Uniform across bars and panels, excluded from full-screen picture zoom.** Wrapping `FileRouteChrome` inside
   `BookReaderPage` warms the page, top bar, Aa panel, scrubber, and footer together (so a glaring blue-white bar never
   sits above a warm page). Tapping an illustration pushes `QuarkBookPictureViewer` on its own `MaterialPageRoute`
   (`lib/pages/book_reader_page.dart:323`), which naturally displays the picture in its true colors without tint —
   matching #4877's existing undimmed picture rule.

### Warmth schedule: manual vs. clock schedule vs. sunset lookup

| Option | How it works | Trade-offs |
| --- | --- | --- |
| **Option W1: Manual slider only** | Reader sets Warmth (`0`–`10`) whenever they want; stays at that level until changed or reset. | **Simplest Aa panel** (matches Kindle and Kobo); zero scheduling edge cases; ships cleanly in Ticket 1. |
| **Option W2: Manual slider + optional clock-based "Warm at night"** | Adds a compact switch (**Warm at night**, off by default) using the device's local clock (`From 9:00 PM` – `Until 7:00 AM`, reusing `QuarkReaderNightControl` and `BookReaderController._scheduleNight` with zero location or network calls). During evening hours, applies the reader's evening warmth (e.g., `40%` default) if higher than the daytime slider. | Great for readers who want automatic evening warmth **without** switching to a Dark page; 100% consistent with #4859's privacy decision. Adds one extra switch to the Aa panel. |
| **Option W3: Sunset-to-sunrise schedule** *(rejected)* | Calculates local solar sunset/sunrise to turn warmth on automatically. | **Blocked by Quark's privacy rules:** accurate sunset requires live GPS/location (`ACCESS_COARSE_LOCATION` / `CLLocationManager`, contradicting `docs/privacy-policy.md:54` and #4859's *"No location and no sunset lookup"*) or an external API lookup (contradicting #4817 Principle 6), or asking non-technical readers to type latitude/longitude. Phones already provide OS-level sunset scheduling in iOS Night Shift and Android Night Light. |

**Recommendation:** Ship **Option W1 (manual Warmth slider)** immediately in Ticket 1, and follow with **Option W2
(optional clock-based "Warm at night")** in Ticket 3 if the owner wants automatic evening warmth. Reject **Option W3
(sunset lookup)** to keep location tracking and internet requests out of Books.

## Decision 3: Interaction with Dark, Black, Sepia, and other themes

### Exact WCAG 2.1 contrast at maximum warmth (`w = 1.0`)

Computed with exact sRGB relative luminance (`QuarkReaderPalette.minimumContrast = 4.5` for WCAG AA; `7.0` for AAA)
against every shipped palette in `QuarkReaderPalettes.standard` (`packages/quark_widgets/lib/src/theme/quark_reader_palette.dart:495-549`)
and `ReaderStyle.nightId` (`lib/models/reader_style.dart:205-212`):

| Palette / Style | Base page / text (contrast) | At 100% warmth (`w = 1.0`): page / text | Warm body contrast | Warm link contrast | Visual result |
| --- | --- | --- | --- | --- | --- |
| **White** | `#FFFFFF` / `#1A1A1A` (17.40:1) | `#FFD685` / `#1A160E` | **13.05:1** (AAA) | **7.36:1** (AAA) | Bright white shifts to warm amber paper; crisp dark ink |
| **Paper** | `#F8F4EA` / `#2B2924` (13.23:1) | `#F8CD7A` / `#2B2213` | **10.44:1** (AAA) | **6.73:1** (AA+) | Off-white paper warms smoothly without yellowing ink |
| **Sepia** | `#F4E6C9` / `#4A3520` (9.34:1) | `#F4C169` / `#4A2D11` | **7.57:1** (AAA) | **5.03:1** (AA) | Deep golden parchment; stays fully legible |
| **Gray** | `#424245` / `#ECECEA` (8.47:1) | `#423724` / `#ECC67A` | **7.17:1** (AAA) | **5.26:1** (AA) | Warm slate background, soft cream-amber text |
| **Dark** | `#1E1E1F` / `#D8D8D6` (11.67:1) | `#1E1910` / `#D8B56F` | **8.95:1** (AAA) | **5.68:1** (AA) | Deep charcoal stays dark (no milky haze); warm text |
| **Black** | `#000000` / `#C8C8C6` (12.53:1) | `#000000` / `#C8A867` | **9.25:1** (AAA) | **6.82:1** (AA+) | **True `#000000` OLED black preserved**; warm amber text |
| **Night style** | `#000000` / `#C8A97E` (9.43:1) | `#000000` / `#C88E42` | **7.40:1** (AAA) | **6.82:1** (AA+) | Deep campfire amber on true black; still clears AAA |

Every built-in palette clears **WCAG AAA (>= 7.0:1)** for body text and **WCAG AA (>= 4.5:1)** for links even at
maximum warmth — a guarantee we lock in with an automated unit test beside `quark_reader_palette_test.dart`.

### Specific theme interactions

- **Do not silently disable Warmth on Sepia, Dark, or Black:** Sepia (`#F4E6C9`) and the Night style (`#C8A97E`) are
  already warm, so high warmth settings produce a very deep amber look. Because the reader sees the live page behind
  the Aa panel as they move the slider, keeping Warmth predictable and active on every palette is much less confusing
  than silently turning the slider off when someone taps Sepia.
- **Dark at night (#4859):** Composes cleanly. When `9:00 PM` arrives and the page switches from Paper to Dark or
  Black, the multiplicative matrix keeps the new dark background deep and gently warms the light text.
- **High contrast saved style (#4863):** Selecting **High contrast** keeps the reader's chosen Warmth untouched unless
  they lower it — or optionally resets Warmth to `0` if the owner wants High contrast to always mean zero tint (flagged
  in Open Question 5).
- **OS Night Shift (iOS) / Night Light (Android) / Redshift / gammastep (Linux):** Neither iOS nor Android exposes an
  API to detect whether the OS warm filter is active. Defaulting Quark's Warmth to **`0` (Off)** guarantees that
  readers who already use system Night Shift / Night Light never get unexpected double-warming unless they choose it.
- **PDF reader (`PdfViewerPage`, #4904):** Because `PdfViewerPage` applies `pdfDarkPageColorMatrix` (`#1C1C1C` paper /
  `#E3E3E3` ink) and `pdfSepiaPageColorMatrix` (`#F4E6C9` / `#241A0F`) to PDF page images before compositing, wrapping
  `PdfViewerPage` in the same `QuarkReaderWarmthFilter` composes cleanly across all three PDF modes (Ticket 4).
- **Comic reader (`ComicReaderPage`, #4909):** Leave comic artwork without tint by default (no Aa panel today); if a
  future comic settings panel is added, the same filter and brightness service plug right in.

## Decision 4: Scope — per-book or global (and cross-session brightness safety)

### Global across books on this device, per account (NOT per-book, NOT synced to the Quark)

| Scope question | Recommendation | Why |
| --- | --- | --- |
| **Per-book vs. global across books** | **Global across books** | Brightness and warmth match the **room lighting** (a dark bedroom vs. a bright kitchen), not the book. Finishing one chapter and opening another book in bed must never flash back to 100% brightness or cold white. Matches Kindle, Apple Books, Kobo, and every existing setting in `ReaderSettings`. |
| **Per-device vs. synced across devices** | **Per-device (per account via `AppSettings.readerSettings`)** | A phone in bed, an iPad on the couch, and a Linux monitor at a desk have completely different screens and lighting. Keeping light controls in `ReaderSettings` (never sent to `/api/v1/settings/me` and omitted from synced `ReaderStyle`) also keeps shared household tablets isolated per account (`lib/services/app_settings.dart:2298`) with zero backend changes. |
| **Brightness across sessions (daylight trap check)** | **Option P1 (recommended): session-only brightness override** — starts at **Match device** (`null`) on cold launch, carries across books during the session, restores system brightness on every reader exit. *(Alternative P2: persisted in `ReaderSettings` with a prominent **Match device** button and 5% minimum floor.)* | If an older user dims a book to 5% in a pitch-dark bedroom at 11 PM, closes the app, and opens a book outside in bright sunlight the next afternoon, blindly restoring 5% brightness makes the phone screen almost invisible outdoors. Starting at **Match device** on a new session eliminates that trap while still letting them keep a custom level as they switch between books in one sitting. |
| **Warmth across sessions** | **Persisted per device in `ReaderSettings`** | Unlike 5% brightness, warm amber text stays completely readable in daylight (13:1 contrast on White, 10:1 on Paper), so remembering a reader's favorite gentle warmth across sessions is helpful and safe. |

## Decision 5: Control placement, big touch targets, and gestures for older users

### Placement inside the Aa panel (`QuarkReaderSettingsSheet`)

On a phone, `QuarkReaderSettingsSheet` takes at most half the screen (`maxHeightFactor = 0.5`,
`packages/quark_widgets/lib/src/books/quark_reader_settings_sheet.dart:54`) and scrolls vertically through ten sections
today (`Styles`, `Text size`, `Boldness`, `Font`, `Layout`, `Page color`, `Dark at night`, `Progress`, `Page turning`,
`Reading ruler`).

| Placement option | Trade-offs |
| --- | --- |
| **Option L1: Top of the Aa panel (above `Styles` or immediately below `Styles`, above `Text size`)** *(recommended)* | Matches Kindle and Apple Books. A reader opening a book in a dark bedroom taps **Aa** and sees **Brightness** and **Warmth** right away with **zero scrolling**. Keeps one-handed adjustment effortless. |
| **Option L2: Below `Page color` and `Dark at night`** | Groups all color and light controls together, keeping `Styles` and `Text size` at the very top, **but** forces scrolling past six tall sections on a phone every time the room gets dark or bright. |

**Recommendation: Option L1 (right at the top of the Aa panel, or immediately below `Styles`)** — compact enough that
`Styles` / `Text size` stay in easy reach while making emergency bedtime dimming a zero-scroll action.

### Control anatomy (`QuarkReaderLightControl`)

Modeled directly on `QuarkReaderTextSizeControl` (`packages/quark_widgets/lib/src/books/quark_reader_text_size_control.dart:38`)
so older readers and unsteady hands never have to hit a tiny slider thumb:

- **Brightness row** *(rendered only when `onBrightnessChanged != null` — iOS and Android; omitted cleanly on Web and
  Linux)*:
  - Header row: **"Brightness"** (semantics header) on the left; current state (`"Device"` or `"45%"`) and, whenever an
    override is active, a `>= 48 dp` tall **"Match device"** button (`reader_brightness_auto`) on the right.
  - Control row:
    - **`56 x 56 dp` Dimmer button** (`reader_brightness_down`, dim-light icon, tooltip `"Dimmer screen"`, disabled at
      step 0 / `5%`).
    - **Stepped `Slider`** (`reader_brightness_slider`) with 11 clear steps:
      `[0.05, 0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75, 0.85, 0.95, 1.00]`, wrapped in `MergeSemantics` with
      `semanticFormatterCallback` (`"Brightness 45 percent"`).
    - **`56 x 56 dp` Brighter button** (`reader_brightness_up`, `QuarkIcons.light_mode`, tooltip `"Brighter screen"`,
      disabled at `100%`).
- **Warmth row** *(rendered on every platform: iOS, Android, Web, Linux)*:
  - Header row: **"Warmth"** (semantics header) on the left; plain-language level on the right (`"Off"` at `0`,
    `"1 of 10"` … `"10 of 10"`, or `"Off"` / `"20%"` … `"100%"`), plus a large **"Off"** reset tap when `warmth > 0`
    if helpful (or tapping the `−` button / dragging to 0).
  - Control row:
    - **`56 x 56 dp` Cooler button** (`reader_warmth_down`, `−` / cool glyph, tooltip `"Less warmth"`, disabled at `0`).
    - **Stepped `Slider`** (`reader_warmth_slider`) with 11 steps (`0.0` to `1.0` in `0.1` increments), subtle
      neutral-to-amber active track cue, `MergeSemantics`, and `semanticFormatterCallback` (`"Warmth off"`,
      `"Warmth 4 of 10"`).
    - **`56 x 56 dp` Warmer button** (`reader_warmth_up`, `+` / warm glyph, tooltip `"More warmth"`, disabled at `10`).
- **Keyboard & screen-reader support:** Every button and slider is focusable with `Tab`, adjusts with Left/Right arrow
  keys, announces its plain-language value via TalkBack/VoiceOver, and updates the live page immediately without
  stealing focus.

### Edge-swipe gesture for brightness: why it is NOT wanted in v1

Issue #4861 asks whether a vertical swipe along the left edge of the screen (as in some Android readers like KOReader
and Moon+ Reader) should change brightness, noting #4817 Principle 3 (*"Nothing is reachable by gesture alone"*).

**Recommendation: Do not add an edge-swipe brightness gesture.**

1. **System back-gesture collision:** On modern iPhones (left-edge swipe = pop route) and Android 10+ gesture
   navigation (left- and right-edge swipes = system Back), putting a vertical drag zone on the screen edge creates a
   fragile race against OS navigation.
2. **Accidental dimming for unsteady hands:** In scrolling mode (`BookScrollView`), vertical drags scroll the book; in
   paged mode (`BookPagedView`), older readers with unsteady hands trying to swipe horizontally or tap the left third
   often drift diagonally and would unexpectedly plunge the screen dark without knowing what they touched.
3. **Unnecessary with top-of-panel Aa controls:** Opening **Aa** and tapping a `56 x 56 dp` Dimmer button takes two
   clear, unmissable taps with zero hidden gestures.
4. **Future opt-in path:** If power users later request it, it must be an **off-by-default** switch in **Page
   turning**, disabled in scrolling mode, and always backed by the visible Aa control (#4817 Principle 3).

## Decision 6: Reduced-motion behavior

Quark already reads `reduceMotionOf(context)` in `BookReaderPage.didChangeDependencies` and
`didChangeAccessibilityFeatures` (`lib/pages/book_reader_page.dart:150-156`) and keeps `QuarkReaderPanel` free of
open/close slide transitions (`packages/quark_widgets/lib/src/books/quark_reader_panel.dart:14`). Brightness and warmth
extend that same discipline:

- **No animated slider/button ramps:** Moving the Brightness or Warmth slider — or tapping `−`/`+` or **Match
  device** — updates the filter matrix or window brightness immediately in one frame (no `TweenAnimationBuilder` or
  animated fade). This avoids both motion-sensitivity triggers and visual flicker.
- **No gradual scheduled cross-fades:** If clock-based **Warm at night** (Ticket 3) is enabled, hitting the scheduled
  start or end minute flips warmth in one clean step (matching `QuarkReaderPalettes.lerp` at
  `quark_reader_palette.dart:593` and `BookReaderController._scheduleNight`), never running a multi-second animated
  transition timer. Under `reduceMotionOf(context) == true`, this guarantees zero unexpected screen motion while
  reading.
- **Instant apply and restore on reader open/close:** Hardware brightness switches in a single native call on open,
  background, and close — never animated via a Dart timer loop that could race with `dispose()`.

## Decision 7: Data model, persistence, and Reset behavior

All configuration constants live in `ReaderConfig` (`lib/utils/reader_config.dart`) and state lives in `ReaderSettings`
(`lib/models/reader_settings.dart`), following the exact snapping convention already used by `textSize`, `lineHeight`,
and `sideMargin`:

- **`ReaderConfig` additions:**
  - `warmthSteps = [0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0]`, `defaultWarmth = 0.0`.
  - `brightnessSteps = [0.05, 0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75, 0.85, 0.95, 1.0]` (`minBrightness = 0.05`).
  - *(If Ticket 3 is approved)* `defaultWarmAtNight = false`, `defaultWarmAtNightStrength = 0.4`, sharing `nightStart` /
    `nightEnd` (or separate evening times if preferred).
- **`ReaderSettings` additions:**
  - `warmth` (`double`, default `0.0`, snapped via `_snap` in `fromJson`, written in `toJson`).
  - `brightness`: held in `ReaderBrightnessSession` (session-scoped, starts `null` = Match device) under Option P1, OR
    stored as nullable `double? brightness` in `ReaderSettings` under Option P2.
- **`Reset to defaults` (`BookReaderController.resetReaderSettings`, `lib/controllers/book_reader_controller.dart:1859`):**
  - Resets `warmth` to `0.0` (and `warmAtNight` to `false` if present).
  - Clears any active brightness override back to `"Match device"` and restores system brightness immediately.
  - Updates the confirmation dialog copy in `lib/pages/book_reader_page.dart:236` to include brightness and warmth.
- **No backend or database changes:** Nothing is added to `internal/settings`, `pkg/util/usersettingsutil`, or
  PostgreSQL migrations.

## Follow-up build tickets

Ordered so **Warmth ships immediately with zero blockers** (as #4861 requested), while Brightness, optional clock
scheduling, and PDF sharing layer cleanly on top. All attach to epic #4821.

1. **`books: add in-reader Warmth control and color-temperature filter`** — **Size: S.**
   *Waits for: nothing (can be filed and built immediately).*
   Add `warmth` (`0.0`–`1.0` in 11 steps, default `0.0`) to `ReaderConfig` and `ReaderSettings` (reset by **Reset to
   defaults**); add `QuarkReaderWarmthFilter` (multiplicative GPU `ColorFilter.matrix` bypassed at `0.0`) and
   `QuarkReaderLightControl` (Warmth row with `56 x 56 dp` Cooler/Warmer buttons, stepped slider, plain-language
   semantics, instant reduced-motion updates) in `packages/quark_widgets`; wire both into `BookReaderPage` (outside
   `QuarkBookPictureViewer` so tapped pictures keep their true colors); and add unit tests asserting >= 4.5:1 WCAG AA contrast
   for body text and links on all six built-in palettes + Night style at every warmth step, plus widget tests.
   **Difficulty: standard (well-scoped widget, color-matrix filter, settings persistence, and contrast/widget tests).**

2. **`books: add in-reader Brightness control on iOS and Android with safe restore on exit`** — **Size: M.**
   *Waits for: Ticket 1 and owner sign-off on Option B1a (`screen_brightness`, MIT) vs. Option B1b (in-repo Swift/Kotlin
   channel) and session vs. persisted scope.*
   Define `ReaderBrightnessService` (returning `isSupported == false` on Web and Linux so the Brightness row stays
   hidden there); implement iOS and Android app-window brightness clamped to `[0.05, 1.0]` with zero new OS
   permissions; restore system brightness on `dispose`, `AppLifecycleState` inactive/paused/detached, iOS
   `willResignActive`/`willTerminate`, and manual Control Center changes (`brightnessDidChangeNotification`); add the
   Brightness row (`56 x 56 dp` Dimmer/Brighter buttons, stepped slider, **Match device** button) to
   `QuarkReaderLightControl` and `BookReaderPage`; cover lifecycle and reset flows with injected fake-backend unit and
   widget tests plus a physical iOS/Android verification check (including Android adaptive brightness and budget-phone
   5% floor).
   **Difficulty: hard (iOS/Android display lifecycle restoration, auto-brightness handoff, and avoiding stuck-dim
   failure modes).**

3. **`books: optional clock-based "Warm at night" schedule`** — **Size: S.**
   *Waits for: Ticket 1 and owner sign-off on Option W2.*
   Add a **Warm at night** toggle (default off) and evening warmth strength to `ReaderSettings` and
   `QuarkReaderLightControl` using the device's local clock (`nightStart` / `nightEnd` and
   `BookReaderController._scheduleNight` — zero location permissions and zero sunset lookups), switching in one instant
   step under reduced motion, with injected-clock unit and widget tests.
   **Difficulty: standard (reuses the shipped `Dark at night` clock-timer pattern with injected-clock tests).**

4. **`books: share Warmth and Brightness controls with the PDF reader`** — **Size: S.**
   *Waits for: Ticket 1 (and Ticket 2 if Brightness ships).*
   Wire `QuarkReaderWarmthFilter`, `QuarkReaderLightControl`, and (when shipped) `ReaderBrightnessService` into
   `PdfViewerPage`'s **View** panel (`QuarkReaderSettingsSheet`), reading the same global device light settings so
   switching between an EPUB and a PDF keeps lighting consistent and restores hardware brightness when closing a PDF.
   **Difficulty: standard (straightforward reuse of reader light controls and lifecycle hooks in `PdfViewerPage`).**

## Open questions for the owner

1. **Brightness path — Option B1b (in-repo ~150-line Swift/Kotlin channel, zero new dependencies), Option B1a
   (`screen_brightness` MIT plugin by Jack Liu / `aaassseee`), or Option B3 (leave brightness to the system and ship
   Warmth alone)?** Warmth (Ticket 1) is independent and can proceed right away regardless.
2. **Brightness across sessions — Option P1 (session-only override, starting at Match device on cold launch so a 5%
   bedtime setting never makes a book unreadable outdoors in sunlight) vs. Option P2 (persisted in `ReaderSettings`
   across sessions, relying on the 5% floor and Match device button)?**
3. **Aa panel placement — Option L1 (at the top of the Aa panel, immediately visible without scrolling in bed) vs.
   Option L2 (grouped below Page color and Dark at night)?**
4. **Warmth scheduling — ship manual Warmth only in v1 (Option W1), or also file Ticket 3 for clock-based "Warm at
   night" (Option W2, using the device clock with no GPS/sunset lookup)?**
5. **Confirm no left-edge swipe gesture** (per #4817 Principle 3 and iOS/Android back-gesture conflicts) and confirm
   **keeping Warmth/Brightness device-local outside synced `ReaderStyle`** (leaving `High contrast` to either keep or
   clear warmth — please say if you want **High contrast** to explicitly set warmth to `0`).
