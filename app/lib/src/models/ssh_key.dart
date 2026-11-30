/// Metadata and persistence models for the SSH key vault.
library;

import 'dart:convert';

import 'host_validation.dart';

enum SshKeyOrigin { importedPaste, importedFile, generatedEd25519 }

enum SshKeyParseErrorKind {
  passphraseRequired,
  wrongPassphrase,
  excessiveKdfRounds,
  unsupportedOrCorrupt,
}

final class SshKeyParseException implements Exception {
  const SshKeyParseException(this.kind, this.message);

  final SshKeyParseErrorKind kind;
  final String message;

  @override
  String toString() => 'SshKeyParseException(${kind.name}): $message';
}

final class SshKeyEntry {
  SshKeyEntry({
    required this.id,
    required String name,
    required this.keyType,
    required this.fingerprintSha256,
    required this.publicKeyAuthorized,
    required this.isEncrypted,
    required this.hasStoredPassphrase,
    required this.origin,
    required DateTime createdAt,
  }) : name = validateName(name),
       createdAt = validateUtcTimestamp(createdAt, field: 'createdAt') {
    validateFingerprintSha256(fingerprintSha256);
    if (!isUuidV4(id) ||
        !supportedKeyTypes.contains(keyType) ||
        !_isAuthorizedKey(publicKeyAuthorized, keyType) ||
        (!isEncrypted && hasStoredPassphrase)) {
      throw const FormatException('SSH key metadata is invalid.');
    }
  }

  static const supportedKeyTypes = {
    'ssh-ed25519',
    'ssh-rsa',
    'ecdsa-sha2-nistp256',
    'ecdsa-sha2-nistp384',
    'ecdsa-sha2-nistp521',
  };

  factory SshKeyEntry.fromJson(Map<String, Object?> json) {
    try {
      return SshKeyEntry(
        id: json['id'] as String,
        name: json['name'] as String,
        keyType: json['keyType'] as String,
        fingerprintSha256: json['fingerprintSha256'] as String,
        publicKeyAuthorized: json['publicKeyAuthorized'] as String,
        isEncrypted: json['isEncrypted'] as bool,
        hasStoredPassphrase: json['hasStoredPassphrase'] as bool,
        origin: SshKeyOrigin.values.byName(json['origin'] as String),
        createdAt: parseStrictIso8601Utc(
          json['createdAt'] as String,
          field: 'createdAt',
        ),
      );
    } catch (_) {
      throw const FormatException('SSH key metadata is invalid.');
    }
  }

  final String id;
  final String name;
  final String keyType;
  final String fingerprintSha256;
  final String publicKeyAuthorized;
  final bool isEncrypted;
  final bool hasStoredPassphrase;
  final SshKeyOrigin origin;
  final DateTime createdAt;

  SshKeyEntry copyWith({String? name, bool? hasStoredPassphrase}) =>
      SshKeyEntry(
        id: id,
        name: name ?? this.name,
        keyType: keyType,
        fingerprintSha256: fingerprintSha256,
        publicKeyAuthorized: publicKeyAuthorized,
        isEncrypted: isEncrypted,
        hasStoredPassphrase: hasStoredPassphrase ?? this.hasStoredPassphrase,
        origin: origin,
        createdAt: createdAt,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'keyType': keyType,
    'fingerprintSha256': fingerprintSha256,
    'publicKeyAuthorized': publicKeyAuthorized,
    'isEncrypted': isEncrypted,
    'hasStoredPassphrase': hasStoredPassphrase,
    'origin': origin.name,
    'createdAt': createdAt.toIso8601String(),
  };

  static bool _isAuthorizedKey(String value, String keyType) {
    if (!value.startsWith('$keyType ') ||
        value.contains(RegExp(r'[\r\n\x00]'))) {
      return false;
    }
    final encoded = value.substring(keyType.length + 1).split(' ').first;
    try {
      final blob = base64.decode(encoded);
      // The public key blob starts with a length-prefixed algorithm name.
      return base64.encode(blob) == encoded &&
          blob.length > 4 + keyType.length &&
          blob[0] == 0 &&
          blob[1] == 0 &&
          blob[2] == 0 &&
          blob[3] == keyType.length &&
          ascii.decode(blob.sublist(4, 4 + keyType.length)) == keyType;
    } on FormatException {
      return false;
    }
  }
}

/// Secret-bearing vault record. Only [entry] is intended for display.
final class SshKeyRecord {
  SshKeyRecord({
    required this.entry,
    required String privateKeyPem,
    this.storedPassphrase,
  }) : privateKeyPem = normalizeSshPrivateKeyPem(privateKeyPem) {
    if (this.privateKeyPem.isEmpty ||
        (entry.hasStoredPassphrase
            ? storedPassphrase == null || storedPassphrase!.isEmpty
            : storedPassphrase != null)) {
      throw const FormatException('SSH key secret record is invalid.');
    }
  }

  factory SshKeyRecord.fromJson(Map<String, Object?> json) {
    try {
      return SshKeyRecord(
        entry: SshKeyEntry.fromJson(json['entry'] as Map<String, Object?>),
        privateKeyPem: json['privateKeyPem'] as String,
        storedPassphrase: json['storedPassphrase'] as String?,
      );
    } catch (_) {
      throw const FormatException('SSH key secret record is invalid.');
    }
  }

  final SshKeyEntry entry;
  final String privateKeyPem;
  final String? storedPassphrase;

  Map<String, Object?> toJson() => {
    'entry': entry.toJson(),
    'privateKeyPem': privateKeyPem,
    if (storedPassphrase != null) 'storedPassphrase': storedPassphrase,
  };
}

String normalizeSshPrivateKeyPem(String value) =>
    value.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
