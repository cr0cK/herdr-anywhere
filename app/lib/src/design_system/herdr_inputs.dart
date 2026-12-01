import 'package:material_ui/material_ui.dart';

import 'herdr_feedback.dart';
import 'herdr_theme.dart';

/// Labeled `0px` CLI form field with token-styled border, read-only state, and
/// error text.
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
    this.maxLines = 1,
    this.obscureText = false,
    this.allowVisibilityToggle = false,
    this.sensitive = false,
    this.autovalidateMode,
    this.validator,
  }) : assert(!allowVisibilityToggle || maxLines == 1);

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
  final int maxLines;
  final bool obscureText;
  final bool allowVisibilityToggle;
  final bool sensitive;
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
    final toggle = widget.allowVisibilityToggle;
    final sensitive = widget.sensitive || toggle || widget.obscureText;
    final errorText = widget.errorText;
    final readOnly = widget.readOnly;
    final radius = BorderRadius.circular(tokens.radiusControl);
    final standardBorder = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: tokens.border),
    );
    final errorBorder = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: tokens.danger),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(
        color: errorText != null ? tokens.danger : tokens.accent,
        width: 1.5,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Text(
            widget.label,
            style: tokens.monoBody.copyWith(
              color: tokens.muted,
              fontSize: 11,
              height: 1.2,
              fontWeight: FontWeight.w600,
            ),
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
            maxLines: widget.maxLines,
            obscureText: toggle ? !_visible : widget.obscureText,
            autocorrect: !sensitive,
            enableSuggestions: !sensitive,
            enableIMEPersonalizedLearning: !sensitive,
            autovalidateMode: widget.autovalidateMode,
            validator: widget.validator,
            style: tokens.monoBody.copyWith(
              color: readOnly ? tokens.muted : tokens.fg,
              fontSize: 12.5,
              height: 1.3,
            ),
            decoration: InputDecoration(
              filled: true,
              fillColor: readOnly ? tokens.surfaceElevated : tokens.surface,
              hintText: widget.hintText,
              hintStyle: tokens.monoBody.copyWith(
                color: tokens.muted,
                fontSize: 12.5,
                height: 1.3,
              ),
              errorText: errorText,
              errorStyle: TextStyle(
                color: tokens.danger,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
              errorMaxLines: 3,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: HerdrSpacing.space10,
                vertical: HerdrSpacing.space12,
              ),
              constraints: const BoxConstraints(minHeight: 48),
              suffixIcon: toggle
                  ? TextButton(
                      onPressed: widget.enabled
                          ? () => setState(() => _visible = !_visible)
                          : null,
                      style: TextButton.styleFrom(
                        foregroundColor: tokens.accent,
                        textStyle: tokens.monoBody,
                        minimumSize: const Size(48, 48),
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

/// Read-only `0px` CLI field summary row with optional status badge.
class HerdrReadOnlyBadge extends StatelessWidget {
  const HerdrReadOnlyBadge({
    super.key,
    required this.label,
    this.fieldLabel,
    this.badgeText,
    this.badgeTone = HerdrTone.neutral,
  });

  final String label;
  final String? fieldLabel;
  final String? badgeText;
  final HerdrTone badgeTone;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    final box = Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 48),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusControl),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: HerdrSpacing.space10,
        vertical: HerdrSpacing.space10,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: tokens.monoBody.copyWith(
                color: tokens.fg,
                fontSize: 12.5,
                height: 1.3,
              ),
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
        Text(
          fieldLabel!,
          style: tokens.monoBody.copyWith(
            color: tokens.muted,
            fontSize: 11,
            height: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: HerdrSpacing.space6),
        box,
      ],
    );
  }
}

/// Labeled `0px` CLI toggle switch guaranteeing `>= 48x48dp` interactive hit
/// boxes on both the full row tap area and the [Switch] control.
class HerdrSwitch extends StatelessWidget {
  const HerdrSwitch({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
    return MergeSemantics(
      child: Material(
        color: tokens.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.radiusControl),
          side: BorderSide(color: tokens.border),
        ),
        child: InkWell(
          onTap: onChanged == null ? null : () => onChanged!(!value),
          canRequestFocus: false,
          excludeFromSemantics: true,
          borderRadius: BorderRadius.circular(tokens.radiusControl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HerdrSpacing.space10,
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
                          style: tokens.monoBody.copyWith(
                            color: tokens.fg,
                            fontSize: 12,
                            height: 1.25,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: HerdrSpacing.space2),
                          Text(
                            subtitle!,
                            style: TextStyle(
                              color: tokens.muted,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: HerdrSpacing.space10),
                  Switch(
                    value: value,
                    onChanged: onChanged,
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    activeThumbColor: tokens.accentFg,
                    activeTrackColor: tokens.accent,
                    inactiveThumbColor: tokens.muted,
                    inactiveTrackColor: tokens.surfaceElevated,
                    trackOutlineColor: WidgetStateProperty.resolveWith<Color?>((
                      states,
                    ) {
                      return states.contains(WidgetState.selected)
                          ? tokens.accent
                          : tokens.border;
                    }),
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

/// Framed, equal-width options with a bottom rule on the selected segment.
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
                        bottom: index == selectedIndex
                            ? BorderSide(color: tokens.accent, width: 2)
                            : BorderSide.none,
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
                ExcludeSemantics(
                  child: Text(
                    '▾',
                    style: tokens.monoBody.copyWith(color: tokens.muted),
                  ),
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
