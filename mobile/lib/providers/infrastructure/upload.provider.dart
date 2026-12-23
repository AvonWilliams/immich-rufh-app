import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift_sqlite_async/drift_sqlite_async.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/db/main/database.dart' show openSqliteConnection;
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_worker.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/services/auth.service.dart';

final rufhDriftProvider = Provider<RufhDrift>((ref) {
  final db = RufhDrift(
    DatabaseConnection.delayed(
      Future(() async => SqliteAsyncDriftConnection(await openSqliteConnection(name: RufhDrift.name))),
    ),
  );
  ref.onDispose(db.close);
  return db;
});

final Provider<RufhUploadRouter> rufhUploadRouterProvider = Provider<RufhUploadRouter>((ref) {
  final uploads = ref.watch(rufhDriftProvider).rufhUploadRepository;
  return RufhUploadRouter(
    uploads: uploads,
    worker: RufhUploadWorker(
      uploads: uploads,
      localAssets: ref.watch(driftProvider).localAssetRepository,
      refreshEndpoint: () async {
        final before = Store.tryGet(StoreKey.serverEndpoint);
        await ref.read(authServiceProvider).setOpenApiServiceEndpoint();
        final after = Store.tryGet(StoreKey.serverEndpoint);
        return after != null && after.isNotEmpty && after != before;
      },
    ),
  );
});
