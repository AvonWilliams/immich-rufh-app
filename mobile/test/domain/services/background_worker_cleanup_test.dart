import 'dart:async';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/data_controller.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:immich_mobile/domain/models/config/app_config.dart';
import 'package:immich_mobile/domain/models/log.model.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/domain/services/hash.service.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/domain/services/log.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/sync_stream.service.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/upload.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:sqlite_async/sqlite_async.dart';

import '../../fixtures/user.stub.dart';
import '../../infrastructure/repository.mock.dart';
import '../../service.mocks.dart';

class FakeLogMessage extends Fake implements LogMessage {}

class MockDataController extends Mock implements DataController {}

class MockLocalSyncService extends Mock implements LocalSyncService {}

class MockSyncStreamService extends Mock implements SyncStreamService {}

class MockHashService extends Mock implements HashService {}

class MockLocalStorePersistentStorage extends Mock implements LocalStorePersistentStorage {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Drift mainDb;
  late StoreRepository storeRepository;

  setUpAll(() async {
    registerFallbackValue(FakeLogMessage());
    registerFallbackValue(Completer<void>());
    registerFallbackValue(const UploadCallbacks());
    mainDb = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await SettingsRepository.ensureInitialized(mainDb);
    await SettingsRepository.instance.write(SettingsKey.backupEnabled, true);
  });

  tearDownAll(() async {
    await SettingsRepository.reset();
    await mainDb.close();
  });

  setUp(() async {
    storeRepository = StoreRepository(mainDb);
    await StoreService.init(storeRepository: storeRepository, listenUpdates: false);
    final logRepository = MockLogRepository();
    final settingsRepository = MockSettingsRepository();
    when(() => logRepository.truncate(limit: any(named: 'limit'))).thenAnswer((_) async {});
    when(() => logRepository.insert(any())).thenAnswer((_) async => true);
    when(() => settingsRepository.appConfig).thenReturn(const AppConfig(logLevel: .info));
    await LogService.init(
      logRepository: logRepository,
      settingsRepository: settingsRepository,
      storeService: StoreService.I,
      shouldBuffer: false,
    );
  });

  tearDown(() async {
    try {
      await LogService.I.dispose();
    } on LoggerUnInitializedException {
      return;
    }
    try {
      await StoreService.I.dispose();
    } on UnsupportedError {
      return;
    }
  });

  test('closing one database failure does not stop the RUFH database or downloader storage', () async {
    final dataController = MockDataController();
    final rufhConnection = SqliteConnection.synchronousWrapper(sqlite.sqlite3.openInMemory());
    final rufhDb = RufhDrift.sqlite(rufhConnection);
    final downloaderStorage = MockLocalStorePersistentStorage();
    final localSync = MockLocalSyncService();
    final syncStream = MockSyncStreamService();
    final hash = MockHashService();
    final userService = MockUserService();
    final foregroundUpload = MockForegroundUploadService();
    final nativeSyncApi = MockNativeSyncApi();

    when(() => dataController.close()).thenAnswer((_) async => throw StateError('primary database close failed'));
    when(() => downloaderStorage.close()).thenAnswer((_) async {});
    when(() => localSync.sync()).thenAnswer((_) async {});
    when(() => syncStream.sync()).thenAnswer((_) async => true);
    when(() => hash.hashAssets()).thenAnswer((_) async {});
    when(() => userService.tryGetMyUser()).thenReturn(UserStub.admin);
    when(() => userService.watchMyUser()).thenAnswer((_) => const Stream.empty());
    when(() => nativeSyncApi.cancelHashing()).thenAnswer((_) async {});
    when(
      () => foregroundUpload.uploadCandidates(
        any(),
        any(),
        callbacks: any(named: 'callbacks'),
        useSequentialUpload: true,
      ),
    ).thenAnswer((_) async {});

    final worker = BackgroundWorkerBgService(
      dataController: dataController,
      apiService: MockApiService(),
      downloaderStorage: downloaderStorage,
      overrides: [
        localSyncServiceProvider.overrideWithValue(localSync),
        syncStreamServiceProvider.overrideWithValue(syncStream),
        hashServiceProvider.overrideWithValue(hash),
        currentUserProvider.overrideWith((ref) => CurrentUserProvider(userService)),
        foregroundUploadServiceProvider.overrideWithValue(foregroundUpload),
        nativeSyncApiProvider.overrideWithValue(nativeSyncApi),
        driftProvider.overrideWithValue(mainDb),
        rufhDriftProvider.overrideWithValue(rufhDb),
      ],
    );

    await worker.onAndroidUpload(20);

    expect(rufhConnection.closed, isTrue);
    verify(() => dataController.close()).called(1);
    verify(() => downloaderStorage.close()).called(1);
  });
}
