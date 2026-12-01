import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/invitation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;

import 'support/invitations.dart' show identities, now;
import 'support/ical_fixtures.dart';

final _calendar = CalendarInfo(
  href: Uri.parse('https://fixture.invalid/calendar/'),
  name: 'Fixture',
);
const _uid = 'range-meeting';
const _organizer = 'ORGANIZER:mailto:organizer@example.invalid';

IcalComponent _root(String ics) => IcalDocument.parse(ics).calendars.single;

IcalComponent _series({bool range = false}) => _root(
  vcalendar([
    ...vevent(_uid, [
      'SEQUENCE:1',
      'DTSTART:20261201T100000Z',
      'DURATION:PT1H',
      'RRULE:FREQ=DAILY;COUNT=5',
      _organizer,
      'ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:attendee@example.invalid',
    ]),
    ...vevent(_uid, [
      'SEQUENCE:1',
      'RECURRENCE-ID${range ? ';RANGE=THISANDFUTURE' : ''}:20261202T100000Z',
      'DTSTART:20261202T110000Z',
      'DURATION:PT1H',
      'SUMMARY:Changed',
    ]),
  ]),
);

List<CalendarEvent> _occurrences(IcalComponent root) => EventIndex(
  CalendarSnapshot(
    [_calendar],
    [
      CalendarResource(
        calendar: _calendar.href,
        href: _calendar.href.resolve('meeting.ics'),
        etag: '"old"',
        raw: root.serialize(),
      ),
    ],
  ),
  tz.UTC,
).between(DateTime.utc(2026, 12, 1), DateTime.utc(2026, 12, 6));

MeetingInvitation _cancel({bool range = false}) => fileInvitations(
  IcalDocument.parse(
    vcalendar(
      vevent(_uid, [
        'SEQUENCE:2',
        _organizer,
        'RECURRENCE-ID${range ? ';RANGE=THISANDFUTURE' : ''}:20261202T100000Z',
      ]),
    ).replaceFirst('BEGIN:VEVENT', 'METHOD:CANCEL\r\nBEGIN:VEVENT'),
  ),
).single;

IcalComponent removedFixture() {
  final before = _series();
  final identity = MeetingInvitation(
    before,
    invitationMaster(before),
  ).invitees(identities).single;
  return changeInvitation(
    _cancel(),
    before,
    InvitationAction.remove,
    identity,
    tz.UTC,
    [],
  )!;
}

void main() {
  test(
    'removing or declining an instance removes its override and emits EXDATE',
    () {
      final before = _series();
      final identity = MeetingInvitation(
        before,
        invitationMaster(before),
      ).invitees(identities).single;
      final selected = _occurrences(before)[1];
      final decline = MeetingInvitation.fromEvent(
        selected,
        identities,
        local: tz.UTC,
      )!;
      final declined = changeInvitation(
        decline,
        before,
        InvitationAction.decline,
        identity,
        tz.UTC,
        [],
      )!;
      for (final after in [removedFixture(), declined]) {
        expect(after.components('VEVENT'), hasLength(1));
        expect(
          invitationMaster(after).property('EXDATE')?.rawValue,
          '20261202T100000Z',
        );
        expect(after.serialize(), isNot(contains('STATUS:CANCELLED')));
        expect(_occurrences(after).map((event) => event.start.day), [
          1,
          3,
          4,
          5,
        ]);
      }
    },
  );

  test('deleting an accepted meeting offers a decline for what is removed', () {
    final accepted = _root(
      vcalendar(
        vevent(_uid, [
          'SEQUENCE:1',
          'DTSTART:20261201T100000Z',
          'DURATION:PT1H',
          'RRULE:FREQ=DAILY;COUNT=5',
          _organizer,
          'ATTENDEE;PARTSTAT=ACCEPTED:mailto:attendee@example.invalid',
        ]),
      ),
    );
    final events = _occurrences(accepted);
    String declined(int day, EditScope scope) {
      final decline = declineOnDeletion(events[day], scope, identities, tz.UTC);
      return decline == null
          ? 'none'
          : decline.message.recurrenceId?.rawValue ?? 'series';
    }

    expect(declined(2, EditScope.only), '20261203T100000Z');
    expect(declined(2, EditScope.all), 'series');
    expect(declined(2, EditScope.following), 'none');
    expect(declined(0, EditScope.following), 'series');
    expect(
      declineOnDeletion(
        _occurrences(_series())[3],
        EditScope.all,
        identities,
        tz.UTC,
      ),
      isNull,
    );
  });

  test(
    'RSVP from a later occurrence keeps its original anchor and shifted start',
    () {
      final before = _series(range: true);
      final selected = _occurrences(before)
          .singleWhere((event) => event.start.day == 4);
      final message = MeetingInvitation.fromEvent(
        selected,
        identities,
        local: tz.UTC,
      )!;
      final reply = message.reply(
        message.invitees(identities).single,
        InvitationAction.accept,
        now,
        tz.UTC,
      );
      expect(reply, contains('RECURRENCE-ID:20261204T100000Z'));
      expect(reply, contains('DTSTART:20261204T110000Z'));
      expect(reply, isNot(contains('RANGE=')));
    },
  );

  test('a range cancellation replaces the identity parameters of an ordinary override', () {
    final before = _series();
    final message = _cancel(range: true);
    final attendee = MeetingInvitation(
      before,
      invitationMaster(before),
    ).invitees(identities).single;
    final after = changeInvitation(
      message,
      before,
      InvitationAction.remove,
      attendee,
      tz.UTC,
      [],
    )!;
    final override = after.components('VEVENT').last;
    expect(
      override.property('RECURRENCE-ID')?.parameter('RANGE'),
      'THISANDFUTURE',
    );
    expect(_occurrences(after).map((event) => event.start.day), [1]);
  });
  test('accepting a series leaves out an occurrence whose guest list omits the attendee', () {
    final request = fileInvitations(
      IcalDocument.parse(
        vcalendar([
          'METHOD:REQUEST',
          ...vevent(_uid, [
            'DTSTART:20261201T100000Z',
            'DURATION:PT1H',
            'RRULE:FREQ=DAILY;COUNT=3',
            _organizer,
            'ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:attendee@example.invalid',
            'ATTENDEE;PARTSTAT=ACCEPTED:mailto:other@example.invalid',
          ]),
          ...vevent(_uid, [
            'RECURRENCE-ID:20261202T100000Z',
            'DTSTART:20261202T110000Z',
            'DURATION:PT1H',
            _organizer,
            'ATTENDEE;PARTSTAT=ACCEPTED:mailto:other@example.invalid',
          ]),
        ]),
      ),
    ).single;
    final stored = changeInvitation(
      request,
      null,
      InvitationAction.accept,
      request.invitees(identities).single,
      tz.UTC,
      [],
    )!;
    final [master, occurrence] = stored.components('VEVENT').toList();
    expect(
      master.properties('ATTENDEE').map((item) => item.parameter('PARTSTAT')),
      ['ACCEPTED', 'ACCEPTED'],
    );
    expect(occurrence.properties('ATTENDEE').map((item) => item.rawValue), [
      'mailto:other@example.invalid',
    ]);
  });
}
