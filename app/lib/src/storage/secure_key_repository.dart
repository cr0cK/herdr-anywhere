/// Fail-closed storage for SSH private keys and their optional passphrases.
library;

import 'package:herdr_anywhere/src/crypto/ssh_key_crypto_service.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/transport/credential_store.dart';
import 'package:herdr_anywhere/src/transport/known_host_store.dart';

import 'secure_auth_envelope.dart';
import 'secure_key_value_store.dart';

export 'package:herdr_anywhere/src/transport/credential_store.dart'
    show KeyStoreCorruptException;

const keysStorageKey = 'herdr_anywhere.v1.keys';

final class KeyStoreUnavailableException implements Exception {
  const KeyStoreUnavailableException();

  @override
  String toString() => 'SSH key storage is temporarily unavailable.';
}

final class KeyLoadResult {
  const KeyLoadResult({
    required this.status,
    this.keys = const [],
    this.quarantinedKeyIds = const {},
    this.quarantinedCount = 0,
  });

  final AuthStoreStatus status;
  final List<SshKeyEntry> keys;
  final Set<String> quarantinedKeyIds;
  final int quarantinedCount;
}

final class SecureKeyRepository implements TransportKeyRepository {
  SecureKeyRepository({
    required SecureKeyValueStore store,
    AsyncStoreMutex? mutex,
    SshKeyCryptoService crypto = const SshKeyCryptoService(),
  }) : _crypto = crypto,
       _mutex = mutex ?? AsyncStoreMutex(),
       _envelope = SecureAuthEnvelope(
         store: store,
         storageKey: keysStorageKey,
         empty: _Keys.empty,
         decode: (json) => _Keys.fromJson(json, crypto),
         blockedError: _blockedError,
       );

  final SshKeyCryptoService _crypto;
  final AsyncStoreMutex _mutex;
  final SecureAuthEnvelope<_Keys> _envelope;

  Future<KeyLoadResult> load() => _mutex.run(() async {
    final result = await _envelope.read();
    if (result.blocked case final blocked?) {
      return KeyLoadResult(status: blocked);
    }
    final data = result.value!;
    return KeyLoadResult(
      status: data.quarantined.isEmpty
          ? AuthStoreStatus.ready
          : AuthStoreStatus.quarantined,
      keys: List.unmodifiable(
        data.records.values.map((record) => record.entry),
      ),
      quarantinedKeyIds: Set.unmodifiable(
        data.quarantined.map(_quarantinedId).whereType<String>(),
      ),
      quarantinedCount: data.quarantined.length,
    );
  });

  Future<void> save(SshKeyRecord record) =>
      _writeRecord(record, verifyKey: true);

  /// Restores a previously loaded record during compensation, even if its
  /// old passphrase no longer unlocks the key.
  Future<void> restoreRecord(SshKeyRecord record) =>
      _writeRecord(record, verifyKey: false);

  Future<void> _writeRecord(SshKeyRecord record, {required bool verifyKey}) =>
      _mutex.run(() async {
        final data = await _envelope.requireReadable();
        final entry = record.entry;
        _requireUniqueName(data, entry);
        if (!verifyKey) {
          _validateRecord(record, _crypto);
        } else if (entry.isEncrypted && !entry.hasStoredPassphrase) {
          _crypto.verifyEncryptedKeyMetadata(record.privateKeyPem, entry);
        } else {
          final parsed = await _crypto.parse(
            record.privateKeyPem,
            passphrase: record.storedPassphrase,
          );
          if (parsed.keyType != entry.keyType ||
              parsed.fingerprintSha256 != entry.fingerprintSha256 ||
              parsed.publicKeyAuthorized != entry.publicKeyAuthorized ||
              parsed.isEncrypted != entry.isEncrypted) {
            throw const FormatException(
              'SSH key metadata does not match the key.',
            );
          }
        }
        data.records[entry.id] = record;
        data.quarantined.removeWhere((row) => _quarantinedId(row) == entry.id);
        await _envelope.write(data.toJson());
      });

  Future<void> rename(String keyId, String name) => _mutex.run(() async {
    final data = await _envelope.requireReadable();
    final record = data.records[keyId];
    if (record == null) {
      throw const ModelValidationException('keyId', 'SSH key is unavailable.');
    }
    final entry = record.entry.copyWith(name: name);
    _requireUniqueName(data, entry);
    data.records[keyId] = SshKeyRecord(
      entry: entry,
      privateKeyPem: record.privateKeyPem,
      storedPassphrase: record.storedPassphrase,
    );
    await _envelope.write(data.toJson());
  });

  static void _requireUniqueName(_Keys data, SshKeyEntry entry) {
    final name = entry.name.toLowerCase();
    if (data.records.values.any(
      (record) =>
          record.entry.id != entry.id &&
          record.entry.name.toLowerCase() == name,
    )) {
      throw const ModelValidationException(
        'name',
        'An SSH key already uses this name.',
      );
    }
  }

  @override
  Future<SshKeyRecord?> getSecretRecord(String keyId) => _mutex.run(() async {
    final data = await _envelope.requireReadable();
    return data.records[keyId];
  });

  /// Checks a staged passphrase before the coordinator writes any store.
  Future<void> verifyPassphrase(SshKeyRecord record, String? passphrase) async {
    if (!record.entry.isEncrypted) {
      throw const SshKeyParseException(
        SshKeyParseErrorKind.unsupportedOrCorrupt,
        'Only encrypted SSH keys have a passphrase.',
      );
    }
    await _crypto.parse(record.privateKeyPem, passphrase: passphrase);
  }

  @override
  Future<void> updatePassphrasePolicy(
    String keyId, {
    required bool remember,
    String? passphrase,
  }) => _mutex.run(() async {
    final data = await _envelope.requireReadable();
    final record = data.records[keyId];
    if (record == null) {
      throw const ModelValidationException(
        'keyId',
        'Select an available SSH key.',
      );
    }
    if (remember) await verifyPassphrase(record, passphrase);
    data.records[keyId] = SshKeyRecord(
      entry: record.entry.copyWith(hasStoredPassphrase: remember),
      privateKeyPem: record.privateKeyPem,
      storedPassphrase: remember ? passphrase : null,
    );
    await _envelope.write(data.toJson());
  });

  Future<bool> delete(String keyId) => _mutex.run(() async {
    final data = await _envelope.requireReadable();
    final removed = data.records.remove(keyId) != null;
    final previousQuarantineLength = data.quarantined.length;
    data.quarantined.removeWhere((row) => _quarantinedId(row) == keyId);
    if (!removed && data.quarantined.length == previousQuarantineLength) {
      return false;
    }
    await _envelope.write(data.toJson());
    return true;
  });

  Future<bool> resetCorruptedStore() => _mutex.run(_envelope.resetCorrupted);

  static Exception _blockedError(AuthStoreStatus status) =>
      status == AuthStoreStatus.corrupt
      ? const KeyStoreCorruptException()
      : const KeyStoreUnavailableException();
}

String? _quarantinedId(Object? row) {
  if (row is! Map) return null;
  final entry = row['entry'];
  if (entry is! Map) return null;
  final id = entry['id'];
  return id is String && isUuidV4(id) ? id : null;
}

void _validateRecord(SshKeyRecord record, SshKeyCryptoService crypto) {
  if (crypto.isEncryptedPem(record.privateKeyPem) != record.entry.isEncrypted) {
    throw const FormatException('SSH key encryption metadata is invalid.');
  }
}

final class _Keys {
  _Keys(this.records, this.quarantined);

  factory _Keys.empty() => _Keys({}, []);

  factory _Keys.fromJson(
    Map<String, Object?> json,
    SshKeyCryptoService crypto,
  ) {
    final rawKeys = json['keys'];
    final rawQuarantine = json['quarantined'];
    if (rawKeys is! List || rawQuarantine is! List) {
      throw const FormatException('SSH key vault envelope is invalid.');
    }
    final records = <String, SshKeyRecord>{};
    final names = <String>{};
    final quarantined = List<Object?>.of(rawQuarantine);
    for (final item in rawKeys) {
      try {
        if (item is! Map<String, Object?>) {
          throw const FormatException('SSH key record is invalid.');
        }
        final record = SshKeyRecord.fromJson(item);
        _validateRecord(record, crypto);
        final entry = record.entry;
        if (records.containsKey(entry.id) ||
            !names.add(entry.name.toLowerCase())) {
          throw const FormatException('Duplicate SSH key record.');
        }
        records[entry.id] = record;
      } on FormatException {
        quarantined.add(item);
      } on SshKeyParseException {
        quarantined.add(item);
      }
    }
    final quarantinedIds = quarantined
        .map(_quarantinedId)
        .whereType<String>()
        .toSet();
    // An ambiguous ID must never resolve to private material.
    for (final id in quarantinedIds) {
      if (records.remove(id) case final record?) {
        quarantined.add(record.toJson());
      }
    }
    if (rawKeys.isNotEmpty && records.isEmpty) {
      throw const FormatException('No valid SSH keys in the active records.');
    }
    return _Keys(records, quarantined);
  }

  final Map<String, SshKeyRecord> records;
  final List<Object?> quarantined;

  Map<String, Object?> toJson() => {
    'keys': records.values.map((record) => record.toJson()).toList(),
    'quarantined': quarantined,
  };
}
