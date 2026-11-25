/// Pure-Dart multi-machine live Herdr session store & navigation state controller (`NAV.md` §2, §5).
library;

import 'dart:async';

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import 'pane_presentation.dart';
import 'session_graph.dart';
import 'session_models.dart';

final class _DefaultPaneStreamOwnership implements PaneStreamOwnership {
  const _DefaultPaneStreamOwnership();

  @override
  bool isOwnedStream(
    String machineId,
    int connectionGeneration,
    int streamGeneration,
  ) => false;

  @override
  bool hasActiveStatusStream(
    String machineId,
    int connectionGeneration,
    String paneId,
  ) => false;
}

sealed class _PendingEvent {
  const _PendingEvent();
}

final class _PendingGlobalEvent extends _PendingEvent {
  const _PendingGlobalEvent(this.envelope);
  final EventEnvelope envelope;
}

final class _PendingTargetedEvent extends _PendingEvent {
  const _PendingTargetedEvent(this.data);
  final SubscriptionEventData data;
}

typedef _ReplayedPaneMove = ({
  String fromPaneId,
  String toPaneId,
  String fromWorkspaceId,
  String toWorkspaceId,
});

typedef _RemovedReplayPaneMeta = ({
  PaneInfo pane,
  AgentInfo? agent,
  WorkspaceInfo? workspace,
});

/// Coordinates multi-machine `SessionSyncBoundary` handshakes, Protocol 22
/// event reduction, live drift reconciliation, and local navigation state.
final class SessionStoreController {
  SessionStoreController({
    required this.machineSource,
    required this.transportPool,
    PaneStreamOwnership? paneStreamOwnership,
    DateTime Function()? now,
    Duration Function(int retryIndex)? snapshotRetryDelay,
    this.snapshotTimeout = const Duration(seconds: 10),
    this.overflowRetryDelay = const Duration(milliseconds: 250),
    this.orphanReconcileDelay = const Duration(seconds: 1),
    this.statusReconcileDelay = const Duration(milliseconds: 500),
    this.followUpReconcileDelay = const Duration(milliseconds: 500),
  }) : _paneStreamOwnership =
           paneStreamOwnership ?? const _DefaultPaneStreamOwnership(),
       _now = now ?? (() => DateTime.now().toUtc()),
       _snapshotRetryDelay = snapshotRetryDelay ?? _defaultSnapshotRetryDelay {
    _syncBoundarySub = transportPool.syncBoundaries.listen(_onSyncBoundary);
    _eventSub = transportPool.events.listen(_onGlobalEvent);
    _paneSub = transportPool.paneSubscriptionEvents.listen(
      _onPaneSubscriptionEvent,
    );
    _stateSub = transportPool.stateChanges.listen(_onTransportStateChanged);
    machineSource.addListener(_onMachinesChanged);
    _initializeFromCurrentMachines();
  }

  static Duration _defaultSnapshotRetryDelay(int retryIndex) {
    return switch (retryIndex) {
      0 => const Duration(seconds: 1),
      1 => const Duration(seconds: 2),
      _ => const Duration(seconds: 4),
    };
  }

  final MachineProfileSource machineSource;
  final TransportPoolController transportPool;
  final PaneStreamOwnership _paneStreamOwnership;
  final DateTime Function() _now;
  final Duration Function(int retryIndex) _snapshotRetryDelay;
  final Duration snapshotTimeout;
  final Duration overflowRetryDelay;
  final Duration orphanReconcileDelay;
  final Duration statusReconcileDelay;
  final Duration followUpReconcileDelay;

  late final StreamSubscription<SessionSyncBoundary> _syncBoundarySub;
  late final StreamSubscription<EventReceived> _eventSub;
  late final StreamSubscription<PaneSubscriptionEvent> _paneSub;
  late final StreamSubscription<MachineTransportState> _stateSub;

  final List<void Function()> _listeners = <void Function()>[];
  bool _disposed = false;

  final Map<String, MachineSessionState> _machineStates = {};
  final Map<String, SessionSyncBoundary> _unmatchedSyncBoundaries = {};

  int _syncAttemptSeq = 0;
  final Map<String, int> _activeSyncAttemptId = {};
  final Map<String, List<_PendingEvent>> _pendingFlushEvents = {};

  int _reconcileAttemptSeq = 0;
  final Map<String, int> _activeReconcileAttemptId = {};
  final Map<String, bool> _reconcileFetchDispatched = {};
  final Map<String, List<_PendingEvent>> _pendingReconcileEvents = {};
  final Map<String, bool> _needsFollowUpReconcile = {};
  final Map<String, Timer> _orphanReconcileTimers = {};
  final Map<String, Timer> _followUpReconcileTimers = {};
  final Map<String, Map<String, Timer>> _statusReconcileTimers = {};
  final Map<String, Map<String, AgentStatus>> _pendingStatusTargets = {};

  final Map<String, int> _pluginFetchedGeneration = {};

  // Strictly local navigation state (`NAV.md` §2.5).
  String? _activeHostScope;
  bool _hostScopeExplicitlySelected = false;
  WorkspaceKey? _scopedWorkspaceKey;
  AgentStatusFilter _agentStatusFilter = AgentStatusFilter.all;
  final List<PaneKey> _expandedPaneKeys = <PaneKey>[];
  PaneKey? _snappedPaneKey;
  PaneKey? _focusedDetailPaneKey;
  PaneKey? _dualRightPaneKey;
  final Map<PaneKey, ClosedPaneTombstone> _closedPaneTombstones = {};

  Map<String, MachineSessionState> get machineStates =>
      Map<String, MachineSessionState>.unmodifiable(_machineStates);

  MachineSessionState? stateFor(String machineId) => _machineStates[machineId];

  String? get activeHostScope => _activeHostScope;
  WorkspaceKey? get scopedWorkspaceKey => _scopedWorkspaceKey;
  AgentStatusFilter get agentStatusFilter => _agentStatusFilter;
  List<PaneKey> get expandedPaneKeys =>
      List<PaneKey>.unmodifiable(_expandedPaneKeys);
  PaneKey? get snappedPaneKey => _snappedPaneKey;
  PaneKey? get focusedDetailPaneKey => _focusedDetailPaneKey;
  PaneKey? get dualRightPaneKey => _dualRightPaneKey;
  Map<PaneKey, ClosedPaneTombstone> get closedPaneTombstones =>
      Map<PaneKey, ClosedPaneTombstone>.unmodifiable(_closedPaneTombstones);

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

  void _initializeFromCurrentMachines() {
    for (final machine in machineSource.machines) {
      _machineStates[machine.id] = MachineSessionState(
        machineId: machine.id,
        endpointKey: EndpointKey.fromProfile(machine),
      );
    }
    _normalizeHostScope();
  }

  void _normalizeHostScope() {
    final machines = machineSource.machines;
    if (machines.isEmpty) {
      _activeHostScope = null;
      _hostScopeExplicitlySelected = false;
      return;
    }
    if (_activeHostScope != null &&
        machineSource.machineById(_activeHostScope!) == null) {
      _activeHostScope = null;
      _hostScopeExplicitlySelected = false;
    }
    if (machines.length == 1) {
      _activeHostScope = machines.single.id;
    } else if (!_hostScopeExplicitlySelected) {
      _activeHostScope = null;
    }
  }

  /// Total live `blocked` agent count across connected `live` hosts only
  /// (stale/offline/syncError hosts excluded per `NAV.md` §2.4).
  int get liveBlockedCount => liveBlockedAgents.length;

  /// Live `blocked` agents across connected `live` hosts in desktop order.
  List<BlockedAgentItem> get liveBlockedAgents =>
      _collectBlockedAgents(liveOnly: true);

  /// Offline/stale cached `blocked` agents shown muted in `NAV-TRIAGE` (`NAV.md` §2.4).
  List<BlockedAgentItem> get staleBlockedAgents =>
      _collectBlockedAgents(liveOnly: false);

  List<BlockedAgentItem> _collectBlockedAgents({required bool liveOnly}) {
    final result = <BlockedAgentItem>[];
    for (final machine in machineSource.machines) {
      final state = _machineStates[machine.id];
      if (state == null || state.snapshot == null) continue;
      final isLive =
          state.freshness == SessionFreshness.live &&
          state.syncPhase == SessionSyncPhase.live;
      if (liveOnly != isLive) continue;
      final graph = state.snapshot!;
      for (final ws in graph.workspaces) {
        for (final pane in graph.panesForWorkspace(ws.workspaceId)) {
          if (pane.agentStatus == AgentStatus.blocked) {
            result.add(
              BlockedAgentItem(
                machine: machine,
                sessionState: state,
                workspace: ws,
                pane: pane,
                agent: graph.agentForPane(pane.paneId),
              ),
            );
          }
        }
      }
    }
    return List<BlockedAgentItem>.unmodifiable(result);
  }

  /// Builds desktop-ordered [HostAgentGroup]s filtered by [activeHostScope]
  /// and [scopedWorkspaceKey] (`NAV.md` §2.5).
  List<HostAgentGroup> buildHostGroups({bool respectScopes = true}) {
    final groups = <HostAgentGroup>[];
    for (final machine in machineSource.machines) {
      if (respectScopes &&
          _activeHostScope != null &&
          _activeHostScope != machine.id) {
        continue;
      }
      final state =
          _machineStates[machine.id] ??
          MachineSessionState(
            machineId: machine.id,
            endpointKey: EndpointKey.fromProfile(machine),
          );
      final graph = state.snapshot;
      final wsGroups = <WorkspaceAgentGroup>[];
      if (graph != null) {
        for (final ws in graph.workspaces) {
          if (respectScopes &&
              _scopedWorkspaceKey != null &&
              _scopedWorkspaceKey != WorkspaceKey(machine.id, ws.workspaceId)) {
            continue;
          }
          final agents = <AgentEntry>[
            for (final pane in graph.panesForWorkspace(ws.workspaceId))
              AgentEntry(pane: pane, agent: graph.agentForPane(pane.paneId)),
          ];
          wsGroups.add(
            WorkspaceAgentGroup(
              workspace: ws,
              agents: agents,
              cachedBranch: graph.worktreeBranchesByWorkspaceId[ws.workspaceId],
            ),
          );
        }
      }
      groups.add(
        HostAgentGroup(
          machine: machine,
          sessionState: state,
          workspaces: wsGroups,
        ),
      );
    }
    return List<HostAgentGroup>.unmodifiable(groups);
  }

  // ---------------------------------------------------------------------------
  // Local navigation mutators (`NAV.md` §2.5)
  // ---------------------------------------------------------------------------

  void setHostScope(String? machineId) {
    if (machineId != null && machineSource.machineById(machineId) == null) {
      return;
    }
    _hostScopeExplicitlySelected = machineId != null;
    _activeHostScope =
        machineId ??
        (machineSource.machines.length == 1
            ? machineSource.machines.single.id
            : null);
    if (_scopedWorkspaceKey != null &&
        _activeHostScope != null &&
        _scopedWorkspaceKey!.machineId != _activeHostScope) {
      _scopedWorkspaceKey = null;
      _agentStatusFilter = AgentStatusFilter.all;
    }
    _notify();
  }

  void setScopedWorkspace(WorkspaceKey? key) {
    if (_scopedWorkspaceKey == key) return;
    _scopedWorkspaceKey = key;
    _agentStatusFilter = AgentStatusFilter.all;
    _notify();
  }

  void setAgentStatusFilter(AgentStatusFilter filter) {
    if (_agentStatusFilter == filter) return;
    _agentStatusFilter = filter;
    _notify();
  }

  void expandPane(PaneKey key, {bool snap = true}) {
    if (!_expandedPaneKeys.contains(key)) {
      _expandedPaneKeys.add(key);
    }
    if (snap) {
      _snappedPaneKey = key;
    }
    _notify();
  }

  void foldPane(PaneKey key) {
    _expandedPaneKeys.remove(key);
    if (_snappedPaneKey == key) {
      _snappedPaneKey = null;
    }
    _closedPaneTombstones.remove(key);
    _notify();
  }

  void foldAllPanes() {
    _expandedPaneKeys.clear();
    _snappedPaneKey = null;
    _closedPaneTombstones.clear();
    _notify();
  }

  void setSnappedPane(PaneKey? key) {
    if (_snappedPaneKey == key) return;
    _snappedPaneKey = key;
    _notify();
  }

  void setFocusedDetailPane(PaneKey? key) {
    if (_focusedDetailPaneKey == key) return;
    _focusedDetailPaneKey = key;
    _notify();
  }

  void setDualRightPane(PaneKey? key) {
    if (_dualRightPaneKey == key) return;
    _dualRightPaneKey = key;
    _notify();
  }

  void dismissTombstone(PaneKey key) {
    var changed = _closedPaneTombstones.remove(key) != null;
    if (_expandedPaneKeys.remove(key)) changed = true;
    if (_snappedPaneKey == key) {
      _snappedPaneKey = null;
      changed = true;
    }
    if (_focusedDetailPaneKey == key) {
      _focusedDetailPaneKey = null;
      changed = true;
    }
    if (_dualRightPaneKey == key) {
      _dualRightPaneKey = null;
      changed = true;
    }
    if (changed) _notify();
  }

  /// Marks an open pane slot as closed with a [ClosedPaneTombstone] (used e.g.
  /// when `pane.read` reports `'pane_not_found'` / `'not_found'`).
  void markPaneClosed(PaneKey key) {
    if (!_isOpenNavigationSlot(key)) return;
    if (_closedPaneTombstones.containsKey(key)) return;
    final state = _machineStates[key.machineId];
    final machine = machineSource.machineById(key.machineId);
    final graph = state?.snapshot;
    final pane = graph?.paneById(key.paneId);
    final agent = graph?.agentForPane(key.paneId);
    final ws = pane != null ? graph?.workspaceById(pane.workspaceId) : null;
    _closedPaneTombstones[key] = ClosedPaneTombstone(
      key: key,
      displayName: pane != null
          ? PanePresentation.displayName(pane, agent)
          : 'Pane ${key.paneId}',
      hostShortName: machine?.name ?? key.machineId,
      workspaceLabel: ws != null ? '#${ws.number} ${ws.label}' : null,
      closedAt: _now(),
    );
    _notify();
  }

  // ---------------------------------------------------------------------------
  // Manual Resync (`NAV.md` §2.1)
  // ---------------------------------------------------------------------------

  Future<void> resyncMachine(String machineId) async {
    if (_disposed) return;
    final machine = machineSource.machineById(machineId);
    final current = _machineStates[machineId];
    final transportState = transportPool.stateFor(machineId);
    if (machine == null ||
        current == null ||
        transportState.phase != ConnectionPhase.connected ||
        (current.syncPhase != SessionSyncPhase.syncError &&
            current.syncPhase != SessionSyncPhase.live)) {
      return;
    }
    final gen = transportState.connectionGeneration;
    transportPool.resetSessionSyncBuffer(machineId, gen);
    await _runSyncSequence(
      SessionSyncBoundary(
        machineId: machineId,
        connectionGeneration: gen,
        readyForSnapshot: true,
        overflow: false,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Transport & Machine Listeners
  // ---------------------------------------------------------------------------

  void _onMachinesChanged() {
    if (_disposed) return;

    final currentById = <String, MachineProfile>{
      for (final m in machineSource.machines) m.id: m,
    };

    // 1. Detect deleted machines (`NAV.md` §2.4).
    final removedIds = _machineStates.keys
        .where((id) => !currentById.containsKey(id))
        .toList(growable: false);
    for (final id in removedIds) {
      _cleanupMachineRuntime(id);
      _machineStates.remove(id);
      _unmatchedSyncBoundaries.remove(id);
      _pluginFetchedGeneration.remove(id);
      _purgeNavigationForDeletedMachine(id);
    }

    // 2. Detect new machines and endpointKey edits (`NAV.md` §2.4).
    for (final machine in currentById.values) {
      final endpoint = EndpointKey.fromProfile(machine);
      final existing = _machineStates[machine.id];
      if (existing == null) {
        _machineStates[machine.id] = MachineSessionState(
          machineId: machine.id,
          endpointKey: endpoint,
        );
      } else if (existing.endpointKey != endpoint) {
        _transitionOpenPanesToTombstones(
          machine.id,
          existing.snapshot,
          hostShortName: machine.name,
        );
        _cleanupMachineRuntime(machine.id);
        _pluginFetchedGeneration.remove(machine.id);
        _machineStates[machine.id] = MachineSessionState(
          machineId: machine.id,
          endpointKey: endpoint,
          syncPhase: SessionSyncPhase.disconnected,
          connectionGeneration: 0,
          freshness: SessionFreshness.none,
          staleSince: null,
          syncError: null,
          snapshot: null,
          installedPlugins: const [],
        );
      }
    }

    _normalizeHostScope();
    // Always notify on machine-source changes so renames/reorders publish
    // updated HostAgentGroups while preserving cached sessions for unchanged endpoints.
    _notify();

    // 3. Consume any unmatched SessionSyncBoundary saved before reload (`NAV.md` §2.1).
    for (final id in _unmatchedSyncBoundaries.keys.toList()) {
      final boundary = _unmatchedSyncBoundaries[id]!;
      final machine = currentById[id];
      if (machine == null) continue;
      _unmatchedSyncBoundaries.remove(id);
      final transportState = transportPool.stateFor(id);
      if (transportState.phase == ConnectionPhase.connected &&
          transportState.connectionGeneration ==
              boundary.connectionGeneration &&
          boundary.readyForSnapshot) {
        unawaited(_runSyncSequence(boundary));
      }
    }
  }

  void _onTransportStateChanged(MachineTransportState transportState) {
    if (_disposed) return;
    final machineId = transportState.machineId;
    final current = _machineStates[machineId];
    if (current == null) return;

    if (transportState.phase != ConnectionPhase.connected) {
      _invalidateSyncAttempt(machineId);
      _invalidateReconcileAttempt(machineId);

      if (current.snapshot != null) {
        if (current.syncPhase != SessionSyncPhase.stale ||
            current.freshness != SessionFreshness.stale) {
          _machineStates[machineId] = current.copyWith(
            syncPhase: SessionSyncPhase.stale,
            freshness: SessionFreshness.stale,
            staleSince: () => current.staleSince ?? _now(),
            syncError: () => null,
          );
          _notify();
        }
      } else if (current.syncPhase != SessionSyncPhase.disconnected ||
          current.freshness != SessionFreshness.none ||
          current.syncError != null) {
        _machineStates[machineId] = current.copyWith(
          syncPhase: SessionSyncPhase.disconnected,
          freshness: SessionFreshness.none,
          staleSince: () => null,
          syncError: () => null,
        );
        _notify();
      }
    }
  }

  void _onSyncBoundary(SessionSyncBoundary boundary) {
    if (_disposed || !boundary.readyForSnapshot) return;
    final machine = machineSource.machineById(boundary.machineId);
    if (machine == null) {
      _unmatchedSyncBoundaries[boundary.machineId] = boundary;
      return;
    }
    unawaited(_runSyncSequence(boundary));
  }

  Future<void> _runSyncSequence(SessionSyncBoundary boundary) async {
    final machineId = boundary.machineId;
    final machine = machineSource.machineById(machineId);
    if (machine == null) return;

    final transportState = transportPool.stateFor(machineId);
    if (transportState.phase != ConnectionPhase.connected ||
        transportState.connectionGeneration != boundary.connectionGeneration) {
      return;
    }

    final gen = boundary.connectionGeneration;
    final endpointKey = EndpointKey.fromProfile(machine);

    // Step 1: Record connectionGeneration immediately BEFORE completeSessionSync,
    // cancel any active live reconcile, and arm _pendingFlushEvents.
    final attemptId = ++_syncAttemptSeq;
    _activeSyncAttemptId[machineId] = attemptId;
    _invalidateReconcileAttempt(machineId);
    _pendingFlushEvents[machineId] = <_PendingEvent>[];

    final prev =
        _machineStates[machineId] ??
        MachineSessionState(machineId: machineId, endpointKey: endpointKey);
    final hasPriorSnapshot = prev.snapshot != null;
    _machineStates[machineId] = prev.copyWith(
      endpointKey: endpointKey,
      syncPhase: SessionSyncPhase.syncing,
      connectionGeneration: gen,
      freshness: hasPriorSnapshot
          ? SessionFreshness.stale
          : SessionFreshness.none,
      staleSince: () => hasPriorSnapshot ? (prev.staleSince ?? _now()) : null,
      syncError: () => null,
    );
    _notify();

    var overflowAttempt = 0;
    var transportRetry = 0;

    while (true) {
      if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
        _discardSyncAttemptIfActive(machineId, attemptId);
        return;
      }

      final SessionSnapshot snapshot;
      try {
        snapshot = await transportPool.fetchSessionSnapshot(
          machineId,
          timeout: snapshotTimeout,
        );
      } on SessionSnapshotParseError catch (e) {
        if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
          _discardSyncAttemptIfActive(machineId, attemptId);
          return;
        }
        _failSyncWithError(machineId, attemptId, e);
        return;
      } on HerdrRpcError catch (e) {
        if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
          _discardSyncAttemptIfActive(machineId, attemptId);
          return;
        }
        _failSyncWithError(machineId, attemptId, e);
        return;
      } on HerdrTransportError catch (e) {
        if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
          _discardSyncAttemptIfActive(machineId, attemptId);
          return;
        }
        if (e.kind == HerdrTransportErrorKind.notConnected ||
            e.kind == HerdrTransportErrorKind.disconnectedInFlight ||
            transportPool.stateFor(machineId).phase !=
                ConnectionPhase.connected) {
          _applySyncDisconnectTransition(machineId, attemptId);
          return;
        }
        if (e.isRetryable && transportRetry < 3) {
          _pendingFlushEvents[machineId] = <_PendingEvent>[];
          if (transportPool.isActive) {
            try {
              transportPool.resetSessionSyncBuffer(machineId, gen);
            } catch (_) {}
          }
          final delay = _snapshotRetryDelay(transportRetry);
          transportRetry++;
          await Future<void>.delayed(delay);
          if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
            _discardSyncAttemptIfActive(machineId, attemptId);
            return;
          }
          continue;
        }
        _failSyncWithError(machineId, attemptId, e);
        return;
      } catch (e) {
        if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
          _discardSyncAttemptIfActive(machineId, attemptId);
          return;
        }
        _failSyncWithError(machineId, attemptId, e);
        return;
      }

      if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
        _discardSyncAttemptIfActive(machineId, attemptId);
        return;
      }

      final CompleteSessionSyncResult syncResult;
      try {
        syncResult = await transportPool.completeSessionSync(machineId, gen);
      } on HerdrTransportError catch (e) {
        if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
          _discardSyncAttemptIfActive(machineId, attemptId);
          return;
        }
        if (e.kind == HerdrTransportErrorKind.notConnected ||
            e.kind == HerdrTransportErrorKind.disconnectedInFlight ||
            transportPool.stateFor(machineId).phase !=
                ConnectionPhase.connected) {
          _applySyncDisconnectTransition(machineId, attemptId);
          return;
        }
        _failSyncWithError(machineId, attemptId, e);
        return;
      } catch (e) {
        if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
          _discardSyncAttemptIfActive(machineId, attemptId);
          return;
        }
        _failSyncWithError(machineId, attemptId, e);
        return;
      }

      if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
        _discardSyncAttemptIfActive(machineId, attemptId);
        return;
      }

      if (syncResult.overflow) {
        overflowAttempt++;
        _pendingFlushEvents[machineId] = <_PendingEvent>[];
        if (overflowAttempt >= 4) {
          _failSyncWithError(
            machineId,
            attemptId,
            const SessionSyncOverflowError(),
          );
          return;
        }
        await Future<void>.delayed(overflowRetryDelay);
        if (!_ownsSyncAttempt(machineId, endpointKey, gen, attemptId)) {
          _discardSyncAttemptIfActive(machineId, attemptId);
          return;
        }
        continue;
      }

      // Step 9: Commit & bounded idempotent buffer drain (`overflow == false`).
      final flushEvents = List<_PendingEvent>.of(
        _pendingFlushEvents.remove(machineId) ?? const <_PendingEvent>[],
      );
      _activeSyncAttemptId.remove(machineId);

      final priorGraph = _machineStates[machineId]?.snapshot;
      final replayed = _replayEventsIntoGraph(
        initialGraph: SessionGraph.fromSnapshot(
          snapshot,
          serverVersion: transportPool.stateFor(machineId).serverVersion,
        ),
        events: flushEvents,
        isBufferReplay: true,
        isReconcileReplay: false,
      );
      final graph = replayed.graph;

      final latestState = _machineStates[machineId] ?? prev;
      _machineStates[machineId] = latestState.copyWith(
        endpointKey: endpointKey,
        syncPhase: SessionSyncPhase.live,
        connectionGeneration: gen,
        freshness: SessionFreshness.live,
        staleSince: () => null,
        syncError: () => null,
        snapshot: () => graph,
      );

      _applyReplayedMoves(machineId, replayed.appliedMoves);
      _reconcileNavigationAfterSnapshotReplace(
        machineId: machineId,
        previousGraph: priorGraph,
        nextGraph: graph,
        hostShortName: machine.name,
        removedMetaByPaneId: replayed.removedMetaByPaneId,
        releasedReplayPaneIds: replayed.releasedReplayPaneIds,
      );

      _notify();

      if (replayed.needsUnpositionedReconcile) {
        _requestOrphanReconcile(machineId);
      }

      if (_pluginFetchedGeneration[machineId] != gen) {
        _pluginFetchedGeneration[machineId] = gen;
        unawaited(_fetchInstalledPlugins(machineId, gen, endpointKey));
      }
      return;
    }
  }

  bool _ownsSyncAttempt(
    String machineId,
    EndpointKey endpointKey,
    int connectionGeneration,
    int syncAttemptId,
  ) {
    if (_disposed) return false;
    final machine = machineSource.machineById(machineId);
    if (machine == null || EndpointKey.fromProfile(machine) != endpointKey) {
      return false;
    }
    final transportState = transportPool.stateFor(machineId);
    if (transportState.phase != ConnectionPhase.connected ||
        transportState.connectionGeneration != connectionGeneration) {
      return false;
    }
    return _activeSyncAttemptId[machineId] == syncAttemptId;
  }

  void _discardSyncAttemptIfActive(String machineId, int attemptId) {
    if (_activeSyncAttemptId[machineId] == attemptId) {
      _activeSyncAttemptId.remove(machineId);
      _pendingFlushEvents.remove(machineId);
    }
  }

  void _applySyncDisconnectTransition(String machineId, int attemptId) {
    if (_activeSyncAttemptId[machineId] != attemptId) return;
    _discardSyncAttemptIfActive(machineId, attemptId);
    final current = _machineStates[machineId];
    if (current == null) return;
    if (current.snapshot != null) {
      _machineStates[machineId] = current.copyWith(
        syncPhase: SessionSyncPhase.stale,
        freshness: SessionFreshness.stale,
        staleSince: () => current.staleSince ?? _now(),
        syncError: () => null,
      );
    } else {
      _machineStates[machineId] = current.copyWith(
        syncPhase: SessionSyncPhase.disconnected,
        freshness: SessionFreshness.none,
        staleSince: () => null,
        syncError: () => null,
      );
    }
    _notify();
  }

  void _failSyncWithError(String machineId, int attemptId, Object error) {
    if (_activeSyncAttemptId[machineId] != attemptId) return;
    _activeSyncAttemptId.remove(machineId);
    _pendingFlushEvents.remove(machineId);
    final current = _machineStates[machineId];
    if (current == null) return;
    final hasSnapshot = current.snapshot != null;
    _machineStates[machineId] = current.copyWith(
      syncPhase: SessionSyncPhase.syncError,
      freshness: hasSnapshot ? SessionFreshness.stale : SessionFreshness.none,
      staleSince: () => hasSnapshot ? (current.staleSince ?? _now()) : null,
      syncError: () => error,
    );
    _notify();
  }

  Future<void> _fetchInstalledPlugins(
    String machineId,
    int connectionGeneration,
    EndpointKey endpointKey,
  ) async {
    try {
      final response = await transportPool.sendRpc(
        machineId,
        HerdrRequest(id: 'plugins', method: 'plugin.list'),
        suppressCoupledRecoveryOnStalledOpen: true,
        isPassiveNav: true,
      );
      if (_disposed) return;
      final machine = machineSource.machineById(machineId);
      if (machine == null || EndpointKey.fromProfile(machine) != endpointKey) {
        return;
      }
      final transportState = transportPool.stateFor(machineId);
      if (transportState.phase != ConnectionPhase.connected ||
          transportState.connectionGeneration != connectionGeneration) {
        return;
      }
      final current = _machineStates[machineId];
      if (current == null ||
          current.connectionGeneration != connectionGeneration) {
        return;
      }
      final parsed = PluginListResult.fromResponseResult(response.result);
      _machineStates[machineId] = current.copyWith(
        installedPlugins: parsed.plugins,
      );
      _notify();
    } catch (_) {
      // §5: Failures on plugin.list never affect syncPhase, freshness, or surface errors.
    }
  }

  // ---------------------------------------------------------------------------
  // Event Stream Handlers & §2.3 Live Reconciliation
  // ---------------------------------------------------------------------------

  void _onGlobalEvent(EventReceived event) {
    if (_disposed) return;
    final machineId = event.machineId;
    final current = _machineStates[machineId];
    if (current == null ||
        current.connectionGeneration != event.connectionGeneration) {
      return;
    }

    if (current.syncPhase == SessionSyncPhase.syncing) {
      if (_activeSyncAttemptId[machineId] != null) {
        _pendingFlushEvents[machineId]?.add(
          _PendingGlobalEvent(event.envelope),
        );
      }
      return;
    }

    if (current.syncPhase != SessionSyncPhase.live ||
        current.snapshot == null) {
      return;
    }

    if (_activeReconcileAttemptId[machineId] != null &&
        _reconcileFetchDispatched[machineId] == true) {
      _pendingReconcileEvents
          .putIfAbsent(machineId, () => <_PendingEvent>[])
          .add(_PendingGlobalEvent(event.envelope));
    }

    final prevGraph = current.snapshot!;
    final reduced = prevGraph.reduceEvent(event.envelope.data);
    _machineStates[machineId] = current.copyWith(snapshot: () => reduced.graph);

    final machineName = machineSource.machineById(machineId)?.name ?? machineId;
    _reconcileNavigationAfterSignals(
      machineId: machineId,
      previousGraph: prevGraph,
      nextGraph: reduced.graph,
      signals: reduced.signals,
      hostShortName: machineName,
    );

    _handleReconcileSignals(
      machineId: machineId,
      connectionGeneration: current.connectionGeneration,
      graph: reduced.graph,
      signals: reduced.signals,
    );

    _notify();
  }

  void _onPaneSubscriptionEvent(PaneSubscriptionEvent event) {
    if (_disposed || event is! PaneSubscriptionData) return;
    final machineId = event.machineId;
    if (!_paneStreamOwnership.isOwnedStream(
      machineId,
      event.connectionGeneration,
      event.streamGeneration,
    )) {
      return;
    }

    final current = _machineStates[machineId];
    if (current == null ||
        current.connectionGeneration != event.connectionGeneration) {
      return;
    }

    if (current.syncPhase == SessionSyncPhase.syncing) {
      if (_activeSyncAttemptId[machineId] != null) {
        _pendingFlushEvents[machineId]?.add(
          _PendingTargetedEvent(event.envelope.data),
        );
      }
      return;
    }

    if (current.syncPhase != SessionSyncPhase.live ||
        current.snapshot == null) {
      return;
    }

    if (_activeReconcileAttemptId[machineId] != null &&
        _reconcileFetchDispatched[machineId] == true) {
      _pendingReconcileEvents
          .putIfAbsent(machineId, () => <_PendingEvent>[])
          .add(_PendingTargetedEvent(event.envelope.data));
    }

    final reduced = current.snapshot!.reduceTargetedEvent(event.envelope.data);
    _machineStates[machineId] = current.copyWith(snapshot: () => reduced.graph);

    _handleReconcileSignals(
      machineId: machineId,
      connectionGeneration: current.connectionGeneration,
      graph: reduced.graph,
      signals: reduced.signals,
    );

    _notify();
  }

  void _handleReconcileSignals({
    required String machineId,
    required int connectionGeneration,
    required SessionGraph graph,
    required SessionReduceSignals signals,
  }) {
    if (signals.needsOrphanReconcile) {
      _requestOrphanReconcile(machineId);
    }

    if (signals.workspaceStatusTriggeredId != null &&
        signals.workspaceStatusTriggeredValue != null) {
      final wsId = signals.workspaceStatusTriggeredId!;
      final targetStatus = signals.workspaceStatusTriggeredValue!;
      final panesInWs = graph.panesForWorkspace(wsId);
      final allStreamed =
          panesInWs.isNotEmpty &&
          panesInWs.every(
            (p) => _paneStreamOwnership.hasActiveStatusStream(
              machineId,
              connectionGeneration,
              p.paneId,
            ),
          );
      if (!allStreamed) {
        if (_activeReconcileAttemptId[machineId] != null) {
          _needsFollowUpReconcile[machineId] = true;
        } else {
          _armWorkspaceStatusTimer(machineId, wsId, targetStatus);
        }
      } else {
        _cancelWorkspaceStatusTimer(machineId, wsId);
      }
    }

    if (signals.paneStatusChanged &&
        signals.resolvedPaneStatusWorkspaceId != null) {
      final wsId = signals.resolvedPaneStatusWorkspaceId!;
      final expectedStatus = _pendingStatusTargets[machineId]?[wsId];
      if (expectedStatus != null) {
        final panesInWs = graph.panesForWorkspace(wsId);
        final allStreamed =
            panesInWs.isNotEmpty &&
            panesInWs.every(
              (p) => _paneStreamOwnership.hasActiveStatusStream(
                machineId,
                connectionGeneration,
                p.paneId,
              ),
            );
        if (allStreamed) {
          _cancelWorkspaceStatusTimer(machineId, wsId);
        } else if (expectedStatus != AgentStatus.blocked) {
          final recomputed = PanePresentation.aggregateStatus(
            panesInWs.map((p) => p.agentStatus),
          );
          final otherPanesAllStreamed = panesInWs
              .where((p) => p.paneId != signals.resolvedPaneId)
              .every(
                (p) => _paneStreamOwnership.hasActiveStatusStream(
                  machineId,
                  connectionGeneration,
                  p.paneId,
                ),
              );
          if (recomputed == expectedStatus && otherPanesAllStreamed) {
            _cancelWorkspaceStatusTimer(machineId, wsId);
          }
        }
      }
    }
  }

  void _requestOrphanReconcile(String machineId) {
    if (_activeReconcileAttemptId[machineId] != null) {
      _needsFollowUpReconcile[machineId] = true;
      return;
    }
    _orphanReconcileTimers[machineId]?.cancel();
    _orphanReconcileTimers[machineId] = Timer(orphanReconcileDelay, () {
      _orphanReconcileTimers.remove(machineId);
      unawaited(_runLiveReconcile(machineId));
    });
  }

  void _armWorkspaceStatusTimer(
    String machineId,
    String workspaceId,
    AgentStatus expectedStatus,
  ) {
    final targets = _pendingStatusTargets.putIfAbsent(
      machineId,
      () => <String, AgentStatus>{},
    );
    targets[workspaceId] = expectedStatus;
    final timers = _statusReconcileTimers.putIfAbsent(
      machineId,
      () => <String, Timer>{},
    );
    timers[workspaceId]?.cancel();
    timers[workspaceId] = Timer(statusReconcileDelay, () {
      timers.remove(workspaceId);
      targets.remove(workspaceId);
      unawaited(_runLiveReconcile(machineId));
    });
  }

  void _cancelWorkspaceStatusTimer(String machineId, String workspaceId) {
    _statusReconcileTimers[machineId]?.remove(workspaceId)?.cancel();
    _pendingStatusTargets[machineId]?.remove(workspaceId);
  }

  void _scheduleFollowUpReconcile(String machineId) {
    _followUpReconcileTimers[machineId]?.cancel();
    _followUpReconcileTimers[machineId] = Timer(followUpReconcileDelay, () {
      _followUpReconcileTimers.remove(machineId);
      unawaited(_runLiveReconcile(machineId));
    });
  }

  Future<void> _runLiveReconcile(String machineId) async {
    if (_disposed) return;
    if (_activeReconcileAttemptId[machineId] != null) {
      _needsFollowUpReconcile[machineId] = true;
      return;
    }
    final machine = machineSource.machineById(machineId);
    final current = _machineStates[machineId];
    if (machine == null ||
        current == null ||
        current.syncPhase != SessionSyncPhase.live) {
      return;
    }
    final transportState = transportPool.stateFor(machineId);
    if (transportState.phase != ConnectionPhase.connected ||
        transportState.connectionGeneration != current.connectionGeneration) {
      return;
    }

    // Cancel all queued 1s orphan & 500ms workspace-status timers for this machine.
    _orphanReconcileTimers.remove(machineId)?.cancel();
    _followUpReconcileTimers.remove(machineId)?.cancel();
    final wsTimers = _statusReconcileTimers.remove(machineId);
    if (wsTimers != null) {
      for (final timer in wsTimers.values) {
        timer.cancel();
      }
    }
    _pendingStatusTargets.remove(machineId);
    _needsFollowUpReconcile[machineId] = false;

    final attemptId = ++_reconcileAttemptSeq;
    final gen = current.connectionGeneration;
    final endpointKey = current.endpointKey;
    _activeReconcileAttemptId[machineId] = attemptId;
    _reconcileFetchDispatched[machineId] = true;
    _pendingReconcileEvents[machineId] = <_PendingEvent>[];

    final SessionSnapshot snapshot;
    try {
      snapshot = await transportPool.fetchSessionSnapshot(
        machineId,
        timeout: snapshotTimeout,
      );
    } on SessionSnapshotParseError {
      // Silent live reconciliation never degrades an already-live host to syncError/stale,
      // and malformed snapshots are non-retryable (do not schedule follow-up).
      _clearActiveReconcileTracking(machineId, attemptId);
      return;
    } catch (e) {
      final owned = _ownsReconcileAttempt(
        machineId,
        endpointKey,
        gen,
        attemptId,
      );
      final needsFollowUp =
          owned && (_needsFollowUpReconcile[machineId] == true);
      _clearActiveReconcileTracking(machineId, attemptId);
      final retryable =
          e is HerdrTransportError &&
          e.isRetryable &&
          e.kind != HerdrTransportErrorKind.notConnected &&
          e.kind != HerdrTransportErrorKind.disconnectedInFlight;
      if (owned && needsFollowUp && retryable) {
        _scheduleFollowUpReconcile(machineId);
      }
      return;
    }

    if (!_ownsReconcileAttempt(machineId, endpointKey, gen, attemptId)) {
      _clearActiveReconcileTracking(machineId, attemptId);
      return;
    }

    final pendingEvents = List<_PendingEvent>.of(
      _pendingReconcileEvents[machineId] ?? const <_PendingEvent>[],
    );
    final needsFollowUp = _needsFollowUpReconcile[machineId] == true;
    _clearActiveReconcileTracking(machineId, attemptId);

    final latest = _machineStates[machineId];
    if (latest == null) return;
    final previousGraph = latest.snapshot;
    final replayed = _replayEventsIntoGraph(
      initialGraph: SessionGraph.fromSnapshot(
        snapshot,
        serverVersion: transportPool.stateFor(machineId).serverVersion,
        cachedWorktreeBranches:
            previousGraph?.worktreeBranchesByWorkspaceId ??
            const <String, String>{},
      ),
      events: pendingEvents,
      isBufferReplay: false,
      isReconcileReplay: true,
    );
    final nextGraph = replayed.graph;

    _machineStates[machineId] = latest.copyWith(snapshot: () => nextGraph);
    // Do NOT re-apply _applyReplayedMoves during live reconcile: every event in
    // pendingEvents was already processed live by _onEventReceived -> _reconcileNavigationAfterSignals,
    // so replaying navigation side-effects here could overwrite newer user actions (e.g. setScopedWorkspace).
    _reconcileNavigationAfterSnapshotReplace(
      machineId: machineId,
      previousGraph: previousGraph,
      nextGraph: nextGraph,
      hostShortName: machine.name,
      removedMetaByPaneId: replayed.removedMetaByPaneId,
      releasedReplayPaneIds: replayed.releasedReplayPaneIds,
    );
    _notify();

    if (needsFollowUp) {
      _scheduleFollowUpReconcile(machineId);
    } else if (replayed.needsUnpositionedReconcile) {
      _requestOrphanReconcile(machineId);
    }
  }

  bool _ownsReconcileAttempt(
    String machineId,
    EndpointKey endpointKey,
    int connectionGeneration,
    int reconcileAttemptId,
  ) {
    if (_disposed) return false;
    final machine = machineSource.machineById(machineId);
    if (machine == null || EndpointKey.fromProfile(machine) != endpointKey) {
      return false;
    }
    final state = _machineStates[machineId];
    if (state == null ||
        state.syncPhase != SessionSyncPhase.live ||
        state.connectionGeneration != connectionGeneration) {
      return false;
    }
    final transportState = transportPool.stateFor(machineId);
    if (transportState.phase != ConnectionPhase.connected ||
        transportState.connectionGeneration != connectionGeneration) {
      return false;
    }
    return _activeReconcileAttemptId[machineId] == reconcileAttemptId;
  }

  void _clearActiveReconcileTracking(String machineId, int attemptId) {
    if (_activeReconcileAttemptId[machineId] == attemptId) {
      _activeReconcileAttemptId.remove(machineId);
      _reconcileFetchDispatched.remove(machineId);
      _pendingReconcileEvents.remove(machineId);
      _needsFollowUpReconcile.remove(machineId);
    }
  }

  void _invalidateSyncAttempt(String machineId) {
    _activeSyncAttemptId.remove(machineId);
    _pendingFlushEvents.remove(machineId);
  }

  void _invalidateReconcileAttempt(String machineId) {
    _activeReconcileAttemptId.remove(machineId);
    _reconcileFetchDispatched.remove(machineId);
    _pendingReconcileEvents.remove(machineId);
    _needsFollowUpReconcile.remove(machineId);
    _orphanReconcileTimers.remove(machineId)?.cancel();
    _followUpReconcileTimers.remove(machineId)?.cancel();
    final wsTimers = _statusReconcileTimers.remove(machineId);
    if (wsTimers != null) {
      for (final timer in wsTimers.values) {
        timer.cancel();
      }
    }
    _pendingStatusTargets.remove(machineId);
  }

  void _cleanupMachineRuntime(String machineId) {
    _invalidateSyncAttempt(machineId);
    _invalidateReconcileAttempt(machineId);
  }

  // ---------------------------------------------------------------------------
  // Navigation Survival Fallbacks (`NAV.md` §2.5)
  // ---------------------------------------------------------------------------

  bool _isOpenNavigationSlot(PaneKey key) {
    return _expandedPaneKeys.contains(key) ||
        _snappedPaneKey == key ||
        _focusedDetailPaneKey == key ||
        _dualRightPaneKey == key;
  }

  bool _isLiveOpenNavigationSlot(PaneKey key) {
    return !_closedPaneTombstones.containsKey(key) &&
        _isOpenNavigationSlot(key);
  }

  void _retargetPaneKey(PaneKey from, PaneKey to) {
    if (_closedPaneTombstones.containsKey(from)) return;
    for (var i = 0; i < _expandedPaneKeys.length; i++) {
      if (_expandedPaneKeys[i] == from) {
        _expandedPaneKeys[i] = to;
      }
    }
    if (_snappedPaneKey == from) _snappedPaneKey = to;
    if (_focusedDetailPaneKey == from) _focusedDetailPaneKey = to;
    if (_dualRightPaneKey == from) _dualRightPaneKey = to;
  }

  ({
    SessionGraph graph,
    List<_ReplayedPaneMove> appliedMoves,
    Map<String, _RemovedReplayPaneMeta> removedMetaByPaneId,
    Set<String> releasedReplayPaneIds,
    bool needsUnpositionedReconcile,
  })
  _replayEventsIntoGraph({
    required SessionGraph initialGraph,
    required List<_PendingEvent> events,
    required bool isBufferReplay,
    required bool isReconcileReplay,
  }) {
    var graph = initialGraph;
    final appliedMoves = <_ReplayedPaneMove>[];
    final preSnapshotMoves = <PaneMovedEvent>[];
    final removedMetaByPaneId = <String, _RemovedReplayPaneMeta>{};
    final releasedReplayPaneIds = <String>{};
    final movedDestinationTabs = <({String workspaceId, String tabId})>{};

    void flushPreSnapshotAncestors(
      String targetPaneId,
      String targetWorkspaceId,
    ) {
      final chain = <PaneMovedEvent>[];
      var cursorPaneId = targetPaneId;
      var cursorWorkspaceId = targetWorkspaceId;
      while (true) {
        PaneMovedEvent? matched;
        var matchedIndex = -1;
        for (var i = preSnapshotMoves.length - 1; i >= 0; i--) {
          final candidate = preSnapshotMoves[i];
          if (candidate.pane.paneId == cursorPaneId &&
              candidate.pane.workspaceId == cursorWorkspaceId) {
            matched = candidate;
            matchedIndex = i;
            break;
          }
        }
        if (matched == null) break;
        preSnapshotMoves.removeAt(matchedIndex);
        chain.add(matched);
        cursorPaneId = matched.previousPaneId;
        cursorWorkspaceId = matched.previousWorkspaceId;
      }
      for (final step in chain.reversed) {
        appliedMoves.add((
          fromPaneId: step.previousPaneId,
          toPaneId: step.pane.paneId,
          fromWorkspaceId: step.previousWorkspaceId,
          toWorkspaceId: step.pane.workspaceId,
        ));
      }
    }

    void resolvePreSnapshotClose({
      String? paneId,
      String? tabId,
      String? workspaceId,
      String? excludePaneId,
    }) {
      while (true) {
        PaneMovedEvent? matched;
        var matchedIndex = -1;
        for (var i = preSnapshotMoves.length - 1; i >= 0; i--) {
          final candidate = preSnapshotMoves[i];
          if (excludePaneId != null && candidate.pane.paneId == excludePaneId) {
            continue;
          }
          final matches =
              (paneId != null && candidate.pane.paneId == paneId) ||
              (tabId != null && candidate.pane.tabId == tabId) ||
              (workspaceId != null &&
                  candidate.pane.workspaceId == workspaceId);
          if (matches) {
            matched = candidate;
            matchedIndex = i;
            break;
          }
        }
        if (matched == null) break;
        preSnapshotMoves.removeAt(matchedIndex);
        flushPreSnapshotAncestors(
          matched.previousPaneId,
          matched.previousWorkspaceId,
        );
        appliedMoves.add((
          fromPaneId: matched.previousPaneId,
          toPaneId: matched.pane.paneId,
          fromWorkspaceId: matched.previousWorkspaceId,
          toWorkspaceId: matched.pane.workspaceId,
        ));
        final paneMeta = releasedReplayPaneIds.contains(matched.pane.paneId)
            ? matched.pane.copyWith(
                agent: () => null,
                displayAgent: () => null,
                agentSession: () => null,
              )
            : matched.pane;
        removedMetaByPaneId[matched.pane.paneId] = (
          pane: paneMeta,
          agent: null,
          workspace:
              graph.workspaceById(matched.pane.workspaceId) ??
              initialGraph.workspaceById(matched.pane.workspaceId),
        );
      }
    }

    for (final item in events) {
      switch (item) {
        case _PendingTargetedEvent(:final data):
          graph = graph.applyTargetedEvent(data);
        case _PendingGlobalEvent(:final envelope):
          final reduced = graph.reduceEvent(
            envelope.data,
            isBufferReplay: isBufferReplay,
            isReconcileReplay: isReconcileReplay,
          );
          for (final removedId in reduced.signals.removedPaneIds) {
            final pane = graph.paneById(removedId);
            if (pane != null) {
              removedMetaByPaneId[removedId] = (
                pane: pane,
                agent: graph.agentForPane(removedId),
                workspace: graph.workspaceById(pane.workspaceId),
              );
            }
          }
          final data = envelope.data;
          if (data is PaneAgentDetectedEvent) {
            if (data.released == true) {
              releasedReplayPaneIds.add(data.paneId);
            } else {
              releasedReplayPaneIds.remove(data.paneId);
            }
          } else if (data is PaneMovedEvent) {
            final signals = reduced.signals;
            if (signals.movedFromPaneId != null &&
                signals.movedToPaneId != null) {
              releasedReplayPaneIds.remove(signals.movedToPaneId!);
              movedDestinationTabs.add((
                workspaceId: data.pane.workspaceId,
                tabId: data.pane.tabId,
              ));
              flushPreSnapshotAncestors(
                signals.movedFromPaneId!,
                signals.movedFromWorkspaceId ?? data.previousWorkspaceId,
              );
              appliedMoves.add((
                fromPaneId: signals.movedFromPaneId!,
                toPaneId: signals.movedToPaneId!,
                fromWorkspaceId:
                    signals.movedFromWorkspaceId ?? data.previousWorkspaceId,
                toWorkspaceId:
                    signals.movedToWorkspaceId ?? data.pane.workspaceId,
              ));
            } else {
              final existingDest = graph.paneById(data.pane.paneId);
              final existingPrev = graph.paneById(data.previousPaneId);
              final reflected =
                  existingDest != null &&
                  existingDest.workspaceId == data.pane.workspaceId &&
                  existingDest.tabId == data.pane.tabId &&
                  existingDest.revision >= data.pane.revision;
              if (reflected) {
                flushPreSnapshotAncestors(
                  data.previousPaneId,
                  data.previousWorkspaceId,
                );
                appliedMoves.add((
                  fromPaneId: data.previousPaneId,
                  toPaneId: data.pane.paneId,
                  fromWorkspaceId: data.previousWorkspaceId,
                  toWorkspaceId: data.pane.workspaceId,
                ));
              } else if ((existingPrev == null && existingDest == null) ||
                  (existingDest != null &&
                      existingDest.revision > data.pane.revision &&
                      (existingPrev == null ||
                          data.previousPaneId == data.pane.paneId))) {
                preSnapshotMoves.add(data);
              }
            }
            if (data.closedTabId != null || data.closedWorkspaceId != null) {
              resolvePreSnapshotClose(
                tabId: data.closedTabId,
                workspaceId: data.closedWorkspaceId,
                excludePaneId: data.pane.paneId,
              );
            }
          } else if (data is PaneClosedEvent) {
            if (!reduced.signals.removedPaneIds.contains(data.paneId)) {
              resolvePreSnapshotClose(paneId: data.paneId);
            }
          } else if (data is TabClosedEvent) {
            resolvePreSnapshotClose(tabId: data.tabId);
          } else if (data is WorkspaceClosedEvent) {
            resolvePreSnapshotClose(workspaceId: data.workspaceId);
          } else if (data is WorktreeRemovedEvent && data.workspace == null) {
            resolvePreSnapshotClose(workspaceId: data.workspaceId);
          }
          graph = reduced.graph;
      }
    }

    // Any remaining pre-snapshot ID-changing move whose destination pane already
    // exists in final graph at >= revision also reflects that ID transition.
    for (final step in List<PaneMovedEvent>.of(preSnapshotMoves)) {
      if (!preSnapshotMoves.contains(step)) continue;
      if (step.previousPaneId == step.pane.paneId) continue;
      final finalDest = graph.paneById(step.pane.paneId);
      if (finalDest != null && finalDest.revision >= step.pane.revision) {
        preSnapshotMoves.remove(step);
        flushPreSnapshotAncestors(
          step.previousPaneId,
          step.previousWorkspaceId,
        );
        appliedMoves.add((
          fromPaneId: step.previousPaneId,
          toPaneId: step.pane.paneId,
          fromWorkspaceId: step.previousWorkspaceId,
          toWorkspaceId: finalDest.workspaceId,
        ));
      }
    }

    var needsUnpositionedReconcile = false;
    for (final dest in movedDestinationTabs) {
      final tabPaneIds = graph.panes
          .where(
            (p) => p.workspaceId == dest.workspaceId && p.tabId == dest.tabId,
          )
          .map((p) => p.paneId)
          .toSet();
      if (tabPaneIds.length > 1) {
        final layout = graph.layoutForTab(dest.workspaceId, dest.tabId);
        if (layout == null ||
            !SessionGraph.layoutCoversTabPanes(layout, tabPaneIds)) {
          needsUnpositionedReconcile = true;
          break;
        }
      }
    }

    return (
      graph: graph,
      appliedMoves: appliedMoves,
      removedMetaByPaneId: removedMetaByPaneId,
      releasedReplayPaneIds: releasedReplayPaneIds,
      needsUnpositionedReconcile: needsUnpositionedReconcile,
    );
  }

  void _applyReplayedMoves(
    String machineId,
    List<_ReplayedPaneMove> appliedMoves,
  ) {
    for (final move in appliedMoves) {
      final fromKey = PaneKey(machineId, move.fromPaneId);
      final toKey = PaneKey(machineId, move.toPaneId);
      final fromLive = _isLiveOpenNavigationSlot(fromKey);
      final toLive = _isLiveOpenNavigationSlot(toKey);
      if (fromKey != toKey && fromLive) {
        _retargetPaneKey(fromKey, toKey);
      }
      if ((fromLive || toLive) &&
          _scopedWorkspaceKey ==
              WorkspaceKey(machineId, move.fromWorkspaceId)) {
        _scopedWorkspaceKey = WorkspaceKey(machineId, move.toWorkspaceId);
      }
    }
  }

  void _reconcileNavigationAfterSignals({
    required String machineId,
    required SessionGraph previousGraph,
    required SessionGraph nextGraph,
    required SessionReduceSignals signals,
    required String hostShortName,
  }) {
    if (signals.movedFromPaneId != null && signals.movedToPaneId != null) {
      final fromKey = PaneKey(machineId, signals.movedFromPaneId!);
      final toKey = PaneKey(machineId, signals.movedToPaneId!);
      final wasInspected = _isLiveOpenNavigationSlot(fromKey);
      if (fromKey != toKey && wasInspected) {
        _retargetPaneKey(fromKey, toKey);
      }
      if (wasInspected &&
          signals.movedFromWorkspaceId != null &&
          signals.movedToWorkspaceId != null &&
          _scopedWorkspaceKey ==
              WorkspaceKey(machineId, signals.movedFromWorkspaceId!)) {
        _scopedWorkspaceKey = WorkspaceKey(
          machineId,
          signals.movedToWorkspaceId!,
        );
      }
    }

    for (final closedWsId in signals.closedWorkspaceIds) {
      if (_scopedWorkspaceKey == WorkspaceKey(machineId, closedWsId)) {
        _scopedWorkspaceKey = null;
        _agentStatusFilter = AgentStatusFilter.all;
      }
    }

    for (final removedPaneId in signals.removedPaneIds) {
      _captureTombstoneIfOpen(
        key: PaneKey(machineId, removedPaneId),
        previousGraph: previousGraph,
        hostShortName: hostShortName,
      );
    }
  }

  void _reconcileNavigationAfterSnapshotReplace({
    required String machineId,
    required SessionGraph? previousGraph,
    required SessionGraph nextGraph,
    required String hostShortName,
    Map<String, _RemovedReplayPaneMeta>? removedMetaByPaneId,
    Set<String>? releasedReplayPaneIds,
  }) {
    if (_scopedWorkspaceKey != null &&
        _scopedWorkspaceKey!.machineId == machineId &&
        nextGraph.workspaceById(_scopedWorkspaceKey!.workspaceId) == null) {
      _scopedWorkspaceKey = null;
      _agentStatusFilter = AgentStatusFilter.all;
    }

    final openKeys = <PaneKey>{
      ..._expandedPaneKeys.where((k) => k.machineId == machineId),
      if (_snappedPaneKey?.machineId == machineId) _snappedPaneKey!,
      if (_focusedDetailPaneKey?.machineId == machineId) _focusedDetailPaneKey!,
      if (_dualRightPaneKey?.machineId == machineId) _dualRightPaneKey!,
    };
    for (final key in openKeys) {
      if (nextGraph.paneById(key.paneId) == null) {
        _captureTombstoneIfOpen(
          key: key,
          previousGraph: previousGraph,
          hostShortName: hostShortName,
          removedMetaByPaneId: removedMetaByPaneId,
          releasedReplayPaneIds: releasedReplayPaneIds,
        );
      }
    }
  }

  void _transitionOpenPanesToTombstones(
    String machineId,
    SessionGraph? previousGraph, {
    required String hostShortName,
  }) {
    final openKeys = <PaneKey>{
      ..._expandedPaneKeys.where((k) => k.machineId == machineId),
      if (_snappedPaneKey?.machineId == machineId) _snappedPaneKey!,
      if (_focusedDetailPaneKey?.machineId == machineId) _focusedDetailPaneKey!,
      if (_dualRightPaneKey?.machineId == machineId) _dualRightPaneKey!,
    };
    for (final key in openKeys) {
      _captureTombstoneIfOpen(
        key: key,
        previousGraph: previousGraph,
        hostShortName: hostShortName,
      );
    }
    if (_scopedWorkspaceKey?.machineId == machineId) {
      _scopedWorkspaceKey = null;
      _agentStatusFilter = AgentStatusFilter.all;
    }
  }

  void _captureTombstoneIfOpen({
    required PaneKey key,
    required SessionGraph? previousGraph,
    required String hostShortName,
    Map<String, _RemovedReplayPaneMeta>? removedMetaByPaneId,
    Set<String>? releasedReplayPaneIds,
  }) {
    if (!_isOpenNavigationSlot(key)) return;
    if (_closedPaneTombstones.containsKey(key)) return;
    final hasReplayMeta = removedMetaByPaneId?.containsKey(key.paneId) ?? false;
    final replayMeta = hasReplayMeta ? removedMetaByPaneId![key.paneId] : null;
    final rawPane = hasReplayMeta
        ? replayMeta?.pane
        : previousGraph?.paneById(key.paneId);
    final isReleased = releasedReplayPaneIds?.contains(key.paneId) == true;
    final pane = (!hasReplayMeta && isReleased && rawPane != null)
        ? rawPane.copyWith(
            agent: () => null,
            displayAgent: () => null,
            agentSession: () => null,
          )
        : rawPane;
    final agent = hasReplayMeta
        ? replayMeta?.agent
        : (isReleased ? null : previousGraph?.agentForPane(key.paneId));
    final ws = hasReplayMeta
        ? replayMeta?.workspace
        : (pane != null
              ? previousGraph?.workspaceById(pane.workspaceId)
              : null);
    _closedPaneTombstones[key] = ClosedPaneTombstone(
      key: key,
      displayName: pane != null
          ? PanePresentation.displayName(pane, agent)
          : 'Pane ${key.paneId}',
      hostShortName: hostShortName,
      workspaceLabel: ws != null ? '#${ws.number} ${ws.label}' : null,
      closedAt: _now(),
    );
  }

  void _purgeNavigationForDeletedMachine(String machineId) {
    if (_scopedWorkspaceKey?.machineId == machineId) {
      _scopedWorkspaceKey = null;
      _agentStatusFilter = AgentStatusFilter.all;
    }
    _expandedPaneKeys.removeWhere((k) => k.machineId == machineId);
    if (_snappedPaneKey?.machineId == machineId) _snappedPaneKey = null;
    if (_focusedDetailPaneKey?.machineId == machineId) {
      _focusedDetailPaneKey = null;
    }
    if (_dualRightPaneKey?.machineId == machineId) _dualRightPaneKey = null;
    _closedPaneTombstones.removeWhere((k, _) => k.machineId == machineId);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    machineSource.removeListener(_onMachinesChanged);
    await _syncBoundarySub.cancel();
    await _eventSub.cancel();
    await _paneSub.cancel();
    await _stateSub.cancel();
    for (final id in _machineStates.keys.toList()) {
      _cleanupMachineRuntime(id);
    }
    _listeners.clear();
  }
}
