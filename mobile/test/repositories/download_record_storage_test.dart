import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/repositories/download_record_storage.dart';

class _StoredRecords extends DownloadRecordStorage {
  final Map<String, dynamic> stored;

  _StoredRecords(this.stored);

  @override
  Future<void> initialize() async {}

  @override
  Future<Map<String, dynamic>> retrieveAll(String collection) async =>
      collection == LocalStorePersistentStorage.taskRecordsPath ? Map.of(stored) : {};

  @override
  Future<void> removeTaskRecord(String? taskId) async => stored.removeWhere((_, json) => json['taskId'] == taskId);
}

Map<String, dynamic> _storedRecord(String taskId, String filename) => TaskRecord(
  DownloadTask(taskId: taskId, url: 'https://example.com', filename: 'photo.jpg'),
  TaskStatus.complete,
  1,
  100,
).toJson()..['filename'] = filename;

void main() {
  test('tracking tasks works and drops the record of a name the downloader no longer accepts', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('com.bbflight.background_downloader'), (_) async => true);
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => ['wifi'],
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (_) async => null,
    );
    final storage = _StoredRecords({
      'good': _storedRecord('good', 'IMG_1.jpg'),
      'odd': _storedRecord('odd', 'WhatsApp Image 2020-01-01 at 10:30:12.jpeg'),
    });
    final downloader = FileDownloader(persistentStorage: storage);

    await downloader.trackTasks();

    expect((await downloader.database.allRecords()).map((record) => record.taskId), ['good']);
    expect(storage.stored.keys, ['good']);
  });
}
