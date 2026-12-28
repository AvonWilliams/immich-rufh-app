import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/upload/dao/rufh_upload.dart';
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:immich_mobile/data/db/upload/table/rufh_upload.drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_worker.dart';
import 'package:immich_mobile/domain/services/upload/upload_capability.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/rufh_upload_client.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:mocktail/mocktail.dart';

const _endpoint = 'http://demo.immich.app/api';

class _MockAssetService extends Mock implements AssetService {}

class _BrokenUploadRepository extends Fake implements RufhUploadRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('database disk image is malformed');
}

LocalAsset _localAsset(String id, {String? remoteId, String checksum = 'AAAA'}) {
  return LocalAsset(
    id: id,
    remoteId: remoteId,
    name: '$id.jpg',
    checksum: checksum,
    type: AssetType.image,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 2),
    playbackStyle: AssetPlaybackStyle.image,
    isEdited: false,
  );
}

void main() {
  late Drift mainDb;
  late RufhDrift rufhDb;
  late Directory tempDir;
  late File file;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    mainDb = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(mainDb), listenUpdates: false);
  });

  tearDownAll(() async {
    await Store.clear();
    await mainDb.close();
  });

  setUp(() async {
    await Store.clear();
    await Store.put(StoreKey.serverEndpoint, _endpoint);
    await Store.put(
      StoreKey.uploadCapability,
      jsonEncode(
        const UploadCapability(
          protocol: UploadProtocol.immichV4,
          minSize: 100,
          maxSize: 1000,
          maxAppendSize: 500,
        ).toJson(),
      ),
    );
    rufhDb = RufhDrift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    tempDir = Directory.systemTemp.createTempSync('rufh_router_test');
    file = File('${tempDir.path}/photo.bin')..writeAsBytesSync(List<int>.filled(500, 1));
  });

  tearDown(() async {
    await rufhDb.close();
    tempDir.deleteSync(recursive: true);
  });

  RufhUploadInfo info(String id, {String? checksum}) => RufhUploadInfo(
    deviceAssetId: id,
    fileCreatedAt: DateTime.utc(2026, 1, 1),
    fileModifiedAt: DateTime.utc(2026, 1, 2),
    isFavorite: false,
    livePhotoVideoId: null,
    iCloudId: null,
    checksum: checksum,
  );

  RufhUploadRouter buildRouter(MockClient mockClient) {
    final worker = RufhUploadWorker(
      uploads: rufhDb.rufhUploadRepository,
      uploadClient: RufhUploadClient(httpClient: mockClient),
      headRetryDelay: Duration.zero,
      minPieceSize: 16,
    );
    return RufhUploadRouter(uploads: rufhDb.rufhUploadRepository, worker: worker, isRufh: () => true);
  }

  Future<({UploadResult result, List<String?> stockCalls, List<String> httpCalls})> run({
    required File uploadFile,
    bool isRufh = true,
    MockClient? client,
  }) async {
    final httpCalls = <String>[];
    final mockClient =
        client ??
        MockClient((request) async {
          httpCalls.add('${request.method} ${request.url.path}');
          return http.Response('', 404);
        });
    final worker = RufhUploadWorker(
      uploads: rufhDb.rufhUploadRepository,
      uploadClient: RufhUploadClient(httpClient: mockClient),
      headRetryDelay: Duration.zero,
      minPieceSize: 16,
    );
    final router = RufhUploadRouter(uploads: rufhDb.rufhUploadRepository, worker: worker, isRufh: () => isRufh);
    final stockCalls = <String?>[];
    final result = await router.upload(
      file: uploadFile,
      originalFileName: 'photo.jpg',
      info: info('local-1'),
      cancelToken: null,
      logContext: 'test',
      stock: (fallbackReason) async {
        stockCalls.add(fallbackReason);
        return UploadResult.success(remoteAssetId: 'stock-asset');
      },
    );
    return (result: result, stockCalls: stockCalls, httpCalls: httpCalls);
  }

  test('routes to stock when resumable uploads are disabled', () async {
    final runResult = await run(uploadFile: file, isRufh: false);
    expect(runResult.result.isSuccess, isTrue);
    expect(runResult.result.remoteAssetId, 'stock-asset');
    expect(runResult.stockCalls, [null]);
    expect(runResult.httpCalls, isEmpty);
  });

  test('routes to stock when forceStandardUploads is enabled with cached immichV4 capability', () async {
    await Store.put(StoreKey.forceStandardUploads, true);
    expect(UploadCapabilityService().cached()?.protocol, UploadProtocol.immichV4);

    final runResult = await run(uploadFile: file);

    expect(runResult.result.isSuccess, isTrue);
    expect(runResult.result.remoteAssetId, 'stock-asset');
    expect(runResult.stockCalls, [null]);
    expect(runResult.httpCalls, isEmpty);
  });

  test('routes to worker when forceStandardUploads is disabled and cached capability is immichV4', () async {
    await Store.put(StoreKey.forceStandardUploads, false);
    expect(UploadCapabilityService().cached()?.protocol, UploadProtocol.immichV4);

    final runResult = await run(uploadFile: file);

    expect(runResult.result.isSuccess, isTrue);
    expect(runResult.stockCalls, [vUploadFallbackNotSupported]);
    expect(runResult.httpCalls, isNotEmpty);
  });

  test('mode reports manual override, resumable v4 and server legacy states', () {
    final manual = RufhUploadRouter(
      uploads: rufhDb.rufhUploadRepository,
      isRufh: () => true,
      isStandardUploadForced: () => true,
    );
    expect(manual.mode, RufhUploadMode.manualStandard);

    final resumable = RufhUploadRouter(
      uploads: rufhDb.rufhUploadRepository,
      isRufh: () => true,
      isStandardUploadForced: () => false,
    );
    expect(manual.mode, RufhUploadMode.manualStandard);
    expect(resumable.mode, RufhUploadMode.resumableV4);

    final legacy = RufhUploadRouter(
      uploads: rufhDb.rufhUploadRepository,
      isRufh: () => false,
      isStandardUploadForced: () => false,
    );
    expect(legacy.mode, RufhUploadMode.serverLegacy);
  });

  test('routes 0-byte, below-min and above-max files to stock', () async {
    final empty = File('${tempDir.path}/empty.bin')..writeAsBytesSync([]);
    final small = File('${tempDir.path}/small.bin')..writeAsBytesSync(List<int>.filled(99, 1));
    final large = File('${tempDir.path}/large.bin')..writeAsBytesSync(List<int>.filled(1001, 1));

    for (final candidate in [empty, small, large]) {
      final runResult = await run(uploadFile: candidate);
      expect(runResult.result.isSuccess, isTrue);
      expect(runResult.stockCalls, [null]);
      expect(runResult.httpCalls, isEmpty);
    }
  });

  test('routes size-valid file to worker and falls back to stock on 404', () async {
    final runResult = await run(uploadFile: file);
    expect(runResult.result.isSuccess, isTrue);
    expect(runResult.result.remoteAssetId, 'stock-asset');
    expect(runResult.stockCalls, [vUploadFallbackNotSupported]);
  });

  group('untimed work', () {
    Future<int> duringStandardUpload(RufhUploadRouter router, {File? uploadFile}) async {
      late int untimedWork;
      await router.upload(
        file: uploadFile ?? file,
        originalFileName: 'photo.bin',
        info: info('a'),
        cancelToken: null,
        logContext: 'test',
        stock: (_) async {
          untimedWork = router.untimedWork!.value;
          return UploadResult.success(remoteAssetId: 'stock-asset');
        },
      );
      expect(router.untimedWork!.value, 0);
      return untimedWork;
    }

    test('covers a standard upload of a file the server only takes in one request', () async {
      final large = File('${tempDir.path}/large.bin')..writeAsBytesSync(List<int>.filled(1001, 1));
      final router = buildRouter(MockClient((_) async => http.Response('', 404)));

      expect(await duringStandardUpload(router, uploadFile: large), 1);
    });

    test('covers a standard upload when the upload database cannot be read', () async {
      final router = RufhUploadRouter(uploads: _BrokenUploadRepository(), isRufh: () => true);

      expect(await duringStandardUpload(router), 1);
    });

    test('covers a standard upload after the server turned out not to support resuming', () async {
      final router = RufhUploadRouter(
        uploads: rufhDb.rufhUploadRepository,
        worker: RufhUploadWorker(uploads: rufhDb.rufhUploadRepository),
        isRufh: () => false,
      );

      expect(await duringStandardUpload(router), 1);
    });

    test('covers a standard upload the server asked for', () async {
      expect(await duringStandardUpload(buildRouter(MockClient((_) async => http.Response('', 404)))), 1);
    });

    test('leaves out a standard upload that is only tried because the connection failed', () async {
      final router = buildRouter(MockClient((_) async => throw http.ClientException('Connection reset')));

      expect(await duringStandardUpload(router), 0);
    });

    test('ends when a standard upload throws', () async {
      final router = RufhUploadRouter(uploads: _BrokenUploadRepository(), isRufh: () => true);

      await expectLater(
        router.upload(
          file: file,
          originalFileName: 'photo.bin',
          info: info('a'),
          cancelToken: null,
          logContext: 'test',
          stock: (_) async => throw StateError('no connection'),
        ),
        throwsStateError,
      );

      expect(router.untimedWork!.value, 0);
    });
  });

  test('orderCandidates starts in-flight reservations first and keeps order', () async {
    for (final key in ['b', 'c:livePhotoVideo']) {
      await rufhDb.rufhUploadRepository.upsert(
        RufhUploadEntityCompanion.insert(
          localAssetId: key,
          server: _endpoint,
          uploadUrl: 'upload-$key',
          uploadLength: 10,
          checksum: 'B',
          sourceModifiedAt: DateTime.utc(2026, 1, 1),
          livePhotoPairId: const drift.Value(null),
          createdAt: DateTime.utc(2026, 1, 2),
        ),
      );
    }
    final router = RufhUploadRouter(
      uploads: rufhDb.rufhUploadRepository,
      worker: RufhUploadWorker(uploads: rufhDb.rufhUploadRepository),
    );
    final a = _localAsset('a');
    final b = _localAsset('b');
    final c = _localAsset('c');
    final ordered = await router.orderCandidates([a, b, c]);
    expect(ordered.map((asset) => asset.id).toList(), ['b', 'c', 'a']);
  });

  test('an unusable upload database leaves standard uploads working', () async {
    final router = RufhUploadRouter(uploads: _BrokenUploadRepository());
    final assets = [_localAsset('a'), _localAsset('b')];

    expect(await router.orderCandidates(assets), assets);
    await router.forgetAsset('a');
    final result = await router.upload(
      file: file,
      originalFileName: 'a.jpg',
      info: RufhUploadInfo(
        deviceAssetId: 'a',
        fileCreatedAt: DateTime.utc(2026),
        fileModifiedAt: DateTime.utc(2026),
        isFavorite: false,
        livePhotoVideoId: null,
        iCloudId: null,
      ),
      cancelToken: null,
      logContext: 'test',
      stock: (_) async => UploadResult.success(remoteAssetId: 'stock-asset'),
    );

    expect(result.remoteAssetId, 'stock-asset');
  });

  test('forgetAsset removes still and motion reservations', () async {
    for (final key in ['a', 'a:livePhotoVideo', 'b']) {
      await rufhDb.rufhUploadRepository.upsert(
        RufhUploadEntityCompanion.insert(
          localAssetId: key,
          server: _endpoint,
          uploadUrl: 'upload-$key',
          uploadLength: 10,
          checksum: 'A',
          sourceModifiedAt: DateTime.utc(2026, 1, 1),
          livePhotoPairId: const drift.Value(null),
          createdAt: DateTime.utc(2026, 1, 2),
        ),
      );
    }
    final router = RufhUploadRouter(
      uploads: rufhDb.rufhUploadRepository,
      worker: RufhUploadWorker(uploads: rufhDb.rufhUploadRepository),
    );
    await router.forgetAsset('a');
    expect(await rufhDb.rufhUploadRepository.getInFlightLocalAssetIds(), {'b'});
  });

  test('dropStaleReservations keeps changed checksum rows and removes already-remote matches', () async {
    final router = RufhUploadRouter(
      uploads: rufhDb.rufhUploadRepository,
      worker: RufhUploadWorker(uploads: rufhDb.rufhUploadRepository),
    );
    final assets = _MockAssetService();
    when(() => assets.getLocalAsset(any())).thenAnswer((invocation) async {
      final id = invocation.positionalArguments.first as String;
      return switch (id) {
        'remote-match' => _localAsset('remote-match', remoteId: 'r1', checksum: 'CCCC'),
        'remote-changed' => _localAsset('remote-changed', remoteId: 'r2', checksum: 'NEW'),
        'local-only' => _localAsset('local-only'),
        'motion' => _localAsset('motion', remoteId: 'r3'),
        _ => null,
      };
    });
    Future<void> insert(String key, String checksum, {DateTime? createdAt}) => rufhDb.rufhUploadRepository.upsert(
      RufhUploadEntityCompanion.insert(
        localAssetId: key,
        server: _endpoint,
        uploadUrl: 'upload-$key',
        uploadLength: 10,
        checksum: checksum,
        sourceModifiedAt: DateTime.utc(2026, 1, 1),
        livePhotoPairId: const drift.Value(null),
        createdAt: createdAt ?? DateTime.now(),
      ),
    );
    await insert('remote-match', 'CCCC');
    await insert('remote-changed', 'OLD');
    await insert('local-only', 'OLD');
    await insert('motion', 'OLD');
    await insert('motion:livePhotoVideo', 'OLD');
    await insert('orphan', 'OLD');

    await router.dropStaleReservations(assets);

    expect(await rufhDb.rufhUploadRepository.getInFlightLocalAssetIds(), {
      'remote-changed',
      'local-only',
      'motion',
      'orphan',
    });
  });

  test('dropStaleReservations removes stale orphan reservations but keeps fresh ones', () async {
    final router = RufhUploadRouter(
      uploads: rufhDb.rufhUploadRepository,
      worker: RufhUploadWorker(uploads: rufhDb.rufhUploadRepository),
    );
    final assets = _MockAssetService();
    when(() => assets.getLocalAsset(any())).thenAnswer((_) async => null);
    final stale = DateTime.now().subtract(const Duration(hours: 73));
    Future<void> insert(String key, DateTime createdAt) => rufhDb.rufhUploadRepository.upsert(
      RufhUploadEntityCompanion.insert(
        localAssetId: key,
        server: _endpoint,
        uploadUrl: 'upload-$key',
        uploadLength: 10,
        checksum: 'OLD',
        sourceModifiedAt: DateTime.utc(2026, 1, 1),
        livePhotoPairId: const drift.Value(null),
        createdAt: createdAt,
      ),
    );
    await insert('stale-share', stale);
    await insert('stale-share:livePhotoVideo', stale);
    await insert('fresh-share', DateTime.now());

    await router.dropStaleReservations(assets);

    expect(await rufhDb.rufhUploadRepository.getInFlightLocalAssetIds(), {'fresh-share'});
  });

  test('serializes concurrent resumable uploads with the same checksum', () async {
    final gate = Completer<void>();
    final firstStarted = Completer<void>();
    var active = 0;
    var maxActive = 0;
    var requests = 0;
    final client = MockClient((request) async {
      requests += 1;
      active += 1;
      if (active > maxActive) {
        maxActive = active;
      }
      if (!firstStarted.isCompleted) {
        firstStarted.complete();
      }
      await gate.future;
      active -= 1;
      return http.Response('', 404);
    });
    final router = buildRouter(client);
    final secondFile = File('${tempDir.path}/photo2.bin')..writeAsBytesSync(List<int>.filled(500, 1));
    final stockCalls = <String?>[];

    final first = router.upload(
      file: file,
      originalFileName: 'photo.jpg',
      info: info('local-1', checksum: 'SAME'),
      cancelToken: null,
      logContext: 'first',
      stock: (reason) async {
        stockCalls.add(reason);
        return UploadResult.success(remoteAssetId: 'first');
      },
    );
    await firstStarted.future;
    final second = router.upload(
      file: secondFile,
      originalFileName: 'photo.jpg',
      info: info('local-2', checksum: 'SAME'),
      cancelToken: null,
      logContext: 'second',
      stock: (reason) async {
        stockCalls.add(reason);
        return UploadResult.success(remoteAssetId: 'second');
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(requests, 1);
    expect(maxActive, 1);

    gate.complete();
    final results = await Future.wait([first, second]);
    expect(results.every((result) => result.isSuccess), isTrue);
    expect(requests, 2);
    expect(maxActive, 1);
    expect(stockCalls, [vUploadFallbackNotSupported, vUploadFallbackNotSupported]);
  });

  test('runs concurrent resumable uploads with different checksums in parallel', () async {
    final bothStarted = Completer<void>();
    final release = Completer<void>();
    var active = 0;
    var maxActive = 0;
    final client = MockClient((request) async {
      active += 1;
      if (active > maxActive) {
        maxActive = active;
      }
      if (active == 2 && !bothStarted.isCompleted) {
        bothStarted.complete();
      }
      await release.future;
      active -= 1;
      return http.Response('', 404);
    });
    final router = buildRouter(client);
    final secondFile = File('${tempDir.path}/photo2.bin')..writeAsBytesSync(List<int>.filled(500, 1));

    final first = router.upload(
      file: file,
      originalFileName: 'photo.jpg',
      info: info('local-1', checksum: 'AAA'),
      cancelToken: null,
      logContext: 'first',
      stock: (reason) async => UploadResult.success(remoteAssetId: 'first'),
    );
    final second = router.upload(
      file: secondFile,
      originalFileName: 'photo.jpg',
      info: info('local-2', checksum: 'BBB'),
      cancelToken: null,
      logContext: 'second',
      stock: (reason) async => UploadResult.success(remoteAssetId: 'second'),
    );
    await bothStarted.future.timeout(const Duration(seconds: 5));
    expect(maxActive, 2);
    release.complete();
    final results = await Future.wait([first, second]);
    expect(results.every((result) => result.isSuccess), isTrue);
  });

  test('fails cleanly when the resumable source file is missing and cannot be reacquired', () async {
    final missing = File('${tempDir.path}/missing.bin');
    var httpCalls = 0;
    final client = MockClient((request) async {
      httpCalls += 1;
      return http.Response('', 404);
    });
    final router = buildRouter(client);
    final stockCalls = <String?>[];

    final result = await router.upload(
      file: missing,
      originalFileName: 'missing.jpg',
      info: info('local-1'),
      cancelToken: null,
      logContext: 'missing',
      stock: (reason) async {
        stockCalls.add(reason);
        return UploadResult.success(remoteAssetId: 'stock');
      },
    );

    expect(result.isSuccess, isFalse);
    expect(result.errorMessage, 'Asset file not found on device');
    expect(result.errorMessage, isNot(contains(missing.path)));
    expect(stockCalls, isEmpty);
    expect(httpCalls, 0);
  });
}
