import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/data/db/main/table/local/asset.drift.dart';
import 'package:immich_mobile/data/db/upload/database.dart';
import 'package:immich_mobile/data/db/upload/table/rufh_upload.drift.dart';
import 'package:immich_mobile/domain/models/asset/asset_metadata.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_worker.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/rufh_upload_client.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';

const _endpoint = 'http://demo.immich.app/api';

String _sha1Base64(List<int> bytes) => base64Encode(sha1.convert(bytes).bytes);

class _FakeUpload {
  _FakeUpload({required this.length, required this.checksum, required this.name});

  final int length;
  final String checksum;
  final String name;
  final List<int> bytes = [];
  bool complete = false;
  bool corruptNext = false;
  bool corruptAlways = false;
  bool inconsistentNext = false;
  bool offsetMismatchNext = false;
}

class _FakeServer {
  final Map<String, _FakeUpload> uploads = {};
  final Map<String, List<int>> assets = {};
  final Map<String, String> assetChecksums = {};
  final Map<String, String> assetNames = {};
  final List<Map<String, dynamic>> metadataPuts = [];
  final List<String> requestLog = [];
  final List<String> assetDataHeaders = [];
  int _nextId = 0;
  int createDelay = 0;
  int return200WithPartialHeader = 0;
  int conventionalCreates = 0;
  bool failConventional = false;

  String seedMatchedUpload(List<int> content, {String? name, int? storedBytes}) {
    final id = 'seed-${++_nextId}';
    final upload = _FakeUpload(length: content.length, checksum: _sha1Base64(content), name: name ?? 'photo.jpg');
    upload.bytes.addAll(content.sublist(0, storedBytes ?? content.length));
    uploads[id] = upload;
    return id;
  }

  void seedCompletedAsset(List<int> content, {String? name}) {
    final id = 'asset-${++_nextId}';
    assets[id] = List<int>.of(content);
    assetChecksums[id] = _sha1Base64(content);
    assetNames[id] = name ?? 'photo.jpg';
  }

  MockClient get client => MockClient(handle);

  Future<http.Response> handle(http.Request request) async {
    requestLog.add('${request.method} ${request.url.path}');
    final path = request.url.path;
    if (request.method == 'POST' && path == '/api/uploads') {
      final length = int.parse(request.headers['upload-length']!);
      final digest = request.headers['repr-digest']!.replaceAll('sha=:', '').replaceAll(':', '');
      final data = request.headers['x-immich-asset-data']!;
      assetDataHeaders.add(data);
      final nameMatch = RegExp(r'original-file-name="([^"]*)"').firstMatch(data);
      final name = nameMatch?.group(1) ?? 'unknown';
      if (!request.headers.containsKey('upload-complete')) {
        conventionalCreates++;
        if (failConventional) {
          return http.Response(jsonEncode({'message': 'Payload too large'}), 413);
        }
        if (request.bodyBytes.length != length || _sha1Base64(request.bodyBytes) != digest) {
          return http.Response(jsonEncode({'message': 'File on server does not match provided checksum'}), 400);
        }
        final id = 'upload-${++_nextId}';
        assets[id] = List<int>.of(request.bodyBytes);
        assetChecksums[id] = digest;
        assetNames[id] = name;
        return http.Response(jsonEncode({'id': id, 'status': 'created'}), 200);
      }
      for (final entry in assetChecksums.entries) {
        if (entry.value == digest) {
          return http.Response(
            jsonEncode({'id': entry.key, 'status': 'duplicate'}),
            200,
            headers: {'upload-complete': '?1'},
          );
        }
      }
      final id = 'upload-${++_nextId}';
      final upload = _FakeUpload(length: length, checksum: digest, name: name);
      uploads[id] = upload;
      return http.Response('', 201, headers: {'location': '/api/uploads/$id', 'upload-complete': '?0'});
    }
    if (request.method == 'PATCH' && path.startsWith('/api/uploads/')) {
      final id = path.substring('/api/uploads/'.length);
      final upload = uploads[id];
      if (upload == null || upload.complete) {
        return http.Response(jsonEncode({'message': 'Asset not found'}), 404);
      }
      final offset = int.parse(request.headers['upload-offset']!);
      if (upload.offsetMismatchNext) {
        upload.offsetMismatchNext = false;
        return http.Response(
          jsonEncode({'type': 'https://iana.org/assignments/http-problem-types#mismatching-upload-offset'}),
          409,
          headers: {'upload-offset': '${upload.bytes.length}'},
        );
      }
      if (offset != upload.bytes.length) {
        return http.Response(
          jsonEncode({'type': 'https://iana.org/assignments/http-problem-types#mismatching-upload-offset'}),
          409,
          headers: {'upload-offset': '${upload.bytes.length}'},
        );
      }
      upload.bytes.addAll(request.bodyBytes);
      final complete = request.headers['upload-complete'] == '?1';
      if (!complete) {
        return http.Response('', 204, headers: {'upload-offset': '${upload.bytes.length}'});
      }
      if (upload.inconsistentNext) {
        upload.inconsistentNext = false;
        uploads.remove(id);
        return http.Response(
          jsonEncode({'type': 'https://iana.org/assignments/http-problem-types#inconsistent-upload-length'}),
          400,
        );
      }
      if (upload.corruptNext || upload.corruptAlways) {
        upload.corruptNext = false;
        if (!upload.corruptAlways) {
          uploads.remove(id);
        }
        return http.Response(jsonEncode({'message': 'File on server does not match provided checksum'}), 400);
      }
      if (upload.bytes.length != upload.length || _sha1Base64(upload.bytes) != upload.checksum) {
        uploads.remove(id);
        return http.Response(jsonEncode({'message': 'File on server does not match provided checksum'}), 400);
      }
      upload.complete = true;
      assets[id] = List<int>.of(upload.bytes);
      assetChecksums[id] = upload.checksum;
      assetNames[id] = upload.name;
      return http.Response(jsonEncode({'id': id, 'status': 'created'}), 200, headers: {'upload-complete': '?1'});
    }
    if (request.method == 'HEAD' && path.startsWith('/api/uploads/')) {
      final id = path.substring('/api/uploads/'.length);
      final upload = uploads[id];
      if (upload != null) {
        if (upload.complete) {
          return http.Response(
            '',
            204,
            headers: {
              'upload-offset': '${upload.length}',
              'upload-length': '${upload.length}',
              'upload-complete': '?1',
            },
          );
        }
        return http.Response(
          '',
          204,
          headers: {
            'upload-offset': '${upload.bytes.length}',
            'upload-length': '${upload.length}',
            'upload-complete': '?0',
          },
        );
      }
      if (assets.containsKey(id)) {
        final length = assets[id]!.length;
        return http.Response(
          '',
          204,
          headers: {'upload-offset': '$length', 'upload-length': '$length', 'upload-complete': '?1'},
        );
      }
      return http.Response(jsonEncode({'message': 'Asset not found'}), 404);
    }
    if (request.method == 'DELETE' && path.startsWith('/api/uploads/')) {
      final id = path.substring('/api/uploads/'.length);
      if (uploads.remove(id) != null) {
        return http.Response('', 204);
      }
      if (assets.containsKey(id)) {
        return http.Response(jsonEncode({'message': 'Upload is already complete'}), 400);
      }
      return http.Response(jsonEncode({'message': 'Asset not found'}), 404);
    }
    if (request.method == 'PUT' && path.startsWith('/api/assets/') && path.endsWith('/metadata')) {
      final assetId = path.substring('/api/assets/'.length, path.length - '/metadata'.length);
      metadataPuts.add({'assetId': assetId, 'body': jsonDecode(request.body) as Map<String, dynamic>});
      return http.Response('', 204);
    }
    return http.Response(jsonEncode({'message': 'Unexpected ${request.method} ${request.url}'}), 500);
  }
}

const _assetDataArgs = (
  originalFileName: 'photo.jpg',
  fileCreatedAt: '2024-01-01T00:00:00.000Z',
  fileModifiedAt: '2024-01-02T00:00:00.000Z',
);

void main() {
  late Drift mainDb;
  late RufhDrift rufhDb;
  late Directory tempDir;
  late File file;
  late List<int> content;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    mainDb = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(mainDb), listenUpdates: false);
  });

  tearDownAll(() async {
    await Store.clear();
    await mainDb.close();
  });

  Future<void> setCapability({int? maxAppendSize = 100}) async {
    await Store.put(
      StoreKey.uploadCapability,
      jsonEncode(
        UploadCapability(protocol: UploadProtocol.immichV4, maxAppendSize: maxAppendSize, minSize: 1).toJson(),
      ),
    );
  }

  setUp(() async {
    await Store.clear();
    await Store.put(StoreKey.serverEndpoint, _endpoint);
    await setCapability();
    rufhDb = RufhDrift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    tempDir = Directory.systemTemp.createTempSync('rufh_worker_test');
    content = List<int>.generate(250, (i) => (i * 7) % 251);
    file = File('${tempDir.path}/photo.bin')..writeAsBytesSync(content);
  });

  tearDown(() async {
    await rufhDb.close();
    tempDir.deleteSync(recursive: true);
  });

  RufhUploadWorker workerFor(_FakeServer server) {
    final client = RufhUploadClient(httpClient: server.client);
    return RufhUploadWorker(
      uploads: rufhDb.rufhUploadRepository,
      uploadClient: client,
      headRetryDelay: Duration.zero,
      minPieceSize: 16,
    );
  }

  RufhUploadWorker customWorker(
    http.Client client, {
    Duration? headRetryDelay = Duration.zero,
    List<Duration>? headRetryDelays,
    Future<void> Function(Duration duration, Future<void>? abortTrigger)? retryDelay,
    Future<bool> Function()? refreshEndpoint,
    Duration nonFinalPatchResponseTimeout = const Duration(seconds: 60),
  }) {
    return RufhUploadWorker(
      uploads: rufhDb.rufhUploadRepository,
      uploadClient: RufhUploadClient(httpClient: client, nonFinalPatchResponseTimeout: nonFinalPatchResponseTimeout),
      headRetryDelay: headRetryDelay,
      headRetryDelays: headRetryDelays,
      retryDelay: retryDelay,
      refreshEndpoint: refreshEndpoint,
      minPieceSize: 16,
    );
  }

  Future<void> seedReservation({
    required String uploadUrl,
    required int uploadLength,
    required String checksum,
    String? livePhotoPairId,
  }) {
    return rufhDb.rufhUploadRepository.upsert(
      RufhUploadEntityCompanion.insert(
        localAssetId: 'local-1',
        server: _endpoint,
        uploadUrl: uploadUrl,
        uploadLength: uploadLength,
        checksum: checksum,
        sourceModifiedAt: DateTime.utc(2024, 1, 2),
        livePhotoPairId: drift.Value(livePhotoPairId),
        createdAt: DateTime.utc(2024, 1, 3),
      ),
    );
  }

  Future<UploadResult> runWorker(
    RufhUploadWorker worker, {
    String? checksum,
    List<RemoteAssetMetadataItem>? metadata,
    String? visibility,
    Future<File?> Function()? reacquireFile,
    File? fileOverride,
    String? livePhotoVideoId,
  }) {
    return worker.run(
      file: fileOverride ?? file,
      originalFileName: _assetDataArgs.originalFileName,
      deviceAssetId: 'local-1',
      fileCreatedAt: DateTime.utc(2024, 1, 1),
      fileModifiedAt: DateTime.utc(2024, 1, 2),
      isFavorite: true,
      livePhotoVideoId: livePhotoVideoId,
      iCloudId: null,
      visibility: visibility,
      metadata: metadata,
      checksum: checksum,
      abortTrigger: null,
      onProgress: null,
      reacquireFile: reacquireFile,
      logContext: 'test',
    );
  }

  test('uploads a new file in pieces and deletes the reservation on completion', () async {
    final server = _FakeServer();
    final result = await runWorker(workerFor(server));

    expect(result.isSuccess, isTrue);
    final assetId = result.remoteAssetId!;
    expect(server.assets[assetId], content);
    expect(server.requestLog.where((l) => l == 'POST /api/uploads').length, 1);
    expect(server.requestLog.where((l) => l.startsWith('PATCH')).length, 3);
    expect(await rufhDb.rufhUploadRepository.getInFlightLocalAssetIds(), isEmpty);
  });

  test('resumes an existing reservation from the server offset', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content, storedBytes: 100);
    await rufhDb.rufhUploadRepository.upsert(
      RufhUploadEntityCompanion.insert(
        localAssetId: 'local-1',
        server: _endpoint,
        uploadUrl: uploadId,
        uploadLength: content.length,
        checksum: _sha1Base64(content),
        sourceModifiedAt: DateTime.utc(2024, 1, 2),
        livePhotoPairId: const drift.Value(null),
        createdAt: DateTime.utc(2024, 1, 3),
      ),
    );

    final result = await runWorker(workerFor(server));

    expect(result.isSuccess, isTrue);
    expect(result.remoteAssetId, uploadId);
    expect(server.assets[uploadId], content);
    expect(server.requestLog.where((l) => l == 'POST /api/uploads'), isEmpty);
    expect(server.requestLog.where((l) => l.startsWith('PATCH')).length, 2);
  });

  test('hashes a new file away from the isolate that draws the screen', () async {
    final server = _FakeServer();
    final source = _RangedReadsFile(file);

    final result = await runWorker(workerFor(server), fileOverride: source);

    expect(result.isSuccess, isTrue);
    expect(server.assetChecksums.values.single, _sha1Base64(content));
    expect(source.wholeFileReads, 0);
  });

  test('checks a resumed file away from the isolate that draws the screen', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content, storedBytes: 100);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    final source = _RangedReadsFile(file);

    final result = await runWorker(workerFor(server), checksum: _sha1Base64(content), fileOverride: source);

    expect(result.isSuccess, isTrue);
    expect(server.assets[uploadId], content);
    expect(source.wholeFileReads, 0);
  });

  test('reports that it is checking a resumed file until it contacts the server', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content, storedBytes: 100);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    late RufhUploadWorker worker;
    final hashesDuringRequests = <int>[];
    worker = customWorker(
      MockClient((request) {
        hashesDuringRequests.add(worker.untimedWork.value);
        return server.handle(request);
      }),
    );
    final reported = <int>[];
    worker.untimedWork.addListener(() => reported.add(worker.untimedWork.value));

    final result = await runWorker(worker, checksum: _sha1Base64(content));

    expect(result.isSuccess, isTrue);
    expect(reported, [1, 0]);
    expect(hashesDuringRequests, isNotEmpty);
    expect(hashesDuringRequests, everyElement(0));
  });

  test('stops reporting a check when the file cannot be read', () async {
    final worker = workerFor(_FakeServer());
    final reported = <int>[];
    worker.untimedWork.addListener(() => reported.add(worker.untimedWork.value));

    final result = await runWorker(worker, fileOverride: _UnreadableFile(file));

    expect(result.isSuccess, isFalse);
    expect(reported, [1, 0]);
  });

  Future<List<int>> untimedWorkDuring(Future<http.Response> Function(http.Request) answerCreate) async {
    await setCapability(maxAppendSize: null);
    final server = _FakeServer();
    late RufhUploadWorker worker;
    final untimedWork = <int>[];
    worker = customWorker(
      MockClient((request) {
        if (request.method == 'POST' && request.headers.containsKey('upload-complete')) {
          return answerCreate(request);
        }
        untimedWork.add(worker.untimedWork.value);
        return server.handle(request);
      }),
    );

    final result = await runWorker(worker);

    expect(result.isSuccess, isTrue);
    expect(server.conventionalCreates, 1);
    expect(worker.untimedWork.value, 0);
    return untimedWork;
  }

  test('reports a single request upload as untimed when a proxy does not let resumable uploads start', () async {
    expect(await untimedWorkDuring((_) async => http.Response('', 104)), [1]);
  });

  test('does not report a single request upload as untimed when the connection failed', () async {
    expect(await untimedWorkDuring((_) async => throw http.ClientException('Connection reset')), [0]);
  });

  test('accepts a 200 duplicate on create as terminal success', () async {
    final server = _FakeServer()..seedCompletedAsset(content);
    final result = await runWorker(workerFor(server));

    expect(result.isSuccess, isTrue);
    expect(server.requestLog.where((l) => l.startsWith('PATCH')), isEmpty);
    expect(server.requestLog.where((l) => l == 'POST /api/uploads').length, 1);
  });

  test('bounded clean restart on checksum mismatch', () async {
    final server = _FakeServer();
    final failingServer = _CorruptOnceServer(server);
    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: failingServer.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
    );

    expect(result.isSuccess, isTrue);
    expect(failingServer.corruptions, 1);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('returns error after bounded restarts when checksum always mismatches', () async {
    final server = _FakeServer();
    final always = _AlwaysCorruptServer(server);
    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: always.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
    );

    expect(result.isSuccess, isFalse);
    expect(result.errorMessage, contains('checksum'));
    expect(always.creates, 4);
  });

  test('restarts on inconsistent length from a completing PATCH', () async {
    final server = _FakeServer();
    final wrapper = _InconsistentOnceServer(server);
    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: wrapper.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
    );
    expect(result.isSuccess, isTrue);
    expect(wrapper.injected, isTrue);
    expect(server.requestLog.where((l) => l == 'POST /api/uploads').length, 2);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('offset mismatch re-syncs from HEAD without recreating the upload', () async {
    final server = _FakeServer();
    final wrapper = _OffsetMismatchOnceServer(server);
    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: wrapper.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
    );
    expect(result.isSuccess, isTrue);
    expect(wrapper.injected, isTrue);
    expect(server.requestLog.where((l) => l == 'POST /api/uploads').length, 1);
    expect(server.requestLog.where((l) => l.startsWith('HEAD /api/uploads/')), isNotEmpty);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('recovers from a create inconsistent-length conflict by restarting', () async {
    final server = _FakeServer();
    final wrapper = _CreateInconsistentOnceServer(server);
    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: wrapper.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
    );
    expect(result.isSuccess, isTrue);
    expect(wrapper.injected, isTrue);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('interim 104 create response falls back to conventional upload', () async {
    await setCapability(maxAppendSize: null);
    final server = _FakeServer();
    final wrapper = _Interim104CreateServer(server);
    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: wrapper.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
    );
    expect(result.isSuccess, isTrue);
    expect(wrapper.injected, isTrue);
    expect(server.conventionalCreates, 1);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('recovers a migrated full-URL reservation row', () async {
    final server = _FakeServer();
    await rufhDb.rufhUploadRepository.upsert(
      RufhUploadEntityCompanion.insert(
        localAssetId: 'local-1',
        server: _endpoint,
        uploadUrl: 'https://example.test/api/uploads/missing-id',
        uploadLength: content.length,
        checksum: _sha1Base64(content),
        sourceModifiedAt: DateTime.utc(2024, 1, 2),
        livePhotoPairId: const drift.Value(null),
        createdAt: DateTime.utc(2024, 1, 3),
      ),
    );
    final result = await runWorker(workerFor(server));
    expect(result.isSuccess, isTrue);
    expect(server.requestLog.first, 'HEAD /api/uploads/missing-id');
    expect(server.assets[result.remoteAssetId], content);
  });

  test('discards a stale reservation before creating a new upload', () async {
    final server = _FakeServer();
    final staleId = server.seedMatchedUpload(List<int>.filled(250, 9));
    await rufhDb.rufhUploadRepository.upsert(
      RufhUploadEntityCompanion.insert(
        localAssetId: 'local-1',
        server: _endpoint,
        uploadUrl: staleId,
        uploadLength: 250,
        checksum: _sha1Base64(List<int>.filled(250, 9)),
        sourceModifiedAt: DateTime.utc(2024, 1, 2),
        livePhotoPairId: const drift.Value(null),
        createdAt: DateTime.utc(2024, 1, 3),
      ),
    );

    final result = await runWorker(workerFor(server));

    expect(result.isSuccess, isTrue);
    expect(server.requestLog, contains('DELETE /api/uploads/$staleId'));
    expect(server.assets[result.remoteAssetId], content);
  });

  test('maps create 404 to legacy fallback, quota to quota error and 409 to deferred', () async {
    final notFound = MockClient((request) async => http.Response('', 404));
    final fallback = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: notFound),
        minPieceSize: 16,
      ),
    );
    expect(fallback.isLegacyFallback, isTrue);

    final quota = MockClient(
      (request) async => http.Response(jsonEncode({'message': 'Quota has been exceeded!'}), 400),
    );
    final quotaResult = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: quota),
        minPieceSize: 16,
      ),
    );
    expect(quotaResult.isQuotaExceeded, isTrue);

    final conflict = MockClient(
      (request) async => http.Response(jsonEncode({'message': 'Another upload of this file is in progress'}), 409),
    );
    final conflictResult = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: conflict),
        minPieceSize: 16,
      ),
    );
    expect(conflictResult.isDeferred, isTrue);
  });

  test('falls back to conventional single-request upload when resumable start fails', () async {
    await setCapability(maxAppendSize: null);
    final server = _FakeServer();
    final wrapper = _FailResumableStartServer(server);
    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: wrapper.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
    );

    expect(result.isSuccess, isTrue);
    expect(server.conventionalCreates, 1);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('conventional 413 does not chain into legacy fallback', () async {
    await setCapability(maxAppendSize: null);
    final server = _FakeServer()..failConventional = true;
    final wrapper = _FailResumableStartServer(server);
    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        uploadClient: RufhUploadClient(httpClient: wrapper.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
    );

    expect(result.isLegacyFallback, isFalse);
    expect(result.isSuccess, isFalse);
    expect(result.statusCode, 413);
    expect(server.conventionalCreates, 1);
  });

  test('conventional 404 falls back to legacy upload', () async {
    await setCapability(maxAppendSize: null);
    final server = _FakeServer();
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'POST' &&
          request.url.path == '/api/uploads' &&
          request.headers.containsKey('upload-complete')) {
        throw http.ClientException('simulated proxy drop after interim 104');
      }
      if (request.method == 'POST' &&
          request.url.path == '/api/uploads' &&
          !request.headers.containsKey('upload-complete')) {
        return http.Response('', 404);
      }
      return null;
    });
    final result = await runWorker(customWorker(wrapper.client));

    expect(result.isLegacyFallback, isTrue);
  });

  test('re-acquires a deleted temporary export before uploading', () async {
    final server = _FakeServer();
    final missing = File('${tempDir.path}/missing.bin')..writeAsBytesSync(content);
    missing.deleteSync();
    final reacquired = File('${tempDir.path}/fresh.bin')..writeAsBytesSync(content);

    final result = await runWorker(workerFor(server), reacquireFile: () async => reacquired);

    expect(result.isSuccess, isTrue);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('re-acquires a temporary export that is deleted between two pieces', () async {
    final server = _FakeServer();
    final export = File('${tempDir.path}/export.bin')..writeAsBytesSync(content);
    final reacquired = File('${tempDir.path}/fresh.bin')..writeAsBytesSync(content);
    var reacquireCalls = 0;
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'PATCH' && export.existsSync()) {
        export.deleteSync();
      }
      return null;
    });

    final result = await runWorker(
      customWorker(wrapper.client),
      fileOverride: export,
      reacquireFile: () async {
        reacquireCalls++;
        return reacquired;
      },
    );

    expect(result.errorMessage, isNull);
    expect(result.isSuccess, isTrue);
    expect(reacquireCalls, 1);
    expect(server.requestLog.where((l) => l == 'POST /api/uploads').length, 1);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('sends an unchanged file once and repairs its checksum when the cached one is stale', () async {
    final server = _FakeServer();
    await seedReservation(uploadUrl: 'expired', uploadLength: content.length, checksum: _sha1Base64(content));
    await mainDb
        .into(mainDb.localAssetEntity)
        .insert(
          LocalAssetEntityCompanion.insert(
            id: 'local-1',
            name: 'photo.jpg',
            type: AssetType.image,
            checksum: const drift.Value('stale'),
          ),
        );
    addTearDown(() => mainDb.delete(mainDb.localAssetEntity).go());

    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        localAssets: mainDb.localAssetRepository,
        uploadClient: RufhUploadClient(httpClient: server.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
      checksum: 'stale',
    );

    expect(result.isSuccess, isTrue);
    expect(server.requestLog.where((l) => l == 'POST /api/uploads').length, 1);
    expect((await mainDb.localAssetRepository.get('local-1'))?.checksum, _sha1Base64(content));
  });

  test('leaves the cleared checksum of a photo that was edited in the meantime alone', () async {
    final server = _FakeServer();
    await seedReservation(uploadUrl: 'expired', uploadLength: content.length, checksum: _sha1Base64(content));
    await mainDb
        .into(mainDb.localAssetEntity)
        .insert(LocalAssetEntityCompanion.insert(id: 'local-1', name: 'photo.jpg', type: AssetType.image));
    addTearDown(() => mainDb.delete(mainDb.localAssetEntity).go());

    final result = await runWorker(
      RufhUploadWorker(
        uploads: rufhDb.rufhUploadRepository,
        localAssets: mainDb.localAssetRepository,
        uploadClient: RufhUploadClient(httpClient: server.client),
        headRetryDelay: Duration.zero,
        minPieceSize: 16,
      ),
      checksum: 'stale',
    );

    expect(result.isSuccess, isTrue);
    expect((await mainDb.localAssetRepository.get('local-1'))?.checksum, isNull);
  });

  test('sends mobile-app metadata with PUT after completion', () async {
    final server = _FakeServer();
    final metadata = [
      const RemoteAssetMetadataItem(
        key: RemoteAssetMetadataKey.mobileApp,
        value: RemoteAssetMobileAppMetadata(cloudId: 'cloud-1', createdAt: '2024-01-01T00:00:00.000Z'),
      ),
    ];
    final result = await runWorker(workerFor(server), metadata: metadata);

    expect(result.isSuccess, isTrue);
    expect(server.metadataPuts, hasLength(1));
    expect(server.metadataPuts.single['assetId'], result.remoteAssetId);
    expect(server.metadataPuts.single['body'], {
      'items': [
        {
          'key': 'mobile-app',
          'value': {'iCloudId': 'cloud-1', 'createdAt': '2024-01-01T00:00:00.000Z'},
        },
      ],
    });
  });
  test('PATCH 200 HTML captive portal fails and preserves the reservation', () async {
    final server = _FakeServer();
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'PATCH') {
        return http.Response('<html><body>Login Required</body></html>', 200);
      }
      return null;
    });
    final result = await runWorker(customWorker(wrapper.client));

    expect(result.isSuccess, isFalse);
    expect(result.statusCode, 200);
    expect(result.errorMessage, isNotNull);
    expect(result.errorMessage, isNotEmpty);
    expect(await rufhDb.rufhUploadRepository.getByLocalAssetId('local-1'), isNotNull);
  });

  test('large file with POST 502 does not use conventional or legacy fallback', () async {
    await setCapability(maxAppendSize: null);
    final big = await _sparseFile(tempDir, 'big-502.bin', 101 * 1024 * 1024);
    var resumablePosts = 0;
    var conventionalPosts = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.path == '/api/uploads') {
        if (request.headers.containsKey('upload-complete')) {
          resumablePosts++;
          return http.Response('<html>Bad Gateway</html>', 502);
        }
        conventionalPosts++;
        return http.Response('', 200);
      }
      return http.Response('', 500);
    });
    final result = await runWorker(customWorker(client), fileOverride: big, checksum: 'AAAA');

    expect(result.isSuccess, isFalse);
    expect(result.isLegacyFallback, isFalse);
    expect(conventionalPosts, 0);
    expect(resumablePosts, 5);
  });

  test('large file with interim 104 does not use conventional fallback', () async {
    await setCapability(maxAppendSize: null);
    final big = await _sparseFile(tempDir, 'big-104.bin', 101 * 1024 * 1024);
    var conventionalPosts = 0;
    final server = _FakeServer();
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'POST' && request.url.path == '/api/uploads') {
        if (request.headers.containsKey('upload-complete')) {
          return http.Response('', 104, headers: {'location': '/api/uploads/ignored'});
        }
        conventionalPosts++;
      }
      return null;
    });
    final result = await runWorker(customWorker(wrapper.client), fileOverride: big, checksum: 'AAAA');

    expect(result.isSuccess, isFalse);
    expect(result.isLegacyFallback, isFalse);
    expect(conventionalPosts, 0);
  });

  test('conventional fallback is skipped when file exceeds maxAppendSize', () async {
    final server = _FakeServer();
    var conventionalPosts = 0;
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'POST' && request.url.path == '/api/uploads') {
        if (request.headers.containsKey('upload-complete')) {
          return http.Response('', 104, headers: {'location': '/api/uploads/ignored'});
        }
        conventionalPosts++;
      }
      return null;
    });
    final result = await runWorker(customWorker(wrapper.client));

    expect(result.isSuccess, isFalse);
    expect(result.isLegacyFallback, isFalse);
    expect(conventionalPosts, 0);
  });

  test('discards a full-URL reservation using the extracted upload id', () async {
    final server = _FakeServer();
    final staleId = server.seedMatchedUpload(List<int>.filled(250, 9));
    await seedReservation(
      uploadUrl: 'https://example.test/api/uploads/$staleId',
      uploadLength: 250,
      checksum: _sha1Base64(List<int>.filled(250, 9)),
    );

    final result = await runWorker(workerFor(server));

    expect(result.isSuccess, isTrue);
    expect(server.requestLog, contains('DELETE /api/uploads/$staleId'));
    expect(server.requestLog.where((l) => l.contains('uploads/https')), isEmpty);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('413 shrinks once and clamps the ceiling so pieces never oscillate back', () async {
    await setCapability(maxAppendSize: 32 * 1024);
    final largeContent = List<int>.generate(100 * 1024, (i) => i % 251);
    final largeFile = File('${tempDir.path}/large.bin')..writeAsBytesSync(largeContent);
    final server = _FakeServer();
    const cap = 16 * 1024;
    var rejections = 0;
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'PATCH' && request.bodyBytes.length > cap) {
        rejections++;
        return http.Response(jsonEncode({'message': 'Payload too large'}), 413);
      }
      return null;
    });

    final result = await runWorker(customWorker(wrapper.client), fileOverride: largeFile);

    expect(result.isSuccess, isTrue);
    expect(rejections, 1);
    expect(server.assets[result.remoteAssetId], largeContent);
  });

  test('HEAD 503 honors Retry-After and resumes', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content, storedBytes: 100);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    var injected = false;
    final wrapper = _InterceptServer(server, (request) async {
      if (!injected && request.method == 'HEAD') {
        injected = true;
        return http.Response('', 503, headers: {'retry-after': '2'});
      }
      return null;
    });
    final delays = <Duration>[];

    final result = await runWorker(
      customWorker(wrapper.client, retryDelay: (duration, _) async => delays.add(duration)),
    );

    expect(result.isSuccess, isTrue);
    expect(injected, isTrue);
    expect(delays, contains(const Duration(seconds: 2)));
    expect(server.assets[result.remoteAssetId], content);
  });

  test('HEAD 401 fails fast without retrying', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content, storedBytes: 100);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    var headCalls = 0;
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'HEAD') {
        headCalls++;
        return http.Response('', 401);
      }
      return null;
    });
    final delays = <Duration>[];

    final result = await runWorker(
      customWorker(wrapper.client, retryDelay: (duration, _) async => delays.add(duration)),
    );

    expect(result.isSuccess, isFalse);
    expect(result.statusCode, 401);
    expect(headCalls, 1);
    expect(delays, isEmpty);
  });

  test('PATCH 403 fails fast without shrinking or retrying HEAD', () async {
    final server = _FakeServer();
    var patchCalls = 0;
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'PATCH') {
        patchCalls++;
        return http.Response(jsonEncode({'message': 'Forbidden'}), 403);
      }
      return null;
    });

    final result = await runWorker(customWorker(wrapper.client));

    expect(result.isSuccess, isFalse);
    expect(result.statusCode, 403);
    expect(patchCalls, 1);
    expect(server.requestLog.where((l) => l.startsWith('HEAD')), isEmpty);
  });

  test('PATCH 429 honors Retry-After instead of shrinking and succeeds', () async {
    final server = _FakeServer();
    var injected = false;
    final wrapper = _InterceptServer(server, (request) async {
      if (!injected && request.method == 'PATCH') {
        injected = true;
        return http.Response(jsonEncode({'message': 'Too many requests'}), 429, headers: {'retry-after': '2'});
      }
      return null;
    });
    final delays = <Duration>[];

    final result = await runWorker(
      customWorker(wrapper.client, retryDelay: (duration, _) async => delays.add(duration)),
    );

    expect(result.isSuccess, isTrue);
    expect(injected, isTrue);
    expect(delays, contains(const Duration(seconds: 2)));
    expect(server.requestLog.where((l) => l.startsWith('HEAD')), isEmpty);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('PATCH 204 with a non-advancing offset terminates cleanly', () async {
    final server = _FakeServer();
    var patchCalls = 0;
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'PATCH') {
        patchCalls++;
        return http.Response('', 204, headers: {'upload-offset': '0'});
      }
      return null;
    });

    final result = await runWorker(customWorker(wrapper.client));

    expect(result.isSuccess, isFalse);
    expect(result.errorMessage, contains('did not advance'));
    expect(patchCalls, 5);
  });

  test('transient HEAD failures use bounded exponential backoff and clear error', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content, storedBytes: 100);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    var headCalls = 0;
    final wrapper = _InterceptServer(server, (request) async {
      if (request.method == 'HEAD') {
        headCalls++;
        return http.Response('', 502);
      }
      return null;
    });
    final delays = <Duration>[];

    final result = await runWorker(
      customWorker(wrapper.client, headRetryDelay: null, retryDelay: (duration, _) async => delays.add(duration)),
    );

    expect(result.isSuccess, isFalse);
    expect(headCalls, 7);
    expect(delays, const [
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 15),
      Duration(seconds: 20),
      Duration(seconds: 25),
    ]);
    expect(result.errorMessage, isNotNull);
    expect(result.errorMessage, isNotEmpty);
  });

  test('missing file returns asset not found without creating an upload', () async {
    final server = _FakeServer();
    final missing = File('${tempDir.path}/missing-forever.bin');

    final result = await runWorker(workerFor(server), fileOverride: missing);

    expect(result.isSuccess, isFalse);
    expect(result.errorMessage, 'Asset file not found on device');
    expect(server.requestLog, isEmpty);
  });

  test('changed livePhotoPairId discards the reservation before creating a new upload', () async {
    final server = _FakeServer();
    final staleId = server.seedMatchedUpload(content);
    await seedReservation(
      uploadUrl: staleId,
      uploadLength: content.length,
      checksum: _sha1Base64(content),
      livePhotoPairId: 'old-live-id',
    );

    final result = await runWorker(workerFor(server), livePhotoVideoId: 'new-live-id');

    expect(result.isSuccess, isTrue);
    expect(server.requestLog, contains('DELETE /api/uploads/$staleId'));
    expect(server.requestLog, contains('POST /api/uploads'));
    expect(server.assetDataHeaders.last, contains('live-photo-video-id="new-live-id"'));
    expect(server.assets[result.remoteAssetId], content);
  });

  test('completes a zero-byte completing PATCH from a fully-received reservation', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));

    final result = await runWorker(workerFor(server));

    expect(result.isSuccess, isTrue);
    expect(result.remoteAssetId, uploadId);
    expect(server.requestLog.where((l) => l.startsWith('PATCH')).length, 1);
    expect(server.assets[uploadId], content);
    expect(await rufhDb.rufhUploadRepository.getByLocalAssetId('local-1'), isNull);
  });

  test('post-loop HEAD below fileSize resumes the append loop instead of failing', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content, storedBytes: 100);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    var lied = false;
    final wrapper = _InterceptServer(server, (request) async {
      if (!lied && request.method == 'PATCH' && request.headers['upload-complete'] == '?1') {
        lied = true;
        return http.Response('', 204, headers: {'upload-offset': '${content.length}'});
      }
      return null;
    });

    final result = await runWorker(customWorker(wrapper.client));

    expect(result.isSuccess, isTrue);
    expect(lied, isTrue);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('zero-byte completing PATCH honors busy Retry-After and then completes', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    var injected = false;
    final wrapper = _InterceptServer(server, (request) async {
      if (!injected &&
          request.method == 'PATCH' &&
          request.headers['upload-offset'] == '${content.length}' &&
          request.headers['upload-complete'] == '?1') {
        injected = true;
        return http.Response(jsonEncode({'message': 'Busy'}), 503, headers: {'retry-after': '2'});
      }
      return null;
    });
    final delays = <Duration>[];

    final result = await runWorker(
      customWorker(wrapper.client, retryDelay: (duration, _) async => delays.add(duration)),
    );

    expect(result.isSuccess, isTrue);
    expect(injected, isTrue);
    expect(delays, contains(const Duration(seconds: 2)));
    expect(server.assets[uploadId], content);
  });

  test('zero-byte completing PATCH handles alreadyCompleted via HEAD confirmation', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    var injected = false;
    final wrapper = _InterceptServer(server, (request) async {
      if (!injected &&
          request.method == 'PATCH' &&
          request.headers['upload-offset'] == '${content.length}' &&
          request.headers['upload-complete'] == '?1') {
        injected = true;
        final upload = server.uploads[uploadId]!;
        upload.complete = true;
        server.assets[uploadId] = List<int>.of(upload.bytes);
        server.assetChecksums[uploadId] = upload.checksum;
        server.assetNames[uploadId] = upload.name;
        return http.Response(jsonEncode({'message': 'Upload is already complete'}), 400);
      }
      return null;
    });

    final result = await runWorker(customWorker(wrapper.client));

    expect(result.isSuccess, isTrue);
    expect(injected, isTrue);
    expect(result.remoteAssetId, uploadId);
  });

  test('zero-byte completing PATCH handles offsetMismatch by syncing HEAD and retrying', () async {
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    var injected = false;
    final wrapper = _InterceptServer(server, (request) async {
      if (!injected &&
          request.method == 'PATCH' &&
          request.headers['upload-offset'] == '${content.length}' &&
          request.headers['upload-complete'] == '?1') {
        injected = true;
        return http.Response(
          jsonEncode({'type': 'https://iana.org/assignments/http-problem-types#mismatching-upload-offset'}),
          409,
          headers: {'upload-offset': '${content.length}'},
        );
      }
      return null;
    });

    final result = await runWorker(customWorker(wrapper.client));

    expect(result.isSuccess, isTrue);
    expect(injected, isTrue);
    expect(server.assets[uploadId], content);
  });

  test('zero-byte completing PATCH restarts after checksumMismatch and inconsistentLength', () async {
    for (final kind in ['checksum', 'length']) {
      await rufhDb.rufhUploadRepository.deleteAll();
      final server = _FakeServer();
      final uploadId = server.seedMatchedUpload(content);
      if (kind == 'checksum') {
        server.uploads[uploadId]!.corruptNext = true;
      } else {
        server.uploads[uploadId]!.inconsistentNext = true;
      }
      await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));

      final result = await runWorker(workerFor(server));

      expect(result.isSuccess, isTrue, reason: kind);
      expect(server.requestLog.where((l) => l == 'POST /api/uploads').length, 1, reason: kind);
      expect(server.assets[result.remoteAssetId], content, reason: kind);
    }
  });

  test('clamps a sub-1-MiB max-append-size capability to the 1 MiB piece floor (M2)', () async {
    await setCapability(maxAppendSize: 1);
    final server = _FakeServer();
    final worker = RufhUploadWorker(
      uploads: rufhDb.rufhUploadRepository,
      uploadClient: RufhUploadClient(httpClient: server.client),
      headRetryDelay: Duration.zero,
    );

    final result = await runWorker(worker);

    expect(result.isSuccess, isTrue);
    expect(server.requestLog.where((l) => l.startsWith('PATCH')).length, 1);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('discards a stored reservation whose upload id attempts path traversal (H3)', () async {
    final server = _FakeServer();
    await seedReservation(uploadUrl: '../users', uploadLength: content.length, checksum: 'AAAA');

    final result = await runWorker(workerFor(server));

    expect(result.isSuccess, isTrue);
    expect(server.requestLog.where((l) => l.contains('users')), isEmpty);
    expect(server.requestLog.first, 'POST /api/uploads');
    expect(await rufhDb.rufhUploadRepository.getByLocalAssetId('local-1'), isNull);
  });

  test('PATCH transport failure switches endpoint, clamps piece size, and resumes seamlessly', () async {
    await Store.put(StoreKey.serverEndpoint, 'http://lan.local/api');
    await setCapability(maxAppendSize: 100);
    final server = _FakeServer();
    var lanPatches = 0;
    var refreshCalls = 0;
    final externalPatchSizes = <int>[];
    final seenHosts = <String>[];
    final wrapper = _InterceptServer(server, (request) async {
      seenHosts.add('${request.method} ${request.url.host}');
      if (request.url.host == 'lan.local' && request.method == 'PATCH') {
        lanPatches++;
        if (lanPatches == 2) {
          throw http.ClientException('Connection reset while leaving Wi-Fi');
        }
      }
      if (request.url.host == 'ext.example.test' && request.method == 'PATCH') {
        externalPatchSizes.add(request.bodyBytes.length);
      }
      return null;
    });

    final result = await runWorker(
      customWorker(
        wrapper.client,
        refreshEndpoint: () async {
          refreshCalls++;
          await Store.put(StoreKey.serverEndpoint, 'https://ext.example.test/api');
          await setCapability(maxAppendSize: 32);
          return true;
        },
      ),
    );

    expect(result.isSuccess, isTrue);
    expect(refreshCalls, 1);
    expect(seenHosts, contains('POST lan.local'));
    expect(seenHosts, contains('HEAD ext.example.test'));
    expect(seenHosts, isNot(contains('HEAD lan.local')));
    expect(externalPatchSizes, isNotEmpty);
    expect(externalPatchSizes.every((size) => size <= 32), isTrue);
    expect(server.assets[result.remoteAssetId], content);
  });

  test('PATCH stall switches endpoint and resumes instead of deferring', () async {
    await Store.put(StoreKey.serverEndpoint, 'http://lan.local/api');
    await setCapability(maxAppendSize: 100);
    final server = _FakeServer();
    final client = _StallOnceHttpClient(server);
    var refreshCalls = 0;

    final result = await runWorker(
      customWorker(
        client,
        nonFinalPatchResponseTimeout: const Duration(milliseconds: 50),
        refreshEndpoint: () async {
          refreshCalls++;
          await Store.put(StoreKey.serverEndpoint, 'https://ext.example.test/api');
          return true;
        },
      ),
    );

    expect(result.isSuccess, isTrue);
    expect(client.stalled, isTrue);
    expect(refreshCalls, 1);
    expect(client.seenHosts, contains('HEAD ext.example.test'));
    expect(server.assets[result.remoteAssetId], content);
  });

  test('PATCH stall still defers when endpoint refresh reports no change', () async {
    await Store.put(StoreKey.serverEndpoint, 'http://lan.local/api');
    await setCapability(maxAppendSize: 100);
    final server = _FakeServer();
    final client = _StallOnceHttpClient(server);
    var refreshCalls = 0;

    final result = await runWorker(
      customWorker(
        client,
        nonFinalPatchResponseTimeout: const Duration(milliseconds: 50),
        refreshEndpoint: () async {
          refreshCalls++;
          return false;
        },
      ),
    );

    expect(result.isDeferred, isTrue);
    expect(client.stalled, isTrue);
    expect(refreshCalls, 1);
  });

  test('POST create transport failure switches endpoint and retries immediately', () async {
    await Store.put(StoreKey.serverEndpoint, 'http://lan.local/api');
    final server = _FakeServer();
    var refreshCalls = 0;
    final seenHosts = <String>[];
    final wrapper = _InterceptServer(server, (request) async {
      seenHosts.add('${request.method} ${request.url.host}');
      if (request.url.host == 'lan.local' && request.method == 'POST') {
        throw http.ClientException('Network is unreachable');
      }
      return null;
    });

    final result = await runWorker(
      customWorker(
        wrapper.client,
        refreshEndpoint: () async {
          refreshCalls++;
          await Store.put(StoreKey.serverEndpoint, 'https://ext.example.test/api');
          return true;
        },
      ),
    );

    expect(result.isSuccess, isTrue);
    expect(refreshCalls, 1);
    expect(seenHosts.first, 'POST lan.local');
    expect(seenHosts, contains('POST ext.example.test'));
    expect(server.assets[result.remoteAssetId], content);
  });

  test('HEAD resume transport failure switches endpoint immediately without backoff sleep', () async {
    await Store.put(StoreKey.serverEndpoint, 'http://lan.local/api');
    final server = _FakeServer();
    final uploadId = server.seedMatchedUpload(content, storedBytes: 100);
    await seedReservation(uploadUrl: uploadId, uploadLength: content.length, checksum: _sha1Base64(content));
    var refreshCalls = 0;
    final delays = <Duration>[];
    final seenHosts = <String>[];
    final wrapper = _InterceptServer(server, (request) async {
      seenHosts.add('${request.method} ${request.url.host}');
      if (request.url.host == 'lan.local' && request.method == 'HEAD') {
        throw http.ClientException('Host unreachable');
      }
      return null;
    });

    final result = await runWorker(
      customWorker(
        wrapper.client,
        headRetryDelay: null,
        retryDelay: (duration, _) async => delays.add(duration),
        refreshEndpoint: () async {
          refreshCalls++;
          await Store.put(StoreKey.serverEndpoint, 'https://ext.example.test/api');
          return true;
        },
      ),
    );

    expect(result.isSuccess, isTrue);
    expect(refreshCalls, 1);
    expect(delays, isEmpty);
    expect(seenHosts.first, 'HEAD lan.local');
    expect(seenHosts, contains('HEAD ext.example.test'));
    expect(server.assets[result.remoteAssetId], content);
  });

  test('PATCH 502 gateway failure switches to healthy backup endpoint and resumes seamlessly', () async {
    await Store.put(StoreKey.serverEndpoint, 'https://tunnel1.example.test/api');
    await setCapability(maxAppendSize: 100);
    final server = _FakeServer();
    var tunnel1Patches = 0;
    var refreshCalls = 0;
    final seenHosts = <String>[];
    final wrapper = _InterceptServer(server, (request) async {
      seenHosts.add('${request.method} ${request.url.host}');
      if (request.url.host == 'tunnel1.example.test' && request.method == 'PATCH') {
        tunnel1Patches++;
        if (tunnel1Patches == 2) {
          return http.Response('<html>Bad Gateway</html>', 502);
        }
      }
      return null;
    });

    final result = await runWorker(
      customWorker(
        wrapper.client,
        refreshEndpoint: () async {
          refreshCalls++;
          await Store.put(StoreKey.serverEndpoint, 'https://tunnel2.example.test/api');
          return true;
        },
      ),
    );

    expect(result.isSuccess, isTrue);
    expect(refreshCalls, 1);
    expect(seenHosts, contains('POST tunnel1.example.test'));
    expect(seenHosts, contains('HEAD tunnel2.example.test'));
    expect(seenHosts, isNot(contains('HEAD tunnel1.example.test')));
    expect(server.assets[result.remoteAssetId], content);
  });

  test('throwing refreshEndpoint callback does not crash upload recovery', () async {
    final server = _FakeServer();
    var dropped = false;
    var refreshCalls = 0;
    final wrapper = _InterceptServer(server, (request) async {
      if (!dropped && request.method == 'PATCH') {
        dropped = true;
        throw http.ClientException('Transient socket drop');
      }
      return null;
    });

    final result = await runWorker(
      customWorker(
        wrapper.client,
        refreshEndpoint: () async {
          refreshCalls++;
          throw StateError('endpoint refresh failed');
        },
      ),
    );

    expect(result.isSuccess, isTrue);
    expect(refreshCalls, 1);
    expect(server.assets[result.remoteAssetId], content);
  });
}

class _FailResumableStartServer {
  _FailResumableStartServer(this.base);
  final _FakeServer base;

  MockClient get client => MockClient((request) async {
    if (request.method == 'POST' &&
        request.url.path == '/api/uploads' &&
        request.headers.containsKey('upload-complete')) {
      throw http.ClientException('simulated proxy drop after interim 104');
    }
    return base.handle(request);
  });
}

class _CorruptOnceServer {
  _CorruptOnceServer(this.base);
  final _FakeServer base;
  int corruptions = 0;
  bool _marked = false;

  MockClient get client => MockClient((request) async {
    final response = await base.handle(request);
    if (!_marked && request.method == 'POST' && request.url.path == '/api/uploads' && response.statusCode == 201) {
      final location = response.headers['location']!;
      final id = location.split('/').last;
      base.uploads[id]?.corruptNext = true;
      _marked = true;
      corruptions++;
    }
    return response;
  });
}

class _AlwaysCorruptServer {
  _AlwaysCorruptServer(this.base);
  final _FakeServer base;
  int creates = 0;

  MockClient get client => MockClient((request) async {
    if (request.method == 'POST' && request.url.path == '/api/uploads') {
      creates++;
    }
    final response = await base.handle(request);
    if (request.method == 'POST' && request.url.path == '/api/uploads' && response.statusCode == 201) {
      final id = response.headers['location']!.split('/').last;
      base.uploads[id]?.corruptAlways = true;
    }
    return response;
  });
}

class _InconsistentOnceServer {
  _InconsistentOnceServer(this.base);
  final _FakeServer base;
  bool injected = false;

  MockClient get client => MockClient((request) async {
    if (!injected && request.method == 'PATCH' && request.headers['upload-complete'] == '?1') {
      final id = request.url.path.split('/').last;
      final upload = base.uploads[id];
      if (upload != null && !upload.complete) {
        upload.inconsistentNext = true;
        injected = true;
      }
    }
    return base.handle(request);
  });
}

class _OffsetMismatchOnceServer {
  _OffsetMismatchOnceServer(this.base);
  final _FakeServer base;
  bool injected = false;

  MockClient get client => MockClient((request) async {
    if (!injected && request.method == 'PATCH' && request.headers['upload-complete'] == '?0') {
      final id = request.url.path.split('/').last;
      final upload = base.uploads[id];
      if (upload != null && !upload.complete && upload.bytes.isNotEmpty) {
        upload.offsetMismatchNext = true;
        injected = true;
      }
    }
    return base.handle(request);
  });
}

class _CreateInconsistentOnceServer {
  _CreateInconsistentOnceServer(this.base);
  final _FakeServer base;
  bool injected = false;

  MockClient get client => MockClient((request) async {
    if (!injected &&
        request.method == 'POST' &&
        request.url.path == '/api/uploads' &&
        request.headers.containsKey('upload-complete')) {
      injected = true;
      return http.Response(
        jsonEncode({'type': 'https://iana.org/assignments/http-problem-types#inconsistent-upload-length'}),
        400,
      );
    }
    return base.handle(request);
  });
}

class _Interim104CreateServer {
  _Interim104CreateServer(this.base);
  final _FakeServer base;
  bool injected = false;

  MockClient get client => MockClient((request) async {
    if (!injected &&
        request.method == 'POST' &&
        request.url.path == '/api/uploads' &&
        request.headers.containsKey('upload-complete')) {
      injected = true;
      return http.Response('', 104, headers: {'location': '/api/uploads/ignored'});
    }
    return base.handle(request);
  });
}

class _InterceptServer {
  _InterceptServer(this.base, this.intercept);

  final _FakeServer base;
  final Future<http.Response?> Function(http.Request request) intercept;

  MockClient get client => MockClient((request) async {
    final response = await intercept(request);
    if (response != null) {
      return response;
    }
    return base.handle(request);
  });
}

class _StallOnceHttpClient extends http.BaseClient {
  _StallOnceHttpClient(this.base);

  final _FakeServer base;
  final List<String> seenHosts = [];
  bool stalled = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    seenHosts.add('${request.method} ${request.url.host}');
    final bytes = await request.finalize().toBytes();
    if (!stalled && request.method == 'PATCH' && request.url.host == 'lan.local' && bytes.isNotEmpty) {
      stalled = true;
      await (request as http.Abortable).abortTrigger;
      throw http.RequestAbortedException(request.url);
    }
    final materialized = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = bytes;
    final response = await base.handle(materialized);
    return http.StreamedResponse(
      Stream<List<int>>.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
      request: request,
    );
  }
}

Future<File> _sparseFile(Directory dir, String name, int length) async {
  final file = File('${dir.path}/$name');
  final raf = await file.open(mode: FileMode.write);
  try {
    await raf.truncate(length);
  } finally {
    await raf.close();
  }
  return file;
}

class _UnreadableFile extends _RangedReadsFile {
  _UnreadableFile(super._delegate);

  @override
  String get path => '${super.path}.missing';
}

class _RangedReadsFile implements File {
  _RangedReadsFile(this._delegate);

  final File _delegate;
  int wholeFileReads = 0;

  @override
  String get path => _delegate.path;

  @override
  Future<FileStat> stat() {
    // ignore: avoid_slow_async_io
    return _delegate.stat();
  }

  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    if (start == null) {
      wholeFileReads++;
    }
    return _delegate.openRead(start, end);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
