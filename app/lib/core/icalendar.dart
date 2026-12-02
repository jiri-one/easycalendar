import 'dart:convert';

const maxCalendarBytes = 8 * 1024 * 1024;
const maxCalendarLine = 256 * 1024;
const _maxCalendarLines = 150000;
const _maxCalendarComponents = 16000;
const _maxCalendarDepth = 16;

class CalendarInputLimit implements Exception {
  const CalendarInputLimit();
}

bool sameIcalendarContent(List<int> left, List<int> right) =>
    latin1.decode(left).replaceAll('\r\n', '\n') ==
    latin1.decode(right).replaceAll('\r\n', '\n');

bool sameDavCalendarContent(List<int> left, List<int> right) {
  if (sameIcalendarContent(left, right)) return true;
  String? fingerprint(List<int> bytes) {
    final document = IcalDocument.parse(decodeIcalendar(bytes));
    if (!document.wellFormed) return null;
    List<Object?> children(Iterable<IcalNode> nodes) => [
      for (final node in nodes)
        if (node is! IcalLiteral)
          switch (node) {
            IcalComponent() => [node.name, children(node.children)],
            IcalProperty() => [
              node.name,
              node.rawValue,
              [
                for (final parameter in node.parameters)
                  if (parameter.name != 'SCHEDULE-STATUS' ||
                      !const {'ATTENDEE', 'ORGANIZER'}.contains(node.name))
                    jsonEncode([parameter.name, _parameterValues(parameter)]),
              ]..sort(),
            ],
            IcalDocument() => children(node.children),
            IcalLiteral() => throw StateError('Expected iCalendar content'),
          },
    ];
    return jsonEncode(children(document.children));
  }

  try {
    final expected = fingerprint(left);
    return expected != null && expected == fingerprint(right);
  } on FormatException {
    return false;
  } on CalendarInputLimit {
    return false;
  }
}

// `"a,b"` is one value and `a,b` two, so commas split only outside quotes.
List<String> _parameterValues(IcalParameter parameter) {
  final raw = parameter.rawValue;
  final values = <String>[];
  var start = 0;
  var quoted = false;
  for (var index = 0; index < raw.length; index++) {
    final unit = raw.codeUnitAt(index);
    if (unit == 0x22) {
      quoted = !quoted;
    } else if (unit == 0x2c && !quoted) {
      values.add(raw.substring(start, index));
      start = index + 1;
    }
  }
  values.add(raw.substring(start));
  return [
    for (final value in values) IcalParameter(parameter.name, value).value,
  ];
}

String decodeIcalendar(List<int> bytes) {
  if (bytes.length > maxCalendarBytes) throw const CalendarInputLimit();
  final bom =
      bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf;
  try {
    return '${bom ? '\uFEFF' : ''}${utf8.decode(bytes)}';
  } on FormatException {
    final data = bom ? bytes.sublist(3) : bytes;
    utf8.decode(_unfoldBytes(data));
    // Unpaired low surrogates retain the physical octets across tree edits.
    return '${bom ? '\uFEFF' : ''}${String.fromCharCodes(data.map((byte) => byte < 128 ? byte : 0xdc00 + byte))}';
  }
}

final _rawOctets = RegExp(r'[\uDC80-\uDCFF]');

List<int> encodeIcalendar(String raw) {
  final bytes = <int>[];
  var start = 0;
  for (final match in _rawOctets.allMatches(raw)) {
    final index = match.start;
    if (index > 0 &&
        raw.codeUnitAt(index - 1) >= 0xd800 &&
        raw.codeUnitAt(index - 1) <= 0xdbff) {
      continue;
    }
    bytes.addAll(utf8.encode(raw.substring(start, index)));
    bytes.add(raw.codeUnitAt(index) - 0xdc00);
    start = index + 1;
  }
  bytes.addAll(utf8.encode(raw.substring(start)));
  return bytes;
}

List<int> _unfoldBytes(List<int> bytes) {
  final unfolded = <int>[];
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == 13 || bytes[i] == 10) {
      var next = i + 1;
      if (bytes[i] == 13 && next < bytes.length && bytes[next] == 10) next++;
      if (next < bytes.length && (bytes[next] == 32 || bytes[next] == 9)) {
        i = next;
        continue;
      }
    }
    unfolded.add(bytes[i]);
  }
  return unfolded;
}

sealed class IcalNode {
  const IcalNode();

  String serialize();
}

class IcalLiteral extends IcalNode {
  const IcalLiteral(this.raw);

  final String raw;

  @override
  String serialize() => raw;
}

class IcalParameter {
  const IcalParameter(this.name, this.rawValue);

  final String name;
  final String rawValue;

  String get value {
    final unquoted = rawValue.startsWith('"') && rawValue.endsWith('"')
        ? rawValue.substring(1, rawValue.length - 1)
        : rawValue;
    return unquoted.replaceAllMapped(RegExp(r'\^(\^|n|\x27)'), (match) {
      return switch (match[1]) {
        '^' => '^',
        'n' => '\n',
        _ => '"',
      };
    });
  }
}

class IcalProperty extends IcalNode {
  IcalProperty._(
    this.name,
    this.header,
    this.rawValue,
    this._raw,
    this.parameters,
  );

  factory IcalProperty.value(
    String header,
    String value, {
    String ending = '\r\n',
  }) {
    if (header.contains(RegExp(r'[\r\n]')) ||
        value.contains(RegExp(r'[\r\n]'))) {
      throw ArgumentError('Invalid iCalendar content line');
    }
    return _parse(_fold('$header:$value', ending) + ending)!;
  }

  static IcalProperty? _parse(String raw) {
    final joined = raw
        .replaceAll(RegExp(r'(\r\n|\r|\n)[ \t]'), '')
        .replaceFirst(RegExp(r'(\r\n|\r|\n)$'), '');
    final unfolded = _rawOctets.hasMatch(joined)
        ? utf8.decode(encodeIcalendar(joined))
        : joined;
    final colon = _outsideQuotes(unfolded, ':');
    if (colon < 1) return null;
    final header = unfolded.substring(0, colon);
    final semicolon = header.indexOf(';');
    final name = (semicolon < 0 ? header : header.substring(0, semicolon))
        .toUpperCase();
    if (!RegExp(r'^[A-Z0-9.-]+$').hasMatch(name)) return null;
    final parameters = <IcalParameter>[];
    var offset = semicolon;
    while (offset != -1) {
      final end = _outsideQuotes(header, ';', offset + 1);
      final field = header.substring(offset + 1, end < 0 ? null : end);
      final equal = field.indexOf('=');
      if (equal > 0) {
        parameters.add(
          IcalParameter(
            field.substring(0, equal).toUpperCase(),
            field.substring(equal + 1),
          ),
        );
      }
      offset = end;
    }
    return IcalProperty._(
      name,
      header,
      unfolded.substring(colon + 1),
      raw,
      List.unmodifiable(parameters),
    );
  }

  final String name;
  final String header;
  final String rawValue;
  final String _raw;
  final List<IcalParameter> parameters;

  String? parameter(String name) {
    for (final parameter in parameters) {
      if (parameter.name == name.toUpperCase()) return parameter.value;
    }
    return null;
  }

  String get text =>
      rawValue.replaceAllMapped(RegExp(r'\\([nN,;\\])'), (match) {
        return switch (match[1]) {
          'n' || 'N' => '\n',
          final String value => value,
          _ => '',
        };
      });

  IcalProperty withRawValue(String value) {
    if (value == rawValue) return this;
    if (name == 'BEGIN' || name == 'END' || value.contains(RegExp(r'[\r\n]'))) {
      throw ArgumentError('Invalid iCalendar property replacement');
    }
    final ending = RegExp(r'(\r\n|\r|\n)$').firstMatch(_raw)?.group(0) ?? '';
    return IcalProperty._(
      name,
      header,
      value,
      _fold('$header:$value', ending.isEmpty ? '\r\n' : ending) + ending,
      parameters,
    );
  }

  @override
  String serialize() => _raw;
}

class IcalComponent extends IcalNode {
  IcalComponent._(this._begin, Iterable<IcalNode> children, this._end)
    : children = List.unmodifiable(children);

  final IcalProperty _begin;
  final IcalProperty? _end;
  final List<IcalNode> children;

  factory IcalComponent.create(String name, Iterable<IcalNode> children) =>
      IcalComponent._(
        IcalProperty.value('BEGIN', name),
        children,
        IcalProperty.value('END', name),
      );

  String get name => _begin.rawValue.toUpperCase();

  String get lineEnding =>
      RegExp(r'(\r\n|\r|\n)$').firstMatch(_begin.serialize())?.group(0) ??
      '\r\n';

  bool get wellFormed =>
      _end != null &&
      children.every(
        (node) => switch (node) {
          IcalComponent() => node.wellFormed,
          IcalProperty() =>
            node.name != 'END' && !_forbiddenControls.hasMatch(node.rawValue),
          IcalLiteral(:final raw) => raw.trim().isEmpty,
          _ => false,
        },
      );

  IcalComponent withChildren(Iterable<IcalNode> nodes) =>
      IcalComponent._(_begin, nodes, _end);

  IcalComponent adding(Iterable<IcalNode> nodes) {
    final list = children.toList();
    final component = list.indexWhere((node) => node is IcalComponent);
    list.insertAll(component < 0 ? list.length : component, nodes);
    return withChildren(list);
  }

  IcalComponent setting(String name, String? value, {String? header}) {
    final current = property(name);
    if (current == null && value == null) return this;
    final replacement = value == null
        ? null
        : current != null && (header == null || header == current.header)
        ? current.withRawValue(value)
        : IcalProperty.value(header ?? name, value, ending: lineEnding);
    if (current == null) return adding([replacement!]);
    return withChildren([
      for (final node in children)
        if (identical(current, node)) ?replacement else node,
    ]);
  }

  Iterable<IcalComponent> components(String name) =>
      children.whereType<IcalComponent>().where((node) => node.name == name);

  Iterable<IcalProperty> properties(String name) =>
      children.whereType<IcalProperty>().where((node) => node.name == name);

  IcalProperty? property(String name) => properties(name).firstOrNull;

  IcalComponent replacing(IcalNode original, IcalNode replacement) {
    final index = children.indexOf(original);
    if (index < 0) throw ArgumentError('Node is not a child of this component');
    return IcalComponent._(
      _begin,
      children.toList()..[index] = replacement,
      _end,
    );
  }

  @override
  String serialize() =>
      _begin.serialize() +
      children.map((node) => node.serialize()).join() +
      (_end?.serialize() ?? '');
}

class IcalDocument extends IcalNode {
  IcalDocument._(Iterable<IcalNode> children)
    : children = List.unmodifiable(children);

  factory IcalDocument.parse(String raw) {
    final root = <IcalNode>[];
    if (raw.startsWith('\uFEFF')) {
      root.add(const IcalLiteral('\uFEFF'));
      raw = raw.substring(1);
    }
    if (raw.length > maxCalendarBytes) throw const CalendarInputLimit();
    final stack = <(IcalProperty, List<IcalNode>)>[];
    var components = 0;
    List<IcalNode> current() => stack.isEmpty ? root : stack.last.$2;
    for (final line in _logicalLines(raw)) {
      final property = IcalProperty._parse(line);
      if (property == null) {
        current().add(IcalLiteral(line));
      } else if (property.name == 'BEGIN') {
        if (++components > _maxCalendarComponents ||
            stack.length >= _maxCalendarDepth) {
          throw const CalendarInputLimit();
        }
        stack.add((property, []));
      } else if (property.name == 'END' &&
          stack.isNotEmpty &&
          stack.last.$1.rawValue.toUpperCase() ==
              property.rawValue.toUpperCase()) {
        final (begin, children) = stack.removeLast();
        current().add(IcalComponent._(begin, children, property));
      } else {
        current().add(property);
      }
    }
    while (stack.isNotEmpty) {
      final (begin, children) = stack.removeLast();
      current().add(IcalComponent._(begin, children, null));
    }
    return IcalDocument._(root);
  }

  final List<IcalNode> children;

  bool get wellFormed =>
      calendars.length == 1 &&
      children.every(
        (node) => switch (node) {
          IcalComponent() => node.name == 'VCALENDAR' && node.wellFormed,
          IcalLiteral(:final raw) => raw.trim().isEmpty,
          _ => false,
        },
      );

  Iterable<IcalComponent> get calendars => children
      .whereType<IcalComponent>()
      .where((node) => node.name == 'VCALENDAR');

  IcalDocument replacing(IcalComponent original, IcalComponent replacement) {
    final index = children.indexOf(original);
    if (index < 0) {
      throw ArgumentError('Component is not a child of this document');
    }
    return IcalDocument._(children.toList()..[index] = replacement);
  }

  @override
  String serialize() => children.map((node) => node.serialize()).join();
}

Iterable<String> _logicalLines(String raw) sync* {
  final breaks = RegExp(r'\r\n|\r|\n');
  var start = 0;
  var count = 0;
  for (final match in breaks.allMatches(raw)) {
    final next = match.end;
    if (++count > _maxCalendarLines || next - start > maxCalendarLine) {
      throw const CalendarInputLimit();
    }
    if (next < raw.length && (raw[next] == ' ' || raw[next] == '\t')) continue;
    yield raw.substring(start, next);
    start = next;
  }
  if (raw.length - start > maxCalendarLine) throw const CalendarInputLimit();
  if (start < raw.length) yield raw.substring(start);
}

int _outsideQuotes(String line, String token, [int start = 0]) {
  var quoted = false;
  for (var i = start; i < line.length; i++) {
    final char = line[i];
    if (char == '"') {
      quoted = !quoted;
    } else if (!quoted && char == token) {
      return i;
    }
  }
  return -1;
}

final _forbiddenControls = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');

String _fold(String line, String ending) {
  final result = StringBuffer();
  var width = 0;
  for (final rune in line.runes) {
    final char = String.fromCharCode(rune);
    final bytes = utf8.encode(char).length;
    if (width + bytes > 75) {
      result.write('$ending ');
      width = 1;
    }
    result.write(char);
    width += bytes;
  }
  return result.toString();
}

// CATEGORIES and similar lists separate values with commas that are not escaped.
List<String> icalTextList(String raw) {
  final values = <String>[];
  final value = StringBuffer();
  var escaped = false;
  for (final unit in raw.split('')) {
    if (escaped) {
      value.write(unit == 'n' || unit == 'N' ? '\n' : unit);
      escaped = false;
    } else if (unit == r'\') {
      escaped = true;
    } else if (unit == ',') {
      values.add(value.toString());
      value.clear();
    } else {
      value.write(unit);
    }
  }
  values.add(value.toString());
  return values;
}

Iterable<({String value, String start, String? end})> icalDateList(
  IcalProperty property,
) sync* {
  for (final value in property.rawValue.split(',')) {
    final parts = value.split('/');
    yield (
      value: value,
      start: parts.first,
      end: parts.length == 2 ? parts.last : null,
    );
  }
}

bool isIcalDuration(String value) =>
    value.toUpperCase().startsWith(RegExp(r'\+?P'));

String escapeIcalText(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll(RegExp(r'\r\n|\r|\n'), r'\n')
    .replaceAll(',', r'\,')
    .replaceAll(';', r'\;');
