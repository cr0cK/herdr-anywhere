import 'package:material_ui/material_ui.dart';

import 'herdr_icons.dart';
import 'herdr_theme.dart';

/// Root screen scaffold wired to [HerdrThemeTokens.bg] and [SafeArea].
class HerdrScaffold extends StatelessWidget {
  const HerdrScaffold({
    super.key,
    this.appBar,
    required this.body,
    this.floatingActionButton,
    this.bottomNavigationBar,
    this.backgroundColor,
    this.useSafeArea = true,
  });

  final PreferredSizeWidget? appBar;
  final Widget body;
  final Widget? floatingActionButton;
  final Widget? bottomNavigationBar;
  final Color? backgroundColor;
  final bool useSafeArea;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Scaffold(
      backgroundColor: backgroundColor ?? tokens.bg,
      appBar: appBar,
      body: useSafeArea ? SafeArea(top: appBar == null, child: body) : body,
      floatingActionButton: floatingActionButton,
      bottomNavigationBar: bottomNavigationBar,
    );
  }
}

/// Fixed CLI top bar (`40dp` Portrait/Tablet, `32dp` Landscape): pinned
/// [leading] cells (back first, then popover tabs), pinned [trailing] cells, and
/// an optional [title] centered on the bar's **full width** (not between the
/// cells), reserving `w-bar-title-inset` on both sides and ellipsizing inside
/// it. The title is no cell: it takes no pointer events (`NAV.md` §4.0 *Header &
/// chrome model*).
class HerdrTopBar extends StatelessWidget implements PreferredSizeWidget {
  const HerdrTopBar({
    super.key,
    this.leading = const <Widget>[],
    this.title,
    this.trailing = const <Widget>[],
    this.compact = false,
    this.titleInset,
  });

  final List<Widget> leading;

  /// Centered title ([HerdrBarTitle], [HerdrWorkspaceTitle],
  /// [HerdrTerminalTitle] or [HerdrPaneTitle]).
  final Widget? title;
  final List<Widget> trailing;
  final bool compact;

  /// Width reserved on both sides of [title]; defaults to `w-bar-title-inset`
  /// (`220` for a Landscape [HerdrPaneTitle]).
  final double? titleInset;

  double get _height => compact ? 32 : 40;

  @override
  Size get preferredSize => Size.fromHeight(_height);

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final clampedScaler = MediaQuery.textScalerOf(context)
        .clamp(minScaleFactor: 1.0, maxScaleFactor: 1.3);
    // A terminal title clears the cells actually laid out (back and `!N`):
    // `_CentredTitleLayout` measures them, `w-back-button` + 8 is its floor,
    // not the `w-bar-title-inset` of a plain title.
    final resolvedInset =
        titleInset ??
        (title is HerdrPaneTitle && compact
            ? HerdrSizes.barTitleInsetLandscape
            : title is HerdrTerminalTitle
            ? (compact
                      ? HerdrSizes.backButtonLandscape
                      : HerdrSizes.backButton) +
                  HerdrSpacing.space8
            : HerdrSizes.barTitleInset);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: SafeArea(
        bottom: false,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: clampedScaler),
          child: SizedBox(
            height: _height,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final trailingWidget = trailing.isEmpty
                    ? null
                    : DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border(
                            left: BorderSide(color: tokens.border),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: trailing,
                        ),
                      );
                final cells = Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: leading,
                    ),
                    ?trailingWidget,
                  ],
                );
                final Widget cellLayer = constraints.hasBoundedWidth
                    ? SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minWidth: constraints.maxWidth,
                          ),
                          child: cells,
                        ),
                      )
                    : cells;
                if (title == null) return cellLayer;
                final workspaceTitle = title is HerdrWorkspaceTitle;
                if (workspaceTitle ||
                    ((title is HerdrTerminalTitle || title is HerdrPaneTitle) &&
                        titleInset == null)) {
                  // The `!N` cell is wider than the back cell (`!123`, scaled
                  // text): reserve the widest side on both sides, so the title
                  // stays centred on the full width and never overlaps a cell.
                  return CustomMultiChildLayout(
                    delegate: _CentredTitleLayout(
                      minReserve: resolvedInset,
                      // A Landscape pane title keeps its two context chips:
                      // its 220dp reserve shrinks (never below the cells)
                      // to leave the title `400dp`.
                      minTitleWidth: title is HerdrPaneTitle && compact
                          ? 400
                          : null,
                      hasTrailing: trailingWidget != null,
                      workspaceTitle: workspaceTitle,
                    ),
                    children: [
                      LayoutId(
                        id: _TitleSlot.leading,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: leading,
                        ),
                      ),
                      if (trailingWidget != null)
                        LayoutId(
                          id: _TitleSlot.trailing,
                          child: trailingWidget,
                        ),
                      LayoutId(
                        id: _TitleSlot.title,
                        // Under `_minVisibleTitle` the title's fixed dot and
                        // glyph would overflow its slot: it is not shown.
                        child: workspaceTitle
                            ? IgnorePointer(child: title)
                            : LayoutBuilder(
                                builder: (context, box) =>
                                    box.maxWidth <
                                        _CentredTitleLayout.minVisibleTitle
                                    ? const SizedBox.shrink()
                                    : IgnorePointer(
                                        child: Center(child: title),
                                      ),
                              ),
                      ),
                    ],
                  );
                }
                final width = constraints.hasBoundedWidth
                    ? constraints.maxWidth
                    : 0.0;
                final inset = width > 0
                    ? resolvedInset.clamp(
                        0.0,
                        width / 2 - 24 < 0 ? 0.0 : width / 2 - 24,
                      )
                    : resolvedInset;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    cellLayer,
                    Positioned(
                      left: inset,
                      right: inset,
                      top: 0,
                      bottom: 0,
                      child: IgnorePointer(child: Center(child: title)),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

enum _TitleSlot { leading, trailing, title }

/// Lays the cells at the bar's edges and the title centred on the full width
/// between `max(widest cell, minReserve)` on both sides. When the cells leave
/// less than [minVisibleTitle] for that, the title takes the gap between them
/// (not centred, ellipsized) and disappears when the gap is narrower still;
/// unlike the plain-title layout there is no horizontal scroll, so cells wider
/// than the bar itself are the caller's overflow.
class _CentredTitleLayout extends MultiChildLayoutDelegate {
  _CentredTitleLayout({
    required this.minReserve,
    required this.hasTrailing,
    required this.workspaceTitle,
    this.minTitleWidth,
  });

  final double minReserve;
  final double? minTitleWidth;
  final bool hasTrailing;
  final bool workspaceTitle;

  @override
  void performLayout(Size size) {
    final loose = BoxConstraints.loose(Size(size.width, size.height));
    final tight = loose.tighten(height: size.height);
    final lead = layoutChild(_TitleSlot.leading, tight);
    positionChild(_TitleSlot.leading, Offset.zero);
    var trail = Size.zero;
    if (hasTrailing) {
      trail = layoutChild(_TitleSlot.trailing, tight);
      positionChild(_TitleSlot.trailing, Offset(size.width - trail.width, 0));
    }
    if (workspaceTitle) {
      final start = lead.width + HerdrSpacing.space8;
      final end = size.width - trail.width - HerdrSpacing.space8;
      final available = (end - start).clamp(0.0, size.width);
      final title = layoutChild(
        _TitleSlot.title,
        BoxConstraints(maxWidth: available, maxHeight: size.height),
      );
      final centered = (size.width - title.width) / 2;
      // Shift only as far as the side cells require to fit the measured title.
      positionChild(
        _TitleSlot.title,
        Offset(
          centered.clamp(start, start + (available - title.width)),
          (size.height - title.height) / 2,
        ),
      );
      return;
    }
    final widest = lead.width > trail.width ? lead.width : trail.width;
    final needed = widest + HerdrSpacing.space8;
    var base = minReserve;
    if (minTitleWidth != null) {
      final fit = (size.width - minTitleWidth!) / 2;
      if (fit < base) base = fit < 0 ? 0 : fit;
    }
    final reserve = needed > base ? needed : base;
    var left = reserve;
    var width = size.width - 2 * reserve;
    if (width < _minCentredTitle) {
      // The cells are too wide (scaled text, a future `⋮` cell) to centre the
      // title on the full width: it takes the gap between them and ellipsizes.
      left = lead.width + HerdrSpacing.space8;
      width = size.width - lead.width - trail.width - 2 * HerdrSpacing.space8;
    }
    layoutChild(
      _TitleSlot.title,
      BoxConstraints.tight(Size(width < 0 ? 0 : width, size.height)),
    );
    positionChild(_TitleSlot.title, Offset(left, 0));
  }

  /// Narrowest slot that shows the title (fixed dot, glyph and padding fit).
  static const double minVisibleTitle = 64;

  static const double _minCentredTitle = minVisibleTitle;

  @override
  bool shouldRelayout(_CentredTitleLayout old) =>
      old.minReserve != minReserve ||
      old.minTitleWidth != minTitleWidth ||
      old.workspaceTitle != workspaceTitle ||
      old.hasTrailing != hasTrailing;
}

/// Plain screen title of a top bar (`text-bar-title`: `font-size-m` bold mono
/// with `ls-bar-title`), one line, ellipsized.
class HerdrBarTitle extends StatelessWidget {
  const HerdrBarTitle(this.text, {super.key, this.tone = HerdrTone.neutral});

  final String text;

  /// [HerdrTone.neutral] uses `fg`; other tones tint the title.
  final HerdrTone tone;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final color = tone == HerdrTone.neutral
        ? tokens.fg
        : tokens.tonePalette(tone).foreground;
    final style = tokens.textBarTitle.copyWith(color: color, height: 1.5);
    return Semantics(
      header: true,
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        strutStyle: herdrStrut(style),
        style: style,
      ),
    );
  }
}

/// Two-line feed title with the scoped host above its workspace.
class HerdrWorkspaceTitle extends StatelessWidget {
  const HerdrWorkspaceTitle({
    super.key,
    required this.host,
    required this.workspace,
  });

  final String host;
  final String workspace;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final hostStyle = tokens.textAppbarSubtitle;
    final workspaceStyle = tokens.textBarTitle.copyWith(
      color: tokens.fg,
      height: 1,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Fit both line boxes in the compact bar at large accessibility sizes.
        final lineHeight =
            hostStyle.fontSize! * hostStyle.height! +
            workspaceStyle.fontSize! * workspaceStyle.height!;
        final scaleLimit = ((constraints.maxHeight - 1) / lineHeight).clamp(
          1.0,
          1.3,
        );
        final scaler = MediaQuery.textScalerOf(context)
            .clamp(maxScaleFactor: scaleLimit);
        Widget line(String value, TextStyle style) => Text(
          value,
          style: style,
          strutStyle: herdrStrut(style),
          textScaler: scaler,
          textAlign: TextAlign.center,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        );
        return Semantics(
          header: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [line(host, hostStyle), line(workspace, workspaceStyle)],
          ),
        );
      },
    );
  }
}

/// Centered title of a fullscreen terminal header: status dot (tone) + agent
/// glyph + name, with a one-line `host · workspace` [subtitle]; both ellipsized.
/// [balance] reserves the width of a leading back cell on the left, for a title
/// laid out between cells instead of on the bar's full width.
class HerdrTerminalTitle extends StatelessWidget {
  const HerdrTerminalTitle({
    super.key,
    required this.name,
    this.subtitle,
    this.tone = HerdrTone.neutral,
    this.glyph,
    this.balance = false,
  });

  final String name;
  final String? subtitle;
  final HerdrTone tone;
  final HerdrAgentGlyph? glyph;
  final bool balance;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final dotColor = tokens.tonePalette(tone).foreground;
    final nameStyle = tokens.textBarTitle.copyWith(height: 1.25);
    final subtitleStyle = tokens.textS.copyWith(
      color: tokens.muted,
      height: 1.25,
    );
    final backWidth = isHerdrLandscape(context)
        ? HerdrSizes.backButtonLandscape
        : HerdrSizes.backButton;
    final sub = subtitle;
    return Padding(
      padding: EdgeInsets.only(
        left: HerdrSpacing.space8 + (balance ? backWidth : 0),
        right: HerdrSpacing.space8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(width: 6, height: 6, color: dotColor),
              const SizedBox(width: HerdrSpacing.space6),
              if (glyph != null) ...[
                HerdrAgentIcon(glyph: glyph!, selected: true),
                const SizedBox(width: HerdrSpacing.space6),
              ],
              Flexible(
                child: Text(
                  name,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  strutStyle: herdrStrut(nameStyle),
                  style: nameStyle,
                ),
              ),
            ],
          ),
          if (sub != null && sub.isNotEmpty)
            Text(
              sub,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              strutStyle: herdrStrut(subtitleStyle),
              style: subtitleStyle,
            ),
        ],
      ),
    );
  }
}

/// Centered title of a pane screen (no cell): optional status dot, an optional
/// [leading] widget (the status chip), [label] (`1:api`, `[free]`; the only
/// part that ellipsizes) and a row of [chips] (the Landscape pane summary).
/// Reserves `w-bar-title-inset-landscape` (220) per side in a Landscape
/// [HerdrTopBar].
class HerdrPaneTitle extends StatelessWidget {
  const HerdrPaneTitle({
    super.key,
    required this.label,
    this.dotTone,
    this.leading,
    this.chips = const <Widget>[],
  });

  final String label;
  final HerdrTone? dotTone;
  final Widget? leading;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final style = tokens.textBarTitle.copyWith(height: 1.5);
    // The title is inert and cannot scroll: the dot, status and glyph keep
    // their size (`x-herdr-pane-title`); the label ellipsizes (capped at
    // 200dp) before the chips, which are dropped when even a short label no
    // longer fits next to them. Never an overflow, at any width.
    final lead = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dotTone != null) ...[
          Container(
            width: 6,
            height: 6,
            color: tokens.tonePalette(dotTone!).foreground,
          ),
          const SizedBox(width: 5),
        ],
        if (leading != null) ...[leading!, const SizedBox(width: 5)],
      ],
    );
    return ClipRect(
      child: CustomMultiChildLayout(
        delegate: _PaneTitleLayout(hasLabel: label.isNotEmpty),
        children: [
          LayoutId(
            id: _PaneSlot.lead,
            child: UnconstrainedBox(
              constrainedAxis: Axis.vertical,
              child: lead,
            ),
          ),
          if (label.isNotEmpty)
            LayoutId(
              id: _PaneSlot.label,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                strutStyle: herdrStrut(style),
                style: style,
              ),
            ),
          LayoutId(
            id: _PaneSlot.chips,
            child: UnconstrainedBox(
              constrainedAxis: Axis.vertical,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final chip in chips) ...[const SizedBox(width: 5), chip],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum _PaneSlot { lead, label, chips }

class _PaneTitleLayout extends MultiChildLayoutDelegate {
  _PaneTitleLayout({required this.hasLabel});

  final bool hasLabel;

  static const double _maxLabel = 200;
  static const double _minLabelWithChips = 24;

  @override
  Size getSize(BoxConstraints constraints) => Size(
    constraints.maxWidth.isFinite ? constraints.maxWidth : 0,
    constraints.hasBoundedHeight ? constraints.maxHeight : 24,
  );

  @override
  void performLayout(Size size) {
    final natural = BoxConstraints(
      maxWidth: double.infinity,
      minHeight: 0,
      maxHeight: size.height,
    );
    final lead = layoutChild(_PaneSlot.lead, natural);
    var chips = layoutChild(_PaneSlot.chips, natural);
    var showChips = true;
    var labelW = 0.0;
    if (hasLabel) {
      var room = size.width - lead.width - chips.width;
      if (room < _minLabelWithChips && chips.width > 0) {
        showChips = false;
        room = size.width - lead.width;
      }
      labelW = room.clamp(0.0, _maxLabel);
    }
    final label = hasLabel
        ? layoutChild(
            _PaneSlot.label,
            BoxConstraints(maxWidth: labelW, maxHeight: size.height),
          )
        : Size.zero;
    if (!showChips) chips = Size.zero;
    final total = lead.width + label.width + chips.width;
    var x = (size.width - total) / 2;
    if (x < 0) x = 0;
    double y(Size c) => (size.height - c.height) / 2;
    positionChild(_PaneSlot.lead, Offset(x, y(lead)));
    x += lead.width;
    if (hasLabel) {
      positionChild(_PaneSlot.label, Offset(x, y(label)));
      x += label.width;
    }
    // A dropped chip row is parked off-screen (clipped, inert).
    positionChild(
      _PaneSlot.chips,
      showChips ? Offset(x, y(chips)) : const Offset(-100000, 0),
    );
  }

  @override
  bool shouldRelayout(_PaneTitleLayout old) => old.hasLabel != hasLabel;
}

/// Compact telemetry / scope info strip (`32dp` Portrait/Tablet, `26dp` Landscape).
class HerdrTelemetryBar extends StatelessWidget {
  const HerdrTelemetryBar({
    super.key,
    required this.leading,
    this.trailing,
    this.compact = false,
    this.topBorder = false,
    this.bottomBorder = true,
    this.onTap,
    this.semanticLabel,
  });

  final Widget leading;
  final Widget? trailing;
  final bool compact;
  final bool topBorder;
  final bool bottomBorder;
  final VoidCallback? onTap;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final barBorder = Border(
      top: topBorder ? BorderSide(color: tokens.border) : BorderSide.none,
      bottom: bottomBorder ? BorderSide(color: tokens.border) : BorderSide.none,
    );
    final inner = Container(
      height: compact ? 26 : 32,
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space10),
      decoration: onTap == null
          ? BoxDecoration(color: tokens.surface, border: barBorder)
          : BoxDecoration(border: barBorder),
      child: DefaultTextStyle(
        style: tokens.monoS.copyWith(color: tokens.muted, height: 1.1),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: Row(
          children: [
            Expanded(child: leading),
            if (trailing != null) ...[
              const SizedBox(width: HerdrSpacing.space6),
              trailing!,
            ],
          ],
        ),
      ),
    );
    if (onTap == null) return inner;
    final interactive = Material(
      color: tokens.surface,
      child: InkWell(
        excludeFromSemantics: semanticLabel != null,
        onTap: onTap,
        child: inner,
      ),
    );
    if (semanticLabel == null) return interactive;
    return Semantics(
      button: true,
      enabled: true,
      label: semanticLabel,
      onTap: onTap,
      child: ExcludeSemantics(child: interactive),
    );
  }
}

/// Bottom peek / jump bar (`32dp` Portrait/Tablet, `26dp` Landscape) per
/// `NAV.md` §4.1–§4.3.
class HerdrPeekBar extends StatelessWidget {
  const HerdrPeekBar({
    super.key,
    required this.leading,
    this.trailing,
    this.onTap,
    this.compact = false,
  });

  final Widget leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final content = Container(
      height: compact ? 26 : 32,
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space10),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: tokens.border),
          bottom: BorderSide(color: tokens.border),
        ),
      ),
      child: DefaultTextStyle(
        style: tokens.monoS.copyWith(
          color: tokens.fg,
          height: 1.0,
          fontWeight: FontWeight.w600,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: Row(
          children: [
            Expanded(child: leading),
            if (trailing != null) ...[
              const SizedBox(width: HerdrSpacing.space8),
              trailing!,
            ],
          ],
        ),
      ),
    );

    return Material(
      color: tokens.surfaceElevated,
      child: onTap == null ? content : InkWell(onTap: onTap, child: content),
    );
  }
}
