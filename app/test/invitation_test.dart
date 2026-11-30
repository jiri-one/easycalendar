import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/calendar_time.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/invitation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

MeetingInvitation sample(String name) {
  final path = 'test/fixtures/invitations/$name.ics';
  final file = File(path).existsSync() ? File(path) : File('../$path');
  return fileInvitations(
    IcalDocument.parse(decodeIcalendar(file.readAsBytesSync())),
  ).single;
}

const identities = {'attendee@example.invalid'};
final now = DateTime.utc(2026, 11, 30, 14);

void main() {
  setUpAll(zones.initializeTimeZones);

  for (final name in [
    'google',
    'outlook',
    'thunderbird',
    'proton',
    'zoom',
    'teams',
  ]) {
    test('answers a $name invitation with a minimal iTIP REPLY', () {
      final request = sample(name);
      final attendee = request.invitees(identities).single;
      for (final action in [
        InvitationAction.accept,
        InvitationAction.tentative,
        InvitationAction.decline,
      ]) {
        final raw = request.reply(attendee, action, now, tz.UTC);
        final doc = IcalDocument.parse(raw);
        expect(doc.wellFormed, isTrue);
        final root = doc.calendars.single;
        expect(root.property('METHOD')!.rawValue, 'REPLY');
        final event = root.components('VEVENT').single;
        expect(
          event.children.whereType<IcalProperty>().map((p) => p.name).toSet(),
          {'UID', 'SEQUENCE', 'DTSTAMP', 'ORGANIZER', 'ATTENDEE', 'DTSTART'},
        );
        expect(
          event.property('ATTENDEE')!.parameter('PARTSTAT'),
          action.partstat,
        );
        expect(event.property('ATTENDEE')!.parameter('RSVP'), isNull);
        expect(event.property('UID')!.rawValue, request.uid);
        expect(event.property('DTSTAMP')!.rawValue, '20261130T140000Z');
        final start = event.property('DTSTART')!;
        expect(
          start.rawValue,
          name == 'proton' ? '20261208' : '20261208T140000Z',
        );
      }
    });
  }

  test('retains UID, foreign properties and other attendees and applies default alarms once', () {
    final request = sample('google');
    final attendee = request.invitees(identities).single;
    final stored = changeInvitation(
      request,
      null,
      InvitationAction.accept,
      attendee,
      tz.UTC,
      [const EventAlarm.before(Duration(minutes: 15))],
    )!;
    expect(stored.property('METHOD'), isNull);
    final event = invitationMaster(stored);
    expect(event.property('UID')!.rawValue, request.uid);
    expect(event.property('ORGANIZER')!.parameter('SCHEDULE-AGENT'), 'CLIENT');
    expect(event.property('ATTENDEE')!.parameter('PARTSTAT'), 'ACCEPTED');
    expect(event.property('ATTENDEE')!.parameter('ROLE'), 'REQ-PARTICIPANT');
    expect(event.property('ATTENDEE')!.parameter('RSVP'), isNull);
    expect(
      event.properties('ATTENDEE').last.serialize(),
      request.attendees.last.serialize(),
    );
    expect(
      event.property('X-PROVIDER-FIELD')!.serialize(),
      request.event.property('X-PROVIDER-FIELD')!.serialize(),
    );
    final updated = changeInvitation(
      request,
      stored,
      InvitationAction.tentative,
      attendee,
      tz.UTC,
      const [],
    )!;
    expect(
      invitationMaster(updated).components('VALARM').single.serialize(),
      event.components('VALARM').single.serialize(),
    );
  });

  test('newer organizer updates keep alarms and reset participation only on timing changes', () {
    final request = sample('outlook');
    final attendee = request.invitees(identities).single;
    final accepted = changeInvitation(
      request,
      null,
      InvitationAction.accept,
      attendee,
      tz.UTC,
      [const EventAlarm.before(Duration(minutes: 20))],
    )!;
    final renamed = request.event
        .setting('SUMMARY', 'New title')
        .setting('DTSTAMP', '20261130T090000Z');
    final titleOnly = MeetingInvitation(
      request.root.replacing(request.event, renamed),
      renamed,
    );
    final titled = changeInvitation(
      titleOnly,
      accepted,
      InvitationAction.update,
      attendee,
      tz.UTC,
      const [],
    )!;
    final title = invitationMaster(titled);
    expect(title.property('ATTENDEE')!.parameter('PARTSTAT'), 'ACCEPTED');
    final updated = sample('outlook-updated');
    final changed = changeInvitation(
      updated,
      titled,
      InvitationAction.update,
      attendee,
      tz.UTC,
      const [],
    )!;
    final master = invitationMaster(changed);
    expect(master.property('ATTENDEE')!.parameter('PARTSTAT'), 'NEEDS-ACTION');
    expect(
      master.components('VALARM').single.serialize(),
      invitationMaster(accepted).components('VALARM').single.serialize(),
    );
    expect(
      () => changeInvitation(
        request,
        changed,
        InvitationAction.accept,
        attendee,
        tz.UTC,
        const [],
      ),
      throwsA(isA<ResourceConflict>()),
    );
  });

  test(
    'instance reply preserves the master and identifies the original slot',
    () {
      final request = sample('outlook');
      final attendee = request.invitees(identities).single;
      final accepted = changeInvitation(
        request,
        null,
        InvitationAction.accept,
        attendee,
        tz.UTC,
        const [],
      )!;
      final update = sample('outlook-instance');
      final revised = changeInvitation(
        update,
        accepted,
        InvitationAction.tentative,
        attendee,
        tz.UTC,
        const [],
      )!;
      expect(
        invitationMaster(revised).serialize(),
        invitationMaster(accepted).serialize(),
      );
      final occurrence = revised.components('VEVENT').last;
      expect(
        occurrence.property('ATTENDEE')!.parameter('PARTSTAT'),
        'TENTATIVE',
      );
      expect(
        occurrence.property('ORGANIZER')!.parameter('SCHEDULE-AGENT'),
        'CLIENT',
      );
      final reply = update.reply(
        attendee,
        InvitationAction.tentative,
        now,
        tz.UTC,
      );
      expect(reply, contains('RECURRENCE-ID:20261215T150000Z'));
      expect(reply, contains('DTSTART:20261215T160000Z'));
      final summer = update.event
          .property('DTSTART')!
          .withRawValue('20260715T090000');
      expect(
        update.zones.date(summer, tz.UTC).instant(),
        DateTime.utc(2026, 7, 15, 13),
      );
      expect(IcalDate.parse('20261215T110000', tz.UTC).wall.hour, 11);
    },
  );

  test(
    'cancellation keeps a marked copy or deletes it and decline need not store',
    () {
      final request = sample('outlook');
      final attendee = request.invitees(identities).single;
      final accepted = changeInvitation(
        request,
        null,
        InvitationAction.accept,
        attendee,
        tz.UTC,
        const [],
      )!;
      final cancel = sample('outlook-cancelled');
      final marked = changeInvitation(
        cancel,
        accepted,
        InvitationAction.keepCancelled,
        attendee,
        tz.UTC,
        const [],
      )!;
      expect(
        invitationMaster(marked).property('STATUS')!.rawValue,
        'CANCELLED',
      );
      expect(
        changeInvitation(
          cancel,
          accepted,
          InvitationAction.remove,
          attendee,
          tz.UTC,
          const [],
        ),
        isNull,
      );
      expect(
        changeInvitation(
          request,
          null,
          InvitationAction.decline,
          attendee,
          tz.UTC,
          const [],
        ),
        isNull,
      );
    },
  );
}
