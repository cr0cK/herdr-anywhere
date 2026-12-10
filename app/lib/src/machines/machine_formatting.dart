/// Formatting and diagnostic hint helpers for the Machine Management UI.
library;

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

/// Formats [host] for `user@host:port` display, bracketing bare IPv6 literals.
String formatHostForDisplay(String host) {
  final trimmed = host.trim();
  if (trimmed.contains(':') &&
      !(trimmed.startsWith('[') && trimmed.endsWith(']'))) {
    return '[$trimmed]';
  }
  return trimmed;
}

/// Formats `username@host:port` for cards, forms, and diagnostics.
String formatMachineTarget(MachineProfile machine) {
  return '${machine.username}@${formatMachineEndpoint(machine)}';
}

String formatMachineEndpoint(MachineProfile machine) =>
    '${formatHostForDisplay(machine.host)}:${machine.port}';

String formatMachineAuthMode(AuthMode mode, {String? keyName}) =>
    switch (mode) {
      AuthMode.tailscaleSsh => 'Tailscale SSH',
      AuthMode.password => 'Password',
      AuthMode.privateKey =>
        keyName == null ? 'Public Key' : 'Public Key ($keyName)',
    };

int? interactiveSecurityHandshakeId(MachineTransportState state) =>
    switch (state.phase) {
      ConnectionPhase.awaitingHostKey => state.hostKeyChallenge?.handshakeId,
      ConnectionPhase.awaitingAuthCheck => state.authCheck?.handshakeId,
      ConnectionPhase.awaitingCredential =>
        state.credentialChallenge?.handshakeId,
      _ => null,
    };

bool needsStoredPassphraseBypass(MachineTransportState state) =>
    state.phase == ConnectionPhase.error &&
    state.error?.kind == HerdrTransportErrorKind.keyDecryptFailed &&
    state.keyDecryptIsWrongStoredPassphrase;

/// Formats a UTC [DateTime] as `YYYY-MM-DD`.
String formatUtcDate(DateTime dateTime) {
  final utc = dateTime.toUtc();
  final y = utc.year.toString().padLeft(4, '0');
  final m = utc.month.toString().padLeft(2, '0');
  final d = utc.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// Formats [ServerCapabilities] flags for the Diagnostics view.
String formatServerCapabilities(ServerCapabilities? capabilities) {
  if (capabilities == null) return 'none';
  final flags = <String>[
    if (capabilities.liveHandoff) 'live_handoff',
    if (capabilities.detachedServerDaemon) 'detached_server_daemon',
    if (capabilities.surfaceInterest) 'surface_interest',
    if (capabilities.healthCheck) 'health_check',
    if (capabilities.endpointProtocolGeneration != null)
      'endpoint_protocol_generation=${capabilities.endpointProtocolGeneration}',
  ];
  return flags.isEmpty ? 'none' : flags.join(', ');
}

/// Resolves the status pill tone and label for [state].
({HerdrTone tone, String label}) statusPillForState(
  MachineTransportState state,
) {
  return switch (state.phase) {
    ConnectionPhase.connected => (tone: HerdrTone.ok, label: 'Connected'),
    ConnectionPhase.connecting => (tone: HerdrTone.warn, label: 'Connecting'),
    ConnectionPhase.reconnecting => (
      tone: HerdrTone.warn,
      label: state.attempt > 0
          ? 'Reconnecting (#${state.attempt})'
          : 'Reconnecting',
    ),
    ConnectionPhase.awaitingHostKey ||
    ConnectionPhase.awaitingCredential ||
    ConnectionPhase.awaitingAuthCheck => (
      tone: HerdrTone.warn,
      label: 'Action Required',
    ),
    ConnectionPhase.disconnected => (
      tone: HerdrTone.neutral,
      label: 'Disconnected',
    ),
    ConnectionPhase.error => (tone: HerdrTone.danger, label: 'Error'),
  };
}

/// Formats a short human-readable sub-stage label while connecting/verifying.
String formatSubStage(ConnectionSubStage? subStage) {
  return switch (subStage) {
    ConnectionSubStage.sshHandshake => 'SSH handshake…',
    ConnectionSubStage.protocolPing => 'Protocol 22 ping…',
    ConnectionSubStage.eventSubscription => 'Subscribing to global events…',
    null => 'Connecting…',
  };
}

/// Formats a retry countdown string relative to [now] if [nextRetryAt] is set.
String formatRetryCountdown(DateTime? nextRetryAt, DateTime now) {
  if (nextRetryAt == null) return '';
  final diff = nextRetryAt.toUtc().difference(now.toUtc());
  final seconds = diff.inSeconds;
  if (seconds <= 0) return ' • retrying now';
  return ' • retrying in $seconds s (max 30 s)';
}

/// Formats a concise error banner title for [error].
String formatTransportErrorTitle(
  HerdrTransportError? error, {
  AuthMode authMode = AuthMode.tailscaleSsh,
}) {
  if (error == null) return 'Connection failed';
  return switch (error.kind) {
    HerdrTransportErrorKind.hostKeyMismatch =>
      'Fatal: Host key mismatch (hostKeyMismatch)',
    HerdrTransportErrorKind.hostKeyRejected =>
      'Host key verification rejected (hostKeyRejected)',
    HerdrTransportErrorKind.credentialCancelled => 'Credential entry cancelled',
    HerdrTransportErrorKind.missingKey => 'SSH key unavailable',
    HerdrTransportErrorKind.keyDecryptFailed => 'SSH key decryption failed',
    HerdrTransportErrorKind.credentialStoreCorrupt =>
      'SSH credential storage error',
    HerdrTransportErrorKind.authDenied =>
      authMode == AuthMode.tailscaleSsh
          ? 'Tailscale SSH authentication denied (authDenied)'
          : 'SSH authentication denied (authDenied)',
    HerdrTransportErrorKind.authCheckExpired =>
      'Tailscale SSH check expired (authCheckExpired)',
    HerdrTransportErrorKind.protocolMismatch =>
      'Unsupported Herdr protocol version (protocolMismatch)',
    HerdrTransportErrorKind.subscriptionRejected =>
      'Event subscription rejected (subscriptionRejected)',
    HerdrTransportErrorKind.socketNotFound =>
      'Socket not found on remote host (socketNotFound)',
    HerdrTransportErrorKind.permissionDenied =>
      'Permission denied on herdr.sock (permissionDenied)',
    HerdrTransportErrorKind.noBridgeTool =>
      'No remote socket bridge tool found (noBridgeTool)',
    HerdrTransportErrorKind.connectFailed =>
      'Herdr socket connection refused (connectFailed)',
    HerdrTransportErrorKind.knownHostStoreCorrupt =>
      'Known hosts store error (knownHostStoreCorrupt)',
    HerdrTransportErrorKind.storageUnavailable =>
      'Secure storage temporarily unavailable (storageUnavailable)',
    HerdrTransportErrorKind.requestTooLarge =>
      'Request exceeded 1 MiB limit (requestTooLarge)',
    HerdrTransportErrorKind.frameTooLarge =>
      'Response exceeded 16 MiB limit (frameTooLarge)',
    HerdrTransportErrorKind.invalidFrame =>
      'Malformed Protocol 22 frame (invalidFrame)',
    HerdrTransportErrorKind.timeout => 'Connection timed out (timeout)',
    HerdrTransportErrorKind.networkError =>
      'Network unreachable or DNS failed (networkError)',
    HerdrTransportErrorKind.sshError => 'SSH transport error (sshError)',
    HerdrTransportErrorKind.notConnected => 'Not connected (notConnected)',
    HerdrTransportErrorKind.disconnectedInFlight =>
      'Disconnected in flight (disconnectedInFlight)',
    HerdrTransportErrorKind.unexpectedEof => 'Unexpected EOF (unexpectedEof)',
    HerdrTransportErrorKind.maxStreamsExceeded =>
      'Max pane streams exceeded (maxStreamsExceeded)',
    HerdrTransportErrorKind.invalidConfig =>
      'Invalid configuration (invalidConfig)',
  };
}

/// Returns actionable troubleshooting hints tailored to [error].
List<String> troubleshootingHintsForError(
  HerdrTransportError? error, {
  AuthMode authMode = AuthMode.tailscaleSsh,
}) {
  if (authMode != AuthMode.tailscaleSsh) {
    final classicHints = switch (error?.kind) {
      HerdrTransportErrorKind.authDenied => [
        'Verify the SSH username and ${authMode == AuthMode.password ? 'password' : 'authorized public key'} on the host.',
        'Check that the SSH server allows this authentication method.',
      ],
      HerdrTransportErrorKind.hostKeyMismatch => const [
        'Verify the presented SSH host key fingerprint with the server administrator.',
        'Only replace the pinned key if you trust the change.',
      ],
      HerdrTransportErrorKind.missingKey => const [
        'Open Key Vault and check that the configured SSH key is available.',
        'Select an available key in Edit Profile if the original key was removed.',
      ],
      HerdrTransportErrorKind.keyDecryptFailed => const [
        'Unlock with the correct passphrase or check the key in Key Vault.',
      ],
      HerdrTransportErrorKind.credentialStoreCorrupt => const [
        'Check the secure storage recovery options on the Hosts screen or in Key Vault.',
      ],
      null ||
      HerdrTransportErrorKind.authCheckExpired ||
      HerdrTransportErrorKind.networkError ||
      HerdrTransportErrorKind.timeout ||
      HerdrTransportErrorKind.sshError ||
      HerdrTransportErrorKind.unexpectedEof ||
      HerdrTransportErrorKind.disconnectedInFlight => const [
        'Verify that the SSH server is online and reachable at the configured host and port.',
      ],
      _ => null,
    };
    if (classicHints != null) return classicHints;
  }
  if (error == null) {
    return const <String>[
      'Verify Tailscale is connected on this device and retry.',
    ];
  }
  return switch (error.kind) {
    HerdrTransportErrorKind.hostKeyMismatch => const <String>[
      'Confirm whether the host was reprovisioned or Tailscale node state was reset.',
      'Verify the Tailscale SSH host key fingerprint on the host (tailscale status / Tailscale admin console — Tailscale SSH manages its own key separately from /etc/ssh).',
      'Only replace the pinned key if you trust the change.',
    ],
    HerdrTransportErrorKind.hostKeyRejected => const <String>[
      'You cancelled host key verification before trusting the server.',
      'Verify the host key fingerprint out-of-band, then tap Retry Connection.',
    ],
    HerdrTransportErrorKind.credentialCancelled => const <String>[
      'Retry the connection when you are ready to enter credentials.',
    ],
    HerdrTransportErrorKind.missingKey => const <String>[
      'Check that the configured SSH key is available.',
    ],
    HerdrTransportErrorKind.keyDecryptFailed => const <String>[
      'Verify the SSH key and its passphrase.',
    ],
    HerdrTransportErrorKind.credentialStoreCorrupt => const <String>[
      'Check the SSH credential storage status.',
    ],
    HerdrTransportErrorKind.authDenied => const <String>[
      'Run `tailscale up --ssh` on the target machine.',
      'Confirm your tailnet ACLs permit SSH access for this user and host.',
    ],
    HerdrTransportErrorKind.authCheckExpired => const <String>[
      'The 5-minute Tailscale SSH browser approval window elapsed.',
      'Tap Retry Connection to start a fresh Tailscale SSH check challenge.',
    ],
    HerdrTransportErrorKind.socketNotFound => const <String>[
      'Ensure Herdr is running on the host (`herdr status server`).',
      'If using a named session, verify Herdr Session Name or Advanced Custom Socket Path.',
    ],
    HerdrTransportErrorKind.connectFailed => const <String>[
      'Herdr appears stopped or restarting on the remote socket.',
      'Run `herdr status server` on the host and verify the socket is listening.',
    ],
    HerdrTransportErrorKind.permissionDenied => const <String>[
      'Check Unix file permissions on `herdr.sock` for the configured SSH username.',
    ],
    HerdrTransportErrorKind.noBridgeTool => const <String>[
      'Install `python3` (recommended), `socat`, or OpenBSD `nc -U` on the remote host.',
    ],
    HerdrTransportErrorKind.protocolMismatch => const <String>[
      'Upgrade Herdr on the remote host to a Protocol 22 compatible release (herdr 0.9.0+).',
    ],
    HerdrTransportErrorKind.subscriptionRejected => const <String>[
      'Ensure the remote Herdr server supports Protocol 22 `events.subscribe` selectors.',
    ],
    HerdrTransportErrorKind.knownHostStoreCorrupt => const <String>[
      'Resolve the corrupt known-host pin banner on the Hosts screen or use Forget Host Key below.',
    ],
    HerdrTransportErrorKind.storageUnavailable => const <String>[
      'Unlock your device Keychain / Keystore and tap Retry Read on the Hosts screen.',
    ],
    HerdrTransportErrorKind.networkError ||
    HerdrTransportErrorKind.timeout ||
    HerdrTransportErrorKind.sshError ||
    HerdrTransportErrorKind.unexpectedEof ||
    HerdrTransportErrorKind.disconnectedInFlight => const <String>[
      'Ensure Tailscale VPN is active on your mobile device.',
      'Verify the target host is online in `tailscale status` and reachable on port 22.',
    ],
    HerdrTransportErrorKind.invalidFrame ||
    HerdrTransportErrorKind.frameTooLarge ||
    HerdrTransportErrorKind.requestTooLarge => const <String>[
      'Verify the remote socket points to a Protocol 22 Herdr server.',
    ],
    HerdrTransportErrorKind.invalidConfig => const <String>[
      'Check the machine hostname, username, session name, and custom socket path in Edit Profile.',
    ],
    HerdrTransportErrorKind.notConnected ||
    HerdrTransportErrorKind.maxStreamsExceeded => const <String>[
      'Tap Retry Connection to re-establish the SSH session.',
    ],
  };
}

/// `SHA256:8nK4pL…mQ9x`: the form's key select keeps one line (`AUT-FORM-KEY`).
String shortFingerprint(String fingerprint) {
  const head = 13; // `SHA256:` + 6
  if (fingerprint.length <= head + 4 + 1) return fingerprint;
  return '${fingerprint.substring(0, head)}…'
      '${fingerprint.substring(fingerprint.length - 4)}';
}

/// `2026-11-30 14:05 UTC`: the key detail's `Created` row (`NAV.html`
/// `AUT-KEY-DETAIL`).
String formatKeyCreated(DateTime createdAt) {
  final u = createdAt.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)} '
      '${two(u.hour)}:${two(u.minute)} UTC';
}
