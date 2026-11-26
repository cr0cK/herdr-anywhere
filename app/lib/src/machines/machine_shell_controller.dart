/// Reactive controller bridging secure storage repositories,
/// [MachineStorageCoordinator], and [TransportPoolController] for the UI shell.
library;

import 'dart:async';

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
final class MachineShellController implements MachineProfileSource {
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
    _authSub = transportPool.authCheckChallenges.listen((_) {
      _notify();
    });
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

  final List<void Function()> _listeners = <void Function()>[];
  bool _disposed = false;

  MachineLoadResult _machineLoad = const MachineLoadResult(
    status: MachineStoreStatus.ready,
  );
  KnownHostLoadResult _knownHostLoad = const KnownHostLoadResult(
    status: KnownHostStoreStatus.ready,
  );
  bool _isLoading = true;
  bool _machinesErrorDismissed = false;
  final Set<String> _dismissedQuarantinedPins = <String>{};
  String? _focusedMachineId;
  bool _startupAutoConnectCompleted = false;
  final Map<String, bool> _deferredConnectIsNewProfile = <String, bool>{};

  MachineLoadResult get machineLoad => _machineLoad;
  KnownHostLoadResult get knownHostLoad => _knownHostLoad;
  @override
  List<MachineProfile> get machines => _machineLoad.machines;
  bool get isLoading => _isLoading;
  bool get machinesErrorDismissed => _machinesErrorDismissed;
  String? get focusedMachineId => _focusedMachineId;
  DateTime now() => _now();

  bool get canAddMachine => !_isLoading && !_machineLoad.isBlocked;

  bool get areAllConnectionsBlockedByKnownHosts =>
      _knownHostLoad.isWholeBlobCorrupt || _knownHostLoad.isLocked;

  bool get canReconnectAll =>
      !_isLoading &&
      !_machineLoad.isBlocked &&
      !areAllConnectionsBlockedByKnownHosts &&
      machines.isNotEmpty;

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

  /// Initial load of `machines` and `known_hosts`, followed by parallel
  /// `autoConnect == true` connections when both stores allow connecting.
  Future<void> initialize() async {
    await reloadStores(connectAuto: true, resetDismissals: true);
  }

  /// Retries loading blocked stores without reconnecting machines that were
  /// manually disconnected after startup auto-connect already ran (§3.4, §6).
  Future<void> retryBlockedRead() async {
    await reloadStores(connectAutoIfPending: true, resetDismissals: false);
  }

  /// Reloads both encrypted stores under the coordinator lock.
  Future<void> reloadStores({
    bool connectAuto = false,
    bool connectAutoIfPending = false,
    bool resetDismissals = false,
  }) async {
    final snapshot = await coordinator.loadAll();
    if (_disposed) return;

    _machineLoad = snapshot.machines;
    _knownHostLoad = snapshot.knownHosts;
    _isLoading = false;
    if (resetDismissals) {
      _machinesErrorDismissed = false;
      _dismissedQuarantinedPins.clear();
    } else {
      _dismissedQuarantinedPins.retainAll(
        _knownHostLoad.quarantinedHostPortKeys,
      );
    }

    final shouldAutoConnect =
        connectAuto || (connectAutoIfPending && !_startupAutoConnectCompleted);
    _flushPendingConnectionsIfReady(
      shouldAutoConnect: shouldAutoConnect,
      machinesAreFresh: true,
    );
    _notify();
  }

  void _flushPendingConnectionsIfReady({
    required bool shouldAutoConnect,
    required bool machinesAreFresh,
  }) {
    if (_machineLoad.isBlocked ||
        areAllConnectionsBlockedByKnownHosts ||
        !transportPool.isActive) {
      return;
    }
    if (shouldAutoConnect) {
      _startupAutoConnectCompleted = true;
      _deferredConnectIsNewProfile.clear();
      transportPool.connectAutoMachines(
        _machineLoad.machines,
        bufferUntilSyncComplete: bufferUntilSyncComplete,
      );
      return;
    }
    if (_deferredConnectIsNewProfile.isEmpty || !machinesAreFresh) return;

    final deferred = Map<String, bool>.of(_deferredConnectIsNewProfile);
    for (final entry in deferred.entries) {
      final machine = machineById(entry.key);
      if (machine == null) {
        if (machinesAreFresh) {
          _deferredConnectIsNewProfile.remove(entry.key);
        }
        continue;
      }
      _deferredConnectIsNewProfile.remove(entry.key);
      if (entry.value) {
        if (machine.autoConnect) {
          transportPool.connectMachine(
            machine,
            bufferUntilSyncComplete: bufferUntilSyncComplete,
            isAutoConnect: true,
          );
        }
      } else {
        final current = stateFor(machine.id);
        if (current.phase == ConnectionPhase.disconnected &&
            current.intent == ConnectionIntent.userDisconnected) {
          continue;
        }
        transportPool.updateMachineProfile(machine, reconnectIfActive: true);
      }
    }
  }

  Future<void> refreshKnownHostsOnly() async {
    try {
      final loaded = await coordinator.coordinatorLock.run(() async {
        final khLoad = await knownHostRepository.load();
        final machineLoad = _deferredConnectIsNewProfile.isNotEmpty
            ? await machineRepository.load()
            : null;
        return (khLoad, machineLoad);
      });
      if (_disposed) return;
      final (khResult, machineResult) = loaded;
      _knownHostLoad = khResult;
      _dismissedQuarantinedPins.retainAll(khResult.quarantinedHostPortKeys);
      var machinesAreFresh = false;
      if (machineResult != null) {
        _machineLoad = machineResult;
        machinesAreFresh = !machineResult.isBlocked;
      }
      _flushPendingConnectionsIfReady(
        shouldAutoConnect: false,
        machinesAreFresh: machinesAreFresh,
      );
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
    if (areAllConnectionsBlockedByKnownHosts || !transportPool.isActive) return;
    _focusedMachineId = machine.id;
    transportPool.connectMachine(
      machine,
      bufferUntilSyncComplete: bufferUntilSyncComplete,
      isAutoConnect: false,
    );
    _notify();
  }

  void retryInteractive(MachineProfile machine) {
    if (areAllConnectionsBlockedByKnownHosts || !transportPool.isActive) return;
    _focusedMachineId = machine.id;
    transportPool.retryMachine(
      machine.id,
      profile: machine,
      bufferUntilSyncComplete: bufferUntilSyncComplete,
    );
    _notify();
  }

  void reconnectAll() {
    if (!canReconnectAll || !transportPool.isActive) return;
    _focusedMachineId = null;
    transportPool.reconnectAll(
      _machineLoad.machines,
      bufferUntilSyncComplete: bufferUntilSyncComplete,
    );
    _notify();
  }

  void disconnectMachine(String machineId) {
    _deferredConnectIsNewProfile.remove(machineId);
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
    TestConnectionResult? stagedTestResult,
  }) async {
    final wasDeferredNew = _deferredConnectIsNewProfile[profile.id] == true;
    final wasNewAutoConnect =
        profile.autoConnect && machineById(profile.id) == null;
    final result = await coordinator.saveMachine(
      profile,
      stagedTestResult: stagedTestResult,
      bufferUntilSyncComplete: bufferUntilSyncComplete,
      onMachinesCommitted: (committedMachines) {
        if (_disposed) return;
        _machineLoad = committedMachines;
        if (wasNewAutoConnect && !areAllConnectionsBlockedByKnownHosts) {
          _focusedMachineId = profile.id;
        }
        _notify();
      },
    );
    if (result.previous == null &&
        result.saved.autoConnect &&
        !result.knownHostsBlocked &&
        !result.deferredConnect) {
      final phase = stateFor(result.saved.id).phase;
      if (phase != ConnectionPhase.connected &&
          !(phase == ConnectionPhase.error &&
              stateFor(result.saved.id).error?.kind !=
                  HerdrTransportErrorKind.hostKeyMismatch)) {
        _focusedMachineId = result.saved.id;
      }
    } else if (_focusedMachineId == result.saved.id &&
        (result.knownHostsBlocked || result.deferredConnect)) {
      _focusedMachineId = null;
    }
    if (result.deferredConnect) {
      _deferredConnectIsNewProfile[result.saved.id] =
          result.previous == null || wasDeferredNew;
    } else if (wasDeferredNew) {
      if (!result.saved.autoConnect) {
        _deferredConnectIsNewProfile.remove(result.saved.id);
      } else {
        // Keep new deferred profile queued until reloadStores verifies BOTH
        // machines and known_hosts under coordinatorLock and flushes if ready.
        _deferredConnectIsNewProfile[result.saved.id] = true;
      }
    } else if (result.knownHostsBlocked &&
        _deferredConnectIsNewProfile.containsKey(result.saved.id)) {
      // Keep already-deferred connection queued while known_hosts stays blocked.
    } else if (result.previous == null) {
      _deferredConnectIsNewProfile.remove(result.saved.id);
    } else {
      final prev = result.previous!;
      final connChanged =
          prev.hostPortKey != result.saved.hostPortKey ||
          prev.host != result.saved.host ||
          prev.port != result.saved.port ||
          prev.username != result.saved.username ||
          prev.sessionName != result.saved.sessionName ||
          prev.customSocketPath != result.saved.customSocketPath;
      if (connChanged) {
        _deferredConnectIsNewProfile.remove(result.saved.id);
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
    _deferredConnectIsNewProfile.remove(machineId);
    await reloadStores(connectAuto: false, resetDismissals: false);
    return result;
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
    _listeners.clear();
  }
}
