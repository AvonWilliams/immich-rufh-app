import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:background_downloader/background_downloader.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:logging/logging.dart';

final uploadRepositoryProvider = Provider((ref) => UploadRepository());

class UploadRepository {
  final Logger logger = Logger('UploadRepository');
  void Function(TaskStatusUpdate)? onUploadStatus;
  void Function(TaskProgressUpdate)? onTaskProgress;

  UploadRepository() {
    FileDownloader().registerCallbacks(
      group: kBackupGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
    FileDownloader().registerCallbacks(
      group: kBackupLivePhotoGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
    FileDownloader().registerCallbacks(
      group: kManualUploadGroup,
      taskStatusCallback: (update) => onUploadStatus?.call(update),
      taskProgressCallback: (update) => onTaskProgress?.call(update),
    );
  }

  Future<List<bool>> enqueueBackgroundAll(List<UploadTask> tasks) {
    return FileDownloader().enqueueAll(tasks);
  }

  Future<void> deleteDatabaseRecords(String group) {
    return FileDownloader().database.deleteAllRecords(group: group);
  }

  Future<int> reset(String group) {
    return FileDownloader().reset(group: group);
  }

  /// Get a list of tasks that are ENQUEUED or RUNNING
  Future<List<Task>> getActiveTasks(String group) {
    return FileDownloader().allTasks(group: group);
  }

  Future<void> start() {
    return FileDownloader().start();
  }

  Future<UploadResult> uploadFile({
    required File file,
    required String originalFileName,
    required Map<String, String> fields,
    required Completer<void>? cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
    required String logContext,
    Client? httpClient,
  }) async {
    final String savedEndpoint = Store.get(StoreKey.serverEndpoint);

    try {
      final fileLength = await file.length();
      ProgressMultipartRequest buildRequest() {
        final request = ProgressMultipartRequest(
          'POST',
          Uri.parse('$savedEndpoint/assets'),
          abortTrigger: cancelToken?.future,
          onProgress: onProgress,
        );
        request.fields.addAll(fields);
        request.files.add(MultipartFile("assetData", file.openRead(), fileLength, filename: originalFileName));
        return request;
      }

      final client = httpClient ?? NetworkRepository.uploadClient;
      StreamedResponse response;
      try {
        response = await client.send(buildRequest());
      } on RequestAbortedException {
        rethrow;
      } on ClientException catch (error) {
        if (cancelToken?.isCompleted ?? false) {
          rethrow;
        }
        logger.warning("Upload $logContext failed before a response, resending once", error);
        response = await client.send(buildRequest());
      }

      final responseBodyString = await _readBoundedBody(response.stream);

      if (![200, 201].contains(response.statusCode)) {
        String? errorMessage;

        if (response.statusCode == 413) {
          errorMessage = 'Error(413) File is too large to upload';
          return UploadResult.error(statusCode: response.statusCode, errorMessage: errorMessage);
        }

        try {
          final error = jsonDecode(responseBodyString);
          final rawMessage = error is Map ? (error['message'] ?? error['error']) : null;
          final sanitized = rawMessage is String
              ? sanitizeRufhDetail(rawMessage)
              : sanitizeRufhDetail(responseBodyString);
          errorMessage = sanitized.isNotEmpty ? sanitized : 'Upload failed with status ${response.statusCode}';
        } catch (_) {
          final sanitized = sanitizeRufhDetail(responseBodyString);
          errorMessage = sanitized.isNotEmpty ? sanitized : 'Upload failed with status ${response.statusCode}';
        }

        return UploadResult.error(statusCode: response.statusCode, errorMessage: errorMessage);
      }

      try {
        final responseBody = jsonDecode(responseBodyString);
        return UploadResult.success(remoteAssetId: responseBody['id'] as String);
      } catch (e) {
        return UploadResult.error(errorMessage: 'Failed to parse server response');
      }
    } on RequestAbortedException {
      logger.warning("Upload $logContext was cancelled");
      return UploadResult.cancelled();
    } catch (error, stackTrace) {
      logger.warning("Error uploading $logContext", error, stackTrace);
      return UploadResult(isSuccess: false, isCancelled: false, errorMessage: error.toString(), error: error);
    }
  }
}

const int _maxUploadErrorBodyBytes = 64 * 1024;

Future<String> _readBoundedBody(ByteStream stream, {int maxBytes = _maxUploadErrorBodyBytes}) async {
  final builder = BytesBuilder(copy: false);
  var remaining = maxBytes;
  await for (final chunk in stream) {
    if (remaining <= 0) {
      break;
    }
    final take = chunk.length <= remaining ? chunk.length : remaining;
    builder.add(chunk.sublist(0, take));
    remaining -= take;
  }
  return utf8.decode(builder.takeBytes(), allowMalformed: true);
}

class ProgressMultipartRequest extends MultipartRequest with Abortable {
  ProgressMultipartRequest(super.method, super.url, {this.abortTrigger, this.onProgress});

  @override
  final Future<void>? abortTrigger;

  final void Function(int bytes, int totalBytes)? onProgress;

  @override
  ByteStream finalize() {
    final byteStream = super.finalize();
    if (onProgress == null) {
      return byteStream;
    }

    final total = contentLength;
    var bytes = 0;
    final stream = byteStream.transform(
      StreamTransformer.fromHandlers(
        handleData: (List<int> data, EventSink<List<int>> sink) {
          bytes += data.length;
          onProgress!(bytes, total);
          sink.add(data);
        },
      ),
    );
    return ByteStream(stream);
  }
}

class UploadResult {
  final bool isSuccess;
  final bool isCancelled;
  final bool isDeferred;
  final bool isLegacyFallback;
  final bool isQuotaExceeded;
  final String? remoteAssetId;
  final String? errorMessage;
  final int? statusCode;
  final Object? error;

  const UploadResult({
    required this.isSuccess,
    required this.isCancelled,
    this.isDeferred = false,
    this.isLegacyFallback = false,
    this.isQuotaExceeded = false,
    this.remoteAssetId,
    this.errorMessage,
    this.statusCode,
    this.error,
  });

  factory UploadResult.success({required String remoteAssetId}) {
    return UploadResult(isSuccess: true, isCancelled: false, remoteAssetId: remoteAssetId);
  }

  factory UploadResult.error({String? errorMessage, int? statusCode, bool isQuotaExceeded = false}) {
    return UploadResult(
      isSuccess: false,
      isCancelled: false,
      isQuotaExceeded: isQuotaExceeded,
      errorMessage: errorMessage,
      statusCode: statusCode,
    );
  }

  factory UploadResult.deferred({String? reason}) {
    return UploadResult(isSuccess: false, isCancelled: false, isDeferred: true, errorMessage: reason);
  }

  factory UploadResult.legacyFallback({int? statusCode}) {
    return UploadResult(isSuccess: false, isCancelled: false, isLegacyFallback: true, statusCode: statusCode);
  }

  factory UploadResult.cancelled() {
    return const UploadResult(isSuccess: false, isCancelled: true);
  }
}
