import 'dart:async';
import 'dart:isolate';

import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_file.dart';
import '../core/calendar_zones.dart';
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
  const PartialCalendarWrite({this.source, this.destination});

  final Uri? source;
  final Uri? destination;
}

class CalendarImportStopped implements Exception {
  const CalendarImportStopped(this.completed, {this.cause});
  final int completed;
  final Object? cause;
}

class InvitationWrite {
  const InvitationWrite(
    this.reply, {
    this.serverScheduled = false,
    this.serverFailure,
  });

  final String? reply;
  final bool serverScheduled;
  final String? serverFailure;
}

class EventWriteReceipt {
  const EventWriteReceipt(this.calendar, this.href, this.before, this.after);

  final Uri calendar;
  final Uri href;
  final CalendarResource? before;
  final CalendarResource? after;
}

class WriteHistory {
  final _successors = <(Uri, String), String>{};

  void record(Uri href, String? before, String? after) {
    if (before != null && after != null) _successors[(href, before)] = after;
  }

  bool onlyOwnChanges(Uri href, String? from, String? to) {
    final seen = <String>{};
    var etag = from;
    while (etag != null && etag != to && seen.add(etag)) {
      etag = _successors[(href, etag)];
    }
    return etag != null && etag == to;
  }
}

class EventWriter {
  EventWriter(
    this.cache,
    this.client,
    this.zone, {
    this.now = DateTime.now,
    this.addresses = const {},
    this.strictEtags = false,
    this.onWrite,
    WriteHistory? history,
  }) : history = history ?? WriteHistory();

  final CalendarCache cache;
  final CalDavClient client;
  final tz.Location zone;
  final Set<String> addresses;
  final DateTime Function() now;
  final WriteHistory history;
  final bool strictEtags;
  final FutureOr<void> Function(EventWriteReceipt)? onWrite;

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
    final objects = await Isolate.run(() => importCalendarObjects(bytes));
    return importObjects(calendar, objects, chooseCollision: chooseCollision);
  }

  Future<int> importObjects(
    Uri calendar,
    List<IcalComponent> objects, {
    ChooseImportCollision? chooseCollision,
    bool dropParticipants = false,
  }) async {
    await _writable(calendar);
    var completed = 0;
    for (final input in objects) {
      try {
        final object = prepareImportedCalendar(
          input,
          dropParticipants: dropParticipants,
        );
        final uid = eventUid(object)!;
        final existing = await client.findEvent(calendar, uid);
        if (existing == null) {
          await _create(calendar, (_) => encodeIcalendar(object.serialize()));
        } else {
          final baseline = _root(existing);
          final canUpdate = canUpdateFromImport(baseline, object);
          final choice =
              await chooseCollision?.call(
                ImportCollision(
                  uid,
                  invitationMaster(object).property('SUMMARY')?.text,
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
      } on Exception catch (error) {
        if (completed == 0) rethrow;
        throw CalendarImportStopped(completed, cause: error);
      }
      completed++;
    }
    return completed;
  }

  Future<void> _updateImported(
    CalendarResource existing,
    IcalComponent baseline,
    IcalComponent incoming,
  ) => _patchStored(
    existing,
    InvitationPatch(
      baseline,
      mergeImportedCalendar(baseline, incoming, zone),
    ).apply,
    (written) => _refresh(existing.calendar, existing.href, written: written),
  );

  Future<T> _patchStored<T>(
    CalendarResource existing,
    IcalComponent? Function(IcalComponent latest) change,
    Future<T> Function((String?, List<int>)? written) finish,
  ) async {
    for (var attempt = 0; ; attempt++) {
      final fresh = await client.getResourceForWrite(
        existing.calendar,
        existing.href,
      );
      if (fresh == null) throw const EventMissing();
      if (strictEtags && fresh.etag != existing.etag) {
        throw const ResourceConflict();
      }
      final document = fresh.parseWellFormed(_invalidObject);
      final latest = document.calendars.single;
      final changed = change(latest);
      final raw = changed == null
          ? null
          : document.replacing(latest, changed).serialize();
      try {
        return await finish(await _replace(fresh, raw));
      } on ResourceConflict {
        if (strictEtags || attempt == 1) rethrow;
      } on Exception catch (error) {
        if (_uncertain(error)) throw const PartialCalendarWrite();
        rethrow;
      }
    }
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
        // The unanswered PUT can still be stored after this read.
        if (actual == null) throw const PartialCalendarWrite();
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

    final matches = await Future.wait(
      calendars.where((calendar) => calendar.available).map(locate),
    );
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
    final root = existing == null ? null : _root(existing);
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
      return _readInvitationDelivery(target, href, reply, message);
    }

    return _patchStored(
      existing,
      InvitationPatch(root!, proposed, protectsSchedule: true).apply,
      (written) async {
        if (written == null) {
          await _refresh(target, existing.href, written: null);
          return InvitationWrite(reply);
        }
        return _readInvitationDelivery(target, existing.href, reply, message);
      },
    );
  }

  static const _invalidObject = 'Invalid calendar object';

  IcalComponent _root(CalendarResource resource) =>
      resource.parseWellFormed(_invalidObject).calendars.single;

  Future<InvitationWrite> _readInvitationDelivery(
    Uri calendar,
    Uri href,
    String? reply,
    MeetingInvitation message,
  ) async {
    try {
      final stored = await client.getResource(calendar, href);
      if (stored == null) throw const PartialCalendarWrite();
      await cache.applyWrite(calendar, {href: stored});
      final root = _root(stored);
      if (reply == null) return const InvitationWrite(null);
      final anchor = message.zones.recurrence(message.event, zone);
      final storedZones = CalendarZones(root);
      final answered = root
          .components('VEVENT')
          .where((node) => storedZones.recurrence(node, zone) == anchor)
          .singleOrNull;
      final status = answered
          ?.property('ORGANIZER')
          ?.parameter('SCHEDULE-STATUS');
      final codes = status
          ?.split(',')
          .map((code) => code.split(';').first.trim())
          .toList();
      final delivered = codes?.any(
        (code) => code.startsWith('1.') || code.startsWith('2.'),
      );
      final rejected =
          codes != null &&
          codes.isNotEmpty &&
          codes.every(
            (code) => RegExp(r'^[35]\.\d+(?:\.\d+)?$').hasMatch(code),
          );
      return InvitationWrite(
        reply,
        serverScheduled: delivered == true || status != null && !rejected,
        serverFailure: rejected ? codes.join(', ') : null,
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
    if (destination != calendar) await _writable(destination);
    if (patch != null && !patch.scopes.contains(scope)) {
      throw const UnsupportedEventEdit();
    }
    final baseline = EventResource(source.resource, source, zone);
    final uid = randomCalendarUid();
    final stamp = now();
    var fresh = await _fresh(source);
    for (var attempt = 0; attempt < 2; attempt++) {
      ResourcePrecondition.existing(fresh);
      if (strictEtags && fresh.etag != source.resource.etag) {
        throw const ResourceConflict();
      }
      final latest = EventResource(fresh, source, zone, addresses: addresses);
      // This app's own writes since the source was read are not conflicts.
      if (!overwrite &&
          fresh.etag != source.resource.etag &&
          !history.onlyOwnChanges(href, source.resource.etag, fresh.etag) &&
          baseline.conflicts(latest, patch, scope)) {
        throw const ResourceConflict();
      }
      final result = latest.mutate(
        patch,
        scope,
        stamp,
        newUid: uid,
        timingBaseline: overwrite ? baseline : null,
      );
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
        if (strictEtags || attempt > 0) rethrow;
        final previous = fresh;
        fresh = await _fresh(source);
        if (overwrite &&
            EventResource(previous, source, zone).conflicts(
              EventResource(fresh, source, zone, addresses: addresses),
              patch,
              scope,
            )) {
          rethrow;
        }
        continue;
      }
      if (original != null) history.record(href, fresh.etag, sourceWrite?.$1);
      try {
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
      } on Exception {
        throw PartialCalendarWrite(
          source: next == null ? null : href,
          destination: next == null ? null : _href(destination, uid),
        );
      }
      return;
    }
  }

  Future<void> _writable(Uri href) async {
    final calendar = (await cache.calendars())
        .where((item) => item.href == href)
        .firstOrNull;
    if (calendar == null || !calendar.writable) {
      throw const UnsupportedEventEdit();
    }
  }

  Future<CalendarResource> _fresh(EventSource source) async {
    final calendar = source.resource.calendar;
    final href = source.resource.href;
    final fresh = await client.getResourceForWrite(calendar, href);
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

  Future<String?> _insert(Uri calendar, Uri href, List<int> bytes) async {
    final etag = await client.putResource(
      calendar,
      href,
      bytes,
      const ResourcePrecondition.newResource(),
    );
    if (onWrite != null) {
      await _recordPut(calendar, href, null, etag, bytes);
    }
    return etag;
  }

  Future<(String?, List<int>)?> _replace(
    CalendarResource fresh,
    String? raw,
  ) async {
    if (raw == null) {
      await client.deleteResource(fresh);
      await onWrite?.call(
        EventWriteReceipt(fresh.calendar, fresh.href, fresh, null),
      );
      return null;
    }
    final bytes = encodeIcalendar(raw);
    final etag = await client.putResource(
      fresh.calendar,
      fresh.href,
      bytes,
      ResourcePrecondition.existing(fresh),
    );
    if (onWrite != null) {
      await _recordPut(fresh.calendar, fresh.href, fresh, etag, bytes);
    }
    return (etag, bytes);
  }

  Future<void> _recordPut(
    Uri calendar,
    Uri href,
    CalendarResource? before,
    String? etag,
    List<int> bytes,
  ) async {
    final CalendarResource? stored;
    try {
      stored = await client.getResourceForWrite(calendar, href);
    } on Exception {
      throw PartialCalendarWrite(source: href);
    }
    if (stored == null ||
        (ResourcePrecondition.usableEtag(etag)
            ? stored.etag != etag
            : !_sameBytes(stored.bytes, bytes))) {
      throw PartialCalendarWrite(source: href);
    }
    await onWrite!(EventWriteReceipt(calendar, href, before, stored));
  }

  Future<((String?, List<int>)?, (String?, List<int>))> _twoResources(
    CalendarResource fresh,
    String? original,
    Uri calendar,
    Uri href,
    String next,
  ) async {
    final bytes = encodeIcalendar(next);
    final partial = PartialCalendarWrite(source: fresh.href, destination: href);
    final String? etag;
    try {
      etag = await _insert(calendar, href, bytes);
    } on Exception catch (error) {
      if (_uncertain(error)) throw partial;
      rethrow;
    }
    try {
      final changed = await _replace(fresh, original);
      return (changed, (etag, bytes));
    } catch (error) {
      final status = error is DavFailure ? error.status : null;
      // A reconciliation read can race an in-flight source write.
      if (error is! ResourceConflict &&
          (status == null || status < 400 || status >= 500 || status == 408)) {
        throw partial;
      }
      try {
        final created = await client.getResourceForWrite(calendar, href);
        if (created != null) {
          if (etag == null || created.etag != etag) throw partial;
          await client.deleteResource(created);
          await onWrite?.call(EventWriteReceipt(calendar, href, created, null));
        }
      } on Exception {
        throw partial;
      }
      rethrow;
    }
  }
}

bool _sameBytes(List<int> first, List<int> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}
