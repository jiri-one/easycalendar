import 'dart:io';
import 'dart:convert';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:easycalendar/data/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

void main() {
  test('writes and deletes through gzip Caddy using the CalDAV ETag', () async {
    final endpoint = Uri.parse('http://127.0.0.1:18143');
    final account = Account(
      secretKey: 'fixture',
      url: endpoint,
      username: 'easycalendar',
    );
    final httpClient = http.Client();
    addTearDown(httpClient.close);
    final client = CalDavClient(httpClient, account, 'easycalendar-local');
    final calendar = endpoint.resolve('/easycalendar/personal/');
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    await CalendarSync(cache, client).run();
    final writer = EventWriter(cache, client, tz.UTC);
    final date = DateTime.utc(2027, 2, 10, 14);
    final title =
        'Gzip ETag integration ${DateTime.now().microsecondsSinceEpoch}';
    await writer.create(
      EventDraft(
        calendar: calendar,
        times: EventTimes(date, date, allDay: false, utc: true),
        title: title,
        notes: 'Compressible fixture paragraph. ' * 150,
      ),
    );
    final event = EventIndex(await cache.snapshot(), tz.UTC)
        .between(DateTime.utc(2027, 2, 10), DateTime.utc(2027, 2, 11))
        .singleWhere((event) => event.title == title);
    final source = event.source!;
    final href = source.resource.href;
    addTearDown(() async {
      final remaining = await client.getResourceForWrite(calendar, href);
      if (remaining != null) await client.deleteResource(remaining);
    });

    final compressed = await httpClient.get(
      href,
      headers: {
        'Authorization':
            'Basic ${base64Encode(utf8.encode('easycalendar:easycalendar-local'))}',
        'Accept-Encoding': 'gzip',
      },
    );
    final identity = (await client.getResourceForWrite(calendar, href))!;
    expect(compressed.statusCode, 200);
    expect(compressed.headers['content-encoding'], 'gzip');
    expect(compressed.headers['etag'], endsWith('-gzip"'));
    expect(identity.etag, isNot(compressed.headers['etag']));

    final before = EventDraft.forEvent(event, tz.UTC);
    await writer.edit(
      source,
      EventPatch(
        before,
        EventDraft(
          calendar: calendar,
          times: before.times,
          title: '$title edited',
          notes: before.notes,
        ),
      ),
      EditScope.all,
    );
    final fresh = EventIndex(await cache.snapshot(), tz.UTC)
        .between(DateTime.utc(2027, 2, 10), DateTime.utc(2027, 2, 11))
        .singleWhere((event) => event.title == '$title edited');
    await writer.edit(fresh.source!, null, EditScope.all);
    expect(await client.getResource(calendar, href), isNull);
  }, skip: Platform.environment['EASYCALENDAR_CADDY'] != 'true');
}
