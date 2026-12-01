import 'dart:io';

import 'package:easycalendar/core/event_edit.dart';
import 'package:easycalendar/core/event_mutation.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/event_writer.dart';
import 'package:easycalendar/data/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

import 'fixtures.dart';

void main() {
  test('writes and deletes through gzip Caddy using the CalDAV ETag', () async {
    final proxy = Uri.parse('http://127.0.0.1:18143');
    final httpClient = http.Client();
    addTearDown(httpClient.close);
    final client = connect(httpClient, url: proxy);
    final calendar = proxy.resolve('/easycalendar/personal/');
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
    final event = await eventOn(
      cache,
      DateTime.utc(2027, 2, 10),
      (event) => event.title == title,
    );
    final source = event.source!;
    final href = source.resource.href;
    addTearDown(() async {
      final remaining = await client.getResourceForWrite(calendar, href);
      if (remaining != null) await client.deleteResource(remaining);
    });

    final compressed = await httpClient.get(
      href,
      headers: {
        'Authorization': basicAuthorization(),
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
    final fresh = await eventOn(
      cache,
      DateTime.utc(2027, 2, 10),
      (event) => event.title == '$title edited',
    );
    await writer.edit(fresh.source!, null, EditScope.all);
    expect(await client.getResource(calendar, href), isNull);
  }, skip: Platform.environment['EASYCALENDAR_CADDY'] != 'true');
}
