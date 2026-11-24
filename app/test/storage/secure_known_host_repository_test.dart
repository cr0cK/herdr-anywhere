import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/storage/storage.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

const _fp1 = 'SHA256:p8PMQFB3BqtPKNcI8JKRZhkiHMlUsmcpDrFgXOtfpHA';
const _fp2 = 'SHA256:WIuONKp/wVZTXrij9QtucqUeR09k1bWjY2PUdX4LZS0';
const _fp3 = 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU';

final class _DelayedKvStore implements SecureKeyValueStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> read(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return _entries[key];
  }

  @override
  Future<void> write(String key, String value) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _entries.remove(key);
  }
}

void main() {
  group('SecureKnownHostRepository CRUD, canonicalization & monotonic revision', () {
    test('persists pins, preserves globally monotonic nextPinRevision across forget & cold restart', () async {
      final kv = InMemorySecureKeyValueStore();
      final repo1 = SecureKnownHostRepository(store: kv);

      final empty = await repo1.load();
      expect(empty.status, KnownHostStoreStatus.ready);
      expect(empty.pins, isEmpty);
      expect(empty.nextPinRevision, 1);

      final pin1 = await repo1.trustFirstUse(
        hostPortKey: 'MAC.Tail1234.TS.NET:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp1,
        trustedAt: DateTime.utc(2026, 11, 22, 12, 0),
      );
      expect(pin1.hostPortKey, 'mac.tail1234.ts.net:22');
      expect(pin1.version, 1);

      // Canonical IPv6 lookup & forget.
      final ipv6Pin = await repo1.trustFirstUse(
        hostPortKey: '[FD7A:115C:A1E0:0:0:0:0:1]:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp2,
      );
      expect(ipv6Pin.hostPortKey, '[fd7a:115c:a1e0::1]:22');
      expect(ipv6Pin.version, 2);

      expect(await repo1.forgetPin('mac.tail1234.ts.net:22'), isTrue);
      expect(await repo1.forgetPin('mac.tail1234.ts.net:22'), isFalse);
      expect(await repo1.getPin('mac.tail1234.ts.net:22'), isNull);

      // Simulate cold restart with a fresh repository instance reading same kv store.
      final repo2 = SecureKnownHostRepository(store: kv);
      final loaded = await repo2.load();
      expect(loaded.nextPinRevision, 3);
      expect(loaded.pins, [ipv6Pin]);

      final reTrusted = await repo2.trustFirstUse(
        hostPortKey: 'mac.tail1234.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp3,
      );
      expect(reTrusted.version, 3);
      expect(await repo2.getPin('[FD7A:115C:A1E0::1]:22'), ipv6Pin);
    });

    test('enforces expectedPinVersion and expectedFingerprintSha256 on replacePin and serializes races', () async {
      final kv = _DelayedKvStore();
      final repo = SecureKnownHostRepository(store: kv);

      // Concurrent trustFirstUse race: first wins, second gets PinVersionConflictException.
      final f1 = repo.trustFirstUse(
        hostPortKey: 'mac.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp1,
      );
      final f2 = repo.trustFirstUse(
        hostPortKey: 'mac.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp2,
      );

      final winner = await f1;
      expect(winner.version, 1);
      await expectLater(
        f2,
        throwsA(
          isA<PinVersionConflictException>().having(
            (e) => e.currentPin,
            'currentPin',
            winner,
          ),
        ),
      );

      // Wrong version fails.
      await expectLater(
        () => repo.replacePin(
          hostPortKey: 'mac.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp2,
          expectedPinVersion: 99,
          expectedFingerprintSha256: _fp1,
        ),
        throwsA(isA<PinVersionConflictException>()),
      );

      // Wrong fingerprint fails.
      await expectLater(
        () => repo.replacePin(
          hostPortKey: 'mac.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp2,
          expectedPinVersion: winner.version,
          expectedFingerprintSha256: _fp2,
        ),
        throwsA(isA<PinVersionConflictException>()),
      );

      // Matching version + fingerprint succeeds and increments revision.
      final replaced = await repo.replacePin(
        hostPortKey: 'mac.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp2,
        expectedPinVersion: winner.version,
        expectedFingerprintSha256: _fp1,
      );
      expect(replaced.version, 2);
      expect(replaced.fingerprintSha256, _fp2);

      // Missing pin (after forget) fails replacePin with currentPin: null.
      expect(await repo.forgetPin('mac.ts.net:22'), isTrue);
      await expectLater(
        () => repo.replacePin(
          hostPortKey: 'mac.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp3,
          expectedPinVersion: replaced.version,
          expectedFingerprintSha256: _fp2,
        ),
        throwsA(
          isA<PinVersionConflictException>().having(
            (e) => e.currentPin,
            'currentPin',
            isNull,
          ),
        ),
      );

      // Re-trusting after forget assigns monotonic version 3; stale replacePin
      // with version 2 (even with matching fingerprint) fails with version 3!
      final reTrusted = await repo.trustFirstUse(
        hostPortKey: 'mac.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp2,
      );
      expect(reTrusted.version, 3);
      await expectLater(
        () => repo.replacePin(
          hostPortKey: 'mac.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp3,
          expectedPinVersion: replaced.version,
          expectedFingerprintSha256: _fp2,
        ),
        throwsA(
          isA<PinVersionConflictException>().having(
            (e) => e.currentPin,
            'currentPin',
            reTrusted,
          ),
        ),
      );
    });
  });

  group('SecureKnownHostRepository fail-closed quarantine, corruption & lock modes', () {
    test('quarantines corrupt pin with parseable hostPortKey, blocks only that host, and allows clearCorruptPin', () async {
      final goodPin = KnownHostPin(
        hostPortKey: 'good.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp1,
        version: 1,
        trustedAt: DateTime.utc(2026, 11, 22),
      );
      final corruptPin = <String, dynamic>{
        'hostPortKey': 'BAD.ts.net:22',
        'keyType': 'ssh-ed25519',
        'fingerprintSha256': 'SHA256:corrupt',
        'version': 2,
        'trustedAt': '2026-11-22T00:00:00.000Z',
      };

      final kv = InMemorySecureKeyValueStore({
        knownHostsStorageKey: jsonEncode({
          'schemaVersion': 1,
          'nextPinRevision': 3,
          'pins': [goodPin.toJson(), corruptPin],
          'quarantined': <Object?>[],
        }),
      });
      final repo = SecureKnownHostRepository(store: kv);

      final loaded = await repo.load();
      expect(loaded.status, KnownHostStoreStatus.partialQuarantine);
      expect(loaded.pins, [goodPin]);
      expect(loaded.quarantinedHostPortKeys, {'bad.ts.net:22'});
      expect(await repo.hasPinOrQuarantined('bad.ts.net:22'), isTrue);
      expect(await repo.hasPinOrQuarantined('good.ts.net:22'), isTrue);
      expect(await repo.hasPinOrQuarantined('other.ts.net:22'), isFalse);

      // Other hosts remain fully operational while quarantined host fails closed.
      expect(await repo.getPin('good.ts.net:22'), goodPin);
      expect(await repo.getPin('other.ts.net:22'), isNull);
      final otherPin = await repo.trustFirstUse(
        hostPortKey: 'other.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp2,
      );
      expect(otherPin.version, 3);

      await expectLater(
        () => repo.getPin('bad.ts.net:22'),
        throwsA(
          isA<KnownHostStoreCorruptException>()
              .having(
                (e) => e.affectedHostPortKey,
                'affectedHostPortKey',
                'bad.ts.net:22',
              )
              .having(
                (e) => e.isWholeBlobCorrupt,
                'isWholeBlobCorrupt',
                isFalse,
              ),
        ),
      );
      await expectLater(
        () => repo.trustFirstUse(
          hostPortKey: 'bad.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp3,
        ),
        throwsA(isA<KnownHostStoreCorruptException>()),
      );

      // Clear corrupt pin -> preserves good/other pins & monotonic revision, unlocks bad.ts.net:22.
      expect(await repo.clearCorruptPin('bad.ts.net:22'), isTrue);
      expect(await repo.clearCorruptPin('bad.ts.net:22'), isFalse);
      expect(await repo.getPin('bad.ts.net:22'), isNull);
      final newBadPin = await repo.trustFirstUse(
        hostPortKey: 'bad.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp3,
      );
      expect(newBadPin.version, 4);
      expect(await repo.getPin('good.ts.net:22'), goodPin);
      expect(await repo.getPin('other.ts.net:22'), otherPin);
    });

    test('fails closed as whole-blob corrupt on unparseable hostPortKey, bad JSON/schema, or crypto PlatformException until resetCorruptedKnownHosts', () async {
      final goodPin = KnownHostPin(
        hostPortKey: 'good.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp1,
        version: 1,
        trustedAt: DateTime.utc(2026, 11, 22),
      );

      final corruptPayloads = <String>[
        'corrupt-json',
        jsonEncode({
          'schemaVersion': 99,
          'nextPinRevision': 1,
          'pins': <Object>[],
        }),
        jsonEncode({
          'schemaVersion': 1,
          'nextPinRevision': 0,
          'pins': <Object>[],
        }),
        jsonEncode({
          'schemaVersion': 1,
          'nextPinRevision': 2,
          'pins': [
            goodPin.toJson(),
            {'keyType': 'ssh-ed25519', 'fingerprintSha256': 'bad'},
          ],
        }),
        jsonEncode({
          'schemaVersion': 1,
          'nextPinRevision': 2,
          'pins': [goodPin.toJson()],
          'quarantined': [
            {'noHostPortKey': true},
          ],
        }),
        // §6: N > 0 pin records with 0 valid -> whole-blob corrupt even with parseable hostPortKey.
        jsonEncode({
          'schemaVersion': 1,
          'nextPinRevision': 2,
          'pins': [
            {
              'hostPortKey': 'bad.ts.net:22',
              'keyType': 'ssh-ed25519',
              'fingerprintSha256': 'invalid',
              'version': 1,
              'trustedAt': '2026-11-22T00:00:00.000Z',
            },
          ],
        }),
      ];

      for (final payload in corruptPayloads) {
        final kv = InMemorySecureKeyValueStore({knownHostsStorageKey: payload});
        final repo = SecureKnownHostRepository(store: kv);

        final loadRes = await repo.load();
        expect(loadRes.status, KnownHostStoreStatus.corrupt);
        expect(loadRes.isWholeBlobCorrupt, isTrue);

        await expectLater(
          () => repo.getPin('good.ts.net:22'),
          throwsA(
            isA<KnownHostStoreCorruptException>().having(
              (e) => e.isWholeBlobCorrupt,
              'isWholeBlobCorrupt',
              isTrue,
            ),
          ),
        );
        await expectLater(
          () => repo.trustFirstUse(
            hostPortKey: 'new.ts.net:22',
            keyType: 'ssh-ed25519',
            fingerprintSha256: _fp2,
          ),
          throwsA(isA<KnownHostStoreCorruptException>()),
        );
        await expectLater(
          () => repo.forgetPin('good.ts.net:22'),
          throwsA(isA<KnownHostStoreCorruptException>()),
        );

        await repo.resetCorruptedKnownHosts();
        final afterReset = await repo.load();
        expect(afterReset.status, KnownHostStoreStatus.ready);
        expect(afterReset.pins, isEmpty);
      }

      // Permanent crypto PlatformException fails closed too.
      final kvCrypto = InMemorySecureKeyValueStore();
      kvCrypto.simulatedKeyReadErrors[knownHostsStorageKey] = PlatformException(
        code: 'Exception encountered',
        message: 'AEAD tag mismatch',
        details: 'javax.crypto.AEADBadTagException',
      );
      final cryptoRepo = SecureKnownHostRepository(store: kvCrypto);
      expect((await cryptoRepo.load()).status, KnownHostStoreStatus.corrupt);
      await expectLater(
        () => cryptoRepo.getPin('any.ts.net:22'),
        throwsA(isA<KnownHostStoreCorruptException>()),
      );
    });

    test('fails closed with KnownHostStoreUnavailableException on -25308 lock and preserves pins on unlock', () async {
      final kv = InMemorySecureKeyValueStore();
      final repo = SecureKnownHostRepository(store: kv);
      final pin = await repo.trustFirstUse(
        hostPortKey: 'mac.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp1,
      );

      kv.simulatedKeyReadErrors[knownHostsStorageKey] = PlatformException(
        code: 'Unexpected security result code',
        message: 'Code: -25308, Message: User interaction is not allowed.',
        details: -25308,
      );

      final lockedLoad = await repo.load();
      expect(lockedLoad.status, KnownHostStoreStatus.locked);
      expect(lockedLoad.isLocked, isTrue);

      await expectLater(
        () => repo.getPin('mac.ts.net:22'),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      await expectLater(
        () => repo.trustFirstUse(
          hostPortKey: 'new.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp2,
        ),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      await expectLater(
        () => repo.forgetPin('mac.ts.net:22'),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );

      kv.simulatedKeyReadErrors.remove(knownHostsStorageKey);
      expect(await repo.getPin('mac.ts.net:22'), pin);
    });

    test('write-path PlatformExceptions fail closed and failed reset preserves corrupt blob', () async {
      final goodPin = KnownHostPin(
        hostPortKey: 'good.ts.net:22',
        keyType: 'ssh-ed25519',
        fingerprintSha256: _fp1,
        version: 1,
        trustedAt: DateTime.utc(2026, 11, 22),
      );
      final corruptPin = <String, dynamic>{
        'hostPortKey': 'bad.ts.net:22',
        'keyType': 'ssh-ed25519',
        'fingerprintSha256': 'invalid',
        'version': 2,
        'trustedAt': '2026-11-22T00:00:00.000Z',
      };
      final kv = InMemorySecureKeyValueStore({
        knownHostsStorageKey: jsonEncode({
          'schemaVersion': 1,
          'nextPinRevision': 3,
          'pins': [goodPin.toJson(), corruptPin],
        }),
      });
      final repo = SecureKnownHostRepository(store: kv);

      // Opportunistic quarantine flush write error on load() still quarantines
      // bad host and lets valid host read cleanly.
      kv.simulatedKeyWriteErrors[knownHostsStorageKey] = PlatformException(
        code: 'Unexpected security result code',
        details: -25308,
      );
      final partial = await repo.load();
      expect(partial.status, KnownHostStoreStatus.partialQuarantine);
      expect(partial.quarantinedHostPortKeys, {'bad.ts.net:22'});
      expect(await repo.getPin('good.ts.net:22'), goodPin);

      // Write errors on mutations throw KnownHostStoreUnavailableException.
      await expectLater(
        () => repo.trustFirstUse(
          hostPortKey: 'new.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp2,
        ),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      await expectLater(
        () => repo.replacePin(
          hostPortKey: 'good.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: _fp2,
          expectedPinVersion: 1,
          expectedFingerprintSha256: _fp1,
        ),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );
      await expectLater(
        () => repo.forgetPin('good.ts.net:22'),
        throwsA(isA<KnownHostStoreUnavailableException>()),
      );

      // Failed resetCorruptedKnownHosts does NOT leave store empty/ready.
      kv.setRawValue(knownHostsStorageKey, '{corrupt');
      kv.simulatedKeyWriteErrors[knownHostsStorageKey] = PlatformException(
        code: 'Exception encountered',
        details: 'javax.crypto.BadPaddingException',
      );
      await expectLater(
        () => repo.resetCorruptedKnownHosts(),
        throwsA(
          isA<KnownHostStoreCorruptException>().having(
            (e) => e.isWholeBlobCorrupt,
            'isWholeBlobCorrupt',
            isTrue,
          ),
        ),
      );
      expect(kv.rawValue(knownHostsStorageKey), '{corrupt');
      expect((await repo.load()).status, KnownHostStoreStatus.corrupt);
    });
  });
}
