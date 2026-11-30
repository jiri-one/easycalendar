import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/calendar_file.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/invitation.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:easycalendar/data/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import '../test/invitation_test.dart' show sample, identities;
import '../test/support/ical_fixtures.dart';

void main() {
  setUpAll(zones.initializeTimeZones);

  test('round-trips attendee actions against DAViCal Go', () async {
    final httpClient = http.Client();
    addTearDown(httpClient.close);
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    final endpoint = Uri.parse('http://127.0.0.1:18142');
    final account = Account(
      secretKey: 'fixture',
      url: endpoint,
      username: 'easycalendar',
    );
    final client = CalDavClient(httpClient, account, 'easycalendar-local');
    final scheduling = Platform.environment['ENABLE_SCHEDULING'] == 'true';
    final organizer = CalDavClient(
      httpClient,
      Account(
        secretKey: 'fixture',
        url: endpoint,
        username: 'easycalendar-organizer',
      ),
      'easycalendar-organizer-local',
    );
    if (scheduling) {
      expect(
        await organizer.calendarAddresses(),
        contains('organizer@example.invalid'),
      );
    }
    final calendar = endpoint.resolve('/easycalendar/personal/');
    await CalendarSync(cache, client).run();
    expect(
      await client.calendarAddresses(),
      contains('attendee@example.invalid'),
    );
    final writer = EventWriter(cache, client, tz.UTC);
    final original = sample('outlook');
    final identity = original.invitees(identities).single;
    addTearDown(() async {
      final left = await client.findEvent(calendar, original.uid);
      if (left != null) await client.deleteResource(left);
    });
    final previous = await client.findEvent(calendar, original.uid);
    if (previous != null) await client.deleteResource(previous);
    expect(await writer.findInvitation(original), isNull);

    final accepted = await writer.respond(
      original,
      InvitationAction.accept,
      identity,
      calendar,
      null,
      [const EventAlarm.before(Duration(minutes: 15))],
    );
    var stored = (await writer.findInvitation(original))!;
    var root = stored.parse().calendars.single;
    expect(root.property('METHOD'), isNull);
    expect(
      invitationMaster(root).property('ATTENDEE')!.parameter('PARTSTAT'),
      'ACCEPTED',
    );
    expect(eventUid(root), original.uid);
    if (scheduling) {
      final status = invitationMaster(root)
          .property('ORGANIZER')!
          .parameter('SCHEDULE-STATUS');
      expect(status, '1.2');
      expect(accepted.serverScheduled, isTrue);
      final inbox = endpoint.resolve('/easycalendar-organizer/.in/');
      final replyHref = inbox.resolve('easycalendar${original.uid}.ics');
      addTearDown(() async {
        final reply = await organizer.getResource(inbox, replyHref);
        if (reply != null) await organizer.deleteResource(reply);
      });
      final serverReply = (await organizer.getResource(inbox, replyHref))!;
      expect(serverReply.raw, contains('METHOD:REPLY'));
      expect(serverReply.raw, contains('PARTSTAT=ACCEPTED'));
    } else {
      expect(accepted.serverScheduled, isFalse);
    }

    final updated = sample('outlook-updated');
    await writer.respond(
      updated,
      InvitationAction.update,
      identity,
      calendar,
      stored,
      const [],
    );
    stored = (await writer.findInvitation(updated))!;
    root = stored.parse().calendars.single;
    expect(
      invitationMaster(root).property('ATTENDEE')!.parameter('PARTSTAT'),
      'NEEDS-ACTION',
    );
    expect(invitationMaster(root).components('VALARM'), hasLength(1));
    expect(
      invitationMaster(root).property('X-PROVIDER-FIELD')!.text,
      'preserve',
    );

    final instance = sample('outlook-instance');
    final response = await writer.respond(
      instance,
      InvitationAction.tentative,
      identity,
      calendar,
      stored,
      const [],
    );
    expect(response.reply, contains('RECURRENCE-ID:20261215T150000Z'));
    stored = (await writer.findInvitation(original))!;
    root = stored.parse().calendars.single;
    expect(
      root
          .components('VEVENT')
          .last
          .property('ATTENDEE')!
          .parameter('PARTSTAT'),
      'TENTATIVE',
    );

    final cancelled = sample('outlook-cancelled');
    await writer.respond(
      cancelled,
      InvitationAction.keepCancelled,
      identity,
      calendar,
      stored,
      const [],
    );
    stored = (await writer.findInvitation(original))!;
    expect(
      invitationMaster(stored.parse().calendars.single)
          .property('STATUS')!
          .rawValue,
      'CANCELLED',
    );
    await writer.respond(
      cancelled,
      InvitationAction.remove,
      identity,
      calendar,
      stored,
      const [],
    );
    expect(await writer.findInvitation(original), isNull);

    final detached = await writer.respond(
      instance,
      InvitationAction.accept,
      identity,
      calendar,
      null,
      const [],
    );
    expect(detached.reply, contains('RECURRENCE-ID:20261215T150000Z'));
    final single = (await writer.findInvitation(instance))!;
    final singleEvent = invitationMaster(single.parse().calendars.single);
    expect(singleEvent.property('RECURRENCE-ID'), isNotNull);
    await writer.respond(
      instance,
      InvitationAction.decline,
      identity,
      calendar,
      single,
      const [],
    );
    expect(await writer.findInvitation(instance), isNull);

    final declined = await writer.respond(
      original,
      InvitationAction.decline,
      identity,
      calendar,
      null,
      const [],
    );
    expect(declined.reply, contains('PARTSTAT=DECLINED'));
    expect(await writer.findInvitation(original), isNull);

    await writer.respond(
      original,
      InvitationAction.accept,
      identity,
      calendar,
      null,
      [],
    );
    stored = (await writer.findInvitation(original))!;
    final another = EventIndex(await cache.snapshot(), tz.UTC)
        .between(DateTime.utc(2026, 12, 15), DateTime.utc(2026, 12, 16))
        .singleWhere((event) => event.source?.uid == original.uid);
    final occurrence = MeetingInvitation.fromEvent(
      another,
      identities,
      includeAnswered: true,
    )!.atOccurrence(another, tz.UTC);
    final occurrenceDeclined = await writer.respond(
      occurrence,
      InvitationAction.decline,
      occurrence.invitees(identities).single,
      calendar,
      stored,
      [],
    );
    expect(
      occurrenceDeclined.reply,
      contains('RECURRENCE-ID:20261215T140000Z'),
    );
    expect(occurrenceDeclined.serverScheduled, isFalse);
    stored = (await writer.findInvitation(original))!;
    final remaining = stored.parse().calendars.single;
    expect(invitationMaster(remaining).property('EXDATE'), isNotNull);
    expect(remaining.components('VEVENT'), hasLength(1));

    final cached = EventIndex(await cache.snapshot(), tz.UTC)
        .between(DateTime.utc(2026, 12, 8), DateTime.utc(2026, 12, 9))
        .singleWhere((event) => event.source?.uid == original.uid);
    final acceptedMeeting = MeetingInvitation.fromEvent(
      cached,
      identities,
      includeAnswered: true,
    )!;
    final acceptedAttendee = acceptedMeeting.invitees(identities).single;
    expect(acceptedAttendee.parameter('PARTSTAT'), 'ACCEPTED');
    final existingDeclined = await writer.respond(
      acceptedMeeting,
      InvitationAction.decline,
      acceptedAttendee,
      calendar,
      stored,
      [],
    );
    expect(existingDeclined.reply, contains('PARTSTAT=DECLINED'));
    expect(existingDeclined.serverScheduled, isFalse);
    expect(await client.getResource(calendar, stored.href), isNull);
    if (scheduling) {
      final inbox = endpoint.resolve('/easycalendar-organizer/.in/');
      final replyHref = inbox.resolve('easycalendar${original.uid}.ics');
      expect(
        (await organizer.getResource(inbox, replyHref))!.raw,
        contains('PARTSTAT=ACCEPTED'),
      );
    }

    final suffix = DateTime.now().microsecondsSinceEpoch;
    String importMeeting(String uid) => vcalendar(
      vevent(uid, [
        'DTSTART:20270101T140000Z',
        'ORGANIZER:mailto:attendee@example.invalid',
        'ATTENDEE:mailto:organizer@example.invalid',
        'SUMMARY:Import scheduling check',
      ]),
    );
    for (final drop in [true, false]) {
      final uid = 'phase5-import-$suffix-$drop';
      final objects = importCalendarObjects(
        encodeIcalendar(importMeeting(uid)),
      );
      expect(importHasParticipants(objects), isTrue);
      addTearDown(() async {
        final item = await client.findEvent(calendar, uid);
        if (item != null) await client.deleteResource(item);
      });
      expect(
        await writer.importObjects(calendar, objects, dropParticipants: drop),
        1,
      );
      final imported = (await client.findEvent(
        calendar,
        uid,
      ))!.parse().calendars.single;
      final event = invitationMaster(imported);
      if (drop) {
        expect(event.property('ATTENDEE'), isNull);
        expect(event.property('ORGANIZER'), isNull);
      } else {
        expect(
          event.property('ATTENDEE')!.parameter('SCHEDULE-AGENT'),
          'CLIENT',
        );
        expect(
          event.property('ORGANIZER')!.parameter('SCHEDULE-AGENT'),
          'CLIENT',
        );
        if (scheduling) {
          final inbox = endpoint.resolve('/easycalendar-organizer/.in/');
          expect(await organizer.findEvent(inbox, uid), isNull);
        }
      }
    }
  });
}
