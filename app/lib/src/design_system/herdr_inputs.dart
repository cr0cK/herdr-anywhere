import 'package:material_ui/material_ui.dart';

import 'herdr_feedback.dart';
import 'herdr_theme.dart';

/// Labeled `0px` CLI form field with token-styled border, read-only state, and
/// error text.
class HerdrTextField extends StatelessWidget {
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
    this.keyboardType,
    this.textInputAction,
    this.maxLines = 1,
    this.obscureText = false,
    this.autovalidateMode,
    this.validator,
  });

  final String label;
  final TextEditingController? controller;
  final String? initialValue;
  final String? hintText;
  final String? errorText;
  final bool readOnly;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final int maxLines;
  final bool obscureText;
  final AutovalidateMode? autovalidateMode;
  final FormFieldValidator<String>? validator;

  @override
  Widget build(BuildContext context) {
    final tokens = context.herdrTheme;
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
            label,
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
          label: label,
          child: TextFormField(
            controller: controller,
            initialValue: initialValue,
            readOnly: readOnly,
            enabled: enabled,
            onChanged: onChanged,
            keyboardType: keyboardType,
            textInputAction: textInputAction,
            maxLines: maxLines,
            obscureText: obscureText,
            autovalidateMode: autovalidateMode,
            validator: validator,
            style: tokens.monoBody.copyWith(
              color: readOnly ? tokens.muted : tokens.fg,
              fontSize: 12.5,
              height: 1.3,
            ),
            decoration: InputDecoration(
              filled: true,
              fillColor: readOnly ? tokens.surfaceElevated : tokens.surface,
              hintText: hintText,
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
