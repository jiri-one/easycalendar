import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/core/invitation.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

import '../test/support/invitations.dart' show sampleIcs;

final isStalwart = switch (Platform.environment['EASYCALENDAR_TEST_SERVER']) {
  'stalwart' => true,
  null || 'davical' => false,
  final name => throw ArgumentError.value(name, 'EASYCALENDAR_TEST_SERVER'),
};
final endpoint = Uri.parse('http://127.0.0.1:${isStalwart ? 18146 : 18142}');
final attendeeAddress = isStalwart
    ? 'attendee@example.test'
    : 'attendee@example.invalid';
final organizerAddress = isStalwart
    ? 'organizer@external.example.test'
    : 'organizer@example.invalid';
final testUser = isStalwart ? attendeeAddress : 'easycalendar';
const testPassword = 'easycalendar-local';
final davicalScheduling =
    !isStalwart && Platform.environment['ENABLE_SCHEDULING'] == 'true';
final useCaddy =
    !isStalwart && Platform.environment['EASYCALENDAR_CADDY'] == 'true';
final testDav = useCaddy ? Uri.parse('http://127.0.0.1:18143') : endpoint;

const _davicalOrganizerUser = 'easycalendar-organizer';
Uri davicalOrganizerInbox({Uri? base}) =>
    (base ?? endpoint).resolve('/$_davicalOrganizerUser/.in/');

CalDavClient connectDavicalOrganizer(http.Client client, {Uri? base}) =>
    connect(
      client,
      url: base,
      user: _davicalOrganizerUser,
      password: 'easycalendar-organizer-local',
    );

Uri testCalendar(String name, {Uri? base}) => (base ?? endpoint).resolve(
  isStalwart
      ? '/dav/cal/attendee%40example.test/${name == 'personal' ? 'default' : name}/'
      : '/easycalendar/$name/',
);

String invitationIcs(String name) {
  final raw = sampleIcs(name);
  if (!isStalwart) return raw;
  return raw
      .replaceAll(
        RegExp('attendee@example\\.invalid', caseSensitive: false),
        attendeeAddress,
      )
      .replaceAll('organizer@example.invalid', organizerAddress);
}

MeetingInvitation testInvitation(String name) =>
    fileInvitations(IcalDocument.parse(invitationIcs(name))).single;

String basicAuthorization({String? user, String password = testPassword}) =>
    'Basic ${base64Encode(utf8.encode('${user ?? testUser}:$password'))}';

CalDavClient connect(
  http.Client client, {
  Uri? url,
  String? user,
  String password = testPassword,
}) => CalDavClient(
  client,
  Account(
    secretKey: 'fixture',
    url: url ?? endpoint,
    username: user ?? testUser,
  ),
  password,
);

Future<CalendarEvent> eventOn(
  CalendarCache cache,
  DateTime day,
  bool Function(CalendarEvent) test, {
  tz.Location? zone,
  int days = 1,
}) async => EventIndex(
  await cache.snapshot(),
  zone ?? tz.UTC,
).between(day, day.add(Duration(days: days))).singleWhere(test);

Future<void> putNewEvent(http.Client client, Uri href, String ics) async {
  final response = await client.put(
    href,
    headers: {
      'Authorization': basicAuthorization(),
      'Content-Type': 'text/calendar; charset=utf-8',
      'If-None-Match': '*',
    },
    body: encodeIcalendar(ics),
  );
  expect(response.statusCode, 201, reason: response.body);
}

Future<void> removeEvent(CalDavClient client, Uri calendar, String uid) async {
  final stored = await client.findEvent(calendar, uid);
  if (stored != null) await client.deleteResource(stored);
}

class InterceptedClient extends http.BaseClient {
  InterceptedClient(this.base, this.beforeSend);
  final http.Client base;
  final Future<void> Function(http.BaseRequest) beforeSend;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await beforeSend(request);
    return base.send(request);
  }
}
