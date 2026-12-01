import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

final endpoint = Uri.parse('http://127.0.0.1:18142');
const _user = 'easycalendar';
const _password = 'easycalendar-local';

String basicAuthorization({String user = _user, String password = _password}) =>
    'Basic ${base64Encode(utf8.encode('$user:$password'))}';

CalDavClient connect(
  http.Client client, {
  Uri? url,
  String user = _user,
  String password = _password,
}) => CalDavClient(
  client,
  Account(secretKey: 'fixture', url: url ?? endpoint, username: user),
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
