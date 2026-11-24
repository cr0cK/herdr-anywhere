/// TOFU known-host pin model per `SSH.md` §5.
library;

import 'host_validation.dart';

/// Persisted Trust-On-First-Use SSH host key pin.
final class KnownHostPin {
  static const int schemaVersion = 1;

  factory KnownHostPin({
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    required int version,
    required DateTime trustedAt,
  }) => KnownHostPin.validated(
    hostPortKey: hostPortKey,
    keyType: keyType,
    fingerprintSha256: fingerprintSha256,
    version: version,
    trustedAt: trustedAt,
  );

  const KnownHostPin._({
    required this.hostPortKey,
    required this.keyType,
    required this.fingerprintSha256,
    required this.version,
    required this.trustedAt,
  });

  /// Creates and validates a [KnownHostPin], canonicalizing [hostPortKey].
  factory KnownHostPin.validated({
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    required int version,
    required DateTime trustedAt,
  }) {
    final canonicalKey = _canonicalizeHostPortKey(hostPortKey);
    if (keyType.isEmpty || keyType != keyType.trim()) {
      throw const ModelValidationException(
        'keyType',
        'Key type must be non-empty without leading or trailing whitespace.',
      );
    }
    final validFingerprint = validateFingerprintSha256(fingerprintSha256);
    if (version < 1) {
      throw const ModelValidationException(
        'version',
        'Pin version must be >= 1.',
      );
    }
    return KnownHostPin._(
      hostPortKey: canonicalKey,
      keyType: keyType,
      fingerprintSha256: validFingerprint,
      version: version,
      trustedAt: validateUtcTimestamp(trustedAt, field: 'trustedAt'),
    );
  }

  /// Parses and validates a persisted known-host pin JSON record.
  factory KnownHostPin.fromJson(Map<String, dynamic> json) {
    final hostPortKey = json['hostPortKey'];
    final keyType = json['keyType'];
    final fingerprintSha256 = json['fingerprintSha256'];
    final version = json['version'];
    final trustedAtRaw = json['trustedAt'];
    if (hostPortKey is! String ||
        keyType is! String ||
        fingerprintSha256 is! String ||
        version is! int ||
        trustedAtRaw is! String) {
      throw const FormatException(
        'KnownHostPin JSON missing required field or has invalid type.',
      );
    }
    return KnownHostPin.validated(
      hostPortKey: hostPortKey,
      keyType: keyType,
      fingerprintSha256: fingerprintSha256,
      version: version,
      trustedAt: parseStrictIso8601Utc(trustedAtRaw, field: 'trustedAt'),
    );
  }

  /// Extracts a parseable `hostPortKey` from a raw JSON map for quarantine
  /// indexing when full pin validation fails (§6). Returns `null` if unparseable.
  static String? tryExtractHostPortKey(Object? rawRecord) {
    if (rawRecord is! Map) return null;
    final rawKey = rawRecord['hostPortKey'];
    if (rawKey is! String || rawKey.trim().isEmpty) return null;
    try {
      return _canonicalizeHostPortKey(rawKey);
    } on FormatException {
      return null;
    }
  }

  final String hostPortKey;
  final String keyType;
  final String fingerprintSha256;
  final int version;
  final DateTime trustedAt;

  /// Canonical formatting helper delegating to [formatHostPortKey].
  static String formatKey(String host, int port) =>
      formatHostPortKey(host, port);

  /// Returns `true` if [presentedKeyType] and [presentedFingerprintSha256]
  /// exactly match this pin.
  bool matches(String presentedKeyType, String presentedFingerprintSha256) =>
      keyType == presentedKeyType &&
      fingerprintSha256 == presentedFingerprintSha256;

  Map<String, dynamic> toJson() => {
    'hostPortKey': hostPortKey,
    'keyType': keyType,
    'fingerprintSha256': fingerprintSha256,
    'version': version,
    'trustedAt': trustedAt.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KnownHostPin &&
          runtimeType == other.runtimeType &&
          hostPortKey == other.hostPortKey &&
          keyType == other.keyType &&
          fingerprintSha256 == other.fingerprintSha256 &&
          version == other.version &&
          trustedAt.toUtc() == other.trustedAt.toUtc();

  @override
  int get hashCode => Object.hash(
    hostPortKey,
    keyType,
    fingerprintSha256,
    version,
    trustedAt.toUtc(),
  );
}

String _canonicalizeHostPortKey(String rawKey) {
  final trimmed = rawKey.trim();
  final lastColon = trimmed.lastIndexOf(':');
  if (lastColon <= 0 || lastColon == trimmed.length - 1) {
    throw const ModelValidationException(
      'hostPortKey',
      'hostPortKey must end with :<port>.',
    );
  }
  final hostPart = trimmed.substring(0, lastColon);
  final portPart = trimmed.substring(lastColon + 1);
  final port = int.tryParse(portPart);
  if (port == null || port < 1 || port > 65535) {
    throw ModelValidationException(
      'hostPortKey',
      'hostPortKey has invalid port "$portPart".',
    );
  }
  // If hostPart contains colons, it must be bracketed `[<ipv6>]` per §5.
  if (hostPart.contains(':') &&
      !(hostPart.startsWith('[') && hostPart.endsWith(']'))) {
    throw const ModelValidationException(
      'hostPortKey',
      'IPv6 hostPortKey must bracket the address as [<ipv6>]:<port>.',
    );
  }
  return formatHostPortKey(hostPart, port);
}
