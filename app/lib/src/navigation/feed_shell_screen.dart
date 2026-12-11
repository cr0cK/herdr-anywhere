/// Adaptive `/feed` navigation shell (`FEED-BY-WS`, `FEED-SCOPED-HOST`,
/// `FEED-SCOPED-WS`, `WS-DETAIL`, `NAV-TRIAGE`,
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

import 'feed_agent_switcher.dart';
import 'feed_pane_stage.dart';
import 'feed_presentation.dart';
import 'feed_sheets.dart';
import 'herdr_page_route.dart';
import 'pane_preview_controller.dart';

/// An action another screen asks the feed to perform, with the feed's own
/// rules (`NAV-TRIAGE` opened from `/hosts/manage`, `NAV.md` §4.2).
sealed class FeedShellIntent {
  FeedShellIntent({DateTime? createdAt})
    : createdAt = createdAt ?? DateTime.now();

  /// An intent nobody consumed in time is dropped, never replayed on a later feed.
  final DateTime createdAt;
  bool get isExpired =>
      DateTime.now().difference(createdAt) > const Duration(seconds: 5);
}

/// Open the blocked Agent of a triage row (Fullscreen in Portrait, stage focus
/// elsewhere).
final class FeedOpenAgentIntent extends FeedShellIntent {
  FeedOpenAgentIntent(this.item, {super.createdAt});
  final BlockedAgentItem item;
}

/// Land on the host's unscoped Agents view (`FEED-STALE`) after the feed's reset.
final class FeedViewStaleHostIntent extends FeedShellIntent {
  FeedViewStaleHostIntent(this.machineId, {super.createdAt});
  final String machineId;
}

/// Primary adaptive Live Agent Feed (`/feed`) screen.
class FeedShellScreen extends StatefulWidget {
  const FeedShellScreen({
    super.key,
    required this.sessionStore,
    required this.machineController,
    this.paneStreamCoordinator,
    this.initialHostScope,
    this.intents,
    this.onOpenHosts,
    this.onOpenDiagnostics,
    this.onOpenAgent,
    this.paneSlotBuilder,
    this.paneHeaderActionsBuilder,
    this.paneBodyBuilder,
    this.terminalHeaderActionsBuilder,
  });

  final SessionStoreController sessionStore;
  final MachineShellController machineController;
  final PaneStreamCoordinator? paneStreamCoordinator;
  final String? initialHostScope;

  /// Actions asked by other screens; consumed (set back to `null`) once applied.
  final ValueNotifier<FeedShellIntent?>? intents;
  final VoidCallback? onOpenHosts;

  final void Function(MachineProfile machine)? onOpenDiagnostics;
  final void Function(PaneKey key)? onOpenAgent;
  final FeedPaneSlotBuilder? paneSlotBuilder;
  final FeedPaneHeaderActionsBuilder? paneHeaderActionsBuilder;
  final PaneTerminalBuilder? paneBodyBuilder;
  final PaneTerminalHeaderActionsBuilder? terminalHeaderActionsBuilder;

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
  bool _layoutDeferred = false;
  bool _terminalDisconnected = false;
  Set<PaneKey> _connectedTerminalPanes = const {};
  bool _initialPaneSyncScheduled = false;
  bool _modalCheckScheduled = false;
  bool _dualExitScheduled = false;
  bool _visibleSyncScheduled = false;
  int _fullscreenSlideDir = 1;
  PaneKey? _lastFullscreenKey;

  /// Manual Resync of the hosts in scope; a failure is the hosts' own state,
  /// never an unhandled error.
  void _resyncScope(String? hostScope) => unawaited(
    widget.sessionStore
        .resyncScope(hostScope: hostScope)
        .catchError((Object _) {}),
  );

  /// Panes of the Fullscreen switcher as last drawn, so an open pane that left
  /// the filtered set keeps its position (cleared on leaving Fullscreen).
  List<PaneKey> _switcherMaster = const <PaneKey>[];
  // Panes opened while outside the switcher's set; they stay in it until Fullscreen closes.
  Set<PaneKey> _switcherRetained = <PaneKey>{};

  List<ResolvedFeedAgent> _allAgentsNow = const <ResolvedFeedAgent>[];
  bool _preferFullscreenOverDetailOnWide = false;

  FeedTerminalRoute? _terminalRoute;
  ValueNotifier<WidgetBuilder>? _terminalBody;
  WidgetBuilder? _nextTerminalBody;
  FeedLayoutMode? _nextTerminalMode;
  bool _syncTerminalScheduled = false;
  bool _terminalDeferred = false;
  bool _replaceTerminal = false;
  NavigatorState? _navigator;

  bool _modalOpen = false;
  String? _lastPromptedMachineId;
  int? _lastPromptedHandshakeId;
  ModalRoute<dynamic>? _observedRoute;

  late PanePreviewController _previewController;
  _PortraitFeedViewportOwnerState? _activePortraitViewport;
  final _railScrollController = _RailScrollController();
  final _foldedEntitySwitchKey = GlobalKey();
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
    widget.sessionStore.addPaneIdChangeListener(_onPaneMoved);
    widget.machineController.addListener(_onMachineChanged);
    widget.paneStreamCoordinator?.addListener(_onStreamCoordinatorChanged);
    widget.paneStreamCoordinator?.setRequireViewportMeasurement(true);
    _syncInitialLifecycle();
    _scheduleFocusedModalCheck();
    widget.intents?.addListener(_onIntent);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onIntent());
  }

  /// A moved pane gets a new ID: the switcher follows it, same slot.
  void _onPaneMoved(PaneKey from, PaneKey to) {
    // The new ID may already be known (a re-move): keep one entry.
    final seen = <PaneKey>{};
    _switcherMaster = [
      for (final k in _switcherMaster)
        if (seen.add(k == from ? to : k)) k == from ? to : k,
    ];
    if (_switcherRetained.contains(from)) {
      _switcherRetained = {
        for (final k in _switcherRetained) k == from ? to : k,
      };
    }
  }

  void _onIntent() {
    if (!mounted) return;
    final intents = widget.intents;
    final intent = intents?.value;
    if (intent == null) return;
    intents!.value = null;
    if (intent.isExpired) return;
    switch (intent) {
      case FeedOpenAgentIntent(:final item):
        _openLiveAgent(item, requireBlocked: true);
      case FeedViewStaleHostIntent(:final machineId):
        unawaited(_handleSheetResult(BlockedTriageViewStale(machineId)));
    }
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

    final navigator = Navigator.of(context);
    if (_navigator != navigator) {
      _navigator?.userGestureInProgressNotifier.removeListener(
        _onGestureChanged,
      );
      _navigator = navigator;
      navigator.userGestureInProgressNotifier.addListener(_onGestureChanged);
    }
    final route = ModalRoute.of(context);
    if (!identical(route, _observedRoute)) {
      _observedRoute?.secondaryAnimation?.removeStatusListener(
        _onSecondaryAnimationStatus,
      );
      _observedRoute = route;
      route?.secondaryAnimation?.addStatusListener(_onSecondaryAnimationStatus);
      final machineController = widget.machineController;
      if (route != null) {
        unawaited(
          route.popped.then((_) {
            final focused = machineController.focusedMachineId;
            if (_pendingGesturePromptHost != null &&
                focused == _pendingGesturePromptHost) {
              machineController.clearFocus();
            }
          }),
        );
      }
    }
    _syncRouteActivity();
    _scheduleFocusedModalCheck();
  }

  bool get _isCurrent =>
      _terminalRoute?.isCurrent == true || (_observedRoute?.isCurrent ?? true);

  String? _pendingGesturePromptHost;

  void _onGestureChanged() {
    if (_navigator?.userGestureInProgress == false) {
      _scheduleFocusedModalCheck();
    }
  }

  void _syncRouteActivity() {
    final route = _terminalRoute?.isActive == true
        ? _terminalRoute
        : _observedRoute;
    final active =
        route?.isCurrent == true ||
        (route is HerdrPageRoute<dynamic>
            ? route.nextRoute is PopupRoute<dynamic>
            : TickerMode.valuesOf(context).enabled);
    _previewController.setRouteActive(active);
    widget.paneStreamCoordinator?.setRouteActive(
      active,
      owner: _routeActivationToken,
    );
  }

  void _onSecondaryAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    _scheduleFocusedModalCheck();
  }

  void _scheduleFocusedModalCheck() {
    if (_modalCheckScheduled || !mounted) return;
    _modalCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _modalCheckScheduled = false;
      if (mounted) {
        _syncRouteActivity();
        _maybeOpenFocusedModal();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didUpdateWidget(FeedShellScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.intents != widget.intents) {
      oldWidget.intents?.removeListener(_onIntent);
      widget.intents?.addListener(_onIntent);
      WidgetsBinding.instance.addPostFrameCallback((_) => _onIntent());
    }
    if (oldWidget.sessionStore != widget.sessionStore) {
      oldWidget.sessionStore.removeListener(_onStoreChanged);
      oldWidget.sessionStore.removePaneIdChangeListener(_onPaneMoved);
      widget.sessionStore.addListener(_onStoreChanged);
      widget.sessionStore.addPaneIdChangeListener(_onPaneMoved);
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
        _syncRouteActivity();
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
    _overlayHeaderContexts.clear();
    _navigator?.userGestureInProgressNotifier.removeListener(_onGestureChanged);
    WidgetsBinding.instance.removeObserver(this);
    _observedRoute?.secondaryAnimation?.removeStatusListener(
      _onSecondaryAnimationStatus,
    );
    _observedRoute = null;
    widget.intents?.removeListener(_onIntent);
    widget.sessionStore.removeListener(_onStoreChanged);
    widget.sessionStore.removePaneIdChangeListener(_onPaneMoved);
    widget.machineController.removeListener(_onMachineChanged);
    widget.paneStreamCoordinator?.removeListener(_onStreamCoordinatorChanged);
    widget.paneStreamCoordinator?.setRouteActive(
      false,
      owner: _routeActivationToken,
    );
    unawaited(_previewController.dispose());
    _railScrollController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onMachineChanged() {
    if (!mounted) return;
    final controller = widget.machineController;
    _terminalDisconnected |= _connectedTerminalPanes.any(
      (key) =>
          controller.stateFor(key.machineId).phase !=
              ConnectionPhase.connected &&
          !widget.sessionStore.closedPaneTombstones.containsKey(key),
    );
    final focus = controller.focusedMachineId;
    if (_navigator?.userGestureInProgress == true &&
        _isCurrent &&
        focus != null &&
        interactiveSecurityHandshakeId(controller.stateFor(focus)) != null) {
      _pendingGesturePromptHost = focus;
    }
    setState(() {});
    _scheduleFocusedModalCheck();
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

    if (!_isCurrent || _navigator?.userGestureInProgress == true) return;
    _pendingGesturePromptHost = null;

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
    if (_modalOpen ||
        !mounted ||
        !_isCurrent ||
        _navigator?.userGestureInProgress == true) {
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

  bool _feedSheetOpen = false;

  /// Runs a `/feed` sheet and dispatches its result once the feed route is
  /// current again (`NAV.md` §4.1: a sheet pops first, then acts).
  Future<void> _openFeedSheet(Future<FeedSheetResult?> Function() show) async {
    // One sheet at a time: a second activation before the first is on screen
    // (the Fullscreen counter's queued callback) would stack another.
    if (_feedSheetOpen) return;
    // Not over a dialog or another route that opened first (an SSH challenge
    // queued behind a counter tap): `NAV.md` §4.1 overlay ordering.
    if (!_isCurrent || _navigator?.userGestureInProgress == true) return;
    _feedSheetOpen = true;
    final initialStore = widget.sessionStore;
    final initialMachineController = widget.machineController;
    final FeedSheetResult? result;
    try {
      result = await show();
    } finally {
      _feedSheetOpen = false;
      _scheduleTerminalSync();
    }
    if (!mounted ||
        !identical(widget.sessionStore, initialStore) ||
        !identical(widget.machineController, initialMachineController)) {
      return;
    }
    await _handleSheetResult(result);
  }

  Future<void> _openBlockedTriage() => _openFeedSheet(
    () => showBlockedTriageSheet(
      context: context,
      sessionStore: widget.sessionStore,
      machineController: widget.machineController,
      headerBuilder: _liveHeader,
    ),
  );

  Future<void> _openWorkspaceDetail({required WorkspaceKey workspaceKey}) =>
      _openFeedSheet(
        () => showWorkspaceDetailSheet(
          context: context,
          sessionStore: widget.sessionStore,
          machineController: widget.machineController,
          workspaceKey: workspaceKey,
          headerBuilder: _liveHeader,
        ),
      );

  Future<void> _handleSheetResult(FeedSheetResult? result) async {
    switch (result) {
      case null:
        _maybeOpenFocusedModal();
      case FeedSheetHeaderTap(:final cell):
        switch (cell) {
          case FeedHeaderCell.back:
            _back();
          case FeedHeaderCell.triage:
            await _openBlockedTriage();
        }
      case BlockedTriageJump(:final item):
        _openLiveAgent(item, requireBlocked: true);
      case BlockedTriageViewStale(:final machineId):
        if (!isStaleTriageHost(widget.sessionStore, machineId)) return;
        _exitTabletDualMode();
        _openedFromFullscreen = false;
        // A cached Agent must not keep the terminal on screen over FEED-STALE.
        if (_landscapeFullTerm) setState(() => _landscapeFullTerm = false);
        widget.sessionStore.setFullscreenPane(null);
        widget.sessionStore.foldAllPanes();
        widget.sessionStore.setScopedWorkspace(null);
        widget.sessionStore.setEntityView(FeedEntityView.agents);
        widget.sessionStore.setHostScope(machineId);
      case BlockedTriageManageHosts():
        widget.onOpenHosts?.call();
      case WorkspaceDetailOpenAgent(:final paneKey):
        _openWorkspacePane(paneKey);
      case WorkspaceDetailScopeWorkspace(:final workspaceKey):
        if (widget.machineController.machineById(workspaceKey.machineId) ==
            null) {
          return;
        }
        // The workspace may have closed since the sheet rendered.
        final graph = widget.sessionStore
            .stateFor(workspaceKey.machineId)
            ?.snapshot;
        if (graph == null ||
            !graph.workspaces.any(
              (w) => w.workspaceId == workspaceKey.workspaceId,
            )) {
          return;
        }
        _exitTabletDualMode();
        _openedFromFullscreen = false;
        widget.sessionStore.scopeWorkspace(workspaceKey);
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

  /// Opens a live Agent chosen in `NAV-TRIAGE`: Portrait ->
  /// Fullscreen, Landscape / Tablet -> stage focus in the current mode
  /// (in `TAB-DUAL-TERM` it replaces the right pane), with conflicting scopes cleared and
  /// `activeEntityView = agents` (`NAV.md` §2.5, §4.2).
  void _openLiveAgent(BlockedAgentItem item, {required bool requireBlocked}) {
    final currentMode = resolveFeedLayoutMode(MediaQuery.sizeOf(context));
    if (!canOpenLiveAgent(
      widget.sessionStore,
      widget.machineController,
      item,
      requireBlocked: requireBlocked,
    )) {
      return;
    }
    final currentPane = widget.sessionStore
        .stateFor(item.machine.id)!
        .snapshot!
        .paneById(item.pane.paneId)!;
    final targetWsKey = WorkspaceKey(item.machine.id, currentPane.workspaceId);
    if (widget.sessionStore.scopedWorkspaceKey != null &&
        widget.sessionStore.scopedWorkspaceKey != targetWsKey) {
      widget.sessionStore.setScopedWorkspace(null);
    }
    // Every live row resets the filter to `all`, matching or not (`NAV.md` §4.2).
    if (widget.sessionStore.agentStatusFilter != AgentStatusFilter.all) {
      widget.sessionStore.setAgentStatusFilter(AgentStatusFilter.all);
    }
    widget.sessionStore.setHostScope(item.machine.id);
    final keepLandscapeFull =
        currentMode == FeedLayoutMode.landscapeSplit &&
        _landscapeFullTerm &&
        _terminalRoute != null;
    _replaceTerminal =
        _terminalRoute != null &&
        (currentMode == FeedLayoutMode.singleColumn || keepLandscapeFull);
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
      if (!keepLandscapeFull) {
        _landscapeFullTerm = false;
        _openedFromFullscreen = false;
      }
      widget.sessionStore.setEntityView(FeedEntityView.agents);
      widget.sessionStore.setFocusedDetailPane(item.key);
    }
  }

  void _openWorkspacePane(PaneKey paneKey) {
    final currentMode = resolveFeedLayoutMode(MediaQuery.sizeOf(context));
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
        (_tabletDualMode ||
            activeHostScope == null ||
            focusedKey.machineId == activeHostScope)) {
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
    if (_layoutDeferred) return;
    if (previousMode != null &&
        previousMode != mode &&
        _terminalRoute != null) {
      _layoutDeferred = deferNavigation(_navigator!, _terminalRoute, () {
        _layoutDeferred = false;
        if (mounted) setState(() {});
      });
      if (_layoutDeferred) return;
    }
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
    final requestedMode = resolveFeedLayoutMode(size);
    _handleLayoutModeTransition(requestedMode);
    final mode = _lastLayoutMode ?? requestedMode;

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
    _allAgentsNow = allCrossEntity;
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
            (_tabletDualMode ||
                activeHostScope == null ||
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
    final rightTombstone = (_tabletDualMode && rightKeyForTombstone != null)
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
    // A pane that left the switcher's set keeps its position until the user
    // leaves Fullscreen (a rotation to Landscape / Tablet and back is not leaving).
    if (!_openedFromFullscreen) {
      _switcherMaster = const <PaneKey>[];
      _switcherRetained = <PaneKey>{};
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

    final inputs = _headerInputs(
      allCrossEntity: allCrossEntity,
      activeHostScope: activeHostScope,
      focusedAgent: focusedAgent,
      focusedTombstone: focusedTombstone,
      dualReady: effectiveTabletDual,
    );
    Widget screen(BuildContext viewport, {required bool terminal}) =>
        FeedResyncShortcut(
          sessionStore: widget.sessionStore,
          child: HerdrScaffold(
            appBar: _selectHeader(viewport, mode, inputs, terminal: terminal)(
              viewport,
              null,
              _onHeaderCell,
            ),
            body: _buildBody(
              viewport,
              mode: mode,
              hostScopeUnfiltered: hostScopeUnfiltered,
              hostScopeEntityGroups: hostScopeEntityGroups,
              scopedEntityGroups: scopedEntityGroups,
              scopedUnfilteredGroups: scopedUnfilteredGroups,
              activeCandidates: activeCandidates,
              otherCandidates: otherCandidates,
              effectiveLandscapeFull: terminal && effectiveLandscapeFull,
              effectiveTabletDual: terminal && effectiveTabletDual,
              focusedAgent: focusedAgent,
              focusedTombstone: focusedTombstone,
              rightAgent: rightAgent,
              rightTombstone: rightTombstone,
              fullscreenAgent: terminal ? fullscreenAgent : null,
              fullscreenTombstone: terminal ? fullscreenTombstone : null,
            ),
          ),
        );

    if (!_rotationSyncScheduled && !_layoutDeferred) {
      final paneKeys = [
        if (hasActiveFullscreen) fullscreenKey,
        if (effectiveLandscapeFull || effectiveTabletDual) focusedAgent?.key,
        if (effectiveTabletDual) rightAgent?.key,
      ];
      _connectedTerminalPanes = {
        for (final key in paneKeys.nonNulls)
          if (widget.machineController.stateFor(key.machineId).phase ==
              ConnectionPhase.connected)
            key,
      };
      final needsTerminal =
          hasActiveFullscreen || effectiveLandscapeFull || effectiveTabletDual;
      _nextTerminalMode = needsTerminal ? mode : null;
      _nextTerminalBody = needsTerminal
          ? (ctx) => screen(ctx, terminal: true)
          : null;
      if (_terminalRoute != null || needsTerminal) _scheduleTerminalSync();
    }
    return screen(context, terminal: false);
  }

  void _back() => unawaited(_navigator?.maybePop());

  void _scheduleTerminalSync() {
    if (_syncTerminalScheduled || _terminalDeferred || !mounted) return;
    _syncTerminalScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncTerminalScheduled = false;
      if (mounted) _syncTerminalRoute();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _syncTerminalRoute() {
    final nav = _navigator!;
    final old = _terminalRoute;
    _terminalDeferred = deferNavigation(nav, old, () {
      _terminalDeferred = false;
      _scheduleTerminalSync();
    });
    if (_terminalDeferred || _rotationSyncScheduled || _layoutDeferred) return;
    if (_terminalDisconnected) {
      _leaveTerminal();
      if (old?.isActive == true) nav.removeRoute(old!);
      return;
    }
    final mode = _nextTerminalMode;
    final body = _nextTerminalBody;
    if (mode == null || body == null) {
      _terminalRoute = null;
      _terminalBody = null;
      _replaceTerminal = false;
      if (old?.isActive == true) {
        nav.removeRoute(old!);
        _refreshOverlayHeaders();
      }
      _scheduleFocusedModalCheck();
      return;
    }
    if (old == null && (_feedSheetOpen || !_isCurrent)) return;
    if (old != null &&
        old.settings.name == '/feed/terminal/${mode.name}' &&
        !_replaceTerminal) {
      _terminalBody!.value = body;
      return;
    }
    _replaceTerminal = false;
    final viewport = ValueNotifier<WidgetBuilder>(body);
    late final FeedTerminalRoute route;
    route = FeedTerminalRoute(
      mode: mode.name,
      onExit: () {
        if (identical(_terminalRoute, route)) _leaveTerminal();
      },
      onDiscard: _leaveTerminal,
      onNextRouteChanged: _scheduleFocusedModalCheck,
      builder: (context) => ValueListenableBuilder<WidgetBuilder>(
        valueListenable: viewport,
        builder: (context, buildViewport, _) => buildViewport(context),
      ),
    );
    _terminalRoute = route;
    _terminalBody = viewport;
    if (old == null) {
      unawaited(nav.push(route));
    } else {
      nav.replace(oldRoute: old, newRoute: route);
    }
    unawaited(route.completed.whenComplete(viewport.dispose));
    _refreshOverlayHeaders();
    _scheduleFocusedModalCheck();
  }

  void _leaveTerminal() {
    _terminalRoute = null;
    _terminalBody = null;
    _terminalDisconnected = false;
    _connectedTerminalPanes = const {};
    _nextTerminalMode = null;
    _nextTerminalBody = null;
    _replaceTerminal = false;
    _openedFromFullscreen = false;
    _landscapeFullTerm = false;
    if (_tabletDualMode) {
      _restoreLeftScopeBeforeExitingDual(_lastHeaderInputs?.focusedAgent);
      _exitTabletDualMode();
    }
    widget.sessionStore.setFullscreenPane(null);
    if (mounted) setState(() {});
    _scheduleFocusedModalCheck();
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

  void _onHeaderCell(FeedHeaderCell cell) {
    switch (cell) {
      case FeedHeaderCell.back:
        _back();
      case FeedHeaderCell.triage:
        unawaited(_openBlockedTriage());
    }
  }

  /// Builds the one header of the current layout (`NAV.md` §4.0 *Header per
  /// screen*) and remembers how to redraw it for a sheet opened over it.
  /// What the header of any layout is drawn from, resolved once per build
  /// without regard to the layout, so [_liveHeader] can redraw it after a
  /// resize with the same rules as [_buildTopBar].
  _HeaderInputs _headerInputs({
    required List<ResolvedFeedAgent> allCrossEntity,
    required String? activeHostScope,
    required ResolvedFeedAgent? focusedAgent,
    required ClosedPaneTombstone? focusedTombstone,
    required bool dualReady,
  }) {
    final key = widget.sessionStore.fullscreenPaneKey;
    final scopedKey =
        key != null &&
            (activeHostScope == null || key.machineId == activeHostScope)
        ? key
        : null;
    final tomb = scopedKey == null
        ? null
        : widget.sessionStore.closedPaneTombstones[scopedKey];
    final inputs = _HeaderInputs(
      focusedAgent: focusedAgent,
      focusedTombstone: focusedTombstone,
      fullscreenAgent: scopedKey == null || tomb != null
          ? null
          : allCrossEntity.where((a) => a.key == scopedKey).firstOrNull,
      fullscreenTombstone: tomb,
      dualReady: dualReady,
    );
    final previous = _lastHeaderInputs;
    _lastHeaderInputs = inputs;
    if (previous != null && !previous.sameAs(inputs)) _refreshOverlayHeaders();
    return inputs;
  }

  _HeaderInputs? _lastHeaderInputs;

  @visibleForTesting
  int get overlayHeaderContextCount => _overlayHeaderContexts.length;

  /// Contexts of the headers drawn over open sheets, redrawn when the inputs
  /// above change after the overlay already built with the previous ones.
  final Map<BuildContext, Route<dynamic>> _overlayHeaderContexts =
      <BuildContext, Route<dynamic>>{};

  /// Remembers [ctx] until its sheet's route is fully dismissed.
  void _watchOverlayHeader(BuildContext ctx) {
    if (_overlayHeaderContexts.containsKey(ctx)) return;
    final route = ModalRoute.of(ctx);
    final animation = route?.animation;
    if (route == null || animation == null) return;
    _overlayHeaderContexts[ctx] = route;
    void onStatus(AnimationStatus status) {
      if (status != AnimationStatus.dismissed) return;
      animation.removeStatusListener(onStatus);
      _overlayHeaderContexts.removeWhere((_, r) => identical(r, route));
    }

    animation.addStatusListener(onStatus);

    // `removeRoute` (a resize or a lock closing the sheet) disposes the route
    // without the exit animation: drop its dead contexts once it is gone.
    unawaited(
      route.completed.whenComplete(
        () => WidgetsBinding.instance.endOfFrame.then((_) {
          _overlayHeaderContexts.removeWhere(
            (c, r) => identical(r, route) && !c.mounted,
          );
        }),
      ),
    );
  }

  void _refreshOverlayHeaders() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _overlayHeaderContexts.removeWhere((c, _) => !c.mounted);
      for (final c in _overlayHeaderContexts.keys) {
        (c as Element).markNeedsBuild();
      }
    });
  }

  FeedHeaderBuilder _selectHeader(
    BuildContext context,
    FeedLayoutMode mode,
    _HeaderInputs inputs, {
    required bool terminal,
  }) {
    if (terminal &&
        mode == FeedLayoutMode.singleColumn &&
        (inputs.fullscreenAgent != null ||
            inputs.fullscreenTombstone != null)) {
      return _fullscreenHeader(
        context,
        agent: inputs.fullscreenAgent,
        tombstone: inputs.fullscreenTombstone,
      );
    }
    if (terminal &&
        mode == FeedLayoutMode.landscapeSplit &&
        _landscapeFullTerm) {
      return _landscapeFullHeader(
        context,
        agent: inputs.focusedAgent,
        tombstone: inputs.focusedTombstone,
      );
    }
    return (ctx, open, onCell) => FeedTopBar(
      sessionStore: widget.sessionStore,
      machineController: widget.machineController,
      compact: isHerdrLandscape(ctx),
      open: open,
      onCell: onCell,
    );
  }

  /// A sheet redraws the header of its current underlying route after a resize.
  PreferredSizeWidget _liveHeader(
    BuildContext ctx,
    FeedHeaderCell? open,
    ValueChanged<FeedHeaderCell> onCell,
  ) {
    _watchOverlayHeader(ctx);
    final mode = resolveFeedLayoutMode(MediaQuery.sizeOf(ctx));
    final inputs = _lastHeaderInputs;
    if (inputs == null) {
      return FeedTopBar(
        sessionStore: widget.sessionStore,
        machineController: widget.machineController,
        compact: isHerdrLandscape(ctx),
        open: open,
        onCell: onCell,
      );
    }
    return _selectHeader(
      ctx,
      mode,
      inputs,
      terminal: _terminalRoute?.settings.name == '/feed/terminal/${mode.name}',
    )(ctx, open, onCell);
  }

  Widget _triageCell({
    required bool compact,
    required FeedHeaderCell? open,
    required ValueChanged<FeedHeaderCell> onCell,
  }) => feedTriageCell(
    widget.sessionStore,
    compact: compact,
    open: open,
    onCell: onCell,
  );

  /// Fullscreen terminal header (`TERM-*`, `NAV.md` §4.2): back chevron,
  /// `HerdrTerminalTitle`, the terminal's header actions (none until `TRM`
  /// supplies `terminalHeaderActionsBuilder`) and `!N`. The title is centered
  /// on the bar's full width, so a wider trailing cell never shifts it.
  FeedHeaderBuilder _fullscreenHeader(
    BuildContext context, {
    required ResolvedFeedAgent? agent,
    required ClosedPaneTombstone? tombstone,
  }) {
    // Drawn again by a sheet's overlay: the title, tone and bar height follow
    // the live pane and the live orientation, not what they were at open.
    return (ctx, open, onCell) {
      final live = agent == null
          ? null
          : (_allAgentsNow.where((a) => a.key == agent.key).firstOrNull ??
                agent);
      final closedNow = live == null
          ? null
          : widget.sessionStore.closedPaneTombstones[live.key];
      final String name;
      final String? subtitle;
      final HerdrTone tone;
      final HerdrAgentGlyph? glyph;
      var actions = const <Widget>[];
      if (live != null && closedNow == null) {
        final t = widget.machineController.stateFor(live.machine.id);
        final hostLive = isHostLive(t, live.sessionState);
        name = live.displayName;
        subtitle =
            '${live.machine.name} · #${live.workspace.number} ${live.workspace.label}';
        tone = hostLive && live.isAgent
            ? toneForAgentStatus(live.pane.agentStatus)
            : HerdrTone.neutral;
        glyph = live.agentGlyph;
        actions = _resolveHeaderActions(
          ctx,
          agent: live,
          streamState:
              widget.paneStreamCoordinator?.slotStateFor(live.key) ??
              const PaneStreamSlotState(),
          isLandscape: false,
          isFullScreen: true,
          isDualPane: false,
          isMultiOpen: false,
          onFold: () {
            _openedFromFullscreen = false;
            widget.sessionStore.setFullscreenPane(null);
          },
        );
      } else {
        final tomb = closedNow ?? tombstone!;
        name = tomb.displayName;
        subtitle = tomb.workspaceLabel != null
            ? '${tomb.hostShortName} · ${tomb.workspaceLabel}'
            : tomb.hostShortName;
        tone = HerdrTone.warn;
        glyph = glyphForTombstone(tomb);
      }
      final compact = isHerdrLandscape(ctx);
      return HerdrTopBar(
        compact: compact,
        leading: [
          HerdrBackButton(
            compact: compact,
            onPressed: () => onCell(FeedHeaderCell.back),
          ),
        ],
        title: HerdrTerminalTitle(
          name: name,
          subtitle: subtitle,
          tone: tone,
          glyph: glyph,
        ),
        trailing: [
          ...actions,
          if (widget.machineController.isFeedAvailable)
            _triageCell(compact: compact, open: open, onCell: onCell),
        ],
      );
    };
  }

  /// `LAND-TERM-FULL` header (`NAV.md` §4.3): back chevron (restores the split
  /// rail), `HerdrPaneTitle` (status chip, agent icon on Agents, verbatim title,
  /// `HOST <short>`, `WS <ws>`; all inert), the terminal's header actions (none
  /// until `TRM`) and `!N`. A degraded stream is retried on the body's meta line.
  FeedHeaderBuilder _landscapeFullHeader(
    BuildContext context, {
    required ResolvedFeedAgent? agent,
    required ClosedPaneTombstone? tombstone,
  }) {
    // Drawn again by a sheet's overlay: pane status, chips, density and the
    // pane itself (it may have closed meanwhile) follow the live state.
    return (ctx, open, onCell) {
      final live = agent == null
          ? null
          : (_allAgentsNow.where((a) => a.key == agent.key).firstOrNull ??
                agent);
      final closed = live == null
          ? null
          : widget.sessionStore.closedPaneTombstones[live.key];
      final String label;
      final Widget statusChip;
      final HerdrAgentGlyph? glyph;
      var chips = const <Widget>[];
      var actions = const <Widget>[];
      final compact = isHerdrLandscape(ctx);
      if (live != null && closed == null) {
        final streamState =
            widget.paneStreamCoordinator?.slotStateFor(live.key) ??
            const PaneStreamSlotState();
        label = live.displayName;
        glyph = live.agentGlyph;
        statusChip = HerdrChip(
          tone: live.isStale
              ? HerdrTone.neutral
              : toneForAgentStatus(live.pane.agentStatus),
          label: shortStatusLabel(live.pane.agentStatus),
        );
        chips = [
          HerdrChip(
            tone: HerdrTone.neutral,
            label: 'HOST',
            value: live.machine.name,
          ),
          HerdrChip(
            tone: HerdrTone.accent,
            label: 'WS',
            value: compactWorkspaceTabLabel(live.workspace),
          ),
        ];
        actions = _resolveHeaderActions(
          ctx,
          agent: live,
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
      } else {
        final tomb = closed ?? tombstone!;
        label = tomb.displayName;
        glyph = glyphForTombstone(tomb);
        statusChip = const HerdrChip(tone: HerdrTone.danger, label: 'CLOSED');
      }
      return HerdrTopBar(
        compact: compact,
        leading: [
          HerdrBackButton(
            compact: compact,
            onPressed: () => onCell(FeedHeaderCell.back),
          ),
        ],
        title: HerdrPaneTitle(
          label: label,
          leading: glyph == null
              ? statusChip
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    statusChip,
                    const SizedBox(width: 5),
                    HerdrAgentIcon(glyph: glyph, selected: true),
                  ],
                ),
          chips: chips,
        ),
        trailing: [
          ...actions,
          if (widget.machineController.isFeedAvailable)
            _triageCell(compact: compact, open: open, onCell: onCell),
        ],
      );
    };
  }

  AnimatedSwitcherLayoutBuilder _frozenLayoutBuilder({
    required bool reduceMotion,
    bool freezeOutgoingScroll = false,
  }) =>
      (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: [
          // AnimatedSwitcher keeps each child's original controller duration.
          if (!reduceMotion)
            for (final child in previousChildren)
              IgnorePointer(
                key: child.key != null ? ValueKey<Key?>(child.key) : null,
                child: ExcludeSemantics(
                  child: freezeOutgoingScroll
                      ? _FeedScrollActivity(active: false, child: child)
                      : child,
                ),
              ),
          if (currentChild != null)
            IgnorePointer(
              key: currentChild.key != null
                  ? ValueKey<Key?>(currentChild.key)
                  : null,
              ignoring: false,
              child: ExcludeSemantics(
                excluding: false,
                child: freezeOutgoingScroll
                    ? _FeedScrollActivity(active: true, child: currentChild)
                    : currentChild,
              ),
            ),
        ],
      );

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
    final Widget content;
    if (mode == FeedLayoutMode.singleColumn) {
      content = fullscreenAgent != null || fullscreenTombstone != null
          ? _buildPortraitFullscreenView(
              context,
              activeCandidates: activeCandidates,
              fullscreenAgent: fullscreenAgent,
              fullscreenTombstone: fullscreenTombstone,
            )
          : _buildFeedColumn(
              context,
              mode: mode,
              hostScopeUnfiltered: hostScopeUnfiltered,
              hostScopeEntityGroups: hostScopeEntityGroups,
              scopedEntityGroups: scopedEntityGroups,
              selectedKey: null,
              stagedLeftTombstoneKey: null,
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
        onFold: _back,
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
      final showHostChip = widget.machineController.machines.length > 1;

      final Widget? layoutControl;
      if (isLandscape) {
        layoutControl = focusedAgent == null
            ? null
            : HerdrTopBarIconCell(
                icon: HerdrIconName.openInFull,
                semanticLabel: 'Expand terminal full width',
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
          FeedSplitRail(
            key: const ValueKey<String>('feed_rail'),
            viewport: isLandscape
                ? FeedSplitViewport.landscape
                : FeedSplitViewport.tablet,
            children: [Expanded(child: feedColumn)],
          ),
          Expanded(
            child: FeedPaneColumn(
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
                    trailing: const HerdrActionCue(
                      label: 'JUMP',
                      accent: true,
                      icon: HerdrIconName.caretRight,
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
      inset: 8,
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
                child: FeedPaneColumn(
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
                        layoutControl: HerdrTopBarIconCell(
                          icon: HerdrIconName.openInFull,
                          semanticLabel: 'Focus left pane',
                          onPressed: () {
                            _restoreLeftScopeBeforeExitingDual(leftAgent);
                            _exitTabletDualMode();
                          },
                        ),
                        onFoldTombstone: () {
                          if (leftTombstone != null) {
                            if (rightAgent != null) {
                              final scopedWs =
                                  widget.sessionStore.scopedWorkspaceKey;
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
                            widget.sessionStore.dismissTombstone(
                              leftTombstone.key,
                            );
                            _exitTabletDualMode();
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: FeedPaneColumn(
                  startRule: true,
                  children: [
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
                        layoutControl: HerdrTopBarIconCell(
                          icon: HerdrIconName.close,
                          semanticLabel: 'Close right pane',
                          onPressed: () {
                            _restoreLeftScopeBeforeExitingDual(leftAgent);
                            _exitTabletDualMode();
                          },
                        ),
                        onFoldTombstone: () {
                          if (rightTombstone != null) {
                            widget.sessionStore.dismissTombstone(
                              rightTombstone.key,
                            );
                          }
                          _restoreLeftScopeBeforeExitingDual(leftAgent);
                          _exitTabletDualMode();
                        },
                      ),
                    ),
                  ],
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
    final hostTransport = widget.machineController.stateFor(agent.machine.id);
    final isLive = isHostLive(hostTransport, agent.sessionState);
    final isSyncing =
        hostTransport.phase == ConnectionPhase.connected &&
        agent.sessionState.syncPhase == SessionSyncPhase.syncing;
    // A header with its own `STREAM DEGRADED` chip (inline accordion, stage)
    // retries from there; Fullscreen and `LAND-TERM-FULL` have none, so the
    // meta line carries the state and the tap (`NAV.md` §4.2, §4.4).
    return FeedPanePreviewBody(
      agent: agent,
      previewState: _previewController.stateFor(agent.key),
      isHostLive: isLive,
      isHostSyncing: isSyncing,
      isMultiOpen: isMultiOpen,
      streamDegraded: isFullScreen && streamState.isDegraded,
      onRetryStream: () => widget.paneStreamCoordinator?.retryStream(agent.key),
      onRetry: () => _previewController.refresh(agent.key),
    );
  }

  /// The panes the Fullscreen switcher steps through: [candidates], plus the
  /// open pane itself when it fell out of them (a filter or status change, a
  /// workspace move), kept at the position it last had until the user leaves
  /// Fullscreen (`NAV.md` §4.2).
  List<ResolvedFeedAgent> _switcherPanes(
    List<ResolvedFeedAgent> candidates,
    ResolvedFeedAgent open,
  ) {
    if (!candidates.any((a) => a.key == open.key)) {
      _switcherRetained = {..._switcherRetained, open.key};
    }
    // The candidates are the spine; every other pane seen so far keeps its
    // place next to its eligible neighbours ([mergeSwitcherOrder]), so a pane
    // that left and came back is where it last was.
    final master = mergeSwitcherOrder(_switcherMaster, [
      for (final a in candidates) a.key,
    ]);
    for (final key in _switcherRetained) {
      if (!master.contains(key)) master.add(key);
    }
    _switcherMaster = master;
    final byKey = {for (final a in candidates) a.key: a};
    final list = <ResolvedFeedAgent>[];
    for (final key in master) {
      final agent =
          byKey[key] ??
          (!_switcherRetained.contains(key)
              ? null
              : key == open.key
              ? open
              : _allAgentsNow
                    .where((a) => a.key == key && a.isAgent == open.isAgent)
                    .firstOrNull);
      if (agent != null) list.add(agent);
    }
    return list;
  }

  Widget _buildPortraitFullscreenView(
    BuildContext context, {
    required List<ResolvedFeedAgent> activeCandidates,
    required ResolvedFeedAgent? fullscreenAgent,
    required ClosedPaneTombstone? fullscreenTombstone,
  }) {
    final reduceMotion = reduceMotionOf(context);
    if (fullscreenTombstone != null && fullscreenAgent == null) {
      // `TERM-PANE-CLOSED`: no switcher and no button, the back chevron leaves.
      return SingleChildScrollView(
        child: FeedTombstoneAccordion(
          tombstone: fullscreenTombstone,
          header: FeedTombstoneHeader.none,
        ),
      );
    }

    final agent = fullscreenAgent!;
    final panes = _switcherPanes(activeCandidates, agent);
    final idx = panes.indexWhere((a) => a.key == agent.key);
    final totalCount = panes.length;
    final ResolvedFeedAgent? prevAgent = totalCount > 1
        ? panes[(idx - 1 + totalCount) % totalCount]
        : null;
    final ResolvedFeedAgent? nextAgent = totalCount > 1
        ? panes[(idx + 1) % totalCount]
        : null;

    void goPrev() {
      if (prevAgent == null) return;
      setState(() {
        _fullscreenSlideDir = -1;
      });
      widget.sessionStore.openFullscreenPane(
        prevAgent.key,
        preserveStatusFilter: true,
      );
    }

    void goNext() {
      if (nextAgent == null) return;
      setState(() {
        _fullscreenSlideDir = 1;
      });
      widget.sessionStore.openFullscreenPane(
        nextAgent.key,
        preserveStatusFilter: true,
      );
    }

    final streamState =
        widget.paneStreamCoordinator?.slotStateFor(agent.key) ??
        const PaneStreamSlotState();

    final body = KeyedSubtree(
      key: ValueKey<(PaneKey, int)>((agent.key, _fullscreenSlideDir)),
      child: _buildPaneBody(
        context,
        agent: agent,
        streamState: streamState,
        isLandscape: false,
        isFullScreen: true,
        isDualPane: false,
        isMultiOpen: false,
        onFold: _back,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: _TwoFingerSwipeHost(
            onSwipePrevious: prevAgent != null ? goPrev : null,
            onSwipeNext: nextAgent != null ? goNext : null,
            child: AnimatedSwitcher(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeOutCubic,
              layoutBuilder: _frozenLayoutBuilder(reduceMotion: reduceMotion),
              transitionBuilder: (child, animation) => SlideTransition(
                position: Tween<Offset>(
                  begin: Offset(_fullscreenSlideDir * 0.18, 0),
                  end: Offset.zero,
                ).animate(animation),
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: body,
            ),
          ),
        ),
        FeedAgentSwitcher(
          label: '${agent.isAgent ? 'AGENT' : 'SHELL'} ${idx + 1}/$totalCount',
          previousName: prevAgent?.displayName,
          nextName: nextAgent?.displayName,
          onPrevious: prevAgent != null ? goPrev : null,
          onNext: nextAgent != null ? goNext : null,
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
    final isPortrait = mode == FeedLayoutMode.singleColumn;
    final reduceMotion = reduceMotionOf(context);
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

    // `NAV-HOME-EMPTY`: pinned footer `RESYNC` (disabled when no host in scope
    // is eligible) + `HOSTS` (`NAV.md` §4.2).
    final resyncTargets = widget.sessionStore.resyncEligibleMachineIds(
      hostScope: activeHostScope,
    );
    final emptyLiveFooter = HerdrFooterBar(
      compact: isLandscape,
      actions: [
        HerdrSecondaryButton(
          label: 'MANAGE HOSTS',
          expanded: true,
          onPressed: widget.onOpenHosts,
        ),
        if (resyncTargets.isEmpty)
          const HerdrDisabledButton(label: 'RESYNC', expanded: true)
        else
          HerdrPrimaryButton(
            label: 'RESYNC',
            expanded: true,
            onPressed: () => _resyncScope(activeHostScope),
          ),
      ],
    );

    final entitySwitchBar = showEntitySwitch
        ? HerdrEntitySwitchBar(
            leftLabel: 'AGENTS (${widget.sessionStore.liveAgentsCount})',
            rightLabel: 'SHELLS (${entityCounts.shells})',
            leftActive: activeView == FeedEntityView.agents,
            compact: isLandscape,
            leftSemanticLabel:
                'Agents (${widget.sessionStore.liveAgentsCount})',
            rightSemanticLabel: 'Shells (${entityCounts.shells})',
            onSelectLeft: () => onSelectEntityView(FeedEntityView.agents),
            onSelectRight: () => onSelectEntityView(FeedEntityView.shells),
          )
        : null;
    final scopedChrome = scopedWsHostGroup != null && scopedWsGroup != null
        ? _buildScopedWorkspaceHeaderAndStrip(
            context,
            mode: mode,
            hostGroup: scopedWsHostGroup,
            wsGroup: scopedWsGroup,
            activeView: activeView,
          )
        : const <Widget>[];
    final pinnedChrome = <Widget>[?entitySwitchBar, ...scopedChrome];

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
      if (!isPortrait) {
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
      buildChild, {
      bool fadeSlivers = false,
    }) {
      if (!showEntitySwitch) {
        return buildChild(null, null);
      }
      final viewKey = ValueKey<String>(
        activeView == FeedEntityView.agents
            ? 'feed_list_agents_view'
            : 'feed_list_shells_view',
      );
      return AnimatedSwitcher(
        // Reset an in-flight folded list or rail fade on a motion change.
        key: !isPortrait || fadeSlivers ? ValueKey(reduceMotion) : null,
        duration: reduceMotion ? Duration.zero : herdrEntitySwitchDuration,
        switchInCurve: herdrEntitySwitchCurve,
        switchOutCurve: herdrEntitySwitchCurve,
        layoutBuilder: _frozenLayoutBuilder(
          reduceMotion: reduceMotion,
          freezeOutgoingScroll: !isPortrait || fadeSlivers,
        ),
        transitionBuilder: (child, animation) => fadeSlivers
            ? _FoldedListFade(animation: animation, child: child)
            : FadeTransition(opacity: animation, child: child),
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
        // If both tabs keep the workspace scope, size the fold for the taller
        // Agents chrome so switching tabs keeps the same scroll layout.
        final reservePortraitAgentFilter =
            isPortrait &&
            !showFilterStrip &&
            scopedWsGroup != null &&
            entityCounts.agents > 0 &&
            entityCounts.shells > 0;
        final bannerFoldHeight =
            maxBannerHeight -
            (reservePortraitAgentFilter ? HerdrSizes.tier1 : 0.0);

        // Fold chrome/banners into one CustomScrollView whenever space is too
        // short to keep compact chrome pinned or give banners >= 64dp.
        final foldIntoScroll =
            (pinnedChrome.isNotEmpty && constraints.maxHeight < 110) ||
            (bannerWidgets.isNotEmpty && bannerFoldHeight < 64.0);
        final foldStorageKey = PageStorageKey<String>(
          '${listStorageKey.value}_folded',
        );
        if (foldIntoScroll) {
          Widget foldedScrollView(List<Widget> slivers, {bool active = true}) =>
              _pullToRefresh(
                CustomScrollView(
                  key: foldStorageKey,
                  controller: !isPortrait && showEntitySwitch
                      ? _railScrollController
                      : null,
                  // Only the active portrait viewport owns the primary scroll.
                  primary: isPortrait && active,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: slivers,
                ),
              );
          Widget trackFoldedScroll(
            Widget scrollView, {
            Key? scrollKey,
            bool active = true,
          }) => NotificationListener<ScrollNotification>(
            key: scrollKey,
            onNotification: (notification) {
              final scrollContext = notification.context;
              if (active &&
                  notification.depth == 0 &&
                  notification.metrics.axis == Axis.vertical &&
                  scrollContext != null) {
                PageStorage.maybeOf(scrollContext)
                    ?.writeState(scrollContext, notification.metrics.pixels);
                if (isPortrait) {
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
                if (active &&
                    notification.depth == 0 &&
                    notification.metrics.axis == Axis.vertical) {
                  PageStorage.maybeOf(notification.context)?.writeState(
                    notification.context,
                    notification.metrics.pixels,
                  );
                }
                return false;
              },
              child: scrollView,
            ),
          );

          if (entitySwitchBar != null) {
            return wrapScrollList((scrollKey, accordionKeys) {
              // Losing scroll activity can rebuild the outgoing chrome after
              // the store has switched tabs. Keep that tab's list as built.
              final list = SliverMainAxisGroup(
                slivers: buildSliversForOwner(accordionKeys),
              );
              return Builder(
                builder: (context) {
                  final fade = context
                      .dependOnInheritedWidgetOfExactType<_FoldedListFade>()!;
                  final activity = context
                      .dependOnInheritedWidgetOfExactType<
                        _FeedScrollActivity
                      >()!;
                  final scrollView = foldedScrollView([
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Keep one live switch bar as the scroll views trade
                          // places, so its underline can keep animating.
                          if (activity.active)
                            KeyedSubtree(
                              key: _foldedEntitySwitchKey,
                              child: entitySwitchBar,
                            )
                          else
                            SizedBox(height: entitySwitchHeight),
                          Visibility(
                            visible: activity.active,
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSize: true,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [...scopedChrome, ...bannerWidgets],
                            ),
                          ),
                        ],
                      ),
                    ),
                    SliverFadeTransition(opacity: fade.animation, sliver: list),
                    if (showEmptyLive && activity.active)
                      SliverToBoxAdapter(child: emptyLiveFooter),
                  ], active: activity.active);
                  return isPortrait
                      ? trackFoldedScroll(
                          scrollView,
                          scrollKey: scrollKey,
                          active: activity.active,
                        )
                      : scrollView;
                },
              );
            }, fadeSlivers: true);
          }

          return wrapWithViewportOwner(
            ownerKey: ValueKey<String>(
              activeView == FeedEntityView.agents
                  ? 'vp_fold_agents'
                  : 'vp_fold_shells',
            ),
            builder: (_, scrollKey, accordionKeys) => trackFoldedScroll(
              foldedScrollView([
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [...pinnedChrome, ...bannerWidgets],
                  ),
                ),
                ...buildSliversForOwner(accordionKeys),
                if (showEmptyLive) SliverToBoxAdapter(child: emptyLiveFooter),
              ]),
              scrollKey: scrollKey,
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
              child: wrapScrollList((scrollKey, accordionKeys) {
                final scrollView = _pullToRefresh(
                  CustomScrollView(
                    key: listStorageKey,
                    controller: isPortrait ? null : _railScrollController,
                    primary: isPortrait,
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: buildSliversForOwner(accordionKeys),
                  ),
                );
                if (!isPortrait) return scrollView;
                return NotificationListener<ScrollNotification>(
                  key: scrollKey,
                  onNotification: (notification) {
                    final scrollContext = notification.context;
                    if (notification.depth == 0 &&
                        notification.metrics.axis == Axis.vertical &&
                        scrollContext != null) {
                      PageStorage.maybeOf(
                        scrollContext,
                      )?.writeState(scrollContext, notification.metrics.pixels);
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
                    child: scrollView,
                  ),
                );
              }),
            ),
            if (showEmptyLive) emptyLiveFooter,
          ],
        );
      },
    );
  }

  /// Pull-to-refresh of a feed list or rail: manual Resync of the eligible
  /// hosts in scope (`NAV.md` §2.1); keeps SSH and Channel 2.
  Widget _pullToRefresh(Widget scrollView) => RefreshIndicator(
    onRefresh: () => widget.sessionStore.resyncScope(
      hostScope: widget.sessionStore.activeHostScope,
    ),
    child: scrollView,
  );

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
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const HerdrRowChevron(),
            HerdrTopBarIconCell(
              icon: HerdrIconName.close,
              compact: isLandscape,
              semanticLabel: 'Clear workspace scope',
              onPressed: widget.sessionStore.clearWorkspaceScope,
            ),
          ],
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
            inset: 8,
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
            inset: 8,
            tone: HerdrTone.danger,
            title: 'SESSION SYNC FAILED',
            message: _formatSyncErrorMessage(first.sessionState.syncError),
          ),
        ];
      }
      final anyStale = nonLiveHosts.any((g) => g.sessionState.snapshot != null);
      return [
        HerdrBanner(
          inset: 8,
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
          inset: 8,
          tone: HerdrTone.warn,
          title: 'SYNCING LIVE SESSION · ${first.machine.name}…',
          message: hasPrior
              ? 'Channel 2 ready (256-event ring buffer armed). Retaining prior snapshot until commit…'
              : 'Channel 2 ready (256-event ring buffer armed). Fetching initial session snapshot…',
          onTap: () => widget.onOpenDiagnostics?.call(first.machine),
          trailing: const HerdrActionCue(
            label: 'DETAILS',
            accent: true,
            icon: HerdrIconName.caretRight,
          ),
        ),
      ];
    }

    if (_allSyncError(nonLiveHosts)) {
      final hasCache = first.sessionState.snapshot != null;
      return [
        HerdrBanner(
          inset: 8,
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
              : const HerdrActionCue(
                  label: 'DETAILS',
                  accent: true,
                  icon: HerdrIconName.caretRight,
                ),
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
        inset: 8,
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
        inset: 8,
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
      inset: 8,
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
    final reduceMotion = reduceMotionOf(context);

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
                      label: 'MANAGE HOSTS',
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
                    style: tokens.monoM.copyWith(
                      color: tokens.fg,
                      fontWeight: FontWeight.w700,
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
          child: Padding(
            padding: const EdgeInsets.all(HerdrSpacing.space12),
            child: Align(
              alignment: Alignment.topCenter,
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
                      const SizedBox(height: HerdrSpacing.space12),
                      Text(
                        'No open workspaces on active hosts',
                        style: tokens.monoL.copyWith(
                          color: tokens.fg,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: HerdrSpacing.space12),
                      Text(
                        'Create a workspace in Herdr on your desktop/server, or trigger a manual resync.',
                        style: tokens.textM.copyWith(
                          color: tokens.muted,
                          height: 1.4,
                        ),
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
              onDismiss: () => widget.sessionStore.dismissTombstone(tomb.key),
            ),
          );
        } else {
          items.add(
            HerdrBanner(
              inset: 8,
              tone: HerdrTone.warn,
              title: 'PANE CLOSED ON HOST',
              message:
                  '${tomb.displayName} (${tomb.hostShortName}${tomb.workspaceLabel != null ? ' · ${tomb.workspaceLabel}' : ''}) exited or closed. Input disabled.',
              semanticLabel: 'Dismiss closed pane ${tomb.displayName}',
              onTap: () => widget.sessionStore.dismissTombstone(tomb.key),
              trailing: const HerdrActionCue(label: 'DISMISS', accent: true),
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

    // A recovery row sits in a framed workspace card of the feed gutter, as in
    // `FEED-SYNC-ERR` (`NAV.md` §4.2).
    Widget framedInlineRow(Widget row) => Padding(
      padding: EdgeInsets.fromLTRB(
        isLandscape ? HerdrSpacing.space6 : HerdrSpacing.space8,
        isLandscape ? HerdrSpacing.space8 : HerdrSpacing.space10,
        isLandscape ? HerdrSpacing.space6 : HerdrSpacing.space8,
        isLandscape ? HerdrSpacing.space8 : HerdrSpacing.space10,
      ),
      child: HerdrWorkspaceGroup(
        header: const SizedBox.shrink(),
        children: [row],
      ),
    );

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
          framedInlineRow(
            HerdrCliRow(
              tone: HerdrTone.danger,
              compact: isLandscape,
              leadingChips: const [
                HerdrChip(tone: HerdrTone.danger, label: 'SYNC ERR'),
              ],
              title: hostGroup.machine.name,
              subtitle: 'Channel 2 armed · awaiting Resync (SSH kept alive)',
              trailing: const HerdrActionCue(
                label: 'RESYNC',
                accent: true,
                icon: HerdrIconName.caretRight,
              ),
              onTap: () => unawaited(
                widget.sessionStore.resyncMachine(hostGroup.machine.id),
              ),
            ),
          ),
        );
        return;
      }

      if (!showTopHostBanner && isOnlineSyncErrWithCache) {
        items.add(
          HerdrBanner(
            inset: 8,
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
                  duration: reduceMotion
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
              chevron: HerdrIconName.chevronDown,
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

        final hPad = isLandscape ? HerdrSpacing.space6 : HerdrSpacing.space8;
        if (!isScopedWs) {
          final topGap = items.isEmpty || items.last is! Padding
              ? (isLandscape ? HerdrSpacing.space8 : HerdrSpacing.space10)
              : 0.0;
          final bottomGap = isLandscape
              ? HerdrSpacing.space8
              : HerdrSpacing.space10;
          items.add(
            Padding(
              padding: EdgeInsets.fromLTRB(hPad, topGap, hPad, bottomGap),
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
              padding: EdgeInsets.fromLTRB(hPad, vPad, hPad, vPad),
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
        trailing: const HerdrActionCue(
          label: 'DETAILS',
          accent: true,
          icon: HerdrIconName.caretRight,
        ),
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
        subtitle: 'Channel 2 armed · awaiting Resync (SSH kept alive)',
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

class _FoldedListFade extends InheritedWidget {
  const _FoldedListFade({required this.animation, required super.child});

  final Animation<double> animation;

  @override
  bool updateShouldNotify(_FoldedListFade oldWidget) =>
      animation != oldWidget.animation;
}

class _FeedScrollActivity extends InheritedWidget {
  _FeedScrollActivity({required this.active, required Widget child})
    : super(
        child: TickerMode(enabled: active, child: child),
      );

  final bool active;

  @override
  bool updateShouldNotify(_FeedScrollActivity oldWidget) =>
      active != oldWidget.active;
}

class _RailScrollController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _RailScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _RailScrollPosition extends ScrollPositionWithSingleContext {
  _RailScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // Both rail tabs restore the same offset. A fresh position must clamp it
    // during layout when switching to a shorter list.
    if (!hasContentDimensions) {
      final clamped = pixels.clamp(minScrollExtent, maxScrollExtent);
      if (clamped != pixels) {
        correctPixels(clamped);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }

  @override
  void didUpdateScrollMetrics() {
    super.didUpdateScrollMetrics();
    saveScrollOffset();
  }

  @override
  void didUpdateScrollPositionBy(double delta) {
    super.didUpdateScrollPositionBy(delta);
    saveScrollOffset();
  }

  @override
  void saveScrollOffset() {
    // Both positions stay mounted during the fade and can reattach in either
    // order when inherited settings change. Read the current layout's marker.
    final activity = context.storageContext
        .getInheritedWidgetOfExactType<_FeedScrollActivity>();
    if (activity?.active ?? true) {
      super.saveScrollOffset();
    }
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

/// See [_FeedShellScreenState._headerInputs].
final class _HeaderInputs {
  const _HeaderInputs({
    required this.focusedAgent,
    required this.focusedTombstone,
    required this.fullscreenAgent,
    required this.fullscreenTombstone,
    required this.dualReady,
  });

  final ResolvedFeedAgent? focusedAgent;
  final ClosedPaneTombstone? focusedTombstone;
  final ResolvedFeedAgent? fullscreenAgent;
  final ClosedPaneTombstone? fullscreenTombstone;
  final bool dualReady;

  bool sameAs(_HeaderInputs o) =>
      focusedAgent?.key == o.focusedAgent?.key &&
      focusedTombstone == o.focusedTombstone &&
      fullscreenAgent?.key == o.fullscreenAgent?.key &&
      fullscreenTombstone == o.fullscreenTombstone &&
      dualReady == o.dualReady;
}

/// Whether [item]'s Agent can still be opened (host kept, live, pane and Agent
/// present, and still blocked when [requireBlocked]): checked at dispatch time,
/// by the feed and by `/hosts/manage` before it leaves for the feed.
bool canOpenLiveAgent(
  SessionStoreController store,
  MachineShellController machines,
  BlockedAgentItem item, {
  required bool requireBlocked,
}) {
  if (machines.machineById(item.machine.id) == null ||
      !store.hasLiveAgents(item.machine.id)) {
    return false;
  }
  final snapshot = store.stateFor(item.machine.id)?.snapshot;
  final pane = snapshot?.paneById(item.pane.paneId);
  if (pane == null || snapshot!.agentForPane(item.pane.paneId) == null) {
    return false;
  }
  return !requireBlocked || pane.agentStatus == AgentStatus.blocked;
}

/// Whether [machineId] is still a `NAV-TRIAGE` stale row at dispatch time (a
/// cached snapshot and a host that is not connected): checked by the feed and
/// by `/hosts/manage` before it leaves for the feed.
bool isStaleTriageHost(SessionStoreController store, String machineId) =>
    store.staleHosts.any((h) => h.machine.id == machineId);

/// The Fullscreen switcher's remembered order after a build: [spine] (the
/// eligible panes, in their current order) with every pane of [previous] that
/// is not in it placed before the nearest later pane still in the result, else
/// after the nearest earlier one, else last.
@visibleForTesting
List<PaneKey> mergeSwitcherOrder(List<PaneKey> previous, List<PaneKey> spine) {
  final master = [...spine];
  for (var i = 0; i < previous.length; i++) {
    final key = previous[i];
    if (master.contains(key)) continue;
    var at = -1;
    for (var j = i + 1; j < previous.length && at < 0; j++) {
      final k = master.indexOf(previous[j]);
      if (k >= 0) at = k;
    }
    for (var j = i - 1; j >= 0 && at < 0; j--) {
      final k = master.indexOf(previous[j]);
      if (k >= 0) at = k + 1;
    }
    master.insert(at < 0 ? master.length : at, key);
  }
  return master;
}
