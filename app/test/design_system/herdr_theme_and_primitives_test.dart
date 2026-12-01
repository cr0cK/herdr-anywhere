import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show LicenseRegistry, debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

double _linearizeChannel(double channel) {
  return channel <= 0.03928
      ? channel / 12.92
      : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
}

double _relativeLuminance(Color color) {
  final r = _linearizeChannel(color.r);
  final g = _linearizeChannel(color.g);
  final b = _linearizeChannel(color.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

double _contrastRatio(Color fg, Color bg) {
  final l1 = _relativeLuminance(fg);
  final l2 = _relativeLuminance(bg);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

Widget _wrapWithTheme(ThemeData theme, Widget child) {
  return MaterialApp(
    theme: theme,
    home: HerdrScaffold(body: child),
  );
}

void main() {
  group('HerdrThemeTokens & HerdrTheme', () {
    test(
      'dark and light tokens match spec palette, radii, spacing, and mono',
      () {
        final dark = HerdrThemeTokens.dark();
        expect(dark.bg.toARGB32(), 0xFF090D12);
        expect(dark.surface.toARGB32(), 0xFF0F151D);
        expect(dark.surfaceElevated.toARGB32(), 0xFF161F2B);
        expect(dark.fg.toARGB32(), 0xFFE6EDF3);
        expect(dark.muted.toARGB32(), 0xFF9FB0C3);
        expect(dark.border.toARGB32(), 0xFF243040);
        expect(dark.borderStrong.toARGB32(), 0xFF3A4F66);
        expect(dark.accent.toARGB32(), 0xFF14B8A6);
        expect(dark.accentFg.toARGB32(), 0xFF042F2E);
        expect(dark.accBg.toARGB32(), 0x1C14B8A6);
        expect(dark.ok.toARGB32(), 0xFF22C55E);
        expect(dark.okBg.toARGB32(), 0x1C22C55E);
        expect(dark.warn.toARGB32(), 0xFFF59E0B);
        expect(dark.warnBg.toARGB32(), 0x1CF59E0B);
        expect(dark.danger.toARGB32(), 0xFFF87171);
        expect(dark.dangerFg.toARGB32(), 0xFF140505);
        expect(dark.dangerBg.toARGB32(), 0x1FF05252);
        expect(dark.neutralBg.toARGB32(), 0x2064748B);
        expect(dark.selBg.toARGB32(), 0x2014B8A6);

        final light = HerdrThemeTokens.light();
        expect(light.bg.toARGB32(), 0xFFF2F4F7);
        expect(light.surface.toARGB32(), 0xFFFFFFFF);
        expect(light.surfaceElevated.toARGB32(), 0xFFF6F8FA);
        expect(light.fg.toARGB32(), 0xFF111827);
        expect(light.muted.toARGB32(), 0xFF4B5563);
        expect(light.border.toARGB32(), 0xFFCBD5E1);
        expect(light.borderStrong.toARGB32(), 0xFF94A3B8);
        expect(light.accent.toARGB32(), 0xFF115E59);
        expect(light.accentFg.toARGB32(), 0xFFFFFFFF);
        expect(light.accBg.toARGB32(), 0x160F766E);
        expect(light.ok.toARGB32(), 0xFF14532D);
        expect(light.okBg.toARGB32(), 0x1816A34A);
        expect(light.warn.toARGB32(), 0xFF92400E);
        expect(light.warnBg.toARGB32(), 0x18D97706);
        expect(light.danger.toARGB32(), 0xFFB91C1C);
        expect(light.dangerFg.toARGB32(), 0xFFFFFFFF);
        expect(light.dangerBg.toARGB32(), 0x18DC2626);
        expect(light.neutralBg.toARGB32(), 0x1864748B);
        expect(light.selBg.toARGB32(), 0x160F766E);

        for (final tokens in [dark, light]) {
          expect(tokens.radiusCard, 0);
          expect(tokens.radiusBanner, 0);
          expect(tokens.radiusControl, 0);
          expect(tokens.radiusControlCompact, 0);
          expect(tokens.radiusModal, 0);
          expect(tokens.radiusPill, 0);
          expect(tokens.monoBody.fontSize, 12);
          expect(tokens.monoBody.fontFamily, HerdrTypography.monoFamily);
          expect(
            tokens.monoBody.fontFeatures,
            HerdrTypography.disableLigatures,
          );
          expect(tokens.monoBox.fontSize, 12);
          expect(tokens.monoBox.fontFamily, HerdrTypography.monoFamily);
          expect(tokens.monoBox.fontFeatures, HerdrTypography.disableLigatures);
        }

        expect(HerdrSpacing.space2, 2);
        expect(HerdrSpacing.space4, 4);
        expect(HerdrSpacing.space6, 6);
        expect(HerdrSpacing.space8, 8);
        expect(HerdrSpacing.space10, 10);
        expect(HerdrSpacing.space12, 12);
        expect(HerdrSpacing.space14, 14);
        expect(HerdrSpacing.space16, 16);
        expect(HerdrSpacing.space20, 20);
      },
    );

    test('copyWith and lerp interpolate tokens cleanly', () {
      final dark = HerdrThemeTokens.dark();
      final light = HerdrThemeTokens.light();

      final copied = dark.copyWith(accent: light.accent, radiusCard: 20);
      expect(copied.accent, light.accent);
      expect(copied.radiusCard, 20);
      expect(copied.bg, dark.bg);

      expect(dark.lerp(light, 0), dark);
      expect(dark.lerp(light, 1), light);
      final mid = dark.lerp(light, 0.5);
      expect(mid.bg, Color.lerp(dark.bg, light.bg, 0.5));
      expect(mid.accent, Color.lerp(dark.accent, light.accent, 0.5));
      expect(dark.lerp(null, 0.5), dark);
    });

    testWidgets(
      'context.herdrTheme throws StateError when extension is missing',
      (tester) async {
        Object? caught;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(),
            home: Builder(
              builder: (context) {
                try {
                  context.herdrTheme;
                } catch (error) {
                  caught = error;
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(caught, isA<StateError>());
      },
    );
  });

  for (final entry in <String, ({ThemeData theme, HerdrThemeTokens tokens})>{
    'dark': (theme: HerdrTheme.dark(), tokens: HerdrThemeTokens.dark()),
    'light': (theme: HerdrTheme.light(), tokens: HerdrThemeTokens.light()),
  }.entries) {
    final mode = entry.key;
    final theme = entry.value.theme;
    final tokens = entry.value.tokens;

    group('Design system primitives ($mode theme)', () {
      for (final size in const [
        Size(390, 780),
        Size(768, 1024),
        Size(844, 390),
      ]) {
        testWidgets('vault controls use tokens and accept edge taps at $size', (
          tester,
        ) async {
          await tester.binding.setSurfaceSize(size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          var selected = 0;
          var selectTaps = 0;
          var buttonTaps = 0;
          await tester.pumpWidget(
            _wrapWithTheme(
              theme,
              StatefulBuilder(
                builder: (context, setState) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    HerdrSecondaryButton(
                      label: 'Enabled',
                      onPressed: () => buttonTaps++,
                    ),
                    const HerdrSecondaryButton(
                      label: 'Disabled',
                      onPressed: null,
                    ),
                    HerdrSegmentedControl(
                      labels: const ['PASTE PEM', 'IMPORT FILE'],
                      selectedIndex: selected,
                      onChanged: (value) => setState(() => selected = value),
                    ),
                    HerdrSelectField(
                      label: 'Key file',
                      value: 'id_ed25519',
                      statusLabel: 'UTF-8',
                      onPressed: () => selectTaps++,
                    ),
                    const HerdrTextField(
                      label: 'Passphrase',
                      allowVisibilityToggle: true,
                    ),
                  ],
                ),
              ),
            ),
          );

          Future<void> tapEdge(Finder finder, {double minHeight = 40}) async {
            final rect = tester.getRect(finder);
            expect(rect.width, greaterThanOrEqualTo(48));
            expect(rect.height, greaterThanOrEqualTo(minHeight));
            await tester.tapAt(rect.bottomRight - const Offset(2, 2));
            await tester.pumpAndSettle();
          }

          final enabled = find.widgetWithText(OutlinedButton, 'Enabled');
          final disabled = find.widgetWithText(OutlinedButton, 'Disabled');
          expect(
            tester
                .widget<OutlinedButton>(enabled)
                .style!
                .side!
                .resolve({})!
                .color,
            tokens.accent,
          );
          expect(
            tester.widget<OutlinedButton>(disabled).style!.side!.resolve({
              WidgetState.disabled,
            })!.color,
            tokens.borderStrong,
          );
          await tapEdge(enabled);
          expect(buttonTaps, 1);

          Finder inkWith(String label) => find.ancestor(
            of: find.text(label),
            matching: find.byType(InkWell),
          );
          expect(
            tester.widget<Text>(find.text('PASTE PEM')).style!.color,
            tokens.accent,
          );
          await tapEdge(inkWith('IMPORT FILE'), minHeight: 48);
          expect(selected, 1);
          expect(
            tester.widget<Text>(find.text('IMPORT FILE')).style!.color,
            tokens.accent,
          );
          final activeInk = find.ancestor(
            of: find.text('IMPORT FILE'),
            matching: find.byType(Ink),
          );
          final decoration =
              tester.widget<Ink>(activeInk).decoration! as BoxDecoration;
          expect(decoration.color, tokens.surfaceElevated);
          expect(
            (decoration.border! as Border).bottom,
            BorderSide(color: tokens.accent, width: 2),
          );
          await tapEdge(inkWith('PASTE PEM'), minHeight: 48);
          expect(selected, 0);

          expect(find.byType(HerdrStatusPill), findsOneWidget);
          expect(find.text('▾'), findsOneWidget);
          await tapEdge(inkWith('id_ed25519'), minHeight: 48);
          expect(selectTaps, 1);

          EditableText editable() =>
              tester.widget<EditableText>(find.byType(EditableText));
          expect(editable().obscureText, isTrue);
          expect(editable().autocorrect, isFalse);
          expect(editable().enableSuggestions, isFalse);
          await tapEdge(find.widgetWithText(TextButton, 'SHOW'));
          expect(editable().obscureText, isFalse);
          await tapEdge(find.widgetWithText(TextButton, 'HIDE'));
          expect(editable().obscureText, isTrue);
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets(
        'HerdrScaffold and HerdrAppBar render token colors and actions',
        (tester) async {
          var actionTapped = false;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: HerdrScaffold(
                appBar: HerdrAppBar(
                  title: 'Machines',
                  subtitle: 'Tailscale SSH • Protocol 22',
                  actions: [
                    HerdrIconButton(
                      icon: Icons.add,
                      tooltip: 'Add Machine',
                      onPressed: () => actionTapped = true,
                    ),
                  ],
                ),
                body: const Center(child: Text('Body')),
              ),
            ),
          );

          final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
          expect(scaffold.backgroundColor, tokens.bg);
          expect(find.text('Machines'), findsOneWidget);
          expect(find.text('Tailscale SSH • Protocol 22'), findsOneWidget);

          await tester.tap(find.byIcon(Icons.add));
          expect(actionTapped, isTrue);
        },
      );

      testWidgets(
        'HerdrCard variants use surface/surfaceElevated and >=48x48 tap target',
        (tester) async {
          var tapped = false;
          await tester.pumpWidget(
            _wrapWithTheme(
              theme,
              Column(
                children: [
                  const HerdrCard(
                    key: Key('standard-card'),
                    child: Text('Standard'),
                  ),
                  HerdrCard(
                    key: const Key('muted-card'),
                    variant: HerdrCardVariant.muted,
                    onTap: () => tapped = true,
                    child: const Text('Muted'),
                  ),
                ],
              ),
            ),
          );

          final standardMaterial = tester.widget<Material>(
            find.descendant(
              of: find.byKey(const Key('standard-card')),
              matching: find.byType(Material),
            ),
          );
          expect(standardMaterial.color, tokens.surface);

          final mutedMaterial = tester.widget<Material>(
            find.descendant(
              of: find.byKey(const Key('muted-card')),
              matching: find.byType(Material),
            ),
          );
          expect(mutedMaterial.color, tokens.surfaceElevated);

          final inkWellFinder = find.descendant(
            of: find.byKey(const Key('muted-card')),
            matching: find.byType(InkWell),
          );
          final cardTapSize = tester.getSize(inkWellFinder);
          expect(cardTapSize.width, greaterThanOrEqualTo(48));
          expect(cardTapSize.height, greaterThanOrEqualTo(48));

          await tester.tap(inkWellFinder);
          expect(tapped, isTrue);
        },
      );

      testWidgets('HerdrStatusPill renders all 4 tones with and without dot', (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrapWithTheme(
            theme,
            const Wrap(
              children: [
                HerdrStatusPill(
                  tone: HerdrTone.ok,
                  label: 'Connected',
                  showDot: true,
                ),
                HerdrStatusPill(
                  tone: HerdrTone.warn,
                  label: 'Connecting',
                  showDot: true,
                ),
                HerdrStatusPill(
                  tone: HerdrTone.danger,
                  label: 'Error',
                  showDot: true,
                ),
                HerdrStatusPill(tone: HerdrTone.neutral, label: 'V1'),
              ],
            ),
          ),
        );

        expect(find.text('Connected'), findsOneWidget);
        expect(find.text('Connecting'), findsOneWidget);
        expect(find.text('Error'), findsOneWidget);
        expect(find.text('V1'), findsOneWidget);

        final okText = tester.widget<Text>(find.text('Connected'));
        expect(okText.style?.color, tokens.ok);
        final warnText = tester.widget<Text>(find.text('Connecting'));
        expect(warnText.style?.color, tokens.warn);
        final dangerText = tester.widget<Text>(find.text('Error'));
        expect(dangerText.style?.color, tokens.danger);
        final neutralText = tester.widget<Text>(find.text('V1'));
        expect(neutralText.style?.color, tokens.muted);
      });

      testWidgets(
        'HerdrBanner renders ok, warn, danger tones, body, and actions',
        (tester) async {
          var dismissed = false;
          await tester.pumpWidget(
            _wrapWithTheme(
              theme,
              SingleChildScrollView(
                child: Column(
                  children: [
                    const HerdrBanner(
                      key: Key('banner-ok'),
                      tone: HerdrTone.ok,
                      title: 'Verified',
                      message: 'Connection OK',
                    ),
                    HerdrBanner(
                      key: const Key('banner-warn'),
                      tone: HerdrTone.warn,
                      title: 'Partial load',
                      message: '1 invalid record skipped',
                      actions: [
                        HerdrSecondaryButton(
                          label: 'Dismiss',
                          compact: true,
                          onPressed: () => dismissed = true,
                        ),
                      ],
                    ),
                    const HerdrBanner(
                      key: Key('banner-danger'),
                      tone: HerdrTone.danger,
                      title: 'Corrupt',
                      body: Text('Custom body'),
                    ),
                  ],
                ),
              ),
            ),
          );

          final okDecoration =
              tester
                      .widget<Container>(
                        find
                            .descendant(
                              of: find.byKey(const Key('banner-ok')),
                              matching: find.byType(Container),
                            )
                            .first,
                      )
                      .decoration
                  as BoxDecoration;
          expect(okDecoration.color, tokens.okBg);

          final warnDecoration =
              tester
                      .widget<Container>(
                        find
                            .descendant(
                              of: find.byKey(const Key('banner-warn')),
                              matching: find.byType(Container),
                            )
                            .first,
                      )
                      .decoration
                  as BoxDecoration;
          expect(warnDecoration.color, tokens.warnBg);

          final dangerDecoration =
              tester
                      .widget<Container>(
                        find
                            .descendant(
                              of: find.byKey(const Key('banner-danger')),
                              matching: find.byType(Container),
                            )
                            .first,
                      )
                      .decoration
                  as BoxDecoration;
          expect(dangerDecoration.color, tokens.dangerBg);

          expect(find.text('Custom body'), findsOneWidget);
          await tester.tap(find.text('Dismiss'));
          expect(dismissed, isTrue);
        },
      );

      testWidgets(
        'HerdrMonoBox renders selectable monospace text and HerdrKeyValueList aligns rows',
        (tester) async {
          await tester.pumpWidget(
            _wrapWithTheme(
              theme,
              const Column(
                children: [
                  HerdrMonoBox(
                    text: 'SHA256:k8vQ9rT2pL7nX4vB9mQ1zR6cW5yH8dJ0fA3mPx',
                  ),
                  HerdrKeyValueList(
                    rows: [
                      HerdrKeyValueRow(label: 'Herdr Version', value: '0.9.0'),
                      HerdrKeyValueRow(
                        label: 'Target',
                        value: 'alexis@mbp.ts.net:22',
                        monospaceValue: true,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );

          final selectable = tester.widget<SelectableText>(
            find.byType(SelectableText),
          );
          expect(
            selectable.data,
            'SHA256:k8vQ9rT2pL7nX4vB9mQ1zR6cW5yH8dJ0fA3mPx',
          );
          expect(selectable.style?.fontFamily, HerdrTypography.monoFamily);
          expect(find.text('Herdr Version'), findsOneWidget);
          expect(find.text('0.9.0'), findsOneWidget);
          final monoTarget = tester.widget<Text>(
            find.text('alexis@mbp.ts.net:22'),
          );
          expect(monoTarget.style?.fontFamily, HerdrTypography.monoFamily);
        },
      );

      testWidgets(
        'All buttons meet >=48x48dp hit box (including compact) and WCAG >=4.5:1 contrast',
        (tester) async {
          var primaryCalls = 0;
          var secondaryCalls = 0;
          var dangerCalls = 0;
          var dangerOutlineCalls = 0;
          var iconCalls = 0;

          await tester.pumpWidget(
            _wrapWithTheme(
              theme,
              SingleChildScrollView(
                child: Column(
                  children: [
                    HerdrPrimaryButton(
                      key: const Key('btn-primary'),
                      label: 'Save',
                      onPressed: () => primaryCalls++,
                    ),
                    HerdrPrimaryButton(
                      key: const Key('btn-primary-compact'),
                      label: 'Go',
                      compact: true,
                      onPressed: () {},
                    ),
                    HerdrSecondaryButton(
                      key: const Key('btn-secondary'),
                      label: 'Edit',
                      compact: true,
                      onPressed: () => secondaryCalls++,
                    ),
                    HerdrDangerButton(
                      key: const Key('btn-danger'),
                      label: 'Delete',
                      compact: true,
                      onPressed: () => dangerCalls++,
                    ),
                    HerdrDangerOutlineButton(
                      key: const Key('btn-danger-outline'),
                      label: 'Disconnect',
                      compact: true,
                      onPressed: () => dangerOutlineCalls++,
                    ),
                    HerdrIconButton(
                      key: const Key('btn-icon'),
                      icon: Icons.refresh,
                      onPressed: () => iconCalls++,
                    ),
                  ],
                ),
              ),
            ),
          );

          // Verify 3-tier heights (40dp standard, 32dp compact, 48dp icon) and >= 48dp width.
          for (final spec in <(String, double)>[
            ('btn-primary', 40),
            ('btn-primary-compact', 32),
            ('btn-secondary', 32),
            ('btn-danger', 32),
            ('btn-danger-outline', 32),
            ('btn-icon', 48),
          ]) {
            final key = spec.$1;
            final expectedH = spec.$2;
            final buttonWidgetFinder = find
                .descendant(
                  of: find.byKey(Key(key)),
                  matching: find.byWidgetPredicate(
                    (w) => w is ButtonStyleButton || w is IconButton,
                  ),
                )
                .first;
            final size = tester.getSize(buttonWidgetFinder);
            expect(
              size.width,
              greaterThanOrEqualTo(48),
              reason: '$key width < 48 in $mode',
            );
            expect(
              size.height,
              expectedH,
              reason: '$key height != $expectedH in $mode',
            );
          }

          // Verify rendered foreground/background colors and WCAG >= 4.5:1.
          final primaryButton = tester.widget<FilledButton>(
            find.descendant(
              of: find.byKey(const Key('btn-primary')),
              matching: find.byType(FilledButton),
            ),
          );
          final primaryBg = primaryButton.style!.backgroundColor!.resolve({});
          final primaryFg = primaryButton.style!.foregroundColor!.resolve({});
          expect(primaryBg, tokens.accent);
          expect(primaryFg, tokens.accentFg);
          expect(
            _contrastRatio(primaryFg!, primaryBg!),
            greaterThanOrEqualTo(4.5),
          );

          final secondaryButton = tester.widget<OutlinedButton>(
            find.descendant(
              of: find.byKey(const Key('btn-secondary')),
              matching: find.byType(OutlinedButton),
            ),
          );
          final secondaryBg = secondaryButton.style!.backgroundColor!.resolve(
            {},
          );
          final secondaryFg = secondaryButton.style!.foregroundColor!.resolve(
            {},
          );
          expect(secondaryBg, tokens.surfaceElevated);
          expect(secondaryFg, tokens.fg);
          expect(
            _contrastRatio(secondaryFg!, secondaryBg!),
            greaterThanOrEqualTo(4.5),
          );

          final dangerButton = tester.widget<FilledButton>(
            find.descendant(
              of: find.byKey(const Key('btn-danger')),
              matching: find.byType(FilledButton),
            ),
          );
          final dangerBg = dangerButton.style!.backgroundColor!.resolve({});
          final dangerFg = dangerButton.style!.foregroundColor!.resolve({});
          expect(dangerBg, tokens.danger);
          expect(dangerFg, tokens.dangerFg);
          expect(
            _contrastRatio(dangerFg!, dangerBg!),
            greaterThanOrEqualTo(4.5),
          );

          final outlineButton = tester.widget<OutlinedButton>(
            find.descendant(
              of: find.byKey(const Key('btn-danger-outline')),
              matching: find.byType(OutlinedButton),
            ),
          );
          final outlineFg = outlineButton.style!.foregroundColor!.resolve({});
          expect(outlineFg, tokens.danger);
          expect(
            _contrastRatio(outlineFg!, tokens.surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastRatio(outlineFg, tokens.bg),
            greaterThanOrEqualTo(4.5),
          );

          // Verify pressed/hovered overlay state contrast stays >= 4.5:1.
          for (final button in <ButtonStyleButton>[
            primaryButton,
            secondaryButton,
            dangerButton,
          ]) {
            final bg = button.style!.backgroundColor!.resolve({
              WidgetState.pressed,
            })!;
            final fg = button.style!.foregroundColor!.resolve({
              WidgetState.pressed,
            })!;
            final overlay = button.style!.overlayColor!.resolve({
              WidgetState.pressed,
            })!;
            final compositedBg = Color.alphaBlend(overlay, bg);
            expect(_contrastRatio(fg, compositedBg), greaterThanOrEqualTo(4.5));
          }
          final outlinePressedOverlay = outlineButton.style!.overlayColor!
              .resolve({WidgetState.pressed})!;
          expect(
            _contrastRatio(
              outlineFg,
              Color.alphaBlend(outlinePressedOverlay, tokens.surface),
            ),
            greaterThanOrEqualTo(4.5),
          );

          final iconButton = tester.widget<IconButton>(
            find.descendant(
              of: find.byKey(const Key('btn-icon')),
              matching: find.byType(IconButton),
            ),
          );

          // Verify disabled button contrast >= 4.5:1 across all buttons
          // including HerdrIconButton by compositing both bg & fg layers.
          for (final style in <ButtonStyle>[
            primaryButton.style!,
            secondaryButton.style!,
            dangerButton.style!,
            outlineButton.style!,
            iconButton.style!,
          ]) {
            final disabledBg = style.backgroundColor!.resolve({
              WidgetState.disabled,
            })!;
            final disabledFg = style.foregroundColor!.resolve({
              WidgetState.disabled,
            })!;
            final effectiveBg = Color.alphaBlend(disabledBg, tokens.surface);
            final effectiveFg = Color.alphaBlend(disabledFg, effectiveBg);
            expect(
              _contrastRatio(effectiveFg, effectiveBg),
              greaterThanOrEqualTo(4.5),
            );
          }

          await tester.tap(find.byKey(const Key('btn-primary')));
          await tester.tap(find.byKey(const Key('btn-secondary')));
          await tester.tap(find.byKey(const Key('btn-danger')));
          await tester.tap(find.byKey(const Key('btn-danger-outline')));
          await tester.tap(find.byKey(const Key('btn-icon')));
          expect(primaryCalls, 1);
          expect(secondaryCalls, 1);
          expect(dangerCalls, 1);
          expect(dangerOutlineCalls, 1);
          expect(iconCalls, 1);
        },
      );

      testWidgets(
        'Desktop platform density preserves 32dp compact buttons and 48dp icon targets',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);

          await tester.pumpWidget(
            _wrapWithTheme(
              theme,
              Wrap(
                children: [
                  HerdrPrimaryButton(
                    key: const Key('desk-primary'),
                    label: 'Ok',
                    compact: true,
                    onPressed: () {},
                  ),
                  HerdrSecondaryButton(
                    key: const Key('desk-secondary'),
                    label: 'Edit',
                    compact: true,
                    onPressed: () {},
                  ),
                  HerdrDangerButton(
                    key: const Key('desk-danger'),
                    label: 'Del',
                    compact: true,
                    onPressed: () {},
                  ),
                  HerdrDangerOutlineButton(
                    key: const Key('desk-outline'),
                    label: 'Out',
                    compact: true,
                    onPressed: () {},
                  ),
                  HerdrIconButton(
                    key: const Key('desk-icon'),
                    icon: Icons.add,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          );

          for (final spec in <(String, double)>[
            ('desk-primary', 32),
            ('desk-secondary', 32),
            ('desk-danger', 32),
            ('desk-outline', 32),
            ('desk-icon', 48),
          ]) {
            final key = spec.$1;
            final expectedH = spec.$2;
            final buttonWidgetFinder = find
                .descendant(
                  of: find.byKey(Key(key)),
                  matching: find.byWidgetPredicate(
                    (w) => w is ButtonStyleButton || w is IconButton,
                  ),
                )
                .first;
            final size = tester.getSize(buttonWidgetFinder);
            expect(size.width, greaterThanOrEqualTo(48));
            expect(size.height, expectedH);
          }
        },
      );

      testWidgets(
        'HerdrTextField, HerdrReadOnlyBadge, HerdrSwitch, and HerdrCollapsibleSection behave properly',
        (tester) async {
          final semanticsHandle = tester.ensureSemantics();

          var switchValue = false;
          var lastText = '';
          final formKey = GlobalKey<FormState>();

          await tester.pumpWidget(
            _wrapWithTheme(
              theme,
              StatefulBuilder(
                builder: (context, setState) {
                  return SingleChildScrollView(
                    child: Form(
                      key: formKey,
                      child: Column(
                        children: [
                          HerdrTextField(
                            key: const Key('name-field'),
                            label: 'Display Name',
                            hintText: 'Mac Studio',
                            errorText: 'Name is required',
                            onChanged: (value) => lastText = value,
                          ),
                          const HerdrReadOnlyBadge(
                            fieldLabel: 'Authentication Mode',
                            label: 'Tailscale SSH (Keyless)',
                            badgeText: 'V1',
                          ),
                          HerdrSwitch(
                            key: const Key('auto-connect-switch'),
                            title: 'Auto-connect on launch',
                            subtitle: 'Connect automatically when app opens',
                            value: switchValue,
                            onChanged: (value) =>
                                setState(() => switchValue = value),
                          ),
                          HerdrCollapsibleSection(
                            key: const Key('advanced-section'),
                            title: 'Advanced (Custom Socket Path)',
                            child: HerdrTextField(
                              key: const Key('socket-field'),
                              label: 'Custom Socket Path',
                              initialValue: '/tmp/initial.sock',
                              validator: (v) =>
                                  v != null && v.startsWith('/') ? null : 'Bad',
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          );

          expect(find.text('Display Name'), findsOneWidget);
          expect(find.text('Name is required'), findsOneWidget);
          expect(find.bySemanticsLabel(RegExp('Display Name')), findsOneWidget);
          semanticsHandle.dispose();

          await tester.enterText(
            find.descendant(
              of: find.byKey(const Key('name-field')),
              matching: find.byType(TextFormField),
            ),
            'Devbox',
          );
          expect(lastText, 'Devbox');

          expect(find.text('Authentication Mode'), findsOneWidget);
          expect(find.text('Tailscale SSH (Keyless)'), findsOneWidget);
          expect(find.text('V1'), findsOneWidget);

          // HerdrSwitch touch target >= 48x48dp in Portrait/Tablet, sharp 0px ON/OFF track.
          final switchRowInkWell = find.descendant(
            of: find.byKey(const Key('auto-connect-switch')),
            matching: find.byType(InkWell),
          );
          expect(find.byType(Switch), findsNothing);
          expect(
            tester.getSize(switchRowInkWell).height,
            greaterThanOrEqualTo(48),
          );
          expect(
            tester.getSize(find.byKey(const Key('auto-connect-switch'))).width,
            greaterThanOrEqualTo(48),
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('auto-connect-switch')),
              matching: find.text('OFF'),
            ),
            findsOneWidget,
          );

          await tester.tap(switchRowInkWell);
          await tester.pump();
          expect(switchValue, isTrue);
          expect(
            find.descendant(
              of: find.byKey(const Key('auto-connect-switch')),
              matching: find.text('ON'),
            ),
            findsOneWidget,
          );

          // Collapsible section header = 40dp Portrait/Tablet, preserves field state & validation.
          expect(find.text('Custom Socket Path'), findsNothing);
          final headerInkWell = find.descendant(
            of: find.byKey(const Key('advanced-section')),
            matching: find.byType(InkWell),
          );
          final headerSize = tester.getSize(headerInkWell);
          expect(headerSize.width, greaterThanOrEqualTo(48));
          expect(headerSize.height, 40);

          // Expand, edit invalid value, collapse, confirm Form.validate fails & text persists.
          await tester.tap(headerInkWell);
          await tester.pumpAndSettle();
          expect(find.text('Custom Socket Path'), findsOneWidget);
          await tester.enterText(
            find.descendant(
              of: find.byKey(const Key('socket-field')),
              matching: find.byType(TextFormField),
            ),
            'relative/herdr.sock',
          );
          await tester.tap(headerInkWell);
          await tester.pumpAndSettle();
          expect(find.text('Custom Socket Path'), findsNothing);
          expect(formKey.currentState!.validate(), isFalse);

          await tester.tap(headerInkWell);
          await tester.pumpAndSettle();
          expect(find.text('relative/herdr.sock'), findsOneWidget);
        },
      );

      testWidgets(
        'HerdrModalDialog enforces non-dismissible barrier and lays out 4 actions in 2-column rows >=48dp',
        (tester) async {
          tester.view.physicalSize = const Size(260, 640);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Builder(
                builder: (context) {
                  return HerdrScaffold(
                    body: Center(
                      child: HerdrPrimaryButton(
                        label: 'Open Modal',
                        onPressed: () {
                          HerdrModalDialog.show<void>(
                            context: context,
                            barrierDismissible: false,
                            builder: (_) => HerdrModalDialog(
                              title: 'Trust Host?',
                              badgeTone: HerdrTone.warn,
                              badgeLabel: 'New SSH Host Key',
                              dismissible: false,
                              actions: [
                                HerdrPrimaryButton(
                                  key: const Key('act-1'),
                                  label: 'Open',
                                  compact: true,
                                  onPressed: () {},
                                ),
                                HerdrSecondaryButton(
                                  key: const Key('act-2'),
                                  label: 'Copy',
                                  compact: true,
                                  onPressed: () {},
                                ),
                                HerdrPrimaryButton(
                                  key: const Key('act-3'),
                                  label: 'Verify',
                                  compact: true,
                                  onPressed: () {},
                                ),
                                HerdrSecondaryButton(
                                  key: const Key('act-4'),
                                  label: 'Cancel',
                                  compact: true,
                                  onPressed: () {},
                                ),
                              ],
                              child: const Text('SHA256:test'),
                            ),
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          );

          await tester.tap(find.text('Open Modal'));
          await tester.pumpAndSettle();

          expect(find.text('Trust Host?'), findsOneWidget);
          expect(find.text('New SSH Host Key'), findsOneWidget);

          for (final key in ['act-1', 'act-2', 'act-3', 'act-4']) {
            final size = tester.getSize(find.byKey(Key(key)));
            expect(size.width, greaterThanOrEqualTo(48));
            expect(size.height, greaterThanOrEqualTo(32));
          }

          final dialog = tester.widget<Dialog>(find.byType(Dialog));
          expect(dialog.backgroundColor, tokens.surface);
          final shape = dialog.shape as RoundedRectangleBorder;
          expect(shape.borderRadius, BorderRadius.circular(tokens.radiusModal));

          final popScope = tester.widget<PopScope>(find.byType(PopScope));
          expect(popScope.canPop, isFalse);

          // Tap outside the dialog barrier -> stays open.
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
          expect(find.text('Trust Host?'), findsOneWidget);
        },
      );

      testWidgets(
        'NAV-P2 CLI slot primitives, 0px radii, WCAG contrast (incl. danger chip on selBg@surface), Semantics, and compact edge taps',
        (tester) async {
          final semanticsHandle = tester.ensureSemantics();
          var wsTapped = false;
          var agentTapped = false;
          var inlineTapped = false;
          var topBarTriageTapped = false;
          var peekTapped = false;

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              scrollBehavior: const HerdrScrollBehavior(),
              home: HerdrScaffold(
                appBar: HerdrTopBar(
                  leading: const [
                    HerdrTopBarCellButton(label: 'ALL HOSTS ▾', active: true),
                  ],
                  middle: ListView(
                    scrollDirection: Axis.horizontal,
                    children: const [
                      HerdrTopBarCellButton(label: 'ALL', active: true),
                      HerdrTopBarCellButton(
                        label: '1:api',
                        dotTone: HerdrTone.danger,
                      ),
                    ],
                  ),
                  trailing: [
                    HerdrTopBarCellButton(
                      key: const Key('topbar-triage'),
                      label: '!2',
                      tone: HerdrTone.danger,
                      semanticLabel: 'Blocked agents attention: 2 blocked',
                      onPressed: () => topBarTriageTapped = true,
                    ),
                  ],
                ),
                body: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const HerdrTelemetryBar(
                        key: Key('telem-bar'),
                        leading: Text('TAILSCALE SSH │ PROTOCOL 22'),
                        trailing: Text('KEYLESS'),
                      ),
                      const HerdrSectionHeader(
                        key: Key('sec-hdr-1'),
                        title: 'Needs Attention (2)',
                        trailing: HerdrChip(
                          tone: HerdrTone.neutral,
                          label: 'FUTURE SPEC',
                        ),
                      ),
                      const HerdrSectionHeader(
                        key: Key('sec-hdr-2'),
                        title: 'Workspace Actions',
                      ),
                      HerdrWorkspaceGroup(
                        header: HerdrWorkspaceHeader(
                          key: const Key('ws-hdr'),
                          title: '#1 api',
                          contextText: 'mbp-m3 · feat/nav',
                          semanticLabel: 'Workspace #1 api, status blocked',
                          onTap: () => wsTapped = true,
                        ),
                        children: [
                          HerdrAgentRow(
                            key: const Key('agent-row-selected'),
                            tone: HerdrTone.danger,
                            name: 'claude-1',
                            selected: true,
                            chips: const [
                              HerdrChip(
                                key: Key('chip-danger-on-sel'),
                                tone: HerdrTone.danger,
                                label: 'BLK',
                              ),
                              HerdrChip(
                                tone: HerdrTone.ok,
                                label: 'CI',
                                value: 'ok',
                              ),
                              HerdrChip(
                                tone: HerdrTone.accent,
                                label: 'PR',
                                value: '#42',
                              ),
                            ],
                            subtitle: 'Allow Claude: cargo test --workspace?',
                            semanticLabel: 'Agent claude-1, status blocked',
                            onTap: () => agentTapped = true,
                          ),
                        ],
                      ),
                      HerdrCliRow(
                        key: const Key('cli-row-host'),
                        tone: HerdrTone.ok,
                        title: 'MacBook Pro M3',
                        leadingChips: const [
                          HerdrChip(
                            tone: HerdrTone.ok,
                            label: 'LIVE',
                            value: '18ms',
                          ),
                        ],
                        meta: 'alexis@mbp-m3.tail91a.ts.net:22 │ herdr 0.9.0',
                        actions: [
                          HerdrInlineCliButton(
                            key: const Key('inline-diag'),
                            label: 'DETAILS',
                            onPressed: () => inlineTapped = true,
                          ),
                          HerdrInlineCliButton(
                            key: const Key('inline-edit'),
                            label: 'EDIT',
                            onPressed: () {},
                          ),
                        ],
                      ),
                      const Padding(
                        padding: EdgeInsets.all(HerdrSpacing.space8),
                        child: Row(
                          children: [
                            Expanded(
                              child: HerdrDisabledButton(
                                key: Key('btn-disabled-dashed'),
                                label: '+ NEW AGENT',
                              ),
                            ),
                            SizedBox(width: HerdrSpacing.space8),
                            Expanded(
                              child: HerdrSecondaryButton(
                                key: Key('btn-secondary-solid'),
                                label: 'ACTIVE',
                                onPressed: null,
                              ),
                            ),
                          ],
                        ),
                      ),
                      HerdrPeekBar(
                        key: const Key('peek-bar'),
                        leading: const Text('!2 · next blocked: codex-deploy'),
                        trailing: const Text('JUMP →'),
                        onTap: () => peekTapped = true,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

          // Native scrollbars hidden globally by HerdrScrollBehavior.
          expect(find.byType(Scrollbar), findsNothing);

          // Uniform 3-tier heights: topbar 40dp, section header 40dp, telem/peek 32dp,
          // ws-hdr 36dp, agent-row 48dp, cli-row >= 48dp.
          expect(tester.getSize(find.byType(HerdrTopBar)).height, 40);
          final sec1 = tester.getSize(find.byKey(const Key('sec-hdr-1')));
          final sec2 = tester.getSize(find.byKey(const Key('sec-hdr-2')));
          expect(sec1.height, 40);
          expect((sec1.height - sec2.height).abs(), 0);
          expect(tester.getSize(find.byKey(const Key('telem-bar'))).height, 32);
          expect(tester.getSize(find.byKey(const Key('peek-bar'))).height, 32);
          expect(tester.getSize(find.byKey(const Key('ws-hdr'))).height, 36);
          expect(
            tester.getSize(find.byKey(const Key('agent-row-selected'))).height,
            48,
          );
          expect(
            tester.getSize(find.byKey(const Key('cli-row-host'))).height,
            greaterThanOrEqualTo(48),
          );

          // Inline host-row CLI buttons: >= 36dp default tall, >= 44dp wide, edge-tappable.
          final inlineDiag = find.descendant(
            of: find.byKey(const Key('inline-diag')),
            matching: find.byType(OutlinedButton),
          );
          final inlineSize = tester.getSize(inlineDiag);
          expect(inlineSize.height, greaterThanOrEqualTo(36));
          expect(inlineSize.width, greaterThanOrEqualTo(44));
          final inlineRect = tester.getRect(inlineDiag);
          await tester.tapAt(
            Offset(inlineRect.right - 2, inlineRect.bottom - 2),
          );
          await tester.pump();
          expect(inlineTapped, isTrue);

          // Disabled dashed button >= 48dp wide x 40dp tall & distinct from solid secondary borderStrong.
          final disabledSize = tester.getSize(
            find.byKey(const Key('btn-disabled-dashed')),
          );
          expect(disabledSize.width, greaterThanOrEqualTo(48));
          expect(disabledSize.height, 40);
          final secondaryBtn = tester.widget<OutlinedButton>(
            find.descendant(
              of: find.byKey(const Key('btn-secondary-solid')),
              matching: find.byType(OutlinedButton),
            ),
          );
          expect(
            secondaryBtn.style!.side!.resolve({WidgetState.disabled})!.color,
            tokens.borderStrong,
          );

          // Semantics labels AND tap actions live on the same single node per control.
          final topbarTriageFinder = find.bySemanticsLabel(
            'Blocked agents attention: 2 blocked',
          );
          final wsHdrFinder = find.bySemanticsLabel(
            'Workspace #1 api, status blocked',
          );
          final agentRowFinder = find.bySemanticsLabel(
            'Agent claude-1, status blocked',
          );
          expect(topbarTriageFinder, findsOneWidget);
          expect(wsHdrFinder, findsOneWidget);
          expect(agentRowFinder, findsOneWidget);

          tester.semantics.tap(
            find.semantics.byLabel('Blocked agents attention: 2 blocked'),
          );
          tester.semantics.tap(
            find.semantics.byLabel('Workspace #1 api, status blocked'),
          );
          tester.semantics.tap(
            find.semantics.byLabel('Agent claude-1, status blocked'),
          );
          await tester.pump();
          expect(topBarTriageTapped, isTrue);
          expect(wsTapped, isTrue);
          expect(agentTapped, isTrue);

          topBarTriageTapped = false;
          wsTapped = false;
          agentTapped = false;
          semanticsHandle.dispose();

          // WCAG >= 4.5:1 contrast across all HerdrChip variants (including danger
          // on Color.alphaBlend(selBg, surface)) and muted on bg/surface/disabled.
          final selSurface = Color.alphaBlend(tokens.selBg, tokens.surface);
          expect(tokens.selectedRowSurface, selSurface);
          for (final tone in HerdrTone.values) {
            final p = tokens.tonePalette(tone);
            expect(
              _contrastRatio(
                p.foreground,
                Color.alphaBlend(p.background, tokens.surface),
              ),
              greaterThanOrEqualTo(4.5),
              reason: '$mode HerdrChip($tone) on surface < 4.5:1',
            );
            expect(
              _contrastRatio(
                p.foreground,
                Color.alphaBlend(p.background, selSurface),
              ),
              greaterThanOrEqualTo(4.5),
              reason: '$mode HerdrChip($tone) on selBg@surface < 4.5:1',
            );
          }
          expect(
            _contrastRatio(tokens.muted, tokens.bg),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrastRatio(tokens.muted, tokens.surface),
            greaterThanOrEqualTo(4.5),
          );

          // Interactive callbacks work cleanly.
          await tester.tap(find.byKey(const Key('topbar-triage')));
          await tester.tap(find.text('#1 api'));
          await tester.tap(find.byKey(const Key('agent-row-selected')));
          await tester.tap(find.byKey(const Key('peek-bar')));
          expect(topBarTriageTapped, isTrue);
          expect(wsTapped, isTrue);
          expect(agentTapped, isTrue);
          expect(peekTapped, isTrue);
        },
      );

      testWidgets(
        'HerdrAgentRow & HerdrWorkspaceHeader keep name visible with 3 long tokens at 250dp rail width',
        (tester) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: HerdrScaffold(
                body: SizedBox(
                  width: 250,
                  child: Column(
                    children: [
                      const HerdrWorkspaceHeader(
                        key: Key('rail-ws-hdr'),
                        title: '#1 super-long-workspace-title',
                        contextText:
                            'very-long-hostname-identifier · feature/very-long',
                        compact: true,
                      ),
                      HerdrAgentRow(
                        key: const Key('rail-agent-row'),
                        tone: HerdrTone.danger,
                        name: 'claude-code-agent-alpha',
                        compact: true,
                        chips: const [
                          HerdrChip(
                            tone: HerdrTone.ok,
                            label: 'BUILD',
                            value: 'extremely-long-status-value',
                          ),
                          HerdrChip(
                            tone: HerdrTone.warn,
                            label: 'PR',
                            value: '#1234567890',
                          ),
                          HerdrChip(
                            tone: HerdrTone.accent,
                            label: 'TAG',
                            value: 'release-candidate-very-long',
                          ),
                        ],
                        subtitle: 'Waiting for approval',
                        onTap: () {},
                      ),
                      const HerdrChip(
                        key: Key('short-shrink-chip'),
                        tone: HerdrTone.neutral,
                        label: 'OFF',
                      ),
                      const HerdrCliRow(
                        key: Key('rail-cli-row'),
                        tone: HerdrTone.warn,
                        title: 'mac-studio-prod.tailnet',
                        leadingChips: [
                          HerdrChip(
                            tone: HerdrTone.ok,
                            label: 'LIVE',
                            value: 'super-long-status-token-one',
                          ),
                          HerdrChip(
                            tone: HerdrTone.warn,
                            label: 'AUTH',
                            value: 'super-long-status-token-two',
                          ),
                        ],
                      ),
                      const HerdrCliRow(
                        key: Key('rail-cli-short-title'),
                        tone: HerdrTone.ok,
                        title: 'API',
                        leadingChips: [
                          HerdrChip(tone: HerdrTone.ok, label: 'WORKFLOW'),
                          HerdrChip(tone: HerdrTone.accent, label: 'REV'),
                        ],
                      ),
                      const HerdrCliRow(
                        key: Key('rail-cli-mixed'),
                        tone: HerdrTone.ok,
                        title: 'API',
                        leadingChips: [
                          HerdrChip(
                            tone: HerdrTone.ok,
                            label: 'BUILD',
                            value: 'very-long-leading-value-1',
                          ),
                          HerdrChip(
                            tone: HerdrTone.warn,
                            label: 'AUTH',
                            value: 'very-long-leading-value-2',
                          ),
                        ],
                        trailingTitleChips: [
                          HerdrChip(
                            tone: HerdrTone.ok,
                            label: 'LIVE',
                            value: '12ms',
                          ),
                        ],
                      ),
                      const DefaultTextStyle(
                        style: TextStyle(letterSpacing: 2.0),
                        child: HerdrChip(
                          key: Key('letter-spaced-chip'),
                          tone: HerdrTone.ok,
                          label: 'BUILD',
                          value: 'ok',
                          maxWidth: 48,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

          expect(tester.takeException(), isNull);
          expect(
            tester.getSize(find.byKey(const Key('rail-ws-hdr'))).height,
            32,
          );
          expect(
            tester.getSize(find.byKey(const Key('rail-agent-row'))).height,
            44,
          );
          expect(
            tester.getSize(find.text('claude-code-agent-alpha')).width,
            greaterThan(32),
          );
          // Short chips shrink-wrap tightly (never padded to 128dp).
          expect(
            tester.getSize(find.byKey(const Key('short-shrink-chip'))).width,
            lessThan(50),
          );
          // Keys BUILD, PR, TAG inside 250dp HerdrAgentRow render untruncated.
          for (final keyText in const ['BUILD', 'PR', 'TAG']) {
            final para = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.byKey(const Key('rail-agent-row')),
                matching: find.text(keyText),
              ),
            );
            expect(
              para.didExceedMaxLines,
              isFalse,
              reason: 'Chip key $keyText must not truncate before value',
            );
          }
          // Short title "API" yields room so WORKFLOW and REV fit untruncated.
          for (final keyText in const ['WORKFLOW', 'REV', 'API']) {
            final para = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.byKey(const Key('rail-cli-short-title')),
                matching: find.text(keyText),
              ),
            );
            expect(para.didExceedMaxLines, isFalse);
          }
          // Leading long values yield so API + BUILD/AUTH/LIVE keys all fit.
          for (final keyText in const ['BUILD', 'AUTH', 'API', 'LIVE']) {
            final para = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.byKey(const Key('rail-cli-mixed')),
                matching: find.text(keyText),
              ),
            );
            expect(para.didExceedMaxLines, isFalse);
          }
          // HerdrCliRow with 2 wide leading chips still gives title >= 80dp.
          expect(
            tester.getSize(find.text('mac-studio-prod.tailnet')).width,
            greaterThanOrEqualTo(80),
          );

          // Inherited wordSpacing in Material bodyMedium is honored by the allocator:
          // in a 172dp row (149dp inner), "A B" and "C D" require ~48.5dp each
          // (109dp with gaps); without wordSpacing=8.0, allocator expects 93dp,
          // lets "Host" keep 50dp, and starves both chips to 43.5dp (<48.5dp).
          // With wordSpacing merged, "Host" yields to ~40dp so both keys fit.
          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('word-spaced-app'),
              theme: theme.copyWith(
                textTheme: theme.textTheme.copyWith(
                  bodyMedium: theme.textTheme.bodyMedium?.copyWith(
                    wordSpacing: 8.0,
                  ),
                ),
              ),
              home: const Scaffold(
                body: SizedBox(
                  width: 172,
                  child: HerdrCliRow(
                    key: Key('word-spaced-cli'),
                    tone: HerdrTone.neutral,
                    title: 'Host',
                    trailingTitleChips: [
                      HerdrChip(
                        tone: HerdrTone.ok,
                        label: 'A B',
                        value: 'long-1',
                      ),
                      HerdrChip(
                        tone: HerdrTone.warn,
                        label: 'C D',
                        value: 'long-2',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          for (final keyText in const ['A B', 'C D']) {
            final wordSpacedPara = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.byKey(const Key('word-spaced-cli')),
                matching: find.text(keyText),
              ),
            );
            expect(wordSpacedPara.text.style?.wordSpacing, 8.0);
            expect(wordSpacedPara.didExceedMaxLines, isFalse);
          }
        },
      );

      testWidgets(
        'HerdrModalDialog renders 2dp accent vs 3dp danger top rules, pins header/actions at 844x390, and falls back cleanly under 180dp keyboard inset',
        (tester) async {
          tester.view.physicalSize = const Size(844, 390);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          var confirmed = false;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Builder(
                builder: (context) => HerdrScaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        HerdrPrimaryButton(
                          label: 'Open Tall Modal',
                          onPressed: () {
                            HerdrModalDialog.show<void>(
                              context: context,
                              builder: (_) => HerdrModalDialog(
                                badgeTone: HerdrTone.warn,
                                badgeLabel: 'Tailscale SSH Check Mode',
                                title: 'Pinned Modal Title',
                                actions: [
                                  HerdrSecondaryButton(
                                    label: 'Action 1',
                                    onPressed: () {},
                                  ),
                                  HerdrSecondaryButton(
                                    label: 'Action 2',
                                    onPressed: () {},
                                  ),
                                  HerdrSecondaryButton(
                                    label: 'Action 3',
                                    onPressed: () {},
                                  ),
                                  HerdrPrimaryButton(
                                    label: 'Lowest Action',
                                    onPressed: () {
                                      confirmed = true;
                                      Navigator.of(context).pop();
                                    },
                                  ),
                                ],
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (var i = 0; i < 14; i++)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 8,
                                        ),
                                        child: Text('Body line $i'),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                        HerdrDangerButton(
                          label: 'Open Danger Modal',
                          onPressed: () {
                            HerdrModalDialog.show<void>(
                              context: context,
                              builder: (_) => HerdrModalDialog(
                                title: 'Destructive Confirm',
                                destructive: true,
                                actions: [
                                  HerdrSecondaryButton(
                                    label: 'Cancel',
                                    onPressed: () =>
                                        Navigator.of(context).pop(),
                                  ),
                                ],
                                child: const Text('Reset known hosts?'),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );

          // 1. Accent (2dp) rule + pinned header & actions at 844x390.
          await tester.tap(find.text('Open Tall Modal'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final accentRule = find.descendant(
            of: find.byType(HerdrModalDialog),
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.color == tokens.accent,
            ),
          );
          expect(tester.getSize(accentRule).height, 2.0);
          final titleFinder = find.text('Pinned Modal Title');
          final titlePara = tester.renderObject<RenderParagraph>(titleFinder);
          expect(
            titlePara.text.style?.decoration,
            anyOf(isNull, TextDecoration.none),
          );
          final titleBeforeScroll = tester.getRect(titleFinder);
          final lowestBtnRect = tester.getRect(find.text('Lowest Action'));
          expect(lowestBtnRect.bottom, lessThanOrEqualTo(390));

          await tester.drag(find.text('Body line 0'), const Offset(0, -150));
          await tester.pumpAndSettle();
          expect(
            tester.getRect(find.text('Pinned Modal Title')),
            titleBeforeScroll,
          );

          await tester.tap(find.text('Lowest Action'));
          await tester.pumpAndSettle();
          expect(confirmed, isTrue);

          // 2. Destructive (3dp danger) rule even without badge, and Dialog
          // has no outer top border overlapping the 2dp/3dp top rule.
          await tester.tap(find.text('Open Danger Modal'));
          await tester.pumpAndSettle();
          final dialogWidget = tester.widget<Dialog>(find.byType(Dialog));
          expect(
            (dialogWidget.shape! as RoundedRectangleBorder).side,
            BorderSide.none,
          );
          final dangerRule = find.descendant(
            of: find.byType(HerdrModalDialog),
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.color == tokens.danger,
            ),
          );
          expect(tester.getSize(dangerRule).height, 3.0);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();

          // 3. Landscape 844x390 + 180dp keyboard bottom inset: unified scroll keeps
          // body & Lowest Action reachable with zero overflow.
          tester.view.viewInsets = const FakeViewPadding(bottom: 180);
          await tester.tap(find.text('Open Tall Modal'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('Body line 0'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('Lowest Action'),
            80,
            scrollable: find.descendant(
              of: find.byType(HerdrModalDialog),
              matching: find.byType(Scrollable),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            tester.getRect(find.text('Lowest Action')).bottom,
            lessThanOrEqualTo(210),
          );
          await tester.tap(find.text('Lowest Action'));
          await tester.pumpAndSettle();

          // 4. Narrow 320x510 AND 390x560 phones with 180dp inset + 2x textScale
          // on realistic host-key mismatch dialog: full badge fits without ellipsis
          // and BOTH Cancel & Replace actions scroll into view cleanly.
          tester.platformDispatcher.textScaleFactorTestValue = 2.0;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          for (final viewport in const [Size(320, 510), Size(390, 560)]) {
            tester.view.physicalSize = viewport;
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: Builder(
                  builder: (ctx) => HerdrScaffold(
                    body: Center(
                      child: HerdrPrimaryButton(
                        label: 'Open 2x Modal',
                        onPressed: () {
                          HerdrModalDialog.show<void>(
                            context: ctx,
                            builder: (_) => HerdrModalDialog(
                              badgeTone: HerdrTone.danger,
                              badgeLabel: 'Security Warning • Key Changed',
                              title: 'Remote Host Key Changed!',
                              actions: [
                                HerdrPrimaryButton(
                                  label: 'Cancel (Keep Existing Pin)',
                                  onPressed: () => Navigator.of(ctx).pop(),
                                ),
                                HerdrDangerOutlineButton(
                                  label: 'Replace & Trust New Key',
                                  onPressed: () {},
                                ),
                              ],
                              child: const Text('Fingerprint details'),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.tap(find.text('Open 2x Modal'));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            final badgePara = tester.renderObject<RenderParagraph>(
              find.text('Security Warning • Key Changed'),
            );
            expect(badgePara.didExceedMaxLines, isFalse);
            final maxVisibleBottom = viewport.height - 180.0;
            for (final actionLabel in const [
              'Cancel (Keep Existing Pin)',
              'Replace & Trust New Key',
            ]) {
              await tester.scrollUntilVisible(
                find.text(actionLabel),
                80,
                scrollable: find.descendant(
                  of: find.byType(HerdrModalDialog),
                  matching: find.byType(Scrollable),
                ),
              );
              await tester.pumpAndSettle();
              expect(
                tester.getRect(find.text(actionLabel)).bottom,
                lessThanOrEqualTo(maxVisibleBottom),
              );
            }
            await tester.tap(find.text('Cancel (Keep Existing Pin)'));
            await tester.pumpAndSettle();
            expect(find.byType(HerdrModalDialog), findsNothing);
          }
        },
      );

      testWidgets(
        'HerdrBottomSheet paints visible 2dp accent / 3dp danger top rules above header and dismisses above and beside sheet at 844x390',
        (tester) async {
          tester.view.physicalSize = const Size(844, 390);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Builder(
                builder: (context) => HerdrScaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        HerdrPrimaryButton(
                          label: 'Open Sheet',
                          onPressed: () {
                            HerdrBottomSheet.show<void>(
                              context: context,
                              isDismissible: true,
                              builder: (_) => HerdrBottomSheet(
                                header: const HerdrSectionHeader(
                                  title: 'WORKSPACE #1 api',
                                  compact: true,
                                ),
                                body: Column(
                                  children: [
                                    for (var i = 0; i < 12; i++)
                                      HerdrAgentRow(
                                        tone: HerdrTone.ok,
                                        name: 'agent-$i',
                                        compact: true,
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                        HerdrDangerButton(
                          label: 'Open Danger Sheet',
                          onPressed: () {
                            HerdrBottomSheet.show<void>(
                              context: context,
                              isDismissible: true,
                              builder: (_) => const HerdrBottomSheet(
                                dangerAccent: true,
                                header: HerdrSectionHeader(
                                  title: 'DANGER SHEET',
                                  compact: true,
                                ),
                                body: Text('Inspect blocked agents'),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('Open Sheet'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          // 2dp accent rule sits ABOVE HerdrSectionHeader (never covered by it).
          final accentRule = find.descendant(
            of: find.byType(HerdrBottomSheet),
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.color == tokens.accent,
            ),
          );
          final accentRuleRect = tester.getRect(accentRule);
          final headerRect = tester.getRect(find.byType(HerdrSectionHeader));
          expect(accentRuleRect.height, 2.0);
          expect(accentRuleRect.bottom, lessThanOrEqualTo(headerRect.top));

          await tester.scrollUntilVisible(
            find.text('agent-11'),
            100,
            scrollable: find.descendant(
              of: find.byType(HerdrBottomSheet),
              matching: find.byType(Scrollable),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('agent-11'), findsOneWidget);

          // Scrim tap immediately BESIDE the 620dp sheet dismisses cleanly.
          final sheetRect = tester.getRect(find.byType(HerdrBottomSheet));
          expect(sheetRect.width, 620.0);
          await tester.tapAt(Offset(sheetRect.left - 8, sheetRect.center.dy));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBottomSheet), findsNothing);

          // Open danger sheet -> 3dp danger rule above header + scrim tap above.
          await tester.tap(find.text('Open Danger Sheet'));
          await tester.pumpAndSettle();
          final dangerRule = find.descendant(
            of: find.byType(HerdrBottomSheet),
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.color == tokens.danger,
            ),
          );
          final dangerRuleRect = tester.getRect(dangerRule);
          expect(dangerRuleRect.height, 3.0);
          expect(
            dangerRuleRect.bottom,
            lessThanOrEqualTo(
              tester.getRect(find.byType(HerdrSectionHeader)).top,
            ),
          );
          await tester.tapAt(const Offset(422, 10));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBottomSheet), findsNothing);

          // Custom show(maxWidth: 720) paints sheet & header at full 720dp on 900dp
          // viewport even when constructor specifies maxWidth: 620, and side scrim dismisses.
          tester.view.physicalSize = const Size(900, 600);
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Builder(
                builder: (ctx) => HerdrScaffold(
                  body: Center(
                    child: HerdrPrimaryButton(
                      label: 'Open Wide Sheet',
                      onPressed: () {
                        HerdrBottomSheet.show<void>(
                          context: ctx,
                          maxWidth: 720,
                          builder: (_) => const HerdrBottomSheet(
                            maxWidth: 620,
                            header: HerdrSectionHeader(title: 'WIDE SHEET'),
                            body: Text('Custom width'),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Wide Sheet'));
          await tester.pumpAndSettle();
          final paintedRule = find.descendant(
            of: find.byType(HerdrBottomSheet),
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.color == tokens.accent,
            ),
          );
          expect(tester.getSize(paintedRule).width, 720.0);
          expect(tester.getSize(find.byType(HerdrSectionHeader)).width, 720.0);
          await tester.tapAt(const Offset(80, 560));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrBottomSheet), findsNothing);
        },
      );

      testWidgets(
        'NAV-P5 primitives: HerdrAgentIcon, HerdrHostPathButton, HerdrEntitySwitchBar, HerdrSectionHeader variants, HerdrKeyValueList, and HerdrTopSheet flush scrim/alignment/dismissal',
        (tester) async {
          tester.view.physicalSize = const Size(390, 780);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          var selectedRight = false;
          var pathTapped = false;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: HerdrScaffold(
                appBar: HerdrTopBar(
                  leading: [
                    HerdrHostPathButton(
                      hostName: 'super-long-host-name-exceeding-76dp',
                      onPressed: () => pathTapped = true,
                    ),
                  ],
                  middle: const SizedBox.shrink(),
                  trailing: [
                    Builder(
                      builder: (ctx) => HerdrTopBarCellButton(
                        label: '!1',
                        onPressed: () {
                          HerdrTopSheet.show<void>(
                            context: ctx,
                            alignment: HerdrTopSheetAlignment.end,
                            builder: (_) => const HerdrTopSheet(
                              dangerAccent: true,
                              alignment: HerdrTopSheetAlignment.end,
                              header: HerdrSectionHeader(
                                title: 'BLOCKED TRIAGE',
                                variant: HerdrSectionHeaderVariant.sheetTitle,
                                tone: HerdrTone.danger,
                              ),
                              body: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  HerdrSectionHeader(
                                    title: 'WORKTREE & SESSION',
                                    variant: HerdrSectionHeaderVariant.section,
                                  ),
                                  HerdrKeyValueList(
                                    rows: [
                                      HerdrKeyValueRow(
                                        label: 'Repo',
                                        value: 'herdr-anywhere',
                                      ),
                                      HerdrKeyValueRow(
                                        label: 'Session',
                                        value: 'default',
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
                body: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    HerdrEntitySwitchBar(
                      leftLabel: 'AGENTS (0)',
                      rightLabel: 'SHELLS (0)',
                      leftActive: !selectedRight,
                      onSelectLeft: () {},
                      onSelectRight: () => selectedRight = true,
                    ),
                    const Row(
                      children: [
                        HerdrAgentIcon(glyph: HerdrAgentGlyph.claude),
                        HerdrAgentIcon(glyph: HerdrAgentGlyph.codex),
                        HerdrAgentIcon(glyph: HerdrAgentGlyph.agy),
                        HerdrAgentIcon(glyph: HerdrAgentGlyph.generic),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byType(HerdrAgentIcon), findsNWidgets(4));
          expect(tester.getSize(find.byType(HerdrHostPathButton)).height, 40);
          expect(tester.getSize(find.byType(HerdrEntitySwitchBar)).height, 40);

          // Both switch segments remain interactive even at (0).
          await tester.tap(find.text('SHELLS (0)'));
          await tester.pumpAndSettle();
          expect(selectedRight, isTrue);

          await tester.tap(find.byType(HerdrHostPathButton));
          await tester.pumpAndSettle();
          expect(pathTapped, isTrue);

          // Open HerdrTopSheet: starts flush at top = 40dp (gap === 0), 2px bottom danger rule.
          await tester.tap(find.text('!1'));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          expect(tester.getRect(find.byType(HerdrTopSheet)).top, 40.0);
          expect(tester.getRect(find.byType(HerdrTopSheet)).width, 390.0);
          expect(find.text('WORKTREE & SESSION'), findsOneWidget);
          expect(find.text('herdr-anywhere'), findsOneWidget);

          // Tapping anywhere on HerdrTopBar cleanly pops HerdrTopSheet via transparent barrier.
          await tester.tapAt(const Offset(30, 18));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsNothing);

          // At >= 600dp, end alignment constrains width to <= 440dp and right-aligns.
          tester.view.physicalSize = const Size(844, 390);
          await tester.pumpAndSettle();
          await tester.tap(find.text('!1'));
          await tester.pumpAndSettle();
          final wideSheetRect = tester.getRect(find.byType(HerdrTopSheet));
          expect(wideSheetRect.top, 32.0);
          expect(wideSheetRect.width, lessThanOrEqualTo(440.0));
          expect(wideSheetRect.right, 844.0);
          await tester.tapAt(const Offset(100, 120));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsNothing);
        },
      );

      testWidgets(
        'NAV-P6 primitives: Landscape 32dp/40dp/44dp density, 48dp segmented/select across viewports, HerdrFooterBar, HerdrFormSection, HerdrActionCue, and 1.6x modal scroll',
        (tester) async {
          tester.view.physicalSize = const Size(844, 390);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          var bannerTapped = false;
          var closeTapped = false;
          var cancelTapped = false;

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Builder(
                builder: (ctx) => HerdrScaffold(
                  appBar: HerdrTopBar(
                    compact: true,
                    leading: [
                      HerdrHostPathButton(
                        hostName: 'all',
                        compact: true,
                        onPressed: () {},
                      ),
                    ],
                  ),
                  body: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        HerdrSectionHeader(
                          title: 'SHEET HEADER',
                          compact: true,
                          onClose: () => closeTapped = true,
                        ),
                        HerdrBanner(
                          tone: HerdrTone.warn,
                          title: 'SYNCING SNAPSHOT',
                          message: 'Refreshing workspace state',
                          onTap: () => bannerTapped = true,
                          trailing: const HerdrActionCue(
                            label: 'DETAILS ›',
                            accent: true,
                          ),
                        ),
                        HerdrFormSection(
                          title: 'CONNECTION',
                          children: [
                            HerdrSegmentedControl(
                              labels: const ['TAILSCALE', 'PASSWORD', 'KEY'],
                              selectedIndex: 2,
                              onChanged: (_) {},
                            ),
                            HerdrSelectField(
                              label: 'Key',
                              value: 'ed25519-main',
                              onPressed: () {},
                            ),
                            const HerdrTextField(
                              key: Key('p6-passphrase'),
                              label: 'Passphrase',
                              required: true,
                              trailingTag: 'FIXED',
                              allowVisibilityToggle: true,
                            ),
                            HerdrSwitch(
                              key: const Key('p6-switch'),
                              title: 'Auto-connect',
                              value: true,
                              onChanged: (_) {},
                            ),
                            const HerdrCollapsibleSection(
                              key: Key('p6-collapsible'),
                              title: 'ADVANCED',
                              subtitle: 'Custom socket path',
                              child: Text('Body'),
                            ),
                          ],
                        ),
                        const HerdrCliRow(
                          key: Key('p6-cli-row'),
                          tone: HerdrTone.ok,
                          leadingDot: true,
                          title: '3-line overflow safety host',
                          meta: 'user@host.tailnet.ts.net:22 │ herdr 0.9.0',
                          subtitle: 'Secondary diagnostic line that could wrap cleanly in narrow rails',
                        ),
                        HerdrFooterBar(
                          maxContentWidth: 532,
                          safeAreaBottom: false,
                          actions: [
                            HerdrSecondaryButton(
                              key: const Key('p6-footer-1'),
                              label: 'A1',
                              onPressed: () {},
                            ),
                            HerdrSecondaryButton(
                              key: const Key('p6-footer-2'),
                              label: 'A2',
                              onPressed: () {},
                            ),
                            HerdrPrimaryButton(
                              key: const Key('p6-footer-3'),
                              label: 'ODD FULL WIDTH',
                              onPressed: () {
                                HerdrModalDialog.show<void>(
                                  context: ctx,
                                  builder: (_) => HerdrModalDialog(
                                    title: 'Trust Host Fingerprint?',
                                    actions: [
                                      HerdrSecondaryButton(
                                        label: 'CANCEL',
                                        onPressed: () {
                                          cancelTapped = true;
                                          Navigator.of(ctx).pop();
                                        },
                                      ),
                                      HerdrPrimaryButton(
                                        label: 'VERIFY AND TRUST NEW KEY',
                                        onPressed: () {},
                                      ),
                                    ],
                                    child: const Text('SHA256:abcdef123456'),
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Landscape 3-tier heights: buttons 32dp, single-line text field 32dp,
          // SHOW/HIDE 48x32dp, collapsible 32dp, switch 40dp, HerdrCliRow >= 44dp,
          // HerdrSegmentedControl & HerdrSelectField stay 48dp.
          expect(
            tester.getSize(find.byKey(const Key('p6-footer-1'))).height,
            32,
          );
          final passFieldRect = tester.getSize(
            find.descendant(
              of: find.byKey(const Key('p6-passphrase')),
              matching: find.byType(TextFormField),
            ),
          );
          expect(passFieldRect.height, 32);
          final showBtnSize = tester.getSize(
            find.descendant(
              of: find.byKey(const Key('p6-passphrase')),
              matching: find.widgetWithText(TextButton, 'SHOW'),
            ),
          );
          expect(showBtnSize.width, greaterThanOrEqualTo(48));
          expect(showBtnSize.height, 32);
          expect(tester.getSize(find.byKey(const Key('p6-switch'))).height, 40);
          expect(
            tester
                .getSize(
                  find.descendant(
                    of: find.byKey(const Key('p6-collapsible')),
                    matching: find.byType(InkWell),
                  ),
                )
                .height,
            32,
          );
          expect(
            tester.getSize(find.byKey(const Key('p6-cli-row'))).height,
            greaterThanOrEqualTo(44),
          );
          expect(
            tester.getSize(find.byType(HerdrSegmentedControl)).height,
            greaterThanOrEqualTo(48),
          );
          expect(
            tester.getSize(find.byType(HerdrSelectField)).height,
            greaterThanOrEqualTo(48),
          );

          // HerdrFooterBar odd trailing button spans full constrained row width (<= 532dp).
          final footer1Rect = tester.getRect(
            find.byKey(const Key('p6-footer-1')),
          );
          final footer2Rect = tester.getRect(
            find.byKey(const Key('p6-footer-2')),
          );
          final footer3Rect = tester.getRect(
            find.byKey(const Key('p6-footer-3')),
          );
          expect(footer3Rect.left, footer1Rect.left);
          expect(footer3Rect.right, footer2Rect.right);
          expect(footer3Rect.width, lessThanOrEqualTo(532));

          // Actionable banner + HerdrActionCue + flush section close button.
          await tester.tap(find.text('DETAILS ›'));
          await tester.tap(find.text('×'));
          expect(bannerTapped, isTrue);
          expect(closeTapped, isTrue);

          // Modal 1.6x scaled text wrapping + unified scroll keeps CANCEL reachable.
          tester.platformDispatcher.textScaleFactorTestValue = 1.6;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.ensureVisible(find.byKey(const Key('p6-footer-3')));
          await tester.tap(find.byKey(const Key('p6-footer-3')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.scrollUntilVisible(
            find.text('CANCEL'),
            60,
            scrollable: find.descendant(
              of: find.byType(HerdrModalDialog),
              matching: find.byType(Scrollable),
            ),
          );
          await tester.tap(find.text('CANCEL'));
          await tester.pumpAndSettle();
          expect(cancelTapped, isTrue);
          expect(find.byType(HerdrModalDialog), findsNothing);
        },
      );
    });
  }

  group('Bundled OFL fonts, assets, LicenseRegistry, and NOTICE', () {
    test('bundled static Inter & JetBrains Mono weights are <= 500 KB and NOTICE/pubspec match', () {
      final fontFiles = <String>[
        'assets/fonts/Inter-Regular.ttf',
        'assets/fonts/Inter-Medium.ttf',
        'assets/fonts/Inter-SemiBold.ttf',
        'assets/fonts/Inter-Bold.ttf',
        'assets/fonts/JetBrainsMonoNL-Regular.ttf',
        'assets/fonts/JetBrainsMonoNL-Medium.ttf',
        'assets/fonts/JetBrainsMonoNL-SemiBold.ttf',
        'assets/fonts/JetBrainsMonoNL-Bold.ttf',
        'assets/fonts/OFL-Inter.txt',
        'assets/fonts/OFL-JetBrainsMono.txt',
      ];
      for (final rel in fontFiles) {
        final f = File(rel);
        expect(f.existsSync(), isTrue, reason: '$rel must exist');
        expect(
          f.lengthSync(),
          lessThanOrEqualTo(500 * 1024),
          reason: '$rel exceeds 500 KB limit',
        );
      }

      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('assets/fonts/OFL-Inter.txt'));
      expect(pubspec, contains('assets/fonts/OFL-JetBrainsMono.txt'));

      final expectedFonts = <({String family, String asset, int weight})>[
        (family: 'Inter', asset: 'assets/fonts/Inter-Regular.ttf', weight: 400),
        (family: 'Inter', asset: 'assets/fonts/Inter-Medium.ttf', weight: 500),
        (
          family: 'Inter',
          asset: 'assets/fonts/Inter-SemiBold.ttf',
          weight: 600,
        ),
        (family: 'Inter', asset: 'assets/fonts/Inter-Bold.ttf', weight: 700),
        (
          family: 'JetBrains Mono',
          asset: 'assets/fonts/JetBrainsMonoNL-Regular.ttf',
          weight: 400,
        ),
        (
          family: 'JetBrains Mono',
          asset: 'assets/fonts/JetBrainsMonoNL-Medium.ttf',
          weight: 500,
        ),
        (
          family: 'JetBrains Mono',
          asset: 'assets/fonts/JetBrainsMonoNL-SemiBold.ttf',
          weight: 600,
        ),
        (
          family: 'JetBrains Mono',
          asset: 'assets/fonts/JetBrainsMonoNL-Bold.ttf',
          weight: 700,
        ),
      ];
      for (final entry in expectedFonts) {
        expect(
          RegExp(
            'family:\\s*${RegExp.escape(entry.family)}[\\s\\S]*?asset:\\s*${RegExp.escape(entry.asset)}\\s+weight:\\s*${entry.weight}',
          ).hasMatch(pubspec),
          isTrue,
          reason: 'Missing or mismatched pubspec font entry for $entry',
        );
      }

      final notice = File('../NOTICE').readAsStringSync();
      expect(notice, contains('Inter Font Family'));
      expect(notice, contains('JetBrains Mono Font Family'));
      expect(notice, contains('SIL Open Font License, Version 1.1'));
    });

    testWidgets(
      'OFL-*.txt assets load via rootBundle and LicenseRegistry registers Inter & JetBrains Mono',
      (tester) async {
        registerBundledFontLicenses();
        final interText = await rootBundle.loadString(
          'assets/fonts/OFL-Inter.txt',
        );
        final jbText = await rootBundle.loadString(
          'assets/fonts/OFL-JetBrainsMono.txt',
        );
        expect(interText, contains('SIL OPEN FONT LICENSE Version 1.1'));
        expect(jbText, contains('SIL OPEN FONT LICENSE Version 1.1'));

        final entries = await LicenseRegistry.licenses.toList();
        final interRegistered = entries.any(
          (e) =>
              e.packages.contains('Inter') &&
              e.paragraphs.any((p) => p.text.contains('The Inter Project')),
        );
        final jbRegistered = entries.any(
          (e) =>
              e.packages.contains('JetBrains Mono') &&
              e.paragraphs.any(
                (p) => p.text.contains('The JetBrains Mono Project'),
              ),
        );
        expect(interRegistered, isTrue);
        expect(jbRegistered, isTrue);
      },
    );
  });
}
