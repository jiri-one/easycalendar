import 'dart:convert';
import 'dart:io';

import 'package:easycalendar/core/icalendar.dart';
import 'package:easycalendar/mcp/journal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final calendar = Uri.parse('https://fixture.invalid/c/');
  final href = calendar.resolve('dose.ics');

  test('settles interrupted writes only with matching evidence', () {
    final journal = ChangeJournal(':memory:');
    addTearDown(journal.close);
    final batch = journal.batch('test');
    final created = batch.begin(ChangeKind.event, calendar, href, after: [2]);
    final updated = batch.begin(
      ChangeKind.event,
      calendar,
      href,
      before: [1],
      beforeEtag: '"before"',
      after: [2],
    );
    final deleted = batch.begin(ChangeKind.event, calendar, href, before: [1]);
    final acknowledged = batch.begin(
      ChangeKind.event,
      calendar,
      href,
      after: [2],
    );
    batch.acknowledged(acknowledged, '"known"');
    ChangeStep step(int id) =>
        journal.pending().singleWhere((step) => step.id == id);

    expect(journal.settle(step(created), null, null), isTrue);
    expect(journal.settle(step(updated), [3], '"other"'), isFalse);
    expect(journal.settle(step(updated), [1], '"current"'), isTrue);
    expect(journal.settle(step(deleted), null, null), isTrue);
    expect(journal.settle(step(acknowledged), [3], '"known"'), isTrue);
    expect(batch.steps.map((step) => step.id), [deleted, acknowledged]);
    expect(batch.steps.map((step) => step.state), ['applied', 'applied']);
    expect(batch.steps.last.after, [3]);
  });

  test(
    'an acknowledged write never settles on an identical recreated copy',
    () {
      final journal = ChangeJournal(':memory:');
      addTearDown(journal.close);
      final batch = journal.batch('event_create');
      final bytes = utf8.encode(
        'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:u\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n',
      );
      final id = batch.begin(ChangeKind.event, calendar, href, after: bytes);
      batch.acknowledged(id, '"original"');

      expect(
        journal.settle(
          journal.pending().single,
          bytes,
          '"recreated"',
          scheduledAfter: bytes,
        ),
        isFalse,
      );
      expect(batch.steps.single.state, 'pending');
      expect(
        journal.settle(journal.pending().single, bytes, '"original"'),
        isTrue,
      );
      expect(batch.steps.single.state, 'applied');
    },
  );

  test('content comparison keeps parameter value boundaries', () {
    List<int> event(String labels) => utf8.encode(
      'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:u\r\n'
      'X-INFO;X-LABELS=$labels:x\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n',
    );
    expect(sameDavCalendarContent(event('"a,b"'), event('a,b')), isFalse);
    expect(sameDavCalendarContent(event('"a",b'), event('a,"b"')), isTrue);
    expect(sameDavCalendarContent(event('"a"'), event('a')), isTrue);
  });

  test(
    'recognizes DAV CRLF normalization while keeping property changes visible',
    () {
      final journal = ChangeJournal(':memory:');
      addTearDown(journal.close);
      final batch = journal.batch('calendar_import');
      batch.begin(
        ChangeKind.event,
        calendar,
        href,
        after: utf8.encode('SUMMARY:Dávka\n'),
      );
      final step = journal.pending().single;
      expect(
        journal.settle(step, utf8.encode('SUMMARY:Jiná\r\n'), '"other"'),
        isFalse,
      );
      expect(
        journal.settle(step, utf8.encode('SUMMARY:Dávka\r\n'), '"current"'),
        isTrue,
      );
      expect(batch.steps.single.afterEtag, '"current"');
    },
  );

  test('settles collection and visibility steps and records their results', () {
    final journal = ChangeJournal(':memory:');
    addTearDown(journal.close);
    final batch = journal.batch('test');
    final renamed = batch.begin(
      ChangeKind.calendar,
      calendar,
      calendar,
      before: calendarMetadata('Before', null),
      after: calendarMetadata('After', '#123456'),
    );
    final hidden = batch.begin(
      ChangeKind.visibility,
      calendar,
      calendar,
      before: visibilityValue(true),
      after: visibilityValue(false),
    );

    expect(
      journal.settle(
        journal.pending().first,
        calendarMetadata('After', '#123456'),
        '"collection"',
      ),
      isTrue,
    );
    expect(
      journal.settle(journal.pending().single, visibilityValue(false), null),
      isTrue,
    );
    expect(batch.steps.map((step) => step.id), [renamed, hidden]);
    expect(batch.steps.first.afterEtag, '"collection"');
    expect(batch.steps.last.after, visibilityValue(false));
  });

  test('settles an interrupted undo and records its own undo', () {
    final journal = ChangeJournal(':memory:');
    addTearDown(journal.close);
    final create = journal.batch('event_create');
    create.applied(
      create.begin(ChangeKind.event, calendar, href, after: [1]),
      etag: '"one"',
    );
    final undo = journal.batch('change_undo')..reversing = create.steps.single;
    undo.begin(ChangeKind.event, calendar, href, before: [1]);
    expect(journal.settle(journal.pending().single, null, null), isTrue);
    expect(create.steps.single.reversedBy, undo.id);
    final restore = journal.batch('change_undo')..reversing = undo.steps.single;
    restore.begin(ChangeKind.event, calendar, href, after: [1]);
    expect(journal.settle(journal.pending().single, [1], '"restored"'), isTrue);
    expect(undo.steps.single.reversedBy, restore.id);
    expect(restore.steps.single.afterEtag, '"restored"');
  });

  test('confirmed restoration gives the earlier step its new ETag', () {
    final journal = ChangeJournal(':memory:');
    addTearDown(journal.close);
    final create = journal.batch('event_create');
    create.applied(
      create.begin(ChangeKind.event, calendar, href, after: [1]),
      etag: '"original"',
    );
    final update = journal.batch('event_update');
    update.applied(
      update.begin(
        ChangeKind.event,
        calendar,
        href,
        before: [1],
        beforeEtag: '"original"',
        after: [2],
      ),
      etag: '"updated"',
    );
    final undo = journal.batch('change_undo')..reversing = update.steps.single;
    undo.begin(
      ChangeKind.event,
      calendar,
      href,
      before: [2],
      beforeEtag: '"updated"',
      after: [1],
    );
    expect(create.steps.single.afterEtag, '"original"');
    expect(journal.settle(journal.pending().single, [1], '"restored"'), isTrue);
    expect(create.steps.single.afterEtag, '"restored"');
    expect(update.steps.single.reversedBy, undo.id);
  });

  test('cancelled calls do not evict an undoable change', () async {
    final directory = await Directory.systemTemp.createTemp(
      'easycalendar-journal-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = '${directory.path}/journal.sqlite';
    var journal = ChangeJournal(file);
    final create = journal.batch('event_create');
    create.applied(
      create.begin(ChangeKind.event, calendar, href, after: [1]),
      etag: '"one"',
    );
    journal.close();
    await Future<void>.delayed(const Duration(milliseconds: 3));

    journal = ChangeJournal(file);
    for (var index = 0; index < 500; index++) {
      final failed = journal.batch('event_update');
      failed.begin(ChangeKind.event, calendar, href, before: [1], after: [2]);
      expect(
        journal.settle(journal.pending(changeId: failed.id).single, [
          1,
        ], '"old"'),
        isTrue,
      );
      failed.beginDelivery('fixture@example.invalid', {});
      failed.finishDelivery('draft');
    }
    journal.close();
    journal = ChangeJournal(file);
    addTearDown(journal.close);
    expect(journal.recent(20).single['changeId'], create.id);
  });
}
