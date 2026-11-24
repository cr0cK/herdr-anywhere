/// UI-Isolate `MachineRepository` contract and storage status/exception types
/// per `SSH.md` §6.
library;

import 'package:herdr_anywhere/src/models/models.dart';

/// Three-way load status for `herdr_anywhere.v1.machines` (§6).
enum MachineStoreStatus {
  /// Healthy store with zero quarantined records (`MACHINES-EMPTY` / `MACHINES-LIST`).
  ready,

  /// Valid machines loaded alongside quarantined invalid entries (`MACHINES-ERROR`).
  partialError,

  /// Whole-blob JSON/schema/all-invalid corruption or permanent crypto failure (`MACHINES-CORRUPT`).
  corrupt,

  /// Secure storage temporarily locked or unavailable (`MACHINES-LOCKED`).
  locked,
}

/// Snapshot returned by [MachineRepository.load].
final class MachineLoadResult {
  const MachineLoadResult({
    required this.status,
    this.machines = const <MachineProfile>[],
    this.quarantined = const <Object?>[],
    this.errorMessage,
  });

  final MachineStoreStatus status;
  final List<MachineProfile> machines;
  final List<Object?> quarantined;
  final String? errorMessage;

  bool get isBlocked =>
      status == MachineStoreStatus.corrupt ||
      status == MachineStoreStatus.locked;

  bool get hasQuarantinedEntries => quarantined.isNotEmpty;
}

/// Outcome returned by [MachineRepository.save].
final class MachineSaveResult {
  const MachineSaveResult({
    required this.saved,
    required this.previous,
    required this.machines,
  });

  final MachineProfile saved;
  final MachineProfile? previous;
  final List<MachineProfile> machines;
}

/// Outcome returned by [MachineRepository.delete].
final class MachineDeleteResult {
  const MachineDeleteResult({
    required this.deleted,
    required this.remainingMachines,
  });

  final MachineProfile? deleted;
  final List<MachineProfile> remainingMachines;
}

/// Thrown when `machines` storage is corrupted and blocks writes until
/// confirmed `resetCorruptedStore()` (§6).
final class StorageCorruptException implements Exception {
  const StorageCorruptException(this.message);

  final String message;

  @override
  String toString() => 'StorageCorruptException($message)';
}

/// Thrown when `machines` storage is temporarily locked or unavailable (§6).
final class StorageUnavailableException implements Exception {
  const StorageUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'StorageUnavailableException($message)';
}

/// Persistence contract for saved [MachineProfile] records.
abstract interface class MachineRepository {
  Future<MachineLoadResult> load();
  Future<List<MachineProfile>> listMachines();
  Future<MachineProfile?> getMachine(String machineId);
  Future<MachineSaveResult> save(MachineProfile profile);
  Future<void> updateLastConnectedAt(String machineId, DateTime connectedAt);
  Future<MachineDeleteResult> delete(String machineId);
  Future<void> resetCorruptedStore();
}
