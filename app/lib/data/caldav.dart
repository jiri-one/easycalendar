import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

import '../core/calendar.dart';
import '../core/calendar_file.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import '../core/event_edit.dart' show randomCalendarUid;

const dav = 'DAV:';
const caldav = 'urn:ietf:params:xml:ns:caldav';
const apple = 'http://apple.com/ns/ical/';
const _namespaces = 'xmlns:D="DAV:" xmlns:C="$caldav" xmlns:A="$apple"';
const _discoveryProperties = '''
<D:resourcetype/><D:displayname/><D:current-user-principal/>
<C:calendar-home-set/><C:supported-calendar-component-set/>
<D:current-user-privilege-set/><A:calendar-color/>
''';

Uri accountUri(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      !(uri.scheme == 'https' ||
          (uri.scheme == 'http' &&
              const ['127.0.0.1', 'localhost', '::1'].contains(uri.host)))) {
    throw const FormatException('Use HTTPS or a loopback HTTP URL');
  }
  return uri;
}

String _withoutTrailingSlash(String path) =>
    path.endsWith('/') ? path.substring(0, path.length - 1) : path;

bool _sameCollection(Uri a, Uri b) =>
    _withoutTrailingSlash(a.path) == _withoutTrailingSlash(b.path);

Uri calendarMemberUri(Uri parent, String name) => parent.replace(
  path: '${_withoutTrailingSlash(parent.path)}/${Uri.encodeComponent(name)}',
);

String _escape(String text) =>
    const HtmlEscape(HtmlEscapeMode.element).convert(text);

extension _Children on XmlElement {
  Iterable<XmlElement> elements(String namespace, String name) =>
      childElements.where(
        (element) =>
            element.localName == name && element.namespaceUri == namespace,
      );

  XmlElement? element(String namespace, String name) =>
      elements(namespace, name).firstOrNull;
}

int? _status(XmlElement element) {
  final status = element.element(dav, 'status');
  if (status == null) return null;
  final code = RegExp(r'^HTTP/\S+\s+(\d{3})(?:\s|$)')
      .firstMatch(status.innerText.trim());
  if (code == null) throw const FormatException('Invalid DAV status');
  return int.parse(code[1]!);
}

class DavEntry {
  DavEntry._(this.href, this.status, this._properties, this.propertyStatuses);

  final String href;
  final int? status;
  final List<XmlElement> _properties;
  final List<int> propertyStatuses;

  XmlElement? property(String namespace, String name) => _properties
      .where(
        (element) =>
            element.namespaceUri == namespace && element.localName == name,
      )
      .firstOrNull;
}

class DavMultiStatus {
  const DavMultiStatus(this.entries, this.token, {this.byteEscaped = false});

  factory DavMultiStatus.parse(String body, {bool byteEscaped = false}) {
    final root = XmlDocument.parse(body).rootElement;
    if (root.namespaceUri != dav || root.localName != 'multistatus') {
      throw const FormatException('Expected a DAV multistatus response');
    }
    final entries = <DavEntry>[];
    for (final response in root.elements(dav, 'response')) {
      final href = response.element(dav, 'href')?.innerText.trim();
      if (href == null || href.isEmpty) {
        throw const FormatException('Missing DAV href');
      }
      final properties = <XmlElement>[];
      final statuses = <int>[];
      for (final propstat in response.elements(dav, 'propstat')) {
        final status = _status(propstat);
        if (status == null) {
          throw const FormatException('Missing DAV property status');
        }
        statuses.add(status);
        if (status >= 200 && status < 300) {
          properties.addAll(propstat.element(dav, 'prop')?.childElements ?? []);
        }
      }
      final status = _status(response);
      if (status == null && statuses.isEmpty) {
        throw const FormatException('Missing DAV response status');
      }
      entries.add(
        DavEntry._(
          byteEscaped ? utf8.decode(_calendarBytes(href, true)) : href,
          status,
          properties,
          statuses,
        ),
      );
    }
    final token = root.element(dav, 'sync-token')?.innerText.trim();
    return DavMultiStatus(
      entries,
      token == '' ? null : token,
      byteEscaped: byteEscaped,
    );
  }

  final bool byteEscaped;
  final List<DavEntry> entries;
  final String? token;
}

enum DavProblem { origin, discovery, homeRequired, unverified, readOnly }

class DavFailure implements Exception {
  const DavFailure(
    this.operation, {
    this.status,
    this.syncUnavailable = false,
    this.problem,
  });

  final String operation;
  final int? status;
  final bool syncUnavailable;
  final DavProblem? problem;

  @override
  String toString() =>
      'CalDAV $operation failed${status == null ? '' : ' ($status)'}';
}

class DavChange {
  const DavChange(this.href, {this.etag, this.deleted = false});

  final Uri href;
  final String? etag;
  final bool deleted;
}

class DavChanges {
  const DavChanges(this.items, this.token);

  final List<DavChange> items;
  final String? token;
}

class CalDavClient {
  CalDavClient(this._http, this.account, String password)
    : _authorization =
          'Basic ${base64Encode(utf8.encode('${account.username}:$password'))}';

  final http.Client _http;
  final Account account;
  final String _authorization;

  Uri _resolve(Uri base, String href) {
    final uri = base.resolve(href);
    if ((uri.scheme != 'http' && uri.scheme != 'https') ||
        !uri.hasAuthority ||
        uri.origin != account.url.origin ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      throw const DavFailure('origin', problem: DavProblem.origin);
    }
    return uri;
  }

  Future<(Uri, http.Response)> _request(
    String method,
    Uri uri, {
    String? body,
    int? depth,
    Map<String, String> headers = const {},
    List<int>? calendarBody,
    bool redirectsAllowed = true,
  }) async {
    var current = _resolve(account.url, uri.toString());
    for (var redirects = 0; redirects <= 5; redirects++) {
      final request = http.Request(method, current)
        ..followRedirects = false
        ..headers['Authorization'] = _authorization;
      request.headers.addAll(headers);
      if (depth != null) request.headers['Depth'] = '$depth';
      if (body != null) {
        request.headers['Content-Type'] = 'application/xml; charset=utf-8';
        request.bodyBytes = utf8.encode(body);
      }
      if (calendarBody != null) {
        request.headers['Content-Type'] = 'text/calendar; charset=utf-8';
        request.bodyBytes = calendarBody;
      }
      final response = await _sendBounded(
        _http,
        request,
        method == 'GET' ? maxCalendarBytes : 32 * 1024 * 1024,
      ).timeout(const Duration(seconds: 20));
      final target = response.headers['location'];
      if (redirectsAllowed &&
          const [301, 302, 303, 307, 308].contains(response.statusCode) &&
          target != null) {
        current = _resolve(current, target);
        continue;
      }
      return (current, response);
    }
    throw const DavFailure('redirect');
  }

  Future<(Uri, DavMultiStatus)> _xml(
    String method,
    Uri uri,
    String operation,
    String body, {
    int? depth,
  }) async {
    final (actual, response) = await _request(
      method,
      uri,
      body: body,
      depth: depth,
    );
    final status = response.statusCode;
    if (status != 207) {
      final syncUnavailable =
          operation == 'sync-collection' &&
          (const [400, 405, 409, 410, 501, 507].contains(status) ||
              status == 403 && _invalidSyncToken(response));
      throw DavFailure(
        operation,
        status: status,
        syncUnavailable: syncUnavailable,
      );
    }
    try {
      final bytes = response.bodyBytes;
      final multiget = operation == 'calendar-multiget';
      return (actual, await Isolate.run(() => _parseDav(bytes, multiget)));
    } on XmlException {
      throw DavFailure(operation);
    } on FormatException {
      throw DavFailure(operation);
    } on StateError {
      throw DavFailure(operation);
    }
  }

  bool _invalidSyncToken(http.Response response) {
    try {
      final root = XmlDocument.parse(utf8.decode(response.bodyBytes))
          .rootElement;
      return root.element(dav, 'valid-sync-token') != null ||
          root.element(dav, 'supported-report') != null;
    } on XmlException {
      return false;
    } on FormatException {
      return false;
    } on StateError {
      return false;
    }
  }

  Future<(Uri, DavMultiStatus)> _props(Uri uri, String props, int depth) =>
      _xml(
        'PROPFIND',
        uri,
        'PROPFIND',
        '<D:propfind $_namespaces><D:prop>$props</D:prop></D:propfind>',
        depth: depth,
      );

  CalendarInfo? _calendar(Uri base, DavEntry entry) {
    if (entry.property(dav, 'resourcetype')?.element(caldav, 'calendar') ==
        null) {
      return null;
    }
    final set = entry.property(caldav, 'supported-calendar-component-set');
    if (set != null &&
        !set
            .elements(caldav, 'comp')
            .any(
              (item) => item.getAttribute('name')?.toUpperCase() == 'VEVENT',
            )) {
      return null;
    }
    final href = _resolve(base, entry.href);
    final display = entry.property(dav, 'displayname')?.innerText.trim();
    final privileges =
        entry
            .property(dav, 'current-user-privilege-set')
            ?.elements(dav, 'privilege') ??
        [];
    final canWriteContent = privileges.any(
      (privilege) =>
          privilege.element(dav, 'all') != null ||
          privilege.element(dav, 'write') != null ||
          privilege.element(dav, 'write-content') != null,
    );
    final color = entry.property(apple, 'calendar-color')?.innerText.trim();
    return CalendarInfo(
      href: href,
      name: display == null || display.isEmpty
          ? href.pathSegments.where((part) => part.isNotEmpty).lastOrNull ??
                href.host
          : display,
      color: color,
      readOnly: !canWriteContent,
    );
  }

  String? _href(DavEntry entry, String namespace, String name) =>
      entry.property(namespace, name)?.element(dav, 'href')?.innerText.trim();

  Uri get _wellKnown => account.url.resolve('/.well-known/caldav');

  // A server root without DAV leaves discovery to the RFC 6764 location.
  Future<T?> _unlessMissing<T>(Future<T> request) async {
    try {
      return await request;
    } on DavFailure catch (failure) {
      if (const [404, 405, 501].contains(failure.status)) return null;
      rethrow;
    }
  }

  Future<List<CalendarInfo>> discover() async {
    if (await _unlessMissing(_props(account.url, _discoveryProperties, 0))
        case (final base, final root)) {
      if (await _homes(base, root) case final calendars?) return calendars;
      if (base.path == '/.well-known/caldav') throw _noCalendars;
    }
    final (base, root) = await _props(_wellKnown, _discoveryProperties, 0);
    return await _homes(base, root) ?? (throw _noCalendars);
  }

  static const _noCalendars = DavFailure(
    'calendar discovery',
    problem: DavProblem.discovery,
  );

  Future<List<CalendarInfo>?> _homes(Uri base, DavMultiStatus root) async {
    final entry = root.entries.firstOrNull;
    if (entry == null) return null;
    final direct = _calendar(base, entry);
    if (direct != null) return [direct];
    final homes = await _homeUrls(base, entry);
    if (homes.isEmpty) return null;

    final calendars = <Uri, CalendarInfo>{};
    for (final home in homes) {
      final (actual, listing) = await _props(home, _discoveryProperties, 1);
      for (final item in listing.entries) {
        final home = _sameCollection(_resolve(actual, item.href), actual);
        final status = item.status;
        final successful = item.propertyStatuses.any(
          (code) => code >= 200 && code < 300,
        );
        if (home && status == null && !successful) {
          throw DavFailure(
            'calendar discovery',
            status: item.propertyStatuses.firstOrNull,
            problem: DavProblem.discovery,
          );
        }
        if (status != null && status != 200) {
          if (!home && const [403, 404, 410].contains(status)) {
            continue;
          }
          throw DavFailure(
            'calendar discovery',
            status: status,
            problem: DavProblem.discovery,
          );
        }
        final calendar = _calendar(actual, item);
        if (calendar != null) calendars[calendar.href] = calendar;
      }
    }
    return calendars.values.toList();
  }

  Future<Set<Uri>> _homeUrls(Uri base, DavEntry entry) async {
    final homes = <Uri>{};
    void addHomes(Uri base, DavEntry response) {
      for (final home
          in response
                  .property(caldav, 'calendar-home-set')
                  ?.elements(dav, 'href') ??
              <XmlElement>[]) {
        if (home.innerText.trim().isNotEmpty) {
          homes.add(_resolve(base, home.innerText.trim()));
        }
      }
    }

    final principal = _href(entry, dav, 'current-user-principal');
    if (principal != null && principal.isNotEmpty) {
      final target = _resolve(base, principal);
      if (target != base) {
        final (principalBase, result) = await _props(
          target,
          '<C:calendar-home-set/>',
          0,
        );
        for (final entry in result.entries) {
          addHomes(principalBase, entry);
        }
      }
    }
    if (homes.isEmpty) addHomes(base, entry);
    return homes;
  }

  Future<Set<String>> calendarAddresses() async {
    const addresses = '<C:calendar-user-address-set/>';
    const principal = '<D:current-user-principal/>';
    Future<Set<String>> lookup(Uri url) async {
      final (base, listing) = await _props(url, '$principal$addresses', 0);
      final entry = listing.entries.first;
      final href = _href(entry, dav, 'current-user-principal');
      final target = href == null ? base : _resolve(base, href);
      final entries = target == base
          ? listing.entries
          : (await _props(target, addresses, 0)).$2.entries;
      return {
        for (final item in entries)
          for (final href
              in item
                      .property(caldav, 'calendar-user-address-set')
                      ?.elements(dav, 'href') ??
                  <XmlElement>[])
            if (calendarAddress(href.innerText.trim()) case final address?)
              address.toLowerCase(),
      };
    }

    return await _unlessMissing(lookup(account.url)) ?? lookup(_wellKnown);
  }

  Future<CalendarResource?> findEvent(Uri calendar, String uid) async {
    final (base, result) = await _xml(
      'REPORT',
      calendar,
      'calendar-query',
      '<C:calendar-query $_namespaces><D:prop><D:getetag/></D:prop>'
          '<C:filter><C:comp-filter name="VCALENDAR"><C:comp-filter name="VEVENT">'
          '<C:prop-filter name="UID"><C:text-match collation="i;octet">'
          '${_escape(uid)}</C:text-match></C:prop-filter>'
          '</C:comp-filter></C:comp-filter></C:filter></C:calendar-query>',
      depth: 1,
    );
    CalendarResource? match;
    for (final entry in result.entries) {
      final href = _resourceHref(calendar, base, entry.href);
      final resource = await getResource(calendar, href);
      if (resource == null) continue;
      final document = resource.parse();
      if (!document.wellFormed) continue;
      final root = document.calendars.single;
      if (root.components('VEVENT').isEmpty || eventUid(root) != uid) continue;
      if (match != null) throw const ResourceConflict();
      match = resource;
    }
    return match;
  }

  Future<CalendarInfo> createCalendar(
    String name, {
    void Function(Uri)? beforeCreate,
  }) async {
    if (await _unlessMissing(_props(account.url, _discoveryProperties, 0))
        case (final base, final listing)) {
      final entry = listing.entries.firstOrNull;
      if (entry != null && _calendar(base, entry) != null) {
        throw const DavFailure(
          'calendar home required',
          problem: DavProblem.homeRequired,
        );
      }
      final homes = entry == null ? <Uri>{} : await _homeUrls(base, entry);
      if (homes.isNotEmpty) {
        return _createCalendar(homes.first, name, beforeCreate);
      }
    }
    final (base, listing) = await _props(_wellKnown, _discoveryProperties, 0);
    final entry = listing.entries.firstOrNull;
    if (entry == null) throw _noCalendars;
    final homes = await _homeUrls(base, entry);
    if (homes.isEmpty) throw _noCalendars;
    return _createCalendar(homes.first, name, beforeCreate);
  }

  Future<CalendarInfo> _createCalendar(
    Uri home,
    String name,
    void Function(Uri)? beforeCreate,
  ) {
    final id = 'easycalendar-${randomCalendarUid()}';
    final member = calendarMemberUri(home, id);
    final target = member.replace(path: '${member.path}/');

    beforeCreate?.call(target);
    return createCalendarAt(target, name, null);
  }

  Future<CalendarInfo> createCalendarAt(
    Uri target,
    String name,
    String? color, {
    bool retryAfterUncertain = true,
  }) async {
    const condition = ResourcePrecondition.newResource();
    final body =
        '<C:mkcalendar $_namespaces><D:set><D:prop>'
        '<D:displayname>${_escape(name)}</D:displayname>'
        '${color == null ? '' : '<A:calendar-color>${_escape(color)}</A:calendar-color>'}'
        '<C:supported-calendar-component-set><C:comp name="VEVENT"/></C:supported-calendar-component-set>'
        '</D:prop></D:set></C:mkcalendar>';
    for (var attempt = 0; ; attempt++) {
      final http.Response response;
      try {
        (_, response) = await _request(
          'MKCALENDAR',
          target,
          headers: condition.headers,
          body: body,
          redirectsAllowed: false,
        );
      } on Exception catch (error) {
        if (error is! TimeoutException && error is! http.ClientException) {
          rethrow;
        }
        if (attempt == 0 && retryAfterUncertain) continue;
        // A missing response does not establish that the collection is absent.
        throw const DavFailure('MKCALENDAR', problem: DavProblem.unverified);
      }
      if (response.statusCode == 201 ||
          attempt > 0 && const [405, 412].contains(response.statusCode)) {
        return _createdCalendar(target);
      }
      condition.checkStatus(response.statusCode);
      throw DavFailure('MKCALENDAR', status: response.statusCode);
    }
  }

  Future<CalendarInfo> readCalendar(Uri target) async =>
      (await _readCalendar(target, revision: false)).$1;

  Future<(CalendarInfo, String?)> calendarRevision(Uri target) =>
      _readCalendar(target, revision: true);

  Future<(CalendarInfo, String?)> _readCalendar(
    Uri target, {
    required bool revision,
  }) async {
    final (actual, properties) = await _props(
      target,
      revision ? '$_discoveryProperties<D:getetag/>' : _discoveryProperties,
      0,
    );
    for (final entry in properties.entries) {
      final calendar = _calendar(actual, entry);
      if (calendar != null && calendar.href == target) {
        final etag = entry.property(dav, 'getetag')?.innerText.trim();
        return (calendar, ResourcePrecondition.usableEtag(etag) ? etag : null);
      }
    }
    throw const DavFailure('calendar properties');
  }

  Future<CalendarInfo> updateCalendar(
    CalendarInfo shown,
    String name,
    String? color, {
    String? ifMatch,
    void Function()? onAccepted,
  }) async {
    final updatedName = name.trim();
    final updatedColor = color?.trim();
    if (updatedName.isEmpty ||
        updatedName.length > 200 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(updatedName) ||
        updatedColor != null &&
            updatedColor != shown.color &&
            !validCalendarColor(updatedColor)) {
      throw const FormatException('Invalid calendar properties');
    }
    final current = await readCalendar(shown.href);
    if (current.readOnly) {
      throw const DavFailure('PROPPATCH', problem: DavProblem.readOnly);
    }
    if (current.name != shown.name || current.color != shown.color) {
      throw const ResourceConflict();
    }
    final rename = updatedName != shown.name;
    final recolor = updatedColor != shown.color;
    if (!rename && !recolor) return current;
    final assignments = [
      if (rename) '<D:displayname>${_escape(updatedName)}</D:displayname>',
      if (recolor && updatedColor != null)
        '<A:calendar-color>$updatedColor</A:calendar-color>',
    ];
    final removes = recolor && updatedColor == null
        ? '<D:remove><D:prop><A:calendar-color/></D:prop></D:remove>'
        : '';
    final sets = assignments.isEmpty
        ? ''
        : '<D:set><D:prop>${assignments.join()}</D:prop></D:set>';
    final (_, response) = await _request(
      'PROPPATCH',
      shown.href,
      headers: {'If-Match': ?ifMatch},
      body: '<D:propertyupdate $_namespaces>$sets$removes</D:propertyupdate>',
      redirectsAllowed: false,
    );
    if (response.statusCode == 412) throw const ResourceConflict();
    if (response.statusCode != 207) {
      throw DavFailure('PROPPATCH', status: response.statusCode);
    }
    final report = DavMultiStatus.parse(utf8.decode(response.bodyBytes));
    final entry = report.entries.singleOrNull;
    if (entry == null ||
        entry.propertyStatuses.any((status) => status != 200) ||
        rename && entry.property(dav, 'displayname') == null ||
        recolor && entry.property(apple, 'calendar-color') == null) {
      throw const DavFailure('PROPPATCH');
    }
    onAccepted?.call();
    final CalendarInfo saved;
    try {
      saved = await readCalendar(shown.href);
    } on Exception {
      throw const DavFailure(
        'PROPPATCH verification',
        problem: DavProblem.unverified,
      );
    }
    if (!sameCalendarMetadata(
      (saved.name, saved.color),
      (updatedName, updatedColor),
    )) {
      throw const ResourceConflict();
    }
    return saved;
  }

  Future<bool> calendarHasMembers(Uri href) async {
    final (base, listing) = await _props(href, '<D:resourcetype/>', 1);
    final entries = listing.entries.map((entry) => _resolve(base, entry.href));
    if (!entries.contains(href)) throw const DavFailure('calendar members');
    return entries.any((member) => member != href);
  }

  Future<void> deleteEmptyCalendar(
    Uri href,
    String etag, {
    required void Function() beforeDelete,
  }) async {
    if (!ResourcePrecondition.usableEtag(etag)) {
      throw const UnusableResourceEtag();
    }
    final (_, lock) = await _request(
      'LOCK',
      href,
      headers: {'Depth': 'infinity', 'Timeout': 'Second-180'},
      body:
          '<D:lockinfo $_namespaces><D:lockscope><D:exclusive/></D:lockscope>'
          '<D:locktype><D:write/></D:locktype></D:lockinfo>',
      redirectsAllowed: false,
    );
    final token = lock.headers['lock-token'];
    if (lock.statusCode == 423) throw const ResourceConflict();
    if (lock.statusCode != 200 ||
        token == null ||
        !RegExp(r'^<[^\s<>]+>$').hasMatch(token)) {
      throw const UnusableResourceEtag();
    }
    try {
      final result = XmlDocument.parse(utf8.decode(lock.bodyBytes));
      final locks = result.descendantElements.where(
        (node) => node.namespaceUri == dav && node.localName == 'activelock',
      );
      final active = locks.singleOrNull;
      final timeout = active?.element(dav, 'timeout')?.innerText;
      final seconds = int.tryParse(timeout?.replaceFirst('Second-', '') ?? '');
      if (active?.element(dav, 'depth')?.innerText != 'infinity' ||
          timeout != 'Infinite' && (seconds == null || seconds < 60)) {
        throw const UnusableResourceEtag();
      }
      final (base, listing) = await _props(
        href,
        '<D:resourcetype/><D:getetag/>',
        1,
      );
      if (listing.entries.length != 1 ||
          _resolve(base, listing.entries.single.href) != href ||
          listing.entries.single.property(dav, 'getetag')?.innerText.trim() !=
              etag) {
        throw const ResourceConflict();
      }
      beforeDelete();
      final (_, response) = await _request(
        'DELETE',
        href,
        headers: {'If-Match': etag, 'If': '($token)'},
        redirectsAllowed: false,
      );
      if (response.statusCode == 412 || response.statusCode == 423) {
        throw const ResourceConflict();
      }
      if (!const [200, 204].contains(response.statusCode)) {
        throw DavFailure('calendar DELETE', status: response.statusCode);
      }
    } finally {
      try {
        await _request(
          'UNLOCK',
          href,
          headers: {'Lock-Token': token},
          redirectsAllowed: false,
        );
      } on Exception {
        // A failed unlock expires at the negotiated timeout.
      }
    }
  }

  Future<CalendarInfo> _createdCalendar(Uri target) async {
    try {
      final (actual, properties) = await _props(
        target,
        _discoveryProperties,
        0,
      );
      final entry = properties.entries.firstOrNull;
      final saved = entry == null ? null : _calendar(actual, entry);
      if (saved != null && saved.href.path == target.path) return saved;
    } on Exception {
      throw _unverifiedCalendar;
    }
    throw _unverifiedCalendar;
  }

  static const _unverifiedCalendar = DavFailure(
    'MKCALENDAR verification',
    problem: DavProblem.unverified,
  );

  Uri _resourceHref(Uri calendar, Uri base, String href) {
    final uri = _resolve(base, href);
    final parent = calendar.path.endsWith('/')
        ? calendar.path
        : '${calendar.path}/';
    final suffix = uri.path.startsWith(parent)
        ? uri.path.substring(parent.length)
        : '';
    if (suffix.isEmpty || suffix.contains('/')) {
      throw const DavFailure('resource href');
    }
    return uri;
  }

  Future<DavChanges> syncCollection(Uri calendar, String? token) async {
    final (base, result) = await _xml('REPORT', calendar, 'sync-collection', '''
<D:sync-collection $_namespaces>
<D:sync-token>${_escape(token ?? '')}</D:sync-token><D:sync-level>1</D:sync-level>
<D:prop><D:getetag/></D:prop>
</D:sync-collection>
''');
    if (result.token == null ||
        result.entries.any((entry) => entry.status == 507)) {
      throw const DavFailure('sync-collection', syncUnavailable: true);
    }
    final changes = <DavChange>[];
    for (final entry in result.entries) {
      if (_sameCollection(_resolve(base, entry.href), calendar)) continue;
      final status = entry.status;
      final href = _resourceHref(calendar, base, entry.href);
      if (status == 404 || status == 410) {
        changes.add(DavChange(href, deleted: true));
      } else if (status != null && (status < 200 || status >= 300) ||
          entry.propertyStatuses.any(
            (code) => code != 404 && (code < 200 || code >= 300),
          )) {
        throw DavFailure('sync-collection', status: status);
      } else {
        changes.add(
          DavChange(
            href,
            etag: entry.property(dav, 'getetag')?.innerText.trim(),
          ),
        );
      }
    }
    return DavChanges(changes, result.token);
  }

  Future<DavChanges> listEtags(Uri calendar) async {
    final (base, result) = await _props(
      calendar,
      '<D:resourcetype/><D:getetag/>',
      1,
    );
    final items = <DavChange>[];
    var foundCollection = false;
    for (final entry in result.entries) {
      final href = _resolve(base, entry.href);
      if (entry.status case final int status
          when status < 200 || status >= 300) {
        throw DavFailure('ETag listing', status: status);
      }
      if (_sameCollection(href, calendar) || _sameCollection(href, base)) {
        foundCollection = true;
        continue;
      }
      if (entry.property(dav, 'resourcetype')?.element(dav, 'collection') !=
          null) {
        continue;
      }
      final etag = entry.property(dav, 'getetag')?.innerText.trim();
      if (etag == null || etag.isEmpty) throw const DavFailure('ETag listing');
      items.add(
        DavChange(_resourceHref(calendar, base, entry.href), etag: etag),
      );
    }
    if (!foundCollection) throw const DavFailure('ETag listing');
    return DavChanges(items, null);
  }

  Future<Map<Uri, CalendarResource?>> multiget(
    Uri calendar,
    List<Uri> hrefs,
  ) async {
    final paths = hrefs
        .map((href) => '<D:href>${_escape(href.toString())}</D:href>')
        .join();
    final (base, result) = await _xml(
      'REPORT',
      calendar,
      'calendar-multiget',
      '''
<C:calendar-multiget $_namespaces>
<D:prop><D:getetag/><C:calendar-data/></D:prop>$paths
</C:calendar-multiget>
''',
    );
    final expected = hrefs.toSet();
    final entries = <Uri, DavEntry>{};
    for (final entry in result.entries) {
      final href = _resourceHref(calendar, base, entry.href);
      if (!expected.contains(href) || entries.containsKey(href)) {
        throw const DavFailure('calendar-multiget');
      }
      entries[href] = entry;
    }
    if (entries.length != expected.length) {
      throw const DavFailure('calendar-multiget');
    }
    return entries.map((href, entry) {
      final missing =
          entry.status == 404 ||
          entry.status == 410 ||
          entry.propertyStatuses.isNotEmpty &&
              entry.propertyStatuses.every((code) => code == 404);
      if (missing) return MapEntry(href, null);
      final etag = entry.property(dav, 'getetag')?.innerText.trim();
      final data = entry.property(caldav, 'calendar-data')?.innerText;
      if (entry.status != null && entry.status != 200 ||
          etag == null ||
          etag.isEmpty ||
          data == null) {
        throw DavFailure('calendar-multiget', status: entry.status);
      }
      return MapEntry(
        href,
        CalendarResource.bytes(
          calendar: calendar,
          href: href,
          etag: etag,
          bytes: _calendarBytes(data, result.byteEscaped),
        ),
      );
    });
  }

  Future<CalendarResource?> getResource(Uri calendar, Uri href) =>
      _getResource(calendar, href);

  Future<CalendarResource?> getResourceForWrite(Uri calendar, Uri href) =>
      _getResource(calendar, href, verifyEtag: true);

  Future<CalendarResource?> _getResource(
    Uri calendar,
    Uri href, {
    bool verifyEtag = false,
  }) async {
    _resourceHref(calendar, calendar, href.toString());
    final (_, response) = await _request(
      'GET',
      href,
      headers: {'Accept-Encoding': 'identity'},
      redirectsAllowed: false,
    );
    if (response.statusCode == 404 || response.statusCode == 410) return null;
    if (response.statusCode != 200) {
      throw DavFailure('calendar object', status: response.statusCode);
    }
    final etag = response.headers['etag'];
    if (verifyEtag) {
      final (base, properties) = await _props(href, '<D:getetag/>', 0);
      final entries = properties.entries.where(
        (entry) => _resolve(base, entry.href) == href,
      );
      final authoritative = entries.singleOrNull
          ?.property(dav, 'getetag')
          ?.innerText
          .trim();
      if (!ResourcePrecondition.usableEtag(authoritative)) {
        throw const UnusableResourceEtag();
      }
      if (authoritative != etag) {
        // A changed validator can also mean the resource changed after GET.
        final current = (await multiget(calendar, [href]))[href];
        if (current != null) ResourcePrecondition.existing(current);
        return current;
      }
    }
    if (etag == null || etag.isEmpty) throw const UnusableResourceEtag();
    return CalendarResource.bytes(
      calendar: calendar,
      href: href,
      etag: etag,
      bytes: response.bodyBytes,
    );
  }

  Future<T> compensateEventWrite<T>(Future<T> Function() restore) => restore();

  Future<String?> putResource(
    Uri calendar,
    Uri href,
    List<int> bytes,
    ResourcePrecondition condition,
  ) async {
    if (bytes.length > maxCalendarBytes) throw const CalendarInputLimit();
    _resourceHref(calendar, calendar, href.toString());
    final (_, response) = await _request(
      'PUT',
      href,
      headers: {...condition.headers, 'Schedule-Reply': 'F'},
      calendarBody: bytes,
      redirectsAllowed: false,
    );
    condition.checkStatus(response.statusCode);
    if (!const [200, 201, 204].contains(response.statusCode)) {
      throw DavFailure('PUT', status: response.statusCode);
    }
    return response.headers['etag'];
  }

  Future<void> deleteResource(CalendarResource resource) async {
    _resourceHref(
      resource.calendar,
      resource.calendar,
      resource.href.toString(),
    );
    final condition = ResourcePrecondition.existing(resource);
    final (_, response) = await _request(
      'DELETE',
      resource.href,
      headers: {...condition.headers, 'Schedule-Reply': 'F'},
      redirectsAllowed: false,
    );
    condition.checkStatus(response.statusCode);
    if (!const [200, 204].contains(response.statusCode)) {
      throw DavFailure('DELETE', status: response.statusCode);
    }
  }
}

Future<http.Response> _sendBounded(
  http.Client client,
  http.Request request,
  int limit,
) async {
  final response = await client.send(request);
  final bytes = await readCalendarBytes(response.stream, limit);
  return http.Response.bytes(
    bytes,
    response.statusCode,
    headers: response.headers,
  );
}

DavMultiStatus _parseDav(List<int> bytes, bool multiget) {
  String raw;
  var escaped = false;
  try {
    raw = utf8.decode(bytes);
  } on FormatException {
    if (!multiget) rethrow;
    // Preserve invalid iCalendar bytes inside an otherwise usable multistatus.
    raw = String.fromCharCodes(
      bytes.map((byte) => byte < 128 ? byte : 0xe000 + byte),
    );
    escaped = true;
  }
  var depth = 0;
  var nodes = 0;
  for (final event in parseEvents(raw)) {
    if (event is XmlStartElementEvent) {
      if (++nodes > 250000) throw const CalendarInputLimit();
      if (!event.isSelfClosing && ++depth > 32) {
        throw const CalendarInputLimit();
      }
    } else if (event is XmlEndElementEvent) {
      depth--;
    }
  }
  final result = DavMultiStatus.parse(raw, byteEscaped: escaped);
  if (multiget) {
    for (final entry in result.entries) {
      final calendar = entry.property(caldav, 'calendar-data')?.innerText;
      if (calendar == null) continue;
      final bytes = _calendarBytes(calendar, escaped);
      try {
        IcalDocument.parse(decodeIcalendar(bytes));
      } on FormatException {
        // Keep malformed resources available for recovery.
      }
    }
  }
  return result;
}

List<int> _calendarBytes(String text, bool escaped) {
  if (!escaped) return utf8.encode(text);
  return [
    for (final rune in text.runes)
      if (rune >= 0xe080 && rune <= 0xe0ff)
        rune - 0xe000
      else
        ...utf8.encode(String.fromCharCode(rune)),
  ];
}
