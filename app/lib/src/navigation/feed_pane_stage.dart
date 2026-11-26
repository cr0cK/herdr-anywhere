/// Adaptive stage header (`.acc-hdr`), placeholder stage body, dual-pane
/// split container, and `.pane-swap-bar` (`NAV.md` §4.3).
library;

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:material_ui/material_ui.dart';

import 'feed_presentation.dart';

/// Height variant for [FeedStageHeader] matching `NAV.md` §4.3.
enum FeedStageHeaderVariant {
  /// Landscape split (`32dp`, aligned with `32dp` Landscape `HerdrWorkspaceHeader`).
  landscapeSplit,

  /// Tablet master-detail (`44dp`, aligned with `44dp` Tablet `HerdrWorkspaceHeader`).
  tabletMasterDetail,

  /// Tablet dual-pane (`36dp`).
  tabletDual,
}

/// `.acc-hdr` terminal stage header owned by `FeedShellScreen` (`NAV.md` §4.3).
class FeedStageHeader extends StatelessWidget {
  const FeedStageHeader({
    super.key,
    required this.variant,
    required this.agent,
    required this.showHostChip,
    required this.showWorkspaceChip,
    this.headerActions = const <Widget>[],
    this.layoutControl,
  });

  final FeedStageHeaderVariant variant;
  final ResolvedFeedAgent agent;
  final bool showHostChip;
  final bool showWorkspaceChip;
  final List<Widget> headerActions;
  final Widget? layoutControl;

  double get _height => switch (variant) {
    FeedStageHeaderVariant.landscapeSplit => 32,
    FeedStageHeaderVariant.tabletMasterDetail => 44,
    FeedStageHeaderVariant.tabletDual => 36,
  };

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final status = agent.pane.agentStatus;
    final tone = toneForAgentStatus(status);
    final railColor = tone == HerdrTone.neutral
        ? tokens.accent
        : tokens.tonePalette(tone).border;

    final metadataChips = PanePresentation.metadataTokens(
      agent.pane,
      agent.agent,
    );

    final chips = <Widget>[
      if (agent.isStale)
        const HerdrChip(tone: HerdrTone.neutral, label: 'STALE'),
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
          value: agent.machine.name,
        ),
      if (showWorkspaceChip)
        HerdrChip(
          tone: HerdrTone.accent,
          label: 'WS',
          value: compactWorkspaceTabLabel(agent.workspace),
        ),
    ];

    return Container(
      height: _height,
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space8),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        border: Border(
          left: BorderSide(color: railColor, width: 3),
          bottom: BorderSide(color: tokens.border),
        ),
      ),
      child: Row(
        children: [
          HerdrChip(tone: tone, label: shortStatusLabel(status)),
          const SizedBox(width: HerdrSpacing.space6),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    agent.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: HerdrTypography.uiFamily,
                      color: tokens.fg,
                      fontSize: 12.5,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  for (final chip in chips) ...[
                    const SizedBox(width: HerdrSpacing.space6),
                    chip,
                  ],
                ],
              ),
            ),
          ),
          if (headerActions.isNotEmpty) ...[
            const SizedBox(width: HerdrSpacing.space6),
            for (var i = 0; i < headerActions.length; i++) ...[
              if (i > 0) const SizedBox(width: HerdrSpacing.space4),
              headerActions[i],
            ],
          ],
          if (layoutControl != null) ...[
            const SizedBox(width: HerdrSpacing.space6),
            layoutControl!,
          ],
        ],
      ),
    );
  }
}

/// Read-only placeholder body rendered in `NAV-P3` when `paneSlotBuilder == null`.
class FeedStagePlaceholderBody extends StatelessWidget {
  const FeedStagePlaceholderBody({super.key, required this.agent});

  final ResolvedFeedAgent agent;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final rawDir = agent.pane.foregroundCwd ?? agent.pane.cwd;
    final compactDir = rawDir != null && rawDir.trim().isNotEmpty
        ? PanePresentation.compactPath(rawDir)
        : null;
    final metaParts = <String>[
      agent.machine.name,
      '#${agent.workspace.number} ${agent.workspace.label}',
      ?compactDir,
      'rev:${agent.pane.revision}',
    ];

    return Container(
      color: tokens.bg,
      width: double.infinity,
      padding: const EdgeInsets.all(HerdrSpacing.space12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            metaParts.join(' │ '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.monoBody.copyWith(
              color: tokens.muted,
              fontSize: 11,
              height: 1.3,
            ),
          ),
          const SizedBox(height: HerdrSpacing.space10),
          Expanded(
            child: SingleChildScrollView(
              child: HerdrCard(
                variant: HerdrCardVariant.muted,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        HerdrChip(
                          tone: agent.isStale
                              ? HerdrTone.neutral
                              : HerdrTone.accent,
                          label: agent.isStale ? 'STALE' : 'STAGE',
                          value: shortStatusLabel(agent.pane.agentStatus),
                        ),
                        const SizedBox(width: HerdrSpacing.space8),
                        Expanded(
                          child: Text(
                            agent.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tokens.monoBody.copyWith(
                              color: tokens.fg,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: HerdrSpacing.space8),
                    Text(
                      agent.isStale
                          ? 'Host offline — cached session metadata displayed. Reconnect to resume live output.'
                          : 'Read-only stage slot ready. Live 20-line preview & targeted pane stream attach in NAV-P4.',
                      style: TextStyle(
                        fontFamily: HerdrTypography.uiFamily,
                        color: tokens.muted,
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Retained tombstone stage rendered when an open pane closes mid-read
/// (`TERM-PANE-CLOSED`, `NAV.md` §2.5, §4.2).
class FeedTombstoneStage extends StatelessWidget {
  const FeedTombstoneStage({
    super.key,
    required this.tombstone,
    required this.headerHeight,
    required this.onFold,
  });

  final ClosedPaneTombstone tombstone;
  final double headerHeight;
  final VoidCallback onFold;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: headerHeight,
          padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space8),
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            border: Border(
              left: BorderSide(color: tokens.danger, width: 3),
              bottom: BorderSide(color: tokens.border),
            ),
          ),
          child: Row(
            children: [
              const HerdrChip(tone: HerdrTone.danger, label: 'CLOSED'),
              const SizedBox(width: HerdrSpacing.space6),
              Expanded(
                child: Text(
                  tombstone.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: HerdrTypography.uiFamily,
                    color: tokens.fg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: HerdrSpacing.space6),
              HerdrChip(
                tone: HerdrTone.neutral,
                label: 'HOST',
                value: tombstone.hostShortName,
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            color: tokens.bg,
            padding: const EdgeInsets.all(HerdrSpacing.space12),
            child: SingleChildScrollView(
              child: HerdrBanner(
                tone: HerdrTone.warn,
                title: 'PANE CLOSED ON HOST',
                message:
                    '${tombstone.displayName} (${tombstone.hostShortName}${tombstone.workspaceLabel != null ? ' · ${tombstone.workspaceLabel}' : ''}) exited or closed. Input disabled.',
                actions: [
                  HerdrSecondaryButton(
                    label: 'FOLD & RETURN TO LIST',
                    compact: true,
                    onPressed: onFold,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Empty stage placeholder when 0 visible agents exist in Landscape/Tablet.
class FeedEmptyStage extends StatelessWidget {
  const FeedEmptyStage({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Container(
      color: tokens.bg,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(HerdrSpacing.space16),
      child: Text(
        'No active agents in scope',
        style: tokens.monoBody.copyWith(color: tokens.muted),
      ),
    );
  }
}

/// `30dp` bottom swap strip on Tablet `TAB-DUAL-TERM` (`NAV.md` §3, §4.3).
/// Uses status `.dot` + agent name only (without repeating `RUN`/`BLK` text).
class FeedDualSwapBar extends StatelessWidget {
  const FeedDualSwapBar({
    super.key,
    required this.candidates,
    required this.onSwapRightPane,
  });

  final List<ResolvedFeedAgent> candidates;
  final void Function(PaneKey key) onSwapRightPane;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space10),
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: Row(
        children: [
          Text(
            'SWAP RIGHT PANE (MAX 2):',
            style: tokens.monoBody.copyWith(
              color: tokens.muted,
              fontSize: 10.5,
              height: 1.0,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: HerdrSpacing.space8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < candidates.length; i++) ...[
                    if (i > 0) const SizedBox(width: HerdrSpacing.space6),
                    _SwapCandidateButton(
                      agent: candidates[i],
                      onPressed: () => onSwapRightPane(candidates[i].key),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SwapCandidateButton extends StatelessWidget {
  const _SwapCandidateButton({required this.agent, required this.onPressed});

  final ResolvedFeedAgent agent;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final dotColor = tokens
        .tonePalette(toneForAgentStatus(agent.pane.agentStatus))
        .foreground;

    return Material(
      color: tokens.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusControlCompact),
        side: BorderSide(color: tokens.borderStrong),
      ),
      child: InkWell(
        onTap: onPressed,
        child: Container(
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 6, height: 6, color: dotColor),
              const SizedBox(width: 5),
              Text(
                agent.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.monoBody.copyWith(
                  color: tokens.fg,
                  fontSize: 11,
                  height: 1.0,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
