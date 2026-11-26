import 'package:material_ui/material_ui.dart';

import 'herdr_buttons.dart';
import 'herdr_feedback.dart';
import 'herdr_theme.dart';

/// Surface variant for [HerdrCard].
enum HerdrCardVariant { standard, muted }

/// Bordered `0px` CLI card container (`surface` or `surfaceElevated`) with
/// optional `>= 48x48dp` interactive tap support.
class HerdrCard extends StatelessWidget {
  const HerdrCard({
    super.key,
    required this.child,
    this.variant = HerdrCardVariant.standard,
    this.padding = const EdgeInsets.all(HerdrSpacing.space14),
    this.onTap,
  });

  final Widget child;
  final HerdrCardVariant variant;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final bgColor = variant == HerdrCardVariant.muted
        ? tokens.surfaceElevated
        : tokens.surface;
    final radius = BorderRadius.circular(tokens.radiusCard);

    final content = Padding(padding: padding, child: child);

    return Material(
      color: bgColor,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: tokens.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap == null
          ? content
          : InkWell(
              onTap: onTap,
              borderRadius: radius,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                child: content,
              ),
            ),
    );
  }
}

/// Expandable `0px` CLI section with a `>= 48x48dp` interactive header target.
class HerdrCollapsibleSection extends StatefulWidget {
  const HerdrCollapsibleSection({
    super.key,
    required this.title,
    required this.child,
    this.initiallyExpanded = false,
    this.onExpansionChanged,
  });

  final String title;
  final Widget child;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpansionChanged;

  @override
  State<HerdrCollapsibleSection> createState() =>
      _HerdrCollapsibleSectionState();
}

class _HerdrCollapsibleSectionState extends State<HerdrCollapsibleSection> {
  late bool _expanded = widget.initiallyExpanded;

  void _toggle() {
    setState(() {
      _expanded = !_expanded;
    });
    widget.onExpansionChanged?.call(_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final radius = BorderRadius.circular(tokens.radiusControl);

    return Material(
      color: tokens.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: tokens.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: _toggle,
            borderRadius: radius,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: HerdrSpacing.space12,
                  vertical: HerdrSpacing.space10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.title,
                        style: tokens.monoBody.copyWith(
                          color: _expanded ? tokens.fg : tokens.muted,
                          fontSize: 11.5,
                          height: 1.2,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      color: tokens.muted,
                      size: 20,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Visibility(
            visible: _expanded,
            maintainState: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                HerdrSpacing.space12,
                0,
                HerdrSpacing.space12,
                HerdrSpacing.space12,
              ),
              child: widget.child,
            ),
          ),
        ],
      ),
    );
  }
}

/// Fixed-height uppercase CLI section header (`32dp` Portrait/Tablet, `28dp`
/// Landscape) per `NAV.md` §4.1.
class HerdrSectionHeader extends StatelessWidget {
  const HerdrSectionHeader({
    super.key,
    required this.title,
    this.trailing,
    this.tone = HerdrTone.neutral,
    this.compact = false,
  });

  final String title;
  final Widget? trailing;
  final HerdrTone tone;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final titleColor = switch (tone) {
      HerdrTone.danger => tokens.danger,
      HerdrTone.warn => tokens.warn,
      HerdrTone.ok => tokens.ok,
      HerdrTone.accent => tokens.accent,
      HerdrTone.neutral => tokens.muted,
    };

    return Container(
      height: compact ? 28 : 32,
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space10),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.monoBody.copyWith(
                color: titleColor,
                fontSize: 10.5,
                height: 1.1,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.42,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: HerdrSpacing.space6),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Flat workspace group divider (`border-left: 0`, `minHeight: 44dp` standard,
/// fixed `32dp` Landscape) with optional `⋮` detail trigger per `NAV.md` §4.1.
class HerdrWorkspaceHeader extends StatelessWidget {
  const HerdrWorkspaceHeader({
    super.key,
    required this.title,
    required this.tone,
    this.subtitle,
    this.trailingChips = const <HerdrChip>[],
    this.onTap,
    this.onDetails,
    this.trailing,
    this.compact = false,
    this.semanticLabel,
  });

  final String title;
  final HerdrTone tone;
  final String? subtitle;
  final List<HerdrChip> trailingChips;
  final VoidCallback? onTap;
  final VoidCallback? onDetails;
  final Widget? trailing;
  final bool compact;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final dotColor = tokens.tonePalette(tone).foreground;
    final showSubtitle = !compact && subtitle != null && subtitle!.isNotEmpty;

    final mainContent = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? HerdrSpacing.space8 : HerdrSpacing.space10,
        vertical: compact ? 0 : HerdrSpacing.space4,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 18,
            child: Row(
              children: [
                Container(width: 6, height: 6, color: dotColor),
                const SizedBox(width: HerdrSpacing.space6),
                Flexible(
                  flex: 2,
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tokens.monoBody.copyWith(
                      color: tokens.fg,
                      fontSize: 11.5,
                      height: 18 / 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (trailingChips.isNotEmpty)
                  Flexible(
                    flex: 3,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final chip in trailingChips) ...[
                          const SizedBox(width: HerdrSpacing.space6),
                          Flexible(child: chip),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (showSubtitle) ...[
            const SizedBox(height: HerdrSpacing.space2),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tokens.monoBody.copyWith(
                color: tokens.muted,
                fontSize: 10.5,
                height: 1.2,
              ),
            ),
          ],
        ],
      ),
    );

    final Widget? effectiveTrailing =
        trailing ??
        (onDetails != null
            ? Padding(
                padding: EdgeInsets.only(
                  right: compact ? HerdrSpacing.space8 : HerdrSpacing.space10,
                ),
                child: HerdrInlineCliButton(
                  label: '⋮',
                  semanticLabel: 'Workspace details for $title',
                  minHeight: 22,
                  minWidth: 28,
                  padding: const EdgeInsets.symmetric(
                    horizontal: HerdrSpacing.space6,
                  ),
                  onPressed: onDetails,
                ),
              )
            : null);

    final mainWidget = semanticLabel == null
        ? mainContent
        : Semantics(
            container: true,
            button: onTap != null,
            label: semanticLabel,
            onTap: onTap,
            child: ExcludeSemantics(child: mainContent),
          );

    return Container(
      constraints: BoxConstraints(
        minHeight: compact ? 32 : 44,
        maxHeight: compact ? 32 : double.infinity,
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: onTap == null
                ? mainWidget
                : Material(
                    color: Colors.transparent,
                    child: InkWell(
                      excludeFromSemantics: semanticLabel != null,
                      onTap: onTap,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: compact ? 31 : 43,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: mainWidget,
                        ),
                      ),
                    ),
                  ),
          ),
          ?effectiveTrailing,
        ],
      ),
    );
  }
}

/// Uniform-height CLI Agent row (`50dp` standard / `44dp` Landscape) with
/// `3px` left status rail, flush `18dp` top track, `selBg@surface` selection,
/// and assistive [Semantics] status label per `NAV.md` §3 & §4.1.
class HerdrAgentRow extends StatelessWidget {
  const HerdrAgentRow({
    super.key,
    required this.tone,
    required this.name,
    this.chips = const <HerdrChip>[],
    this.subtitle,
    this.monospaceSubtitle = false,
    this.selected = false,
    this.trailing,
    this.showChevron = true,
    this.onTap,
    this.compact = false,
    this.semanticLabel,
  });

  final HerdrTone tone;
  final String name;
  final List<HerdrChip> chips;
  final String? subtitle;
  final bool monospaceSubtitle;
  final bool selected;
  final Widget? trailing;
  final bool showChevron;
  final VoidCallback? onTap;
  final bool compact;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final railColor = tokens.tonePalette(tone).border;
    final bgColor = selected ? tokens.selectedRowSurface : tokens.surface;
    final rowHeight = compact ? 44.0 : 50.0;
    final subtitleColor = selected ? tokens.fg : tokens.muted;

    final Widget? resolvedTrailing =
        trailing ??
        (showChevron
            ? Text(
                '▸',
                style: tokens.monoBody.copyWith(
                  color: tone == HerdrTone.danger
                      ? tokens.accent
                      : tokens.muted,
                  fontSize: 12,
                  height: 1.0,
                  fontWeight: FontWeight.w700,
                ),
              )
            : null);

    final mainColumn = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 18,
          child: Row(
            children: [
              Flexible(
                flex: 2,
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: HerdrTypography.uiFamily,
                    color: tokens.fg,
                    fontSize: 12.5,
                    height: 18 / 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (chips.isNotEmpty)
                Flexible(
                  flex: 3,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final chip in chips) ...[
                        const SizedBox(width: HerdrSpacing.space6),
                        Flexible(child: chip),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            subtitle!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: monospaceSubtitle
                ? tokens.monoBody.copyWith(
                    color: subtitleColor,
                    fontSize: 11,
                    height: 1.25,
                  )
                : TextStyle(
                    fontFamily: HerdrTypography.uiFamily,
                    color: subtitleColor,
                    fontSize: 11.5,
                    height: 1.25,
                  ),
          ),
        ],
      ],
    );

    final rowDecoration = BoxDecoration(
      border: Border(
        left: BorderSide(color: railColor, width: 3),
        right: selected
            ? BorderSide(color: tokens.accent, width: 2)
            : BorderSide.none,
        bottom: BorderSide(color: tokens.border),
      ),
    );

    final horizontalPad = compact ? HerdrSpacing.space8 : HerdrSpacing.space10;

    final mainSemantics = semanticLabel == null
        ? mainColumn
        : Semantics(
            container: true,
            button: onTap != null,
            selected: selected,
            label: semanticLabel,
            onTap: onTap,
            child: ExcludeSemantics(child: mainColumn),
          );

    final Widget content = Container(
      height: rowHeight,
      decoration: rowDecoration,
      padding: EdgeInsets.symmetric(horizontal: horizontalPad),
      child: Row(
        children: [
          Expanded(child: mainSemantics),
          if (resolvedTrailing != null) ...[
            const SizedBox(width: HerdrSpacing.space8),
            resolvedTrailing,
          ],
        ],
      ),
    );

    return Material(
      color: bgColor,
      child: onTap == null
          ? content
          : InkWell(
              excludeFromSemantics: semanticLabel != null,
              onTap: onTap,
              child: content,
            ),
    );
  }
}

/// Uniform CLI table row (`surface`, `1px` bottom border, `3px` left status
/// rail, leading/trailing chips, mono metadata, and trailing action slot).
class HerdrCliRow extends StatelessWidget {
  const HerdrCliRow({
    super.key,
    required this.tone,
    required this.title,
    this.leadingChips = const <HerdrChip>[],
    this.trailingTitleChips = const <HerdrChip>[],
    this.meta,
    this.subtitle,
    this.actions = const <Widget>[],
    this.trailing,
    this.selected = false,
    this.minHeight = 56,
    this.onTap,
    this.semanticLabel,
  });

  final HerdrTone tone;
  final String title;
  final List<HerdrChip> leadingChips;
  final List<HerdrChip> trailingTitleChips;
  final String? meta;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? trailing;
  final bool selected;
  final double minHeight;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final railColor = tokens.tonePalette(tone).border;
    final bgColor = selected ? tokens.selectedRowSurface : tokens.surface;

    final mainInfoColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (final chip in leadingChips) ...[
              chip,
              const SizedBox(width: HerdrSpacing.space6),
            ],
            Flexible(
              flex: 2,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: HerdrTypography.uiFamily,
                  color: tokens.fg,
                  fontSize: 12.5,
                  height: 18 / 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (trailingTitleChips.isNotEmpty)
              Flexible(
                flex: 3,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final chip in trailingTitleChips) ...[
                      const SizedBox(width: HerdrSpacing.space6),
                      Flexible(child: chip),
                    ],
                  ],
                ),
              ),
          ],
        ),
        if (meta != null && meta!.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            meta!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.monoBody.copyWith(
              color: tokens.muted,
              fontSize: 11,
              height: 1.25,
            ),
          ),
        ],
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            subtitle!,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: HerdrTypography.uiFamily,
              color: selected ? tokens.fg : tokens.muted,
              fontSize: 11.5,
              height: 1.25,
            ),
          ),
        ],
      ],
    );

    final rowContent = Container(
      constraints: BoxConstraints(minHeight: minHeight),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: railColor, width: 3),
          right: selected
              ? BorderSide(color: tokens.accent, width: 2)
              : BorderSide.none,
          bottom: BorderSide(color: tokens.border),
        ),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space10,
        vertical: HerdrSpacing.space8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: semanticLabel == null
                ? mainInfoColumn
                : Semantics(
                    container: true,
                    button: onTap != null,
                    selected: selected,
                    label: semanticLabel,
                    onTap: onTap,
                    child: ExcludeSemantics(child: mainInfoColumn),
                  ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(width: HerdrSpacing.space8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < actions.length; i++) ...[
                  if (i > 0) const SizedBox(width: HerdrSpacing.space6),
                  actions[i],
                ],
              ],
            ),
          ] else if (trailing != null) ...[
            const SizedBox(width: HerdrSpacing.space8),
            trailing!,
          ],
        ],
      ),
    );

    return Material(
      color: bgColor,
      child: onTap == null
          ? rowContent
          : InkWell(
              excludeFromSemantics: semanticLabel != null,
              onTap: onTap,
              child: rowContent,
            ),
    );
  }
}
