import 'package:herdr_anywhere/src/models/models.dart';

enum AuthStoreStatus {
  ready,
  quarantined,
  corrupt,
  locked;

  bool get isBlocked => this == corrupt || this == locked;
}

final class CredentialLoadResult {
  const CredentialLoadResult({
    required this.status,
    this.savedMachineIds = const {},
    this.quarantinedMachineIds = const {},
  });

  final AuthStoreStatus status;
  final Set<String> savedMachineIds;
  final Set<String> quarantinedMachineIds;
}

enum CredentialLookupKind {
  found,
  missing,
  quarantinedForMachine,
  storeCorrupt,
  storeLocked,
}

final class CredentialLookupResult {
  const CredentialLookupResult(this.kind, [this.password]);

  final CredentialLookupKind kind;
  final String? password;
}

/// Opaque compensation data, owned by the repository that produced it.
abstract interface class CredentialEntrySnapshot {}

final class KeyStoreCorruptException implements Exception {
  const KeyStoreCorruptException();

  @override
  String toString() => 'SSH key storage is corrupted.';
}

/// Password operations called by the pool on the UI isolate.
abstract interface class TransportCredentialRepository {
  Future<CredentialLoadResult> load();
  Future<CredentialLookupResult> getPassword(String machineId);
  Future<void> setPassword(String machineId, String password);
  Future<CredentialEntrySnapshot?> snapshotRawEntry(String machineId);
  Future<void> restoreRawEntry(
    String machineId,
    CredentialEntrySnapshot? snapshot,
  );
}

/// Key operations called by the pool on the UI isolate.
abstract interface class TransportKeyRepository {
  Future<SshKeyRecord?> getSecretRecord(String keyId);
  Future<void> updatePassphrasePolicy(
    String keyId, {
    required bool remember,
    String? passphrase,
  });
}
