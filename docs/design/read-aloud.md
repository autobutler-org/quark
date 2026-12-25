# Reading a book aloud, with the words highlighted

<!-- cspell:ignore reflowable dlutton Lutton moby ryanheise audioservice AVFoundation AVSpeechSynthesizer AVSpeechUtterance AVSpeechSynthesisVoice AVSpeechSynthesizerDelegate AVAudioSession AVAudioSessionCategoryPlayback MPNowPlayingInfoCenter MPRemoteCommandCenter willSpeakRangeOfSpeechString pauseSpeakingAtBoundary localService voiceschanged onboundary onend onerror onRangeStart UtteranceProgressListener getMaxSpeechInputLength AUDIOFOCUS CONTENT_TYPE_SPEECH becomingNoisyEventStream interruptionEventStream sherpa_onnx ONNX espeak phonemizer VITS OOMs MPRIS noteref WakelockPlus -->

**Status: Built.** Phase 1 (Tickets 2 to 5) shipped in #5365 and Phase 2 (Ticket 6) in #5429; Ticket 1's
real-device verification has not been run. What follows is the proposal as written (#4912, part of #4829 under
#4817). The owner delegated the tool choice ("if
there's existing tools to do this that's great"). This document sets out the voice-source options and tradeoffs for
older readers on low-end phones with no subscriptions or cloud services, explains how words and sentences stay
highlighted in step with the voice, covers speed, sleep timer, voice choice, interruptions, background playback,
lock-screen controls, and offline behavior, and lists numbered follow-up build tickets. No app code is changed in
this pull request.

## The decision in short

For someone whose eyes are tired or who prefers to listen while following along on the page, Read Aloud should feel
as simple as pressing Play on a radio: **tap Read aloud, hear the book immediately in a clear voice, see each word
highlighted as it is spoken, let the page turn on its own, and know that not a single word of your book ever leaves
your device.**

1. **Voice source — use the device's own built-in voices (offline/local voices only).** Neither bundled on-device
   neural voices (Option 2: 50–70 MB per voice, 60–120 MB extra RAM, heavy battery draw on budget phones) nor a
   server-side voice on the Quark (Option 3: stops working offline on planes or away from home, adds CPU load on a
   small home server) fits every Quark reader as well as the voices already built into iOS, Android, and desktop
   browsers. Keeping speech behind one narrow `ReadAloudEngine` interface leaves room to add an optional Quark
   server voice later (especially for Linux) without rewriting the reader.
2. **How Quark talks to the device's voices — `flutter_tts` (MIT) on iOS and Android + a thin `package:web` adapter
   on Web; hide the button on Linux.** `flutter_tts` already wraps iOS `AVSpeechSynthesizer` and Android
   `TextToSpeech` with word-boundary callbacks and Android's offline-voice filter (`network_required`). On Web,
   `flutter_tts` does not expose `SpeechSynthesisVoice.localService`, which would let Chrome or Edge silently send
   book text to Google or Microsoft cloud voices — so the web adapter calls `window.speechSynthesis` directly through
   `package:web` (already in `pubspec.yaml`) and allows only `localService == true` voices. Linux has no speech
   engine Quark can count on, so the Read Aloud button stays hidden there in Phases 1–2. If a short real-device
   verification spike (Ticket 1) hits audio-session or boundary-event snags in `flutter_tts`, thin in-repo Swift and
   Kotlin platform channels (Option 1b) are the zero-dependency fallback.
3. **Word-by-word highlight with automatic sentence fallback.** While reading aloud, `QuarkBookView` paints a soft
   band behind the current sentence and a sharper, high-contrast tint behind the current word — drawn directly in
   `BookSliceHighlightPainter` via a repaint notifier so 3–6 word updates per second never re-layout or flicker the
   page. On devices or voices that do not emit word-boundary events (such as Android 7.x API 24–25 or certain web
   browsers), the word highlight stays off and the sentence highlight leads the eye cleanly.
4. **Familiar, large-target controls — speed (`0.5x`–`3.0x`), sleep timer (`15`, `30`, `60` minutes, or `End of
   chapter`), sentence skip, and language-matched voices.** Controls sit in a compact bottom bar matching
   `QuarkBookAutoAdvanceBar` (every button >= 48 dp), reusing `QuarkPlaybackSpeedMenu` and `MusicSleepTimerButton`.
   Voices default to the best offline voice matching the book's language (`GET /api/v0/books/manifest` already
   returns `metadata.language`).
5. **Phase 1 handles interruptions; Phase 2 adds screen-off playback and lock-screen controls.** Pausing when
   headphones are unplugged or a phone call arrives ships in Phase 1 using `audio_session` (already resolved in
   `pubspec.lock`). Keeping speech going with the screen locked and showing lock-screen controls builds directly on
   the music player's existing `audio_service` / `MediaSession` setup (#4802) in Phase 2, once the shared system
   audio handler is refactored so Music and Read Aloud hand off ownership cleanly.
6. **Works completely offline.** Voice synthesis never touches the network. Today it reads seamlessly through
   chapters already held in memory; once offline books (#4920) land, it reads entire downloaded books on a plane or
   away from home with zero changes to the Read Aloud engine.

## Context: what already exists on `origin/main`

A search across `lib/`, `packages/`, and `pubspec.yaml` confirms that Quark has **no text-to-speech engine or
`flutter_tts` dependency today**. However, almost every piece around it — the native book renderer, text-addressed
locators, highlight painting, audiobook controls, background audio permissions, and system media session — is
already shipped:

| Area | Already on `origin/main` | Where it lives |
| --- | --- | --- |
| Reflowable book engine (#4834, #4819) | Native Go NDJSON block stream (`heading`, `paragraph`, `listItem`, `table`, `image`, `sceneBreak`, `pageBreak`, `omitted`) + Flutter `QuarkBookView` with `BookPagedView` and `BookScrollView` | `docs/design/book-reader.md`, `packages/quark_widgets/lib/src/document_view/quark_document.dart`, `packages/quark_widgets/lib/src/books/quark_book_view.dart` |
| Text-addressed locators & resume (#4847, #4849) | `BookLocator(chapter, block, offset)` (UTF-16 code units on the client) and `BookLocatorRange`, saved to PostgreSQL `reading_state` and cached locally in `ReadingPlaceStore` | `lib/controllers/book_reader_controller.dart:3242`, `packages/quark_widgets/lib/src/models/book_locator.dart` |
| Behind-text highlight painter (#4866, #4876) | `BookSliceHighlightPainter` paints saved highlights, active search `highlightedRange`, and selection rectangles behind text via `CustomPainter(repaint: ...)`; `QuarkReaderPalette` guarantees `minimumContrast` across all 6 themes + custom | `packages/quark_widgets/lib/src/books/quark_book_view/book_selectable_slice.dart:25`, `packages/quark_widgets/lib/src/theme/quark_reader_palette.dart:87` |
| Book language metadata (#4836, #4839) | `GET /api/v0/books/manifest` already emits `metadata.language` (BCP-47 tag such as `en` or `en-GB`); `BookManifest.fromJson` just needs to read it | `internal/books/reader.go:604`, `lib/models/book_manifest.dart:34` |
| Reading comfort siblings (#4829) | Reading ruler (#4913), screen-reader support (#4914, `MediaQuery.accessibleNavigationOf`), hands-free auto-advance (#4915, `QuarkBookAutoAdvanceBar`, `wakelock_plus`), first-time tips (#4916) | `packages/quark_widgets/lib/src/books/quark_book_auto_advance_bar.dart`, `lib/controllers/book_reader_controller.dart:1636` |
| Speed picker & sleep timer (#4931) | `QuarkPlaybackSpeedMenu` (already supports `0.5x`–`3.0x` via `MusicPlayerController.longAudioSpeeds`) and `MusicSleepTimerButton` (minutes + "End of chapter" + "Turn off timer") | `packages/quark_widgets/lib/src/core/quark_playback_speed_menu.dart`, `packages/quark_widgets/lib/src/music/music_audiobook_controls/music_sleep_timer_button.dart` |
| Background audio & lock-screen controls (#4768, #4802) | `audio_service: ^0.18.19`, `audio_service_mpris: ^0.2.1`, transitive `audio_session: 0.2.4` in `pubspec.lock`, `MediaSession` (`NativeMediaSession` + `BrowserMediaSession`), `MusicAudioHandler`, iOS `UIBackgroundModes: audio`, Android `FOREGROUND_SERVICE_MEDIA_PLAYBACK` + `WAKE_LOCK` + `AudioService` + `MediaButtonReceiver` | `pubspec.yaml:134`, `lib/services/media_session.dart`, `lib/services/media_session_io.dart`, `lib/services/media_session_web.dart`, `lib/services/music_audio_handler.dart`, `ios/Runner/Info.plist:72`, `android/app/src/main/AndroidManifest.xml:20` |
| Platform minimums & web interop | Android `minSdk = 24` (Android 7.0), iOS deployment target `15.0`, `package:web: ^1.1.1` already a direct dependency | `android/app/build.gradle.kts:55`, `ios/Runner.xcodeproj/project.pbxproj:478`, `pubspec.yaml:51` |

## Decision 1: where the voice comes from

Quark's readers skew older, often use modest or older phones, and chose Quark specifically to avoid monthly
subscriptions and cloud accounts (#4817, #4829). Cloud speech APIs (OpenAI, ElevenLabs, Google Cloud TTS, Amazon
Polly) are ruled out by both #4912 ("The book's text is never sent to a speech service") and #4817 Principle 6. That
leaves three real, subscription-free options:

| Criterion | Option 1: Device's built-in voices **(recommended)** | Option 2: On-device neural voice (e.g., Piper VITS via `sherpa_onnx`) | Option 3: Server-side voice on the Quark (e.g., Piper on the appliance) |
| --- | --- | --- | --- |
| **How it sounds** | Good to very good on iOS (Enhanced/Premium voices) and newer Android phones; more robotic on older budget Android phones unless the user installs a better system voice | Consistently warm, natural voice across all phones and tablets | Consistently warm, natural voice across all clients — including web browsers and Linux |
| **Privacy & subscriptions** | **100% private & free** once cloud voices are filtered out (`localService == true` / `network_required == false`) | **100% private & free** (runs locally on phone) | **100% private & free** (runs on the user's own Quark at home) |
| **App size & phone storage** | **0 MB** extra (voices live in the OS) | **+50–70 MB per voice model** (medium VITS + `espeak-ng` data) plus ~15–25 MB native ONNX runtime in the app bundle; multilingual households quickly hit 200+ MB | **0 MB** on the phone; **+60–100 MB+** in the Quark NixOS OTA closure plus per-language models |
| **RAM & battery on a low-end phone (2–3 GiB RAM)** | **Minimal** (OS manages speech engine; ~5–15 MB incremental, low battery draw) | **Heavy**: 60–120 MB active RAM on top of Flutter + book images (risks OOM kills on 2 GiB Android phones) and sustained CPU heat/battery drain over 2-hour listening sessions | **Minimal on the phone** (plays normal compressed audio); **moderate on the Quark** (a 2–4 GiB ARM SBC under `MemoryMax=90%` feels the load if 2+ family members listen at once) |
| **Word-by-word highlight timing** | **Built-in** on iOS, Android 8+ (API 26+), and most local desktop web voices | **Not built-in**: VITS outputs raw audio without word timestamps; needs phoneme-to-character alignment or falls back to sentence-only | **Not built-in**: needs server-side word alignment metadata streamed beside audio, or sentence-only highlighting |
| **Offline reading (plane / commute, #4920)** | **Works completely offline** | **Works completely offline** (once voice models are downloaded) | **Broken offline**: requires an active connection to the Quark at home |
| **Latency on play / skip sentence** | **Instant** (~50–150 ms) | **~150–300 ms** per sentence when run on a background isolate (freezes UI if run on main isolate) | **~300–1,000+ ms** over cellular/tailnet (synthesis + network round trip) |
| **Linux & web support** | Web: yes (where browser exposes local OS voices). **Linux: no** | Native Android/iOS/Linux: yes. Web: requires heavy WASM download + slow browser CPU inference | **Every platform**, including Linux desktop and browsers with no local voices |

### Why Option 1 wins

For an older reader on an inexpensive phone who wants to tap a book and hear it right away — at home, in a waiting
room, or on a flight — **Option 1 (the device's built-in voices)** is the only choice that adds zero download
waiting, zero extra RAM pressure, instant sentence skipping, native word-boundary highlighting, and true offline
operation with no setup.

- **Why not Option 2 (bundled on-device neural voice):** Shipping ONNX Runtime + Piper models makes the app much
  heavier, forces non-technical users to manage voice downloads per language inside Quark, risks out-of-memory
  crashes on 2–3 GiB Android phones, drains battery noticeably during evening reading, and loses reliable word-level
  highlighting without building a phoneme aligner.
- **Why not Option 3 (server-side voice on the Quark) as the primary engine:** It fails the moment the reader leaves
  Wi-Fi or puts their phone in airplane mode — cutting directly across offline books (#4920) — and adds NixOS
  appliance closure weight, new streaming endpoints, and SBC CPU contention.
- **Keeping the door open for Option 3 later:** Putting all speech behind a single narrow `ReadAloudEngine` interface
  means Quark can later add an **optional** "Quark server voice" backend (for Linux desktops or older Android phones
  whose built-in voice sounds rough) without touching the sentence splitter, highlighter, controls, or sleep timer.

## Decision 2: how Quark talks to the device's voices (and what happens on Linux)

Issue #4912 asks for a comparison between a plugin (Option A) and our own thin platform layer (Option B), plus a
clear call on Linux.

### Comparing Option 1a (`flutter_tts` + `package:web`) vs Option 1b (all in-repo channels)

| Criterion | Option 1a: `flutter_tts` on iOS & Android + `package:web` on Web **(recommended)** | Option 1b: In-repo Swift & Kotlin platform channels + `package:web` on Web |
| --- | --- | --- |
| **Dependency & license** | Adds **one** pub package: `flutter_tts` (v4.2.x, **MIT License**, maintained by Daniel Lutton / `dlutton`). Web stays on `package:web` (already in `pubspec.yaml`) | **Zero** new pub dependencies |
| **Code we maintain** | Thin Dart adapter (~150 lines) wrapping `flutter_tts` on iOS/Android + ~120 lines of `package:web` for Web | ~150 lines Swift (`AVSpeechSynthesizer`) + ~180 lines Kotlin (`TextToSpeech`) + ~120 lines `package:web` + Dart channel plumbing |
| **Word-boundary support** | **iOS:** `setProgressHandler` -> `willSpeakRangeOfSpeechString` (iOS 7+). **Android:** `setProgressHandler` -> `UtteranceProgressListener.onRangeStart` (**API 26+ / Android 8.0+**; silent fallback on API 24–25). **Web:** `SpeechSynthesisUtterance.onboundary` via `package:web` | Identical native OS hooks, with direct access to native `NSRange` / `onRangeStart` / utterance queues |
| **Offline-only privacy filter** | **iOS:** all `AVSpeechSynthesisVoice` voices are on-device. **Android:** `flutter_tts`'s `getVoices` returns `network_required` (from `Voice.isRequiresNetworkConnection()`) and `quality` so Quark filters out cloud voices. **Web:** `package:web` filters strictly on `voice.localService == true` (avoiding `flutter_tts`'s web wrapper, which omits `localService`) | Direct access to `isRequiresNetworkConnection()` on Android and `localService` on Web |
| **Audio session & Phase 2 control** | `flutter_tts` exposes `setSharedInstance` and `setIosAudioCategory` on iOS, which must be verified not to fight with `audio_session` and `media_kit` (Ticket 1). Pausing mid-utterance on iOS can be quirky in `flutter_tts`, so pause/resume restarts cleanly at the current sentence or word | Complete control over `AVAudioSession`, zero risk of a plugin overriding `audio_session`, and direct native pre-queuing of the next `AVSpeechUtterance` for Phase 2 screen-off playback |
| **Linux support** | None (`flutter_tts` does not support Linux) | None |

### Why Option 1a is recommended (with Ticket 1 as a gate)

The owner noted *"if there's existing tools to do this that's great."* `flutter_tts` is the standard MIT-licensed
Flutter speech plugin, covers iOS and Android out of the box, exposes Android's `network_required` and `quality`
flags, and reports word boundaries on both phone platforms. Writing only the Web half directly on `package:web`
closes the one real privacy hole in `flutter_tts` (Chrome and Edge exposing cloud voices with `localService: false`)
without forking or vendoring anything (`AGENTS.md` forbids vendoring upstream packages).

**Honest caveat (per #4912 acceptance criteria):** This docs-only PR did not run on physical iOS or Android hardware.
Before building the full UI, **Ticket 1** runs a short real-device and browser verification spike checking
`flutter_tts` word-boundary delivery, `network_required` filtering, rate mapping, and `audio_session` coexistence on
an iPhone, a budget Android phone, Chrome, Safari, and Firefox. If Ticket 1 discovers that `flutter_tts` fights
`audio_session` or breaks screen-off chaining on iOS, swapping to Option 1b affects only the ~150-line engine
adapter behind `ReadAloudEngine`.

### Enforcing "on-device voices only" on every platform

The privacy promise — *"The book's text is never sent to a speech service"* — is enforced in code, not left to
chance:

| Platform | How cloud voices are blocked | What happens if zero local voices exist |
| --- | --- | --- |
| **iOS** (`AVSpeechSynthesizer`) | All system `AVSpeechSynthesisVoice` voices (Default, Enhanced, Premium, Personal Voice) synthesize strictly on-device | Always has at least one built-in voice |
| **Android** (`TextToSpeech`) | Filter `getVoices` to entries where `network_required == false` (maps to `!Voice.isRequiresNetworkConnection()`). Never select or list network voices | Read Aloud shows a plain-language notice: *"No offline voice is installed on this phone. Install one in Settings → Text-to-speech."* |
| **Web** (`window.speechSynthesis` via `package:web`) | Filter `getVoices()` strictly to `voice.localService === true`. Never fall back to Chrome's "Google US English" or Edge's "Online (Natural)" cloud voices (this also avoids Chrome's well-known 15-second cut-off bug on cloud voices) | Hide the Read Aloud button (or explain in the voice sheet that this browser has no on-device voices) |
| **Linux** | Not supported in Phases 1–2 | **Hide the Read Aloud button completely** |

### Why the Read Aloud button is hidden on Linux

Linux desktops do not share one dependable speech engine: `speech-dispatcher` is absent on many installations,
default `espeak-ng` voices are harsh for long-form reading, and word-boundary events are unreliable across backends.
Showing a broken or silent button would contradict Quark's *"tap and it works"* principle (#4817). Hiding the button
whenever `ReadAloudEngine.isSupported` is `false` keeps Linux clean today and makes Read Aloud appear
automatically if an optional server-side Quark voice (Option 3) is ever added later.

## Decision 3: splitting sentences, mapping locators, and handling non-prose blocks

### Plain-language model

Rather than handing a whole 25-page chapter to the phone's voice at once, Quark reads **one sentence at a time**.
That makes **Back one sentence** and **Forward one sentence** instant, keeps the sleep timer from cutting off in the
middle of a word, works safely within Android's per-utterance length cap (`TextToSpeech.getMaxSpeechInputLength()`,
typically 4,000 characters), and guarantees that your saved place in the book is always a real text locator — never
an audio timestamp that breaks if you change voices or font size.

### Mapping every spoken sentence back to a `BookLocatorRange`

A chapter arrives as a `List<QuarkDocumentBlock>` (`packages/quark_widgets/lib/src/document_view/quark_document.dart`).
A pure-Dart `BookSpeechPlan` converts a chapter's blocks into an ordered list of `SpokenSentence` items:

```text
SpokenSentence {
  chapter: int                  // 0-based spine index (matches BookLocator.chapter)
  block: int                    // 0-based block index in the chapter
  range: BookLocatorRange       // exact UTF-16 [startOffset, endOffset) in the rendered block
  spokenText: String            // text sent to the speech engine
  offsetMap: List<int>          // maps each UTF-16 index in spokenText -> UTF-16 offset in the rendered block
  pauseBeforeMs: int            // e.g. 600 ms before a heading, 800 ms after a scene break
  pauseAfterMs: int             // natural beat after headings, list items, or paragraphs
  isAnnouncement: bool          // true for "Picture: …" or "Table skipped" (highlights block frame, not words)
}
```

**Why `offsetMap` matters:** In a rendered paragraph, runs are concatenated into one UTF-16 string that `BookLocator`
and `BookChapterPaginator` index into (`docs/design/book-reader.md`, Decision 3). If a paragraph contains an inline
footnote marker like `the whale¹ was vast`, Quark omits `¹` (`Run.noteRef == true`) from `spokenText` so the voice
does not read `"the whale one was vast"`. Because `offsetMap` records where each spoken character sits in the
rendered block, when the voice reports word range `[10, 14)` (`"was"`), Quark translates it cleanly to rendered
UTF-16 offsets `[11, 15)` — so the highlight never drifts by a single character after a footnote marker.

### Deterministic sentence splitting rules

Splitting runs entirely in Dart with no native dependencies, so behavior is identical on iOS, Android, and Web and
fully unit-testable:

1. **Block boundaries always end a sentence.** A heading, paragraph, or list item never merges into the next block.
2. **Sentence-ending punctuation:** Split after `.`, `!`, `?`, or `…` followed by optional closing quotes/brackets
   (`"`, `'`, `”`, `’`, `)`, `]`) and whitespace (or end of block).
3. **Avoid false splits:** Do not split after common abbreviations (`Mr.`, `Mrs.`, `Ms.`, `Dr.`, `St.`, `Prof.`,
   `Jr.`, `Sr.`, `vs.`, `etc.`, `e.g.`, `i.e.`, single-letter initials like `U.S.` or `H. Melville`) or inside
   decimal numbers (`3.14`).
4. **Cap overly long sentences (~350 characters):** Some classic novels (including `moby-dick.epub`) have 800-character
   sentences. Past ~350 characters, soft-split at the nearest `;`, `:`, `—`, or `,` so skipping back/forward feels
   responsive and browser/Android utterance limits are never hit.
5. **Resuming from any `BookLocator`:** When the reader presses **Read aloud** on a page (or taps a sentence), Quark
   finds the first `SpokenSentence` whose `range.end > startLocator` (defaulting to the top of the current visible
   page, `BookReaderController.visibleRange.start`).

### What happens at pictures, tables, footnotes, and other special blocks

| Block / run in `QuarkDocumentBlock` | What Read Aloud does | Why |
| --- | --- | --- |
| **Heading (`QuarkDocumentHeading`)** | Speaks the heading with a ~600 ms pause before and ~450 ms pause after | Gives a clear spoken cue for new chapters and sections |
| **Paragraph (`QuarkDocumentParagraph`)** | Splits into sentences; omits inline `Run.noteRef` superscripts while keeping `offsetMap` aligned | Reads prose smoothly without saying `"one"`, `"two"` mid-sentence |
| **List item (`QuarkDocumentListItem`)** | Speaks ordered markers (`"1."`, `"2."`) and skips bullet glyphs (`"•"`), with a short pause between items | Avoids robotic `"bullet"` repetition |
| **Picture (`QuarkDocumentImage`)** | If `image.alt` is meaningful (non-empty and not just a filename like `fig01.jpg`), speaks *"Picture: \<alt\>"* with a subtle border highlight; otherwise skips silently with a ~300 ms beat | Helpful descriptions are read; decorative dividers or unlabeled plates don't interrupt a story |
| **Table (`QuarkDocumentTable`)** | **Small tables** (<= 12 rows and <= 40 non-empty cells): reads row by row, pausing briefly between cells and rows. **Larger tables:** announces *"Table skipped — tap to view"* and moves on | Short tables (dates, cast lists) stay readable; 200-cell appendix tables never trap the listener |
| **Footnote body (`Block.note != null`)** | Skipped in the main spoken stream | Footnotes placed inline or at chapter ends aren't read out of context; tapping any footnote link still opens `QuarkBookNoteSheet` |
| **Scene break (`QuarkDocumentSceneBreak`) & page break (`QuarkDocumentPageBreak`)** | Silent ~800 ms pause | Never reads `"asterisk asterisk asterisk"` aloud |
| **Omitted content (`QuarkDocumentOmitted`)** | Skipped silently | Never interrupts a story with `"script not shown"` |

## Decision 4: keeping the highlight and the page in step

### Two-tier highlight with automatic sentence fallback

`BookSliceHighlightPainter` (`packages/quark_widgets/lib/src/books/quark_book_view/book_selectable_slice.dart:25`)
already paints saved highlights, search matches, and text selection **behind** the text so fills never obscure
letters. Read Aloud adds one repaint-only `ValueListenable<BookReadAloudHighlight?>` holding:

- `sentenceRange` (`BookLocatorRange?`): painted in a gentle tint across the full sentence being spoken.
- `wordRange` (`BookLocatorRange?`): painted on top in a crisper accent tint over the single word being spoken.

**How fallback works:**

1. As soon as a sentence starts, `sentenceRange` lights up immediately and `wordRange` starts `null`.
2. Whenever the speech engine fires a word-boundary event (`willSpeakRangeOfSpeechString` on iOS, `onRangeStart` on
   Android API 26+, `onboundary` with `name == 'word'` on Web), Quark maps `[start, end)` through
   `SpokenSentence.offsetMap` to a `BookLocatorRange` and updates `wordRange`.
3. If a device or voice never fires word-boundary events — for example an older Android 7.0/7.1 phone (API 24–25,
   which Quark supports since `minSdk = 24`), a third-party Android TTS engine that omits `onRangeStart`, or a
   browser voice without `onboundary` — `wordRange` simply stays `null` and the reader sees clean, steady
   **sentence-by-sentence highlighting**. Quark never uses fake guessed word timers, which drift out of sync as soon
   as a voice pauses at a comma.

**Visual clarity & performance on low-end phones:**

- **Palette contrast:** Both highlight colors are derived from `QuarkReaderPalette` using its existing
  `minimumContrast` guard (`quark_reader_palette.dart:87`), so text stays legible across Paper, Warm, Sepia, Sage,
  Slate, Night, and Custom themes, and visually distinct from saved yellow/green/blue/pink highlights.
- **Zero layout churn:** Updating `wordRange` 3–6 times per second triggers only `CustomPainter` repaint on the
  single slice containing that block — never rebuilding `QuarkBookView` or invoking `BookChapterPaginator`.

### Turning pages and scrolling automatically

- **Paged mode (`BookPagedView`):** Before speaking a sentence — and whenever a word boundary inside a paragraph
  split across two pages moves past `visibleRange.end` — `BookReaderController` checks whether the active locator is
  visible. If not, it calls `view.jumpTo(locator)` (using the reader's chosen slide/fade/none animation, or instant
  switch under reduced motion).
- **Scrolling mode (`BookScrollView`):** When the spoken sentence moves into the bottom third or off-screen, the
  view gently scrolls it into the upper third (instant jump under reduced motion).
- **Chapter boundaries:** While reading chapter `N`, `BookReaderController.keepChapters` already pre-loads chapter
  `N + 1` in the background (`book_reader_controller.dart:2910`). Finishing the last sentence of chapter `N` pauses
  for ~1 second and moves straight into chapter `N + 1` (unless the sleep timer is set to **End of chapter**). At
  the end of the last chapter, Read Aloud stops cleanly and shows `QuarkBookEndPanel`.
- **Manual navigation while listening:** If the reader manually swipes to another page or jumps via Contents or
  Search, Read Aloud pauses cleanly so the voice doesn't keep reading an unseen page behind their back; tapping
  **Play** (or tapping a sentence on the new page) resumes right there.
- **Coexistence with other reading comfort features (#4829):**
  - **Hands-free auto-advance (#4915):** Mutually exclusive with Read Aloud. Starting Read Aloud stops Auto-advance,
    and starting Auto-advance stops Read Aloud.
  - **Reading ruler (#4913):** Allowed to stay on; spoken highlights paint inside the text column beneath the ruler.
  - **Screen readers — VoiceOver / TalkBack (#4914):** Read Aloud never starts automatically. If a screen-reader
    user explicitly starts Read Aloud, Quark announces `"Reading aloud"` once via `SemanticsService` and does **not**
    emit live-region updates on every word or sentence, so VoiceOver/TalkBack never talks over the book's voice.

## Decision 5: controls, speed, voice choice, and sleep timer

Every control follows #4817's principles: **plain words**, **visible buttons (no hidden gestures)**, and **48 dp
minimum touch targets** for unsteady hands.

### On-screen controls

1. **Top bar button:** A **Read aloud** icon button (`reader_read_aloud`, speaker/headphones glyph, tooltip
   `"Read aloud"`) sits in `BookReaderPage`'s top bar beside Auto-advance and Bookmark (hidden on Linux or when the
   device has zero local voices). Tapping it starts reading from the top of the current page and shows the compact
   Read Aloud bar along the bottom.
2. **Compact bottom bar (`QuarkBookReadAloudBar`):** Modeled directly on `QuarkBookAutoAdvanceBar`
   (`packages/quark_widgets/lib/src/books/quark_book_auto_advance_bar.dart`), taking the scrubber's place while
   active so the page stays uncluttered:
   - **Back one sentence** (`skip_previous` / step-back icon)
   - **Play / Pause** (prominent primary button)
   - **Forward one sentence** (`skip_next` / step-forward icon)
   - **Speed** (`QuarkPlaybackSpeedMenu`, showing e.g. `1.00x`)
   - **Sleep timer** (`MusicSleepTimerButton`, moon icon + countdown when active)
   - **Voice** button (opens a clean bottom sheet for voice selection)
   - **Stop** (`close`, ends Read Aloud and returns the page to normal reading)
3. **Read from anywhere on the page:** While the Read Aloud bar is open, tapping any word jumps the voice to that
   sentence. During normal reading, selecting text also offers **"Read from here"** in `QuarkBookSelectionMenu`.

### Speed (`0.5x` to `3.0x`)

- **Shared picker:** Reuses `QuarkPlaybackSpeedMenu`
  (`packages/quark_widgets/lib/src/core/quark_playback_speed_menu.dart`) with the same nine steps as audiobooks
  (`MusicPlayerController.longAudioSpeeds`: `0.5`, `0.75`, `1.0`, `1.25`, `1.5`, `1.75`, `2.0`, `2.5`, `3.0`).
- **Stored per device:** Saved in `AppSettings` under its own key (`readAloudSpeed`, separate from `longAudioSpeed`
  so an older user's preferred speech-voice pace doesn't alter their human-narrated audiobooks).
- **Changing speed while speaking:** Takes effect right away by restarting the current sentence at the new rate.
- **Platform rate calibration:** Android (`setSpeechRate`) and Web (`utterance.rate`) treat `1.0` as normal speed
  and scale linearly (`0.5`–`3.0`). iOS `AVSpeechUtterance.rate` is **non-linear** (`0.0` min, `0.5` normal, `1.0`
  max), so the iOS adapter maps `0.5x`–`3.0x` through a calibrated piecewise curve (e.g., `0.5x -> 0.35`,
  `1.0x -> 0.50`, `2.0x -> 0.65`, `3.0x -> 0.78`, clamped safely below `1.0` so `3.0x` remains intelligible; exact
  points verified in Ticket 1).

### Choosing a voice

- **Automatic language match:** `GET /api/v0/books/manifest` already sends `metadata.language`
  (`internal/books/reader.go:604`). Adding `language` to `BookManifest` (`lib/models/book_manifest.dart`) lets
  Quark match the book's primary language tag (e.g., `en-GB` -> `en-GB` first, then any `en-*`; if blank, fall back
  to the device's locale).
- **Best local voice by default:** Among matching **offline/local** voices, sort higher-quality voices first
  (iOS `Enhanced` / `Premium` above `Compact`; Android higher `quality` score first) so the first tap sounds warm
  without requiring setup.
- **Voice sheet:** Shows plain names (`"Samantha (Enhanced)"`, `"Daniel"`), a **Play sample** button beside each
  row, a **"Show all languages"** toggle (in case a book's metadata tag is wrong or missing), and a one-sentence
  plain-language tip at the bottom on getting warmer free system voices (e.g. on iOS: *"More voices are available
  free in your iPhone's Settings → Accessibility → Spoken Content → Voices"*).
- **Remembered per language on this device:** Saved as a small JSON map in `SharedPreferences` (`readAloudVoices`,
  keyed by primary language code such as `en`, `es`, `fr`), because voice identifiers are device-specific and should
  not sync across an iPhone and an Android tablet.

### Sleep timer (`15`, `30`, or `60` minutes, or `End of chapter`)

- **Shared widget:** Reuses `MusicSleepTimerButton`
  (`packages/quark_widgets/lib/src/music/music_audiobook_controls/music_sleep_timer_button.dart`) with
  `after: [Duration(minutes: 15), Duration(minutes: 30), Duration(minutes: 60)]` and `onSleepAtChapterEnd`.
- **Clean sentence finish:** When a timed countdown hits `0:00`, Read Aloud finishes the **current sentence** instead
  of cutting a word in half, then pauses, saves the locator, and releases the screen wakelock so the phone sleeps.
- **End of chapter:** Pauses cleanly after the last sentence of the current `spine` item (same behavior as
  `MusicPlayerController`'s end-of-chapter timer).
- **Saving your place:** As each sentence finishes (throttled to match existing `BookReaderController.savePosition`
  cadence, and flushed immediately on pause, stop, or app background), Quark saves the sentence's start
  `BookLocator` to `reading_state` and `ReadingPlaceStore`. Reopening the book on another device lands on that exact
  sentence — and never starts talking on its own.

## Decision 6: interruptions, background playback, and lock-screen controls

### Phase 1 (required from day one): headphone unplug, phone calls, and music handoff

Quark already has `audio_session: 0.2.4` in `pubspec.lock` (pulled in by `audio_service`). Promoting it to a direct
dependency in `pubspec.yaml` gives Read Aloud reliable OS audio etiquette with minimal code:

- **Audio session setup:** Call `AudioSession.instance.configure(const AudioSessionConfiguration.speech())` before
  speaking. On iOS this sets the `.playback` category with `.spokenAudio` mode so Read Aloud works even when the
  physical silent switch is flipped; on Android it requests `AUDIOFOCUS_GAIN` with `CONTENT_TYPE_SPEECH`.
- **Headphones unplugged (`becomingNoisyEventStream`):** Pauses Read Aloud immediately when wired headphones are
  pulled or Bluetooth disconnects, so a book never blasts out of the phone speaker in a quiet room.
- **Incoming calls and interruptions (`interruptionEventStream`):** Pauses immediately when a phone call, FaceTime,
  alarm, or voice assistant starts. When an interruption ends (`begin == false`), Read Aloud stays paused rather
  than abruptly talking again right after a phone call (less startling for older readers; one tap resumes).
- **Handoff with Music / Audiobooks:** Starting Read Aloud pauses `MusicPlayerController.instance` if it is playing;
  starting Music or an audiobook pauses Read Aloud.
- **Screen stay-awake:** While actively speaking in Phase 1, `BookReaderController._updateWakelock` keeps the screen
  awake (`wakelock_plus`, already wired at `book_reader_controller.dart:1636`), and releases it on pause, stop, or
  sleep-timer end.

### Phase 2 (recommended second phase): screen-off playback and lock-screen controls

Issue #4912 explicitly recommends making screen-off reading and lock-screen controls a **second phase**. That split
is still the right call — even though Quark's music player (#4802) already laid most of the OS groundwork:

**What Phase 2 reuses directly from the music engine work (#4802):**

- `ios/Runner/Info.plist:72` already declares `UIBackgroundModes: audio`.
- `android/app/src/main/AndroidManifest.xml:20`, `:87`, `:96` already declare `FOREGROUND_SERVICE`,
  `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `WAKE_LOCK`, `POST_NOTIFICATIONS`, `com.ryanheise.audioservice.AudioService`,
  and `MediaButtonReceiver`.
- `lib/services/media_session.dart`, `media_session_io.dart`, `media_session_web.dart`, and
  `lib/services/music_audio_handler.dart` already bridge `audio_service` (iOS Lock Screen / Control Center, Android
  media notification / lock screen / foreground service) and browser `navigator.mediaSession`.

**Why Phase 2 still warrants its own focused ticket (instead of blocking Phase 1):**

1. **Single process-wide `AudioHandler`:** `NativeMediaSession.registerWithSystem`
   (`lib/services/media_session_io.dart:152`) calls `AudioService.init` once per app process and binds it to
   `MusicAudioHandler`, whose `update(...)` takes a `MusicTrack`. Sharing it between Music and Read Aloud requires
   generalizing `MediaSession` metadata (`MediaSessionItem`: title, subtitle/chapter, artist, art URI, duration) and
   routing ownership through one small coordinator so Music and Read Aloud never overwrite each other's notification.
2. **Keeping iOS awake between sentences:** With the screen locked, iOS only keeps the app alive while audio is
   actively flowing; an asynchronous Dart gap between finishing sentence `k` and calling `speak(k + 1)` can let iOS
   suspend the process mid-chapter. Phase 2 must pre-queue the next sentence (or chain directly from the completion
   callback) and verify sustained 30-minute screen-off listening on a physical iPhone and a budget Android phone
   under Doze mode.
3. **Lock-screen control mapping:**
   - **Title / Subtitle / Artist / Cover:** Book title, current chapter name (from `BookManifest.contents`), author,
     and cached cover file (`ThumbnailCacheManager`).
   - **Play / Pause:** Pauses or resumes Read Aloud.
   - **Previous / Next (and headset double/triple-click):** Back one sentence / Forward one sentence.
4. **Foreground catch-up:** While the screen is locked, Read Aloud keeps advancing sentences, updating the
   notification, and saving locators without running off-screen page animations; when `AppLifecycleState.resumed`
   fires, `BookReaderPage` jumps `QuarkBookView` straight to the sentence currently being spoken and resumes live
   highlighting.
5. **Web limitation (documented honestly):** Mobile browsers suspend `window.speechSynthesis` in background tabs and
   do not expose lock-screen Media Session controls without a playing `<audio>` element. Screen-off listening with
   lock-screen controls is therefore a native iOS and Android app feature; web browsers keep Phase 1 foreground
   reading. Phase 2 also updates the plain-language background-audio note in `docs/privacy-policy.md` and
   `lib/pages/privacy_page.dart:327`.

## Decision 7: offline behavior

Read Aloud is designed so that **internet loss never interrupts a voice**:

- **Speech synthesis:** 100% offline by construction, because cloud voices are excluded on every platform. A voice
  that works in the living room works identically on a flight.
- **Chapter text today (before #4920 lands):** `BookReaderController` keeps the active chapter window plus up to
  `keptChapters = 6` LRU chapters in memory (`book_reader_config.dart:27`). If Wi-Fi drops mid-chapter, Read Aloud
  keeps reading through the current chapter and any already-fetched next chapter without interruption. When it
  reaches an unloaded chapter while offline, it pauses cleanly at the chapter boundary, saves the exact locator in
  `ReadingPlaceStore`, and shows *"Can't load the next chapter while offline"* with **Retry**.
- **Chapter text once Offline Books (#4920) lands:** As noted in `docs/design/book-reader.md`, offline books store
  the same manifest JSON and NDJSON chapter streams on the device behind `BookReaderService`. Read Aloud consumes
  chapters solely through `BookReaderController`, so downloaded books read aloud end-to-end with zero connection and
  zero changes to the Read Aloud code.

## Follow-up build tickets

Ordered by dependency. Tickets 1–5 deliver complete Phase 1 Read Aloud (in-app voice, word/sentence highlight,
auto-page-turn, speed, voice picker, sleep timer, headphone/call pause); Ticket 6 delivers Phase 2 (screen-off
background playback and lock-screen controls).

1. **`books: verify on-device TTS word boundaries, offline voice filtering, and audio_session on real phones and browsers`** — **Size: S.**
   Run a throwaway spike testing `flutter_tts` on a physical iPhone (iOS 15+), a budget Android phone (API 26+ and
   checking API 24/25 fallback behavior), and a `package:web` `window.speechSynthesis` prototype in Chrome, Safari,
   and Firefox. Verify: (a) word-boundary event firing and UTF-16 offset accuracy, (b) `network_required` (Android)
   and `localService` (Web) cloud-voice filtering, (c) iOS `AVSpeechUtterance.rate` calibration across `0.5x`–`3.0x`,
   and (d) `flutter_tts` coexistence with `audio_session` and `media_kit`. Record the measured matrix in
   `docs/design/read-aloud.md` and confirm Option 1a vs Option 1b before starting Ticket 3.
   **Difficulty: standard (self-contained hardware/browser spike with clear pass/fail criteria).**

2. **`books: split chapters into spoken sentences mapped to BookLocatorRange and parse manifest language`** — **Size: S.**
   Add `language` to `BookManifest` (`lib/models/book_manifest.dart`, already emitted by
   `internal/books/reader.go:604`) and build pure-Dart `BookSpeechPlan` / `SpokenSentence` with `offsetMap`
   (handling abbreviations, decimals, quotes, 350-char soft splits, footnote `noteRef` omission without offset drift,
   `Block.note` skipping, image alt text, small vs large tables, headings, scene breaks, and omitted blocks). Add
   comprehensive unit tests including long sentences from `moby-dick.epub`.
   **Difficulty: standard (pure-Dart text segmentation and locator mapping with thorough unit tests).**

3. **`books: add ReadAloudEngine (flutter_tts on mobile, package:web local-only on web) and audio_session interruption handling`** — **Size: M.**
   Define the `ReadAloudEngine` interface (matching `MusicEngine`'s platform-split pattern), implement iOS/Android
   using `flutter_tts` (or thin Swift/Kotlin channels if Ticket 1 flags a blocker) and Web using `package:web` with
   strict `localService == true` filtering, add Android `<queries>` for `TTS_SERVICE` in `AndroidManifest.xml`,
   promote `audio_session` to a direct dependency in `pubspec.yaml`, pause on headphone unplug
   (`becomingNoisyEventStream`) and calls/interruptions (`interruptionEventStream`), and arbitrate playback with
   `MusicPlayerController.instance`. Waits for Ticket 1.
   **Difficulty: hard (cross-platform audio session lifecycle, privacy voice filtering, and OS rate/event quirks).**

4. **`books: paint live word and sentence highlights and auto-follow pages in QuarkBookView`** — **Size: M.**
   Add a repaint-only `BookReadAloudHighlight` (`sentenceRange`, `wordRange`) listenable to `QuarkBookView` and
   `BookSliceHighlightPainter` (`book_selectable_slice.dart`) with palette-safe contrast colors across all six
   themes + custom, automatic sentence-only fallback when `wordRange` is null, auto page turn in `BookPagedView` and
   upper-third auto-scroll in `BookScrollView` (respecting reduced motion), mutual exclusion with Auto-advance
   (#4915), and VoiceOver/TalkBack coexistence (no per-word live-region spam). Add widget tests. Waits for Ticket 2.
   **Difficulty: standard (well-scoped extension to `QuarkBookView` highlight painting and page-follow logic).**

5. **`books: add Read aloud controls, voice picker, 0.5x–3.0x speed, and sleep timer to BookReaderPage`** — **Size: M.**
   Add the **Read aloud** button to `BookReaderPage` (hidden on Linux and when `ReadAloudEngine.isSupported` is
   false), build `QuarkBookReadAloudBar` (back/forward one sentence, play/pause, `QuarkPlaybackSpeedMenu` 0.5x–3.0x,
   `MusicSleepTimerButton` 15/30/60 min + End of chapter finishing the current sentence, voice picker sheet with
   language filtering, sample playback, and plain-language OS voice download tip, and stop), wire tap-to-read and
   **"Read from here"** in `QuarkBookSelectionMenu`, save `readAloudSpeed` and per-language voice choices in
   `AppSettings`, keep the screen awake via `wakelock_plus` while speaking, and show a clean offline chapter-boundary
   retry state. Waits for Tickets 2, 3, and 4.
   **Difficulty: standard (UI wiring, state controller, and widget tests over established reader patterns).**

6. **`books: Phase 2 — background screen-off Read Aloud and lock-screen controls via shared MediaSession`** — **Size: M.**
   Generalize `MediaSession` and `MusicAudioHandler` (`lib/services/media_session*.dart`, `music_audio_handler.dart`)
   behind a shared coordinator so Music and Read Aloud cleanly share the single process-wide `audio_service` handler;
   show book title, chapter name, author, and cached cover on the lock screen and Android media notification with
   Play/Pause and Back/Forward one sentence controls; pre-queue/chain utterances across screen-off boundaries on iOS
   and Android Doze; sync `QuarkBookView` on `AppLifecycleState.resumed`; and update `docs/privacy-policy.md` and
   `lib/pages/privacy_page.dart`. Waits for Ticket 5.
   **Difficulty: hard (shared OS foreground-service/MediaSession ownership and screen-off iOS/Android lifecycle).**

## Open questions for the owner

1. **Confirm Option 1 (built-in on-device voices, local-only) for Phases 1–2?** Neither bundled neural voices
   (Option 2) nor server-side Piper on the Quark (Option 3) fits low-end phones and offline reading as cleanly, while
   keeping `ReadAloudEngine` pluggable leaves Option 3 open later.
2. **Confirm Option 1a (`flutter_tts` MIT on iOS/Android + `package:web` local-only adapter on Web) vs Option 1b
   (in-repo Swift/Kotlin channels + `package:web`, zero new dependency)?** Ticket 1 tests `flutter_tts` on real
   hardware first so we can still choose 1b cheaply if any snag appears.
3. **Confirm hiding the Read Aloud button on Linux** (and on any browser exposing zero local voices) rather than
   shipping `speech-dispatcher` or allowing cloud voices?
4. **Confirm keeping screen-off background playback and lock-screen controls in Phase 2 (Ticket 6)** so Phase 1
   (in-app read aloud with highlights, speed, voice picker, sleep timer, and headphone/call pause) lands sooner?
5. **Confirm the non-prose rules:** skipping footnote bodies and large tables (> 12 rows or > 40 cells, with a brief
   *"Table skipped — tap to view"* cue), reading small tables and meaningful image alt text, and pausing silently at
   scene breaks?
