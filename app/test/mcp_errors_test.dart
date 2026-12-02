import 'dart:io';

import 'package:easycalendar/mcp/errors.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('a desktop cache locked by a sync is reported as busy', () async {
    final directory = await Directory.systemTemp.createTemp('mcp-errors-');
    addTearDown(() => directory.delete(recursive: true));
    final file = path.join(directory.path, 'calendar.sqlite');
    final desktop = sqlite3.open(file)
      ..execute('CREATE TABLE account (id INTEGER)')
      ..execute('BEGIN EXCLUSIVE');
    addTearDown(desktop.close);
    sqfliteFfiInit();
    final reader = await databaseFactoryFfi.openDatabase(
      file,
      options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
    );
    addTearDown(reader.close);

    final failure = await reader
        .rawQuery('SELECT * FROM account')
        .then<ToolFailure?>((_) => null, onError: describeError);
    expect(failure?.code, 'busy');
  });
}
