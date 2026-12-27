import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:sqlite_async/sqlite_async.dart';

void main() {
  test('closing the upload database closes its connection', () async {
    final connection = SqliteConnection.synchronousWrapper(sqlite.sqlite3.openInMemory());
    final db = RufhDrift.sqlite(connection);

    await db.rufhUploadRepository.getInFlightLocalAssetIds();
    await db.close();

    expect(connection.closed, isTrue);
  });

  test('closing the upload database can be called twice', () async {
    final connection = SqliteConnection.synchronousWrapper(sqlite.sqlite3.openInMemory());
    final db = RufhDrift.sqlite(connection);

    await db.close();
    await db.close();

    expect(connection.closed, isTrue);
  });

  test('closing a delayed upload database waits for its connection to open', () async {
    final connection = SqliteConnection.synchronousWrapper(sqlite.sqlite3.openInMemory());
    final opening = Completer<SqliteConnection>();
    final db = RufhDrift.delayed(opening.future);

    var closed = false;
    final closing = db.close().then((_) => closed = true);
    await pumpEventQueue();
    expect(closed, isFalse);

    opening.complete(connection);
    await closing;

    expect(connection.closed, isTrue);
  });

  test('closing a delayed upload database works after its open failed', () async {
    final opening = Completer<SqliteConnection>();
    final db = RufhDrift.delayed(opening.future);

    opening.completeError(StateError('open failed'));
    await pumpEventQueue();
    await expectLater(db.rufhUploadRepository.getInFlightLocalAssetIds(), throwsStateError);
    await db.close();
    await db.close();
  });
}
