import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_file.dart';
import '../core/event_edit.dart';
import '../core/event_mutation.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import 'cache.dart';
import 'caldav.dart';

class EventMissing implements Exception {
  const EventMissing();
}

class PartialCalendarWrite implements Exception {
  const PartialCalendarWrite();
}

class CalendarImportStopped implements Exception {
  const CalendarImportStopped(this.completed);
  final int completed;
}

class InvitationWrite {
  const InvitationWrite(this.reply, {this.serverScheduled = false});

  final String? reply;
  final bool serverScheduled;
}

class EventWriter {
  EventWriter(this.cache, this.client, this.zone, {this.now = DateTime.now});

  final CalendarCache cache;
  final CalDavClient client;
  final tz.Location zone;
  final DateTime Function() now;

  Future<void> create(EventDraft draft) async {
    await _writable(draft.calendar);
    await _create(
      draft.calendar,
      (uid) => encodeIcalendar(
        newCalendarEvent(draft, uid, now(), zone).serialize(),
      ),
    );
  }

  Future<int> importFile(
    Uri calendar,
    List<int> bytes, {
    ChooseImportCollision? chooseCollision,
  }) async {
    await _writable(calendar);
    final objects = importCalendarObjects(bytes);
    var completed = 0;
    for (final object in objects) {
      try {
        final master = invitationMaster(object);
        final uid = eventUid(object)!;
        final existing = await client.findEvent(calendar, uid);
        if (existing == null) {
          await _create(calendar, (_) => encodeIcalendar(object.serialize()));
        } else {
          final baseline = _invitationRoot(existing);
          final canUpdate = canUpdateFromImport(baseline, object);
          final choice =
              await chooseCollision?.call(
                ImportCollision(
                  uid,
                  master.property('SUMMARY')?.text,
                  canUpdate: canUpdate,
                ),
              ) ??
              ImportChoice.skip;
          switch (choice) {
            case ImportChoice.skip:
              continue;
            case ImportChoice.update:
              if (!canUpdate) throw const ResourceConflict();
              await _updateImported(existing, baseline, object);
            case ImportChoice.keepBoth:
              await _create(
                calendar,
                (newUid) => encodeIcalendar(
                  object.withChildren([
                    for (final node in object.children)
                      if (node is IcalComponent && node.name == 'VEVENT')
                        node.setting('UID', newUid)
                      else
                        node,
                  ]).serialize(),
                ),
              );
          }
        }
      } on Exception {
        if (completed == 0) rethrow;
        throw CalendarImportStopped(completed);
      }
      completed++;
    }
    return completed;
  }

  Future<void> _updateImported(
    CalendarResource existing,
    IcalComponent baseline,
    IcalComponent incoming,
  ) async {
    final proposed = mergeImportedCalendar(baseline, incoming, zone);
    for (var attempt = 0; attempt < 2; attempt++) {
      final fresh = await client.getResource(existing.calendar, existing.href);
      if (fresh == null) throw const EventMissing();
      final document = fresh.parse();
      if (!document.wellFormed) {
        throw const FormatException('Invalid calendar object');
      }
      final root = document.calendars.single;
      if (eventUid(root) != eventUid(incoming) ||
          fresh.etag != existing.etag &&
              invitationPatchConflict(baseline, proposed, root)) {
        throw const ResourceConflict();
      }
      final changed = document
          .replacing(root, mergeImportedCalendar(root, incoming, zone))
          .serialize();
      try {
        final written = await _replace(fresh, changed);
        await _refresh(fresh.calendar, fresh.href, written: written);
        return;
      } on ResourceConflict {
        if (attempt == 1) rethrow;
      } on Exception catch (error) {
        if (_uncertain(error)) throw const PartialCalendarWrite();
        rethrow;
      }
    }
    throw const ResourceConflict();
  }

  Future<Uri> _create(Uri calendar, List<int> Function(String) build) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final uid = randomCalendarUid();
      final href = _href(calendar, uid);
      if (await client.getResource(calendar, href) != null) continue;
      final bytes = build(uid);
      final String? etag;
      try {
        etag = await _insert(calendar, href, bytes);
      } on ResourceConflict {
        if (attempt == 0) continue;
        rethrow;
      } on Exception catch (error) {
        if (!_uncertain(error)) rethrow;
        final CalendarResource? actual;
        try {
          actual = await client.getResource(calendar, href);
        } on Exception {
          throw const PartialCalendarWrite();
        }
        if (actual == null) rethrow;
        await cache.applyWrite(calendar, {href: actual});
        return href;
      }
      await _refresh(calendar, href, written: (etag, bytes));
      return href;
    }
    throw const ResourceConflict();
  }

  Future<CalendarResource?> findInvitation(MeetingInvitation message) async {
    final calendars = await cache.calendars();
    Future<CalendarResource?> locate(CalendarInfo calendar) async {
      try {
        return await client.findEvent(calendar.href, message.uid);
      } on DavFailure catch (error) {
        if (error.status == 404 || error.status == 410) return null;
        rethrow;
      }
    }

    final matches = await Future.wait(calendars.map(locate));
    final existing = matches.nonNulls.toList();
    if (existing.length > 1) throw const ResourceConflict();
    return existing.firstOrNull;
  }

  Future<InvitationWrite> respond(
    MeetingInvitation message,
    InvitationAction action,
    IcalProperty? identity,
    Uri? calendar,
    CalendarResource? expected,
    List<EventAlarm> defaults,
  ) async {
    if (message.cancellation !=
        (action == InvitationAction.keepCancelled ||
            action == InvitationAction.remove)) {
      throw const ResourceConflict();
    }
    final existing = expected ?? message.source?.resource;
    final target = existing?.calendar ?? calendar;
    if (target == null && action != InvitationAction.decline) {
      throw const ResourceConflict();
    }
    final reply = action.partstat == null
        ? null
        : message.reply(identity!, action, now(), zone);
    if (existing == null && action == InvitationAction.decline) {
      if (await findInvitation(message) != null) throw const ResourceConflict();
      return InvitationWrite(reply);
    }
    await _writable(target!);
    final root = existing == null ? null : _invitationRoot(existing);
    final proposed = changeInvitation(
      message,
      root,
      action,
      identity,
      zone,
      defaults,
    );
    if (existing == null) {
      if (await findInvitation(message) != null) throw const ResourceConflict();
      final href = await _create(
        target,
        (_) => encodeIcalendar(proposed!.serialize()),
      );
      return _readInvitationDelivery(target, href, reply);
    }

    for (var attempt = 0; attempt < 2; attempt++) {
      final fresh = await client.getResource(target, existing.href);
      if (fresh == null) throw const EventMissing();
      final document = fresh.parse();
      if (!document.wellFormed) {
        throw const FormatException('Invalid calendar object');
      }
      final latest = document.calendars.single;
      if (existing.etag != fresh.etag &&
          invitationPatchConflict(
            root!,
            proposed,
            latest,
            protectsSchedule: true,
          )) {
        throw const ResourceConflict();
      }
      final changed = changeInvitation(
        message,
        latest,
        action,
        identity,
        zone,
        defaults,
      );
      final raw = changed == null
          ? null
          : document.replacing(latest, changed).serialize();
      try {
        final result = await _replace(fresh, raw);
        if (result == null) {
          await _refresh(target, existing.href, written: null);
          return InvitationWrite(reply);
        }
        return await _readInvitationDelivery(target, existing.href, reply);
      } on ResourceConflict {
        if (attempt == 1) rethrow;
      } on Exception catch (error) {
        if (_uncertain(error)) throw const PartialCalendarWrite();
        rethrow;
      }
    }
    throw const ResourceConflict();
  }

  IcalComponent _invitationRoot(CalendarResource resource) {
    final document = resource.parse();
    if (!document.wellFormed) {
      throw const FormatException('Invalid calendar object');
    }
    return document.calendars.single;
  }

  Future<InvitationWrite> _readInvitationDelivery(
    Uri calendar,
    Uri href,
    String? reply,
  ) async {
    try {
      final stored = await client.getResource(calendar, href);
      if (stored == null) throw const PartialCalendarWrite();
      await cache.applyWrite(calendar, {href: stored});
      final root = _invitationRoot(stored);
      final serverStatus = root
          .components('VEVENT')
          .firstOrNull
          ?.property('ORGANIZER')
          ?.parameter('SCHEDULE-STATUS');
      // DAViCal Go still tries implicit delivery and records its outcome here.
      return InvitationWrite(
        reply,
        serverScheduled:
            reply != null &&
            serverStatus != null &&
            serverStatus.split(';').first != '3.7',
      );
    } on Exception {
      throw const PartialCalendarWrite();
    }
  }

  Future<void> edit(
    EventSource source,
    EventPatch? patch,
    EditScope scope, {
    bool overwrite = false,
  }) async {
    final calendar = source.resource.calendar;
    final href = source.resource.href;
    final destination = patch?.after.calendar ?? calendar;
    if (patch != null && !patch.hasChanges) return;
    await _writable(calendar);
    if (destination != calendar) {
      await _writable(destination);
      if (scope == EditScope.only) throw const UnsupportedEventEdit();
    }
    final baseline = EventResource(source.resource, source, zone);
    final uid = randomCalendarUid();
    final stamp = now();
    var fresh = await _fresh(source);
    for (var attempt = 0; attempt < 2; attempt++) {
      ResourcePrecondition.existing(fresh);
      final latest = EventResource(fresh, source, zone);
      if ((!overwrite || attempt > 0) &&
          fresh.etag != source.resource.etag &&
          baseline.conflicts(latest, patch, scope)) {
        throw const ResourceConflict();
      }
      final result = latest.mutate(patch, scope, stamp, newUid: uid);
      var original = result.original;
      var next = result.next;
      if (patch != null && next == null && destination != calendar) {
        next = original;
        original = null;
      }
      (String?, List<int>)? sourceWrite;
      (String?, List<int>)? destinationWrite;
      try {
        if (next != null) {
          (sourceWrite, destinationWrite) = await _twoResources(
            fresh,
            original,
            destination,
            _href(destination, uid),
            next,
          );
        } else {
          sourceWrite = await _replace(fresh, original);
        }
      } on DavFailure catch (failure) {
        if (failure.status == 404 &&
            await client.getResource(calendar, href) == null) {
          await cache.applyWrite(calendar, {href: null});
          throw const EventMissing();
        }
        rethrow;
      } on ResourceConflict {
        if (attempt > 0) rethrow;
        final previous = fresh;
        fresh = await _fresh(source);
        if (overwrite &&
            EventResource(
              previous,
              source,
              zone,
            ).conflicts(EventResource(fresh, source, zone), patch, scope)) {
          rethrow;
        }
        continue;
      }
      if (original == null) {
        await cache.applyWrite(calendar, {href: null});
      } else {
        await _refresh(calendar, href, written: sourceWrite);
      }
      if (next != null) {
        await _refresh(
          destination,
          _href(destination, uid),
          written: destinationWrite,
        );
      }
      return;
    }
  }

  Future<void> _writable(Uri href) async {
    final calendar = (await cache.calendars())
        .where((item) => item.href == href)
        .firstOrNull;
    if (calendar == null || calendar.readOnly) {
      throw const UnsupportedEventEdit();
    }
  }

  Future<CalendarResource> _fresh(EventSource source) async {
    final calendar = source.resource.calendar;
    final href = source.resource.href;
    final fresh = await client.getResource(calendar, href);
    if (fresh == null) {
      await cache.applyWrite(calendar, {href: null});
      throw const EventMissing();
    }
    return fresh;
  }

  Uri _href(Uri calendar, String uid) {
    final parts = calendar.pathSegments.toList();
    if (parts.lastOrNull == '') parts.removeLast();
    return calendar.replace(pathSegments: [...parts, '$uid.ics'], query: null);
  }

  Future<void> _refresh(
    Uri calendar,
    Uri href, {
    required (String?, List<int>)? written,
  }) async {
    try {
      CalendarResource? saved;
      try {
        saved = await client.getResource(calendar, href);
      } on Exception catch (error) {
        if (!_uncertain(error) || written == null || written.$1 == null) {
          rethrow;
        }
        saved = CalendarResource.bytes(
          calendar: calendar,
          href: href,
          etag: written.$1!,
          bytes: written.$2,
        );
        ResourcePrecondition.existing(saved);
      }
      await cache.applyWrite(calendar, {href: saved});
    } catch (_) {
      throw const PartialCalendarWrite();
    }
  }

  bool _uncertain(Object error) =>
      error is TimeoutException ||
      error is http.ClientException ||
      error is DavFailure && (error.status ?? 0) >= 500;

  Future<String?> _insert(Uri calendar, Uri href, List<int> bytes) =>
      client.putResource(
        calendar,
        href,
        bytes,
        const ResourcePrecondition.newResource(),
      );

  Future<(String?, List<int>)?> _replace(
    CalendarResource fresh,
    String? raw,
  ) async {
    if (raw == null) {
      await client.deleteResource(fresh);
      return null;
    }
    final bytes = encodeIcalendar(raw);
    final etag = await client.putResource(
      fresh.calendar,
      fresh.href,
      bytes,
      ResourcePrecondition.existing(fresh),
    );
    return (etag, bytes);
  }

  Future<((String?, List<int>)?, (String?, List<int>))> _twoResources(
    CalendarResource fresh,
    String? original,
    Uri calendar,
    Uri href,
    String next,
  ) async {
    // Prepare the destination first so a partial failure leaves a recoverable copy.
    final bytes = encodeIcalendar(next);
    final String? etag;
    try {
      etag = await _insert(calendar, href, bytes);
    } on Exception catch (error) {
      if (_uncertain(error)) throw const PartialCalendarWrite();
      rethrow;
    }
    try {
      final changed = await _replace(fresh, original);
      return (changed, (etag, bytes));
    } on Exception catch (error) {
      if (_uncertain(error)) {
        final CalendarResource? actual;
        try {
          actual = await client.getResource(fresh.calendar, fresh.href);
        } on Exception {
          throw const PartialCalendarWrite();
        }
        if (original == null && actual == null ||
            actual != null && actual.raw == original) {
          return (null, (etag, bytes));
        }
        if (actual?.etag != fresh.etag) throw const PartialCalendarWrite();
      }
      try {
        final created = await client.getResource(calendar, href);
        if (created != null) {
          if (etag == null || created.etag != etag) {
            throw const ResourceConflict();
          }
          await client.deleteResource(created);
        }
      } on Exception {
        throw const PartialCalendarWrite();
      }
      rethrow;
    }
  }
}
