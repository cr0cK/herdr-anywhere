import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const motionSettings = {
    'motion enabled': FakeAccessibilityFeatures(),
    'Android Remove animations': FakeAccessibilityFeatures(
      disableAnimations: true,
    ),
    'iOS Reduce Motion': FakeAccessibilityFeatures(reduceMotion: true),
  };
  final modals = {
    HerdrModalDialog: HerdrModalDialog.show<void>,
    HerdrBottomSheet: HerdrBottomSheet.show<void>,
  };

  for (final modal in modals.entries) {
    for (final brightness in Brightness.values) {
      for (final setting in motionSettings.entries) {
        testWidgets('${modal.key} opens and closes in $brightness with '
            '${setting.key}', (tester) async {
          final dispatcher = tester.platformDispatcher;
          dispatcher.accessibilityFeaturesTestValue = setting.value;
          addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
          final reduceMotion =
              setting.value.disableAnimations || setting.value.reduceMotion;

          await tester.pumpWidget(
            MaterialApp(
              theme: brightness == Brightness.light
                  ? HerdrTheme.light()
                  : HerdrTheme.dark(),
              home: Builder(
                builder: (context) => HerdrScaffold(
                  body: Center(
                    child: HerdrPrimaryButton(
                      label: 'OPEN',
                      onPressed: () => modal.value(
                        context: context,
                        builder: (_) => modal.key == HerdrModalDialog
                            ? const HerdrModalDialog(
                                title: 'Modal',
                                child: Text('Modal body'),
                              )
                            : const HerdrBottomSheet(
                                header: Text('Modal'),
                                body: Text('Modal body'),
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('OPEN'));
          await tester.pump();
          final content = find.byType(modal.key);
          final context = tester.element(content);
          final route = ModalRoute.of(context)!;
          expect(route.animation!.value, reduceMotion ? 1.0 : 0.0);
          final expectedDuration = reduceMotion
              ? Duration.zero
              : isNot(Duration.zero);
          expect(route.transitionDuration, expectedDuration);
          expect(route.reverseTransitionDuration, expectedDuration);

          if (!reduceMotion) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(route.animation!.value, inExclusiveRange(0, 1));
            await tester.pumpAndSettle();
          }
          expect(route.animation!.status, AnimationStatus.completed);

          Navigator.of(context).pop();
          await tester.pump();
          if (!reduceMotion) {
            expect(content, findsOneWidget);
            await tester.pump(const Duration(milliseconds: 16));
            expect(route.animation!.value, inExclusiveRange(0, 1));
            await tester.pumpAndSettle();
          }
          expect(content, findsNothing);
        });
      }
    }
  }
}
