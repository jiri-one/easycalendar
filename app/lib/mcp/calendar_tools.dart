import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_file.dart';
import '../core/calendar_preferences.dart';
import '../core/calendar_time.dart';
import '../core/event_edit.dart';
import '../core/event_index.dart';
import '../core/event_mutation.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import '../core/medication_edit.dart';
import '../core/medication_metadata.dart';
import '../core/medication_plan.dart';
import '../core/medication_text.dart';
import '../platform/calendar_control.dart';
import '../platform/linux_passwords.dart';
import '../data/cache.dart';
import '../data/caldav.dart';
import '../data/event_writer.dart';
import '../data/reply_mail.dart';
import '../data/smtp_credentials.dart';
import '../data/sync.dart';
import '../platform/calendar_files.dart';
import 'errors.dart';
import 'event_input.dart';
import 'journal.dart';
import 'journaled_dav.dart';
import 'linux.dart';
import 'medication_input.dart';

class CalendarTools {
  CalendarTools(this.directory) : desktop = LinuxCalendarControl(directory);

  final String directory;
  final LinuxCalendarControl desktop;

  Future<Json> call(String name, Json args) async {
    final desktopPath = path.join(directory, 'calendar.sqlite');
    if (!await File(desktopPath).exists()) {
      throw const ToolFailure(
        'no_account',
        'Set up EasyCalendar with a CalDAV account first.',
      );
    }
    final app = await CalendarCache.openReadOnly(desktopPath);
    try {
      final account = await app.account();
      if (account == null) {
        throw const ToolFailure(
          'no_account',
          'Set up EasyCalendar with a CalDAV account first.',
        );
      }
      accountUri(account.url.toString());
      final identity = sha256.convert(
        utf8.encode(jsonEncode([account.url.toString(), account.username])),
      );
      final state = path.join(directory, 'mcp');
      await _privateDirectory(state);
      final lock = await File(path.join(state, 'session.lock'))
          .open(mode: FileMode.append);
      try {
        try {
          await lock.lock(FileLock.exclusive);
        } on FileSystemException {
          throw const ToolFailure(
            'busy',
            'Another EasyCalendar MCP process is running a tool. Try again shortly.',
          );
        }
        final journalPath = path.join(state, '$identity-journal.sqlite');
        await _privateJournal(journalPath);
        final journal = ChangeJournal(journalPath);
        final client = http.Client();
        try {
          final session = _Session(
            app,
            account,
            client,
            desktop,
            journal.batch(name),
            path.join(state, '$identity-cache.sqlite'),
          );
          Json? answer;
          ToolFailure? failure;
          List<String>? rollbackConflicts;
          try {
            answer = await session.run(name, args);
          } catch (error) {
            failure = describeError(error);
            if (error is! MedicationRepairRequired &&
                canCompensate(error) &&
                session.batch.steps.every((step) => step.state != 'pending')) {
              rollbackConflicts = await session.rollback();
            }
          }
          final steps = session.batch.steps;
          final delivery = session.batch.delivery;
          if (failure == null && steps.any((step) => step.state == 'pending')) {
            failure = const ToolFailure(
              'partial_write',
              'At least one write lacks a verified result. Check the journal and the listed resources.',
            );
          }
          final changed =
              steps.isNotEmpty ||
              delivery != null ||
              journal.plannerCall(changeId: session.batch.id) != null;
          final desktopSync = steps.isNotEmpty || name == 'sync_now'
              ? await session.notifyDesktop()
              : null;
          final effects = <String, Object?>{
            if (changed) 'changeId': session.batch.id,
            if (changed)
              'changes': [
                for (final step in steps)
                  await session.reportStep(step, checkCurrent: failure != null),
              ],
            if (delivery != null) 'replyDelivery': delivery.summary(),
            if (steps.any((step) => step.hasParticipants))
              'schedulingMayNotify': true,
            if (steps.any((step) => step.state == 'rolled_back'))
              'rolledBack': steps.every((step) => step.state == 'rolled_back'),
            if (rollbackConflicts?.isNotEmpty == true)
              'rollbackConflicts': rollbackConflicts,
            'desktopSync': ?desktopSync,
          };
          if (failure != null) {
            throw ToolFailure(failure.code, failure.message, {
              ...?session.plannerFailureDetails,
              ...failure.details,
              ...effects,
            });
          }
          return {...answer!, ...effects};
        } finally {
          client.close();
          journal.close();
        }
      } finally {
        await lock.close();
      }
    } finally {
      await app.close();
    }
  }

  Future<void> _privateJournal(String journalPath) async {
    final file = File(journalPath);
    if (!await file.exists()) await file.create(exclusive: true);
    if ((await file.stat()).mode & 0x1ff == 0x180) return;
    if ((await Process.run('chmod', ['600', '--', journalPath])).exitCode !=
        0) {
      throw const ToolFailure(
        'storage',
        'Could not restrict the journal to its owner.',
      );
    }
  }

  Future<void> _privateDirectory(String directory) async {
    if (!await Directory(directory).exists()) {
      await Process.run('mkdir', ['-m', '700', '--', directory]);
    }
    final stat = await FileStat.stat(directory);
    if (stat.type != FileSystemEntityType.directory ||
        stat.mode & 0x3f != 0 ||
        await FileSystemEntity.isLink(directory)) {
      throw const ToolFailure(
        'storage',
        'EasyCalendar MCP needs a private mcp directory with permissions 0700.',
      );
    }
  }
}

class _Session {
  _Session(
    this.app,
    this.account,
    this.client,
    this.desktop,
    this.batch,
    this.cachePath,
  );

  final CalendarCache app;
  final Account account;
  final http.Client client;
  final LinuxCalendarControl desktop;
  final ChangeBatch batch;
  final String cachePath;
  static const _passwords = LinuxPasswords();

  static final _systemZone = linuxCalendarZone();
  Future<tz.Location> get zone => _systemZone;
  late final _prefs = app.preferences();
  late final _desktopCalendars = app.calendars();
  late final _dav = _openDav();
  Future<String>? _desktopSync;
  Json? plannerFailureDetails;

  Future<String> notifyDesktop() => _desktopSync ??= _notifyClients();

  Future<String> _notifyClients() async {
    final (window, _) = await (notifyCalendarWindow(), notifyReminders()).wait;
    return window.name;
  }

  Future<JournaledDav> _openDav() async {
    final password = await _passwords.read(account.secretKey);
    if (password == null || password.isEmpty) {
      throw const ToolFailure(
        'no_password',
        'The CalDAV password is missing from EasyCalendar’s keyring item.',
      );
    }
    return JournaledDav(client, account, password, batch);
  }

  Future<Json> run(String name, Json args) => switch (name) {
    'calendar_list' => _calendarList(),
    'calendar_create' => _calendarCreate(args),
    'calendar_update' => _calendarUpdate(args),
    'calendar_set_visibility' => _calendarVisibility(args),
    'event_list' => _eventList(args),
    'event_search' => _eventSearch(args),
    'event_get' => _eventGet(args),
    'event_create' => _eventCreate(args),
    'event_update' => _eventChange(args, delete: false),
    'event_delete' => _eventChange(args, delete: true),
    'medication_dose_taken' => _medicationDoseTaken(args),
    'medication_plan_get' => _withPlanner(
      (writer, snapshot, text) => _medicationGet(args, writer, snapshot, text),
    ),
    'medication_plan_save' => _withPlanner(
      (writer, snapshot, text) =>
          _medicationWrite(args, writer, snapshot, text),
    ),
    'medication_plan_end' => _withPlanner(
      (writer, snapshot, text) =>
          _medicationWrite(args, writer, snapshot, text, end: true),
    ),
    'invitation_respond' => _invitationRespond(args),
    'calendar_import' => _calendarImport(args),
    'calendar_export' => _calendarExport(args),
    'sync_now' => _syncNow(),
    'changes_list' => _changesList(args),
    'change_undo' => _undo(args),
    _ => throw const ToolFailure('unknown_tool', 'Unknown EasyCalendar tool.'),
  };

  Future<T> _usingCache<T>(
    Future<T> Function(CalendarCache, JournaledDav) operation,
  ) async {
    final dav = await _dav;
    final cache = await CalendarCache.open(cachePath);
    try {
      return await operation(cache, dav);
    } finally {
      await cache.close();
    }
  }

  Future<T> _withWriter<T>(
    Future<T> Function(EventWriter, List<CalendarInfo>) action, {
    bool lookupAddresses = false,
  }) => _usingCache((cache, dav) async {
    final calendars = await _discover(dav);
    await cache.saveCalendars(calendars, authoritative: true);
    final addresses = lookupAddresses
        ? await _addresses(dav)
        : const <String>{};
    return action(
      EventWriter(
        cache,
        dav,
        await zone,
        addresses: addresses,
        strictEtags: true,
      ),
      calendars,
    );
  });

  Future<Set<String>> _addresses(CalDavClient dav) async => {
    ...await dav.calendarAddresses(),
    for (final token in CalendarPreferences(await _prefs).aliasTokens)
      if (mailbox(token) case final address?) address.toLowerCase(),
  };

  Future<bool> _visible(Uri href, {bool fresh = false}) async {
    for (final calendar
        in await (fresh ? app.calendars() : _desktopCalendars)) {
      if (calendar.href == href) return calendar.visible;
    }
    final prefs = await (fresh ? app.preferences() : _prefs);
    return prefs[CalendarCache.visibilityPreference(account.secretKey, href)] !=
        '0';
  }

  CalendarInfo _withVisibility(CalendarInfo calendar, bool visible) =>
      CalendarInfo(
        href: calendar.href,
        name: calendar.name,
        color: calendar.color,
        readOnly: calendar.readOnly,
        available: calendar.available,
        visible: visible,
      );

  Future<List<CalendarInfo>> _discover(CalDavClient dav) async => [
    for (final calendar in await dav.discover())
      _withVisibility(calendar, await _visible(calendar.href)),
  ];

  Uri _href(String value) {
    final href = Uri.tryParse(value);
    if (href == null ||
        !href.hasAuthority ||
        href.scheme != account.url.scheme ||
        href.origin != account.url.origin ||
        href.userInfo.isNotEmpty ||
        href.hasFragment) {
      invalid('Pass the full href returned by EasyCalendar for this account.');
    }
    return href;
  }

  CalendarInfo _calendar(List<CalendarInfo> calendars, String id) {
    final href = _href(id);
    return calendars.where((calendar) => calendar.href == href).singleOrNull ??
        (throw const ToolFailure(
          'not_found',
          'The calendar does not exist in this account.',
        ));
  }

  CalendarInfo _parent(List<CalendarInfo> calendars, Uri href) {
    for (final calendar in calendars) {
      final parent = calendar.href.path.endsWith('/')
          ? calendar.href.path
          : '${calendar.href.path}/';
      if (href.path.startsWith(parent)) {
        final suffix = href.path.substring(parent.length);
        if (suffix.isNotEmpty && !suffix.contains('/')) return calendar;
      }
    }
    throw const ToolFailure(
      'not_found',
      'The event is outside this account’s discovered calendars.',
    );
  }

  String _name(String value) {
    final name = value.trim();
    if (name.isEmpty || RegExp(r'[\x00-\x1f\x7f]').hasMatch(name)) {
      invalid('Enter a non-empty calendar name without control characters.');
    }
    return name;
  }

  Json _calendarJson(CalendarInfo calendar) => {
    'href': calendar.href.toString(),
    'name': calendar.name,
    'color': calendar.color,
    'visible': calendar.visible,
    'writable': calendar.writable,
  };

  Future<Json> _calendarList() async => {
    'calendars': (await _discover(await _dav)).map(_calendarJson).toList(),
  };

  Future<Json> _calendarCreate(Json args) async {
    final name = _name(args['name'] as String);
    final dav = await _dav;
    return {'calendar': _calendarJson(await dav.addCalendar(name))};
  }

  Future<Json> _calendarUpdate(Json args) async {
    if (!args.containsKey('name') && !args.containsKey('color')) {
      invalid('Supply a calendar name or color.');
    }
    final dav = await _dav;
    final current = _calendar(await _discover(dav), args['calendar'] as String);
    final name = args['name'] == null
        ? current.name
        : _name(args['name'] as String);
    final color = args.containsKey('color')
        ? args['color'] as String?
        : current.color;
    if (color != null && color != current.color && !validCalendarColor(color)) {
      invalid('Use a hex color such as #345678 or null to clear it.');
    }
    final updated = await dav.changeCalendar(current, name, color);
    return {
      'calendar': _calendarJson(_withVisibility(updated, current.visible)),
    };
  }

  Future<Json> _calendarVisibility(Json args) async {
    final current = _calendar(
      await _discover(await _dav),
      args['calendar'] as String,
    );
    final visible = args['visible'] as bool;
    await _setVisibility(current.href, current.visible, visible);
    return {'calendar': _calendarJson(_withVisibility(current, visible))};
  }

  Future<void> _setVisibility(Uri href, bool expected, bool visible) async {
    if (expected == visible) return;
    final step = batch.begin(
      ChangeKind.visibility,
      href,
      href,
      before: visibilityValue(expected),
      after: visibilityValue(visible),
    );
    await batch.write(step, () async {
      if (!await desktop.compareVisibility(account, href, expected, visible)) {
        throw const ResourceConflict();
      }
    });
    batch.applied(step);
  }

  Future<T> _withSnapshot<T>(Future<T> Function(CalendarSnapshot) action) =>
      _usingCache((cache, dav) async {
        await CalendarSync(cache, dav).run();
        return action(await cache.snapshot());
      });

  Future<EventIndex> _index(Json args) => _withSnapshot((snapshot) async {
    final target = args['calendar'] as String?;
    final calendars = target == null
        ? snapshot.calendars.where((calendar) => calendar.available)
        : [
            _calendar(
              snapshot.calendars
                  .where((calendar) => calendar.available)
                  .toList(),
              target,
            ),
          ];
    return EventIndex(
      CalendarSnapshot([
        for (final calendar in calendars)
          _withVisibility(calendar, await _visible(calendar.href)),
      ], snapshot.resources),
      await zone,
      includeHidden: args['includeHidden'] != false,
    );
  });

  Future<Json> _eventList(Json args) => _eventWindow(args);

  Future<Json> _eventSearch(Json args) {
    final query = (args['query'] as String).trim();
    if (query.isEmpty) invalid('Enter search text.');
    return _eventWindow(args, query: query);
  }

  Future<Json> _eventWindow(Json args, {String? query}) async {
    final start = parseDay(args['from'] as String);
    final end = parseDay(args['until'] as String);
    if (!end.isAfter(start) || end.difference(start).inDays > 366) {
      invalid('Choose an exclusive end date within 366 days after the start.');
    }
    final index = await _index(args);
    final results = index.window(start, end, search: query);
    final offset = args['offset'] as int? ?? 0;
    final limit = args['limit'] as int? ?? 100;
    return {
      'events': results.events.skip(offset).take(limit).map(eventJson).toList(),
      'timeZone': index.zone.name,
      if (results.events.length > offset + limit) 'nextOffset': offset + limit,
      if (results.truncated) 'truncated': true,
    };
  }

  Future<CalendarResource> _resource(
    CalDavClient dav,
    List<CalendarInfo> calendars,
    Json args, {
    bool forWrite = false,
  }) async {
    final href = _href(args['href'] as String);
    final parent = _parent(calendars, href).href;
    final resource = forWrite
        ? await dav.getResourceForWrite(parent, href)
        : await dav.getResource(parent, href);
    if (resource == null) {
      if (args['etag'] != null) throw const ResourceConflict();
      throw const EventMissing();
    }
    if (args['etag'] case final String expected
        when expected != resource.etag) {
      throw const ResourceConflict();
    }
    return resource;
  }

  Future<CalendarEvent> _occurrence(
    CalendarResource resource,
    List<CalendarInfo> calendars,
    Json args,
  ) async {
    final calendar = _calendar(calendars, resource.calendar.toString());
    final id = args['recurrenceId'] as String?;
    return _eventAt(
      resource,
      calendar,
      id == null ? null : recurrenceAnchor(id),
    );
  }

  Future<CalendarEvent> _eventAt(
    CalendarResource resource,
    CalendarInfo calendar,
    DateTime? anchor,
  ) async {
    final index = EventIndex(
      CalendarSnapshot([calendar], [resource]),
      await zone,
      includeHidden: true,
    );
    return index.resourceEvent(anchor) ?? (throw const EventMissing());
  }

  Future<Json> _eventGet(Json args) async {
    final dav = await _dav;
    final calendars = await _discover(dav);
    final CalendarResource resource;
    try {
      resource = await _resource(dav, calendars, args, forWrite: true);
    } on UnusableResourceEtag {
      final readable = await _resource(dav, calendars, args);
      return _describeResource(readable, calendars, args);
    }
    return _describeResource(resource, calendars, args);
  }

  Future<Json> _describeResource(
    CalendarResource resource,
    List<CalendarInfo> calendars,
    Json args,
  ) async {
    final event = await _occurrence(resource, calendars, args);
    final times = EventTimes.forEvent(event, await zone);
    String wall(DateTime value) => value.toIso8601String().substring(0, 19);
    return {
      'event': {
        ...eventJson(event),
        if (!event.allDay) 'localStart': wall(times.start),
        if (!event.allDay) 'localEnd': wall(times.end),
      },
      'timeZone': (await zone).name,
      if (args['raw'] == true) 'icalendar': resource.raw,
    };
  }

  Future<Json> _eventCreate(Json args) =>
      _withWriter((writer, calendars) async {
        final calendar = _calendar(calendars, args['calendar'] as String);
        final draft = eventDraft(
          args,
          calendar.href,
          writer.zone,
          CalendarPreferences(await _prefs),
        );
        await writer.create(draft);
        return {'created': true, 'timeZone': writer.zone.name};
      });

  Future<Json> _eventChange(Json args, {required bool delete}) => _withWriter((
    writer,
    calendars,
  ) async {
    final requested = EditScope.values.byName(args['scope'] as String);
    final resource = await _resource(
      writer.client,
      calendars,
      args,
      forWrite: true,
    );
    final event = await _occurrence(resource, calendars, args);
    final source = event.source!;
    final changes = (args['changes'] as Map?)?.cast<String, Object?>();
    final planId = medicationIdOf(source.master);
    if (planId != null) {
      final dose = medicationRoleOf(source.master) == 'dose';
      final singleScope = source.recurring ? EditScope.only : EditScope.all;
      final singleDose = dose && requested == singleScope;
      final move =
          singleDose &&
          changes?.length == 1 &&
          changes?['start'] is String &&
          (changes!['start'] as String).contains('T');
      final remove =
          delete &&
          (singleDose ||
              !dose && !source.recurring && requested == EditScope.all);
      if (!move && !remove) {
        throw ToolFailure(
          'medication_plan',
          (await _medicationText).genericPlanGuard(planId),
          {'planId': planId},
        );
      }
    }
    final scope = requested;
    if (scope != EditScope.all &&
        (!source.recurring || args['recurrenceId'] == null)) {
      invalid(
        'Use scope all for a single event. For only or following, pass the recurrenceId.',
      );
    }
    EventPatch? patch;
    if (!delete) {
      final calendar = changes!['calendar'] == null
          ? event.calendar
          : _calendar(calendars, changes['calendar'] as String);
      final before = EventDraft.forEvent(event, writer.zone);
      final after = eventDraft(
        changes,
        calendar.href,
        writer.zone,
        CalendarPreferences(await _prefs),
        previous: before,
      );
      patch = EventPatch(before, after);
    }
    try {
      await writer.edit(source, patch, scope);
    } on TakenDoseMove catch (error) {
      throw ToolFailure(
        'invalid_input',
        (await _medicationText).takenMove(error),
      );
    } on DetachedOccurrences catch (error) {
      if (args['drop_detached'] != true || patch == null) rethrow;
      await writer.edit(
        source,
        EventPatch(patch.before, patch.after, dropDetached: error.occurrences),
        scope,
      );
    }
    return {'scope': requested.name, 'href': resource.href.toString()};
  }, lookupAddresses: true);

  Future<MedicationText> get _medicationText => _prefs.then(
    (prefs) =>
        medicationTextFor(CalendarPreferences(prefs), Platform.environment),
  );

  Future<Json> _medicationDoseTaken(Json args) => _withWriter((
    writer,
    calendars,
  ) async {
    final resource = await _resource(
      writer.client,
      calendars,
      args,
      forWrite: true,
    );
    final calendar = _calendar(calendars, resource.calendar.toString());
    try {
      final anchor = medicationDoseAnchor(
        resource,
        args['recurrenceId'] as String?,
      );
      final event = await _eventAt(resource, calendar, anchor);
      final taken = args['taken'] as bool;
      final changed = await writer.setMedicationDoseTaken(event.source!, taken);
      final saved = await _eventAt(
        changed?.saved ??
            (await writer.client.getResource(
                  resource.calendar,
                  resource.href,
                ) ??
                (throw const EventMissing())),
        calendar,
        anchor,
      );
      return {'event': eventJson(saved), 'taken': saved.doseTaken};
    } on MedicationDoseProblem catch (error) {
      throw ToolFailure(
        'invalid_input',
        (await _medicationText).doseProblem(error),
      );
    }
  });

  Future<Json> _withPlanner(
    Future<Json> Function(EventWriter, CalendarSnapshot, MedicationText) action,
  ) => _usingCache((cache, dav) async {
    final local = await zone;
    final text = await _medicationText;
    final writer = EventWriter(cache, dav, local, strictEtags: true);
    await CalendarSync(cache, dav).run();
    try {
      return await action(writer, await cache.snapshot(), text);
    } on TakenDoseAtCutoff catch (error) {
      throw ToolFailure('taken_dose_at_cutoff', text.takenCutoff(error));
    } on MedicationProblem catch (error) {
      throw ToolFailure(
        'invalid_input',
        medicationProblemMessage(text.language, error),
        {'fieldProblem': error.name},
      );
    }
  });

  Future<Json> _medicationGet(
    Json args,
    EventWriter writer,
    CalendarSnapshot snapshot,
    MedicationText text,
  ) async {
    final requested = args['planId'] as String?;
    final href = args['href'] as String?;
    if ((requested == null) == (href == null)) {
      invalid('Supply exactly one planId or href.');
    }
    final id =
        requested ??
        medicationIdIn(
          await _resource(writer.client, snapshot.calendars, args),
        );
    final history = id == null ? null : MedicationHistory.find(snapshot, id);
    if (history == null) throw _noMedicationPlan();
    final state = history.state;
    final plan = state.plan;
    final now = writer.now();
    final at = medicationCutoff(args['at'] as String?, plan.zone, now);
    final usage = history.usageBefore(at);
    var schedule = const MedicationSchedule(
      [],
      null,
      null,
      0,
      callBeforeCutoff: false,
    );
    try {
      schedule = previewMedication(
        plan,
        usage: usage,
        now: at,
        cutoff: at,
      ).schedule;
    } on MedicationProblem catch (error) {
      if (error != MedicationProblem.noDose) rethrow;
    }
    if (state.ended) {
      // The stored plan still describes the full supply; an ended plan has no
      // doses after its last kept one and no call.
      final end = state.last;
      schedule = MedicationSchedule(
        [
          for (final dose in schedule.doses)
            if (end != null && !dose.at.isAfter(end)) dose,
        ],
        end,
        null,
        0,
        callBeforeCutoff: false,
      );
    }
    return _medicationDescription(history, text, at, usage, schedule);
  }

  Json _medicationDescription(
    MedicationHistory history,
    MedicationText text,
    DateTime at,
    MedicationUsage usage,
    MedicationSchedule schedule,
  ) {
    final state = history.state;
    final recorded = history.doseOverview(at, includeRecorded: false);
    return {
      'planId': state.id,
      'revision': state.revision,
      'calendar': history.calendar.toString(),
      'ended': state.ended,
      'at': at.toIso8601String(),
      'saveInput': {
        'planId': state.id,
        'expectedRevision': state.revision,
        'plan': medicationPlanJson(state.plan, history.calendar),
      },
      'summary': medicationSummaryJson(
        state.plan,
        schedule,
        text,
        stock: medicationStockAt(state.plan, usage),
      ),
      'hrefs': _medicationHrefs(history),
      'doseRecords': {
        'packs': [
          for (final MapEntry(key: pack, value: count)
              in recorded.packs.entries)
            {'pack': pack + 1, 'due': count.due, 'taken': count.taken},
        ],
        'missing': recorded.missing.map(eventJson).toList(),
        'more': recorded.more,
      },
      if (batch.journal.plannerCall(planId: state.id) case final pending?)
        'pendingWrite': {
          'effectiveAt': pending.result['effectiveAt'],
          'changeId': pending.changeId,
        },
    };
  }

  ToolFailure _plannerPending(PlannerCall pending) => ToolFailure(
    'medication_write_pending',
    'An earlier planner request for this plan is unfinished. Repeat it with this planId and effectiveAt to finish it, or undo its journal entry.',
    {
      'planId': pending.planId,
      'effectiveAt': pending.result['effectiveAt'],
      'changeId': pending.changeId,
    },
  );

  ToolFailure _noMedicationPlan() => const ToolFailure(
    'not_found',
    'No medication plan was found. Read a plan by its ID or an event href.',
  );

  List<String> _medicationHrefs(MedicationHistory? history) => [
    for (final record in history?.records ?? const <MedicationRecord>[])
      record.resource.href.toString(),
  ];

  String _plannerKey(Json args, bool end) {
    Object? canonical(Object? value) => switch (value) {
      Map() => {
        for (final key in (value.keys.cast<String>().toList()..sort()))
          key: canonical(value[key]),
      },
      List() => value.map(canonical).toList(),
      _ => value,
    };
    return sha256
        .convert(
          utf8.encode(
            jsonEncode(
              canonical({
                ...args,
                'planId': null,
                'effectiveAt': null,
                'dryRun': null,
                'end': end,
              }),
            ),
          ),
        )
        .toString();
  }

  Future<Json> _medicationWrite(
    Json args,
    EventWriter writer,
    CalendarSnapshot snapshot,
    MedicationText text, {
    bool end = false,
  }) async {
    final suppliedId = args['planId'] as String?;
    final expected = args['expectedRevision'] as int?;
    final dryRun = args['dryRun'] == true;
    final deleteWhole = args['deleteWhole'] == true;
    final effectiveAt = args['effectiveAt'] as String?;
    if (expected != null && suppliedId == null) {
      invalid('Supply the planId with expectedRevision.');
    }
    final id = suppliedId ?? randomCalendarUid();
    if (id.trim().isEmpty) invalid('Supply a non-empty planId.');
    final key = _plannerKey(args, end);
    final pending = batch.journal.plannerCall(planId: id);
    if (!dryRun && await app.hasMedicationIntent(id)) {
      throw const MedicationWritePending();
    }
    // An agent that lost the response repeats a create without the random id.
    if (!dryRun && suppliedId == null) {
      if (batch.journal.plannerCallForRequest(key) case final earlier?) {
        throw _plannerPending(earlier);
      }
    }
    if (!dryRun && pending != null && pending.key == key) {
      final originalAt = pending.result['effectiveAt'] as String;
      final planZone = resolveCalendarZone(
        pending.result['timeZone'] as String,
      )!;
      if (effectiveAt == null ||
          medicationCutoff(effectiveAt, planZone, writer.now()) !=
              DateTime.parse(originalAt)) {
        throw ToolFailure(
          'medication_write_pending',
          'Repeat the original request with this planId and effectiveAt to finish saving.',
          {'planId': id, 'effectiveAt': originalAt},
        );
      }
      return _resumeMedication(pending, writer);
    }
    // A different request would build on the half-written revision.
    if (!dryRun && pending != null) throw _plannerPending(pending);

    final history = MedicationHistory.find(snapshot, id);
    if (expected != null && history == null) throw _noMedicationPlan();
    if (history?.state.revision != expected) throw const ResourceConflict();
    if (end && history == null) throw _noMedicationPlan();

    final now = writer.now();
    final MedicationChange change;
    final Json? summary;
    final DateTime at;
    if (end) {
      final existing = history!;
      change = MedicationChange.end(
        existing,
        deleteWhole
            ? DateTime.utc(1)
            : medicationCutoff(effectiveAt, existing.state.plan.zone, now),
        deleteWhole: deleteWhole,
      );
      at = change.cutoff!;
      summary = null;
    } else {
      final input = (args['plan'] as Map).cast<String, Object?>();
      final calendar = _calendar(
        snapshot.calendars,
        input['calendar'] as String,
      );
      if (!calendar.writable) throw const UnsupportedEventEdit();
      final plan = medicationPlanInput(
        input,
        writer.zone,
        existingZone: history?.state.plan.zone,
      );
      at = medicationCutoff(effectiveAt, plan.zone, now);
      final cutoff = history == null ? null : at;
      final usage = cutoff == null
          ? const MedicationUsage()
          : history!.usageBefore(cutoff);
      final remaining = args['remainingUnits'] as num?;
      final preview = previewMedication(
        plan,
        usage: usage,
        now: history == null ? at : now,
        cutoff: cutoff,
        remainingUnits: remaining,
      );
      change = MedicationChange.save(
        plan,
        calendar.href,
        preview,
        text,
        id: id,
        history: history,
        cutoff: cutoff,
      );
      summary = medicationSummaryJson(
        plan,
        preview.schedule,
        text,
        stock: preview.stock,
      );
    }
    final result = {
      'planId': id,
      'revision': change.state.revision,
      'calendar': change.calendar.toString(),
      'ended': change.state.ended,
      'timeZone': change.state.plan.zone.name,
      'effectiveAt': at.toIso8601String(),
      'summary': ?summary,
      if (end) 'deletedWhole': deleteWhole,
    };
    if (dryRun) return {...result, 'dryRun': true};

    plannerFailureDetails = {
      'planId': id,
      'effectiveAt': result['effectiveAt'],
    };
    await _runMedicationWrite(
      writer,
      id,
      () => writer.saveMedication(
        change,
        journalIntent: (payload) =>
            batch.beginPlannerCall(key, id, payload, result),
      ),
    );
    return {
      ...result,
      'hrefs': _medicationHrefs(
        MedicationHistory.find(await writer.cache.snapshot(), id),
      ),
    };
  }

  Future<Json> _resumeMedication(
    PlannerCall pending,
    EventWriter writer,
  ) async {
    batch.resumePlannerCall(pending);
    final id = pending.planId;
    plannerFailureDetails = {
      'planId': id,
      'effectiveAt': pending.result['effectiveAt'],
    };
    await _runMedicationWrite(writer, id, () async {
      await _settlePlannerSteps(id, writer);
      await writer.resumeJournaledMedication(id, pending.payload);
      await _settlePlannerSteps(id, writer);
    });
    return {
      ...pending.result,
      'hrefs': _medicationHrefs(
        MedicationHistory.find(await writer.cache.snapshot(), id),
      ),
    };
  }

  Future<void> _settlePlannerSteps(String id, EventWriter writer) async {
    try {
      for (final step in batch.journal.pending(changeId: batch.id)) {
        await _settleStep(step);
      }
    } on Exception {
      throw await _plannerPartial(writer, id);
    }
  }

  Future<void> _runMedicationWrite(
    EventWriter writer,
    String id,
    Future<void> Function() write,
  ) async {
    try {
      await write();
      if (batch.journal.pending(changeId: batch.id).isNotEmpty) {
        throw await _plannerPartial(writer, id);
      }
      batch.journal.discardPlannerCall(batch.id);
    } on PartialCalendarWrite {
      rethrow;
    } on Exception {
      batch.journal.discardPlannerCall(batch.id);
      rethrow;
    }
  }

  Future<PartialCalendarWrite> _plannerPartial(
    EventWriter writer,
    String id,
  ) async => PartialCalendarWrite(
    planId: id,
    present: [
      for (final resource in (await writer.cache.snapshot()).resources)
        if (medicationIdIn(resource) == id) resource.href,
    ],
    unconfirmed: [
      for (final step in batch.journal.pending(changeId: batch.id)) step.href,
    ],
  );

  Future<File> _icsFile(String value, {required bool read}) async {
    final file = File(value);
    if (!path.isAbsolute(value) || !value.toLowerCase().endsWith('.ics')) {
      invalid('Supply an absolute path ending in .ics.');
    }
    if (read) {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file || stat.size == 0) {
        throw const ToolFailure('filesystem', 'Supply a non-empty .ics file.');
      }
      if (stat.size > maxCalendarBytes) throw const CalendarInputLimit();
    }
    return file;
  }

  Future<List<int>> _readIcs(String filename) async {
    final file = await _icsFile(filename, read: true);
    return readCalendarBytes(
      file.openRead(),
      maxCalendarBytes,
    ).timeout(const Duration(seconds: 10));
  }

  Future<List<int>> _icsInput(String? filename, String? inline) async {
    if ((filename == null) == (inline == null)) {
      invalid('Supply exactly one of path or ics.');
    }
    if (filename != null) return _readIcs(filename);
    final bytes = encodeIcalendar(inline!);
    if (bytes.length > maxCalendarBytes) throw const CalendarInputLimit();
    return bytes;
  }

  Future<Json> _calendarImport(Json args) async {
    final bytes = await _icsInput(
      args['path'] as String?,
      args['ics'] as String?,
    );
    return _withWriter((writer, calendars) async {
      final target = _calendar(calendars, args['calendar'] as String);
      final choice = switch (args['on_conflict']) {
        'update' => ImportChoice.update,
        'keep_both' => ImportChoice.keepBoth,
        _ => ImportChoice.skip,
      };
      final objects = importCalendarObjects(bytes);
      // A copied or overwritten dose series would no longer match its plan.
      final planUids = {
        for (final resource in (await writer.cache.snapshot()).resources)
          if (resource.calendar == target.href &&
              medicationIdIn(resource) != null)
            for (final root in resource.parse().calendars) ?eventUid(root),
      };
      final accepted = [
        for (final object in objects)
          if (!object
                  .components('VEVENT')
                  .any((event) => medicationIdOf(event) != null) &&
              !planUids.contains(eventUid(object)))
            object,
      ];
      final count = await writer.importObjects(
        target.href,
        accepted,
        chooseCollision: (_) async => choice,
        dropParticipants: args['drop_participants'] == true,
      );
      return {
        'imported': count,
        'skipped': objects.length - count,
        if (accepted.length < objects.length)
          'skippedPlanEvents': objects.length - accepted.length,
      };
    });
  }

  Future<Json> _calendarExport(Json args) => _withSnapshot((snapshot) async {
    final calendar = _calendar(
      snapshot.calendars.where((calendar) => calendar.available).toList(),
      args['calendar'] as String,
    );
    final items = snapshot.resources
        .where((entry) => entry.calendar == calendar.href)
        .toList();
    final data = calendarExport(items);
    final filename = args['path'] as String?;
    if (filename == null) return {'ics': data, 'resources': items.length};
    final file = await _icsFile(filename, read: false);
    await writeCalendarFile(file.path, encodeIcalendar(data), replace: false);
    return {'path': filename, 'resources': items.length};
  });

  Future<Json> _invitationRespond(Json args) async {
    final href = args['href'] as String?;
    final filename = args['path'] as String?;
    final inline = args['ics'] as String?;
    if ([href, filename, inline].nonNulls.length != 1) {
      invalid('Supply exactly one of href, path, or ics.');
    }
    if (href == null &&
        (args['recurrenceId'] != null || args['etag'] != null)) {
      invalid('Use invitationIndex when importing more than one invitation.');
    }
    final saveTo = args['save_to'] as String?;
    if (saveTo != null) await _icsFile(saveTo, read: false);
    final imported = href != null
        ? null
        : fileInvitations(
            IcalDocument.parse(
              decodeIcalendar(await _icsInput(filename, inline)),
            ),
          );
    final response = args['response'] as String;
    final action = response == 'keep_cancelled'
        ? InvitationAction.keepCancelled
        : InvitationAction.values.byName(response);
    return _withWriter((writer, calendars) async {
      MeetingInvitation message;
      if (imported != null) {
        final index = args['invitationIndex'] as int?;
        if (index == null && imported.length != 1 ||
            index != null && index >= imported.length) {
          throw ToolFailure(
            'invalid_input',
            'Choose an invitationIndex from the file.',
            {
              'invitations': [
                for (final (i, item) in imported.indexed)
                  {
                    'index': i,
                    'uid': item.uid,
                    'title': item.event.property('SUMMARY')?.text,
                  },
              ],
            },
          );
        }
        message = imported[index ?? 0];
      } else {
        if (args['etag'] == null) {
          invalid('Supply the event etag when responding by href.');
        }
        final resource = await _resource(
          writer.client,
          calendars,
          args,
          forWrite: true,
        );
        final event = await _occurrence(resource, calendars, args);
        message =
            MeetingInvitation.fromEvent(
              event,
              writer.addresses,
              local: writer.zone,
              includeAnswered: true,
            ) ??
            (throw const ToolFailure(
              'not_invited',
              'The event is not an invitation for this account.',
            ));
        if (args['recurrenceId'] != null) {
          message = message.atOccurrence(event, writer.zone);
        }
      }
      if (message.cancellation !=
          (action == InvitationAction.keepCancelled ||
              action == InvitationAction.remove)) {
        invalid(
          'Use keep_cancelled or remove for a cancellation, and accept, tentative, or decline for an invitation.',
        );
      }
      final recipient = message.recipient;
      if (recipient == null) {
        invalid('The meeting organizer has no valid mailbox.');
      }
      final existing =
          message.source?.resource ?? await writer.findInvitation(message);
      final invitee = args['identity'] as String?;
      var candidates = message.invitees(writer.addresses);
      if (candidates.isEmpty && message.cancellation && existing != null) {
        final root = existing.parse().calendars.single;
        candidates = MeetingInvitation(
          root,
          invitationMaster(root),
        ).invitees(writer.addresses);
      }
      final identity = invitee == null
          ? candidates.singleOrNull
          : candidates
                .where(
                  (candidate) =>
                      calendarAddress(candidate.rawValue)?.toLowerCase() ==
                      invitee.toLowerCase(),
                )
                .singleOrNull;
      if (identity == null) {
        throw ToolFailure(
          'identity_required',
          'Choose an identity invited to this meeting.',
          {
            'identities': candidates
                .map((candidate) => calendarAddress(candidate.rawValue))
                .toList(),
          },
        );
      }
      final target = args['calendar'] as String?;
      final calendar = target == null
          ? null
          : _calendar(calendars, target).href;
      if (existing == null &&
          calendar == null &&
          action != InvitationAction.decline) {
        invalid('Choose the destination calendar.');
      }
      if (existing != null &&
          calendar != null &&
          existing.calendar != calendar) {
        invalid('This invitation already belongs to a different calendar.');
      }
      final preferences = CalendarPreferences(await _prefs);
      final delivery = preferences.replyDelivery;
      final tracksReply =
          !message.cancellation &&
          (existing != null ||
              action != InvitationAction.decline ||
              delivery == ReplyDelivery.smtp);
      if (tracksReply) {
        batch.beginDelivery(recipient, {
          'path': ?filename,
          if (href == null && args.containsKey('invitationIndex'))
            'invitationIndex': args['invitationIndex'],
          'href': ?href,
          if (args.containsKey('recurrenceId'))
            'recurrenceId': args['recurrenceId'],
          if (calendar != null) 'calendar': calendar.toString(),
          'identity': calendarAddress(identity.rawValue),
          if (inline != null) 'originalIcsRequired': true,
        });
      }
      final InvitationWrite saved;
      try {
        saved = await writer.respond(
          message,
          action,
          identity,
          calendar,
          existing,
          preferences.defaultAlarms(
            allDay: message.event.property('DTSTART')?.rawValue.length == 8,
          ),
        );
      } catch (error) {
        if (tracksReply && batch.steps.isEmpty && canCompensate(error)) {
          batch.finishDelivery('draft');
        }
        rethrow;
      }
      final reply = saved.reply;
      if (reply == null) return {'delivery': 'none', 'response': response};
      if (saved.serverScheduled) {
        batch.finishDelivery('server');
        return {'delivery': 'server', 'response': response};
      }
      final subject =
          '${action.partstat}: ${message.event.property('SUMMARY')?.text ?? 'Calendar invitation'}';
      if (delivery == ReplyDelivery.smtp) {
        if (batch.steps.isNotEmpty) unawaited(notifyDesktop());
        try {
          final (:settings, :password) = await SmtpCredentials(
            app,
            _passwords,
          ).read(readOnly: true);
          await sendReply(
            settings,
            password,
            ReplyMail(
              sender: settings.sender,
              recipient: recipient,
              subject: subject,
              body: 'Calendar reply',
              reply: reply,
            ),
          );
          batch.finishDelivery('smtp');
          return {'delivery': 'smtp', 'response': action.name};
        } catch (error) {
          final uncertain = error is SmtpFailure && error.uncertain;
          batch.finishDelivery(uncertain ? 'uncertain' : 'draft');
          return {
            'delivery': uncertain ? 'uncertain' : 'failed',
            'response': action.name,
            'reply': reply,
            'recipient': recipient,
            'subject': subject,
          };
        }
      }
      if (tracksReply) batch.finishDelivery('draft');
      final Json savedFile = {};
      if (saveTo != null) {
        try {
          await writeCalendarFile(
            saveTo,
            encodeIcalendar(reply),
            replace: false,
          );
          savedFile['savedTo'] = saveTo;
        } on FileSystemException {
          savedFile['saveError'] =
              'Could not save the reply to a new .ics file.';
        }
      }
      return {
        ...savedFile,
        'delivery': 'draft',
        'preference': delivery.name,
        'response': action.name,
        'recipient': recipient,
        'subject': subject,
        'reply': reply,
        if (saved.serverFailure != null) 'serverFailure': saved.serverFailure,
      };
    }, lookupAddresses: true);
  }

  Future<Json> _syncNow() => _usingCache(
    (cache, dav) async => {'changed': await CalendarSync(cache, dav).run()},
  );

  Future<bool> _settleStep(ChangeStep step) async {
    switch (step.kind) {
      case ChangeKind.event:
        final dav = await _dav;
        final current = await dav.getResourceForWrite(step.calendar, step.href);
        final journal = batch.journal;
        if (journal.settle(step, current?.bytes, current?.etag)) return true;
        if (current == null) return false;
        final rewritten = await dav.scheduledAfter(step);
        return rewritten != null &&
            journal.settle(
              step,
              current.bytes,
              current.etag,
              scheduledAfter: rewritten,
            );
      case ChangeKind.calendar:
        try {
          final (info, etag) = await (await _dav).calendarRevision(step.href);
          return batch.journal.settle(
            step,
            calendarMetadata(info.name, info.color),
            etag,
          );
        } on DavFailure catch (error) {
          if (error.status != 404 && error.status != 410) rethrow;
          return batch.journal.settle(step, null, null);
        }
      case ChangeKind.visibility:
        final visible = await _visible(step.href, fresh: true);
        return batch.journal.settle(step, visibilityValue(visible), null);
    }
  }

  Future<Json> _changesList(Json args) async {
    for (final step in batch.journal.pending()) {
      try {
        await _settleStep(step);
      } on TimeoutException {
        break;
      } on http.ClientException {
        break;
      } on SocketException {
        break;
      } on Exception {
        continue;
      }
    }
    return {'changes': batch.journal.recent(args['limit'] as int? ?? 20)};
  }

  Future<Json> _undo(Json args) async {
    final id = args['changeId'] as String;
    for (final step in batch.journal.pending(changeId: id)) {
      if (!await _settleStep(step)) throw const ResourceConflict();
    }
    final original = batch.journal.steps(id);
    final delivery = batch.journal.delivery(id);
    final pendingPlan = batch.journal.plannerCall(changeId: id);
    if (pendingPlan != null &&
        await app.hasMedicationIntent(pendingPlan.planId)) {
      throw const MedicationWritePending();
    }
    if (original.isEmpty && delivery == null && pendingPlan == null) {
      throw const ToolFailure(
        'not_found',
        'No journal entry with that ID exists for this account.',
      );
    }
    final active = original.reversed
        .where((step) => step.reversedBy == null && step.state != 'rolled_back')
        .toList();
    if (active.isEmpty &&
        pendingPlan == null &&
        (delivery == null || delivery.acknowledged)) {
      throw const ToolFailure(
        'already_undone',
        'That change has already been undone or rolled back.',
      );
    }
    if (active.isNotEmpty) {
      await _usingCache((cache, dav) async {
        final calendars = await _discover(dav);
        final inverses = [
          for (final step in active) await _reverse(step, dav, calendars),
        ];
        await _invalidateReversedCalendars(cache, active);
        for (final (index, inverse) in inverses.indexed) {
          batch.reversing = active[index];
          await inverse();
        }
      });
    }
    if (delivery != null) batch.acknowledgeDelivery(id);
    if (pendingPlan != null) batch.journal.discardPlannerCall(id);
    return {
      'undone': id,
      'calendarRestored': active.isNotEmpty,
      if (delivery != null) 'invitationReply': delivery.undoNotice(),
    };
  }

  Future<Future<void> Function()> _reverse(
    ChangeStep step,
    JournaledDav dav,
    List<CalendarInfo> calendars,
  ) async {
    switch (step.kind) {
      case ChangeKind.event:
        if (!_calendar(calendars, step.calendar.toString()).writable) {
          throw const UnsupportedEventEdit();
        }
        final current = await dav.getResourceForWrite(step.calendar, step.href);
        if (!isCurrentResource(current, step)) throw const ResourceConflict();
        return () => dav.restoreResource(step, current);
      case ChangeKind.calendar:
        final current = await dav.verifyCalendar(step);
        return () => dav.restoreCalendar(step, current);
      case ChangeKind.visibility:
        _calendar(calendars, step.calendar.toString());
        final expected = decodeVisibility(step.after!);
        if (await _visible(step.href, fresh: true) != expected) {
          throw const ResourceConflict();
        }
        return () =>
            _setVisibility(step.href, expected, decodeVisibility(step.before!));
    }
  }

  Future<void> _invalidateReversedCalendars(
    CalendarCache cache,
    List<ChangeStep> steps,
  ) async {
    // A delta can omit an event created and removed since the last sync.
    for (final calendar in {
      for (final step in steps)
        if (step.kind == ChangeKind.event) step.calendar,
    }) {
      await cache.apply(calendar, null, {});
    }
  }

  Future<List<String>?> rollback() async {
    final active = batch.steps.reversed
        .where((step) => step.state == 'applied')
        .toList();
    if (active.isEmpty || batch.delivery != null) return null;
    final conflicts = <String>[];
    batch.rollingBack = true;
    try {
      await _usingCache((cache, dav) async {
        final calendars = await _discover(dav);
        await _invalidateReversedCalendars(cache, active);
        for (final step in active) {
          try {
            final inverse = await _reverse(step, dav, calendars);
            batch.reversing = step;
            await inverse();
          } catch (_) {
            conflicts.add(step.href.toString());
          }
        }
      });
    } catch (_) {
      conflicts.addAll(active.map((step) => step.href.toString()));
    }
    return conflicts;
  }

  Future<Json> reportStep(ChangeStep step, {required bool checkCurrent}) async {
    if (!checkCurrent ||
        step.kind != ChangeKind.event ||
        step.state == 'rolled_back') {
      return step.summary();
    }
    try {
      final current = await (await _dav).getResource(step.calendar, step.href);
      return {
        ...step.summary(),
        'present': current != null,
        if (current != null) 'currentEtag': current.etag,
      };
    } catch (_) {
      return {...step.summary(), 'present': null};
    }
  }
}
