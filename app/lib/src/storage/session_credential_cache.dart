/// Session-only secrets owned by the UI-isolate transport pool.
library;

final class SessionCredentialCache {
  final _machinePasswords = <String, String>{};
  final _keyPassphrases = <String, String>{};
  final _bypassDiskPassphraseForKeyIds = <String>{};

  bool get isNotEmpty =>
      _machinePasswords.isNotEmpty ||
      _keyPassphrases.isNotEmpty ||
      _bypassDiskPassphraseForKeyIds.isNotEmpty;

  String? machinePassword(String machineId) => _machinePasswords[machineId];

  String? keyPassphrase(String keyId) => _keyPassphrases[keyId];

  bool bypassesDiskPassphrase(String keyId) =>
      _bypassDiskPassphraseForKeyIds.contains(keyId);

  void setMachinePassword(String machineId, String password) {
    _machinePasswords[machineId] = password;
  }

  void setKeyPassphrase(String keyId, String passphrase) {
    _keyPassphrases[keyId] = passphrase;
  }

  void bypassDiskPassphrase(String keyId) {
    _bypassDiskPassphraseForKeyIds.add(keyId);
  }

  void clearMachinePassword(String machineId) {
    _machinePasswords.remove(machineId);
  }

  void clearKeyPassphrase(String keyId) {
    _keyPassphrases.remove(keyId);
  }

  void clearDiskPassphraseBypass(String keyId) {
    _bypassDiskPassphraseForKeyIds.remove(keyId);
  }

  void clearMachinePasswords() => _machinePasswords.clear();

  void clearKeyPassphrases() {
    _keyPassphrases.clear();
    _bypassDiskPassphraseForKeyIds.clear();
  }

  void clear() {
    clearMachinePasswords();
    clearKeyPassphrases();
  }
}
