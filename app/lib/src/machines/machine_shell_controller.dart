/// Reactive controller bridging secure storage repositories,
/// [MachineStorageCoordinator], and [TransportPoolController] for the UI shell.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show Listenable;

import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:url_launcher/url_launcher.dart';

/// Function signature for opening validated external URLs (injectable for tests).
typedef LaunchExternalUrl = Future<bool> Function(Uri uri);

/// Coordinates Machine Management UI state, storage banners, and transport pool
/// lifecycle across `Machines`, `Add/Edit Machine`, `Security Modals`, and
/// `Diagnostics`.
final class MachineShellController implements MachineProfileSource, Listenable {
  MachineShellController({
    required this.machineRepository,
    required this.knownHostRepository,
    required this.transportPool,
    required this.coordinator,
    LaunchExternalUrl? launchExternalUrl,
    this.onOpenConnectedMachine,
    this.bufferUntilSyncComplete = false,
    DateTime Function()? now,
  }) : _launchExternalUrl =
           launchExternalUrl ??
           ((uri) => launchUrl(uri, mode: LaunchMode.externalApplication)),
       _now = now ?? (() => DateTime.now().toUtc()) {
    _stateSub = transportPool.stateChanges.listen(_onTransportStateChanged);
    _challengeSub = transportPool.hostKeyChallenges.listen((_) {
      _notify();
    });
    _credentialCommitSub = transportPool.credentialCommits.listen((_) {
      unawaited(reloadStores());
    });
    _authSub = transportPool.authCheckChallenges.listen((_) {
      _notify();
    });
    _sessionSecretsSub = coordinator.sessionCredentialCache.availabilityChanges
        .listen((_) => _notify());
  }

  final MachineRepository machineRepository;
  final KnownHostRepository knownHostRepository;
  final TransportPoolController transportPool;
  final MachineStorageCoordinator coordinator;
  final LaunchExternalUrl _launchExternalUrl;
  final void Function(MachineProfile machine)? onOpenConnectedMachine;
  final bool bufferUntilSyncComplete;
  final DateTime Function() _now;

  StreamSubscription<MachineTransportState>? _stateSub;
  StreamSubscription<HostKeyChallenge>? _challengeSub;
  StreamSubscription<AuthCheckRequired>? _authSub;
  StreamSubscription<void>? _credentialCommitSub;
  StreamSubscription<void>? _sessionSecretsSub;

  final List<void Function()> _listeners = <void Function()>[];
  bool _disposed = false;

  MachineLoadResult _machineLoad = const MachineLoadResult(
    status: MachineStoreStatus.ready,
  );
  KnownHostLoadResult _knownHostLoad = const KnownHostLoadResult(
    status: KnownHostStoreStatus.ready,
  );
  KeyLoadResult _keyLoad = const KeyLoadResult(status: AuthStoreStatus.ready);
  CredentialLoadResult _credentialLoad = const CredentialLoadResult(
    status: AuthStoreStatus.ready,
  );
  bool _isLoading = true;
  bool _machinesErrorDismissed = false;
  bool _keysErrorDismissed = false;
  bool _credentialsErrorDismissed = false;
  final Set<String> _dismissedQuarantinedPins = <String>{};
  String? _focusedMachineId;
  bool _startupAutoConnectRequested = false;
  bool _startupAutoConnectSeeded = false;
  final _pendingStartupAutoConnectIds = <String>{};
  final _deferredEditConnectIds = <String>{};

  MachineLoadResult get machineLoad => _machineLoad;
  KnownHostLoadResult get knownHostLoad => _knownHostLoad;
  KeyLoadResult get keyLoad => _keyLoad;
  CredentialLoadResult get credentialLoad => _credentialLoad;
  @override
  List<MachineProfile> get machines => _machineLoad.machines;
  bool get isLoading => _isLoading;
  bool get machinesErrorDismissed => _machinesErrorDismissed;
  bool get keysErrorDismissed => _keysErrorDismissed;
  bool get credentialsErrorDismissed => _credentialsErrorDismissed;
  String? get focusedMachineId => _focusedMachineId;
  DateTime now() => _now();

  bool get canAddMachine => !_isLoading && !_machineLoad.isBlocked;

  bool get areAllConnectionsBlockedByKnownHosts =>
      _knownHostLoad.isWholeBlobCorrupt || _knownHostLoad.isLocked;

  bool get areKeyConnectionsBlocked => _keyLoad.status.isBlocked;
  int get sessionSecretCount => coordinator.sessionCredentialCache.secretCount;
  bool get hasSessionSecrets => sessionSecretCount > 0;
  bool get areCredentialConnectionsBlocked => _credentialLoad.status.isBlocked;

  bool isProfileBlockedByAuthStores(MachineProfile machine) =>
      switch (machine.authMode) {
        AuthMode.tailscaleSsh => false,
        AuthMode.privateKey => areKeyConnectionsBlocked,
        AuthMode.password =>
          machine.rememberPassword && areCredentialConnectionsBlocked,
      };

  bool get areAllConfiguredHostsBlockedByAuthStores =>
      machines.isNotEmpty && machines.every(isProfileBlockedByAuthStores);

  /// Whether `/feed` can open: a host exists and neither storage nor every
  /// host's known_hosts / auth store blocks the connections.
  bool get isFeedAvailable =>
      machines.isNotEmpty &&
      !_machineLoad.isBlocked &&
      !areAllConnectionsBlockedByKnownHosts &&
      !areAllConfiguredHostsBlockedByAuthStores;

  bool isConnectionBlocked(MachineProfile machine) =>
      _machineLoad.isBlocked ||
      areAllConnectionsBlockedByKnownHosts ||
      isProfileBlockedByAuthStores(machine);

  bool get canReconnectAll =>
      !_isLoading &&
      !_machineLoad.isBlocked &&
      !areAllConnectionsBlockedByKnownHosts &&
      machines.any((machine) => !isProfileBlockedByAuthStores(machine));

  Set<String> get visibleQuarantinedPins => _knownHostLoad
      .quarantinedHostPortKeys
      .difference(_dismissedQuarantinedPins);

  @override
  void addListener(void Function() listener) {
    if (_disposed) return;
    _listeners.add(listener);
  }

  @override
  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void _notify() {
    if (_disposed) return;
    for (final listener in List<void Function()>.from(_listeners)) {
      try {
        listener();
      } catch (_) {
        // Isolate failing UI listeners so committed storage & transport state stay consistent.
      }
    }
  }

  /// Loads the stores and dispatches eligible startup auto-connects.
  Future<void> initialize() async {
    await reloadStores(connectAuto: true, resetDismissals: true);
  }

  /// Retries loading blocked stores without reconnecting machines that were
  /// manually disconnected after startup auto-connect already ran (§3.4, §6).
  Future<void> retryBlockedRead() async {
    await reloadStores(connectAutoIfPending: true, resetDismissals: false);
  }

  /// Reloads the encrypted stores under the coordinator lock.
  Future<void> reloadStores({
    bool connectAuto = false,
    bool connectAutoIfPending = false,
    bool resetDismissals = false,
  }) async {
    if (connectAuto || connectAutoIfPending) {
      _startupAutoConnectRequested = true;
    }
    final snapshot = await coordinator.loadAll();
    if (_disposed) return;

    _machineLoad = snapshot.machines;
    _knownHostLoad = snapshot.knownHosts;
    _keyLoad = snapshot.keys;
    _credentialLoad = snapshot.credentials;
    if (resetDismissals ||
        _credentialLoad.status != AuthStoreStatus.quarantined) {
      _credentialsErrorDismissed = false;
    }
    _isLoading = false;
    if (resetDismissals || _keyLoad.status != AuthStoreStatus.quarantined) {
      _keysErrorDismissed = false;
    }
    if (resetDismissals) {
      _machinesErrorDismissed = false;
      _dismissedQuarantinedPins.clear();
    } else {
      _dismissedQuarantinedPins.retainAll(
        _knownHostLoad.quarantinedHostPortKeys,
      );
    }

    _flushPendingConnectionsIfReady();
    _notify();
  }

  void _flushPendingConnectionsIfReady() {
    if (_machineLoad.isBlocked) return;
    if (_startupAutoConnectRequested && !_startupAutoConnectSeeded) {
      _startupAutoConnectSeeded = true;
      _pendingStartupAutoConnectIds.addAll(
        machines
            .where((machine) => machine.autoConnect)
            .map((machine) => machine.id),
      );
    }
    if (areAllConnectionsBlockedByKnownHosts || !transportPool.isActive) return;

    for (final id in _pendingStartupAutoConnectIds.toList()) {
      final machine = machineById(id);
      // The pool's default state also uses userDisconnected. Explicit user
      // actions remove pending IDs directly, including before an actor exists.
      if (machine == null || !machine.autoConnect) {
        _pendingStartupAutoConnectIds.remove(id);
      } else if (!isProfileBlockedByAuthStores(machine)) {
        _pendingStartupAutoConnectIds.remove(id);
        transportPool.connectMachine(
          machine,
          bufferUntilSyncComplete: bufferUntilSyncComplete,
          isAutoConnect: true,
        );
      }
    }
    for (final id in _deferredEditConnectIds.toList()) {
      final machine = machineById(id);
      if (machine != null && isProfileBlockedByAuthStores(machine)) continue;
      _deferredEditConnectIds.remove(id);
      if (machine != null && !_isUserDisconnected(id)) {
        transportPool.updateMachineProfile(machine, reconnectIfActive: true);
      }
    }
  }

  bool _isUserDisconnected(String machineId) {
    final current = stateFor(machineId);
    return current.phase == ConnectionPhase.disconnected &&
        current.intent == ConnectionIntent.userDisconnected;
  }

  void _removePendingConnection(String machineId) {
    _pendingStartupAutoConnectIds.remove(machineId);
    _deferredEditConnectIds.remove(machineId);
  }

  Future<void> refreshKnownHostsOnly() async {
    try {
      if ((_startupAutoConnectRequested && !_startupAutoConnectSeeded) ||
          _pendingStartupAutoConnectIds.isNotEmpty ||
          _deferredEditConnectIds.isNotEmpty) {
        // Deferred connections need a fresh auth-store status as well as a pin.
        await reloadStores();
        return;
      }
      final khResult = await coordinator.coordinatorLock.run(
        knownHostRepository.load,
      );
      if (_disposed) return;
      _knownHostLoad = khResult;
      _dismissedQuarantinedPins.retainAll(khResult.quarantinedHostPortKeys);
      _notify();
    } catch (_) {
      // Keep previous snapshot; errors surface via store calls/banners.
    }
  }

  void _onTransportStateChanged(MachineTransportState state) {
    if (_disposed) return;
    if (state.machineId == _focusedMachineId &&
        (state.phase == ConnectionPhase.connected ||
            (state.phase == ConnectionPhase.disconnected &&
                state.intent == ConnectionIntent.userDisconnected) ||
            (state.phase == ConnectionPhase.error &&
                state.error?.kind !=
                    HerdrTransportErrorKind.hostKeyMismatch))) {
      _focusedMachineId = null;
    }
    // Keep Diagnostics / Edit pin summaries and fail-closed banners synchronized.
    if (state.phase == ConnectionPhase.connected ||
        state.phase == ConnectionPhase.awaitingAuthCheck ||
        ((state.phase == ConnectionPhase.error ||
                state.phase == ConnectionPhase.reconnecting) &&
            (state.error?.kind ==
                    HerdrTransportErrorKind.knownHostStoreCorrupt ||
                state.error?.kind ==
                    HerdrTransportErrorKind.storageUnavailable))) {
      unawaited(refreshKnownHostsOnly());
    }
    _notify();
  }

  MachineTransportState stateFor(String machineId) =>
      transportPool.stateFor(machineId);

  int? lastMismatchHandshakeIdFor(String machineId) =>
      transportPool.lastMismatchHandshakeIdFor(machineId);

  @override
  MachineProfile? machineById(String machineId) {
    for (final m in _machineLoad.machines) {
      if (m.id == machineId) return m;
    }
    return null;
  }

  KnownHostPin? pinForHostPortKey(String hostPortKey) {
    for (final pin in _knownHostLoad.pins) {
      if (pin.hostPortKey == hostPortKey) return pin;
    }
    return null;
  }

  bool isHostPortKeyQuarantined(String hostPortKey) =>
      _knownHostLoad.quarantinedHostPortKeys.contains(hostPortKey);

  bool hasPinOrQuarantinedSync(String hostPortKey) =>
      pinForHostPortKey(hostPortKey) != null ||
      isHostPortKeyQuarantined(hostPortKey);

  List<MachineProfile> profilesSharingHostPortKey(
    String hostPortKey, {
    String? excludeMachineId,
  }) {
    return _machineLoad.machines
        .where((m) => m.hostPortKey == hostPortKey && m.id != excludeMachineId)
        .toList(growable: false);
  }

  void dismissMachinesError() {
    _machinesErrorDismissed = true;
    _notify();
  }

  void dismissKeysError() {
    _keysErrorDismissed = true;
    _notify();
  }

  void dismissCredentialsError() {
    _credentialsErrorDismissed = true;
    _notify();
  }

  void dismissQuarantinedPin(String hostPortKey) {
    _dismissedQuarantinedPins.add(hostPortKey);
    _notify();
  }

  void clearFocus() {
    if (_focusedMachineId != null) {
      _focusedMachineId = null;
      _notify();
    }
  }

  void connectInteractive(MachineProfile machine) {
    if (isConnectionBlocked(machine) || !transportPool.isActive) return;
    _removePendingConnection(machine.id);
    _focusedMachineId = machine.id;
    transportPool.connectMachine(
      machine,
      bufferUntilSyncComplete: bufferUntilSyncComplete,
      isAutoConnect: false,
    );
    _notify();
  }

  void retryInteractive(
    MachineProfile machine, {
    bool bypassStoredPassphrase = false,
  }) {
    if (isConnectionBlocked(machine) || !transportPool.isActive) return;
    _removePendingConnection(machine.id);
    _focusedMachineId = machine.id;
    transportPool.retryMachine(
      machine.id,
      profile: machine,
      bufferUntilSyncComplete: bufferUntilSyncComplete,
      bypassStoredPassphrase: bypassStoredPassphrase,
    );
    _notify();
  }

  void reconnectAll() {
    if (!canReconnectAll || !transportPool.isActive) return;
    _focusedMachineId = null;
    transportPool.reconnectAll(
      machines.where((machine) => !isProfileBlockedByAuthStores(machine)),
      bufferUntilSyncComplete: bufferUntilSyncComplete,
    );
    _notify();
  }

  TestConnectionHandle startTestConnection(
    MachineProfile profile, {
    bool? isEditing,
    bool suppressStoredAndCachedPassword = false,
    String? overridePassword,
    String? overrideKeyPassphrase,
  }) {
    final saved = machineById(profile.id);
    final request = TestConnectionRequest(
      profile,
      isEditing: isEditing ?? (saved != null),
      suppressStoredAndCachedPassword: suppressStoredAndCachedPassword,
      overridePassword: overridePassword,
      overrideKeyPassphrase: overrideKeyPassphrase,
    );
    final usesSavedPassword =
        request.isEditing &&
        profile.authMode == AuthMode.password &&
        !request.suppressesPasswordFrom(saved) &&
        (overridePassword?.isEmpty ?? true);
    if (_machineLoad.isBlocked ||
        areAllConnectionsBlockedByKnownHosts ||
        (profile.authMode == AuthMode.privateKey &&
            isProfileBlockedByAuthStores(profile)) ||
        (usesSavedPassword && areCredentialConnectionsBlocked)) {
      final authStatus = switch (profile.authMode) {
        AuthMode.privateKey => _keyLoad.status,
        AuthMode.password when usesSavedPassword => _credentialLoad.status,
        _ => AuthStoreStatus.ready,
      };
      final authCorrupt = authStatus == AuthStoreStatus.corrupt;
      final knownHostsCorrupt = _knownHostLoad.isWholeBlobCorrupt;
      throw HerdrTransportError(
        kind: authCorrupt
            ? HerdrTransportErrorKind.credentialStoreCorrupt
            : knownHostsCorrupt
            ? HerdrTransportErrorKind.knownHostStoreCorrupt
            : HerdrTransportErrorKind.storageUnavailable,
        message: 'Secure storage is unavailable for this connection test.',
        isRetryable: !authCorrupt && !knownHostsCorrupt,
      );
    }
    return transportPool.startTestConnectionRequest(request);
  }

  void respondCredential({
    required String correlationId,
    required int handshakeId,
    required int requestId,
    required String secret,
    bool remember = false,
  }) => transportPool.respondCredential(
    correlationId: correlationId,
    handshakeId: handshakeId,
    requestId: requestId,
    secret: secret,
    remember: remember,
  );

  void cancelCredential({
    required String correlationId,
    required int handshakeId,
    required int requestId,
  }) => transportPool.cancelCredential(
    correlationId: correlationId,
    handshakeId: handshakeId,
    requestId: requestId,
  );

  Future<void> clearSessionSecrets() async {
    await transportPool.clearSessionSecrets();
    _notify();
  }

  void disconnectMachine(String machineId) {
    _removePendingConnection(machineId);
    if (_focusedMachineId == machineId) {
      _focusedMachineId = null;
    }
    if (transportPool.isActive) {
      transportPool.disconnectMachine(machineId);
    }
    _notify();
  }

  Future<void> respondToHostKeyChallenge({
    required String correlationId,
    required int handshakeId,
    required bool trust,
    bool keepFocus = false,
  }) async {
    if (!trust) _removePendingConnection(correlationId);
    if (!trust || !keepFocus) {
      if (_focusedMachineId == correlationId && !trust) {
        _focusedMachineId = null;
      }
    } else {
      _focusedMachineId = correlationId;
    }
    await transportPool.respondToHostKeyChallenge(
      correlationId: correlationId,
      handshakeId: handshakeId,
      trust: trust,
    );
    await refreshKnownHostsOnly();
  }

  void cancelAuthCheck({
    required String correlationId,
    required int handshakeId,
  }) {
    _removePendingConnection(correlationId);
    if (_focusedMachineId == correlationId) {
      _focusedMachineId = null;
    }
    if (transportPool.isActive) {
      transportPool.cancelAuthCheck(
        correlationId: correlationId,
        handshakeId: handshakeId,
      );
    }
    _notify();
  }

  void resumeAuthCheck({
    required String correlationId,
    required int handshakeId,
  }) {
    if (transportPool.isActive) {
      transportPool.resumeAuthCheck(
        correlationId: correlationId,
        handshakeId: handshakeId,
      );
    }
  }

  Future<bool> launchAuthUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !isAllowedTailscaleCheckUri(uri)) {
      return false;
    }
    try {
      return await _launchExternalUrl(uri);
    } catch (_) {
      return false;
    }
  }

  Future<SaveMachineResult> saveMachine(
    MachineProfile profile, {
    bool requireExisting = false,
    TestConnectionResult? stagedTestResult,
    String? pendingPassword,
    bool clearStoredPassword = false,
    bool? stagedRememberKeyPassphrase,
    String? stagedKeyPassphrase,
  }) async {
    final wasNewAutoConnect =
        profile.autoConnect && machineById(profile.id) == null;
    final result = await coordinator.saveMachine(
      profile,
      requireExisting: requireExisting,
      stagedTestResult: stagedTestResult,
      pendingPassword: pendingPassword,
      clearStoredPassword: clearStoredPassword,
      stagedRememberKeyPassphrase: stagedRememberKeyPassphrase,
      stagedKeyPassphrase: stagedKeyPassphrase,
      bufferUntilSyncComplete: bufferUntilSyncComplete,
      onMachinesCommitted: (committedMachines) {
        if (_disposed) return;
        _machineLoad = committedMachines;
        if (wasNewAutoConnect && !isConnectionBlocked(profile)) {
          _focusedMachineId = profile.id;
        }
        _notify();
      },
    );
    if (result.previous == null &&
        result.saved.autoConnect &&
        !result.knownHostsBlocked &&
        !result.authStoreBlocked &&
        !result.deferredConnect) {
      final phase = stateFor(result.saved.id).phase;
      if (phase != ConnectionPhase.connected &&
          !(phase == ConnectionPhase.error &&
              stateFor(result.saved.id).error?.kind !=
                  HerdrTransportErrorKind.hostKeyMismatch)) {
        _focusedMachineId = result.saved.id;
      }
    } else if (_focusedMachineId == result.saved.id &&
        (result.knownHostsBlocked ||
            result.authStoreBlocked ||
            result.deferredConnect)) {
      _focusedMachineId = null;
    }
    final id = result.saved.id;
    if (result.previous == null &&
        result.saved.autoConnect &&
        (result.deferredConnect || result.authStoreBlocked)) {
      _pendingStartupAutoConnectIds.add(id);
    }
    if (!result.saved.autoConnect) _pendingStartupAutoConnectIds.remove(id);

    if (result.previous != null &&
        !_pendingStartupAutoConnectIds.contains(id)) {
      if (result.deferredConnect) {
        _deferredEditConnectIds.add(id);
      } else if (result.connectionFieldsChanged) {
        _deferredEditConnectIds.remove(id);
      }
    }
    await reloadStores(connectAuto: false, resetDismissals: false);
    return result;
  }

  Future<DeleteMachineResult> deleteMachine(String machineId) async {
    if (_focusedMachineId == machineId) {
      _focusedMachineId = null;
    }
    final result = await coordinator.deleteMachine(machineId);
    _removePendingConnection(machineId);
    await reloadStores(connectAuto: false, resetDismissals: false);
    return result;
  }

  Future<SshKeyEntry> saveNewKey({
    required String name,
    required ParsedSshKey key,
    required SshKeyOrigin origin,
    String? storedPassphrase,
  }) async {
    final entry = SshKeyEntry(
      id: MachineProfile.generateUuidV4(),
      name: name,
      keyType: key.keyType,
      fingerprintSha256: key.fingerprintSha256,
      publicKeyAuthorized: key.publicKeyAuthorized,
      isEncrypted: key.isEncrypted,
      hasStoredPassphrase: storedPassphrase != null,
      origin: origin,
      createdAt: now(),
    );
    final record = SshKeyRecord(
      entry: entry,
      privateKeyPem: key.privateKeyPem,
      storedPassphrase: storedPassphrase,
    );
    await coordinator.coordinatorLock.run(
      () => coordinator.keyRepository.save(record),
    );
    await reloadStores();
    return entry;
  }

  Future<void> renameKey(String keyId, String name) async {
    await coordinator.coordinatorLock.run(
      () => coordinator.keyRepository.rename(keyId, name),
    );
    await reloadStores();
  }

  Future<void> checkKeyDeletion(String keyId) =>
      coordinator.checkKeyDeletion(keyId);

  Future<bool> deleteKey(String keyId) async {
    final deleted = await coordinator.deleteKey(keyId);
    await reloadStores();
    return deleted;
  }

  Future<void> updatePassphrasePolicy(
    String keyId, {
    required bool remember,
    String? passphrase,
  }) async {
    await coordinator.updatePassphrasePolicy(
      keyId,
      remember: remember,
      passphrase: passphrase,
    );
    await reloadStores();
  }

  Future<bool> clearQuarantinedPassword(String machineId) async {
    final removed = await coordinator.clearQuarantinedPassword(machineId);
    await reloadStores();
    return removed;
  }

  Future<void> resetCorruptedCredentialsStore() async {
    await coordinator.resetCorruptedCredentialsStore();
    await reloadStores();
  }

  Future<void> resetCorruptedKeyStore() async {
    await coordinator.resetCorruptedKeyStore();
    await reloadStores();
  }

  Future<bool> forgetHostKey(String hostPortKey) async {
    if (_focusedMachineId != null) {
      final focused = machineById(_focusedMachineId!);
      if (focused != null && focused.hostPortKey == hostPortKey) {
        _focusedMachineId = null;
      }
    }
    final removed = await coordinator.forgetHostKey(hostPortKey);
    await reloadStores(connectAuto: false, resetDismissals: false);
    return removed;
  }

  Future<bool> clearCorruptPin(String hostPortKey) async {
    if (_focusedMachineId != null) {
      final focused = machineById(_focusedMachineId!);
      if (focused != null && focused.hostPortKey == hostPortKey) {
        _focusedMachineId = null;
      }
    }
    final removed = await coordinator.clearCorruptPin(hostPortKey);
    _dismissedQuarantinedPins.remove(hostPortKey);
    await reloadStores(connectAuto: false, resetDismissals: false);
    return removed;
  }

  Future<void> resetCorruptedKnownHosts() async {
    await coordinator.resetCorruptedKnownHosts();
    _dismissedQuarantinedPins.clear();
    await reloadStores(connectAuto: false, resetDismissals: false);
  }

  Future<void> resetCorruptedMachines() async {
    _focusedMachineId = null;
    await coordinator.resetCorruptedMachines();
    _machinesErrorDismissed = false;
    await reloadStores(connectAuto: false, resetDismissals: false);
  }

  void setAppLifecycle(TransportAppLifecycle lifecycle) {
    if (transportPool.isActive) {
      transportPool.setAppLifecycle(lifecycle);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _stateSub?.cancel();
    await _challengeSub?.cancel();
    await _authSub?.cancel();
    await _credentialCommitSub?.cancel();
    await _sessionSecretsSub?.cancel();
    _listeners.clear();
  }
}
