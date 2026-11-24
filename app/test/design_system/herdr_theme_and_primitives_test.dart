import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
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
        expect(dark.bg.toARGB32(), 0xFF0B1118);
        expect(dark.surface.toARGB32(), 0xFF131D29);
        expect(dark.surfaceElevated.toARGB32(), 0xFF1A2636);
        expect(dark.fg.toARGB32(), 0xFFE6EDF3);
        expect(dark.muted.toARGB32(), 0xFF8B9BAB);
        expect(dark.border.toARGB32(), 0xFF263547);
        expect(dark.accent.toARGB32(), 0xFF14B8A6);
        expect(dark.accentFg.toARGB32(), 0xFF042F2E);
        expect(dark.ok.toARGB32(), 0xFF22C55E);
        expect(dark.okBg.toARGB32(), 0x1F22C55E);
        expect(dark.warn.toARGB32(), 0xFFF59E0B);
        expect(dark.warnBg.toARGB32(), 0x1FF59E0B);
        expect(dark.danger.toARGB32(), 0xFFF05252);
        expect(dark.dangerFg.toARGB32(), 0xFF140505);
        expect(dark.dangerBg.toARGB32(), 0x1FF05252);
        expect(dark.neutralBg.toARGB32(), 0x2464748B);

        final light = HerdrThemeTokens.light();
        expect(light.bg.toARGB32(), 0xFFF3F6FA);
        expect(light.surface.toARGB32(), 0xFFFFFFFF);
        expect(light.surfaceElevated.toARGB32(), 0xFFF8FAFC);
        expect(light.fg.toARGB32(), 0xFF14202B);
        expect(light.muted.toARGB32(), 0xFF526273);
        expect(light.border.toARGB32(), 0xFFD4DDE7);
        expect(light.accent.toARGB32(), 0xFF0F766E);
        expect(light.accentFg.toARGB32(), 0xFFFFFFFF);
        expect(light.ok.toARGB32(), 0xFF15803D);
        expect(light.okBg.toARGB32(), 0x1A16A34A);
        expect(light.warn.toARGB32(), 0xFFB45309);
        expect(light.warnBg.toARGB32(), 0x1AD97706);
        expect(light.danger.toARGB32(), 0xFFC81E1E);
        expect(light.dangerFg.toARGB32(), 0xFFFFFFFF);
        expect(light.dangerBg.toARGB32(), 0x1ADC2626);
        expect(light.neutralBg.toARGB32(), 0x1A64748B);

        for (final tokens in [dark, light]) {
          expect(tokens.radiusCard, 14);
          expect(tokens.radiusBanner, 12);
          expect(tokens.radiusControl, 10);
          expect(tokens.radiusControlCompact, 8);
          expect(tokens.radiusModal, 18);
          expect(tokens.radiusPill, 999);
          expect(tokens.monoBody.fontSize, 12);
          expect(tokens.monoBody.fontFamily, 'monospace');
          expect(tokens.monoBody.fontFamilyFallback, const [
            'SF Mono',
            'Menlo',
            'Roboto Mono',
            'Courier New',
          ]);
          expect(tokens.monoBox.fontSize, 12);
          expect(tokens.monoBox.fontFamily, 'monospace');
          expect(tokens.monoBox.fontFamilyFallback, const [
            'SF Mono',
            'Menlo',
            'Roboto Mono',
            'Courier New',
          ]);
        }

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
          expect(selectable.style?.fontFamily, 'monospace');
          expect(find.text('Herdr Version'), findsOneWidget);
          expect(find.text('0.9.0'), findsOneWidget);
          final monoTarget = tester.widget<Text>(
            find.text('alexis@mbp.ts.net:22'),
          );
          expect(monoTarget.style?.fontFamily, 'monospace');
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

          // Verify >= 48x48dp on actual interactive widgets.
          for (final key in [
            'btn-primary',
            'btn-primary-compact',
            'btn-secondary',
            'btn-danger',
            'btn-danger-outline',
            'btn-icon',
          ]) {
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
              greaterThanOrEqualTo(48),
              reason: '$key height < 48 in $mode',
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
        'Desktop platform density still preserves >=48x48dp compact button targets',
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

          for (final key in [
            'desk-primary',
            'desk-secondary',
            'desk-danger',
            'desk-outline',
            'desk-icon',
          ]) {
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
            expect(size.height, greaterThanOrEqualTo(48));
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

          // Switch touch target >= 48x48dp and single focus stop.
          final switchRowInkWell = find.descendant(
            of: find.byKey(const Key('auto-connect-switch')),
            matching: find.byType(InkWell),
          );
          final switchWidget = find.descendant(
            of: find.byKey(const Key('auto-connect-switch')),
            matching: find.byType(Switch),
          );
          expect(
            tester.getSize(switchRowInkWell).height,
            greaterThanOrEqualTo(48),
          );
          expect(tester.getSize(switchWidget).height, greaterThanOrEqualTo(48));
          expect(tester.getSize(switchWidget).width, greaterThanOrEqualTo(48));
          expect(
            tester.widget<InkWell>(switchRowInkWell).canRequestFocus,
            isFalse,
          );

          await tester.tap(switchRowInkWell);
          await tester.pump();
          expect(switchValue, isTrue);

          // Collapsible section header >= 48x48dp, preserves field state & validation.
          expect(find.text('Custom Socket Path'), findsNothing);
          final headerInkWell = find.descendant(
            of: find.byKey(const Key('advanced-section')),
            matching: find.byType(InkWell),
          );
          final headerSize = tester.getSize(headerInkWell);
          expect(headerSize.width, greaterThanOrEqualTo(48));
          expect(headerSize.height, greaterThanOrEqualTo(48));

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
            expect(size.height, greaterThanOrEqualTo(48));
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
    });
  }
}
