import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/core/event_index.dart';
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
    await sync.syncCalendar(calendar);
    expect((await cache.snapshot()).resources, hasLength(2));
    expect(requests.where((request) => request.startsWith('GET')), isEmpty);

    requests.clear();
    await sync.syncCalendar(calendar);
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
    await sync.syncCalendar(calendar);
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
