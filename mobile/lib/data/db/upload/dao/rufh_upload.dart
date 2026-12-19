import 'package:drift/drift.dart';
import 'package:immich_mobile/data/db/upload/dao/rufh_upload.drift.dart';
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:immich_mobile/data/db/upload/table/rufh_upload.drift.dart';

@DriftAccessor()
class RufhUploadRepository extends DatabaseAccessor<RufhDrift> with $RufhUploadRepositoryMixin {
  RufhUploadRepository(super.attachedDatabase);

  RufhDrift get _db => attachedDatabase;

  Future<void> upsert(RufhUploadEntityCompanion companion) =>
      _db.into(_db.rufhUploadEntity).insertOnConflictUpdate(companion);

  Future<RufhUploadEntityData?> getByLocalAssetId(String localAssetId) =>
      (_db.select(_db.rufhUploadEntity)..where((row) => row.localAssetId.equals(localAssetId))).getSingleOrNull();

  Future<Set<String>> getInFlightLocalAssetIds() async {
    final rows = await _db.select(_db.rufhUploadEntity).get();
    return rows.map((row) => row.localAssetId).toSet();
  }

  Future<void> deleteByLocalAssetId(String localAssetId) =>
      (_db.delete(_db.rufhUploadEntity)..where((row) => row.localAssetId.equals(localAssetId))).go();

  Future<void> deleteAll() => _db.delete(_db.rufhUploadEntity).go();
}
