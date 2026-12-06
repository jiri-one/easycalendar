import 'dart:typed_data';

import 'icalendar.dart';
import 'medication_metadata.dart';

class Account {
  const Account({
    required this.secretKey,
    required this.url,
    required this.username,
  });

  final String secretKey;
  final Uri url;
  final String username;
}

abstract interface class PasswordStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

extension PasswordCleanup on PasswordStore {
  Future<bool> tryDelete(String key) async {
    try {
      await delete(key);
      return true;
    } on Exception {
      return false;
    }
  }
}

class CalendarInfo {
  const CalendarInfo({
    required this.href,
    required this.name,
    this.color,
    this.readOnly = true,
    this.visible = true,
    this.available = true,
    this.marker,
    this.syncToken,
  });

  final Uri href;
  final String name;
  final String? color;
  final bool readOnly;
  final bool visible;
  final bool available;
  final String? marker;
  bool get writable => available && !readOnly;
  String get markerText => marker ?? defaultCalendarMarker(name);
  final String? syncToken;
}

String defaultCalendarMarker(String name) {
  return RegExp(
        r'[\p{L}\p{N}]',
        unicode: true,
      ).firstMatch(name.toUpperCase())?.group(0) ??
      'C';
}

bool validCalendarMarker(String marker) =>
    RegExp(r'^[\p{L}\p{N}]{1,4}$', unicode: true).hasMatch(marker);

bool validCalendarColor(String color) =>
    RegExp(r'^#[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$').hasMatch(color);

String? comparableCalendarColor(String? color) {
  if (color == null || !validCalendarColor(color)) return color;
  final hex = color.toUpperCase();
  return hex.length == 9 && hex.endsWith('FF') ? hex.substring(0, 7) : hex;
}

bool sameCalendarMetadata((String, String?) a, (String, String?) b) =>
    a.$1 == b.$1 &&
    comparableCalendarColor(a.$2) == comparableCalendarColor(b.$2);

class CalendarResource {
  const CalendarResource({
    required Uri calendar,
    required Uri href,
    required String etag,
    required String raw,
  }) : this._(calendar, href, etag, raw, null);

  const CalendarResource._(
    this.calendar,
    this.href,
    this.etag,
    this._raw,
    this._bytes,
  );

  CalendarResource.bytes({
    required this.calendar,
    required this.href,
    required this.etag,
    required List<int> bytes,
  }) : _raw = null,
       _bytes = Uint8List.fromList(bytes).asUnmodifiableView();

  final Uri calendar;
  final Uri href;
  final String etag;
  final String? _raw;
  final Uint8List? _bytes;

  List<int> get bytes => _bytes ?? encodeIcalendar(_raw!);
  String get raw => _raw ?? decodeIcalendar(_bytes!);

  IcalDocument parse() => IcalDocument.parse(raw);

  IcalDocument parseWellFormed(String error) {
    final document = parse();
    if (!document.wellFormed) throw FormatException(error);
    return document;
  }
}

class ResourcePrecondition {
  const ResourcePrecondition._(this.headers);

  factory ResourcePrecondition.existing(CalendarResource resource) {
    final etag = resource.etag;
    if (!usableEtag(etag)) throw const UnusableResourceEtag();
    return ResourcePrecondition._(Map.unmodifiable({'If-Match': etag}));
  }

  static final _strongEtag = RegExp(r'^"[\x21\x23-\x7e\u0080-\u00ff]*"$');

  static bool usableEtag(String? etag) =>
      etag != null && _strongEtag.hasMatch(etag);

  const ResourcePrecondition.newResource()
    : this._(const {'If-None-Match': '*'});

  final Map<String, String> headers;

  void checkStatus(int status) {
    if (status == 412) throw const ResourceConflict();
  }
}

class UnusableResourceEtag implements Exception {
  const UnusableResourceEtag();
}

class ResourceConflict implements Exception {
  const ResourceConflict();
}

class CalendarSnapshot {
  const CalendarSnapshot(this.calendars, this.resources);

  final List<CalendarInfo> calendars;
  final List<CalendarResource> resources;
}

enum EventKind { event, birthday, medication }

// Other clients file birthdays under this category, and the birth year has no standard property.
const birthdayCategory = 'Birthday';
const birthYearProperty = 'X-EASYCALENDAR-BIRTH-YEAR';

bool isBirthdayCategory(String value) =>
    const {'birthday', 'narozeniny'}.contains(value.trim().toLowerCase());

EventKind eventKindOf(IcalComponent event) {
  final categories = event
      .properties('CATEGORIES')
      .expand((property) => icalTextList(property.rawValue));
  if (categories.any(isMedicationCategory) &&
      MedicationState.read(event) != null &&
      (MedicationDetail.read(event) != null ||
          event.property(medicationDoseProperty)?.text ==
              medicationCallMarker)) {
    return EventKind.medication;
  }
  return event
          .properties('CATEGORIES')
          .any(
            (property) =>
                icalTextList(property.rawValue).any(isBirthdayCategory),
          )
      ? EventKind.birthday
      : EventKind.event;
}

int? birthYearOf(IcalComponent event) {
  final year = int.tryParse(
    event.property(birthYearProperty)?.rawValue.trim() ?? '',
  );
  return year != null && year >= 1 && year <= 9999 ? year : null;
}

class CalendarEvent {
  const CalendarEvent({
    required this.calendar,
    required this.start,
    required this.end,
    required this.allDay,
    required this.title,
    this.location = '',
    this.notes = '',
    this.cancelled = false,
    this.source,
    this.kind = EventKind.event,
    this.birthYear,
  });

  final CalendarInfo calendar;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String title;
  final String location;
  final String notes;
  final bool cancelled;
  final EventSource? source;
  final EventKind kind;
  final int? birthYear;

  int? get age =>
      kind == EventKind.birthday && birthYear != null && start.year > birthYear!
      ? start.year - birthYear!
      : null;
}

class EventSource {
  const EventSource(this.resource, this.master, this.component, this.anchor);

  final CalendarResource resource;
  final IcalComponent master;
  final IcalComponent component;
  final DateTime anchor;

  String? get uid => master.property('UID')?.rawValue;
  bool get recurring => ['RRULE', 'RDATE', 'RECURRENCE-ID'].any(
    (name) => master.property(name) != null || component.property(name) != null,
  );
  bool get hasParticipants => [master, component].any(
    (node) =>
        node.property('ORGANIZER') != null || node.property('ATTENDEE') != null,
  );
}
