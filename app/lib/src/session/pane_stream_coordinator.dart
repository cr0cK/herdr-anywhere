/// Pure-Dart targeted pane subscription stream coordinator (`max 2` per machine)
/// implementing [PaneStreamOwnership] per `NAV.md` §2.2, §4.3, and §4.4.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import 'session_models.dart';
import 'session_store_controller.dart';

/// Late-binding [PaneStreamOwnership] proxy so [SessionStoreController] can be
/// instantiated before [PaneStreamCoordinator] while still consulting live
/// stream ownership on every event.
final class DelegatingPaneStreamOwnership implements PaneStreamOwnership {
  PaneStreamOwnership? delegate;

  @override
  bool isOwnedStream(
    String machineId,
    int connectionGeneration,
    int streamGeneration,
  ) {
    return delegate?.isOwnedStream(
          machineId,
          connectionGeneration,
          streamGeneration,
        ) ??
        false;
  }

  @override
  bool hasActiveStatusStream(
    String machineId,
    int connectionGeneration,
    String paneId,
  ) {
    return delegate?.hasActiveStatusStream(
          machineId,
          connectionGeneration,
          paneId,
        ) ??
        false;
  }
}

/// Lifecycle phase of a targeted pane subscription slot.
enum PaneStreamPhase { inactive, pendingAck, active, degraded }

/// Immutable status snapshot for one targeted pane subscription slot.
final class PaneStreamSlotState {
  const PaneStreamSlotState({
    this.phase = PaneStreamPhase.inactive,
    this.connectionGeneration,
    this.streamGeneration,
    this.error,
  });

  final PaneStreamPhase phase;
  final int? connectionGeneration;
  final int? streamGeneration;
  final Object? error;

  bool get isLive => phase == PaneStreamPhase.active;
  bool get isPendingAck => phase == PaneStreamPhase.pendingAck;
  bool get isDegraded => phase == PaneStreamPhase.degraded;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneStreamSlotState &&
          runtimeType == other.runtimeType &&
          phase == other.phase &&
          connectionGeneration == other.connectionGeneration &&
          streamGeneration == other.streamGeneration &&
          error == other.error;

  @override
  int get hashCode =>
      Object.hash(phase, connectionGeneration, streamGeneration, error);
}

final class _ManagedPaneSlot {
  _ManagedPaneSlot({
    required this.key,
    required this.connectionGeneration,
    required this.streamGeneration,
    required this.handle,
  });

  final PaneKey key;
  final int connectionGeneration;
  final int streamGeneration;
  final PaneSubscriptionHandle handle;
  PaneStreamPhase phase = PaneStreamPhase.pendingAck;
  // Cancelled in _closeLocalSlot / _onSlotEvent / _onSlotStreamError.
  // ignore: cancel_subscriptions
  StreamSubscription<PaneSubscriptionEvent>? sub;
  bool locallyClosed = false;
  bool closed = false;
}

final class _DegradedSlot {
  const _DegradedSlot({
    required this.connectionGeneration,
    required this.error,
  });

  final int connectionGeneration;
  final Object error;
}

/// Coordinates targeted `events.subscribe` streams (`pane.agent_status_changed`
/// + `pane.scroll_changed`) strictly within `SSH.md` §3.3's `max 2` per-machine
/// bound across Proposal D accordions, Landscape split, and Tablet dual-pane.
final class PaneStreamCoordinator implements PaneStreamOwnership {
  PaneStreamCoordinator({
    required this.sessionStore,
    required this.transportPool,
    this.multiOpenDebounce = const Duration(milliseconds: 150),
  }) {
    sessionStore.addPaneMoveListener(_onPaneMoved);
    sessionStore.addListener(_onStoreChanged);
    _reconcileAll();
  }

  final SessionStoreController sessionStore;
  final TransportPoolController transportPool;
  final Duration multiOpenDebounce;

  final List<void Function()> _listeners = <void Function()>[];
  bool _disposed = false;
  bool _lifecyclePaused = false;
  bool _routeActive = true;
  Object? _activeRouteOwner;
  int _reconcileEpoch = 0;
  bool _singleColumnMode = true;
  bool _requireViewportMeasurement = false;
  bool _pendingHasMeasured = false;
  bool _appliedHasMeasured = false;
  List<PaneKey> _pendingMultiOpenRanked = const <PaneKey>[];
  List<PaneKey> _appliedMultiOpenRanked = const <PaneKey>[];
  Timer? _multiOpenDebounceTimer;

  final Map<PaneKey, _ManagedPaneSlot> _slots = <PaneKey, _ManagedPaneSlot>{};
  final Map<String, Set<PaneKey>> _openingKeysByMachine =
      <String, Set<PaneKey>>{};
  final Map<PaneKey, _DegradedSlot> _degraded = <PaneKey, _DegradedSlot>{};
  final Map<PaneKey, Future<PaneReadResult>> _inFlightReadsByKey =
      <PaneKey, Future<PaneReadResult>>{};
  final Map<PaneKey, int> _slotAttemptTokens = <PaneKey, int>{};
  int _attemptEpochSeq = 0;
  final Set<String> _reconcilingMachines = <String>{};
  final Set<String> _reconcileAgainMachines = <String>{};
  bool _batchingReconcileNotifications = false;
  bool _pendingBatchNotify = false;

  void _emitReconcileNotify() {
    if (_batchingReconcileNotifications) {
      _pendingBatchNotify = true;
      return;
    }
    _notify();
  }

  int _currentAttemptToken(PaneKey key) => _slotAttemptTokens[key] ?? 0;

  int _ensureAttemptToken(PaneKey key) =>
      _slotAttemptTokens.putIfAbsent(key, () => ++_attemptEpochSeq);

  void _bumpAttemptToken(PaneKey key) {
    _slotAttemptTokens[key] = ++_attemptEpochSeq;
  }

  /// Returns an active single-flight `pane.read` future for [key], if any.
  Future<PaneReadResult>? pendingReadFor(PaneKey key) =>
      _inFlightReadsByKey[key];

  /// Executes [invoke] under a per-(machineId, paneId) single-flight gate.
  Future<PaneReadResult> runSingleFlightRead(
    PaneKey key,
    Future<PaneReadResult> Function() invoke,
  ) {
    final existing = _inFlightReadsByKey[key];
    if (existing != null) return existing;
    late final Future<PaneReadResult> tracked;
    tracked = invoke().whenComplete(() {
      if (identical(_inFlightReadsByKey[key], tracked)) {
        _inFlightReadsByKey.remove(key);
      }
    });
    _inFlightReadsByKey[key] = tracked;
    return tracked;
  }

  void addListener(void Function() listener) {
    if (_disposed) return;
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void _notify() {
    if (_disposed) return;
    for (final listener in List<void Function()>.from(_listeners)) {
      try {
        listener();
      } catch (_) {}
    }
  }

  bool get isPausedOrInactive => _disposed || _lifecyclePaused || !_routeActive;

  /// Current slot status for [key] (`inactive`, `pendingAck`, `active`, or `degraded`).
  PaneStreamSlotState slotStateFor(PaneKey key) {
    if (key.isTombstone) return const PaneStreamSlotState();
    final slot = _slots[key];
    if (slot != null && !slot.closed) {
      return PaneStreamSlotState(
        phase: slot.phase,
        connectionGeneration: slot.connectionGeneration,
        streamGeneration: slot.streamGeneration,
      );
    }
    final degraded = _degraded[key];
    if (degraded != null) {
      final currentGen = sessionStore
          .stateFor(key.machineId)
          ?.connectionGeneration;
      if (currentGen == degraded.connectionGeneration) {
        return PaneStreamSlotState(
          phase: PaneStreamPhase.degraded,
          connectionGeneration: degraded.connectionGeneration,
          error: degraded.error,
        );
      }
    }
    return const PaneStreamSlotState();
  }

  /// Summarizes live `active` streams for Tablet `TAB-DUAL-TERM` `STREAMS X/2`.
  ({int activeCount, bool anyDegraded}) dualPaneStreamSummary(
    PaneKey? leftKey,
    PaneKey? rightKey,
  ) {
    var activeCount = 0;
    var anyDegraded = false;
    for (final key in <PaneKey?>[leftKey, rightKey]) {
      if (key == null || key.isTombstone) continue;
      final state = slotStateFor(key);
      if (state.isLive) activeCount++;
      if (state.isDegraded) anyDegraded = true;
    }
    return (activeCount: activeCount, anyDegraded: anyDegraded);
  }

  @override
  bool isOwnedStream(
    String machineId,
    int connectionGeneration,
    int streamGeneration,
  ) {
    if (_disposed) return false;
    for (final slot in _slots.values) {
      if (!slot.closed &&
          !slot.locallyClosed &&
          slot.key.machineId == machineId &&
          slot.connectionGeneration == connectionGeneration &&
          slot.streamGeneration == streamGeneration) {
        return true;
      }
    }
    return false;
  }

  @override
  bool hasActiveStatusStream(
    String machineId,
    int connectionGeneration,
    String paneId,
  ) {
    if (_disposed) return false;
    final slot = _slots[PaneKey(machineId, paneId)];
    return slot != null &&
        !slot.closed &&
        !slot.locallyClosed &&
        slot.phase == PaneStreamPhase.active &&
        slot.connectionGeneration == connectionGeneration;
  }

  /// Updates app pause/detach state (`NAV.md` §4.4).
  void setLifecyclePaused(bool paused) {
    if (_disposed || _lifecyclePaused == paused) return;
    _lifecyclePaused = paused;
    if (paused) {
      _reconcileEpoch++;
      _multiOpenDebounceTimer?.cancel();
      _multiOpenDebounceTimer = null;
      _closeAllStreamsImmediately();
    } else {
      _reconcileAll();
    }
  }

  /// Updates whether `/feed` is actively visible (`NAV.md` §4.4).
  ///
  /// When [owner] is supplied, an outgoing route's deactivation cannot clobber
  /// a newly mounted replacement route that already acquired ownership.
  void setRouteActive(bool active, {Object? owner}) {
    if (_disposed) return;
    if (active) {
      final ownerChanged =
          owner != null && !identical(_activeRouteOwner, owner);
      _activeRouteOwner = owner;
      if (_routeActive && !ownerChanged) return;
      _routeActive = true;
      _reconcileAll();
      return;
    }

    if (owner != null &&
        _activeRouteOwner != null &&
        !identical(_activeRouteOwner, owner)) {
      return;
    }
    _activeRouteOwner = null;
    if (!_routeActive) return;
    _routeActive = false;
    _reconcileEpoch++;
    _multiOpenDebounceTimer?.cancel();
    _multiOpenDebounceTimer = null;
    _closeAllStreamsImmediately();
  }

  bool _isLayoutSlotActive(PaneKey key) {
    if (_singleColumnMode) {
      if (_effectiveFullscreenKey() == key) {
        return true;
      }
      return sessionStore.expandedPaneKeys.contains(key) &&
          _isVisibleInActiveFeedScope(key);
    }
    return sessionStore.focusedDetailPaneKey == key ||
        sessionStore.dualRightPaneKey == key;
  }

  bool _pruneInactiveSlotState() {
    var degradedChanged = false;
    // Clear stale degradation markers on generation changes, non-live hosts,
    // OR when the user folds/closes the navigation slot (while preserving
    // markers for accordions merely scrolled off-screen).
    for (final key in _degraded.keys.toList()) {
      final session = sessionStore.stateFor(key.machineId);
      final degraded = _degraded[key]!;
      final slotClosed = !_isLayoutSlotActive(key);
      if (slotClosed ||
          session == null ||
          session.connectionGeneration != degraded.connectionGeneration ||
          (session.syncPhase != SessionSyncPhase.live &&
              session.syncPhase != SessionSyncPhase.syncing)) {
        _degraded.remove(key);
        degradedChanged = true;
      }
    }
    final fsKey = _singleColumnMode ? _effectiveFullscreenKey() : null;
    for (final key in _slotAttemptTokens.keys.toList()) {
      if (!_isLayoutSlotActive(key) || (fsKey != null && fsKey != key)) {
        _bumpAttemptToken(key);
      }
    }
    return degradedChanged;
  }

  /// Synchronously seeds single-column vs wide layout flag before route
  /// activation without triggering listener notifications.
  void updateSingleColumnGuard(bool isSingleColumn) {
    if (_disposed) return;
    _singleColumnMode = isSingleColumn;
  }

  /// Switches between single-column Proposal D target selection and
  /// Landscape/Tablet target selection.
  void setSingleColumnMode(bool isSingleColumn) {
    if (_disposed || _singleColumnMode == isSingleColumn) return;
    _singleColumnMode = isSingleColumn;
    _multiOpenDebounceTimer?.cancel();
    _multiOpenDebounceTimer = null;
    if (_pruneInactiveSlotState()) {
      _notify();
    }
    _reconcileAll();
  }

  /// Requires explicit viewport measurement via [setMultiOpenVisibleTargets]
  /// before opening single-column multi-open streams (prevents off-screen
  /// accordions from consuming slots on Fullscreen exit before layout).
  void setRequireViewportMeasurement(bool required) {
    if (_disposed || _requireViewportMeasurement == required) return;
    _requireViewportMeasurement = required;
    if (!required) {
      _reconcileAll();
    }
  }

  /// Updates the viewport-ranked visible accordions for `FEED-MULTI-OPEN`.
  ///
  /// Debounced by [multiOpenDebounce] (`150ms`) during active scrolling, or
  /// applied immediately on scroll-end / expand / fold.
  void setMultiOpenVisibleTargets(
    List<PaneKey> rankedVisibleKeys, {
    bool immediate = false,
  }) {
    if (_disposed) return;
    final next = List<PaneKey>.unmodifiable(rankedVisibleKeys);
    final wasPendingMeasured = _pendingHasMeasured;
    _pendingHasMeasured = true;

    if (!immediate && multiOpenDebounce > Duration.zero) {
      if (wasPendingMeasured && _listEquals(_pendingMultiOpenRanked, next)) {
        return;
      }
      _pendingMultiOpenRanked = next;
      if (_singleColumnMode &&
          _effectiveFullscreenKey() == null &&
          sessionStore.expandedPaneKeys.isNotEmpty) {
        _multiOpenDebounceTimer?.cancel();
        _multiOpenDebounceTimer = Timer(multiOpenDebounce, () {
          _multiOpenDebounceTimer = null;
          if (_disposed) return;
          final wasApplied = _appliedHasMeasured;
          _appliedHasMeasured = true;
          if (!wasApplied ||
              !_listEquals(_appliedMultiOpenRanked, _pendingMultiOpenRanked)) {
            _appliedMultiOpenRanked = _pendingMultiOpenRanked;
            _reconcileAll();
          }
        });
      }
      return;
    }

    _multiOpenDebounceTimer?.cancel();
    _multiOpenDebounceTimer = null;
    final wasApplied = _appliedHasMeasured;
    _appliedHasMeasured = true;
    final pendingDiffers = !_listEquals(_appliedMultiOpenRanked, next);
    _pendingMultiOpenRanked = next;
    _appliedMultiOpenRanked = next;
    if (!wasApplied || pendingDiffers) {
      if (_singleColumnMode &&
          _effectiveFullscreenKey() == null &&
          sessionStore.expandedPaneKeys.isNotEmpty) {
        _reconcileAll();
      }
    }
  }

  /// Retries opening a degraded stream on user tap (`STREAM DEGRADED` or `REFRESH`).
  void retryStream(PaneKey key) {
    if (_disposed || key.isTombstone) return;
    _bumpAttemptToken(key);
    final removed = _degraded.remove(key) != null;
    if (removed) {
      _notify();
    }
    _reconcileMachine(key.machineId);
  }

  void _onPaneMoved(PaneKey from, PaneKey to) {
    if (_disposed || from == to) return;
    _appliedMultiOpenRanked = List<PaneKey>.unmodifiable([
      for (final key in _appliedMultiOpenRanked) key == from ? to : key,
    ]);
    _pendingMultiOpenRanked = List<PaneKey>.unmodifiable([
      for (final key in _pendingMultiOpenRanked) key == from ? to : key,
    ]);
    final degraded = _degraded.remove(from);
    if (degraded != null) {
      _degraded[to] = degraded;
    }
    final movedToken = _slotAttemptTokens.remove(from);
    if (movedToken != null) {
      _slotAttemptTokens[to] = movedToken;
    }
  }

  void _onStoreChanged() {
    if (_disposed) return;
    final degradedChanged = _pruneInactiveSlotState();
    if (sessionStore.expandedPaneKeys.isEmpty ||
        _effectiveFullscreenKey() != null) {
      _multiOpenDebounceTimer?.cancel();
      _multiOpenDebounceTimer = null;
      _pendingHasMeasured = false;
      _appliedHasMeasured = false;
      _pendingMultiOpenRanked = const <PaneKey>[];
      _appliedMultiOpenRanked = const <PaneKey>[];
    }
    if (degradedChanged) {
      _notify();
    }
    _reconcileAll();
  }

  PaneKey? _effectiveFullscreenKey() {
    final fullscreen = sessionStore.fullscreenPaneKey;
    if (fullscreen == null) return null;
    final explicitHostScope = sessionStore.activeHostScope;
    if (explicitHostScope != null &&
        fullscreen.machineId != explicitHostScope) {
      return null;
    }
    return fullscreen;
  }

  bool _isVisibleInActiveFeedScope(PaneKey key) {
    final hostScope = sessionStore.activeHostScope;
    if (hostScope != null && key.machineId != hostScope) return false;
    final graph = sessionStore.stateFor(key.machineId)?.snapshot;
    if (graph == null) return false;
    final pane = graph.paneById(key.paneId);
    if (pane == null) return false;
    final isAgent = graph.agentForPane(key.paneId) != null;
    final matchesView = sessionStore.activeEntityView == FeedEntityView.agents
        ? isAgent
        : !isAgent;
    if (!matchesView) return false;

    final wsScope = sessionStore.scopedWorkspaceKey;
    if (wsScope != null) {
      if (key.machineId != wsScope.machineId ||
          pane.workspaceId != wsScope.workspaceId) {
        return false;
      }
      if (sessionStore.activeEntityView == FeedEntityView.agents) {
        final filter = sessionStore.agentStatusFilter;
        if (filter != AgentStatusFilter.all &&
            !SessionStoreController.matchesStatusFilter(
              pane.agentStatus,
              filter,
            )) {
          return false;
        }
      }
    }
    return true;
  }

  Map<String, List<PaneKey>> _computeDesiredTargetsByMachine({
    bool allowSyncing = false,
  }) {
    final result = <String, List<PaneKey>>{};
    if (isPausedOrInactive) return result;
    final explicitHostScope = sessionStore.activeHostScope;

    final rawCandidates = <PaneKey>[];
    if (_singleColumnMode) {
      final fullscreen = _effectiveFullscreenKey();
      if (fullscreen != null) {
        rawCandidates.add(fullscreen);
      } else if (sessionStore.expandedPaneKeys.isNotEmpty) {
        if (_appliedHasMeasured) {
          for (final key in _appliedMultiOpenRanked) {
            if (sessionStore.expandedPaneKeys.contains(key) &&
                _isVisibleInActiveFeedScope(key)) {
              rawCandidates.add(key);
            }
          }
        } else if (!_requireViewportMeasurement) {
          for (final key in sessionStore.expandedPaneKeys) {
            if (_isVisibleInActiveFeedScope(key)) {
              rawCandidates.add(key);
            }
          }
        }
      }
    } else {
      final left =
          sessionStore.focusedDetailPaneKey ?? _effectiveFullscreenKey();
      final right = sessionStore.dualRightPaneKey;
      if (left != null) rawCandidates.add(left);
      if (right != null && right != left) rawCandidates.add(right);
    }

    for (final key in rawCandidates) {
      if (key.isTombstone) continue;
      if (explicitHostScope != null && key.machineId != explicitHostScope) {
        continue;
      }
      if (sessionStore.closedPaneTombstones.containsKey(key)) continue;
      final session = sessionStore.stateFor(key.machineId);
      final transport = transportPool.stateFor(key.machineId);
      final validSyncPhase =
          session != null &&
          (session.syncPhase == SessionSyncPhase.live ||
              (allowSyncing && session.syncPhase == SessionSyncPhase.syncing));
      if (transport.phase != ConnectionPhase.connected || !validSyncPhase) {
        continue;
      }
      if (session.snapshot?.paneById(key.paneId) == null) continue;
      final list = result.putIfAbsent(key.machineId, () => <PaneKey>[]);
      if (!list.contains(key) && list.length < 2) {
        list.add(key);
      }
    }
    return result;
  }

  void _closeAllStreamsImmediately() {
    var changed = false;
    for (final slot in _slots.values.toList()) {
      _closeLocalSlot(slot, notifyCloseRemote: true);
      changed = true;
    }
    _slots.clear();
    if (_degraded.isNotEmpty) {
      _degraded.clear();
      changed = true;
    }
    if (changed) _notify();
  }

  void _closeLocalSlot(
    _ManagedPaneSlot slot, {
    required bool notifyCloseRemote,
  }) {
    if (slot.closed) return;
    slot.locallyClosed = true;
    slot.closed = true;
    unawaited(slot.sub?.cancel());
    slot.sub = null;
    if (notifyCloseRemote) {
      try {
        slot.handle.close();
      } catch (_) {}
    }
  }

  void _reconcileAll() {
    if (_disposed) return;
    final desiredByMachine = _computeDesiredTargetsByMachine();
    final desiredSyncByMachine = _computeDesiredTargetsByMachine(
      allowSyncing: true,
    );
    final machinesToProcess = <String>{
      ...desiredByMachine.keys,
      ..._slots.keys.map((k) => k.machineId),
      ..._openingKeysByMachine.keys,
    };

    // First close excess leaving slots and dispatch same-machine replacements
    // within a single notification batch so listeners never observe partial
    // intermediate ownership while another outgoing accordion still reports active.
    _batchingReconcileNotifications = true;
    try {
      for (final machineId in machinesToProcess) {
        final desired = desiredByMachine[machineId] ?? const <PaneKey>[];
        final session = sessionStore.stateFor(machineId);
        final transport = transportPool.stateFor(machineId);
        final connected = transport.phase == ConnectionPhase.connected;
        final isSyncingSameConn =
            !isPausedOrInactive &&
            connected &&
            session != null &&
            session.syncPhase == SessionSyncPhase.syncing;
        final isLive =
            !isPausedOrInactive &&
            connected &&
            session != null &&
            session.syncPhase == SessionSyncPhase.live;
        final currentGen = session?.connectionGeneration ?? -1;

        if (isSyncingSameConn) {
          final syncDesired =
              desiredSyncByMachine[machineId] ?? const <PaneKey>[];
          for (final entry in _slots.entries.toList()) {
            if (entry.key.machineId == machineId) {
              final staleGen = entry.value.connectionGeneration != currentGen;
              if (staleGen || !syncDesired.contains(entry.key)) {
                _slots.remove(entry.key);
                _closeLocalSlot(entry.value, notifyCloseRemote: !staleGen);
                _pendingBatchNotify = true;
              }
            }
          }
          continue;
        }

        if (!isLive) {
          for (final entry in _slots.entries.toList()) {
            if (entry.key.machineId == machineId) {
              _slots.remove(entry.key);
              _closeLocalSlot(entry.value, notifyCloseRemote: connected);
              _pendingBatchNotify = true;
            }
          }
          continue;
        }

        // Close stale generation slots immediately.
        for (final entry in _slots.entries.toList()) {
          if (entry.key.machineId == machineId &&
              entry.value.connectionGeneration != currentGen) {
            _slots.remove(entry.key);
            _closeLocalSlot(entry.value, notifyCloseRemote: false);
            _pendingBatchNotify = true;
          }
        }

        final enteringCount = desired.where((k) {
          if (_slots.containsKey(k)) return false;
          final deg = _degraded[k];
          return deg == null || deg.connectionGeneration != currentGen;
        }).length;
        final leavingCap = _reconcilingMachines.contains(machineId)
            ? 0
            : enteringCount;
        final leavingEntries = _slots.entries
            .where(
              (e) => e.key.machineId == machineId && !desired.contains(e.key),
            )
            .toList();
        while (leavingEntries.length > leavingCap) {
          final extra = leavingEntries.removeLast();
          _slots.remove(extra.key);
          _closeLocalSlot(extra.value, notifyCloseRemote: true);
          _pendingBatchNotify = true;
        }
      }

      for (final machineId in machinesToProcess) {
        unawaited(_reconcileMachine(machineId));
      }
    } finally {
      _batchingReconcileNotifications = false;
      if (_pendingBatchNotify) {
        _pendingBatchNotify = false;
        _notify();
      }
    }
  }

  Future<void> _reconcileMachine(String machineId) async {
    if (_disposed) return;
    if (_reconcilingMachines.contains(machineId)) {
      _reconcileAgainMachines.add(machineId);
      return;
    }
    _reconcilingMachines.add(machineId);
    try {
      while (!_disposed) {
        _reconcileAgainMachines.remove(machineId);
        final epochAtStart = _reconcileEpoch;
        final desiredByMachine = _computeDesiredTargetsByMachine();
        final desired = desiredByMachine[machineId] ?? const <PaneKey>[];
        final session = sessionStore.stateFor(machineId);
        final transport = transportPool.stateFor(machineId);
        final connected = transport.phase == ConnectionPhase.connected;
        final isSyncingSameConn =
            !isPausedOrInactive &&
            connected &&
            session != null &&
            session.syncPhase == SessionSyncPhase.syncing &&
            transportPool.isActive;
        final isLive =
            !isPausedOrInactive &&
            connected &&
            session != null &&
            session.syncPhase == SessionSyncPhase.live &&
            transportPool.isActive;

        if (isSyncingSameConn) {
          // Retain same-generation active/pending slots during manual RESYNC;
          // wait for `live` before opening any new streams.
          break;
        }

        if (!isLive) {
          var changed = false;
          for (final entry in _slots.entries.toList()) {
            if (entry.key.machineId == machineId) {
              _slots.remove(entry.key);
              _closeLocalSlot(entry.value, notifyCloseRemote: connected);
              changed = true;
            }
          }
          if (changed) _emitReconcileNotify();
          break;
        }

        final currentGen = session.connectionGeneration;
        final leaving = <_ManagedPaneSlot>[];
        for (final entry in _slots.entries.toList()) {
          if (entry.key.machineId != machineId) continue;
          if (entry.value.connectionGeneration != currentGen) {
            _slots.remove(entry.key);
            _closeLocalSlot(entry.value, notifyCloseRemote: false);
            continue;
          }
          if (!desired.contains(entry.key)) {
            leaving.add(entry.value);
          }
        }

        final entering = <PaneKey>[];
        for (final key in desired) {
          if (_slots.containsKey(key)) continue;
          final deg = _degraded[key];
          if (deg != null && deg.connectionGeneration == currentGen) continue;
          entering.add(key);
        }

        if (leaving.isEmpty && entering.isEmpty) {
          break;
        }

        // Pair at most ONE entering key per loop iteration so desired, leaving,
        // pause, and generation state are always freshly recomputed after await.
        if (entering.isNotEmpty) {
          final currentMachineCount = _slots.values
              .where((s) => s.key.machineId == machineId && !s.closed)
              .length;

          _ManagedPaneSlot? toReplace;
          var slotClosed = false;
          while (leaving.length > 1) {
            final extra = leaving.removeLast();
            _slots.remove(extra.key);
            _closeLocalSlot(extra, notifyCloseRemote: true);
            slotClosed = true;
          }
          if (leaving.isNotEmpty) {
            toReplace = leaving.removeAt(0);
            _slots.remove(toReplace.key);
            _closeLocalSlot(toReplace, notifyCloseRemote: false);
            slotClosed = true;
          } else if (currentMachineCount >= 2) {
            // Reached cap without any leaving slot to replace.
            break;
          }

          final targetKey = entering.first;
          final openingSet = _openingKeysByMachine.putIfAbsent(
            machineId,
            () => <PaneKey>{},
          );
          openingSet.add(targetKey);
          if (slotClosed) {
            _emitReconcileNotify();
          }

          final openAttemptToken = _ensureAttemptToken(targetKey);
          final int? replacesGen = toReplace?.streamGeneration;
          try {
            final handle = await transportPool.openPaneSubscription(
              machineId,
              <HerdrSubscription>[
                PaneAgentStatusChangedSubscription(paneId: targetKey.paneId),
                PaneScrollChangedSubscription(paneId: targetKey.paneId),
              ],
              replacesGeneration: replacesGen,
              expectedConnectionGeneration: currentGen,
            );
            openingSet.remove(targetKey);

            // Verify ownership & desired state after await (also preserving
            // same-generation reservations if manual RESYNC began while opening).
            final postDesired =
                _computeDesiredTargetsByMachine(
                  allowSyncing: true,
                )[machineId] ??
                const <PaneKey>[];
            final postSession = sessionStore.stateFor(machineId);
            final postTransport = transportPool.stateFor(machineId);
            final validSyncPhase =
                postSession != null &&
                (postSession.syncPhase == SessionSyncPhase.live ||
                    postSession.syncPhase == SessionSyncPhase.syncing);
            final stillValid =
                !isPausedOrInactive &&
                _reconcileEpoch == epochAtStart &&
                openAttemptToken == _currentAttemptToken(targetKey) &&
                validSyncPhase &&
                postTransport.phase == ConnectionPhase.connected &&
                postSession.connectionGeneration == currentGen &&
                handle.connectionGeneration == currentGen &&
                postDesired.contains(targetKey) &&
                !_slots.containsKey(targetKey);

            if (!stillValid) {
              try {
                handle.close();
              } catch (_) {}
              continue;
            }

            _bumpAttemptToken(targetKey);
            final slot = _ManagedPaneSlot(
              key: targetKey,
              connectionGeneration: currentGen,
              streamGeneration: handle.streamGeneration,
              handle: handle,
            );
            _slots[targetKey] = slot;
            slot.sub = handle.events.listen(
              (event) => _onSlotEvent(slot, event),
              onError: (Object err) => _onSlotStreamError(slot, err),
              onDone: () => _onSlotStreamDone(slot),
            );
            _notify();
            // Loop immediately to reconcile any remaining entering/leaving slots
            // from fresh state.
            continue;
          } catch (e) {
            openingSet.remove(targetKey);
            final postDesired =
                _computeDesiredTargetsByMachine()[machineId] ??
                const <PaneKey>[];
            final postSession = sessionStore.stateFor(machineId);
            final postTransport = transportPool.stateFor(machineId);
            final sameGenLive =
                !isPausedOrInactive &&
                _reconcileEpoch == epochAtStart &&
                openAttemptToken == _currentAttemptToken(targetKey) &&
                postSession != null &&
                postTransport.phase == ConnectionPhase.connected &&
                postSession.syncPhase == SessionSyncPhase.live &&
                postSession.connectionGeneration == currentGen &&
                postDesired.contains(targetKey) &&
                _isLayoutSlotActive(targetKey);
            if (sameGenLive) {
              _degraded[targetKey] = _DegradedSlot(
                connectionGeneration: currentGen,
                error: e,
              );
              _notify();
              continue;
            }
            break;
          }
        }

        // Close any leftover leaving slots that were not replaced.
        var changed = false;
        for (final leftover in leaving) {
          _slots.remove(leftover.key);
          _closeLocalSlot(leftover, notifyCloseRemote: true);
          changed = true;
        }
        if (changed) _notify();

        if (!_reconcileAgainMachines.contains(machineId)) {
          break;
        }
      }
    } finally {
      _reconcilingMachines.remove(machineId);
      if (_reconcileAgainMachines.remove(machineId) && !_disposed) {
        unawaited(_reconcileMachine(machineId));
      }
    }
  }

  void _onSlotEvent(_ManagedPaneSlot slot, PaneSubscriptionEvent event) {
    if (_disposed || slot.closed || slot.locallyClosed) return;
    if (!identical(_slots[slot.key], slot)) return;
    if (event.connectionGeneration != slot.connectionGeneration ||
        event.streamGeneration != slot.streamGeneration) {
      return;
    }

    switch (event) {
      case PaneSubscriptionStarted():
        if (slot.phase != PaneStreamPhase.active) {
          slot.phase = PaneStreamPhase.active;
          _notify();
        }
      case PaneSubscriptionData():
        break;
      case PaneSubscriptionError(:final error):
        final wasPendingAck = slot.phase == PaneStreamPhase.pendingAck;
        _slots.remove(slot.key);
        slot.closed = true;
        unawaited(slot.sub?.cancel());
        slot.sub = null;
        final syncPhase = sessionStore.stateFor(slot.key.machineId)?.syncPhase;
        if (syncPhase == SessionSyncPhase.syncing) {
          // Wait for RESYNC to finish (`live`) so the host either reconciles
          // and reopens cleanly or drops/tombstones the closed pane.
          _notify();
          return;
        }
        _degraded[slot.key] = _DegradedSlot(
          connectionGeneration: slot.connectionGeneration,
          error: error,
        );
        _notify();
        if (wasPendingAck &&
            error is HerdrRpcError &&
            (error.code == 'pane_not_found' || error.code == 'not_found')) {
          _bumpAttemptToken(slot.key);
          unawaited(
            _verifyPreAckNotFound(
              slot.key,
              slot.connectionGeneration,
              _currentAttemptToken(slot.key),
              _reconcileEpoch,
            ),
          );
        }
      case PaneSubscriptionClosed():
        _slots.remove(slot.key);
        slot.closed = true;
        unawaited(slot.sub?.cancel());
        slot.sub = null;
        final desired =
            _computeDesiredTargetsByMachine()[slot.key.machineId] ??
            const <PaneKey>[];
        final session = sessionStore.stateFor(slot.key.machineId);
        if (!isPausedOrInactive &&
            session != null &&
            session.syncPhase == SessionSyncPhase.live &&
            session.connectionGeneration == slot.connectionGeneration &&
            desired.contains(slot.key)) {
          _degraded[slot.key] = _DegradedSlot(
            connectionGeneration: slot.connectionGeneration,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.unexpectedEof,
              message: 'Targeted pane stream closed unexpectedly.',
              isRetryable: true,
            ),
          );
        }
        _notify();
    }
  }

  void _onSlotStreamError(_ManagedPaneSlot slot, Object error) {
    if (_disposed || slot.closed || slot.locallyClosed) return;
    if (!identical(_slots[slot.key], slot)) return;
    _slots.remove(slot.key);
    slot.closed = true;
    unawaited(slot.sub?.cancel());
    slot.sub = null;
    _degraded[slot.key] = _DegradedSlot(
      connectionGeneration: slot.connectionGeneration,
      error: error,
    );
    _notify();
  }

  void _onSlotStreamDone(_ManagedPaneSlot slot) {
    if (_disposed || slot.closed || slot.locallyClosed) return;
    if (!identical(_slots[slot.key], slot)) return;
    _slots.remove(slot.key);
    slot.closed = true;
    slot.sub = null;
    _notify();
  }

  Future<void> _verifyPreAckNotFound(
    PaneKey key,
    int connectionGeneration,
    int attemptToken,
    int reconcileEpoch,
  ) async {
    bool isStillValidVerifier() {
      final fsKey = _singleColumnMode ? _effectiveFullscreenKey() : null;
      if (_disposed ||
          isPausedOrInactive ||
          reconcileEpoch != _reconcileEpoch ||
          attemptToken != _currentAttemptToken(key) ||
          (fsKey != null && fsKey != key) ||
          !_isLayoutSlotActive(key)) {
        return false;
      }
      final existingSlot = _slots[key];
      if (existingSlot != null &&
          !existingSlot.closed &&
          existingSlot.phase == PaneStreamPhase.active) {
        return false;
      }
      final s = sessionStore.stateFor(key.machineId);
      final t = transportPool.stateFor(key.machineId);
      return s != null &&
          t.phase == ConnectionPhase.connected &&
          s.syncPhase == SessionSyncPhase.live &&
          s.connectionGeneration == connectionGeneration;
    }

    if (!isStillValidVerifier()) return;
    await sessionStore.reconcileMachineNow(key.machineId);
    if (!isStillValidVerifier()) return;

    final state = sessionStore.stateFor(key.machineId)!;
    if (state.snapshot?.paneById(key.paneId) == null) {
      sessionStore.markPaneClosed(key);
      return;
    }

    // Do not reuse a stale read started before this verification mount;
    // wait for any prior flight to drain, then issue a fresh single-flight read.
    final priorFlight = pendingReadFor(key);
    if (priorFlight != null) {
      try {
        await priorFlight;
      } catch (_) {}
      if (!isStillValidVerifier()) return;
      final afterDrain = sessionStore.stateFor(key.machineId)!;
      if (afterDrain.snapshot?.paneById(key.paneId) == null) {
        sessionStore.markPaneClosed(key);
        return;
      }
    }

    try {
      await runSingleFlightRead(
        key,
        () => transportPool.readPaneOutput(key.machineId, paneId: key.paneId),
      );
    } on HerdrRpcError catch (e) {
      if (!isStillValidVerifier()) return;
      if (e.code == 'pane_not_found' || e.code == 'not_found') {
        sessionStore.markPaneClosed(key);
      }
    } catch (_) {
      // Leave STREAM_DEGRADED + pane.read active.
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _reconcileEpoch++;
    _multiOpenDebounceTimer?.cancel();
    _multiOpenDebounceTimer = null;
    sessionStore.removeListener(_onStoreChanged);
    sessionStore.removePaneMoveListener(_onPaneMoved);
    _closeAllStreamsImmediately();
    _inFlightReadsByKey.clear();
    _slotAttemptTokens.clear();
    _listeners.clear();
  }

  static bool _listEquals(List<PaneKey> a, List<PaneKey> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
