import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:material_ui/material_ui.dart';

import 'test_harness.dart';

const _hostId = '11111111-1111-4111-8111-111111111111';
const _hostName = 'Test host';

void main() {
  const platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  const routes = [
    (
      label: '+ ADD HOST',
      path: '/hosts/new',
      screen: MachineFormScreen,
      caller: MachinesScreen,
    ),
    (
      label: _hostName,
      path: '/hosts/$_hostId',
      screen: MachineDiagnosticsScreen,
      caller: MachinesScreen,
    ),
    (
      label: 'EDIT PROFILE',
      path: '/hosts/$_hostId/edit',
      screen: MachineFormScreen,
      caller: MachineDiagnosticsScreen,
    ),
  ];

  for (final routeCase in routes) {
    for (final reduceMotion in [false, true]) {
      testWidgets('${routeCase.path} push and system back with reduced motion '
          '${reduceMotion ? 'on' : 'off'}', (tester) async {
        final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
        final dispatcher = tester.platformDispatcher;
        dispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
          disableAnimations: reduceMotion && !isIOS,
          reduceMotion: reduceMotion && isIOS,
        );
        addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
        tester.view.physicalSize = const Size(390, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final harness = MachineUiHarness();
        addTearDown(harness.dispose);
        await harness.machineRepo.save(
          MachineProfile(
            id: _hostId,
            name: _hostName,
            host: 'test.example.net',
            username: 'test',
            autoConnect: false,
            createdAt: DateTime.utc(2026, 12, 11),
          ),
        );
        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();
        if (routeCase.caller == MachineDiagnosticsScreen) {
          await tester.tap(find.text(_hostName));
          await tester.pumpAndSettle();
        }

        await tester.tap(find.text(routeCase.label));
        await tester.pump();
        final screen = find.byType(routeCase.screen);
        final incoming = find.byType(routeCase.screen, skipOffstage: false);
        final route =
            ModalRoute.of(tester.element(incoming))!
                as TransitionRoute<dynamic>;
        expect(route.settings.name, routeCase.path);
        final animation = route.animation!;
        expect(animation.value, reduceMotion ? 1.0 : 0.0);

        if (reduceMotion) {
          expect(screen, findsOneWidget);
          expect(tester.getTopLeft(screen), Offset.zero);
        } else {
          await tester.pump(const Duration(milliseconds: 16));
          expect(animation.value, inExclusiveRange(0.0, 1.0));
          if (isIOS) {
            expect(tester.getTopLeft(screen).dx, greaterThan(0.0));
          }
        }
        await tester.pumpAndSettle();
        expect(animation.isCompleted, isTrue);
        expect(tester.getTopLeft(screen), Offset.zero);
        expect(route.popGestureEnabled, isTrue);

        await tester.binding.handlePopRoute();
        await tester.pump();
        if (reduceMotion) {
          expect(animation.isDismissed, isTrue);
        } else {
          await tester.pump(const Duration(milliseconds: 16));
          expect(animation.value, inExclusiveRange(0.0, 1.0));
        }
        await tester.pumpAndSettle();
        expect(screen, findsNothing);
        expect(find.byType(routeCase.caller), findsOneWidget);
      }, variant: platforms);
    }
  }
}
