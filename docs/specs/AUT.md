---
code: AUT
status: draft
version: v0.3
created: 2026-11-30
builds-on: SSH
tracking: "#29"
owner: cr0cK
---

# herdr-anywhere — AUT specification

`AUT` builds on [`SSH`](SSH.md) (`v0.1`) and uses [`NAV`](NAV.md) §4.0's `v0.2` `0px` CLI design system to add classic OpenSSH (`sshd`) authentication to `herdr-anywhere`: **Password** (including single-prompt password-only `keyboard-interactive` PAM fallback), **Private Key** (with a reusable Key Vault supporting PEM paste, native file import, in-app Ed25519 generation, and optional passphrase), and **custom SSH ports (`1..65535`)** for machines not reachable via Tailscale SSH. All existing `SSH` §1–§6 transport, TOFU, storage-resilience, and `NAV` session/feed contracts remain preserved for `tailscaleSsh` and extended cleanly to the new authentication modes.

## 1. Scope, `builds-on: SSH` Continuity & Explicit Boundaries

- **Continuity with `SSH` and `NAV`**:
  - Preserves `SSH` §1–§6 (`TransportIsolate`, Protocol 22 NDJSON client, bounded 6-slot RPC + Channel 2 + `max 2` pane streams, TOFU `known_hosts` keyed by `hostPortKey`, fail-closed 3-mode storage recovery, and `nav`-reskinned `v0.2` CLI components per `NAV` §4.0).
  - Keeps `tailscaleSsh` unchanged: port remains fixed to `22`, authentication uses RFC 4252 `"none"` with `onUserauthBanner` Tailscale `check` URL handling, and non-Tailscale IPs surface the non-blocking `tailscaleHostWarningHint`.
  - Extends `SSH` §3.2, §5, §6, and §7.1–§7.4:
    - Unlocks editable `port` (`1..65535`, default `22`) when `authMode != tailscaleSsh`, so TOFU `known_hosts` pins (`hostPortKey = <host>:<port> | [<ipv6>]:<port>`) naturally isolate different ports on the same hostname/IP.
    - Suppresses `tailscaleHostWarningHint` whenever `authMode != tailscaleSsh` (classic SSH works over LAN, VPN, public IPv4/IPv6, or DNS hostnames outside Tailscale CGNAT/ULA ranges).
    - Extends `MachineFormScreen`, `MachinesScreen`, `MachineDiagnosticsScreen`, `security_modals.dart`, `main.dart` initial bootstrap routing, and `FeedShellScreen` (`NAV-HOST-SWITCHER`, `FEED-STALE`, and mixed `all/` inline non-live host rows) to support `password`, `privateKey`, `/keys`, `herdr_anywhere.v1.keys` & `herdr_anywhere.v1.credentials` recovery, and `ConnectionPhase.awaitingCredential`.
- **Dependency Licensing Policy (`CONTRIBUTING.md`)**:
  - `pinenacl` (MIT, already present in `app/pubspec.lock` as a transitive dependency of `dartssh2 ^4.1.0`) is declared directly in `app/pubspec.yaml` for Ed25519 CSPRNG key generation (`SigningKey.generate()`).
  - `file_selector` (`^1.0.4`, BSD-3-Clause, `flutter.dev` endorsed Android/iOS/desktop implementations) is added to `app/pubspec.yaml` for native OS file picking of SSH private key files.
  - Both direct packages AND all resolved transitive Dart / iOS / Android dependencies (verified via `flutter pub deps` / `app/pubspec.lock` when `file_selector` is added in `AUT-P3`) must comply with `CONTRIBUTING.md`'s permissive license allowlist (`MIT`, `BSD-2-Clause`, `BSD-3-Clause`, `Apache-2.0`, `ISC`).
- **Explicitly Out of Scope in `AUT`**:
  - Multi-factor / chained SSH authentication (public key + password, `partialSuccess: true` multi-step auth, multi-prompt or OTP/TOTP/Duo `keyboard-interactive`, expired-password interactive change, FIDO2/hardware security keys, GSSAPI/Kerberos, OpenSSH certificates `-cert.pub`).
  - SSH agent forwarding (`ssh-agent` channel forwarding), `ProxyJump` / bastion multi-hop tunneling, and native OS key-agent IPC.
  - Native Windows `cmd`/PowerShell remote bridge & host discovery (tracked in `#19`; remote host still uses POSIX `sh -c` + `herdr.sock` per `SSH.md` §4, including Linux, macOS, and WSL2).
  - Terminal ANSI SGR rendering and direct terminal input (`TRM`, planned after `AUT`).

## 2. Domain Models, Key Crypto & Encrypted Storage

### 2.1 `AuthMode`, `MachineProfile` & Feed Endpoint Eviction
- **`AuthMode` enum** (`app/lib/src/models/connection_state.dart`):
  - `tailscaleSsh` (`wireValue: "tailscaleSsh"`)
  - `password` (`wireValue: "password"`)
  - `privateKey` (`wireValue: "privateKey"`)
- **`MachineProfile` (`schemaVersion: 1`, backward-compatible)**:
  - Preserves all existing `SSH.md` §6 fields (`id`, `name`, `host`, `port`, `username`, `authMode`, `sessionName`, `customSocketPath`, `autoConnect`, `createdAt`, `lastConnectedAt`) so existing stored `tailscaleSsh` profiles load with zero migration.
  - Adds two fields with backward-compatible defaults:
    - `keyId: String?` — optional UUID v4 referencing an `SshKeyEntry.id`. Validation: **required** (non-null valid UUID v4) when `authMode == AuthMode.privateKey`; **must be `null`** when `authMode != AuthMode.privateKey`.
    - `rememberPassword: bool` — default `true`. Meaningful only when `authMode == AuthMode.password` (persisted in JSON only when `authMode == AuthMode.password`; defaults to `true` when absent in JSON). When `true`, the SSH password is stored in `SecureCredentialRepository` so `autoConnect` / background reconnects work without prompting; when `false`, no password is written to disk and the user is prompted via a runtime modal when needed.
  - **Port validation (`validatePort`)**:
    - `1 <= port <= 65535` for all auth modes.
    - Enforces `port == 22` **only** when `authMode == AuthMode.tailscaleSsh`.
  - **Profile-level secret sanitization**: `MachineProfile` never holds raw passwords, passphrases, or private key PEM text.
- **Interaction with `NAV` `EndpointKey` & Cached Feed Snapshots**:
  - Per `NAV.md` §2.1, `EndpointKey` includes `hostPortKey` (`host` + `port`), `authMode`, `sessionName`, and `customSocketPath`: editing `port` or `authMode` changes `EndpointKey` and automatically evicts the prior cached snapshot / tombstones.
  - Editing `username` or `keyId` on an existing `MachineProfile` (which can reach a different Unix account or `authorized_keys` environment on the same endpoint) MUST also trigger `SessionStoreController` endpoint eviction + fresh `session.snapshot` resync; rotating only a password (`pendingPassword` / `clearStoredPassword` / `rememberPassword` with the same `username` and `EndpointKey`) preserves the cached stale snapshot across reconnect until live sync replaces it.

### 2.2 `SshKeyEntry` & Key Crypto Service (`app/lib/src/crypto/` & `app/lib/src/models/`)
- **`SshKeyOrigin` enum**: `importedPaste`, `importedFile`, `generatedEd25519`.
- **`SshKeyEntry` (metadata model, safe for UI/state display)**:
  - `id`: UUID v4 string (immutable primary key).
  - `name`: display label, trimmed, `1..64` characters, no control characters; **case-insensitive unique** across saved keys (`_keys.any((k) => k.id != id && k.name.toLowerCase() == name.toLowerCase())` rejected on save with inline field error).
  - `keyType`: canonical OpenSSH key type string (`ssh-ed25519`, `ssh-rsa`, `ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `ecdsa-sha2-nistp521`).
  - `fingerprintSha256`: canonical OpenSSH `"SHA256:" + base64WithoutPadding(sha256(publicKeyBlob))` validated with `validateFingerprintSha256`.
  - `publicKeyAuthorized`: OpenSSH `authorized_keys` one-liner (`"<keyType> <base64(pubBlob)>"` or `"<keyType> <base64(pubBlob)> <comment>"` when comment is non-empty and free of `\r`, `\n`, `\x00`).
  - `isEncrypted`: `bool` — whether the stored PEM requires a passphrase to decrypt (`SSHKeyPair.isEncryptedPem(pem)`).
  - `hasStoredPassphrase`: `bool` — `true` iff `isEncrypted == true` AND a passphrase is saved in the encrypted key vault (never exposed as plaintext in `SshKeyEntry`).
  - `origin`: `SshKeyOrigin`.
  - `createdAt`: ISO-8601 UTC timestamp.
- **`SshKeyRecord` (storage-internal record wrapping `SshKeyEntry` + secrets)**:
  - `entry`: `SshKeyEntry`.
  - `privateKeyPem`: normalized UTF-8 PEM string (stored solely in `SecureKeyRepository`, never passed to UI widgets after save and never logged).
  - `storedPassphrase`: `String?` — non-empty iff `entry.isEncrypted && entry.hasStoredPassphrase`; **must be `null`** when `!entry.isEncrypted` or `!entry.hasStoredPassphrase`.
- **Supported Key Formats, Preflight Validation & DoS Guard (`SshKeyCryptoService`)**:
  - Backed by unmodified `dartssh2 ^4.1.0` (`SSHPem`, `OpenSSHKeyPairs`, `SSHKeyPair.fromPem`, `SSHKeyPair.isEncryptedPem`, `OpenSSHEd25519KeyPair`, `RsaKeyPair`, `EcKeyPair`, `SSHCipherType`) and `pinenacl` (`SigningKey.generate()`).
  - **Hard input limits & preflight checks (before `SSHKeyPair.fromPem`)**:
    1. Reject inputs `> 65,536` UTF-8 bytes (`64 KiB`) before PEM decoding (*"Private key exceeds 64 KiB limit."*).
    2. Normalize `\r\n` / `\r` to `\n` and trim outer whitespace.
    3. Inspect PEM/header markers before decoding:
       - **PuTTY `.ppk`** (`PuTTY-User-Key-File-*`): reject with hint *"PuTTY .ppk keys are not supported. Convert to OpenSSH PEM with `puttygen -O private-openssh`."*
       - **PKCS#8 PEM** (PEM header `PRIVATE KEY` or `ENCRYPTED PRIVATE KEY`): reject with hint *"PKCS#8 keys are not supported. Re-export in OpenSSH PEM format (`ssh-keygen -p -m RFC4716` or OpenSSH `ssh-keygen`)."*
       - **Public key pasted by mistake** (`ssh-ed25519 `, `ssh-rsa `, `ecdsa-sha2-`, or PEM headers `PUBLIC KEY` / `SSH2 PUBLIC KEY`): reject with hint *"That looks like a public key. Paste or import the private key instead."*
       - **Multi-block PEMs**: count `-----BEGIN ` markers; reject whenever count `!= 1` (*"Expected exactly one private key PEM block; multi-key bundles are not supported."*).
    4. Accept only PEM headers `OPENSSH PRIVATE KEY`, `RSA PRIVATE KEY` (PKCS#1), and `EC PRIVATE KEY` (SEC1).
    5. **OpenSSH container preflight & bcrypt KDF DoS cap (`maxBcryptRounds = 128`)**: for `OPENSSH PRIVATE KEY`, decode the outer container via `OpenSSHKeyPairs.decode(pem.content)` **before** attempting decryption:
       - Validate `pairs.publicKeys.length == 1`.
       - When `pairs.isEncrypted`: inspect `cipher = SSHCipherType.fromName(pairs.cipherName)`; require `cipher != null && !cipher.isAead` (rejecting unsupported ciphers and AEAD OpenSSH ciphers such as `aes128-gcm@openssh.com`, `aes256-gcm@openssh.com`, `chacha20-poly1305@openssh.com` that `dartssh2 4.1.0` fails to decrypt), `pairs.kdfName == 'bcrypt'`, `pairs.kdfOptions is OpenSSHBcryptKdfOptions`, AND `1 <= rounds <= 128`. Keys with `rounds > 128` are rejected immediately with `SshKeyParseErrorKind.excessiveKdfRounds` (*"Key uses too many bcrypt KDF rounds (> 128). Re-encrypt with standard rounds (`ssh-keygen -p -a 24`) to avoid mobile stalls."*).
  - **Sanitized error mapping (`SshKeyParseException`)**:
    - Wrap all `SSHPem.decode`, `OpenSSHKeyPairs.decode`, `RsaKeyPair.decode`, `EcKeyPair.decode`, `SSHKeyPair.fromPem`, `FormatException`, `UnsupportedError`, `ArgumentError`, `SSHKeyDecryptError`, and `SSHKeyDecodeError` throws into typed `SshKeyParseException(kind, message)` — **never propagating raw `SSHPem.decode` exception strings**, which can echo input substrings.
    - Error-kind mapping:
      - `SshKeyParseErrorKind.passphraseRequired`: encrypted key with empty/null passphrase.
      - `SshKeyParseErrorKind.wrongPassphrase`: (a) valid encrypted `OPENSSH PRIVATE KEY` container (passing cipher/kdf/`rounds <= 128` preflight) where `SSHKeyPair.fromPem` throws `SSHKeyDecryptError` with `e.message == 'Invalid passphrase'`; (b) encrypted SEC1 `EC PRIVATE KEY` (valid `DEK-Info` cipher, non-empty passphrase) where `SSHKeyPair.fromPem` throws `SSHKeyDecryptError`; OR (c) encrypted PKCS#1 `RSA PRIVATE KEY` (valid `DEK-Info` cipher recognized by `RsaKeyPair.decode`, non-empty passphrase) where `SSHKeyPair.fromPem` throws `SSHKeyDecodeError` (since `dartssh2 4.1.0` `RsaKeyPair.getPrivateKeys` does not authenticate padding and surfaces wrong-passphrase decryption garbage as `SSHKeyDecodeError`).
      - `SshKeyParseErrorKind.excessiveKdfRounds`: `OPENSSH PRIVATE KEY` with `rounds > 128`.
      - `SshKeyParseErrorKind.unsupportedOrCorrupt`: all structural, AEAD/unsupported cipher, multi-key, invalid-KDF-parameter (`SSHKeyDecryptError` with `e.message != 'Invalid passphrase'`), or corrupted-header failures — never triggering repeated passphrase prompts.
  - **Critical `dartssh2 4.1.0` passphrase contract**:
    - Always inspect `isEncrypted` first. When `isEncrypted == false`, **always pass `passphrase: null`** to `SSHKeyPair.fromPem(pem)` (passing `""` throws `ArgumentError` in `OpenSSHKeyPairs.getPrivateKeys`).
  - **Off-UI-thread KDF execution**:
    - Run `SSHKeyPair.fromPem` and encrypted Ed25519 `.toPem(passphrase: ...)` inside `Isolate.run(...)` when triggered from UI import/generation/detail flows, AND inside `Isolate.run(...)` when invoked from `TransportIsolate` so even valid `bcrypt` decryption (`rounds <= 128`) never stalls heartbeats, timers, or sibling `MachineTransportActor` connections sharing `TransportIsolate`.
- **In-App Ed25519 Generation (`generateEd25519`)**:
  - Generates a fresh 32-byte seed via `pinenacl` `SigningKey.generate()` (CSPRNG), extracts 32-byte `publicKey` + 64-byte `privateKey` (`seed + publicKey` matching `OpenSSHEd25519KeyPair`), constructs `OpenSSHEd25519KeyPair(pub, priv, comment)` (default comment `"herdr-anywhere"`, sanitized to disallow `\r`/`\n`/`\x00`), and serializes via `.toPem(passphrase: optionalPassphrase)` (which uses `OpenSSHKeyPairs.defaultBcryptRounds` = `24` with `aes256-ctr` + `bcrypt_pbkdf` when `optionalPassphrase` is non-empty, or unencrypted when null/empty).
  - Computes canonical `fingerprintSha256` (`SHA256:<base64>`) and `publicKeyAuthorized` for 1-tap copy (`Copy Public Key`) so the user can add it to `~/.ssh/authorized_keys` on the remote host.
- **Native File Import (`file_selector: ^1.0.4`)**:
  - Uses an injectable `KeyFilePicker` abstraction (`FileSelectorKeyFilePicker` in production) calling `openFile` with `XTypeGroup(label: 'SSH private keys', mimeTypes: ['*/*'], uniformTypeIdentifiers: ['public.item', 'public.data', 'public.text'])` so extensionless files (`id_ed25519`, `id_rsa`) are selectable on Android and iOS.
  - Reads bytes via `XFile.readAsBytes()`, checks `bytes.length <= 65536` **before** `utf8.decode(bytes, allowMalformed: false)` (catching `FormatException` -> *"Selected file is not a valid UTF-8 text key file."*), and runs the same PEM validator as paste.

### 2.3 Encrypted Storage Envelopes & Cross-Store Coordinator (`app/lib/src/storage/`)
- **Platform storage backend**: Reuses `SecureKeyValueStore` (`flutter_secure_storage ^10.0.0`, iOS `KeychainAccessibility.first_unlock`, Android `AndroidOptions(resetOnError: false)` excluded from cloud backup and Android 12+ device transfer via `@xml/backup_rules` / `@xml/data_extraction_rules`).
- **Two new versioned storage keys**:
  1. **SSH Key Vault (`herdr_anywhere.v1.keys`)**:
     - Envelope: `{"schemaVersion": 1, "keys": [<SshKeyRecord JSON>...], "quarantined": [...]}`.
     - Stores each key's metadata + `privateKeyPem` + optional `storedPassphrase` (only when `rememberPassphrase == true`).
     - Supports `load()`, `save(SshKeyRecord)` (preserving `quarantined`, enforcing case-insensitive unique `name`), `updatePassphrasePolicy(keyId, {required bool remember, String? passphrase})` (verifying `passphrase` decrypts `privateKeyPem` off-isolate when `remember == true`), `delete(keyId)`, `getSecretRecord(keyId)`, `resetCorruptedStore()`.
  2. **Machine SSH Passwords (`herdr_anywhere.v1.credentials`)**:
     - Envelope: `{"schemaVersion": 1, "passwords": {"<machineId>": "<password>"}, "quarantined": [<{"machineId": "<uuid>", "value": ...}>...]}`.
     - Quarantined schema & fail-closed classification: any invalid entry under `"passwords"` with a valid UUID v4 `machineId` (e.g., non-string/empty value) is quarantined as `{"machineId": "<uuid>", "value": <rawValue>}`; any entry in `"passwords"` or `"quarantined"` lacking a valid UUID v4 `machineId` (or non-object `"passwords"` / non-list `"quarantined"`) classifies the entire blob as whole-blob `corrupt` (matching `SecureKnownHostRepository`'s fail-closed per-key policy).
     - `setPassword(machineId, password)` and `deletePassword(machineId)` remove any matching entry for `machineId` from both `"passwords"` and `"quarantined"`, while preserving other unrelated `"quarantined"` entries untouched.
     - `getPassword(machineId)` returns `CredentialLookupResult` distinguishing `found(password)`, `missing`, `quarantinedForMachine`, `storeCorrupt`, and `storeLocked`.
     - Supports `load()`, `setPassword`, `deletePassword`, `getPassword`, `clearQuarantinedPassword(machineId)`, and `resetCorruptedStore()`.
- **Fail-Closed 3-Mode Storage Health Policy (matching `SSH.md` §6)**:
  - Both `SecureKeyRepository` and `SecureCredentialRepository` classify loads into:
    1. *Per-record invalid entries (`quarantined`)*: valid records load; invalid records are quarantined untouched; UI displays a dismissible warning banner (`KEYS-ERROR` / `CREDENTIALS-ERROR`) without wiping valid entries. For `credentials`, if `<machineId>` is quarantined (`quarantinedForMachine`), connecting that machine fails closed with `credentialStoreCorrupt` until cleared or replaced.
    2. *Whole-blob JSON corruption / unsupported `schemaVersion` / `N > 0` with `0` valid / permanent crypto `PlatformException` (`corrupt`)*: **fails closed** (blocks writes and affected connects, never wipes automatically) and exposes confirmation-gated **Reset Key Vault** (`/keys`) / **Reset Saved Passwords** (`/machines`).
    3. *Transient secure-storage unavailable / locked (`locked`, e.g., `-25308` / Keystore locked)*: **fails closed** (blocks writes and affected connects without destructive reset) and exposes **Retry Read** (`/keys`, `/machines`).
- **`MachineStorageCoordinator` Ordered Write, Compensation & Cross-Store Invariants**:
  - Extend `coordinatorLock` (`AsyncStoreMutex`) to serialize `machineRepository`, `knownHostRepository`, `keyRepository`, `credentialRepository`, `SessionCredentialCache`, and `transportPool`.
  - **Ordered write & compensation contract for `saveMachine` (`SecureKeyValueStore` writes each key independently)**:
    - Parameters: `MachineProfile profile`, `TestConnectionResult? stagedTestResult`, `String? pendingPassword` (non-empty explicit new/staged password), `bool clearStoredPassword = false`, `bool? stagedRememberKeyPassphrase`, `String? stagedKeyPassphrase`, `bool bufferUntilSyncComplete = true`.
    - **Preflight checks before any persistent write**:
      1. Load `machineRepository` (throw if `corrupt`/`locked`).
      2. When `profile.authMode == privateKey`: load `keyRepository` (throw `KeyStoreCorruptException` / `KeyStoreUnavailableException` if blocked; reject if `keyId` missing or quarantined).
      3. When `stagedRememberKeyPassphrase == true && stagedKeyPassphrase != null`: preflight-verify off-isolate via `SshKeyCryptoService` that `stagedKeyPassphrase` decrypts the target key's PEM before mutating any store.
      4. Load `knownHostRepository` whenever `needsOldPinCleanup`, `needsStagedPinWrite`, `(previous == null && autoConnect)`, or `connectionFieldsChanged`.
      5. Load `credentialRepository` whenever writing/deleting a stored password (`authMode == password && rememberPassword && pendingPassword != null`, `clearStoredPassword`, `rememberPassword` turned off, or switching away from `password`). If `credentialRepository` is `corrupt` or `locked` and the save requires writing/deleting a stored password, fail before mutating `machineRepository` (editing an unrelated `tailscaleSsh`/`privateKey` profile or switching `rememberPassword: false` ONLY surfaces blocked error when a stored password write/cleanup is needed; if `previous?.rememberPassword == false` and no password was stored for `id`, switching away or keeping `rememberPassword: false` skips `credentialRepository` cleanup).
    - **Write sequence & rollback**:
      1. Persist `machineRepository.save(validated)`.
      2. Persist password change (`credentialRepository.setPassword` when `password && rememberPassword && pendingPassword != null`, OR `credentialRepository.deletePassword` when `clearStoredPassword || !rememberPassword || authMode != password` and a stored/quarantined entry exists for `id`). If this throws, roll back `machineRepository` (`save(previous)` or `delete(id)`) and rethrow.
      3. Persist `stagedTestResult` TOFU pin (`trustFirstUse` / `replacePin`) AND `stagedRememberKeyPassphrase == true && stagedKeyPassphrase != null` (`keyRepository.updatePassphrasePolicy`) **before** deleting any old host pin (`needsOldPinCleanup`). Snapshot any prior `credentialRepository` password so if Step 3 fails, best-effort rollback restores `credentialRepository`, forgets any newly staged first-use pin, and rolls back `machineRepository`, then rethrows.
      4. Run `needsOldPinCleanup` (`knownHostRepository.forgetPin(previousHostPortKey)`); if this throws, roll back Steps 1–3 cleanly and rethrow.
      5. **Commit point**: Only **after** all persistent writes succeed:
         - Update `SessionCredentialCache`: clear machine password on `clearStoredPassword` / `!rememberPassword` / mode change / password change; populate `SessionCredentialCache.setMachinePassword(id, pendingPassword)` iff `rememberPassword == false && pendingPassword != null && autoConnect`; populate `SessionCredentialCache.setKeyPassphrase(keyId, stagedKeyPassphrase)` iff `stagedRememberKeyPassphrase == false && stagedKeyPassphrase != null && autoConnect`.
         - Invoke `onMachinesCommitted`, trigger `SessionStoreController` endpoint eviction if `username` or `keyId` changed on edit, and dispatch `transportPool` connect / `reconnectIfActive` / `invalidateHostKey`.
  - **`CLEAR` password action in Edit mode**:
    - Clicking **CLEAR** sets `pendingClearPassword = true` and `rememberPassword = false` in draft form state (immediately discarding any staged `_testResult` and aborting any in-flight probe). Entering a non-empty replacement password via **CHANGE PASSWORD** clears `pendingClearPassword = false`; toggling **Remember password** back ON after **CLEAR** keeps `pendingClearPassword = true` until a new password is entered or Save clears the old one. Saving deletes the persisted password from `credentialRepository`, clears `SessionCredentialCache.clearMachinePassword(id)`, keeps `rememberPassword = false` (when `pendingClearPassword == true`) so the machine prompts on next connect (`AUT-CRED-PASSWORD`), and reconnects if active.
  - **Delete machine (`deleteMachine`)**:
    - Loads `machineRepository` + checks `knownHostRepository` (when unshared).
    - When `previous.authMode == AuthMode.password`: if `previous.rememberPassword == true` and `credentialRepository` is `corrupt` or `locked`, throw `CredentialStoreCorruptException` / `CredentialStoreUnavailableException` before deleting the profile; if `!previous.rememberPassword`, allow deleting the profile without accessing `credentialRepository`; if `credentialRepository` is `ready`/`partialQuarantine` and has a stored or quarantined entry for `machineId`, delete it (rolling back profile on error), else skip `deletePassword`.
    - Clears `SessionCredentialCache.clearMachinePassword(machineId)` and conditionally forgets `known_hosts` pin.
  - **Delete key (`deleteKey(keyId)`) — Fail-Closed In-Use Guard**:
    - Under `coordinatorLock`, load `machineRepository`:
      - If `machineLoad.status == corrupt` or `locked`, **abort deletion** (`StorageCorruptException` / `StorageUnavailableException`).
      - If any valid machine in `machineLoad.machines` has `authMode == privateKey && keyId == targetKeyId`, OR if any entry in `machineLoad.quarantined` is uninspectable or has `'keyId' == targetKeyId`, **abort deletion** with `KeyInUseException(referencingProfiles)`.
      - Otherwise delete from `keyRepository` and clear `SessionCredentialCache.clearKeyPassphrase(keyId)`.
  - **Startup, retry & interactive store-block gating (`MachineShellController`)**:
    - `MachineShellController.initialize()` loads `machines`, `known_hosts`, `keys`, and `credentials` under `coordinatorLock`.
    - Track pending startup auto-connect machine IDs per machine (`_pendingStartupAutoConnectIds`, initialized with all `autoConnect == true` machine IDs whose required stores were blocked at startup and removed once connected or manually cancelled/disconnected) instead of a single global `_startupAutoConnectCompleted` boolean, so calling `retryBlockedRead()` / resetting a blocked store automatically connects only the newly unblocked `autoConnect: true` machines without reconnecting manually disconnected hosts.
    - `areKeyConnectionsBlocked`: `true` when `keyRepository` is `corrupt` or `locked` — blocks `privateKey` auto-connect, `connectInteractive`, `retryInteractive`, `reconnectAll`, and `Test Connection` (disabling `CONN`/`RETRY`/`UNLOCK`); `tailscaleSsh` and `password` remain unaffected.
    - `areCredentialConnectionsBlocked`: `true` when `credentialRepository` is `corrupt` or `locked` — blocks `password` machines with `rememberPassword == true` from auto-connect, `connectInteractive`, `retryInteractive`, `reconnectAll`, and saved-password `Test Connection` (disabling `CONN`/`RETRY`/`UNLOCK`); **`password` machines with `rememberPassword == false` (`ask per session`), `tailscaleSsh`, and `privateKey` remain usable interactively** (with the *Remember password* switch inside `AUT-CRED-PASSWORD` disabled with an inline note while `credentials` is blocked).
    - **Initial bootstrap root route (`app/lib/main.dart`)**: Route initial launch to `/machines` whenever `machineLoad.isBlocked || areAllConnectionsBlockedByKnownHosts || machines.isEmpty || areAllConfiguredHostsBlockedByAuthStores` (where `areAllConfiguredHostsBlockedByAuthStores` is `true` iff every saved machine is blocked by `areKeyConnectionsBlocked` or `areCredentialConnectionsBlocked`), keeping `/feed` as initial root whenever at least one configured host is unaffected.

## 3. Transport Authentication, Runtime Credential Prompt & Secret Hygiene

### 3.1 Lifecycle, Error Kinds & Isolate Identity
- **`ConnectionPhase` addition** (`app/lib/src/models/connection_state.dart`):
  - Add `awaitingCredential` alongside `awaitingHostKey` and `awaitingAuthCheck`.
- **`HerdrTransportErrorKind` additions** (`app/lib/src/protocol/errors.dart`):
  - `credentialCancelled` (fatal, non-retryable — user cancelled password or passphrase modal; sets `intent = userDisconnected`).
  - `missingKey` (fatal, non-retryable — referenced `keyId` missing or quarantined in Key Vault).
  - `keyDecryptFailed` (fatal, non-retryable — stored encrypted key passphrase rejected or key PEM corrupt/unsupported/`rounds > 128`).
  - `credentialStoreCorrupt` (fatal, non-retryable — key or credential store corrupt/fail-closed).
- **`MachineTransportState` addition (`transport_messages.dart`)**:
  - Add `CredentialChallenge? credentialChallenge` (containing `handshakeId`, `requestId`, `machineId`, `kind: password | keyPassphrase`, `keyId?`, `keyName?`, `keyFingerprint?`, `allowRemember: bool`, `errorMessage?`) and `bool keyDecryptIsWrongStoredPassphrase = false` (cleared on new connect; set `true` ONLY when `error(keyDecryptFailed)` came from a rejected persisted `storedPassphrase` vs structural/KDF failure).
- **UI-Isolate `SessionCredentialCache` (RAM-only)**:
  - Lives strictly on the UI Isolate inside `TransportPoolController` (same boundary rule as `KnownHostStore`).
  - Ephemeral in-memory maps: `_machinePasswords[machineId]` and `_keyPassphrases[keyId]`.
  - Cleared automatically on: `authDenied` for `password` machines, `keyDecryptFailed` / wrong runtime passphrase, profile edit changing `host`/`port`/`username`/`authMode`/`password`/`rememberPassword`, machine delete, key delete / passphrase policy update, **Clear Session Secrets** action in `/machines` or `/keys` (enabled whenever `SessionCredentialCache.isNotEmpty`), or app exit. Preserved across `AppLifecycleState.paused`/`resumed`.
- **Two-Step Isolate Protocol & Globally Monotonic `requestId` (`HostKeyPresented` Mirror)**:
  - `TransportPoolController` allocates a globally monotonic `int requestId` (shared across all live actors and `TestConnection` probes; never reused).
  - Mirroring `HostKeyPresented` → `VerifyHostKeyReply` → `HostKeyChallenge`:
    1. `TransportIsolate` (`MachineTransportActor` / `TestConnectionActor`) emits `CredentialRequested(correlationId, handshakeId, lookupSeq, authMode, keyId?, retryErrorMessage?, bypassStoredPassphrase: bool)` whenever a handshake needs credentials or key material.
    2. `TransportPoolController` resolves `SecureKeyRepository` / `SecureCredentialRepository` / `SessionCredentialCache` under `storeLock` (clearing RAM cache first whenever `retryErrorMessage != null`):
       - If resolved (or key material returned without needing a prompt), replies immediately with `CredentialReply(correlationId, handshakeId, lookupSeq, requestId: null, needsPrompt: false, password?, privateKeyPem?, isEncrypted?, keyName?, keyFingerprint?, storedPassphrase?, isStoredSecret?)`.
       - If blocked/missing, replies with `CredentialReply(..., storeErrorKind: missingKey | credentialStoreCorrupt | storageUnavailable, errorMessage: ...)`.
       - If a runtime prompt is required, allocates a new global `requestId`, checks `allowRemember` (`!areCredentialConnectionsBlocked` for password, `!areKeyConnectionsBlocked` for key), and sends `CredentialReply(correlationId, handshakeId, lookupSeq, requestId: allocatedId, needsPrompt: true, privateKeyPem?, keyName?, keyFingerprint?, allowRemember: ..., retryErrorMessage: ...)`.
    3. Upon receiving `CredentialReply(needsPrompt: true, requestId: allocatedId)`, `MachineTransportActor` / `TestConnectionActor` sets `MachineTransportState(phase: awaitingCredential, credentialChallenge: CredentialChallenge(...))` and emits `CredentialChallenge` to UI.
    4. UI responds via `RespondCredential(machineId, handshakeId, requestId, secret, {bool remember})` or `CancelCredential(machineId, handshakeId, requestId)`. Both `TransportPoolController` and the target actor ignore any submission whose `(correlationId, handshakeId, requestId)` does not match the active pending challenge. Wrong-passphrase retries emit a fresh `CredentialRequested(..., retryErrorMessage: ...)` which receives a **new** `requestId`.
- **Handshake Timeout, Keepalive, `AppLifecycleState.paused`, Socket-Drop & `InvalidateHostKey` During `awaitingCredential`**:
  - Entering `awaitingCredential` pauses the `15s` connect timeout timer and disables keepalive probes.
  - **Pre-auth socket drop, `paused` lifecycle & recovery**:
    - Each `dartssh2` `onPasswordRequest` / `onUserInfoRequest` wait attaches to a handshake-attempt-scoped `Completer<String?>` stored on `_activePasswordPromptCompleter`.
    - Whenever the underlying TCP/SSH socket closes (`_handleTransportClosed`), `AppLifecycleState.paused`/`detached` occurs, `CancelCredential` fires, `InvalidateHostKey` fires, or the actor resets/disposes, the actor **immediately retires** `_activePasswordPromptCompleter` by completing it with `null` before closing `_sshClient` so `dartssh2` never receives a credential on a dead/superseded attempt.
    - If the socket dropped due to remote idle/`LoginGraceTime` or `AppLifecycleState.paused` (and NOT user Cancel or `InvalidateHostKey`), the actor **keeps `awaitingCredential` latched** on the UI (`_latchedCredentialSocketClosed = true`). When the user submits `RespondCredential`, the actor binds `(submittedPassword, pendingRemember)` strictly to the **next single handshake attempt** and opens a fresh `SSHClient` handshake — which re-runs `onVerifyHostKey` TOFU verification **before** supplying the submitted credential; if that attempt aborts before `authenticated` (e.g., `TOFU-MISMATCH`, `networkError`, `timeout`), `_teardownSession` / `_failConnection` clears that temporary `(submittedPassword, pendingRemember)` immediately.
  - **`InvalidateHostKey(hostPortKey, replacementPin)` extension (`machine_transport_actor.dart`)**:
    - Handle `ConnectionPhase.awaitingCredential` in the `!matchesReplacement` branch alongside `awaitingAuthCheck` when `replacementPin != null` (keeping an in-progress `password` prompt only if it already verified `replacementPin`; otherwise—and always when `_verifiedKeyType == null`—retire `_activePasswordPromptCompleter(null)`, clear `_pendingCredentialRequestId` and `CredentialChallenge`, close any socket, and start a fresh handshake verifying the new host key via TOFU before requesting/sending any credential). When `replacementPin == null` (Forget Host Key), unconditionally abort `awaitingCredential`, retire completer, clear challenge, and transition to `disconnected` with `intent = userDisconnected`.
  - **Focus rule**: Startup `autoConnect` / `Reconnect All` never steals focus (`awaitingCredential` surfaces `Action Required` / `UNLOCK | EDIT` on card until tapped). Single-machine `Connect`, `Retry`, and `Test Connection` auto-open the modal.

### 3.2 `Dartssh2ClientFactory`, Post-Auth Commit & Per-Mode Auth Handshake (`app/lib/src/transport/`)
- **Strict `onUserauthBanner` Scoping**:
  - `onUserauthBanner` Tailscale `check` URL parsing & `AUTH-CHECK` flow execute **strictly** when `authMode == AuthMode.tailscaleSsh`.
  - For `AuthMode.password` and `AuthMode.privateKey`, SSH login banners (`/etc/issue.net`, MOTD pre-auth banners) are completely ignored for auth decisions (never entering `awaitingAuthCheck` and never causing `authDenied`).
- **`partialSuccess` Guard in `Dartssh2ClientFactory` (`ssh_session_client.dart`)**:
  - Because `dartssh2 4.1.0` `SSHClient._handleUserauthFailure` handles `partialSuccess: true` internally by resetting exhausted methods and refilling `identities` (only emitting `'Authentication partially succeeded with'` via `printDebug`), `Dartssh2ClientFactory` hooks `SSHClient.printDebug` / `printTrace` per handshake to detect `'Authentication partially succeeded with'` / `'partialSuccess: true'`, sets a handshake-scoped `sawPartialSuccess = true` flag on `HerdrSshClient`, and immediately closes the `SSHClient` so `publickey` or `password` never loops or chains into a second factor — failing cleanly with fatal `error(authDenied)` + MFA-unsupported hint (*"Multi-factor SSH authentication (`partialSuccess`) is not supported."*).
- **Post-Auth Commit Timing (`CredentialsAuthenticated` Event)**:
  - `TransportPoolController` receives optional `credentialRepository`, `keyRepository`, and `SessionCredentialCache` (all sharing `coordinatorLock`).
  - Immediately after `await client.authenticated` succeeds (and **before** `ping` / Channel 2), `MachineTransportActor` emits `CredentialsAuthenticated(correlationId, handshakeId, authMode, machineId, keyId?, secret, isPassphrase, rememberRequested)`.
  - `TransportPoolController` handles `CredentialsAuthenticated` under `storeLock`:
    - Populates `SessionCredentialCache` (`setMachinePassword` or `setKeyPassphrase`) whenever the secret came from a runtime prompt or bypass-stored prompt (and `rememberRequested == false`, or as fallback if persistence fails).
    - When `rememberRequested == true`: commits `credentialRepository.setPassword` + updates `MachineProfile.rememberPassword = true` in `machineRepository` (notifying `MachineShellController` to reload profiles and dispatching `UpdateMachineProfile` to `MachineTransportActor`), OR calls `keyRepository.updatePassphrasePolicy(keyId, remember: true, passphrase: ...)`. If `corrupt`/`locked` persistence fails here, keep the live SSH session running using `SessionCredentialCache` RAM while surfacing the store error on reload.
- **`AuthMode.tailscaleSsh`**:
  - Unchanged per `SSH.md` §3.2 (`onPasswordRequest: null`, `onUserInfoRequest: null`, `onChangePasswordRequest: null`, `identities: null`).
- **`AuthMode.password`**:
  - **TOFU-first order**: `SSHClient` connects first so `onVerifyHostKey` (TOFU) always executes during KEX **before** any password is requested or transmitted.
  - **Single-attempt password + safe 1-shot PAM `keyboard-interactive` + expired-password handling**:
    - Maintain per-handshake flag `bool _credentialTransmitted = false`.
    - `onPasswordRequest`: if `!_credentialTransmitted`, mark `_credentialTransmitted = true` and supply password; on any subsequent call in the same handshake, return `null`.
    - `onUserInfoRequest(SSHUserInfoRequest req)`: allow 1-shot PAM password fallback **only if** `!_credentialTransmitted`, `req.prompts.length == 1`, `!req.prompts.first.echo`, AND `_isStandardPasswordPrompt(req.prompts.first.promptText)` (matches `"password"` case-insensitively and rejects OTP/2FA keywords: `"otp"`, `"totp"`, `"verification code"`, `"one-time"`, `"passcode"`, `"token"`, `"duo"`, `"authenticator"`). Mark `_credentialTransmitted = true` and return `[password]`; otherwise record `_rejectedMultiFactorPrompt = true` and return `null`.
    - `onChangePasswordRequest(prompt)`: **MUST be provided** as `(prompt) async { _passwordChangeRequired = true; return null; }` (avoiding `dartssh2 4.1.0` force-unwrap `TypeError` on `onChangePasswordRequest!()` when `SSH_MSG_USERAUTH_PASSWD_CHANGEREQ` arrives, cleanly exhausting password auth into fatal `error(authDenied)` with *"Remote account password has expired and must be changed on the host."*).
    - If `SSHAuthFailError` occurs, clear `SessionCredentialCache.clearMachinePassword(machineId)` and fail with fatal `error(authDenied)` + actionable hint (specifically surfacing MFA-unsupported hint if `_rejectedMultiFactorPrompt` or `sawPartialSuccess`, or expired-password hint if `_passwordChangeRequired`).
- **`AuthMode.privateKey`**:
  - **Prompt order (explicit rule)**:
    - Because `dartssh2 4.1.0` `SSHClient` takes `identities` in its constructor before `onVerifyHostKey` runs:
      - If the key is unencrypted, OR has a stored passphrase in `keyRepository` (and `!bypassStoredPassphrase`), OR has a cached passphrase in `SessionCredentialCache`: decrypt off-isolate via `Isolate.run` immediately and pass `identities` to `SSHClient` (`onVerifyHostKey` TOFU still executes during KEX before any public-key signature leaves the device).
      - If the key is encrypted AND has no stored/cached passphrase (or `bypassStoredPassphrase == true`): local key unlock (`awaitingCredential(keyPassphrase)`) executes first (local-only, zero network bytes sent), decrypts in `Isolate.run`, and then constructs `SSHClient` where `onVerifyHostKey` (TOFU) runs before public-key auth packets are sent.
  - **Decryption failure & wrong-stored-passphrase recovery**:
    - If decryption fails on a **runtime-entered** passphrase (`wrongPassphrase`), clear `SessionCredentialCache.clearKeyPassphrase(keyId)`, **stay in `awaitingCredential`** by emitting a new `CredentialRequested(..., retryErrorMessage: "Incorrect passphrase — please try again")` (getting a new `requestId` for `AUT-CRED-ERROR`) — do NOT persist the failed passphrase.
    - If decryption fails on a **persisted `storedPassphrase`** (`wrongPassphrase`), emit fatal `error(keyDecryptFailed)` with `keyDecryptIsWrongStoredPassphrase = true` so `/machines` (`RETRY`) and Diagnostics (`UNLOCK`) can invoke `retryInteractive(machine, bypassStoredPassphrase: true)` to prompt `AUT-CRED-PASSPHRASE` directly (persisting the corrected passphrase via `CredentialsAuthenticated` only if *Remember* is checked and auth succeeds).
    - If the key is structurally unsupported/corrupt/`rounds > 128` (`unsupportedOrCorrupt` / `excessiveKdfRounds`), fail immediately with fatal `error(keyDecryptFailed)` (`keyDecryptIsWrongStoredPassphrase = false`, never prompting; user fixes via `OPEN KEY VAULT`).
    - If the key entry is missing or quarantined, fail immediately with fatal `error(missingKey)`.
  - Configure `SSHClient`: `identities: pairs`, `onPasswordRequest: null`, `onUserInfoRequest: null`, `onChangePasswordRequest: null`.
  - On `SSHAuthFailError`: fail with fatal `error(authDenied)` (*"SSH public key rejected by server. Verify username and ~/.ssh/authorized_keys."* or MFA hint if `sawPartialSuccess`), **keeping** any valid stored/cached passphrase intact since local decryption succeeded.

### 3.3 `TestConnection` Probe Support with Unsaved Credentials
- `TestConnectionRequest` carries `(MachineProfile profile, {required bool isEditing, bool suppressStoredAndCachedPassword = false, String? overridePassword, String? overrideKeyPassphrase})`:
  - `suppressStoredAndCachedPassword` is `true` whenever `isEditing` and the user clicked `CLEAR`, clicked `CHANGE PASSWORD`, or toggled `rememberPassword` OFF.
  - **Credential resolution precedence during probe**:
    - `password` mode: (1) non-empty `overridePassword` typed in form → (2) saved password in `credentialRepository` (ONLY if `isEditing && !suppressStoredAndCachedPassword`) → (3) RAM `SessionCredentialCache` (ONLY if `!suppressStoredAndCachedPassword`) → (4) emit `CredentialRequested` over `ProbeModalBridge` (`AUT-CRED-PASSWORD`).
    - `privateKey` mode: (1) non-empty `overrideKeyPassphrase` → (2) `keyRepository` `storedPassphrase` → (3) RAM `SessionCredentialCache` → (4) emit `CredentialRequested` over `ProbeModalBridge` (`AUT-CRED-PASSPHRASE`). If `overrideKeyPassphrase` or `storedPassphrase` fails decryption, `TestConnection` fails immediately with `keyDecryptFailed` (limiting inline retry to `ProbeModalBridge`).
  - **Zero premature writes & `TestConnectionResult.staged*` semantics**:
    - Probes NEVER write to `credentialRepository`, `keyRepository`, or `knownHostRepository`.
    - `TestConnectionResult` populates `stagedPassword` / `stagedRememberPassword` / `stagedKeyPassphrase` / `stagedRememberKeyPassphrase` **ONLY** from `ProbeModalBridge` answers or explicit `overridePassword` / `overrideKeyPassphrase` (leaving them `null` when resolved silently from saved repositories or `SessionCredentialCache`, so Save never accidentally persists a `rememberPassword == false` RAM-only secret).
    - Upon `FORM-TEST-OK`: sync form `_rememberPassword` (and clear `_pendingClearPassword = false`) to `result.stagedRememberPassword` when non-null; do **not** discard `_testResult` if the user toggles `Remember password` afterwards (the current form switch `profile.rememberPassword` wins at Save time). Discarding `_testResult` / aborting probes happens immediately if the user edits `host`, `port`, `username`, `authMode`, `keyId`, or `overridePassword`, or taps `CLEAR`/`CHANGE PASSWORD`.

### 3.4 Secret Hygiene Invariants
- Passwords, passphrases, and `privateKeyPem` are NEVER placed in `HerdrTransportError.message`, `HerdrTransportError.diagnostics`, `MachineTransportState`, `SshKeyParseException.message`, logs, or `toString()`.
- Edit-mode UI (`AUT-FORM-PASSWORD-EDIT`) never echoes saved passwords or saved passphrases into `TextEditingController` in cleartext: displays `Saved in Keychain/Keystore` (or `Saved password corrupted/quarantined` if quarantined) with **CHANGE PASSWORD** (plus **Cancel Change** toggle once active) and **CLEAR** actions ONLY when editing an existing `password` profile that actually has a saved or quarantined entry in `credentialRepository`; otherwise (`rememberPassword == false` with no stored entry, or switching from `TAILSCALE`/`KEY` to `PASSWORD` in Edit mode) renders the direct `AUT-FORM-PASSWORD` `SSH Password` input.

## 4. UI & Mockup Specification (`docs/specs/mockups/AUT.html`, `v0.2` `0px` CLI Design System)

All screens use `NAV.md` §4.0 `0px` CLI tokens (`#090d12` / `#f2f4f7`, `Inter` + `JetBrains Mono`, `HerdrThemeTokens`, AST anti-drift guard, Dark & Light WCAG AA `>= 4.5:1` contrast) and `NAV.md` §4.0 touch-target rules (`>= 48x48dp` interactive hit boxes on all form fields, segmented controls, select rows, `SHOW`/`HIDE` toggles, switches, key rows, and modal buttons, while preserving `NAV.md` §4.0 compact-chrome exceptions for `38dp`/`32dp` `HerdrTopBar` and `36dp` inline host-row CLI buttons inside `>= 56dp` rows).

### 4.1 New & Updated `design_system/` Primitives (Primitive Parameters Only)
- **`HerdrSecondaryButton`**: update enabled border color from `tokens.borderStrong` to `tokens.accent` (`surfaceElevated` fill, `tokens.fg` label, `tokens.borderStrong` when disabled) so clickable secondary buttons stand out clearly from input fields and static bordered containers across Dark and Light themes.
- **`HerdrSegmentedControl`**: `0px` framed CLI multi-option selector (`List<String> labels`, `int selectedIndex`, `ValueChanged<int>? onChanged`, `minHeight: 48dp`), active segment styled with `tokens.surfaceElevated`, `tokens.accent` text + `2px` bottom rule.
- **Password / secret visibility support on `HerdrTextField`**: optional `bool allowVisibilityToggle` (`SHOW` / `HIDE` `>= 48x48dp` suffix hit target, `autocorrect: false`, `enableSuggestions: false`, `obscureText: true` by default).
- **`HerdrSelectField`**: `0px` tappable selector row (`minHeight: 48dp`) displaying label, selected value summary + optional `HerdrStatusPill`, and trailing `▾` chevron.

### 4.2 Exact Screen & State Catalog (`docs/specs/mockups/AUT.html`)

#### Group 1 — Host Profile Form (`FORM-NEW` / `FORM-EDIT`)
1. **`AUT-FORM-TAILSCALE`** (`/machines/new`, happy): `HerdrSegmentedControl` (`TAILSCALE | PASSWORD | KEY`), `Port: 22` (`HerdrReadOnlyBadge` `FIXED 22`), `Tailscale SSH (Keyless)` notice, `tailscaleHostWarningHint` when non-Tailscale IP entered, `SAVE & CONNECT` / `TEST CONNECTION`.
2. **`AUT-FORM-KEY`** (`/machines/new`, happy): `KEY` active, `Port` editable numeric field (`1..65535`, default `22`), `SSH Key` `HerdrSelectField` + inline `MANAGE KEYS →` link (`/keys`), no `tailscaleHostWarningHint`.
3. **`AUT-FORM-PASSWORD`** (`/machines/new`, happy): `PASSWORD` active, `Port` editable (`2222`), `SSH Password` optional masked field (`SHOW`/`HIDE`, allowed blank on `FORM-NEW` even when `rememberPassword == true` so runtime `AUT-CRED-PASSWORD` prompts on first connect), `Remember password in Keychain/Keystore` `HerdrSwitch` (default ON), helper note explaining ask-per-session behavior when OFF.
4. **`AUT-FORM-PASSWORD-EDIT`** (`/machines/:id/edit`, edge): Saved `password` profile in edit mode when a saved or quarantined password exists in `credentialRepository`; password is never echoed in cleartext — shows `Saved in Keychain/Keystore` (or `Saved password corrupted/quarantined`) badge + `CHANGE PASSWORD` (revealing masked input + `CANCEL CHANGE` toggle; requires non-empty input on `SAVE`/`TEST CONNECTION` while active) & `CLEAR` buttons, `Forget Host Key` (opening confirmation modal), and `Delete Machine` (opening confirmation modal).
5. **`AUT-FORM-TEST-OK`** (`/machines/new`, happy): Inline `ok` top banner showing verified host key (`staged until Save`), `Herdr 0.9.0 • Protocol 22`, auth method + bridge/socket, `TEST CONNECTION` hidden while banner active, and full editable field set preserved below (`key`, `password`, or `tailscale` fields, session, custom socket path, auto-connect).
6. **`AUT-FORM-TEST-ERROR`** (`/machines/new#test-error`, error): Inline `danger` top banner with actionable auth failure hint (`authDenied`, `keyDecryptFailed`, `missingKey`), keeping full editable field set intact below.

#### Group 2 — SSH Key Vault (`/keys`)
7. **`AUT-KEYS-EMPTY`** (`/keys`, edge): Top bar (`‹ HOSTS`, `SSH KEYS (0)`), empty-state CLI card with primary **GENERATE ED25519 KEY** and secondary **IMPORT KEY**.
8. **`AUT-KEYS-LIST`** (`/keys`, happy): List of saved keys (`name`, `keyType` chip, `SHA256:...` fingerprint, `UNENCRYPTED` / `PASSPHRASE SAVED` / `ASK PASSPHRASE`, host usage count), top-bar `IMPORT` / `GENERATE`, `CLEAR SESSION SECRETS` when `SessionCredentialCache.isNotEmpty`, and dismissible `KEYS-ERROR` warning banner (**Dismiss** only) when `SecureKeyRepository` has quarantined per-record entries.
9. **`AUT-KEYS-CORRUPT`** (`/keys`, error): Fail-closed danger banner (`Key Vault Corrupted`) disabling key actions/key connects until confirmation-gated **RESET KEY VAULT** modal.
10. **`AUT-KEYS-LOCKED`** (`/keys`, error): Fail-closed warning banner (`Keychain / Keystore Locked`) with **RETRY READ** and zero destructive reset.
11. **`AUT-KEY-GENERATE`** (`/keys/generate`, happy): `Key Name` (unique), optional `Passphrase` + `Confirm Passphrase` (`SHOW`/`HIDE`), `Remember passphrase in Keychain/Keystore` switch, optional `Comment` (default `herdr-anywhere`), and **GENERATE KEY**.
12. **`AUT-KEY-GENERATED`** (`/keys/:id`, happy): Confirmation banner, `Public Key (authorized_keys)` `HerdrMonoBox` with **COPY PUBLIC KEY** instruction (`~/.ssh/authorized_keys`), metadata (`SHA256:...`, `ED25519`, passphrase policy), and **USE IN NEW HOST** CTA (wired in `AUT-P4`; hidden/omitted until `AUT-P4` adds Key mode on `MachineFormScreen`). Private PEM is never shown after save.
13. **`AUT-KEY-IMPORT-PASTE`** (`/keys/import`, happy): Segmented mode (`PASTE PEM | IMPORT FILE`), `Key Name`, multiline monospace `Private Key PEM` (`64 KiB` max), dynamic passphrase section when `isEncryptedPem == true`, `Remember passphrase` switch, and **VERIFY & SAVE KEY**.
14. **`AUT-KEY-IMPORT-FILE`** (`/keys/import?mode=file`, happy): `IMPORT FILE` mode with **CHOOSE KEY FILE** (`file_selector` wildcard picker supporting extensionless `id_ed25519`), selected filename + byte size preview, editable `Key Name`, and conditional passphrase input.
15. **`AUT-KEY-IMPORT-ERROR`** (`/keys/import`, error): Inline `danger` error banner showing sanitized actionable rejection (`.ppk`, PKCS#8, `.pub`, `> 64 KiB`, `rounds > 128`, AEAD cipher, multi-key, invalid UTF-8 `FormatException`, or wrong passphrase).
16. **`AUT-KEY-DETAIL`** (`/keys/:id`, happy): Rename key, copy `authorized_keys` public key, view `keyType` / `SHA256:...` / referencing hosts, update passphrase policy (Passphrase Policy section hidden when `!isEncrypted`; when `isEncrypted && !hasStoredPassphrase`, **Save Passphrase** enabled and **Forget Saved Passphrase** disabled/hidden; when `isEncrypted && hasStoredPassphrase`, **Forget Saved Passphrase** immediate + **Change Saved Passphrase** enabled — both Save/Change open a non-dismissible `HerdrModalDialog` masked prompt with `SHOW`/`HIDE` verifying decryption off-isolate via `Isolate.run` and surfacing wrong-passphrase errors inline inside the modal), and **DELETE KEY**.
17. **`AUT-DELETE-KEY-CONFIRM`** (`/keys/:id#delete`, edge): Non-dismissible `HerdrModalDialog` confirming permanent deletion of an unused key.
18. **`AUT-DELETE-KEY-IN-USE`** (`/keys/:id#in-use`, error): Non-dismissible `HerdrModalDialog` blocking deletion while referenced by 1+ saved `MachineProfile`s (or quarantined/blocked `machines` store), listing affected machine names.

#### Group 3 — Runtime Credential Prompt, `/machines`, Diagnostics & `/feed` Precedence
19. **`AUT-CRED-PASSWORD`** (`/machines#cred-pwd`, happy/edge): Non-dismissible `HerdrModalDialog` (`SSH PASSWORD REQUIRED`, `username@host:port`), masked `Password` input (`SHOW`/`HIDE`), `Remember password in Keychain/Keystore` toggle (disabled with inline note when `areCredentialConnectionsBlocked == true`), **Connect**, and **Cancel**.
20. **`AUT-CRED-PASSPHRASE`** (`/machines#cred-key`, happy/edge): Non-dismissible `HerdrModalDialog` (`KEY PASSPHRASE REQUIRED`, key name + `SHA256:...` + `username@host:port`), masked `Passphrase` input (`SHOW`/`HIDE`), `Remember passphrase in Keychain/Keystore` toggle (disabled with inline note when `areKeyConnectionsBlocked == true`), **Unlock & Connect**, and **Cancel**.
21. **`AUT-CRED-ERROR`** (`/machines#cred-err`, error): `AUT-CRED-PASSPHRASE` staying open on `wrongPassphrase` with inline `danger` alert (*"Incorrect passphrase — please try again"*), cleared/focused input, and **Unlock & Connect** / **Cancel**.
22. **`AUT-MACHINES-LIST`** (`/machines`, happy): Updated `MachinesScreen` with `KEYS` button in top bar, optional `CLEAR SESSION SECRETS`, `credentials` store 3-mode recovery banners (`CREDENTIALS-ERROR` warning + **Dismiss**, `CREDENTIALS-LOCKED` + **Retry Read**, `CREDENTIALS-CORRUPT` + confirmation-gated **Reset Saved Passwords**), custom `:port` + `TS`/`KEY`/`PWD` auth badges, whole-row tap (`connected` → `/feed`, `awaitingCredential` → security modal, `error` → Diagnostics), and uniform `[Primary Action | EDIT]` row buttons (`awaitingCredential`: `UNLOCK | EDIT`; `error(keyDecryptFailed)` / `error(missingKey)` / `error(authDenied)`: `RETRY | EDIT`, with `RETRY` disabled on `privateKey` hosts when `areKeyConnectionsBlocked` or `password` (`rememberPassword == true`) hosts when `areCredentialConnectionsBlocked`, and `RETRY` prompting `AUT-CRED-PASSPHRASE` when `keyDecryptIsWrongStoredPassphrase == true`).
23. **`AUT-DIAG-CONNECTED`** (`/machines/:id/diagnostics`, happy): Shows `Auth Mode` (`Tailscale SSH`, `Password`, `Public Key (<keyName>)`), `Endpoint` (`host:port`), `Forget Host Key` (confirmation-gated), and zero Tailscale `check` hints for classic modes.
24. **`AUT-DIAG-ERROR`** (`/machines/:id/diagnostics`, error): Shows classic-SSH `authDenied` / `keyDecryptFailed` / `missingKey` / `credentialStoreCorrupt` troubleshooting hints, **Unlock** (`phase == awaitingCredential` OR `error(keyDecryptFailed)` with `keyDecryptIsWrongStoredPassphrase == true`, opening `AUT-CRED-PASSPHRASE` via `bypassStoredPassphrase: true`), **Open Key Vault** (for `missingKey` / `keyDecryptFailed`), **Retry**, **Edit Profile**, and confirmation-gated **Forget Host Key**.
- **`FeedShellScreen` Precedence (`NAV.md` §4.2 extension)**:
  - Extends `NAV-HOST-SWITCHER`, `FEED-STALE` (previously synced host), and mixed `all/` inline non-live host rows to treat `ConnectionPhase.awaitingCredential` with strict security precedence (alongside `awaitingHostKey`, `awaitingAuthCheck`, and `error(hostKeyMismatch)`): surfaces **`UNLOCK`** (popping any open `HerdrTopSheet` so `/feed` is `ModalRoute.isCurrent` before opening `showMachineSecurityModal`) while keeping unaffected live hosts usable in mixed `all/` scope.

## Plans

### AUT-P1: Domain Models, Key Crypto Service & Encrypted Key/Credential Storage
- **Scope**:
  - Add `pinenacl` (direct MIT dep, already in `app/pubspec.lock`) to `app/pubspec.yaml` and register `AuthMode.password` & `AuthMode.privateKey` in `connection_state.dart`.
  - Extend `MachineProfile` (`schemaVersion: 1` backward-compatible `keyId`, `rememberPassword`, unlocked `port` when `authMode != tailscaleSsh`, `tailscaleHostWarningHint` suppressed for classic SSH).
  - Add `SshKeyEntry`, `SshKeyRecord`, `SshKeyOrigin`, `HerdrTransportErrorKind` (`credentialCancelled`, `missingKey`, `keyDecryptFailed`, `credentialStoreCorrupt`), `ConnectionPhase.awaitingCredential`, and update all existing exhaustive switches (`machine_formatting.dart`, etc.) so `flutter analyze --fatal-infos` stays green.
  - Implement `SshKeyCryptoService` (`app/lib/src/crypto/`): preflight format/PEM-block checks (`.ppk`, PKCS#8, `.pub`, multi-block, `> 64 KiB`), `OpenSSHKeyPairs.decode` cipher/AEAD/bcrypt `rounds <= 128` DoS guard, `isEncryptedPem`-guarded `fromPem` (`null` passphrase when unencrypted), sanitized `SshKeyParseException` (covering `SSHKeyDecryptError('Invalid passphrase')`, encrypted PKCS#1 `SSHKeyDecodeError`, and encrypted SEC1 failures), `Isolate.run` offloading, `pinenacl` CSPRNG + `OpenSSHEd25519KeyPair` generation (`OpenSSHKeyPairs.defaultBcryptRounds`), and canonical `SHA256:...` + `authorized_keys` formatting.
  - Implement `SecureKeyRepository` (`herdr_anywhere.v1.keys`), `SecureCredentialRepository` (`herdr_anywhere.v1.credentials` with `{"machineId", "value"}` quarantine entries & fail-closed UUID v4 validation), `SessionCredentialCache` (RAM-only), and extend `MachineStorageCoordinator` & `MachineShellController` under `coordinatorLock` (ordered write/compensation contract with `stagedKeyPassphrase` preflight + `updatePassphrasePolicy` before `needsOldPinCleanup`, `CLEAR`/`!rememberPassword`/mode-switch cleanup, fail-closed `deleteKey` in-use + quarantined/blocked guard, `deleteMachine` `!rememberPassword` vs `rememberPassword` `credentials` handling, per-machine `_pendingStartupAutoConnectIds`, `areKeyConnectionsBlocked`/`areCredentialConnectionsBlocked` gating, and `connectionFieldsChanged` on `port`/`authMode`/`keyId`/password change).
  - Extend `app/test/protocol/pure_dart_import_test.dart` to scan `app/lib/src/crypto/` alongside `models/`, `protocol/`, and `session/`.
- **Temporary restrictions**:
  - No live `dartssh2` password/key transport wiring yet (delivered in `AUT-P2`).
  - No `file_selector` UI or `/keys` / form / modal screens yet (delivered in `AUT-P3` and `AUT-P4`).
- **Acceptance**:
  - Pure-Dart unit tests verify backward-compatible `MachineProfile` JSON load/save for existing `tailscaleSsh` records, `keyId`/`port`/`rememberPassword` validation across all 3 `AuthMode`s, `SshKeyCryptoService` parsing & Ed25519/PKCS#1 RSA/SEC1 round-trips (encrypted & unencrypted, `passphrase: null` safety, AEAD & `rounds > 128` DoS rejection, encrypted PKCS#1 wrong-passphrase mapping, `.ppk`/PKCS#8/`.pub`/multi-block/`> 64 KiB` sanitized rejections), unique case-insensitive key names, 3-mode (`ready`/`quarantined`/`corrupt`/`locked`) fail-closed storage behavior on both new repositories (including `{"machineId", "value"}` quarantine and non-UUID blob rejection), `deleteKey` fail-closed guard when referenced/quarantined/blocked, ordered save compensation/rollback (including `updatePassphrasePolicy` before `needsOldPinCleanup`), per-machine `_pendingStartupAutoConnectIds` recovery, and secret-free `toString()` / diagnostics.
  - `make check` (`dart format`, `flutter analyze --fatal-infos`, `flutter test`) and updated `pure_dart_import_test.dart` pass cleanly.
- **Technical notes**:
  - Keep `app/lib/src/crypto/` and `app/lib/src/models/` pure Dart (`dart:isolate`, `dartssh2`, `pinenacl`, no Flutter UI imports).
  - Never include real-looking private keys in test fixtures that trigger `gitleaks`; generate synthetic Ed25519 keys dynamically in tests via `SshKeyCryptoService.generateEd25519(...)`.

### AUT-P2: Classic SSH Transport (`password`, `privateKey`), `awaitingCredential` & `TestConnection`
- **Scope**:
  - Extend `HerdrSshClientFactory` / `Dartssh2ClientFactory` to dispatch per `AuthMode`:
    - `tailscaleSsh`: unchanged (`none` + `onUserauthBanner` Tailscale check).
    - `password`: single-attempt `onPasswordRequest` + 1-shot non-echo standard-prompt PAM `onUserInfoRequest` fallback (rejecting OTP/2FA/multi-prompt) + non-crashing `onChangePasswordRequest` returning `null` for expired passwords, `identities: null`.
    - `privateKey`: `Isolate.run`-decrypted `List<SSHKeyPair>` `identities`, `onPasswordRequest: null`, `onUserInfoRequest: null`, `onChangePasswordRequest: null`.
    - Detect `partialSuccess: true` via `SSHClient.printDebug`/`printTrace` hook and immediately abort/close `SSHClient` (preventing `publickey` loops and surfacing MFA-unsupported `authDenied`).
    - Scope `onUserauthBanner` Tailscale URL checks strictly to `AuthMode.tailscaleSsh`.
  - Implement the 2-step `HostKeyPresented`-mirror Isolate protocol (`CredentialRequested` → `CredentialReply` → `CredentialChallenge`) with UI-side `TransportPoolController`-allocated globally monotonic `requestId`, `CredentialsAuthenticated` post-auth commit handler (committing *Remember* choices & notifying `MachineShellController` only after `client.authenticated` succeeds), and `RespondCredential`/`CancelCredential`.
  - Implement `ConnectionPhase.awaitingCredential` in `MachineTransportActor`: pause `15s` connect timer, disable keepalive, retire `_activePasswordPromptCompleter` on socket close/`paused`/cancel/invalidate, latch socket drops & `paused` for fresh TOFU-verified retry on submit (clearing one-shot post-latch secrets if the retry fails before `authenticated`), extend `InvalidateHostKey` (`!matchesReplacement` + `replacementPin == null`) to abort `awaitingCredential`, inline retry (`new requestId`) on runtime `wrongPassphrase`, `keyDecryptIsWrongStoredPassphrase` + `bypassStoredPassphrase` retry support, fatal `keyDecryptFailed` on structural/KDF failures, and RAM cache clearing.
  - Extend `TestConnection` probes (`TestConnectionRequest` with `isEditing`/`suppressStoredAndCachedPassword`, and `TestConnectionResult` `staged*` populated strictly from `ProbeModalBridge` / explicit `override*`) with zero premature disk persistence.
- **Prototype**:
  - **Before** wiring full `MachineTransportActor` changes, extend the repository's custom raw-SSH test fixture [`app/test/support/mock_ssh_server.dart`](../../app/test/support/mock_ssh_server.dart) (`MockSshServer`) to support RFC 4252 `"password"`, `"keyboard-interactive"` (`SSH_MSG_USERAUTH_INFO_REQUEST`/`RESPONSE`, `partialSuccess`, and `SSH_MSG_USERAUTH_PASSWD_CHANGEREQ`), `"publickey"` (`ssh-ed25519` / `ssh-rsa` signature verification, plus `partialSuccess` loop guard test), explicit non-`22` port binding, and `succeededAuthMethod` recording, and run a focused spike verifying:
    1. `SSHClient` authenticates with `password` and 1-shot single-prompt `keyboard-interactive` without infinite retry loops, rejects OTP/multi-prompt/`partialSuccess` cleanly (via `printDebug`/`printTrace` hook), and handles `SSH_MSG_USERAUTH_PASSWD_CHANGEREQ` without `TypeError`.
    2. `SSHClient` authenticates with decrypted `OpenSSHEd25519KeyPair` (`identities`) when `onPasswordRequest: null` and `onUserInfoRequest: null` (and aborts cleanly on `partialSuccess: true` without looping).
    3. `SSHClient` ignores `SSH_MSG_USERAUTH_BANNER` containing arbitrary text or URLs cleanly when `authMode != tailscaleSsh`.
  - **Pass criteria**: Mock SSH server integration tests pass scenarios 1–3 under `cd app && flutter test`. **Fail fallback**: If `dartssh2 4.1.0` fails on 1-shot `keyboard-interactive`, `onChangePasswordRequest`, `partialSuccess` abort, or `OpenSSHEd25519KeyPair` auth without patching, park with a `blocked` stamp.
- **Temporary restrictions**:
  - UI prompt modal and form fields are wired in `AUT-P4`; `MachineShellController` exposes `respondCredential`, `cancelCredential`, `retryInteractive(..., bypassStoredPassphrase:)`, and `clearSessionSecrets` ready for UI.
- **Acceptance**:
  - Unit and `MockSshServer` integration tests verify: `password` auth success, `authDenied` RAM wipe & zero persistence of rejected password, 1-shot PAM `keyboard-interactive` success, OTP/multi-prompt/`partialSuccess` abort & rejection (on both `password` and `privateKey`), expired-password `PASSWD_CHANGEREQ` handling, `privateKey` auth (unencrypted, stored passphrase, runtime passphrase, runtime `wrongPassphrase` retry loop in `awaitingCredential`, wrong stored passphrase `keyDecryptIsWrongStoredPassphrase` + `bypassStoredPassphrase` recovery, structural/`rounds > 128` -> fatal `keyDecryptFailed`), SSH banner ignored in classic modes, retired completer on socket drop & `AppLifecycleState.paused` + fresh TOFU recheck on submit + pre-auth failure clearing post-latch secret, `InvalidateHostKey` (`!matchesReplacement` and `null`) in `awaitingCredential`, `requestId` stale-submission rejection, `TestConnection` `suppressStoredAndCachedPassword` & staged-only `TestConnectionResult` (zero premature disk writes), and zero secrets in error/diagnostic strings.
  - `make check` passes cleanly.
- **Technical notes**:
  - Keep `SSHKeyPair.fromPem` decryption inside `Isolate.run` invoked from `TransportIsolate` so `SendPort` messages never carry cryptographic key instances and sibling actors never stall.

### AUT-P3: SSH Key Vault UI (`/keys`), `file_selector` Import & CLI Input Primitives
- **Scope**:
  - Add `file_selector: ^1.0.4` (BSD-3-Clause) to `app/pubspec.yaml`, verify ALL resolved transitive Dart & native platform implementation licenses (`flutter pub deps` / `app/pubspec.lock`) comply with `CONTRIBUTING.md`, and implement `KeyFilePicker` abstraction (`FileSelectorKeyFilePicker` in production, injectable mock in tests) enforcing `64 KiB` pre-decode cap + strict UTF-8 `FormatException` handling + wildcard type groups (`*/*`, `public.item`, `public.data`, `public.text`).
  - Add `HerdrSegmentedControl`, `HerdrSelectField`, and password `SHOW`/`HIDE` visibility toggle on `HerdrTextField` in `app/lib/src/design_system/`, and update `HerdrSecondaryButton` in `app/lib/src/design_system/herdr_buttons.dart` so its enabled border uses `tokens.accent` (`tokens.borderStrong` when disabled), keeping strict `design_system_boundary_test.dart` primitive-only arguments and `>= 48x48dp` interactive hit targets.
  - Implement `/keys` screens (`KeysListScreen`: `AUT-KEYS-EMPTY`, `AUT-KEYS-LIST`, dismissible `KEYS-ERROR` warning banner, `AUT-KEYS-CORRUPT` + confirmation-gated `Reset Key Vault`, `AUT-KEYS-LOCKED`; `KeyGenerateScreen`: `AUT-KEY-GENERATE`, `AUT-KEY-GENERATED`; `KeyImportScreen`: `AUT-KEY-IMPORT-PASTE`, `AUT-KEY-IMPORT-FILE`, `AUT-KEY-IMPORT-ERROR`; `KeyDetailScreen`: `AUT-KEY-DETAIL` with modal-based `Save Passphrase` / `Change Saved Passphrase` + immediate `Forget Saved Passphrase`, `AUT-DELETE-KEY-CONFIRM`, `AUT-DELETE-KEY-IN-USE`).
  - Wire `/keys` route in `app/lib/main.dart` and add `KEYS` navigation entry on `/machines` top bar.
- **Temporary restrictions**:
  - `USE IN NEW HOST` CTA on `AUT-KEY-GENERATED` is omitted/deferred until `AUT-P4` delivers Key mode on `MachineFormScreen`.
  - Add/Edit Machine form still uses existing `Tailscale SSH` fields and runtime credential modal lives in `AUT-P4`.
- **Acceptance**:
  - `flutter pub deps` confirms all transitive dependencies of `file_selector` satisfy `CONTRIBUTING.md` permissive license policy.
  - Widget tests verify all Group 2 states (`AUT-KEYS-EMPTY`..`AUT-DELETE-KEY-IN-USE`, plus `KEYS-ERROR` dismissible warning banner and modal-based `Save`/`Change Passphrase` with inline wrong-passphrase error), `HerdrSecondaryButton` (`tokens.accent` enabled border / `tokens.borderStrong` disabled border in `herdr_theme_and_primitives_test.dart`), and new `design_system/` primitives in both Dark & Light themes across `390×780`, `768×1024`, and `844×390`, including `>= 48x48dp` edge-tap tests on `HerdrSegmentedControl`, `HerdrSelectField`, and `SHOW`/`HIDE` toggle, `file_selector` `> 64 KiB` / invalid UTF-8 `FormatException` / `.ppk` / PKCS#8 / `.pub` / AEAD / `rounds > 128` rejections, Ed25519 generation + public key copy (never exposing private PEM after save), and `AUT-DELETE-KEY-IN-USE` blocking deletion while referenced or when `machines` store is blocked.
  - `design_system_boundary_test.dart`, `anti_drift_guard_test.dart`, and `make check` pass cleanly.
- **Technical notes**:
  - Never display or prefill private key PEM text anywhere after initial save (`AUT-KEY-DETAIL` and `AUT-KEY-GENERATED` display `publicKeyAuthorized` and `fingerprintSha256` only).

### AUT-P4: Machine Form Auth Selector, Runtime Credential Modals, Diagnostics & `/feed` Precedence
- **Scope**:
  - Update `MachineFormScreen` (`AUT-FORM-TAILSCALE`, `AUT-FORM-KEY`, `AUT-FORM-PASSWORD`, `AUT-FORM-PASSWORD-EDIT`, `AUT-FORM-TEST-OK`, `AUT-FORM-TEST-ERROR`): `HerdrSegmentedControl` (`TAILSCALE | PASSWORD | KEY`), editable `Port` (`1..65535`) for classic modes, `SSH Key` selector + `MANAGE KEYS →`, masked `SSH Password` (blank allowed on `FORM-NEW`; non-echoing `Saved in Keychain/Keystore` / `corrupted` badge + `CHANGE PASSWORD` with `CANCEL CHANGE` + `CLEAR` only when saved/quarantined entry exists in Edit mode), wire `USE IN NEW HOST` on `AUT-KEY-GENERATED` (`AUT-P3` deferral lifted), and full `TestConnection` staging (`stagedRememberPassword` sync without invalidating on switch toggle) + `ProbeModalBridge` credential prompting.
  - Update `security_modals.dart` (`AUT-CRED-PASSWORD`, `AUT-CRED-PASSPHRASE`, `AUT-CRED-ERROR`) for non-dismissible runtime password/passphrase entry (`barrierDismissible: false`, `PopScope(canPop: false)`), optional *Remember in Keychain/Keystore* toggle (disabled with inline note when target store blocked; committed only after auth succeeds), inline wrong-passphrase retry (`new requestId`), and `ProbeModalBridge` support.
  - Update `MachinesScreen` (`AUT-MACHINES-LIST`: `KEYS` top-bar button, `CLEAR SESSION SECRETS`, `credentials` store 3-mode recovery banners `CREDENTIALS-ERROR` / `CREDENTIALS-LOCKED` / `CREDENTIALS-CORRUPT` + confirmation-gated `Reset Saved Passwords`, custom `:port` + `TS`/`KEY`/`PWD` auth badges, `UNLOCK | EDIT` on `awaitingCredential`, `RETRY | EDIT` on auth/key errors with store-block disablement and wrong-stored-passphrase `bypassStoredPassphrase` prompting, `autoConnect` never stealing focus), `MachineDiagnosticsScreen` (`AUT-DIAG-CONNECTED`, `AUT-DIAG-ERROR` with `UNLOCK` for `awaitingCredential` & wrong-stored-passphrase `keyDecryptFailed`), `app/lib/main.dart` (`areAllConfiguredHostsBlockedByAuthStores` startup routing to `/machines`), `SessionStoreController` (`username`/`keyId` edit eviction), and `FeedShellScreen` (`NAV-HOST-SWITCHER`, `FEED-STALE`, and mixed `all/` inline non-live host rows extending security precedence to `awaitingCredential` -> `UNLOCK`).
- **Acceptance**:
  - **Automated PR gate** (required before squash-merge):
    - Widget & integration tests verify all Group 1 & Group 3 states (`AUT-FORM-TAILSCALE`..`AUT-FORM-TEST-ERROR`, `AUT-CRED-PASSWORD`..`AUT-DIAG-ERROR`, `credentials` 3-mode banners + `Reset Saved Passwords`, `rememberPassword == false` remaining usable with *Remember* toggle disabled when `credentials` blocked, `main.dart` startup routing to `/machines` when all hosts blocked by `keys`/`credentials`, `bypassStoredPassphrase` `UNLOCK`/`RETRY` flow, and `FeedShellScreen` `awaitingCredential` `UNLOCK` precedence across `NAV-HOST-SWITCHER`, `FEED-STALE`, and mixed `all/` inline rows) in both Dark & Light themes across `390×780`, `768×1024`, and `844×390`.
    - End-to-end integration test with extended `MockSshServer` (binding custom port `!= 22`) + mock `herdr.sock` verifies full `NAV` `/feed` flow over `password` (custom port, remember ON & OFF) and `privateKey` (generated Ed25519 key with passphrase), plus `username`/`keyId` edit cache eviction.
    - `design_system_boundary_test.dart`, `anti_drift_guard_test.dart`, `make check`, and `cd app && flutter build apk --release` pass cleanly.
  - **Owner manual device gate** (required before closing `AUT` as `done`):
    - Test on real Pixel / mobile device against a real `openssh-server` (`sshd`) host on a custom port (or port `22`): (1) Password login (with `Remember` ON -> cold-start auto-connect, and `Remember` OFF -> runtime prompt), (2) In-app generated Ed25519 key (with passphrase) copied to `~/.ssh/authorized_keys`, and (3) Imported encrypted key file (`id_ed25519`), attaching screenshots/verification notes to `#29` before `/sdp:approve AUT`.
- **Technical notes**:
  - Verify `gitleaks` stays green across all test fixtures by generating Ed25519 keys dynamically in tests instead of committing static PEM strings.
