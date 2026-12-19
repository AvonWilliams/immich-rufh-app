import 'dart:async';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/services/upload/upload_capability.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';

void main() {
  late Drift db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db), listenUpdates: false);
  });

  tearDownAll(() async {
    await Store.clear();
    await db.close();
  });

  setUp(() async {
    await Store.clear();
    await Store.put(StoreKey.serverEndpoint, 'http://demo.immich.app/api');
    UploadCapabilityService.resetRevalidationMarker();
  });

  test('parses Upload-Limit header directives', () {
    final limits = parseUploadLimit('max-size=2000000, min-size=1, max-append-size=2097152, max-age=3600');
    expect(limits.maxSize, 2000000);
    expect(limits.minSize, 1);
    expect(limits.maxAppendSize, 2097152);
    expect(limits.maxAgeSeconds, 3600);
    expect(parseUploadLimit('min-size=1, max-age=259200').maxAppendSize, isNull);
    expect(parseUploadLimit('garbage').maxAppendSize, isNull);
  });

  test('clamps max-append-size below the 1 MiB floor (M2/HARD-24)', () async {
    expect(parseUploadLimit('max-append-size=1').maxAppendSize, 1048576);
    expect(parseUploadLimit('max-append-size=500').maxAppendSize, 1048576);
    expect(parseUploadLimit('max-append-size=1048575').maxAppendSize, 1048576);
    expect(parseUploadLimit('max-append-size=1048576').maxAppendSize, 1048576);
    expect(parseUploadLimit('max-append-size=1048577').maxAppendSize, 1048577);

    final client = MockClient(
      (request) async => http.Response(
        '',
        200,
        headers: {'accept-patch': 'application/partial-upload', 'upload-limit': 'max-append-size=1'},
      ),
    );
    final sut = UploadCapabilityService(client: client);
    final capability = await sut.detect();
    expect(capability.maxAppendSize, 1048576);
    expect(sut.cached()?.maxAppendSize, 1048576);
  });

  test('probe disables redirects and drains an endless response stream (M1/M2)', () async {
    Stream<List<int>> endless() async* {
      while (true) {
        yield List<int>.filled(32 * 1024, 0);
      }
    }

    bool? followRedirects;
    final client = _StreamingClient((request) {
      followRedirects = request.followRedirects;
      return Future.value(
        http.StreamedResponse(endless(), 200, headers: {'accept-patch': 'application/partial-upload'}),
      );
    });
    final capability = await UploadCapabilityService(client: client).detect().timeout(const Duration(seconds: 2));
    expect(followRedirects, isFalse);
    expect(capability.protocol, UploadProtocol.immichV4);
  });

  test('detect probes OPTIONS /uploads and caches immichV4 capability', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        '',
        200,
        headers: {
          'accept-patch': 'application/partial-upload',
          'upload-limit': 'min-size=1, max-append-size=1048576, max-age=60',
        },
      );
    });
    final sut = UploadCapabilityService(client: client);

    final capability = await sut.detect();

    expect(captured.method, 'OPTIONS');
    expect(captured.url.toString(), 'http://demo.immich.app/api/uploads');
    expect(captured.followRedirects, isFalse);
    expect(capability.protocol, UploadProtocol.immichV4);
    expect(capability.maxAppendSize, 1048576);
    expect(capability.minSize, 1);
    expect(sut.cached()?.protocol, UploadProtocol.immichV4);
  });

  test('detect maps 404 to legacy', () async {
    final client = MockClient((request) async => http.Response('', 404));
    final sut = UploadCapabilityService(client: client);
    final capability = await sut.detect();
    expect(capability.protocol, UploadProtocol.legacy);
    expect(sut.cached()?.protocol, UploadProtocol.legacy);
  });

  test('inconclusive probe keeps previous native cache', () async {
    final good = MockClient(
      (request) async =>
          http.Response('', 200, headers: {'accept-patch': 'application/partial-upload', 'upload-limit': 'min-size=1'}),
    );
    final sutGood = UploadCapabilityService(client: good);
    await sutGood.detect();

    final failing = MockClient((request) async => throw http.ClientException('offline'));
    final capability = await UploadCapabilityService(client: failing).detect();
    expect(capability.protocol, UploadProtocol.immichV4);
  });

  test('H1a: inconclusive endpoint revalidation keeps cached capability and retries after auth', () async {
    final good = MockClient(
      (request) async => http.Response(
        '',
        200,
        headers: {'accept-patch': 'application/partial-upload', 'upload-limit': 'min-size=1, max-append-size=2097152'},
      ),
    );
    await UploadCapabilityService(client: good).detect();
    expect(UploadCapabilityService().cached()?.protocol, UploadProtocol.immichV4);

    final failing = MockClient((request) async => throw http.ClientException('offline'));
    await UploadCapabilityService(client: failing).revalidateAfterEndpointChange('http://old.immich.app/api');
    expect(UploadCapabilityService().cached()?.protocol, UploadProtocol.immichV4);
    expect(UploadCapabilityService().cached()?.maxAppendSize, 2097152);

    final timeout = MockClient((request) async => throw TimeoutException('handoff'));
    await UploadCapabilityService(client: timeout).revalidateAfterEndpointChange('http://old.immich.app/api');
    expect(UploadCapabilityService().cached()?.protocol, UploadProtocol.immichV4);

    final probes = <String>[];
    final retryClient = MockClient((request) async {
      probes.add(request.url.toString());
      return http.Response('', 200, headers: {'accept-patch': 'application/partial-upload'});
    });
    final retried = await UploadCapabilityService(client: retryClient).detect(skipIfJustRevalidated: true);
    expect(probes, ['http://demo.immich.app/api/uploads']);
    expect(retried.protocol, UploadProtocol.immichV4);
  });

  test('H1b: resetRevalidationMarker causes detect to re-probe after logout clears cache', () async {
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add(request.url.toString());
      return http.Response('', 200, headers: {'accept-patch': 'application/partial-upload'});
    });
    await UploadCapabilityService(client: client).revalidateAfterEndpointChange('http://old.immich.app/api');
    expect(calls, ['http://demo.immich.app/api/uploads']);
    expect(UploadCapabilityService().cached()?.protocol, UploadProtocol.immichV4);

    await Store.delete(StoreKey.uploadCapability);
    UploadCapabilityService.resetRevalidationMarker();
    calls.clear();

    final detected = await UploadCapabilityService(client: client).detect(skipIfJustRevalidated: true);
    expect(calls, ['http://demo.immich.app/api/uploads']);
    expect(detected.protocol, UploadProtocol.immichV4);
    expect(UploadCapabilityService().cached()?.protocol, UploadProtocol.immichV4);
  });

  test('revalidateAfterEndpointChange to an empty endpoint clears the cached capability', () async {
    final good = MockClient(
      (request) async => http.Response('', 200, headers: {'accept-patch': 'application/partial-upload'}),
    );
    await UploadCapabilityService(client: good).detect();
    expect(UploadCapabilityService().cached()?.protocol, UploadProtocol.immichV4);

    await Store.put(StoreKey.serverEndpoint, '');
    await UploadCapabilityService().revalidateAfterEndpointChange('http://old.immich.app/api');
    expect(UploadCapabilityService().cached(), isNull);
  });

  test('revalidateAfterEndpointChange probes new endpoint only when it changed', () async {
    final calls = <String>[];
    final client = MockClient((request) async {
      calls.add(request.url.toString());
      return http.Response('', 200, headers: {'accept-patch': 'application/partial-upload'});
    });
    final sut = UploadCapabilityService(client: client);
    await sut.revalidateAfterEndpointChange('http://demo.immich.app/api');
    expect(calls, isEmpty);
    await sut.revalidateAfterEndpointChange('http://old.immich.app/api');
    expect(calls, ['http://demo.immich.app/api/uploads']);
    expect(sut.cached()?.protocol, UploadProtocol.immichV4);
  });
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => handler(request);
}
