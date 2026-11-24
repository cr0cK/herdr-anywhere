/// Cross-store coordinator serializing profile saves/deletes, staged TOFU
/// persistence, conditional known-host cleanup, and `TransportPoolController`
/// invalidation per `SSH.md` §5, §6, and §7.2.
library;

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import 'secure_key_value_store.dart';
import 'secure_known_host_repository.dart';
import 'secure_machine_repository.dart';

/// Combined snapshot of both encrypted stores.
final class StorageSnapshot {
  const StorageSnapshot({
    required this.machines,
    required this.knownHosts,
  });

  final MachineLoadResult machines;
  final KnownHostLoadResult knownHosts;
}

/// Outcome of [MachineStorageCoordinator.saveMachine].
final class SaveMachineResult {
  const SaveMachineResult({
    required this.saved,
    required this.previous,
    required this.deletedPreviousHostPin,
    required this.persistedStagedPin,
  });

  final MachineProfile saved;
  final MachineProfile? previous;
  final bool deletedPreviousHostPin;
  final KnownHostPin? persistedStagedPin;
}

/// Outcome of [MachineStorageCoordinator.deleteMachine].
final class DeleteMachineResult {
  const DeleteMachineResult({
    required this.deleted,
    required this.deletedHostPin,
  });

  final MachineProfile? deleted;
  final bool deletedHostPin;
}

/// Coordinates cross-store mutations between [MachineRepository],
/// [KnownHostRepository], and an optional [TransportPoolController] using a
/// single strict-order [AsyncStoreMutex] (`coordinatorLock` -> store mutexes).
final class MachineStorageCoordinator {
  MachineStorageCoordinator({
    required this.machineRepository,
    required this.knownHostRepository,
    this.transportPool,
    AsyncStoreMutex? coordinatorLock,
  }) : coordinatorLock =
           coordinatorLock ?? transportPool?.storeLock ?? AsyncStoreMutex();

  final MachineRepository machineRepository;
  final KnownHostRepository knownHostRepository;
  final TransportPoolController? transportPool;
  final AsyncStoreMutex coordinatorLock;

  /// Loads both `machines` and `known_hosts` under [coordinatorLock].
  Future<StorageSnapshot> loadAll() {
    return coordinatorLock.run(() async {
      final machines = await machineRepository.load();
      final knownHosts = await knownHostRepository.load();
      return StorageSnapshot(machines: machines, knownHosts: knownHosts);
    });
  }

  /// Persists a new or edited [MachineProfile] atomically with staged TOFU
  /// trust/replacement and conditional cleanup of an unreferenced previous host
  /// key (§5, §7.2).
  Future<SaveMachineResult> saveMachine(
    MachineProfile profile, {
    TestConnectionResult? stagedTestResult,
    bool bufferUntilSyncComplete = true,
  }) {
    return coordinatorLock.run(() async {
      final validated = profile.validated();

      final machineLoad = await machineRepository.load();
      if (machineLoad.status == MachineStoreStatus.corrupt) {
        throw StorageCorruptException(
          machineLoad.errorMessage ?? 'Machines store is corrupted.',
        );
      }
      if (machineLoad.status == MachineStoreStatus.locked) {
        throw StorageUnavailableException(
          machineLoad.errorMessage ?? 'Machines store is temporarily locked.',
        );
      }

      MachineProfile? previous;
      for (final existing in machineLoad.machines) {
        if (existing.id == validated.id) {
          previous = existing;
          break;
        }
      }

      final hostChanged =
          previous != null && previous.hostPortKey != validated.hostPortKey;
      final previousHostPortKey = previous?.hostPortKey;
      final needsOldPinCleanup =
          hostChanged &&
          previousHostPortKey != null &&
          !machineLoad.machines.any(
            (m) => m.id != validated.id && m.hostPortKey == previousHostPortKey,
          );
      final needsStagedPinWrite =
          stagedTestResult != null &&
          stagedTestResult.hostPortKey == validated.hostPortKey &&
          stagedTestResult.pinStatus != TestConnectionPinStatus.matched;

      if (needsOldPinCleanup || needsStagedPinWrite) {
        final khLoad = await knownHostRepository.load();
        if (khLoad.isWholeBlobCorrupt) {
          throw KnownHostStoreCorruptException(
            khLoad.errorMessage ?? 'Known-hosts store is corrupted.',
            isWholeBlobCorrupt: true,
          );
        }
        if (khLoad.isLocked) {
          throw KnownHostStoreUnavailableException(
            khLoad.errorMessage ?? 'Known-hosts store is temporarily locked.',
          );
        }
        if (needsStagedPinWrite &&
            khLoad.quarantinedHostPortKeys.contains(validated.hostPortKey)) {
          throw KnownHostStoreCorruptException(
            'Corrupt known-host pin quarantined for ${validated.hostPortKey}.',
            affectedHostPortKey: validated.hostPortKey,
            isWholeBlobCorrupt: false,
          );
        }
      }

      await machineRepository.save(validated);

      var deletedOldPin = false;
      if (needsOldPinCleanup) {
        deletedOldPin = await knownHostRepository.forgetPin(
          previous.hostPortKey,
        );
      }

      KnownHostPin? persistedStagedPin;
      KnownHostPin? replacementPinForInvalidation;
      if (needsStagedPinWrite) {
        switch (stagedTestResult.pinStatus) {
          case TestConnectionPinStatus.matched:
            break;
          case TestConnectionPinStatus.stagedFirstUse:
            try {
              persistedStagedPin = await knownHostRepository.trustFirstUse(
                hostPortKey: validated.hostPortKey,
                keyType: stagedTestResult.keyType,
                fingerprintSha256: stagedTestResult.fingerprintSha256,
              );
            } on PinVersionConflictException {
              // §5: Leave existing pin intact if another key was saved meanwhile.
            }
          case TestConnectionPinStatus.stagedReplacement:
            final expectedVersion = stagedTestResult.stagedExpectedPinVersion;
            final expectedFp =
                stagedTestResult.stagedExpectedFingerprintSha256;
            if (expectedVersion != null && expectedFp != null) {
              try {
                final replaced = await knownHostRepository.replacePin(
                  hostPortKey: validated.hostPortKey,
                  keyType: stagedTestResult.keyType,
                  fingerprintSha256: stagedTestResult.fingerprintSha256,
                  expectedPinVersion: expectedVersion,
                  expectedFingerprintSha256: expectedFp,
                );
                persistedStagedPin = replaced;
                replacementPinForInvalidation = replaced;
              } on PinVersionConflictException catch (e) {
                final current = e.currentPin;
                if (current != null &&
                    current.matches(
                      stagedTestResult.keyType,
                      stagedTestResult.fingerprintSha256,
                    )) {
                  replacementPinForInvalidation = current;
                }
                // Else per §5: pin was forgotten or replaced with a different
                // key meanwhile -> save profile without overwriting the pin.
              }
            }
        }
      }

      final pool = transportPool;
      if (pool != null && pool.isActive) {
        if (replacementPinForInvalidation != null &&
            previous?.hostPortKey != validated.hostPortKey) {
          pool.invalidateHostKey(
            validated.hostPortKey,
            replacementPin: replacementPinForInvalidation,
          );
        }

        if (previous == null) {
          if (validated.autoConnect) {
            pool.connectMachine(
              validated,
              bufferUntilSyncComplete: bufferUntilSyncComplete,
            );
          }
        } else {
          final connectionFieldsChanged =
              previous.hostPortKey != validated.hostPortKey ||
              previous.host != validated.host ||
              previous.port != validated.port ||
              previous.username != validated.username ||
              previous.sessionName != validated.sessionName ||
              previous.customSocketPath != validated.customSocketPath;
          pool.updateMachineProfile(
            validated,
            reconnectIfActive: connectionFieldsChanged,
          );
        }

        if (replacementPinForInvalidation != null &&
            previous?.hostPortKey == validated.hostPortKey) {
          pool.invalidateHostKey(
            validated.hostPortKey,
            replacementPin: replacementPinForInvalidation,
          );
        }

        if (needsOldPinCleanup) {
          pool.invalidateHostKey(previous.hostPortKey, replacementPin: null);
        }
      }

      return SaveMachineResult(
        saved: validated,
        previous: previous,
        deletedPreviousHostPin: deletedOldPin,
        persistedStagedPin: persistedStagedPin,
      );
    });
  }

  /// Deletes [machineId] and deletes its `host:port` TOFU pin only when no
  /// other saved profile references the same `host:port` (§5).
  Future<DeleteMachineResult> deleteMachine(String machineId) {
    return coordinatorLock.run(() async {
      final machineLoad = await machineRepository.load();
      if (machineLoad.status == MachineStoreStatus.corrupt) {
        throw StorageCorruptException(
          machineLoad.errorMessage ?? 'Machines store is corrupted.',
        );
      }
      if (machineLoad.status == MachineStoreStatus.locked) {
        throw StorageUnavailableException(
          machineLoad.errorMessage ?? 'Machines store is temporarily locked.',
        );
      }

      MachineProfile? target;
      for (final m in machineLoad.machines) {
        if (m.id == machineId) {
          target = m;
          break;
        }
      }
      if (target == null) {
        return const DeleteMachineResult(deleted: null, deletedHostPin: false);
      }

      final otherSharesHost = machineLoad.machines.any(
        (m) => m.id != machineId && m.hostPortKey == target!.hostPortKey,
      );

      if (!otherSharesHost) {
        final khLoad = await knownHostRepository.load();
        if (khLoad.isWholeBlobCorrupt) {
          throw KnownHostStoreCorruptException(
            khLoad.errorMessage ?? 'Known-hosts store is corrupted.',
            isWholeBlobCorrupt: true,
          );
        }
        if (khLoad.isLocked) {
          throw KnownHostStoreUnavailableException(
            khLoad.errorMessage ?? 'Known-hosts store is temporarily locked.',
          );
        }
      }

      await machineRepository.delete(machineId);
      final pool = transportPool;
      if (pool != null && pool.isActive) {
        pool.removeMachine(machineId);
      }

      var deletedPin = false;
      if (!otherSharesHost) {
        deletedPin = await knownHostRepository.forgetPin(target.hostPortKey);
        if (pool != null && pool.isActive) {
          pool.invalidateHostKey(target.hostPortKey, replacementPin: null);
        }
      }

      return DeleteMachineResult(
        deleted: target,
        deletedHostPin: deletedPin,
      );
    });
  }

  /// Deletes the valid or quarantined pin for [hostPortKey] and disconnects all
  /// sessions sharing `host:port` with `userDisconnected` (§5).
  Future<bool> forgetHostKey(String hostPortKey) {
    return coordinatorLock.run(() async {
      final removed = await knownHostRepository.forgetPin(hostPortKey);
      final pool = transportPool;
      if (pool != null && pool.isActive) {
        pool.invalidateHostKey(hostPortKey, replacementPin: null);
      }
      return removed;
    });
  }

  /// Clears a quarantined corrupt pin entry for [hostPortKey] and disconnects
  /// any session sharing `host:port` so the next connect runs clean TOFU (§6).
  Future<bool> clearCorruptPin(String hostPortKey) {
    return coordinatorLock.run(() async {
      final removed = await knownHostRepository.clearCorruptPin(hostPortKey);
      final pool = transportPool;
      if (pool != null && pool.isActive) {
        pool.invalidateHostKey(hostPortKey, replacementPin: null);
      }
      return removed;
    });
  }

  /// Resets a whole-blob corrupted `known_hosts` store and disconnects any
  /// non-disconnected sessions (§6).
  Future<void> resetCorruptedKnownHosts() {
    return coordinatorLock.run(() async {
      await knownHostRepository.resetCorruptedKnownHosts();
      final pool = transportPool;
      if (pool != null && pool.isActive) {
        for (final entry in pool.states.entries.toList()) {
          if (entry.value.phase != ConnectionPhase.disconnected) {
            pool.disconnectMachine(entry.key);
          }
        }
      }
    });
  }

  /// Resets a whole-blob corrupted `machines` store and removes active actors
  /// from [transportPool] (§6).
  Future<void> resetCorruptedMachines() {
    return coordinatorLock.run(() async {
      await machineRepository.resetCorruptedStore();
      final pool = transportPool;
      if (pool != null && pool.isActive) {
        for (final id in pool.states.keys.toList()) {
          pool.removeMachine(id);
        }
      }
    });
  }
}
