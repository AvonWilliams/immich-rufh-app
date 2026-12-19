import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:immich_mobile/data/db/upload/table/rufh_upload.drift.dart';

void main() {
  late RufhDrift db;

  setUp(() {
    db = RufhDrift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insert(String id) {
    return db.rufhUploadRepository.upsert(
      RufhUploadEntityCompanion.insert(
        localAssetId: id,
        server: 'http://example.test/api',
        uploadUrl: 'upload-$id',
        uploadLength: 10,
        checksum: 'AAAA',
        sourceModifiedAt: DateTime.utc(2026, 1, 1),
        livePhotoPairId: const drift.Value(null),
        createdAt: DateTime.utc(2026, 1, 2),
      ),
    );
  }

  test('deleteAll clears every reservation row', () async {
    await insert('a');
    await insert('b:livePhotoVideo');
    expect(await db.rufhUploadRepository.getInFlightLocalAssetIds(), {'a', 'b:livePhotoVideo'});

    await db.rufhUploadRepository.deleteAll();

    expect(await db.rufhUploadRepository.getInFlightLocalAssetIds(), isEmpty);
    expect(await db.rufhUploadRepository.getByLocalAssetId('a'), isNull);
  });
}
