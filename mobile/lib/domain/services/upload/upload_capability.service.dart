import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/models/upload/upload_capability.model.dart';
import 'package:immich_mobile/domain/services/upload/rufh_protocol.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:logging/logging.dart';

class UploadCapabilityService {
  UploadCapabilityService({this.client});

  final http.Client? client;
  final Logger _logger = Logger('UploadCapabilityService');

  static const Duration _probeTimeout = Duration(seconds: 5);

  static bool _revalidatedInProcess = false;

  static void resetRevalidationMarker() => _revalidatedInProcess = false;

  http.Client get _httpClient => client ?? NetworkRepository.client;

  Future<UploadCapability> detect({bool skipIfJustRevalidated = false}) async {
    final endpoint = Store.get(StoreKey.serverEndpoint, '');
    if (skipIfJustRevalidated && _revalidatedInProcess && endpoint.isNotEmpty) {
      _revalidatedInProcess = false;
      return cached() ?? const UploadCapability(protocol: UploadProtocol.legacy);
    }
    final capability = endpoint.isEmpty
        ? const UploadCapability(protocol: UploadProtocol.legacy)
        : await _probe(endpoint);
    if (capability == null) {
      final previous = cached();
      _logger.warning(
        'upload.capability probe failed, keeping ${previous?.protocol.name ?? UploadProtocol.legacy.name}',
      );
      return previous ?? const UploadCapability(protocol: UploadProtocol.legacy);
    }
    _logger.info(
      'upload.capability protocol=${capability.protocol.name} maxAppendSize=${capability.maxAppendSize} '
      'minSize=${capability.minSize} maxSize=${capability.maxSize}',
    );
    await Store.put(StoreKey.uploadCapability, jsonEncode(capability.toJson()));
    return capability;
  }

  Future<void> revalidateAfterEndpointChange(String previousEndpoint) async {
    final current = Store.get(StoreKey.serverEndpoint, '');
    if (previousEndpoint.isEmpty || previousEndpoint == current) {
      return;
    }
    if (current.isEmpty) {
      await Store.delete(StoreKey.uploadCapability);
      _revalidatedInProcess = false;
      return;
    }
    final probed = await _probe(current);
    if (probed == null) {
      _revalidatedInProcess = false;
      _logger.warning('upload.capability revalidation inconclusive; keeping cached capability and retrying after auth');
      return;
    }
    _logger.info(
      'upload.capability protocol=${probed.protocol.name} maxAppendSize=${probed.maxAppendSize} '
      'minSize=${probed.minSize} maxSize=${probed.maxSize}',
    );
    await Store.put(StoreKey.uploadCapability, jsonEncode(probed.toJson()));
    _revalidatedInProcess = true;
  }

  UploadCapability? cached() => parse(Store.tryGet(StoreKey.uploadCapability));

  static UploadCapability? parse(String? raw) {
    if (raw == null) {
      return null;
    }
    try {
      return UploadCapability.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> markLegacy() async {
    await Store.put(
      StoreKey.uploadCapability,
      jsonEncode(const UploadCapability(protocol: UploadProtocol.legacy).toJson()),
    );
  }

  Future<UploadCapability?> _probe(String endpoint) async {
    try {
      final request = http.Request('OPTIONS', Uri.parse('$endpoint/uploads'))..followRedirects = false;
      final response = await _httpClient.send(request).timeout(_probeTimeout);
      await drainBounded(response.stream);
      final headers = response.headers;
      final acceptPatch = headers['accept-patch']?.toLowerCase() ?? '';
      final uploadLimit = headers['upload-limit'];
      if (response.statusCode == 200 && (acceptPatch.contains(rufhPatchContentType) || uploadLimit != null)) {
        final limits = parseUploadLimit(uploadLimit);
        return UploadCapability(
          protocol: UploadProtocol.immichV4,
          maxAppendSize: limits.maxAppendSize,
          minSize: limits.minSize,
          maxSize: limits.maxSize,
          maxAgeSeconds: limits.maxAgeSeconds,
        );
      }
      if (response.statusCode == 404 || response.statusCode == 405) {
        return const UploadCapability(protocol: UploadProtocol.legacy);
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}

class UploadLimits {
  const UploadLimits({this.maxAppendSize, this.minSize, this.maxSize, this.maxAgeSeconds});

  final int? maxAppendSize;
  final int? minSize;
  final int? maxSize;
  final int? maxAgeSeconds;
}

UploadLimits parseUploadLimit(String? headerValue) {
  if (headerValue == null) {
    return const UploadLimits();
  }
  int? maxAppendSize;
  int? minSize;
  int? maxSize;
  int? maxAgeSeconds;
  for (final part in headerValue.split(',')) {
    final segment = part.trim();
    final separator = segment.indexOf('=');
    if (separator == -1) {
      continue;
    }
    final key = segment.substring(0, separator).trim();
    final raw = segment.substring(separator + 1).trim();
    final value = int.tryParse(raw);
    if (value == null || value < 0) {
      continue;
    }
    switch (key) {
      case 'max-append-size':
        maxAppendSize = value > 0 ? (value < rufhMinPieceSize ? rufhMinPieceSize : value) : null;
      case 'min-size':
        minSize = value;
      case 'max-size':
        maxSize = value;
      case 'max-age':
        maxAgeSeconds = value;
    }
  }
  return UploadLimits(maxAppendSize: maxAppendSize, minSize: minSize, maxSize: maxSize, maxAgeSeconds: maxAgeSeconds);
}
