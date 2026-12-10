/// Bottom agent switcher of the Fullscreen terminal (`NAV.md` §4.2).
library;

import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

/// Tier 1 (`40dp`) bar pinned at the bottom of a Fullscreen terminal: `chevron-left`
/// + previous name | **`AGENT i/N`** (**`SHELL i/N`**) | next name + `chevron-right`.
/// Grid `1fr auto 1fr`: the counter is centered, names (verbatim `TabInfo.label`)
/// are ellipsized, and the whole left / right half is the tap target. A half with
/// a `null` callback is inert (muted, no name): with `N == 1` both are.
class FeedAgentSwitcher extends StatelessWidget {
  const FeedAgentSwitcher({
    super.key,
    required this.label,
    required this.onCounter,
    this.previousName,
    this.nextName,
    this.onPrevious,
    this.onNext,
  });

  /// `AGENT 1/4` / `SHELL 2/4`.
  final String label;

  /// Opens the list the counter stands for (`NAV-AGENTS` / `FEED-SHELLS`).
  final VoidCallback onCounter;
  final String? previousName;
  final String? nextName;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final counterStyle = tokens.monoS.copyWith(
      color: tokens.fg,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.44,
      height: 1.0,
    );
    return Container(
      height: HerdrSizes.tier1,
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _SwitcherHalf(
              key: const ValueKey<String>('feed_agent_switcher_previous'),
              isPrevious: true,
              name: previousName,
              semanticLabel: 'Previous: ${previousName ?? ''}',
              onPressed: onPrevious,
            ),
          ),
          Semantics(
            button: true,
            label: '$label, open the list',
            onTap: onCounter,
            child: ExcludeSemantics(
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: const ValueKey<String>('feed_agent_switcher_counter'),
                  onTap: onCounter,
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: HerdrSpacing.space12,
                    ),
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(color: tokens.border),
                        right: BorderSide(color: tokens.border),
                      ),
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: counterStyle,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: _SwitcherHalf(
              key: const ValueKey<String>('feed_agent_switcher_next'),
              isPrevious: false,
              name: nextName,
              semanticLabel: 'Next: ${nextName ?? ''}',
              onPressed: onNext,
            ),
          ),
        ],
      ),
    );
  }
}

class _SwitcherHalf extends StatelessWidget {
  const _SwitcherHalf({
    super.key,
    required this.isPrevious,
    required this.name,
    required this.semanticLabel,
    required this.onPressed,
  });

  final bool isPrevious;
  final String? name;
  final String semanticLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final enabled = onPressed != null;
    final color = enabled ? tokens.fg : tokens.muted;
    final nameText = enabled && name != null
        ? Flexible(
            child: Text(
              name!,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: tokens.monoBody.copyWith(color: color, height: 1.25),
            ),
          )
        : null;
    final icon = HerdrIcon(
      isPrevious ? HerdrIconName.chevronLeft : HerdrIconName.chevronRight,
      tone: enabled ? HerdrIconTone.fg : HerdrIconTone.muted,
    );
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: HerdrSpacing.space12),
      child: Row(
        mainAxisAlignment: isPrevious
            ? MainAxisAlignment.start
            : MainAxisAlignment.end,
        children: [
          if (isPrevious) icon,
          if (isPrevious && nameText != null)
            const SizedBox(width: HerdrSpacing.space6),
          ?nameText,
          if (!isPrevious && nameText != null)
            const SizedBox(width: HerdrSpacing.space6),
          if (!isPrevious) icon,
        ],
      ),
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticLabel,
      onTap: onPressed,
      child: ExcludeSemantics(
        child: enabled
            ? Material(
                color: Colors.transparent,
                child: InkWell(onTap: onPressed, child: row),
              )
            : row,
      ),
    );
  }
}
