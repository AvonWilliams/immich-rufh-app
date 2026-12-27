import 'dart:convert';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/repositories/download.repository.dart';

import '../test_utils.dart';

class _NoStorage extends Fake implements PersistentStorage {
  @override
  Future<void> initialize() async {}
}

void main() {
  final enqueuedNames = <String>[];

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (call) async => ['wifi'],
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (call) async => null,
    );
    messenger.setMockMethodCallHandler(const MethodChannel('com.bbflight.background_downloader'), (call) async {
      if (call.method != 'enqueueAll') {
        return true;
      }
      final tasks = jsonDecode((call.arguments as List).first as String) as List;
      enqueuedNames.addAll(tasks.map((task) => (task as Map)['filename'] as String));
      return List.filled(tasks.length, true);
    });
    final db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db), listenUpdates: false);
    await SettingsRepository.ensureInitialized(db);
    await Store.put(StoreKey.serverEndpoint, 'https://example.com/api');
    await FileDownloader(persistentStorage: _NoStorage()).ready;
  });

  test('downloads every selected photo when one name has characters the downloader rejects', () async {
    final results = await DownloadRepository().downloadAllAssets([
      TestUtils.createRemoteAsset(id: 'remote-1').copyWith(name: 'IMG_1.jpg'),
      TestUtils.createRemoteAsset(id: 'remote-2').copyWith(name: 'WhatsApp Image 2020-01-01 at 10:30:12.jpeg'),
      TestUtils.createRemoteAsset(id: 'remote-3').copyWith(name: ''),
    ]);

    expect(results, [true, true, true]);
    expect(enqueuedNames, ['IMG_1.jpg', 'WhatsApp Image 2020-01-01 at 10_30_12.jpeg', 'remote-3']);
  });
}
