/// `SendPort`-compatible immutable commands, events, and state snapshots
/// exchanged between `TransportPoolController` (UI Isolate) and
/// `TransportIsolate` (background I/O Isolate).
library;

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';

import 'socket_bridge.dart';

/// App lifecycle states observed by the transport layer (§3.2, §3.4).
enum TransportAppLifecycle { resumed, paused, detached }

/// Resolution action returned by the UI Isolate for [HostKeyPresented].
enum VerifyHostKeyAction {
  allow,
  challengeFirstUse,
  challengeMismatch,
  rejectError,
}

/// Pin disposition reported by a [TestConnectionResult].
enum TestConnectionPinStatus { matched, stagedFirstUse, stagedReplacement }

/// Active Tailscale SSH check challenge metadata held by [MachineTransportState].
final class AuthCheckState {
  const AuthCheckState({
    required this.handshakeId,
    required this.authUrl,
    required this.startedAt,
    this.stillPendingHint = false,
  });

  final int handshakeId;
  final String authUrl;
  final DateTime startedAt;
  final bool stillPendingHint;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AuthCheckState &&
          runtimeType == other.runtimeType &&
          handshakeId == other.handshakeId &&
          authUrl == other.authUrl &&
          startedAt == other.startedAt &&
          stillPendingHint == other.stillPendingHint;

  @override
  int get hashCode =>
      Object.hash(handshakeId, authUrl, startedAt, stillPendingHint);
}

/// Immutable transport snapshot for one configured machine.
final class MachineTransportState {
  const MachineTransportState({
    required this.machineId,
    this.connectionGeneration = 0,
    this.phase = ConnectionPhase.disconnected,
    this.intent = ConnectionIntent.userDisconnected,
    this.subStage,
    this.error,
    this.mismatchDetails,
    this.hostKeyChallenge,
    this.authCheck,
    this.credentialChallenge,
    this.keyDecryptIsWrongStoredPassphrase = false,
    this.attempt = 0,
    this.nextRetryAt,
    this.lastPingRtt,
    this.serverVersion,
    this.capabilities,
    this.bridgeTool,
    this.resolvedSocketPath,
    this.activeRpcCount = 0,
    this.queuedRpcCount = 0,
    this.lastConnectedAt,
    this.diagnosticsNote,
  });

  final String machineId;
  final int connectionGeneration;
  final ConnectionPhase phase;
  final ConnectionIntent intent;
  final ConnectionSubStage? subStage;
  final HerdrTransportError? error;
  final HostKeyMismatchDetails? mismatchDetails;
  final HostKeyChallenge? hostKeyChallenge;
  final AuthCheckState? authCheck;
  final CredentialChallenge? credentialChallenge;
  final bool keyDecryptIsWrongStoredPassphrase;
  final int attempt;
  final DateTime? nextRetryAt;
  final Duration? lastPingRtt;
  final String? serverVersion;
  final ServerCapabilities? capabilities;
  final BridgeTool? bridgeTool;
  final String? resolvedSocketPath;
  final int activeRpcCount;
  final int queuedRpcCount;
  final DateTime? lastConnectedAt;
  final String? diagnosticsNote;

  MachineTransportState copyWith({
    int? connectionGeneration,
    ConnectionPhase? phase,
    ConnectionIntent? intent,
    ConnectionSubStage? Function()? subStage,
    HerdrTransportError? Function()? error,
    HostKeyMismatchDetails? Function()? mismatchDetails,
    HostKeyChallenge? Function()? hostKeyChallenge,
    AuthCheckState? Function()? authCheck,
    CredentialChallenge? Function()? credentialChallenge,
    bool? keyDecryptIsWrongStoredPassphrase,
    int? attempt,
    DateTime? Function()? nextRetryAt,
    Duration? Function()? lastPingRtt,
    String? Function()? serverVersion,
    ServerCapabilities? Function()? capabilities,
    BridgeTool? Function()? bridgeTool,
    String? Function()? resolvedSocketPath,
    int? activeRpcCount,
    int? queuedRpcCount,
    DateTime? Function()? lastConnectedAt,
    String? Function()? diagnosticsNote,
  }) {
    return MachineTransportState(
      machineId: machineId,
      connectionGeneration: connectionGeneration ?? this.connectionGeneration,
      phase: phase ?? this.phase,
      intent: intent ?? this.intent,
      subStage: subStage != null ? subStage() : this.subStage,
      error: error != null ? error() : this.error,
      mismatchDetails: mismatchDetails != null
          ? mismatchDetails()
          : this.mismatchDetails,
      hostKeyChallenge: hostKeyChallenge != null
          ? hostKeyChallenge()
          : this.hostKeyChallenge,
      authCheck: authCheck != null ? authCheck() : this.authCheck,
      credentialChallenge: credentialChallenge != null
          ? credentialChallenge()
          : this.credentialChallenge,
      keyDecryptIsWrongStoredPassphrase:
          keyDecryptIsWrongStoredPassphrase ??
          this.keyDecryptIsWrongStoredPassphrase,
      attempt: attempt ?? this.attempt,
      nextRetryAt: nextRetryAt != null ? nextRetryAt() : this.nextRetryAt,
      lastPingRtt: lastPingRtt != null ? lastPingRtt() : this.lastPingRtt,
      serverVersion: serverVersion != null
          ? serverVersion()
          : this.serverVersion,
      capabilities: capabilities != null ? capabilities() : this.capabilities,
      bridgeTool: bridgeTool != null ? bridgeTool() : this.bridgeTool,
      resolvedSocketPath: resolvedSocketPath != null
          ? resolvedSocketPath()
          : this.resolvedSocketPath,
      activeRpcCount: activeRpcCount ?? this.activeRpcCount,
      queuedRpcCount: queuedRpcCount ?? this.queuedRpcCount,
      lastConnectedAt: lastConnectedAt != null
          ? lastConnectedAt()
          : this.lastConnectedAt,
      diagnosticsNote: diagnosticsNote != null
          ? diagnosticsNote()
          : this.diagnosticsNote,
    );
  }
}

/// Sealed union emitted by targeted pane subscription streams (§3.3).
sealed class PaneSubscriptionEvent {
  const PaneSubscriptionEvent();

  String get machineId;
  int get connectionGeneration;
  int get streamGeneration;
}

final class PaneSubscriptionStarted extends PaneSubscriptionEvent {
  const PaneSubscriptionStarted({
    required this.machineId,
    required this.connectionGeneration,
    required this.streamGeneration,
  });

  @override
  final String machineId;

  @override
  final int connectionGeneration;

  @override
  final int streamGeneration;
}

final class PaneSubscriptionData extends PaneSubscriptionEvent {
  const PaneSubscriptionData({
    required this.machineId,
    required this.connectionGeneration,
    required this.streamGeneration,
    required this.envelope,
  });

  @override
  final String machineId;

  @override
  final int connectionGeneration;

  @override
  final int streamGeneration;

  final SubscriptionEventEnvelope envelope;
}

final class PaneSubscriptionError extends PaneSubscriptionEvent {
  const PaneSubscriptionError({
    required this.machineId,
    required this.connectionGeneration,
    required this.streamGeneration,
    required this.error,
  });

  @override
  final String machineId;

  @override
  final int connectionGeneration;

  @override
  final int streamGeneration;

  /// Either [HerdrRpcError] or [HerdrTransportError].
  final Object error;
}

final class PaneSubscriptionClosed extends PaneSubscriptionEvent {
  const PaneSubscriptionClosed({
    required this.machineId,
    required this.connectionGeneration,
    required this.streamGeneration,
  });

  @override
  final String machineId;

  @override
  final int connectionGeneration;

  @override
  final int streamGeneration;
}

/// Outcome of calling `CompleteSessionSync` (§3.3).
final class CompleteSessionSyncResult {
  const CompleteSessionSyncResult({
    required this.machineId,
    required this.connectionGeneration,
    required this.overflow,
    required this.flushedCount,
  });

  final String machineId;
  final int connectionGeneration;
  final bool overflow;
  final int flushedCount;
}

/// Draft endpoint and explicit credentials for a read-only connection probe.
final class TestConnectionRequest {
  const TestConnectionRequest(
    this.profile, {
    required this.isEditing,
    this.suppressStoredAndCachedPassword = false,
    this.overridePassword,
    this.overrideKeyPassphrase,
  });

  final MachineProfile profile;
  final bool isEditing;
  final bool suppressStoredAndCachedPassword;
  final String? overridePassword;
  final String? overrideKeyPassphrase;

  bool suppressesPasswordFrom(MachineProfile? saved) =>
      suppressStoredAndCachedPassword ||
      (isEditing &&
          (!profile.rememberPassword ||
              (saved != null &&
                  (profile.hostPortKey != saved.hostPortKey ||
                      profile.username != saved.username ||
                      profile.authMode != saved.authMode))));
}

/// Output of an isolated `TestConnection` probe (§3.1, §7.2).
final class TestConnectionResult {
  const TestConnectionResult({
    required this.probeId,
    required this.handshakeId,
    required this.serverVersion,
    required this.protocolVersion,
    required this.capabilities,
    required this.pingRtt,
    required this.bridgeTool,
    required this.resolvedSocketPath,
    required this.hostPortKey,
    required this.keyType,
    required this.fingerprintSha256,
    required this.pinStatus,
    this.stagedExpectedPinVersion,
    this.stagedExpectedFingerprintSha256,
    this.stagedPassword,
    this.stagedRememberPassword,
    this.stagedKeyPassphrase,
    this.stagedRememberKeyPassphrase,
  });

  final String probeId;
  final int handshakeId;
  final String serverVersion;
  final int protocolVersion;
  final ServerCapabilities? capabilities;
  final Duration pingRtt;
  final BridgeTool bridgeTool;
  final String resolvedSocketPath;
  final String hostPortKey;
  final String keyType;
  final String fingerprintSha256;
  final TestConnectionPinStatus pinStatus;
  final int? stagedExpectedPinVersion;
  final String? stagedExpectedFingerprintSha256;
  final String? stagedPassword;
  final bool? stagedRememberPassword;
  final String? stagedKeyPassphrase;
  final bool? stagedRememberKeyPassphrase;
}

/// Commands sent from `TransportPoolController` to `TransportIsolate`.
sealed class TransportCommand {
  const TransportCommand();
}

final class ConnectMachine extends TransportCommand {
  const ConnectMachine({
    required this.profile,
    this.bufferUntilSyncComplete = true,
    this.isAutoConnect = false,
  });

  final MachineProfile profile;
  final bool bufferUntilSyncComplete;
  final bool isAutoConnect;
}

final class DisconnectMachine extends TransportCommand {
  const DisconnectMachine({required this.machineId});

  final String machineId;
}

final class RetryMachine extends TransportCommand {
  const RetryMachine({
    required this.machineId,
    this.profile,
    this.bufferUntilSyncComplete,
    this.expectedHandshakeId,
    this.bypassStoredPassphrase = false,
  });

  final String machineId;
  final MachineProfile? profile;
  final bool? bufferUntilSyncComplete;
  final int? expectedHandshakeId;
  final bool bypassStoredPassphrase;
}

final class CredentialReply extends TransportCommand {
  const CredentialReply({
    required this.correlationId,
    required this.handshakeId,
    required this.lookupSeq,
    this.requestId,
    this.needsPrompt = false,
    this.machineCredentialRevision = 0,
    this.keyCredentialRevision,
    this.password,
    this.privateKeyPem,
    this.isEncrypted = false,
    this.keyName,
    this.keyFingerprint,
    this.storedPassphrase,
    this.isStoredSecret = false,
    this.allowRemember = false,
    this.retryErrorMessage,
    this.storeError,
  });

  final String correlationId;
  final int handshakeId;
  final int lookupSeq;
  final int? requestId;
  final bool needsPrompt;
  final int machineCredentialRevision;
  final int? keyCredentialRevision;
  final String? password;
  final String? privateKeyPem;
  final bool isEncrypted;
  final String? keyName;
  final String? keyFingerprint;
  final String? storedPassphrase;
  final bool isStoredSecret;
  final bool allowRemember;
  final String? retryErrorMessage;
  final HerdrTransportError? storeError;
}

sealed class CredentialDecision extends TransportCommand {
  const CredentialDecision({
    required this.correlationId,
    required this.handshakeId,
    required this.requestId,
  });

  final String correlationId;
  final int handshakeId;
  final int requestId;
}

final class RespondCredential extends CredentialDecision {
  const RespondCredential({
    required super.correlationId,
    required super.handshakeId,
    required super.requestId,
    required this.secret,
    this.remember = false,
  });

  final String secret;
  final bool remember;
}

final class CancelCredential extends CredentialDecision {
  const CancelCredential({
    required super.correlationId,
    required super.handshakeId,
    required super.requestId,
  });
}

final class VerifyHostKeyReply extends TransportCommand {
  const VerifyHostKeyReply({
    required this.correlationId,
    required this.handshakeId,
    required this.action,
    this.existingPin,
    this.rejectionError,
  });

  final String correlationId;
  final int handshakeId;
  final VerifyHostKeyAction action;
  final KnownHostPin? existingPin;
  final HerdrTransportError? rejectionError;
}

final class RespondHostKey extends TransportCommand {
  const RespondHostKey({
    required this.correlationId,
    required this.handshakeId,
    required this.trust,
    this.verifiedPin,
    this.rejectionError,
  });

  final String correlationId;
  final int handshakeId;
  final bool trust;
  final KnownHostPin? verifiedPin;
  final HerdrTransportError? rejectionError;
}

final class InvalidateHostKey extends TransportCommand {
  const InvalidateHostKey({required this.hostPortKey, this.replacementPin});

  final String hostPortKey;
  final KnownHostPin? replacementPin;
}

final class CancelAuthCheck extends TransportCommand {
  const CancelAuthCheck({
    required this.correlationId,
    required this.handshakeId,
  });

  final String correlationId;
  final int handshakeId;
}

final class ResumeAuthCheck extends TransportCommand {
  const ResumeAuthCheck({
    required this.correlationId,
    required this.handshakeId,
  });

  final String correlationId;
  final int handshakeId;
}

final class SendRpc extends TransportCommand {
  const SendRpc({
    required this.callId,
    required this.machineId,
    required this.request,
    this.timeout = const Duration(seconds: 10),
    this.suppressCoupledRecoveryOnStalledOpen = false,
    this.isPassiveNav = false,
    this.expectedGeneration,
    this.tryDispatch = false,
  });

  final String callId;
  final String machineId;
  final HerdrRequest request;
  final Duration timeout;
  final bool suppressCoupledRecoveryOnStalledOpen;
  final bool isPassiveNav;
  final int? expectedGeneration;
  final bool tryDispatch;
}

final class FetchSessionSnapshot extends TransportCommand {
  const FetchSessionSnapshot({
    required this.callId,
    required this.machineId,
    this.timeout = const Duration(seconds: 10),
  });

  final String callId;
  final String machineId;
  final Duration timeout;
}

final class ReadPaneOutput extends TransportCommand {
  const ReadPaneOutput({
    required this.callId,
    required this.machineId,
    required this.paneId,
    this.source = ReadSource.recentUnwrapped,
    this.format = ReadFormat.text,
    this.lines,
    this.stripAnsi = true,
    this.timeout = const Duration(seconds: 10),
  });

  final String callId;
  final String machineId;
  final String paneId;
  final ReadSource source;
  final ReadFormat format;
  final int? lines;
  final bool stripAnsi;
  final Duration timeout;
}

final class CompleteSessionSync extends TransportCommand {
  const CompleteSessionSync({
    required this.callId,
    required this.machineId,
    required this.connectionGeneration,
  });

  final String callId;
  final String machineId;
  final int connectionGeneration;
}

final class ResetSessionSyncBuffer extends TransportCommand {
  const ResetSessionSyncBuffer({
    required this.machineId,
    required this.connectionGeneration,
  });

  final String machineId;
  final int connectionGeneration;
}

final class OpenPaneSubscription extends TransportCommand {
  const OpenPaneSubscription({
    required this.callId,
    required this.machineId,
    required this.streamGeneration,
    required this.subscriptions,
    this.replacesGeneration,
    this.expectedConnectionGeneration,
  });

  final String callId;
  final String machineId;
  final int streamGeneration;
  final List<HerdrSubscription> subscriptions;
  final int? replacesGeneration;
  final int? expectedConnectionGeneration;
}

final class ClosePaneSubscription extends TransportCommand {
  const ClosePaneSubscription({
    required this.machineId,
    required this.streamGeneration,
  });

  final String machineId;
  final int streamGeneration;
}

final class TestConnection extends TransportCommand {
  const TestConnection({
    required this.probeId,
    required this.handshakeId,
    required this.request,
  });

  final String probeId;
  final int handshakeId;
  final TestConnectionRequest request;
  MachineProfile get profile => request.profile;
}

final class CancelTestConnection extends TransportCommand {
  const CancelTestConnection({
    required this.probeId,
    required this.handshakeId,
  });

  final String probeId;
  final int handshakeId;
}

final class SetAppLifecycle extends TransportCommand {
  const SetAppLifecycle(this.lifecycle);

  final TransportAppLifecycle lifecycle;
}

final class UpdateMachineProfile extends TransportCommand {
  const UpdateMachineProfile({
    required this.profile,
    this.reconnectIfActive = false,
    this.teardownActiveWithoutReconnect = false,
  });

  final MachineProfile profile;
  final bool reconnectIfActive;
  final bool teardownActiveWithoutReconnect;
}

final class RemoveMachine extends TransportCommand {
  const RemoveMachine({required this.machineId});

  final String machineId;
}

final class ShutdownIsolate extends TransportCommand {
  const ShutdownIsolate();
}

/// Events sent from `TransportIsolate` to `TransportPoolController`.
sealed class TransportEvent {
  const TransportEvent();
}

final class ConnectionStateChanged extends TransportEvent {
  const ConnectionStateChanged(this.state);

  final MachineTransportState state;
}

enum CredentialKind { password, keyPassphrase }

final class CredentialRequested extends TransportEvent {
  const CredentialRequested({
    required this.correlationId,
    required this.handshakeId,
    required this.lookupSeq,
    required this.profile,
    this.retryErrorMessage,
    this.bypassStoredPassphrase = false,
  });

  final String correlationId;
  final int handshakeId;
  final int lookupSeq;
  final MachineProfile profile;
  final String? retryErrorMessage;
  final bool bypassStoredPassphrase;

  AuthMode get authMode => profile.authMode;
  String? get keyId => profile.keyId;
}

final class CredentialChallenge extends TransportEvent {
  const CredentialChallenge({
    required this.correlationId,
    required this.handshakeId,
    required this.requestId,
    required this.kind,
    required this.allowRemember,
    this.keyId,
    this.keyName,
    this.keyFingerprint,
    this.errorMessage,
  });

  final String correlationId;
  final int handshakeId;
  final int requestId;
  final CredentialKind kind;
  final bool allowRemember;
  final String? keyId;
  final String? keyName;
  final String? keyFingerprint;
  final String? errorMessage;

  bool matches(CredentialDecision decision) =>
      correlationId == decision.correlationId &&
      handshakeId == decision.handshakeId &&
      requestId == decision.requestId;
}

final class CredentialsAuthenticated extends TransportEvent {
  const CredentialsAuthenticated({
    required this.correlationId,
    required this.handshakeId,
    required this.connectionGeneration,
    required this.expectedHostPortKey,
    required this.expectedUsername,
    required this.expectedAuthMode,
    required this.expectedKeyId,
    required this.expectedMachineCredentialRevision,
    required this.expectedKeyCredentialRevision,
    required this.secret,
    required this.rememberRequested,
  });

  final String correlationId;
  final int handshakeId;
  final int connectionGeneration;
  final String expectedHostPortKey;
  final String expectedUsername;
  final AuthMode expectedAuthMode;
  final String? expectedKeyId;
  final int expectedMachineCredentialRevision;
  final int? expectedKeyCredentialRevision;
  final String secret;
  final bool rememberRequested;

  AuthMode get authMode => expectedAuthMode;
  String get machineId => correlationId;
  String? get keyId => expectedKeyId;
  bool get isPassphrase => authMode == AuthMode.privateKey;
}

/// Requests revision-guarded eviction of a rejected session secret.
final class CredentialRejected extends TransportEvent {
  const CredentialRejected({
    required this.profile,
    required this.machineCredentialRevision,
    required this.keyCredentialRevision,
  });

  final MachineProfile profile;
  final int machineCredentialRevision;
  final int? keyCredentialRevision;
}

final class HostKeyPresented extends TransportEvent {
  const HostKeyPresented({
    required this.correlationId,
    required this.handshakeId,
    required this.hostPortKey,
    required this.keyType,
    required this.fingerprintSha256,
  });

  final String correlationId;
  final int handshakeId;
  final String hostPortKey;
  final String keyType;
  final String fingerprintSha256;
}

final class HostKeyChallenge extends TransportEvent {
  const HostKeyChallenge({
    required this.correlationId,
    required this.handshakeId,
    required this.hostPortKey,
    required this.keyType,
    required this.fingerprintSha256,
    required this.isMismatch,
    this.previousPin,
    this.isProbe = false,
  });

  final String correlationId;
  final int handshakeId;
  final String hostPortKey;
  final String keyType;
  final String fingerprintSha256;
  final bool isMismatch;
  final KnownHostPin? previousPin;
  final bool isProbe;
}

final class AuthCheckRequired extends TransportEvent {
  const AuthCheckRequired({
    required this.correlationId,
    required this.handshakeId,
    required this.authUrl,
    required this.startedAt,
    this.stillPendingHint = false,
  });

  final String correlationId;
  final int handshakeId;
  final String authUrl;
  final DateTime startedAt;
  final bool stillPendingHint;
}

final class EventReceived extends TransportEvent {
  const EventReceived({
    required this.machineId,
    required this.connectionGeneration,
    required this.envelope,
  });

  final String machineId;
  final int connectionGeneration;
  final EventEnvelope envelope;
}

final class PaneSubscriptionEventNotification extends TransportEvent {
  const PaneSubscriptionEventNotification(this.event);

  final PaneSubscriptionEvent event;
}

/// A try-dispatch acquired an RPC slot. Its result arrives separately.
final class RpcDispatched extends TransportEvent {
  const RpcDispatched({required this.callId});

  final String callId;
}

final class RpcResponse extends TransportEvent {
  const RpcResponse({
    required this.callId,
    required this.machineId,
    this.success,
    this.rpcError,
    this.transportError,
    this.capacityRefused = false,
  });

  final String callId;
  final String machineId;
  final HerdrSuccessResponse? success;
  final HerdrRpcError? rpcError;
  final HerdrTransportError? transportError;
  final bool capacityRefused;
}

final class SessionSnapshotResponse extends TransportEvent {
  const SessionSnapshotResponse({
    required this.callId,
    required this.machineId,
    this.snapshot,
    this.rpcError,
    this.transportError,
    this.parseError,
  });

  final String callId;
  final String machineId;
  final SessionSnapshot? snapshot;
  final HerdrRpcError? rpcError;
  final HerdrTransportError? transportError;
  final SessionSnapshotParseError? parseError;
}

final class PaneReadResponse extends TransportEvent {
  const PaneReadResponse({
    required this.callId,
    required this.machineId,
    this.result,
    this.rpcError,
    this.transportError,
    this.parseError,
  });

  final String callId;
  final String machineId;
  final PaneReadResult? result;
  final HerdrRpcError? rpcError;
  final HerdrTransportError? transportError;
  final PreviewParseError? parseError;
}

final class SessionSyncBoundary extends TransportEvent {
  const SessionSyncBoundary({
    required this.machineId,
    required this.connectionGeneration,
    required this.readyForSnapshot,
    required this.overflow,
  });

  final String machineId;
  final int connectionGeneration;
  final bool readyForSnapshot;
  final bool overflow;
}

final class SessionSyncCompleted extends TransportEvent {
  const SessionSyncCompleted({required this.callId, required this.result});

  final String callId;
  final CompleteSessionSyncResult result;
}

final class PaneSubscriptionOpenResult extends TransportEvent {
  const PaneSubscriptionOpenResult({
    required this.callId,
    required this.machineId,
    required this.connectionGeneration,
    required this.streamGeneration,
    this.error,
  });

  final String callId;
  final String machineId;
  final int connectionGeneration;
  final int streamGeneration;
  final HerdrTransportError? error;
}

final class TestConnectionSubStageChanged extends TransportEvent {
  const TestConnectionSubStageChanged({
    required this.probeId,
    required this.handshakeId,
    required this.subStage,
  });

  final String probeId;
  final int handshakeId;
  final ConnectionSubStage subStage;
}

final class TestConnectionCompleted extends TransportEvent {
  const TestConnectionCompleted({
    required this.probeId,
    required this.handshakeId,
    this.result,
    this.error,
  });

  final String probeId;
  final int handshakeId;
  final TestConnectionResult? result;
  final HerdrTransportError? error;
}
