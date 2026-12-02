import 'dart:convert';
import 'dart:typed_data';

import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_preferences.dart';
import '../core/calendar_time.dart';
import '../core/event_edit.dart';
import '../core/medication_metadata.dart';
import 'errors.dart';

typedef Json = Map<String, Object?>;

Never invalid(String message) => throw ToolFailure('invalid_input', message);

DateTime parseDay(String value) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value) ||
      value.startsWith('0000')) {
    invalid('Use dates in YYYY-MM-DD format.');
  }
  return IcalDate.parse(value.replaceAll('-', ''), tz.UTC).wall;
}

DateTime parseWallTime(String value, bool allDay) {
  if (allDay) return parseDay(value);
  if (!RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d)?$').hasMatch(value) ||
      value.startsWith('0000') ||
      value.endsWith(':60')) {
    invalid('Use local date-times in YYYY-MM-DDTHH:mm[:ss] format.');
  }
  final raw = value.replaceAll(RegExp('[-:]'), '');
  return IcalDate.parse(raw.length == 13 ? '${raw}00' : raw, tz.UTC).wall;
}

DateTime recurrenceAnchor(String value) {
  if (!RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(value)) {
    invalid('Pass the recurrenceId returned by EasyCalendar.');
  }
  final bytes = base64Url.decode('$value=');
  try {
    final date = DateTime.fromMillisecondsSinceEpoch(
      ByteData.sublistView(bytes).getInt64(0),
      isUtc: true,
    );
    if (date.year < 1 || date.year > 9999) {
      invalid('Pass the recurrenceId returned by EasyCalendar.');
    }
    return date;
  } on ArgumentError {
    invalid('Pass the recurrenceId returned by EasyCalendar.');
  }
}

String _recurrenceId(DateTime anchor) => base64Url
    .encode(
      (ByteData(
        8,
      )..setInt64(0, anchor.millisecondsSinceEpoch)).buffer.asUint8List(),
    )
    .replaceAll('=', '');

String _repeatRule(Json repeat, EventTimes times, tz.Location local) {
  final preset = repeat['preset'] as String;
  final pattern = switch (preset) {
    'weekdays' => 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR',
    _ => 'FREQ=${preset.toUpperCase()}',
  };
  if (preset == 'weekdays' && times.start.weekday > DateTime.friday) {
    invalid('A weekday series must start Monday through Friday.');
  }
  final count = repeat['count'] as int?;
  final date = repeat['until'] as String?;
  if (count != null && date != null) invalid('Choose count or until.');
  if (count != null) return '$pattern;COUNT=$count';
  if (date == null) return pattern;
  final day = parseDay(date);
  if (day.isBefore(dayOf(times.start))) {
    invalid('Repeat end is before the start.');
  }
  final last = day.add(const Duration(hours: 23, minutes: 59, seconds: 59));
  final absolute = times.utc || times.tzid != null;
  final end = !times.allDay && absolute
      ? IcalDate(last, times.location(local) ?? local, allDay: false).instant()!
      : last;
  final cutoff = icalDateValue(
    end,
    allDay: times.allDay,
    utc: absolute && !times.allDay,
  );
  return '$pattern;UNTIL=$cutoff';
}

Duration? alarmOffset(EventAlarm alarm, bool allDay) {
  if (alarm.before case final offset?) return offset;
  final original = alarm.original!;
  final trigger = alarm.trigger;
  final raw = trigger?.rawValue;
  if (alarm.action?.toUpperCase() != 'DISPLAY' ||
      original.property('REPEAT') != null ||
      trigger?.parameter('RELATED')?.toUpperCase() == 'END' ||
      raw == null) {
    return null;
  }
  try {
    final length = IcalDuration.parse(raw.replaceFirst('-', '')).approximate;
    if (raw.startsWith('-') || length == Duration.zero) return length;
    if (allDay && length < const Duration(days: 1)) return -length;
  } on FormatException {
    return null;
  }
  return null;
}

Duration _alarm(Json input, bool allDay) {
  final seconds = input['secondsBefore'] as int?;
  final minutes = input['minutesBefore'] as int?;
  final days = input['daysBefore'] as int?;
  final time = input['at'] as String?;
  if (input.isEmpty ||
      seconds != null && input.length != 1 ||
      minutes != null && input.length != 1) {
    invalid(
      'Choose secondsBefore, minutesBefore, or daysBefore with an optional time.',
    );
  }
  if (seconds != null) {
    if (seconds < 0 && (!allDay || seconds <= -Duration.secondsPerDay)) {
      invalid(
        'Only all-day reminders can fire after midnight on their event day.',
      );
    }
    return Duration(seconds: seconds);
  }
  if (minutes != null) return Duration(minutes: minutes);
  if (!allDay) invalid('Use minutesBefore or secondsBefore for timed events.');
  final clock = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$');
  final match = time == null ? null : clock.firstMatch(time);
  if (time != null && match == null) invalid('Use a time in HH:mm format.');
  final fromMidnight = match == null
      ? Duration.zero
      : Duration(hours: int.parse(match[1]!), minutes: int.parse(match[2]!));
  return Duration(days: days ?? 0) - fromMidnight;
}

EventDraft eventDraft(
  Json input,
  Uri calendar,
  tz.Location local,
  CalendarPreferences preferences, {
  EventDraft? previous,
}) {
  final startValue = input['start'] as String?;
  final endValue = input['end'] as String?;
  final allDay = startValue == null
      ? previous!.times.allDay
      : startValue.length == 10;
  final changedType = previous != null && previous.times.allDay != allDay;
  if (changedType && endValue == null) {
    invalid(
      'Supply both start and end when switching between timed and all-day.',
    );
  }
  final start = startValue == null
      ? previous!.times.start
      : parseWallTime(startValue, allDay);
  final end = endValue != null
      ? parseWallTime(endValue, allDay)
      : previous != null
      ? previous.times.end.add(start.difference(previous.times.start))
      : start.add(Duration(hours: allDay ? 24 : 1));
  final zoneName = input['timeZone'] as String?;
  final selectedZone = zoneName == null ? null : resolveCalendarZone(zoneName);
  if (zoneName != null && (allDay || selectedZone == null)) {
    invalid('Choose a supported IANA time zone for a timed event.');
  }
  final times = EventTimes(
    start,
    end,
    allDay: allDay,
    tzid: allDay
        ? null
        : previous?.times.tzid ??
              selectedZone?.name ??
              (previous == null || changedType ? local.name : null),
    utc:
        !allDay &&
        (previous?.times.utc == true ||
            selectedZone == tz.UTC ||
            (previous == null || changedType) &&
                selectedZone == null &&
                local == tz.UTC),
    zones: changedType ? null : previous?.times.zones,
  );
  if (!times.valid) {
    invalid('End must follow start. All-day end dates are exclusive.');
  }
  final zone = times.location(local) ?? local;
  if (!allDay &&
      (IcalDate(start, zone, allDay: false).instant(omitGap: true) == null ||
          IcalDate(end, zone, allDay: false).instant(omitGap: true) == null)) {
    invalid('A time falls in a daylight-saving gap.');
  }
  final kind = input['type'] == null
      ? previous?.kind ?? EventKind.event
      : EventKind.values.byName(input['type'] as String);
  final becameBirthday = kind == EventKind.birthday && previous?.kind != kind;
  if (kind == EventKind.birthday &&
      (becameBirthday || startValue != null || endValue != null) &&
      (!times.allDay || end.difference(start).inDays != 1)) {
    invalid('Birthday events must span one all-day date.');
  }
  if (input.containsKey('birthYear') && input.containsKey('age')) {
    invalid('Choose birthYear or age.');
  }
  final referenceYear = input['age'] as int?;
  final birthYear = input.containsKey('birthYear')
      ? input['birthYear'] as int?
      : referenceYear == null
      ? previous?.birthYear
      : start.year - referenceYear;
  if ((input.containsKey('birthYear') || referenceYear != null) &&
      (kind != EventKind.birthday ||
          birthYear != null && (birthYear < 1 || birthYear >= start.year))) {
    invalid('A birthday birthYear must be earlier than its start year.');
  }
  final repeat = (input['repeat'] as Map?)?.cast<String, Object?>();
  if (repeat?['preset'] == 'none' && repeat!.length != 1) {
    invalid('Remove count and until when disabling repetition.');
  }
  final rule = switch (repeat?['preset']) {
    'none' => null,
    String() => _repeatRule(repeat!, times, local),
    _ => becameBirthday ? 'FREQ=YEARLY' : previous?.rule,
  };
  final reminders = input['reminders'] as List?;
  final oldAlarms = previous?.alarms ?? const <EventAlarm>[];
  final alarms = reminders == null
      ? previous?.alarms ?? preferences.defaultAlarms(allDay: allDay)
      : [
          for (final alarm in oldAlarms)
            if (alarmOffset(alarm, previous!.times.allDay) == null) alarm,
          for (final reminder in reminders)
            EventAlarm.before(
              _alarm((reminder as Map).cast<String, Object?>(), allDay),
            ),
        ];
  final title = (input['title'] as String?)?.trim() ?? previous?.title ?? '';
  if (title.isEmpty && (previous == null || input.containsKey('title'))) {
    invalid('Enter a non-empty event title.');
  }
  return EventDraft(
    calendar: calendar,
    times: times,
    title: title,
    location: input['location'] as String? ?? previous?.location ?? '',
    notes: input['notes'] as String? ?? previous?.notes ?? '',
    rule: rule,
    alarms: alarms,
    kind: kind,
    birthYear: kind == EventKind.birthday ? birthYear : previous?.birthYear,
  );
}

String _eventTime(DateTime time, bool allDay) {
  final text = time.toIso8601String();
  return allDay ? text.substring(0, 10) : time.toUtc().toIso8601String();
}

Json eventJson(CalendarEvent event) {
  final source = event.source!;
  final start =
      source.component.property('DTSTART') ?? source.master.property('DTSTART');
  final tzid = start?.parameter('TZID');
  final planId = medicationIdOf(source.master);
  return {
    'href': source.resource.href.toString(),
    'calendar': event.calendar.href.toString(),
    'etag': source.resource.etag,
    if (source.recurring) 'recurrenceId': _recurrenceId(source.anchor),
    'uid': source.uid,
    'title': event.title,
    'location': event.location,
    'notes': event.notes,
    'start': _eventTime(event.start, event.allDay),
    'end': _eventTime(event.end, event.allDay),
    'allDay': event.allDay,
    'calendarVisible': event.calendar.visible,
    if (!event.allDay)
      'eventTimeZone': start?.rawValue.endsWith('Z') == true ? 'UTC' : tzid,
    'recurring': source.recurring,
    'type': event.kind.name,
    if (planId != null) ...{
      'planId': planId,
      'planRole': medicationRoleOf(source.master),
    },
    if (event.doseTakenAt case final takenAt?)
      'takenAt': takenAt.toIso8601String(),
    if (event.birthYear != null) 'birthYear': event.birthYear,
    if (event.age != null) 'age': event.age,
    if (event.cancelled) 'cancelled': true,
    if (source.hasParticipants) 'hasParticipants': true,
    'reminders': [
      for (final alarm in source.component.components('VALARM'))
        if (alarmOffset(EventAlarm.existing(alarm), event.allDay)
            case final offset?)
          {'secondsBefore': offset.inSeconds},
    ],
  };
}
