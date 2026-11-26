/// Core Protocol 22 domain models derived from `docs/protocol/herdr-protocol-22.json`.
library;

import 'errors.dart';
import 'json_helpers.dart';
import 'methods.dart';

/// Agent lifecycle state reported on workspaces, tabs, panes, and agents.
enum AgentStatus {
  idle('idle'),
  working('working'),
  blocked('blocked'),
  done('done'),
  unknown('unknown');

  const AgentStatus(this.wireValue);

  final String wireValue;

  static AgentStatus fromJson(String value) {
    for (final status in AgentStatus.values) {
      if (status.wireValue == value) return status;
    }
    throw FormatException('Unknown AgentStatus: "$value".');
  }
}

/// Kind of reference carried by [AgentSessionInfo].
enum AgentSessionRefKind {
  id('id'),
  path('path');

  const AgentSessionRefKind(this.wireValue);

  final String wireValue;

  static AgentSessionRefKind fromJson(String value) {
    for (final kind in AgentSessionRefKind.values) {
      if (kind.wireValue == value) return kind;
    }
    throw FormatException('Unknown AgentSessionRefKind: "$value".');
  }
}

/// Reference to an active agent session attached to a pane.
final class AgentSessionInfo {
  const AgentSessionInfo({
    required this.source,
    required this.agent,
    required this.kind,
    required this.value,
  });

  factory AgentSessionInfo.fromJson(Map<String, dynamic> json) {
    return AgentSessionInfo(
      source: requireString(json, 'source', context: 'AgentSessionInfo'),
      agent: requireString(json, 'agent', context: 'AgentSessionInfo'),
      kind: AgentSessionRefKind.fromJson(
        requireString(json, 'kind', context: 'AgentSessionInfo'),
      ),
      value: requireString(json, 'value', context: 'AgentSessionInfo'),
    );
  }

  final String source;
  final String agent;
  final AgentSessionRefKind kind;
  final String value;

  Map<String, dynamic> toJson() => {
    'source': source,
    'agent': agent,
    'kind': kind.wireValue,
    'value': value,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AgentSessionInfo &&
          runtimeType == other.runtimeType &&
          source == other.source &&
          agent == other.agent &&
          kind == other.kind &&
          value == other.value;

  @override
  int get hashCode => Object.hash(source, agent, kind, value);
}

/// Optional server capabilities returned in a `pong` handshake response.
final class ServerCapabilities {
  const ServerCapabilities({
    required this.liveHandoff,
    this.detachedServerDaemon = false,
    this.endpointProtocolGeneration,
    this.surfaceInterest = false,
    this.healthCheck = false,
  });

  factory ServerCapabilities.fromJson(Map<String, dynamic> json) {
    return ServerCapabilities(
      liveHandoff: requireBool(
        json,
        'live_handoff',
        context: 'ServerCapabilities',
      ),
      detachedServerDaemon: defaultedBool(
        json,
        'detached_server_daemon',
        context: 'ServerCapabilities',
      ),
      endpointProtocolGeneration: optionalUint32(
        json,
        'endpoint_protocol_generation',
        context: 'ServerCapabilities',
      ),
      surfaceInterest: defaultedBool(
        json,
        'surface_interest',
        context: 'ServerCapabilities',
      ),
      healthCheck: defaultedBool(
        json,
        'health_check',
        context: 'ServerCapabilities',
      ),
    );
  }

  final bool liveHandoff;
  final bool detachedServerDaemon;
  final int? endpointProtocolGeneration;
  final bool surfaceInterest;
  final bool healthCheck;

  Map<String, dynamic> toJson() => {
    'live_handoff': liveHandoff,
    'detached_server_daemon': detachedServerDaemon,
    if (endpointProtocolGeneration != null)
      'endpoint_protocol_generation': endpointProtocolGeneration,
    'surface_interest': surfaceInterest,
    'health_check': healthCheck,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ServerCapabilities &&
          runtimeType == other.runtimeType &&
          liveHandoff == other.liveHandoff &&
          detachedServerDaemon == other.detachedServerDaemon &&
          endpointProtocolGeneration == other.endpointProtocolGeneration &&
          surfaceInterest == other.surfaceInterest &&
          healthCheck == other.healthCheck;

  @override
  int get hashCode => Object.hash(
    liveHandoff,
    detachedServerDaemon,
    endpointProtocolGeneration,
    surfaceInterest,
    healthCheck,
  );
}

/// Response result for `ping` (`result.type == "pong"`).
final class PingResult {
  const PingResult({
    required this.version,
    required this.protocol,
    this.capabilities,
  });

  factory PingResult.fromJson(Map<String, dynamic> json) {
    final type = requireString(json, 'type', context: 'PingResult');
    if (type != 'pong') {
      throw FormatException('Expected PingResult type "pong", got "$type".');
    }
    final capabilitiesJson = optionalMap(
      json,
      'capabilities',
      context: 'PingResult',
    );
    return PingResult(
      version: requireString(json, 'version', context: 'PingResult'),
      protocol: requireUint32(json, 'protocol', context: 'PingResult'),
      capabilities: capabilitiesJson == null
          ? null
          : ServerCapabilities.fromJson(capabilitiesJson),
    );
  }

  final String version;
  final int protocol;
  final ServerCapabilities? capabilities;

  bool get isSupportedProtocol => protocol == herdrProtocolVersion;

  /// Throws a fatal non-retryable [HerdrTransportError] if [protocol] != 22.
  void assertSupportedProtocol() {
    if (!isSupportedProtocol) {
      throw HerdrTransportError(
        kind: HerdrTransportErrorKind.protocolMismatch,
        message: 'Expected $herdrProtocolVersion, got $protocol.',
        isRetryable: false,
      );
    }
  }

  Map<String, dynamic> toJson() => {
    'type': 'pong',
    'version': version,
    'protocol': protocol,
    if (capabilities != null) 'capabilities': capabilities!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PingResult &&
          runtimeType == other.runtimeType &&
          version == other.version &&
          protocol == other.protocol &&
          capabilities == other.capabilities;

  @override
  int get hashCode => Object.hash(version, protocol, capabilities);
}

/// Git worktree metadata attached to a [WorkspaceInfo].
final class WorkspaceWorktreeInfo {
  const WorkspaceWorktreeInfo({
    required this.repoKey,
    required this.repoName,
    required this.repoRoot,
    required this.checkoutPath,
    required this.isLinkedWorktree,
  });

  factory WorkspaceWorktreeInfo.fromJson(Map<String, dynamic> json) {
    return WorkspaceWorktreeInfo(
      repoKey: requireString(
        json,
        'repo_key',
        context: 'WorkspaceWorktreeInfo',
      ),
      repoName: requireString(
        json,
        'repo_name',
        context: 'WorkspaceWorktreeInfo',
      ),
      repoRoot: requireString(
        json,
        'repo_root',
        context: 'WorkspaceWorktreeInfo',
      ),
      checkoutPath: requireString(
        json,
        'checkout_path',
        context: 'WorkspaceWorktreeInfo',
      ),
      isLinkedWorktree: requireBool(
        json,
        'is_linked_worktree',
        context: 'WorkspaceWorktreeInfo',
      ),
    );
  }

  final String repoKey;
  final String repoName;
  final String repoRoot;
  final String checkoutPath;
  final bool isLinkedWorktree;

  Map<String, dynamic> toJson() => {
    'repo_key': repoKey,
    'repo_name': repoName,
    'repo_root': repoRoot,
    'checkout_path': checkoutPath,
    'is_linked_worktree': isLinkedWorktree,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceWorktreeInfo &&
          runtimeType == other.runtimeType &&
          repoKey == other.repoKey &&
          repoName == other.repoName &&
          repoRoot == other.repoRoot &&
          checkoutPath == other.checkoutPath &&
          isLinkedWorktree == other.isLinkedWorktree;

  @override
  int get hashCode =>
      Object.hash(repoKey, repoName, repoRoot, checkoutPath, isLinkedWorktree);
}

/// Workspace descriptor matching `#/schemas/success_response/$defs/WorkspaceInfo`.
final class WorkspaceInfo {
  WorkspaceInfo({
    required this.workspaceId,
    required this.number,
    required this.label,
    required this.focused,
    required this.paneCount,
    required this.tabCount,
    required this.activeTabId,
    required this.agentStatus,
    Map<String, String> tokens = const {},
    this.worktree,
  }) : tokens = validateTokenMap(tokens, context: 'WorkspaceInfo');

  factory WorkspaceInfo.fromJson(Map<String, dynamic> json) {
    final worktreeJson = optionalMap(
      json,
      'worktree',
      context: 'WorkspaceInfo',
    );
    return WorkspaceInfo(
      workspaceId: requireString(
        json,
        'workspace_id',
        context: 'WorkspaceInfo',
      ),
      number: requireUint(json, 'number', context: 'WorkspaceInfo'),
      label: requireString(json, 'label', context: 'WorkspaceInfo'),
      focused: requireBool(json, 'focused', context: 'WorkspaceInfo'),
      paneCount: requireUint(json, 'pane_count', context: 'WorkspaceInfo'),
      tabCount: requireUint(json, 'tab_count', context: 'WorkspaceInfo'),
      activeTabId: requireString(
        json,
        'active_tab_id',
        context: 'WorkspaceInfo',
      ),
      agentStatus: AgentStatus.fromJson(
        requireString(json, 'agent_status', context: 'WorkspaceInfo'),
      ),
      tokens: defaultedTokenMap(json, 'tokens', context: 'WorkspaceInfo'),
      worktree: worktreeJson == null
          ? null
          : WorkspaceWorktreeInfo.fromJson(worktreeJson),
    );
  }

  final String workspaceId;
  final int number;
  final String label;
  final bool focused;
  final int paneCount;
  final int tabCount;
  final String activeTabId;
  final AgentStatus agentStatus;
  final Map<String, String> tokens;
  final WorkspaceWorktreeInfo? worktree;

  WorkspaceInfo copyWith({
    String? workspaceId,
    int? number,
    String? label,
    bool? focused,
    int? paneCount,
    int? tabCount,
    String? activeTabId,
    AgentStatus? agentStatus,
    Map<String, String>? tokens,
    WorkspaceWorktreeInfo? Function()? worktree,
  }) {
    return WorkspaceInfo(
      workspaceId: workspaceId ?? this.workspaceId,
      number: number ?? this.number,
      label: label ?? this.label,
      focused: focused ?? this.focused,
      paneCount: paneCount ?? this.paneCount,
      tabCount: tabCount ?? this.tabCount,
      activeTabId: activeTabId ?? this.activeTabId,
      agentStatus: agentStatus ?? this.agentStatus,
      tokens: tokens ?? this.tokens,
      worktree: worktree != null ? worktree() : this.worktree,
    );
  }

  Map<String, dynamic> toJson() => {
    'workspace_id': workspaceId,
    'number': number,
    'label': label,
    'focused': focused,
    'pane_count': paneCount,
    'tab_count': tabCount,
    'active_tab_id': activeTabId,
    'agent_status': agentStatus.wireValue,
    if (tokens.isNotEmpty) 'tokens': tokens,
    if (worktree != null) 'worktree': worktree!.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceInfo &&
          runtimeType == other.runtimeType &&
          workspaceId == other.workspaceId &&
          number == other.number &&
          label == other.label &&
          focused == other.focused &&
          paneCount == other.paneCount &&
          tabCount == other.tabCount &&
          activeTabId == other.activeTabId &&
          agentStatus == other.agentStatus &&
          mapEquals(tokens, other.tokens) &&
          worktree == other.worktree;

  @override
  int get hashCode => Object.hash(
    workspaceId,
    number,
    label,
    focused,
    paneCount,
    tabCount,
    activeTabId,
    agentStatus,
    hashMap(tokens),
    worktree,
  );
}

/// Git worktree entry matching `#/schemas/success_response/$defs/WorktreeInfo`.
final class WorktreeInfo {
  const WorktreeInfo({
    required this.path,
    required this.isBare,
    required this.isDetached,
    required this.isPrunable,
    required this.isLinkedWorktree,
    required this.label,
    this.branch,
    this.openWorkspaceId,
  });

  factory WorktreeInfo.fromJson(Map<String, dynamic> json) {
    return WorktreeInfo(
      path: requireString(json, 'path', context: 'WorktreeInfo'),
      isBare: requireBool(json, 'is_bare', context: 'WorktreeInfo'),
      isDetached: requireBool(json, 'is_detached', context: 'WorktreeInfo'),
      isPrunable: requireBool(json, 'is_prunable', context: 'WorktreeInfo'),
      isLinkedWorktree: requireBool(
        json,
        'is_linked_worktree',
        context: 'WorktreeInfo',
      ),
      label: requireString(json, 'label', context: 'WorktreeInfo'),
      branch: optionalString(json, 'branch', context: 'WorktreeInfo'),
      openWorkspaceId: optionalString(
        json,
        'open_workspace_id',
        context: 'WorktreeInfo',
      ),
    );
  }

  final String path;
  final bool isBare;
  final bool isDetached;
  final bool isPrunable;
  final bool isLinkedWorktree;
  final String label;
  final String? branch;
  final String? openWorkspaceId;

  Map<String, dynamic> toJson() => {
    'path': path,
    'is_bare': isBare,
    'is_detached': isDetached,
    'is_prunable': isPrunable,
    'is_linked_worktree': isLinkedWorktree,
    'label': label,
    if (branch != null) 'branch': branch,
    if (openWorkspaceId != null) 'open_workspace_id': openWorkspaceId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorktreeInfo &&
          runtimeType == other.runtimeType &&
          path == other.path &&
          isBare == other.isBare &&
          isDetached == other.isDetached &&
          isPrunable == other.isPrunable &&
          isLinkedWorktree == other.isLinkedWorktree &&
          label == other.label &&
          branch == other.branch &&
          openWorkspaceId == other.openWorkspaceId;

  @override
  int get hashCode => Object.hash(
    path,
    isBare,
    isDetached,
    isPrunable,
    isLinkedWorktree,
    label,
    branch,
    openWorkspaceId,
  );
}

/// Tab descriptor matching `#/schemas/success_response/$defs/TabInfo`.
final class TabInfo {
  const TabInfo({
    required this.tabId,
    required this.workspaceId,
    required this.number,
    required this.label,
    required this.focused,
    required this.paneCount,
    required this.agentStatus,
  });

  factory TabInfo.fromJson(Map<String, dynamic> json) {
    return TabInfo(
      tabId: requireString(json, 'tab_id', context: 'TabInfo'),
      workspaceId: requireString(json, 'workspace_id', context: 'TabInfo'),
      number: requireUint(json, 'number', context: 'TabInfo'),
      label: requireString(json, 'label', context: 'TabInfo'),
      focused: requireBool(json, 'focused', context: 'TabInfo'),
      paneCount: requireUint(json, 'pane_count', context: 'TabInfo'),
      agentStatus: AgentStatus.fromJson(
        requireString(json, 'agent_status', context: 'TabInfo'),
      ),
    );
  }

  final String tabId;
  final String workspaceId;
  final int number;
  final String label;
  final bool focused;
  final int paneCount;
  final AgentStatus agentStatus;

  TabInfo copyWith({
    String? tabId,
    String? workspaceId,
    int? number,
    String? label,
    bool? focused,
    int? paneCount,
    AgentStatus? agentStatus,
  }) {
    return TabInfo(
      tabId: tabId ?? this.tabId,
      workspaceId: workspaceId ?? this.workspaceId,
      number: number ?? this.number,
      label: label ?? this.label,
      focused: focused ?? this.focused,
      paneCount: paneCount ?? this.paneCount,
      agentStatus: agentStatus ?? this.agentStatus,
    );
  }

  Map<String, dynamic> toJson() => {
    'tab_id': tabId,
    'workspace_id': workspaceId,
    'number': number,
    'label': label,
    'focused': focused,
    'pane_count': paneCount,
    'agent_status': agentStatus.wireValue,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TabInfo &&
          runtimeType == other.runtimeType &&
          tabId == other.tabId &&
          workspaceId == other.workspaceId &&
          number == other.number &&
          label == other.label &&
          focused == other.focused &&
          paneCount == other.paneCount &&
          agentStatus == other.agentStatus;

  @override
  int get hashCode => Object.hash(
    tabId,
    workspaceId,
    number,
    label,
    focused,
    paneCount,
    agentStatus,
  );
}

/// Scrollback viewport metrics for a pane.
final class PaneScrollInfo {
  const PaneScrollInfo({
    required this.offsetFromBottom,
    required this.maxOffsetFromBottom,
    required this.viewportRows,
  });

  factory PaneScrollInfo.fromJson(Map<String, dynamic> json) {
    return PaneScrollInfo(
      offsetFromBottom: requireUint(
        json,
        'offset_from_bottom',
        context: 'PaneScrollInfo',
      ),
      maxOffsetFromBottom: requireUint(
        json,
        'max_offset_from_bottom',
        context: 'PaneScrollInfo',
      ),
      viewportRows: requireUint(
        json,
        'viewport_rows',
        context: 'PaneScrollInfo',
      ),
    );
  }

  final int offsetFromBottom;
  final int maxOffsetFromBottom;
  final int viewportRows;

  Map<String, dynamic> toJson() => {
    'offset_from_bottom': offsetFromBottom,
    'max_offset_from_bottom': maxOffsetFromBottom,
    'viewport_rows': viewportRows,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneScrollInfo &&
          runtimeType == other.runtimeType &&
          offsetFromBottom == other.offsetFromBottom &&
          maxOffsetFromBottom == other.maxOffsetFromBottom &&
          viewportRows == other.viewportRows;

  @override
  int get hashCode =>
      Object.hash(offsetFromBottom, maxOffsetFromBottom, viewportRows);
}

/// Terminal pane descriptor matching `#/schemas/success_response/$defs/PaneInfo`.
final class PaneInfo {
  PaneInfo({
    required this.paneId,
    required this.terminalId,
    required this.workspaceId,
    required this.tabId,
    required this.focused,
    required this.agentStatus,
    required this.revision,
    this.agent,
    this.displayAgent,
    this.agentSession,
    this.cwd,
    this.foregroundCwd,
    this.label,
    this.title,
    this.terminalTitle,
    this.terminalTitleStripped,
    this.scroll,
    Map<String, String> stateLabels = const {},
    Map<String, String> tokens = const {},
  }) : stateLabels = Map<String, String>.unmodifiable(stateLabels),
       tokens = validateTokenMap(tokens, context: 'PaneInfo');

  factory PaneInfo.fromJson(Map<String, dynamic> json) {
    final agentSessionJson = optionalMap(
      json,
      'agent_session',
      context: 'PaneInfo',
    );
    final scrollJson = optionalMap(json, 'scroll', context: 'PaneInfo');
    return PaneInfo(
      paneId: requireString(json, 'pane_id', context: 'PaneInfo'),
      terminalId: requireString(json, 'terminal_id', context: 'PaneInfo'),
      workspaceId: requireString(json, 'workspace_id', context: 'PaneInfo'),
      tabId: requireString(json, 'tab_id', context: 'PaneInfo'),
      focused: requireBool(json, 'focused', context: 'PaneInfo'),
      agentStatus: AgentStatus.fromJson(
        requireString(json, 'agent_status', context: 'PaneInfo'),
      ),
      revision: requireUint(json, 'revision', context: 'PaneInfo'),
      agent: optionalString(json, 'agent', context: 'PaneInfo'),
      displayAgent: optionalString(json, 'display_agent', context: 'PaneInfo'),
      agentSession: agentSessionJson == null
          ? null
          : AgentSessionInfo.fromJson(agentSessionJson),
      cwd: optionalString(json, 'cwd', context: 'PaneInfo'),
      foregroundCwd: optionalString(
        json,
        'foreground_cwd',
        context: 'PaneInfo',
      ),
      label: optionalString(json, 'label', context: 'PaneInfo'),
      title: optionalString(json, 'title', context: 'PaneInfo'),
      terminalTitle: optionalString(
        json,
        'terminal_title',
        context: 'PaneInfo',
      ),
      terminalTitleStripped: optionalString(
        json,
        'terminal_title_stripped',
        context: 'PaneInfo',
      ),
      scroll: scrollJson == null ? null : PaneScrollInfo.fromJson(scrollJson),
      stateLabels: defaultedStringMap(
        json,
        'state_labels',
        context: 'PaneInfo',
      ),
      tokens: defaultedTokenMap(json, 'tokens', context: 'PaneInfo'),
    );
  }

  final String paneId;
  final String terminalId;
  final String workspaceId;
  final String tabId;
  final bool focused;
  final AgentStatus agentStatus;
  final int revision;
  final String? agent;
  final String? displayAgent;
  final AgentSessionInfo? agentSession;
  final String? cwd;
  final String? foregroundCwd;
  final String? label;
  final String? title;
  final String? terminalTitle;
  final String? terminalTitleStripped;
  final PaneScrollInfo? scroll;
  final Map<String, String> stateLabels;
  final Map<String, String> tokens;

  PaneInfo copyWith({
    String? paneId,
    String? terminalId,
    String? workspaceId,
    String? tabId,
    bool? focused,
    AgentStatus? agentStatus,
    int? revision,
    String? Function()? agent,
    String? Function()? displayAgent,
    AgentSessionInfo? Function()? agentSession,
    String? Function()? cwd,
    String? Function()? foregroundCwd,
    String? Function()? label,
    String? Function()? title,
    String? Function()? terminalTitle,
    String? Function()? terminalTitleStripped,
    PaneScrollInfo? Function()? scroll,
    Map<String, String>? stateLabels,
    Map<String, String>? tokens,
  }) {
    return PaneInfo(
      paneId: paneId ?? this.paneId,
      terminalId: terminalId ?? this.terminalId,
      workspaceId: workspaceId ?? this.workspaceId,
      tabId: tabId ?? this.tabId,
      focused: focused ?? this.focused,
      agentStatus: agentStatus ?? this.agentStatus,
      revision: revision ?? this.revision,
      agent: agent != null ? agent() : this.agent,
      displayAgent: displayAgent != null ? displayAgent() : this.displayAgent,
      agentSession: agentSession != null ? agentSession() : this.agentSession,
      cwd: cwd != null ? cwd() : this.cwd,
      foregroundCwd: foregroundCwd != null
          ? foregroundCwd()
          : this.foregroundCwd,
      label: label != null ? label() : this.label,
      title: title != null ? title() : this.title,
      terminalTitle: terminalTitle != null
          ? terminalTitle()
          : this.terminalTitle,
      terminalTitleStripped: terminalTitleStripped != null
          ? terminalTitleStripped()
          : this.terminalTitleStripped,
      scroll: scroll != null ? scroll() : this.scroll,
      stateLabels: stateLabels ?? this.stateLabels,
      tokens: tokens ?? this.tokens,
    );
  }

  Map<String, dynamic> toJson() => {
    'pane_id': paneId,
    'terminal_id': terminalId,
    'workspace_id': workspaceId,
    'tab_id': tabId,
    'focused': focused,
    'agent_status': agentStatus.wireValue,
    'revision': revision,
    if (agent != null) 'agent': agent,
    if (displayAgent != null) 'display_agent': displayAgent,
    if (agentSession != null) 'agent_session': agentSession!.toJson(),
    if (cwd != null) 'cwd': cwd,
    if (foregroundCwd != null) 'foreground_cwd': foregroundCwd,
    if (label != null) 'label': label,
    if (title != null) 'title': title,
    if (terminalTitle != null) 'terminal_title': terminalTitle,
    if (terminalTitleStripped != null)
      'terminal_title_stripped': terminalTitleStripped,
    if (scroll != null) 'scroll': scroll!.toJson(),
    if (stateLabels.isNotEmpty) 'state_labels': stateLabels,
    if (tokens.isNotEmpty) 'tokens': tokens,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneInfo &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          terminalId == other.terminalId &&
          workspaceId == other.workspaceId &&
          tabId == other.tabId &&
          focused == other.focused &&
          agentStatus == other.agentStatus &&
          revision == other.revision &&
          agent == other.agent &&
          displayAgent == other.displayAgent &&
          agentSession == other.agentSession &&
          cwd == other.cwd &&
          foregroundCwd == other.foregroundCwd &&
          label == other.label &&
          title == other.title &&
          terminalTitle == other.terminalTitle &&
          terminalTitleStripped == other.terminalTitleStripped &&
          scroll == other.scroll &&
          mapEquals(stateLabels, other.stateLabels) &&
          mapEquals(tokens, other.tokens);

  @override
  int get hashCode => Object.hashAll([
    paneId,
    terminalId,
    workspaceId,
    tabId,
    focused,
    agentStatus,
    revision,
    agent,
    displayAgent,
    agentSession,
    cwd,
    foregroundCwd,
    label,
    title,
    terminalTitle,
    terminalTitleStripped,
    scroll,
    hashMap(stateLabels),
    hashMap(tokens),
  ]);
}

/// Agent descriptor matching `#/schemas/success_response/$defs/AgentInfo`.
final class AgentInfo {
  AgentInfo({
    required this.terminalId,
    required this.agentStatus,
    required this.workspaceId,
    required this.tabId,
    required this.paneId,
    required this.focused,
    required this.revision,
    this.agent,
    this.displayAgent,
    this.agentSession,
    this.cwd,
    this.foregroundCwd,
    this.interactiveReady,
    this.launchPending,
    this.screenDetectionSkipped,
    this.stateChangeSeq = 0,
    this.name,
    this.title,
    this.terminalTitle,
    this.terminalTitleStripped,
    Map<String, String> stateLabels = const {},
    Map<String, String> tokens = const {},
  }) : stateLabels = Map<String, String>.unmodifiable(stateLabels),
       tokens = validateTokenMap(tokens, context: 'AgentInfo');

  factory AgentInfo.fromJson(Map<String, dynamic> json) {
    final agentSessionJson = optionalMap(
      json,
      'agent_session',
      context: 'AgentInfo',
    );
    return AgentInfo(
      terminalId: requireString(json, 'terminal_id', context: 'AgentInfo'),
      agentStatus: AgentStatus.fromJson(
        requireString(json, 'agent_status', context: 'AgentInfo'),
      ),
      workspaceId: requireString(json, 'workspace_id', context: 'AgentInfo'),
      tabId: requireString(json, 'tab_id', context: 'AgentInfo'),
      paneId: requireString(json, 'pane_id', context: 'AgentInfo'),
      focused: requireBool(json, 'focused', context: 'AgentInfo'),
      revision: requireUint(json, 'revision', context: 'AgentInfo'),
      agent: optionalString(json, 'agent', context: 'AgentInfo'),
      displayAgent: optionalString(json, 'display_agent', context: 'AgentInfo'),
      agentSession: agentSessionJson == null
          ? null
          : AgentSessionInfo.fromJson(agentSessionJson),
      cwd: optionalString(json, 'cwd', context: 'AgentInfo'),
      foregroundCwd: optionalString(
        json,
        'foreground_cwd',
        context: 'AgentInfo',
      ),
      interactiveReady: optionalStrictBool(
        json,
        'interactive_ready',
        context: 'AgentInfo',
      ),
      launchPending: optionalStrictBool(
        json,
        'launch_pending',
        context: 'AgentInfo',
      ),
      screenDetectionSkipped: optionalStrictBool(
        json,
        'screen_detection_skipped',
        context: 'AgentInfo',
      ),
      stateChangeSeq: defaultedUint(
        json,
        'state_change_seq',
        context: 'AgentInfo',
      ),
      name: optionalString(json, 'name', context: 'AgentInfo'),
      title: optionalString(json, 'title', context: 'AgentInfo'),
      terminalTitle: optionalString(
        json,
        'terminal_title',
        context: 'AgentInfo',
      ),
      terminalTitleStripped: optionalString(
        json,
        'terminal_title_stripped',
        context: 'AgentInfo',
      ),
      stateLabels: defaultedStringMap(
        json,
        'state_labels',
        context: 'AgentInfo',
      ),
      tokens: defaultedTokenMap(json, 'tokens', context: 'AgentInfo'),
    );
  }

  final String terminalId;
  final AgentStatus agentStatus;
  final String workspaceId;
  final String tabId;
  final String paneId;
  final bool focused;
  final int revision;
  final String? agent;
  final String? displayAgent;
  final AgentSessionInfo? agentSession;
  final String? cwd;
  final String? foregroundCwd;
  final bool? interactiveReady;
  final bool? launchPending;
  final bool? screenDetectionSkipped;
  final int stateChangeSeq;
  final String? name;
  final String? title;
  final String? terminalTitle;
  final String? terminalTitleStripped;
  final Map<String, String> stateLabels;
  final Map<String, String> tokens;

  AgentInfo copyWith({
    String? terminalId,
    AgentStatus? agentStatus,
    String? workspaceId,
    String? tabId,
    String? paneId,
    bool? focused,
    int? revision,
    String? Function()? agent,
    String? Function()? displayAgent,
    AgentSessionInfo? Function()? agentSession,
    String? Function()? cwd,
    String? Function()? foregroundCwd,
    bool? Function()? interactiveReady,
    bool? Function()? launchPending,
    bool? Function()? screenDetectionSkipped,
    int? stateChangeSeq,
    String? Function()? name,
    String? Function()? title,
    String? Function()? terminalTitle,
    String? Function()? terminalTitleStripped,
    Map<String, String>? stateLabels,
    Map<String, String>? tokens,
  }) {
    return AgentInfo(
      terminalId: terminalId ?? this.terminalId,
      agentStatus: agentStatus ?? this.agentStatus,
      workspaceId: workspaceId ?? this.workspaceId,
      tabId: tabId ?? this.tabId,
      paneId: paneId ?? this.paneId,
      focused: focused ?? this.focused,
      revision: revision ?? this.revision,
      agent: agent != null ? agent() : this.agent,
      displayAgent: displayAgent != null ? displayAgent() : this.displayAgent,
      agentSession: agentSession != null ? agentSession() : this.agentSession,
      cwd: cwd != null ? cwd() : this.cwd,
      foregroundCwd: foregroundCwd != null
          ? foregroundCwd()
          : this.foregroundCwd,
      interactiveReady: interactiveReady != null
          ? interactiveReady()
          : this.interactiveReady,
      launchPending: launchPending != null
          ? launchPending()
          : this.launchPending,
      screenDetectionSkipped: screenDetectionSkipped != null
          ? screenDetectionSkipped()
          : this.screenDetectionSkipped,
      stateChangeSeq: stateChangeSeq ?? this.stateChangeSeq,
      name: name != null ? name() : this.name,
      title: title != null ? title() : this.title,
      terminalTitle: terminalTitle != null
          ? terminalTitle()
          : this.terminalTitle,
      terminalTitleStripped: terminalTitleStripped != null
          ? terminalTitleStripped()
          : this.terminalTitleStripped,
      stateLabels: stateLabels ?? this.stateLabels,
      tokens: tokens ?? this.tokens,
    );
  }

  Map<String, dynamic> toJson() => {
    'terminal_id': terminalId,
    'agent_status': agentStatus.wireValue,
    'workspace_id': workspaceId,
    'tab_id': tabId,
    'pane_id': paneId,
    'focused': focused,
    'revision': revision,
    if (agent != null) 'agent': agent,
    if (displayAgent != null) 'display_agent': displayAgent,
    if (agentSession != null) 'agent_session': agentSession!.toJson(),
    if (cwd != null) 'cwd': cwd,
    if (foregroundCwd != null) 'foreground_cwd': foregroundCwd,
    if (interactiveReady != null) 'interactive_ready': interactiveReady,
    if (launchPending != null) 'launch_pending': launchPending,
    if (screenDetectionSkipped != null)
      'screen_detection_skipped': screenDetectionSkipped,
    'state_change_seq': stateChangeSeq,
    if (name != null) 'name': name,
    if (title != null) 'title': title,
    if (terminalTitle != null) 'terminal_title': terminalTitle,
    if (terminalTitleStripped != null)
      'terminal_title_stripped': terminalTitleStripped,
    if (stateLabels.isNotEmpty) 'state_labels': stateLabels,
    if (tokens.isNotEmpty) 'tokens': tokens,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AgentInfo &&
          runtimeType == other.runtimeType &&
          terminalId == other.terminalId &&
          agentStatus == other.agentStatus &&
          workspaceId == other.workspaceId &&
          tabId == other.tabId &&
          paneId == other.paneId &&
          focused == other.focused &&
          revision == other.revision &&
          agent == other.agent &&
          displayAgent == other.displayAgent &&
          agentSession == other.agentSession &&
          cwd == other.cwd &&
          foregroundCwd == other.foregroundCwd &&
          interactiveReady == other.interactiveReady &&
          launchPending == other.launchPending &&
          screenDetectionSkipped == other.screenDetectionSkipped &&
          stateChangeSeq == other.stateChangeSeq &&
          name == other.name &&
          title == other.title &&
          terminalTitle == other.terminalTitle &&
          terminalTitleStripped == other.terminalTitleStripped &&
          mapEquals(stateLabels, other.stateLabels) &&
          mapEquals(tokens, other.tokens);

  @override
  int get hashCode => Object.hashAll([
    terminalId,
    agentStatus,
    workspaceId,
    tabId,
    paneId,
    focused,
    revision,
    agent,
    displayAgent,
    agentSession,
    cwd,
    foregroundCwd,
    interactiveReady,
    launchPending,
    screenDetectionSkipped,
    stateChangeSeq,
    name,
    title,
    terminalTitle,
    terminalTitleStripped,
    hashMap(stateLabels),
    hashMap(tokens),
  ]);
}

/// Split orientation for layout nodes.
enum SplitDirection {
  right('right'),
  down('down');

  const SplitDirection(this.wireValue);

  final String wireValue;

  static SplitDirection fromJson(String value) {
    for (final dir in SplitDirection.values) {
      if (dir.wireValue == value) return dir;
    }
    throw FormatException('Unknown SplitDirection: "$value".');
  }
}

/// Terminal-cell rectangle in a pane layout snapshot.
final class PaneLayoutRect {
  PaneLayoutRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  }) {
    if (x < 0 ||
        x > 65535 ||
        y < 0 ||
        y > 65535 ||
        width < 0 ||
        width > 65535 ||
        height < 0 ||
        height > 65535) {
      throw const FormatException(
        'PaneLayoutRect coordinates must be uint16 (0..65535).',
      );
    }
  }

  factory PaneLayoutRect.fromJson(Map<String, dynamic> json) {
    return PaneLayoutRect(
      x: requireUint16(json, 'x', context: 'PaneLayoutRect'),
      y: requireUint16(json, 'y', context: 'PaneLayoutRect'),
      width: requireUint16(json, 'width', context: 'PaneLayoutRect'),
      height: requireUint16(json, 'height', context: 'PaneLayoutRect'),
    );
  }

  final int x;
  final int y;
  final int width;
  final int height;

  Map<String, dynamic> toJson() => {
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneLayoutRect &&
          runtimeType == other.runtimeType &&
          x == other.x &&
          y == other.y &&
          width == other.width &&
          height == other.height;

  @override
  int get hashCode => Object.hash(x, y, width, height);
}

/// Pane entry inside a [PaneLayoutSnapshot].
final class PaneLayoutPane {
  const PaneLayoutPane({
    required this.paneId,
    required this.focused,
    required this.rect,
  });

  factory PaneLayoutPane.fromJson(Map<String, dynamic> json) {
    return PaneLayoutPane(
      paneId: requireString(json, 'pane_id', context: 'PaneLayoutPane'),
      focused: requireBool(json, 'focused', context: 'PaneLayoutPane'),
      rect: PaneLayoutRect.fromJson(
        requireMap(json, 'rect', context: 'PaneLayoutPane'),
      ),
    );
  }

  final String paneId;
  final bool focused;
  final PaneLayoutRect rect;

  Map<String, dynamic> toJson() => {
    'pane_id': paneId,
    'focused': focused,
    'rect': rect.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneLayoutPane &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          focused == other.focused &&
          rect == other.rect;

  @override
  int get hashCode => Object.hash(paneId, focused, rect);
}

/// Split divider inside a [PaneLayoutSnapshot].
final class PaneLayoutSplit {
  const PaneLayoutSplit({
    required this.id,
    required this.direction,
    required this.ratio,
    required this.rect,
  });

  factory PaneLayoutSplit.fromJson(Map<String, dynamic> json) {
    return PaneLayoutSplit(
      id: requireString(json, 'id', context: 'PaneLayoutSplit'),
      direction: SplitDirection.fromJson(
        requireString(json, 'direction', context: 'PaneLayoutSplit'),
      ),
      ratio: requireDouble(json, 'ratio', context: 'PaneLayoutSplit'),
      rect: PaneLayoutRect.fromJson(
        requireMap(json, 'rect', context: 'PaneLayoutSplit'),
      ),
    );
  }

  final String id;
  final SplitDirection direction;
  final double ratio;
  final PaneLayoutRect rect;

  Map<String, dynamic> toJson() => {
    'id': id,
    'direction': direction.wireValue,
    'ratio': ratio,
    'rect': rect.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneLayoutSplit &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          direction == other.direction &&
          ratio == other.ratio &&
          rect == other.rect;

  @override
  int get hashCode => Object.hash(id, direction, ratio, rect);
}

/// Layout geometry for a workspace tab.
final class PaneLayoutSnapshot {
  PaneLayoutSnapshot({
    required this.workspaceId,
    required this.tabId,
    required this.zoomed,
    required this.area,
    required this.focusedPaneId,
    required List<PaneLayoutPane> panes,
    required List<PaneLayoutSplit> splits,
  }) : panes = List<PaneLayoutPane>.unmodifiable(panes),
       splits = List<PaneLayoutSplit>.unmodifiable(splits);

  factory PaneLayoutSnapshot.fromJson(Map<String, dynamic> json) {
    return PaneLayoutSnapshot(
      workspaceId: requireString(
        json,
        'workspace_id',
        context: 'PaneLayoutSnapshot',
      ),
      tabId: requireString(json, 'tab_id', context: 'PaneLayoutSnapshot'),
      zoomed: requireBool(json, 'zoomed', context: 'PaneLayoutSnapshot'),
      area: PaneLayoutRect.fromJson(
        requireMap(json, 'area', context: 'PaneLayoutSnapshot'),
      ),
      focusedPaneId: requireString(
        json,
        'focused_pane_id',
        context: 'PaneLayoutSnapshot',
      ),
      panes: requireModelList(
        json,
        'panes',
        PaneLayoutPane.fromJson,
        context: 'PaneLayoutSnapshot',
      ),
      splits: requireModelList(
        json,
        'splits',
        PaneLayoutSplit.fromJson,
        context: 'PaneLayoutSnapshot',
      ),
    );
  }

  final String workspaceId;
  final String tabId;
  final bool zoomed;
  final PaneLayoutRect area;
  final String focusedPaneId;
  final List<PaneLayoutPane> panes;
  final List<PaneLayoutSplit> splits;

  Map<String, dynamic> toJson() => {
    'workspace_id': workspaceId,
    'tab_id': tabId,
    'zoomed': zoomed,
    'area': area.toJson(),
    'focused_pane_id': focusedPaneId,
    'panes': panes.map((e) => e.toJson()).toList(),
    'splits': splits.map((e) => e.toJson()).toList(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneLayoutSnapshot &&
          runtimeType == other.runtimeType &&
          workspaceId == other.workspaceId &&
          tabId == other.tabId &&
          zoomed == other.zoomed &&
          area == other.area &&
          focusedPaneId == other.focusedPaneId &&
          listEquals(panes, other.panes) &&
          listEquals(splits, other.splits);

  @override
  int get hashCode => Object.hash(
    workspaceId,
    tabId,
    zoomed,
    area,
    focusedPaneId,
    Object.hashAll(panes),
    Object.hashAll(splits),
  );
}

/// Complete Herdr session graph returned by `session.snapshot`.
final class SessionSnapshot {
  SessionSnapshot({
    required this.version,
    required this.protocol,
    required List<WorkspaceInfo> workspaces,
    required List<TabInfo> tabs,
    required List<PaneInfo> panes,
    required List<PaneLayoutSnapshot> layouts,
    required List<AgentInfo> agents,
    this.focusedWorkspaceId,
    this.focusedTabId,
    this.focusedPaneId,
  }) : workspaces = List<WorkspaceInfo>.unmodifiable(workspaces),
       tabs = List<TabInfo>.unmodifiable(tabs),
       panes = List<PaneInfo>.unmodifiable(panes),
       layouts = List<PaneLayoutSnapshot>.unmodifiable(layouts),
       agents = List<AgentInfo>.unmodifiable(agents);

  factory SessionSnapshot.fromJson(Map<String, dynamic> json) {
    return SessionSnapshot(
      version: requireString(json, 'version', context: 'SessionSnapshot'),
      protocol: requireUint32(json, 'protocol', context: 'SessionSnapshot'),
      workspaces: requireModelList(
        json,
        'workspaces',
        WorkspaceInfo.fromJson,
        context: 'SessionSnapshot',
      ),
      tabs: requireModelList(
        json,
        'tabs',
        TabInfo.fromJson,
        context: 'SessionSnapshot',
      ),
      panes: requireModelList(
        json,
        'panes',
        PaneInfo.fromJson,
        context: 'SessionSnapshot',
      ),
      layouts: requireModelList(
        json,
        'layouts',
        PaneLayoutSnapshot.fromJson,
        context: 'SessionSnapshot',
      ),
      agents: requireModelList(
        json,
        'agents',
        AgentInfo.fromJson,
        context: 'SessionSnapshot',
      ),
      focusedWorkspaceId: optionalString(
        json,
        'focused_workspace_id',
        context: 'SessionSnapshot',
      ),
      focusedTabId: optionalString(
        json,
        'focused_tab_id',
        context: 'SessionSnapshot',
      ),
      focusedPaneId: optionalString(
        json,
        'focused_pane_id',
        context: 'SessionSnapshot',
      ),
    );
  }

  /// Parses the `session_snapshot` RPC `result` envelope (`{"type": "session_snapshot", "snapshot": ...}`).
  factory SessionSnapshot.fromResponseResult(Map<String, dynamic> result) {
    final type = requireString(result, 'type', context: 'SessionSnapshot');
    if (type != 'session_snapshot') {
      throw FormatException(
        'Expected result type "session_snapshot", got "$type".',
      );
    }
    return SessionSnapshot.fromJson(
      requireMap(result, 'snapshot', context: 'SessionSnapshot'),
    );
  }

  final String version;
  final int protocol;
  final List<WorkspaceInfo> workspaces;
  final List<TabInfo> tabs;
  final List<PaneInfo> panes;
  final List<PaneLayoutSnapshot> layouts;
  final List<AgentInfo> agents;
  final String? focusedWorkspaceId;
  final String? focusedTabId;
  final String? focusedPaneId;

  Map<String, dynamic> toJson() => {
    'version': version,
    'protocol': protocol,
    'workspaces': workspaces.map((e) => e.toJson()).toList(),
    'tabs': tabs.map((e) => e.toJson()).toList(),
    'panes': panes.map((e) => e.toJson()).toList(),
    'layouts': layouts.map((e) => e.toJson()).toList(),
    'agents': agents.map((e) => e.toJson()).toList(),
    if (focusedWorkspaceId != null) 'focused_workspace_id': focusedWorkspaceId,
    if (focusedTabId != null) 'focused_tab_id': focusedTabId,
    if (focusedPaneId != null) 'focused_pane_id': focusedPaneId,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionSnapshot &&
          runtimeType == other.runtimeType &&
          version == other.version &&
          protocol == other.protocol &&
          listEquals(workspaces, other.workspaces) &&
          listEquals(tabs, other.tabs) &&
          listEquals(panes, other.panes) &&
          listEquals(layouts, other.layouts) &&
          listEquals(agents, other.agents) &&
          focusedWorkspaceId == other.focusedWorkspaceId &&
          focusedTabId == other.focusedTabId &&
          focusedPaneId == other.focusedPaneId;

  @override
  int get hashCode => Object.hash(
    version,
    protocol,
    Object.hashAll(workspaces),
    Object.hashAll(tabs),
    Object.hashAll(panes),
    Object.hashAll(layouts),
    Object.hashAll(agents),
    focusedWorkspaceId,
    focusedTabId,
    focusedPaneId,
  );
}

/// Source slice for `pane.read` and `pane.output_matched`.
enum ReadSource {
  visible('visible'),
  recent('recent'),
  recentUnwrapped('recent_unwrapped'),
  detection('detection');

  const ReadSource(this.wireValue);

  final String wireValue;

  static ReadSource fromJson(String value) {
    for (final source in ReadSource.values) {
      if (source.wireValue == value) return source;
    }
    throw FormatException('Unknown ReadSource: "$value".');
  }
}

/// Text encoding format for `pane.read`.
enum ReadFormat {
  text('text'),
  ansi('ansi');

  const ReadFormat(this.wireValue);

  final String wireValue;

  static ReadFormat fromJson(String value) {
    for (final format in ReadFormat.values) {
      if (format.wireValue == value) return format;
    }
    throw FormatException('Unknown ReadFormat: "$value".');
  }
}

/// Output payload returned by `pane.read` and `pane.output_matched`.
final class PaneReadResult {
  const PaneReadResult({
    required this.paneId,
    required this.workspaceId,
    required this.tabId,
    required this.source,
    required this.format,
    required this.text,
    required this.revision,
    required this.truncated,
  });

  factory PaneReadResult.fromJson(Map<String, dynamic> json) {
    return PaneReadResult(
      paneId: requireString(json, 'pane_id', context: 'PaneReadResult'),
      workspaceId: requireString(
        json,
        'workspace_id',
        context: 'PaneReadResult',
      ),
      tabId: requireString(json, 'tab_id', context: 'PaneReadResult'),
      source: ReadSource.fromJson(
        requireString(json, 'source', context: 'PaneReadResult'),
      ),
      format: ReadFormat.fromJson(
        requireString(json, 'format', context: 'PaneReadResult'),
      ),
      text: requireString(json, 'text', context: 'PaneReadResult'),
      revision: requireUint(json, 'revision', context: 'PaneReadResult'),
      truncated: requireBool(json, 'truncated', context: 'PaneReadResult'),
    );
  }

  /// Parses the `pane_read` RPC `result` envelope (`{"type": "pane_read", "read": ...}`).
  factory PaneReadResult.fromResponseResult(Map<String, dynamic> result) {
    final type = requireString(result, 'type', context: 'PaneReadResult');
    if (type != 'pane_read') {
      throw FormatException('Expected result type "pane_read", got "$type".');
    }
    return PaneReadResult.fromJson(
      requireMap(result, 'read', context: 'PaneReadResult'),
    );
  }

  final String paneId;
  final String workspaceId;
  final String tabId;
  final ReadSource source;
  final ReadFormat format;
  final String text;
  final int revision;
  final bool truncated;

  Map<String, dynamic> toJson() => {
    'pane_id': paneId,
    'workspace_id': workspaceId,
    'tab_id': tabId,
    'source': source.wireValue,
    'format': format.wireValue,
    'text': text,
    'revision': revision,
    'truncated': truncated,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneReadResult &&
          runtimeType == other.runtimeType &&
          paneId == other.paneId &&
          workspaceId == other.workspaceId &&
          tabId == other.tabId &&
          source == other.source &&
          format == other.format &&
          text == other.text &&
          revision == other.revision &&
          truncated == other.truncated;

  @override
  int get hashCode => Object.hash(
    paneId,
    workspaceId,
    tabId,
    source,
    format,
    text,
    revision,
    truncated,
  );
}
