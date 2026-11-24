import 'package:material_ui/material_ui.dart';

import 'herdr_theme.dart';

/// Surface variant for [HerdrCard].
enum HerdrCardVariant { standard, muted }

/// Bordered card container (`surface` or `surfaceElevated`) with optional
/// `>= 48x48dp` interactive tap support.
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

/// Expandable section with a `>= 48x48dp` interactive header target.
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
                        style: TextStyle(
                          color: _expanded ? tokens.fg : tokens.muted,
                          fontSize: 12.5,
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
