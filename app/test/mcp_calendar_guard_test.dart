import 'package:easycalendar/core/calendar.dart';
import 'package:easycalendar/data/caldav.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final origin = Uri.parse('http://127.0.0.1:18142');
  final href = origin.resolve('/fixture/calendar/');
  const etag = '"created-empty"';
  const token = '<opaquelocktoken:fixture>';
  const accountName = 'fixture';

  for (final (label, depth, members, actualEtag, success) in [
    (
      'checks a still-empty collection while holding a recursive lock',
      'infinity',
      '',
      etag,
      true,
    ),
    (
      'keeps a collection containing another client’s event',
      'infinity',
      '<D:response><D:href>/fixture/calendar/external.ics</D:href>'
          '<D:status>HTTP/1.1 200 OK</D:status></D:response>',
      etag,
      false,
    ),
    (
      'keeps a collection with a newer version',
      'infinity',
      '',
      '"changed"',
      false,
    ),
    (
      'keeps a collection if child writes cannot be locked',
      '0',
      '',
      etag,
      false,
    ),
  ]) {
    test(label, () async {
      final requests = <String>[];
      var journaled = false;
      final client = MockClient((request) async {
        requests.add(request.method);
        expect(request.url, href);
        switch (request.method) {
          case 'LOCK':
            expect(request.headers['depth'], 'infinity');
            return http.Response(
              '''
<D:prop xmlns:D="DAV:"><D:lockdiscovery>
  <D:activelock><D:depth>$depth</D:depth><D:timeout>Second-180</D:timeout></D:activelock>
</D:lockdiscovery></D:prop>
''',
              200,
              headers: {'lock-token': token},
            );
          case 'PROPFIND':
            expect(request.headers['depth'], '1');
            return http.Response('''
<D:multistatus xmlns:D="DAV:">
<D:response><D:href>${href.path}</D:href><D:propstat>
<D:prop><D:getetag>$actualEtag</D:getetag></D:prop>
<D:status>HTTP/1.1 200 OK</D:status>
</D:propstat></D:response>
$members
</D:multistatus>
''', 207);
          case 'DELETE':
            expect(journaled, true);
            expect(request.headers['if-match'], etag);
            expect(request.headers['if'], '($token)');
            return http.Response('', 204);
          case 'UNLOCK':
            expect(request.headers['lock-token'], token);
            return http.Response('', 204);
          default:
            throw StateError('Unexpected DAV method');
        }
      });
      addTearDown(client.close);
      final dav = CalDavClient(
        client,
        Account(secretKey: 'fixture', url: origin, username: accountName),
        'fixture',
      );
      final deletion = dav.deleteEmptyCalendar(
        href,
        etag,
        beforeDelete: () => journaled = true,
      );
      if (success) {
        await deletion;
      } else {
        await expectLater(
          deletion,
          throwsA(
            depth == 'infinity'
                ? isA<ResourceConflict>()
                : isA<UnusableResourceEtag>(),
          ),
        );
      }
      expect(journaled, success);
      expect(requests, [
        'LOCK',
        if (depth == 'infinity') 'PROPFIND',
        if (success) 'DELETE',
        'UNLOCK',
      ]);
    });
  }
}
