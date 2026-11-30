import 'calendar.dart';
import 'icalendar.dart';

List<IcalComponent> importCalendarObjects(List<int> bytes) {
  final document = IcalDocument.parse(decodeIcalendar(bytes));
  if (document.calendars.isEmpty ||
      document.children.any(
        (node) => switch (node) {
          IcalComponent() => node.name != 'VCALENDAR' || !node.wellFormed,
          IcalLiteral(:final raw) => raw.trim().isNotEmpty,
          _ => true,
        },
      )) {
    throw const FormatException('Invalid calendar file');
  }
  final objects = <IcalComponent>[];
  for (final root in document.calendars) {
    final series = <String, List<IcalComponent>>{};
    for (final event in root.components('VEVENT')) {
      final uid = event.properties('UID').singleOrNull?.rawValue;
      if (uid == null || uid.isEmpty) {
        throw const FormatException('Calendar event has no unique UID');
      }
      series.putIfAbsent(uid, () => []).add(event);
    }
    for (final events in series.values) {
      if (events
              .where((event) => event.property('RECURRENCE-ID') == null)
              .length !=
          1) {
        throw const FormatException('Calendar series has no unique master');
      }
      objects.add(
        root.withChildren([
          for (final child in root.children)
            if (child is IcalComponent)
              if (child.name == 'VTIMEZONE' || events.contains(child))
                child
              else
                ...const <IcalNode>[]
            else if (child is! IcalProperty || child.name != 'METHOD')
              child,
        ]),
      );
    }
  }
  if (objects.isEmpty) {
    throw const FormatException('Calendar file has no events');
  }
  return objects;
}

String calendarExport(Iterable<CalendarResource> resources) {
  final roots = [for (final resource in resources) _exportRoot(resource)];
  final reserved = {
    for (final root in roots)
      for (final zone in root.components('VTIMEZONE')) _zoneId(zone),
  };
  final signatures = <(String, String), String>{};
  final zones = <IcalComponent>[];
  final children = <IcalComponent>[];
  var suffix = 1;
  for (final root in roots) {
    final aliases = <String, String>{};
    for (final zone in root.components('VTIMEZONE')) {
      final id = _zoneId(zone);
      if (aliases.containsKey(id)) {
        throw const FormatException(
          'A resource defines the same time zone twice',
        );
      }
      final key = (id, zone.serialize());
      aliases[id] = signatures.putIfAbsent(key, () {
        var unique = id;
        if (signatures.containsValue(id)) {
          do {
            unique = 'EasyCalendar-${suffix++}/$id';
          } while (!reserved.add(unique));
        }
        zones.add(zone.setting('TZID', escapeIcalText(unique)));
        return unique;
      });
    }
    for (final node in root.children.whereType<IcalComponent>()) {
      if (node.name != 'VTIMEZONE') children.add(_exportAliases(node, aliases));
    }
  }
  return IcalComponent.create('VCALENDAR', [
    IcalProperty.value('PRODID', '-//EasyCalendar//EasyCalendar//EN'),
    IcalProperty.value('VERSION', '2.0'),
    ...zones,
    ...children,
  ]).serialize();
}

IcalComponent _exportRoot(CalendarResource resource) {
  final document = resource.parse();
  if (!document.wellFormed) {
    throw const FormatException('Calendar has an invalid resource');
  }
  return document.calendars.single;
}

String _zoneId(IcalComponent zone) =>
    zone.property('TZID')?.text ??
    (throw const FormatException('Time zone ID is missing'));

IcalComponent _exportAliases(IcalComponent node, Map<String, String> aliases) =>
    node.withChildren([
      for (final child in node.children)
        switch (child) {
          IcalComponent() => _exportAliases(child, aliases),
          IcalProperty() => _aliasProperty(child, aliases, node.lineEnding),
          _ => child,
        },
    ]);

IcalProperty _aliasProperty(
  IcalProperty property,
  Map<String, String> aliases,
  String lineEnding,
) {
  final old = property.parameter('TZID');
  final id = aliases[old];
  if (id == null || id == old) return property;
  return IcalProperty.value(
    [
      property.header.split(';').first,
      for (final parameter in property.parameters)
        '${parameter.name}=${parameter.name == 'TZID' ? _quotedParameter(id) : parameter.rawValue}',
    ].join(';'),
    property.rawValue,
    ending: lineEnding,
  );
}

String _quotedParameter(String value) =>
    '"${value.replaceAll('^', '^^').replaceAll('"', "^'").replaceAll('\n', '^n')}"';
