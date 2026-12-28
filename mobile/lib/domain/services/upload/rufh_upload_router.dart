import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:immich_mobile/data/db/upload/dao/rufh_upload.dart';
import 'package:immich_mobile/domain/models/asset/asset_metadata.model.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/asset.service.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';
import 'package:immich_mobile/domain/services/upload/rufh_upload_worker.dart';
import 'package:immich_mobile/domain/services/upload/upload_capability.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:logging/logging.dart';

enum RufhUploadMode { resumableV4, manualStandard, serverLegacy }

class RufhUploadInfo {
  const RufhUploadInfo({
    required this.deviceAssetId,
    this.reservationKey,
    required this.fileCreatedAt,
    required this.fileModifiedAt,
    required this.isFavorite,
    required this.livePhotoVideoId,
    required this.iCloudId,
    this.visibility,
    this.metadata,
    this.checksum,
    this.reacquireFile,
  });

  final String deviceAssetId;
  final String? reservationKey;
  final DateTime fileCreatedAt;
  final DateTime fileModifiedAt;
  final bool? isFavorite;
  final String? livePhotoVideoId;
  final String? iCloudId;
  final String? visibility;
  final List<RemoteAssetMetadataItem>? metadata;
  final String? checksum;
  final Future<File?> Function()? reacquireFile;
}

typedef StockUpload = Future<UploadResult> Function(String? fallbackReason);

class RufhUploadRouter {
  RufhUploadRouter({
    required RufhUploadRepository uploads,
    RufhUploadWorker? worker,
    bool Function()? isRufh,
    bool Function()? isStandardUploadForced,
  }) : _uploads = uploads,
       _worker = worker ?? RufhUploadWorker(uploads: uploads),
       _isRufh = isRufh ?? _serverSupportsRufh,
       _isStandardUploadForced = isStandardUploadForced ?? _forceStandardUploads;

  RufhUploadRouter.disabled() : _uploads = null, _worker = null, _isRufh = _never, _isStandardUploadForced = _never;

  final RufhUploadRepository? _uploads;
  final RufhUploadWorker? _worker;
  final bool Function() _isRufh;
  final bool Function() _isStandardUploadForced;
  final Logger _logger = Logger('RufhUploadRouter');
  final Map<String, Future<void>> _inFlightByChecksum = {};

  static const _motionSuffix = ':livePhotoVideo';
  static const Duration _orphanReservationTtl = Duration(hours: 72);

  static bool _never() => false;

  static bool _forceStandardUploads() => Store.get(StoreKey.forceStandardUploads, false);

  static bool _serverSupportsRufh() => _supportsRufh(UploadCapabilityService().cached());

  static bool _supportsRufh(UploadCapability? capability) =>
      !const bool.fromEnvironment('RUFH_FORCE_LEGACY') && capability?.protocol == UploadProtocol.immichV4;

  static RufhUploadMode modeFor({required bool forcedStandard, required bool serverSupportsRufh}) {
    if (forcedStandard) {
      return RufhUploadMode.manualStandard;
    }
    return serverSupportsRufh ? RufhUploadMode.resumableV4 : RufhUploadMode.serverLegacy;
  }

  static RufhUploadMode modeForCapability({required bool forcedStandard, required UploadCapability? capability}) =>
      modeFor(forcedStandard: forcedStandard, serverSupportsRufh: _supportsRufh(capability));

  static RufhUploadMode currentMode() =>
      modeFor(forcedStandard: _forceStandardUploads(), serverSupportsRufh: _serverSupportsRufh());

  ValueListenable<int>? get untimedWork => _worker?.untimedWork;

  RufhUploadMode get mode => modeFor(forcedStandard: _isStandardUploadForced(), serverSupportsRufh: _isRufh());

  Future<UploadResult> upload({
    required File file,
    required String originalFileName,
    required RufhUploadInfo info,
    required Completer<void>? cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
    required String logContext,
    required StockUpload stock,
  }) async {
    final worker = _worker;
    final uploads = _uploads;
    if (worker == null || uploads == null) {
      return stock(null);
    }
    if (_isStandardUploadForced() || !_isRufh()) {
      return worker.runUntimed(() => stock(null));
    }
    if (info.reacquireFile == null) {
      bool exists;
      try {
        // ignore: avoid_slow_async_io
        exists = await file.exists();
      } catch (_) {
        exists = false;
      }
      if (!exists) {
        return UploadResult.error(errorMessage: 'Asset file not found on device');
      }
    }
    final capability = UploadCapabilityService().cached();
    if (capability != null) {
      int? size;
      try {
        size = await file.length();
      } catch (_) {
        size = null;
      }
      if (size != null && !capability.allowsResumableSize(size)) {
        return worker.runUntimed(() => stock(null));
      }
    }
    try {
      await uploads.getByLocalAssetId(info.reservationKey ?? info.deviceAssetId);
    } catch (error, stackTrace) {
      _logger.warning('Could not read resumable reservations, using a standard upload', error, stackTrace);
      return worker.runUntimed(() => stock(null));
    }
    final checksum = info.checksum;
    if (checksum == null || checksum.isEmpty) {
      return _uploadResumable(
        worker,
        file: file,
        originalFileName: originalFileName,
        info: info,
        cancelToken: cancelToken,
        onProgress: onProgress,
        logContext: logContext,
        stock: stock,
      );
    }
    final previous = _inFlightByChecksum[checksum];
    final gate = Completer<void>();
    final gateFuture = gate.future;
    _inFlightByChecksum[checksum] = gateFuture;
    try {
      if (previous != null) {
        await previous;
      }
      return await _uploadResumable(
        worker,
        file: file,
        originalFileName: originalFileName,
        info: info,
        cancelToken: cancelToken,
        onProgress: onProgress,
        logContext: logContext,
        stock: stock,
      );
    } finally {
      if (!gate.isCompleted) {
        gate.complete();
      }
      if (identical(_inFlightByChecksum[checksum], gateFuture)) {
        unawaited(_inFlightByChecksum.remove(checksum));
      }
    }
  }

  Future<UploadResult> _uploadResumable(
    RufhUploadWorker worker, {
    required File file,
    required String originalFileName,
    required RufhUploadInfo info,
    required Completer<void>? cancelToken,
    void Function(int bytes, int totalBytes)? onProgress,
    required String logContext,
    required StockUpload stock,
  }) async {
    final result = await worker.run(
      file: file,
      originalFileName: originalFileName,
      deviceAssetId: info.deviceAssetId,
      reservationKey: info.reservationKey,
      fileCreatedAt: info.fileCreatedAt,
      fileModifiedAt: info.fileModifiedAt,
      isFavorite: info.isFavorite,
      livePhotoVideoId: info.livePhotoVideoId,
      iCloudId: info.iCloudId,
      visibility: info.visibility,
      metadata: info.metadata,
      checksum: info.checksum,
      reacquireFile: info.reacquireFile,
      abortTrigger: cancelToken?.future,
      onProgress: onProgress,
      logContext: logContext,
    );
    if (!result.isLegacyFallback) {
      return result;
    }
    final serverAnswered = result.statusCode != null;
    return serverAnswered
        ? worker.runUntimed(() => stock(vUploadFallbackNotSupported))
        : stock(vUploadFallbackNotSupported);
  }

  Future<List<LocalAsset>> orderCandidates(List<LocalAsset> candidates) async {
    final uploads = _uploads;
    if (uploads == null) {
      return candidates;
    }
    final Set<String> inFlight;
    try {
      inFlight = await uploads.getInFlightLocalAssetIds();
    } catch (error, stackTrace) {
      _logger.warning('Could not list resumable reservations', error, stackTrace);
      return candidates;
    }
    bool hasReservation(LocalAsset asset) =>
        inFlight.contains(asset.localId) || inFlight.contains('${asset.localId}$_motionSuffix');
    return [...candidates.where(hasReservation), ...candidates.where((asset) => !hasReservation(asset))];
  }

  Future<void> forgetAsset(String localId) async {
    final uploads = _uploads;
    if (uploads == null) {
      return;
    }
    try {
      await uploads.deleteByLocalAssetId(localId);
      await uploads.deleteByLocalAssetId('$localId$_motionSuffix');
    } catch (error, stackTrace) {
      _logger.warning('Could not delete the resumable reservations of $localId', error, stackTrace);
    }
  }

  Future<void> dropStaleReservations(AssetService assets) async {
    final uploads = _uploads;
    if (uploads == null) {
      return;
    }
    final Set<String> keys;
    try {
      keys = await uploads.getInFlightLocalAssetIds();
    } catch (error, stackTrace) {
      _logger.warning('Could not list resumable reservations', error, stackTrace);
      return;
    }
    for (final key in keys) {
      try {
        final isMotion = key.endsWith(_motionSuffix);
        final local = await assets.getLocalAsset(isMotion ? key.substring(0, key.length - _motionSuffix.length) : key);
        if (local == null) {
          final row = await uploads.getByLocalAssetId(key);
          if (row != null && DateTime.now().difference(row.createdAt) > _orphanReservationTtl) {
            await uploads.deleteByLocalAssetId(key);
          }
          continue;
        }
        if (local.remoteId == null) {
          continue;
        }
        if (!isMotion) {
          final row = await uploads.getByLocalAssetId(key);
          if (row == null || row.checksum != local.checksum) {
            continue;
          }
        }
        await uploads.deleteByLocalAssetId(key);
      } catch (error, stackTrace) {
        _logger.warning('Could not check resumable reservation $key', error, stackTrace);
      }
    }
  }
}
