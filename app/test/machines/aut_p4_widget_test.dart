import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/machines.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/protocol/protocol.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';
import 'package:material_ui/material_ui.dart';

import 'test_harness.dart';

const _rememberPassword = 'Remember password in Keychain/Keystore';
const _rememberPassphrase = 'Remember passphrase in Keychain/Keystore';
const _password = 'test password';
const _passphrase = 'test passphrase';
const _hostLabel = 'Tailscale Host';
const _passwordWillClear = 'Will be cleared on Save — prompts on connect';

Finder _field(String label) => find.descendant(
  of: find.widgetWithText(HerdrTextField, label),
  matching: find.byType(EditableText),
);

Finder _passwordRequiredMarker() => find.descendant(
  of: find.widgetWithText(HerdrTextField, 'SSH Password'),
  matching: find.text(' *'),
);

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label).hitTestable();
  if (target.evaluate().isEmpty) {
    await tester.ensureVisible(find.text(label));
    await tester.pump();
  }
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// Taps the back chevron of the visible screen (no label: `NAV.md` §4.0).
Future<void> _back(WidgetTester tester) async {
  await tester.tap(find.byType(HerdrBackButton).last);
  await tester.pumpAndSettle();
}

Future<void> _enter(WidgetTester tester, String label, String value) async {
  final field = _field(label);
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

HerdrSwitch _switch(WidgetTester tester, String title) =>
    tester.widget<HerdrSwitch>(find.widgetWithText(HerdrSwitch, title));

MachineProfile _profile({bool remember = false, String? keyId}) =>
    MachineProfile.validated(
      name: keyId == null ? 'Password host' : 'Key host',
      host: '192.168.1.8',
      port: 2222,
      username: 'operator',
      authMode: keyId == null ? AuthMode.password : AuthMode.privateKey,
      keyId: keyId,
      rememberPassword: keyId != null || remember,
      autoConnect: false,
    );

void _credential(MachineUiHarness harness, CredentialChallenge challenge) {
  harness.gateway.emitState(
    MachineTransportState(
      machineId: challenge.correlationId,
      phase: ConnectionPhase.awaitingCredential,
      credentialChallenge: challenge,
    ),
  );
  harness.gateway.emit(challenge);
}

Future<void> _completeProbe(
  WidgetTester tester,
  MachineUiHarness harness,
  TestConnection probe,
  ParsedSshKey key, {
  String? stagedPassword,
  bool? stagedRememberPassword,
}) async {
  harness.gateway.emit(
    TestConnectionCompleted(
      probeId: probe.probeId,
      handshakeId: probe.handshakeId,
      result: TestConnectionResult(
        probeId: probe.probeId,
        handshakeId: probe.handshakeId,
        serverVersion: 'test',
        protocolVersion: 22,
        capabilities: null,
        pingRtt: const Duration(milliseconds: 12),
        bridgeTool: BridgeTool.python3,
        resolvedSocketPath: '/tmp/herdr.sock',
        hostPortKey: probe.profile.hostPortKey,
        keyType: 'ssh-ed25519',
        fingerprintSha256: key.fingerprintSha256,
        pinStatus: TestConnectionPinStatus.stagedFirstUse,
        stagedPassword: stagedPassword,
        stagedRememberPassword: stagedRememberPassword,
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('TEST OK · test (Protocol 22)'), findsOneWidget);
}

void main() {
  late ParsedSshKey key;
  setUpAll(() async {
    key = await const SshKeyCryptoService().generateEd25519(
      passphrase: _passphrase,
    );
  });

  for (final brightness in Brightness.values) {
    for (final size in const [
      Size(390, 780),
      Size(768, 1024),
      Size(844, 390),
    ]) {
      group('${brightness.name} $size', () {
        late MachineUiHarness harness;

        void matrixTest(String description, WidgetTesterCallback body) {
          testWidgets(description, (tester) async {
            harness = MachineUiHarness();
            addTearDown(harness.dispose);
            await body(tester);
          });
        }

        Future<void> start(
          WidgetTester tester, [
          String? route = '/hosts/manage',
        ]) async {
          await tester.binding.setSurfaceSize(size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          await pumpAppWithBrightness(
            tester,
            harness.buildApp(initialRoute: route),
            brightness,
          );
        }

        Future<SshKeyEntry> saveKey() async {
          final entry = SshKeyEntry(
            id: MachineProfile.generateUuidV4(),
            name: 'Encrypted test key',
            keyType: key.keyType,
            fingerprintSha256: key.fingerprintSha256,
            publicKeyAuthorized: key.publicKeyAuthorized,
            isEncrypted: true,
            hasStoredPassphrase: false,
            origin: SshKeyOrigin.generatedEd25519,
            createdAt: DateTime.utc(2026, 12, 1),
          );
          await SecureKeyRepository(
            store: harness.kvStore,
          ).save(SshKeyRecord(entry: entry, privateKeyPem: key.privateKeyPem));
          return entry;
        }

        matrixTest(
          'form modes, custom port, key selector and auth probe error',
          (tester) async {
            await start(tester, '/hosts/new');
            expect(find.text('FIXED'), findsNothing);
            expect(find.text('Port'), findsNothing);
            await _enter(tester, _hostLabel, '192.168.1.8');
            expect(find.text(tailscaleHostWarningHint), findsOneWidget);
            await _tap(tester, 'KEY');
            expect(find.text(tailscaleHostWarningHint), findsNothing);
            await _tap(tester, 'Select a saved key');
            expect(find.text('No saved SSH keys.'), findsOneWidget);
            await _tap(tester, 'CANCEL');
            await _tap(tester, 'MANAGE KEYS');
            expect(find.text('SSH KEYS (0)'), findsOneWidget);
            await _back(tester);

            final controller = tester
                .widget<MachineFormScreen>(find.byType(MachineFormScreen))
                .controller;
            harness.kvStore.simulatedKeyReadErrors[keysStorageKey] =
                PlatformException(code: 'locked');
            await controller.reloadStores(connectAuto: false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            await _tap(tester, 'Select a saved key');
            expect(find.text('Keychain / Keystore is locked.'), findsOneWidget);
            await _tap(tester, 'CANCEL');
            harness.kvStore.simulatedKeyReadErrors.clear();
            final entry = await saveKey();
            await controller.reloadStores(connectAuto: false);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            await _tap(tester, 'Select a saved key');
            await _tap(tester, entry.name);
            await _enter(tester, 'Display Name', 'Test host');
            await _enter(tester, 'SSH Username', 'operator');
            await _enter(tester, 'Port', '0');
            await _tap(tester, 'TEST CONNECTION');
            expect(
              find.text('Port must be between 1 and 65535.'),
              findsOneWidget,
            );
            await _enter(tester, 'Port', '2222');
            await _tap(tester, 'TEST CONNECTION');
            final probe = harness.gateway.sentCommands
                .whereType<TestConnection>()
                .single;
            expect(probe.profile.port, 2222);
            expect(probe.profile.keyId, entry.id);
            expect(probe.request.isEditing, isFalse);
            expect(probe.request.overrideKeyPassphrase, isNull);
            harness.gateway.emit(
              TestConnectionCompleted(
                probeId: probe.probeId,
                handshakeId: probe.handshakeId,
                error: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.authDenied,
                  message: 'Public key rejected by server.',
                  isRetryable: false,
                ),
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(
              find.text('SSH authentication denied (authDenied)'),
              findsOneWidget,
            );
            expect(find.text('RETRY TEST'), findsOneWidget);
            expect(find.textContaining('tailscale status'), findsNothing);
            await _tap(tester, 'RETRY TEST');
            await _enter(tester, 'SSH Username', 'another-user');
            expect(
              harness.gateway.sentCommands.whereType<CancelTestConnection>(),
              hasLength(1),
            );
            expect(find.text('TEST CONNECTION'), findsOneWidget);
            await _tap(tester, 'TEST CONNECTION');
            final failingProbe = harness.gateway.sentCommands
                .whereType<TestConnection>()
                .last;
            harness.gateway.emit(
              TestConnectionCompleted(
                probeId: failingProbe.probeId,
                handshakeId: failingProbe.handshakeId,
                error: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.authDenied,
                  message: 'Public key rejected by server.',
                  isRetryable: false,
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('RETRY TEST'), findsOneWidget);
            await _tap(tester, 'TAILSCALE');
            expect(find.text('RETRY TEST'), findsNothing);
            await _tap(tester, 'TEST CONNECTION');
            final tailscaleProbe = harness.gateway.sentCommands
                .whereType<TestConnection>()
                .last;
            expect(tailscaleProbe.profile.authMode, AuthMode.tailscaleSsh);
            expect(tailscaleProbe.profile.port, 22);
            await _completeProbe(tester, harness, tailscaleProbe, key);

            await _tap(tester, 'KEY');
            expect(find.text('TEST OK · test (Protocol 22)'), findsNothing);
            await _tap(tester, 'TEST CONNECTION');
            final keyProbe = harness.gateway.sentCommands
                .whereType<TestConnection>()
                .last;
            expect(keyProbe.profile.authMode, AuthMode.privateKey);
            expect(keyProbe.profile.keyId, entry.id);
            await _completeProbe(tester, harness, keyProbe, key);
          },
        );

        matrixTest('new host can save an unmarked, blank SSH password', (
          tester,
        ) async {
          await start(tester);
          await _tap(tester, '+ ADD HOST');
          await _tap(tester, 'PASSWORD');
          expect(_field('SSH Password'), findsOneWidget);
          expect(_passwordRequiredMarker(), findsNothing);
          expect(_switch(tester, _rememberPassword).value, isTrue);

          await _enter(tester, 'Display Name', 'Password host');
          await _enter(tester, 'Host / IP', '192.168.1.8');
          await _enter(tester, 'SSH Username', 'operator');
          await _tap(tester, 'AUTO-CONNECT ON LAUNCH');
          await _tap(tester, 'SAVE');

          final host = (await harness.machineRepo.load()).machines.single;
          expect(host.authMode, AuthMode.password);
          expect(host.rememberPassword, isTrue);
          final repository = SecureCredentialRepository(store: harness.kvStore);
          expect((await repository.getPassword(host.id)).password, isNull);
        });

        matrixTest(
          'password probe stages secrets and applies the final Remember choice',
          (tester) async {
            await start(tester, '/hosts/new');
            await _tap(tester, 'PASSWORD');
            await _enter(tester, 'Display Name', 'Probe host');
            await _enter(tester, 'Host / IP', '192.168.1.8');
            await _enter(tester, 'SSH Username', 'operator');
            await _enter(tester, 'Port', '2222');
            expect(_switch(tester, _rememberPassword).value, isTrue);
            expect(
              tester.widget<EditableText>(_field('SSH Password')).obscureText,
              isTrue,
            );
            await _tap(tester, 'TEST CONNECTION');
            final probe = harness.gateway.sentCommands
                .whereType<TestConnection>()
                .single;
            expect(probe.request.overridePassword, isNull);
            expect(probe.profile.rememberPassword, isTrue);
            harness.gateway.emit(
              CredentialChallenge(
                correlationId: probe.probeId,
                handshakeId: probe.handshakeId,
                requestId: 1,
                kind: CredentialKind.password,
                allowRemember: true,
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.text('SSH PASSWORD REQUIRED'), findsOneWidget);
            expect(
              tester
                  .widget<HerdrModalDialog>(find.byType(HerdrModalDialog))
                  .dismissible,
              isFalse,
            );
            await tester.binding.handlePopRoute();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.text('SSH PASSWORD REQUIRED'), findsOneWidget);
            await _enter(tester, 'Password', _password);
            await _tap(tester, 'SHOW');
            expect(
              tester.widget<EditableText>(_field('Password')).obscureText,
              isFalse,
            );
            await _tap(tester, 'HIDE');
            await _tap(tester, 'CONNECT');
            final response = harness.gateway.sentCommands
                .whereType<RespondCredential>()
                .single;
            expect(response.secret, _password);
            expect(response.remember, isFalse);

            await _completeProbe(
              tester,
              harness,
              probe,
              key,
              stagedPassword: _password,
              stagedRememberPassword: false,
            );
            expect(_switch(tester, _rememberPassword).value, isFalse);
            final repository = SecureCredentialRepository(
              store: harness.kvStore,
            );
            expect(
              (await repository.getPassword(probe.profile.id)).password,
              isNull,
            );
            expect((await harness.knownHostRepo.load()).pins, isEmpty);
            await _tap(tester, _rememberPassword);
            expect(_switch(tester, _rememberPassword).value, isTrue);
            expect(find.text('TEST OK · test (Protocol 22)'), findsOneWidget);
            await _tap(tester, 'SAVE & CONNECT');
            expect(
              (await repository.getPassword(probe.profile.id)).password,
              _password,
            );
            expect((await harness.knownHostRepo.load()).pins, hasLength(1));
          },
        );

        matrixTest(
          'password edit hides saved secrets, stages change and clears explicitly',
          (tester) async {
            final host = _profile(remember: true);
            final repository = SecureCredentialRepository(
              store: harness.kvStore,
            );
            await harness.machineRepo.save(host);
            await repository.setPassword(host.id, _password);
            await start(tester);
            await _tap(tester, host.name);
            await _tap(tester, 'EDIT PROFILE');
            expect(find.text('Saved in Keychain/Keystore'), findsOneWidget);
            expect(_field('SSH Password'), findsNothing);
            expect(find.text(_password), findsNothing);
            final passwordActions = find.descendant(
              of: find.widgetWithText(Wrap, 'CLEAR'),
              matching: find.byType(Text),
            );
            expect(
              tester.widgetList<Text>(passwordActions).map((text) => text.data),
              ['CLEAR', 'CHANGE PASSWORD'],
            );
            await _tap(tester, 'CHANGE PASSWORD');
            expect(_passwordRequiredMarker(), findsOneWidget);
            expect(
              tester.widgetList<Text>(passwordActions).map((text) => text.data),
              ['CLEAR', 'CANCEL CHANGE'],
            );
            await _tap(tester, 'SAVE');
            expect(
              find.text('Enter a new password or cancel password change.'),
              findsOneWidget,
            );
            await _enter(tester, 'SSH Password', 'replacement');
            await _tap(tester, 'CANCEL CHANGE');
            expect(_field('SSH Password'), findsNothing);
            expect(find.text('Saved in Keychain/Keystore'), findsOneWidget);
            await _tap(tester, 'CHANGE PASSWORD');
            expect(
              tester
                  .widget<EditableText>(_field('SSH Password'))
                  .controller
                  .text,
              isEmpty,
            );
            await _enter(tester, 'SSH Password', 'replacement');
            await _tap(tester, 'TEST CONNECTION');
            final probe = harness.gateway.sentCommands
                .whereType<TestConnection>()
                .single;
            expect(probe.request.isEditing, isTrue);
            expect(probe.request.suppressStoredAndCachedPassword, isTrue);
            expect(probe.request.overridePassword, 'replacement');
            expect((await repository.getPassword(host.id)).password, _password);
            await _tap(tester, 'CLEAR');
            expect(
              harness.gateway.sentCommands.whereType<CancelTestConnection>(),
              hasLength(1),
            );
            expect(_switch(tester, _rememberPassword).value, isFalse);
            expect(find.text('Cleared — prompts on connect'), findsOneWidget);
            expect(_field('SSH Password'), findsNothing);
            await _tap(tester, 'CHANGE PASSWORD');
            expect(_passwordRequiredMarker(), findsOneWidget);
            await _tap(tester, 'CANCEL CHANGE');
            expect(_field('SSH Password'), findsNothing);
            await _tap(tester, 'TEST CONNECTION');
            final clearedProbe = harness.gateway.sentCommands
                .whereType<TestConnection>()
                .last;
            expect(
              clearedProbe.request.suppressStoredAndCachedPassword,
              isTrue,
            );
            expect(clearedProbe.request.overridePassword, isNull);
            await _completeProbe(
              tester,
              harness,
              clearedProbe,
              key,
              stagedPassword: _password,
              stagedRememberPassword: false,
            );
            expect(find.text(_passwordWillClear), findsOneWidget);
            expect(find.text('Saved in Keychain/Keystore'), findsNothing);
            expect((await repository.getPassword(host.id)).password, _password);
            await _tap(tester, 'SAVE');
            expect((await repository.getPassword(host.id)).password, isNull);
            await _tap(tester, 'EDIT PROFILE');
            expect(_field('SSH Password'), findsOneWidget);
            expect(_passwordRequiredMarker(), findsNothing);
            expect(find.text('CHANGE PASSWORD'), findsNothing);
          },
        );

        matrixTest('canceling a replacement keeps the pending password clear', (
          tester,
        ) async {
          final host = _profile(remember: true);
          final repository = SecureCredentialRepository(store: harness.kvStore);
          await harness.machineRepo.save(host);
          await repository.setPassword(host.id, _password);
          await start(tester);
          await _tap(tester, host.name);
          await _tap(tester, 'EDIT PROFILE');
          await _tap(tester, 'CLEAR');
          await _tap(tester, _rememberPassword);
          expect(_switch(tester, _rememberPassword).value, isTrue);
          await _tap(tester, 'CHANGE PASSWORD');
          await _enter(tester, 'SSH Password', 'temp');
          expect(find.text('Will be replaced on Save'), findsOneWidget);
          await _tap(tester, 'CANCEL CHANGE');
          expect(_field('SSH Password'), findsNothing);
          expect(find.text('Cleared — prompts on connect'), findsOneWidget);
          expect((await repository.getPassword(host.id)).password, _password);
          await _tap(tester, 'SAVE');
          expect((await repository.getPassword(host.id)).password, isNull);
          expect(
            (await harness.machineRepo.load()).machines.single.rememberPassword,
            isTrue,
          );
        });

        matrixTest('canceling a tested replacement keeps the password clear', (
          tester,
        ) async {
          final host = _profile(remember: true);
          final repository = SecureCredentialRepository(store: harness.kvStore);
          await harness.machineRepo.save(host);
          await repository.setPassword(host.id, _password);
          await start(tester);
          await _tap(tester, host.name);
          await _tap(tester, 'EDIT PROFILE');
          await _tap(tester, 'CLEAR');
          await _tap(tester, _rememberPassword);
          await _tap(tester, 'CHANGE PASSWORD');
          await _enter(tester, 'SSH Password', 'temp');
          await _tap(tester, 'TEST CONNECTION');
          final probe = harness.gateway.sentCommands
              .whereType<TestConnection>()
              .single;
          expect(probe.request.suppressStoredAndCachedPassword, isTrue);
          expect(probe.request.overridePassword, 'temp');
          expect(probe.profile.rememberPassword, isTrue);
          await _completeProbe(
            tester,
            harness,
            probe,
            key,
            stagedPassword: 'temp',
            stagedRememberPassword: true,
          );
          expect(find.text('Will be replaced on Save'), findsOneWidget);
          await _tap(tester, 'CANCEL CHANGE');
          expect(find.text('TEST OK · test (Protocol 22)'), findsNothing);
          expect(find.text('Cleared — prompts on connect'), findsOneWidget);
          await _tap(tester, 'SAVE');
          expect((await repository.getPassword(host.id)).password, isNull);
        });

        matrixTest(
          'editing the session after a password probe keeps the clear',
          (tester) async {
            final host = _profile(remember: true);
            final repository = SecureCredentialRepository(
              store: harness.kvStore,
            );
            await harness.machineRepo.save(host);
            await repository.setPassword(host.id, _password);
            await start(tester);
            await _tap(tester, host.name);
            await _tap(tester, 'EDIT PROFILE');
            await _tap(tester, 'CLEAR');
            await _tap(tester, _rememberPassword);
            await _tap(tester, 'TEST CONNECTION');
            final probe = harness.gateway.sentCommands
                .whereType<TestConnection>()
                .single;
            expect(probe.request.suppressStoredAndCachedPassword, isTrue);
            expect(probe.request.overridePassword, isNull);
            harness.gateway.emit(
              CredentialChallenge(
                correlationId: probe.probeId,
                handshakeId: probe.handshakeId,
                requestId: 1,
                kind: CredentialKind.password,
                allowRemember: true,
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.text('SSH PASSWORD REQUIRED'), findsOneWidget);
            await _enter(tester, 'Password', 'temp');
            await _tap(tester, _rememberPassword);
            await _tap(tester, 'CONNECT');
            final response = harness.gateway.sentCommands
                .whereType<RespondCredential>()
                .single;
            expect(response.secret, 'temp');
            expect(response.remember, isTrue);
            await _completeProbe(
              tester,
              harness,
              probe,
              key,
              stagedPassword: response.secret,
              stagedRememberPassword: response.remember,
            );
            expect(find.text('Will be replaced on Save'), findsOneWidget);
            await _enter(tester, 'Herdr Session (Optional)', 'new-session');
            expect(find.text('TEST OK · test (Protocol 22)'), findsNothing);
            expect(find.text('Cleared — prompts on connect'), findsOneWidget);
            await _tap(tester, 'SAVE');
            expect((await repository.getPassword(host.id)).password, isNull);
          },
        );

        matrixTest('saved password badge follows endpoint and Remember edits', (
          tester,
        ) async {
          final host = _profile(remember: true);
          final repository = SecureCredentialRepository(store: harness.kvStore);
          await harness.machineRepo.save(host);
          await repository.setPassword(host.id, _password);
          await start(tester);
          await _tap(tester, host.name);
          await _tap(tester, 'EDIT PROFILE');
          await _tap(tester, _rememberPassword);
          expect(find.text(_passwordWillClear), findsOneWidget);
          expect(find.text('Saved in Keychain/Keystore'), findsNothing);
          await _tap(tester, _rememberPassword);
          expect(find.text('Saved in Keychain/Keystore'), findsOneWidget);
          await _enter(tester, 'Host / IP', '192.168.1.9');
          expect(find.text(_passwordWillClear), findsOneWidget);
          await _enter(tester, 'Host / IP', host.host);
          await _enter(tester, 'SSH Username', 'different-user');
          expect(find.text(_passwordWillClear), findsOneWidget);
          await _enter(tester, 'SSH Username', host.username);
          await _enter(tester, 'Port', '2223');
          expect(find.text(_passwordWillClear), findsOneWidget);
          expect(find.text('Saved in Keychain/Keystore'), findsNothing);
          expect(find.text('CHANGE PASSWORD'), findsOneWidget);
          expect((await repository.getPassword(host.id)).password, _password);
          await _tap(tester, 'SAVE');
          expect((await repository.getPassword(host.id)).password, isNull);
        });

        matrixTest(
          'corrupt passwords gate startup and saves, but allow session credentials',
          (tester) async {
            final host = _profile(remember: true);
            await harness.machineRepo.save(host);
            harness.kvStore.setRawValue(credentialsStorageKey, '{');
            await start(tester, null);
            expect(find.byType(MachinesScreen), findsOneWidget);
            expect(
              find.text('SAVED PASSWORDS CORRUPTED (FAIL-CLOSED)'),
              findsOneWidget,
            );
            harness.gateway.emitState(
              MachineTransportState(
                machineId: host.id,
                phase: ConnectionPhase.error,
                error: const HerdrTransportError(
                  kind: HerdrTransportErrorKind.authDenied,
                  message: 'SSH password rejected.',
                  isRetryable: false,
                ),
              ),
            );
            await tester.pumpAndSettle();
            await _tap(tester, host.name);
            expect(
              tester
                  .widget<FilledButton>(
                    find.widgetWithText(FilledButton, 'RETRY'),
                  )
                  .onPressed,
              isNull,
            );
            await _back(tester);
            await tester.pumpAndSettle();

            await _tap(tester, '+ ADD HOST');
            await _tap(tester, 'PASSWORD');
            await _enter(tester, 'Display Name', 'New host');
            await _enter(tester, 'Host / IP', '192.168.1.9');
            await _enter(tester, 'SSH Username', 'operator');
            await _tap(tester, 'SAVE & CONNECT');
            expect(find.byType(MachinesScreen), findsOneWidget);
            final saved = (await harness.machineRepo.load()).machines
                .singleWhere((m) => m.name == 'New host');
            expect(saved.rememberPassword, isTrue);
            expect(
              harness.gateway.sentCommands.whereType<ConnectMachine>(),
              isEmpty,
            );

            await _tap(tester, 'Reset Saved Passwords');
            expect(find.text('Reset Saved Passwords?'), findsOneWidget);
            expect(
              tester
                  .widget<HerdrModalDialog>(find.byType(HerdrModalDialog))
                  .semanticLabel,
              'Warning: Reset Saved Passwords?',
            );
            await _tap(tester, 'Cancel');
            await tester.pumpAndSettle();
            expect(await harness.kvStore.read(credentialsStorageKey), '{');

            final sessionHost = _profile().copyWith(
              name: 'Session password host',
            );
            final controller = tester
                .widget<MachinesScreen>(find.byType(MachinesScreen))
                .controller;
            await harness.machineRepo.save(sessionHost);
            await controller.reloadStores(connectAuto: false);
            final challenge = CredentialChallenge(
              correlationId: sessionHost.id,
              handshakeId: 3,
              requestId: 4,
              kind: CredentialKind.password,
              allowRemember: true,
            );
            _credential(harness, challenge);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.text('SSH PASSWORD REQUIRED'), findsNothing);
            await tester.pumpAndSettle();
            final row = find.descendant(
              of: find.byType(MachinesScreen),
              matching: find.widgetWithText(HerdrCliRow, sessionHost.name),
            );
            await Scrollable.ensureVisible(tester.element(row), alignment: 0.5);
            await tester.pumpAndSettle();
            await tester.tap(row);
            await tester.pumpAndSettle();
            expect(find.text('SSH PASSWORD REQUIRED'), findsNothing);
            await _tap(tester, 'UNLOCK');
            expect(_switch(tester, _rememberPassword).onChanged, isNull);
            expect(
              find.textContaining('Secure storage is unavailable'),
              findsOneWidget,
            );
            await _enter(tester, 'Password', _password);
            await _tap(tester, 'CONNECT');
            expect(
              harness.gateway.sentCommands
                  .whereType<RespondCredential>()
                  .single
                  .remember,
              isFalse,
            );
            harness.gateway.emitState(
              MachineTransportState(machineId: sessionHost.id),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            await _back(tester);
            await tester.pumpAndSettle();
            await _tap(tester, 'Reset Saved Passwords');
            await _tap(tester, 'Reset Saved Passwords');
            expect(await harness.kvStore.read(credentialsStorageKey), isNull);
            expect(
              find.text('SAVED PASSWORDS CORRUPTED (FAIL-CLOSED)'),
              findsNothing,
            );
          },
        );

        matrixTest('locked key storage gates startup and details retry', (
          tester,
        ) async {
          final entry = await saveKey();
          final host = _profile(keyId: entry.id).copyWith(autoConnect: true);
          await harness.machineRepo.save(host);
          harness.kvStore.simulatedKeyReadErrors[keysStorageKey] =
              PlatformException(code: 'locked');
          await start(tester, null);
          expect(find.byType(MachinesScreen), findsOneWidget);
          expect(
            ModalRoute.of(tester.element(find.byType(MachinesScreen)))
                ?.settings
                .name,
            '/hosts/manage',
          );
          expect(
            harness.gateway.sentCommands.whereType<ConnectMachine>(),
            isEmpty,
          );
          harness.gateway.emitState(
            MachineTransportState(
              machineId: host.id,
              phase: ConnectionPhase.error,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.missingKey,
                message: 'Key unavailable.',
                isRetryable: false,
              ),
            ),
          );
          await tester.pumpAndSettle();
          await _tap(tester, host.name);
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, 'RETRY'),
                )
                .onPressed,
            isNull,
          );
        });

        matrixTest('CLEAR SECRETS (n) clears RAM and hides the action', (
          tester,
        ) async {
          final host = _profile(remember: true);
          final repository = SecureCredentialRepository(store: harness.kvStore);
          await harness.machineRepo.save(host);
          await repository.setPassword(host.id, _password);
          await start(tester);
          expect(find.textContaining('CLEAR SECRETS'), findsNothing);
          final cache = harness.pool.sessionCredentialCache;
          cache.bypassDiskPassphrase('test-key');
          await tester.pumpAndSettle();
          expect(
            find.textContaining('CLEAR SECRETS'),
            findsNothing,
            reason: 'a bypass flag alone is not a session secret',
          );
          cache.setMachinePassword(host.id, _password);
          cache.setKeyPassphrase('test-key', _passphrase);
          await tester.pumpAndSettle();
          await _tap(tester, 'CLEAR SECRETS (2)');
          expect(cache.isNotEmpty, isFalse);
          expect(find.textContaining('CLEAR SECRETS'), findsNothing);
          expect((await repository.getPassword(host.id)).password, _password);
        });

        matrixTest(
          'locked read recovers to quarantined password warning and edit badge',
          (tester) async {
            final host = _profile(remember: true);
            await harness.machineRepo.save(host);
            harness.kvStore.setRawValue(
              credentialsStorageKey,
              jsonEncode({
                'schemaVersion': 1,
                'passwords': <String, Object?>{},
                'quarantined': [
                  {'machineId': host.id, 'value': null},
                ],
              }),
            );
            harness.kvStore.simulatedKeyReadErrors[credentialsStorageKey] =
                PlatformException(code: 'locked');
            await start(tester);
            expect(
              find.text('SAVED PASSWORDS LOCKED (FAIL-CLOSED)'),
              findsOneWidget,
            );
            harness.kvStore.simulatedKeyReadErrors.clear();
            await _tap(tester, 'Retry Read');
            await tester.pumpAndSettle();
            final warning = find.textContaining('CREDENTIAL STORE WARNING');
            expect(warning, findsOneWidget);
            await _tap(tester, 'Dismiss');
            expect(warning, findsNothing);
            await _tap(tester, host.name);
            await _tap(tester, 'EDIT PROFILE');
            expect(
              find.text('Saved password corrupted/quarantined'),
              findsOneWidget,
            );
            expect(_field('SSH Password'), findsNothing);
            await _back(tester);
            await _back(tester);
            expect(warning, findsNothing);
          },
        );

        matrixTest(
          'passphrase retry and diagnostics unlock use the active request',
          (tester) async {
            final entry = await saveKey();
            final host = _profile(keyId: entry.id);
            await harness.machineRepo.save(host);
            await harness.knownHostRepo.trustFirstUse(
              hostPortKey: host.hostPortKey,
              keyType: entry.keyType,
              fingerprintSha256: entry.fingerprintSha256,
            );
            await start(tester);
            expect(find.text('KEY'), findsOneWidget);
            expect(find.textContaining(':2222'), findsWidgets);
            final challenge = CredentialChallenge(
              correlationId: host.id,
              handshakeId: 10,
              requestId: 11,
              kind: CredentialKind.keyPassphrase,
              allowRemember: true,
              keyId: entry.id,
              keyName: entry.name,
            );
            _credential(harness, challenge);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.text('KEY PASSPHRASE REQUIRED'), findsNothing);
            await _tap(tester, host.name);
            expect(find.text('KEY PASSPHRASE REQUIRED'), findsNothing);
            await _tap(tester, 'UNLOCK');
            expect(find.text('KEY PASSPHRASE REQUIRED'), findsOneWidget);
            expect(_switch(tester, _rememberPassphrase).onChanged, isNotNull);
            await _enter(tester, 'Passphrase', 'wrong');
            await _tap(tester, 'UNLOCK & CONNECT');
            expect(
              harness.gateway.sentCommands
                  .whereType<RespondCredential>()
                  .single
                  .requestId,
              11,
            );
            const retryMessage = 'Incorrect passphrase — please try again';
            _credential(
              harness,
              CredentialChallenge(
                correlationId: host.id,
                handshakeId: 10,
                requestId: 12,
                kind: CredentialKind.keyPassphrase,
                allowRemember: true,
                keyId: entry.id,
                keyName: entry.name,
                errorMessage: retryMessage,
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.text(retryMessage), findsOneWidget);
            expect(
              find.ancestor(
                of: find.text(retryMessage),
                matching: find.byType(HerdrBanner),
              ),
              findsOneWidget,
            );
            expect(find.text('Incorrect passphrase'), findsOneWidget);
            expect(
              tester
                  .widget<HerdrModalDialog>(find.byType(HerdrModalDialog))
                  .destructive,
              isTrue,
            );
            final retryField = tester.widget<EditableText>(
              _field('Passphrase'),
            );
            expect(retryField.controller.text, isEmpty);
            expect(retryField.focusNode.hasFocus, isTrue);
            expect(retryField.obscureText, isTrue);
            await _tap(tester, 'CANCEL');
            expect(
              harness.gateway.sentCommands
                  .whereType<CancelCredential>()
                  .single
                  .requestId,
              12,
            );

            final error = MachineTransportState(
              machineId: host.id,
              phase: ConnectionPhase.error,
              keyDecryptIsWrongStoredPassphrase: true,
              error: const HerdrTransportError(
                kind: HerdrTransportErrorKind.keyDecryptFailed,
                message: 'Saved passphrase could not decrypt the key.',
                isRetryable: false,
              ),
            );
            harness.gateway.emitState(error);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.byType(MachineDiagnosticsScreen), findsOneWidget);
            expect(find.text('Public Key (${entry.name})'), findsOneWidget);
            expect(find.textContaining('192.168.1.8:2222'), findsWidgets);
            expect(find.text('OPEN KEY VAULT'), findsOneWidget);
            expect(find.widgetWithText(FilledButton, 'RETRY'), findsNothing);
            expect(find.textContaining('Tailscale'), findsNothing);
            await _tap(tester, 'UNLOCK');
            expect(
              harness.gateway.sentCommands
                  .whereType<RetryMachine>()
                  .last
                  .bypassStoredPassphrase,
              isTrue,
            );

            tester
                .widget<MachineDiagnosticsScreen>(
                  find.byType(MachineDiagnosticsScreen),
                )
                .controller
                .clearFocus();
            _credential(
              harness,
              CredentialChallenge(
                correlationId: host.id,
                handshakeId: 13,
                requestId: 14,
                kind: CredentialKind.keyPassphrase,
                allowRemember: true,
                keyId: entry.id,
                keyName: entry.name,
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('KEY PASSPHRASE REQUIRED'), findsNothing);
            await _tap(tester, 'UNLOCK');
            expect(find.text('KEY PASSPHRASE REQUIRED'), findsOneWidget);
            await _tap(tester, 'CANCEL');
            expect(
              harness.gateway.sentCommands
                  .whereType<CancelCredential>()
                  .last
                  .requestId,
              14,
            );

            harness.gateway.emitState(
              MachineTransportState(
                machineId: host.id,
                phase: ConnectionPhase.connected,
                bridgeTool: BridgeTool.python3,
                serverVersion: 'test',
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.text('Auth Mode'), findsOneWidget);
            expect(find.text('Endpoint'), findsOneWidget);
            expect(find.text('Public Key (${entry.name})'), findsOneWidget);
            expect(find.textContaining('Tailscale'), findsNothing);
            await _tap(tester, 'FORGET KEY');
            expect(
              find.text('Forget Host Key for "${host.hostPortKey}"?'),
              findsOneWidget,
            );
            expect(
              await harness.knownHostRepo.getPin(host.hostPortKey),
              isNotNull,
            );
            await _tap(tester, 'Forget & Disconnect');
            expect(
              await harness.knownHostRepo.getPin(host.hostPortKey),
              isNull,
            );
          },
        );
      });
    }
  }
}
