/// `/feed` header and its full-height overlay sheets: `NAV-HOST-SWITCHER`,
/// `NAV-AGENTS`, `WS-DETAIL` and `NAV-TRIAGE` (`NAV.md` §4.0–§4.2, §5).
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'feed_presentation.dart';
import 'plugin_extension.dart';

/// Rebuilds a sheet child (or the header drawn above it) whenever
/// [sessionStore] or [machineController] notifies, preventing stale snapshots
/// while open.
class FeedReactiveScope extends StatefulWidget {
  const FeedReactiveScope({
    super.key,
    required this.sessionStore,
    this.machineController,
    required this.builder,
  });

  final SessionStoreController sessionStore;
  final MachineShellController? machineController;
  final WidgetBuilder builder;

  @override
  State<FeedReactiveScope> createState() => FeedReactiveScopeState();
}

class FeedReactiveScopeState extends State<FeedReactiveScope> {
  @override
  void initState() {
    super.initState();
    widget.sessionStore.addListener(_onChanged);
    widget.machineController?.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(FeedReactiveScope oldWidget) {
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

// -----------------------------------------------------------------------------
// Header (`NAV.md` §4.0 *Header & chrome model*, §4.1 *HerdrTopBar*)
// -----------------------------------------------------------------------------

/// A cell of the `/feed` header.
enum FeedHeaderCell { back, hosts, agents, triage }

/// The one `/feed` header, same cells in Portrait, Landscape and Tablet: an
/// optional back chevron, the `ALL HOSTS` / `<host>` and `AGENTS (n)` popover
/// tabs, and the trailing `!N` tab (`NAV.md` §4.1). [open] joins that tab to its
/// sheet; every cell reports through [onCell].
class FeedTopBar extends StatelessWidget implements PreferredSizeWidget {
  const FeedTopBar({
    super.key,
    required this.sessionStore,
    required this.machineController,
    required this.onCell,
    this.open,
    this.showBack = false,
    this.compact = false,
  });

  final SessionStoreController sessionStore;
  final MachineShellController machineController;
  final ValueChanged<FeedHeaderCell> onCell;
  final FeedHeaderCell? open;
  final bool showBack;
  final bool compact;

  @override
  Size get preferredSize => Size.fromHeight(compact ? 32 : 40);

  /// `ALL HOSTS` or the scoped host's short name.
  static String hostLabel(
    SessionStoreController sessionStore,
    MachineShellController machineController,
  ) {
    final scope = sessionStore.activeHostScope;
    if (scope == null) return 'ALL HOSTS';
    return machineController.machineById(scope)?.name ?? scope;
  }

  @override
  Widget build(BuildContext context) {
    final blocked = sessionStore.liveBlockedCount;
    final agents = sessionStore.liveAgentsCount;
    final host = hostLabel(sessionStore, machineController);
    return HerdrTopBar(
      compact: compact,
      leading: [
        if (showBack)
          HerdrBackButton(
            compact: compact,
            onPressed: () => onCell(FeedHeaderCell.back),
          ),
        HerdrPopoverButton(
          label: host,
          compact: compact,
          open: open == FeedHeaderCell.hosts,
          semanticLabel: 'Hosts, $host',
          onPressed: () => onCell(FeedHeaderCell.hosts),
        ),
        HerdrPopoverButton(
          label: 'AGENTS ($agents)',
          compact: compact,
          open: open == FeedHeaderCell.agents,
          semanticLabel: 'Live agents, $agents',
          onPressed: () => onCell(FeedHeaderCell.agents),
        ),
      ],
      trailing: [
        // Hidden when a mid-session store block makes the feed unavailable.
        if (machineController.isFeedAvailable)
          HerdrPopoverButton(
            label: '!$blocked',
            compact: compact,
            open: open == FeedHeaderCell.triage,
            tone: blocked > 0 ? HerdrTone.danger : null,
            showRightBorder: false,
            semanticLabel: 'Blocked triage, $blocked blocked',
            onPressed: () => onCell(FeedHeaderCell.triage),
          ),
      ],
    );
  }
}

/// Draws the header of the screen that opened a sheet, [open] tab joined, every
/// cell reporting through [onCell] (`NAV.md` §4.0: a modal's backdrop shows its
/// opener's header).
typedef FeedHeaderBuilder = PreferredSizeWidget Function(
  BuildContext context,
  FeedHeaderCell? open,
  ValueChanged<FeedHeaderCell> onCell,
);

/// Common result of every `/feed` sheet: a header cell tapped over the sheet
/// (pop first, then act, `NAV.md` §4.1) or the sheet's own action.
sealed class FeedSheetResult {
  const FeedSheetResult();
}

/// A header cell other than the open tab was tapped over a sheet.
final class FeedSheetHeaderTap extends FeedSheetResult {
  const FeedSheetHeaderTap(this.cell);
  final FeedHeaderCell cell;
}

/// Ctrl/Cmd+R: manual Resync of the hosts in scope (`NAV.md` §2.1), on the
/// feed and on every sheet over it (a sheet is its own route and focus). A
/// failure is the hosts' own state, never an unhandled error.
class FeedResyncShortcut extends StatelessWidget {
  const FeedResyncShortcut({
    required this.sessionStore,
    required this.child,
    this.autofocus = true,
    super.key,
  });

  final SessionStoreController sessionStore;
  final Widget child;

  /// The sheet body takes the focus; its header only forwards key events.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    void resync() => unawaited(
      sessionStore
          .resyncScope(hostScope: sessionStore.activeHostScope)
          .catchError((Object _) {}),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): resync,
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true): resync,
      },
      child: Focus(autofocus: autofocus, child: child),
    );
  }
}

/// Opens a sheet over [context] with the opener's header (open tab joined)
/// drawn above its barrier, so its cells stay tappable. [headerBuilder]
/// defaults to the `/feed` [FeedTopBar]; without a [machineController] either,
/// no header is drawn.
Future<FeedSheetResult?> _showFeedSheet({
  required BuildContext context,
  required SessionStoreController sessionStore,
  required MachineShellController? machineController,
  required HerdrTopSheetAlignment alignment,
  required double maxWidth,
  required FeedHeaderCell? open,
  required WidgetBuilder builder,
  FeedHeaderBuilder? headerBuilder,
  bool resyncShortcut = true,
}) {
  final controller = machineController;
  final FeedHeaderBuilder? resolved =
      headerBuilder ??
      (controller == null
          ? null
          : (ctx, open, onCell) => FeedTopBar(
              sessionStore: sessionStore,
              machineController: controller,
              compact: isHerdrLandscape(ctx),
              open: open,
              onCell: onCell,
            ));
  // Ctrl/Cmd+R belongs to the feed's own sheets, not to `NAV-TRIAGE` over
  // `/machines` (`NAV.md` §2.1).
  Widget withResync(Widget child, {bool autofocus = true}) => resyncShortcut
      ? FeedResyncShortcut(
          sessionStore: sessionStore,
          autofocus: autofocus,
          child: child,
        )
      : child;
  return HerdrTopSheet.show<FeedSheetResult>(
    context: context,
    alignment: alignment,
    maxWidth: maxWidth,
    topBarBuilder: resolved == null
        ? null
        : (dialogCtx) => withResync(
            FeedReactiveScope(
              sessionStore: sessionStore,
              machineController: controller,
              builder: (ctx) {
                final bar = resolved(ctx, open, (cell) {
                  // Taps during the sheet's exit animation are ignored: the
                  // pop would otherwise reach the route underneath.
                  if (ModalRoute.of(dialogCtx)?.isCurrent != true) return;
                  Navigator.of(dialogCtx)
                      .pop(cell == open ? null : FeedSheetHeaderTap(cell));
                });
                // A resize can swap the opener's header for one without this
                // tab (`AGENTS`, `HOSTS` exist on the feed's own bar only; a list-only
                // sheet has none): the sheet closes rather than float under a header that lacks it.
                // The `!N` tab is gone too when the feed became unavailable
                // (storage locked): the sheet closes so `OPEN HOSTS` stays
                // reachable.
                final triageGone =
                    open == FeedHeaderCell.triage &&
                    controller != null &&
                    !controller.isFeedAvailable;
                if (triageGone ||
                    (open != FeedHeaderCell.triage && bar is! FeedTopBar)) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!dialogCtx.mounted) return;
                    final route = ModalRoute.of(dialogCtx);
                    if (route != null && route.isActive) {
                      Navigator.of(dialogCtx).removeRoute(route);
                    }
                  });
                }
                return bar;
              },
            ),
            autofocus: false,
          ),
    builder: (ctx) => withResync(Builder(builder: builder)),
  );
}

/// Pull-to-refresh over a sheet list: Resync of the eligible hosts of
/// [hostScope] (`NAV.md` §2.1).
Widget _refreshable({
  required SessionStoreController sessionStore,
  required String? hostScope,
  required Widget child,
}) {
  return Builder(
    builder: (context) => ScrollConfiguration(
      // The platform default (edge limits, spring-back) under an always
      // scrollable parent, so a short list still pulls to refresh.
      behavior: ScrollConfiguration.of(context).copyWith(
        physics: AlwaysScrollableScrollPhysics(
          parent: ScrollConfiguration.of(context).getScrollPhysics(context),
        ),
      ),
      child: RefreshIndicator(
        onRefresh: () => sessionStore.resyncScope(hostScope: hostScope),
        child: child,
      ),
    ),
  );
}

/// Muted card of an empty sheet body (`NO LIVE AGENTS`,
/// `NOTHING NEEDS ATTENTION`).
class _EmptyBox extends StatelessWidget {
  const _EmptyBox(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Padding(
      padding: const EdgeInsets.all(HerdrSpacing.space12),
      child: HerdrCard(
        padding: const EdgeInsets.all(HerdrSpacing.space16),
        child: SizedBox(
          width: double.infinity,
          child: Text(
            title,
            style: tokens.monoL.copyWith(
              color: tokens.fg,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// WS-DETAIL
// -----------------------------------------------------------------------------

/// Action returned when `WS-DETAIL` pops.
sealed class WorkspaceDetailResult extends FeedSheetResult {
  const WorkspaceDetailResult();
}

final class WorkspaceDetailOpenAgent extends WorkspaceDetailResult {
  const WorkspaceDetailOpenAgent(this.paneKey);
  final PaneKey paneKey;
}

/// **`SCOPE WORKSPACE`**: scope `/feed` to the workspace (`FEED-SCOPED-WS`).
final class WorkspaceDetailScopeWorkspace extends WorkspaceDetailResult {
  const WorkspaceDetailScopeWorkspace(this.workspaceKey);
  final WorkspaceKey workspaceKey;
}

/// Shows `WS-DETAIL` (`/feed#ws-1`): full-height sheet opened from a workspace
/// header or the `FEED-SCOPED-WS` bar (no tab is open), pinned footer
/// **`SCOPE WORKSPACE`** hidden when already scoped to that workspace
/// (`NAV.md` §4.1–§4.2).
Future<FeedSheetResult?> showWorkspaceDetailSheet({
  required BuildContext context,
  required SessionStoreController sessionStore,
  required MachineShellController machineController,
  required WorkspaceKey workspaceKey,
  FeedHeaderBuilder? headerBuilder,
}) {
  return _showFeedSheet(
    context: context,
    sessionStore: sessionStore,
    machineController: machineController,
    alignment: HerdrTopSheetAlignment.center,
    maxWidth: 560,
    open: null,
    headerBuilder: headerBuilder,
    builder: (sheetCtx) {
      return FeedReactiveScope(
        sessionStore: sessionStore,
        machineController: machineController,
        builder: (ctx) {
          final isLandscape = isHerdrLandscape(ctx);
          final tokens = ctx.herdrTheme;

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
                onClose: () => Navigator.of(sheetCtx).pop(),
                closeSemanticLabel: 'Close workspace details',
              ),
              body: Padding(
                padding: const EdgeInsets.all(HerdrSpacing.space12),
                child: Text(
                  'This workspace closed on the remote host.',
                  style: tokens.monoBody.copyWith(color: tokens.muted),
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
          final alreadyScoped = sessionStore.scopedWorkspaceKey == workspaceKey;

          return HerdrTopSheet(
            alignment: HerdrTopSheetAlignment.center,
            maxWidth: 560,
            header: HerdrSectionHeader(
              title: 'WORKSPACE #${ws.number} ${ws.label} │ ${machine.name}',
              variant: HerdrSectionHeaderVariant.sheetTitle,
              compact: isLandscape,
              onClose: () => Navigator.of(sheetCtx).pop(),
              closeSemanticLabel: 'Close workspace details',
            ),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HerdrKeyValueList(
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
                      style: tokens.monoBody.copyWith(color: tokens.muted),
                    ),
                  )
                else
                  for (final entry in wsGroup.agents)
                    HerdrAgentRow(
                      tone: isStale
                          ? HerdrTone.neutral
                          : toneForAgentStatus(entry.pane.agentStatus),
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
                      style: tokens.monoBody.copyWith(color: tokens.muted),
                    ),
                  )
                else
                  for (final entry in wsGroup.shells)
                    HerdrAgentRow(
                      tone: isStale
                          ? HerdrTone.neutral
                          : toneForAgentStatus(entry.pane.agentStatus),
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
              ],
            ),
            footer: alreadyScoped
                ? null
                : HerdrFooterBar(
                    safeAreaBottom: true,
                    compact: isLandscape,
                    actions: [
                      HerdrSecondaryButton(
                        label: 'SCOPE WORKSPACE',
                        expanded: true,
                        onPressed: () => Navigator.of(sheetCtx)
                            .pop(WorkspaceDetailScopeWorkspace(workspaceKey)),
                      ),
                    ],
                  ),
          );
        },
      );
    },
  );
}

// -----------------------------------------------------------------------------
// NAV-HOST-SWITCHER
// -----------------------------------------------------------------------------

/// Action returned when `NAV-HOST-SWITCHER` pops so the host route becomes
/// current before dispatching security modals, connections, or navigation.
sealed class HostSwitcherResult extends FeedSheetResult {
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

final class HostSwitcherDisconnectMachine extends HostSwitcherResult {
  const HostSwitcherDisconnectMachine(this.machineId);
  final String machineId;
}

final class HostSwitcherOpenDiagnostics extends HostSwitcherResult {
  const HostSwitcherOpenDiagnostics(this.machine);
  final MachineProfile machine;
}

/// Footer **`MANAGE HOSTS`** (`/machines`).
/// A host row drawn `BLOCKED`: re-evaluated at tap time (blocked storage, then
/// the current challenge, then the host scope), not a plain `MANAGE HOSTS`.
final class HostSwitcherBlockedRow extends HostSwitcherResult {
  const HostSwitcherBlockedRow(this.machineId);
  final String machineId;
}

final class HostSwitcherOpenHosts extends HostSwitcherResult {
  const HostSwitcherOpenHosts();
}

/// Footer **`SSH KEYS`** (`/keys`).
final class HostSwitcherOpenKeys extends HostSwitcherResult {
  const HostSwitcherOpenKeys();
}

/// Footer primary **`+ ADD HOST`** (`/machines/new`).
final class HostSwitcherAddHost extends HostSwitcherResult {
  const HostSwitcherAddHost();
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

/// Shows `NAV-HOST-SWITCHER` (`/feed#hosts`) hanging from the open `ALL HOSTS`
/// / `<host>` tab, footer `MANAGE HOSTS` / `SSH KEYS` / `+ ADD HOST`, and
/// pull-to-refresh Resync of the hosts in scope (`NAV.md` §4.1–§4.2, §5).
Future<FeedSheetResult?> showHostSwitcherSheet({
  required BuildContext context,
  required SessionStoreController sessionStore,
  required MachineShellController machineController,
  required PluginExtensionRegistry pluginRegistry,
  FeedHeaderBuilder? headerBuilder,
}) {
  return _showFeedSheet(
    context: context,
    sessionStore: sessionStore,
    machineController: machineController,
    alignment: HerdrTopSheetAlignment.start,
    maxWidth: 420,
    open: FeedHeaderCell.hosts,
    headerBuilder: headerBuilder,
    builder: (sheetCtx) {
      return FeedReactiveScope(
        sessionStore: sessionStore,
        machineController: machineController,
        builder: (ctx) {
          final isLandscape = isHerdrLandscape(ctx);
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

          return _refreshable(
            sessionStore: sessionStore,
            hostScope: sessionStore.activeHostScope,
            child: HerdrTopSheet(
              alignment: HerdrTopSheetAlignment.start,
              maxWidth: 420,
              header: HerdrSectionHeader(
                title: 'HOSTS │ $liveCount LIVE',
                variant: HerdrSectionHeaderVariant.sheetTitle,
                compact: isLandscape,
                onClose: () => Navigator.of(sheetCtx).pop(),
                closeSemanticLabel: 'Close host switcher',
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
                      compact: isLandscape,
                      selected: sessionStore.activeHostScope == null,
                      leadingChips: const [
                        HerdrChip(tone: HerdrTone.accent, label: 'ALL'),
                      ],
                      title: 'All Live Hosts ($liveCount)',
                      meta:
                          '$totalBlocked blocked · $totalWorking working · $totalWorkspaces workspaces',
                      // Same footprint selected or not (`ACTIVE` reserves its width).
                      trailing: Stack(
                        alignment: Alignment.centerRight,
                        children: [
                          const Visibility(
                            visible: false,
                            maintainSize: true,
                            maintainAnimation: true,
                            maintainState: true,
                            child: HerdrChip(
                              tone: HerdrTone.ok,
                              label: 'ACTIVE',
                            ),
                          ),
                          sessionStore.activeHostScope == null
                              ? const HerdrChip(
                                  tone: HerdrTone.ok,
                                  label: 'ACTIVE',
                                )
                              : const HerdrRowChevron(),
                        ],
                      ),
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
                      compact: isLandscape,
                    ),
                  if (pluginMatches.isNotEmpty) ...[
                    HerdrSectionHeader(
                      title: 'V2 PLUGINS',
                      compact: isLandscape,
                    ),
                    for (final match in pluginMatches)
                      HerdrCliRow(
                        tone: HerdrTone.ok,
                        compact: isLandscape,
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
                        trailing: const HerdrRowChevron(),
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
              footer: HerdrFooterBar(
                compact: isLandscape,
                actions: [
                  HerdrSecondaryButton(
                    label: 'MANAGE HOSTS',
                    expanded: true,
                    onPressed: () =>
                        Navigator.of(sheetCtx)
                            .pop(const HostSwitcherOpenHosts()),
                  ),
                  HerdrSecondaryButton(
                    label: 'SSH KEYS',
                    expanded: true,
                    onPressed: () =>
                        Navigator.of(sheetCtx)
                            .pop(const HostSwitcherOpenKeys()),
                  ),
                  HerdrPrimaryButton(
                    label: '+ ADD HOST',
                    expanded: true,
                    onPressed: () =>
                        Navigator.of(sheetCtx).pop(const HostSwitcherAddHost()),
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
  required bool compact,
}) {
  final machine = group.machine;
  final sessionState = group.sessionState;

  Widget chevron(HerdrTone tone) =>
      HerdrRowChevron(accent: tone == HerdrTone.danger);

  // Blocked-store precedence before phase/freshness (`NAV.md` §4.2).
  if (connectionsBlocked) {
    return HerdrCliRow(
      tone: HerdrTone.danger,
      compact: compact,
      selected: isSelected,
      leadingChips: const [HerdrChip(tone: HerdrTone.danger, label: 'BLOCKED')],
      title: machine.name,
      meta: 'Blocked by secure storage — tap to open Hosts',
      trailing: chevron(HerdrTone.danger),
      onTap: () =>
          Navigator.of(sheetCtx).pop(HostSwitcherBlockedRow(machine.id)),
    );
  }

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
    return HerdrCliRow(
      tone: tone,
      compact: compact,
      selected: isSelected,
      leadingChips: [HerdrChip(tone: tone, label: chipLabel)],
      title: machine.name,
      meta: meta,
      trailing: chevron(tone),
      onTap: () => Navigator.of(sheetCtx).pop(
        HostSwitcherOpenSecurity(
          machine: machine,
          openedFromMismatchError:
              transportState.phase == ConnectionPhase.error,
        ),
      ),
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
      compact: compact,
      selected: isSelected,
      leadingChips: const [HerdrChip(tone: HerdrTone.ok, label: 'LIVE')],
      title: machine.name,
      meta:
          '$blocked blocked · $working working · ${group.workspaces.length} ws',
      trailing: chevron(HerdrTone.ok),
      onTap: () =>
          Navigator.of(sheetCtx).pop(HostSwitcherSelectScope(machine.id)),
    );
  }

  final HerdrTone tone;
  final String chipLabel;
  final String meta;

  if (transportState.phase == ConnectionPhase.connected &&
      sessionState.syncPhase == SessionSyncPhase.syncing) {
    tone = HerdrTone.warn;
    chipLabel = 'SYNC';
    meta = 'Syncing live session snapshot…';
  } else if (transportState.phase == ConnectionPhase.connected &&
      sessionState.syncPhase == SessionSyncPhase.syncError) {
    tone = HerdrTone.danger;
    chipLabel = 'SYNC ERR';
    meta = 'Channel 2 open · awaiting Resync';
  } else if (sessionState.freshness == SessionFreshness.stale) {
    final pill = statusPillForState(transportState);
    tone = HerdrTone.warn;
    chipLabel = 'STALE';
    meta = 'Cached (${group.workspaces.length} ws) · ${pill.label}';
  } else if (transportState.phase == ConnectionPhase.connecting) {
    tone = HerdrTone.warn;
    chipLabel = 'CONN';
    meta = formatSubStage(transportState.subStage);
  } else if (transportState.phase == ConnectionPhase.reconnecting) {
    tone = HerdrTone.warn;
    chipLabel = 'RETRY';
    meta = redactAuthCheckUrls(
      transportState.error?.message ?? 'Reconnecting…',
    );
  } else if (transportState.phase == ConnectionPhase.error) {
    tone = HerdrTone.danger;
    chipLabel = 'ERR';
    meta = redactAuthCheckUrls(
      transportState.error?.message ?? 'Connection error',
    );
  } else {
    tone = HerdrTone.neutral;
    chipLabel = 'OFF';
    meta = 'Disconnected';
  }

  return HerdrCliRow(
    tone: tone,
    compact: compact,
    selected: isSelected,
    leadingChips: [HerdrChip(tone: tone, label: chipLabel)],
    title: machine.name,
    meta: meta,
    trailing: chevron(tone),
    onTap: () =>
        Navigator.of(sheetCtx).pop(HostSwitcherSelectScope(machine.id)),
  );
}

// -----------------------------------------------------------------------------
// NAV-AGENTS
// -----------------------------------------------------------------------------

/// Action returned when `NAV-AGENTS` pops.
sealed class AgentsSheetResult extends FeedSheetResult {
  const AgentsSheetResult();
}

/// A row: open that Agent like a `NAV-TRIAGE` row.
final class AgentsSheetOpenAgent extends AgentsSheetResult {
  const AgentsSheetOpenAgent(this.item);
  final BlockedAgentItem item;
}

/// Footer **`SHELLS (m)`** (`FEED-SHELLS`).
final class AgentsSheetViewShells extends AgentsSheetResult {
  const AgentsSheetViewShells();
}

/// Shows `NAV-AGENTS` (`/feed#agents`) hanging from the open `AGENTS (n)` tab:
/// the live Agents of `(activeHostScope, scopedWorkspaceKey)`, `BLOCKED (b)`
/// first then `ACTIVE & IDLE (a)`, footer `SHELLS (m)` (`NAV.md` §4.2).
Future<FeedSheetResult?> showAgentsSheet({
  required BuildContext context,
  required SessionStoreController sessionStore,
  required MachineShellController machineController,
  FeedHeaderBuilder? headerBuilder,
}) {
  return _showFeedSheet(
    context: context,
    sessionStore: sessionStore,
    machineController: machineController,
    alignment: HerdrTopSheetAlignment.start,
    maxWidth: 420,
    open: FeedHeaderCell.agents,
    headerBuilder: headerBuilder,
    builder: (sheetCtx) {
      return FeedReactiveScope(
        sessionStore: sessionStore,
        machineController: machineController,
        builder: (ctx) {
          final isLandscape = isHerdrLandscape(ctx);
          final live = sessionStore.liveAgents(
            hostScope: sessionStore.activeHostScope,
            workspaceScope: sessionStore.scopedWorkspaceKey,
          );
          final blocked = [
            for (final item in live)
              if (item.pane.agentStatus == AgentStatus.blocked) item,
          ];
          final active = [
            for (final item in live)
              if (item.pane.agentStatus != AgentStatus.blocked) item,
          ];
          final shells = sessionStore
              .entityCounts(
                hostScope: sessionStore.activeHostScope,
                workspaceScope: sessionStore.scopedWorkspaceKey,
              )
              .shells;

          return HerdrTopSheet(
            alignment: HerdrTopSheetAlignment.start,
            maxWidth: 420,
            header: HerdrSectionHeader(
              title: 'AGENTS │ ${live.length} LIVE',
              variant: HerdrSectionHeaderVariant.sheetTitle,
              compact: isLandscape,
              onClose: () => Navigator.of(sheetCtx).pop(),
              closeSemanticLabel: 'Close agents',
            ),
            body: live.isEmpty
                ? const _EmptyBox('NO LIVE AGENTS')
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (blocked.isNotEmpty) ...[
                        HerdrSectionHeader(
                          title: 'BLOCKED (${blocked.length})',
                          compact: isLandscape,
                        ),
                        for (final item in blocked)
                          _buildAgentSheetRow(
                            sheetCtx,
                            item: item,
                            compact: isLandscape,
                            onTap: () =>
                                Navigator.of(sheetCtx)
                                    .pop(AgentsSheetOpenAgent(item)),
                          ),
                      ],
                      if (active.isNotEmpty) ...[
                        HerdrSectionHeader(
                          title: 'ACTIVE & IDLE (${active.length})',
                          compact: isLandscape,
                        ),
                        for (final item in active)
                          _buildAgentSheetRow(
                            sheetCtx,
                            item: item,
                            compact: isLandscape,
                            onTap: () =>
                                Navigator.of(sheetCtx)
                                    .pop(AgentsSheetOpenAgent(item)),
                          ),
                      ],
                    ],
                  ),
            footer: HerdrFooterBar(
              compact: isLandscape,
              actions: [
                HerdrSecondaryButton(
                  label: 'SHELLS ($shells)',
                  expanded: true,
                  onPressed: () =>
                      Navigator.of(sheetCtx).pop(const AgentsSheetViewShells()),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

Widget _buildAgentSheetRow(
  BuildContext sheetCtx, {
  required BlockedAgentItem item,
  required bool compact,
  required VoidCallback onTap,
}) {
  final name = PanePresentation.displayName(item.pane, item.agent, item.tab);
  final subtitle = agentSheetSubtitle(item);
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
    tone: toneForAgentStatus(item.pane.agentStatus),
    leadingGlyph: agentGlyphFor(item.pane, item.agent),
    name: name,
    chips: chips,
    subtitle: subtitle,
    monospaceSubtitle: true,
    compact: compact,
    semanticLabel:
        '$name, ${semanticStatusWord(item.pane.agentStatus)}, ${item.machine.name}, $subtitle',
    onTap: onTap,
  );
}

// -----------------------------------------------------------------------------
// NAV-TRIAGE
// -----------------------------------------------------------------------------

/// Action returned when `NAV-TRIAGE` pops.
sealed class BlockedTriageResult extends FeedSheetResult {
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

/// Footer **`MANAGE HOSTS`**.
final class BlockedTriageManageHosts extends BlockedTriageResult {
  const BlockedTriageManageHosts();
}

/// Shows `NAV-TRIAGE` (`/feed#triage`, or over `/machines`) hanging from the
/// open `!N` tab: live `NEEDS ATTENTION` blocked Agents, one `OFFLINE / STALE`
/// row per stale or offline host with a snapshot, the empty box
/// `NOTHING NEEDS ATTENTION`, pinned footer `MANAGE HOSTS` (`NAV.md` §4.2).
///
/// [headerBuilder] draws the opener screen's own header (`/machines`, the
/// Fullscreen terminal); omitted, the `/feed` header is drawn when a
/// [machineController] is given.
Future<FeedSheetResult?> showBlockedTriageSheet({
  required BuildContext context,
  required SessionStoreController sessionStore,
  MachineShellController? machineController,
  FeedHeaderBuilder? headerBuilder,
  bool resyncShortcut = true,
}) {
  return _showFeedSheet(
    context: context,
    sessionStore: sessionStore,
    machineController: machineController,
    alignment: HerdrTopSheetAlignment.end,
    maxWidth: 440,
    open: FeedHeaderCell.triage,
    headerBuilder: headerBuilder,
    resyncShortcut: resyncShortcut,
    builder: (sheetCtx) {
      return FeedReactiveScope(
        sessionStore: sessionStore,
        builder: (ctx) {
          final isLandscape = isHerdrLandscape(ctx);
          final liveBlocked = sessionStore.liveBlockedAgents;
          final staleHosts = sessionStore.staleHosts;
          final blockedCount = liveBlocked.length;

          return HerdrTopSheet(
            alignment: HerdrTopSheetAlignment.end,
            maxWidth: 440,
            dangerAccent: blockedCount > 0,
            header: HerdrSectionHeader(
              title: 'ATTENTION TRIAGE │ $blockedCount BLOCKED',
              tone: blockedCount > 0 ? HerdrTone.danger : HerdrTone.neutral,
              variant: HerdrSectionHeaderVariant.sheetTitle,
              compact: isLandscape,
              onClose: () => Navigator.of(sheetCtx).pop(),
              closeSemanticLabel: 'Close blocked triage',
            ),
            body: liveBlocked.isEmpty && staleHosts.isEmpty
                ? const _EmptyBox('NOTHING NEEDS ATTENTION')
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (liveBlocked.isNotEmpty) ...[
                        HerdrSectionHeader(
                          title: 'NEEDS ATTENTION ($blockedCount)',
                          compact: isLandscape,
                        ),
                        for (final item in liveBlocked)
                          _buildAgentSheetRow(
                            sheetCtx,
                            item: item,
                            compact: isLandscape,
                            onTap: () =>
                                Navigator.of(sheetCtx)
                                    .pop(BlockedTriageJump(item)),
                          ),
                      ],
                      if (staleHosts.isNotEmpty) ...[
                        HerdrSectionHeader(
                          title: 'OFFLINE / STALE (${staleHosts.length})',
                          compact: isLandscape,
                        ),
                        for (final host in staleHosts)
                          _buildTriageStaleRow(
                            sheetCtx,
                            host: host,
                            transportState: sessionStore.transportPool.stateFor(
                              host.machine.id,
                            ),
                            compact: isLandscape,
                          ),
                      ],
                    ],
                  ),
            footer: HerdrFooterBar(
              compact: isLandscape,
              actions: [
                HerdrSecondaryButton(
                  label: 'MANAGE HOSTS',
                  expanded: true,
                  onPressed: () =>
                      Navigator.of(sheetCtx)
                          .pop(const BlockedTriageManageHosts()),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

Widget _buildTriageStaleRow(
  BuildContext sheetCtx, {
  required OfflineHostItem host,
  required MachineTransportState transportState,
  required bool compact,
}) {
  final machine = host.machine;
  final since = host.sessionState.staleSince;
  final offline = since != null
      ? 'Offline (${formatUtcHourMinute(since)})'
      : 'Offline';
  final meta = transportState.phase == ConnectionPhase.reconnecting
      ? '$offline · reconnecting (attempt ${transportState.attempt})'
      : offline;
  return HerdrCliRow(
    tone: HerdrTone.neutral,
    compact: compact,
    leadingDot: true,
    leadingChips: const [HerdrChip(tone: HerdrTone.neutral, label: 'STALE')],
    title: machine.name,
    meta: meta,
    trailingTitleChips: [
      HerdrChip(tone: HerdrTone.neutral, label: 'HOST', value: machine.name),
    ],
    trailing: const HerdrRowChevron(),
    semanticLabel: '${machine.name}, offline, stale snapshot',
    onTap: () => Navigator.of(sheetCtx).pop(BlockedTriageViewStale(machine.id)),
  );
}
