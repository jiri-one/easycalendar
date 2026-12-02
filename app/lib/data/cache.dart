import 'dart:typed_data';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/calendar.dart';

typedef PendingMedicationWrite = ({String id, String name, bool needsRepair});

class CalendarCache {
  CalendarCache._(this._db);

  static Future<CalendarCache> openReadOnly(String path) async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
    );
    return _withBusyTimeout(db);
  }

  static Future<CalendarCache> openLocalSettings(String path) async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    return _withBusyTimeout(db);
  }

  static Future<CalendarCache> _withBusyTimeout(Database db) async {
    try {
      await db.rawQuery('PRAGMA busy_timeout = 5000');
      return CalendarCache._(db);
    } catch (_) {
      await db.close();
      rethrow;
    }
  }

  static Future<CalendarCache> open(String path) async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 5,
        onUpgrade: (db, old, _) async {
          if (old < 2) await _createPreferences(db);
          if (old < 3) {
            await _addColumn(
              db,
              'calendar',
              'available',
              'INTEGER NOT NULL DEFAULT 1',
            );
            await _addColumn(db, 'calendar', 'marker', 'TEXT');
            await _fillMarkers(db);
          }
          if (old < 4) await _createMedicationWrites(db);
          if (old < 5) {
            await _addColumn(
              db,
              'medication_write',
              'needs_repair',
              'INTEGER NOT NULL DEFAULT 0',
            );
          }
        },
        onConfigure: (db) async {
          await db.rawQuery('PRAGMA busy_timeout = 5000');
          await db.execute('PRAGMA foreign_keys = ON');
        },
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
  available INTEGER NOT NULL DEFAULT 1,
  marker TEXT,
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
          await _createMedicationWrites(db);
        },
      ),
    );
    return CalendarCache._(db);
  }

  static Future<void> _createPreferences(Database db) => db.execute(
    'CREATE TABLE IF NOT EXISTS preference (name TEXT PRIMARY KEY, value TEXT NOT NULL)',
  );

  static Future<void> _createMedicationWrites(Database db) => db.execute('''
CREATE TABLE IF NOT EXISTS medication_write (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  intent TEXT NOT NULL,
  payload TEXT,
  needs_repair INTEGER NOT NULL DEFAULT 0
)''');

  static Future<void> _addColumn(
    Database db,
    String table,
    String name,
    String type,
  ) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    if (columns.any((column) => column['name'] == name)) return;
    await db.execute('ALTER TABLE $table ADD $name $type');
  }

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
      await tx.delete('medication_write');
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

  Future<({String intent, String? payload})?> medicationWrite(String id) async {
    final row = (await _db.query(
      'medication_write',
      where: 'id = ? AND (payload IS NOT NULL OR needs_repair = 0)',
      whereArgs: [id],
    )).firstOrNull;
    return row == null
        ? null
        : (intent: row['intent'] as String, payload: row['payload'] as String?);
  }

  Future<bool> hasMedicationIntent(String id) async {
    final tables = await _db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'medication_write'",
    );
    if (tables.isEmpty) return false;
    return (await _db.query(
      'medication_write',
      columns: ['id'],
      where: 'id = ? AND payload IS NOT NULL',
      whereArgs: [id],
      limit: 1,
    )).isNotEmpty;
  }

  Future<List<PendingMedicationWrite>> pendingMedicationWrites() async => [
    for (final row in await _db.query(
      'medication_write',
      where: 'payload IS NOT NULL OR needs_repair = 1',
      orderBy: 'name, id',
    ))
      (
        id: row['id'] as String,
        name: row['name'] as String,
        needsRepair: row['payload'] == null && row['needs_repair'] == 1,
      ),
  ];

  Future<void> beginMedicationWrite(
    String id,
    String name,
    String intent,
    String payload,
  ) => _db.transaction((tx) async {
    final pending = await tx.query(
      'medication_write',
      where: 'id = ? AND payload IS NOT NULL',
      whereArgs: [id],
    );
    if (pending.isNotEmpty) throw const ResourceConflict();
    await tx.rawInsert(
      '''
INSERT INTO medication_write (id, name, intent, payload) VALUES (?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET name = excluded.name, intent = excluded.intent,
  payload = excluded.payload
''',
      [id, name, intent, payload],
    );
  });

  Future<void> completeMedicationWrite(String id, String intent) async {
    await _db.update(
      'medication_write',
      {'payload': null, 'needs_repair': 0},
      where: 'id = ? AND intent = ?',
      whereArgs: [id, intent],
    );
  }

  Future<void> discardMedicationWrite(
    String id,
    String intent, {
    bool clearRepair = false,
  }) => _db.transaction((tx) async {
    await tx.delete(
      'medication_write',
      where: 'id = ? AND intent = ? AND (? = 1 OR needs_repair = 0)',
      whereArgs: [id, intent, clearRepair ? 1 : 0],
    );
    await tx.update(
      'medication_write',
      {'payload': null},
      where: 'id = ? AND intent = ?',
      whereArgs: [id, intent],
    );
  });

  Future<void> dropMedicationRepair(String id) => _db.delete(
    'medication_write',
    where: 'id = ? AND payload IS NULL AND needs_repair = 1',
    whereArgs: [id],
  );

  Future<void> markMedicationRepair(String id, String intent) async {
    await _db.rawUpdate(
      '''
UPDATE medication_write SET needs_repair = 1, payload = NULL
WHERE id = ? AND intent = ? AND payload IS NOT NULL
''',
      [id, intent],
    );
  }

  Future<void> saveCalendars(
    List<CalendarInfo> calendars, {
    bool authoritative = false,
  }) => _db.transaction((tx) async {
    if (authoritative) {
      final found = calendars
          .map((calendar) => calendar.href.toString())
          .toSet();
      final active = await tx.query(
        'calendar',
        columns: ['href'],
        where: 'available = 1',
      );
      final batch = tx.batch();
      for (final {'href': href} in active) {
        if (found.contains(href)) continue;
        batch.update(
          'calendar',
          {'available': 0, 'sync_token': null},
          where: 'href = ?',
          whereArgs: [href],
        );
      }
      await batch.commit(noResult: true);
    }
    await _saveCalendars(tx, calendars);
  });

  Future<void> _saveCalendars(
    Transaction tx,
    List<CalendarInfo> calendars,
  ) async {
    final batch = tx.batch();
    final key =
        (await tx.query(
              'account',
              columns: ['secret_key'],
            )).firstOrNull?['secret_key']
            as String?;
    for (final calendar in calendars) {
      final pending = key == null
          ? null
          : visibilityPreference(key, calendar.href);
      batch.rawInsert(
        '''
INSERT INTO calendar (href, name, color, read_only, visible)
VALUES (?, ?, ?, ?, coalesce((SELECT cast(value AS integer) FROM preference WHERE name = ?), 1))
ON CONFLICT(href) DO UPDATE SET name=excluded.name, color=excluded.color,
read_only=excluded.read_only, available=1
''',
        [
          calendar.href.toString(),
          calendar.name,
          calendar.color,
          calendar.readOnly ? 1 : 0,
          pending,
        ],
      );
      if (pending != null) {
        batch.delete('preference', where: 'name = ?', whereArgs: [pending]);
      }
    }
    await batch.commit(noResult: true);
    await _fillMarkers(tx);
  }

  static Future<void> _fillMarkers(DatabaseExecutor db) async {
    final rows = await db.query(
      'calendar',
      columns: ['href', 'name', 'marker'],
      orderBy: 'href',
    );
    final used = rows.map((row) => row['marker'] as String?).nonNulls.toSet();
    for (final row in rows) {
      if (row['marker'] != null) continue;
      final prefix = defaultCalendarMarker(row['name'] as String);
      var marker = prefix;
      var suffix = 2;
      while (!used.add(marker)) {
        marker = '$prefix${suffix++}';
      }
      await db.update(
        'calendar',
        {'marker': marker},
        where: 'href = ?',
        whereArgs: [row['href']],
      );
    }
  }

  Future<CalendarInfo> setMarker(Uri href, String label) => _db.transaction((
    tx,
  ) async {
    final marker = label.trim().toUpperCase();
    if (!validCalendarMarker(marker)) {
      throw const FormatException('Invalid calendar marker');
    }
    final used = await tx.query(
      'calendar',
      columns: ['href'],
      where: 'marker = ? AND href != ?',
      whereArgs: [marker, href.toString()],
    );
    if (used.isNotEmpty) {
      throw const FormatException('Calendar marker already used');
    }
    final args = [href.toString()];
    await tx.update(
      'calendar',
      {'marker': marker},
      where: 'href = ?',
      whereArgs: args,
    );
    return _calendar(
      (await tx.query('calendar', where: 'href = ?', whereArgs: args)).single,
    );
  });

  Future<void> setVisible(Uri href, bool visible) async {
    await _db.update(
      'calendar',
      {'visible': visible ? 1 : 0},
      where: 'href = ?',
      whereArgs: [href.toString()],
    );
  }

  static String visibilityPreference(String accountKey, Uri href) =>
      'calendarVisibility:$accountKey:$href';

  Future<bool> compareVisibility(
    String accountKey,
    Uri href,
    bool expected,
    bool visible,
  ) => _db.transaction((tx) async {
    final key = (await tx.query(
      'account',
      columns: ['secret_key'],
    )).firstOrNull?['secret_key'];
    if (key != accountKey) return false;
    final row = (await tx.query(
      'calendar',
      columns: ['visible'],
      where: 'href = ?',
      whereArgs: [href.toString()],
    )).firstOrNull;
    if (row != null) {
      if ((row['visible'] == 1) != expected) return false;
      await tx.update(
        'calendar',
        {'visible': visible ? 1 : 0},
        where: 'href = ?',
        whereArgs: [href.toString()],
      );
      return true;
    }
    // A calendar created while the desktop is closed has no row until its first sync.
    final name = visibilityPreference(accountKey, href);
    final pending = (await tx.query(
      'preference',
      columns: ['value'],
      where: 'name = ?',
      whereArgs: [name],
    )).firstOrNull;
    if ((pending?['value'] != '0') != expected) return false;
    await tx.insert('preference', {
      'name': name,
      'value': visible ? '1' : '0',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return true;
  });

  CalendarInfo _calendar(Map<String, Object?> row) => CalendarInfo(
    href: Uri.parse(row['href'] as String),
    name: row['name'] as String,
    color: row['color'] as String?,
    readOnly: row['read_only'] == 1,
    visible: row['visible'] == 1,
    available: row['available'] == 1,
    marker: row['marker'] as String?,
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
