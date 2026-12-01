/// Reactive top-sheet overlays for `/feed`: `WS-DETAIL`,
/// `NAV-HOST-SWITCHER`, and `NAV-TRIAGE` (`NAV.md` §4.1–§4.2, §5).
library;

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'feed_presentation.dart';
import 'plugin_extension.dart';

/// Rebuilds a bottom-sheet child whenever [sessionStore] or
/// [machineController] notifies, preventing stale snapshots while open.
class _ReactiveSheetScope extends StatefulWidget {
  const _ReactiveSheetScope({
    required this.sessionStore,
    this.machineController,
    required this.builder,
  });

  final SessionStoreController sessionStore;
  final MachineShellController? machineController;
  final WidgetBuilder builder;

  @override
  State<_ReactiveSheetScope> createState() => _ReactiveSheetScopeState();
}

class _ReactiveSheetScopeState extends State<_ReactiveSheetScope> {
  @override
  void initState() {
    super.initState();
    widget.sessionStore.addListener(_onChanged);
    widget.machineController?.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(_ReactiveSheetScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionStore != widget.sessionStore) {
      oldWidget.sessionStore.removeListener(_onChanged);
      widget.sessionStore.addListener(_onChanged);
    }
    if (oldWidget.machineController != widget.machineController) {
      oldWidget.machineController?.removeListener(_onChanged);
      widget.machineController?.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    widget.sessionStore.removeListener(_onChanged);
    widget.machineController?.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// Action returned when `WS-DETAIL` pops.
sealed class WorkspaceDetailResult {
  const WorkspaceDetailResult();
}

final class WorkspaceDetailOpenAgent extends WorkspaceDetailResult {
  const WorkspaceDetailOpenAgent(this.paneKey);
  final PaneKey paneKey;
}

/// Shows `WS-DETAIL` (`/feed#ws-1`) top-anchored sheet (`NAV.md` §4.1, §4.2).
Future<WorkspaceDetailResult?> showWorkspaceDetailSheet({
  required BuildContext context,
  required SessionStoreController sessionStore,
  required MachineShellController machineController,
  required WorkspaceKey workspaceKey,
}) {
  return HerdrTopSheet.show<WorkspaceDetailResult>(
    context: context,
    alignment: HerdrTopSheetAlignment.center,
    maxWidth: 560,
    builder: (sheetCtx) {
      return _ReactiveSheetScope(
        sessionStore: sessionStore,
        machineController: machineController,
        builder: (ctx) {
          final size = MediaQuery.sizeOf(ctx);
          final isLandscape = size.width >= 600 && size.height < 500;

          HostAgentGroup? hostGroup;
          WorkspaceAgentGroup? wsGroup;
          for (final g in sessionStore.buildHostGroups(respectScopes: false)) {
            if (g.machine.id != workspaceKey.machineId) continue;
            for (final ws in g.workspaces) {
              if (ws.workspace.workspaceId == workspaceKey.workspaceId) {
                hostGroup = g;
                wsGroup = ws;
                break;
              }
            }
            if (wsGroup != null) break;
          }

          if (hostGroup == null || wsGroup == null) {
            return HerdrTopSheet(
              alignment: HerdrTopSheetAlignment.center,
              maxWidth: 560,
              header: HerdrSectionHeader(
                title: 'WORKSPACE CLOSED',
                variant: HerdrSectionHeaderVariant.sheetTitle,
                compact: isLandscape,
                trailing: HerdrInlineCliButton(
                  label: '×',
                  semanticLabel: 'Close workspace details',
                  minHeight: 22,
                  minWidth: 28,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  onPressed: () => Navigator.of(sheetCtx).pop(),
                ),
              ),
              body: Padding(
                padding: const EdgeInsets.all(HerdrSpacing.space12),
                child: Text(
                  'This workspace closed on the remote host.',
                  style: ctx.herdrTheme.monoBody.copyWith(
                    color: ctx.herdrTheme.muted,
                  ),
                ),
              ),
            );
          }

          final machine = hostGroup.machine;
          final sessionState = hostGroup.sessionState;
          final ws = wsGroup.workspace;
          final isStale = sessionState.freshness == SessionFreshness.stale;
          final detailRows = PanePresentation.workspaceDetailRows(
            ws,
            sessionName: machine.sessionName,
            agentCount: wsGroup.agents.length,
            shellCount: wsGroup.shells.length,
            cachedBranch: wsGroup.cachedBranch,
          );

          return HerdrTopSheet(
            alignment: HerdrTopSheetAlignment.center,
            maxWidth: 560,
            header: HerdrSectionHeader(
              title: 'WORKSPACE #${ws.number} ${ws.label} │ ${machine.name}',
              variant: HerdrSectionHeaderVariant.sheetTitle,
              compact: isLandscape,
              trailing: HerdrInlineCliButton(
                label: '×',
                semanticLabel: 'Close workspace details',
                minHeight: 22,
                minWidth: 28,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                onPressed: () => Navigator.of(sheetCtx).pop(),
              ),
            ),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HerdrKeyValueList(
                  labelWidth: 106,
                  rows: [
                    for (final row in detailRows)
                      HerdrKeyValueRow(
                        label: row.label,
                        value: row.value,
                        monospaceValue: true,
                      ),
                  ],
                ),
                HerdrSectionHeader(
                  title:
                      'AGENTS IN #${ws.number} ${ws.label} (${wsGroup.agents.length})',
                  compact: isLandscape,
                ),
                if (wsGroup.agents.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(HerdrSpacing.space12),
                    child: Text(
                      'No agents in this workspace.',
                      style: ctx.herdrTheme.monoBody.copyWith(
                        color: ctx.herdrTheme.muted,
                      ),
                    ),
                  )
                else
                  for (final entry in wsGroup.agents)
                    HerdrAgentRow(
                      tone: toneForAgentStatus(entry.pane.agentStatus),
                      leadingGlyph: agentGlyphFor(entry.pane, entry.agent),
                      name: PanePresentation.displayName(
                        entry.pane,
                        entry.agent,
                        entry.tab,
                      ),
                      chips: buildAgentRowChips(
                        entry.pane,
                        entry.agent,
                        isStale,
                      ),
                      compact: isLandscape,
                      semanticLabel:
                          '${PanePresentation.displayName(entry.pane, entry.agent, entry.tab)}, ${semanticStatusWord(entry.pane.agentStatus, isStale: isStale)}',
                      onTap: () => Navigator.of(sheetCtx).pop(
                        WorkspaceDetailOpenAgent(
                          PaneKey(machine.id, entry.pane.paneId),
                        ),
                      ),
                    ),
                HerdrSectionHeader(
                  title:
                      'SHELLS IN #${ws.number} ${ws.label} (${wsGroup.shells.length})',
                  compact: isLandscape,
                ),
                if (wsGroup.shells.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(HerdrSpacing.space12),
                    child: Text(
                      'No shells in this workspace.',
                      style: ctx.herdrTheme.monoBody.copyWith(
                        color: ctx.herdrTheme.muted,
                      ),
                    ),
                  )
                else
                  for (final entry in wsGroup.shells)
                    HerdrAgentRow(
                      tone: toneForAgentStatus(entry.pane.agentStatus),
                      name: PanePresentation.displayName(
                        entry.pane,
                        null,
                        entry.tab,
                      ),
                      chips: buildAgentRowChips(entry.pane, null, isStale),
                      compact: isLandscape,
                      semanticLabel:
                          '${PanePresentation.displayName(entry.pane, null, entry.tab)}, shell, ${semanticStatusWord(entry.pane.agentStatus, isStale: isStale)}',
                      onTap: () => Navigator.of(sheetCtx).pop(
                        WorkspaceDetailOpenAgent(
                          PaneKey(machine.id, entry.pane.paneId),
                        ),
                      ),
                    ),
                HerdrSectionHeader(
                  title: 'WORKSPACE ACTIONS',
                  compact: isLandscape,
                  trailing: const HerdrChip(
                    tone: HerdrTone.neutral,
                    label: 'FUTURE SPEC',
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.all(HerdrSpacing.space10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: HerdrDisabledButton(
                              label: '+ NEW AGENT',
                              compact: true,
                              minHeight: 36,
                            ),
                          ),
                          SizedBox(width: HerdrSpacing.space6),
                          Expanded(
                            child: HerdrDisabledButton(
                              label: 'RENAME WS',
                              compact: true,
                              minHeight: 36,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: HerdrSpacing.space6),
                      Row(
                        children: [
                          Expanded(
                            child: HerdrDisabledButton(
                              label: 'WORKTREES…',
                              compact: true,
                              minHeight: 36,
                            ),
                          ),
                          SizedBox(width: HerdrSpacing.space6),
                          Expanded(
                            child: HerdrDisabledButton(
                              label: 'CLOSE WS',
                              compact: true,
                              minHeight: 36,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

/// Action returned when `NAV-HOST-SWITCHER` pops so the host route becomes
/// current before dispatching security modals, connections, or navigation.
sealed class HostSwitcherResult {
  const HostSwitcherResult();
}

final class HostSwitcherSelectScope extends HostSwitcherResult {
  const HostSwitcherSelectScope(this.machineId);
  final String? machineId;
}

final class HostSwitcherOpenSecurity extends HostSwitcherResult {
  const HostSwitcherOpenSecurity({
    required this.machine,
    required this.openedFromMismatchError,
  });
  final MachineProfile machine;
  final bool openedFromMismatchError;
}

final class HostSwitcherConnectMachine extends HostSwitcherResult {
  const HostSwitcherConnectMachine(this.machine);
  final MachineProfile machine;
}

final class HostSwitcherRetryMachine extends HostSwitcherResult {
  const HostSwitcherRetryMachine(this.machineId);
  final String machineId;
}

final class HostSwitcherResyncMachine extends HostSwitcherResult {
  const HostSwitcherResyncMachine(this.machineId);
  final String machineId;
}

final class HostSwitcherResyncScope extends HostSwitcherResult {
  const HostSwitcherResyncScope(this.machineIds);
  final List<String> machineIds;
}

final class HostSwitcherDisconnectMachine extends HostSwitcherResult {
  const HostSwitcherDisconnectMachine(this.machineId);
  final String machineId;
}

final class HostSwitcherOpenDiagnostics extends HostSwitcherResult {
  const HostSwitcherOpenDiagnostics(this.machine);
  final MachineProfile machine;
}

final class HostSwitcherOpenHosts extends HostSwitcherResult {
  const HostSwitcherOpenHosts();
}

final class HostSwitcherOpenPlugin extends HostSwitcherResult {
  const HostSwitcherOpenPlugin({
    required this.machineId,
    required this.extension,
    required this.plugin,
  });
  final String machineId;
  final PluginExtension extension;
  final InstalledPluginInfo plugin;
}

/// Shows `NAV-HOST-SWITCHER` (`/feed#hosts`) top-anchored sheet (`NAV.md` §4.1–§4.2, §5).
Future<HostSwitcherResult?> showHostSwitcherSheet({
  required BuildContext context,
  required SessionStoreController sessionStore,
  required MachineShellController machineController,
  required PluginExtensionRegistry pluginRegistry,
}) {
  return HerdrTopSheet.show<HostSwitcherResult>(
    context: context,
    alignment: HerdrTopSheetAlignment.start,
    maxWidth: 420,
    builder: (sheetCtx) {
      return _ReactiveSheetScope(
        sessionStore: sessionStore,
        machineController: machineController,
        builder: (ctx) {
          final tokens = ctx.herdrTheme;
          final size = MediaQuery.sizeOf(ctx);
          final isLandscape = size.width >= 600 && size.height < 500;
          final groups = sessionStore.buildHostGroups(respectScopes: false);

          var liveCount = 0;
          var totalBlocked = 0;
          var totalWorking = 0;
          var totalWorkspaces = 0;
          for (final g in groups) {
            final t = machineController.stateFor(g.machine.id);
            if (isHostLive(t, g.sessionState)) {
              liveCount++;
              totalWorkspaces += g.workspaces.length;
              for (final ws in g.workspaces) {
                for (final entry in ws.agents) {
                  if (entry.pane.agentStatus == AgentStatus.blocked) {
                    totalBlocked++;
                  } else if (entry.pane.agentStatus == AgentStatus.working) {
                    totalWorking++;
                  }
                }
              }
            }
          }

          final activeHostScope = sessionStore.activeHostScope;
          final scopeTargets = activeHostScope != null
              ? <String>[activeHostScope]
              : <String>[for (final g in groups) g.machine.id];
          final eligibleResyncIds = <String>[
            for (final id in scopeTargets)
              if (machineController.stateFor(id).phase ==
                      ConnectionPhase.connected &&
                  (sessionStore.stateFor(id)?.syncPhase ==
                          SessionSyncPhase.live ||
                      sessionStore.stateFor(id)?.syncPhase ==
                          SessionSyncPhase.syncError))
                id,
          ];

          final pluginMatches =
              <
                ({
                  MachineProfile machine,
                  PluginExtension extension,
                  InstalledPluginInfo plugin,
                })
              >[];
          for (final g in groups) {
            final resolved = pluginRegistry.resolveEnabled(
              g.sessionState.installedPlugins,
            );
            for (final match in resolved) {
              pluginMatches.add((
                machine: g.machine,
                extension: match.extension,
                plugin: match.plugin,
              ));
            }
          }

          return HerdrTopSheet(
            alignment: HerdrTopSheetAlignment.start,
            maxWidth: 420,
            header: HerdrSectionHeader(
              title: 'HOSTS & MENU │ $liveCount LIVE',
              variant: HerdrSectionHeaderVariant.sheetTitle,
              compact: isLandscape,
              trailing: HerdrInlineCliButton(
                label: '×',
                semanticLabel: 'Close host switcher',
                minHeight: 22,
                minWidth: 28,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                onPressed: () => Navigator.of(sheetCtx).pop(),
              ),
            ),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (groups.length > 1)
                  HerdrCliRow(
                    tone: sessionStore.activeHostScope == null
                        ? HerdrTone.accent
                        : HerdrTone.neutral,
                    selected: sessionStore.activeHostScope == null,
                    leadingChips: const [
                      HerdrChip(tone: HerdrTone.accent, label: 'ALL'),
                    ],
                    title: 'All Live Hosts ($liveCount)',
                    meta:
                        '$totalBlocked blocked · $totalWorking working · $totalWorkspaces workspaces',
                    trailing: sessionStore.activeHostScope == null
                        ? const HerdrChip(tone: HerdrTone.ok, label: 'ACTIVE')
                        : null,
                    onTap: () =>
                        Navigator.of(sheetCtx)
                            .pop(const HostSwitcherSelectScope(null)),
                  ),
                for (final g in groups)
                  _buildHostRow(
                    sheetCtx,
                    group: g,
                    transportState: machineController.stateFor(g.machine.id),
                    isSelected: sessionStore.activeHostScope == g.machine.id,
                    connectionsBlocked: machineController.isConnectionBlocked(
                      g.machine,
                    ),
                  ),
                if (pluginMatches.isNotEmpty) ...[
                  HerdrSectionHeader(title: 'V2 PLUGINS', compact: isLandscape),
                  for (final match in pluginMatches)
                    HerdrCliRow(
                      tone: HerdrTone.ok,
                      title: match.extension.displayName,
                      trailingTitleChips: [
                        HerdrChip(
                          tone: HerdrTone.neutral,
                          label: 'HOST',
                          value: match.machine.name,
                        ),
                        if (match.extension.badgeLabel != null)
                          HerdrChip(
                            tone: HerdrTone.accent,
                            label: match.extension.badgeLabel!,
                          ),
                      ],
                      meta: 'Registered V2 PluginExtension · enabled',
                      onTap: () => Navigator.of(sheetCtx).pop(
                        HostSwitcherOpenPlugin(
                          machineId: match.machine.id,
                          extension: match.extension,
                          plugin: match.plugin,
                        ),
                      ),
                    ),
                ],
              ],
            ),
            footer: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: HerdrSpacing.space10,
                vertical: HerdrSpacing.space8,
              ),
              decoration: BoxDecoration(
                color: tokens.surface,
                border: Border(top: BorderSide(color: tokens.border)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: HerdrSecondaryButton(
                      label: 'MANAGE HOSTS',
                      compact: true,
                      onPressed: () =>
                          Navigator.of(sheetCtx)
                              .pop(const HostSwitcherOpenHosts()),
                    ),
                  ),
                  const SizedBox(width: HerdrSpacing.space8),
                  if (eligibleResyncIds.isNotEmpty)
                    HerdrPrimaryButton(
                      label: 'RESYNC',
                      compact: true,
                      onPressed: () =>
                          Navigator.of(sheetCtx)
                              .pop(HostSwitcherResyncScope(eligibleResyncIds)),
                    )
                  else
                    const HerdrDisabledButton(
                      label: 'RESYNC',
                      compact: true,
                      minHeight: 48,
                    ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

Widget _buildHostRow(
  BuildContext sheetCtx, {
  required HostAgentGroup group,
  required MachineTransportState transportState,
  required bool isSelected,
  required bool connectionsBlocked,
}) {
  final machine = group.machine;
  final sessionState = group.sessionState;
  final hasSecurity = hasHostSecurityChallenge(transportState);
  final isMismatch = isHostMismatchChallenge(transportState);

  if (hasSecurity) {
    final isAuthCheck =
        transportState.phase == ConnectionPhase.awaitingAuthCheck;
    final isCredential =
        transportState.phase == ConnectionPhase.awaitingCredential;
    final chipLabel = isCredential
        ? 'CRED'
        : (isAuthCheck ? 'AUTH' : (isMismatch ? 'KEY' : 'TOFU'));
    final tone = isMismatch ? HerdrTone.danger : HerdrTone.warn;
    final meta = isAuthCheck
        ? 'Tailscale check approval pending'
        : isMismatch
        ? 'Host key mismatch requires review'
        : isCredential
        ? 'SSH credentials required'
        : 'Verify SSH host key (TOFU)';
    final action = connectionsBlocked
        ? const HostSwitcherOpenHosts()
        : HostSwitcherOpenSecurity(
            machine: machine,
            openedFromMismatchError:
                transportState.phase == ConnectionPhase.error,
          );
    return HerdrCliRow(
      tone: tone,
      selected: isSelected,
      leadingChips: [HerdrChip(tone: tone, label: chipLabel)],
      title: machine.name,
      meta: meta,
      onTap: () => Navigator.of(sheetCtx).pop(action),
      actions: [
        HerdrInlineCliButton(
          label: connectionsBlocked
              ? 'HOSTS'
              : isCredential
              ? 'UNLOCK'
              : (isMismatch ? 'KEY' : 'RESOLVE'),
          variant: isMismatch
              ? HerdrInlineCliButtonVariant.dangerOutline
              : HerdrInlineCliButtonVariant.accent,
          onPressed: () => Navigator.of(sheetCtx).pop(action),
        ),
      ],
    );
  }

  if (isHostLive(transportState, sessionState)) {
    var blocked = 0;
    var working = 0;
    for (final ws in group.workspaces) {
      for (final entry in ws.agents) {
        if (entry.pane.agentStatus == AgentStatus.blocked) {
          blocked++;
        } else if (entry.pane.agentStatus == AgentStatus.working) {
          working++;
        }
      }
    }
    return HerdrCliRow(
      tone: HerdrTone.ok,
      selected: isSelected,
      leadingChips: const [HerdrChip(tone: HerdrTone.ok, label: 'LIVE')],
      title: machine.name,
      meta:
          '$blocked blocked · $working working · ${group.workspaces.length} ws',
      onTap: () =>
          Navigator.of(sheetCtx).pop(HostSwitcherSelectScope(machine.id)),
      actions: [
        HerdrInlineCliButton(
          label: 'DIAG',
          onPressed: () =>
              Navigator.of(sheetCtx).pop(HostSwitcherOpenDiagnostics(machine)),
        ),
      ],
    );
  }

  final HerdrTone tone;
  final String chipLabel;
  final String meta;
  final Widget? primaryAction;

  if (transportState.phase == ConnectionPhase.connected &&
      sessionState.syncPhase == SessionSyncPhase.syncing) {
    tone = HerdrTone.warn;
    chipLabel = 'SYNC';
    meta = 'Syncing live session snapshot…';
    primaryAction = null;
  } else if (transportState.phase == ConnectionPhase.connected &&
      sessionState.syncPhase == SessionSyncPhase.syncError) {
    tone = HerdrTone.danger;
    chipLabel = 'SYNC ERR';
    meta = 'Channel 2 open · awaiting Resync';
    primaryAction = HerdrInlineCliButton(
      label: 'RESYNC',
      variant: HerdrInlineCliButtonVariant.accent,
      onPressed: () =>
          Navigator.of(sheetCtx).pop(HostSwitcherResyncMachine(machine.id)),
    );
  } else if (sessionState.freshness == SessionFreshness.stale) {
    final pill = statusPillForState(transportState);
    return HerdrCliRow(
      tone: HerdrTone.warn,
      selected: isSelected,
      leadingChips: const [HerdrChip(tone: HerdrTone.neutral, label: 'STALE')],
      title: machine.name,
      meta: 'Cached (${group.workspaces.length} ws) · ${pill.label}',
      onTap: () =>
          Navigator.of(sheetCtx).pop(HostSwitcherSelectScope(machine.id)),
      actions: [
        HerdrInlineCliButton(
          label: 'DIAG',
          onPressed: () =>
              Navigator.of(sheetCtx).pop(HostSwitcherOpenDiagnostics(machine)),
        ),
      ],
    );
  } else if (transportState.phase == ConnectionPhase.connecting) {
    tone = HerdrTone.warn;
    chipLabel = 'CONN';
    meta = formatSubStage(transportState.subStage);
    primaryAction = HerdrInlineCliButton(
      label: 'STOP',
      onPressed: () =>
          Navigator.of(sheetCtx).pop(HostSwitcherDisconnectMachine(machine.id)),
    );
  } else if (transportState.phase == ConnectionPhase.reconnecting) {
    tone = HerdrTone.warn;
    chipLabel = 'RETRY';
    meta = redactAuthCheckUrls(
      transportState.error?.message ?? 'Reconnecting…',
    );
    primaryAction = HerdrInlineCliButton(
      label: 'RETRY',
      variant: HerdrInlineCliButtonVariant.accent,
      onPressed: connectionsBlocked
          ? null
          : () =>
                Navigator.of(sheetCtx)
                    .pop(HostSwitcherRetryMachine(machine.id)),
    );
  } else if (transportState.phase == ConnectionPhase.error) {
    tone = HerdrTone.danger;
    chipLabel = 'ERR';
    meta = redactAuthCheckUrls(
      transportState.error?.message ?? 'Connection error',
    );
    primaryAction = HerdrInlineCliButton(
      label: 'RETRY',
      variant: HerdrInlineCliButtonVariant.accent,
      onPressed: connectionsBlocked
          ? null
          : () =>
                Navigator.of(sheetCtx)
                    .pop(HostSwitcherRetryMachine(machine.id)),
    );
  } else {
    tone = HerdrTone.neutral;
    chipLabel = 'OFF';
    meta = 'Disconnected';
    primaryAction = HerdrInlineCliButton(
      label: 'CONN',
      variant: HerdrInlineCliButtonVariant.accent,
      onPressed: connectionsBlocked
          ? null
          : () =>
                Navigator.of(sheetCtx).pop(HostSwitcherConnectMachine(machine)),
    );
  }

  return HerdrCliRow(
    tone: tone,
    selected: isSelected,
    leadingChips: [HerdrChip(tone: tone, label: chipLabel)],
    title: machine.name,
    meta: meta,
    onTap: () =>
        Navigator.of(sheetCtx).pop(HostSwitcherSelectScope(machine.id)),
    actions: [
      ?primaryAction,
      HerdrInlineCliButton(
        label: 'DIAG',
        onPressed: () =>
            Navigator.of(sheetCtx).pop(HostSwitcherOpenDiagnostics(machine)),
      ),
    ],
  );
}

/// Action returned when `NAV-TRIAGE` pops.
sealed class BlockedTriageResult {
  const BlockedTriageResult();
}

final class BlockedTriageJump extends BlockedTriageResult {
  const BlockedTriageJump(this.item);
  final BlockedAgentItem item;
}

final class BlockedTriageViewStale extends BlockedTriageResult {
  const BlockedTriageViewStale(this.machineId);
  final String machineId;
}

/// Shows `NAV-TRIAGE` (`/feed#triage`) top-anchored cross-host blocked attention sheet (`NAV.md` §4.1–§4.2).
Future<BlockedTriageResult?> showBlockedTriageSheet({
  required BuildContext context,
  required SessionStoreController sessionStore,
}) {
  return HerdrTopSheet.show<BlockedTriageResult>(
    context: context,
    alignment: HerdrTopSheetAlignment.end,
    maxWidth: 440,
    builder: (sheetCtx) {
      return _ReactiveSheetScope(
        sessionStore: sessionStore,
        builder: (ctx) {
          final size = MediaQuery.sizeOf(ctx);
          final isLandscape = size.width >= 600 && size.height < 500;
          final liveBlocked = sessionStore.liveBlockedAgents;
          final staleBlocked = sessionStore.staleBlockedAgents;

          return HerdrTopSheet(
            alignment: HerdrTopSheetAlignment.end,
            maxWidth: 440,
            dangerAccent: true,
            header: HerdrSectionHeader(
              title: 'BLOCKED TRIAGE',
              tone: HerdrTone.danger,
              variant: HerdrSectionHeaderVariant.sheetTitle,
              compact: isLandscape,
              trailing: HerdrInlineCliButton(
                label: '×',
                semanticLabel: 'Close blocked triage',
                minHeight: 22,
                minWidth: 28,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                onPressed: () => Navigator.of(sheetCtx).pop(),
              ),
            ),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HerdrSectionHeader(
                  title: 'NEEDS ATTENTION (${liveBlocked.length})',
                  compact: isLandscape,
                ),
                if (liveBlocked.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(HerdrSpacing.space12),
                    child: Text(
                      'No live blocked agents.',
                      style: ctx.herdrTheme.monoBody.copyWith(
                        color: ctx.herdrTheme.muted,
                      ),
                    ),
                  )
                else
                  for (final item in liveBlocked)
                    _buildTriageLiveRow(
                      sheetCtx,
                      item: item,
                      compact: isLandscape,
                    ),
                if (staleBlocked.isNotEmpty) ...[
                  HerdrSectionHeader(
                    title: 'OFFLINE / STALE (${staleBlocked.length})',
                    compact: isLandscape,
                  ),
                  for (final item in staleBlocked)
                    _buildTriageStaleRow(
                      sheetCtx,
                      item: item,
                      compact: isLandscape,
                    ),
                ],
              ],
            ),
          );
        },
      );
    },
  );
}

Widget _buildTriageLiveRow(
  BuildContext sheetCtx, {
  required BlockedAgentItem item,
  required bool compact,
}) {
  final name = PanePresentation.displayName(item.pane, item.agent, item.tab);
  final baseSub = PanePresentation.agentSubtitle(
    item.pane,
    item.agent,
    item.tab,
  );
  final wsLabel = '#${item.workspace.number} ${item.workspace.label}';
  final subtitle = baseSub != null ? '$wsLabel │ $baseSub' : wsLabel;
  final metaChips = PanePresentation.metadataTokens(item.pane, item.agent, 2);
  final chips = <HerdrChip>[
    HerdrChip(tone: HerdrTone.neutral, label: 'HOST', value: item.machine.name),
    for (final token in metaChips)
      HerdrChip(
        tone: toneForMetadataToken(token),
        label: token.key,
        value: token.value,
      ),
  ];

  return HerdrAgentRow(
    tone: HerdrTone.danger,
    leadingGlyph: agentGlyphFor(item.pane, item.agent),
    name: name,
    chips: chips,
    subtitle: subtitle,
    monospaceSubtitle: true,
    compact: compact,
    semanticLabel: '$name, blocked, ${item.machine.name}, $wsLabel',
    trailing: HerdrInlineCliButton(
      label: 'JUMP',
      variant: HerdrInlineCliButtonVariant.accent,
      minHeight: 28,
      semanticLabel: 'Jump to $name on ${item.machine.name}',
      onPressed: () => Navigator.of(sheetCtx).pop(BlockedTriageJump(item)),
    ),
    onTap: () => Navigator.of(sheetCtx).pop(BlockedTriageJump(item)),
  );
}

Widget _buildTriageStaleRow(
  BuildContext sheetCtx, {
  required BlockedAgentItem item,
  required bool compact,
}) {
  final name = PanePresentation.displayName(item.pane, item.agent, item.tab);
  final wsLabel = '#${item.workspace.number} ${item.workspace.label}';
  return HerdrAgentRow(
    tone: HerdrTone.neutral,
    leadingGlyph: agentGlyphFor(item.pane, item.agent),
    name: name,
    chips: [
      const HerdrChip(tone: HerdrTone.neutral, label: 'STALE'),
      HerdrChip(
        tone: HerdrTone.neutral,
        label: 'HOST',
        value: item.machine.name,
      ),
    ],
    subtitle: wsLabel,
    monospaceSubtitle: true,
    compact: compact,
    semanticLabel: '$name, stale, ${item.machine.name}, $wsLabel',
    trailing: HerdrInlineCliButton(
      label: 'VIEW',
      minHeight: 28,
      semanticLabel: 'View stale host ${item.machine.name}',
      onPressed: () =>
          Navigator.of(sheetCtx).pop(BlockedTriageViewStale(item.machine.id)),
    ),
    onTap: () =>
        Navigator.of(sheetCtx).pop(BlockedTriageViewStale(item.machine.id)),
  );
}
