/// Domain-to-design-system presentation adapters for `/feed` (`NAV.md` §3–§4).
library;

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

/// Partitioned adaptive viewport layout modes (`NAV.md` §4.2, §4.3).
enum FeedLayoutMode {
  /// `(width < 840dp && height >= 500dp) || width < 600dp`
  singleColumn,

  /// `width >= 600dp && height < 500dp`
  landscapeSplit,

  /// `width >= 840dp && height >= 500dp`
  tablet,
}

/// Resolves the exact partitioned [FeedLayoutMode] from viewport [size].
FeedLayoutMode resolveFeedLayoutMode(Size size) {
  if (size.width >= 600 && size.height < 500) {
    return FeedLayoutMode.landscapeSplit;
  }
  if (size.width >= 840 && size.height >= 500) {
    return FeedLayoutMode.tablet;
  }
  return FeedLayoutMode.singleColumn;
}

/// Arguments supplied to `FeedShellScreen`'s `paneSlotBuilder` and
/// `paneHeaderActionsBuilder` hooks (`NAV-P3` / `NAV-P4` / Spec 3 handoff).
@immutable
final class FeedPaneSlotArgs {
  const FeedPaneSlotArgs({
    required this.paneKey,
    required this.machine,
    required this.sessionState,
    required this.pane,
    this.agent,
    this.workspace,
    required this.isLandscape,
    required this.isFullScreen,
    required this.isDualPane,
  });

  final PaneKey paneKey;
  final MachineProfile machine;
  final MachineSessionState sessionState;
  final PaneInfo pane;
  final AgentInfo? agent;
  final WorkspaceInfo? workspace;
  final bool isLandscape;
  final bool isFullScreen;
  final bool isDualPane;
}

/// Stage slot body builder injected into `FeedShellScreen`.
typedef FeedPaneSlotBuilder = Widget Function(
  BuildContext context,
  FeedPaneSlotArgs args,
);

/// Optional trailing action builder for `.acc-hdr` / `LAND-TERM-FULL` topbar.
typedef FeedPaneHeaderActionsBuilder = List<Widget> Function(
  BuildContext context,
  FeedPaneSlotArgs args,
);

/// Handoff arguments supplied to Spec 3 (`TRM`) [PaneTerminalBuilder] and
/// [PaneTerminalHeaderActionsBuilder] hooks (`NAV.md` §4.4).
@immutable
final class PaneTerminalSlotArgs {
  const PaneTerminalSlotArgs({
    required this.machineId,
    required this.pane,
    this.agent,
    this.workspace,
    required this.freshness,
    required this.streamState,
    required this.isMultiOpen,
    required this.isLandscape,
    this.keyboardOpen = false,
    required this.transportPool,
    required this.sessionStore,
    required this.onFold,
    this.coordinator,
    this.visibilityChanges,
    this.isVisibleTarget,
    this.isLiveTarget,
    this.readStatus,
    this.onSwipePrevious,
    this.onSwipeNext,
  });

  final String machineId;
  final PaneInfo pane;
  final AgentInfo? agent;
  final WorkspaceInfo? workspace;
  final SessionFreshness freshness;
  final PaneStreamSlotState streamState;
  final bool isMultiOpen;
  final bool isLandscape;
  final bool keyboardOpen;
  final TransportPoolController transportPool;
  final SessionStoreController sessionStore;
  final VoidCallback onFold;
  final PaneStreamCoordinator? coordinator;
  final Listenable? visibilityChanges;
  final bool Function()? isVisibleTarget;
  final bool Function()? isLiveTarget;
  final PaneTerminalReadStatus? readStatus;
  final VoidCallback? onSwipePrevious;
  final VoidCallback? onSwipeNext;

  PaneKey get key => PaneKey(machineId, pane.paneId);
}

/// Read feedback supplied by a terminal builder and shown in NAV's chrome.
final class PaneTerminalReadStatus extends ChangeNotifier {
  VoidCallback? retry;
  Object? error;
  bool hasOutput = false;

  void update({required Object? error, required bool hasOutput}) {
    if (this.error == error && this.hasOutput == hasOutput) return;
    this.error = error;
    this.hasOutput = hasOutput;
    notifyListeners();
  }
}

/// Spec 3 (`TRM`) terminal body builder hook injected into `MyApp` /
/// `FeedShellScreen` (`NAV.md` §4.4).
typedef PaneTerminalBuilder = Widget Function(
  BuildContext context,
  PaneTerminalSlotArgs args,
);

/// Spec 3 (`TRM`) trailing `.acc-hdr` / `LAND-TERM-FULL` header actions builder.
typedef PaneTerminalHeaderActionsBuilder = List<Widget> Function(
  BuildContext context,
  PaneTerminalSlotArgs args,
);

/// Resolved live agent or shell descriptor paired with its owning host,
/// workspace, and tab.
@immutable
final class ResolvedFeedAgent {
  const ResolvedFeedAgent({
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
  bool get isAgent => agent != null;
  bool get isStale => sessionState.freshness == SessionFreshness.stale;
  String get displayName => PanePresentation.displayName(pane, agent, tab);
  HerdrAgentGlyph? get agentGlyph => agentGlyphFor(pane, agent);
}

/// Maps [PanePresentation.agentKind] to a monochrome [HerdrAgentGlyph]
/// (`null` for Shells per `NAV.md` §3).
HerdrAgentGlyph? agentGlyphFor(PaneInfo pane, [AgentInfo? agent]) {
  return switch (PanePresentation.agentKind(agent, pane)) {
    null => null,
    AgentKind.claude => HerdrAgentGlyph.claude,
    AgentKind.codex => HerdrAgentGlyph.codex,
    AgentKind.agy => HerdrAgentGlyph.agy,
    AgentKind.generic => HerdrAgentGlyph.generic,
  };
}

/// Maps Protocol 22 [AgentStatus] to semantic [HerdrTone].
HerdrTone toneForAgentStatus(AgentStatus status) {
  return switch (status) {
    AgentStatus.blocked => HerdrTone.danger,
    AgentStatus.working => HerdrTone.warn,
    AgentStatus.done => HerdrTone.ok,
    AgentStatus.idle || AgentStatus.unknown => HerdrTone.neutral,
  };
}

/// Short uppercase status badge for standalone `.acc-hdr` headers (`NAV.md` §3).
String shortStatusLabel(AgentStatus status) {
  return switch (status) {
    AgentStatus.blocked => 'BLK',
    AgentStatus.working => 'RUN',
    AgentStatus.done => 'OK',
    AgentStatus.idle || AgentStatus.unknown => 'IDL',
  };
}

/// Screen-reader status word announced via `Semantics` (`NAV.md` §3).
String semanticStatusWord(AgentStatus status, {bool isStale = false}) {
  if (isStale) return 'stale';
  return switch (status) {
    AgentStatus.blocked => 'blocked',
    AgentStatus.working => 'working',
    AgentStatus.done => 'done',
    AgentStatus.idle || AgentStatus.unknown => 'idle',
  };
}

/// Compact workspace ribbon label (`1:api`, `2:mob`) per `NAV.md` §3.
String compactWorkspaceTabLabel(WorkspaceInfo workspace) {
  return '${workspace.number}:${workspace.label}';
}

/// Resolves semantic tone for an [AgentMetadataToken] (`CI ok`, `PR #42`, etc.).
HerdrTone toneForMetadataToken(AgentMetadataToken token) {
  final val = token.value.trim().toLowerCase();
  final key = token.key.trim().toUpperCase();
  if (val == 'ok' || val == 'pass' || val == 'passed' || val == 'green') {
    return HerdrTone.ok;
  }
  if (val == 'run' || val == 'running' || val == 'pending' || val == 'warn') {
    return HerdrTone.warn;
  }
  if (val == 'err' ||
      val == 'error' ||
      val == 'fail' ||
      val == 'failed' ||
      val == 'blk' ||
      val == 'blocked') {
    return HerdrTone.danger;
  }
  if (key == 'PR' || val.startsWith('#')) {
    return HerdrTone.accent;
  }
  return HerdrTone.neutral;
}

/// Builds `HerdrChip` list for an Agent or Shell row (`STALE` when stale + up
/// to 3 metadata tokens strictly for Agents per `NAV.md` §3).
List<HerdrChip> buildAgentRowChips(
  PaneInfo pane, [
  AgentInfo? agent,
  bool isStale = false,
]) {
  final tokens = agent != null
      ? PanePresentation.metadataTokens(pane, agent)
      : const <AgentMetadataToken>[];
  if (!isStale && tokens.isEmpty) return const <HerdrChip>[];
  return List<HerdrChip>.unmodifiable([
    if (isStale) const HerdrChip(tone: HerdrTone.neutral, label: 'STALE'),
    for (final token in tokens)
      HerdrChip(
        tone: toneForMetadataToken(token),
        label: token.key,
        value: token.value,
      ),
  ]);
}

/// Builds metadata, host, and workspace chips shared by `.acc-hdr`
/// (`FeedStageHeader`) and `LAND-TERM-FULL` topbar (`NAV.md` §3, §4.3).
List<HerdrChip> buildStageMetadataChips(
  ResolvedFeedAgent entry, {
  required bool showHostChip,
  required bool showWorkspaceChip,
}) {
  final metadataChips = entry.isAgent
      ? PanePresentation.metadataTokens(entry.pane, entry.agent)
      : const <AgentMetadataToken>[];
  return List<HerdrChip>.unmodifiable([
    if (entry.isStale) const HerdrChip(tone: HerdrTone.neutral, label: 'STALE'),
    for (final token in metadataChips)
      HerdrChip(
        tone: toneForMetadataToken(token),
        label: token.key,
        value: token.value,
      ),
    if (showHostChip)
      HerdrChip(
        tone: HerdrTone.neutral,
        label: 'HOST',
        value: entry.machine.name,
      ),
    if (showWorkspaceChip)
      HerdrChip(
        tone: HerdrTone.accent,
        label: 'WS',
        value: compactWorkspaceTabLabel(entry.workspace),
      ),
  ]);
}

/// Mono subtitle of a `NAV-AGENTS` / `NAV-TRIAGE` row (`NAV.md` §4.2):
/// `#<ws.number> <ws.label> (<branchOrCheckout>) │ <state label>`, the
/// parentheses and the state label omitted when absent.
String agentSheetSubtitle(BlockedAgentItem item) {
  final branch = PanePresentation.workspaceBranchOrCheckout(
    item.workspace,
    cachedBranch: item.cachedBranch,
  );
  final base = '#${item.workspace.number} ${item.workspace.label}';
  final located = branch != null ? '$base ($branch)' : base;
  final state = PanePresentation.agentSubtitle(item.pane, item.agent, item.tab);
  return state != null ? '$located │ $state' : located;
}

/// Resolves whether a host currently holds an interactive security challenge.
bool hasHostSecurityChallenge(MachineTransportState state) {
  return interactiveSecurityHandshakeId(state) != null ||
      (state.phase == ConnectionPhase.error &&
          state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch &&
          state.mismatchDetails != null);
}

/// Resolves whether a host's active security challenge is a host-key mismatch.
bool isHostMismatchChallenge(MachineTransportState state) {
  return (state.phase == ConnectionPhase.awaitingHostKey &&
          state.hostKeyChallenge?.isMismatch == true) ||
      (state.phase == ConnectionPhase.error &&
          state.error?.kind == HerdrTransportErrorKind.hostKeyMismatch &&
          state.mismatchDetails != null);
}

/// Whether [host] is live (`connected` + `syncPhase == live`).
bool isHostLive(
  MachineTransportState transportState,
  MachineSessionState sessionState,
) {
  return transportState.phase == ConnectionPhase.connected &&
      sessionState.syncPhase == SessionSyncPhase.live;
}

/// Topbar / switcher dot tone for a single host.
HerdrTone hostDotTone(
  MachineTransportState transportState,
  MachineSessionState sessionState,
) {
  if (transportState.phase == ConnectionPhase.error ||
      sessionState.syncPhase == SessionSyncPhase.syncError) {
    return HerdrTone.danger;
  }
  if (isHostLive(transportState, sessionState)) {
    return HerdrTone.ok;
  }
  if (transportState.phase == ConnectionPhase.disconnected &&
      sessionState.freshness == SessionFreshness.none) {
    return HerdrTone.neutral;
  }
  return HerdrTone.warn;
}

/// Aggregate topbar dot tone for `ALL HOSTS`.
HerdrTone allHostsDotTone(
  List<HostAgentGroup> groups,
  MachineShellController machineController,
) {
  var hasLive = false;
  var hasWarn = false;
  for (final group in groups) {
    final t = machineController.stateFor(group.machine.id);
    final tone = hostDotTone(t, group.sessionState);
    if (tone == HerdrTone.danger) return HerdrTone.danger;
    if (tone == HerdrTone.ok) hasLive = true;
    if (tone == HerdrTone.warn) hasWarn = true;
  }
  if (hasLive) return HerdrTone.ok;
  if (hasWarn) return HerdrTone.warn;
  return HerdrTone.neutral;
}

/// Formats a UTC `HH:MM UTC` timestamp for stale snapshot banners.
String formatUtcHourMinute(DateTime timestamp) {
  final utc = timestamp.toUtc();
  final hh = utc.hour.toString().padLeft(2, '0');
  final mm = utc.minute.toString().padLeft(2, '0');
  return '$hh:$mm UTC';
}
