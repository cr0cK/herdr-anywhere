/// Adaptive stage header (`.acc-hdr`), inline accordion headers, the
/// `pane.read` 20-line preview with its meta line, the split rail and pane
/// column of the Landscape / Tablet layouts, and `.pane-swap-bar`
/// (`NAV.md` §4.2–§4.4).
library;

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/session/session.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'feed_presentation.dart';
import 'pane_preview_controller.dart';

/// NAV owns the chrome and the layout around an injected terminal body.
class FeedPaneTerminalChrome extends StatefulWidget {
  const FeedPaneTerminalChrome({
    super.key,
    required this.agent,
    required this.inline,
    required this.isHostLive,
    required this.isHostSyncing,
    required this.streamDegraded,
    required this.onRetryStream,
    required this.builder,
  });

  final ResolvedFeedAgent agent;
  final bool inline;
  final bool isHostLive;
  final bool isHostSyncing;
  final bool streamDegraded;
  final VoidCallback onRetryStream;
  final Widget Function(BuildContext, PaneTerminalReadStatus) builder;

  @override
  State<FeedPaneTerminalChrome> createState() => _FeedPaneTerminalChromeState();
}

class _FeedPaneTerminalChromeState extends State<FeedPaneTerminalChrome> {
  final _status = PaneTerminalReadStatus();

  @override
  Widget build(BuildContext context) {
    final meta = buildFeedTerminalMeta(
      widget.agent,
      isHostLive: widget.isHostLive,
      isHostSyncing: widget.isHostSyncing,
      showStatus: !widget.inline,
      streamDegraded: widget.streamDegraded,
      onRetryStream: widget.onRetryStream,
    );
    return ListenableBuilder(
      listenable: _status,
      child: widget.builder(context, _status),
      builder: (context, body) {
        final error = _status.error;
        final banner = error == null
            ? null
            : FeedPaneReadBanner(
                error: error,
                hasOutput: _status.hasOutput,
                isHostLive: widget.isHostLive,
                inline: widget.inline,
                onRetry: () => _status.retry?.call(),
              );
        if (!widget.inline) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              meta,
              ?banner,
              Expanded(child: body!),
            ],
          );
        }
        final tokens = context.herdrTheme;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: tokens.bg,
            border: Border(bottom: BorderSide(color: tokens.border)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ?banner,
              ConstrainedBox(
                constraints: const BoxConstraints(
                  maxHeight: HerdrSizes.inlinePreviewMax,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    meta,
                    Flexible(child: body!),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _status.dispose();
    super.dispose();
  }
}

/// Height variant for [FeedStageHeader] matching `NAV.md` §4.3.
enum FeedStageHeaderVariant {
  /// Landscape split (`32dp`, aligned with `32dp` Landscape `HerdrEntitySwitchBar`).
  landscapeSplit,

  /// Tablet master-detail (`40dp`, aligned with `40dp` Tablet `HerdrEntitySwitchBar`).
  tabletMasterDetail,

  /// Tablet dual-pane (`40dp`).
  tabletDual,
}

/// Agent icon of a retained tombstone (`null` for a Shell).
HerdrAgentGlyph? glyphForTombstone(ClosedPaneTombstone tombstone) {
  if (!tombstone.isAgent) return null;
  return switch (tombstone.agentKind) {
    AgentKind.claude => HerdrAgentGlyph.claude,
    AgentKind.codex => HerdrAgentGlyph.codex,
    AgentKind.agy => HerdrAgentGlyph.agy,
    AgentKind.generic || null => HerdrAgentGlyph.generic,
  };
}

/// `text-acc-name`: the verbatim title of a stage / accordion / tombstone
/// header (`font-size-m`, semibold, `fg`).
TextStyle _accName(HerdrThemeTokens tokens) => tokens.textM.copyWith(
  color: tokens.fg,
  height: 1.2,
  fontWeight: FontWeight.w600,
);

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
                    HerdrAgentIcon(glyph: glyph),
                    const SizedBox(width: HerdrSpacing.space6),
                  ],
                  Text(
                    agent.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _accName(tokens),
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

/// `40dp` `.acc-hdr` header of a Portrait inline accordion (`FEED-INLINE-OPEN`):
/// the whole header folds on tap; leading `.dot`, agent icon, verbatim title and
/// metadata chips, then the borderless accent `open-in-full` button (enters the
/// Fullscreen terminal) and the far-right `chevron-up` (`NAV.md` §4.2). The
/// Fullscreen terminal has no such header: it is the top bar (§4.1).
class FeedAccordionHeader extends StatelessWidget {
  const FeedAccordionHeader({
    super.key,
    required this.agent,
    this.onFold,
    this.onOpenFullscreen,
    this.streamState = const PaneStreamSlotState(),
    this.onRetryStream,
    this.headerActions = const <Widget>[],
  });

  final ResolvedFeedAgent agent;
  final VoidCallback? onFold;
  final VoidCallback? onOpenFullscreen;
  final PaneStreamSlotState streamState;
  final VoidCallback? onRetryStream;
  final List<Widget> headerActions;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final tone = toneForAgentStatus(agent.pane.agentStatus);
    final dotColor = tokens
        .tonePalette(agent.isStale ? HerdrTone.neutral : tone)
        .foreground;
    final glyph = agent.agentGlyph;
    final tokenChips = buildAgentRowChips(
      agent.pane,
      agent.agent,
      agent.isStale,
    );

    final content = Container(
      height: HerdrSizes.tier1,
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
                    HerdrAgentIcon(glyph: glyph),
                    const SizedBox(width: HerdrSpacing.space6),
                  ],
                  Text(
                    agent.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _accName(tokens),
                  ),
                  for (final chip in tokenChips) ...[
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
          for (final action in headerActions) ...[
            const SizedBox(width: HerdrSpacing.space4),
            action,
          ],
          if (onOpenFullscreen != null) ...[
            const SizedBox(width: HerdrSpacing.space4),
            Semantics(
              button: true,
              label: 'Open ${agent.displayName} fullscreen',
              onTap: onOpenFullscreen,
              child: ExcludeSemantics(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: onOpenFullscreen,
                    child: const SizedBox(
                      width: 32,
                      height: HerdrSizes.tier1,
                      child: Center(
                        child: HerdrIcon(
                          HerdrIconName.openInFull,
                          tone: HerdrIconTone.accent,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(width: HerdrSpacing.space4),
          const HerdrIcon(HerdrIconName.chevronUp, tone: HerdrIconTone.accent),
        ],
      ),
    );

    return Material(
      color: tokens.surface,
      child: onFold == null
          ? content
          : InkWell(
              excludeFromSemantics: true,
              onTap: onFold,
              child: Semantics(
                button: true,
                label: 'Fold ${agent.displayName}',
                onTap: onFold,
                child: content,
              ),
            ),
    );
  }
}

/// Where the `pane.read` state is written (`NAV.md` §4.2).
enum FeedPreviewStatusLine {
  /// A `pane.read · 20 lines · text` strip above the output.
  telemetry,

  /// No strip: the state ends the meta line (`· LIVE`, `· SYNCING…`, `· STALE`,
  /// `· STREAM DEGRADED`).
  meta,
}

/// Standalone `NAV` 20-line plain-text preview body (`pane.read`,
/// `NAV.md` §4.2, §4.4). The state of the read joins the meta line
/// ([statusLine] `meta`); while [streamDegraded] the meta line reads `STREAM
/// DEGRADED` and a tap on it calls [onRetryStream].
class FeedPanePreviewBody extends StatelessWidget {
  const FeedPanePreviewBody({
    super.key,
    required this.agent,
    required this.previewState,
    required this.isHostLive,
    required this.onRetry,
    this.isHostSyncing = false,
    this.isMultiOpen = false,
    this.statusLine = FeedPreviewStatusLine.meta,
    this.streamDegraded = false,
    this.onRetryStream,
  });

  final ResolvedFeedAgent agent;
  final PanePreviewSlotState previewState;
  final bool isHostLive;

  /// Connected host whose session is resyncing (`SYNCING…`, not `STALE`).
  final bool isHostSyncing;
  final VoidCallback onRetry;
  final bool isMultiOpen;
  final FeedPreviewStatusLine statusLine;
  final bool streamDegraded;
  final VoidCallback? onRetryStream;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final error = previewState.error;
    final errorBanner = error == null
        ? null
        : FeedPaneReadBanner(
            error: error,
            hasOutput: previewState.lastValidResult != null,
            isHostLive: isHostLive,
            inline: isMultiOpen,
            onRetry: onRetry,
          );
    final readResult = previewState.lastValidResult;
    final outputStyle = tokens.textTerminal.copyWith(color: tokens.fg);
    final dimStyle = tokens.textTerminal.copyWith(color: tokens.muted);
    final showStatus = !isMultiOpen && statusLine == FeedPreviewStatusLine.meta;

    final outputContent = Container(
      color: tokens.bg,
      width: double.infinity,
      // A banner above carries its own gutter: the output starts at its edge.
      padding: EdgeInsets.fromLTRB(
        HerdrSpacing.space10,
        errorBanner == null ? HerdrSpacing.space10 : 0,
        HerdrSpacing.space10,
        HerdrSpacing.space10,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          buildFeedTerminalMeta(
            agent,
            revision: readResult?.revision,
            isHostLive: isHostLive,
            isHostSyncing: isHostSyncing || previewState.isRefreshing,
            showStatus: showStatus,
            streamDegraded: streamDegraded,
            onRetryStream: onRetryStream,
            inset: false,
          ),
          const SizedBox(height: HerdrSpacing.space6),
          if (readResult != null)
            SelectableText(
              readResult.text.isEmpty ? '(empty output)' : readResult.text,
              style: outputStyle,
            )
          else if (previewState.isLoading)
            Text('Fetching 20-line preview (pane.read)…', style: dimStyle)
          else if (!isHostLive)
            Text(
              'Host offline — no cached output captured yet.',
              style: dimStyle,
            )
          else
            Text('No output captured yet.', style: dimStyle),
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
              constraints: const BoxConstraints(
                maxHeight: HerdrSizes.inlinePreviewMax,
              ),
              child: SingleChildScrollView(
                primary: false,
                child: outputContent,
              ),
            ),
          ],
        ),
      );
    }

    final telemetryBar = statusLine == FeedPreviewStatusLine.telemetry
        ? HerdrTelemetryBar(
            leading: const Text('pane.read · 20 lines · text'),
            trailing: Text(
              !isHostLive
                  ? 'STALE'
                  : (previewState.isRefreshing ? 'SYNCING…' : 'LIVE'),
              style: tokens.monoS.copyWith(
                color: !isHostLive ? tokens.warn : tokens.muted,
                height: 1.0,
                fontWeight: FontWeight.w600,
              ),
            ),
          )
        : null;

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
                children: [?telemetryBar, ?errorBanner, outputContent],
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ?telemetryBar,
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
}

TerminalMetaLine buildFeedTerminalMeta(
  ResolvedFeedAgent agent, {
  int? revision,
  required bool isHostLive,
  required bool isHostSyncing,
  required bool showStatus,
  required bool streamDegraded,
  VoidCallback? onRetryStream,
  bool inset = true,
}) {
  final rawDir = agent.pane.foregroundCwd ?? agent.pane.cwd;
  final compactDir = rawDir != null && rawDir.trim().isNotEmpty
      ? PanePresentation.compactPath(rawDir)
      : null;
  final metadata = PanePresentation.metadataTokens(agent.pane, agent.agent);
  final parts = [
    ?compactDir,
    for (final tok in metadata) '${tok.key.toLowerCase()}:${tok.value}',
    'rev:${revision ?? agent.pane.revision}',
  ];
  final status = switch ((
    showStatus,
    isHostLive,
    isHostSyncing,
    streamDegraded,
  )) {
    (false, _, _, _) => null,
    (true, false, false, _) => TerminalMetaStatus.stale,
    (true, false, true, _) => TerminalMetaStatus.syncing,
    (true, true, _, true) => TerminalMetaStatus.degraded,
    (true, true, true, false) => TerminalMetaStatus.syncing,
    _ => TerminalMetaStatus.live,
  };
  return TerminalMetaLine(
    metadata: parts.join(' · '),
    status: status,
    onRetryStream: onRetryStream,
    inset: inset,
  );
}

class FeedPaneReadBanner extends StatelessWidget {
  const FeedPaneReadBanner({
    super.key,
    required this.error,
    required this.hasOutput,
    required this.isHostLive,
    required this.inline,
    required this.onRetry,
  });

  final Object error;
  final bool hasOutput;
  final bool isHostLive;
  final bool inline;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final err = error;
    const retryCue = HerdrActionCue(
      label: 'RETRY',
      accent: true,
      icon: HerdrIconName.caretRight,
    );
    final inset = inline ? 8.0 : 12.0;
    if (err is PreviewParseError) {
      return HerdrBanner(
        inset: inset,
        tone: HerdrTone.danger,
        title: 'PREVIEW PARSE ERROR (FormatException)',
        message: hasOutput
            ? 'Last valid read preserved below. Channel 2 stream remains healthy.'
            : 'Malformed pane.read payload received. Channel 2 stream remains healthy.',
        onTap: isHostLive ? onRetry : null,
        trailing: isHostLive ? retryCue : null,
      );
    }

    final detail = switch (err) {
      HerdrRpcError(:final code, :final message) => '$code: $message',
      HerdrTransportError(:final message) => redactAuthCheckUrls(message),
      _ => '$err',
    };
    return HerdrBanner(
      inset: inset,
      tone: HerdrTone.warn,
      title: 'STALE · RETRY',
      message: hasOutput
          ? 'Preview refresh failed ($detail). Retaining last valid read below.'
          : 'Preview refresh failed ($detail).',
      onTap: isHostLive ? onRetry : null,
      trailing: isHostLive ? retryCue : null,
    );
  }
}

/// Header variant of [FeedTombstoneAccordion] (kit `header`).
enum FeedTombstoneHeader {
  /// A `40dp` `CLOSED` bar (agent icon, title) above the banner: the inline
  /// tombstone of a feed list.
  bar,

  /// No bar: the Fullscreen top bar already carries the name (`TERM-PANE-CLOSED`).
  none,
}

/// Inline / Fullscreen `TERM-PANE-CLOSED` card (`NAV.md` §2.5, §4.2): the
/// `PANE CLOSED ON HOST` banner (`12dp` inset) and a muted card with the
/// footer-less return copy. There is no return button: in Fullscreen the back
/// chevron is the way out; an inline tombstone (no back chevron over it) gets a
/// tappable `DISMISS` banner through [onDismiss].
class FeedTombstoneAccordion extends StatelessWidget {
  const FeedTombstoneAccordion({
    super.key,
    required this.tombstone,
    this.header = FeedTombstoneHeader.bar,
    this.onDismiss,
  });

  final ClosedPaneTombstone tombstone;
  final FeedTombstoneHeader header;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final glyph = glyphForTombstone(tombstone);
    final target = tombstone.isAgent ? 'Agents' : 'Shells';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (header == FeedTombstoneHeader.bar)
          Container(
            height: HerdrSizes.tier1,
            padding: const EdgeInsets.symmetric(
              horizontal: HerdrSpacing.space10,
            ),
            decoration: BoxDecoration(
              color: tokens.surfaceElevated,
              border: Border(bottom: BorderSide(color: tokens.border)),
            ),
            child: Row(
              children: [
                const HerdrChip(tone: HerdrTone.neutral, label: 'CLOSED'),
                const SizedBox(width: HerdrSpacing.space6),
                if (glyph != null) ...[
                  HerdrAgentIcon(glyph: glyph),
                  const SizedBox(width: HerdrSpacing.space6),
                ],
                Expanded(
                  child: Text(
                    tombstone.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _accName(tokens),
                  ),
                ),
              ],
            ),
          ),
        HerdrBanner(
          inset: 12,
          tone: HerdrTone.warn,
          title: 'PANE CLOSED ON HOST',
          message: 'Targeted pane stream closed cleanly. Input disabled.',
          semanticLabel: onDismiss == null
              ? null
              : 'Dismiss closed pane ${tombstone.displayName}',
          onTap: onDismiss,
          trailing: onDismiss == null
              ? null
              : const HerdrActionCue(label: 'DISMISS', accent: true),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            HerdrSpacing.space12,
            0,
            HerdrSpacing.space12,
            HerdrSpacing.space12,
          ),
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
                  'Return to the live $target list.',
                  style: tokens.textS.copyWith(color: tokens.muted),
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
              style: tokens.textTerminalMeta.copyWith(color: tokens.muted),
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
                    style: tokens.textM.copyWith(
                      color: tokens.muted,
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
    final glyph = glyphForTombstone(tombstone);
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
                HerdrAgentIcon(glyph: glyph),
                const SizedBox(width: HerdrSpacing.space6),
              ],
              Expanded(
                child: Text(
                  tombstone.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _accName(tokens),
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
            child: SingleChildScrollView(
              child: HerdrBanner(
                inset: 12,
                tone: HerdrTone.warn,
                title: 'PANE CLOSED ON HOST',
                message:
                    '${tombstone.displayName} (${tombstone.hostShortName}${tombstone.workspaceLabel != null ? ' · ${tombstone.workspaceLabel}' : ''}) exited or closed. Input disabled.',
                semanticLabel: 'Dismiss closed pane ${tombstone.displayName}',
                onTap: onFold,
                trailing: const HerdrActionCue(label: 'DISMISS', accent: true),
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
            style: tokens.monoS.copyWith(
              color: tokens.muted,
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
                    style: tokens.monoS.copyWith(
                      color: tokens.fg,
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

/// Which stage the rail sits beside (`250dp` Landscape, `340dp` Tablet).
enum FeedSplitViewport { landscape, tablet }

/// The fixed-width rail column of the Landscape split and the Tablet
/// master-detail (`LAND-FEED-SPLIT`, `TAB-MASTER-DETAIL`): the entity switch bar
/// over the scrolling workspace cards, `1px` rule on its end edge.
class FeedSplitRail extends StatelessWidget {
  const FeedSplitRail({
    super.key,
    required this.viewport,
    required this.children,
  });

  final FeedSplitViewport viewport;
  final List<Widget> children;

  /// `w-rail-landscape` / `w-rail-tablet`.
  static double widthFor(FeedSplitViewport viewport) =>
      viewport == FeedSplitViewport.landscape ? 250 : 340;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Container(
      width: widthFor(viewport),
      decoration: BoxDecoration(
        color: tokens.bg,
        border: Border(right: BorderSide(color: tokens.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

/// One stage column of a split (the stage beside the rail, or a half of
/// `TAB-DUAL-TERM`): header, terminal and dock stacked; [startRule] draws a
/// `1px` divider on its start edge (the right half of the dual panes).
class FeedPaneColumn extends StatelessWidget {
  const FeedPaneColumn({
    super.key,
    required this.children,
    this.startRule = false,
  });

  final List<Widget> children;
  final bool startRule;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Container(
      clipBehavior: Clip.hardEdge,
      decoration: BoxDecoration(
        color: tokens.bg,
        border: startRule
            ? Border(left: BorderSide(color: tokens.border))
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}
