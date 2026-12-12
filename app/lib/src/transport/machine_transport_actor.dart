/// Per-machine SSH transport actor and isolated `TestConnection` probe actor.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart' show SSHKeyPair;
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';

import 'socket_bridge.dart';
import 'ssh_session_client.dart';
import 'tailscale_auth.dart';
import 'transport_messages.dart';

part 'credential_handshake.dart';

/// Timing, pool, and backoff configuration for [MachineTransportActor].
final class TransportConfig {
  const TransportConfig({
    this.connectTimeout = const Duration(seconds: 15),
    this.keepaliveInterval = const Duration(seconds: 15),
    this.keepaliveProbeTimeout = const Duration(seconds: 10),
    this.maxMissedKeepalives = 3,
    this.authCheckMaxAge = const Duration(minutes: 5),
    this.authCheckVerifyTimeout = const Duration(seconds: 2),
    this.defaultRpcTimeout = const Duration(seconds: 10),
    this.subscriptionPreAckTimeout = const Duration(seconds: 10),
    this.maxConcurrentRpcs = 6,
    this.maxPassiveRpcs = 5,
    this.maxPaneStreams = 2,
    this.sessionSyncBufferCapacity = 256,
    this.maxBackoff = const Duration(seconds: 30),
    this.backoffJitterFraction = 0.20,
  });

  final Duration connectTimeout;
  final Duration keepaliveInterval;
  final Duration keepaliveProbeTimeout;
  final int maxMissedKeepalives;
  final Duration authCheckMaxAge;
  final Duration authCheckVerifyTimeout;
  final Duration defaultRpcTimeout;
  final Duration subscriptionPreAckTimeout;
  final int maxConcurrentRpcs;
  final int maxPassiveRpcs;
  final int maxPaneStreams;
  final int sessionSyncBufferCapacity;
  final Duration maxBackoff;
  final double backoffJitterFraction;
}

typedef TransportClock = DateTime Function();
typedef TransportEmitEvent = void Function(TransportEvent event);

/// Computes bounded exponential backoff delay (`1s, 2s, 4s, 8s, 16s, 30s...`)
/// with `±20%` jitter, clamped so the final delay never exceeds `maxBackoff`
/// (`30s` by default) per `SSH.md` §3.4.
Duration computeBoundedBackoffDelay({
  required int attempt,
  Duration maxBackoff = const Duration(seconds: 30),
  double jitterFraction = 0.20,
  double? randomUnit,
}) {
  final clampedShift = attempt < 0 ? 0 : (attempt > 10 ? 10 : attempt);
  final baseSeconds = 1 << clampedShift;
  final maxMs = maxBackoff.inMilliseconds;
  final baseMs = math.min(baseSeconds * 1000, maxMs);
  final unit = randomUnit ?? math.Random().nextDouble();
  final jitterScale = 1.0 + ((unit * 2.0) - 1.0) * jitterFraction;
  final jitteredMs = (baseMs * jitterScale).round().clamp(1, maxMs);
  return Duration(milliseconds: jitteredMs);
}

/// Executes a single-machine connection lifecycle inside `TransportIsolate`.
final class MachineTransportActor {
  MachineTransportActor({
    required MachineProfile profile,
    required this.clientFactory,
    required this.emit,
    this.config = const TransportConfig(),
    TransportClock? now,
    double Function()? jitterRandom,
    this._onUnknownEvent,
  }) : _profile = profile,
       _now = now ?? (() => DateTime.now().toUtc()),
       _jitterRandom = jitterRandom ?? (() => math.Random().nextDouble()),
       _state = MachineTransportState(machineId: profile.id);

  final HerdrSshClientFactory clientFactory;
  final TransportEmitEvent emit;
  final TransportConfig config;
  final TransportClock _now;
  final double Function() _jitterRandom;
  final void Function(String eventName)? _onUnknownEvent;

  MachineProfile _profile;
  MachineTransportState _state;
  bool _bufferUntilSyncComplete = true;
  bool _appPaused = false;
  bool _disposed = false;

  int _connectionGeneration = 0;
  int _handshakeId = 0;

  HerdrSshClient? _sshClient;
  HerdrSshExecChannel? _channel2;
  StreamSubscription<EventStreamFrame>? _channel2Sub;
  Timer? _channel2PreAckTimer;
  HerdrRequestIdGenerator _reqIds = HerdrRequestIdGenerator();

  // Connect timeout budget excludes time spent waiting for user decisions.
  Timer? _connectTimer;
  Duration _remainingConnectBudget = Duration.zero;
  DateTime? _connectTimerStartedAt;

  // Keepalive state.
  Timer? _keepaliveTimer;
  int _missedKeepalives = 0;
  bool _keepaliveInFlight = false;

  // Reconnect backoff timer.
  Timer? _backoffTimer;

  // Handshake / host key / auth check state.
  Completer<VerifyHostKeyReply>? _pendingVerifyReply;
  Completer<RespondHostKey>? _pendingHostKeyDecision;
  bool _latchedHostKeySocketClosed = false;
  String? _verifiedKeyType;
  String? _verifiedFingerprintSha256;

  late final _credentials = _CredentialExchange(emit);
  Completer<String?>? _activePasswordPromptCompleter;
  CredentialReply? _latchedPasswordReply;
  _SubmittedCredential? _deferredCredential;
  bool _latchedCredentialSocketClosed = false;
  bool _bypassStoredPassphrase = false;
  Completer<void>? _pendingUnlockResume;

  DateTime? _authCheckStartedAt;
  bool _authCheckCompletedInBackground = false;
  bool _authCheckSocketDropped = false;
  int? _supersededAuthCheckHandshakeId;
  bool _reconnectDeferredUntilRecovery = false;
  final Set<_PendingRpcCall> _stalledOpenCalls = <_PendingRpcCall>{};
  Timer? _authCheckVerifyTimer;
  HerdrTransportError? _pendingRejectedBannerError;

  // Bounded 6-slot RPC pool (with maxPassiveRpcs = 5 passive NAV cap).
  final Queue<_PendingRpcCall> _rpcQueue = Queue<_PendingRpcCall>();
  final Set<_PendingRpcCall> _inFlightRpcs = <_PendingRpcCall>{};
  int _reservedRpcSlots = 0;
  int _reservedPassiveRpcSlots = 0;

  // Targeted pane streams (max 2).
  final Map<int, _PaneStreamEntry> _paneStreams = <int, _PaneStreamEntry>{};

  // Session sync 256-event ring buffer.
  bool _syncBuffering = false;
  bool _syncOverflow = false;
  final List<EventEnvelope> _syncBuffer = <EventEnvelope>[];

  MachineProfile get profile => _profile;
  MachineTransportState get state => _state;
  int get activeHandshakeId => _handshakeId;

  void _setState(MachineTransportState next) {
    _state = next;
    if (next.phase == ConnectionPhase.connected ||
        next.phase == ConnectionPhase.disconnected ||
        next.phase == ConnectionPhase.error) {
      _supersededAuthCheckHandshakeId = null;
    }
    if (!_disposed) {
      emit(ConnectionStateChanged(next));
    }
  }

  /// Starts connecting with either `auto` or `manualActive` intent.
  void connect({
    MachineProfile? profile,
    bool? bufferUntilSyncComplete,
    bool isAutoConnect = false,
  }) {
    if (_disposed) return;
    final desiredProfile = profile ?? _profile;
    final nextIntent = isAutoConnect
        ? ConnectionIntent.auto
        : (desiredProfile.autoConnect
              ? ConnectionIntent.auto
              : ConnectionIntent.manualActive);

    if (_state.phase == ConnectionPhase.connected ||
        _state.phase == ConnectionPhase.connecting ||
        _state.phase == ConnectionPhase.awaitingHostKey ||
        _state.phase == ConnectionPhase.awaitingCredential ||
        _state.phase == ConnectionPhase.awaitingAuthCheck) {
      if (_state.intent != nextIntent) {
        _setState(_state.copyWith(intent: nextIntent));
      }
      return;
    }

    if (profile != null) {
      _profile = profile;
    }
    if (bufferUntilSyncComplete != null) {
      _bufferUntilSyncComplete = bufferUntilSyncComplete;
    }

    _backoffTimer?.cancel();
    _backoffTimer = null;
    _supersededAuthCheckHandshakeId = null;
    _reconnectDeferredUntilRecovery = false;
    final nextState = _state.copyWith(
      intent: nextIntent,
      attempt: 0,
      nextRetryAt: () => null,
      error: () => null,
      diagnosticsNote: () => null,
    );
    if (_appPaused) {
      _setState(nextState);
    } else {
      _state = nextState;
    }
    _startConnectionAttempt();
  }

  /// Retries immediately, resetting `attempt = 0`.
  void retry({
    MachineProfile? profile,
    bool? bufferUntilSyncComplete,
    bool bypassStoredPassphrase = false,
  }) {
    if (_disposed) return;
    _bypassStoredPassphrase = bypassStoredPassphrase;
    if (profile != null) {
      _profile = profile;
    }
    if (bufferUntilSyncComplete != null) {
      _bufferUntilSyncComplete = bufferUntilSyncComplete;
    }
    _backoffTimer?.cancel();
    _backoffTimer = null;
    _supersededAuthCheckHandshakeId = null;
    _reconnectDeferredUntilRecovery = false;
    final nextIntent = _profile.autoConnect
        ? ConnectionIntent.auto
        : ConnectionIntent.manualActive;
    if (_appPaused) {
      _teardownSession(
        nextPhase: ConnectionPhase.disconnected,
        nextIntent: nextIntent,
        subStage: null,
        attempt: 0,
        clearMismatchDetails: true,
        clearError: true,
      );
      return;
    }
    _teardownSession(
      nextPhase: ConnectionPhase.connecting,
      nextIntent: nextIntent,
      subStage: ConnectionSubStage.sshHandshake,
      attempt: 0,
      clearMismatchDetails: true,
      clearError: true,
    );
    _startConnectionAttempt();
  }

  /// Explicit user disconnect (`intent = userDisconnected`, no auto-reconnect).
  void disconnect({String? diagnosticsNote}) {
    if (_disposed) return;
    _backoffTimer?.cancel();
    _backoffTimer = null;
    _supersededAuthCheckHandshakeId = null;
    _reconnectDeferredUntilRecovery = false;
    _teardownSession(
      nextPhase: ConnectionPhase.disconnected,
      nextIntent: ConnectionIntent.userDisconnected,
      subStage: null,
      attempt: 0,
      clearMismatchDetails: true,
      clearError: true,
      diagnosticsNote: diagnosticsNote,
    );
  }

  /// Handles `UpdateMachineProfile` after an edit in `FORM-EDIT`.
  void updateProfile(
    MachineProfile updated, {
    required bool reconnectIfActive,
    bool teardownActiveWithoutReconnect = false,
  }) {
    if (_disposed) return;
    _supersededAuthCheckHandshakeId = null;
    if (!reconnectIfActive && !teardownActiveWithoutReconnect) {
      _profile = updated;
      return;
    }

    final wasUserDisconnected =
        _state.phase == ConnectionPhase.disconnected &&
        _state.intent == ConnectionIntent.userDisconnected;
    if (!reconnectIfActive && teardownActiveWithoutReconnect) {
      final preservedIntent = wasUserDisconnected
          ? ConnectionIntent.userDisconnected
          : (updated.autoConnect
                ? ConnectionIntent.auto
                : ConnectionIntent.manualActive);
      _reconnectDeferredUntilRecovery = !wasUserDisconnected;
      if (_state.phase != ConnectionPhase.disconnected ||
          _state.intent != preservedIntent) {
        _teardownSession(
          nextPhase: ConnectionPhase.disconnected,
          nextIntent: preservedIntent,
          subStage: null,
          attempt: 0,
          clearMismatchDetails: true,
          clearError: true,
        );
      }
      _profile = updated;
      return;
    }

    _reconnectDeferredUntilRecovery = false;
    _profile = updated;
    if (wasUserDisconnected) return;

    _backoffTimer?.cancel();
    _backoffTimer = null;
    final nextIntent = _profile.autoConnect
        ? ConnectionIntent.auto
        : ConnectionIntent.manualActive;
    if (_appPaused) {
      _teardownSession(
        nextPhase: ConnectionPhase.disconnected,
        nextIntent: nextIntent,
        subStage: null,
        attempt: 0,
        clearMismatchDetails: true,
        clearError: true,
      );
      return;
    }
    _teardownSession(
      nextPhase: ConnectionPhase.connecting,
      nextIntent: nextIntent,
      subStage: ConnectionSubStage.sshHandshake,
      attempt: 0,
      clearMismatchDetails: true,
      clearError: true,
    );
    _startConnectionAttempt();
  }

  void handleCredentialReply(CredentialReply reply) =>
      _credentials.acceptReply(reply);

  void handleCredentialDecision(CredentialDecision decision) {
    if (!_credentials.matches(decision)) return;
    if (decision is CancelCredential) {
      disconnect(diagnosticsNote: 'credentialCancelled');
      return;
    }

    final response = decision as RespondCredential;
    if (_latchedPasswordReply != null && _sshClient?.isClosed == true) {
      _latchCredentialSocketClosed();
    }
    _credentials.respond(response);
    if (!_latchedCredentialSocketClosed) return;

    final reply = _latchedPasswordReply;
    if (reply == null) return;
    final submitted = (reply: reply, decision: response);
    if (_appPaused) {
      _deferredCredential = submitted;
      return;
    }
    _restartWithCredential(submitted);
  }

  void _restartWithCredential(_SubmittedCredential submitted) {
    _teardownSession(
      nextPhase: ConnectionPhase.connecting,
      nextIntent: _state.intent,
      subStage: ConnectionSubStage.sshHandshake,
      attempt: _state.attempt,
      clearMismatchDetails: true,
      clearError: true,
    );
    _startConnectionAttempt(submittedPassword: submitted);
  }

  void _retirePasswordPrompt() {
    final prompt = _activePasswordPromptCompleter;
    _activePasswordPromptCompleter = null;
    if (prompt != null && !prompt.isCompleted) prompt.complete(null);
  }

  void _latchCredentialSocketClosed() {
    if (_latchedCredentialSocketClosed) return;
    _latchedCredentialSocketClosed = true;
    _retirePasswordPrompt();
    _credentials.retire(keepChallenge: true);
    unawaited(_sshClient?.close());
  }

  void _showCredentialChallenge(CredentialChallenge challenge) {
    _pauseConnectTimer();
    _stopKeepalive();
    _setState(
      _state.copyWith(
        phase: ConnectionPhase.awaitingCredential,
        subStage: () => null,
        credentialChallenge: () => challenge,
      ),
    );
  }

  void _resumeAfterCredential(int gen, int hsId) {
    if (_state.phase == ConnectionPhase.awaitingCredential) {
      _setState(
        _state.copyWith(
          phase: ConnectionPhase.connecting,
          subStage: () => ConnectionSubStage.sshHandshake,
          credentialChallenge: () => null,
        ),
      );
      _resumeConnectTimer(gen, hsId);
    }
  }

  void handleVerifyHostKeyReply(VerifyHostKeyReply reply) {
    if (reply.handshakeId != _handshakeId) return;
    final completer = _pendingVerifyReply;
    if (completer != null && !completer.isCompleted) {
      completer.complete(reply);
    }
  }

  void handleRespondHostKey(RespondHostKey command) {
    if (command.handshakeId != _handshakeId) return;
    final completer = _pendingHostKeyDecision;
    if (completer != null && !completer.isCompleted) {
      completer.complete(command);
      return;
    }

    // For mismatch (or reopened retained error(hostKeyMismatch)), the
    // handshake already aborted on the socket and cleared
    // `_pendingHostKeyDecision`; handle the user's decision directly here.
    final isMismatchAwait =
        _state.phase == ConnectionPhase.awaitingHostKey &&
        _state.hostKeyChallenge?.isMismatch == true;
    final isRetainedMismatchError =
        _state.phase == ConnectionPhase.error &&
        _state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch;
    if (isMismatchAwait || isRetainedMismatchError) {
      if (command.rejectionError != null) {
        _failConnection(_connectionGeneration, command.rejectionError!);
        return;
      }
      if (!isMismatchAwait) return;
      if (command.trust) {
        _backoffTimer?.cancel();
        _backoffTimer = null;
        final nextIntent = _profile.autoConnect
            ? ConnectionIntent.auto
            : ConnectionIntent.manualActive;
        _teardownSession(
          nextPhase: ConnectionPhase.connecting,
          nextIntent: nextIntent,
          subStage: ConnectionSubStage.sshHandshake,
          attempt: 0,
          clearMismatchDetails: true,
          clearError: true,
        );
        _startConnectionAttempt();
      } else {
        final mismatch = _state.mismatchDetails;
        final error = HerdrTransportError(
          kind: HerdrTransportErrorKind.hostKeyMismatch,
          message:
              'SSH host key for ${_profile.hostPortKey} did not match the trusted pin.',
          isRetryable: false,
          diagnostics: mismatch == null
              ? null
              : 'Expected ${mismatch.previousFingerprintSha256}, presented ${mismatch.fingerprintSha256}.',
        );
        _setState(
          _state.copyWith(
            phase: ConnectionPhase.error,
            subStage: () => null,
            error: () => error,
            hostKeyChallenge: () => null,
            nextRetryAt: () => null,
          ),
        );
      }
    }
  }

  /// Handles `InvalidateHostKey` when a pin for [hostPortKey] was replaced or
  /// forgotten (§5).
  void handleInvalidateHostKey({
    required String hostPortKey,
    KnownHostPin? replacementPin,
  }) {
    if (_disposed) return;
    if (_profile.hostPortKey != hostPortKey) return;

    if (replacementPin == null) {
      // Pin forgotten: disconnect all sessions sharing host:port with userDisconnected.
      disconnect();
      return;
    }

    // Pin replaced: if currently connected/connecting/awaitingAuthCheck with a
    // different verified key, disconnect and auto-reconnect preserving intent.
    if (_state.phase == ConnectionPhase.connected ||
        _state.phase == ConnectionPhase.connecting ||
        _state.phase == ConnectionPhase.awaitingAuthCheck ||
        _state.phase == ConnectionPhase.awaitingCredential ||
        _state.phase == ConnectionPhase.reconnecting) {
      final matchesReplacement =
          _verifiedKeyType == replacementPin.keyType &&
          _verifiedFingerprintSha256 == replacementPin.fingerprintSha256;
      if (!matchesReplacement) {
        if (_state.intent == ConnectionIntent.userDisconnected) {
          disconnect();
        } else {
          final preservedIntent = _state.intent;
          _teardownSession(
            nextPhase: _appPaused
                ? ConnectionPhase.disconnected
                : ConnectionPhase.connecting,
            nextIntent: preservedIntent,
            subStage: _appPaused ? null : ConnectionSubStage.sshHandshake,
            attempt: 0,
            clearMismatchDetails: true,
            clearError: true,
          );
          if (!_appPaused) {
            _startConnectionAttempt();
          }
        }
      }
    } else if (_state.phase == ConnectionPhase.awaitingHostKey ||
        (_state.phase == ConnectionPhase.error &&
            _state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch)) {
      if (_state.intent != ConnectionIntent.userDisconnected) {
        final preservedIntent = _state.intent;
        _teardownSession(
          nextPhase: _appPaused
              ? ConnectionPhase.disconnected
              : ConnectionPhase.connecting,
          nextIntent: preservedIntent,
          subStage: _appPaused ? null : ConnectionSubStage.sshHandshake,
          attempt: 0,
          clearMismatchDetails: true,
          clearError: true,
        );
        if (!_appPaused) {
          _startConnectionAttempt();
        }
      }
    }
  }

  /// Cancels an active `AUTH-CHECK` or `AUTH-CHECK-VERIFYING` handshake,
  /// including any in-flight `ping` or Channel 2 `events.subscribe` for
  /// [handshakeId] (§3.2).
  void handleCancelAuthCheck(int handshakeId) {
    if (_disposed) return;
    if (handshakeId == _handshakeId ||
        handshakeId == _supersededAuthCheckHandshakeId) {
      _supersededAuthCheckHandshakeId = null;
      disconnect();
    }
  }

  /// Handles user tapping **I've Authenticated** (`ResumeAuthCheck`) (§3.2).
  void handleResumeAuthCheck(int handshakeId) {
    if (_disposed || handshakeId != _handshakeId) return;
    if (_state.phase != ConnectionPhase.awaitingAuthCheck) return;

    final startedAt = _authCheckStartedAt;
    if (startedAt != null &&
        _now().toUtc().difference(startedAt) > config.authCheckMaxAge) {
      _failAuthCheckExpired(_connectionGeneration);
      return;
    }

    if (_authCheckCompletedInBackground) {
      _authCheckCompletedInBackground = false;
      final gen = _connectionGeneration;
      final client = _sshClient;
      if (client != null && !client.isClosed) {
        unawaited(_continuePostAuth(gen, handshakeId, client));
      } else {
        _startConnectionAttempt();
        _supersededAuthCheckHandshakeId = handshakeId;
      }
      return;
    }

    if (_authCheckSocketDropped || _sshClient == null || _sshClient!.isClosed) {
      _teardownSession(
        nextPhase: ConnectionPhase.connecting,
        nextIntent: _state.intent,
        subStage: ConnectionSubStage.sshHandshake,
        attempt: 0,
        clearMismatchDetails: true,
        clearError: true,
      );
      _startConnectionAttempt();
      _supersededAuthCheckHandshakeId = handshakeId;
      return;
    }

    // Held socket is still open: show AUTH-CHECK-VERIFYING (`subStage: sshHandshake`)
    // for up to 2s waiting for USERAUTH_SUCCESS.
    _authCheckVerifyTimer?.cancel();
    _setState(
      _state.copyWith(
        subStage: () => ConnectionSubStage.sshHandshake,
        authCheck: () => AuthCheckState(
          handshakeId: handshakeId,
          authUrl: _state.authCheck?.authUrl ?? '',
          startedAt: startedAt ?? _now().toUtc(),
          stillPendingHint: false,
        ),
      ),
    );
    final gen = _connectionGeneration;
    _authCheckVerifyTimer = Timer(config.authCheckVerifyTimeout, () {
      if (_disposed ||
          gen != _connectionGeneration ||
          handshakeId != _handshakeId) {
        return;
      }
      if (_state.phase != ConnectionPhase.awaitingAuthCheck) return;
      final url = _state.authCheck?.authUrl ?? '';
      final started = _state.authCheck?.startedAt ?? _now().toUtc();
      _setState(
        _state.copyWith(
          subStage: () => null,
          authCheck: () => AuthCheckState(
            handshakeId: handshakeId,
            authUrl: url,
            startedAt: started,
            stillPendingHint: true,
          ),
        ),
      );
      emit(
        AuthCheckRequired(
          correlationId: _profile.id,
          handshakeId: handshakeId,
          authUrl: url,
          startedAt: started,
          stillPendingHint: true,
        ),
      );
    });
  }

  /// Handles app lifecycle pause/resume/detach per §3.2 and §3.4.
  void handleAppLifecycle(TransportAppLifecycle lifecycle) {
    if (_disposed) return;
    switch (lifecycle) {
      case TransportAppLifecycle.paused:
      case TransportAppLifecycle.detached:
        _appPaused = true;
        _backoffTimer?.cancel();
        _backoffTimer = null;

        if (_state.phase == ConnectionPhase.awaitingCredential &&
            _profile.authMode == AuthMode.password) {
          _latchCredentialSocketClosed();
          return;
        }

        // Per §3.2: do NOT proactively tear down a pending awaitingAuthCheck handshake.
        if (_state.phase == ConnectionPhase.awaitingAuthCheck) {
          return;
        }
        // Per §5: keep awaitingHostKey latched if paused during TOFU prompt.
        if (_state.phase == ConnectionPhase.awaitingHostKey) {
          return;
        }
        // Per §7.3: if paused while AUTH-CHECK-VERIFYING is still connecting,
        // keep verification state + Cancel active via reconnecting instead of dismissing.
        if (_supersededAuthCheckHandshakeId != null &&
            _state.phase == ConnectionPhase.connecting) {
          final preservedIntent = _state.intent;
          _teardownSession(
            nextPhase: ConnectionPhase.reconnecting,
            nextIntent: preservedIntent,
            subStage: ConnectionSubStage.sshHandshake,
            attempt: _state.attempt,
            clearMismatchDetails: false,
            clearError: true,
          );
          return;
        }
        if (_state.phase == ConnectionPhase.connected ||
            _state.phase == ConnectionPhase.connecting) {
          final preservedIntent = _state.intent;
          _teardownSession(
            nextPhase: ConnectionPhase.disconnected,
            nextIntent: preservedIntent,
            subStage: null,
            attempt: 0,
            clearMismatchDetails: false,
            clearError: true,
          );
        }
      case TransportAppLifecycle.resumed:
        _appPaused = false;
        _resumeLocalUnlock();
        if (_deferredCredential case final submitted?) {
          _restartWithCredential(submitted);
          return;
        }
        if (_state.phase == ConnectionPhase.awaitingAuthCheck) {
          final startedAt = _authCheckStartedAt;
          final expired =
              startedAt != null &&
              _now().toUtc().difference(startedAt) > config.authCheckMaxAge;
          if (expired) {
            // Rule #2: > 5 min -> discard buffered completion, fatal authCheckExpired.
            _failAuthCheckExpired(_connectionGeneration);
            return;
          }
          if (_authCheckCompletedInBackground) {
            // Rule #1: USERAUTH_SUCCESS already arrived <= 5 min -> advance immediately.
            _authCheckCompletedInBackground = false;
            final client = _sshClient;
            if (client != null && !client.isClosed) {
              unawaited(
                _continuePostAuth(_connectionGeneration, _handshakeId, client),
              );
              return;
            }
          }
          if (_authCheckSocketDropped ||
              _sshClient == null ||
              _sshClient!.isClosed) {
            // Rule #3: OS reclaimed/dropped socket before 5 min -> start fresh handshake.
            final retiredHandshakeId = _handshakeId;
            _teardownSession(
              nextPhase: ConnectionPhase.connecting,
              nextIntent: _state.intent,
              subStage: ConnectionSubStage.sshHandshake,
              attempt: 0,
              clearMismatchDetails: true,
              clearError: true,
            );
            _startConnectionAttempt();
            _supersededAuthCheckHandshakeId = retiredHandshakeId;
          }
          return;
        }

        // Per §3.4: reconnect active intents in disconnected or reconnecting immediately in parallel.
        if (!_reconnectDeferredUntilRecovery &&
            (_state.intent == ConnectionIntent.auto ||
                _state.intent == ConnectionIntent.manualActive) &&
            (_state.phase == ConnectionPhase.disconnected ||
                _state.phase == ConnectionPhase.reconnecting)) {
          _backoffTimer?.cancel();
          _backoffTimer = null;
          _state = _state.copyWith(attempt: 0, nextRetryAt: () => null);
          _startConnectionAttempt();
        }
    }
  }

  static const Set<String> _passiveNavMethods = <String>{
    'session.snapshot',
    'pane.read',
    'plugin.list',
  };

  /// Dispatches or queues an ordinary one-shot Protocol 22 RPC (§2.1).
  void sendRpc(SendRpc command) {
    final isPassive =
        command.isPassiveNav ||
        (command.suppressCoupledRecoveryOnStalledOpen &&
            _passiveNavMethods.contains(command.request.method));
    _enqueueRpc(
      callId: command.callId,
      request: command.request,
      timeout: command.timeout,
      suppressCoupledRecoveryOnStalledOpen:
          command.suppressCoupledRecoveryOnStalledOpen || isPassive,
      isPassiveNav: isPassive,
      kind: _RpcCallKind.raw,
      expectedGeneration: command.expectedGeneration,
      tryDispatch: command.tryDispatch,
    );
  }

  /// Dispatches or queues a typed `session.snapshot` RPC decoded inside
  /// `TransportIsolate` before crossing `SendPort` (`NAV.md` §2.1).
  void fetchSessionSnapshot(FetchSessionSnapshot command) {
    _enqueueRpc(
      callId: command.callId,
      request: HerdrRequest(id: command.callId, method: 'session.snapshot'),
      timeout: command.timeout,
      suppressCoupledRecoveryOnStalledOpen: true,
      isPassiveNav: true,
      kind: _RpcCallKind.sessionSnapshot,
    );
  }

  /// Dispatches or queues a typed `pane.read` RPC decoded inside
  /// `TransportIsolate` before crossing `SendPort` (`NAV.md` §2.1, §4.4).
  void readPaneOutput(ReadPaneOutput command) {
    _enqueueRpc(
      callId: command.callId,
      request: HerdrRequest(
        id: command.callId,
        method: 'pane.read',
        params: {
          'pane_id': command.paneId,
          'source': command.source.wireValue,
          'format': command.format.wireValue,
          'lines': ?command.lines,
          'strip_ansi': command.stripAnsi,
        },
      ),
      timeout: command.timeout,
      suppressCoupledRecoveryOnStalledOpen: true,
      isPassiveNav: true,
      kind: _RpcCallKind.paneRead,
    );
  }

  void _enqueueRpc({
    required String callId,
    required HerdrRequest request,
    required Duration timeout,
    required bool suppressCoupledRecoveryOnStalledOpen,
    required bool isPassiveNav,
    required _RpcCallKind kind,
    int? expectedGeneration,
    bool tryDispatch = false,
  }) {
    if (_disposed) return;
    if (_state.phase != ConnectionPhase.connected ||
        _sshClient == null ||
        _sshClient!.isClosed) {
      _emitCallTransportError(
        callId: callId,
        kind: kind,
        error: const HerdrTransportError(
          kind: HerdrTransportErrorKind.notConnected,
          message: 'Cannot send RPC while machine transport is not connected.',
          isRetryable: false,
          isOutcomeUnknown: false,
        ),
      );
      return;
    }

    if (expectedGeneration != null &&
        expectedGeneration != _connectionGeneration) {
      _emitCallTransportError(
        callId: callId,
        kind: kind,
        error: const HerdrTransportError(
          kind: HerdrTransportErrorKind.notConnected,
          message: 'Connection generation changed before RPC admission.',
          isRetryable: false,
        ),
      );
      return;
    }

    final wireRequest = HerdrRequest(
      id: _reqIds.next(),
      method: request.method,
      params: request.params,
    );
    final Uint8List payloadBytes;
    try {
      payloadBytes = HerdrProtocolCodec.encodeRequestBytes(wireRequest);
    } on HerdrTransportError catch (e) {
      _emitCallTransportError(callId: callId, kind: kind, error: e);
      return;
    }

    final gen = _connectionGeneration;
    final call = _PendingRpcCall(
      callId: callId,
      connectionGeneration: gen,
      request: wireRequest,
      payloadBytes: payloadBytes,
      isMutating: wireRequest.isMutating,
      suppressCoupledRecoveryOnStalledOpen:
          suppressCoupledRecoveryOnStalledOpen,
      isPassiveNav: isPassiveNav,
      kind: kind,
    );

    final canDispatch = _canDispatchRpc(call);
    if (tryDispatch && !canDispatch) {
      emit(
        RpcResponse(
          callId: callId,
          machineId: _profile.id,
          capacityRefused: true,
        ),
      );
      return;
    }

    call.timeoutTimer = Timer(timeout, () {
      _handleRpcTimeout(call);
    });

    if (canDispatch) {
      _dispatchRpc(call, acknowledgeDispatch: tryDispatch);
    } else {
      _rpcQueue.addLast(call);
      _publishRpcCounts();
    }
  }

  /// Flushes or resets the 256-event session sync ring buffer (§3.3).
  void completeSessionSync(CompleteSessionSync command) {
    if (_disposed) return;
    if (command.connectionGeneration != _connectionGeneration ||
        _state.phase != ConnectionPhase.connected) {
      emit(
        SessionSyncCompleted(
          callId: command.callId,
          result: CompleteSessionSyncResult(
            machineId: _profile.id,
            connectionGeneration: command.connectionGeneration,
            overflow: false,
            flushedCount: 0,
          ),
        ),
      );
      return;
    }

    if (_syncOverflow) {
      _syncBuffer.clear();
      _syncOverflow = false;
      _syncBuffering = true;
      emit(
        SessionSyncCompleted(
          callId: command.callId,
          result: CompleteSessionSyncResult(
            machineId: _profile.id,
            connectionGeneration: _connectionGeneration,
            overflow: true,
            flushedCount: 0,
          ),
        ),
      );
      return;
    }

    final buffered = List<EventEnvelope>.of(_syncBuffer);
    _syncBuffer.clear();
    _syncBuffering = false;
    for (final envelope in buffered) {
      emit(
        EventReceived(
          machineId: _profile.id,
          connectionGeneration: _connectionGeneration,
          envelope: envelope,
        ),
      );
    }
    emit(
      SessionSyncCompleted(
        callId: command.callId,
        result: CompleteSessionSyncResult(
          machineId: _profile.id,
          connectionGeneration: _connectionGeneration,
          overflow: false,
          flushedCount: buffered.length,
        ),
      ),
    );
  }

  void resetSessionSyncBuffer(ResetSessionSyncBuffer command) {
    if (_disposed || command.connectionGeneration != _connectionGeneration) {
      return;
    }
    _syncBuffer.clear();
    _syncOverflow = false;
    _syncBuffering = true;
  }

  /// Opens a targeted pane subscription stream (`max 2` concurrent) (§3.3).
  void openPaneSubscription(OpenPaneSubscription command) {
    if (_disposed) return;

    if (_state.phase != ConnectionPhase.connected ||
        _sshClient == null ||
        _sshClient!.isClosed) {
      emit(
        PaneSubscriptionOpenResult(
          callId: command.callId,
          machineId: _profile.id,
          connectionGeneration: _connectionGeneration,
          streamGeneration: command.streamGeneration,
          error: const HerdrTransportError(
            kind: HerdrTransportErrorKind.notConnected,
            message: 'Cannot open pane subscription while transport is not connected.',
            isRetryable: false,
          ),
        ),
      );
      return;
    }

    if (command.expectedConnectionGeneration != null &&
        command.expectedConnectionGeneration != _connectionGeneration) {
      emit(
        PaneSubscriptionOpenResult(
          callId: command.callId,
          machineId: _profile.id,
          connectionGeneration: _connectionGeneration,
          streamGeneration: command.streamGeneration,
          error: const HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: 'Connection generation changed before opening pane subscription.',
            isRetryable: false,
          ),
        ),
      );
      return;
    }

    if (command.replacesGeneration != null) {
      _closePaneStream(command.replacesGeneration!);
    }

    if (_paneStreams.length >= config.maxPaneStreams) {
      emit(
        PaneSubscriptionOpenResult(
          callId: command.callId,
          machineId: _profile.id,
          connectionGeneration: _connectionGeneration,
          streamGeneration: command.streamGeneration,
          error: const HerdrTransportError(
            kind: HerdrTransportErrorKind.maxStreamsExceeded,
            message:
                'Maximum of 2 concurrent pane subscription streams exceeded.',
            isRetryable: false,
          ),
        ),
      );
      return;
    }

    final reqId = _reqIds.next();
    final HerdrRequest req;
    final Uint8List reqBytes;
    try {
      req = HerdrRequest.subscribe(
        id: reqId,
        subscriptions: command.subscriptions,
      );
      reqBytes = HerdrProtocolCodec.encodeRequestBytes(req);
    } on HerdrTransportError catch (e) {
      emit(
        PaneSubscriptionOpenResult(
          callId: command.callId,
          machineId: _profile.id,
          connectionGeneration: _connectionGeneration,
          streamGeneration: command.streamGeneration,
          error: e,
        ),
      );
      return;
    }

    final gen = _connectionGeneration;
    final entry = _PaneStreamEntry(
      streamGeneration: command.streamGeneration,
      connectionGeneration: gen,
    );
    _paneStreams[command.streamGeneration] = entry;
    emit(
      PaneSubscriptionOpenResult(
        callId: command.callId,
        machineId: _profile.id,
        connectionGeneration: gen,
        streamGeneration: command.streamGeneration,
      ),
    );
    unawaited(_runPaneStream(entry, reqId, reqBytes));
  }

  void closePaneSubscription(int streamGeneration) {
    if (_disposed) return;
    _closePaneStream(streamGeneration);
  }

  void dispose() {
    if (_disposed) return;
    _backoffTimer?.cancel();
    _backoffTimer = null;
    _teardownSession(
      nextPhase: ConnectionPhase.disconnected,
      nextIntent: ConnectionIntent.userDisconnected,
      subStage: null,
      attempt: 0,
      clearMismatchDetails: true,
      clearError: true,
      suppressStateEmit: true,
      emitPendingSettlements: true,
    );
    _disposed = true;
  }

  // ---------------------------------------------------------------------------
  // Internal connection & handshake lifecycle
  // ---------------------------------------------------------------------------

  void _startConnectionAttempt({_SubmittedCredential? submittedPassword}) {
    if (_disposed || _appPaused) return;
    final gen = ++_connectionGeneration;
    final hsId = ++_handshakeId;
    _reqIds = HerdrRequestIdGenerator();
    _verifiedKeyType = null;
    _verifiedFingerprintSha256 = null;
    _authCheckStartedAt = null;
    _authCheckCompletedInBackground = false;
    _authCheckSocketDropped = false;
    _latchedHostKeySocketClosed = false;
    _pendingRejectedBannerError = null;
    _remainingConnectBudget = config.connectTimeout;

    _setState(
      _state.copyWith(
        connectionGeneration: gen,
        phase: ConnectionPhase.connecting,
        subStage: () => ConnectionSubStage.sshHandshake,
        error: () => null,
        hostKeyChallenge: () => null,
        authCheck: () => null,
        credentialChallenge: () => null,
        keyDecryptIsWrongStoredPassphrase: false,
        nextRetryAt: () => null,
        activeRpcCount: 0,
        queuedRpcCount: 0,
      ),
    );

    unawaited(_executeConnectionAttempt(gen, hsId, submittedPassword));
  }

  Future<void> _executeConnectionAttempt(
    int gen,
    int hsId,
    _SubmittedCredential? submittedPassword,
  ) async {
    bool isStale() =>
        _disposed || gen != _connectionGeneration || hsId != _handshakeId;

    final attemptProfile = _profile;
    var hostKeyVerifyDone = false;
    _pendingRejectedBannerError = null;
    _startConnectTimer(gen, hsId);

    HerdrSshClient? client;
    CredentialReply? passwordReply = submittedPassword?.reply;
    _SubmittedCredential? submitted = submittedPassword;

    Future<CredentialReply?> lookUp(String? retryError) async {
      final reply = await _credentials.lookUp(
        correlationId: attemptProfile.id,
        handshakeId: hsId,
        profile: attemptProfile,
        retryErrorMessage: retryError,
        bypassStoredPassphrase: _bypassStoredPassphrase,
      );
      if (isStale()) return null;
      if (reply != null) _bypassStoredPassphrase = false;
      return reply;
    }

    void reject(CredentialReply reply) {
      emit(
        CredentialRejected(
          profile: attemptProfile,
          machineCredentialRevision: reply.machineCredentialRevision,
          keyCredentialRevision: reply.keyCredentialRevision,
        ),
      );
    }

    Future<String?>? passwordForAttempt;
    Future<String?> resolvePassword() async {
      try {
        final response = await lookUp(null);
        if (isStale() || response == null) return null;
        passwordReply = response;
        if (!response.needsPrompt) return response.password;

        _latchedPasswordReply = response;
        final decision = await _credentials.prompt(
          response,
          attemptProfile,
          _showCredentialChallenge,
        );
        if (isStale() || decision == null || _latchedCredentialSocketClosed) {
          return null;
        }
        submitted = (reply: response, decision: decision);
        _latchedPasswordReply = null;
        _resumeAfterCredential(gen, hsId);
        return decision.secret;
      } on HerdrTransportError catch (error) {
        if (!isStale()) _failConnection(gen, error);
        return null;
      }
    }

    Future<String?> requestPassword() {
      if (!hostKeyVerifyDone || isStale() || _latchedCredentialSocketClosed) {
        return Future.value(null);
      }
      final existing = passwordForAttempt;
      if (existing != null) return existing;
      if (submitted case final entry?) {
        return passwordForAttempt = Future.value(entry.decision.secret);
      }
      final prompt = Completer<String?>();
      _activePasswordPromptCompleter = prompt;
      passwordForAttempt = prompt.future;
      unawaited(
        resolvePassword().then((secret) {
          if (_activePasswordPromptCompleter == prompt) {
            _activePasswordPromptCompleter = null;
          }
          if (!prompt.isCompleted) prompt.complete(secret);
        }),
      );
      return prompt.future;
    }

    try {
      List<SSHKeyPair>? identities;
      if (attemptProfile.authMode == AuthMode.privateKey) {
        final unlocked = await _unlockKey(
          lookUp: lookUp,
          prompt: (reply) => _credentials.prompt(
            reply,
            attemptProfile,
            _showCredentialChallenge,
          ),
          reject: reject,
          isStale: isStale,
        );
        if (isStale() || unlocked == null) return;
        if (_appPaused) {
          // Local unlock can finish while backgrounded. Wait for resume before
          // opening a socket and let teardown release this wait on cancellation.
          final resumed = _pendingUnlockResume = Completer<void>();
          await resumed.future;
          if (isStale()) return;
        }
        submitted = unlocked.submitted;
        identities = unlocked.identities;
        _resumeAfterCredential(gen, hsId);
      }
      if (isStale()) return;
      client = await clientFactory.connect(
        authMode: attemptProfile.authMode,
        requestPassword: requestPassword,
        identities: identities,
        host: attemptProfile.host,
        port: attemptProfile.port,
        username: attemptProfile.username,
        tcpTimeout: _remainingConnectBudget,
        onVerifyHostKey: (keyType, fingerprintBytes) async {
          if (isStale()) return false;
          _pauseConnectTimer();
          final String fingerprint;
          try {
            fingerprint = validateFingerprintSha256(
              utf8.decode(fingerprintBytes, allowMalformed: false),
            );
          } catch (_) {
            if (!isStale()) {
              _failConnection(
                gen,
                const HerdrTransportError(
                  kind: HerdrTransportErrorKind.sshError,
                  message: 'Server presented a malformed host key fingerprint.',
                  isRetryable: false,
                ),
              );
            }
            return false;
          }

          final verifyCompleter = Completer<VerifyHostKeyReply>();
          _pendingVerifyReply = verifyCompleter;
          emit(
            HostKeyPresented(
              correlationId: attemptProfile.id,
              handshakeId: hsId,
              hostPortKey: attemptProfile.hostPortKey,
              keyType: keyType,
              fingerprintSha256: fingerprint,
            ),
          );

          final reply = await verifyCompleter.future;
          if (_pendingVerifyReply == verifyCompleter) {
            _pendingVerifyReply = null;
          }
          if (isStale()) return false;

          switch (reply.action) {
            case VerifyHostKeyAction.allow:
              _verifiedKeyType = keyType;
              _verifiedFingerprintSha256 = fingerprint;
              hostKeyVerifyDone = true;
              _resumeConnectTimer(gen, hsId);
              return true;

            case VerifyHostKeyAction.rejectError:
              final err =
                  reply.rejectionError ??
                  const HerdrTransportError(
                    kind: HerdrTransportErrorKind.knownHostStoreCorrupt,
                    message: 'Known-host verification failed.',
                    isRetryable: false,
                  );
              _failConnection(gen, err);
              return false;

            case VerifyHostKeyAction.challengeMismatch:
              final existing = reply.existingPin;
              final mismatch = HostKeyMismatchDetails(
                keyType: keyType,
                fingerprintSha256: fingerprint,
                expectedPinVersion: existing?.version ?? 1,
                hostPortKey: attemptProfile.hostPortKey,
                previousKeyType: existing?.keyType,
                previousFingerprintSha256: existing?.fingerprintSha256,
                previousTrustedAt: existing?.trustedAt,
              );
              final challenge = HostKeyChallenge(
                correlationId: attemptProfile.id,
                handshakeId: hsId,
                hostPortKey: attemptProfile.hostPortKey,
                keyType: keyType,
                fingerprintSha256: fingerprint,
                isMismatch: true,
                previousPin: existing,
              );
              _setState(
                _state.copyWith(
                  phase: ConnectionPhase.awaitingHostKey,
                  subStage: () => null,
                  mismatchDetails: () => mismatch,
                  hostKeyChallenge: () => challenge,
                ),
              );
              emit(challenge);
              return false;

            case VerifyHostKeyAction.challengeFirstUse:
              final challenge = HostKeyChallenge(
                correlationId: attemptProfile.id,
                handshakeId: hsId,
                hostPortKey: attemptProfile.hostPortKey,
                keyType: keyType,
                fingerprintSha256: fingerprint,
                isMismatch: false,
              );
              final decisionCompleter = Completer<RespondHostKey>();
              _pendingHostKeyDecision = decisionCompleter;
              _latchedHostKeySocketClosed = false;
              _setState(
                _state.copyWith(
                  phase: ConnectionPhase.awaitingHostKey,
                  subStage: () => null,
                  hostKeyChallenge: () => challenge,
                ),
              );
              emit(challenge);

              final decision = await decisionCompleter.future;
              if (_pendingHostKeyDecision == decisionCompleter) {
                _pendingHostKeyDecision = null;
              }
              if (isStale()) return false;

              if (decision.rejectionError != null) {
                _failConnection(gen, decision.rejectionError!);
                return false;
              }
              if (!decision.trust) {
                disconnect(diagnosticsNote: 'hostKeyRejected');
                return false;
              }

              // Trust & Connect!
              if (_latchedHostKeySocketClosed ||
                  (_sshClient != null && _sshClient!.isClosed)) {
                // Pre-auth TCP socket dropped while latched: initiate fresh handshake.
                scheduleMicrotask(() {
                  if (_disposed || gen != _connectionGeneration) return;
                  _teardownSession(
                    nextPhase: ConnectionPhase.connecting,
                    nextIntent: _state.intent,
                    subStage: ConnectionSubStage.sshHandshake,
                    attempt: 0,
                    clearMismatchDetails: true,
                    clearError: true,
                  );
                  _startConnectionAttempt();
                });
                return false;
              }

              _verifiedKeyType = keyType;
              _verifiedFingerprintSha256 = fingerprint;
              hostKeyVerifyDone = true;
              _setState(
                _state.copyWith(
                  phase: ConnectionPhase.connecting,
                  subStage: () => ConnectionSubStage.sshHandshake,
                  hostKeyChallenge: () => null,
                ),
              );
              _resumeConnectTimer(gen, hsId);
              return true;
          }
        },
        onUserauthBanner: (banner) {
          if (isStale() || attemptProfile.authMode != AuthMode.tailscaleSsh) {
            return;
          }
          final result = inspectUserauthBanner(banner);
          switch (result) {
            case AuthCheckBannerIgnored():
              return;
            case AuthCheckBannerRejected(:final error):
              // Defer rejection until auth fails or stalls so informational
              // banners containing non-Tailscale URLs do not abort valid `none`
              // authentication (§3.2).
              _pendingRejectedBannerError ??= error;
              return;
            case AuthCheckBannerValid(:final authUrl):
              _pendingRejectedBannerError = null;
              _pauseConnectTimer();
              _stopKeepalive();
              final startedAt = _authCheckStartedAt ?? _now().toUtc();
              _authCheckStartedAt = startedAt;
              _supersededAuthCheckHandshakeId = hsId;
              _setState(
                _state.copyWith(
                  phase: ConnectionPhase.awaitingAuthCheck,
                  subStage: () => null,
                  authCheck: () => AuthCheckState(
                    handshakeId: hsId,
                    authUrl: authUrl,
                    startedAt: startedAt,
                  ),
                ),
              );
              emit(
                AuthCheckRequired(
                  correlationId: attemptProfile.id,
                  handshakeId: hsId,
                  authUrl: authUrl,
                  startedAt: startedAt,
                ),
              );
          }
        },
      );

      if (isStale()) {
        unawaited(client.close());
        return;
      }
      _sshClient = client;

      // Monitor unexpected transport closure (e.g., pre-auth socket drop while
      // latched in awaitingHostKey or awaitingAuthCheck, or live disconnect).
      unawaited(
        client.done.then(
          (_) => _handleSshClientDone(gen, hsId, null),
          onError: (Object error) => _handleSshClientDone(gen, hsId, error),
        ),
      );

      await client.authenticated;
      if (isStale()) {
        unawaited(client.close());
        return;
      }
      if (submitted case final credential?) {
        emit(
          CredentialsAuthenticated(
            correlationId: attemptProfile.id,
            handshakeId: hsId,
            connectionGeneration: gen,
            expectedHostPortKey: attemptProfile.hostPortKey,
            expectedUsername: attemptProfile.username,
            expectedAuthMode: attemptProfile.authMode,
            expectedKeyId: attemptProfile.keyId,
            expectedMachineCredentialRevision:
                credential.reply.machineCredentialRevision,
            expectedKeyCredentialRevision:
                credential.reply.keyCredentialRevision,
            secret: credential.decision.secret,
            rememberRequested:
                credential.reply.allowRemember && credential.decision.remember,
          ),
        );
      }
      submitted = null;
      passwordForAttempt = null;
      passwordReply = null;
      _pendingRejectedBannerError = null;
      _authCheckVerifyTimer?.cancel();
      _authCheckVerifyTimer = null;

      _pauseConnectTimer();

      if (_state.phase == ConnectionPhase.awaitingAuthCheck) {
        final startedAt = _authCheckStartedAt;
        if (startedAt != null &&
            _now().toUtc().difference(startedAt) > config.authCheckMaxAge) {
          _failAuthCheckExpired(gen);
          return;
        }
        if (_appPaused) {
          // Wait until AppLifecycleState.resumed to run post-auth checks against
          // the 5-minute deadline (§3.2).
          _authCheckCompletedInBackground = true;
          return;
        }
      }

      await _continuePostAuth(gen, hsId, client);
    } catch (error) {
      if (isStale()) {
        if (client != null) unawaited(client.close());
        return;
      }
      if (error is _KeyUnlockFailure) {
        _state = _state.copyWith(
          keyDecryptIsWrongStoredPassphrase: error.isWrongStoredPassphrase,
        );
        _failConnection(gen, error.error);
        return;
      }
      final classicFailure = classifyClassicAuthFailure(
        attemptProfile.authMode,
        client,
        error,
      );
      if (classicFailure != null) {
        if (attemptProfile.authMode == AuthMode.password &&
            passwordReply != null) {
          reject(passwordReply!);
        }
        _failConnection(gen, classicFailure);
        return;
      }
      if (_state.phase == ConnectionPhase.awaitingCredential &&
          attemptProfile.authMode == AuthMode.password) {
        _latchCredentialSocketClosed();
        return;
      }
      _authCheckVerifyTimer?.cancel();
      _authCheckVerifyTimer = null;

      if (_pendingRejectedBannerError != null) {
        final err = _pendingRejectedBannerError!;
        _pendingRejectedBannerError = null;
        _failConnection(gen, err);
        return;
      }

      // If latched in awaitingHostKey, keep phase latched (§5).
      if (_state.phase == ConnectionPhase.awaitingHostKey) {
        _latchedHostKeySocketClosed = true;
        return;
      }

      // If awaitingAuthCheck and socket closed while backgrounded, mark dropped
      // for resume precedence #3 (§3.2).
      if (_state.phase == ConnectionPhase.awaitingAuthCheck) {
        _authCheckSocketDropped = true;
        if (!_appPaused) {
          // If foreground and check socket dropped, reconnect cleanly.
          final startedAt = _authCheckStartedAt;
          if (startedAt != null &&
              _now().toUtc().difference(startedAt) > config.authCheckMaxAge) {
            _failAuthCheckExpired(gen);
          } else {
            _failConnection(
              gen,
              const HerdrTransportError(
                kind: HerdrTransportErrorKind.sshError,
                message:
                    'Tailscale SSH check handshake closed before completion.',
                isRetryable: true,
              ),
            );
          }
        }
        return;
      }

      _failConnection(
        gen,
        error is HerdrTransportError
            ? error
            : _classicHandshakeError(attemptProfile.authMode, error) ??
                  _classifyConnectException(
                    error,
                    hostKeyVerifyDone: hostKeyVerifyDone,
                  ),
      );
    } finally {
      submitted = null;
      passwordForAttempt = null;
      passwordReply = null;
    }
  }

  Future<void> _continuePostAuth(
    int gen,
    int hsId,
    HerdrSshClient client,
  ) async {
    bool isStale() =>
        _disposed || gen != _connectionGeneration || hsId != _handshakeId;
    if (isStale()) return;

    try {
      // Step 1: Protocol 22 `ping` handshake gate (§2.2).
      _setState(
        _state.copyWith(
          phase: ConnectionPhase.connecting,
          subStage: () => ConnectionSubStage.protocolPing,
        ),
      );

      final pingId = _reqIds.next();
      final pingReq = HerdrRequest.ping(id: pingId);
      final pingBytes = HerdrProtocolCodec.encodeRequestBytes(pingReq);
      final bridgeCmd = buildSocketBridgeCommand(
        sessionName: _profile.sessionName,
        customSocketPath: _profile.customSocketPath,
      );

      final stopwatch = Stopwatch()..start();
      final pingOutcome = await _runOneShotBridgeRpc(
        client: client,
        bridgeCmd: bridgeCmd,
        request: pingReq,
        payloadBytes: pingBytes,
        timeout: config.defaultRpcTimeout,
        isStale: isStale,
      );
      stopwatch.stop();
      if (isStale()) return;

      final pingSuccess = switch (pingOutcome) {
        _OneShotRpcOk(:final response) => response,
        _OneShotRpcError(:final error) => throw HerdrTransportError(
          kind: HerdrTransportErrorKind.invalidFrame,
          message:
              'Server rejected ping handshake: ${error.code}: ${error.message}',
          isRetryable: false,
        ),
        _OneShotTransportFailure(:final error) => throw error,
      };

      final PingResult pong;
      try {
        pong = PingResult.fromJson(pingSuccess.result);
      } on FormatException catch (e) {
        throw HerdrTransportError(
          kind: HerdrTransportErrorKind.invalidFrame,
          message: 'Malformed ping response: ${e.message}',
          isRetryable: false,
        );
      }
      pong.assertSupportedProtocol();

      // Step 2: Channel 2 `events.subscribe` (§3.3).
      _setState(
        _state.copyWith(
          subStage: () => ConnectionSubStage.eventSubscription,
          serverVersion: () => pong.version,
          capabilities: () => pong.capabilities,
          lastPingRtt: () => stopwatch.elapsed,
          bridgeTool: () => pingOutcome.bridgeOk?.tool,
          resolvedSocketPath: () => pingOutcome.bridgeOk?.socketPath,
        ),
      );

      await _openAndVerifyChannel2(gen, hsId, client, bridgeCmd);
    } on HerdrTransportError catch (e) {
      if (!isStale()) {
        _failConnection(gen, e);
      }
    } catch (e) {
      if (!isStale()) {
        _failConnection(
          gen,
          HerdrTransportError(
            kind: HerdrTransportErrorKind.sshError,
            message:
                'Connection failed during handshake: ${redactAuthCheckUrls('$e')}',
            isRetryable: true,
          ),
        );
      }
    }
  }

  Future<void> _openAndVerifyChannel2(
    int gen,
    int hsId,
    HerdrSshClient client,
    String bridgeCmd,
  ) async {
    bool isStale() =>
        _disposed || gen != _connectionGeneration || hsId != _handshakeId;

    final subId = _reqIds.next();
    final subReq = HerdrRequest.subscribe(
      id: subId,
      subscriptions: HerdrSubscription.allGlobal,
    );
    final subBytes = HerdrProtocolCodec.encodeRequestBytes(subReq);

    final ackCompleter = Completer<void>();
    _channel2PreAckTimer?.cancel();
    late final Timer preAckTimer;
    preAckTimer = Timer(config.subscriptionPreAckTimeout, () {
      if (!ackCompleter.isCompleted) {
        ackCompleter.completeError(
          const HerdrTransportError(
            kind: HerdrTransportErrorKind.timeout,
            message: 'Timed out waiting for Channel 2 subscription_started acknowledgement.',
            isRetryable: true,
          ),
        );
      }
    });
    _channel2PreAckTimer = preAckTimer;

    void clearLocalPreAckTimer() {
      preAckTimer.cancel();
      if (identical(_channel2PreAckTimer, preAckTimer)) {
        _channel2PreAckTimer = null;
      }
    }

    final channelFuture = client.execute(bridgeCmd);
    final HerdrSshExecChannel channel;
    try {
      channel = await Future.any([
        channelFuture,
        ackCompleter.future.then<HerdrSshExecChannel>(
          (_) => throw StateError('unreachable'),
        ),
      ]);
    } catch (e) {
      unawaited(channelFuture.then((c) => c.close(), onError: (_) {}));
      clearLocalPreAckTimer();
      rethrow;
    }
    if (isStale()) {
      clearLocalPreAckTimer();
      channel.close();
      return;
    }
    _channel2 = channel;

    final stderrBuf = StringBuffer();
    final stderrDone = Completer<void>();
    channel.stderr.listen(
      (chunk) {
        final text = utf8.decode(chunk, allowMalformed: true);
        if (stderrBuf.length < 65536) {
          stderrBuf.write(text);
        }
        for (final line in text.split('\n')) {
          final ok = parseBridgeOkLine(line);
          if (ok != null) {
            _setState(
              _state.copyWith(
                bridgeTool: () => ok.tool,
                resolvedSocketPath: () => ok.socketPath,
              ),
            );
          }
        }
      },
      onError: (_) {
        if (!stderrDone.isCompleted) stderrDone.complete();
      },
      onDone: () {
        if (!stderrDone.isCompleted) stderrDone.complete();
      },
    );

    final decoder = EventStreamDecoder(
      expectedRequestId: subId,
      isTargetedPaneStream: false,
      onUnknownEvent: _onUnknownEvent,
    );

    var sawJsonOrStarted = false;
    var settledTerminal = false;
    _syncBuffering = true;
    _syncOverflow = false;
    _syncBuffer.clear();
    channel.stdin.add(subBytes);

    final frameStream = decoder.bindByteStream(channel.stdout);
    _channel2Sub = frameStream.listen(
      (frame) {
        if (isStale()) return;
        switch (frame) {
          case EventStreamStartedFrame():
            sawJsonOrStarted = true;
            clearLocalPreAckTimer();
            if (!ackCompleter.isCompleted) {
              ackCompleter.complete();
            }
          case EventStreamGlobalFrame(:final envelope):
            if (!sawJsonOrStarted) return;
            if (_syncBuffering) {
              if (_syncBuffer.length < config.sessionSyncBufferCapacity) {
                _syncBuffer.add(envelope);
              } else {
                _syncOverflow = true;
              }
            } else if (_state.phase == ConnectionPhase.connected) {
              emit(
                EventReceived(
                  machineId: _profile.id,
                  connectionGeneration: gen,
                  envelope: envelope,
                ),
              );
            }
          case EventStreamPaneFrame():
            break;
        }
      },
      onError: (Object error) async {
        if (settledTerminal) return;
        settledTerminal = true;
        clearLocalPreAckTimer();
        final mapped = await _mapChannel2Error(
          error: error,
          sawJsonOrStarted: sawJsonOrStarted,
          channel: channel,
          stderrDone: stderrDone.future,
          stderrBuf: stderrBuf,
        );
        if (!ackCompleter.isCompleted) {
          ackCompleter.completeError(mapped);
          return;
        }
        if (!isStale()) {
          _failConnection(gen, mapped);
        }
      },
      onDone: () async {
        if (settledTerminal) return;
        settledTerminal = true;
        clearLocalPreAckTimer();
        if (!ackCompleter.isCompleted) {
          final bridgeErr = await _awaitBridgeFailure(
            channel: channel,
            stderrDone: stderrDone.future,
            stderrBuf: stderrBuf,
          );
          if (!ackCompleter.isCompleted) {
            ackCompleter.completeError(
              bridgeErr ??
                  const HerdrTransportError(
                    kind: HerdrTransportErrorKind.unexpectedEof,
                    message: 'Channel 2 closed before subscription_started acknowledgement.',
                    isRetryable: true,
                  ),
            );
          }
          return;
        }
        if (!isStale() && _state.phase == ConnectionPhase.connected) {
          _failConnection(
            gen,
            const HerdrTransportError(
              kind: HerdrTransportErrorKind.unexpectedEof,
              message: 'Global Channel 2 closed unexpectedly.',
              isRetryable: true,
            ),
          );
        }
      },
    );

    await ackCompleter.future;
    if (isStale()) return;

    // Connected!
    final connectedAt = _now().toUtc();

    _setState(
      _state.copyWith(
        phase: ConnectionPhase.connected,
        subStage: () => null,
        error: () => null,
        mismatchDetails: () => null,
        hostKeyChallenge: () => null,
        authCheck: () => null,
        attempt: 0,
        nextRetryAt: () => null,
        lastConnectedAt: () => connectedAt,
      ),
    );
    _startKeepalive(gen, hsId, client);

    if (_bufferUntilSyncComplete) {
      emit(
        SessionSyncBoundary(
          machineId: _profile.id,
          connectionGeneration: gen,
          readyForSnapshot: true,
          overflow: _syncOverflow,
        ),
      );
    } else {
      final buffered = List<EventEnvelope>.of(_syncBuffer);
      _syncBuffer.clear();
      _syncBuffering = false;
      _syncOverflow = false;
      for (final envelope in buffered) {
        emit(
          EventReceived(
            machineId: _profile.id,
            connectionGeneration: gen,
            envelope: envelope,
          ),
        );
      }
    }
  }

  Future<HerdrTransportError> _mapChannel2Error({
    required Object error,
    required bool sawJsonOrStarted,
    required HerdrSshExecChannel channel,
    required Future<void> stderrDone,
    required StringBuffer stderrBuf,
  }) async {
    if (error is HerdrRpcError) {
      return HerdrTransportError(
        kind: HerdrTransportErrorKind.subscriptionRejected,
        message:
            'Server rejected global events.subscribe: ${error.code}: ${error.message}',
        isRetryable: false,
      );
    }
    if (error is HerdrTransportError &&
        (error.kind == HerdrTransportErrorKind.frameTooLarge ||
            error.kind == HerdrTransportErrorKind.invalidFrame)) {
      return error;
    }
    if (!sawJsonOrStarted) {
      final bridgeErr = await _awaitBridgeFailure(
        channel: channel,
        stderrDone: stderrDone,
        stderrBuf: stderrBuf,
      );
      if (bridgeErr != null) return bridgeErr;
    }
    if (error is HerdrTransportError) {
      return error;
    }
    return HerdrTransportError(
      kind: HerdrTransportErrorKind.sshError,
      message: 'Global Channel 2 stream error: $error',
      isRetryable: true,
    );
  }

  Future<HerdrTransportError?> _awaitBridgeFailure({
    required HerdrSshExecChannel channel,
    required Future<void> stderrDone,
    required StringBuffer stderrBuf,
    bool isOutcomeUnknown = false,
  }) async {
    try {
      await Future.wait([
        channel.done.timeout(const Duration(milliseconds: 250)),
        stderrDone.timeout(const Duration(milliseconds: 250)),
      ]);
    } catch (_) {
      // Proceed with whatever stderr/exitCode is already available.
    }
    return parseBridgeFailure(
      stderrText: stderrBuf.toString(),
      exitCode: channel.exitCode,
      isOutcomeUnknown: isOutcomeUnknown,
    );
  }

  void _handleSshClientDone(int gen, int hsId, Object? error) {
    if (_disposed || gen != _connectionGeneration || hsId != _handshakeId) {
      return;
    }
    if (_state.phase == ConnectionPhase.awaitingCredential &&
        _profile.authMode == AuthMode.password) {
      _latchCredentialSocketClosed();
      return;
    }
    if (_state.phase == ConnectionPhase.awaitingHostKey) {
      _latchedHostKeySocketClosed = true;
      return;
    }
    if (_state.phase == ConnectionPhase.awaitingAuthCheck) {
      _authCheckSocketDropped = true;
      return;
    }
    if (_state.phase == ConnectionPhase.connected) {
      _failConnection(
        gen,
        HerdrTransportError(
          kind: HerdrTransportErrorKind.sshError,
          message: error == null
              ? 'SSH session closed unexpectedly.'
              : 'SSH session closed: ${redactAuthCheckUrls('$error')}',
          isRetryable: true,
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Custom 15s keepalive (3 consecutive misses -> reconnect)
  // ---------------------------------------------------------------------------

  void _startKeepalive(int gen, int hsId, HerdrSshClient client) {
    _stopKeepalive();
    _missedKeepalives = 0;
    _keepaliveInFlight = false;
    _keepaliveTimer = Timer.periodic(config.keepaliveInterval, (_) {
      if (_disposed ||
          gen != _connectionGeneration ||
          hsId != _handshakeId ||
          _state.phase != ConnectionPhase.connected ||
          _keepaliveInFlight) {
        return;
      }
      _keepaliveInFlight = true;
      unawaited(
        client
            .ping()
            .timeout(config.keepaliveProbeTimeout)
            .then((_) {
              _keepaliveInFlight = false;
              if (_disposed || gen != _connectionGeneration) return;
              _missedKeepalives = 0;
            })
            .catchError((Object _) {
              _keepaliveInFlight = false;
              if (_disposed ||
                  gen != _connectionGeneration ||
                  _state.phase != ConnectionPhase.connected) {
                return;
              }
              _missedKeepalives++;
              if (_missedKeepalives >= config.maxMissedKeepalives) {
                _failConnection(
                  gen,
                  const HerdrTransportError(
                    kind: HerdrTransportErrorKind.sshError,
                    message: 'SSH keepalive failed after 3 consecutive missed probes.',
                    isRetryable: true,
                  ),
                );
              }
            }),
      );
    });
  }

  void _stopKeepalive() {
    _keepaliveTimer?.cancel();
    _keepaliveTimer = null;
    _keepaliveInFlight = false;
    _missedKeepalives = 0;
  }

  // ---------------------------------------------------------------------------
  // Connect timer pause/resume
  // ---------------------------------------------------------------------------

  void _startConnectTimer(int gen, int hsId) {
    _connectTimer?.cancel();
    _connectTimerStartedAt = _now();
    _connectTimer = Timer(_remainingConnectBudget, () {
      if (_disposed || gen != _connectionGeneration || hsId != _handshakeId) {
        return;
      }
      if (_state.phase != ConnectionPhase.connecting) return;
      final rejectedBanner = _pendingRejectedBannerError;
      if (rejectedBanner != null) {
        _pendingRejectedBannerError = null;
        _failConnection(gen, rejectedBanner);
        return;
      }
      _failConnection(
        gen,
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.timeout,
          message: 'SSH connection timed out after 15s.',
          isRetryable: true,
        ),
      );
    });
  }

  void _pauseConnectTimer() {
    _connectTimer?.cancel();
    _connectTimer = null;
    final started = _connectTimerStartedAt;
    if (started != null) {
      final elapsed = _now().difference(started);
      _remainingConnectBudget -= elapsed;
      if (_remainingConnectBudget < Duration.zero) {
        _remainingConnectBudget = Duration.zero;
      }
      _connectTimerStartedAt = null;
    }
  }

  void _resumeConnectTimer(int gen, int hsId) {
    if (_remainingConnectBudget <= Duration.zero) {
      final rejectedBanner = _pendingRejectedBannerError;
      if (rejectedBanner != null) {
        _pendingRejectedBannerError = null;
        _failConnection(gen, rejectedBanner);
        return;
      }
      _failConnection(
        gen,
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.timeout,
          message: 'SSH connection timed out.',
          isRetryable: true,
        ),
      );
      return;
    }
    _startConnectTimer(gen, hsId);
  }

  // ---------------------------------------------------------------------------
  // RPC pool execution
  // ---------------------------------------------------------------------------

  bool _canDispatchRpc(_PendingRpcCall call) {
    if (_reservedRpcSlots >= config.maxConcurrentRpcs) return false;
    if (call.isPassiveNav &&
        _reservedPassiveRpcSlots >= config.maxPassiveRpcs) {
      return false;
    }
    return true;
  }

  void _releaseRpcSlot(_PendingRpcCall call) {
    if (call.slotReleased) return;
    call.slotReleased = true;
    if (call.connectionGeneration != _connectionGeneration) return;
    if (_reservedRpcSlots > 0) _reservedRpcSlots--;
    if (call.isPassiveNav && _reservedPassiveRpcSlots > 0) {
      _reservedPassiveRpcSlots--;
    }
    _pumpRpcQueue();
  }

  void _dispatchRpc(_PendingRpcCall call, {bool acknowledgeDispatch = false}) {
    if (call.settled) return;
    call.dispatched = true;
    _inFlightRpcs.add(call);
    _reservedRpcSlots++;
    if (call.isPassiveNav) {
      _reservedPassiveRpcSlots++;
    }
    if (acknowledgeDispatch) emit(RpcDispatched(callId: call.callId));
    _publishRpcCounts();

    final client = _sshClient;
    if (client == null ||
        client.isClosed ||
        _state.phase != ConnectionPhase.connected) {
      _settleRpcTransportError(
        call,
        HerdrTransportError(
          kind: HerdrTransportErrorKind.disconnectedInFlight,
          message: 'Transport disconnected while dispatching RPC.',
          isRetryable: !call.isMutating,
          isOutcomeUnknown: call.isMutating,
        ),
      );
      _releaseRpcSlot(call);
      return;
    }

    if (call.suppressCoupledRecoveryOnStalledOpen &&
        _stalledOpenCalls.any(
          (c) =>
              c.connectionGeneration == _connectionGeneration &&
              c.stalledGuardKey == call.stalledGuardKey,
        )) {
      _settleRpcTransportError(
        call,
        HerdrTransportError(
          kind: HerdrTransportErrorKind.timeout,
          message:
              'RPC "${call.request.method}" timed out while previous ${call.stalledGuardKey} channel open is stalled.',
          isRetryable: true,
        ),
      );
      _releaseRpcSlot(call);
      return;
    }

    final String bridgeCmd;
    try {
      bridgeCmd = buildSocketBridgeCommand(
        sessionName: _profile.sessionName,
        customSocketPath: _profile.customSocketPath,
      );
    } on HerdrTransportError catch (e) {
      _settleRpcTransportError(call, e);
      _releaseRpcSlot(call);
      return;
    }

    final wireRequest = call.request;
    final payloadBytes = call.payloadBytes;

    unawaited(() async {
      var retainSlotUntilChannelDone = false;
      try {
        final outcome = await _runOneShotBridgeRpc(
          client: client,
          bridgeCmd: bridgeCmd,
          request: wireRequest,
          payloadBytes: payloadBytes,
          timeout: null, // Managed by call.timeoutTimer
          abortSignal: call.aborted.future,
          waitForExecuteOnAbort: call.suppressCoupledRecoveryOnStalledOpen,
          onChannelOpened: (ch) => call.channel = ch,
          onAbortedChannelCloseStuck: () {
            if (call.suppressCoupledRecoveryOnStalledOpen) {
              // §7.4 / NAV §2.1: Stalled passive or ping opens stay inline without
              // tearing down SSH or Channel 2; keep slot & per-guard lock until closed.
              final ch = call.channel;
              if (ch != null &&
                  !_disposed &&
                  call.connectionGeneration == _connectionGeneration &&
                  _state.phase == ConnectionPhase.connected) {
                retainSlotUntilChannelDone = true;
                _stalledOpenCalls.add(call);
                unawaited(
                  ch.done.whenComplete(() {
                    _stalledOpenCalls.remove(call);
                    if (call.dispatched) {
                      _releaseRpcSlot(call);
                    }
                  }),
                );
              }
              return;
            }
            if (!_disposed &&
                call.connectionGeneration == _connectionGeneration &&
                _state.phase == ConnectionPhase.connected) {
              _failConnection(
                call.connectionGeneration,
                const HerdrTransportError(
                  kind: HerdrTransportErrorKind.sshError,
                  message: 'Timed-out SSH RPC channel failed to close.',
                  isRetryable: true,
                ),
              );
            }
          },
          isStale: () =>
              call.settled ||
              _disposed ||
              call.connectionGeneration != _connectionGeneration,
        );
        if (call.settled) return;
        switch (outcome) {
          case _OneShotRpcOk(:final response):
            _settleRpcSuccess(call, response);
          case _OneShotRpcError(:final error):
            _settleRpcServerError(call, error);
          case _OneShotTransportFailure(:final error):
            _settleRpcTransportError(call, error);
        }
      } catch (e) {
        if (!call.settled) {
          _settleRpcTransportError(
            call,
            HerdrTransportError(
              kind: HerdrTransportErrorKind.unexpectedEof,
              message: 'RPC channel failed: $e',
              isRetryable: !call.isMutating,
              isOutcomeUnknown: call.isMutating && call.dispatched,
            ),
          );
        }
      } finally {
        if (!retainSlotUntilChannelDone) {
          _stalledOpenCalls.remove(call);
          if (call.dispatched) {
            _releaseRpcSlot(call);
          }
        }
      }
    }());
  }

  void _handleRpcTimeout(_PendingRpcCall call) {
    if (call.settled) return;
    final stalledChannelOpen = call.dispatched && call.channel == null;
    final gen = call.connectionGeneration;
    if (!call.dispatched) {
      _rpcQueue.remove(call);
    }
    _settleRpcTransportError(
      call,
      HerdrTransportError(
        kind: HerdrTransportErrorKind.timeout,
        message: 'RPC "${call.request.method}" timed out.',
        isRetryable: !call.isMutating,
        isOutcomeUnknown: call.isMutating && call.dispatched,
      ),
    );
    final willTriggerCoupledRecovery =
        stalledChannelOpen &&
        !call.suppressCoupledRecoveryOnStalledOpen &&
        !_disposed &&
        gen == _connectionGeneration &&
        _state.phase == ConnectionPhase.connected;
    if (willTriggerCoupledRecovery) {
      // Tear down the stalled connection BEFORE pumping queued RPCs so waiting
      // mutations settle cleanly with disconnectedInFlight (outcome known).
      _failConnection(
        gen,
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.sshError,
          message: 'SSH RPC channel open stalled.',
          isRetryable: true,
        ),
      );
    } else if (call.dispatched &&
        call.suppressCoupledRecoveryOnStalledOpen &&
        gen == _connectionGeneration) {
      // Keep slot & per-guard lock active until client.execute / channel.done finishes.
      _stalledOpenCalls.add(call);
    }
  }

  void _emitCallSuccess(_PendingRpcCall call, HerdrSuccessResponse response) {
    switch (call.kind) {
      case _RpcCallKind.raw:
        emit(
          RpcResponse(
            callId: call.callId,
            machineId: _profile.id,
            success: response,
          ),
        );
      case _RpcCallKind.sessionSnapshot:
        try {
          final snapshot = SessionSnapshot.fromResponseResult(response.result);
          emit(
            SessionSnapshotResponse(
              callId: call.callId,
              machineId: _profile.id,
              snapshot: snapshot,
            ),
          );
        } on FormatException catch (e) {
          emit(
            SessionSnapshotResponse(
              callId: call.callId,
              machineId: _profile.id,
              parseError: SessionSnapshotParseError(e.message, e),
            ),
          );
        }
      case _RpcCallKind.paneRead:
        try {
          final readResult = PaneReadResult.fromResponseResult(response.result);
          emit(
            PaneReadResponse(
              callId: call.callId,
              machineId: _profile.id,
              result: readResult,
            ),
          );
        } on FormatException catch (e) {
          emit(
            PaneReadResponse(
              callId: call.callId,
              machineId: _profile.id,
              parseError: PreviewParseError(e.message, e),
            ),
          );
        }
    }
  }

  void _emitCallRpcError(_PendingRpcCall call, HerdrRpcError error) {
    switch (call.kind) {
      case _RpcCallKind.raw:
        emit(
          RpcResponse(
            callId: call.callId,
            machineId: _profile.id,
            rpcError: error,
          ),
        );
      case _RpcCallKind.sessionSnapshot:
        emit(
          SessionSnapshotResponse(
            callId: call.callId,
            machineId: _profile.id,
            rpcError: error,
          ),
        );
      case _RpcCallKind.paneRead:
        emit(
          PaneReadResponse(
            callId: call.callId,
            machineId: _profile.id,
            rpcError: error,
          ),
        );
    }
  }

  void _emitCallTransportError({
    required String callId,
    required _RpcCallKind kind,
    required HerdrTransportError error,
  }) {
    switch (kind) {
      case _RpcCallKind.raw:
        emit(
          RpcResponse(
            callId: callId,
            machineId: _profile.id,
            transportError: error,
          ),
        );
      case _RpcCallKind.sessionSnapshot:
        emit(
          SessionSnapshotResponse(
            callId: callId,
            machineId: _profile.id,
            transportError: error,
          ),
        );
      case _RpcCallKind.paneRead:
        emit(
          PaneReadResponse(
            callId: callId,
            machineId: _profile.id,
            transportError: error,
          ),
        );
    }
  }

  void _settleRpcSuccess(_PendingRpcCall call, HerdrSuccessResponse response) {
    if (call.settled) return;
    call.settled = true;
    call.timeoutTimer?.cancel();
    _inFlightRpcs.remove(call);
    _publishRpcCounts();
    _emitCallSuccess(call, response);
  }

  void _settleRpcServerError(_PendingRpcCall call, HerdrRpcError error) {
    if (call.settled) return;
    call.settled = true;
    call.timeoutTimer?.cancel();
    _inFlightRpcs.remove(call);
    _publishRpcCounts();
    _emitCallRpcError(call, error);
  }

  void _settleRpcTransportError(
    _PendingRpcCall call,
    HerdrTransportError error,
  ) {
    if (call.settled) return;
    call.settled = true;
    call.timeoutTimer?.cancel();
    call.channel?.close();
    if (!call.aborted.isCompleted) {
      call.aborted.complete();
    }
    _inFlightRpcs.remove(call);
    _publishRpcCounts();
    _emitCallTransportError(callId: call.callId, kind: call.kind, error: error);
  }

  bool _pumpingRpcQueue = false;
  bool _pumpAgain = false;

  void _pumpRpcQueue() {
    if (_pumpingRpcQueue) {
      _pumpAgain = true;
      return;
    }
    _pumpingRpcQueue = true;
    try {
      do {
        _pumpAgain = false;
        if (_disposed || _state.phase != ConnectionPhase.connected) break;
        if (_rpcQueue.isEmpty) break;
        final remaining = Queue<_PendingRpcCall>();
        while (_rpcQueue.isNotEmpty &&
            !_disposed &&
            _state.phase == ConnectionPhase.connected) {
          final next = _rpcQueue.removeFirst();
          if (next.settled) continue;
          if (_canDispatchRpc(next)) {
            _dispatchRpc(next);
          } else {
            remaining.addLast(next);
          }
        }
        while (_rpcQueue.isNotEmpty) {
          remaining.addLast(_rpcQueue.removeFirst());
        }
        _rpcQueue.addAll(remaining);
      } while (_pumpAgain);
    } finally {
      _pumpingRpcQueue = false;
      _pumpAgain = false;
    }
    _publishRpcCounts();
  }

  void _publishRpcCounts() {
    if (_disposed) return;
    if (_state.activeRpcCount == _inFlightRpcs.length &&
        _state.queuedRpcCount == _rpcQueue.length) {
      return;
    }
    _setState(
      _state.copyWith(
        activeRpcCount: _inFlightRpcs.length,
        queuedRpcCount: _rpcQueue.length,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Targeted pane subscription streams
  // ---------------------------------------------------------------------------

  Future<void> _runPaneStream(
    _PaneStreamEntry entry,
    String reqId,
    Uint8List reqBytes,
  ) async {
    bool isClosedOrStale() =>
        entry.closed ||
        _disposed ||
        entry.connectionGeneration != _connectionGeneration ||
        _state.phase != ConnectionPhase.connected;

    final client = _sshClient;
    if (client == null || client.isClosed || isClosedOrStale()) {
      _closePaneStream(entry.streamGeneration);
      return;
    }

    try {
      final bridgeCmd = buildSocketBridgeCommand(
        sessionName: _profile.sessionName,
        customSocketPath: _profile.customSocketPath,
      );
      entry.preAckTimer = Timer(config.subscriptionPreAckTimeout, () {
        if (isClosedOrStale() || entry.acknowledged) return;
        _emitPaneErrorAndClose(
          entry,
          const HerdrTransportError(
            kind: HerdrTransportErrorKind.timeout,
            message: 'Timed out waiting for pane subscription_started acknowledgement.',
            isRetryable: true,
          ),
        );
      });
      final channel = await client.execute(bridgeCmd);
      if (isClosedOrStale()) {
        channel.close();
        _closePaneStream(entry.streamGeneration);
        return;
      }
      entry.channel = channel;

      final stderrBuf = StringBuffer();
      final stderrDone = Completer<void>();
      channel.stderr.listen(
        (chunk) {
          if (stderrBuf.length < 65536) {
            stderrBuf.write(utf8.decode(chunk, allowMalformed: true));
          }
        },
        onError: (_) {
          if (!stderrDone.isCompleted) stderrDone.complete();
        },
        onDone: () {
          if (!stderrDone.isCompleted) stderrDone.complete();
        },
      );

      final decoder = EventStreamDecoder(
        expectedRequestId: reqId,
        isTargetedPaneStream: true,
      );

      channel.stdin.add(reqBytes);

      var sawJsonOrStarted = false;
      var settledTerminal = false;
      entry.frameSub = decoder
          .bindByteStream(channel.stdout)
          .listen(
            (frame) {
              if (isClosedOrStale()) return;
              switch (frame) {
                case EventStreamStartedFrame():
                  sawJsonOrStarted = true;
                  entry.acknowledged = true;
                  entry.preAckTimer?.cancel();
                  entry.preAckTimer = null;
                  emit(
                    PaneSubscriptionEventNotification(
                      PaneSubscriptionStarted(
                        machineId: _profile.id,
                        connectionGeneration: entry.connectionGeneration,
                        streamGeneration: entry.streamGeneration,
                      ),
                    ),
                  );
                case EventStreamPaneFrame(:final envelope):
                  emit(
                    PaneSubscriptionEventNotification(
                      PaneSubscriptionData(
                        machineId: _profile.id,
                        connectionGeneration: entry.connectionGeneration,
                        streamGeneration: entry.streamGeneration,
                        envelope: envelope,
                      ),
                    ),
                  );
                case EventStreamGlobalFrame():
                  break;
              }
            },
            onError: (Object error) async {
              if (settledTerminal) return;
              settledTerminal = true;
              entry.preAckTimer?.cancel();
              entry.preAckTimer = null;
              if (isClosedOrStale()) return;
              Object mapped = error;
              final isDecoderProtocolFailure =
                  error is HerdrTransportError &&
                  (error.kind == HerdrTransportErrorKind.frameTooLarge ||
                      error.kind == HerdrTransportErrorKind.invalidFrame);
              if (!sawJsonOrStarted &&
                  error is! HerdrRpcError &&
                  !isDecoderProtocolFailure) {
                final bridgeErr = await _awaitBridgeFailure(
                  channel: channel,
                  stderrDone: stderrDone.future,
                  stderrBuf: stderrBuf,
                );
                if (bridgeErr != null) mapped = bridgeErr;
              }
              if (!isClosedOrStale()) {
                _emitPaneErrorAndClose(entry, mapped);
              }
            },
            onDone: () async {
              if (settledTerminal) return;
              settledTerminal = true;
              entry.preAckTimer?.cancel();
              entry.preAckTimer = null;
              if (isClosedOrStale()) return;
              if (!entry.acknowledged) {
                final bridgeErr = await _awaitBridgeFailure(
                  channel: channel,
                  stderrDone: stderrDone.future,
                  stderrBuf: stderrBuf,
                );
                _emitPaneErrorAndClose(
                  entry,
                  bridgeErr ??
                      const HerdrTransportError(
                        kind: HerdrTransportErrorKind.unexpectedEof,
                        message: 'Pane subscription stream closed before subscription_started.',
                        isRetryable: false,
                      ),
                );
                return;
              }
              _closePaneStream(entry.streamGeneration);
            },
          );
    } catch (e) {
      if (!isClosedOrStale()) {
        _emitPaneErrorAndClose(
          entry,
          e is HerdrTransportError
              ? e
              : HerdrTransportError(
                  kind: HerdrTransportErrorKind.sshError,
                  message: 'Failed to open pane subscription: $e',
                  isRetryable: false,
                ),
        );
      }
    }
  }

  void _emitPaneErrorAndClose(_PaneStreamEntry entry, Object error) {
    if (entry.closed) return;
    emit(
      PaneSubscriptionEventNotification(
        PaneSubscriptionError(
          machineId: _profile.id,
          connectionGeneration: entry.connectionGeneration,
          streamGeneration: entry.streamGeneration,
          error: error,
        ),
      ),
    );
    _closePaneStream(entry.streamGeneration);
  }

  void _closePaneStream(int streamGeneration) {
    final entry = _paneStreams.remove(streamGeneration);
    if (entry == null || entry.closed) return;
    entry.closed = true;
    entry.dispose();
    emit(
      PaneSubscriptionEventNotification(
        PaneSubscriptionClosed(
          machineId: _profile.id,
          connectionGeneration: entry.connectionGeneration,
          streamGeneration: streamGeneration,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Failure classification, coupled teardown & bounded exponential backoff
  // ---------------------------------------------------------------------------

  void _failAuthCheckExpired(int gen) {
    _failConnection(
      gen,
      const HerdrTransportError(
        kind: HerdrTransportErrorKind.authCheckExpired,
        message: 'Tailscale SSH browser check expired after 5 minutes. Tap Retry to start a new check.',
        isRetryable: false,
      ),
    );
  }

  void _failConnection(int gen, HerdrTransportError error) {
    if (_disposed || gen != _connectionGeneration) return;

    if (error.isRetryable &&
        _state.intent != ConnectionIntent.userDisconnected) {
      final attempt = _state.attempt;
      final delay = computeBoundedBackoffDelay(
        attempt: attempt,
        maxBackoff: config.maxBackoff,
        jitterFraction: config.backoffJitterFraction,
        randomUnit: _jitterRandom(),
      );
      final nextRetryAt = _now().toUtc().add(delay);
      _teardownSession(
        nextPhase: ConnectionPhase.reconnecting,
        nextIntent: _state.intent,
        subStage: null,
        attempt: attempt + 1,
        nextRetryAt: nextRetryAt,
        error: error,
        clearMismatchDetails: false,
        clearError: false,
      );
      if (!_appPaused) {
        _backoffTimer?.cancel();
        _backoffTimer = Timer(delay, () {
          if (_disposed || _appPaused) return;
          if (_state.phase == ConnectionPhase.reconnecting &&
              _state.intent != ConnectionIntent.userDisconnected) {
            _startConnectionAttempt();
          }
        });
      }
    } else {
      _teardownSession(
        nextPhase: ConnectionPhase.error,
        nextIntent: _state.intent,
        subStage: null,
        attempt: 0,
        error: error,
        clearMismatchDetails: false,
        clearError: false,
      );
    }
  }

  void _teardownSession({
    required ConnectionPhase nextPhase,
    required ConnectionIntent nextIntent,
    required ConnectionSubStage? subStage,
    required int attempt,
    DateTime? nextRetryAt,
    HerdrTransportError? error,
    required bool clearMismatchDetails,
    required bool clearError,
    String? diagnosticsNote,
    bool suppressStateEmit = false,
    bool emitPendingSettlements = false,
  }) {
    _retirePasswordPrompt();
    _credentials.retire();
    _resumeLocalUnlock();
    _latchedPasswordReply = null;
    _deferredCredential = null;
    _latchedCredentialSocketClosed = false;
    _connectionGeneration++;
    _handshakeId++;
    _reservedRpcSlots = 0;
    _reservedPassiveRpcSlots = 0;
    _stalledOpenCalls.clear();

    _connectTimer?.cancel();
    _connectTimer = null;
    _connectTimerStartedAt = null;
    _authCheckVerifyTimer?.cancel();
    _authCheckVerifyTimer = null;
    _channel2PreAckTimer?.cancel();
    _channel2PreAckTimer = null;
    _stopKeepalive();

    final verifyCompleter = _pendingVerifyReply;
    _pendingVerifyReply = null;
    if (verifyCompleter != null && !verifyCompleter.isCompleted) {
      verifyCompleter.complete(
        const VerifyHostKeyReply(
          correlationId: '',
          handshakeId: -1,
          action: VerifyHostKeyAction.rejectError,
        ),
      );
    }

    final hostKeyCompleter = _pendingHostKeyDecision;
    _pendingHostKeyDecision = null;
    if (hostKeyCompleter != null && !hostKeyCompleter.isCompleted) {
      hostKeyCompleter.complete(
        const RespondHostKey(correlationId: '', handshakeId: -1, trust: false),
      );
    }

    // Settle all queued & dispatched RPCs without replay (§2.1).
    final shouldEmitRpc = !suppressStateEmit || emitPendingSettlements;
    final queued = _rpcQueue.toList();
    _rpcQueue.clear();
    for (final call in queued) {
      call.settled = true;
      call.timeoutTimer?.cancel();
      if (shouldEmitRpc) {
        _emitCallTransportError(
          callId: call.callId,
          kind: call.kind,
          error: HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: 'Transport disconnected while RPC was queued.',
            isRetryable: !call.isMutating,
            isOutcomeUnknown: false,
          ),
        );
      }
    }

    final inFlight = _inFlightRpcs.toList();
    _inFlightRpcs.clear();
    for (final call in inFlight) {
      call.settled = true;
      call.timeoutTimer?.cancel();
      call.channel?.close();
      if (!call.aborted.isCompleted) {
        call.aborted.complete();
      }
      if (shouldEmitRpc) {
        _emitCallTransportError(
          callId: call.callId,
          kind: call.kind,
          error: HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: 'Transport disconnected while RPC was in flight.',
            isRetryable: !call.isMutating,
            isOutcomeUnknown: call.isMutating && call.dispatched,
          ),
        );
      }
    }

    // Close all targeted pane streams permanently (never auto-reopen).
    for (final gen in _paneStreams.keys.toList()) {
      _closePaneStream(gen);
    }

    _syncBuffer.clear();
    _syncBuffering = false;
    _syncOverflow = false;

    unawaited(_channel2Sub?.cancel());
    _channel2Sub = null;
    _channel2?.close();
    _channel2 = null;

    final client = _sshClient;
    _sshClient = null;
    if (client != null) {
      unawaited(client.close());
    }

    if (!suppressStateEmit) {
      _setState(
        _state.copyWith(
          connectionGeneration: _connectionGeneration,
          phase: nextPhase,
          intent: nextIntent,
          subStage: () => subStage,
          error: clearError ? () => null : () => error,
          mismatchDetails: clearMismatchDetails ? () => null : null,
          hostKeyChallenge: () => null,
          authCheck: () => null,
          credentialChallenge: () => null,
          keyDecryptIsWrongStoredPassphrase: clearError
              ? false
              : _state.keyDecryptIsWrongStoredPassphrase,
          attempt: attempt,
          nextRetryAt: () => nextRetryAt,
          activeRpcCount: 0,
          queuedRpcCount: 0,
          diagnosticsNote: diagnosticsNote == null
              ? (clearError ? () => null : null)
              : () => diagnosticsNote,
        ),
      );
    }
  }

  void _resumeLocalUnlock() {
    final resume = _pendingUnlockResume;
    _pendingUnlockResume = null;
    resume?.complete();
  }

  HerdrTransportError _classifyConnectException(
    Object error, {
    required bool hostKeyVerifyDone,
  }) {
    if (error is HerdrTransportError) return error;
    if (isDartssh2AuthFailError(error)) {
      return const HerdrTransportError(
        kind: HerdrTransportErrorKind.authDenied,
        message: 'Tailscale SSH authentication failed. Ensure `tailscale up --ssh` is enabled on the host and your tailnet ACL permits access.',
        isRetryable: false,
      );
    }
    if (isDartssh2AuthAbortError(error)) {
      if (hostKeyVerifyDone) {
        return const HerdrTransportError(
          kind: HerdrTransportErrorKind.authDenied,
          message: 'Remote closed SSH connection before authentication completed. Verify `tailscale up --ssh` and tailnet ACL permissions.',
          isRetryable: false,
        );
      }
      return const HerdrTransportError(
        kind: HerdrTransportErrorKind.networkError,
        message: 'SSH connection closed during key exchange.',
        isRetryable: true,
      );
    }
    if (isNetworkSocketError(error)) {
      return HerdrTransportError(
        kind: HerdrTransportErrorKind.networkError,
        message: 'Failed to reach ${_profile.host}:${_profile.port}: $error',
        isRetryable: true,
      );
    }
    return HerdrTransportError(
      kind: HerdrTransportErrorKind.sshError,
      message: 'SSH handshake failed: ${redactAuthCheckUrls('$error')}',
      isRetryable: true,
    );
  }
}

// =============================================================================
// Shared one-shot RPC helper (used by ping handshake, SendRpc, & TestConnection)
// =============================================================================

sealed class _OneShotRpcOutcome {
  const _OneShotRpcOutcome(this.bridgeOk);
  final BridgeHandshakeOk? bridgeOk;
}

final class _OneShotRpcOk extends _OneShotRpcOutcome {
  const _OneShotRpcOk(super.bridgeOk, this.response);
  final HerdrSuccessResponse response;
}

final class _OneShotRpcError extends _OneShotRpcOutcome {
  const _OneShotRpcError(super.bridgeOk, this.error);
  final HerdrRpcError error;
}

final class _OneShotTransportFailure extends _OneShotRpcOutcome {
  const _OneShotTransportFailure(super.bridgeOk, this.error);
  final HerdrTransportError error;
}

Future<_OneShotRpcOutcome> _runOneShotBridgeRpc({
  required HerdrSshClient client,
  required String bridgeCmd,
  required HerdrRequest request,
  required Uint8List payloadBytes,
  required Duration? timeout,
  required bool Function() isStale,
  Future<void>? abortSignal,
  bool waitForExecuteOnAbort = false,
  void Function(HerdrSshExecChannel channel)? onChannelOpened,
  void Function()? onAbortedChannelCloseStuck,
}) async {
  final completer = Completer<_OneShotRpcOutcome>();
  HerdrSshExecChannel? openedChannel;
  var abortedBySignal = false;

  if (abortSignal != null) {
    unawaited(
      abortSignal.then((_) {
        abortedBySignal = true;
        if (!completer.isCompleted) {
          completer.complete(
            _OneShotTransportFailure(
              null,
              HerdrTransportError(
                kind: HerdrTransportErrorKind.timeout,
                message: 'RPC "${request.method}" aborted.',
                isRetryable: !request.isMutating,
                isOutcomeUnknown: request.isMutating,
              ),
            ),
          );
        }
        openedChannel?.close();
      }),
    );
  }

  Timer? timer;
  if (timeout != null) {
    timer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.complete(
          _OneShotTransportFailure(
            null,
            HerdrTransportError(
              kind: HerdrTransportErrorKind.timeout,
              message: 'RPC "${request.method}" timed out.',
              isRetryable: !request.isMutating,
              isOutcomeUnknown: request.isMutating,
            ),
          ),
        );
        openedChannel?.close();
      }
    });
  }

  final executeFuture = client.execute(bridgeCmd);
  final HerdrSshExecChannel channel;
  try {
    channel = await Future.any([
      executeFuture,
      completer.future.then<HerdrSshExecChannel>(
        (_) => throw StateError('timed out'),
      ),
    ]);
  } catch (e) {
    timer?.cancel();
    if (waitForExecuteOnAbort && abortedBySignal) {
      try {
        final lateChannel = await executeFuture;
        lateChannel.close();
        try {
          await lateChannel.done;
        } catch (_) {}
      } catch (_) {}
    } else {
      unawaited(executeFuture.then((c) => c.close(), onError: (_) {}));
    }
    if (completer.isCompleted) {
      return completer.future;
    }
    return _OneShotTransportFailure(
      null,
      HerdrTransportError(
        kind: HerdrTransportErrorKind.sshError,
        message: 'Failed to open SSH exec channel: $e',
        isRetryable: !request.isMutating,
        isOutcomeUnknown: request.isMutating,
      ),
    );
  }

  openedChannel = channel;
  onChannelOpened?.call(channel);
  if (isStale() || completer.isCompleted) {
    timer?.cancel();
    channel.close();
    if (abortedBySignal) {
      var channelClosed = false;
      try {
        await channel.done.timeout(const Duration(milliseconds: 250));
        channelClosed = true;
      } catch (_) {}
      if (!channelClosed) {
        onAbortedChannelCloseStuck?.call();
      }
    }
    if (completer.isCompleted) {
      return completer.future;
    }
    return _OneShotTransportFailure(
      null,
      HerdrTransportError(
        kind: HerdrTransportErrorKind.disconnectedInFlight,
        message: 'RPC cancelled before completion.',
        isRetryable: !request.isMutating,
        isOutcomeUnknown: request.isMutating,
      ),
    );
  }

  final stderrBuf = StringBuffer();
  final stderrDone = Completer<void>();

  BridgeHandshakeOk? bridgeOk;
  final stderrSub = channel.stderr.listen(
    (chunk) {
      final text = utf8.decode(chunk, allowMalformed: true);
      if (stderrBuf.length < 65536) {
        stderrBuf.write(text);
      }
      if (bridgeOk == null) {
        for (final line in text.split('\n')) {
          final parsed = parseBridgeOkLine(line);
          if (parsed != null) {
            bridgeOk = parsed;
            break;
          }
        }
      }
    },
    onError: (_) {
      if (!stderrDone.isCompleted) stderrDone.complete();
    },
    onDone: () {
      if (!stderrDone.isCompleted) stderrDone.complete();
    },
  );

  var sawResponse = false;

  late final StreamSubscription<String> stdoutSub;
  stdoutSub = NdjsonLineSplitter(isOutcomeUnknown: request.isMutating)
      .bind(channel.stdout)
      .listen(
        (line) {
          if (completer.isCompleted || isStale()) return;

          try {
            final decoded = HerdrProtocolCodec.decodeResponseLine(
              line,
              expectedId: request.id,
              isMutating: request.isMutating,
            );
            sawResponse = true;
            timer?.cancel();
            // Keep stdin open until after reading the response line (§4).
            unawaited(channel.stdin.close());
            channel.close();
            switch (decoded) {
              case HerdrSuccessResponse():
                completer.complete(_OneShotRpcOk(bridgeOk, decoded));
              case HerdrErrorResponse(:final error):
                completer.complete(_OneShotRpcError(bridgeOk, error));
            }
          } on HerdrTransportError catch (e) {
            timer?.cancel();
            channel.close();
            completer.complete(_OneShotTransportFailure(bridgeOk, e));
          }
        },
        onError: (Object err) {
          if (completer.isCompleted) return;
          timer?.cancel();
          channel.close();
          if (err is HerdrTransportError) {
            completer.complete(_OneShotTransportFailure(bridgeOk, err));
          } else {
            completer.complete(
              _OneShotTransportFailure(
                bridgeOk,
                HerdrTransportError(
                  kind: HerdrTransportErrorKind.unexpectedEof,
                  message: 'RPC stdout error: $err',
                  isRetryable: !request.isMutating,
                  isOutcomeUnknown: request.isMutating,
                ),
              ),
            );
          }
        },
        onDone: () async {
          if (completer.isCompleted || sawResponse) return;
          timer?.cancel();
          try {
            await Future.wait([
              channel.done.timeout(const Duration(milliseconds: 250)),
              stderrDone.future.timeout(const Duration(milliseconds: 250)),
            ]);
          } catch (_) {}
          if (completer.isCompleted) return;
          // Discard pre-exec HERDR_BRIDGE_OK if channel closed before emitting a JSON frame (§4).
          final bridgeErr = parseBridgeFailure(
            stderrText: stderrBuf.toString(),
            exitCode: channel.exitCode,
            isOutcomeUnknown: request.isMutating,
          );
          completer.complete(
            _OneShotTransportFailure(
              null,
              bridgeErr ??
                  HerdrTransportError(
                    kind: HerdrTransportErrorKind.unexpectedEof,
                    message:
                        'RPC "${request.method}" channel closed before receiving a response frame.',
                    isRetryable: !request.isMutating,
                    isOutcomeUnknown: request.isMutating,
                  ),
            ),
          );
        },
      );

  // Write the request while keeping channel.stdin open until response/EOF (§4).
  if (!abortedBySignal && !isStale() && !completer.isCompleted) {
    channel.stdin.add(payloadBytes);
  }

  final outcome = await completer.future;
  timer?.cancel();
  await stdoutSub.cancel();
  await stderrSub.cancel();
  if (abortedBySignal) {
    var channelClosed = false;
    try {
      await channel.done.timeout(const Duration(milliseconds: 250));
      channelClosed = true;
    } catch (_) {}
    if (!channelClosed) {
      onAbortedChannelCloseStuck?.call();
    }
  }
  return outcome;
}

enum _RpcCallKind { raw, sessionSnapshot, paneRead }

final class _PendingRpcCall {
  _PendingRpcCall({
    required this.callId,
    required this.connectionGeneration,
    required this.request,
    required this.payloadBytes,
    required this.isMutating,
    this.suppressCoupledRecoveryOnStalledOpen = false,
    this.isPassiveNav = false,
    this.kind = _RpcCallKind.raw,
  });

  final String callId;
  final int connectionGeneration;
  final HerdrRequest request;
  final Uint8List payloadBytes;
  final bool isMutating;
  final bool suppressCoupledRecoveryOnStalledOpen;
  final bool isPassiveNav;
  final _RpcCallKind kind;
  final Completer<void> aborted = Completer<void>();

  String get stalledGuardKey {
    if (request.method == 'pane.read') {
      final paneId = request.params['pane_id'];
      if (paneId is String && paneId.isNotEmpty) {
        return 'pane.read:$paneId';
      }
    }
    return request.method;
  }

  bool dispatched = false;
  bool slotReleased = false;
  bool settled = false;
  Timer? timeoutTimer;
  HerdrSshExecChannel? channel;
}

final class _PaneStreamEntry {
  _PaneStreamEntry({
    required this.streamGeneration,
    required this.connectionGeneration,
  });

  final int streamGeneration;
  final int connectionGeneration;

  bool acknowledged = false;
  bool closed = false;
  Timer? preAckTimer;
  HerdrSshExecChannel? channel;
  StreamSubscription<EventStreamFrame>? frameSub;

  void dispose() {
    preAckTimer?.cancel();
    preAckTimer = null;
    unawaited(frameSub?.cancel());
    frameSub = null;
    channel?.close();
  }
}

/// Isolated `TestConnection` probe actor verifying SSH + TOFU + AUTH-CHECK +
/// bridge + `ping` (`protocol == 22`) + Channel 2 `subscription_started` (§3.1, §7.2).
final class TestConnectionActor {
  TestConnectionActor({
    required this.probeId,
    required this.handshakeId,
    required this.request,
    required this.clientFactory,
    required this.emit,
    this.config = const TransportConfig(),
    TransportClock? now,
  }) : _now = now ?? (() => DateTime.now().toUtc());

  final String probeId;
  final int handshakeId;
  final TestConnectionRequest request;
  MachineProfile get profile => request.profile;
  final HerdrSshClientFactory clientFactory;
  final TransportEmitEvent emit;
  final TransportConfig config;
  final TransportClock _now;

  late final _credentials = _CredentialExchange(emit);
  String? _stagedPassword;
  bool? _stagedRememberPassword;
  String? _stagedKeyPassphrase;
  bool? _stagedRememberKeyPassphrase;

  bool _cancelled = false;
  bool _finished = false;
  int _attemptSeq = 0;
  HerdrSshClient? _client;
  Timer? _connectTimer;
  Duration _remainingConnectBudget = Duration.zero;
  DateTime? _connectTimerStartedAt;
  Completer<VerifyHostKeyReply>? _pendingVerifyReply;
  Completer<RespondHostKey>? _pendingHostKeyDecision;
  bool _latchedSocketClosed = false;
  bool _awaitingHostKey = false;
  bool _awaitingAuthCheck = false;
  bool _authCompletedInBackground = false;
  bool _authSocketDropped = false;
  bool _appPaused = false;
  DateTime? _authCheckStartedAt;
  String? _authCheckUrl;
  Timer? _authCheckVerifyTimer;
  HerdrTransportError? _pendingRejectedBannerError;

  TestConnectionPinStatus _pinStatus = TestConnectionPinStatus.matched;
  int? _stagedExpectedPinVersion;
  String? _stagedExpectedFingerprintSha256;
  String? _verifiedKeyType;
  String? _verifiedFingerprintSha256;
  bool _explicitTofuApproved = false;
  VerifyHostKeyAction? _explicitTofuAction;
  String? _explicitTofuKeyType;
  String? _explicitTofuFingerprint;
  int? _explicitTofuExpectedPinVersion;
  String? _explicitTofuExpectedPinFingerprint;

  void start() {
    if (_cancelled || _finished) return;
    final attemptSeq = ++_attemptSeq;
    _latchedSocketClosed = false;
    _awaitingHostKey = false;
    _awaitingAuthCheck = false;
    _authCompletedInBackground = false;
    _authSocketDropped = false;
    _authCheckStartedAt = null;
    _authCheckUrl = null;
    _authCheckVerifyTimer?.cancel();
    _authCheckVerifyTimer = null;
    _pendingRejectedBannerError = null;
    final oldClient = _client;
    _client = null;
    if (oldClient != null) {
      unawaited(oldClient.close());
    }
    _remainingConnectBudget = config.connectTimeout;
    unawaited(_run(attemptSeq));
  }

  void handleCredentialReply(CredentialReply reply) =>
      _credentials.acceptReply(reply);

  void handleCredentialDecision(CredentialDecision decision) {
    if (!_credentials.matches(decision)) return;
    if (decision is RespondCredential) {
      _credentials.respond(decision);
      return;
    }
    _finishError(
      const HerdrTransportError(
        kind: HerdrTransportErrorKind.credentialCancelled,
        message: 'SSH credential entry cancelled.',
        isRetryable: false,
      ),
    );
  }

  void handleVerifyHostKeyReply(VerifyHostKeyReply reply) {
    if (reply.handshakeId != handshakeId) return;
    final c = _pendingVerifyReply;
    if (c != null && !c.isCompleted) c.complete(reply);
  }

  void handleRespondHostKey(RespondHostKey command) {
    if (command.handshakeId != handshakeId) return;
    final c = _pendingHostKeyDecision;
    if (c != null && !c.isCompleted) c.complete(command);
  }

  void handleCancel() {
    if (_finished) return;
    _cancelled = true;
    _finishError(
      const HerdrTransportError(
        kind: HerdrTransportErrorKind.disconnectedInFlight,
        message: 'Connection test cancelled.',
        isRetryable: false,
      ),
    );
  }

  void handleResumeAuthCheck() {
    if (_finished || _cancelled || !_awaitingAuthCheck) return;
    final startedAt = _authCheckStartedAt;
    if (startedAt != null &&
        _now().toUtc().difference(startedAt) > config.authCheckMaxAge) {
      _finishError(
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.authCheckExpired,
          message: 'Tailscale SSH browser check expired after 5 minutes.',
          isRetryable: false,
        ),
      );
      return;
    }
    if (_authCompletedInBackground) {
      _authCompletedInBackground = false;
      final c = _client;
      if (c != null && !c.isClosed) {
        unawaited(_verifyAfterAuth(c));
      } else {
        start();
      }
      return;
    }
    if (_authSocketDropped || _client == null || _client!.isClosed) {
      _awaitingAuthCheck = false;
      emit(
        TestConnectionSubStageChanged(
          probeId: probeId,
          handshakeId: handshakeId,
          subStage: ConnectionSubStage.sshHandshake,
        ),
      );
      start();
      return;
    }

    emit(
      TestConnectionSubStageChanged(
        probeId: probeId,
        handshakeId: handshakeId,
        subStage: ConnectionSubStage.sshHandshake,
      ),
    );
    _authCheckVerifyTimer?.cancel();
    _authCheckVerifyTimer = Timer(config.authCheckVerifyTimeout, () {
      if (_finished || _cancelled || !_awaitingAuthCheck) return;
      emit(
        AuthCheckRequired(
          correlationId: probeId,
          handshakeId: handshakeId,
          authUrl: _authCheckUrl ?? '',
          startedAt: startedAt ?? _now().toUtc(),
          stillPendingHint: true,
        ),
      );
    });
  }

  void handleAppLifecycle(TransportAppLifecycle lifecycle) {
    if (_finished || _cancelled) return;
    switch (lifecycle) {
      case TransportAppLifecycle.paused:
      case TransportAppLifecycle.detached:
        _appPaused = true;
      case TransportAppLifecycle.resumed:
        _appPaused = false;
        if (_awaitingAuthCheck) {
          final startedAt = _authCheckStartedAt;
          if (startedAt != null &&
              _now().toUtc().difference(startedAt) > config.authCheckMaxAge) {
            _finishError(
              const HerdrTransportError(
                kind: HerdrTransportErrorKind.authCheckExpired,
                message: 'Tailscale SSH browser check expired after 5 minutes.',
                isRetryable: false,
              ),
            );
            return;
          }
          if (_authCompletedInBackground) {
            _authCompletedInBackground = false;
            final c = _client;
            if (c != null && !c.isClosed) {
              unawaited(_verifyAfterAuth(c));
              return;
            }
          }
          if (_authSocketDropped || _client == null || _client!.isClosed) {
            _awaitingAuthCheck = false;
            emit(
              TestConnectionSubStageChanged(
                probeId: probeId,
                handshakeId: handshakeId,
                subStage: ConnectionSubStage.sshHandshake,
              ),
            );
            start();
          }
        }
    }
  }

  Future<void> _run(int attemptSeq) async {
    bool isStale() => _cancelled || _finished || attemptSeq != _attemptSeq;
    _startTimer();
    var hostKeyVerifyDone = false;
    _pendingRejectedBannerError = null;
    HerdrSshClient? client;
    CredentialReply? passwordReply;

    Future<CredentialReply?> lookUp(String? retryError) => _credentials.lookUp(
      correlationId: probeId,
      handshakeId: handshakeId,
      profile: profile,
      retryErrorMessage: retryError,
    );

    Future<RespondCredential?> prompt(CredentialReply reply) async {
      _pauseTimer();
      final response = await _credentials.prompt(reply, profile, (_) {});
      if (!isStale() && response != null) _resumeTimer();
      return response;
    }

    void reject(CredentialReply reply) {
      emit(
        CredentialRejected(
          profile: profile,
          machineCredentialRevision: reply.machineCredentialRevision,
          keyCredentialRevision: reply.keyCredentialRevision,
        ),
      );
    }

    Future<String?>? passwordForAttempt;
    Future<String?> resolvePassword() async {
      final override = request.overridePassword;
      if (override != null && override.isNotEmpty) {
        _stagedPassword = override;
        _stagedRememberPassword = profile.rememberPassword;
        return override;
      }
      try {
        final reply = await lookUp(null);
        if (isStale() || reply == null) return null;
        passwordReply = reply;
        if (!reply.needsPrompt) return reply.password;
        final answer = await prompt(reply);
        if (isStale() || answer == null) return null;
        _stagedPassword = answer.secret;
        _stagedRememberPassword = reply.allowRemember && answer.remember;
        return answer.secret;
      } on HerdrTransportError catch (error) {
        if (!isStale()) _finishError(error);
        return null;
      }
    }

    try {
      List<SSHKeyPair>? identities;
      if (profile.authMode == AuthMode.privateKey) {
        final unlocked = await _unlockKey(
          lookUp: lookUp,
          prompt: prompt,
          reject: reject,
          isStale: isStale,
          overridePassphrase: request.overrideKeyPassphrase,
          retryCachedPassphrase: false,
        );
        if (isStale() || unlocked == null) return;
        identities = unlocked.identities;
        if (unlocked.submitted case final credential?) {
          _stagedKeyPassphrase = credential.decision.secret;
          _stagedRememberKeyPassphrase =
              credential.reply.allowRemember && credential.decision.remember;
        } else if (request.overrideKeyPassphrase case final override?
            when override.isNotEmpty) {
          _stagedKeyPassphrase = override;
        }
      }
      client = await clientFactory.connect(
        authMode: profile.authMode,
        identities: identities,
        requestPassword: () {
          if (!hostKeyVerifyDone || isStale()) return null;
          return passwordForAttempt ??= resolvePassword();
        },
        host: profile.host,
        port: profile.port,
        username: profile.username,
        tcpTimeout: _remainingConnectBudget,
        onVerifyHostKey: (keyType, fingerprintBytes) async {
          if (isStale()) return false;
          _pauseTimer();
          final String fp;
          try {
            fp = validateFingerprintSha256(
              utf8.decode(fingerprintBytes, allowMalformed: false),
            );
          } catch (_) {
            if (!isStale()) {
              _finishError(
                const HerdrTransportError(
                  kind: HerdrTransportErrorKind.sshError,
                  message: 'Server presented a malformed host key fingerprint.',
                  isRetryable: false,
                ),
              );
            }
            return false;
          }

          final verifyCompleter = Completer<VerifyHostKeyReply>();
          _pendingVerifyReply = verifyCompleter;
          emit(
            HostKeyPresented(
              correlationId: probeId,
              handshakeId: handshakeId,
              hostPortKey: profile.hostPortKey,
              keyType: keyType,
              fingerprintSha256: fp,
            ),
          );
          final reply = await verifyCompleter.future;
          if (isStale()) return false;

          switch (reply.action) {
            case VerifyHostKeyAction.allow:
              _pinStatus = TestConnectionPinStatus.matched;
              _verifiedKeyType = keyType;
              _verifiedFingerprintSha256 = fp;
              hostKeyVerifyDone = true;
              _resumeTimer();
              return true;
            case VerifyHostKeyAction.rejectError:
              _finishError(
                reply.rejectionError ??
                    const HerdrTransportError(
                      kind: HerdrTransportErrorKind.knownHostStoreCorrupt,
                      message: 'Known-host verification failed.',
                      isRetryable: false,
                    ),
              );
              return false;
            case VerifyHostKeyAction.challengeFirstUse:
            case VerifyHostKeyAction.challengeMismatch:
              final isMismatch =
                  reply.action == VerifyHostKeyAction.challengeMismatch;
              final matchesExplicitApproval =
                  _explicitTofuApproved &&
                  _explicitTofuAction == reply.action &&
                  _explicitTofuKeyType == keyType &&
                  _explicitTofuFingerprint == fp &&
                  _explicitTofuExpectedPinVersion ==
                      reply.existingPin?.version &&
                  _explicitTofuExpectedPinFingerprint ==
                      reply.existingPin?.fingerprintSha256;
              if (matchesExplicitApproval) {
                _pinStatus = isMismatch
                    ? TestConnectionPinStatus.stagedReplacement
                    : TestConnectionPinStatus.stagedFirstUse;
                _stagedExpectedPinVersion = isMismatch
                    ? reply.existingPin?.version
                    : null;
                _stagedExpectedFingerprintSha256 = isMismatch
                    ? reply.existingPin?.fingerprintSha256
                    : null;
                _verifiedKeyType = keyType;
                _verifiedFingerprintSha256 = fp;
                hostKeyVerifyDone = true;
                _resumeTimer();
                return true;
              }
              final decisionCompleter = Completer<RespondHostKey>();
              _pendingHostKeyDecision = decisionCompleter;
              _awaitingHostKey = true;
              _latchedSocketClosed = false;
              emit(
                HostKeyChallenge(
                  correlationId: probeId,
                  handshakeId: handshakeId,
                  hostPortKey: profile.hostPortKey,
                  keyType: keyType,
                  fingerprintSha256: fp,
                  isMismatch: isMismatch,
                  previousPin: reply.existingPin,
                  isProbe: true,
                ),
              );
              final decision = await decisionCompleter.future;
              _awaitingHostKey = false;
              if (isStale()) return false;
              if (!decision.trust) {
                _finishError(
                  HerdrTransportError(
                    kind: isMismatch
                        ? HerdrTransportErrorKind.hostKeyMismatch
                        : HerdrTransportErrorKind.hostKeyRejected,
                    message: isMismatch
                        ? 'Host key did not match trusted pin.'
                        : 'Untrusted host key rejected by user.',
                    isRetryable: false,
                  ),
                );
                return false;
              }
              _pinStatus = isMismatch
                  ? TestConnectionPinStatus.stagedReplacement
                  : TestConnectionPinStatus.stagedFirstUse;
              _stagedExpectedPinVersion = isMismatch
                  ? reply.existingPin?.version
                  : null;
              _stagedExpectedFingerprintSha256 = isMismatch
                  ? reply.existingPin?.fingerprintSha256
                  : null;
              _verifiedKeyType = keyType;
              _verifiedFingerprintSha256 = fp;
              _explicitTofuApproved = true;
              _explicitTofuAction = reply.action;
              _explicitTofuKeyType = keyType;
              _explicitTofuFingerprint = fp;
              _explicitTofuExpectedPinVersion = reply.existingPin?.version;
              _explicitTofuExpectedPinFingerprint =
                  reply.existingPin?.fingerprintSha256;
              if (_latchedSocketClosed) {
                scheduleMicrotask(() {
                  if (!isStale()) start();
                });
                return false;
              }
              hostKeyVerifyDone = true;
              _resumeTimer();
              return true;
          }
        },
        onUserauthBanner: (banner) {
          if (isStale() || profile.authMode != AuthMode.tailscaleSsh) return;
          final res = inspectUserauthBanner(banner);
          switch (res) {
            case AuthCheckBannerIgnored():
              return;
            case AuthCheckBannerRejected(:final error):
              _pendingRejectedBannerError ??= error;
              return;
            case AuthCheckBannerValid(:final authUrl):
              _pendingRejectedBannerError = null;
              _pauseTimer();
              _awaitingAuthCheck = true;
              _authCheckUrl = authUrl;
              _authCheckStartedAt ??= _now().toUtc();
              emit(
                AuthCheckRequired(
                  correlationId: probeId,
                  handshakeId: handshakeId,
                  authUrl: authUrl,
                  startedAt: _authCheckStartedAt!,
                ),
              );
          }
        },
      );
      if (isStale()) {
        unawaited(client.close());
        return;
      }
      _client = client;
      unawaited(
        client.done.then(
          (_) {
            if (isStale()) return;
            if (_awaitingHostKey) _latchedSocketClosed = true;
            if (_awaitingAuthCheck) _authSocketDropped = true;
          },
          onError: (_) {
            if (isStale()) return;
            if (_awaitingHostKey) _latchedSocketClosed = true;
            if (_awaitingAuthCheck) _authSocketDropped = true;
          },
        ),
      );

      await client.authenticated;
      if (isStale()) {
        unawaited(client.close());
        return;
      }
      _pendingRejectedBannerError = null;
      _authCheckVerifyTimer?.cancel();
      _authCheckVerifyTimer = null;
      _pauseTimer();

      if (_awaitingAuthCheck) {
        final startedAt = _authCheckStartedAt;
        if (startedAt != null &&
            _now().toUtc().difference(startedAt) > config.authCheckMaxAge) {
          _finishError(
            const HerdrTransportError(
              kind: HerdrTransportErrorKind.authCheckExpired,
              message: 'Tailscale SSH browser check expired after 5 minutes.',
              isRetryable: false,
            ),
          );
          return;
        }
        if (_appPaused) {
          _authCompletedInBackground = true;
          return;
        }
      }

      await _verifyAfterAuth(client);
    } catch (e) {
      if (isStale()) return;
      if (e is _KeyUnlockFailure) {
        _finishError(e.error);
        return;
      }
      final classicFailure = classifyClassicAuthFailure(
        profile.authMode,
        client,
        e,
      );
      if (classicFailure != null) {
        if (profile.authMode == AuthMode.password &&
            passwordReply != null &&
            !passwordReply!.needsPrompt) {
          reject(passwordReply!);
        }
        _finishError(classicFailure);
        return;
      }
      _authCheckVerifyTimer?.cancel();
      _authCheckVerifyTimer = null;
      if (_pendingRejectedBannerError != null) {
        final err = _pendingRejectedBannerError!;
        _pendingRejectedBannerError = null;
        _finishError(err);
        return;
      }
      if (_awaitingHostKey) {
        _latchedSocketClosed = true;
        return;
      }
      if (_awaitingAuthCheck && _appPaused) {
        _authSocketDropped = true;
        return;
      }
      _finishError(
        e is HerdrTransportError
            ? e
            : _classicHandshakeError(profile.authMode, e) ??
                  (isDartssh2AuthFailError(e) ||
                          (isDartssh2AuthAbortError(e) && hostKeyVerifyDone)
                      ? const HerdrTransportError(
                          kind: HerdrTransportErrorKind.authDenied,
                          message: 'Tailscale SSH authentication failed. Run `tailscale up --ssh` on host and verify tailnet ACLs.',
                          isRetryable: false,
                        )
                      : HerdrTransportError(
                          kind: isNetworkSocketError(e)
                              ? HerdrTransportErrorKind.networkError
                              : HerdrTransportErrorKind.sshError,
                          message:
                              'Connection test failed: ${redactAuthCheckUrls('$e')}',
                          isRetryable: true,
                        )),
      );
    }
  }

  Future<void> _verifyAfterAuth(HerdrSshClient client) async {
    if (_cancelled || _finished) return;
    try {
      final bridgeCmd = buildSocketBridgeCommand(
        sessionName: profile.sessionName,
        customSocketPath: profile.customSocketPath,
      );
      final reqIds = HerdrRequestIdGenerator();

      // 1. Ping protocol == 22
      emit(
        TestConnectionSubStageChanged(
          probeId: probeId,
          handshakeId: handshakeId,
          subStage: ConnectionSubStage.protocolPing,
        ),
      );
      final pingReq = HerdrRequest.ping(id: reqIds.next());
      final pingBytes = HerdrProtocolCodec.encodeRequestBytes(pingReq);
      final sw = Stopwatch()..start();
      final pingOutcome = await _runOneShotBridgeRpc(
        client: client,
        bridgeCmd: bridgeCmd,
        request: pingReq,
        payloadBytes: pingBytes,
        timeout: config.defaultRpcTimeout,
        isStale: () => _cancelled || _finished,
      );
      sw.stop();
      if (_cancelled || _finished) return;

      final pingResp = switch (pingOutcome) {
        _OneShotRpcOk(:final response) => response,
        _OneShotRpcError(:final error) => throw HerdrTransportError(
          kind: HerdrTransportErrorKind.invalidFrame,
          message: 'Ping failed: ${error.code}: ${error.message}',
          isRetryable: false,
        ),
        _OneShotTransportFailure(:final error) => throw error,
      };
      final pong = PingResult.fromJson(pingResp.result);
      pong.assertSupportedProtocol();

      // 2. Verify Channel 2 `events.subscribe` `subscription_started`
      emit(
        TestConnectionSubStageChanged(
          probeId: probeId,
          handshakeId: handshakeId,
          subStage: ConnectionSubStage.eventSubscription,
        ),
      );
      final subId = reqIds.next();
      final subReq = HerdrRequest.subscribe(
        id: subId,
        subscriptions: HerdrSubscription.allGlobal,
      );
      final subBytes = HerdrProtocolCodec.encodeRequestBytes(subReq);

      final subCompleter = Completer<BridgeHandshakeOk?>();
      final preAckTimer = Timer(config.subscriptionPreAckTimeout, () {
        if (!subCompleter.isCompleted) {
          subCompleter.completeError(
            const HerdrTransportError(
              kind: HerdrTransportErrorKind.timeout,
              message: 'Timed out waiting for Channel 2 subscription_started.',
              isRetryable: true,
            ),
          );
        }
      });

      final execFuture = client.execute(bridgeCmd);
      final HerdrSshExecChannel subChannel;
      try {
        subChannel = await Future.any([
          execFuture,
          subCompleter.future.then<HerdrSshExecChannel>(
            (_) => throw StateError('timed out'),
          ),
        ]);
      } catch (e) {
        unawaited(execFuture.then((c) => c.close(), onError: (_) {}));
        preAckTimer.cancel();
        rethrow;
      }
      if (_cancelled || _finished) {
        preAckTimer.cancel();
        subChannel.close();
        return;
      }

      final stderrBuf = StringBuffer();
      final stderrDone = Completer<void>();
      BridgeHandshakeOk? subBridgeOk;
      subChannel.stderr.listen(
        (c) {
          final text = utf8.decode(c, allowMalformed: true);
          if (stderrBuf.length < 65536) {
            stderrBuf.write(text);
          }
          if (subBridgeOk == null) {
            for (final line in text.split('\n')) {
              final parsed = parseBridgeOkLine(line);
              if (parsed != null) {
                subBridgeOk = parsed;
                break;
              }
            }
          }
        },
        onError: (_) {
          if (!stderrDone.isCompleted) stderrDone.complete();
        },
        onDone: () {
          if (!stderrDone.isCompleted) stderrDone.complete();
        },
      );

      final decoder = EventStreamDecoder(expectedRequestId: subId);
      final subStdout = const NdjsonLineSplitter()
          .bind(subChannel.stdout)
          .listen(
            (line) {
              if (subCompleter.isCompleted || _cancelled || _finished) return;
              try {
                final frame = decoder.decodeLine(line);
                if (frame is EventStreamStartedFrame) {
                  preAckTimer.cancel();
                  subCompleter.complete(subBridgeOk);
                }
              } on HerdrRpcError catch (e) {
                preAckTimer.cancel();
                subCompleter.completeError(
                  HerdrTransportError(
                    kind: HerdrTransportErrorKind.subscriptionRejected,
                    message:
                        'Server rejected events.subscribe: ${e.code}: ${e.message}',
                    isRetryable: false,
                  ),
                );
              } on HerdrTransportError catch (e) {
                preAckTimer.cancel();
                subCompleter.completeError(e);
              }
            },
            onError: (Object e) {
              if (!subCompleter.isCompleted) {
                preAckTimer.cancel();
                subCompleter.completeError(e);
              }
            },
            onDone: () async {
              if (subCompleter.isCompleted) return;
              preAckTimer.cancel();
              try {
                await Future.wait([
                  subChannel.done.timeout(const Duration(milliseconds: 250)),
                  stderrDone.future.timeout(const Duration(milliseconds: 250)),
                ]);
              } catch (_) {}
              if (!subCompleter.isCompleted) {
                final bridgeErr = parseBridgeFailure(
                  stderrText: stderrBuf.toString(),
                  exitCode: subChannel.exitCode,
                );
                subCompleter.completeError(
                  bridgeErr ??
                      const HerdrTransportError(
                        kind: HerdrTransportErrorKind.unexpectedEof,
                        message: 'Channel 2 closed before subscription_started acknowledgement.',
                        isRetryable: true,
                      ),
                );
              }
            },
          );

      subChannel.stdin.add(subBytes);
      final verifiedSubBridge = await subCompleter.future;
      preAckTimer.cancel();
      await subStdout.cancel();
      subChannel.close();
      if (_cancelled || _finished) return;

      final bridge =
          pingOutcome.bridgeOk ??
          verifiedSubBridge ??
          const BridgeHandshakeOk(
            tool: BridgeTool.python3,
            socketPath: 'herdr.sock',
          );

      _finishSuccess(
        TestConnectionResult(
          probeId: probeId,
          handshakeId: handshakeId,
          serverVersion: pong.version,
          protocolVersion: pong.protocol,
          capabilities: pong.capabilities,
          pingRtt: sw.elapsed,
          bridgeTool: bridge.tool,
          resolvedSocketPath: bridge.socketPath,
          hostPortKey: profile.hostPortKey,
          keyType: _verifiedKeyType ?? 'unknown',
          fingerprintSha256: _verifiedFingerprintSha256 ?? '',
          pinStatus: _pinStatus,
          stagedExpectedPinVersion: _stagedExpectedPinVersion,
          stagedExpectedFingerprintSha256: _stagedExpectedFingerprintSha256,
          stagedPassword: _stagedPassword,
          stagedRememberPassword: _stagedRememberPassword,
          stagedKeyPassphrase: _stagedKeyPassphrase,
          stagedRememberKeyPassphrase: _stagedRememberKeyPassphrase,
        ),
      );
    } on HerdrTransportError catch (e) {
      if (!_cancelled && !_finished) {
        _finishError(e);
      }
    } catch (e) {
      if (!_cancelled && !_finished) {
        _finishError(
          HerdrTransportError(
            kind: HerdrTransportErrorKind.sshError,
            message:
                'Connection test verification failed: ${redactAuthCheckUrls('$e')}',
            isRetryable: true,
          ),
        );
      }
    }
  }

  void _startTimer() {
    _connectTimer?.cancel();
    _connectTimerStartedAt = _now();
    _connectTimer = Timer(_remainingConnectBudget, () {
      if (!_cancelled && !_finished) {
        final rejected = _pendingRejectedBannerError;
        if (rejected != null) {
          _pendingRejectedBannerError = null;
          _finishError(rejected);
          return;
        }
        _finishError(
          const HerdrTransportError(
            kind: HerdrTransportErrorKind.timeout,
            message: 'Connection test timed out after 15s.',
            isRetryable: true,
          ),
        );
      }
    });
  }

  void _pauseTimer() {
    _connectTimer?.cancel();
    _connectTimer = null;
    final started = _connectTimerStartedAt;
    if (started != null) {
      _remainingConnectBudget -= _now().difference(started);
      if (_remainingConnectBudget < Duration.zero) {
        _remainingConnectBudget = Duration.zero;
      }
      _connectTimerStartedAt = null;
    }
  }

  void _resumeTimer() {
    if (_remainingConnectBudget <= Duration.zero) {
      final rejected = _pendingRejectedBannerError;
      if (rejected != null) {
        _pendingRejectedBannerError = null;
        _finishError(rejected);
        return;
      }
      _finishError(
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.timeout,
          message: 'Connection test timed out.',
          isRetryable: true,
        ),
      );
      return;
    }
    _startTimer();
  }

  void _finishSuccess(TestConnectionResult result) {
    if (_finished) return;
    _finished = true;
    _cleanup();
    emit(
      TestConnectionCompleted(
        probeId: probeId,
        handshakeId: handshakeId,
        result: result,
      ),
    );
  }

  void _finishError(HerdrTransportError error) {
    if (_finished) return;
    _finished = true;
    _cleanup();
    emit(
      TestConnectionCompleted(
        probeId: probeId,
        handshakeId: handshakeId,
        error: error,
      ),
    );
  }

  void _cleanup() {
    _credentials.retire();
    _stagedPassword = null;
    _stagedRememberPassword = null;
    _stagedKeyPassphrase = null;
    _stagedRememberKeyPassphrase = null;
    _connectTimer?.cancel();
    _connectTimer = null;
    _authCheckVerifyTimer?.cancel();
    _authCheckVerifyTimer = null;
    if (_pendingVerifyReply != null && !_pendingVerifyReply!.isCompleted) {
      _pendingVerifyReply!.complete(
        const VerifyHostKeyReply(
          correlationId: '',
          handshakeId: -1,
          action: VerifyHostKeyAction.rejectError,
        ),
      );
    }
    if (_pendingHostKeyDecision != null &&
        !_pendingHostKeyDecision!.isCompleted) {
      _pendingHostKeyDecision!.complete(
        const RespondHostKey(correlationId: '', handshakeId: -1, trust: false),
      );
    }
    final client = _client;
    _client = null;
    if (client != null) {
      unawaited(client.close());
    }
  }
}
