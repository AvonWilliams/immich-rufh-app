import 'dart:async';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/config/app_config.dart';
import 'package:immich_mobile/domain/models/log.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/device_permission.service.dart';
import 'package:immich_mobile/domain/services/log.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/upload/background_upload_session.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/models/auth/auth_state.model.dart';
import 'package:immich_mobile/models/server_info/server_version.model.dart';
import 'package:immich_mobile/providers/app_life_cycle.provider.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/background_upload_session.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/gallery_permission.provider.dart';
import 'package:immich_mobile/providers/infrastructure/memory.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/permission.provider.dart';
import 'package:immich_mobile/providers/server_info.provider.dart';
import 'package:immich_mobile/providers/websocket.provider.dart';
import 'package:immich_mobile/utils/upload_speed_calculator.dart';
import 'package:mocktail/mocktail.dart';
import 'package:permission_handler/permission_handler.dart';

import '../fixtures/user.stub.dart';
import '../infrastructure/repository.mock.dart';
import '../repository.mocks.dart';
import '../service.mocks.dart';

class FakeLogMessage extends Fake implements LogMessage {}

class TestAuthNotifier extends AuthNotifier {
  TestAuthNotifier(Ref ref)
    : super(
        MockAuthService(),
        MockApiService(),
        MockUserService(),
        MockSecureStorageService(),
        MockWidgetService(),
        ref,
      ) {
    state = const AuthState(
      userId: 'user-1',
      userEmail: 'user@example.com',
      name: 'User',
      profileImagePath: '',
      isAdmin: false,
      isAuthenticated: true,
    );
  }

  @override
  Future<String?> setOpenApiServiceEndpoint() async => 'http://test-server.com';
}

class TestWebsocketNotifier extends WebsocketNotifier {
  TestWebsocketNotifier(super.ref);

  int connectCount = 0;
  int disconnectCount = 0;
  bool throwOnConnect = true;
  final connectCalled = Completer<void>();

  @override
  void connect() {
    connectCount++;
    if (!connectCalled.isCompleted) {
      connectCalled.complete();
    }
    if (throwOnConnect) {
      throw StateError('unexpected websocket connection');
    }
  }

  @override
  void disconnect() => disconnectCount++;
}

class TestDriftBackupNotifier extends BackupNotifier {
  TestDriftBackupNotifier() : super(MockForegroundUploadService(), MockBackgroundUploadService(), UploadSpeedManager());

  int stopCount = 0;
  int resumeCount = 0;
  Future<bool> Function()? canRestart;

  @override
  Future<void> resumeForegroundBackup(String userId, {required Future<bool> Function() canRestart}) async {
    resumeCount++;
    this.canRestart = canRestart;
  }

  @override
  void stopForegroundBackup({required String reason}) => stopCount++;
}

class MockBackgroundUploadSession extends Mock implements BackgroundUploadSession {}

class TestNotificationPermissionNotifier extends NotificationPermissionNotifier {
  @override
  Future<PermissionStatus> getNotificationPermission() async => state;
}

class TestGalleryPermissionNotifier extends GalleryPermissionNotifier {
  TestGalleryPermissionNotifier() : super(DevicePermissionService(MockPermissionRepository()));

  @override
  Future<DevicePermissionStatus> getGalleryPermissionStatus() async => state;
}

void main() {
  late LogService logService;
  late Completer<ServerVersion?> serverVersion;
  late MockServerInfoService serverInfoService;
  late MockBackgroundWorkerLockService lockService;
  late MockBackgroundWorkerFgService fgService;
  late MockBackgroundSyncManager backgroundSync;
  late MockBackgroundUploadSession session;
  late TestDriftBackupNotifier backup;
  late ProviderContainer container;
  late TestWebsocketNotifier websocket;
  late AppLifeCycleNotifier lifeCycle;
  late int serverVersionCount;
  late int memoryLaneBuilds;
  late AppConfig appConfig;

  setUpAll(() async {
    final logRepository = MockLogRepository();
    final settingsRepository = MockSettingsRepository();
    registerFallbackValue(FakeLogMessage());
    when(() => logRepository.truncate(limit: any(named: 'limit'))).thenAnswer((_) async {});
    when(() => logRepository.insert(any())).thenAnswer((_) async => true);
    when(() => settingsRepository.appConfig).thenReturn(const AppConfig(logLevel: LogLevel.info));
    logService = await LogService.init(
      logRepository: logRepository,
      settingsRepository: settingsRepository,
      storeService: MockStoreService(),
      shouldBuffer: false,
    );
  });

  tearDownAll(() => logService.dispose());

  setUp(() {
    serverVersion = Completer<ServerVersion?>();
    serverInfoService = MockServerInfoService();
    lockService = MockBackgroundWorkerLockService();
    fgService = MockBackgroundWorkerFgService();
    backgroundSync = MockBackgroundSyncManager();
    session = MockBackgroundUploadSession();
    backup = TestDriftBackupNotifier();
    serverVersionCount = 0;
    memoryLaneBuilds = 0;
    appConfig = defaultConfig;
    when(() => session.begin()).thenAnswer((_) async => false);
    when(() => session.end()).thenAnswer((_) async {});

    when(() => serverInfoService.getServerVersion()).thenAnswer((_) {
      serverVersionCount++;
      return serverVersionCount == 1 ? serverVersion.future : Future<ServerVersion?>.value();
    });
    when(() => lockService.lock()).thenAnswer((_) async {});
    when(() => lockService.unlock()).thenAnswer((_) async {});
    when(() => fgService.wasLaunchedInBackground()).thenAnswer((_) async => false);
    when(() => backgroundSync.cancelResumeSyncs()).thenAnswer((_) async {});
    when(() => backgroundSync.syncLocal(full: any(named: 'full'))).thenAnswer((_) async {});
    when(() => backgroundSync.syncRemote()).thenAnswer((_) async => true);
    when(() => backgroundSync.hashAssets()).thenAnswer((_) async {});

    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(TestAuthNotifier.new),
        serverInfoProvider.overrideWith((_) => ServerInfoNotifier(serverInfoService)),
        websocketProvider.overrideWith((ref) {
          return websocket = TestWebsocketNotifier(ref);
        }),
        backupProvider.overrideWith((_) => backup),
        backgroundUploadSessionProvider.overrideWithValue(session),
        backgroundWorkerLockServiceProvider.overrideWithValue(lockService),
        backgroundWorkerFgServiceProvider.overrideWithValue(fgService),
        backgroundSyncProvider.overrideWithValue(backgroundSync),
        appConfigProvider.overrideWith((_) => appConfig),
        notificationPermissionProvider.overrideWith((_) => TestNotificationPermissionNotifier()),
        galleryPermissionNotifier.overrideWith((_) => TestGalleryPermissionNotifier()),
        memoryLaneProvider.overrideWith((_) {
          memoryLaneBuilds++;
          return const [];
        }),
      ],
    );
    lifeCycle = container.read(appStateProvider.notifier);
    container.read(websocketProvider);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    container.dispose();
  });

  Future<void> startResume() async {
    await lifeCycle.handleAppPause();
    unawaited(lifeCycle.handleAppResume());
    await untilCalled(() => serverInfoService.getServerVersion());
  }

  Future<void> releaseResume() async {
    serverVersion.complete();
    await Future<void>.delayed(Duration.zero);
  }

  test('pause during resume does not reconnect websocket', () async {
    await startResume();
    await lifeCycle.handleAppPause();
    await releaseResume();

    expect(lifeCycle.state, AppLifeCycleEnum.paused);
    expect(serverVersionCount, 1);
    expect(websocket.disconnectCount, 2);
    expect(websocket.connectCount, 0);
  });

  test('inactive resume retries when the app resumes again', () async {
    await startResume();
    lifeCycle.handleAppInactivity();
    await releaseResume();

    unawaited(lifeCycle.handleAppResume());
    await websocket.connectCalled.future;

    expect(lifeCycle.state, AppLifeCycleEnum.resumed);
    expect(serverVersionCount, 2);
    expect(websocket.disconnectCount, 1);
    expect(websocket.connectCount, 1);
  });

  test('pause after an inactive abort resumes once', () async {
    await startResume();
    lifeCycle.handleAppInactivity();
    await releaseResume();
    await lifeCycle.handleAppPause();

    unawaited(lifeCycle.handleAppResume());
    await websocket.connectCalled.future;
    unawaited(lifeCycle.handleAppResume());
    await Future<void>.delayed(Duration.zero);

    expect(lifeCycle.state, AppLifeCycleEnum.resumed);
    expect(serverVersionCount, 2);
    expect(websocket.disconnectCount, 2);
    expect(websocket.connectCount, 1);
  });

  test('resume re-queries the memory lane', () async {
    container.listen(memoryLaneProvider, (_, _) {});
    expect(memoryLaneBuilds, 1);

    await lifeCycle.handleAppPause();
    websocket.throwOnConnect = false;
    serverVersion.complete();
    await lifeCycle.handleAppResume();
    await Future<void>.delayed(Duration.zero);

    expect(memoryLaneBuilds, 2);
  });

  test('first resume runs when the app was launched in the background', () async {
    when(() => fgService.wasLaunchedInBackground()).thenAnswer((_) async => true);
    websocket.throwOnConnect = false;
    serverVersion.complete();
    await lifeCycle.handleAppResume();

    expect(lifeCycle.state, AppLifeCycleEnum.resumed);
    expect(serverVersionCount, 1);
    expect(websocket.connectCount, 1);
    verify(() => backgroundSync.syncLocal(full: true)).called(1);

    await lifeCycle.handleAppPause();
    await lifeCycle.handleAppResume();

    verify(() => backgroundSync.syncLocal(full: false)).called(1);
  });

  test('first resume runs when the splash requested a full resume', () async {
    websocket.throwOnConnect = false;
    serverVersion.complete();
    lifeCycle.requestFullResume();
    await lifeCycle.handleAppResume();

    expect(serverVersionCount, 1);
    expect(websocket.connectCount, 1);
    verify(() => backgroundSync.syncLocal(full: true)).called(1);
  });

  test('a background launch does not resume twice without a pause', () async {
    when(() => fgService.wasLaunchedInBackground()).thenAnswer((_) async => true);
    websocket.throwOnConnect = false;
    serverVersion.complete();
    await lifeCycle.handleAppResume();
    await lifeCycle.handleAppResume();

    expect(serverVersionCount, 1);
    expect(websocket.connectCount, 1);
    verify(() => backgroundSync.syncLocal(full: true)).called(1);
  });

  test('pause before the first sync keeps the full sync for the next resume', () async {
    when(() => fgService.wasLaunchedInBackground()).thenAnswer((_) async => true);
    websocket.throwOnConnect = false;
    unawaited(lifeCycle.handleAppResume());
    await untilCalled(() => serverInfoService.getServerVersion());
    await lifeCycle.handleAppPause();
    await releaseResume();

    await lifeCycle.handleAppResume();

    verify(() => backgroundSync.syncLocal(full: true)).called(1);
  });

  test('leaving while the app still starts leaves the background worker unlocked', () async {
    final launchedInBackground = Completer<bool>();
    when(() => fgService.wasLaunchedInBackground()).thenAnswer((_) => launchedInBackground.future);
    websocket.throwOnConnect = false;

    final firstResume = lifeCycle.handleAppResume();
    await lifeCycle.handleAppPause();
    launchedInBackground.complete(false);
    await firstResume;
    await pumpEventQueue();

    verify(() => lockService.unlock()).called(1);
    verifyNever(() => lockService.lock());

    serverVersion.complete();
    await lifeCycle.handleAppResume();

    verify(() => lockService.lock()).called(1);
    verify(() => backgroundSync.syncLocal(full: any(named: 'full'))).called(1);
  });

  test('first resume is skipped on a normal launch', () async {
    await lifeCycle.handleAppResume();

    expect(lifeCycle.state, AppLifeCycleEnum.resumed);
    expect(serverVersionCount, 0);
    expect(websocket.connectCount, 0);
  });

  group('when the app is inactive as the sync finishes', () {
    late Drift db;
    late Completer<bool> remoteSync;
    late Future<void> resume;

    setUp(() async {
      db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
      await StoreService.init(storeRepository: StoreRepository(db));
      await Store.put(StoreKey.currentUser, UserStub.admin);
      addTearDown(db.close);
      appConfig = defaultConfig.copyWith(backup: defaultConfig.backup.copyWith(enabled: true, syncAlbums: true));
      websocket.throwOnConnect = false;
      remoteSync = Completer<bool>();
      when(() => backgroundSync.syncRemote()).thenAnswer((_) => remoteSync.future);
      when(() => backgroundSync.syncCloudIds()).thenAnswer((_) async {});
      when(() => backgroundSync.syncLinkedAlbum()).thenAnswer((_) async {});
      serverVersion.complete();
    });

    Future<void> resumeUntilRemoteSync() async {
      await lifeCycle.handleAppPause();
      resume = lifeCycle.handleAppResume();
      await untilCalled(() => backgroundSync.syncRemote());
    }

    test('hashing and backup run on Android', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await resumeUntilRemoteSync();

      lifeCycle.handleAppInactivity();
      remoteSync.complete(true);
      await resume;

      verify(() => backgroundSync.hashAssets()).called(1);
      verify(() => backgroundSync.syncLinkedAlbum()).called(1);
      expect(backup.resumeCount, 2);
    });

    test('backup waits on iOS until the app is active again', () async {
      await resumeUntilRemoteSync();

      lifeCycle.handleAppInactivity();
      remoteSync.complete(true);
      await resume;

      verify(() => backgroundSync.hashAssets()).called(1);
      expect(backup.resumeCount, 0);

      await lifeCycle.handleAppResume();
      expect(backup.resumeCount, 1);

      lifeCycle.handleAppInactivity();
      await lifeCycle.handleAppResume();
      expect(backup.resumeCount, 1);
    });

    test('a waiting backup is dropped on iOS when the app is paused', () async {
      await resumeUntilRemoteSync();
      lifeCycle.handleAppInactivity();
      remoteSync.complete(true);
      await resume;
      await lifeCycle.handleAppPause();

      when(() => backgroundSync.syncRemote()).thenAnswer((_) async => false);
      await lifeCycle.handleAppResume();

      expect(backup.resumeCount, 0);
    });

    test('hashing runs when the sync fails', () async {
      await resumeUntilRemoteSync();

      lifeCycle.handleAppInactivity();
      remoteSync.complete(false);
      await resume;

      verify(() => backgroundSync.hashAssets()).called(1);
      expect(backup.resumeCount, 0);
    });

    test('nothing runs when the app was left', () async {
      await resumeUntilRemoteSync();

      await lifeCycle.handleAppPause();
      remoteSync.complete(true);
      await resume;

      verifyNever(() => backgroundSync.hashAssets());
      verifyNever(() => backgroundSync.syncLinkedAlbum());
      expect(backup.resumeCount, 0);
    });
  });

  test('backup starts before the hashing is done and once more after it', () async {
    final db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    addTearDown(db.close);
    await StoreService.init(storeRepository: StoreRepository(db));
    await Store.put(StoreKey.currentUser, UserStub.admin);
    appConfig = defaultConfig.copyWith(backup: defaultConfig.backup.copyWith(enabled: true));
    websocket.throwOnConnect = false;
    serverVersion.complete();
    final hashing = Completer<void>();
    when(() => backgroundSync.hashAssets()).thenAnswer((_) => hashing.future);
    when(() => backgroundSync.syncCloudIds()).thenAnswer((_) async {});

    await lifeCycle.handleAppPause();
    final resume = lifeCycle.handleAppResume();
    await untilCalled(() => backgroundSync.hashAssets());
    await pumpEventQueue();
    expect(backup.resumeCount, 1);

    hashing.complete();
    await resume;
    expect(backup.resumeCount, 2);
  });

  group('on Android', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      websocket.throwOnConnect = false;
    });

    test('pausing during an upload keeps the backup running and the worker locked out', () async {
      when(() => session.begin()).thenAnswer((_) async => true);

      await lifeCycle.handleAppPause();

      expect(backup.stopCount, 0);
      expect(websocket.disconnectCount, 1);
      verifyNever(() => lockService.unlock());
    });

    test('pausing without an upload stops the backup and unlocks the worker', () async {
      await lifeCycle.handleAppPause();

      expect(backup.stopCount, 1);
      expect(websocket.disconnectCount, 1);
      verify(() => lockService.unlock()).called(1);
    });

    test('coming back locks out the background worker before the server answers', () async {
      await startResume();

      expect(serverVersion.isCompleted, isFalse);
      verify(() => lockService.lock()).called(1);
      serverVersion.complete();
    });

    test('leaving again before the server answers unlocks the background worker', () async {
      await startResume();
      clearInteractions(lockService);

      await lifeCycle.handleAppPause();
      await releaseResume();

      verify(() => lockService.unlock()).called(1);
      verifyNever(() => lockService.lock());
    });

    test('coming back ends the background session', () async {
      serverVersion.complete();
      await lifeCycle.handleAppPause();
      verifyNever(() => session.end());

      await lifeCycle.handleAppResume();

      verify(() => session.end()).called(1);
    });

    test('coming back while the service is starting abandons the pause', () async {
      final starting = Completer<bool>();
      when(() => session.begin()).thenAnswer((_) => starting.future);
      serverVersion.complete();

      final pause = lifeCycle.handleAppPause();
      final resume = lifeCycle.handleAppResume();
      starting.complete(true);
      await Future.wait([pause, resume]);

      expect(websocket.connectCount, 1);
      expect(websocket.disconnectCount, 0);
    });

    group('after the running backup finished', () {
      late Drift db;

      setUp(() async {
        db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
        await StoreService.init(storeRepository: StoreRepository(db));
        await Store.put(StoreKey.currentUser, UserStub.admin);
        addTearDown(db.close);
        appConfig = defaultConfig.copyWith(backup: defaultConfig.backup.copyWith(enabled: true));
        serverVersion.complete();
        await lifeCycle.handleAppPause();
        await lifeCycle.handleAppResume();
      });

      test('a new backup may start while the notification shade is open', () async {
        lifeCycle.handleAppInactivity();

        expect(await backup.canRestart!(), isTrue);
      });

      test('no new backup starts once the app was left again', () async {
        await lifeCycle.handleAppPause();

        expect(await backup.canRestart!(), isFalse);
      });

      test('a failed sync is made up for as soon as the app is active again', () async {
        when(() => backgroundSync.syncRemote()).thenAnswer((_) async => false);
        expect(await backup.canRestart!(), isFalse);
        when(() => backgroundSync.syncRemote()).thenAnswer((_) async => true);
        backup.canRestart = null;

        lifeCycle.handleAppInactivity();
        await lifeCycle.handleAppResume();

        expect(backup.canRestart, isNotNull);
      });
    });

    test('an old resume that ends late does not break a newer one', () async {
      when(() => session.begin()).thenAnswer((_) async => true);
      serverVersion.complete();
      final firstSync = Completer<bool>();
      when(() => backgroundSync.syncRemote()).thenAnswer((_) => firstSync.future);
      await lifeCycle.handleAppPause();
      final firstResume = lifeCycle.handleAppResume();
      await untilCalled(() => backgroundSync.syncRemote());

      await lifeCycle.handleAppPause();
      final secondResume = lifeCycle.handleAppResume();
      await lifeCycle.handleAppPause();
      await secondResume;
      firstSync.complete(false);

      await expectLater(firstResume, completes);
    });
  });
}
