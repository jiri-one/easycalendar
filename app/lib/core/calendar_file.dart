import 'dart:typed_data';

import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_zones.dart';
import 'icalendar.dart';
import 'invitation.dart';

Future<Uint8List> readCalendarBytes(Stream<List<int>> input, int limit) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in input) {
    if (chunk.length > limit - bytes.length) throw const CalendarInputLimit();
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

List<IcalComponent> importCalendarObjects(List<int> bytes) =>
    importCalendarDocument(IcalDocument.parse(decodeIcalendar(bytes)));

List<IcalComponent> importCalendarDocument(IcalDocument document) {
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
    final method = root.property('METHOD')?.rawValue.toUpperCase();
    if (method == 'REQUEST' || method == 'CANCEL' || method == 'REPLY') {
      throw const FormatException(
        'Scheduling messages must be handled as invitations',
      );
    }
    final series = <String, List<IcalComponent>>{};
    for (final event in root.components('VEVENT')) {
      final uid = event.properties('UID').singleOrNull?.rawValue;
      if (uid == null || uid.isEmpty) {
        throw const FormatException('Calendar event has no unique UID');
      }
      series.putIfAbsent(uid, () => []).add(event);
    }
    final common = root.children
        .where(
          (child) => child is IcalComponent
              ? child.name == 'VTIMEZONE'
              : child is! IcalProperty || child.name != 'METHOD',
        )
        .toList();
    for (final events in series.values) {
      if (events
              .where((event) => event.property('RECURRENCE-ID') == null)
              .length !=
          1) {
        throw const FormatException('Calendar series has no unique master');
      }
      objects.add(root.withChildren([...common, ...events]));
    }
  }
  if (objects.isEmpty) {
    throw const FormatException('Calendar file has no events');
  }
  return objects;
}

bool importHasParticipants(Iterable<IcalComponent> objects) => objects.any(
  (root) => root
      .components('VEVENT')
      .any(
        (node) =>
            node.property('ORGANIZER') != null ||
            node.property('ATTENDEE') != null,
      ),
);

IcalComponent prepareImportedCalendar(
  IcalComponent root, {
  required bool dropParticipants,
}) => root.withChildren([
  for (final node in root.children)
    if (node is IcalComponent && node.name == 'VEVENT')
      node.withChildren([
        for (final field in node.children)
          if (field is IcalProperty &&
              (field.name == 'ORGANIZER' || field.name == 'ATTENDEE'))
            if (!dropParticipants)
              clientScheduledParticipant(field, node.lineEnding)
            else
              ...const <IcalNode>[]
          else
            field,
      ])
    else
      node,
]);

enum ImportChoice { update, keepBoth, skip }

class ImportCollision {
  const ImportCollision(this.uid, this.title, {required this.canUpdate});

  final String uid;
  final String? title;
  final bool canUpdate;
}

typedef ChooseImportCollision = Future<ImportChoice> Function(ImportCollision);

bool canUpdateFromImport(IcalComponent current, IcalComponent incoming) {
  final before = invitationMaster(current);
  final after = invitationMaster(incoming);
  final storedOrganizer = before.property('ORGANIZER')?.rawValue.toLowerCase();
  final importedOrganizer = after.property('ORGANIZER')?.rawValue.toLowerCase();
  return compareEventRevision(after, before) > 0 &&
      storedOrganizer == importedOrganizer;
}

IcalComponent mergeImportedCalendar(
  IcalComponent current,
  IcalComponent incoming,
  tz.Location local,
) {
  if (!canUpdateFromImport(current, incoming)) throw const ResourceConflict();
  final zones = CalendarZones(current);
  final updatedZones = CalendarZones(incoming);
  DateTime? id(IcalComponent event, CalendarZones zones) {
    final recurrence = event.property('RECURRENCE-ID');
    return recurrence == null ? null : zones.date(recurrence, local).instant();
  }

  final imported = <DateTime?, IcalComponent>{};
  for (final event in incoming.components('VEVENT')) {
    final key = id(event, updatedZones);
    if (imported.containsKey(key)) {
      throw const FormatException('Duplicate recurrence ID');
    }
    imported[key] = event;
  }
  final children = <IcalNode>[];
  for (final node in current.children) {
    if (node is! IcalComponent || node.name != 'VEVENT') {
      children.add(node);
      continue;
    }
    final update = imported.remove(id(node, zones));
    if (update == null || compareEventRevision(update, node) < 0) {
      children.add(node);
      continue;
    }
    final merged = mergeEventFields(node, update, {
      ..._completeFields,
      for (final property in update.children.whereType<IcalProperty>())
        if (property.name != 'UID' && property.name != 'RECURRENCE-ID')
          property.name,
    });
    final alarms = node
        .components('VALARM')
        .map((alarm) => alarm.serialize())
        .toSet();
    children.add(
      merged.withChildren([
        ...merged.children,
        for (final alarm in update.components('VALARM'))
          if (alarms.add(alarm.serialize())) alarm,
      ]),
    );
  }
  return mergeInvitationZones(
    current.withChildren([...children, ...imported.values]),
    incoming,
  );
}

const _completeFields = [
  'DTSTART',
  'DTEND',
  'DURATION',
  'SUMMARY',
  'LOCATION',
  'DESCRIPTION',
  'RRULE',
  'RDATE',
  'EXDATE',
  'EXRULE',
  'STATUS',
  'SEQUENCE',
  'DTSTAMP',
  'TRANSP',
  'CLASS',
];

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
