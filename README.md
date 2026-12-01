# EasyCalendar

EasyCalendar is a CalDAV desktop calendar for Linux with Czech and English interfaces. It uses an e-ink-friendly theme with high contrast, outlines and small calendar color markers.

## Features

- Month, week and agenda views, a mini calendar, calendar visibility and keyboard navigation.
- Case- and accent-insensitive search and event details from the offline cache.
- One CalDAV account, configured with the server address or a calendar URL. Passwords are stored in the desktop Secret Service.
- Sync on startup, every five minutes and on demand with F5 or Ctrl+R. The SQLite cache stores the iCalendar resource and its ETag. Edits use the current server copy and a conditional write.
- Client-side recurrence, exceptions and all-day dates, with timed events shown in the system time zone.
- Online event editing, recurring series scopes, drag-to-move and deletion with undo. Use **Ctrl+N** or select an empty date or time slot to create an event.
- Preset and custom reminders, including reminders at a chosen time on the day of an all-day event or days before it. Configure defaults for new events in Settings.
- Birthdays: set an event's type to Birthday and enter the age, and every year shows the age it celebrates. The type is stored as the `Birthday` category, which other clients show, and the birth year as `X-EASYCALENDAR-BIRTH-YEAR`.
- Settings (`Ctrl+,`) offer independent interface language, date and time formats, first weekday, week numbers and font. The system defaults use Linux desktop font settings and the LC_MESSAGES and LC_TIME locale categories. Monday-first weeks use ISO 8601 numbering. Other starts use the date locale's minimum number of days in the first week.
- The agenda has a pinned week bar with day selection and week navigation. Its collapsed state is saved.
- Open `.ics` files from the desktop, import them from the menu or drop them onto the window. Imports keep the original UID and offer a choice when an event already exists. Export an event or series from its details, or a calendar from the menu. Use F8 to create, rename, recolor and show or hide calendars.
- Accept, tentatively accept or decline meeting invitations. Settings let you add attendee aliases and deliver replies by SMTP, compose a draft in the system mail app, or save an iTIP file. SMTP credentials use the desktop Secret Service. Certificate pins are available for loopback SMTP servers.

## Keyboard

The arrows pick a day, and a half hour in the week view. Shift extends the selection, and Enter creates an event in it. Tab and Shift+Tab move through the events of the shown month or week, and ↑ and ↓ move through the agenda. Enter opens the focused event, and Enter again edits it. Delete deletes it, and Esc returns to the day. Ctrl+F opens the chosen search result, Ctrl+G goes to a date, and Ctrl+Z undoes a deletion or move. Esc closes dialogs and asks before discarding an edited event, and Ctrl+Enter saves it. Tooltips and the main menu name the keys, and Ctrl+? lists all shortcuts.

## Build and run

Use Flutter 3.50 or later with Linux desktop support, a C++ toolchain, CMake, Ninja, GTK 3 development files, SQLite, libsecret development files and a running Secret Service such as GNOME Keyring.

```sh
cd app
flutter pub get
flutter build linux
./build/linux/x64/release/bundle/easycalendar
```

Keep the executable, `data/` and `lib/` together. The bundle includes a desktop entry and icon under `share/`.

## Linux launcher

Run the install command from the repository root to build EasyCalendar and add it to your desktop menu.

```sh
./scripts/linux_desktop.py --install
easycalendar --status
easycalendar --build-only
easycalendar ./event.ics ./another-event.ics
```

The desktop entry uses an absolute path. Add `~/.local/bin` to `PATH` to use the `easycalendar` command in a terminal. You can select EasyCalendar as the default handler for calendar files in your desktop settings.

The launcher builds from the local Git `HEAD` and reuses the release when its build inputs and Flutter SDK are unchanged. If a build fails, it reports the log path and opens the last good release if one is available. EasyCalendar uses a single window. An open window receives any files and stays on its version until you close it. The next launch uses the new release. The log and releases are in `.ai/desktop/`, which keeps the three newest releases, the active release and any release an open window still uses.

The launcher needs Python 3.10+, Git and the Linux build dependencies above. Set `EASYCALENDAR_FLUTTER_BIN` if Flutter is outside the launcher’s search paths. If CMake or Ninja is missing from `PATH`, it looks in `~/Android/Sdk/cmake`. Install `desktop-file-utils` for desktop entry validation and registration, and `libnotify` for build notifications.

## Test

Run the launcher tests from the repository root with `python3 -B -m unittest discover -s scripts`.

From `app/`:

```sh
flutter analyze
flutter test
./integration_test_server/server.sh start
(cd integration_test_server && flutter test --no-pub --reporter expanded --concurrency=1 .)
./integration_test_server/server.sh stop
```

The integration tests use rootless Podman and synthetic accounts at `127.0.0.1:18142`. Set `ENABLE_SCHEDULING=true` for both the server startup and integration test commands to exercise implicit DAViCal delivery. After starting the server, run `./integration_test_server/server.sh proxy` and set `EASYCALENDAR_CADDY=true` for the integration tests to include Caddy compression. Run the script with `reset` to recreate its database. The SMTP tests require Python 3 and OpenSSL and use a loopback sink.

Widget tests run headlessly with Liberation Sans from `/usr/share/fonts/liberation`. Set `--dart-define=EASYCALENDAR_FONT_DIR=/path/to/fonts` if the font is installed elsewhere. To save PNGs, pass `--dart-define=EASYCALENDAR_SCREENSHOTS=../.ai/screenshots` to `flutter test`.

## Limits

Linux only. Editing requires a connection. EasyCalendar saves reminders to CalDAV. Desktop notification delivery is handled by services such as Evolution Alarm Notify. Servers with automatic scheduling enabled can notify meeting participants when an event changes. Accounts require HTTPS except for loopback testing.

Events with IANA TZIDs use the IANA database. Other TZIDs can use an embedded VTIMEZONE or a known Windows alias. When available, Linux `zdump` supplies system-zone transitions through 2150 for new timed events. The app bounds recurrence work and shows a notice when a display window exceeds the limit. Some complex series changes require a compatible recurrence pattern. Calendar-wide exports use the offline cache, including calendars that discovery marks unavailable. Exports and saved replies use owner-only file permissions. Calendar creation requires a server or principal URL. Renaming and recoloring check the server before and after the update. DAViCal Go leaves a window for concurrent changes because it ignores collection preconditions.

GPL-3.0. See [LICENSE](LICENSE).
