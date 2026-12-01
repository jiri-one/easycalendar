import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'calendar_zones.dart';
import 'event_edit.dart';
import 'icalendar.dart';
import 'invitation.dart' show calendarAddress;
import 'recurrence.dart';

class EventPatch {
  const EventPatch(this.before, this.after, {this.dropDetached = false});

  final EventDraft before;
  final EventDraft after;
  final bool dropDetached;

  bool get startChanged =>
      before.times.start != after.times.start || typeChanged;
  bool get endChanged => before.times.end != after.times.end || typeChanged;
  bool get typeChanged => before.times.allDay != after.times.allDay;
  bool get ruleChanged => before.rule != after.rule;
  bool get kindChanged => before.kind != after.kind;
  bool get birthYearChanged => before.birthYear != after.birthYear;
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
    // Categories may span several properties, and the birthday edit keeps the others.
    if (names.any(
      (name) => name != 'CATEGORIES' && node.properties(name).length > 1,
    )) {
      throw const UnsupportedEventEdit();
    }
    if (names.contains('SUMMARY')) {
      node = _settingText(node, 'SUMMARY', escapeIcalText(after.title));
    }
    if (names.contains('LOCATION')) {
      node = _settingText(
        node,
        'LOCATION',
        after.location.isEmpty ? '' : escapeIcalText(after.location),
      );
    }
    if (names.contains('DESCRIPTION')) {
      node = _settingText(
        node,
        'DESCRIPTION',
        after.notes.isEmpty ? '' : escapeIcalText(after.notes),
      );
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
    if (ruleChanged) {
      if (node.properties('RRULE').length > 1) {
        throw const UnsupportedEventEdit();
      }
      node = node.setting('RRULE', after.rule);
    }
    if (kindChanged) {
      node = _withBirthday(node, after.kind == EventKind.birthday);
    }
    if (birthYearChanged) {
      node = node.setting(birthYearProperty, after.birthYear?.toString());
    }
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
    final nodes = node.children.toList();
    final component = nodes.indexWhere((child) => child is IcalComponent);
    nodes.insert(
      component < 0 ? nodes.length : component,
      IcalProperty.value(
        'CATEGORIES',
        birthdayCategory,
        ending: node.lineEnding,
      ),
    );
    return node.withChildren(nodes);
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

Set<IcalComponent> _sameAlarms(
  List<IcalComponent> removed,
  Iterable<IcalComponent> current,
) {
  final ids = {for (final alarm in removed) ?_alarmId(alarm)};
  final raw = {for (final alarm in removed) alarm.serialize()};
  return {
    for (final node in current)
      if (raw.contains(node.serialize()) || ids.contains(_alarmId(node))) node,
  };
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
    if (candidates.length == 1) {
      matches[alarm] = candidates.single;
      unused.remove(candidates.single);
    } else if (candidates.isEmpty &&
        uid != null &&
        unused.every((node) => _alarmId(node) != null)) {
      // Every remaining alarm has another UID, so this one is absent here.
    } else if (unused.length == 1 &&
        original.where((node) => !matches.containsKey(node)).length == 1) {
      matches[alarm] = unused.single;
      unused.clear();
    } else if (unused.isNotEmpty) {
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
  if (!draft.times.valid) throw const UnsupportedEventEdit();
  final stamp = icalDateValue(now.toUtc(), utc: true);
  final event = _end(
    _start(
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
        for (final alarm in draft.alarms) alarm.component(draft.title),
      ]),
      draft.times,
    ),
    draft.times,
    local,
  );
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
  final startZone = times.tzid == null
      ? local
      : zones?.resolve(times.tzid!) ?? times.location(local);
  final zone = times.utc ? tz.UTC : startZone ?? local;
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
    final target = utc
        ? tz.UTC
        : (zoneId == null
              ? local
              : zones?.resolve(zoneId) ??
                    times.zones?.resolve(zoneId) ??
                    resolveCalendarZone(zoneId));
    if (target == null) throw const UnsupportedEventEdit();
    endWall = wallClock(tz.TZDateTime.from(end.instant()!, target));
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
    final sequence =
        int.tryParse(node.property('SEQUENCE')?.rawValue ?? '0') ?? 0;
    node = node.setting('SEQUENCE', '${sequence + 1}');
  }
  return created ? node.setting('CREATED', stamp) : node;
}

class EventResource {
  EventResource(
    CalendarResource resource,
    EventSource source,
    this.local, {
    this.addresses = const {},
  }) : document = resource.parse(),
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
        if (node.property('RECURRENCE-ID') case final property?)
          (_zones.date(property, local).instant()!, node),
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
    final target = scope == EditScope.only ? occurrence ?? master : master;
    final current = scope == EditScope.only
        ? latest.occurrence ?? latest.master
        : latest.master;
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

  bool removesResource(EventPatch? patch, EditScope scope) {
    final fromStart =
        scope == EditScope.following &&
        anchor == date.instant() &&
        _earlierRdates.isEmpty;
    return (scope == EditScope.all || fromStart) &&
        (patch == null || patch.before.calendar != patch.after.calendar);
  }

  String get _overrideContents => overrides
      .where((item) => !item.$1.isBefore(anchor))
      .map((item) => item.$2.serialize())
      .join();

  ({String? original, String? next}) mutate(
    EventPatch? patch,
    EditScope scope,
    DateTime now, {
    String? newUid,
    EventResource? timingBaseline,
  }) {
    final target = scope == EditScope.only ? occurrence ?? master : master;
    final zoneId = target.property('DTSTART')?.parameter('TZID');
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
        scope == EditScope.following &&
        patch != null &&
        anchor == date.instant() &&
        _earlierRdates.isEmpty;
    if (scope == EditScope.all || followsFromStart) {
      if (followsFromStart) {
        _checkRanges();
        if (patch.typeChanged) throw const UnsupportedEventEdit();
      }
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
      final times = timingBaseline == null
          ? _seriesTimes(date, patch)
          : timingBaseline._seriesTimes(timingBaseline.date, patch);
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
      IcalComponent withoutRemovedAlarms(IcalComponent child) {
        final drop = _sameAlarms(removedAlarms, child.components('VALARM'));
        return drop.isEmpty
            ? child
            : child.withChildren([
                for (final node in child.children)
                  if (!drop.contains(node)) node,
              ]);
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
                _shiftOverride(withoutRemovedAlarms(child), delta),
                now,
                timing: true,
              )
            else if (withoutRemovedAlarms(child) case final pruned
                when !identical(pruned, child))
              _stampEvent(pruned, now)
            else
              child
          else
            child,
      ];
      final detached = patch.ruleChanged
          ? {
              for (final child in shifted)
                if (child is IcalComponent &&
                    child.name == 'VEVENT' &&
                    child.property('RECURRENCE-ID') != null &&
                    !_produces(
                      updated,
                      _zones
                          .date(child.property('RECURRENCE-ID')!, local)
                          .instant(),
                    ))
                  child,
            }
          : const <IcalComponent>{};
      if (detached.isNotEmpty && !patch.dropDetached) {
        throw DetachedOccurrences(detached.length);
      }
      final result = root.withChildren([
        for (final child in shifted)
          if (!detached.contains(child)) child,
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

  bool _produces(IcalComponent node, DateTime? anchor) {
    if (anchor == null) return false;
    final start = _zones.date(node.property('DTSTART')!, local);
    if (start.instant() == anchor ||
        node
            .properties('RDATE')
            .any(
              (property) => property.rawValue
                  .split(',')
                  .any(
                    (value) =>
                        _zones
                            .date(property, local, value.split('/').first)
                            .instant() ==
                        anchor,
                  ),
            )) {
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
    final instant = _endAt(start, useRdate: useRdate);
    return EventTimes(
      start.wall,
      start.allDay
          ? instant
          : wallClock(tz.TZDateTime.from(instant, start.zone)),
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
        for (final value in property.rawValue.split(',')) {
          final parts = value.split('/');
          if (parts.length != 2 ||
              _zones.date(property, local, parts.first).instant() !=
                  start.instant()) {
            continue;
          }
          final span = parts.last;
          instant = span.toUpperCase().startsWith(RegExp(r'\+?P'))
              ? IcalDuration.parse(span).end(start)
              : _zones.date(property, local, span).instant()!;
        }
      }
    }
    return instant;
  }

  IcalDate get _pivot => date.at(
    date.allDay ? anchor : wallClock(tz.TZDateTime.from(anchor, date.zone)),
  );

  IcalComponent _anchorProperty(IcalComponent node, String name) {
    final property = master.property('DTSTART')!;
    final params = [
      for (final parameter in property.parameters)
        if (parameter.name == 'VALUE' || parameter.name == 'TZID')
          '${parameter.name}=${parameter.rawValue}',
    ];
    return node.setting(
      name,
      icalDateValue(
        _pivot.wall,
        allDay: date.allDay,
        utc: property.rawValue.endsWith('Z'),
      ),
      header: [name, ...params].join(';'),
    );
  }

  String _only(EventPatch? patch, DateTime now, EventResource? timingBaseline) {
    if (patch == null) {
      final template = _anchorProperty(
        master.setting('EXDATE', null),
        'EXDATE',
      ).property('EXDATE')!;
      final matches = master
          .properties('EXDATE')
          .any(
            (property) => property.rawValue
                .split(',')
                .any(
                  (value) =>
                      _zones.date(property, local, value).instant() == anchor,
                ),
          );
      final children = master.children.toList();
      if (!matches) {
        final index = children.indexWhere((child) => child is IcalComponent);
        children.insert(index < 0 ? children.length : index, template);
      }
      final updated = _stampEvent(
        master.withChildren(children),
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
    if (patch.ruleChanged || patch.typeChanged) {
      throw const UnsupportedEventEdit();
    }
    var node =
        occurrence ??
        master.withChildren([
          for (final child in master.children)
            if (child is! IcalProperty ||
                !['RRULE', 'EXDATE', 'RDATE', 'EXRULE'].contains(child.name))
              child,
        ]);
    final times = occurrence == null
        ? (timingBaseline ?? this)._seriesTimes(
            (timingBaseline ?? this)._pivot,
            patch,
            useRdate: true,
          )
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

  ({String? original, String? next}) _following(
    EventPatch? patch,
    DateTime now,
    String? newUid,
    EventResource? timingBaseline,
  ) {
    if (patch?.typeChanged == true ||
        master.properties('RRULE').length > 1 ||
        anchor.isBefore(date.instant()!)) {
      throw const UnsupportedEventEdit();
    }
    final property = master.property('RRULE');
    final raw = property?.rawValue;
    final rule = raw == null ? null : EventRule.parse(raw, date);
    var countBefore = 0;
    if (rule?.count != null) {
      countBefore = anchor == date.instant()
          ? 0
          : 1 + rule!.starts(date, date.instant()!, anchor).take(200000).length;
      if (countBefore > 200000) throw const UnsupportedEventEdit();
    }
    if (rule != null &&
        patch != null &&
        !patch.ruleChanged &&
        anchor != date.instant() &&
        (rule.count == null || countBefore < rule.count!) &&
        (rule.until == null || !rule.until!.isBefore(anchor)) &&
        rule
            .starts(date, anchor, anchor.add(const Duration(seconds: 1)))
            .isEmpty) {
      throw const UnsupportedEventEdit();
    }
    final parts = raw?.split(';') ?? [];
    final cutoff = date.allDay
        ? _pivot.wall.subtract(const Duration(days: 1))
        : date.zone != local ||
              master.property('DTSTART')!.parameter('TZID') != null ||
              master.property('DTSTART')!.rawValue.endsWith('Z')
        ? anchor.subtract(const Duration(seconds: 1))
        : _pivot.wall.subtract(const Duration(seconds: 1));
    final cutoffUtc =
        !date.allDay &&
        (master.property('DTSTART')!.parameter('TZID') != null ||
            master.property('DTSTART')!.rawValue.endsWith('Z'));
    String? oldRule;
    if (raw != null && date.instant()!.isBefore(anchor)) {
      if (rule!.until != null && rule.until!.isBefore(anchor)) {
        oldRule = raw;
      } else if (rule.count != null && countBefore >= rule.count!) {
        oldRule = raw;
      } else {
        oldRule = [
          ...parts.where((part) => !_isRuleEnd(part)),
          if (rule.count != null)
            'COUNT=$countBefore'
          else
            'UNTIL=${icalDateValue(cutoff, allDay: date.allDay, utc: cutoffUtc)}',
        ].join(';');
      }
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
      final masterStart = master.property('DTSTART')!;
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
        final wall = start.allDay
            ? instant
            : wallClock(tz.TZDateTime.from(instant, parsedEnd.zone));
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
        else if (!overrides.any(
          (entry) => identical(entry.$2, child) && !entry.$1.isBefore(anchor),
        ))
          child,
    ]);
    final original = keepsOld ? _serialize(oldRoot) : null;
    if (patch == null) return (original: original, next: null);

    final times = timingBaseline == null
        ? _seriesTimes(_pivot, patch)
        : timingBaseline._seriesTimes(timingBaseline._pivot, patch);
    final delta = times.start.difference(_pivot.wall);
    final futureRule = rule?.until?.isBefore(anchor) == true
        ? null
        : rule?.count == null
        ? raw
        : countBefore >= rule!.count!
        ? null
        : [
            ...parts.where((part) => !_isRuleEnd(part)),
            'COUNT=${rule.count! - countBefore}',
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
    final nextRoot = root.withChildren([
      for (final child in root.children)
        if (identical(child, master))
          nextMaster
        else if (child is IcalComponent && child.name == 'VEVENT')
          if (overrides.any(
            (entry) => identical(entry.$2, child) && !entry.$1.isBefore(anchor),
          ))
            _stampEvent(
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
            )
          else
            ...const <IcalNode>[]
        else if (child is! IcalComponent || child.name == 'VTIMEZONE')
          child,
    ]);
    return (original: original, next: _serialize(nextRoot));
  }

  List<(IcalDate, IcalProperty, String)> get _earlierRdates => [
    for (final property in master.properties('RDATE'))
      for (final value in property.rawValue.split(','))
        if (_zones.date(property, local, value.split('/').first)
            case final start)
          if (start.instant()!.isBefore(anchor))
            (start, property, value.split('/').first),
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
    final dates = property.rawValue
        .split(',')
        .where((value) {
          final when = _zones
              .date(property, local, value.split('/').first)
              .instant()!;
          return when.isBefore(anchor) == past;
        })
        .join(',');
    return dates.isEmpty ? null : property.withRawValue(dates);
  }

  IcalComponent _shiftOverride(IcalComponent node, Duration delta) {
    final recurrence = node.property('RECURRENCE-ID')!;
    final anchor = _zones.date(recurrence, local).instant()!;
    final start = date.at(
      date.allDay ? anchor : wallClock(tz.TZDateTime.from(anchor, date.zone)),
    );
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
        value.day - DateTime.utc(value.year, value.month + 1, 0).day - 1;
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
                  if (!end.toUpperCase().startsWith(RegExp(r'\+?P'))) {
                    return '$start/${_shiftValue(end, endDelta, child)}';
                  }
                  if (endDelta == delta) return '$start/$end';
                  final duration = IcalDuration.parse(end);
                  final origin = _zones.date(child, local, parts.first);
                  final zone = origin.zone;
                  final endWall = wallClock(
                    tz.TZDateTime.from(duration.end(origin), zone),
                  );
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
    final wall = wallClock(tz.TZDateTime.from(parsed.instant()!, date.zone));
    final moved = date.at(wall.add(delta)).instant(omitGap: true);
    if (moved == null) throw const UnsupportedEventEdit();
    return icalDateValue(
      wallClock(tz.TZDateTime.from(moved, parsed.zone)),
      utc: value.endsWith('Z'),
    );
  }
}

bool _isRuleEnd(String part) =>
    part.toUpperCase().startsWith('COUNT=') ||
    part.toUpperCase().startsWith('UNTIL=');
