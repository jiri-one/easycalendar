import '../core/calendar.dart';
import '../core/icalendar.dart';
import '../core/invitation.dart';
import '../data/caldav.dart';
import '../data/event_writer.dart';
import 'errors.dart';
import 'journal.dart';

class JournaledDav extends CalDavClient {
  JournaledDav(super.http, super.account, super.password, this.batch);

  final ChangeBatch batch;
  bool _compensating = false;

  @override
  Future<T> compensateEventWrite<T>(Future<T> Function() restore) async {
    _compensating = true;
    try {
      return await restore();
    } finally {
      _compensating = false;
    }
  }

  int? _compensation(Uri href, CalendarResource? current, List<int>? target) {
    if (!_compensating) return null;
    final previous = batch.steps
        .where(
          (step) =>
              step.kind == ChangeKind.event &&
              step.href == href &&
              step.state == 'applied' &&
              isCurrentResource(current, step) &&
              (target == null
                  ? step.before == null
                  : step.before != null &&
                        sameIcalendarContent(step.before!, target)),
        )
        .lastOrNull;
    return previous?.id ?? (throw const ResourceConflict());
  }

  Future<List<int>?> scheduledAfter(ChangeStep step) async {
    if (!step.hasParticipants || step.before == null || step.after == null) {
      return null;
    }
    final before = IcalDocument.parse(decodeIcalendar(step.before!));
    final after = IcalDocument.parse(decodeIcalendar(step.after!));
    final root = after.calendars.singleOrNull;
    final was = before.calendars.singleOrNull?.components('VEVENT').firstOrNull;
    final event = root?.components('VEVENT').firstOrNull;
    if (was == null || event == null) return null;
    const rescheduleFields = {
      'DTSTART',
      'DTEND',
      'DURATION',
      'DUE',
      'RRULE',
      'RDATE',
      'EXDATE',
      'SEQUENCE',
    };
    if (!rescheduleFields.any(
      (field) =>
          was.property(field)?.rawValue != event.property(field)?.rawValue,
    )) {
      return null;
    }
    String? address(IcalProperty? property) =>
        calendarAddress(property?.rawValue)?.toLowerCase();
    final organizer = address(event.property('ORGANIZER'));
    if (organizer == null || !(await calendarAddresses()).contains(organizer)) {
      return null;
    }
    final reset = event.withChildren([
      for (final node in event.children)
        if (node is IcalProperty &&
            node.name == 'ATTENDEE' &&
            address(node) != organizer)
          IcalProperty.value(
            [
              node.name,
              for (final parameter in node.parameters)
                if (parameter.name != 'PARTSTAT')
                  '${parameter.name}=${parameter.rawValue}',
              'PARTSTAT=NEEDS-ACTION',
            ].join(';'),
            node.rawValue,
          )
        else
          node,
    ]);
    return encodeIcalendar(
      after.replacing(root!, root.replacing(event, reset)).serialize(),
    );
  }

  @override
  Future<String?> putResource(
    Uri calendar,
    Uri href,
    List<int> bytes,
    ResourcePrecondition condition,
  ) async {
    if (bytes.length > maxCalendarBytes) throw const CalendarInputLimit();
    final expected = condition.headers['If-Match'];
    final current = expected == null
        ? null
        : await getResourceForWrite(calendar, href);
    if (expected != null && current?.etag != expected) {
      throw const ResourceConflict();
    }
    final step = batch.begin(
      ChangeKind.event,
      calendar,
      href,
      before: current?.bytes,
      after: bytes,
      beforeEtag: expected,
      compensates: _compensation(href, current, bytes),
    );
    final etag = await batch.write(
      step,
      () => super.putResource(calendar, href, bytes, condition),
    );
    batch.acknowledged(step, etag);
    final CalendarResource? stored;
    try {
      stored = await getResourceForWrite(calendar, href);
    } on Exception {
      throw const DavFailure('calendar write', problem: DavProblem.unverified);
    }
    if (stored == null ||
        (ResourcePrecondition.usableEtag(etag)
            ? stored.etag != etag
            : !sameDavCalendarContent(stored.bytes, bytes))) {
      throw const DavFailure('calendar write', problem: DavProblem.unverified);
    }
    batch.record(step, EventWriteReceipt(calendar, href, current, stored));
    return stored.etag;
  }

  @override
  Future<void> deleteResource(CalendarResource resource) async {
    final step = batch.begin(
      ChangeKind.event,
      resource.calendar,
      resource.href,
      before: resource.bytes,
      beforeEtag: resource.etag,
      compensates: _compensation(resource.href, resource, null),
    );
    await batch.write(step, () => super.deleteResource(resource));
    batch.record(
      step,
      EventWriteReceipt(resource.calendar, resource.href, resource, null),
    );
  }

  Future<CalendarInfo> addCalendar(String name) async {
    int? step;
    final CalendarInfo saved;
    try {
      saved = await super.createCalendar(
        name,
        beforeCreate: (target) {
          step = batch.begin(
            ChangeKind.calendar,
            target,
            target,
            after: calendarMetadata(name, null),
          );
        },
      );
    } catch (error) {
      if (step != null && definitelyRejected(error)) batch.cancel(step!);
      rethrow;
    }
    final (current, etag) = await calendarRevision(saved.href);
    if (current.name != saved.name || current.color != saved.color) {
      throw const ResourceConflict();
    }
    batch.applied(
      step!,
      etag: etag,
      stored: calendarMetadata(saved.name, saved.color),
    );
    return saved;
  }

  Future<CalendarInfo> changeCalendar(
    CalendarInfo shown,
    String name,
    String? color, {
    String? expected,
  }) async {
    final (current, etag) = await calendarRevision(shown.href);
    if (current.name != shown.name ||
        current.color != shown.color ||
        expected != null && expected != etag) {
      throw const ResourceConflict();
    }
    if (!current.writable) {
      throw const DavFailure('calendar properties', status: 403);
    }
    if (name == current.name && color == current.color) return current;
    final step = batch.begin(
      ChangeKind.calendar,
      shown.href,
      shown.href,
      before: calendarMetadata(current.name, current.color),
      after: calendarMetadata(name, color),
      beforeEtag: etag,
    );
    var accepted = false;
    final CalendarInfo saved;
    try {
      saved = await super.updateCalendar(
        shown,
        name,
        color,
        ifMatch: etag,
        onAccepted: () => accepted = true,
      );
    } catch (error) {
      if (!accepted && definitelyRejected(error)) batch.cancel(step);
      rethrow;
    }
    final (verified, afterEtag) = await calendarRevision(shown.href);
    if (verified.name != saved.name || verified.color != saved.color) {
      throw const ResourceConflict();
    }
    batch.applied(
      step,
      etag: afterEtag,
      stored: calendarMetadata(verified.name, verified.color),
    );
    return saved;
  }

  Future<List<int>> _restoreEventBytes(
    List<int> bytes,
    CalendarResource current,
  ) async {
    final stored = {
      for (final event in current.parse().calendars.single.components('VEVENT'))
        event.property('RECURRENCE-ID')?.rawValue: eventSequence(event),
    };
    final document = IcalDocument.parse(decodeIcalendar(bytes));
    final root = document.calendars.single;
    var updated = root;
    Set<String>? addresses;
    for (final event in root.components('VEVENT')) {
      final sequence = stored[event.property('RECURRENCE-ID')?.rawValue] ?? 0;
      final organizer = event.property('ORGANIZER');
      final address = calendarAddress(organizer?.rawValue)?.toLowerCase();
      if (sequence <= eventSequence(event) ||
          address == null ||
          organizer?.parameter('SCHEDULE-AGENT')?.toUpperCase() == 'CLIENT') {
        continue;
      }
      addresses ??= await calendarAddresses();
      if (!addresses.contains(address)) continue;
      // Undoing a reschedule is a new revision for attendees.
      updated = updated.replacing(
        event,
        event.setting('SEQUENCE', '${sequence + 1}'),
      );
    }
    if (identical(updated, root)) return bytes;
    return encodeIcalendar(document.replacing(root, updated).serialize());
  }

  Future<void> restoreResource(
    ChangeStep step,
    CalendarResource? current,
  ) async {
    if (!isCurrentResource(current, step)) throw const ResourceConflict();
    if (step.before case final bytes?) {
      await putResource(
        step.calendar,
        step.href,
        current == null || !step.hasParticipants
            ? bytes
            : await _restoreEventBytes(bytes, current),
        current == null
            ? const ResourcePrecondition.newResource()
            : ResourcePrecondition.existing(current),
      );
    } else {
      await deleteResource(current!);
    }
  }

  Future<void> restoreCalendar(
    ChangeStep original,
    CalendarInfo? current,
  ) async {
    final href = original.href;
    if (original.before == null) {
      int? step;
      try {
        await deleteEmptyCalendar(
          href,
          original.afterEtag!,
          beforeDelete: () {
            step = batch.begin(
              ChangeKind.calendar,
              href,
              href,
              before: original.after,
              beforeEtag: original.afterEtag,
            );
          },
        );
      } catch (error) {
        if (step != null && definitelyRejected(error)) batch.cancel(step!);
        rethrow;
      }
      batch.applied(step!);
      return;
    }
    final (name, color) = decodeCalendarMetadata(original.before!);
    if (current != null) {
      await changeCalendar(current, name, color, expected: original.afterEtag);
      return;
    }
    final step = batch.begin(
      ChangeKind.calendar,
      href,
      href,
      after: original.before,
    );
    await batch.write(
      step,
      () => createCalendarAt(href, name, color, retryAfterUncertain: false),
    );
    final (saved, etag) = await calendarRevision(href);
    if (!sameCalendarMetadata((saved.name, saved.color), (name, color))) {
      throw const ResourceConflict();
    }
    batch.applied(
      step,
      etag: etag,
      stored: calendarMetadata(saved.name, saved.color),
    );
  }

  Future<CalendarInfo?> verifyCalendar(ChangeStep step) async {
    final (CalendarInfo, String?)? current;
    try {
      current = await calendarRevision(step.href);
    } on DavFailure catch (error) {
      if (step.after == null && (error.status == 404 || error.status == 410)) {
        return null;
      }
      rethrow;
    }
    if (step.after == null) throw const ResourceConflict();
    final (info, etag) = current;
    final after = decodeCalendarMetadata(step.after!);
    if (!sameCalendarMetadata((info.name, info.color), after) ||
        step.afterEtag != null && etag != step.afterEtag) {
      throw const ResourceConflict();
    }
    if (step.before == null) {
      if (await calendarHasMembers(step.href)) {
        throw const ToolFailure(
          'calendar_not_empty',
          'The created calendar contains items. It will be kept.',
        );
      }
      if (step.afterEtag == null) {
        throw const ToolFailure(
          'unsupported_precondition',
          'This CalDAV server has no collection ETag. EasyCalendar cannot conditionally remove the created calendar.',
        );
      }
    }
    return info;
  }
}
