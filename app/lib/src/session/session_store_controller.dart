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
  TabInfo? tab,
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
  final List<void Function(PaneKey from, PaneKey to)> _paneMoveListeners =
      <void Function(PaneKey from, PaneKey to)>[];
  final List<void Function(PaneKey from, PaneKey to)> _paneIdChangeListeners =
      <void Function(PaneKey from, PaneKey to)>[];
  bool _disposed = false;

  final Map<String, MachineSessionState> _machineStates = {};
  final Map<String, String> _lastKnownHostNames = {};
  final Map<String, SessionSyncBoundary> _unmatchedSyncBoundaries = {};

  int _syncAttemptSeq = 0;
  final Map<String, int> _activeSyncAttemptId = {};
  final Map<String, List<_PendingEvent>> _pendingFlushEvents = {};

  int _reconcileAttemptSeq = 0;
  int _tombstoneEpochSeq = 0;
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
  FeedEntityView _activeEntityView = FeedEntityView.agents;
  WorkspaceKey? _scopedWorkspaceKey;

  /// Host scope remembered by [scopeWorkspace] (`null` = `ALL HOSTS`); only
  /// meaningful while [_scopedWorkspaceKey] is set (cleared with it).
  String? _rememberedHostScope;
  bool _hasRememberedHostScope = false;
  AgentStatusFilter _agentStatusFilter = AgentStatusFilter.all;
  final List<PaneKey> _expandedPaneKeys = <PaneKey>[];
  PaneKey? _fullscreenPaneKey;
  PaneKey? _focusedDetailPaneKey;
  PaneKey? _dualRightPaneKey;
  final Map<PaneKey, ClosedPaneTombstone> _closedPaneTombstones = {};

  Map<String, MachineSessionState> get machineStates =>
      Map<String, MachineSessionState>.unmodifiable(_machineStates);

  MachineSessionState? stateFor(String machineId) => _machineStates[machineId];

  String? get activeHostScope => _activeHostScope;
  FeedEntityView get activeEntityView => _activeEntityView;
  WorkspaceKey? get scopedWorkspaceKey => _scopedWorkspaceKey;
  AgentStatusFilter get agentStatusFilter => _agentStatusFilter;
  List<PaneKey> get expandedPaneKeys =>
      List<PaneKey>.unmodifiable(_expandedPaneKeys);
  PaneKey? get fullscreenPaneKey => _fullscreenPaneKey;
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
    if (_scopedWorkspaceKey == null && _hasRememberedHostScope) {
      // The remembered host scope lives only while the workspace scope is set,
      // whichever path cleared it (`NAV.md` §4.2 *WS-DETAIL*).
      _rememberedHostScope = null;
      _hasRememberedHostScope = false;
    }
    for (final listener in List<void Function()>.from(_listeners)) {
      try {
        listener();
      } catch (_) {}
    }
  }

  void _initializeFromCurrentMachines() {
    for (final machine in machineSource.machines) {
      _lastKnownHostNames[machine.id] = machine.name;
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

  /// Whether [machineId]'s Agents are live (`NAV.md` §4.1 *Feed popover tabs*):
  /// the host is connected and its `syncPhase` is `live` or `syncing` (a
  /// resyncing host keeps its retained snapshot and still counts), while a
  /// stale, offline or `syncError` host does not. One predicate drives
  /// `AGENTS (n)`, `NAV-AGENTS` and `!N` alike.
  bool hasLiveAgents(String machineId) {
    final state = _machineStates[machineId];
    if (state == null || state.snapshot == null) return false;
    if (transportPool.stateFor(machineId).phase != ConnectionPhase.connected) {
      return false;
    }
    return state.syncPhase == SessionSyncPhase.live ||
        state.syncPhase == SessionSyncPhase.syncing;
  }

  /// Total live `blocked` agent count across hosts with live Agents (stale,
  /// offline and `syncError` hosts excluded per `NAV.md` §2.4).
  int get liveBlockedCount => liveBlockedAgents.length;

  /// Live `blocked` agents across hosts with live Agents in desktop order.
  List<BlockedAgentItem> get liveBlockedAgents => [
    for (final item in liveAgents())
      if (item.pane.agentStatus == AgentStatus.blocked) item,
  ];

  /// Live Agents (strictly detected Agents, never bare Shells) of hosts that
  /// pass [hasLiveAgents], in desktop host -> workspace -> agent order, over
  /// `(hostScope, workspaceScope)` (ignoring `agentStatusFilter`).
  List<BlockedAgentItem> liveAgents({
    String? hostScope,
    WorkspaceKey? workspaceScope,
  }) {
    final result = <BlockedAgentItem>[];
    for (final machine in machineSource.machines) {
      if (hostScope != null && hostScope != machine.id) continue;
      if (!hasLiveAgents(machine.id)) continue;
      final state = _machineStates[machine.id]!;
      final graph = state.snapshot!;
      for (final ws in graph.workspaces) {
        if (workspaceScope != null &&
            workspaceScope != WorkspaceKey(machine.id, ws.workspaceId)) {
          continue;
        }
        for (final pane in graph.panesForWorkspace(ws.workspaceId)) {
          final agent = graph.agentForPane(pane.paneId);
          if (agent == null) continue;
          result.add(
            BlockedAgentItem(
              machine: machine,
              sessionState: state,
              workspace: ws,
              pane: pane,
              agent: agent,
              tab: graph.tabById(pane.tabId),
              cachedBranch: graph.worktreeBranchesByWorkspaceId[ws.workspaceId],
            ),
          );
        }
      }
    }
    return List<BlockedAgentItem>.unmodifiable(result);
  }

  /// `AGENTS (n)`: the live Agents over `(activeHostScope, scopedWorkspaceKey)`
  /// (`NAV.md` §4.1), ignoring `agentStatusFilter`; shown at `(0)` too.
  int get liveAgentsCount => liveAgents(
    hostScope: _activeHostScope,
    workspaceScope: _scopedWorkspaceKey,
  ).length;

  /// Hosts that lost their connection and still hold a cached snapshot (stale
  /// or offline), whatever their Agents: the `OFFLINE / STALE` rows of
  /// `NAV-TRIAGE` (`NAV.md` §2.4).
  List<OfflineHostItem> get staleHosts => [
    for (final machine in machineSource.machines)
      if (_machineStates[machine.id]?.snapshot != null &&
          transportPool.stateFor(machine.id).phase != ConnectionPhase.connected)
        OfflineHostItem(
          machine: machine,
          sessionState: _machineStates[machine.id]!,
        ),
  ];

  /// Counts detected Agents and non-agent Shells strictly over
  /// `(activeHostScope, scopedWorkspaceKey)`, ignoring `agentStatusFilter`
  /// (`NAV.md` §2.5, §4.1).
  ({int agents, int shells}) entityCounts({
    String? hostScope,
    WorkspaceKey? workspaceScope,
  }) {
    var agents = 0;
    var shells = 0;
    for (final machine in machineSource.machines) {
      if (hostScope != null && hostScope != machine.id) continue;
      final graph = _machineStates[machine.id]?.snapshot;
      if (graph == null) continue;
      for (final ws in graph.workspaces) {
        if (workspaceScope != null &&
            workspaceScope != WorkspaceKey(machine.id, ws.workspaceId)) {
          continue;
        }
        for (final pane in graph.panesForWorkspace(ws.workspaceId)) {
          if (graph.agentForPane(pane.paneId) != null) {
            agents++;
          } else {
            shells++;
          }
        }
      }
    }
    return (agents: agents, shells: shells);
  }

  int get agentsCount => entityCounts(
    hostScope: _activeHostScope,
    workspaceScope: _scopedWorkspaceKey,
  ).agents;

  int get shellsCount => entityCounts(
    hostScope: _activeHostScope,
    workspaceScope: _scopedWorkspaceKey,
  ).shells;

  /// Builds desktop-ordered [HostAgentGroup]s filtered by [activeHostScope],
  /// [scopedWorkspaceKey], and optional [entityView] (hiding workspaces with
  /// zero entries in [entityView] per `NAV.md` §2.5).
  List<HostAgentGroup> buildHostGroups({
    bool respectScopes = true,
    FeedEntityView? entityView,
  }) {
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
          final agents = <AgentEntry>[];
          final shells = <AgentEntry>[];
          for (final pane in graph.panesForWorkspace(ws.workspaceId)) {
            final agent = graph.agentForPane(pane.paneId);
            final tab = graph.tabById(pane.tabId);
            final entry = AgentEntry(pane: pane, agent: agent, tab: tab);
            if (agent != null) {
              agents.add(entry);
            } else {
              shells.add(entry);
            }
          }
          if (entityView == FeedEntityView.agents && agents.isEmpty) {
            continue;
          }
          if (entityView == FeedEntityView.shells && shells.isEmpty) {
            continue;
          }
          wsGroups.add(
            WorkspaceAgentGroup(
              workspace: ws,
              agents: agents,
              shells: shells,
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

  /// Scopes the feed to [machineId] (`null` = `ALL HOSTS`). Choosing another
  /// host, or `ALL HOSTS`, clears the workspace scope and the remembered host
  /// scope (`NAV.md` §2.5); re-choosing the workspace's own host keeps it.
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
        (machineId == null ||
            (_activeHostScope != null &&
                _scopedWorkspaceKey!.machineId != _activeHostScope))) {
      _scopedWorkspaceKey = null;
      _agentStatusFilter = AgentStatusFilter.all;
    }
    _notify();
  }

  /// `WS-DETAIL` **`SCOPE WORKSPACE`**: scopes the feed to [key] (host scope =
  /// its host), remembering the host scope that was active (`null` for
  /// `ALL HOSTS`) for [clearWorkspaceScope].
  void scopeWorkspace(WorkspaceKey key) {
    if (machineSource.machineById(key.machineId) == null) return;
    if (_scopedWorkspaceKey == null) {
      _rememberedHostScope = _activeHostScope;
      _hasRememberedHostScope = true;
    }
    _hostScopeExplicitlySelected = true;
    _activeHostScope = key.machineId;
    _scopedWorkspaceKey = key;
    _agentStatusFilter = AgentStatusFilter.all;
    _notify();
  }

  /// The `FEED-SCOPED-WS` bar `×`: clears the workspace scope and restores the
  /// host scope remembered by [scopeWorkspace] (the current host scope when that
  /// host is gone, or when none was remembered).
  void clearWorkspaceScope() {
    if (_scopedWorkspaceKey == null) return;
    final hadRemembered = _hasRememberedHostScope;
    final remembered = _rememberedHostScope;
    _scopedWorkspaceKey = null;
    _agentStatusFilter = AgentStatusFilter.all;
    if (hadRemembered) {
      if (remembered == null) {
        _hostScopeExplicitlySelected = false;
        _activeHostScope = machineSource.machines.length == 1
            ? machineSource.machines.single.id
            : null;
      } else if (machineSource.machineById(remembered) != null) {
        _hostScopeExplicitlySelected = true;
        _activeHostScope = remembered;
      }
    }
    _notify();
  }

  void setEntityView(FeedEntityView view) {
    final viewChanged = _activeEntityView != view;
    var scopeCleared = false;
    _activeEntityView = view;
    if (_scopedWorkspaceKey != null) {
      final counts = entityCounts(
        hostScope: _activeHostScope,
        workspaceScope: _scopedWorkspaceKey,
      );
      final countInView = view == FeedEntityView.agents
          ? counts.agents
          : counts.shells;
      if (countInView == 0) {
        _scopedWorkspaceKey = null;
        _agentStatusFilter = AgentStatusFilter.all;
        scopeCleared = true;
      }
    }
    if (view == FeedEntityView.shells &&
        _agentStatusFilter != AgentStatusFilter.all) {
      _agentStatusFilter = AgentStatusFilter.all;
      scopeCleared = true;
    }
    if (viewChanged || scopeCleared) {
      _notify();
    }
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

  void expandPane(PaneKey key) {
    if (!_expandedPaneKeys.contains(key)) {
      _expandedPaneKeys.add(key);
    }
    _notify();
  }

  void foldPane(PaneKey key) {
    _expandedPaneKeys.remove(key);
    if (_fullscreenPaneKey == key) {
      _fullscreenPaneKey = null;
    }
    if (key != _focusedDetailPaneKey &&
        key != _dualRightPaneKey &&
        key != _fullscreenPaneKey) {
      _closedPaneTombstones.remove(key);
    }
    _notify();
  }

  void foldAllPanes({String? hostId}) {
    if (hostId == null) {
      _expandedPaneKeys.clear();
      _fullscreenPaneKey = null;
      _closedPaneTombstones.removeWhere(
        (k, _) => k != _focusedDetailPaneKey && k != _dualRightPaneKey,
      );
    } else {
      _expandedPaneKeys.removeWhere((k) => k.machineId == hostId);
      if (_fullscreenPaneKey?.machineId == hostId) {
        _fullscreenPaneKey = null;
      }
      _closedPaneTombstones.removeWhere(
        (k, _) =>
            k.machineId == hostId &&
            k != _focusedDetailPaneKey &&
            k != _dualRightPaneKey,
      );
    }
    _notify();
  }

  void openFullscreenPane(
    PaneKey key, {
    bool clearConflictingScopes = false,
    bool preserveStatusFilter = false,
  }) {
    _fullscreenPaneKey = key;
    final graph = _machineStates[key.machineId]?.snapshot;
    final pane = graph?.paneById(key.paneId);
    if (pane != null) {
      final isAgent = graph!.agentForPane(pane.paneId) != null;
      _activeEntityView = isAgent
          ? FeedEntityView.agents
          : FeedEntityView.shells;
      if (clearConflictingScopes) {
        if (_activeHostScope != null && _activeHostScope != key.machineId) {
          _activeHostScope = null;
          _hostScopeExplicitlySelected = false;
        }
        if (_scopedWorkspaceKey != null &&
            _scopedWorkspaceKey !=
                WorkspaceKey(key.machineId, pane.workspaceId)) {
          _scopedWorkspaceKey = null;
          _agentStatusFilter = AgentStatusFilter.all;
        }
      }
      if (!isAgent) {
        _agentStatusFilter = AgentStatusFilter.all;
      } else if (!preserveStatusFilter &&
          _scopedWorkspaceKey != null &&
          _agentStatusFilter != AgentStatusFilter.all &&
          !matchesStatusFilter(pane.agentStatus, _agentStatusFilter)) {
        _agentStatusFilter = AgentStatusFilter.all;
      }
    }
    _notify();
  }

  void setFullscreenPane(PaneKey? key) {
    if (_fullscreenPaneKey == key) return;
    _fullscreenPaneKey = key;
    _notify();
  }

  static bool matchesStatusFilter(
    AgentStatus status,
    AgentStatusFilter filter,
  ) {
    return switch (filter) {
      AgentStatusFilter.all => true,
      AgentStatusFilter.blocked => status == AgentStatus.blocked,
      AgentStatusFilter.working => status == AgentStatus.working,
      AgentStatusFilter.done => status == AgentStatus.done,
    };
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
    if (_fullscreenPaneKey == key) {
      _fullscreenPaneKey = null;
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
    final tab = pane != null ? graph?.tabById(pane.tabId) : null;
    final ws = pane != null ? graph?.workspaceById(pane.workspaceId) : null;
    final isAgent = agent != null;
    final agentKind = (isAgent && pane != null)
        ? PanePresentation.agentKind(agent, pane)
        : (isAgent ? AgentKind.generic : null);
    _closedPaneTombstones[key] = ClosedPaneTombstone(
      key: key,
      displayName: pane != null
          ? PanePresentation.displayName(pane, agent, tab)
          : 'Pane ${key.paneId}',
      hostShortName: machine?.name ?? key.machineId,
      workspaceLabel: ws != null ? '#${ws.number} ${ws.label}' : null,
      isAgent: isAgent,
      agentKind: agentKind,
      closedAt: _now(),
    );
    _notify();
  }

  // ---------------------------------------------------------------------------
  // Manual Resync (`NAV.md` §2.1)
  // ---------------------------------------------------------------------------

  /// Hosts of [hostScope] (`null` = every host) a manual Resync applies to:
  /// connected with a `live` or `syncError` session (`NAV.md` §2.1).
  List<String> resyncEligibleMachineIds({String? hostScope}) => [
    for (final machine in machineSource.machines)
      if ((hostScope == null || hostScope == machine.id) &&
          transportPool.stateFor(machine.id).phase ==
              ConnectionPhase.connected &&
          (_machineStates[machine.id]?.syncPhase == SessionSyncPhase.live ||
              _machineStates[machine.id]?.syncPhase ==
                  SessionSyncPhase.syncError))
        machine.id,
  ];

  /// Manual Resync of every eligible host in [hostScope] (pull-to-refresh,
  /// `Ctrl/Cmd+R`); keeps SSH and Channel 2 (`NAV.md` §2.1).
  Future<void> resyncScope({String? hostScope}) => Future.wait(<Future<void>>[
    for (final id in resyncEligibleMachineIds(hostScope: hostScope))
      resyncMachine(id),
  ]);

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
    // A stopped transport isolate must not surface as an unhandled async error.
    try {
      transportPool.resetSessionSyncBuffer(machineId, gen);
    } catch (_) {
      return;
    }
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
      _lastKnownHostNames.remove(id);
      _unmatchedSyncBoundaries.remove(id);
      _pluginFetchedGeneration.remove(id);
      _purgeNavigationForDeletedMachine(id);
    }

    // 2. Detect new machines and endpointKey edits (`NAV.md` §2.4).
    for (final machine in currentById.values) {
      final endpoint = EndpointKey.fromProfile(machine);
      final existing = _machineStates[machine.id];
      if (existing == null) {
        _lastKnownHostNames[machine.id] = machine.name;
        _machineStates[machine.id] = MachineSessionState(
          machineId: machine.id,
          endpointKey: endpoint,
        );
      } else if (existing.endpointKey != endpoint) {
        final previousHostName =
            _lastKnownHostNames[machine.id] ?? machine.name;
        _transitionOpenPanesToTombstones(
          machine.id,
          existing.snapshot,
          hostShortName: previousHostName,
        );
        _cleanupMachineRuntime(machine.id);
        _pluginFetchedGeneration.remove(machine.id);
        _lastKnownHostNames[machine.id] = machine.name;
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
      } else {
        _lastKnownHostNames[machine.id] = machine.name;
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
        previousGraph: priorGraph,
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
      final currentHostName =
          machineSource.machineById(machineId)?.name ?? machine.name;
      _reconcileNavigationAfterSnapshotReplace(
        machineId: machineId,
        previousGraph: priorGraph,
        nextGraph: graph,
        hostShortName: currentHostName,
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

  /// Triggers an immediate single-owner silent `session.snapshot` reconcile
  /// while [machineId] is `live` (e.g., to verify a pre-ack `'not_found'`
  /// targeted subscription error before mounting `TERM-PANE-CLOSED`).
  Future<void> reconcileMachineNow(String machineId) =>
      _runLiveReconcile(machineId);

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
      previousGraph: previousGraph,
      events: pendingEvents,
      isBufferReplay: false,
      isReconcileReplay: true,
    );
    final nextGraph = replayed.graph;

    _machineStates[machineId] = latest.copyWith(snapshot: () => nextGraph);
    // Do NOT re-apply _applyReplayedMoves during live reconcile: every event in
    // pendingEvents was already processed live by _onEventReceived -> _reconcileNavigationAfterSignals,
    // so replaying navigation side-effects here could overwrite newer user actions (e.g. setScopedWorkspace).
    final currentHostName =
        machineSource.machineById(machineId)?.name ?? machine.name;
    _reconcileNavigationAfterSnapshotReplace(
      machineId: machineId,
      previousGraph: previousGraph,
      nextGraph: nextGraph,
      hostShortName: currentHostName,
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

  void addPaneMoveListener(void Function(PaneKey from, PaneKey to) listener) {
    if (_disposed) return;
    _paneMoveListeners.add(listener);
  }

  void removePaneMoveListener(
    void Function(PaneKey from, PaneKey to) listener,
  ) {
    _paneMoveListeners.remove(listener);
  }

  /// Like [addPaneMoveListener] but told of EVERY pane ID change, also for a
  /// pane no navigation slot holds (the Fullscreen switcher keeps filtered-out
  /// panes it passed through).
  void addPaneIdChangeListener(
    void Function(PaneKey from, PaneKey to) listener,
  ) {
    if (_disposed) return;
    _paneIdChangeListeners.add(listener);
  }

  void removePaneIdChangeListener(
    void Function(PaneKey from, PaneKey to) listener,
  ) {
    _paneIdChangeListeners.remove(listener);
  }

  void _notifyPaneIdChange(PaneKey from, PaneKey to) {
    if (from == to) return;
    for (final listener in List<void Function(PaneKey from, PaneKey to)>.from(
      _paneIdChangeListeners,
    )) {
      try {
        listener(from, to);
      } catch (_) {}
    }
  }

  bool isOpenNavigationSlot(PaneKey key) => _isOpenNavigationSlot(key);

  bool _isOpenNavigationSlot(PaneKey key) {
    return _expandedPaneKeys.contains(key) ||
        _fullscreenPaneKey == key ||
        _focusedDetailPaneKey == key ||
        _dualRightPaneKey == key;
  }

  bool _isLiveOpenNavigationSlot(PaneKey key) {
    return !key.isTombstone &&
        !_closedPaneTombstones.containsKey(key) &&
        _isOpenNavigationSlot(key);
  }

  void _retargetPaneKey(PaneKey from, PaneKey to) {
    if (from.isTombstone || _closedPaneTombstones.containsKey(from)) return;
    for (var i = 0; i < _expandedPaneKeys.length; i++) {
      if (_expandedPaneKeys[i] == from) {
        _expandedPaneKeys[i] = to;
      }
    }
    if (_fullscreenPaneKey == from) _fullscreenPaneKey = to;
    if (_focusedDetailPaneKey == from) _focusedDetailPaneKey = to;
    if (_dualRightPaneKey == from) _dualRightPaneKey = to;
    for (final listener in List<void Function(PaneKey from, PaneKey to)>.from(
      _paneMoveListeners,
    )) {
      try {
        listener(from, to);
      } catch (_) {}
    }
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
    SessionGraph? previousGraph,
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

    final deferredWorkspaceById = <String, WorkspaceInfo>{
      if (previousGraph != null)
        for (final w in previousGraph.workspaces) w.workspaceId: w,
      for (final w in initialGraph.workspaces) w.workspaceId: w,
    };
    final deferredTabById = <String, TabInfo>{
      if (previousGraph != null)
        for (final t in previousGraph.tabs) t.tabId: t,
      for (final t in initialGraph.tabs) t.tabId: t,
    };
    final deferredPaneById = <String, PaneInfo>{
      if (previousGraph != null)
        for (final p in previousGraph.panes) p.paneId: p,
      for (final p in initialGraph.panes) p.paneId: p,
    };
    final deferredAgentById = <String, AgentInfo?>{
      if (previousGraph != null)
        for (final a in previousGraph.agents) a.paneId: a,
      for (final a in initialGraph.agents) a.paneId: a,
    };

    void updateDeferredPaneText({
      required String paneId,
      AgentStatus? agentStatus,
      String? agent,
      String? displayAgent,
      String? title,
    }) {
      final existingPane = deferredPaneById[paneId];
      if (existingPane != null) {
        deferredPaneById[paneId] = existingPane.copyWith(
          agentStatus: agentStatus,
          agent: agent != null ? () => agent : null,
          displayAgent: displayAgent != null ? () => displayAgent : null,
          title: title != null ? () => title : null,
        );
      }
      final existingAgent = deferredAgentById[paneId];
      if (existingAgent != null) {
        deferredAgentById[paneId] = existingAgent.copyWith(
          agentStatus: agentStatus,
          agent: agent != null ? () => agent : null,
          displayAgent: displayAgent != null ? () => displayAgent : null,
          title: title != null ? () => title : null,
        );
      }
    }

    void recordDeferredCloseMeta(String paneId, {PaneInfo? fallbackPane}) {
      final resolvedPane = deferredPaneById[paneId] ?? fallbackPane;
      if (resolvedPane == null) return;
      final isReleased = releasedReplayPaneIds.contains(paneId);
      final paneMeta = isReleased
          ? resolvedPane.copyWith(
              agent: () => null,
              displayAgent: () => null,
              agentSession: () => null,
            )
          : resolvedPane;
      removedMetaByPaneId.putIfAbsent(
        paneId,
        () => (
          pane: paneMeta,
          agent: isReleased ? null : deferredAgentById[paneId],
          tab: graph.tabById(paneMeta.tabId) ?? deferredTabById[paneMeta.tabId],
          workspace:
              graph.workspaceById(paneMeta.workspaceId) ??
              deferredWorkspaceById[paneMeta.workspaceId],
        ),
      );
    }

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
        recordDeferredCloseMeta(
          matched.pane.paneId,
          fallbackPane: matched.pane,
        );
      }
    }

    void closeDeferredWorkspace(String workspaceId) {
      resolvePreSnapshotClose(workspaceId: workspaceId);
      for (final p in deferredPaneById.values) {
        if (p.workspaceId == workspaceId) {
          recordDeferredCloseMeta(p.paneId);
        }
      }
    }

    for (final item in events) {
      switch (item) {
        case _PendingTargetedEvent(:final data):
          if (data is PaneAgentStatusChangedSubscriptionEvent) {
            updateDeferredPaneText(
              paneId: data.paneId,
              agentStatus: data.agentStatus,
              agent: data.agent,
              displayAgent: data.displayAgent,
              title: data.title,
            );
          }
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
              final graphAgent = graph.agentForPane(removedId);
              final deferredAgent = deferredAgentById[removedId];
              final isReleased = releasedReplayPaneIds.contains(removedId);
              final mergedAgent = graphAgent == null
                  ? (isReleased ? null : deferredAgent)
                  : (graphAgent.name != null ||
                            isReleased ||
                            deferredAgent?.name == null
                        ? graphAgent
                        : graphAgent.copyWith(name: () => deferredAgent!.name));
              removedMetaByPaneId[removedId] = (
                pane: pane,
                agent: mergedAgent,
                tab: graph.tabById(pane.tabId) ?? deferredTabById[pane.tabId],
                workspace:
                    graph.workspaceById(pane.workspaceId) ??
                    deferredWorkspaceById[pane.workspaceId],
              );
            }
          }
          final data = envelope.data;
          switch (data) {
            case WorkspaceCreatedEvent(:final workspace):
            case WorkspaceUpdatedEvent(:final workspace):
            case WorkspaceMetadataUpdatedEvent(:final workspace):
              deferredWorkspaceById[workspace.workspaceId] = workspace;
            case WorkspaceRenamedEvent(:final workspaceId, :final label):
              final existingWs = deferredWorkspaceById[workspaceId];
              if (existingWs != null) {
                deferredWorkspaceById[workspaceId] = existingWs.copyWith(
                  label: label,
                );
              }
            case WorkspaceMovedEvent():
            case WorkspaceReorderedEvent():
              // Replay for workspace move/reorder is strictly order-only (`NAV.md` §2.2).
              break;
            case WorktreeCreatedEvent(:final workspace):
            case WorktreeOpenedEvent(:final workspace):
              deferredWorkspaceById[workspace.workspaceId] = workspace;
            case WorktreeRemovedEvent(:final workspaceId, :final workspace):
              if (workspace != null) {
                deferredWorkspaceById[workspace.workspaceId] = workspace;
              } else {
                closeDeferredWorkspace(workspaceId);
              }
            case TabCreatedEvent(:final tab):
              deferredTabById[tab.tabId] = tab;
            case TabRenamedEvent(:final tabId, :final label):
              final existingTab = deferredTabById[tabId];
              if (existingTab != null) {
                deferredTabById[tabId] = existingTab.copyWith(label: label);
              }
            case PaneCreatedEvent(:final pane):
            case PaneUpdatedEvent(:final pane):
              deferredPaneById[pane.paneId] = pane;
              final existingAgent = deferredAgentById[pane.paneId];
              if (existingAgent != null) {
                deferredAgentById[pane.paneId] = existingAgent.copyWith(
                  workspaceId: pane.workspaceId,
                  tabId: pane.tabId,
                  agentStatus: pane.agentStatus,
                  agent: pane.agent != null ? () => pane.agent : null,
                  displayAgent: pane.displayAgent != null
                      ? () => pane.displayAgent
                      : null,
                  title: pane.title != null ? () => pane.title : null,
                );
              }
            case PaneAgentDetectedEvent(
              :final paneId,
              :final agent,
              :final finalStatus,
              :final released,
            ):
              if (released == true) {
                releasedReplayPaneIds.add(paneId);
                deferredAgentById[paneId] = null;
                final p = deferredPaneById[paneId];
                if (p != null) {
                  deferredPaneById[paneId] = p.copyWith(
                    agentStatus: finalStatus ?? AgentStatus.idle,
                    agent: () => null,
                    displayAgent: () => null,
                    agentSession: () => null,
                  );
                }
              } else {
                releasedReplayPaneIds.remove(paneId);
                final p = deferredPaneById[paneId];
                final updatedP = (p != null && agent != null)
                    ? p.copyWith(agent: () => agent)
                    : p;
                if (updatedP != null) {
                  deferredPaneById[paneId] = updatedP;
                }
                final a = deferredAgentById[paneId];
                if (a != null) {
                  deferredAgentById[paneId] = agent != null
                      ? a.copyWith(agent: () => agent)
                      : a;
                } else if (updatedP != null) {
                  deferredAgentById[paneId] = AgentInfo(
                    terminalId: updatedP.terminalId,
                    agentStatus: updatedP.agentStatus,
                    workspaceId: updatedP.workspaceId,
                    tabId: updatedP.tabId,
                    paneId: updatedP.paneId,
                    focused: updatedP.focused,
                    revision: updatedP.revision,
                    agent: updatedP.agent,
                    displayAgent: updatedP.displayAgent,
                    agentSession: updatedP.agentSession,
                    cwd: updatedP.cwd,
                    foregroundCwd: updatedP.foregroundCwd,
                    title: updatedP.title,
                    terminalTitle: updatedP.terminalTitle,
                    terminalTitleStripped: updatedP.terminalTitleStripped,
                    stateLabels: updatedP.stateLabels,
                  );
                }
              }
            case PaneAgentStatusChangedEventData(
              :final paneId,
              :final agentStatus,
              :final agent,
              :final displayAgent,
              :final title,
            ):
              updateDeferredPaneText(
                paneId: paneId,
                agentStatus: agentStatus,
                agent: agent,
                displayAgent: displayAgent,
                title: title,
              );
            case PaneMovedEvent(
              :final previousPaneId,
              :final pane,
              :final createdWorkspace,
              :final createdTab,
              :final closedTabId,
              :final closedWorkspaceId,
            ):
              if (createdWorkspace != null) {
                deferredWorkspaceById[createdWorkspace.workspaceId] =
                    createdWorkspace;
              }
              if (createdTab != null) {
                deferredTabById[createdTab.tabId] = createdTab;
              }
              final graphAgent = graph.agentForPane(previousPaneId);
              final prevDeferredAgent = deferredAgentById[previousPaneId];
              final prevWasReleased = releasedReplayPaneIds.contains(
                previousPaneId,
              );
              final prevAgent = graphAgent == null
                  ? (prevWasReleased ? null : prevDeferredAgent)
                  : (graphAgent.name != null ||
                            prevWasReleased ||
                            prevDeferredAgent?.name == null
                        ? graphAgent
                        : graphAgent.copyWith(
                            name: () => prevDeferredAgent!.name,
                          ));
              if (releasedReplayPaneIds.contains(previousPaneId) &&
                  pane.agent == null &&
                  pane.displayAgent == null) {
                releasedReplayPaneIds.add(pane.paneId);
                deferredAgentById[pane.paneId] = null;
              } else {
                releasedReplayPaneIds.remove(pane.paneId);
                deferredAgentById[pane.paneId] = prevAgent?.copyWith(
                  paneId: pane.paneId,
                  workspaceId: pane.workspaceId,
                  tabId: pane.tabId,
                  agent: () => pane.agent ?? prevAgent.agent,
                  displayAgent: () =>
                      pane.displayAgent ?? prevAgent.displayAgent,
                  title: () => pane.title ?? prevAgent.title,
                  terminalTitleStripped: () =>
                      pane.terminalTitleStripped ??
                      prevAgent.terminalTitleStripped,
                );
              }
              deferredPaneById[pane.paneId] = pane;

              final signals = reduced.signals;
              if (signals.movedFromPaneId != null &&
                  signals.movedToPaneId != null) {
                movedDestinationTabs.add((
                  workspaceId: pane.workspaceId,
                  tabId: pane.tabId,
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
                  toWorkspaceId: signals.movedToWorkspaceId ?? pane.workspaceId,
                ));
              } else {
                final existingDest = graph.paneById(pane.paneId);
                final existingPrev = graph.paneById(previousPaneId);
                final reflected =
                    existingDest != null &&
                    existingDest.workspaceId == pane.workspaceId &&
                    existingDest.tabId == pane.tabId &&
                    existingDest.revision >= pane.revision;
                if (reflected) {
                  flushPreSnapshotAncestors(
                    previousPaneId,
                    data.previousWorkspaceId,
                  );
                  appliedMoves.add((
                    fromPaneId: previousPaneId,
                    toPaneId: pane.paneId,
                    fromWorkspaceId: data.previousWorkspaceId,
                    toWorkspaceId: pane.workspaceId,
                  ));
                } else if ((existingPrev == null && existingDest == null) ||
                    (existingDest != null &&
                        existingDest.revision > pane.revision &&
                        (existingPrev == null ||
                            previousPaneId == pane.paneId ||
                            existingPrev != existingDest))) {
                  preSnapshotMoves.add(data);
                }
              }
              if (closedTabId != null || closedWorkspaceId != null) {
                resolvePreSnapshotClose(
                  tabId: closedTabId,
                  workspaceId: closedWorkspaceId,
                  excludePaneId: pane.paneId,
                );
              }
            case PaneClosedEvent(:final paneId):
              resolvePreSnapshotClose(paneId: paneId);
              recordDeferredCloseMeta(paneId);
            case TabClosedEvent(:final tabId):
              resolvePreSnapshotClose(tabId: tabId);
              for (final p in deferredPaneById.values) {
                if (p.tabId == tabId) {
                  recordDeferredCloseMeta(p.paneId);
                }
              }
            case WorkspaceClosedEvent(:final workspaceId):
              closeDeferredWorkspace(workspaceId);
            default:
              break;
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
        if (layout != null &&
            SessionGraph.layoutCoversTabPanes(layout, tabPaneIds)) {
          graph = graph.reorderTabByLayout(layout);
        } else {
          needsUnpositionedReconcile = true;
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
      _notifyPaneIdChange(fromKey, toKey);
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

  void _clearEmptyScopedWorkspaceIfNeeded(
    String machineId,
    SessionGraph nextGraph,
  ) {
    if (_scopedWorkspaceKey == null ||
        _scopedWorkspaceKey!.machineId != machineId) {
      return;
    }
    final wsId = _scopedWorkspaceKey!.workspaceId;
    if (nextGraph.workspaceById(wsId) == null) {
      _scopedWorkspaceKey = null;
      _agentStatusFilter = AgentStatusFilter.all;
      return;
    }
    final hasMatching = nextGraph.panesForWorkspace(wsId).any((p) {
      final isAgent = nextGraph.agentForPane(p.paneId) != null;
      return _activeEntityView == FeedEntityView.agents ? isAgent : !isAgent;
    });
    if (!hasMatching) {
      _scopedWorkspaceKey = null;
      _agentStatusFilter = AgentStatusFilter.all;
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
      _notifyPaneIdChange(fromKey, toKey);
      if (fromKey != toKey && wasInspected) {
        _retargetPaneKey(fromKey, toKey);
      }
      final movedSecondaryOnly =
          _dualRightPaneKey == toKey && _focusedDetailPaneKey != toKey;
      if (wasInspected &&
          !movedSecondaryOnly &&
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

    if (signals.detectedAgentPaneId != null) {
      final detectedKey = PaneKey(machineId, signals.detectedAgentPaneId!);
      if (_fullscreenPaneKey == detectedKey) {
        _activeEntityView = signals.detectedAgentReleased
            ? FeedEntityView.shells
            : FeedEntityView.agents;
        if (_activeEntityView == FeedEntityView.shells) {
          _agentStatusFilter = AgentStatusFilter.all;
        }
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

    _clearEmptyScopedWorkspaceIfNeeded(machineId, nextGraph);
  }

  void _reconcileNavigationAfterSnapshotReplace({
    required String machineId,
    required SessionGraph? previousGraph,
    required SessionGraph nextGraph,
    required String hostShortName,
    Map<String, _RemovedReplayPaneMeta>? removedMetaByPaneId,
    Set<String>? releasedReplayPaneIds,
  }) {
    if (_fullscreenPaneKey != null &&
        _fullscreenPaneKey!.machineId == machineId &&
        !_fullscreenPaneKey!.isTombstone) {
      final fsPane = nextGraph.paneById(_fullscreenPaneKey!.paneId);
      if (fsPane != null) {
        final isAgent = nextGraph.agentForPane(fsPane.paneId) != null;
        _activeEntityView = isAgent
            ? FeedEntityView.agents
            : FeedEntityView.shells;
        if (!isAgent) {
          _agentStatusFilter = AgentStatusFilter.all;
        }
      }
    }

    _clearEmptyScopedWorkspaceIfNeeded(machineId, nextGraph);

    final openKeys = <PaneKey>{
      ..._expandedPaneKeys.where((k) => k.machineId == machineId),
      if (_fullscreenPaneKey?.machineId == machineId) _fullscreenPaneKey!,
      if (_focusedDetailPaneKey?.machineId == machineId) _focusedDetailPaneKey!,
      if (_dualRightPaneKey?.machineId == machineId) _dualRightPaneKey!,
    };
    for (final key in openKeys) {
      if (key.isTombstone || _closedPaneTombstones.containsKey(key)) continue;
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
      if (_fullscreenPaneKey?.machineId == machineId) _fullscreenPaneKey!,
      if (_focusedDetailPaneKey?.machineId == machineId) _focusedDetailPaneKey!,
      if (_dualRightPaneKey?.machineId == machineId) _dualRightPaneKey!,
    };
    for (final key in openKeys) {
      if (key.isTombstone) continue;
      _captureTombstoneIfOpen(
        key: key,
        previousGraph: previousGraph,
        hostShortName: hostShortName,
      );
      final tombstone = _closedPaneTombstones.remove(key);
      if (tombstone != null) {
        // Keep retained tombstones from a superseded endpoint isolated from
        // any Protocol 22 pane IDs emitted or opened on the replacement endpoint.
        final isolatedKey = PaneKey(
          machineId,
          key.paneId,
          tombstoneId: ++_tombstoneEpochSeq,
        );
        for (var i = 0; i < _expandedPaneKeys.length; i++) {
          if (_expandedPaneKeys[i] == key) {
            _expandedPaneKeys[i] = isolatedKey;
          }
        }
        if (_fullscreenPaneKey == key) _fullscreenPaneKey = isolatedKey;
        if (_focusedDetailPaneKey == key) _focusedDetailPaneKey = isolatedKey;
        if (_dualRightPaneKey == key) _dualRightPaneKey = isolatedKey;
        _closedPaneTombstones[isolatedKey] = ClosedPaneTombstone(
          key: isolatedKey,
          displayName: tombstone.displayName,
          hostShortName: tombstone.hostShortName,
          workspaceLabel: tombstone.workspaceLabel,
          isAgent: tombstone.isAgent,
          agentKind: tombstone.agentKind,
          closedAt: tombstone.closedAt,
        );
      }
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
    final tab = hasReplayMeta
        ? replayMeta?.tab
        : (pane != null ? previousGraph?.tabById(pane.tabId) : null);
    final ws = hasReplayMeta
        ? replayMeta?.workspace
        : (pane != null
              ? previousGraph?.workspaceById(pane.workspaceId)
              : null);
    final isAgent = agent != null;
    final agentKind = (isAgent && pane != null)
        ? PanePresentation.agentKind(agent, pane)
        : (isAgent ? AgentKind.generic : null);
    _closedPaneTombstones[key] = ClosedPaneTombstone(
      key: key,
      displayName: pane != null
          ? PanePresentation.displayName(pane, agent, tab)
          : 'Pane ${key.paneId}',
      hostShortName: hostShortName,
      workspaceLabel: ws != null ? '#${ws.number} ${ws.label}' : null,
      isAgent: isAgent,
      agentKind: agentKind,
      closedAt: _now(),
    );
  }

  void _purgeNavigationForDeletedMachine(String machineId) {
    if (_scopedWorkspaceKey?.machineId == machineId) {
      _scopedWorkspaceKey = null;
      _agentStatusFilter = AgentStatusFilter.all;
    }
    _expandedPaneKeys.removeWhere((k) => k.machineId == machineId);
    if (_fullscreenPaneKey?.machineId == machineId) _fullscreenPaneKey = null;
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
    _paneMoveListeners.clear();
    _paneIdChangeListeners.clear();
  }
}
