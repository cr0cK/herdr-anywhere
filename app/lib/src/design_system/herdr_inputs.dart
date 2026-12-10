import 'package:material_ui/material_ui.dart';

import 'herdr_feedback.dart';
import 'herdr_icons.dart';
import 'herdr_theme.dart';

/// Labeled `0px` CLI form field with token-styled border, read-only variant, and
/// error text (`40dp` Portrait/Tablet, `32dp` Landscape single-line).
///
/// The `readOnly` variant (`surfaceElevated` fill, `border` stroke, `muted`
/// text, no opacity) is the only cue of a read-only field: it never carries a
/// trailing tag.
class HerdrTextField extends StatefulWidget {
  const HerdrTextField({
    super.key,
    required this.label,
    this.controller,
    this.initialValue,
    this.hintText,
    this.errorText,
    this.readOnly = false,
    this.enabled = true,
    this.onChanged,
    this.autofocus = false,
    this.keyboardType,
    this.textInputAction,
    this.minLines,
    this.maxLines = 1,
    this.obscureText = false,
    this.allowVisibilityToggle = false,
    this.sensitive = false,
    this.required = false,
    this.trailingTag,
    this.compact,
    this.autovalidateMode,
    this.validator,
  }) : assert(!allowVisibilityToggle || maxLines == 1),
       assert(minLines == null || minLines <= maxLines),
       assert(trailingTag == null || !readOnly);

  final String label;
  final TextEditingController? controller;
  final String? initialValue;
  final String? hintText;
  final String? errorText;
  final bool readOnly;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final bool autofocus;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final int? minLines;
  final int maxLines;
  final bool obscureText;
  final bool allowVisibilityToggle;
  final bool sensitive;
  final bool required;

  /// A short hint beside the label (`MAX 64 KiB`). Never on a read-only field.
  final String? trailingTag;
  final bool? compact;
  final AutovalidateMode? autovalidateMode;
  final FormFieldValidator<String>? validator;

  @override
  State<HerdrTextField> createState() => _HerdrTextFieldState();
}

class _HerdrTextFieldState extends State<HerdrTextField> {
  bool _visible = false;

  @override
  void didUpdateWidget(covariant HerdrTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.allowVisibilityToggle != widget.allowVisibilityToggle) {
      _visible = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isCompact = widget.compact ?? isHerdrLandscape(context);
    final singleLineHeight = isCompact ? 32.0 : 40.0;
    final isSingleLine =
        widget.maxLines == 1 &&
        (widget.minLines == null || widget.minLines == 1);
    final toggle = widget.allowVisibilityToggle;
    final sensitive = widget.sensitive || toggle || widget.obscureText;
    final errorText = widget.errorText;
    final readOnly = widget.readOnly;
    final radius = BorderRadius.circular(tokens.radiusControl);
    final standardBorder = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(
        color: readOnly ? tokens.border : tokens.borderStrong,
      ),
    );
    final errorBorder = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: tokens.danger),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(
        color: errorText != null
            ? tokens.danger
            : (readOnly ? tokens.borderStrong : tokens.accent),
        width: readOnly ? 1.0 : 1.5,
      ),
    );

    final labelStyle = tokens.monoS.copyWith(
      color: tokens.muted,
      height: 1.2,
      fontWeight: FontWeight.w600,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Row(
            children: [
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: labelStyle,
                      ),
                    ),
                    if (widget.required)
                      Text(
                        ' *',
                        style: labelStyle.copyWith(color: tokens.accent),
                      ),
                  ],
                ),
              ),
              if (widget.trailingTag != null) ...[
                const SizedBox(width: HerdrSpacing.space6),
                Text(
                  widget.trailingTag!,
                  style: tokens.monoS.copyWith(
                    color: tokens.muted,
                    height: 1.0,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: HerdrSpacing.space6),
        Semantics(
          label: widget.label,
          child: TextFormField(
            controller: widget.controller,
            initialValue: widget.initialValue,
            readOnly: readOnly,
            enabled: widget.enabled,
            onChanged: widget.onChanged,
            autofocus: widget.autofocus,
            keyboardType: widget.keyboardType,
            textInputAction: widget.textInputAction,
            minLines: widget.minLines,
            maxLines: widget.maxLines,
            obscureText: toggle ? !_visible : widget.obscureText,
            autocorrect: !sensitive,
            enableSuggestions: !sensitive,
            enableIMEPersonalizedLearning: !sensitive,
            autovalidateMode: widget.autovalidateMode,
            validator: widget.validator,
            style: tokens.monoM.copyWith(
              color: readOnly ? tokens.muted : tokens.fg,
              height: 1.3,
            ),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: readOnly ? tokens.surfaceElevated : tokens.surface,
              hintText: widget.hintText,
              hintStyle: tokens.monoM.copyWith(
                color: tokens.muted,
                height: 1.3,
              ),
              errorText: errorText,
              errorStyle: tokens.textS.copyWith(
                color: tokens.danger,
                fontWeight: FontWeight.w500,
              ),
              errorMaxLines: 3,
              contentPadding: isSingleLine
                  ? EdgeInsets.symmetric(
                      horizontal: HerdrSpacing.space10,
                      vertical: isCompact ? 6 : 9,
                    )
                  : const EdgeInsets.symmetric(
                      horizontal: HerdrSpacing.space10,
                      vertical: HerdrSpacing.space10,
                    ),
              constraints: isSingleLine
                  ? BoxConstraints(minHeight: singleLineHeight)
                  : null,
              suffixIconConstraints: toggle
                  ? BoxConstraints(
                      minWidth: 48,
                      minHeight: singleLineHeight,
                      maxHeight: singleLineHeight,
                    )
                  : null,
              suffixIcon: toggle
                  ? TextButton(
                      onPressed: widget.enabled
                          ? () => setState(() => _visible = !_visible)
                          : null,
                      style: TextButton.styleFrom(
                        foregroundColor: tokens.accent,
                        textStyle: tokens.monoBody,
                        minimumSize: Size(48, singleLineHeight),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: const RoundedRectangleBorder(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: HerdrSpacing.space8,
                        ),
                        visualDensity: VisualDensity.standard,
                      ),
                      child: Text(_visible ? 'HIDE' : 'SHOW'),
                    )
                  : null,
              enabledBorder: errorText != null ? errorBorder : standardBorder,
              disabledBorder: standardBorder,
              focusedBorder: focusedBorder,
              errorBorder: errorBorder,
              focusedErrorBorder: errorBorder,
            ),
          ),
        ),
      ],
    );
  }
}

/// Read-only `0px` CLI field summary row (`40dp` Portrait/Tablet, `32dp` Landscape)
/// with an optional status badge (e.g. `Saved in Keychain/Keystore`); never a
/// field tag.
class HerdrReadOnlyBadge extends StatelessWidget {
  const HerdrReadOnlyBadge({
    super.key,
    required this.label,
    this.fieldLabel,
    this.badgeText,
    this.badgeTone = HerdrTone.neutral,
    this.compact,
  });

  final String label;
  final String? fieldLabel;
  final String? badgeText;
  final HerdrTone badgeTone;
  final bool? compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isCompact = compact ?? isHerdrLandscape(context);
    final box = Container(
      width: double.infinity,
      constraints: BoxConstraints(minHeight: isCompact ? 32 : 40),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusControl),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space10,
        vertical: isCompact ? 6 : 9,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: tokens.monoM.copyWith(color: tokens.muted, height: 1.3),
            ),
          ),
          if (badgeText != null) ...[
            const SizedBox(width: HerdrSpacing.space8),
            HerdrStatusPill(tone: badgeTone, label: badgeText!),
          ],
        ],
      ),
    );

    if (fieldLabel == null) return box;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        HerdrFieldLabel(fieldLabel!),
        const SizedBox(height: HerdrSpacing.space6),
        box,
      ],
    );
  }
}

/// Label above a field-like block (`x-text variant="label"`): one line,
/// muted, ellipsized.
class HerdrFieldLabel extends StatelessWidget {
  const HerdrFieldLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: tokens.monoS.copyWith(
        color: tokens.muted,
        height: 1.2,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

/// Labeled `0px` CLI binary toggle switch (`48dp` Portrait/Tablet, `40dp` Landscape)
/// rendering a sharp square thumb + `ON`/`OFF` track with zero rounded pills.
class HerdrSwitch extends StatelessWidget {
  const HerdrSwitch({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.compact,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool? compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final isCompact = compact ?? isHerdrLandscape(context);
    final minHeight = isCompact ? 40.0 : 48.0;
    final enabled = onChanged != null;

    final trackThumb = Container(
      width: 18,
      height: 18,
      color: value ? tokens.accent : tokens.muted,
    );
    final trackStateLabel = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Text(
        value ? 'ON' : 'OFF',
        textScaler: TextScaler.noScaling,
        style: tokens.monoS.copyWith(
          color: value ? tokens.accent : tokens.muted,
          height: 1.0,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    final switchTrack = ExcludeSemantics(
      child: Container(
        width: 64,
        height: 24,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: value
              ? Color.alphaBlend(tokens.accBg, tokens.surfaceElevated)
              : tokens.surfaceElevated,
          border: Border.all(
            color: value ? tokens.accent : tokens.borderStrong,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: value
              ? [trackStateLabel, trackThumb]
              : [trackThumb, trackStateLabel],
        ),
      ),
    );

    return Semantics(
      toggled: value,
      enabled: enabled,
      label: subtitle == null ? title : '$title, $subtitle',
      onTap: enabled ? () => onChanged!(!value) : null,
      child: ExcludeSemantics(
        child: Material(
          color: tokens.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.radiusControl),
            side: BorderSide(color: tokens.border),
          ),
          child: InkWell(
            onTap: enabled ? () => onChanged!(!value) : null,
            borderRadius: BorderRadius.circular(tokens.radiusControl),
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: 48, minHeight: minHeight),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: HerdrSpacing.space12,
                  vertical: HerdrSpacing.space6,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            style: tokens.monoM.copyWith(
                              color: enabled ? tokens.fg : tokens.muted,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (subtitle != null) ...[
                            const SizedBox(height: HerdrSpacing.space2),
                            Text(
                              subtitle!,
                              style: tokens.textS.copyWith(color: tokens.muted),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: HerdrSpacing.space12),
                    switchTrack,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Uppercase CLI form section kicker + bottom divider + spaced child controls.
class HerdrFormSection extends StatelessWidget {
  const HerdrFormSection({
    super.key,
    required this.title,
    required this.children,
    this.trailing,
    this.spacing = HerdrSpacing.space10,
  });

  final String title;
  final List<Widget> children;
  final Widget? trailing;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.only(bottom: HerdrSpacing.space6),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: tokens.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.monoM.copyWith(
                    color: tokens.muted,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: HerdrSpacing.space8),
                trailing!,
              ],
            ],
          ),
        ),
        for (var i = 0; i < children.length; i++) ...[
          SizedBox(height: i == 0 ? HerdrSpacing.space12 : spacing),
          children[i],
        ],
      ],
    );
  }
}

/// Framed, equal-width options. Every option carries the same
/// `border-width-accent` bottom border (`accent` on the selected one,
/// transparent otherwise), so selection changes colour and background only and
/// a label never moves.
class HerdrSegmentedControl extends StatelessWidget {
  const HerdrSegmentedControl({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
    this.minHeight = 48,
  }) : assert(selectedIndex >= 0),
       assert(minHeight >= 48);

  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int>? onChanged;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    assert(selectedIndex < labels.length);
    final tokens = context.herdrTheme;
    return Material(
      color: tokens.surface,
      shape: Border.all(color: tokens.borderStrong),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var index = 0; index < labels.length; index++)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: index == selectedIndex,
                  child: Ink(
                    decoration: BoxDecoration(
                      color: index == selectedIndex
                          ? tokens.surfaceElevated
                          : tokens.surface,
                      border: Border(
                        left: index == 0
                            ? BorderSide.none
                            : BorderSide(color: tokens.border),
                        bottom: BorderSide(
                          color: index == selectedIndex
                              ? tokens.accent
                              : Colors.transparent,
                          width: HerdrSizes.accentRule,
                        ),
                      ),
                    ),
                    child: InkWell(
                      onTap: onChanged == null ? null : () => onChanged!(index),
                      child: Container(
                        constraints: BoxConstraints(
                          minWidth: 48,
                          minHeight: minHeight,
                        ),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.all(HerdrSpacing.space8),
                        child: Text(
                          labels[index],
                          textAlign: TextAlign.center,
                          style: tokens.monoBody.copyWith(
                            color: onChanged == null
                                ? tokens.muted
                                : index == selectedIndex
                                ? tokens.accent
                                : tokens.fg,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Tappable field summary for a choice made in a separate picker.
class HerdrSelectField extends StatelessWidget {
  const HerdrSelectField({
    super.key,
    required this.label,
    required this.value,
    required this.onPressed,
    this.statusLabel,
    this.statusTone = HerdrTone.neutral,
    this.labelAction,
  });

  final String label;
  final String value;
  final VoidCallback? onPressed;
  final String? statusLabel;
  final HerdrTone statusTone;
  final Widget? labelAction;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final labelText = Text(
      label,
      style: tokens.monoBody.copyWith(color: tokens.muted),
    );
    final action = labelAction;
    final selector = Semantics(
      button: true,
      enabled: onPressed != null,
      label: action == null ? null : label,
      child: Material(
        color: tokens.surfaceElevated,
        shape: Border.all(
          color: onPressed == null ? tokens.borderStrong : tokens.accent,
        ),
        child: InkWell(
          onTap: onPressed,
          child: Container(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            padding: const EdgeInsets.symmetric(
              horizontal: HerdrSpacing.space10,
              vertical: HerdrSpacing.space6,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (action == null) labelText,
                      Text(
                        value,
                        style: tokens.monoBody.copyWith(
                          color: onPressed == null ? tokens.muted : tokens.fg,
                        ),
                      ),
                    ],
                  ),
                ),
                if (statusLabel case final status?) ...[
                  const SizedBox(width: HerdrSpacing.space8),
                  Flexible(
                    child: HerdrStatusPill(tone: statusTone, label: status),
                  ),
                ],
                const SizedBox(width: HerdrSpacing.space8),
                const HerdrIcon(
                  HerdrIconName.chevronDown,
                  tone: HerdrIconTone.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (action == null) return selector;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: labelText),
            action,
          ],
        ),
        const SizedBox(height: HerdrSpacing.space6),
        selector,
      ],
    );
  }
}
