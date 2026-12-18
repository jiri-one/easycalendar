import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'calendar_zones.dart';
import 'event_edit.dart';
import 'event_index.dart' show hiddenAsCancelled;
import 'icalendar.dart';
import 'medication_metadata.dart';
import 'invitation.dart' show MeetingInvitation, calendarAddress, eventSequence;
import 'recurrence.dart';

class EventPatch {
  const EventPatch(this.before, this.after, {this.dropDetached = const {}});

  final EventDraft before;
  final EventDraft after;
  final Set<String> dropDetached;

  bool get startChanged =>
      before.times.start != after.times.start || typeChanged;
  bool get endChanged => before.times.end != after.times.end || typeChanged;
  bool get typeChanged => before.times.allDay != after.times.allDay;
  bool get ruleChanged => before.rule != after.rule;
  bool get kindChanged => before.kind != after.kind;
  bool get birthYearChanged => before.birthYear != after.birthYear;
  // A birthday's kind and year belong to the whole series.
  bool get seriesOnly => kindChanged || birthYearChanged;
  bool get hasChanges =>
      names.isNotEmpty || alarmsChanged || before.calendar != after.calendar;

  Set<String> get names => {
    if (before.title != after.title) 'SUMMARY',
    if (before.location != after.location) 'LOCATION',
    if (before.notes != after.notes) 'DESCRIPTION',
    if (startChanged) 'DTSTART',
    if (endChanged) ...['DTEND', 'DURATION'],
    if (ruleChanged) 'RRULE',
    if (kindChanged) 'CATEGORIES',
    if (birthYearChanged) birthYearProperty,
  };

  Set<EditScope> get scopes => {
    if (!seriesOnly &&
        !ruleChanged &&
        !typeChanged &&
        before.calendar == after.calendar)
      EditScope.only,
    if (!seriesOnly && !typeChanged) EditScope.following,
    EditScope.all,
  };

  bool get alarmsChanged =>
      before.alarms.any((alarm) => !after.alarms.contains(alarm)) ||
      after.alarms.any((alarm) => !before.alarms.contains(alarm));

  List<IcalComponent> get removedAlarms => [
    for (final alarm in before.alarms)
      if (!after.alarms.contains(alarm)) ?alarm.original,
  ];

  IcalComponent apply(
    IcalComponent node,
    EventTimes times,
    tz.Location local, {
    bool exactTimes = false,
    CalendarZones? zones,
  }) {
    final names = this.names;
    // Categories may span several properties, and the birthday edit keeps the others.
    if (names.any(
      (name) => name != 'CATEGORIES' && node.properties(name).length > 1,
    )) {
      throw const UnsupportedEventEdit();
    }
    for (final (name, text) in [
      ('SUMMARY', after.title),
      ('LOCATION', after.location),
      ('DESCRIPTION', after.notes),
    ]) {
      if (names.contains(name)) {
        node = _settingText(node, name, escapeIcalText(text));
      }
    }
    if (names.contains('DESCRIPTION')) {
      // Thunderbird and Outlook prefer this HTML copy, so a stale one would hide the edit.
      node = node.withChildren([
        for (final child in node.children)
          if (child is! IcalProperty || child.name != 'X-ALT-DESC') child,
      ]);
    }
    if (startChanged || exactTimes) node = _start(node, times);
    if (endChanged ||
        exactTimes ||
        (startChanged && node.property('DURATION') != null)) {
      node = _end(node, times, local, zones: zones);
    }
    if (ruleChanged) node = node.setting('RRULE', after.rule);
    node = _birthday(node);
    if (alarmsChanged) {
      final original = before.alarms
          .map((alarm) => alarm.original)
          .nonNulls
          .toList();
      final alarms = node.components('VALARM').toList();
      final title = node.property('SUMMARY')?.text ?? after.title;
      final remove = _matchAlarms(original, removedAlarms, alarms);
      node = node.withChildren([
        for (final child in node.children)
          if (!remove.contains(child)) child,
        for (final alarm in after.alarms)
          if (alarm.original == null && !before.alarms.contains(alarm))
            alarm.component(title),
      ]);
    }
    return node;
  }

  IcalComponent _birthday(IcalComponent node) {
    if (kindChanged) {
      node = _withBirthday(node, after.kind == EventKind.birthday);
    }
    if (birthYearChanged) {
      node = node.setting(birthYearProperty, after.birthYear?.toString());
    }
    return node;
  }

  bool overlappingAlarms(IcalComponent node) {
    final beforeCounts = <String, int>{};
    final currentCounts = <String, int>{};
    for (final alarm in before.alarms) {
      if (alarm.original case final original?) {
        beforeCounts.update(
          original.serialize(),
          (count) => count + 1,
          ifAbsent: () => 1,
        );
      }
    }
    for (final alarm in node.components('VALARM')) {
      currentCounts.update(
        alarm.serialize(),
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    return before.alarms.any((alarm) {
      if (alarm.original == null || after.alarms.contains(alarm)) return false;
      final raw = alarm.original!.serialize();
      return (currentCounts[raw] ?? 0) < beforeCounts[raw]!;
    });
  }
}

IcalComponent _withBirthday(IcalComponent node, bool birthday) {
  if ((eventKindOf(node) == EventKind.birthday) == birthday) return node;
  if (birthday) {
    return node.adding([
      IcalProperty.value(
        'CATEGORIES',
        birthdayCategory,
        ending: node.lineEnding,
      ),
    ]);
  }
  return node.withChildren([
    for (final child in node.children)
      if (child is IcalProperty && child.name == 'CATEGORIES')
        ?_withoutBirthday(child)
      else
        child,
  ]);
}

IcalProperty? _withoutBirthday(IcalProperty categories) {
  final values = icalTextList(categories.rawValue);
  final kept = values.where((value) => !isBirthdayCategory(value)).toList();
  if (kept.length == values.length) return categories;
  return kept.isEmpty
      ? null
      : categories.withRawValue(kept.map(escapeIcalText).join(','));
}

IcalComponent _settingText(IcalComponent node, String name, String value) {
  final current = node.property(name);
  final header = current?.parameter('ALTREP') == null
      ? null
      : [
          name,
          for (final parameter in current!.parameters)
            if (parameter.name != 'ALTREP')
              '${parameter.name}=${parameter.rawValue}',
        ].join(';');
  return node.setting(name, value, header: header);
}

String? _alarmId(IcalComponent alarm) =>
    (alarm.property('UID') ?? alarm.property('X-WR-ALARMUID'))?.rawValue;

String? _trigger(IcalComponent alarm) => switch (alarm.property('TRIGGER')) {
  final trigger? => '${trigger.header}:${trigger.rawValue}',
  null => null,
};

// A copy changed to another time elsewhere is no longer the reminder being removed.
Set<IcalComponent> _sameAlarms(
  List<IcalComponent> removed,
  Iterable<IcalComponent> current,
) {
  final keys = {
    for (final alarm in removed)
      if (_alarmId(alarm) case final id?) (id, _trigger(alarm)),
  };
  final raw = {for (final alarm in removed) alarm.serialize()};
  return {
    for (final node in current)
      if (raw.contains(node.serialize()) ||
          keys.contains((_alarmId(node), _trigger(node))))
        node,
  };
}

void _confirmDetached(EventPatch patch, Iterable<IcalComponent> detached) {
  final found = {for (final node in detached) node.serialize()};
  final confirmed = patch.dropDetached;
  if (found.isNotEmpty &&
      (found.length != confirmed.length || !confirmed.containsAll(found))) {
    throw DetachedOccurrences(found);
  }
}

Set<IcalComponent> _matchAlarms(
  List<IcalComponent> original,
  List<IcalComponent> removed,
  List<IcalComponent> current,
) {
  final unused = current.toSet();
  final matches = <IcalComponent, IcalComponent>{};
  for (final alarm in original) {
    final counterpart = unused
        .where((node) => node.serialize() == alarm.serialize())
        .firstOrNull;
    if (counterpart != null) {
      matches[alarm] = counterpart;
      unused.remove(counterpart);
    }
  }
  for (final alarm in removed.where((alarm) => !matches.containsKey(alarm))) {
    final uid = _alarmId(alarm);
    final candidates = unused
        .where((node) => uid != null && _alarmId(node) == uid)
        .toList();
    final absent =
        candidates.isEmpty &&
        uid != null &&
        unused.every((node) => _alarmId(node) != null);
    if (candidates.length == 1) {
      matches[alarm] = candidates.single;
      unused.remove(candidates.single);
    } else if (!absent &&
        unused.length == 1 &&
        original.where((node) => !matches.containsKey(node)).length == 1) {
      matches[alarm] = unused.single;
      unused.clear();
    } else if (!absent && unused.isNotEmpty) {
      throw const UnsupportedEventEdit();
    }
  }
  return removed.map((alarm) => matches[alarm]).nonNulls.toSet();
}

IcalComponent newCalendarEvent(
  EventDraft draft,
  String uid,
  DateTime now,
  tz.Location local,
) {
  if (!draft.times.valid ||
      draft.kind == EventKind.medication &&
          (draft.medication == null || draft.times.allDay)) {
    throw const UnsupportedEventEdit();
  }
  final stamp = icalDateValue(now.toUtc(), utc: true);
  final started = _start(
    IcalComponent.create('VEVENT', [
      IcalProperty.value('UID', uid),
      IcalProperty.value('DTSTAMP', stamp),
      IcalProperty.value('CREATED', stamp),
      IcalProperty.value('LAST-MODIFIED', stamp),
      IcalProperty.value('SUMMARY', escapeIcalText(draft.title)),
      if (draft.location.isNotEmpty)
        IcalProperty.value('LOCATION', escapeIcalText(draft.location)),
      if (draft.notes.isNotEmpty)
        IcalProperty.value('DESCRIPTION', escapeIcalText(draft.notes)),
      if (draft.rule case final rule?) IcalProperty.value('RRULE', rule),
      if (draft.kind == EventKind.birthday) ...[
        IcalProperty.value('CATEGORIES', birthdayCategory),
        if (draft.birthYear case final year?)
          IcalProperty.value(birthYearProperty, '$year'),
      ],
      if (draft.medication case final medication?) ...[
        IcalProperty.value('CATEGORIES', medicationCategory),
        IcalProperty.value(medicationIdProperty, escapeIcalText(medication.id)),
        IcalProperty.value(
          medicationPlanProperty,
          escapeIcalText(medication.encode()),
        ),
        IcalProperty.value(
          medicationDoseProperty,
          escapeIcalText(draft.dose?.encode() ?? medicationCallMarker),
        ),
        IcalProperty.value('TRANSP', 'TRANSPARENT'),
        IcalProperty.value(
          'DURATION',
          icalDuration(draft.times.end.difference(draft.times.start)),
        ),
      ],
      for (final alarm in draft.alarms) alarm.component(draft.title),
    ]),
    draft.times,
  );
  final event = draft.medication == null
      ? _end(started, draft.times, local)
      : started;
  return withEventZone(
    IcalComponent.create('VCALENDAR', [
      IcalProperty.value('VERSION', '2.0'),
      IcalProperty.value('PRODID', '-//EasyCalendar//CalDAV Calendar//EN'),
      event,
    ]),
    draft.times,
    local,
  );
}

IcalComponent _start(IcalComponent node, EventTimes times) => node.setting(
  'DTSTART',
  times.value(times.start),
  header: times.header('DTSTART', node.property('DTSTART')),
);

IcalComponent _end(
  IcalComponent node,
  EventTimes times,
  tz.Location local, {
  CalendarZones? zones,
}) {
  if (!times.valid) throw const UnsupportedEventEdit();
  final zone =
      zoneFor(
        times.tzid,
        local: local,
        utc: times.utc,
        zones: zones,
        fallback: times.zones,
      ) ??
      local;
  final start = IcalDate(times.start, zone, allDay: times.allDay);
  final end = IcalDate(times.end, zone, allDay: times.allDay);
  if (end.instant()!.isBefore(start.instant()!)) {
    throw const UnsupportedEventEdit();
  }
  final explicit = node.property('DTEND');
  final duration = node.property('DURATION');
  if (duration != null && explicit == null) {
    final original = IcalDuration.parse(duration.rawValue);
    if (original.end(start) == end.instant() &&
        (!times.allDay || original.elapsed == Duration.zero)) {
      return node;
    }
    final elapsed = end.instant()!.difference(start.instant()!);
    if (elapsed > Duration.zero) {
      return node.setting(
        'DURATION',
        icalDuration(elapsed, allDay: times.allDay, elapsed: true),
      );
    }
    return node.setting('DURATION', null);
  }
  var format = times;
  var endWall = times.end;
  if (explicit != null && !times.allDay && explicit.rawValue.length > 8) {
    final zoneId = explicit.parameter('TZID');
    final utc = explicit.rawValue.endsWith('Z');
    final target = zoneFor(
      zoneId,
      local: local,
      utc: utc,
      zones: zones,
      fallback: times.zones,
    );
    if (target == null) throw const UnsupportedEventEdit();
    endWall = wallIn(end.instant()!, target);
    format = EventTimes(
      times.start,
      endWall,
      allDay: false,
      tzid: zoneId,
      utc: utc,
    );
  }
  if (!times.allDay && start.instant() == end.instant() && explicit == null) {
    return node;
  }
  return node.setting(
    'DTEND',
    format.value(endWall),
    header: format.header('DTEND', explicit),
  );
}

IcalComponent _stamp(
  IcalComponent node,
  DateTime now, {
  bool timing = false,
  bool created = false,
}) {
  final stamp = icalDateValue(now.toUtc(), utc: true);
  node = node.setting('DTSTAMP', stamp).setting('LAST-MODIFIED', stamp);
  if (timing) {
    node = node.setting('SEQUENCE', '${eventSequence(node) + 1}');
  }
  return created ? node.setting('CREATED', stamp) : node;
}

class EventResource {
  EventResource(
    CalendarResource resource,
    EventSource source,
    this.local, {
    this.addresses = const {},
  }) : _resource = resource,
       document = resource.parse(),
       anchor = source.anchor {
    if (!document.wellFormed ||
        source.uid == null ||
        resource.href != source.resource.href) {
      throw const UnsupportedEventEdit();
    }
    root = document.calendars.single;
    _zones = CalendarZones(root);
    final events = root.components('VEVENT').toList();
    if (events.isEmpty ||
        events.any((event) => event.property('UID')?.rawValue != source.uid)) {
      throw const ResourceConflict();
    }
    final masters = events
        .where((node) => node.property('RECURRENCE-ID') == null)
        .toList();
    if (masters.length != 1) throw const UnsupportedEventEdit();
    master = masters.single;
    final ids = <DateTime>{};
    overrides = [
      for (final node in events)
        if (_zones.recurrence(node, local) case final id?) (id, node),
    ];
    if (overrides.any((item) => !ids.add(item.$1))) {
      throw const UnsupportedEventEdit();
    }
    occurrence = overrides.where((item) => item.$1 == anchor).firstOrNull?.$2;
    if (source.component != source.master &&
        source.component.property('RECURRENCE-ID')?.parameter('RANGE') !=
            null) {
      throw const UnsupportedEventEdit();
    }
    final start = master.property('DTSTART');
    if (start == null ||
        master.properties('DTSTART').length != 1 ||
        master.properties('UID').length != 1) {
      throw const UnsupportedEventEdit();
    }
    date = _zones.date(start, local);
  }

  final CalendarResource _resource;
  final IcalDocument document;
  final DateTime anchor;
  final tz.Location local;
  final Set<String> addresses;
  late final IcalComponent root;
  late final CalendarZones _zones;
  late final IcalComponent master;
  late final IcalComponent? occurrence;
  late final List<(DateTime, IcalComponent)> overrides;
  late final IcalDate date;

  IcalComponent _stampEvent(
    IcalComponent node,
    DateTime now, {
    bool timing = false,
    bool created = false,
  }) {
    final organizer =
        node.property('ORGANIZER') ?? master.property('ORGANIZER');
    final owner =
        organizer == null ||
        addresses.contains(calendarAddress(organizer.rawValue)?.toLowerCase());
    return _stamp(node, now, timing: timing && owner, created: created);
  }

  bool get _recurring =>
      overrides.isNotEmpty ||
      master.property('RRULE') != null ||
      master.property('RDATE') != null;

  static const _doseTimes = ['DTSTART', 'DTEND', 'DURATION'];
  static const _doseSchedule = [..._doseTimes, 'RRULE', 'RDATE', 'EXDATE'];

  IcalComponent get _doseTarget => occurrence ?? master;

  bool get _doseCancelled =>
      (_doseTarget.property('STATUS') ?? master.property('STATUS'))?.rawValue
          .toUpperCase() ==
      'CANCELLED';

  bool get _occurrencePresent =>
      occurrence != null ||
      _produces(master, anchor) &&
          !_zones.lists(master.properties('EXDATE'), anchor, local);

  IcalProperty? get _doseRecord => _recurring && occurrence == null
      ? null
      : _doseTarget.property(medicationTakenProperty);

  bool medicationDoseConflicts(EventResource latest, {bool undo = false}) {
    if (_recurring != latest._recurring ||
        _properties(master, _doseSchedule) !=
            latest._properties(latest.master, _doseSchedule) ||
        _occurrencePresent != latest._occurrencePresent ||
        _doseCancelled != latest._doseCancelled ||
        _doseStart(_doseTarget, anchor) !=
            latest._doseStart(latest._doseTarget, anchor) ||
        _doseRecord?.rawValue != latest._doseRecord?.rawValue) {
      return true;
    }
    final before = _recurring ? occurrence : master;
    final after = latest._recurring ? latest.occurrence : latest.master;
    if (undo) {
      return (before == null ? null : _doseContents(before, alarms: true)) !=
          (after == null ? null : _doseContents(after, alarms: true));
    }
    return before != null &&
        after != null &&
        _properties(before, _doseTimes.skip(1)) !=
            latest._properties(after, _doseTimes.skip(1));
  }

  void checkMedicationMove(EventPatch patch, DateTime now) {
    if (!patch.startChanged ||
        _doseRecord == null ||
        !isMedicationDose(master)) {
      return;
    }
    final plan = MedicationState.read(master)?.plan;
    final times = patch.after.times;
    final zone = times.location(local);
    if (plan == null || zone == null) return;
    final start = IcalDate(times.start, zone, allDay: times.allDay).instant();
    if (start != null && _afterToday(start, now, plan.zone)) {
      throw TakenDoseMove(plainDoseTitle(_doseTitle?.text ?? ''));
    }
  }

  static bool _afterToday(DateTime start, DateTime now, tz.Location zone) =>
      dayOf(wallIn(start, zone)).isAfter(dayOf(wallIn(now, zone)));

  IcalProperty? get _doseTitle =>
      _doseTarget.property('SUMMARY') ?? master.property('SUMMARY');

  String setMedicationDoseTaken(bool taken, DateTime now) {
    final plan = MedicationState.read(master)?.plan;
    if (plan == null ||
        !isMedicationDose(master) ||
        date.allDay ||
        _doseCancelled) {
      throw MedicationDoseProblem.notDose;
    }
    _checkRanges();
    if (!_occurrencePresent) throw const ResourceConflict();
    if (taken && _afterToday(_doseStart(_doseTarget, anchor), now, plan.zone)) {
      throw MedicationDoseProblem.futureDay;
    }
    if (!taken && _doseRecord == null) return document.serialize();

    final node = !_recurring ? master : occurrence ?? _doseOverrideTemplate();
    final title = _doseTitle;
    final rawTitle = title?.rawValue ?? '';
    if (taken) {
      var marked = _withoutDoseAlarms(node);
      if (_doseRecord == null) {
        marked = marked.setting(
          medicationTakenProperty,
          icalDateValue(now.toUtc(), utc: true),
        );
      }
      if (!rawTitle.startsWith(doseTitlePrefix)) {
        marked = marked.setting(
          'SUMMARY',
          '$doseTitlePrefix$rawTitle',
          header: title?.header,
        );
      }
      return _replaceDose(marked);
    }
    var unmarked = node.withChildren([
      for (final child in node.children)
        if (child is! IcalProperty || child.name != medicationTakenProperty)
          child,
    ]);
    if (rawTitle.startsWith(doseTitlePrefix)) {
      final plain = plainDoseTitle(rawTitle);
      unmarked = unmarked.setting(
        'SUMMARY',
        plain.isEmpty && _recurring && master.property('SUMMARY') == null
            ? null
            : plain,
      );
    }
    if (_recurring) {
      if (_produces(master, anchor) &&
          !_zones.lists(master.properties('EXDATE'), anchor, local) &&
          _doseContents(unmarked) == _doseContents(_doseOverrideTemplate())) {
        return _replaceDose(null);
      }
      unmarked = _withoutDoseAlarms(unmarked)
          .adding(master.components('VALARM'));
    } else if (unmarked.components('VALARM').isEmpty) {
      final text = unmarked.property('SUMMARY')?.text ?? '';
      final at = wallIn(anchor, plan.zone);
      final alarms = plan.doseAlarms(
        MedicationDetail.read(master)!.pack,
        at.hour * 60 + at.minute,
      );
      unmarked = unmarked.adding([
        if (alarms.atDose)
          const EventAlarm.before(Duration.zero).component(text),
        if (alarms.evening case final offset?)
          EventAlarm.before(offset, evening: true).component(text),
      ]);
    }
    return _replaceDose(unmarked);
  }

  String restoreMedicationDose(EventResource before) {
    final prior = _recurring ? before.occurrence : before.master;
    final current = _recurring ? occurrence : master;
    if (prior == null || current == null) return _replaceDose(prior);
    return _replaceDose(
      prior.withChildren([
        for (final child in prior.children)
          if (!_doseMetadata(child)) child,
        ...current.children.where(_doseMetadata),
      ]),
    );
  }

  DateTime _doseStart(IcalComponent node, DateTime id) {
    if (node.property('DTSTART') case final start?
        when !identical(node, master)) {
      return _zones.date(start, local).instant()!;
    }
    return id;
  }

  IcalComponent _doseOverrideTemplate() {
    final times = _timesAt(_pivot, useRdate: true);
    final node = _anchorProperty(_withoutRecurrence(master), 'RECURRENCE-ID');
    return _end(_start(node, times), times, local, zones: _zones);
  }

  static IcalComponent _withoutDoseAlarms(IcalComponent node) =>
      node.withChildren([
        for (final child in node.children)
          if (child is! IcalComponent || child.name != 'VALARM') child,
      ]);

  // A plan rewrite can refresh the master's metadata while keeping its past overrides.
  static bool _doseMetadata(IcalNode child) =>
      child is IcalProperty &&
      (const {
            'DTSTAMP',
            'LAST-MODIFIED',
            'SEQUENCE',
            medicationPlanProperty,
            medicationWriteProperty,
            'X-MOZ-LASTACK',
            'X-MOZ-GENERATION',
          }.contains(child.name) ||
          child.name.startsWith('X-MOZ-SNOOZE-TIME'));

  static String _doseContents(IcalComponent node, {bool alarms = false}) {
    final parts = [
      for (final child in (alarms ? node : _withoutDoseAlarms(node)).children)
        if (!_doseMetadata(child))
          switch (child) {
            IcalProperty(:final header, :final rawValue) => '$header:$rawValue',
            _ => child.serialize(),
          },
    ]..sort();
    return parts.join('\u0000');
  }

  String _replaceDose(IcalComponent? node) {
    final existing = _recurring ? occurrence : master;
    return _serialize(
      root.withChildren([
        for (final child in root.children)
          if (identical(child, existing)) ?node else child,
        if (existing == null) ?node,
      ]),
    );
  }

  ({String title, DateTime start})? latestMedicationRecord(DateTime cutoff) {
    if (!isMedicationDose(master)) return null;
    ({String title, DateTime start})? latest;
    for (final (id, node)
        in _recurring ? overrides : [(date.instant()!, master)]) {
      final status = node.property('STATUS') ?? master.property('STATUS');
      if (node.property(medicationTakenProperty) == null ||
          status?.rawValue.toUpperCase() == 'CANCELLED') {
        continue;
      }
      final at = _doseStart(node, id);
      if (!at.isBefore(cutoff) &&
          (latest == null || at.isAfter(latest.start))) {
        final title = node.property('SUMMARY') ?? master.property('SUMMARY');
        latest = (title: plainDoseTitle(title?.text ?? ''), start: at);
      }
    }
    return latest;
  }

  void checkMedicationCutoff(DateTime cutoff) {
    if (latestMedicationRecord(cutoff) case final dose?) {
      throw TakenDoseAtCutoff(dose.title, wallIn(dose.start, local));
    }
  }

  String? endMedicationAt(DateTime now, {String? plan}) {
    _checkRanges();
    checkMedicationCutoff(anchor);
    final start = date.instant()!;
    final zoneId = master.property('DTSTART')?.parameter('TZID');
    if (date.allDay ||
        master.properties('RRULE').length > 1 ||
        zoneId != null && _zones.resolve(zoneId) == null) {
      throw const UnsupportedEventEdit();
    }
    final movedEarlier = <(DateTime, IcalComponent)>[];
    final movedLater = <(DateTime, IcalComponent)>[];
    for (final (id, node) in overrides) {
      final moved = node.property('DTSTART');
      if (moved == null) continue;
      final actual = _zones.date(moved, local).instant()!;
      if (actual.isBefore(anchor) && !id.isBefore(anchor)) {
        movedEarlier.add((id, node));
      } else if (!actual.isBefore(anchor) && id.isBefore(anchor)) {
        movedLater.add((id, node));
      }
    }
    final rule = master.property('RRULE');
    final pivots = [
      if (!start.isBefore(anchor)) start,
      if (rule != null)
        ?EventRule.parse(
          rule.rawValue,
          date,
        ).starts(date, anchor, DateTime.utc(10000)).firstOrNull?.instant(),
      for (final (rdate, _, _) in _rdates)
        if (rdate.instant() case final at? when !at.isBefore(anchor)) at,
      for (final (id, _) in overrides)
        if (!id.isBefore(anchor)) id,
    ]..sort();
    final pivot = pivots.firstOrNull;
    final affectsFuture = pivot != null || movedLater.isNotEmpty;
    if (affectsFuture &&
        [
          master,
          ..._futureOverrides,
          for (final (_, node) in movedLater) node,
        ].any(
          (node) =>
              node.property('ORGANIZER') != null ||
              node.property('ATTENDEE') != null,
        )) {
      throw const UnsupportedEventEdit();
    }
    var raw = pivot == null
        ? document.serialize()
        : EventResource(
            _resource,
            EventSource(_resource, master, master, pivot),
            local,
            addresses: addresses,
          )._following(null, now, null, null).original;
    if (movedEarlier.isNotEmpty || movedLater.isNotEmpty) {
      raw = _retainMedicationMoves(raw, movedEarlier, movedLater, now);
    }
    if (plan == null || raw == null) return raw;
    final current = IcalDocument.parse(raw);
    final calendar = current.calendars.single;
    return current
        .replacing(
          calendar,
          calendar.withChildren([
            for (final child in calendar.children)
              if (child is IcalComponent &&
                  child.name == 'VEVENT' &&
                  child.property('RECURRENCE-ID') == null)
                child.setting(medicationPlanProperty, escapeIcalText(plan))
              else
                child,
          ]),
        )
        .serialize();
  }

  String _retainMedicationMoves(
    String? raw,
    List<(DateTime, IcalComponent)> earlier,
    List<(DateTime, IcalComponent)> later,
    DateTime now,
  ) {
    final current = raw == null ? document : IcalDocument.parse(raw);
    final calendar = current.calendars.single;
    final head = calendar
        .components('VEVENT')
        .singleWhere((node) => node.property('RECURRENCE-ID') == null);
    final removed = {for (final (id, _) in later) id};
    final preserved = {for (final (id, _) in earlier) id};
    IcalProperty copyDate(String name, IcalComponent exception) {
      final prop = exception.property('RECURRENCE-ID')!;
      final timing = prop.header.substring('RECURRENCE-ID'.length);
      return IcalProperty.value('$name$timing', prop.rawValue);
    }

    var updated = head;
    if (raw == null) {
      updated = head
          .setting('RRULE', null)
          .setting('RDATE', null)
          .setting('EXDATE', null);
      if (!preserved.contains(date.instant())) {
        final start = head.property('DTSTART')!;
        updated = updated.adding([
          IcalProperty.value(
            'EXDATE${start.header.substring('DTSTART'.length)}',
            start.rawValue,
          ),
        ]);
      }
    }
    updated = _stampEvent(
      updated.adding([
        for (final (_, node) in earlier) copyDate('RDATE', node),
        for (final (_, node) in later) copyDate('EXDATE', node),
      ]),
      now,
      timing: true,
    );
    return current
        .replacing(
          calendar,
          calendar.withChildren([
            for (final child in calendar.children)
              if (identical(child, head))
                updated
              else if (child is! IcalComponent ||
                  child.name != 'VEVENT' ||
                  raw != null &&
                      !removed.contains(_zones.recurrence(child, local)))
                child,
            for (final (_, node) in earlier) node,
          ]),
        )
        .serialize();
  }

  IcalComponent _target(EditScope scope) =>
      scope == EditScope.only ? occurrence ?? master : master;

  bool get _startsSeries => anchor == date.instant() && _earlierRdates.isEmpty;

  late final _futureOverrides = {
    for (final (id, node) in overrides)
      if (!id.isBefore(anchor)) node,
  };

  static const _identity = ['DTSTART', 'RRULE', 'RDATE', 'EXDATE', 'EXRULE'];

  String _properties(IcalComponent node, Iterable<String> names) => names
      .map(
        (name) => node
            .properties(name)
            .map((property) => '${property.header}:${property.rawValue}')
            .join(),
      )
      .join('\u0000');

  bool conflicts(EventResource latest, EventPatch? patch, EditScope scope) {
    if (removesResource(patch, scope) || latest.removesResource(patch, scope)) {
      return document.serialize() != latest.document.serialize();
    }
    if (_recurring != latest._recurring) return true;
    if (scope != EditScope.all &&
        _properties(master, _identity) !=
            latest._properties(latest.master, _identity)) {
      return true;
    }
    final target = _target(scope);
    final current = latest._target(scope);
    if (scope == EditScope.only &&
        (occurrence == null) != (latest.occurrence == null)) {
      return true;
    }
    if (scope == EditScope.following &&
        (occurrence?.serialize() != latest.occurrence?.serialize() ||
            patch == null && _overrideContents != latest._overrideContents)) {
      return true;
    }
    if (patch == null) {
      return occurrence?.serialize() != latest.occurrence?.serialize();
    }
    final dependencies = {
      ...patch.names,
      if (patch.names.contains('DESCRIPTION')) 'X-ALT-DESC',
      if (scope == EditScope.only && occurrence == null) ...[
        'DTSTART',
        'DTEND',
        'DURATION',
      ],
      if (patch.startChanged || patch.endChanged) ...[
        'DTSTART',
        'DTEND',
        'DURATION',
      ],
      if (scope == EditScope.all && patch.startChanged) ..._identity,
    };
    if (scope == EditScope.only && occurrence != null) {
      for (final name in ['SUMMARY', 'LOCATION', 'DESCRIPTION']) {
        if (dependencies.contains(name) &&
            target.property(name) == null &&
            current.property(name) == null &&
            master.property(name)?.text != latest.master.property(name)?.text) {
          return true;
        }
      }
    }
    return _properties(target, dependencies) !=
            latest._properties(current, dependencies) ||
        patch.alarmsChanged && patch.overlappingAlarms(current);
  }

  bool removesResource(EventPatch? patch, EditScope scope) =>
      (scope == EditScope.all ||
          scope == EditScope.following && _startsSeries) &&
      (patch == null || patch.before.calendar != patch.after.calendar);

  String get _overrideContents =>
      _futureOverrides.map((node) => node.serialize()).join();

  String? endAfterOccurrence(DateTime now, {EventResource? baseline}) {
    final rules = master.properties('RRULE');
    if (!_recurring ||
        eventKindOf(master) != EventKind.event ||
        isMedicationDose(master) ||
        _doseCancelled ||
        rules.length > 1 ||
        root
            .components('VEVENT')
            .any(
              (node) =>
                  node.property('ORGANIZER') != null ||
                  node.property('ATTENDEE') != null,
            )) {
      throw const UnsupportedEventEdit();
    }
    try {
      _checkRanges();
      if (!_occurrencePresent) throw const ResourceConflict();
      final next = _nextAnchor();
      if (next == null) return null;
      final following = _at(next);
      if (baseline != null &&
          baseline._at(next).conflicts(following, null, EditScope.following)) {
        throw const ResourceConflict();
      }
      final raw =
          following.mutate(null, EditScope.following, now).original ??
          (throw const UnsupportedEventEdit());
      final ended = CalendarResource(
        calendar: _resource.calendar,
        href: _resource.href,
        etag: _resource.etag,
        raw: raw,
      );
      final check = EventResource(
        ended,
        EventSource(ended, master, master, anchor),
        local,
      );
      // The shared truncation can miss the boundary around a clock gap.
      if (!check._occurrencePresent || check._nextAnchor() != null) {
        throw const UnsupportedEventEdit();
      }
      return raw;
    } on FormatException {
      throw const UnsupportedEventEdit();
    }
  }

  EventResource _at(DateTime anchor) => EventResource(
    _resource,
    EventSource(_resource, master, master, anchor),
    local,
    addresses: addresses,
  );

  DateTime? _nextAnchor() {
    final excluded = {
      for (final property in master.properties('EXDATE'))
        for (final item in icalDateList(property))
          ?_zones.date(property, local, item.value).instant(),
    };
    final exact = {for (final (id, node) in overrides) id: node};
    DateTime? next;
    var hasFollowing = false;
    void consider(DateTime id) {
      if (!id.isAfter(anchor)) return;
      if (next == null || id.isBefore(next!)) next = id;
      hasFollowing |= switch (exact[id]) {
        final node? => !hiddenAsCancelled(node),
        null => !excluded.contains(id),
      };
    }

    final start = date.instant()!;
    if (!excluded.contains(start)) consider(start);
    for (final entry in _rdates) {
      consider(entry.$1.instant()!);
    }
    for (final (id, _) in overrides) {
      consider(id);
    }
    final property = master.property('RRULE');
    if (property == null) return hasFollowing ? next : null;
    final rule = EventRule.parse(property.rawValue, date);
    final limit = hasFollowing ? next! : DateTime.utc(10000);
    final latestOffset = date.allDay
        ? Duration.zero
        : date.zone.zones.fold(Duration.zero, (offset, period) {
            return period.offset > offset ? period.offset : offset;
          });
    for (final candidate in rule.starts(
      date,
      anchor.add(const Duration(seconds: 1)),
      limit,
    )) {
      consider(candidate.instant()!);
      // Through a clock gap, a later wall time may map to an earlier instant.
      if (hasFollowing &&
          !candidate.wall.subtract(latestOffset).isBefore(next!)) {
        break;
      }
    }
    return hasFollowing ? next : null;
  }

  ({String? original, String? next}) mutate(
    EventPatch? patch,
    EditScope scope,
    DateTime now, {
    String? newUid,
    EventResource? timingBaseline,
  }) {
    if (patch != null) checkMedicationMove(patch, now);
    final zoneId = _target(scope).property('DTSTART')?.parameter('TZID');
    if (zoneId != null &&
        _zones.resolve(zoneId) == null &&
        (scope != EditScope.all ||
            patch?.startChanged == true ||
            patch?.endChanged == true)) {
      throw const UnsupportedEventEdit();
    }
    if (scope == EditScope.all && patch == null) {
      _checkWholeObject();
      return (original: null, next: null);
    }
    final followsFromStart =
        scope == EditScope.following && patch != null && _startsSeries;
    if (scope == EditScope.all || followsFromStart) {
      if (followsFromStart) _checkRanges();
      if (patch!.typeChanged &&
          (overrides.isNotEmpty ||
              [
                'EXDATE',
                'RDATE',
                'EXRULE',
              ].any((name) => master.property(name) != null))) {
        throw const UnsupportedEventEdit();
      }
      if (patch.before.calendar != patch.after.calendar) _checkWholeObject();
      if (patch.startChanged && _recurring) _checkRanges();
      final base = timingBaseline ?? this;
      final times = base._seriesTimes(base.date, patch);
      final delta = times.start.difference(date.wall);
      var updated = _shiftDates(
        patch.apply(master, times, local, zones: _zones),
        delta,
        shiftUntil: !patch.ruleChanged,
        periodEndDelta: followsFromStart
            ? patch.after.times.end.difference(patch.before.times.end)
            : null,
      );
      if (!patch.ruleChanged && delta != Duration.zero) {
        updated = _shiftRule(updated, times.start, delta);
      }
      if (patch.startChanged || patch.ruleChanged) _validateRuleStart(updated);
      final removedAlarms = patch.removedAlarms;
      IcalComponent withSeriesChanges(IcalComponent child) {
        final drop = _sameAlarms(removedAlarms, child.components('VALARM'));
        return patch._birthday(
          drop.isEmpty
              ? child
              : child.withChildren([
                  for (final node in child.children)
                    if (!drop.contains(node)) node,
                ]),
        );
      }

      final shifted = [
        for (final child in root.children)
          if (identical(child, master))
            _stampEvent(
              updated,
              now,
              timing:
                  patch.startChanged || patch.endChanged || patch.ruleChanged,
            )
          else if (child is IcalComponent && child.name == 'VEVENT')
            if (followsFromStart &&
                identical(child, occurrence) &&
                !patch.ruleChanged)
              _stampEvent(
                _shiftDates(
                  patch.apply(child, patch.after.times, local, zones: _zones),
                  delta,
                ),
                now,
                timing: patch.startChanged || patch.endChanged,
              )
            else if (delta != Duration.zero)
              _stampEvent(
                _shiftOverride(withSeriesChanges(child), delta),
                now,
                timing: true,
              )
            else if (withSeriesChanges(child) case final changed
                when !identical(changed, child))
              _stampEvent(changed, now)
            else
              child
          else
            child,
      ];
      final detached = {
        if (patch.ruleChanged)
          for (final (i, child) in shifted.indexed)
            if (_detachedFrom(updated, child)) i,
      };
      _confirmDetached(patch, [
        for (final i in detached) root.children[i] as IcalComponent,
      ]);
      final result = root.withChildren([
        for (final (i, child) in shifted.indexed)
          if (!detached.contains(i)) child,
      ]);
      return (
        original: _serialize(
          patch.typeChanged ? withEventZone(result, times, local) : result,
        ),
        next: null,
      );
    }
    _checkRanges();
    _checkAnchor();
    if (scope == EditScope.only) {
      return (original: _only(patch, now, timingBaseline), next: null);
    }
    return _following(patch, now, newUid, timingBaseline);
  }

  String _serialize(IcalComponent changed) =>
      document.replacing(root, changed).serialize();

  void _checkWholeObject() {
    if (root.children.whereType<IcalComponent>().any(
      (node) => node.name != 'VEVENT' && node.name != 'VTIMEZONE',
    )) {
      throw const UnsupportedEventEdit();
    }
  }

  void _checkRanges() {
    if (overrides.any(
          (item) =>
              item.$2.property('RECURRENCE-ID')?.parameter('RANGE') != null,
        ) ||
        master.property('EXRULE') != null) {
      throw const UnsupportedEventEdit();
    }
  }

  void _validateRuleStart(IcalComponent node) {
    final start = _zones.date(node.property('DTSTART')!, local);
    if (start.instant(omitGap: true) == null ||
        node
            .properties('RRULE')
            .any(
              (property) => property.rawValue
                  .split(';')
                  .any(
                    (part) =>
                        part.toUpperCase().startsWith('UNTIL=') &&
                        (part.length == 14) != start.allDay,
                  ),
            ) ||
        !node
            .properties('RRULE')
            .every(
              (property) =>
                  EventRule.parse(property.rawValue, start).matchesStart(start),
            )) {
      throw const UnsupportedEventEdit();
    }
  }

  void _checkAnchor() {
    if (occurrence != null || _produces(master, anchor)) return;
    throw const ResourceConflict();
  }

  bool _detachedFrom(IcalComponent master, IcalNode child) {
    if (child is! IcalComponent || child.name != 'VEVENT') return false;
    final id = child.property('RECURRENCE-ID');
    return id != null && !_produces(master, _zones.date(id, local).instant());
  }

  bool _produces(IcalComponent node, DateTime? anchor) {
    if (anchor == null) return false;
    final start = _zones.date(node.property('DTSTART')!, local);
    if (start.instant() == anchor ||
        _zones.lists(node.properties('RDATE'), anchor, local)) {
      return true;
    }
    return node
        .properties('RRULE')
        .any(
          (property) => EventRule.parse(property.rawValue, start)
              .starts(start, anchor, anchor.add(const Duration(seconds: 1)))
              .isNotEmpty,
        );
  }

  EventTimes _seriesTimes(
    IcalDate initial,
    EventPatch patch, {
    bool useRdate = false,
  }) {
    final masterTimes = _timesAt(initial, useRdate: useRdate);
    final from = patch.before.times;
    final to = patch.after.times;
    final startDelta = to.start.difference(from.start);
    final endDelta = to.end.difference(from.end);
    return EventTimes(
      masterTimes.start.add(startDelta),
      masterTimes.end.add(endDelta),
      allDay: to.allDay,
      tzid: patch.typeChanged ? to.tzid : masterTimes.tzid,
      utc: patch.typeChanged ? to.utc : masterTimes.utc,
    );
  }

  EventTimes _timesAt(IcalDate start, {required bool useRdate}) {
    final property = master.property('DTSTART')!;
    return EventTimes(
      start.wall,
      start.atInstant(_endAt(start, useRdate: useRdate)).wall,
      allDay: start.allDay,
      tzid: property.parameter('TZID'),
      utc: property.rawValue.endsWith('Z'),
    );
  }

  DateTime _endAt(IcalDate start, {required bool useRdate}) {
    final end = master.property('DTEND');
    final duration = master.property('DURATION');
    final elapsed = end == null
        ? null
        : _zones.date(end, local).instant()!.difference(date.instant()!);
    var instant = duration != null
        ? IcalDuration.parse(duration.rawValue).end(start)
        : start.instant()!.add(elapsed ?? Duration(days: start.allDay ? 1 : 0));
    if (useRdate) {
      for (final property in master.properties('RDATE')) {
        for (final item in icalDateList(property)) {
          final span = item.end;
          if (span == null ||
              _zones.date(property, local, item.start).instant() !=
                  start.instant()) {
            continue;
          }
          instant = isIcalDuration(span)
              ? IcalDuration.parse(span).end(start)
              : _zones.date(property, local, span).instant()!;
        }
      }
    }
    return instant;
  }

  IcalDate get _pivot => date.atInstant(anchor);

  IcalComponent _anchorProperty(IcalComponent node, String name) {
    final property = master.property('DTSTART')!;
    return node.setting(
      name,
      _zones.valueAt(property, local, anchor),
      header: [
        name,
        for (final parameter in property.parameters)
          if (parameter.name == 'VALUE' || parameter.name == 'TZID')
            '${parameter.name}=${parameter.rawValue}',
      ].join(';'),
    );
  }

  String _only(EventPatch? patch, DateTime now, EventResource? timingBaseline) {
    if (patch == null) {
      final template = _anchorProperty(
        master.setting('EXDATE', null),
        'EXDATE',
      ).property('EXDATE')!;
      final listed = _zones.lists(master.properties('EXDATE'), anchor, local);
      final updated = _stampEvent(
        listed ? master : master.adding([template]),
        now,
        timing: true,
      );
      return _serialize(
        root.withChildren([
          for (final child in root.children)
            if (identical(child, master))
              updated
            else if (!identical(child, occurrence))
              child,
        ]),
      );
    }
    var node = occurrence ?? _withoutRecurrence(master);
    final base = timingBaseline ?? this;
    final times = occurrence == null
        ? base._seriesTimes(base._pivot, patch, useRdate: true)
        : patch.after.times;
    if (occurrence == null) {
      node = _anchorProperty(node, 'RECURRENCE-ID');
    }
    node = _stampEvent(
      patch.apply(
        node,
        times,
        local,
        zones: _zones,
        exactTimes: occurrence == null,
      ),
      now,
      timing: patch.startChanged || patch.endChanged,
    );
    return _serialize(
      root.withChildren([
        for (final child in root.children)
          if (identical(child, occurrence)) node else child,
        if (occurrence == null) node,
      ]),
    );
  }

  static IcalComponent _withoutRecurrence(IcalComponent node) {
    final excluded = {
      'RRULE',
      'EXDATE',
      'RDATE',
      'EXRULE',
      if (isMedicationDose(node)) ...{
        medicationPlanProperty,
        medicationWriteProperty,
      },
    };
    return node.withChildren([
      for (final child in node.children)
        if (child is! IcalProperty || !excluded.contains(child.name)) child,
    ]);
  }

  ({String? original, String? next}) _following(
    EventPatch? patch,
    DateTime now,
    String? newUid,
    EventResource? timingBaseline,
  ) {
    if (master.properties('RRULE').length > 1 ||
        patch != null && anchor.isBefore(date.instant()!)) {
      throw const UnsupportedEventEdit();
    }
    final property = master.property('RRULE');
    final raw = property?.rawValue;
    final rule = raw == null ? null : EventRule.parse(raw, date);
    var countBefore = 0;
    if (rule?.count != null) {
      countBefore = !anchor.isAfter(date.instant()!)
          ? 0
          : 1 + rule!.starts(date, date.instant()!, anchor).take(200000).length;
      if (countBefore > 200000) throw const UnsupportedEventEdit();
    }
    final endedBefore =
        rule != null &&
        (rule.until?.isBefore(anchor) == true ||
            rule.count != null && countBefore >= rule.count!);
    if (rule != null &&
        patch != null &&
        !patch.ruleChanged &&
        anchor != date.instant() &&
        !endedBefore &&
        rule
            .starts(date, anchor, anchor.add(const Duration(seconds: 1)))
            .isEmpty) {
      throw const UnsupportedEventEdit();
    }
    final parts = raw?.split(';') ?? [];
    final masterStart = master.property('DTSTART')!;
    final absolute =
        masterStart.parameter('TZID') != null ||
        masterStart.rawValue.endsWith('Z');
    final cutoff = date.allDay
        ? _pivot.wall.subtract(const Duration(days: 1))
        : date.zone != local || absolute
        ? anchor.subtract(const Duration(seconds: 1))
        : _pivot.wall.subtract(const Duration(seconds: 1));
    String? oldRule;
    if (raw != null && date.instant()!.isBefore(anchor)) {
      oldRule = endedBefore
          ? raw
          : [
              ...parts.where((part) => !_isRuleEnd(part)),
              if (rule!.count != null)
                'COUNT=$countBefore'
              else
                'UNTIL=${icalDateValue(cutoff, allDay: date.allDay, utc: !date.allDay && absolute)}',
            ].join(';');
    }
    final earlier = _earlierRdates;
    final keepsMaster = date.instant()!.isBefore(anchor);
    final keepsOld = keepsMaster || earlier.isNotEmpty;
    var pastMaster = _partitionDates(
      master,
      past: true,
    ).setting('RRULE', oldRule);
    if (!keepsMaster && earlier.isNotEmpty) {
      final (start, property, value) = earlier.first;
      var header = 'DTSTART';
      if (property.parameter('TZID') case final id?) {
        header = EventTimes(
          start.wall,
          start.wall,
          allDay: false,
          tzid: id,
        ).header('DTSTART');
      }
      if (start.allDay) header += ';VALUE=DATE';
      final utc = value.endsWith('Z');
      pastMaster = pastMaster.setting(
        'DTSTART',
        icalDateValue(start.wall, allDay: start.allDay, utc: utc),
        header: header == 'DTSTART' && masterStart.header == 'DTSTART'
            ? masterStart.header
            : header,
      );
      final oldEnd = master.property('DTEND');
      if (oldEnd != null) {
        final parsedEnd = _zones.date(oldEnd, local);
        final instant = _endAt(start, useRdate: false);
        final wall = start.allDay ? instant : wallIn(instant, parsedEnd.zone);
        pastMaster = pastMaster.setting(
          'DTEND',
          icalDateValue(
            wall,
            allDay: start.allDay,
            utc: oldEnd.rawValue.endsWith('Z'),
          ),
        );
      }
    }
    if (!keepsOld) _checkWholeObject();
    final oldMaster = _stampEvent(pastMaster, now, timing: true);
    final oldRoot = root.withChildren([
      for (final child in root.children)
        if (identical(child, master))
          oldMaster
        else if (!_futureOverrides.contains(child))
          child,
    ]);
    final original = keepsOld ? _serialize(oldRoot) : null;
    if (patch == null) return (original: original, next: null);

    final base = timingBaseline ?? this;
    final times = base._seriesTimes(base._pivot, patch);
    final delta = times.start.difference(_pivot.wall);
    final futureRule = endedBefore
        ? null
        : rule?.count == null
        ? raw
        : [
            ...parts.where((part) => !_isRuleEnd(part)),
            'COUNT=${rule!.count! - countBefore}',
          ].join(';');
    var prepared = _shiftDates(
      patch.apply(
        _partitionDates(
          master,
          past: false,
        ).setting('RRULE', futureRule).setting('UID', newUid!),
        times,
        local,
        exactTimes: true,
        zones: _zones,
      ),
      delta,
      shiftUntil: !patch.ruleChanged,
      periodEndDelta: times.end.difference(
        _timesAt(_pivot, useRdate: false).end,
      ),
    );
    if (!patch.ruleChanged && delta != Duration.zero) {
      prepared = _shiftRule(
        prepared,
        times.start,
        delta,
        origin: _pivot,
        priorRule: futureRule,
      );
    }
    final nextMaster = _stampEvent(prepared, now, timing: true, created: true);
    _validateRuleStart(nextMaster);
    final moved = {
      for (final child in _futureOverrides)
        child: _stampEvent(
          (identical(child, occurrence) && !patch.ruleChanged
                  ? _shiftDates(
                      patch.apply(
                        child,
                        patch.after.times,
                        local,
                        zones: _zones,
                      ),
                      delta,
                    )
                  : _shiftOverride(child, delta))
              .setting('UID', newUid),
          now,
          timing: delta != Duration.zero,
        ),
    };
    final detached = [
      if (patch.ruleChanged)
        for (final MapEntry(key: child, value: override) in moved.entries)
          if (!identical(child, occurrence) &&
              _detachedFrom(nextMaster, override))
            child,
    ];
    _confirmDetached(patch, detached);
    detached.forEach(moved.remove);
    final nextRoot = root.withChildren([
      for (final child in root.children)
        if (identical(child, master))
          nextMaster
        else if (moved[child] case final override?)
          override
        else if (child is! IcalComponent || child.name == 'VTIMEZONE')
          child,
    ]);
    return (original: original, next: _serialize(nextRoot));
  }

  Iterable<(IcalDate, IcalProperty, String)> get _rdates sync* {
    for (final property in master.properties('RDATE')) {
      for (final item in icalDateList(property)) {
        yield (_zones.date(property, local, item.start), property, item.start);
      }
    }
  }

  List<(IcalDate, IcalProperty, String)> get _earlierRdates => [
    for (final entry in _rdates)
      if (entry.$1.instant()!.isBefore(anchor)) entry,
  ]..sort((a, b) => a.$1.instant()!.compareTo(b.$1.instant()!));

  IcalComponent _partitionDates(IcalComponent node, {required bool past}) =>
      node.withChildren([
        for (final child in node.children)
          if (child is IcalProperty &&
              (child.name == 'EXDATE' || child.name == 'RDATE'))
            ?_partitionProperty(child, past)
          else
            child,
      ]);

  IcalProperty? _partitionProperty(IcalProperty property, bool past) {
    final dates = [
      for (final item in icalDateList(property))
        if (_zones
                .date(property, local, item.start)
                .instant()!
                .isBefore(anchor) ==
            past)
          item.value,
    ].join(',');
    return dates.isEmpty ? null : property.withRawValue(dates);
  }

  IcalComponent _shiftOverride(IcalComponent node, Duration delta) {
    final recurrence = node.property('RECURRENCE-ID')!;
    final start = date.atInstant(_zones.date(recurrence, local).instant()!);
    final expectedEnd = _endAt(start, useRdate: true);
    final actual = _zones.date(node.property('DTSTART') ?? recurrence, local);
    final end = node.property('DTEND');
    final duration = node.property('DURATION');
    final actualEnd = end != null
        ? _zones.date(end, local).instant()
        : duration != null
        ? IcalDuration.parse(duration.rawValue).end(actual)
        : expectedEnd;
    final followsSeries =
        actual.allDay == date.allDay &&
        start.instant() == actual.instant() &&
        expectedEnd == actualEnd;
    final shifted = _shiftDates(node, delta);
    if (!followsSeries) return shifted;
    return shifted.withChildren([
      for (final child in shifted.children)
        if (child is IcalProperty && ['DTSTART', 'DTEND'].contains(child.name))
          child.withRawValue(_shiftValue(child.rawValue, delta, child))
        else
          child,
    ]);
  }

  IcalComponent _shiftRule(
    IcalComponent node,
    DateTime newStart,
    Duration delta, {
    IcalDate? origin,
    String? priorRule,
  }) {
    final originalDate = origin ?? date;
    final days = dayOf(newStart).difference(dayOf(originalDate.wall)).inDays;
    if (days == 0 || node.property('RRULE') == null) return node;
    final newDate = _zones.date(node.property('DTSTART')!, local);
    final previous = master.properties('RRULE').toList();
    var index = 0;
    return node.withChildren([
      for (final child in node.children)
        if (child is IcalProperty && child.name == 'RRULE')
          child.withRawValue(
            _shiftRuleValue(
              priorRule ?? previous[index++].rawValue,
              originalDate,
              child.rawValue,
              newDate,
              days,
              delta,
            ),
          )
        else
          child,
    ]);
  }

  String _shiftRuleValue(
    String original,
    IcalDate date,
    String shifted,
    IcalDate moved,
    int days,
    Duration delta,
  ) {
    final old = EventRule.parse(original, date);
    final byDay = old.hasByWeekDays;
    final months = old.hasByMonths;
    final monthDays = old.hasByMonthDays;
    if (old.hasByWeeks || old.hasByYearDays) {
      throw const UnsupportedEventEdit();
    }
    if (!byDay && !months && !monthDays) return shifted;
    if (byDay && old.frequency != Frequency.weekly ||
        old.hasByHours && moved.wall.hour != date.wall.hour ||
        old.hasByMinutes && moved.wall.minute != date.wall.minute ||
        old.hasBySeconds && moved.wall.second != date.wall.second) {
      throw const UnsupportedEventEdit();
    }
    const weekdays = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
    final weekdayShift = days % 7;
    if (byDay && (old.actualInterval > 1 || old.hasBySetPositions)) {
      final from = (date.wall.weekday - old.weekStart) % 7;
      final to = (moved.wall.weekday - old.weekStart) % 7;
      final difference = to - from;
      if (old.byWeekDays.any((day) {
        final position = (day.day - old.weekStart) % 7;
        return position + difference < 0 || position + difference >= 7;
      })) {
        throw const UnsupportedEventEdit();
      }
    }
    final monthShift = moved.wall.month - date.wall.month;
    final monthDayShift = moved.wall.day - date.wall.day;
    int distanceFromEnd(DateTime value) =>
        value.day - daysInMonth(value.year, value.month) - 1;
    final negativeShift =
        distanceFromEnd(moved.wall) - distanceFromEnd(date.wall);
    final parts = [
      for (final part in shifted.split(';'))
        switch (part.split('=').first.toUpperCase()) {
          'BYDAY' when weekdayShift != 0 =>
            'BYDAY=${part.substring(6).split(',').map((day) {
              final weekday = weekdays.indexOf(day.toUpperCase());
              if (weekday < 0) throw const UnsupportedEventEdit();
              return weekdays[(weekday + weekdayShift) % 7];
            }).join(',')}',
          'BYMONTH' when monthShift != 0 =>
            'BYMONTH=${part.substring(8).split(',').map((month) => (int.parse(month) - 1 + monthShift) % 12 + 1).join(',')}',
          'BYMONTHDAY' when monthDayShift != 0 || negativeShift != 0 =>
            'BYMONTHDAY=${part.substring(11).split(',').map((value) {
              final day = int.parse(value);
              final target = day + (day > 0 ? monthDayShift : negativeShift);
              if (target.abs() > 31 || target.sign != day.sign) {
                throw const UnsupportedEventEdit();
              }
              return target;
            }).join(',')}',
          _ => part,
        },
    ].join(';');
    if (months || monthDays) {
      _verifyRuleShift(old, EventRule.parse(parts, moved), date, moved, delta);
    }
    return parts;
  }

  void _verifyRuleShift(
    EventRule old,
    EventRule next,
    IcalDate date,
    IcalDate moved,
    Duration delta,
  ) {
    final interval = old.actualInterval;
    final cycle = switch (old.frequency) {
      Frequency.daily => 146097,
      Frequency.weekly => 20871,
      Frequency.monthly => 4800,
      Frequency.yearly => 400,
      _ => 0,
    };
    final start = date.instant()!;
    final newStart = moved.instant(omitGap: true);
    if (newStart == null ||
        cycle == 0 ||
        old.count == null && old.until == null && cycle % interval != 0) {
      throw const UnsupportedEventEdit();
    }

    final cutoff = date.at(
      DateTime.utc(
        date.wall.year + 400,
        date.wall.month,
        date.wall.day,
        date.wall.hour,
        date.wall.minute,
        date.wall.second,
      ),
    );
    final limit = cutoff.instant()!;
    if (old.until?.isAfter(limit) == true) throw const UnsupportedEventEdit();
    final end = old.until?.add(const Duration(seconds: 1)) ?? limit;
    final newEnd =
        next.until?.add(const Duration(seconds: 1)) ??
        moved.at(cutoff.wall.add(delta)).instant()!;
    final before = old.starts(date, start, end).iterator;
    final after = next.starts(moved, newStart, newEnd).iterator;
    var checked = 1;
    while (before.moveNext()) {
      if (++checked > 30000 ||
          !after.moveNext() ||
          before.current.wall.add(delta) != after.current.wall) {
        throw const UnsupportedEventEdit();
      }
    }
    if (after.moveNext() || old.count != null && checked != old.count) {
      throw const UnsupportedEventEdit();
    }
  }

  IcalComponent _shiftDates(
    IcalComponent node,
    Duration delta, {
    bool shiftUntil = false,
    Duration? periodEndDelta,
  }) {
    final endDelta = periodEndDelta ?? delta;
    if (delta == Duration.zero && endDelta == Duration.zero) return node;
    return node.withChildren([
      for (final child in node.children)
        if (child is IcalProperty &&
            ['EXDATE', 'RDATE', 'RECURRENCE-ID'].contains(child.name))
          child.withRawValue(
            child.rawValue
                .split(',')
                .map((value) {
                  final parts = value.split('/');
                  final start = _shiftValue(parts.first, delta, child);
                  if (parts.length == 1) return start;
                  final end = parts.last;
                  if (!isIcalDuration(end)) {
                    return '$start/${_shiftValue(end, endDelta, child)}';
                  }
                  if (endDelta == delta) return '$start/$end';
                  final duration = IcalDuration.parse(end);
                  final origin = _zones.date(child, local, parts.first);
                  final endWall = wallIn(duration.end(origin), origin.zone);
                  final movedEnd = origin.at(endWall.add(endDelta)).instant()!;
                  final movedStart = _zones
                      .date(child, local, start)
                      .instant()!;
                  final span = movedEnd.difference(movedStart);
                  if (span <= Duration.zero) throw const UnsupportedEventEdit();
                  return '$start/PT${span.inSeconds}S';
                })
                .join(','),
          )
        else if (shiftUntil && child is IcalProperty && child.name == 'RRULE')
          child.withRawValue(
            child.rawValue
                .split(';')
                .map(
                  (part) => part.toUpperCase().startsWith('UNTIL=')
                      ? 'UNTIL=${_shiftValue(part.substring(6), delta, null)}'
                      : part,
                )
                .join(';'),
          )
        else
          child,
    ]);
  }

  String _shiftValue(String value, Duration delta, IcalProperty? property) {
    if (delta == Duration.zero) return value;
    final parsed = property == null
        ? IcalDate.parse(value, date.zone)
        : _zones.date(property, local, value);
    if (parsed.allDay) {
      return icalDateValue(parsed.wall.add(delta), allDay: true);
    }
    final tzid = property?.parameter('TZID');
    if (tzid != null && _zones.resolve(tzid) == null) {
      throw const UnsupportedEventEdit();
    }
    final wall = wallIn(parsed.instant()!, date.zone);
    final moved = date.at(wall.add(delta)).instant(omitGap: true);
    if (moved == null) throw const UnsupportedEventEdit();
    return icalDateValue(wallIn(moved, parsed.zone), utc: value.endsWith('Z'));
  }
}

({MeetingInvitation message, IcalProperty attendee})? declineOnDeletion(
  CalendarEvent event,
  EditScope scope,
  Set<String> addresses,
  tz.Location local,
) {
  final source = event.source!;
  final wholeSeries =
      scope == EditScope.all ||
      EventResource(
        source.resource,
        source,
        local,
      ).removesResource(null, scope);
  if (scope == EditScope.following && !wholeSeries) return null;
  final invitation = MeetingInvitation.fromEvent(
    event,
    addresses,
    includeAnswered: true,
    local: local,
  );
  final message = wholeSeries
      ? invitation?.series
      : invitation?.atOccurrence(event, local);
  final attendee = message
      ?.invitees(addresses)
      .where(
        (identity) =>
            identity.parameter('PARTSTAT')?.toUpperCase() == 'ACCEPTED',
      )
      .firstOrNull;
  return message == null || attendee == null
      ? null
      : (message: message, attendee: attendee);
}

bool _isRuleEnd(String part) =>
    part.toUpperCase().startsWith('COUNT=') ||
    part.toUpperCase().startsWith('UNTIL=');
