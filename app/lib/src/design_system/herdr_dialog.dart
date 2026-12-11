import 'package:material_ui/material_ui.dart';

import 'chip_layout_metrics.dart';
import 'herdr_buttons.dart';
import 'herdr_motion.dart';
import 'herdr_theme.dart';

/// Shared `0px` CLI modal dialog surface (`3px` top accent or danger rule)
/// with explicit [PopScope] dismissal control for TOFU, auth check, and
/// confirmation modals. It carries **no status badge**: its top rule
/// ([destructive]) and title carry the status, and [semanticLabel] names the
/// status for assistive technology.
class HerdrModalDialog extends StatelessWidget {
  const HerdrModalDialog({
    super.key,
    required this.title,
    required this.child,
    this.actions = const <Widget>[],
    this.dismissible = false,
    this.destructive = false,
    this.semanticLabel,
  });

  final String title;
  final String? semanticLabel;
  final Widget child;
  final List<Widget> actions;
  final bool dismissible;
  final bool destructive;

  static Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool barrierDismissible = false,
  }) {
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      animationStyle: reduceMotionOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: builder,
    );
  }

  @override
  Widget build(BuildContext context) {
    assert(
      herdrPrimaryActionIsLast(actions),
      'HerdrModalDialog: the primary action must be the last button',
    );
    final tokens = context.herdrTheme;
    final isDanger = destructive;
    final topRuleColor = isDanger ? tokens.danger : tokens.accent;
    final topRuleWidth = isDanger ? 3.0 : 2.0;
    final maxDialogHeight = MediaQuery.sizeOf(context).height - 32;

    final rawTitleStyle = tokens.monoL.copyWith(
      color: tokens.fg,
      height: 1.25,
      fontWeight: FontWeight.w700,
    );
    final dialogBaseStyle =
        Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final textScaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.maybeOf(context) ?? TextDirection.ltr;
    final iconTheme = IconTheme.of(context);
    final resolvedIconSize = (iconTheme.applyTextScaling ?? false)
        ? textScaler.scale(HerdrSizes.iconS)
        : HerdrSizes.iconS;

    final isLandscape = isHerdrLandscape(context);
    final defaultBtnMinH = isLandscape ? 32.0 : 40.0;

    double estimateChromeHeight(double dialogWidth) {
      final innerW = dialogWidth - HerdrSpacing.space14 * 2;
      final safeInnerW = innerW > 80 ? innerW : 80.0;
      final titlePainter = TextPainter(
        text: TextSpan(
          text: title,
          style: dialogBaseStyle.merge(rawTitleStyle),
        ),
        textDirection: dir,
        textScaler: textScaler,
      )..layout(maxWidth: safeInnerW);
      final titleHeight = titlePainter.height;
      titlePainter.dispose();

      final headerH = HerdrSpacing.space14 + HerdrSpacing.space10 + titleHeight;

      var actionsH = 0.0;
      if (actions.isNotEmpty) {
        double actionHeight(Widget action, double colW) {
          final ({String label, bool compact, bool hasIcon})? meta =
              switch (action) {
                HerdrPrimaryButton(:final label, :final compact, :final icon) =>
                  (label: label, compact: compact, hasIcon: icon != null),
                HerdrSecondaryButton(
                  :final label,
                  :final compact,
                  :final icon,
                ) =>
                  (label: label, compact: compact, hasIcon: icon != null),
                HerdrDangerButton(:final label, :final compact, :final icon) =>
                  (label: label, compact: compact, hasIcon: icon != null),
                HerdrDangerOutlineButton(
                  :final label,
                  :final compact,
                  :final icon,
                ) =>
                  (label: label, compact: compact, hasIcon: icon != null),
                _ => null,
              };
          if (meta == null) {
            final fallback = textScaler.scale(defaultBtnMinH) * 2;
            return defaultBtnMinH > fallback ? defaultBtnMinH : fallback;
          }
          final effectiveCompact = meta.compact || isLandscape;
          final btnFloor = effectiveCompact ? 32.0 : defaultBtnMinH;
          final pad = herdrButtonPadding(compact: effectiveCompact);
          final iconReserve = meta.hasIcon
              ? (resolvedIconSize + HerdrSpacing.space6)
              : 0.0;
          final labelMaxW = colW - pad.horizontal - iconReserve;
          final btnStyle = herdrButtonTextStyle(
            tokens,
            compact: effectiveCompact,
          );
          final p = TextPainter(
            text: TextSpan(text: meta.label, style: btnStyle),
            textDirection: dir,
            textScaler: textScaler,
          )..layout(maxWidth: labelMaxW > 1 ? labelMaxW : 1);
          final contentH = meta.hasIcon && resolvedIconSize > p.height
              ? resolvedIconSize
              : p.height;
          final h = contentH + pad.vertical + 2.0;
          p.dispose();
          return btnFloor > h ? btnFloor : h;
        }

        final rowCount = (actions.length + 1) ~/ 2;
        var totalRowsH = 0.0;
        for (var i = 0; i < actions.length; i += 2) {
          final hasSecond = i + 1 < actions.length;
          final rowColW = hasSecond
              ? (safeInnerW - HerdrSpacing.space8) / 2
              : safeInnerW;
          final h1 = actionHeight(actions[i], rowColW);
          final h2 = hasSecond ? actionHeight(actions[i + 1], rowColW) : 0.0;
          totalRowsH += h1 > h2 ? h1 : h2;
        }
        actionsH =
            HerdrSpacing.space14 * 2 +
            totalRowsH +
            (rowCount - 1) * HerdrSpacing.space8 +
            1.0;
      }
      // Reserve >= 64dp for scrollable body before pinning header & actions.
      return topRuleWidth + headerH + 1.0 + actionsH + 64.0;
    }

    final headerWidget = Padding(
      padding: const EdgeInsets.fromLTRB(
        HerdrSpacing.space14,
        HerdrSpacing.space14,
        HerdrSpacing.space14,
        HerdrSpacing.space10,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [Text(title, style: rawTitleStyle)],
      ),
    );

    const bodyPadding = EdgeInsets.all(HerdrSpacing.space14);
    final actionsBlock = actions.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.all(HerdrSpacing.space14),
            child: _DialogActionsGrid(actions: actions),
          );

    final dialog = PopScope(
      canPop: dismissible,
      child: Dialog(
        backgroundColor: tokens.surface,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(HerdrSpacing.space16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusModal),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 420,
            maxHeight: maxDialogHeight > 0 ? maxDialogHeight : 420,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final dialogW = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 420.0;
              final useUnifiedScroll =
                  constraints.maxHeight < estimateChromeHeight(dialogW);
              final framedBody = DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(color: tokens.border),
                    right: BorderSide(color: tokens.border),
                    bottom: BorderSide(color: tokens.border),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (useUnifiedScroll)
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              headerWidget,
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: tokens.border,
                              ),
                              Padding(padding: bodyPadding, child: child),
                              if (actionsBlock != null) ...[
                                Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: tokens.border,
                                ),
                                actionsBlock,
                              ],
                            ],
                          ),
                        ),
                      )
                    else ...[
                      headerWidget,
                      Divider(height: 1, thickness: 1, color: tokens.border),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: bodyPadding,
                          child: child,
                        ),
                      ),
                      if (actionsBlock != null) ...[
                        Divider(height: 1, thickness: 1, color: tokens.border),
                        actionsBlock,
                      ],
                    ],
                  ],
                ),
              );

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(height: topRuleWidth, color: topRuleColor),
                  Flexible(child: framedBody),
                ],
              );
            },
          ),
        ),
      ),
    );
    if (semanticLabel == null) return dialog;
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: semanticLabel,
      child: dialog,
    );
  }
}

/// Shared `0px` CLI bottom sheet (`2px` top `accent` rule, or `3px` `danger`,
/// pinned header + scrollable body constrained for Landscape `844x390` safety)
/// per `NAV.md` §4.1.
class HerdrBottomSheet extends StatelessWidget {
  const HerdrBottomSheet({
    super.key,
    required this.header,
    required this.body,
    this.dangerAccent = false,
    this.maxWidth,
    this.maxHeightFactor,
  });

  final Widget header;
  final Widget body;
  final bool dangerAccent;

  /// Fallback max width when rendered standalone outside [HerdrBottomSheet.show].
  /// When opened via [HerdrBottomSheet.show], both route and sheet use the
  /// route's width cap.
  final double? maxWidth;
  final double? maxHeightFactor;

  static Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool isDismissible = true,
    double maxWidth = 620,
  }) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      isDismissible: isDismissible,
      enableDrag: isDismissible,
      sheetAnimationStyle: reduceMotionOf(context)
          ? AnimationStyle.noAnimation
          : null,
      constraints: BoxConstraints(maxWidth: maxWidth),
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black54,
      shape: const RoundedRectangleBorder(),
      builder: (ctx) => _HerdrBottomSheetMaxWidthScope(
        maxWidth: maxWidth,
        child: builder(ctx),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width >= 600 && size.height < 500;
    final resolvedMaxHeightFactor =
        maxHeightFactor ?? (isLandscape ? 0.92 : 0.85);
    final topColor = dangerAccent ? tokens.danger : tokens.accent;
    final topWidth = dangerAccent ? 3.0 : 2.0;
    final resolvedMaxWidth =
        _HerdrBottomSheetMaxWidthScope.maybeOf(context) ?? maxWidth ?? 620;

    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: resolvedMaxWidth,
            maxHeight: size.height * resolvedMaxHeightFactor,
          ),
          child: Material(
            color: tokens.surface,
            shape: const RoundedRectangleBorder(),
            clipBehavior: Clip.antiAlias,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: tokens.border),
                  right: BorderSide(color: tokens.border),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(height: topWidth, color: topColor),
                  header,
                  Flexible(child: SingleChildScrollView(child: body)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HerdrBottomSheetMaxWidthScope extends InheritedWidget {
  const _HerdrBottomSheetMaxWidthScope({
    required this.maxWidth,
    required super.child,
  });

  final double maxWidth;

  static double? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_HerdrBottomSheetMaxWidthScope>()
      ?.maxWidth;

  @override
  bool updateShouldNotify(_HerdrBottomSheetMaxWidthScope oldWidget) =>
      oldWidget.maxWidth != maxWidth;
}

/// Horizontal alignment on wide viewports (`>= 600dp`) for [HerdrTopSheet].
enum HerdrTopSheetAlignment { start, center, end }

/// Top-anchored `0px` CLI overlay sheet hanging from its open header tab
/// (`gap === 0` directly beneath `HerdrTopBar`) per `NAV.md` §4.1.
///
/// [fullHeight] (default) runs the sheet to the bottom of the screen: pinned
/// [header], scrolling [body], pinned [footer] (a `HerdrFooterBar`), no bottom
/// rule. The route ([show]) is a `showGeneralDialog` with a transparent,
/// **non**-dismissible barrier (a tap beside a width-limited sheet at `>= 600dp`
/// does nothing) that draws the screen's own top bar through `topBarBuilder`, so
/// its cells stay tappable above the barrier (a cell pops the sheet first, then
/// acts). `fullHeight: false` keeps the legacy content-height sheet with its
/// `2px` bottom `accent` / `danger` rule.
class HerdrTopSheet extends StatelessWidget {
  const HerdrTopSheet({
    super.key,
    required this.header,
    required this.body,
    this.footer,
    this.dangerAccent = false,
    this.alignment = HerdrTopSheetAlignment.center,
    this.maxWidth,
    this.fullHeight = true,
  });

  final Widget header;
  final Widget body;
  final Widget? footer;
  final bool dangerAccent;
  final HerdrTopSheetAlignment alignment;
  final double? maxWidth;
  final bool fullHeight;

  static ({
    bool isLandscape,
    bool isWide,
    double topOffset,
    double maxWidth,
    Alignment resolvedAlignment,
  })
  _resolveMetrics(
    BuildContext context, {
    required HerdrTopSheetAlignment alignment,
    double? maxWidth,
    double? topBarHeight,
  }) {
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.width >= 600 && size.height < 500;
    final resolvedTopBarHeight = topBarHeight ?? (isLandscape ? 32.0 : 40.0);
    final safeTop = MediaQuery.paddingOf(context).top;
    final topOffset = safeTop + resolvedTopBarHeight;
    final isWide = size.width >= 600;
    final resolvedMaxWidth =
        maxWidth ??
        (switch (alignment) {
          HerdrTopSheetAlignment.start => 420.0,
          HerdrTopSheetAlignment.center => 560.0,
          HerdrTopSheetAlignment.end => 440.0,
        });
    final resolvedAlignment = !isWide
        ? Alignment.topCenter
        : switch (alignment) {
            HerdrTopSheetAlignment.start => Alignment.topLeft,
            HerdrTopSheetAlignment.center => Alignment.topCenter,
            HerdrTopSheetAlignment.end => Alignment.topRight,
          };
    return (
      isLandscape: isLandscape,
      isWide: isWide,
      topOffset: topOffset,
      maxWidth: isWide ? resolvedMaxWidth : double.infinity,
      resolvedAlignment: resolvedAlignment,
    );
  }

  /// Opens a sheet route. [topBarBuilder] draws the opener screen's top bar
  /// (cells, open tab joined) above the barrier; [scrim] dims the area under the
  /// bar for a non-[fullHeight] sheet.
  static Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    WidgetBuilder? topBarBuilder,
    HerdrTopSheetAlignment alignment = HerdrTopSheetAlignment.center,
    double? maxWidth,
    double? topBarHeight,
    bool scrim = false,
  }) {
    final reduceMotion = reduceMotionOf(context);

    return showGeneralDialog<T>(
      context: context,
      barrierDismissible: false,
      barrierLabel: 'Sheet',
      barrierColor: Colors.transparent,
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 180),
      pageBuilder: (dialogCtx, _, _) => Builder(
        builder: (innerCtx) {
          final metrics = _resolveMetrics(
            innerCtx,
            alignment: alignment,
            maxWidth: maxWidth,
            topBarHeight: topBarHeight,
          );
          return _HerdrTopSheetScope(
            alignment: alignment,
            maxWidth: metrics.maxWidth,
            topOffset: metrics.topOffset,
            isWide: metrics.isWide,
            isLandscape: metrics.isLandscape,
            child: builder(innerCtx),
          );
        },
      ),
      transitionBuilder: (dialogCtx, animation, _, child) {
        final metrics = _resolveMetrics(
          dialogCtx,
          alignment: alignment,
          maxWidth: maxWidth,
          topBarHeight: topBarHeight,
        );
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        final slideAnimation = Tween<Offset>(
          begin: const Offset(0, -0.08),
          end: Offset.zero,
        ).animate(curved);

        return Stack(
          children: [
            if (scrim)
              Positioned(
                top: metrics.topOffset,
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: FadeTransition(
                    opacity: curved,
                    child: const ColoredBox(color: Color(0x8C000000)),
                  ),
                ),
              ),
            Positioned(
              top: metrics.topOffset,
              left: 0,
              right: 0,
              bottom: 0,
              child: Align(
                alignment: metrics.resolvedAlignment,
                child: SlideTransition(position: slideAnimation, child: child),
              ),
            ),
            if (topBarBuilder != null)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Material(
                  type: MaterialType.transparency,
                  child: topBarBuilder(dialogCtx),
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final size = MediaQuery.sizeOf(context);
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final scope = _HerdrTopSheetScope.maybeOf(context);
    final isLandscape =
        scope?.isLandscape ?? (size.width >= 600 && size.height < 500);
    final isWide = scope?.isWide ?? (size.width >= 600);
    final topOffset = scope?.topOffset ?? 0.0;
    final resolvedAlignment = scope?.alignment ?? alignment;
    final defaultWideWidth = switch (resolvedAlignment) {
      HerdrTopSheetAlignment.start => 420.0,
      HerdrTopSheetAlignment.center => 560.0,
      HerdrTopSheetAlignment.end => 440.0,
    };
    final resolvedMaxWidth =
        scope?.maxWidth ??
        (isWide ? (maxWidth ?? defaultWideWidth) : double.infinity);

    final availableHeight = (size.height - topOffset - viewInsetsBottom).clamp(
      0.0,
      size.height,
    );
    final maxHeight = fullHeight || isLandscape
        ? availableHeight
        : availableHeight * 0.92;
    final bottomRuleColor = dangerAccent ? tokens.danger : tokens.accent;

    final Border? sideBorders;
    if (!isWide) {
      sideBorders = null;
    } else {
      sideBorders = switch (resolvedAlignment) {
        HerdrTopSheetAlignment.start => Border(
          right: BorderSide(color: tokens.border),
        ),
        HerdrTopSheetAlignment.center => Border(
          left: BorderSide(color: tokens.border),
          right: BorderSide(color: tokens.border),
        ),
        HerdrTopSheetAlignment.end => Border(
          left: BorderSide(color: tokens.border),
        ),
      };
    }

    final Widget column = _TopSheetColumn(
      header: header,
      body: body,
      footer: footer,
      fullHeight: fullHeight,
      bottomRuleColor: bottomRuleColor,
    );

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: resolvedMaxWidth,
        maxHeight: maxHeight,
        minHeight: fullHeight ? maxHeight : 0,
      ),
      child: Material(
        color: tokens.surface,
        shape: const RoundedRectangleBorder(),
        clipBehavior: Clip.antiAlias,
        child: DecoratedBox(
          decoration: BoxDecoration(border: sideBorders),
          child: column,
        ),
      ),
    );
  }
}

class _HerdrTopSheetScope extends InheritedWidget {
  const _HerdrTopSheetScope({
    required this.alignment,
    required this.maxWidth,
    required this.topOffset,
    required this.isWide,
    required this.isLandscape,
    required super.child,
  });

  final HerdrTopSheetAlignment alignment;
  final double maxWidth;
  final double topOffset;
  final bool isWide;
  final bool isLandscape;

  static _HerdrTopSheetScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_HerdrTopSheetScope>();

  @override
  bool updateShouldNotify(_HerdrTopSheetScope oldWidget) =>
      oldWidget.alignment != alignment ||
      oldWidget.maxWidth != maxWidth ||
      oldWidget.topOffset != topOffset ||
      oldWidget.isWide != isWide ||
      oldWidget.isLandscape != isLandscape;
}

class _DialogActionsGrid extends StatelessWidget {
  const _DialogActionsGrid({required this.actions});

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < actions.length; i += 2) {
      final hasSecond = i + 1 < actions.length;
      if (i > 0) {
        rows.add(const SizedBox(height: HerdrSpacing.space8));
      }
      rows.add(
        Row(
          children: [
            Expanded(child: actions[i]),
            if (hasSecond) ...[
              const SizedBox(width: HerdrSpacing.space8),
              Expanded(child: actions[i + 1]),
            ],
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}

/// Header, scrolling body and footer of a [HerdrTopSheet]. The footer is
/// pinned at the bottom while header + footer + a minimal body fit the height
/// the layout gives it; in a window too short for that (a ~120dp desktop
/// window) it scrolls with the body so its actions stay reachable instead of
/// clipped. The choice is made DURING layout (a [LayoutBuilder] over the
/// header and footer heights the last layout measured), so a window that
/// shrinks under an open sheet never lays out an overflowing frame. The very
/// first layout has no measurement: it guesses from the height alone. The
/// body keeps its place in the tree on both sides of the switch.
class _TopSheetColumn extends StatefulWidget {
  const _TopSheetColumn({
    required this.header,
    required this.body,
    required this.footer,
    required this.fullHeight,
    required this.bottomRuleColor,
  });

  final Widget header;
  final Widget body;
  final Widget? footer;
  final bool fullHeight;
  final Color bottomRuleColor;

  @override
  State<_TopSheetColumn> createState() => _TopSheetColumnState();
}

class _TopSheetColumnState extends State<_TopSheetColumn> {
  static const double _minBody = 48;

  double? _headerHeight;
  double? _footerHeight;
  bool _lastScrollFooter = true;
  double _lastMaxHeight = 0;
  bool _rebuildScheduled = false;

  bool _scrollFooterFor(double maxHeight) {
    final header = _headerHeight;
    final footer = _footerHeight;
    if (widget.footer == null) return false;
    // Unmeasured (first layout): a roomy sheet starts pinned, a short one
    // scrolls; the measured heights decide from the next layout on.
    if (header == null || footer == null) return maxHeight < 240;
    final rule = widget.fullHeight ? 0 : 2;
    return header + footer + _minBody + rule > maxHeight;
  }

  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _footerKey = GlobalKey();

  /// Reads the laid-out header and footer heights once the frame is done; the
  /// next layout decides with them (a changed answer rebuilds once).
  void _measure() {
    _rebuildScheduled = false;
    if (!mounted) return;
    final header = _headerKey.currentContext?.size?.height;
    final footer = _footerKey.currentContext?.size?.height;
    if (header != null) _headerHeight = header;
    if (footer != null) _footerHeight = footer;
    if (_scrollFooterFor(_lastMaxHeight) != _lastScrollFooter) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scrollFooter = _scrollFooterFor(constraints.maxHeight);
        _lastScrollFooter = scrollFooter;
        _lastMaxHeight = constraints.maxHeight;
        if (!_rebuildScheduled) {
          _rebuildScheduled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
        }
        final footer = widget.footer == null
            ? null
            : KeyedSubtree(key: _footerKey, child: widget.footer!);
        final scroll = SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [widget.body, if (scrollFooter) ?footer],
          ),
        );
        final header = KeyedSubtree(key: _headerKey, child: widget.header);
        final pinned = scrollFooter ? null : footer;
        return widget.fullHeight
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  Expanded(child: scroll),
                  ?pinned,
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  Flexible(child: scroll),
                  ?pinned,
                  Container(height: 2, color: widget.bottomRuleColor),
                ],
              );
      },
    );
  }
}
