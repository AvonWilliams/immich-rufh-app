import 'package:background_downloader/background_downloader.dart';
import 'package:logging/logging.dart';

class DownloadRecordStorage extends LocalStorePersistentStorage {
  static final _log = Logger('DownloadRecordStorage');

  @override
  Future<List<TaskRecord>> retrieveAllTaskRecords() async {
    final stored = await retrieveAll(LocalStorePersistentStorage.taskRecordsPath);
    final records = <TaskRecord>[];
    for (final json in stored.values.cast<Map<String, dynamic>>()) {
      try {
        records.add(TaskRecord.fromJson(json));
      } on ArgumentError catch (error) {
        _log.warning('Removing a download record the downloader no longer accepts', error);
        await removeTaskRecord(json['taskId'] as String);
      }
    }
    return records;
  }
}
