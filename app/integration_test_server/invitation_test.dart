import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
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
    if (Platform.environment['ENABLE_SCHEDULING'] == 'true') {
      final status = invitationMaster(root)
          .property('ORGANIZER')!
          .parameter('SCHEDULE-STATUS');
      expect(accepted.serverScheduled, status != null && status != '3.7');
      if (status != null) {
        expect(
          accepted.serverScheduled,
          isTrue,
          reason: 'Fixture organizer is on this server, scheduling must not be duplicated',
        );
      }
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
      InvitationAction.tentative,
      identity,
      calendar,
      null,
      const [],
    );
    stored = (await writer.findInvitation(original))!;
    final existingDeclined = await writer.respond(
      original,
      InvitationAction.decline,
      identity,
      calendar,
      stored,
      const [],
    );
    expect(existingDeclined.reply, contains('PARTSTAT=DECLINED'));
    expect(await client.getResource(calendar, stored.href), isNull);
  });
}
