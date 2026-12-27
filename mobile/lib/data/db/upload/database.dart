import 'package:drift/drift.dart';
import 'package:drift_sqlite_async/drift_sqlite_async.dart';
import 'package:immich_mobile/data/db/upload/dao/rufh_upload.dart';
import 'package:immich_mobile/data/db/upload/database.drift.dart';
import 'package:immich_mobile/data/db/upload/table/rufh_upload.dart';
import 'package:sqlite_async/sqlite_async.dart';

@DriftDatabase(tables: [RufhUploadEntity], daos: [RufhUploadRepository])
class RufhDrift extends $RufhDrift {
  RufhDrift(super.executor) : _opening = null;

  RufhDrift.sqlite(SqliteConnection db) : _opening = Future.value(db), super(SqliteAsyncDriftConnection(db));

  RufhDrift.delayed(Future<SqliteConnection> connection)
    : _opening = connection,
      super(DatabaseConnection.delayed(_connectionFor(connection))) {
    connection.ignore();
  }

  final Future<SqliteConnection>? _opening;
  Future<void>? _closing;

  static const name = 'immich_rufh';

  @override
  int get schemaVersion => 1;

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final opening = _opening;
    if (opening == null) {
      await super.close();
      return;
    }
    SqliteConnection? connection;
    try {
      connection = await opening;
    } catch (_) {}
    try {
      await super.close();
    } finally {
      await connection?.close();
    }
  }

  static Future<DatabaseConnection> _connectionFor(Future<SqliteConnection> connection) async {
    try {
      return SqliteAsyncDriftConnection(await connection);
    } catch (error, stackTrace) {
      return DatabaseConnection(_FailedExecutor(error, stackTrace));
    }
  }
}

final class _FailedExecutor implements QueryExecutor {
  _FailedExecutor(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;

  @override
  SqlDialect get dialect => SqlDialect.sqlite;

  @override
  Future<bool> ensureOpen(QueryExecutorUser user) => Error.throwWithStackTrace(error, stackTrace);

  @override
  Future<List<Map<String, Object?>>> runSelect(String statement, List<Object?> args) =>
      Error.throwWithStackTrace(error, stackTrace);

  @override
  Future<int> runInsert(String statement, List<Object?> args) => Error.throwWithStackTrace(error, stackTrace);

  @override
  Future<int> runUpdate(String statement, List<Object?> args) => Error.throwWithStackTrace(error, stackTrace);

  @override
  Future<int> runDelete(String statement, List<Object?> args) => Error.throwWithStackTrace(error, stackTrace);

  @override
  Future<void> runCustom(String statement, [List<Object?>? args]) => Error.throwWithStackTrace(error, stackTrace);

  @override
  Future<void> runBatched(BatchedStatements statements) => Error.throwWithStackTrace(error, stackTrace);

  @override
  TransactionExecutor beginTransaction() => Error.throwWithStackTrace(error, stackTrace);

  @override
  QueryExecutor beginExclusive() => Error.throwWithStackTrace(error, stackTrace);

  @override
  Future<void> close() async {}
}
