/// Connection lifecycle enums and TOFU mismatch state models.
library;

/// SSH authentication mode supported by a [MachineProfile].
///
/// V1 supports [tailscaleSsh] exclusively while persisting `"tailscaleSsh"`
/// for forward compatibility with future auth modes.
enum AuthMode {
  tailscaleSsh('tailscaleSsh');

  const AuthMode(this.wireValue);

  final String wireValue;

  static AuthMode fromJson(String value) {
    for (final mode in AuthMode.values) {
      if (mode.wireValue == value) return mode;
    }
    throw FormatException('Unsupported AuthMode: "$value".');
  }
}

/// User/system intent for a machine connection, kept separate from
/// [ConnectionPhase] so lifecycle suspend/resume honors user cancellations.
enum ConnectionIntent {
  auto,
  manualActive,
  userDisconnected,
}

/// Transport connection state machine phase for a machine.
enum ConnectionPhase {
  disconnected,
  connecting,
  awaitingHostKey,
  awaitingAuthCheck,
  connected,
  reconnecting,
  error,
}

/// Sub-stage reported while [ConnectionPhase] is connecting or verifying auth.
enum ConnectionSubStage {
  sshHandshake,
  protocolPing,
  eventSubscription,
}

/// Details retained on `error(hostKeyMismatch)` so the UI can reopen
/// `TOFU-MISMATCH` without triggering a new SSH handshake.
final class HostKeyMismatchDetails {
  const HostKeyMismatchDetails({
    required this.keyType,
    required this.fingerprintSha256,
    required this.expectedPinVersion,
    this.hostPortKey,
    this.previousKeyType,
    this.previousFingerprintSha256,
    this.previousTrustedAt,
  });

  final String keyType;
  final String fingerprintSha256;
  final int expectedPinVersion;
  final String? hostPortKey;
  final String? previousKeyType;
  final String? previousFingerprintSha256;
  final DateTime? previousTrustedAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HostKeyMismatchDetails &&
          runtimeType == other.runtimeType &&
          keyType == other.keyType &&
          fingerprintSha256 == other.fingerprintSha256 &&
          expectedPinVersion == other.expectedPinVersion &&
          hostPortKey == other.hostPortKey &&
          previousKeyType == other.previousKeyType &&
          previousFingerprintSha256 == other.previousFingerprintSha256 &&
          previousTrustedAt == other.previousTrustedAt;

  @override
  int get hashCode => Object.hash(
    keyType,
    fingerprintSha256,
    expectedPinVersion,
    hostPortKey,
    previousKeyType,
    previousFingerprintSha256,
    previousTrustedAt,
  );
}
