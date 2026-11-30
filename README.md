# EasyCalendar

EasyCalendar is a read-only CalDAV desktop calendar for Linux with Czech and English interfaces. It uses an e-ink-friendly theme with high contrast, outlines and small calendar color markers.

## Features

- Month, week and agenda views, a mini calendar, calendar visibility and keyboard navigation.
- Search and event details from the offline cache.
- One CalDAV account, configured with the server address or a calendar URL. Passwords are stored in the desktop Secret Service.
- Sync on startup, every five minutes and on demand with F5 or Ctrl+R. The SQLite cache stores the original iCalendar resource and its ETag.
- Client-side recurrence, exceptions and all-day dates, with timed events shown in the system time zone.

## Build and run

Use Flutter 3.50 or later with Linux desktop support, a C++ toolchain, CMake, Ninja, GTK 3 development files, SQLite, libsecret development files and a running Secret Service such as GNOME Keyring.

```sh
cd app
flutter pub get
flutter build linux
./build/linux/x64/release/bundle/easycalendar
```

Keep the executable, `data/` and `lib/` together. The bundle includes a desktop entry in `share/applications/`. To install it in the desktop menu, copy it to `~/.local/share/applications/` and set `Exec` to the absolute path of the bundled executable.

## Test

From `app/`:

```sh
flutter analyze
flutter test
./integration_test_server/server.sh start
(cd integration_test_server && flutter test --no-pub --reporter expanded .)
./integration_test_server/server.sh stop
```

The integration tests use rootless Podman and a synthetic account at `127.0.0.1:18142`. Run the script with `reset` to recreate its database. Widget tests run headlessly. To save PNGs, pass `--dart-define=EASYCALENDAR_SCREENSHOTS=../.ai/screenshots/phase1` to `flutter test`. These captures use Noto Sans from `/usr/share/fonts/noto`. Set `EASYCALENDAR_FONT_DIR` with another `--dart-define` if the font is installed elsewhere.

## Limits

Linux only. Editing, reminders and calendar management are outside this release. Accounts require HTTPS except for loopback testing. Unknown custom time zone definitions are preserved in the cache and displayed using the system time zone. Search shows one date per matching event series.

GPL-3.0. See [LICENSE](LICENSE).
