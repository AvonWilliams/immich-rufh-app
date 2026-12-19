import 'package:drift_sqlite_async/drift_sqlite_async.dart';
import 'package:immich_mobile/data/db/main/database.dart' show openSqliteConnection;
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:sqlite_async/sqlite_async.dart';

abstract interface class MainDatabaseSql {
  Future<List<Map<String, Object?>>> select(String sql);

  Future<void> execute(String sql);

  Future<void> transaction(Future<void> Function(MainDatabaseSql tx) body);
}

const _table = 'rufh_upload_entity';
const _immichVersionWithoutTable = 35;
const _forkVersions = {36, 37};

Future<void> moveRufhTableOutOfMainDatabase(MainDatabaseSql main, RufhDrift rufh) async {
  if (!await _hasTable(main)) {
    return;
  }

  final rows = await main.select('SELECT * FROM $_table');
  final columns = (await rufh.customSelect("SELECT name FROM pragma_table_info('$_table')").get())
      .map((row) => row.read<String>('name'))
      .toSet();
  for (final row in rows) {
    final names = row.keys.where(columns.contains).toList();
    await rufh.customStatement(
      'INSERT OR REPLACE INTO $_table (${names.map((name) => '"$name"').join(', ')}) '
      'VALUES (${List.filled(names.length, '?').join(', ')})',
      [for (final name in names) row[name]],
    );
  }

  await main.transaction((tx) async {
    if (!await _hasTable(tx)) {
      return;
    }
    final version = ((await tx.select('PRAGMA user_version')).first.values.first as int?) ?? 0;
    await tx.execute('DROP TABLE $_table');
    await tx.execute("DELETE FROM store_entity WHERE id = 142 AND string_value LIKE '{\"mode\":%'");
    if (_forkVersions.contains(version)) {
      await tx.execute('PRAGMA user_version = $_immichVersionWithoutTable');
    }
  });
}

Future<bool> _hasTable(MainDatabaseSql db) async =>
    (await db.select("SELECT name FROM sqlite_master WHERE type = 'table' AND name = '$_table'")).isNotEmpty;

Future<void> repairMainDatabaseForRufh(SqliteConnection main) async {
  final raw = _SqliteAsyncMain(main);
  if (!await _hasTable(raw)) {
    return;
  }
  final rufh = RufhDrift(SqliteAsyncDriftConnection(await openSqliteConnection(name: RufhDrift.name)));
  try {
    await moveRufhTableOutOfMainDatabase(raw, rufh);
  } finally {
    await rufh.close();
  }
}

class _SqliteAsyncMain implements MainDatabaseSql {
  const _SqliteAsyncMain(this._db);

  final SqliteWriteContext _db;

  @override
  Future<List<Map<String, Object?>>> select(String sql) async =>
      (await _db.getAll(sql)).map((row) => Map<String, Object?>.of(row)).toList();

  @override
  Future<void> execute(String sql) => _db.execute(sql);

  @override
  Future<void> transaction(Future<void> Function(MainDatabaseSql tx) body) {
    final db = _db;
    if (db is! SqliteConnection) {
      return body(this);
    }
    return db.writeTransaction((tx) => body(_SqliteAsyncMain(tx)));
  }
}

Future<void> clearRufhReservations() async {
  final rufh = RufhDrift(SqliteAsyncDriftConnection(await openSqliteConnection(name: RufhDrift.name)));
  try {
    await rufh.rufhUploadRepository.deleteAll();
  } finally {
    await rufh.close();
  }
}
