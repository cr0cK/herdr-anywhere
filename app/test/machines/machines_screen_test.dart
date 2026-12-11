import 'dart:async';
import 'dart:convert';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machine_unavailable_screen.dart';
import 'package:herdr_anywhere/src/machines/machines.dart'
    show MachineDiagnosticsScreen, MachineFormScreen, MachinesScreen;
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'test_harness.dart';

const String _fp1 = 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
const String _fp2 = 'SHA256:9xR4mN2qV8pL0wT5kY1bF7cZ3hD6gJ8sE4uA2vP1nM0';
const String _missingHostId = '44444444-4444-4444-8444-444444444444';

MachineProfile _machine({
  required String id,
  required String name,
  required String host,
  String username = 'alexis',
  String? sessionName,
  String? customSocketPath,
  bool autoConnect = false,
}) {
  return MachineProfile(
    id: id,
    name: name,
    host: host,
    port: 22,
    username: username,
    sessionName: sessionName,
    customSocketPath: customSocketPath,
    autoConnect: autoConnect,
    createdAt: DateTime.utc(2026, 11, 22),
  );
}

String _encodeMachines(
  List<MachineProfile> machines, {
  List<Object?> quarantined = const <Object?>[],
}) {
  return jsonEncode({
    'schemaVersion': 1,
    'machines': machines.map((m) => m.toJson()).toList(),
    'quarantined': quarantined,
  });
}

String _encodeKnownHosts({
  int nextPinRevision = 2,
  List<KnownHostPin> pins = const <KnownHostPin>[],
  List<Object?> quarantined = const <Object?>[],
}) {
  return jsonEncode({
    'schemaVersion': 1,
    'nextPinRevision': nextPinRevision,
    'pins': pins.map((p) => p.toJson()).toList(),
    'quarantined': quarantined,
  });
}

Finder _addHostButton() => find.widgetWithText(FilledButton, '+ ADD HOST');

Finder _reconnectButton() => find.widgetWithText(OutlinedButton, 'RECONNECT');

void main() {
  for (final brightness in Brightness.values) {
    final themeLabel = brightness.name;

    group('Named host routes ($themeLabel theme)', () {
      final host = _machine(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Routed Host',
        host: 'routed.tail91a.ts.net',
        username: 'operator',
      );
      final savedHostStore = {
        machinesStorageKey: _encodeMachines([host]),
      };

      Future<void> pumpRoute(WidgetTester tester, Widget app) async {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        await tester.pumpWidget(app);
      }

      testWidgets('missing initial edit route returns to the resolved root', (
        tester,
      ) async {
        final harness = MachineUiHarness();
        addTearDown(harness.dispose);

        await pumpRoute(
          tester,
          harness.buildApp(initialRoute: '/hosts/$_missingHostId/edit'),
        );
        await tester.pumpAndSettle();

        expect(find.byType(MachineFormScreen), findsNothing);
        expect(find.text('EDIT'), findsOneWidget);
        expect(find.text('Host not found'), findsOneWidget);
        await tester.tap(find.byType(HerdrBackButton));
        await tester.pumpAndSettle();

        expect(find.text('MANAGE HOSTS (0)'), findsOneWidget);
        expect(
          tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
          isFalse,
        );
      });

      testWidgets('missing named edit push returns to its caller', (
        tester,
      ) async {
        final harness = MachineUiHarness(initialKv: savedHostStore);
        addTearDown(harness.dispose);

        await pumpRoute(tester, harness.buildApp());
        await tester.pumpAndSettle();
        final nav = tester.state<NavigatorState>(find.byType(Navigator));
        final edit = nav.pushNamed<bool>('/hosts/$_missingHostId/edit');
        await tester.pumpAndSettle();

        expect(find.byType(MachineFormScreen), findsNothing);
        expect(find.text('Host not found'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        expect(await edit, isNull);
        expect(find.text('MANAGE HOSTS (1)'), findsOneWidget);
        expect(find.text(host.name), findsOneWidget);
      });

      testWidgets('initial edit waits for the saved profile and prefills it', (
        tester,
      ) async {
        final harness = MachineUiHarness(initialKv: savedHostStore);
        addTearDown(harness.dispose);
        final releaseStore = Completer<void>();
        final lock = harness.storeLock.run(() => releaseStore.future);
        try {
          await pumpRoute(
            tester,
            harness.buildApp(initialRoute: '/hosts/${host.id}/edit'),
          );
          await tester.pump();

          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          expect(find.byType(MachineFormScreen), findsNothing);
          expect(find.text('Host not found'), findsNothing);
        } finally {
          releaseStore.complete();
          await lock;
        }
        await tester.pumpAndSettle();

        expect(find.text('EDIT: ${host.name}'), findsOneWidget);
        expect(find.text(host.host), findsOneWidget);
        expect(find.text(host.username), findsOneWidget);
        expect(find.text('SAVE'), findsOneWidget);
      });

      for (final isEdit in [true, false]) {
        testWidgets(
          '${isEdit ? 'Edit' : 'Details'} named push shows loading while '
          'the startup store read is pending',
          (tester) async {
            final harness = MachineUiHarness(initialKv: savedHostStore);
            addTearDown(harness.dispose);
            final path = '/hosts/${host.id}${isEdit ? '/edit' : ''}';
            final releaseStore = Completer<void>();
            final lock = harness.storeLock.run(() => releaseStore.future);
            try {
              await pumpRoute(tester, harness.buildApp(initialRoute: path));
              final nav = tester.state<NavigatorState>(find.byType(Navigator));
              unawaited(nav.pushNamed<void>(path));
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 400));

              final unavailable = find.byType(MachineUnavailableScreen);
              expect(unavailable, findsOneWidget);
              expect(
                tester
                    .widget<MachineUnavailableScreen>(unavailable)
                    .controller
                    .isLoading,
                isTrue,
              );
              expect(
                find.descendant(
                  of: unavailable,
                  matching: find.byType(CircularProgressIndicator),
                ),
                findsOneWidget,
              );
              expect(find.text('Host not found'), findsNothing);
            } finally {
              releaseStore.complete();
              await lock;
            }
            await tester.pumpAndSettle();

            expect(find.byType(MachineUnavailableScreen), findsNothing);
            if (isEdit) {
              expect(find.text('EDIT: ${host.name}'), findsOneWidget);
              expect(find.text(host.host), findsOneWidget);
            } else {
              expect(find.byType(MachineDiagnosticsScreen), findsOneWidget);
              expect(find.text(host.name), findsOneWidget);
              expect(find.text('Intent'), findsOneWidget);
            }
          },
        );
      }

      testWidgets('locked store Retry opens the saved edit on the same route', (
        tester,
      ) async {
        final harness = MachineUiHarness(initialKv: savedHostStore);
        addTearDown(harness.dispose);
        harness.kvStore.simulatedKeyReadErrors[machinesStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );

        await pumpRoute(
          tester,
          harness.buildApp(initialRoute: '/hosts/${host.id}/edit'),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Secure storage temporarily unavailable'),
          findsOneWidget,
        );
        expect(find.text('Host not found'), findsNothing);
        expect(find.byType(MachineFormScreen), findsNothing);

        harness.kvStore.simulatedKeyReadErrors.clear();
        await tester.tap(find.widgetWithText(FilledButton, 'RETRY'));
        await tester.pumpAndSettle();

        expect(find.text('EDIT: ${host.name}'), findsOneWidget);
        expect(find.text(host.host), findsOneWidget);
      });

      testWidgets('missing Host Details shows a banner and preserves Back', (
        tester,
      ) async {
        final harness = MachineUiHarness();
        addTearDown(harness.dispose);
        await pumpRoute(tester, harness.buildApp());
        await tester.pumpAndSettle();
        final nav = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(nav.pushNamed('/hosts/$_missingHostId'));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));

        final details = find.byType(MachineDiagnosticsScreen);
        expect(details, findsOneWidget);
        expect(find.text('HOST DETAILS'), findsOneWidget);
        expect(find.text('Host not found'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(MachineFormScreen), findsNothing);

        await tester
            .widget<MachineDiagnosticsScreen>(details)
            .controller
            .reloadStores();
        await tester.pumpAndSettle();
        expect(find.text('Host not found'), findsOneWidget);

        await tester.tap(find.byType(HerdrBackButton));
        await tester.pumpAndSettle();
        expect(find.text('MANAGE HOSTS (0)'), findsOneWidget);
      });

      testWidgets('saving a deleted host keeps its profile and password gone', (
        tester,
      ) async {
        final passwordHost = host.copyWith(
          authMode: AuthMode.password,
          rememberPassword: true,
        );
        final other = _machine(
          id: '22222222-2222-4222-8222-222222222222',
          name: 'Other Host',
          host: 'other.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([passwordHost, other]),
          },
        );
        addTearDown(harness.dispose);
        final credentials = SecureCredentialRepository(store: harness.kvStore);
        await credentials.setPassword(host.id, 'original-test-password');

        await pumpRoute(tester, harness.buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text(host.name));
        await tester.pumpAndSettle();
        await tester.tap(find.text('EDIT PROFILE'));
        await tester.pumpAndSettle();
        final form = find.byType(MachineFormScreen);
        final controller = tester.widget<MachineFormScreen>(form).controller;
        final changePassword = find.text('CHANGE PASSWORD');
        await tester.ensureVisible(changePassword);
        await tester.tap(changePassword);
        await tester.pumpAndSettle();
        final passwordInput = find.descendant(
          of: find.widgetWithText(HerdrTextField, 'SSH Password'),
          matching: find.byType(EditableText),
        );
        await tester.ensureVisible(passwordInput);
        await tester.enterText(passwordInput, 'replacement-test-password');

        await controller.deleteMachine(host.id);
        await tester.pumpAndSettle();
        expect(await harness.machineRepo.getMachine(host.id), isNull);
        expect(
          (await credentials.getPassword(host.id)).kind,
          CredentialLookupKind.missing,
        );

        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pumpAndSettle();

        expect(await harness.machineRepo.getMachine(host.id), isNull);
        expect(await harness.machineRepo.getMachine(other.id), isNotNull);
        expect(
          (await credentials.getPassword(host.id)).kind,
          CredentialLookupKind.missing,
        );
        expect(form, findsOneWidget);
        expect(find.text('Unable to save host'), findsOneWidget);
        expect(find.text('This host was deleted.'), findsOneWidget);

        await tester.tap(find.byType(HerdrBackButton));
        await tester.pumpAndSettle();
        expect(find.text('MANAGE HOSTS (1)'), findsOneWidget);
        expect(find.text(other.name), findsOneWidget);
      });

      testWidgets(
        'saving an existing host updates its profile and returns to Details',
        (tester) async {
          final harness = MachineUiHarness(initialKv: savedHostStore);
          addTearDown(harness.dispose);
          await pumpRoute(tester, harness.buildApp());
          await tester.pumpAndSettle();
          await tester.tap(find.text(host.name));
          await tester.pumpAndSettle();
          await tester.tap(find.text('EDIT PROFILE'));
          await tester.pumpAndSettle();

          const newName = 'Renamed Host';
          await tester.enterText(
            find.descendant(
              of: find.widgetWithText(HerdrTextField, 'Display Name'),
              matching: find.byType(EditableText),
            ),
            newName,
          );
          await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
          await tester.pumpAndSettle();

          final persisted = await harness.machineRepo.listMachines();
          expect(persisted.single.id, host.id);
          expect(persisted.single.name, newName);
          expect(find.byType(MachineFormScreen), findsNothing);
          expect(find.byType(MachineDiagnosticsScreen), findsOneWidget);
          expect(find.text('Host not found'), findsNothing);
        },
      );

      for (final keepOtherHost in [true, false]) {
        testWidgets('deleting from Host Details exits without a missing banner '
            '(${keepOtherHost ? 'another host remains' : 'last host'})', (
          tester,
        ) async {
          final other = _machine(
            id: '22222222-2222-4222-8222-222222222222',
            name: 'Other Host',
            host: 'other.tail91a.ts.net',
          );
          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([
                host,
                if (keepOtherHost) other,
              ]),
            },
          );
          addTearDown(harness.dispose);
          await pumpRoute(tester, harness.buildApp());
          await tester.pumpAndSettle();
          await tester.tap(find.text(host.name));
          await tester.pumpAndSettle();
          await tester.tap(find.text('EDIT PROFILE'));
          await tester.pumpAndSettle();
          final delete = find.widgetWithText(OutlinedButton, 'DELETE MACHINE');
          await tester.ensureVisible(delete);
          await tester.tap(delete);
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'Delete'));

          for (var frame = 0; frame < 60; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(find.text('Host not found'), findsNothing);
            if (!tester.binding.hasScheduledFrame) break;
          }
          expect(find.byType(MachineDiagnosticsScreen), findsNothing);
          expect(
            find.text('MANAGE HOSTS (${keepOtherHost ? 1 : 0})'),
            findsOneWidget,
          );
          if (keepOtherHost) {
            expect(find.text(other.name), findsOneWidget);
          } else {
            expect(
              tester.state<NavigatorState>(find.byType(Navigator)).canPop(),
              isFalse,
            );
          }
        });
      }
    });

    group('MachinesScreen ($themeLabel theme)', () {
      testWidgets(
        'renders SSH-EMPTY with the MANAGE HOSTS (0) title only, pinned SSH KEYS + + ADD HOST footer, 40dp CTA, and navigates to NEW HOST',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final harness = MachineUiHarness();
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);

          expect(find.text('MANAGE HOSTS (0)'), findsOneWidget);
          expect(find.text('KEYS'), findsNothing);
          expect(find.text('SSH KEYS'), findsOneWidget);
          expect(find.byType(HerdrBackButton), findsNothing);
          expect(find.byType(HerdrPopoverButton), findsNothing);
          expect(
            find.text('TAILSCALE SSH · PASSWORD · KEY │ PROTOCOL 22'),
            findsNothing,
          );
          expect(find.text('MULTI-AUTH'), findsNothing);
          expect(find.text('NO HOSTS'), findsOneWidget);
          expect(find.text('Connect a Herdr host'), findsOneWidget);
          expect(find.text('+ ADD HOST'), findsOneWidget);
          expect(find.text('RECONNECT'), findsNothing);

          expect(tester.getSize(find.byType(HerdrTopBar)).height, 40);
          final addBtn = find.widgetWithText(FilledButton, '+ ADD HOST');
          expect(tester.getSize(addBtn).height, 40);

          await tester.tap(addBtn);
          await tester.pumpAndSettle();
          expect(find.text('NEW HOST'), findsOneWidget);
          expect(find.text('Display Name'), findsOneWidget);
        },
      );

      testWidgets(
        'renders SSH-MACHINES with 0 inline row buttons, >=48dp rows, chevron, and row tap opens Host Details -> FEED',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'MacBook Pro M3',
            host: 'mbp-m3.tail91a.ts.net',
          );
          final m2 = _machine(
            id: '22222222-2222-4222-8222-222222222222',
            name: 'Workstation Linux',
            host: 'devbox.tail91a.ts.net',
          );
          final m3 = _machine(
            id: '33333333-3333-4333-8333-333333333333',
            name: 'Build Rig',
            host: '100.88.14.9',
            sessionName: 'ci',
          );

          MachineProfile? openedConnected;
          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1, m2, m3]),
            },
            onOpenConnectedMachine: (m) => openedConnected = m,
          );
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);

          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.connected,
              intent: ConnectionIntent.manualActive,
              serverVersion: '0.9.0',
              lastPingRtt: const Duration(milliseconds: 14),
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m2.id,
              phase: ConnectionPhase.awaitingAuthCheck,
              intent: ConnectionIntent.manualActive,
              authCheck: AuthCheckState(
                handshakeId: 2,
                authUrl: 'https://login.tailscale.com/a/abc123',
                startedAt: DateTime.utc(2026, 11, 24),
              ),
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m3.id,
              phase: ConnectionPhase.error,
              intent: ConnectionIntent.manualActive,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.hostKeyMismatch,
                message: 'Mismatch',
                isRetryable: false,
              ),
              mismatchDetails: HostKeyMismatchDetails(
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp2,
                expectedPinVersion: 1,
                hostPortKey: m3.hostPortKey,
                previousKeyType: 'ssh-ed25519',
                previousFingerprintSha256: _fp1,
                previousTrustedAt: DateTime.utc(2026, 11, 18),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('MANAGE HOSTS (3)'), findsOneWidget);
          expect(find.text('MacBook Pro M3'), findsOneWidget);
          expect(find.text('LIVE'), findsOneWidget);
          expect(find.text('14ms'), findsOneWidget);
          expect(find.text('Workstation Linux'), findsOneWidget);
          expect(find.text('AUTH'), findsOneWidget);
          expect(find.text('Build Rig'), findsOneWidget);
          expect(find.text('ERR'), findsOneWidget);

          // Pure direct-tap list: zero inline row buttons; trailing chevron only.
          expect(find.byType(HerdrInlineCliButton), findsNothing);
          expect(find.text('DIAG'), findsNothing);
          expect(find.text('EDIT'), findsNothing);
          expect(find.text('VERIFY'), findsNothing);
          expect(find.byType(HerdrRowChevron), findsNWidgets(3));
          expect(find.text('▸'), findsNothing);

          for (final row in tester.widgetList<HerdrCliRow>(
            find.byType(HerdrCliRow),
          )) {
            final rowSize = tester.getSize(find.byWidget(row));
            expect(rowSize.height, greaterThanOrEqualTo(48));
          }

          // Tapping row opens Host Details (no auto-pop modal, no direct jump);
          // tapping OPEN FEED invokes onOpenConnectedMachine hook.
          await tester.tap(find.text('MacBook Pro M3'));
          await tester.pumpAndSettle();
          expect(openedConnected, isNull);
          expect(find.text('Server'), findsOneWidget);
          await tester.tap(find.text('OPEN FEED'));
          await tester.pumpAndSettle();
          expect(openedConnected?.id, m1.id);
        },
      );

      testWidgets(
        'renders all 7-phase host-row inline CLI button pairs and edge-taps inline buttons cleanly',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final hosts = [
            _machine(
              id: '11111111-1111-4111-8111-111111111111',
              name: 'Host Connected',
              host: 'h1.ts.net',
            ),
            _machine(
              id: '22222222-2222-4222-8222-222222222222',
              name: 'Host Disconnected',
              host: 'h2.ts.net',
            ),
            _machine(
              id: '33333333-3333-4333-8333-333333333333',
              name: 'Host Connecting',
              host: 'h3.ts.net',
            ),
            _machine(
              id: '44444444-4444-4444-8444-444444444444',
              name: 'Host Reconnecting',
              host: 'h4.ts.net',
            ),
            _machine(
              id: '55555555-5555-4555-8555-555555555555',
              name: 'Host TofuFirst',
              host: 'h5.ts.net',
            ),
            _machine(
              id: '66666666-6666-4666-8666-666666666666',
              name: 'Host TofuMismatch',
              host: 'h6.ts.net',
            ),
            _machine(
              id: '77777777-7777-4777-8777-777777777777',
              name: 'Host AuthCheck',
              host: 'h7.ts.net',
            ),
            _machine(
              id: '88888888-8888-4888-8888-888888888888',
              name: 'Host KeyMismatchError',
              host: 'h8.ts.net',
            ),
            _machine(
              id: '99999999-9999-4999-8999-999999999999',
              name: 'Host OtherError',
              host: 'h9.ts.net',
            ),
          ];
          var openedConnectedTap = false;
          final harness = MachineUiHarness(
            initialKv: {machinesStorageKey: _encodeMachines(hosts)},
            onOpenConnectedMachine: (_) => openedConnectedTap = true,
          );
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);

          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[0].id,
              phase: ConnectionPhase.connected,
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[1].id,
              phase: ConnectionPhase.disconnected,
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[2].id,
              phase: ConnectionPhase.connecting,
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[3].id,
              phase: ConnectionPhase.reconnecting,
              attempt: 2,
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[4].id,
              phase: ConnectionPhase.awaitingHostKey,
              hostKeyChallenge: HostKeyChallenge(
                correlationId: hosts[4].id,
                handshakeId: 1,
                hostPortKey: hosts[4].hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                isMismatch: false,
              ),
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[5].id,
              phase: ConnectionPhase.awaitingHostKey,
              hostKeyChallenge: HostKeyChallenge(
                correlationId: hosts[5].id,
                handshakeId: 2,
                hostPortKey: hosts[5].hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp2,
                isMismatch: true,
              ),
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[6].id,
              phase: ConnectionPhase.awaitingAuthCheck,
              authCheck: AuthCheckState(
                handshakeId: 3,
                authUrl: 'https://login.tailscale.com/a/host7',
                startedAt: DateTime.utc(2026, 11, 24),
              ),
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[7].id,
              phase: ConnectionPhase.error,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.hostKeyMismatch,
                message: 'Host key changed',
                isRetryable: false,
              ),
              mismatchDetails: HostKeyMismatchDetails(
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp2,
                expectedPinVersion: 1,
                hostPortKey: hosts[7].hostPortKey,
                previousKeyType: 'ssh-ed25519',
                previousFingerprintSha256: _fp1,
              ),
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: hosts[8].id,
              phase: ConnectionPhase.error,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.timeout,
                message: 'Timed out',
                isRetryable: true,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(HerdrInlineCliButton), findsNothing);

          Future<void> expectRowChip(String hostName, String chipLabel) async {
            final titleFinder = find.text(hostName);
            await tester.scrollUntilVisible(
              titleFinder,
              150,
              scrollable: find.byType(Scrollable).first,
            );
            await tester.pumpAndSettle();
            final rowFinder = find.ancestor(
              of: titleFinder,
              matching: find.byType(HerdrCliRow),
            );
            expect(rowFinder, findsOneWidget);
            expect(
              find.descendant(
                of: rowFinder,
                matching: find.byWidgetPredicate(
                  (w) => w is HerdrChip && w.label == chipLabel,
                ),
              ),
              findsOneWidget,
            );
          }

          await expectRowChip('Host Connected', 'LIVE');
          await expectRowChip('Host Disconnected', 'OFF');
          await expectRowChip('Host Connecting', 'CONN');
          await expectRowChip('Host Reconnecting', 'RETRY');
          await expectRowChip('Host TofuFirst', 'TOFU');
          await expectRowChip('Host TofuMismatch', 'KEY');
          await expectRowChip('Host AuthCheck', 'AUTH');
          await expectRowChip('Host KeyMismatchError', 'ERR');
          await expectRowChip('Host OtherError', 'ERR');

          // Tapping mismatch rows opens Host Details without auto-popping modal;
          // REVIEW KEY CHANGE opens TOFU-MISMATCH, and EDIT PROFILE opens FORM-EDIT.
          for (final mismatchHostName in const [
            'Host TofuMismatch',
            'Host KeyMismatchError',
          ]) {
            await tester.scrollUntilVisible(
              find.text(mismatchHostName),
              150,
              scrollable: find.byType(Scrollable).first,
            );
            await tester.pumpAndSettle();
            await tester.tap(find.text(mismatchHostName));
            await tester.pumpAndSettle();
            expect(find.byType(HerdrModalDialog), findsNothing);
            expect(find.byType(HerdrBackButton), findsOneWidget);
            if (mismatchHostName == 'Host TofuMismatch') {
              expect(
                tester
                    .widgetList<Text>(
                      find.descendant(
                        of: find.byType(HerdrFooterBar),
                        matching: find.byType(Text),
                      ),
                    )
                    .map((text) => text.data),
                ['REVIEW KEY CHANGE', 'CANCEL', 'EDIT PROFILE'],
              );
            }

            await tester.tap(
              find.widgetWithText(FilledButton, 'REVIEW KEY CHANGE'),
            );
            await tester.pumpAndSettle();
            expect(find.byType(HerdrModalDialog), findsOneWidget);
            expect(
              find.widgetWithText(OutlinedButton, 'Replace & Trust New Key'),
              findsOneWidget,
            );
            await tester.tap(
              find.descendant(
                of: find.byType(HerdrModalDialog),
                matching: find.widgetWithText(
                  FilledButton,
                  'Cancel (Keep Existing Pin)',
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.byType(HerdrModalDialog), findsNothing);

            await tester.tap(
              find.widgetWithText(OutlinedButton, 'EDIT PROFILE'),
            );
            await tester.pumpAndSettle();
            expect(find.textContaining('EDIT: '), findsOneWidget);
            await tester.tap(find.bySemanticsLabel('Back'));
            await tester.pumpAndSettle();
            await tester.tap(find.bySemanticsLabel('Back'));
            await tester.pumpAndSettle();
          }

          // Scroll back to top and tap Host Connected row -> opens Details cleanly
          // without triggering onOpenConnectedMachine prematurely.
          await tester.scrollUntilVisible(
            find.text('Host Connected'),
            -150,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Host Connected'));
          await tester.pumpAndSettle();
          expect(openedConnectedTap, isFalse);
          expect(find.text('Server'), findsOneWidget);
        },
      );

      testWidgets(
        'uses 32dp topbar and >=44dp rows in 844x390 landscape and exposes HerdrCliRow SemanticsAction.tap',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = const Size(844, 390);
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Landscape Host',
            host: 'land.ts.net',
          );
          final m2 = _machine(
            id: '22222222-2222-4222-8222-222222222222',
            name: 'Error Host',
            host: 'err.ts.net',
          );
          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1, m2]),
            },
          );
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m2.id,
              phase: ConnectionPhase.error,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.timeout,
                message: 'Handshake timed out',
                isRetryable: true,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.getSize(find.byType(HerdrTopBar)).height, 32.0);
          for (final row in tester.widgetList<HerdrCliRow>(
            find.byType(HerdrCliRow),
          )) {
            expect(
              tester.getSize(find.byWidget(row)).height,
              greaterThanOrEqualTo(44.0),
            );
          }
          final semHandle = tester.ensureSemantics();
          try {
            // Disconnected row does not duplicate "Disconnected" in semantics label.
            final rowNode = tester.getSemantics(
              find.bySemanticsLabel(
                RegExp(r'^Landscape Host, Disconnected,(?!.*Disconnected).*$'),
              ),
            );
            expect(
              rowNode.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );
            // Error row includes subtitle explanation in semantics label.
            expect(
              find.bySemanticsLabel(
                RegExp(r'^Error Host, Error, .*Handshake timed out$'),
              ),
              findsOneWidget,
            );
            expect(find.bySemanticsLabel('Edit Landscape Host'), findsNothing);
          } finally {
            semHandle.dispose();
          }
        },
      );

      testWidgets(
        'renders MACHINES-ERROR partial quarantine banner with Dismiss only (no reset)',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final valid = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Valid Host',
            host: 'valid.tail91a.ts.net',
          );
          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: jsonEncode({
                'schemaVersion': 1,
                'machines': [
                  valid.toJson(),
                  {'id': 'bad-id', 'name': 'Broken'},
                ],
              }),
            },
          );
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);

          expect(find.text('1 invalid machine record skipped'), findsOneWidget);
          expect(find.text('Valid Host'), findsOneWidget);
          expect(find.text('Dismiss'), findsOneWidget);
          expect(find.text('Reset Corrupted Store'), findsNothing);

          await tester.tap(find.widgetWithText(OutlinedButton, 'Dismiss'));
          await tester.pumpAndSettle();
          expect(find.text('1 invalid machine record skipped'), findsNothing);
          expect(find.text('Valid Host'), findsOneWidget);
        },
      );

      testWidgets(
        'renders MACHINES-CORRUPT, disables +/Reconnect All, and gates reset via RESET-STORE-CONFIRM',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final harness = MachineUiHarness(
            initialKv: {machinesStorageKey: '{not valid json'},
          );
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);

          expect(find.text('Saved machine store is corrupted'), findsOneWidget);
          final plusBtn = tester.widget<FilledButton>(_addHostButton());
          expect(plusBtn.onPressed, isNull);
          final reconnectAllBtn = tester.widget<OutlinedButton>(
            _reconnectButton(),
          );
          expect(reconnectAllBtn.onPressed, isNull);

          await tester.tap(
            find.widgetWithText(FilledButton, 'Reset Corrupted Store'),
          );
          await tester.pumpAndSettle();

          expect(find.text('Reset Corrupted Store?'), findsOneWidget);

          // Cancel returns to corrupt banner.
          await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
          await tester.pumpAndSettle();
          expect(find.text('Saved machine store is corrupted'), findsOneWidget);

          // Confirm resets to MACHINES-EMPTY.
          await tester.tap(
            find.widgetWithText(FilledButton, 'Reset Corrupted Store'),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'Reset Store'));
          await tester.pumpAndSettle();

          expect(find.text('NO HOSTS'), findsOneWidget);
        },
      );

      testWidgets(
        'renders MACHINES-LOCKED, disables +/Reconnect All, and retries read non-destructively',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Locked Host',
            host: 'locked.tail91a.ts.net',
          );
          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1]),
            },
          );
          addTearDown(harness.dispose);
          harness.kvStore.simulatedKeyReadErrors[machinesStorageKey] =
              PlatformException(
                code: 'errSecInteractionNotAllowed',
                details: -25308,
              );

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);

          expect(
            find.text('Secure storage temporarily unavailable'),
            findsOneWidget,
          );
          expect(find.text('Reset Corrupted Store'), findsNothing);
          expect(
            tester.widget<FilledButton>(_addHostButton()).onPressed,
            isNull,
          );
          expect(
            tester.widget<OutlinedButton>(_reconnectButton()).onPressed,
            isNull,
          );

          // Unlock storage and tap Retry Read.
          harness.kvStore.simulatedKeyReadErrors.clear();
          await tester.tap(find.widgetWithText(FilledButton, 'Retry Read'));
          await tester.pumpAndSettle();

          expect(find.text('Locked Host'), findsOneWidget);
        },
      );

      testWidgets(
        'renders known_hosts fail-closed banners (partial Clear Corrupt Pin, corrupt Reset Known Hosts, locked Retry Read)',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Valid Host',
            host: 'valid.tail91a.ts.net',
          );
          final m2 = _machine(
            id: '22222222-2222-4222-8222-222222222222',
            name: 'Bad Pin Host',
            host: 'badpin.tail91a.ts.net',
          );

          // 1. Partial quarantine
          final partialHarness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1, m2]),
              knownHostsStorageKey: _encodeKnownHosts(
                pins: [
                  KnownHostPin(
                    hostPortKey: m1.hostPortKey,
                    keyType: 'ssh-ed25519',
                    fingerprintSha256: _fp1,
                    version: 1,
                    trustedAt: DateTime.utc(2026, 11, 20),
                  ),
                ],
                quarantined: [
                  {'hostPortKey': m2.hostPortKey, 'fingerprintSha256': 'bad'},
                ],
              ),
            },
          );
          addTearDown(partialHarness.dispose);

          await pumpAppWithBrightness(
            tester,
            partialHarness.buildApp(),
            brightness,
          );

          expect(
            find.text('Corrupt host key pin quarantined (${m2.hostPortKey})'),
            findsOneWidget,
          );
          await tester.tap(
            find.widgetWithText(FilledButton, 'Clear Corrupt Pin'),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Clear Corrupt Pin for "${m2.hostPortKey}"?'),
            findsOneWidget,
          );
          await tester.tap(
            find.widgetWithText(FilledButton, 'Clear Corrupt Pin').last,
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Corrupt host key pin quarantined (${m2.hostPortKey})'),
            findsNothing,
          );

          // 2. Whole-blob corrupt known_hosts disables connections + gates reset
          final corruptKhHarness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1]),
              knownHostsStorageKey: '{corrupt known hosts',
            },
          );
          addTearDown(corruptKhHarness.dispose);

          await pumpAppWithBrightness(
            tester,
            corruptKhHarness.buildApp(key: UniqueKey()),
            brightness,
          );

          expect(find.text('Known hosts store is corrupted'), findsOneWidget);
          expect(
            tester.widget<OutlinedButton>(_reconnectButton()).onPressed,
            isNull,
          );
          await tester.tap(find.text('Valid Host'));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'CONNECT'),
                )
                .onPressed,
            isNull,
          );
          await tester.tap(find.bySemanticsLabel('Back'));
          await tester.pumpAndSettle();

          await tester.tap(
            find.widgetWithText(FilledButton, 'Reset Known Hosts'),
          );
          await tester.pumpAndSettle();
          expect(find.text('Reset Known Hosts?'), findsOneWidget);
          await tester.tap(
            find.widgetWithText(FilledButton, 'Reset Known Hosts').last,
          );
          await tester.pumpAndSettle();

          expect(find.text('Known hosts store is corrupted'), findsNothing);
          await tester.tap(find.text('Valid Host'));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'CONNECT'),
                )
                .onPressed,
            isNotNull,
          );
          await tester.tap(find.bySemanticsLabel('Back'));
          await tester.pumpAndSettle();

          // 3. Locked known_hosts disables connections + exposes Retry Read
          final lockedKhHarness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1]),
            },
          );
          addTearDown(lockedKhHarness.dispose);
          lockedKhHarness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
              PlatformException(
                code: 'errSecInteractionNotAllowed',
                details: -25308,
              );

          await pumpAppWithBrightness(
            tester,
            lockedKhHarness.buildApp(key: UniqueKey()),
            brightness,
          );

          expect(
            find.text('Known hosts storage temporarily unavailable'),
            findsOneWidget,
          );
          await tester.tap(find.text('Valid Host'));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'CONNECT'),
                )
                .onPressed,
            isNull,
          );
          await tester.tap(find.bySemanticsLabel('Back'));
          await tester.pumpAndSettle();

          lockedKhHarness.kvStore.simulatedKeyReadErrors.clear();
          await tester.tap(find.widgetWithText(FilledButton, 'Retry Read'));
          await tester.pumpAndSettle();
          expect(
            find.text('Known hosts storage temporarily unavailable'),
            findsNothing,
          );
          await tester.tap(find.text('Valid Host'));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'CONNECT'),
                )
                .onPressed,
            isNotNull,
          );
        },
      );
    });
  }

  group('MachinesScreen behavioral rules', () {
    testWidgets(
      'Reconnect All filters eligible machines and never steals modal focus',
      (WidgetTester tester) async {
        final connected = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Connected',
          host: 'c.ts.net',
        );
        final reconnecting = _machine(
          id: '22222222-2222-4222-8222-222222222222',
          name: 'Reconnecting',
          host: 'r.ts.net',
        );
        final disconnectedOk = _machine(
          id: '33333333-3333-4333-8333-333333333333',
          name: 'Disconnected',
          host: 'd.ts.net',
        );
        final disconnectedRejected = _machine(
          id: '44444444-4444-4444-8444-444444444444',
          name: 'Rejected',
          host: 'rej.ts.net',
        );
        final errorMismatch = _machine(
          id: '55555555-5555-4555-8555-555555555555',
          name: 'Mismatch',
          host: 'mis.ts.net',
        );
        final errorRetryable = _machine(
          id: '66666666-6666-4666-8666-666666666666',
          name: 'NetError',
          host: 'err.ts.net',
        );
        final awaitingAuth = _machine(
          id: '77777777-7777-4777-8777-777777777777',
          name: 'AuthCheck',
          host: 'auth.ts.net',
        );

        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([
              connected,
              reconnecting,
              disconnectedOk,
              disconnectedRejected,
              errorMismatch,
              errorRetryable,
              awaitingAuth,
            ]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        harness.gateway.emitState(
          MachineTransportState(
            machineId: connected.id,
            phase: ConnectionPhase.connected,
          ),
        );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: reconnecting.id,
            phase: ConnectionPhase.reconnecting,
            attempt: 3,
          ),
        );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: disconnectedOk.id,
            phase: ConnectionPhase.disconnected,
          ),
        );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: disconnectedRejected.id,
            phase: ConnectionPhase.disconnected,
            diagnosticsNote: 'hostKeyRejected',
          ),
        );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: errorMismatch.id,
            phase: ConnectionPhase.error,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.hostKeyMismatch,
              message: 'Mismatch',
              isRetryable: false,
            ),
          ),
        );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: errorRetryable.id,
            phase: ConnectionPhase.error,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.authDenied,
              message: 'Auth denied',
              isRetryable: false,
            ),
          ),
        );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: awaitingAuth.id,
            phase: ConnectionPhase.awaitingAuthCheck,
            authCheck: AuthCheckState(
              handshakeId: 9,
              authUrl: 'https://login.tailscale.com/a/123',
              startedAt: DateTime.utc(2026, 11, 24),
            ),
          ),
        );
        await tester.pumpAndSettle();

        harness.gateway.sentCommands.clear();
        await tester.tap(_reconnectButton());
        await tester.pumpAndSettle();

        final retriedIds = harness.gateway.sentCommands
            .whereType<RetryMachine>()
            .map((c) => c.machineId)
            .toSet();
        expect(retriedIds, {
          reconnecting.id,
          disconnectedOk.id,
          errorRetryable.id,
        });

        // Even if a retried machine hits awaitingHostKey, Reconnect All never steals focus.
        harness.gateway.emitState(
          MachineTransportState(
            machineId: disconnectedOk.id,
            phase: ConnectionPhase.awaitingHostKey,
            hostKeyChallenge: HostKeyChallenge(
              correlationId: disconnectedOk.id,
              handshakeId: 12,
              hostPortKey: disconnectedOk.hostPortKey,
              keyType: 'ssh-ed25519',
              fingerprintSha256: _fp1,
              isMismatch: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Trust "Disconnected"?'), findsNothing);
      },
    );

    testWidgets(
      'default connected tap opens /feed?host=<id> and AppLifecycleState forwards to pool',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Primary Mac',
          host: 'primary.tail91a.ts.net',
          autoConnect: true,
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        // AutoConnect sent ConnectMachine on initialize.
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>().length,
          1,
        );

        // Lifecycle pause & resume forwarded cleanly.
        harness.gateway.sentCommands.clear();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();

        final lifecycles = harness.gateway.sentCommands
            .whereType<SetAppLifecycle>()
            .map((c) => c.lifecycle)
            .toList();
        expect(lifecycles, [
          TransportAppLifecycle.paused,
          TransportAppLifecycle.resumed,
        ]);

        // Connected machine tap opens Host Details -> OPEN FEED opens /feed?host=<id>.
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.connected,
            serverVersion: '0.9.0',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Primary Mac'));
        await tester.pumpAndSettle();
        expect(find.text('Server'), findsOneWidget);
        expect(find.text('Channels'), findsOneWidget);

        await tester.tap(find.text('OPEN FEED'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(HerdrTopBar, 'Primary Mac'), findsOneWidget);

        // Visit Host Details again through host management.
        await tester.tap(find.byType(HerdrBackButton));
        await tester.pumpAndSettle();
        await tester.tap(find.text('MANAGE HOSTS'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Primary Mac'));
        await tester.pumpAndSettle();
        expect(find.text('Server'), findsOneWidget);
        expect(find.text('Channels'), findsOneWidget);
      },
    );

    testWidgets(
      '360px narrow phone connected card with 64-char sessionName does not overflow and supports row edge tap to Host Details',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(360, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final longSession = 'a' * 64;
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Narrow Phone Host',
          host: 'narrow.tail91a.ts.net',
          sessionName: longSession,
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.connected,
            serverVersion: '0.9.0',
            lastPingRtt: const Duration(milliseconds: 14),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.textContaining('herdr 0.9.0'), findsOneWidget);

        final rowFinder = find.ancestor(
          of: find.text('Narrow Phone Host'),
          matching: find.byType(HerdrCliRow),
        );
        final rowRect = tester.getRect(rowFinder);
        final titleRect = tester.getRect(find.text('Narrow Phone Host'));
        final rowEdgePoint = Offset(rowRect.left + 8, rowRect.bottom - 4);
        expect(rowRect.contains(rowEdgePoint), isTrue);
        expect(titleRect.contains(rowEdgePoint), isFalse);

        await tester.tapAt(rowEdgePoint);
        await tester.pumpAndSettle();
        expect(find.text('Server'), findsOneWidget);

        await tester.tap(find.text('OPEN FEED'));
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(HerdrTopBar, 'Narrow Phone Host'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Retry Read preserves manual disconnect after startup, surfaces recovery write error, and ticks reconnecting countdown',
      (WidgetTester tester) async {
        var now = DateTime.utc(2026, 11, 24, 12, 0, 0);
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Auto Host',
          host: 'auto.tail91a.ts.net',
          autoConnect: true,
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
          now: () => now,
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>().length,
          1,
        );

        // User manually disconnects, then known_hosts locks temporarily.
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.disconnected,
            intent: ConnectionIntent.userDisconnected,
          ),
        );
        harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.error,
            intent: ConnectionIntent.manualActive,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.storageUnavailable,
              message: 'Locked',
              isRetryable: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Known hosts storage temporarily unavailable'),
          findsOneWidget,
        );

        // Unlock storage and tap Retry Read -> must NOT auto-reconnect userDisconnected m1.
        harness.kvStore.simulatedKeyReadErrors.clear();
        harness.gateway.sentCommands.clear();
        await tester.tap(find.widgetWithText(FilledButton, 'Retry Read'));
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>(),
          isEmpty,
        );

        // Ticking countdown updates reconnecting text as controlled clock advances.
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.reconnecting,
            attempt: 1,
            nextRetryAt: now.add(const Duration(seconds: 10)),
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.timeout,
              message: 'Timed out',
              isRetryable: true,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.textContaining('retrying in 10 s'), findsOneWidget);
        now = now.add(const Duration(seconds: 3));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(find.textContaining('retrying in 7 s'), findsOneWidget);

        // Recovery write error surfaces an error banner.
        harness.kvStore.setRawValue(knownHostsStorageKey, '{corrupt');
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.error,
            intent: ConnectionIntent.manualActive,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.knownHostStoreCorrupt,
              message: 'Corrupt',
              isRetryable: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        harness.kvStore.simulatedKeyWriteErrors[knownHostsStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        await tester.tap(
          find.widgetWithText(FilledButton, 'Reset Known Hosts'),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FilledButton, 'Reset Known Hosts').last,
        );
        await tester.pumpAndSettle();
        expect(find.text('Storage action failed'), findsOneWidget);
      },
    );

    testWidgets(
      'overlapping Retry Read taps while blocked only dispatch startup ConnectMachine once',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Auto Gated Host',
          host: 'gated.tail91a.ts.net',
          autoConnect: true,
        );
        final kv = _GatedKvStore({
          machinesStorageKey: _encodeMachines([m1]),
        });
        kv.readErrorForKnownHosts = PlatformException(
          code: 'errSecInteractionNotAllowed',
          details: -25308,
        );

        final storeLock = AsyncStoreMutex();
        final machineRepo = SecureMachineRepository(store: kv);
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final gateway = FakeTransportGateway();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
          machineRepository: machineRepo,
          storeLock: storeLock,
        );
        addTearDown(pool.dispose);

        await tester.pumpWidget(
          MyApp(
            machineRepository: machineRepo,
            knownHostRepository: knownHostRepo,
            transportPool: pool,
            storeLock: storeLock,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Known hosts storage temporarily unavailable'),
          findsOneWidget,
        );
        expect(gateway.sentCommands.whereType<ConnectMachine>(), isEmpty);

        // Unlock with an async gate so two Retry Read taps overlap cleanly.
        kv.readErrorForKnownHosts = null;
        final gate = Completer<void>();
        kv.knownHostsReadGate = gate;

        await tester.tap(find.widgetWithText(FilledButton, 'Retry Read'));
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Retry Read'));
        await tester.pump();

        gate.complete();
        await tester.pumpAndSettle();

        expect(gateway.sentCommands.whereType<ConnectMachine>().length, 1);
      },
    );

    testWidgets(
      'reconnecting(storageUnavailable) refreshes known_hosts banner and disables Test Connection on form',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Reconnecting Host',
          host: 'reconn.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.reconnecting,
            attempt: 1,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.storageUnavailable,
              message: 'Locked',
              isRetryable: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Known hosts storage temporarily unavailable'),
          findsOneWidget,
        );

        await tester.tap(find.text('Reconnecting Host'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();

        final testButton = tester.widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        expect(testButton.onPressed, isNull);
      },
    );

    testWidgets(
      'focused challenge arriving while Edit is open surfaces on return to Host Details',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Mac Alpha',
          host: 'alpha.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        harness.gateway.onCommand = (cmd, gw) {
          if (cmd is ConnectMachine) {
            gw.emitState(
              MachineTransportState(
                machineId: m1.id,
                phase: ConnectionPhase.connecting,
                intent: ConnectionIntent.manualActive,
              ),
            );
          }
        };

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('Mac Alpha'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
        await tester.pump();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();

        // Focused challenge arrives while Edit route is on top.
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.awaitingHostKey,
            intent: ConnectionIntent.manualActive,
            hostKeyChallenge: HostKeyChallenge(
              correlationId: m1.id,
              handshakeId: 33,
              hostPortKey: m1.hostPortKey,
              keyType: 'ssh-ed25519',
              fingerprintSha256: _fp1,
              isMismatch: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Trust "Mac Alpha"?'), findsNothing);

        // Returning Back to Host Details surfaces the pending focused TOFU modal immediately.
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        expect(find.text('Trust "Mac Alpha"?'), findsOneWidget);
      },
    );

    testWidgets(
      'MyApp bootstrap paused -> hidden -> inactive lifecycle preserves paused before pool ready',
      (WidgetTester tester) async {
        final kv = _GatedKvStore();
        final bootstrapGate = Completer<void>();

        final storeLock = AsyncStoreMutex();
        final machineRepo = SecureMachineRepository(store: kv);
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final gateway = FakeTransportGateway();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
          machineRepository: machineRepo,
          storeLock: storeLock,
        );
        addTearDown(pool.dispose);

        await tester.pumpWidget(
          MyApp(
            machineRepository: machineRepo,
            knownHostRepository: knownHostRepo,
            transportPoolFactory: () async {
              await bootstrapGate.future;
              return pool;
            },
            storeLock: storeLock,
          ),
        );
        await tester.pump();

        // OS lifecycle sequence while transportPoolFactory is still awaiting (controller is null).
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();

        bootstrapGate.complete();
        await tester.pumpAndSettle();

        final lifecycles = gateway.sentCommands
            .whereType<SetAppLifecycle>()
            .map((c) => c.lifecycle)
            .toList();
        expect(lifecycles, [TransportAppLifecycle.paused]);
      },
    );

    testWidgets(
      'MyApp bootstrap paused -> hidden -> inactive lifecycle preserves paused during initialize()',
      (WidgetTester tester) async {
        final kv = _GatedKvStore();
        final initGate = Completer<void>();
        kv.knownHostsReadGate = initGate;

        final storeLock = AsyncStoreMutex();
        final machineRepo = SecureMachineRepository(store: kv);
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final gateway = FakeTransportGateway();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
          machineRepository: machineRepo,
          storeLock: storeLock,
        );
        addTearDown(pool.dispose);

        await tester.pumpWidget(
          MyApp(
            machineRepository: machineRepo,
            knownHostRepository: knownHostRepo,
            transportPool: pool,
            storeLock: storeLock,
          ),
        );
        await tester.pump();

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();

        initGate.complete();
        await tester.pumpAndSettle();

        final lifecycles = gateway.sentCommands
            .whereType<SetAppLifecycle>()
            .map((c) => c.lifecycle)
            .toList();
        expect(lifecycles, [TransportAppLifecycle.paused]);
      },
    );

    testWidgets(
      'Connect on Host Details opens TOFU prompt while SSH-MACHINES never steals modal focus',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Focus Host',
          host: 'focus.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        harness.gateway.onCommand = (cmd, gw) {
          if (cmd is ConnectMachine) {
            gw.emitState(
              MachineTransportState(
                machineId: m1.id,
                phase: ConnectionPhase.disconnected,
                intent: ConnectionIntent.manualActive,
              ),
            );
            gw.emitState(
              MachineTransportState(
                machineId: m1.id,
                phase: ConnectionPhase.connecting,
                intent: ConnectionIntent.manualActive,
              ),
            );
            gw.emitState(
              MachineTransportState(
                machineId: m1.id,
                phase: ConnectionPhase.awaitingHostKey,
                intent: ConnectionIntent.manualActive,
                hostKeyChallenge: HostKeyChallenge(
                  correlationId: m1.id,
                  handshakeId: 91,
                  hostPortKey: m1.hostPortKey,
                  keyType: 'ssh-ed25519',
                  fingerprintSha256: _fp1,
                  isMismatch: false,
                ),
              ),
            );
          }
        };

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        await tester.tap(find.text('Focus Host'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
        await tester.pumpAndSettle();
        expect(find.text('Trust "Focus Host"?'), findsOneWidget);
      },
    );

    testWidgets(
      'SSH-MACHINES keeps Clear Corrupt Pin confirmation uninterrupted by TOFU challenges until user opens Host Details and taps VERIFY',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Focus Under Confirm',
          host: 'focus-confirm.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
            knownHostsStorageKey: jsonEncode({
              'schemaVersion': 1,
              'nextPinRevision': 2,
              'pins': <Object>[],
              'quarantined': [
                {'hostPortKey': 'bad-other.tail91a.ts.net:22'},
              ],
            }),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        await tester.tap(
          find.widgetWithText(FilledButton, 'Clear Corrupt Pin'),
        );
        await tester.pumpAndSettle();

        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.awaitingHostKey,
            intent: ConnectionIntent.manualActive,
            hostKeyChallenge: HostKeyChallenge(
              correlationId: m1.id,
              handshakeId: 71,
              hostPortKey: m1.hostPortKey,
              keyType: 'ssh-ed25519',
              fingerprintSha256: _fp1,
              isMismatch: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Trust "Focus Under Confirm"?'), findsNothing);

        // Cancelling Clear Corrupt Pin stays quietly on SSH-MACHINES (no auto-pop).
        await tester.tap(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.widgetWithText(OutlinedButton, 'Cancel'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Trust "Focus Under Confirm"?'), findsNothing);

        // Opening Host Details does not auto-pop; tapping VERIFY opens TOFU.
        await tester.tap(find.text('Focus Under Confirm'));
        await tester.pumpAndSettle();
        expect(find.text('Trust "Focus Under Confirm"?'), findsNothing);
        await tester.tap(find.widgetWithText(FilledButton, 'VERIFY'));
        await tester.pumpAndSettle();
        expect(find.text('Trust "Focus Under Confirm"?'), findsOneWidget);
      },
    );

    testWidgets(
      'saving autoConnect profile or edit while known_hosts locked defers SSH until Retry Read',
      (WidgetTester tester) async {
        final existing = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Existing Active',
          host: 'existing.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([existing]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        harness.gateway.emitState(
          MachineTransportState(
            machineId: existing.id,
            phase: ConnectionPhase.connected,
            intent: ConnectionIntent.manualActive,
            serverVersion: '0.9.0',
          ),
        );
        await tester.pumpAndSettle();

        // Lock known_hosts after startup.
        harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: existing.id,
            phase: ConnectionPhase.reconnecting,
            intent: ConnectionIntent.manualActive,
            attempt: 1,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.storageUnavailable,
              message: 'Locked',
              isRetryable: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Edit existing username while locked -> updateProfile must NOT trigger reconnect yet.
        harness.gateway.sentCommands.clear();
        await tester.tap(find.text('Existing Active'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).at(2), 'bob');
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();

        final updatesWhileLocked = harness.gateway.sentCommands
            .whereType<UpdateMachineProfile>()
            .toList();
        expect(updatesWhileLocked.single.reconnectIfActive, isFalse);
        expect(
          updatesWhileLocked.single.teardownActiveWithoutReconnect,
          isTrue,
        );

        // Also save a brand-new autoConnect profile while known_hosts is locked,
        // then rename only Display Name while still locked -> must stay queued.
        await tester.tap(_addHostButton());
        await tester.pumpAndSettle();
        final addFields = find.byType(TextFormField);
        await tester.enterText(addFields.at(0), 'New Auto Locked');
        await tester.enterText(addFields.at(1), 'new-locked.tail91a.ts.net');
        await tester.enterText(addFields.at(2), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();

        // Edit Existing Active username a SECOND time while still locked.
        await tester.tap(find.text('Existing Active'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).at(2), 'bob2');
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();

        // Rename Display Name AND edit username on New Auto Locked while still locked.
        await tester.tap(find.text('New Auto Locked'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextFormField).first,
          'New Auto Renamed',
        );
        await tester.enterText(find.byType(TextFormField).at(2), 'carol');
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();

        // Unlock storage and tap Retry Read -> BOTH deferred machines connect with latest edits!
        harness.kvStore.simulatedKeyReadErrors.clear();
        harness.gateway.sentCommands.clear();
        await tester.tap(find.widgetWithText(FilledButton, 'Retry Read'));
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<UpdateMachineProfile>().any(
            (c) =>
                c.profile.id == existing.id &&
                c.profile.username == 'bob2' &&
                c.reconnectIfActive,
          ),
          isTrue,
        );
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>().any(
            (c) =>
                c.profile.name == 'New Auto Renamed' &&
                c.profile.username == 'carol' &&
                c.isAutoConnect,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'MyApp registers documented named routes /hosts/new, /hosts/:id/edit, and /hosts/:id without duplicate initial stack',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Routed Host',
          host: 'routed.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        final nav = tester.state<NavigatorState>(find.byType(Navigator));
        // The explicit /hosts/manage route has /hosts beneath it.
        expect(nav.canPop(), isTrue);
        expect(find.byType(MachinesScreen), findsOneWidget);

        unawaited(nav.pushNamed('/hosts/new'));
        await tester.pumpAndSettle();
        expect(find.text('NEW HOST'), findsOneWidget);
        nav.pop();
        await tester.pumpAndSettle();

        unawaited(nav.pushNamed('/hosts/${m1.id}/edit'));
        await tester.pumpAndSettle();
        expect(find.textContaining('EDIT: '), findsOneWidget);
        expect(
          tester
              .widget<MachineFormScreen>(find.byType(MachineFormScreen))
              .onOpenFeedForHost,
          isNotNull,
        );
        nav.pop();
        await tester.pumpAndSettle();

        unawaited(nav.pushNamed('/hosts/${m1.id}'));
        await tester.pumpAndSettle();
        expect(find.text('Routed Host'), findsOneWidget);
        expect(find.text('Intent'), findsOneWidget);
      },
    );

    testWidgets(
      'background known_hosts refresh and post-unlock new-profile edit both flush deferred connections',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Alpha Machine',
          host: 'alpha.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        // Lock known_hosts after startup.
        harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.reconnecting,
            intent: ConnectionIntent.manualActive,
            attempt: 1,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.storageUnavailable,
              message: 'Locked',
              isRetryable: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Add a new autoConnect machine while locked -> deferred.
        await tester.tap(_addHostButton());
        await tester.pumpAndSettle();
        final fields = find.byType(TextFormField);
        await tester.enterText(fields.at(0), 'Deferred New');
        await tester.enterText(fields.at(1), 'deferred.tail91a.ts.net');
        await tester.enterText(fields.at(2), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();

        // Case A: Unlock store -> edit username on Deferred New BEFORE Retry Read -> starts ConnectMachine immediately!
        harness.kvStore.simulatedKeyReadErrors.clear();
        harness.gateway.sentCommands.clear();
        await tester.tap(find.text('Deferred New'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).at(2), 'dave');
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>().any(
            (c) =>
                c.profile.name == 'Deferred New' &&
                c.profile.username == 'dave' &&
                c.isAutoConnect,
          ),
          isTrue,
        );

        // Case B: Lock again, defer a second new machine, then unlock & emit connected on m1
        // (background refreshKnownHostsOnly) -> flushes deferred connection without Retry Read tap!
        harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.reconnecting,
            intent: ConnectionIntent.manualActive,
            attempt: 1,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.storageUnavailable,
              message: 'Locked',
              isRetryable: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(_addHostButton());
        await tester.pumpAndSettle();
        final f2 = find.byType(TextFormField);
        await tester.enterText(f2.at(0), 'Deferred Bg Flush');
        await tester.enterText(f2.at(1), 'bg-flush.tail91a.ts.net');
        await tester.enterText(f2.at(2), 'eve');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();

        harness.kvStore.simulatedKeyReadErrors.clear();
        harness.gateway.sentCommands.clear();
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.connected,
            serverVersion: '0.9.0',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>().any(
            (c) => c.profile.name == 'Deferred Bg Flush' && c.isAutoConnect,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'Round 8 #1 & #5: display-name edit while still locked keeps deferred state, and failed delete preserves deferred connection',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Alpha Machine',
          host: 'alpha.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        // Lock known_hosts.
        harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.reconnecting,
            intent: ConnectionIntent.manualActive,
            attempt: 1,
            error: const HerdrTransportError(
              kind: HerdrTransportErrorKind.storageUnavailable,
              message: 'Locked',
              isRetryable: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Add a new autoConnect machine while locked -> deferred.
        await tester.tap(_addHostButton());
        await tester.pumpAndSettle();
        final fields = find.byType(TextFormField);
        await tester.enterText(fields.at(0), 'Deferred Display');
        await tester.enterText(fields.at(1), 'display.tail91a.ts.net');
        await tester.enterText(fields.at(2), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();

        // Display-Name-only edit while known_hosts is STILL locked must NOT emit ConnectMachine prematurely.
        harness.gateway.sentCommands.clear();
        await tester.tap(find.text('Deferred Display'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextFormField).at(0),
          'Deferred Renamed',
        );
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>(),
          isEmpty,
        );

        // Failed Delete while locked preserves the deferred auto-connect entry.
        harness.kvStore.simulatedKeyWriteErrors[machinesStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'DELETE MACHINE'),
        );
        await tester.tap(find.widgetWithText(OutlinedButton, 'DELETE MACHINE'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        // Failed delete stayed on Edit screen; return to Machines, unlock, and tap Retry Read -> connects!
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        harness.kvStore.simulatedKeyWriteErrors.clear();
        harness.kvStore.simulatedKeyReadErrors.clear();
        harness.gateway.sentCommands.clear();
        await tester.tap(find.widgetWithText(FilledButton, 'Retry Read'));
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>().any(
            (c) => c.profile.name == 'Deferred Renamed' && c.isAutoConnect,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'Round 8 #2: overlapping background refreshKnownHostsOnly before reloadStores does not drop deferred new profile',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Alpha Machine',
          host: 'alpha.tail91a.ts.net',
        );
        final kv = _GatedKvStore({
          machinesStorageKey: _encodeMachines([m1]),
        });
        final storeLock = AsyncStoreMutex();
        final machineRepo = SecureMachineRepository(store: kv);
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final gateway = FakeTransportGateway();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
          machineRepository: machineRepo,
          storeLock: storeLock,
        );
        addTearDown(pool.dispose);

        await tester.pumpWidget(
          MyApp(
            machineRepository: machineRepo,
            knownHostRepository: knownHostRepo,
            transportPoolFactory: () async => pool,
            storeLock: storeLock,
            initialRoute: '/hosts/manage',
          ),
        );
        await tester.pumpAndSettle();

        // Lock known_hosts for coordinator.saveMachine so deferredConnect=true,
        // and gate machines write so refreshKnownHostsOnly queues ahead of reloadStores on storeLock.
        kv.readErrorForKnownHosts = PlatformException(
          code: 'errSecInteractionNotAllowed',
          details: -25308,
        );
        final writeGate = Completer<void>();
        final writeEntered = Completer<void>();
        kv.machinesWriteGate = writeGate;
        kv.machinesWriteEntered = writeEntered;

        await tester.tap(_addHostButton());
        await tester.pumpAndSettle();
        final fields = find.byType(TextFormField);
        await tester.enterText(fields.at(0), 'Deferred Race');
        await tester.enterText(fields.at(1), 'race.tail91a.ts.net');
        await tester.enterText(fields.at(2), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pump();
        await writeEntered.future;

        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
          findsOneWidget,
        );

        // Unlock known_hosts and queue refreshKnownHostsOnly while coordinator.saveMachine still holds storeLock.
        kv.readErrorForKnownHosts = null;
        gateway.sentCommands.clear();
        gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.connected,
            serverVersion: '0.9.0',
          ),
        );

        // Release coordinator.saveMachine so refreshKnownHostsOnly runs BEFORE reloadStores.
        writeGate.complete();
        kv.machinesWriteGate = null;
        kv.machinesWriteEntered = null;
        await tester.pumpAndSettle();

        expect(
          gateway.sentCommands.whereType<ConnectMachine>().any(
            (c) => c.profile.name == 'Deferred Race' && c.isAutoConnect,
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'Round 9: refreshKnownHostsOnly during deferred-profile edit connects with fresh username, not stale cache',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Alpha Machine',
          host: 'alpha.tail91a.ts.net',
        );
        final kv = _GatedKvStore({
          machinesStorageKey: _encodeMachines([m1]),
        });
        final storeLock = AsyncStoreMutex();
        final machineRepo = SecureMachineRepository(store: kv);
        final knownHostRepo = SecureKnownHostRepository(store: kv);
        final gateway = FakeTransportGateway();
        final pool = TransportPoolController(
          knownHostStore: knownHostRepo,
          gateway: gateway,
          machineRepository: machineRepo,
          storeLock: storeLock,
        );
        addTearDown(pool.dispose);

        await tester.pumpWidget(
          MyApp(
            machineRepository: machineRepo,
            knownHostRepository: knownHostRepo,
            transportPoolFactory: () async => pool,
            storeLock: storeLock,
            initialRoute: '/hosts/manage',
          ),
        );
        await tester.pumpAndSettle();

        // Lock known_hosts and create a deferred new profile with username 'alexis'.
        kv.readErrorForKnownHosts = PlatformException(
          code: 'errSecInteractionNotAllowed',
          details: -25308,
        );
        await tester.tap(_addHostButton());
        await tester.pumpAndSettle();
        final fAdd = find.byType(TextFormField);
        await tester.enterText(fAdd.at(0), 'Deferred Edit Fresh');
        await tester.enterText(fAdd.at(1), 'fresh.tail91a.ts.net');
        await tester.enterText(fAdd.at(2), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();

        // Edit username to 'updated-bob' while still locked at coordinator.saveMachine,
        // then unlock & queue refreshKnownHostsOnly ahead of reloadStores on storeLock.
        final writeGate = Completer<void>();
        final writeEntered = Completer<void>();
        kv.machinesWriteGate = writeGate;
        kv.machinesWriteEntered = writeEntered;

        await tester.tap(find.text('Deferred Edit Fresh'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).at(2), 'updated-bob');
        await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
        await tester.pump();
        await writeEntered.future;

        kv.readErrorForKnownHosts = null;
        gateway.sentCommands.clear();
        gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.connected,
            serverVersion: '0.9.0',
          ),
        );

        writeGate.complete();
        kv.machinesWriteGate = null;
        kv.machinesWriteEntered = null;
        await tester.pumpAndSettle();

        final connects = gateway.sentCommands
            .whereType<ConnectMachine>()
            .where((c) => c.profile.name == 'Deferred Edit Fresh')
            .toList();
        expect(connects.length, 1);
        expect(connects.single.profile.username, 'updated-bob');
        expect(connects.single.isAutoConnect, isTrue);
      },
    );

    testWidgets(
      'Round 10: paired refresh publishes newly locked machines snapshot while preserving deferred connect',
      (WidgetTester tester) async {
        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Alpha Machine',
          host: 'alpha.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();

        // Lock known_hosts and create a deferred new profile.
        harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        await tester.tap(_addHostButton());
        await tester.pumpAndSettle();
        final fAdd = find.byType(TextFormField);
        await tester.enterText(fAdd.at(0), 'Deferred Locked Reload');
        await tester.enterText(fAdd.at(1), 'locked-reload.tail91a.ts.net');
        await tester.enterText(fAdd.at(2), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();

        // Unlock known_hosts while machines read becomes locked, then trigger refreshKnownHostsOnly.
        harness.kvStore.simulatedKeyReadErrors.clear();
        harness.kvStore.simulatedKeyReadErrors[machinesStorageKey] =
            PlatformException(
              code: 'errSecInteractionNotAllowed',
              details: -25308,
            );
        harness.gateway.sentCommands.clear();
        harness.gateway.emitState(
          MachineTransportState(
            machineId: m1.id,
            phase: ConnectionPhase.connected,
            serverVersion: '0.9.0',
          ),
        );
        await tester.pumpAndSettle();

        // Must surface MACHINES-LOCKED immediately instead of stale cached list, and NOT drop deferred connect.
        expect(
          find.text('Secure storage temporarily unavailable'),
          findsOneWidget,
        );
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>(),
          isEmpty,
        );

        // Unlock machines and tap Retry Read -> connects Deferred Locked Reload!
        harness.kvStore.simulatedKeyReadErrors.clear();
        await tester.tap(find.widgetWithText(FilledButton, 'Retry Read'));
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<ConnectMachine>().any(
            (c) =>
                c.profile.name == 'Deferred Locked Reload' && c.isAutoConnect,
          ),
          isTrue,
        );
      },
    );
  });
}

class _GatedKvStore implements SecureKeyValueStore {
  _GatedKvStore([Map<String, String>? initial])
    : _inner = InMemorySecureKeyValueStore(initial);

  final InMemorySecureKeyValueStore _inner;
  PlatformException? readErrorForKnownHosts;
  Completer<void>? knownHostsReadGate;
  Completer<void>? machinesWriteGate;
  Completer<void>? machinesWriteEntered;

  @override
  Future<String?> read(String key) async {
    if (key == knownHostsStorageKey) {
      final gate = knownHostsReadGate;
      if (gate != null && !gate.isCompleted) {
        await gate.future;
      }
      final err = readErrorForKnownHosts;
      if (err != null) {
        throw err;
      }
    }
    return _inner.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    if (key == machinesStorageKey) {
      final entered = machinesWriteEntered;
      if (entered != null && !entered.isCompleted) {
        entered.complete();
      }
      final gate = machinesWriteGate;
      if (gate != null && !gate.isCompleted) {
        await gate.future;
      }
    }
    return _inner.write(key, value);
  }

  @override
  Future<void> delete(String key) => _inner.delete(key);
}
