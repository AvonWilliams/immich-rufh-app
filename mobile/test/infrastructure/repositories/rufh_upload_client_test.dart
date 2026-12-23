import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/rufh_upload_client.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:logging/logging.dart';

const _endpoint = 'http://demo.immich.app/api';

const _assetData = RufhAssetData(
  originalFileName: 'photo.jpg',
  fileCreatedAt: '2024-01-01T00:00:00.000Z',
  fileModifiedAt: '2024-01-01T00:00:00.000Z',
);

void main() {
  late Drift db;
  late File file;
  late Directory tempDir;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db), listenUpdates: false);
    tempDir = Directory.systemTemp.createTempSync('rufh_client_test');
    file = File('${tempDir.path}/photo.bin')..writeAsBytesSync(List<int>.generate(128, (i) => i));
  });

  tearDownAll(() async {
    await Store.clear();
    await db.close();
    tempDir.deleteSync(recursive: true);
  });

  setUp(() async {
    await Store.clear();
    await Store.put(StoreKey.serverEndpoint, _endpoint);
  });

  MockClient clientReturning(int status, {Map<String, String> headers = const {}, String body = ''}) {
    return MockClient((request) async => http.Response(body, status, headers: headers));
  }

  group('create', () {
    test('sends native v4 headers and maps 201 to created with offset 0', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response('', 201, headers: {'location': '$_endpoint/uploads/uuid-1'});
      });
      final sut = RufhUploadClient(httpClient: client);

      final result = await sut.create(
        totalBytes: 128,
        base64Sha1: 'qZk+NkcGgWq6PiVxeFDCbJzQ2J0=',
        assetData: _assetData,
      );

      expect(result.status, RufhStatus.created);
      expect(result.uploadId, 'uuid-1');
      expect(result.offset, 0);
      expect(captured.method, 'POST');
      expect(captured.url.toString(), '$_endpoint/uploads');
      expect(captured.headers['upload-length'], '128');
      expect(captured.headers['upload-complete'], '?0');
      expect(captured.headers['upload-draft-interop-version'], '11');
      expect(captured.headers['repr-digest'], 'sha=:qZk+NkcGgWq6PiVxeFDCbJzQ2J0=:');
      expect(
        captured.headers['x-immich-asset-data'],
        'original-file-name="photo.jpg", '
        'file-created-at="2024-01-01T00:00:00.000Z", file-modified-at="2024-01-01T00:00:00.000Z"',
      );
      expect(captured.headers['x-immich-asset-data'], isNot(contains('device-')));
      expect(captured.headers['x-immich-asset-data'], isNot(contains('metadata')));
    });

    test('treats an interim 104 response as a failed start for fallback', () async {
      final client = clientReturning(
        104,
        headers: {'location': '/api/uploads/uuid-104', 'upload-limit': 'min-size=1, max-age=60'},
      );
      final result = await RufhUploadClient(
        httpClient: client,
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(result.status, RufhStatus.failure);
      expect(result.statusCode, 104);
    });

    test('malformed Location header does not crash create', () async {
      final client = clientReturning(201, headers: {'location': '/'});
      final result = await RufhUploadClient(
        httpClient: client,
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(result.status, RufhStatus.created);
      expect(result.uploadId, isNull);
    });

    test('createConventional posts full file body without upload-complete', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(jsonEncode({'id': 'asset-conv', 'status': 'created'}), 200);
      });
      final sut = RufhUploadClient(httpClient: client);
      final result = await sut.createConventional(
        file: file,
        totalBytes: 128,
        base64Sha1: 'qZk+NkcGgWq6PiVxeFDCbJzQ2J0=',
        assetData: _assetData,
      );

      expect(result.status, RufhStatus.completed);
      expect(result.assetId, 'asset-conv');
      expect(captured.url.toString(), '$_endpoint/uploads');
      expect(captured.headers.containsKey('upload-complete'), isFalse);
      expect(captured.headers['content-type'], 'application/octet-stream');
      expect(captured.headers['upload-length'], '128');
      expect(captured.headers['repr-digest'], 'sha=:qZk+NkcGgWq6PiVxeFDCbJzQ2J0=:');
      expect(captured.headers['x-immich-asset-data'], contains('original-file-name="photo.jpg"'));
      expect(captured.bodyBytes, List<int>.generate(128, (i) => i));
    });

    test('createConventional maps 413 to failure and 404 to legacy fallback', () async {
      final tooLarge = await RufhUploadClient(
        httpClient: clientReturning(413),
      ).createConventional(file: file, totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(tooLarge.status, RufhStatus.failure);
      expect(tooLarge.statusCode, 413);
      final missing = await RufhUploadClient(
        httpClient: clientReturning(404),
      ).createConventional(file: file, totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(missing.status, RufhStatus.legacyFallback);
    });

    test('createConventional treats 200 HTML body as failure', () async {
      final result = await RufhUploadClient(
        httpClient: clientReturning(200, body: '<html><body>Login Required</body></html>'),
      ).createConventional(file: file, totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(result.status, RufhStatus.failure);
      expect(result.statusCode, 200);
      expect(result.detail, 'Server returned 200 without a valid asset id');
    });

    test('maps 200 to completed terminal regardless of upload-complete header', () async {
      final client = clientReturning(
        200,
        headers: {'upload-complete': '?0'},
        body: jsonEncode({'id': 'asset-1', 'status': 'duplicate'}),
      );
      final result = await RufhUploadClient(
        httpClient: client,
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(result.status, RufhStatus.completed);
      expect(result.assetId, 'asset-1');
    });

    test('treats 200 HTML body as failure instead of completion', () async {
      final html = await RufhUploadClient(
        httpClient: clientReturning(200, body: '<html><body>Login Required</body></html>'),
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(html.status, RufhStatus.failure);
      expect(html.statusCode, 200);
      expect(html.detail, 'Server returned 200 without a valid asset id');

      final emptyId = await RufhUploadClient(
        httpClient: clientReturning(200, body: jsonEncode({'id': ''})),
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(emptyId.status, RufhStatus.failure);
      expect(emptyId.statusCode, 200);
    });

    test('maps 429 to tooManyUploads with Retry-After', () async {
      final result = await RufhUploadClient(
        httpClient: clientReturning(429, headers: {'retry-after': '3'}),
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(result.status, RufhStatus.tooManyUploads);
      expect(result.retryAfterSeconds, 3);
      expect(result.statusCode, 429);
    });

    test('maps error responses', () async {
      Future<RufhStatus> statusFor(int status, String body) async {
        final client = clientReturning(status, body: body);
        final result = await RufhUploadClient(
          httpClient: client,
        ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
        return result.status;
      }

      expect(
        await statusFor(409, jsonEncode({'message': 'Another upload of this file is in progress'})),
        RufhStatus.conflict,
      );
      expect(await statusFor(404, ''), RufhStatus.legacyFallback);
      expect(await statusFor(405, ''), RufhStatus.legacyFallback);
      expect(
        await statusFor(
          400,
          jsonEncode({'type': 'https://iana.org/assignments/http-problem-types#inconsistent-upload-length'}),
        ),
        RufhStatus.inconsistentLength,
      );
      expect(await statusFor(400, jsonEncode({'message': 'Quota has been exceeded!'})), RufhStatus.quotaExceeded);
      expect(await statusFor(503, ''), RufhStatus.busy);
    });
  });

  test('append throws FileSystemException before sending when file is missing', () async {
    final missing = File('${tempDir.path}/nope.bin');
    final client = clientReturning(204);
    await expectLater(
      () => RufhUploadClient(
        httpClient: client,
      ).append(uploadId: 'u1', offset: 0, file: missing, start: 0, end: 9, isLast: false),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('append throws FileSystemException when the file shrank below the range', () async {
    final client = clientReturning(204);
    await expectLater(
      () => RufhUploadClient(
        httpClient: client,
      ).append(uploadId: 'u1', offset: 0, file: file, start: 0, end: 500, isLast: false),
      throwsA(isA<FileSystemException>().having((error) => error.message, 'message', contains('shrunk'))),
    );
  });

  test('append surfaces mid-stream FileSystemException from reads', () async {
    final failing = _FailingReadFile(file);
    final client = clientReturning(204);
    await expectLater(
      () => RufhUploadClient(
        httpClient: client,
      ).append(uploadId: 'u1', offset: 0, file: failing, start: 0, end: 63, isLast: false),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('append returns stalled when a non-final PATCH response never arrives', () async {
    final stall = Completer<http.Response>();
    final client = MockClient((request) async => stall.future);
    final sut = RufhUploadClient(httpClient: client, nonFinalPatchResponseTimeout: const Duration(milliseconds: 50));
    final watch = Stopwatch()..start();
    final result = await sut.append(uploadId: 'u1', offset: 0, file: file, start: 0, end: 9, isLast: false);
    watch.stop();

    expect(result.status, RufhStatus.stalled);
    expect(result.detail, contains('no response'));
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    stall.complete(http.Response('', 204, headers: {'upload-offset': '10'}));
  });

  test('abort and timeout listeners are removed after create completes', () async {
    final trigger = Completer<void>();
    final client = clientReturning(201, headers: {'location': '$_endpoint/uploads/u1'});
    final sut = RufhUploadClient(httpClient: client);
    final result = await sut.create(
      totalBytes: 128,
      base64Sha1: 'AAAA',
      assetData: _assetData,
      abortTrigger: trigger.future,
    );
    expect(result.status, RufhStatus.created);
    expect(sut.cancelListenerCountForTest(trigger.future), 0);
  });

  test('createConventional streams the bounded file range and surfaces read errors', () async {
    final recording = _RecordingFile(file);
    final client = MockClient((request) async => http.Response(jsonEncode({'id': 'asset-conv'}), 200));
    final result = await RufhUploadClient(
      httpClient: client,
    ).createConventional(file: recording, totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
    expect(result.status, RufhStatus.completed);
    expect(recording.readRanges, [(0, 128)]);

    final failing = _FailingReadFile(file);
    await expectLater(
      () => RufhUploadClient(
        httpClient: client,
      ).createConventional(file: failing, totalBytes: 64, base64Sha1: 'AAAA', assetData: _assetData),
      throwsA(isA<FileSystemException>()),
    );
  });

  group('request body follows the network speed', () {
    final uploads = <String, Future<RufhResult> Function(RufhUploadClient client, File file)>{
      'append': (client, file) =>
          client.append(uploadId: 'u1', offset: 0, file: file, start: 0, end: _ChunkedFile.size - 1, isLast: false),
      'createConventional': (client, file) => client.createConventional(
        file: file,
        totalBytes: _ChunkedFile.size,
        base64Sha1: 'AAAA',
        assetData: _assetData,
      ),
    };

    for (final MapEntry(key: name, value: upload) in uploads.entries) {
      test('$name does not read ahead while the network is busy', () async {
        final source = _ChunkedFile(File('${tempDir.path}/chunked.bin')..writeAsBytesSync(_ChunkedFile.content));
        final network = _PausingClient(status: name == 'append' ? 204 : 200);

        final result = upload(RufhUploadClient(httpClient: network), source);
        await network.paused.future;
        await pumpEventQueue();

        expect(source.chunksRead, lessThanOrEqualTo(2));

        network.resume();
        expect((await result).status, name == 'append' ? RufhStatus.appended : RufhStatus.completed);
        expect(network.received, _ChunkedFile.content);
      });

      test('$name stops reading the file when the request is given up', () async {
        final source = _ChunkedFile(File('${tempDir.path}/chunked.bin')..writeAsBytesSync(_ChunkedFile.content));
        final network = _PausingClient(status: 500);

        final result = upload(RufhUploadClient(httpClient: network), source);
        await network.paused.future;
        await network.giveUp();
        await result;
        await pumpEventQueue();

        expect(source.closed, isTrue);
        expect(source.chunksRead, lessThanOrEqualTo(2));
      });
    }
  });

  group('bounded parsing', () {
    test('long error messages are truncated and control characters removed', () async {
      final longMessage = '${'A' * 100000}\n\tB';
      final client = clientReturning(400, body: jsonEncode({'message': longMessage}));
      final result = await RufhUploadClient(
        httpClient: client,
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(result.status, RufhStatus.failure);
      expect(result.detail, isNotNull);
      expect(result.detail!.length, lessThanOrEqualTo(204));
      expect(result.detail, isNot(contains('\n')));
      expect(result.detail, isNot(contains('\t')));
    });

    test('Retry-After is floored at 1s and capped at 300s', () async {
      Future<int?> retryAfter(String value) async {
        final client = clientReturning(503, headers: {'retry-after': value});
        final result = await RufhUploadClient(
          httpClient: client,
        ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
        expect(result.status, RufhStatus.busy);
        return result.retryAfterSeconds;
      }

      expect(await retryAfter('0'), 1);
      expect(await retryAfter('9999999'), 300);
    });

    test('Retry-After ignores HTTP-date and invalid values gracefully', () async {
      final date = HttpDate.format(DateTime.now().toUtc().add(const Duration(seconds: 30)));
      final dated = await RufhUploadClient(
        httpClient: clientReturning(503, headers: {'retry-after': date}),
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(dated.status, RufhStatus.busy);
      expect(dated.retryAfterSeconds, isNull);

      final invalid = await RufhUploadClient(
        httpClient: clientReturning(503, headers: {'retry-after': 'not-a-date'}),
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(invalid.status, RufhStatus.busy);
      expect(invalid.retryAfterSeconds, isNull);
    });
  });

  group('append', () {
    test('streams the file range and maps 204 appended with offset', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response('', 204, headers: {'upload-offset': '64'});
      });
      final sut = RufhUploadClient(httpClient: client);

      final result = await sut.append(uploadId: 'upload-1', offset: 0, file: file, start: 0, end: 63, isLast: false);

      expect(result.status, RufhStatus.appended);
      expect(result.offset, 64);
      expect(captured.method, 'PATCH');
      expect(captured.url.toString(), '$_endpoint/uploads/upload-1');
      expect(captured.headers['content-type'], rufhPatchContentType);
      expect(captured.headers['upload-offset'], '0');
      expect(captured.headers['upload-complete'], '?0');
      expect(captured.bodyBytes, List<int>.generate(64, (i) => i));
    });

    test('maps 200 completed, 409 offset mismatch, 400 checksum/length', () async {
      Future<RufhResult> run(int status, {Map<String, String> headers = const {}, String body = ''}) {
        final client = clientReturning(status, headers: headers, body: body);
        return RufhUploadClient(
          httpClient: client,
        ).append(uploadId: 'upload-1', offset: 64, file: file, start: 64, end: 127, isLast: true);
      }

      final completed = await run(200, body: jsonEncode({'id': 'asset-1', 'status': 'created'}));
      expect(completed.status, RufhStatus.completed);
      expect(completed.assetId, 'asset-1');

      final mismatch = await run(409, headers: {'upload-offset': '32'});
      expect(mismatch.status, RufhStatus.offsetMismatch);
      expect(mismatch.offset, 32);

      final checksum = await run(400, body: jsonEncode({'message': 'File on server does not match provided checksum'}));
      expect(checksum.status, RufhStatus.checksumMismatch);

      final length = await run(
        400,
        body: jsonEncode({'type': 'https://iana.org/assignments/http-problem-types#inconsistent-upload-length'}),
      );
      expect(length.status, RufhStatus.inconsistentLength);

      final notFound = await run(404, body: jsonEncode({'message': 'Asset not found'}));
      expect(notFound.status, RufhStatus.notFound);
    });

    test('treats 200 with HTML body as failure instead of completion', () async {
      final result = await RufhUploadClient(
        httpClient: clientReturning(200, body: '<html><body>Login Required</body></html>'),
      ).append(uploadId: 'upload-1', offset: 64, file: file, start: 64, end: 127, isLast: true);
      expect(result.status, RufhStatus.failure);
      expect(result.statusCode, 200);
      expect(result.detail, 'Server returned 200 without a valid asset id');
    });

    test('maps 429 to busy with Retry-After', () async {
      final result = await RufhUploadClient(
        httpClient: clientReturning(429, headers: {'retry-after': '4'}),
      ).append(uploadId: 'upload-1', offset: 64, file: file, start: 64, end: 127, isLast: true);
      expect(result.status, RufhStatus.busy);
      expect(result.retryAfterSeconds, 4);
      expect(result.statusCode, 429);
    });
  });

  group('getOffset', () {
    test('maps 204 incomplete and complete', () async {
      final incomplete = await RufhUploadClient(
        httpClient: clientReturning(
          204,
          headers: {'upload-offset': '64', 'upload-length': '128', 'upload-complete': '?0'},
        ),
      ).getOffset(uploadId: 'upload-1');
      expect(incomplete.status, RufhStatus.appended);
      expect(incomplete.offset, 64);
      expect(incomplete.uploadLength, 128);

      final complete = await RufhUploadClient(
        httpClient: clientReturning(
          204,
          headers: {'upload-offset': '128', 'upload-length': '128', 'upload-complete': '?1'},
        ),
      ).getOffset(uploadId: 'upload-1');
      expect(complete.status, RufhStatus.completed);
      expect(complete.offset, 128);
    });

    test('maps 404 and other failures without treating 400 as completed', () async {
      final notFound = await RufhUploadClient(httpClient: clientReturning(404)).getOffset(uploadId: 'upload-1');
      expect(notFound.status, RufhStatus.notFound);
      final bad = await RufhUploadClient(httpClient: clientReturning(400)).getOffset(uploadId: 'upload-1');
      expect(bad.status, RufhStatus.failure);
    });

    test('maps 429 and 503 to busy with Retry-After', () async {
      final busy503 = await RufhUploadClient(
        httpClient: clientReturning(503, headers: {'retry-after': '7'}),
      ).getOffset(uploadId: 'upload-1');
      expect(busy503.status, RufhStatus.busy);
      expect(busy503.retryAfterSeconds, 7);

      final busy429 = await RufhUploadClient(
        httpClient: clientReturning(429, headers: {'retry-after': '0'}),
      ).getOffset(uploadId: 'upload-1');
      expect(busy429.status, RufhStatus.busy);
      expect(busy429.retryAfterSeconds, 1);
    });
  });

  group('cancel', () {
    test('maps 204/404/400 completed/other', () async {
      Future<RufhCancelResult> cancel(int status, {String body = ''}) async {
        final client = clientReturning(status, body: body);
        return RufhUploadClient(httpClient: client).cancel(uploadId: 'upload-1');
      }

      expect(await cancel(204), RufhCancelResult.removed);
      expect(await cancel(404), RufhCancelResult.removed);
      expect(
        await cancel(400, body: jsonEncode({'message': 'Upload is already complete'})),
        RufhCancelResult.alreadyCompleted,
      );
      expect(await cancel(500), RufhCancelResult.unknown);
    });
  });

  test('putMobileAppMetadata sends items payload', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response('', 204);
    });
    final ok = await RufhUploadClient(httpClient: client).putMobileAppMetadata('asset-1', {'iCloudId': 'cloud-1'});
    expect(ok, isTrue);
    expect(captured.method, 'PUT');
    expect(captured.url.toString(), '$_endpoint/assets/asset-1/metadata');
    expect(jsonDecode(captured.body), {
      'items': [
        {
          'key': 'mobile-app',
          'value': {'iCloudId': 'cloud-1'},
        },
      ],
    });
  });

  test('putMobileAppMetadata sends custom key and accepts abortTrigger', () async {
    late http.Request captured;
    final trigger = Completer<void>();
    final client = MockClient((request) async {
      captured = request;
      return http.Response('', 204);
    });
    final ok = await RufhUploadClient(
      httpClient: client,
    ).putMobileAppMetadata('asset-1', {'iCloudId': 'cloud-1'}, abortTrigger: trigger.future, key: 'custom-key');
    expect(ok, isTrue);
    expect(jsonDecode(captured.body), {
      'items': [
        {
          'key': 'custom-key',
          'value': {'iCloudId': 'cloud-1'},
        },
      ],
    });
  });

  test('putMobileAppMetadata returns false promptly on timeout', () async {
    final client = MockClient((request) => Completer<http.Response>().future);
    final sut = RufhUploadClient(httpClient: client, headTimeout: const Duration(milliseconds: 30));
    final watch = Stopwatch()..start();
    final ok = await sut.putMobileAppMetadata('asset-1', {'x': 1});
    watch.stop();
    expect(ok, isFalse);
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  });

  group('sanitizeRufhDetail (H2/HARD-25)', () {
    test('scrubs URLs, bare hostnames, host:port, IPv4 and IPv6', () {
      final sanitized = sanitizeRufhDetail(
        'Failed to reach https://private.example.com/api on 192.0.2.1:2283 '
        'and nas.home.lan:443 via 2001:db8::1 and fe80::1%eth0',
      );
      expect(sanitized, isNot(contains('private.example.com')));
      expect(sanitized, isNot(contains('192.0.2.1')));
      expect(sanitized, isNot(contains('nas.home.lan')));
      expect(sanitized, isNot(contains('2001:db8::1')));
      expect(sanitized, isNot(contains('fe80::1')));
      expect(sanitized, contains('[URL]'));
      expect(sanitized, contains('[IP]'));
      expect(sanitized, contains('[HOST]'));
    });

    test('scrubs Failed host lookup, Failed to connect and local file paths', () {
      final lookup = sanitizeRufhDetail("Failed host lookup: 'private.home.lan'");
      expect(lookup, isNot(contains('private.home.lan')));
      expect(lookup, contains('[HOST]'));

      final connect = sanitizeRufhDetail('Failed to connect to private.home.lan/203.0.113.1:2283');
      expect(connect, isNot(contains('private.home.lan')));
      expect(connect, isNot(contains('203.0.113.1')));
      expect(connect, contains('[HOST]'));

      final path = sanitizeRufhDetail("FileSystemException: Cannot open, path = '/data/user/0/app/photo.jpg'");
      expect(path, isNot(contains('/data/user/0')));
      expect(path, isNot(contains('photo.jpg')));
      expect(path, contains('[PATH]'));

      final windows = sanitizeRufhDetail(r'Cannot open C:\Users\owner\Pictures\photo.jpg');
      expect(windows, isNot(contains('Users')));
      expect(windows, contains('[PATH]'));
    });

    test('rufh_upload_client error details never leak hostnames or IPs', () async {
      final body = jsonEncode({
        'message':
            'Proxy at https://private.example.com/api could not reach nas.home.lan:443 '
            '(203.0.113.1 or 2001:db8::1) for /data/user/0/app/photo.jpg',
      });
      final result = await RufhUploadClient(
        httpClient: clientReturning(400, body: body),
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(result.status, RufhStatus.failure);
      expect(result.detail, isNotNull);
      expect(result.detail, isNot(contains('private.example.com')));
      expect(result.detail, isNot(contains('nas.home.lan')));
      expect(result.detail, isNot(contains('203.0.113.1')));
      expect(result.detail, isNot(contains('2001:db8::1')));
      expect(result.detail, isNot(contains('/data/user/0')));

      final exceptionClient = MockClient((request) async {
        throw http.ClientException("Failed host lookup: 'private.home.lan'");
      });
      final exceptionResult = await RufhUploadClient(
        httpClient: exceptionClient,
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(exceptionResult.status, RufhStatus.failure);
      expect(exceptionResult.detail, isNot(contains('private.home.lan')));
      expect(exceptionResult.detail, contains('[HOST]'));
    });

    test('rufh_upload_client logs sanitized metadata failures', () async {
      final records = <LogRecord>[];
      final level = Logger.root.level;
      Logger.root.level = Level.ALL;
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(() async {
        await subscription.cancel();
        Logger.root.level = level;
      });
      final client = MockClient((request) async {
        throw http.ClientException('Failed to connect to private.home.lan/203.0.113.1:2283');
      });
      final sut = RufhUploadClient(httpClient: client, headTimeout: const Duration(milliseconds: 100));
      expect(await sut.putMobileAppMetadata('asset-1', {'x': 1}), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(records, isNotEmpty);
      for (final record in records) {
        expect(record.message, isNot(contains('private.home.lan')));
        expect(record.message, isNot(contains('203.0.113.1')));
      }
    });
  });

  group('H3 strict upload and asset id validation', () {
    test('rejects traversal Location headers on create', () async {
      for (final location in ['/api/uploads/..', '/api/uploads/a%2F..%2Fusers', '/api/uploads/%2e%2e/users']) {
        final result = await RufhUploadClient(
          httpClient: clientReturning(201, headers: {'location': location}),
        ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
        expect(result.status, RufhStatus.created, reason: location);
        expect(result.uploadId, isNull, reason: location);
      }
    });

    test('accepts a valid Location id with query parameters', () async {
      final result = await RufhUploadClient(
        httpClient: clientReturning(201, headers: {'location': '$_endpoint/uploads/uuid-1?token=abc'}),
      ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
      expect(result.status, RufhStatus.created);
      expect(result.uploadId, 'uuid-1');
    });

    test('rejects traversal and malformed asset ids in 200 responses', () async {
      for (final id in ['../users', 'a/../b', '', '.', '..', 'a' * 129, 'bad id', '100%']) {
        final result = await RufhUploadClient(
          httpClient: clientReturning(200, body: jsonEncode({'id': id})),
        ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
        expect(result.status, RufhStatus.failure, reason: id);
        expect(result.statusCode, 200);
        expect(result.detail, 'Server returned 200 without a valid asset id');
      }
      final appendResult = await RufhUploadClient(
        httpClient: clientReturning(200, body: jsonEncode({'id': '../users'})),
      ).append(uploadId: 'upload-1', offset: 64, file: file, start: 64, end: 127, isLast: true);
      expect(appendResult.status, RufhStatus.failure);
      expect(appendResult.statusCode, 200);
    });

    test('rejects invalid ids before sending any request', () async {
      var requests = 0;
      final client = MockClient((request) async {
        requests += 1;
        return http.Response('', 204);
      });
      final sut = RufhUploadClient(httpClient: client);
      for (final id in ['..', '../users', 'a/b', r'a\b', '', 'bad id', 'a' * 129]) {
        final append = await sut.append(uploadId: id, offset: 0, file: file, start: 0, end: 9, isLast: false);
        expect(append.status, RufhStatus.failure, reason: 'append $id');
        final head = await sut.getOffset(uploadId: id);
        expect(head.status, RufhStatus.failure, reason: 'head $id');
        expect(await sut.cancel(uploadId: id), RufhCancelResult.unknown, reason: 'cancel $id');
        expect(await sut.putMobileAppMetadata(id, {'x': 1}), isFalse, reason: 'metadata $id');
      }
      expect(requests, 0);
    });

    test('isValidRufhId enforces the allowed character set and length', () {
      for (final id in ['uuid-1', 'Upload_1.2', 'A' * 128]) {
        expect(isValidRufhId(id), isTrue, reason: id);
      }
      for (final id in ['', '.', '..', 'a/b', r'a\b', 'a b', 'a?b', 'a#b', 'a%2Fb', 'A' * 129]) {
        expect(isValidRufhId(id), isFalse, reason: id);
      }
    });
  });

  test('all RUFH requests disable redirect following (M1/HARD-21)', () async {
    final seen = <(String, bool)>[];
    final client = MockClient((request) async {
      seen.add((request.method, request.followRedirects));
      switch (request.method) {
        case 'POST':
          if (request.headers.containsKey('upload-complete')) {
            return http.Response('', 201, headers: {'location': '$_endpoint/uploads/u1'});
          }
          return http.Response(jsonEncode({'id': 'asset-conv'}), 200);
        case 'PATCH':
          return http.Response('', 204, headers: {'upload-offset': '64'});
        case 'HEAD':
          return http.Response('', 204, headers: {'upload-offset': '0', 'upload-length': '128'});
        case 'DELETE':
          return http.Response('', 204);
        case 'PUT':
          return http.Response('', 204);
      }
      return http.Response('', 404);
    });
    final sut = RufhUploadClient(httpClient: client);

    await sut.create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
    await sut.createConventional(file: file, totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData);
    await sut.append(uploadId: 'u1', offset: 0, file: file, start: 0, end: 63, isLast: false);
    await sut.getOffset(uploadId: 'u1');
    await sut.cancel(uploadId: 'u1');
    await sut.putMobileAppMetadata('asset-1', {'x': 1});

    expect(seen.map((entry) => entry.$1).toSet(), {'POST', 'PATCH', 'HEAD', 'DELETE', 'PUT'});
    expect(seen, hasLength(6));
    expect(seen.every((entry) => entry.$2 == false), isTrue);
  });

  test('bounded drain completes promptly for an endless 201 response (M2/HARD-24)', () async {
    Stream<List<int>> endless() async* {
      while (true) {
        yield List<int>.filled(32 * 1024, 7);
      }
    }

    final client = _StreamingClient(
      (_) async => http.StreamedResponse(endless(), 201, headers: {'location': '$_endpoint/uploads/u1'}),
    );
    final result = await RufhUploadClient(
      httpClient: client,
    ).create(totalBytes: 128, base64Sha1: 'AAAA', assetData: _assetData).timeout(const Duration(seconds: 2));
    expect(result.status, RufhStatus.created);
    expect(result.uploadId, 'u1');
  });
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => handler(request);
}

class _FailingReadFile implements File {
  _FailingReadFile(this._delegate);

  final File _delegate;

  @override
  String get path => _delegate.path;

  @override
  Future<FileStat> stat() {
    // ignore: avoid_slow_async_io
    return _delegate.stat();
  }

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    yield List<int>.filled(16, 7);
    throw FileSystemException('Simulated mid-stream read failure', path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingFile implements File {
  _RecordingFile(this._delegate);

  final File _delegate;
  final List<(int?, int?)> readRanges = [];

  @override
  String get path => _delegate.path;

  @override
  Future<FileStat> stat() {
    // ignore: avoid_slow_async_io
    return _delegate.stat();
  }

  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    readRanges.add((start, end));
    return _delegate.openRead(start, end);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ChunkedFile implements File {
  _ChunkedFile(this._delegate);

  static const _chunkSize = 1024;
  static const _chunkCount = 64;
  static const size = _chunkSize * _chunkCount;
  static final content = List<int>.generate(size, (i) => (i ~/ _chunkSize + i) % 256);

  final File _delegate;
  int chunksRead = 0;
  bool closed = false;

  @override
  String get path => _delegate.path;

  @override
  Future<FileStat> stat() {
    // ignore: avoid_slow_async_io
    return _delegate.stat();
  }

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    try {
      for (var i = 0; i < _chunkCount; i++) {
        chunksRead++;
        yield content.sublist(i * _chunkSize, (i + 1) * _chunkSize);
      }
    } finally {
      closed = true;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PausingClient extends http.BaseClient {
  _PausingClient({required this.status});

  final int status;
  final paused = Completer<void>();
  final received = <int>[];
  final _done = Completer<void>();
  late final StreamSubscription<List<int>> _body;

  void resume() => _body.resume();

  Future<void> giveUp() async {
    await _body.cancel();
    _done.complete();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _body = request.finalize().listen(
      (chunk) {
        received.addAll(chunk);
        if (!paused.isCompleted) {
          _body.pause();
          paused.complete();
        }
      },
      onDone: _done.complete,
      onError: _done.completeError,
    );
    await _done.future;
    return http.StreamedResponse(
      Stream.value(utf8.encode(status == 200 ? jsonEncode({'id': 'asset-1'}) : '')),
      status,
      headers: {'upload-offset': '${received.length}'},
    );
  }
}
