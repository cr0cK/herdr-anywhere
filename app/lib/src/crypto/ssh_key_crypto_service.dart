/// Pure Dart private-key parsing and generation. KDF work runs in an isolate.
library;

import 'dart:convert';
import 'dart:isolate';

import 'package:dartssh2/dartssh2.dart';
import 'package:pinenacl/digests.dart';
import 'package:pinenacl/ed25519.dart';

import '../models/models.dart';

final class ParsedSshKey {
  ParsedSshKey._(
    this.keyPair,
    this.privateKeyPem,
    this.isEncrypted,
    String comment,
  ) : keyType = keyPair.name,
      fingerprintSha256 = _fingerprint(keyPair.toPublicKey().encode()),
      publicKeyAuthorized = _authorizedKey(keyPair, comment);

  final SSHKeyPair keyPair;
  final String privateKeyPem;
  final bool isEncrypted;
  final String keyType;
  final String fingerprintSha256;
  final String publicKeyAuthorized;

  static String _authorizedKey(SSHKeyPair pair, String comment) {
    final publicKey =
        '${pair.name} ${base64.encode(pair.toPublicKey().encode())}';
    return comment.isNotEmpty && !_unsafeComment.hasMatch(comment)
        ? '$publicKey $comment'
        : publicKey;
  }
}

final _unsafeComment = RegExp(r'[\r\n\x00]');

String _fingerprint(Uint8List publicKey) => validateFingerprintSha256(
  'SHA256:${base64.encode(Hash.sha256(publicKey)).replaceAll('=', '')}',
);

final class SshKeyCryptoService {
  const SshKeyCryptoService();

  static const maxPemBytes = 65536;
  static const maxBcryptRounds = 128;

  Future<ParsedSshKey> parse(String pem, {String? passphrase}) =>
      Isolate.run(() => _parse(pem, passphrase));

  Future<ParsedSshKey> generateEd25519({
    String? passphrase,
    String comment = 'herdr-anywhere',
  }) => Isolate.run(() => _generate(passphrase, comment));

  /// Checks the envelope without decrypting the private key.
  bool isEncryptedPem(String pem) => _inspect(pem).isEncrypted;

  /// Verifies the OpenSSH public metadata without a decryption passphrase.
  void verifyEncryptedKeyMetadata(String pem, SshKeyEntry entry) {
    final key = _inspect(pem);
    if (!key.isEncrypted) {
      throw const FormatException('SSH key encryption metadata is invalid.');
    }
    // Encrypted PKCS#1 has no cleartext public key. An OpenSSH key's
    // comment is encrypted with the private key, so compare only the blob.
    final publicKey = key.openSshPublicKey;
    if (publicKey == null) return;
    if (SSHHostKey.getType(publicKey) != entry.keyType ||
        _fingerprint(publicKey) != entry.fingerprintSha256 ||
        base64.encode(publicKey) != entry.publicKeyAuthorized.split(' ')[1]) {
      throw const FormatException('SSH key metadata does not match the key.');
    }
  }

  static const _unsupported = SshKeyParseException(
    SshKeyParseErrorKind.unsupportedOrCorrupt,
    'Private key is unsupported or corrupt.',
  );
  static const _wrongPassphrase = SshKeyParseException(
    SshKeyParseErrorKind.wrongPassphrase,
    'The private key passphrase is incorrect.',
  );

  static Never _reject(String message) => throw SshKeyParseException(
    SshKeyParseErrorKind.unsupportedOrCorrupt,
    message,
  );

  static ({
    String normalized,
    bool isEncrypted,
    bool isRsa,
    Uint8List? openSshPublicKey,
  })
  _inspect(String input) {
    if (input.length > maxPemBytes || utf8.encode(input).length > maxPemBytes) {
      _reject('Private key exceeds 64 KiB limit.');
    }
    final normalized = normalizeSshPrivateKeyPem(input);
    const begin = '-----BEGIN ';
    final lines = normalized.split('\n');
    final header = lines.firstWhere(
      (line) => line.startsWith(begin),
      orElse: () => lines.first,
    );
    if (header.startsWith('PuTTY-User-Key-File-')) {
      _reject(
        'PuTTY .ppk keys are not supported. Convert to OpenSSH PEM with '
        'puttygen -O private-openssh.',
      );
    }
    if (header == '${begin}PRIVATE KEY-----' ||
        header == '${begin}ENCRYPTED PRIVATE KEY-----') {
      _reject(
        'PKCS#8 keys are not supported. Re-export in OpenSSH PEM format '
        '(ssh-keygen -p -m RFC4716 or OpenSSH ssh-keygen).',
      );
    }
    if (header.startsWith('ssh-ed25519 ') ||
        header.startsWith('ssh-rsa ') ||
        header.startsWith('ecdsa-sha2-') ||
        header == '${begin}PUBLIC KEY-----' ||
        header == '${begin}SSH2 PUBLIC KEY-----' ||
        header == '---- BEGIN SSH2 PUBLIC KEY ----') {
      _reject(
        'That looks like a public key. Paste or import the private key instead.',
      );
    }
    if (begin.allMatches(normalized).length != 1) {
      _reject(
        'Expected exactly one private key PEM block; multi-key bundles are not supported.',
      );
    }
    if (header != '${begin}OPENSSH PRIVATE KEY-----' &&
        header != '${begin}RSA PRIVATE KEY-----' &&
        header != '${begin}EC PRIVATE KEY-----') {
      throw _unsupported;
    }
    try {
      final pem = SSHPem.decode(normalized);
      final openSsh = pem.type == 'OPENSSH PRIVATE KEY'
          ? _inspectOpenSsh(pem)
          : null;
      final isEncrypted = switch (pem.type) {
        'OPENSSH PRIVATE KEY' => openSsh!.isEncrypted,
        'RSA PRIVATE KEY' => _inspectRsa(pem),
        'EC PRIVATE KEY' => _inspectEc(pem),
        _ => throw _unsupported,
      };
      return (
        normalized: normalized,
        isEncrypted: isEncrypted,
        isRsa: pem.type == 'RSA PRIVATE KEY',
        openSshPublicKey: openSsh?.publicKeys.single,
      );
    } on SshKeyParseException {
      rethrow;
    } catch (_) {
      // PEM and ASN.1 decoder errors can include the source text.
      throw _unsupported;
    }
  }

  static OpenSSHKeyPairs _inspectOpenSsh(SSHPem pem) {
    final pairs = OpenSSHKeyPairs.decode(pem.content);
    if (pairs.publicKeys.length != 1 ||
        !SshKeyEntry.supportedKeyTypes.contains(
          SSHHostKey.getType(pairs.publicKeys.single),
        )) {
      throw _unsupported;
    }
    if (!pairs.isEncrypted) {
      if (pairs.kdfName != 'none') throw _unsupported;
      return pairs;
    }
    final cipher = SSHCipherType.fromName(pairs.cipherName);
    final options = pairs.kdfOptions;
    if (cipher == null ||
        cipher.isAead ||
        pairs.kdfName != 'bcrypt' ||
        options is! OpenSSHBcryptKdfOptions) {
      throw _unsupported;
    }
    if (options.rounds > maxBcryptRounds) {
      throw const SshKeyParseException(
        SshKeyParseErrorKind.excessiveKdfRounds,
        'Key uses too many bcrypt KDF rounds (> 128). Re-encrypt with '
        'standard rounds (ssh-keygen -p -a 24) to avoid mobile stalls.',
      );
    }
    if (options.rounds < 1 ||
        options.salt.isEmpty ||
        pairs.privateKeyBlob.length < 8 ||
        pairs.privateKeyBlob.length % cipher.blockSize != 0) {
      throw _unsupported;
    }
    return pairs;
  }

  static bool _inspectRsa(SSHPem pem) {
    final pair = RsaKeyPair.decode(pem);
    final dekInfo = pair.dekInfo;
    if (dekInfo == null) {
      if (pem.headers['Proc-Type']?.contains('ENCRYPTED') ?? false) {
        throw _unsupported;
      }
      return false;
    }
    final algorithm = dekInfo.algorithm.toLowerCase();
    final cipher = SSHCipherType.fromName(
      algorithm.replaceFirst('aes-', 'aes'),
    );
    if (cipher == null ||
        !RegExp(r'^aes-(128|192|256)-(cbc|ctr)$').hasMatch(algorithm) ||
        dekInfo.iv.length != cipher.ivSize ||
        pair.keyBlob.isEmpty ||
        pair.keyBlob.length % cipher.blockSize != 0) {
      throw _unsupported;
    }
    return true;
  }

  static bool _inspectEc(SSHPem pem) {
    if (EcKeyPair.decode(pem).isEncrypted ||
        (pem.headers['Proc-Type']?.contains('ENCRYPTED') ?? false)) {
      _reject(
        'Encrypted legacy SEC1 EC keys are not supported by dartssh2 '
        '4.1.0. Re-export in OpenSSH format (ssh-keygen -p -m RFC4716).',
      );
    }
    return false;
  }

  static ParsedSshKey _parse(String input, String? passphrase) {
    final key = _inspect(input);
    if (key.isEncrypted && (passphrase == null || passphrase.isEmpty)) {
      throw const SshKeyParseException(
        SshKeyParseErrorKind.passphraseRequired,
        'This private key requires a passphrase.',
      );
    }
    try {
      // dartssh2 rejects any non-null passphrase for an unencrypted OpenSSH key.
      final pair = SSHKeyPair.fromPem(
        key.normalized,
        key.isEncrypted ? passphrase : null,
      ).single;
      if (!SshKeyEntry.supportedKeyTypes.contains(pair.name)) {
        throw _unsupported;
      }
      return ParsedSshKey._(
        pair,
        key.normalized,
        key.isEncrypted,
        pair is OpenSSHKeyPair ? pair.comment ?? '' : '',
      );
    } on SSHKeyDecryptError catch (error) {
      throw key.isEncrypted &&
              !key.isRsa &&
              error.message == 'Invalid passphrase'
          ? _wrongPassphrase
          : _unsupported;
    } on SSHKeyDecodeError {
      throw key.isEncrypted && key.isRsa ? _wrongPassphrase : _unsupported;
    } catch (_) {
      throw _unsupported;
    }
  }

  static ParsedSshKey _generate(String? passphrase, String comment) {
    if (_unsafeComment.hasMatch(comment)) {
      _reject('Key comment must not contain CR, LF, or NUL.');
    }
    try {
      final signingKey = SigningKey.generate();
      final pair = OpenSSHEd25519KeyPair(
        signingKey.verifyKey.asTypedList,
        signingKey.asTypedList,
        comment,
      );
      final isEncrypted = passphrase != null && passphrase.isNotEmpty;
      final pem = pair.toPem(passphrase: isEncrypted ? passphrase : null);
      if (utf8.encode(pem).length > maxPemBytes) {
        _reject('Private key exceeds 64 KiB limit.');
      }
      return ParsedSshKey._(
        pair,
        normalizeSshPrivateKeyPem(pem),
        isEncrypted,
        comment,
      );
    } on SshKeyParseException {
      rethrow;
    } catch (_) {
      throw _unsupported;
    }
  }
}
