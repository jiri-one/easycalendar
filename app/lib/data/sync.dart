import 'dart:math';

import '../core/calendar.dart';
import 'cache.dart';
import 'caldav.dart';

class CalendarSync {
  CalendarSync(this.cache, this.client);

  final CalendarCache cache;
  final CalDavClient client;

  Future<void> run() async {
    final discovered = await client.discover();
    if (discovered.isEmpty) throw const DavFailure('calendar discovery');
    await cache.saveCalendars(discovered);
    final active = discovered.map((calendar) => calendar.href).toSet();
    DavFailure? firstFailure;
    for (final calendar in await cache.calendars()) {
      if (!active.contains(calendar.href)) continue;
      try {
        await syncCalendar(calendar);
      } on DavFailure catch (error) {
        firstFailure ??= error;
      }
    }
    if (firstFailure != null) throw firstFailure;
  }

  Future<void> syncCalendar(CalendarInfo calendar) async {
    DavChanges changes;
    var full = calendar.syncToken == null;
    try {
      changes = await client.syncCollection(calendar.href, calendar.syncToken);
    } on DavFailure catch (error) {
      if (!error.syncUnavailable) rethrow;
      full = true;
      changes = await client.listEtags(calendar.href);
    }
    final known = await cache.etags(calendar.href);
    final previous = calendar.syncToken;
    if (!full && _needsDavicalCheck(previous, changes, known.keys)) {
      // DAViCal Go can return an initial snapshot for an expired token without marking it.
      final listing = await client.listEtags(calendar.href);
      changes = DavChanges(listing.items, changes.token);
      full = true;
    }
    final reported = <Uri, DavChange>{
      for (final item in changes.items) item.href: item,
    };
    final updates = <Uri, CalendarResource?>{
      for (final item in reported.values)
        if (item.deleted) item.href: null,
      if (full)
        for (final href in known.keys)
          if (!reported.containsKey(href)) href: null,
    };
    final fetch = [
      for (final item in reported.values)
        if (!item.deleted &&
            (item.etag == null || item.etag != known[item.href]))
          item.href,
    ];
    const batchSize = 12;
    for (var offset = 0; offset < fetch.length; offset += batchSize) {
      updates.addAll(
        await client.multiget(
          calendar.href,
          fetch.sublist(offset, min(offset + batchSize, fetch.length)),
        ),
      );
    }
    await cache.apply(calendar.href, changes.token, updates);
  }

  bool _needsDavicalCheck(
    String? previous,
    DavChanges changes,
    Iterable<Uri> known,
  ) {
    final token = changes.token;
    final numeric = RegExp(r'^data:,\d+$');
    if (previous == null ||
        token == null ||
        previous == token ||
        !numeric.hasMatch(previous) ||
        !numeric.hasMatch(token) ||
        changes.items.any((item) => item.deleted)) {
      return false;
    }
    final touched = changes.items.map((item) => item.href).toSet();
    return known.any((href) => !touched.contains(href));
  }
}
