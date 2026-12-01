/// Fail-closed storage for saved machine passwords.
library;

import 'package:herdr_anywhere/src/models/host_validation.dart';
import 'package:herdr_anywhere/src/transport/credential_store.dart';
import 'package:herdr_anywhere/src/transport/known_host_store.dart';

import 'secure_auth_envelope.dart';
import 'secure_key_value_store.dart';

export 'package:herdr_anywhere/src/transport/credential_store.dart'
    show
        CredentialEntrySnapshot,
        CredentialLoadResult,
        CredentialLookupKind,
        CredentialLookupResult;

const credentialsStorageKey = 'herdr_anywhere.v1.credentials';

final class CredentialStoreCorruptException implements Exception {
  const CredentialStoreCorruptException();

  @override
  String toString() => 'Saved password storage is corrupted.';
}

final class CredentialStoreUnavailableException implements Exception {
  const CredentialStoreUnavailableException();

  @override
  String toString() => 'Saved password storage is temporarily unavailable.';
}

final class _CredentialEntrySnapshot implements CredentialEntrySnapshot {
  const _CredentialEntrySnapshot(this._machineId, this._password, this._rows);

  final String _machineId;
  final String? _password;
  final List<Map<String, Object?>> _rows;
}

final class SecureCredentialRepository
    implements TransportCredentialRepository {
  SecureCredentialRepository({
    required SecureKeyValueStore store,
    AsyncStoreMutex? mutex,
  }) : _mutex = mutex ?? AsyncStoreMutex(),
       _envelope = SecureAuthEnvelope(
         store: store,
         storageKey: credentialsStorageKey,
         empty: _Credentials.empty,
         decode: _Credentials.fromJson,
         blockedError: _blockedError,
       );

  final AsyncStoreMutex _mutex;
  final SecureAuthEnvelope<_Credentials> _envelope;

  @override
  Future<CredentialLoadResult> load() => _mutex.run(() async {
    final result = await _envelope.read();
    if (result.blocked case final blocked?) {
      return CredentialLoadResult(status: blocked);
    }
    final ids = result.value!.quarantined.map(
      (row) => row['machineId'] as String,
    );
    return CredentialLoadResult(
      status: ids.isEmpty ? AuthStoreStatus.ready : AuthStoreStatus.quarantined,
      savedMachineIds: Set.unmodifiable(result.value!.passwords.keys),
      quarantinedMachineIds: Set.unmodifiable(ids),
    );
  });

  @override
  Future<CredentialLookupResult> getPassword(String machineId) =>
      _mutex.run(() async {
        _validateMachineId(machineId);
        final result = await _envelope.read();
        if (result.blocked case final blocked?) {
          return CredentialLookupResult(
            blocked == AuthStoreStatus.corrupt
                ? CredentialLookupKind.storeCorrupt
                : CredentialLookupKind.storeLocked,
          );
        }
        final data = result.value!;
        if (data.quarantined.any((row) => row['machineId'] == machineId)) {
          return const CredentialLookupResult(
            CredentialLookupKind.quarantinedForMachine,
          );
        }
        final password = data.passwords[machineId];
        return password == null
            ? const CredentialLookupResult(CredentialLookupKind.missing)
            : CredentialLookupResult(CredentialLookupKind.found, password);
      });

  @override
  Future<void> setPassword(String machineId, String password) =>
      _mutex.run(() async {
        _validateMachineId(machineId);
        if (password.isEmpty) {
          throw const FormatException('SSH password must not be empty.');
        }
        final data = await _envelope.requireReadable();
        data.passwords[machineId] = password;
        data.removeQuarantined(machineId);
        await _envelope.write(data.toJson());
      });

  Future<bool> deletePassword(String machineId) => _mutex.run(() async {
    _validateMachineId(machineId);
    final data = await _envelope.requireReadable();
    final hadPassword = data.passwords.remove(machineId) != null;
    final hadQuarantine = data.removeQuarantined(machineId);
    if (!hadPassword && !hadQuarantine) return false;
    await _envelope.write(data.toJson());
    return true;
  });

  @override
  Future<CredentialEntrySnapshot?> snapshotRawEntry(String machineId) =>
      _mutex.run(() async {
        _validateMachineId(machineId);
        final data = await _envelope.requireReadable();
        final password = data.passwords[machineId];
        final rows = data.quarantined
            .where((row) => row['machineId'] == machineId)
            .toList();
        return password == null && rows.isEmpty
            ? null
            : _CredentialEntrySnapshot(machineId, password, rows);
      });

  @override
  Future<void> restoreRawEntry(
    String machineId,
    CredentialEntrySnapshot? snapshot,
  ) => _mutex.run(() async {
    _validateMachineId(machineId);
    if (snapshot != null &&
        (snapshot is! _CredentialEntrySnapshot ||
            snapshot._machineId != machineId)) {
      throw const FormatException(
        'Saved password snapshot belongs to another machine.',
      );
    }
    final data = await _envelope.requireReadable();
    data.passwords.remove(machineId);
    data.removeQuarantined(machineId);
    if (snapshot is _CredentialEntrySnapshot) {
      if (snapshot._password case final password?) {
        data.passwords[machineId] = password;
      }
      data.quarantined.addAll(snapshot._rows);
    }
    await _envelope.write(data.toJson());
  });

  Future<bool> clearQuarantinedPassword(String machineId) =>
      _mutex.run(() async {
        _validateMachineId(machineId);
        final data = await _envelope.requireReadable();
        if (!data.removeQuarantined(machineId)) return false;
        await _envelope.write(data.toJson());
        return true;
      });

  Future<bool> resetCorruptedStore() => _mutex.run(_envelope.resetCorrupted);

  static Exception _blockedError(AuthStoreStatus status) =>
      status == AuthStoreStatus.corrupt
      ? const CredentialStoreCorruptException()
      : const CredentialStoreUnavailableException();

  static void _validateMachineId(String id) {
    if (!isUuidV4(id)) {
      throw const FormatException('Machine id must be a UUID v4.');
    }
  }
}

final class _Credentials {
  _Credentials(this.passwords, this.quarantined);

  factory _Credentials.empty() => _Credentials({}, []);

  factory _Credentials.fromJson(Map<String, Object?> json) {
    final rawPasswords = json['passwords'];
    final rawQuarantine = json['quarantined'];
    if (rawPasswords is! Map<String, Object?> || rawQuarantine is! List) {
      throw const FormatException('Saved password envelope is invalid.');
    }

    final quarantined = <Map<String, Object?>>[];
    final quarantinedIds = <String>{};
    for (final row in rawQuarantine) {
      if (row is! Map<String, Object?> ||
          row['machineId'] is! String ||
          !isUuidV4(row['machineId'] as String) ||
          !row.containsKey('value')) {
        throw const FormatException('Saved password quarantine is invalid.');
      }
      quarantined.add(row);
      quarantinedIds.add(row['machineId'] as String);
    }

    final passwords = <String, String>{};
    for (final MapEntry(key: id, value: password) in rawPasswords.entries) {
      SecureCredentialRepository._validateMachineId(id);
      if (password is String &&
          password.isNotEmpty &&
          !quarantinedIds.contains(id)) {
        passwords[id] = password;
      } else {
        quarantined.add({'machineId': id, 'value': password});
      }
    }
    if (rawPasswords.isNotEmpty && passwords.isEmpty) {
      throw const FormatException(
        'No valid saved passwords in the active records.',
      );
    }
    return _Credentials(passwords, quarantined);
  }

  final Map<String, String> passwords;
  final List<Map<String, Object?>> quarantined;

  bool removeQuarantined(String machineId) {
    final before = quarantined.length;
    quarantined.removeWhere((row) => row['machineId'] == machineId);
    return quarantined.length != before;
  }

  Map<String, Object?> toJson() => {
    'passwords': passwords,
    'quarantined': quarantined,
  };
}
