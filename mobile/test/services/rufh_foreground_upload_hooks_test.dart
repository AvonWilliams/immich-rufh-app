import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../api.mocks.dart';
import '../fixtures/asset.stub.dart';
import '../infrastructure/repository.mock.dart';
import '../mocks/asset_entity.mock.dart';
import '../repository.mocks.dart';
import '../service.mocks.dart';

class _FakeRouter extends RufhUploadRouter {
  _FakeRouter(this.results, RufhDrift db) : super(uploads: db.rufhUploadRepository);

  final List<UploadResult> results;
  final List<String> calls = [];
  int _index = 0;

  @override
  Future<UploadResult> upload({
    required File file,
    required String originalFileName,
    required RufhUploadInfo info,
    required Completer<void>? cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
    required String logContext,
    required StockUpload stock,
  }) async {
    calls.add('$logContext:${info.reservationKey}');
    return results[_index++];
  }
}

class _BlockingRouter extends RufhUploadRouter {
  _BlockingRouter(RufhDrift db, this.onToken) : super(uploads: db.rufhUploadRepository);

  final void Function(Completer<void>? token) onToken;
  int calls = 0;

  @override
  Future<UploadResult> upload({
    required File file,
    required String originalFileName,
    required RufhUploadInfo info,
    required Completer<void>? cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
    required String logContext,
    required StockUpload stock,
  }) async {
    calls += 1;
    onToken(cancelToken);
    if (cancelToken != null && !cancelToken.isCompleted) {
      await cancelToken.future;
    }
    return UploadResult.cancelled();
  }
}

class _ItemRouter extends RufhUploadRouter {
  _ItemRouter(RufhDrift db) : super(uploads: db.rufhUploadRepository);

  final Map<String, Completer<UploadResult>> results = {};
  final Map<String, Completer<void>?> tokens = {};
  final Map<String, void Function(int bytes, int totalBytes)?> progress = {};
  void Function(Completer<void>? cancelToken)? onUpload;

  @override
  Future<UploadResult> upload({
    required File file,
    required String originalFileName,
    required RufhUploadInfo info,
    required Completer<void>? cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
    required String logContext,
    required StockUpload stock,
  }) async {
    final id = info.deviceAssetId;
    final result = results[id] = Completer<UploadResult>();
    tokens[id] = cancelToken;
    onUpload?.call(cancelToken);
    progress[id] = onProgress;
    unawaited(
      cancelToken?.future.then((_) {
        if (!result.isCompleted) {
          result.complete(UploadResult.cancelled());
        }
      }),
    );
    return result.future;
  }
}

void main() {
  late MockUploadRepository mockUploadRepository;
  late MockStorageRepository mockStorageRepository;
  late MockBackupRepository mockBackupRepository;
  late MockConnectivityApi mockConnectivityApi;
  late MockAssetMediaRepository mockAssetMediaRepository;
  late MockAssetService mockAssetService;
  late Drift db;
  late RufhDrift rufhDb;
  late MockAssetEntity mockEntity;
  late File stillFile;
  late File videoFile;
  late Directory tempDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async => 'test',
    );
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db));
    await SettingsRepository.ensureInitialized(db);
    await Store.put(StoreKey.serverEndpoint, 'http://demo.immich.app');
    registerFallbackValue(File('file'));
    registerFallbackValue(<String, String>{});
    registerFallbackValue(LocalAssetStub.image1);
  });

  setUp(() {
    mockUploadRepository = MockUploadRepository();
    mockStorageRepository = MockStorageRepository();
    mockBackupRepository = MockBackupRepository();
    mockConnectivityApi = MockConnectivityApi();
    mockAssetMediaRepository = MockAssetMediaRepository();
    mockAssetService = MockAssetService();
    mockEntity = MockAssetEntity();
    rufhDb = RufhDrift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    tempDir = Directory.systemTemp.createTempSync('rufh_fg_hooks_test');
    stillFile = File('${tempDir.path}/still.heic');
    videoFile = File('${tempDir.path}/motion.mov');
    stillFile.writeAsBytesSync([1, 2, 3]);
    videoFile.writeAsBytesSync([4, 5, 6]);
    when(() => mockEntity.isLivePhoto).thenReturn(true);
    when(() => mockStorageRepository.clearCache()).thenAnswer((_) async {});
    when(() => mockStorageRepository.getAssetEntityForAsset(any())).thenAnswer((_) async => mockEntity);
    when(() => mockStorageRepository.isAssetAvailableLocally(any())).thenAnswer((_) async => true);
    when(() => mockStorageRepository.getFileForAsset(any())).thenAnswer((_) async => stillFile);
    when(() => mockStorageRepository.getMotionFileForAsset(any())).thenAnswer((_) async => videoFile);
    when(() => mockAssetMediaRepository.getOriginalFilename(any())).thenAnswer((_) async => 'live.heic');
    when(() => mockBackupRepository.markIfUnsupported(any(), any())).thenAnswer((_) async => false);
    when(() => mockAssetService.getLocalAsset(any())).thenAnswer((_) async => null);
    when(() => mockAssetService.stackEditedUpload(any(), any(), any())).thenAnswer((_) async {});
  });

  tearDown(() async {
    await rufhDb.close();
    tempDir.deleteSync(recursive: true);
  });

  test('Live Photo motion deferral defers the whole pair and reports deferred', () async {
    final router = _FakeRouter([UploadResult.deferred(reason: 'stalled')], rufhDb);
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final errors = <String>[];
    final deferred = <String>[];
    final successes = <String>[];

    await sut.uploadSingleAsset(
      LocalAssetStub.image1,
      null,
      callbacks: UploadCallbacks(
        onSuccess: (_, remote) => successes.add(remote),
        onError: (_, message) => errors.add(message),
        onDeferred: (id) => deferred.add(id),
      ),
    );

    expect(router.calls, hasLength(1));
    expect(router.calls.single, contains('livePhotoVideo'));
    expect(errors, isEmpty);
    expect(successes, isEmpty);
    expect(deferred, [LocalAssetStub.image1.localId]);
  });

  test('Live Photo motion cancel aborts the run without uploading the still', () async {
    final router = _FakeRouter([UploadResult.cancelled()], rufhDb);
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final errors = <String>[];
    await sut.uploadSingleAsset(
      LocalAssetStub.image1,
      null,
      callbacks: UploadCallbacks(onError: (_, message) => errors.add(message)),
    );

    expect(router.calls, hasLength(1));
    expect(errors, isEmpty);
  });

  test('Live Photo motion quota error stops the run and reports quota', () async {
    final router = _FakeRouter([
      UploadResult.error(errorMessage: 'Quota has been exceeded!', isQuotaExceeded: true),
    ], rufhDb);
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final errors = <String>[];
    await sut.uploadSingleAsset(
      LocalAssetStub.image1,
      null,
      callbacks: UploadCallbacks(onError: (_, message) => errors.add(message)),
    );

    expect(router.calls, hasLength(1));
    expect(errors, ['Quota has been exceeded!']);
  });

  test('Live Photo motion error reports error and does not upload unlinked still', () async {
    final router = _FakeRouter([UploadResult.error(errorMessage: 'motion failed')], rufhDb);
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final errors = <String>[];
    await sut.uploadSingleAsset(
      LocalAssetStub.image1,
      null,
      callbacks: UploadCallbacks(onError: (_, message) => errors.add(message)),
    );

    expect(router.calls, hasLength(1));
    expect(errors, ['motion failed']);
  });

  test('Live Photo with missing motion file reports error and does not upload the still', () async {
    when(() => mockStorageRepository.getMotionFileForAsset(any())).thenAnswer((_) async => null);
    final router = _FakeRouter([UploadResult.success(remoteAssetId: 'still-should-not-run')], rufhDb);
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final errors = <String>[];
    await sut.uploadSingleAsset(
      LocalAssetStub.image1,
      null,
      callbacks: UploadCallbacks(onError: (_, message) => errors.add(message)),
    );

    expect(router.calls, isEmpty);
    expect(errors, hasLength(1));
    expect(errors.single, isNotEmpty);
    verifyZeroInteractions(mockUploadRepository);
  });

  test('Live Photo success uploads motion then linked still', () async {
    final router = _FakeRouter([
      UploadResult.success(remoteAssetId: 'motion-1'),
      UploadResult.success(remoteAssetId: 'still-1'),
    ], rufhDb);
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final successes = <String>[];
    await sut.uploadSingleAsset(
      LocalAssetStub.image1,
      null,
      callbacks: UploadCallbacks(onSuccess: (_, remote) => successes.add(remote)),
    );

    expect(router.calls, hasLength(2));
    expect(router.calls[0], contains('livePhotoVideo'));
    expect(router.calls[1], isNot(contains('livePhotoVideo')));
    expect(successes, ['still-1']);
  });

  test('share-intent deferred result surfaces onError', () async {
    final router = _FakeRouter([UploadResult.deferred(reason: 'stalled')], rufhDb);
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final errors = <String>[];
    final successes = <String>[];
    final shared = File('${tempDir.path}/shared.jpg')..writeAsBytesSync([1, 2, 3]);

    await sut.uploadShareIntent(
      [shared],
      cancelToken: null,
      onSuccess: (_, remote) => successes.add(remote),
      onError: (_, message) => errors.add(message),
    );

    expect(router.calls, hasLength(1));
    expect(successes, isEmpty);
    expect(errors, ['stalled']);
  });

  test('cancel completes the active caller cancel token', () async {
    final started = Completer<Completer<void>?>();
    final router = _BlockingRouter(rufhDb, (token) {
      if (!started.isCompleted) {
        started.complete(token);
      }
    });
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final token = Completer<void>();
    final run = sut.uploadManual([LocalAssetStub.image1], cancelToken: token, callbacks: const UploadCallbacks());
    final activeToken = await started.future.timeout(const Duration(seconds: 5));
    expect(activeToken, isNotNull);
    expect(activeToken!.isCompleted, isFalse);

    sut.cancel();

    expect(activeToken.isCompleted, isTrue);
    await run.timeout(const Duration(seconds: 5));
  });

  test('cancel completes an internal token when the run has no caller token', () async {
    final started = Completer<Completer<void>?>();
    final router = _BlockingRouter(rufhDb, (token) {
      if (!started.isCompleted) {
        started.complete(token);
      }
    });
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final run = sut.uploadManual([LocalAssetStub.image1], callbacks: const UploadCallbacks());
    final activeToken = await started.future.timeout(const Duration(seconds: 5));
    expect(activeToken, isNotNull);
    expect(activeToken!.isCompleted, isFalse);

    sut.cancel();

    expect(activeToken.isCompleted, isTrue);
    await run.timeout(const Duration(seconds: 5));
  });

  test('does not clear cache while another upload run is active', () async {
    var clearCalls = 0;
    when(() => mockStorageRepository.clearCache()).thenAnswer((_) async => clearCalls += 1);
    final tokens = <Completer<void>?>[];
    final router = _BlockingRouter(rufhDb, tokens.add);
    final sut = ForegroundUploadService(
      mockUploadRepository,
      mockStorageRepository,
      mockBackupRepository,
      mockConnectivityApi,
      mockAssetMediaRepository,
      mockAssetService,
      rufhRouter: router,
    );
    final first = sut.uploadManual(
      [LocalAssetStub.image1],
      cancelToken: Completer<void>(),
      callbacks: const UploadCallbacks(),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final second = sut.uploadManual(
      [LocalAssetStub.image1],
      cancelToken: Completer<void>(),
      callbacks: const UploadCallbacks(),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(clearCalls, 1);

    sut.cancel();
    await Future.wait([first, second]).timeout(const Duration(seconds: 5));
  });

  group('activity', () {
    late _ItemRouter router;
    late ForegroundUploadService sut;

    final assets = [for (var i = 1; i <= 4; i++) LocalAssetStub.image1.copyWith(id: 'asset-$i')];

    setUp(() {
      when(() => mockEntity.isLivePhoto).thenReturn(false);
      router = _ItemRouter(rufhDb);
      sut = ForegroundUploadService(
        mockUploadRepository,
        mockStorageRepository,
        mockBackupRepository,
        mockConnectivityApi,
        mockAssetMediaRepository,
        mockAssetService,
        rufhRouter: router,
      );
    });

    void succeed(String id) => router.results[id]!.complete(UploadResult.success(remoteAssetId: 'remote-$id'));

    test('reports overall progress while uploads run and nothing once they end', () async {
      expect(sut.activity.value, isNull);

      final run = sut.uploadManual(assets);
      await pumpEventQueue();
      expect(sut.activity.value, (total: 4, finished: 0, progress: 0.0));

      router.progress['asset-1']!(50, 100);
      expect(sut.activity.value, (total: 4, finished: 0, progress: 0.125));

      succeed('asset-1');
      await pumpEventQueue();
      expect(sut.activity.value, (total: 4, finished: 1, progress: 0.25));

      succeed('asset-2');
      succeed('asset-3');
      await pumpEventQueue();
      succeed('asset-4');
      await run.timeout(const Duration(seconds: 5));
      expect(sut.activity.value, isNull);
    });

    test('completing the caller token stops every upload', () async {
      final token = Completer<void>();
      final run = sut.uploadManual(assets, cancelToken: token);
      await pumpEventQueue();

      token.complete();
      await run.timeout(const Duration(seconds: 5));

      expect(router.tokens.values.every((token) => token!.isCompleted), isTrue);
      expect(router.tokens.keys, ['asset-1', 'asset-2', 'asset-3']);
      expect(sut.activity.value, isNull);
    });

    test('adds up uploads that run side by side', () async {
      final first = sut.uploadManual([assets[0]]);
      final second = sut.uploadManual([assets[1], assets[2]]);
      await pumpEventQueue();
      expect(sut.activity.value, (total: 3, finished: 0, progress: 0.0));

      succeed('asset-1');
      await first.timeout(const Duration(seconds: 5));
      expect(sut.activity.value, (total: 2, finished: 0, progress: 0.0));

      succeed('asset-2');
      succeed('asset-3');
      await second.timeout(const Duration(seconds: 5));
      expect(sut.activity.value, isNull);
    });

    test('counts shared files', () async {
      final shared = File('${tempDir.path}/shared.jpg')..writeAsBytesSync([1, 2, 3]);
      final run = sut.uploadShareIntent([shared]);
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(sut.activity.value, (total: 1, finished: 0, progress: 0.0));

      succeed(router.results.keys.single);
      await run.timeout(const Duration(seconds: 5));
      expect(sut.activity.value, isNull);
    });

    test('sends a file that was shared twice only once', () async {
      final shared = File('${tempDir.path}/shared.jpg')..writeAsBytesSync([1, 2, 3]);
      final sentTokens = <Completer<void>?>[];
      router.onUpload = sentTokens.add;
      final succeeded = <String>[];

      final run = sut.uploadShareIntent([shared, File(shared.path)], onSuccess: (id, _) => succeeded.add(id));
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(sentTokens, hasLength(1));
      succeed(router.results.keys.single);
      await run.timeout(const Duration(seconds: 5));
      expect(succeeded, hasLength(1));
    });

    test('stopWifiOnlyUploads defers backup items but keeps manual uploads going', () async {
      when(() => mockBackupRepository.getCandidates(any())).thenAnswer((_) async => [assets[0], assets[1]]);
      when(() => mockConnectivityApi.getCapabilities()).thenAnswer((_) async => [NetworkCapability.unmetered]);
      final deferred = <String>[];
      final backup = sut.uploadCandidates(
        'user-1',
        Completer<void>(),
        callbacks: UploadCallbacks(onDeferred: deferred.add),
      );
      final manual = sut.uploadManual([assets[2]]);
      await pumpEventQueue();
      expect(router.tokens.keys, unorderedEquals(['asset-1', 'asset-2', 'asset-3']));

      sut.stopWifiOnlyUploads();

      await backup.timeout(const Duration(seconds: 5));
      expect(deferred, unorderedEquals(['asset-1', 'asset-2']));
      expect(router.tokens['asset-3']!.isCompleted, isFalse);
      expect(sut.activity.value, (total: 1, finished: 0, progress: 0.0));

      succeed('asset-3');
      await manual.timeout(const Duration(seconds: 5));
    });
  });
}
