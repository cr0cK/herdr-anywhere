/// Protocol 22 event envelopes and variants derived from `docs/protocol/herdr-protocol-22.json`.
library;

import 'core_models.dart';
import 'json_helpers.dart';

/// All 26 event kinds in `#/schemas/event/$defs/EventKind`.
enum EventKind {
  workspaceCreated('workspace_created'),
  workspaceUpdated('workspace_updated'),
  workspaceMetadataUpdated('workspace_metadata_updated'),
  workspaceClosed('workspace_closed'),
  workspaceRenamed('workspace_renamed'),
  workspaceMoved('workspace_moved'),
  workspaceReordered('workspace_reordered'),
  workspaceFocused('workspace_focused'),
  worktreeCreated('worktree_created'),
  worktreeOpened('worktree_opened'),
  worktreeRemoved('worktree_removed'),
  tabCreated('tab_created'),
  tabClosed('tab_closed'),
  tabRenamed('tab_renamed'),
  tabMoved('tab_moved'),
  tabFocused('tab_focused'),
  paneCreated('pane_created'),
  paneClosed('pane_closed'),
  paneUpdated('pane_updated'),
  paneFocused('pane_focused'),
  paneMoved('pane_moved'),
  paneOutputChanged('pane_output_changed'),
  paneExited('pane_exited'),
  paneAgentDetected('pane_agent_detected'),
  paneAgentStatusChanged('pane_agent_status_changed'),
  layoutUpdated('layout_updated');

  const EventKind(this.wireValue);

  final String wireValue;

  static EventKind? tryFromJson(String value) {
    for (final kind in EventKind.values) {
      if (kind.wireValue == value) return kind;
    }
    return null;
  }

  static EventKind fromJson(String value) {
    final kind = tryFromJson(value);
    if (kind == null) {
      throw FormatException('Unknown EventKind: "$value".');
    }
    return kind;
  }
}

/// Sealed union of all 26 `#/schemas/event/$defs/EventData` variants.
sealed class EventData {
  const EventData();

  EventKind get kind;

  Map<String, dynamic> toJson();

  factory EventData.fromJson(Map<String, dynamic> json) {
    final typeRaw = requireString(json, 'type', context: 'EventData');
    final kind = EventKind.fromJson(typeRaw);
    return _parseEventData(kind, json);
  }
}

EventData _parseEventData(EventKind kind, Map<String, dynamic> json) {
  final dataType = requireString(json, 'type', context: 'EventData');
  if (dataType != kind.wireValue) {
    throw FormatException(
      'EventData type "$dataType" does not match event "${kind.wireValue}".',
    );
  }
  switch (kind) {
    case EventKind.workspaceCreated:
      return WorkspaceCreatedEvent(
        workspace: WorkspaceInfo.fromJson(
          requireMap(json, 'workspace', context: 'WorkspaceCreatedEvent'),
        ),
      );
    case EventKind.workspaceUpdated:
      return WorkspaceUpdatedEvent(
        workspace: WorkspaceInfo.fromJson(
          requireMap(json, 'workspace', context: 'WorkspaceUpdatedEvent'),
        ),
      );
    case EventKind.workspaceMetadataUpdated:
      return WorkspaceMetadataUpdatedEvent(
        workspace: WorkspaceInfo.fromJson(
          requireMap(
            json,
            'workspace',
            context: 'WorkspaceMetadataUpdatedEvent',
          ),
        ),
      );
    case EventKind.workspaceClosed:
      final wsJson = optionalMap(
        json,
        'workspace',
        context: 'WorkspaceClosedEvent',
      );
      return WorkspaceClosedEvent(
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'WorkspaceClosedEvent',
        ),
        workspace: wsJson == null ? null : WorkspaceInfo.fromJson(wsJson),
      );
    case EventKind.workspaceRenamed:
      return WorkspaceRenamedEvent(
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'WorkspaceRenamedEvent',
        ),
        label: requireString(json, 'label', context: 'WorkspaceRenamedEvent'),
      );
    case EventKind.workspaceMoved:
      return WorkspaceMovedEvent(
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'WorkspaceMovedEvent',
        ),
        insertIndex: requireUint(
          json,
          'insert_index',
          context: 'WorkspaceMovedEvent',
        ),
        workspaces: requireModelList(
          json,
          'workspaces',
          WorkspaceInfo.fromJson,
          context: 'WorkspaceMovedEvent',
        ),
      );
    case EventKind.workspaceReordered:
      return WorkspaceReorderedEvent(
        workspaceIds: requireStringList(
          json,
          'workspace_ids',
          context: 'WorkspaceReorderedEvent',
        ),
        workspaces: requireModelList(
          json,
          'workspaces',
          WorkspaceInfo.fromJson,
          context: 'WorkspaceReorderedEvent',
        ),
        beforeWorkspaceId: optionalString(
          json,
          'before_workspace_id',
          context: 'WorkspaceReorderedEvent',
        ),
      );
    case EventKind.workspaceFocused:
      return WorkspaceFocusedEvent(
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'WorkspaceFocusedEvent',
        ),
      );
    case EventKind.worktreeCreated:
      return WorktreeCreatedEvent(
        workspace: WorkspaceInfo.fromJson(
          requireMap(json, 'workspace', context: 'WorktreeCreatedEvent'),
        ),
        worktree: WorktreeInfo.fromJson(
          requireMap(json, 'worktree', context: 'WorktreeCreatedEvent'),
        ),
      );
    case EventKind.worktreeOpened:
      return WorktreeOpenedEvent(
        workspace: WorkspaceInfo.fromJson(
          requireMap(json, 'workspace', context: 'WorktreeOpenedEvent'),
        ),
        worktree: WorktreeInfo.fromJson(
          requireMap(json, 'worktree', context: 'WorktreeOpenedEvent'),
        ),
        alreadyOpen: requireBool(
          json,
          'already_open',
          context: 'WorktreeOpenedEvent',
        ),
      );
    case EventKind.worktreeRemoved:
      final wsJson = optionalMap(
        json,
        'workspace',
        context: 'WorktreeRemovedEvent',
      );
      return WorktreeRemovedEvent(
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'WorktreeRemovedEvent',
        ),
        worktree: WorktreeInfo.fromJson(
          requireMap(json, 'worktree', context: 'WorktreeRemovedEvent'),
        ),
        forced: requireBool(json, 'forced', context: 'WorktreeRemovedEvent'),
        workspace: wsJson == null ? null : WorkspaceInfo.fromJson(wsJson),
      );
    case EventKind.tabCreated:
      return TabCreatedEvent(
        tab: TabInfo.fromJson(
          requireMap(json, 'tab', context: 'TabCreatedEvent'),
        ),
      );
    case EventKind.tabClosed:
      return TabClosedEvent(
        tabId: requireString(json, 'tab_id', context: 'TabClosedEvent'),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'TabClosedEvent',
        ),
      );
    case EventKind.tabRenamed:
      return TabRenamedEvent(
        tabId: requireString(json, 'tab_id', context: 'TabRenamedEvent'),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'TabRenamedEvent',
        ),
        label: requireString(json, 'label', context: 'TabRenamedEvent'),
      );
    case EventKind.tabMoved:
      return TabMovedEvent(
        tabId: requireString(json, 'tab_id', context: 'TabMovedEvent'),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'TabMovedEvent',
        ),
        insertIndex: requireUint(
          json,
          'insert_index',
          context: 'TabMovedEvent',
        ),
        tabs: requireModelList(
          json,
          'tabs',
          TabInfo.fromJson,
          context: 'TabMovedEvent',
        ),
      );
    case EventKind.tabFocused:
      return TabFocusedEvent(
        tabId: requireString(json, 'tab_id', context: 'TabFocusedEvent'),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'TabFocusedEvent',
        ),
      );
    case EventKind.paneCreated:
      return PaneCreatedEvent(
        pane: PaneInfo.fromJson(
          requireMap(json, 'pane', context: 'PaneCreatedEvent'),
        ),
      );
    case EventKind.paneClosed:
      return PaneClosedEvent(
        paneId: requireString(json, 'pane_id', context: 'PaneClosedEvent'),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'PaneClosedEvent',
        ),
      );
    case EventKind.paneUpdated:
      return PaneUpdatedEvent(
        pane: PaneInfo.fromJson(
          requireMap(json, 'pane', context: 'PaneUpdatedEvent'),
        ),
      );
    case EventKind.paneFocused:
      return PaneFocusedEvent(
        paneId: requireString(json, 'pane_id', context: 'PaneFocusedEvent'),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'PaneFocusedEvent',
        ),
      );
    case EventKind.paneMoved:
      final createdTabJson = optionalMap(
        json,
        'created_tab',
        context: 'PaneMovedEvent',
      );
      final createdWsJson = optionalMap(
        json,
        'created_workspace',
        context: 'PaneMovedEvent',
      );
      return PaneMovedEvent(
        previousPaneId: requireString(
          json,
          'previous_pane_id',
          context: 'PaneMovedEvent',
        ),
        previousWorkspaceId: requireString(
          json,
          'previous_workspace_id',
          context: 'PaneMovedEvent',
        ),
        previousTabId: requireString(
          json,
          'previous_tab_id',
          context: 'PaneMovedEvent',
        ),
        pane: PaneInfo.fromJson(
          requireMap(json, 'pane', context: 'PaneMovedEvent'),
        ),
        closedTabId: optionalString(
          json,
          'closed_tab_id',
          context: 'PaneMovedEvent',
        ),
        closedWorkspaceId: optionalString(
          json,
          'closed_workspace_id',
          context: 'PaneMovedEvent',
        ),
        createdTab: createdTabJson == null
            ? null
            : TabInfo.fromJson(createdTabJson),
        createdWorkspace: createdWsJson == null
            ? null
            : WorkspaceInfo.fromJson(createdWsJson),
      );
    case EventKind.paneOutputChanged:
      return PaneOutputChangedEvent(
        paneId: requireString(
          json,
          'pane_id',
          context: 'PaneOutputChangedEvent',
        ),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'PaneOutputChangedEvent',
        ),
        revision: requireUint(
          json,
          'revision',
          context: 'PaneOutputChangedEvent',
        ),
      );
    case EventKind.paneExited:
      return PaneExitedEvent(
        paneId: requireString(json, 'pane_id', context: 'PaneExitedEvent'),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'PaneExitedEvent',
        ),
      );
    case EventKind.paneAgentDetected:
      final finalStatusRaw = optionalString(
        json,
        'final_status',
        context: 'PaneAgentDetectedEvent',
      );
      return PaneAgentDetectedEvent(
        paneId: requireString(
          json,
          'pane_id',
          context: 'PaneAgentDetectedEvent',
        ),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'PaneAgentDetectedEvent',
        ),
        agent: optionalString(
          json,
          'agent',
          context: 'PaneAgentDetectedEvent',
        ),
        finalStatus: finalStatusRaw == null
            ? null
            : AgentStatus.fromJson(finalStatusRaw),
        released: optionalStrictBool(
          json,
          'released',
          context: 'PaneAgentDetectedEvent',
        ),
      );
    case EventKind.paneAgentStatusChanged:
      return PaneAgentStatusChangedEventData(
        paneId: requireString(
          json,
          'pane_id',
          context: 'PaneAgentStatusChangedEventData',
        ),
        workspaceId: requireString(
          json,
          'workspace_id',
          context: 'PaneAgentStatusChangedEventData',
        ),
        agentStatus: AgentStatus.fromJson(
          requireString(
            json,
            'agent_status',
            context: 'PaneAgentStatusChangedEventData',
          ),
        ),
        agent: optionalString(
          json,
          'agent',
          context: 'PaneAgentStatusChangedEventData',
        ),
        displayAgent: optionalString(
          json,
          'display_agent',
          context: 'PaneAgentStatusChangedEventData',
        ),
        title: optionalString(
          json,
          'title',
          context: 'PaneAgentStatusChangedEventData',
        ),
        stateLabels: defaultedStringMap(
          json,
          'state_labels',
          context: 'PaneAgentStatusChangedEventData',
        ),
      );
    case EventKind.layoutUpdated:
      return LayoutUpdatedEvent(
        layout: PaneLayoutSnapshot.fromJson(
          requireMap(json, 'layout', context: 'LayoutUpdatedEvent'),
        ),
      );
  }
}

final class WorkspaceCreatedEvent extends EventData {
  const WorkspaceCreatedEvent({required this.workspace});

  final WorkspaceInfo workspace;

  @override
  EventKind get kind => EventKind.workspaceCreated;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace': workspace.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceCreatedEvent &&
          runtimeType == other.runtimeType &&
          workspace == other.workspace;

  @override
  int get hashCode => Object.hash(kind, workspace);
}

final class WorkspaceUpdatedEvent extends EventData {
  const WorkspaceUpdatedEvent({required this.workspace});

  final WorkspaceInfo workspace;

  @override
  EventKind get kind => EventKind.workspaceUpdated;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace': workspace.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceUpdatedEvent &&
          runtimeType == other.runtimeType &&
          workspace == other.workspace;

  @override
  int get hashCode => Object.hash(kind, workspace);
}

final class WorkspaceMetadataUpdatedEvent extends EventData {
  const WorkspaceMetadataUpdatedEvent({required this.workspace});

  final WorkspaceInfo workspace;

  @override
  EventKind get kind => EventKind.workspaceMetadataUpdated;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace': workspace.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceMetadataUpdatedEvent &&
          runtimeType == other.runtimeType &&
          workspace == other.workspace;

  @override
  int get hashCode => Object.hash(kind, workspace);
}

final class WorkspaceClosedEvent extends EventData {
  const WorkspaceClosedEvent({required this.workspaceId, this.workspace});

  final String workspaceId;
  final WorkspaceInfo? workspace;

  @override
  EventKind get kind => EventKind.workspaceClosed;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace_id': workspaceId,
    if (workspace != null) 'workspace': workspace!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceClosedEvent &&
          runtimeType == other.runtimeType &&
          workspaceId == other.workspaceId &&
          workspace == other.workspace;

  @override
  int get hashCode => Object.hash(kind, workspaceId, workspace);
}

final class WorkspaceRenamedEvent extends EventData {
  const WorkspaceRenamedEvent({required this.workspaceId, required this.label});

  final String workspaceId;
  final String label;

  @override
  EventKind get kind => EventKind.workspaceRenamed;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace_id': workspaceId,
    'label': label,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceRenamedEvent &&
          runtimeType == other.runtimeType &&
          workspaceId == other.workspaceId &&
          label == other.label;

  @override
  int get hashCode => Object.hash(kind, workspaceId, label);
}

final class WorkspaceMovedEvent extends EventData {
  WorkspaceMovedEvent({
    required this.workspaceId,
    required this.insertIndex,
    required List<WorkspaceInfo> workspaces,
  }) : workspaces = List<WorkspaceInfo>.unmodifiable(workspaces);

  final String workspaceId;
  final int insertIndex;
  final List<WorkspaceInfo> workspaces;

  @override
  EventKind get kind => EventKind.workspaceMoved;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace_id': workspaceId,
    'insert_index': insertIndex,
    'workspaces': workspaces.map((e) => e.toJson()).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceMovedEvent &&
          runtimeType == other.runtimeType &&
          workspaceId == other.workspaceId &&
          insertIndex == other.insertIndex &&
          listEquals(workspaces, other.workspaces);

  @override
  int get hashCode =>
      Object.hash(kind, workspaceId, insertIndex, Object.hashAll(workspaces));
}

final class WorkspaceReorderedEvent extends EventData {
  WorkspaceReorderedEvent({
    required List<String> workspaceIds,
    required List<WorkspaceInfo> workspaces,
    this.beforeWorkspaceId,
  }) : workspaceIds = List<String>.unmodifiable(workspaceIds),
       workspaces = List<WorkspaceInfo>.unmodifiable(workspaces);

  final List<String> workspaceIds;
  final List<WorkspaceInfo> workspaces;
  final String? beforeWorkspaceId;

  @override
  EventKind get kind => EventKind.workspaceReordered;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace_ids': workspaceIds,
    'workspaces': workspaces.map((e) => e.toJson()).toList(),
    if (beforeWorkspaceId != null) 'before_workspace_id': beforeWorkspaceId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceReorderedEvent &&
          runtimeType == other.runtimeType &&
          listEquals(workspaceIds, other.workspaceIds) &&
          listEquals(workspaces, other.workspaces) &&
          beforeWorkspaceId == other.beforeWorkspaceId;

  @override
  int get hashCode => Object.hash(
    kind,
    Object.hashAll(workspaceIds),
    Object.hashAll(workspaces),
    beforeWorkspaceId,
  );
}

final class WorkspaceFocusedEvent extends EventData {
  const WorkspaceFocusedEvent({required this.workspaceId});

  final String workspaceId;

  @override
  EventKind get kind => EventKind.workspaceFocused;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace_id': workspaceId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceFocusedEvent &&
          runtimeType == other.runtimeType &&
          workspaceId == other.workspaceId;

  @override
  int get hashCode => Object.hash(kind, workspaceId);
}

final class WorktreeCreatedEvent extends EventData {
  const WorktreeCreatedEvent({
    required this.workspace,
    required this.worktree,
  });

  final WorkspaceInfo workspace;
  final WorktreeInfo worktree;

  @override
  EventKind get kind => EventKind.worktreeCreated;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace': workspace.toJson(),
    'worktree': worktree.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorktreeCreatedEvent &&
          runtimeType == other.runtimeType &&
          workspace == other.workspace &&
          worktree == other.worktree;

  @override
  int get hashCode => Object.hash(kind, workspace, worktree);
}

final class WorktreeOpenedEvent extends EventData {
  const WorktreeOpenedEvent({
    required this.workspace,
    required this.worktree,
    required this.alreadyOpen,
  });

  final WorkspaceInfo workspace;
  final WorktreeInfo worktree;
  final bool alreadyOpen;

  @override
  EventKind get kind => EventKind.worktreeOpened;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace': workspace.toJson(),
    'worktree': worktree.toJson(),
    'already_open': alreadyOpen,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorktreeOpenedEvent &&
          runtimeType == other.runtimeType &&
          workspace == other.workspace &&
          worktree == other.worktree &&
          alreadyOpen == other.alreadyOpen;

  @override
  int get hashCode => Object.hash(kind, workspace, worktree, alreadyOpen);
}

final class WorktreeRemovedEvent extends EventData {
  const WorktreeRemovedEvent({
    required this.workspaceId,
    required this.worktree,
    required this.forced,
    this.workspace,
  });

  final String workspaceId;
  final WorktreeInfo worktree;
  final bool forced;
  final WorkspaceInfo? workspace;

  @override
  EventKind get kind => EventKind.worktreeRemoved;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'workspace_id': workspaceId,
    'worktree': worktree.toJson(),
    'forced': forced,
    if (workspace != null) 'workspace': workspace!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorktreeRemovedEvent &&
          runtimeType == other.runtimeType &&
          workspaceId == other.workspaceId &&
          worktree == other.worktree &&
          forced == other.forced &&
          workspace == other.workspace;

  @override
  int get hashCode => Object.hash(kind, workspaceId, worktree, forced, workspace);
}

final class TabCreatedEvent extends EventData {
  const TabCreatedEvent({required this.tab});

  final TabInfo tab;

  @override
  EventKind get kind => EventKind.tabCreated;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'tab': tab.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TabCreatedEvent &&
          runtimeType == other.runtimeType &&
          tab == other.tab;

  @override
  int get hashCode => Object.hash(kind, tab);
}

final class TabClosedEvent extends EventData {
  const TabClosedEvent({required this.tabId, required this.workspaceId});

  final String tabId;
  final String workspaceId;

  @override
  EventKind get kind => EventKind.tabClosed;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'tab_id': tabId,
    'workspace_id': workspaceId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TabClosedEvent &&
          runtimeType == other.runtimeType &&
          tabId == other.tabId &&
          workspaceId == other.workspaceId;

  @override
  int get hashCode => Object.hash(kind, tabId, workspaceId);
}

final class TabRenamedEvent extends EventData {
  const TabRenamedEvent({
    required this.tabId,
    required this.workspaceId,
    required this.label,
  });

  final String tabId;
  final String workspaceId;
  final String label;

  @override
  EventKind get kind => EventKind.tabRenamed;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'tab_id': tabId,
    'workspace_id': workspaceId,
    'label': label,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TabRenamedEvent &&
          runtimeType == other.runtimeType &&
          tabId == other.tabId &&
          workspaceId == other.workspaceId &&
          label == other.label;

  @override
  int get hashCode => Object.hash(kind, tabId, workspaceId, label);
}

final class TabMovedEvent extends EventData {
  TabMovedEvent({
    required this.tabId,
    required this.workspaceId,
    required this.insertIndex,
    required List<TabInfo> tabs,
  }) : tabs = List<TabInfo>.unmodifiable(tabs);

  final String tabId;
  final String workspaceId;
  final int insertIndex;
  final List<TabInfo> tabs;

  @override
  EventKind get kind => EventKind.tabMoved;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'tab_id': tabId,
    'workspace_id': workspaceId,
    'insert_index': insertIndex,
    'tabs': tabs.map((e) => e.toJson()).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TabMovedEvent &&
          runtimeType == other.runtimeType &&
          tabId == other.tabId &&
          workspaceId == other.workspaceId &&
          insertIndex == other.insertIndex &&
          listEquals(tabs, other.tabs);

  @override
  int get hashCode =>
      Object.hash(kind, tabId, workspaceId, insertIndex, Object.hashAll(tabs));
}

final class TabFocusedEvent extends EventData {
  const TabFocusedEvent({required this.tabId, required this.workspaceId});

  final String tabId;
  final String workspaceId;

  @override
  EventKind get kind => EventKind.tabFocused;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'tab_id': tabId,
    'workspace_id': workspaceId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TabFocusedEvent &&
          runtimeType == other.runtimeType &&
          tabId == other.tabId &&
          workspaceId == other.workspaceId;

  @override
  int get hashCode => Object.hash(kind, tabId, workspaceId);
}

final class PaneCreatedEvent extends EventData {
  const PaneCreatedEvent({required this.pane});

  final PaneInfo pane;

  @override
  EventKind get kind => EventKind.paneCreated;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'pane': pane.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneCreatedEvent &&
          runtimeType == other.runtimeType &&
          pane == other.pane;

  @override
  int get hashCode => Object.hash(kind, pane);
}

final class PaneClosedEvent extends EventData {
  const PaneClosedEvent({required this.paneId, required this.workspaceId});

  final String paneId;
  final String workspaceId;

  @override
  EventKind get kind => EventKind.paneClosed;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'pane_id': paneId,
    'workspace_id': workspaceId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneClosedEvent &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId;

  @override
  int get hashCode => Object.hash(kind, paneId, workspaceId);
}

final class PaneUpdatedEvent extends EventData {
  const PaneUpdatedEvent({required this.pane});

  final PaneInfo pane;

  @override
  EventKind get kind => EventKind.paneUpdated;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'pane': pane.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneUpdatedEvent &&
          runtimeType == other.runtimeType &&
          pane == other.pane;

  @override
  int get hashCode => Object.hash(kind, pane);
}

final class PaneFocusedEvent extends EventData {
  const PaneFocusedEvent({required this.paneId, required this.workspaceId});

  final String paneId;
  final String workspaceId;

  @override
  EventKind get kind => EventKind.paneFocused;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'pane_id': paneId,
    'workspace_id': workspaceId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneFocusedEvent &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId;

  @override
  int get hashCode => Object.hash(kind, paneId, workspaceId);
}

final class PaneMovedEvent extends EventData {
  const PaneMovedEvent({
    required this.previousPaneId,
    required this.previousWorkspaceId,
    required this.previousTabId,
    required this.pane,
    this.closedTabId,
    this.closedWorkspaceId,
    this.createdTab,
    this.createdWorkspace,
  });

  final String previousPaneId;
  final String previousWorkspaceId;
  final String previousTabId;
  final PaneInfo pane;
  final String? closedTabId;
  final String? closedWorkspaceId;
  final TabInfo? createdTab;
  final WorkspaceInfo? createdWorkspace;

  @override
  EventKind get kind => EventKind.paneMoved;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'previous_pane_id': previousPaneId,
    'previous_workspace_id': previousWorkspaceId,
    'previous_tab_id': previousTabId,
    'pane': pane.toJson(),
    if (closedTabId != null) 'closed_tab_id': closedTabId,
    if (closedWorkspaceId != null) 'closed_workspace_id': closedWorkspaceId,
    if (createdTab != null) 'created_tab': createdTab!.toJson(),
    if (createdWorkspace != null)
      'created_workspace': createdWorkspace!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneMovedEvent &&
          runtimeType == other.runtimeType &&
          previousPaneId == other.previousPaneId &&
          previousWorkspaceId == other.previousWorkspaceId &&
          previousTabId == other.previousTabId &&
          pane == other.pane &&
          closedTabId == other.closedTabId &&
          closedWorkspaceId == other.closedWorkspaceId &&
          createdTab == other.createdTab &&
          createdWorkspace == other.createdWorkspace;

  @override
  int get hashCode => Object.hash(
    kind,
    previousPaneId,
    previousWorkspaceId,
    previousTabId,
    pane,
    closedTabId,
    closedWorkspaceId,
    createdTab,
    createdWorkspace,
  );
}

final class PaneOutputChangedEvent extends EventData {
  const PaneOutputChangedEvent({
    required this.paneId,
    required this.workspaceId,
    required this.revision,
  });

  final String paneId;
  final String workspaceId;
  final int revision;

  @override
  EventKind get kind => EventKind.paneOutputChanged;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'pane_id': paneId,
    'workspace_id': workspaceId,
    'revision': revision,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneOutputChangedEvent &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId &&
          revision == other.revision;

  @override
  int get hashCode => Object.hash(kind, paneId, workspaceId, revision);
}

final class PaneExitedEvent extends EventData {
  const PaneExitedEvent({required this.paneId, required this.workspaceId});

  final String paneId;
  final String workspaceId;

  @override
  EventKind get kind => EventKind.paneExited;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'pane_id': paneId,
    'workspace_id': workspaceId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneExitedEvent &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId;

  @override
  int get hashCode => Object.hash(kind, paneId, workspaceId);
}

final class PaneAgentDetectedEvent extends EventData {
  const PaneAgentDetectedEvent({
    required this.paneId,
    required this.workspaceId,
    this.agent,
    this.finalStatus,
    this.released,
  });

  final String paneId;
  final String workspaceId;
  final String? agent;
  final AgentStatus? finalStatus;
  final bool? released;

  @override
  EventKind get kind => EventKind.paneAgentDetected;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'pane_id': paneId,
    'workspace_id': workspaceId,
    if (agent != null) 'agent': agent,
    if (finalStatus != null) 'final_status': finalStatus!.wireValue,
    if (released != null) 'released': released,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneAgentDetectedEvent &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId &&
          agent == other.agent &&
          finalStatus == other.finalStatus &&
          released == other.released;

  @override
  int get hashCode =>
      Object.hash(kind, paneId, workspaceId, agent, finalStatus, released);
}

final class PaneAgentStatusChangedEventData extends EventData {
  PaneAgentStatusChangedEventData({
    required this.paneId,
    required this.workspaceId,
    required this.agentStatus,
    this.agent,
    this.displayAgent,
    this.title,
    Map<String, String> stateLabels = const {},
  }) : stateLabels = Map<String, String>.unmodifiable(stateLabels);

  final String paneId;
  final String workspaceId;
  final AgentStatus agentStatus;
  final String? agent;
  final String? displayAgent;
  final String? title;
  final Map<String, String> stateLabels;

  @override
  EventKind get kind => EventKind.paneAgentStatusChanged;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'pane_id': paneId,
    'workspace_id': workspaceId,
    'agent_status': agentStatus.wireValue,
    if (agent != null) 'agent': agent,
    if (displayAgent != null) 'display_agent': displayAgent,
    if (title != null) 'title': title,
    if (stateLabels.isNotEmpty) 'state_labels': stateLabels,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneAgentStatusChangedEventData &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId &&
          agentStatus == other.agentStatus &&
          agent == other.agent &&
          displayAgent == other.displayAgent &&
          title == other.title &&
          mapEquals(stateLabels, other.stateLabels);

  @override
  int get hashCode => Object.hash(
    kind,
    paneId,
    workspaceId,
    agentStatus,
    agent,
    displayAgent,
    title,
    hashMap(stateLabels),
  );
}

final class LayoutUpdatedEvent extends EventData {
  const LayoutUpdatedEvent({required this.layout});

  final PaneLayoutSnapshot layout;

  @override
  EventKind get kind => EventKind.layoutUpdated;

  @override
  Map<String, dynamic> toJson() => {
    'type': kind.wireValue,
    'layout': layout.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LayoutUpdatedEvent &&
          runtimeType == other.runtimeType &&
          layout == other.layout;

  @override
  int get hashCode => Object.hash(kind, layout);
}

/// Top-level global event envelope matching `#/schemas/event`.
final class EventEnvelope {
  const EventEnvelope({required this.event, required this.data});

  /// Parses an [EventEnvelope], throwing [FormatException] on unknown `event`.
  factory EventEnvelope.fromJson(Map<String, dynamic> json) {
    final eventRaw = requireString(json, 'event', context: 'EventEnvelope');
    final dataMap = requireMap(json, 'data', context: 'EventEnvelope');
    final kind = EventKind.fromJson(eventRaw);
    return EventEnvelope(event: kind, data: _parseEventData(kind, dataMap));
  }

  /// Parses an [EventEnvelope], returning `null` if `event` is unrecognized for
  /// forward compatibility (§2.3) while still throwing [FormatException] when
  /// `event`/`data` are missing or malformed.
  static EventEnvelope? tryParse(
    Map<String, dynamic> json, {
    void Function(String eventName)? onUnknownEvent,
  }) {
    final eventRaw = requireString(json, 'event', context: 'EventEnvelope');
    final dataMap = requireMap(json, 'data', context: 'EventEnvelope');
    final kind = EventKind.tryFromJson(eventRaw);
    if (kind == null) {
      onUnknownEvent?.call(eventRaw);
      return null;
    }
    return EventEnvelope(event: kind, data: _parseEventData(kind, dataMap));
  }

  final EventKind event;
  final EventData data;

  Map<String, dynamic> toJson() => {
    'event': event.wireValue,
    'data': data.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EventEnvelope &&
          runtimeType == other.runtimeType &&
          event == other.event &&
          data == other.data;

  @override
  int get hashCode => Object.hash(event, data);
}

/// Targeted pane subscription event kinds matching `#/schemas/subscription_event`.
enum SubscriptionEventKind {
  paneOutputMatched('pane.output_matched'),
  paneAgentStatusChanged('pane.agent_status_changed'),
  paneScrollChanged('pane.scroll_changed');

  const SubscriptionEventKind(this.wireValue);

  final String wireValue;

  static SubscriptionEventKind fromJson(String value) {
    for (final kind in SubscriptionEventKind.values) {
      if (kind.wireValue == value) return kind;
    }
    throw FormatException('Unknown SubscriptionEventKind: "$value".');
  }
}

/// Sealed union for `#/schemas/subscription_event/$defs/SubscriptionEventData`.
sealed class SubscriptionEventData {
  const SubscriptionEventData();

  SubscriptionEventKind get kind;

  Map<String, dynamic> toJson();
}

final class PaneOutputMatchedEvent extends SubscriptionEventData {
  const PaneOutputMatchedEvent({
    required this.paneId,
    required this.matchedLine,
    required this.read,
  });

  factory PaneOutputMatchedEvent.fromJson(Map<String, dynamic> json) {
    return PaneOutputMatchedEvent(
      paneId: requireString(json, 'pane_id', context: 'PaneOutputMatchedEvent'),
      matchedLine: requireString(
        json,
        'matched_line',
        context: 'PaneOutputMatchedEvent',
      ),
      read: PaneReadResult.fromJson(
        requireMap(json, 'read', context: 'PaneOutputMatchedEvent'),
      ),
    );
  }

  final String paneId;
  final String matchedLine;
  final PaneReadResult read;

  @override
  SubscriptionEventKind get kind => SubscriptionEventKind.paneOutputMatched;

  @override
  Map<String, dynamic> toJson() => {
    'pane_id': paneId,
    'matched_line': matchedLine,
    'read': read.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneOutputMatchedEvent &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          matchedLine == other.matchedLine &&
          read == other.read;

  @override
  int get hashCode => Object.hash(kind, paneId, matchedLine, read);
}

final class PaneAgentStatusChangedSubscriptionEvent
    extends SubscriptionEventData {
  PaneAgentStatusChangedSubscriptionEvent({
    required this.paneId,
    required this.workspaceId,
    required this.agentStatus,
    this.agent,
    this.displayAgent,
    this.title,
    Map<String, String> stateLabels = const {},
  }) : stateLabels = Map<String, String>.unmodifiable(stateLabels);

  factory PaneAgentStatusChangedSubscriptionEvent.fromJson(
    Map<String, dynamic> json,
  ) {
    return PaneAgentStatusChangedSubscriptionEvent(
      paneId: requireString(
        json,
        'pane_id',
        context: 'PaneAgentStatusChangedSubscriptionEvent',
      ),
      workspaceId: requireString(
        json,
        'workspace_id',
        context: 'PaneAgentStatusChangedSubscriptionEvent',
      ),
      agentStatus: AgentStatus.fromJson(
        requireString(
          json,
          'agent_status',
          context: 'PaneAgentStatusChangedSubscriptionEvent',
        ),
      ),
      agent: optionalString(
        json,
        'agent',
        context: 'PaneAgentStatusChangedSubscriptionEvent',
      ),
      displayAgent: optionalString(
        json,
        'display_agent',
        context: 'PaneAgentStatusChangedSubscriptionEvent',
      ),
      title: optionalString(
        json,
        'title',
        context: 'PaneAgentStatusChangedSubscriptionEvent',
      ),
      stateLabels: defaultedStringMap(
        json,
        'state_labels',
        context: 'PaneAgentStatusChangedSubscriptionEvent',
      ),
    );
  }

  final String paneId;
  final String workspaceId;
  final AgentStatus agentStatus;
  final String? agent;
  final String? displayAgent;
  final String? title;
  final Map<String, String> stateLabels;

  @override
  SubscriptionEventKind get kind =>
      SubscriptionEventKind.paneAgentStatusChanged;

  @override
  Map<String, dynamic> toJson() => {
    'pane_id': paneId,
    'workspace_id': workspaceId,
    'agent_status': agentStatus.wireValue,
    if (agent != null) 'agent': agent,
    if (displayAgent != null) 'display_agent': displayAgent,
    if (title != null) 'title': title,
    if (stateLabels.isNotEmpty) 'state_labels': stateLabels,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneAgentStatusChangedSubscriptionEvent &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId &&
          agentStatus == other.agentStatus &&
          agent == other.agent &&
          displayAgent == other.displayAgent &&
          title == other.title &&
          mapEquals(stateLabels, other.stateLabels);

  @override
  int get hashCode => Object.hash(
    kind,
    paneId,
    workspaceId,
    agentStatus,
    agent,
    displayAgent,
    title,
    hashMap(stateLabels),
  );
}

final class PaneScrollChangedEvent extends SubscriptionEventData {
  const PaneScrollChangedEvent({
    required this.paneId,
    required this.workspaceId,
    required this.scroll,
  });

  factory PaneScrollChangedEvent.fromJson(Map<String, dynamic> json) {
    return PaneScrollChangedEvent(
      paneId: requireString(json, 'pane_id', context: 'PaneScrollChangedEvent'),
      workspaceId: requireString(
        json,
        'workspace_id',
        context: 'PaneScrollChangedEvent',
      ),
      scroll: PaneScrollInfo.fromJson(
        requireMap(json, 'scroll', context: 'PaneScrollChangedEvent'),
      ),
    );
  }

  final String paneId;
  final String workspaceId;
  final PaneScrollInfo scroll;

  @override
  SubscriptionEventKind get kind => SubscriptionEventKind.paneScrollChanged;

  @override
  Map<String, dynamic> toJson() => {
    'pane_id': paneId,
    'workspace_id': workspaceId,
    'scroll': scroll.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneScrollChangedEvent &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId &&
          scroll == other.scroll;

  @override
  int get hashCode => Object.hash(kind, paneId, workspaceId, scroll);
}

/// Top-level targeted pane subscription envelope matching `#/schemas/subscription_event`.
final class SubscriptionEventEnvelope {
  const SubscriptionEventEnvelope({required this.event, required this.data});

  factory SubscriptionEventEnvelope.fromJson(Map<String, dynamic> json) {
    final kind = SubscriptionEventKind.fromJson(
      requireString(json, 'event', context: 'SubscriptionEventEnvelope'),
    );
    final dataMap = requireMap(
      json,
      'data',
      context: 'SubscriptionEventEnvelope',
    );
    final data = switch (kind) {
      SubscriptionEventKind.paneOutputMatched =>
        PaneOutputMatchedEvent.fromJson(dataMap),
      SubscriptionEventKind.paneAgentStatusChanged =>
        PaneAgentStatusChangedSubscriptionEvent.fromJson(dataMap),
      SubscriptionEventKind.paneScrollChanged =>
        PaneScrollChangedEvent.fromJson(dataMap),
    };
    return SubscriptionEventEnvelope(event: kind, data: data);
  }

  final SubscriptionEventKind event;
  final SubscriptionEventData data;

  Map<String, dynamic> toJson() => {
    'event': event.wireValue,
    'data': data.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SubscriptionEventEnvelope &&
          runtimeType == other.runtimeType &&
          event == other.event &&
          data == other.data;

  @override
  int get hashCode => Object.hash(event, data);
}
