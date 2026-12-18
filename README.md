# EasyCalendar

**English** · [Čeština](README.cs.md)

EasyCalendar is a CalDAV desktop calendar for Linux, in Czech and English. You can do everything from the keyboard alone, without the mouse. Its high-contrast look with outlines and small color markers is made for e-ink monitors and works just as well on any other screen. It shares calendars with your phone and other apps without overwriting their changes, and keeps them readable offline.

It also plans medication. A doctor's instructions become dose reminders, pack by pack, and a reminder to call for the next pack comes before the supply runs out. One key records a dose as taken, and your phone shows the record too. AI agents such as Claude Code and Codex can read and edit the calendar through EasyCalendar's local MCP server, and each change they make can be undone.

## Features

### Views

- Month, week and agenda views with a mini calendar, calendar visibility and a letter marker for each calendar. Color is only a small accent, and a legend lists the calendars when the sidebar is closed.
- Month cells rank events and wrap their titles into free lines, and "+N" opens the rest. The week view has an all-day strip, an hour grid with side-by-side overlaps and a current-time line. The agenda groups events by day under a pinned week bar, which can be collapsed.
- Zoom month rows and week hours with Ctrl+scroll or Ctrl++ and Ctrl+−. The view, the zoom, the sidebar and the agenda bar are remembered.
- The header doubles as the window title bar: drag it to move the window, double-click it to maximize, and use its own window buttons.
- Case- and accent-insensitive search over the offline cache opens the chosen event. Ctrl+G jumps to a typed date.

### Events

- Create an event with Ctrl+N, with Enter on the selected days or half hours, by clicking an empty day or slot, or by dragging across days or half hours. Quick add takes a title, and the full editor the rest.
- Edit the title, location, notes, calendar, all-day flag, dates and times, repeat (daily, weekdays, weekly, monthly or yearly, with a count or an end date) and reminders. Changes to a recurring series apply to one occurrence, to this and the following ones, or to all.
- Drag an event to move it. Deletions and moves wait six seconds and can be undone, also with Ctrl+Z.
- Reminders offer presets and custom offsets. All-day events can also remind at a set time on the day or a number of days before. Defaults for new events are in Settings.
- When a repeating event reminds you, Done, don't remind again (Shift+Enter) on the reminder card ends the series after this occurrence, so it stops asking. This occurrence and earlier ones stay, later ones are deleted on the server, and every reminder of this occurrence is dismissed; at the last occurrence it only dismisses them. Undo or Ctrl+Z on the card brings everything back within six seconds, unless the event changed elsewhere meanwhile. It is offered only for your own events on a writable calendar, not for meetings, birthdays or medication.
- Birthdays: set an event's Type to Birthday and enter the age, or a year of birth. The event becomes all-day and yearly, and every occurrence shows the age it celebrates. The type is stored as the `Birthday` category, which Thunderbird and Evolution show, and the birth year as `X-EASYCALENDAR-BIRTH-YEAR`.
- Accept, tentatively accept or decline meeting invitations. Settings let you add attendee aliases and deliver replies by SMTP, compose a draft in the system mail app, or save an iTIP file. SMTP credentials use the desktop Secret Service. Certificate pins are available for loopback SMTP servers.
- Open `.ics` files from the desktop, import them from the menu or drop them onto the window. Imports keep the original UID and offer a choice when an event already exists. Export an event or series from its details, or a calendar from the menu. F8 creates, renames, recolors and shows or hides calendars.

### Medication plans

- Set an event's Type to Medication to turn a prescription into a plan for yourself or someone else. Each pack has its own units per dose, dose times and days. "2 tablets three times a day from the first pack, then 1 tablet from the second" is one plan, and so is "one vial on Mondays and Thursdays".
- The dose can also change partway through one pack. Choose Add a pack, select Use the same pack as above and divide the pack's units between the two entries. A box of 100 taken 2 tablets at a time for the first 50 and 1 tablet after that is then a single pack. Doses before the change say when and to what the dose changes, and the units left are counted for the whole box.
- Choose tablets, capsules, vials, ampoules, sachets, drops or millilitres, or enter your own unit.
- Before you save, the editor shows the schedule: each pack's dates and number of doses, any dose that has to be finished from the next pack, and the call.
- A reminder to call for the next pack comes a chosen number of Czech working days before the last dose, five by default, skipping weekends and public holidays. Each plan has its own call, with the doctor's name and phone if you add them.
- Every dose is an ordinary event with a reminder at dose time, so your phone and other calendar apps remind you too.
- An optional evening reminder gives a heads-up before each pack's first dose of the day, for example at 21:30 before a 06:30 dose. Turn it on in the plan and choose its time. It is a second reminder on the dose, so your phone and other calendar apps show it too. Its card says when the dose is due and has no button to record the dose; Done dismisses it, and it goes away by itself when the dose's own reminder arrives. The reminder is set in hours before the dose, so it comes an hour off on the night the clocks change, and a dose you move by hand takes it along. A calendar app that rewrites a dose's reminders can drop the mark that tells EasyCalendar which one is the evening reminder, and EasyCalendar then shows it like the dose-time reminder, so edit doses in EasyCalendar.
- After taking a dose, open it and press Alt+V. The dose gets a ✓ before its title and loses its reminder, and your phone and other calendar apps pick this up after they sync. Doses can be recorded today or earlier. Alt+V on a recorded dose clears the record and brings the reminder back. A short bar names the dose, and Ctrl+Z undoes either action.
- The schedule summary in the plan editor shows, for each pack, how many of the doses so far were taken, and lists recent past doses without a record.
- A plan change can't drop a recorded dose: choose a later start or clear the record first. Clear the record before moving a recorded dose to a later day. Deleting the whole plan deletes its records too, and the confirmation says how many.
- Open any dose or call to change the plan from a chosen time: skip days, correct the units left, change the dosing or end the treatment. Earlier doses stay as they were.
- If CalDAV only partly saves a plan, the calendar offers to finish the save.

### AI agents

- EasyCalendar includes a local MCP server. AI agents such as Claude Code and Codex can use it to search, create and edit events, including single occurrences and reminders. They can also answer invitations, manage calendars, import and export `.ics` files, plan medication and sync.
- Agents use your EasyCalendar account and the same conditional CalDAV writes as the app, so they don't overwrite a change made elsewhere.
- Each change is recorded in a journal and can be undone with one call.
- An open window shows the changes at once. The server also works while the window is closed and never opens it.
- Setup and the rules for agents are under [MCP server](#mcp-server).

### Sync and data

- One CalDAV account, configured with the server address or a calendar URL. The password is stored in the desktop Secret Service.
- Sync on startup, every five minutes and with F5 or Ctrl+R. The SQLite cache keeps each iCalendar resource and its ETag, so the calendar can be read offline.
- Edits start from the current server copy and use a conditional write. A change made elsewhere in the meantime is reported, not overwritten, and properties the app does not know stay as they are.
- Client-side recurrence, exceptions and all-day dates, with timed events shown in the system time zone.

### Settings

Settings (Ctrl+,) offer independent interface language, date and time formats, first weekday, week numbers and font. The system defaults use Linux desktop font settings and the LC_MESSAGES and LC_TIME locale categories. Monday-first weeks use ISO 8601 numbering. Other starts use the date locale's minimum number of days in the first week.

## Keyboard

EasyCalendar can be used without a mouse. Tooltips and the main menu show shortcuts. Ctrl+? opens the full list, which you can filter by typing.

| Keys | Action |
| --- | --- |
| ← → ↑ ↓ | Pick a day; in the week view also a half hour |
| Shift + arrows | Extend the selection of days or half hours |
| Enter | Create an event in the selection, or open the focused event; Enter again edits it |
| Tab, Shift+Tab | Next or previous event of the shown month or week; in the agenda also ↑ ↓ |
| Delete | Delete the focused event |
| Esc | Return from the event to the day, or close a dialog |
| Ctrl+Z | Undo a deletion, move or dose record |
| Page Up, Page Down, Alt+← → | Previous or next period |
| Home, Ctrl+T, Alt+↓ | Today |
| Alt+1, Alt+2, Alt+3 | Month, week or agenda; Ctrl+Page Up and Ctrl+Page Down switch views |
| Ctrl+N | New event now |
| Alt+T | Choose the event type in the new event editor |
| Alt+A, Alt+S | Add a pack or focus the medication schedule summary |
| Alt+P, Enter | Focus the first medication recovery action, then open the plan or retry the save |
| Alt+V | Record an open dose as taken, or clear its record |
| Ctrl+F | Search; ↑ ↓ choose a result and Enter opens it |
| Ctrl+G | Go to a date |
| Ctrl+Enter, Ctrl+S | Save in the event editor |
| Ctrl++, Ctrl+−, Ctrl+0 | Zoom the month or week, or reset it |
| F5, Ctrl+R | Sync |
| F8, F10 | Manage calendars, main menu |
| F9 | Go to the sidebar / hide it |
| ← → ↑ ↓, Page Up / Page Down, Home, Space / Enter | In the sidebar month: choose a day, previous or next month, today, go to the chosen day |
| Tab, ↑ / ↓, Home / End, Space / Enter, Esc | In the sidebar: switch between the month and the calendars, move, show or hide a calendar, back to the calendar (going back closes the sidebar overlay in narrow windows) |
| Ctrl+W, Ctrl+Q | Close the top dialog or the window; quit |

The event editor asks before Esc, Ctrl+W or quitting discards its changes.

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

## MCP server

The server uses the account configured in EasyCalendar and the unlocked desktop keyring.

Event lists and searches include hidden calendars by default and report whether each calendar is visible. Both tools accept a date range and a calendar filter, and return a page at a time.

Read medication plans with `medication_plan_get` by plan ID or any event href. The result includes the revision, the remaining schedule from `at` (defaults to now), stock, and `saveInput` for `medication_plan_save`. Use `dryRun: true` to preview a new plan or change one from `effectiveAt`. Use `medication_plan_end` to keep earlier doses, or `deleteWhole: true` to remove the whole plan. Edits and ending use the current `expectedRevision`. The desktop opens the dose and call events as one plan. To change the dose within one box, mark the later entry in `packs` with `continuesPreviousPack: true`. The entries' `units` then add up to the box, and `remainingUnits` and `stock` count the whole box. To remind the evening before the first dose of the day in each entry of `packs`, set `eveningReminder` to `{"enabled": true, "time": "21:30"}`. `time` is `HH:mm` in the plan's time zone and defaults to 21:30. Leaving the object out, or `enabled: false`, turns the reminder off, also when you change a plan, so start from `saveInput`.

`event_get`, `event_list`, and `event_search` identify plan events by `planId` and `planRole`. To move a dose, send only its new `start`. To move or delete one dose, use scope `only` for a recurring series or `all` for a dose that occurs once. The call reminder can be deleted with scope `all`. Use the planner tools to change the plan. `calendar_import` skips plan events.

Record a taken dose with `medication_dose_taken`. Pass the dose's `href`, `etag` and `taken`, and its `recurrenceId` in a recurring series. A dose can be recorded today or earlier in the plan's time zone, and a record can be cleared on any day. Event tools give timed `start` values in UTC with `eventTimeZone`, and `takenAt` marks a recorded dose. `medication_plan_get` adds `doseRecords`: taken counts for each pack and up to ten past doses without a record. `deleteWhole: true` deletes the dose records with the plan, and `change_undo` restores them.

Each planner write has one journal entry. Undo restores every resource the call changed. For a partial write, resend the original request with the returned `planId` and `effectiveAt`. This repairs the same entry. A desktop save awaiting retry must be resolved from the desktop first.

A recorded write returns a `changeId`. Use `changes_list` to find previous writes and `change_undo` to restore one tool call, including a split series or a multi-event import. Undo checks the affected versions before writing. A created calendar with items is kept. Removing an empty calendar requires safe conditional collection deletion, which DAViCal Go does not provide. A delivered invitation reply stays with the organizer. Undo restores the calendar copy and offers to send a new reply. The journal keeps the latest 500 entries.

DAViCal Go enables scheduling by default and ignores `Schedule-Reply: F` on PUT and on organizer DELETE. Editing or undoing a scheduled event can send a new invitation or reply, and deleting an organizer's meeting can send cancellations. Responses flag writes involving an organizer or attendees.

Install the launcher from the repository root, then register it with Claude Code.

```sh
./scripts/linux_mcp.py --install
claude mcp add --scope user --transport stdio easycalendar -- "$HOME/.local/bin/easycalendar-mcp"
```

For Codex, add the following entry to `~/.codex/config.toml` using the absolute path for your account.

```toml
[mcp_servers.easycalendar]
command = "/home/you/.local/bin/easycalendar-mcp"
env_vars = ["DBUS_SESSION_BUS_ADDRESS", "XDG_DATA_HOME", "XDG_RUNTIME_DIR", "TZ", "LANG", "LC_ALL", "LC_MESSAGES", "LC_TIME"]
startup_timeout_sec = 120
```

The launcher builds the Dart executable from committed Git inputs. After a commit changes the inputs, the launcher starts the last working build while it compiles the new one in the background. The first launch builds synchronously. Installation creates the command symlink. Start the agent in the same Linux session as EasyCalendar.

Medication plan titles and notes use the interface language chosen in Settings. With the system language, the server follows its own `LC_MESSAGES`. To choose the language for agents only, add `-e LC_MESSAGES=cs_CZ.UTF-8` after the server name in `claude mcp add`. For Codex, remove `LC_MESSAGES` from `env_vars` and set it under `[mcp_servers.easycalendar.env]`.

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

To run the same suite against Stalwart, run `./integration_test_server/stalwart.sh start`, then prefix the integration test command with `EASYCALENDAR_TEST_SERVER=stalwart` inside the subshell. Stalwart uses `127.0.0.1:18146` and an isolated Podman network. Its only outbound mail route is a local SMTP sink that saves messages and envelopes under `build/stalwart-test/`. The suite skips the Caddy variant for Stalwart. Run `./integration_test_server/stalwart.sh stop` to remove both containers, their network, the test volume and the state directory.

The MCP tests use a private D-Bus session and a GNOME Keyring with synthetic credentials. Build the stdio server with `dart build cli -t bin/easycalendar_mcp.dart` and set `EASYCALENDAR_MCP_TEST_BIN` to the absolute path of the resulting executable. Set `EASYCALENDAR_MCP_TEST_DESKTOP` to the Linux desktop executable to include the live-window test, which also needs Xvfb, ImageMagick and the XTest library. The isolated keyring setup uses Python GObject bindings for libsecret.

Widget tests run headlessly with Liberation Sans from `/usr/share/fonts/liberation`. Set `--dart-define=EASYCALENDAR_FONT_DIR=/path/to/fonts` if the font is installed elsewhere. To save PNGs, pass `--dart-define=EASYCALENDAR_SCREENSHOTS=../.ai/screenshots` to `flutter test`.

## Limits

Linux only. Editing requires a connection. EasyCalendar saves reminders to CalDAV. Desktop notification delivery is handled by services such as Evolution Alarm Notify, and other clients may ignore reminders that fire after an all-day event's start. A dose recorded before its time stops reminding on other devices only after they sync. Evolution 3.62 times the reminders of all-day events from midnight UTC, so east of Greenwich they come late, in Central Europe by one hour in winter and two in summer. Other clients show birthdays as yearly events without the age. Servers with automatic scheduling enabled can notify meeting participants when an event changes. Accounts require HTTPS except for loopback testing.

Events with IANA TZIDs use the IANA database. Other TZIDs can use an embedded VTIMEZONE or a known Windows alias. When available, Linux `zdump` supplies system-zone transitions through 2150 for new timed events. The app bounds recurrence work and shows a notice when a display window exceeds the limit. Calendar objects are limited to 8 MiB for both reading and writing. Some complex series changes require a compatible recurrence pattern. Calendar-wide exports use the offline cache, including calendars that discovery marks unavailable. Exports and saved replies use owner-only file permissions. Calendar creation requires a server or principal URL. Renaming and recoloring check the server before and after the update. DAViCal Go leaves a window for concurrent changes because it ignores collection preconditions.

GPL-3.0. See [LICENSE](LICENSE).
