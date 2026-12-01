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
  bool _openedFromFullscreen = false;
  FeedLayoutMode? _lastLayoutMode;
  bool _rotationSyncScheduled = false;
  bool _hostSwitcherOpen = false;
  bool _initialPaneSyncScheduled = false;
  bool _modalCheckScheduled = false;
  bool _dualExitScheduled = false;
  bool _visibleSyncScheduled = false;
  int _fullscreenSlideDir = 1;
  PaneKey? _lastFullscreenKey;
  bool _preferFullscreenOverDetailOnWide = false;

  bool _modalOpen = false;
  String? _lastPromptedMachineId;
  int? _lastPromptedHandshakeId;
  ModalRoute<dynamic>? _observedRoute;

  late PanePreviewController _previewController;
  _PortraitFeedViewportOwnerState? _activePortraitViewport;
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
      final fsKey = widget.sessionStore.fullscreenPaneKey;
      if (fsKey != null && fsKey.machineId != initialScope) {
        widget.sessionStore.setFullscreenPane(null);
      }
    }
    if (widget.sessionStore.dualRightPaneKey != null) {
      widget.sessionStore.setDualRightPane(null);
    }
    _previewController = _createPreviewController();
    widget.sessionStore.addListener(_onStoreChanged);
    widget.machineController.addListener(_onMachineChanged);
    widget.paneStreamCoordinator?.addListener(_onStreamCoordinatorChanged);
    widget.paneStreamCoordinator?.setRequireViewportMeasurement(true);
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
    if (_lastReportedSingleColumn == null) {
      final isSingle =
          resolveFeedLayoutMode(MediaQuery.sizeOf(context)) ==
          FeedLayoutMode.singleColumn;
      _lastReportedSingleColumn = isSingle;
      widget.paneStreamCoordinator?.updateSingleColumnGuard(isSingle);
      _previewController.updateSingleColumnGuard(isSingle);
    }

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
      widget.paneStreamCoordinator?.setRequireViewportMeasurement(true);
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
    if (state.phase == ConnectionPhase.awaitingCredential &&
        widget.machineController.isConnectionBlocked(machine)) {
      return;
    }
    final handshakeId = interactiveSecurityHandshakeId(state);
    if (handshakeId == null ||
        (_lastPromptedMachineId == machine.id &&
            _lastPromptedHandshakeId == handshakeId)) {
      return;
    }
    _lastPromptedMachineId = machine.id;
    _lastPromptedHandshakeId = handshakeId;
    unawaited(_openSecurityModal(machine, openedFromMismatchError: false));
  }

  Future<void> _openSecurityModal(
    MachineProfile machine, {
    required bool openedFromMismatchError,
  }) async {
    if (_modalOpen || !mounted || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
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
    if (!_hostSwitcherOpen && mounted) {
      setState(() => _hostSwitcherOpen = true);
    }
    final HostSwitcherResult? result;
    try {
      result = await showHostSwitcherSheet(
        context: context,
        sessionStore: initialStore,
        machineController: initialMachineController,
        pluginRegistry: widget.pluginRegistry,
      );
    } finally {
      if (mounted && _hostSwitcherOpen) {
        setState(() => _hostSwitcherOpen = false);
      }
    }
    if (!mounted ||
        !identical(widget.sessionStore, initialStore) ||
        !identical(widget.machineController, initialMachineController)) {
      return;
    }

    switch (result) {
      case HostSwitcherSelectScope(:final machineId):
        if (machineId != null) {
          final currentMachine = widget.machineController.machineById(
            machineId,
          );
          if (currentMachine == null) return;
          final currentTransport = widget.machineController.stateFor(machineId);
          if (hasHostSecurityChallenge(currentTransport)) {
            if (widget.machineController.isConnectionBlocked(currentMachine)) {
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
        final currentMachine = widget.machineController.machineById(machine.id);
        if (currentMachine == null) return;
        if (widget.machineController.isConnectionBlocked(currentMachine)) {
          widget.onOpenHosts?.call();
          return;
        }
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
        final currentMachine = widget.machineController.machineById(machine.id);
        if (currentMachine == null ||
            widget.machineController.isConnectionBlocked(currentMachine)) {
          return;
        }
        widget.machineController.connectInteractive(currentMachine);
        _maybeOpenFocusedModal();
      case HostSwitcherRetryMachine(:final machineId):
        _retryHost(machineId);
      case HostSwitcherResyncMachine(:final machineId):
        if (widget.machineController.machineById(machineId) == null) return;
        unawaited(widget.sessionStore.resyncMachine(machineId));
      case HostSwitcherResyncScope(:final machineIds):
        for (final id in machineIds) {
          if (widget.machineController.machineById(id) != null) {
            unawaited(widget.sessionStore.resyncMachine(id));
          }
        }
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

  void _retryHost(String machineId) {
    final controller = widget.machineController;
    final machine = controller.machineById(machineId);
    if (machine == null || controller.isConnectionBlocked(machine)) return;
    controller.retryInteractive(
      machine,
      bypassStoredPassphrase: needsStoredPassphraseBypass(
        controller.stateFor(machineId),
      ),
    );
    _maybeOpenFocusedModal();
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
            widget.sessionStore.openFullscreenPane(
              item.key,
              clearConflictingScopes: true,
            );
          }
        } else if (currentMode == FeedLayoutMode.tablet &&
            _tabletDualMode &&
            widget.sessionStore.dualRightPaneKey != null) {
          widget.sessionStore.setEntityView(FeedEntityView.agents);
          final currentLeftKey = widget.sessionStore.focusedDetailPaneKey;
          if (item.key != currentLeftKey) {
            widget.sessionStore.setDualRightPane(item.key);
          }
        } else {
          _exitTabletDualMode();
          _openedFromFullscreen = false;
          widget.sessionStore.setEntityView(FeedEntityView.agents);
          widget.sessionStore.setFocusedDetailPane(item.key);
        }
      case BlockedTriageViewStale(:final machineId):
        if (widget.machineController.machineById(machineId) == null) return;
        _exitTabletDualMode();
        _openedFromFullscreen = false;
        widget.sessionStore.foldAllPanes();
        widget.sessionStore.setScopedWorkspace(null);
        widget.sessionStore.setEntityView(FeedEntityView.agents);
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
            widget.sessionStore.openFullscreenPane(paneKey);
          }
        } else {
          _exitTabletDualMode();
          _openedFromFullscreen = false;
          final isAgent =
              widget.sessionStore
                  .stateFor(paneKey.machineId)
                  ?.snapshot
                  ?.agentForPane(paneKey.paneId) !=
              null;
          widget.sessionStore.setEntityView(
            isAgent ? FeedEntityView.agents : FeedEntityView.shells,
          );
          widget.sessionStore.setFocusedDetailPane(paneKey);
        }
      case null:
        _maybeOpenFocusedModal();
    }
  }

  List<ResolvedFeedAgent> _flattenEntities(
    List<HostAgentGroup> groups, {
    required FeedEntityView entityView,
    AgentStatusFilter? filter,
  }) {
    final result = <ResolvedFeedAgent>[];
    for (final g in groups) {
      for (final ws in g.workspaces) {
        final entries = entityView == FeedEntityView.agents
            ? ws.agents
            : ws.shells;
        for (final entry in entries) {
          if (widget.sessionStore.closedPaneTombstones.containsKey(
            PaneKey(g.machine.id, entry.pane.paneId),
          )) {
            continue;
          }
          if (entityView == FeedEntityView.agents &&
              filter != null &&
              !_matchesStatusFilter(entry, filter)) {
            continue;
          }
          result.add(
            ResolvedFeedAgent(
              machine: g.machine,
              sessionState: g.sessionState,
              workspace: ws.workspace,
              pane: entry.pane,
              agent: entry.agent,
              tab: entry.tab,
              cachedBranch: ws.cachedBranch,
            ),
          );
        }
      }
    }
    return result;
  }

  List<ResolvedFeedAgent> _flattenCrossEntity(
    List<HostAgentGroup> groups, {
    FeedEntityView? activeEntityView,
    AgentStatusFilter? activeFilter,
  }) {
    final result = <ResolvedFeedAgent>[];
    for (final g in groups) {
      final graph = g.sessionState.snapshot;
      if (graph == null) continue;
      for (final wsGroup in g.workspaces) {
        final ws = wsGroup.workspace;
        for (final pane in graph.panesForWorkspace(ws.workspaceId)) {
          if (widget.sessionStore.closedPaneTombstones.containsKey(
            PaneKey(g.machine.id, pane.paneId),
          )) {
            continue;
          }
          final agent = graph.agentForPane(pane.paneId);
          final tab = graph.tabById(pane.tabId);
          final isAgent = agent != null;
          if (activeEntityView == FeedEntityView.agents &&
              isAgent &&
              activeFilter != null &&
              !_matchesStatusFilter(
                AgentEntry(pane: pane, agent: agent, tab: tab),
                activeFilter,
              )) {
            continue;
          }
          result.add(
            ResolvedFeedAgent(
              machine: g.machine,
              sessionState: g.sessionState,
              workspace: ws,
              pane: pane,
              agent: agent,
              tab: tab,
              cachedBranch: wsGroup.cachedBranch,
            ),
          );
        }
      }
    }
    return result;
  }

  ResolvedFeedAgent? _findPendingWideFullscreenAgent(
    List<ResolvedFeedAgent> allCrossEntity,
    String? activeHostScope,
  ) {
    final pendingFsKey = widget.sessionStore.fullscreenPaneKey;
    if (pendingFsKey == null ||
        (activeHostScope != null &&
            pendingFsKey.machineId != activeHostScope)) {
      return null;
    }
    for (final a in allCrossEntity) {
      if (a.key == pendingFsKey) return a;
    }
    return null;
  }

  ResolvedFeedAgent? _resolveFocusedAgent(
    FeedLayoutMode mode,
    List<HostAgentGroup> hostScopeEntityGroups,
    List<ResolvedFeedAgent> activeCandidates,
    List<ResolvedFeedAgent> allScopedUnfiltered,
    List<ResolvedFeedAgent> allCrossEntity, {
    required FeedEntityView activeEntityView,
    required bool hasStatusFilter,
  }) {
    final activeHostScope = widget.sessionStore.activeHostScope;
    if (mode != FeedLayoutMode.singleColumn &&
        _preferFullscreenOverDetailOnWide) {
      final fsAgent = _findPendingWideFullscreenAgent(
        allCrossEntity,
        activeHostScope,
      );
      if (fsAgent != null) return fsAgent;
    }
    final focusedKey = widget.sessionStore.focusedDetailPaneKey;
    if (focusedKey != null &&
        (activeHostScope == null || focusedKey.machineId == activeHostScope)) {
      if (widget.sessionStore.closedPaneTombstones.containsKey(focusedKey)) {
        return null;
      }
      for (final a in activeCandidates) {
        if (a.key == focusedKey) return a;
      }
      if (_tabletDualMode) {
        for (final a in allCrossEntity) {
          if (a.key == focusedKey) return a;
        }
      } else {
        // Keep stage live across in-scope `pane_agent_detected` promotion/demotion
        // (`NAV.md` §2.5), AND preserve fullscreen-transferred panes across rotation
        // (`NAV.md` §4.3) even while a status filter excludes them.
        for (final a in allScopedUnfiltered) {
          if (a.key == focusedKey &&
              (_openedFromFullscreen ||
                  !hasStatusFilter ||
                  a.isAgent != (activeEntityView == FeedEntityView.agents))) {
            return a;
          }
        }
      }
    }
    if (mode != FeedLayoutMode.singleColumn) {
      final fsAgent = _findPendingWideFullscreenAgent(
        allCrossEntity,
        activeHostScope,
      );
      if (fsAgent != null) return fsAgent;
    }

    for (final g in hostScopeEntityGroups) {
      final desktopFocusedId = g.sessionState.snapshot?.focusedPaneId;
      if (desktopFocusedId != null) {
        for (final a in activeCandidates) {
          if (a.machine.id == g.machine.id &&
              a.pane.paneId == desktopFocusedId) {
            return a;
          }
        }
      }
    }

    return activeCandidates.isEmpty ? null : activeCandidates.first;
  }

  void _syncFocusedDetailPane(
    FeedLayoutMode mode,
    ResolvedFeedAgent? resolved,
    ClosedPaneTombstone? focusedTombstone,
  ) {
    if (mode == FeedLayoutMode.singleColumn) return;
    if (focusedTombstone != null) return;
    if (_rotationSyncScheduled ||
        widget.sessionStore.fullscreenPaneKey != null) {
      return;
    }
    final targetKey = resolved?.key;
    if (widget.sessionStore.focusedDetailPaneKey == targetKey) return;
    if (_initialPaneSyncScheduled) return;
    _initialPaneSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initialPaneSyncScheduled = false;
      if (!mounted) return;
      if (_rotationSyncScheduled ||
          widget.sessionStore.fullscreenPaneKey != null) {
        return;
      }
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
    List<ResolvedFeedAgent> allCrossEntity,
    PaneKey? leftKey,
  ) {
    final rightKey = widget.sessionStore.dualRightPaneKey;
    if (rightKey != null && rightKey != leftKey) {
      for (final a in allCrossEntity) {
        if (a.key == rightKey) return a;
      }
    }
    return null;
  }

  ResolvedFeedAgent? _pickDualRightCandidate({
    required ResolvedFeedAgent? leftAgent,
    required List<ResolvedFeedAgent> activeCandidates,
    required List<ResolvedFeedAgent> otherCandidates,
  }) {
    if (leftAgent == null) return null;
    if (activeCandidates.length + otherCandidates.length < 2) return null;

    final leftIdx = activeCandidates.indexWhere((a) => a.key == leftAgent.key);
    if (leftIdx >= 0) {
      for (var offset = 1; offset < activeCandidates.length; offset++) {
        final candidate =
            activeCandidates[(leftIdx + offset) % activeCandidates.length];
        if (candidate.key != leftAgent.key) return candidate;
      }
    } else {
      for (final candidate in activeCandidates) {
        if (candidate.key != leftAgent.key) return candidate;
      }
    }

    for (final candidate in otherCandidates) {
      if (candidate.key != leftAgent.key) return candidate;
    }
    return null;
  }

  void _enterTabletDualMode(
    ResolvedFeedAgent leftAgent,
    ResolvedFeedAgent rightAgent,
  ) {
    if (rightAgent.key == leftAgent.key) return;
    _openedFromFullscreen = false;
    widget.sessionStore.setFocusedDetailPane(leftAgent.key);
    widget.sessionStore.setDualRightPane(rightAgent.key);
    setState(() {
      _tabletDualMode = true;
    });
  }

  void _handleLayoutModeTransition(FeedLayoutMode mode) {
    final previousMode = _lastLayoutMode;
    _lastLayoutMode = mode;
    if (previousMode == null) {
      if (mode != FeedLayoutMode.singleColumn &&
          widget.sessionStore.fullscreenPaneKey != null &&
          !_rotationSyncScheduled) {
        final fsKey = widget.sessionStore.fullscreenPaneKey!;
        _rotationSyncScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _rotationSyncScheduled = false;
          if (!mounted) return;
          final currentMode = resolveFeedLayoutMode(MediaQuery.sizeOf(context));
          if (currentMode == FeedLayoutMode.singleColumn) return;
          _lastReportedSingleColumn = false;
          widget.paneStreamCoordinator?.setSingleColumnMode(false);
          _previewController.setSingleColumnMode(false);
          if (widget.sessionStore.focusedDetailPaneKey == null) {
            widget.sessionStore.setFocusedDetailPane(fsKey);
          }
          widget.sessionStore.setFullscreenPane(null);
        });
      }
      return;
    }
    if (previousMode == mode) return;

    if (previousMode == FeedLayoutMode.singleColumn &&
        mode != FeedLayoutMode.singleColumn) {
      final fsKey = widget.sessionStore.fullscreenPaneKey;
      if (fsKey != null && !_rotationSyncScheduled) {
        _preferFullscreenOverDetailOnWide = true;
        _rotationSyncScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _rotationSyncScheduled = false;
          _preferFullscreenOverDetailOnWide = false;
          if (!mounted) return;
          final currentMode = resolveFeedLayoutMode(MediaQuery.sizeOf(context));
          if (currentMode == FeedLayoutMode.singleColumn) return;
          final latestFsKey = widget.sessionStore.fullscreenPaneKey ?? fsKey;
          _openedFromFullscreen = true;
          _lastReportedSingleColumn = false;
          widget.sessionStore.setFocusedDetailPane(latestFsKey);
          widget.paneStreamCoordinator?.setSingleColumnMode(false);
          _previewController.setSingleColumnMode(false);
          widget.sessionStore.setFullscreenPane(null);
          if (currentMode == FeedLayoutMode.landscapeSplit) {
            setState(() => _landscapeFullTerm = true);
          }
        });
      }
      return;
    }

    if (previousMode != FeedLayoutMode.singleColumn &&
        mode == FeedLayoutMode.singleColumn) {
      _preferFullscreenOverDetailOnWide = false;
      final shouldRestoreFullscreen = _openedFromFullscreen;
      final focusedKey = widget.sessionStore.focusedDetailPaneKey;
      if (!_rotationSyncScheduled) {
        _rotationSyncScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _rotationSyncScheduled = false;
          if (!mounted) return;
          final currentMode = resolveFeedLayoutMode(MediaQuery.sizeOf(context));
          if (currentMode != FeedLayoutMode.singleColumn) return;
          if (_tabletDualMode) {
            _exitTabletDualMode();
          }
          if (_landscapeFullTerm) {
            setState(() => _landscapeFullTerm = false);
          }
          if (shouldRestoreFullscreen && focusedKey != null) {
            if (widget.sessionStore.closedPaneTombstones.containsKey(
              focusedKey,
            )) {
              widget.sessionStore.setFullscreenPane(focusedKey);
            } else {
              widget.sessionStore.openFullscreenPane(
                focusedKey,
                preserveStatusFilter: true,
              );
            }
          } else {
            _openedFromFullscreen = false;
          }
          _lastReportedSingleColumn = true;
          widget.paneStreamCoordinator?.setSingleColumnMode(true);
          _previewController.setSingleColumnMode(true);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final mode = resolveFeedLayoutMode(size);
    _handleLayoutModeTransition(mode);

    final showHostsInTopBar = size.width >= 600;
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final activeEntityView = widget.sessionStore.activeEntityView;
    final otherEntityView = activeEntityView == FeedEntityView.agents
        ? FeedEntityView.shells
        : FeedEntityView.agents;

    final allGroupsUnfiltered = widget.sessionStore.buildHostGroups(
      respectScopes: false,
    );
    final activeHostScope = widget.sessionStore.activeHostScope;
    final hostScopeUnfiltered = activeHostScope == null
        ? allGroupsUnfiltered
        : allGroupsUnfiltered
              .where((g) => g.machine.id == activeHostScope)
              .toList(growable: false);
    final hostScopeEntityGroups = <HostAgentGroup>[
      for (final g in hostScopeUnfiltered)
        HostAgentGroup(
          machine: g.machine,
          sessionState: g.sessionState,
          workspaces: g.workspaces
              .where(
                (ws) => activeEntityView == FeedEntityView.agents
                    ? ws.agents.isNotEmpty
                    : ws.shells.isNotEmpty,
              )
              .toList(growable: false),
        ),
    ];

    final scopedEntityGroups = widget.sessionStore.buildHostGroups(
      respectScopes: true,
      entityView: activeEntityView,
    );
    final scopedUnfilteredGroups = widget.sessionStore.buildHostGroups(
      respectScopes: true,
    );

    final allCrossEntity = _flattenCrossEntity(allGroupsUnfiltered);
    final allScopedUnfiltered = _flattenCrossEntity(scopedUnfilteredGroups);
    final activeFilter =
        (widget.sessionStore.scopedWorkspaceKey != null &&
            activeEntityView == FeedEntityView.agents)
        ? widget.sessionStore.agentStatusFilter
        : null;
    final activeCandidates = _flattenEntities(
      scopedEntityGroups,
      entityView: activeEntityView,
      filter: activeFilter,
    );
    final otherCandidates = _flattenEntities(
      scopedUnfilteredGroups,
      entityView: otherEntityView,
    );

    final focusedAgent = _resolveFocusedAgent(
      mode,
      hostScopeEntityGroups,
      activeCandidates,
      allScopedUnfiltered,
      allCrossEntity,
      activeEntityView: activeEntityView,
      hasStatusFilter:
          activeFilter != null && activeFilter != AgentStatusFilter.all,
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
            allCrossEntity,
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

    // Resolve Portrait Vue 2 Fullscreen vs Vue 1 List state.
    final rawFullscreenKey = mode == FeedLayoutMode.singleColumn
        ? widget.sessionStore.fullscreenPaneKey
        : null;
    final fullscreenKey =
        (rawFullscreenKey != null &&
            (activeHostScope == null ||
                rawFullscreenKey.machineId == activeHostScope))
        ? rawFullscreenKey
        : null;
    if (mode == FeedLayoutMode.singleColumn && !_rotationSyncScheduled) {
      if (fullscreenKey != null) {
        _openedFromFullscreen = true;
      } else {
        _openedFromFullscreen = false;
      }
    }
    if (fullscreenKey != _lastFullscreenKey) {
      _lastFullscreenKey = fullscreenKey;
    }

    ResolvedFeedAgent? fullscreenAgent;
    ClosedPaneTombstone? fullscreenTombstone;
    if (fullscreenKey != null) {
      fullscreenTombstone =
          widget.sessionStore.closedPaneTombstones[fullscreenKey];
      if (fullscreenTombstone == null) {
        for (final a in allCrossEntity) {
          if (a.key == fullscreenKey) {
            fullscreenAgent = a;
            break;
          }
        }
      }
    }
    final hasActiveFullscreen =
        mode == FeedLayoutMode.singleColumn &&
        (fullscreenAgent != null || fullscreenTombstone != null);

    final scopedExpandedKeys = widget.sessionStore.expandedPaneKeys
        .where((k) => activeHostScope == null || k.machineId == activeHostScope)
        .toList(growable: false);
    final isSingleColumnMultiOpen =
        mode == FeedLayoutMode.singleColumn &&
        !hasActiveFullscreen &&
        scopedExpandedKeys.isNotEmpty;

    _syncActiveCoordinatorAndPreview(
      mode: mode,
      fullscreenAgent: fullscreenAgent,
      isSingleColumnMultiOpen: isSingleColumnMultiOpen,
      effectiveTabletDual: effectiveTabletDual,
      focusedAgent: focusedAgent,
      rightAgent: rightAgent,
    );

    return PopScope(
      canPop: !hasActiveFullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && hasActiveFullscreen) {
          _openedFromFullscreen = false;
          widget.sessionStore.setFullscreenPane(null);
        }
      },
      child: HerdrScaffold(
        appBar: _buildTopBar(
          context,
          mode: mode,
          viewportWidth: size.width,
          showHostsInTopBar: showHostsInTopBar,
          hostScopeEntityGroups: hostScopeEntityGroups,
          effectiveLandscapeFull: effectiveLandscapeFull,
          effectiveTabletDual: effectiveTabletDual,
          focusedAgent: focusedAgent,
          focusedTombstone: focusedTombstone,
          rightAgent: rightAgent,
          rightTombstone: rightTombstone,
          fullscreenAgent: fullscreenAgent,
          fullscreenTombstone: fullscreenTombstone,
        ),
        body: _buildBody(
          context,
          mode: mode,
          hostScopeUnfiltered: hostScopeUnfiltered,
          hostScopeEntityGroups: hostScopeEntityGroups,
          scopedEntityGroups: scopedEntityGroups,
          scopedUnfilteredGroups: scopedUnfilteredGroups,
          activeCandidates: activeCandidates,
          otherCandidates: otherCandidates,
          effectiveLandscapeFull: effectiveLandscapeFull,
          effectiveTabletDual: effectiveTabletDual,
          focusedAgent: focusedAgent,
          focusedTombstone: focusedTombstone,
          rightAgent: rightAgent,
          rightTombstone: rightTombstone,
          fullscreenAgent: fullscreenAgent,
          fullscreenTombstone: fullscreenTombstone,
        ),
      ),
    );
  }

  void _syncActiveCoordinatorAndPreview({
    required FeedLayoutMode mode,
    required ResolvedFeedAgent? fullscreenAgent,
    required bool isSingleColumnMultiOpen,
    required bool effectiveTabletDual,
    required ResolvedFeedAgent? focusedAgent,
    required ResolvedFeedAgent? rightAgent,
  }) {
    final isSingle = mode == FeedLayoutMode.singleColumn;
    _previewController.updateSingleColumnGuard(isSingle);
    if (_lastReportedSingleColumn != isSingle) {
      _lastReportedSingleColumn = isSingle;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.paneStreamCoordinator?.setSingleColumnMode(isSingle);
        _previewController.setSingleColumnMode(isSingle);
      });
    }

    final Set<PaneKey> nextVisible;
    if (isSingle) {
      if (fullscreenAgent != null) {
        _multiOpenScrollActive = false;
        _lastSyncedExpandedKeys = const <PaneKey>[];
        nextVisible = <PaneKey>{fullscreenAgent.key};
      } else if (_rotationSyncScheduled &&
          _openedFromFullscreen &&
          focusedAgent != null) {
        // Keep preview ownership intact on the 1 transition frame before
        // post-frame rotation handoff restores fullscreenPaneKey.
        _multiOpenScrollActive = false;
        _lastSyncedExpandedKeys = const <PaneKey>[];
        nextVisible = <PaneKey>{focusedAgent.key};
      } else if (isSingleColumnMultiOpen) {
        final hostScope = widget.sessionStore.activeHostScope;
        final activeView = widget.sessionStore.activeEntityView;
        final expandedKeys = widget.sessionStore.expandedPaneKeys
            .where((k) {
              if (hostScope != null && k.machineId != hostScope) return false;
              final graph = widget.sessionStore.stateFor(k.machineId)?.snapshot;
              if (graph == null) return false;
              final isAgent = graph.agentForPane(k.paneId) != null;
              return activeView == FeedEntityView.agents ? isAgent : !isAgent;
            })
            .toList(growable: false);
        final expandedChanged = !_listEquals(
          _lastSyncedExpandedKeys,
          expandedKeys,
        );
        _lastSyncedExpandedKeys = List<PaneKey>.of(expandedKeys);
        if (expandedKeys.isEmpty) {
          _multiOpenScrollActive = false;
          nextVisible = const <PaneKey>{};
        } else {
          if ((expandedChanged || !_multiOpenScrollActive) &&
              !_visibleSyncScheduled) {
            _visibleSyncScheduled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _visibleSyncScheduled = false;
              if (mounted) _measureMultiOpenVisibleAccordions(immediate: true);
            });
          }
          return;
        }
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

    if (!_setEquals(_lastReportedVisiblePanes, nextVisible) ||
        _previewController.hasDirtyOwnedGuard) {
      _lastReportedVisiblePanes = nextVisible;
      _previewController.updateOwnedPaneGuard(nextVisible);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _previewController.setVisiblePanes(_lastReportedVisiblePanes);
      });
    } else {
      _previewController.updateOwnedPaneGuard(nextVisible);
    }
  }

  void _measureMultiOpenVisibleAccordions({required bool immediate}) {
    if (!mounted) return;
    final activeHostScope = widget.sessionStore.activeHostScope;
    final activeView = widget.sessionStore.activeEntityView;
    final expandedKeys = widget.sessionStore.expandedPaneKeys
        .where((k) {
          if (activeHostScope != null && k.machineId != activeHostScope) {
            return false;
          }
          final graph = widget.sessionStore.stateFor(k.machineId)?.snapshot;
          if (graph == null) return false;
          final isAgent = graph.agentForPane(k.paneId) != null;
          return activeView == FeedEntityView.agents ? isAgent : !isAgent;
        })
        .toList(growable: false);
    final rawFs = widget.sessionStore.fullscreenPaneKey;
    final hasEffectiveFs =
        rawFs != null &&
        (activeHostScope == null || rawFs.machineId == activeHostScope);
    if (expandedKeys.isEmpty || hasEffectiveFs) {
      return;
    }
    final viewportOwner = _activePortraitViewport;
    final scrollContext = viewportOwner?.scrollKey.currentContext;
    final scrollBox = scrollContext?.findRenderObject() as RenderBox?;
    if (scrollBox == null || !scrollBox.hasSize) {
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
      final itemCtx = viewportOwner?.accordionKeys[key]?.currentContext;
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
    required List<HostAgentGroup> hostScopeEntityGroups,
    required bool effectiveLandscapeFull,
    required bool effectiveTabletDual,
    required ResolvedFeedAgent? focusedAgent,
    required ClosedPaneTombstone? focusedTombstone,
    required ResolvedFeedAgent? rightAgent,
    required ClosedPaneTombstone? rightTombstone,
    required ResolvedFeedAgent? fullscreenAgent,
    required ClosedPaneTombstone? fullscreenTombstone,
  }) {
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final liveBlockedCount = widget.sessionStore.liveBlockedCount;

    if (mode == FeedLayoutMode.singleColumn &&
        (fullscreenAgent != null || fullscreenTombstone != null)) {
      return _buildPortraitFullscreenTopBar(
        context,
        liveBlockedCount: liveBlockedCount,
        showHostsInTopBar: showHostsInTopBar,
        fullscreenAgent: fullscreenAgent,
        fullscreenTombstone: fullscreenTombstone,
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
        hostScopeEntityGroups: hostScopeEntityGroups,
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
    final hostName = activeHostScope == null
        ? 'all'
        : (activeMachine?.name ?? activeHostScope);

    final triageLabel = mode == FeedLayoutMode.tablet
        ? '!$liveBlockedCount TRIAGE'
        : '!$liveBlockedCount';

    return HerdrTopBar(
      compact: isLandscape,
      leading: [
        HerdrHostPathButton(
          hostName: hostName,
          active: _hostSwitcherOpen,
          compact: isLandscape,
          onPressed: _openHostSwitcher,
        ),
      ],
      middle: _buildWorkspaceRibbon(
        hostScopeEntityGroups: hostScopeEntityGroups,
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

  PreferredSizeWidget _buildPortraitFullscreenTopBar(
    BuildContext context, {
    required int liveBlockedCount,
    required bool showHostsInTopBar,
    required ResolvedFeedAgent? fullscreenAgent,
    required ClosedPaneTombstone? fullscreenTombstone,
  }) {
    final activeView = widget.sessionStore.activeEntityView;
    final backLabel = activeView == FeedEntityView.shells
        ? '‹ SHELLS'
        : '‹ AGENTS';
    final backSemantic = activeView == FeedEntityView.shells
        ? 'Return to shells list'
        : 'Return to agents list';

    final List<Widget> middleWidgets;
    if (fullscreenAgent != null) {
      final t = widget.machineController.stateFor(fullscreenAgent.machine.id);
      final live = isHostLive(t, fullscreenAgent.sessionState);
      final wsAgg = live && fullscreenAgent.isAgent
          ? fullscreenAgent.workspace.agentStatus
          : AgentStatus.idle;
      middleWidgets = [
        HerdrTopBarCellButton(
          label: compactWorkspaceTabLabel(fullscreenAgent.workspace),
          dotTone: live && fullscreenAgent.isAgent
              ? toneForAgentStatus(wsAgg)
              : HerdrTone.neutral,
          showRightBorder: true,
          onPressed: () => _openWorkspaceDetail(
            workspaceKey: WorkspaceKey(
              fullscreenAgent.machine.id,
              fullscreenAgent.workspace.workspaceId,
            ),
          ),
        ),
      ];
    } else if (fullscreenTombstone != null &&
        fullscreenTombstone.workspaceLabel != null) {
      middleWidgets = [
        HerdrTopBarCellButton(
          label: fullscreenTombstone.workspaceLabel!,
          dotTone: HerdrTone.neutral,
          showRightBorder: true,
        ),
      ];
    } else {
      middleWidgets = const <Widget>[];
    }

    return HerdrTopBar(
      leading: [
        HerdrTopBarCellButton(
          label: backLabel,
          showRightBorder: true,
          semanticLabel: backSemantic,
          onPressed: () {
            _openedFromFullscreen = false;
            widget.sessionStore.setFullscreenPane(null);
          },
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
      final extraActions = _resolveHeaderActions(
        context,
        agent: focusedAgent,
        streamState: streamState,
        isLandscape: true,
        isFullScreen: true,
        isDualPane: false,
        isMultiOpen: false,
        onFold: () => setState(() {
          _landscapeFullTerm = false;
          _openedFromFullscreen = false;
        }),
      );
      final metadataChips = buildStageMetadataChips(
        focusedAgent,
        showHostChip: true,
        showWorkspaceChip: false,
      );
      final wsKey = WorkspaceKey(
        focusedAgent.machine.id,
        focusedAgent.workspace.workspaceId,
      );

      middleSummary = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              HerdrChip(
                tone: focusedAgent.isStale
                    ? HerdrTone.neutral
                    : toneForAgentStatus(focusedAgent.pane.agentStatus),
                label: shortStatusLabel(focusedAgent.pane.agentStatus),
              ),
              const SizedBox(width: HerdrSpacing.space6),
              if (focusedAgent.agentGlyph != null) ...[
                HerdrAgentIcon(
                  glyph: focusedAgent.agentGlyph!,
                  size: 13,
                  color: tokens.fg,
                ),
                const SizedBox(width: HerdrSpacing.space6),
              ],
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
              const SizedBox(width: HerdrSpacing.space6),
              Tooltip(
                message: 'Inspect workspace',
                child: InkWell(
                  onTap: () => _openWorkspaceDetail(workspaceKey: wsKey),
                  child: HerdrChip(
                    label: compactWorkspaceTabLabel(focusedAgent.workspace),
                  ),
                ),
              ),
              if (streamState.isDegraded) ...[
                const SizedBox(width: HerdrSpacing.space6),
                FeedStreamDegradedChip(
                  onTap: () => widget.paneStreamCoordinator?.retryStream(
                    focusedAgent.key,
                  ),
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
          label: '‹ RAIL',
          compact: true,
          showRightBorder: true,
          semanticLabel: 'Show feed rail',
          onPressed: () => setState(() {
            _landscapeFullTerm = false;
            _openedFromFullscreen = false;
          }),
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
    required List<HostAgentGroup> hostScopeEntityGroups,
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
    final hostName = activeHostScope == null
        ? 'all'
        : (activeMachine?.name ?? activeHostScope);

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
          label: '‹ RAIL',
          showRightBorder: true,
          semanticLabel: 'Return to master-detail rail',
          onPressed: () {
            _restoreLeftScopeBeforeExitingDual(currentLeftAgent);
            _exitTabletDualMode();
          },
        ),
        HerdrHostPathButton(
          hostName: hostName,
          active: _hostSwitcherOpen,
          onPressed: _openHostSwitcher,
        ),
      ],
      middle: _buildWorkspaceRibbon(
        hostScopeEntityGroups: hostScopeEntityGroups,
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
    required List<HostAgentGroup> hostScopeEntityGroups,
    required bool compact,
    required bool includeAllTab,
    required bool exitDualOnSelect,
  }) {
    final scopedWs = widget.sessionStore.scopedWorkspaceKey;
    final activeView = widget.sessionStore.activeEntityView;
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
          for (final hostGroup in hostScopeEntityGroups)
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
                  final entries = activeView == FeedEntityView.agents
                      ? wsGroup.agents
                      : wsGroup.shells;
                  final aggregate = live
                      ? PanePresentation.aggregateStatus(
                          entries.map((e) => e.pane.agentStatus),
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

  Widget _frozenLayoutBuilder(
    Widget? currentChild,
    List<Widget> previousChildren,
  ) {
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final child in previousChildren)
          IgnorePointer(
            key: child.key != null ? ValueKey<Key?>(child.key) : null,
            child: ExcludeSemantics(child: child),
          ),
        if (currentChild != null)
          IgnorePointer(
            key: currentChild.key != null
                ? ValueKey<Key?>(currentChild.key)
                : null,
            ignoring: false,
            child: ExcludeSemantics(excluding: false, child: currentChild),
          ),
      ],
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required FeedLayoutMode mode,
    required List<HostAgentGroup> hostScopeUnfiltered,
    required List<HostAgentGroup> hostScopeEntityGroups,
    required List<HostAgentGroup> scopedEntityGroups,
    required List<HostAgentGroup> scopedUnfilteredGroups,
    required List<ResolvedFeedAgent> activeCandidates,
    required List<ResolvedFeedAgent> otherCandidates,
    required bool effectiveLandscapeFull,
    required bool effectiveTabletDual,
    required ResolvedFeedAgent? focusedAgent,
    required ClosedPaneTombstone? focusedTombstone,
    required ResolvedFeedAgent? rightAgent,
    required ClosedPaneTombstone? rightTombstone,
    required ResolvedFeedAgent? fullscreenAgent,
    required ClosedPaneTombstone? fullscreenTombstone,
  }) {
    final machinesBlocked = widget.machineController.machineLoad.isBlocked;
    final knownHostsBlocked =
        widget.machineController.areAllConnectionsBlockedByKnownHosts;
    final authStoresBlocked =
        widget.machineController.areAllConfiguredHostsBlockedByAuthStores;
    final connectionsBlocked =
        knownHostsBlocked || machinesBlocked || authStoresBlocked;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    final Widget content;
    if (mode == FeedLayoutMode.singleColumn) {
      final hasFullscreen =
          fullscreenAgent != null || fullscreenTombstone != null;
      final viewWidget = hasFullscreen
          ? KeyedSubtree(
              key: const ValueKey<String>('portrait_vue2'),
              child: _buildPortraitFullscreenView(
                context,
                activeCandidates: activeCandidates,
                fullscreenAgent: fullscreenAgent,
                fullscreenTombstone: fullscreenTombstone,
              ),
            )
          : KeyedSubtree(
              key: const ValueKey<String>('portrait_vue1'),
              child: _buildFeedColumn(
                context,
                mode: mode,
                hostScopeUnfiltered: hostScopeUnfiltered,
                hostScopeEntityGroups: hostScopeEntityGroups,
                scopedEntityGroups: scopedEntityGroups,
                selectedKey: null,
                stagedLeftTombstoneKey: null,
              ),
            );
      content = AnimatedSwitcher(
        duration: disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 200),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeOutCubic,
        layoutBuilder: _frozenLayoutBuilder,
        transitionBuilder: (child, animation) => SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.04),
            end: Offset.zero,
          ).animate(animation),
          child: FadeTransition(opacity: animation, child: child),
        ),
        child: viewWidget,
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
        onFold: () => setState(() {
          _landscapeFullTerm = false;
          _openedFromFullscreen = false;
        }),
      );
    } else if (effectiveTabletDual) {
      final swapCandidates = _flattenCrossEntity(
        scopedUnfilteredGroups,
        activeEntityView: widget.sessionStore.activeEntityView,
        activeFilter: widget.sessionStore.scopedWorkspaceKey != null
            ? widget.sessionStore.agentStatusFilter
            : null,
      );
      content = _buildTabletDualBody(
        context,
        allDualCandidates: swapCandidates,
        leftAgent: focusedAgent,
        leftTombstone: focusedTombstone,
        rightAgent: rightAgent,
        rightTombstone: rightTombstone,
      );
    } else {
      final feedColumn = _buildFeedColumn(
        context,
        mode: mode,
        hostScopeUnfiltered: hostScopeUnfiltered,
        hostScopeEntityGroups: hostScopeEntityGroups,
        scopedEntityGroups: scopedEntityGroups,
        selectedKey: focusedAgent?.key,
        stagedLeftTombstoneKey: focusedTombstone?.key,
      );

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
                minHeight: 24,
                minWidth: 28,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                onPressed: () {
                  if (widget.sessionStore.focusedDetailPaneKey !=
                      focusedAgent.key) {
                    widget.sessionStore.setFocusedDetailPane(focusedAgent.key);
                  }
                  setState(() => _landscapeFullTerm = true);
                },
              );
      } else {
        final dualRightCandidate = _pickDualRightCandidate(
          leftAgent: focusedAgent,
          activeCandidates: activeCandidates,
          otherCandidates: otherCandidates,
        );
        final isLeftLive =
            focusedAgent != null &&
            isHostLive(
              widget.machineController.stateFor(focusedAgent.machine.id),
              focusedAgent.sessionState,
            );
        layoutControl = isLeftLive && dualRightCandidate != null
            ? HerdrInlineCliButton(
                label: 'SPLIT 2',
                semanticLabel: 'Open dual pane terminal split',
                minHeight: 28,
                minWidth: 44,
                padding: const EdgeInsets.symmetric(horizontal: 7),
                onPressed: () =>
                    _enterTabletDualMode(focusedAgent, dualRightCandidate),
              )
            : const HerdrDisabledButton(
                label: 'SPLIT 2',
                compact: true,
                minHeight: 28,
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
        showHostChip: isLandscape ? true : showHostChip,
        showWorkspaceChip: true,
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
                      if (widget.sessionStore.activeEntityView !=
                          FeedEntityView.agents) {
                        widget.sessionStore.setEntityView(
                          FeedEntityView.agents,
                        );
                      }
                      if (widget.sessionStore.agentStatusFilter !=
                          AgentStatusFilter.all) {
                        widget.sessionStore.setAgentStatusFilter(
                          AgentStatusFilter.all,
                        );
                      }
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
                      widget.sessionStore.setFocusedDetailPane(nextBlocked.key);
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
                              nextBlocked.tab,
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

    if (!connectionsBlocked) {
      return content;
    }

    final String blockedTitle;
    final String blockedMessage;
    if (machinesBlocked) {
      blockedTitle = 'MACHINES STORAGE BLOCKED';
      blockedMessage = 'Host profile storage is unavailable or corrupted. Open Hosts to resolve.';
    } else if (knownHostsBlocked) {
      blockedTitle = 'KNOWN HOSTS STORAGE BLOCKED';
      blockedMessage = 'Connections and retries are paused (fail-closed) until secure host key storage is unlocked or reset.';
    } else {
      blockedTitle = 'AUTH STORAGE BLOCKED';
      blockedMessage = 'Credential or SSH key storage is unavailable or corrupted for configured hosts. Open Hosts to resolve.';
    }

    final banner = HerdrBanner(
      tone: HerdrTone.danger,
      title: blockedTitle,
      message: blockedMessage,
      actions: [
        HerdrDangerButton(
          label: 'OPEN HOSTS',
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
    required List<ResolvedFeedAgent> allDualCandidates,
    required ResolvedFeedAgent? leftAgent,
    required ClosedPaneTombstone? leftTombstone,
    required ResolvedFeedAgent? rightAgent,
    required ClosedPaneTombstone? rightTombstone,
  }) {
    final tokens = context.herdrTheme;
    final leftKey = leftAgent?.key ?? leftTombstone?.key;
    final rightKey = rightAgent?.key ?? rightTombstone?.key;
    final swapCandidates = allDualCandidates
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
                    minHeight: 28,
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
                    minHeight: 28,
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

  Widget _buildPortraitFullscreenView(
    BuildContext context, {
    required List<ResolvedFeedAgent> activeCandidates,
    required ResolvedFeedAgent? fullscreenAgent,
    required ClosedPaneTombstone? fullscreenTombstone,
  }) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (fullscreenTombstone != null && fullscreenAgent == null) {
      return SingleChildScrollView(
        child: FeedTombstoneAccordion(
          tombstone: fullscreenTombstone,
          isFullscreen: true,
          onExitFullscreen: () {
            _openedFromFullscreen = false;
            widget.sessionStore.setFullscreenPane(null);
          },
          onReturn: () {
            _openedFromFullscreen = false;
            widget.sessionStore.dismissTombstone(fullscreenTombstone.key);
          },
        ),
      );
    }

    final agent = fullscreenAgent!;
    final idx = activeCandidates.indexWhere((a) => a.key == agent.key);
    final totalCount = activeCandidates.length;
    final ResolvedFeedAgent? prevAgent;
    final ResolvedFeedAgent? nextAgent;
    if (idx >= 0) {
      prevAgent = totalCount > 1
          ? activeCandidates[(idx - 1 + totalCount) % totalCount]
          : null;
      nextAgent = totalCount > 1
          ? activeCandidates[(idx + 1) % totalCount]
          : null;
    } else {
      prevAgent = activeCandidates.isNotEmpty ? activeCandidates.last : null;
      nextAgent = activeCandidates.isNotEmpty ? activeCandidates.first : null;
    }
    final safeIdx = idx;

    void goPrev() {
      if (prevAgent == null) return;
      setState(() {
        _fullscreenSlideDir = -1;
      });
      widget.sessionStore.openFullscreenPane(prevAgent.key);
    }

    void goNext() {
      if (nextAgent == null) return;
      setState(() {
        _fullscreenSlideDir = 1;
      });
      widget.sessionStore.openFullscreenPane(nextAgent.key);
    }

    void exitFullscreen() {
      _openedFromFullscreen = false;
      widget.sessionStore.setFullscreenPane(null);
    }

    final streamState =
        widget.paneStreamCoordinator?.slotStateFor(agent.key) ??
        const PaneStreamSlotState();
    final headerActions = _resolveHeaderActions(
      context,
      agent: agent,
      streamState: streamState,
      isLandscape: false,
      isFullScreen: true,
      isDualPane: false,
      isMultiOpen: false,
      onFold: exitFullscreen,
    );

    final innerContent = Column(
      key: ValueKey<(PaneKey, int)>((agent.key, _fullscreenSlideDir)),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FeedAccordionHeader(
          agent: agent,
          isFullscreen: true,
          streamState: streamState,
          onRetryStream: () =>
              widget.paneStreamCoordinator?.retryStream(agent.key),
          headerActions: headerActions,
          onExitFullscreen: exitFullscreen,
          onPrevious: prevAgent != null ? goPrev : null,
          onNext: nextAgent != null ? goNext : null,
        ),
        FeedFullscreenSwipeBar(
          hostShortName: agent.machine.name,
          workspaceNumber: agent.workspace.number,
          workspaceLabel: agent.workspace.label,
          currentIndex: safeIdx,
          totalCount: totalCount,
          onPrevious: prevAgent != null ? goPrev : null,
          onNext: nextAgent != null ? goNext : null,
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
            onFold: exitFullscreen,
          ),
        ),
      ],
    );

    return _TwoFingerSwipeHost(
      onSwipePrevious: prevAgent != null ? goPrev : null,
      onSwipeNext: nextAgent != null ? goNext : null,
      child: AnimatedSwitcher(
        duration: disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 180),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeOutCubic,
        layoutBuilder: _frozenLayoutBuilder,
        transitionBuilder: (child, animation) => SlideTransition(
          position: Tween<Offset>(
            begin: Offset(_fullscreenSlideDir * 0.18, 0),
            end: Offset.zero,
          ).animate(animation),
          child: FadeTransition(opacity: animation, child: child),
        ),
        child: innerContent,
      ),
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
        FeedStageHeaderVariant.tabletMasterDetail => 40.0,
        FeedStageHeaderVariant.tabletDual => 40.0,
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
    required List<HostAgentGroup> hostScopeUnfiltered,
    required List<HostAgentGroup> hostScopeEntityGroups,
    required List<HostAgentGroup> scopedEntityGroups,
    required PaneKey? selectedKey,
    required PaneKey? stagedLeftTombstoneKey,
  }) {
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final activeHostScope = widget.sessionStore.activeHostScope;
    final scopedWorkspaceKey = widget.sessionStore.scopedWorkspaceKey;
    final activeView = widget.sessionStore.activeEntityView;
    final entityCounts = widget.sessionStore.entityCounts(
      hostScope: activeHostScope,
      workspaceScope: scopedWorkspaceKey,
    );

    void onSelectEntityView(FeedEntityView nextView) {
      if (widget.sessionStore.activeEntityView == nextView) return;
      widget.sessionStore.setEntityView(nextView);
      if (mode != FeedLayoutMode.singleColumn) {
        final currentFocused = widget.sessionStore.focusedDetailPaneKey;
        final isFocusedTombstone =
            currentFocused != null &&
            (activeHostScope == null ||
                currentFocused.machineId == activeHostScope) &&
            widget.sessionStore.closedPaneTombstones.containsKey(
              currentFocused,
            );
        if (isFocusedTombstone) {
          return;
        }
        final nextGroups = widget.sessionStore.buildHostGroups(
          entityView: nextView,
        );
        final nextEntries = _flattenEntities(
          nextGroups,
          entityView: nextView,
          filter:
              (widget.sessionStore.scopedWorkspaceKey != null &&
                  nextView == FeedEntityView.agents)
              ? widget.sessionStore.agentStatusFilter
              : AgentStatusFilter.all,
        );
        final keepsCurrent =
            currentFocused != null &&
            nextEntries.any((e) => e.key == currentFocused);
        if (!keepsCurrent) {
          widget.sessionStore.setFocusedDetailPane(
            nextEntries.isNotEmpty ? nextEntries.first.key : null,
          );
        }
      }
    }

    // Resolve scoped workspace info when in FEED-SCOPED-WS.
    HostAgentGroup? scopedWsHostGroup;
    WorkspaceAgentGroup? scopedWsGroup;
    if (scopedWorkspaceKey != null) {
      for (final g in scopedEntityGroups) {
        if (g.machine.id == scopedWorkspaceKey.machineId &&
            g.workspaces.isNotEmpty) {
          scopedWsHostGroup = g;
          scopedWsGroup = g.workspaces.first;
          break;
        }
      }
      if (scopedWsGroup == null) {
        for (final g in hostScopeUnfiltered) {
          if (g.machine.id != scopedWorkspaceKey.machineId) continue;
          for (final w in g.workspaces) {
            if (w.workspace.workspaceId == scopedWorkspaceKey.workspaceId) {
              scopedWsHostGroup = g;
              scopedWsGroup = w;
              break;
            }
          }
        }
      }
    }

    // Determine banner vs mixed inline host recovery rows (`NAV.md` §4.2).
    final nonLiveHosts = <HostAgentGroup>[];
    var hasAnyLiveHost = false;
    for (final g in hostScopeUnfiltered) {
      final t = widget.machineController.stateFor(g.machine.id);
      if (isHostLive(t, g.sessionState)) {
        hasAnyLiveHost = true;
      } else {
        nonLiveHosts.add(g);
      }
    }

    var totalHostScopeEntityWorkspaces = 0;
    for (final g in hostScopeEntityGroups) {
      totalHostScopeEntityWorkspaces += g.workspaces.length;
    }

    final otherView = activeView == FeedEntityView.agents
        ? FeedEntityView.shells
        : FeedEntityView.agents;
    final otherEntityCount = activeView == FeedEntityView.agents
        ? entityCounts.shells
        : entityCounts.agents;
    final otherEntityGroups = widget.sessionStore.buildHostGroups(
      entityView: otherView,
    );
    final hasOtherEntityWorkspaces = otherEntityGroups.any(
      (g) => g.workspaces.isNotEmpty,
    );

    final isSingleHostScoped =
        activeHostScope != null || hostScopeUnfiltered.length == 1;
    final hasAnyCachedWorkspaces =
        totalHostScopeEntityWorkspaces > 0 &&
        nonLiveHosts.any((g) => g.sessionState.snapshot != null);
    final allNonLiveShared =
        !isSingleHostScoped &&
        !hasAnyLiveHost &&
        nonLiveHosts.isNotEmpty &&
        nonLiveHosts.length == hostScopeUnfiltered.length &&
        ((totalHostScopeEntityWorkspaces == 0 &&
                (_allSyncing(nonLiveHosts) ||
                    _allSyncError(nonLiveHosts) ||
                    _allStale(nonLiveHosts))) ||
            hasAnyCachedWorkspaces);

    final bool showTopHostBanner =
        (isSingleHostScoped && nonLiveHosts.isNotEmpty) || allNonLiveShared;

    final hasScopedTombstones = widget.sessionStore.closedPaneTombstones.values
        .any(
          (t) =>
              t.key != stagedLeftTombstoneKey &&
              (activeHostScope == null || t.key.machineId == activeHostScope),
        );
    final bool showEmptyEntityCta =
        hasAnyLiveHost &&
        totalHostScopeEntityWorkspaces == 0 &&
        !hasScopedTombstones &&
        hasOtherEntityWorkspaces &&
        otherEntityCount > 0;
    final bool showEmptyLive =
        hasAnyLiveHost &&
        totalHostScopeEntityWorkspaces == 0 &&
        nonLiveHosts.isEmpty &&
        !hasScopedTombstones &&
        !hasOtherEntityWorkspaces;

    final showEntitySwitch = hostScopeUnfiltered.isNotEmpty;
    final entitySwitchHeight = isLandscape ? 32.0 : 40.0;

    final pinnedChrome = <Widget>[
      if (showEntitySwitch)
        HerdrEntitySwitchBar(
          leftLabel: 'AGENTS (${entityCounts.agents})',
          rightLabel: 'SHELLS (${entityCounts.shells})',
          leftActive: activeView == FeedEntityView.agents,
          compact: isLandscape,
          leftSemanticLabel: 'Agents (${entityCounts.agents})',
          rightSemanticLabel: 'Shells (${entityCounts.shells})',
          onSelectLeft: () => onSelectEntityView(FeedEntityView.agents),
          onSelectRight: () => onSelectEntityView(FeedEntityView.shells),
        ),
      if (scopedWsHostGroup != null && scopedWsGroup != null)
        ..._buildScopedWorkspaceHeaderAndStrip(
          context,
          mode: mode,
          hostGroup: scopedWsHostGroup,
          wsGroup: scopedWsGroup,
          activeView: activeView,
        ),
    ];

    final bannerWidgets = showTopHostBanner
        ? _buildTopNonLiveBanner(
            context,
            isLandscape: isLandscape,
            nonLiveHosts: nonLiveHosts,
          )
        : const <Widget>[];

    List<Widget> buildSliversForOwner(
      Map<PaneKey, GlobalKey>? portraitAccordionKeys,
    ) => _buildFeedSlivers(
      context,
      mode: mode,
      activeView: activeView,
      hostScopeUnfiltered: hostScopeUnfiltered,
      scopedGroups: scopedEntityGroups,
      nonLiveHosts: nonLiveHosts,
      isSingleHostScoped: isSingleHostScoped,
      showTopHostBanner: showTopHostBanner,
      showEmptyEntityCta: showEmptyEntityCta,
      otherView: otherView,
      otherEntityCount: otherEntityCount,
      onSwitchToOtherEntity: () => onSelectEntityView(otherView),
      showEmptyLive: showEmptyLive,
      scopedWsGroup: scopedWsGroup,
      selectedKey: selectedKey,
      stagedLeftTombstoneKey: stagedLeftTombstoneKey,
      portraitAccordionKeys: portraitAccordionKeys,
    );

    Widget wrapWithViewportOwner({
      required Key ownerKey,
      required Widget Function(
        BuildContext context,
        GlobalKey? scrollKey,
        Map<PaneKey, GlobalKey>? accordionKeys,
      )
      builder,
    }) {
      if (mode != FeedLayoutMode.singleColumn) {
        return builder(context, null, null);
      }
      return _PortraitFeedViewportOwner(
        key: ownerKey,
        onRegister: (owner) => _activePortraitViewport = owner,
        onUnregister: (owner) {
          if (identical(_activePortraitViewport, owner)) {
            _activePortraitViewport = null;
          }
        },
        builder: (ctx, scrollKey, accordionKeys) =>
            builder(ctx, scrollKey, accordionKeys),
      );
    }

    Widget wrapScrollList(
      Widget Function(Key? scrollKey, Map<PaneKey, GlobalKey>? accordionKeys)
      buildChild,
    ) {
      if (mode != FeedLayoutMode.singleColumn || !showEntitySwitch) {
        return buildChild(null, null);
      }
      final viewKey = ValueKey<String>(
        activeView == FeedEntityView.agents
            ? 'feed_list_agents_view'
            : 'feed_list_shells_view',
      );
      return AnimatedSwitcher(
        duration: disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 140),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeOut,
        layoutBuilder: _frozenLayoutBuilder,
        transitionBuilder: (child, animation) =>
            FadeTransition(opacity: animation, child: child),
        child: KeyedSubtree(
          key: viewKey,
          child: wrapWithViewportOwner(
            ownerKey: ValueKey<String>(
              activeView == FeedEntityView.agents
                  ? 'vp_list_agents'
                  : 'vp_list_shells',
            ),
            builder: (_, scrollKey, accordionKeys) =>
                buildChild(scrollKey, accordionKeys),
          ),
        ),
      );
    }

    final listStorageKey = PageStorageKey<String>(
      mode == FeedLayoutMode.singleColumn
          ? (activeView == FeedEntityView.agents
                ? 'feed_list_agents'
                : 'feed_list_shells')
          : 'feed_rail_pinned_scroll',
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final showFilterStrip =
            scopedWsGroup != null && activeView == FeedEntityView.agents;
        final reservedChromeHeight =
            (showEntitySwitch ? entitySwitchHeight : 0.0) +
            (scopedWsGroup != null
                ? (showFilterStrip
                      ? (isLandscape ? 58.0 : 72.0)
                      : (isLandscape ? 26.0 : 32.0))
                : 0.0);
        final minListHeight =
            (hostScopeUnfiltered.isEmpty || showEmptyLive || showEmptyEntityCta)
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
        final foldStorageKey = PageStorageKey<String>(
          '${listStorageKey.value}_folded',
        );
        if (foldIntoScroll) {
          return wrapWithViewportOwner(
            ownerKey: ValueKey<String>(
              activeView == FeedEntityView.agents
                  ? 'vp_fold_agents'
                  : 'vp_fold_shells',
            ),
            builder: (_, scrollKey, accordionKeys) =>
                NotificationListener<ScrollNotification>(
                  key: scrollKey,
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
                        final rawFs = widget.sessionStore.fullscreenPaneKey;
                        final hasEffectiveFs =
                            rawFs != null &&
                            (activeHostScope == null ||
                                rawFs.machineId == activeHostScope);
                        if (!hasEffectiveFs &&
                            widget.sessionStore.expandedPaneKeys.isNotEmpty) {
                          _measureMultiOpenVisibleAccordions(
                            immediate: notification is ScrollEndNotification,
                          );
                        }
                      }
                    }
                    return false;
                  },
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
                    child: CustomScrollView(
                      key: foldStorageKey,
                      primary: mode == FeedLayoutMode.singleColumn,
                      slivers: [
                        SliverToBoxAdapter(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [...pinnedChrome, ...bannerWidgets],
                          ),
                        ),
                        ...buildSliversForOwner(accordionKeys),
                      ],
                    ),
                  ),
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
              child: wrapScrollList(
                (
                  scrollKey,
                  accordionKeys,
                ) => NotificationListener<ScrollNotification>(
                  key: scrollKey,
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
                        final rawFs = widget.sessionStore.fullscreenPaneKey;
                        final hasEffectiveFs =
                            rawFs != null &&
                            (activeHostScope == null ||
                                rawFs.machineId == activeHostScope);
                        if (!hasEffectiveFs &&
                            widget.sessionStore.expandedPaneKeys.isNotEmpty) {
                          _measureMultiOpenVisibleAccordions(
                            immediate: notification is ScrollEndNotification,
                          );
                        }
                      }
                    }
                    return false;
                  },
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
                    child: CustomScrollView(
                      key: listStorageKey,
                      primary: mode == FeedLayoutMode.singleColumn,
                      slivers: buildSliversForOwner(accordionKeys),
                    ),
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
    required FeedEntityView activeView,
  }) {
    final tokens = context.herdrTheme;
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final ws = wsGroup.workspace;
    final leadText = PanePresentation.scopedWorkspaceTelemetryLabel(
      ws,
      cachedBranch: wsGroup.cachedBranch,
    );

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
        semanticLabel: 'Workspace details for #${ws.number} ${ws.label}',
        onTap: () => _openWorkspaceDetail(
          workspaceKey: WorkspaceKey(
            hostGroup.machine.id,
            wsGroup.workspace.workspaceId,
          ),
        ),
        leading: Text(
          leadText,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: tokens.fg, fontWeight: FontWeight.w600),
        ),
        trailing: Text(
          '›',
          style: tokens.monoBody.copyWith(
            color: tokens.muted,
            fontSize: 13,
            height: 1.0,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      if (activeView == FeedEntityView.agents)
        Container(
          height: isLandscape ? 32 : 40,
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
                  label: 'ALL (${wsGroup.agents.length})',
                  active: activeFilter == AgentStatusFilter.all,
                  compact: isLandscape,
                  showRightBorder: true,
                  onPressed: () => _selectStatusFilter(AgentStatusFilter.all),
                ),
                HerdrTopBarCellButton(
                  label: 'BLK ($blk)',
                  active: activeFilter == AgentStatusFilter.blocked,
                  compact: isLandscape,
                  showRightBorder: true,
                  onPressed: () =>
                      _selectStatusFilter(AgentStatusFilter.blocked),
                ),
                HerdrTopBarCellButton(
                  label: 'RUN ($run)',
                  active: activeFilter == AgentStatusFilter.working,
                  compact: isLandscape,
                  showRightBorder: true,
                  onPressed: () =>
                      _selectStatusFilter(AgentStatusFilter.working),
                ),
                HerdrTopBarCellButton(
                  label: 'OK ($ok)',
                  active: activeFilter == AgentStatusFilter.done,
                  compact: isLandscape,
                  showRightBorder: true,
                  onPressed: () => _selectStatusFilter(AgentStatusFilter.done),
                ),
              ],
            ),
          ),
        ),
    ];
  }

  void _selectStatusFilter(AgentStatusFilter filter) {
    if (widget.sessionStore.agentStatusFilter == filter) return;
    final focusedKey = widget.sessionStore.focusedDetailPaneKey;
    final hasTombstone =
        focusedKey != null &&
        widget.sessionStore.closedPaneTombstones.containsKey(focusedKey);
    final graph = focusedKey != null
        ? widget.sessionStore.stateFor(focusedKey.machineId)?.snapshot
        : null;
    final pane = (focusedKey != null && graph != null)
        ? graph.paneById(focusedKey.paneId)
        : null;
    final isAgent =
        focusedKey != null &&
        graph != null &&
        graph.agentForPane(focusedKey.paneId) != null;
    final staysVisibleUnderFilter =
        hasTombstone ||
        (pane != null &&
            (!isAgent ||
                SessionStoreController.matchesStatusFilter(
                  pane.agentStatus,
                  filter,
                )));
    if (!staysVisibleUnderFilter && !_tabletDualMode) {
      _openedFromFullscreen = false;
      if (focusedKey != null) {
        _previewController.dropOwnedPaneGuard(focusedKey);
        widget.sessionStore.setFocusedDetailPane(null);
      }
    }
    widget.sessionStore.setAgentStatusFilter(filter);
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
    required bool isLandscape,
    required List<HostAgentGroup> nonLiveHosts,
  }) {
    if (nonLiveHosts.isEmpty) return const <Widget>[];
    final first = nonLiveHosts.first;
    final inlineBtnH = isLandscape ? 28.0 : 32.0;

    if (nonLiveHosts.length > 1) {
      if (_allSyncing(nonLiveHosts)) {
        final hasPrior = nonLiveHosts.any(
          (g) => g.sessionState.snapshot != null,
        );
        return [
          HerdrBanner(
            tone: HerdrTone.warn,
            title: 'ALL HOSTS SYNCING',
            message: hasPrior
                ? 'Channel 2 ready (256-event ring buffer armed). Retaining prior snapshots until commit…'
                : 'Channel 2 ready (256-event ring buffer armed). Fetching initial session snapshots…',
          ),
        ];
      }
      if (_allSyncError(nonLiveHosts)) {
        return [
          HerdrBanner(
            tone: HerdrTone.danger,
            title: 'SESSION SYNC FAILED',
            message: _formatSyncErrorMessage(first.sessionState.syncError),
          ),
        ];
      }
      final anyStale = nonLiveHosts.any((g) => g.sessionState.snapshot != null);
      return [
        HerdrBanner(
          tone: HerdrTone.warn,
          title: anyStale
              ? 'ALL HOSTS OFFLINE — STALE SNAPSHOT'
              : 'HOSTS DISCONNECTED',
          message: anyStale
              ? 'Reconnecting offline hosts. Terminal input disabled.'
              : 'Connect or inspect a host below to resume live agent feeds.',
        ),
      ];
    }

    if (_allSyncing(nonLiveHosts)) {
      final hasPrior = first.sessionState.snapshot != null;
      return [
        HerdrBanner(
          tone: HerdrTone.warn,
          title: 'SYNCING LIVE SESSION · ${first.machine.name}…',
          message: hasPrior
              ? 'Channel 2 ready (256-event ring buffer armed). Retaining prior snapshot until commit…'
              : 'Channel 2 ready (256-event ring buffer armed). Fetching initial session snapshot…',
          onTap: () => widget.onOpenDiagnostics?.call(first.machine),
          trailing: const HerdrActionCue(label: 'DETAILS ›', accent: true),
        ),
      ];
    }

    if (_allSyncError(nonLiveHosts)) {
      final hasCache = first.sessionState.snapshot != null;
      return [
        HerdrBanner(
          tone: HerdrTone.danger,
          title: 'SESSION SYNC FAILED · ${first.machine.name}',
          message: _formatSyncErrorMessage(first.sessionState.syncError),
          onTap: () => widget.onOpenDiagnostics?.call(first.machine),
          trailing: hasCache
              ? HerdrInlineCliButton(
                  label: 'RESYNC',
                  variant: HerdrInlineCliButtonVariant.accent,
                  minHeight: inlineBtnH,
                  onPressed: () => unawaited(
                    widget.sessionStore.resyncMachine(first.machine.id),
                  ),
                )
              : const HerdrActionCue(label: 'DETAILS ›', accent: true),
        ),
      ];
    }

    return [_buildSingleHostBanner(first, isLandscape: isLandscape)];
  }

  Widget _buildSingleHostBanner(
    HostAgentGroup group, {
    required bool isLandscape,
  }) {
    final machine = group.machine;
    final connectionsBlocked = widget.machineController.isConnectionBlocked(
      machine,
    );
    final s = group.sessionState;
    final t = widget.machineController.stateFor(machine.id);
    final inlineBtnH = isLandscape ? 28.0 : 32.0;

    // Security phase precedence over stale (`NAV.md` §4.2).
    if (hasHostSecurityChallenge(t)) {
      final isMismatch = isHostMismatchChallenge(t);
      final isAuth = t.phase == ConnectionPhase.awaitingAuthCheck;
      final isCredential = t.phase == ConnectionPhase.awaitingCredential;
      return HerdrBanner(
        tone: isMismatch ? HerdrTone.danger : HerdrTone.warn,
        title: isMismatch
            ? 'HOST KEY MISMATCH · ${machine.name}'
            : isAuth
            ? 'TAILSCALE SSH CHECK REQUIRED · ${machine.name}'
            : isCredential
            ? 'SSH CREDENTIALS REQUIRED · ${machine.name}'
            : 'SSH HOST KEY VERIFICATION · ${machine.name}',
        message: isCredential
            ? 'Enter SSH credentials to reconnect.'
            : s.snapshot != null
            ? 'Cached snapshot shown. Resolve security verification to reconnect.'
            : 'Verify host security challenge to establish live session.',
        onTap: () => widget.onOpenDiagnostics?.call(machine),
        trailing: HerdrInlineCliButton(
          label: isCredential
              ? 'UNLOCK'
              : (isMismatch ? 'REVIEW KEY CHANGE' : 'VERIFY'),
          variant: isMismatch
              ? HerdrInlineCliButtonVariant.dangerOutline
              : HerdrInlineCliButtonVariant.accent,
          minHeight: inlineBtnH,
          onPressed: connectionsBlocked
              ? null
              : () => _openSecurityModal(
                  machine,
                  openedFromMismatchError: t.phase == ConnectionPhase.error,
                ),
        ),
      );
    }

    if (s.snapshot != null) {
      final timeSuffix = s.staleSince != null
          ? ' (${formatUtcHourMinute(s.staleSince!)})'
          : '';
      final detail = switch (t.phase) {
        ConnectionPhase.reconnecting =>
          'Reconnecting (attempt ${t.attempt}${formatRetryCountdown(t.nextRetryAt, widget.machineController.now())}). Terminal input disabled.',
        ConnectionPhase.connecting =>
          '${formatSubStage(t.subStage)} Terminal input disabled.',
        ConnectionPhase.error =>
          '${redactAuthCheckUrls(t.error?.message ?? 'Connection error')}. Terminal input disabled.',
        _ => 'Disconnected. Terminal input disabled.',
      };
      return HerdrBanner(
        tone: HerdrTone.warn,
        title: 'OFFLINE — STALE SNAPSHOT · ${machine.name}$timeSuffix',
        message: detail,
        onTap: () => widget.onOpenDiagnostics?.call(machine),
        trailing: t.phase == ConnectionPhase.connecting
            ? HerdrInlineCliButton(
                label: 'STOP',
                minHeight: inlineBtnH,
                onPressed: () =>
                    widget.machineController.disconnectMachine(machine.id),
              )
            : t.phase == ConnectionPhase.disconnected
            ? HerdrInlineCliButton(
                label: 'CONNECT',
                variant: HerdrInlineCliButtonVariant.accent,
                minHeight: inlineBtnH,
                onPressed: connectionsBlocked
                    ? null
                    : () {
                        widget.machineController.connectInteractive(machine);
                        _maybeOpenFocusedModal();
                      },
              )
            : HerdrInlineCliButton(
                label: 'RETRY',
                variant: HerdrInlineCliButtonVariant.accent,
                minHeight: inlineBtnH,
                onPressed: connectionsBlocked
                    ? null
                    : () => _retryHost(machine.id),
              ),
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
      onTap: () => widget.onOpenDiagnostics?.call(machine),
      trailing: t.phase == ConnectionPhase.connecting
          ? HerdrInlineCliButton(
              label: 'STOP',
              minHeight: inlineBtnH,
              onPressed: () =>
                  widget.machineController.disconnectMachine(machine.id),
            )
          : t.phase == ConnectionPhase.disconnected
          ? HerdrInlineCliButton(
              label: 'CONNECT',
              variant: HerdrInlineCliButtonVariant.accent,
              minHeight: inlineBtnH,
              onPressed: connectionsBlocked
                  ? null
                  : () {
                      widget.machineController.connectInteractive(machine);
                      _maybeOpenFocusedModal();
                    },
            )
          : HerdrInlineCliButton(
              label: 'RETRY',
              variant: HerdrInlineCliButtonVariant.accent,
              minHeight: inlineBtnH,
              onPressed: connectionsBlocked
                  ? null
                  : () => _retryHost(machine.id),
            ),
    );
  }

  List<Widget> _buildFeedSlivers(
    BuildContext context, {
    required FeedLayoutMode mode,
    required FeedEntityView activeView,
    required List<HostAgentGroup> hostScopeUnfiltered,
    required List<HostAgentGroup> scopedGroups,
    required List<HostAgentGroup> nonLiveHosts,
    required bool isSingleHostScoped,
    required bool showTopHostBanner,
    required bool showEmptyEntityCta,
    required FeedEntityView otherView,
    required int otherEntityCount,
    required VoidCallback onSwitchToOtherEntity,
    required bool showEmptyLive,
    required WorkspaceAgentGroup? scopedWsGroup,
    required PaneKey? selectedKey,
    required PaneKey? stagedLeftTombstoneKey,
    Map<PaneKey, GlobalKey>? portraitAccordionKeys,
  }) {
    final isLandscape = mode == FeedLayoutMode.landscapeSplit;
    final tokens = context.herdrTheme;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    if (hostScopeUnfiltered.isEmpty) {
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

    Widget? emptyEntityCard;
    if (showEmptyEntityCta) {
      final isShellCta = otherView == FeedEntityView.shells;
      final buttonLabel = isShellCta
          ? 'VIEW SHELLS ($otherEntityCount)'
          : 'VIEW AGENTS ($otherEntityCount)';
      final emptyTitle = activeView == FeedEntityView.agents
          ? 'No active agents in scope'
          : 'No open shells in scope';
      emptyEntityCard = Center(
        child: Padding(
          padding: const EdgeInsets.all(HerdrSpacing.space12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: HerdrCard(
              padding: const EdgeInsets.all(HerdrSpacing.space14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  HerdrChip(
                    tone: HerdrTone.neutral,
                    label: activeView == FeedEntityView.agents
                        ? 'AGENTS (0)'
                        : 'SHELLS (0)',
                  ),
                  const SizedBox(height: HerdrSpacing.space8),
                  Text(
                    emptyTitle,
                    style: tokens.monoBody.copyWith(
                      color: tokens.fg,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: HerdrSpacing.space10),
                  HerdrPrimaryButton(
                    label: buttonLabel,
                    compact: true,
                    onPressed: onSwitchToOtherEntity,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      if (nonLiveHosts.isEmpty && !showTopHostBanner) {
        return [
          SliverFillRemaining(hasScrollBody: false, child: emptyEntityCard),
        ];
      }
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
                              for (final g in hostScopeUnfiltered) {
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
    portraitAccordionKeys?.removeWhere((k, _) => !expandedPaneKeys.contains(k));

    final items = <Widget>[];

    if (feedTombstones.isNotEmpty) {
      for (final tomb in feedTombstones) {
        if (mode == FeedLayoutMode.singleColumn &&
            expandedPaneKeys.contains(tomb.key)) {
          items.add(
            FeedTombstoneAccordion(
              tombstone: tomb,
              isFullscreen: false,
              onReturn: () => widget.sessionStore.dismissTombstone(tomb.key),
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
                    label: tomb.isAgent
                        ? 'RETURN TO AGENTS'
                        : 'RETURN TO SHELLS',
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
    final activeHostScope = widget.sessionStore.activeHostScope;
    final isScopedWs = scopedWsGroup != null;
    final renderedInlineHostRows = <String>{};
    final inlineBtnH = isLandscape ? 28.0 : 32.0;

    void maybeAddInlineNonLiveRow(HostAgentGroup hostGroup) {
      if (!renderedInlineHostRows.add(hostGroup.machine.id)) return;
      final t = widget.machineController.stateFor(hostGroup.machine.id);
      final s = hostGroup.sessionState;
      final live = isHostLive(t, s);
      if (live) return;

      final isOnlineSyncErrWithCache =
          t.phase == ConnectionPhase.connected &&
          s.syncPhase == SessionSyncPhase.syncError &&
          s.snapshot != null;
      final isFirstSyncErr =
          isSingleHostScoped &&
          t.phase == ConnectionPhase.connected &&
          s.syncPhase == SessionSyncPhase.syncError &&
          s.snapshot == null;

      if (isFirstSyncErr) {
        items.add(
          HerdrCliRow(
            tone: HerdrTone.danger,
            compact: isLandscape,
            leadingChips: const [
              HerdrChip(tone: HerdrTone.danger, label: 'SYNC ERR'),
            ],
            title: hostGroup.machine.name,
            meta: 'Channel 2 armed · awaiting Resync (SSH kept alive)',
            trailing: const HerdrActionCue(label: 'RESYNC ›', accent: true),
            onTap: () => unawaited(
              widget.sessionStore.resyncMachine(hostGroup.machine.id),
            ),
          ),
        );
        return;
      }

      if (!showTopHostBanner && isOnlineSyncErrWithCache) {
        items.add(
          HerdrBanner(
            tone: HerdrTone.danger,
            title: 'SESSION SYNC FAILED · ${hostGroup.machine.name}',
            message: _formatSyncErrorMessage(s.syncError),
            onTap: () => widget.onOpenDiagnostics?.call(hostGroup.machine),
            trailing: HerdrInlineCliButton(
              label: 'RESYNC',
              variant: HerdrInlineCliButtonVariant.accent,
              minHeight: inlineBtnH,
              onPressed: () => unawaited(
                widget.sessionStore.resyncMachine(hostGroup.machine.id),
              ),
            ),
          ),
        );
        return;
      }

      if (!showTopHostBanner || nonLiveHosts.length > 1) {
        items.add(
          _buildInlineNonLiveHostRow(hostGroup, t, compact: isLandscape),
        );
      }
    }

    if (!isScopedWs) {
      for (final g in nonLiveHosts) {
        final hasVisibleWorkspaces = scopedGroups.any(
          (sg) => sg.machine.id == g.machine.id && sg.workspaces.isNotEmpty,
        );
        if (!hasVisibleWorkspaces) {
          maybeAddInlineNonLiveRow(g);
        }
      }
    }

    for (final hostGroup in scopedGroups) {
      maybeAddInlineNonLiveRow(hostGroup);
      final t = widget.machineController.stateFor(hostGroup.machine.id);
      final s = hostGroup.sessionState;
      final live = isHostLive(t, s);
      final isHostStale = s.freshness == SessionFreshness.stale;

      for (final wsGroup in hostGroup.workspaces) {
        final ws = wsGroup.workspace;
        final rawEntries = activeView == FeedEntityView.agents
            ? wsGroup.agents
            : wsGroup.shells;
        final wsAggregate = live
            ? PanePresentation.aggregateStatus(
                rawEntries.map((e) => e.pane.agentStatus),
              )
            : AgentStatus.idle;

        final visibleEntries =
            (isScopedWs && activeView == FeedEntityView.agents)
            ? rawEntries
                  .where((entry) => _matchesStatusFilter(entry, activeFilter))
                  .toList(growable: false)
            : rawEntries;

        final wsChildren = <Widget>[];
        for (final entry in visibleEntries) {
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
              tab: entry.tab,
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
            final accKey = portraitAccordionKeys?.putIfAbsent(
              paneKey,
              GlobalKey.new,
            );
            wsChildren.add(
              KeyedSubtree(
                key: accKey,
                child: AnimatedSize(
                  duration: disableAnimations
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      FeedAccordionHeader(
                        agent: resolvedAgent,
                        isFullscreen: false,
                        streamState: streamState,
                        onRetryStream: () =>
                            widget.paneStreamCoordinator?.retryStream(paneKey),
                        headerActions: headerActions,
                        onFold: () => widget.sessionStore.foldPane(paneKey),
                        onOpenFullscreen: () =>
                            widget.sessionStore.openFullscreenPane(paneKey),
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
                    ],
                  ),
                ),
              ),
            );
            continue;
          }

          final name = PanePresentation.displayName(
            entry.pane,
            entry.agent,
            entry.tab,
          );
          final baseSub = PanePresentation.agentSubtitle(
            entry.pane,
            entry.agent,
            entry.tab,
          );
          final subtitle = isScopedWs
              ? (baseSub != null
                    ? '$baseSub │ rev:${entry.pane.revision}'
                    : 'rev:${entry.pane.revision}')
              : baseSub;
          final status = entry.pane.agentStatus;
          final isSelected = selectedKey == paneKey;
          final glyph = agentGlyphFor(entry.pane, entry.agent);
          final kindLabel = glyph != null ? ', ${glyph.name} agent' : ', shell';

          wsChildren.add(
            HerdrAgentRow(
              tone: isHostStale
                  ? HerdrTone.neutral
                  : toneForAgentStatus(status),
              name: name,
              leadingGlyph: glyph,
              chips: buildAgentRowChips(entry.pane, entry.agent, isHostStale),
              subtitle: subtitle,
              monospaceSubtitle: isScopedWs,
              selected: isSelected,
              showChevron: mode == FeedLayoutMode.singleColumn,
              chevron: '▾',
              compact: isLandscape,
              semanticLabel:
                  '$name$kindLabel, ${semanticStatusWord(status, isStale: isHostStale)}${subtitle != null ? ', $subtitle' : ''}',
              onTap: () {
                if (mode == FeedLayoutMode.singleColumn) {
                  if (widget.onOpenAgent != null) {
                    widget.onOpenAgent!.call(paneKey);
                  } else {
                    widget.sessionStore.expandPane(paneKey);
                  }
                } else {
                  _openedFromFullscreen = false;
                  widget.sessionStore.setFocusedDetailPane(paneKey);
                }
              },
            ),
          );
        }

        if (!isScopedWs) {
          final topGap = items.isEmpty || items.last is! Padding
              ? (isLandscape ? HerdrSpacing.space8 : HerdrSpacing.space10)
              : 0.0;
          final bottomGap = isLandscape
              ? HerdrSpacing.space8
              : HerdrSpacing.space10;
          items.add(
            Padding(
              padding: EdgeInsets.fromLTRB(
                HerdrSpacing.space8,
                topGap,
                HerdrSpacing.space8,
                bottomGap,
              ),
              child: HerdrWorkspaceGroup(
                header: HerdrWorkspaceHeader(
                  title: '#${ws.number} ${ws.label}',
                  contextText: PanePresentation.workspaceHeaderContext(
                    ws,
                    allScope: activeHostScope == null,
                    hostShort: hostGroup.machine.name,
                    cachedBranch: wsGroup.cachedBranch,
                  ),
                  compact: isLandscape,
                  semanticLabel:
                      'Workspace #${ws.number} ${ws.label}, ${hostGroup.machine.name}, ${semanticStatusWord(wsAggregate, isStale: isHostStale)}',
                  onTap: () => _openWorkspaceDetail(
                    workspaceKey: WorkspaceKey(
                      hostGroup.machine.id,
                      ws.workspaceId,
                    ),
                  ),
                ),
                children: wsChildren,
              ),
            ),
          );
        } else if (wsChildren.isNotEmpty) {
          final vPad = isLandscape ? HerdrSpacing.space8 : HerdrSpacing.space10;
          items.add(
            Padding(
              padding: EdgeInsets.fromLTRB(
                HerdrSpacing.space8,
                vPad,
                HerdrSpacing.space8,
                vPad,
              ),
              child: HerdrWorkspaceGroup(
                header: const SizedBox.shrink(),
                children: wsChildren,
              ),
            ),
          );
        }
      }
    }

    if (emptyEntityCard != null) {
      items.add(emptyEntityCard);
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
    required bool compact,
  }) {
    final machine = group.machine;
    final connectionsBlocked = widget.machineController.isConnectionBlocked(
      machine,
    );
    final s = group.sessionState;
    final inlineBtnH = compact ? 28.0 : 32.0;

    if (hasHostSecurityChallenge(t)) {
      final isMismatch = isHostMismatchChallenge(t);
      final isAuth = t.phase == ConnectionPhase.awaitingAuthCheck;
      final isCredential = t.phase == ConnectionPhase.awaitingCredential;
      final tone = isMismatch ? HerdrTone.danger : HerdrTone.warn;
      return HerdrCliRow(
        tone: tone,
        compact: compact,
        leadingChips: [
          HerdrChip(
            tone: tone,
            label: isCredential
                ? 'CRED'
                : (isAuth ? 'AUTH' : (isMismatch ? 'KEY' : 'TOFU')),
          ),
        ],
        title: machine.name,
        meta: isMismatch
            ? 'Host key mismatch — review key change'
            : isAuth
            ? 'Tailscale SSH check approval required'
            : isCredential
            ? 'SSH credentials required'
            : 'Verify SSH host key (TOFU)',
        onTap: () => widget.onOpenDiagnostics?.call(machine),
        trailing: HerdrInlineCliButton(
          label: isCredential ? 'UNLOCK' : (isMismatch ? 'REVIEW' : 'VERIFY'),
          variant: isMismatch
              ? HerdrInlineCliButtonVariant.dangerOutline
              : HerdrInlineCliButtonVariant.accent,
          minHeight: inlineBtnH,
          onPressed: connectionsBlocked
              ? null
              : () => _openSecurityModal(
                  machine,
                  openedFromMismatchError: t.phase == ConnectionPhase.error,
                ),
        ),
      );
    }

    if (t.phase == ConnectionPhase.connected &&
        s.syncPhase == SessionSyncPhase.syncing) {
      return HerdrCliRow(
        tone: HerdrTone.warn,
        compact: compact,
        leadingChips: const [HerdrChip(tone: HerdrTone.warn, label: 'SYNC')],
        title: machine.name,
        meta: 'Syncing live session snapshot…',
        onTap: () => widget.onOpenDiagnostics?.call(machine),
        trailing: const HerdrActionCue(label: 'DETAILS ›', accent: true),
      );
    }

    if (t.phase == ConnectionPhase.connected &&
        s.syncPhase == SessionSyncPhase.syncError) {
      return HerdrCliRow(
        tone: HerdrTone.danger,
        compact: compact,
        leadingChips: const [
          HerdrChip(tone: HerdrTone.danger, label: 'SYNC ERR'),
        ],
        title: machine.name,
        meta: 'Channel 2 armed · awaiting Resync (SSH kept alive)',
        onTap: () => widget.onOpenDiagnostics?.call(machine),
        trailing: HerdrInlineCliButton(
          label: 'RESYNC',
          variant: HerdrInlineCliButtonVariant.accent,
          minHeight: inlineBtnH,
          onPressed: () =>
              unawaited(widget.sessionStore.resyncMachine(machine.id)),
        ),
      );
    }

    if (t.phase == ConnectionPhase.connecting) {
      return HerdrCliRow(
        tone: HerdrTone.warn,
        compact: compact,
        leadingChips: const [HerdrChip(tone: HerdrTone.warn, label: 'CONN')],
        title: machine.name,
        meta: formatSubStage(t.subStage),
        onTap: () => widget.onOpenDiagnostics?.call(machine),
        trailing: HerdrInlineCliButton(
          label: 'STOP',
          minHeight: inlineBtnH,
          onPressed: () =>
              widget.machineController.disconnectMachine(machine.id),
        ),
      );
    }

    if (t.phase == ConnectionPhase.reconnecting ||
        t.phase == ConnectionPhase.error) {
      final isErr = t.phase == ConnectionPhase.error;
      final tone = isErr ? HerdrTone.danger : HerdrTone.warn;
      return HerdrCliRow(
        tone: tone,
        compact: compact,
        leadingChips: [
          if (s.freshness == SessionFreshness.stale)
            const HerdrChip(tone: HerdrTone.neutral, label: 'STALE'),
          HerdrChip(tone: tone, label: isErr ? 'ERR' : 'RETRY'),
        ],
        title: machine.name,
        meta: redactAuthCheckUrls(
          t.error?.message ?? (isErr ? 'Connection error' : 'Reconnecting…'),
        ),
        onTap: () => widget.onOpenDiagnostics?.call(machine),
        trailing: HerdrInlineCliButton(
          label: 'RETRY',
          variant: HerdrInlineCliButtonVariant.accent,
          minHeight: inlineBtnH,
          onPressed: connectionsBlocked ? null : () => _retryHost(machine.id),
        ),
      );
    }

    // Disconnected
    return HerdrCliRow(
      tone: s.freshness == SessionFreshness.stale
          ? HerdrTone.warn
          : HerdrTone.neutral,
      compact: compact,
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
      onTap: () => widget.onOpenDiagnostics?.call(machine),
      trailing: HerdrInlineCliButton(
        label: 'CONNECT',
        variant: HerdrInlineCliButtonVariant.accent,
        minHeight: inlineBtnH,
        onPressed: connectionsBlocked
            ? null
            : () {
                widget.machineController.connectInteractive(machine);
                _maybeOpenFocusedModal();
              },
      ),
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

class _PortraitFeedViewportOwner extends StatefulWidget {
  const _PortraitFeedViewportOwner({
    super.key,
    required this.onRegister,
    required this.onUnregister,
    required this.builder,
  });

  final void Function(_PortraitFeedViewportOwnerState owner) onRegister;
  final void Function(_PortraitFeedViewportOwnerState owner) onUnregister;
  final Widget Function(
    BuildContext context,
    GlobalKey scrollKey,
    Map<PaneKey, GlobalKey> accordionKeys,
  )
  builder;

  @override
  State<_PortraitFeedViewportOwner> createState() =>
      _PortraitFeedViewportOwnerState();
}

class _PortraitFeedViewportOwnerState
    extends State<_PortraitFeedViewportOwner> {
  final GlobalKey scrollKey = GlobalKey();
  final Map<PaneKey, GlobalKey> accordionKeys = <PaneKey, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    widget.onRegister(this);
  }

  @override
  void dispose() {
    widget.onUnregister(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, scrollKey, accordionKeys);
}

/// Raw-pointer 2-finger horizontal swipe detector for Portrait Fullscreen
/// terminal views (`NAV.md` §4.2).
///
/// Tracks simultaneous active pointers:
/// - When 2 pointers become active, locks descendant `Scrollable` physics to
///   [NeverScrollableScrollPhysics] and resets incremental displacement from
///   multi-touch engagement so prior 1-finger scroll offset and mid-gesture
///   3rd-finger taps do not produce false jumps.
/// - Emits at most one prev/next swipe per gesture cycle (`pointers == 0`
///   resets the latch) once `|dx| >= 48dp && |dx| > |dy| * 1.3`.
class _TwoFingerSwipeHost extends StatefulWidget {
  const _TwoFingerSwipeHost({
    required this.child,
    this.onSwipePrevious,
    this.onSwipeNext,
  });

  final Widget child;
  final VoidCallback? onSwipePrevious;
  final VoidCallback? onSwipeNext;

  @override
  State<_TwoFingerSwipeHost> createState() => _TwoFingerSwipeHostState();
}

class _TwoFingerSwipeHostState extends State<_TwoFingerSwipeHost> {
  final Map<int, Offset> _pointers = <int, Offset>{};
  Offset _accumulatedDelta = Offset.zero;
  bool _twoFingerSwitched = false;
  bool _scrollLocked = false;

  void _handlePointerDown(PointerDownEvent event) {
    final prevCount = _pointers.length;
    _pointers[event.pointer] = event.position;
    if (prevCount < 2 && _pointers.length >= 2) {
      _accumulatedDelta = Offset.zero;
      if (!_scrollLocked && mounted) {
        setState(() => _scrollLocked = true);
      }
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    final prevPos = _pointers[event.pointer];
    if (prevPos == null) return;
    _pointers[event.pointer] = event.position;
    if (!_scrollLocked || _pointers.length < 2 || _twoFingerSwitched) return;

    final step = (event.position - prevPos) / _pointers.length.toDouble();
    _accumulatedDelta += step;
    if (_accumulatedDelta.dx.abs() >= 48.0 &&
        _accumulatedDelta.dx.abs() > _accumulatedDelta.dy.abs() * 1.3) {
      _twoFingerSwitched = true;
      if (_accumulatedDelta.dx > 0) {
        widget.onSwipePrevious?.call();
      } else {
        widget.onSwipeNext?.call();
      }
    }
  }

  void _handlePointerEnd(int pointer) {
    _pointers.remove(pointer);
    if (_pointers.length < 2) {
      _accumulatedDelta = Offset.zero;
    }
    if (_pointers.isEmpty) {
      _twoFingerSwitched = false;
      if (_scrollLocked && mounted) {
        setState(() => _scrollLocked = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final baseBehavior = ScrollConfiguration.of(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: (e) => _handlePointerEnd(e.pointer),
      onPointerCancel: (e) => _handlePointerEnd(e.pointer),
      child: ScrollConfiguration(
        behavior: baseBehavior.copyWith(
          physics: _scrollLocked ? const NeverScrollableScrollPhysics() : null,
        ),
        child: widget.child,
      ),
    );
  }
}
