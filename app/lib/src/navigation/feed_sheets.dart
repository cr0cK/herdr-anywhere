/// The feed header and full-height workspace detail and triage sheets.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'feed_presentation.dart';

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
enum FeedHeaderCell { back, triage }

/// The feed title and back destination remain the same across list layouts.
class FeedTopBar extends StatelessWidget implements PreferredSizeWidget {
  const FeedTopBar({
    super.key,
    required this.sessionStore,
    required this.machineController,
    required this.onCell,
    this.open,
    this.compact = false,
  });

  final SessionStoreController sessionStore;
  final MachineShellController machineController;
  final ValueChanged<FeedHeaderCell> onCell;
  final FeedHeaderCell? open;
  final bool compact;

  @override
  Size get preferredSize =>
      Size.fromHeight(compact ? HerdrSizes.tier1Landscape : HerdrSizes.tier1);

  @override
  Widget build(BuildContext context) {
    final scope = sessionStore.activeHostScope;
    final host = scope == null
        ? 'ALL HOSTS'
        : machineController.machineById(scope)?.name ?? scope;
    final title = compact ? HerdrPaneTitle(label: host) : HerdrBarTitle(host);
    return HerdrTopBar(
      compact: compact,
      titleInset: compact ? HerdrSizes.barTitleInsetLandscape : null,
      title: scope == null
          ? title
          : ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: HerdrSizes.popoverMax,
              ),
              child: title,
            ),
      leading: [
        HerdrBackButton(
          compact: compact,
          onPressed: () => onCell(FeedHeaderCell.back),
        ),
      ],
      trailing: [
        if (machineController.isFeedAvailable)
          feedTriageCell(
            sessionStore,
            compact: compact,
            open: open,
            onCell: onCell,
          ),
      ],
    );
  }
}

Widget feedTriageCell(
  SessionStoreController store, {
  required bool compact,
  required FeedHeaderCell? open,
  required ValueChanged<FeedHeaderCell> onCell,
}) {
  final blocked = store.liveBlockedCount;
  return HerdrPopoverButton(
    label: '!$blocked',
    compact: compact,
    open: open == FeedHeaderCell.triage,
    tone: blocked > 0 ? HerdrTone.danger : null,
    showRightBorder: false,
    semanticLabel: 'Blocked triage, $blocked blocked',
    onPressed: () => onCell(FeedHeaderCell.triage),
  );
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
    this.allHosts = false,
    super.key,
  });

  final SessionStoreController sessionStore;
  final Widget child;

  /// The sheet body takes the focus; its header only forwards key events.
  final bool autofocus;
  final bool allHosts;

  @override
  Widget build(BuildContext context) {
    void resync() => unawaited(
      sessionStore
          .resyncScope(
            hostScope: allHosts ? null : sessionStore.activeHostScope,
          )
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
  // `/hosts/manage` (`NAV.md` §2.1).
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
                if (open == FeedHeaderCell.triage &&
                    controller != null &&
                    !controller.isFeedAvailable) {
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
Widget feedRefreshable({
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

/// Shows `NAV-TRIAGE` (`/feed#triage`, or over `/hosts/manage`) hanging from the
/// open `!N` tab: live `NEEDS ATTENTION` blocked Agents, one `OFFLINE / STALE`
/// row per stale or offline host with a snapshot, the empty box
/// `NOTHING NEEDS ATTENTION`, pinned footer `MANAGE HOSTS` (`NAV.md` §4.2).
///
/// [headerBuilder] draws the opener screen's own header (`/hosts/manage`, the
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
