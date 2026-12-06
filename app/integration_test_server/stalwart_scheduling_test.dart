import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/icalendar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../test/support/ical_fixtures.dart';
import 'fixtures.dart';
import 'mcp_support.dart';

void main() {
  test(
    'Stalwart iMIP for responses, edits, undo and deletion',
    () async {
      final profile = await McpProfile.create(endpoint);
      final mcp = await McpProcess.start(profile);
      await mcp.initialize();
      final calendar = testCalendar('personal');
      final remote = http.Client();
      addTearDown(remote.close);
      final client = connect(remote);
      final run = DateTime.now().microsecondsSinceEpoch;
      final organized = 'imip-organizer-$run';
      final sink = Directory('build/stalwart-test');
      final expected = <(String, String?, String?, String)>[];

      List<(String, String?, String?, String)> captures() {
        final messages = <(String, String?, String?, String)>[];
        for (final file in sink.listSync().whereType<File>()) {
          if (!file.path.endsWith('.json')) continue;
          final metadata = map(jsonDecode(file.readAsStringSync()));
          final ics = metadata['calendar'];
          if (ics is! String) continue;
          final root = IcalDocument.parse(ics).calendars.single;
          final event = root.components('VEVENT').firstOrNull;
          final uid = event?.property('UID')?.rawValue;
          if (uid == null || !uid.endsWith('-$run')) continue;
          messages.add((
            uid,
            root.property('METHOD')?.rawValue,
            event!.property('SEQUENCE')?.rawValue,
            (metadata['to'] as List).join(','),
          ));
        }
        return messages;
      }

      Future<T> check<T>(
        String scenario,
        Future<T> Function() action, {
        String? sequence,
      }) async {
        final result = await action();
        if (sequence != null) {
          expected.add((organized, 'REQUEST', sequence, organizerAddress));
          await profile.waitFor(
            () async => captures().length >= expected.length,
            reason: scenario,
          );
        }
        // Submission to the sink is asynchronous.
        await Future<void>.delayed(const Duration(milliseconds: 350));
        expect(captures(), unorderedEquals(expected), reason: scenario);
        return result;
      }

      String meeting(
        String uid,
        String organizer,
        String attendee, {
        String? method,
      }) => vcalendar([
        if (method != null) 'METHOD:$method',
        ...vevent(uid, [
          'DTSTART:20270114T140000Z',
          'DTEND:20270114T150000Z',
          'ORGANIZER:mailto:$organizer',
          'ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:$attendee',
          'SUMMARY:$uid',
        ]),
      ]);

      Future<void> put(String uid, String ics) async {
        await putNewEvent(remote, calendar.resolve('$uid.ics'), ics);
        addTearDown(() => removeEvent(client, calendar, uid));
      }

      Future<Map<String, Object?>> respond(String response, String uid) =>
          mcp.call('invitation_respond', {
            'ics': meeting(
              uid,
              organizerAddress,
              attendeeAddress,
              method: 'REQUEST',
            ),
            'response': response,
            'calendar': calendar.toString(),
          });

      final incoming = 'imip-accept-$run';
      addTearDown(() => removeEvent(client, calendar, incoming));
      final accepted = await check(
        'accept new invitation',
        () => respond('accept', incoming),
      );
      await check('undo new acceptance', () => undo(mcp, accepted));
      await check(
        'decline new invitation',
        () => respond('decline', 'imip-decline-$run'),
      );

      for (final response in ['accept', 'decline']) {
        final uid = 'imip-stored-$response-$run';
        await check(
          'seed stored invitation for $response',
          () => put(uid, meeting(uid, organizerAddress, attendeeAddress)),
        );
        final href = calendar.resolve('$uid.ics').toString();
        final event = await get(mcp, href);
        final answered = await check(
          '$response stored invitation',
          () => mcp.call('invitation_respond', {
            ...key(event),
            'response': response,
          }),
        );
        await check('undo stored $response', () => undo(mcp, answered));
      }

      await check(
        'seed organized meeting',
        () => put(
          organized,
          meeting(organized, attendeeAddress, organizerAddress),
        ),
        sequence: '0',
      );
      final href = calendar.resolve('$organized.ics').toString();
      final before = await get(mcp, href);
      final updated = await check(
        'edit organized meeting',
        () => updateEvent(mcp, before, 'all', {
          'start': '2027-01-14T16:00:00',
          'end': '2027-01-14T17:00:00',
        }),
        sequence: '1',
      );
      await check('undo edit', () => undo(mcp, updated), sequence: '2');
      Future<Map<String, Object?>> delete() async => mcp.call('event_delete', {
        ...key(await get(mcp, href)),
        'scope': 'all',
      });
      final deleted = await check('delete organized meeting', delete);
      await check('undo deletion', () => undo(mcp, deleted), sequence: '2');
      await check('delete restored meeting', delete);
    },
    skip: isStalwart
        ? false
        : 'The Stalwart test server captures outbound iMIP.',
  );
}
