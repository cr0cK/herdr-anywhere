/// Encrypted key-value storage abstraction and `PlatformException` mapping
/// backed by `flutter_secure_storage` (`^10.0.0`) per `SSH.md` §6.
library;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Abstraction over secure key-value persistence so repositories can be tested
/// deterministically without platform channels.
abstract interface class SecureKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Classification of native `PlatformException` failures from secure storage (§6).
enum StoragePlatformErrorKind {
  /// Permanent cryptographic / keystore invalidation (e.g. `BadPaddingException`,
  /// `AEADBadTagException`, `KeyPermanentlyInvalidatedException`, `InvalidKeyException`).
  corrupt,

  /// Transient storage lock / unavailability (e.g. iOS `errSecInteractionNotAllowed`
  /// / `-25308`, Android Keystore temporarily locked).
  unavailable,
}

/// Maps a [PlatformException] thrown by `flutter_secure_storage` into either
/// permanent [StoragePlatformErrorKind.corrupt] or transient
/// [StoragePlatformErrorKind.unavailable] (§6).
StoragePlatformErrorKind classifyPlatformException(PlatformException error) {
  final details = error.details;
  if (details is int && details == -25308) {
    return StoragePlatformErrorKind.unavailable;
  }
  final combined = '${error.code}\n${error.message ?? ''}\n${details ?? ''}'
      .toLowerCase();

  const unavailableMarkers = <String>[
    '-25308',
    'errsecinteractionnotallowed',
    'interaction is not allowed',
    'usernotauthenticatedexception',
    'temporarily locked',
    'keystore locked',
    'device is locked',
    'storageunavailable',
    'init_failed',
    'errsecnotavailable',
    '-25291',
  ];
  for (final marker in unavailableMarkers) {
    if (combined.contains(marker)) {
      return StoragePlatformErrorKind.unavailable;
    }
  }

  const corruptMarkers = <String>[
    'badpaddingexception',
    'aeadbadtagexception',
    'keypermanentlyinvalidatedexception',
    'invalidkeyexception',
    'unrecoverablekeyexception',
    'illegalblocksizeexception',
    'errsecdecode',
    '-26275',
  ];
  for (final marker in corruptMarkers) {
    if (combined.contains(marker)) {
      return StoragePlatformErrorKind.corrupt;
    }
  }

  // Fail safe to transient unavailable on unrecognized platform errors so the
  // UI offers non-destructive Retry Read instead of destructive reset.
  return StoragePlatformErrorKind.unavailable;
}

/// Production [SecureKeyValueStore] backed by `flutter_secure_storage`.
final class FlutterSecureKeyValueStore implements SecureKeyValueStore {
  FlutterSecureKeyValueStore({FlutterSecureStorage? storage})
    : storage = storage ?? defaultSecureStorage;

  /// Default `FlutterSecureStorage` options per `SSH.md` §6:
  /// - iOS Keychain `KeychainAccessibility.first_unlock`
  /// - Android v10 default AES Keystore cipher with `AndroidOptions(resetOnError: false)`
  static const FlutterSecureStorage defaultSecureStorage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock,
    ),
    aOptions: AndroidOptions(
      resetOnError: false,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.first_unlock,
    ),
  );

  final FlutterSecureStorage storage;

  @override
  Future<String?> read(String key) => storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => storage.delete(key: key);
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

/// In-memory [SecureKeyValueStore] for unit/widget tests with fault injection.
final class InMemorySecureKeyValueStore implements SecureKeyValueStore {
  InMemorySecureKeyValueStore([Map<String, String>? initialEntries]) {
    if (initialEntries != null) {
      _entries.addAll(initialEntries);
    }
  }

  final Map<String, String> _entries = <String, String>{};

  Exception? simulatedReadError;
  Exception? simulatedWriteError;
  Exception? simulatedDeleteError;

  final Map<String, Exception> simulatedKeyReadErrors = <String, Exception>{};
  final Map<String, Exception> simulatedKeyWriteErrors = <String, Exception>{};
  final Map<String, Exception> simulatedKeyDeleteErrors = <String, Exception>{};

  Map<String, String> get rawEntries => Map<String, String>.unmodifiable(_entries);

  String? rawValue(String key) => _entries[key];

  void setRawValue(String key, String? value) {
    if (value == null) {
      _entries.remove(key);
    } else {
      _entries[key] = value;
    }
  }

  @override
  Future<String?> read(String key) async {
    final keyErr = simulatedKeyReadErrors[key];
    if (keyErr != null) throw keyErr;
    if (simulatedReadError != null) throw simulatedReadError!;
    return _entries[key];
  }

  @override
  Future<void> write(String key, String value) async {
    final keyErr = simulatedKeyWriteErrors[key];
    if (keyErr != null) throw keyErr;
    if (simulatedWriteError != null) throw simulatedWriteError!;
    _entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    final keyErr = simulatedKeyDeleteErrors[key];
    if (keyErr != null) throw keyErr;
    if (simulatedDeleteError != null) throw simulatedDeleteError!;
    _entries.remove(key);
  }
}
