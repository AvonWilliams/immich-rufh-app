import 'package:drift_sqlite_async/drift_sqlite_async.dart';
import 'package:immich_mobile/data/db/main/database.dart' show openSqliteConnection;
import 'package:immich_mobile/data/db/upload/database.dart';

Future<void> clearRufhReservations() async {
  final rufh = RufhDrift(SqliteAsyncDriftConnection(await openSqliteConnection(name: RufhDrift.name)));
  try {
    await rufh.rufhUploadRepository.deleteAll();
  } finally {
    await rufh.close();
  }
}
