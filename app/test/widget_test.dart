import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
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
}
