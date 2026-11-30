import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/models/models.dart';

void main() {
  group('MachineProfile validation & serialization', () {
    final legacy = <String, Object>{
      'id': '550e8400-e29b-41d4-a716-446655440000',
      'name': 'Host',
      'host': '192.168.1.10',
      'port': 22,
      'username': 'dev',
      'authMode': 'tailscaleSsh',
      'createdAt': '2026-11-22T12:00:00.000Z',
      'autoConnect': true,
    };

    test('existing Tailscale JSON keeps its shape and port restriction', () {
      final profile = MachineProfile.fromJson(legacy);
      expect(profile.toJson(), legacy);
      expect(profile.hostWarningHint, tailscaleHostWarningHint);
      expect(profile.keyId, isNull);
      expect(profile.rememberPassword, isTrue);
      expect(() => profile.copyWith(port: 23), throwsFormatException);
      expect(
        () => profile.copyWith(keyId: MachineProfile.generateUuidV4),
        throwsFormatException,
      );
    });

    test('password policy defaults to remember and is stored only for password auth', () {
      final profile = MachineProfile.fromJson({
        ...legacy,
        'authMode': 'password',
        'port': 1,
      });
      expect(profile.hostWarningHint, isNull);
      expect(profile.rememberPassword, isTrue);
      expect(profile.toJson()['rememberPassword'], isTrue);
      expect(profile.toJson(), isNot(contains('keyId')));
      final ask = profile.copyWith(port: 65535, rememberPassword: false);
      expect(MachineProfile.fromJson(ask.toJson()), ask);
      expect(ask.toJson()['rememberPassword'], isFalse);
      expect(
        ask.copyWith(authMode: AuthMode.tailscaleSsh, port: 22).toJson(),
        isNot(contains('rememberPassword')),
      );
      expect(
        () => MachineProfile.fromJson({
          ...profile.toJson(),
          'rememberPassword': 1,
        }),
        throwsFormatException,
      );
      expect(
        () => profile.copyWith(keyId: MachineProfile.generateUuidV4),
        throwsFormatException,
      );
      for (final port in [0, 65536]) {
        expect(() => profile.copyWith(port: port), throwsFormatException);
      }
    });

    test(
      'private-key profiles require a UUID v4 and support classic SSH ports',
      () {
        final keyId = MachineProfile.generateUuidV4();
        final row = {...legacy, 'authMode': 'privateKey', 'port': 2222};
        for (final invalid in [
          null,
          1,
          '550e8400-e29b-11d4-a716-446655440000',
          '$keyId\n',
        ]) {
          expect(
            () => MachineProfile.fromJson({...row, 'keyId': invalid}),
            throwsFormatException,
          );
        }
        final profile = MachineProfile.fromJson({...row, 'keyId': keyId});
        expect(profile.hostWarningHint, isNull);
        expect(profile.toJson(), {...row, 'keyId': keyId});
        expect(profile.copyWith(port: 1).port, 1);
        expect(profile.copyWith(port: 65535).port, 65535);
        for (final port in [0, 65536]) {
          expect(() => profile.copyWith(port: port), throwsFormatException);
        }
        expect(
          () => profile.copyWith(authMode: AuthMode.password),
          throwsFormatException,
        );
        expect(
          profile
              .copyWith(authMode: AuthMode.password, keyId: () => null)
              .keyId,
          isNull,
        );
      },
    );

    test('generates valid UUID v4 identifiers', () {
      final id = MachineProfile.generateUuidV4();
      expect(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ).hasMatch(id),
        isTrue,
      );
    });

    test('accepts valid MagicDNS hostname, IPv4, and bracketed/bare IPv6', () {
      final dns = MachineProfile.validated(
        name: '  MacBook Pro  ',
        host: '  macbook.tail1234.ts.net ',
        username: ' alice ',
      );
      expect(dns.name, 'MacBook Pro');
      expect(dns.host, 'macbook.tail1234.ts.net');
      expect(dns.username, 'alice');
      expect(dns.port, 22);
      expect(dns.authMode, AuthMode.tailscaleSsh);
      expect(dns.autoConnect, isTrue);
      expect(dns.hostWarningHint, isNull);
      expect(dns.hostPortKey, 'macbook.tail1234.ts.net:22');

      final ipv6Bracketed = MachineProfile.validated(
        name: 'Linux Box',
        host: '[FD7A:115C:A1E0:0000:0000:0000:0000:0001]',
        username: 'dev',
      );
      expect(ipv6Bracketed.host, 'FD7A:115C:A1E0:0000:0000:0000:0000:0001');
      expect(ipv6Bracketed.hostPortKey, '[fd7a:115c:a1e0::1]:22');
      expect(ipv6Bracketed.hostWarningHint, isNull);
    });

    test(
      'computes Tailscale IP range non-blocking warning hints accurately',
      () {
        expect(parseAndValidateHost('100.64.0.0').warningHint, isNull);
        expect(parseAndValidateHost('100.127.255.255').warningHint, isNull);
        expect(
          parseAndValidateHost('100.63.255.255').warningHint,
          tailscaleHostWarningHint,
        );
        expect(
          parseAndValidateHost('100.128.0.0').warningHint,
          tailscaleHostWarningHint,
        );
        expect(
          parseAndValidateHost('192.168.1.10').warningHint,
          tailscaleHostWarningHint,
        );
        expect(parseAndValidateHost('fd7a:115c:a1e0::42').warningHint, isNull);
        expect(
          parseAndValidateHost('fd7a:115c:a1e1::42').warningHint,
          tailscaleHostWarningHint,
        );
        expect(
          parseAndValidateHost('::1').warningHint,
          tailscaleHostWarningHint,
        );
      },
    );

    test('rejects invalid hosts (schemes, /, @, :port, malformed IPv4, whitespace, >253)', () {
      const invalidHosts = <String>[
        '',
        '   ',
        'ssh://macbook.ts.net',
        'https://macbook.ts.net',
        'macbook/path',
        'user@macbook.ts.net',
        'macbook.ts.net:22',
        '100.64.0.1:22',
        '[fd7a:115c:a1e0::1]:22',
        '[not-an-ipv6]',
        'mac book',
        'mac\nbook',
        '999.999.999.999',
        '100.64.1',
        '-bad.host',
        'bad..host',
      ];
      for (final h in invalidHosts) {
        expect(
          () =>
              MachineProfile.validated(name: 'Test', host: h, username: 'dev'),
          throwsA(
            isA<ModelValidationException>().having(
              (e) => e.field,
              'field',
              'host',
            ),
          ),
          reason: 'Host "$h" should be rejected',
        );
      }

      expect(
        () => MachineProfile.validated(
          name: 'Test',
          host: 'a' * 254,
          username: 'dev',
        ),
        throwsA(isA<ModelValidationException>()),
      );
    });

    test('rejects invalid id, whitespace-padded id, invalid dates, port != 22 in copyWith, and defaults autoConnect', () {
      expect(
        () => MachineProfile.validated(
          id: 'not-a-uuid',
          name: 'Test',
          host: 'macbook.ts.net',
          username: 'dev',
        ),
        throwsA(
          isA<ModelValidationException>().having((e) => e.field, 'field', 'id'),
        ),
      );
      expect(
        () => MachineProfile.fromJson({
          'id': ' 550e8400-e29b-41d4-a716-446655440000 ',
          'name': 'Test',
          'host': 'macbook.ts.net',
          'port': 22,
          'username': 'dev',
          'authMode': 'tailscaleSsh',
          'createdAt': '2026-11-22T12:00:00Z',
        }),
        throwsA(
          isA<ModelValidationException>().having((e) => e.field, 'field', 'id'),
        ),
      );

      // Omitted autoConnect defaults to true; explicit null is rejected; invalid dates rejected.
      final omittedAuto = MachineProfile.fromJson({
        'id': '550e8400-e29b-41d4-a716-446655440000',
        'name': 'Test',
        'host': 'macbook.ts.net',
        'port': 22,
        'username': 'dev',
        'authMode': 'tailscaleSsh',
        'createdAt': '2026-11-22T12:00:00Z',
      });
      expect(omittedAuto.autoConnect, isTrue);

      expect(
        () => MachineProfile.fromJson({
          'id': '550e8400-e29b-41d4-a716-446655440000',
          'name': 'Test',
          'host': 'macbook.ts.net',
          'port': 22,
          'username': 'dev',
          'authMode': 'tailscaleSsh',
          'autoConnect': null,
          'createdAt': '2026-11-22T12:00:00Z',
        }),
        throwsFormatException,
      );
      for (final badDate in [
        '2026-02-30T00:00:00Z',
        '2026-11-22T12:00:00',
        '2026-11-22T12:00:00+00:60',
        '2026-11-22T12:00:00+24:00',
        '9999-12-31T23:00:00-02:00',
      ]) {
        expect(
          () => MachineProfile.fromJson({
            'id': '550e8400-e29b-41d4-a716-446655440000',
            'name': 'Test',
            'host': 'macbook.ts.net',
            'port': 22,
            'username': 'dev',
            'authMode': 'tailscaleSsh',
            'createdAt': badDate,
          }),
          throwsA(isA<ModelValidationException>()),
          reason: 'Date "$badDate" should be rejected',
        );
      }
      expect(
        () => MachineProfile.validated(
          name: 'Test',
          host: 'macbook.ts.net',
          username: 'dev',
          createdAt: DateTime.utc(10000),
        ),
        throwsA(isA<ModelValidationException>()),
      );
      expect(
        () => MachineProfile.validated(
          name: 'Test',
          host: 'macbook.ts.net',
          username: 'dev',
          lastConnectedAt: DateTime.utc(10000),
        ),
        throwsA(isA<ModelValidationException>()),
      );
      expect(
        () => MachineProfile.validated(
          name: 'Test',
          host: 'macbook.ts.net',
          username: 'dev',
        ).copyWith(lastConnectedAt: () => DateTime.utc(-1)),
        throwsA(isA<ModelValidationException>()),
      );
      for (final edgeUtc in [
        DateTime.utc(0),
        DateTime.utc(9999, 12, 31, 23, 59, 59),
      ]) {
        final edgeProfile = MachineProfile.validated(
          name: 'Test',
          host: 'macbook.ts.net',
          username: 'dev',
          createdAt: edgeUtc,
          lastConnectedAt: edgeUtc,
        );
        expect(MachineProfile.fromJson(edgeProfile.toJson()), edgeProfile);
      }
      // Lowercase 't' RFC 3339 separator is normalized and parsed cleanly.
      final lowerT = MachineProfile.fromJson({
        'id': '550e8400-e29b-41d4-a716-446655440000',
        'name': 'Test',
        'host': 'macbook.ts.net',
        'port': 22,
        'username': 'dev',
        'authMode': 'tailscaleSsh',
        'createdAt': '2026-11-22t12:00:00z',
      });
      expect(lowerT.createdAt, DateTime.utc(2026, 11, 22, 12));
      expect(
        () => KnownHostPin(
          hostPortKey: 'macbook.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256:
              'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
          version: 1,
          trustedAt: DateTime.utc(-1),
        ),
        throwsA(isA<ModelValidationException>()),
      );
      expect(
        () => KnownHostPin(
          hostPortKey: 'macbook.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256:
              'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
          version: 1,
          trustedAt: DateTime.utc(10000),
        ),
        throwsA(isA<ModelValidationException>()),
      );
      for (final edgeUtc in [
        DateTime.utc(0),
        DateTime.utc(9999, 12, 31, 23, 59, 59),
      ]) {
        final edgePin = KnownHostPin(
          hostPortKey: 'macbook.ts.net:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256:
              'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
          version: 1,
          trustedAt: edgeUtc,
        );
        expect(KnownHostPin.fromJson(edgePin.toJson()), edgePin);
      }

      expect(
        () => MachineProfile.validated(
          name: 'Test',
          host: 'macbook.ts.net',
          port: 2222,
          username: 'dev',
          authMode: AuthMode.tailscaleSsh,
        ),
        throwsA(
          isA<ModelValidationException>().having(
            (e) => e.field,
            'field',
            'port',
          ),
        ),
      );

      final valid = MachineProfile.validated(
        id: '550E8400-E29B-41D4-A716-446655440000',
        name: 'Test',
        host: 'macbook.ts.net',
        username: 'dev',
      );
      expect(
        () => valid.copyWith(port: 2222),
        throwsA(
          isA<ModelValidationException>().having(
            (e) => e.field,
            'field',
            'port',
          ),
        ),
      );

      final upperIdProfile = MachineProfile(
        id: '550E8400-E29B-41D4-A716-446655440000',
        name: 'Test',
        host: 'macbook.ts.net',
        username: 'dev',
        createdAt: DateTime.utc(2026, 11, 22),
      );
      final loadedUpper = MachineProfile.fromJson(upperIdProfile.toJson());
      expect(loadedUpper.id, '550E8400-E29B-41D4-A716-446655440000');
      expect(
        loadedUpper.validated().id,
        '550E8400-E29B-41D4-A716-446655440000',
      );
      expect(
        upperIdProfile.copyWith(name: 'Renamed').id,
        '550E8400-E29B-41D4-A716-446655440000',
      );
      expect(
        () => MachineProfile(
          id: 'bad-id',
          name: 'Test',
          host: 'macbook.ts.net',
          username: 'dev',
          createdAt: DateTime.utc(2026, 11, 22),
        ),
        throwsA(
          isA<ModelValidationException>().having((e) => e.field, 'field', 'id'),
        ),
      );
      expect(
        () => MachineProfile(
          id: '550e8400-e29b-41d4-a716-446655440000',
          name: 'Test',
          host: 'macbook.ts.net',
          port: 2222,
          username: 'dev',
          createdAt: DateTime.utc(2026, 11, 22),
        ),
        throwsA(
          isA<ModelValidationException>().having(
            (e) => e.field,
            'field',
            'port',
          ),
        ),
      );
    });

    test('validates sessionName including . and .. rejection', () {
      expect(validateSessionName(null), isNull);
      expect(validateSessionName(''), isNull);
      expect(validateSessionName('work-1.2_a'), 'work-1.2_a');

      for (final bad in ['.', '..', '...', 'bad/name', 'bad name', 'a' * 65]) {
        expect(
          () => validateSessionName(bad),
          throwsA(
            isA<ModelValidationException>().having(
              (e) => e.field,
              'field',
              'sessionName',
            ),
          ),
          reason: 'sessionName "$bad" should be rejected',
        );
      }
    });

    test('validates customSocketPath prefix and control characters', () {
      expect(validateCustomSocketPath(null), isNull);
      expect(validateCustomSocketPath(''), isNull);
      expect(validateCustomSocketPath('/tmp/herdr.sock'), '/tmp/herdr.sock');
      expect(
        validateCustomSocketPath('~/.config/herdr.sock'),
        '~/.config/herdr.sock',
      );

      for (final bad in [
        'relative/herdr.sock',
        '~user/herdr.sock',
        '/tmp/a\nb',
        '/tmp/a\rb',
        '/tmp/a\x00b',
      ]) {
        expect(
          () => validateCustomSocketPath(bad),
          throwsA(
            isA<ModelValidationException>().having(
              (e) => e.field,
              'field',
              'customSocketPath',
            ),
          ),
          reason: 'customSocketPath "$bad" should be rejected',
        );
      }
    });

    test('validates name and username bounds & characters', () {
      expect(
        () =>
            MachineProfile.validated(name: '   ', host: 'box', username: 'dev'),
        throwsA(
          isA<ModelValidationException>().having(
            (e) => e.field,
            'field',
            'name',
          ),
        ),
      );
      expect(
        () => MachineProfile.validated(
          name: 'a' * 65,
          host: 'box',
          username: 'dev',
        ),
        throwsA(
          isA<ModelValidationException>().having(
            (e) => e.field,
            'field',
            'name',
          ),
        ),
      );
      expect(
        () => MachineProfile.validated(
          name: 'Box',
          host: 'box',
          username: 'bad user',
        ),
        throwsA(
          isA<ModelValidationException>().having(
            (e) => e.field,
            'field',
            'username',
          ),
        ),
      );
      for (final badUser in [
        'bad\u0085user',
        'bad\u009Buser',
        'bad\x00user',
        '\u0085user',
        'user\u0085',
      ]) {
        expect(
          () => MachineProfile.validated(
            name: 'Box',
            host: 'box',
            username: badUser,
          ),
          throwsA(
            isA<ModelValidationException>().having(
              (e) => e.field,
              'field',
              'username',
            ),
          ),
          reason: 'Username with control char should be rejected',
        );
      }
      for (final edgeChar in ['\u0085', '\u009B']) {
        expect(
          () => MachineProfile.validated(
            name: '${edgeChar}Box',
            host: 'box',
            username: 'dev',
          ),
          throwsA(
            isA<ModelValidationException>().having(
              (e) => e.field,
              'field',
              'name',
            ),
          ),
        );
        expect(
          () => MachineProfile.validated(
            name: 'Box',
            host: 'box$edgeChar',
            username: 'dev',
          ),
          throwsA(
            isA<ModelValidationException>().having(
              (e) => e.field,
              'field',
              'host',
            ),
          ),
        );
      }
    });

    test('round-trips MachineProfile JSON with UTC timestamps', () {
      final profile = MachineProfile.validated(
        id: '550e8400-e29b-41d4-a716-446655440000',
        name: 'Workstation',
        host: 'workstation.tailnet.ts.net',
        username: 'alexis',
        sessionName: 'main',
        customSocketPath: '~/.config/herdr/herdr.sock',
        autoConnect: false,
        createdAt: DateTime.utc(2026, 11, 22, 12, 30),
        lastConnectedAt: DateTime.utc(2026, 11, 22, 13, 0),
      );
      final json = profile.toJson();
      expect(json['authMode'], 'tailscaleSsh');
      expect(json['port'], 22);
      expect(MachineProfile.fromJson(json), profile);
    });
  });

  group('KnownHostPin & canonical hostPortKey formatting', () {
    test('formats canonical lowercase hostPortKey for DNS, IPv4, and RFC 5952 IPv6', () {
      expect(
        KnownHostPin.formatKey('MacBook.Tail1234.TS.Net', 22),
        'macbook.tail1234.ts.net:22',
      );
      expect(KnownHostPin.formatKey('100.64.0.1', 22), '100.64.0.1:22');
      expect(
        KnownHostPin.formatKey('FD7A:115C:A1E0:0000:0000:0000:0000:0001', 22),
        '[fd7a:115c:a1e0::1]:22',
      );
      expect(KnownHostPin.formatKey('[0:0:0:0:0:0:0:1]', 22), '[::1]:22');
      // RFC 5952: longest run compressed (leftmost on tie), single zero NOT compressed.
      expect(
        KnownHostPin.formatKey('2001:db8:0:0:1:0:0:1', 22),
        '[2001:db8::1:0:0:1]:22',
      );
      expect(
        KnownHostPin.formatKey('2001:db8:0:1:1:1:1:1', 22),
        '[2001:db8:0:1:1:1:1:1]:22',
      );
    });

    test(
      'validates KnownHostPin JSON, matches(), and tryExtractHostPortKey()',
      () {
        final pin = KnownHostPin.validated(
          hostPortKey: '[FD7A:115C:A1E0:0:0:0:0:1]:22',
          keyType: 'ssh-ed25519',
          fingerprintSha256:
              'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
          version: 3,
          trustedAt: DateTime.utc(2026, 11, 22, 10, 0),
        );
        expect(pin.hostPortKey, '[fd7a:115c:a1e0::1]:22');
        expect(
          pin.matches(
            'ssh-ed25519',
            'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
          ),
          isTrue,
        );
        expect(pin.matches('ssh-rsa', pin.fingerprintSha256), isFalse);
        expect(pin.matches('ssh-ed25519 ', pin.fingerprintSha256), isFalse);
        expect(
          pin.matches('ssh-ed25519', ' ${pin.fingerprintSha256}'),
          isFalse,
        );
        expect(KnownHostPin.fromJson(pin.toJson()), pin);

        expect(
          () => KnownHostPin(
            hostPortKey: 'host.ts.net:22',
            keyType: 'ssh-ed25519 ',
            fingerprintSha256:
                'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
            version: 1,
            trustedAt: DateTime.utc(2026),
          ),
          throwsA(isA<ModelValidationException>()),
        );
        expect(
          () => KnownHostPin(
            hostPortKey: 'host.ts.net:22',
            keyType: 'ssh-ed25519',
            fingerprintSha256:
                ' SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
            version: 1,
            trustedAt: DateTime.utc(2026),
          ),
          throwsA(isA<ModelValidationException>()),
        );

        // Padded, short, non-canonical trailing bits, or unbracketed IPv6 rejected.
        for (final badFp in [
          'SHA256:a',
          'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=',
          'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFV', // last base64 char has non-zero trailing bits
        ]) {
          expect(
            () => KnownHostPin.validated(
              hostPortKey: 'host.ts.net:22',
              keyType: 'ssh-ed25519',
              fingerprintSha256: badFp,
              version: 1,
              trustedAt: DateTime.utc(2026),
            ),
            throwsA(isA<ModelValidationException>()),
            reason: 'Fingerprint "$badFp" should be rejected',
          );
          expect(
            () => KnownHostPin(
              hostPortKey: 'host.ts.net:22',
              keyType: 'ssh-ed25519',
              fingerprintSha256: badFp,
              version: 1,
              trustedAt: DateTime.utc(2026),
            ),
            throwsA(isA<ModelValidationException>()),
            reason: 'Public KnownHostPin constructor should reject "$badFp"',
          );
        }
        expect(
          () => KnownHostPin.validated(
            hostPortKey: 'fd7a:115c:a1e0::1:22',
            keyType: 'ssh-ed25519',
            fingerprintSha256:
                'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
            version: 1,
            trustedAt: DateTime.utc(2026),
          ),
          throwsA(isA<ModelValidationException>()),
        );

        expect(
          KnownHostPin.tryExtractHostPortKey({
            'hostPortKey': 'MacBook.TS.Net:22',
            'version': 'bad',
          }),
          'macbook.ts.net:22',
        );
        expect(
          KnownHostPin.tryExtractHostPortKey({'hostPortKey': 'not valid'}),
          isNull,
        );
      },
    );
  });

  group('Connection state models', () {
    test('HostKeyMismatchDetails equality and fields', () {
      const a = HostKeyMismatchDetails(
        keyType: 'ssh-ed25519',
        fingerprintSha256: 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
        expectedPinVersion: 4,
        hostPortKey: 'macbook.ts.net:22',
      );
      const b = HostKeyMismatchDetails(
        keyType: 'ssh-ed25519',
        fingerprintSha256: 'SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU',
        expectedPinVersion: 4,
        hostPortKey: 'macbook.ts.net:22',
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(ConnectionIntent.values.length, 3);
      expect(
        ConnectionPhase.values,
        contains(ConnectionPhase.awaitingCredential),
      );
      expect(ConnectionSubStage.values.length, 3);
    });
  });
}
