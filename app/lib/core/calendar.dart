import 'icalendar.dart';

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

class CalendarInfo {
  const CalendarInfo({
    required this.href,
    required this.name,
    this.color,
    this.readOnly = true,
    this.visible = true,
    this.syncToken,
  });

  final Uri href;
  final String name;
  final String? color;
  final bool readOnly;
  final bool visible;
  final String? syncToken;
}

class CalendarResource {
  const CalendarResource({
    required this.calendar,
    required this.href,
    required this.etag,
    required this.raw,
  });

  final Uri calendar;
  final Uri href;
  final String etag;
  final String raw;

  IcalDocument parse() => IcalDocument.parse(raw);
}

class ResourcePrecondition {
  const ResourcePrecondition._(this.headers);

  factory ResourcePrecondition.existing(CalendarResource resource) {
    final etag = resource.etag;
    if (!RegExp(r'^"[\x21\x23-\x7e\u0080-\u00ff]*"$').hasMatch(etag)) {
      throw StateError('A strong resource ETag is required');
    }
    return ResourcePrecondition._(Map.unmodifiable({'If-Match': etag}));
  }

  const ResourcePrecondition.newResource()
    : this._(const {'If-None-Match': '*'});

  final Map<String, String> headers;

  void checkStatus(int status) {
    if (status == 412) throw const ResourceConflict();
  }
}

class ResourceConflict implements Exception {
  const ResourceConflict();
}

class CalendarSnapshot {
  const CalendarSnapshot(this.calendars, this.resources);

  final List<CalendarInfo> calendars;
  final List<CalendarResource> resources;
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
  });

  final CalendarInfo calendar;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String title;
  final String location;
  final String notes;
}
