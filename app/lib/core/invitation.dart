import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'calendar_zones.dart';
import 'event_edit.dart';
import 'icalendar.dart';

enum InvitationAction {
  accept('ACCEPTED'),
  tentative('TENTATIVE'),
  decline('DECLINED'),
  update(null),
  keepCancelled(null),
  remove(null);

  const InvitationAction(this.partstat);
  final String? partstat;
}

enum ReplyDelivery { ask, smtp, thunderbird, file }

final _mailbox = RegExp(
  r"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$",
);

String? mailbox(String? value) {
  final trimmed = value?.trim();
  if (trimmed == null ||
      !_mailbox.hasMatch(trimmed) ||
      trimmed.contains('..') ||
      trimmed.length > 254) {
    return null;
  }
  return trimmed;
}

String? calendarAddress(String? value) {
  if (value == null || !value.toLowerCase().startsWith('mailto:')) return null;
  try {
    return mailbox(Uri.decodeComponent(value.substring(7)));
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

IcalComponent invitationMaster(IcalComponent root) => root
    .components('VEVENT')
    .firstWhere(
      (node) => node.property('RECURRENCE-ID') == null,
      orElse: () => root.components('VEVENT').first,
    );

String? eventUid(IcalComponent root) =>
    invitationMaster(root).property('UID')?.rawValue;

int compareEventRevision(IcalComponent a, IcalComponent b) {
  int sequence(IcalComponent node) =>
      int.tryParse(node.property('SEQUENCE')?.rawValue ?? '') ?? 0;
  final result = sequence(a).compareTo(sequence(b));
  if (result != 0) return result;
  DateTime stamp(IcalComponent node) {
    final raw = node.property('DTSTAMP')?.rawValue;
    if (raw == null || !raw.endsWith('Z')) return DateTime.utc(1);
    try {
      return IcalDate.parse(raw, tz.UTC).wall;
    } on FormatException {
      return DateTime.utc(1);
    }
  }

  return stamp(a).compareTo(stamp(b));
}

class MeetingInvitation {
  MeetingInvitation(this.root, this.event, {this.source});

  final IcalComponent root;
  final IcalComponent event;
  final EventSource? source;

  bool get cancellation =>
      root.property('METHOD')?.rawValue.toUpperCase() == 'CANCEL';
  String get uid => event.property('UID')!.rawValue;
  IcalProperty? get recurrenceId => event.property('RECURRENCE-ID');
  IcalProperty? get organizer =>
      event.property('ORGANIZER') ??
      invitationMaster(root).property('ORGANIZER');
  String? get recipient => calendarAddress(organizer?.rawValue);

  Iterable<IcalProperty> get attendees => event.property('ATTENDEE') == null
      ? invitationMaster(root).properties('ATTENDEE')
      : event.properties('ATTENDEE');

  List<IcalProperty> invitees(Set<String> addresses) => attendees
      .where(
        (attendee) => addresses.contains(
          calendarAddress(attendee.rawValue)?.toLowerCase(),
        ),
      )
      .toList();

  late final zones = CalendarZones(root);

  static MeetingInvitation? fromEvent(
    CalendarEvent occurrence,
    Set<String> addresses, {
    tz.Location? local,
    bool includeAnswered = false,
  }) {
    final source = occurrence.source;
    if (source == null || !source.hasParticipants) return null;
    try {
      final root = source.resource.parse().calendars.single;
      final invitation = MeetingInvitation(
        root,
        source.component,
        source: source,
      );
      if (invitation.recipient == null ||
          !invitation
              .invitees(addresses)
              .any(
                (attendee) =>
                    includeAnswered ||
                    (attendee.parameter('PARTSTAT') ?? 'NEEDS-ACTION')
                            .toUpperCase() ==
                        'NEEDS-ACTION',
              )) {
        return null;
      }
      if (invitation.isRange) {
        final zone =
            local ??
            (occurrence.start is tz.TZDateTime
                ? (occurrence.start as tz.TZDateTime).location
                : tz.UTC);
        return invitation.atOccurrence(occurrence, zone);
      }
      return invitation;
    } on FormatException {
      return null;
    }
  }

  bool get isRange =>
      recurrenceId?.parameter('RANGE')?.toUpperCase() == 'THISANDFUTURE';
  bool get fromRange =>
      source?.component
          .property('RECURRENCE-ID')
          ?.parameter('RANGE')
          ?.toUpperCase() ==
      'THISANDFUTURE';

  MeetingInvitation get series =>
      MeetingInvitation(root, invitationMaster(root), source: source);

  MeetingInvitation atOccurrence(CalendarEvent occurrence, tz.Location local) {
    if (recurrenceId != null && !isRange) return this;
    final masterStart = invitationMaster(root).property('DTSTART')!;
    final start = event.property('DTSTART') ?? masterStart;
    final slot = source!.anchor;
    String value(DateTime instant, IcalProperty format) {
      final origin = zones.date(format, local);
      final wall = origin.allDay
          ? instant.toUtc()
          : wallClock(tz.TZDateTime.from(instant, origin.zone));
      return icalDateValue(
        wall,
        allDay: origin.allDay,
        utc: format.rawValue.endsWith('Z'),
      );
    }

    final header = start.header.substring(start.name.length);
    final id = masterStart.header.substring(masterStart.name.length);
    final detached = event
        .withChildren([
          for (final child in event.children)
            if (child is! IcalProperty || !_rules.contains(child.name)) child,
        ])
        .setting(
          'RECURRENCE-ID',
          value(slot, masterStart),
          header: 'RECURRENCE-ID$id',
        )
        .setting(
          'DTSTART',
          value(occurrence.start, start),
          header: 'DTSTART$header',
        )
        .setting('DURATION', null)
        .setting('DTEND', value(occurrence.end, start), header: 'DTEND$header');
    return MeetingInvitation(root, detached, source: source);
  }

  String reply(
    IcalProperty attendee,
    InvitationAction action,
    DateTime now,
    tz.Location local,
  ) {
    final to = organizer;
    final address = calendarAddress(attendee.rawValue);
    final partstat = action.partstat;
    final start = event.property('DTSTART');
    if (to == null ||
        recipient == null ||
        address == null ||
        partstat == null ||
        start == null) {
      throw const FormatException('Invitation cannot be answered');
    }
    IcalProperty replyDate(IcalProperty property) {
      final date = zones.date(property, local);
      if (date.allDay) {
        return IcalProperty.value(
          '${property.name};VALUE=DATE',
          property.rawValue,
        );
      }
      final zoned =
          property.parameter('TZID') != null || property.rawValue.endsWith('Z');
      return IcalProperty.value(
        property.name,
        zoned
            ? icalDateValue(date.instant()!.toUtc(), utc: true)
            : property.rawValue,
      );
    }

    return IcalComponent.create('VCALENDAR', [
      IcalProperty.value('VERSION', '2.0'),
      IcalProperty.value('PRODID', '-//EasyCalendar//CalDAV Calendar//EN'),
      IcalProperty.value('METHOD', 'REPLY'),
      IcalComponent.create('VEVENT', [
        IcalProperty.value('UID', uid),
        IcalProperty.value(
          'SEQUENCE',
          event.property('SEQUENCE')?.rawValue ??
              invitationMaster(root).property('SEQUENCE')?.rawValue ??
              '0',
        ),
        IcalProperty.value('DTSTAMP', icalDateValue(now.toUtc(), utc: true)),
        IcalProperty.value('ORGANIZER', to.rawValue),
        IcalProperty.value('ATTENDEE;PARTSTAT=$partstat', attendee.rawValue),
        if (recurrenceId case final id?) replyDate(id),
        replyDate(start),
      ]),
    ]).serialize();
  }
}

const _rules = ['RRULE', 'RDATE', 'EXDATE', 'EXRULE'];
const _timing = ['DTSTART', 'DTEND', 'DURATION', ..._rules];
const _organizerFields = [
  ..._timing,
  'ORGANIZER',
  'ATTENDEE',
  'SEQUENCE',
  'DTSTAMP',
  'LAST-MODIFIED',
  'SUMMARY',
  'DESCRIPTION',
  'LOCATION',
  'STATUS',
  'CLASS',
  'TRANSP',
  'URL',
  'ATTACH',
  'CONFERENCE',
  'CATEGORIES',
  'GEO',
  'PRIORITY',
  'X-ALT-DESC',
  'X-MICROSOFT-CDO-BUSYSTATUS',
];

List<MeetingInvitation> fileInvitations(IcalDocument document) {
  final invitations = <MeetingInvitation>[];
  for (final root in document.calendars) {
    final method = root.property('METHOD')?.rawValue.toUpperCase();
    if (method != 'REQUEST' && method != 'CANCEL') continue;
    if (!root.wellFormed || root.properties('METHOD').length != 1) {
      throw const FormatException('Invalid invitation');
    }
    final groups = <String, List<IcalComponent>>{};
    for (final event in root.components('VEVENT')) {
      final uid = event.properties('UID').singleOrNull?.rawValue;
      if (uid == null ||
          uid.isEmpty ||
          event.properties('RECURRENCE-ID').length > 1 ||
          method == 'REQUEST' && event.property('DTSTART') == null) {
        throw const FormatException('Invalid invitation event');
      }
      groups.putIfAbsent(uid, () => []).add(event);
    }
    if (groups.isEmpty) throw const FormatException('Invitation has no events');
    for (final group in groups.values) {
      final masters = group.where(
        (node) => node.property('RECURRENCE-ID') == null,
      );
      if (masters.length > 1) {
        throw const FormatException('Duplicate invitation master');
      }
      final inputs = masters.isEmpty ? group.map((node) => [node]) : [group];
      for (final input in inputs) {
        final isolated = root.withChildren([
          for (final node in root.children)
            if (node is! IcalComponent ||
                node.name == 'VTIMEZONE' ||
                input.contains(node))
              node,
        ]);
        final invitation = MeetingInvitation(
          isolated,
          invitationMaster(isolated),
        );
        if (invitation.recipient == null) {
          throw const FormatException(
            'Invitation organizer has no e-mail address',
          );
        }
        if (input.any((event) {
          final organizer = event.property('ORGANIZER');
          return organizer != null &&
              calendarAddress(organizer.rawValue)?.toLowerCase() !=
                  invitation.recipient!.toLowerCase();
        })) {
          throw const FormatException('Invitation organizers do not match');
        }
        invitations.add(invitation);
      }
    }
  }
  return invitations;
}

String _propertyValue(IcalProperty property) =>
    '${property.header}:${property.rawValue}';

bool _sameProperties(IcalComponent a, IcalComponent b, String name) =>
    a.properties(name).map(_propertyValue).join('\u0000') ==
    b.properties(name).map(_propertyValue).join('\u0000');

IcalProperty _withParameters(
  IcalProperty property,
  String ending, {
  Map<String, String?> changes = const {},
}) {
  final next = Map<String, String?>.of(changes);
  final fields = <String>[property.header.split(';').first];
  for (final parameter in property.parameters) {
    final value = next.containsKey(parameter.name)
        ? next.remove(parameter.name)
        : parameter.rawValue;
    if (value != null) fields.add('${parameter.name}=$value');
  }
  for (final entry in next.entries) {
    if (entry.value != null) fields.add('${entry.key}=${entry.value}');
  }
  final header = fields.join(';');
  return header == property.header
      ? property
      : IcalProperty.value(header, property.rawValue, ending: ending);
}

IcalProperty clientScheduledParticipant(
  IcalProperty organizer,
  String ending,
) => _withParameters(
  organizer,
  ending,
  changes: {'SCHEDULE-AGENT': 'CLIENT', 'SCHEDULE-STATUS': null},
);

IcalComponent _clientScheduling(IcalComponent event, String organizer) {
  final property = event.property('ORGANIZER');
  if (property == null) return event;
  if (_organizerAddress(event) != organizer) throw const ResourceConflict();
  final adjusted = clientScheduledParticipant(property, event.lineEnding);
  return identical(adjusted, property)
      ? event
      : event.replacing(property, adjusted);
}

IcalComponent _answer(
  IcalComponent event,
  String address,
  String? partstat, {
  IcalProperty? inheritedOrganizer,
  IcalProperty? inheritedAttendee,
}) {
  final organizer = event.property('ORGANIZER') ?? inheritedOrganizer;
  final attendees = event.properties('ATTENDEE').toList();
  final attendee =
      attendees
          .where(
            (item) => calendarAddress(item.rawValue)?.toLowerCase() == address,
          )
          .firstOrNull ??
      (attendees.isEmpty ? inheritedAttendee : null);
  // An occurrence whose own guest list omits this attendee is not theirs.
  if (attendee == null && attendees.isNotEmpty) return event;
  if (organizer == null || attendee == null) {
    throw const FormatException('Meeting participant is missing');
  }
  final host = clientScheduledParticipant(organizer, event.lineEnding);
  final guest = partstat == null
      ? attendee
      : _withParameters(
          attendee,
          event.lineEnding,
          changes: {
            'PARTSTAT': partstat,
            if (attendee.parameter('RSVP')?.toUpperCase() == 'TRUE')
              'RSVP': null,
          },
        );
  final children = [
    for (final node in event.children)
      if (identical(node, organizer))
        host
      else if (identical(node, attendee))
        guest
      else
        node,
  ];
  _insertProperties(children, [
    if (!event.children.contains(organizer)) host,
    if (!event.children.contains(attendee)) guest,
  ]);
  return event.withChildren(children);
}

String? _organizerAddress(IcalComponent event) =>
    calendarAddress(event.property('ORGANIZER')?.rawValue)?.toLowerCase();

String? _attendeeStatus(IcalComponent event, String address) => event
    .properties('ATTENDEE')
    .where((item) => calendarAddress(item.rawValue)?.toLowerCase() == address)
    .firstOrNull
    ?.parameter('PARTSTAT');

IcalComponent mergeEventFields(
  IcalComponent current,
  IcalComponent incoming,
  Iterable<String> names,
) {
  final changes = {
    for (final name in names)
      if (!_sameProperties(current, incoming, name))
        name: incoming.properties(name).iterator,
  };
  final children = <IcalNode>[];
  for (final node in current.children) {
    final replacement = node is IcalProperty ? changes[node.name] : null;
    if (replacement == null) {
      children.add(node);
    } else if (replacement.moveNext()) {
      children.add(replacement.current);
    }
  }
  final remaining = <IcalProperty>[];
  for (final pending in changes.values) {
    while (pending.moveNext()) {
      remaining.add(pending.current);
    }
  }
  _insertProperties(children, remaining);
  return current.withChildren(children);
}

void _insertProperties(
  List<IcalNode> children,
  Iterable<IcalProperty> additions,
) {
  final component = children.indexWhere((node) => node is IcalComponent);
  children.insertAll(component < 0 ? children.length : component, additions);
}

IcalComponent mergeInvitationZones(
  IcalComponent current,
  IcalComponent incoming,
) {
  final definitions = {
    for (final zone in incoming.components('VTIMEZONE'))
      if (zone.property('TZID') case final id?) id.text: zone,
  };
  return current.withChildren([
    for (final node in current.children)
      if (node is IcalComponent && node.name == 'VTIMEZONE')
        definitions.remove(node.property('TZID')?.text) ?? node
      else
        node,
    ...definitions.values,
  ]);
}

IcalComponent? changeInvitation(
  MeetingInvitation message,
  IcalComponent? current,
  InvitationAction action,
  IcalProperty? identity,
  tz.Location local,
  List<EventAlarm> defaults,
) {
  final address = calendarAddress(identity?.rawValue)?.toLowerCase();
  final focus = message.event;
  final organizer = message.recipient!.toLowerCase();
  if (address == organizer || address == null) {
    throw const FormatException('Invitation is not addressed to this attendee');
  }
  if (current == null) {
    if (action == InvitationAction.decline) return null;
    if (message.cancellation || action.partstat == null) {
      throw const ResourceConflict();
    }
    return message.root.withChildren([
      for (final node in message.root.children)
        if (node is IcalProperty && node.name == 'METHOD')
          ...const <IcalNode>[]
        else if (node is IcalComponent && node.name == 'VEVENT')
          _answer(
            node.withChildren([
              for (final child in node.children)
                if (child is! IcalComponent || child.name != 'VALARM') child,
              if (identical(node, message.event))
                for (final alarm in defaults)
                  alarm.component(node.property('SUMMARY')?.text ?? ''),
            ]),
            address,
            action.partstat,
            inheritedOrganizer: message.organizer,
            inheritedAttendee: identity,
          )
        else
          node,
    ]);
  }
  final master = invitationMaster(current);
  if (_organizerAddress(master) != organizer ||
      eventUid(current) != message.uid) {
    throw const ResourceConflict();
  }
  if (message.cancellation &&
      !MeetingInvitation(current, master).invitees({address}).isNotEmpty) {
    throw const ResourceConflict();
  }
  final storedZones = CalendarZones(current);
  final incomingZones = message.zones;
  DateTime? key(IcalComponent event, CalendarZones zones) {
    final id = event.property('RECURRENCE-ID');
    return id == null ? null : zones.date(id, local).instant();
  }

  final stored = <DateTime?, IcalComponent>{};
  for (final node in current.components('VEVENT')) {
    final anchor = key(node, storedZones);
    if (stored.containsKey(anchor)) throw const ResourceConflict();
    stored[anchor] = node;
  }
  final id = key(focus, incomingZones);
  final relevant = stored[id] ?? master;
  if ((_organizerAddress(relevant) ?? organizer) != organizer) {
    throw const ResourceConflict();
  }
  final outsideFile = message.source != null;
  final revision = compareEventRevision(focus, relevant);
  if (!outsideFile &&
          !message.cancellation &&
          (revision < 0 ||
              action == InvitationAction.update && revision == 0) ||
      message.cancellation && revision < 0) {
    throw const ResourceConflict();
  }
  if ((action == InvitationAction.remove ||
          action == InvitationAction.decline) &&
      (id == null || stored.length == 1 && stored.containsKey(id))) {
    if (current.children.whereType<IcalComponent>().any(
      (node) => node.name != 'VEVENT' && node.name != 'VTIMEZONE',
    )) {
      throw const ResourceConflict();
    }
    return null;
  }
  if (id != null &&
      !message.isRange &&
      (action == InvitationAction.remove ||
          action == InvitationAction.decline)) {
    final start = master.property('DTSTART');
    if (start == null) throw const ResourceConflict();
    final format = storedZones.date(start, local);
    final wall = format.allDay
        ? id.toUtc()
        : wallClock(tz.TZDateTime.from(id, format.zone));
    final value = icalDateValue(
      wall,
      allDay: format.allDay,
      utc: start.rawValue.endsWith('Z'),
    );
    final header = 'EXDATE${start.header.substring(start.name.length)}';
    final excluded = master
        .properties('EXDATE')
        .any(
          (property) => property.rawValue
              .split(',')
              .any(
                (raw) => storedZones.date(property, local, raw).instant() == id,
              ),
        );
    final exception = stored[id];
    final children = [...master.children];
    if (!excluded) {
      _insertProperties(children, [
        IcalProperty.value(header, value, ending: master.lineEnding),
      ]);
    }
    final updated = _clientScheduling(master.withChildren(children), organizer);
    return current.withChildren([
      for (final node in current.children)
        if (identical(node, master))
          updated
        else if (!identical(node, exception) ||
            exception?.property('RECURRENCE-ID')?.parameter('RANGE') != null)
          node,
    ]);
  }
  final replacements = <IcalComponent, IcalComponent>{};
  final additions = <IcalComponent>[];
  final targets = outsideFile || id != null || message.cancellation
      ? [focus]
      : message.root.components('VEVENT');
  final timingZoneChanged = incomingZonesChanged(current, message.root);
  for (final incoming in targets) {
    final anchor = key(incoming, incomingZones);
    final original = stored[anchor];
    final baseline = original ?? master;
    if ((_organizerAddress(baseline) ?? organizer) != organizer) {
      throw const ResourceConflict();
    }
    final fresh = compareEventRevision(incoming, baseline);
    if (!outsideFile && (identical(incoming, focus) ? revision : fresh) < 0) {
      continue;
    }
    var next =
        original ??
        incoming.withChildren([
          for (final node in incoming.children)
            if (node is! IcalComponent || node.name != 'VALARM') node,
          if (anchor != null)
            for (final alarm in master.components('VALARM')) alarm,
        ]);
    var timeChanged = timingZoneChanged;
    if (message.cancellation) {
      if (incoming.property('RECURRENCE-ID') case final recurrence?
          when message.isRange) {
        next = next.setting(
          'RECURRENCE-ID',
          recurrence.rawValue,
          header: recurrence.header,
        );
      }
      if (anchor != null &&
          original == null &&
          next.property('DTSTART') == null) {
        final recurrence = next.property('RECURRENCE-ID')!;
        next = next.setting(
          'DTSTART',
          recurrence.rawValue,
          header: [
            'DTSTART',
            for (final p in recurrence.parameters)
              if (p.name != 'RANGE') '${p.name}=${p.rawValue}',
          ].join(';'),
        );
      }
      next = mergeEventFields(next, incoming, ['SEQUENCE', 'DTSTAMP'])
          .setting('STATUS', 'CANCELLED')
          .setting(
            'X-EASYCALENDAR-KEEP-CANCELLED',
            action == InvitationAction.keepCancelled ? 'TRUE' : null,
          );
    } else if (!outsideFile && fresh > 0 && original != null) {
      timeChanged |= _timing.any(
        (name) => !_sameProperties(original, incoming, name),
      );
      next = mergeEventFields(original, incoming, _organizerFields);
    }
    if (action == InvitationAction.decline) {
      next = next
          .setting('STATUS', 'CANCELLED')
          .setting('X-EASYCALENDAR-KEEP-CANCELLED', null)
          .setting('X-EASYCALENDAR-DECLINED', 'TRUE');
    } else if (!message.cancellation &&
        next.property('X-EASYCALENDAR-DECLINED') != null) {
      next = next
          .setting('STATUS', incoming.property('STATUS')?.rawValue)
          .setting('X-EASYCALENDAR-DECLINED', null);
    }
    final partstat =
        action.partstat ??
        (message.cancellation
            ? null
            : timeChanged || original == null
            ? 'NEEDS-ACTION'
            : _attendeeStatus(baseline, address) ?? 'NEEDS-ACTION');
    next = _answer(
      next,
      address,
      partstat,
      inheritedOrganizer: message.organizer,
      inheritedAttendee: identity,
    );
    if (original == null) {
      additions.add(next);
    } else {
      replacements[original] = next;
    }
  }
  final patched = current.withChildren([
    for (final node in current.children)
      if (node is IcalComponent && node.name == 'VEVENT')
        _clientScheduling(replacements[node] ?? node, organizer)
      else
        node,
    for (final node in additions) _clientScheduling(node, organizer),
  ]);
  return outsideFile || message.cancellation || revision == 0
      ? patched
      : mergeInvitationZones(patched, message.root);
}

bool incomingZonesChanged(IcalComponent current, IcalComponent incoming) {
  final existing = {
    for (final node in current.components('VTIMEZONE'))
      node.property('TZID')?.text: node,
  };
  return incoming.components('VTIMEZONE').any((node) {
    final old = existing[node.property('TZID')?.text];
    return old?.serialize() != node.serialize();
  });
}

class InvitationPatch {
  InvitationPatch(
    this.before,
    IcalComponent? proposed, {
    bool protectsSchedule = false,
  }) : _deleteResource = proposed == null {
    if (proposed == null) return;
    final old = _components(before);
    final next = _components(proposed);
    for (final key in {...old.keys, ...next.keys}) {
      final original = old[key];
      final changed = next[key];
      final event = key.$1 == 'VEVENT';
      if (original == null || changed == null || !event) {
        if (original?.serialize() != changed?.serialize()) {
          _replacements[key] = (original, changed);
        }
        continue;
      }
      final fields = {
        for (final property in [
          ...original.children,
          ...changed.children,
        ].whereType<IcalProperty>())
          if (!_sameProperties(original, changed, property.name)) property.name,
      };
      final alarms = original
          .components('VALARM')
          .map((a) => a.serialize())
          .toSet();
      _edits[key] = (
        original,
        changed,
        fields,
        {
          ...fields,
          'ORGANIZER',
          'RECURRENCE-ID',
          if (protectsSchedule) ...{
            ..._timing,
            'SEQUENCE',
            'DTSTAMP',
            'STATUS',
          },
        },
        changed
            .components('VALARM')
            .where((a) => !alarms.contains(a.serialize()))
            .toList(),
      );
    }
  }

  final IcalComponent before;
  final bool _deleteResource;
  final _replacements = <(String, String), (IcalComponent?, IcalComponent?)>{};
  final _edits =
      <
        (String, String),
        (
          IcalComponent,
          IcalComponent,
          Set<String>,
          Set<String>,
          List<IcalComponent>,
        )
      >{};

  static (String, String)? _key(IcalComponent node) => switch (node.name) {
    'VEVENT' => (node.name, node.property('RECURRENCE-ID')?.rawValue ?? ''),
    'VTIMEZONE' => (node.name, node.property('TZID')?.text ?? ''),
    _ => null,
  };

  static Map<(String, String), IcalComponent> _components(IcalComponent root) {
    final components = <(String, String), IcalComponent>{};
    for (final node in root.children.whereType<IcalComponent>()) {
      final key = _key(node);
      if (key == null) continue;
      if (components.containsKey(key)) throw const ResourceConflict();
      components[key] = node;
    }
    return components;
  }

  IcalComponent? apply(IcalComponent latest) {
    if (eventUid(before) != eventUid(latest)) throw const ResourceConflict();
    if (_deleteResource) {
      if (before.serialize() != latest.serialize()) {
        throw const ResourceConflict();
      }
      return null;
    }
    final fresh = _components(latest);
    final changes = <(String, String), IcalComponent?>{};
    for (final MapEntry(key: key, value: (previous, changed))
        in _replacements.entries) {
      if (fresh[key]?.serialize() != previous?.serialize()) {
        throw const ResourceConflict();
      }
      changes[key] = changed;
    }
    for (final MapEntry(
          key: key,
          value: (previous, changed, fields, checked, alarms),
        )
        in _edits.entries) {
      final remote = fresh[key];
      if (remote == null ||
          checked.any((name) => !_sameProperties(previous, remote, name))) {
        throw const ResourceConflict();
      }
      if (fields.isEmpty && alarms.isEmpty) continue;
      final patched = mergeEventFields(remote, changed, fields);
      final existing = remote
          .components('VALARM')
          .map((a) => a.serialize())
          .toSet();
      changes[key] = patched.withChildren([
        ...patched.children,
        for (final alarm in alarms)
          if (existing.add(alarm.serialize())) alarm,
      ]);
    }
    final children = <IcalNode>[];
    for (final node in latest.children) {
      final key = node is IcalComponent ? _key(node) : null;
      if (changes.containsKey(key)) {
        if (changes.remove(key) case final changed?) children.add(changed);
      } else {
        children.add(node);
      }
    }
    return latest.withChildren([...children, ...changes.values.nonNulls]);
  }
}
