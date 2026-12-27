# Bluetooth music output from a Quark display frame

<!-- cspell:ignore A2DP AVRCP HFP HSP HID HOGP OBEX SBC LDAC kbps WirePlumber PipeWire BlueZ bluez5 bluetoothd bluedroid btusb btbcm hci_uart uart BCM43455 Allwinner Mali GLES armeabi PF1007L AiMOR BIUFRAME Rockchip RK3126 RK3566 Amlogic S922X ODROID odroidn2 rpi4b Panfrost simpledrm greetd rtkit polkit dbus godbus D-Bus libmpv libspa wpctl wpcli autoswitch bredr bredr-only JustWorksRepairing DiscoverableTimeout Pairable AutoEnable ReconnectAttempts ReconnectIntervals FastConnectable ConnectProfile RemoveDevice StartDiscovery StopDiscovery GetManagedObjects ObjectManager AgentManager1 Agent1 Adapter1 Device1 Battery1 RequestConfirmation RequestAuthorization becomingNoisyEventStream AUDIO_BECOMING_NOISY AudioManager AudioDeviceInfo isBluetoothA2dpOn getDevices TYPE_BLUETOOTH_A2DP BLUETOOTH_SETTINGS AAudio OpenSL CoreAudio MPRIS E2EE ReplayGain Vorbis FLAC Opus WMA AAC M4A M3U8 localStorage WakeLock webkitFullscreenElement mozFullScreenElement webkitExitFullscreen mozCancelFullScreen nowPlaying nowPlayingStore RefuseForDisplay WithDisplayAccess IsDisplaySession apiutil accessutil authutil serverutil eventbus storageutil depguard CNAME Tailscale MagicDNS OTA zramSwap kB KiB MiB GiB dBFS ES5 ES6 UInt8Array html css js -->

**Status: Partly built** (Tickets 2 and 3 shipped, #5463 and #5675; Ticket 1 is still open) (#3019 spike findings and design for #3442, under epic #3016). The owner
delegated the tool and stack choice. This document audits the frame, music, and NixOS code on `origin/main`, sets
out the audio path options for both repurposed Android frames and NixOS desktop kiosks, draws the exact boundary
between what must live in `nix/` and what the Quark backend can do over D-Bus, and covers pairing without a
keyboard, reconnect behavior, volume and latency, what the person sees, failure modes, pairing security, and
numbered follow-up build tickets. No application code or NixOS module is changed in this pull request.

> [!NOTE]
> **Hardware verification caveat:** This spike was conducted against the codebase and hardware records in #3017 and
> #3018 without a physical PF1007L photo frame or Bluetooth speaker attached to this session. Every claim verified
> from code is cited with file paths and line numbers; every behavior that depends on the real Android 6.0.1 /
> Firefox 143 Bluetooth stack or single-chip 2.4 GHz radio coexistence is explicitly gated in **Ticket 1** before
> UI or OS code is merged.

## The decision in short

1. **Source and direction (already settled with the owner on #3442, 2026-10-17):** The frame plays music from the
   household's **Quark music library only**. The reverse case — using a photo frame as a Bluetooth speaker (A2DP
   Sink) for a phone — is out of scope for #3019 and #3442.
2. **Two real display targets, two matching audio paths:**
   - **Repurposed Android frames and tablets running `/frame` (PF1007L / Android 6+):** Add a lazy-loaded ES5
     `<audio>` player (`player.js`) to `/frame` that streams direct-play tracks from `/api/v1/files/download` and
     browses the now-shipped `/api/v1/music/*` library once display sessions gain read-only audio access. Android
     handles Bluetooth A2DP pairing and routing; **zero `nix/` changes** and **zero server-side Bluetooth code**
     are needed. Pairing stays a one-time touch step in Android's Bluetooth settings (per the owner's 2026-10-17
     decision on #3442).
   - **NixOS desktop kiosk displays (`rpi4b-desktop`, `odroidn2-desktop` running `quark-de` + `quark-desktop`):**
     Play through the existing native `MediaKitMusicEngine` (`libmpv`) → **PipeWire + WirePlumber** (already
     enabled in `nix/modules/desktop.nix`) → **BlueZ A2DP**. Because a NixOS kiosk has no keyboard and no Android
     Settings UI, the person pairs and manages speakers **from the Quark phone app** over a thin Go system D-Bus
     bridge (`github.com/godbus/dbus/v5`, already in `go.mod`). Only the root-required OS pieces — `hardware.bluetooth`,
     a WirePlumber A2DP-only / no-fallback drop-in, and a scoped D-Bus policy for user `quark` — live in
     `nix/modules/desktop.nix`. The headless `nix/modules/appliance.nix` image and its `#2378` patent-free closure
     stay completely untouched.
3. **Never play through the frame's built-in speaker:** When a Bluetooth speaker turns off or walks out of range,
   playback **pauses immediately** and never falls back to the frame's built-in speaker (or HDMI/3.5 mm output on a
   kiosk). When the speaker reconnects, resuming stays **manual** (tap Play) so music never starts unexpectedly in
   a quiet room.
4. **Music keeps playing while the photo slideshow runs:** On `/frame`, starting an album, artist, or playlist keeps
   the slideshow running with a slim, touch-friendly now-playing strip at the edge of the screen — separate from
   `#4720`'s phone-remote Now Playing view, which continues to work when the person plays music on their phone.
5. **Security by default for headless pairing:** A NixOS kiosk is **never discoverable or open to pairing at rest**. Only
   an admin on a signed-in phone can open a 60-second outbound pairing window filtered to Bluetooth audio speakers
   (A2DP Sink UUID `0x110B`). Unsolicited inbound pairing requests, silent key-overwrite re-pairing
   (`JustWorksRepairing = "never"`), Bluetooth keyboards/mice (HID), and microphone profiles (HFP/HSP) are refused.
   On `/frame`, expanding display-session access permits **read-only audio files and library metadata only** — never
   documents, SVG, trash, or Bluetooth admin controls.

## Context: what already exists on `origin/main`

Several pieces assumed missing when #3019 and #3442 were opened in October 2026 have since shipped on `origin/main`:

| Area | What is on `origin/main` today | Where it lives |
| --- | --- | --- |
| **PF1007L hardware baseline (#3017, #3018)** | AiMOR 10.1" (`PF1007L`): Allwinner A33 quad Cortex-A7 @ 1.008 GHz (`armeabi-v7a`), 1,027,068 kB (~1 GB) RAM, Mali-400 (GLES 2.0), Android 6.0.1 (API 23, kernel 3.4.39), 16 GB eMMC, single USB-C port, on-board Wi-Fi/BT radio. Flutter Android APK requires `minSdk = 24` and crashes on API 23; Flutter web build (~15–17 MB, 590 MB RSS) is too slow on A33. Android 7.0+ is the shortlist target; PF1007L stays the low-end test unit. | Issues #3017, #3018; owner-safety guide at [`docs/guides/frame-owner-safety.md`](../guides/frame-owner-safety.md) |
| **`/frame` light display page (#3021, #3435, #3438, #4719, #4720, #4721, #4722, #4730, #4855)** | Plain HTML/CSS/ES5 JS served by Go with no framework: QR phone sign-in (view-only display session), typed password fallback (`sodium.js`), multi-person shared-screen picker, multi-album slideshow, night dim + clock, calendar agenda (`agenda.js`), reminder banner, and phone-unlock guard for switching modes or signing out. | `internal/server/frame/frame.go`, `assets/index.html`, `assets/frame.js`, `assets/frame.css`, `assets/manifest.webmanifest` |
| **`/frame` weight and ES5 gates** | Pre-sign-in assets total **63,511 bytes** (`index.html` 5,338 + `frame.js` 39,370 + `qr.js` 9,717 + `frame.css` 8,620 + `manifest.webmanifest` 466) against a **65,536-byte (64 KiB)** test ceiling — **2,025 bytes of headroom**. `agenda.js` (14,199 B) and `now-playing.js` (3,237 B) are lazy-loaded only when opened. Plain ES5 + `Promise` + `fetch` is test-enforced. | `internal/server/frame/frame_test.go:118-137` |
| **Music on `/frame` today (#4720, #4730)** | **Remote control for the phone only — no local audio playback on the frame.** `now-playing.js` polls `GET /api/v1/music/now-playing` every 5 s, replaces the photo layers (`layer-a` / `layer-b` cleared), and posts `toggle` / `next` to `POST /api/v1/music/now-playing/command`, which relays `EventMusicCommand` over SSE to the phone's `MusicPlayerController`. | `internal/server/frame/assets/now-playing.js`, `internal/server/frame/assets/frame.js:870-926`, `internal/music/now_playing.go` |
| **Music library and playlists (#2982, #4371)** | **Fully shipped** (unlike October 2026 when #3442 assumed folder-only fallback). Indexes MP3, FLAC, Ogg/Opus, M4A/AAC, WAV, and WMA; exposes `/api/v1/music/albums`, `/artists`, `/genres`, `/tracks`, `/playlists`, `/playlists/:name`, `/gain` (ReplayGain/R128 tags), `/lyrics`, and cover thumbnails. No server-side transcoding (#2378). | `internal/music/routes.go`, `docs/architecture/music-library.md` |
| **Display-session security boundary (concrete gap)** | View-only display sessions (`authutil.NewDisplaySession`) are only allowed on routes marked `serverutil.WithDisplayAccess()`. Today that covers `/albums`, `/albums/:id/items`, `/calendar/events`, `/music/now-playing`, `/music/now-playing/command`, `/auth/logout`, `/thumbnails/*`, and `/files/download`. However, **`apiutil.RefuseForDisplay` (`internal/apiutil/apiutil.go:169-187`) rejects every file that is not an image** (except the single track currently playing on the phone's cover via `NowPlayingStore.Playing` at `internal/thumbnails/routes.go:66`), and `/music/albums`, `/artists`, `/tracks`, `/playlists`, and `/gain` do **not** yet carry `WithDisplayAccess()`. | `internal/apiutil/apiutil.go:154-187`, `internal/files/handlers_transfer.go:31`, `internal/thumbnails/routes.go:66-72`, `internal/music/routes.go:430-455` |
| **Flutter music engines (#2983, #4179, #4766, #4802, #4804)** | Native builds (Linux, Android 7+, iOS) use `MediaKitMusicEngine` (`libmpv` via `media_kit`: gapless, ReplayGain, 10-band EQ, MPRIS / lock-screen controls via `audio_service`). Flutter Web uses `WebMusicEngine` (`HTMLAudioElement` + Web Audio graph). Flutter slideshow background music uses `VideoPlayerSlideshowMusic` (`video_player`). None of them touches Bluetooth directly. | `lib/services/music_engine.dart`, `lib/services/media_kit_music_engine.dart`, `lib/services/music_engine_web.dart`, `lib/services/slideshow_music_player.dart`, `lib/services/music_audio_handler.dart` |
| **NixOS headless appliance (`nix/modules/appliance.nix`)** | Runs `quark.service` as unprivileged user `quark` (`NoNewPrivileges = true`, `CAP_NET_BIND_SERVICE` only, `MemoryHigh = 80%`, `MemoryMax = 90%`). Talks to host services over system D-Bus (`godbus/dbus/v5` in `go.mod:23`) for `hostname1`, `systemd1`, `Avahi`, and `UDisks2` under narrow Polkit rules. **No PipeWire, no WirePlumber, no BlueZ**, and `enforcePatentFreeClosure = true` (`ffmpeg`, `x265` forbidden). | `nix/modules/appliance.nix:70-75`, `nix/modules/appliance.nix:254-281`, `nix/modules/appliance.nix:353-356`, `internal/system/hostname_platform_linux.go`, `internal/system/ssh_platform_linux.go` |
| **NixOS desktop kiosk (`nix/modules/desktop.nix`)** | Layers `quark-de` (Sway + `greetd` autologin as user `kiosk`, groups `video`, `audio`, `input`, `render`) and `quark-desktop` (Flutter Linux client linking `libmpv`) over `quark-appliance`, lifting `enforcePatentFreeClosure` to `false` and keeping `ota.enable = false`. **Already enables `services.pipewire` (`enable`, `alsa.enable`, `pulse.enable`), WirePlumber (PipeWire's default), and `security.rtkit.enable = true`. Does NOT enable `hardware.bluetooth`, BlueZ, WirePlumber Bluetooth policies, or Bluetooth D-Bus permissions.** | `nix/modules/desktop.nix:68-106`, `nix/boards/rpi4b-desktop.nix`, `nix/boards/odroidn2-desktop.nix`, `nix/checks/desktop-eval.nix:94-99` |

## Decision 1: audio path options

Four paths exist on paper. Two are right for Quark's two real display targets; two should be ruled out explicitly.

| Path | Target hardware | Audio chain | Pairing method (no keyboard) | `nix/` changes | Enforces "never built-in speaker"? |
| --- | --- | --- | --- | --- | --- |
| **Path 1: `/frame` `<audio>` → Android OS A2DP** **(recommended for Android frames)** | PF1007L (Android 6.0.1 / Firefox 143), WebView 106 kiosks, older Android tablets | Lazy-loaded ES5 `player.js` (`<audio>`) → browser decoder → Android AudioFlinger → Bluetooth A2DP | One-time touch tap in Android Bluetooth settings (per #3442 owner decision) | **None** | On disconnect: Android `ACTION_AUDIO_BECOMING_NOISY` pauses `<audio>` (verify in Ticket 1). Before Play: muted built-in media volume (setup guide) or optional kiosk `AudioManager` bridge |
| **Path 2: NixOS kiosk `quark-desktop` → PipeWire / WirePlumber → BlueZ A2DP** **(recommended for NixOS kiosks)** | `rpi4b-desktop` (onboard BCM43455 BT 5.0), `odroidn2-desktop` (with USB BT adapter) | `MediaKitMusicEngine` (`libmpv`) → `pipewire-pulse` / WirePlumber → BlueZ `bluetoothd` A2DP | **Phone app** → Quark admin API → `godbus/dbus/v5` → BlueZ `org.bluez` | Small declarative additions in **`nix/modules/desktop.nix` only** (`appliance.nix` untouched) | **Strict:** WirePlumber A2DP-only / no-fallback rule + pause on `bluez_output` removal + refusal to start Play when no A2DP sink is connected |
| **Path 3: Installed Quark Android app → Android OS A2DP** **(natural fit for Android 7+ tablets)** | Android 7.0+ (API 24+) frames and tablets from #3017 shortlist | Existing `MediaKitMusicEngine` (`libmpv`) → Android AAudio/OpenSL → Bluetooth A2DP | One-time touch tap via `ACTION_BLUETOOTH_SETTINGS` Intent (or Android settings) | **None** | **Strict:** `audio_session` `becomingNoisyEventStream` pauses on dropout; `AudioManager.getDevices()` verifies `TYPE_BLUETOOTH_A2DP` before Play |
| **Path 4 (rejected): Headless Quark server audio / reverse A2DP sink / Web Bluetooth** | Any | Server-side decoder on `appliance.nix`, or frame as phone speaker, or browser Web Bluetooth | N/A | Violates `#2378` (`appliance.nix`) or impossible in browsers | N/A |

### Why Path 1 and Path 2 are complementary rather than competing

- **Path 1 delivers #3442 on the real PF1007L frame immediately** with zero OS changes, zero Bluetooth code in the
  backend, and full reuse of the `#2982` music library and `#4371` playlists.
- **Path 2 answers the NixOS appliance/kiosk half** cleanly: a Raspberry Pi 4 or ODROID-N2+ running
  `nix/modules/desktop.nix` has no Android Settings screen and no keyboard attached, so pairing from the phone app
  through Quark's existing D-Bus pattern is the only way a non-technical household member can connect a speaker.
- **Path 3 needs almost no new architecture:** once an owner uses an Android 7.0+ tablet running
  `org.autobutler.quark`, `MediaKitMusicEngine` already plays every format without gaps and with ReplayGain; the only
  display-specific addition is checking `TYPE_BLUETOOTH_A2DP` before playing in frame/slideshow mode and optionally
  linking to Android's Bluetooth settings.

### Why Path 4 options are rejected

1. **Audio playback directly from the headless `quark.service` appliance (`nix/modules/appliance.nix`):** Rejected.
   The headless Quark server sits beside the router or in a closet — often out of Bluetooth's ~10 m range from the
   living room — and adding audio decoders or PipeWire/BlueZ to `appliance.nix` breaks the `#2378` patent-free
   closure rule and bloats every headless OTA update for a feature that belongs on the display.
2. **Reverse case — frame acting as a Bluetooth speaker (A2DP Sink) for a phone:** Explicitly ruled out of scope by
   the owner on #3442 (2026-10-17). Cheap photo frames have tiny ~1 W built-in speakers that sound worse than a
   phone's own speaker, and stock Android 6 disables the A2DP Sink role.
3. **Web Bluetooth API from `/frame` JavaScript:** Impossible for speakers. Web Bluetooth covers Bluetooth Low
   Energy (BLE GATT) peripherals only — it cannot pair or stream Classic Bluetooth A2DP audio, and Firefox does not
   implement it at all.
4. **Running the full Flutter web client on the PF1007L:** Already measured and rejected in #3018 (~15–17 MB
   download, 590 MB RSS on a 1 GB RAM Allwinner A33, load average ~3.0).

## Decision 2: NixOS image boundary (`nix/` vs backend D-Bus)

Per `AGENTS.md` (*"OS image changes are a last resort"*), anything that can run as the unprivileged `quark` user at
runtime belongs in Go; only what requires root, kernel modules, system daemons, or system policy files goes in
`nix/` — and **only** in `nix/modules/desktop.nix`, never in `nix/modules/appliance.nix`.

### Exact split of responsibilities

| Capability | Already in `nix/modules/desktop.nix`? | Where it must live | Why it cannot move to the other side |
| --- | --- | --- | --- |
| PipeWire audio server (`alsa`, `pulse`), WirePlumber session manager, `rtkit` | **Yes** (`desktop.nix:101-106`) | `nix/modules/desktop.nix` (already present) | System audio daemon + realtime scheduling require NixOS module wiring |
| Board Wi-Fi/BT firmware (`BCM43455` on RPi 4, USB dongles) | **Yes** (`rpi4b.nix:25`, `odroid-common.nix:35`: `hardware.enableRedistributableFirmware = true`) | Board profiles (already present) | Kernel firmware blobs live in `/lib/firmware` |
| BlueZ daemon (`bluetoothd`) + kernel HCI/BT modules (`btusb`, `btbcm`, `hci_uart`) | **No** | **`nix/modules/desktop.nix`** (`hardware.bluetooth.enable = true; powerOnBoot = true;`) | Requires root, kernel modules, and a systemd system unit (`bluetooth.service`); `quark.service` runs with `NoNewPrivileges = true` |
| BlueZ daemon hardening (`Discoverable = false`, `Pairable = false`, `JustWorksRepairing = "never"`, `Policy.ReconnectIntervals`) | **No** | **`nix/modules/desktop.nix`** (`hardware.bluetooth.settings`) | Read from root-owned `/etc/bluetooth/main.conf` at `bluetoothd` startup |
| WirePlumber A2DP-only / SBC-XQ / no-fallback policy | **No** | **`nix/modules/desktop.nix`** (`services.pipewire.wireplumber.extraConfig."51-quark-bluetooth"`) | WirePlumber loads static Lua/SPA-JSON policy files from `/etc/wireplumber/wireplumber.conf.d/` |
| System D-Bus policy granting user `quark` access to `org.bluez` | **No** | **`nix/modules/desktop.nix`** (`services.dbus.packages` or `environment.etc."dbus-1/system.d/quark-bluetooth.conf"`) | Default BlueZ D-Bus policy allows only `root` (and `lp`); unprivileged `quark` cannot call `org.bluez.Adapter1` / `Device1` / `AgentManager1` without an explicit system bus policy |
| Adapter detection, 30 s A2DP-filtered discovery scan, 60 s pairing window, `org.bluez.Agent1`, pair/trust/connect/disconnect/forget, battery read, SSE status events | N/A | **Go backend** (`internal/system/bluetooth_platform_linux.go` + `_other.go` using `github.com/godbus/dbus/v5`) | Runtime workflow, auth gating, timeouts, auditability, and unit-testability belong in Go; versioned with the server and zero root privileges needed |
| Playback, volume, pause-on-disconnect, and "no speaker connected" guard | N/A | **`quark-desktop` (Flutter Linux client)** + WirePlumber rules | `PipeWire`/`WirePlumber` runs as a **user** service under `kiosk` (`desktop.nix:27`), whereas `quark.service` runs as user `quark`. Keeping audio playback and sink monitoring in `quark-desktop` + WirePlumber avoids crossing user-session socket boundaries |

### Why `nix/modules/appliance.nix` stays untouched

- Headless Quark boxes (`rpi4b`, `odroidn2`) do not drive a screen or a living-room speaker.
- Keeping `hardware.bluetooth` and `services.pipewire` strictly in `nix/modules/desktop.nix` means **0 bytes of
  closure or OTA growth** on headless appliances and preserves `enforcePatentFreeClosure = true`
  (`nix/modules/appliance.nix:353-356`) with zero exceptions.
- On `nix/modules/desktop.nix`, keeping WirePlumber's Bluetooth codecs to **SBC + SBC-XQ** (and Opus where a
  speaker advertises it) avoids pulling proprietary aptX or LDAC encoders even though `desktop.nix:71` already sets
  `enforcePatentFreeClosure = false` for `libmpv`.

### Board hardware and container degradation

- **Raspberry Pi 4 (`rpi4b-desktop`):** Has onboard BCM43455 Bluetooth 5.0 + dual-band Wi-Fi; works out of the box
  once BlueZ is enabled.
- **ODROID-N2 / N2+ (`odroidn2-desktop`):** Has **no onboard Bluetooth radio**. Works automatically if the owner
  plugs in a standard Linux-supported USB Bluetooth adapter (`btusb`); without one, `org.bluez` reports zero
  adapters and the backend returns `available: false` cleanly.
- **Containers (`docs/container.md`) and non-Linux hosts (`darwin/arm64`):** `bluetooth_platform_other.go` compiles
  with `CGO_ENABLED=0` and returns `available: false` (`ReasonNotService` / `ReasonNoAdapter`), matching
  `internal/system/hostname_platform_other.go` and `ssh_platform_other.go`. Cross-compilation for `linux/arm64` and
  `darwin/arm64` is unaffected.

## Decision 3: audio formats, direct play, and the music engine on the frame

### Direct-play format matrix (no server transcoding, per #2378)

Quark never decodes or transcodes audio on the server. Each display plays what its local engine decodes natively:

| Format | Indexed by `#2982`? | Path 1: `/frame` in Firefox 143 (Android 6 PF1007L) | Path 1b: `/frame` in WebView 106 (Android 6) | Path 2 & 3: `MediaKitMusicEngine` (`libmpv` on NixOS kiosk & Android 7+) |
| --- | --- | --- | --- | --- |
| **MP3 (`.mp3`)** | Yes | Expected yes (verify in Ticket 1) | Expected yes | Yes |
| **AAC / M4A (`.m4a`, `.aac`)** | Yes | Expected yes via Android MediaCodec (verify in Ticket 1) | Expected yes | Yes |
| **Ogg Vorbis (`.ogg`)** | Yes | Expected yes (software decoder in Gecko) | Expected yes | Yes |
| **Opus (`.opus`, `.ogg`)** | Yes | Expected yes (software decoder in Gecko) | Expected yes | Yes |
| **FLAC (`.flac`)** | Yes | Expected yes (verify CPU & 2.4 GHz Wi-Fi headroom on A33 in Ticket 1) | Expected yes | Yes |
| **WAV (`.wav`)** | Yes | Expected yes (uncompressed PCM; note ~1.4 Mbps Wi-Fi bandwidth) | Expected yes | Yes |
| **WMA (`.wma`)** | Yes | **No** (not decoded by Firefox/Chromium) | **No** | Yes (`libmpv`) |

On `/frame`, `player.js` calls `audio.canPlayType(mime)` as a fast hint and listens for the `<audio>` `error`
event: any track the browser cannot decode (such as `.wma`) is **skipped quietly to the next track** with a
consecutive-failure guard (matching `VideoPlayerSlideshowMusic._skipAfterFailure` in
`lib/services/slideshow_music_player.dart:78` and `/frame`'s photo `state.failures >= state.items.length` guard in
`frame.js:763`) so an unplayable album never loops forever or pops up an error wall.

### Music engine design for `/frame` (respecting the 64 KiB budget)

Today `/frame`'s pre-sign-in assets weigh **63,511 bytes** against `TestPageWeightStaysSmall`'s **65,536-byte**
ceiling (`internal/server/frame/frame_test.go:118`), leaving **2,025 bytes** of headroom.

To stay cleanly inside that ceiling while keeping plain ES5 (`TestScriptSticksToPlainES5`, `frame_test.go:130`):

- **Lazy-load `internal/server/frame/assets/player.js`** (the exact pattern already used by `agenda.js` and
  `now-playing.js`): a screen that only shows photos downloads zero music-player bytes.
- **Keep pre-sign-in additions minimal (~500–800 B):** one **Play music** button in `#menu`, one empty container
  `<div id="player-strip" hidden>` in `#show`, and one tiny CSS block in `frame.css` — keeping pre-sign-in weight
  around ~64.2 KiB (under 65,536 B without raising the budget).
- **Single persistent `<audio>` element:** created lazily inside `player.js` with `preload="auto"`. Switching
  between the photo slideshow and the music browser keeps that `<audio>` element alive so music does not cut out
  while browsing albums or while photos cross-fade.
- **No Web Audio graph on `/frame`:** unlike `WebMusicEngine` (`lib/services/music_engine_web.dart:28`), `/frame`
  does not include a 10-band equalizer (explicitly out of scope in #3442). Avoiding `AudioContext` avoids extra CPU
  work on the 1 GHz Allwinner A33 and avoids CORS silence traps.
- **Optional ReplayGain leveling:** when a track opens, `player.js` can fetch `GET /api/v1/music/gain` (already
  computed from tags on the server with zero decoding) and apply negative track gain as a linear scale factor on
  `audio.volume` (clamped to `[0, 1]`, never boosting above `1.0` to avoid clipping).
- **Clean coexistence with `#4720` phone-remote Now Playing:**
  - Today `#4720` (`now-playing.js`) shows what the person is playing **on their phone**.
  - When the frame is playing music **locally** via `player.js`, the frame does **not** overwrite the phone's
    `PUT /api/v1/music/now-playing` status (and does not need write access on `/music/now-playing`).
  - **Now playing** always shows and controls the phone, even while the frame plays music itself. The frame's own
    player has the strip and the panel it opens (changed in #5675, so one view never means two players).

### Music engine on NixOS kiosks (`quark-desktop`)

On `rpi4b-desktop` and `odroidn2-desktop`, `quark-desktop` already ships `MediaKitMusicEngine` (`libmpv` via
`media_kit`) with gapless playback, ReplayGain, and MPRIS (`audio_service_mpris`). No second engine is needed:
Ticket 6 only wires Bluetooth-sink presence checks and pause-on-disconnect into `MusicPlayerController` (and
optionally updates `SlideshowController` to share `MediaKitMusicEngine` or honor the same A2DP-disconnect pause).

## Decision 4: pairing flow on a device with no keyboard (from the phone app, in plain words)

Because Quark serves two kinds of display hardware, pairing works in the simplest way each platform allows — never
requiring a keyboard on the display.

### A. NixOS display kiosk (`rpi4b-desktop` / `odroidn2-desktop`) — paired from the phone app

A NixOS kiosk runs Sway + `quark-desktop` full-screen with no desktop settings applet and no keyboard. Pairing runs
entirely from an admin's signed-in phone in plain language:

1. **Put the speaker in pairing mode:** *"Turn on your speaker and hold its Bluetooth button until its light
   flashes."*
2. **Open the Quark app on your phone:** go to **Settings → System → Display speaker** (visible only to admins, and
   only when the Quark has a Bluetooth adapter).
3. **Tap *Find speakers*:** The phone asks Quark (`POST /api/v1/system/bluetooth/scan`) to scan for **30 seconds**,
   filtering strictly to Bluetooth audio speakers (`UUID 0000110b-0000-1000-8000-00805f9b34fb`, A2DP Sink).
   Neighbors' phones, watches, and BLE tags never clutter the list.
4. **Tap the speaker's name** (for example, *Kitchen Speaker* or *JBL Flip 6*). The app never shows raw MAC
   addresses unless two nearby speakers share the exact same name, in which case it shows only the last four
   characters to tell them apart.
5. **Confirm the match:**
   - **If the speaker or receiver has a screen/passkey** (Numeric Comparison): both the speaker and the phone show a
     6-digit number; the person taps **The numbers match**.
   - **For normal speakers without a screen** (SSP "Just Works"): the phone opens a **60-second outbound-only pairing
     window** for that one device, pairs and connects A2DP, and immediately plays a **short 1-second chime** on the
     speaker. The phone shows *"Did you hear the chime from Kitchen Speaker?"* with **Yes, keep this speaker** and
     **No — forget it**. If a neighbor's speaker paired by mistake, one tap forgets it before any household music
     ever plays there.
6. **Done:** The phone shows **Connected · Kitchen Speaker** (plus battery percentage if the speaker reports
   `org.bluez.Battery1`). From then on, turning the speaker on reconnects it automatically with no phone needed.
   Switching to a different speaker or tapping **Forget speaker** lives on the same screen.

### B. Repurposed Android photo frame (PF1007L / Android 6+) — one-time touch pairing

Per the owner's 2026-10-17 decision on #3442, `/frame` has **no pairing screen**: a web page cannot pair Classic
Bluetooth A2DP speakers on Android.

1. **No keyboard is needed:** Android's **Settings → Bluetooth** is touch-only. Put the speaker in pairing mode,
   open **Settings → Bluetooth** on the frame, and tap the speaker's name once (speakers without a screen pair in one
   tap with no PIN).
2. **Reaching Android settings when a kiosk app is running:** Done once during initial setup before locking kiosk
   mode. If the owner ever needs to pair a new speaker later, they exit the kiosk app using the gesture or code they
   set (matching `/frame`'s existing **How to leave** help screen, `index.html:77-83`, `#4722`), pair in Android
   settings, and return to the kiosk.
3. **What `/frame` shows:** When no music is playing, the music picker shows a calm one-line hint:
   *"Pair a speaker in the frame's Bluetooth settings."*
4. **Bonus on Android 7.0+ tablets running the installed Quark app (`org.autobutler.quark`):** Once unlocked, the
   app can open Android's Bluetooth picker directly via `android.settings.BLUETOOTH_SETTINGS` so the owner does not
   have to hunt through Android settings menus, and can verify A2DP connection state natively.

## Decision 5: reconnect behavior and "never the frame's built-in speaker"

The owner's rule from #3442 is unambiguous: **when the Bluetooth speaker drops out, pause immediately — never play
through the frame's built-in speaker.**

| Situation | Path 1: Android 6 `/frame` (Firefox 143) | Path 2: NixOS desktop kiosk (`PipeWire` / `BlueZ`) | Path 3: Android 7+ Quark app |
| --- | --- | --- | --- |
| **Speaker turns off or walks out of range mid-song** | Android broadcasts `ACTION_AUDIO_BECOMING_NOISY`. Firefox pauses `<audio>` automatically (**must be confirmed on PF1007L in Ticket 1**). `player.js` observes the `pause` event and updates the strip to **Paused**. | BlueZ disconnects `Device1`; WirePlumber removes the `bluez_output.*` sink, **does not** reroute active streams to HDMI/3.5 mm (no-fallback policy parks streams on a silent null sink), and `quark-desktop` pauses `MediaKitMusicEngine` immediately via sink-removal / MPRIS event. | `audio_session`'s `becomingNoisyEventStream` fires immediately; `MusicPlayerController` calls `pause()`. |
| **Speaker comes back in range or powers back on** | Android reconnects the paired A2DP speaker automatically. **Playback stays paused** until someone taps **Play** (no surprise audio). | BlueZ `Policy.ReconnectIntervals` (`1,2,4,8,16,32,64` s) or speaker-initiated reconnect brings A2DP back; WirePlumber sets `bluez_output.*` as the active sink. **Playback stays paused** until someone taps **Play**. | Android reconnects A2DP. **Playback stays paused** until someone taps **Play**. |
| **Person taps Play with NO Bluetooth speaker connected** | **Web limitation:** Firefox on Android cannot reliably report whether an A2DP sink is connected before audio starts. **Mitigation 1 (default):** Setup guide sets the frame's built-in media volume to `0` (Android stores built-in speaker volume separately from Bluetooth A2DP volume — **verify on PF1007L in Ticket 1**). **Mitigation 2 (optional kiosk app):** A thin Android kiosk wrapper exposes `window.QuarkKiosk.bluetoothAudioConnected()` via `AudioManager.isBluetoothA2dpOn()` so `player.js` refuses to play and shows *"Connect your Bluetooth speaker first."* | Backend / `quark-desktop` checks whether a paired A2DP sink is currently connected. If none is connected, **Play does not start** and the screen shows *"Kitchen Speaker is off. Turn it on to play music."* | `AudioManager.getDevices(GET_DEVICES_OUTPUTS)` checks for `TYPE_BLUETOOTH_A2DP`. If absent, **Play does not start** and shows *"Connect a Bluetooth speaker first."* |
| **Frame or kiosk reboots / power outage** | Android keeps bonded Bluetooth devices in `/data/misc/bluedroid` and reconnects when the speaker is on. `/frame` reloads to the saved slideshow; music does not auto-play at boot. | BlueZ keeps bonded keys in `/var/lib/bluetooth` (persistent across reboots and OTA updates) with `AutoEnable = true`. Music does not auto-play at boot. | Same as Path 1. |
| **Wi-Fi or Quark server drops mid-song** | `<audio>` finishes its local buffer, then pauses/stalls quietly and retries with `RETRY_MS` (30 s) backoff. No error wall; slideshow keeps showing already-loaded photos. | `libmpv` drains its cache, then pauses cleanly with a quiet *"Can't reach Quark"* status pill and retries when the server returns. | Same as Path 2. |

## Decision 6: volume, latency, and radio coexistence

### Volume

Bluetooth speakers often confuse users with **two separate volume knobs** (the host's software volume and the
speaker's own buttons), or shock a room by jumping to 100% on reconnect.

- **NixOS kiosk (Path 2):** PipeWire/WirePlumber supports **AVRCP Absolute Volume** (syncing the host slider with
  the speaker's hardware buttons when the speaker supports AVRCP 1.4+). WirePlumber persists per-device volume in
  `~kiosk/.local/state/wireplumber/`, and Quark seeds a safe initial volume (**40%**) on first pair so a new
  speaker never blasts at 100%. The frame's `−` and `+` buttons step volume in clear **5% increments** (large
  >= 56 px touch buttons, never a tiny drag slider).
- **Android `/frame` (Path 1):** A web page cannot set Android's hardware Bluetooth stream volume directly;
  `player.js` adjusts `<audio>.volume` (0–100% in 10% steps via large `−` / `+` buttons, saved in `localStorage`
  at a default of 70%). The owner sets the speaker's comfortable room ceiling once using the speaker's physical
  buttons or Android's Bluetooth volume, and uses the frame's `−` / `+` buttons for day-to-day adjustment.
- **Volume leveling across tracks:** `MediaKitMusicEngine` already applies ReplayGain on NixOS kiosks and Android
  7+ (`#4765`). On `/frame`, reading `GET /api/v1/music/gain` lets `player.js` apply negative ReplayGain attenuation
  with a few lines of ES5 so a quiet acoustic album and a loud pop track play at a steady room level.

### Latency

- **Expected A2DP latency:** Standard SBC runs ~150–250 ms; WirePlumber's **SBC-XQ** (`bluez5.enable-sbc-xq = true`,
  patent-free high-bitrate SBC up to ~551 kbps) runs ~150–220 ms with noticeably cleaner highs on classical and
  acoustic tracks; AAC on Android runs ~180–280 ms.
- **Impact on the slideshow:** **None.** A photo slideshow has no lip-sync requirement; a quarter-second audio
  pipeline delay is completely unnoticeable while photos fade every 15 seconds.
- **Impact on touch controls:** When a person taps **Pause**, **Next**, or **Volume −**, the speaker continues
  playing the buffered ~200 ms before going silent. Both `/frame` and `quark-desktop` must flip the button label
  (**Pause → Play**) and track title **immediately on tap** (optimistic UI) so the screen feels crisp rather than
  sluggish.

### 2.4 GHz Wi-Fi and Bluetooth coexistence

Cheap photo frames (Allwinner A33 combo chip on the PF1007L) and Raspberry Pi 4 (BCM43455) share a single 2.4 GHz
RF front-end between Wi-Fi and Bluetooth. Streaming high-bitrate FLAC or WAV (~1–1.4 Mbps) while simultaneously
fetching large photos over 2.4 GHz Wi-Fi can cause periodic A2DP crackles or drops.

Mitigations built into the design:

1. **Keep photo fetches small and paced:** `/frame` already fetches `size=preview` (a few hundred KB, never
   multi-megabyte originals) and preloads only **one** next photo after `FADE_MS` (`frame.js:785`). Do not preload
   multiple photos in parallel while music is playing.
2. **Prefer 5 GHz Wi-Fi or Ethernet where available:** Document in the setup notes that `rpi4b-desktop` and
   dual-band tablets should use 5 GHz Wi-Fi (or Ethernet on RPi 4), which eliminates 2.4 GHz RF contention with
   Bluetooth entirely.
3. **Measure on the real 2.4 GHz PF1007L in Ticket 1:** Confirm whether MP3/M4A/Opus and FLAC play cleanly for
   30 minutes alongside a 15-second photo slideshow on 2.4 GHz Wi-Fi without audible stutters.

## Decision 7: what the person sees

Everything on `/frame` follows the existing `frame.css` visual language (`QuarkTokens` dark palette, >= 22 px body
type, >= 56–72 px touch targets, reduced-motion support).

### On the display frame (`/frame`)

1. **Picking music:** Tap the photo to open the bottom menu → tap **Play music**. A large-button picker opens with
   three simple tabs: **Albums**, **Playlists**, and **Artists** (all backed by `#2982` and `#4371`), plus an
   **Order / Shuffle** toggle. Tapping an album or playlist starts playing immediately and returns to the photo
   slideshow.
   - If nothing is playing yet, a quiet one-line hint appears at the top of the picker:
     - On Android `/frame`: *"Pair a speaker in the frame's Bluetooth settings."*
     - On NixOS kiosk: *"Speaker: Kitchen Speaker (Connected)"* or *"Speaker: Kitchen Speaker (Off)"*.
2. **While music plays alongside the slideshow:**
   - The photos keep cycling smoothly behind a **compact, translucent now-playing strip** along the bottom edge:
     small album cover, track title & artist, and three large touch buttons (**Previous**, **Play/Pause**, **Next**).
   - **Layout coordination with existing overlays:** When a due calendar reminder banner (`#reminders`, `#4855`) is
     visible at the bottom, the now-playing strip moves neatly above the reminder (or docks to the top opposite the
     clock, just as `#show.remind:not(.night) #clock` already moves to the top in `frame.css:113`).
   - Tapping the track title or cover art expands the **full-screen music panel** (reusing `#music`'s large layout
     with **Previous**, **Play/Pause**, **Next**, **Volume − / +**, **Shuffle**, **Pick music**, and **Stop music**
     plus a **Back to photos** button).
3. **Night mode (`22:00–07:00`):** When night hours arrive while music is playing, the photos fade to dark and the
   dim clock appears as today, while **music keeps playing quietly** until the album finishes or the person pauses
   it (track changes never brighten the screen). Starting playback during night hours keeps the screen dimmed after
   the usual 5-minute wake window (`WAKE_MS`).
4. **Shared screens (`#3438`):** Each person only browses the music tracks and playlists their own account can read.
   Switching **Someone else** stops the previous person's music immediately and clears the local queue.

### On the phone app (for NixOS kiosks)

- **Settings → System → Display speaker** (admin only; completely hidden when `GET /api/v1/system/bluetooth`
  reports `available: false`):
  - **Paired speaker card:** friendly name (*Kitchen Speaker*), plain-language badge (**Connected** or **Off**),
    battery level if reported (*80% battery*), **Test sound** button (plays the 1-second chime), and **Forget**
    button.
  - **Find speakers button:** opens the 30-second A2DP-filtered scan list with a `QuarkLoader`, plain speaker names,
    and one-tap pairing + chime verification.
  - **Error copy:** every failure maps through `Errors` in `lib/utils/error_text.dart` (never raw D-Bus or BlueZ
    strings like `org.bluez.Error.Failed`).

## Decision 8: how it fails

| Failure mode | What happens | What the person sees | Recovery |
| --- | --- | --- | --- |
| **Bluetooth speaker turns off or walks out of range** | OS disconnects A2DP; playback pauses immediately and never falls back to the built-in speaker. | Strip shows **Paused** (and on NixOS/Android 7+: *"Kitchen Speaker disconnected"*). | Turn speaker back on / walk back in range; speaker reconnects; tap **Play** to resume. |
| **Play tapped with no speaker connected** | NixOS & Android 7+: blocked before starting. Android 6 `/frame`: built-in speaker media volume kept at `0` (setup guide) or blocked by optional kiosk bridge. | NixOS & Android 7+: *"Turn on Kitchen Speaker or pair a speaker first."* Android 6 `/frame`: one-line hint in picker. | Power on speaker or pair one, then tap **Play**. |
| **Track format unsupported (e.g., `.wma` on Firefox Android) or corrupt file** | `<audio>` fires `error`; `player.js` skips to the next track silently. If every track in the album fails, stops instead of spinning. | Next playable track starts without an error page. If none play: quiet status line *"None of these tracks can play on this screen."* | Pick another album or re-encode/replace the unsupported files. |
| **Quark server unreachable / Wi-Fi drops mid-song** | Audio drains its buffer, pauses quietly, and retries every 30 s (`RETRY_MS`). Slideshow keeps showing already-loaded photos. | Quiet status line *"Can't reach Quark. Trying again soon."* (no blocking modal). | Resumes cleanly once Wi-Fi / Quark returns. |
| **2.4 GHz Wi-Fi + Bluetooth stutter** | Brief audio dropout if heavy network traffic contends with A2DP on a single-antenna chip. | Momentary audio hiccup. | Keep photo fetches to single `preview` renditions; use 5 GHz Wi-Fi or Ethernet on dual-band hardware. |
| **Display session expires (`401`) or admin disables the account** | Audio stops immediately; `signedOut()` clears the person's session and queue. | Returns to the QR sign-in screen (or shared-screen picker if another person remains signed in). | Scan QR code with a signed-in phone. |
| **Neighbor's speaker paired by mistake (NixOS phone flow)** | Short 1-second chime plays on the newly paired speaker; person does not hear it in the room. | Phone asks *"Did you hear the chime from \<name\>?"* with **No — forget it**. | One tap runs `RemoveDevice`, deletes link keys, and closes the pairing window. |
| **NixOS board has no Bluetooth hardware (ODROID-N2+ without USB dongle) or Quark runs in Docker** | `bluetooth_platform_*.go` reports `available: false` (no crash, no noisy logs). | **Display speaker** section stays hidden in Settings. | Plug in a supported USB Bluetooth dongle and reload Settings. |
| **`bluetoothd` or PipeWire restarts unexpectedly** | Systemd restarts the service; backend reconnects to system D-Bus on the next call; playback stays paused. | Status shows **Speaker off** until reconnected. | Reconnects automatically or via one tap on **Reconnect**. |
| **Display session attempts to access documents, vault, or Bluetooth admin API** | Rejected with `403 Forbidden` by `RefuseForDisplay` and `middleware.RequireAdmin`. | Nothing sensitive is ever exposed to the screen. | Expected security boundary. |

## Decision 9: security of pairing and display-session access

### 1. Bluetooth pairing threat model (NixOS kiosk)

A photo frame sits in a living room or kitchen — often within 10 meters of an apartment hallway, driveway, or
neighbor's wall. Bluetooth pairing must assume untrusted radio neighbors exist:

- **Silent at rest:** `Discoverable = false` and `Pairable = false` in `/etc/bluetooth/main.conf` whenever the
  kiosk is not actively pairing. No `org.bluez.Agent1` is registered at rest, so any unsolicited inbound pairing
  request from a neighbor's phone or laptop is rejected outright.
- **Short, admin-only outbound window:** Only an authenticated **admin** session on the phone app can start a
  discovery scan (`POST /api/v1/system/bluetooth/scan`, auto-stopped after 30 s) or initiate pairing
  (`POST /api/v1/system/bluetooth/pair`, auto-closed after 60 s). View-only display sessions (`WithDisplayAccess`)
  and ordinary non-admin accounts are denied (`403`). Endpoints are rate-limited to prevent radio-scan abuse.
- **Outbound target pinning:** While the temporary `org.bluez.Agent1` is registered during the 60-second pairing
  window, it **only** accepts callbacks for the exact Bluetooth device address (`BD_ADDR`) the admin just selected
  and immediately rejects any other device attempting to race the pairing window.
- **Prevent silent key-overwrite hijacking:** Set `JustWorksRepairing = "never"` in `hardware.bluetooth.settings`.
  If a rogue device spoofs a paired speaker's MAC address and tries to re-pair via Just Works, BlueZ refuses it
  instead of silently overwriting the stored link key. Re-pairing a legitimately reset speaker simply takes one
  tap on **Forget speaker** in the phone app first.
- **Confirming Just Works speakers without a screen:** Classic Bluetooth speakers have no screen or keypad, so SSP falls
  back to "Just Works" (encrypted link, but no out-of-band MITM verification). Quark mitigates accidental or
  opportunistic neighbor pairing by (a) filtering scans to A2DP Sink UUID `0x110B`, (b) keeping the pairing window
  to 60 s, (c) playing an immediate 1-second chime and asking the person to confirm they heard it in the room, and
  (d) deleting the device and link key if they tap **No — forget it** or cancel.
- **Strict profile allowlist — block HID keyboards and microphones:**
  - Connect **only** A2DP Sink (`0000110b-0000-1000-8000-00805f9b34fb`, plus AVRCP media control and optional BLE
    Battery `0x180F`).
  - Explicitly block **HID (`0x1124`)** and **HOGP (`0x1812`)** in BlueZ/WirePlumber/agent authorization so a
    malicious Bluetooth device pretending to be a speaker can **never** inject keystrokes into the Sway kiosk
    session.
  - Explicitly disable **HFP/HSP (`0x111E`/`0x1108`)** in WirePlumber (`bluez5.roles = [ "a2dp_sink" ]`,
    `bluetooth.autoswitch-to-headset-profile = false`) so a device can neither downgrade audio quality to 8 kHz mono
    nor act as an unexpected microphone input.
- **Scoped D-Bus boundary:** The system D-Bus policy grants user `quark` only the `org.bluez` interfaces needed
  for adapter/device/agent management — never root, never `org.freedesktop.systemd1` unit changes beyond the
  existing `sshd` rule, and never arbitrary D-Bus services.

### 2. Expanding display-session access safely (`internal/apiutil/apiutil.go`)

Today a view-only display session (`authutil.NewDisplaySession`, `#3435`) can read only photos, album lists,
calendar events, and phone now-playing metadata (`apiutil.RefuseForDisplay` at `internal/apiutil/apiutil.go:169`).
Letting `/frame` play music from the signed-in person's Quark library requires a narrow, audited expansion:

- **Read-only music routes with `serverutil.WithDisplayAccess()`:**
  - `GET /api/v1/music/albums`
  - `GET /api/v1/music/artists`
  - `GET /api/v1/music/tracks`
  - `GET /api/v1/music/playlists` and `GET /api/v1/music/playlists/:name`
  - `GET /api/v1/music/gain`
  - Every one of these routes already filters strictly by `apiutil.LoadAccess` to files the signed-in account can
    read; mutating routes (`POST`/`PUT`/`DELETE /music/playlists`, `PATCH /music/tags`, `POST /music/rescan`,
    `PUT /music/now-playing`) stay **forbidden** to display sessions.
- **File downloads and cover art for display sessions:**
  - Extend `apiutil.RefuseForDisplay` (`internal/apiutil/apiutil.go:169`) so a display session may read **non-trash
    audio files** (`storageutil.AudioMIMETypeFromExtension(ext) != "application/octet-stream"`) in addition to
    non-SVG, non-trash photos. Documents, PDFs, archives, `.svg`, `.trash`, and vault secrets remain strictly `403`.
  - Extend `internal/thumbnails/routes.go:66` so a display session can fetch album/track cover art for any audio
    file the account can read (matching the music browser's thumbnails).
- **Least privilege and shared screens:**
  - An admin can still cut off a stolen or unwanted display immediately via `PUT /admin/disable/:username` or by
    revoking its session (`#3021`).
  - On shared screens (`#3438`), switching users stops playback and wipes the in-memory track list so one family
    member's private music folders cannot keep playing after another person switches the screen.
  - Because audio stays direct-play over LAN (or private network), no audio or metadata ever leaves the household.

## Follow-up build tickets

Ordered by dependency. **Tickets 1–3** ship full Bluetooth music playback on repurposed Android frames (`/frame`)
with **zero `nix/` changes**; **Tickets 4–6** add phone-app Bluetooth speaker pairing and no-fallback playback for
NixOS desktop kiosks (`rpi4b-desktop` / `odroidn2-desktop`).

1. **`frame: verify Bluetooth A2DP playback, disconnect pause, and codecs on the PF1007L frame`** — **Size: S.**
   Run a hands-on hardware check on the physical PF1007L (Android 6.0.1, Firefox 143) with a real Bluetooth speaker
   and record results back into `docs/design/frame-bluetooth-audio.md`: (a) direct-play codec matrix (MP3, M4A/AAC,
   Ogg Vorbis, Opus, FLAC, WAV, WMA), (b) whether Firefox 143 pauses `<audio>` immediately on Android's
   `ACTION_AUDIO_BECOMING_NOISY` when the speaker turns off or walks out of range without falling back to the
   built-in speaker, (c) whether Android 6 keeps built-in speaker media volume at `0` independently of Bluetooth
   A2DP volume when Play is tapped with no speaker connected, (d) AVRCP volume and latency behavior, and (e) 30
   minutes of simultaneous 15 s slideshow + audio playback over 2.4 GHz Wi-Fi.
   **Difficulty: standard (structured hardware verification checklist on the physical test frame with clear pass/fail criteria).**

2. **`backend: allow read-only music library browsing and audio streaming for display sessions`** — **Size: S.**
   Add `serverutil.WithDisplayAccess()` to `GET /music/albums`, `/music/artists`, `/music/tracks`, `/music/playlists`,
   `/music/playlists/:name`, and `/music/gain` in `internal/music/routes.go`; extend `apiutil.RefuseForDisplay`
   (`internal/apiutil/apiutil.go:169`) and cover-thumbnail access (`internal/thumbnails/routes.go:66`) to allow
   non-trash audio files that the signed-in account can read while still denying documents, `.svg`, `.trash`, and
   all mutating music routes; add integration tests covering both allowed audio access and forbidden file/mutation
   denials for display sessions.
   **Difficulty: standard (scoped display-session route flags, `RefuseForDisplay` audio check, and integration tests).**

3. **`frame: add lazy-loaded ES5 music player and slideshow now-playing strip`** — **Size: M.**
   Add `internal/server/frame/assets/player.js` (plain ES5, lazy-loaded like `agenda.js` and `now-playing.js`) plus
   minimal hooks in `index.html`, `frame.js`, and `frame.css` keeping pre-sign-in assets under the 64 KiB budget in
   `TestPageWeightStaysSmall` (`frame_test.go:118`). Support browsing Albums, Playlists, and Artists, playing tracks
   in order or shuffled while the photo slideshow continues, a compact bottom now-playing strip (coordinating cleanly
   with `#reminders` and `#clock`) with Prev / Play-Pause / Next, expandable full-screen controls with large `−` /
   `+` volume buttons, optional `GET /music/gain` ReplayGain attenuation, quiet skip on decode error with an
   all-failed stop guard, quiet retry on server hiccup, one-line Bluetooth pairing hint when idle, clean coexistence
   with `#4720` phone-remote Now Playing, night-mode dim-without-stopping, and immediate stop on shared-screen user
   switch. Add Node/Go tests beside `internal/server/frame/music_test.go`. Waits for Tickets 1 and 2.
   **Shipped in #5675:** `player.js` with its styles in a lazy `player.css`. **Now playing** always shows the phone;
   the frame's own player is the strip and the panel it opens.
   **Difficulty: hard (ES5 audio playback lifecycle, coexistence with phone Now Playing and overlays, and strict 64 KiB page-weight budget).**

4. **`nix: enable BlueZ and WirePlumber A2DP-only no-fallback policy on desktop kiosk images`** — **Size: S.**
   In `nix/modules/desktop.nix` only (leaving `nix/modules/appliance.nix` and `enforcePatentFreeClosure` completely
   untouched), enable `hardware.bluetooth` (`enable = true`, `powerOnBoot = true`, `Discoverable = false`,
   `Pairable = false`, `JustWorksRepairing = "never"`, `Policy.AutoEnable = true`, `Policy.ReconnectIntervals`),
   add the WirePlumber `51-quark-bluetooth` drop-in (`bluez5.enable-sbc-xq = true`, `bluez5.roles = [ "a2dp_sink" ]`,
   `bluetooth.autoswitch-to-headset-profile = false`, and no-fallback routing so disconnecting a Bluetooth speaker
   never falls back to HDMI/3.5 mm), and add a scoped system D-Bus policy granting user `quark` access to
   `org.bluez`. Extend `nix/checks/desktop-eval.nix` and `nix/checks/desktop-vm.nix` to assert the new config and
   confirm `appliance.nix` stays unchanged.
   **Difficulty: standard (declarative NixOS desktop module wiring, WirePlumber/D-Bus policy, and eval/VM assertions).**

5. **`backend: add BlueZ D-Bus Bluetooth speaker manager and admin API`** — **Size: M.**
   Add Linux (`//go:build linux`) and non-Linux (`//go:build !linux`) Bluetooth management in `internal/system/` (or
   `internal/bluetooth/`) using `github.com/godbus/dbus/v5`: adapter presence check (`available: false` on boards
   without Bluetooth or in containers), 30 s discovery scan filtered to A2DP Sink UUID `0x110B`, 60 s admin-only
   outbound pairing window with an in-process `org.bluez.Agent1` pinned to the chosen `BD_ADDR` (rejecting
   unsolicited requests, HID keyboards, and HFP/HSP), `ConnectProfile(A2DP)` / disconnect / forget (`RemoveDevice`),
   optional 1-second chime trigger, `org.bluez.Battery1` reporting, SSE `EventBus` state updates, and Huma-documented
   admin-only `/api/v1/system/bluetooth/*` endpoints (strictly denied to display sessions and non-admins). Waits for
   Ticket 4.
   **Difficulty: hard (D-Bus agent lifecycle, Bluetooth pairing security invariants, profile allowlisting, and cross-platform build-tag isolation).**
   **Shipped in #5465:** `internal/system/bluetooth.go` and `bluetooth_platform_{linux,other}.go`; the chime is the
   `bluetooth_chime` event, which the kiosk app plays.

6. **`frontend: add phone-app Display speaker pairing flow and kiosk pause-on-disconnect`** — **Size: M.**
   Add the admin-only **Display speaker** screen under **Settings → System** (hidden when `available == false`) with
   plain-language scan, one-tap pairing, 6-digit match confirmation when applicable, 1-second chime verification with
   **Not my speaker — forget it**, connected/off and battery status, and speaker forget/switch — using `quark_widgets`
   components and `Errors` in `lib/utils/error_text.dart`. Wire pause-on-Bluetooth-sink-removal and a no-connected-speaker
   guard into `quark-desktop`'s `MusicPlayerController` (and, on Android 7+ frames running the installed app,
   `AudioManager` `TYPE_BLUETOOTH_A2DP` check + `ACTION_BLUETOOTH_SETTINGS` shortcut). Stacked on Ticket 5.
   **Difficulty: standard (Flutter settings UI over established widget/controller patterns plus native/kiosk playback pause guard).**

## Open questions for the owner

1. **Delivery order — Android `/frame` first (Tickets 1–3) and NixOS kiosk pairing second (Tickets 4–6)?**
   Confirm whether #3442 should track Tickets 1–3 (delivering Bluetooth music on repurposed Android frames with zero
   `nix/` changes) while Tickets 4–6 (NixOS `desktop.nix` BlueZ/WirePlumber + phone-app pairing) are filed as a
   companion track under #3016, or whether both tracks belong together under #3442.
2. **Phone-unlock guard (`#4722`) for picking music on `/frame`:** Should tapping **Play music** and choosing an
   album or playlist work directly on the frame's touch screen without a phone (matching #3442's *"pick music on the
   frame's touch screen with no phone or keyboard needed"*), while keeping the `#4722` phone QR unlock on changing
   photo albums, switching accounts, and signing out?
3. **Built-in speaker guard when Play is tapped with no speaker on Android 6 `/frame`:** Because Firefox on Android
   cannot tell a web page whether an A2DP speaker is connected before playback starts, confirm whether keeping the
   frame's built-in media volume at `0` in the setup guide (verified in Ticket 1) is sufficient, or whether we also
   want a tiny Android kiosk wrapper exposing `AudioManager.isBluetoothA2dpOn()`.
4. **Night mode while music is playing:** Confirm that when night hours begin (`22:00`), music already playing
   should keep playing with the screen dark (for bedtime listening) rather than pausing automatically at `22:00`.
5. **Codec policy on NixOS desktop kiosks:** Confirm keeping WirePlumber's Bluetooth audio codecs to patent-free
   **SBC + SBC-XQ** (plus Opus where supported), leaving proprietary aptX and LDAC out even though
   `nix/modules/desktop.nix` already sets `enforcePatentFreeClosure = false` for `libmpv`.
