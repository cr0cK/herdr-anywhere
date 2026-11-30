/// Error types for Herdr Protocol 22 RPC and SSH transport layers.
library;

/// Error returned by the Herdr server inside an `#/schemas/error_response` frame.
///
/// Represents a confirmed server rejection, so `isOutcomeUnknown` is always
/// `false`.
final class HerdrRpcError implements Exception {
  const HerdrRpcError({required this.code, required this.message});

  /// Parses an error body map matching `#/schemas/error_response/$defs/ErrorBody`.
  factory HerdrRpcError.fromJson(Map<String, dynamic> json) {
    final code = json['code'];
    final message = json['message'];
    if (code is! String || message is! String) {
      throw const FormatException(
        'Invalid HerdrRpcError body: expected string code and message.',
      );
    }
    return HerdrRpcError(code: code, message: message);
  }

  final String code;
  final String message;

  Map<String, dynamic> toJson() => {'code': code, 'message': message};

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HerdrRpcError &&
          runtimeType == other.runtimeType &&
          code == other.code &&
          message == other.message;

  @override
  int get hashCode => Object.hash(code, message);

  @override
  String toString() => 'HerdrRpcError($code: $message)';
}

/// Classification of transport, framing, handshake, and host-key errors.
enum HerdrTransportErrorKind {
  /// `SendRpc` or channel operation attempted while `phase != connected`.
  notConnected,

  /// Request or handshake timed out.
  timeout,

  /// Transport disconnected or suspended while request was in flight.
  disconnectedInFlight,

  /// Channel closed before a complete response frame was received.
  unexpectedEof,

  /// Outbound NDJSON request line exceeded the 1 MiB UTF-8 byte limit.
  requestTooLarge,

  /// Inbound NDJSON line exceeded the 16 MiB byte limit.
  frameTooLarge,

  /// Inbound JSON or protocol frame violated the Protocol 22 schema.
  invalidFrame,

  /// Handshake `pong` reported a protocol version other than 22.
  protocolMismatch,

  /// Server rejected `events.subscribe` with an `error_response`.
  subscriptionRejected,

  /// Attempted to exceed the maximum of 2 concurrent pane subscription streams.
  maxStreamsExceeded,

  /// Remote host key differed from the pinned TOFU host key.
  hostKeyMismatch,

  /// User cancelled or rejected an untrusted host key prompt.
  hostKeyRejected,

  /// `known_hosts` storage is corrupt (fail-closed).
  knownHostStoreCorrupt,

  /// Secure storage is temporarily unavailable or locked (fail-closed).
  storageUnavailable,

  /// The user cancelled an SSH password or key passphrase prompt.
  credentialCancelled,

  /// The referenced SSH key is missing or quarantined.
  missingKey,

  /// The SSH private key could not be decrypted.
  keyDecryptFailed,

  /// SSH key or password storage failed closed.
  credentialStoreCorrupt,

  /// Tailscale SSH RFC 4252 `"none"` auth failed or check URL origin was invalid.
  authDenied,

  /// Tailscale SSH check mode exceeded its 5-minute approval window.
  authCheckExpired,

  /// Remote `herdr.sock` Unix socket was not found.
  socketNotFound,

  /// Remote `herdr.sock` denied permission.
  permissionDenied,

  /// No remote stdio-to-Unix-socket bridge tool (`python3`, `socat`, `nc -U`) found.
  noBridgeTool,

  /// Bridge failed to connect to `herdr.sock` (`HERDR_BRIDGE_ERROR:CONNECT_FAILED`).
  connectFailed,

  /// Machine profile configuration or subscription parameters are invalid.
  invalidConfig,

  /// TCP/DNS network error.
  networkError,

  /// Lower-level SSH session or keepalive failure.
  sshError,
}

/// Typed transport-level failure surfaced to callers and diagnostics.
final class HerdrTransportError implements Exception {
  const HerdrTransportError({
    required this.kind,
    required this.message,
    required this.isRetryable,
    this.isOutcomeUnknown = false,
    this.diagnostics,
  });

  final HerdrTransportErrorKind kind;
  final String message;
  final bool isRetryable;

  /// True when a mutating RPC had already acquired an execution slot and
  /// dispatched before timing out or losing the connection.
  final bool isOutcomeUnknown;

  /// Optional sanitized diagnostic details (never containing auth tokens).
  final String? diagnostics;

  bool get isFatal => !isRetryable;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HerdrTransportError &&
          runtimeType == other.runtimeType &&
          kind == other.kind &&
          message == other.message &&
          isRetryable == other.isRetryable &&
          isOutcomeUnknown == other.isOutcomeUnknown &&
          diagnostics == other.diagnostics;

  @override
  int get hashCode =>
      Object.hash(kind, message, isRetryable, isOutcomeUnknown, diagnostics);

  @override
  String toString() =>
      'HerdrTransportError(kind: ${kind.name}, retryable: $isRetryable, '
      'outcomeUnknown: $isOutcomeUnknown, message: $message)';
}

/// Non-retryable parse error raised when a `session.snapshot` payload violates
/// the Protocol 22 schema inside `TransportIsolate`.
final class SessionSnapshotParseError implements Exception {
  const SessionSnapshotParseError(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionSnapshotParseError &&
          runtimeType == other.runtimeType &&
          message == other.message;

  @override
  int get hashCode => message.hashCode;

  @override
  String toString() => 'SessionSnapshotParseError: $message';
}

/// Non-retryable parse error raised when a `pane.read` payload violates the
/// Protocol 22 schema inside `TransportIsolate` (`NAV.md` §2.1, §4.4).
final class PreviewParseError implements Exception {
  const PreviewParseError(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PreviewParseError &&
          runtimeType == other.runtimeType &&
          message == other.message;

  @override
  int get hashCode => message.hashCode;

  @override
  String toString() => 'PreviewParseError: $message';
}

/// Error raised when `session.snapshot` + `CompleteSessionSync` overflows the
/// bounded 256-event sync ring buffer across all retry attempts.
final class SessionSyncOverflowError implements Exception {
  const SessionSyncOverflowError([
    this.message = 'Session sync event buffer overflowed across max retries.',
  ]);

  final String message;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionSyncOverflowError &&
          runtimeType == other.runtimeType &&
          message == other.message;

  @override
  int get hashCode => message.hashCode;

  @override
  String toString() => 'SessionSyncOverflowError: $message';
}
