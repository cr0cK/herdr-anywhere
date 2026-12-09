import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';

const _first = '00000000-0000-4000-8000-000000000001';
const _second = '00000000-0000-4000-8000-000000000002';
const _third = '00000000-0000-4000-8000-000000000003';
const _password = 'test-only password';
const _passphrase = 'test-only passphrase';
const _crypto = SshKeyCryptoService();

SshKeyRecord _record(
  ParsedSshKey parsed, {
  String id = _first,
  String name = '  Work key  ',
}) => SshKeyRecord(
  entry: SshKeyEntry(
    id: id,
    name: name,
    keyType: parsed.keyType,
    fingerprintSha256: parsed.fingerprintSha256,
    publicKeyAuthorized: parsed.publicKeyAuthorized,
    isEncrypted: parsed.isEncrypted,
    hasStoredPassphrase: false,
    origin: SshKeyOrigin.generatedEd25519,
    createdAt: DateTime.utc(2026, 11, 30),
  ),
  privateKeyPem: parsed.privateKeyPem,
);

Map<String, Object?> _keys(
  List<Object?> keys, [
  List<Object?> quarantine = const [],
]) => {'schemaVersion': 1, 'keys': keys, 'quarantined': quarantine};

Map<String, Object?> _passwords(
  Map<String, Object?> passwords, [
  List<Object?> quarantine = const [],
]) => {'schemaVersion': 1, 'passwords': passwords, 'quarantined': quarantine};

void main() {
  test(
    'key records keep secrets out of diagnostics and enforce their policy',
    () async {
      final parsed = await _crypto.generateEd25519(passphrase: _passphrase);
      final record = _record(parsed);
      final entry = record.entry.copyWith(hasStoredPassphrase: true);
      final saved = SshKeyRecord(
        entry: entry,
        privateKeyPem: ' \r\n${parsed.privateKeyPem.replaceAll('\n', '\r\n')} ',
        storedPassphrase: _passphrase,
      );
      expect(entry.name, 'Work key');
      expect(saved.privateKeyPem, parsed.privateKeyPem);
      expect(SshKeyRecord.fromJson(saved.toJson()).toJson(), saved.toJson());
      for (final value in [entry, saved]) {
        expect(value.toString(), isNot(contains(_passphrase)));
        expect(value.toString(), isNot(contains(parsed.privateKeyPem)));
      }
      expect(record.toJson(), isNot(contains('storedPassphrase')));
      expect(
        () => SshKeyRecord(entry: entry, privateKeyPem: parsed.privateKeyPem),
        throwsFormatException,
      );
      expect(
        () => SshKeyRecord(
          entry: record.entry,
          privateKeyPem: parsed.privateKeyPem,
          storedPassphrase: _passphrase,
        ),
        throwsFormatException,
      );
      for (final updates in <Map<String, Object?>>[
        {'id': 'not-a-uuid'},
        {'name': '\x00'},
        {'name': 'a' * 65},
        {'keyType': 'ssh-dss'},
        {'publicKeyAuthorized': '${entry.publicKeyAuthorized}\nignored'},
        {'fingerprintSha256': 'wrong digest'},
        {'isEncrypted': false},
        {'origin': 'unknown'},
        {'createdAt': '2026-11-30'},
      ]) {
        expect(
          () => SshKeyEntry.fromJson({...entry.toJson(), ...updates}),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'vault names are case-insensitively unique and lookup is private',
    () async {
      final store = InMemorySecureKeyValueStore();
      final repository = SecureKeyRepository(store: store);
      final parsed = await _crypto.generateEd25519();
      final first = _record(parsed);
      final duplicate = _record(parsed, id: _second, name: 'work KEY');
      expect((await repository.load()).status, AuthStoreStatus.ready);
      await repository.save(first);
      final before = store.rawValue(keysStorageKey);
      await expectLater(
        repository.save(duplicate),
        throwsA(
          isA<ModelValidationException>().having(
            (e) => e.field,
            'field',
            'name',
          ),
        ),
      );
      expect(store.rawValue(keysStorageKey), before);
      final load = await repository.load();
      expect(load.keys.single.toJson(), first.entry.toJson());
      expect(load.toString(), isNot(contains(first.privateKeyPem)));
      expect(
        (await repository.getSecretRecord(_first))?.toJson(),
        first.toJson(),
      );
      expect(await repository.getSecretRecord(_second), isNull);

      await repository.save(_record(parsed, name: 'WORK KEY'));
      expect((await repository.load()).keys.single.name, 'WORK KEY');
      expect(await repository.delete(_first), isTrue);
      expect(await repository.delete(_first), isFalse);
    },
  );

  for (final encrypted in [false, true]) {
    final keyFormat = encrypted ? 'encrypted (no stored passphrase)' : 'plain';
    test('saving a key rejects mismatched metadata ($keyFormat)', () async {
      final store = InMemorySecureKeyValueStore();
      final repository = SecureKeyRepository(store: store);
      final parsed = await _crypto.generateEd25519(
        passphrase: encrypted ? _passphrase : null,
      );
      final other = await _crypto.generateEd25519();
      final record = _record(parsed);
      await repository.save(record);
      final before = store.rawValue(keysStorageKey);

      // The serialized algorithm must match the declared type even when the
      // metadata describes a different type from the private key.
      final rsaBlob = base64.encode([
        0,
        0,
        0,
        7,
        ...ascii.encode('ssh-rsa'),
        0,
      ]);
      for (final updates in <Map<String, Object?>>[
        {'fingerprintSha256': other.fingerprintSha256},
        {'publicKeyAuthorized': other.publicKeyAuthorized},
        {'keyType': 'ssh-rsa', 'publicKeyAuthorized': 'ssh-rsa $rsaBlob'},
      ]) {
        final mismatched = SshKeyRecord(
          entry: SshKeyEntry.fromJson({...record.entry.toJson(), ...updates}),
          privateKeyPem: record.privateKeyPem,
        );
        await expectLater(repository.save(mismatched), throwsFormatException);
        expect(store.rawValue(keysStorageKey), before);
      }
    });
  }

  test('restoring a key keeps validation and quarantine rules', () async {
    final store = InMemorySecureKeyValueStore();
    final repository = SecureKeyRepository(store: store);
    final parsed = await _crypto.generateEd25519();
    final existing = _record(parsed);
    final restored = _record(parsed, id: _second, name: 'Recovered key');
    final quarantined = {...restored.toJson(), 'privateKeyPem': 'damaged'};
    final unrelated = {'raw': 42};
    final before = jsonEncode(
      _keys([existing.toJson()], [quarantined, unrelated]),
    );
    store.setRawValue(keysStorageKey, before);

    await expectLater(
      repository.restoreRecord(_record(parsed, id: _second, name: 'WORK KEY')),
      throwsA(
        isA<ModelValidationException>().having((e) => e.field, 'field', 'name'),
      ),
    );
    final invalid = SshKeyRecord(
      entry: SshKeyEntry.fromJson({
        ...restored.entry.toJson(),
        'isEncrypted': true,
      }),
      privateKeyPem: restored.privateKeyPem,
    );
    await expectLater(repository.restoreRecord(invalid), throwsFormatException);
    expect(store.rawValue(keysStorageKey) == before, isTrue);

    await repository.restoreRecord(restored);
    final load = await repository.load();
    expect(load.keys.map((entry) => entry.id), containsAll([_first, _second]));
    expect(load.quarantinedKeyIds, isEmpty);
    expect(load.quarantinedCount, 1);
    final envelope =
        jsonDecode(store.rawValue(keysStorageKey)!) as Map<String, Object?>;
    expect(envelope['quarantined'], [unrelated]);
  });

  test(
    'saving an encrypted key allows a different public key comment',
    () async {
      final repository = SecureKeyRepository(
        store: InMemorySecureKeyValueStore(),
      );
      final parsed = await _crypto.generateEd25519(passphrase: _passphrase);
      final record = _record(parsed);
      final publicKey = parsed.publicKeyAuthorized.split(' ').take(2).join(' ');
      final entry = SshKeyEntry.fromJson({
        ...record.entry.toJson(),
        'publicKeyAuthorized': '$publicKey display note',
      });
      await repository.save(
        SshKeyRecord(entry: entry, privateKeyPem: record.privateKeyPem),
      );
      expect(
        (await repository.load()).keys.single.publicKeyAuthorized,
        entry.publicKeyAuthorized,
      );
    },
  );

  test('saving a key verifies the stored passphrase before writing', () async {
    final store = InMemorySecureKeyValueStore();
    final repository = SecureKeyRepository(store: store);
    final parsed = await _crypto.generateEd25519(passphrase: _passphrase);
    final entry = _record(parsed).entry.copyWith(hasStoredPassphrase: true);
    await repository.save(
      SshKeyRecord(
        entry: entry,
        privateKeyPem: parsed.privateKeyPem,
        storedPassphrase: _passphrase,
      ),
    );
    final before = store.rawValue(keysStorageKey);
    await expectLater(
      repository.save(
        SshKeyRecord(
          entry: entry,
          privateKeyPem: parsed.privateKeyPem,
          storedPassphrase: 'wrong passphrase',
        ),
      ),
      throwsA(
        isA<SshKeyParseException>().having(
          (e) => e.kind,
          'kind',
          SshKeyParseErrorKind.wrongPassphrase,
        ),
      ),
    );
    expect(store.rawValue(keysStorageKey), before);
  });

  test(
    'remembering a passphrase verifies it before writing; clearing removes it',
    () async {
      final store = InMemorySecureKeyValueStore();
      final repository = SecureKeyRepository(store: store);
      final parsed = await _crypto.generateEd25519(passphrase: _passphrase);
      await repository.save(_record(parsed));
      final before = store.rawValue(keysStorageKey);
      for (final (passphrase, kind) in [
        (null, SshKeyParseErrorKind.passphraseRequired),
        ('wrong passphrase', SshKeyParseErrorKind.wrongPassphrase),
      ]) {
        await expectLater(
          repository.updatePassphrasePolicy(
            _first,
            remember: true,
            passphrase: passphrase,
          ),
          throwsA(
            isA<SshKeyParseException>().having((e) => e.kind, 'kind', kind),
          ),
        );
      }
      expect(store.rawValue(keysStorageKey), before);
      await repository.updatePassphrasePolicy(
        _first,
        remember: true,
        passphrase: _passphrase,
      );
      expect((await repository.load()).keys.single.hasStoredPassphrase, isTrue);
      expect(
        (await repository.getSecretRecord(_first))?.storedPassphrase,
        _passphrase,
      );
      await repository.updatePassphrasePolicy(_first, remember: false);
      expect(
        (await repository.load()).keys.single.hasStoredPassphrase,
        isFalse,
      );
      expect(
        (await repository.getSecretRecord(_first))?.storedPassphrase,
        isNull,
      );
      expect(store.rawValue(keysStorageKey), isNot(contains(_passphrase)));
    },
  );

  test(
    'vault quarantines malformed rows and preserves them verbatim on save',
    () async {
      final store = InMemorySecureKeyValueStore();
      final repository = SecureKeyRepository(store: store);
      final parsed = await _crypto.generateEd25519();
      final good = _record(parsed);
      final bad = {
        ..._record(parsed, id: _second, name: 'Corrupt key').toJson(),
        'privateKeyPem': 'corrupt key material',
      };
      final opaque = {
        'raw': [42],
      };
      final raw = jsonEncode(_keys([good.toJson(), bad], [opaque]));
      store.setRawValue(keysStorageKey, raw);

      final load = await repository.load();
      expect(load.status, AuthStoreStatus.quarantined);
      expect(load.keys.single.id, _first);
      expect(load.quarantinedKeyIds, {_second});
      expect(load.quarantinedCount, 2);
      expect(store.rawValue(keysStorageKey), raw);
      expect(await repository.getSecretRecord(_second), isNull);
      await repository.save(_record(parsed, id: _third, name: 'New key'));
      final envelope =
          jsonDecode(store.rawValue(keysStorageKey)!) as Map<String, Object?>;
      expect(envelope['quarantined'], [opaque, bad]);
      expect(await repository.delete(_second), isTrue);
      expect((await repository.load()).quarantinedCount, 1);
    },
  );

  test(
    'vault never resolves IDs shared by active and quarantined records',
    () async {
      final store = InMemorySecureKeyValueStore();
      final repository = SecureKeyRepository(store: store);
      final parsed = await _crypto.generateEd25519();
      final first = _record(parsed).toJson();
      final second = _record(parsed, id: _second, name: 'Other key').toJson();
      final damaged = {...first, 'privateKeyPem': 'damaged'};
      store.setRawValue(
        keysStorageKey,
        jsonEncode(_keys([first, second, damaged])),
      );

      expect((await repository.load()).keys.single.id, _second);
      expect(await repository.getSecretRecord(_first), isNull);
      expect(await repository.getSecretRecord(_second), isNotNull);
    },
  );

  test('vault blocks writes on corruption and distinguishes permanent and transient errors', () async {
    final store = InMemorySecureKeyValueStore();
    final repository = SecureKeyRepository(store: store);
    final record = _record(await _crypto.generateEd25519());
    for (final raw in [
      'unparseable-json-with-private-content',
      '[]',
      jsonEncode({..._keys([]), 'schemaVersion': 2}),
      jsonEncode({..._keys([]), 'quarantined': <String, Object?>{}}),
      jsonEncode({..._keys([]), 'keys': <String, Object?>{}}),
      jsonEncode(
        _keys([
          {'entry': <String, Object?>{}},
        ]),
      ),
    ]) {
      store.setRawValue(keysStorageKey, raw);
      expect((await repository.load()).status, AuthStoreStatus.corrupt);
      await expectLater(
        repository.save(record),
        throwsA(isA<KeyStoreCorruptException>()),
      );
      expect(store.rawValue(keysStorageKey), raw);
    }
    store.simulatedKeyReadErrors[keysStorageKey] = PlatformException(
      code: 'read',
      message: 'BadPaddingException private test material',
    );
    expect((await repository.load()).status, AuthStoreStatus.corrupt);
    await expectLater(
      repository.getSecretRecord(_first),
      throwsA(
        isA<KeyStoreCorruptException>().having(
          (e) => e.toString(),
          'diagnostic',
          isNot(contains('private test material')),
        ),
      ),
    );

    store.simulatedKeyReadErrors[keysStorageKey] = PlatformException(
      code: '-25308',
      details: 'private test material',
    );
    final before = store.rawValue(keysStorageKey);
    expect((await repository.load()).status, AuthStoreStatus.locked);
    await expectLater(
      repository.delete(_first),
      throwsA(isA<KeyStoreUnavailableException>()),
    );
    await expectLater(
      repository.resetCorruptedStore(),
      throwsA(isA<KeyStoreUnavailableException>()),
    );
    expect(store.rawValue(keysStorageKey), before);
    store.simulatedKeyReadErrors.clear();
    expect(await repository.resetCorruptedStore(), isTrue);
    expect((await repository.load()).status, AuthStoreStatus.ready);
    expect(await repository.resetCorruptedStore(), isFalse);
  });

  test(
    'password lookups and snapshots handle valid, missing, and raw quarantine',
    () async {
      final malformed = {
        'raw': [1, true],
      };
      final existingQuarantine = {'machineId': _third, 'value': ''};
      final raw = jsonEncode(
        _passwords(
          {_first: _password, _second: malformed},
          [existingQuarantine],
        ),
      );
      final store = InMemorySecureKeyValueStore({credentialsStorageKey: raw});
      final repository = SecureCredentialRepository(store: store);

      final load = await repository.load();
      expect(load.status, AuthStoreStatus.quarantined);
      expect(load.quarantinedMachineIds, {_second, _third});
      expect(store.rawValue(credentialsStorageKey), raw);
      final found = await repository.getPassword(_first);
      expect(found.kind, CredentialLookupKind.found);
      expect(found.password, _password);
      expect(found.toString(), isNot(contains(_password)));
      expect(
        (await repository.getPassword(_second)).kind,
        CredentialLookupKind.quarantinedForMachine,
      );

      final first = await repository.snapshotRawEntry(_first);
      final second = await repository.snapshotRawEntry(_second);
      expect(first.toString(), isNot(contains(_password)));
      await repository.setPassword(_second, 'replacement');
      expect(
        (await repository.getPassword(_second)).kind,
        CredentialLookupKind.found,
      );
      await repository.deletePassword(_first);
      expect(
        (await repository.getPassword(_first)).kind,
        CredentialLookupKind.missing,
      );
      await repository.restoreRawEntry(_first, first);
      await repository.restoreRawEntry(_second, second);
      final restored = jsonDecode(
        store.rawValue(credentialsStorageKey)!,
      ) as Map<String, Object?>;
      expect(restored['passwords'], {_first: _password});
      expect(restored['quarantined'], [
        existingQuarantine,
        {'machineId': _second, 'value': malformed},
      ]);

      expect(await repository.clearQuarantinedPassword(_second), isTrue);
      expect(await repository.clearQuarantinedPassword(_second), isFalse);
      expect(await repository.deletePassword(_third), isTrue);
      expect(await repository.deletePassword(_third), isFalse);
      expect((await repository.load()).status, AuthStoreStatus.ready);
    },
  );

  test('password vault fails closed on invalid UUIDs, schema, and all-invalid rows', () async {
    final store = InMemorySecureKeyValueStore();
    final repository = SecureCredentialRepository(store: store);
    expect((await repository.load()).status, AuthStoreStatus.ready);
    for (final raw in [
      'broken envelope',
      '[]',
      jsonEncode({..._passwords({}), 'schemaVersion': 2}),
      jsonEncode({..._passwords({}), 'passwords': <Object?>[]}),
      jsonEncode({..._passwords({}), 'quarantined': <String, Object?>{}}),
      jsonEncode(_passwords({_first: 7})),
      jsonEncode(_passwords({_first: _password, 'invalid': _password})),
      jsonEncode(_passwords({_first: _password, '$_second\n': _password})),
      jsonEncode(
        _passwords(
          {_first: _password},
          [
            {'machineId': 'invalid', 'value': 7},
          ],
        ),
      ),
      jsonEncode(
        _passwords(
          {_first: _password},
          [
            {'machineId': _second},
          ],
        ),
      ),
    ]) {
      store.setRawValue(credentialsStorageKey, raw);
      expect((await repository.load()).status, AuthStoreStatus.corrupt);
      expect(
        (await repository.getPassword(_first)).kind,
        CredentialLookupKind.storeCorrupt,
      );
      await expectLater(
        repository.setPassword(_first, _password),
        throwsA(isA<CredentialStoreCorruptException>()),
      );
      expect(store.rawValue(credentialsStorageKey), raw);
    }
    store.simulatedKeyReadErrors[credentialsStorageKey] = PlatformException(
      code: 'BadPaddingException',
      message: _password,
    );
    expect((await repository.load()).status, AuthStoreStatus.corrupt);
    await expectLater(
      repository.snapshotRawEntry(_first),
      throwsA(
        isA<CredentialStoreCorruptException>().having(
          (e) => e.toString(),
          'diagnostic',
          isNot(contains(_password)),
        ),
      ),
    );
    store.simulatedKeyReadErrors[credentialsStorageKey] = PlatformException(
      code: '-25308',
      message: _password,
    );
    final before = store.rawValue(credentialsStorageKey);
    expect((await repository.load()).status, AuthStoreStatus.locked);
    expect(
      (await repository.getPassword(_first)).kind,
      CredentialLookupKind.storeLocked,
    );
    await expectLater(
      repository.deletePassword(_first),
      throwsA(isA<CredentialStoreUnavailableException>()),
    );
    await expectLater(
      repository.resetCorruptedStore(),
      throwsA(isA<CredentialStoreUnavailableException>()),
    );
    expect(store.rawValue(credentialsStorageKey), before);
    store.simulatedKeyReadErrors.clear();
    expect(await repository.resetCorruptedStore(), isTrue);
    expect(
      (await repository.getPassword(_first)).kind,
      CredentialLookupKind.missing,
    );
    expect(await repository.resetCorruptedStore(), isFalse);
  });

  test(
    'RAM cache separates machine passwords, key passphrases, and bypasses',
    () {
      final cache = SessionCredentialCache();
      cache.setMachinePassword(_first, _password);
      cache.setKeyPassphrase(_first, _passphrase);
      cache.bypassDiskPassphrase(_first);
      expect(cache.isNotEmpty, isTrue);
      expect(cache.machinePassword(_first), _password);
      expect(cache.keyPassphrase(_first), _passphrase);
      expect(cache.bypassesDiskPassphrase(_first), isTrue);
      expect(cache.toString(), isNot(contains(_password)));
      expect(cache.toString(), isNot(contains(_passphrase)));
      cache.clearMachinePassword(_first);
      expect(cache.machinePassword(_first), isNull);
      expect(cache.keyPassphrase(_first), _passphrase);
      cache.clear();
      expect(cache.isNotEmpty, isFalse);
      expect(cache.bypassesDiskPassphrase(_first), isFalse);
    },
  );

  group('SessionCredentialCache.secretCount / availabilityChanges', () {
    test('counts machine passwords + key passphrases, not bypass flags', () {
      final cache = SessionCredentialCache();
      expect(cache.secretCount, 0);
      cache.bypassDiskPassphrase(_first);
      expect(cache.secretCount, 0);
      cache.setMachinePassword(_first, _password);
      cache.setKeyPassphrase(_first, _passphrase);
      expect(cache.secretCount, 2);
      cache.setMachinePassword(_first, 'replaced');
      expect(cache.secretCount, 2);
      cache.clearDiskPassphraseBypass(_first);
      expect(cache.secretCount, 2);
      cache.clear();
      expect(cache.secretCount, 0);
    });

    test('emits on every secretCount change: 1 -> 2 -> 1', () async {
      final cache = SessionCredentialCache();
      var emissions = 0;
      final sub = cache.availabilityChanges.listen((_) => emissions++);
      addTearDown(sub.cancel);

      cache.setMachinePassword(_first, _password);
      await Future<void>.delayed(Duration.zero);
      expect(emissions, 1);
      cache.setKeyPassphrase(_second, _passphrase);
      await Future<void>.delayed(Duration.zero);
      expect(emissions, 2, reason: '1 -> 2 is a change, not only empty flips');
      cache.clearMachinePassword(_first);
      await Future<void>.delayed(Duration.zero);
      expect(emissions, 3);
      expect(cache.secretCount, 1);
      // Replacing a value or clearing an absent key changes no count.
      cache.setKeyPassphrase(_second, 'again');
      cache.clearMachinePassword(_third);
      await Future<void>.delayed(Duration.zero);
      expect(emissions, 3);
    });

    test('0 -> 1 emits while a bypass flag is already set', () async {
      final cache = SessionCredentialCache()..bypassDiskPassphrase(_first);
      var emissions = 0;
      final sub = cache.availabilityChanges.listen((_) => emissions++);
      addTearDown(sub.cancel);
      expect(cache.isNotEmpty, isTrue);
      expect(cache.secretCount, 0);

      cache.setKeyPassphrase(_first, _passphrase);
      await Future<void>.delayed(Duration.zero);
      expect(emissions, 1);
      expect(cache.secretCount, 1);
      cache.clearKeyPassphrase(_first);
      await Future<void>.delayed(Duration.zero);
      expect(emissions, 2);
      expect(cache.secretCount, 0);
    });

    test('bypass flags alone never change the secret count', () async {
      final cache = SessionCredentialCache();
      cache.bypassDiskPassphrase(_first);
      expect(cache.secretCount, 0);
      cache.clearKeyPassphrases();
      expect(cache.secretCount, 0);
    });
  });
}
