import 'package:sqlite3/sqlite3.dart';

import '../core/reminder_history.dart';

class ReminderStore {
  ReminderStore(String path) : _db = sqlite3.open(path) {
    _db.execute('''
CREATE TABLE IF NOT EXISTS reminder_state (
  account TEXT NOT NULL,
  key TEXT NOT NULL,
  disposition TEXT NOT NULL,
  snoozed_until INTEGER,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (account, key)
)
''');
    _db.execute('''
CREATE TABLE IF NOT EXISTS reminder_progress (
  account TEXT PRIMARY KEY,
  checked_at INTEGER NOT NULL
)
''');
  }

  final Database _db;
  static const retention = Duration(days: 7);

  DateTime? checkedAt(String account) {
    final row = _db.select(
      'SELECT checked_at FROM reminder_progress WHERE account = ?',
      [account],
    ).firstOrNull;
    return _instant(row?['checked_at'] as int?);
  }

  Map<String, ReminderMark> marks(String account) => {
    for (final row in _db.select(
      'SELECT key, disposition, snoozed_until FROM reminder_state WHERE account = ?',
      [account],
    ))
      row['key'] as String: ReminderMark(
        ReminderDisposition.values.byName(row['disposition'] as String),
        until: _instant(row['snoozed_until'] as int?),
      ),
  };

  void save(
    String account,
    DateTime now,
    Map<String, ReminderMark?> changed, {
    bool checkpoint = false,
  }) {
    final until = now.millisecondsSinceEpoch;
    _db.execute('BEGIN');
    try {
      for (final change in changed.entries) {
        final mark = change.value;
        if (mark == null) {
          _db.execute(
            'DELETE FROM reminder_state WHERE account = ? AND key = ?',
            [account, change.key],
          );
          continue;
        }
        _db.execute(
          '''
INSERT OR REPLACE INTO reminder_state
  (account, key, disposition, snoozed_until, updated_at)
VALUES (?, ?, ?, ?, ?)
''',
          [
            account,
            change.key,
            mark.disposition.name,
            mark.until?.millisecondsSinceEpoch,
            until,
          ],
        );
      }
      if (checkpoint) {
        final cutoff = now.subtract(retention).millisecondsSinceEpoch;
        _db.execute('DELETE FROM reminder_state WHERE updated_at < ?', [
          cutoff,
        ]);
        _db.execute('DELETE FROM reminder_progress WHERE checked_at < ?', [
          cutoff,
        ]);
        _db.execute(
          'INSERT OR REPLACE INTO reminder_progress (account, checked_at) VALUES (?, ?)',
          [account, until],
        );
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  void close() => _db.close();
}

DateTime? _instant(int? millis) => millis == null
    ? null
    : DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);
