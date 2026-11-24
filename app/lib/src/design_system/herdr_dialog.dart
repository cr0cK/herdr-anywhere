import 'package:material_ui/material_ui.dart';

import 'herdr_feedback.dart';
import 'herdr_theme.dart';

/// Shared modal dialog surface (`radiusModal`) with explicit [PopScope]
/// dismissal control for TOFU, auth check, and confirmation modals.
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
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(HerdrSpacing.space16),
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
                  const SizedBox(height: HerdrSpacing.space10),
                ],
                Text(
                  title,
                  style: TextStyle(
                    color: tokens.fg,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: HerdrSpacing.space12),
                child,
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: HerdrSpacing.space16),
                  _DialogActionsGrid(actions: actions),
                ],
              ],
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
