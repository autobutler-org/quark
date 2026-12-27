# The Quark app on macOS and Windows

<!-- cspell:ignore tsnet tsnetbridge dylib MSIX msix msstore notarized notarization notarize SmartScreen WinSparkle appcast Wintun lipo netstack magicsock cgo isysroot mmacosx rpath headerpad DPAPI libmpv SMTC AVFoundation WKWebView gomobile Inno entitlements codesign xcrun appx mpris -->

**Status: Proposed** (#2877, part of #1582). This pull request adds the design only and changes no app code. The
[open questions](#open-questions-for-the-owner) at the end need an answer before the tickets under
[Build slices](#build-slices) are filed.

## The problem

A phone reaches its Quark away from home by installing the Quark app and signing in once at home. A Mac or a
Windows PC cannot. A browser cannot run the private connection (#1881), and the old route for a computer was
installing Tailscale and pasting a command into a terminal (#2377), which the people Quark is for will not do. They
are often older and want it to just work: no terminal, no second app, no admin password, nothing to pay.

The Linux desktop app already does this (#4097, merged in #4785). This document says what it takes to do the same
on macOS and Windows.

## The answer in short

1. **Ship the same Flutter app on macOS and Windows, with the same in-app connection the phone and Linux apps
   use.** No system VPN, no driver, no admin rights. The Go library that makes the connection
   (`packages/tailnet_flutter/cmd/tsnetbridge`) has no platform-specific code; the work is in the build hook, the
   platform folders, and signing.
2. **Distribute through the Mac App Store and the Microsoft Store first.** Both update the app on their own, both
   install without an admin password, and a Store install on Windows never shows a SmartScreen warning. A signed
   installer from our own site shows that warning for weeks, whatever certificate we buy, which fails #2877's
   acceptance criteria on day one. See [Signing and distribution](#signing-and-distribution).
3. **New money: none that is required.** The Apple membership is already paid for iOS and covers the Mac. The
   Microsoft Store account is free. Nothing is charged to the person using the app, and no screen asks them to
   subscribe to anything.
4. **macOS first, then Windows.** The library has been built and loaded on a Mac twice already (#1881, #4785). On
   Windows nothing has been built, the hook cannot build even its stand-in there as written, and one question is
   open that only a real Windows machine answers: whether Windows Firewall shows a prompt that needs an admin.
5. **Setup for the person is the phone's setup:** install Quark from the store, open it at home, sign in. Leaving
   home needs nothing more.

## What works today

Checked against `origin/main` at `c484d091b02`.

| Area | State | Where |
| --- | --- | --- |
| Platform folders | `android/`, `ios/`, `linux/`, `web/` exist. **There is no `macos/` and no `windows/`.** | repo root |
| Build targets | `build/frontend/linux`, `build/frontend/linux/appimage`, `install/frontend/linux`. Nothing for macOS or Windows. | `Makefile` |
| CI | `build-linux` builds the bundle and the AppImage for x64 and arm64 on every pull request that touches the app. `build-ios` runs on a macOS runner and skips forks because the runner is expensive. No Windows runner is used anywhere. | `.github/workflows/build.yml` |
| Release | `release-linux.yml` attaches the AppImage and its `.zsync` to the GitHub release. `release-ios.yml` and `release-android.yml` publish to the stores. | `.github/workflows/release.yml` |
| Open pull requests | None. `gh pr list --search windows` and `--search macos` return only merged work: #4785 (Linux node), #3467 (the macOS stand-in build), #5302 and #5377 (network drive). | |
| Related issues | #3243 (macOS app) and #3983 (Windows app) are the 1.0 tickets for the same two apps; neither has a branch. | |

### The connection library on each platform

`packages/tailnet_flutter` is one Go library and one Dart binding.

- **The Go side** (`cmd/tsnetbridge`) joins the private network in userspace and serves a plain HTTP proxy on
  `127.0.0.1`. The app points its remote address at that proxy, and every request carries a token the proxy issued
  at start (`proxy.go`). It never listens on the private network, so nothing can reach into the computer.
- **The build hook** (`hook/build.dart`) compiles that library for Android, iOS and Linux. For every other target
  it compiles `hook/stub.c`, a stand-in whose functions do nothing, so the app links.
- **The Dart side** (`lib/services/embedded_tunnel_io.dart`) calls the library only where
  `isTunnelPlatformSupported` is true: Android, iOS and Linux.

So on macOS and Windows today `EmbeddedTunnel.runsOnDeviceNode` is false. The app is written for that case: the
Device tab says "remote access isn't available in the desktop app yet" (`desktopRemoteAccessUnavailable`, #3779),
and `ConnectionController` does not try the remote address. `docs/user-journeys/settings.md` records it and points
at #2877.

What is already proven, and what is not:

| | macOS | Windows |
| --- | --- | --- |
| The Go library builds as a shared library | Yes. #1881's spike built it for the Mac host and called it through `dart:ffi` in `dart test`; #4785 built `libtsnetbridge.dylib` on `darwin/arm64` again. | Not tried. |
| The stand-in builds | Yes (#3467). | **No, as read from the code.** `_buildStub` passes `-shared -fPIC` to whatever compiler Flutter hands it, which on Windows is Microsoft's, and `_findOnPath` splits `PATH` on `:` and looks for `cc` with no `.exe`. The first `flutter build windows` is expected to fail in the hook. Not run. |
| Runs inside a signed, sandboxed app | Not tried. | Not tried. |
| No admin rights, no driver | Expected: the library uses ordinary sockets and its own network stack, the same as on Linux, where it runs as a normal user. Not tried inside the Mac sandbox. | Expected for the same reason; it does not use the Wintun driver. One risk: the firewall prompt below. |

### Web-only code and desktop gaps

#2877 asks which pages rely on web-only code. The Linux app has already forced an `_io` path for each of the 45
`*_web.dart` files under `lib/`, so there is no page that only works in a browser. What is left is narrower: places
where the `_io` path asks "is this Linux?" and plugins with no macOS or Windows implementation.

| Feature | Today | Needed |
| --- | --- | --- |
| Video playback | `installVideoPlaybackBackend` registers the libmpv player for Linux only (`lib/services/video_playback_backend.dart`). `video_player` has its own macOS backend and none for Windows. | Windows: register the media_kit player and bundle its Windows library. macOS: media_kit too, because AVFoundation cannot play Matroska or WebM (#5678). Both go through `LocalMediaProxy` for the token. |
| Video upload thumbnails and frames | `_hasDesktopVideoRenderer => Platform.isLinux` (`client_thumbnails_io.dart`), and the same check in `video_frames_io.dart`. | Extend to macOS and Windows once media_kit's libraries are bundled there. |
| Finding the Quark at home | `quark_discovery_io.dart` browses for `_quark._tcp` on iOS, Android and Linux only. | Add macOS and Windows; confirm the `bonsoir` plugin's implementations there. On a Mac this is what triggers the one "find devices on your local network" question. |
| Music engine | An audio-only libmpv on phones, the system libmpv on Linux. | Nothing more: the video libmpv bundled for playback plays music too, and an app can carry only one (#5678). |
| System media controls | `audio_service` (phones, and macOS upstream) and `audio_service_mpris` (Linux). | macOS: confirm. Windows: no implementation; leave the controls out for v1. |
| Mermaid diagrams | `webview_flutter` on phones; desktop shows the block as code (JN in `file-browser.md`). | Nothing. Same as Linux. |
| Phone-only features | Phone backup, phone gallery, calendar phone sync, vault autofill. | Nothing. Already hidden off phones. |
| Secure storage | `flutter_secure_storage` | macOS: keychain entitlement in the signed app. Windows: confirm it works in a Store package. |
| Drag and drop, file picker, save, clipboard, printing, PDF | Used by the Linux app through the same plugins. | Confirm each launches on both; `desktop_drop` is still pinned to a git commit (#3640). |
| Chat outbox encryption at rest | `chat_outbox_storage_io.dart` returns null on iOS and Windows. | Read why before shipping Windows. |

The "confirm" rows are the first slice on each platform: the app has never been launched on either, and a plugin
that does not register is found by running it.

## What the tailnet package needs

Common to both, mirroring what #4785 did for Linux:

- `hook/build.dart`: build `cmd/tsnetbridge` with `_goBuildArgs('c-shared', …)` for the new OS. That keeps
  `ts_omit_logtail`, so the app still has no path that uploads diagnostic logs (#3786). `scripts/check-log-upload.bash`
  counts the `_goBuildArgs(` call sites and has to be updated with them.
- `isTunnelPlatformSupported` gains the platform, and `tunnel_session.dart`'s `_generateHostname` gets a prefix for
  it (`mac-`, `windows-`) so the admin's device list reads correctly.
- Remove the #3779 "not available yet" copy for that platform. The "this computer" wording from #4785 already
  applies to every desktop.
- A check, like `scripts/appimage-check-appdir.bash` on Linux, that the shipped app holds the real library and not
  the stand-in.
- `README.md`, the package description, and `docs/user-journeys/settings.md`.
- **Waking from sleep.** `TunnelLifecycleObserver` checks the node on `resumed` after `hidden` or `paused`. A laptop
  that sleeps with the window open may send neither. The slice measures what each OS sends on lid close and open,
  and adds a check on wake if it sends nothing. This probably applies to the Linux app too.

### macOS

- **Build.** `GOOS=darwin`, `CGO_ENABLED=1`, clang with `-isysroot` from `xcrun` (the stand-in already does this),
  a minimum-version flag matching the app's deployment target, and the same `-install_name @rpath/…` and
  `-headerpad_max_install_names` link flags the iOS build uses so Flutter can rewrite the name when it bundles. Both
  `arm64` and `x64`; confirm that Flutter runs the hook once per architecture and joins the results, as it does for
  its own binaries.
- **Signing.** The library is signed with the app, by the same team, so library validation stays on. Go's runtime
  does not write executable memory, so the hardened runtime needs no exception entitlements. Confirm with a
  notarized build.
- **Sandbox.** The Mac App Store requires it. Entitlements: outgoing network connections; incoming network
  connections (the proxy listens on `127.0.0.1`, and the sandbox counts any listen); files the person picks,
  read-write; the Downloads folder; the keychain. No Network Extension, no system extension, no VPN configuration:
  the app never asks to "add VPN configurations".
- **State.** `getApplicationSupportDirectory()/tsnet`, which in a sandboxed app is inside the app's own container.
  `prepareStateDir` and the Dart `chmod` already run on macOS (`0700` directory, `0600` files).
- **Prompts the person sees.** One: "Quark would like to find and connect to devices on your local network", the
  same question the iPhone app asks. It comes from reaching the Quark at home, not from remote access. It needs
  `NSLocalNetworkUsageDescription` and `NSBonjourServices` in `Info.plist`, worded as in `ios/`.
- **Stop condition from #2877.** If the sandboxed app cannot open its sockets or watch for network changes without
  an entitlement Apple has to grant by hand, stop and report on the issue.

### Windows

- **Fix the hook first.** Make `_findOnPath` portable (`;`, `.exe`) and give the stand-in a Windows compile line, so
  a Windows build links before the node exists.
- **Build.** cgo does not work with Microsoft's compiler; it needs a MinGW-w64 `gcc` on the build machine. The
  result is `tsnetbridge.dll`, which the app loads through `dart:ffi` like any other; `tailnet_free` already frees
  inside the library, so the two C runtimes never share memory. CI installs or locates MinGW, and the hook's error
  names it when it is missing.
- **Architecture.** x64 only for v1. An x64 app runs on Arm Windows 11 under emulation. A native Arm build needs
  Go's `c-shared` mode on `windows/arm64` and Flutter's Windows Arm support, and neither was confirmed for this
  document.
- **State.** Under the user's profile (`%APPDATA%`, redirected into the package's own folder for a Store install).
  `chmod` does nothing on Windows; the profile's own permissions keep other accounts out. The slice confirms an
  uninstall removes it.
- **The firewall question.** The library opens a UDP socket to reach the Quark directly. Windows Defender Firewall
  can show "allow Quark to communicate on these networks?" the first time an app does that, and allowing it needs
  an admin. If the person dismisses it, replies to the app's own outgoing traffic still pass, so the connection
  should still come up, possibly through a relay and slower. This has to be measured on a clean machine with a
  non-admin account: does the prompt appear, and does remote access work after "Cancel"? A Store package can also
  declare its firewall rule in its manifest, which may avoid the prompt entirely; confirm that.
- **Stop condition from #2877.** If remote access does not work without an admin approving something, stop and
  report on the issue before building the release pipeline.

## Signing and distribution

Prices marked † were read from the vendor's page while writing this (December 2026). The rest are from memory and
are confirmed when the purchase is made.

| Route | Cost to Autobutler | Updates | What a non-technical person meets |
| --- | --- | --- | --- |
| **Mac App Store** (recommended) | $0 new. The Apple Developer Program membership, about $99 a year, is already held for iOS (team `4NK7MWUA57`, `docs/ios-release.md`). | The store, automatically. | The App Store they know from their iPhone. Needs an Apple Account. No admin password. |
| Mac direct download (`.dmg`, Developer ID, notarized) | $0 new: the same membership covers Developer ID and notarization. Cost is engineering: an updater (Sparkle), a signed update feed on the release CDN, and custody of the update key. | Ours to build. | A download, a drag to Applications, and one "downloaded from the internet, open?" question. |
| **Microsoft Store** (recommended) | $0. "No registration fees for either account type"†, individual or company. Microsoft signs the package. | The store, automatically. | The Store app that is on every Windows PC. "Users will never see a SmartScreen warning for a Store-installed app"†. No admin password. |
| Windows direct download (signed installer) | Azure Artifact Signing "starts at $9.99/month"† on a paid Azure subscription, or a certificate from a commercial authority at a few hundred dollars a year with the key on a hardware token. Plus the updater (WinSparkle). | Ours to build. | **A SmartScreen warning.** A new certificate is "flagged as unrecognized until reputation accumulates", which "can take several weeks and hundreds of clean installs", and "EV certificates no longer bypass SmartScreen"†. |

Why the stores first:

- **#2877's second acceptance criterion** is no warning a non-technical user has to click through. On Windows only
  the Store meets it at launch. A direct installer cannot, at any price, until hundreds of people have installed it.
- **Updates are not ours to build.** A direct download needs an updater on each OS, a feed, a signing key, and a
  yank path like `docs/release.md` has for the server. The Linux AppImage's `.zsync` shows the cost: it works only
  for people who run a separate update tool.
- **The reviews are a known quantity.** The iOS and Android apps passed review with this same library, which is why
  #1881 chose an in-app connection over a system VPN. The reviewer notes and the demo instance from #1583 are
  reused.
- **The costs of the stores:** the Mac App Store requires the sandbox (entitlements above; no other change
  expected), each release waits on a review, and the person needs a store account. Whether the Microsoft Store
  installs a free app with no Microsoft account is checked on the clean machine.

The Developer ID `.dmg` costs nothing extra to produce and is useful before the first review passes, so CI builds
and notarizes it as an artifact for testers. It is not offered to the public unless the owner chooses that.

**CI cost.** A macOS runner bills at a multiple of Linux minutes (`build.yml` says so above `build-ios`). The new
`build-macos` job follows `build-ios`: path-filtered, skipped for forks, unsigned when the secrets are withheld.
`build-windows` runs on GitHub's Windows runner. Neither becomes a required check until it has been stable for a
while; the required list is a repository setting.

**Secrets.** macOS reuses the App Store Connect API key and adds a Mac distribution certificate and a Mac
provisioning profile, handled like the iOS ones (imported into a temporary keychain, removed in an `always()` step).
Windows adds Partner Center credentials for the `msstore` CLI. Nothing is stored in the repository.

**No subscriptions in the user experience.** The app is free in both stores, has no in-app purchase, and asks for no
account other than the Quark's own. Remote access on a computer is on because the person signed in at home, as on
a phone. Nothing in setup, settings or the store listing mentions a plan, a trial or a price. Every cost above is
Autobutler's.

## What the person does

On a Mac:

1. Open the **App Store** on the Mac, search for **Quark**, and click **Get**.
2. Open Quark while the Mac is at home, on the home Wi-Fi.
3. The Mac asks once whether Quark may find devices on the home network. Click **Allow**.
4. Quark finds the Quark at home. Sign in with the same name and password as on the phone.
5. That is all. Away from home, open Quark and it connects by itself.

On a Windows PC:

1. Open the **Microsoft Store** from the Start menu, search for **Quark**, and click **Get**.
2. Open Quark while the PC is at home, on the home Wi-Fi.
3. Quark finds the Quark at home. Sign in with the same name and password as on the phone.
4. That is all. Away from home, open Quark and it connects by itself.

What they never do: type an address, open a terminal, install a second app, enter an admin password, scan a code,
or create an account with anyone but their own Quark. A computer has no camera to rely on, so "open it at home and
sign in" is the only path, as #2877 says; the setup code from #2876 stays optional.

Where they find it: #2877 expects a **Get the Quark app** button from #2857. No such button exists in `lib/` today,
so the last slice adds the links: in the web app's settings, and on the website.

In Settings the Device tab shows "This computer" with the same switch, pause and connection check as the Linux app.
Signing out forgets the computer (#3785).

## Build slices

Ticket drafts. Each is one reviewable pull request; the stack order is the dependency order. macOS and Windows are
independent of each other after slice 1.

| # | Slice | Blocked by | Difficulty |
| --- | --- | --- | --- |
| 1 | macOS target that builds and runs at home | | standard |
| 2 | The connection on macOS | 1 | hard |
| 3 | Windows target that builds and runs at home | | standard |
| 4 | The connection on Windows | 3 | hard |
| 5 | Video, thumbnails and music on macOS and Windows | 1, 3 | standard |
| 6 | Reconnect after the computer wakes | 2 or 4 | standard |
| 7 | Mac App Store release | 2 | hard |
| 8 | Microsoft Store release | 4 | hard |
| 9 | Links to the desktop apps, journeys and docs | 7, 8 | mechanical |

### 1. feat: add a macOS target that builds and runs at home

**Difficulty: standard (a new platform folder and CI job, following the Linux and iOS ones).**

- `flutter create --platforms=macos .`, bundle id and display name per open question 2, app icon from
  `assets/quark.png`.
- `make build/frontend/macos`, named like `build/frontend/linux`; a `macos` entry in `.github/path-filters.yml`; a
  `build-macos` job modeled on `build-ios` (path-filtered, forks skipped, Go set up for the hook).
- Sandbox entitlements and the local-network strings from this document. The connection stays the stand-in.
- Launch it against a Quark on the LAN and fix what does not register: discovery, secure storage, file picker, drag
  and drop, save, printing.
- Done when: the app signs in at home on a Mac, a non-admin account can run it, and the Device tab still shows the
  #3779 copy.

### 2. feat: run the tailnet node in the macOS app

**Difficulty: hard (signing, sandbox and the native library meet here; a wrong entitlement fails only in review).**

- Everything under [What the tailnet package needs](#what-the-tailnet-package-needs), common and macOS.
- Tests: `isTunnelPlatformSupported` and hostname cases in `packages/tailnet_flutter/test`, and the
  `ConnectionController` and Device tab tests #4785 added, for macOS.
- Done when: a sandboxed, signed build on a non-admin account signs in at home and reaches the Quark from another
  network with nothing else installed; Files, Photos and video work through the proxy; the app shows no prompt
  other than the local-network one. If it cannot be done without a special entitlement, stop and report on #2877.

### 3. feat: add a Windows target that builds and runs at home

**Difficulty: standard (a new platform folder and CI job; the hook fix is small and specified here).**

- Make `hook/build.dart`'s stand-in build on Windows (`_findOnPath`, the compile line).
- `flutter create --platforms=windows .`, `make build/frontend/windows`, a `windows` path filter, a `build-windows`
  job on GitHub's Windows runner. The Makefile needs GNU make and bash there; say in the ticket how the job gets
  them.
- Launch against a Quark on the LAN and fix what does not register, as in slice 1. Read why
  `chat_outbox_storage_io.dart` returns null on Windows.
- Done when: the app signs in at home on Windows 11 under a standard (non-admin) account.

### 4. feat: run the tailnet node in the Windows app

**Difficulty: hard (a new toolchain, and the firewall behavior decides whether the design holds).**

- Everything under [What the tailnet package needs](#what-the-tailnet-package-needs), common and Windows.
- Measure and write down on #2877: whether Windows Firewall prompts, and whether remote access works when a
  standard user cancels the prompt, for both an unpackaged build and an MSIX package.
- Done when: a standard account signs in at home and reaches the Quark from another network with nothing else
  installed and no admin approval. Otherwise stop and report.

### 5. feat: play video and music in the macOS and Windows apps

**Difficulty: standard (extends the Linux desktop paths to two more platforms).**

- The video, thumbnail, frame and music rows of [Web-only code and desktop gaps](#web-only-code-and-desktop-gaps).
- System media controls on macOS if the plugin supports them; left out on Windows.
- Done when: a video plays and seeks, at home and through the proxy, and an uploaded video gets its thumbnail, on
  both. Tests follow `test/services/local_media_proxy_test.dart` and the `installVideoPlaybackBackend` tests.

### 6. fix: check the connection when a computer wakes from sleep

**Difficulty: standard (one observer; the measuring is most of the work).**

- Record what lifecycle states macOS, Windows and Linux send when a laptop sleeps and wakes with the window open.
- If none reaches `TunnelLifecycleObserver`, add a wake check that calls the same `resume()` path.
- Done when: a laptop closed at home and opened elsewhere shows the Quark within the time the phone app does.

### 7. chore: release the macOS app to the Mac App Store

**Difficulty: hard (signing secrets in CI and a first store review).**

- `release-macos.yml`, called from `release.yml` like `release-ios.yml`; Makefile targets named like the iOS ones;
  `docs/macos-release.md`.
- A notarized Developer ID `.dmg` as a build artifact for testers.
- The check that the shipped app holds the real library.
- Reviewer notes and the demo instance from #1583; the privacy answers match the iOS listing.
- Done when: a clean Mac with a non-admin account installs from the store (or TestFlight before approval), and
  #2877's acceptance list passes on it.

### 8. chore: release the Windows app to the Microsoft Store

**Difficulty: hard (a new store, a new package format and a first review).**

- MSIX packaging, `release-windows.yml` with the `msstore` CLI, `docs/windows-release.md`.
- The check that the package holds the real `tsnetbridge.dll`.
- Done when: a clean Windows 11 PC with a standard account installs from the store with no SmartScreen or admin
  prompt, and #2877's acceptance list passes on it.

### 9. feat: link to the desktop apps from Settings and the website

**Difficulty: mechanical (links and copy, specified here).**

- A **Get the Quark app** entry in the web app's settings with the two store links beside the phone ones; no QR
  code is needed for a computer.
- `docs/user-journeys/settings.md`: the macOS and Windows paragraph under the remote-access journey; remove the
  #2877 pointer.
- Close #3243 and #3983 with the release.

## Deliberately not covered

- **Linux.** Already shipped (#4097). The wake check in slice 6 is the only Linux change.
- **A direct-download channel with its own updater.** Left out unless the owner chooses it in question 1; it is one
  more slice per platform after 7 and 8.
- **Running in the background, a menu bar or tray icon.** The connection runs while the window is open, as on a
  phone.
- **The network drive (#3619) away from home.** The app's connection serves the app only: the proxy takes requests
  that carry the app's token. Finder and File Explorer cannot use it, so a mounted drive works at home, or with the
  system Tailscale app for people who have it.
- **Remote access that does not depend on Autobutler's server** (`docs/design/remote-access-independence.md`). The
  desktop apps follow whatever the phone apps do there.

## Open questions for the owner

1. **Stores first, direct download later or never?** Recommended: both stores for v1, with the notarized `.dmg` as
   a tester artifact only. The alternative costs an updater per platform and, on Windows, weeks of SmartScreen
   warnings.
2. **One Apple listing or two?** The Mac app can be added to the existing "Quark by AutoButler" record under
   `org.autobutler.quark`, so one listing covers iPhone and Mac, or registered as a separate app as #3243 suggests.
   Recommended: the same record.
3. **Who opens the Microsoft Store account, and as what?** A company account for Autobutler LLC needs business
   verification, which takes days; it should start before slice 8.
4. **Which versions?** Recommended: Windows 11 on x64 only, and the macOS versions Flutter's default deployment
   target allows. Windows 10 is past its end of support, and a native Arm build waits on a confirmation.
5. **If Windows shows the firewall prompt** and remote access still works after "Cancel", is that acceptable for
   v1, or is it a stop? #2877 says to stop when elevated rights are needed; this case is a prompt that can be
   declined.
6. **How do #3243 and #3983 relate to #2877?** Recommended: slices 1, 5 and 7 under #3243, slices 3 and 8 under
   #3983, and the connection slices (2, 4, 6, 9) under #2877, all three attached to #1582.
7. **Where does the website's download entry live?** The site is not in this repository; slice 9 needs the repo and
   an owner for that half.
8. **Can a reviewer reach a demo Quark?** Both store reviews need one (#1583 raised this for the phone apps). Is the
   one used for iOS review still running?
