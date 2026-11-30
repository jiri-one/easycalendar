import 'dart:convert';

String decodeIcalendar(List<int> bytes) {
  final bom =
      bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf;
  return '${bom ? '\uFEFF' : ''}${utf8.decode(bytes)}';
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

  static IcalProperty? _parse(String raw) {
    final unfolded = raw
        .replaceAll(RegExp(r'(\r\n|\r|\n)[ \t]'), '')
        .replaceFirst(RegExp(r'(\r\n|\r|\n)$'), '');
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

  String get name => _begin.rawValue.toUpperCase();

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
    final stack = <(IcalProperty, List<IcalNode>)>[];
    List<IcalNode> current() => stack.isEmpty ? root : stack.last.$2;
    for (final line in _logicalLines(raw)) {
      final property = IcalProperty._parse(line);
      if (property == null) {
        current().add(IcalLiteral(line));
      } else if (property.name == 'BEGIN') {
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
  for (final match in breaks.allMatches(raw)) {
    final next = match.end;
    if (next < raw.length && (raw[next] == ' ' || raw[next] == '\t')) continue;
    yield raw.substring(start, next);
    start = next;
  }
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
