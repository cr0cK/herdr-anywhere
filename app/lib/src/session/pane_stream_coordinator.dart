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
  bool _singleColumnMode = true;
  List<PaneKey> _multiOpenVisibleRanked = const <PaneKey>[];
  Timer? _multiOpenDebounceTimer;

  final Map<PaneKey, _ManagedPaneSlot> _slots = <PaneKey, _ManagedPaneSlot>{};
  final Map<String, Set<PaneKey>> _openingKeysByMachine =
      <String, Set<PaneKey>>{};
  final Map<PaneKey, _DegradedSlot> _degraded = <PaneKey, _DegradedSlot>{};
  final Set<String> _reconcilingMachines = <String>{};
  final Set<String> _reconcileAgainMachines = <String>{};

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
      _multiOpenDebounceTimer?.cancel();
      _multiOpenDebounceTimer = null;
      _closeAllStreamsImmediately();
    } else {
      _reconcileAll();
    }
  }

  /// Updates whether `/feed` is actively visible (`NAV.md` §4.4).
  void setRouteActive(bool active) {
    if (_disposed || _routeActive == active) return;
    _routeActive = active;
    if (!active) {
      _multiOpenDebounceTimer?.cancel();
      _multiOpenDebounceTimer = null;
      _closeAllStreamsImmediately();
    } else {
      _reconcileAll();
    }
  }

  /// Switches between single-column Proposal D target selection and
  /// Landscape/Tablet target selection.
  void setSingleColumnMode(bool isSingleColumn) {
    if (_disposed || _singleColumnMode == isSingleColumn) return;
    _singleColumnMode = isSingleColumn;
    _multiOpenDebounceTimer?.cancel();
    _multiOpenDebounceTimer = null;
    _reconcileAll();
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
    if (_listEquals(_multiOpenVisibleRanked, next)) return;
    _multiOpenVisibleRanked = next;

    if (!_singleColumnMode ||
        sessionStore.snappedPaneKey != null ||
        sessionStore.expandedPaneKeys.isEmpty) {
      return;
    }

    _multiOpenDebounceTimer?.cancel();
    _multiOpenDebounceTimer = null;
    if (immediate || multiOpenDebounce <= Duration.zero) {
      _reconcileAll();
    } else {
      _multiOpenDebounceTimer = Timer(multiOpenDebounce, () {
        _multiOpenDebounceTimer = null;
        if (!_disposed) _reconcileAll();
      });
    }
  }

  /// Retries opening a degraded stream on user tap (`STREAM DEGRADED` or `REFRESH`).
  void retryStream(PaneKey key) {
    if (_disposed || key.isTombstone) return;
    final removed = _degraded.remove(key) != null;
    if (removed) {
      _notify();
    }
    _reconcileMachine(key.machineId);
  }

  void _onStoreChanged() {
    if (_disposed) return;
    // Clear stale degradation markers whenever a host disconnects or advances
    // to a new connectionGeneration so reconnect (`syncPhase == live`) retries.
    var degradedCleared = false;
    for (final key in _degraded.keys.toList()) {
      final session = sessionStore.stateFor(key.machineId);
      final degraded = _degraded[key]!;
      if (session == null ||
          session.connectionGeneration != degraded.connectionGeneration ||
          session.syncPhase != SessionSyncPhase.live) {
        _degraded.remove(key);
        degradedCleared = true;
      }
    }
    if (degradedCleared) {
      _notify();
    }
    _reconcileAll();
  }

  Map<String, List<PaneKey>> _computeDesiredTargetsByMachine() {
    final result = <String, List<PaneKey>>{};
    if (isPausedOrInactive) return result;

    final rawCandidates = <PaneKey>[];
    if (_singleColumnMode) {
      final snapped = sessionStore.snappedPaneKey;
      if (snapped != null) {
        rawCandidates.add(snapped);
      } else if (sessionStore.expandedPaneKeys.isNotEmpty) {
        if (_multiOpenVisibleRanked.isNotEmpty) {
          for (final key in _multiOpenVisibleRanked) {
            if (sessionStore.expandedPaneKeys.contains(key)) {
              rawCandidates.add(key);
            }
          }
        } else {
          rawCandidates.addAll(sessionStore.expandedPaneKeys);
        }
      }
    } else {
      final left = sessionStore.focusedDetailPaneKey;
      final right = sessionStore.dualRightPaneKey;
      if (left != null) rawCandidates.add(left);
      if (right != null && right != left) rawCandidates.add(right);
    }

    for (final key in rawCandidates) {
      if (key.isTombstone) continue;
      if (sessionStore.closedPaneTombstones.containsKey(key)) continue;
      final session = sessionStore.stateFor(key.machineId);
      final transport = transportPool.stateFor(key.machineId);
      if (session == null ||
          transport.phase != ConnectionPhase.connected ||
          session.syncPhase != SessionSyncPhase.live) {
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
    final machinesToProcess = <String>{
      ...desiredByMachine.keys,
      ..._slots.keys.map((k) => k.machineId),
      ..._openingKeysByMachine.keys,
    };

    // First close any unwanted slots on machines that are NOT opening a
    // replacement on that same machine (e.g. cross-host swaps or folds).
    var closedAny = false;
    for (final machineId in machinesToProcess) {
      final desired = desiredByMachine[machineId] ?? const <PaneKey>[];
      final session = sessionStore.stateFor(machineId);
      final transport = transportPool.stateFor(machineId);
      final isLive =
          session != null &&
          transport.phase == ConnectionPhase.connected &&
          session.syncPhase == SessionSyncPhase.live;
      final currentGen = session?.connectionGeneration ?? -1;

      if (!isLive) {
        for (final entry in _slots.entries.toList()) {
          if (entry.key.machineId == machineId) {
            _slots.remove(entry.key);
            _closeLocalSlot(entry.value, notifyCloseRemote: false);
            closedAny = true;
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
          closedAny = true;
        }
      }

      // If no entering keys need a `replacesGeneration` on this machine,
      // close excess leaving slots immediately so cross-host swaps free the
      // old host's slot before opening on the target host.
      final enteringCount = desired.where((k) {
        if (_slots.containsKey(k)) return false;
        final deg = _degraded[k];
        return deg == null || deg.connectionGeneration != currentGen;
      }).length;
      if (enteringCount == 0) {
        for (final entry in _slots.entries.toList()) {
          if (entry.key.machineId == machineId &&
              !desired.contains(entry.key)) {
            _slots.remove(entry.key);
            _closeLocalSlot(entry.value, notifyCloseRemote: true);
            closedAny = true;
          }
        }
      }
    }
    if (closedAny) _notify();

    for (final machineId in machinesToProcess) {
      unawaited(_reconcileMachine(machineId));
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
        final desiredByMachine = _computeDesiredTargetsByMachine();
        final desired = desiredByMachine[machineId] ?? const <PaneKey>[];
        final session = sessionStore.stateFor(machineId);
        final transport = transportPool.stateFor(machineId);
        final isLive =
            !isPausedOrInactive &&
            session != null &&
            transport.phase == ConnectionPhase.connected &&
            session.syncPhase == SessionSyncPhase.live &&
            transportPool.isActive;

        if (!isLive) {
          var changed = false;
          for (final entry in _slots.entries.toList()) {
            if (entry.key.machineId == machineId) {
              _slots.remove(entry.key);
              _closeLocalSlot(entry.value, notifyCloseRemote: false);
              changed = true;
            }
          }
          if (changed) _notify();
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

        var changed = false;
        // Pair entering keys with leaving slots via `replacesGeneration` first.
        while (entering.isNotEmpty) {
          final targetKey = entering.first;
          final currentMachineCount = _slots.values
              .where((s) => s.key.machineId == machineId && !s.closed)
              .length;

          _ManagedPaneSlot? toReplace;
          if (leaving.isNotEmpty) {
            toReplace = leaving.removeAt(0);
            _slots.remove(toReplace.key);
            _closeLocalSlot(toReplace, notifyCloseRemote: false);
            changed = true;
          } else if (currentMachineCount >= 2) {
            break;
          }

          entering.removeAt(0);
          final openingSet = _openingKeysByMachine.putIfAbsent(
            machineId,
            () => <PaneKey>{},
          );
          openingSet.add(targetKey);
          if (changed) {
            _notify();
            changed = false;
          }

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

            // Verify ownership & desired state after await.
            final postDesired =
                _computeDesiredTargetsByMachine()[machineId] ??
                const <PaneKey>[];
            final postSession = sessionStore.stateFor(machineId);
            final postTransport = transportPool.stateFor(machineId);
            final stillValid =
                !isPausedOrInactive &&
                postSession != null &&
                postTransport.phase == ConnectionPhase.connected &&
                postSession.syncPhase == SessionSyncPhase.live &&
                postSession.connectionGeneration == currentGen &&
                handle.connectionGeneration == currentGen &&
                postDesired.contains(targetKey) &&
                !_slots.containsKey(targetKey);

            if (!stillValid) {
              try {
                handle.close();
              } catch (_) {}
              _reconcileAgainMachines.add(machineId);
              continue;
            }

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
          } catch (e) {
            openingSet.remove(targetKey);
            final postSession = sessionStore.stateFor(machineId);
            final postTransport = transportPool.stateFor(machineId);
            final sameGenLive =
                !isPausedOrInactive &&
                postSession != null &&
                postTransport.phase == ConnectionPhase.connected &&
                postSession.syncPhase == SessionSyncPhase.live &&
                postSession.connectionGeneration == currentGen;
            if (sameGenLive) {
              _degraded[targetKey] = _DegradedSlot(
                connectionGeneration: currentGen,
                error: e,
              );
              _notify();
            }
          }
        }

        // Close any leftover leaving slots that were not replaced.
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
        _degraded[slot.key] = _DegradedSlot(
          connectionGeneration: slot.connectionGeneration,
          error: error,
        );
        _notify();
        if (wasPendingAck &&
            error is HerdrRpcError &&
            (error.code == 'pane_not_found' || error.code == 'not_found')) {
          unawaited(_verifyPreAckNotFound(slot.key, slot.connectionGeneration));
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
  ) async {
    if (_disposed) return;
    await sessionStore.reconcileMachineNow(key.machineId);
    if (_disposed) return;
    final state = sessionStore.stateFor(key.machineId);
    if (state == null ||
        state.syncPhase != SessionSyncPhase.live ||
        state.connectionGeneration != connectionGeneration) {
      return;
    }
    if (state.snapshot?.paneById(key.paneId) == null) {
      sessionStore.markPaneClosed(key);
      return;
    }
    try {
      await transportPool.readPaneOutput(key.machineId, paneId: key.paneId);
    } on HerdrRpcError catch (e) {
      if (_disposed) return;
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
    _multiOpenDebounceTimer?.cancel();
    _multiOpenDebounceTimer = null;
    sessionStore.removeListener(_onStoreChanged);
    _closeAllStreamsImmediately();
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
