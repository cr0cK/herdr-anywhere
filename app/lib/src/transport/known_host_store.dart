/// UI-Isolate `KnownHostStore` interface and in-memory mutex-serialized store.
library;

import 'dart:async';

import 'package:herdr_anywhere/src/models/models.dart';

/// Thrown on optimistic-concurrency mismatch during TOFU trust/replace (§5).
final class PinVersionConflictException implements Exception {
  const PinVersionConflictException(this.currentPin);

  final KnownHostPin? currentPin;

  @override
  String toString() =>
      'PinVersionConflictException(currentVersion: ${currentPin?.version})';
}

/// Thrown when `known_hosts` storage is corrupted and must fail closed (§6).
final class KnownHostStoreCorruptException implements Exception {
  const KnownHostStoreCorruptException(
    this.message, {
    this.affectedHostPortKey,
    this.isWholeBlobCorrupt = false,
  });

  final String message;
  final String? affectedHostPortKey;
  final bool isWholeBlobCorrupt;

  @override
  String toString() => 'KnownHostStoreCorruptException($message)';
}

/// Thrown when secure storage is temporarily locked or unavailable (§6).
final class KnownHostStoreUnavailableException implements Exception {
  const KnownHostStoreUnavailableException(this.message);

  final String message;

  @override
  String toString() => 'KnownHostStoreUnavailableException($message)';
}

/// Async FIFO mutex serializing store read-modify-write operations.
final class AsyncStoreMutex {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}

/// UI-Isolate contract for TOFU known-host persistence.
///
/// Implemented in memory in `SSH-P2` (`InMemoryKnownHostStore`) and backed by
/// `flutter_secure_storage` in `SSH-P3` (`SecureKnownHostRepository`).
abstract interface class KnownHostStore {
  /// Returns the trusted [KnownHostPin] for [hostPortKey], or `null` if none.
  ///
  /// Throws [KnownHostStoreCorruptException] or
  /// [KnownHostStoreUnavailableException] if the store fails closed.
  Future<KnownHostPin?> getPin(String hostPortKey);

  /// Lists all valid persisted pins.
  Future<List<KnownHostPin>> listPins();

  /// Trusts a first-use host key (`expectedPinVersion == null`).
  ///
  /// Throws [PinVersionConflictException] if a pin already exists for
  /// [hostPortKey].
  Future<KnownHostPin> trustFirstUse({
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    DateTime? trustedAt,
  });

  /// Replaces an existing pin guarded by `(expectedPinVersion, expectedFingerprintSha256)`.
  ///
  /// Assigns the globally monotonic `nextPinRevision` and throws
  /// [PinVersionConflictException] if the current pin differs or is absent.
  Future<KnownHostPin> replacePin({
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    required int expectedPinVersion,
    required String expectedFingerprintSha256,
    DateTime? trustedAt,
  });

  /// Deletes the pin (or quarantined corrupt entry) for [hostPortKey].
  Future<bool> forgetPin(String hostPortKey);
}

/// In-memory mutex-serialized [KnownHostStore] with globally monotonic
/// `nextPinRevision` used in `SSH-P2` and tests.
final class InMemoryKnownHostStore implements KnownHostStore {
  InMemoryKnownHostStore({
    Iterable<KnownHostPin> initialPins = const [],
    int initialNextPinRevision = 1,
  }) : _nextPinRevision = initialNextPinRevision {
    for (final pin in initialPins) {
      _pins[pin.hostPortKey] = pin;
      if (pin.version >= _nextPinRevision) {
        _nextPinRevision = pin.version + 1;
      }
    }
  }

  final AsyncStoreMutex _mutex = AsyncStoreMutex();
  final Map<String, KnownHostPin> _pins = {};
  int _nextPinRevision;

  /// Optional test hook simulating whole-blob corrupt or locked store failures.
  Exception? simulatedFailure;

  /// Optional per-host corrupt pin simulation (`hostPortKey` -> exception).
  final Set<String> simulatedCorruptHosts = {};

  int get nextPinRevision => _nextPinRevision;

  @override
  Future<KnownHostPin?> getPin(String hostPortKey) {
    return _mutex.run(() async {
      _throwIfSimulatedFailure(hostPortKey);
      return _pins[hostPortKey];
    });
  }

  @override
  Future<List<KnownHostPin>> listPins() {
    return _mutex.run(() async {
      _throwIfSimulatedFailure(null);
      return List<KnownHostPin>.unmodifiable(_pins.values);
    });
  }

  @override
  Future<KnownHostPin> trustFirstUse({
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    DateTime? trustedAt,
  }) {
    return _mutex.run(() async {
      _throwIfSimulatedFailure(hostPortKey);
      final existing = _pins[hostPortKey];
      if (existing != null) {
        throw PinVersionConflictException(existing);
      }
      final pin = KnownHostPin.validated(
        hostPortKey: hostPortKey,
        keyType: keyType,
        fingerprintSha256: fingerprintSha256,
        version: _nextPinRevision++,
        trustedAt: (trustedAt ?? DateTime.now()).toUtc(),
      );
      _pins[pin.hostPortKey] = pin;
      return pin;
    });
  }

  @override
  Future<KnownHostPin> replacePin({
    required String hostPortKey,
    required String keyType,
    required String fingerprintSha256,
    required int expectedPinVersion,
    required String expectedFingerprintSha256,
    DateTime? trustedAt,
  }) {
    return _mutex.run(() async {
      _throwIfSimulatedFailure(hostPortKey);
      final existing = _pins[hostPortKey];
      if (existing == null ||
          existing.version != expectedPinVersion ||
          existing.fingerprintSha256 != expectedFingerprintSha256) {
        throw PinVersionConflictException(existing);
      }
      final pin = KnownHostPin.validated(
        hostPortKey: hostPortKey,
        keyType: keyType,
        fingerprintSha256: fingerprintSha256,
        version: _nextPinRevision++,
        trustedAt: (trustedAt ?? DateTime.now()).toUtc(),
      );
      _pins[pin.hostPortKey] = pin;
      return pin;
    });
  }

  @override
  Future<bool> forgetPin(String hostPortKey) {
    return _mutex.run(() async {
      if (simulatedFailure != null) {
        throw simulatedFailure!;
      }
      final removedCorrupt = simulatedCorruptHosts.remove(hostPortKey);
      final removedPin = _pins.remove(hostPortKey) != null;
      return removedCorrupt || removedPin;
    });
  }

  void _throwIfSimulatedFailure(String? hostPortKey) {
    if (simulatedFailure != null) {
      throw simulatedFailure!;
    }
    if (hostPortKey != null && simulatedCorruptHosts.contains(hostPortKey)) {
      throw KnownHostStoreCorruptException(
        'Corrupt pin entry for $hostPortKey.',
        affectedHostPortKey: hostPortKey,
      );
    }
  }
}
