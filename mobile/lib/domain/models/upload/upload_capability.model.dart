enum UploadProtocol { immichV4, legacy }

class UploadCapability {
  const UploadCapability({required this.protocol, this.maxAppendSize, this.minSize, this.maxSize, this.maxAgeSeconds});

  static const int capabilityVersion = 1;

  final UploadProtocol protocol;
  final int? maxAppendSize;
  final int? minSize;
  final int? maxSize;
  final int? maxAgeSeconds;

  bool get isResumable => protocol == UploadProtocol.immichV4;

  bool allowsResumableSize(int byteCount) {
    if (byteCount <= 0) {
      return false;
    }
    final minimum = minSize;
    if (minimum != null && byteCount < minimum) {
      return false;
    }
    final maximum = maxSize;
    if (maximum != null && byteCount > maximum) {
      return false;
    }
    return true;
  }

  factory UploadCapability.fromJson(Map<String, dynamic> json) {
    if (json['capabilityVersion'] != capabilityVersion) {
      throw const FormatException('Unsupported upload capability version');
    }
    return UploadCapability(
      protocol: UploadProtocol.values.byName(json['protocol'] as String),
      maxAppendSize: json['maxAppendSize'] as int?,
      minSize: json['minSize'] as int?,
      maxSize: json['maxSize'] as int?,
      maxAgeSeconds: json['maxAgeSeconds'] as int?,
    );
  }

  Map<String, dynamic> toJson() => {
    'capabilityVersion': capabilityVersion,
    'protocol': protocol.name,
    'maxAppendSize': maxAppendSize,
    'minSize': minSize,
    'maxSize': maxSize,
    'maxAgeSeconds': maxAgeSeconds,
  };
}
