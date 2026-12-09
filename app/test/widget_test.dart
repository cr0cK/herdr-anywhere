import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'machines/test_harness.dart';

void main() {
  testWidgets(
    'MyApp switches between Light and Dark HerdrThemeTokens via ThemeMode.system',
    (WidgetTester tester) async {
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final harness = MachineUiHarness();
      addTearDown(harness.dispose);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpWidget(harness.buildApp());
      await tester.pumpAndSettle();

      final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(materialApp.themeMode, ThemeMode.system);

      final lightContext = tester.element(find.byType(Scaffold));
      expect(
        Theme.of(lightContext).extension<HerdrThemeTokens>(),
        HerdrThemeTokens.light(),
      );
      expect(lightContext.herdrTheme, HerdrThemeTokens.light());
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        HerdrThemeTokens.light().bg,
      );

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();

      final darkContext = tester.element(find.byType(Scaffold));
      expect(
        Theme.of(darkContext).extension<HerdrThemeTokens>(),
        HerdrThemeTokens.dark(),
      );
      expect(darkContext.herdrTheme, HerdrThemeTokens.dark());
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        HerdrThemeTokens.dark().bg,
      );
    },
  );

  // Boot screens (`NAV.md` §4.0 *Header per screen*): the `/machines` bar
  // without back, `!N` or count, titled `HOSTS`, whatever the viewport.
  for (final brightness in Brightness.values) {
    for (final size in const [
      Size(390, 780),
      Size(768, 1024),
      Size(844, 390),
      Size(1024, 768),
    ]) {
      final label =
          '${brightness.name} ${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('loading screen: centered HOSTS title only [$label]', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        final harness = MachineUiHarness();
        addTearDown(harness.dispose);

        // The transport pool never resolves: the app stays on its boot screen.
        await tester.pumpWidget(
          MyApp(
            machineRepository: harness.machineRepo,
            knownHostRepository: harness.knownHostRepo,
            storeLock: harness.storeLock,
            transportPoolFactory: () =>
                Completer<TransportPoolController>().future,
          ),
        );
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byType(HerdrTopBar), findsOneWidget);
        expect(find.text('HOSTS'), findsOneWidget);
        expect(find.text('HERDR'), findsNothing);
        expect(find.byType(HerdrBackButton), findsNothing);
        expect(find.byType(HerdrPopoverButton), findsNothing);
        expect(find.textContaining('HOSTS ('), findsNothing);
        expect(
          tester.getCenter(find.text('HOSTS')).dx,
          closeTo(size.width / 2, 1),
        );
      });

      testWidgets('init error screen: HOSTS title and gutter banner [$label]', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        final harness = MachineUiHarness();
        addTearDown(harness.dispose);

        await tester.pumpWidget(
          MyApp(
            machineRepository: harness.machineRepo,
            knownHostRepository: harness.knownHostRepo,
            storeLock: harness.storeLock,
            transportPoolFactory: () async => throw StateError('boom'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Failed to initialize host storage'), findsOneWidget);
        expect(find.text('HOSTS'), findsOneWidget);
        expect(find.text('Hosts'), findsNothing);
        expect(find.text('Initialization error'), findsNothing);
        expect(find.byType(HerdrBackButton), findsNothing);
        expect(find.byType(HerdrPopoverButton), findsNothing);
        expect(
          tester.getCenter(find.text('HOSTS')).dx,
          closeTo(size.width / 2, 1),
        );
        final banner = find.byType(HerdrBanner);
        expect(tester.widget<HerdrBanner>(banner).inset, 12);
        expect(tester.getRect(banner).left, 0);
        expect(
          tester
              .getRect(
                find
                    .descendant(of: banner, matching: find.byType(Container))
                    .first,
              )
              .left,
          12,
        );
      });
    }
  }
}
