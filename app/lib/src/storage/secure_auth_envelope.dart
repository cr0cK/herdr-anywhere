import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:herdr_anywhere/src/transport/credential_store.dart';

import 'secure_key_value_store.dart';

export 'package:herdr_anywhere/src/transport/credential_store.dart'
    show AuthStoreStatus;

final class SecureAuthEnvelope<T> {
  const SecureAuthEnvelope({
    required this.store,
    required this.storageKey,
    required this.empty,
    required this.decode,
    required this.blockedError,
  });

  final SecureKeyValueStore store;
  final String storageKey;
  final T Function() empty;
  final T Function(Map<String, Object?>) decode;
  final Exception Function(AuthStoreStatus) blockedError;

  static const _schemaVersion = 1;

  Future<({AuthStoreStatus? blocked, T? value})> read() async {
    final String? raw;
    try {
      raw = await store.read(storageKey);
    } on PlatformException catch (error) {
      return (blocked: _statusFor(error), value: null);
    } on Exception {
      return (blocked: AuthStoreStatus.locked, value: null);
    }

    if (raw == null) return (blocked: null, value: empty());
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, Object?> ||
          json['schemaVersion'] is! int ||
          json['schemaVersion'] != _schemaVersion) {
        throw const FormatException('Unsupported secure storage envelope.');
      }
      return (blocked: null, value: decode(json));
    } on FormatException {
      return (blocked: AuthStoreStatus.corrupt, value: null);
    }
  }

  Future<T> requireReadable() async {
    final result = await read();
    if (result.blocked case final status?) throw blockedError(status);
    return result.value!;
  }

  Future<void> write(Map<String, Object?> contents) async {
    try {
      await store.write(
        storageKey,
        jsonEncode({'schemaVersion': _schemaVersion, ...contents}),
      );
    } on PlatformException catch (error) {
      throw blockedError(_statusFor(error));
    } on Exception {
      throw blockedError(AuthStoreStatus.locked);
    }
  }

  Future<bool> resetCorrupted() async {
    final result = await read();
    if (result.blocked == AuthStoreStatus.locked) {
      throw blockedError(AuthStoreStatus.locked);
    }
    // A retry or another caller may already have recovered the store.
    if (result.blocked != AuthStoreStatus.corrupt) return false;
    try {
      await store.delete(storageKey);
    } on PlatformException catch (error) {
      throw blockedError(_statusFor(error));
    } on Exception {
      throw blockedError(AuthStoreStatus.locked);
    }
    return true;
  }

  static AuthStoreStatus _statusFor(PlatformException error) =>
      classifyPlatformException(error) == StoragePlatformErrorKind.corrupt
      ? AuthStoreStatus.corrupt
      : AuthStoreStatus.locked;
}
