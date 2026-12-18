import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/timezone.dart' as tz;

import '../core/calendar.dart';
import '../core/calendar_file.dart';
import '../core/calendar_zones.dart';
import '../core/event_edit.dart';
import '../core/event_mutation.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import '../core/medication_edit.dart';
import '../core/medication_metadata.dart';
import 'cache.dart';
import 'caldav.dart';

typedef _MedicationWrite = ({
  CalendarResource? before,
  Uri calendar,
  Uri href,
  List<int>? bytes,
});

String _encodeMedicationWrites(List<_MedicationWrite> writes) => jsonEncode([
  for (final write in writes)
    [
      write.calendar.toString(),
      write.href.toString(),
      write.before?.etag,
      if (write.before case final before?) base64Encode(before.bytes) else null,
      if (write.bytes case final bytes?) base64Encode(bytes) else null,
    ],
]);

List<_MedicationWrite> _decodeMedicationWrites(String payload) {
  final items = jsonDecode(payload) as List<dynamic>;
  return [
    for (final item in items)
      if (item case [
        String calendar,
        String href,
        String? etag,
        String? before,
        String? after,
      ])
        (
          calendar: Uri.parse(calendar),
          href: Uri.parse(href),
          before: etag == null
              ? null
              : CalendarResource.bytes(
                  calendar: Uri.parse(calendar),
                  href: Uri.parse(href),
                  etag: etag,
                  bytes: base64Decode(before!),
                ),
          bytes: after == null ? null : base64Decode(after),
        )
      else
        throw const FormatException('Invalid medication write'),
  ];
}

List<int> _withMedicationReceipt(String raw, String receipt) {
  final doc = IcalDocument.parse(raw);
  final root = doc.calendars.single;
  return encodeIcalendar(
    doc
        .replacing(
          root,
          root.withChildren([
            for (final child in root.children)
              if (child is IcalComponent &&
                  child.name == 'VEVENT' &&
                  child.property('RECURRENCE-ID') == null)
                child.setting(medicationWriteProperty, receipt)
              else
                child,
          ]),
        )
        .serialize(),
  );
}

bool _matchesMedicationWrite(CalendarResource stored, List<int> bytes) {
  IcalComponent? master(IcalDocument doc) => doc.wellFormed
      ? doc.calendars.single
            .components('VEVENT')
            .where((event) => event.property('RECURRENCE-ID') == null)
            .singleOrNull
      : null;
  final expected = master(IcalDocument.parse(decodeIcalendar(bytes)));
  final actual = master(stored.parse());
  if (actual == null || expected == null) return false;
  for (final name in [
    medicationWriteProperty,
    medicationIdProperty,
    medicationPlanProperty,
    medicationDoseProperty,
    'UID',
    'DTSTART',
    'DTEND',
    'DURATION',
    'RRULE',
    'RDATE',
    'EXDATE',
  ]) {
    final old = expected.property(name);
    final current = actual.property(name);
    if (old?.text != current?.text ||
        old?.parameter('TZID') != current?.parameter('TZID')) {
      return false;
    }
  }
  return true;
}

class EventMissing implements Exception {
  const EventMissing();
}

class PartialCalendarWrite implements Exception {
  const PartialCalendarWrite({
    this.source,
    this.destination,
    this.planId,
    this.present = const [],
    this.unconfirmed = const [],
  });

  final Uri? source;
  final Uri? destination;
  final String? planId;
  final List<Uri> present;
  final List<Uri> unconfirmed;
}

class MedicationWritePending implements Exception {
  const MedicationWritePending();
}

class MedicationRepairRequired extends ResourceConflict {
  const MedicationRepairRequired(this.partial, {required this.canReopen});

  final PartialCalendarWrite partial;
  final bool canReopen;
}

String medicationWriteToken(MedicationChange change) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          change.state.encode(),
          change.cutoff?.microsecondsSinceEpoch,
        ]),
      ),
    )
    .toString();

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

class MedicationDoseUndo {
  const MedicationDoseUndo._(
    this._source,
    this._before,
    this._after,
    this.saved,
  );

  final EventSource _source;
  final EventResource _before;
  final EventResource _after;
  final CalendarResource saved;
}

class RecurringEventUndo {
  const RecurringEventUndo._(this._before, this._savedEtag);

  final CalendarResource _before;
  final String _savedEtag;
}

class EventWriter {
  EventWriter(
    this.cache,
    this.client,
    this.zone, {
    this.now = DateTime.now,
    this.addresses = const {},
    this.strictEtags = false,
    WriteHistory? history,
  }) : history = history ?? WriteHistory();

  final CalendarCache cache;
  final CalDavClient client;
  final tz.Location zone;
  final Set<String> addresses;
  final DateTime Function() now;
  final WriteHistory history;
  final bool strictEtags;

  Future<void> create(EventDraft draft) async {
    await _writable(draft.calendar);
    await _create(
      draft.calendar,
      (uid) => encodeIcalendar(
        newCalendarEvent(draft, uid, now(), zone).serialize(),
      ),
    );
  }

  Future<RecurringEventUndo?> endSeriesAfter(EventSource source) async {
    final before = source.resource;
    await _writable(before.calendar);
    final baseline = EventResource(before, source, zone);
    final fresh = await _fresh(before);
    final String? raw;
    try {
      if (strictEtags && before.etag != fresh.etag) {
        throw const ResourceConflict();
      }
      raw = EventResource(fresh, source, zone, addresses: addresses)
          .endAfterOccurrence(
            now(),
            baseline: _changedElsewhere(before, fresh) ? baseline : null,
          );
    } on ResourceConflict {
      await cache.applyWrite(fresh.calendar, {fresh.href: fresh});
      rethrow;
    }
    if (raw == null) {
      await cache.applyWrite(fresh.calendar, {fresh.href: fresh});
      return null;
    }
    final etag = await _writeSeries(fresh, encodeIcalendar(raw));
    return RecurringEventUndo._(fresh, etag);
  }

  Future<void> undoEndSeries(RecurringEventUndo undo) async {
    final before = undo._before;
    await _writable(before.calendar);
    final fresh = await _fresh(before);
    if (fresh.etag != undo._savedEtag) {
      await cache.applyWrite(fresh.calendar, {fresh.href: fresh});
      // An earlier undo can land although its reply was lost.
      if (sameDavCalendarContent(fresh.bytes, before.bytes)) return;
      throw const ResourceConflict();
    }
    await _writeSeries(fresh, before.bytes);
  }

  Future<String> _writeSeries(CalendarResource fresh, List<int> bytes) async {
    final calendar = fresh.calendar;
    final href = fresh.href;
    final (String?, List<int>) written;
    try {
      written = (await _replaceBytes(fresh, bytes))!;
    } on ResourceConflict {
      final current = await client.getResourceForWrite(calendar, href);
      await cache.applyWrite(calendar, {href: current});
      rethrow;
    } on Exception catch (error) {
      if (_uncertain(error)) throw const PartialCalendarWrite();
      if (error is DavFailure && (error.status == 404 || error.status == 410)) {
        await _fresh(fresh);
      }
      rethrow;
    }
    final saved = await _refresh(calendar, href, written: written);
    if (saved == null) throw const PartialCalendarWrite();
    final String etag;
    if (ResourcePrecondition.usableEtag(written.$1)) {
      etag = written.$1!;
    } else if (ResourcePrecondition.usableEtag(saved.etag) &&
        sameDavCalendarContent(saved.bytes, bytes)) {
      etag = saved.etag;
    } else {
      throw const PartialCalendarWrite();
    }
    history.record(href, fresh.etag, etag);
    return etag;
  }

  Future<MedicationDoseUndo?> setMedicationDoseTaken(
    EventSource source,
    bool taken,
  ) async {
    final stamp = now();
    return _writeDose(
      source,
      EventResource(source.resource, source, zone),
      (latest) => latest.setMedicationDoseTaken(taken, stamp),
    );
  }

  Future<void> undoMedicationDose(MedicationDoseUndo undo) async {
    await _writeDose(
      undo._source,
      undo._after,
      (latest) => latest.restoreMedicationDose(undo._before),
      undo: true,
    );
  }

  Future<MedicationDoseUndo?> _writeDose(
    EventSource source,
    EventResource baseline,
    String Function(EventResource) change, {
    bool undo = false,
  }) async {
    final calendar = source.resource.calendar;
    final href = source.resource.href;
    await _writable(calendar);
    for (var attempt = 0; ; attempt++) {
      final CalendarResource fresh;
      try {
        fresh = await _fresh(source.resource);
      } on EventMissing {
        if (attempt != 0) throw const ResourceConflict();
        rethrow;
      }
      final EventResource latest;
      final String raw;
      try {
        latest = EventResource(fresh, source, zone);
        if (baseline.medicationDoseConflicts(latest, undo: undo)) {
          throw const ResourceConflict();
        }
        raw = change(latest);
      } on ResourceConflict {
        await cache.applyWrite(calendar, {href: fresh});
        rethrow;
      }
      if (raw == fresh.raw) {
        await cache.applyWrite(calendar, {href: fresh});
        return null;
      }
      final (String?, List<int>)? written;
      try {
        written = await _replace(fresh, raw);
      } on ResourceConflict {
        if (attempt == 1) {
          final current = await client.getResourceForWrite(calendar, href);
          await cache.applyWrite(calendar, {href: current});
          rethrow;
        }
        continue;
      } on Exception catch (error) {
        if (_uncertain(error)) throw const PartialCalendarWrite();
        rethrow;
      }
      history.record(href, fresh.etag, written?.$1);
      final saved = await _refresh(calendar, href, written: written);
      if (saved == null) throw const PartialCalendarWrite();
      final after = saved.etag == written?.$1
          ? saved
          : CalendarResource(
              calendar: calendar,
              href: href,
              etag: '',
              raw: raw,
            );
      return MedicationDoseUndo._(
        source,
        latest,
        EventResource(after, source, zone),
        saved,
      );
    }
  }

  Future<void> saveMedication(
    MedicationChange change, {
    void Function(String payload)? journalIntent,
  }) async {
    final state = change.state;
    final intent = medicationWriteToken(change);
    final pending = journalIntent == null
        ? await cache.medicationWrite(state.id)
        : null;
    if (pending?.payload case final payload?) {
      if (pending!.intent != intent) throw const MedicationWritePending();
      return _applyMedicationWrites(
        state.id,
        intent,
        _decodeMedicationWrites(payload),
        retrying: true,
      );
    }
    if (pending?.intent == intent) return;

    final stamp = now();
    final receipt = intent;
    final source = change.history;
    final cached = MedicationHistory.find(await cache.snapshot(), state.id);
    final original = <_MedicationWrite>[];
    if (source != null) {
      if (cached == null || cached.records.length != source.records.length) {
        throw const ResourceConflict();
      }
      final etags = {
        for (final record in cached.records)
          record.resource.href: record.resource.etag,
      };
      final cutoff = change.cutoff!;
      final encoded = state.encode();
      var stateSaved = false;
      for (final record in source.records) {
        final before = record.resource;
        if (etags[before.href] != before.etag) throw const ResourceConflict();
        final fresh = await client.getResourceForWrite(
          before.calendar,
          before.href,
        );
        if (fresh == null || fresh.etag != before.etag) {
          throw const ResourceConflict();
        }
        final raw = change.deleteWhole
            ? null
            : record.endAt(
                fresh,
                cutoff,
                stamp,
                plan: !stateSaved && change.drafts.isEmpty ? encoded : null,
              );
        stateSaved |= raw != null;
        if (raw != fresh.raw) {
          original.add((
            before: fresh,
            calendar: fresh.calendar,
            href: fresh.href,
            bytes: raw == null ? null : _withMedicationReceipt(raw, receipt),
          ));
        }
      }
    } else if (cached != null && cached.state.encode() != state.encode()) {
      throw const ResourceConflict();
    }

    final writes = <_MedicationWrite>[];
    for (final draft in change.drafts) {
      final uid = medicationSeriesUid(draft);
      writes.add((
        before: null,
        calendar: change.calendar,
        href: _href(change.calendar, uid),
        bytes: _withMedicationReceipt(
          newCalendarEvent(draft, uid, stamp, state.plan.zone).serialize(),
          receipt,
        ),
      ));
    }
    writes.addAll(original);
    for (final write in writes) {
      if ((write.bytes?.length ?? 0) > maxCalendarBytes) {
        throw const CalendarInputLimit();
      }
    }
    for (final calendar in writes.map((write) => write.calendar).toSet()) {
      await _writable(calendar);
    }
    final payload = _encodeMedicationWrites(writes);
    if (journalIntent == null) {
      await cache.beginMedicationWrite(
        state.id,
        state.plan.forPerson(state.plan.name),
        intent,
        payload,
      );
    } else {
      journalIntent(payload);
    }
    await _applyMedicationWrites(
      state.id,
      intent,
      writes,
      retrying: false,
      desktopIntent: journalIntent == null,
    );
  }

  Future<void> resumeJournaledMedication(String id, String payload) =>
      _applyMedicationWrites(
        id,
        '',
        _decodeMedicationWrites(payload),
        retrying: true,
        desktopIntent: false,
      );

  Future<void> retryMedication(String id) async {
    final pending = await cache.medicationWrite(id);
    if (pending?.payload case final payload?) {
      await _applyMedicationWrites(
        id,
        pending!.intent,
        _decodeMedicationWrites(payload),
        retrying: true,
      );
    }
  }

  Future<List<_MedicationWrite>> _remainingMedicationWrites(
    List<_MedicationWrite> writes,
  ) async {
    for (final calendar in writes.map((write) => write.calendar).toSet()) {
      await _writable(calendar);
    }
    final remaining = <_MedicationWrite>[];
    for (final write in writes) {
      final stored = await client.getResourceForWrite(
        write.calendar,
        write.href,
      );
      final before = write.before;
      final bytes = write.bytes;
      if (bytes == null && stored == null ||
          bytes != null && stored != null && _matchesPlanWrite(stored, bytes)) {
        continue;
      }
      if (stored?.etag != before?.etag &&
          (before == null || stored == null || stored.raw != before.raw)) {
        throw const ResourceConflict();
      }
      remaining.add((
        before: stored,
        calendar: write.calendar,
        href: write.href,
        bytes: bytes,
      ));
    }
    return remaining;
  }

  Future<void> _applyMedicationWrites(
    String id,
    String intent,
    List<_MedicationWrite> writes, {
    required bool retrying,
    bool desktopIntent = true,
  }) async {
    final completed = <(_MedicationWrite, String?)>[];
    _MedicationWrite? inFlight;
    try {
      final remaining = retrying
          ? await _remainingMedicationWrites(writes)
          : writes;
      for (final write in remaining) {
        inFlight = write;
        final before = write.before;
        final bytes = write.bytes;
        final String? etag;
        try {
          etag = before == null
              ? await _insert(write.calendar, write.href, bytes!)
              : (await _replaceBytes(before, bytes))?.$1;
        } on ResourceConflict {
          if (before != null || bytes == null) rethrow;
          final stored = await client.getResourceForWrite(
            write.calendar,
            write.href,
          );
          if (stored == null || !_matchesPlanWrite(stored, bytes)) {
            rethrow;
          }
          inFlight = null;
          continue;
        }
        completed.add((write, etag));
        inFlight = null;
      }
    } on Exception catch (error) {
      if (_uncertain(error) ||
          error is DavFailure &&
              (error.status == null || error.status == 408)) {
        throw await _medicationPartial(id, writes, inFlight: inFlight?.href);
      }
      var rollbackFailed = false;
      for (final (write, etag) in completed.reversed) {
        try {
          await client.compensateEventWrite(
            () => _restoreMedication(write, etag),
          );
        } on Exception {
          rollbackFailed = true;
        }
      }
      if (!rollbackFailed &&
          retrying &&
          (error is ResourceConflict ||
              error is UnsupportedEventEdit ||
              error is UnusableResourceEtag ||
              error is DavFailure &&
                  (error.status ?? 0) >= 400 &&
                  (error.status ?? 0) < 500)) {
        final partial = await _medicationPartial(id, writes);
        final snapshot = await cache.snapshot();
        final canReopen = snapshot.resources.any(
          (resource) => medicationIdIn(resource) == id,
        );
        if (desktopIntent) {
          if (canReopen) {
            await cache.markMedicationRepair(id, intent);
          } else {
            await cache.discardMedicationWrite(id, intent, clearRepair: true);
          }
        }
        throw MedicationRepairRequired(partial, canReopen: canReopen);
      }
      if (rollbackFailed || retrying) {
        throw await _medicationPartial(id, writes);
      }
      if (desktopIntent) await cache.discardMedicationWrite(id, intent);
      rethrow;
    }

    try {
      final acknowledgments = {
        for (final (write, etag) in completed) write.href: etag,
      };
      for (final write in writes) {
        final bytes = write.bytes;
        if (bytes == null) {
          await cache.applyWrite(write.calendar, {write.href: null});
        } else {
          await _refresh(
            write.calendar,
            write.href,
            written: (acknowledgments[write.href], bytes),
          );
        }
      }
      if (desktopIntent) await cache.completeMedicationWrite(id, intent);
    } on Exception {
      throw await _medicationPartial(id, writes);
    }
  }

  bool _matchesPlanWrite(CalendarResource stored, List<int> bytes) =>
      strictEtags
      ? sameDavCalendarContent(stored.bytes, bytes)
      : _matchesMedicationWrite(stored, bytes);

  Future<PartialCalendarWrite> _medicationPartial(
    String id,
    List<_MedicationWrite> writes, {
    Uri? inFlight,
  }) async {
    final present = <Uri>[];
    final unconfirmed = <Uri>[];
    for (final write in writes) {
      try {
        final stored = await client.getResource(write.calendar, write.href);
        final bytes = write.bytes;
        if (stored != null) present.add(write.href);
        if (write.href == inFlight &&
            (bytes == null
                ? stored != null
                : stored == null || !_matchesPlanWrite(stored, bytes))) {
          unconfirmed.add(write.href);
        }
        await cache.applyWrite(write.calendar, {write.href: stored});
      } on Exception {
        if (!unconfirmed.contains(write.href)) unconfirmed.add(write.href);
      }
    }
    return PartialCalendarWrite(
      planId: id,
      present: present,
      unconfirmed: unconfirmed,
    );
  }

  Future<void> _restoreMedication(_MedicationWrite write, String? etag) async {
    final before = write.before;
    if (write.bytes == null) {
      await _insert(write.calendar, write.href, before!.bytes);
    } else {
      final stored = await client.getResourceForWrite(
        write.calendar,
        write.href,
      );
      if (stored == null ||
          (ResourcePrecondition.usableEtag(etag)
              ? stored.etag != etag
              : stored.raw != decodeIcalendar(write.bytes!))) {
        throw const ResourceConflict();
      }
      await _replaceBytes(stored, before?.bytes);
    }
    await _refresh(write.calendar, write.href, written: null);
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
    var fresh = await _fresh(source.resource);
    for (var attempt = 0; attempt < 2; attempt++) {
      ResourcePrecondition.existing(fresh);
      if (strictEtags && fresh.etag != source.resource.etag) {
        throw const ResourceConflict();
      }
      final latest = EventResource(fresh, source, zone, addresses: addresses);
      if (!overwrite &&
          _changedElsewhere(source.resource, fresh) &&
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
        fresh = await _fresh(source.resource);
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

  bool _changedElsewhere(CalendarResource before, CalendarResource fresh) =>
      fresh.etag != before.etag &&
      !history.onlyOwnChanges(fresh.href, before.etag, fresh.etag);

  Future<CalendarResource> _fresh(CalendarResource resource) async {
    final calendar = resource.calendar;
    final href = resource.href;
    final fresh = await client.getResourceForWrite(calendar, href);
    if (fresh == null) {
      await cache.applyWrite(calendar, {href: null});
      throw const EventMissing();
    }
    return fresh;
  }

  Uri _href(Uri calendar, String uid) =>
      calendarMemberUri(calendar, '$uid.ics');

  Future<CalendarResource?> _refresh(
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
      return saved;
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

  Future<(String?, List<int>)?> _replace(CalendarResource fresh, String? raw) =>
      _replaceBytes(fresh, raw == null ? null : encodeIcalendar(raw));

  Future<(String?, List<int>)?> _replaceBytes(
    CalendarResource fresh,
    List<int>? bytes,
  ) async {
    if (bytes == null) {
      await client.deleteResource(fresh);
      return null;
    }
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
    final bytes = encodeIcalendar(next);
    final originalBytes = original == null ? null : encodeIcalendar(original);
    if ((originalBytes?.length ?? 0) > maxCalendarBytes) {
      throw const CalendarInputLimit();
    }
    final partial = PartialCalendarWrite(source: fresh.href, destination: href);
    final String? etag;
    try {
      etag = await _insert(calendar, href, bytes);
    } on Exception catch (error) {
      if (_uncertain(error)) throw partial;
      rethrow;
    }
    try {
      final changed = await _replaceBytes(fresh, originalBytes);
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
          await client.compensateEventWrite(
            () => client.deleteResource(created),
          );
        }
      } on Exception {
        throw partial;
      }
      rethrow;
    }
  }
}
