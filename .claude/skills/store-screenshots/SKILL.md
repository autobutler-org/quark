---
name: store-screenshots
description: Take the app store screenshots of Quark from demo mode on an emulator. Use when asked for Google Play or App Store screenshots, to refresh them after a UI change, or to capture the phone app for marketing.
---

# Store screenshots

Quark's demo mode (JN-AUTH-026) shows bundled sample data and makes no network request, so
the screenshots need no backend, no account and no real photos.

## Android

```bash
make emulate/android
make build/frontend/android FLUTTER_BUILD_MODE=release
.claude/skills/store-screenshots/scripts/android.bash <out-dir>
```

On macOS use `gmake`. The script installs the APK, accepts the terms, taps **Try demo**, and
writes `01-photos.png` to `05-music.png` at 1080x1920. It takes three to six minutes, most of it
installing the APK, so run it in the background. It uninstalls any Quark already on the emulator and
puts the screen size and status bar back when it ends. After a killed run, use `android.bash restore`.

Then **look at every picture**. The script checks that each label it taps exists, not that the
page looks right.

- Build it yourself. The APK on a GitHub release is signed by Google Play and does not open
  unless Play installed it.
- `make serve/frontend/mobile` in release mode fails: it builds one CPU type, and
  `android/app/gradle.lockfile` lists all three.
- The script finds buttons by their accessibility label. When a label changes, it stops and names
  the one it could not find.
- Google Play takes 2 to 8 phone screenshots, PNG without transparency or JPEG, with the long side
  at most twice the short side. The emulator's own 1080x2400 is too tall, so the script shrinks it.

## iOS

Not scripted yet. Add `scripts/ios.bash` with the same pages in the same order. `xcrun simctl`
covers most of it: `status_bar <device> override --time 9:00`, `install`, `launch` and
`io <device> screenshot`. It cannot tap, so choose a way to do that first (Flutter Probe is already
in the repo). App Store Connect sets the exact sizes; check them before capturing.

## Where the pictures go

With the other store materials in the private `quark-project` repository, under
`marketing/play-store/`. Its rules apply there: a new Markdown file needs frontmatter and a line in
that directory's `index.md`. Do not commit screenshots to this repository.
