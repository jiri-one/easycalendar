import 'dart:async';
import 'dart:isolate';

import 'package:timezone/data/latest_all.dart' as data;
import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'calendar_zones.dart';
import 'icalendar.dart';
import 'recurrence.dart';

class EventIndex {
  EventIndex(CalendarSnapshot snapshot, this.zone, {bool includeHidden = false})
    : _snapshot = snapshot {
    final calendars = {
      for (final calendar in snapshot.calendars)
        if (calendar.available && (includeHidden || calendar.visible))
          calendar.href: calendar,
    };
    final series = <(Uri, String), _Series>{};
    for (final resource in snapshot.resources) {
      final calendar = calendars[resource.calendar];
      if (calendar == null) continue;
      final IcalDocument document;
      try {
        document = resource.parse();
      } on FormatException {
        continue;
      } on CalendarInputLimit {
        continue;
      }
      if (!document.wellFormed) continue;
      var index = 0;
      for (final root in document.calendars) {
        final zones = CalendarZones(root);
        for (final component in root.components('VEVENT')) {
          final uid =
              component.property('UID')?.rawValue ??
              '${resource.href}#${index++}';
          series
              .putIfAbsent((calendar.href, uid), () => _Series(calendar, zone))
              .add(component, resource, zones);
        }
      }
    }
    _series = series.values.toList();
  }

  // The index stays in the worker, which answers its queries without a copy.
  static Future<EventIndex> buildInWorker(
    CalendarSnapshot snapshot,
    tz.Location zone,
  ) async =>
      (await _ask(null, (snapshot, zone), null) as EventIndex)
        .._inWorker = true;

  final tz.Location zone;
  final CalendarSnapshot _snapshot;
  CalendarSnapshot get snapshot => _snapshot;
  late final List<_Series> _series;

  Iterable<EventSeries> get series => _series.map(EventSeries._);

  CalendarEvent? resourceEvent(DateTime? anchor) {
    final series = _series.singleOrNull;
    if (series == null) return null;
    if (anchor == null) {
      return series.standaloneEvents().firstOrNull;
    }
    return series.at(anchor);
  }

  final _token = Capability();
  var _inWorker = false;

  DateTime displayTime(DateTime instant) => tz.TZDateTime.from(instant, zone);

  bool get needsWorker =>
      _series.length > 50 || _series.any((series) => series.hasRules);

  Future<({List<CalendarEvent> events, bool truncated})> windowInWorker(
    DateTime first,
    DateTime last,
  ) => _queryWorker((first, last));

  Future<List<CalendarEvent>> searchInWorker(String input, DateTime today) =>
      _queryWorker((input, today));

  static Future<SendPort>? _worker;

  static Future<SendPort> _startWorker() async {
    final receive = ReceivePort();
    try {
      await Isolate.spawn(_runWorker, receive.sendPort);
      return await receive.first as SendPort;
    } finally {
      receive.close();
    }
  }

  static void _runWorker(SendPort ready) {
    data.initializeTimeZones();
    final receive = ReceivePort();
    ready.send(receive.sendPort);
    (Capability, EventIndex)? resident;
    receive.listen((message) {
      final (
        token,
        source,
        query,
        reply,
      ) = message
          as (Capability?, (CalendarSnapshot, tz.Location)?, Object?, SendPort);
      try {
        if (source case (final snapshot, final zone)) {
          final built = EventIndex(snapshot, zone);
          resident = (token ?? built._token, built);
          if (query == null) return reply.send((built, null));
        }
        final index = resident?.$1 == token ? resident?.$2 : null;
        if (index != null) {
          tz.timeZoneDatabase.locations[index.zone.name] = index.zone;
        }
        reply.send((
          switch (query) {
            _ when index == null => null,
            (DateTime first, DateTime last) => index.window(first, last),
            (String input, DateTime day) => index.search(input, day),
            _ => throw ArgumentError('Unknown search request'),
          },
          null,
        ));
      } catch (error, stack) {
        reply.send((null, RemoteError(error.toString(), stack.toString())));
      }
    });
  }

  static Future<Object?> _ask(
    Capability? token,
    (CalendarSnapshot, tz.Location)? source,
    Object? query,
  ) async {
    // A future answers through the zone it was made in, and the worker outlives its first caller's.
    final worker = await (_worker ??= Zone.root.run<Future<SendPort>>(
      _startWorker,
    ));
    final receive = ReceivePort();
    try {
      worker.send((token, source, query, receive.sendPort));
      final (value, error) = await receive.first as (Object?, RemoteError?);
      if (error != null) throw error;
      return value;
    } finally {
      receive.close();
    }
  }

  // The worker keeps only the last index, so another one may have replaced it.
  Future<T> _queryWorker<T>(Object query) async {
    while (true) {
      final source = _inWorker ? null : (_snapshot, zone);
      _inWorker = true;
      if (await _ask(_token, source, query) case final value?) {
        return value as T;
      }
      _inWorker = false;
    }
  }

  List<CalendarEvent> between(DateTime first, DateTime last) =>
      window(first, last).events;

  ({List<CalendarEvent> events, bool truncated}) window(
    DateTime first,
    DateTime last, {
    String? search,
  }) {
    final query = _Query(first, last, zone);
    final events = <CalendarEvent>[];
    final terms = search == null ? null : _searchTerms(search);
    collect:
    for (final series in _series) {
      if (terms != null && !series.mightMatch(terms)) continue;
      for (final event in series.events(query)) {
        if (terms != null && !series.matches(event.source!.component, terms)) {
          continue;
        }
        if (events.length == 50000) {
          query.truncated = true;
          break collect;
        }
        events.add(event);
      }
    }
    return (events: events..sort(_compare), truncated: query.truncated);
  }

  List<CalendarEvent> search(String input, DateTime today) {
    final terms = _searchTerms(input);
    if (terms.first.isEmpty) return [];
    final immediate = _Query(today, shiftDays(today, 1), zone);
    final future = _Query(shiftDays(today, 1), shiftDays(today, 366), zone);
    final past = _Query(shiftDays(today, -365), today, zone);
    final hits = <CalendarEvent>[];
    for (final series in _series) {
      if (!series.mightMatch(terms)) continue;
      bool matches(CalendarEvent event) =>
          series.matches(event.source!.component, terms);
      CalendarEvent? earliest(_Query query) {
        CalendarEvent? best;
        for (final event in series.events(query)) {
          if (dayOf(event.start).isBefore(query.first) || !matches(event)) {
            continue;
          }
          if (best == null || _compare(event, best) < 0) best = event;
        }
        return best;
      }

      final upcoming = earliest(immediate) ?? earliest(future);
      final best =
          upcoming ??
          series.events(past, recentFirst: true).where(matches).firstOrNull ??
          series.standaloneEvents().where(matches).firstOrNull;
      if (best != null) hits.add(best);
    }
    hits.sort((a, b) {
      final aDays = dayOf(a.start).difference(today).inDays;
      final bDays = dayOf(b.start).difference(today).inDays;
      if (aDays.isNegative != bDays.isNegative) {
        return aDays.isNegative ? 1 : -1;
      }
      return aDays.abs().compareTo(bDays.abs());
    });
    return hits.take(80).toList();
  }
}

class EventSeries {
  EventSeries._(this._series);

  final _Series _series;

  Iterable<IcalComponent> get components => [
    ?_series._master,
    ..._series._exceptions,
  ];

  Iterable<CalendarEvent> get originals => _series.standaloneEvents();

  CalendarEvent? occurrence(DateTime anchor) => _series.at(anchor);

  Iterable<CalendarEvent> between(DateTime first, DateTime last) =>
      _series.events(_Query(first, last, _series.zone));
}

List<String> _searchTerms(String input) =>
    _searchText(input.trim()).split(RegExp(r'\s+'));

int _compare(CalendarEvent a, CalendarEvent b) {
  final day = dayOf(a.start).compareTo(dayOf(b.start));
  if (day != 0) return day;
  if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
  final start = a.start.compareTo(b.start);
  return start == 0 ? a.title.compareTo(b.title) : start;
}

class _Query {
  _Query(this.first, this.last, tz.Location zone)
    : firstInstant = tz.TZDateTime(zone, first.year, first.month, first.day),
      lastInstant = tz.TZDateTime(zone, last.year, last.month, last.day);

  bool truncated = false;
  final DateTime first;
  final DateTime last;
  final DateTime firstInstant;
  final DateTime lastInstant;

  DateTime start(bool allDay) => allDay ? first : firstInstant;
  DateTime end(bool allDay) => allDay ? last : lastInstant;

  bool covers(DateTime from, DateTime to, bool allDay) =>
      from.isBefore(end(allDay)) &&
      (to.isAfter(start(allDay)) ||
          from.isAtSameMomentAs(to) && !from.isBefore(start(allDay)));
}

typedef _Range = (DateTime, IcalComponent, Duration, IcalDuration);

class _Timing {
  _Timing(this.start, this.duration) : longest = duration.approximate;

  final IcalDate start;
  final IcalDuration duration;
  final exact = <DateTime, (IcalComponent, IcalDate, IcalDuration?)>{};
  final ranges = <_Range>[];
  var displacement = Duration.zero;
  Duration longest;
  final exclusions = <DateTime>{};
  final rdates = <(DateTime, IcalDate, IcalDuration)>[];
  final rules = <EventRule>[];
  final budget = ExpansionBudget();

  _Range? rangeAt(DateTime key) {
    var low = 0;
    var high = ranges.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (ranges[mid].$1.isAfter(key)) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low == 0 ? null : ranges[low - 1];
  }
}

class _Series {
  _Series(this.calendar, this.zone);

  final CalendarInfo calendar;
  final tz.Location zone;
  IcalComponent? _master;
  final _resources = <IcalComponent, CalendarResource>{};
  final List<IcalComponent> _exceptions = [];
  final _zones = <IcalComponent, CalendarZones>{};
  final _texts =
      <IcalComponent, ({String title, String location, String notes})>{};
  final _folded = <IcalComponent, String>{};
  // A birthday belongs to the whole series, so overrides cannot change its kind or year.
  late final EventKind _kind = _master == null
      ? EventKind.event
      : eventKindOf(_master!);
  late final int? _birthYear = _master == null ? null : birthYearOf(_master!);
  late final IcalDate? _start = _master == null
      ? null
      : _date(_master!, 'DTSTART');
  late final _Timing _timing = _parseTiming(_master!, _start!);
  late final _loose = [
    for (final node in [?_master, ..._exceptions])
      if (!hiddenAsCancelled(node))
        if (_date(node, 'DTSTART') ?? _date(node, 'RECURRENCE-ID')
            case final start?)
          (
            node,
            start,
            _duration(node, start) ?? IcalDuration(days: start.allDay ? 1 : 0),
          ),
  ];
  late final String _searchable = _searchText(
    [?_master, ..._exceptions]
        .expand(
          (node) => [
            'SUMMARY',
            'LOCATION',
            'DESCRIPTION',
          ].map((name) => node.property(name)?.text ?? ''),
        )
        .join(' '),
  );

  bool get hasRules =>
      (_master?.children.whereType<IcalProperty>().any(
            (property) =>
                property.name == 'RRULE' &&
                    !_simpleRule.hasMatch(property.rawValue.toUpperCase()) ||
                (property.name == 'RDATE' || property.name == 'EXDATE') &&
                    property.rawValue.length > 512,
          ) ??
          false) ||
      _exceptions.length > 25 ||
      _zones.values.any((zones) => zones.hasDefinitions);

  static final _simpleRule = RegExp(
    r'^FREQ=(DAILY|WEEKLY|MONTHLY|YEARLY)(;COUNT=[1-9][0-9]?)?$',
  );

  void add(
    IcalComponent component,
    CalendarResource resource,
    CalendarZones zones,
  ) {
    _zones[component] = zones;
    _resources[component] = resource;
    if (component.property('RECURRENCE-ID') == null) {
      _master ??= component;
    } else {
      _exceptions.add(component);
    }
  }

  bool mightMatch(List<String> terms) => terms.every(_searchable.contains);

  bool matches(IcalComponent node, List<String> terms) {
    final text = _folded.putIfAbsent(node, () {
      final texts = _textsOf(node);
      return _searchText('${texts.title} ${texts.location} ${texts.notes}');
    });
    return terms.every(text.contains);
  }

  ({String title, String location, String notes}) _textsOf(
    IcalComponent node,
  ) => _texts.putIfAbsent(node, () {
    String text(String name) =>
        node.property(name)?.text ?? _master?.property(name)?.text ?? '';
    return (
      title: text('SUMMARY'),
      location: text('LOCATION'),
      notes: text('DESCRIPTION'),
    );
  });

  IcalDate? _date(IcalComponent node, String name) {
    final property = node.property(name);
    return property == null
        ? null
        : _parseDate(property.rawValue, property, node);
  }

  IcalDate? _parseDate(String raw, IcalProperty property, IcalComponent node) {
    try {
      return _zones[node]!.date(property, zone, raw);
    } on FormatException {
      return null;
    }
  }

  IcalDuration? _duration(IcalComponent node, IcalDate start) {
    if (_date(node, 'DTEND') case final end?) {
      if (start.allDay != end.allDay) return null;
      if (start.allDay) {
        return IcalDuration(
          days: end.wall.difference(start.wall).inDays.clamp(0, 3650000),
        );
      }
      final elapsed = end.instant()!.difference(start.instant()!);
      return IcalDuration(
        elapsed: elapsed.isNegative ? Duration.zero : elapsed,
      );
    }
    if (node.property('DURATION') case final property?) {
      try {
        return IcalDuration.parse(property.rawValue);
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  // Testing the window first skips building events that would be dropped.
  CalendarEvent? _event(
    _Query? query,
    IcalComponent node,
    IcalDate date,
    IcalDuration duration, {
    DateTime? anchor,
  }) {
    final start = date.instant()!;
    final end = duration.end(date);
    if (query != null && !query.covers(start, end, date.allDay)) return null;
    final texts = _textsOf(node);
    return CalendarEvent(
      calendar: calendar,
      start: date.allDay ? start : tz.TZDateTime.from(start, zone),
      end: date.allDay ? end : tz.TZDateTime.from(end, zone),
      allDay: date.allDay,
      title: texts.title,
      location: texts.location,
      notes: texts.notes,
      cancelled:
          (node.property('STATUS') ?? _master?.property('STATUS'))?.rawValue
              .toUpperCase() ==
          'CANCELLED',
      source: EventSource(
        _resources[node]!,
        _master ?? node,
        node,
        anchor ?? _date(node, 'RECURRENCE-ID')?.instant() ?? start,
      ),
      kind: _kind,
      birthYear: _birthYear,
    );
  }

  Iterable<CalendarEvent> standaloneEvents([_Query? query]) sync* {
    for (final (node, start, duration) in _loose) {
      if (_event(query, node, start, duration) case final event?) yield event;
    }
  }

  Iterable<CalendarEvent> events(_Query query, {bool recentFirst = false}) {
    if (!recentFirst) return _events(query);
    // Search recent days before spending the budget on older dense history.
    return _recentEvents(query);
  }

  Iterable<CalendarEvent> _recentEvents(_Query query) sync* {
    var end = query.last;
    for (final days in [1, 6, 24, 334]) {
      final start = shiftDays(end, -days);
      final window = _Query(start, end, zone);
      final events = _events(window).toList()..sort(_compare);
      yield* events.reversed;
      end = start;
    }
  }

  _Timing _parseTiming(IcalComponent master, IcalDate start) {
    final timing = _Timing(
      start,
      _duration(master, start) ?? IcalDuration(days: start.allDay ? 1 : 0),
    );
    final budget = timing.budget;
    for (final node in _exceptions) {
      if (!budget.take()) break;
      final id = _date(node, 'RECURRENCE-ID');
      if (id == null || id.allDay != start.allDay) continue;
      final key = id.instant()!;
      final newStart = _date(node, 'DTSTART') ?? id;
      final newDuration = _duration(node, newStart);
      timing.exact[key] = (node, newStart, newDuration);
      if (node.property('RECURRENCE-ID')?.parameter('RANGE')?.toUpperCase() ==
          'THISANDFUTURE') {
        final original = start.allDay ? id.wall : wallIn(key, start.zone);
        final moved = start.allDay
            ? newStart.wall
            : wallIn(newStart.instant()!, start.zone);
        final delta = moved.difference(original);
        final span = newDuration ?? timing.duration;
        if (delta.abs() > timing.displacement) {
          timing.displacement = delta.abs();
        }
        if (span.approximate > timing.longest) {
          timing.longest = span.approximate;
        }
        timing.ranges.add((key, node, delta, span));
      }
    }
    timing.ranges.sort((a, b) => a.$1.compareTo(b.$1));
    for (final property in master.properties('EXDATE')) {
      for (final value in property.rawValue.split(',')) {
        if (!budget.take()) break;
        final instant = _parseDate(value, property, master)?.instant();
        if (instant != null) timing.exclusions.add(instant);
      }
    }
    for (final property in master.properties('RDATE')) {
      for (final item in icalDateList(property)) {
        if (!budget.take()) break;
        final date = _parseDate(item.start, property, master);
        if (date == null || date.allDay != start.allDay) continue;
        var span = timing.duration;
        if (item.end case final end?) {
          try {
            if (isIcalDuration(end)) {
              span = IcalDuration.parse(end);
            } else if (_parseDate(end, property, master) case final until?) {
              final elapsed = until.instant()!.difference(date.instant()!);
              if (!elapsed.isNegative) span = IcalDuration(elapsed: elapsed);
            }
          } on FormatException {
            continue;
          }
        }
        timing.rdates.add((date.instant()!, date, span));
      }
    }
    for (final property in master.properties('RRULE')) {
      try {
        timing.rules.add(EventRule.parse(property.rawValue, start));
      } on FormatException {
        continue;
      } on ArgumentError {
        continue;
      } on AssertionError {
        continue;
      } on UnsupportedError {
        continue;
      }
    }
    return timing;
  }

  CalendarEvent? at(DateTime anchor) {
    final day = _start?.allDay == true
        ? dayOf(anchor)
        : dayOf(tz.TZDateTime.from(anchor, zone));
    return _events(
      _Query(day, shiftDays(day, 1), zone),
      anchor: anchor,
    ).singleOrNull;
  }

  Iterable<CalendarEvent> _events(_Query query, {DateTime? anchor}) sync* {
    final master = _master;
    if (master == null || _start == null) {
      yield* anchor == null
          ? standaloneEvents(query)
          : standaloneEvents().where((event) => event.source!.anchor == anchor);
      return;
    }
    if (hiddenAsCancelled(master)) return;
    final timing = _timing;
    final start = timing.start;
    final duration = timing.duration;
    final displacement = timing.displacement;
    final earliest = query.start(start.allDay).subtract(displacement);
    final latest = query.end(start.allDay).add(displacement);
    final occurrences = <DateTime, (IcalDate, IcalDuration)>{
      start.instant()!: (start, duration),
    };
    for (final (instant, date, span) in timing.rdates) {
      if (!timing.exact.containsKey(instant) &&
          (!instant.isBefore(latest) || span.end(date).isBefore(earliest))) {
        continue;
      }
      if (occurrences.length >= 30000 && !occurrences.containsKey(instant)) {
        query.truncated = true;
        continue;
      }
      occurrences[instant] = (date, span);
    }
    final budget = ExpansionBudget(remaining: timing.budget.remaining)
      ..truncated = timing.budget.truncated;
    for (final rule in timing.rules) {
      if (anchor != null &&
          (anchor == start.instant()! || timing.exact.containsKey(anchor))) {
        break;
      }
      // A nominal day lasts 25 hours across a clock change.
      final from = query
          .start(start.allDay)
          .subtract(timing.longest + displacement + const Duration(hours: 2));
      final to = query.end(start.allDay).add(displacement);
      try {
        for (final candidate in rule.starts(start, from, to, budget: budget)) {
          if (occurrences.length >= 30000) {
            query.truncated = true;
            break;
          }
          occurrences.putIfAbsent(
            candidate.instant()!,
            () => (candidate, duration),
          );
        }
      } on FormatException {
        continue;
      } on ArgumentError {
        continue;
      } on AssertionError {
        continue;
      } on UnsupportedError {
        continue;
      }
    }
    query.truncated |= budget.truncated;
    for (final MapEntry(key: key, value: (node, date, own))
        in timing.exact.entries) {
      if (anchor != null && anchor != key) continue;
      if (hiddenAsCancelled(node) ||
          timing.exclusions.contains(key) &&
              node.property('RECURRENCE-ID')?.parameter('RANGE') != null) {
        continue;
      }
      final range = timing.rangeAt(key);
      if (range != null && hiddenAsCancelled(range.$2)) continue;
      final span = own ?? occurrences[key]?.$2 ?? duration;
      if (_event(anchor == null ? query : null, node, date, span, anchor: key)
          case final event?) {
        yield event;
      }
    }
    for (final MapEntry(key: key, value: (date, span)) in occurrences.entries) {
      if (anchor != null && anchor != key) continue;
      if (timing.exclusions.contains(key) || timing.exact.containsKey(key)) {
        continue;
      }
      final range = timing.rangeAt(key);
      if (range != null && hiddenAsCancelled(range.$2)) continue;
      final event = range == null
          ? _event(anchor == null ? query : null, master, date, span)
          : _event(
              anchor == null ? query : null,
              range.$2,
              date.at(date.wall.add(range.$3)),
              range.$4,
              anchor: key,
            );
      if (event != null) yield event;
    }
  }
}

String _searchText(String text) => text
    .toLowerCase()
    .replaceAll(_combiningMarks, '')
    .replaceAllMapped(_accentedLetters, (match) => _baseLetters[match[0]]!);

final _combiningMarks = RegExp(r'\p{Mn}', unicode: true);
final _baseLetters = {
  for (final [base, variants]
      in _canonicalAccents
          .trim()
          .split(RegExp(r'\s+'))
          .map((group) => group.split(':')))
    for (final rune in variants.runes) String.fromCharCode(rune): base,
};
final _accentedLetters = RegExp('[${_baseLetters.keys.join()}]', unicode: true);

const _canonicalAccents = '''
<:≮ =:≠ >:≯ a:àáâãäåāăąǎǟǡǻȁȃȧḁạảấầẩẫậắằẳẵặ b:ḃḅḇ c:çćĉċčḉ d:ďḋḍḏḑḓ
e:èéêëēĕėęěȅȇȩḕḗḙḛḝẹẻẽếềểễệ f:ḟ g:ĝğġģǧǵḡ h:ĥȟḣḥḧḩḫẖ i:ìíîïĩīĭįǐȉȋḭḯỉị j:ĵǰ
k:ķǩḱḳḵ l:ĺļľḷḹḻḽ m:ḿṁṃ n:ñńņňǹṅṇṉṋ o:òóôõöōŏőơǒǫǭȍȏȫȭȯȱṍṏṑṓọỏốồổỗộớờởỡợ
p:ṕṗ r:ŕŗřȑȓṙṛṝṟ s:śŝşšșṡṣṥṧṩ t:ţťțṫṭṯṱẗ u:ùúûüũūŭůűųưǔǖǘǚǜȕȗṳṵṷṹṻụủứừửữự
v:ṽṿ w:ŵẁẃẅẇẉẘ x:ẋẍ y:ýÿŷȳẏẙỳỵỷỹ z:źżžẑẓẕ ¨:΅῁῭΅ æ:ǣǽ ø:ǿ ſ:ẛ ʒ:ǯ
α:άἀἁἂἃἄἅἆἇὰάᾀᾁᾂᾃᾄᾅᾆᾇᾰᾱᾲᾳᾴᾶᾷ ε:έἐἑἒἓἔἕὲέ η:ήἠἡἢἣἤἥἦἧὴήᾐᾑᾒᾓᾔᾕᾖᾗῂῃῄῆῇ
ι:ΐίϊἰἱἲἳἴἵἶἷὶίῐῑῒΐῖῗ ο:όὀὁὂὃὄὅὸό ρ:ῤῥ υ:ΰϋύὐὑὒὓὔὕὖὗὺύῠῡῢΰῦῧ
ω:ώὠὡὢὣὤὥὦὧὼώᾠᾡᾢᾣᾤᾥᾦᾧῲῳῴῶῷ ϒ:ϓϔ а:ӑӓ г:ѓ е:ѐёӗ ж:ӂӝ з:ӟ и:йѝӣӥ к:ќ о:ӧ
у:ўӯӱӳ ч:ӵ ы:ӹ э:ӭ і:ї ѵ:ѷ ә:ӛ ө:ӫ א:אַאָאּ ב:בּבֿ ג:גּ ד:דּ ה:הּ ו:וּוֹ ז:זּ ט:טּ י:יִיּ
ך:ךּ כ:כּכֿ ל:לּ מ:מּ נ:נּ ס:סּ ף:ףּ פ:פּפֿ צ:צּ ק:קּ ר:רּ ש:שׁשׂשּׁשּׂשּ ת:תּ ײ:ײַ ا:آأإ و:ؤ ي:ئ
ہ:ۂ ے:ۓ ە:ۀ क:क़ ख:ख़ ग:ग़ ज:ज़ ड:ड़ ढ:ढ़ न:ऩ फ:फ़ य:य़ र:ऱ ळ:ऴ ড:ড় ঢ:ঢ় য:য় ਖ:ਖ਼ ਗ:ਗ਼
ਜ:ਜ਼ ਫ:ਫ਼ ਲ:ਲ਼ ਸ:ਸ਼ ଡ:ଡ଼ ଢ:ଢ଼ େ:ୈ ೂ:ೊ ೂೕ:ೋ ೕ:ೀೇ ೖ:ೈ ෙ:ේ ො:ෝ ཀ:ཀྵ ག:གྷ ཌ:ཌྷ ད:དྷ བ:བྷ
ཛ:ཛྷ ဥ:ဦ ᬵ:ᬻᬽᭃ ᾿:῍῎῏ ῾:῝῞῟ ←:↚ →:↛ ↔:↮ ⇐:⇍ ⇒:⇏ ⇔:⇎ ∃:∄ ∈:∉ ∋:∌ ∣:∤ ∥:∦ ∼:≁
≃:≄ ≅:≇ ≈:≉ ≍:≭ ≡:≢ ≤:≰ ≥:≱ ≲:≴ ≳:≵ ≶:≸ ≷:≹ ≺:⊀ ≻:⊁ ≼:⋠ ≽:⋡ ⊂:⊄ ⊃:⊅ ⊆:⊈ ⊇:⊉
⊑:⋢ ⊒:⋣ ⊢:⊬ ⊨:⊭ ⊩:⊮ ⊫:⊯ ⊲:⋪ ⊳:⋫ ⊴:⋬ ⊵:⋭ ⫝:⫝̸ う:ゔ か:が き:ぎ く:ぐ け:げ こ:ご さ:ざ し:じ
す:ず せ:ぜ そ:ぞ た:だ ち:ぢ つ:づ て:で と:ど は:ばぱ ひ:びぴ ふ:ぶぷ へ:べぺ ほ:ぼぽ ゝ:ゞ ウ:ヴ カ:ガ キ:ギ
ク:グ ケ:ゲ コ:ゴ サ:ザ シ:ジ ス:ズ セ:ゼ ソ:ゾ タ:ダ チ:ヂ ツ:ヅ テ:デ ト:ド ハ:バパ ヒ:ビピ フ:ブプ ヘ:ベペ
ホ:ボポ ワ:ヷ ヰ:ヸ ヱ:ヹ ヲ:ヺ ヽ:ヾ 𐗒:𐗉 𐗚:𐗤 𑂙:𑂚 𑂛:𑂜 𑂥:𑂫 𑎄:𑎅 𑒹:𑒻
''';

bool hiddenAsCancelled(IcalComponent node) =>
    node.property('STATUS')?.rawValue.toUpperCase() == 'CANCELLED' &&
    node.property('X-EASYCALENDAR-KEEP-CANCELLED')?.rawValue != 'TRUE';
