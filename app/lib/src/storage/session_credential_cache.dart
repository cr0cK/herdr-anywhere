/// Session-only secrets owned by the UI-isolate transport pool.
library;

import 'dart:async';

final class SessionCredentialCache {
  final _machinePasswords = <String, String>{};
  final _keyPassphrases = <String, String>{};
  final _bypassDiskPassphraseForKeyIds = <String>{};
  final _availability = StreamController<void>.broadcast();

  Stream<void> get availabilityChanges => _availability.stream;

  bool get isNotEmpty =>
      _machinePasswords.isNotEmpty ||
      _keyPassphrases.isNotEmpty ||
      _bypassDiskPassphraseForKeyIds.isNotEmpty;

  String? machinePassword(String machineId) => _machinePasswords[machineId];

  String? keyPassphrase(String keyId) => _keyPassphrases[keyId];

  bool bypassesDiskPassphrase(String keyId) =>
      _bypassDiskPassphraseForKeyIds.contains(keyId);

  void setMachinePassword(String machineId, String password) => _update(() {
    _machinePasswords[machineId] = password;
  });

  void setKeyPassphrase(String keyId, String passphrase) => _update(() {
    _keyPassphrases[keyId] = passphrase;
  });

  void bypassDiskPassphrase(String keyId) => _update(() {
    _bypassDiskPassphraseForKeyIds.add(keyId);
  });

  void clearMachinePassword(String machineId) => _update(() {
    _machinePasswords.remove(machineId);
  });

  void clearKeyPassphrase(String keyId) => _update(() {
    _keyPassphrases.remove(keyId);
  });

  void clearDiskPassphraseBypass(String keyId) => _update(() {
    _bypassDiskPassphraseForKeyIds.remove(keyId);
  });

  void clearMachinePasswords() => _update(_machinePasswords.clear);

  void clearKeyPassphrases() => _update(() {
    _keyPassphrases.clear();
    _bypassDiskPassphraseForKeyIds.clear();
  });

  void clear() {
    clearMachinePasswords();
    clearKeyPassphrases();
  }

  void _update(void Function() update) {
    final wasNotEmpty = isNotEmpty;
    update();
    if (wasNotEmpty != isNotEmpty) _availability.add(null);
  }
}
