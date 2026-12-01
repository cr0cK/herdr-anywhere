/// Adaptive stage header (`.acc-hdr`), Proposal D accordion headers,
/// standalone `pane.read` 20-line preview, dual-pane split container, and
/// `.pane-swap-bar` (`NAV.md` §4.2–§4.4).
library;

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'feed_presentation.dart';
import 'pane_preview_controller.dart';

/// Height variant for [FeedStageHeader] matching `NAV.md` §4.3.
enum FeedStageHeaderVariant {
  /// Landscape split (`32dp`, aligned with `32dp` Landscape `HerdrEntitySwitchBar`).
  landscapeSplit,

  /// Tablet master-detail (`40dp`, aligned with `40dp` Tablet `HerdrEntitySwitchBar`).
  tabletMasterDetail,

  /// Tablet dual-pane (`40dp`).
  tabletDual,
}

HerdrAgentGlyph? _glyphForTombstone(ClosedPaneTombstone tombstone) {
  if (!tombstone.isAgent) return null;
  return switch (tombstone.agentKind) {
    AgentKind.claude => HerdrAgentGlyph.claude,
    AgentKind.codex => HerdrAgentGlyph.codex,
    AgentKind.agy => HerdrAgentGlyph.agy,
    AgentKind.generic || null => HerdrAgentGlyph.generic,
  };
}

/// Compact tappable `STREAM DEGRADED` chip (`NAV.md` §4.4).
class FeedStreamDegradedChip extends StatelessWidget {
  const FeedStreamDegradedChip({super.key, this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Targeted pane stream degraded, tap to retry',
      child: InkWell(
        onTap: onTap,
        child: const HerdrChip(tone: HerdrTone.warn, label: 'STREAM DEGRADED'),
      ),
    );
  }
}

/// `.acc-hdr` terminal stage header owned by `FeedShellScreen` (`NAV.md` §4.3).
class FeedStageHeader extends StatelessWidget {
  const FeedStageHeader({
    super.key,
    required this.variant,
    required this.agent,
    required this.showHostChip,
    required this.showWorkspaceChip,
    this.streamState = const PaneStreamSlotState(),
    this.onRetryStream,
    this.headerActions = const <Widget>[],
    this.layoutControl,
  });

  final FeedStageHeaderVariant variant;
  final ResolvedFeedAgent agent;
  final bool showHostChip;
  final bool showWorkspaceChip;
  final PaneStreamSlotState streamState;
  final VoidCallback? onRetryStream;
  final List<Widget> headerActions;
  final Widget? layoutControl;

  double get _height => switch (variant) {
    FeedStageHeaderVariant.landscapeSplit => 32,
    FeedStageHeaderVariant.tabletMasterDetail => 40,
    FeedStageHeaderVariant.tabletDual => 40,
  };

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final status = agent.pane.agentStatus;
    final tone = toneForAgentStatus(status);

    final chips = buildStageMetadataChips(
      agent,
      showHostChip: showHostChip,
      showWorkspaceChip: showWorkspaceChip,
    );
    final glyph = agent.agentGlyph;

    return Container(
      height: _height,
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space8),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        border: Border(bottom: BorderSide(color: tokens.border)),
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
                  if (glyph != null) ...[
                    HerdrAgentIcon(glyph: glyph, size: 14),
                    const SizedBox(width: HerdrSpacing.space6),
                  ],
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
          if (streamState.isDegraded) ...[
            const SizedBox(width: HerdrSpacing.space6),
            FeedStreamDegradedChip(onTap: onRetryStream),
          ],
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

/// `40dp` `.acc-hdr` header for Portrait Vue 1 inline accordions (unified
/// tap-to-collapse header with leading `.dot`, borderless `⤢`, and right `▴`)
/// and Vue 2 Fullscreen single terminal (axis-locked 1-finger swipe prev/next
/// or drag-down exit, zero redundant `⤡`) per `NAV.md` §4.2.
class FeedAccordionHeader extends StatefulWidget {
  const FeedAccordionHeader({
    super.key,
    required this.agent,
    this.isFullscreen = false,
    this.onFold,
    this.onOpenFullscreen,
    this.onExitFullscreen,
    this.streamState = const PaneStreamSlotState(),
    this.onRetryStream,
    this.headerActions = const <Widget>[],
    this.onPrevious,
    this.onNext,
  });

  final ResolvedFeedAgent agent;
  final bool isFullscreen;
  final VoidCallback? onFold;
  final VoidCallback? onOpenFullscreen;
  final VoidCallback? onExitFullscreen;
  final PaneStreamSlotState streamState;
  final VoidCallback? onRetryStream;
  final List<Widget> headerActions;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  State<FeedAccordionHeader> createState() => _FeedAccordionHeaderState();
}

class _FeedAccordionHeaderState extends State<FeedAccordionHeader> {
  static const double _touchSlop = 18.0;
  static const double _swipeThreshold = 48.0;

  Offset _dragDelta = Offset.zero;
  Axis? _lockedAxis;
  bool _triggered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final agent = widget.agent;
    final status = agent.pane.agentStatus;
    final tone = toneForAgentStatus(status);
    final dotColor = tokens
        .tonePalette(agent.isStale ? HerdrTone.neutral : tone)
        .foreground;
    final glyph = agent.agentGlyph;
    final tokenChips = buildAgentRowChips(
      agent.pane,
      agent.agent,
      agent.isStale,
    );

    if (!widget.isFullscreen) {
      final inlineContent = Container(
        height: 40,
        padding: const EdgeInsets.only(
          left: HerdrSpacing.space14,
          right: HerdrSpacing.space12,
        ),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: tokens.border)),
        ),
        child: Row(
          children: [
            Container(width: 6, height: 6, color: dotColor),
            const SizedBox(width: HerdrSpacing.space6),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (glyph != null) ...[
                      HerdrAgentIcon(glyph: glyph, size: 14),
                      const SizedBox(width: HerdrSpacing.space6),
                    ],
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
                    for (final chip in tokenChips) ...[
                      const SizedBox(width: HerdrSpacing.space6),
                      chip,
                    ],
                  ],
                ),
              ),
            ),
            if (widget.streamState.isDegraded) ...[
              const SizedBox(width: HerdrSpacing.space6),
              FeedStreamDegradedChip(onTap: widget.onRetryStream),
            ],
            for (final action in widget.headerActions) ...[
              const SizedBox(width: HerdrSpacing.space4),
              action,
            ],
            if (widget.onOpenFullscreen != null) ...[
              const SizedBox(width: HerdrSpacing.space4),
              Semantics(
                button: true,
                label: 'Open ${agent.displayName} fullscreen',
                onTap: widget.onOpenFullscreen,
                child: ExcludeSemantics(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: widget.onOpenFullscreen,
                      child: SizedBox(
                        width: 32,
                        height: 40,
                        child: Center(
                          child: Text(
                            '⤢',
                            style: tokens.monoBody.copyWith(
                              color: tokens.accent,
                              fontSize: 15,
                              height: 1.0,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(width: HerdrSpacing.space4),
            SizedBox(
              width: 14,
              child: Text(
                '▴',
                textAlign: TextAlign.center,
                style: tokens.monoBody.copyWith(
                  color: tokens.accent,
                  fontSize: 13,
                  height: 1.0,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      );

      return Material(
        color: tokens.surface,
        child: widget.onFold == null
            ? inlineContent
            : InkWell(
                excludeFromSemantics: true,
                onTap: widget.onFold,
                child: Semantics(
                  button: true,
                  label: 'Fold ${agent.displayName}',
                  onTap: widget.onFold,
                  child: inlineContent,
                ),
              ),
      );
    }

    final content = Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space10),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        children: [
          HerdrChip(tone: tone, label: shortStatusLabel(status)),
          const SizedBox(width: HerdrSpacing.space6),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (glyph != null) ...[
                    HerdrAgentIcon(glyph: glyph, size: 14),
                    const SizedBox(width: HerdrSpacing.space6),
                  ],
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
                  for (final chip in tokenChips) ...[
                    const SizedBox(width: HerdrSpacing.space6),
                    chip,
                  ],
                ],
              ),
            ),
          ),
          if (widget.streamState.isDegraded) ...[
            const SizedBox(width: HerdrSpacing.space6),
            FeedStreamDegradedChip(onTap: widget.onRetryStream),
          ],
          for (final action in widget.headerActions) ...[
            const SizedBox(width: HerdrSpacing.space4),
            action,
          ],
        ],
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) {
        _dragDelta = Offset.zero;
        _lockedAxis = null;
        _triggered = false;
      },
      onPanUpdate: (details) {
        if (_triggered) return;
        _dragDelta += details.delta;
        _lockedAxis ??=
            (_dragDelta.dx.abs() >= _touchSlop ||
                _dragDelta.dy.abs() >= _touchSlop)
            ? (_dragDelta.dx.abs() >= _dragDelta.dy.abs()
                  ? Axis.horizontal
                  : Axis.vertical)
            : null;
        if (_lockedAxis == Axis.vertical && _dragDelta.dy >= _swipeThreshold) {
          _triggered = true;
          widget.onExitFullscreen?.call();
        } else if (_lockedAxis == Axis.horizontal &&
            _dragDelta.dx.abs() >= _swipeThreshold) {
          _triggered = true;
          if (_dragDelta.dx < 0) {
            widget.onNext?.call();
          } else {
            widget.onPrevious?.call();
          }
        }
      },
      onPanEnd: (_) {
        _dragDelta = Offset.zero;
        _lockedAxis = null;
        _triggered = false;
      },
      onPanCancel: () {
        _dragDelta = Offset.zero;
        _lockedAxis = null;
        _triggered = false;
      },
      child: content,
    );
  }
}

/// Compact Vue 2 Fullscreen position/gesture bar (`32dp` Portrait, `26dp`
/// Landscape) directly beneath `.acc-hdr` with full-height hairline-divided
/// `48×32dp` (`48×26dp`) `‹` / `›` buttons per `NAV.md` §4.0 & §4.2.
class FeedFullscreenSwipeBar extends StatelessWidget {
  const FeedFullscreenSwipeBar({
    super.key,
    required this.hostShortName,
    required this.workspaceNumber,
    required this.workspaceLabel,
    required this.currentIndex,
    required this.totalCount,
    this.compact = false,
    this.onPrevious,
    this.onNext,
  });

  final String hostShortName;
  final int workspaceNumber;
  final String workspaceLabel;
  final int currentIndex;
  final int totalCount;
  final bool compact;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final barHeight = compact ? 26.0 : 32.0;
    final idxText = totalCount > 0 ? '${currentIndex + 1}/$totalCount' : '0/0';
    final wsText = '#$workspaceNumber $workspaceLabel';

    return Container(
      height: barHeight,
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SwipeArrowButton(
            label: '‹',
            height: barHeight,
            isLeading: true,
            semanticLabel: 'Previous session',
            onPressed: onPrevious,
          ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: HerdrSpacing.space8,
                ),
                child: Text.rich(
                  TextSpan(
                    style: tokens.monoBody.copyWith(
                      color: tokens.muted,
                      fontSize: 10.5,
                      height: 1.0,
                    ),
                    children: [
                      TextSpan(text: '$hostShortName · $wsText · '),
                      TextSpan(
                        text: idxText,
                        style: TextStyle(
                          color: tokens.fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const TextSpan(text: ' · ⇄ 2-finger swipe'),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          _SwipeArrowButton(
            label: '›',
            height: barHeight,
            isLeading: false,
            semanticLabel: 'Next session',
            onPressed: onNext,
          ),
        ],
      ),
    );
  }
}

class _SwipeArrowButton extends StatelessWidget {
  const _SwipeArrowButton({
    required this.label,
    required this.height,
    required this.isLeading,
    required this.semanticLabel,
    required this.onPressed,
  });

  final String label;
  final double height;
  final bool isLeading;
  final String semanticLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final box = Container(
      width: 48,
      height: height,
      decoration: BoxDecoration(
        border: Border(
          right: isLeading ? BorderSide(color: tokens.border) : BorderSide.none,
          left: !isLeading ? BorderSide(color: tokens.border) : BorderSide.none,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        style: tokens.monoBody.copyWith(
          color: onPressed == null ? tokens.muted : tokens.fg,
          fontSize: 14,
          height: 1.0,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    return Semantics(
      button: onPressed != null,
      enabled: onPressed != null,
      label: semanticLabel,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: Material(
          color: tokens.surface,
          child: onPressed == null
              ? box
              : InkWell(onTap: onPressed, child: box),
        ),
      ),
    );
  }
}

/// Standalone `NAV` 20-line plain-text preview body (`pane.read`,
/// `NAV.md` §4.2, §4.4).
class FeedPanePreviewBody extends StatelessWidget {
  const FeedPanePreviewBody({
    super.key,
    required this.agent,
    required this.previewState,
    required this.isHostLive,
    required this.onRetry,
    this.isMultiOpen = false,
  });

  final ResolvedFeedAgent agent;
  final PanePreviewSlotState previewState;
  final bool isHostLive;
  final VoidCallback onRetry;
  final bool isMultiOpen;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final rawDir = agent.pane.foregroundCwd ?? agent.pane.cwd;
    final compactDir = rawDir != null && rawDir.trim().isNotEmpty
        ? PanePresentation.compactPath(rawDir)
        : null;
    final metadataTokens = PanePresentation.metadataTokens(
      agent.pane,
      agent.agent,
    );
    final metaParts = <String>[
      ?compactDir,
      for (final tok in metadataTokens) '${tok.key.toLowerCase()}:${tok.value}',
      'rev:${previewState.lastValidResult?.revision ?? agent.pane.revision}',
    ];

    final errorBanner = _buildErrorBanner();
    final readResult = previewState.lastValidResult;

    final outputContent = Container(
      color: tokens.bg,
      width: double.infinity,
      padding: const EdgeInsets.all(HerdrSpacing.space10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (metaParts.isNotEmpty) ...[
            Text(
              metaParts.join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.monoBody.copyWith(
                color: tokens.muted,
                fontSize: 11,
                height: 1.35,
              ),
            ),
            const SizedBox(height: HerdrSpacing.space6),
          ],
          if (readResult != null)
            SelectableText(
              readResult.text.isEmpty ? '(empty output)' : readResult.text,
              style: tokens.monoBody.copyWith(
                color: tokens.fg,
                fontSize: 11.5,
                height: 1.4,
              ),
            )
          else if (previewState.isLoading)
            Text(
              'Fetching 20-line preview (pane.read)…',
              style: tokens.monoBody.copyWith(
                color: tokens.muted,
                fontSize: 11.5,
                height: 1.4,
              ),
            )
          else if (!isHostLive)
            Text(
              'Host offline — no cached output captured yet.',
              style: tokens.monoBody.copyWith(
                color: tokens.muted,
                fontSize: 11.5,
                height: 1.4,
              ),
            )
          else
            Text(
              'No output captured yet.',
              style: tokens.monoBody.copyWith(
                color: tokens.muted,
                fontSize: 11.5,
                height: 1.4,
              ),
            ),
        ],
      ),
    );

    if (isMultiOpen) {
      return Container(
        decoration: BoxDecoration(
          color: tokens.bg,
          border: Border(bottom: BorderSide(color: tokens.border)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ?errorBanner,
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: SingleChildScrollView(
                primary: false,
                child: outputContent,
              ),
            ),
          ],
        ),
      );
    }

    final telemetryBar = HerdrTelemetryBar(
      leading: const Text('pane.read · 20 lines · text'),
      trailing: Text(
        !isHostLive
            ? 'STALE'
            : (previewState.isRefreshing ? 'SYNCING…' : 'LIVE'),
        style: tokens.monoBody.copyWith(
          color: !isHostLive ? tokens.warn : tokens.muted,
          fontSize: 10.5,
          height: 1.0,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    return Container(
      color: tokens.bg,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxHeight < 72) {
            return SingleChildScrollView(
              primary: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [telemetryBar, ?errorBanner, outputContent],
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              telemetryBar,
              ?errorBanner,
              Expanded(
                child: SingleChildScrollView(
                  primary: false,
                  child: outputContent,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget? _buildErrorBanner() {
    final err = previewState.error;
    if (err == null) return null;
    if (err is PreviewParseError) {
      return HerdrBanner(
        tone: HerdrTone.danger,
        title: 'PREVIEW PARSE ERROR (FormatException)',
        message: previewState.lastValidResult != null
            ? 'Last valid read preserved below. Channel 2 stream remains healthy.'
            : 'Malformed pane.read payload received. Channel 2 stream remains healthy.',
        onTap: isHostLive ? onRetry : null,
        trailing: isHostLive
            ? const HerdrActionCue(label: 'RETRY ›', accent: true)
            : null,
      );
    }

    final detail = switch (err) {
      HerdrRpcError(:final code, :final message) => '$code: $message',
      HerdrTransportError(:final message) => redactAuthCheckUrls(message),
      _ => '$err',
    };
    return HerdrBanner(
      tone: HerdrTone.warn,
      title: 'STALE · RETRY',
      message: previewState.lastValidResult != null
          ? 'Preview refresh failed ($detail). Retaining last valid read below.'
          : 'Preview refresh failed ($detail).',
      onTap: isHostLive ? onRetry : null,
      trailing: isHostLive
          ? const HerdrActionCue(label: 'RETRY ›', accent: true)
          : null,
    );
  }
}

/// Inline / fullscreen `TERM-PANE-CLOSED` card (`NAV.md` §2.5, §4.2).
class FeedTombstoneAccordion extends StatelessWidget {
  const FeedTombstoneAccordion({
    super.key,
    required this.tombstone,
    required this.onReturn,
    this.isFullscreen = false,
    this.onExitFullscreen,
  });

  final ClosedPaneTombstone tombstone;
  final VoidCallback onReturn;
  final bool isFullscreen;
  final VoidCallback? onExitFullscreen;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final glyph = _glyphForTombstone(tombstone);
    final returnLabel = tombstone.isAgent
        ? 'RETURN TO AGENTS'
        : 'RETURN TO SHELLS';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space10),
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            border: Border(bottom: BorderSide(color: tokens.border)),
          ),
          child: Row(
            children: [
              const HerdrChip(tone: HerdrTone.neutral, label: 'CLOSED'),
              const SizedBox(width: HerdrSpacing.space6),
              if (glyph != null) ...[
                HerdrAgentIcon(glyph: glyph, size: 14),
                const SizedBox(width: HerdrSpacing.space6),
              ],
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
            ],
          ),
        ),
        const HerdrBanner(
          tone: HerdrTone.warn,
          title: 'PANE CLOSED ON HOST',
          message: 'Targeted pane stream closed cleanly. Input disabled.',
        ),
        Padding(
          padding: const EdgeInsets.all(HerdrSpacing.space12),
          child: HerdrCard(
            variant: HerdrCardVariant.muted,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${tombstone.displayName} exited and closed',
                  style: tokens.monoBody.copyWith(
                    color: tokens.fg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: HerdrSpacing.space6),
                Text(
                  'Return to ${tombstone.isAgent ? 'Agents' : 'Shells'} to inspect active sessions.',
                  style: TextStyle(
                    fontFamily: HerdrTypography.uiFamily,
                    color: tokens.muted,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: HerdrSpacing.space10),
                HerdrPrimaryButton(
                  label: returnLabel,
                  compact: true,
                  onPressed: onReturn,
                ),
              ],
            ),
          ),
        ),
      ],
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
      height: double.infinity,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(HerdrSpacing.space12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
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
            HerdrCard(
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
          ],
        ),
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
    final glyph = _glyphForTombstone(tombstone);
    final returnLabel = tombstone.isAgent
        ? 'RETURN TO AGENTS'
        : 'RETURN TO SHELLS';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: headerHeight,
          padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space8),
          decoration: BoxDecoration(
            color: tokens.surfaceElevated,
            border: Border(bottom: BorderSide(color: tokens.border)),
          ),
          child: Row(
            children: [
              const HerdrChip(tone: HerdrTone.neutral, label: 'CLOSED'),
              const SizedBox(width: HerdrSpacing.space6),
              if (glyph != null) ...[
                HerdrAgentIcon(glyph: glyph, size: 14),
                const SizedBox(width: HerdrSpacing.space6),
              ],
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
                    label: returnLabel,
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

/// Empty stage placeholder when 0 visible items exist in Landscape/Tablet.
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
        'No active sessions in scope',
        style: tokens.monoBody.copyWith(color: tokens.muted),
      ),
    );
  }
}

/// `32dp` (`26dp` Landscape) bottom swap strip on Tablet `TAB-DUAL-TERM` (`NAV.md` §3, §4.3).
/// Uses status `.dot` + verbatim displayName only (without repeating `RUN`/`BLK`
/// text), appending `<host> · #<ws>` in [Semantics] when duplicate titles appear.
class FeedDualSwapBar extends StatelessWidget {
  const FeedDualSwapBar({
    super.key,
    required this.candidates,
    required this.onSwapRightPane,
    this.compact,
  });

  final List<ResolvedFeedAgent> candidates;
  final void Function(PaneKey key) onSwapRightPane;
  final bool? compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isCompact = compact ?? isHerdrLandscape(context);
    final titleCounts = <String, int>{};
    for (final c in candidates) {
      titleCounts[c.displayName] = (titleCounts[c.displayName] ?? 0) + 1;
    }

    return Container(
      height: isCompact ? 26 : 32,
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
                      isDuplicateTitle:
                          (titleCounts[candidates[i].displayName] ?? 0) > 1,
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
  const _SwapCandidateButton({
    required this.agent,
    required this.isDuplicateTitle,
    required this.onPressed,
  });

  final ResolvedFeedAgent agent;
  final bool isDuplicateTitle;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final dotColor = tokens
        .tonePalette(toneForAgentStatus(agent.pane.agentStatus))
        .foreground;
    final semantic = isDuplicateTitle
        ? '${agent.displayName}, ${agent.machine.name} · #${agent.workspace.number}'
        : agent.displayName;

    return Semantics(
      button: true,
      label: semantic,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: Material(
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
        ),
      ),
    );
  }
}
