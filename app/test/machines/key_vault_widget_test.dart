import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/main.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/design_system/design_system.dart';
import 'package:herdr_anywhere/src/machines/key_file_picker.dart';
import 'package:herdr_anywhere/src/machines/keys_list_screen.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:material_ui/material_ui.dart';

import 'test_harness.dart';

const _passphrase = 'widget-test passphrase';

final class _Picker implements KeyFilePicker {
  PickedKeyFile? file;

  @override
  Future<PickedKeyFile?> pick() async => file;
}

Finder _field(String label) => find.descendant(
  of: find.widgetWithText(HerdrTextField, label),
  matching: find.byType(EditableText),
);

Future<void> _enter(WidgetTester tester, String label, String value) async {
  final field = _field(label);
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.pumpAndSettle();
}

/// Taps the back chevron of the visible screen (no label: `NAV.md` §4.0).
Future<void> _back(WidgetTester tester) async {
  await tester.tap(find.byType(HerdrBackButton).last);
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String text, {Finder? within}) async {
  final target = within == null
      ? find.text(text)
      : find.descendant(of: within, matching: find.text(text));
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// Start the action in the real async zone used by Isolate.run, and redraw
/// after it completes. Timers only bridge the real and fake test clocks.
Future<void> _tapCrypto(
  WidgetTester tester,
  String label,
  Finder result, {
  Finder? within,
  bool disappears = false,
}) async {
  final target = within == null
      ? find.text(label)
      : find.descendant(of: within, matching: find.text(label));
  await tester.ensureVisible(target);
  await tester.runAsync(() async {
    await tester.tap(target);
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (result.evaluate().isEmpty != disappears &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 50));
    }
  });
  await tester.pumpAndSettle();
  expect(result, disappears ? findsNothing : findsOneWidget);
}

String _pem(String type, String body) {
  const marker = '-----';
  return '${marker}BEGIN $type$marker\n$body\n${marker}END $type$marker';
}

void main() {
  const crypto = SshKeyCryptoService();
  late ParsedSshKey plain;
  late ParsedSshKey encrypted;
  late List<({String filename, Uint8List bytes, String message})> rejectedFiles;
  setUpAll(() async {
    plain = await crypto.generateEd25519();
    encrypted = await crypto.generateEd25519(passphrase: _passphrase);
    String container({String cipher = 'aes256-ctr', int rounds = 24}) =>
        OpenSSHKeyPairs(
          cipherName: cipher,
          kdfName: 'bcrypt',
          kdfOptions: OpenSSHBcryptKdfOptions(Uint8List(16), rounds),
          publicKeys: [plain.keyPair.toPublicKey().encode()],
          privateKeyBlob: Uint8List(16),
        ).toPem();
    rejectedFiles = [
      (
        filename: 'too-big',
        bytes: Uint8List(65537)..[0] = 0xff,
        message: 'exceeds 64 KiB',
      ),
      (
        filename: 'invalid-utf8',
        bytes: Uint8List.fromList([0xc3, 0x28]),
        message: 'Selected file is not a valid UTF-8 text key file.',
      ),
      for (final (name, value, message) in [
        ('example.ppk', 'PuTTY-User-Key-File-3: ssh-ed25519', 'PuTTY .ppk'),
        ('pkcs8', _pem('PRIVATE KEY', 'mock-body'), 'PKCS#8'),
        (
          'pkcs8-encrypted',
          _pem('ENCRYPTED PRIVATE KEY', 'mock-body'),
          'PKCS#8',
        ),
        (
          'legacy-ec',
          _pem('EC PRIVATE KEY', 'Proc-Type: 4,ENCRYPTED\n\nAAAA'),
          'Encrypted legacy SEC1',
        ),
        (
          'id_ed25519.pub',
          plain.publicKeyAuthorized,
          'looks like a public key',
        ),
        ('aead', container(cipher: 'aes256-gcm@openssh.com'), 'unsupported'),
        ('slow', container(rounds: 129), 'rounds (> 128)'),
        (
          'multi',
          '${plain.privateKeyPem}\n${plain.privateKeyPem}',
          'exactly one',
        ),
      ])
        (
          filename: name,
          bytes: Uint8List.fromList(utf8.encode(value)),
          message: message,
        ),
    ];
  });

  for (final brightness in Brightness.values) {
    for (final size in const [
      Size(390, 780),
      Size(768, 1024),
      Size(844, 390),
    ]) {
      group('${brightness.name} $size', () {
        late MachineUiHarness harness;
        late _Picker picker;

        void vaultTest(String description, WidgetTesterCallback callback) {
          testWidgets(description, (tester) async {
            harness = MachineUiHarness();
            picker = _Picker();
            addTearDown(harness.dispose);
            await callback(tester);
          });
        }

        Future<void> start(WidgetTester tester, String route) async {
          await tester.binding.setSurfaceSize(size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          addTearDown(
            tester.platformDispatcher.clearPlatformBrightnessTestValue,
          );
          await pumpAppWithBrightness(
            tester,
            MyApp(
              machineRepository: harness.machineRepo,
              knownHostRepository: harness.knownHostRepo,
              transportPool: harness.pool,
              storeLock: harness.storeLock,
              initialRoute: route,
              keyFilePicker: picker,
            ),
            brightness,
          );
          expect(tester.takeException(), isNull);
        }

        SshKeyEntry seedKey(
          String name,
          ParsedSshKey parsed, {
          SshKeyOrigin origin = SshKeyOrigin.importedPaste,
        }) {
          final entry = SshKeyEntry(
            id: MachineProfile.generateUuidV4(),
            name: name,
            keyType: parsed.keyType,
            fingerprintSha256: parsed.fingerprintSha256,
            publicKeyAuthorized: parsed.publicKeyAuthorized,
            isEncrypted: parsed.isEncrypted,
            hasStoredPassphrase: false,
            origin: origin,
            createdAt: harness.nowFn(),
          );
          final existing = harness.kvStore.rawValue(keysStorageKey);
          final envelope = existing == null
              ? <String, Object?>{
                  'schemaVersion': 1,
                  'keys': <Object?>[],
                  'quarantined': <Object?>[],
                }
              : jsonDecode(existing) as Map<String, Object?>;
          (envelope['keys']! as List<Object?>).add(
            SshKeyRecord(
              entry: entry,
              privateKeyPem: parsed.privateKeyPem,
            ).toJson(),
          );
          harness.kvStore.setRawValue(keysStorageKey, jsonEncode(envelope));
          return entry;
        }

        vaultTest(
          'NAV-P8 generated DONE restores keys after a host storage reset',
          (tester) async {
            final key = seedKey(
              'New key',
              plain,
              origin: SshKeyOrigin.generatedEd25519,
            );
            await harness.machineRepo.save(
              MachineProfile(
                id: MachineProfile.generateUuidV4(),
                name: 'Build host',
                host: 'build.example.com',
                username: 'dev',
                autoConnect: false,
                createdAt: DateTime.utc(2026),
              ),
            );
            await start(tester, '/keys');
            final list = find.byType(KeysListScreen);
            final controller = tester.widget<KeysListScreen>(list).controller;
            final nav = Navigator.of(tester.element(list));
            nav.pushNamed('/keys/${key.id}', arguments: true);
            await tester.pumpAndSettle();
            expect(find.text('KEY GENERATED & SAVED'), findsOneWidget);
            harness.kvStore.simulatedKeyReadErrors[knownHostsStorageKey] =
                PlatformException(code: 'locked');
            await controller.reloadStores(connectAuto: false);
            await tester.pumpAndSettle();
            expect(find.text('KEY GENERATED & SAVED'), findsOneWidget);
            await _tap(tester, 'DONE');
            expect(find.text('SSH KEYS (1)'), findsOneWidget);
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(find.text('MANAGE HOSTS (1)'), findsOneWidget);
            expect(find.byType(HerdrBackButton), findsNothing);
          },
        );

        vaultTest(
          'empty navigation, generation, public copy and clear session secrets',
          (tester) async {
            await start(tester, '/hosts/manage');

            await _tap(tester, 'SSH KEYS');
            expect(find.byType(HerdrBackButton), findsOneWidget);
            expect(find.text('SSH KEYS (0)'), findsOneWidget);
            expect(find.text('IMPORT KEY'), findsOneWidget);
            expect(find.textContaining('CLEAR SECRETS'), findsNothing);

            await _tap(tester, '+ GENERATE KEY');
            expect(find.text('GENERATE ED25519'), findsOneWidget);
            expect(
              tester.widget<EditableText>(_field('Comment')).controller.text,
              'herdr-anywhere',
            );
            expect(
              tester.widget<EditableText>(_field('Passphrase')).obscureText,
              isTrue,
            );
            expect(
              tester
                  .widget<EditableText>(_field('Confirm Passphrase'))
                  .obscureText,
              isTrue,
            );
            expect(find.text('KEY'), findsOneWidget);
            expect(find.text('PASSPHRASE'), findsOneWidget);
            expect(find.text('CSPRNG'), findsOneWidget);
            expect(
              find.text(
                '1–64 chars, case-insensitive unique across saved keys.',
              ),
              findsOneWidget,
            );
            await _enter(tester, 'Key Name', 'Generated');
            await _enter(tester, 'Passphrase', _passphrase);
            await _tap(tester, 'GENERATE KEY');
            expect(find.text('Passphrases do not match.'), findsOneWidget);
            await _enter(tester, 'Passphrase', '');

            await _tapCrypto(
              tester,
              'GENERATE KEY',
              find.text('KEY GENERATED & SAVED'),
            );
            expect(find.text('PUBLIC KEY (AUTHORIZED_KEYS)'), findsOneWidget);
            expect(find.text('IDENTITY'), findsNothing);
            expect(
              find.textContaining('~/.ssh/authorized_keys'),
              findsOneWidget,
            );
            expect(find.byType(HerdrTextField), findsNothing);

            final record = (await tester.runAsync(
              harness.coordinator.keyRepository.load,
            ))!.keys.single;
            final mono = tester.widget<HerdrMonoBox>(find.byType(HerdrMonoBox));
            expect(mono.text, record.publicKeyAuthorized);
            expect(mono.text, startsWith('ssh-ed25519 '));
            expect(find.text(record.fingerprintSha256), findsOneWidget);
            expect(
              find.textContaining('PRIVATE KEY-----', findRichText: true),
              findsNothing,
            );

            await _tap(tester, 'USE IN NEW HOST');
            expect(find.text('NEW HOST'), findsOneWidget);
            expect(find.textContaining(record.name), findsWidgets);
            expect(
              tester
                  .widget<HerdrSegmentedControl>(
                    find.byType(HerdrSegmentedControl),
                  )
                  .selectedIndex,
              AuthMode.privateKey.index,
            );
            await _back(tester);
            expect(find.text('KEY GENERATED & SAVED'), findsOneWidget);

            String? copied;
            final messenger = tester.binding.defaultBinaryMessenger;
            messenger.setMockMethodCallHandler(SystemChannels.platform, (
              call,
            ) async {
              if (call.method == 'Clipboard.setData') {
                copied = (call.arguments as Map)['text'] as String;
              }
              return null;
            });
            addTearDown(
              () => messenger.setMockMethodCallHandler(
                SystemChannels.platform,
                null,
              ),
            );

            await _tap(tester, 'COPY PUBLIC KEY');
            expect(copied, record.publicKeyAuthorized);
            await _tap(tester, 'DONE');
            expect(find.text('SSH KEYS (1)'), findsOneWidget);
            expect(find.text('IMPORT KEY'), findsOneWidget);
            expect(find.text('+ GENERATE KEY'), findsOneWidget);
            expect(find.text('UNENCRYPTED'), findsOneWidget);
            expect(find.text('UNUSED'), findsOneWidget);
            expect(find.textContaining('CLEAR SECRETS'), findsNothing);

            harness.pool.sessionCredentialCache.setKeyPassphrase(
              record.id,
              _passphrase,
            );
            await tester.pumpAndSettle();
            await _tapCrypto(
              tester,
              'CLEAR SECRETS (1)',
              find.text('CLEAR SECRETS (1)'),
              disappears: true,
            );
            expect(harness.pool.sessionCredentialCache.isNotEmpty, isFalse);
            expect(find.textContaining('CLEAR SECRETS'), findsNothing);
            expect(tester.takeException(), isNull);
          },
        );

        vaultTest(
          'quarantine dismissal survives reload and navigation and resets on recovery',
          (tester) async {
            final key = seedKey('Valid key', plain);
            final readyVault = harness.kvStore.rawValue(keysStorageKey)!;
            final raw = jsonDecode(readyVault) as Map<String, dynamic>;
            (raw['keys'] as List).add({'unreadable': true});
            final quarantinedVault = jsonEncode(raw);
            harness.kvStore.setRawValue(keysStorageKey, quarantinedVault);
            await start(tester, '/hosts/manage');
            await _tap(tester, 'SSH KEYS');
            final controller = tester
                .widget<KeysListScreen>(find.byType(KeysListScreen))
                .controller;
            final warning = find.text('KEY VAULT WARNING (KEYS-ERROR)');
            expect(warning, findsOneWidget);
            expect(find.text(key.name), findsOneWidget);
            expect(find.text('RESET KEY VAULT'), findsNothing);
            await _tap(tester, 'DISMISS');
            expect(warning, findsNothing);
            expect(
              (await harness.coordinator.keyRepository.load()).quarantinedCount,
              1,
            );
            await controller.reloadStores();
            await tester.pumpAndSettle();
            expect(warning, findsNothing);
            await _back(tester);
            await _tap(tester, 'SSH KEYS');
            expect(warning, findsNothing);

            await controller.initialize();
            await tester.pumpAndSettle();
            expect(warning, findsOneWidget);
            await _tap(tester, 'DISMISS');
            harness.kvStore.setRawValue(keysStorageKey, readyVault);
            await controller.reloadStores();
            expect(controller.keysErrorDismissed, isFalse);
            harness.kvStore.setRawValue(keysStorageKey, quarantinedVault);
            await controller.reloadStores();
            await tester.pumpAndSettle();
            expect(warning, findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );

        vaultTest('key usage stays unknown when saved hosts are unreadable', (
          tester,
        ) async {
          final referencedKey = seedKey('Referenced key', plain);
          seedKey('Possibly used key', plain);
          harness.kvStore.setRawValue(machinesStorageKey, 'corrupt');
          await start(tester, '/keys');
          final controller = tester
              .widget<KeysListScreen>(find.byType(KeysListScreen))
              .controller;
          expect(find.text('HOSTS UNAVAILABLE'), findsNWidgets(2));
          expect(find.text('UNUSED'), findsNothing);

          harness.kvStore.simulatedKeyReadErrors[machinesStorageKey] =
              PlatformException(code: 'keystore locked');
          await controller.reloadStores();
          await tester.pumpAndSettle();
          expect(controller.machineLoad.status, MachineStoreStatus.locked);
          expect(find.text('HOSTS UNAVAILABLE'), findsNWidgets(2));
          expect(find.text('UNUSED'), findsNothing);

          final host = MachineProfile(
            id: MachineProfile.generateUuidV4(),
            name: 'Known host',
            host: 'build.example.com',
            username: 'dev',
            authMode: AuthMode.privateKey,
            keyId: referencedKey.id,
            autoConnect: false,
            createdAt: DateTime.utc(2026),
          );
          harness.kvStore.simulatedKeyReadErrors.clear();
          harness.kvStore.setRawValue(
            machinesStorageKey,
            jsonEncode({
              'schemaVersion': 1,
              'machines': [host.toJson()],
              'quarantined': ['unreadable host'],
            }),
          );
          await controller.reloadStores();
          await tester.pumpAndSettle();
          expect(find.text('1+ HOSTS'), findsOneWidget);
          expect(find.text('USAGE UNKNOWN'), findsOneWidget);
          expect(find.text('UNUSED'), findsNothing);

          await _tap(tester, 'Possibly used key');
          expect(find.text('Used By'), findsOneWidget);
          expect(
            find.text('Usage unknown (unreadable saved host records)'),
            findsOneWidget,
          );
          expect(find.text('No saved hosts'), findsNothing);
          await _back(tester);

          await _tap(tester, 'Referenced key');
          expect(find.text('Used By'), findsOneWidget);
          expect(
            find.text('Known host (1 host) (plus unreadable host records)'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        });

        vaultTest('corrupt vault closes access and reset needs confirmation', (
          tester,
        ) async {
          harness.kvStore.setRawValue(keysStorageKey, 'corrupt');
          await start(tester, '/keys');
          expect(
            find.text('KEY VAULT CORRUPTED (FAIL-CLOSED)'),
            findsOneWidget,
          );
          expect(find.text('IMPORT KEY'), findsNothing);
          expect(
            find.widgetWithText(HerdrInlineCliButton, 'RESET KEY VAULT'),
            findsOneWidget,
            reason: 'a banner action is a compact inline button',
          );
          await _tap(tester, 'RESET KEY VAULT');
          expect(find.text('CONFIRM VAULT RESET?'), findsOneWidget);
          expect(
            tester
                .widget<HerdrModalDialog>(find.byType(HerdrModalDialog))
                .dismissible,
            isFalse,
          );
          await _tap(tester, 'CANCEL');
          expect(harness.kvStore.rawValue(keysStorageKey), 'corrupt');
          await _tap(tester, 'RESET KEY VAULT');
          await _tap(tester, 'CONFIRM RESET');
          expect(harness.kvStore.rawValue(keysStorageKey), isNull);
          expect(find.text('SSH KEYS (0)'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });

        vaultTest('locked vault only offers non-destructive retry', (
          tester,
        ) async {
          seedKey('Recovered key', plain);
          final raw = harness.kvStore.rawValue(keysStorageKey);
          harness.kvStore.simulatedKeyReadErrors[keysStorageKey] =
              PlatformException(code: 'keystore locked');
          await start(tester, '/keys');
          expect(find.text('KEYCHAIN / KEYSTORE LOCKED'), findsOneWidget);
          expect(find.text('Recovered key'), findsNothing);
          expect(find.text('RESET KEY VAULT'), findsNothing);
          await _tap(tester, 'RETRY READ');
          expect(harness.kvStore.rawValue(keysStorageKey), raw);
          expect(find.text('KEYCHAIN / KEYSTORE LOCKED'), findsOneWidget);
          harness.kvStore.simulatedKeyReadErrors.clear();
          await _tap(tester, 'RETRY READ');
          expect(find.text('Recovered key'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });

        vaultTest(
          'pasted keys share preflight and reject a wrong passphrase before saving',
          (tester) async {
            await start(tester, '/keys/import');
            expect(find.text('PASTE PEM'), findsOneWidget);
            expect(find.text('KEY MATERIAL'), findsOneWidget);
            expect(_field('Passphrase'), findsNothing);
            await _enter(tester, 'Key Name', 'Pasted');
            await _enter(tester, 'Private Key PEM', 'é' * 32769);
            expect(find.textContaining('exceeds 64 KiB'), findsOneWidget);
            expect(find.text('EXCEEDS 64 KiB'), findsOneWidget);
            await _enter(tester, 'Private Key PEM', encrypted.privateKeyPem);
            expect(
              tester.widget<EditableText>(_field('Passphrase')).obscureText,
              isTrue,
            );
            await _enter(tester, 'Passphrase', 'wrong');
            await _tapCrypto(
              tester,
              'VERIFY & SAVE KEY',
              find.textContaining('passphrase is incorrect'),
            );
            // A wrong passphrase blames the passphrase, never the PEM.
            expect(find.text('Incorrect passphrase'), findsOneWidget);
            expect(find.text('UNSUPPORTED OR CORRUPT KEY'), findsNothing);
            expect(harness.kvStore.rawValue(keysStorageKey), isNull);
            await _enter(tester, 'Passphrase', _passphrase);
            await _tapCrypto(
              tester,
              'VERIFY & SAVE KEY',
              find.text('KEY: Pasted'),
            );
            expect(
              find.text('Encrypted · Saved in Keychain/Keystore'),
              findsOneWidget,
            );
            final key = (await tester.runAsync(
              harness.coordinator.keyRepository.load,
            ))!.keys.single;
            expect(key.origin, SshKeyOrigin.importedPaste);
            expect(key.hasStoredPassphrase, isTrue);
            expect(_field('Private Key PEM'), findsNothing);
            expect(tester.takeException(), isNull);
          },
        );

        vaultTest(
          'a storage failure on save is a banner only, not a PEM error',
          (tester) async {
            await start(tester, '/keys/import');
            await _enter(tester, 'Key Name', 'Stored');
            await _enter(tester, 'Private Key PEM', plain.privateKeyPem);
            harness.kvStore.simulatedKeyReadErrors[keysStorageKey] =
                PlatformException(code: 'keystore locked');
            await _tapCrypto(
              tester,
              'VERIFY & SAVE KEY',
              find.textContaining('locked'),
            );
            expect(find.text('UNSUPPORTED OR CORRUPT KEY'), findsNothing);
            expect(find.text('Incorrect passphrase'), findsNothing);
            expect(find.text('IMPORT ERROR'), findsOneWidget);
          },
        );

        vaultTest(
          'paste mode marks required fields and shows a PEM field error',
          (tester) async {
            await start(tester, '/keys/import');
            expect(find.text('MAX 64 KiB'), findsOneWidget);
            expect(
              tester
                  .widget<HerdrTextField>(
                    find.widgetWithText(HerdrTextField, 'Key Name'),
                  )
                  .required,
              isTrue,
            );
            expect(
              tester
                  .widget<HerdrTextField>(
                    find.widgetWithText(HerdrTextField, 'Private Key PEM'),
                  )
                  .required,
              isTrue,
            );
            await _enter(tester, 'Key Name', 'legacy');
            await _enter(
              tester,
              'Private Key PEM',
              _pem('EC PRIVATE KEY', 'Proc-Type: 4,ENCRYPTED\n\nAAAA'),
            );
            await _tap(tester, 'VERIFY & SAVE KEY');
            expect(find.text('ENCRYPTED LEGACY SEC1 EC'), findsOneWidget);
            expect(
              find.text('UNSUPPORTED FORMAT · ENCRYPTED LEGACY SEC1 EC'),
              findsOneWidget,
            );
            expect(
              find.textContaining('Encrypted legacy SEC1'),
              findsOneWidget,
            );
          },
        );

        vaultTest(
          'file mode rejects invalid bytes and formats and imports an extensionless key',
          (tester) async {
            await start(tester, '/keys/import');
            await _tap(tester, 'IMPORT FILE');
            expect(find.text('FILE SOURCE'), findsOneWidget);
            expect(_field('Private Key PEM'), findsNothing);
            for (final file in rejectedFiles) {
              picker.file = (name: file.filename, bytes: file.bytes);
              await _tap(tester, 'CHOOSE KEY FILE');
              // Heading parity with paste: a legacy SEC1 file gets its own.
              expect(
                find.text(
                  file.filename == 'legacy-ec'
                      ? 'UNSUPPORTED FORMAT · ENCRYPTED LEGACY SEC1 EC'
                      : 'IMPORT ERROR',
                ),
                findsOneWidget,
                reason: file.filename,
              );
              expect(
                find.textContaining(file.message),
                findsOneWidget,
                reason: file.filename,
              );
              expect(_field('Passphrase'), findsNothing, reason: file.filename);
              expect(harness.kvStore.rawValue(keysStorageKey), isNull);
              expect(tester.takeException(), isNull);
            }
            picker.file = (
              name: 'id_ed25519',
              bytes: Uint8List.fromList(utf8.encode(encrypted.privateKeyPem)),
            );
            await _tap(tester, 'CHOOSE KEY FILE');
            expect(find.text('ENCRYPTED'), findsOneWidget);
            expect(
              tester.widget<EditableText>(_field('Passphrase')).obscureText,
              isTrue,
            );
            final bytes = Uint8List.fromList(utf8.encode(plain.privateKeyPem));
            picker.file = (name: 'id_ed25519', bytes: bytes);
            await _tap(tester, 'CHOOSE KEY FILE');
            expect(
              find.text('id_ed25519 · ${bytes.length} B · UTF-8'),
              findsOneWidget,
            );
            expect(find.text('IMPORT ERROR'), findsNothing);
            expect(_field('Passphrase'), findsNothing);
            picker.file = null;
            await _tap(tester, 'CHOOSE KEY FILE');
            expect(find.textContaining('id_ed25519 ·'), findsOneWidget);
            await _enter(tester, 'Key Name', 'Imported');
            await _tapCrypto(
              tester,
              'VERIFY & SAVE KEY',
              find.text('KEY: Imported'),
            );
            expect(find.text('Imported file'), findsOneWidget);
            expect(find.text('PASSPHRASE POLICY'), findsNothing);
            expect(
              find.textContaining('PRIVATE KEY-----', findRichText: true),
              findsNothing,
            );
            expect(
              (await tester.runAsync(harness.coordinator.keyRepository.load))!
                  .keys
                  .single
                  .origin,
              SshKeyOrigin.importedFile,
            );
            expect(tester.takeException(), isNull);
          },
        );

        vaultTest(
          'detail renames uniquely and saves, changes and forgets a passphrase',
          (tester) async {
            seedKey('Taken', plain);
            final key = seedKey('Protected', encrypted);
            await start(tester, '/keys/${key.id}');
            expect(find.text('Encrypted · Asked on connect'), findsOneWidget);
            expect(
              find.textContaining(RegExp(r'^\d{4}-\d\d-\d\d \d\d:\d\d UTC$')),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<HerdrTextField>(
                    find.widgetWithText(HerdrTextField, 'Key Name'),
                  )
                  .required,
              isTrue,
            );
            // RENAME is no taller than the Key Name field beside it.
            expect(
              tester
                  .getSize(find.widgetWithText(HerdrSecondaryButton, 'RENAME'))
                  .height,
              lessThanOrEqualTo(
                tester
                    .getSize(find.widgetWithText(HerdrTextField, 'Key Name'))
                    .height,
              ),
            );
            await _enter(tester, 'Key Name', 'TAKEN');
            await _tap(tester, 'RENAME');
            expect(
              find.text('An SSH key already has that name.'),
              findsOneWidget,
            );
            await _enter(tester, 'Key Name', 'Renamed');
            await _tap(tester, 'RENAME');
            expect(find.text('KEY: Renamed'), findsOneWidget);
            expect(find.text('FORGET SAVED PASSPHRASE'), findsNothing);

            final modal = find.byType(HerdrModalDialog);
            for (final (action, title) in [
              ('SAVE PASSPHRASE', 'SAVE KEY PASSPHRASE'),
              ('CHANGE SAVED PASSPHRASE', 'CHANGE SAVED PASSPHRASE'),
            ]) {
              await _tap(tester, action);
              expect(
                find.descendant(of: modal, matching: find.text(title)),
                findsOneWidget,
              );
              expect(
                tester.widget<HerdrModalDialog>(modal).dismissible,
                isFalse,
              );
              expect(
                tester
                    .widget<EditableText>(_field('Key Passphrase'))
                    .obscureText,
                isTrue,
              );
              await _tap(tester, 'SHOW', within: modal);
              expect(
                tester
                    .widget<EditableText>(_field('Key Passphrase'))
                    .obscureText,
                isFalse,
              );
              await _tap(tester, 'HIDE', within: modal);
              expect(
                tester
                    .widget<EditableText>(_field('Key Passphrase'))
                    .obscureText,
                isTrue,
              );
              await _enter(tester, 'Key Passphrase', 'wrong');
              await _tapCrypto(
                tester,
                'VERIFY & SAVE',
                find.descendant(
                  of: modal,
                  matching: find.textContaining('passphrase is incorrect'),
                ),
                within: modal,
              );
              final record = await tester.runAsync(
                () => harness.coordinator.keyRepository.getSecretRecord(key.id),
              );
              expect(
                record!.storedPassphrase,
                action == 'SAVE PASSPHRASE' ? null : _passphrase,
              );
              await _enter(tester, 'Key Passphrase', _passphrase);
              await _tapCrypto(
                tester,
                'VERIFY & SAVE',
                modal,
                within: modal,
                disappears: true,
              );
            }
            expect(
              find.text('Encrypted · Saved in Keychain/Keystore'),
              findsOneWidget,
            );
            expect(find.text('IDENTITY'), findsOneWidget);
            expect(find.text('PASSPHRASE POLICY'), findsOneWidget);
            await _tapCrypto(
              tester,
              'FORGET SAVED PASSPHRASE',
              find.text('Encrypted · Asked on connect'),
            );
            expect(modal, findsNothing);
            expect(
              (await tester.runAsync(
                () => harness.coordinator.keyRepository.getSecretRecord(key.id),
              ))!.storedPassphrase,
              isNull,
            );
            expect(tester.takeException(), isNull);
          },
        );

        vaultTest(
          'unused deletion confirms and rechecks usage before the write',
          (tester) async {
            final key = seedKey('To delete', plain);
            await start(tester, '/keys/${key.id}');
            final modal = find.byType(HerdrModalDialog);
            await _tap(tester, 'DELETE KEY');
            expect(find.text('DELETE SSH KEY?'), findsOneWidget);
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(find.text('DELETE SSH KEY?'), findsOneWidget);
            expect(tester.widget<HerdrModalDialog>(modal).dismissible, isFalse);
            expect(tester.widget<HerdrModalDialog>(modal).destructive, isTrue);
            expect(find.text('IRREVERSIBLE'), findsNothing, reason: 'no badge');
            expect(find.byType(HerdrStatusPill), findsNothing);
            expect(
              tester
                  .widget<HerdrMonoBox>(
                    find.descendant(
                      of: modal,
                      matching: find.byType(HerdrMonoBox),
                    ),
                  )
                  .text,
              key.fingerprintSha256,
            );
            await _tap(tester, 'CANCEL', within: modal);
            expect(
              (await harness.coordinator.keyRepository.load()).keys,
              hasLength(1),
            );

            await _tap(tester, 'DELETE KEY');
            final host = MachineProfile(
              id: MachineProfile.generateUuidV4(),
              name: 'Concurrent host',
              host: 'dev.example.com',
              username: 'dev',
              authMode: AuthMode.privateKey,
              keyId: key.id,
              autoConnect: false,
              createdAt: DateTime.utc(2026),
            );
            await harness.machineRepo.save(host);
            await _tap(tester, 'DELETE KEY', within: modal);
            expect(find.text('KEY IN USE — CANNOT DELETE'), findsOneWidget);
            expect(
              find.descendant(
                of: modal,
                matching: find.text('• ${host.name} (dev@dev.example.com:22)'),
              ),
              findsOneWidget,
            );
            await _tap(tester, 'OK', within: modal);
            await harness.machineRepo.delete(host.id);
            await _tap(tester, 'DELETE KEY');
            await _tap(tester, 'DELETE KEY', within: modal);
            expect(find.text('SSH KEYS (0)'), findsOneWidget);
            expect(
              (await harness.coordinator.keyRepository.load()).keys,
              isEmpty,
            );
            expect(tester.takeException(), isNull);
          },
        );

        vaultTest(
          'referencing and quarantined hosts and a blocked host store prevent deletion',
          (tester) async {
            final key = seedKey('Shared', plain);
            final host = MachineProfile(
              id: MachineProfile.generateUuidV4(),
              name: 'Build host',
              host: 'build.example.com',
              port: 2222,
              username: 'dev',
              authMode: AuthMode.privateKey,
              keyId: key.id,
              autoConnect: false,
              createdAt: DateTime.utc(2026),
            );
            await harness.machineRepo.save(host);
            await start(tester, '/keys');
            expect(find.text('1 HOST'), findsOneWidget);
            await _tap(tester, 'Shared');
            expect(find.text('${host.name} (1 host)'), findsOneWidget);
            final modal = find.byType(HerdrModalDialog);
            await _tap(tester, 'DELETE KEY');
            expect(find.text('KEY IN USE — CANNOT DELETE'), findsOneWidget);
            expect(find.text('BLOCKED'), findsNothing, reason: 'no badge');
            expect(
              tester
                  .widget<HerdrMonoBox>(
                    find.descendant(
                      of: modal,
                      matching: find.byType(HerdrMonoBox),
                    ),
                  )
                  .text,
              '• Build host (dev@build.example.com:2222)',
            );
            final dialog = tester.widget<HerdrModalDialog>(modal);
            expect(dialog.dismissible, isFalse);
            expect(dialog.destructive, isTrue);
            expect(
              dialog.semanticLabel,
              'Blocked: key in use, cannot delete',
              reason: 'the status moved into Semantics',
            );
            await tester.binding.handlePopRoute();
            await tester.pumpAndSettle();
            expect(find.text('KEY IN USE — CANNOT DELETE'), findsOneWidget);
            await _tap(tester, 'OK', within: modal);
            harness.kvStore.setRawValue(
              machinesStorageKey,
              jsonEncode({
                'schemaVersion': 1,
                'machines': <Object?>[],
                'quarantined': [
                  {'name': 'Quarantined host', 'keyId': key.id},
                ],
              }),
            );
            await _tap(tester, 'DELETE KEY');
            expect(find.text('KEY IN USE — CANNOT DELETE'), findsOneWidget);
            expect(
              find.descendant(
                of: modal,
                matching: find.text('• Quarantined host'),
              ),
              findsOneWidget,
            );
            await _tap(tester, 'OK', within: modal);
            harness.kvStore.setRawValue(machinesStorageKey, 'corrupt');
            await _tap(tester, 'DELETE KEY');
            expect(find.text('KEY IN USE — CANNOT DELETE'), findsOneWidget);
            expect(
              find.textContaining('saved hosts cannot be read'),
              findsOneWidget,
            );
            expect(
              find.descendant(of: modal, matching: find.text('DELETE KEY')),
              findsNothing,
            );
            expect(
              find.descendant(of: modal, matching: find.byType(HerdrMonoBox)),
              findsNothing,
            );
            await _tap(tester, 'OK', within: modal);
            harness.kvStore.simulatedKeyReadErrors[machinesStorageKey] =
                PlatformException(code: 'keystore locked');
            await _tap(tester, 'DELETE KEY');
            expect(
              find.textContaining('saved hosts are locked'),
              findsOneWidget,
            );
            expect(
              (await harness.coordinator.keyRepository.load()).keys,
              hasLength(1),
            );
            expect(tester.takeException(), isNull);
          },
        );
      });
    }
  }
}
