import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'icalendar.dart';
import 'recurrence.dart';

class EventIndex {
  EventIndex(CalendarSnapshot snapshot, this.zone) {
    final calendars = {
      for (final calendar in snapshot.calendars)
        if (calendar.visible) calendar.href: calendar,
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
      }
      if (!document.wellFormed) continue;
      var index = 0;
      for (final root in document.calendars) {
        for (final component in root.components('VEVENT')) {
          final uid =
              component.property('UID')?.rawValue ??
              '${resource.href}#${index++}';
          series
              .putIfAbsent((calendar.href, uid), () => _Series(calendar, zone))
              .add(component, resource);
        }
      }
    }
    _series = series.values.toList();
  }

  final tz.Location zone;
  late final List<_Series> _series;

  DateTime displayTime(DateTime instant) => tz.TZDateTime.from(instant, zone);

  List<CalendarEvent> between(DateTime first, DateTime last) {
    final query = _Query(first, last, zone);
    return [for (final series in _series) ...series.events(query)]
      ..sort(_compare);
  }

  List<CalendarEvent> search(String input, DateTime today) {
    final terms = _searchText(input.trim()).split(RegExp(r'\s+'));
    if (terms.first.isEmpty) return [];
    bool matches(CalendarEvent event) => terms.every(
      _searchText('${event.title} ${event.location} ${event.notes}').contains,
    );
    final query = _Query(shiftDays(today, -365), shiftDays(today, 366), zone);
    final hits = <CalendarEvent>[];
    for (final series in _series) {
      if (!series.mightMatch(terms)) continue;
      final occurrences = series.events(query).where(matches).toList()
        ..sort(_compare);
      final upcoming = occurrences
          .where((event) => !dayOf(event.start).isBefore(today))
          .firstOrNull;
      final best =
          upcoming ??
          occurrences.lastOrNull ??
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

  final DateTime first;
  final DateTime last;
  final DateTime firstInstant;
  final DateTime lastInstant;

  DateTime start(bool allDay) => allDay ? first : firstInstant;
  DateTime end(bool allDay) => allDay ? last : lastInstant;

  bool includes(CalendarEvent event) =>
      event.start.isBefore(end(event.allDay)) &&
      (event.end.isAfter(start(event.allDay)) ||
          event.start.isAtSameMomentAs(event.end) &&
              !event.start.isBefore(start(event.allDay)));
}

class _Series {
  _Series(this.calendar, this.zone);

  final CalendarInfo calendar;
  final tz.Location zone;
  IcalComponent? _master;
  final _resources = <IcalComponent, CalendarResource>{};
  final List<IcalComponent> _exceptions = [];

  void add(IcalComponent component, CalendarResource resource) {
    _resources[component] = resource;
    if (component.property('RECURRENCE-ID') == null) {
      _master ??= component;
    } else {
      _exceptions.add(component);
    }
  }

  bool mightMatch(List<String> terms) {
    final text = _searchText(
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
    return terms.every(text.contains);
  }

  bool _cancelled(IcalComponent node) =>
      node.property('STATUS')?.rawValue.toUpperCase() == 'CANCELLED';

  IcalDate? _date(IcalComponent node, String name) {
    final property = node.property(name);
    return property == null ? null : _parseDate(property.rawValue, property);
  }

  IcalDate? _parseDate(String raw, IcalProperty property) {
    try {
      return IcalDate.parse(
        raw,
        zone,
        tzid: property.parameter('TZID'),
        dateOnly: property.parameter('VALUE')?.toUpperCase() == 'DATE'
            ? true
            : null,
      );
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

  CalendarEvent _event(
    IcalComponent node,
    IcalDate date,
    IcalDuration duration, {
    DateTime? anchor,
  }) {
    final start = date.instant()!;
    final end = duration.end(date);
    String text(String name) =>
        node.property(name)?.text ?? _master?.property(name)?.text ?? '';
    return CalendarEvent(
      calendar: calendar,
      start: date.allDay ? start : tz.TZDateTime.from(start, zone),
      end: date.allDay ? end : tz.TZDateTime.from(end, zone),
      allDay: date.allDay,
      title: text('SUMMARY'),
      location: text('LOCATION'),
      notes: text('DESCRIPTION'),
      source: EventSource(
        _resources[node]!,
        _master ?? node,
        node,
        anchor ?? _date(node, 'RECURRENCE-ID')?.instant() ?? start,
      ),
    );
  }

  Iterable<CalendarEvent> standaloneEvents() sync* {
    for (final node in [?_master, ..._exceptions]) {
      if (_cancelled(node)) continue;
      final start = _date(node, 'DTSTART') ?? _date(node, 'RECURRENCE-ID');
      if (start == null) continue;
      final duration =
          _duration(node, start) ?? IcalDuration(days: start.allDay ? 1 : 0);
      yield _event(node, start, duration);
    }
  }

  Iterable<CalendarEvent> events(_Query query) sync* {
    final master = _master;
    if (master == null || _date(master, 'DTSTART') == null) {
      yield* standaloneEvents().where(query.includes);
      return;
    }
    if (_cancelled(master)) return;
    final start = _date(master, 'DTSTART')!;
    final duration =
        _duration(master, start) ?? IcalDuration(days: start.allDay ? 1 : 0);
    final exact = <DateTime, (IcalComponent, IcalDate)>{};
    final ranges = <(DateTime, IcalComponent, Duration, IcalDuration)>[];
    var displacement = Duration.zero;
    var longest = duration.approximate;
    for (final node in _exceptions) {
      final id = _date(node, 'RECURRENCE-ID');
      if (id == null || id.allDay != start.allDay) continue;
      final key = id.instant()!;
      final newStart = _date(node, 'DTSTART') ?? id;
      exact[key] = (node, newStart);
      if (node.property('RECURRENCE-ID')?.parameter('RANGE')?.toUpperCase() ==
          'THISANDFUTURE') {
        final original = start.allDay
            ? id.wall
            : wallClock(tz.TZDateTime.from(key, start.zone));
        final moved = start.allDay
            ? newStart.wall
            : wallClock(tz.TZDateTime.from(newStart.instant()!, start.zone));
        final delta = moved.difference(original);
        final newDuration = _duration(node, newStart) ?? duration;
        if (delta.abs() > displacement) displacement = delta.abs();
        if (newDuration.approximate > longest) {
          longest = newDuration.approximate;
        }
        ranges.add((key, node, delta, newDuration));
      }
    }
    ranges.sort((a, b) => a.$1.compareTo(b.$1));
    final exclusions = {
      for (final property in master.properties('EXDATE'))
        for (final value in property.rawValue.split(','))
          ?_parseDate(value, property)?.instant(),
    };
    final occurrences = <DateTime, (IcalDate, IcalDuration)>{
      start.instant()!: (start, duration),
    };
    for (final property in master.properties('RDATE')) {
      for (final value in property.rawValue.split(',')) {
        final parts = value.split('/');
        final date = _parseDate(parts.first, property);
        if (date == null || date.allDay != start.allDay) continue;
        var span = duration;
        if (parts.length == 2) {
          try {
            if (parts[1].startsWith('P') || parts[1].startsWith('+P')) {
              span = IcalDuration.parse(parts[1]);
            } else if (_parseDate(parts[1], property) case final end?) {
              final elapsed = end.instant()!.difference(date.instant()!);
              if (!elapsed.isNegative) span = IcalDuration(elapsed: elapsed);
            }
          } on FormatException {
            continue;
          }
        }
        occurrences[date.instant()!] = (date, span);
      }
    }
    for (final property in master.properties('RRULE')) {
      final from = query
          .start(start.allDay)
          .subtract(
            longest +
                displacement +
                (start.allDay ? Duration.zero : const Duration(hours: 2)),
          );
      final to = query.end(start.allDay).add(displacement);
      try {
        final rule = EventRule.parse(property.rawValue, start);
        for (final candidate in rule.starts(start, from, to).take(20000)) {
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
    for (final MapEntry(key: key, value: (node, date)) in exact.entries) {
      if (_cancelled(node)) continue;
      final span = _duration(node, date) ?? occurrences[key]?.$2 ?? duration;
      final event = _event(node, date, span, anchor: key);
      if (query.includes(event)) yield event;
    }
    for (final MapEntry(key: key, value: (date, span)) in occurrences.entries) {
      if (exclusions.contains(key) || exact.containsKey(key)) continue;
      final range = ranges.where((range) => !range.$1.isAfter(key)).lastOrNull;
      if (range != null && _cancelled(range.$2)) continue;
      final event = range == null
          ? _event(master, date, span)
          : _event(
              range.$2,
              date.at(date.wall.add(range.$3)),
              range.$4,
              anchor: key,
            );
      if (query.includes(event)) yield event;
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
