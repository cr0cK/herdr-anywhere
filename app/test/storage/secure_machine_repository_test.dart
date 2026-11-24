import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';

MachineProfile _machine({
  String id = '11111111-1111-4111-8111-111111111111',
  String name = 'MacBook',
  String host = 'mac.tail1234.ts.net',
  String username = 'alexis',
  bool autoConnect = true,
  DateTime? lastConnectedAt,
}) {
  return MachineProfile(
    id: id,
    name: name,
    host: host,
    port: 22,
    username: username,
    autoConnect: autoConnect,
    createdAt: DateTime.utc(2026, 11, 22, 10, 0),
    lastConnectedAt: lastConnectedAt,
  );
}

final class _DelayedSecureStore implements SecureKeyValueStore {
  final Map<String, String> _data = <String, String>{};
  int readCount = 0;

  @override
  Future<String?> read(String key) async {
    readCount++;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return _data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _data.remove(key);
  }
}

void main() {
  group('FlutterSecureKeyValueStore options', () {
    test(
      'configures resetOnError: false on Android and first_unlock on iOS',
      () {
        final store = FlutterSecureKeyValueStore();
        expect(store.storage.aOptions.toMap()['resetOnError'], 'false');
        expect(
          store.storage.iOptions.accessibility,
          KeychainAccessibility.first_unlock,
        );
      },
    );
  });

  group('SecureMachineRepository CRUD & quarantine preservation', () {
    test('CRUD round-trips with schemaVersion 1 envelope', () async {
      final kv = InMemorySecureKeyValueStore();
      final repo = SecureMachineRepository(store: kv);

      final empty = await repo.load();
      expect(empty.status, MachineStoreStatus.ready);
      expect(empty.machines, isEmpty);
      expect(empty.quarantined, isEmpty);

      final m1 = _machine();
      final save1 = await repo.save(m1);
      expect(save1.previous, isNull);
      expect(save1.saved, m1);

      final m2 = _machine(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Linux Box',
        host: '100.64.0.42',
      );
      await repo.save(m2);

      final raw =
          jsonDecode(kv.rawValue(machinesStorageKey)!) as Map<String, dynamic>;
      expect(raw['schemaVersion'], 1);
      expect((raw['machines'] as List).length, 2);
      expect(raw['quarantined'], isEmpty);

      final loaded = await repo.listMachines();
      expect(loaded, [m1, m2]);
      expect(await repo.getMachine(m1.id), m1);

      final edited = m1.copyWith(name: 'Studio Mac');
      final saveEdit = await repo.save(edited);
      expect(saveEdit.previous, m1);
      expect(saveEdit.saved, edited);

      final connectedAt = DateTime.utc(2026, 11, 24, 9, 30);
      await repo.updateLastConnectedAt(m1.id, connectedAt);
      final afterConnect = await repo.getMachine(m1.id);
      expect(afterConnect?.lastConnectedAt, connectedAt);

      final del = await repo.delete(m1.id);
      expect(del.deleted, afterConnect);
      expect(del.remainingMachines, [m2]);

      final delMissing = await repo.delete(m1.id);
      expect(delMissing.deleted, isNull);
    });

    test('quarantines invalid entries while keeping valid ones and preserves quarantined across writes', () async {
      final valid = _machine();
      final badRecord = <String, dynamic>{
        'id': 'not-a-uuid',
        'name': '',
        'host': 'bad host',
      };
      final priorQuarantined = <String, dynamic>{'legacy': 'corrupt'};

      final kv = InMemorySecureKeyValueStore({
        machinesStorageKey: jsonEncode({
          'schemaVersion': 1,
          'machines': [valid.toJson(), badRecord],
          'quarantined': [priorQuarantined],
        }),
      });
      final repo = SecureMachineRepository(store: kv);

      final loaded = await repo.load();
      expect(loaded.status, MachineStoreStatus.partialError);
      expect(loaded.machines, [valid]);
      expect(loaded.quarantined, [priorQuarantined, badRecord]);
      expect(loaded.isBlocked, isFalse);

      // Subsequent save + lastConnectedAt + delete preserve quarantined untouched.
      final m2 = _machine(
        id: '22222222-2222-4222-8222-222222222222',
        name: 'Box 2',
        host: '100.64.0.20',
      );
      await repo.save(m2);
      await repo.updateLastConnectedAt(
        valid.id,
        DateTime.utc(2026, 11, 24, 12),
      );
      await repo.delete(m2.id);

      final afterWrites = await repo.load();
      expect(afterWrites.status, MachineStoreStatus.partialError);
      expect(afterWrites.machines.single.id, valid.id);
      expect(
        afterWrites.machines.single.lastConnectedAt,
        DateTime.utc(2026, 11, 24, 12),
      );
      expect(afterWrites.quarantined, [priorQuarantined, badRecord]);
    });

    test(
      'serializes concurrent save and updateLastConnectedAt via mutex',
      () async {
        final delayedStore = _DelayedSecureStore();
        final repo = SecureMachineRepository(store: delayedStore);

        final m1 = _machine(id: '11111111-1111-4111-8111-111111111111');
        final m2 = _machine(
          id: '22222222-2222-4222-8222-222222222222',
          name: 'Two',
          host: '100.64.0.2',
        );
        final m3 = _machine(
          id: '33333333-3333-4333-8333-333333333333',
          name: 'Three',
          host: '100.64.0.3',
        );

        final t = DateTime.utc(2026, 11, 24, 14, 0);
        await Future.wait([
          repo.save(m1),
          repo.save(m2),
          repo.save(m3),
          repo.updateLastConnectedAt(m1.id, t),
        ]);

        final all = await repo.listMachines();
        expect(all.length, 3);
        expect(all.firstWhere((m) => m.id == m1.id).lastConnectedAt, t);
      },
    );
  });

  group('SecureMachineRepository corruption & lock error modes', () {
    test('classifies malformed JSON, unsupported schemaVersion, and N>0 with 0 valid as corrupt and blocks writes until reset', () async {
      final payloads = <String>[
        '{not-json',
        '[]',
        jsonEncode({
          'schemaVersion': 2,
          'machines': <Object>[],
          'quarantined': <Object>[],
        }),
        jsonEncode({'schemaVersion': 1, 'machines': 'not-a-list'}),
        jsonEncode({
          'schemaVersion': 1,
          'machines': [
            {'id': 'bad', 'name': ''},
          ],
          'quarantined': <Object>[],
        }),
      ];

      for (final payload in payloads) {
        final kv = InMemorySecureKeyValueStore({machinesStorageKey: payload});
        final repo = SecureMachineRepository(store: kv);

        final loadRes = await repo.load();
        expect(loadRes.status, MachineStoreStatus.corrupt);
        expect(loadRes.isBlocked, isTrue);

        await expectLater(
          () => repo.save(_machine()),
          throwsA(isA<StorageCorruptException>()),
        );
        await expectLater(
          () =>
              repo.updateLastConnectedAt(_machine().id, DateTime.now().toUtc()),
          throwsA(isA<StorageCorruptException>()),
        );
        await expectLater(
          () => repo.delete(_machine().id),
          throwsA(isA<StorageCorruptException>()),
        );
        // Raw corrupted blob must not have been overwritten.
        expect(kv.rawValue(machinesStorageKey), payload);

        await repo.resetCorruptedStore();
        final afterReset = await repo.load();
        expect(afterReset.status, MachineStoreStatus.ready);
        expect(afterReset.machines, isEmpty);
        await repo.save(_machine());
        expect((await repo.listMachines()).length, 1);
      }
    });

    test('maps permanent crypto PlatformExceptions to corrupt', () async {
      final cryptoExceptions = <PlatformException>[
        PlatformException(
          code: 'Exception encountered',
          message: 'Decryption failed',
          details: 'javax.crypto.BadPaddingException: error',
        ),
        PlatformException(
          code: 'Exception encountered',
          message: 'Tag mismatch',
          details: 'javax.crypto.AEADBadTagException',
        ),
        PlatformException(
          code: 'Exception encountered',
          message: 'Key invalidated',
          details:
              'android.security.keystore.KeyPermanentlyInvalidatedException',
        ),
        PlatformException(
          code: 'InvalidKeyException',
          message: 'java.security.InvalidKeyException',
        ),
      ];

      for (final exc in cryptoExceptions) {
        final kv = InMemorySecureKeyValueStore();
        kv.simulatedKeyReadErrors[machinesStorageKey] = exc;
        final repo = SecureMachineRepository(store: kv);

        final loadRes = await repo.load();
        expect(loadRes.status, MachineStoreStatus.corrupt);
        await expectLater(
          () => repo.save(_machine()),
          throwsA(isA<StorageCorruptException>()),
        );
      }
    });

    test('maps transient lock PlatformExceptions (-25308 / errSecInteractionNotAllowed) to locked without wiping', () async {
      final kv = InMemorySecureKeyValueStore();
      final repo = SecureMachineRepository(store: kv);
      final m = _machine();
      await repo.save(m);

      final lockExceptions = <PlatformException>[
        PlatformException(
          code: 'Unexpected security result code',
          message: 'Code: -25308, Message: User interaction is not allowed.',
          details: -25308,
        ),
        PlatformException(
          code: 'errSecInteractionNotAllowed',
          message: 'Keychain locked',
        ),
        PlatformException(
          code: 'Exception encountered',
          message: 'User not authenticated',
          details: 'android.security.keystore.UserNotAuthenticatedException',
        ),
      ];

      for (final exc in lockExceptions) {
        kv.simulatedKeyReadErrors[machinesStorageKey] = exc;
        final loadRes = await repo.load();
        expect(loadRes.status, MachineStoreStatus.locked);
        expect(loadRes.isBlocked, isTrue);

        await expectLater(
          () => repo.save(_machine(id: '22222222-2222-4222-8222-222222222222')),
          throwsA(isA<StorageUnavailableException>()),
        );
        await expectLater(
          () => repo.delete(m.id),
          throwsA(isA<StorageUnavailableException>()),
        );
      }

      // Unlocking restores full access to original data.
      kv.simulatedKeyReadErrors.remove(machinesStorageKey);
      final unlocked = await repo.load();
      expect(unlocked.status, MachineStoreStatus.ready);
      expect(unlocked.machines, [m]);
    });

    test('classifyPlatformException covers corrupt, locked, unknown default, and corrupt-before-init_failed precedence', () {
      expect(
        classifyPlatformException(
          PlatformException(code: 'Unexpected', details: -25308),
        ),
        StoragePlatformErrorKind.unavailable,
      );
      expect(
        classifyPlatformException(
          PlatformException(code: 'errSecInteractionNotAllowed'),
        ),
        StoragePlatformErrorKind.unavailable,
      );
      expect(
        classifyPlatformException(
          PlatformException(code: 'INIT_FAILED', message: 'No context'),
        ),
        StoragePlatformErrorKind.unavailable,
      );
      expect(
        classifyPlatformException(
          PlatformException(code: 'UNKNOWN_TRANSIENT', message: 'weird glitch'),
        ),
        StoragePlatformErrorKind.unavailable,
      );
      expect(
        classifyPlatformException(
          PlatformException(
            code: 'INIT_FAILED',
            message: 'KeyPermanentlyInvalidatedException',
          ),
        ),
        StoragePlatformErrorKind.corrupt,
      );
      expect(
        classifyPlatformException(
          PlatformException(
            code: 'Exception encountered',
            message: 'User authentication required',
            details:
                'android.security.keystore.UserNotAuthenticatedException: '
                'caused by java.security.InvalidKeyException',
          ),
        ),
        StoragePlatformErrorKind.unavailable,
      );
      for (final marker in const [
        'BadPaddingException',
        'AEADBadTagException',
        'KeyPermanentlyInvalidatedException',
        'InvalidKeyException',
        'UnrecoverableKeyException',
        'IllegalBlockSizeException',
        'errSecDecode',
        '-26275',
      ]) {
        expect(
          classifyPlatformException(
            PlatformException(code: 'Exception encountered', details: marker),
          ),
          StoragePlatformErrorKind.corrupt,
          reason: 'Expected $marker to map to corrupt',
        );
      }
    });

    test('write-path PlatformExceptions surface typed errors, reset preserves corrupt blob on failure, and quarantine migration write failure is non-fatal', () async {
      final valid = _machine();
      final bad = <String, dynamic>{'id': 'bad', 'name': ''};
      final kv = InMemorySecureKeyValueStore({
        machinesStorageKey: jsonEncode({
          'schemaVersion': 1,
          'machines': [valid.toJson(), bad],
          'quarantined': <Object?>[],
        }),
      });
      final repo = SecureMachineRepository(store: kv);

      // Transient write error during opportunistic quarantine migration on load()
      // still returns valid machines & quarantined entries in memory.
      kv.simulatedKeyWriteErrors[machinesStorageKey] = PlatformException(
        code: 'errSecInteractionNotAllowed',
      );
      final partial = await repo.load();
      expect(partial.status, MachineStoreStatus.partialError);
      expect(partial.machines, [valid]);
      expect(partial.quarantined, [bad]);

      // Write errors on save / updateLastConnectedAt / delete throw StorageUnavailableException.
      await expectLater(
        () => repo.save(valid.copyWith(name: 'Updated')),
        throwsA(isA<StorageUnavailableException>()),
      );
      await expectLater(
        () => repo.updateLastConnectedAt(valid.id, DateTime.utc(2026, 11, 24)),
        throwsA(isA<StorageUnavailableException>()),
      );
      await expectLater(
        () => repo.delete(valid.id),
        throwsA(isA<StorageUnavailableException>()),
      );

      // Failed resetCorruptedStore does NOT wipe corrupt blob to ready/empty.
      kv.setRawValue(machinesStorageKey, '{corrupt');
      kv.simulatedKeyWriteErrors[machinesStorageKey] = PlatformException(
        code: 'Exception encountered',
        details: 'javax.crypto.AEADBadTagException',
      );
      await expectLater(
        () => repo.resetCorruptedStore(),
        throwsA(isA<StorageCorruptException>()),
      );
      expect(kv.rawValue(machinesStorageKey), '{corrupt');
      expect((await repo.load()).status, MachineStoreStatus.corrupt);
    });

    test('save preserves newer lastConnectedAt and original createdAt across concurrent edits', () async {
      final kv = InMemorySecureKeyValueStore();
      final repo = SecureMachineRepository(store: kv);

      final initial = _machine();
      await repo.save(initial);

      // Form captured stale copy before pool connected and updated lastConnectedAt.
      final staleFormDraft = initial.copyWith(
        name: 'Edited Name',
        createdAt: DateTime.utc(2099, 1, 1),
      );
      final newerConnectedAt = DateTime.utc(2026, 11, 24, 15, 0);
      await repo.updateLastConnectedAt(initial.id, newerConnectedAt);

      final res = await repo.save(staleFormDraft);
      expect(res.saved.name, 'Edited Name');
      expect(res.saved.createdAt, initial.createdAt);
      expect(res.saved.lastConnectedAt, newerConnectedAt);
    });
  });
}
