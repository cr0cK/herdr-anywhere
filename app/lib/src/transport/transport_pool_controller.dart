/// UI-Isolate transport pool controller owning [KnownHostStore], challenge
/// coordination, RPC futures, pane stream handles, and lifecycle routing.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/session_credential_cache.dart';

import 'credential_store.dart';
import 'known_host_store.dart';
import 'machine_store.dart';
import 'machine_transport_actor.dart';
import 'transport_isolate.dart';
import 'transport_messages.dart';

/// Handle returned by [TransportPoolController.startTestConnection] allowing
/// the UI to await the result or cancel an in-flight probe (including held
/// `AUTH-CHECK` handshakes).
final class TestConnectionHandle {
  const TestConnectionHandle({
    required this.probeId,
    required this.handshakeId,
    required this.future,
    required this.cancel,
    required this.credentialBridge,
  });

  final String probeId;
  final int handshakeId;
  final Future<TestConnectionResult> future;
  final void Function() cancel;
  final ProbeModalBridge credentialBridge;
}

/// Routes credential prompts for one unsaved connection probe.
final class ProbeModalBridge {
  const ProbeModalBridge._(this.probeId, this.handshakeId, this._pool);

  final String probeId;
  final int handshakeId;
  final TransportPoolController _pool;

  CredentialChallenge? get currentChallenge =>
      _pool._activeCredentialChallenges[probeId];

  Stream<CredentialChallenge> get challenges =>
      _pool.credentialChallenges.where(
        (challenge) =>
            challenge.correlationId == probeId &&
            challenge.handshakeId == handshakeId,
      );

  void respond(int requestId, String secret, {bool remember = false}) {
    _pool.respondCredential(
      correlationId: probeId,
      handshakeId: handshakeId,
      requestId: requestId,
      secret: secret,
      remember: remember,
    );
  }

  void cancel(int requestId) {
    _pool.cancelCredential(
      correlationId: probeId,
      handshakeId: handshakeId,
      requestId: requestId,
    );
  }
}

/// Handle returned by [TransportPoolController.openPaneSubscription].
final class PaneSubscriptionHandle {
  const PaneSubscriptionHandle({
    required this.machineId,
    required this.connectionGeneration,
    required this.streamGeneration,
    required this.events,
    required this.close,
  });

  final String machineId;
  final int connectionGeneration;
  final int streamGeneration;
  final Stream<PaneSubscriptionEvent> events;
  final void Function() close;
}

/// Coordinates all machine transport sessions from the UI Isolate while
/// delegating socket I/O, KEX, keepalives, and NDJSON parsing to
/// [TransportIsolateGateway].
final class TransportPoolController {
  TransportPoolController({
    required this.knownHostStore,
    required this._gateway,
    this.machineRepository,
    this.credentialRepository,
    this.keyRepository,
    SessionCredentialCache? sessionCredentialCache,
    AsyncStoreMutex? storeLock,
    this._onMachineConnected,
    this._onLastConnectedAtError,
  }) : _storeLock = storeLock ?? AsyncStoreMutex(),
       sessionCredentialCache =
           sessionCredentialCache ?? SessionCredentialCache() {
    _gatewaySub = _gateway.events.listen(
      _handleIsolateEvent,
      onError: _handleIsolateError,
      onDone: _handleIsolateDone,
    );
  }

  /// Creates a production [TransportPoolController] backed by a spawned
  /// background `TransportIsolate`.
  static Future<TransportPoolController> create({
    required KnownHostStore knownHostStore,
    MachineRepository? machineRepository,
    TransportCredentialRepository? credentialRepository,
    TransportKeyRepository? keyRepository,
    SessionCredentialCache? sessionCredentialCache,
    AsyncStoreMutex? storeLock,
    TransportConfig config = const TransportConfig(),
    void Function(String machineId, DateTime connectedAt)? onMachineConnected,
    void Function(String machineId, Object error)? onLastConnectedAtError,
  }) async {
    final isolate = await TransportIsolate.start(config: config);
    return TransportPoolController(
      knownHostStore: knownHostStore,
      gateway: isolate,
      machineRepository: machineRepository,
      credentialRepository: credentialRepository,
      keyRepository: keyRepository,
      sessionCredentialCache: sessionCredentialCache,
      storeLock: storeLock,
      onMachineConnected: onMachineConnected,
      onLastConnectedAtError: onLastConnectedAtError,
    );
  }

  final KnownHostStore knownHostStore;
  final MachineRepository? machineRepository;
  final TransportCredentialRepository? credentialRepository;
  final TransportKeyRepository? keyRepository;
  final TransportIsolateGateway _gateway;
  final AsyncStoreMutex _storeLock;
  final void Function(String machineId, DateTime connectedAt)?
  _onMachineConnected;
  final void Function(String machineId, Object error)? _onLastConnectedAtError;

  late final StreamSubscription<TransportEvent> _gatewaySub;
  bool _disposed = false;
  bool _isolateTerminated = false;

  bool get isActive =>
      !_disposed && !_isolateTerminated && !_gateway.isTerminated;
  AsyncStoreMutex get storeLock => _storeLock;

  final SessionCredentialCache sessionCredentialCache;
  final _machineCredentialRevision = <String, int>{};
  final _keyCredentialRevision = <String, int>{};
  int _machineCredentialEpoch = 0;
  int _keyCredentialEpoch = 0;

  // Epochs also invalidate requests for IDs that never had an individual bump.
  int machineCredentialRevision(String machineId) =>
      _machineCredentialEpoch + (_machineCredentialRevision[machineId] ?? 0);

  int keyCredentialRevision(String keyId) =>
      _keyCredentialEpoch + (_keyCredentialRevision[keyId] ?? 0);

  void bumpMachineCredentialRevision(String machineId) {
    _machineCredentialRevision.update(
      machineId,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
  }

  void bumpKeyCredentialRevision(String keyId) {
    _keyCredentialRevision.update(
      keyId,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
  }

  void invalidateMachineCredentials() {
    _machineCredentialEpoch++;
    sessionCredentialCache.clearMachinePasswords();
  }

  void invalidateKeyCredentials() {
    _keyCredentialEpoch++;
    sessionCredentialCache.clearKeyPassphrases();
  }

  int _callSeq = 0;
  int _streamSeq = 0;
  int _probeSeq = 0;
  int _credentialRequestSeq = 0;

  final _activeCredentialChallenges = <String, CredentialChallenge>{};
  final _pendingCredentialLookups = <String, CredentialRequested>{};
  final _probeRequests = <String, TestConnectionRequest>{};
  final _retiredCredentialGenerations = <String, int>{};
  final _credentialChallengeController =
      StreamController<CredentialChallenge>.broadcast();
  final _credentialCommitController = StreamController<void>.broadcast();

  Stream<CredentialChallenge> get credentialChallenges =>
      _credentialChallengeController.stream;
  Stream<void> get credentialCommits => _credentialCommitController.stream;

  Future<void> clearSessionSecrets() => _storeLock.run(() async {
    invalidateMachineCredentials();
    invalidateKeyCredentials();
  });

  void respondCredential({
    required String correlationId,
    required int handshakeId,
    required int requestId,
    required String secret,
    bool remember = false,
  }) {
    if (secret.isEmpty) return;
    _decideCredential(
      RespondCredential(
        correlationId: correlationId,
        handshakeId: handshakeId,
        requestId: requestId,
        secret: secret,
        remember: remember,
      ),
    );
  }

  void cancelCredential({
    required String correlationId,
    required int handshakeId,
    required int requestId,
  }) => _decideCredential(
    CancelCredential(
      correlationId: correlationId,
      handshakeId: handshakeId,
      requestId: requestId,
    ),
  );

  void _decideCredential(CredentialDecision decision) {
    if (!isActive) return;
    final challenge = _activeCredentialChallenges[decision.correlationId];
    if (challenge == null || !challenge.matches(decision)) return;
    _activeCredentialChallenges.remove(decision.correlationId);
    _gateway.send(decision);
  }

  final Map<String, MachineTransportState> _states = {};
  final Map<String, HostKeyChallenge> _activeChallenges = {};
  final Map<String, int> _lastMismatchHandshakeIds = {};
  final Map<String, int> _challengeEpochs = {};
  final Map<String, ({String hostPortKey, int handshakeId})>
  _pendingVerifications = {};
  Future<void> _lastConnectedWriteChain = Future<void>.value();
  final Map<String, _PendingRpcEntry> _pendingRpcs = {};
  final Map<String, Completer<SessionSnapshot>> _pendingSnapshots = {};
  final Map<String, Completer<PaneReadResult>> _pendingPaneReads = {};
  final Map<String, Completer<CompleteSessionSyncResult>> _pendingSyncs = {};
  final Map<String, Completer<int>> _pendingPaneOpens = {};
  final Map<int, StreamController<PaneSubscriptionEvent>>
  _paneStreamControllers = {};
  final Map<String, Completer<TestConnectionResult>> _pendingProbes = {};
  final Map<String, int> _activeProbeHandshakes = {};
  final Set<String> _knownProbeIds = {};

  final StreamController<MachineTransportState> _stateController =
      StreamController<MachineTransportState>.broadcast();
  final StreamController<EventReceived> _eventController =
      StreamController<EventReceived>.broadcast();
  final StreamController<SessionSyncBoundary> _syncBoundaryController =
      StreamController<SessionSyncBoundary>.broadcast();
  final StreamController<HostKeyChallenge> _challengeController =
      StreamController<HostKeyChallenge>.broadcast();
  final StreamController<AuthCheckRequired> _authCheckController =
      StreamController<AuthCheckRequired>.broadcast();
  final StreamController<PaneSubscriptionEvent> _paneEventController =
      StreamController<PaneSubscriptionEvent>.broadcast();
  final StreamController<TestConnectionSubStageChanged>
  _probeSubStageController =
      StreamController<TestConnectionSubStageChanged>.broadcast();

  Map<String, MachineTransportState> get states =>
      Map<String, MachineTransportState>.unmodifiable(_states);

  MachineTransportState stateFor(String machineId) =>
      _states[machineId] ?? MachineTransportState(machineId: machineId);

  /// Returns the last mismatch `handshakeId` retained for [machineId] when
  /// `phase == ConnectionPhase.error` with `hostKeyMismatch`, or `null`.
  int? lastMismatchHandshakeIdFor(String machineId) =>
      _lastMismatchHandshakeIds[machineId];

  Stream<MachineTransportState> get stateChanges => _stateController.stream;
  Stream<EventReceived> get events => _eventController.stream;
  Stream<SessionSyncBoundary> get syncBoundaries =>
      _syncBoundaryController.stream;
  Stream<HostKeyChallenge> get hostKeyChallenges => _challengeController.stream;
  Stream<AuthCheckRequired> get authCheckChallenges =>
      _authCheckController.stream;
  Stream<PaneSubscriptionEvent> get paneSubscriptionEvents =>
      _paneEventController.stream;
  Stream<TestConnectionSubStageChanged> get probeSubStages =>
      _probeSubStageController.stream;

  void connectMachine(
    MachineProfile profile, {
    bool bufferUntilSyncComplete = true,
    bool isAutoConnect = false,
  }) {
    _assertHealthy();
    final current = _states[profile.id];
    if (current == null ||
        current.phase == ConnectionPhase.disconnected ||
        current.phase == ConnectionPhase.error) {
      _retireChallengesForMachine(profile.id);
    }
    _states.putIfAbsent(
      profile.id,
      () => MachineTransportState(machineId: profile.id),
    );
    _gateway.send(
      ConnectMachine(
        profile: profile,
        bufferUntilSyncComplete: bufferUntilSyncComplete,
        isAutoConnect: isAutoConnect,
      ),
    );
  }

  /// Launches all `autoConnect == true` profiles in parallel on app launch (§3.4).
  void connectAutoMachines(
    Iterable<MachineProfile> profiles, {
    bool bufferUntilSyncComplete = true,
  }) {
    _assertHealthy();
    for (final profile in profiles) {
      if (profile.autoConnect) {
        connectMachine(
          profile,
          bufferUntilSyncComplete: bufferUntilSyncComplete,
          isAutoConnect: true,
        );
      }
    }
  }

  void disconnectMachine(String machineId) {
    _assertHealthy();
    _retireChallengesForMachine(machineId);
    _gateway.send(DisconnectMachine(machineId: machineId));
  }

  void retryMachine(
    String machineId, {
    MachineProfile? profile,
    bool? bufferUntilSyncComplete,
    bool bypassStoredPassphrase = false,
  }) {
    _assertHealthy();
    _retireChallengesForMachine(machineId);
    _gateway.send(
      RetryMachine(
        machineId: machineId,
        profile: profile,
        bufferUntilSyncComplete: bufferUntilSyncComplete,
        bypassStoredPassphrase: bypassStoredPassphrase,
      ),
    );
  }

  /// Restarts eligible machines per `SSH.md` §7.1 `Reconnect All` filter.
  void reconnectAll(
    Iterable<MachineProfile> profiles, {
    bool bufferUntilSyncComplete = true,
  }) {
    _assertHealthy();
    for (final profile in profiles) {
      final st = stateFor(profile.id);
      if (st.diagnosticsNote == 'credentialCancelled' ||
          st.error?.kind == HerdrTransportErrorKind.credentialCancelled) {
        continue;
      }
      switch (st.phase) {
        case ConnectionPhase.connected:
        case ConnectionPhase.connecting:
        case ConnectionPhase.awaitingHostKey:
        case ConnectionPhase.awaitingAuthCheck:
        case ConnectionPhase.awaitingCredential:
          continue;
        case ConnectionPhase.reconnecting:
          retryMachine(
            profile.id,
            profile: profile,
            bufferUntilSyncComplete: bufferUntilSyncComplete,
          );
        case ConnectionPhase.disconnected:
          if (st.diagnosticsNote == 'hostKeyRejected') continue;
          retryMachine(
            profile.id,
            profile: profile,
            bufferUntilSyncComplete: bufferUntilSyncComplete,
          );
        case ConnectionPhase.error:
          final kind = st.error?.kind;
          if (kind == HerdrTransportErrorKind.hostKeyMismatch ||
              kind == HerdrTransportErrorKind.hostKeyRejected) {
            continue;
          }
          retryMachine(
            profile.id,
            profile: profile,
            bufferUntilSyncComplete: bufferUntilSyncComplete,
          );
      }
    }
  }

  /// Responds to a pending TOFU first-use or key-mismatch challenge (§5).
  Future<void> respondToHostKeyChallenge({
    required String correlationId,
    required int handshakeId,
    required bool trust,
    HostKeyChallenge? fallbackChallenge,
  }) async {
    _assertHealthy();
    final st = _states[correlationId];
    final activeChallenge =
        _activeChallenges[correlationId] ??
        (st != null && st.phase == ConnectionPhase.awaitingHostKey
            ? st.hostKeyChallenge
            : null);

    if (!trust) {
      final matchesActive =
          activeChallenge != null && activeChallenge.handshakeId == handshakeId;
      final matchesProbe = _activeProbeHandshakes[correlationId] == handshakeId;
      if (matchesActive || matchesProbe) {
        _activeChallenges.remove(correlationId);
        _gateway.send(
          RespondHostKey(
            correlationId: correlationId,
            handshakeId: handshakeId,
            trust: false,
          ),
        );
      }
      return;
    }

    if (activeChallenge == null || activeChallenge.handshakeId != handshakeId) {
      // Check if reopening from retained error(hostKeyMismatch) state.
      final expectedHandshakeId = _lastMismatchHandshakeIds[correlationId];
      if (st != null &&
          st.phase == ConnectionPhase.error &&
          st.error?.kind == HerdrTransportErrorKind.hostKeyMismatch &&
          st.mismatchDetails != null &&
          expectedHandshakeId == handshakeId) {
        final md = st.mismatchDetails!;
        final hostPortKey = md.hostPortKey;
        if (hostPortKey != null && md.previousFingerprintSha256 != null) {
          await _replaceSavedPinAndReconnect(
            machineId: correlationId,
            handshakeId: handshakeId,
            hostPortKey: hostPortKey,
            keyType: md.keyType,
            fingerprintSha256: md.fingerprintSha256,
            expectedPinVersion: md.expectedPinVersion,
            expectedFingerprintSha256: md.previousFingerprintSha256!,
            isRetainedErrorReopen: true,
          );
        }
      }
      return;
    }

    // Isolated TestConnection probe stages trust in memory without persisting.
    // Never write a probe challenge to knownHostStore even if the probe finished
    // or cancelled concurrently before this delayed UI reply arrived.
    if (activeChallenge.isProbe ||
        _knownProbeIds.contains(correlationId) ||
        _activeProbeHandshakes[correlationId] == handshakeId) {
      _activeChallenges.remove(correlationId);
      if (_activeProbeHandshakes[correlationId] == handshakeId) {
        _gateway.send(
          RespondHostKey(
            correlationId: correlationId,
            handshakeId: handshakeId,
            trust: true,
          ),
        );
      }
      return;
    }

    if (!activeChallenge.isMismatch) {
      final expectedEpoch = _challengeEpochs[correlationId] ?? 0;
      await _enqueueStoreWrite(() async {
        if (!_isActiveChallengeStillValid(
          correlationId: correlationId,
          handshakeId: handshakeId,
          expectedEpoch: expectedEpoch,
        )) {
          return;
        }
        try {
          final pin = await knownHostStore.trustFirstUse(
            hostPortKey: activeChallenge.hostPortKey,
            keyType: activeChallenge.keyType,
            fingerprintSha256: activeChallenge.fingerprintSha256,
          );
          if (!_isActiveChallengeStillValid(
            correlationId: correlationId,
            handshakeId: handshakeId,
            expectedEpoch: expectedEpoch,
          )) {
            return;
          }
          _activeChallenges.remove(correlationId);
          _gateway.send(
            RespondHostKey(
              correlationId: correlationId,
              handshakeId: handshakeId,
              trust: true,
              verifiedPin: pin,
            ),
          );
        } on PinVersionConflictException catch (e) {
          if (!_isActiveChallengeStillValid(
            correlationId: correlationId,
            handshakeId: handshakeId,
            expectedEpoch: expectedEpoch,
          )) {
            return;
          }
          final current = e.currentPin;
          _activeChallenges.remove(correlationId);
          if (current != null &&
              current.matches(
                activeChallenge.keyType,
                activeChallenge.fingerprintSha256,
              )) {
            _gateway.send(
              RespondHostKey(
                correlationId: correlationId,
                handshakeId: handshakeId,
                trust: true,
                verifiedPin: current,
              ),
            );
          } else {
            // Conflicting pin written concurrently: restart handshake so the actor
            // opens a fresh handshakeId and presents an actionable TOFU-MISMATCH
            // challenge against `current`.
            _gateway.send(
              RetryMachine(
                machineId: correlationId,
                expectedHandshakeId: handshakeId,
              ),
            );
          }
        } on KnownHostStoreCorruptException catch (e) {
          if (!_isActiveChallengeStillValid(
            correlationId: correlationId,
            handshakeId: handshakeId,
            expectedEpoch: expectedEpoch,
          )) {
            return;
          }
          _activeChallenges.remove(correlationId);
          _gateway.send(
            RespondHostKey(
              correlationId: correlationId,
              handshakeId: handshakeId,
              trust: false,
              rejectionError: _mapKnownHostStoreError(e),
            ),
          );
        } on KnownHostStoreUnavailableException catch (e) {
          if (!_isActiveChallengeStillValid(
            correlationId: correlationId,
            handshakeId: handshakeId,
            expectedEpoch: expectedEpoch,
          )) {
            return;
          }
          _activeChallenges.remove(correlationId);
          _gateway.send(
            RespondHostKey(
              correlationId: correlationId,
              handshakeId: handshakeId,
              trust: false,
              rejectionError: _mapKnownHostStoreError(e),
            ),
          );
        }
      });
    } else {
      final previousPin = activeChallenge.previousPin;
      if (previousPin == null) return;
      await _replaceSavedPinAndReconnect(
        machineId: correlationId,
        handshakeId: handshakeId,
        hostPortKey: activeChallenge.hostPortKey,
        keyType: activeChallenge.keyType,
        fingerprintSha256: activeChallenge.fingerprintSha256,
        expectedPinVersion: previousPin.version,
        expectedFingerprintSha256: previousPin.fingerprintSha256,
        isRetainedErrorReopen: false,
      );
    }
  }

  Future<void> _replaceSavedPinAndReconnect({
    required String machineId,
    required int handshakeId,
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    required int expectedPinVersion,
    required String expectedFingerprintSha256,
    required bool isRetainedErrorReopen,
  }) async {
    final expectedEpoch = _challengeEpochs[machineId] ?? 0;

    bool isStillValid() {
      if (_disposed || _isolateTerminated || _gateway.isTerminated) {
        return false;
      }
      if ((_challengeEpochs[machineId] ?? 0) != expectedEpoch) return false;
      if (isRetainedErrorReopen) {
        final st = _states[machineId];
        final md = st?.mismatchDetails;
        return st != null &&
            st.phase == ConnectionPhase.error &&
            st.error?.kind == HerdrTransportErrorKind.hostKeyMismatch &&
            md != null &&
            md.hostPortKey == hostPortKey &&
            md.fingerprintSha256 == fingerprintSha256 &&
            md.expectedPinVersion == expectedPinVersion &&
            _lastMismatchHandshakeIds[machineId] == handshakeId;
      }
      return _activeChallenges[machineId]?.handshakeId == handshakeId;
    }

    await _enqueueStoreWrite(() async {
      if (!isStillValid()) return;
      try {
        final newPin = await knownHostStore.replacePin(
          hostPortKey: hostPortKey,
          keyType: keyType,
          fingerprintSha256: fingerprintSha256,
          expectedPinVersion: expectedPinVersion,
          expectedFingerprintSha256: expectedFingerprintSha256,
        );
        if (_disposed || _isolateTerminated || _gateway.isTerminated) return;
        // Always invalidate siblings sharing hostPortKey once replacePin has
        // committed, even if the originating machine detached/retried mid-write.
        final stillValid = isStillValid();
        _retireChallengesForHost(hostPortKey);
        _gateway.send(
          InvalidateHostKey(hostPortKey: hostPortKey, replacementPin: newPin),
        );
        if (stillValid && !isRetainedErrorReopen) {
          _gateway.send(
            RespondHostKey(
              correlationId: machineId,
              handshakeId: handshakeId,
              trust: true,
              verifiedPin: newPin,
            ),
          );
        }
      } on PinVersionConflictException catch (e) {
        if (!isStillValid()) return;
        final current = e.currentPin;
        if (current != null && current.matches(keyType, fingerprintSha256)) {
          _retireChallengesForHost(hostPortKey);
          _gateway.send(
            InvalidateHostKey(
              hostPortKey: hostPortKey,
              replacementPin: current,
            ),
          );
          if (!isRetainedErrorReopen) {
            _gateway.send(
              RespondHostKey(
                correlationId: machineId,
                handshakeId: handshakeId,
                trust: true,
                verifiedPin: current,
              ),
            );
          }
        } else {
          _retireChallengesForMachine(machineId);
          _gateway.send(
            RetryMachine(
              machineId: machineId,
              expectedHandshakeId: handshakeId,
            ),
          );
        }
      } on KnownHostStoreCorruptException catch (e) {
        if (!isStillValid()) return;
        _retireChallengesForMachine(machineId);
        _gateway.send(
          RespondHostKey(
            correlationId: machineId,
            handshakeId: handshakeId,
            trust: false,
            rejectionError: _mapKnownHostStoreError(e),
          ),
        );
      } on KnownHostStoreUnavailableException catch (e) {
        if (!isStillValid()) return;
        _retireChallengesForMachine(machineId);
        _gateway.send(
          RespondHostKey(
            correlationId: machineId,
            handshakeId: handshakeId,
            trust: false,
            rejectionError: _mapKnownHostStoreError(e),
          ),
        );
      }
    });
  }

  /// Deletes the pin for [hostPortKey] and disconnects all live/connecting/
  /// reconnecting sessions sharing `host:port` with `userDisconnected` (§5).
  Future<bool> forgetHostKey(String hostPortKey) async {
    _assertHealthy();
    return _enqueueStoreWrite(() async {
      final removed = await knownHostStore.forgetPin(hostPortKey);
      _retireChallengesForHost(hostPortKey);
      if (!_disposed && !_isolateTerminated && !_gateway.isTerminated) {
        _gateway.send(
          InvalidateHostKey(hostPortKey: hostPortKey, replacementPin: null),
        );
      }
      return removed;
    });
  }

  /// Notifies active sessions sharing [hostPortKey] when a pin was replaced or
  /// removed externally (e.g. saving a `TestConnection`-staged replacement).
  void invalidateHostKey(String hostPortKey, {KnownHostPin? replacementPin}) {
    _assertHealthy();
    _retireChallengesForHost(hostPortKey);
    _gateway.send(
      InvalidateHostKey(
        hostPortKey: hostPortKey,
        replacementPin: replacementPin,
      ),
    );
  }

  void cancelAuthCheck({
    required String correlationId,
    required int handshakeId,
  }) {
    _assertHealthy();
    _gateway.send(
      CancelAuthCheck(correlationId: correlationId, handshakeId: handshakeId),
    );
  }

  void resumeAuthCheck({
    required String correlationId,
    required int handshakeId,
  }) {
    _assertHealthy();
    _gateway.send(
      ResumeAuthCheck(correlationId: correlationId, handshakeId: handshakeId),
    );
  }

  /// Sends an ordinary Protocol 22 RPC over the machine's 6-slot channel pool.
  Future<HerdrSuccessResponse> sendRpc(
    String machineId,
    HerdrRequest request, {
    Duration timeout = const Duration(seconds: 10),
    bool suppressCoupledRecoveryOnStalledOpen = false,
    bool isPassiveNav = false,
    int? expectedGeneration,
  }) async => (await _sendRpc(
    machineId,
    request,
    timeout: timeout,
    suppressCoupledRecoveryOnStalledOpen: suppressCoupledRecoveryOnStalledOpen,
    isPassiveNav: isPassiveNav,
    expectedGeneration: expectedGeneration,
  ))!;

  /// Returns null if the actor has no free RPC slot. This call never queues.
  Future<HerdrSuccessResponse?> tryDispatchRpc(
    String machineId,
    HerdrRequest request, {
    required int expectedGeneration,
    required void Function() onDispatched,
  }) => _sendRpc(
    machineId,
    request,
    expectedGeneration: expectedGeneration,
    onDispatched: onDispatched,
  );

  Future<HerdrSuccessResponse?> _sendRpc(
    String machineId,
    HerdrRequest request, {
    Duration timeout = const Duration(seconds: 10),
    bool suppressCoupledRecoveryOnStalledOpen = false,
    bool isPassiveNav = false,
    int? expectedGeneration,
    void Function()? onDispatched,
  }) {
    _assertNotDisposed();
    if (_isolateTerminated || _gateway.isTerminated) {
      return Future.error(
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.disconnectedInFlight,
          message: 'Transport isolate terminated.',
          isRetryable: false,
        ),
      );
    }
    final callId = 'rpc-${++_callSeq}';
    final completer = Completer<HerdrSuccessResponse?>();
    _pendingRpcs[callId] = _PendingRpcEntry(
      completer: completer,
      isMutating: request.isMutating,
      onDispatched: onDispatched,
    );
    _gateway.send(
      SendRpc(
        callId: callId,
        machineId: machineId,
        request: request,
        timeout: timeout,
        suppressCoupledRecoveryOnStalledOpen:
            suppressCoupledRecoveryOnStalledOpen,
        isPassiveNav: isPassiveNav,
        expectedGeneration: expectedGeneration,
        tryDispatch: onDispatched != null,
      ),
    );
    return completer.future;
  }

  /// Fetches and decodes `session.snapshot` inside `TransportIsolate` before
  /// crossing the `SendPort` boundary (`NAV.md` §2.1).
  Future<SessionSnapshot> fetchSessionSnapshot(
    String machineId, {
    Duration timeout = const Duration(seconds: 10),
  }) {
    _assertNotDisposed();
    if (_isolateTerminated || _gateway.isTerminated) {
      return Future.error(
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.disconnectedInFlight,
          message: 'Transport isolate terminated.',
          isRetryable: false,
        ),
      );
    }
    final callId = 'snap-${++_callSeq}';
    final completer = Completer<SessionSnapshot>();
    _pendingSnapshots[callId] = completer;
    _gateway.send(
      FetchSessionSnapshot(
        callId: callId,
        machineId: machineId,
        timeout: timeout,
      ),
    );
    return completer.future;
  }

  /// Fetches and decodes `pane.read` inside `TransportIsolate` before crossing
  /// the `SendPort` boundary (`NAV.md` §2.1, §4.4).
  Future<PaneReadResult> readPaneOutput(
    String machineId, {
    required String paneId,
    ReadSource source = ReadSource.recentUnwrapped,
    ReadFormat format = ReadFormat.text,
    int? lines,
    bool stripAnsi = true,
    Duration timeout = const Duration(seconds: 10),
  }) {
    _assertNotDisposed();
    if (_isolateTerminated || _gateway.isTerminated) {
      return Future.error(
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.disconnectedInFlight,
          message: 'Transport isolate terminated.',
          isRetryable: false,
        ),
      );
    }
    final callId = 'read-${++_callSeq}';
    final completer = Completer<PaneReadResult>();
    _pendingPaneReads[callId] = completer;
    _gateway.send(
      ReadPaneOutput(
        callId: callId,
        machineId: machineId,
        paneId: paneId,
        source: source,
        format: format,
        lines: lines,
        stripAnsi: stripAnsi,
        timeout: timeout,
      ),
    );
    return completer.future;
  }

  Future<CompleteSessionSyncResult> completeSessionSync(
    String machineId,
    int connectionGeneration,
  ) {
    _assertNotDisposed();
    if (_isolateTerminated || _gateway.isTerminated) {
      return Future.error(
        const HerdrTransportError(
          kind: HerdrTransportErrorKind.disconnectedInFlight,
          message: 'Transport isolate terminated.',
          isRetryable: false,
        ),
      );
    }
    final callId = 'sync-${++_callSeq}';
    final completer = Completer<CompleteSessionSyncResult>();
    _pendingSyncs[callId] = completer;
    _gateway.send(
      CompleteSessionSync(
        callId: callId,
        machineId: machineId,
        connectionGeneration: connectionGeneration,
      ),
    );
    return completer.future;
  }

  void resetSessionSyncBuffer(String machineId, int connectionGeneration) {
    _assertHealthy();
    _gateway.send(
      ResetSessionSyncBuffer(
        machineId: machineId,
        connectionGeneration: connectionGeneration,
      ),
    );
  }

  /// Opens a targeted pane subscription stream (`max 2` concurrent per machine).
  Future<PaneSubscriptionHandle> openPaneSubscription(
    String machineId,
    List<HerdrSubscription> subscriptions, {
    int? replacesGeneration,
    int? expectedConnectionGeneration,
  }) async {
    _assertHealthy();
    final callId = 'sub-${++_callSeq}';
    final streamGen = ++_streamSeq;
    final openCompleter = Completer<int>();
    final streamController =
        StreamController<PaneSubscriptionEvent>.broadcast();

    _pendingPaneOpens[callId] = openCompleter;
    _paneStreamControllers[streamGen] = streamController;

    _gateway.send(
      OpenPaneSubscription(
        callId: callId,
        machineId: machineId,
        streamGeneration: streamGen,
        subscriptions: subscriptions,
        replacesGeneration: replacesGeneration,
        expectedConnectionGeneration: expectedConnectionGeneration,
      ),
    );

    final int connectionGen;
    try {
      connectionGen = await openCompleter.future;
    } catch (_) {
      _paneStreamControllers.remove(streamGen);
      await streamController.close();
      rethrow;
    }

    return PaneSubscriptionHandle(
      machineId: machineId,
      connectionGeneration: connectionGen,
      streamGeneration: streamGen,
      events: streamController.stream,
      close: () => closePaneSubscription(machineId, streamGen),
    );
  }

  void closePaneSubscription(String machineId, int streamGeneration) {
    if (_disposed || _isolateTerminated || _gateway.isTerminated) return;
    _gateway.send(
      ClosePaneSubscription(
        machineId: machineId,
        streamGeneration: streamGeneration,
      ),
    );
  }

  /// Runs an isolated `TestConnection` probe without mutating saved machine
  /// state or persisting orphan TOFU pins (§3.1, §7.2).
  TestConnectionHandle startTestConnection(
    MachineProfile profile, {
    bool isEditing = false,
    bool suppressStoredAndCachedPassword = false,
    String? overridePassword,
    String? overrideKeyPassphrase,
  }) => startTestConnectionRequest(
    TestConnectionRequest(
      profile,
      isEditing: isEditing,
      suppressStoredAndCachedPassword: suppressStoredAndCachedPassword,
      overridePassword: overridePassword,
      overrideKeyPassphrase: overrideKeyPassphrase,
    ),
  );

  TestConnectionHandle startTestConnectionRequest(
    TestConnectionRequest request,
  ) {
    _assertHealthy();
    final seq = ++_probeSeq;
    final probeId = 'probe-$seq';
    final handshakeId = seq;
    final completer = Completer<TestConnectionResult>();
    _pendingProbes[probeId] = completer;
    _probeRequests[probeId] = request;
    _activeProbeHandshakes[probeId] = handshakeId;
    _knownProbeIds.add(probeId);

    _gateway.send(
      TestConnection(
        probeId: probeId,
        handshakeId: handshakeId,
        request: request,
      ),
    );

    return TestConnectionHandle(
      probeId: probeId,
      handshakeId: handshakeId,
      future: completer.future,
      credentialBridge: ProbeModalBridge._(probeId, handshakeId, this),
      cancel: () {
        if (!_disposed && !_isolateTerminated && !_gateway.isTerminated) {
          _activeChallenges.remove(probeId);
          _activeCredentialChallenges.remove(probeId);
          _pendingCredentialLookups.remove(probeId);
          _probeRequests.remove(probeId);
          _gateway.send(
            CancelTestConnection(probeId: probeId, handshakeId: handshakeId),
          );
        }
      },
    );
  }

  void setAppLifecycle(TransportAppLifecycle lifecycle) {
    if (_disposed || _isolateTerminated || _gateway.isTerminated) return;
    _gateway.send(SetAppLifecycle(lifecycle));
  }

  void updateMachineProfile(
    MachineProfile profile, {
    required bool reconnectIfActive,
    bool teardownActiveWithoutReconnect = false,
  }) {
    _assertHealthy();
    if (reconnectIfActive || teardownActiveWithoutReconnect) {
      _retireChallengesForMachine(profile.id);
    }
    _gateway.send(
      UpdateMachineProfile(
        profile: profile,
        reconnectIfActive: reconnectIfActive,
        teardownActiveWithoutReconnect: teardownActiveWithoutReconnect,
      ),
    );
  }

  void removeMachine(String machineId) {
    if (_disposed) return;
    _states.remove(machineId);
    _retireChallengesForMachine(machineId);
    if (!_isolateTerminated && !_gateway.isTerminated) {
      _gateway.send(RemoveMachine(machineId: machineId));
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    sessionCredentialCache.clear();
    await _gatewaySub.cancel();
    _failAllPending(message: 'Transport pool disposed.', isDispose: true);
    for (final ctrl in _paneStreamControllers.values.toList()) {
      await ctrl.close();
    }
    _paneStreamControllers.clear();
    _activeProbeHandshakes.clear();
    await _gateway.dispose();
    await _stateController.close();
    await _eventController.close();
    await _syncBoundaryController.close();
    await _challengeController.close();
    await _authCheckController.close();
    await _paneEventController.close();
    await _probeSubStageController.close();
    await _credentialChallengeController.close();
    await _credentialCommitController.close();
  }

  void _handleIsolateError(Object error, StackTrace stackTrace) {
    if (_disposed) return;
    _markIsolateTerminated(
      error is HerdrTransportError
          ? error.message
          : 'Transport isolate failed: $error',
      transportError: error is HerdrTransportError ? error : null,
    );
  }

  void _handleIsolateDone() {
    if (_disposed || _isolateTerminated) return;
    if (_gateway.isTerminated) {
      _markIsolateTerminated('Transport isolate exited unexpectedly.');
    }
  }

  void _markIsolateTerminated(
    String message, {
    HerdrTransportError? transportError,
  }) {
    if (_disposed || _isolateTerminated) return;
    _isolateTerminated = true;
    final err =
        transportError ??
        HerdrTransportError(
          kind: HerdrTransportErrorKind.disconnectedInFlight,
          message: message,
          isRetryable: false,
        );
    _failAllPending(message: err.message, isDispose: false);
    _activeChallenges.clear();
    _lastMismatchHandshakeIds.clear();
    _activeProbeHandshakes.clear();
    for (final entry in _states.entries.toList()) {
      final st = entry.value;
      if (st.phase == ConnectionPhase.disconnected ||
          st.phase == ConnectionPhase.error) {
        continue;
      }
      final updated = st.copyWith(
        phase: ConnectionPhase.error,
        subStage: () => null,
        hostKeyChallenge: () => null,
        authCheck: () => null,
        error: () => err,
        nextRetryAt: () => null,
        activeRpcCount: 0,
        queuedRpcCount: 0,
      );
      _states[entry.key] = updated;
      if (!_stateController.isClosed) {
        _stateController.add(updated);
      }
    }
  }

  void _failAllPending({required String message, required bool isDispose}) {
    for (final entry in _pendingRpcs.values.toList()) {
      if (!entry.completer.isCompleted) {
        entry.completer.completeError(
          HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: message,
            isRetryable: !entry.isMutating,
            isOutcomeUnknown: entry.isMutating,
          ),
        );
      }
    }
    _pendingRpcs.clear();
    for (final c in _pendingSnapshots.values.toList()) {
      if (!c.isCompleted) {
        c.completeError(
          HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: message,
            isRetryable: true,
          ),
        );
      }
    }
    _pendingSnapshots.clear();
    for (final c in _pendingPaneReads.values.toList()) {
      if (!c.isCompleted) {
        c.completeError(
          HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: message,
            isRetryable: true,
          ),
        );
      }
    }
    _pendingPaneReads.clear();
    for (final c in _pendingSyncs.values.toList()) {
      if (!c.isCompleted) {
        c.completeError(StateError(message));
      }
    }
    _pendingSyncs.clear();
    for (final c in _pendingPaneOpens.values.toList()) {
      if (!c.isCompleted) {
        c.completeError(
          HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: message,
            isRetryable: false,
          ),
        );
      }
    }
    _pendingPaneOpens.clear();
    for (final c in _pendingProbes.values.toList()) {
      if (!c.isCompleted) {
        c.completeError(
          HerdrTransportError(
            kind: HerdrTransportErrorKind.disconnectedInFlight,
            message: message,
            isRetryable: false,
          ),
        );
      }
    }
    _pendingProbes.clear();
    _probeRequests.clear();
    _pendingCredentialLookups.clear();
    _activeCredentialChallenges.clear();
    if (!isDispose) {
      for (final ctrl in _paneStreamControllers.values.toList()) {
        unawaited(ctrl.close());
      }
      _paneStreamControllers.clear();
    }
  }

  void _handleIsolateEvent(TransportEvent event) {
    if (_disposed || _isolateTerminated) return;
    switch (event) {
      case ConnectionStateChanged(:final state):
        final prev = _states[state.machineId];
        final prevChallenge = _activeChallenges[state.machineId];
        _states[state.machineId] = state;
        if (state.phase != ConnectionPhase.awaitingCredential) {
          _activeCredentialChallenges.remove(state.machineId);
        }
        if (state.phase != ConnectionPhase.awaitingHostKey) {
          _activeChallenges.remove(state.machineId);
        }
        if (state.phase == ConnectionPhase.error &&
            state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch) {
          final id =
              prevChallenge?.handshakeId ?? prev?.hostKeyChallenge?.handshakeId;
          if (id != null) {
            _lastMismatchHandshakeIds[state.machineId] = id;
          }
        } else {
          _lastMismatchHandshakeIds.remove(state.machineId);
        }
        if (state.phase == ConnectionPhase.connected &&
            prev?.phase != ConnectionPhase.connected &&
            state.lastConnectedAt != null) {
          final repo = machineRepository;
          if (repo != null) {
            _enqueueLastConnectedWrite(
              state.machineId,
              state.lastConnectedAt!,
              repo,
            );
          }
          _onMachineConnected?.call(state.machineId, state.lastConnectedAt!);
        }
        if (!_stateController.isClosed) {
          _stateController.add(state);
        }

      case CredentialRequested():
        unawaited(_resolveCredential(event));

      case CredentialChallenge():
        final id = event.correlationId;
        if (_activeProbeHandshakes[id] != event.handshakeId &&
            _states[id]?.credentialChallenge?.requestId != event.requestId) {
          return;
        }
        _activeCredentialChallenges[id] = event;
        _credentialChallengeController.add(event);

      case CredentialsAuthenticated():
        unawaited(_commitAuthenticatedCredential(event));

      case CredentialRejected():
        unawaited(_evictRejectedCredential(event));

      case HostKeyPresented():
        unawaited(_verifyPresentedHostKey(event));

      case HostKeyChallenge():
        _activeChallenges[event.correlationId] = event;
        if (!_challengeController.isClosed) {
          _challengeController.add(event);
        }

      case AuthCheckRequired():
        if (!_authCheckController.isClosed) {
          _authCheckController.add(event);
        }

      case EventReceived():
        if (!_eventController.isClosed) {
          _eventController.add(event);
        }

      case SessionSyncBoundary():
        if (!_syncBoundaryController.isClosed) {
          _syncBoundaryController.add(event);
        }

      case SessionSyncCompleted(:final callId, :final result):
        _pendingSyncs.remove(callId)?.complete(result);

      case RpcDispatched(:final callId):
        _pendingRpcs[callId]?.onDispatched?.call();

      case RpcResponse(:final callId):
        final entry = _pendingRpcs.remove(callId);
        if (entry == null || entry.completer.isCompleted) return;
        final completer = entry.completer;
        if (event.capacityRefused || event.success != null) {
          completer.complete(event.success);
        } else if (event.rpcError != null) {
          completer.completeError(event.rpcError!);
        } else {
          completer.completeError(
            event.transportError ??
                const HerdrTransportError(
                  kind: HerdrTransportErrorKind.sshError,
                  message: 'Unknown RPC failure.',
                  isRetryable: false,
                ),
          );
        }

      case SessionSnapshotResponse(:final callId):
        final completer = _pendingSnapshots.remove(callId);
        if (completer == null || completer.isCompleted) return;
        if (event.snapshot != null) {
          completer.complete(event.snapshot!);
        } else if (event.parseError != null) {
          completer.completeError(event.parseError!);
        } else if (event.rpcError != null) {
          completer.completeError(event.rpcError!);
        } else {
          completer.completeError(
            event.transportError ??
                const HerdrTransportError(
                  kind: HerdrTransportErrorKind.sshError,
                  message: 'Unknown snapshot RPC failure.',
                  isRetryable: true,
                ),
          );
        }

      case PaneReadResponse(:final callId):
        final completer = _pendingPaneReads.remove(callId);
        if (completer == null || completer.isCompleted) return;
        if (event.result != null) {
          completer.complete(event.result!);
        } else if (event.parseError != null) {
          completer.completeError(event.parseError!);
        } else if (event.rpcError != null) {
          completer.completeError(event.rpcError!);
        } else {
          completer.completeError(
            event.transportError ??
                const HerdrTransportError(
                  kind: HerdrTransportErrorKind.sshError,
                  message: 'Unknown pane.read RPC failure.',
                  isRetryable: true,
                ),
          );
        }

      case PaneSubscriptionOpenResult(
        :final callId,
        :final connectionGeneration,
        :final error,
      ):
        final completer = _pendingPaneOpens.remove(callId);
        if (completer == null || completer.isCompleted) return;
        if (error != null) {
          completer.completeError(error);
        } else {
          completer.complete(connectionGeneration);
        }

      case PaneSubscriptionEventNotification(:final event):
        final ctrl = _paneStreamControllers[event.streamGeneration];
        if (ctrl == null || ctrl.isClosed) {
          // Drop stale pushes for superseded/closed streamGeneration tokens (§3.3).
          return;
        }
        ctrl.add(event);
        if (!_paneEventController.isClosed) {
          _paneEventController.add(event);
        }
        if (event is PaneSubscriptionClosed) {
          _paneStreamControllers.remove(event.streamGeneration);
          unawaited(ctrl.close());
        }

      case TestConnectionSubStageChanged():
        if (_activeProbeHandshakes[event.probeId] != event.handshakeId) return;
        if (!_probeSubStageController.isClosed) {
          _probeSubStageController.add(event);
        }

      case TestConnectionCompleted(
        :final probeId,
        :final handshakeId,
        :final result,
        :final error,
      ):
        if (_activeProbeHandshakes[probeId] != handshakeId) return;
        _activeProbeHandshakes.remove(probeId);
        _probeRequests.remove(probeId);
        _pendingCredentialLookups.remove(probeId);
        _activeCredentialChallenges.remove(probeId);
        _activeChallenges.remove(probeId);
        final completer = _pendingProbes.remove(probeId);
        if (completer == null || completer.isCompleted) return;
        if (result != null) {
          completer.complete(result);
        } else {
          completer.completeError(
            error ??
                const HerdrTransportError(
                  kind: HerdrTransportErrorKind.sshError,
                  message: 'Connection test failed.',
                  isRetryable: false,
                ),
          );
        }
    }
  }

  Future<void> _resolveCredential(CredentialRequested request) async {
    final id = request.correlationId;
    final probe = _probeRequests[id];
    if (_knownProbeIds.contains(id) && probe == null) return;
    final generation = _states[id]?.connectionGeneration;
    _pendingCredentialLookups[id] = request;

    bool isCurrent() =>
        isActive &&
        identical(_pendingCredentialLookups[id], request) &&
        (probe == null
            ? _states[id]?.connectionGeneration == generation &&
                  (generation == null ||
                      _retiredCredentialGenerations[id] != generation)
            : _activeProbeHandshakes[id] == request.handshakeId);

    await _storeLock.run(() async {
      if (!isCurrent()) return;
      final profile = request.profile;
      final keyId = request.keyId;
      final machineRevision = machineCredentialRevision(profile.id);
      final keyRevision = keyId == null ? null : keyCredentialRevision(keyId);
      CredentialReply reply({
        String? password,
        SshKeyRecord? key,
        String? passphrase,
        bool isStoredSecret = false,
        bool needsPrompt = false,
        bool allowRemember = false,
        HerdrTransportError? error,
      }) => CredentialReply(
        correlationId: id,
        handshakeId: request.handshakeId,
        lookupSeq: request.lookupSeq,
        requestId: needsPrompt ? ++_credentialRequestSeq : null,
        machineCredentialRevision: machineRevision,
        keyCredentialRevision: keyRevision,
        needsPrompt: needsPrompt,
        allowRemember: allowRemember,
        retryErrorMessage: request.retryErrorMessage,
        password: password,
        privateKeyPem: key?.privateKeyPem,
        isEncrypted: key?.entry.isEncrypted ?? false,
        keyName: key?.entry.name,
        keyFingerprint: key?.entry.fingerprintSha256,
        storedPassphrase: passphrase,
        isStoredSecret: isStoredSecret,
        storeError: error,
      );

      CredentialReply resolved;
      try {
        if (request.authMode == AuthMode.password) {
          final repository = credentialRepository;
          final savedProfile = probe?.isEditing == true
              ? await machineRepository?.getMachine(profile.id)
              : null;
          final suppress = probe?.suppressesPasswordFrom(savedProfile) ?? false;
          final useDisk =
              repository != null &&
              (probe == null
                  ? profile.rememberPassword
                  : probe.isEditing && !suppress);
          final lookup = useDisk
              ? await repository.getPassword(profile.id)
              : null;
          final blocked = switch (lookup?.kind) {
            CredentialLookupKind.quarantinedForMachine ||
            CredentialLookupKind.storeCorrupt => _corruptCredentialStore,
            CredentialLookupKind.storeLocked => _unavailableCredentialStore,
            _ => null,
          };
          if (blocked != null) {
            resolved = reply(error: blocked);
          } else {
            final cached = suppress
                ? null
                : sessionCredentialCache.machinePassword(profile.id);
            final password = probe == null
                ? cached ?? lookup?.password
                : lookup?.password ?? cached;
            final allowRemember =
                password == null &&
                repository != null &&
                !(await repository.load()).status.isBlocked;
            resolved = reply(
              password: password,
              needsPrompt: password == null,
              allowRemember: allowRemember,
            );
          }
        } else {
          final key = keyId == null
              ? null
              : await keyRepository?.getSecretRecord(keyId);
          if (key == null || keyId == null) {
            resolved = reply(
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.missingKey,
                message:
                    'SSH key is missing or quarantined. Open the Key Vault.',
                isRetryable: false,
              ),
            );
          } else {
            if (!isCurrent()) return;
            final cache = sessionCredentialCache;
            if (request.bypassStoredPassphrase) {
              cache.bypassDiskPassphrase(keyId);
            }
            if (request.bypassStoredPassphrase ||
                request.retryErrorMessage != null) {
              cache.clearKeyPassphrase(keyId);
            }
            final cached = cache.keyPassphrase(keyId);
            final bypass = cache.bypassesDiskPassphrase(keyId);
            final stored = bypass ? null : key.storedPassphrase;
            final preferCache = probe == null || bypass;
            final passphrase =
                request.bypassStoredPassphrase ||
                    request.retryErrorMessage != null
                ? null
                : preferCache
                ? cached ?? stored
                : stored ?? cached;
            final isStored =
                passphrase != null &&
                stored != null &&
                (!preferCache || cached == null);
            resolved = reply(
              key: key,
              passphrase: passphrase,
              isStoredSecret: isStored,
              needsPrompt: key.entry.isEncrypted && passphrase == null,
              allowRemember: true,
            );
          }
        }
      } on KeyStoreCorruptException {
        resolved = reply(error: _corruptCredentialStore);
      } on StorageCorruptException {
        resolved = reply(error: _corruptCredentialStore);
      } catch (_) {
        resolved = reply(error: _unavailableCredentialStore);
      }
      if (!isCurrent()) return;
      _pendingCredentialLookups.remove(id);
      _gateway.send(resolved);
    });
  }

  static const _corruptCredentialStore = HerdrTransportError(
    kind: HerdrTransportErrorKind.credentialStoreCorrupt,
    message: 'SSH credential storage is corrupted.',
    isRetryable: false,
  );
  static const _unavailableCredentialStore = HerdrTransportError(
    kind: HerdrTransportErrorKind.storageUnavailable,
    message: 'SSH credential storage is temporarily unavailable.',
    isRetryable: true,
  );

  Future<void> _evictRejectedCredential(CredentialRejected event) =>
      _storeLock.run(() async {
        final profile = event.profile;
        final keyId = profile.keyId;
        if (profile.authMode == AuthMode.password &&
            machineCredentialRevision(profile.id) ==
                event.machineCredentialRevision) {
          sessionCredentialCache.clearMachinePassword(profile.id);
        } else if (profile.authMode == AuthMode.privateKey &&
            keyId != null &&
            keyCredentialRevision(keyId) == event.keyCredentialRevision) {
          sessionCredentialCache.clearKeyPassphrase(keyId);
        }
      });

  Future<void> _commitAuthenticatedCredential(CredentialsAuthenticated event) =>
      _storeLock.run(() async {
        final id = event.machineId;
        final connectionGeneration = event.connectionGeneration;
        final repo = machineRepository;
        final keyId = event.keyId;
        bool ownsCredential() =>
            isActive &&
            _states[id]?.connectionGeneration == connectionGeneration &&
            _retiredCredentialGenerations[id] != connectionGeneration &&
            machineCredentialRevision(id) ==
                event.expectedMachineCredentialRevision &&
            (!event.isPassphrase ||
                (keyId != null &&
                    keyCredentialRevision(keyId) ==
                        event.expectedKeyCredentialRevision));
        if (repo == null || !ownsCredential()) return;
        try {
          final saved = await repo.getMachine(id);
          if (saved == null ||
              saved.hostPortKey != event.expectedHostPortKey ||
              saved.username != event.expectedUsername ||
              saved.authMode != event.expectedAuthMode ||
              saved.keyId != keyId ||
              !ownsCredential()) {
            return;
          }
          if (event.isPassphrase) {
            final keys = keyRepository;
            if (keyId == null || keys == null) return;
            if (await keys.getSecretRecord(keyId) == null ||
                !ownsCredential()) {
              return;
            }
            sessionCredentialCache.setKeyPassphrase(keyId, event.secret);
            if (event.rememberRequested) {
              await keys.updatePassphrasePolicy(
                keyId,
                remember: true,
                passphrase: event.secret,
              );
              sessionCredentialCache.clearDiskPassphraseBypass(keyId);
              bumpKeyCredentialRevision(keyId);
              _notifyCredentialCommit();
            }
          } else if (event.authMode == AuthMode.password) {
            sessionCredentialCache.setMachinePassword(id, event.secret);
            final credentials = credentialRepository;
            if (!event.rememberRequested || credentials == null) return;
            final before = await credentials.snapshotRawEntry(id);
            if (!ownsCredential()) return;
            await credentials.setPassword(id, event.secret);
            final updated = saved.copyWith(rememberPassword: true);
            try {
              await repo.save(updated);
            } catch (_) {
              await credentials.restoreRawEntry(id, before);
              rethrow;
            }
            bumpMachineCredentialRevision(id);
            if (isActive) {
              updateMachineProfile(updated, reconnectIfActive: false);
            }
            _notifyCredentialCommit();
          }
        } catch (_) {
          // A storage failure leaves the authenticated transport usable.
          // Refresh public store status without including exception payloads.
          _notifyCredentialCommit();
        }
      });

  void _notifyCredentialCommit() {
    if (isActive) _credentialCommitController.add(null);
  }

  Future<void> _verifyPresentedHostKey(HostKeyPresented presented) async {
    final expectedEpoch = _challengeEpochs[presented.correlationId] ?? 0;
    _pendingVerifications[presented.correlationId] = (
      hostPortKey: presented.hostPortKey,
      handshakeId: presented.handshakeId,
    );
    try {
      final pin = await knownHostStore.getPin(presented.hostPortKey);
      final pending = _pendingVerifications[presented.correlationId];
      if (pending?.handshakeId == presented.handshakeId) {
        _pendingVerifications.remove(presented.correlationId);
      }
      if (_disposed || _isolateTerminated || _gateway.isTerminated) return;
      if ((_challengeEpochs[presented.correlationId] ?? 0) != expectedEpoch) {
        return;
      }
      if (pin == null) {
        _gateway.send(
          VerifyHostKeyReply(
            correlationId: presented.correlationId,
            handshakeId: presented.handshakeId,
            action: VerifyHostKeyAction.challengeFirstUse,
          ),
        );
      } else if (pin.matches(presented.keyType, presented.fingerprintSha256)) {
        _gateway.send(
          VerifyHostKeyReply(
            correlationId: presented.correlationId,
            handshakeId: presented.handshakeId,
            action: VerifyHostKeyAction.allow,
            existingPin: pin,
          ),
        );
      } else {
        _gateway.send(
          VerifyHostKeyReply(
            correlationId: presented.correlationId,
            handshakeId: presented.handshakeId,
            action: VerifyHostKeyAction.challengeMismatch,
            existingPin: pin,
          ),
        );
      }
    } on KnownHostStoreCorruptException catch (e) {
      final pending = _pendingVerifications[presented.correlationId];
      if (pending?.handshakeId == presented.handshakeId) {
        _pendingVerifications.remove(presented.correlationId);
      }
      if (_disposed || _isolateTerminated || _gateway.isTerminated) return;
      if ((_challengeEpochs[presented.correlationId] ?? 0) != expectedEpoch) {
        return;
      }
      _gateway.send(
        VerifyHostKeyReply(
          correlationId: presented.correlationId,
          handshakeId: presented.handshakeId,
          action: VerifyHostKeyAction.rejectError,
          rejectionError: _mapKnownHostStoreError(e),
        ),
      );
    } on KnownHostStoreUnavailableException catch (e) {
      final pending = _pendingVerifications[presented.correlationId];
      if (pending?.handshakeId == presented.handshakeId) {
        _pendingVerifications.remove(presented.correlationId);
      }
      if (_disposed || _isolateTerminated || _gateway.isTerminated) return;
      if ((_challengeEpochs[presented.correlationId] ?? 0) != expectedEpoch) {
        return;
      }
      _gateway.send(
        VerifyHostKeyReply(
          correlationId: presented.correlationId,
          handshakeId: presented.handshakeId,
          action: VerifyHostKeyAction.rejectError,
          rejectionError: _mapKnownHostStoreError(e),
        ),
      );
    }
  }

  HerdrTransportError _mapKnownHostStoreError(Object error) {
    if (error is KnownHostStoreCorruptException) {
      return HerdrTransportError(
        kind: HerdrTransportErrorKind.knownHostStoreCorrupt,
        message:
            'Known-host storage is corrupted and failed closed: ${error.message}',
        isRetryable: false,
        diagnostics: error.affectedHostPortKey,
      );
    }
    if (error is KnownHostStoreUnavailableException) {
      return HerdrTransportError(
        kind: HerdrTransportErrorKind.storageUnavailable,
        message: 'Secure storage temporarily unavailable: ${error.message}',
        isRetryable: true,
      );
    }
    return HerdrTransportError(
      kind: HerdrTransportErrorKind.storageUnavailable,
      message: 'Secure storage failure: $error',
      isRetryable: true,
    );
  }

  void _assertNotDisposed() {
    if (_disposed) {
      throw StateError('TransportPoolController has been disposed.');
    }
  }

  void _assertHealthy() {
    _assertNotDisposed();
    if (_isolateTerminated || _gateway.isTerminated) {
      throw const HerdrTransportError(
        kind: HerdrTransportErrorKind.disconnectedInFlight,
        message: 'Transport isolate terminated.',
        isRetryable: false,
      );
    }
  }

  int _bumpChallengeEpoch(String correlationId) {
    final next = (_challengeEpochs[correlationId] ?? 0) + 1;
    _challengeEpochs[correlationId] = next;
    return next;
  }

  void _retireChallengesForMachine(
    String machineId, {
    bool retireCredentials = true,
  }) {
    if (retireCredentials) {
      _activeCredentialChallenges.remove(machineId);
      _pendingCredentialLookups.remove(machineId);
      _retiredCredentialGenerations[machineId] = stateFor(machineId)
          .connectionGeneration;
    }
    _activeChallenges.remove(machineId);
    _lastMismatchHandshakeIds.remove(machineId);
    _pendingVerifications.remove(machineId);
    _bumpChallengeEpoch(machineId);
  }

  void _retireChallengesForHost(String hostPortKey) {
    final toRetire = <String>{};
    bool isProbeId(String id) =>
        _knownProbeIds.contains(id) || _activeProbeHandshakes.containsKey(id);
    for (final entry in _activeChallenges.entries) {
      if (!isProbeId(entry.key) && entry.value.hostPortKey == hostPortKey) {
        toRetire.add(entry.key);
      }
    }
    for (final entry in _pendingVerifications.entries) {
      if (!isProbeId(entry.key) && entry.value.hostPortKey == hostPortKey) {
        toRetire.add(entry.key);
      }
    }
    for (final entry in _states.entries) {
      final st = entry.value;
      if (!isProbeId(entry.key) &&
          (st.hostKeyChallenge?.hostPortKey == hostPortKey ||
              st.mismatchDetails?.hostPortKey == hostPortKey)) {
        toRetire.add(entry.key);
      }
    }
    for (final id in toRetire) {
      _retireChallengesForMachine(id, retireCredentials: false);
    }
  }

  bool _isActiveChallengeStillValid({
    required String correlationId,
    required int handshakeId,
    required int expectedEpoch,
  }) {
    if (_disposed || _isolateTerminated || _gateway.isTerminated) return false;
    if ((_challengeEpochs[correlationId] ?? 0) != expectedEpoch) return false;
    return _activeChallenges[correlationId]?.handshakeId == handshakeId;
  }

  /// Awaits any queued `lastConnectedAt` repository writes.
  Future<void> flushPendingStorageWrites() => _lastConnectedWriteChain;

  void _enqueueLastConnectedWrite(
    String machineId,
    DateTime connectedAt,
    MachineRepository repo,
  ) {
    _lastConnectedWriteChain = _lastConnectedWriteChain.then((_) async {
      if (_disposed) return;
      try {
        await repo.updateLastConnectedAt(machineId, connectedAt);
      } catch (e) {
        _onLastConnectedAtError?.call(machineId, e);
      }
    });
  }

  Future<T> _enqueueStoreWrite<T>(Future<T> Function() action) =>
      _storeLock.run(action);
}

final class _PendingRpcEntry {
  const _PendingRpcEntry({
    required this.completer,
    required this.isMutating,
    this.onDispatched,
  });

  final Completer<HerdrSuccessResponse?> completer;
  final void Function()? onDispatched;
  final bool isMutating;
}
