/// Pure-Dart immutable session store models and ownership interfaces (`NAV.md` §2, §3, §5).
library;

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';

import 'session_graph.dart';

/// Synchronization lifecycle phase for one configured machine (`NAV.md` §2.1).
enum SessionSyncPhase { disconnected, syncing, live, stale, syncError }

/// Data freshness indicator for a machine's cached [SessionGraph] (`NAV.md` §2.1).
enum SessionFreshness { none, live, stale }

/// Client-side status filter for scoped workspace mode (`FEED-SCOPED-WS`).
enum AgentStatusFilter { all, blocked, working, done }

/// Active entity projection mode for the unified feed (`NAV.md` §2.5).
enum FeedEntityView { agents, shells }

/// Normalized monochrome agent family for `HerdrAgentIcon` (`NAV.md` §3).
enum AgentKind { claude, codex, agy, generic }

/// Immutable connection-endpoint identity tuple captured from [MachineProfile].
final class EndpointKey {
  const EndpointKey({
    required this.host,
    required this.port,
    required this.username,
    required this.authMode,
    this.keyId,
    this.sessionName,
    this.customSocketPath,
  });

  factory EndpointKey.fromProfile(MachineProfile profile) {
    return EndpointKey(
      host: profile.host,
      port: profile.port,
      username: profile.username,
      authMode: profile.authMode,
      keyId: profile.keyId,
      sessionName: profile.sessionName,
      customSocketPath: profile.customSocketPath,
    );
  }

  final String host;
  final int port;
  final String username;
  final AuthMode authMode;
  final String? keyId;
  final String? sessionName;
  final String? customSocketPath;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EndpointKey &&
          runtimeType == other.runtimeType &&
          host == other.host &&
          port == other.port &&
          username == other.username &&
          authMode == other.authMode &&
          keyId == other.keyId &&
          sessionName == other.sessionName &&
          customSocketPath == other.customSocketPath;

  @override
  int get hashCode => Object.hash(
    host,
    port,
    username,
    authMode,
    keyId,
    sessionName,
    customSocketPath,
  );
}

/// Machine-qualified workspace identity (`NAV.md` §2.5).
final class WorkspaceKey {
  const WorkspaceKey(this.machineId, this.workspaceId);

  final String machineId;
  final String workspaceId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkspaceKey &&
          runtimeType == other.runtimeType &&
          machineId == other.machineId &&
          workspaceId == other.workspaceId;

  @override
  int get hashCode => Object.hash(machineId, workspaceId);

  @override
  String toString() => 'WorkspaceKey($machineId, $workspaceId)';
}

/// Machine-qualified pane identity (`NAV.md` §2.5).
final class PaneKey {
  const PaneKey(this.machineId, this.paneId, {this.tombstoneId});

  final String machineId;
  final String paneId;
  final int? tombstoneId;

  bool get isTombstone => tombstoneId != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PaneKey &&
          runtimeType == other.runtimeType &&
          machineId == other.machineId &&
          paneId == other.paneId &&
          tombstoneId == other.tombstoneId;

  @override
  int get hashCode => Object.hash(machineId, paneId, tombstoneId);

  @override
  String toString() => tombstoneId == null
      ? 'PaneKey($machineId, $paneId)'
      : 'PaneKey($machineId, $paneId, tombstoneId: $tombstoneId)';
}

/// Retained mid-read descriptor when an open pane closes (`TERM-PANE-CLOSED`).
final class ClosedPaneTombstone {
  const ClosedPaneTombstone({
    required this.key,
    required this.displayName,
    required this.hostShortName,
    this.workspaceLabel,
    this.isAgent = false,
    this.agentKind,
    required this.closedAt,
  });

  final PaneKey key;
  final String displayName;
  final String hostShortName;
  final String? workspaceLabel;
  final bool isAgent;
  final AgentKind? agentKind;
  final DateTime closedAt;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClosedPaneTombstone &&
          runtimeType == other.runtimeType &&
          key == other.key &&
          displayName == other.displayName &&
          hostShortName == other.hostShortName &&
          workspaceLabel == other.workspaceLabel &&
          isAgent == other.isAgent &&
          agentKind == other.agentKind &&
          closedAt == other.closedAt;

  @override
  int get hashCode => Object.hash(
    key,
    displayName,
    hostShortName,
    workspaceLabel,
    isAgent,
    agentKind,
    closedAt,
  );
}

/// Formatted agent metadata badge (`KEY value`) derived from tokens/state labels.
final class AgentMetadataToken {
  const AgentMetadataToken({required this.key, required this.value});

  final String key;
  final String value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AgentMetadataToken &&
          runtimeType == other.runtimeType &&
          key == other.key &&
          value == other.value;

  @override
  int get hashCode => Object.hash(key, value);
}

/// Ownership and status-stream coverage contract satisfied by
/// `PaneStreamCoordinator` in `NAV-P4` and injectable in `NAV-P1` (`NAV.md` §2.2).
abstract interface class PaneStreamOwnership {
  bool isOwnedStream(
    String machineId,
    int connectionGeneration,
    int streamGeneration,
  );

  bool hasActiveStatusStream(
    String machineId,
    int connectionGeneration,
    String paneId,
  );
}

/// Paired pane, optional detected agent descriptor, and owning tab in desktop order.
final class AgentEntry {
  const AgentEntry({required this.pane, this.agent, this.tab});

  final PaneInfo pane;
  final AgentInfo? agent;
  final TabInfo? tab;

  bool get isAgent => agent != null;
}

/// Workspace and its desktop-ordered agents and shells for feed rendering (`NAV.md` §2.5).
final class WorkspaceAgentGroup {
  WorkspaceAgentGroup({
    required this.workspace,
    required List<AgentEntry> agents,
    List<AgentEntry> shells = const <AgentEntry>[],
    this.cachedBranch,
  }) : agents = List<AgentEntry>.unmodifiable(agents),
       shells = List<AgentEntry>.unmodifiable(shells);

  final WorkspaceInfo workspace;
  final List<AgentEntry> agents;
  final List<AgentEntry> shells;
  final String? cachedBranch;
}

/// Host-grouped workspace and agent feed projection (`NAV.md` §2.5).
final class HostAgentGroup {
  HostAgentGroup({
    required this.machine,
    required this.sessionState,
    required List<WorkspaceAgentGroup> workspaces,
  }) : workspaces = List<WorkspaceAgentGroup>.unmodifiable(workspaces);

  final MachineProfile machine;
  final MachineSessionState sessionState;
  final List<WorkspaceAgentGroup> workspaces;
}

/// Live Agent entry used by `NAV-AGENTS` and `NAV-TRIAGE` (`NAV.md` §2.4,
/// §4.2): a pane with its owning host, workspace and tab.
final class BlockedAgentItem {
  const BlockedAgentItem({
    required this.machine,
    required this.sessionState,
    required this.workspace,
    required this.pane,
    this.agent,
    this.tab,
    this.cachedBranch,
  });

  final MachineProfile machine;
  final MachineSessionState sessionState;
  final WorkspaceInfo workspace;
  final PaneInfo pane;
  final AgentInfo? agent;
  final TabInfo? tab;
  final String? cachedBranch;

  PaneKey get key => PaneKey(machine.id, pane.paneId);
}

/// A host that lost its connection and still holds a cached snapshot: one
/// `OFFLINE / STALE` row of `NAV-TRIAGE` (`NAV.md` §2.4).
final class OfflineHostItem {
  const OfflineHostItem({required this.machine, required this.sessionState});

  final MachineProfile machine;
  final MachineSessionState sessionState;
}

/// Immutable per-machine session state held by `SessionStoreController`.
final class MachineSessionState {
  MachineSessionState({
    required this.machineId,
    required this.endpointKey,
    this.syncPhase = SessionSyncPhase.disconnected,
    this.connectionGeneration = 0,
    this.freshness = SessionFreshness.none,
    this.staleSince,
    this.syncError,
    this.snapshot,
    List<InstalledPluginInfo> installedPlugins = const [],
  }) : installedPlugins = List<InstalledPluginInfo>.unmodifiable(
         installedPlugins,
       );

  final String machineId;
  final EndpointKey endpointKey;
  final SessionSyncPhase syncPhase;
  final int connectionGeneration;
  final SessionFreshness freshness;
  final DateTime? staleSince;
  final Object? syncError;
  final SessionGraph? snapshot;
  final List<InstalledPluginInfo> installedPlugins;

  bool get isLive => syncPhase == SessionSyncPhase.live;

  MachineSessionState copyWith({
    EndpointKey? endpointKey,
    SessionSyncPhase? syncPhase,
    int? connectionGeneration,
    SessionFreshness? freshness,
    DateTime? Function()? staleSince,
    Object? Function()? syncError,
    SessionGraph? Function()? snapshot,
    List<InstalledPluginInfo>? installedPlugins,
  }) {
    return MachineSessionState(
      machineId: machineId,
      endpointKey: endpointKey ?? this.endpointKey,
      syncPhase: syncPhase ?? this.syncPhase,
      connectionGeneration: connectionGeneration ?? this.connectionGeneration,
      freshness: freshness ?? this.freshness,
      staleSince: staleSince != null ? staleSince() : this.staleSince,
      syncError: syncError != null ? syncError() : this.syncError,
      snapshot: snapshot != null ? snapshot() : this.snapshot,
      installedPlugins: installedPlugins ?? this.installedPlugins,
    );
  }
}
