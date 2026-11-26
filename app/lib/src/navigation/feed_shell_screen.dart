/// Adaptive `/feed` navigation shell (`FEED-BY-WS`, `FEED-SCOPED-HOST`,
/// `FEED-SCOPED-WS`, `WS-DETAIL`, `NAV-HOST-SWITCHER`, `NAV-TRIAGE`,
/// `FEED-SYNCING`, `FEED-STALE`, `FEED-SYNC-ERR`, `NAV-HOME-EMPTY`,
/// `LAND-FEED-SPLIT`, `LAND-TERM-FULL`, `TAB-MASTER-DETAIL`, `TAB-DUAL-TERM`)
/// per `NAV.md` §4.1–§4.3 and `NAV-P3`.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'feed_pane_stage.dart';
import 'feed_presentation.dart';
import 'feed_sheets.dart';
import 'pane_preview_controller.dart';
import 'plugin_extension.dart';

/// Primary adaptive Live Agent Feed (`/feed`) screen.
class FeedShellScreen extends StatefulWidget {
  const FeedShellScreen({
    super.key,
    required this.sessionStore,
    required this.machineController,
    this.paneStreamCoordinator,
    this.initialHostScope,
    this.onOpenHosts,
    this.onOpenDiagnostics,
    this.onOpenAgent,
    this.paneSlotBuilder,
    this.paneHeaderActionsBuilder,
    this.paneBodyBuilder,
    this.terminalHeaderActionsBuilder,
    this.streamsIndicatorLabel,
    this.streamsIndicatorTone = HerdrTone.accent,
    this.pluginRegistry = const PluginExtensionRegistry.empty(),
  });

  final SessionStoreController sessionStore;
  final MachineShellController machineController;
  final PaneStreamCoordinator? paneStreamCoordinator;
  final String? initialHostScope;
  final VoidCallback? onOpenHosts;
  final void Function(MachineProfile machine)? onOpenDiagnostics;
  final void Function(PaneKey key)? onOpenAgent;
  final FeedPaneSlotBuilder? paneSlotBuilder;
  final FeedPaneHeaderActionsBuilder? paneHeaderActionsBuilder;
  final PaneTerminalBuilder? paneBodyBuilder;
  final PaneTerminalHeaderActionsBuilder? terminalHeaderActionsBuilder;
  final String? streamsIndicatorLabel;
  final HerdrTone streamsIndicatorTone;
  final PluginExtensionRegistry pluginRegistry;

  @override
  State<FeedShellScreen> createState() => _FeedShellScreenState();
}

class _FeedShellScreenState extends State<FeedShellScreen>
    with WidgetsBindingObserver {
  bool _landscapeFullTerm = false;
  bool _tabletDualMode = false;
  bool _initialPaneSyncScheduled = false;
  bool _modalCheckScheduled = false;
  bool _dualExitScheduled = false;
  bool _visibleSyncScheduled = false;

  bool _modalOpen = false;
  String? _lastPromptedMachineId;
  int? _lastPromptedHandshakeId;
  ModalRoute<dynamic>? _observedRoute;

  late PanePreviewController _previewController;
  final GlobalKey _multiFeedScrollKey = GlobalKey();
  final Map<PaneKey, GlobalKey> _multiAccordionKeys = <PaneKey, GlobalKey>{};
  final Object _routeActivationToken = Object();
  Set<PaneKey> _lastReportedVisiblePanes = const <PaneKey>{};
  List<PaneKey> _lastSyncedExpandedKeys = const <PaneKey>[];
  bool _multiOpenScrollActive = false;
  bool? _lastReportedSingleColumn;

  bool get _hasCustomBodyBuilder =>
      widget.paneBodyBuilder != null || widget.paneSlotBuilder != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final initialScope = widget.initialHostScope;
    if (initialScope != null) {
      if (widget.sessionStore.activeHostScope != initialScope) {
        widget.sessionStore.setHostScope(initialScope);
      }
      final snapped = widget.sessionStore.snappedPaneKey;
      if (snapped != null && snapped.machineId != initialScope) {
        widget.sessionStore.setSnappedPane(null);
      }
    }
    _previewController = _createPreviewController();
    widget.sessionStore.addListener(_onStoreChanged);
    widget.machineController.addListener(_onMachineChanged);
    widget.paneStreamCoordinator?.addListener(_onStreamCoordinatorChanged);
    _syncInitialLifecycle();
    _scheduleFocusedModalCheck();
  }

  PanePreviewController _createPreviewController() {
    final controller = PanePreviewController(
      sessionStore: widget.sessionStore,
      transportPool: widget.machineController.transportPool,
      paneStreamCoordinator: widget.paneStreamCoordinator,
    );
    controller.setStandaloneEnabled(!_hasCustomBodyBuilder);
    controller.addListener(_onPreviewChanged);
    return controller;
  }

  void _syncInitialLifecycle() {
    final state = WidgetsBinding.instance.lifecycleState;
    final paused =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    _previewController.setLifecyclePaused(paused);
    widget.paneStreamCoordinator?.setLifecyclePaused(paused);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool? paused = switch (state) {
      AppLifecycleState.resumed => false,
      AppLifecycleState.paused || AppLifecycleState.detached => true,
      AppLifecycleState.inactive || AppLifecycleState.hidden => null,
    };
    if (paused == null) return;
    _previewController.setLifecyclePaused(paused);
    widget.paneStreamCoordinator?.setLifecyclePaused(paused);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final routeActive = TickerMode.valuesOf(context).enabled;
    _previewController.setRouteActive(routeActive);
    widget.paneStreamCoordinator?.setRouteActive(
      routeActive,
      owner: _routeActivationToken,
    );

    final route = ModalRoute.of(context);
    if (!identical(route, _observedRoute)) {
      _observedRoute?.secondaryAnimation?.removeStatusListener(
        _onSecondaryAnimationStatus,
      );
      _observedRoute = route;
      _observedRoute?.secondaryAnimation?.addStatusListener(
        _onSecondaryAnimationStatus,
      );
    }
    if (route?.isCurrent == true) {
      _scheduleFocusedModalCheck();
    }
  }

  void _onSecondaryAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      _scheduleFocusedModalCheck();
    }
  }

  void _scheduleFocusedModalCheck() {
    if (_modalCheckScheduled || !mounted) return;
    _modalCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _modalCheckScheduled = false;
      if (mounted) _maybeOpenFocusedModal();
    });
  }

  @override
  void didUpdateWidget(FeedShellScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionStore != widget.sessionStore) {
      oldWidget.sessionStore.removeListener(_onStoreChanged);
      widget.sessionStore.addListener(_onStoreChanged);
    }
    if (oldWidget.machineController != widget.machineController) {
      oldWidget.machineController.removeListener(_onMachineChanged);
      widget.machineController.addListener(_onMachineChanged);
    }
    if (oldWidget.paneStreamCoordinator != widget.paneStreamCoordinator) {
      oldWidget.paneStreamCoordinator?.removeListener(
        _onStreamCoordinatorChanged,
      );
      widget.paneStreamCoordinator?.addListener(_onStreamCoordinatorChanged);
    }
    if (oldWidget.sessionStore != widget.sessionStore ||
        oldWidget.machineController != widget.machineController ||
        oldWidget.paneStreamCoordinator != widget.paneStreamCoordinator) {
      unawaited(_previewController.dispose());
      _previewController = _createPreviewController();
      _syncInitialLifecycle();
      if (mounted) {
        final routeActive = TickerMode.valuesOf(context).enabled;
        _previewController.setRouteActive(routeActive);
      }
      _lastReportedVisiblePanes = const <PaneKey>{};
    } else if ((oldWidget.paneBodyBuilder != null ||
            oldWidget.paneSlotBuilder != null) !=
        _hasCustomBodyBuilder) {
      _previewController.setStandaloneEnabled(!_hasCustomBodyBuilder);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _observedRoute?.secondaryAnimation?.removeStatusListener(
      _onSecondaryAnimationStatus,
    );
    _observedRoute = null;
    widget.sessionStore.removeListener(_onStoreChanged);
    widget.machineController.removeListener(_onMachineChanged);
    widget.paneStreamCoordinator?.removeListener(_onStreamCoordinatorChanged);
    widget.paneStreamCoordinator?.setRouteActive(
      false,
      owner: _routeActivationToken,
    );
    unawaited(_previewController.dispose());
    super.dispose();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onMachineChanged() {
    if (!mounted) return;
    setState(() {});
    _maybeOpenFocusedModal();
  }

  void _onStreamCoordinatorChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onPreviewChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _exitTabletDualMode() {
    if (widget.sessionStore.dualRightPaneKey != null) {
      widget.sessionStore.setDualRightPane(null);
    }
    if (_tabletDualMode) {
      setState(() => _tabletDualMode = false);
    }
  }

  void _restoreLeftScopeBeforeExitingDual(ResolvedFeedAgent? leftAgent) {
    if (widget.sessionStore.scopedWorkspaceKey == null || leftAgent == null) {
      return;
    }
    final leftWsKey = WorkspaceKey(
      leftAgent.machine.id,
      leftAgent.workspace.workspaceId,
    );
    if (widget.sessionStore.scopedWorkspaceKey != leftWsKey) {
      final savedFilter = widget.sessionStore.agentStatusFilter;
      widget.sessionStore.setScopedWorkspace(leftWsKey);
      if (savedFilter != AgentStatusFilter.all) {
        widget.sessionStore.setAgentStatusFilter(savedFilter);
      }
    }
  }

  void _maybeOpenFocusedModal() {
    if (_modalOpen || !mounted) return;
    if (widget.machineController.areAllConnectionsBlockedByKnownHosts) return;

    final focusedId = widget.machineController.focusedMachineId;
    if (focusedId == null) return;

    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;

    final machine = widget.machineController.machineById(focusedId);
    if (machine == null) return;

    final state = widget.machineController.stateFor(machine.id);
    if (state.phase == ConnectionPhase.awaitingHostKey &&
        state.hostKeyChallenge != null) {
      final hsId = state.hostKeyChallenge!.handshakeId;
      if (_lastPromptedMachineId == machine.id &&
          _lastPromptedHandshakeId == hsId) {
        return;
      }
      _lastPromptedMachineId = machine.id;
      _lastPromptedHandshakeId = hsId;
      unawaited(_openSecurityModal(machine, openedFromMismatchError: false));
    } else if (state.phase == ConnectionPhase.awaitingAuthCheck &&
        state.authCheck != null) {
      final hsId = state.authCheck!.handshakeId;
      if (_lastPromptedMachineId == machine.id &&
          _lastPromptedHandshakeId == hsId) {
        return;
      }
      _lastPromptedMachineId = machine.id;
      _lastPromptedHandshakeId = hsId;
      unawaited(_openSecurityModal(machine, openedFromMismatchError: false));
    }
  }

  Future<void> _openSecurityModal(
    MachineProfile machine, {
    required bool openedFromMismatchError,
  }) async {
    if (_modalOpen || !mounted) return;
    _modalOpen = true;
    try {
      await showMachineSecurityModal(
        context: context,
        controller: widget.machineController,
        machine: machine,
        openedFromMismatchError: openedFromMismatchError,
      );
    } finally {
      _modalOpen = false;
      _lastPromptedMachineId = null;
      _lastPromptedHandshakeId = null;
      if (mounted) {
        _maybeOpenFocusedModal();
      }
    }
  }

  Future<void> _openHostSwitcher() async {
    final initialStore = widget.sessionStore;
    final initialMachineController = widget.machineController;
    final result = await showHostSwitcherSheet(
      context: context,
      sessionStore: initialStore,
      machineController: initialMachineController,
      pluginRegistry: widget.pluginRegistry,
    );
    if (!mounted ||
        !identical(widget.sessionStore, initialStore) ||
        !identical(widget.machineController, initialMachineController)) {
      return;
    }

    final connectionsBlocked =
        widget.machineController.areAllConnectionsBlockedByKnownHosts;

    switch (result) {
      case HostSwitcherSelectScope(:final machineId):
        if (machineId != null) {
          final currentMachine = widget.machineController.machineById(
            machineId,
          );
          if (currentMachine == null) return;
          final currentTransport = widget.machineController.stateFor(machineId);
          if (hasHostSecurityChallenge(currentTransport)) {
            if (connectionsBlocked) {
              widget.onOpenHosts?.call();
            } else {
              await _openSecurityModal(
                currentMachine,
                openedFromMismatchError:
                    currentTransport.phase == ConnectionPhase.error,
              );
            }
            return;
          }
          if (widget.sessionStore.activeHostScope != machineId) {
            _exitTabletDualMode();
          }
          widget.sessionStore.setHostScope(machineId);
        } else {
          widget.sessionStore.setHostScope(null);
        }
      case HostSwitcherOpenSecurity(:final machine):
        if (connectionsBlocked) {
          widget.onOpenHosts?.call();
          return;
        }
        final currentMachine = widget.machineController.machineById(machine.id);
        if (currentMachine == null) return;
        final currentTransport = widget.machineController.stateFor(
          currentMachine.id,
        );
        if (!hasHostSecurityChallenge(currentTransport)) return;
        await _openSecurityModal(
          currentMachine,
          openedFromMismatchError:
              currentTransport.phase == ConnectionPhase.error,
        );
      case HostSwitcherConnectMachine(:final machine):
        if (connectionsBlocked) return;
        final currentMachine = widget.machineController.machineById(machine.id);
        if (currentMachine == null) return;
        widget.machineController.connectInteractive(currentMachine);
        _maybeOpenFocusedModal();
      case HostSwitcherRetryMachine(:final machine):
        if (connectionsBlocked) return;
        final currentMachine = widget.machineController.machineById(machine.id);
        if (currentMachine == null) return;
        widget.machineController.retryInteractive(currentMachine);
        _maybeOpenFocusedModal();
      case HostSwitcherResyncMachine(:final machineId):
        if (widget.machineController.machineById(machineId) == null) return;
        unawaited(widget.sessionStore.resyncMachine(machineId));
      case HostSwitcherDisconnectMachine(:final machineId):
        if (widget.machineController.machineById(machineId) == null) return;
        widget.machineController.disconnectMachine(machineId);
      case HostSwitcherOpenDiagnostics(:final machine):
        final currentMachine = widget.machineController.machineById(machine.id);
        if (currentMachine == null) return;
        widget.onOpenDiagnostics?.call(currentMachine);
      case HostSwitcherOpenHosts():
        widget.onOpenHosts?.call();
      case HostSwitcherOpenPlugin(
        :final machineId,
        :final extension,
        :final plugin,
      ):
        if (widget.machineController.machineById(machineId) == null) return;
        extension.onOpen(context, machineId: machineId, plugin: plugin);
      case null:
        _maybeOpenFocusedModal();
    }
  }

  Future<void> _openBlockedTriage() async {
    final initialStore = widget.sessionStore;
    final initialMachineController = widget.machineController;
    final result = await showBlockedTriageSheet(
      context: context,
      sessionStore: initialStore,
    );
    if (!mounted ||
        !identical(widget.sessionStore, initialStore) ||
        !identical(widget.machineController, initialMachineController)) {
      return;
    }
    final currentMode = resolveFeedLayoutMode(MediaQuery.sizeOf(context));
    switch (result) {
      case BlockedTriageJump(:final item):
        final currentMachine = widget.machineController.machineById(
          item.machine.id,
        );
        final currentState = widget.sessionStore.stateFor(item.machine.id);
        final currentTransport = widget.machineController.stateFor(
          item.machine.id,
        );
        final currentPane = currentState?.snapshot?.paneById(item.pane.paneId);
        if (currentMachine == null ||
            currentState == null ||
            !isHostLive(currentTransport, currentState) ||
            currentPane == null ||
            currentPane.agentStatus != AgentStatus.blocked) {
          return;
        }
        final targetWsKey = WorkspaceKey(
          item.machine.id,
          currentPane.workspaceId,
        );
        if (widget.sessionStore.scopedWorkspaceKey != null &&
            widget.sessionStore.scopedWorkspaceKey != targetWsKey) {
          widget.sessionStore.setScopedWorkspace(null);
        } else if (widget.sessionStore.scopedWorkspaceKey == targetWsKey &&
            widget.sessionStore.agentStatusFilter != AgentStatusFilter.all &&
            widget.sessionStore.agentStatusFilter !=
                AgentStatusFilter.blocked) {
          widget.sessionStore.setAgentStatusFilter(AgentStatusFilter.all);
        }
        if (widget.sessionStore.activeHostScope != null &&
            widget.sessionStore.activeHostScope != item.machine.id) {
          widget.sessionStore.setHostScope(null);
        }
        if (currentMode == FeedLayoutMode.singleColumn) {
          _exitTabletDualMode();
          if (widget.onOpenAgent != null) {
            widget.onOpenAgent!.call(item.key);
          } else {
            widget.sessionStore.expandPane(item.key, snap: true);
          }
        } else if (currentMode == FeedLayoutMode.tablet &&
            _tabletDualMode &&
            widget.sessionStore.dualRightPaneKey != null) {
          final currentLeftKey = widget.sessionStore.focusedDetailPaneKey;
          if (item.key != currentLeftKey) {
            widget.sessionStore.setDualRightPane(item.key);
          }
        } else {
          _exitTabletDualMode();
          widget.sessionStore.setFocusedDetailPane(item.key);
        }
      case BlockedTriageViewStale(:final machineId):
        if (widget.machineController.machineById(machineId) == null) return;
        _exitTabletDualMode();
        widget.sessionStore.foldAllPanes();
        widget.sessionStore.setScopedWorkspace(null);
        widget.sessionStore.setHostScope(machineId);
      case null:
        _maybeOpenFocusedModal();
    }
  }

  Future<void> _openWorkspaceDetail({
    required WorkspaceKey workspaceKey,
  }) async {
    final initialStore = widget.sessionStore;
    final initialMachineController = widget.machineController;
    final result = await showWorkspaceDetailSheet(
      context: context,
      sessionStore: initialStore,
      machineController: initialMachineController,
      workspaceKey: workspaceKey,
    );
    if (!mounted ||
        !identical(widget.sessionStore, initialStore) ||
        !identical(widget.machineController, initialMachineController)) {
      return;
    }
    final currentMode = resolveFeedLayoutMode(MediaQuery.sizeOf(context));
    switch (result) {
      case WorkspaceDetailOpenAgent(:final paneKey):
        final currentPane = widget.sessionStore
            .stateFor(paneKey.machineId)
            ?.snapshot
            ?.paneById(paneKey.paneId);
        if (currentPane == null) return;
        if (currentMode == FeedLayoutMode.singleColumn) {
          _exitTabletDualMode();
          if (widget.onOpenAgent != null) {
            widget.onOpenAgent!.call(paneKey);
          } else {
            widget.sessionStore.expandPane(paneKey, snap: true);
          }
        } else {
          _exitTabletDualMode();
          widget.sessionStore.setFocusedDetailPane(paneKey);
        }
      case null:
        _maybeOpenFocusedModal();
    }
  }

  List<ResolvedFeedAgent> _flattenAgents(
    List<HostAgentGroup> groups, {
    AgentStatusFilter? filter,
  }) {
    final agents = <ResolvedFeedAgent>[];
    for (final g in groups) {
      for (final ws in g.workspaces) {
        for (final entry in ws.agents) {
          if (filter != null && !_matchesStatusFilter(entry, filter)) {
            continue;
          }
          agents.add(
            ResolvedFeedAgent(
              machine: g.machine,
              sessionState: g.sessionState,
              workspace: ws.workspace,
              pane: entry.pane,
              agent: entry.agent,
              cachedBranch: ws.cachedBranch,
            ),
          );
        }
      }
    }
    return agents;
  }

  ResolvedFeedAgent? _resolveFocusedAgent(
    FeedLayoutMode mode,
    List<HostAgentGroup> hostScopeGroups,
    List<ResolvedFeedAgent> visibleScopedAgents,
    List<ResolvedFeedAgent> allScopedAgents,
    List<ResolvedFeedAgent> allAgents,
  ) {
    final activeHostScope = widget.sessionStore.activeHostScope;
    final focusedKey = widget.sessionStore.focusedDetailPaneKey;
    final hasScopedWorkspace = widget.sessionStore.scopedWorkspaceKey != null;
    if (focusedKey != null &&
        (activeHostScope == null || focusedKey.machineId == activeHostScope)) {
      if (widget.sessionStore.closedPaneTombstones.containsKey(focusedKey)) {
        return null;
      }
      for (final a in visibleScopedAgents) {
        if (a.key == focusedKey) return a;
      }
      for (final a in allScopedAgents) {
        if (a.key == focusedKey) return a;
      }
      if (!hasScopedWorkspace) {
        for (final a in _flattenAgents(hostScopeGroups)) {
          if (a.key == focusedKey) return a;
        }
      } else if (mode == FeedLayoutMode.tablet &&
          _tabletDualMode &&
          widget.sessionStore.dualRightPaneKey != null) {
        // Keep left slot pinned to focusedKey if dual-right retargeted scope.
        for (final a in allAgents) {
          if (a.key == focusedKey) return a;
        }
      }
    }

    for (final g in hostScopeGroups) {
      final desktopFocusedId = g.sessionState.snapshot?.focusedPaneId;
      if (desktopFocusedId != null) {
        for (final a in visibleScopedAgents) {
          if (a.machine.id == g.machine.id &&
              a.pane.paneId == desktopFocusedId) {
            return a;
          }
        }
      }
    }

    if (visibleScopedAgents.isNotEmpty) return visibleScopedAgents.first;
    return allScopedAgents.isEmpty ? null : allScopedAgents.first;
  }

  void _syncFocusedDetailPane(
    FeedLayoutMode mode,
    ResolvedFeedAgent? resolved,
    ClosedPaneTombstone? focusedTombstone,
  ) {
    if (mode == FeedLayoutMode.singleColumn) return;
    if (focusedTombstone != null) return;
    final targetKey = resolved?.key;
    if (widget.sessionStore.focusedDetailPaneKey == targetKey) return;
    if (_initialPaneSyncScheduled) return;
    _initialPaneSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialPaneSyncScheduled = false;
      if (!mounted) return;
      final activeHostScope = widget.sessionStore.activeHostScope;
      final currentFocused = widget.sessionStore.focusedDetailPaneKey;
      if (currentFocused != null &&
          (activeHostScope == null ||
              currentFocused.machineId == activeHostScope) &&
          widget.sessionStore.closedPaneTombstones.containsKey(
            currentFocused,
          )) {
        return;
      }
      if (currentFocused != targetKey) {
        widget.sessionStore.setFocusedDetailPane(targetKey);
      }
    });
  }

  ResolvedFeedAgent? _resolveDualRightAgent(
    List<ResolvedFeedAgent> visibleScopedAgents,
    List<ResolvedFeedAgent> allAgents,
    PaneKey? leftKey,
  ) {
    final rightKey = widget.sessionStore.dualRightPaneKey;
    if (rightKey != null && rightKey != leftKey) {
      for (final a in visibleScopedAgents) {
        if (a.key == rightKey) return a;
      }
      // Preserve an already-open right pane (filter status shift, triage jump,
      // or cross-host pane) until explicitly swapped or closed.
      for (final a in allAgents) {
        if (a.key == rightKey) return a;
      }
    }
    return null;
  }

  void _enterTabletDualMode(
    List<ResolvedFeedAgent> scopedAgents,
    ResolvedFeedAgent leftAgent,
  ) {
    if (scopedAgents.length < 2) return;
    final leftIdx = scopedAgents.indexWhere((a) => a.key == leftAgent.key);
    final nextIdx = leftIdx >= 0 ? (leftIdx + 1) % scopedAgents.length : 1;
    final rightAgent = scopedAgents[nextIdx];
    if (rightAgent.key == leftAgent.key) return;
    widget.sessionStore.setFocusedDetailPane(leftAgent.key);
    widget.sessionStore.setDualRightPane(rightAgent.key);
    setState(() {
      _tabletDualMode = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final mode = resolveFeedLayoutMode(size);
    final showHostsInTopBar = size.width >= 600;
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;

    final allGroups = widget.sessionStore.buildHostGroups(respectScopes: false);
    final activeHostScope = widget.sessionStore.activeHostScope;
    final hostScopeGroups = activeHostScope == null
        ? allGroups
        : allGroups
              .where((g) => g.machine.id == activeHostScope)
              .toList(growable: false);
    final scopedGroups = widget.sessionStore.buildHostGroups(
      respectScopes: true,
    );
    final allAgents = _flattenAgents(allGroups);
    final allScopedAgents = _flattenAgents(scopedGroups);
    final activeFilter = widget.sessionStore.scopedWorkspaceKey != null
        ? widget.sessionStore.agentStatusFilter
        : null;
    final visibleScopedAgents = _flattenAgents(
      scopedGroups,
      filter: activeFilter,
    );

    final focusedAgent = _resolveFocusedAgent(
      mode,
      hostScopeGroups,
      visibleScopedAgents,
      allScopedAgents,
      allAgents,
    );
    final focusedKeyForTombstone = widget.sessionStore.focusedDetailPaneKey;
    final focusedTombstone =
        (focusedKeyForTombstone != null &&
            (activeHostScope == null ||
                focusedKeyForTombstone.machineId == activeHostScope))
        ? widget.sessionStore.closedPaneTombstones[focusedKeyForTombstone]
        : null;
    _syncFocusedDetailPane(mode, focusedAgent, focusedTombstone);
    final rightAgent = _tabletDualMode
        ? _resolveDualRightAgent(
            visibleScopedAgents,
            allAgents,
            focusedAgent?.key ?? focusedTombstone?.key,
          )
        : null;
    final rightKeyForTombstone = widget.sessionStore.dualRightPaneKey;
    final rightTombstone =
        (_tabletDualMode &&
            rightKeyForTombstone != null &&
            (activeHostScope == null ||
                rightKeyForTombstone.machineId == activeHostScope))
        ? widget.sessionStore.closedPaneTombstones[rightKeyForTombstone]
        : null;

    final effectiveLandscapeFull =
        isLandscape &&
        _landscapeFullTerm &&
        (focusedAgent != null || focusedTombstone != null);
    final effectiveTabletDual =
        mode == FeedLayoutMode.tablet &&
        _tabletDualMode &&
        (focusedAgent != null || focusedTombstone != null) &&
        (rightAgent != null || rightTombstone != null);
    if (_tabletDualMode && !effectiveTabletDual && !_dualExitScheduled) {
      _dualExitScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _dualExitScheduled = false;
        if (mounted && _tabletDualMode) {
          _exitTabletDualMode();
        }
      });
    }

    // Resolve single-column Proposal D snapped / multi-open state.
    final resolvedHostScope = widget.sessionStore.activeHostScope;
    final rawSnappedKey = mode == FeedLayoutMode.singleColumn
        ? widget.sessionStore.snappedPaneKey
        : null;
    final snappedKey =
        (rawSnappedKey != null &&
            (resolvedHostScope == null ||
                rawSnappedKey.machineId == resolvedHostScope))
        ? rawSnappedKey
        : null;
    ResolvedFeedAgent? snappedAgent;
    ClosedPaneTombstone? snappedTombstone;
    if (snappedKey != null) {
      snappedTombstone = widget.sessionStore.closedPaneTombstones[snappedKey];
      if (snappedTombstone == null) {
        for (final a in allAgents) {
          if (a.key == snappedKey) {
            snappedAgent = a;
            break;
          }
        }
      }
    }

    final scopedExpandedCount = resolvedHostScope == null
        ? widget.sessionStore.expandedPaneKeys.length
        : widget.sessionStore.expandedPaneKeys
              .where((k) => k.machineId == resolvedHostScope)
              .length;
    final isSingleColumnMultiOpen =
        mode == FeedLayoutMode.singleColumn &&
        snappedKey == null &&
        scopedExpandedCount > 0;

    _syncActiveCoordinatorAndPreview(
      mode: mode,
      snappedAgent: snappedAgent,
      isSingleColumnMultiOpen: isSingleColumnMultiOpen,
      effectiveTabletDual: effectiveTabletDual,
      focusedAgent: focusedAgent,
      rightAgent: rightAgent,
    );

    return HerdrScaffold(
      appBar: _buildTopBar(
        context,
        mode: mode,
        viewportWidth: size.width,
        showHostsInTopBar: showHostsInTopBar,
        hostScopeGroups: hostScopeGroups,
        effectiveLandscapeFull: effectiveLandscapeFull,
        effectiveTabletDual: effectiveTabletDual,
        focusedAgent: focusedAgent,
        focusedTombstone: focusedTombstone,
        rightAgent: rightAgent,
        rightTombstone: rightTombstone,
        snappedAgent: snappedAgent,
        snappedTombstone: snappedTombstone,
        isSingleColumnMultiOpen: isSingleColumnMultiOpen,
      ),
      body: _buildBody(
        context,
        mode: mode,
        hostScopeGroups: hostScopeGroups,
        scopedGroups: scopedGroups,
        allAgents: allAgents,
        visibleScopedAgents: visibleScopedAgents,
        effectiveLandscapeFull: effectiveLandscapeFull,
        effectiveTabletDual: effectiveTabletDual,
        focusedAgent: focusedAgent,
        focusedTombstone: focusedTombstone,
        rightAgent: rightAgent,
        rightTombstone: rightTombstone,
        snappedAgent: snappedAgent,
        snappedTombstone: snappedTombstone,
      ),
    );
  }

  void _syncActiveCoordinatorAndPreview({
    required FeedLayoutMode mode,
    required ResolvedFeedAgent? snappedAgent,
    required bool isSingleColumnMultiOpen,
    required bool effectiveTabletDual,
    required ResolvedFeedAgent? focusedAgent,
    required ResolvedFeedAgent? rightAgent,
  }) {
    final isSingle = mode == FeedLayoutMode.singleColumn;
    if (_lastReportedSingleColumn != isSingle) {
      _lastReportedSingleColumn = isSingle;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.paneStreamCoordinator?.setSingleColumnMode(isSingle);
      });
    }

    final Set<PaneKey> nextVisible;
    if (isSingle) {
      if (snappedAgent != null) {
        _multiOpenScrollActive = false;
        _lastSyncedExpandedKeys = const <PaneKey>[];
        nextVisible = <PaneKey>{snappedAgent.key};
      } else if (isSingleColumnMultiOpen) {
        final hostScope = widget.sessionStore.activeHostScope;
        final expandedKeys = hostScope == null
            ? widget.sessionStore.expandedPaneKeys
            : widget.sessionStore.expandedPaneKeys
                  .where((k) => k.machineId == hostScope)
                  .toList(growable: false);
        final expandedChanged = !_listEquals(
          _lastSyncedExpandedKeys,
          expandedKeys,
        );
        _lastSyncedExpandedKeys = List<PaneKey>.of(expandedKeys);
        if ((expandedChanged || !_multiOpenScrollActive) &&
            !_visibleSyncScheduled) {
          _visibleSyncScheduled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _visibleSyncScheduled = false;
            if (mounted) _measureMultiOpenVisibleAccordions(immediate: true);
          });
        }
        return;
      } else {
        _multiOpenScrollActive = false;
        _lastSyncedExpandedKeys = const <PaneKey>[];
        nextVisible = const <PaneKey>{};
      }
    } else if (effectiveTabletDual) {
      _multiOpenScrollActive = false;
      nextVisible = <PaneKey>{
        if (focusedAgent != null) focusedAgent.key,
        if (rightAgent != null) rightAgent.key,
      };
    } else {
      _multiOpenScrollActive = false;
      nextVisible = <PaneKey>{if (focusedAgent != null) focusedAgent.key};
    }

    if (!_setEquals(_lastReportedVisiblePanes, nextVisible)) {
      _lastReportedVisiblePanes = nextVisible;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _previewController.setVisiblePanes(nextVisible);
      });
    }
  }

  void _measureMultiOpenVisibleAccordions({required bool immediate}) {
    if (!mounted) return;
    final activeHostScope = widget.sessionStore.activeHostScope;
    final expandedKeys = activeHostScope == null
        ? widget.sessionStore.expandedPaneKeys
        : widget.sessionStore.expandedPaneKeys
              .where((k) => k.machineId == activeHostScope)
              .toList(growable: false);
    final rawSnapped = widget.sessionStore.snappedPaneKey;
    final hasEffectiveSnap =
        rawSnapped != null &&
        (activeHostScope == null || rawSnapped.machineId == activeHostScope);
    if (expandedKeys.isEmpty || hasEffectiveSnap) {
      return;
    }
    final scrollContext = _multiFeedScrollKey.currentContext;
    final scrollBox = scrollContext?.findRenderObject() as RenderBox?;
    if (scrollBox == null || !scrollBox.hasSize) {
      // Fallback before first layout metrics settle: preserve expanded order.
      final fallback = expandedKeys.where((k) => !k.isTombstone).toList();
      _previewController.setVisiblePanes(fallback.toSet());
      widget.paneStreamCoordinator?.setMultiOpenVisibleTargets(
        fallback,
        immediate: immediate,
      );
      return;
    }

    final viewportOrigin = scrollBox.localToGlobal(Offset.zero);
    final viewportRect = viewportOrigin & scrollBox.size;

    final measured = <({PaneKey key, double visibleHeight, double top})>[];
    for (final key in expandedKeys) {
      final itemCtx = _multiAccordionKeys[key]?.currentContext;
      final itemBox = itemCtx?.findRenderObject() as RenderBox?;
      if (itemBox == null || !itemBox.hasSize) continue;
      final itemRect = itemBox.localToGlobal(Offset.zero) & itemBox.size;
      final intersection = viewportRect.intersect(itemRect);
      if (intersection.height > 0 && intersection.width > 0) {
        measured.add((
          key: key,
          visibleHeight: intersection.height,
          top: itemRect.top,
        ));
      }
    }

    // Rank by visible viewport height descending, then topmost order (`NAV.md` §4.4).
    measured.sort((a, b) {
      final heightDiff = b.visibleHeight - a.visibleHeight;
      if (heightDiff.abs() > 0.5) {
        return heightDiff > 0 ? 1 : -1;
      }
      return a.top.compareTo(b.top);
    });

    final rankedKeys = [for (final m in measured) m.key];
    final visibleSet = rankedKeys.toSet();
    _lastReportedVisiblePanes = visibleSet;
    _previewController.setVisiblePanes(visibleSet);
    widget.paneStreamCoordinator?.setMultiOpenVisibleTargets(
      rankedKeys,
      immediate: immediate,
    );
  }

  static bool _setEquals(Set<PaneKey> a, Set<PaneKey> b) {
    if (a.length != b.length) return false;
    for (final item in a) {
      if (!b.contains(item)) return false;
    }
    return true;
  }

  static bool _listEquals(List<PaneKey> a, List<PaneKey> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  PreferredSizeWidget _buildTopBar(
    BuildContext context, {
    required FeedLayoutMode mode,
    required double viewportWidth,
    required bool showHostsInTopBar,
    required List<HostAgentGroup> hostScopeGroups,
    required bool effectiveLandscapeFull,
    required bool effectiveTabletDual,
    required ResolvedFeedAgent? focusedAgent,
    required ClosedPaneTombstone? focusedTombstone,
    required ResolvedFeedAgent? rightAgent,
    required ClosedPaneTombstone? rightTombstone,
    required ResolvedFeedAgent? snappedAgent,
    required ClosedPaneTombstone? snappedTombstone,
    required bool isSingleColumnMultiOpen,
  }) {
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final liveBlockedCount = widget.sessionStore.liveBlockedCount;

    if (mode == FeedLayoutMode.singleColumn &&
        (snappedAgent != null ||
            snappedTombstone != null ||
            isSingleColumnMultiOpen)) {
      return _buildPortraitProposalDTopBar(
        context,
        liveBlockedCount: liveBlockedCount,
        showHostsInTopBar: showHostsInTopBar,
        snappedAgent: snappedAgent,
        isSingleColumnMultiOpen: isSingleColumnMultiOpen,
      );
    }

    if (effectiveLandscapeFull &&
        (focusedAgent != null || focusedTombstone != null)) {
      return _buildLandscapeFullTopBar(
        context,
        focusedAgent: focusedAgent,
        focusedTombstone: focusedTombstone,
        liveBlockedCount: liveBlockedCount,
        showHostsInTopBar: showHostsInTopBar,
      );
    }

    if (effectiveTabletDual) {
      return _buildTabletDualTopBar(
        context,
        hostScopeGroups: hostScopeGroups,
        liveBlockedCount: liveBlockedCount,
        showHostsInTopBar: showHostsInTopBar,
        currentLeftAgent: focusedAgent,
        rightAgent: rightAgent,
        rightTombstone: rightTombstone,
      );
    }

    final activeHostScope = widget.sessionStore.activeHostScope;
    final activeMachine = activeHostScope != null
        ? widget.machineController.machineById(activeHostScope)
        : null;
    final hostLabel = activeHostScope == null
        ? 'ALL HOSTS ▾'
        : '${activeMachine?.name ?? activeHostScope} ▾';
    final HerdrTone? hostDot;
    if (hostScopeGroups.isEmpty) {
      hostDot = HerdrTone.neutral;
    } else if (activeHostScope != null && hostScopeGroups.length == 1) {
      final g = hostScopeGroups.single;
      hostDot = hostDotTone(
        widget.machineController.stateFor(g.machine.id),
        g.sessionState,
      );
    } else {
      hostDot = allHostsDotTone(hostScopeGroups, widget.machineController);
    }

    final triageLabel = mode == FeedLayoutMode.tablet
        ? '!$liveBlockedCount TRIAGE'
        : '!$liveBlockedCount';
    final maxHostWidth = viewportWidth < 600 ? 156.0 : 220.0;

    return HerdrTopBar(
      compact: isLandscape,
      leading: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxHostWidth),
          child: HerdrTopBarCellButton(
            label: hostLabel,
            dotTone: hostDot,
            compact: isLandscape,
            semanticLabel: 'Switch host, current $hostLabel',
            onPressed: _openHostSwitcher,
          ),
        ),
      ],
      middle: _buildWorkspaceRibbon(
        hostScopeGroups: hostScopeGroups,
        compact: isLandscape,
        includeAllTab: true,
        exitDualOnSelect: false,
      ),
      trailing: [
        HerdrTopBarCellButton(
          label: triageLabel,
          tone: liveBlockedCount > 0 ? HerdrTone.danger : null,
          compact: isLandscape,
          showRightBorder: showHostsInTopBar,
          semanticLabel: 'Blocked triage, $liveBlockedCount blocked',
          onPressed: _openBlockedTriage,
        ),
        if (showHostsInTopBar)
          HerdrTopBarCellButton(
            label: 'HOSTS',
            compact: isLandscape,
            semanticLabel: 'Manage Hosts',
            onPressed: widget.onOpenHosts,
          ),
      ],
    );
  }

  PreferredSizeWidget _buildPortraitProposalDTopBar(
    BuildContext context, {
    required int liveBlockedCount,
    required bool showHostsInTopBar,
    required ResolvedFeedAgent? snappedAgent,
    required bool isSingleColumnMultiOpen,
  }) {
    final activeHostScope = widget.sessionStore.activeHostScope;
    final expandedCount = activeHostScope == null
        ? widget.sessionStore.expandedPaneKeys.length
        : widget.sessionStore.expandedPaneKeys
              .where((k) => k.machineId == activeHostScope)
              .length;
    final List<Widget> middleWidgets;
    if (isSingleColumnMultiOpen) {
      middleWidgets = [
        HerdrTopBarCellButton(
          label: 'FOLD ALL ($expandedCount)',
          active: true,
          showRightBorder: true,
          onPressed: () =>
              widget.sessionStore.foldAllPanes(hostId: activeHostScope),
        ),
      ];
    } else if (expandedCount >= 2) {
      middleWidgets = [
        HerdrTopBarCellButton(
          label: 'FOLD ALL ($expandedCount)',
          active: true,
          showRightBorder: true,
          onPressed: () =>
              widget.sessionStore.foldAllPanes(hostId: activeHostScope),
        ),
        HerdrTopBarCellButton(
          label: 'MULTI',
          showRightBorder: true,
          onPressed: () => widget.sessionStore.setSnappedPane(null),
        ),
      ];
    } else if (snappedAgent != null) {
      final t = widget.machineController.stateFor(snappedAgent.machine.id);
      final live = isHostLive(t, snappedAgent.sessionState);
      final wsAgg = live
          ? snappedAgent.workspace.agentStatus
          : AgentStatus.idle;
      middleWidgets = [
        HerdrTopBarCellButton(
          label: compactWorkspaceTabLabel(snappedAgent.workspace),
          dotTone: live ? toneForAgentStatus(wsAgg) : HerdrTone.neutral,
          showRightBorder: true,
          onPressed: () => _openWorkspaceDetail(
            workspaceKey: WorkspaceKey(
              snappedAgent.machine.id,
              snappedAgent.workspace.workspaceId,
            ),
          ),
        ),
      ];
    } else {
      middleWidgets = const <Widget>[];
    }

    return HerdrTopBar(
      leading: [
        HerdrTopBarCellButton(
          label: '‹ LIST',
          semanticLabel: 'Return to feed list',
          onPressed: () =>
              widget.sessionStore.foldAllPanes(hostId: activeHostScope),
        ),
      ],
      middle: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: middleWidgets,
        ),
      ),
      trailing: [
        HerdrTopBarCellButton(
          label: '!$liveBlockedCount',
          tone: liveBlockedCount > 0 ? HerdrTone.danger : null,
          showRightBorder: showHostsInTopBar,
          semanticLabel: 'Blocked triage, $liveBlockedCount blocked',
          onPressed: _openBlockedTriage,
        ),
        if (showHostsInTopBar)
          HerdrTopBarCellButton(
            label: 'HOSTS',
            semanticLabel: 'Manage Hosts',
            onPressed: widget.onOpenHosts,
          ),
      ],
    );
  }

  PreferredSizeWidget _buildLandscapeFullTopBar(
    BuildContext context, {
    required ResolvedFeedAgent? focusedAgent,
    required ClosedPaneTombstone? focusedTombstone,
    required int liveBlockedCount,
    required bool showHostsInTopBar,
  }) {
    final tokens = context.herdrTheme;
    final Widget middleSummary;
    if (focusedAgent != null) {
      final streamState =
          widget.paneStreamCoordinator?.slotStateFor(focusedAgent.key) ??
          const PaneStreamSlotState();
      final isLive = isHostLive(
        widget.machineController.stateFor(focusedAgent.machine.id),
        focusedAgent.sessionState,
      );
      final extraActions = _resolveHeaderActions(
        context,
        agent: focusedAgent,
        streamState: streamState,
        isLandscape: true,
        isFullScreen: true,
        isDualPane: false,
        isMultiOpen: false,
        onFold: () => setState(() => _landscapeFullTerm = false),
      );
      final metadataChips = buildStageMetadataChips(
        focusedAgent,
        showHostChip: true,
        showWorkspaceChip: true,
      );

      middleSummary = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                focusedAgent.displayName,
                style: TextStyle(
                  fontFamily: HerdrTypography.uiFamily,
                  color: tokens.fg,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              for (final chip in metadataChips) ...[
                const SizedBox(width: HerdrSpacing.space6),
                chip,
              ],
              if (streamState.isDegraded) ...[
                const SizedBox(width: HerdrSpacing.space6),
                FeedStreamDegradedChip(
                  onTap: () => widget.paneStreamCoordinator?.retryStream(
                    focusedAgent.key,
                  ),
                ),
              ],
              if (!_hasCustomBodyBuilder) ...[
                const SizedBox(width: HerdrSpacing.space6),
                HerdrInlineCliButton(
                  label: 'REFRESH',
                  variant: HerdrInlineCliButtonVariant.accent,
                  semanticLabel: 'Refresh ${focusedAgent.displayName} preview',
                  minHeight: 22,
                  minWidth: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  onPressed: isLive
                      ? () => _previewController.refresh(focusedAgent.key)
                      : null,
                ),
              ],
              for (final action in extraActions) ...[
                const SizedBox(width: HerdrSpacing.space6),
                action,
              ],
            ],
          ),
        ),
      );
    } else {
      middleSummary = Padding(
        padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space8),
        child: Row(
          children: [
            const HerdrChip(tone: HerdrTone.danger, label: 'CLOSED'),
            const SizedBox(width: HerdrSpacing.space6),
            Flexible(
              child: Text(
                focusedTombstone!.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.monoBody.copyWith(color: tokens.fg),
              ),
            ),
          ],
        ),
      );
    }

    return HerdrTopBar(
      compact: true,
      leading: [
        HerdrTopBarCellButton(
          label: '☰ RAIL',
          compact: true,
          semanticLabel: 'Show agent rail',
          onPressed: () => setState(() => _landscapeFullTerm = false),
        ),
      ],
      middle: middleSummary,
      trailing: [
        HerdrTopBarCellButton(
          label: '!$liveBlockedCount',
          tone: liveBlockedCount > 0 ? HerdrTone.danger : null,
          compact: true,
          showRightBorder: showHostsInTopBar,
          semanticLabel: 'Blocked triage, $liveBlockedCount blocked',
          onPressed: _openBlockedTriage,
        ),
        if (showHostsInTopBar)
          HerdrTopBarCellButton(
            label: 'HOSTS',
            compact: true,
            semanticLabel: 'Manage Hosts',
            onPressed: widget.onOpenHosts,
          ),
      ],
    );
  }

  PreferredSizeWidget _buildTabletDualTopBar(
    BuildContext context, {
    required List<HostAgentGroup> hostScopeGroups,
    required int liveBlockedCount,
    required bool showHostsInTopBar,
    required ResolvedFeedAgent? currentLeftAgent,
    required ResolvedFeedAgent? rightAgent,
    required ClosedPaneTombstone? rightTombstone,
  }) {
    final activeHostScope = widget.sessionStore.activeHostScope;
    final activeMachine = activeHostScope != null
        ? widget.machineController.machineById(activeHostScope)
        : null;
    final hostLabel = activeHostScope == null
        ? 'ALL HOSTS ▾'
        : '${activeMachine?.name ?? activeHostScope} ▾';
    final HerdrTone hostDot;
    if (hostScopeGroups.isEmpty) {
      hostDot = HerdrTone.neutral;
    } else if (activeHostScope != null && hostScopeGroups.length == 1) {
      final g = hostScopeGroups.single;
      hostDot = hostDotTone(
        widget.machineController.stateFor(g.machine.id),
        g.sessionState,
      );
    } else {
      hostDot = allHostsDotTone(hostScopeGroups, widget.machineController);
    }

    final String? streamsLabel;
    final HerdrTone streamsTone;
    if (widget.streamsIndicatorLabel != null) {
      streamsLabel = widget.streamsIndicatorLabel;
      streamsTone = widget.streamsIndicatorTone;
    } else if (widget.paneStreamCoordinator != null) {
      final summary = widget.paneStreamCoordinator!.dualPaneStreamSummary(
        currentLeftAgent?.key,
        rightAgent?.key ?? rightTombstone?.key,
      );
      streamsLabel = '${summary.activeCount}/2';
      streamsTone = summary.anyDegraded ? HerdrTone.warn : HerdrTone.accent;
    } else {
      streamsLabel = null;
      streamsTone = HerdrTone.accent;
    }

    return HerdrTopBar(
      leading: [
        HerdrTopBarCellButton(
          label: '☰ LIST',
          showRightBorder: true,
          semanticLabel: 'Return to master-detail list',
          onPressed: () {
            _restoreLeftScopeBeforeExitingDual(currentLeftAgent);
            _exitTabletDualMode();
          },
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220),
          child: HerdrTopBarCellButton(
            label: hostLabel,
            dotTone: hostDot,
            semanticLabel: 'Switch host, current $hostLabel',
            onPressed: _openHostSwitcher,
          ),
        ),
      ],
      middle: _buildWorkspaceRibbon(
        hostScopeGroups: hostScopeGroups,
        compact: false,
        includeAllTab: false,
        exitDualOnSelect: true,
      ),
      trailing: [
        if (streamsLabel != null)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: HerdrSpacing.space6,
            ),
            child: Center(
              child: HerdrChip(
                tone: streamsTone,
                label: 'STREAMS',
                value: streamsLabel,
              ),
            ),
          ),
        HerdrTopBarCellButton(
          label: '!$liveBlockedCount',
          tone: liveBlockedCount > 0 ? HerdrTone.danger : null,
          showRightBorder: showHostsInTopBar,
          semanticLabel: 'Blocked triage, $liveBlockedCount blocked',
          onPressed: _openBlockedTriage,
        ),
        if (showHostsInTopBar)
          HerdrTopBarCellButton(
            label: 'HOSTS',
            semanticLabel: 'Manage Hosts',
            onPressed: widget.onOpenHosts,
          ),
      ],
    );
  }

  Widget _buildWorkspaceRibbon({
    required List<HostAgentGroup> hostScopeGroups,
    required bool compact,
    required bool includeAllTab,
    required bool exitDualOnSelect,
  }) {
    final scopedWs = widget.sessionStore.scopedWorkspaceKey;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (includeAllTab)
            HerdrTopBarCellButton(
              label: 'ALL',
              active: scopedWs == null,
              compact: compact,
              showRightBorder: true,
              onPressed: () => widget.sessionStore.setScopedWorkspace(null),
            ),
          for (final hostGroup in hostScopeGroups)
            for (final wsGroup in hostGroup.workspaces)
              Builder(
                builder: (context) {
                  final wsKey = WorkspaceKey(
                    hostGroup.machine.id,
                    wsGroup.workspace.workspaceId,
                  );
                  final t = widget.machineController.stateFor(
                    hostGroup.machine.id,
                  );
                  final live = isHostLive(t, hostGroup.sessionState);
                  final aggregate = live
                      ? PanePresentation.aggregateStatus(
                          wsGroup.agents.map((a) => a.pane.agentStatus),
                        )
                      : AgentStatus.idle;
                  final dotTone = live
                      ? toneForAgentStatus(aggregate)
                      : HerdrTone.neutral;
                  return HerdrTopBarCellButton(
                    label: compactWorkspaceTabLabel(wsGroup.workspace),
                    dotTone: dotTone,
                    active: !exitDualOnSelect && scopedWs == wsKey,
                    compact: compact,
                    showRightBorder: true,
                    onPressed: () {
                      widget.sessionStore.setScopedWorkspace(wsKey);
                      if (exitDualOnSelect && _tabletDualMode) {
                        _exitTabletDualMode();
                      }
                    },
                  );
                },
              ),
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required FeedLayoutMode mode,
    required List<HostAgentGroup> hostScopeGroups,
    required List<HostAgentGroup> scopedGroups,
    required List<ResolvedFeedAgent> allAgents,
    required List<ResolvedFeedAgent> visibleScopedAgents,
    required bool effectiveLandscapeFull,
    required bool effectiveTabletDual,
    required ResolvedFeedAgent? focusedAgent,
    required ClosedPaneTombstone? focusedTombstone,
    required ResolvedFeedAgent? rightAgent,
    required ClosedPaneTombstone? rightTombstone,
    required ResolvedFeedAgent? snappedAgent,
    required ClosedPaneTombstone? snappedTombstone,
  }) {
    final connectionsBlocked =
        widget.machineController.areAllConnectionsBlockedByKnownHosts ||
        widget.machineController.machineLoad.isBlocked;

    final Widget content;
    if (mode == FeedLayoutMode.singleColumn &&
        (snappedAgent != null || snappedTombstone != null)) {
      content = _buildPortraitSnappedView(
        context,
        allAgents: allAgents,
        visibleScopedAgents: visibleScopedAgents,
        snappedAgent: snappedAgent,
        snappedTombstone: snappedTombstone,
      );
    } else if (effectiveLandscapeFull) {
      content = _buildSingleStage(
        context,
        agent: focusedAgent,
        tombstone: focusedTombstone,
        headerVariant: FeedStageHeaderVariant.landscapeSplit,
        isLandscape: true,
        isFullScreen: true,
        isDualPane: false,
        showHostChip: false,
        showWorkspaceChip: false,
        showHeader: false,
        layoutControl: null,
        onFold: () => setState(() => _landscapeFullTerm = false),
      );
    } else if (effectiveTabletDual) {
      content = _buildTabletDualBody(
        context,
        visibleScopedAgents: visibleScopedAgents,
        leftAgent: focusedAgent,
        leftTombstone: focusedTombstone,
        rightAgent: rightAgent,
        rightTombstone: rightTombstone,
      );
    } else {
      final feedColumn = _buildFeedColumn(
        context,
        mode: mode,
        hostScopeGroups: hostScopeGroups,
        scopedGroups: scopedGroups,
        selectedKey: mode == FeedLayoutMode.singleColumn
            ? null
            : focusedAgent?.key,
        stagedLeftTombstoneKey: mode == FeedLayoutMode.singleColumn
            ? null
            : focusedTombstone?.key,
      );

      if (mode == FeedLayoutMode.singleColumn) {
        content = feedColumn;
      } else {
        final tokens = context.herdrTheme;
        final isLandscape = mode == FeedLayoutMode.landscapeSplit;
        final railWidth = isLandscape ? 250.0 : 340.0;
        final showHostChip = widget.machineController.machines.length > 1;

        final Widget? layoutControl;
        if (isLandscape) {
          layoutControl = focusedAgent == null
              ? null
              : HerdrInlineCliButton(
                  label: '⤢',
                  semanticLabel: 'Expand terminal full width',
                  minHeight: 22,
                  minWidth: 28,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  onPressed: () {
                    if (widget.sessionStore.focusedDetailPaneKey !=
                        focusedAgent.key) {
                      widget.sessionStore.setFocusedDetailPane(
                        focusedAgent.key,
                      );
                    }
                    setState(() => _landscapeFullTerm = true);
                  },
                );
        } else {
          layoutControl =
              visibleScopedAgents.length >= 2 && focusedAgent != null
              ? HerdrInlineCliButton(
                  label: 'SPLIT 2',
                  semanticLabel: 'Open dual pane terminal split',
                  minHeight: 22,
                  minWidth: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 7),
                  onPressed: () =>
                      _enterTabletDualMode(visibleScopedAgents, focusedAgent),
                )
              : const HerdrDisabledButton(
                  label: 'SPLIT 2',
                  compact: true,
                  minHeight: 22,
                  minWidth: 44,
                );
        }

        final stage = _buildSingleStage(
          context,
          agent: focusedAgent,
          tombstone: focusedTombstone,
          headerVariant: isLandscape
              ? FeedStageHeaderVariant.landscapeSplit
              : FeedStageHeaderVariant.tabletMasterDetail,
          isLandscape: isLandscape,
          isFullScreen: false,
          isDualPane: false,
          showHostChip: showHostChip,
          showWorkspaceChip: !isLandscape,
          showHeader: true,
          layoutControl: layoutControl,
        );

        final nextBlocked = mode == FeedLayoutMode.tablet
            ? _nextOtherBlockedAgent(focusedAgent?.key)
            : null;

        content = Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              key: const ValueKey<String>('feed_rail'),
              width: railWidth,
              decoration: BoxDecoration(
                border: Border(right: BorderSide(color: tokens.border)),
              ),
              child: feedColumn,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: stage),
                  if (nextBlocked != null)
                    HerdrPeekBar(
                      onTap: () {
                        final targetWsKey = WorkspaceKey(
                          nextBlocked.machine.id,
                          nextBlocked.workspace.workspaceId,
                        );
                        if (widget.sessionStore.scopedWorkspaceKey != null &&
                            widget.sessionStore.scopedWorkspaceKey !=
                                targetWsKey) {
                          widget.sessionStore.setScopedWorkspace(null);
                        }
                        if (widget.sessionStore.activeHostScope != null &&
                            widget.sessionStore.activeHostScope !=
                                nextBlocked.machine.id) {
                          widget.sessionStore.setHostScope(null);
                        }
                        widget.sessionStore.setFocusedDetailPane(
                          nextBlocked.key,
                        );
                      },
                      leading: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '!${widget.sessionStore.liveBlockedCount}',
                              style: TextStyle(color: tokens.danger),
                            ),
                            const TextSpan(text: ' · next blocked: '),
                            TextSpan(
                              text: PanePresentation.displayName(
                                nextBlocked.pane,
                                nextBlocked.agent,
                              ),
                              style: TextStyle(color: tokens.fg),
                            ),
                            TextSpan(
                              text:
                                  ' (${nextBlocked.machine.name} · ${compactWorkspaceTabLabel(nextBlocked.workspace)})',
                              style: TextStyle(color: tokens.muted),
                            ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Text(
                        'JUMP →',
                        style: tokens.monoBody.copyWith(
                          color: tokens.accent,
                          fontSize: 11,
                          height: 1.0,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      }
    }

    if (!connectionsBlocked) {
      return content;
    }

    final banner = HerdrBanner(
      tone: HerdrTone.danger,
      title: 'KNOWN HOSTS STORAGE BLOCKED',
      message: 'Connections and retries are paused (fail-closed) until secure host key storage is unlocked or reset.',
      actions: [
        HerdrDangerButton(
          label: 'OPEN HOSTS (/machines)',
          compact: true,
          onPressed: widget.onOpenHosts,
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < 185) {
          final maxBannerHeight = (constraints.maxHeight - 40).clamp(
            0.0,
            constraints.maxHeight,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxBannerHeight),
                child: SingleChildScrollView(primary: false, child: banner),
              ),
              Expanded(child: content),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            banner,
            Expanded(child: content),
          ],
        );
      },
    );
  }

  BlockedAgentItem? _nextOtherBlockedAgent(PaneKey? currentKey) {
    for (final item in widget.sessionStore.liveBlockedAgents) {
      if (item.key != currentKey) return item;
    }
    return null;
  }

  Widget _buildTabletDualBody(
    BuildContext context, {
    required List<ResolvedFeedAgent> visibleScopedAgents,
    required ResolvedFeedAgent? leftAgent,
    required ClosedPaneTombstone? leftTombstone,
    required ResolvedFeedAgent? rightAgent,
    required ClosedPaneTombstone? rightTombstone,
  }) {
    final tokens = context.herdrTheme;
    final leftKey = leftAgent?.key ?? leftTombstone?.key;
    final rightKey = rightAgent?.key ?? rightTombstone?.key;
    final swapCandidates = visibleScopedAgents
        .where((a) => a.key != leftKey && a.key != rightKey)
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _buildSingleStage(
                  context,
                  agent: leftAgent,
                  tombstone: leftTombstone,
                  headerVariant: FeedStageHeaderVariant.tabletDual,
                  isLandscape: false,
                  isFullScreen: false,
                  isDualPane: true,
                  showHostChip: false,
                  showWorkspaceChip: true,
                  showHeader: true,
                  layoutControl: HerdrInlineCliButton(
                    label: '⤢',
                    semanticLabel: 'Focus left pane',
                    minHeight: 22,
                    minWidth: 28,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    onPressed: () {
                      _restoreLeftScopeBeforeExitingDual(leftAgent);
                      _exitTabletDualMode();
                    },
                  ),
                  onFoldTombstone: () {
                    if (leftTombstone != null) {
                      if (rightAgent != null) {
                        final scopedWs = widget.sessionStore.scopedWorkspaceKey;
                        final promotedWs = WorkspaceKey(
                          rightAgent.machine.id,
                          rightAgent.workspace.workspaceId,
                        );
                        if (scopedWs != null && scopedWs != promotedWs) {
                          widget.sessionStore.setScopedWorkspace(null);
                        }
                        widget.sessionStore.setFocusedDetailPane(
                          rightAgent.key,
                        );
                      } else if (rightTombstone != null) {
                        widget.sessionStore.setFocusedDetailPane(
                          rightTombstone.key,
                        );
                      }
                      widget.sessionStore.dismissTombstone(leftTombstone.key);
                      _exitTabletDualMode();
                    }
                  },
                ),
              ),
              Container(width: 1, color: tokens.border),
              Expanded(
                child: _buildSingleStage(
                  context,
                  agent: rightAgent,
                  tombstone: rightTombstone,
                  headerVariant: FeedStageHeaderVariant.tabletDual,
                  isLandscape: false,
                  isFullScreen: false,
                  isDualPane: true,
                  showHostChip: false,
                  showWorkspaceChip: true,
                  showHeader: true,
                  layoutControl: HerdrInlineCliButton(
                    label: '×',
                    semanticLabel: 'Close right pane',
                    minHeight: 22,
                    minWidth: 28,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    onPressed: () {
                      _restoreLeftScopeBeforeExitingDual(leftAgent);
                      _exitTabletDualMode();
                    },
                  ),
                  onFoldTombstone: () {
                    if (rightTombstone != null) {
                      widget.sessionStore.dismissTombstone(rightTombstone.key);
                    }
                    _restoreLeftScopeBeforeExitingDual(leftAgent);
                    _exitTabletDualMode();
                  },
                ),
              ),
            ],
          ),
        ),
        if (swapCandidates.isNotEmpty)
          FeedDualSwapBar(
            candidates: swapCandidates,
            onSwapRightPane: (key) => widget.sessionStore.setDualRightPane(key),
          ),
      ],
    );
  }

  List<Widget> _resolveHeaderActions(
    BuildContext context, {
    required ResolvedFeedAgent agent,
    required PaneStreamSlotState streamState,
    required bool isLandscape,
    required bool isFullScreen,
    required bool isDualPane,
    required bool isMultiOpen,
    required VoidCallback onFold,
  }) {
    if (widget.terminalHeaderActionsBuilder != null) {
      final termArgs = PaneTerminalSlotArgs(
        machineId: agent.machine.id,
        pane: agent.pane,
        agent: agent.agent,
        workspace: agent.workspace,
        freshness: agent.sessionState.freshness,
        streamState: streamState,
        isMultiOpen: isMultiOpen,
        isLandscape: isLandscape,
        transportPool: widget.machineController.transportPool,
        sessionStore: widget.sessionStore,
        onFold: onFold,
      );
      return widget.terminalHeaderActionsBuilder!(context, termArgs);
    }
    if (widget.paneHeaderActionsBuilder != null) {
      final feedArgs = FeedPaneSlotArgs(
        paneKey: agent.key,
        machine: agent.machine,
        sessionState: agent.sessionState,
        pane: agent.pane,
        agent: agent.agent,
        workspace: agent.workspace,
        isLandscape: isLandscape,
        isFullScreen: isFullScreen,
        isDualPane: isDualPane,
      );
      return widget.paneHeaderActionsBuilder!(context, feedArgs);
    }
    return const <Widget>[];
  }

  Widget _buildPaneBody(
    BuildContext context, {
    required ResolvedFeedAgent agent,
    required PaneStreamSlotState streamState,
    required bool isLandscape,
    required bool isFullScreen,
    required bool isDualPane,
    required bool isMultiOpen,
    required VoidCallback onFold,
  }) {
    if (widget.paneBodyBuilder != null) {
      final termArgs = PaneTerminalSlotArgs(
        machineId: agent.machine.id,
        pane: agent.pane,
        agent: agent.agent,
        workspace: agent.workspace,
        freshness: agent.sessionState.freshness,
        streamState: streamState,
        isMultiOpen: isMultiOpen,
        isLandscape: isLandscape,
        transportPool: widget.machineController.transportPool,
        sessionStore: widget.sessionStore,
        onFold: onFold,
      );
      return widget.paneBodyBuilder!(context, termArgs);
    }
    if (widget.paneSlotBuilder != null) {
      final feedArgs = FeedPaneSlotArgs(
        paneKey: agent.key,
        machine: agent.machine,
        sessionState: agent.sessionState,
        pane: agent.pane,
        agent: agent.agent,
        workspace: agent.workspace,
        isLandscape: isLandscape,
        isFullScreen: isFullScreen,
        isDualPane: isDualPane,
      );
      return widget.paneSlotBuilder!(context, feedArgs);
    }
    final isLive = isHostLive(
      widget.machineController.stateFor(agent.machine.id),
      agent.sessionState,
    );
    return FeedPanePreviewBody(
      agent: agent,
      previewState: _previewController.stateFor(agent.key),
      isHostLive: isLive,
      isMultiOpen: isMultiOpen,
      onRetry: () => _previewController.refresh(agent.key),
    );
  }

  Widget _buildPortraitSnappedView(
    BuildContext context, {
    required List<ResolvedFeedAgent> allAgents,
    required List<ResolvedFeedAgent> visibleScopedAgents,
    required ResolvedFeedAgent? snappedAgent,
    required ClosedPaneTombstone? snappedTombstone,
  }) {
    final tokens = context.herdrTheme;
    if (snappedTombstone != null && snappedAgent == null) {
      return SingleChildScrollView(
        child: FeedTombstoneAccordion(
          tombstone: snappedTombstone,
          onFold: () =>
              widget.sessionStore.dismissTombstone(snappedTombstone.key),
        ),
      );
    }

    final agent = snappedAgent!;
    final stepList = visibleScopedAgents.any((a) => a.key == agent.key)
        ? visibleScopedAgents
        : allAgents;
    final idx = stepList.indexWhere((a) => a.key == agent.key);
    final prevAgent = idx > 0 ? stepList[idx - 1] : null;
    final nextAgent = (idx >= 0 && idx + 1 < stepList.length)
        ? stepList[idx + 1]
        : null;

    final streamState =
        widget.paneStreamCoordinator?.slotStateFor(agent.key) ??
        const PaneStreamSlotState();
    final isLive = isHostLive(
      widget.machineController.stateFor(agent.machine.id),
      agent.sessionState,
    );
    final headerActions = _resolveHeaderActions(
      context,
      agent: agent,
      streamState: streamState,
      isLandscape: false,
      isFullScreen: true,
      isDualPane: false,
      isMultiOpen: false,
      onFold: () => widget.sessionStore.foldPane(agent.key),
    );

    final showPrevPeek =
        prevAgent != null &&
        widget.sessionStore.expandedPaneKeys.contains(prevAgent.key);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showPrevPeek)
          HerdrPeekBar(
            onTap: () =>
                widget.sessionStore.expandPane(prevAgent.key, snap: true),
            leading: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '↑ ',
                    style: TextStyle(color: tokens.accent),
                  ),
                  TextSpan(
                    text: prevAgent.displayName,
                    style: TextStyle(
                      color: tokens.fg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  TextSpan(
                    text:
                        ' · ${compactWorkspaceTabLabel(prevAgent.workspace)} · open',
                    style: TextStyle(color: tokens.muted),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text(
              '▾ return',
              style: tokens.monoBody.copyWith(
                color: tokens.muted,
                fontSize: 11,
                height: 1.0,
              ),
            ),
          ),
        FeedAccordionHeader(
          agent: agent,
          enableVerticalDragFold: true,
          streamState: streamState,
          onRetryStream: () =>
              widget.paneStreamCoordinator?.retryStream(agent.key),
          showRefresh: !_hasCustomBodyBuilder,
          onRefresh: isLive
              ? () => _previewController.refresh(agent.key)
              : null,
          headerActions: headerActions,
          onFold: () => widget.sessionStore.foldPane(agent.key),
          onPrevious: prevAgent != null
              ? () => widget.sessionStore.expandPane(prevAgent.key, snap: true)
              : null,
          onNext: nextAgent != null
              ? () => widget.sessionStore.expandPane(nextAgent.key, snap: true)
              : null,
        ),
        Expanded(
          child: _buildPaneBody(
            context,
            agent: agent,
            streamState: streamState,
            isLandscape: false,
            isFullScreen: true,
            isDualPane: false,
            isMultiOpen: false,
            onFold: () => widget.sessionStore.foldPane(agent.key),
          ),
        ),
        if (nextAgent != null)
          HerdrPeekBar(
            onTap: () {
              widget.sessionStore.expandPane(nextAgent.key, snap: false);
              widget.sessionStore.setSnappedPane(null);
            },
            leading: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '↓ ',
                    style: TextStyle(color: tokens.accent),
                  ),
                  TextSpan(
                    text: nextAgent.displayName,
                    style: TextStyle(
                      color: tokens.fg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  TextSpan(
                    text:
                        ' · ${compactWorkspaceTabLabel(nextAgent.workspace)} · multi-open',
                    style: TextStyle(color: tokens.muted),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text(
              'multi ▸',
              style: tokens.monoBody.copyWith(
                color: tokens.muted,
                fontSize: 11,
                height: 1.0,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSingleStage(
    BuildContext context, {
    required ResolvedFeedAgent? agent,
    required ClosedPaneTombstone? tombstone,
    required FeedStageHeaderVariant headerVariant,
    required bool isLandscape,
    required bool isFullScreen,
    required bool isDualPane,
    required bool showHostChip,
    required bool showWorkspaceChip,
    required bool showHeader,
    required Widget? layoutControl,
    VoidCallback? onFold,
    VoidCallback? onFoldTombstone,
  }) {
    if (tombstone != null && agent == null) {
      final headerHeight = switch (headerVariant) {
        FeedStageHeaderVariant.landscapeSplit => 32.0,
        FeedStageHeaderVariant.tabletMasterDetail => 44.0,
        FeedStageHeaderVariant.tabletDual => 36.0,
      };
      return FeedTombstoneStage(
        tombstone: tombstone,
        headerHeight: headerHeight,
        onFold:
            onFoldTombstone ??
            () => widget.sessionStore.dismissTombstone(tombstone.key),
      );
    }

    if (agent == null) {
      return const FeedEmptyStage();
    }

    final streamState =
        widget.paneStreamCoordinator?.slotStateFor(agent.key) ??
        const PaneStreamSlotState();
    final isLive = isHostLive(
      widget.machineController.stateFor(agent.machine.id),
      agent.sessionState,
    );
    final effectiveOnFold = onFold ?? () {};

    final body = _buildPaneBody(
      context,
      agent: agent,
      streamState: streamState,
      isLandscape: isLandscape,
      isFullScreen: isFullScreen,
      isDualPane: isDualPane,
      isMultiOpen: false,
      onFold: effectiveOnFold,
    );

    if (!showHeader) {
      return body;
    }

    final headerActions = _resolveHeaderActions(
      context,
      agent: agent,
      streamState: streamState,
      isLandscape: isLandscape,
      isFullScreen: isFullScreen,
      isDualPane: isDualPane,
      isMultiOpen: false,
      onFold: effectiveOnFold,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FeedStageHeader(
          variant: headerVariant,
          agent: agent,
          showHostChip: showHostChip,
          showWorkspaceChip: showWorkspaceChip,
          streamState: streamState,
          onRetryStream: () =>
              widget.paneStreamCoordinator?.retryStream(agent.key),
          showRefresh: !_hasCustomBodyBuilder,
          onRefresh: isLive
              ? () => _previewController.refresh(agent.key)
              : null,
          headerActions: headerActions,
          layoutControl: layoutControl,
        ),
        Expanded(child: body),
      ],
    );
  }

  Widget _buildFeedColumn(
    BuildContext context, {
    required FeedLayoutMode mode,
    required List<HostAgentGroup> hostScopeGroups,
    required List<HostAgentGroup> scopedGroups,
    required PaneKey? selectedKey,
    required PaneKey? stagedLeftTombstoneKey,
  }) {
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final tokens = context.herdrTheme;
    final connectionsBlocked =
        widget.machineController.areAllConnectionsBlockedByKnownHosts ||
        widget.machineController.machineLoad.isBlocked;

    final activeHostScope = widget.sessionStore.activeHostScope;
    final scopedWorkspaceKey = widget.sessionStore.scopedWorkspaceKey;

    // Resolve scoped workspace info when in FEED-SCOPED-WS.
    HostAgentGroup? scopedWsHostGroup;
    WorkspaceAgentGroup? scopedWsGroup;
    if (scopedWorkspaceKey != null) {
      for (final g in scopedGroups) {
        if (g.machine.id == scopedWorkspaceKey.machineId &&
            g.workspaces.isNotEmpty) {
          scopedWsHostGroup = g;
          scopedWsGroup = g.workspaces.first;
          break;
        }
      }
    }

    final showScopedHostBar =
        activeHostScope != null &&
        widget.machineController.machines.length > 1 &&
        scopedWorkspaceKey == null;

    // Determine banner vs mixed inline host recovery rows (`NAV.md` §4.2).
    final nonLiveHosts = <HostAgentGroup>[];
    var totalHostScopeWorkspaces = 0;
    var hasAnyLiveHost = false;
    for (final g in hostScopeGroups) {
      totalHostScopeWorkspaces += g.workspaces.length;
      final t = widget.machineController.stateFor(g.machine.id);
      if (isHostLive(t, g.sessionState)) {
        hasAnyLiveHost = true;
      } else {
        nonLiveHosts.add(g);
      }
    }

    final isSingleHostScoped =
        activeHostScope != null || hostScopeGroups.length == 1;
    final allNonLiveShared =
        !isSingleHostScoped &&
        !hasAnyLiveHost &&
        totalHostScopeWorkspaces == 0 &&
        nonLiveHosts.isNotEmpty &&
        nonLiveHosts.length == hostScopeGroups.length &&
        (_allSyncing(nonLiveHosts) ||
            _allSyncError(nonLiveHosts) ||
            _allStale(nonLiveHosts));

    final bool showTopHostBanner =
        (isSingleHostScoped && nonLiveHosts.isNotEmpty) || allNonLiveShared;

    final hasScopedTombstones = widget.sessionStore.closedPaneTombstones.keys
        .any((k) => activeHostScope == null || k.machineId == activeHostScope);
    final bool showEmptyLive =
        hasAnyLiveHost &&
        totalHostScopeWorkspaces == 0 &&
        nonLiveHosts.isEmpty &&
        !hasScopedTombstones;

    final showHostChipOnWorkspace =
        activeHostScope == null && widget.machineController.machines.length > 1;

    final pinnedChrome = <Widget>[
      if (showScopedHostBar)
        HerdrTelemetryBar(
          compact: isLandscape,
          leading: Text.rich(
            TextSpan(
              children: [
                const TextSpan(text: 'HOST SCOPE: '),
                TextSpan(
                  text:
                      widget.machineController
                          .machineById(activeHostScope)
                          ?.name ??
                      activeHostScope,
                  style: TextStyle(
                    color: tokens.fg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: HerdrInlineCliButton(
            label: 'ALL HOSTS',
            minHeight: 20,
            minWidth: 44,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            onPressed: () => widget.sessionStore.setHostScope(null),
          ),
        ),
      if (scopedWsHostGroup != null && scopedWsGroup != null)
        ..._buildScopedWorkspaceHeaderAndStrip(
          context,
          mode: mode,
          hostGroup: scopedWsHostGroup,
          wsGroup: scopedWsGroup,
        ),
    ];

    final bannerWidgets = showTopHostBanner
        ? _buildTopNonLiveBanner(
            context,
            hostScopeGroups: hostScopeGroups,
            nonLiveHosts: nonLiveHosts,
            connectionsBlocked: connectionsBlocked,
          )
        : const <Widget>[];

    final bodySlivers = _buildFeedSlivers(
      context,
      mode: mode,
      hostScopeGroups: hostScopeGroups,
      scopedGroups: scopedGroups,
      nonLiveHosts: nonLiveHosts,
      showTopHostBanner: showTopHostBanner,
      showEmptyLive: showEmptyLive,
      showHostChipOnWorkspace: showHostChipOnWorkspace,
      scopedWsGroup: scopedWsGroup,
      selectedKey: selectedKey,
      stagedLeftTombstoneKey: stagedLeftTombstoneKey,
      connectionsBlocked: connectionsBlocked,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final reservedChromeHeight =
            (showScopedHostBar ? (isLandscape ? 22.0 : 28.0) : 0.0) +
            (scopedWsHostGroup != null ? (isLandscape ? 54.0 : 64.0) : 0.0);
        final minListHeight = (hostScopeGroups.isEmpty || showEmptyLive)
            ? 80.0
            : 48.0;
        final maxBannerHeight =
            (constraints.maxHeight - reservedChromeHeight - minListHeight)
                .clamp(0.0, constraints.maxHeight);

        // Fold chrome/banners into one CustomScrollView whenever space is too
        // short to keep compact chrome pinned or give banners >= 64dp.
        final foldIntoScroll =
            (pinnedChrome.isNotEmpty && constraints.maxHeight < 110) ||
            (bannerWidgets.isNotEmpty && maxBannerHeight < 64.0);
        if (foldIntoScroll) {
          return NotificationListener<ScrollNotification>(
            key: _multiFeedScrollKey,
            onNotification: (notification) {
              if (notification.depth == 0 &&
                  notification.metrics.axis == Axis.vertical &&
                  mode == FeedLayoutMode.singleColumn) {
                if (notification is ScrollStartNotification) {
                  _multiOpenScrollActive = true;
                } else if (notification is ScrollEndNotification) {
                  _multiOpenScrollActive = false;
                }
                final activeHostScope = widget.sessionStore.activeHostScope;
                final rawSnapped = widget.sessionStore.snappedPaneKey;
                final hasEffectiveSnap =
                    rawSnapped != null &&
                    (activeHostScope == null ||
                        rawSnapped.machineId == activeHostScope);
                if (!hasEffectiveSnap &&
                    widget.sessionStore.expandedPaneKeys.isNotEmpty) {
                  _measureMultiOpenVisibleAccordions(
                    immediate: notification is ScrollEndNotification,
                  );
                }
              }
              return false;
            },
            child: CustomScrollView(
              primary: mode == FeedLayoutMode.singleColumn,
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [...pinnedChrome, ...bannerWidgets],
                  ),
                ),
                ...bodySlivers,
              ],
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...pinnedChrome,
            if (bannerWidgets.isEmpty)
              const SizedBox.shrink()
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxBannerHeight),
                child: SingleChildScrollView(
                  primary: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: bannerWidgets,
                  ),
                ),
              ),
            Expanded(
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0 &&
                      notification.metrics.axis == Axis.vertical) {
                    PageStorage.maybeOf(notification.context)?.writeState(
                      notification.context,
                      notification.metrics.pixels,
                    );
                  }
                  return false;
                },
                child: NotificationListener<ScrollNotification>(
                  key: _multiFeedScrollKey,
                  onNotification: (notification) {
                    final scrollContext = notification.context;
                    if (notification.depth == 0 &&
                        notification.metrics.axis == Axis.vertical &&
                        scrollContext != null) {
                      PageStorage.maybeOf(
                        scrollContext,
                      )?.writeState(scrollContext, notification.metrics.pixels);
                      if (mode == FeedLayoutMode.singleColumn) {
                        if (notification is ScrollStartNotification) {
                          _multiOpenScrollActive = true;
                        } else if (notification is ScrollEndNotification) {
                          _multiOpenScrollActive = false;
                        }
                        final activeHostScope =
                            widget.sessionStore.activeHostScope;
                        final rawSnapped = widget.sessionStore.snappedPaneKey;
                        final hasEffectiveSnap =
                            rawSnapped != null &&
                            (activeHostScope == null ||
                                rawSnapped.machineId == activeHostScope);
                        if (!hasEffectiveSnap &&
                            widget.sessionStore.expandedPaneKeys.isNotEmpty) {
                          _measureMultiOpenVisibleAccordions(
                            immediate: notification is ScrollEndNotification,
                          );
                        }
                      }
                    }
                    return false;
                  },
                  child: CustomScrollView(
                    key: const PageStorageKey<String>(
                      'feed_rail_pinned_scroll',
                    ),
                    primary: mode == FeedLayoutMode.singleColumn,
                    slivers: bodySlivers,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _buildScopedWorkspaceHeaderAndStrip(
    BuildContext context, {
    required FeedLayoutMode mode,
    required HostAgentGroup hostGroup,
    required WorkspaceAgentGroup wsGroup,
  }) {
    final tokens = context.herdrTheme;
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final ws = wsGroup.workspace;
    final wsSub = PanePresentation.workspaceSubtitle(
      ws,
      cachedBranch: wsGroup.cachedBranch,
    );
    final leadText = wsSub ?? '#${ws.number} ${ws.label}';

    var blk = 0;
    var run = 0;
    var ok = 0;
    for (final entry in wsGroup.agents) {
      switch (entry.pane.agentStatus) {
        case AgentStatus.blocked:
          blk++;
        case AgentStatus.working:
          run++;
        case AgentStatus.done:
          ok++;
        case AgentStatus.idle || AgentStatus.unknown:
          break;
      }
    }
    final activeFilter = widget.sessionStore.agentStatusFilter;

    return [
      HerdrTelemetryBar(
        compact: isLandscape,
        leading: Text(
          leadText,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: tokens.fg, fontWeight: FontWeight.w600),
        ),
        trailing: HerdrInlineCliButton(
          label: '⋮',
          semanticLabel: 'Workspace details for #${ws.number} ${ws.label}',
          minHeight: 20,
          minWidth: 24,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          onPressed: () => _openWorkspaceDetail(
            workspaceKey: WorkspaceKey(
              hostGroup.machine.id,
              wsGroup.workspace.workspaceId,
            ),
          ),
        ),
      ),
      Container(
        height: isLandscape ? 32 : 36,
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          border: Border(bottom: BorderSide(color: tokens.border)),
        ),
        child: SingleChildScrollView(
          key: const PageStorageKey<String>('feed_ws_filter_strip'),
          scrollDirection: Axis.horizontal,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HerdrTopBarCellButton(
                label: 'AGENTS (${wsGroup.agents.length})',
                active: activeFilter == AgentStatusFilter.all,
                compact: isLandscape,
                showRightBorder: true,
                onPressed: () => widget.sessionStore.setAgentStatusFilter(
                  AgentStatusFilter.all,
                ),
              ),
              HerdrTopBarCellButton(
                label: 'BLK ($blk)',
                active: activeFilter == AgentStatusFilter.blocked,
                compact: isLandscape,
                showRightBorder: true,
                onPressed: () => widget.sessionStore.setAgentStatusFilter(
                  AgentStatusFilter.blocked,
                ),
              ),
              HerdrTopBarCellButton(
                label: 'RUN ($run)',
                active: activeFilter == AgentStatusFilter.working,
                compact: isLandscape,
                showRightBorder: true,
                onPressed: () => widget.sessionStore.setAgentStatusFilter(
                  AgentStatusFilter.working,
                ),
              ),
              HerdrTopBarCellButton(
                label: 'OK ($ok)',
                active: activeFilter == AgentStatusFilter.done,
                compact: isLandscape,
                showRightBorder: true,
                onPressed: () => widget.sessionStore.setAgentStatusFilter(
                  AgentStatusFilter.done,
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  bool _allSyncing(List<HostAgentGroup> hosts) {
    return hosts.every((g) {
      final t = widget.machineController.stateFor(g.machine.id);
      return t.phase == ConnectionPhase.connected &&
          g.sessionState.syncPhase == SessionSyncPhase.syncing;
    });
  }

  bool _allSyncError(List<HostAgentGroup> hosts) {
    return hosts.every((g) {
      final t = widget.machineController.stateFor(g.machine.id);
      return t.phase == ConnectionPhase.connected &&
          g.sessionState.syncPhase == SessionSyncPhase.syncError;
    });
  }

  bool _allStale(List<HostAgentGroup> hosts) {
    return hosts.every((g) {
      final t = widget.machineController.stateFor(g.machine.id);
      return t.phase != ConnectionPhase.connected &&
          g.sessionState.snapshot != null &&
          !hasHostSecurityChallenge(t);
    });
  }

  List<Widget> _buildTopNonLiveBanner(
    BuildContext context, {
    required List<HostAgentGroup> hostScopeGroups,
    required List<HostAgentGroup> nonLiveHosts,
    required bool connectionsBlocked,
  }) {
    if (nonLiveHosts.isEmpty) return const <Widget>[];
    final first = nonLiveHosts.first;
    if (_allSyncing(nonLiveHosts)) {
      final hasPrior = nonLiveHosts.any((g) => g.sessionState.snapshot != null);
      return [
        HerdrBanner(
          tone: HerdrTone.warn,
          title: 'SYNCING LIVE SESSION…',
          message: hasPrior
              ? 'Channel 2 ready (256-event ring buffer armed). Retaining prior snapshot until commit…'
              : 'Channel 2 ready (256-event ring buffer armed). Fetching initial session snapshot…',
          actions: [
            if (nonLiveHosts.length == 1)
              HerdrSecondaryButton(
                label: 'DIAG',
                compact: true,
                onPressed: () => widget.onOpenDiagnostics?.call(first.machine),
              ),
          ],
        ),
      ];
    }

    if (_allSyncError(nonLiveHosts)) {
      return [
        HerdrBanner(
          tone: HerdrTone.danger,
          title: nonLiveHosts.length == 1
              ? 'SESSION SYNC FAILED · ${first.machine.name}'
              : 'SESSION SYNC FAILED',
          message: _formatSyncErrorMessage(first.sessionState.syncError),
          actions: [
            if (nonLiveHosts.length == 1)
              HerdrPrimaryButton(
                label: 'RESYNC',
                compact: true,
                onPressed: () => unawaited(
                  widget.sessionStore.resyncMachine(first.machine.id),
                ),
              ),
            if (nonLiveHosts.length == 1)
              HerdrSecondaryButton(
                label: 'DIAG',
                compact: true,
                onPressed: () => widget.onOpenDiagnostics?.call(first.machine),
              ),
          ],
        ),
      ];
    }

    if (nonLiveHosts.length == 1) {
      return [_buildSingleHostBanner(first, connectionsBlocked)];
    }

    // Multiple non-live hosts sharing 0 workspaces in ALL HOSTS mode.
    final anyStale = nonLiveHosts.any((g) => g.sessionState.snapshot != null);
    return [
      HerdrBanner(
        tone: HerdrTone.warn,
        title: anyStale ? 'OFFLINE — STALE SNAPSHOT' : 'HOSTS DISCONNECTED',
        message: anyStale
            ? 'Reconnecting offline hosts. Terminal input & Refresh disabled.'
            : 'Connect or inspect a host below to resume live agent feeds.',
      ),
    ];
  }

  Widget _buildSingleHostBanner(HostAgentGroup group, bool connectionsBlocked) {
    final machine = group.machine;
    final s = group.sessionState;
    final t = widget.machineController.stateFor(machine.id);

    // Security phase precedence over stale (`NAV.md` §4.2).
    if (hasHostSecurityChallenge(t)) {
      final isMismatch = isHostMismatchChallenge(t);
      final isAuth = t.phase == ConnectionPhase.awaitingAuthCheck;
      return HerdrBanner(
        tone: isMismatch ? HerdrTone.danger : HerdrTone.warn,
        title: isMismatch
            ? 'HOST KEY MISMATCH · ${machine.name}'
            : isAuth
            ? 'TAILSCALE SSH CHECK REQUIRED · ${machine.name}'
            : 'SSH HOST KEY VERIFICATION · ${machine.name}',
        message: s.snapshot != null
            ? 'Cached snapshot shown. Resolve security verification to reconnect.'
            : 'Verify host security challenge to establish live session.',
        actions: [
          HerdrPrimaryButton(
            label: isMismatch ? 'REVIEW KEY CHANGE' : 'VERIFY',
            compact: true,
            onPressed: connectionsBlocked
                ? null
                : () => _openSecurityModal(
                    machine,
                    openedFromMismatchError: t.phase == ConnectionPhase.error,
                  ),
          ),
          HerdrSecondaryButton(
            label: 'DIAG',
            compact: true,
            onPressed: () => widget.onOpenDiagnostics?.call(machine),
          ),
        ],
      );
    }

    if (s.snapshot != null) {
      final timeSuffix = s.staleSince != null
          ? ' (${formatUtcHourMinute(s.staleSince!)})'
          : '';
      final detail = switch (t.phase) {
        ConnectionPhase.reconnecting =>
          'Reconnecting (attempt ${t.attempt}${formatRetryCountdown(t.nextRetryAt, widget.machineController.now())}). Terminal input & Refresh disabled.',
        ConnectionPhase.connecting =>
          '${formatSubStage(t.subStage)} Terminal input & Refresh disabled.',
        ConnectionPhase.error =>
          '${redactAuthCheckUrls(t.error?.message ?? 'Connection error')}. Terminal input & Refresh disabled.',
        _ => 'Disconnected. Terminal input & Refresh disabled.',
      };
      return HerdrBanner(
        tone: HerdrTone.warn,
        title: 'OFFLINE — STALE SNAPSHOT$timeSuffix',
        message: detail,
        actions: [
          if (t.phase == ConnectionPhase.connecting)
            HerdrSecondaryButton(
              label: 'STOP',
              compact: true,
              onPressed: () =>
                  widget.machineController.disconnectMachine(machine.id),
            )
          else if (t.phase == ConnectionPhase.disconnected)
            HerdrPrimaryButton(
              label: 'CONNECT',
              compact: true,
              onPressed: connectionsBlocked
                  ? null
                  : () {
                      widget.machineController.connectInteractive(machine);
                      _maybeOpenFocusedModal();
                    },
            )
          else
            HerdrPrimaryButton(
              label: 'RETRY NOW',
              compact: true,
              onPressed: connectionsBlocked
                  ? null
                  : () {
                      widget.machineController.retryInteractive(machine);
                      _maybeOpenFocusedModal();
                    },
            ),
          HerdrSecondaryButton(
            label: 'DIAG',
            compact: true,
            onPressed: () => widget.onOpenDiagnostics?.call(machine),
          ),
        ],
      );
    }

    // Non-live, snapshot == null
    final isError = t.phase == ConnectionPhase.error;
    final title = isError
        ? 'CONNECTION FAILED · ${machine.name}'
        : t.phase == ConnectionPhase.reconnecting
        ? 'RECONNECTING · ${machine.name}'
        : t.phase == ConnectionPhase.connecting
        ? 'CONNECTING · ${machine.name}'
        : 'OFFLINE · ${machine.name}';
    final message = isError
        ? redactAuthCheckUrls(t.error?.message ?? 'Connection error')
        : t.phase == ConnectionPhase.reconnecting
        ? redactAuthCheckUrls(t.error?.message ?? 'Retrying connection…')
        : t.phase == ConnectionPhase.connecting
        ? formatSubStage(t.subStage)
        : 'Host is disconnected.';

    return HerdrBanner(
      tone: isError ? HerdrTone.danger : HerdrTone.warn,
      title: title,
      message: message,
      actions: [
        if (t.phase == ConnectionPhase.connecting)
          HerdrSecondaryButton(
            label: 'STOP',
            compact: true,
            onPressed: () =>
                widget.machineController.disconnectMachine(machine.id),
          )
        else if (t.phase == ConnectionPhase.disconnected)
          HerdrPrimaryButton(
            label: 'CONNECT',
            compact: true,
            onPressed: connectionsBlocked
                ? null
                : () {
                    widget.machineController.connectInteractive(machine);
                    _maybeOpenFocusedModal();
                  },
          )
        else
          HerdrPrimaryButton(
            label: 'RETRY NOW',
            compact: true,
            onPressed: connectionsBlocked
                ? null
                : () {
                    widget.machineController.retryInteractive(machine);
                    _maybeOpenFocusedModal();
                  },
          ),
        HerdrSecondaryButton(
          label: 'DIAG',
          compact: true,
          onPressed: () => widget.onOpenDiagnostics?.call(machine),
        ),
      ],
    );
  }

  List<Widget> _buildFeedSlivers(
    BuildContext context, {
    required FeedLayoutMode mode,
    required List<HostAgentGroup> hostScopeGroups,
    required List<HostAgentGroup> scopedGroups,
    required List<HostAgentGroup> nonLiveHosts,
    required bool showTopHostBanner,
    required bool showEmptyLive,
    required bool showHostChipOnWorkspace,
    required WorkspaceAgentGroup? scopedWsGroup,
    required PaneKey? selectedKey,
    required PaneKey? stagedLeftTombstoneKey,
    required bool connectionsBlocked,
  }) {
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final tokens = context.herdrTheme;

    if (hostScopeGroups.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(HerdrSpacing.space16),
              child: HerdrCard(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const HerdrChip(tone: HerdrTone.neutral, label: 'NO HOSTS'),
                    const SizedBox(height: HerdrSpacing.space8),
                    Text(
                      'No hosts configured',
                      style: tokens.monoBody.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: HerdrSpacing.space10),
                    HerdrPrimaryButton(
                      label: 'HOSTS',
                      compact: true,
                      onPressed: widget.onOpenHosts,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ];
    }

    if (showEmptyLive) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(HerdrSpacing.space12),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: HerdrCard(
                  padding: const EdgeInsets.all(HerdrSpacing.space16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const HerdrChip(
                        tone: HerdrTone.ok,
                        label: 'LIVE',
                        value: '0 WS',
                      ),
                      const SizedBox(height: HerdrSpacing.space10),
                      Text(
                        'No open workspaces on active hosts',
                        style: tokens.monoBody.copyWith(
                          color: tokens.fg,
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                      ),
                      const SizedBox(height: HerdrSpacing.space6),
                      Text(
                        'Create a workspace in Herdr on your desktop/server, or trigger a manual resync.',
                        style: TextStyle(
                          fontFamily: HerdrTypography.uiFamily,
                          color: tokens.muted,
                          fontSize: 12.5,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: HerdrSpacing.space12),
                      Wrap(
                        spacing: HerdrSpacing.space8,
                        runSpacing: HerdrSpacing.space8,
                        children: [
                          HerdrPrimaryButton(
                            label: 'RESYNC',
                            compact: true,
                            onPressed: () {
                              for (final g in hostScopeGroups) {
                                final t = widget.machineController.stateFor(
                                  g.machine.id,
                                );
                                if (t.phase == ConnectionPhase.connected) {
                                  unawaited(
                                    widget.sessionStore.resyncMachine(
                                      g.machine.id,
                                    ),
                                  );
                                }
                              }
                            },
                          ),
                          HerdrSecondaryButton(
                            label: 'HOSTS',
                            compact: true,
                            onPressed: widget.onOpenHosts,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ];
    }

    final scopedHostId = widget.sessionStore.activeHostScope;
    final feedTombstones = widget.sessionStore.closedPaneTombstones.values
        .where(
          (t) =>
              t.key != stagedLeftTombstoneKey &&
              (scopedHostId == null || t.key.machineId == scopedHostId),
        )
        .toList(growable: false);

    final expandedPaneKeys = widget.sessionStore.expandedPaneKeys;
    _multiAccordionKeys.removeWhere((k, _) => !expandedPaneKeys.contains(k));

    final items = <Widget>[];

    if (feedTombstones.isNotEmpty) {
      for (final tomb in feedTombstones) {
        if (mode == FeedLayoutMode.singleColumn &&
            expandedPaneKeys.contains(tomb.key)) {
          items.add(
            FeedTombstoneAccordion(
              tombstone: tomb,
              onFold: () => widget.sessionStore.dismissTombstone(tomb.key),
            ),
          );
        } else {
          items.add(
            Padding(
              padding: const EdgeInsets.all(HerdrSpacing.space10),
              child: HerdrBanner(
                tone: HerdrTone.warn,
                title: 'PANE CLOSED ON HOST',
                message:
                    '${tomb.displayName} (${tomb.hostShortName}${tomb.workspaceLabel != null ? ' · ${tomb.workspaceLabel}' : ''}) exited or closed. Input disabled.',
                actions: [
                  HerdrSecondaryButton(
                    label: 'FOLD & RETURN TO LIST',
                    compact: true,
                    onPressed: () =>
                        widget.sessionStore.dismissTombstone(tomb.key),
                  ),
                ],
              ),
            ),
          );
        }
      }
    }

    final activeFilter = widget.sessionStore.agentStatusFilter;
    final isScopedWs = scopedWsGroup != null;

    for (final hostGroup in scopedGroups) {
      final t = widget.machineController.stateFor(hostGroup.machine.id);
      final s = hostGroup.sessionState;
      final live = isHostLive(t, s);
      final isOnlineSyncErrWithCache =
          t.phase == ConnectionPhase.connected &&
          s.syncPhase == SessionSyncPhase.syncError &&
          s.snapshot != null;

      // Mixed ALL HOSTS (or un-synced error host in top-banner sync-err state):
      // render compact inline host recovery row for non-live hosts.
      final shouldRenderInlineHostRow =
          !live &&
          (!showTopHostBanner || nonLiveHosts.length > 1) &&
          (s.snapshot == null || !isOnlineSyncErrWithCache);

      if (shouldRenderInlineHostRow) {
        items.add(
          _buildInlineNonLiveHostRow(
            hostGroup,
            t,
            connectionsBlocked: connectionsBlocked,
          ),
        );
      } else if (!live && !showTopHostBanner && isOnlineSyncErrWithCache) {
        items.add(
          HerdrBanner(
            tone: HerdrTone.danger,
            title: 'SESSION SYNC FAILED · ${hostGroup.machine.name}',
            message: _formatSyncErrorMessage(s.syncError),
            actions: [
              HerdrPrimaryButton(
                label: 'RESYNC',
                compact: true,
                onPressed: () => unawaited(
                  widget.sessionStore.resyncMachine(hostGroup.machine.id),
                ),
              ),
              HerdrSecondaryButton(
                label: 'DIAG',
                compact: true,
                onPressed: () =>
                    widget.onOpenDiagnostics?.call(hostGroup.machine),
              ),
            ],
          ),
        );
      }

      final isHostStale = s.freshness == SessionFreshness.stale;

      for (final wsGroup in hostGroup.workspaces) {
        final ws = wsGroup.workspace;
        final wsAggregate = live
            ? PanePresentation.aggregateStatus(
                wsGroup.agents.map((a) => a.pane.agentStatus),
              )
            : AgentStatus.idle;
        final wsTone = live
            ? toneForAgentStatus(wsAggregate)
            : HerdrTone.neutral;

        if (!isScopedWs) {
          items.add(
            HerdrWorkspaceHeader(
              title: '#${ws.number} ${ws.label}',
              tone: wsTone,
              subtitle: PanePresentation.workspaceSubtitle(
                ws,
                cachedBranch: wsGroup.cachedBranch,
              ),
              trailingChips: buildWorkspaceHeaderChips(
                machine: hostGroup.machine,
                workspace: ws,
                showHostChip: showHostChipOnWorkspace,
                isStale: isHostStale,
              ),
              compact: isLandscape,
              semanticLabel:
                  'Workspace #${ws.number} ${ws.label}, ${hostGroup.machine.name}, ${semanticStatusWord(wsAggregate, isStale: isHostStale)}',
              onTap: () => widget.sessionStore.setScopedWorkspace(
                WorkspaceKey(hostGroup.machine.id, ws.workspaceId),
              ),
              onDetails: () => _openWorkspaceDetail(
                workspaceKey: WorkspaceKey(
                  hostGroup.machine.id,
                  ws.workspaceId,
                ),
              ),
            ),
          );
        }

        final filteredAgents = isScopedWs
            ? wsGroup.agents
                  .where((entry) => _matchesStatusFilter(entry, activeFilter))
                  .toList(growable: false)
            : wsGroup.agents;

        for (final entry in filteredAgents) {
          final paneKey = PaneKey(hostGroup.machine.id, entry.pane.paneId);
          if (widget.sessionStore.closedPaneTombstones.containsKey(paneKey)) {
            continue;
          }
          final isExpandedMulti =
              mode == FeedLayoutMode.singleColumn &&
              expandedPaneKeys.contains(paneKey);

          if (isExpandedMulti) {
            final resolvedAgent = ResolvedFeedAgent(
              machine: hostGroup.machine,
              sessionState: hostGroup.sessionState,
              workspace: ws,
              pane: entry.pane,
              agent: entry.agent,
              cachedBranch: wsGroup.cachedBranch,
            );
            final streamState =
                widget.paneStreamCoordinator?.slotStateFor(paneKey) ??
                const PaneStreamSlotState();
            final headerActions = _resolveHeaderActions(
              context,
              agent: resolvedAgent,
              streamState: streamState,
              isLandscape: false,
              isFullScreen: false,
              isDualPane: false,
              isMultiOpen: true,
              onFold: () => widget.sessionStore.foldPane(paneKey),
            );
            final accKey = _multiAccordionKeys.putIfAbsent(
              paneKey,
              GlobalKey.new,
            );
            items.add(
              KeyedSubtree(
                key: accKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FeedAccordionHeader(
                      agent: resolvedAgent,
                      streamState: streamState,
                      onRetryStream: () =>
                          widget.paneStreamCoordinator?.retryStream(paneKey),
                      showRefresh: !_hasCustomBodyBuilder,
                      onRefresh: live
                          ? () => _previewController.refresh(paneKey)
                          : null,
                      headerActions: headerActions,
                      onFold: () => widget.sessionStore.foldPane(paneKey),
                      onSnap: () => widget.sessionStore.setSnappedPane(paneKey),
                    ),
                    _buildPaneBody(
                      context,
                      agent: resolvedAgent,
                      streamState: streamState,
                      isLandscape: false,
                      isFullScreen: false,
                      isDualPane: false,
                      isMultiOpen: true,
                      onFold: () => widget.sessionStore.foldPane(paneKey),
                    ),
                    const FeedMultiOpenScrollHint(),
                  ],
                ),
              ),
            );
            continue;
          }

          final name = PanePresentation.displayName(entry.pane, entry.agent);
          final baseSub = PanePresentation.agentSubtitle(
            entry.pane,
            entry.agent,
          );
          final subtitle = isScopedWs
              ? (baseSub != null
                    ? '$baseSub │ rev:${entry.pane.revision}'
                    : 'rev:${entry.pane.revision}')
              : baseSub;
          final status = entry.pane.agentStatus;
          final isSelected = selectedKey == paneKey;

          items.add(
            HerdrAgentRow(
              tone: toneForAgentStatus(status),
              name: name,
              chips: buildAgentRowChips(entry.pane, entry.agent, isHostStale),
              subtitle: subtitle,
              monospaceSubtitle: isScopedWs,
              selected: isSelected,
              showChevron: mode == FeedLayoutMode.singleColumn,
              compact: isLandscape,
              semanticLabel:
                  '$name, ${semanticStatusWord(status, isStale: isHostStale)}${subtitle != null ? ', $subtitle' : ''}',
              onTap: () {
                if (mode == FeedLayoutMode.singleColumn) {
                  if (widget.onOpenAgent != null) {
                    widget.onOpenAgent!.call(paneKey);
                  } else {
                    final activeHostScope = widget.sessionStore.activeHostScope;
                    final rawSnapped = widget.sessionStore.snappedPaneKey;
                    final hasEffectiveSnap =
                        rawSnapped != null &&
                        (activeHostScope == null ||
                            rawSnapped.machineId == activeHostScope);
                    final hasScopedExpanded = activeHostScope == null
                        ? widget.sessionStore.expandedPaneKeys.isNotEmpty
                        : widget.sessionStore.expandedPaneKeys.any(
                            (k) => k.machineId == activeHostScope,
                          );
                    final alreadyMulti = !hasEffectiveSnap && hasScopedExpanded;
                    widget.sessionStore.expandPane(
                      paneKey,
                      snap: !alreadyMulti,
                    );
                  }
                } else {
                  widget.sessionStore.setFocusedDetailPane(paneKey);
                }
              },
            ),
          );
        }
      }
    }

    return [
      SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) => KeyedSubtree(
            key: PageStorageKey<int>(index),
            child: items[index],
          ),
          childCount: items.length,
        ),
      ),
    ];
  }

  Widget _buildInlineNonLiveHostRow(
    HostAgentGroup group,
    MachineTransportState t, {
    required bool connectionsBlocked,
  }) {
    final machine = group.machine;
    final s = group.sessionState;

    if (hasHostSecurityChallenge(t)) {
      final isMismatch = isHostMismatchChallenge(t);
      final isAuth = t.phase == ConnectionPhase.awaitingAuthCheck;
      final tone = isMismatch ? HerdrTone.danger : HerdrTone.warn;
      return HerdrCliRow(
        tone: tone,
        leadingChips: [
          HerdrChip(
            tone: tone,
            label: isAuth ? 'AUTH' : (isMismatch ? 'KEY' : 'TOFU'),
          ),
        ],
        title: machine.name,
        meta: isMismatch
            ? 'Host key mismatch — review key change'
            : isAuth
            ? 'Tailscale SSH check approval required'
            : 'Verify SSH host key (TOFU)',
        actions: [
          HerdrInlineCliButton(
            label: isMismatch ? 'KEY' : 'VERIFY',
            variant: isMismatch
                ? HerdrInlineCliButtonVariant.dangerOutline
                : HerdrInlineCliButtonVariant.accent,
            onPressed: connectionsBlocked
                ? null
                : () => _openSecurityModal(
                    machine,
                    openedFromMismatchError: t.phase == ConnectionPhase.error,
                  ),
          ),
          HerdrInlineCliButton(
            label: 'DIAG',
            onPressed: () => widget.onOpenDiagnostics?.call(machine),
          ),
        ],
      );
    }

    if (t.phase == ConnectionPhase.connected &&
        s.syncPhase == SessionSyncPhase.syncing) {
      return HerdrCliRow(
        tone: HerdrTone.warn,
        leadingChips: const [HerdrChip(tone: HerdrTone.warn, label: 'SYNC')],
        title: machine.name,
        meta: 'Syncing live session snapshot…',
        actions: [
          HerdrInlineCliButton(
            label: 'DIAG',
            onPressed: () => widget.onOpenDiagnostics?.call(machine),
          ),
        ],
      );
    }

    if (t.phase == ConnectionPhase.connected &&
        s.syncPhase == SessionSyncPhase.syncError) {
      return HerdrCliRow(
        tone: HerdrTone.danger,
        leadingChips: const [
          HerdrChip(tone: HerdrTone.danger, label: 'SYNC ERR'),
        ],
        title: machine.name,
        meta: 'Channel 2 armed · awaiting Resync (SSH kept alive)',
        actions: [
          HerdrInlineCliButton(
            label: 'RESYNC',
            variant: HerdrInlineCliButtonVariant.accent,
            onPressed: () =>
                unawaited(widget.sessionStore.resyncMachine(machine.id)),
          ),
          HerdrInlineCliButton(
            label: 'DIAG',
            onPressed: () => widget.onOpenDiagnostics?.call(machine),
          ),
        ],
      );
    }

    if (t.phase == ConnectionPhase.connecting) {
      return HerdrCliRow(
        tone: HerdrTone.warn,
        leadingChips: const [HerdrChip(tone: HerdrTone.warn, label: 'CONN')],
        title: machine.name,
        meta: formatSubStage(t.subStage),
        actions: [
          HerdrInlineCliButton(
            label: 'STOP',
            onPressed: () =>
                widget.machineController.disconnectMachine(machine.id),
          ),
          HerdrInlineCliButton(
            label: 'DIAG',
            onPressed: () => widget.onOpenDiagnostics?.call(machine),
          ),
        ],
      );
    }

    if (t.phase == ConnectionPhase.reconnecting ||
        t.phase == ConnectionPhase.error) {
      final isErr = t.phase == ConnectionPhase.error;
      final tone = isErr ? HerdrTone.danger : HerdrTone.warn;
      return HerdrCliRow(
        tone: tone,
        leadingChips: [
          if (s.freshness == SessionFreshness.stale)
            const HerdrChip(tone: HerdrTone.neutral, label: 'STALE'),
          HerdrChip(tone: tone, label: isErr ? 'ERR' : 'RETRY'),
        ],
        title: machine.name,
        meta: redactAuthCheckUrls(
          t.error?.message ?? (isErr ? 'Connection error' : 'Reconnecting…'),
        ),
        actions: [
          HerdrInlineCliButton(
            label: 'RETRY',
            variant: HerdrInlineCliButtonVariant.accent,
            onPressed: connectionsBlocked
                ? null
                : () {
                    widget.machineController.retryInteractive(machine);
                    _maybeOpenFocusedModal();
                  },
          ),
          HerdrInlineCliButton(
            label: 'DIAG',
            onPressed: () => widget.onOpenDiagnostics?.call(machine),
          ),
        ],
      );
    }

    // Disconnected
    return HerdrCliRow(
      tone: s.freshness == SessionFreshness.stale
          ? HerdrTone.warn
          : HerdrTone.neutral,
      leadingChips: [
        HerdrChip(
          tone: HerdrTone.neutral,
          label: s.freshness == SessionFreshness.stale ? 'STALE' : 'OFF',
        ),
      ],
      title: machine.name,
      meta: s.freshness == SessionFreshness.stale
          ? 'Offline — cached snapshot shown'
          : 'Disconnected',
      actions: [
        HerdrInlineCliButton(
          label: 'CONNECT',
          variant: HerdrInlineCliButtonVariant.accent,
          onPressed: connectionsBlocked
              ? null
              : () {
                  widget.machineController.connectInteractive(machine);
                  _maybeOpenFocusedModal();
                },
        ),
        HerdrInlineCliButton(
          label: 'DIAG',
          onPressed: () => widget.onOpenDiagnostics?.call(machine),
        ),
      ],
    );
  }

  bool _matchesStatusFilter(AgentEntry entry, AgentStatusFilter filter) {
    return switch (filter) {
      AgentStatusFilter.all => true,
      AgentStatusFilter.blocked =>
        entry.pane.agentStatus == AgentStatus.blocked,
      AgentStatusFilter.working =>
        entry.pane.agentStatus == AgentStatus.working,
      AgentStatusFilter.done => entry.pane.agentStatus == AgentStatus.done,
    };
  }

  String _formatSyncErrorMessage(Object? syncError) {
    if (syncError is SessionSnapshotParseError) {
      return 'Snapshot decode failed (SessionSnapshotParseError). Trigger manual Resync.';
    }
    if (syncError is SessionSyncOverflowError) {
      return 'Event ring buffer overflowed during initial sync. Trigger manual Resync.';
    }
    if (syncError is HerdrRpcError) {
      return '${syncError.code}: ${syncError.message}';
    }
    if (syncError is HerdrTransportError) {
      return redactAuthCheckUrls(syncError.message);
    }
    return 'SSH + Channel 2 open, but session.snapshot failed.';
  }
}
