import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../core/calendar.dart';
import '../core/event_edit.dart';
import '../core/icalendar.dart';
import '../data/event_writer.dart';
import 'errors.dart';

enum ChangeKind { event, calendar, visibility }

typedef PlannerCall = ({
  String key,
  String changeId,
  String stamp,
  String planId,
  String payload,
  Map<String, Object?> result,
});

class ChangeStep {
  ChangeStep(Row row)
    : id = row['id'] as int,
      changeId = row['change_id'] as String,
      kind = ChangeKind.values.byName(row['kind'] as String),
      calendar = Uri.parse(row['calendar'] as String),
      href = Uri.parse(row['href'] as String),
      before = row['before_value'] as Uint8List?,
      after = row['after_value'] as Uint8List?,
      beforeEtag = row['before_etag'] as String?,
      afterEtag = row['after_etag'] as String?,
      state = row['state'] as String,
      reverses = row['reverses'] as int?,
      reversedBy = row['reversed_by'] as String?;

  final int id;
  final String changeId;
  final ChangeKind kind;
  final Uri calendar;
  final Uri href;
  final Uint8List? before;
  final Uint8List? after;
  final String? beforeEtag;
  final String? afterEtag;
  final String state;
  final int? reverses;
  final String? reversedBy;
  late final bool hasParticipants =
      kind == ChangeKind.event &&
      (_calendarHasParticipants(before) || _calendarHasParticipants(after));

  Map<String, Object?> summary() => {
    'kind': kind.name,
    'calendar': calendar.toString(),
    'href': href.toString(),
    'action': before == null ? 'create' : (after == null ? 'delete' : 'update'),
    'state': state == 'pending' ? 'uncertain' : state,
    'etag': afterEtag,
    if (hasParticipants) 'hasParticipants': true,
    if (reversedBy != null) 'reversedBy': reversedBy,
  };
}

class ReplyDeliveryRecord {
  ReplyDeliveryRecord(Row row)
    : recipient = row['recipient'] as String,
      state = row['state'] as String,
      source = (jsonDecode(row['source'] as String) as Map)
          .cast<String, Object?>(),
      acknowledged = row['acknowledged'] == 1;

  final String recipient;
  final String state;
  final Map<String, Object?> source;
  final bool acknowledged;

  Map<String, Object?> summary() => {
    'recipient': recipient,
    'state': state == 'pending' ? 'uncertain' : state,
  };

  Map<String, Object?> undoNotice() => {
    ...summary(),
    'message': state == 'server' || state == 'smtp'
        ? 'The organizer already has the reply. You can send a new one.'
        : 'Reply delivery was uncertain. Check before sending another one.',
    'replyAgain': {
      'tool': 'invitation_respond',
      'source': source,
      if (source.containsKey('href')) 'requiresFreshEtag': true,
    },
  };
}

class ChangeJournal {
  ChangeJournal(String path) : _db = sqlite3.open(path) {
    _db.execute('PRAGMA busy_timeout = 5000');
    _db.execute('PRAGMA synchronous = FULL');
    _db.execute('''
CREATE TABLE IF NOT EXISTS step (
  id INTEGER PRIMARY KEY,
  change_id TEXT NOT NULL,
  operation TEXT NOT NULL,
  stamp TEXT NOT NULL,
  kind TEXT NOT NULL,
  calendar TEXT NOT NULL,
  href TEXT NOT NULL,
  before_value BLOB,
  after_value BLOB,
  before_etag TEXT,
  after_etag TEXT,
  state TEXT NOT NULL DEFAULT 'pending',
  reverses INTEGER REFERENCES step(id),
  reversed_by TEXT,
  compensates INTEGER REFERENCES step(id)
)
''');
    final columns = _db.select('PRAGMA table_info(step)');
    if (!columns.any((column) => column['name'] == 'compensates')) {
      _db.execute(
        'ALTER TABLE step ADD compensates INTEGER REFERENCES step(id)',
      );
    }
    _db.execute(
      'CREATE INDEX IF NOT EXISTS steps_by_change ON step(change_id)',
    );
    _db.execute('''
CREATE TABLE IF NOT EXISTS reply_delivery (
  change_id TEXT PRIMARY KEY,
  operation TEXT NOT NULL,
  stamp TEXT NOT NULL,
  recipient TEXT NOT NULL,
  source TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'pending',
  acknowledged INTEGER NOT NULL DEFAULT 0
)
''');
    _db.execute('''
CREATE TABLE IF NOT EXISTS planner_call (
  request_key TEXT NOT NULL,
  change_id TEXT NOT NULL UNIQUE,
  operation TEXT NOT NULL,
  stamp TEXT NOT NULL,
  plan_id TEXT NOT NULL PRIMARY KEY,
  payload TEXT NOT NULL,
  result TEXT NOT NULL
)
''');
  }

  final Database _db;

  ChangeBatch batch(String operation) => ChangeBatch(this, operation);

  PlannerCall? plannerCall({String? planId, String? changeId}) {
    final row = _db.select(
      'SELECT * FROM planner_call WHERE plan_id = ? OR change_id = ?',
      [planId, changeId],
    ).singleOrNull;
    return row == null ? null : _plannerCall(row);
  }

  PlannerCall? plannerCallForRequest(String key) {
    final row = _db.select(
      'SELECT * FROM planner_call WHERE request_key = ? ORDER BY stamp DESC LIMIT 1',
      [key],
    ).firstOrNull;
    return row == null ? null : _plannerCall(row);
  }

  PlannerCall _plannerCall(Row row) => (
    key: row['request_key'] as String,
    changeId: row['change_id'] as String,
    stamp: row['stamp'] as String,
    planId: row['plan_id'] as String,
    payload: row['payload'] as String,
    result: (jsonDecode(row['result'] as String) as Map)
        .cast<String, Object?>(),
  );

  void discardPlannerCall(String changeId) =>
      _db.execute('DELETE FROM planner_call WHERE change_id = ?', [changeId]);

  List<ChangeStep> pending({String? changeId}) => _db
      .select(
        "SELECT * FROM step WHERE state = 'pending' AND (? IS NULL OR change_id = ?) ORDER BY id",
        [changeId, changeId],
      )
      .map(ChangeStep.new)
      .toList();

  bool settle(
    ChangeStep step,
    List<int>? current,
    String? etag, {
    List<int>? scheduledAfter,
  }) {
    bool matches(List<int>? value, String? expected, {bool exact = false}) =>
        value == null
        ? current == null
        : current != null &&
              (expected != null && etag == expected ||
                  !exact &&
                      (journalBytesEqual(current, value) ||
                          switch (step.kind) {
                            ChangeKind.event => sameDavCalendarContent(
                              current,
                              value,
                            ),
                            ChangeKind.calendar => sameCalendarMetadata(
                              decodeCalendarMetadata(current),
                              decodeCalendarMetadata(value),
                            ),
                            ChangeKind.visibility => false,
                          }));
    // Once the server acknowledged a strong ETag, an identical copy under
    // another ETag is someone else's write, and undoing it would destroy it.
    final acknowledged = ResourcePrecondition.usableEtag(step.afterEtag);
    if (matches(step.after, step.afterEtag, exact: acknowledged) ||
        !acknowledged &&
            scheduledAfter != null &&
            matches(scheduledAfter, null)) {
      _apply(step.id, etag: etag, stored: current);
      return true;
    }
    if (matches(step.before, step.beforeEtag)) {
      _cancel(step.id);
      return true;
    }
    return false;
  }

  void _cancel(int step) =>
      _db.execute("UPDATE step SET state = 'cancelled' WHERE id = ?", [step]);

  void _apply(int step, {String? etag, List<int>? stored}) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final row = _db.select(
        'SELECT change_id, reverses, compensates FROM step WHERE id = ?',
        [step],
      ).single;
      final changeId = row['change_id'];
      final original = row['reverses'];
      final compensates = row['compensates'];
      if (stored != null) {
        _db.execute('UPDATE step SET after_value = ? WHERE id = ?', [
          Uint8List.fromList(stored),
          step,
        ]);
      }
      _db.execute('UPDATE step SET state = ?, after_etag = ? WHERE id = ?', [
        compensates == null ? 'applied' : 'rolled_back',
        etag,
        step,
      ]);
      if (compensates != null) {
        _db.execute("UPDATE step SET state = 'rolled_back' WHERE id = ?", [
          compensates,
        ]);
        if (original != null) {
          _db.execute(
            'UPDATE step SET reversed_by = NULL WHERE id = (SELECT reverses FROM step WHERE id = ?) AND reversed_by = ?',
            [original, changeId],
          );
        }
      } else if (original != null) {
        _db.execute('UPDATE step SET reversed_by = ? WHERE id = ?', [
          changeId,
          original,
        ]);
      }
      final reverted = compensates ?? original;
      if (reverted != null && etag != null && stored != null) {
        // A confirmed restoration can assign a new ETag to the same bytes.
        _db.execute(
          """
UPDATE step SET after_etag = ?
WHERE state = 'applied' AND reversed_by IS NULL
  AND (kind, calendar, href, after_etag, after_value) = (
    SELECT kind, calendar, href, before_etag, before_value FROM step
    WHERE id = ? AND before_value = ?
  )
""",
          [etag, reverted, Uint8List.fromList(stored)],
        );
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  List<ChangeStep> steps(String id) => _db
      .select(
        "SELECT * FROM step WHERE change_id = ? AND state != 'cancelled' ORDER BY id",
        [id],
      )
      .map(ChangeStep.new)
      .toList();

  ReplyDeliveryRecord? delivery(String id) => _db
      .select(
        "SELECT * FROM reply_delivery WHERE change_id = ? AND state != 'draft'",
        [id],
      )
      .map(ReplyDeliveryRecord.new)
      .singleOrNull;

  List<Map<String, Object?>> recent(int limit) => [
    for (final row in _db.select(
      '''
SELECT change_id, operation, stamp FROM (
  SELECT change_id, operation, stamp FROM step WHERE state != 'cancelled'
  UNION
  SELECT change_id, operation, stamp FROM reply_delivery WHERE state != 'draft'
  UNION
  SELECT change_id, operation, stamp FROM planner_call
)
ORDER BY stamp DESC LIMIT ?
''',
      [limit],
    ))
      {
        'changeId': row['change_id'],
        'operation': row['operation'],
        'time': row['stamp'],
        'steps': steps(row['change_id'] as String)
            .map((step) => step.summary())
            .toList(),
        if (delivery(row['change_id'] as String) case final reply?)
          'replyDelivery': reply.summary(),
        if (plannerCall(changeId: row['change_id'] as String)
            case final call?) ...{
          'planId': call.planId,
          'effectiveAt': call.result['effectiveAt'],
          'planWrite': 'pending',
        },
      },
  ];

  void close() {
    try {
      _db.execute("DELETE FROM step WHERE state = 'cancelled'");
      _db.execute("DELETE FROM reply_delivery WHERE state = 'draft'");
      _db.execute('''
CREATE TEMP TABLE expired AS
SELECT change_id FROM (
  SELECT change_id, stamp FROM step
  UNION
  SELECT change_id, stamp FROM reply_delivery
)
WHERE change_id NOT IN (SELECT change_id FROM planner_call)
ORDER BY stamp DESC LIMIT -1 OFFSET 500
''');
      _db.execute('DELETE FROM step WHERE change_id IN expired');
      _db.execute('DELETE FROM reply_delivery WHERE change_id IN expired');
    } finally {
      _db.close();
    }
  }
}

class ChangeBatch {
  ChangeBatch(this.journal, this.operation);

  final ChangeJournal journal;
  final String operation;
  String _id = randomCalendarUid();
  String get id => _id;
  String _stamp = DateTime.now().toUtc().toIso8601String();
  Database get _db => journal._db;
  List<ChangeStep> get steps => journal.steps(id);
  ReplyDeliveryRecord? get delivery => journal.delivery(id);
  ChangeStep? reversing;
  bool rollingBack = false;

  void resumePlannerCall(PlannerCall call) {
    _id = call.changeId;
    _stamp = call.stamp;
  }

  void beginPlannerCall(
    String key,
    String planId,
    String payload,
    Map<String, Object?> result,
  ) => _db.execute(
    '''
INSERT INTO planner_call (request_key, change_id, operation, stamp, plan_id, payload, result)
VALUES (?, ?, ?, ?, ?, ?, ?)
''',
    [key, id, operation, _stamp, planId, payload, jsonEncode(result)],
  );

  int begin(
    ChangeKind kind,
    Uri calendar,
    Uri href, {
    List<int>? before,
    List<int>? after,
    String? beforeEtag,
    int? compensates,
  }) {
    _db.execute(
      '''
INSERT INTO step (change_id, operation, stamp, kind, calendar, href,
                  before_value, after_value, before_etag, reverses, compensates)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
''',
      [
        id,
        operation,
        _stamp,
        kind.name,
        calendar.toString(),
        href.toString(),
        if (before == null) null else Uint8List.fromList(before),
        if (after == null) null else Uint8List.fromList(after),
        beforeEtag,
        reversing?.id,
        compensates ?? (rollingBack ? reversing?.id : null),
      ],
    );
    return _db.lastInsertRowId;
  }

  void acknowledged(int step, String? etag) {
    if (ResourcePrecondition.usableEtag(etag)) {
      _db.execute('UPDATE step SET after_etag = ? WHERE id = ?', [etag, step]);
    }
  }

  void applied(int step, {String? etag, List<int>? stored}) =>
      journal._apply(step, etag: etag, stored: stored);

  void record(int step, EventWriteReceipt receipt) =>
      applied(step, etag: receipt.after?.etag, stored: receipt.after?.bytes);

  void cancel(int step) => journal._cancel(step);

  void beginDelivery(String recipient, Map<String, Object?> source) =>
      _db.execute(
        'INSERT INTO reply_delivery (change_id, operation, stamp, recipient, source) VALUES (?, ?, ?, ?, ?)',
        [id, operation, _stamp, recipient, jsonEncode(source)],
      );

  void finishDelivery(String state) => _db.execute(
    'UPDATE reply_delivery SET state = ? WHERE change_id = ?',
    [state, id],
  );

  void acknowledgeDelivery(String original) => _db.execute(
    'UPDATE reply_delivery SET acknowledged = 1 WHERE change_id = ?',
    [original],
  );

  Future<T> write<T>(int step, Future<T> Function() operation) async {
    try {
      return await operation();
    } catch (error) {
      if (definitelyRejected(error)) cancel(step);
      rethrow;
    }
  }
}

bool _calendarHasParticipants(List<int>? bytes) {
  if (bytes == null) return false;
  try {
    for (final root in IcalDocument.parse(decodeIcalendar(bytes)).calendars) {
      for (final event in root.components('VEVENT')) {
        if (event.property('ORGANIZER') != null ||
            event.property('ATTENDEE') != null) {
          return true;
        }
      }
    }
  } on FormatException {
    return false;
  } on CalendarInputLimit {
    return false;
  }
  return false;
}

List<int> calendarMetadata(String name, String? color) =>
    utf8.encode(jsonEncode([name, color]));

(String, String?) decodeCalendarMetadata(List<int> bytes) {
  final values = jsonDecode(utf8.decode(bytes)) as List;
  return (values[0] as String, values[1] as String?);
}

List<int> visibilityValue(bool visible) => [visible ? 1 : 0];
bool decodeVisibility(List<int> bytes) => bytes.single == 1;

bool journalBytesEqual(List<int> left, List<int> right) =>
    left.length == right.length &&
    Iterable<int>.generate(left.length).every((i) => left[i] == right[i]);

bool isCurrentResource(CalendarResource? current, ChangeStep step) =>
    step.after == null
    ? current == null
    : current != null && current.etag == step.afterEtag;
