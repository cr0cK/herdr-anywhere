/// Pure-Dart immutable Herdr session graph and deterministic Protocol 22 reducer (`NAV.md` §2.2).
library;

import 'package:herdr_anywhere/src/protocol/protocol.dart';

import 'pane_presentation.dart';

/// Diagnostic signals emitted alongside a pure [SessionGraph] reduction for
/// `SessionStoreController` §2.3 safeguards and §2.5 navigation survival.
final class SessionReduceSignals {
  const SessionReduceSignals({
    this.needsOrphanReconcile = false,
    this.orphanReason,
    this.workspaceStatusTriggeredId,
    this.workspaceStatusTriggeredValue,
    this.resolvedPaneStatusWorkspaceId,
    this.resolvedPaneId,
    this.paneStatusChanged = false,
    this.movedFromPaneId,
    this.movedToPaneId,
    this.movedFromWorkspaceId,
    this.movedToWorkspaceId,
    this.closedWorkspaceIds = const <String>[],
    this.removedPaneIds = const <String>[],
    this.detectedAgentPaneId,
    this.detectedAgentReleased = false,
  });

  final bool needsOrphanReconcile;
  final String? orphanReason;
  final String? workspaceStatusTriggeredId;
  final AgentStatus? workspaceStatusTriggeredValue;
  final String? resolvedPaneStatusWorkspaceId;
  final String? resolvedPaneId;
  final bool paneStatusChanged;
  final String? movedFromPaneId;
  final String? movedToPaneId;
  final String? movedFromWorkspaceId;
  final String? movedToWorkspaceId;
  final List<String> closedWorkspaceIds;
  final List<String> removedPaneIds;
  final String? detectedAgentPaneId;
  final bool detectedAgentReleased;
}

/// Immutable live session state for one Herdr host (`NAV.md` §2.1, §2.2).
final class SessionGraph {
  SessionGraph({
    required List<WorkspaceInfo> workspaces,
    required List<TabInfo> tabs,
    required List<PaneInfo> panes,
    required List<PaneLayoutSnapshot> layouts,
    required List<AgentInfo> agents,
    this.focusedWorkspaceId,
    this.focusedTabId,
    this.focusedPaneId,
    Set<String> exitedPaneIds = const <String>{},
    Map<String, String> worktreeBranchesByWorkspaceId =
        const <String, String>{},
    this.serverVersion,
  }) : workspaces = List<WorkspaceInfo>.unmodifiable(workspaces),
       tabs = List<TabInfo>.unmodifiable(tabs),
       panes = List<PaneInfo>.unmodifiable(panes),
       layouts = List<PaneLayoutSnapshot>.unmodifiable(layouts),
       agents = List<AgentInfo>.unmodifiable(agents),
       exitedPaneIds = Set<String>.unmodifiable(exitedPaneIds),
       worktreeBranchesByWorkspaceId = Map<String, String>.unmodifiable(
         worktreeBranchesByWorkspaceId,
       );

  factory SessionGraph.fromSnapshot(
    SessionSnapshot snapshot, {
    String? serverVersion,
    Map<String, String> cachedWorktreeBranches = const <String, String>{},
  }) {
    final validBranchCache = <String, String>{};
    for (final ws in snapshot.workspaces) {
      final branch = cachedWorktreeBranches[ws.workspaceId];
      if (ws.worktree != null && branch != null && branch.isNotEmpty) {
        validBranchCache[ws.workspaceId] = branch;
      }
    }
    return SessionGraph(
      workspaces: snapshot.workspaces,
      tabs: snapshot.tabs,
      panes: snapshot.panes,
      layouts: snapshot.layouts,
      agents: snapshot.agents,
      focusedWorkspaceId: snapshot.focusedWorkspaceId,
      focusedTabId: snapshot.focusedTabId,
      focusedPaneId: snapshot.focusedPaneId,
      exitedPaneIds: const <String>{},
      worktreeBranchesByWorkspaceId: validBranchCache,
      serverVersion: serverVersion ?? snapshot.version,
    );
  }

  final List<WorkspaceInfo> workspaces;
  final List<TabInfo> tabs;
  final List<PaneInfo> panes;
  final List<PaneLayoutSnapshot> layouts;
  final List<AgentInfo> agents;
  final String? focusedWorkspaceId;
  final String? focusedTabId;
  final String? focusedPaneId;
  final Set<String> exitedPaneIds;
  final Map<String, String> worktreeBranchesByWorkspaceId;
  final String? serverVersion;

  WorkspaceInfo? workspaceById(String workspaceId) {
    for (final w in workspaces) {
      if (w.workspaceId == workspaceId) return w;
    }
    return null;
  }

  TabInfo? tabById(String tabId) {
    for (final t in tabs) {
      if (t.tabId == tabId) return t;
    }
    return null;
  }

  PaneInfo? paneById(String paneId) {
    for (final p in panes) {
      if (p.paneId == paneId) return p;
    }
    return null;
  }

  AgentInfo? agentForPane(String paneId) {
    for (final a in agents) {
      if (a.paneId == paneId) return a;
    }
    return null;
  }

  PaneLayoutSnapshot? layoutForTab(String workspaceId, String tabId) {
    for (final l in layouts) {
      if (l.workspaceId == workspaceId && l.tabId == tabId) return l;
    }
    return null;
  }

  List<TabInfo> tabsForWorkspace(String workspaceId) {
    return List<TabInfo>.unmodifiable(
      tabs.where((t) => t.workspaceId == workspaceId),
    );
  }

  List<PaneInfo> panesForTab(String tabId) {
    return List<PaneInfo>.unmodifiable(panes.where((p) => p.tabId == tabId));
  }

  /// Returns all panes in [workspaceId] strictly ordered by
  /// `tabsForWorkspace(workspaceId)` -> `panesForTab(tabId)` (`NAV.md` §2.5).
  List<PaneInfo> panesForWorkspace(String workspaceId) {
    final ordered = <PaneInfo>[];
    final seenPaneIds = <String>{};
    for (final tab in tabsForWorkspace(workspaceId)) {
      for (final pane in panesForTab(tab.tabId)) {
        if (seenPaneIds.add(pane.paneId)) {
          ordered.add(pane);
        }
      }
    }
    for (final pane in panes) {
      if (pane.workspaceId == workspaceId && seenPaneIds.add(pane.paneId)) {
        ordered.add(pane);
      }
    }
    return List<PaneInfo>.unmodifiable(ordered);
  }

  /// Returns a copy of this graph with panes in [layout.tabId] ordered by [layout].
  SessionGraph reorderTabByLayout(PaneLayoutSnapshot layout) {
    final nextPanes = _orderTabPanesByLayout(panes, layout);
    return _copyWith(panes: nextPanes);
  }

  /// Pure, deterministic Protocol 22 event reducer covering all 26 `EventKind`
  /// variants (`NAV.md` §2.2).
  SessionGraph applyEvent(
    EventData data, {
    bool isBufferReplay = false,
    bool isReconcileReplay = false,
  }) {
    return reduceEvent(
      data,
      isBufferReplay: isBufferReplay,
      isReconcileReplay: isReconcileReplay,
    ).graph;
  }

  /// Pure targeted pane subscription event reducer (`NAV.md` §2.2).
  SessionGraph applyTargetedEvent(SubscriptionEventData data) {
    return reduceTargetedEvent(data).graph;
  }

  ({SessionGraph graph, SessionReduceSignals signals}) reduceEvent(
    EventData data, {
    bool isBufferReplay = false,
    bool isReconcileReplay = false,
  }) {
    final isReplay = isBufferReplay || isReconcileReplay;
    switch (data) {
      case WorkspaceCreatedEvent(:final workspace):
        final nextWorkspaces = _upsertWorkspace(workspaces, workspace);
        return (
          graph: _copyWith(workspaces: nextWorkspaces),
          signals: const SessionReduceSignals(),
        );

      case WorkspaceUpdatedEvent(:final workspace):
        final prev = workspaceById(workspace.workspaceId);
        final nextWorkspaces = _upsertWorkspace(workspaces, workspace);
        final shouldTriggerStatusCheck =
            !isReplay &&
            (workspace.agentStatus == AgentStatus.blocked ||
                workspace.agentStatus != prev?.agentStatus);
        return (
          graph: _copyWith(workspaces: nextWorkspaces),
          signals: shouldTriggerStatusCheck
              ? SessionReduceSignals(
                  workspaceStatusTriggeredId: workspace.workspaceId,
                  workspaceStatusTriggeredValue: workspace.agentStatus,
                )
              : const SessionReduceSignals(),
        );

      case WorkspaceMetadataUpdatedEvent(:final workspace):
        final nextWorkspaces = _upsertWorkspace(workspaces, workspace);
        return (
          graph: _copyWith(workspaces: nextWorkspaces),
          signals: const SessionReduceSignals(),
        );

      case WorkspaceClosedEvent(:final workspaceId):
        return _closeWorkspace(workspaceId);

      case WorkspaceRenamedEvent(:final workspaceId, :final label):
        final idx = workspaces.indexWhere((w) => w.workspaceId == workspaceId);
        if (idx < 0) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        final nextWorkspaces = List<WorkspaceInfo>.of(workspaces);
        nextWorkspaces[idx] = nextWorkspaces[idx].copyWith(label: label);
        return (
          graph: _copyWith(workspaces: nextWorkspaces),
          signals: const SessionReduceSignals(),
        );

      case WorkspaceMovedEvent(workspaces: final eventWorkspaces):
        if (isReplay) {
          final eventIds = eventWorkspaces.map((w) => w.workspaceId).toList();
          final reordered = _reorderWorkspacesIfIdSetMatches(
            workspaces,
            eventIds,
          );
          if (reordered == null) {
            return (graph: this, signals: const SessionReduceSignals());
          }
          return (
            graph: _copyWith(workspaces: reordered),
            signals: const SessionReduceSignals(),
          );
        }
        return (
          graph: _copyWith(workspaces: List<WorkspaceInfo>.of(eventWorkspaces)),
          signals: const SessionReduceSignals(),
        );

      case WorkspaceReorderedEvent(
        :final workspaceIds,
        workspaces: final eventWorkspaces,
      ):
        if (isReplay) {
          final orderedIds = eventWorkspaces.isNotEmpty
              ? eventWorkspaces.map((w) => w.workspaceId).toList()
              : workspaceIds;
          final reordered = _reorderWorkspacesIfIdSetMatches(
            workspaces,
            orderedIds,
          );
          if (reordered == null) {
            return (graph: this, signals: const SessionReduceSignals());
          }
          return (
            graph: _copyWith(workspaces: reordered),
            signals: const SessionReduceSignals(),
          );
        }
        return (
          graph: _copyWith(workspaces: List<WorkspaceInfo>.of(eventWorkspaces)),
          signals: const SessionReduceSignals(),
        );

      case WorkspaceFocusedEvent(:final workspaceId):
        final target = workspaceById(workspaceId);
        if (target == null) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        final nextWorkspaces = workspaces
            .map((w) => w.copyWith(focused: w.workspaceId == workspaceId))
            .toList(growable: false);
        String? nextTabId;
        for (final t in tabs) {
          if (t.workspaceId == workspaceId && t.focused) {
            nextTabId = t.tabId;
            break;
          }
        }
        nextTabId ??= tabById(target.activeTabId)?.tabId;
        String? nextPaneId;
        if (nextTabId != null) {
          for (final p in panes) {
            if (p.tabId == nextTabId && p.focused) {
              nextPaneId = p.paneId;
              break;
            }
          }
          if (nextPaneId == null) {
            final layoutFocused = layoutForTab(
              workspaceId,
              nextTabId,
            )?.focusedPaneId;
            if (layoutFocused != null && paneById(layoutFocused) != null) {
              nextPaneId = layoutFocused;
            }
          }
        }
        return (
          graph: _copyWith(
            workspaces: nextWorkspaces,
            focusedWorkspaceId: () => workspaceId,
            focusedTabId: () => nextTabId,
            focusedPaneId: () => nextPaneId,
          ),
          signals: const SessionReduceSignals(),
        );

      case WorktreeCreatedEvent(:final workspace, :final worktree):
      case WorktreeOpenedEvent(:final workspace, :final worktree):
        final nextWorkspaces = _upsertWorkspace(workspaces, workspace);
        final nextBranches = Map<String, String>.of(
          worktreeBranchesByWorkspaceId,
        );
        if (worktree.branch != null && worktree.branch!.isNotEmpty) {
          nextBranches[workspace.workspaceId] = worktree.branch!;
        } else {
          nextBranches.remove(workspace.workspaceId);
        }
        return (
          graph: _copyWith(
            workspaces: nextWorkspaces,
            worktreeBranchesByWorkspaceId: nextBranches,
          ),
          signals: const SessionReduceSignals(),
        );

      case WorktreeRemovedEvent(:final workspaceId, :final workspace):
        if (workspace != null) {
          final nextWorkspaces = _upsertWorkspace(workspaces, workspace);
          final nextBranches = Map<String, String>.of(
            worktreeBranchesByWorkspaceId,
          );
          if (workspace.worktree == null) {
            nextBranches.remove(workspaceId);
          }
          return (
            graph: _copyWith(
              workspaces: nextWorkspaces,
              worktreeBranchesByWorkspaceId: nextBranches,
            ),
            signals: const SessionReduceSignals(),
          );
        }
        return _closeWorkspace(workspaceId);

      case TabCreatedEvent(:final tab):
        final parentMissing = workspaceById(tab.workspaceId) == null;
        var nextTabs = _upsertTab(tabs, tab);
        if (tab.focused) {
          nextTabs = nextTabs
              .map(
                (t) => t.workspaceId == tab.workspaceId
                    ? t.copyWith(focused: t.tabId == tab.tabId)
                    : t,
              )
              .toList(growable: false);
        }
        final nextWorkspaces = _recomputeWorkspaceStats(
          workspaces: workspaces,
          tabs: nextTabs,
          panes: panes,
          targetWorkspaceIds: {tab.workspaceId},
          activeTabOverride: tab.focused ? {tab.workspaceId: tab.tabId} : null,
        );
        return (
          graph: _copyWith(workspaces: nextWorkspaces, tabs: nextTabs),
          signals: (!isReplay && parentMissing)
              ? SessionReduceSignals(
                  needsOrphanReconcile: true,
                  orphanReason:
                      'tab_created missing workspace ${tab.workspaceId}',
                )
              : const SessionReduceSignals(),
        );

      case TabClosedEvent(:final tabId, :final workspaceId):
        return _closeTab(tabId: tabId, workspaceId: workspaceId);

      // Cursorless Protocol 22 replay (`NAV.md` §2.1 step 9): `tab_renamed`
      // carries no sequence cursor or `revision`, so during buffer/reconcile
      // replay it applies in arrival order whenever `tabId` exists (any narrow
      // pre-snapshot race converges on the next live event or manual RESYNC).
      case TabRenamedEvent(:final tabId, :final label):
        final idx = tabs.indexWhere((t) => t.tabId == tabId);
        if (idx < 0) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        final nextTabs = List<TabInfo>.of(tabs);
        nextTabs[idx] = nextTabs[idx].copyWith(label: label);
        return (
          graph: _copyWith(tabs: nextTabs),
          signals: const SessionReduceSignals(),
        );

      case TabMovedEvent(:final workspaceId, tabs: final eventTabs):
        final currentForWs = tabs
            .where((t) => t.workspaceId == workspaceId)
            .toList(growable: false);
        if (isReplay) {
          final eventIds = eventTabs.map((t) => t.tabId).toList();
          if (!_sameIdSet(
            currentForWs.map((t) => t.tabId).toList(),
            eventIds,
          )) {
            return (graph: this, signals: const SessionReduceSignals());
          }
          final byId = {for (final t in currentForWs) t.tabId: t};
          final reorderedForWs = [for (final id in eventIds) byId[id]!];
          final nextTabs = _replaceWorkspaceTabs(
            tabs,
            workspaceId,
            reorderedForWs,
          );
          return (
            graph: _copyWith(tabs: nextTabs),
            signals: const SessionReduceSignals(),
          );
        }
        final nextTabs = _replaceWorkspaceTabs(tabs, workspaceId, eventTabs);
        return (
          graph: _copyWith(tabs: nextTabs),
          signals: const SessionReduceSignals(),
        );

      case TabFocusedEvent(:final tabId, :final workspaceId):
        if (tabById(tabId) == null) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        final nextTabs = tabs
            .map(
              (t) => t.workspaceId == workspaceId
                  ? t.copyWith(focused: t.tabId == tabId)
                  : t,
            )
            .toList(growable: false);
        final nextWorkspaces = workspaces
            .map(
              (w) => w.workspaceId == workspaceId
                  ? w.copyWith(activeTabId: tabId)
                  : w,
            )
            .toList(growable: false);
        var nextFocusedTabId = focusedTabId;
        var nextFocusedPaneId = focusedPaneId;
        if (focusedWorkspaceId == workspaceId) {
          nextFocusedTabId = tabId;
          nextFocusedPaneId = null;
          for (final p in panes) {
            if (p.tabId == tabId && p.focused) {
              nextPaneIdLoop:
              {
                nextFocusedPaneId = p.paneId;
                break nextPaneIdLoop;
              }
            }
          }
        }
        return (
          graph: _copyWith(
            workspaces: nextWorkspaces,
            tabs: nextTabs,
            focusedTabId: () => nextFocusedTabId,
            focusedPaneId: () => nextFocusedPaneId,
          ),
          signals: const SessionReduceSignals(),
        );

      case PaneCreatedEvent(:final pane):
        final existing = paneById(pane.paneId);
        if (isReplay && existing != null) {
          if (existing.revision > pane.revision ||
              (existing.revision == pane.revision && existing == pane)) {
            return (graph: this, signals: const SessionReduceSignals());
          }
        }
        final parentMissing =
            workspaceById(pane.workspaceId) == null ||
            tabById(pane.tabId) == null;
        var nextPanes = _upsertPane(panes, pane);
        final layout = layoutForTab(pane.workspaceId, pane.tabId);
        if (layout != null) {
          nextPanes = _orderTabPanesByLayout(nextPanes, layout);
        }
        final nextExited = Set<String>.of(exitedPaneIds)..remove(pane.paneId);
        // `pane_created` never creates an `AgentInfo` entry (`NAV.md` §2.2):
        // `SessionGraph.agents` is governed strictly by `snapshot.agents` and
        // `pane_agent_detected`.
        final nextTabs = _recomputeTabStats(
          tabs: tabs,
          panes: nextPanes,
          targetTabIds: {pane.tabId},
        );
        final nextWorkspaces = _recomputeWorkspaceStats(
          workspaces: workspaces,
          tabs: nextTabs,
          panes: nextPanes,
          targetWorkspaceIds: {pane.workspaceId},
        );
        return (
          graph: _copyWith(
            workspaces: nextWorkspaces,
            tabs: nextTabs,
            panes: nextPanes,
            exitedPaneIds: nextExited,
          ),
          signals: (!isReplay && parentMissing)
              ? SessionReduceSignals(
                  needsOrphanReconcile: true,
                  orphanReason:
                      'pane_created missing parent for ${pane.paneId}',
                )
              : const SessionReduceSignals(),
        );

      case PaneUpdatedEvent(:final pane):
        final existing = paneById(pane.paneId);
        if (isReplay && existing != null) {
          if (existing.revision > pane.revision ||
              (existing.revision == pane.revision && existing == pane)) {
            return (graph: this, signals: const SessionReduceSignals());
          }
        }
        final parentMissing =
            workspaceById(pane.workspaceId) == null ||
            tabById(pane.tabId) == null;
        final nextPanes = _upsertPane(panes, pane);
        // `pane_updated` never promotes a Shell into `Agents`; refresh
        // existing `AgentInfo` metadata only when `agentForPane != null`.
        var nextAgents = agents;
        if (agentForPane(pane.paneId) != null) {
          nextAgents = _upsertAgentFromPane(List<AgentInfo>.of(agents), pane);
        }
        final nextTabs = _recomputeTabStats(
          tabs: tabs,
          panes: nextPanes,
          targetTabIds: {pane.tabId},
        );
        final nextWorkspaces = _recomputeWorkspaceStats(
          workspaces: workspaces,
          tabs: nextTabs,
          panes: nextPanes,
          targetWorkspaceIds: {pane.workspaceId},
        );
        final statusChanged =
            existing == null || existing.agentStatus != pane.agentStatus;
        return (
          graph: _copyWith(
            workspaces: nextWorkspaces,
            tabs: nextTabs,
            panes: nextPanes,
            agents: nextAgents,
          ),
          signals: SessionReduceSignals(
            needsOrphanReconcile: !isReplay && parentMissing,
            orphanReason: parentMissing
                ? 'pane_updated missing parent for ${pane.paneId}'
                : null,
            resolvedPaneStatusWorkspaceId: statusChanged
                ? pane.workspaceId
                : null,
            resolvedPaneId: statusChanged ? pane.paneId : null,
            paneStatusChanged: statusChanged,
          ),
        );

      case PaneClosedEvent(:final paneId, :final workspaceId):
        return _closePane(paneId: paneId, fallbackWorkspaceId: workspaceId);

      case PaneExitedEvent(:final paneId):
        if (paneById(paneId) == null) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        final nextExited = Set<String>.of(exitedPaneIds)..add(paneId);
        return (
          graph: _copyWith(exitedPaneIds: nextExited),
          signals: const SessionReduceSignals(),
        );

      case PaneFocusedEvent(:final paneId):
        final target = paneById(paneId);
        if (target == null) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        final nextPanes = panes
            .map(
              (p) => p.tabId == target.tabId
                  ? p.copyWith(focused: p.paneId == paneId)
                  : p,
            )
            .toList(growable: false);
        final nextAgents = agents
            .map(
              (a) => a.tabId == target.tabId
                  ? a.copyWith(focused: a.paneId == paneId)
                  : a,
            )
            .toList(growable: false);
        return (
          graph: _copyWith(
            panes: nextPanes,
            agents: nextAgents,
            focusedPaneId: () => paneId,
          ),
          signals: const SessionReduceSignals(),
        );

      case PaneMovedEvent():
        return _applyPaneMoved(data, isReplay: isReplay);

      case PaneOutputChangedEvent(:final paneId, :final revision):
        final pIdx = panes.indexWhere((p) => p.paneId == paneId);
        if (pIdx < 0) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        var nextPanes = panes;
        if (revision > panes[pIdx].revision) {
          nextPanes = List<PaneInfo>.of(panes);
          nextPanes[pIdx] = nextPanes[pIdx].copyWith(revision: revision);
        }
        var nextAgents = agents;
        final aIdx = agents.indexWhere((a) => a.paneId == paneId);
        if (aIdx >= 0 && revision > agents[aIdx].revision) {
          nextAgents = List<AgentInfo>.of(agents);
          nextAgents[aIdx] = nextAgents[aIdx].copyWith(revision: revision);
        }
        if (identical(nextPanes, panes) && identical(nextAgents, agents)) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        return (
          graph: _copyWith(panes: nextPanes, agents: nextAgents),
          signals: const SessionReduceSignals(),
        );

      // Cursorless Protocol 22 replay (`NAV.md` §2.1 step 9):
      // `pane_agent_detected` carries no sequence cursor or `revision`, so
      // during replay it applies in arrival order whenever `paneId` exists
      // (else ignored on replay, or orphaned live per §2.3).
      case PaneAgentDetectedEvent(
        :final paneId,
        :final agent,
        :final finalStatus,
        :final released,
      ):
        final existingPane = paneById(paneId);
        if (existingPane == null) {
          return (
            graph: this,
            signals: !isReplay
                ? SessionReduceSignals(
                    needsOrphanReconcile: true,
                    orphanReason: 'pane_agent_detected missing pane $paneId',
                  )
                : const SessionReduceSignals(),
          );
        }
        final pIdx = panes.indexWhere((p) => p.paneId == paneId);
        final nextPanes = List<PaneInfo>.of(panes);
        var nextAgents = List<AgentInfo>.of(agents);
        if (released == true) {
          nextAgents.removeWhere((a) => a.paneId == paneId);
          nextPanes[pIdx] = existingPane.copyWith(
            agentStatus: finalStatus ?? AgentStatus.idle,
            agent: () => null,
            displayAgent: () => null,
            agentSession: () => null,
          );
        } else {
          final updatedPane = existingPane.copyWith(
            agent: agent != null ? () => agent : null,
          );
          nextPanes[pIdx] = updatedPane;
          nextAgents = _upsertAgentFromPane(nextAgents, updatedPane);
        }
        final nextTabs = _recomputeTabStats(
          tabs: tabs,
          panes: nextPanes,
          targetTabIds: {existingPane.tabId},
        );
        final nextWorkspaces = _recomputeWorkspaceStats(
          workspaces: workspaces,
          tabs: nextTabs,
          panes: nextPanes,
          targetWorkspaceIds: {existingPane.workspaceId},
        );
        return (
          graph: _copyWith(
            workspaces: nextWorkspaces,
            tabs: nextTabs,
            panes: nextPanes,
            agents: nextAgents,
          ),
          signals: SessionReduceSignals(
            detectedAgentPaneId: paneId,
            detectedAgentReleased: released == true,
          ),
        );

      case PaneAgentStatusChangedEventData(
        :final paneId,
        :final agentStatus,
        :final agent,
        :final displayAgent,
        :final title,
        :final stateLabels,
      ):
        return _applyPaneAgentStatusChanged(
          paneId: paneId,
          agentStatus: agentStatus,
          agent: agent,
          displayAgent: displayAgent,
          title: title,
          stateLabels: stateLabels,
          isReplay: isReplay,
        );

      case LayoutUpdatedEvent(:final layout):
        final nextLayouts = _upsertLayout(layouts, layout);
        final nextPanes = _orderTabPanesByLayout(panes, layout);
        return (
          graph: _copyWith(panes: nextPanes, layouts: nextLayouts),
          signals: const SessionReduceSignals(),
        );
    }
  }

  ({SessionGraph graph, SessionReduceSignals signals}) reduceTargetedEvent(
    SubscriptionEventData data,
  ) {
    switch (data) {
      case PaneAgentStatusChangedSubscriptionEvent(
        :final paneId,
        :final agentStatus,
        :final agent,
        :final displayAgent,
        :final title,
        :final stateLabels,
      ):
        return _applyPaneAgentStatusChanged(
          paneId: paneId,
          agentStatus: agentStatus,
          agent: agent,
          displayAgent: displayAgent,
          title: title,
          stateLabels: stateLabels,
          isReplay: false,
        );

      case PaneScrollChangedEvent(:final paneId, :final scroll):
        final idx = panes.indexWhere((p) => p.paneId == paneId);
        if (idx < 0) {
          return (graph: this, signals: const SessionReduceSignals());
        }
        final nextPanes = List<PaneInfo>.of(panes);
        nextPanes[idx] = nextPanes[idx].copyWith(scroll: () => scroll);
        return (
          graph: _copyWith(panes: nextPanes),
          signals: const SessionReduceSignals(),
        );

      case PaneOutputMatchedEvent():
        return (graph: this, signals: const SessionReduceSignals());
    }
  }

  ({SessionGraph graph, SessionReduceSignals signals})
  _applyPaneAgentStatusChanged({
    required String paneId,
    required AgentStatus agentStatus,
    required String? agent,
    required String? displayAgent,
    required String? title,
    required Map<String, String> stateLabels,
    required bool isReplay,
  }) {
    final pIdx = panes.indexWhere((p) => p.paneId == paneId);
    if (pIdx < 0) {
      return (
        graph: this,
        signals: !isReplay
            ? SessionReduceSignals(
                needsOrphanReconcile: true,
                orphanReason: 'pane_agent_status_changed missing pane $paneId',
              )
            : const SessionReduceSignals(),
      );
    }
    final existingPane = panes[pIdx];
    final statusChanged = existingPane.agentStatus != agentStatus;
    final updatedPane = existingPane.copyWith(
      agentStatus: agentStatus,
      agent: agent != null ? () => agent : null,
      displayAgent: displayAgent != null ? () => displayAgent : null,
      title: title != null ? () => title : null,
      stateLabels: stateLabels,
    );
    final nextPanes = List<PaneInfo>.of(panes);
    nextPanes[pIdx] = updatedPane;

    final nextAgents = List<AgentInfo>.of(agents);
    final aIdx = nextAgents.indexWhere((a) => a.paneId == paneId);
    if (aIdx >= 0) {
      nextAgents[aIdx] = nextAgents[aIdx].copyWith(
        agentStatus: agentStatus,
        agent: agent != null ? () => agent : null,
        displayAgent: displayAgent != null ? () => displayAgent : null,
        title: title != null ? () => title : null,
        stateLabels: stateLabels,
      );
    }

    final nextTabs = _recomputeTabStats(
      tabs: tabs,
      panes: nextPanes,
      targetTabIds: {existingPane.tabId},
    );
    final nextWorkspaces = _recomputeWorkspaceStats(
      workspaces: workspaces,
      tabs: nextTabs,
      panes: nextPanes,
      targetWorkspaceIds: {existingPane.workspaceId},
    );
    return (
      graph: _copyWith(
        workspaces: nextWorkspaces,
        tabs: nextTabs,
        panes: nextPanes,
        agents: nextAgents,
      ),
      signals: statusChanged
          ? SessionReduceSignals(
              resolvedPaneStatusWorkspaceId: existingPane.workspaceId,
              resolvedPaneId: paneId,
              paneStatusChanged: true,
            )
          : const SessionReduceSignals(),
    );
  }

  ({SessionGraph graph, SessionReduceSignals signals}) _applyPaneMoved(
    PaneMovedEvent event, {
    required bool isReplay,
  }) {
    final destPane = event.pane;
    final existingDest = paneById(destPane.paneId);
    final existingPrev = paneById(event.previousPaneId);

    if (isReplay) {
      if (existingDest != null &&
          ((existingDest.workspaceId == destPane.workspaceId &&
                  existingDest.tabId == destPane.tabId &&
                  existingDest.revision >= destPane.revision) ||
              existingDest.revision > destPane.revision)) {
        return _cleanupReflectedMovedSource(
          event: event,
          existingDest: existingDest,
          existingPrev: existingPrev,
        );
      }
      if (existingPrev == null && existingDest == null) {
        return (graph: this, signals: const SessionReduceSignals());
      }
    }

    // Extract existing AgentInfo & exited state first before removing previousPaneId.
    final extractedAgent =
        agentForPane(event.previousPaneId) ?? agentForPane(destPane.paneId);
    final wasExited =
        exitedPaneIds.contains(event.previousPaneId) ||
        exitedPaneIds.contains(destPane.paneId);

    var nextWorkspaces = List<WorkspaceInfo>.of(workspaces);
    var nextTabs = List<TabInfo>.of(tabs);
    var nextPanes = List<PaneInfo>.of(panes);
    final nextLayouts = List<PaneLayoutSnapshot>.of(layouts);
    final nextAgents = List<AgentInfo>.of(agents);
    final nextExited = Set<String>.of(exitedPaneIds);
    final nextBranches = Map<String, String>.of(worktreeBranchesByWorkspaceId);

    nextPanes.removeWhere(
      (p) => p.paneId == event.previousPaneId || p.paneId == destPane.paneId,
    );
    nextAgents.removeWhere(
      (a) => a.paneId == event.previousPaneId || a.paneId == destPane.paneId,
    );
    nextExited.remove(event.previousPaneId);
    if (wasExited) {
      nextExited.add(destPane.paneId);
    }

    if (event.createdWorkspace != null) {
      final createdWs = event.createdWorkspace!;
      final exists = nextWorkspaces.any(
        (w) => w.workspaceId == createdWs.workspaceId,
      );
      if (!isReplay || !exists) {
        nextWorkspaces = _upsertWorkspace(nextWorkspaces, createdWs);
      }
    }

    if (event.createdTab != null) {
      final createdTab = event.createdTab!;
      final exists = nextTabs.any((t) => t.tabId == createdTab.tabId);
      if (!isReplay || !exists) {
        nextTabs = _upsertTab(nextTabs, createdTab);
      }
    }

    final closedWorkspaces = <String>[];
    final removedPanes = <String>[];

    if (event.closedTabId != null) {
      final closedTabId = event.closedTabId!;
      nextTabs.removeWhere((t) => t.tabId == closedTabId);
      nextLayouts.removeWhere((l) => l.tabId == closedTabId);
      for (final p in nextPanes) {
        if (p.tabId == closedTabId) {
          removedPanes.add(p.paneId);
          nextExited.remove(p.paneId);
        }
      }
      nextPanes.removeWhere((p) => p.tabId == closedTabId);
      nextAgents.removeWhere((a) => a.tabId == closedTabId);
    }

    if (event.closedWorkspaceId != null) {
      final closedWsId = event.closedWorkspaceId!;
      closedWorkspaces.add(closedWsId);
      nextWorkspaces.removeWhere((w) => w.workspaceId == closedWsId);
      nextTabs.removeWhere((t) => t.workspaceId == closedWsId);
      nextLayouts.removeWhere((l) => l.workspaceId == closedWsId);
      nextBranches.remove(closedWsId);
      for (final p in nextPanes) {
        if (p.workspaceId == closedWsId) {
          removedPanes.add(p.paneId);
          nextExited.remove(p.paneId);
        }
      }
      nextPanes.removeWhere((p) => p.workspaceId == closedWsId);
      nextAgents.removeWhere((a) => a.workspaceId == closedWsId);
    }

    nextPanes.add(destPane);

    // Check destination parent presence & tab ordering against PaneLayoutSnapshot.
    final destParentMissing =
        !nextWorkspaces.any((w) => w.workspaceId == destPane.workspaceId) ||
        !nextTabs.any((t) => t.tabId == destPane.tabId);
    var needsUnpositionedReconcile = false;
    final destTabPaneIds = nextPanes
        .where(
          (p) =>
              p.workspaceId == destPane.workspaceId &&
              p.tabId == destPane.tabId,
        )
        .map((p) => p.paneId)
        .toSet();
    PaneLayoutSnapshot? destLayout;
    for (final l in nextLayouts) {
      if (l.workspaceId == destPane.workspaceId && l.tabId == destPane.tabId) {
        destLayout = l;
        break;
      }
    }
    if (destLayout != null &&
        layoutCoversTabPanes(destLayout, destTabPaneIds)) {
      nextPanes = _orderTabPanesByLayout(nextPanes, destLayout);
    } else if (destTabPaneIds.length > 1) {
      needsUnpositionedReconcile = true;
    }
    final needsReconcile =
        (!isReplay && destParentMissing) || needsUnpositionedReconcile;

    if (extractedAgent != null) {
      nextAgents.add(
        extractedAgent.copyWith(
          terminalId: destPane.terminalId,
          agentStatus: destPane.agentStatus,
          workspaceId: destPane.workspaceId,
          tabId: destPane.tabId,
          paneId: destPane.paneId,
          focused: destPane.focused,
          revision: destPane.revision,
          agent: () => destPane.agent ?? extractedAgent.agent,
          displayAgent: () =>
              destPane.displayAgent ?? extractedAgent.displayAgent,
          agentSession: () =>
              destPane.agentSession ?? extractedAgent.agentSession,
          cwd: () => destPane.cwd ?? extractedAgent.cwd,
          foregroundCwd: () =>
              destPane.foregroundCwd ?? extractedAgent.foregroundCwd,
          title: () => destPane.title ?? extractedAgent.title,
          terminalTitle: () =>
              destPane.terminalTitle ?? extractedAgent.terminalTitle,
          terminalTitleStripped: () =>
              destPane.terminalTitleStripped ??
              extractedAgent.terminalTitleStripped,
          stateLabels: destPane.stateLabels,
          tokens: extractedAgent.tokens,
        ),
      );
    }

    final affectedTabs = <String>{event.previousTabId, destPane.tabId};
    nextTabs = _recomputeTabStats(
      tabs: nextTabs,
      panes: nextPanes,
      targetTabIds: affectedTabs,
    );

    Map<String, String>? activeTabOverride;
    if (event.closedTabId != null && event.closedWorkspaceId == null) {
      WorkspaceInfo? sourceWs;
      for (final w in nextWorkspaces) {
        if (w.workspaceId == event.previousWorkspaceId) {
          sourceWs = w;
          break;
        }
      }
      if (sourceWs != null && sourceWs.activeTabId == event.closedTabId) {
        final remainingSourceTabs = nextTabs
            .where((t) => t.workspaceId == event.previousWorkspaceId)
            .toList(growable: false);
        String? replacement;
        for (final t in remainingSourceTabs) {
          if (t.focused) {
            replacement = t.tabId;
            break;
          }
        }
        replacement ??= remainingSourceTabs.isNotEmpty
            ? remainingSourceTabs.first.tabId
            : '';
        activeTabOverride = {event.previousWorkspaceId: replacement};
      }
    }

    final affectedWorkspaces = <String>{
      event.previousWorkspaceId,
      destPane.workspaceId,
    };
    nextWorkspaces = _recomputeWorkspaceStats(
      workspaces: nextWorkspaces,
      tabs: nextTabs,
      panes: nextPanes,
      targetWorkspaceIds: affectedWorkspaces,
      activeTabOverride: activeTabOverride,
    );

    var nextFocusedWsId = focusedWorkspaceId;
    if (nextFocusedWsId != null &&
        !nextWorkspaces.any((w) => w.workspaceId == nextFocusedWsId)) {
      nextFocusedWsId = null;
    }
    var nextFocusedTabId = focusedTabId;
    if (nextFocusedTabId != null &&
        !nextTabs.any((t) => t.tabId == nextFocusedTabId)) {
      nextFocusedTabId = null;
    }
    var nextFocusedPaneId = focusedPaneId;
    if (nextFocusedPaneId == event.previousPaneId) {
      nextFocusedPaneId = destPane.paneId;
    } else if (nextFocusedPaneId != null &&
        !nextPanes.any((p) => p.paneId == nextFocusedPaneId)) {
      nextFocusedPaneId = null;
    }

    return (
      graph: _copyWith(
        workspaces: nextWorkspaces,
        tabs: nextTabs,
        panes: nextPanes,
        layouts: nextLayouts,
        agents: nextAgents,
        focusedWorkspaceId: () => nextFocusedWsId,
        focusedTabId: () => nextFocusedTabId,
        focusedPaneId: () => nextFocusedPaneId,
        exitedPaneIds: nextExited,
        worktreeBranchesByWorkspaceId: nextBranches,
      ),
      signals: SessionReduceSignals(
        needsOrphanReconcile: needsReconcile,
        orphanReason: destParentMissing
            ? 'pane_moved missing destination parent for ${destPane.paneId}'
            : (needsUnpositionedReconcile
                  ? 'pane_moved into occupied tab ${destPane.tabId} without covering layout'
                  : null),
        movedFromPaneId: event.previousPaneId,
        movedToPaneId: destPane.paneId,
        movedFromWorkspaceId: event.previousWorkspaceId,
        movedToWorkspaceId: destPane.workspaceId,
        closedWorkspaceIds: closedWorkspaces,
        removedPaneIds: removedPanes,
      ),
    );
  }

  ({SessionGraph graph, SessionReduceSignals signals})
  _cleanupReflectedMovedSource({
    required PaneMovedEvent event,
    required PaneInfo existingDest,
    required PaneInfo? existingPrev,
  }) {
    var nextGraph = this;
    final closedWorkspaces = <String>[];
    final removedPanes = <String>[];
    if (event.previousPaneId != existingDest.paneId && existingPrev != null) {
      nextGraph = nextGraph._removeObsoleteMovedSourcePane(existingPrev).graph;
    }
    if (event.closedTabId != null && event.closedTabId != existingDest.tabId) {
      final closed = nextGraph._closeTab(
        tabId: event.closedTabId!,
        workspaceId: event.previousWorkspaceId,
      );
      nextGraph = closed.graph;
      removedPanes.addAll(closed.signals.removedPaneIds);
    }
    if (event.closedWorkspaceId != null &&
        event.closedWorkspaceId != existingDest.workspaceId) {
      final closed = nextGraph._closeWorkspace(event.closedWorkspaceId!);
      nextGraph = closed.graph;
      closedWorkspaces.addAll(closed.signals.closedWorkspaceIds);
      removedPanes.addAll(closed.signals.removedPaneIds);
    }
    if (identical(nextGraph, this) &&
        closedWorkspaces.isEmpty &&
        removedPanes.isEmpty) {
      return (graph: this, signals: const SessionReduceSignals());
    }
    return (
      graph: nextGraph,
      signals: (closedWorkspaces.isEmpty && removedPanes.isEmpty)
          ? const SessionReduceSignals()
          : SessionReduceSignals(
              closedWorkspaceIds: closedWorkspaces,
              removedPaneIds: removedPanes,
            ),
    );
  }

  ({SessionGraph graph, SessionReduceSignals signals})
  _removeObsoleteMovedSourcePane(PaneInfo existingPrev) {
    final paneId = existingPrev.paneId;
    final nextPanes = panes
        .where((p) => p.paneId != paneId)
        .toList(growable: false);
    final nextAgents = agents
        .where((a) => a.paneId != paneId)
        .toList(growable: false);
    final nextExited = Set<String>.of(exitedPaneIds)..remove(paneId);
    final nextTabs = _recomputeTabStats(
      tabs: tabs,
      panes: nextPanes,
      targetTabIds: {existingPrev.tabId},
    );
    final nextWorkspaces = _recomputeWorkspaceStats(
      workspaces: workspaces,
      tabs: nextTabs,
      panes: nextPanes,
      targetWorkspaceIds: {existingPrev.workspaceId},
    );
    final nextFocusedPaneId = focusedPaneId == paneId ? null : focusedPaneId;
    return (
      graph: _copyWith(
        workspaces: nextWorkspaces,
        tabs: nextTabs,
        panes: nextPanes,
        agents: nextAgents,
        focusedPaneId: () => nextFocusedPaneId,
        exitedPaneIds: nextExited,
      ),
      signals: const SessionReduceSignals(),
    );
  }

  ({SessionGraph graph, SessionReduceSignals signals}) _closeWorkspace(
    String workspaceId,
  ) {
    final hasParent = workspaceById(workspaceId) != null;
    final hasChildren =
        tabs.any((t) => t.workspaceId == workspaceId) ||
        panes.any((p) => p.workspaceId == workspaceId) ||
        layouts.any((l) => l.workspaceId == workspaceId) ||
        agents.any((a) => a.workspaceId == workspaceId) ||
        worktreeBranchesByWorkspaceId.containsKey(workspaceId);
    if (!hasParent && !hasChildren) {
      return (graph: this, signals: const SessionReduceSignals());
    }
    final removedPanes = <String>[];
    final nextExited = Set<String>.of(exitedPaneIds);
    for (final p in panes) {
      if (p.workspaceId == workspaceId) {
        removedPanes.add(p.paneId);
        nextExited.remove(p.paneId);
      }
    }
    final removedTabIds = tabs
        .where((t) => t.workspaceId == workspaceId)
        .map((t) => t.tabId)
        .toSet();
    final nextWorkspaces = workspaces
        .where((w) => w.workspaceId != workspaceId)
        .toList(growable: false);
    final nextTabs = tabs
        .where((t) => t.workspaceId != workspaceId)
        .toList(growable: false);
    final nextPanes = panes
        .where((p) => p.workspaceId != workspaceId)
        .toList(growable: false);
    final nextLayouts = layouts
        .where((l) => l.workspaceId != workspaceId)
        .toList(growable: false);
    final nextAgents = agents
        .where((a) => a.workspaceId != workspaceId)
        .toList(growable: false);
    final nextBranches = Map<String, String>.of(worktreeBranchesByWorkspaceId)
      ..remove(workspaceId);

    final nextFocusedWsId = focusedWorkspaceId == workspaceId
        ? null
        : focusedWorkspaceId;
    final nextFocusedTabId =
        (focusedTabId != null && removedTabIds.contains(focusedTabId))
        ? null
        : focusedTabId;
    final nextFocusedPaneId =
        (focusedPaneId != null && removedPanes.contains(focusedPaneId))
        ? null
        : focusedPaneId;

    return (
      graph: _copyWith(
        workspaces: nextWorkspaces,
        tabs: nextTabs,
        panes: nextPanes,
        layouts: nextLayouts,
        agents: nextAgents,
        focusedWorkspaceId: () => nextFocusedWsId,
        focusedTabId: () => nextFocusedTabId,
        focusedPaneId: () => nextFocusedPaneId,
        exitedPaneIds: nextExited,
        worktreeBranchesByWorkspaceId: nextBranches,
      ),
      signals: SessionReduceSignals(
        closedWorkspaceIds: [workspaceId],
        removedPaneIds: removedPanes,
      ),
    );
  }

  ({SessionGraph graph, SessionReduceSignals signals}) _closeTab({
    required String tabId,
    required String workspaceId,
  }) {
    final hasParent = tabById(tabId) != null;
    final hasChildren =
        panes.any((p) => p.tabId == tabId) ||
        layouts.any((l) => l.tabId == tabId) ||
        agents.any((a) => a.tabId == tabId);
    if (!hasParent && !hasChildren) {
      return (graph: this, signals: const SessionReduceSignals());
    }
    final removedPanes = <String>[];
    final nextExited = Set<String>.of(exitedPaneIds);
    for (final p in panes) {
      if (p.tabId == tabId) {
        removedPanes.add(p.paneId);
        nextExited.remove(p.paneId);
      }
    }
    final nextTabs = tabs
        .where((t) => t.tabId != tabId)
        .toList(growable: false);
    final nextPanes = panes
        .where((p) => p.tabId != tabId)
        .toList(growable: false);
    final nextLayouts = layouts
        .where((l) => l.tabId != tabId)
        .toList(growable: false);
    final nextAgents = agents
        .where((a) => a.tabId != tabId && !removedPanes.contains(a.paneId))
        .toList(growable: false);

    String? replacementActiveTabId;
    final remainingWsTabs = nextTabs
        .where((t) => t.workspaceId == workspaceId)
        .toList(growable: false);
    for (final t in remainingWsTabs) {
      if (t.focused) {
        replacementActiveTabId = t.tabId;
        break;
      }
    }
    replacementActiveTabId ??= remainingWsTabs.isNotEmpty
        ? remainingWsTabs.first.tabId
        : '';

    final ws = workspaceById(workspaceId);
    final nextWorkspaces = _recomputeWorkspaceStats(
      workspaces: workspaces,
      tabs: nextTabs,
      panes: nextPanes,
      targetWorkspaceIds: {workspaceId},
      activeTabOverride: (ws != null && ws.activeTabId == tabId)
          ? {workspaceId: replacementActiveTabId}
          : null,
    );

    final nextFocusedTabId = focusedTabId == tabId ? null : focusedTabId;
    final nextFocusedPaneId =
        (focusedPaneId != null && removedPanes.contains(focusedPaneId))
        ? null
        : focusedPaneId;

    return (
      graph: _copyWith(
        workspaces: nextWorkspaces,
        tabs: nextTabs,
        panes: nextPanes,
        layouts: nextLayouts,
        agents: nextAgents,
        focusedTabId: () => nextFocusedTabId,
        focusedPaneId: () => nextFocusedPaneId,
        exitedPaneIds: nextExited,
      ),
      signals: SessionReduceSignals(removedPaneIds: removedPanes),
    );
  }

  ({SessionGraph graph, SessionReduceSignals signals}) _closePane({
    required String paneId,
    required String fallbackWorkspaceId,
  }) {
    final existing = paneById(paneId);
    if (existing == null) {
      return (graph: this, signals: const SessionReduceSignals());
    }
    final targetWorkspaceId = existing.workspaceId;
    var nextPanes = panes
        .where((p) => p.paneId != paneId)
        .toList(growable: false);
    final tabLayout = layoutForTab(targetWorkspaceId, existing.tabId);
    if (tabLayout != null) {
      final remainingTabPaneIds = nextPanes
          .where(
            (p) =>
                p.workspaceId == targetWorkspaceId && p.tabId == existing.tabId,
          )
          .map((p) => p.paneId)
          .toSet();
      if (layoutCoversTabPanes(tabLayout, remainingTabPaneIds)) {
        nextPanes = _orderTabPanesByLayout(nextPanes, tabLayout);
      }
    }
    final nextAgents = agents
        .where((a) => a.paneId != paneId)
        .toList(growable: false);
    final nextExited = Set<String>.of(exitedPaneIds)..remove(paneId);

    final nextTabs = _recomputeTabStats(
      tabs: tabs,
      panes: nextPanes,
      targetTabIds: {existing.tabId},
    );
    final nextWorkspaces = _recomputeWorkspaceStats(
      workspaces: workspaces,
      tabs: nextTabs,
      panes: nextPanes,
      targetWorkspaceIds: {targetWorkspaceId},
    );

    String? nextFocusedPaneId = focusedPaneId;
    if (focusedPaneId == paneId) {
      nextFocusedPaneId = null;
      if (focusedTabId != null) {
        for (final p in nextPanes) {
          if (p.tabId == focusedTabId && p.focused) {
            nextFocusedPaneId = p.paneId;
            break;
          }
        }
      }
    }

    return (
      graph: _copyWith(
        workspaces: nextWorkspaces,
        tabs: nextTabs,
        panes: nextPanes,
        agents: nextAgents,
        focusedPaneId: () => nextFocusedPaneId,
        exitedPaneIds: nextExited,
      ),
      signals: SessionReduceSignals(removedPaneIds: [paneId]),
    );
  }

  SessionGraph _copyWith({
    List<WorkspaceInfo>? workspaces,
    List<TabInfo>? tabs,
    List<PaneInfo>? panes,
    List<PaneLayoutSnapshot>? layouts,
    List<AgentInfo>? agents,
    String? Function()? focusedWorkspaceId,
    String? Function()? focusedTabId,
    String? Function()? focusedPaneId,
    Set<String>? exitedPaneIds,
    Map<String, String>? worktreeBranchesByWorkspaceId,
  }) {
    return SessionGraph(
      workspaces: workspaces ?? this.workspaces,
      tabs: tabs ?? this.tabs,
      panes: panes ?? this.panes,
      layouts: layouts ?? this.layouts,
      agents: agents ?? this.agents,
      focusedWorkspaceId: focusedWorkspaceId != null
          ? focusedWorkspaceId()
          : this.focusedWorkspaceId,
      focusedTabId: focusedTabId != null ? focusedTabId() : this.focusedTabId,
      focusedPaneId: focusedPaneId != null
          ? focusedPaneId()
          : this.focusedPaneId,
      exitedPaneIds: exitedPaneIds ?? this.exitedPaneIds,
      worktreeBranchesByWorkspaceId:
          worktreeBranchesByWorkspaceId ?? this.worktreeBranchesByWorkspaceId,
      serverVersion: serverVersion,
    );
  }

  static List<WorkspaceInfo> _upsertWorkspace(
    List<WorkspaceInfo> current,
    WorkspaceInfo workspace,
  ) {
    final next = List<WorkspaceInfo>.of(current);
    final idx = next.indexWhere((w) => w.workspaceId == workspace.workspaceId);
    if (idx >= 0) {
      next[idx] = workspace;
      return next;
    }
    for (var i = 0; i < next.length; i++) {
      final candidate = next[i];
      if (candidate.number > workspace.number ||
          (candidate.number == workspace.number &&
              candidate.workspaceId.compareTo(workspace.workspaceId) > 0)) {
        next.insert(i, workspace);
        return next;
      }
    }
    next.add(workspace);
    return next;
  }

  static List<WorkspaceInfo>? _reorderWorkspacesIfIdSetMatches(
    List<WorkspaceInfo> current,
    List<String> orderedIds,
  ) {
    if (!_sameIdSet(current.map((w) => w.workspaceId).toList(), orderedIds)) {
      return null;
    }
    final byId = {for (final w in current) w.workspaceId: w};
    return [for (final id in orderedIds) byId[id]!];
  }

  static bool _sameIdSet(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final setA = a.toSet();
    final setB = b.toSet();
    if (setA.length != a.length || setB.length != b.length) return false;
    return setA.length == setB.length && setA.containsAll(setB);
  }

  static List<TabInfo> _upsertTab(List<TabInfo> current, TabInfo tab) {
    final next = List<TabInfo>.of(current);
    final idx = next.indexWhere((t) => t.tabId == tab.tabId);
    if (idx >= 0) {
      next[idx] = tab;
      return next;
    }
    next.add(tab);
    return next;
  }

  static List<TabInfo> _replaceWorkspaceTabs(
    List<TabInfo> current,
    String workspaceId,
    List<TabInfo> replacementTabs,
  ) {
    final firstIndex = current.indexWhere((t) => t.workspaceId == workspaceId);
    final others = current
        .where((t) => t.workspaceId != workspaceId)
        .toList(growable: true);
    if (firstIndex < 0) {
      others.addAll(replacementTabs);
      return others;
    }
    // Count how many non-matching tabs appeared before `firstIndex`.
    var insertPos = 0;
    for (var i = 0; i < firstIndex; i++) {
      if (current[i].workspaceId != workspaceId) {
        insertPos++;
      }
    }
    others.insertAll(insertPos, replacementTabs);
    return others;
  }

  static List<PaneInfo> _upsertPane(List<PaneInfo> current, PaneInfo pane) {
    final next = List<PaneInfo>.of(current);
    final idx = next.indexWhere((p) => p.paneId == pane.paneId);
    if (idx >= 0) {
      next[idx] = pane;
    } else {
      next.add(pane);
    }
    return next;
  }

  static List<PaneLayoutSnapshot> _upsertLayout(
    List<PaneLayoutSnapshot> current,
    PaneLayoutSnapshot layout,
  ) {
    final next = List<PaneLayoutSnapshot>.of(current);
    final idx = next.indexWhere(
      (l) => l.workspaceId == layout.workspaceId && l.tabId == layout.tabId,
    );
    if (idx >= 0) {
      next[idx] = layout;
    } else {
      next.add(layout);
    }
    return next;
  }

  static bool layoutCoversTabPanes(
    PaneLayoutSnapshot layout,
    Set<String> tabPaneIds,
  ) {
    if (tabPaneIds.isEmpty) return true;
    final layoutIds = layout.panes.map((p) => p.paneId).toSet();
    return layoutIds.containsAll(tabPaneIds);
  }

  static List<PaneInfo> _orderTabPanesByLayout(
    List<PaneInfo> current,
    PaneLayoutSnapshot layout,
  ) {
    final tabPanes = current
        .where(
          (p) => p.workspaceId == layout.workspaceId && p.tabId == layout.tabId,
        )
        .toList(growable: false);
    if (tabPanes.isEmpty) return current;
    final tabPaneById = {for (final p in tabPanes) p.paneId: p};
    if (!layoutCoversTabPanes(layout, tabPaneById.keys.toSet())) {
      return current;
    }
    final orderedTabPanes = <PaneInfo>[];
    final seen = <String>{};
    for (final lp in layout.panes) {
      final match = tabPaneById[lp.paneId];
      if (match != null && seen.add(lp.paneId)) {
        orderedTabPanes.add(match);
      }
    }
    final firstIndex = current.indexWhere(
      (p) => p.workspaceId == layout.workspaceId && p.tabId == layout.tabId,
    );
    var insertPos = 0;
    for (var i = 0; i < firstIndex; i++) {
      final p = current[i];
      if (p.workspaceId != layout.workspaceId || p.tabId != layout.tabId) {
        insertPos++;
      }
    }
    final next = current
        .where(
          (p) => p.workspaceId != layout.workspaceId || p.tabId != layout.tabId,
        )
        .toList(growable: true);
    next.insertAll(insertPos, orderedTabPanes);
    return next;
  }

  static AgentInfo _agentFromPane(PaneInfo pane, [AgentInfo? existing]) {
    return AgentInfo(
      terminalId: pane.terminalId,
      agentStatus: pane.agentStatus,
      workspaceId: pane.workspaceId,
      tabId: pane.tabId,
      paneId: pane.paneId,
      focused: pane.focused,
      revision: pane.revision,
      agent: pane.agent,
      displayAgent: pane.displayAgent,
      agentSession: pane.agentSession,
      cwd: pane.cwd,
      foregroundCwd: pane.foregroundCwd,
      interactiveReady: existing?.interactiveReady,
      launchPending: existing?.launchPending,
      screenDetectionSkipped: existing?.screenDetectionSkipped,
      stateChangeSeq: existing?.stateChangeSeq ?? 0,
      name: existing?.name,
      title: pane.title ?? existing?.title,
      terminalTitle: pane.terminalTitle ?? existing?.terminalTitle,
      terminalTitleStripped:
          pane.terminalTitleStripped ?? existing?.terminalTitleStripped,
      stateLabels: pane.stateLabels,
      tokens: existing?.tokens ?? const <String, String>{},
    );
  }

  static List<AgentInfo> _upsertAgentFromPane(
    List<AgentInfo> current,
    PaneInfo pane,
  ) {
    final next = List<AgentInfo>.of(current);
    final idx = next.indexWhere((a) => a.paneId == pane.paneId);
    final existing = idx >= 0 ? next[idx] : null;
    final updated = _agentFromPane(pane, existing);
    if (idx >= 0) {
      next[idx] = updated;
    } else {
      next.add(updated);
    }
    return next;
  }

  static List<TabInfo> _recomputeTabStats({
    required List<TabInfo> tabs,
    required List<PaneInfo> panes,
    required Set<String> targetTabIds,
  }) {
    if (targetTabIds.isEmpty) return tabs;
    return tabs
        .map((tab) {
          if (!targetTabIds.contains(tab.tabId)) return tab;
          final tabPanes = panes.where((p) => p.tabId == tab.tabId).toList();
          return tab.copyWith(
            paneCount: tabPanes.length,
            agentStatus: PanePresentation.aggregateStatus(
              tabPanes.map((p) => p.agentStatus),
            ),
          );
        })
        .toList(growable: false);
  }

  static List<WorkspaceInfo> _recomputeWorkspaceStats({
    required List<WorkspaceInfo> workspaces,
    required List<TabInfo> tabs,
    required List<PaneInfo> panes,
    required Set<String> targetWorkspaceIds,
    Map<String, String>? activeTabOverride,
  }) {
    if (targetWorkspaceIds.isEmpty) return workspaces;
    return workspaces
        .map((ws) {
          if (!targetWorkspaceIds.contains(ws.workspaceId)) return ws;
          final wsTabs = tabs
              .where((t) => t.workspaceId == ws.workspaceId)
              .toList();
          final wsPanes = panes
              .where((p) => p.workspaceId == ws.workspaceId)
              .toList();
          return ws.copyWith(
            tabCount: wsTabs.length,
            paneCount: wsPanes.length,
            activeTabId: activeTabOverride?[ws.workspaceId] ?? ws.activeTabId,
            agentStatus: PanePresentation.aggregateStatus(
              wsPanes.map((p) => p.agentStatus),
            ),
          );
        })
        .toList(growable: false);
  }
}
