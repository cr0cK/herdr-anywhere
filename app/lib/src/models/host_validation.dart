/// Validation and canonical formatting helpers for hosts, ports, and paths.
library;

import 'dart:convert';

import 'connection_state.dart';

/// Non-blocking inline warning hint shown when a valid IPv4/IPv6 host lies
/// outside Tailscale's CGNAT (`100.64.0.0/10`) and ULA (`fd7a:115c:a1e0::/48`)
/// address ranges.
const String tailscaleHostWarningHint =
    'Tailscale SSH requires a Tailscale host reachable over your tailnet';

/// Exception thrown when a [MachineProfile] or [KnownHostPin] fails validation.
final class ModelValidationException implements FormatException {
  const ModelValidationException(this.field, this.message);

  final String field;

  @override
  final String message;

  @override
  int? get offset => null;

  @override
  Object? get source => null;

  @override
  String toString() => 'ModelValidationException($field): $message';
}

final RegExp _uuidV4Regex = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
);

bool isUuidV4(String value) => _uuidV4Regex.hasMatch(value);

final RegExp _rfc1123LabelRegex = RegExp(
  r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$',
);
final RegExp _allDigitsRegex = RegExp(r'^[0-9]+$');
final RegExp _whitespaceOrControlRegex = RegExp(
  r'[\s\x00-\x1F\x7F\u0080-\u009F]',
);
final RegExp _controlCharsRegex = RegExp(r'[\x00-\x1F\x7F\u0080-\u009F]');
final RegExp _sessionNameRegex = RegExp(r'^[A-Za-z0-9._-]{1,64}$');
final RegExp _sessionNameRequiredCharRegex = RegExp(r'[A-Za-z0-9_-]');
final RegExp _sha256FingerprintRegex = RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$');
final RegExp _iso8601WithZoneRegex = RegExp(
  r'^(\d{4})-(\d{2})-(\d{2})[Tt](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?([Zz]|[+-](\d{2}):?(\d{2}))$',
);

enum HostKind { hostname, ipv4, ipv6 }

/// Validated, normalized host representation.
final class NormalizedHost {
  const NormalizedHost({
    required this.host,
    required this.kind,
    required this.isTailscaleAddress,
    this.canonicalIpv6,
  });

  final String host;
  final HostKind kind;
  final bool isTailscaleAddress;
  final String? canonicalIpv6;

  String? get warningHint =>
      isTailscaleAddress ? null : tailscaleHostWarningHint;

  String formatHostPortKey(int port) {
    validatePort(port, AuthMode.tailscaleSsh, enforceAuthMode: false);
    if (kind == HostKind.ipv6) {
      return '[$canonicalIpv6]:$port';
    }
    return '${host.toLowerCase()}:$port';
  }
}

/// Strips optional `[...]` brackets on an IPv6 literal and trims whitespace.
String normalizeHostInput(String raw) {
  if (_controlCharsRegex.hasMatch(raw)) {
    throw const ModelValidationException(
      'host',
      'Host must not contain control characters.',
    );
  }
  final trimmed = raw.trim();
  if (trimmed.length >= 2 && trimmed.startsWith('[') && trimmed.endsWith(']')) {
    final inner = trimmed.substring(1, trimmed.length - 1);
    try {
      Uri.parseIPv6Address(inner);
      return inner;
    } on FormatException {
      return trimmed;
    }
  }
  return trimmed;
}

/// Validates and normalizes [rawHost] per `SSH.md` §6.
NormalizedHost parseAndValidateHost(String rawHost) {
  final host = normalizeHostInput(rawHost);
  if (host.isEmpty) {
    throw const ModelValidationException('host', 'Host is required.');
  }
  if (host.length > 253) {
    throw const ModelValidationException(
      'host',
      'Host must be at most 253 characters.',
    );
  }
  if (_whitespaceOrControlRegex.hasMatch(host)) {
    throw const ModelValidationException(
      'host',
      'Host must not contain whitespace or control characters.',
    );
  }
  if (host.contains('://') ||
      host.contains('/') ||
      host.contains('@') ||
      host.contains('?') ||
      host.contains('#') ||
      host.contains('\\') ||
      host.contains('[') ||
      host.contains(']')) {
    throw const ModelValidationException(
      'host',
      'Enter a bare hostname or IP address without URL scheme, path, user, or brackets.',
    );
  }

  // Try IPv6 first (bare IPv6 contains colons, so check before rejecting ':port').
  try {
    final ipv6Bytes = Uri.parseIPv6Address(host);
    final canonical = formatCanonicalIpv6(ipv6Bytes);
    final isTailscale = _isTailscaleIpv6(ipv6Bytes);
    return NormalizedHost(
      host: host,
      kind: HostKind.ipv6,
      isTailscaleAddress: isTailscale,
      canonicalIpv6: canonical,
    );
  } on FormatException {
    // Not a bare IPv6 address.
  }

  if (host.contains(':')) {
    throw const ModelValidationException(
      'host',
      'Do not include :port in the host field.',
    );
  }

  // Try IPv4.
  try {
    final ipv4Bytes = Uri.parseIPv4Address(host);
    final isTailscale = _isTailscaleIpv4(ipv4Bytes);
    return NormalizedHost(
      host: host,
      kind: HostKind.ipv4,
      isTailscaleAddress: isTailscale,
    );
  } on FormatException {
    // Not a valid IPv4 address.
  }

  // Validate RFC 1123 hostname / short tailnet label.
  final labels = host.split('.');
  if (labels.any((label) => !_rfc1123LabelRegex.hasMatch(label))) {
    throw const ModelValidationException(
      'host',
      'Host must be a valid RFC 1123 hostname, IPv4, or IPv6 address.',
    );
  }
  // Reject malformed numeric IPv4-like strings such as 999.999.999.999 or 100.64.1.
  if (_allDigitsRegex.hasMatch(labels.last)) {
    throw const ModelValidationException(
      'host',
      'Host must be a valid RFC 1123 hostname, IPv4, or IPv6 address.',
    );
  }

  return NormalizedHost(
    host: host,
    kind: HostKind.hostname,
    isTailscaleAddress: true,
  );
}

bool _isTailscaleIpv4(List<int> bytes) {
  // 100.64.0.0/10 -> first octet 100, top 2 bits of second octet == 01 (64..127).
  return bytes.length == 4 && bytes[0] == 100 && (bytes[1] & 0xC0) == 64;
}

bool _isTailscaleIpv6(List<int> bytes) {
  // fd7a:115c:a1e0::/48
  return bytes.length == 16 &&
      bytes[0] == 0xfd &&
      bytes[1] == 0x7a &&
      bytes[2] == 0x11 &&
      bytes[3] == 0x5c &&
      bytes[4] == 0xa1 &&
      bytes[5] == 0xe0;
}

/// Formats 16 IPv6 address bytes into RFC 5952 canonical lowercase form.
String formatCanonicalIpv6(List<int> bytes) {
  if (bytes.length != 16) {
    throw ArgumentError.value(bytes.length, 'bytes', 'Expected 16 IPv6 bytes.');
  }
  final groups = List<int>.generate(
    8,
    (i) => (bytes[2 * i] << 8) | bytes[2 * i + 1],
  );

  // Find longest consecutive run of zero groups of length >= 2 (leftmost on tie).
  var bestStart = -1;
  var bestLen = 0;
  var curStart = -1;
  var curLen = 0;
  for (var i = 0; i < 8; i++) {
    if (groups[i] == 0) {
      if (curStart == -1) {
        curStart = i;
        curLen = 1;
      } else {
        curLen += 1;
      }
      if (curLen >= 2 && curLen > bestLen) {
        bestStart = curStart;
        bestLen = curLen;
      }
    } else {
      curStart = -1;
      curLen = 0;
    }
  }

  if (bestStart == -1) {
    return groups.map((g) => g.toRadixString(16)).join(':');
  }

  final left = groups.sublist(0, bestStart).map((g) => g.toRadixString(16));
  final right = groups
      .sublist(bestStart + bestLen)
      .map((g) => g.toRadixString(16));
  return '${left.join(':')}::${right.join(':')}';
}

/// Formats canonical `hostPortKey` (`<lowercase_host>:<port>` or
/// `[<canonical_lowercase_ipv6>]:<port>`).
String formatHostPortKey(String host, int port) {
  if (port < 1 || port > 65535) {
    throw const ModelValidationException(
      'port',
      'Port must be between 1 and 65535.',
    );
  }
  return parseAndValidateHost(host).formatHostPortKey(port);
}

String validateName(String rawName) {
  if (_controlCharsRegex.hasMatch(rawName)) {
    throw const ModelValidationException(
      'name',
      'Display name must not contain control characters.',
    );
  }
  final trimmed = rawName.trim();
  if (trimmed.isEmpty || trimmed.length > 64) {
    throw const ModelValidationException(
      'name',
      'Display name must be between 1 and 64 characters.',
    );
  }
  return trimmed;
}

int validatePort(int port, AuthMode authMode, {bool enforceAuthMode = true}) {
  if (port < 1 || port > 65535) {
    throw const ModelValidationException(
      'port',
      'Port must be between 1 and 65535.',
    );
  }
  if (enforceAuthMode && authMode == AuthMode.tailscaleSsh && port != 22) {
    throw const ModelValidationException(
      'port',
      'Port must be 22 when authMode is tailscaleSsh.',
    );
  }
  return port;
}

String validateUsername(String rawUsername) {
  if (_controlCharsRegex.hasMatch(rawUsername)) {
    throw const ModelValidationException(
      'username',
      'SSH username must not contain control characters.',
    );
  }
  final trimmed = rawUsername.trim();
  if (trimmed.isEmpty || trimmed.length > 64) {
    throw const ModelValidationException(
      'username',
      'SSH username must be between 1 and 64 characters.',
    );
  }
  if (_whitespaceOrControlRegex.hasMatch(trimmed)) {
    throw const ModelValidationException(
      'username',
      'SSH username must not contain whitespace or control characters.',
    );
  }
  return trimmed;
}

String? validateSessionName(String? rawSessionName) {
  if (rawSessionName == null || rawSessionName.isEmpty) {
    return null;
  }
  if (rawSessionName == '.' ||
      rawSessionName == '..' ||
      !_sessionNameRegex.hasMatch(rawSessionName) ||
      !_sessionNameRequiredCharRegex.hasMatch(rawSessionName)) {
    throw const ModelValidationException(
      'sessionName',
      'Session name must match ^[A-Za-z0-9._-]{1,64}\$, not be . or .., and contain at least one [A-Za-z0-9_-].',
    );
  }
  return rawSessionName;
}

String? validateCustomSocketPath(String? rawPath) {
  if (rawPath == null || rawPath.isEmpty) {
    return null;
  }
  if (!(rawPath.startsWith('/') || rawPath.startsWith('~/'))) {
    throw const ModelValidationException(
      'customSocketPath',
      'Custom socket path must start with / or ~/.',
    );
  }
  if (rawPath.contains('\r') ||
      rawPath.contains('\n') ||
      rawPath.contains('\x00')) {
    throw const ModelValidationException(
      'customSocketPath',
      'Custom socket path must not contain CR, LF, or NUL bytes.',
    );
  }
  return rawPath;
}

String validateFingerprintSha256(String rawFingerprint) {
  if (!_sha256FingerprintRegex.hasMatch(rawFingerprint)) {
    throw const ModelValidationException(
      'fingerprintSha256',
      'Fingerprint must be canonical OpenSSH SHA256:<base64> (32-byte digest, no padding).',
    );
  }
  final payload = rawFingerprint.substring('SHA256:'.length);
  try {
    final decoded = base64.decode('$payload=');
    if (decoded.length != 32 ||
        base64.encode(decoded).replaceAll('=', '') != payload) {
      throw const FormatException('Non-canonical SHA-256 base64 digest.');
    }
  } on FormatException {
    throw const ModelValidationException(
      'fingerprintSha256',
      'Fingerprint must be canonical OpenSSH SHA256:<base64> (32-byte digest, no padding).',
    );
  }
  return rawFingerprint;
}

/// Converts [dt] to UTC and enforces 4-digit ISO-8601 UTC year (`0..9999`).
DateTime validateUtcTimestamp(DateTime dt, {required String field}) {
  final utc = dt.toUtc();
  if (utc.year < 0 || utc.year > 9999) {
    throw ModelValidationException(
      field,
      'UTC year out of 4-digit ISO-8601 range (${utc.year}).',
    );
  }
  return utc;
}

/// Parses an ISO-8601 timestamp requiring an explicit UTC/offset zone and
/// rejecting invalid rolled-over calendar dates (e.g. `2026-02-30`).
DateTime parseStrictIso8601Utc(String raw, {required String field}) {
  final match = _iso8601WithZoneRegex.firstMatch(raw);
  if (match == null) {
    throw ModelValidationException(
      field,
      'Expected ISO-8601 timestamp with explicit timezone offset or Z.',
    );
  }
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final hour = int.parse(match.group(4)!);
  final minute = int.parse(match.group(5)!);
  final second = int.parse(match.group(6)!);
  final offHourStr = match.group(8);
  final offMinStr = match.group(9);
  if (offHourStr != null && offMinStr != null) {
    final offHour = int.parse(offHourStr);
    final offMin = int.parse(offMinStr);
    if (offHour > 23 || offMin > 59) {
      throw ModelValidationException(field, 'Invalid UTC offset in "$raw".');
    }
  }

  final calendarCheck = DateTime.utc(year, month, day, hour, minute, second);
  if (calendarCheck.year != year ||
      calendarCheck.month != month ||
      calendarCheck.day != day ||
      calendarCheck.hour != hour ||
      calendarCheck.minute != minute ||
      calendarCheck.second != second) {
    throw ModelValidationException(
      field,
      'Invalid calendar date or time in "$raw".',
    );
  }
  return validateUtcTimestamp(
    DateTime.parse(raw.replaceFirst('t', 'T')),
    field: field,
  );
}
