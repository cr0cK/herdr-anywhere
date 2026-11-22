---
code: SSH
status: draft
version: v0.1
created: 2026-11-22
tracking: "#3"
owner: cr0cK
---

# herdr-anywhere — SSH specification

`SSH` defines the clean-room multi-machine Tailscale SSH transport, Herdr Protocol 22 NDJSON client, TOFU host-key verification, secure local machine profile storage, and machine management/diagnostics UI for `herdr-anywhere` (derived strictly from [`docs/protocol/herdr-protocol-22.json`](../protocol/herdr-protocol-22.json) and [`docs/architecture.md`](../architecture.md), tracking Roadmap Issue #1). It establishes the transport and persistence foundation used by Spec 2 (Live Session & Desktop-Faithful Navigation), Spec 3 (Mobile Terminal & Agent Interaction), and Spec 4 (`herdr-greenlight` plugin integration), without implementing workspace/tab/pane navigation or terminal rendering itself.

## 1. Scope & Clean-Room Boundaries

- **Zero host daemon**: The client connects directly over SSH to the remote host's existing `herdr.sock` Unix domain socket using standard POSIX tools on the host; no companion daemon, HTTP proxy, or relay is installed on the host.
- **Clean-room contract**: All wire messages, field names, and enums are derived exclusively from `docs/protocol/herdr-protocol-22.json` (`protocol: 22`, `herdr 0.9.0`).
- **V1 authentication scope (`tailscaleSsh`)**: V1 supports **Tailscale SSH** exclusively (RFC 4252 `"none"` authentication over the Tailscale WireGuard network, plus Tailscale SSH `check` mode browser re-authentication when required by tailnet ACLs).
- **Forward-compatible profile model**: Every stored machine profile includes an explicit `authMode` field (`"tailscaleSsh"`) so future specs can add `sshd` Ed25519 key or password authentication without breaking existing stored profiles.
- **Explicitly out of scope in `SSH`**:
  - Ed25519 key generation/import, `sshd` public-key auth, or SSH password auth.
  - Automatic Tailscale API / `tailscale status` peer discovery (users enter the Tailscale MagicDNS hostname or `100.x.y.z` IP manually).
  - Workspace, worktree, tab, pane, and agent state reducer or navigation screens (deferred to Spec 2).
  - Terminal ANSI rendering, `pane.read` display, and `agent.prompt` / key bar UI (deferred to Spec 3).
  - `herdr-greenlight` plugin discovery UI and quota/PR views (deferred to Spec 4).

## 2. Protocol 22 Wire Contract & Domain Models

### 2.1 NDJSON Framing & Multiplexing
- Every RPC and event channel communicates via UTF-8 newline-delimited JSON (`\n`-terminated single-line JSON objects; `\r\n` tolerated on read, `\n` always emitted on write).
- Outgoing requests conform to `#/schemas/request`: `{"id":"<string>","method":"<string>","params":{...}}`.
- Request `id` is a monotonic per-channel string (`"req-1"`, `"req-2"`, ...); numeric JSON IDs are never emitted.
- Incoming frames on an RPC channel are routed strictly by string `id` to the matching pending caller, matching either `#/schemas/success_response` (`{"id":"...","result":{...}}`) or `#/schemas/error_response` (`{"id":"...","error":{"code":"...","message":"..."}}`).
- Multiple RPCs may remain in flight concurrently on Channel 1 without head-of-line blocking across callers.
- Each RPC has a per-call timeout (default `10s`, configurable per call for long-running methods); on timeout, the pending Future completes with `HerdrTransportError(code: timeout)` and removes its correlation entry so late replies are safely ignored.
- Incoming line length is capped at `16 MiB` (`16 * 1024 * 1024` bytes) before JSON decoding; exceeding this limit closes the channel with `frameTooLarge` to protect mobile memory.
- Malformed JSON lines or frames missing a string `id` on Channel 1 (or missing `event`/`data` on Channel 2) fail the channel cleanly and trigger session teardown + reconnect.

### 2.2 Protocol Handshake & Version Gate
- Immediately after opening Channel 1 on any new connection, the client sends `{"id":"req-1","method":"ping","params":{}}`.
- The server must reply with `result.type == "pong"` and `result.protocol == 22`.
- The client stores `result.version` (e.g., `"0.9.0"`) and optional `result.capabilities` (`ServerCapabilities`: `live_handoff`, `detached_server_daemon`, `endpoint_protocol_generation`, `surface_interest`, `health_check`) for diagnostics and downstream specs.
- If `result.protocol != 22`, the client aborts the connection immediately with a fatal non-retryable `protocolMismatch` error (`expected 22, got <n>`).

### 2.3 Typed Domain Models
- Typed immutable Dart models are generated/implemented 1:1 from `docs/protocol/herdr-protocol-22.json`:
  - Core results: `PingResult`, `ServerCapabilities`, `SessionSnapshot`, `WorkspaceInfo` (preserving `tokens: Map<String, String>` and `worktree: WorkspaceWorktreeInfo?`), `WorktreeInfo`, `TabInfo`, `PaneInfo` (preserving `tokens: Map<String, String>`, `scroll: PaneScrollInfo?`, `agent_session: AgentSessionInfo?`, `state_labels: Map<String, String>`, `revision`), `AgentInfo`, `AgentStatus` (`idle`, `working`, `blocked`, `done`, `unknown`), `PaneLayoutSnapshot`, `PaneReadResult` (`ReadSource`: `visible | recent | recent_unwrapped | detection`; `ReadFormat`: `text | ansi`), `InstalledPluginInfo`, `PluginActionInfo`.
  - Events (`#/schemas/event`): `EventEnvelope` covering all 26 `EventKind` variants (`workspace_created`, `workspace_updated`, `workspace_metadata_updated`, `workspace_closed`, `workspace_renamed`, `workspace_moved`, `workspace_reordered`, `workspace_focused`, `worktree_created`, `worktree_opened`, `worktree_removed`, `tab_created`, `tab_closed`, `tab_renamed`, `tab_moved`, `tab_focused`, `pane_created`, `pane_closed`, `pane_updated`, `pane_focused`, `pane_moved`, `pane_output_changed`, `pane_exited`, `pane_agent_detected`, `pane_agent_status_changed`, `layout_updated`).
  - Targeted subscription events (`#/schemas/subscription_event`): `SubscriptionEventEnvelope` covering `pane.output_matched`, `pane.agent_status_changed`, and `pane.scroll_changed`.
  - Errors: `HerdrRpcError(code, message)` (from `error_response`) distinguished cleanly from `HerdrTransportError(kind, message, isRetryable, diagnostics)`.
- Forward compatibility: unknown JSON properties inside known objects are ignored; an unrecognized `event` name in `EventEnvelope` is logged at debug level and skipped without breaking the event stream.

## 3. Multiplexed Tailscale SSH Transport & Dart Isolate

### 3.1 Background Isolate Boundary
- All SSH TCP sockets, cryptographic key exchange, host-key SHA-256 calculation, remote socket bridge stdio framing, reconnect timers, and NDJSON parsing run inside a dedicated background Dart Isolate (`TransportIsolate`).
- The Flutter UI Isolate communicates with `TransportIsolate` solely through typed command messages (`ConnectMachine`, `DisconnectMachine`, `RetryMachine`, `RespondHostKey`, `ResumeAuthCheck`, `SendRpc`, `SubscribePaneEvents`, `TestConnection`, `SetAppLifecycle`) and receives immutable state/event messages (`ConnectionStateChanged`, `HostKeyChallenge`, `AuthCheckRequired`, `EventReceived`, `RpcResponse`).
- Heavy `SessionSnapshot` or `PaneReadResult` JSON decoding completes inside `TransportIsolate` before crossing the Isolate boundary so the UI frame budget stays unblocked.

### 3.2 SSH Connection & Tailscale SSH Authentication
- Each active machine maintains at most **one persistent SSH client session** over a single TCP connection (connect timeout `15s`).
- SSH keepalive probes run every `15s`; `3` consecutive missed keepalives (`~45s`) mark the connection dead and trigger reconnect.
- Authentication uses RFC 4252 method `"none"` with the profile's `username` (no password, no private key).
- **Tailscale SSH `check` mode**: When Tailscale SSH policy requires interactive re-authentication (`action: "check"`), the server sends a Tailscale login URL (`https://login.tailscale.com/...`) via SSH auth banner or `keyboard-interactive` prompt:
  - The transport extracts the HTTPS URL, transitions the machine to `awaitingAuthCheck(authUrl)` (`AUTH-CHECK`), and notifies the UI without spinning in error/backoff loops.
  - When the user opens the URL in the system browser and taps **I've Authenticated / Retry** (or the app returns to foreground while awaiting check), the transport starts a fresh SSH handshake attempt.
- If RFC 4252 `"none"` authentication is rejected with `auth_failed` and no Tailscale check URL was received (e.g., target runs `sshd` requiring keys or Tailscale ACL denies access), transition to fatal `error(authDenied)` with actionable diagnostics hinting that Tailscale SSH (`tailscale up --ssh`) is required.

### 3.3 Dual Multiplexed Channels
- **Channel 1 (RPC)**: SSH `exec` channel running the remote socket bridge. Used for the mandatory `ping` handshake and all client RPC calls.
- **Channel 2 (Events)**: A second, independent SSH `exec` channel on the same SSH connection running the remote socket bridge. Immediately after opening Channel 2, the client sends `events.subscribe` with the global subscription set (`workspace.*`, `worktree.*`, `tab.*`, `pane.created`, `pane.closed`, `pane.updated`, `pane.focused`, `pane.moved`, `pane.exited`, `pane.agent_detected`, `layout.updated`).
- Note on Protocol 22 subscription schema: `pane.agent_status_changed`, `pane.output_matched`, and `pane.scroll_changed` require a `pane_id` per `#/schemas/request/$defs/Subscription` and are NOT included in the global Channel 2 subscribe call; the transport exposes `subscribePane(machineId, paneId, ...)` so Spec 2/3 can open or update pane-scoped subscriptions on demand.
- Channel 2 must receive `{"id": "...", "result": {"type": "subscription_started"}}` within `10s`; otherwise Channel 2 fails and triggers session teardown.
- **Coupled channel health**: A machine is `connected` only while both Channel 1 (after `ping` with `protocol == 22`) and Channel 2 (after `subscription_started`) are open. If either channel closes or errors unexpectedly, both channels and the underlying SSH session are torn down together so RPC state and event stream never drift out of sync.

### 3.4 Connection Lifecycle, Backoff & Mobile Lifecycle
- Per-machine `ConnectionPhase` states:
  - `disconnected`
  - `connecting`
  - `awaitingHostKey` (first-use `TOFU-FIRST-USE` or mismatch `TOFU-MISMATCH`)
  - `awaitingAuthCheck` (`AUTH-CHECK`, with `authUrl`)
  - `connected` (carries `serverVersion`, `protocolVersion`, `capabilities`, `connectedAt`, `lastLatencyMs`)
  - `reconnecting` (carries `attempt`, `nextRetryAt`, `lastError`)
  - `error` (fatal non-retryable error; carries `errorKind`, `message`, `rawDetails`)
- **Transient vs fatal error classification**:
  - *Transient (auto-reconnect)*: TCP timeout/refused/unreachable, DNS failure, SSH EOF/keepalive timeout, Channel 1/2 unexpected EOF, `HERDR_BRIDGE_ERROR:CONNECT_FAILED` (Herdr server temporarily stopped).
  - *Fatal (no auto-retry)*: `hostKeyMismatch`, `hostKeyRejected`, `authDenied`, `protocolMismatch`, `socketNotFound`, `noBridgeTool`, `invalidConfig`.
- **Exponential backoff**: Transient failures retry at `1s`, `2s`, `4s`, `8s`, `16s`, capped at `30s`, with `±20%` jitter. Tapping **Retry** resets `attempt = 0` and connects immediately.
- **App launch & lifecycle**:
  - On app launch, all saved profiles with `autoConnect == true` begin connecting in parallel.
  - On `AppLifecycleState.paused` or `detached`, `TransportIsolate` cancels pending reconnect timers and cleanly closes all active SSH sessions and channels (preventing dead half-open sockets across iOS/Android background suspension).
  - On `AppLifecycleState.resumed`, all saved profiles with `autoConnect == true` that are `disconnected` or were suspended cleanly reconnect immediately in parallel; profiles in fatal `error` stay in `error` until the user taps **Retry** (or edits the profile).

## 4. Remote Socket Discovery & Stdio↔Unix Socket Bridge

- Remote `exec` invokes `sh -c '...'` with strictly single-quoted shell arguments; user-supplied values (`sessionName`, `customSocketPath`) are never interpolated directly into shell command strings.
- **Socket resolution order** on the remote host:
  1. If `customSocketPath` is set and non-empty: check `[ -S "$SOCK" ]` directly (expanding leading `~/` to `"$HOME/"` safely).
  2. Else if `sessionName` is set and non-empty and not `"default"`: validate `^[A-Za-z0-9._-]{1,64}$` client-side before connecting; probe `${XDG_CONFIG_HOME:-$HOME/.config}/herdr/sessions/<sessionName>/herdr.sock`, then `$HOME/Library/Application Support/herdr/sessions/<sessionName>/herdr.sock`.
  3. Else (default session): probe `${XDG_CONFIG_HOME:-$HOME/.config}/herdr/herdr.sock`, then `$HOME/Library/Application Support/herdr/herdr.sock`.
  4. If no existing Unix socket is found, write `HERDR_BRIDGE_ERROR:SOCKET_NOT_FOUND:<attempted_paths>` to stderr and exit with code `2`.
- **Bridge tool fallback order**:
  1. `socat - "UNIX-CONNECT:$SOCK"` (if `command -v socat >/dev/null 2>&1`).
  2. `python3 -u -c '...' "$SOCK"` using `socket.AF_UNIX` + `selectors` to forward stdin↔socket and socket↔stdout cleanly (handling half-close / EOF on either side without busy loops).
  3. `nc -U "$SOCK"` (if `command -v nc >/dev/null 2>&1` and `nc -h 2>&1 | grep -q -- '-U'`, avoiding GNU netcat variants without Unix socket support).
  4. If none of `socat`, `python3`, or `nc -U` is usable, write `HERDR_BRIDGE_ERROR:NO_BRIDGE_TOOL` to stderr and exit with code `3`.
- If the socket file exists (`-S`) but the bridge process exits immediately because the Herdr server is not listening (`ECONNREFUSED`), the bridge or transport classifies it as `CONNECT_FAILED` (transient/retryable, message: *"Herdr socket exists, but the Herdr server is not running on the host"*).

## 5. TOFU Host Key Verification

- Known-host pins are keyed by `<host_lowercase_trimmed>:<port>` (e.g., `macbook.tail1234.ts.net:22`).
- Each pin records `{ hostPortKey, keyType, fingerprintSha256, trustedAt }`, where `fingerprintSha256` is standard OpenSSH format: `"SHA256:" + base64WithoutPadding(sha256(rawHostKeyBlob))`.
- **First connection** (no pin for `host:port`):
  - Handshake pauses before authentication/channels in `awaitingHostKey(isMismatch: false)` (`TOFU-FIRST-USE`), presenting machine name, `host:port`, `keyType`, and `fingerprintSha256`.
  - **Trust & Connect**: persists the pin and resumes the connection.
  - **Cancel**: aborts the SSH handshake without saving a pin and transitions to `disconnected` (`hostKeyRejected` detail recorded for diagnostics).
- **Subsequent connection matching pin** (exact `keyType` and `fingerprintSha256` match): proceeds silently without prompting.
- **Key mismatch** (stored pin differs in `keyType` or `fingerprintSha256`):
  - Handshake aborts immediately in `awaitingHostKey(isMismatch: true)` (`TOFU-MISMATCH`), displaying both the previously trusted fingerprint (`trustedAt`) and the new presented fingerprint with an explicit security warning.
  - Default/primary safe action is **Cancel** (retains existing pin, transitions to fatal `error(hostKeyMismatch)`).
  - Explicit destructive action **Replace & Trust New Key** overwrites the stored pin and initiates a fresh connection.
- **Forgetting / deleting pins**:
  - Users can tap **Forget Host Key** from Diagnostics (`DIAG-CONNECTED` / `DIAG-ERROR`) or Edit Machine (`FORM-EDIT`).
  - Deleting a machine profile deletes the pin for its `host:port` **only** if no other saved profile references that same `host:port`.

## 6. Machine Profiles & Secure Local Storage

- **MachineProfile schema (`schemaVersion: 1`)**:
  - `id`: UUID v4 string (immutable primary key).
  - `name`: display label, trimmed, 1–64 characters.
  - `host`: Tailscale MagicDNS hostname or IPv4/IPv6 address, trimmed, non-empty, max 253 chars, no whitespace or control characters.
  - `port`: integer `1..65535`, default `22`.
  - `username`: SSH user, trimmed, 1–64 chars, no whitespace or control characters.
  - `authMode`: enum (`"tailscaleSsh"`).
  - `sessionName`: optional string; when non-empty, must match `^[A-Za-z0-9._-]{1,64}$`.
  - `customSocketPath`: optional string; when non-empty, must start with `/` or `~/` and contain no `\r`, `\n`, or NUL (`\x00`).
  - `autoConnect`: boolean, default `true`.
  - `createdAt`: ISO-8601 UTC timestamp.
  - `lastConnectedAt`: nullable ISO-8601 UTC timestamp, updated when Channel 1 + Channel 2 reach `connected`.
- **Persistence**:
  - Stored via `flutter_secure_storage` (iOS Keychain with `KeychainAccessibility.first_unlock`, Android Keystore / EncryptedSharedPreferences).
  - Profiles and known-host pins are stored under versioned JSON keys (`herdr_anywhere.v1.machines`, `herdr_anywhere.v1.known_hosts`).
  - Writes are atomic per key; corrupt or unparseable JSON on load never crashes app launch—it surfaces a non-blocking storage error banner (`MACHINES-ERROR`) with option to inspect/reset corrupted state.

## 7. UI Screens & Flows

All UI follows Flutter Material 3 (`ThemeMode.system` supporting both Light and Dark themes) and mobile-first ergonomics (minimum `48dp` touch targets).

### 7.1 Machines Screen (`/machines`)
- **Empty state (`MACHINES-EMPTY`)**: Shown when 0 machines are configured; explains Tailscale SSH requirement briefly and offers primary **Add Machine** CTA (`-> FORM-NEW`).
- **List state (`MACHINES-LIST`)**:
  - Displays each saved machine card with: machine `name`, `username@host[:port]`, optional session/socket subtitle, connection status pill (`Connected` green, `Connecting` / `Reconnecting` amber, `Action Required` amber for TOFU/auth check, `Disconnected` neutral, `Error` red), and latency / Herdr version badge when connected.
  - Tapping a connected or errored machine opens Machine Diagnostics (`-> DIAG-CONNECTED` / `-> DIAG-ERROR`).
  - Quick per-card action: **Connect** / **Disconnect** / **Retry** / **Resolve** (for `awaitingHostKey` or `awaitingAuthCheck`), plus overflow/edit entry (`-> FORM-EDIT`).
  - Top bar includes **Add Machine** (`+`, `-> FORM-NEW`) and **Reconnect All** action when offline machines exist.
- **Storage / global banner (`MACHINES-ERROR`)**: Shows recoverable local storage or Tailscale network unreachable banner without hiding saved machine cards when recoverable.

### 7.2 Add / Edit Machine Screen (`/machines/new`, `/machines/:id/edit`)
- **Form fields (`FORM-NEW`, `FORM-EDIT`)**:
  - `Name` (required), `Tailscale Host` (required, hint: `macbook.tailnet.ts.net or 100.x.y.z`), `Username` (required), `Port` (default `22`), `Auth Mode` (read-only badge `Tailscale SSH (Keyless)` in V1), `Herdr Session` (optional, blank = default), `Custom Socket Path` (optional, collapsible Advanced section), and `Auto-connect on launch` switch (default ON).
- **Inline validation (`FORM-VALIDATION`)**: Validates all fields per Section 6 rules on **Test Connection** or **Save**; displays field-level error messages without clearing valid fields.
- **Test Connection (`FORM-TEST-OK`, `FORM-TEST-ERROR`)**:
  - Runs an isolated one-shot probe (SSH connect -> TOFU check if needed -> socket bridge -> `ping` -> close) using the current form values **without** persisting the profile until the user taps **Save**.
  - On success (`FORM-TEST-OK`): displays verified host key status, Herdr version, protocol `22`, and round-trip ping latency.
  - On failure (`FORM-TEST-ERROR`): displays structured error kind, human-readable message, and concrete fix hint (e.g., *"Run `tailscale up --ssh` on host"* or *"Start `herdr` on host"*).
- **Edit & Delete (`FORM-EDIT`, `DELETE-CONFIRM`)**:
  - Editing a saved machine displays **Forget Host Key** when a pin exists for `host:port`, and **Delete Machine** opening a confirmation dialog (`DELETE-CONFIRM`). Saving changes to `host`, `port`, `username`, `sessionName`, or `customSocketPath` automatically disconnects and reconnects the machine if it was active.

### 7.3 Security & Auth Modals
- **TOFU First Use (`TOFU-FIRST-USE`)**: Modal sheet/dialog showing `host:port`, `keyType`, selectable monospace `SHA256:...` fingerprint, **Trust & Connect** (primary), and **Cancel** (secondary).
- **TOFU Key Mismatch (`TOFU-MISMATCH`)**: High-severity modal with warning icon/banner comparing `Previous fingerprint` (with trust date) vs `Presented fingerprint`, safe primary **Cancel** button, and explicit destructive secondary **Replace & Trust New Key** button.
- **Tailscale SSH Check Mode (`AUTH-CHECK`)**: Modal showing Tailscale's interactive verification URL with **Open in Browser** (`url_launcher`) + **Copy URL**, **I've Completed Check (Retry)**, and **Cancel**.

### 7.4 Machine Diagnostics Screen (`/machines/:id/diagnostics`)
- **Connected (`DIAG-CONNECTED`)**: Shows transport health summary (Tailscale SSH `none` auth, SSH keepalive `15s`, Channel 1 RPC status, Channel 2 Events status & subscribed event count, Herdr server version, protocol `22`, capabilities flags, resolved remote socket path & bridge tool used, last ping latency, pinned host key fingerprint) plus actions: **Ping Now** (live RTT check), **Disconnect**, **Forget Host Key**, and **Edit Profile**.
- **Error / Reconnecting (`DIAG-ERROR`)**: Shows structured failure category, attempt count / next retry countdown (if transient), raw sanitized stderr/bridge diagnostic (e.g., `HERDR_BRIDGE_ERROR:SOCKET_NOT_FOUND`), actionable troubleshooting checklist, and **Retry Now** / **Edit Profile** / **Forget Host Key** actions.

---

## Plans

### SSH-P1: CI, Protocol 22 Codec & Core Domain Models
- **Scope**:
  - Add GitHub Actions workflow `.github/workflows/flutter-ci.yml` running `flutter analyze` and `flutter test` in `app/` on `pull_request` (any base branch) and `push` to `main`.
  - Implement all Protocol 22 NDJSON framing, request/response correlation types, `HerdrRpcError`, `HerdrTransportError`, `ServerCapabilities`, `PingResult`, `SessionSnapshot`, `WorkspaceInfo`, `WorktreeInfo`, `WorkspaceWorktreeInfo`, `TabInfo`, `PaneInfo`, `AgentInfo`, `PaneLayoutSnapshot`, `PaneReadResult`, `InstalledPluginInfo`, `PluginActionInfo`, `EventEnvelope` (all 26 `EventKind` variants), `Subscription`, `SubscriptionEventEnvelope`, and `MachineProfile` / `KnownHostPin` / `ConnectionPhase` domain models in `app/lib/src/protocol/` and `app/lib/src/models/`.
  - Add golden/schema-backed unit tests verifying serialization/deserialization against fixtures extracted from `docs/protocol/herdr-protocol-22.json`, including `tokens`, `worktree`, unknown fields, unknown `EventKind`, and `16 MiB` frame guard.
- **Temporary restrictions**:
  - No live SSH socket I/O or Isolate transport yet (delivered in `SSH-P2`).
  - No persistent secure storage yet (delivered in `SSH-P3`).
  - No UI screens yet (delivered in `SSH-P4`).
- **Acceptance**:
  - `cd app && flutter analyze` exits `0` with zero warnings/infos.
  - `cd app && flutter test` passes all unit tests covering request serialization, response/error demultiplexing, `ping`/`pong` protocol 22 validation, all 26 `EventKind` variants, `Subscription` payloads, `WorkspaceInfo.tokens`, `InstalledPluginInfo`/`PluginActionInfo`, and validation rules for `MachineProfile`.
  - GitHub Actions CI workflow runs cleanly on the PR.
- **Technical notes**:
  - Keep `app/lib/src/protocol/` pure Dart (`dart:convert` only, no Flutter `ui` imports) so it runs identically inside `TransportIsolate` and unit tests.
  - Strictly check `docs/protocol/herdr-protocol-22.json` for nullable vs required fields (e.g. `WorkspaceInfo.worktree` is nullable, `WorkspaceInfo.tokens` defaults to `{}` when omitted, `PaneInfo.state_labels` and `tokens` default to `{}`).
  - Add `.github/workflows/flutter-ci.yml` with `subosito/flutter-action` matching Dart/Flutter SDK constraint in `app/pubspec.yaml`.

### SSH-P2: Tailscale SSH Transport, Socket Bridge & Dart Isolate Pool
- **Scope**:
  - Implement the stdio↔Unix socket remote bridge command builder (safe single-quoted POSIX `sh -c` with socket discovery across XDG/macOS/custom paths and `socat` → `python3` → `nc -U` fallback).
  - Implement the multiplexed SSH client wrapper (RFC 4252 `"none"` auth, Tailscale `check` URL detection, SHA-256 TOFU host-key verification callback, keepalive `15s` / 3 misses, Channel 1 RPC + `ping` handshake + concurrent string-`id` demux, Channel 2 `events.subscribe` + `subscription_started` gate + pane-scoped subscription helper, coupled teardown).
  - Implement `TransportIsolate` and `TransportPoolController` managing independent per-machine connections, exponential backoff (`1s..30s ±20%`), fatal vs transient error classification, isolated `TestConnection` probes, and `AppLifecycleState` suspend/resume handling.
- **Prototype**:
  - **Before** writing the full `TransportIsolate` actor, run a focused spike/prototype verifying `dartssh2` (or a minimal clean-room `none`-auth extension) against a local/Tailscale SSH test harness:
    1. Does `SSHClient` complete RFC 4252 `"none"` userauth (when server advertises `"none"` in `SSH_MSG_USERAUTH_FAILURE` methods or accepts `"none"` directly)?
    2. Does `onVerifyHostKey` expose the exact raw host-key bytes and key type needed to compute OpenSSH `SHA256:<base64>`?
    3. Can one `SSHClient` open two concurrent `execute(...)` channels (`Channel 1` + `Channel 2`) simultaneously without blocking each other's `stdout` streams?
    4. Can SSH banner / `onUserInfoRequest` capture Tailscale `check` mode URLs?
  - **Pass criteria**: Automated integration test passes all 4 checks on a mock/local SSH server (and documented manual smoke check against a real Tailscale SSH node if available). **Fail fallback**: If upstream `dartssh2` rejects `"none"` auth without patching, document a minimal, clean-room fork/path-dependency patch in `app/packages/dartssh2` (preserving MIT license compatibility) or open an outbox/blocker if an external dependency prevents `"none"` auth.
- **Temporary restrictions**:
  - Uses in-memory `KnownHostStore` and `MachineProfile` inputs injected by caller; encrypted on-device persistence is wired in `SSH-P3`.
  - No UI widgets yet (delivered in `SSH-P4`).
- **Acceptance**:
  - Automated unit & mock-SSH integration tests pass for: concurrent Channel 1 RPCs without HOL blocking, `ping` protocol != 22 fatal rejection, Channel 2 `subscription_started` handshake and event streaming, coupled teardown when either channel drops, TOFU match/first-use/mismatch callbacks, Tailscale `check` URL extraction, bridge script generation/error parsing (`SOCKET_NOT_FOUND`, `NO_BRIDGE_TOOL`, `CONNECT_FAILED`), backoff schedule & fatal-no-retry, and lifecycle pause/resume.
  - `cd app && flutter analyze && flutter test` passes with zero issues.
- **Technical notes**:
  - Verify exact `dartssh2` API (`SSHClient`, `SSHSocket.connect`, `onVerifyHostKey`, `onUserInfoRequest`, `disableHostKeyVerification`, `keepAliveInterval`) first during the Prototype step.
  - Never interpolate `sessionName` or `customSocketPath` unescaped into `sh -c`: pass them as positional `$1` arguments to `sh -c '...' _ "$arg"` with single-quote escaping.
  - Remember `Isolate.spawn` message passing constraints: send plain Dart primitives/maps/SendPorts or immutable value objects compatible with `SendPort.send`.

### SSH-P3: Secure Local Storage for Machine Profiles & TOFU Known Hosts
- **Scope**:
  - Implement `SecureMachineRepository` and `SecureKnownHostRepository` backed by `flutter_secure_storage` (iOS Keychain `first_unlock`, Android Keystore / EncryptedSharedPreferences) with abstract storage adapter interface for deterministic unit testing.
  - Implement atomic read/write, schema versioning (`schemaVersion: 1`), safe corrupt-data recovery (`StorageCorruptionException`), profile CRUD, and conditional host-key cleanup on machine delete (only delete pin when no remaining profile uses the same `host:port`).
  - Wire `TransportPoolController` to `SecureKnownHostRepository` and `SecureMachineRepository` (`lastConnectedAt` updates, auto-connect list on launch/resume).
- **Temporary restrictions**:
  - No UI screens yet (delivered in `SSH-P4`).
- **Acceptance**:
  - `flutter test` passes covering CRUD round-trips, input validation enforcement, corrupt JSON recovery without app crash, conditional known-host deletion when two profiles share `host:port`, and `lastConnectedAt` persistence.
  - `flutter analyze` passes cleanly on iOS/Android platform imports.
- **Technical notes**:
  - Verify `flutter_secure_storage` Android/iOS config (`AndroidOptions(encryptedSharedPreferences: true)` or latest v9/v10 defaults, `IOSOptions(accessibility: KeychainAccessibility.first_unlock)`) and check `app/android` / `app/ios` minimum SDK versions.
  - Ensure repository methods are safe when called from the UI Isolate while `TransportIsolate` requests/updates pins via RPC over `SendPort`.

### SSH-P4: Machines, Host Form, TOFU & Diagnostics UI
- **Scope**:
  - Replace the template counter app in `app/lib/main.dart` with the `herdr-anywhere` Material 3 app shell (`ThemeMode.system` light + dark themes) and wire the Machine Management flow:
    - Machines list (`MACHINES-EMPTY`, `MACHINES-LIST`, `MACHINES-ERROR`) with live status pills, reconnect/connect/disconnect actions, and auto-connect on launch + `AppLifecycleState.resumed`.
    - Add / Edit Machine form (`FORM-NEW`, `FORM-VALIDATION`, `FORM-TEST-OK`, `FORM-TEST-ERROR`, `FORM-EDIT`, `DELETE-CONFIRM`) with isolated Test Connection probe.
    - TOFU First-Use (`TOFU-FIRST-USE`), TOFU Key Mismatch (`TOFU-MISMATCH`), and Tailscale SSH Check Mode (`AUTH-CHECK`) modals using `url_launcher`.
    - Machine Diagnostics screen (`DIAG-CONNECTED`, `DIAG-ERROR`) with `Ping Now`, `Forget Host Key`, channel health, capabilities, and error-specific troubleshooting hints.
  - Provide a clean placeholder navigation hook when tapping an active connected machine's "Open Session (Spec 2)" or viewing status so Spec 2 plugs in seamlessly without modifying transport/storage layers.
- **Temporary restrictions**:
  - Selecting a connected machine opens Diagnostics (workspace/tab/pane session tree is added in Spec 2).
- **Acceptance**:
  - Widget tests verify all 14 UI states (`MACHINES-EMPTY`, `MACHINES-LIST`, `MACHINES-ERROR`, `FORM-NEW`, `FORM-VALIDATION`, `FORM-TEST-OK`, `FORM-TEST-ERROR`, `FORM-EDIT`, `DELETE-CONFIRM`, `TOFU-FIRST-USE`, `TOFU-MISMATCH`, `AUTH-CHECK`, `DIAG-CONNECTED`, `DIAG-ERROR`) in both Light and Dark themes using a fake/mock `TransportPoolController`.
  - `cd app && flutter analyze && flutter test` passes cleanly.
  - Real-device/emulator smoke checklist documented in PR (capturing Light & Dark screenshots of the running Flutter app).
- **Technical notes**:
  - Keep widget tests fast and deterministic by injecting a fake `TransportPoolController` and in-memory `SecureMachineRepository` / `SecureKnownHostRepository`.
  - Respect safe areas, keyboard avoidance on the Add/Edit Machine form (`SingleChildScrollView` + `MediaQuery.viewInsets`), and `48dp` minimum tap targets.
