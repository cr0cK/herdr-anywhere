/// Bounded `pane.read` 20-line plain-text preview controller (`NAV.md` §4.4).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

/// Immutable state snapshot for a single `(machineId, paneId)` `pane.read` slot.
final class PanePreviewSlotState {
  const PanePreviewSlotState({
    this.lastValidResult,
    this.error,
    this.isLoading = false,
    this.isRefreshing = false,
  });

  final PaneReadResult? lastValidResult;
  final Object? error;
  final bool isLoading;
  final bool isRefreshing;

  bool get hasParseError => error is PreviewParseError;
  bool get hasTransientError => error != null && error is! PreviewParseError;
}

final class _PreviewSlotEntry {
  _PreviewSlotEntry({
    required this.key,
    required this.previewMountToken,
    this.lastObservedRevision,
  });

  final PaneKey key;
  int previewMountToken;
  int readSeq = 0;
  int? lastObservedRevision;
  int? lastFetchedGeneration;
  int? lastFetchedRevision;

  bool inFlight = false;
  Future<PaneReadResult>? sharedFlight;
  bool wasActive = false;
  bool pendingEventTrigger = false;
  bool pendingManualRefresh = false;

  Timer? debounceTimer;
  Timer? periodicTimer;

  PaneReadResult? lastValidResult;
  Object? error;
  bool isLoading = false;
  bool isRefreshing = false;

  void cancelTimers() {
    debounceTimer?.cancel();
    debounceTimer = null;
    periodicTimer?.cancel();
    periodicTimer = null;
  }
}

/// Manages `pane.read` (`source: recent_unwrapped`, `format: text`, `lines: 20`,
/// `strip_ansi: true`) with `(readSeq, previewMountToken, machineId, paneId,
/// connectionGeneration)` ownership validation, single-flight `2s` visible-only
/// refresh, and `500ms` trailing event-triggered debounce (`NAV.md` §4.4).
final class PanePreviewController {
  PanePreviewController({
    required this.sessionStore,
    required this.transportPool,
    this.paneStreamCoordinator,
    this.debounceDuration = const Duration(milliseconds: 500),
    this.refreshInterval = const Duration(seconds: 2),
    this.readTimeout = const Duration(seconds: 10),
  }) {
    sessionStore.addListener(_onStoreChanged);
    _paneSub = transportPool.paneSubscriptionEvents.listen(_onPaneEvent);
  }

  final SessionStoreController sessionStore;
  final TransportPoolController transportPool;
  final PaneStreamCoordinator? paneStreamCoordinator;
  final Duration debounceDuration;
  final Duration refreshInterval;
  final Duration readTimeout;

  late final StreamSubscription<PaneSubscriptionEvent> _paneSub;
  final List<void Function()> _listeners = <void Function()>[];

  bool _disposed = false;
  bool _standaloneEnabled = true;
  bool _lifecyclePaused = false;
  bool _routeActive = true;
  bool _singleColumnMode = true;
  bool? _pendingSingleColumnGuard;
  bool _layoutModeConfigured = false;
  bool _ownedGuardDirty = false;
  Set<PaneKey> _visibleKeys = const <PaneKey>{};
  Set<PaneKey>? _pendingOwnedGuard;

  int _mountTokenSeq = 0;
  final Map<PaneKey, _PreviewSlotEntry> _entries =
      <PaneKey, _PreviewSlotEntry>{};
  final Map<PaneKey, Future<PaneReadResult>> _localInFlightByKey =
      <PaneKey, Future<PaneReadResult>>{};

  Future<PaneReadResult>? _pendingReadFor(PaneKey key) =>
      paneStreamCoordinator?.pendingReadFor(key) ?? _localInFlightByKey[key];

  Future<PaneReadResult> _runSingleFlightRead(
    PaneKey key,
    Future<PaneReadResult> Function() invoke,
  ) {
    final coordinator = paneStreamCoordinator;
    if (coordinator != null) {
      return coordinator.runSingleFlightRead(key, invoke);
    }
    final existing = _localInFlightByKey[key];
    if (existing != null) return existing;
    late final Future<PaneReadResult> tracked;
    tracked = invoke().whenComplete(() {
      if (identical(_localInFlightByKey[key], tracked)) {
        _localInFlightByKey.remove(key);
      }
    });
    _localInFlightByKey[key] = tracked;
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

  final visibilityChanges = ValueNotifier(0);

  bool isLiveTarget(PaneKey key) => _isKeyEligibleAndLive(key);

  PanePreviewSlotState stateFor(PaneKey key) {
    final entry = _entries[key];
    if (entry == null) return const PanePreviewSlotState();
    return PanePreviewSlotState(
      lastValidResult: entry.lastValidResult,
      error: entry.error,
      isLoading: entry.isLoading,
      isRefreshing: entry.isRefreshing,
    );
  }

  bool get _isGloballyActive => _standaloneEnabled && _routeAndLifecycleActive;

  bool get _routeAndLifecycleActive =>
      !_disposed && !_lifecyclePaused && _routeActive;

  void setStandaloneEnabled(bool enabled) {
    if (_disposed || _standaloneEnabled == enabled) return;
    _standaloneEnabled = enabled;
    _syncAllEntries();
  }

  void setLifecyclePaused(bool paused) {
    if (_disposed || _lifecyclePaused == paused) return;
    _lifecyclePaused = paused;
    _syncAllEntries();
  }

  void setRouteActive(bool active) {
    if (_disposed || _routeActive == active) return;
    _routeActive = active;
    _syncAllEntries();
  }

  /// Synchronously updates single-column vs wide layout flag during `build()`
  /// without notifying listeners (`setSingleColumnMode` reconciles post-frame).
  void updateSingleColumnGuard(bool isSingleColumn) {
    if (_disposed) return;
    _layoutModeConfigured = true;
    _pendingSingleColumnGuard = isSingleColumn;
  }

  /// Updates whether single-column Portrait rules govern preview ownership.
  void setSingleColumnMode(bool isSingleColumn) {
    if (_disposed) return;
    _layoutModeConfigured = true;
    _pendingSingleColumnGuard = null;
    if (_singleColumnMode == isSingleColumn) return;
    _singleColumnMode = isSingleColumn;
    _syncAllEntries();
  }

  /// Synchronously constrains active preview ownership without notifying
  /// listeners or starting fetches (safe to call during widget `build()` so
  /// in-flight `pane.read` settlements cannot tombstone outgoing panes).
  void updateOwnedPaneGuard(Set<PaneKey> ownedKeys) {
    if (_disposed) return;
    final clean = <PaneKey>{
      for (final k in ownedKeys)
        if (!k.isTombstone) k,
    };
    _pendingOwnedGuard = clean;
    for (final entry in _entries.values) {
      if (!clean.contains(entry.key)) {
        entry.cancelTimers();
        entry.previewMountToken = ++_mountTokenSeq;
        entry.inFlight = false;
        entry.wasActive = false;
        if (entry.lastValidResult == null) {
          entry.lastFetchedGeneration = null;
        }
      }
    }
  }

  bool get hasDirtyOwnedGuard => _ownedGuardDirty;

  /// Synchronously removes [key] from active preview ownership (e.g. when a
  /// scope/filter action excludes the staged pane before the next build).
  void dropOwnedPaneGuard(PaneKey key) {
    if (_disposed) return;
    final base = _pendingOwnedGuard ?? _visibleKeys;
    if (!base.contains(key)) return;
    _ownedGuardDirty = true;
    updateOwnedPaneGuard(base.where((k) => k != key).toSet());
  }

  /// Updates the set of currently expanded/staged AND visible panes.
  void setVisiblePanes(Set<PaneKey> visibleKeys) {
    if (_disposed) return;
    final clean = <PaneKey>{
      for (final k in visibleKeys)
        if (!k.isTombstone) k,
    };
    final dirty = _ownedGuardDirty;
    _ownedGuardDirty = false;
    _pendingOwnedGuard = null;
    if (!dirty && _setEquals(_visibleKeys, clean)) return;
    _visibleKeys = clean;
    _syncAllEntries();
  }

  /// Triggers an immediate manual `pane.read` refresh (and retries degraded
  /// targeted stream if applicable per `NAV.md` §4.4).
  void refresh(PaneKey key) {
    if (_disposed || key.isTombstone || !_isGloballyActive) return;
    paneStreamCoordinator?.retryStream(key);

    final entry = _entries[key];
    if (entry == null || !_isKeyEligibleAndLive(key)) return;

    entry.cancelTimers();
    entry.pendingEventTrigger = false;
    if (entry.inFlight) {
      entry.pendingManualRefresh = true;
      return;
    }
    _startFetch(entry, isManual: true);
  }

  void _onStoreChanged() {
    if (_disposed) return;
    _syncAllEntries();
  }

  void _onPaneEvent(PaneSubscriptionEvent event) {
    if (_disposed || event is! PaneSubscriptionData) return;
    final coordinator = paneStreamCoordinator;
    if (coordinator != null &&
        !coordinator.isOwnedStream(
          event.machineId,
          event.connectionGeneration,
          event.streamGeneration,
        )) {
      return;
    }
    final data = event.envelope.data;
    final String? paneId = switch (data) {
      PaneScrollChangedEvent(:final paneId) => paneId,
      PaneAgentStatusChangedSubscriptionEvent(:final paneId) => paneId,
      _ => null,
    };
    if (paneId == null) return;
    final key = PaneKey(event.machineId, paneId);
    final entry = _entries[key];
    if (entry == null || !_isEntryActive(entry)) return;
    _scheduleEventDebounce(entry);
  }

  bool isVisibleTarget(PaneKey key) {
    if (_disposed || !_routeActive || !_visibleKeys.contains(key)) return false;
    final guard = _pendingOwnedGuard;
    if (guard != null && !guard.contains(key)) return false;
    final activeHostScope = sessionStore.activeHostScope;
    if (activeHostScope != null && key.machineId != activeHostScope) {
      return false;
    }
    if (sessionStore.closedPaneTombstones.containsKey(key)) return false;
    final graph = sessionStore.stateFor(key.machineId)?.snapshot;
    final pane = graph?.paneById(key.paneId);
    if (graph == null || pane == null) return false;

    final effectiveSingleColumn =
        _pendingSingleColumnGuard ?? _singleColumnMode;
    if (effectiveSingleColumn) {
      final fsKey = sessionStore.fullscreenPaneKey;
      final hasEffectiveFs =
          fsKey != null &&
          (activeHostScope == null || fsKey.machineId == activeHostScope);
      if (hasEffectiveFs) {
        if (key != fsKey) return false;
      } else {
        if (!sessionStore.expandedPaneKeys.contains(key)) return false;
        final isAgent = graph.agentForPane(key.paneId) != null;
        final matchesView =
            sessionStore.activeEntityView == FeedEntityView.agents
            ? isAgent
            : !isAgent;
        if (!matchesView) return false;
        final wsScope = sessionStore.scopedWorkspaceKey;
        if (wsScope != null) {
          if (key.machineId != wsScope.machineId ||
              pane.workspaceId != wsScope.workspaceId) {
            return false;
          }
        }
      }
    } else if (_layoutModeConfigured) {
      final focusedKey = sessionStore.focusedDetailPaneKey;
      final rightKey = sessionStore.dualRightPaneKey;
      final fallbackFsKey = focusedKey == null
          ? sessionStore.fullscreenPaneKey
          : null;
      if (key != focusedKey && key != rightKey && key != fallbackFsKey) {
        return false;
      }
    }
    return true;
  }

  bool _isKeyEligibleAndLive(PaneKey key) =>
      !_lifecyclePaused &&
      isVisibleTarget(key) &&
      transportPool.stateFor(key.machineId).phase ==
          ConnectionPhase.connected &&
      sessionStore.stateFor(key.machineId)?.syncPhase == SessionSyncPhase.live;

  bool _isEntryActive(_PreviewSlotEntry entry) =>
      _standaloneEnabled && _isKeyEligibleAndLive(entry.key);

  void _syncAllEntries() {
    visibilityChanges.value++;
    if (!_standaloneEnabled && _entries.isEmpty) return;
    var changed = false;

    // 1. Clean up entries that are no longer visible/open (e.g. folded, closed,
    //    or moved to a new paneId via pane_moved).
    final openNavSlots = _currentOpenNavigationSlots();
    for (final key in _entries.keys.toList()) {
      final entry = _entries[key]!;
      final isStillMounted =
          openNavSlots.contains(key) || _visibleKeys.contains(key);
      if (!isStillMounted ||
          sessionStore.closedPaneTombstones.containsKey(key)) {
        entry.cancelTimers();
        entry.previewMountToken = ++_mountTokenSeq;
        _entries.remove(key);
        changed = true;
        continue;
      }
      if (!_isEntryActive(entry)) {
        // Paused, off-screen, or stale/disconnected: invalidate callback
        // ownership, cancel timers, and preserve lastValidResult (`NAV.md` §4.4).
        if (entry.wasActive) {
          entry.wasActive = false;
          entry.previewMountToken = ++_mountTokenSeq;
          entry.inFlight = false;
          if (entry.lastValidResult == null) {
            entry.lastFetchedGeneration = null;
          }
        }
        entry.cancelTimers();
        entry.pendingEventTrigger = false;
        entry.pendingManualRefresh = false;
        if (entry.isLoading || entry.isRefreshing) {
          entry.isLoading = false;
          entry.isRefreshing = false;
          changed = true;
        }
      }
    }

    // 2. Ensure entries exist for visible keys and evaluate revision triggers /
    //    initial fetches.
    for (final key in _standaloneEnabled ? _visibleKeys : const <PaneKey>{}) {
      if (sessionStore.closedPaneTombstones.containsKey(key)) continue;
      final session = sessionStore.stateFor(key.machineId);
      final pane = session?.snapshot?.paneById(key.paneId);
      var entry = _entries[key];
      if (entry == null) {
        entry = _PreviewSlotEntry(
          key: key,
          previewMountToken: ++_mountTokenSeq,
          lastObservedRevision: pane?.revision,
        );
        _entries[key] = entry;
      }

      if (!_isEntryActive(entry) || pane == null || session == null) {
        continue;
      }
      entry.wasActive = true;

      final prevRev = entry.lastObservedRevision;
      entry.lastObservedRevision = pane.revision;

      final needsInitialFetch =
          entry.lastFetchedGeneration != session.connectionGeneration;
      if (needsInitialFetch) {
        if (!entry.inFlight) {
          _startFetch(entry, isManual: false);
        }
        continue;
      }

      if (prevRev != null && pane.revision > prevRev) {
        _scheduleEventDebounce(entry);
      } else if (!entry.inFlight &&
          entry.debounceTimer == null &&
          entry.periodicTimer == null) {
        _schedulePeriodicRefresh(entry);
      }
    }

    if (changed) _notify();
  }

  Set<PaneKey> _currentOpenNavigationSlots() {
    return <PaneKey>{
      ...sessionStore.expandedPaneKeys,
      if (sessionStore.fullscreenPaneKey != null)
        sessionStore.fullscreenPaneKey!,
      if (sessionStore.focusedDetailPaneKey != null)
        sessionStore.focusedDetailPaneKey!,
      if (sessionStore.dualRightPaneKey != null) sessionStore.dualRightPaneKey!,
    };
  }

  void _scheduleEventDebounce(_PreviewSlotEntry entry) {
    entry.periodicTimer?.cancel();
    entry.periodicTimer = null;
    if (entry.inFlight) {
      entry.pendingEventTrigger = true;
      return;
    }
    entry.debounceTimer?.cancel();
    entry.debounceTimer = Timer(debounceDuration, () {
      entry.debounceTimer = null;
      if (_disposed || !identical(_entries[entry.key], entry)) return;
      if (!_isEntryActive(entry) || entry.inFlight) return;
      _startFetch(entry, isManual: false);
    });
  }

  void _schedulePeriodicRefresh(_PreviewSlotEntry entry) {
    entry.periodicTimer?.cancel();
    if (!_isEntryActive(entry) ||
        entry.inFlight ||
        entry.debounceTimer != null) {
      entry.periodicTimer = null;
      return;
    }
    entry.periodicTimer = Timer(refreshInterval, () {
      entry.periodicTimer = null;
      if (_disposed || !identical(_entries[entry.key], entry)) return;
      if (!_isEntryActive(entry) || entry.inFlight) return;
      _startFetch(entry, isManual: false);
    });
  }

  void _onSharedFlightSettled(
    _PreviewSlotEntry entry,
    Future<PaneReadResult> flight,
  ) {
    if (_disposed) return;
    if (identical(_entries[entry.key], entry) &&
        identical(entry.sharedFlight, flight)) {
      entry.sharedFlight = null;
      entry.inFlight = false;
      entry.isLoading = false;
      entry.isRefreshing = false;
      if (entry.pendingManualRefresh && _isEntryActive(entry)) {
        entry.pendingManualRefresh = false;
        _startFetch(entry, isManual: true);
        return;
      }
    }
    _syncAllEntries();
  }

  void _startFetch(_PreviewSlotEntry entry, {required bool isManual}) {
    final key = entry.key;
    final session = sessionStore.stateFor(key.machineId);
    final transport = transportPool.stateFor(key.machineId);
    if (session == null ||
        transport.phase != ConnectionPhase.connected ||
        session.syncPhase != SessionSyncPhase.live ||
        session.snapshot?.paneById(key.paneId) == null) {
      return;
    }

    final existingFlight = _pendingReadFor(key);
    if (existingFlight != null) {
      entry.cancelTimers();
      entry.inFlight = true;
      if (isManual) {
        entry.pendingManualRefresh = true;
      }
      final wasLoading = entry.isLoading;
      final wasRefreshing = entry.isRefreshing;
      if (entry.lastValidResult == null) {
        entry.isLoading = true;
      } else if (isManual) {
        entry.isRefreshing = true;
      }
      if (entry.isLoading != wasLoading ||
          entry.isRefreshing != wasRefreshing) {
        _notify();
      }
      if (!identical(entry.sharedFlight, existingFlight)) {
        entry.sharedFlight = existingFlight;
        unawaited(
          existingFlight.then<void>(
            (_) => _onSharedFlightSettled(entry, existingFlight),
            onError: (_) => _onSharedFlightSettled(entry, existingFlight),
          ),
        );
      }
      return;
    }

    entry.cancelTimers();
    entry.inFlight = true;
    entry.pendingEventTrigger = false;
    entry.pendingManualRefresh = false;

    final capturedMountToken = entry.previewMountToken;
    final capturedReadSeq = ++entry.readSeq;
    final capturedConnGen = session.connectionGeneration;
    entry.lastFetchedGeneration = capturedConnGen;

    final wasLoading = entry.isLoading;
    final wasRefreshing = entry.isRefreshing;
    if (entry.lastValidResult == null) {
      entry.isLoading = true;
    } else if (isManual) {
      entry.isRefreshing = true;
    }
    if (entry.isLoading != wasLoading || entry.isRefreshing != wasRefreshing) {
      _notify();
    }

    unawaited(
      _runSingleFlightRead(
        key,
        () => transportPool.readPaneOutput(
          key.machineId,
          paneId: key.paneId,
          source: ReadSource.recentUnwrapped,
          format: ReadFormat.text,
          lines: 20,
          stripAnsi: true,
          timeout: readTimeout,
        ),
      ).then<void>(
        (result) {
          if (_disposed) return;
          final current = _entries[key];
          if (!identical(current, entry) ||
              entry.previewMountToken != capturedMountToken ||
              entry.readSeq != capturedReadSeq) {
            _syncAllEntries();
            return;
          }
          final hadLoading = entry.isLoading;
          final hadRefreshing = entry.isRefreshing;
          entry.inFlight = false;
          entry.isLoading = false;
          entry.isRefreshing = false;

          final postSession = sessionStore.stateFor(key.machineId);
          final postTransport = transportPool.stateFor(key.machineId);
          final stillOwnedAndLive =
              _isEntryActive(entry) &&
              postSession != null &&
              postTransport.phase == ConnectionPhase.connected &&
              postSession.syncPhase == SessionSyncPhase.live &&
              postSession.connectionGeneration == capturedConnGen &&
              postSession.snapshot?.paneById(key.paneId) != null;
          if (!stillOwnedAndLive) {
            if (hadLoading || hadRefreshing) {
              _notify();
            }
            _syncAllEntries();
            return;
          }

          final prev = entry.lastValidResult;
          final prevError = entry.error;
          final resultChanged =
              prev == null ||
              prev.text != result.text ||
              prev.revision != result.revision ||
              prev.truncated != result.truncated ||
              prevError != null ||
              hadLoading ||
              hadRefreshing;

          entry.lastValidResult = result;
          entry.lastFetchedRevision = result.revision;
          entry.error = null;
          if (resultChanged) {
            _notify();
          }
          _schedulePostSettlement(entry);
        },
        onError: (Object error) {
          if (_disposed) return;
          final current = _entries[key];
          if (!identical(current, entry) ||
              entry.previewMountToken != capturedMountToken ||
              entry.readSeq != capturedReadSeq) {
            _syncAllEntries();
            return;
          }
          entry.inFlight = false;
          entry.isLoading = false;
          entry.isRefreshing = false;

          final postSession = sessionStore.stateFor(key.machineId);
          final postTransport = transportPool.stateFor(key.machineId);
          final stillOwnedAndLive =
              _isEntryActive(entry) &&
              postSession != null &&
              postTransport.phase == ConnectionPhase.connected &&
              postSession.syncPhase == SessionSyncPhase.live &&
              postSession.connectionGeneration == capturedConnGen &&
              postSession.snapshot?.paneById(key.paneId) != null;

          if (!stillOwnedAndLive) {
            _notify();
            _syncAllEntries();
            return;
          }

          if (error is HerdrRpcError &&
              (error.code == 'pane_not_found' || error.code == 'not_found')) {
            entry.cancelTimers();
            sessionStore.markPaneClosed(key);
            _notify();
            return;
          }

          entry.error = error;
          _notify();
          _schedulePostSettlement(entry);
        },
      ),
    );
  }

  void _schedulePostSettlement(_PreviewSlotEntry entry) {
    if (!_isEntryActive(entry)) return;
    if (entry.pendingManualRefresh) {
      entry.pendingManualRefresh = false;
      _startFetch(entry, isManual: true);
    } else if (entry.pendingEventTrigger) {
      entry.pendingEventTrigger = false;
      _scheduleEventDebounce(entry);
    } else {
      _schedulePeriodicRefresh(entry);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    visibilityChanges.dispose();
    sessionStore.removeListener(_onStoreChanged);
    await _paneSub.cancel();
    for (final entry in _entries.values) {
      entry.cancelTimers();
    }
    _entries.clear();
    _listeners.clear();
  }

  static bool _setEquals(Set<PaneKey> a, Set<PaneKey> b) {
    if (a.length != b.length) return false;
    for (final item in a) {
      if (!b.contains(item)) return false;
    }
    return true;
  }
}
