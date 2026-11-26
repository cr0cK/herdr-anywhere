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
  });

  final String title;
  final HerdrTone? badgeTone;
  final String? badgeLabel;
  final Widget child;
  final List<Widget> actions;
  final bool dismissible;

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
    final isDanger = badgeTone == HerdrTone.danger;
    final topRuleColor = isDanger ? tokens.danger : tokens.accent;
    final topRuleWidth = isDanger ? 3.0 : 2.0;
    final maxDialogHeight = MediaQuery.sizeOf(context).height - 32;

    return PopScope(
      canPop: dismissible,
      child: Dialog(
        backgroundColor: tokens.surface,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(HerdrSpacing.space16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusModal),
          side: BorderSide(color: tokens.border),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: topRuleColor, width: topRuleWidth),
            ),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 420,
              maxHeight: maxDialogHeight > 0 ? maxDialogHeight : 420,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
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
                          child: HerdrStatusPill(
                            tone: badgeTone!,
                            label: badgeLabel!,
                          ),
                        ),
                        const SizedBox(height: HerdrSpacing.space8),
                      ],
                      Text(
                        title,
                        style: tokens.monoBody.copyWith(
                          color: tokens.fg,
                          fontSize: 15,
                          height: 1.25,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, thickness: 1, color: tokens.border),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(HerdrSpacing.space14),
                    child: child,
                  ),
                ),
                if (actions.isNotEmpty) ...[
                  Divider(height: 1, thickness: 1, color: tokens.border),
                  Padding(
                    padding: const EdgeInsets.all(HerdrSpacing.space14),
                    child: _DialogActionsGrid(actions: actions),
                  ),
                ],
              ],
            ),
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
    this.maxWidth = 620,
    this.maxHeightFactor,
  });

  final Widget header;
  final Widget body;
  final bool dangerAccent;
  final double maxWidth;
  final double? maxHeightFactor;

  static Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool isDismissible = true,
  }) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      isDismissible: isDismissible,
      enableDrag: isDismissible,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black54,
      shape: const RoundedRectangleBorder(),
      builder: builder,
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

    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth,
            maxHeight: size.height * resolvedMaxHeightFactor,
          ),
          child: Material(
            color: tokens.surface,
            shape: const RoundedRectangleBorder(),
            clipBehavior: Clip.antiAlias,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: topColor, width: topWidth),
                  left: BorderSide(color: tokens.border),
                  right: BorderSide(color: tokens.border),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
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
