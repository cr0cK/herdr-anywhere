import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/models/models.dart';

const _crypto = SshKeyCryptoService();
const _passphrase = 'test-only passphrase';

Matcher _fails(SshKeyParseErrorKind kind, {String? message}) {
  final error = isA<SshKeyParseException>().having((e) => e.kind, 'kind', kind);
  return throwsA(
    message == null
        ? error
        : error.having((e) => e.message, 'message', contains(message)),
  );
}

String _invalidPem(String type, [String body = 'not-encoded-key-material']) {
  const marker = '-----';
  return '${marker}BEGIN $type$marker\n$body\n${marker}END $type$marker';
}

Future<void> _openssl(Directory directory, List<String> arguments) async {
  final process = await Process.run(
    'openssl',
    arguments,
    workingDirectory: directory.path,
  );
  expect(process.exitCode, 0, reason: 'openssl ${arguments.first} failed');
}

void main() {
  test('generates fresh Ed25519 keys and parses normalized unencrypted PEM', () async {
    final generated = await _crypto.generateEd25519(passphrase: '');
    final another = await _crypto.generateEd25519();
    final pair = generated.keyPair as OpenSSHEd25519KeyPair;
    expect(pair.publicKey.length, 32);
    expect(pair.privateKey.length, 64);
    expect(pair.privateKey.sublist(32), pair.publicKey);
    expect(generated.fingerprintSha256, isNot(another.fingerprintSha256));
    expect(
      validateFingerprintSha256(generated.fingerprintSha256),
      matches(r'^SHA256:[A-Za-z0-9+/]{43}$'),
    );
    final blob = base64.encode(pair.toPublicKey().encode());
    expect(generated.publicKeyAuthorized, 'ssh-ed25519 $blob herdr-anywhere');
    expect(generated.toString(), isNot(contains(generated.privateKeyPem)));
    expect(_crypto.isEncryptedPem(generated.privateKeyPem), isFalse);

    for (final ignored in [null, '', _passphrase]) {
      final formatted =
          ' \r\n${generated.privateKeyPem.replaceFirst('\n', '\r').replaceAll('\n', '\r\n')}\r\n ';
      final parsed = await _crypto.parse(formatted, passphrase: ignored);
      expect(parsed.isEncrypted, isFalse);
      expect(parsed.privateKeyPem, generated.privateKeyPem);
      expect(parsed.fingerprintSha256, generated.fingerprintSha256);
      expect(parsed.publicKeyAuthorized, generated.publicKeyAuthorized);
    }
  });

  test(
    'encrypted OpenSSH round-trips with default bcrypt and typed errors',
    () async {
      final generated = await _crypto.generateEd25519(
        passphrase: _passphrase,
        comment: 'test key',
      );
      final container = OpenSSHKeyPairs.decode(
        SSHPem.decode(generated.privateKeyPem).content,
      );
      expect(container.cipherName, 'aes256-ctr');
      expect(container.kdfName, 'bcrypt');
      expect(
        (container.kdfOptions! as OpenSSHBcryptKdfOptions).rounds,
        OpenSSHKeyPairs.defaultBcryptRounds,
      );
      expect(_crypto.isEncryptedPem(generated.privateKeyPem), isTrue);
      for (final missing in [null, '']) {
        await expectLater(
          _crypto.parse(generated.privateKeyPem, passphrase: missing),
          _fails(SshKeyParseErrorKind.passphraseRequired),
        );
      }
      await expectLater(
        _crypto.parse(generated.privateKeyPem, passphrase: 'incorrect'),
        _fails(SshKeyParseErrorKind.wrongPassphrase),
      );
      final parsed = await _crypto.parse(
        generated.privateKeyPem,
        passphrase: _passphrase,
      );
      expect(parsed.isEncrypted, isTrue);
      expect(parsed.publicKeyAuthorized, generated.publicKeyAuthorized);
      expect(parsed.publicKeyAuthorized, endsWith(' test key'));
      expect(parsed.fingerprintSha256, generated.fingerprintSha256);
      expect(parsed.toString(), isNot(contains(_passphrase)));
    },
  );

  test(
    'rejects unsafe comments on generation and omits them on import',
    () async {
      final generated = await _crypto.generateEd25519();
      final pair = generated.keyPair as OpenSSHEd25519KeyPair;
      for (final character in ['\n', '\r', '\x00']) {
        final comment = 'before${character}after';
        await expectLater(
          _crypto.generateEd25519(comment: comment),
          _fails(SshKeyParseErrorKind.unsupportedOrCorrupt, message: 'comment'),
        );
        final pem = OpenSSHEd25519KeyPair(
          pair.publicKey,
          pair.privateKey,
          comment,
        ).toPem();
        final parsed = await _crypto.parse(pem);
        expect(
          parsed.publicKeyAuthorized,
          generated.publicKeyAuthorized.split(' ').take(2).join(' '),
        );
      }
    },
  );

  test(
    'preflights OpenSSH cipher, KDF parameters, and public-key count',
    () async {
      final generated = await _crypto.generateEd25519();
      final public = generated.keyPair.toPublicKey().encode();

      String build({
        String cipher = 'aes256-ctr',
        String kdf = 'bcrypt',
        int rounds = 24,
        int count = 1,
        int saltLength = 16,
      }) => OpenSSHKeyPairs(
        cipherName: cipher,
        kdfName: kdf,
        kdfOptions: OpenSSHBcryptKdfOptions(Uint8List(saltLength), rounds),
        publicKeys: List.filled(count, public),
        privateKeyBlob: Uint8List(16),
      ).toPem();

      for (final invalid in [
        build(cipher: 'aes128-gcm@openssh.com'),
        build(cipher: 'aes256-gcm@openssh.com'),
        build(cipher: 'chacha20-poly1305@openssh.com'),
        build(cipher: 'unknown'),
        build(kdf: 'scrypt'),
        build(rounds: 0),
        build(count: 0),
        build(count: 2),
        build(saltLength: 0),
      ]) {
        await expectLater(
          _crypto.parse(invalid),
          _fails(SshKeyParseErrorKind.unsupportedOrCorrupt),
        );
      }
      await expectLater(
        _crypto.parse(build(rounds: 129)),
        _fails(SshKeyParseErrorKind.excessiveKdfRounds, message: '> 128'),
      );
      for (final rounds in [1, 128]) {
        await expectLater(
          _crypto.parse(build(rounds: rounds)),
          _fails(SshKeyParseErrorKind.passphraseRequired),
        );
      }
    },
  );

  test(
    'rejects unsupported formats and sanitizes errors before prompting',
    () async {
      final generated = await _crypto.generateEd25519();
      final body = generated.privateKeyPem;
      final cases = <String, String>{
        'PuTTY-User-Key-File-3: ssh-ed25519': 'puttygen',
        _invalidPem('PRIVATE KEY'): 'PKCS#8',
        _invalidPem('ENCRYPTED PRIVATE KEY'): 'PKCS#8',
        generated.publicKeyAuthorized: 'public key',
        'ssh-rsa fake': 'public key',
        'ecdsa-sha2-nistp256 fake': 'public key',
        _invalidPem('PUBLIC KEY'): 'public key',
        _invalidPem('SSH2 PUBLIC KEY'): 'public key',
        '---- BEGIN SSH2 PUBLIC KEY ----': 'public key',
        'unknown format': 'exactly one',
        '$body\n$body': 'exactly one',
        '${'é' * 32769}\n$body': '64 KiB',
      };
      for (final MapEntry(key: pem, value: hint) in cases.entries) {
        await expectLater(
          _crypto.parse(pem),
          _fails(SshKeyParseErrorKind.unsupportedOrCorrupt, message: hint),
        );
      }
      const token = 'untrusted-input-do-not-echo';
      await expectLater(
        _crypto.parse(
          _invalidPem('OPENSSH PRIVATE KEY', token),
          passphrase: _passphrase,
        ),
        throwsA(
          isA<SshKeyParseException>()
              .having(
                (e) => e.kind,
                'kind',
                SshKeyParseErrorKind.unsupportedOrCorrupt,
              )
              .having((e) => e.toString(), 'diagnostic', isNot(contains(token)))
              .having(
                (e) => e.toString(),
                'diagnostic',
                isNot(contains(_passphrase)),
              ),
        ),
      );
    },
  );

  test('detects PEM format hints after leading Bag Attributes', () async {
    const leading = 'Bag Attributes\r\n    friendlyName: test key\r\n';
    for (final (type, hint) in [
      ('PRIVATE KEY', 'PKCS#8'),
      ('ENCRYPTED PRIVATE KEY', 'PKCS#8'),
      ('PUBLIC KEY', 'public key'),
      ('SSH2 PUBLIC KEY', 'public key'),
    ]) {
      await expectLater(
        _crypto.parse('$leading${_invalidPem(type)}'),
        _fails(SshKeyParseErrorKind.unsupportedOrCorrupt, message: hint),
      );
    }

    final generated = await _crypto.generateEd25519();
    final pem = generated.privateKeyPem;
    await expectLater(
      _crypto.parse('$leading$pem'),
      _fails(
        SshKeyParseErrorKind.unsupportedOrCorrupt,
        message: 'Private key is unsupported or corrupt.',
      ),
    );
    await expectLater(
      _crypto.parse('$leading$pem\n$pem'),
      _fails(SshKeyParseErrorKind.unsupportedOrCorrupt, message: 'exactly one'),
    );
  });

  test('parses PKCS#1 RSA with and without encryption', () async {
    final directory = await Directory.systemTemp.createTemp('aut-rsa-');
    addTearDown(() => directory.delete(recursive: true));
    await _openssl(directory, ['genrsa', '-out', 'generated.pem', '2048']);
    final generated = await File('${directory.path}/generated.pem')
        .readAsString();
    // Older OpenSSL and LibreSSL already default to PKCS#1.
    final traditional = SSHPem.decode(generated).type == 'PRIVATE KEY';
    await _openssl(directory, [
      'rsa',
      '-in',
      'generated.pem',
      if (traditional) '-traditional',
      '-out',
      'rsa.pem',
    ]);
    await _openssl(directory, [
      'rsa',
      '-in',
      'rsa.pem',
      if (traditional) '-traditional',
      '-aes256',
      '-passout',
      'pass:$_passphrase',
      '-out',
      'encrypted.pem',
    ]);
    final unencrypted = await File('${directory.path}/rsa.pem').readAsString();
    final encrypted = await File('${directory.path}/encrypted.pem')
        .readAsString();
    final plain = await _crypto.parse(unencrypted, passphrase: 'ignored');
    expect(plain.keyType, 'ssh-rsa');
    expect(plain.publicKeyAuthorized, startsWith('ssh-rsa '));
    expect(_crypto.isEncryptedPem(unencrypted), isFalse);
    expect(_crypto.isEncryptedPem(encrypted), isTrue);
    await expectLater(
      _crypto.parse(encrypted),
      _fails(SshKeyParseErrorKind.passphraseRequired),
    );
    await expectLater(
      _crypto.parse(encrypted, passphrase: 'incorrect'),
      _fails(SshKeyParseErrorKind.wrongPassphrase),
    );
    final unlocked = await _crypto.parse(encrypted, passphrase: _passphrase);
    expect(unlocked.isEncrypted, isTrue);
    expect(unlocked.fingerprintSha256, plain.fingerprintSha256);
    expect(unlocked.publicKeyAuthorized, plain.publicKeyAuthorized);
  });

  test(
    'parses unencrypted SEC1 EC and rejects encrypted SEC1 in preflight',
    () async {
      final directory = await Directory.systemTemp.createTemp('aut-ec-');
      addTearDown(() => directory.delete(recursive: true));
      await _openssl(directory, [
        'ecparam',
        '-name',
        'prime256v1',
        '-genkey',
        '-noout',
        '-out',
        'ec.pem',
      ]);
      await _openssl(directory, [
        'ec',
        '-in',
        'ec.pem',
        '-aes256',
        '-passout',
        'pass:$_passphrase',
        '-out',
        'encrypted.pem',
      ]);
      final unencrypted = await File('${directory.path}/ec.pem').readAsString();
      final encrypted = await File('${directory.path}/encrypted.pem')
          .readAsString();
      final plain = await _crypto.parse(unencrypted, passphrase: '');
      expect(plain.keyType, 'ecdsa-sha2-nistp256');
      expect(plain.isEncrypted, isFalse);
      expect(plain.publicKeyAuthorized, startsWith('ecdsa-sha2-nistp256 '));
      await expectLater(
        _crypto.parse(encrypted),
        _fails(
          SshKeyParseErrorKind.unsupportedOrCorrupt,
          message: 'Encrypted legacy SEC1',
        ),
      );
    },
  );
}
