import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/asset_metadata.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart' hide AssetVisibility;
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_router.dart';
import 'package:immich_mobile/extensions/network_capability_extensions.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/backup.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/infrastructure/storage.provider.dart';
import 'package:immich_mobile/providers/infrastructure/upload.provider.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:logging/logging.dart';
import 'package:openapi/api.dart';
import 'package:path/path.dart' as p;
import 'package:photo_manager/photo_manager.dart' show PMProgressHandler;

/// Callbacks for upload progress and status updates
class UploadCallbacks {
  final void Function(String id, String filename, int bytes, int totalBytes)? onProgress;
  final void Function(String localId, String remoteId)? onSuccess;
  final void Function(String id, String errorMessage)? onError;
  final void Function(String localId)? onDeferred;
  final void Function(String id, double progress)? onICloudProgress;

  const UploadCallbacks({this.onProgress, this.onSuccess, this.onError, this.onDeferred, this.onICloudProgress});
}

typedef UploadActivity = ({int total, int finished, double progress});

final foregroundUploadServiceProvider = Provider((ref) {
  // ignore: dispose-provided-instances
  return ForegroundUploadService(
    ref.watch(uploadRepositoryProvider),
    ref.watch(storageRepositoryProvider),
    ref.watch(driftProvider).backupRepository,
    ref.watch(connectivityApiProvider),
    ref.watch(assetMediaRepositoryProvider),
    ref.watch(assetServiceProvider),
    rufhRouter: ref.watch(rufhUploadRouterProvider),
  );
});

/// Service for handling foreground HTTP uploads
///
/// This service handles synchronous uploads using HTTP client with
/// concurrent worker pools. Used for manual backups, auto backups
/// (foreground mode), and share intent uploads.
class ForegroundUploadService {
  ForegroundUploadService(
    this._uploadRepository,
    this._storageRepository,
    this._backupRepository,
    this._connectivityApi,
    this._assetMediaRepository,
    this._assetService, {
    RufhUploadRouter? rufhRouter,
  }) : _rufhRouter = rufhRouter ?? RufhUploadRouter.disabled();

  final UploadRepository _uploadRepository;
  final StorageRepository _storageRepository;
  final BackupRepository _backupRepository;
  final ConnectivityApi _connectivityApi;
  final AssetMediaRepository _assetMediaRepository;
  final AssetService _assetService;
  final RufhUploadRouter _rufhRouter;
  final Logger _logger = Logger('ForegroundUploadService');
  final Set<_ForegroundUploadRun> _activeRuns = {};
  final ValueNotifier<UploadActivity?> _activity = ValueNotifier(null);

  ValueListenable<UploadActivity?> get activity => _activity;

  Future<({int total, int remainder, int processing})> getBackupCounts(String userId) {
    return _backupRepository.getAllCounts(userId);
  }

  Future<List<LocalAsset>> getBackupCandidates(String userId, {bool onlyHashed = true}) {
    return _backupRepository.getCandidates(userId, onlyHashed: onlyHashed);
  }

  /// Bulk upload of backup candidates from selected albums
  Future<void> uploadCandidates(
    String userId,
    Completer<void> cancelToken, {
    UploadCallbacks callbacks = const UploadCallbacks(),
    bool useSequentialUpload = false,
  }) async {
    final candidates = await _backupRepository.getCandidates(userId);
    if (candidates.isEmpty) {
      return;
    }
    await _rufhRouter.dropStaleReservations(_assetService);
    final orderedCandidates = await _rufhRouter.orderCandidates(candidates);

    final networkCapabilities = await _connectivityApi.getCapabilities();
    final hasWifi = networkCapabilities.isUnmetered;
    _logger.info('Network capabilities: $networkCapabilities, hasWifi/isUnmetered: $hasWifi');

    final wifiOnlyIds = {...orderedCandidates.where(_shouldRequireWiFi).map((asset) => asset.id)};
    final run = _ForegroundUploadRun(
      cancelToken,
      itemIds: orderedCandidates.map((asset) => asset.id).where((id) => hasWifi || !wifiOnlyIds.contains(id)),
      wifiOnlyItemIds: wifiOnlyIds,
      onItemDeferred: callbacks.onDeferred,
    );
    await _withRun(run, clearCache: true, () async {
      if (useSequentialUpload) {
        await _uploadSequentially(items: orderedCandidates, run: run, hasWifi: hasWifi, callbacks: callbacks);
      } else {
        await _executeWithWorkerPool<LocalAsset>(
          items: orderedCandidates,
          run: run,
          shouldSkip: (asset) {
            final requireWifi = _shouldRequireWiFi(asset);
            return requireWifi && !hasWifi;
          },
          processItem: (asset) => _uploadAsset(asset, run, callbacks: callbacks),
        );
      }
    });
  }

  /// Sequential upload - used for background isolate where concurrent HTTP clients may cause issues
  Future<void> _uploadSequentially({
    required List<LocalAsset> items,
    required _ForegroundUploadRun run,
    required bool hasWifi,
    required UploadCallbacks callbacks,
  }) async {
    for (final asset in items) {
      if (run.aborted || run.token.isCompleted) {
        break;
      }

      final requireWifi = _shouldRequireWiFi(asset);
      if (requireWifi && !hasWifi) {
        _logger.warning('Skipping upload for ${asset.id} because it requires WiFi');
        continue;
      }

      await _uploadAsset(asset, run, callbacks: callbacks);
    }
  }

  /// Manually upload picked local assets
  Future<void> uploadManual(
    List<LocalAsset> localAssets, {
    Completer<void>? cancelToken,
    UploadCallbacks callbacks = const UploadCallbacks(),
  }) async {
    if (localAssets.isEmpty) {
      return;
    }

    final run = _ForegroundUploadRun(cancelToken, itemIds: localAssets.map((asset) => asset.id));
    await _withRun(
      run,
      clearCache: true,
      () => _executeWithWorkerPool<LocalAsset>(
        items: localAssets,
        run: run,
        processItem: (asset) => _uploadAsset(asset, run, callbacks: callbacks),
      ),
    );
  }

  /// Upload files from shared intent
  Future<void> uploadShareIntent(
    List<File> files, {
    Completer<void>? cancelToken,
    void Function(String fileId, int bytes, int totalBytes)? onProgress,
    void Function(String fileId, String remoteAssetId)? onSuccess,
    void Function(String fileId, String errorMessage)? onError,
  }) async {
    if (files.isEmpty) {
      return;
    }
    final filesById = {for (final file in files) p.hash(file.path).toString(): file};
    final run = _ForegroundUploadRun(cancelToken, itemIds: filesById.keys);
    await _withRun(
      run,
      clearCache: true,
      () => _executeWithWorkerPool<MapEntry<String, File>>(
        items: filesById.entries.toList(growable: false),
        run: run,
        processItem: (entry) async {
          final MapEntry(key: fileId, value: file) = entry;
          final result = await _uploadSingleFile(
            file,
            fileId: fileId,
            cancelToken: run.startItem(fileId),
            onProgress: (bytes, totalBytes) {
              if (_updateItem(run, fileId, bytes, totalBytes)) {
                onProgress?.call(fileId, bytes, totalBytes);
              }
            },
          );
          _finishItem(run, fileId);

          if (result.isSuccess) {
            onSuccess?.call(fileId, result.remoteAssetId!);
          } else if (result.isDeferred) {
            _logger.info("Upload deferred for $fileId: ${sanitizeRufhDetail(result.errorMessage ?? '')}");
            onError?.call(fileId, result.errorMessage ?? 'Upload deferred');
          } else if (!result.isCancelled && result.errorMessage != null) {
            _logger.warning(
              "Error(${result.statusCode}) uploading $fileId: "
              "${sanitizeRufhDetail((result.error ?? result.errorMessage).toString())}",
            );
            onError?.call(fileId, result.errorMessage!);
          }
        },
      ),
    );
  }

  void cancel() {
    for (final run in _activeRuns.toList()) {
      run.cancel();
    }
  }

  void stopWifiOnlyUploads() {
    for (final run in _activeRuns.toList()) {
      run.deferWifiOnlyItems();
    }
    _publishActivity();
  }

  bool _updateItem(_ForegroundUploadRun run, String id, int bytes, int totalBytes) {
    if (!run.updateItem(id, bytes, totalBytes)) {
      return false;
    }
    _publishActivity();
    return true;
  }

  void _finishItem(_ForegroundUploadRun run, String id) {
    run.finishItem(id);
    _publishActivity();
  }

  void _publishActivity() {
    var total = 0;
    var finished = 0;
    var progress = 0.0;
    for (final run in _activeRuns) {
      total += run.total;
      finished += run.finished;
      progress += run.finished + run.startedProgress;
    }
    _activity.value = total == 0 ? null : (total: total, finished: finished, progress: progress / total);
  }

  Future<void> _withRun(_ForegroundUploadRun run, Future<void> Function() body, {bool clearCache = false}) async {
    final shouldClearCache = clearCache && _activeRuns.isEmpty;
    _activeRuns.add(run);
    _publishActivity();
    try {
      if (shouldClearCache) {
        await _storageRepository.clearCache();
      }
      await body();
    } finally {
      _activeRuns.remove(run);
      _publishActivity();
    }
  }

  /// Generic worker pool for concurrent uploads
  ///
  /// [items] - List of items to process
  /// [run] - Run state and cancel token for the operation
  /// [processItem] - Function to process each item with an HTTP client
  /// [shouldSkip] - Optional function to skip items (e.g., WiFi requirement check)
  /// [concurrentWorkers] - Number of concurrent workers (default: 3)
  Future<void> _executeWithWorkerPool<T>({
    required List<T> items,
    required _ForegroundUploadRun run,
    required Future<void> Function(T item) processItem,
    bool Function(T item)? shouldSkip,
    int concurrentWorkers = 3,
  }) async {
    int currentIndex = 0;

    Future<void> worker() async {
      while (true) {
        if (run.aborted || run.token.isCompleted) {
          break;
        }

        final index = currentIndex;
        if (index >= items.length) {
          break;
        }
        currentIndex++;

        final item = items[index];

        if (shouldSkip?.call(item) ?? false) {
          continue;
        }

        await processItem(item);
      }
    }

    final workerFutures = <Future<void>>[];
    for (int i = 0; i < concurrentWorkers; i++) {
      workerFutures.add(worker());
    }

    await Future.wait(workerFutures);
  }

  @visibleForTesting
  Future<void> uploadSingleAsset(
    LocalAsset asset,
    Completer<void>? cancelToken, {
    required UploadCallbacks callbacks,
  }) async {
    final run = _ForegroundUploadRun(cancelToken, itemIds: [asset.id]);
    await _withRun(run, () => _uploadAsset(asset, run, callbacks: callbacks));
  }

  Future<void> _uploadAsset(LocalAsset asset, _ForegroundUploadRun run, {required UploadCallbacks callbacks}) async {
    final cancelToken = run.startItem(asset.id);
    if (cancelToken == null) {
      return;
    }
    try {
      await _performUpload(asset, run, cancelToken, callbacks: _trackItem(run, callbacks));
    } finally {
      _finishItem(run, asset.id);
    }
  }

  UploadCallbacks _trackItem(_ForegroundUploadRun run, UploadCallbacks callbacks) => UploadCallbacks(
    onProgress: (id, filename, bytes, totalBytes) {
      if (!run.isItemDropped(id) && _updateItem(run, id, bytes, totalBytes)) {
        callbacks.onProgress?.call(id, filename, bytes, totalBytes);
      }
    },
    onSuccess: (id, remoteId) {
      _finishItem(run, id);
      callbacks.onSuccess?.call(id, remoteId);
    },
    onError: (id, errorMessage) {
      if (!run.isItemDropped(id)) {
        callbacks.onError?.call(id, errorMessage);
      }
    },
    onDeferred: (id) {
      if (!run.isItemDropped(id)) {
        callbacks.onDeferred?.call(id);
      }
    },
    onICloudProgress: (id, progress) {
      if (!run.isItemDropped(id)) {
        callbacks.onICloudProgress?.call(id, progress);
      }
    },
  );

  Future<void> _performUpload(
    LocalAsset asset,
    _ForegroundUploadRun run,
    Completer<void> cancelToken, {
    required UploadCallbacks callbacks,
  }) async {
    final t = StaticTranslations.instance;
    final assetNotFoundOnDevice = CurrentPlatform.isAndroid
        ? t.asset_not_found_on_device_android
        : t.asset_not_found_on_device_ios;
    File? file;
    File? livePhotoFile;

    try {
      final remoteId = (await _assetService.getLocalAsset(asset.id))?.remoteId;
      if (remoteId != null) {
        await _rufhRouter.forgetAsset(asset.id);
        await _handleUploadSuccess(asset, remoteId, callbacks);
        return;
      }

      final entity = await _storageRepository.getAssetEntityForAsset(asset);
      if (entity == null) {
        callbacks.onError?.call(asset.localId!, assetNotFoundOnDevice);
        return;
      }

      final isAvailableLocally = await _storageRepository.isAssetAvailableLocally(asset.id);

      if (!isAvailableLocally && CurrentPlatform.isIOS) {
        _logger.info("Loading iCloud asset ${asset.id}");

        // Create progress handler for iCloud download
        PMProgressHandler? progressHandler;
        StreamSubscription? progressSubscription;

        progressHandler = PMProgressHandler();
        progressSubscription = progressHandler.stream.listen((event) {
          callbacks.onICloudProgress?.call(asset.localId!, event.progress);
        });

        try {
          file = await _storageRepository.loadFileFromCloud(asset.id, progressHandler: progressHandler);
          if (entity.isLivePhoto) {
            livePhotoFile = await _storageRepository.loadMotionFileFromCloud(
              asset.id,
              progressHandler: progressHandler,
            );
            if (livePhotoFile == null) {
              _logger.warning("Failed to obtain motion part of the livePhoto from iCloud for ${asset.localId}");
              callbacks.onError?.call(asset.localId!, assetNotFoundOnDevice);
              return;
            }
          }
        } finally {
          await progressSubscription.cancel();
        }
      } else {
        // Get files locally
        file = await _storageRepository.getFileForAsset(asset.id);
        if (file == null) {
          _logger.warning("Failed to get file for ${asset.localId}");
          callbacks.onError?.call(asset.localId!, assetNotFoundOnDevice);
          return;
        }

        // For live photos, get the motion video file
        if (entity.isLivePhoto) {
          livePhotoFile = await _storageRepository.getMotionFileForAsset(asset);
          if (livePhotoFile == null) {
            _logger.warning("Failed to obtain motion part of the livePhoto for ${asset.localId}");
            callbacks.onError?.call(asset.localId!, assetNotFoundOnDevice);
            return;
          }
        }
      }

      if (file == null) {
        _logger.warning("Failed to obtain file from iCloud for asset ${asset.localId}");
        callbacks.onError?.call(asset.localId!, t.asset_not_found_on_icloud);
        return;
      }

      final fileName = await _assetMediaRepository.getOriginalFilename(asset.id) ?? asset.name;
      // Some apps (e.g. DJI/Fusion) return names without an extension; fall back to the asset name for those.
      final extension = p.extension(file.path).isNotEmpty ? p.extension(file.path) : p.extension(asset.name);
      final originalFileName = p.setExtension(fileName, extension);
      if (await _backupRepository.markIfUnsupported(asset.id, extension)) {
        _logger.info("Skipping ${asset.id}, the server does not accept files of type $extension");
        callbacks.onError?.call(asset.localId!, t.unsupported_file_type(file: originalFileName, type: extension));
        return;
      }

      final fields = {
        'fileCreatedAt': asset.createdAt.toUtc().toIso8601String(),
        'fileModifiedAt': asset.updatedAt.toUtc().toIso8601String(),
        'isFavorite': asset.isFavorite.toString(),
        'duration': (asset.durationMs ?? 0).toString(),
      };

      // Upload live photo video first if available
      String? livePhotoVideoId;
      if (entity.isLivePhoto && livePhotoFile != null) {
        final livePhotoTitle = p.setExtension(originalFileName, p.extension(livePhotoFile.path));

        final onProgress = callbacks.onProgress;
        final motionFields = {...fields, 'visibility': AssetVisibility.hidden.toString()};
        final livePhotoResult = await _rufhRouter.upload(
          file: livePhotoFile,
          originalFileName: livePhotoTitle,
          info: RufhUploadInfo(
            deviceAssetId: asset.id,
            reservationKey: '${asset.id}:livePhotoVideo',
            fileCreatedAt: asset.createdAt,
            fileModifiedAt: asset.updatedAt,
            isFavorite: asset.isFavorite,
            livePhotoVideoId: null,
            iCloudId: null,
            visibility: AssetVisibility.hidden.toString(),
            metadata: null,
            checksum: null,
            reacquireFile: () => _storageRepository.getMotionFileForAsset(asset),
          ),
          cancelToken: cancelToken,
          onProgress: onProgress != null
              ? (bytes, totalBytes) => onProgress(asset.localId!, livePhotoTitle, bytes, totalBytes)
              : null,
          logContext: 'livePhotoVideo[${asset.localId}]',
          stock: (fallbackReason) => _uploadRepository.uploadFile(
            file: livePhotoFile!,
            originalFileName: livePhotoTitle,
            fields: motionFields,
            cancelToken: cancelToken,
            onProgress: onProgress != null
                ? (bytes, totalBytes) => onProgress(asset.localId!, livePhotoTitle, bytes, totalBytes)
                : null,
            logContext: 'livePhotoVideo[${asset.localId}]',
          ),
        );

        if (livePhotoResult.isSuccess && livePhotoResult.remoteAssetId != null) {
          livePhotoVideoId = livePhotoResult.remoteAssetId;
        } else if (livePhotoResult.isDeferred) {
          _logger.info(
            "Live Photo motion upload deferred for ${asset.localId}: "
            "${sanitizeRufhDetail(livePhotoResult.errorMessage ?? '')}",
          );
          callbacks.onDeferred?.call(asset.localId!);
          return;
        } else if (livePhotoResult.isCancelled) {
          run.abortUnlessItemDropped(asset.id);
          return;
        } else if (livePhotoResult.isQuotaExceeded || livePhotoResult.errorMessage == "Quota has been exceeded!") {
          callbacks.onError?.call(asset.localId!, 'Quota has been exceeded!');
          run.abort();
          return;
        } else if (livePhotoResult.errorMessage != null) {
          _logger.severe(
            () =>
                "Error(${livePhotoResult.statusCode}) uploading Live Photo motion for ${asset.localId}: "
                "${sanitizeRufhDetail(livePhotoResult.errorMessage!)}",
          );
          callbacks.onError?.call(asset.localId!, livePhotoResult.errorMessage!);
          return;
        } else {
          callbacks.onError?.call(asset.localId!, 'Live Photo motion upload failed');
          return;
        }
      }

      if (livePhotoVideoId != null) {
        fields['livePhotoVideoId'] = livePhotoVideoId;
      }

      final metadataItems = <RemoteAssetMetadataItem>[];
      if (CurrentPlatform.isIOS && asset.cloudId != null) {
        metadataItems.add(
          RemoteAssetMetadataItem(
            key: RemoteAssetMetadataKey.mobileApp,
            value: RemoteAssetMobileAppMetadata(
              cloudId: asset.cloudId,
              createdAt: asset.createdAt.toIso8601String(),
              adjustmentTime: asset.adjustmentTime?.toIso8601String(),
              latitude: asset.latitude?.toString(),
              longitude: asset.longitude?.toString(),
            ),
          ),
        );
        fields['metadata'] = jsonEncode(metadataItems);
      }

      final onProgress = callbacks.onProgress;
      final result = await _rufhRouter.upload(
        file: file,
        originalFileName: originalFileName,
        info: RufhUploadInfo(
          deviceAssetId: asset.id,
          fileCreatedAt: asset.createdAt,
          fileModifiedAt: asset.updatedAt,
          isFavorite: asset.isFavorite,
          livePhotoVideoId: livePhotoVideoId,
          iCloudId: asset.cloudId,
          metadata: metadataItems.isEmpty ? null : metadataItems,
          checksum: asset.checksum,
          reacquireFile: () => _storageRepository.getFileForAsset(asset.id),
        ),
        cancelToken: cancelToken,
        onProgress: onProgress != null
            ? (bytes, totalBytes) => onProgress(asset.localId!, originalFileName, bytes, totalBytes)
            : null,
        logContext: 'asset[${asset.localId}]',
        stock: (fallbackReason) => _uploadRepository.uploadFile(
          file: file!,
          originalFileName: originalFileName,
          fields: fields,
          cancelToken: cancelToken,
          onProgress: onProgress != null
              ? (bytes, totalBytes) => onProgress(asset.localId!, originalFileName, bytes, totalBytes)
              : null,
          logContext: 'asset[${asset.localId}]',
        ),
      );

      if (result.isSuccess && result.remoteAssetId != null) {
        await _handleUploadSuccess(asset, result.remoteAssetId!, callbacks);
      } else if (result.isDeferred) {
        _logger.info("Upload deferred for ${asset.localId}: ${sanitizeRufhDetail(result.errorMessage ?? '')}");
        callbacks.onDeferred?.call(asset.localId!);
      } else if (result.isCancelled) {
        run.abortUnlessItemDropped(asset.id);
      } else if (result.errorMessage != null) {
        _logger.severe(
          () =>
              "Error(${result.statusCode}) uploading ${asset.localId}: "
              "${sanitizeRufhDetail((result.error ?? result.errorMessage).toString())}",
        );

        callbacks.onError?.call(asset.localId!, result.errorMessage!);

        if (result.isQuotaExceeded || result.errorMessage == "Quota has been exceeded!") {
          run.abort();
        }
      }
    } catch (error, stackTrace) {
      final message = sanitizeRufhDetail(error.toString());
      _logger.severe(() => "Error backup asset: $message", stackTrace);
      callbacks.onError?.call(asset.localId!, message.isEmpty ? 'Upload failed' : message);
    } finally {
      if (Platform.isIOS) {
        try {
          await file?.delete();
          await livePhotoFile?.delete();
        } catch (error, stackTrace) {
          _logger.severe(() => "ERROR deleting file: ${sanitizeRufhDetail(error.toString())}", stackTrace);
        }
      }
    }
  }

  Future<void> _handleUploadSuccess(LocalAsset asset, String remoteId, UploadCallbacks callbacks) async {
    callbacks.onSuccess?.call(asset.localId!, remoteId);
    try {
      await _assetService.stackEditedUpload(asset.localId!, remoteId, asset.checksum);
    } catch (error) {
      _logger.warning("Failed to stack the upload of ${asset.localId}: ${sanitizeRufhDetail(error.toString())}");
    }
  }

  Future<UploadResult> _uploadSingleFile(
    File file, {
    required String fileId,
    required Completer<void>? cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
  }) async {
    try {
      // ignore: avoid_slow_async_io
      final stats = await file.stat();
      final fileCreatedAt = stats.changed;
      final fileModifiedAt = stats.modified;
      final filename = p.basename(file.path);

      final fields = {
        'fileCreatedAt': fileCreatedAt.toUtc().toIso8601String(),
        'fileModifiedAt': fileModifiedAt.toUtc().toIso8601String(),
        'isFavorite': 'false',
        'duration': '0',
      };

      final onProgressCallback = onProgress;
      return await _rufhRouter.upload(
        file: file,
        originalFileName: filename,
        info: RufhUploadInfo(
          deviceAssetId: fileId,
          fileCreatedAt: fileCreatedAt,
          fileModifiedAt: fileModifiedAt,
          isFavorite: false,
          livePhotoVideoId: null,
          iCloudId: null,
        ),
        cancelToken: cancelToken,
        onProgress: onProgress,
        logContext: 'shareIntent[$fileId]',
        stock: (fallbackReason) => _uploadRepository.uploadFile(
          file: file,
          originalFileName: filename,
          fields: fields,
          cancelToken: cancelToken,
          onProgress: onProgressCallback,
          logContext: 'shareIntent[$fileId]',
        ),
      );
    } catch (e) {
      final message = sanitizeRufhDetail(e.toString());
      return UploadResult.error(errorMessage: message.isEmpty ? 'Upload failed' : message);
    }
  }

  bool _shouldRequireWiFi(LocalAsset asset) {
    final backup = SettingsRepository.instance.appConfig.backup;
    if (asset.isVideo && backup.useCellularForVideos) {
      return false;
    }
    if (!asset.isVideo && backup.useCellularForPhotos) {
      return false;
    }
    return true;
  }
}

class _ForegroundUploadRun {
  _ForegroundUploadRun(
    Completer<void>? token, {
    required Iterable<String> itemIds,
    this.wifiOnlyItemIds = const {},
    this.onItemDeferred,
  }) : token = token ?? Completer<void>(),
       _unfinishedItems = itemIds.toSet() {
    unawaited(this.token.future.then((_) => _cancelStartedItems()));
  }

  final Completer<void> token;
  final Set<String> wifiOnlyItemIds;
  final void Function(String id)? onItemDeferred;
  final Set<String> _unfinishedItems;
  final Set<String> _droppedItems = {};
  final Map<String, _StartedItem> _startedItems = {};
  int _finishedCount = 0;
  bool aborted = false;

  int get total => _unfinishedItems.length + _finishedCount;

  int get finished => _finishedCount;

  double get startedProgress => _startedItems.entries
      .where((entry) => _unfinishedItems.contains(entry.key))
      .fold(0, (sum, entry) => sum + entry.value.progress);

  bool isItemDropped(String id) => _droppedItems.contains(id);

  Completer<void>? startItem(String id) {
    if (isItemDropped(id)) {
      return null;
    }
    final item = _startedItems[id] = _StartedItem();
    if (token.isCompleted) {
      item.cancel();
    }
    return item.token;
  }

  bool updateItem(String id, int bytes, int totalBytes) =>
      _startedItems[id]?.updateProgress(bytes, totalBytes) ?? false;

  void finishItem(String id) {
    if (_unfinishedItems.remove(id)) {
      _finishedCount++;
    }
    _startedItems.remove(id);
  }

  void deferWifiOnlyItems() {
    for (final id in _unfinishedItems.intersection(wifiOnlyItemIds)) {
      if (_dropItem(id) != null) {
        onItemDeferred?.call(id);
      }
    }
  }

  _StartedItem? _dropItem(String id) {
    _unfinishedItems.remove(id);
    _droppedItems.add(id);
    return _startedItems[id]?..cancel();
  }

  void abortUnlessItemDropped(String id) {
    if (!isItemDropped(id)) {
      abort();
    }
  }

  void abort() {
    aborted = true;
  }

  void cancel() {
    aborted = true;
    if (!token.isCompleted) {
      token.complete();
    }
    _cancelStartedItems();
  }

  void _cancelStartedItems() {
    for (final item in _startedItems.values) {
      item.cancel();
    }
  }
}

class _StartedItem {
  static const _progressInterval = Duration(milliseconds: 100);

  final Completer<void> token = Completer<void>();
  double progress = 0;
  final Stopwatch _sinceUpdate = Stopwatch();

  bool updateProgress(int bytes, int totalBytes) {
    if (_sinceUpdate.isRunning && _sinceUpdate.elapsed < _progressInterval && bytes < totalBytes) {
      return false;
    }
    _sinceUpdate
      ..reset()
      ..start();
    progress = totalBytes > 0 ? bytes / totalBytes : 0;
    return true;
  }

  void cancel() {
    if (!token.isCompleted) {
      token.complete();
    }
  }
}
