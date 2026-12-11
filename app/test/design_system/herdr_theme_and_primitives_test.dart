import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show ByteData;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart'
    show RenderParagraph, RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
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

/// Loads the bundled static Inter / JetBrains Mono weights so layout and ink
/// measurements use the real metrics instead of the test font's 1em squares.
Future<void> _loadBundledFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = await File('assets/fonts/$f').readAsBytes();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  await load('Inter', [
    'Inter-Regular.ttf',
    'Inter-Medium.ttf',
    'Inter-SemiBold.ttf',
    'Inter-Bold.ttf',
  ]);
  // The Material Icons glyphs (HerdrIcon) come from the SDK's font artifact.
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    final otf = File(
      '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (otf.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(otf.readAsBytesSync())));
      await loader.load();
    }
  }
  await load('JetBrains Mono', [
    'JetBrainsMonoNL-Regular.ttf',
    'JetBrainsMonoNL-Medium.ttf',
    'JetBrainsMonoNL-SemiBold.ttf',
    'JetBrainsMonoNL-Bold.ttf',
  ]);
}

const _viewports = <Size>[
  Size(390, 780),
  Size(768, 1024),
  Size(844, 390),
  Size(1024, 768),
];

Future<void> _pumpAt(
  WidgetTester tester,
  ThemeData theme,
  Size size,
  Widget home,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: theme, home: home));
  await tester.pump();
}

/// Ink bounds (in dp) of [child] drawn dark on white at [pixelRatio].
Future<Size> _inkBounds(
  WidgetTester tester,
  ThemeData theme,
  Widget child,
  double pixelRatio, {
  bool black = false,
}) async {
  final key = GlobalKey();
  tester.view.physicalSize = const Size(200, 200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: HerdrTheme.light(),
      home: Scaffold(
        backgroundColor: const Color(0xFFFFFFFF),
        body: Center(
          child: RepaintBoundary(
            key: key,
            child: ColoredBox(
              color: const Color(0xFFFFFFFF),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: IconTheme(
                  data: const IconThemeData(color: Color(0xFF000000)),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  final size = await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    final data = (await image.toByteData())!;
    var minX = image.width, minY = image.height, maxX = -1, maxY = -1;
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        final i = (y * image.width + x) * 4;
        final lum =
            (data.getUint8(i) + data.getUint8(i + 1) + data.getUint8(i + 2)) /
            3;
        if (lum < 128) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    image.dispose();
    expect(
      maxX,
      greaterThanOrEqualTo(0),
      reason: 'nothing drawn (font missing?)',
    );
    return Size((maxX - minX + 1) / pixelRatio, (maxY - minY + 1) / pixelRatio);
  });
  return size!;
}

void main() {
  setUpAll(_loadBundledFonts);

  group('HerdrEntitySwitchBar underline', () {
    const motionSettings = {
      'motion on': FakeAccessibilityFeatures(),
      'Android Remove animations': FakeAccessibilityFeatures(
        disableAnimations: true,
      ),
      'iOS Reduce Motion': FakeAccessibilityFeatures(reduceMotion: true),
    };
    for (final theme in [HerdrTheme.light(), HerdrTheme.dark()]) {
      for (final entry in motionSettings.entries) {
        testWidgets('${theme.brightness.name} with ${entry.key}', (
          tester,
        ) async {
          final dispatcher = tester.platformDispatcher;
          dispatcher.accessibilityFeaturesTestValue = entry.value;
          addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
          const barWidth = 240.0;
          const segmentWidth = barWidth / 2;
          final boundaryKey = GlobalKey();
          var leftActive = true;
          await tester.pumpWidget(
            _wrapWithTheme(
              theme,
              Align(
                alignment: Alignment.topLeft,
                child: RepaintBoundary(
                  key: boundaryKey,
                  child: SizedBox(
                    width: barWidth,
                    child: StatefulBuilder(
                      builder: (context, setState) => HerdrEntitySwitchBar(
                        leftLabel: 'AGENTS (1)',
                        rightLabel: 'SHELLS (0)',
                        leftActive: leftActive,
                        onSelectLeft: () => setState(() => leftActive = true),
                        onSelectRight: () => setState(() => leftActive = false),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          Future<void> expectUnderline(double left) async {
            final context = boundaryKey.currentContext!;
            final accent = context.herdrTheme.accent.toARGB32() & 0xFFFFFF;
            final capture = (await tester.runAsync(() async {
              final boundary =
                  context.findRenderObject()! as RenderRepaintBoundary;
              final image = await boundary.toImage();
              try {
                return (
                  data: (await image.toByteData())!,
                  width: image.width,
                  height: image.height,
                );
              } finally {
                image.dispose();
              }
            }))!;
            bool isAccent(int x, int y) =>
                capture.data.getUint32((y * capture.width + x) * 4) >> 8 ==
                accent;

            // The underline occupies the two pixel rows above the bar's hairline.
            final y = capture.height - 2;
            final accentXs = [
              for (var x = 0; x < capture.width; x++)
                if (isAccent(x, y)) x,
            ];
            expect(accentXs, isNotEmpty);
            expect(accentXs.first, closeTo(left, 1));
            expect(accentXs.last + 1, closeTo(left + segmentWidth, 1));
            final centerX = (left + segmentWidth / 2).round();
            expect(isAccent(centerX, y - 1), isTrue);
            expect(isAccent(centerX, y - 2), isFalse);
          }

          final instant =
              entry.value.disableAnimations || entry.value.reduceMotion;
          await expectUnderline(0);
          await tester.tap(find.text('SHELLS (0)'));
          await tester.pump();
          await expectUnderline(instant ? segmentWidth : 0);

          if (!instant) {
            await tester.pump(const Duration(milliseconds: 70));
            await expectUnderline(segmentWidth * Curves.easeOut.transform(0.5));
            await tester.pump(const Duration(milliseconds: 70));
            await expectUnderline(segmentWidth);

            await tester.tap(find.text('AGENTS (1)'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 70));
            await expectUnderline(
              segmentWidth * (1 - Curves.easeOut.transform(0.5)),
            );

            dispatcher.accessibilityFeaturesTestValue =
                const FakeAccessibilityFeatures(reduceMotion: true);
            await tester.pump();
            await expectUnderline(0);
          }
        });
      }
    }
  });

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
          expect(tokens.monoBody.fontSize, 13);
          expect(tokens.monoBody.fontFamily, HerdrTypography.monoFamily);
          expect(
            tokens.monoBody.fontFeatures,
            HerdrTypography.disableLigatures,
          );
          expect(tokens.monoBox.fontSize, 13);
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
          expect(find.byIcon(HerdrIconName.chevronDown.data), findsOneWidget);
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
        'HerdrScaffold and HerdrTopBar render token colors, centered title and cells',
        (tester) async {
          var backTapped = false;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: HerdrScaffold(
                appBar: HerdrTopBar(
                  leading: [
                    HerdrBackButton(onPressed: () => backTapped = true),
                  ],
                  title: const HerdrBarTitle('HOSTS (2)'),
                  trailing: [HerdrPopoverButton(label: '!2', onPressed: () {})],
                ),
                body: const Center(child: Text('Body')),
              ),
            ),
          );

          final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
          expect(scaffold.backgroundColor, tokens.bg);
          expect(find.text('HOSTS (2)'), findsOneWidget);
          await tester.tap(find.byType(HerdrBackButton));
          expect(backTapped, isTrue);
        },
      );

      for (final (compact, height) in [(true, 32.0), (false, 40.0)]) {
        testWidgets(
          'workspace title measures both lines between wide cells at ${height.toInt()}dp',
          (tester) async {
            const host = 'long-workspace-host.example';
            const label = '#123 a long workspace label';
            final title = find.byType(HerdrWorkspaceTitle);
            final back = find.byType(HerdrBackButton);
            final triage = find.byType(HerdrPopoverButton);

            Future<void> pumpBar(double width) async {
              await tester.pumpWidget(
                _wrapWithTheme(
                  theme,
                  Center(
                    child: SizedBox(
                      width: width,
                      child: HerdrTopBar(
                        compact: compact,
                        leading: [HerdrBackButton(onPressed: () {})],
                        title: const HerdrWorkspaceTitle(
                          host: host,
                          workspace: label,
                        ),
                        trailing: [
                          HerdrPopoverButton(
                            label: '!123456789',
                            onPressed: () {},
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
            }

            bool clipped(String label) => tester
                .renderObject<RenderParagraph>(find.text(label))
                .didExceedMaxLines;
            void expectClearOfCells() {
              expect(
                tester.getRect(title).left,
                greaterThan(tester.getRect(back).right),
              );
              expect(
                tester.getRect(title).right,
                lessThan(tester.getRect(triage).left),
              );
            }

            await pumpBar(460);
            expect(tester.getSize(find.byType(HerdrTopBar)).height, height);
            expect(clipped(host), isFalse);
            expect(clipped(label), isFalse);
            expectClearOfCells();
            expect(
              tester.getCenter(title).dx,
              tester.getCenter(find.byType(HerdrTopBar)).dx,
            );
            await pumpBar(390);
            expect(clipped(host), isFalse);
            expect(clipped(label), isFalse);
            expectClearOfCells();

            await pumpBar(248);
            expect(clipped(host), isTrue);
            expect(clipped(label), isTrue);
            expectClearOfCells();
            expect(tester.takeException(), isNull);
          },
        );
      }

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
                    HerdrTopBarIconCell(
                      key: const Key('btn-icon'),
                      icon: HerdrIconName.moreVert,
                      semanticLabel: 'More',
                      onPressed: () => iconCalls++,
                    ),
                  ],
                ),
              ),
            ),
          );

          // Verify heights (40dp standard, 32dp compact, 40dp borderless icon cell) and >= 48dp width.
          for (final spec in <(String, double)>[
            ('btn-primary', 40),
            ('btn-primary-compact', 32),
            ('btn-secondary', 32),
            ('btn-danger', 32),
            ('btn-danger-outline', 32),
            ('btn-icon', 40),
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
            if (key == 'btn-icon') {
              expect(tester.getSize(find.byKey(Key(key))), const Size(40, 40));
              continue;
            }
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

          // Verify disabled button contrast >= 4.5:1 across all buttons
          // by compositing both bg & fg layers.
          for (final style in <ButtonStyle>[
            primaryButton.style!,
            secondaryButton.style!,
            dangerButton.style!,
            outlineButton.style!,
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
        'Desktop platform density preserves 32dp compact buttons and the 40dp icon cell',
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
                  HerdrTopBarIconCell(
                    key: const Key('desk-icon'),
                    icon: HerdrIconName.close,
                    semanticLabel: 'Close',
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
            ('desk-icon', 40),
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
            if (key == 'desk-icon') {
              expect(tester.getSize(find.byKey(Key(key))), const Size(40, 40));
              continue;
            }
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
                              semanticLabel: 'New SSH Host Key',
                              dismissible: false,
                              actions: [
                                HerdrSecondaryButton(
                                  key: const Key('act-2'),
                                  label: 'Copy',
                                  compact: true,
                                  onPressed: () {},
                                ),
                                HerdrSecondaryButton(
                                  key: const Key('act-4'),
                                  label: 'Cancel',
                                  compact: true,
                                  onPressed: () {},
                                ),
                                HerdrSecondaryButton(
                                  key: const Key('act-1'),
                                  label: 'Open',
                                  compact: true,
                                  onPressed: () {},
                                ),
                                HerdrPrimaryButton(
                                  key: const Key('act-3'),
                                  label: 'Verify',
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
          expect(find.text('New SSH Host Key'), findsNothing);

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
                  leading: [
                    HerdrBackButton(onPressed: () {}),
                    HerdrPopoverButton(label: 'ALL HOSTS', onPressed: () {}),
                    const HerdrTopBarCellButton(label: 'ALL', active: true),
                    const HerdrTopBarCellButton(
                      label: '1:api',
                      dotTone: HerdrTone.danger,
                    ),
                  ],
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
                        trailing: const Text('JUMP'),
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
                              destructive: true,
                              semanticLabel: 'Security warning, key changed',
                              title: 'Remote Host Key Changed!',
                              actions: [
                                HerdrDangerOutlineButton(
                                  label: 'Replace & Trust New Key',
                                  onPressed: () {},
                                ),
                                HerdrPrimaryButton(
                                  label: 'Cancel (Keep Existing Pin)',
                                  onPressed: () => Navigator.of(ctx).pop(),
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
            final titlePara = tester.renderObject<RenderParagraph>(
              find.text('Remote Host Key Changed!'),
            );
            expect(titlePara.didExceedMaxLines, isFalse);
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
        'NAV-P7 primitives: HerdrAgentIcon 16dp, HerdrPopoverButton, HerdrEntitySwitchBar, HerdrSectionHeader variants, HerdrKeyValueList, and the full-height HerdrTopSheet route',
        (tester) async {
          tester.view.physicalSize = const Size(390, 780);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          var selectedRight = false;
          var pathTapped = false;
          HerdrTopBar bar(BuildContext ctx, {required bool open}) =>
              HerdrTopBar(
                leading: [
                  HerdrPopoverButton(
                    label: 'super-long-host-name-exceeding-the-popover-cap',
                    onPressed: () {
                      if (open) Navigator.of(ctx).pop();
                      pathTapped = true;
                    },
                  ),
                ],
                trailing: [
                  HerdrPopoverButton(
                    label: '!1',
                    tone: HerdrTone.danger,
                    open: open,
                    showRightBorder: false,
                    onPressed: () {
                      if (open) {
                        Navigator.of(ctx).pop();
                        return;
                      }
                      HerdrTopSheet.show<void>(
                        context: ctx,
                        alignment: HerdrTopSheetAlignment.end,
                        topBarBuilder: (barCtx) => bar(barCtx, open: true),
                        builder: (sheetCtx) => HerdrTopSheet(
                          dangerAccent: true,
                          alignment: HerdrTopSheetAlignment.end,
                          header: HerdrSectionHeader(
                            title: 'BLOCKED TRIAGE',
                            variant: HerdrSectionHeaderVariant.sheetTitle,
                            tone: HerdrTone.danger,
                            onClose: () => Navigator.of(sheetCtx).pop(),
                          ),
                          footer: HerdrFooterBar(
                            actions: [
                              HerdrSecondaryButton(
                                key: const Key('sheet-footer'),
                                label: 'MANAGE HOSTS',
                                onPressed: () {},
                              ),
                            ],
                          ),
                          body: const Column(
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
                ],
              );
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Builder(
                builder: (ctx) => HerdrScaffold(
                  appBar: bar(ctx, open: false),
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
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byType(HerdrAgentIcon), findsNWidgets(4));
          expect(
            tester.getSize(find.byType(HerdrAgentIcon).first),
            const Size(16, 16),
          );
          final popoverFinder = find.byType(HerdrPopoverButton).first;
          expect(tester.getSize(popoverFinder).height, 40);
          expect(tester.getSize(popoverFinder).width, lessThanOrEqualTo(164));
          expect(tester.getSize(find.byType(HerdrEntitySwitchBar)).height, 40);

          // Both switch segments remain interactive even at (0).
          await tester.tap(find.text('SHELLS (0)'));
          await tester.pumpAndSettle();
          expect(selectedRight, isTrue);

          await tester.tap(popoverFinder);
          await tester.pumpAndSettle();
          expect(pathTapped, isTrue);

          // Open HerdrTopSheet: hangs flush from the bar (top = 40dp, gap 0) to the
          // screen bottom, full width at < 600dp, footer pinned at the bottom.
          await tester.tap(find.text('!1'));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);
          final sheetRect = tester.getRect(find.byType(HerdrTopSheet));
          expect(sheetRect.top, 40.0);
          expect(sheetRect.bottom, 780.0);
          expect(sheetRect.width, 390.0);
          expect(
            tester.getRect(find.byKey(const Key('sheet-footer'))).bottom,
            lessThanOrEqualTo(780.0),
          );
          expect(find.text('WORKTREE & SESSION'), findsOneWidget);
          expect(find.text('herdr-anywhere'), findsOneWidget);
          // The opener's bar stays under the route, the route draws its own copy.
          expect(find.byType(HerdrPopoverButton), findsNWidgets(4));

          // The route draws the bar itself: tapping the open tab pops the sheet.
          await tester.tap(find.text('!1').last);
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsNothing);

          // At >= 600dp, end alignment constrains width to <= 440dp and right-aligns;
          // the area beside the sheet is inert (non-dismissible barrier).
          tester.view.physicalSize = const Size(844, 390);
          await tester.pumpAndSettle();
          await tester.tap(find.text('!1'));
          await tester.pumpAndSettle();
          final wideSheetRect = tester.getRect(find.byType(HerdrTopSheet));
          expect(wideSheetRect.top, 32.0);
          expect(wideSheetRect.bottom, 390.0);
          expect(wideSheetRect.width, lessThanOrEqualTo(440.0));
          expect(wideSheetRect.right, 844.0);
          await tester.tapAt(const Offset(100, 120));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrTopSheet), findsOneWidget);

          // `×` is the only close control.
          await tester.tap(find.byType(HerdrTopBarIconCell));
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
                    leading: [HerdrBackButton(compact: true, onPressed: () {})],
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
                            label: 'DETAILS',
                            accent: true,
                            icon: HerdrIconName.caretRight,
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
          await tester.tap(find.text('DETAILS'));
          await tester.tap(find.byType(HerdrTopBarIconCell));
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

  group('NAV-P7 type scale, sizes and sources', () {
    test('exactly three text sizes (+ mono) at 11 / 13 / 15, even leading', () {
      for (final tokens in [
        HerdrThemeTokens.dark(),
        HerdrThemeTokens.light(),
      ]) {
        expect(tokens.textS.fontSize, 11);
        expect(tokens.textM.fontSize, 13);
        expect(tokens.textL.fontSize, 15);
        expect(tokens.monoS.fontSize, 11);
        expect(tokens.monoM.fontSize, 13);
        expect(tokens.monoL.fontSize, 15);
        for (final style in [tokens.textS, tokens.textM, tokens.textL]) {
          expect(style.fontFamily, HerdrTypography.uiFamily);
          expect(style.leadingDistribution, TextLeadingDistribution.even);
        }
        for (final style in [tokens.monoS, tokens.monoM, tokens.monoL]) {
          expect(style.fontFamily, HerdrTypography.monoFamily);
          expect(style.fontFeatures, HerdrTypography.disableLigatures);
          expect(style.leadingDistribution, TextLeadingDistribution.even);
        }
        // Role tokens map onto the fields (no per-role field).
        expect(tokens.textBarTitle.fontSize, 13);
        expect(tokens.textBarTitle.fontWeight, FontWeight.w700);
        expect(tokens.textBarTitle.letterSpacing, 0.46);
        expect(tokens.textTerminal.fontSize, 11);
        expect(tokens.textTerminal.height, 1.4);
        expect(tokens.textTerminal.fontWeight, FontWeight.w400);
        expect(tokens.textTerminalMeta.fontSize, 11);
        expect(tokens.textTerminalMeta.height, 1.35);
        expect(tokens.monoBody.fontSize, 13);
        expect(tokens.monoBox.fontSize, 13);
      }
    });

    test(
      'layout tokens: icons 16 / 20, back 40 / 32, popover 164, title inset',
      () {
        expect(HerdrSizes.iconS, 16);
        expect(HerdrSizes.iconL, 20);
        expect(HerdrSizes.backButton, 40);
        expect(HerdrSizes.backButtonLandscape, 32);
        expect(HerdrSizes.popoverMax, 164);
        expect(HerdrSizes.barTitleInset, 88);
        expect(HerdrSizes.barTitleInsetLandscape, 220);
        expect(HerdrSizes.inlinePreviewMax, 220);
        expect(HerdrTypography.barTitleLetterSpacing, 0.46);
      },
    );

    test('copyWith and lerp carry the six text fields', () {
      final dark = HerdrThemeTokens.dark();
      final light = HerdrThemeTokens.light();
      final copied = dark.copyWith(
        textS: const TextStyle(fontSize: 1),
        monoL: const TextStyle(fontSize: 2),
      );
      expect(copied.textS.fontSize, 1);
      expect(copied.monoL.fontSize, 2);
      expect(copied.textM, dark.textM);
      final mid = dark.lerp(
        light.copyWith(textM: const TextStyle(fontSize: 21)),
        0.5,
      );
      expect(mid.textM.fontSize, 17);
      expect(
        dark.copyWith(monoS: const TextStyle(fontSize: 3)) == dark,
        isFalse,
      );
    });

    for (final theme in [HerdrTheme.dark(), HerdrTheme.light()]) {
      test(
        '${theme.brightness.name} ThemeData text theme only uses 11 / 13 / 15',
        () {
          final t = theme.textTheme;
          final sizes = {
            for (final s in [
              t.displayLarge,
              t.displayMedium,
              t.displaySmall,
              t.headlineLarge,
              t.headlineMedium,
              t.headlineSmall,
              t.titleLarge,
              t.titleMedium,
              t.titleSmall,
              t.bodyLarge,
              t.bodyMedium,
              t.bodySmall,
              t.labelLarge,
              t.labelMedium,
              t.labelSmall,
            ])
              s!.fontSize,
          };
          expect(sizes, {11.0, 13.0, 15.0});
        },
      );
    }

    test('design_system sources: no fontSize literal outside the tokens, no icon glyph character, Icon( only in HerdrIcon', () {
      final glyphs = RegExp('[‹›▸▾▴◂⤢×→←↵⇄↑↓⋮]');
      for (final file in Directory(
        'lib/src/design_system',
      ).listSync().whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final name = file.uri.pathSegments.last;
        final code = file
            .readAsLinesSync()
            .where((l) => !l.trimLeft().startsWith('//'))
            .join('\n');
        if (name != 'herdr_theme.dart') {
          expect(
            code.contains('fontSize:'),
            isFalse,
            reason: '$name sets fontSize',
          );
        }
        expect(
          glyphs.hasMatch(code),
          isFalse,
          reason: '$name draws an icon glyph character',
        );
        if (name != 'herdr_icons.dart') {
          expect(
            RegExp(r'(?<![A-Za-z])Icon\(').hasMatch(code),
            isFalse,
            reason: '$name builds a raw Icon(',
          );
        }
      }
      final theme = File('lib/src/design_system/herdr_theme.dart')
          .readAsStringSync();
      expect(RegExp(r'fontSize:').allMatches(theme).length, 6);
    });
  });

  for (final entry in <String, ({ThemeData theme, HerdrThemeTokens tokens})>{
    'dark': (theme: HerdrTheme.dark(), tokens: HerdrThemeTokens.dark()),
    'light': (theme: HerdrTheme.light(), tokens: HerdrThemeTokens.light()),
  }.entries) {
    final mode = entry.key;
    final theme = entry.value.theme;
    final tokens = entry.value.tokens;

    group('NAV-P7 design system ($mode theme)', () {
      for (final size in _viewports) {
        final landscape = size.width >= 600 && size.height < 500;
        final tier1 = landscape ? 32.0 : 40.0;

        testWidgets('HerdrIcon sizes, mapping and tones at $size', (
          tester,
        ) async {
          await _pumpAt(
            tester,
            theme,
            size,
            Column(
              children: [
                for (final name in HerdrIconName.values) HerdrIcon(name),
                const HerdrIcon(
                  HerdrIconName.chevronLeft,
                  size: HerdrIconSize.l,
                ),
                const HerdrIcon(
                  HerdrIconName.close,
                  tone: HerdrIconTone.danger,
                ),
                const HerdrIcon(
                  HerdrIconName.check,
                  tone: HerdrIconTone.accent,
                ),
              ],
            ),
          );
          final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
          expect(icons.length, HerdrIconName.values.length + 3);
          for (var i = 0; i < HerdrIconName.values.length; i++) {
            final name = HerdrIconName.values[i];
            expect(icons[i].icon, name.data);
            expect(icons[i].size, name.isCaret ? HerdrIcon.caretGlyphSize : 16);
            expect(
              tester.getSize(find.byType(HerdrIcon).at(i)),
              const Size(16, 16),
              reason: '$name box',
            );
          }
          expect(
            tester.getSize(
              find.byType(HerdrIcon).at(HerdrIconName.values.length),
            ),
            const Size(20, 20),
          );
          expect(icons[HerdrIconName.values.length + 1].color, tokens.danger);
          expect(icons[HerdrIconName.values.length + 2].color, tokens.accent);
          // Name -> Material glyph mapping of NAV.md section 4.0 Icons.
          expect(HerdrIconName.chevronLeft.data, Icons.chevron_left);
          expect(HerdrIconName.chevronRight.data, Icons.chevron_right);
          expect(HerdrIconName.chevronDown.data, Icons.expand_more);
          expect(HerdrIconName.chevronUp.data, Icons.expand_less);
          expect(HerdrIconName.openInFull.data, Icons.open_in_full);
          expect(HerdrIconName.arrowUp.data, Icons.arrow_upward);
          expect(HerdrIconName.arrowDown.data, Icons.arrow_downward);
          expect(HerdrIconName.arrowLeft.data, Icons.arrow_back);
          expect(HerdrIconName.arrowRight.data, Icons.arrow_forward);
          expect(HerdrIconName.keyboardReturn.data, Icons.keyboard_return);
          expect(HerdrIconName.moreVert.data, Icons.more_vert);
          expect(HerdrIconName.caretRight.data, Icons.arrow_right);
          expect(HerdrIconName.caretDown.data, Icons.arrow_drop_down);
          expect(HerdrIconName.caretUp.data, Icons.arrow_drop_up);
        });

        testWidgets(
          'HerdrBackButton is the first cell, labelless, square 40 / 32 with a right rule at $size',
          (tester) async {
            var tapped = 0;
            await _pumpAt(
              tester,
              theme,
              size,
              Scaffold(
                appBar: HerdrTopBar(
                  compact: landscape,
                  leading: [
                    HerdrBackButton(onPressed: () => tapped++),
                    HerdrPopoverButton(label: 'ALL HOSTS', onPressed: () {}),
                  ],
                  trailing: [HerdrPopoverButton(label: '!2', onPressed: () {})],
                ),
              ),
            );
            final back = find.byType(HerdrBackButton);
            expect(tester.getSize(back), Size(tier1, tier1));
            expect(tester.getTopLeft(back).dx, 0);
            expect(
              find.descendant(of: back, matching: find.byType(Text)),
              findsNothing,
            );
            expect(
              tester.getRect(back).left,
              lessThan(
                tester.getRect(find.byType(HerdrPopoverButton).first).left,
              ),
            );
            final icon = tester.widget<Icon>(
              find.descendant(of: back, matching: find.byType(Icon)),
            );
            expect(icon.icon, Icons.chevron_left);
            expect(icon.size, 20 * HerdrIcon.largeGlyphScale);
            final decoration =
                tester
                        .widget<Container>(
                          find.descendant(
                            of: back,
                            matching: find.byType(Container),
                          ),
                        )
                        .decoration!
                    as BoxDecoration;
            expect(
              (decoration.border! as Border).right,
              BorderSide(color: tokens.border),
            );
            // the whole cell is the touch target, not the icon
            final rect = tester.getRect(back);
            await tester.tapAt(rect.topLeft + const Offset(1, 1));
            await tester.tapAt(rect.bottomRight - const Offset(2, 2));
            expect(tapped, 2);
          },
        );

        testWidgets(
          'HerdrTopBar centers its title on the full width with unequal cells at $size',
          (tester) async {
            for (final trailingLabel in const ['!0', '!12', 'AGENTS (12)']) {
              await _pumpAt(
                tester,
                theme,
                size,
                Scaffold(
                  appBar: HerdrTopBar(
                    compact: landscape,
                    leading: [HerdrBackButton(onPressed: () {})],
                    title: const HerdrBarTitle('HOSTS (3)'),
                    trailing: [
                      HerdrPopoverButton(
                        label: trailingLabel,
                        showRightBorder: false,
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
              );
              await tester.pump();
              final title = tester.getRect(find.text('HOSTS (3)'));
              expect(
                (title.center.dx - size.width / 2).abs(),
                lessThan(0.5),
                reason: 'title off-center next to $trailingLabel',
              );
              expect(tester.getSize(find.byType(HerdrTopBar)).height, tier1);
            }
          },
        );

        testWidgets(
          'HerdrTopBar title ellipsizes inside the reserved inset at $size',
          (tester) async {
            await _pumpAt(
              tester,
              theme,
              size,
              Scaffold(
                appBar: HerdrTopBar(
                  compact: landscape,
                  leading: [HerdrBackButton(onPressed: () {})],
                  title: HerdrBarTitle('EDIT: ${'very-long-host-name-' * 8}'),
                  trailing: [
                    HerdrPopoverButton(
                      label: '!2',
                      showRightBorder: false,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            );
            final title = tester.getRect(find.byType(HerdrBarTitle));
            expect(title.left, greaterThanOrEqualTo(88));
            expect(title.right, lessThanOrEqualTo(size.width - 88));
            final para = tester.renderObject<RenderParagraph>(
              find.textContaining('EDIT:'),
            );
            expect(para.didExceedMaxLines, isTrue);
            expect(tester.takeException(), isNull);
          },
        );

        testWidgets(
          'HerdrTopBar pane title reserves 220dp per side in Landscape and keeps cells tappable at $size',
          (tester) async {
            var backs = 0;
            await _pumpAt(
              tester,
              theme,
              size,
              Scaffold(
                appBar: HerdrTopBar(
                  compact: landscape,
                  leading: [HerdrBackButton(onPressed: () => backs++)],
                  title: const HerdrPaneTitle(
                    label: '1:api',
                    dotTone: HerdrTone.warn,
                    leading: SizedBox(
                      key: ValueKey<String>('title_lead'),
                      width: 16,
                      height: 16,
                    ),
                    chips: [HerdrChip(tone: HerdrTone.warn, label: 'RUN')],
                  ),
                  trailing: [
                    HerdrTopBarIconCell(
                      icon: HerdrIconName.moreVert,
                      semanticLabel: 'More',
                      onPressed: () {},
                    ),
                    HerdrPopoverButton(
                      label: '!1',
                      showRightBorder: false,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            );
            final title = tester.getRect(find.byType(HerdrPaneTitle));
            expect(title.left, greaterThanOrEqualTo(landscape ? 220 : 88));
            expect((title.center.dx - size.width / 2).abs(), lessThan(0.5));
            // `leading` sits after the dot and before the label.
            expect(
              tester
                  .getRect(find.byKey(const ValueKey<String>('title_lead')))
                  .right,
              lessThan(tester.getRect(find.text('1:api')).left),
            );
            await tester.tap(find.byType(HerdrBackButton));
            expect(backs, 1);
          },
        );

        testWidgets(
          'HerdrTerminalTitle: dot, 16dp glyph, name, subtitle; balance reserves the back cell at $size',
          (tester) async {
            for (final balance in [false, true]) {
              await _pumpAt(
                tester,
                theme,
                size,
                Scaffold(
                  appBar: HerdrTopBar(
                    compact: landscape,
                    leading: [HerdrBackButton(onPressed: () {})],
                    title: HerdrTerminalTitle(
                      name: 'claude-1',
                      subtitle: 'mbp-m3 · #1 api',
                      tone: HerdrTone.danger,
                      glyph: HerdrAgentGlyph.claude,
                      balance: balance,
                    ),
                    trailing: [
                      HerdrTopBarIconCell(
                        icon: HerdrIconName.moreVert,
                        semanticLabel: 'More',
                        onPressed: () {},
                      ),
                      HerdrPopoverButton(
                        label: '!1',
                        showRightBorder: false,
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
              );
              expect(find.text('claude-1'), findsOneWidget);
              expect(find.text('mbp-m3 · #1 api'), findsOneWidget);
              expect(
                tester.getSize(find.byType(HerdrAgentIcon)),
                const Size(16, 16),
              );
              final center = tester.getRect(find.text('claude-1')).center.dx;
              // the glyph + name row is centered on the bar; `balance` shifts
              // it right by half the back cell's width
              if (!balance) {
                expect((center - size.width / 2).abs(), lessThan(20));
              } else {
                expect(center, greaterThan(size.width / 2 + 10));
              }
            }
          },
        );

        testWidgets(
          'HerdrPopoverButton: no caret, 164dp cap, open = joined tab, label never moves at $size',
          (tester) async {
            final rects = <bool, Rect>{};
            for (final open in [false, true]) {
              await _pumpAt(
                tester,
                theme,
                size,
                Scaffold(
                  appBar: HerdrTopBar(
                    compact: landscape,
                    leading: [
                      HerdrPopoverButton(
                        label: 'ALL HOSTS',
                        open: open,
                        onPressed: () {},
                      ),
                    ],
                  ),
                ),
              );
              final cell = find.byType(HerdrPopoverButton);
              expect(tester.getSize(cell).height, tier1);
              expect(
                find.descendant(of: cell, matching: find.byType(Icon)),
                findsNothing,
              );
              rects[open] = tester.getRect(find.text('ALL HOSTS'));
              final decoration =
                  tester
                          .widget<Container>(
                            find
                                .descendant(
                                  of: cell,
                                  matching: find.byType(Container),
                                )
                                .first,
                          )
                          .decoration!
                      as BoxDecoration;
              final border = decoration.border! as Border;
              // the bottom border keeps its width open or closed
              expect(border.bottom.width, 2);
              expect(border.left.width, 1);
              expect(border.right.width, 1);
              if (open) {
                expect(decoration.color, tokens.surfaceElevated);
                expect(border.left.color, tokens.borderStrong);
                expect(border.right.color, tokens.borderStrong);
                expect(border.bottom.color, tokens.surfaceElevated);
              } else {
                expect(decoration.color, Colors.transparent);
                expect(border.bottom.color, Colors.transparent);
              }
            }
            expect(rects[true], rects[false]);

            await _pumpAt(
              tester,
              theme,
              size,
              Scaffold(
                appBar: HerdrTopBar(
                  compact: landscape,
                  leading: [
                    HerdrPopoverButton(
                      label: 'a-very-long-host-name-that-goes-on-and-on-and-on-forever',
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            );
            expect(
              tester.getSize(find.byType(HerdrPopoverButton)).width,
              lessThanOrEqualTo(164),
            );
            expect(tester.takeException(), isNull);
          },
        );

        testWidgets(
          'selection leaves the label offset unchanged (switch bar, segmented control, cell button) at $size',
          (tester) async {
            Future<Rect> labelOf(Widget w, String text) async {
              await _pumpAt(
                tester,
                theme,
                size,
                Scaffold(body: Column(children: [w])),
              );
              return tester.getRect(find.text(text));
            }

            final bar0 = await labelOf(
              HerdrEntitySwitchBar(
                leftLabel: 'AGENTS (2)',
                rightLabel: 'SHELLS (1)',
                leftActive: true,
                onSelectLeft: () {},
                onSelectRight: () {},
              ),
              'AGENTS (2)',
            );
            final bar1 = await labelOf(
              HerdrEntitySwitchBar(
                leftLabel: 'AGENTS (2)',
                rightLabel: 'SHELLS (1)',
                leftActive: false,
                onSelectLeft: () {},
                onSelectRight: () {},
              ),
              'AGENTS (2)',
            );
            expect(bar1, bar0);

            final seg0 = await labelOf(
              HerdrSegmentedControl(
                labels: const ['TAILSCALE', 'PASSWORD', 'KEY'],
                selectedIndex: 0,
                onChanged: (_) {},
              ),
              'PASSWORD',
            );
            final seg1 = await labelOf(
              HerdrSegmentedControl(
                labels: const ['TAILSCALE', 'PASSWORD', 'KEY'],
                selectedIndex: 1,
                onChanged: (_) {},
              ),
              'PASSWORD',
            );
            expect(seg1, seg0);
            final seg2 = await labelOf(
              HerdrSegmentedControl(
                labels: const ['TAILSCALE', 'PASSWORD', 'KEY'],
                selectedIndex: 2,
                onChanged: (_) {},
              ),
              'TAILSCALE',
            );
            final seg3 = await labelOf(
              HerdrSegmentedControl(
                labels: const ['TAILSCALE', 'PASSWORD', 'KEY'],
                selectedIndex: 0,
                onChanged: (_) {},
              ),
              'TAILSCALE',
            );
            expect(seg2, seg3);

            final cell0 = await labelOf(
              HerdrTopBarCellButton(
                label: 'ALL',
                compact: landscape,
                onPressed: () {},
              ),
              'ALL',
            );
            final cell1 = await labelOf(
              HerdrTopBarCellButton(
                label: 'ALL',
                compact: landscape,
                active: true,
                onPressed: () {},
              ),
              'ALL',
            );
            expect(cell1, cell0);
          },
        );

        testWidgets(
          'HerdrBanner inset 12 / 8 / none gives the gutter on every side at $size',
          (tester) async {
            for (final inset in [12.0, 8.0, 0.0]) {
              await _pumpAt(
                tester,
                theme,
                size,
                Align(
                  alignment: Alignment.topLeft,
                  child: HerdrBanner(
                    key: const Key('b'),
                    tone: HerdrTone.warn,
                    title: 'SYNCING',
                    message: 'm',
                    inset: inset,
                  ),
                ),
              );
              // The Align loosens width: the banner is as wide as its content,
              // so measure margins through its padding wrapper.
              final padding = find.ancestor(
                of: find.byType(DecoratedBox).first,
                matching: find.byType(Padding),
              );
              if (inset == 0) {
                expect(
                  find
                      .descendant(
                        of: find.byType(HerdrBanner),
                        matching: find.byType(Padding),
                      )
                      .evaluate()
                      .where(
                        (e) =>
                            (e.widget as Padding).padding ==
                            const EdgeInsets.all(0),
                      ),
                  isEmpty,
                );
              } else {
                final p = tester.widget<Padding>(padding.first);
                expect(p.padding, EdgeInsets.all(inset));
              }
              final rect = tester.getRect(find.byKey(const Key('b')));
              expect(rect.left, 0);
              if (inset > 0) {
                final inner = tester.getRect(
                  find
                      .descendant(
                        of: find.byKey(const Key('b')),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                );
                expect(inner.left - rect.left, inset);
                expect(inner.top - rect.top, inset);
                expect(rect.right - inner.right, inset);
                expect(rect.bottom - inner.bottom, inset);
              }
            }
          },
        );

        testWidgets(
          'full-height HerdrTopSheet: footer pinned at the bottom, tap beside it inert, system back pops at $size',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.reset);
            var outsideTaps = 0;
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: Builder(
                  builder: (ctx) => Scaffold(
                    appBar: HerdrTopBar(
                      compact: landscape,
                      leading: [
                        HerdrPopoverButton(
                          label: 'ALL HOSTS',
                          onPressed: () => HerdrTopSheet.show<void>(
                            context: ctx,
                            alignment: HerdrTopSheetAlignment.start,
                            topBarBuilder: (c) => HerdrTopBar(
                              compact: landscape,
                              leading: [
                                HerdrPopoverButton(
                                  label: 'ALL HOSTS',
                                  open: true,
                                  onPressed: () => Navigator.of(c).pop(),
                                ),
                              ],
                              trailing: [
                                HerdrPopoverButton(
                                  label: '!0',
                                  showRightBorder: false,
                                  onPressed: () => Navigator.of(c).pop(),
                                ),
                              ],
                            ),
                            builder: (_) => HerdrTopSheet(
                              alignment: HerdrTopSheetAlignment.start,
                              header: const HerdrSectionHeader(
                                title: 'HOSTS',
                                variant: HerdrSectionHeaderVariant.sheetTitle,
                              ),
                              footer: HerdrFooterBar(
                                actions: [
                                  HerdrSecondaryButton(
                                    key: const Key('foot'),
                                    label: 'MANAGE HOSTS',
                                    onPressed: () {},
                                  ),
                                ],
                              ),
                              body: const Text('short body'),
                            ),
                          ),
                        ),
                      ],
                    ),
                    body: GestureDetector(
                      onTap: () => outsideTaps++,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            );
            await tester.tap(find.text('ALL HOSTS'));
            await tester.pumpAndSettle();
            final sheet = tester.getRect(find.byType(HerdrTopSheet));
            expect(sheet.top, tier1);
            expect(sheet.bottom, size.height);
            final foot = tester.getRect(find.byKey(const Key('foot')));
            expect(
              size.height - foot.bottom,
              lessThan(20),
              reason:
                  'footer pinned at the screen bottom despite a one-line body',
            );
            if (size.width >= 600) {
              expect(sheet.width, 420);
              await tester.tapAt(Offset(sheet.right + 40, size.height / 2));
              await tester.pumpAndSettle();
              expect(find.byType(HerdrTopSheet), findsOneWidget);
              expect(outsideTaps, 0);
            } else {
              expect(sheet.width, size.width);
            }
            // no scrim: the route's barrier is transparent
            expect(
              tester.widget<ModalBarrier>(find.byType(ModalBarrier).last).color,
              anyOf(isNull, Colors.transparent),
            );
            // system back pops the sheet
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(find.byType(HerdrTopSheet), findsNothing);
          },
        );
      }

      testWidgets('HerdrTopSheet header cells stay tappable and pop first', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final log = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Builder(
              builder: (ctx) => Scaffold(
                appBar: HerdrTopBar(
                  leading: [
                    HerdrPopoverButton(
                      label: 'AGENTS (3)',
                      onPressed: () => HerdrTopSheet.show<void>(
                        context: ctx,
                        topBarBuilder: (c) => HerdrTopBar(
                          leading: [
                            HerdrPopoverButton(
                              label: 'AGENTS (3)',
                              open: true,
                              onPressed: () => Navigator.of(c).pop(),
                            ),
                          ],
                          trailing: [
                            HerdrPopoverButton(
                              label: '!2',
                              showRightBorder: false,
                              onPressed: () {
                                Navigator.of(c).pop();
                                log.add('triage');
                              },
                            ),
                          ],
                        ),
                        builder: (sheetCtx) => HerdrTopSheet(
                          header: HerdrSectionHeader(
                            title: 'AGENTS',
                            variant: HerdrSectionHeaderVariant.sheetTitle,
                            onClose: () => Navigator.of(sheetCtx).pop(),
                          ),
                          body: const SizedBox(height: 40),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('AGENTS (3)'));
        await tester.pumpAndSettle();
        expect(find.byType(HerdrTopSheet), findsOneWidget);
        await tester.tap(find.text('!2'));
        await tester.pumpAndSettle();
        expect(find.byType(HerdrTopSheet), findsNothing);
        expect(log, ['triage']);
      });

      testWidgets(
        'HerdrTopSheet fullHeight: false keeps the content-height sheet with its bottom rule',
        (tester) async {
          tester.view.physicalSize = const Size(390, 780);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: const Scaffold(
                body: Align(
                  alignment: Alignment.topCenter,
                  child: HerdrTopSheet(
                    fullHeight: false,
                    header: HerdrSectionHeader(
                      title: 'LEGACY',
                      variant: HerdrSectionHeaderVariant.sheetTitle,
                    ),
                    body: SizedBox(height: 60),
                  ),
                ),
              ),
            ),
          );
          expect(
            tester.getSize(find.byType(HerdrTopSheet)).height,
            lessThan(200),
          );
        },
      );

      testWidgets(
        'HerdrSectionHeader close is the borderless icon cell, flush right, header-high',
        (tester) async {
          var closed = 0;
          for (final compact in [false, true]) {
            await _pumpAt(
              tester,
              theme,
              const Size(390, 780),
              Scaffold(
                body: HerdrSectionHeader(
                  title: 'HOSTS',
                  variant: HerdrSectionHeaderVariant.sheetTitle,
                  compact: compact,
                  onClose: () => closed++,
                ),
              ),
            );
            final cell = find.byType(HerdrTopBarIconCell);
            expect(
              tester.getSize(cell),
              Size(compact ? 32 : 40, compact ? 31 : 39),
            );
            expect(tester.getRect(cell).right, 390);
            expect(
              tester
                  .widget<Icon>(
                    find.descendant(of: cell, matching: find.byType(Icon)),
                  )
                  .icon,
              Icons.close,
            );
            expect(
              tester.getSize(find.byType(HerdrSectionHeader)).height,
              compact ? 32 : 40,
            );
            await tester.tap(cell);
          }
          expect(closed, 2);
        },
      );

      testWidgets(
        'rows, workspace header, collapsible and select field draw HerdrIcon chevrons, not glyphs',
        (tester) async {
          await _pumpAt(
            tester,
            theme,
            const Size(390, 780),
            Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    HerdrWorkspaceGroup(
                      header: HerdrWorkspaceHeader(
                        title: '#1 api',
                        contextText: 'mbp',
                        onTap: () {},
                      ),
                      children: [
                        HerdrAgentRow(
                          tone: HerdrTone.danger,
                          name: 'a1',
                          leadingGlyph: HerdrAgentGlyph.claude,
                          onTap: () {},
                        ),
                        HerdrAgentRow(
                          tone: HerdrTone.ok,
                          name: 'a2',
                          chevron: HerdrIconName.chevronDown,
                          onTap: () {},
                        ),
                      ],
                    ),
                    const HerdrCollapsibleSection(
                      key: Key('adv'),
                      title: 'ADVANCED',
                      subtitle: 'Custom socket path',
                      child: Text('x'),
                    ),
                    HerdrSelectField(
                      label: 'Key',
                      value: 'k',
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          );
          IconData iconIn(Finder f) => tester
              .widget<Icon>(
                find.descendant(of: f, matching: find.byType(Icon)).last,
              )
              .icon!;
          expect(
            iconIn(find.byType(HerdrWorkspaceHeader)),
            Icons.chevron_right,
          );
          final rows = find.byType(HerdrAgentRow);
          expect(iconIn(rows.at(0)), Icons.chevron_right);
          expect(iconIn(rows.at(1)), Icons.expand_more);
          expect(
            tester.getSize(
              find.descendant(
                of: rows.at(0),
                matching: find.byType(HerdrAgentIcon),
              ),
            ),
            const Size(16, 16),
          );
          expect(iconIn(find.byKey(const Key('adv'))), Icons.expand_more);
          await tester.tap(find.text('ADVANCED'));
          await tester.pump();
          expect(iconIn(find.byKey(const Key('adv'))), Icons.expand_less);
          expect(iconIn(find.byType(HerdrSelectField)), Icons.expand_more);
          // a danger row's chevron is the accent one, every other muted
          final dangerChevron = tester.widget<Icon>(
            find.descendant(of: rows.at(0), matching: find.byType(Icon)).last,
          );
          expect(dangerChevron.color, tokens.accent);
        },
      );

      testWidgets(
        'HerdrRowChevron is 16dp wide, muted or accent, 3 names only',
        (tester) async {
          await _pumpAt(
            tester,
            theme,
            const Size(390, 780),
            const Scaffold(
              body: Column(
                children: [
                  HerdrRowChevron(),
                  HerdrRowChevron(
                    name: HerdrIconName.chevronDown,
                    accent: true,
                  ),
                ],
              ),
            ),
          );
          expect(tester.getSize(find.byType(HerdrRowChevron).first).width, 16);
          final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
          expect(icons[0].icon, Icons.chevron_right);
          expect(icons[0].color, tokens.muted);
          expect(icons[1].icon, Icons.expand_more);
          expect(icons[1].color, tokens.accent);
          expect(
            () => HerdrRowChevron(name: HerdrIconName.close),
            throwsAssertionError,
          );
        },
      );

      testWidgets(
        'HerdrInlineCliButton and HerdrActionCue take filled caret icons only',
        (tester) async {
          await _pumpAt(
            tester,
            theme,
            const Size(390, 780),
            Scaffold(
              body: Column(
                children: [
                  HerdrInlineCliButton(
                    label: 'KEY VAULT',
                    icon: HerdrIconName.caretRight,
                    variant: HerdrInlineCliButtonVariant.accent,
                    onPressed: () {},
                  ),
                  const HerdrActionCue(
                    label: 'DETAILS',
                    accent: true,
                    icon: HerdrIconName.caretRight,
                  ),
                  const HerdrActionCue(label: 'RETRY'),
                ],
              ),
            ),
          );
          final buttonIcon = find.descendant(
            of: find.byType(HerdrInlineCliButton),
            matching: find.byType(HerdrIcon),
          );
          expect(buttonIcon, findsOneWidget);
          expect(tester.getSize(buttonIcon), const Size(16, 16));
          expect(
            tester.getRect(find.text('KEY VAULT')).right,
            lessThan(tester.getRect(buttonIcon).left),
          );
          expect(
            find.descendant(
              of: find.byType(HerdrActionCue).first,
              matching: find.byType(HerdrIcon),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byType(HerdrActionCue).last,
              matching: find.byType(HerdrIcon),
            ),
            findsNothing,
          );
          expect(
            () => HerdrActionCue(label: 'X', icon: HerdrIconName.chevronRight),
            throwsAssertionError,
          );
          expect(
            () => HerdrInlineCliButton(
              label: 'X',
              onPressed: null,
              icon: HerdrIconName.arrowRight,
            ),
            throwsAssertionError,
          );
          await tester.tap(find.byType(HerdrInlineCliButton));
        },
      );

      testWidgets(
        'HerdrChip label and value, and HerdrStatusPill text share one line-height',
        (tester) async {
          await _pumpAt(
            tester,
            theme,
            const Size(390, 780),
            const Scaffold(
              body: Column(
                children: [
                  HerdrChip(tone: HerdrTone.ok, label: 'CI', value: 'ok'),
                  HerdrStatusPill(
                    tone: HerdrTone.warn,
                    label: 'SYNC',
                    showDot: true,
                  ),
                ],
              ),
            ),
          );
          final label = tester.renderObject<RenderParagraph>(find.text('CI'));
          final value = tester.renderObject<RenderParagraph>(find.text('ok'));
          expect(label.text.style!.height, 1.5);
          expect(value.text.style!.height, 1.5);
          expect(label.text.style!.fontSize, 11);
          expect(value.text.style!.fontSize, 11);
          expect(
            tester.getRect(find.text('CI')).top,
            tester.getRect(find.text('ok')).top,
          );
          expect(
            tester.getRect(find.text('CI')).height,
            tester.getRect(find.text('ok')).height,
          );
          expect(
            tester
                .renderObject<RenderParagraph>(find.text('SYNC'))
                .text
                .style!
                .height,
            1.5,
          );
          expect(tester.getSize(find.byType(HerdrChip)).height, 18);
        },
      );

      testWidgets(
        'x-text spans continue the surrounding style; bar-title style',
        (tester) async {
          late HerdrThemeTokens t;
          await _pumpAt(
            tester,
            theme,
            const Size(390, 780),
            Scaffold(
              body: Builder(
                builder: (ctx) {
                  t = ctx.herdrTheme;
                  return Text.rich(
                    TextSpan(
                      style: t.monoM.copyWith(color: t.fg),
                      children: [
                        const TextSpan(text: 'plain '),
                        t.dimSpan('dim '),
                        t.accentSpan('accent '),
                        t.dangerSpan('danger'),
                      ],
                    ),
                  );
                },
              ),
            ),
          );
          final root =
              tester
                      .widgetList<RichText>(find.byType(RichText))
                      .firstWhere(
                        (r) => r.text.toPlainText().startsWith('plain'),
                      )
                      .text
                  as TextSpan;
          final inner = root.children!.single as TextSpan;
          final spans = inner.children!.cast<TextSpan>();
          expect(spans[1].style, TextStyle(color: tokens.muted));
          expect(spans[2].style, TextStyle(color: tokens.accent));
          expect(spans[3].style, TextStyle(color: tokens.danger));
          // color only: size / family are inherited from the parent span
          for (final span in spans.skip(1)) {
            expect(span.style!.fontSize, isNull);
            expect(span.style!.fontFamily, isNull);
          }
        },
      );

      testWidgets(
        'read-only HerdrTextField and HerdrReadOnlyBadge: variant colours only, no tag, no opacity',
        (tester) async {
          await _pumpAt(
            tester,
            theme,
            const Size(390, 780),
            const Scaffold(
              body: Column(
                children: [
                  HerdrTextField(
                    key: Key('ro'),
                    label: 'Port',
                    initialValue: '22',
                    readOnly: true,
                  ),
                  HerdrTextField(
                    key: Key('rw'),
                    label: 'User',
                    initialValue: 'alexis',
                  ),
                  HerdrReadOnlyBadge(
                    key: Key('badge'),
                    label: 'Saved in Keychain/Keystore',
                    badgeText: 'SAVED',
                    fieldLabel: 'Password',
                  ),
                ],
              ),
            ),
          );
          final ro = find.byKey(const Key('ro'));
          expect(
            find.descendant(of: ro, matching: find.byType(Opacity)),
            findsNothing,
          );
          expect(
            find.descendant(of: ro, matching: find.text('FIXED')),
            findsNothing,
          );
          final decoration = tester
              .widget<InputDecorator>(
                find.descendant(of: ro, matching: find.byType(InputDecorator)),
              )
              .decoration;
          expect(decoration.fillColor, tokens.surfaceElevated);
          final border = decoration.enabledBorder! as OutlineInputBorder;
          expect(border.borderSide.color, tokens.border);
          final field = tester.widget<EditableText>(
            find.descendant(of: ro, matching: find.byType(EditableText)),
          );
          expect(field.style.color, tokens.muted);
          expect(field.style.fontSize, 13);
          expect(
            tester
                .widget<InputDecorator>(
                  find.descendant(
                    of: find.byKey(const Key('rw')),
                    matching: find.byType(InputDecorator),
                  ),
                )
                .decoration
                .fillColor,
            tokens.surface,
          );
          // only the label row above the box: no trailing text beside a label
          expect(
            find.descendant(
              of: find.byKey(const Key('badge')),
              matching: find.text('FIXED'),
            ),
            findsNothing,
          );
          expect(find.text('Saved in Keychain/Keystore'), findsOneWidget);
        },
      );

      testWidgets(
        'HerdrModalDialog has no badge: status in Semantics, danger rule for destructive',
        (tester) async {
          final handle = tester.ensureSemantics();
          await _pumpAt(
            tester,
            theme,
            const Size(390, 780),
            Builder(
              builder: (ctx) => Scaffold(
                body: TextButton(
                  onPressed: () => HerdrModalDialog.show<void>(
                    context: ctx,
                    builder: (_) => const HerdrModalDialog(
                      title: 'Remote Host Key Changed!',
                      destructive: true,
                      semanticLabel: 'Security warning, key changed',
                      child: Text('Fingerprint'),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          expect(find.byType(HerdrStatusPill), findsNothing);
          expect(
            find.bySemanticsLabel('Security warning, key changed'),
            findsOneWidget,
          );
          expect(find.text('Security warning, key changed'), findsNothing);
          final title = tester.renderObject<RenderParagraph>(
            find.text('Remote Host Key Changed!'),
          );
          expect(title.text.style!.fontSize, 15);
          handle.dispose();
        },
      );

      testWidgets(
        'caret icons: triangle base equals the label cap height (+-1px at 4x)',
        (tester) async {
          const dpr = 4.0;
          final capH = await _inkBounds(
            tester,
            theme,
            const Text(
              'H',
              style: TextStyle(
                fontFamily: 'Inter',
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Color(0xFF000000),
                height: 1.0,
              ),
            ),
            dpr,
          );
          final right = await _inkBounds(
            tester,
            theme,
            const HerdrIcon(HerdrIconName.caretRight, tone: HerdrIconTone.fg),
            dpr,
            black: true,
          );
          final down = await _inkBounds(
            tester,
            theme,
            const HerdrIcon(HerdrIconName.caretDown, tone: HerdrIconTone.fg),
            dpr,
            black: true,
          );
          final up = await _inkBounds(
            tester,
            theme,
            const HerdrIcon(HerdrIconName.caretUp, tone: HerdrIconTone.fg),
            dpr,
            black: true,
          );
          // caret-right's base is its ink height; caret-down / -up's is its ink width
          expect(
            (right.height - capH.height).abs(),
            lessThanOrEqualTo(1.0),
            reason: 'caret-right base ${right.height} vs cap ${capH.height}',
          );
          expect(
            (down.width - capH.height).abs(),
            lessThanOrEqualTo(1.0),
            reason: 'caret-down base ${down.width} vs cap ${capH.height}',
          );
          expect(
            (up.width - capH.height).abs(),
            lessThanOrEqualTo(1.0),
            reason: 'caret-up base ${up.width} vs cap ${capH.height}',
          );
          // the triangle stays inside the 16dp box (clipped, centered)
          for (final r in [right, down, up]) {
            expect(r.width, lessThanOrEqualTo(16));
            expect(r.height, lessThanOrEqualTo(16));
          }
        },
      );

      test('contrast of the foreground / background pairs of the new components (text >= 4.5, icons >= 3)', () {
        final pairs = <String, (Color, Color, double)>{
          'back icon fg on bar surface': (tokens.fg, tokens.surface, 3),
          'icon cell fg on bar surface': (tokens.fg, tokens.surface, 3),
          'close icon muted on sheet header': (
            tokens.muted,
            tokens.surfaceElevated,
            3,
          ),
          'row chevron muted on surface': (tokens.muted, tokens.surface, 3),
          'row chevron muted on selected row': (
            tokens.muted,
            tokens.selectedRowSurface,
            3,
          ),
          'row chevron accent on selected row': (
            tokens.accent,
            tokens.selectedRowSurface,
            3,
          ),
          'collapsible chevron accent on surface': (
            tokens.accent,
            tokens.surface,
            3,
          ),
          'caret accent on surface': (tokens.accent, tokens.surface, 3),
          'popover label fg on bar': (tokens.fg, tokens.surface, 4.5),
          'open popover label fg on elevated': (
            tokens.fg,
            tokens.surfaceElevated,
            4.5,
          ),
          'danger popover on dangerBg@surface': (
            tokens.danger,
            Color.alphaBlend(tokens.dangerBg, tokens.surface),
            4.5,
          ),
          'open danger popover on elevated': (
            tokens.danger,
            tokens.surfaceElevated,
            4.5,
          ),
          'selected segment accent on elevated': (
            tokens.accent,
            tokens.surfaceElevated,
            4.5,
          ),
          'unselected segment fg on surface': (tokens.fg, tokens.surface, 4.5),
          'bar title fg on bar': (tokens.fg, tokens.surface, 4.5),
          'terminal subtitle muted on bar': (tokens.muted, tokens.surface, 4.5),
          'read-only text muted on elevated': (
            tokens.muted,
            tokens.surfaceElevated,
            4.5,
          ),
          'banner title on tone bg (warn)': (
            tokens.warn,
            Color.alphaBlend(tokens.warnBg, tokens.surface),
            4.5,
          ),
          'action cue accent on surface': (tokens.accent, tokens.surface, 4.5),
          'chip label (ok) on okBg@surface': (
            tokens.ok,
            Color.alphaBlend(tokens.okBg, tokens.surface),
            4.5,
          ),
        };
        for (final e in pairs.entries) {
          expect(
            _contrastRatio(e.value.$1, e.value.$2),
            greaterThanOrEqualTo(e.value.$3),
            reason: '$mode ${e.key}',
          );
        }
      });
    });
  }
}
