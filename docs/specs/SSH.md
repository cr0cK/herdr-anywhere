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
- **V1 authentication scope (`tailscaleSsh`)**: V1 supports **Tailscale SSH** exclusively (RFC 4252 `"none"` authentication over the Tailscale WireGuard network, plus Tailscale SSH `check` mode browser re-authentication when required by tailnet ACLs). The mobile device must have an active Tailscale client tunnel connected to the target tailnet.
- **Forward-compatible profile model**: Every stored machine profile includes `authMode` (`"tailscaleSsh"`) and `port` (fixed to `22` in V1 Tailscale SSH mode) so future specs can add `sshd` Ed25519 key auth, custom ports, or password auth without migrating or breaking existing stored profiles.
- **Explicitly out of scope in `SSH`**:
  - Ed25519 key generation/import, `sshd` public-key auth, custom SSH ports, or SSH password auth.
  - Automatic Tailscale API / `tailscale status` peer discovery (users enter the Tailscale MagicDNS hostname or tailnet IP manually).
  - Workspace, worktree, tab, pane, and agent state reducer or navigation screens (deferred to Spec 2).
  - Terminal ANSI rendering, `pane.read` display, and `agent.prompt` / key bar UI (deferred to Spec 3).
  - `herdr-greenlight` plugin discovery UI and quota/PR views (deferred to Spec 4).

## 2. Protocol 22 Wire Contract & Domain Models

### 2.1 NDJSON Framing & Channel Semantics
- Every RPC and event channel communicates via UTF-8 newline-delimited JSON (`\n`-terminated single-line JSON objects; `\r\n` tolerated on read, `\n` always emitted on write).
- Outgoing requests conform to `#/schemas/request`: `{"id":"<string>","method":"<string>","params":{...}}`.
- Request `id` is a monotonic per-connection string (`"req-1"`, `"req-2"`, ...); numeric JSON IDs are never emitted.
- **One-shot ordinary RPC vs. streaming sockets (`herdr 0.9.0` contract)**:
  - On `herdr 0.9.0`, ordinary RPC connections (`ping`, `session.snapshot`, `pane.read`, `pane.send_text`, `agent.prompt`, `plugin.list`, etc.) read one `\n`-terminated request, write one `\n`-terminated response (`success_response` or `error_response`), and close the Unix socket (`EOF`). *(Note: this refines the single-persistent-RPC-channel diagram in `docs/architecture.md` §2 for `herdr 0.9.0` compatibility while preserving a single persistent SSH connection per host.)*
  - Accordingly, each ordinary RPC executes over its own short-lived SSH `exec` bridge channel on the host's single persistent SSH session (with a bounded pool of at most `6` concurrent in-flight RPC channels per machine; additional calls queue in FIFO order).
  - Receiving `EOF` immediately after a complete matching response frame on an ordinary RPC channel is treated as normal completion. Receiving `EOF` before a complete response frame is treated as a channel failure (`unexpectedEof`).
- **Response correlation & settlement**:
  - Incoming RPC frames must match `#/schemas/success_response` (`{"id":"...","result":{...}}`) or `#/schemas/error_response` (`{"id":"...","error":{"code":"...","message":"..."}}`) with `id` equal to the request's string `id`.
  - Every pending RPC caller settles **exactly once**:
    - On `timeout` (default `10s`, configurable per call): settles with `HerdrTransportError(kind: timeout, isOutcomeUnknown: isMutating)` and discards any late reply or post-disconnect completion.
    - On disconnect, suspension, or profile edit while in flight: if the request bytes had already been flushed to the SSH channel, mutating RPCs (`pane.send_*`, `agent.*`, `workspace.*`, `worktree.*`, `tab.*`, `plugin.action.invoke`, etc.) settle with `HerdrTransportError(kind: disconnectedInFlight, isOutcomeUnknown: true)` and are **never** automatically replayed; read-only RPCs settle with `isOutcomeUnknown: false`.
    - On `error_response`: settles with `HerdrRpcError(code, message)` (confirmed server rejection; `isOutcomeUnknown: false`).
- **Size guards**:
  - Outbound request line length is capped at `1 MiB` (`1,048,576` UTF-8 bytes) before transmission; exceeding this fails locally with `HerdrTransportError(kind: requestTooLarge, isRetryable: false)` without opening a channel.
  - Inbound line length is capped at `16 MiB` (`16,777,216` bytes) before JSON decoding; exceeding this closes the channel with `frameTooLarge`.
- **Two-phase framing on Event Subscription channels**:
  - *Pre-acknowledgement phase*: accepts either `success_response` matching the `events.subscribe` request `id` with `result.type == "subscription_started"`, or `error_response` matching `id` (which fails the stream with `HerdrRpcError`). Any frame with mismatched `id` or malformed JSON fails the channel and triggers teardown.
  - *Streaming phase*: after `subscription_started`, parses `#/schemas/event` (`EventEnvelope`: `{"event": "...", "data": {...}}`) and `#/schemas/subscription_event` (`SubscriptionEventEnvelope`: `{"event": "...", "data": {...}}`). Malformed JSON or frames missing `event`/`data` fail the stream and trigger reconnect.

### 2.2 Protocol Handshake & Version Gate
- Immediately after SSH authentication succeeds on any new connection, the client executes `{"id":"req-1","method":"ping","params":{}}` over an RPC `exec` channel.
- The server must reply with `result.type == "pong"` and `result.protocol == 22`.
- The client stores `result.version` (e.g., `"0.9.0"`) and optional `result.capabilities` (`ServerCapabilities`: `live_handoff`, `detached_server_daemon`, `endpoint_protocol_generation`, `surface_interest`, `health_check`) for diagnostics and downstream specs.
- If `result.protocol != 22`, the client aborts the connection immediately with a fatal non-retryable `protocolMismatch` error (`expected 22, got <n>`).

### 2.3 Typed Domain Models
- Typed immutable Dart models are implemented 1:1 from `docs/protocol/herdr-protocol-22.json`:
  - Core results: `PingResult`, `ServerCapabilities`, `SessionSnapshot`, `WorkspaceInfo` (preserving `tokens: Map<String, String>` and `worktree: WorkspaceWorktreeInfo?`), `WorktreeInfo`, `TabInfo`, `PaneInfo` (preserving `tokens: Map<String, String>`, `scroll: PaneScrollInfo?`, `agent_session: AgentSessionInfo?`, `state_labels: Map<String, String>`, `revision`), `AgentInfo`, `AgentStatus` (`idle`, `working`, `blocked`, `done`, `unknown`), `PaneLayoutSnapshot`, `PaneReadResult` (`ReadSource`: `visible | recent | recent_unwrapped | detection`; `ReadFormat`: `text | ansi`), `InstalledPluginInfo`, `PluginActionInfo`.
  - Events (`#/schemas/event`): `EventEnvelope` covering all 26 `EventKind` variants (`workspace_created`, `workspace_updated`, `workspace_metadata_updated`, `workspace_closed`, `workspace_renamed`, `workspace_moved`, `workspace_reordered`, `workspace_focused`, `worktree_created`, `worktree_opened`, `worktree_removed`, `tab_created`, `tab_closed`, `tab_renamed`, `tab_moved`, `tab_focused`, `pane_created`, `pane_closed`, `pane_updated`, `pane_focused`, `pane_moved`, `pane_output_changed`, `pane_exited`, `pane_agent_detected`, `pane_agent_status_changed`, `layout_updated`).
  - Targeted subscription events (`#/schemas/subscription_event`): `SubscriptionEventEnvelope` covering `pane.output_matched`, `pane.agent_status_changed`, and `pane.scroll_changed`.
  - Note on `pane_output_changed`: Protocol 22 `Subscription` (`#/schemas/request/$defs/Subscription`) does not define a `pane.output_changed` selector; live pane content updates in Spec 2/3 use `pane.output_matched` / `pane.scroll_changed` / `pane.agent_status_changed` targeted streams and/or bounded `pane.read` revision checks over RPC.
  - Errors: `HerdrRpcError(code, message)` distinguished cleanly from `HerdrTransportError(kind, message, isRetryable, isOutcomeUnknown, diagnostics)`.
- Forward compatibility: unknown JSON properties inside known objects are ignored; an unrecognized `event` name in `EventEnvelope` is logged at debug level and skipped without breaking the event stream.

## 3. Multiplexed Tailscale SSH Transport & Dart Isolate

### 3.1 Background Isolate Boundary
- All SSH TCP sockets, cryptographic key exchange, host-key fingerprint verification, remote socket bridge stdio framing, reconnect timers, and NDJSON parsing run inside a dedicated background Dart Isolate (`TransportIsolate`).
- The Flutter UI Isolate communicates with `TransportIsolate` solely through typed command messages (`ConnectMachine`, `DisconnectMachine`, `RetryMachine`, `RespondHostKey`, `CancelAuthCheck`, `ResumeAuthCheck`, `SendRpc`, `OpenPaneSubscription`, `ClosePaneSubscription`, `TestConnection`, `SetAppLifecycle`) and receives immutable state/event messages (`ConnectionStateChanged`, `HostKeyChallenge`, `AuthCheckRequired`, `EventReceived`, `PaneSubscriptionEvent`, `RpcResponse`, `SessionSyncBoundary`).
- Heavy `SessionSnapshot` or `PaneReadResult` JSON decoding completes inside `TransportIsolate` before crossing the Isolate boundary so the UI frame budget stays unblocked.

### 3.2 SSH Connection & Tailscale SSH Authentication
- Each active machine maintains at most **one persistent SSH client session** over a single TCP connection to `host:22` (connect timeout `15s`).
- SSH keepalive probes run every `15s`; `3` consecutive missed keepalives (`~45s`) mark the connection dead and trigger reconnect (disabled while paused in `awaitingAuthCheck` so Tailscale's held userauth wait does not time out prematurely).
- Authentication uses RFC 4252 method `"none"` with the profile's `username` (no password, no private key; client must ensure `"none"` is attempted directly rather than forced behind `keyboard-interactive` when no credentials exist).
- **Tailscale SSH `check` mode (`checkPeriod: "once"` and `"always"`)**:
  - When Tailscale SSH ACL policy requires interactive re-authentication, `tailscaled` holds the pending SSH userauth handshake open and sends a Tailscale login URL via `SSH_MSG_USERAUTH_BANNER` (or keyboard-interactive prompt).
  - The transport validates that the extracted URL is `https` with host `login.tailscale.com` (or `*.tailscale.com`); non-matching URLs are rejected as `authDenied` and never launched in a browser. Full challenge URLs (containing session tokens) are redacted in diagnostic logs (`https://login.tailscale.com/a/[REDACTED]`).
  - While in `awaitingAuthCheck(authUrl)` (`AUTH-CHECK`), the transport **retains the pending SSH handshake connection** while the user switches to the external browser so `checkPeriod: "always"` can complete the held handshake seamlessly once approved in the browser.
  - On `AppLifecycleState.paused`, if a machine is currently in `awaitingAuthCheck`, the transport does **not** proactively tear down that pending auth handshake (only normal active sessions are suspended on pause); if the OS reclaims the socket while backgrounded or the check expires (`5 min` wait cap), `AppLifecycleState.resumed` detects the closed socket and cleanly transitions to a fresh handshake or retryable error.
  - Tapping **Cancel** in `AUTH-CHECK` aborts the held handshake and sets intent to `pausedByUser` (`disconnected`). Tapping **I've Authenticated** either awaits completion of the still-live held handshake (for `2s`) or initiates a fresh handshake if the held socket closed.
- If RFC 4252 `"none"` authentication is rejected with `auth_failed` (or remote closes pre-auth without a valid Tailscale check URL), transition to fatal `error(authDenied)` with actionable diagnostics hinting that Tailscale SSH (`tailscale up --ssh`) and tailnet ACL permission are required.

### 3.3 Event Channels & Snapshot Synchronization Boundary
- **Global Event Channel (Channel 2)**: A dedicated long-lived SSH `exec` channel running the remote socket bridge. Immediately after `ping` passes (`protocol == 22`), Channel 2 sends `events.subscribe` with all **24 exact global selector objects** per `#/schemas/request/$defs/Subscription`:
  `workspace.created`, `workspace.updated`, `workspace.metadata_updated`, `workspace.renamed`, `workspace.moved`, `workspace.reordered`, `workspace.closed`, `workspace.focused`, `worktree.created`, `worktree.opened`, `worktree.removed`, `tab.created`, `tab.closed`, `tab.focused`, `tab.renamed`, `tab.moved`, `pane.created`, `pane.closed`, `pane.updated`, `pane.focused`, `pane.moved`, `pane.exited`, `pane.agent_detected`, `layout.updated`.
- Outgoing `events.subscribe` requests are validated against the exact allowed `Subscription` variants before sending.
- Channel 2 must receive `subscription_started` within `10s`; otherwise Channel 2 fails and tears down the SSH session.
- **Targeted Pane Subscription Channels**: Because `pane.agent_status_changed`, `pane.scroll_changed`, and `pane.output_matched` require `pane_id` and Herdr fixes selectors for the lifetime of an `events.subscribe` stream, Spec 2/3 pane-scoped subscriptions open as separate bounded `exec` channels (`max 2` concurrent pane streams per machine, identified by a monotonic `streamGeneration` token) without interrupting Channel 2. Switching panes closes the previous pane stream first; stale pushes from superseded `streamGeneration` tokens or closed panes are discarded, and pane-stream failures (`pane_not_found`, EOF) surface only to the pane stream caller while leaving the global Channel 2 healthy.
- **Transport Readiness vs. Session Sync Boundary**:
  - `SSH` separates **transport readiness** (`connected`: SSH authenticated + `ping` `protocol == 22` + Channel 2 `subscription_started`) from **session snapshot readiness** (Spec 2).
  - Once Channel 2 enters streaming phase on connect or reconnect, `TransportIsolate` buffers incoming global events per connection generation (bounded ring buffer of `256` events) and signals `SessionSyncBoundary(readyForSnapshot)` so Spec 2 can invoke `session.snapshot`, hydrate baseline state, and drain/replay buffered events in order before consuming live events. If the buffer overflows `256` events before snapshot completes, `TransportIsolate` flags `overflow: true` so Spec 2 triggers a fresh `session.snapshot`.
- **Coupled global health**: If Channel 2 closes or errors unexpectedly while connected, the SSH session and all in-flight RPC/pane channels are torn down together (`reconnecting`) so event state never silently goes stale.

### 3.4 Connection Intent, Lifecycle & Backoff
- **Connection intent vs. transport phase**: Each machine stores `ConnectionIntent` (`auto`, `manualActive`, `userDisconnected`) separately from `ConnectionPhase`:
  - `disconnected`, `connecting`, `awaitingHostKey`, `awaitingAuthCheck`, `connected`, `reconnecting`, `error`.
- **Transient vs. fatal error classification**:
  - *Transient (auto-reconnect)*: TCP timeout/refused/unreachable, DNS failure, SSH EOF/keepalive timeout, Channel 2 unexpected EOF, `HERDR_BRIDGE_ERROR:CONNECT_FAILED` (Herdr server temporarily stopped).
  - *Fatal (no auto-retry)*: `hostKeyMismatch`, `hostKeyRejected`, `authDenied`, `protocolMismatch`, `socketNotFound`, `permissionDenied`, `noBridgeTool`, `invalidConfig`, `requestTooLarge`.
- **Indefinite bounded exponential backoff**: Transient failures retry indefinitely at `1s, 2s, 4s, 8s, 16s, 30s, 30s, ...` with `±20%` jitter, **clamped so the final delay never exceeds `30s`**. Tapping **Retry** resets `attempt = 0` and connects immediately.
- **App launch & lifecycle**:
  - On app launch, profiles with `autoConnect == true` initialize `intent = auto` and connect in parallel.
  - User **Disconnect** or **Cancel** (including TOFU first-use cancel or Auth Check cancel) sets `intent = userDisconnected`; user **Connect** or **Retry** sets `intent = manualActive` (or `auto` if `autoConnect == true`).
  - On `AppLifecycleState.paused` / `detached`, `TransportIsolate` cancels pending backoff timers and cleanly closes active SSH sessions (except active `awaitingAuthCheck` handshakes, per §3.2) without changing `ConnectionIntent`.
  - On `AppLifecycleState.resumed`, all machines whose `intent` is `auto` or `manualActive` and whose phase is `disconnected` or `reconnecting` reconnect immediately in parallel; machines in `userDisconnected`, `awaitingHostKey`, or fatal `error` stay untouched until user action. Reconnect callbacks ignore stale connection generation tokens from pre-pause sessions.

## 4. Remote Socket Discovery & Stdio↔Unix Socket Bridge

- Remote `exec` invokes POSIX `sh -c '...' _ "$arg"` passing optional user inputs strictly as single-quoted positional arguments (`$1`), never interpolating user strings into shell syntax.
- **Socket resolution order** on the remote host:
  1. If `customSocketPath` is set and non-empty: resolve leading `~/` against `"$HOME/"` and verify `[ -S "$SOCK" ]`.
  2. Else if `sessionName` is set and non-empty and not `"default"`: validate `^[A-Za-z0-9._-]{1,64}$` and reject `.` / `..` / any segment without `[A-Za-z0-9_-]`; probe `${XDG_CONFIG_HOME:-$HOME/.config}/herdr/sessions/$SESSION/herdr.sock`, then `$HOME/Library/Application Support/herdr/sessions/$SESSION/herdr.sock`.
  3. Else (default session): probe `${XDG_CONFIG_HOME:-$HOME/.config}/herdr/herdr.sock`, then `$HOME/Library/Application Support/herdr/herdr.sock`.
  4. If no existing Unix socket is found, write `HERDR_BRIDGE_ERROR:SOCKET_NOT_FOUND:<attempted_paths>` to stderr and exit with code `2`.
- **Bridge tool selection & escaping**:
  1. If `command -v python3 >/dev/null 2>&1` and `SOCK` contains `socat` address metacharacters (`,`, `:`, `!`), OR as fallback #2: run `python3 -u -c '...' "$SOCK"` (passing `$SOCK` directly to `socket.socket(AF_UNIX, SOCK_STREAM).connect(sys.argv[1])` with `selectors` bidirectional stdin↔socket↔stdout forwarding, clean half-close handling, and structured stderr reporting for `PermissionError` -> `PERMISSION_DENIED` vs `ConnectionRefusedError` -> `CONNECT_FAILED`).
  2. Otherwise, when `command -v socat >/dev/null 2>&1` and `SOCK` contains no `,`, `:`, or `!`: run `socat - "UNIX-CONNECT:$SOCK"`.
  3. Fallback #3: `nc -U "$SOCK"` (when `command -v nc >/dev/null 2>&1` and `nc -h 2>&1 | grep -q -- '-U'`).
  4. If none available, write `HERDR_BRIDGE_ERROR:NO_BRIDGE_TOOL` to stderr and exit with code `3`.
- **Structured bridge stderr metadata**:
  - Immediately upon connecting to `$SOCK` (before forwarding stdin/stdout), the bridge writes one bounded diagnostic line to stderr: `HERDR_BRIDGE_OK:<tool>:<resolved_socket_path>\n` (captured by `TransportIsolate` from channel stderr without polluting JSON stdout, surfaced in `FORM-TEST-OK` and `DIAG-CONNECTED`).
  - Failures write `HERDR_BRIDGE_ERROR:<CODE>:<detail>` where `<CODE>` is one of:
    - `SOCKET_NOT_FOUND` (fatal)
    - `NO_BRIDGE_TOOL` (fatal)
    - `PERMISSION_DENIED` (fatal — e.g. socket owned by another UID with mode `0600`)
    - `CONNECT_FAILED` (transient — stale socket / `ECONNREFUSED`, Herdr server not running)
  - When `socat` or `nc` exits non-zero before stdout framing without emitting a structured marker, the transport checks stderr for `Permission denied` (`PERMISSION_DENIED`) vs `Connection refused` (`CONNECT_FAILED`).

## 5. TOFU Host Key Verification

- Known-host pins are keyed by `<host_lowercase_trimmed>:<port>` (e.g., `macbook.tail1234.ts.net:22`).
- Each pin records `{ hostPortKey, keyType, fingerprintSha256, version, trustedAt }`, where `version` is a monotonic integer incremented on every write and `fingerprintSha256` is canonical OpenSSH format `"SHA256:" + base64WithoutPadding(sha256)`.
- **Verified `dartssh2` callback contract**: `dartssh2` `onVerifyHostKey(String type, Uint8List fingerprint)` supplies UTF-8/raw fingerprint bytes depending on version (see `SSH-P2` Prototype); the client must normalize/verify the exact OpenSSH `SHA256:<base64>` representation against a real Tailscale SSH host key rather than blind-hashing the callback parameter.
- **Serialized pin & trust operations**: All reads, writes, trusts, replacements, and deletions on `KnownHostRepository` are serialized through an async mutex keyed by `hostPortKey`. Trust decisions (`RespondHostKey`) include the `expectedPinVersion` (or `null` for first-use) presented in the prompt so two concurrent prompts for the same `host:port` cannot silently overwrite each other.
- **First connection** (no pin for `host:port`):
  - Handshake pauses before authentication in `awaitingHostKey(isMismatch: false)` (`TOFU-FIRST-USE`), presenting machine name, `host:port`, `keyType`, and `fingerprintSha256`.
  - **Trust & Connect**: persists the pin (for saved machines; for unsaved **Test Connection** probes, trust is staged in memory and persisted **only** when the user taps **Save** on the form so cancelling an unsaved form leaves zero orphan pins) and resumes connection.
  - **Cancel**: aborts handshake without saving a pin, sets `intent = userDisconnected`, and transitions to `disconnected` (`hostKeyRejected` recorded in diagnostics).
- **Subsequent connection matching pin** (exact `keyType` and `fingerprintSha256` match): proceeds silently.
- **Key mismatch** (stored pin differs in `keyType` or `fingerprintSha256`):
  - Handshake aborts immediately in `awaitingHostKey(isMismatch: true)` (`TOFU-MISMATCH`), displaying both the previously trusted fingerprint (`trustedAt`) and the new presented fingerprint with an explicit security warning.
  - Default/primary safe action is **Cancel** (retains existing pin, transitions to fatal `error(hostKeyMismatch)`).
  - Explicit destructive action **Replace & Trust New Key** overwrites the stored pin (recording `version + 1`), reconnects the target machine, and forces any other live sessions sharing `host:port` to re-verify on reconnect (or closes them if their presented key mismatches the new pin). When replacing a pin shared by multiple saved profiles, the modal explicitly lists the affected profile names.
- **Forgetting / deleting pins**:
  - Users can tap **Forget Host Key** from Diagnostics (`DIAG-CONNECTED` / `DIAG-ERROR`) or Edit Machine (`FORM-EDIT`). If the machine is currently connected, forgetting its pin immediately disconnects it so the next connection re-verifies TOFU.
  - Deleting a machine profile deletes the pin for its `host:port` **only** if no other saved profile references that same `host:port`.

## 6. Machine Profiles & Secure Local Storage

- **MachineProfile schema (`schemaVersion: 1`)**:
  - `id`: UUID v4 string (immutable primary key).
  - `name`: display label, trimmed, `1..64` characters.
  - `host`: Tailscale MagicDNS hostname, short tailnet name, or Tailscale IPv4 (`100.64.0.0/10`) / IPv6 (`fd7a:115c:a1e0::/48`), trimmed, non-empty, max `253` chars, no whitespace or control characters. Non-tailnet public/LAN IPs are allowed only with an inline warning hint ("Tailscale SSH requires a Tailscale host reachable over your tailnet").
  - `port`: integer `1..65535`, fixed to `22` (read-only) while `authMode == tailscaleSsh`.
  - `username`: SSH user, trimmed, `1..64` chars, no whitespace or control characters.
  - `authMode`: enum (`"tailscaleSsh"`).
  - `sessionName`: optional string; when non-empty, must match `^[A-Za-z0-9._-]{1,64}$`, must not equal `.` or `..`, and must contain at least one `[A-Za-z0-9_-]`.
  - `customSocketPath`: optional string; when non-empty, must start with `/` or `~/` and contain no `\r`, `\n`, or NUL (`\x00`).
  - `autoConnect`: boolean, default `true`.
  - `createdAt`: ISO-8601 UTC timestamp.
  - `lastConnectedAt`: nullable ISO-8601 UTC timestamp, updated when transport reaches `connected`.
- **Persistence**:
  - Stored via `flutter_secure_storage` (`^10.0.0`, using platform-native Keychain `KeychainAccessibility.first_unlock` on iOS and Android Keystore-backed AES cipher defaults in v10—avoiding deprecated v9 `encryptedSharedPreferences`).
  - Profiles and known-host pins are stored under versioned JSON keys (`herdr_anywhere.v1.machines`, `herdr_anywhere.v1.known_hosts`).
  - **Three distinct storage error paths** (never crashing app launch):
    1. *Per-record invalid entries*: valid records are loaded and displayed; invalid records are quarantined and surfaced via a non-destructive warning banner (`MACHINES-ERROR`).
    2. *Whole-blob JSON corruption*: 0 records parseable; surfaces `MACHINES-ERROR` explaining that saved data cannot be parsed, requiring explicit confirmation before **Reset Corrupted Store** wipes the unreadable blob.
    3. *Transient secure-storage unavailable / locked*: surfaces retryable read error banner with **Retry Read** and **never** offers destructive wipe as the primary action.

## 7. UI Design System & Screens

All UI uses Flutter's `package:material_ui/material_ui.dart` (`ThemeMode.system` supporting both Light and Dark themes) and mobile-first ergonomics (`>= 48x48dp` interactive hit targets).

### 7.0 Design System Foundation
- **Single source of truth (`app/lib/src/design_system/`)**:
  - Theme tokens live in a typed `ThemeExtension<HerdrThemeTokens>` (`HerdrTheme.dark()`, `HerdrTheme.light()`, accessed via `Theme.of(context).extension<HerdrThemeTokens>()` / `context.herdrTheme`) built exclusively with `package:material_ui/material_ui.dart`.
  - `HerdrTheme.dark()` and `HerdrTheme.light()` map `ColorScheme` and all Material component/state colors centrally to the Herdr token palette below.
  - **Color tokens** (canonical Dark / Light values synchronized 1:1 with `docs/specs/mockups/SSH.html`; all filled button pairs meet WCAG AA `>= 4.5:1` contrast; Dart `Color(0xAARRGGBB)` ↔ CSS `#RRGGBBAA`):
    - `bg`: Dark `0xFF0B1118` (`#0b1118`) · Light `0xFFF3F6FA` (`#f3f6fa`)
    - `surface`: Dark `0xFF131D29` (`#131d29`) · Light `0xFFFFFFFF` (`#ffffff`)
    - `surfaceElevated`: Dark `0xFF1A2636` (`#1a2636`) · Light `0xFFF8FAFC` (`#f8fafc`)
    - `fg`: Dark `0xFFE6EDF3` (`#e6edf3`) · Light `0xFF14202B` (`#14202b`)
    - `muted`: Dark `0xFF8B9BAB` (`#8b9bab`) · Light `0xFF526273` (`#526273`)
    - `border`: Dark `0xFF263547` (`#263547`) · Light `0xFFD4DDE7` (`#d4dde7`)
    - `accent`: Dark `0xFF14B8A6` (`#14b8a6`) · Light `0xFF0F766E` (`#0f766e`)
    - `accentFg`: Dark `0xFF042F2E` (`#042f2e`, `5.81:1`) · Light `0xFFFFFFFF` (`#ffffff`, `5.47:1`)
    - `ok`: Dark `0xFF22C55E` (`#22c55e`) · Light `0xFF15803D` (`#15803d`)
    - `okBg`: Dark `0x1F22C55E` (`#22c55e1f`) · Light `0x1A16A34A` (`#16a34a1a`)
    - `warn`: Dark `0xFFF59E0B` (`#f59e0b`) · Light `0xFFB45309` (`#b45309`)
    - `warnBg`: Dark `0x1FF59E0B` (`#f59e0b1f`) · Light `0x1AD97706` (`#d977061a`)
    - `danger`: Dark `0xFFF05252` (`#f05252`) · Light `0xFFC81E1E` (`#c81e1e`)
    - `dangerFg`: Dark `0xFF140505` (`#140505`, `5.73:1`) · Light `0xFFFFFFFF` (`#ffffff`, `5.74:1`)
    - `dangerBg`: Dark `0x1FF05252` (`#f052521f`) · Light `0x1ADC2626` (`#dc26261a`)
    - `neutralBg`: Dark `0x2464748B` (`#64748b24`) · Light `0x1A64748B` (`#64748b1a`)
  - **Shape, spacing & typography tokens**:
    - Radii: `radiusCard = 14`, `radiusBanner = 12`, `radiusControl = 10`, `radiusControlCompact = 8`, `radiusModal = 18`, `radiusPill = 999`.
    - Spacing scale: `4 / 6 / 8 / 10 / 12 / 14 / 16 / 20` logical px.
    - Monospace styles: `monoBody` (`12sp`) and `monoBox` (`12sp`), both with `fontFamily: 'monospace'` and `fontFamilyFallback: ['SF Mono', 'Menlo', 'Roboto Mono', 'Courier New']`.
    - Touch targets: every interactive control (`HerdrPrimaryButton`, `HerdrSecondaryButton`, `HerdrDangerButton`, `HerdrDangerOutlineButton`, `HerdrIconButton`, `HerdrSwitch`, `HerdrCollapsibleSection` header, tappable cards) MUST guarantee a `>= 48x48dp` interactive hit box on the actual tappable/hit-tested widget (`minimumSize: Size(48, 48)` / `ConstrainedBox(minWidth: 48, minHeight: 48)` on the interactive element, never relying on outer padding alone).
- **Reusable UI kit primitives (`app/lib/src/design_system/`)**:
  - Shell & layout: `HerdrScaffold`, `HerdrAppBar`, `HerdrCard` (standard `surface` and `muted` `surfaceElevated` variants, `1px` `border`, `radiusCard`), `HerdrCollapsibleSection` (for Advanced Custom Socket Path).
  - Status & feedback: `HerdrStatusPill` (`HerdrTone`: `ok | warn | danger | neutral`, optional leading dot — shared foundation for Spec 2 agent statuses), `HerdrBanner` (`ok | warn | danger`, `radiusBanner`, bold title, body text, optional action bar).
  - Data & code: `HerdrMonoBox` (bordered `bg`-tinted container rendering selectable `SelectableText` with `monoBox` style for TOFU fingerprints and Tailscale URLs), `HerdrKeyValueList` (aligned label/value diagnostic & test-result rows).
  - Controls & dialogs: `HerdrPrimaryButton`, `HerdrSecondaryButton`, `HerdrDangerButton` (using `danger` / `dangerFg`), `HerdrDangerOutlineButton`, `HerdrIconButton`, `HerdrTextField` (label, error state, read-only styling), `HerdrReadOnlyBadge`, `HerdrSwitch`, `HerdrModalDialog` (shared dialog/sheet surface with `radiusModal` for `TOFU-FIRST-USE`, `TOFU-MISMATCH`, `AUTH-CHECK`, and `DELETE-CONFIRM`).
  - Allowed stock Flutter widgets in feature screens: structural layout and standard content primitives (`Column`, `Row`, `ListView`, `SingleChildScrollView`, `Padding`, `SizedBox`, `Spacer`, `Expanded`, `Flexible`, `SafeArea`, `Icon`, `Text`, `Center`, `Align`, `CircularProgressIndicator`) — all styled via `context.herdrTheme` / `Theme.of(context)`. Feature screens MUST NOT instantiate `ThemeData(...)` directly.
- **Anti-drift guard**:
  - Feature screens, `app/lib/main.dart`, and non-design-system files under `app/lib/` MUST NOT construct raw colors (`Color(...)`, `Color.from(...)`, `Color.fromARGB(...)`, `Color.fromRGBO(...)`, dot-shorthand `.new(...)`/`.from(...)` typed as `Color`, `Colors.*` except `Colors.transparent`, `HSVColor`, `HSLColor`) or instantiate `ThemeData(...)`.
  - Enforced by an automated Dart AST/type-resolution static guard test (`package:analyzer`) in `app/test/` scanning all `.dart` code ASTs under `app/lib/` outside `app/lib/src/design_system/` (ignoring comments and string literals, proving absence of raw color constructors/palette constants and local `ThemeData` instantiation).
  - Subsequent specs' HTML mockups (`docs/specs/mockups/*.html`) reuse this exact `:root[data-theme="dark"|"light"]` CSS token set.

### 7.1 Machines Screen (`/machines`)
- **Empty state (`MACHINES-EMPTY`)**: Shown when 0 machines are configured; explains Tailscale SSH requirement briefly and offers primary **Add Machine** CTA (`-> FORM-NEW`).
- **List state (`MACHINES-LIST`)**:
  - Displays each saved machine card with: machine `name`, `username@host:22`, optional session/socket subtitle, connection status pill (`Connected` ok, `Connecting` / `Reconnecting` warn, `Action Required` warn for TOFU/auth check, `Disconnected` neutral, `Error` danger), and latency / Herdr version badge when connected.
  - Tapping a connected or errored machine opens Machine Diagnostics (`-> DIAG-CONNECTED` / `-> DIAG-ERROR`).
  - Quick per-card action: **Connect** / **Disconnect** / **Retry** / **Resolve** (for `awaitingHostKey` or `awaitingAuthCheck`), plus **Edit** (`-> FORM-EDIT`).
  - Top bar includes **Add Machine** (`+`, `-> FORM-NEW`) and **Reconnect All** (restarts `disconnected`, `reconnecting`, and non-TOFU transient errors, while preserving pending `awaitingHostKey` / `awaitingAuthCheck` prompts and fatal `hostKeyMismatch` states).
- **Storage error banners (3 distinct non-overlapping states)**:
  - *Per-record warning (`MACHINES-ERROR`)*: Valid machines remain usable below a dismissible warning banner; exposes **Dismiss** only (never offers destructive reset).
  - *Whole-blob JSON corruption (`MACHINES-CORRUPT`)*: Shown when 0 profiles can be parsed; exposes **Reset Corrupted Store**, which requires a confirmation modal before wiping unreadable storage.
  - *Transient storage locked / unavailable (`MACHINES-LOCKED`)*: Exposes **Retry Read** without any destructive wipe option.

### 7.2 Add / Edit Machine Screen (`/machines/new`, `/machines/:id/edit`)
- **Shared field contract (`FORM-NEW`, `FORM-EDIT`)**:
  - Both Add and Edit render the exact same field set: `Display Name` (required), `Tailscale Host` (required), `SSH Username` (required), `Port` (`22` read-only in V1 Tailscale SSH mode), `Authentication Mode` (read-only badge `Tailscale SSH (Keyless)`), `Herdr Session Name` (optional), collapsible **Advanced** section containing `Custom Socket Path` (optional), `Auto-connect on launch` switch (default ON), and **Test Connection** button.
- **Inline validation (`FORM-VALIDATION`)**: Validates all fields per Section 6 rules on **Test Connection** or **Save**; displays field-level error messages without clearing valid fields.
- **Test Connection (`FORM-TEST-OK`, `FORM-TEST-ERROR`)**:
  - Runs an isolated end-to-end probe (SSH connect -> TOFU check if needed -> socket bridge -> `ping` `protocol == 22` -> Channel 2 `events.subscribe` `subscription_started` verification -> close) using the current form values **without** persisting the profile or orphan TOFU pins until the user taps **Save**.
  - On success (`FORM-TEST-OK`): displays verified host key status (noting "Pending save" for staged first-use pins), Herdr version, protocol `22`, Channel 2 subscription verified, bridge tool + resolved socket path, and ping RTT.
  - On failure (`FORM-TEST-ERROR`): displays structured error kind, human-readable message, and concrete fix hint (e.g., *"Run `tailscale up --ssh` on host"* or *"Start `herdr` on host"*).
- **Edit & Delete (`FORM-EDIT`, `DELETE-CONFIRM`)**:
  - Editing a saved machine also displays the pinned TOFU host key card with **Forget Host Key** (when a pin exists for `host:port`) and **Delete Machine** opening `DELETE-CONFIRM`. Saving changes to `host`, `username`, `sessionName`, or `customSocketPath` automatically disconnects and reconnects the machine if it was active.

### 7.3 Security & Auth Modals
- **TOFU First Use (`TOFU-FIRST-USE`)**: Modal sheet/dialog showing `host:port`, `keyType`, selectable monospace `SHA256:...` fingerprint, **Trust & Connect** (primary), and **Cancel** (secondary).
- **TOFU Key Mismatch (`TOFU-MISMATCH`)**: High-severity modal comparing `Previous fingerprint` (with trust date) vs. `Presented fingerprint`, listing any other saved profiles sharing `host:port`, safe primary **Cancel** button, and explicit destructive secondary **Replace & Trust New Key** button.
- **Tailscale SSH Check Mode (`AUTH-CHECK`, `AUTH-CHECK-VERIFYING`)**:
  - `AUTH-CHECK`: Modal showing the validated `https://login.tailscale.com/...` verification URL (`HerdrMonoBox`) with **Open in Browser** (`url_launcher`), **Copy URL** (copies to clipboard with confirmation feedback), **I've Authenticated** (`-> AUTH-CHECK-VERIFYING`), and **Cancel**.
  - `AUTH-CHECK-VERIFYING`: Non-dismissible verifying state showing progress indicator while awaiting completion of the held SSH handshake, Protocol 22 `ping`, and Channel 2 `subscription_started` (with **Cancel** fallback). Transitions to connected state only after all three succeed.

### 7.4 Machine Diagnostics Screen (`/machines/:id/diagnostics`)
- **Connected (`DIAG-CONNECTED`)**: Shows protocol & server health (`0.9.0`, `Protocol 22`, capabilities, Tailscale SSH `none` auth, last ping RTT), transport channels (1 persistent SSH TCP session, bounded per-RPC exec pool stats, Channel 2 Events `Subscribed • 24 global kinds`, SSH keepalive `15s`, resolved bridge tool & socket path from `HERDR_BRIDGE_OK`), pinned TOFU host key fingerprint, plus actions: **Ping Now** (live RTT check), **Disconnect**, **Forget Host Key**, and **Edit Profile**.
- **Error / Reconnecting (`DIAG-ERROR`)**: Shows structured failure category, attempt number & next retry countdown (if transient), sanitized diagnostic details (redacting any auth check URL tokens), error-specific troubleshooting hints (referencing `tailscale status` / Tailscale admin console for `hostKeyMismatch` since Tailscale SSH manages its own host key rather than `/etc/ssh`), and **Retry Now** / **Edit Profile** / **Forget Host Key** actions.

---

## Plans

### SSH-P1: CI, Android Manifest, Protocol 22 Codec & Core Domain Models
- **Scope**:
  - Add GitHub Actions workflow `.github/workflows/flutter-ci.yml` running `flutter analyze` and `flutter test` in `app/` on `pull_request` (any base branch) and `push` to `main`.
  - Add `<uses-permission android:name="android.permission.INTERNET"/>` to `app/android/app/src/main/AndroidManifest.xml` so Android release builds can open SSH sockets.
  - Implement all Protocol 22 NDJSON framing (including `1 MiB` outbound and `16 MiB` inbound UTF-8 byte guards, two-phase `events.subscribe` pre-ack/post-ack framing, exact 24 global `Subscription` objects + schema validation), `HerdrRpcError`, `HerdrTransportError` (`isOutcomeUnknown`), `ServerCapabilities`, `PingResult`, `SessionSnapshot`, `WorkspaceInfo`, `WorktreeInfo`, `WorkspaceWorktreeInfo`, `TabInfo`, `PaneInfo`, `AgentInfo`, `PaneLayoutSnapshot`, `PaneReadResult`, `InstalledPluginInfo`, `PluginActionInfo`, `EventEnvelope` (all 26 `EventKind` variants), `SubscriptionEventEnvelope`, `MachineProfile` / `KnownHostPin` / `ConnectionPhase` / `ConnectionIntent` domain models in `app/lib/src/protocol/` and `app/lib/src/models/`.
  - Add golden/schema-backed unit tests verifying serialization/deserialization against fixtures from `docs/protocol/herdr-protocol-22.json`, including `tokens`, `worktree`, unknown fields, unknown `EventKind`, multibyte `1 MiB` outbound limit, `16 MiB` inbound limit, and `MachineProfile` validation (including `.` / `..` rejection).
- **Temporary restrictions**:
  - No live SSH socket I/O or Isolate transport yet (delivered in `SSH-P2`).
  - No persistent secure storage yet (delivered in `SSH-P3`).
  - No design system kit or UI screens yet (delivered in `SSH-P4` and `SSH-P5`).
- **Acceptance**:
  - `cd app && flutter analyze` exits `0` with zero warnings/infos.
  - `cd app && flutter test` passes all unit tests covering request/response correlation, `ping`/`pong` protocol 22 validation, two-phase subscription ack + rejection + streaming, all 26 `EventKind` variants, all 24 global `Subscription` payloads, `1 MiB` / `16 MiB` UTF-8 boundary guards, and `MachineProfile` validation.
  - Merged Android release manifest contains `android.permission.INTERNET`.
  - GitHub Actions CI workflow passes on the PR.
- **Technical notes**:
  - Keep `app/lib/src/protocol/` pure Dart (`dart:convert` only, no Flutter `ui` imports) so it runs identically inside `TransportIsolate` and unit tests.
  - Validate `docs/protocol/herdr-protocol-22.json` required vs nullable fields carefully (`WorkspaceInfo.worktree` nullable, `tokens` defaults `{}`).

### SSH-P2: Tailscale SSH Transport, Socket Bridge & Dart Isolate Pool
- **Scope**:
  - Implement the stdio↔Unix socket remote bridge command builder (safe single-quoted POSIX `sh -c '...' _ "$arg"`, socket discovery across XDG/macOS/custom paths, `.`/`..` rejection, `socat` metacharacter fallback to `python3`, `HERDR_BRIDGE_OK` & `HERDR_BRIDGE_ERROR` stderr parsing).
  - Implement the multiplexed SSH client wrapper (RFC 4252 `"none"` auth, Tailscale `check` URL validation & held-handshake wait, verified TOFU host-key fingerprint callback, keepalive `15s` / 3 misses paused during `awaitingAuthCheck`, bounded per-RPC `exec` channel pool handling `herdr 0.9.0` single-request EOF, long-lived Channel 2 global `events.subscribe` + bounded `256`-event snapshot sync boundary, separate bounded pane-subscription streams, coupled global teardown, non-replayable in-flight mutations).
  - Implement `TransportIsolate` and `TransportPoolController` managing independent per-machine connections, indefinite backoff (`1s..30s`, clamped max `30s`), fatal vs transient error classification, isolated `TestConnection` probes (testing both `ping` and Channel 2 `events.subscribe` with staged TOFU trust), and `AppLifecycleState` suspend/resume handling honoring `ConnectionIntent`.
- **Prototype**:
  - **Before** writing the full `TransportIsolate` actor, run a focused spike/prototype verifying `dartssh2` (pinned version) against both a mock/local SSH server and a real `herdr 0.9.0` socket (and real Tailscale SSH node if available):
    1. Does `SSHClient` perform RFC 4252 `"none"` userauth directly (without `onUserInfoRequest` shadowing `"none"` with `keyboard-interactive`), and expose `onUserauthBanner` for Tailscale `check` URLs?
    2. What exact byte/string format does `dartssh2`'s `onVerifyHostKey(type, fingerprint)` pass, and does decoding/formatting it match the real SSH server's `SHA256:<base64>` host key?
    3. Can one `SSHClient` open multiple sequential/concurrent `execute(...)` RPC channels (`ping` + concurrent calls treating post-response EOF as normal) alongside a long-lived Channel 2 `events.subscribe` stream against `herdr 0.9.0`?
    4. Does keeping the pending `SSHClient` handshake alive across browser handoff work for Tailscale `checkPeriod: "always"`?
  - **Pass criteria**: Automated integration test passes checks 1–3 against a local/mock SSH server + real `herdr 0.9.0` socket (and check 4 is verified against Tailscale SSH or documented with exact `dartssh2` behavior). **Fail fallback**: If upstream `dartssh2` cannot perform `"none"` auth cleanly or blocks `onUserauthBanner` during held check, apply a minimal MIT-compatible patch in `app/packages/dartssh2` (preserving upstream `LICENSE`) or park with a `blocked` stamp if an insoluble platform block is found.
- **Temporary restrictions**:
  - Uses injected in-memory `KnownHostStore` and `MachineProfile` inputs; encrypted on-device persistence is wired in `SSH-P3`.
  - No UI kit or screens yet (delivered in `SSH-P4` and `SSH-P5`).
- **Acceptance**:
  - Automated unit & integration tests pass for: per-RPC `exec` channel pool (normal EOF after 1 response, concurrent RPCs, `ping` != 22 fatal), Channel 2 `subscription_started` gate + snapshot sync ring buffer + overflow flag, separate pane-subscription stream lifecycle & stale token discard, non-replay of in-flight mutations on disconnect/timeout, TOFU first-use/match/mismatch + serialized mutex, Tailscale `check` URL origin validation & log redaction, bridge script escaping (`[,:!]`) & `HERDR_BRIDGE_OK`/`ERROR` parsing (`SOCKET_NOT_FOUND`, `PERMISSION_DENIED`, `CONNECT_FAILED`, `NO_BRIDGE_TOOL`), clamped `30s` backoff, and `AppLifecycleState` pause/resume preserving `userDisconnected` & `awaitingAuthCheck`.
  - `cd app && flutter analyze && flutter test` passes with zero issues.
- **Technical notes**:
  - Never mutate `session.snapshot` automatically inside `SSH-P2`: emit `SessionSyncBoundary` + buffered events so Spec 2 owns the state reducer cleanly.
  - Pass only `SendPort`-compatible primitives/immutable DTOs across `Isolate.spawn`.

### SSH-P3: Secure Local Storage for Machine Profiles & TOFU Known Hosts
- **Scope**:
  - Implement `SecureMachineRepository` and `SecureKnownHostRepository` backed by `flutter_secure_storage` (`^10.0.0`, iOS Keychain `KeychainAccessibility.first_unlock`, Android v10 default AES Keystore cipher) with an injectable `SecureKeyValueStore` interface for unit testing.
  - Implement mutex-serialized atomic read/write, `schemaVersion: 1`, three-way load failure classification (per-record quarantine, whole-blob corruption, transient storage unavailable), pin `version` optimistic concurrency, and conditional host-key cleanup on machine delete (only delete pin when no remaining profile uses the same `host:port`).
  - Wire `TransportPoolController` to `SecureKnownHostRepository` (with live-session disconnect/re-verify on pin replace/forget) and `SecureMachineRepository` (`lastConnectedAt` updates, staged TOFU persistence on form Save).
- **Temporary restrictions**:
  - No UI screens yet (delivered in `SSH-P5`).
- **Acceptance**:
  - `flutter test` passes covering CRUD round-trips, concurrent TOFU trust/replace race conditions, conditional known-host deletion when two profiles share `host:port`, live-session invalidation on pin forget/replace, and all 3 storage error modes (per-record quarantine, corrupt blob, transient unavailable).
  - `flutter analyze` passes cleanly.
  - Android/iOS cold-start persistence verified on real device/emulator (or documented release smoke step in `SSH-P5` when hardware/emulator is gated).
- **Technical notes**:
  - Check `app/android/app/build.gradle(.kts)` `minSdk` compatibility with `flutter_secure_storage: ^10.0.0`.

### SSH-P4: Design System Foundation (Theme Tokens, UI Kit & Anti-Drift Guard)
- **Scope**:
  - Implement `HerdrThemeTokens` (`ThemeExtension<HerdrThemeTokens>` with `copyWith` and `lerp`), `HerdrTheme.dark()`, `HerdrTheme.light()`, `BuildContext.herdrTheme`, and `HerdrTone` in `app/lib/src/design_system/` using `package:material_ui/material_ui.dart` and matching every token (including `dangerFg` and contrast-verified Light `accent`/`accentFg`) in §7.0.
  - Implement all reusable UI kit primitives in `app/lib/src/design_system/`: `HerdrScaffold`, `HerdrAppBar`, `HerdrCard`, `HerdrStatusPill`, `HerdrBanner`, `HerdrMonoBox` (with selectable fingerprint text), `HerdrKeyValueList`, `HerdrPrimaryButton`, `HerdrSecondaryButton`, `HerdrDangerButton`, `HerdrDangerOutlineButton`, `HerdrIconButton`, `HerdrModalDialog`, `HerdrTextField`, `HerdrReadOnlyBadge`, `HerdrSwitch`, and `HerdrCollapsibleSection`.
  - Update `app/lib/main.dart` to apply `HerdrTheme.light()` / `HerdrTheme.dark()` (`ThemeMode.system`) via `package:material_ui/material_ui.dart` (no template `Colors.deepPurple` remaining), and replace the starter counter test in `app/test/widget_test.dart` with a root `MyApp` brightness-switching smoke test verifying `HerdrThemeTokens` registration in Dark and Light modes.
  - Add an automated Dart AST/type-resolution anti-drift test (`package:analyzer`) in `app/test/` scanning all `.dart` files under `app/lib/` outside `app/lib/src/design_system/` (ignoring comments and string literals) to fail if any forbidden color expression (`Color(...)`, `Color.from*`, dot-shorthand `.new`/`.from` typed as `Color`, `Colors.*` except `Colors.transparent`, `HSVColor`, `HSLColor`) or local `ThemeData(...)` instantiation appears.
- **Temporary restrictions**:
  - Feature screens (`Machines`, `Add/Edit Machine`, `TOFU`/`Auth Check` modals, `Diagnostics`) are wired in `SSH-P5`; `app/lib/main.dart` keeps a minimal themed placeholder shell until `SSH-P5`.
- **Acceptance**:
  - Widget tests verify every `app/lib/src/design_system/` primitive in both Dark and Light themes (token colors, WCAG `>= 4.5:1` rendered button pair assertions, `HerdrThemeTokens.lerp`/`copyWith`, `HerdrMonoBox` selectability, and `>= 48x48dp` interactive hit box sizing on all controls including compact buttons, switch, and collapsible header).
  - Anti-drift AST guard test passes on `app/lib/`, passes on harmless comment/string/`Colors.transparent` fixtures, and fails on synthetic fixtures for every banned color form and local `ThemeData(...)`.
  - `cd app && flutter analyze && flutter test` passes cleanly.
- **Technical notes**:
  - Keep `design_system/` free of SSH/transport/storage dependencies so future specs (Spec 2, Spec 3, Spec 4) can import it cleanly.
  - Keep `HerdrStatusPill` generic (`HerdrTone` + label + optional dot) so Spec 2 reuses it directly for agent lifecycle badges (`working`, `blocked`, `done`, `idle`).
  - Use `package:material_ui/material_ui.dart` consistently across `design_system/`, `main.dart`, and widget tests so `ThemeExtension` lookup never splits across library boundaries.

### SSH-P5: Machines, Host Form, TOFU & Diagnostics UI
- **Scope**:
  - Replace the placeholder home in `app/lib/main.dart` with the Machine Management navigation shell using exclusively `app/lib/src/design_system/` primitives, `context.herdrTheme`, and allowed structural widgets (`§7.0`):
    - Machines list (`MACHINES-EMPTY`, `MACHINES-LIST`, `MACHINES-ERROR`, `MACHINES-CORRUPT`, `MACHINES-LOCKED`) with live status pills, per-card actions, `Reconnect All` respecting TOFU/auth-check/mismatch states, and `AppLifecycleState` integration.
    - Add / Edit Machine form (`FORM-NEW`, `FORM-VALIDATION`, `FORM-TEST-OK`, `FORM-TEST-ERROR`, `FORM-EDIT`, `DELETE-CONFIRM`) sharing the full field set (collapsible Advanced `Custom Socket Path`, read-only port `22` / `Tailscale SSH`, `Test Connection` testing both `ping` and Channel 2 `events.subscribe`, staged TOFU trust until Save).
    - TOFU First-Use (`TOFU-FIRST-USE`), TOFU Key Mismatch (`TOFU-MISMATCH` listing affected shared profiles), and Tailscale SSH Check Mode (`AUTH-CHECK`, `AUTH-CHECK-VERIFYING` with `Open in Browser`, `Copy URL`, and verifying state) modals using `url_launcher` and `HerdrModalDialog`.
    - Machine Diagnostics screen (`DIAG-CONNECTED`, `DIAG-ERROR`) with `Ping Now`, `Forget Host Key`, channel/bridge telemetry, and error-specific troubleshooting hints.
  - Expose a clean navigation callback hook for connected machines so Spec 2 plugs in seamlessly.
- **Temporary restrictions**:
  - Selecting a connected machine opens Diagnostics (workspace/tab/pane session tree is added in Spec 2).
- **Acceptance**:
  - Widget tests verify all 17 UI states (`MACHINES-EMPTY`, `MACHINES-LIST`, `MACHINES-ERROR`, `MACHINES-CORRUPT`, `MACHINES-LOCKED`, `FORM-NEW`, `FORM-VALIDATION`, `FORM-TEST-OK`, `FORM-TEST-ERROR`, `FORM-EDIT`, `DELETE-CONFIRM`, `TOFU-FIRST-USE`, `TOFU-MISMATCH`, `AUTH-CHECK`, `AUTH-CHECK-VERIFYING`, `DIAG-CONNECTED`, `DIAG-ERROR`) in both Light and Dark themes, including:
    - Edge-tap hit-box tests (`>= 48x48dp`) on compact buttons, switch, Advanced disclosure, and tappable cards inside screen layouts;
    - Separating all 3 storage modes (only `MACHINES-CORRUPT` exposes reset, gated by confirmation);
    - Holding `AUTH-CHECK-VERIFYING` until both `ping` and `subscription_started` succeed;
    - Editing/probing session & socket path changes and cancelling an unsaved TOFU test without leaving orphan pins.
  - Anti-drift AST static guard test passes with zero forbidden color literals or local `ThemeData(...)` in screens or `main.dart`.
  - `cd app && flutter analyze && flutter test` passes cleanly.
  - **Real-device release verification (non-substitutable)**:
    1. Android release APK merged manifest contains `android.permission.INTERNET`, saved profile & TOFU pin survive full app kill + cold restart readback on Android (and iOS when available), and live Tailscale SSH `ping` (`protocol == 22`) + Channel 2 `subscription_started` succeed (plus `checkPeriod: "always"` test if enabled on tailnet).
    2. Light & Dark UI screenshots captured and inspected separately from the live handshake check.
