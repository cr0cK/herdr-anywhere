import 'package:material_ui/material_ui.dart';

import 'herdr_feedback.dart';
import 'herdr_theme.dart';

/// Shared `0px` CLI modal dialog surface (`3px` top accent or danger rule)
/// with explicit [PopScope] dismissal control for TOFU, auth check, and
/// confirmation modals.
class HerdrModalDialog extends StatelessWidget {
  const HerdrModalDialog({
    super.key,
    required this.title,
    this.badgeTone,
    this.badgeLabel,
    required this.child,
    this.actions = const <Widget>[],
    this.dismissible = false,
    this.destructive = false,
  });

  final String title;
  final HerdrTone? badgeTone;
  final String? badgeLabel;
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
      builder: builder,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isDanger = destructive || badgeTone == HerdrTone.danger;
    final topRuleColor = isDanger ? tokens.danger : tokens.accent;
    final topRuleWidth = isDanger ? 3.0 : 2.0;
    final maxDialogHeight = MediaQuery.sizeOf(context).height - 32;

    final titleStyle = tokens.monoBody.copyWith(
      color: tokens.fg,
      fontSize: 15,
      height: 1.25,
      fontWeight: FontWeight.w700,
    );
    final textScaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.maybeOf(context) ?? TextDirection.ltr;

    double estimateChromeHeight(double dialogWidth) {
      final innerW = dialogWidth - HerdrSpacing.space14 * 2;
      final titlePainter = TextPainter(
        text: TextSpan(text: title, style: titleStyle),
        textDirection: dir,
        textScaler: textScaler,
      )..layout(maxWidth: innerW > 80 ? innerW : 80);
      final badgeH = (badgeTone != null && badgeLabel != null)
          ? textScaler.scale(14) + 14 + HerdrSpacing.space8
          : 0.0;
      final headerH =
          HerdrSpacing.space14 +
          HerdrSpacing.space10 +
          badgeH +
          titlePainter.height;
      final actionRows = actions.isEmpty ? 0 : (actions.length + 1) ~/ 2;
      // Scale estimated row height when text scale increases or narrow dialogs wrap labels.
      final scaledRow = textScaler.scale(42.0) + 12.0;
      final estRowH =
          (48.0 > scaledRow ? 48.0 : scaledRow) +
          (dialogWidth < 340 && actions.isNotEmpty
              ? textScaler.scale(16.0)
              : 0.0);
      final actionsH = actions.isEmpty
          ? 0.0
          : HerdrSpacing.space14 * 2 +
                actionRows * estRowH +
                (actionRows - 1) * HerdrSpacing.space8 +
                1.0;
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
        children: [
          if (badgeTone != null && badgeLabel != null) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: HerdrStatusPill(tone: badgeTone!, label: badgeLabel!),
            ),
            const SizedBox(height: HerdrSpacing.space8),
          ],
          Text(title, style: titleStyle),
        ],
      ),
    );

    const bodyPadding = EdgeInsets.all(HerdrSpacing.space14);
    final actionsBlock = actions.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.all(HerdrSpacing.space14),
            child: _DialogActionsGrid(actions: actions),
          );

    return PopScope(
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
        maxWidth ?? _HerdrBottomSheetMaxWidthScope.maybeOf(context) ?? 620;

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
