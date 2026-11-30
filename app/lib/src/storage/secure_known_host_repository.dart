/// Fail-closed TOFU known-host persistence (`herdr_anywhere.v1.known_hosts`)
/// per `SSH.md` §5 and §6.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:herdr_anywhere/src/models/models.dart';
import 'package:herdr_anywhere/src/transport/known_host_store.dart';

import 'secure_key_value_store.dart';

const String knownHostsStorageKey = 'herdr_anywhere.v1.known_hosts';
const int knownHostsEnvelopeSchemaVersion = 1;

/// Three-way load status for `herdr_anywhere.v1.known_hosts` (§6).
enum KnownHostStoreStatus {
  /// Healthy store with zero quarantined pin entries.
  ready,

  /// Valid pins loaded alongside per-host quarantined corrupt entries (other hosts remain usable).
  partialQuarantine,

  /// Whole-blob JSON/schema/unparseable-key corruption or permanent crypto failure (all hosts fail closed).
  corrupt,

  /// Secure storage temporarily locked or unavailable (all hosts fail closed).
  locked,
}

/// Snapshot returned by [KnownHostRepository.load].
final class KnownHostLoadResult {
  const KnownHostLoadResult({
    required this.status,
    this.pins = const <KnownHostPin>[],
    this.quarantinedHostPortKeys = const <String>{},
    this.nextPinRevision = 1,
    this.errorMessage,
  });

  final KnownHostStoreStatus status;
  final List<KnownHostPin> pins;
  final Set<String> quarantinedHostPortKeys;
  final int nextPinRevision;
  final String? errorMessage;

  bool get isWholeBlobCorrupt => status == KnownHostStoreStatus.corrupt;
  bool get isLocked => status == KnownHostStoreStatus.locked;
  bool get hasQuarantinedPins => quarantinedHostPortKeys.isNotEmpty;
}

/// Extended [KnownHostStore] contract supporting diagnostic status inspection,
/// per-host corrupt pin cleanup, and confirmed whole-store reset (§6).
abstract interface class KnownHostRepository implements KnownHostStore {
  Future<KnownHostLoadResult> load();
  Future<bool> hasPinOrQuarantined(String hostPortKey);
  Future<bool> clearCorruptPin(String hostPortKey);
  Future<void> resetCorruptedKnownHosts();
}

/// Mutex-serialized TOFU known-host repository backed by [SecureKeyValueStore].
final class SecureKnownHostRepository implements KnownHostRepository {
  SecureKnownHostRepository({required this.store, AsyncStoreMutex? mutex})
    : _mutex = mutex ?? AsyncStoreMutex();

  final SecureKeyValueStore store;
  final AsyncStoreMutex _mutex;
  int _highestSeenRevision = 1;

  @override
  Future<KnownHostLoadResult> load({bool persistQuarantineMigration = true}) {
    return _mutex.run(() async {
      final parsed = await _readAndParse(
        persistQuarantineMigration: persistQuarantineMigration,
      );
      return switch (parsed) {
        _KnownHostsCorrupt(:final message) => KnownHostLoadResult(
          status: KnownHostStoreStatus.corrupt,
          nextPinRevision: _highestSeenRevision,
          errorMessage: message,
        ),
        _KnownHostsLocked(:final message) => KnownHostLoadResult(
          status: KnownHostStoreStatus.locked,
          nextPinRevision: _highestSeenRevision,
          errorMessage: message,
        ),
        _KnownHostsReady(
          :final pinsByHost,
          :final quarantinedKeys,
          :final nextPinRevision,
        ) =>
          KnownHostLoadResult(
            status: quarantinedKeys.isEmpty
                ? KnownHostStoreStatus.ready
                : KnownHostStoreStatus.partialQuarantine,
            pins: List<KnownHostPin>.unmodifiable(pinsByHost.values),
            quarantinedHostPortKeys: Set<String>.unmodifiable(quarantinedKeys),
            nextPinRevision: nextPinRevision,
          ),
      };
    });
  }

  @override
  Future<KnownHostPin?> getPin(String hostPortKey) {
    return _mutex.run(() async {
      final parsed = await _requireReadableEnvelope(
        persistQuarantineMigration: true,
      );
      final lookupKey = _canonicalKeyOrRaw(hostPortKey);
      if (parsed.quarantinedKeys.contains(lookupKey)) {
        throw KnownHostStoreCorruptException(
          'Corrupt known-host pin quarantined for $lookupKey.',
          affectedHostPortKey: lookupKey,
          isWholeBlobCorrupt: false,
        );
      }
      return parsed.pinsByHost[lookupKey];
    });
  }

  @override
  Future<List<KnownHostPin>> listPins() {
    return _mutex.run(() async {
      final parsed = await _requireReadableEnvelope(
        persistQuarantineMigration: true,
      );
      return List<KnownHostPin>.unmodifiable(parsed.pinsByHost.values);
    });
  }

  @override
  Future<bool> hasPinOrQuarantined(String hostPortKey) {
    return _mutex.run(() async {
      final parsed = await _requireReadableEnvelope(
        persistQuarantineMigration: true,
      );
      final lookupKey = _canonicalKeyOrRaw(hostPortKey);
      return parsed.pinsByHost.containsKey(lookupKey) ||
          parsed.quarantinedKeys.contains(lookupKey);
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
      final parsed = await _requireReadableEnvelope(
        persistQuarantineMigration: false,
      );
      final probePin = KnownHostPin.validated(
        hostPortKey: hostPortKey,
        keyType: keyType,
        fingerprintSha256: fingerprintSha256,
        version: parsed.nextPinRevision,
        trustedAt: (trustedAt ?? DateTime.now()).toUtc(),
      );
      final canonicalKey = probePin.hostPortKey;
      if (parsed.quarantinedKeys.contains(canonicalKey)) {
        throw KnownHostStoreCorruptException(
          'Corrupt known-host pin quarantined for $canonicalKey.',
          affectedHostPortKey: canonicalKey,
          isWholeBlobCorrupt: false,
        );
      }

      final existing = parsed.pinsByHost[canonicalKey];
      if (existing != null) {
        throw PinVersionConflictException(existing);
      }

      final nextPins = Map<String, KnownHostPin>.from(parsed.pinsByHost)
        ..[canonicalKey] = probePin;
      final nextRevision = parsed.nextPinRevision + 1;
      _highestSeenRevision = math.max(_highestSeenRevision, nextRevision);
      await _writeEnvelope(
        nextPinRevision: nextRevision,
        pins: nextPins.values,
        quarantined: parsed.quarantinedEntries,
      );
      return probePin;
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
      final parsed = await _requireReadableEnvelope(
        persistQuarantineMigration: false,
      );
      final newPin = KnownHostPin.validated(
        hostPortKey: hostPortKey,
        keyType: keyType,
        fingerprintSha256: fingerprintSha256,
        version: parsed.nextPinRevision,
        trustedAt: (trustedAt ?? DateTime.now()).toUtc(),
      );
      final canonicalKey = newPin.hostPortKey;
      if (parsed.quarantinedKeys.contains(canonicalKey)) {
        throw KnownHostStoreCorruptException(
          'Corrupt known-host pin quarantined for $canonicalKey.',
          affectedHostPortKey: canonicalKey,
          isWholeBlobCorrupt: false,
        );
      }

      final existing = parsed.pinsByHost[canonicalKey];
      if (existing == null ||
          existing.version != expectedPinVersion ||
          existing.fingerprintSha256 != expectedFingerprintSha256) {
        throw PinVersionConflictException(existing);
      }

      final nextPins = Map<String, KnownHostPin>.from(parsed.pinsByHost)
        ..[canonicalKey] = newPin;
      final nextRevision = parsed.nextPinRevision + 1;
      _highestSeenRevision = math.max(_highestSeenRevision, nextRevision);
      await _writeEnvelope(
        nextPinRevision: nextRevision,
        pins: nextPins.values,
        quarantined: parsed.quarantinedEntries,
      );
      return newPin;
    });
  }

  @override
  Future<bool> forgetPin(String hostPortKey) {
    return _mutex.run(() async {
      final parsed = await _requireReadableEnvelope(
        persistQuarantineMigration: false,
      );
      final lookupKey = _canonicalKeyOrRaw(hostPortKey);
      final nextPins = Map<String, KnownHostPin>.from(parsed.pinsByHost);
      final removedPin = nextPins.remove(lookupKey) != null;

      final remainingQuarantined = <Object?>[];
      var removedQuarantined = false;
      for (final entry in parsed.quarantinedEntries) {
        if (KnownHostPin.tryExtractHostPortKey(entry) == lookupKey) {
          removedQuarantined = true;
        } else {
          remainingQuarantined.add(entry);
        }
      }

      if (!removedPin && !removedQuarantined) {
        return false;
      }

      await _writeEnvelope(
        nextPinRevision: parsed.nextPinRevision,
        pins: nextPins.values,
        quarantined: remainingQuarantined,
      );
      return true;
    });
  }

  @override
  Future<bool> clearCorruptPin(String hostPortKey) {
    return _mutex.run(() async {
      final parsed = await _requireReadableEnvelope(
        persistQuarantineMigration: false,
      );
      final lookupKey = _canonicalKeyOrRaw(hostPortKey);
      final remainingQuarantined = <Object?>[];
      var removedQuarantined = false;
      for (final entry in parsed.quarantinedEntries) {
        if (KnownHostPin.tryExtractHostPortKey(entry) == lookupKey) {
          removedQuarantined = true;
        } else {
          remainingQuarantined.add(entry);
        }
      }

      if (!removedQuarantined) {
        return false;
      }

      await _writeEnvelope(
        nextPinRevision: parsed.nextPinRevision,
        pins: parsed.pinsByHost.values,
        quarantined: remainingQuarantined,
      );
      return true;
    });
  }

  @override
  Future<void> resetCorruptedKnownHosts() {
    return _mutex.run(() async {
      await _writeEnvelope(
        nextPinRevision: _highestSeenRevision,
        pins: const <KnownHostPin>[],
        quarantined: const <Object?>[],
      );
    });
  }

  Future<_KnownHostsReady> _requireReadableEnvelope({
    required bool persistQuarantineMigration,
  }) async {
    final parsed = await _readAndParse(
      persistQuarantineMigration: persistQuarantineMigration,
    );
    switch (parsed) {
      case _KnownHostsCorrupt(:final message):
        throw KnownHostStoreCorruptException(message, isWholeBlobCorrupt: true);
      case _KnownHostsLocked(:final message):
        throw KnownHostStoreUnavailableException(message);
      case _KnownHostsReady():
        return parsed;
    }
  }

  Future<_ParsedKnownHostsEnvelope> _readAndParse({
    required bool persistQuarantineMigration,
  }) async {
    final String? raw;
    try {
      raw = await store.read(knownHostsStorageKey);
    } on PlatformException catch (e) {
      final kind = classifyPlatformException(e);
      if (kind == StoragePlatformErrorKind.corrupt) {
        return _KnownHostsCorrupt(
          'Encrypted known_hosts store is unreadable (${e.code}: ${e.message ?? 'crypto failure'}).',
        );
      }
      return _KnownHostsLocked(
        'Secure storage is temporarily locked (${e.code}: ${e.message ?? 'unavailable'}).',
      );
    }

    if (raw == null) {
      return _KnownHostsReady(
        pinsByHost: const <String, KnownHostPin>{},
        quarantinedEntries: const <Object?>[],
        quarantinedKeys: const <String>{},
        nextPinRevision: _highestSeenRevision,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (e) {
      return _KnownHostsCorrupt('Malformed known_hosts JSON: ${e.message}');
    }

    if (decoded is! Map<String, dynamic>) {
      return const _KnownHostsCorrupt(
        'Top-level known_hosts envelope must be a JSON object.',
      );
    }
    final schemaVersion = decoded['schemaVersion'];
    if (schemaVersion != knownHostsEnvelopeSchemaVersion) {
      return _KnownHostsCorrupt(
        'Unsupported known_hosts schemaVersion: $schemaVersion.',
      );
    }
    final rawNextRevision = decoded['nextPinRevision'];
    if (rawNextRevision is! int || rawNextRevision < 1) {
      return _KnownHostsCorrupt(
        'Invalid known_hosts nextPinRevision: $rawNextRevision.',
      );
    }
    final rawPins = decoded['pins'];
    if (rawPins is! List<dynamic>) {
      return const _KnownHostsCorrupt(
        'known_hosts envelope missing "pins" list.',
      );
    }
    final rawQuarantined = decoded.containsKey('quarantined')
        ? decoded['quarantined']
        : const <dynamic>[];
    if (rawQuarantined is! List<dynamic>) {
      return const _KnownHostsCorrupt(
        'known_hosts envelope "quarantined" must be a list.',
      );
    }

    final quarantinedEntries = <Object?>[];
    final quarantinedKeys = <String>{};
    for (final item in rawQuarantined) {
      final key = KnownHostPin.tryExtractHostPortKey(item);
      if (key == null) {
        return const _KnownHostsCorrupt(
          'Quarantined known_hosts entry lacks a parseable hostPortKey.',
        );
      }
      quarantinedEntries.add(item);
      quarantinedKeys.add(key);
    }

    final pinsByHost = <String, KnownHostPin>{};
    final rawPinsByHost = <String, Object?>{};
    var maxPinVersion = 0;
    var migrated = false;

    for (final item in rawPins) {
      if (item is! Map) {
        return const _KnownHostsCorrupt(
          'Known-host pin record is not a JSON object.',
        );
      }
      try {
        final pin = KnownHostPin.fromJson(Map<String, dynamic>.from(item));
        final key = pin.hostPortKey;
        if (quarantinedKeys.contains(key)) {
          quarantinedEntries.add(item);
          migrated = true;
          continue;
        }
        final existingRaw = rawPinsByHost.remove(key);
        if (existingRaw != null) {
          // Ambiguous duplicate records for the same host:port -> fail closed.
          pinsByHost.remove(key);
          quarantinedEntries.add(existingRaw);
          quarantinedEntries.add(item);
          quarantinedKeys.add(key);
          migrated = true;
          continue;
        }
        pinsByHost[key] = pin;
        rawPinsByHost[key] = item;
        if (pin.version > maxPinVersion) {
          maxPinVersion = pin.version;
        }
      } on FormatException {
        final key = KnownHostPin.tryExtractHostPortKey(item);
        if (key == null) {
          return const _KnownHostsCorrupt(
            'Corrupt known-host pin lacks a parseable hostPortKey.',
          );
        }
        final existingValid = pinsByHost.remove(key);
        final existingRaw = rawPinsByHost.remove(key);
        if (existingValid != null && existingRaw != null) {
          quarantinedEntries.add(existingRaw);
        }
        quarantinedEntries.add(item);
        quarantinedKeys.add(key);
        migrated = true;
      }
    }

    // §6: N > 0 records with 0 valid -> whole-blob corrupt.
    if (rawPins.isNotEmpty && pinsByHost.isEmpty) {
      return _KnownHostsCorrupt(
        'All ${rawPins.length} known-host pin records failed validation.',
      );
    }

    final effectiveNextRevision = math.max(
      math.max(rawNextRevision, maxPinVersion + 1),
      _highestSeenRevision,
    );
    _highestSeenRevision = effectiveNextRevision;

    if (persistQuarantineMigration && migrated) {
      try {
        await _writeEnvelope(
          nextPinRevision: effectiveNextRevision,
          pins: pinsByHost.values,
          quarantined: quarantinedEntries,
        );
      } on KnownHostStoreUnavailableException {
        // Opportunistic quarantine flush blocked by transient lock; keep in-memory view.
      } on KnownHostStoreCorruptException {
        // Subsequent operations continue to fail closed.
      }
    }

    return _KnownHostsReady(
      pinsByHost: pinsByHost,
      quarantinedEntries: quarantinedEntries,
      quarantinedKeys: quarantinedKeys,
      nextPinRevision: effectiveNextRevision,
    );
  }

  Future<void> _writeEnvelope({
    required int nextPinRevision,
    required Iterable<KnownHostPin> pins,
    required List<Object?> quarantined,
  }) async {
    final payload = jsonEncode(<String, dynamic>{
      'schemaVersion': knownHostsEnvelopeSchemaVersion,
      'nextPinRevision': nextPinRevision,
      'pins': pins.map((p) => p.toJson()).toList(growable: false),
      'quarantined': quarantined,
    });
    try {
      await store.write(knownHostsStorageKey, payload);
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
      return KnownHostStoreCorruptException(
        'Failed to $operation known_hosts store (${e.code}: ${e.message ?? 'crypto failure'}).',
        isWholeBlobCorrupt: true,
      );
    }
    return KnownHostStoreUnavailableException(
      'Secure storage unavailable during known_hosts $operation (${e.code}: ${e.message ?? 'locked'}).',
    );
  }

  String _canonicalKeyOrRaw(String hostPortKey) =>
      KnownHostPin.tryExtractHostPortKey(<String, dynamic>{
        'hostPortKey': hostPortKey,
      }) ??
      hostPortKey;
}

sealed class _ParsedKnownHostsEnvelope {
  const _ParsedKnownHostsEnvelope();
}

final class _KnownHostsReady extends _ParsedKnownHostsEnvelope {
  const _KnownHostsReady({
    required this.pinsByHost,
    required this.quarantinedEntries,
    required this.quarantinedKeys,
    required this.nextPinRevision,
  });

  final Map<String, KnownHostPin> pinsByHost;
  final List<Object?> quarantinedEntries;
  final Set<String> quarantinedKeys;
  final int nextPinRevision;
}

final class _KnownHostsCorrupt extends _ParsedKnownHostsEnvelope {
  const _KnownHostsCorrupt(this.message);
  final String message;
}

final class _KnownHostsLocked extends _ParsedKnownHostsEnvelope {
  const _KnownHostsLocked(this.message);
  final String message;
}
