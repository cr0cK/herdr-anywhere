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

`AUT` builds on [`SSH`](SSH.md) (`v0.1`) and uses [`NAV`](NAV.md) §4.0's `v0.2` `0px` CLI design system to add classic OpenSSH (`sshd`) authentication to `herdr-anywhere`: **Password** (including single-prompt `keyboard-interactive` PAM fallback), **Private Key** (with a reusable Key Vault supporting PEM paste, native file import, in-app Ed25519 generation, and optional passphrase), and **custom SSH ports (`1..65535`)** for machines not reachable via Tailscale SSH. All existing `SSH` §1–§6 transport, TOFU, storage-resilience, and `NAV` session/feed contracts remain preserved for `tailscaleSsh` and extended cleanly to the new authentication modes.

## 1. Scope, `builds-on: SSH` Continuity & Explicit Boundaries

- **Continuity with `SSH` and `NAV`**:
  - Preserves `SSH` §1–§6 (`TransportIsolate`, Protocol 22 NDJSON client, bounded 6-slot RPC + Channel 2 + `max 2` pane streams, TOFU `known_hosts` keyed by `hostPortKey`, fail-closed 3-mode storage recovery, and `nav`-reskinned `v0.2` CLI components per `NAV` §4.0).
  - Keeps `tailscaleSsh` unchanged: port remains fixed to `22`, authentication uses RFC 4252 `"none"` with `onUserauthBanner` Tailscale `check` URL handling, and non-Tailscale IPs surface the non-blocking `tailscaleHostWarningHint`.
  - Extends `SSH` §5, §6, §3.2, and §7.1–§7.4:
    - Unlocks editable `port` (`1..65535`, default `22`) when `authMode != tailscaleSsh`, so TOFU `known_hosts` pins (`hostPortKey = <host>:<port> | [<ipv6>]:<port>`) naturally isolate different ports on the same hostname/IP.
    - Suppresses `tailscaleHostWarningHint` whenever `authMode != tailscaleSsh` (classic SSH works over LAN, VPN, public IPv4/IPv6, or DNS hostnames outside Tailscale CGNAT/ULA ranges).
    - Extends `MachineFormScreen`, `MachinesScreen`, `MachineDiagnosticsScreen`, `security_modals.dart`, and `FeedShellScreen` (`NAV-HOST-SWITCHER` / `FEED-STALE` / `all/` inline banners) to support `password`, `privateKey`, `/keys`, and `ConnectionPhase.awaitingCredential`.
- **Dependency Licensing Policy (`CONTRIBUTING.md`)**:
  - `pinenacl` (MIT, already present in `app/pubspec.lock` as a transitive dependency of `dartssh2 ^4.1.0`) is declared directly in `app/pubspec.yaml` for Ed25519 CSPRNG key generation (`SigningKey.generate()`).
  - `file_selector` (`^1.0.4`, BSD-3-Clause, `flutter.dev` endorsed Android/iOS/desktop implementations) is added to `app/pubspec.yaml` for native OS file picking of SSH private key files.
  - Both dependencies use permissive licenses compliant with `CONTRIBUTING.md` (`AGPL-3.0-only` + App Store / Google Play distribution) and require no copyleft dependencies or `dartssh2` forks.
- **Explicitly Out of Scope in `AUT`**:
  - Multi-factor / chained SSH authentication (public key + password, multi-prompt TOTP/2FA `keyboard-interactive`, FIDO2/hardware security keys, GSSAPI/Kerberos, OpenSSH certificates `-cert.pub`).
  - SSH agent forwarding (`ssh-agent` channel forwarding), `ProxyJump` / bastion multi-hop tunneling, and native OS key-agent IPC.
  - Native Windows `cmd`/PowerShell remote bridge & host discovery (tracked in `#19`; remote host still uses POSIX `sh -c` + `herdr.sock` per `SSH.md` §4, including Linux, macOS, and WSL2).
  - Terminal ANSI SGR rendering and direct terminal input (`TRM`, planned after `AUT`).

## 2. Domain Models, Key Crypto & Encrypted Storage

### 2.1 `AuthMode` & `MachineProfile` (`schemaVersion: 1`)
- **`AuthMode` enum** (`app/lib/src/models/connection_state.dart`):
  - `tailscaleSsh` (`wireValue: "tailscaleSsh"`)
  - `password` (`wireValue: "password"`)
  - `privateKey` (`wireValue: "privateKey"`)
- **`MachineProfile` (`schemaVersion: 1`, backward-compatible)**:
  - Preserves all existing `SSH.md` §6 fields (`id`, `name`, `host`, `port`, `username`, `authMode`, `sessionName`, `customSocketPath`, `autoConnect`, `createdAt`, `lastConnectedAt`) so existing stored `tailscaleSsh` profiles load with zero migration.
  - Adds two fields with backward-compatible defaults:
    - `keyId: String?` — optional UUID v4 referencing an `SshKeyEntry.id`. Validation: **required** (non-null valid UUID v4) when `authMode == AuthMode.privateKey`; **must be `null`** when `authMode != AuthMode.privateKey`.
    - `rememberPassword: bool` — default `true`. Meaningful only when `authMode == AuthMode.password` (persisted in JSON only when `authMode == AuthMode.password`, or read defaulting to `true` if absent). When `true`, the SSH password is stored in `SecureCredentialRepository` so `autoConnect` / background reconnects work transparently; when `false`, no password is written to disk and the user is prompted via a runtime modal on connect.
  - **Port validation (`validatePort`)**:
    - `1 <= port <= 65535` for all auth modes.
    - Enforces `port == 22` **only** when `authMode == AuthMode.tailscaleSsh`.
  - **Profile-level secret sanitization**: `MachineProfile` never holds raw passwords, passphrases, or private key PEM text.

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
- **Supported Key Formats & Strict Validation (`SshKeyCryptoService`)**:
  - Backed by unmodified `dartssh2 ^4.1.0` (`SSHKeyPair.fromPem`, `SSHKeyPair.isEncryptedPem`, `OpenSSHEd25519KeyPair`) and `pinenacl` (`SigningKey.generate()`).
  - **Accepted private key PEM types**:
    - `OPENSSH PRIVATE KEY` (`openssh-key-v1`, unencrypted or `aes256-ctr` + `bcrypt_pbkdf` encrypted): `ssh-ed25519`, `ssh-rsa`, `ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `ecdsa-sha2-nistp521`.
    - `RSA PRIVATE KEY` (PKCS#1).
    - `EC PRIVATE KEY` (SEC1).
  - **Size cap & line-ending normalization**: Reject inputs `> 65,536` UTF-8 bytes (`64 KiB`) before PEM decoding (`File exceeds 64 KiB private key limit`). Normalize `\r\n` / `\r` to `\n` and trim outer whitespace.
  - **Actionable explicit rejections**:
    - PuTTY `.ppk` (`PuTTY-User-Key-File-*`): reject with hint *"PuTTY .ppk keys are not supported. Convert to OpenSSH PEM with `puttygen -O private-openssh`."*
    - PKCS#8 PEM (`BEGIN PRIVATE KEY` / `BEGIN ENCRYPTED PRIVATE KEY`): reject with hint *"PKCS#8 keys are not supported directly. Convert with `ssh-keygen -p -m RFC4716` or re-export in OpenSSH format."*
    - Public key pasted by mistake (`ssh-ed25519 `, `ssh-rsa `, `ecdsa-sha2-`, `BEGIN PUBLIC KEY`, `BEGIN SSH2 PUBLIC KEY`): reject with hint *"That looks like a public key. Paste or import the private key instead."*
    - Multi-key PEM bundles (`pairs.length != 1`): reject with hint *"Multi-key PEM bundles are not supported; provide a file containing exactly one private key."*
  - **Critical `dartssh2 4.1.0` passphrase contract**:
    - Inspect `SSHKeyPair.isEncryptedPem(pem)` first.
    - When `isEncrypted == false`, **always call `SSHKeyPair.fromPem(pem)` (passphrase `null`)** — passing an empty string `""` throws `ArgumentError` inside `dartssh2` `OpenSSHKeyPairs.getPrivateKeys`.
    - When `isEncrypted == true` and passphrase is empty/null, surface a passphrase-required error without crashing. Wrong passphrase (`SSHKeyDecryptError`) surfaces *"Incorrect passphrase for this private key."*
  - **Non-blocking bcrypt execution**: Because `bcrypt_pbkdf` is CPU-intensive on mobile devices, all PEM decryption verification (on import/unlock) and encrypted Ed25519 key generation MUST execute off the UI thread (`Isolate.run` for UI import/generate, or inside `TransportIsolate` during SSH handshake).
- **In-App Ed25519 Generation (`generateEd25519`)**:
  - Generates a fresh 32-byte seed via `pinenacl` `SigningKey.generate()` (backed by `Random.secure()`), extracts 32-byte `publicKey` + 64-byte `privateKey` (`seed + publicKey` matching `OpenSSHEd25519KeyPair`), constructs `OpenSSHEd25519KeyPair(pub, priv, comment)` (default comment `"herdr-anywhere"` unless user provides a sanitized comment), and serializes via `.toPem(passphrase: optionalPassphrase)` (using `aes256-ctr` + `bcrypt_pbkdf` with `OpenSSHEd25519KeyPair.defaultBcryptRounds` when `optionalPassphrase` is non-empty, or unencrypted when null/empty).
  - Returns the `SshKeyRecord`, computing canonical `fingerprintSha256` (`SHA256:<base64>`) and `publicKeyAuthorized` for 1-tap copy (`Copy Public Key`) so the user can append it to `~/.ssh/authorized_keys` on the remote host.
- **Native File Import (`file_selector: ^1.0.4`)**:
  - Invokes `openFile` via an injectable `KeyFilePicker` abstraction (testable without platform channels) with a permissive `XTypeGroup(label: 'SSH private keys', mimeTypes: ['*/*'], uniformTypeIdentifiers: ['public.item', 'public.data', 'public.text'])` so extensionless files like `id_ed25519` or `id_rsa` are selectable in Android SAF and iOS document pickers.
  - Reads raw bytes up to `65,536` bytes (`length > 65536` rejected immediately before `utf8.decode`), decodes strict UTF-8 (`MalformedException` -> *"Selected file is not a valid UTF-8 text key file."*), and runs the same PEM validator as paste.

### 2.3 Encrypted Storage Envelopes & Cross-Store Coordinator (`app/lib/src/storage/`)
- **Platform storage backend**: Reuses `SecureKeyValueStore` (`flutter_secure_storage ^10.0.0`, iOS `KeychainAccessibility.first_unlock`, Android `AndroidOptions(resetOnError: false)` already excluded from cloud backup and Android 12+ device transfer via `@xml/backup_rules` / `@xml/data_extraction_rules`).
- **Two new versioned storage keys**:
  1. **SSH Key Vault (`herdr_anywhere.v1.keys`)**:
     - Envelope: `{"schemaVersion": 1, "keys": [<SshKeyRecord JSON>...], "quarantined": [...]}`.
     - Stores each key's metadata + `privateKeyPem` + optional `storedPassphrase` (only when `rememberPassphrase == true`).
     - Supports `load()`, `save(SshKeyRecord)` (preserving `quarantined`, enforcing case-insensitive unique `name`), `updatePassphrasePolicy(keyId, {required bool remember, String? passphrase})`, `delete(keyId)`, `getSecretRecord(keyId)` (for `TransportIsolate` / `TestConnection` lookup), `resetCorruptedStore()`.
  2. **Machine SSH Passwords (`herdr_anywhere.v1.credentials`)**:
     - Envelope: `{"schemaVersion": 1, "passwords": {"<machineId>": "<password>"}, "quarantined": [...]}`.
     - Supports `load()`, `setPassword(machineId, password)`, `deletePassword(machineId)`, `getPassword(machineId)`, `resetCorruptedStore()`.
- **Fail-Closed 3-Mode Storage Health Policy (matching `SSH.md` §6)**:
  - Both `SecureKeyRepository` and `SecureCredentialRepository` classify loads into:
    1. *Per-record invalid entries (`error` / `quarantined`)*: valid records load; invalid records are quarantined untouched; UI displays a dismissible warning banner without wiping valid entries. For `credentials`, if a password entry for `<machineId>` is quarantined/corrupt, connecting that machine fails closed with `credentialStoreCorrupt` rather than silently overwriting until cleared or password replaced.
    2. *Whole-blob JSON corruption / unsupported `schemaVersion` / `N > 0` with `0` valid / permanent crypto `PlatformException` (`corrupt`)*: **fails closed** (blocks writes and credential/key connects, never wipes automatically) and exposes confirmation-gated **Reset Key Vault** / **Reset Saved Passwords** on `/keys` / `/machines`.
    3. *Transient secure-storage unavailable / locked (`locked`, e.g., `-25308` / Keystore locked)*: **fails closed** (blocks writes and credential/key connects without destructive reset) and exposes **Retry Read**.
- **`MachineStorageCoordinator` & `SessionCredentialCache` Cross-Store Invariants**:
  - Extend `coordinatorLock` (`AsyncStoreMutex`) order to cover `machineRepository`, `knownHostRepository`, `keyRepository`, `credentialRepository`, `SessionCredentialCache`, and `transportPool`.
  - **Save machine (`saveMachine`)**:
    - Accepts optional `String? pendingPassword` (explicit password typed in form) and `bool clearStoredPassword` (when toggling off `rememberPassword` or clearing saved password in Edit mode).
    - When `authMode == AuthMode.privateKey`: verifies `keyId` exists in loaded `keyRepository` (unless `keyRepository` is blocked -> throws `KeyStoreCorruptException` / `KeyStoreUnavailableException`; missing `keyId` -> validation/save error).
    - When `authMode == AuthMode.password`:
      - If `rememberPassword == true` and `pendingPassword` is non-empty: persists password in `credentialRepository` alongside `machineRepository` (atomic rollback if either write fails) and clears any stale RAM entry in `SessionCredentialCache` for `machineId` (or updates it cleanly).
      - If `rememberPassword == false`: deletes any previously stored password for `machineId` from `credentialRepository`; if `pendingPassword` is non-empty (e.g., tested or entered for immediate session), stages it only in `SessionCredentialCache` (RAM) when `autoConnect == true` or user connects, never on disk.
    - When switching `authMode` away from `password`: always deletes any stored password for `machineId` from `credentialRepository` and clears `SessionCredentialCache.clearMachinePassword(machineId)`.
    - **`connectionFieldsChanged` trigger**: Extends `SSH.md` §7.2 to include `port`, `authMode`, `keyId`, `rememberPassword` disabling persisted secret, or `pendingPassword` changing on an active `password` machine -> disconnects & reconnects active machine (and triggers conditional old `hostPortKey` TOFU pin cleanup whenever `hostPortKey` changed because `host` or `port` changed!).
  - **Delete machine (`deleteMachine`)**:
    - Deletes the profile, deletes any saved password for `machineId` in `credentialRepository`, clears `SessionCredentialCache.clearMachinePassword(machineId)`, and conditionally forgets `known_hosts` pin if no other saved profile shares `hostPortKey`.
  - **Delete key (`deleteKey(keyId)`)**:
    - Checks `machineRepository.load()` under `coordinatorLock`: if any saved `MachineProfile` has `authMode == AuthMode.privateKey && keyId == targetKeyId`, **refuses deletion** with `KeyInUseException(referencingProfiles)` so `/keys` presents `AUT-DELETE-KEY-IN-USE` listing the blocking machine names.
    - Otherwise deletes from `keyRepository` and calls `SessionCredentialCache.clearKeyPassphrase(keyId)`.
  - **Startup & reconnect store-block gating**:
    - On startup (`MachineShellController.initialize()`), loads `machines`, `known_hosts`, `keys`, and `credentials` in parallel under `coordinatorLock`.
    - If `keyRepository` is `corrupt` or `locked`, `privateKey` machines do **not** auto-connect (`areKeyConnectionsBlocked = true`); `tailscaleSsh` and `password` machines remain unaffected.
    - If `credentialRepository` is `corrupt` or `locked`, `password` machines with `rememberPassword == true` do **not** auto-connect (`areCredentialConnectionsBlocked = true`); `tailscaleSsh` and `privateKey` machines remain unaffected.

## 3. Transport Authentication, Runtime Credential Prompt & Secret Hygiene

### 3.1 Lifecycle, Error Kinds & Isolate Messages
- **`ConnectionPhase` addition** (`app/lib/src/models/connection_state.dart`):
  - Add `awaitingCredential` alongside `awaitingHostKey` and `awaitingAuthCheck`.
- **`HerdrTransportErrorKind` additions** (`app/lib/src/protocol/errors.dart`):
  - `credentialCancelled` (fatal, non-retryable — user cancelled password or passphrase modal; sets `intent = userDisconnected`).
  - `missingKey` (fatal, non-retryable — referenced `keyId` missing from Key Vault).
  - `keyDecryptFailed` (fatal, non-retryable — stored encrypted key passphrase rejected or key PEM corrupt/unreadable).
  - `credentialStoreCorrupt` (fatal, non-retryable — key or credential store corrupt/fail-closed).
  - *(Note: wrong SSH password or rejected SSH public key from the server maps to existing fatal `authDenied` with actionable hint naming the active `authMode`.)*
- **UI-Isolate `SessionCredentialCache` (RAM-only)**:
  - Lives strictly on the UI Isolate inside `TransportPoolController` (same boundary rule as `KnownHostStore`).
  - Holds two ephemeral in-memory maps: `_machinePasswords[machineId]` and `_keyPassphrases[keyId]`.
  - Cleared automatically on:
    - `authDenied` for a `password` machine (`clearMachinePassword(machineId)`).
    - `keyDecryptFailed` / invalid passphrase (`clearKeyPassphrase(keyId)`).
    - Machine edit changing `host`/`port`/`username`/`authMode`, machine delete, or `rememberPassword` toggled off.
    - Key delete, key passphrase policy change, or `Clear Session Secrets` button in `/machines` or `/keys` (enabled whenever `SessionCredentialCache.isNotEmpty`).
    - App process exit (RAM only; **preserved** across `AppLifecycleState.paused`/`resumed` while the OS keeps the app alive, unless the OS kills the process).
- **Isolate Boundary Messages (`transport_messages.dart`)**:
  - `TransportIsolate` NEVER caches passwords, passphrases, or private key PEMs across reconnects/generations — each handshake resolves credentials cleanly from `TransportPoolController` on demand.
  - Commands/Events:
    - `CredentialRequestKind`: `password`, `keyPassphrase`, `keyMaterial` (non-interactive silent fetch of stored key PEM + stored/RAM passphrase before prompting).
    - `TransportIsolate -> UI`: `CredentialRequested(correlationId, handshakeId, machineId, kind, keyId?, keyName?, keyFingerprint?, errorHint?)`.
    - `UI -> TransportIsolate`: `CredentialReply(correlationId, handshakeId, cancelled: bool, password?, privateKeyPem?, passphrase?, storeErrorKind?)`.
    - `UI`: `CredentialChallenge` state exposed on `MachineTransportState` (`handshakeId`, `machineId`, `kind: password | keyPassphrase`, `keyId?`, `keyName?`, `keyFingerprint?`, `errorMessage?`), resolved via `RespondCredential(machineId, handshakeId, secret, {bool remember})` or `CancelCredential(machineId, handshakeId)`.
  - **Handshake timeout & keepalive rules during `awaitingCredential`**:
    - Entering `awaitingCredential` **pauses** the `15s` connect timeout timer and disables keepalive probes (identical to `awaitingHostKey` / `awaitingAuthCheck`).
    - If the underlying pre-auth TCP socket drops while waiting in `awaitingCredential` (e.g., server `LoginGraceTime` or `AppLifecycleState.paused`), stay latched in `awaitingCredential`; once the user submits the credential, automatically open a fresh handshake using the submitted credential (mirroring `SSH.md` §5 latched `awaitingHostKey` behavior).
    - `AppLifecycleState.paused` does **not** tear down `awaitingCredential` or discard `SessionCredentialCache`.
    - **Focus rule**: Startup `autoConnect` / `Reconnect All` never steals UI focus — machines needing a runtime credential surface `Action Required` (`UNLOCK | EDIT`) on their card until tapped. Explicit single-machine interactive actions (`Connect`, `Retry`, `Test Connection`) auto-open `AUT-CRED-PASSWORD` / `AUT-CRED-PASSPHRASE`.

### 3.2 `Dartssh2ClientFactory` & Per-Mode Auth Handshake (`app/lib/src/transport/`)
- **Method selection per `AuthMode`**:
  - **`AuthMode.tailscaleSsh`**:
    - `onPasswordRequest: null`, `onUserInfoRequest: null`, `identities: null`.
    - `onUserauthBanner`: runs Tailscale SSH `check` URL validation & `AUTH-CHECK` flow per `SSH.md` §3.2.
  - **`AuthMode.password`**:
    - Resolve password before/during handshake:
      1. Check `credentialRepository.getPassword(machineId)` (when `rememberPassword == true`) or `SessionCredentialCache.getPassword(machineId)`.
      2. If unavailable, transition to `ConnectionPhase.awaitingCredential` (`AUT-CRED-PASSWORD`) and wait for `RespondCredential` / `CancelCredential`. (If user checks *Remember in Keychain/Keystore* in the modal, persist to `credentialRepository` and update `profile.rememberPassword = true` via `coordinator`, else keep in `SessionCredentialCache` RAM.)
    - Configure `SSHClient`:
      - `identities: null`.
      - `onPasswordRequest`: supplies the resolved password **once** per handshake (`bool _passwordAttempted` guard — returns `null` on a second invocation in the same handshake so `dartssh2` never loops infinitely on rejected passwords).
      - `onUserInfoRequest`: **1-shot single-prompt non-echo PAM `keyboard-interactive` fallback** (`if (prompts.length == 1 && !prompts.first.echo && !_keyboardInteractiveAttempted)` → mark attempted and return `[password]`; otherwise return `null` so multi-prompt/2FA challenges fail cleanly as `authDenied` with a hint that multi-factor keyboard-interactive is unsupported).
      - **`onUserauthBanner` scoping**: Informational SSH login banners (`"Authorized uses only..."`, `/etc/issue.net`) MUST NOT trigger Tailscale `AUTH-CHECK` or `authDenied` — ignore banners completely (or record non-URL text safely for optional diagnostics without failing auth).
    - On `SSHAuthFailError`: clear `SessionCredentialCache.clearMachinePassword(machineId)` and transition to fatal `error(authDenied)` with actionable hint (*"SSH password authentication failed. Verify username, password, and server PasswordAuthentication / PAM settings."*).
  - **`AuthMode.privateKey`**:
    - Resolve key record from `keyRepository.getSecretRecord(keyId)` on UI Isolate:
      - Missing key -> fatal `error(missingKey)`.
      - Store corrupt/locked -> fatal `error(credentialStoreCorrupt)` or retryable `storageUnavailable`.
    - If `isEncrypted == false`: pass `passphrase = null` to `SSHKeyPair.fromPem(pem)`.
    - If `isEncrypted == true`:
      1. Check `record.storedPassphrase` (when `hasStoredPassphrase == true`) or `SessionCredentialCache.getPassphrase(keyId)`.
      2. If unavailable, enter `ConnectionPhase.awaitingCredential` (`AUT-CRED-PASSPHRASE`), showing key name + SHA-256 fingerprint + optional *Remember passphrase in Keychain/Keystore* toggle.
      3. Decrypt inside `TransportIsolate` via `SSHKeyPair.fromPem(pem, passphrase)`:
         - **Runtime prompt wrong passphrase**: If entered interactively during `awaitingCredential`, catch `SSHKeyDecryptError`, clear `SessionCredentialCache.clearKeyPassphrase(keyId)`, stay in `awaitingCredential`, and surface inline error *"Incorrect passphrase — please try again"* (`AUT-CRED-ERROR`) so the user can retry immediately or **Cancel**.
         - **Stored passphrase wrong**: If a persisted `storedPassphrase` fails `SSHKeyPair.fromPem`, fail immediately with fatal `error(keyDecryptFailed)` (offering **Edit Key / Update Passphrase** in `/keys`).
    - Configure `SSHClient`:
      - `identities: pairs` (the single decrypted `SSHKeyPair`).
      - `onPasswordRequest: null`, `onUserInfoRequest: null`.
      - **`onUserauthBanner` scoping**: Ignore SSH banners (never run Tailscale `check` URL logic).
    - On `SSHAuthFailError`: transition to fatal `error(authDenied)` (do **not** wipe stored key passphrase, since the local key decrypted successfully — the remote server rejected the public key, e.g., not in `~/.ssh/authorized_keys` or `PubkeyAuthentication no`).

### 3.3 `TestConnection` Probe Support with Unsaved Credentials
- `TestConnection` (`MachineFormScreen`) accepts a `TestConnectionRequest` carrying the full draft `MachineProfile` **plus** optional unsaved form credentials (`String? overridePassword`, `String? overridePassphrase` if testing an encrypted key).
- **Zero premature persistence**: Unsaved passwords, newly toggled `rememberPassword`, and staged TOFU pins are NEVER written to `credentialRepository`, `keyRepository`, or `knownHostRepository` during `Test Connection`.
- If a probe tests a `password` profile with empty password field, or a `privateKey` profile whose encrypted key has no stored/cached passphrase, the probe emits `CredentialRequested` (`AUT-CRED-PASSWORD` / `AUT-CRED-PASSPHRASE`) over `ProbeModalBridge` (matching existing `ProbeModalBridge` TOFU/AUTH-CHECK handling) — and if the probe passes (`FORM-TEST-OK`), keeps the entered secret staged in `MachineFormScreen` memory until **Save** (or discards on Cancel / settings change).
- Changing `authMode`, `port`, `keyId`, or password field in `MachineFormScreen` immediately invalidates `_testResult` and aborts any in-flight probe (extending `_currentSettingsKey()` in `machine_form_screen.dart` to include `authMode`, `port`, `keyId`, and a change counter/digest of password input without storing plaintext in logs).

### 3.4 Secret Hygiene Invariants
- Never pass plaintext passwords, passphrases, or `privateKeyPem` in `HerdrTransportError.message`, `HerdrTransportError.diagnostics`, `MachineTransportState.diagnosticsNote`, `toString()`, or exception messages.
- Never pre-fill saved passwords or saved passphrases into `TextEditingController` in cleartext on Edit screens (`FORM-EDIT` / key edit): show a masked status badge (`Saved in Keychain/Keystore`) with an explicit **CHANGE** / **CLEAR** action.

## 4. UI & Mockup Specification (`docs/specs/mockups/AUT.html`, `v0.2` `0px` CLI Design System)

All screens follow `NAV.md` §4.0 (`0px` radii, `#090d12` / `#f2f4f7` surfaces, `Inter` + `JetBrains Mono`, `HerdrThemeTokens`, strict `design_system/` import boundary, AST anti-drift guard, Dark & Light WCAG AA `>= 4.5:1` contrast, `>= 48x48dp` hit targets on controls/buttons/inputs).

### 4.1 New `design_system/` Primitives (Primitive Parameters Only)
- **`HerdrSegmentedControl`**: `0px` framed CLI multi-option selector (`List<String> labels`, `int selectedIndex`, `ValueChanged<int>? onChanged`, `minHeight: 48dp`), active segment styled with `tokens.surfaceElevated`, `tokens.accent` text + `2px` bottom rule.
- **Password / secret visibility support on `HerdrTextField`** (or `HerdrPasswordField` wrapper): adds optional `bool allowVisibilityToggle` (`SHOW` / `HIDE` `>= 48x48dp` suffix hit target, `autocorrect: false`, `enableSuggestions: false`, `obscureText: true` by default).
- **`HerdrSelectField`**: `0px` tappable selector row (`minHeight: 48dp`) displaying label, selected value summary + optional `HerdrStatusPill` (`UNENCRYPTED` / `ENCRYPTED`), and trailing `▾` chevron opening the key picker sheet/dialog.

### 4.2 Exact Screen & State Catalog (`docs/specs/mockups/AUT.html`)

#### Group 1 — Host Profile Form (`FORM-NEW` / `FORM-EDIT`)
1. **`AUT-FORM-TAILSCALE`** (`/machines/new`, happy): `HerdrSegmentedControl` (`TAILSCALE | PASSWORD | KEY`), `Port: 22` (`HerdrReadOnlyBadge` `FIXED 22`), `Tailscale SSH (Keyless)` notice, `tailscaleHostWarningHint` when non-Tailscale IP entered, `SAVE & CONNECT` / `TEST CONNECTION`.
2. **`AUT-FORM-KEY`** (`/machines/new`, happy): `KEY` active, `Port` editable numeric field (`1..65535`, default `22`), `SSH Key` `HerdrSelectField` showing selected key (`prod-ed25519 · SHA256:...` + `LOCKED`/`SAVED` pill) + inline `MANAGE KEYS →` link to `/keys`, no `tailscaleHostWarningHint` on standard host/IP.
3. **`AUT-FORM-PASSWORD`** (`/machines/new`, happy): `PASSWORD` active, `Port` editable (`2222`), `SSH Password` masked field (`SHOW`/`HIDE` toggle), `Remember password in Keychain/Keystore` `HerdrSwitch` (default ON), helper note explaining ask-per-session behavior when OFF.
4. **`AUT-FORM-PASSWORD-EDIT`** (`/machines/:id/edit`, edge): Saved `password` profile in edit mode; password is **not** echoed in cleartext — shows `HerdrReadOnlyBadge` (`Saved in Keychain/Keystore`) + `CHANGE PASSWORD` & `CLEAR` buttons alongside `Forget Host Key` and `Delete Machine`.
5. **`AUT-FORM-TEST-OK`** (`/machines/new`, happy): Inline `ok` top banner showing verified host key (`staged until Save`), `Herdr 0.9.0 • Protocol 22 • Password/Public Key auth`, bridge tool & socket path, `TEST CONNECTION` hidden while banner active, `SAVE & CONNECT` ready.
6. **`AUT-FORM-TEST-ERROR`** (`/machines/new`, error): Inline `danger` top banner with actionable auth failure hint (e.g., `authDenied` on wrong password or rejected public key, or `keyDecryptFailed`) with editable fields remaining intact below.

#### Group 2 — SSH Key Vault (`/keys`)
7. **`AUT-KEYS-EMPTY`** (`/keys`, edge): Top bar (`‹ HOSTS`, `SSH KEYS (0)`), empty-state CLI card explaining reusable keys with primary **GENERATE ED25519 KEY** and secondary **IMPORT KEY** (`Paste PEM` / `Import File`) actions.
8. **`AUT-KEYS-LIST`** (`/keys`, happy): List of saved keys showing `name`, `keyType` chip (`ED25519`, `RSA`, `ECDSA`), `SHA256:...` fingerprint, encryption/storage status (`UNENCRYPTED`, `PASSPHRASE SAVED`, `ASK PASSPHRASE`), usage count (`2 HOSTS` / `UNUSED`), plus `GENERATE` and `IMPORT` actions in top bar / action bar and optional `CLEAR SESSION SECRETS` when `SessionCredentialCache.isNotEmpty`.
9. **`AUT-KEYS-CORRUPT`** (`/keys`, error): Fail-closed danger banner (`Key Vault Corrupted`) disabling key actions/key-based connects until confirmed **RESET KEY VAULT**.
10. **`AUT-KEYS-LOCKED`** (`/keys`, error): Fail-closed warning banner (`Keychain / Keystore Locked`) with **RETRY READ** and zero destructive reset option.
11. **`AUT-KEY-GENERATE`** (`/keys/generate`, happy): Form with `Key Name` (required, unique), optional `Passphrase` + `Confirm Passphrase` (masked with `SHOW`/`HIDE`), `Remember passphrase in Keychain/Keystore` `HerdrSwitch` (enabled when passphrase non-empty), optional `Comment` (default `herdr-anywhere`), and **GENERATE KEY** CTA.
12. **`AUT-KEY-GENERATED`** (`/keys/:id`, happy): Post-generation confirmation banner (*"Key generated & saved"*), `Public Key (authorized_keys)` `HerdrMonoBox` with **COPY PUBLIC KEY** (`SSH-ed25519 ...`) instruction to add to `~/.ssh/authorized_keys`, plus metadata (`SHA256:...`, `ED25519`, passphrase policy). Private PEM is never shown after save.
13. **`AUT-KEY-IMPORT-PASTE`** (`/keys/import`, happy): Segmented mode (`PASTE PEM | IMPORT FILE`), `Key Name`, multiline monospace `Private Key PEM` input (`64 KiB` max), dynamic passphrase section when `isEncryptedPem == true`, `Remember passphrase` switch, and **VERIFY & SAVE KEY**.
14. **`AUT-KEY-IMPORT-FILE`** (`/keys/import?mode=file`, happy): `IMPORT FILE` mode with **CHOOSE KEY FILE** (`file_selector` wildcard picker supporting extensionless `id_ed25519`), selected filename + byte size preview, `Key Name` pre-filled from filename (editable), and conditional passphrase input if encrypted.
15. **`AUT-KEY-IMPORT-ERROR`** (`/keys/import`, error): Inline `danger` error banner showing actionable rejection (e.g., PuTTY `.ppk` conversion command, PKCS#8 note, `.pub` public key mistake, `> 64 KiB`, or wrong passphrase on encrypted PEM).
16. **`AUT-KEY-DETAIL`** (`/keys/:id`, happy): Key inspection/edit screen: rename key, copy `authorized_keys` public key, view `keyType` / `SHA256:...` fingerprint / referencing hosts list, manage passphrase policy (`Save Passphrase` / `Forget Saved Passphrase` when encrypted), and **DELETE KEY**.
17. **`AUT-DELETE-KEY-CONFIRM`** (`/keys/:id#delete`, edge): Non-dismissible `HerdrModalDialog` confirming permanent deletion of an unused key (`Cancel` / `Delete Key`).
18. **`AUT-DELETE-KEY-IN-USE`** (`/keys/:id#in-use`, error): Non-dismissible `HerdrModalDialog` blocking deletion when 1+ saved `MachineProfile`s reference the key, listing the affected machine names and offering **OK** / **MANAGE HOSTS**.

#### Group 3 — Runtime Credential Prompt, `/machines`, Diagnostics & `/feed` Integration
19. **`AUT-CRED-PASSWORD`** (`/machines#cred-pwd`, happy/edge): Non-dismissible `HerdrModalDialog` (`SSH PASSWORD REQUIRED`, showing `username@host:port`), masked `Password` input (`SHOW`/`HIDE`), `Remember password in Keychain/Keystore` toggle (updates persisted preference on submit), **Connect** (primary), and **Cancel**.
20. **`AUT-CRED-PASSPHRASE`** (`/machines#cred-key`, happy/edge): Non-dismissible `HerdrModalDialog` (`KEY PASSPHRASE REQUIRED`, showing key name + `SHA256:...` + `username@host:port`), masked `Passphrase` input (`SHOW`/`HIDE`), `Remember passphrase in Keychain/Keystore` toggle, **Unlock & Connect** (primary), and **Cancel**.
21. **`AUT-CRED-ERROR`** (`/machines#cred-err`, error): `AUT-CRED-PASSPHRASE` staying open on `SSHKeyDecryptError` with inline `danger` alert (*"Incorrect passphrase — please try again"*), cleared/focused input, and **Unlock & Connect** / **Cancel**.
22. **`AUT-MACHINES-LIST`** (`/machines`, happy): Updated `MachinesScreen` showing `KEYS` button in top bar (`+ ADD`, `RECONNECT`, `KEYS`, `‹ FEED`), optional `CLEAR SESSION SECRETS` action when RAM secrets exist, host rows showing custom `:port` (`alice@prod.example.com:2222`) + auth badge (`TS` / `KEY` / `PWD`), and `UNLOCK | EDIT` on a host in `awaitingCredential`.
23. **`AUT-DIAG-CONNECTED`** (`/machines/:id/diagnostics`, happy): Shows `Auth Mode: Public Key (prod-ed25519)` or `Password` (or `Tailscale SSH`), `Endpoint: host:2222` (reflecting custom port), and zero Tailscale `check` hints for classic SSH modes.
24. **`AUT-DIAG-ERROR`** (`/machines/:id/diagnostics`, error): Shows classic-SSH-specific `authDenied` / `keyDecryptFailed` / `missingKey` hints (e.g., checking `sshd` `PasswordAuthentication` / `authorized_keys`, **Open Key Vault** for `missingKey` / `keyDecryptFailed`), and **Retry** / **Unlock** / **Edit Profile** actions.

## 5. Plans

### AUT-P1: Domain Models, Key Crypto Service & Encrypted Key/Credential Storage
- **Scope**:
  - Add `pinenacl` (direct MIT dep, already in `pubspec.lock`) to `app/pubspec.yaml` and register `AuthMode.password` & `AuthMode.privateKey` in `connection_state.dart`.
  - Extend `MachineProfile` (`schemaVersion: 1` backward-compatible `keyId`, `rememberPassword`, unlocked `port` when `authMode != tailscaleSsh`, `tailscaleHostWarningHint` suppressed for classic SSH).
  - Add `SshKeyEntry`, `SshKeyRecord`, `SshKeyOrigin`, `HerdrTransportErrorKind` (`credentialCancelled`, `missingKey`, `keyDecryptFailed`, `credentialStoreCorrupt`), and `ConnectionPhase.awaitingCredential`.
  - Implement `SshKeyCryptoService` (`app/lib/src/crypto/`): PEM inspection/validation (`OPENSSH PRIVATE KEY`, PKCS#1 `RSA PRIVATE KEY`, SEC1 `EC PRIVATE KEY`), explicit PuTTY `.ppk`/PKCS#8/`.pub`/multi-key/`> 64 KiB` errors, `isEncryptedPem`-guarded `fromPem` (`null` passphrase when unencrypted), `Isolate.run`-offloaded decrypt/encrypt, `pinenacl` CSPRNG + `OpenSSHEd25519KeyPair` generation, and canonical `SHA256:...` + `authorized_keys` formatting.
  - Implement `SecureKeyRepository` (`herdr_anywhere.v1.keys`), `SecureCredentialRepository` (`herdr_anywhere.v1.credentials`), `SessionCredentialCache` (RAM-only), and extend `MachineStorageCoordinator` under `coordinatorLock` (atomic machine+password save/rollback, conditional password delete on `rememberPassword: false` or auth-mode switch, `deleteKey` in-use guard, `connectionFieldsChanged` on `port`/`authMode`/`keyId`/password change, startup store-block flags).
- **Temporary restrictions**:
  - No live `dartssh2` password/key transport wiring yet (delivered in `AUT-P2`).
  - No `file_selector` UI or `/keys` / form / modal screens yet (delivered in `AUT-P3` and `AUT-P4`).
- **Acceptance**:
  - Pure-Dart unit tests verify backward-compatible `MachineProfile` JSON load/save for existing `tailscaleSsh` records, `keyId`/`port`/`rememberPassword` validation across all 3 `AuthMode`s, `SshKeyCryptoService` parsing & Ed25519 round-trip (encrypted & unencrypted, verifying `passphrase: null` vs `""` safety, `.ppk`/PKCS#8/`.pub`/multi-key/`> 64 KiB` rejections), unique case-insensitive key names, 3-mode (`ready`/`quarantined`/`corrupt`/`locked`) fail-closed storage behavior on both new repositories, `deleteKey` blocking when referenced by a machine, atomic save/rollback, and secret-free `toString()` / diagnostics.
  - `make check` (`dart format`, `flutter analyze --fatal-infos`, `flutter test`) and `pure_dart_import_test.dart` (models/crypto layers remain free of Flutter UI imports) pass cleanly.
- **Technical notes**:
  - Keep `app/lib/src/crypto/` and `app/lib/src/models/` pure Dart (`dart:isolate`, `dartssh2`, `pinenacl`, no Flutter UI imports) so `TransportIsolate` can call them directly.
  - Never include real-looking private keys in test fixtures that trigger `gitleaks`; generate synthetic Ed25519 keys dynamically in tests via `SshKeyCryptoService.generateEd25519(...)` or `OpenSSHEd25519KeyPair`!

### AUT-P2: Classic SSH Transport (`password`, `privateKey`), `awaitingCredential` & `TestConnection`
- **Scope**:
  - Extend `HerdrSshClientFactory` / `Dartssh2ClientFactory` to dispatch per `AuthMode`:
    - `tailscaleSsh`: unchanged (`none` + `onUserauthBanner` Tailscale check).
    - `password`: single-attempt `onPasswordRequest` + 1-shot non-echo single-prompt PAM `onUserInfoRequest` fallback, `identities: null`.
    - `privateKey`: decrypted `List<SSHKeyPair>` `identities`, `onPasswordRequest: null`, `onUserInfoRequest: null`.
    - **Scope `onUserauthBanner` Tailscale URL checks strictly to `AuthMode.tailscaleSsh`**.
  - Add `CredentialRequested`, `CredentialReply`, `CredentialChallenge`, `RespondCredential`, and `CancelCredential` across the `TransportIsolate` ↔ `TransportPoolController` boundary.
  - Implement `ConnectionPhase.awaitingCredential` in `MachineTransportActor` (pause `15s` connect timer, disable keepalive, preserve across `AppLifecycleState.paused`, latched socket drop reconnect, `handshakeId`-scoped `Cancel` -> `userDisconnected` + `credentialCancelled`), inline retry on runtime `SSHKeyDecryptError`, fatal `keyDecryptFailed` on wrong stored passphrase, and RAM cache clearing on `authDenied` / `keyDecryptFailed` / profile edit.
  - Extend `TestConnection` probes (`MachineTransportActor` / `TransportPoolController`) to accept temporary form credentials and interactive runtime prompts without persisting secrets or pins before `Save`.
- **Prototype**:
  - **Before** wiring full `MachineTransportActor` changes, run a focused spike against the in-process mock SSH server (`dartssh2` `SSHServer`) verifying:
    1. `SSHClient` authenticates with `password` (`onPasswordRequest`) and 1-shot single-prompt `keyboard-interactive` (`onUserInfoRequest`) without infinite retry loops on wrong passwords.
    2. `SSHClient` authenticates with decrypted `OpenSSHEd25519KeyPair` (`identities`) when `onPasswordRequest: null` and `onUserInfoRequest: null`.
    3. `SSHClient` ignores `SSH_MSG_USERAUTH_BANNER` containing arbitrary text or URLs cleanly when `authMode != tailscaleSsh`.
  - **Pass criteria**: Mock SSH server integration tests pass all 3 scenarios under `cd app && flutter test`. **Fail fallback**: If `dartssh2 4.1.0` fails on 1-shot `keyboard-interactive` or `OpenSSHEd25519KeyPair` auth without patching, park with a `blocked` stamp.
- **Temporary restrictions**:
  - UI prompt modal and form fields are wired in `AUT-P4`; `MachineShellController` exposes `respondCredential` / `cancelCredential` and `clearSessionSecrets` ready for UI.
- **Acceptance**:
  - Unit and mock-SSH integration tests verify: `password` auth success & `authDenied` RAM wipe, 1-shot PAM `keyboard-interactive` success & multi-prompt 2FA rejection, `privateKey` auth (unencrypted, stored passphrase, runtime passphrase, runtime wrong-passphrase retry loop in `awaitingCredential`, wrong stored passphrase -> `keyDecryptFailed`), SSH banner ignored in classic modes, latched `awaitingCredential` across socket drop & `AppLifecycleState.paused`, `Cancel` aborting in-flight handshake, `TestConnection` with staged password/passphrase (zero premature disk writes), and zero secrets in error/diagnostic strings.
  - `make check` passes cleanly.
- **Technical notes**:
  - Keep `SSHKeyPair.fromPem` decryption inside `TransportIsolate` so `SendPort` messages never hold decoded cryptographic objects.

### AUT-P3: SSH Key Vault UI (`/keys`), `file_selector` Import & CLI Input Primitives
- **Scope**:
  - Add `file_selector: ^1.0.4` (BSD-3-Clause) to `app/pubspec.yaml` and implement `KeyFilePicker` abstraction (`FileSelectorKeyFilePicker` in production, injectable mock in tests) with `64 KiB` pre-decode cap and wildcard type groups (`*/*`, `public.item`, `public.data`, `public.text`).
  - Add `HerdrSegmentedControl`, `HerdrSelectField`, and password `SHOW`/`HIDE` visibility toggle on `HerdrTextField` in `app/lib/src/design_system/` (keeping strict `design_system_boundary_test.dart` primitive-only arguments and `>= 48x48dp` interactive hit targets).
  - Implement `/keys` screens (`KeysListScreen` covering `AUT-KEYS-EMPTY`, `AUT-KEYS-LIST`, `AUT-KEYS-CORRUPT`, `AUT-KEYS-LOCKED`; `KeyGenerateScreen` covering `AUT-KEY-GENERATE`, `AUT-KEY-GENERATED`; `KeyImportScreen` covering `AUT-KEY-IMPORT-PASTE`, `AUT-KEY-IMPORT-FILE`, `AUT-KEY-IMPORT-ERROR`; `KeyDetailScreen` covering `AUT-KEY-DETAIL`, `AUT-DELETE-KEY-CONFIRM`, `AUT-DELETE-KEY-IN-USE`).
  - Wire `/keys` route in `app/lib/main.dart` and add `KEYS` navigation entry on `/machines` top bar (`AUT-MACHINES-LIST`).
- **Temporary restrictions**:
  - Add/Edit Machine form still uses existing `Tailscale SSH` fields and runtime credential modal lives in `AUT-P4`.
- **Acceptance**:
  - Widget tests verify all 12 Group 2 states (`AUT-KEYS-EMPTY`..`AUT-DELETE-KEY-IN-USE`) and new `design_system/` primitives in both Dark & Light themes across `390×780`, `768×1024`, and `844×390`, including `>= 48x48dp` edge-tap tests on `HerdrSegmentedControl`, `HerdrSelectField`, and `SHOW`/`HIDE` toggle, `file_selector` `> 64 KiB` / invalid UTF-8 / `.ppk` / PKCS#8 / `.pub` rejections, Ed25519 generation + public key copy (never exposing private PEM after save), and `AUT-DELETE-KEY-IN-USE` blocking deletion while referenced.
  - `design_system_boundary_test.dart`, `anti_drift_guard_test.dart`, and `make check` pass cleanly.
- **Technical notes**:
  - Never display or prefill private key PEM text anywhere after initial save (`AUT-KEY-DETAIL` and `AUT-KEY-GENERATED` display `publicKeyAuthorized` and `fingerprintSha256` only).

### AUT-P4: Machine Form Auth Selector, Runtime Credential Modals, Diagnostics & `/feed` Precedence
- **Scope**:
  - Update `MachineFormScreen` (`AUT-FORM-TAILSCALE`, `AUT-FORM-KEY`, `AUT-FORM-PASSWORD`, `AUT-FORM-PASSWORD-EDIT`, `AUT-FORM-TEST-OK`, `AUT-FORM-TEST-ERROR`): `HerdrSegmentedControl` (`TAILSCALE | PASSWORD | KEY`), editable `Port` (`1..65535`) for classic modes, `SSH Key` selector + inline `MANAGE KEYS →` link, masked `SSH Password` + `Remember password` switch (plus non-echoing `Saved in Keychain/Keystore` `CHANGE PASSWORD` / `CLEAR` UI in Edit mode), and full `TestConnection` integration with staged credentials & `ProbeModalBridge` credential prompting.
  - Update `security_modals.dart` (`AUT-CRED-PASSWORD`, `AUT-CRED-PASSPHRASE`, `AUT-CRED-ERROR`) for non-dismissible runtime password/passphrase entry (`barrierDismissible: false`, `PopScope(canPop: false)`), optional *Remember in Keychain/Keystore* toggle, inline wrong-passphrase retry, and `ProbeModalBridge` support.
  - Update `MachinesScreen` (`AUT-MACHINES-LIST`: `KEYS` top-bar button, `CLEAR SESSION SECRETS` action when RAM secrets exist, custom `:port` + `TS`/`KEY`/`PWD` auth badges, `UNLOCK | EDIT` on `awaitingCredential`, `autoConnect` never stealing focus), `MachineDiagnosticsScreen` (`AUT-DIAG-CONNECTED`, `AUT-DIAG-ERROR` with auth-mode-specific troubleshooting + `Open Key Vault` / `Unlock`), and `FeedShellScreen` (`NAV-HOST-SWITCHER` / `FEED-STALE` / `all/` inline banners extending security precedence to `awaitingCredential` -> `UNLOCK`).
- **Acceptance**:
  - **Automated PR gate** (required before squash-merge):
    - Widget & integration tests verify all Group 1 & Group 3 states (`AUT-FORM-TAILSCALE`..`AUT-FORM-TEST-ERROR`, `AUT-CRED-PASSWORD`..`AUT-DIAG-ERROR`, plus `FeedShellScreen` `awaitingCredential` `UNLOCK` precedence) in both Dark & Light themes across `390×780`, `768×1024`, and `844×390`.
    - End-to-end integration test with in-process mock OpenSSH `sshd` + mock `herdr.sock` verifies full `NAV` `/feed` flow over `password` (custom port `2222`, remember ON & OFF) and `privateKey` (generated Ed25519 key with passphrase).
    - `design_system_boundary_test.dart`, `anti_drift_guard_test.dart`, `make check`, and `cd app && flutter build apk --release` pass cleanly.
  - **Owner manual device gate** (required before closing `AUT` as `done`):
    - Test on real Pixel / mobile device against a real `openssh-server` (`sshd`) host on a custom port (or port `22`): (1) Password login (with `Remember` ON -> cold-start auto-connect, and `Remember` OFF -> runtime prompt), (2) In-app generated Ed25519 key (with passphrase) copied to `~/.ssh/authorized_keys`, and (3) Imported encrypted key file (`id_ed25519`), attaching screenshots/verification notes to the tracking issue before `/sdp:approve AUT`.
- **Technical notes**:
  - Verify `gitleaks` stays green across all test fixtures by generating Ed25519 keys dynamically in tests instead of committing static PEM strings.
