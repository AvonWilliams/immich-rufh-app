import 'dart:async';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/data/data_controller.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/domain/services/hash.service.dart';
import 'package:immich_mobile/domain/services/local_sync.service.dart';
import 'package:immich_mobile/domain/services/sync_linked_album.service.dart';
import 'package:immich_mobile/domain/services/sync_stream.service.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/upload.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/services/background_upload.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../fixtures/user.stub.dart';
import '../../service.mocks.dart';

class MockDataController extends Mock implements DataController {}

class MockLocalSyncService extends Mock implements LocalSyncService {}

class MockSyncStreamService extends Mock implements SyncStreamService {}

class MockHashService extends Mock implements HashService {}

class MockSyncLinkedAlbumService extends Mock implements SyncLinkedAlbumService {}

class FakeRufhUploadRouter extends Fake implements RufhUploadRouter {
  @override
  RufhUploadMode mode = RufhUploadMode.resumableV4;

  @override
  final ValueNotifier<int> activeHashes = ValueNotifier(0);
}

void main() {
  late BackgroundWorkerBgService sut;
  late BackgroundWorkerBgService Function() createWorker;
  late FakeRufhUploadRouter router;
  late MockSyncStreamService mockRemoteSyncService;
  late MockBackgroundUploadService mockBackgroundUploadService;
  late MockForegroundUploadService mockForegroundUploadService;
  late MockSyncLinkedAlbumService mockSyncLinkedAlbumService;
  late int albumSteps;
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    registerFallbackValue(Completer<void>());
    registerFallbackValue(const UploadCallbacks());

    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await SettingsRepository.ensureInitialized(db);
    await SettingsRepository.instance.write(SettingsKey.backupEnabled, true);
    await SettingsRepository.instance.write(SettingsKey.backupSyncAlbums, true);
  });

  tearDownAll(() async {
    debugDefaultTargetPlatformOverride = null;
    await db.close();
  });

  setUp(() {
    final mockLocalSyncService = MockLocalSyncService();
    final mockHashService = MockHashService();
    final mockUserService = MockUserService();
    mockRemoteSyncService = MockSyncStreamService();
    mockBackgroundUploadService = MockBackgroundUploadService();
    mockForegroundUploadService = MockForegroundUploadService();
    mockSyncLinkedAlbumService = MockSyncLinkedAlbumService();
    router = FakeRufhUploadRouter();
    final mockNativeSyncApi = MockNativeSyncApi();

    when(() => mockNativeSyncApi.cancelHashing()).thenAnswer((_) async {});
    when(() => mockLocalSyncService.sync()).thenAnswer((_) async {});
    when(() => mockHashService.hashAssets()).thenAnswer((_) async {});
    when(() => mockUserService.tryGetMyUser()).thenReturn(UserStub.admin);
    when(() => mockUserService.watchMyUser()).thenAnswer((_) => const Stream.empty());
    when(() => mockBackgroundUploadService.getActiveTasks(kBackupGroup)).thenAnswer((_) async => []);
    when(() => mockBackgroundUploadService.uploadBackupCandidates(any())).thenAnswer((_) async {});
    when(() => mockBackgroundUploadService.resume()).thenAnswer((_) async {});
    albumSteps = 0;
    when(
      () => mockSyncLinkedAlbumService.syncLinkedAlbums(any(), cancellation: any(named: 'cancellation')),
    ).thenAnswer((_) async => albumSteps += 1);

    createWorker = () => BackgroundWorkerBgService(
      dataController: MockDataController(),
      apiService: MockApiService(),
      overrides: [
        localSyncServiceProvider.overrideWithValue(mockLocalSyncService),
        syncStreamServiceProvider.overrideWithValue(mockRemoteSyncService),
        hashServiceProvider.overrideWithValue(mockHashService),
        currentUserProvider.overrideWith((ref) => CurrentUserProvider(mockUserService)),
        foregroundUploadServiceProvider.overrideWithValue(mockForegroundUploadService),
        rufhUploadRouterProvider.overrideWithValue(router),
        nativeSyncApiProvider.overrideWithValue(mockNativeSyncApi),
        backgroundUploadServiceProvider.overrideWithValue(mockBackgroundUploadService),
        syncLinkedAlbumServiceProvider.overrideWithValue(mockSyncLinkedAlbumService),
      ],
    );
    sut = createWorker();
  });

  group('onAndroidUpload', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) async => true);
    });

    tearDown(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);

    void stubUploads(Future<void> Function(UploadCallbacks callbacks) uploads) {
      when(
        () => mockForegroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          useSequentialUpload: true,
        ),
      ).thenAnswer((invocation) => uploads(invocation.namedArguments[#callbacks] as UploadCallbacks));
    }

    test('syncs again and adds the uploads to their albums when the run ends', () async {
      stubUploads((callbacks) async => callbacks.onSuccess?.call('local-1', 'remote-1'));

      await sut.onAndroidUpload(20);

      verify(() => mockRemoteSyncService.sync()).called(2);
      expect(albumSteps, 1);
    });

    test('adds earlier uploads to their albums when nothing was uploaded', () async {
      stubUploads((_) async {});

      await sut.onAndroidUpload(20);

      expect(albumSteps, 1);
    });

    test('adds the uploads to their albums every 10 uploads', () {
      fakeAsync((async) {
        stubUploads((callbacks) async {
          for (var i = 0; i < 10; i++) {
            callbacks.onSuccess?.call('local-$i', 'remote-$i');
          }
          await Future<void>.delayed(const Duration(minutes: 5));
        });

        unawaited(sut.onAndroidUpload(20));
        async.elapse(const Duration(seconds: 10));

        expect(albumSteps, 1);
      });
    });

    test('runs one album step at a time', () {
      fakeAsync((async) {
        final albumStep = Completer<void>();
        when(
          () => mockSyncLinkedAlbumService.syncLinkedAlbums(any(), cancellation: any(named: 'cancellation')),
        ).thenAnswer((_) {
          albumSteps += 1;
          return albumStep.future;
        });
        stubUploads((callbacks) async {
          for (var i = 0; i < 100; i++) {
            callbacks.onSuccess?.call('local-$i', 'remote-$i');
          }
        });

        unawaited(sut.onAndroidUpload(20));
        async.flushMicrotasks();
        expect(albumSteps, 1);

        albumStep.complete();
        async.flushMicrotasks();
        expect(albumSteps, 2);
      });
    });

    test('leaves the albums alone when the run times out', () {
      fakeAsync((async) {
        stubUploads((callbacks) async {
          callbacks.onSuccess?.call('local-1', 'remote-1');
          await Future<void>.delayed(const Duration(minutes: 20));
        });

        unawaited(sut.onAndroidUpload(20));
        async.elapse(const Duration(minutes: 21));

        expect(albumSteps, 0);
      });
    });

    group('on a slow connection', () {
      const kilobyte = 1024;
      const fileSize = 300 * 1024 * kilobyte;
      const largeFileSize = 8 * 1024 * 1024 * kilobyte;
      late bool? needsRetry;

      void run(FakeAsync async, Future<void> Function(UploadCallbacks callbacks, Completer<void> token) uploads) {
        needsRetry = null;
        sut = createWorker();
        when(
          () => mockForegroundUploadService.uploadCandidates(
            any(),
            any(),
            callbacks: any(named: 'callbacks'),
            useSequentialUpload: true,
          ),
        ).thenAnswer(
          (invocation) => uploads(
            invocation.namedArguments[#callbacks] as UploadCallbacks,
            invocation.positionalArguments[1] as Completer<void>,
          ),
        );
        unawaited(sut.onAndroidUpload(20).then((result) => needsRetry = result));
        async.flushMicrotasks();
      }

      Future<void> uploadAt(
        int bytesPerSecond,
        UploadCallbacks callbacks,
        Completer<void> token, {
        int offset = 0,
        String id = 'local-1',
        String filename = 'video.mp4',
      }) {
        var bytes = offset;
        callbacks.onProgress?.call(id, filename, bytes, fileSize);
        final ticker = Timer.periodic(const Duration(seconds: 1), (_) {
          bytes += bytesPerSecond;
          callbacks.onProgress?.call(id, filename, bytes, fileSize);
        });
        return token.future.whenComplete(ticker.cancel);
      }

      Future<void> hashFor(Duration duration) async {
        router.activeHashes.value += 1;
        await Future<void>.delayed(duration);
        router.activeHashes.value -= 1;
      }

      void sendAll(UploadCallbacks callbacks, int size, {String id = 'local-1', String filename = 'video.mp4'}) {
        callbacks.onProgress?.call(id, filename, 0, size);
        callbacks.onProgress?.call(id, filename, size, size);
      }

      test('ends the run and asks for a retry when nothing is sent', () {
        fakeAsync((async) {
          run(async, (_, token) => token.future);

          async.elapse(const Duration(seconds: 119));
          expect(needsRetry, isNull);

          async.elapse(const Duration(seconds: 2));
          expect(needsRetry, isTrue);
        });
      });

      test('ends the run when the upload only trickles', () {
        fakeAsync((async) {
          run(async, (callbacks, token) => uploadAt(16 * kilobyte, callbacks, token));

          async.elapse(const Duration(seconds: 121));

          expect(needsRetry, isTrue);
        });
      });

      test('does not count the part that was already on the server', () {
        fakeAsync((async) {
          run(async, (callbacks, token) => uploadAt(0, callbacks, token, offset: fileSize ~/ 2));

          async.elapse(const Duration(seconds: 121));

          expect(needsRetry, isTrue);
        });
      });

      test('ends the run when every upload is put off', () {
        fakeAsync((async) {
          run(async, (callbacks, token) {
            final ticker = Timer.periodic(const Duration(seconds: 45), (_) => callbacks.onDeferred?.call('local-1'));
            return token.future.whenComplete(ticker.cancel);
          });

          async.elapse(const Duration(seconds: 121));

          expect(needsRetry, isTrue);
        });
      });

      test('keeps a large upload going at a normal speed', () {
        fakeAsync((async) {
          run(async, (callbacks, token) => uploadAt(100 * kilobyte, callbacks, token));

          async.elapse(const Duration(minutes: 15));

          expect(needsRetry, isNull);
        });
      });

      test('keeps going while small files are finishing', () {
        fakeAsync((async) {
          run(async, (callbacks, token) {
            final ticker = Timer.periodic(
              const Duration(seconds: 90),
              (tick) => callbacks.onSuccess?.call('local-${tick.tick}', 'remote-${tick.tick}'),
            );
            return token.future.whenComplete(ticker.cancel);
          });

          async.elapse(const Duration(minutes: 9));

          expect(needsRetry, isNull);
        });
      });

      test('does not count the time the phone needs to check a large file', () {
        fakeAsync((async) {
          run(async, (callbacks, token) async {
            await hashFor(const Duration(minutes: 5));
            await uploadAt(100 * kilobyte, callbacks, token);
          });

          async.elapse(const Duration(minutes: 15));

          expect(needsRetry, isNull);
        });
      });

      test('continues with the time that was left after checking a file', () {
        fakeAsync((async) {
          run(async, (callbacks, token) async {
            await Future<void>.delayed(const Duration(seconds: 60));
            await hashFor(const Duration(minutes: 5));
            await uploadAt(16 * kilobyte, callbacks, token);
          });

          async.elapse(const Duration(seconds: 300 + 118));
          expect(needsRetry, isNull);

          async.elapse(const Duration(seconds: 4));
          expect(needsRetry, isTrue);
        });
      });

      test('ends the run when files are checked but none can be sent', () {
        fakeAsync((async) {
          run(async, (callbacks, token) async {
            while (!token.isCompleted) {
              await hashFor(const Duration(seconds: 5));
              await Future.any([token.future, Future<void>.delayed(const Duration(seconds: 40))]);
              callbacks.onDeferred?.call('local-1');
            }
          });

          async.elapse(const Duration(seconds: 130));
          expect(needsRetry, isNull);

          async.elapse(const Duration(seconds: 12));
          expect(needsRetry, isTrue);
        });
      });

      test('gives the server time to check a large file', () {
        fakeAsync((async) {
          run(async, (callbacks, token) {
            sendAll(callbacks, largeFileSize);
            return token.future;
          });

          async.elapse(const Duration(minutes: 10));
          expect(needsRetry, isNull);

          async.elapse(const Duration(minutes: 6));
          expect(needsRetry, isTrue);
        });
      });

      test('ends the run when a small photo gets no answer', () {
        fakeAsync((async) {
          run(async, (callbacks, token) {
            sendAll(callbacks, 5 * 1024 * kilobyte, filename: 'photo.jpg');
            return token.future;
          });

          async.elapse(const Duration(seconds: 122));

          expect(needsRetry, isTrue);
        });
      });

      test('does not keep the extra time when the end of a large file is sent again', () {
        fakeAsync((async) {
          run(async, (callbacks, token) {
            sendAll(callbacks, largeFileSize);
            callbacks.onProgress?.call('local-1', 'video.mp4', largeFileSize - kilobyte, largeFileSize);
            return token.future;
          });

          async.elapse(const Duration(seconds: 122));

          expect(needsRetry, isTrue);
        });
      });

      test('does not give the extra time of a large file that was put off to the next file', () {
        fakeAsync((async) {
          run(async, (callbacks, token) {
            sendAll(callbacks, largeFileSize);
            callbacks.onDeferred?.call('local-1');
            return token.future;
          });

          async.elapse(const Duration(seconds: 122));

          expect(needsRetry, isTrue);
        });
      });

      test('does not give the extra time of a live photo video to its photo', () {
        fakeAsync((async) {
          run(async, (callbacks, token) {
            sendAll(callbacks, largeFileSize, filename: 'live.mov');
            return uploadAt(16 * kilobyte, callbacks, token, filename: 'live.heic');
          });

          async.elapse(const Duration(seconds: 122));

          expect(needsRetry, isTrue);
        });
      });

      test('gives a live photo video and its photo their own extra time', () {
        fakeAsync((async) {
          run(async, (callbacks, token) async {
            sendAll(callbacks, largeFileSize, filename: 'live.mov');
            await Future<void>.delayed(const Duration(minutes: 5));
            callbacks.onProgress?.call('local-1', 'live.heic', largeFileSize, largeFileSize);
            await token.future;
          });

          async.elapse(const Duration(minutes: 5 + 13));

          expect(needsRetry, isNull);
        });
      });

      group('with 10 minutes chosen in the settings', () {
        setUp(() => SettingsRepository.instance.write(SettingsKey.backupSlowUploadTimeout, 600));
        tearDown(() => SettingsRepository.instance.clear([SettingsKey.backupSlowUploadTimeout]));

        test('keeps trying for 10 minutes when the upload only trickles', () {
          fakeAsync((async) {
            run(async, (callbacks, token) => uploadAt(16 * kilobyte, callbacks, token));

            async.elapse(const Duration(seconds: 599));
            expect(needsRetry, isNull);

            async.elapse(const Duration(seconds: 2));
            expect(needsRetry, isTrue);
          });
        });

        test('keeps a large upload going at a normal speed', () {
          fakeAsync((async) {
            run(async, (callbacks, token) => uploadAt(100 * kilobyte, callbacks, token));

            async.elapse(const Duration(minutes: 15));

            expect(needsRetry, isNull);
          });
        });
      });

      test('leaves standard uploads alone, they cannot be resumed', () {
        fakeAsync((async) {
          router.mode = RufhUploadMode.serverLegacy;
          run(async, (callbacks, token) => uploadAt(16 * kilobyte, callbacks, token));

          async.elapse(const Duration(minutes: 15));
          expect(needsRetry, isNull);

          async.elapse(const Duration(minutes: 5));
          expect(needsRetry, isFalse);
        });
      });
    });
  });

  group('onIosUpload', () {
    test('lists a new batch only after the remote sync finished', () async {
      final remoteSync = Completer<bool>();
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) => remoteSync.future);

      final upload = sut.onIosUpload(true, 20);
      await pumpEventQueue();
      verifyNever(() => mockBackgroundUploadService.uploadBackupCandidates(any()));

      remoteSync.complete(true);
      await upload;
      verify(() => mockBackgroundUploadService.uploadBackupCandidates(UserStub.admin.id)).called(1);
    });

    test('does not list a new batch when the remote sync fails', () async {
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) async => false);

      await sut.onIosUpload(true, 20);

      verifyNever(() => mockBackgroundUploadService.uploadBackupCandidates(any()));
    });

    test('does not list a new batch when the run times out before the remote sync finished', () {
      fakeAsync((async) {
        final remoteSync = Completer<bool>();
        when(() => mockRemoteSyncService.sync()).thenAnswer((_) => remoteSync.future);

        unawaited(sut.onIosUpload(true, 20));
        async.elapse(const Duration(seconds: 20));
        // a cancelled sync can still return true
        remoteSync.complete(true);
        async.flushMicrotasks();

        verifyNever(() => mockBackgroundUploadService.uploadBackupCandidates(any()));
      });
    });

    test('resumes pending uploads without waiting for the remote sync', () async {
      final remoteSync = Completer<bool>();
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) => remoteSync.future);
      when(
        () => mockBackgroundUploadService.getActiveTasks(kBackupGroup),
      ).thenAnswer((_) async => [UploadTask(url: 'https://example.com', filename: 'photo.jpg')]);

      final upload = sut.onIosUpload(true, 20);
      await pumpEventQueue();
      verify(() => mockBackgroundUploadService.resume()).called(1);

      remoteSync.complete(true);
      await upload;
    });

    test('adds earlier uploads to their albums after the remote sync', () async {
      final remoteSync = Completer<bool>();
      when(() => mockRemoteSyncService.sync()).thenAnswer((_) => remoteSync.future);
      when(
        () => mockBackgroundUploadService.getActiveTasks(kBackupGroup),
      ).thenAnswer((_) async => [UploadTask(url: 'https://example.com', filename: 'photo.jpg')]);

      final upload = sut.onIosUpload(true, 20);
      await pumpEventQueue();
      verify(() => mockRemoteSyncService.sync()).called(1);
      expect(albumSteps, 0);

      remoteSync.complete(true);
      await upload;
      expect(albumSteps, 1);
    });
  });
}
