# EasyCalendar

EasyCalendar is a CalDAV desktop calendar for Linux with Czech and English interfaces. It uses an e-ink-friendly theme with high contrast, outlines and small calendar color markers.

## Features

- Month, week and agenda views, a mini calendar, calendar visibility and keyboard navigation.
- Case- and accent-insensitive search and event details from the offline cache.
- One CalDAV account, configured with the server address or a calendar URL. Passwords are stored in the desktop Secret Service.
- Sync on startup, every five minutes and on demand with F5 or Ctrl+R. The SQLite cache stores the iCalendar resource and its ETag. Edits use the current server copy and a conditional write.
- Client-side recurrence, exceptions and all-day dates, with timed events shown in the system time zone.
- Online event editing, recurring series scopes, drag-to-move and deletion with undo. Use **Ctrl+N** or select an empty date or time slot to create an event.
- Preset and custom reminders, including reminders at a chosen time before an all-day event. Configure defaults for new events from the main menu.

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

The integration tests use rootless Podman and a synthetic account at `127.0.0.1:18142`. Run the script with `reset` to recreate its database. Widget tests run headlessly. To save PNGs, pass `--dart-define=EASYCALENDAR_SCREENSHOTS=../.ai/screenshots/phase2` to `flutter test`. These captures use Noto Sans from `/usr/share/fonts/noto`. Set `EASYCALENDAR_FONT_DIR` with another `--dart-define` if the font is installed elsewhere.

## Limits

Linux only. Editing requires a connection. EasyCalendar saves reminders to CalDAV. Desktop notification delivery is handled by services such as Evolution Alarm Notify. Servers with automatic scheduling enabled can notify meeting participants when an event changes. Accounts require HTTPS except for loopback testing.

Unknown custom time zones display in the system time zone. When available, Linux `zdump` supplies system-zone transitions through 2150 for new timed events. Complex rules are preserved as iCalendar and some series changes require a compatible recurrence pattern. Calendar management and import/export are outside this release.

GPL-3.0. See [LICENSE](LICENSE).
