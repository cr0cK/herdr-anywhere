/// NAV-P7 Acceptance: the `OPEN FEED` gate of Host Details (`NAV.md` §4.1).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'harness_core.dart';

const _m1 = '11111111-1111-4111-8111-111111111111';

const _sizes = <Size>[
  Size(390, 780),
  Size(768, 1024),
  Size(844, 390),
  Size(1024, 768),
];

MachineProfile _machine() => MachineProfile(
  id: _m1,
  name: 'mbp',
  host: 'mbp.tail91a.ts.net',
  port: 22,
  username: 'alexis',
  authMode: AuthMode.tailscaleSsh,
  createdAt: DateTime.utc(2026, 11, 22),
);

Future<MachineUiHarness> _harness({String? raw}) async {
  final harness = MachineUiHarness(
    initialKv: {
      machinesStorageKey:
          raw ??
          jsonEncode({
            'schemaVersion': 1,
            'machines': [_machine().toJson()],
            'quarantined': const <Object?>[],
          }),
    },
  );
  addTearDown(harness.dispose);
  await harness.controller.initialize();
  return harness;
}

Future<void> _pumpDetails(
  WidgetTester tester,
  MachineUiHarness harness,
  Brightness brightness, {
  FutureOr<void> Function(MachineProfile)? hook,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: brightness == Brightness.dark
          ? HerdrTheme.dark()
          : HerdrTheme.light(),
      home: MachineDiagnosticsScreen(
        controller: harness.controller,
        machineId: _m1,
        onOpenFeedForHost: hook,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _connect(MachineUiHarness harness, ConnectionPhase phase) {
  harness.gateway.emitState(
    MachineTransportState(
      machineId: _m1,
      phase: phase,
      intent: ConnectionIntent.manualActive,
      serverVersion: '0.9.0',
    ),
  );
}

void main() {
  for (final brightness in Brightness.values) {
    for (final size in _sizes) {
      final tag =
          '${brightness.name} ${size.width.toInt()}x${size.height.toInt()}';

      testWidgets(
        'OPEN FEED failure keeps the retry reachable at 844x150 ($tag)',
        (tester) async {
          if (size != const Size(390, 780)) return;
          tester.view.physicalSize = const Size(844, 150);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);
          final harness = await _harness();
          _connect(harness, ConnectionPhase.connected);
          var calls = 0;
          await _pumpDetails(
            tester,
            harness,
            brightness,
            hook: (_) {
              calls++;
              throw StateError('boom ${'very long ' * 60}');
            },
          );
          tester
              .widget<HerdrPrimaryButton>(
                find.widgetWithText(HerdrPrimaryButton, 'OPEN FEED'),
              )
              .onPressed!();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final screen = Offset.zero & const Size(844, 150);
          // The retry stays in the viewport, the banner is reachable by scrolling.
          expect(
            screen.contains(tester.getCenter(find.text('OPEN FEED'))),
            isTrue,
          );
          await tester.scrollUntilVisible(
            find.text('Open feed failed'),
            -50,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            screen.contains(
              tester.getRect(find.text('Open feed failed')).center,
            ),
            isTrue,
          );
          await tester.tap(find.text('OPEN FEED'));
          await tester.pumpAndSettle();
          expect(calls, 2);
        },
      );

      testWidgets(
        'OPEN FEED is disabled while pending and shows a failure ($tag)',
        (tester) async {
          await tester.binding.setSurfaceSize(size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final harness = await _harness();
          _connect(harness, ConnectionPhase.connected);
          var calls = 0;
          final pending = Completer<void>();
          await _pumpDetails(
            tester,
            harness,
            brightness,
            hook: (_) {
              calls++;
              return pending.future;
            },
          );
          // Two activations in the same frame (before any rebuild).
          final button = tester.widget<HerdrPrimaryButton>(
            find.widgetWithText(HerdrPrimaryButton, 'OPEN FEED'),
          );
          button.onPressed!();
          button.onPressed!();
          await tester.pump();
          expect(calls, 1);
          // The pending rebuild disables the button itself.
          expect(
            tester
                .widget<HerdrPrimaryButton>(
                  find.widgetWithText(HerdrPrimaryButton, 'OPEN FEED'),
                )
                .onPressed,
            isNull,
          );
          pending.completeError(StateError('boom ${'very long ' * 60}'));
          await tester.pumpAndSettle();
          expect(find.textContaining('Failed to open feed'), findsOneWidget);
          expect(tester.takeException(), isNull);
          // On screen even in landscape, and the retry stays reachable.
          // Scrolled to the bottom: the pinned banner is still in the viewport.
          final scrollable = find.byType(Scrollable).first;
          await tester.drag(scrollable, const Offset(0, -2000));
          await tester.pumpAndSettle();
          final screen = Offset.zero & size;
          expect(
            screen.contains(
              tester.getRect(find.text('Open feed failed')).bottomRight,
            ),
            isTrue,
          );
          expect(
            screen.contains(
              tester.getRect(find.textContaining('Failed to open feed')).center,
            ),
            isTrue,
          );
          expect(
            screen.contains(tester.getCenter(find.text('OPEN FEED'))),
            isTrue,
          );
          await tester.tap(find.text('OPEN FEED'));
          await tester.pump();
          expect(calls, 2);
        },
      );

      testWidgets('OPEN FEED present and enabled when canOpenFeed ($tag)', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final harness = await _harness();
        _connect(harness, ConnectionPhase.connected);
        var opened = 0;
        await _pumpDetails(tester, harness, brightness, hook: (_) => opened++);
        expect(find.text('OPEN FEED'), findsOneWidget);
        await tester.tap(find.text('OPEN FEED'));
        await tester.pumpAndSettle();
        expect(opened, 1);
      });

      testWidgets('OPEN FEED absent without a hook ($tag)', (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final harness = await _harness();
        _connect(harness, ConnectionPhase.connected);
        await _pumpDetails(tester, harness, brightness);
        expect(find.text('OPEN FEED'), findsNothing);
      });

      testWidgets('OPEN FEED absent while not connected, hook present ($tag)', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final harness = await _harness();
        await _pumpDetails(tester, harness, brightness, hook: (_) {});
        // Phase gate: a disconnected host offers CONNECT, never OPEN FEED.
        expect(find.text('OPEN FEED'), findsNothing);
        expect(find.text('CONNECT'), findsOneWidget);
      });

      testWidgets('OPEN FEED absent while storage blocks connections ($tag)', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final harness = await _harness();
        _connect(harness, ConnectionPhase.connected);
        await harness.kvStore.write(knownHostsStorageKey, '{corrupt');
        await harness.controller.refreshKnownHostsOnly();
        await _pumpDetails(tester, harness, brightness, hook: (_) {});
        expect(find.text('OPEN FEED'), findsNothing);
      });
    }
  }
}
