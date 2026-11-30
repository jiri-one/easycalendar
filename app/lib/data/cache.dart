import 'dart:typed_data';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/calendar.dart';

class CalendarCache {
  CalendarCache._(this._db);

  static Future<CalendarCache> open(String path) async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 2,
        onUpgrade: (db, old, _) async {
          if (old < 2) await _createPreferences(db);
        },
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, _) async {
          await db.execute('''
CREATE TABLE account (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  secret_key TEXT NOT NULL,
  url TEXT NOT NULL,
  username TEXT NOT NULL
)''');
          await db.execute('''
CREATE TABLE calendar (
  href TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  color TEXT,
  read_only INTEGER NOT NULL,
  visible INTEGER NOT NULL DEFAULT 1,
  sync_token TEXT
)''');
          await db.execute('''
CREATE TABLE resource (
  calendar TEXT NOT NULL REFERENCES calendar(href) ON DELETE CASCADE,
  href TEXT NOT NULL,
  etag TEXT NOT NULL,
  raw BLOB NOT NULL,
  PRIMARY KEY (calendar, href)
)''');
          await _createPreferences(db);
        },
      ),
    );
    return CalendarCache._(db);
  }

  static Future<void> _createPreferences(Database db) => db.execute(
    'CREATE TABLE preference (name TEXT PRIMARY KEY, value TEXT NOT NULL)',
  );

  final Database _db;

  Future<Map<String, String>> preferences() async => {
    for (final row in await _db.query('preference'))
      row['name'] as String: row['value'] as String,
  };

  Future<void> setPreferences(Map<String, String> values) =>
      _db.transaction((tx) async {
        final batch = tx.batch();
        for (final entry in values.entries) {
          batch.insert('preference', {
            'name': entry.key,
            'value': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });

  Future<Account?> account() async {
    final row = (await _db.query('account')).firstOrNull;
    return row == null
        ? null
        : Account(
            secretKey: row['secret_key'] as String,
            url: Uri.parse(row['url'] as String),
            username: row['username'] as String,
          );
  }

  Future<void> setAccount(
    Account account,
    List<CalendarInfo> calendars, {
    required bool replace,
  }) => _db.transaction((tx) async {
    if (replace) {
      await tx.delete('calendar');
      await tx.delete(
        'preference',
        where: 'name = ?',
        whereArgs: ['lastCalendar'],
      );
    }
    await tx.insert('account', {
      'id': 1,
      'secret_key': account.secretKey,
      'url': account.url.toString(),
      'username': account.username,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await _saveCalendars(tx, calendars);
  });

  Future<void> saveCalendars(List<CalendarInfo> calendars) =>
      _db.transaction((tx) => _saveCalendars(tx, calendars));

  Future<void> _saveCalendars(
    Transaction tx,
    List<CalendarInfo> calendars,
  ) async {
    final batch = tx.batch();
    for (final calendar in calendars) {
      batch.rawInsert(
        '''
INSERT INTO calendar (href, name, color, read_only) VALUES (?, ?, ?, ?)
ON CONFLICT(href) DO UPDATE SET name=excluded.name, color=excluded.color,
read_only=excluded.read_only
''',
        [
          calendar.href.toString(),
          calendar.name,
          calendar.color,
          calendar.readOnly ? 1 : 0,
        ],
      );
    }
    // Keep offline copies when a discovery result temporarily omits a calendar.
    await batch.commit(noResult: true);
  }

  Future<void> setVisible(Uri href, bool visible) async {
    await _db.update(
      'calendar',
      {'visible': visible ? 1 : 0},
      where: 'href = ?',
      whereArgs: [href.toString()],
    );
  }

  CalendarInfo _calendar(Map<String, Object?> row) => CalendarInfo(
    href: Uri.parse(row['href'] as String),
    name: row['name'] as String,
    color: row['color'] as String?,
    readOnly: row['read_only'] == 1,
    visible: row['visible'] == 1,
    syncToken: row['sync_token'] as String?,
  );

  Future<List<CalendarInfo>> calendars() async => (await _db.query(
    'calendar',
    orderBy: 'name COLLATE NOCASE',
  )).map(_calendar).toList();

  Future<CalendarSnapshot> snapshot() => _db.transaction((tx) async {
    final calendars = (await tx.query(
      'calendar',
      orderBy: 'name COLLATE NOCASE',
    )).map(_calendar).toList();
    final rows = await tx.query('resource');
    final resources = rows
        .map(
          (row) => CalendarResource.bytes(
            calendar: Uri.parse(row['calendar'] as String),
            href: Uri.parse(row['href'] as String),
            etag: row['etag'] as String,
            bytes: row['raw'] as Uint8List,
          ),
        )
        .toList();
    return CalendarSnapshot(calendars, resources);
  });

  Future<Map<Uri, String>> etags(Uri calendar) async {
    final rows = await _db.query(
      'resource',
      columns: ['href', 'etag'],
      where: 'calendar = ?',
      whereArgs: [calendar.toString()],
    );
    return {
      for (final row in rows)
        Uri.parse(row['href'] as String): row['etag'] as String,
    };
  }

  Future<void> apply(
    Uri calendar,
    String? token,
    Map<Uri, CalendarResource?> changes,
  ) => _apply(calendar, changes, updateToken: true, token: token);

  Future<void> applyWrite(Uri calendar, Map<Uri, CalendarResource?> changes) =>
      _apply(calendar, changes, updateToken: false);

  Future<void> _apply(
    Uri calendar,
    Map<Uri, CalendarResource?> changes, {
    required bool updateToken,
    String? token,
  }) => _db.transaction((tx) async {
    final batch = tx.batch();
    for (final MapEntry(key: href, value: resource) in changes.entries) {
      if (resource == null) {
        batch.delete(
          'resource',
          where: 'calendar = ? AND href = ?',
          whereArgs: [calendar.toString(), href.toString()],
        );
      } else {
        batch.insert('resource', {
          'calendar': calendar.toString(),
          'href': href.toString(),
          'etag': resource.etag,
          'raw': Uint8List.fromList(resource.bytes),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
    if (updateToken) {
      batch.update(
        'calendar',
        {'sync_token': token},
        where: 'href = ?',
        whereArgs: [calendar.toString()],
      );
    }
    await batch.commit(noResult: true);
  });

  Future<void> close() => _db.close();
}
