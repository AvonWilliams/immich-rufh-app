import 'dart:async';
import 'dart:convert';

const int rufhInteropVersion = 11;
const int rufhDefaultPieceSize = 85 * 1024 * 1024;
const int rufhMinPieceSize = 1 * 1024 * 1024;
const Duration rufhSlowPiece = Duration(seconds: 60);
const String rufhPatchContentType = 'application/partial-upload';

const int rufhMaxDetailLength = 200;
const int rufhMaxDrainBytes = 64 * 1024;
const Duration rufhDrainTimeout = Duration(seconds: 5);

final RegExp _rufhIdPattern = RegExp(r'^[A-Za-z0-9._-]+$');
final RegExp _rufhControlChars = RegExp(r'[\x00-\x1f\x7f]+');
final RegExp _rufhFailedHostLookupQuoted = RegExp(r"Failed host lookup:\s*'[^']*'");
final RegExp _rufhFailedHostLookupUnquoted = RegExp(r'Failed host lookup:\s*[^\s,;]+');
final RegExp _rufhFailedConnect = RegExp(r'Failed to connect to\s+[^\s,;]+');
final RegExp _rufhUrlPattern = RegExp(r'''https?://[^\s'",;<>()\[\]]+''');
final RegExp _rufhHostPortPattern = RegExp(
  r'\b(?:[A-Za-z0-9-]+\.)+[A-Za-z0-9-]+:\d{1,5}\b|\b[A-Za-z][A-Za-z0-9-]*:\d{1,5}\b',
);
final RegExp _rufhHostnamePattern = RegExp(r'\b(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}\b');
final RegExp _rufhIpv4Pattern = RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}\b');
final RegExp _rufhIpv6Pattern = RegExp(
  r'\[?(?:\b(?:(?:[0-9a-fA-F]{1,4}:){7}[0-9a-fA-F]{1,4}|(?:[0-9a-fA-F]{1,4}:)+(?::[0-9a-fA-F]{1,4})+)'
  r'|::(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4})*)?)(?:%\w+)?\]?',
);
final RegExp _rufhWindowsPathPattern = RegExp(r'''\b[A-Za-z]:\\[^\s'"]+''');
final RegExp _rufhUnixPathPattern = RegExp(r'''(?<![\w.:/])/(?:[A-Za-z0-9._~-]+/)*[A-Za-z0-9._~-]+''');

/// Strips URLs, host names, IP addresses and local file paths from diagnostic
/// text before it is logged, persisted or shown to the user.
String sanitizeRufhDetail(String value) {
  var cleaned = value.replaceAll(_rufhControlChars, ' ');
  cleaned = cleaned.replaceAll(_rufhFailedHostLookupQuoted, 'Failed host lookup: [HOST]');
  cleaned = cleaned.replaceAll(_rufhFailedHostLookupUnquoted, 'Failed host lookup: [HOST]');
  cleaned = cleaned.replaceAll(_rufhFailedConnect, 'Failed to connect to [HOST]');
  cleaned = cleaned.replaceAll(_rufhUrlPattern, '[URL]');
  cleaned = cleaned.replaceAll(_rufhHostPortPattern, '[HOST]');
  cleaned = cleaned.replaceAll(_rufhHostnamePattern, '[HOST]');
  cleaned = cleaned.replaceAll(_rufhIpv4Pattern, '[IP]');
  cleaned = cleaned.replaceAll(_rufhIpv6Pattern, '[IP]');
  cleaned = cleaned.replaceAll(_rufhWindowsPathPattern, '[PATH]');
  cleaned = cleaned.replaceAll(_rufhUnixPathPattern, '[PATH]');
  cleaned = cleaned.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  if (cleaned.length <= rufhMaxDetailLength) {
    return cleaned;
  }
  return '${cleaned.substring(0, rufhMaxDetailLength)}...';
}

/// Server-minted upload and asset identifiers are restricted to a URL-safe set
/// so they can never inject path segments into `/uploads/$id` or `/assets/$id`.
bool isValidRufhId(String id) {
  if (id.isEmpty || id.length > 128) {
    return false;
  }
  if (id == '.' || id == '..') {
    return false;
  }
  return _rufhIdPattern.hasMatch(id);
}

/// Extracts the trailing id from a `Location` header or stored upload URL,
/// validating the raw path segments before any percent-decoding or
/// normalisation can hide traversal tricks.
String? parseRufhIdFromLocation(String? location) {
  if (location == null) {
    return null;
  }
  var raw = location.trim();
  if (raw.isEmpty) {
    return null;
  }
  final queryIndex = raw.indexOf('?');
  if (queryIndex != -1) {
    raw = raw.substring(0, queryIndex);
  }
  final fragmentIndex = raw.indexOf('#');
  if (fragmentIndex != -1) {
    raw = raw.substring(0, fragmentIndex);
  }
  final schemeIndex = raw.indexOf('://');
  if (schemeIndex != -1) {
    final afterScheme = raw.substring(schemeIndex + 3);
    final slash = afterScheme.indexOf('/');
    raw = slash == -1 ? '' : afterScheme.substring(slash);
  } else if (raw.startsWith('//')) {
    final slash = raw.indexOf('/', 2);
    raw = slash == -1 ? '' : raw.substring(slash);
  }
  if (raw.isEmpty || raw.contains('\\') || raw.contains('%')) {
    return null;
  }
  final parts = raw.split('/').where((part) => part.isNotEmpty).toList();
  if (parts.isEmpty) {
    return null;
  }
  for (final part in parts) {
    if (part == '.' || part == '..') {
      return null;
    }
  }
  final last = parts.last;
  return isValidRufhId(last) ? last : null;
}

/// Drains at most [maxBytes] within [timeout], cancelling the subscription if
/// the server keeps sending. Stops a hostile/captive-portal response from
/// holding a request open or buffering without bound.
Future<void> drainBounded(
  Stream<List<int>> stream, {
  int maxBytes = rufhMaxDrainBytes,
  Duration timeout = rufhDrainTimeout,
}) async {
  final done = Completer<void>();
  var received = 0;
  var cancelSubscription = false;
  StreamSubscription<List<int>>? subscription;
  Timer? timer;
  void finish() {
    timer?.cancel();
    timer = null;
    if (!done.isCompleted) {
      done.complete();
    }
  }

  subscription = stream.listen(
    (chunk) {
      received += chunk.length;
      if (received > maxBytes) {
        cancelSubscription = true;
        finish();
      }
    },
    onError: (Object _, StackTrace _) => finish(),
    onDone: finish,
    cancelOnError: true,
  );
  if (!done.isCompleted) {
    timer = Timer(timeout, () {
      cancelSubscription = true;
      finish();
    });
  }
  await done.future;
  if (cancelSubscription) {
    try {
      await subscription.cancel();
    } catch (_) {}
  }
}

const String hInteropVersion = 'upload-draft-interop-version';
const String hUploadLength = 'upload-length';
const String hUploadOffset = 'upload-offset';
const String hUploadComplete = 'upload-complete';
const String hReprDigest = 'repr-digest';
const String hAssetData = 'x-immich-asset-data';
const String hContentType = 'content-type';
const String hLocation = 'location';
const String hRetryAfter = 'retry-after';

const String hUploadFallback = 'x-immich-upload-fallback';
const String vUploadFallbackNotSupported = 'not-supported';

int pieceSize(int? serverMaxAppendSize, {int minPieceBytes = rufhMinPieceSize}) {
  final cap = serverMaxAppendSize;
  if (cap != null && cap > 0) {
    final bounded = cap < minPieceBytes ? minPieceBytes : cap;
    if (bounded < rufhDefaultPieceSize) {
      return bounded;
    }
  }
  return rufhDefaultPieceSize;
}

class RufhPieceSizer {
  RufhPieceSizer({required int start, required int ceiling, int floor = rufhMinPieceSize, this.growAfter = 4})
    : floor = floor,
      _ceiling = ceiling < floor ? floor : ceiling,
      _current = _clampTo(start, ceiling, floor);

  static int _clampTo(int value, int ceiling, int floor) {
    final upper = ceiling < floor ? floor : ceiling;
    if (value < floor) {
      return floor;
    }
    return value > upper ? upper : value;
  }

  final int floor;
  final int growAfter;
  int _current;
  int _ceiling;
  int _cleanStreak = 0;

  int get current => _current;
  int get ceiling => _ceiling;

  void shrink({int? sent}) {
    final base = sent != null && sent < _current ? sent : _current;
    _current = _clampTo(base ~/ 2, _ceiling, floor);
    _cleanStreak = 0;
  }

  void recordCleanPiece() {
    if (++_cleanStreak < growAfter) {
      return;
    }
    _cleanStreak = 0;
    _current = _clampTo(_current + _current ~/ 2, _ceiling, floor);
  }

  void clampCeiling(int ceiling) {
    _ceiling = ceiling < floor ? floor : ceiling;
    _current = _clampTo(_current, _ceiling, floor);
  }
}

String toReprDigest(String base64Sha1) => 'sha=:$base64Sha1:';

String _escapeSfString(String value) => value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');

bool _isPlainAscii(String value) {
  for (final rune in value.runes) {
    if (rune < 0x20 || rune > 0x7e || rune == 0x22 || rune == 0x25 || rune == 0x5c) {
      return false;
    }
  }
  return value.isNotEmpty;
}

String _toDisplayString(String value) {
  final out = StringBuffer('%"');
  for (final byte in utf8.encode(value)) {
    final safe = byte >= 0x20 && byte <= 0x7e && byte != 0x22 && byte != 0x25 && byte != 0x5c;
    if (safe) {
      out.writeCharCode(byte);
    } else {
      out
        ..write('%')
        ..write(byte.toRadixString(16).padLeft(2, '0'));
    }
  }
  out.write('"');
  return out.toString();
}

String _encodeFilename(String value) => _isPlainAscii(value) ? '"${_escapeSfString(value)}"' : _toDisplayString(value);

String _encodeTokenOrString(String value) =>
    RegExp(r'^[a-zA-Z*][a-zA-Z0-9_\-.*/]*$').hasMatch(value) ? value : '"${_escapeSfString(value)}"';

class RufhAssetData {
  const RufhAssetData({
    required this.originalFileName,
    required this.fileCreatedAt,
    required this.fileModifiedAt,
    this.isFavorite,
    this.livePhotoVideoId,
    this.iCloudId,
    this.visibility,
  });

  final String originalFileName;
  final String fileCreatedAt;
  final String fileModifiedAt;
  final bool? isFavorite;
  final String? livePhotoVideoId;
  final String? iCloudId;
  final String? visibility;

  String toStructuredDictionary() {
    final members = <String>[
      'original-file-name=${_encodeFilename(originalFileName)}',
      'file-created-at="${_escapeSfString(fileCreatedAt)}"',
      'file-modified-at="${_escapeSfString(fileModifiedAt)}"',
      if (isFavorite != null) 'is-favorite=${isFavorite! ? "?1" : "?0"}',
      if (livePhotoVideoId != null && livePhotoVideoId!.isNotEmpty)
        'live-photo-video-id="${_escapeSfString(livePhotoVideoId!)}"',
      if (iCloudId != null && iCloudId!.isNotEmpty) 'i-cloud-id="${_escapeSfString(iCloudId!)}"',
      if (visibility != null) 'visibility=${_encodeTokenOrString(visibility!)}',
    ];
    return members.join(', ');
  }
}
