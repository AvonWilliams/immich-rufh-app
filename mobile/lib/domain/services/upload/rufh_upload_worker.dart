import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' show sha1;
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/data/db/upload/dao/rufh_upload.dart';
import 'package:immich_mobile/data/db/upload/table/rufh_upload.drift.dart';
import 'package:immich_mobile/domain/models/asset/asset_metadata.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';
import 'package:immich_mobile/domain/services/upload/upload_capability.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/rufh_upload_client.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:logging/logging.dart';

const int maxConventionalFallbackBytes = 85 * 1024 * 1024;

class RufhUploadWorker {
  RufhUploadWorker({
    required this.uploads,
    this.localAssets,
    RufhUploadClient? uploadClient,
    Duration? headRetryDelay,
    List<Duration>? headRetryDelays,
    this.retryDelay,
    this.refreshEndpoint,
    this.stopwatchFactory = Stopwatch.new,
    this.minPieceSize = rufhMinPieceSize,
  }) : _client = uploadClient ?? RufhUploadClient(),
       headRetryDelays =
           headRetryDelays ??
           (headRetryDelay == null
               ? defaultHeadRetryDelays
               : List<Duration>.filled(defaultHeadRetryDelays.length, headRetryDelay));

  final RufhUploadRepository uploads;
  final LocalAssetRepository? localAssets;
  final RufhUploadClient _client;
  final Logger _logger = Logger('RufhUploadWorker');
  final ValueNotifier<int> _untimedWork = ValueNotifier(0);
  final Stopwatch Function() stopwatchFactory;
  final int minPieceSize;
  final List<Duration> headRetryDelays;
  final Future<void> Function(Duration duration, Future<void>? abortTrigger)? retryDelay;
  final Future<bool> Function()? refreshEndpoint;

  static const List<Duration> defaultHeadRetryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 15),
    Duration(seconds: 20),
    Duration(seconds: 25),
  ];
  static const int _maxRestarts = 3;
  static const int _maxStalledAppends = 5;

  ValueListenable<int> get untimedWork => _untimedWork;

  Future<UploadResult> run({
    required File file,
    required String originalFileName,
    required String deviceAssetId,
    String? reservationKey,
    required DateTime fileCreatedAt,
    required DateTime fileModifiedAt,
    required bool? isFavorite,
    required String? livePhotoVideoId,
    required String? iCloudId,
    String? visibility,
    List<RemoteAssetMetadataItem>? metadata,
    String? checksum,
    required Future<void>? abortTrigger,
    void Function(int bytes, int totalBytes)? onProgress,
    Future<File?> Function()? reacquireFile,
    required String logContext,
  }) async {
    final key = reservationKey ?? deviceAssetId;
    final capability = UploadCapabilityService().cached() ?? const UploadCapability(protocol: UploadProtocol.immichV4);
    final piece = pieceSize(capability.maxAppendSize, minPieceBytes: minPieceSize);
    final sizer = RufhPieceSizer(start: piece, ceiling: piece, floor: minPieceSize);

    void clampSizerToCapability() {
      final updated = UploadCapabilityService().cached();
      if (updated == null) {
        return;
      }
      final updatedPiece = pieceSize(updated.maxAppendSize, minPieceBytes: minPieceSize);
      if (updatedPiece < sizer.ceiling) {
        sizer.clampCeiling(updatedPiece);
      }
    }

    try {
      final initial = await _statOrReacquire(file, reacquireFile, deviceAssetId);
      var currentFile = initial.file;
      var fileSize = initial.stat.size;
      var fileMtime = initial.stat.modified;
      var reacquired = initial.reacquired;
      if (initial.stat.type == FileSystemEntityType.notFound || fileSize < 0) {
        return UploadResult.error(errorMessage: 'Asset file not found on device');
      }

      Future<UploadResult> finish(
        String uploadId,
        String? assetId, {
        bool allowUploadIdFallback = false,
        bool deleteReservation = false,
      }) async {
        final resolved = assetId ?? (allowUploadIdFallback ? uploadId : null);
        if (resolved == null || !isValidRufhId(resolved)) {
          return UploadResult.error(errorMessage: 'Server did not return an asset id');
        }
        if (deleteReservation) {
          await uploads.deleteByLocalAssetId(key);
        }
        _logger.info('upload.done deviceAssetId=$deviceAssetId uploadId=$uploadId assetId=$resolved bytes=$fileSize');
        await _applyMetadata(resolved, metadata, abortTrigger);
        return UploadResult.success(remoteAssetId: resolved);
      }

      final cachedChecksum = (checksum?.isNotEmpty ?? false) ? checksum : null;
      final initialChecksum = cachedChecksum ?? await _hashFileSha1(currentFile);
      if (initialChecksum == null) {
        return UploadResult.error(errorMessage: 'Failed to hash asset $deviceAssetId');
      }
      var base64Sha1 = initialChecksum;

      final assetData = RufhAssetData(
        originalFileName: originalFileName,
        fileCreatedAt: fileCreatedAt.toUtc().toIso8601String(),
        fileModifiedAt: fileModifiedAt.toUtc().toIso8601String(),
        isFavorite: isFavorite,
        livePhotoVideoId: livePhotoVideoId,
        iCloudId: iCloudId,
        visibility: visibility,
      );

      var row = await uploads.getByLocalAssetId(key);
      if (row != null) {
        final source = await _sourceCheck(row, fileSize, currentFile);
        if (source.hashFailed) {
          return UploadResult.error(errorMessage: 'Failed to hash asset $deviceAssetId');
        }
        final livePhotoChanged = row.livePhotoPairId != livePhotoVideoId;
        if (source.changed || livePhotoChanged) {
          if (reservationKey == null) {
            await _repairCachedChecksum(deviceAssetId, cachedChecksum, source.checksum);
          }
          final discarded = await _discard(key, row, abortTrigger);
          if (discarded == RufhCancelResult.unknown) {
            _logger.warning(
              'upload.defer deviceAssetId=$deviceAssetId uploadId=${_uploadIdFromStoredUrl(row.uploadUrl) ?? 'invalid'} reason=unconfirmed-cancel',
            );
            return UploadResult.deferred(
              reason: 'The old reservation could not be cancelled; keeping it for the next run',
            );
          }
          row = null;
          if (source.checksum != null) {
            base64Sha1 = source.checksum!;
          }
        }
      }

      var restarts = 0;
      var conventionalTried = false;
      runLoop:
      while (true) {
        String uploadId;
        int offset;
        if (row == null) {
          final created = await _create(
            deviceAssetId,
            assetData,
            fileSize,
            base64Sha1,
            abortTrigger,
            onEndpointRefreshed: clampSizerToCapability,
          );
          final createdCode = created.statusCode;
          final fallbackCap = _conventionalFallbackCap(UploadCapabilityService().cached()?.maxAppendSize);
          final resumableStartFailed =
              created.status == RufhStatus.failure &&
              (createdCode == null || createdCode == 104) &&
              fileSize <= fallbackCap;
          if (resumableStartFailed && !conventionalTried) {
            conventionalTried = true;
            restarts++;
            if (restarts > _maxRestarts) {
              return UploadResult.error(
                statusCode: created.statusCode,
                errorMessage: _detailOr(created.detail, 'Failed to create upload'),
              );
            }
            _logger.info(
              'upload.fallback deviceAssetId=$deviceAssetId reason=resumable-start-failed '
              'httpStatus=${created.statusCode} detail=${created.detail}',
            );
            Future<RufhResult> sendInOneRequest() => _client.createConventional(
              file: currentFile,
              totalBytes: fileSize,
              base64Sha1: base64Sha1,
              assetData: assetData,
              abortTrigger: abortTrigger,
              onProgress: onProgress,
            );
            final conventional = createdCode == null ? await sendInOneRequest() : await runUntimed(sendInOneRequest);
            if (conventional.status == RufhStatus.completed) {
              if (cachedChecksum != null && cachedChecksum == base64Sha1) {
                final fresh = await _hashFileSha1(currentFile);
                if (fresh == null) {
                  return UploadResult.error(errorMessage: 'Failed to hash asset $deviceAssetId');
                }
                if (fresh != base64Sha1) {
                  if (reservationKey == null) {
                    await _repairCachedChecksum(deviceAssetId, cachedChecksum, fresh);
                  }
                  base64Sha1 = fresh;
                  conventionalTried = false;
                  continue;
                }
              }
              return await finish(conventional.assetId ?? '', conventional.assetId);
            }
            if (conventional.status == RufhStatus.quotaExceeded) {
              return UploadResult.error(
                statusCode: 400,
                errorMessage: 'Quota has been exceeded!',
                isQuotaExceeded: true,
              );
            }
            if (conventional.status == RufhStatus.conflict) {
              return UploadResult.deferred(
                reason: _detailOr(conventional.detail, 'Another upload of this file is in progress'),
              );
            }
            final endpointRejected =
                conventional.status == RufhStatus.legacyFallback ||
                (conventional.status == RufhStatus.failure && conventional.statusCode == null);
            if (endpointRejected) {
              return UploadResult.legacyFallback(statusCode: conventional.statusCode);
            }
            _logger.warning(
              'upload.fallback-failed deviceAssetId=$deviceAssetId status=${conventional.status.name} '
              'httpStatus=${conventional.statusCode} detail=${conventional.detail}',
            );
            if (conventional.status == RufhStatus.failure && conventional.statusCode == 413) {
              return UploadResult.error(
                statusCode: 413,
                errorMessage: _detailOr(conventional.detail, 'File is too large for a single-request upload'),
              );
            }
            return UploadResult.error(
              statusCode: conventional.statusCode,
              errorMessage: _detailOr(conventional.detail, 'Conventional upload failed (${conventional.status.name})'),
            );
          }
          if (created.status == RufhStatus.completed && cachedChecksum != null && cachedChecksum == base64Sha1) {
            final fresh = await _hashFileSha1(currentFile);
            if (fresh == null) {
              return UploadResult.error(errorMessage: 'Failed to hash asset $deviceAssetId');
            }
            if (fresh != base64Sha1) {
              if (reservationKey == null) {
                await _repairCachedChecksum(deviceAssetId, cachedChecksum, fresh);
              }
              _logger.info('upload.restart deviceAssetId=$deviceAssetId reason=duplicate-stale-checksum');
              base64Sha1 = fresh;
              continue;
            }
          }
          switch (created.status) {
            case RufhStatus.created:
              final createdId = created.uploadId;
              if (createdId == null) {
                return UploadResult.error(statusCode: 201, errorMessage: 'Server did not return an upload location');
              }
              uploadId = createdId;
              offset = 0;
              await _upsert(
                key,
                Store.get(StoreKey.serverEndpoint),
                uploadId,
                fileSize,
                base64Sha1,
                fileMtime,
                livePhotoVideoId,
              );
              row = await uploads.getByLocalAssetId(key);
              _logger.info('upload.create deviceAssetId=$deviceAssetId uploadId=$uploadId uploadLength=$fileSize');
            case RufhStatus.completed:
              return await finish(created.uploadId ?? '', created.assetId);
            case RufhStatus.conflict:
              _logger.info('upload.defer deviceAssetId=$deviceAssetId reason=create-conflict');
              return UploadResult.deferred(
                reason: _detailOr(created.detail, 'Another upload of this file is in progress'),
              );
            case RufhStatus.legacyFallback:
              if (created.statusCode != 404) {
                await UploadCapabilityService().markLegacy();
              }
              return UploadResult.legacyFallback(statusCode: created.statusCode);
            case RufhStatus.quotaExceeded:
              return UploadResult.error(
                statusCode: 400,
                errorMessage: 'Quota has been exceeded!',
                isQuotaExceeded: true,
              );
            case RufhStatus.tooManyUploads:
              _logger.info('upload.defer deviceAssetId=$deviceAssetId reason=too-many-unfinished');
              return UploadResult.deferred(reason: 'Too many unfinished uploads on the server; the next run retries');
            case RufhStatus.inconsistentLength:
              restarts++;
              if (restarts > _maxRestarts) {
                return UploadResult.error(statusCode: 400, errorMessage: 'Inconsistent upload length');
              }
              try {
                // ignore: avoid_slow_async_io
                final refreshedStat = await currentFile.stat();
                if (refreshedStat.type != FileSystemEntityType.notFound) {
                  fileSize = refreshedStat.size;
                  fileMtime = refreshedStat.modified;
                }
                final freshHash = await _hashFileSha1(currentFile);
                if (freshHash != null && freshHash != base64Sha1) {
                  if (reservationKey == null) {
                    await _repairCachedChecksum(deviceAssetId, cachedChecksum, freshHash);
                  }
                  base64Sha1 = freshHash;
                }
              } catch (_) {}
              _logger.info(
                'upload.restart deviceAssetId=$deviceAssetId reason=create-inconsistent-length restarts=$restarts',
              );
              continue runLoop;
            default:
              return UploadResult.error(
                statusCode: created.statusCode,
                errorMessage: _detailOr(created.detail, 'Failed to create upload (${created.status.name})'),
              );
          }
        } else {
          final storedId = _uploadIdFromStoredUrl(row.uploadUrl);
          if (storedId == null) {
            await uploads.deleteByLocalAssetId(key);
            row = null;
            continue;
          }
          uploadId = storedId;
          final head = await _getOffset(
            deviceAssetId,
            uploadId,
            abortTrigger,
            onEndpointRefreshed: clampSizerToCapability,
          );
          _logHead(deviceAssetId, uploadId, head);
          if (head.status == RufhStatus.failure && head.statusCode == 400) {
            _logger.warning('upload.stale deviceAssetId=$deviceAssetId uploadId=$uploadId reason=head-400');
            await uploads.deleteByLocalAssetId(key);
            row = null;
            continue;
          }
          final headLength = head.uploadLength;
          final headOffset = head.offset;
          final foreign =
              (headLength != null && headLength != row.uploadLength) ||
              (headOffset != null && (headOffset < 0 || headOffset > row.uploadLength));
          if (foreign) {
            _logger.warning(
              'upload.stale deviceAssetId=$deviceAssetId uploadId=$uploadId '
              'headLength=$headLength headOffset=$headOffset rowLength=${row.uploadLength}',
            );
            await uploads.deleteByLocalAssetId(key);
            row = null;
            continue;
          }
          switch (head.status) {
            case RufhStatus.completed:
              return await finish(uploadId, null, allowUploadIdFallback: true, deleteReservation: true);
            case RufhStatus.appended:
              offset = headOffset ?? 0;
            case RufhStatus.notFound:
              await uploads.deleteByLocalAssetId(key);
              row = null;
              continue;
            case RufhStatus.legacyFallback:
              await _client.cancel(uploadId: uploadId, abortTrigger: abortTrigger);
              await uploads.deleteByLocalAssetId(key);
              await UploadCapabilityService().markLegacy();
              return UploadResult.legacyFallback(statusCode: head.statusCode);
            default:
              return UploadResult.error(
                statusCode: head.statusCode,
                errorMessage: _detailOr(head.detail, 'Failed to read upload status (${head.status.name})'),
              );
          }
        }

        onProgress?.call(offset, fileSize);

        final counters = _AppendCounters(offset);
        appendLoop:
        while (offset < fileSize) {
          final pieceNow = sizer.current;
          final end = offset + pieceNow - 1 < fileSize ? offset + pieceNow - 1 : fileSize - 1;
          final watch = stopwatchFactory()..start();
          RufhResult result;
          try {
            result = await _client.append(
              uploadId: uploadId,
              offset: offset,
              file: currentFile,
              start: offset,
              end: end,
              isLast: end == fileSize - 1,
              abortTrigger: abortTrigger,
              onProgress: onProgress == null ? null : (bytes, _) => onProgress(offset + bytes, fileSize),
            );
          } on FileSystemException catch (error) {
            if (reacquired || !_isMissingFile(error) || reacquireFile == null) {
              rethrow;
            }
            reacquired = true;
            final fresh = await reacquireFile();
            if (fresh == null) {
              rethrow;
            }
            // ignore: avoid_slow_async_io
            final freshStat = await fresh.stat();
            if (freshStat.type == FileSystemEntityType.notFound) {
              rethrow;
            }
            final freshHash = await _hashFileSha1(fresh);
            if (freshHash == null) {
              return UploadResult.error(errorMessage: 'Failed to hash asset $deviceAssetId');
            }
            if (freshStat.size == fileSize && freshHash == base64Sha1) {
              _logger.info('upload.reacquire deviceAssetId=$deviceAssetId reason=missing-export');
              currentFile = fresh;
              continue;
            }
            _logger.info('upload.reacquire deviceAssetId=$deviceAssetId reason=missing-export-changed');
            if (row == null) {
              rethrow;
            }
            final discarded = await _discard(key, row, abortTrigger);
            if (discarded == RufhCancelResult.unknown) {
              return UploadResult.deferred(
                reason: 'The old reservation could not be cancelled; keeping it for the next run',
              );
            }
            if (reservationKey == null) {
              await _repairCachedChecksum(deviceAssetId, cachedChecksum, freshHash);
            }
            base64Sha1 = freshHash;
            fileSize = freshStat.size;
            fileMtime = freshStat.modified;
            currentFile = fresh;
            row = null;
            break appendLoop;
          }
          watch.stop();

          _logger.info(
            'upload.append deviceAssetId=$deviceAssetId uploadId=$uploadId offset=$offset '
            'pieceBytes=${end - offset + 1} isLast=${end == fileSize - 1} status=${result.status.name}'
            '${result.statusCode == null ? '' : ' httpStatus=${result.statusCode}'}'
            '${result.detail == null ? '' : ' detail=${result.detail}'}',
          );

          switch (result.status) {
            case RufhStatus.appended:
              final previousOffset = offset;
              final nextOffset = result.offset ?? (end + 1);
              if (nextOffset < 0 || nextOffset <= previousOffset) {
                counters.stalled++;
                _logger.warning(
                  'upload.stalled deviceAssetId=$deviceAssetId uploadId=$uploadId reason=offset-not-advancing '
                  'previous=$previousOffset reported=${result.offset}',
                );
                if (counters.stalled >= _maxStalledAppends) {
                  return UploadResult.error(
                    statusCode: result.statusCode ?? 204,
                    errorMessage: 'Upload offset did not advance (stalled at $previousOffset)',
                  );
                }
                break;
              }
              if (watch.elapsed >= rufhSlowPiece) {
                final before = sizer.current;
                sizer.shrink(sent: end - offset + 1);
                _logger.info(
                  'upload.shrink deviceAssetId=$deviceAssetId reason=slow-piece from=$before to=${sizer.current}',
                );
              } else {
                sizer.recordCleanPiece();
              }
              offset = nextOffset;
              counters.busy = 0;
              if (offset > counters.furthest) {
                counters.furthest = offset;
                counters.stalled = 0;
              }
            case RufhStatus.completed:
              return await finish(uploadId, result.assetId, deleteReservation: true);
            case RufhStatus.offsetMismatch:
              final head = await _getOffset(
                deviceAssetId,
                uploadId,
                abortTrigger,
                onEndpointRefreshed: clampSizerToCapability,
              );
              _logHead(deviceAssetId, uploadId, head, reason: 'after-409');
              if (head.status == RufhStatus.completed) {
                return await finish(uploadId, null, allowUploadIdFallback: true, deleteReservation: true);
              }
              if (head.status == RufhStatus.appended) {
                final resumed = head.offset ?? offset;
                if (resumed > counters.furthest) {
                  counters.furthest = resumed;
                  counters.stalled = 0;
                } else {
                  counters.stalled++;
                }
                if (counters.stalled >= _maxStalledAppends) {
                  return UploadResult.error(statusCode: 409, errorMessage: 'Upload offset kept being rejected');
                }
                offset = resumed;
              } else if (head.status == RufhStatus.notFound) {
                await uploads.deleteByLocalAssetId(key);
                row = null;
                restarts++;
                if (restarts > _maxRestarts) {
                  return UploadResult.error(statusCode: 404, errorMessage: 'Upload kept disappearing');
                }
                break appendLoop;
              } else {
                return UploadResult.error(
                  statusCode: head.statusCode,
                  errorMessage: _detailOr(head.detail, 'Failed to read upload status (${head.status.name})'),
                );
              }
            case RufhStatus.checksumMismatch:
              await uploads.deleteByLocalAssetId(key);
              row = null;
              try {
                // ignore: avoid_slow_async_io
                final refreshedStat = await currentFile.stat();
                if (refreshedStat.type != FileSystemEntityType.notFound) {
                  fileSize = refreshedStat.size;
                  fileMtime = refreshedStat.modified;
                }
                final fresh = await _hashFileSha1(currentFile);
                if (fresh != null && fresh != base64Sha1) {
                  if (reservationKey == null) {
                    await _repairCachedChecksum(deviceAssetId, cachedChecksum, fresh);
                  }
                  base64Sha1 = fresh;
                }
              } catch (_) {}
              restarts++;
              if (restarts > _maxRestarts) {
                return UploadResult.error(
                  statusCode: 400,
                  errorMessage: 'File on server does not match provided checksum',
                );
              }
              _logger.info('upload.restart deviceAssetId=$deviceAssetId reason=checksum-mismatch restarts=$restarts');
              break appendLoop;
            case RufhStatus.inconsistentLength:
              await uploads.deleteByLocalAssetId(key);
              row = null;
              try {
                // ignore: avoid_slow_async_io
                final refreshedStat = await currentFile.stat();
                if (refreshedStat.type != FileSystemEntityType.notFound) {
                  fileSize = refreshedStat.size;
                  fileMtime = refreshedStat.modified;
                }
                final fresh = await _hashFileSha1(currentFile);
                if (fresh != null && fresh != base64Sha1) {
                  if (reservationKey == null) {
                    await _repairCachedChecksum(deviceAssetId, cachedChecksum, fresh);
                  }
                  base64Sha1 = fresh;
                }
              } catch (_) {}
              restarts++;
              if (restarts > _maxRestarts) {
                return UploadResult.error(statusCode: 400, errorMessage: 'Inconsistent upload length');
              }
              _logger.info('upload.restart deviceAssetId=$deviceAssetId reason=inconsistent-length restarts=$restarts');
              break appendLoop;
            case RufhStatus.notFound:
              await uploads.deleteByLocalAssetId(key);
              row = null;
              restarts++;
              if (restarts > _maxRestarts) {
                return UploadResult.error(statusCode: 404, errorMessage: 'Upload not found');
              }
              break appendLoop;
            case RufhStatus.alreadyCompleted:
              final confirm = await _getOffset(
                deviceAssetId,
                uploadId,
                abortTrigger,
                onEndpointRefreshed: clampSizerToCapability,
              );
              _logHead(deviceAssetId, uploadId, confirm, reason: 'after-already-completed');
              if (confirm.status == RufhStatus.completed) {
                return await finish(uploadId, null, allowUploadIdFallback: true, deleteReservation: true);
              }
              if (confirm.status == RufhStatus.notFound) {
                await uploads.deleteByLocalAssetId(key);
                row = null;
                restarts++;
                if (restarts > _maxRestarts) {
                  return UploadResult.error(statusCode: 404, errorMessage: 'Upload not found after already-completed');
                }
                break appendLoop;
              }
              return UploadResult.error(
                statusCode: result.statusCode,
                errorMessage: _detailOr(
                  result.detail,
                  'Upload is already complete but status could not be confirmed (${confirm.status.name})',
                ),
              );
            case RufhStatus.busy:
              if (++counters.busy >= _maxStalledAppends) {
                return UploadResult.error(
                  statusCode: result.statusCode,
                  errorMessage: _detailOr(result.detail, 'Upload busy (${result.status.name})'),
                );
              }
              await _wait(result.retryAfterSeconds, abortTrigger);
            case RufhStatus.tooManyUploads:
              return UploadResult.deferred(reason: 'Too many unfinished uploads on the server; the next run retries');
            case RufhStatus.legacyFallback:
              await _client.cancel(uploadId: uploadId, abortTrigger: abortTrigger);
              await uploads.deleteByLocalAssetId(key);
              await UploadCapabilityService().markLegacy();
              return UploadResult.legacyFallback(statusCode: result.statusCode);
            case RufhStatus.failure:
              if (_isNonRetriableStatus(result.statusCode)) {
                return UploadResult.error(
                  statusCode: result.statusCode,
                  errorMessage: _detailOr(result.detail, 'Upload failed (${result.status.name})'),
                );
              }
              if (result.statusCode == 413) {
                final before = sizer.current;
                sizer.shrink(sent: end - offset + 1);
                if (sizer.current >= before) {
                  return UploadResult.error(
                    statusCode: 413,
                    errorMessage: _detailOr(result.detail, 'Piece size rejected as too large (413)'),
                  );
                }
                final to = sizer.current;
                sizer.clampCeiling(to);
                _logger.info(
                  'upload.shrink deviceAssetId=$deviceAssetId reason=too-large from=$before to=$to ceiling=$to',
                );
                break;
              } else {
                final before = sizer.current;
                sizer.shrink(sent: end - offset + 1);
                final reason = result.statusCode == null ? 'transport-cut' : 'http-${result.statusCode}';
                _logger.info(
                  'upload.shrink deviceAssetId=$deviceAssetId reason=$reason from=$before to=${sizer.current}',
                );
              }
              if (_isEndpointFailureStatus(result.statusCode)) {
                if (await _tryRefreshEndpoint(deviceAssetId, abortTrigger, reason: 'append-transport')) {
                  clampSizerToCapability();
                }
              }
              final head = await _getOffset(
                deviceAssetId,
                uploadId,
                abortTrigger,
                onEndpointRefreshed: clampSizerToCapability,
              );
              _logHead(deviceAssetId, uploadId, head, reason: 'after-failure');
              if (head.status == RufhStatus.completed) {
                return await finish(uploadId, null, allowUploadIdFallback: true, deleteReservation: true);
              }
              if (head.status == RufhStatus.notFound) {
                await uploads.deleteByLocalAssetId(key);
                row = null;
                restarts++;
                if (restarts > _maxRestarts) {
                  return UploadResult.error(statusCode: 404, errorMessage: 'Upload kept disappearing');
                }
                break appendLoop;
              }
              if (head.status == RufhStatus.appended) {
                final resumed = head.offset ?? offset;
                if (resumed > counters.furthest) {
                  counters.furthest = resumed;
                  counters.stalled = 0;
                } else {
                  counters.stalled++;
                }
                if (counters.stalled < _maxStalledAppends) {
                  offset = resumed;
                  break;
                }
              }
              return UploadResult.error(
                statusCode: result.statusCode,
                errorMessage: _detailOr(result.detail, 'Upload failed (${result.status.name})'),
              );
            case RufhStatus.stalled:
              if (await _tryRefreshEndpoint(deviceAssetId, abortTrigger, reason: 'append-stalled')) {
                clampSizerToCapability();
                final head = await _getOffset(
                  deviceAssetId,
                  uploadId,
                  abortTrigger,
                  onEndpointRefreshed: clampSizerToCapability,
                );
                _logHead(deviceAssetId, uploadId, head, reason: 'after-stalled-refresh');
                if (head.status == RufhStatus.completed) {
                  return await finish(uploadId, null, allowUploadIdFallback: true, deleteReservation: true);
                }
                if (head.status == RufhStatus.notFound) {
                  await uploads.deleteByLocalAssetId(key);
                  row = null;
                  restarts++;
                  if (restarts > _maxRestarts) {
                    return UploadResult.error(statusCode: 404, errorMessage: 'Upload kept disappearing');
                  }
                  break appendLoop;
                }
                if (head.status == RufhStatus.appended) {
                  final resumed = head.offset ?? offset;
                  if (resumed > counters.furthest) {
                    counters.furthest = resumed;
                    counters.stalled = 0;
                  } else {
                    counters.stalled++;
                  }
                  if (counters.stalled < _maxStalledAppends) {
                    offset = resumed;
                    break;
                  }
                }
              }
              _logger.warning('upload.defer deviceAssetId=$deviceAssetId uploadId=$uploadId reason=append-stalled');
              return UploadResult.deferred(reason: 'Upload stalled; the next run resumes it');
            case RufhStatus.quotaExceeded:
              return UploadResult.error(
                statusCode: 400,
                errorMessage: 'Quota has been exceeded!',
                isQuotaExceeded: true,
              );
            default:
              return UploadResult.error(
                statusCode: result.statusCode,
                errorMessage: _detailOr(result.detail, 'Upload failed (${result.status.name})'),
              );
          }
        }

        if (offset >= fileSize && row != null) {
          final head = await _getOffset(
            deviceAssetId,
            uploadId,
            abortTrigger,
            onEndpointRefreshed: clampSizerToCapability,
          );
          _logHead(deviceAssetId, uploadId, head, reason: 'after-complete');
          if (head.status == RufhStatus.completed) {
            return await finish(uploadId, null, allowUploadIdFallback: true, deleteReservation: true);
          }
          if (head.status == RufhStatus.notFound) {
            await uploads.deleteByLocalAssetId(key);
            row = null;
            restarts++;
            if (restarts > _maxRestarts) {
              return UploadResult.error(statusCode: 404, errorMessage: 'Upload not found after completion');
            }
            continue runLoop;
          }
          if (head.status == RufhStatus.appended && head.offset != null && head.offset! < fileSize) {
            _logger.info(
              'upload.resume deviceAssetId=$deviceAssetId uploadId=$uploadId '
              'reason=incomplete-head offset=${head.offset}',
            );
            continue runLoop;
          }
          if (head.status == RufhStatus.appended && head.offset == fileSize) {
            var completionBusy = 0;
            var completionMismatch = 0;
            var completionRefreshed = false;
            completionLoop:
            while (true) {
              final done = await _client.append(
                uploadId: uploadId,
                offset: fileSize,
                file: currentFile,
                start: fileSize,
                end: fileSize - 1,
                isLast: true,
                abortTrigger: abortTrigger,
              );
              _logger.info(
                'upload.append deviceAssetId=$deviceAssetId uploadId=$uploadId offset=$fileSize '
                'pieceBytes=0 isLast=true status=${done.status.name}'
                '${done.statusCode == null ? '' : ' httpStatus=${done.statusCode}'}'
                '${done.detail == null ? '' : ' detail=${done.detail}'}',
              );
              switch (done.status) {
                case RufhStatus.completed:
                  return await finish(uploadId, done.assetId, deleteReservation: true);
                case RufhStatus.alreadyCompleted:
                  final confirm = await _getOffset(
                    deviceAssetId,
                    uploadId,
                    abortTrigger,
                    onEndpointRefreshed: clampSizerToCapability,
                  );
                  _logHead(deviceAssetId, uploadId, confirm, reason: 'after-already-completed');
                  if (confirm.status == RufhStatus.completed) {
                    return await finish(uploadId, null, allowUploadIdFallback: true, deleteReservation: true);
                  }
                  if (confirm.status == RufhStatus.notFound) {
                    await uploads.deleteByLocalAssetId(key);
                    row = null;
                    restarts++;
                    if (restarts > _maxRestarts) {
                      return UploadResult.error(statusCode: 404, errorMessage: 'Upload not found after completion');
                    }
                    continue runLoop;
                  }
                  return UploadResult.error(
                    statusCode: done.statusCode,
                    errorMessage: _detailOr(
                      done.detail,
                      'Upload is already complete but status could not be confirmed (${confirm.status.name})',
                    ),
                  );
                case RufhStatus.busy:
                  if (++completionBusy >= _maxStalledAppends) {
                    return UploadResult.deferred(
                      reason: _detailOr(done.detail, 'Upload completion is busy; the next run resumes it'),
                    );
                  }
                  await _wait(done.retryAfterSeconds, abortTrigger);
                  continue completionLoop;
                case RufhStatus.offsetMismatch:
                  completionMismatch++;
                  final synced = await _getOffset(
                    deviceAssetId,
                    uploadId,
                    abortTrigger,
                    onEndpointRefreshed: clampSizerToCapability,
                  );
                  _logHead(deviceAssetId, uploadId, synced, reason: 'after-complete-409');
                  if (synced.status == RufhStatus.completed) {
                    return await finish(uploadId, null, allowUploadIdFallback: true, deleteReservation: true);
                  }
                  if (synced.status == RufhStatus.notFound) {
                    await uploads.deleteByLocalAssetId(key);
                    row = null;
                    restarts++;
                    if (restarts > _maxRestarts) {
                      return UploadResult.error(statusCode: 404, errorMessage: 'Upload not found after completion');
                    }
                    continue runLoop;
                  }
                  if (synced.status == RufhStatus.appended) {
                    final syncedOffset = synced.offset;
                    if (syncedOffset != null && syncedOffset < fileSize) {
                      _logger.info(
                        'upload.resume deviceAssetId=$deviceAssetId uploadId=$uploadId '
                        'reason=complete-offset-mismatch offset=$syncedOffset',
                      );
                      continue runLoop;
                    }
                    if (completionMismatch >= _maxStalledAppends) {
                      return UploadResult.error(statusCode: 409, errorMessage: 'Upload offset kept being rejected');
                    }
                    continue completionLoop;
                  }
                  return UploadResult.error(
                    statusCode: done.statusCode,
                    errorMessage: _detailOr(done.detail, 'Failed to read upload status (${synced.status.name})'),
                  );
                case RufhStatus.checksumMismatch:
                case RufhStatus.inconsistentLength:
                  await uploads.deleteByLocalAssetId(key);
                  row = null;
                  try {
                    // ignore: avoid_slow_async_io
                    final refreshedStat = await currentFile.stat();
                    if (refreshedStat.type != FileSystemEntityType.notFound) {
                      fileSize = refreshedStat.size;
                      fileMtime = refreshedStat.modified;
                    }
                    final fresh = await _hashFileSha1(currentFile);
                    if (fresh != null && fresh != base64Sha1) {
                      if (reservationKey == null) {
                        await _repairCachedChecksum(deviceAssetId, cachedChecksum, fresh);
                      }
                      base64Sha1 = fresh;
                    }
                  } catch (_) {}
                  restarts++;
                  if (restarts > _maxRestarts) {
                    return UploadResult.error(
                      statusCode: 400,
                      errorMessage: done.status == RufhStatus.checksumMismatch
                          ? 'File on server does not match provided checksum'
                          : 'Inconsistent upload length',
                    );
                  }
                  _logger.info(
                    'upload.restart deviceAssetId=$deviceAssetId '
                    'reason=${done.status == RufhStatus.checksumMismatch ? 'checksum-mismatch' : 'inconsistent-length'} '
                    'restarts=$restarts',
                  );
                  continue runLoop;
                case RufhStatus.notFound:
                  await uploads.deleteByLocalAssetId(key);
                  row = null;
                  restarts++;
                  if (restarts > _maxRestarts) {
                    return UploadResult.error(statusCode: 404, errorMessage: 'Upload did not complete');
                  }
                  continue runLoop;
                case RufhStatus.stalled:
                  if (!completionRefreshed) {
                    completionRefreshed = true;
                    if (await _tryRefreshEndpoint(deviceAssetId, abortTrigger, reason: 'complete-stalled')) {
                      clampSizerToCapability();
                      continue runLoop;
                    }
                  }
                  return UploadResult.deferred(
                    reason: 'Upload completion could not be confirmed; the next run resumes',
                  );
                case RufhStatus.failure:
                  if (_isNonRetriableStatus(done.statusCode)) {
                    return UploadResult.error(
                      statusCode: done.statusCode,
                      errorMessage: _detailOr(done.detail, 'Upload did not complete (${done.status.name})'),
                    );
                  }
                  if (_isEndpointFailureStatus(done.statusCode) && !completionRefreshed) {
                    completionRefreshed = true;
                    if (await _tryRefreshEndpoint(deviceAssetId, abortTrigger, reason: 'complete-transport')) {
                      clampSizerToCapability();
                      continue runLoop;
                    }
                  }
                  return UploadResult.deferred(
                    reason: 'Upload completion could not be confirmed; the next run resumes',
                  );
                default:
                  return UploadResult.error(
                    statusCode: done.statusCode,
                    errorMessage: _detailOr(done.detail, 'Upload did not complete (${done.status.name})'),
                  );
              }
            }
          }
          return UploadResult.error(errorMessage: 'Upload did not complete (${head.status.name})');
        }
      }
    } on http.RequestAbortedException {
      _logger.info('upload.cancel deviceAssetId=$deviceAssetId reason=aborted');
      _logger.warning('Upload $logContext was cancelled');
      return UploadResult.cancelled();
    } catch (error, stackTrace) {
      final message = sanitizeRufhDetail(error.toString());
      _logger.info('upload.fail deviceAssetId=$deviceAssetId error=$message');
      _logger.warning('Error uploading $logContext: $message', null, stackTrace);
      return UploadResult.error(errorMessage: message.isEmpty ? 'Upload failed' : message);
    }
  }

  Future<RufhResult> _create(
    String deviceAssetId,
    RufhAssetData assetData,
    int fileSize,
    String base64Sha1,
    Future<void>? abortTrigger, {
    void Function()? onEndpointRefreshed,
  }) async {
    var last = const RufhResult(RufhStatus.failure, detail: 'Failed to create upload');
    var refreshedEndpoint = false;
    for (var attempt = 0; attempt < 5; attempt++) {
      final result = await _client.create(
        totalBytes: fileSize,
        base64Sha1: base64Sha1,
        assetData: assetData,
        abortTrigger: abortTrigger,
      );
      last = result;
      if (result.status == RufhStatus.failure && _isEndpointFailureStatus(result.statusCode) && !refreshedEndpoint) {
        refreshedEndpoint = true;
        if (await _tryRefreshEndpoint(deviceAssetId, abortTrigger, reason: 'create-transport')) {
          onEndpointRefreshed?.call();
          attempt--;
          continue;
        }
      }
      final transientFailure =
          result.status == RufhStatus.failure && (result.statusCode == 502 || result.statusCode == 504);
      if (result.status != RufhStatus.busy && !transientFailure) {
        return result;
      }
      if (attempt == 4) {
        break;
      }
      if (result.status == RufhStatus.busy) {
        await _wait(result.retryAfterSeconds, abortTrigger);
      } else {
        await _delay(_createTransientDelay(attempt), abortTrigger);
      }
    }
    if (last.status == RufhStatus.busy) {
      return RufhResult(
        RufhStatus.busy,
        statusCode: last.statusCode,
        retryAfterSeconds: last.retryAfterSeconds,
        detail: _detailOr(last.detail, 'Failed to create upload after 5 attempts (busy)'),
      );
    }
    return RufhResult(
      RufhStatus.failure,
      statusCode: last.statusCode,
      detail: _detailOr(last.detail, 'Failed to create upload after 5 attempts (http ${last.statusCode})'),
    );
  }

  void _logHead(String deviceAssetId, String uploadId, RufhResult head, {String? reason}) {
    _logger.info(
      'upload.head deviceAssetId=$deviceAssetId uploadId=$uploadId offset=${head.offset} '
      'complete=${head.status == RufhStatus.completed} status=${head.status.name}'
      '${reason == null ? '' : ' reason=$reason'}',
    );
  }

  Future<RufhResult> _getOffset(
    String deviceAssetId,
    String uploadId,
    Future<void>? abortTrigger, {
    void Function()? onEndpointRefreshed,
  }) async {
    final delays = headRetryDelays;
    var last = const RufhResult(RufhStatus.busy);
    final attempts = delays.length + 1;
    var refreshedEndpoint = false;
    for (var attempt = 0; attempt < attempts; attempt++) {
      final result = await _client.getOffset(uploadId: uploadId, abortTrigger: abortTrigger);
      last = result;
      if (result.status == RufhStatus.busy) {
        if (attempt + 1 >= attempts) {
          break;
        }
        await _wait(result.retryAfterSeconds, abortTrigger);
        continue;
      }
      if (result.status == RufhStatus.failure) {
        if (_isNonRetriableStatus(result.statusCode)) {
          return result;
        }
        if (_isEndpointFailureStatus(result.statusCode) && !refreshedEndpoint) {
          refreshedEndpoint = true;
          if (await _tryRefreshEndpoint(deviceAssetId, abortTrigger, reason: 'head-transport')) {
            onEndpointRefreshed?.call();
            attempt--;
            continue;
          }
        }
        if (attempt + 1 >= attempts) {
          break;
        }
        await _delay(delays[attempt], abortTrigger);
        continue;
      }
      return result;
    }
    if (last.status == RufhStatus.busy) {
      return RufhResult(
        RufhStatus.busy,
        retryAfterSeconds: last.retryAfterSeconds,
        statusCode: last.statusCode,
        detail: _detailOr(last.detail, 'Upload status unavailable after $attempts attempts (busy)'),
      );
    }
    if (last.status == RufhStatus.failure) {
      return RufhResult(
        RufhStatus.failure,
        statusCode: last.statusCode,
        detail: _detailOr(last.detail, 'Upload status unavailable after $attempts attempts'),
      );
    }
    return last;
  }

  Future<bool> _tryRefreshEndpoint(String deviceAssetId, Future<void>? abortTrigger, {required String reason}) async {
    final refresh = refreshEndpoint;
    if (refresh == null) {
      return false;
    }
    Future<bool> runRefresh() async {
      try {
        return await refresh();
      } on http.RequestAbortedException {
        rethrow;
      } catch (error) {
        _logger.warning(
          'upload.endpoint-refresh-failed deviceAssetId=$deviceAssetId reason=$reason '
          'error=${sanitizeRufhDetail(error.toString())}',
        );
        return false;
      }
    }

    final bool? switched;
    if (abortTrigger == null) {
      switched = await runRefresh();
    } else {
      switched = await Future.any<bool?>([runRefresh(), abortTrigger.then((_) => null)]);
    }
    if (switched == null) {
      throw http.RequestAbortedException();
    }
    if (switched) {
      _logger.info('upload.endpoint-refresh deviceAssetId=$deviceAssetId reason=$reason switched=true');
    }
    return switched;
  }

  static String? _uploadIdFromStoredUrl(String value) => parseRufhIdFromLocation(value);

  static bool _isMissingFile(Object error) =>
      error is PathNotFoundException || (error is FileSystemException && error.osError?.errorCode == 2);

  Future<({File file, FileStat stat, bool reacquired})> _statOrReacquire(
    File file,
    Future<File?> Function()? reacquireFile,
    String deviceAssetId,
  ) async {
    FileStat stat;
    try {
      // ignore: avoid_slow_async_io
      stat = await file.stat();
    } on FileSystemException catch (error) {
      if (!_isMissingFile(error)) {
        rethrow;
      }
      final fresh = await reacquireFile?.call();
      if (fresh == null) {
        rethrow;
      }
      _logger.info('upload.reacquire deviceAssetId=$deviceAssetId reason=missing-export');
      // ignore: avoid_slow_async_io
      return (file: fresh, stat: await fresh.stat(), reacquired: true);
    }
    if (stat.type != FileSystemEntityType.notFound) {
      return (file: file, stat: stat, reacquired: false);
    }
    final fresh = await reacquireFile?.call();
    if (fresh == null) {
      return (file: file, stat: stat, reacquired: false);
    }
    _logger.info('upload.reacquire deviceAssetId=$deviceAssetId reason=missing-export');
    // ignore: avoid_slow_async_io
    return (file: fresh, stat: await fresh.stat(), reacquired: true);
  }

  Future<T> runUntimed<T>(Future<T> Function() work) async {
    _untimedWork.value += 1;
    try {
      return await work();
    } finally {
      _untimedWork.value -= 1;
    }
  }

  Future<String?> _hashFileSha1(File file) async {
    try {
      return await runUntimed(() => _hashInIsolate(file.path));
    } catch (_) {
      return null;
    }
  }

  static Future<String> _hashInIsolate(String path) => Isolate.run(() async {
    final digest = await sha1.bind(File(path).openRead()).first;
    return base64Encode(digest.bytes);
  }, debugName: 'upload-checksum');

  Future<({bool hashFailed, bool changed, String? checksum})> _sourceCheck(
    RufhUploadEntityData row,
    int fileSize,
    File file,
  ) async {
    final fresh = await _hashFileSha1(file);
    if (fresh == null) {
      return (hashFailed: true, changed: false, checksum: null);
    }
    return (hashFailed: false, changed: fileSize != row.uploadLength || fresh != row.checksum, checksum: fresh);
  }

  Future<void> _repairCachedChecksum(String localAssetId, String? cached, String? fresh) async {
    final repository = localAssets;
    if (repository == null || cached == null || fresh == null || fresh == cached) {
      return;
    }
    await repository.updateHashes({localAssetId: fresh});
    _logger.info('upload.checksum-repaired deviceAssetId=$localAssetId');
  }

  Future<void> _applyMetadata(
    String assetId,
    List<RemoteAssetMetadataItem>? metadata,
    Future<void>? abortTrigger,
  ) async {
    if (metadata == null || metadata.isEmpty) {
      return;
    }
    for (final item in metadata) {
      final value = item.value.toJson();
      if (value.isEmpty) {
        continue;
      }
      final updated = await _client.putMobileAppMetadata(assetId, value, abortTrigger: abortTrigger, key: item.key.key);
      if (!updated) {
        _logger.warning('upload.metadata-failed assetId=$assetId key=${item.key.key}');
      }
    }
  }

  Future<RufhCancelResult> _discard(String deviceAssetId, RufhUploadEntityData row, Future<void>? abortTrigger) async {
    final uploadId = _uploadIdFromStoredUrl(row.uploadUrl);
    if (uploadId == null || uploadId.isEmpty) {
      _logger.warning(
        'upload.cancel deviceAssetId=$deviceAssetId uploadId=invalid reason=invalid-stored-url-local-remove',
      );
      await uploads.deleteByLocalAssetId(row.localAssetId);
      return RufhCancelResult.removed;
    }
    _logger.info('upload.cancel deviceAssetId=$deviceAssetId uploadId=$uploadId reason=stale-or-changed');
    var cancelled = await _client.cancel(uploadId: uploadId, abortTrigger: abortTrigger);
    if (cancelled == RufhCancelResult.unknown) {
      cancelled = await _client.cancel(uploadId: uploadId, abortTrigger: abortTrigger);
    }
    if (cancelled != RufhCancelResult.unknown) {
      await uploads.deleteByLocalAssetId(row.localAssetId);
    }
    return cancelled;
  }

  Future<void> _upsert(
    String localAssetId,
    String serverEndpoint,
    String uploadId,
    int uploadLength,
    String checksum,
    DateTime sourceModifiedAt,
    String? livePhotoPairId,
  ) async {
    await uploads.upsert(
      RufhUploadEntityCompanion.insert(
        localAssetId: localAssetId,
        server: serverEndpoint,
        uploadUrl: uploadId,
        uploadLength: uploadLength,
        checksum: checksum,
        sourceModifiedAt: sourceModifiedAt,
        livePhotoPairId: Value(livePhotoPairId),
        createdAt: DateTime.now(),
      ),
    );
  }

  static int _conventionalFallbackCap(int? maxAppendSize) {
    if (maxAppendSize != null && maxAppendSize > 0 && maxAppendSize < maxConventionalFallbackBytes) {
      return maxAppendSize;
    }
    return maxConventionalFallbackBytes;
  }

  static bool _isEndpointFailureStatus(int? statusCode) =>
      statusCode == null || statusCode == 502 || statusCode == 504 || (statusCode >= 520 && statusCode <= 530);

  static bool _isNonRetriableStatus(int? statusCode) =>
      statusCode == 400 || statusCode == 401 || statusCode == 403 || statusCode == 411 || statusCode == 415;

  static String _detailOr(String? detail, String fallback) => (detail == null || detail.isEmpty) ? fallback : detail;

  Duration _createTransientDelay(int attempt) {
    if (headRetryDelays.every((delay) => delay == Duration.zero)) {
      return Duration.zero;
    }
    final factor = 1 << (attempt < 4 ? attempt : 4);
    return Duration(milliseconds: 250 * factor);
  }

  Future<void> _wait(int? retryAfterSeconds, Future<void>? abortTrigger) =>
      _delay(Duration(seconds: retryAfterSeconds ?? 5), abortTrigger);

  Future<void> _delay(Duration duration, Future<void>? abortTrigger) async {
    final override = retryDelay;
    if (override != null) {
      await override(duration, abortTrigger);
      return;
    }
    if (abortTrigger == null) {
      await Future.delayed(duration);
      return;
    }
    final aborted = await Future.any<bool>([Future.delayed(duration, () => false), abortTrigger.then((_) => true)]);
    if (aborted) {
      throw http.RequestAbortedException();
    }
  }
}

class _AppendCounters {
  _AppendCounters(this.furthest);

  int furthest;
  int stalled = 0;
  int busy = 0;
}
