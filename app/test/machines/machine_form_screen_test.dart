import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'test_harness.dart';

const String _fp1 = 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';
const String _fp2 = 'SHA256:9xR4mN2qV8pL0wT5kY1bF7cZ3hD6gJ8sE4uA2vP1nM0';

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

String _encodeMachines(List<MachineProfile> machines) => jsonEncode({
  'schemaVersion': 1,
  'machines': machines.map((m) => m.toJson()).toList(),
});

String _encodeKnownHosts(List<KnownHostPin> pins) => jsonEncode({
  'schemaVersion': 1,
  'nextPinRevision': pins.length + 1,
  'pins': pins.map((p) => p.toJson()).toList(),
});

Finder _fieldInputByLabel(String label) => find.descendant(
  of: find.widgetWithText(HerdrTextField, label),
  matching: find.byType(TextFormField),
);

void main() {
  for (final brightness in Brightness.values) {
    final themeLabel = brightness.name;

    group('MachineFormScreen ($themeLabel theme)', () {
      testWidgets(
        'renders FORM-NEW, FORM-VALIDATION, non-blocking Tailscale hint, and NAV-P6 heights/sections',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final harness = MachineUiHarness();
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('+ ADD HOST'));
          await tester.pumpAndSettle();

          expect(find.text('NEW HOST'), findsOneWidget);
          expect(find.text('HOST'), findsOneWidget);
          expect(find.text('CONNECTION'), findsOneWidget);
          expect(find.text('SESSION'), findsOneWidget);
          expect(find.text('Auth Mode'), findsOneWidget);
          // Tailscale hides Port and Method: neither is editable, no tag.
          expect(find.text('Tailscale SSH (Keyless)'), findsNothing);
          expect(find.text('Tailscale Method'), findsNothing);
          expect(find.text('Port'), findsNothing);
          expect(find.text('FIXED'), findsNothing);
          expect(find.text('22'), findsNothing);
          expect(
            tester
                .widget<Semantics>(
                  find.descendant(
                    of: find.byType(HerdrSwitch),
                    matching: find.byWidgetPredicate(
                      (w) => w is Semantics && w.properties.toggled != null,
                    ),
                  ),
                )
                .properties
                .toggled,
            isTrue,
          );
          expect(
            find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
            findsOneWidget,
          );

          // Toggling Auto-connect off switches footer CTA to SAVE, then back to SAVE & CONNECT.
          await tester.ensureVisible(find.byType(HerdrSwitch));
          await tester.tap(find.byType(HerdrSwitch));
          await tester.pumpAndSettle();
          expect(find.widgetWithText(FilledButton, 'SAVE'), findsOneWidget);
          expect(
            find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
            findsNothing,
          );
          await tester.tap(find.byType(HerdrSwitch));
          await tester.pumpAndSettle();
          expect(
            find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
            findsOneWidget,
          );

          expect(
            tester
                .getSize(find.widgetWithText(FilledButton, 'SAVE & CONNECT'))
                .height,
            40,
          );
          expect(
            tester
                .getSize(find.widgetWithText(OutlinedButton, 'TEST CONNECTION'))
                .height,
            40,
          );
          expect(
            tester
                .getSize(
                  find.descendant(
                    of: find.byType(HerdrCollapsibleSection),
                    matching: find.byType(InkWell),
                  ),
                )
                .height,
            40,
          );
          expectAtLeast48DpHitBox(tester, find.byType(HerdrSegmentedControl));
          expectAtLeast48DpHitBox(tester, find.byType(HerdrSwitch));

          // Fill valid host outside Tailscale IP range -> non-blocking warning hint.
          await tester.enterText(
            _fieldInputByLabel('Tailscale Host'),
            '192.168.1.50',
          );
          await tester.pumpAndSettle();
          expect(find.text(tailscaleHostWarningHint), findsOneWidget);

          // Enter invalid fields including customSocketPath inside Advanced.
          await tester.ensureVisible(find.text('ADVANCED'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('ADVANCED'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(
            _fieldInputByLabel('Custom Socket Path (optional override)'),
          );
          await tester.enterText(
            _fieldInputByLabel('Custom Socket Path (optional override)'),
            'relative/herdr.sock',
          );
          await tester.ensureVisible(
            _fieldInputByLabel('Herdr Session (Optional)'),
          );
          await tester.enterText(
            _fieldInputByLabel('Herdr Session (Optional)'),
            '..',
          );
          await tester.ensureVisible(_fieldInputByLabel('Tailscale Host'));
          await tester.enterText(
            _fieldInputByLabel('Tailscale Host'),
            'bad host name',
          );
          await tester.ensureVisible(
            find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
          );
          await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
          await tester.pumpAndSettle();

          expect(
            find.text('Display name must be between 1 and 64 characters.'),
            findsOneWidget,
          );
          expect(
            find.text(
              'Host must not contain whitespace or control characters.',
            ),
            findsOneWidget,
          );
          expect(
            find.text('SSH username must be between 1 and 64 characters.'),
            findsOneWidget,
          );
          expect(
            find.textContaining('Session name must match'),
            findsOneWidget,
          );
          expect(
            find.text('Custom socket path must start with / or ~/.'),
            findsOneWidget,
          );
          // Invalid submission preserves user text in fields.
          expect(find.text('bad host name'), findsOneWidget);
          expect(find.text('relative/herdr.sock'), findsOneWidget);
        },
      );

      testWidgets(
        'renders FORM-TEST-OK, stages TOFU until Save, discards staged trust on host change/back, and handles FORM-TEST-ERROR',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final harness = MachineUiHarness();
          addTearDown(harness.dispose);

          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is TestConnection) {
              gw.emit(
                HostKeyChallenge(
                  correlationId: cmd.probeId,
                  handshakeId: cmd.handshakeId,
                  hostPortKey: cmd.profile.hostPortKey,
                  keyType: 'ssh-ed25519',
                  fingerprintSha256: _fp1,
                  isMismatch: false,
                  isProbe: true,
                ),
              );
            } else if (cmd is RespondHostKey) {
              if (cmd.trust) {
                gw.emit(
                  TestConnectionCompleted(
                    probeId: cmd.correlationId,
                    handshakeId: cmd.handshakeId,
                    result: TestConnectionResult(
                      probeId: cmd.correlationId,
                      handshakeId: cmd.handshakeId,
                      serverVersion: '0.9.0',
                      protocolVersion: 22,
                      capabilities: const ServerCapabilities(liveHandoff: true),
                      pingRtt: const Duration(milliseconds: 12),
                      bridgeTool: BridgeTool.python3,
                      resolvedSocketPath: '~/.config/herdr/herdr.sock',
                      hostPortKey: 'mac-studio.tail91a.ts.net:22',
                      keyType: 'ssh-ed25519',
                      fingerprintSha256: _fp1,
                      pinStatus: TestConnectionPinStatus.stagedFirstUse,
                    ),
                  ),
                );
              } else {
                gw.emit(
                  TestConnectionCompleted(
                    probeId: cmd.correlationId,
                    handshakeId: cmd.handshakeId,
                    error: const HerdrTransportError(
                      kind: HerdrTransportErrorKind.socketNotFound,
                      message: 'Probed ~/.config/herdr/herdr.sock.',
                      isRetryable: false,
                    ),
                  ),
                );
              }
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('+ ADD HOST'));
          await tester.pumpAndSettle();

          await tester.enterText(
            _fieldInputByLabel('Display Name'),
            'Mac Studio',
          );
          await tester.enterText(
            _fieldInputByLabel('Tailscale Host'),
            'mac-studio.tail91a.ts.net',
          );
          await tester.enterText(_fieldInputByLabel('SSH Username'), 'alexis');

          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          // TOFU-FIRST-USE opens for probe; pin is NOT persisted yet.
          expect(find.text('Trust "Mac Studio"?'), findsOneWidget);
          expect(await harness.knownHostRepo.listPins(), isEmpty);

          await tester.tap(
            find.widgetWithText(FilledButton, 'Trust & Connect'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          // FORM-TEST-OK rendered at top of form, still staged until Save!
          expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsOneWidget);
          expect(find.text('0.9.0 (Protocol 22)'), findsOneWidget);
          expect(find.text('subscription_started (24 kinds)'), findsOneWidget);
          expect(find.textContaining('staged until Save'), findsOneWidget);
          expect(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
            findsNothing,
          );
          expect(await harness.knownHostRepo.listPins(), isEmpty);

          // Changing host immediately discards staged TOFU trust and reveals TEST CONNECTION!
          await tester.enterText(
            _fieldInputByLabel('Tailscale Host'),
            'other.tail91a.ts.net',
          );
          await tester.pumpAndSettle();
          expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsNothing);
          expect(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
            findsOneWidget,
          );

          // Save with new host routes to `/feed?host=<id>` and does NOT
          // persist the discarded staged pin.
          await tester.ensureVisible(
            find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
          );
          await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
          await tester.pumpAndSettle();
          expect(
            find.widgetWithText(HerdrPopoverButton, 'Mac Studio'),
            findsOneWidget,
          );
          expect(await harness.knownHostRepo.listPins(), isEmpty);

          // Switch back to Hosts via NAV-HOST-SWITCHER -> MANAGE HOSTS.
          await tester.tap(
            find.widgetWithText(HerdrPopoverButton, 'Mac Studio'),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('MANAGE HOSTS'));
          await tester.pumpAndSettle();
          expect(find.text('Mac Studio'), findsOneWidget);

          // Now add a second machine, run Test Connection -> TOFU -> Save persists pin.
          await tester.tap(find.text('+ ADD HOST'));
          await tester.pumpAndSettle();
          await tester.enterText(
            _fieldInputByLabel('Display Name'),
            'Studio 2',
          );
          await tester.enterText(
            _fieldInputByLabel('Tailscale Host'),
            'mac-studio.tail91a.ts.net',
          );
          await tester.enterText(_fieldInputByLabel('SSH Username'), 'alexis');

          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(
            find.widgetWithText(FilledButton, 'Trust & Connect'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsOneWidget);

          await tester.ensureVisible(
            find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
          );
          await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
          await tester.pumpAndSettle();
          final savedPins = await harness.knownHostRepo.listPins();
          expect(savedPins.length, 1);
          expect(savedPins.first.hostPortKey, 'mac-studio.tail91a.ts.net:22');
          expect(savedPins.first.fingerprintSha256, _fp1);
          expect(
            find.widgetWithText(HerdrPopoverButton, 'Studio 2'),
            findsOneWidget,
          );

          // Return to Hosts via host switcher for FORM-TEST-ERROR flow.
          await tester.tap(find.widgetWithText(HerdrPopoverButton, 'Studio 2'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('MANAGE HOSTS'));
          await tester.pumpAndSettle();

          // Test FORM-TEST-ERROR flow.
          await tester.tap(find.text('+ ADD HOST'));
          await tester.pumpAndSettle();
          await tester.enterText(_fieldInputByLabel('Display Name'), 'Broken');
          await tester.enterText(
            _fieldInputByLabel('Tailscale Host'),
            'broken.tail91a.ts.net',
          );
          await tester.enterText(_fieldInputByLabel('SSH Username'), 'alexis');

          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
          await tester.pumpAndSettle();

          expect(
            find.text('Socket not found on remote host (socketNotFound)'),
            findsOneWidget,
          );
          expect(
            find.textContaining('Staged TOFU trust cleared'),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'renders FORM-EDIT, DELETE-CONFIRM, conditional pin cleanup on host edit/delete',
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
            name: 'Build Rig',
            host: '100.88.14.9',
          );

          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1, m2]),
              knownHostsStorageKey: _encodeKnownHosts([
                KnownHostPin(
                  hostPortKey: m1.hostPortKey,
                  keyType: 'ssh-ed25519',
                  fingerprintSha256: _fp1,
                  version: 1,
                  trustedAt: DateTime.utc(2026, 11, 20),
                ),
                KnownHostPin(
                  hostPortKey: m2.hostPortKey,
                  keyType: 'ssh-ed25519',
                  fingerprintSha256: _fp2,
                  version: 2,
                  trustedAt: DateTime.utc(2026, 11, 20),
                ),
              ]),
            },
          );
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);

          // Open Edit for m1 via Host Details -> EDIT PROFILE.
          await tester.tap(find.text('MacBook Pro M3'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
          await tester.pumpAndSettle();

          expect(find.textContaining('EDIT: '), findsOneWidget);
          expect(find.text('Pinned Host Key'), findsOneWidget);
          expect(find.text('Trusted'), findsOneWidget);
          expect(find.textContaining(_fp1), findsOneWidget);
          expect(
            find.widgetWithText(OutlinedButton, 'FORGET KEY'),
            findsOneWidget,
          );

          // Delete m1 -> DELETE-CONFIRM -> deletes profile and unreferenced pin.
          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'DELETE MACHINE'),
          );
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'DELETE MACHINE'),
          );
          await tester.pumpAndSettle();

          expect(find.text('Delete "MacBook Pro M3"?'), findsOneWidget);
          await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
          await tester.pumpAndSettle();

          expect(find.text('MacBook Pro M3'), findsNothing);
          expect(await harness.knownHostRepo.getPin(m1.hostPortKey), isNull);
          expect(await harness.knownHostRepo.getPin(m2.hostPortKey), isNotNull);

          // Edit m2 host -> conditional cleanup removes old unreferenced pin & triggers reconnect.
          await tester.tap(find.text('Build Rig'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
          await tester.pumpAndSettle();
          await tester.enterText(
            _fieldInputByLabel('Tailscale Host'),
            '100.88.14.10',
          );
          await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
          await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
          await tester.pumpAndSettle();

          expect(await harness.knownHostRepo.getPin(m2.hostPortKey), isNull);
          expect(
            harness.gateway.sentCommands.whereType<UpdateMachineProfile>().any(
              (c) => c.profile.id == m2.id && c.reconnectIfActive,
            ),
            isTrue,
          );
        },
      );
    });
  }

  double relativeLuminance(Color c) {
    double channel(double v) => v <= 0.03928
        ? v / 12.92
        : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * channel(c.r) +
        0.7152 * channel(c.g) +
        0.0722 * channel(c.b);
  }

  double contrastRatio(Color fg, Color bg) {
    final l1 = relativeLuminance(fg);
    final l2 = relativeLuminance(bg);
    return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
  }

  group('MachineFormScreen probe lock & cancel', () {
    testWidgets(
      'disables Save/Test Connection while probe is in flight and aborts probe on Back navigation',
      (WidgetTester tester) async {
        final harness = MachineUiHarness();
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('+ ADD HOST'));
        await tester.pumpAndSettle();

        await tester.enterText(
          _fieldInputByLabel('Display Name'),
          'Probe Host',
        );
        await tester.enterText(
          _fieldInputByLabel('Tailscale Host'),
          'probe.tail91a.ts.net',
        );
        await tester.enterText(_fieldInputByLabel('SSH Username'), 'alexis');

        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.tap(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.pump();

        // In-flight: Save and Test Connection disabled; Cancel Test visible.
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
              )
              .onPressed,
          isNull,
        );
        expect(
          find.widgetWithText(OutlinedButton, 'CANCEL TEST'),
          findsOneWidget,
        );

        // Navigate Back while probe is in flight -> CancelTestConnection sent.
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<CancelTestConnection>().length,
          1,
        );
      },
    );

    testWidgets(
      'backing out after FORM-TEST-OK discards staged pin, and A->B->A host edit mid-probe aborts probe',
      (WidgetTester tester) async {
        final harness = MachineUiHarness();
        addTearDown(harness.dispose);

        harness.gateway.onCommand = (cmd, gw) {
          if (cmd is TestConnection) {
            gw.emit(
              HostKeyChallenge(
                correlationId: cmd.probeId,
                handshakeId: cmd.handshakeId,
                hostPortKey: cmd.profile.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                isMismatch: false,
                isProbe: true,
              ),
            );
          } else if (cmd is RespondHostKey && cmd.trust) {
            gw.emit(
              TestConnectionCompleted(
                probeId: cmd.correlationId,
                handshakeId: cmd.handshakeId,
                result: TestConnectionResult(
                  probeId: cmd.correlationId,
                  handshakeId: cmd.handshakeId,
                  serverVersion: '0.9.0',
                  protocolVersion: 22,
                  capabilities: null,
                  pingRtt: const Duration(milliseconds: 9),
                  bridgeTool: BridgeTool.python3,
                  resolvedSocketPath: '~/.config/herdr/herdr.sock',
                  hostPortKey: 'alpha.tail91a.ts.net:22',
                  keyType: 'ssh-ed25519',
                  fingerprintSha256: _fp1,
                  pinStatus: TestConnectionPinStatus.stagedFirstUse,
                ),
              ),
            );
          }
        };

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('+ ADD HOST'));
        await tester.pumpAndSettle();

        await tester.enterText(_fieldInputByLabel('Display Name'), 'Alpha');
        await tester.enterText(
          _fieldInputByLabel('Tailscale Host'),
          'alpha.tail91a.ts.net',
        );
        await tester.enterText(_fieldInputByLabel('SSH Username'), 'alexis');

        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.tap(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.widgetWithText(FilledButton, 'Trust & Connect'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsOneWidget);

        // Backing out after FORM-TEST-OK never persists profile or staged pin.
        await tapBottomRightEdge(tester, find.bySemanticsLabel('Back'));
        expect(find.text('NO HOSTS'), findsOneWidget);
        expect(await harness.knownHostRepo.listPins(), isEmpty);

        // A -> B -> A host change while probe is in flight aborts probe immediately.
        harness.gateway.onCommand = null;
        await tester.tap(find.text('+ ADD HOST'));
        await tester.pumpAndSettle();
        await tester.enterText(_fieldInputByLabel('Display Name'), 'Alpha 2');
        await tester.enterText(
          _fieldInputByLabel('Tailscale Host'),
          'alpha.tail91a.ts.net',
        );
        await tester.enterText(_fieldInputByLabel('SSH Username'), 'alexis');
        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.tap(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.pump();

        await tester.enterText(
          _fieldInputByLabel('Tailscale Host'),
          'beta.tail91a.ts.net',
        );
        await tester.pump();
        expect(
          harness.gateway.sentCommands.whereType<CancelTestConnection>().length,
          1,
        );
        await tester.enterText(
          _fieldInputByLabel('Tailscale Host'),
          'alpha.tail91a.ts.net',
        );
        await tester.pump();
        expect(
          find.widgetWithText(OutlinedButton, 'CANCEL TEST'),
          findsNothing,
        );

        // Editing SSH username or session name discards verified result & staged TOFU trust.
        harness.gateway.sentCommands.clear();
        harness.gateway.onCommand = (cmd, gw) {
          if (cmd is TestConnection) {
            gw.emit(
              HostKeyChallenge(
                correlationId: cmd.probeId,
                handshakeId: cmd.handshakeId,
                hostPortKey: cmd.profile.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                isMismatch: false,
              ),
            );
          } else if (cmd is RespondHostKey && cmd.trust) {
            gw.emit(
              TestConnectionCompleted(
                probeId: cmd.correlationId,
                handshakeId: cmd.handshakeId,
                result: TestConnectionResult(
                  probeId: cmd.correlationId,
                  handshakeId: cmd.handshakeId,
                  serverVersion: '0.9.0',
                  protocolVersion: 22,
                  capabilities: const ServerCapabilities(liveHandoff: true),
                  pingRtt: const Duration(milliseconds: 9),
                  bridgeTool: BridgeTool.python3,
                  resolvedSocketPath: '~/.config/herdr/herdr.sock',
                  hostPortKey: 'alpha.tail91a.ts.net:22',
                  keyType: 'ssh-ed25519',
                  fingerprintSha256: _fp1,
                  pinStatus: TestConnectionPinStatus.stagedFirstUse,
                ),
              ),
            );
          }
        };

        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.tap(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.widgetWithText(FilledButton, 'Trust & Connect'));
        await tester.pumpAndSettle();
        expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsOneWidget);

        await tester.enterText(_fieldInputByLabel('SSH Username'), 'bob');
        await tester.pumpAndSettle();
        expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsNothing);

        await tester.ensureVisible(
          find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
        );
        await tester.tap(find.widgetWithText(FilledButton, 'SAVE & CONNECT'));
        await tester.pumpAndSettle();
        expect(await harness.knownHostRepo.listPins(), isEmpty);
      },
    );

    for (final brightness in Brightness.values) {
      testWidgets(
        'disabled TEST CONNECTION and SAVE & CONNECT buttons meet >= 4.5:1 WCAG contrast (${brightness.name} theme)',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final harness = MachineUiHarness();
          addTearDown(harness.dispose);

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('+ ADD HOST'));
          await tester.pumpAndSettle();

          await tester.enterText(_fieldInputByLabel('Display Name'), 'Probe');
          await tester.enterText(
            _fieldInputByLabel('Tailscale Host'),
            'probe.tail91a.ts.net',
          );
          await tester.enterText(_fieldInputByLabel('SSH Username'), 'alexis');

          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.pump();

          final tokens = brightness == Brightness.dark
              ? HerdrThemeTokens.dark()
              : HerdrThemeTokens.light();
          const disabledState = <WidgetState>{WidgetState.disabled};

          final saveBtn = tester.widget<FilledButton>(
            find.widgetWithText(FilledButton, 'SAVE & CONNECT'),
          );
          final testBtn = tester.widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          expect(saveBtn.onPressed, isNull);
          expect(testBtn.onPressed, isNull);

          final saveBgRaw = saveBtn.style!.backgroundColor!.resolve(
            disabledState,
          )!;
          final saveBg = Color.alphaBlend(saveBgRaw, tokens.bg);
          final saveFg = Color.alphaBlend(
            saveBtn.style!.foregroundColor!.resolve(disabledState)!,
            saveBg,
          );
          expect(contrastRatio(saveFg, saveBg), greaterThanOrEqualTo(4.5));

          final testBgRaw = testBtn.style!.backgroundColor!.resolve(
            disabledState,
          )!;
          final testBg = Color.alphaBlend(testBgRaw, tokens.bg);
          final testFg = Color.alphaBlend(
            testBtn.style!.foregroundColor!.resolve(disabledState)!,
            testBg,
          );
          expect(contrastRatio(testFg, testBg), greaterThanOrEqualTo(4.5));
        },
      );
    }

    testWidgets(
      'short viewport 844x390 landscape uses 32dp topbar/inputs/buttons, keeps >=40dp switch, and folds footer under keyboard while keeping CANCEL TEST reachable',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(844, 390);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final harness = MachineUiHarness();
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('+ ADD HOST'));
        await tester.pumpAndSettle();

        expect(tester.getSize(find.byType(HerdrTopBar)).height, 32.0);
        expect(
          tester
              .getSize(find.widgetWithText(FilledButton, 'SAVE & CONNECT'))
              .height,
          32.0,
        );
        expect(
          tester.getSize(find.byType(HerdrSwitch)).height,
          greaterThanOrEqualTo(40.0),
        );
        expect(
          tester.getSize(find.byType(HerdrSegmentedControl)).height,
          greaterThanOrEqualTo(48.0),
        );

        // Footer is pinned when body height >= 180dp, and scrolls back to invalid field.
        final saveButton = find.widgetWithText(FilledButton, 'SAVE & CONNECT');
        expect(tester.getRect(saveButton).bottom, lessThanOrEqualTo(390.0));
        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        final displayNameError = find.text(
          'Display name must be between 1 and 64 characters.',
        );
        expect(displayNameError, findsOneWidget);
        final errorRect = tester.getRect(displayNameError);
        expect(errorRect.top, greaterThanOrEqualTo(32.0));
        expect(errorRect.bottom, lessThanOrEqualTo(390.0));

        // Now fill valid inputs, simulate secure storage write failure, submit,
        // and confirm the top error banner scrolls visible.
        await tester.ensureVisible(_fieldInputByLabel('Display Name'));
        await tester.enterText(_fieldInputByLabel('Display Name'), 'Short');
        await tester.ensureVisible(_fieldInputByLabel('Tailscale Host'));
        await tester.enterText(
          _fieldInputByLabel('Tailscale Host'),
          'short.tail91a.ts.net',
        );
        await tester.ensureVisible(_fieldInputByLabel('SSH Username'));
        await tester.enterText(_fieldInputByLabel('SSH Username'), 'alexis');
        harness.kvStore.simulatedWriteError = Exception('Storage locked');

        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        final saveBanner = find.text('Unable to save host');
        expect(saveBanner, findsOneWidget);
        final bannerRect = tester.getRect(saveBanner);
        expect(bannerRect.top, greaterThanOrEqualTo(32.0));
        expect(bannerRect.bottom, lessThanOrEqualTo(390.0));

        // Simulate soft keyboard covering 220dp -> body maxHeight = 138 < 180 -> footer folds
        // into scroll view and CANCEL TEST remains reachable via scroll!
        harness.kvStore.simulatedWriteError = null;
        tester.view.viewInsets = const FakeViewPadding(bottom: 220);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.tap(
          find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
        );
        await tester.pump();

        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'CANCEL TEST'),
        );
        await tester.tap(find.widgetWithText(OutlinedButton, 'CANCEL TEST'));
        await tester.pumpAndSettle();
        expect(
          harness.gateway.sentCommands.whereType<CancelTestConnection>().length,
          1,
        );
      },
    );

    testWidgets(
      '768x1024 tablet constrains form body to <=560dp, footer to <=532dp, and supports FORM-EDIT FORGET KEY',
      (WidgetTester tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(768, 1024);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final m1 = _machine(
          id: '11111111-1111-4111-8111-111111111111',
          name: 'Tablet Host',
          host: 'tablet.tail91a.ts.net',
        );
        final harness = MachineUiHarness(
          initialKv: {
            machinesStorageKey: _encodeMachines([m1]),
            knownHostsStorageKey: _encodeKnownHosts([
              KnownHostPin(
                hostPortKey: m1.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                version: 1,
                trustedAt: DateTime.utc(2026, 11, 20),
              ),
            ]),
          },
        );
        addTearDown(harness.dispose);

        await tester.pumpWidget(harness.buildApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Tablet Host'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
        await tester.pumpAndSettle();

        expect(tester.getSize(find.byType(HerdrFormSection).first).width, 560);
        expect(
          tester.getSize(find.widgetWithText(FilledButton, 'SAVE')).width,
          lessThanOrEqualTo(532),
        );

        await tester.ensureVisible(
          find.widgetWithText(OutlinedButton, 'FORGET KEY'),
        );
        await tester.tap(find.widgetWithText(OutlinedButton, 'FORGET KEY'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(FilledButton, 'Forget & Disconnect'),
        );
        await tester.pumpAndSettle();

        expect(await harness.knownHostRepo.getPin(m1.hostPortKey), isNull);
        expect(find.text('Pinned Host Key'), findsNothing);
      },
    );
  });
}
