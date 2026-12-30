import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_index.dart';
import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/data/account_service.dart';
import 'package:easycalendar/data/cache.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:easycalendar/data/sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:xml/xml.dart';

final _root = Uri.parse('http://127.0.0.1:18142/');
final _cal = _root.resolve('/cal/');
final _account = Account(
  secretKey: 'fixture',
  url: _root,
  username: 'local-test',
);
const _password = 'fixture-password';

String _multi(String body) =>
    '<d:multistatus xmlns:d="DAV:" xmlns:c="$caldav" xmlns:a="$apple">$body</d:multistatus>';

String _entry(String href, String props, {int status = 200}) =>
    '''
<d:response><d:href>$href</d:href><d:propstat><d:prop>$props</d:prop>
<d:status>HTTP/1.1 $status Status</d:status></d:propstat></d:response>''';

String _token(String token) => '<d:sync-token>$token</d:sync-token>';

String _calendar(
  String path, {
  String component = 'VEVENT',
  bool write = false,
}) => _entry(path, '''
<d:resourcetype><d:collection/><c:calendar/></d:resourcetype><d:displayname>Práce</d:displayname>
<a:calendar-color>#214365FF</a:calendar-color>
<c:supported-calendar-component-set><c:comp name="$component"/></c:supported-calendar-component-set>
<d:current-user-privilege-set><d:privilege><d:read/></d:privilege>
${write ? '<d:privilege><d:write-content/></d:privilege>' : ''}
</d:current-user-privilege-set>''');

http.Response _response(
  String body, {
  int status = 207,
  Map<String, String> headers = const {},
}) => http.Response.bytes(utf8.encode(body), status, headers: headers);

class _OneLargeCalendar extends CalDavClient {
  _OneLargeCalendar()
    : super(
        MockClient((_) async => throw StateError('offline')),
        _account,
        _password,
      );

  static final large = _root.resolve('/large/');
  static final work = _root.resolve('/work/');

  @override
  Future<List<CalendarInfo>> discover() async => [
    CalendarInfo(href: large, name: 'Large'),
    CalendarInfo(href: work, name: 'Work'),
  ];

  @override
  Future<DavChanges> syncCollection(Uri calendar, String? token) async =>
      DavChanges([
        DavChange(calendar.resolve('event.ics'), etag: '"1"'),
      ], 'next');

  @override
  Future<Map<Uri, CalendarResource?>> multiget(
    Uri calendar,
    List<Uri> hrefs,
  ) async {
    if (calendar == large) throw const CalendarInputLimit();
    return {
      for (final href in hrefs)
        href: CalendarResource(
          calendar: calendar,
          href: href,
          etag: '"1"',
          raw: 'BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n',
        ),
    };
  }
}

class _Passwords implements PasswordStore {
  final values = <String, String>{};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

void main() {
  test('calendar member keeps the percent-encoded parent path', () {
    final calendar = _root.resolve('/dav/cal/attendee%40example.test/default/');
    expect(
      calendarMemberUri(calendar, 'event.ics').path,
      '/dav/cal/attendee%40example.test/default/event.ics',
    );
  });

  test(
    'sync-collection skips the collection self-entry without an ETag',
    () async {
      final httpClient = MockClient((request) async {
        expect(request.method, 'REPORT');
        expect(request.url, _cal);
        return _response(
          _multi(
            _entry('/cal', '<d:getetag/>', status: 404) +
                _entry('/cal/event.ics', '<d:getetag>"event"</d:getetag>') +
                _token('next'),
          ),
        );
      });
      addTearDown(httpClient.close);
      final changes = await CalDavClient(
        httpClient,
        _account,
        _password,
      ).syncCollection(_cal, null);
      expect(changes.token, 'next');
      final member = changes.items.single;
      expect(member.href, _cal.resolve('event.ics'));
      expect(member.etag, '"event"');
    },
  );

  test('a discovered calendar missing from the home remains exportable but unavailable', () async {
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    final removed = _cal.resolve('../old/');
    final current = _cal.resolve('../new/');
    await cache.saveCalendars([
      CalendarInfo(href: removed, name: 'Personal', readOnly: false),
      CalendarInfo(href: current, name: 'Projects', readOnly: false),
    ]);
    final oldEvent = CalendarResource(
      calendar: removed,
      href: removed.resolve('meeting.ics'),
      etag: '"old"',
      raw: 'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:archived\r\nDTSTART:20261201T100000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n',
    );
    await cache.apply(removed, 'old-token', {oldEvent.href: oldEvent});
    var returned = false;
    final httpClient = MockClient((request) async {
      if (request.method == 'REPORT') {
        if (request.url == removed) {
          expect(returned, isTrue);
          expect(request.body, isNot(contains('old-token')));
        } else {
          expect(request.url, current);
        }
        return _response(_multi(_token('next')));
      }
      if (request.url == _root) {
        return _response(
          _multi(
            _entry(
              '/',
              '<c:calendar-home-set><d:href>/home/</d:href></c:calendar-home-set>',
            ),
          ),
        );
      }
      return _response(
        _multi(
          _calendar(current.path, write: true) +
              (returned ? _calendar(removed.path, write: true) : ''),
        ),
      );
    });
    addTearDown(httpClient.close);
    final sync = CalendarSync(
      cache,
      CalDavClient(httpClient, _account, _password),
    );
    expect(await sync.run(), isTrue);
    expect(await sync.run(), isFalse);
    final snapshot = await cache.snapshot();
    final archived = snapshot.calendars.singleWhere(
      (cal) => cal.href == removed,
    );
    expect(archived.available, isFalse);
    expect(archived.writable, isFalse);
    expect(snapshot.resources.single.raw, oldEvent.raw);
    expect(
      EventIndex(
        snapshot,
        tz.UTC,
      ).between(DateTime.utc(2026, 12, 1), DateTime.utc(2026, 12, 2)),
      isEmpty,
    );
    returned = true;
    expect(await sync.run(), isTrue);
    final restored = (await cache.calendars()).singleWhere(
      (cal) => cal.href == removed,
    );
    expect(restored.writable, isTrue);
    expect(restored.syncToken, 'next');
    expect((await cache.snapshot()).resources, isEmpty);
  });

  test(
    'monochrome markers stay distinct after rename and can be edited locally',
    () async {
      final cache = await CalendarCache.open(':memory:');
      addTearDown(cache.close);
      final other = _cal.resolve('../other/');
      await cache.saveCalendars([
        CalendarInfo(href: _cal, name: 'Personal', color: '#555555'),
        CalendarInfo(href: other, name: 'Projects', color: '#555555'),
      ]);
      final defaults = await cache.calendars();
      expect(defaults.map((cal) => cal.markerText).toSet(), {'P', 'P2'});
      final manual = await cache.setMarker(other, 'z');
      expect(manual.markerText, 'Z');
      await expectLater(cache.setMarker(_cal, 'Z'), throwsFormatException);
      await cache.saveCalendars([
        CalendarInfo(href: other, name: 'Second name'),
      ]);
      expect(
        (await cache.calendars())
            .singleWhere((cal) => cal.href == other)
            .markerText,
        'Z',
      );
    },
  );

  test('a non-HTTP redirect is reported as a sync error', () async {
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    final passwords = _Passwords();
    await passwords.write(_account.secretKey, _password);
    final httpClient = MockClient((request) async {
      expect(request.url, _root);
      return _response(
        '',
        status: 302,
        headers: {'location': 'ftp://127.0.0.1/resource'},
      );
    });
    addTearDown(httpClient.close);
    final service = CalendarService(cache, passwords, httpClient);
    await expectLater(service.sync(_account), throwsA(CalendarError.origin));
  });

  test('CalDAV limits preserve a previously synced resource and token', () async {
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    await cache.saveCalendars([CalendarInfo(href: _cal, name: 'Cached')]);
    final uri = _cal.resolve('preserved.ics');
    final old = CalendarResource(
      calendar: _cal,
      href: uri,
      etag: '"old"',
      raw: 'cached',
    );
    await cache.apply(_cal, 'old-token', {uri: old});

    final httpClient = MockClient((request) async {
      if (request.method == 'GET') {
        return http.Response.bytes(List.filled(maxCalendarBytes + 1, 65), 200);
      }
      if (request.method == 'PROPFIND') {
        return _response(_multi(_calendar(_cal.path, write: true)));
      }
      if (request.body.contains('calendar-multiget')) {
        final calendar =
            'BEGIN:VCALENDAR\r\nSUMMARY:${'a' * maxCalendarLine}\r\nEND:VCALENDAR';
        return _response(
          _multi(
            _entry(
              uri.path,
              '<d:getetag>"new"</d:getetag><c:calendar-data>$calendar</c:calendar-data>',
            ),
          ),
        );
      }
      return _response(
        _multi(
          _token('next-token') +
              _entry(uri.path, '<d:getetag>"new"</d:getetag>'),
        ),
      );
    });
    addTearDown(httpClient.close);
    final client = CalDavClient(httpClient, _account, _password);
    await expectLater(
      client.getResource(_cal, uri),
      throwsA(isA<CalendarInputLimit>()),
    );
    await expectLater(
      CalendarSync(cache, client).run(),
      throwsA(isA<CalendarInputLimit>()),
    );
    final snapshot = await cache.snapshot();
    expect(snapshot.calendars.single.syncToken, 'old-token');
    expect(snapshot.resources.single.raw, old.raw);
  });

  test(
    'a calendar over the input limit does not stop the others from syncing',
    () async {
      final cache = await CalendarCache.open(':memory:');
      addTearDown(cache.close);
      final client = _OneLargeCalendar();
      for (var run = 0; run < 2; run++) {
        await expectLater(
          CalendarSync(cache, client).run(),
          throwsA(isA<CalendarInputLimit>()),
        );
      }
      final snapshot = await cache.snapshot();
      expect(
        {
          for (final calendar in snapshot.calendars)
            calendar.name: calendar.syncToken,
        },
        {'Large': null, 'Work': 'next'},
      );
      expect(snapshot.resources.map((resource) => resource.calendar), [
        _OneLargeCalendar.work,
      ]);
    },
  );

  test(
    'a missing strong DAV validator stops a write with a specific failure',
    () async {
      final href = _cal.resolve('no-etag.ics');
      final httpClient = MockClient((request) async {
        if (request.method == 'GET') {
          return _response(
            'calendar',
            status: 200,
            headers: {'etag': 'W/"web"'},
          );
        }
        expect(request.method, 'PROPFIND');
        return _response(
          _multi(_entry(href.path, '<d:getetag>W/"dav"</d:getetag>')),
        );
      });
      addTearDown(httpClient.close);
      await expectLater(
        CalDavClient(
          httpClient,
          _account,
          _password,
        ).getResourceForWrite(_cal, href),
        throwsA(isA<UnusableResourceEtag>()),
      );
    },
  );

  test('caches malformed UTF-8 and incomplete resources beside a readable event', () async {
    final good =
        'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:good\r\n'
        'DTSTART:20261130T090000Z\r\nSUMMARY:Petřín & sady\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    final invalid = [66, 69, 71, 73, 78, 255, 128, 10];
    final mock = MockClient((request) async {
      if (request.body.contains('sync-collection')) {
        return _response(
          _multi(
            [
                  for (final name in ['good', 'broken', 'invalid'])
                    _entry('/cal/$name.ics', '<d:getetag>"$name"</d:getetag>'),
                ].join() +
                _token('token'),
          ),
        );
      }
      expect(request.method, 'REPORT');
      final report = _multi(
        [
          _entry(
            '/cal/good.ics',
            '<d:getetag>"good"</d:getetag>'
                '<c:calendar-data>${good.replaceAll('&', '&amp;')}</c:calendar-data>',
          ),
          _entry(
            '/cal/broken.ics',
            '<d:getetag>"broken"</d:getetag>'
                '<c:calendar-data>BEGIN:VCALENDAR</c:calendar-data>',
          ),
          _entry(
            '/cal/invalid.ics',
            '<d:getetag>"invalid"</d:getetag>'
                '<c:calendar-data>PLACEHOLDER</c:calendar-data>',
          ),
        ].join(),
      ).split('PLACEHOLDER');
      return http.Response.bytes([
        ...utf8.encode(report.first),
        ...invalid,
        ...utf8.encode(report.last),
      ], 207);
    });
    addTearDown(mock.close);
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    final calendar = CalendarInfo(href: _cal, name: 'Test');
    await cache.saveCalendars([calendar]);
    await CalendarSync(
      cache,
      CalDavClient(mock, _account, _password),
    ).syncCalendar(calendar);
    final snapshot = await cache.snapshot();
    expect(snapshot.resources, hasLength(3));
    expect(
      snapshot.resources
          .singleWhere((resource) => resource.href.path.endsWith('invalid.ics'))
          .bytes,
      invalid,
    );
    expect(
      snapshot.resources
          .singleWhere((resource) => resource.href.path.endsWith('good.ics'))
          .raw,
      good,
    );
    final index = EventIndex(snapshot, tz.UTC);
    expect(
      index.search('PETRIN', DateTime.utc(2026, 11, 30)).single.title,
      'Petřín & sady',
    );
    expect(
      index.search('r\u030cin', DateTime.utc(2026, 11, 30)).single.title,
      'Petřín & sady',
    );
  });

  test('parses namespaced properties, successful propstats and tombstones', () {
    final xml = _multi('''
<d:response><d:href>/cal/a&amp;b.ics</d:href>
<d:propstat><d:prop><d:getetag>"current"</d:getetag>
<a:getetag>"wrong namespace"</a:getetag></d:prop><d:status>HTTP/2 200</d:status></d:propstat>
<d:propstat><d:prop><c:calendar-data>unavailable</c:calendar-data></d:prop>
<d:status>HTTP/1.1 404 Not Found</d:status></d:propstat></d:response>
<d:response><d:href>/cal/deleted.ics</d:href><d:status>HTTP/1.1 410 Gone</d:status></d:response>
${_token('opaque &amp; token')}''');
    final response = DavMultiStatus.parse(xml);
    final data = response.entries.first;
    expect(data.href, '/cal/a&b.ics');
    expect(data.property(dav, 'getetag')!.innerText, '"current"');
    expect(data.property(caldav, 'calendar-data'), isNull);
    expect(response.entries.last.status, 410);
    expect(response.token, 'opaque & token');
    expect(() => DavMultiStatus.parse('<multistatus/>'), throwsFormatException);
  });

  test('discovers homes and filters calendar components with preemptive authorization', () async {
    final visited = <String>[];
    final httpClient = MockClient((request) async {
      visited.add(request.url.path);
      expect(request.method, 'PROPFIND');
      expect(
        request.headers['Authorization'],
        'Basic ${base64Encode(utf8.encode('local-test:$_password'))}',
      );
      switch (request.url.path) {
        case '/':
          expect(request.headers['Depth'], '0');
          return _response(
            _multi(
              _entry(
                '/',
                '<d:current-user-principal><d:href>/principal/</d:href></d:current-user-principal>',
              ),
            ),
          );
        case '/principal/':
          return _response(
            _multi(
              _entry(
                '/principal/',
                '<c:calendar-home-set><d:href>/home/</d:href></c:calendar-home-set>',
              ),
            ),
          );
        case '/home/':
          expect(request.headers['Depth'], '1');
          return _response(
            _multi(
              _calendar('/home/one/') +
                  _calendar('/home/two/', write: true) +
                  _calendar('/home/tasks/', component: 'VTODO'),
            ),
          );
        default:
          fail('Unexpected discovery URL');
      }
    });
    addTearDown(httpClient.close);
    final found = await CalDavClient(
      httpClient,
      _account,
      _password,
    ).discover();
    expect(visited, ['/', '/principal/', '/home/']);
    expect(found.map((item) => item.name), ['Práce', 'Práce']);
    expect(found.map((item) => item.readOnly), [true, false]);
    expect(found.first.color, '#214365FF');
  });

  test('does not send credentials to a different origin on redirect or discovery', () async {
    final other = _root.replace(port: _root.port + 1);
    for (final redirect in [true, false]) {
      var requests = 0;
      final httpClient = MockClient((request) async {
        requests++;
        expect(request.url, _root);
        if (redirect) {
          return _response('', status: 302, headers: {'location': '$other'});
        }
        return _response(
          _multi(
            _entry(
              '/',
              '<d:current-user-principal><d:href>$other</d:href></d:current-user-principal>',
            ),
          ),
        );
      });
      addTearDown(httpClient.close);
      await expectLater(
        CalDavClient(httpClient, _account, _password).discover(),
        throwsA(
          isA<DavFailure>().having(
            (failure) => failure.operation,
            'operation',
            'origin',
          ),
        ),
      );
      expect(requests, 1);
    }
  });

  test('uses ETags when sync is unsupported and fetches only changed objects', () async {
    var failing = false;
    var revised = false;
    final requests = <String>[];
    final mock = MockClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      if (request.method == 'REPORT' &&
          request.body.contains('<D:sync-collection')) {
        return _response('', status: 501);
      }
      if (request.method == 'PROPFIND') {
        return _response(
          _multi(
            _entry(
                  '/cal/',
                  '<d:resourcetype><d:collection/></d:resourcetype>',
                ) +
                _entry(
                  '/cal/a.ics',
                  '<d:getetag>"${revised ? 'new' : 'old'}"</d:getetag>',
                ) +
                (revised
                    ? ''
                    : _entry('/cal/b.ics', '<d:getetag>"b"</d:getetag>')),
          ),
        );
      }
      if (request.method == 'REPORT') {
        if (failing) return _response(_multi(''));
        return _response(
          _multi(
            [
              for (final file in ['a', 'b'])
                if (request.body.contains('/cal/$file.ics'))
                  _entry(
                    '/cal/$file.ics',
                    '<d:getetag>"${file == 'a' ? (revised ? 'new' : 'old') : 'b'}"</d:getetag>'
                        '<c:calendar-data>\uFEFFBEGIN:VCALENDAR\r\nX-SOURCE:${file == 'a' ? (revised ? 'new' : 'old') : 'b'}\nEND:VCALENDAR\r\n</c:calendar-data>',
                  ),
            ].join(),
          ),
        );
      }
      throw StateError('Unexpected request ${request.method}');
    });
    addTearDown(mock.close);
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    final calendar = CalendarInfo(href: _cal, name: 'Calendar');
    await cache.saveCalendars([calendar]);
    final sync = CalendarSync(cache, CalDavClient(mock, _account, _password));
    expect(await sync.syncCalendar(calendar), isTrue);
    expect((await cache.snapshot()).resources, hasLength(2));
    expect(requests.where((request) => request.startsWith('GET')), isEmpty);

    requests.clear();
    expect(await sync.syncCalendar(calendar), isFalse);
    expect(requests, ['REPORT /cal/', 'PROPFIND /cal/']);

    failing = true;
    revised = true;
    await expectLater(sync.syncCalendar(calendar), throwsA(isA<DavFailure>()));
    expect((await cache.snapshot()).resources, hasLength(2));
    expect(
      (await cache.snapshot()).resources
          .firstWhere((r) => r.href.path.endsWith('a.ics'))
          .etag,
      '"old"',
    );

    failing = false;
    expect(await sync.syncCalendar(calendar), isTrue);
    final current = (await cache.snapshot()).resources.single;
    expect(current.etag, '"new"');
    expect(
      current.raw,
      '\uFEFFBEGIN:VCALENDAR\r\nX-SOURCE:new\nEND:VCALENDAR\r\n',
    );
  });

  test('reconciles an invalidated opaque token without adopting a failed partial report', () async {
    var listing = false;
    final mock = MockClient((request) async {
      if (request.method == 'REPORT') {
        expect(request.body, contains('<D:sync-token>old</D:sync-token>'));
        if (listing) {
          return _response(
            '<d:error xmlns:d="DAV:"><d:valid-sync-token/></d:error>',
            status: 403,
          );
        }
        return _response(
          _multi(
            _entry('/cal/a.ics', '<d:getetag>"old"</d:getetag>', status: 500) +
                _token('partial'),
          ),
        );
      }
      expect(request.method, 'PROPFIND');
      return _response(
        _multi(
          _entry('/cal/', '<d:resourcetype><d:collection/></d:resourcetype>'),
        ),
      );
    });
    addTearDown(mock.close);
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    await cache.saveCalendars([CalendarInfo(href: _cal, name: 'Calendar')]);
    final href = _cal.resolve('a.ics');
    await cache.apply(_cal, 'old', {
      href: CalendarResource(
        calendar: _cal,
        href: href,
        etag: '"old"',
        raw: 'old',
      ),
    });
    final calendar = (await cache.calendars()).single;
    final sync = CalendarSync(cache, CalDavClient(mock, _account, _password));
    await expectLater(sync.syncCalendar(calendar), throwsA(isA<DavFailure>()));
    expect((await cache.snapshot()).resources.single.raw, 'old');
    expect((await cache.calendars()).single.syncToken, 'old');
    listing = true;
    await sync.syncCalendar(calendar);
    expect((await cache.snapshot()).resources, isEmpty);
    expect((await cache.calendars()).single.syncToken, isNull);
  });

  test(
    'a calendar creation whose responses are both lost needs a sync',
    () async {
      final attempts = <Uri>[];
      final mock = MockClient((request) async {
        if (request.method == 'PROPFIND') {
          return _response(
            _multi(
              _entry(
                '/',
                '<c:calendar-home-set><d:href>/cal/</d:href></c:calendar-home-set>',
              ),
            ),
          );
        }
        expect(request.method, 'MKCALENDAR');
        attempts.add(request.url);
        throw TimeoutException('response lost');
      });
      addTearDown(mock.close);
      final client = CalDavClient(
        mock,
        Account(secretKey: 'unused', url: _root, username: 'local-test'),
        _password,
      );
      await expectLater(
        client.createCalendar('Trips'),
        throwsA(
          isA<DavFailure>().having(
            (failure) => failure.problem,
            'problem',
            DavProblem.unverified,
          ),
        ),
      );
      expect(attempts, hasLength(2));
      expect(attempts.toSet(), hasLength(1));
    },
  );

  test('maps CalDAV problems to account errors', () async {
    final mock = MockClient((request) async {
      expect(request.method, 'PROPFIND');
      return _response(
        _multi(
          request.url.path == '/cal/'
              ? _calendar('/cal/')
              : _entry(request.url.path, '<d:displayname>Root</d:displayname>'),
        ),
      );
    });
    addTearDown(mock.close);
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    final secrets = _Passwords()..values['fixture'] = _password;
    final service = CalendarService(cache, secrets, mock);
    final atCalendar = Account(
      secretKey: 'fixture',
      url: _cal,
      username: 'local-test',
    );
    final shown = CalendarInfo(href: _cal, name: 'Práce', readOnly: false);
    await cache.saveCalendars([shown]);
    await expectLater(
      service.createCalendar(atCalendar, 'New'),
      throwsA(CalendarError.calendarHomeRequired),
    );
    await expectLater(
      service.updateCalendar(atCalendar, shown, 'Renamed', null),
      throwsA(CalendarError.authentication),
    );
    await expectLater(
      service.sync(_account),
      throwsA(CalendarError.noCalendars),
    );
  });

  test('keeps the previous offline account on rejected replacement', () async {
    final mock = MockClient((request) async {
      if (request.url.path == '/cal/') {
        return _response(_multi(_calendar('/cal/')));
      }
      return _response('', status: 401);
    });
    addTearDown(mock.close);
    final cache = await CalendarCache.open(':memory:');
    addTearDown(cache.close);
    final secrets = _Passwords();
    final service = CalendarService(cache, secrets, mock);
    final account = await service.connect(
      url: _cal,
      username: 'old',
      password: _password,
      previous: null,
    );
    expect(secrets.values, {account.secretKey: _password});
    final href = _cal.resolve('cached.ics');
    await cache.apply(_cal, 'first', {
      href: CalendarResource(
        calendar: _cal,
        href: href,
        etag: '"cached"',
        raw: 'cached',
      ),
    });
    await expectLater(
      service.connect(
        url: _root,
        username: 'new',
        password: 'wrong-password',
        previous: account,
      ),
      throwsA(CalendarError.authentication),
    );
    expect((await cache.account())?.secretKey, account.secretKey);
    expect((await cache.snapshot()).resources.single.raw, 'cached');
    expect(secrets.values, {account.secretKey: _password});
  });
  test(
    'migrates a v1 cache without changing its account or calendar visibility',
    () async {
      final scratch = await Directory('../.ai/test-cache')
          .create(recursive: true);
      final directory = await scratch.createTemp('migration-');
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/calendar.sqlite';
      sqfliteFfiInit();
      final original = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE account (id INTEGER PRIMARY KEY, secret_key TEXT, url TEXT, username TEXT)',
            );
            await db.execute(
              'CREATE TABLE calendar (href TEXT PRIMARY KEY, name TEXT, color TEXT, read_only INTEGER, visible INTEGER, sync_token TEXT)',
            );
            await db.execute(
              'CREATE TABLE resource (calendar TEXT, href TEXT, etag TEXT, raw BLOB, PRIMARY KEY (calendar, href))',
            );
          },
        ),
      );
      await original.insert('account', {
        'id': 1,
        'secret_key': 'saved-key',
        'url': _root.toString(),
        'username': 'test',
      });
      await original.insert('calendar', {
        'href': _cal.toString(),
        'name': 'Test',
        'read_only': 0,
        'visible': 0,
        'sync_token': 'saved-token',
      });
      await original.insert('resource', {
        'calendar': _cal.toString(),
        'href': _cal.resolve('original.ics').toString(),
        'etag': '"original"',
        'raw': utf8.encode('BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n'),
      });
      await original.close();
      final cache = await CalendarCache.open(path);
      addTearDown(cache.close);
      expect((await cache.account())?.secretKey, 'saved-key');
      expect((await cache.calendars()).single.visible, isFalse);
      expect((await cache.calendars()).single.syncToken, 'saved-token');
      expect((await cache.snapshot()).resources.single.etag, '"original"');
      expect(await cache.preferences(), isEmpty);
      await cache.setPreferences({'timedReminders': '[2820]'});
      expect(await cache.preferences(), {'timedReminders': '[2820]'});
    },
  );

  test(
    'reopens medication writes after a version 3 client opens the cache',
    () async {
      final directory = await Directory.systemTemp.createTemp('older-cache-');
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/calendar.sqlite';
      final original = await CalendarCache.open(path);
      await original.beginMedicationWrite(
        'id',
        'Medicine',
        'intent',
        'payload',
      );
      await original.close();
      final older = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(version: 3),
      );
      expect(await older.getVersion(), 3);
      await older.close();

      final reopened = await CalendarCache.open(path);
      addTearDown(reopened.close);
      expect(await reopened.medicationWrite('id'), (
        intent: 'intent',
        payload: 'payload',
      ));
    },
  );

  test(
    'a reader finds the last complete state after the app was killed',
    () async {
      final directory = await Directory.systemTemp.createTemp('killed-cache-');
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/cache.sqlite';
      final cache = await CalendarCache.open(path);
      await cache.setPreferences({'language': 'en'});
      await cache.close();
      final app = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      addTearDown(app.close);
      // With a tiny cache SQLite changes the file before the commit.
      await app.rawQuery('PRAGMA cache_size = 1');
      await app.execute('BEGIN');
      await app.update('preference', {'value': 'cs'});
      await app.execute(
        'CREATE TABLE filler AS WITH RECURSIVE n(i) AS '
        '(SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 500) '
        'SELECT randomblob(500) FROM n',
      );
      final killed = '${directory.path}/killed.sqlite';
      for (final suffix in ['', '-journal']) {
        await File('$path$suffix').copy('$killed$suffix');
      }

      final reader = await CalendarCache.openReadOnly(killed);
      addTearDown(reader.close);
      expect(await reader.preferences(), {'language': 'en'});
      await expectLater(
        reader.setPreferences({'language': 'cs'}),
        throwsA(isA<DatabaseException>()),
      );
    },
  );

  test('reopens the offline cache with raw resources, sync state and visibility', () async {
    final scratch = await Directory('../.ai/test-cache')
        .create(recursive: true);
    final directory = await scratch.createTemp('calendar-');
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/calendar.sqlite';
    final first = await CalendarCache.open(path);
    final href = _cal.resolve('a.ics');
    const raw =
        '\uFEFFBEGIN:VCALENDAR\r\nX-UNRECOGNIZED:žluťoučký\nEND:VCALENDAR\r\n';
    try {
      await first.setAccount(_account, [
        CalendarInfo(href: _cal, name: 'Calendar'),
      ], replace: false);
      await first.setVisible(_cal, false);
      await first.apply(_cal, 'first', {
        href: CalendarResource(
          calendar: _cal,
          href: href,
          etag: '"offline"',
          raw: raw,
        ),
      });
    } finally {
      await first.close();
    }
    final reopened = await CalendarCache.open(path);
    try {
      expect((await reopened.account())!.url, _root);
      final persisted = await reopened.snapshot();
      expect(persisted.calendars.single.visible, isFalse);
      expect(persisted.calendars.single.syncToken, 'first');
      expect(persisted.resources.single.etag, '"offline"');
      expect(persisted.resources.single.raw, raw);
    } finally {
      await reopened.close();
    }
  });
}
