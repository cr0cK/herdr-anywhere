/// Cross-store coordinator serializing profile saves/deletes, staged TOFU
/// persistence, conditional known-host cleanup, and `TransportPoolController`
/// invalidation per `SSH.md` §5, §6, and §7.2.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/transport/transport.dart';

import 'secure_auth_envelope.dart';
import 'secure_credential_repository.dart';
import 'secure_key_repository.dart';
import 'secure_key_value_store.dart';
import 'secure_known_host_repository.dart';
import 'secure_machine_repository.dart';
import 'session_credential_cache.dart';

/// Combined snapshot of encrypted profile, TOFU, and authentication stores.
final class StorageSnapshot {
  const StorageSnapshot({
    required this.machines,
    required this.knownHosts,
    required this.keys,
    required this.credentials,
  });

  final MachineLoadResult machines;
  final KnownHostLoadResult knownHosts;
  final KeyLoadResult keys;
  final CredentialLoadResult credentials;
}

/// Outcome of [MachineStorageCoordinator.saveMachine].
final class SaveMachineResult {
  const SaveMachineResult({
    required this.saved,
    required this.previous,
    required this.deletedPreviousHostPin,
    required this.persistedStagedPin,
    this.deferredConnect = false,
    this.knownHostsBlocked = false,
    this.authStoreBlocked = false,
    this.connectionFieldsChanged = false,
  });

  final MachineProfile saved;
  final MachineProfile? previous;
  final bool deletedPreviousHostPin;
  final KnownHostPin? persistedStagedPin;
  final bool deferredConnect;
  final bool knownHostsBlocked;
  final bool authStoreBlocked;
  final bool connectionFieldsChanged;
}

/// An edit attempted to save a host that is no longer in the machines store.
final class MachineNotFoundException implements Exception {
  const MachineNotFoundException();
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

/// A valid or quarantined machine prevents deletion of a referenced key.
final class KeyInUseException implements Exception {
  KeyInUseException(
    Iterable<MachineProfile> referencingProfiles, {
    this.hasQuarantinedReferences = false,
    Iterable<String> quarantinedNames = const [],
  }) : referencingProfiles = List.unmodifiable(referencingProfiles),
       quarantinedNames = List.unmodifiable(quarantinedNames);

  final List<MachineProfile> referencingProfiles;
  final bool hasQuarantinedReferences;
  final List<String> quarantinedNames;

  @override
  String toString() => 'An SSH key may still be referenced by a machine.';
}

/// Coordinates cross-store mutations between [MachineRepository],
/// [KnownHostRepository], and an optional [TransportPoolController] using a
/// single strict-order [AsyncStoreMutex] (`coordinatorLock` -> store mutexes).
///
/// When a [TransportPoolController] is used alongside this coordinator, both
/// must share the same [AsyncStoreMutex] (`transportPool.storeLock` or passing
/// `coordinatorLock` into `TransportPoolController.create(storeLock: ...)`).
final class MachineStorageCoordinator {
  MachineStorageCoordinator({
    required this.machineRepository,
    required this.knownHostRepository,
    this.transportPool,
    SecureKeyRepository? keyRepository,
    SecureCredentialRepository? credentialRepository,
    AsyncStoreMutex? coordinatorLock,
  }) : coordinatorLock =
           coordinatorLock ?? transportPool?.storeLock ?? AsyncStoreMutex() {
    final store = switch (machineRepository) {
      SecureMachineRepository(:final store) => store,
      _ => switch (knownHostRepository) {
        SecureKnownHostRepository(:final store) => store,
        _ => FlutterSecureKeyValueStore(),
      },
    };
    this.keyRepository =
        keyRepository ??
        switch (transportPool?.keyRepository) {
          final SecureKeyRepository repository => repository,
          _ => SecureKeyRepository(store: store),
        };
    this.credentialRepository =
        credentialRepository ??
        switch (transportPool?.credentialRepository) {
          final SecureCredentialRepository repository => repository,
          _ => SecureCredentialRepository(store: store),
        };
  }

  final MachineRepository machineRepository;
  final KnownHostRepository knownHostRepository;
  final TransportPoolController? transportPool;
  final AsyncStoreMutex coordinatorLock;
  late final SecureKeyRepository keyRepository;
  late final SecureCredentialRepository credentialRepository;
  final _standaloneCache = SessionCredentialCache();

  SessionCredentialCache get sessionCredentialCache =>
      transportPool?.sessionCredentialCache ?? _standaloneCache;

  /// Loads all four stores under [coordinatorLock].
  Future<StorageSnapshot> loadAll() {
    return coordinatorLock.run(() async {
      final machines = await machineRepository.load();
      final knownHosts = await knownHostRepository.load();
      final keys = await keyRepository.load();
      final credentials = await credentialRepository.load();
      return StorageSnapshot(
        machines: machines,
        knownHosts: knownHosts,
        keys: keys,
        credentials: credentials,
      );
    });
  }

  /// Persists a new or edited [MachineProfile] atomically with staged TOFU
  /// trust/replacement and conditional cleanup of an unreferenced previous host
  /// key (§5, §7.2).
  Future<SaveMachineResult> saveMachine(
    MachineProfile profile, {
    bool requireExisting = false,
    TestConnectionResult? stagedTestResult,
    String? pendingPassword,
    bool clearStoredPassword = false,
    bool? stagedRememberKeyPassphrase,
    String? stagedKeyPassphrase,
    bool bufferUntilSyncComplete = true,
    void Function(MachineLoadResult committedMachines)? onMachinesCommitted,
  }) {
    return coordinatorLock.run(() async {
      final validated = profile.validated();

      final machineLoad = await _requireMachines();

      MachineProfile? previous;
      for (final existing in machineLoad.machines) {
        if (existing.id == validated.id) {
          previous = existing;
          break;
        }
      }
      // Check under the same lock as deletion, before any cross-store writes.
      if (requireExisting && previous == null) {
        throw const MachineNotFoundException();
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
      if (pendingPassword?.isEmpty == true) {
        throw const FormatException('SSH password must not be empty.');
      }
      final keyId = validated.keyId;
      final savesKeyPassphrase =
          stagedRememberKeyPassphrase == true && stagedKeyPassphrase != null;
      SshKeyRecord? priorKeyPolicy;
      if (keyId != null) {
        // This lookup also rejects a blocked vault and never resolves quarantine.
        priorKeyPolicy = await keyRepository.getSecretRecord(keyId);
        if (priorKeyPolicy == null) {
          throw const ModelValidationException(
            'keyId',
            'Select an available SSH key.',
          );
        }
        if (savesKeyPassphrase) {
          await keyRepository.verifyPassphrase(
            priorKeyPolicy,
            stagedKeyPassphrase,
          );
        }
      } else if (savesKeyPassphrase) {
        throw const ModelValidationException(
          'keyId',
          'Select an available SSH key.',
        );
      }

      final isPassword = validated.authMode == AuthMode.password;
      final wasPassword = previous?.authMode == AuthMode.password;
      final connectionEndpointChanged =
          previous != null &&
          (previous.host != validated.host ||
              previous.port != validated.port ||
              previous.username != validated.username ||
              previous.authMode != validated.authMode);
      final effectiveClearStoredPassword =
          clearStoredPassword ||
          (wasPassword && connectionEndpointChanged && pendingPassword == null);
      final forgetPassword =
          effectiveClearStoredPassword ||
          (isPassword && !validated.rememberPassword) ||
          (wasPassword && !isPassword);
      final passwordToSave = isPassword && validated.rememberPassword
          ? pendingPassword
          : null;
      final passwordPolicyChanged =
          (isPassword && pendingPassword != null) ||
          effectiveClearStoredPassword ||
          (isPassword &&
              previous?.rememberPassword != validated.rememberPassword);
      final connectionFieldsChanged =
          previous != null &&
          (connectionEndpointChanged ||
              previous.keyId != validated.keyId ||
              previous.sessionName != validated.sessionName ||
              previous.customSocketPath != validated.customSocketPath ||
              passwordPolicyChanged);

      KnownHostPin? priorUnsharedPin;
      var knownHostsBlockedForConnect = false;
      if (needsOldPinCleanup ||
          needsStagedPinWrite ||
          (previous == null && validated.autoConnect) ||
          connectionFieldsChanged) {
        final khLoad = await _loadKnownHostsForWrite();
        if (needsOldPinCleanup) {
          for (final pin in khLoad.pins) {
            if (pin.hostPortKey == previousHostPortKey) {
              priorUnsharedPin = pin;
              break;
            }
          }
        }
        if (khLoad.isWholeBlobCorrupt) {
          knownHostsBlockedForConnect = true;
          if (needsOldPinCleanup || needsStagedPinWrite) {
            throw KnownHostStoreCorruptException(
              khLoad.errorMessage ?? 'Known-hosts store is corrupted.',
              isWholeBlobCorrupt: true,
            );
          }
        }
        if (khLoad.isLocked) {
          knownHostsBlockedForConnect = true;
          if (needsOldPinCleanup || needsStagedPinWrite) {
            throw KnownHostStoreUnavailableException(
              khLoad.errorMessage ?? 'Known-hosts store is temporarily locked.',
            );
          }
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

      final needsCredentialRead =
          (isPassword && validated.rememberPassword) || forgetPassword;
      var authStoreBlocksProfile = false;
      CredentialEntrySnapshot? priorCredential;
      if (needsCredentialRead) {
        final credentials = await credentialRepository.load();
        final potentiallyStored =
            (wasPassword && previous!.rememberPassword) ||
            (clearStoredPassword && previous?.rememberPassword != false);
        _requireCredentialAccess(
          credentials,
          required:
              passwordToSave != null || (forgetPassword && potentiallyStored),
        );
        authStoreBlocksProfile =
            isPassword &&
            validated.rememberPassword &&
            credentials.status.isBlocked;
        if (!credentials.status.isBlocked &&
            (passwordToSave != null || forgetPassword)) {
          priorCredential = await credentialRepository.snapshotRawEntry(
            validated.id,
          );
        }
      }

      final pool = transportPool;
      final phaseBeforeSave = pool?.stateFor(validated.id).phase;
      final wasActiveBeforeSave =
          phaseBeforeSave != null &&
          phaseBeforeSave != ConnectionPhase.disconnected;
      final blockedForConnect =
          knownHostsBlockedForConnect || authStoreBlocksProfile;
      final saveResult = await machineRepository.save(validated);
      final savedProfile = saveResult.saved;

      var deletedOldPin = false;
      KnownHostPin? persistedStagedPin;
      KnownHostPin? replacementPinForInvalidation;
      var credentialChanged = false;
      var keyPolicyChanged = false;
      var attemptedOldPinCleanup = false;

      try {
        if (passwordToSave != null) {
          await credentialRepository.setPassword(
            savedProfile.id,
            passwordToSave,
          );
          credentialChanged = true;
        } else if (forgetPassword && priorCredential != null) {
          credentialChanged = await credentialRepository.deletePassword(
            savedProfile.id,
          );
        }
        if (savesKeyPassphrase) {
          await keyRepository.updatePassphrasePolicy(
            keyId!,
            remember: true,
            passphrase: stagedKeyPassphrase,
          );
          keyPolicyChanged = true;
        }

        // Persist staged TOFU trust/replacement first so if it fails, old host
        // pin hasn't been removed yet and machines can roll back cleanly.
        if (needsStagedPinWrite) {
          switch (stagedTestResult.pinStatus) {
            case TestConnectionPinStatus.matched:
              break;
            case TestConnectionPinStatus.stagedFirstUse:
              try {
                persistedStagedPin = await knownHostRepository.trustFirstUse(
                  hostPortKey: savedProfile.hostPortKey,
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
                    hostPortKey: savedProfile.hostPortKey,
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

        if (needsOldPinCleanup) {
          attemptedOldPinCleanup = true;
          deletedOldPin = await knownHostRepository.forgetPin(
            previousHostPortKey,
          );
        }
      } catch (_) {
        if (keyPolicyChanged) {
          await _compensate(() => keyRepository.restoreRecord(priorKeyPolicy!));
        }
        if (credentialChanged) {
          await _compensate(
            () => credentialRepository.restoreRawEntry(
              savedProfile.id,
              priorCredential,
            ),
          );
        }
        if (previous != null) {
          await _compensate(() => machineRepository.save(previous!));
        } else {
          await _compensate(() => machineRepository.delete(savedProfile.id));
        }
        if (persistedStagedPin != null &&
            stagedTestResult?.pinStatus ==
                TestConnectionPinStatus.stagedFirstUse) {
          await _compensate(
            () => knownHostRepository.forgetPin(savedProfile.hostPortKey),
          );
        }
        if (priorUnsharedPin case final pin? when attemptedOldPinCleanup) {
          await _compensate(() => _restoreMissingPin(pin));
        }
        // A replacement remains authoritative even if a later cleanup fails.
        if (replacementPinForInvalidation != null &&
            pool != null &&
            pool.isActive) {
          await _compensate(
            () => pool.invalidateHostKey(
              savedProfile.hostPortKey,
              replacementPin: replacementPinForInvalidation,
            ),
          );
        }
        rethrow;
      }

      pool?.bumpMachineCredentialRevision(savedProfile.id);
      if (keyPolicyChanged) _keyPolicyCommitted(keyId!);
      final cache = sessionCredentialCache;
      if ((!savedProfile.rememberPassword &&
              previous?.rememberPassword != false) ||
          connectionEndpointChanged ||
          passwordPolicyChanged) {
        cache.clearMachinePassword(savedProfile.id);
      }
      if (isPassword &&
          !savedProfile.rememberPassword &&
          pendingPassword != null &&
          savedProfile.autoConnect) {
        cache.setMachinePassword(savedProfile.id, pendingPassword);
      }
      if (keyId != null &&
          stagedRememberKeyPassphrase == false &&
          stagedKeyPassphrase != null &&
          stagedKeyPassphrase.isNotEmpty &&
          savedProfile.autoConnect) {
        cache.setKeyPassphrase(keyId, stagedKeyPassphrase);
      }

      // Publish committed profiles before dispatching transport connect/reconnect
      // so SessionStoreController already recognizes the machine when
      // SessionSyncBoundary arrives (`NAV.md` §2.1). Isolate listener failures so
      // committed storage always proceeds to transport dispatch.
      try {
        onMachinesCommitted?.call(
          MachineLoadResult(
            status: machineLoad.status,
            machines: saveResult.machines,
            quarantined: machineLoad.quarantined,
          ),
        );
      } catch (_) {}

      var deferredConnect = false;
      if (pool != null && pool.isActive) {
        if (replacementPinForInvalidation != null &&
            previous?.hostPortKey != savedProfile.hostPortKey) {
          pool.invalidateHostKey(
            savedProfile.hostPortKey,
            replacementPin: replacementPinForInvalidation,
          );
        }

        if (previous == null) {
          if (savedProfile.autoConnect) {
            if (!blockedForConnect) {
              pool.connectMachine(
                savedProfile,
                bufferUntilSyncComplete: bufferUntilSyncComplete,
              );
            } else {
              deferredConnect = true;
            }
          }
        } else {
          if (blockedForConnect &&
              (connectionFieldsChanged || authStoreBlocksProfile)) {
            final currentState = pool.stateFor(savedProfile.id);
            final wasUserDisconnected =
                currentState.phase == ConnectionPhase.disconnected &&
                currentState.intent == ConnectionIntent.userDisconnected;
            if (!wasUserDisconnected &&
                (currentState.phase != ConnectionPhase.disconnected ||
                    currentState.intent == ConnectionIntent.manualActive ||
                    savedProfile.autoConnect)) {
              deferredConnect = true;
            }
          }
          pool.updateMachineProfile(
            savedProfile,
            reconnectIfActive: connectionFieldsChanged && !blockedForConnect,
            teardownActiveWithoutReconnect:
                blockedForConnect &&
                (connectionFieldsChanged || authStoreBlocksProfile),
          );
        }

        if (replacementPinForInvalidation != null &&
            previous?.hostPortKey == savedProfile.hostPortKey) {
          pool.invalidateHostKey(
            savedProfile.hostPortKey,
            replacementPin: replacementPinForInvalidation,
          );
        }

        if (needsOldPinCleanup) {
          pool.invalidateHostKey(previousHostPortKey, replacementPin: null);
        }
      }

      return SaveMachineResult(
        saved: savedProfile,
        previous: previous,
        deletedPreviousHostPin: deletedOldPin,
        persistedStagedPin: persistedStagedPin,
        deferredConnect: deferredConnect,
        knownHostsBlocked: knownHostsBlockedForConnect,
        authStoreBlocked:
            authStoreBlocksProfile &&
            (savedProfile.autoConnect || wasActiveBeforeSave),
        connectionFieldsChanged: connectionFieldsChanged,
      );
    });
  }

  /// Deletes [machineId] and deletes its `host:port` TOFU pin only when no
  /// other saved profile references the same `host:port` (§5).
  Future<DeleteMachineResult> deleteMachine(String machineId) {
    return coordinatorLock.run(() async {
      final machineLoad = await _requireMachines();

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
        final khLoad = await _loadKnownHostsForWrite();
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

      CredentialEntrySnapshot? priorCredential;
      if (target.authMode == AuthMode.password) {
        final credentials = await credentialRepository.load();
        _requireCredentialAccess(
          credentials,
          required: target.rememberPassword,
        );
        if (!credentials.status.isBlocked) {
          priorCredential = await credentialRepository.snapshotRawEntry(
            machineId,
          );
        }
      }
      await machineRepository.delete(machineId);

      var credentialChanged = false;
      var deletedPin = false;
      try {
        if (priorCredential != null) {
          credentialChanged = await credentialRepository.deletePassword(
            machineId,
          );
        }
        if (!otherSharesHost) {
          deletedPin = await knownHostRepository.forgetPin(target.hostPortKey);
        }
      } catch (_) {
        if (credentialChanged) {
          await _compensate(
            () => credentialRepository.restoreRawEntry(
              machineId,
              priorCredential,
            ),
          );
        }
        await _compensate(() => machineRepository.save(target!));
        rethrow;
      }

      transportPool?.bumpMachineCredentialRevision(machineId);
      sessionCredentialCache.clearMachinePassword(machineId);
      final pool = transportPool;
      if (pool != null && pool.isActive) {
        pool.removeMachine(machineId);
        if (!otherSharesHost) {
          pool.invalidateHostKey(target.hostPortKey, replacementPin: null);
        }
      }

      return DeleteMachineResult(deleted: target, deletedHostPin: deletedPin);
    });
  }

  /// Checks whether to show the delete confirmation. The write repeats the
  /// check under the same lock in case the machine store changed meanwhile.
  Future<void> checkKeyDeletion(String keyId) =>
      coordinatorLock.run(() => _requireKeyUnused(keyId));

  Future<bool> deleteKey(String keyId) => coordinatorLock.run(() async {
    await _requireKeyUnused(keyId);
    final deleted = await keyRepository.delete(keyId);
    _keyPolicyCommitted(keyId);
    return deleted;
  });

  Future<void> _requireKeyUnused(String keyId) async {
    final machines = await _requireMachines();
    final referencingProfiles = machines.machines.where(
      (machine) =>
          machine.authMode == AuthMode.privateKey && machine.keyId == keyId,
    );
    final quarantined = machines.quarantined.where(
      (row) => _mayReferenceKey(row, keyId),
    );
    if (referencingProfiles.isNotEmpty || quarantined.isNotEmpty) {
      throw KeyInUseException(
        referencingProfiles,
        hasQuarantinedReferences: quarantined.isNotEmpty,
        quarantinedNames: quarantined
            .whereType<Map<String, Object?>>()
            .map((row) => row['name'])
            .whereType<String>()
            .where((name) {
              try {
                validateName(name);
                return true;
              } on ModelValidationException {
                return false;
              }
            })
            .map((name) => name.trim())
            .toSet(),
      );
    }
  }

  Future<void> updatePassphrasePolicy(
    String keyId, {
    required bool remember,
    String? passphrase,
  }) => coordinatorLock.run(() async {
    await keyRepository.updatePassphrasePolicy(
      keyId,
      remember: remember,
      passphrase: passphrase,
    );
    _keyPolicyCommitted(keyId);
  });

  Future<bool> clearQuarantinedPassword(String machineId) =>
      coordinatorLock.run(() async {
        final removed = await credentialRepository.clearQuarantinedPassword(
          machineId,
        );
        if (removed) {
          transportPool?.bumpMachineCredentialRevision(machineId);
          sessionCredentialCache.clearMachinePassword(machineId);
        }
        return removed;
      });

  Future<void> resetCorruptedCredentialsStore() =>
      coordinatorLock.run(() async {
        if (await credentialRepository.resetCorruptedStore()) {
          final pool = transportPool;
          if (pool == null) {
            _standaloneCache.clearMachinePasswords();
          } else {
            pool.invalidateMachineCredentials();
          }
        }
      });

  Future<void> resetCorruptedKeyStore() => coordinatorLock.run(() async {
    if (await keyRepository.resetCorruptedStore()) {
      final pool = transportPool;
      if (pool == null) {
        _standaloneCache.clearKeyPassphrases();
      } else {
        pool.invalidateKeyCredentials();
      }
    }
  });

  void _keyPolicyCommitted(String keyId) {
    transportPool?.bumpKeyCredentialRevision(keyId);
    sessionCredentialCache.clearKeyPassphrase(keyId);
    sessionCredentialCache.clearDiskPassphraseBypass(keyId);
  }

  static bool _mayReferenceKey(Object? row, String keyId) {
    if (row is! Map<String, Object?>) return true;
    final value = row['keyId'];
    if (value is String && isUuidV4(value)) return value == keyId;
    if (value != null) return true;
    return row['authMode'] != AuthMode.tailscaleSsh.wireValue &&
        row['authMode'] != AuthMode.password.wireValue;
  }

  Future<MachineLoadResult> _requireMachines() async {
    final repository = machineRepository;
    final load = repository is SecureMachineRepository
        ? await repository.load(persistQuarantineMigration: false)
        : await repository.load();
    if (load.status == MachineStoreStatus.corrupt) {
      throw StorageCorruptException(
        load.errorMessage ?? 'Machines store is corrupted.',
      );
    }
    if (load.status == MachineStoreStatus.locked) {
      throw StorageUnavailableException(
        load.errorMessage ?? 'Machines store is temporarily locked.',
      );
    }
    return load;
  }

  Future<KnownHostLoadResult> _loadKnownHostsForWrite() {
    final repository = knownHostRepository;
    return repository is SecureKnownHostRepository
        ? repository.load(persistQuarantineMigration: false)
        : repository.load();
  }

  static void _requireCredentialAccess(
    CredentialLoadResult credentials, {
    required bool required,
  }) {
    if (!required) return;
    if (credentials.status == AuthStoreStatus.corrupt) {
      throw const CredentialStoreCorruptException();
    }
    if (credentials.status == AuthStoreStatus.locked) {
      throw const CredentialStoreUnavailableException();
    }
  }

  Future<void> _restoreMissingPin(KnownHostPin pin) async {
    if (await knownHostRepository.getPin(pin.hostPortKey) != null) return;
    await knownHostRepository.trustFirstUse(
      hostPortKey: pin.hostPortKey,
      keyType: pin.keyType,
      fingerprintSha256: pin.fingerprintSha256,
      trustedAt: pin.trustedAt,
    );
  }

  // Attempt each compensation even when a separate store is still unavailable.
  static Future<void> _compensate(FutureOr<Object?> Function() action) async {
    try {
      await action();
    } catch (_) {}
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
