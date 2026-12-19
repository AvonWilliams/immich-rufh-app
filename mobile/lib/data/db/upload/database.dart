import 'package:drift/drift.dart';
import 'package:drift_sqlite_async/drift_sqlite_async.dart';
import 'package:immich_mobile/data/db/upload/dao/rufh_upload.dart';
import 'package:immich_mobile/data/db/upload/database.drift.dart';
import 'package:immich_mobile/data/db/upload/table/rufh_upload.dart';
import 'package:sqlite_async/sqlite_async.dart';

@DriftDatabase(tables: [RufhUploadEntity], daos: [RufhUploadRepository])
class RufhDrift extends $RufhDrift {
  RufhDrift(super.executor);

  RufhDrift.sqlite(SqliteConnection db) : super(SqliteAsyncDriftConnection(db));

  static const name = 'immich_rufh';

  @override
  int get schemaVersion => 1;
}
