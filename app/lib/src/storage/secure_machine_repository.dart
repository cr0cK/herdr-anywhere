/// Encrypted machine profile persistence (`herdr_anywhere.v1.machines`)
/// per `SSH.md` §6.
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/transport/known_host_store.dart';

import 'secure_key_value_store.dart';

const String machinesStorageKey = 'herdr_anywhere.v1.machines';
const int machinesEnvelopeSchemaVersion = 1;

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
      status == MachineStoreStatus.corrupt || status == MachineStoreStatus.locked;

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

/// Mutex-serialized machine profile repository backed by [SecureKeyValueStore].
final class SecureMachineRepository implements MachineRepository {
  SecureMachineRepository({
    required this.store,
    AsyncStoreMutex? mutex,
  }) : _mutex = mutex ?? AsyncStoreMutex();

  final SecureKeyValueStore store;
  final AsyncStoreMutex _mutex;

  @override
  Future<MachineLoadResult> load() {
    return _mutex.run(() async {
      final parsed = await _readAndParse(persistQuarantineMigration: true);
      return switch (parsed) {
        _MachinesCorrupt(:final message) => MachineLoadResult(
          status: MachineStoreStatus.corrupt,
          errorMessage: message,
        ),
        _MachinesLocked(:final message) => MachineLoadResult(
          status: MachineStoreStatus.locked,
          errorMessage: message,
        ),
        _MachinesReady(:final machines, :final quarantined) =>
          MachineLoadResult(
            status: quarantined.isEmpty
                ? MachineStoreStatus.ready
                : MachineStoreStatus.partialError,
            machines: List<MachineProfile>.unmodifiable(machines),
            quarantined: List<Object?>.unmodifiable(quarantined),
          ),
      };
    });
  }

  @override
  Future<List<MachineProfile>> listMachines() async {
    final result = await load();
    switch (result.status) {
      case MachineStoreStatus.corrupt:
        throw StorageCorruptException(
          result.errorMessage ?? 'Machines store is corrupted.',
        );
      case MachineStoreStatus.locked:
        throw StorageUnavailableException(
          result.errorMessage ?? 'Machines store is temporarily locked.',
        );
      case MachineStoreStatus.ready:
      case MachineStoreStatus.partialError:
        return result.machines;
    }
  }

  @override
  Future<MachineProfile?> getMachine(String machineId) async {
    final machines = await listMachines();
    for (final m in machines) {
      if (m.id == machineId) return m;
    }
    return null;
  }

  @override
  Future<MachineSaveResult> save(MachineProfile profile) {
    return _mutex.run(() async {
      final validated = profile.validated();
      final parsed = await _requireWritableEnvelope();

      final machines = List<MachineProfile>.from(parsed.machines);
      MachineProfile? previous;
      final index = machines.indexWhere((m) => m.id == validated.id);
      if (index >= 0) {
        previous = machines[index];
        machines[index] = validated;
      } else {
        machines.add(validated);
      }

      await _writeEnvelope(machines, parsed.quarantined);
      return MachineSaveResult(
        saved: validated,
        previous: previous,
        machines: List<MachineProfile>.unmodifiable(machines),
      );
    });
  }

  @override
  Future<void> updateLastConnectedAt(String machineId, DateTime connectedAt) {
    return _mutex.run(() async {
      final parsed = await _requireWritableEnvelope();
      final machines = List<MachineProfile>.from(parsed.machines);
      final index = machines.indexWhere((m) => m.id == machineId);
      if (index < 0) return;

      machines[index] = machines[index].copyWith(
        lastConnectedAt: () => connectedAt.toUtc(),
      );
      await _writeEnvelope(machines, parsed.quarantined);
    });
  }

  @override
  Future<MachineDeleteResult> delete(String machineId) {
    return _mutex.run(() async {
      final parsed = await _requireWritableEnvelope();
      final machines = List<MachineProfile>.from(parsed.machines);
      final index = machines.indexWhere((m) => m.id == machineId);
      if (index < 0) {
        return MachineDeleteResult(
          deleted: null,
          remainingMachines: List<MachineProfile>.unmodifiable(machines),
        );
      }

      final removed = machines.removeAt(index);
      await _writeEnvelope(machines, parsed.quarantined);
      return MachineDeleteResult(
        deleted: removed,
        remainingMachines: List<MachineProfile>.unmodifiable(machines),
      );
    });
  }

  @override
  Future<void> resetCorruptedStore() {
    return _mutex.run(() async {
      try {
        await store.delete(machinesStorageKey);
      } on PlatformException catch (e) {
        throw _mapPlatformWriteError(e, operation: 'delete');
      }
      await _writeEnvelope(const <MachineProfile>[], const <Object?>[]);
    });
  }

  Future<_MachinesReady> _requireWritableEnvelope() async {
    final parsed = await _readAndParse(persistQuarantineMigration: false);
    switch (parsed) {
      case _MachinesCorrupt(:final message):
        throw StorageCorruptException(message);
      case _MachinesLocked(:final message):
        throw StorageUnavailableException(message);
      case _MachinesReady():
        return parsed;
    }
  }

  Future<_ParsedMachinesEnvelope> _readAndParse({
    required bool persistQuarantineMigration,
  }) async {
    final String? raw;
    try {
      raw = await store.read(machinesStorageKey);
    } on PlatformException catch (e) {
      final kind = classifyPlatformException(e);
      if (kind == StoragePlatformErrorKind.corrupt) {
        return _MachinesCorrupt(
          'Encrypted machines store is unreadable (${e.code}: ${e.message ?? 'crypto failure'}).',
        );
      }
      return _MachinesLocked(
        'Secure storage is temporarily locked (${e.code}: ${e.message ?? 'unavailable'}).',
      );
    }

    if (raw == null) {
      return const _MachinesReady(
        machines: <MachineProfile>[],
        quarantined: <Object?>[],
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (e) {
      return _MachinesCorrupt('Malformed machines JSON: ${e.message}');
    }

    if (decoded is! Map<String, dynamic>) {
      return const _MachinesCorrupt(
        'Top-level machines envelope must be a JSON object.',
      );
    }
    final schemaVersion = decoded['schemaVersion'];
    if (schemaVersion != machinesEnvelopeSchemaVersion) {
      return _MachinesCorrupt(
        'Unsupported machines schemaVersion: $schemaVersion.',
      );
    }
    final rawMachines = decoded['machines'];
    if (rawMachines is! List<dynamic>) {
      return const _MachinesCorrupt(
        'Machines envelope missing "machines" list.',
      );
    }
    final rawQuarantined = decoded.containsKey('quarantined')
        ? decoded['quarantined']
        : const <dynamic>[];
    if (rawQuarantined is! List<dynamic>) {
      return const _MachinesCorrupt(
        'Machines envelope "quarantined" must be a list.',
      );
    }

    final validMachines = <MachineProfile>[];
    final seenIds = <String>{};
    final quarantined = List<Object?>.from(rawQuarantined);
    var migratedNewQuarantine = false;

    for (final item in rawMachines) {
      if (item is! Map) {
        quarantined.add(item);
        migratedNewQuarantine = true;
        continue;
      }
      try {
        final profile = MachineProfile.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (!seenIds.add(profile.id)) {
          quarantined.add(item);
          migratedNewQuarantine = true;
          continue;
        }
        validMachines.add(profile);
      } on FormatException {
        quarantined.add(item);
        migratedNewQuarantine = true;
      }
    }

    // §6: N > 0 records with 0 valid -> whole-blob corrupt.
    if (rawMachines.isNotEmpty && validMachines.isEmpty) {
      return _MachinesCorrupt(
        'All ${rawMachines.length} machine records failed validation.',
      );
    }

    if (persistQuarantineMigration && migratedNewQuarantine) {
      try {
        await _writeEnvelope(validMachines, quarantined);
      } on StorageUnavailableException {
        // Transient lock on opportunistic quarantine write: return valid in-memory.
      } on StorageCorruptException {
        // Subsequent writes remain guarded.
      }
    }

    return _MachinesReady(
      machines: validMachines,
      quarantined: quarantined,
    );
  }

  Future<void> _writeEnvelope(
    List<MachineProfile> machines,
    List<Object?> quarantined,
  ) async {
    final payload = jsonEncode(<String, dynamic>{
      'schemaVersion': machinesEnvelopeSchemaVersion,
      'machines': machines.map((m) => m.toJson()).toList(growable: false),
      'quarantined': quarantined,
    });
    try {
      await store.write(machinesStorageKey, payload);
    } on PlatformException catch (e) {
      throw _mapPlatformWriteError(e, operation: 'write');
    }
  }

  Exception _mapPlatformWriteError(
    PlatformException e, {
    required String operation,
  }) {
    final kind = classifyPlatformException(e);
    if (kind == StoragePlatformErrorKind.corrupt) {
      return StorageCorruptException(
        'Failed to $operation machines store (${e.code}: ${e.message ?? 'crypto failure'}).',
      );
    }
    return StorageUnavailableException(
      'Secure storage unavailable during machines $operation (${e.code}: ${e.message ?? 'locked'}).',
    );
  }
}

sealed class _ParsedMachinesEnvelope {
  const _ParsedMachinesEnvelope();
}

final class _MachinesReady extends _ParsedMachinesEnvelope {
  const _MachinesReady({
    required this.machines,
    required this.quarantined,
  });

  final List<MachineProfile> machines;
  final List<Object?> quarantined;
}

final class _MachinesCorrupt extends _ParsedMachinesEnvelope {
  const _MachinesCorrupt(this.message);
  final String message;
}

final class _MachinesLocked extends _ParsedMachinesEnvelope {
  const _MachinesLocked(this.message);
  final String message;
}
