import 'package:timezone/timezone.dart' as tz;

import 'calendar.dart';
import 'calendar_time.dart';
import 'medication_metadata.dart';
import 'reminders.dart' show Reminder;

({String title, List<String> lines}) reminderText(
  Reminder reminder, {
  required DateTime now,
  required tz.Location zone,
  required String language,
}) => _ReminderText(now, zone, language).describe(reminder);

class _ReminderText {
  _ReminderText(DateTime now, this.zone, String language)
    : now = tz.TZDateTime.from(now, zone),
      czech = language.toLowerCase().split(RegExp('[-_]')).first == 'cs';

  final DateTime now;
  final tz.Location zone;
  final bool czech;

  ({String title, List<String> lines}) describe(Reminder reminder) {
    final event = reminder.event;
    final at = event.allDay
        ? event.start
        : tz.TZDateTime.from(event.start, zone);
    if (reminder.isDose || reminder.isEvening) {
      return (
        title: reminder.isEvening
            ? (czech ? 'Připomenutí léku' : 'Medicine reminder')
            : (czech ? 'Čas na lék' : 'Time for medicine'),
        lines: [
          doseTitle(event),
          moment(at),
          ...event.notes
              .split('\n')
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty),
        ],
      );
    }
    return switch (event.kind) {
      EventKind.birthday => birthday(event, at),
      EventKind.medication => call(event) ?? ordinary(event, at),
      EventKind.event => ordinary(event, at),
    };
  }

  String doseTitle(CalendarEvent event) {
    final title = plainDoseTitle(event.title);
    final source = event.source!;
    final state =
        MedicationState.read(source.component) ??
        MedicationState.read(source.master);
    final person = state?.plan.person ?? '';
    return person.isEmpty || title.endsWith('($person)')
        ? title
        : '$title ($person)';
  }

  ({String title, List<String> lines}) ordinary(
    CalendarEvent event,
    DateTime at,
  ) {
    final delta = at.difference(now);
    final minutes = delta.inSeconds.abs() ~/ 60;
    String when;
    if (event.allDay || minutes >= 24 * 60) {
      when = day(at);
      when = '${when[0].toUpperCase()}${when.substring(1)}';
    } else if (minutes == 0) {
      when = czech ? 'Teď' : 'Now';
    } else {
      final future = !delta.isNegative;
      final amount = minutes < 60
          ? (future ? (delta.inSeconds + 59) ~/ 60 : minutes)
          : minutes ~/ 60;
      final unit = minutes >= 60
          ? 'h'
          : czech
          ? future
                ? (amount == 1
                      ? 'minutu'
                      : amount <= 4
                      ? 'minuty'
                      : 'minut')
                : (amount == 1 ? 'minutou' : 'minutami')
          : amount == 1
          ? 'minute'
          : 'minutes';
      when = czech
          ? '${future ? 'Za' : 'Před'} ${minutes < 60 && amount == 1 ? '' : '$amount '}$unit'
          : future
          ? 'In $amount $unit'
          : '$amount $unit ago';
    }
    return (title: '$when: ${event.title}', lines: const []);
  }

  ({String title, List<String> lines}) birthday(
    CalendarEvent event,
    DateTime at,
  ) {
    final age = event.age;
    final when = day(at);
    final past = dayOf(at).isBefore(dayOf(now));
    final String sentence;
    if (czech) {
      sentence = past
          ? '${event.title}: ${age == null ? '' : '$age. '}narozeniny $when.'
          : '${event.title} má $when ${age == null ? '' : '$age. '}narozeniny.';
    } else {
      sentence = age == null
          ? 'It${past ? ' was' : "’s"} ${event.title}’s birthday $when.'
          : '${event.title} ${past ? 'turned' : 'turns'} $age $when.';
    }
    return (
      title: event.title,
      lines: [
        sentence,
        czech ? 'Nezapomeňte popřát.' : 'Don’t forget to send your wishes.',
      ],
    );
  }

  ({String title, List<String> lines})? call(CalendarEvent event) {
    final source = event.source;
    if (source == null || medicationRoleOf(source.master) != 'call') {
      return null;
    }
    final state =
        MedicationState.read(source.component) ??
        MedicationState.read(source.master);
    if (state == null) return null;
    final plan = state.plan;
    final last = state.last == null
        ? null
        : IcalDate(state.last!, plan.zone, allDay: false).instant();
    return (
      title: czech
          ? 'Zavolejte o další balení: ${plan.forPerson(plan.name)}'
          : 'Call for the next pack: ${plan.forPerson(plan.name)}',
      lines: [
        if (plan.doctor.isNotEmpty) plan.doctor,
        if (plan.phone.isNotEmpty)
          '${czech ? 'Telefon' : 'Phone'} ${plan.phone}',
        if (last != null)
          '${czech ? 'Poslední dávka' : 'Last dose'} ${moment(tz.TZDateTime.from(last, zone))}',
      ],
    );
  }

  String day(DateTime at) {
    final days = dayOf(at).difference(dayOf(now)).inDays;
    if (days == 0) return czech ? 'dnes' : 'today';
    if (days == 1) return czech ? 'zítra' : 'tomorrow';
    if (days == -1) return czech ? 'včera' : 'yesterday';
    final date = czech
        ? '${at.day}. ${at.month}.'
        : '${at.day} ${_months[at.month - 1]}';
    final year = days.abs() > 7 || at.year != now.year ? ' ${at.year}' : '';
    if (days.abs() <= 7) {
      return czech
          ? '${_czechWeekdays[at.weekday - 1]} $date$year'
          : 'on ${_weekdays[at.weekday - 1]} $date$year';
    }
    return czech ? 'dne $date$year' : 'on $date$year';
  }

  String moment(DateTime at) {
    final days = dayOf(at).difference(dayOf(now)).inDays;
    final date = days == 0 || days == 1 || days == -1
        ? day(at)
        : czech
        ? '${_shortCzechWeekdays[at.weekday - 1]} ${at.day}. ${at.month}.'
        : '${_weekdays[at.weekday - 1].substring(0, 3)} ${at.day} ${_months[at.month - 1].substring(0, 3)}';
    final year = days.abs() > 7 || at.year != now.year ? ' ${at.year}' : '';
    final hour = at.hour.toString().padLeft(2, '0');
    final minute = at.minute.toString().padLeft(2, '0');
    return '$date$year $hour:$minute';
  }
}

const _czechWeekdays = [
  'v pondělí',
  'v úterý',
  've středu',
  've čtvrtek',
  'v pátek',
  'v sobotu',
  'v neděli',
];
const _shortCzechWeekdays = ['po', 'út', 'st', 'čt', 'pá', 'so', 'ne'];
const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];
