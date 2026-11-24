import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

void main() {
  const fp1 = 'SHA256:p8PMQFB3BqtPKNcI8JKRZhkiHMlUsmcpDrFgXOtfpHA';
  const fp2 = 'SHA256:WIuONKp/wVZTXrij9QtucqUeR09k1bWjY2PUdX4LZS0';

  group('InMemoryKnownHostStore', () {
    test(
      'maintains globally monotonic nextPinRevision across forget & re-trust',
      () async {
        final store = InMemoryKnownHostStore();
        final p1 = await store.trustFirstUse(
          hostPortKey: 'mac.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: fp1,
        );
        expect(p1.version, 1);

        await store.forgetPin('mac.ts.net:22');
        final p2 = await store.trustFirstUse(
          hostPortKey: 'mac.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: fp2,
        );
        expect(p2.version, 2);
        expect(store.nextPinRevision, 3);
      },
    );

    test(
      'enforces expectedPinVersion and expectedFingerprintSha256 on replacePin',
      () async {
        final store = InMemoryKnownHostStore();
        final p1 = await store.trustFirstUse(
          hostPortKey: 'mac.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: fp1,
        );

        // Duplicate trustFirstUse throws PinVersionConflictException
        await expectLater(
          () => store.trustFirstUse(
            hostPortKey: 'mac.ts.net:22',
            keyType: 'ssh-ed25519',
            fingerprintSha256: fp2,
          ),
          throwsA(
            isA<PinVersionConflictException>().having(
              (e) => e.currentPin,
              'currentPin',
              p1,
            ),
          ),
        );

        // Wrong version throws
        await expectLater(
          () => store.replacePin(
            hostPortKey: 'mac.ts.net:22',
            keyType: 'ssh-ed25519',
            fingerprintSha256: fp2,
            expectedPinVersion: 99,
            expectedFingerprintSha256: fp1,
          ),
          throwsA(isA<PinVersionConflictException>()),
        );

        // Wrong fingerprint throws
        await expectLater(
          () => store.replacePin(
            hostPortKey: 'mac.ts.net:22',
            keyType: 'ssh-ed25519',
            fingerprintSha256: fp2,
            expectedPinVersion: p1.version,
            expectedFingerprintSha256: fp2,
          ),
          throwsA(isA<PinVersionConflictException>()),
        );

        // Matching version + fingerprint succeeds and increments revision
        final replaced = await store.replacePin(
          hostPortKey: 'mac.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256: fp2,
          expectedPinVersion: p1.version,
          expectedFingerprintSha256: fp1,
        );
        expect(replaced.version, 2);
        expect(replaced.fingerprintSha256, fp2);
      },
    );
  });
}
