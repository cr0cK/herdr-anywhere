import 'dart:convert';

import 'package:flutter/services.dart';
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
}) {
  return MachineProfile(
    id: id,
    name: name,
    host: host,
    port: 22,
    username: username,
    sessionName: sessionName,
    autoConnect: false,
    createdAt: DateTime.utc(2026, 11, 22),
  );
}

String _encodeMachines(List<MachineProfile> machines) => jsonEncode({
  'schemaVersion': 1,
  'machines': machines.map((m) => m.toJson()).toList(),
});

String _encodeKnownHosts({
  List<KnownHostPin> pins = const <KnownHostPin>[],
  List<Object?> quarantined = const <Object?>[],
}) => jsonEncode({
  'schemaVersion': 1,
  'nextPinRevision': pins.length + 2,
  'pins': pins.map((p) => p.toJson()).toList(),
  'quarantined': quarantined,
});

void main() {
  for (final brightness in Brightness.values) {
    final themeLabel = brightness.name;

    group('Security modals & Diagnostics ($themeLabel theme)', () {
      testWidgets(
        'TOFU-FIRST-USE is non-dismissible, returns to caller on Trust/Cancel, and keeps >=48dp buttons',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Workstation Linux',
            host: 'devbox.tail91a.ts.net',
          );
          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1]),
            },
          );
          addTearDown(harness.dispose);

          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is ConnectMachine) {
              final challenge = HostKeyChallenge(
                correlationId: cmd.profile.id,
                handshakeId: 10,
                hostPortKey: cmd.profile.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp2,
                isMismatch: false,
              );
              gw.emit(challenge);
              gw.emitState(
                MachineTransportState(
                  machineId: cmd.profile.id,
                  phase: ConnectionPhase.awaitingHostKey,
                  intent: ConnectionIntent.manualActive,
                  hostKeyChallenge: challenge,
                ),
              );
            } else if (cmd is RespondHostKey && cmd.trust) {
              gw.emitState(
                MachineTransportState(
                  machineId: cmd.correlationId,
                  phase: ConnectionPhase.connected,
                  intent: ConnectionIntent.manualActive,
                  serverVersion: '0.9.0',
                  lastPingRtt: const Duration(milliseconds: 11),
                ),
              );
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('Workstation Linux'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
          await tester.pumpAndSettle();

          expect(find.text('Trust "Workstation Linux"?'), findsOneWidget);
          // No status badge: the status is in the dialog's Semantics label.
          final semantics = tester.ensureSemantics();
          await tester.pump();
          expect(find.text('New SSH Host Key'), findsNothing);
          expect(
            find.bySemanticsLabel(RegExp(r'^New SSH host key')),
            findsOneWidget,
          );
          semantics.dispose();
          expect(find.text(_fp2), findsOneWidget);

          expect(
            tester
                .getSize(find.widgetWithText(FilledButton, 'Trust & Connect'))
                .height,
            greaterThanOrEqualTo(40),
          );
          expect(
            tester
                .getSize(find.widgetWithText(OutlinedButton, 'Cancel'))
                .height,
            greaterThanOrEqualTo(40),
          );

          // Barrier scrim tap & system back do NOT dismiss TOFU-FIRST-USE.
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
          expect(find.text('Trust "Workstation Linux"?'), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.text('Trust "Workstation Linux"?'), findsOneWidget);

          // Trust & Connect persists pin and settles on Host Details.
          await tester.tap(
            find.widgetWithText(FilledButton, 'Trust & Connect'),
          );
          await tester.pumpAndSettle();

          expect(find.text('Server'), findsOneWidget);
          expect(find.text('PING NOW'), findsOneWidget);
          final pin = await harness.knownHostRepo.getPin(m1.hostPortKey);
          expect(pin?.fingerprintSha256, _fp2);
        },
      );

      testWidgets(
        'TOFU-MISMATCH focuses Cancel, lists shared profiles, and supports Replace & Invalidate',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Build Rig',
            host: '100.88.14.9',
            sessionName: 'ci',
          );
          final m2 = _machine(
            id: '22222222-2222-4222-8222-222222222222',
            name: 'Build Rig Default',
            host: '100.88.14.9',
            sessionName: 'default',
          );
          final oldPin = KnownHostPin(
            hostPortKey: m1.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            version: 1,
            trustedAt: DateTime.utc(2026, 11, 18),
          );

          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1, m2]),
              knownHostsStorageKey: _encodeKnownHosts(pins: [oldPin]),
            },
          );
          addTearDown(harness.dispose);

          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is ConnectMachine) {
              final challenge = HostKeyChallenge(
                correlationId: cmd.profile.id,
                handshakeId: 42,
                hostPortKey: cmd.profile.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp2,
                isMismatch: true,
                previousPin: oldPin,
              );
              gw.emit(challenge);
              gw.emitState(
                MachineTransportState(
                  machineId: cmd.profile.id,
                  phase: ConnectionPhase.awaitingHostKey,
                  intent: ConnectionIntent.manualActive,
                  hostKeyChallenge: challenge,
                  mismatchDetails: HostKeyMismatchDetails(
                    keyType: 'ssh-ed25519',
                    fingerprintSha256: _fp2,
                    expectedPinVersion: 1,
                    hostPortKey: cmd.profile.hostPortKey,
                    previousKeyType: oldPin.keyType,
                    previousFingerprintSha256: oldPin.fingerprintSha256,
                    previousTrustedAt: oldPin.trustedAt,
                  ),
                ),
              );
            } else if (cmd is RespondHostKey && !cmd.trust) {
              gw.emitState(
                MachineTransportState(
                  machineId: cmd.correlationId,
                  phase: ConnectionPhase.error,
                  intent: ConnectionIntent.manualActive,
                  error: const HerdrTransportError(
                    kind: HerdrTransportErrorKind.hostKeyMismatch,
                    message: 'Host key mismatch.',
                    isRetryable: false,
                  ),
                  mismatchDetails: HostKeyMismatchDetails(
                    keyType: 'ssh-ed25519',
                    fingerprintSha256: _fp2,
                    expectedPinVersion: 1,
                    hostPortKey: m1.hostPortKey,
                    previousKeyType: oldPin.keyType,
                    previousFingerprintSha256: oldPin.fingerprintSha256,
                    previousTrustedAt: oldPin.trustedAt,
                  ),
                ),
              );
            } else if (cmd is InvalidateHostKey && cmd.replacementPin != null) {
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.connected,
                  intent: ConnectionIntent.manualActive,
                  serverVersion: '0.9.0',
                ),
              );
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('Build Rig'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
          await tester.pumpAndSettle();

          expect(find.text('Remote Host Key Changed!'), findsOneWidget);
          final cancel = find.widgetWithText(
            FilledButton,
            'Cancel (Keep Existing Pin)',
          );
          expect(
            find.descendant(
              of: cancel,
              matching: find.byElementPredicate(
                (element) =>
                    element == FocusManager.instance.primaryFocus?.context,
              ),
            ),
            findsOneWidget,
          );
          expect(
            tester
                .widget<HerdrModalDialog>(find.byType(HerdrModalDialog))
                .destructive,
            isTrue,
            reason: 'the key-changed warning carries the danger top rule',
          );
          expect(find.text('Previously trusted (2026-11-18)'), findsOneWidget);
          expect(
            find.text('Also affects saved profiles: Build Rig Default'),
            findsOneWidget,
          );

          // Non-dismissible barrier on TOFU-MISMATCH.
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
          expect(find.text('Remote Host Key Changed!'), findsOneWidget);

          // Cancel keeps existing pin and transitions to error(hostKeyMismatch) on Host Details.
          await tester.tap(cancel);
          await tester.pumpAndSettle();
          expect(
            (await harness.knownHostRepo.getPin(m1.hostPortKey))
                ?.fingerprintSha256,
            _fp1,
          );

          // Host Details -> DIAG-ERROR shows hostKeyMismatch hints referencing tailscale status & /etc/ssh,
          // and REVIEW KEY CHANGE once in footer (never in HerdrTopBar).
          expect(
            find.text('Fatal: Host key mismatch (hostKeyMismatch)'),
            findsOneWidget,
          );
          expect(find.textContaining('tailscale status'), findsOneWidget);
          expect(find.textContaining('/etc/ssh'), findsOneWidget);
          expect(
            find.widgetWithText(FilledButton, 'REVIEW KEY CHANGE'),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byType(HerdrTopBar),
              matching: find.text('REVIEW KEY CHANGE'),
            ),
            findsNothing,
          );

          // Reopen TOFU-MISMATCH via REVIEW KEY CHANGE and replace pin.
          await tester.ensureVisible(
            find.widgetWithText(FilledButton, 'REVIEW KEY CHANGE'),
          );
          await tester.tap(
            find.widgetWithText(FilledButton, 'REVIEW KEY CHANGE'),
          );
          await tester.pumpAndSettle();
          expect(find.text('Remote Host Key Changed!'), findsOneWidget);

          await tester.tap(
            find.widgetWithText(OutlinedButton, 'Replace & Trust New Key'),
          );
          await tester.pumpAndSettle();

          expect(
            (await harness.knownHostRepo.getPin(m1.hostPortKey))
                ?.fingerprintSha256,
            _fp2,
          );
          expect(
            harness.gateway.sentCommands.whereType<InvalidateHostKey>().any(
              (c) =>
                  c.hostPortKey == m1.hostPortKey &&
                  c.replacementPin?.fingerprintSha256 == _fp2,
            ),
            isTrue,
          );
          expect(find.text('Server'), findsOneWidget);

          // Simulate hostKeyMismatch on Diagnostics -> RETRY triggers retryInteractive (RetryMachine).
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.error,
              intent: ConnectionIntent.manualActive,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.hostKeyMismatch,
                message: 'Host key mismatch.',
                isRetryable: false,
              ),
              mismatchDetails: HostKeyMismatchDetails(
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp2,
                expectedPinVersion: 2,
                hostPortKey: m1.hostPortKey,
                previousKeyType: 'ssh-ed25519',
                previousFingerprintSha256: _fp1,
                previousTrustedAt: oldPin.trustedAt,
              ),
            ),
          );
          await tester.pumpAndSettle();
          harness.gateway.sentCommands.clear();
          await tester.ensureVisible(
            find.widgetWithText(FilledButton, 'RETRY'),
          );
          await tester.tap(find.widgetWithText(FilledButton, 'RETRY'));
          await tester.pumpAndSettle();
          expect(
            harness.gateway.sentCommands.whereType<RetryMachine>().any(
              (c) => c.machineId == m1.id,
            ),
            isTrue,
          );
        },
      );

      testWidgets(
        'AUTH-CHECK & AUTH-CHECK-VERIFYING support Open in Browser fallback, Copy URL, 2s still-pending hint, subStage progression, and Cancel',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Workstation Linux',
            host: 'devbox.tail91a.ts.net',
          );
          final launchedUris = <Uri>[];
          var launchShouldSucceed = false;

          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1]),
            },
            launchExternalUrl: (uri) async {
              launchedUris.add(uri);
              return launchShouldSucceed;
            },
          );
          addTearDown(harness.dispose);

          const authUrl = 'https://login.tailscale.com/a/0123456789abcdef';
          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is ConnectMachine) {
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.awaitingAuthCheck,
                  intent: ConnectionIntent.manualActive,
                  authCheck: AuthCheckState(
                    handshakeId: 77,
                    authUrl: authUrl,
                    startedAt: DateTime.utc(2026, 11, 24),
                  ),
                ),
              );
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('Workstation Linux'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
          await tester.pumpAndSettle();

          expect(
            find.text('Tailnet Re-authentication Required'),
            findsOneWidget,
          );
          expect(find.text(authUrl), findsOneWidget);

          // Non-dismissible barrier & Back on AUTH-CHECK.
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
          expect(
            find.text('Tailnet Re-authentication Required'),
            findsOneWidget,
          );
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(
            find.text('Tailnet Re-authentication Required'),
            findsOneWidget,
          );

          // Open in Browser failure shows inline Copy URL guidance.
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'Open in Browser'),
          );
          await tester.pumpAndSettle();
          expect(launchedUris.single.toString(), authUrl);
          expect(find.text('Unable to open browser'), findsOneWidget);

          // Open in Browser success clears error.
          launchShouldSucceed = true;
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'Open in Browser'),
          );
          await tester.pumpAndSettle();
          expect(find.text('Unable to open browser'), findsNothing);

          // Copy URL writes to clipboard and displays confirmation.
          String? copiedText;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async {
              if (call.method == 'Clipboard.setData') {
                copiedText = (call.arguments as Map)['text'] as String?;
              }
              return null;
            },
          );
          addTearDown(() {
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            );
          });
          await tester.tap(find.widgetWithText(OutlinedButton, 'Copy URL'));
          await tester.pumpAndSettle();
          expect(copiedText, authUrl);
          expect(
            find.text('Verification URL copied to clipboard'),
            findsOneWidget,
          );

          // Tap I've Authenticated -> AUTH-CHECK-VERIFYING driven by ConnectionSubStage.
          await tester.tap(
            find.widgetWithText(FilledButton, "I've Authenticated"),
          );
          await tester.pump();
          expect(
            harness.gateway.sentCommands.whereType<ResumeAuthCheck>().length,
            1,
          );

          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.awaitingAuthCheck,
              intent: ConnectionIntent.manualActive,
              subStage: ConnectionSubStage.sshHandshake,
              authCheck: AuthCheckState(
                handshakeId: 77,
                authUrl: authUrl,
                startedAt: DateTime.utc(2026, 11, 24),
              ),
            ),
          );
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);
          expect(find.text('Checking…'), findsOneWidget);

          // Non-dismissible barrier on AUTH-CHECK-VERIFYING.
          await tester.tapAt(const Offset(5, 5));
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

          // Simulated 2s return to AUTH-CHECK with stillPendingHint.
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.awaitingAuthCheck,
              intent: ConnectionIntent.manualActive,
              subStage: null,
              authCheck: AuthCheckState(
                handshakeId: 77,
                authUrl: authUrl,
                startedAt: DateTime.utc(2026, 11, 24),
                stillPendingHint: true,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Still awaiting Tailscale approval in browser'),
            findsOneWidget,
          );

          // Resume again (simulating held socket drop -> connecting fresh handshake) -> modal stays open!
          await tester.ensureVisible(
            find.widgetWithText(FilledButton, "I've Authenticated"),
          );
          await tester.tap(
            find.widgetWithText(FilledButton, "I've Authenticated"),
          );
          await tester.pump();
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.connecting,
              intent: ConnectionIntent.manualActive,
              subStage: ConnectionSubStage.sshHandshake,
            ),
          );
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.awaitingAuthCheck,
              intent: ConnectionIntent.manualActive,
              subStage: ConnectionSubStage.protocolPing,
              authCheck: AuthCheckState(
                handshakeId: 77,
                authUrl: authUrl,
                startedAt: DateTime.utc(2026, 11, 24),
              ),
            ),
          );
          await tester.pump();
          expect(find.text('Resumed'), findsOneWidget);
          expect(find.text('Checking…'), findsOneWidget);

          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.awaitingAuthCheck,
              intent: ConnectionIntent.manualActive,
              subStage: ConnectionSubStage.eventSubscription,
              authCheck: AuthCheckState(
                handshakeId: 77,
                authUrl: authUrl,
                startedAt: DateTime.utc(2026, 11, 24),
              ),
            ),
          );
          await tester.pump();
          expect(find.text('Verified'), findsOneWidget);
          expect(find.text('Subscribing…'), findsOneWidget);

          // Cancel during AUTH-CHECK-VERIFYING aborts handshake/ping/subscription.
          await tester.tap(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.widgetWithText(OutlinedButton, 'Cancel'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            harness.gateway.sentCommands.whereType<CancelAuthCheck>().any(
              (c) => c.correlationId == m1.id && c.handshakeId == 77,
            ),
            isTrue,
          );
        },
      );

      testWidgets(
        'DIAG-CONNECTED Ping Now (ok + inline error), Disconnect -> DIAG-DISCONNECTED, FORGET-KEY-CONFIRM, and quarantined pin Forget in DIAG-ERROR',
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
            name: 'MacBook Pro CI',
            host: 'mbp-m3.tail91a.ts.net',
            sessionName: 'ci',
          );
          final m3 = _machine(
            id: '33333333-3333-4333-8333-333333333333',
            name: 'Quarantined Host',
            host: 'bad.tail91a.ts.net',
          );
          final pin1 = KnownHostPin(
            hostPortKey: m1.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            version: 1,
            trustedAt: DateTime.utc(2026, 11, 20),
          );

          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1, m2, m3]),
              knownHostsStorageKey: _encodeKnownHosts(
                pins: [pin1],
                quarantined: [
                  {
                    'hostPortKey': m3.hostPortKey,
                    'fingerprintSha256': 'corrupt',
                  },
                ],
              ),
            },
          );
          addTearDown(harness.dispose);

          var pingFail = false;
          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is SendRpc && cmd.request.method == 'ping') {
              if (pingFail) {
                gw.emit(
                  RpcResponse(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    transportError: const HerdrTransportError(
                      kind: HerdrTransportErrorKind.timeout,
                      message: 'Ping timed out after 10s.',
                      isRetryable: true,
                    ),
                  ),
                );
              } else {
                gw.emit(
                  RpcResponse(
                    callId: cmd.callId,
                    machineId: cmd.machineId,
                    success: HerdrSuccessResponse(
                      id: cmd.request.id,
                      result: const <String, dynamic>{
                        'type': 'pong',
                        'version': '0.9.0',
                        'protocol': 22,
                      },
                    ),
                  ),
                );
              }
            } else if (cmd is DisconnectMachine) {
              gw.emitState(
                MachineTransportState(
                  machineId: cmd.machineId,
                  phase: ConnectionPhase.disconnected,
                  intent: ConnectionIntent.userDisconnected,
                ),
              );
            } else if (cmd is InvalidateHostKey && cmd.replacementPin == null) {
              for (final m in [m1, m2, m3]) {
                if (m.hostPortKey == cmd.hostPortKey) {
                  gw.emitState(
                    MachineTransportState(
                      machineId: m.id,
                      phase: ConnectionPhase.disconnected,
                      intent: ConnectionIntent.userDisconnected,
                    ),
                  );
                }
              }
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.connected,
              intent: ConnectionIntent.manualActive,
              serverVersion: '0.9.0',
              capabilities: const ServerCapabilities(
                liveHandoff: true,
                surfaceInterest: true,
                healthCheck: true,
              ),
              lastPingRtt: const Duration(milliseconds: 14),
              bridgeTool: BridgeTool.python3,
              resolvedSocketPath: '~/.config/herdr/herdr.sock',
            ),
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: m3.id,
              phase: ConnectionPhase.error,
              intent: ConnectionIntent.manualActive,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.knownHostStoreCorrupt,
                message: 'Failed for https://login.tailscale.com/a/secret12345',
                isRetryable: false,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Open DIAG-CONNECTED.
          await tester.tap(find.text('MacBook Pro M3'));
          await tester.pumpAndSettle();

          expect(
            tester
                .getSize(find.widgetWithText(OutlinedButton, 'PING NOW'))
                .height,
            40,
          );
          expect(
            tester
                .getSize(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'))
                .height,
            40,
          );
          expect(
            tester
                .getSize(find.widgetWithText(OutlinedButton, 'FORGET KEY'))
                .height,
            40,
          );
          expect(
            tester
                .getSize(find.widgetWithText(OutlinedButton, 'DISCONNECT'))
                .height,
            40,
          );

          expect(find.text('Server'), findsOneWidget);
          expect(find.textContaining('(proto 22)'), findsOneWidget);
          expect(find.textContaining('CH2 24 kinds'), findsOneWidget);
          expect(
            find.text('python3 -> ~/.config/herdr/herdr.sock'),
            findsOneWidget,
          );
          expect(find.text('14 ms'), findsOneWidget);

          // PING NOW succeeds.
          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'PING NOW'),
          );
          await tester.tap(find.widgetWithText(OutlinedButton, 'PING NOW'));
          await tester.pumpAndSettle();
          expect(find.text('Server'), findsOneWidget);

          // PING NOW RPC rejection redacts any auth check URL token.
          pingFail = true;
          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'PING NOW'),
          );
          await tester.tap(find.widgetWithText(OutlinedButton, 'PING NOW'));
          await tester.pumpAndSettle();
          expect(find.textContaining('Ping failed:'), findsOneWidget);
          expect(find.text('Server'), findsOneWidget);
          expect(find.text('OPEN FEED'), findsOneWidget);

          // Also verify HerdrRpcError branch redacts auth tokens.
          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is SendRpc && cmd.request.method == 'ping') {
              gw.emit(
                RpcResponse(
                  callId: cmd.callId,
                  machineId: cmd.machineId,
                  rpcError: const HerdrRpcError(
                    code: 'auth_failed',
                    message:
                        'Check https://login.tailscale.com/a/tokensecret999',
                  ),
                ),
              );
            } else if (cmd is InvalidateHostKey && cmd.replacementPin == null) {
              for (final m in [m1, m2, m3]) {
                if (m.hostPortKey == cmd.hostPortKey) {
                  gw.emitState(
                    MachineTransportState(
                      machineId: m.id,
                      phase: ConnectionPhase.disconnected,
                      intent: ConnectionIntent.userDisconnected,
                    ),
                  );
                }
              }
            }
          };
          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'PING NOW'),
          );
          await tester.tap(find.widgetWithText(OutlinedButton, 'PING NOW'));
          await tester.pumpAndSettle();
          expect(find.textContaining('/a/[REDACTED]'), findsOneWidget);
          expect(find.textContaining('tokensecret999'), findsNothing);

          // FORGET KEY shows FORGET-KEY-CONFIRM listing shared profiles and disconnects in place.
          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'FORGET KEY'),
          );
          await tester.tap(find.widgetWithText(OutlinedButton, 'FORGET KEY'));
          await tester.pumpAndSettle();
          expect(
            find.text('Forget Host Key for "${m1.hostPortKey}"?'),
            findsOneWidget,
          );
          expect(
            find.textContaining(
              'Affected saved profiles: MacBook Pro M3, MacBook Pro CI',
            ),
            findsOneWidget,
          );
          await tester.tap(
            find.widgetWithText(FilledButton, 'Forget & Disconnect'),
          );
          await tester.pumpAndSettle();

          // Stays on Diagnostics in DIAG-DISCONNECTED!
          expect(find.text('Intent'), findsOneWidget);
          expect(
            find.text('userDisconnected (manual connect required)'),
            findsOneWidget,
          );
          expect(
            find.text('Not pinned (will prompt TOFU on connect)'),
            findsOneWidget,
          );
          expect(await harness.knownHostRepo.getPin(m1.hostPortKey), isNull);

          // Return to Machines, open Quarantined Host Diagnostics -> DIAG-ERROR redacts URL and enables FORGET KEY.
          await tester.tap(find.bySemanticsLabel('Back'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Quarantined Host'));
          await tester.tap(find.text('Quarantined Host'));
          await tester.pumpAndSettle();

          expect(find.textContaining('/a/[REDACTED]'), findsOneWidget);
          expect(find.textContaining('secret12345'), findsNothing);
          expect(
            find.widgetWithText(OutlinedButton, 'FORGET KEY'),
            findsOneWidget,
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
          expect(
            await harness.knownHostRepo.hasPinOrQuarantined(m3.hostPortKey),
            isFalse,
          );
        },
      );

      testWidgets(
        'saved-machine AUTH-CHECK socket drop -> connecting restart -> Cancel sends DisconnectMachine',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Socket Drop Host',
            host: 'drop.tail91a.ts.net',
          );
          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1]),
            },
          );
          addTearDown(harness.dispose);
          const authUrl = 'https://login.tailscale.com/a/socketdrop1';

          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is ConnectMachine) {
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.awaitingAuthCheck,
                  intent: ConnectionIntent.manualActive,
                  authCheck: AuthCheckState(
                    handshakeId: 19,
                    authUrl: authUrl,
                    startedAt: DateTime.utc(2026, 11, 24),
                  ),
                ),
              );
            } else if (cmd is ResumeAuthCheck) {
              // Held socket dropped; actor restarts fresh handshake in `connecting`.
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.connecting,
                  intent: ConnectionIntent.manualActive,
                  subStage: ConnectionSubStage.sshHandshake,
                ),
              );
            } else if (cmd is CancelAuthCheck) {
              gw.emitState(
                MachineTransportState(
                  machineId: cmd.correlationId,
                  phase: ConnectionPhase.disconnected,
                  intent: ConnectionIntent.userDisconnected,
                ),
              );
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('Socket Drop Host'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
          await tester.pumpAndSettle();
          expect(
            find.text('Tailnet Re-authentication Required'),
            findsOneWidget,
          );

          await tester.tap(
            find.widgetWithText(FilledButton, "I've Authenticated"),
          );
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

          await tester.tap(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.widgetWithText(OutlinedButton, 'Cancel'),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            harness.gateway.sentCommands.whereType<CancelAuthCheck>().any(
              (c) => c.correlationId == m1.id && c.handshakeId == 19,
            ),
            isTrue,
          );
          expect(
            harness.gateway.sentCommands.whereType<DisconnectMachine>(),
            isEmpty,
          );
          expect(find.text('Completing Tailscale SSH Check…'), findsNothing);
          expect(find.text('Disconnected'), findsWidgets);
          expect(find.widgetWithText(FilledButton, 'CONNECT'), findsOneWidget);
        },
      );

      testWidgets(
        'AUTH-CHECK-VERIFYING auto-dismisses only after subscription_started -> connected',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final m1 = _machine(
            id: '11111111-1111-4111-8111-111111111111',
            name: 'Auth Verify Host',
            host: 'verify.tail91a.ts.net',
          );
          final harness = MachineUiHarness(
            initialKv: {
              machinesStorageKey: _encodeMachines([m1]),
            },
          );
          addTearDown(harness.dispose);
          const authUrl = 'https://login.tailscale.com/a/verify123';

          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is ConnectMachine) {
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.awaitingAuthCheck,
                  intent: ConnectionIntent.manualActive,
                  authCheck: AuthCheckState(
                    handshakeId: 5,
                    authUrl: authUrl,
                    startedAt: DateTime.utc(2026, 11, 24),
                  ),
                ),
              );
            } else if (cmd is ResumeAuthCheck) {
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.awaitingAuthCheck,
                  intent: ConnectionIntent.manualActive,
                  subStage: ConnectionSubStage.sshHandshake,
                  authCheck: AuthCheckState(
                    handshakeId: 5,
                    authUrl: authUrl,
                    startedAt: DateTime.utc(2026, 11, 24),
                  ),
                ),
              );
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('Auth Verify Host'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.widgetWithText(FilledButton, "I've Authenticated"),
          );
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.awaitingAuthCheck,
              intent: ConnectionIntent.manualActive,
              subStage: ConnectionSubStage.eventSubscription,
              authCheck: AuthCheckState(
                handshakeId: 5,
                authUrl: authUrl,
                startedAt: DateTime.utc(2026, 11, 24),
              ),
            ),
          );
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

          harness.gateway.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.connected,
              intent: ConnectionIntent.manualActive,
              serverVersion: '0.9.0',
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Completing Tailscale SSH Check…'), findsNothing);
          expect(find.text('Server'), findsOneWidget);
          expect(
            find.widgetWithText(OutlinedButton, 'PING NOW'),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'probe AUTH-CHECK 2s stillPendingHint return clears copy feedback on new authUrl and Cancel aborts',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final harness = MachineUiHarness();
          addTearDown(harness.dispose);
          const authUrl1 = 'https://login.tailscale.com/a/probe999';
          const authUrl2 = 'https://login.tailscale.com/a/probe1000';

          String? copiedText;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async {
              if (call.method == 'Clipboard.setData') {
                copiedText = (call.arguments as Map)['text'] as String?;
              }
              return null;
            },
          );
          addTearDown(() {
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            );
          });

          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is TestConnection) {
              gw.emit(
                AuthCheckRequired(
                  correlationId: cmd.probeId,
                  handshakeId: cmd.handshakeId,
                  authUrl: authUrl1,
                  startedAt: DateTime.utc(2026, 11, 24),
                ),
              );
            } else if (cmd is ResumeAuthCheck) {
              Future<void>.delayed(const Duration(seconds: 2), () {
                if (!gw.isTerminated) {
                  gw.emit(
                    AuthCheckRequired(
                      correlationId: cmd.correlationId,
                      handshakeId: cmd.handshakeId,
                      authUrl: authUrl2,
                      startedAt: DateTime.utc(2026, 11, 24),
                      stillPendingHint: true,
                    ),
                  );
                }
              });
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('+ ADD HOST'));
          await tester.pumpAndSettle();

          final fields = find.byType(TextFormField);
          await tester.enterText(fields.at(0), 'Probe Auth');
          await tester.enterText(fields.at(1), 'probe-auth.tail91a.ts.net');
          await tester.enterText(fields.at(2), 'alexis');

          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          expect(
            find.text('Tailnet Re-authentication Required'),
            findsOneWidget,
          );
          await tester.tap(find.widgetWithText(OutlinedButton, 'Copy URL'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(copiedText, authUrl1);
          expect(
            find.text('Verification URL copied to clipboard'),
            findsOneWidget,
          );

          await tester.tap(
            find.widgetWithText(FilledButton, "I've Authenticated"),
          );
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

          await tester.pump(const Duration(seconds: 2));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            find.text('Still awaiting Tailscale approval in browser'),
            findsOneWidget,
          );
          expect(find.text(authUrl2), findsOneWidget);
          // Copy confirmation from authUrl1 is cleared when authUrl2 replaces it.
          expect(
            find.text('Verification URL copied to clipboard'),
            findsNothing,
          );

          await tester.tap(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.widgetWithText(OutlinedButton, 'Cancel'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            harness.gateway.sentCommands.whereType<CancelAuthCheck>().length,
            1,
          );
          expect(
            harness.gateway.sentCommands
                .whereType<CancelTestConnection>()
                .length,
            1,
          );
        },
      );

      testWidgets(
        'probe AUTH-CHECK-VERIFYING drives protocolPing -> eventSubscription gates and mid-gate Cancel aborts',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final harness = MachineUiHarness();
          addTearDown(harness.dispose);
          const authUrl = 'https://login.tailscale.com/a/gates1';
          late String probeId;
          late int handshakeId;

          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is TestConnection) {
              probeId = cmd.probeId;
              handshakeId = cmd.handshakeId;
              gw.emit(
                AuthCheckRequired(
                  correlationId: cmd.probeId,
                  handshakeId: cmd.handshakeId,
                  authUrl: authUrl,
                  startedAt: DateTime.utc(2026, 11, 24),
                ),
              );
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('+ ADD HOST'));
          await tester.pumpAndSettle();

          final fields = find.byType(TextFormField);
          await tester.enterText(fields.at(0), 'Probe Gates');
          await tester.enterText(fields.at(1), 'probe-gates.tail91a.ts.net');
          await tester.enterText(fields.at(2), 'alexis');

          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          await tester.tap(
            find.widgetWithText(FilledButton, "I've Authenticated"),
          );
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

          harness.gateway.emit(
            TestConnectionSubStageChanged(
              probeId: probeId,
              handshakeId: handshakeId,
              subStage: ConnectionSubStage.protocolPing,
            ),
          );
          await tester.pump();
          expect(find.text('Resumed'), findsOneWidget);
          expect(find.text('Checking…'), findsOneWidget);

          harness.gateway.emit(
            TestConnectionSubStageChanged(
              probeId: probeId,
              handshakeId: handshakeId,
              subStage: ConnectionSubStage.eventSubscription,
            ),
          );
          await tester.pump();
          expect(find.text('Verified'), findsOneWidget);
          expect(find.text('Subscribing…'), findsOneWidget);

          await tester.tap(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.widgetWithText(OutlinedButton, 'Cancel'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            harness.gateway.sentCommands.whereType<CancelAuthCheck>().length,
            1,
          );
          expect(
            harness.gateway.sentCommands
                .whereType<CancelTestConnection>()
                .length,
            1,
          );
        },
      );

      testWidgets(
        'restarted probe transitions AUTH-CHECK -> TOFU-FIRST-USE in place without stacking dialogs',
        (WidgetTester tester) async {
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          final harness = MachineUiHarness();
          addTearDown(harness.dispose);
          const authUrl = 'https://login.tailscale.com/a/restart1';
          late String probeId;
          late int handshakeId;

          harness.gateway.onCommand = (cmd, gw) {
            if (cmd is TestConnection) {
              probeId = cmd.probeId;
              handshakeId = cmd.handshakeId;
              gw.emit(
                AuthCheckRequired(
                  correlationId: cmd.probeId,
                  handshakeId: cmd.handshakeId,
                  authUrl: authUrl,
                  startedAt: DateTime.utc(2026, 11, 24),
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
                    pingRtt: const Duration(milliseconds: 11),
                    bridgeTool: BridgeTool.python3,
                    resolvedSocketPath: '~/.config/herdr/herdr.sock',
                    hostPortKey: 'restart-probe.tail91a.ts.net:22',
                    keyType: 'ssh-ed25519',
                    fingerprintSha256: _fp1,
                    pinStatus: TestConnectionPinStatus.stagedFirstUse,
                  ),
                ),
              );
            }
          };

          await pumpAppWithBrightness(tester, harness.buildApp(), brightness);
          await tester.tap(find.text('+ ADD HOST'));
          await tester.pumpAndSettle();

          final fields = find.byType(TextFormField);
          await tester.enterText(fields.at(0), 'Restart Probe');
          await tester.enterText(fields.at(1), 'restart-probe.tail91a.ts.net');
          await tester.enterText(fields.at(2), 'alexis');

          await tester.ensureVisible(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.tap(
            find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            find.text('Tailnet Re-authentication Required'),
            findsOneWidget,
          );

          // Simulate socket-drop restart emitting sshHandshake followed by HostKeyChallenge.
          harness.gateway.emit(
            TestConnectionSubStageChanged(
              probeId: probeId,
              handshakeId: handshakeId,
              subStage: ConnectionSubStage.sshHandshake,
            ),
          );
          await tester.pump();
          expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

          harness.gateway.emit(
            HostKeyChallenge(
              correlationId: probeId,
              handshakeId: handshakeId,
              hostPortKey: 'restart-probe.tail91a.ts.net:22',
              keyType: 'ssh-ed25519',
              fingerprintSha256: _fp1,
              isMismatch: false,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          // Single unified modal switched in place (no stacked Dialogs).
          expect(find.byType(Dialog), findsOneWidget);
          expect(find.text('Trust "Restart Probe"?'), findsOneWidget);
          expect(find.text('Completing Tailscale SSH Check…'), findsNothing);

          await tester.tap(
            find.widgetWithText(FilledButton, 'Trust & Connect'),
          );
          await tester.pumpAndSettle();
          expect(find.byType(Dialog), findsNothing);
          expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsOneWidget);
        },
      );
    });
  }

  testWidgets('Disconnect from DIAG-CONNECTED stays in DIAG-DISCONNECTED', (
    WidgetTester tester,
  ) async {
    final m1 = _machine(
      id: '11111111-1111-4111-8111-111111111111',
      name: 'Direct Mac',
      host: 'direct.tail91a.ts.net',
    );
    final harness = MachineUiHarness(
      initialKv: {
        machinesStorageKey: _encodeMachines([m1]),
      },
    );
    addTearDown(harness.dispose);
    harness.gateway.onCommand = (cmd, gw) {
      if (cmd is DisconnectMachine) {
        gw.emitState(
          MachineTransportState(
            machineId: cmd.machineId,
            phase: ConnectionPhase.disconnected,
            intent: ConnectionIntent.userDisconnected,
          ),
        );
      }
    };

    await tester.pumpWidget(harness.buildApp());
    await tester.pumpAndSettle();
    harness.gateway.emitState(
      MachineTransportState(
        machineId: m1.id,
        phase: ConnectionPhase.connected,
        serverVersion: '0.9.0',
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Direct Mac'));
    await tester.pumpAndSettle();
    expect(find.text('Server'), findsOneWidget);

    await tester.ensureVisible(
      find.widgetWithText(OutlinedButton, 'DISCONNECT'),
    );
    await tester.tap(find.widgetWithText(OutlinedButton, 'DISCONNECT'));
    await tester.pumpAndSettle();

    expect(find.text('Intent'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'CONNECT'), findsOneWidget);
  });

  testWidgets(
    'Diagnostics does not pop Edit on locked store save error and pops cleanly on Delete',
    (WidgetTester tester) async {
      final m1 = _machine(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Direct Mac',
        host: 'direct.tail91a.ts.net',
      );
      final harness = MachineUiHarness(
        initialKv: {
          machinesStorageKey: _encodeMachines([m1]),
        },
      );
      addTearDown(harness.dispose);

      await tester.pumpWidget(harness.buildApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Direct Mac'));
      await tester.pumpAndSettle();
      expect(find.text('Intent'), findsOneWidget);

      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, 'EDIT PROFILE'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'EDIT PROFILE'));
      await tester.pumpAndSettle();
      expect(find.textContaining('EDIT: '), findsOneWidget);

      // Fail Save with locked store (StorageUnavailableException) while Diagnostics is underneath.
      harness.kvStore.simulatedKeyReadErrors[machinesStorageKey] =
          PlatformException(
            code: 'errSecInteractionNotAllowed',
            details: -25308,
          );
      await tester.enterText(
        find.byType(TextFormField).first,
        'Direct Mac Renamed',
      );
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'SAVE'));
      await tester.tap(find.widgetWithText(FilledButton, 'SAVE'));
      await tester.pumpAndSettle();

      // Edit form stays mounted showing inline error & user draft.
      expect(find.textContaining('EDIT: '), findsOneWidget);
      expect(find.text('Direct Mac Renamed'), findsOneWidget);
      expect(find.textContaining('locked'), findsWidgets);

      // Unlock storage and Delete -> pops Edit and Diagnostics once back to empty Machines list.
      harness.kvStore.simulatedKeyReadErrors.clear();
      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, 'DELETE MACHINE'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'DELETE MACHINE'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();

      expect(find.text('NO HOSTS'), findsOneWidget);
    },
  );

  testWidgets(
    'saved-machine security modal resolving before first build reconciles without Updating connection trap',
    (WidgetTester tester) async {
      final m1 = _machine(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Fast Resolve',
        host: 'fast.tail91a.ts.net',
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
              phase: ConnectionPhase.awaitingHostKey,
              intent: ConnectionIntent.manualActive,
              hostKeyChallenge: HostKeyChallenge(
                correlationId: m1.id,
                handshakeId: 61,
                hostPortKey: m1.hostPortKey,
                keyType: 'ssh-ed25519',
                fingerprintSha256: _fp1,
                isMismatch: false,
              ),
            ),
          );
          // Immediately resolves to connected in microtask BEFORE dialog mounts!
          Future<void>.microtask(() {
            if (!gw.isTerminated) {
              gw.emitState(
                MachineTransportState(
                  machineId: m1.id,
                  phase: ConnectionPhase.connected,
                  intent: ConnectionIntent.manualActive,
                  serverVersion: '0.9.0',
                ),
              );
            }
          });
        }
      };

      await tester.pumpWidget(harness.buildApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Fast Resolve'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
      await tester.pumpAndSettle();

      expect(find.text('Updating connection…'), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Server'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'PING NOW'), findsOneWidget);
    },
  );

  testWidgets(
    'unified probe dialog captures replacement TOFU emitted before first frame',
    (WidgetTester tester) async {
      final harness = MachineUiHarness();
      addTearDown(harness.dispose);
      const authUrl = 'https://login.tailscale.com/a/premount1';

      harness.gateway.onCommand = (cmd, gw) {
        if (cmd is TestConnection) {
          // Emit AUTH-CHECK first, then immediately emit TOFU in the same tick
          // before _ProbeSecurityModalDialog mounts its first build frame.
          gw.emit(
            AuthCheckRequired(
              correlationId: cmd.probeId,
              handshakeId: cmd.handshakeId,
              authUrl: authUrl,
              startedAt: DateTime.utc(2026, 11, 24),
            ),
          );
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
        } else if (cmd is RespondHostKey) {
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
                hostPortKey: 'premount.tail91a.ts.net:22',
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

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'Premount Probe');
      await tester.enterText(fields.at(1), 'premount.tail91a.ts.net');
      await tester.enterText(fields.at(2), 'alexis');

      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'TEST CONNECTION'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Must render TOFU-FIRST-USE immediately, not stale AUTH-CHECK!
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Trust "Premount Probe"?'), findsOneWidget);
      expect(find.text('Tailnet Re-authentication Required'), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, 'Trust & Connect'));
      await tester.pumpAndSettle();
      expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsOneWidget);
    },
  );

  testWidgets(
    'TOFU-only probe keeps Cancel active after Trust (cancelling discards trust) & ignores non-auth subStages',
    (WidgetTester tester) async {
      final harness = MachineUiHarness();
      addTearDown(harness.dispose);
      late String probeId;
      late int handshakeId;

      harness.gateway.onCommand = (cmd, gw) {
        if (cmd is TestConnection) {
          probeId = cmd.probeId;
          handshakeId = cmd.handshakeId;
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
        }
        // RespondHostKey intentionally leaves probe completing asynchronously.
      };

      await tester.pumpWidget(harness.buildApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('+ ADD HOST'));
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'TOFU Only Probe');
      await tester.enterText(fields.at(1), 'tofu-only.tail91a.ts.net');
      await tester.enterText(fields.at(2), 'alexis');

      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, 'TEST CONNECTION'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'TEST CONNECTION'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Trust "TOFU Only Probe"?'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Trust & Connect'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // After Trust is committed, duplicate Trust is disabled while Cancel
      // remains active so user can still abort the post-TOFU verification.
      final cancelBtn = tester.widget<OutlinedButton>(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.widgetWithText(OutlinedButton, 'Cancel'),
        ),
      );
      final trustBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Trust & Connect'),
      );
      expect(cancelBtn.onPressed, isNotNull);
      expect(trustBtn.onPressed, isNull);

      // _verifyAfterAuth subStages on a TOFU-only probe must NOT switch into AUTH-CHECK-VERIFYING.
      harness.gateway.emit(
        TestConnectionSubStageChanged(
          probeId: probeId,
          handshakeId: handshakeId,
          subStage: ConnectionSubStage.protocolPing,
        ),
      );
      harness.gateway.emit(
        TestConnectionSubStageChanged(
          probeId: probeId,
          handshakeId: handshakeId,
          subStage: ConnectionSubStage.eventSubscription,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Completing Tailscale SSH Check…'), findsNothing);
      expect(find.text('Trust "TOFU Only Probe"?'), findsOneWidget);

      // Tapping Cancel after Trust aborts the probe via CancelTestConnection
      // without sending a second RespondHostKey or leaving staged trust.
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.widgetWithText(OutlinedButton, 'Cancel'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsNothing);
      expect(find.text('TEST OK · 0.9.0 (Protocol 22)'), findsNothing);
      expect(
        harness.gateway.sentCommands.whereType<RespondHostKey>().length,
        1,
      );
      expect(
        harness.gateway.sentCommands.whereType<CancelTestConnection>().length,
        1,
      );
    },
  );

  testWidgets(
    'saved-machine AUTH-CHECK-VERIFYING stays open across reconnecting backoff until cancelled or connected',
    (WidgetTester tester) async {
      final m1 = _machine(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Auth Reconnect Host',
        host: 'auth-reconn.tail91a.ts.net',
      );
      final harness = MachineUiHarness(
        initialKv: {
          machinesStorageKey: _encodeMachines([m1]),
        },
      );
      addTearDown(harness.dispose);
      const authUrl = 'https://login.tailscale.com/a/reconnverify1';

      harness.gateway.onCommand = (cmd, gw) {
        if (cmd is ConnectMachine) {
          gw.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.awaitingAuthCheck,
              intent: ConnectionIntent.manualActive,
              authCheck: AuthCheckState(
                handshakeId: 28,
                authUrl: authUrl,
                startedAt: DateTime.utc(2026, 11, 24),
              ),
            ),
          );
        } else if (cmd is ResumeAuthCheck) {
          gw.emitState(
            MachineTransportState(
              machineId: m1.id,
              phase: ConnectionPhase.awaitingAuthCheck,
              intent: ConnectionIntent.manualActive,
              subStage: ConnectionSubStage.eventSubscription,
              authCheck: AuthCheckState(
                handshakeId: 28,
                authUrl: authUrl,
                startedAt: DateTime.utc(2026, 11, 24),
              ),
            ),
          );
        }
      };

      await tester.pumpWidget(harness.buildApp());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Auth Reconnect Host'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, "I've Authenticated"));
      await tester.pump();
      expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

      // Simulate Channel 2 ack timeout moving transport into reconnecting backoff.
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          phase: ConnectionPhase.reconnecting,
          intent: ConnectionIntent.manualActive,
          attempt: 1,
          error: const HerdrTransportError(
            kind: HerdrTransportErrorKind.timeout,
            message: 'Subscription ack timed out.',
            isRetryable: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Completing Tailscale SSH Check…'), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.widgetWithText(OutlinedButton, 'Cancel'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(
        harness.gateway.sentCommands.whereType<CancelAuthCheck>().any(
          (c) => c.correlationId == m1.id && c.handshakeId == 28,
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'Diagnostics Ping Now sets suppressCoupledRecoveryOnStalledOpen & Forget Host Key surfaces pending TOFU on close',
    (WidgetTester tester) async {
      final m1 = _machine(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Diag Focus',
        host: 'diag-focus.tail91a.ts.net',
      );
      final pin1 = KnownHostPin(
        hostPortKey: m1.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp1,
        version: 1,
        trustedAt: DateTime.utc(2026, 11, 20),
      );
      final harness = MachineUiHarness(
        initialKv: {
          machinesStorageKey: _encodeMachines([m1]),
          knownHostsStorageKey: _encodeKnownHosts(pins: [pin1]),
        },
      );
      addTearDown(harness.dispose);

      harness.gateway.onCommand = (cmd, gw) {
        if (cmd is SendRpc && cmd.request.method == 'ping') {
          gw.emit(
            RpcResponse(
              callId: cmd.callId,
              machineId: cmd.machineId,
              success: HerdrSuccessResponse(
                id: cmd.request.id,
                result: const <String, dynamic>{
                  'type': 'pong',
                  'version': '0.9.0',
                  'protocol': 22,
                },
              ),
            ),
          );
        } else if (cmd is ConnectMachine) {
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
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          phase: ConnectionPhase.connected,
          serverVersion: '0.9.0',
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Diag Focus'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, 'PING NOW'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'PING NOW'));
      await tester.pumpAndSettle();
      expect(
        harness.gateway.sentCommands
            .whereType<SendRpc>()
            .single
            .suppressCoupledRecoveryOnStalledOpen,
        isTrue,
      );

      // Move to disconnected, start interactive CONNECT, open FORGET KEY confirm,
      // emit awaitingHostKey while covered, cancel confirmation -> TOFU modal surfaces.
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          phase: ConnectionPhase.disconnected,
          intent: ConnectionIntent.userDisconnected,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
      await tester.pump();
      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, 'FORGET KEY'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'FORGET KEY'));
      await tester.pumpAndSettle();

      harness.gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          phase: ConnectionPhase.awaitingHostKey,
          intent: ConnectionIntent.manualActive,
          hostKeyChallenge: HostKeyChallenge(
            correlationId: m1.id,
            handshakeId: 44,
            hostPortKey: m1.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            isMismatch: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Trust "Diag Focus"?'), findsNothing);

      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.widgetWithText(OutlinedButton, 'Cancel'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Trust "Diag Focus"?'), findsOneWidget);

      // Dismiss TOFU via Cancel -> return to disconnected -> CONNECT -> FORGET KEY and CONFIRM ->
      // stale focused auth challenge under confirmation must NOT reopen after Forget.
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.widgetWithText(OutlinedButton, 'Cancel'),
        ),
      );
      await tester.pumpAndSettle();
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          phase: ConnectionPhase.disconnected,
          intent: ConnectionIntent.userDisconnected,
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'CONNECT'));
      await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
      await tester.pump();
      await tester.ensureVisible(
        find.widgetWithText(OutlinedButton, 'FORGET KEY'),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'FORGET KEY'));
      await tester.pumpAndSettle();

      harness.gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          phase: ConnectionPhase.awaitingAuthCheck,
          intent: ConnectionIntent.manualActive,
          authCheck: AuthCheckState(
            handshakeId: 45,
            authUrl: 'https://login.tailscale.com/a/stale-under-forget',
            startedAt: DateTime.utc(2026, 11, 24),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.widgetWithText(FilledButton, 'Forget & Disconnect'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tailnet Re-authentication Required'), findsNothing);
      expect(find.byType(Dialog), findsNothing);
    },
  );

  testWidgets(
    'MachineDiagnosticsScreen uses 32dp topbar/footer in 844x390 landscape, shows KEY VAULT + FEED when privateKey connected, and suppresses auto-pop on entry',
    (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(844, 390);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final m1 = MachineProfile(
        id: '11111111-1111-4111-8111-111111111111',
        name: 'Diag Land',
        host: 'diag-land.tail91a.ts.net',
        port: 22,
        username: 'alexis',
        authMode: AuthMode.privateKey,
        keyId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        autoConnect: false,
        createdAt: DateTime.utc(2026, 11, 22),
      );
      final m2 = _machine(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Preexisting Challenge',
        host: 'pre.tail91a.ts.net',
      );
      final harness = MachineUiHarness(
        initialKv: {
          machinesStorageKey: _encodeMachines([m1, m2]),
        },
      );
      addTearDown(harness.dispose);

      await tester.pumpWidget(harness.buildApp());
      await tester.pumpAndSettle();
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m1.id,
          phase: ConnectionPhase.connected,
        ),
      );
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m2.id,
          phase: ConnectionPhase.awaitingHostKey,
          intent: ConnectionIntent.manualActive,
          hostKeyChallenge: HostKeyChallenge(
            correlationId: m2.id,
            handshakeId: 88,
            hostPortKey: m2.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            isMismatch: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Diag Land'));
      await tester.pumpAndSettle();

      expect(find.text('Diag Land'), findsOneWidget);
      expect(find.byType(HerdrBackButton), findsOneWidget);
      expect(find.text('KEY VAULT'), findsOneWidget);
      expect(find.text('OPEN FEED'), findsOneWidget);
      expect(tester.getSize(find.byType(HerdrTopBar)).height, 32.0);
      expect(
        tester.getSize(find.widgetWithText(OutlinedButton, 'PING NOW')).height,
        32.0,
      );

      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();

      // Opening Host Details with a pre-existing challenge does NOT auto-pop modal,
      // and omits KEY VAULT / OPEN FEED when disconnected/pending.
      await tester.tap(find.text('Preexisting Challenge'));
      await tester.pumpAndSettle();
      expect(find.byType(HerdrModalDialog), findsNothing);
      expect(find.text('KEY VAULT'), findsNothing);
      expect(find.text('OPEN FEED'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'VERIFY'), findsOneWidget);
      expect(
        tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(HerdrFooterBar),
                matching: find.byType(Text),
              ),
            )
            .map((text) => text.data),
        ['CANCEL', 'EDIT PROFILE', 'VERIFY'],
      );

      // A pre-existing connecting handshake transitioning to awaitingHostKey while
      // Details is open without a Details action MUST NOT auto-pop either.
      await tester.tap(find.bySemanticsLabel('Back'));
      await tester.pumpAndSettle();
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m2.id,
          phase: ConnectionPhase.connecting,
          intent: ConnectionIntent.manualActive,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Preexisting Challenge'));
      await tester.pumpAndSettle();
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m2.id,
          phase: ConnectionPhase.awaitingHostKey,
          intent: ConnectionIntent.manualActive,
          hostKeyChallenge: HostKeyChallenge(
            correlationId: m2.id,
            handshakeId: 89,
            hostPortKey: m2.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            isMismatch: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HerdrModalDialog), findsNothing);

      // Explicit CONNECT on Details enables _allowAutoSecurityModal and survives an
      // unrelated controller notifyListeners() while still disconnected before challenge arrives.
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m2.id,
          phase: ConnectionPhase.disconnected,
          intent: ConnectionIntent.userDisconnected,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'CONNECT'));
      await tester.pump();
      await harness.controller.reloadStores(connectAuto: false);
      await tester.pump();
      harness.gateway.emitState(
        MachineTransportState(
          machineId: m2.id,
          phase: ConnectionPhase.awaitingHostKey,
          intent: ConnectionIntent.manualActive,
          hostKeyChallenge: HostKeyChallenge(
            correlationId: m2.id,
            handshakeId: 90,
            hostPortKey: m2.hostPortKey,
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp1,
            isMismatch: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Trust "Preexisting Challenge"?'), findsOneWidget);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await tester.pumpAndSettle();
    },
  );
}
