# Quark User Journeys

This directory documents user journeys for Quark — the workflows a real user would perform when using the app. These serve three purposes:

1. **Manual testing** — step-by-step scripts a tester can follow
2. **Feature inventory** — explicit record of what the app is supposed to do
3. **Automated tests** — ground truth for future E2E/integration test coverage

## Structure

Each file covers one feature area. Journeys within a file follow a consistent format:

```
### JN-XXX: Journey Title

**Preconditions:** What must be true before starting.
**Steps:** Numbered steps the user takes.
**Expected result:** What success looks like.
**Notes:** Edge cases, automation hints, related journeys.
```

Journey IDs are stable — don't renumber when adding new ones.

## Files

| File                                     | Feature Area                                           |
| ---------------------------------------- | ------------------------------------------------------ |
| [auth.md](auth.md)                       | Setup, login, logout, recovery                         |
| [navigation.md](navigation.md)           | Navigation drawer (destinations, groups, hidden rows)  |
| [file-browser.md](file-browser.md)       | file browser (browse, upload, download, manage) |
| [photos.md](photos.md)                   | Photos, albums, favorites                              |
| [calendar.md](calendar.md)               | Calendar (views, events, repeats, reminders, printing) |
| [trash.md](trash.md)                     | Trash (browse, restore, delete permanently, empty)     |
| [docs.md](docs.md)                       | Document editor (.qdoc files)                         |
| [sheets.md](sheets.md)                   | Spreadsheet editor (.qsheet files)                    |
| [slides.md](slides.md)                   | Presentation editor (.qslide files)                   |
| [books.md](books.md)                     | Books page (every PDF and EPUB, by author and series, and the reader's collections) |
| [feeds.md](feeds.md)                     | Feeds reader (RSS/Atom library, offline cache, image proxy) |
| [music.md](music.md)                     | Music page (songs, albums, artists, genres, search)    |
| [videos.md](videos.md)                   | Videos page (Movies and TV folders, posters, watched)  |
| [vault.md](vault.md)                     | Each account's password vault (setup, entries, passkeys, import/export, biometric unlock, mobile autofill) |
| [health.md](health.md)                   | Settings, Health section: live metrics                  |
| [storage-devices.md](storage-devices.md) | Settings, Storage section: drive management             |
| [jobs.md](jobs.md)                       | Settings, Jobs section: the job queue                   |
| [settings.md](settings.md)               | App settings, hosts, updates, remote access            |
| [notifications.md](notifications.md)     | Notifications (bell, backup reminders, type switches)  |
| [users.md](users.md)                     | Settings' admin-only People section (accounts, admin roles) |
| [chat.md](chat.md)                       | Chat (channels, messages, sharing)                     |

## Conventions

- **"butler"** refers to the Quark server/device.
- **"app"** refers to the Flutter client (web, mobile, or desktop).
- Steps use present tense: "Tap", "Enter", "Navigate to".
- Expected results describe UI state, not implementation internals.
- Preconditions reference other journey IDs where setup is needed.
