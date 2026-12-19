import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:logging/logging.dart';

const int _maxBodyBytes = 64 * 1024;

enum RufhStatus {
  created,
  appended,
  completed,
  offsetMismatch,
  conflict,
  checksumMismatch,
  inconsistentLength,
  notFound,
  alreadyCompleted,
  quotaExceeded,
  busy,
  tooManyUploads,
  legacyFallback,
  stalled,
  failure,
}

enum RufhCancelResult { removed, alreadyCompleted, unknown }

class RufhResult {
  const RufhResult(
    this.status, {
    this.uploadId,
    this.offset,
    this.uploadLength,
    this.assetId,
    this.retryAfterSeconds,
    this.statusCode,
    this.detail,
  });

  final RufhStatus status;
  final String? uploadId;
  final int? offset;
  final int? uploadLength;
  final String? assetId;
  final int? retryAfterSeconds;
  final int? statusCode;
  final String? detail;
}

class RufhUploadClient {
  RufhUploadClient({
    this.httpClient,
    this.headTimeout = const Duration(seconds: 60),
    this.createTimeout = const Duration(seconds: 60),
    this.completingPatchTimeout = const Duration(minutes: 10),
    this.appendStallTimeout = const Duration(seconds: 45),
    this.nonFinalPatchResponseTimeout = const Duration(seconds: 60),
  });

  final http.Client? httpClient;
  final Duration headTimeout;
  final Duration createTimeout;
  final Duration completingPatchTimeout;
  final Duration appendStallTimeout;
  final Duration nonFinalPatchResponseTimeout;
  final Logger _logger = Logger('RufhUploadClient');

  final Expando<_CancelSignal> _cancelSignals = Expando<_CancelSignal>('rufh.cancel');

  _CancelSignal _cancelSignalFor(Future<void> caller) {
    final existing = _cancelSignals[caller];
    if (existing != null) {
      return existing;
    }
    final signal = _CancelSignal();
    _cancelSignals[caller] = signal;
    unawaited(caller.whenComplete(signal.cancel));
    return signal;
  }

  // Visible for tests to assert that aborted signals release their listeners.
  int cancelListenerCountForTest(Future<void> abortTrigger) => _cancelSignals[abortTrigger]?._listeners.length ?? 0;

  http.Client get _client => httpClient ?? NetworkRepository.uploadClient;

  String get _endpoint => Store.get(StoreKey.serverEndpoint);

  Uri _endpointUri(List<String> segments) {
    final base = Uri.parse(_endpoint);
    final baseSegments = base.pathSegments.where((segment) => segment.isNotEmpty);
    return base.replace(pathSegments: [...baseSegments, ...segments]);
  }

  Future<RufhResult> create({
    required int totalBytes,
    required String base64Sha1,
    required RufhAssetData assetData,
    Future<void>? abortTrigger,
  }) async {
    final cancelSignal = abortTrigger == null ? null : _cancelSignalFor(abortTrigger);
    final timeout = _AbortOrTimeout(cancelSignal, createTimeout);
    final request = http.AbortableRequest('POST', _endpointUri(const ['uploads']), abortTrigger: timeout.trigger)
      ..followRedirects = false
      ..headers[hUploadLength] = '$totalBytes'
      ..headers[hInteropVersion] = '$rufhInteropVersion'
      ..headers[hUploadComplete] = '?0'
      ..headers[hReprDigest] = toReprDigest(base64Sha1)
      ..headers[hAssetData] = assetData.toStructuredDictionary();

    try {
      final response = await _client.send(request).timeout(createTimeout);
      final status = response.statusCode;
      final headers = response.headers;
      final location = headers[hLocation];
      final uploadId = _parseLocationId(location);

      switch (status) {
        case 201:
          await drainBounded(response.stream);
          return RufhResult(RufhStatus.created, uploadId: uploadId, offset: 0);
        case 104:
          await drainBounded(response.stream);
          return const RufhResult(
            RufhStatus.failure,
            statusCode: 104,
            detail: 'Interim 104 response could not be consumed as a final answer',
          );
        case 200:
          final assetId = _parseAssetId(await _readBody(response.stream));
          if (assetId == null || assetId.isEmpty) {
            return const RufhResult(
              RufhStatus.failure,
              statusCode: 200,
              detail: 'Server returned 200 without a valid asset id',
            );
          }
          return RufhResult(RufhStatus.completed, assetId: assetId, uploadId: uploadId);
        case 409:
          final body = await _readBody(response.stream);
          return RufhResult(RufhStatus.conflict, statusCode: 409, detail: _message(body));
        case 400:
          return _map400(await _readBody(response.stream));
        case 404:
        case 405:
          await drainBounded(response.stream);
          return RufhResult(RufhStatus.legacyFallback, statusCode: status);
        case 429:
          await drainBounded(response.stream);
          return RufhResult(
            RufhStatus.tooManyUploads,
            retryAfterSeconds: _parseRetryAfter(headers[hRetryAfter]),
            statusCode: 429,
          );
        case 503:
          await drainBounded(response.stream);
          return RufhResult(
            RufhStatus.busy,
            retryAfterSeconds: _parseRetryAfter(headers[hRetryAfter]),
            statusCode: status,
          );
        default:
          final body = await _readBody(response.stream);
          return RufhResult(RufhStatus.failure, statusCode: status, detail: _message(body));
      }
    } on http.RequestAbortedException {
      if (timeout.timedOut) {
        return RufhResult(RufhStatus.failure, detail: 'Create timed out after ${createTimeout.inSeconds}s');
      }
      rethrow;
    } on TimeoutException {
      timeout.abort();
      return RufhResult(RufhStatus.failure, detail: 'Create timed out after ${createTimeout.inSeconds}s');
    } on http.ClientException catch (error) {
      return RufhResult(RufhStatus.failure, detail: _sanitizeDetail(error.toString()));
    } on IOException catch (error) {
      return RufhResult(RufhStatus.failure, detail: _sanitizeDetail(error.toString()));
    } finally {
      timeout.dispose();
    }
  }

  Future<RufhResult> createConventional({
    required File file,
    required int totalBytes,
    required String base64Sha1,
    required RufhAssetData assetData,
    Future<void>? abortTrigger,
    void Function(int bytes, int totalBytes)? onProgress,
  }) async {
    final cancelSignal = abortTrigger == null ? null : _cancelSignalFor(abortTrigger);
    final timeout = _AbortOrTimeout(cancelSignal, completingPatchTimeout);
    final request = RufhProgressStreamedRequest(
      'POST',
      _endpointUri(const ['uploads']),
      abortTrigger: timeout.trigger,
      onProgress: onProgress,
    )..contentLength = totalBytes;
    request.followRedirects = false;
    request.headers
      ..[hContentType] = 'application/octet-stream'
      ..[hInteropVersion] = '$rufhInteropVersion'
      ..[hUploadLength] = '$totalBytes'
      ..[hReprDigest] = toReprDigest(base64Sha1)
      ..[hAssetData] = assetData.toStructuredDictionary();
    Object? bodyError;
    StackTrace? bodyStack;
    unawaited(
      _pumpFileBody(
        request,
        file,
        0,
        totalBytes,
        onError: (error, stackTrace) {
          bodyError ??= error;
          bodyStack ??= stackTrace;
        },
      ),
    );

    try {
      final response = await _client.send(request).timeout(completingPatchTimeout);
      final status = response.statusCode;
      switch (status) {
        case 200:
          final assetId = _parseAssetId(await _readBody(response.stream));
          if (assetId == null || assetId.isEmpty) {
            return const RufhResult(
              RufhStatus.failure,
              statusCode: 200,
              detail: 'Server returned 200 without a valid asset id',
            );
          }
          return RufhResult(RufhStatus.completed, assetId: assetId);
        case 409:
          final body = await _readBody(response.stream);
          return RufhResult(RufhStatus.conflict, statusCode: 409, detail: _message(body));
        case 400:
          return _map400(await _readBody(response.stream));
        case 404:
        case 405:
          await drainBounded(response.stream);
          return RufhResult(RufhStatus.legacyFallback, statusCode: status);
        case 413:
          await drainBounded(response.stream);
          return const RufhResult(
            RufhStatus.failure,
            statusCode: 413,
            detail: 'File is too large for a single-request upload',
          );
        default:
          final body = await _readBody(response.stream);
          return RufhResult(RufhStatus.failure, statusCode: status, detail: _message(body));
      }
    } on FileSystemException {
      rethrow;
    } on http.RequestAbortedException {
      _rethrowCapturedFileError(bodyError, bodyStack);
      if (timeout.timedOut) {
        return RufhResult(
          RufhStatus.failure,
          detail: 'Conventional upload timed out after ${completingPatchTimeout.inSeconds}s',
        );
      }
      rethrow;
    } on TimeoutException {
      _rethrowCapturedFileError(bodyError, bodyStack);
      timeout.abort();
      return RufhResult(
        RufhStatus.failure,
        detail: 'Conventional upload timed out after ${completingPatchTimeout.inSeconds}s',
      );
    } on http.ClientException catch (error) {
      _rethrowCapturedFileError(bodyError, bodyStack);
      return RufhResult(RufhStatus.failure, detail: _sanitizeDetail(error.toString()));
    } on IOException catch (error) {
      _rethrowCapturedFileError(bodyError, bodyStack);
      return RufhResult(RufhStatus.failure, detail: _sanitizeDetail(error.toString()));
    } finally {
      timeout.dispose();
    }
  }

  Future<RufhResult> append({
    required String uploadId,
    required int offset,
    required File file,
    required int start,
    required int end,
    required bool isLast,
    Future<void>? abortTrigger,
    void Function(int bytes, int totalBytes)? onProgress,
  }) async {
    if (!isValidRufhId(uploadId)) {
      return const RufhResult(RufhStatus.failure, detail: 'Invalid upload id');
    }
    final total = end >= start ? end - start + 1 : 0;
    if (total > 0) {
      // ignore: avoid_slow_async_io
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.notFound) {
        throw FileSystemException('File not found', file.path);
      }
      if (stat.size < end + 1) {
        throw FileSystemException('File shrunk before/during append', file.path);
      }
    }
    final cancelSignal = abortTrigger == null ? null : _cancelSignalFor(abortTrigger);
    final watchdog = total > 0 ? _StallWatchdog(cancelSignal, appendStallTimeout) : null;
    final completeTimer = isLast ? _AbortOrTimeout(cancelSignal, completingPatchTimeout) : null;
    final responseTimer = isLast ? null : _ResponseTimer(nonFinalPatchResponseTimeout);
    if (!isLast && total == 0) {
      responseTimer!.start();
    }
    final request = RufhProgressStreamedRequest(
      'PATCH',
      _endpointUri(['uploads', uploadId]),
      abortTrigger: _combineTriggers([abortTrigger, watchdog?.trigger, completeTimer?.trigger, responseTimer?.trigger]),
      onProgress: onProgress,
      onChunk: (watchdog == null && (responseTimer == null || total == 0))
          ? null
          : (bytes, totalBytes) {
              if (bytes >= totalBytes) {
                watchdog?.disarm();
                responseTimer?.start();
              } else {
                watchdog?.reset();
              }
            },
    )..contentLength = total;
    request.followRedirects = false;
    request.headers
      ..[hContentType] = rufhPatchContentType
      ..[hInteropVersion] = '$rufhInteropVersion'
      ..[hUploadOffset] = '$offset'
      ..[hUploadComplete] = isLast ? '?1' : '?0';

    Object? bodyError;
    StackTrace? bodyStack;
    if (total > 0) {
      unawaited(
        _pumpFileBody(
          request,
          file,
          start,
          end + 1,
          onError: (error, stackTrace) {
            bodyError ??= error;
            bodyStack ??= stackTrace;
          },
        ),
      );
    } else {
      unawaited(request.sink.close());
    }

    try {
      final responseFuture = _client.send(request);
      final response = isLast
          ? await responseFuture.timeout(completingPatchTimeout)
          : await Future.any<http.StreamedResponse>([
              responseFuture,
              responseTimer!.trigger.then<http.StreamedResponse>((_) {
                throw TimeoutException('Non-final PATCH response timed out');
              }),
            ]);
      final status = response.statusCode;
      final headers = response.headers;

      switch (status) {
        case 204:
          await drainBounded(response.stream);
          return RufhResult(RufhStatus.appended, uploadId: uploadId, offset: _parseInt(headers[hUploadOffset]));
        case 200:
          final assetId = _parseAssetId(await _readBody(response.stream));
          if (assetId == null || assetId.isEmpty) {
            return const RufhResult(
              RufhStatus.failure,
              statusCode: 200,
              detail: 'Server returned 200 without a valid asset id',
            );
          }
          return RufhResult(RufhStatus.completed, assetId: assetId, uploadId: uploadId);
        case 409:
          await drainBounded(response.stream);
          return RufhResult(RufhStatus.offsetMismatch, uploadId: uploadId, offset: _parseInt(headers[hUploadOffset]));
        case 400:
          return _map400(await _readBody(response.stream));
        case 404:
          await drainBounded(response.stream);
          return const RufhResult(RufhStatus.notFound, statusCode: 404);
        case 405:
          await drainBounded(response.stream);
          return const RufhResult(RufhStatus.legacyFallback, statusCode: 405);
        case 429:
        case 503:
          await drainBounded(response.stream);
          return RufhResult(
            RufhStatus.busy,
            retryAfterSeconds: _parseRetryAfter(headers[hRetryAfter]),
            statusCode: status,
          );
        default:
          final body = await _readBody(response.stream);
          return RufhResult(
            RufhStatus.failure,
            statusCode: status,
            detail: _message(body) ?? 'Server returned HTTP $status',
          );
      }
    } on FileSystemException {
      rethrow;
    } on http.RequestAbortedException {
      if (cancelSignal?.cancelled ?? false) {
        rethrow;
      }
      _rethrowCapturedFileError(bodyError, bodyStack);
      if (watchdog?.stalled ?? false) {
        _logger.warning(
          'upload.append uploadId=$uploadId stalled: no body progress for ${appendStallTimeout.inSeconds}s',
        );
        return RufhResult(
          RufhStatus.stalled,
          detail: 'PATCH stalled: no request progress for ${appendStallTimeout.inSeconds}s',
        );
      }
      if (completeTimer?.timedOut ?? false) {
        return RufhResult(
          RufhStatus.failure,
          detail: 'Completing PATCH timed out after ${completingPatchTimeout.inSeconds}s',
        );
      }
      if (responseTimer?.timedOut ?? false) {
        return RufhResult(
          RufhStatus.stalled,
          detail: 'PATCH stalled: no response within ${nonFinalPatchResponseTimeout.inSeconds}s',
        );
      }
      rethrow;
    } on TimeoutException {
      _rethrowCapturedFileError(bodyError, bodyStack);
      if (isLast) {
        completeTimer?.abort();
        return RufhResult(
          RufhStatus.failure,
          detail: 'Completing PATCH timed out after ${completingPatchTimeout.inSeconds}s',
        );
      }
      if (responseTimer?.timedOut ?? false) {
        return RufhResult(
          RufhStatus.stalled,
          detail: 'PATCH stalled: no response within ${nonFinalPatchResponseTimeout.inSeconds}s',
        );
      }
      rethrow;
    } on http.ClientException catch (error) {
      _rethrowCapturedFileError(bodyError, bodyStack);
      return RufhResult(RufhStatus.failure, detail: _sanitizeDetail(error.toString()));
    } on IOException catch (error) {
      _rethrowCapturedFileError(bodyError, bodyStack);
      return RufhResult(RufhStatus.failure, detail: _sanitizeDetail(error.toString()));
    } finally {
      watchdog?.dispose();
      completeTimer?.dispose();
      responseTimer?.dispose();
    }
  }

  Future<RufhResult> getOffset({required String uploadId, Future<void>? abortTrigger}) async {
    if (!isValidRufhId(uploadId)) {
      return const RufhResult(RufhStatus.failure, detail: 'Invalid upload id');
    }
    final cancelSignal = abortTrigger == null ? null : _cancelSignalFor(abortTrigger);
    final timeout = _AbortOrTimeout(cancelSignal, headTimeout);
    final request = http.AbortableRequest('HEAD', _endpointUri(['uploads', uploadId]), abortTrigger: timeout.trigger)
      ..followRedirects = false
      ..headers[hInteropVersion] = '$rufhInteropVersion';

    try {
      final response = await _client.send(request).timeout(headTimeout);
      await drainBounded(response.stream);
      final status = response.statusCode;
      final headers = response.headers;

      switch (status) {
        case 204:
          final offset = _parseInt(headers[hUploadOffset]);
          final complete = headers[hUploadComplete] == '?1';
          return RufhResult(
            complete ? RufhStatus.completed : RufhStatus.appended,
            uploadId: uploadId,
            offset: complete ? (_parseInt(headers[hUploadLength]) ?? offset) : offset,
            uploadLength: _parseInt(headers[hUploadLength]),
          );
        case 404:
          return const RufhResult(RufhStatus.notFound, statusCode: 404);
        case 405:
          return const RufhResult(RufhStatus.legacyFallback, statusCode: 405);
        case 429:
        case 503:
          return RufhResult(
            RufhStatus.busy,
            retryAfterSeconds: _parseRetryAfter(headers[hRetryAfter]),
            statusCode: status,
          );
        default:
          return RufhResult(RufhStatus.failure, statusCode: status, detail: 'Server returned HTTP $status');
      }
    } on http.RequestAbortedException {
      if (timeout.timedOut) {
        return RufhResult(RufhStatus.failure, detail: 'HEAD timed out after ${headTimeout.inSeconds}s');
      }
      rethrow;
    } on TimeoutException {
      timeout.abort();
      return RufhResult(RufhStatus.failure, detail: 'HEAD timed out after ${headTimeout.inSeconds}s');
    } on http.ClientException catch (error) {
      return RufhResult(RufhStatus.failure, detail: _sanitizeDetail(error.toString()));
    } on IOException catch (error) {
      return RufhResult(RufhStatus.failure, detail: _sanitizeDetail(error.toString()));
    } finally {
      timeout.dispose();
    }
  }

  Future<RufhCancelResult> cancel({required String uploadId, Future<void>? abortTrigger}) async {
    if (!isValidRufhId(uploadId)) {
      return RufhCancelResult.unknown;
    }
    final cancelSignal = abortTrigger == null ? null : _cancelSignalFor(abortTrigger);
    final timeout = _AbortOrTimeout(cancelSignal, headTimeout);
    final request = http.AbortableRequest('DELETE', _endpointUri(['uploads', uploadId]), abortTrigger: timeout.trigger)
      ..followRedirects = false;
    try {
      final response = await _client.send(request).timeout(headTimeout);
      final status = response.statusCode;
      if (status == 204 || status == 404) {
        await drainBounded(response.stream);
        return RufhCancelResult.removed;
      }
      final body = await _readBody(response.stream);
      if (status == 400 && _message(body) == 'Upload is already complete') {
        return RufhCancelResult.alreadyCompleted;
      }
      return RufhCancelResult.unknown;
    } on http.RequestAbortedException {
      if (!timeout.timedOut) {
        rethrow;
      }
      _logger.warning('Cancel of upload $uploadId timed out after ${headTimeout.inSeconds}s');
      return RufhCancelResult.unknown;
    } on TimeoutException {
      timeout.abort();
      _logger.warning('Cancel of upload $uploadId timed out after ${headTimeout.inSeconds}s');
      return RufhCancelResult.unknown;
    } on http.ClientException catch (error) {
      _logger.warning('Failed to cancel upload $uploadId: ${_sanitizeDetail(error.toString())}');
      return RufhCancelResult.unknown;
    } on IOException catch (error) {
      _logger.warning('Failed to cancel upload $uploadId: ${_sanitizeDetail(error.toString())}');
      return RufhCancelResult.unknown;
    } finally {
      timeout.dispose();
    }
  }

  Future<bool> putMobileAppMetadata(
    String assetId,
    Map<String, dynamic> value, {
    Future<void>? abortTrigger,
    String key = 'mobile-app',
  }) async {
    if (!isValidRufhId(assetId)) {
      _logger.warning('Refusing to update $key metadata for an invalid asset id');
      return false;
    }
    final cancelSignal = abortTrigger == null ? null : _cancelSignalFor(abortTrigger);
    final timeout = _AbortOrTimeout(cancelSignal, headTimeout);
    final request =
        http.AbortableRequest('PUT', _endpointUri(['assets', assetId, 'metadata']), abortTrigger: timeout.trigger)
          ..followRedirects = false
          ..body = jsonEncode({
            'items': [
              {'key': key, 'value': value},
            ],
          });
    request.headers[hContentType] = 'application/json';
    try {
      final response = await _client.send(request).timeout(headTimeout);
      await drainBounded(response.stream);
      return response.statusCode == 200 || response.statusCode == 204;
    } on http.RequestAbortedException {
      if (timeout.timedOut) {
        _logger.warning('Timed out updating $key metadata for $assetId after ${headTimeout.inSeconds}s');
        return false;
      }
      rethrow;
    } on TimeoutException {
      timeout.abort();
      _logger.warning('Timed out updating $key metadata for $assetId after ${headTimeout.inSeconds}s');
      return false;
    } catch (error) {
      _logger.warning('Failed to update $key metadata for $assetId: ${_sanitizeDetail(error.toString())}');
      return false;
    } finally {
      timeout.dispose();
    }
  }

  static Future<void> _pumpFileBody(
    http.StreamedRequest request,
    File file,
    int start,
    int end, {
    required void Function(Object error, StackTrace stackTrace) onError,
  }) async {
    Object? failure;
    StackTrace? failureStack;
    try {
      await for (final chunk in file.openRead(start, end)) {
        request.sink.add(chunk);
      }
    } catch (error, stackTrace) {
      failure = error;
      failureStack = stackTrace;
    }
    if (failure != null) {
      final stack = failureStack ?? StackTrace.current;
      onError(failure, stack);
      try {
        request.sink.addError(failure, stack);
      } catch (_) {}
    }
    try {
      await request.sink.close();
    } catch (_) {}
  }

  static void _rethrowCapturedFileError(Object? error, StackTrace? stackTrace) {
    if (error is FileSystemException) {
      Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
    }
    if (error is PathNotFoundException) {
      Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
    }
  }

  RufhResult _map400(String body) {
    final type = _problemType(body);
    final message = _message(body);
    if (type == 'inconsistent-upload-length') {
      return RufhResult(RufhStatus.inconsistentLength, statusCode: 400, detail: message);
    }
    if (message == 'File on server does not match provided checksum') {
      return RufhResult(RufhStatus.checksumMismatch, statusCode: 400, detail: message);
    }
    if (message == 'Quota has been exceeded!' || (type != null && type.endsWith('quota-exceeded'))) {
      return RufhResult(RufhStatus.quotaExceeded, statusCode: 400, detail: message);
    }
    if (message == 'Upload is already complete') {
      return RufhResult(RufhStatus.alreadyCompleted, statusCode: 400, detail: message);
    }
    return RufhResult(RufhStatus.failure, statusCode: 400, detail: message);
  }

  static String? _message(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final message = decoded['message'];
        if (message is String) {
          return _sanitizeDetail(message);
        }
        final errors = decoded['errors'];
        if (errors is List && errors.isNotEmpty) {
          final first = errors.first;
          if (first is Map && first['message'] is String) {
            return _sanitizeDetail(first['message'] as String);
          }
        }
      }
      return null;
    } catch (_) {
      final fallback = _sanitizeDetail(body);
      return fallback.isEmpty ? null : fallback;
    }
  }

  static Future<String> _readBody(http.ByteStream stream) async {
    final builder = BytesBuilder(copy: false);
    var remaining = _maxBodyBytes;
    await for (final chunk in stream) {
      if (remaining <= 0) {
        continue;
      }
      final take = chunk.length <= remaining ? chunk.length : remaining;
      builder.add(chunk.sublist(0, take));
      remaining -= take;
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  static String _sanitizeDetail(String value) => sanitizeRufhDetail(value);

  static String? _parseAssetId(String body) {
    try {
      final id = (jsonDecode(body) as Map<String, dynamic>)['id'];
      if (id is! String || !isValidRufhId(id)) {
        return null;
      }
      return id;
    } catch (_) {
      return null;
    }
  }

  static String? _problemType(String body) {
    try {
      final type = (jsonDecode(body) as Map<String, dynamic>)['type'] as String?;
      final hash = type?.indexOf('#');
      return hash == null ? type : type!.substring(hash + 1);
    } catch (_) {
      return null;
    }
  }

  static int? _parseInt(String? value) => value == null ? null : int.tryParse(value);

  static String? _parseLocationId(String? location) => parseRufhIdFromLocation(location);

  static Future<void>? _combineTriggers(List<Future<void>?> triggers) {
    final active = triggers.whereType<Future<void>>().toList();
    if (active.isEmpty) {
      return null;
    }
    if (active.length == 1) {
      return active.first;
    }
    final completer = Completer<void>();
    for (final trigger in active) {
      unawaited(
        trigger.then((_) {
          if (!completer.isCompleted) {
            completer.complete();
          }
        }),
      );
    }
    return completer.future;
  }

  static int? _parseRetryAfter(String? value) {
    if (value == null) {
      return null;
    }
    final seconds = int.tryParse(value.trim());
    if (seconds == null || seconds < 0) {
      return null;
    }
    return _clampRetryAfter(seconds);
  }

  static int _clampRetryAfter(int seconds) {
    if (seconds < 1) {
      return 1;
    }
    return seconds > 300 ? 300 : seconds;
  }
}

class RufhProgressStreamedRequest extends http.StreamedRequest with http.Abortable {
  RufhProgressStreamedRequest(super.method, super.url, {this.abortTrigger, this.onProgress, this.onChunk});

  @override
  final Future<void>? abortTrigger;

  final void Function(int bytes, int totalBytes)? onProgress;
  final void Function(int bytes, int totalBytes)? onChunk;

  @override
  http.ByteStream finalize() {
    final byteStream = super.finalize();
    if (onProgress == null && onChunk == null) {
      return byteStream;
    }

    final total = contentLength ?? 0;
    var bytes = 0;
    final stream = byteStream.transform(
      StreamTransformer.fromHandlers(
        handleData: (List<int> data, EventSink<List<int>> sink) {
          bytes += data.length;
          onProgress?.call(bytes, total);
          onChunk?.call(bytes, total);
          sink.add(data);
        },
      ),
    );
    return http.ByteStream(stream);
  }
}

class _StallWatchdog {
  _StallWatchdog(this._caller, this._timeout) {
    _arm();
    final caller = _caller;
    if (caller != null) {
      _callerListener = _onCallerCancel;
      caller.addListener(_callerListener!);
    }
  }

  final Duration _timeout;
  final Completer<void> _completer = Completer<void>();
  Timer? _timer;
  bool _stalled = false;
  bool _disarmed = false;
  _CancelSignal? _caller;
  void Function()? _callerListener;

  Future<void> get trigger => _completer.future;
  bool get stalled => _stalled;

  void _arm() {
    _timer?.cancel();
    _timer = Timer(_timeout, () {
      if (!_completer.isCompleted) {
        _stalled = true;
        _completer.complete();
      }
    });
  }

  void reset() {
    if (_disarmed || _completer.isCompleted) {
      return;
    }
    _arm();
  }

  void disarm() {
    _disarmed = true;
    _timer?.cancel();
  }

  void _onCallerCancel() {
    if (!_completer.isCompleted) {
      _timer?.cancel();
      _completer.complete();
    }
  }

  void dispose() {
    _disarmed = true;
    _timer?.cancel();
    final listener = _callerListener;
    if (listener != null) {
      _caller?.removeListener(listener);
    }
    _caller = null;
    _callerListener = null;
  }
}

class _CancelSignal {
  final List<void Function()> _listeners = [];
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) => _listeners.remove(listener);

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    final listeners = List.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

class _AbortOrTimeout {
  _AbortOrTimeout(_CancelSignal? signal, Duration timeout) : _signal = signal {
    if (signal != null && signal.cancelled) {
      _completer.complete();
      return;
    }
    if (signal != null) {
      _listener = _onAbort;
      signal.addListener(_listener!);
    }
    _timer = Timer(timeout, () {
      if (!_completer.isCompleted) {
        _timedOut = true;
        _completer.complete();
      }
    });
  }

  final _CancelSignal? _signal;
  Timer? _timer;
  void Function()? _listener;
  final Completer<void> _completer = Completer<void>();
  bool _timedOut = false;

  Future<void> get trigger => _completer.future;
  bool get timedOut => _timedOut;

  void _onAbort() {
    if (!_completer.isCompleted) {
      _timer?.cancel();
      _completer.complete();
    }
  }

  void abort() {
    if (!_completer.isCompleted) {
      _timer?.cancel();
      _timedOut = true;
      _completer.complete();
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    final listener = _listener;
    if (listener != null) {
      _signal?.removeListener(listener);
      _listener = null;
    }
  }
}

class _ResponseTimer {
  _ResponseTimer(this._timeout);

  final Duration _timeout;
  final Completer<void> _completer = Completer<void>();
  Timer? _timer;
  bool _started = false;
  bool _timedOut = false;

  Future<void> get trigger => _completer.future;
  bool get timedOut => _timedOut;

  void start() {
    if (_started || _completer.isCompleted) {
      return;
    }
    _started = true;
    _timer = Timer(_timeout, () {
      if (!_completer.isCompleted) {
        _timedOut = true;
        _completer.complete();
      }
    });
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}
