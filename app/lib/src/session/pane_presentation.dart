/// Pure-Dart presentation derivation strictly from `SessionSnapshot` (`NAV.md` §3).
library;

import 'package:herdr_anywhere/src/protocol/protocol.dart';

import 'session_models.dart';

/// Deterministic metadata, vocabulary, path, and status aggregation helpers.
abstract final class PanePresentation {
  static final RegExp _homePrefixRegex = RegExp(
    r'^/(?:Users|home)/[^/]+(?=/|$)',
  );

  /// 8-step display name fallback across joined [TabInfo] + [PaneInfo] + [AgentInfo] (`NAV.md` §3):
  /// 1. `TabInfo.label` verbatim -> 2. `AgentInfo.name` -> 3. `PaneInfo.displayAgent` ->
  /// 4. `PaneInfo.agent` -> 5. `PaneInfo.label` -> 6. `PaneInfo.terminalTitleStripped` ->
  /// 7. `PaneInfo.title` -> 8. `"Pane ${pane.paneId}"`.
  static String displayName(PaneInfo pane, [AgentInfo? agent, TabInfo? tab]) {
    final tabLabel = tab?.label;
    if (tabLabel != null && tabLabel.trim().isNotEmpty) {
      return tabLabel;
    }
    final candidates = <String?>[
      agent?.name,
      pane.displayAgent,
      pane.agent,
      pane.label,
      pane.terminalTitleStripped,
      pane.title,
    ];
    for (final raw in candidates) {
      if (raw != null && raw.trim().isNotEmpty) {
        return raw;
      }
    }
    return 'Pane ${pane.paneId}';
  }

  /// Resolves the normalized monochrome [AgentKind] strictly for detected
  /// agents (`agentInfo != null`), returning `null` for Shells (`NAV.md` §3).
  static AgentKind? agentKind(AgentInfo? agentInfo, PaneInfo pane) {
    if (agentInfo == null) return null;
    for (final raw in <String?>[
      agentInfo.agent,
      pane.agent,
      pane.displayAgent,
    ]) {
      if (raw == null) continue;
      final normalized = raw.trim().toLowerCase();
      if (normalized.isEmpty) continue;
      return switch (normalized) {
        'claude' => AgentKind.claude,
        'codex' => AgentKind.codex,
        'agy' || 'antigravity' => AgentKind.agy,
        _ => AgentKind.generic,
      };
    }
    return AgentKind.generic;
  }

  /// Merges metadata tokens and state labels strictly onto agent rows (`NAV.md` §3).
  ///
  /// Precedence: `AgentInfo.tokens > PaneInfo.tokens > AgentInfo.stateLabels > PaneInfo.stateLabels`.
  /// Keys are deduplicated, sorted lexicographically ascending, and capped at `3`.
  static const int maxMetadataTokens = 3;

  static List<AgentMetadataToken> metadataTokens(
    PaneInfo pane, [
    AgentInfo? agent,
    int limit = maxMetadataTokens,
  ]) {
    final effectiveLimit = limit <= 0
        ? 0
        : (limit > maxMetadataTokens ? maxMetadataTokens : limit);
    final merged = <String, String>{};
    merged.addAll(pane.stateLabels);
    if (agent != null) {
      merged.addAll(agent.stateLabels);
    }
    merged.addAll(pane.tokens);
    if (agent != null) {
      merged.addAll(agent.tokens);
    }
    if (merged.isEmpty || effectiveLimit == 0) {
      return const <AgentMetadataToken>[];
    }
    final sortedKeys = merged.keys.toList()..sort();
    final capped = sortedKeys.take(effectiveLimit);
    return List<AgentMetadataToken>.unmodifiable([
      for (final key in capped)
        AgentMetadataToken(key: key, value: merged[key]!),
    ]);
  }

  /// Shortens leading `/Users/<u>` or `/home/<u>` to `~`.
  static String compactPath(String path) {
    if (path.isEmpty) return path;
    return path.replaceFirst(_homePrefixRegex, '~');
  }

  /// Returns the last non-empty path component of [path].
  static String basename(String path) {
    final trimmed = path.replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return path;
    final idx = trimmed.lastIndexOf('/');
    if (idx < 0 || idx == trimmed.length - 1) return trimmed;
    return trimmed.substring(idx + 1);
  }

  /// Derives the workspace secondary line strictly from [WorkspaceInfo] + optional
  /// cached `WorktreeInfo.branch` (`NAV.md` §3, zero extra RPCs).
  static String? workspaceSubtitle(
    WorkspaceInfo workspace, {
    String? cachedBranch,
  }) {
    final wt = workspace.worktree;
    if (wt == null) return null;

    final base = basename(wt.checkoutPath);
    final branchSuffix =
        (cachedBranch != null && cachedBranch.trim().isNotEmpty)
        ? ' · ${cachedBranch.trim()}'
        : '';

    if (wt.isLinkedWorktree) {
      return '${wt.repoName}$branchSuffix · worktree: $base';
    }
    if (wt.checkoutPath != wt.repoRoot) {
      return '${wt.repoName}$branchSuffix · $base';
    }
    return '${wt.repoName}$branchSuffix';
  }

  /// Derives `<branchOrCheckout>` strictly from [WorkspaceInfo] + optional
  /// cached `WorktreeInfo.branch` (`NAV.md` §3).
  static String? workspaceBranchOrCheckout(
    WorkspaceInfo workspace, {
    String? cachedBranch,
  }) {
    final trimmedBranch = cachedBranch?.trim();
    if (trimmedBranch != null && trimmedBranch.isNotEmpty) {
      return trimmedBranch;
    }
    final wt = workspace.worktree;
    if (wt != null && (wt.isLinkedWorktree || wt.checkoutPath != wt.repoRoot)) {
      final base = basename(wt.checkoutPath).trim();
      if (base.isNotEmpty) return base;
    }
    return null;
  }

  /// Derives the 2-slot `HerdrWorkspaceHeader` trailing context (`NAV.md` §3).
  ///
  /// Uses `contextTail = branchOrCheckout ?? worktree?.repoName`. In `all/` scope,
  /// renders `$hostShort · $contextTail` (or `$hostShort` with no trailing
  /// separator when `contextTail == null`). In host-scoped mode, returns
  /// `contextTail` when non-null.
  static String? workspaceHeaderContext(
    WorkspaceInfo workspace, {
    required bool allScope,
    String? hostShort,
    String? cachedBranch,
  }) {
    final branchOrCheckout = workspaceBranchOrCheckout(
      workspace,
      cachedBranch: cachedBranch,
    );
    final repoName = workspace.worktree?.repoName.trim();
    final contextTail =
        branchOrCheckout ??
        (repoName != null && repoName.isNotEmpty ? repoName : null);
    if (allScope) {
      final host = hostShort?.trim() ?? '';
      if (host.isNotEmpty) {
        return contextTail != null ? '$host · $contextTail' : host;
      }
    }
    return contextTail;
  }

  /// Derives the deterministic `FEED-SCOPED-WS` telemetry bar label (`NAV.md` §3).
  static String scopedWorkspaceTelemetryLabel(
    WorkspaceInfo workspace, {
    String? cachedBranch,
  }) {
    final wt = workspace.worktree;
    if (wt == null) {
      return '#${workspace.number} ${workspace.label}';
    }
    final branchOrCheckout = workspaceBranchOrCheckout(
      workspace,
      cachedBranch: cachedBranch,
    );
    if (wt.isLinkedWorktree) {
      return branchOrCheckout != null
          ? '${wt.repoName} · linked worktree ($branchOrCheckout)'
          : '${wt.repoName} · linked worktree';
    }
    return branchOrCheckout != null
        ? '${wt.repoName} · main checkout ($branchOrCheckout)'
        : '${wt.repoName} · main checkout';
  }

  /// Derives the deterministic `HerdrAgentRow` subtitle strictly from `SessionSnapshot` (`NAV.md` §3):
  /// `terminalTitleStripped` (if distinct from display name) -> `title` (if distinct) ->
  /// compact `foregroundCwd ?? cwd` -> `null`.
  static String? agentSubtitle(
    PaneInfo pane, [
    AgentInfo? agent,
    TabInfo? tab,
  ]) {
    final name = displayName(pane, agent, tab);
    final stripped = pane.terminalTitleStripped;
    if (stripped != null && stripped.trim().isNotEmpty && stripped != name) {
      return stripped;
    }
    final title = pane.title;
    if (title != null && title.trim().isNotEmpty && title != name) {
      return title;
    }
    final dir = pane.foregroundCwd ?? pane.cwd;
    if (dir != null && dir.trim().isNotEmpty) {
      return compactPath(dir);
    }
    return null;
  }

  /// Formats `WS-DETAIL` metadata key-value pairs strictly from `SessionSnapshot` (`NAV.md` §3).
  static List<({String label, String value})> workspaceDetailRows(
    WorkspaceInfo workspace, {
    required String? sessionName,
    required int agentCount,
    int shellCount = 0,
    String? cachedBranch,
  }) {
    final rows = <({String label, String value})>[];
    final wt = workspace.worktree;
    if (wt != null) {
      final modeLabel = wt.isLinkedWorktree
          ? 'Linked worktree'
          : 'Main checkout';
      final branch = cachedBranch?.trim();
      final branchSuffix = (branch != null && branch.isNotEmpty)
          ? ' ($branch)'
          : '';
      rows.add((label: 'Repo', value: '${wt.repoName} ($modeLabel)'));
      rows.add((
        label: 'Checkout',
        value: '${compactPath(wt.checkoutPath)}$branchSuffix',
      ));
    }
    final effectiveSession =
        (sessionName != null && sessionName.trim().isNotEmpty)
        ? sessionName.trim()
        : 'default';
    final agentWord = agentCount == 1 ? 'agent' : 'agents';
    final shellWord = shellCount == 1 ? 'shell' : 'shells';
    rows.add((
      label: 'Session',
      value:
          '$effectiveSession · $agentCount $agentWord · $shellCount $shellWord',
    ));
    return List<({String label, String value})>.unmodifiable(rows);
  }

  /// Computes workspace/tab aggregate status (`blocked > working > done > idle > unknown`).
  static AgentStatus aggregateStatus(Iterable<AgentStatus> statuses) {
    var hasWorking = false;
    var hasDone = false;
    var hasIdle = false;
    var hasAny = false;
    for (final status in statuses) {
      hasAny = true;
      switch (status) {
        case AgentStatus.blocked:
          return AgentStatus.blocked;
        case AgentStatus.working:
          hasWorking = true;
        case AgentStatus.done:
          hasDone = true;
        case AgentStatus.idle:
          hasIdle = true;
        case AgentStatus.unknown:
          break;
      }
    }
    if (!hasAny) return AgentStatus.idle;
    if (hasWorking) return AgentStatus.working;
    if (hasDone) return AgentStatus.done;
    if (hasIdle) return AgentStatus.idle;
    return AgentStatus.unknown;
  }
}
