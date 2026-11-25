---
code: SSH
status: done
version: v0.1
amended: [v0.2]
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
  - **Mutating vs. read-only RPC allowlist** (derived from `docs/protocol/herdr-protocol-22.json`):
    - Canonical read-only methods (`isMutating = false`): `ping`, `session.snapshot`, `server.agent_manifests`, `events.subscribe`, `events.wait`, `workspace.list`, `workspace.get`, `worktree.list`, `tab.list`, `tab.get`, `agent.list`, `agent.get`, `agent.read`, `agent.explain`, `agent.wait`, `pane.layout`, `pane.process_info`, `pane.neighbor`, `pane.edges`, `pane.selection.read`, `pane.list`, `pane.current`, `pane.get`, `pane.read`, `pane.graphics.info`, `pane.wait_for_output`, `layout.export`, `integration.list`, `plugin.list`, `plugin.action.list`, `plugin.log.list`.
    - All other or unknown methods default fail-safe to `isMutating = true`.
  - Calling `SendRpc` while `phase != connected` fails immediately with `HerdrTransportError(kind: notConnected, isRetryable: false, isOutcomeUnknown: false)`.
  - Every pending RPC caller settles **exactly once**:
    - Let `dispatched` be `false` while waiting in the 6-slot FIFO queue, and `true` immediately when the call acquires a slot and invokes `execute()` (never relying on `SSHSession.flush()`, which can return while bytes wait behind the SSH channel window).
    - On `timeout` (default `10s`, configurable per call) or on disconnect/suspension/profile edit while pending: removes any queued un-dispatched call from the FIFO so it never acquires a slot, settles with `HerdrTransportError(kind: timeout | disconnectedInFlight, isRetryable: !isMutating, isOutcomeUnknown: isMutating && dispatched)`, discards any late reply, and **never** automatically replays any call with `isOutcomeUnknown == true`.
    - On `error_response`: settles with `HerdrRpcError(code, message)` (confirmed server rejection; `isOutcomeUnknown: false`).
- **Size guards**:
  - Outbound request line length is capped at `1 MiB` (`1,048,576` UTF-8 bytes) before transmission; exceeding this fails locally with `HerdrTransportError(kind: requestTooLarge, isRetryable: false, isOutcomeUnknown: false)` without opening a channel.
  - Inbound line length is capped at `16 MiB` (`16,777,216` bytes) before JSON decoding; exceeding this closes the channel with `frameTooLarge`. On a one-shot RPC channel, `frameTooLarge` fails only that RPC (`isRetryable: false, isOutcomeUnknown: isMutating`) without dropping the SSH session; on Channel 2, `frameTooLarge` triggers coupled teardown into fatal `error(frameTooLarge)` (`isRetryable: false`); on a pane subscription stream, `frameTooLarge` closes only that pane stream (`PaneSubscriptionEvent.error`) leaving Channel 2 healthy.
- **Two-phase framing on Event Subscription channels**:
  - *Pre-acknowledgement phase*: accepts either `success_response` matching the `events.subscribe` request `id` with `result.type == "subscription_started"`, or `error_response` matching `id` (which fails the stream with `HerdrRpcError`). Any frame with mismatched `id` or malformed JSON fails the channel and triggers teardown.
  - *Streaming phase*: after `subscription_started`, parses `#/schemas/event` (`EventEnvelope`: `{"event": "...", "data": {...}}`) and `#/schemas/subscription_event` (`SubscriptionEventEnvelope`: `{"event": "...", "data": {...}}`). Malformed JSON or frames missing `event`/`data` fail the stream: on global Channel 2 this triggers coupled teardown into `reconnecting`, whereas on a targeted pane stream it emits `PaneSubscriptionEvent.error` and closes only that pane stream while leaving Channel 2 healthy.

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
- All SSH TCP sockets, cryptographic key exchange, remote socket bridge stdio framing, reconnect timers, and NDJSON parsing run inside a dedicated background Dart Isolate (`TransportIsolate`).
- **`KnownHostStore` ownership**: Because `flutter_secure_storage` uses Flutter platform channels unavailable inside `Isolate.spawn`, `KnownHostStore` (and its store-level async mutex + `expectedPinVersion` / `expectedFingerprintSha256` optimistic concurrency) lives strictly on the UI Isolate inside `TransportPoolController`. `TransportIsolate` pauses `onVerifyHostKey`, sends `HostKeyPresented(correlationId, handshakeId, hostPortKey, keyType, fingerprintSha256)` over `SendPort`, and awaits `VerifyHostKeyReply(correlationId, handshakeId, ...)` (`allow` vs `challenge`).
- The Flutter UI Isolate communicates with `TransportIsolate` solely through typed command messages (`ConnectMachine`, `DisconnectMachine`, `RetryMachine`, `VerifyHostKeyReply`, `RespondHostKey`, `InvalidateHostKey`, `CancelAuthCheck`, `ResumeAuthCheck`, `SendRpc`, `CompleteSessionSync`, `ResetSessionSyncBuffer`, `OpenPaneSubscription`, `ClosePaneSubscription`, `TestConnection`, `CancelTestConnection`, `SetAppLifecycle`) and receives immutable state/event messages (`ConnectionStateChanged`, `HostKeyPresented`, `HostKeyChallenge`, `AuthCheckRequired`, `EventReceived`, `PaneSubscriptionEvent`, `RpcResponse`, `SessionSyncBoundary`).
- Challenge/response messages (`HostKeyPresented`, `VerifyHostKeyReply`, `HostKeyChallenge`, `RespondHostKey`, `AuthCheckRequired`, `CancelAuthCheck`, `ResumeAuthCheck`) carry both `correlationId` (`machineId` or probe `probeId`) and a monotonic `handshakeId` (connection generation) so delayed replies for cancelled, timed-out, or edited handshakes are strictly ignored and unsaved `TestConnection` probes never mutate saved machine state.
- Heavy `SessionSnapshot` or `PaneReadResult` JSON decoding completes inside `TransportIsolate` before crossing the Isolate boundary so the UI frame budget stays unblocked.

### 3.2 SSH Connection & Tailscale SSH Authentication
- Each active machine maintains at most **one persistent SSH client session** over a single TCP connection to `host:22`. A `15s` connect timeout bounds TCP connect + SSH KEX + non-interactive userauth, and is **paused** whenever entering `awaitingHostKey` or `awaitingAuthCheck`.
- SSH keepalive probes run every `15s` using explicit timed probes (`3` consecutive missed keepalives `~45s` mark the connection dead and trigger reconnect; disabled while paused in `awaitingAuthCheck` so Tailscale's held userauth wait does not time out prematurely).
- Authentication uses RFC 4252 method `"none"` with the profile's `username` (no password, no private key). The client uses unmodified `dartssh2 ^4.1.0` with `onUserInfoRequest: null` so `"none"` is attempted directly without `keyboard-interactive` fallback or a vendored fork.
- **Tailscale SSH `check` mode (`checkPeriod: "once"` and `"always"`)**:
  - When Tailscale SSH ACL policy requires interactive re-authentication, `tailscaled` holds the pending SSH userauth handshake open and sends a Tailscale login URL via `SSH_MSG_USERAUTH_BANNER` (no `keyboard-interactive` fallback is used). Banners containing no `http(s)://` URL are ignored as informational; banners containing a validated `https` Tailscale URL (`login.tailscale.com` or `*.tailscale.com`, no userinfo) immediately enter `awaitingAuthCheck` (and if `"none"` auth subsequently succeeds, proceed through the `5 min` deadline check, Protocol 22 `ping`, and Channel 2 `subscription_started` before entering `connected`).
  - Banners containing `http(s)://` URLs of which none passes validation (`https` with host `login.tailscale.com` or `*.tailscale.com`, no userinfo) are never launched in a browser: the rejection is deferred while authentication is pending, discarded if `"none"` auth succeeds, and emitted as fatal `authDenied` if authentication fails or the connect deadline expires. Full challenge URLs (containing session tokens) are redacted in diagnostic logs (`https://login.tailscale.com/a/[REDACTED]`).
  - While in `awaitingAuthCheck(authUrl)` (`AUTH-CHECK`), record `authCheckStartedAt = DateTime.now().toUtc()` and **retain the pending SSH handshake connection** while the user switches to the external browser so `checkPeriod: "always"` can complete the held handshake seamlessly once approved in the browser.
  - **Precedence on `AppLifecycleState.resumed` (or foreground completion) against the `5 min` check deadline**:
    1. If `SSH_MSG_USERAUTH_SUCCESS` already arrived on the held socket and `now - authCheckStartedAt <= 5 min`, immediately advance through `ping` + Channel 2 → `connected` and auto-dismiss the check modal.
    2. Else if `now - authCheckStartedAt > 5 min` (including when iOS/Android suspended the app past the deadline), close the socket/discard buffered completion and transition to fatal `error(authCheckExpired)` (no silent auto-reconnect loop).
    3. Else if the OS reclaimed/dropped the socket before `5 min`, start a fresh handshake.
  - On `AppLifecycleState.paused`, if a machine is currently in `awaitingAuthCheck`, the transport does **not** proactively tear down that pending auth handshake (only normal active sessions are suspended on pause).
  - Tapping **Cancel** in `AUTH-CHECK` or `AUTH-CHECK-VERIFYING` cancels the entire `handshakeId` (aborting any held handshake **and** any in-flight `ping` / Channel 2 `events.subscribe` for that generation, ignoring late completions) and sets `intent = userDisconnected` (`phase = disconnected`). Tapping **I've Authenticated** (`ResumeAuthCheck`) emits `AUTH-CHECK-VERIFYING` and waits up to `2s` on the held socket (or initiates a fresh handshake if the held socket had closed); if `2s` elapse with the held socket still open and awaiting approval, keep the held socket open and return to `awaitingAuthCheck` with an inline hint (*"Still awaiting Tailscale approval in browser"*).
- If RFC 4252 `"none"` authentication is rejected with `auth_failed` (or remote closes pre-auth without a valid Tailscale check URL), transition to fatal `error(authDenied)` with actionable diagnostics hinting that Tailscale SSH (`tailscale up --ssh`) and tailnet ACL permission are required.

### 3.3 Event Channels & Snapshot Synchronization Boundary
- **Global Event Channel (Channel 2)**: A dedicated long-lived SSH `exec` channel running the remote socket bridge. Immediately after `ping` passes (`protocol == 22`), Channel 2 sends `events.subscribe` with all **24 exact global selector objects** per `#/schemas/request/$defs/Subscription`:
  `workspace.created`, `workspace.updated`, `workspace.metadata_updated`, `workspace.renamed`, `workspace.moved`, `workspace.reordered`, `workspace.closed`, `workspace.focused`, `worktree.created`, `worktree.opened`, `worktree.removed`, `tab.created`, `tab.closed`, `tab.focused`, `tab.renamed`, `tab.moved`, `pane.created`, `pane.closed`, `pane.updated`, `pane.focused`, `pane.moved`, `pane.exited`, `pane.agent_detected`, `layout.updated`.
- Outgoing `events.subscribe` requests are validated against the exact allowed `Subscription` variants before sending.
- Channel 2 must receive `subscription_started` within `10s`; if `subscription_started` times out, tear down and reconnect; if the server replies with `error_response`, fail with fatal `subscriptionRejected`.
- **Targeted Pane Subscription Channels**: Because `pane.agent_status_changed`, `pane.scroll_changed`, and `pane.output_matched` require `pane_id` and Herdr fixes selectors for the lifetime of an `events.subscribe` stream, Spec 2/3 pane-scoped subscriptions open as separate bounded `exec` channels (`max 2` concurrent pane streams per machine) without interrupting Channel 2:
  - `TransportPoolController` allocates `streamGeneration` monotonically and passes an optional `replacesGeneration` to `OpenPaneSubscription`. `TransportIsolate` first closes `replacesGeneration` if it is still open, and then rejects with `HerdrTransportError(kind: maxStreamsExceeded, isRetryable: false)` whenever `activeStreams.length >= 2` (even if `replacesGeneration` had already closed).
  - Each stream enforces a `10s` pre-ack `subscription_started` timeout and emits a sealed `PaneSubscriptionEvent` union (`started | event | error | closed`). Stale pushes from superseded `streamGeneration` tokens are discarded; stream failures leave Channel 2 healthy; SSH disconnect permanently closes all pane streams (never auto-reopening potentially stale `pane_id`s on reconnect).
- **Transport Readiness vs. Session Sync Boundary**:
  - `SSH` separates **transport readiness** (`connected`: SSH authenticated + `ping` `protocol == 22` + Channel 2 `subscription_started`) from **session snapshot readiness** (Spec 2).
  - Connections accept `bufferUntilSyncComplete: bool` (default `true` for Spec 2 consumers; `false` in Spec 1 standalone where no Spec 2 snapshot reducer drains events).
  - When `bufferUntilSyncComplete == true`, `TransportIsolate` buffers incoming global events per `connectionGeneration` in a `256`-event ring buffer and emits `SessionSyncBoundary(connectionGeneration, readyForSnapshot: true, overflow: false)`. Spec 2 runs `session.snapshot`, then calls `CompleteSessionSync(machineId, connectionGeneration)`:
    - If `overflow == false`, it flushes the buffered events in order and switches that generation to live `EventReceived` delivery.
    - If `overflow == true` (>256 events arrived during snapshot), `CompleteSessionSync` does **not** flush partial events or switch to live delivery—it returns `overflow: true` and immediately clears/re-arms the ring buffer for Spec 2's retry `session.snapshot` (with `ResetSessionSyncBuffer(machineId, connectionGeneration)` also available to re-arm explicitly on snapshot retry).
- **Coupled global health**: Except for fatal `frameTooLarge` on Channel 2 (which transitions directly to fatal `error(frameTooLarge)` without retry per §2.1), if global Channel 2 closes or errors unexpectedly while connected, the SSH session and all in-flight RPC/pane channels are torn down together (`reconnecting`) so event state never silently goes stale.

### 3.4 Connection Intent, Lifecycle & Backoff
- **Connection intent vs. transport phase**: Each machine stores `ConnectionIntent` (`auto`, `manualActive`, `userDisconnected`) separately from `ConnectionPhase`:
  - `disconnected`, `connecting`, `awaitingHostKey`, `awaitingAuthCheck`, `connected`, `reconnecting`, `error`.
  - `ConnectionStateChanged` carries an optional `ConnectionSubStage` (`sshHandshake | protocolPing | eventSubscription`) while connecting/verifying, and `error(hostKeyMismatch)` retains the last `HostKeyMismatchDetails` (`keyType`, `fingerprintSha256`, `expectedPinVersion`) until replaced, forgotten, or matched so `Inspect Mismatch` / `Review Key Change` can reopen `TOFU-MISMATCH` without a new handshake.
- **Transient vs. fatal error classification**:
  - *Transient (auto-reconnect)*: TCP timeout/refused/unreachable, DNS failure, SSH EOF/keepalive timeout, Channel 2 unexpected EOF, `HERDR_BRIDGE_ERROR:CONNECT_FAILED` (Herdr server temporarily stopped), `storageUnavailable` (`known_hosts` transiently locked).
  - *Fatal (no auto-retry)*: `hostKeyMismatch`, `hostKeyRejected`, `authDenied`, `authCheckExpired`, `protocolMismatch`, `subscriptionRejected`, `socketNotFound`, `permissionDenied`, `noBridgeTool`, `invalidConfig`, `requestTooLarge`, `frameTooLarge` (on Channel 2), `knownHostStoreCorrupt`.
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
- **Bridge tool selection & half-close handling**:
  1. **Priority #1 (`python3`)**: When `command -v python3 >/dev/null 2>&1`, run `python3 -u -c '...' "$SOCK"` passing `$SOCK` via `sys.argv[1]` directly to `socket.socket(AF_UNIX, SOCK_STREAM).connect(sys.argv[1])` (zero address-escaping edge cases, clean half-close via `selectors`, true post-`connect()` `HERDR_BRIDGE_OK:python3:$SOCK` emission, and exact `PermissionError` -> `PERMISSION_DENIED` / `ConnectionRefusedError` -> `CONNECT_FAILED` stderr markers).
  2. **Fallback #2 (`socat`)**: When `command -v socat >/dev/null 2>&1` and `$SOCK` contains none of `[,:!\\"']`, emit `HERDR_BRIDGE_OK:socat:$SOCK` immediately before `exec socat - "UNIX-CONNECT:$SOCK"`.
  3. **Fallback #3 (`nc -U`)**: When `command -v nc >/dev/null 2>&1` and `nc -h 2>&1 | grep -q -- '-U'`, emit `HERDR_BRIDGE_OK:nc:$SOCK` immediately before `exec nc -U "$SOCK"`.
  4. If none available, write `HERDR_BRIDGE_ERROR:NO_BRIDGE_TOOL` to stderr and exit with code `3`.
- **One-shot RPC stdin lifetime & stderr errors**:
  - On one-shot RPC channels, keep SSH channel stdin open until after reading the response line (or EOF) so `socat` (`-t 0.5`) and BSD/macOS `nc -U` do not terminate early before flushing the response.
  - Failures write `HERDR_BRIDGE_ERROR:<CODE>:<detail>` (`SOCKET_NOT_FOUND`, `NO_BRIDGE_TOOL`, `PERMISSION_DENIED`, `CONNECT_FAILED`).
  - For `socat`/`nc`, if the channel exits non-zero before emitting any stdout JSON frame, discard any pre-`exec` `HERDR_BRIDGE_OK` line and inspect stderr: `Permission denied` -> fatal `PERMISSION_DENIED`; `Connection refused` or any other pre-stdout connect exit -> transient `CONNECT_FAILED`.

## 5. TOFU Host Key Verification

- Known-host pins are keyed by `hostPortKey`: `<lowercase_host>:<port>` for hostnames/IPv4, and `[<canonical_lowercase_ipv6>]:<port>` for IPv6 (e.g., `macbook.tail1234.ts.net:22`, `[fd7a:115c:a1e0::1]:22`).
- Each pin records `{ hostPortKey, keyType, fingerprintSha256, version, trustedAt }`, where `version` is assigned from a **globally monotonic `nextPinRevision` counter** in the `known_hosts` envelope (never resetting to `1` after Forget + re-trust), and `fingerprintSha256` is canonical OpenSSH `"SHA256:" + base64WithoutPadding(sha256)`.
- **Verified `dartssh2` callback contract**: `dartssh2 ^4.1.0` `onVerifyHostKey(String type, Uint8List fingerprint)` supplies UTF-8 `'SHA256:<base64>'` fingerprint bytes (verified in `SSH-P2` Prototype); decode and normalize rather than re-hashing the callback parameter.
- **Serialized pin & trust operations (store-level mutex)**:
  - All reads, writes, trusts, replacements, and deletions on `SecureKnownHostRepository` are serialized through a **single store-level async mutex** (with a cross-store coordinator lock for profile delete + conditional pin cleanup).
  - Trust decisions (`RespondHostKey` and staged `Save` replacements) carry both `expectedPinVersion` (or `null` for first-use) and `expectedFingerprintSha256` (for replacements). On a `PinVersionConflictException(currentPin)` (version or fingerprint mismatch): if `currentPin` exists and matches the presented `(keyType, fingerprintSha256)`, treat trust as idempotently satisfied and resume handshake; otherwise abort the stale handshake and emit a fresh `HostKeyChallenge` carrying the updated `currentPin` and `expectedPinVersion`.
- **First connection** (no pin for `host:port`):
  - Handshake pauses before authentication in `awaitingHostKey(isMismatch: false)` (`TOFU-FIRST-USE`), presenting machine name, `host:port`, `keyType`, and `fingerprintSha256`.
  - If the pre-auth TCP socket drops while latched in `awaitingHostKey` (e.g., `LoginGraceTime` or `AppLifecycleState.paused`), keep `awaitingHostKey` latched; on **Trust & Connect**, persist the pin and automatically initiate a fresh SSH handshake if the original socket closed.
  - **Trust & Connect**: persists the pin (for saved machines; for unsaved **Test Connection** probes, trust is staged in memory and persisted **only** when the user taps **Save** after `FORM-TEST-OK`) and resumes connection.
  - **Cancel**: aborts handshake without saving a pin, sets `intent = userDisconnected`, and transitions to `disconnected` (`hostKeyRejected` recorded in diagnostics).
- **Subsequent connection matching pin** (exact `keyType` and `fingerprintSha256` match): proceeds silently.
- **Key mismatch** (stored pin differs in `keyType` or `fingerprintSha256`):
  - Handshake aborts immediately in `awaitingHostKey(isMismatch: true)` (`TOFU-MISMATCH`), retaining `HostKeyMismatchDetails` and displaying both the previously trusted fingerprint (`trustedAt`) and the new presented fingerprint with an explicit security warning.
  - Default/primary safe action is **Cancel** (retains existing pin, transitions to fatal `error(hostKeyMismatch)`).
  - Explicit destructive action **Replace & Trust New Key**:
    - For saved machines: overwrites the stored pin (`nextPinRevision++`), reconnects the target machine, sends `InvalidateHostKey(hostPortKey, newPin)` to immediately disconnect any other live/connecting sessions sharing `host:port` whose verified key mismatches `newPin` (preserving their `ConnectionIntent` so active siblings auto-reconnect), and retries any sibling in `awaitingHostKey` / `error(hostKeyMismatch)` for that `host:port`.
    - During `Test Connection` probes: stages the replacement in memory (`expectedPinVersion` + `expectedFingerprintSha256` carried until **Save**) so cancelling the form never mutates live sibling sessions; on **Save**, persists replacement and triggers `InvalidateHostKey` (if `PinVersionConflictException` with a different key occurs on Save—including if the pin was forgotten and another key trusted meanwhile—saves profile without overwriting the pin so next connect runs normal TOFU).
    - Whenever other saved profiles share `host:port`, `TOFU-MISMATCH` explicitly lists the affected profile names.
- **Forgetting / deleting pins**:
  - Users can tap **Forget Host Key** from Diagnostics (`DIAG-CONNECTED` / `DIAG-ERROR` — enabled whenever a valid **or** quarantined corrupt pin exists for `host:port`) or Edit Machine (`FORM-EDIT`). Opens `FORGET-KEY-CONFIRM` (`HerdrModalDialog` listing any other saved profiles sharing `host:port`). On confirm: deletes the pin (or removes the quarantined pin entry), disconnects **all** live/connecting/reconnecting sessions sharing `host:port`, sets their `intent = userDisconnected`, and does **not** auto-reconnect.
  - Deleting a machine profile (or changing its `host` in `FORM-EDIT`) deletes the pin for the previous `host:port` **only** if no other saved profile references that same `host:port`.

## 6. Machine Profiles & Secure Local Storage

- **MachineProfile schema (`schemaVersion: 1`)**:
  - `id`: UUID v4 string (immutable primary key).
  - `name`: display label, trimmed, `1..64` characters.
  - `host`: RFC 1123 hostname / short tailnet label, IPv4, or bare IPv6 (strip optional `[...]` brackets on input; reject URL schemes, `/`, `@`, `:port`, whitespace, and control chars), trimmed, non-empty, max `253` chars. IPv4 outside `100.64.0.0/10` or IPv6 outside `fd7a:115c:a1e0::/48` triggers a non-blocking inline warning hint (*"Tailscale SSH requires a Tailscale host reachable over your tailnet"*).
  - `port`: integer `1..65535`, must equal `22` whenever `authMode == tailscaleSsh` (rejected in model validation otherwise).
  - `username`: SSH user, trimmed, `1..64` chars, no whitespace or control characters.
  - `authMode`: enum (`"tailscaleSsh"`).
  - `sessionName`: optional string; when non-empty, must match `^[A-Za-z0-9._-]{1,64}$`, must not equal `.` or `..`, and must contain at least one `[A-Za-z0-9_-]`.
  - `customSocketPath`: optional string; when non-empty, must start with `/` or `~/` and contain no `\r`, `\n`, or NUL (`\x00`).
  - `autoConnect`: boolean, default `true`.
  - `createdAt`: ISO-8601 UTC timestamp.
  - `lastConnectedAt`: nullable ISO-8601 UTC timestamp, updated when transport reaches `connected`.
- **Persistence & envelopes**:
  - Stored via `flutter_secure_storage` (`^10.0.0`, iOS Keychain `KeychainAccessibility.first_unlock`, Android v10 default AES Keystore cipher with `AndroidOptions(resetOnError: false)`).
  - Android backup/transfer exclusion: `app/android/app/src/main/AndroidManifest.xml` sets `android:allowBackup="false"`, `android:fullBackupContent="@xml/backup_rules"`, and `android:dataExtractionRules="@xml/data_extraction_rules"` (explicitly excluding `FlutterSecureStorage` shared prefs from both `<cloud-backup>` and `<device-transfer>` on Android 12+, while keeping the crypto `PlatformException` -> `MACHINES-CORRUPT` fallback if ciphertext is ever unreadable).
  - Top-level JSON envelopes under versioned keys (`herdr_anywhere.v1.machines`, `herdr_anywhere.v1.known_hosts`):
    - Machines: `{"schemaVersion": 1, "machines": [...], "quarantined": [...]}`.
    - Known hosts: `{"schemaVersion": 1, "nextPinRevision": <int>, "pins": [...], "quarantined": [...]}`.
  - All read-modify-write operations on `herdr_anywhere.v1.machines` are serialized through a **store-level async mutex**; raw `quarantined` entries are preserved untouched across normal `save()` / `lastConnectedAt` writes.
  - **Three distinct storage error paths & fail-closed `known_hosts` policy** (never crashing app launch):
    1. *Per-record invalid entries*:
       - On `machines` (`MACHINES-ERROR`): valid records load and display normally; invalid entries are quarantined under `"quarantined"` and surfaced via a dismissible warning banner (no destructive reset).
       - On `known_hosts`: if an invalid pin has a parseable `hostPortKey`, quarantine it, block only that `host:port` with fatal `knownHostStoreCorrupt` (letting other valid hosts connect), surface a per-record `known_hosts` warning banner offering **Clear Corrupt Pin** (confirmation-gated, naming the affected `host:port`) + **Dismiss**, and keep **Forget Host Key** enabled in Diagnostics for that host; if `hostPortKey` is unparseable, classify `known_hosts` as whole-blob corrupt.
    2. *Whole-blob JSON corruption / unsupported `schemaVersion` / `N > 0` records with `0` valid / permanent crypto `PlatformException` (`BadPaddingException`, `AEADBadTagException`, `KeyPermanentlyInvalidatedException`, `InvalidKeyException`)*:
       - On `machines` (`MACHINES-CORRUPT`): blocks writes (`StorageCorruptException`) and disables `+` / `Reconnect All` until confirmed **Reset Corrupted Store** (`resetCorruptedStore()`).
       - On `known_hosts`: **fails closed** (never downgrades to `TOFU-FIRST-USE`) with fatal `knownHostStoreCorrupt`, disabling connections and exposing confirmation-gated **Reset Known Hosts** (`resetCorruptedKnownHosts()`) on `/machines`.
    3. *Transient secure-storage unavailable / locked (`errSecInteractionNotAllowed` / `-25308` / Keystore temporarily locked)*:
       - On `machines` (`MACHINES-LOCKED`): blocks writes/adds and exposes **Retry Read** (never destructive wipe).
       - On `known_hosts`: **fails closed** with retryable `storageUnavailable` and exposes **Retry Read** on `/machines` (never downgrades to `TOFU-FIRST-USE`).

## 7. UI Design System & Screens (Amended in `v0.2`)

All UI uses Flutter's `package:material_ui/material_ui.dart` (`ThemeMode.system` supporting both Light and Dark themes) and mobile/tablet-responsive ergonomics. Per the `v0.2` CLI design-system amendment delivered in `NAV-P2`, `app/lib/src/design_system/` and `app/lib/src/machines/` adopt the unified `0px` CLI chrome below while preserving all `SSH` behavior and anti-drift invariants.

### 7.0 Design System Foundation
- **Single source of truth (`app/lib/src/design_system/`)**:
  - Theme tokens live in a typed `ThemeExtension<HerdrThemeTokens>` (`HerdrTheme.dark()`, `HerdrTheme.light()`, accessed via `Theme.of(context).extension<HerdrThemeTokens>()` / `context.herdrTheme`) built exclusively with `package:material_ui/material_ui.dart`.
  - `HerdrTheme.dark()` and `HerdrTheme.light()` map `ColorScheme` and all Material component/state colors centrally to the Herdr CLI token palette below.
  - **Color tokens** (canonical Dark / Light values synchronized 1:1 with `docs/specs/mockups/NAV.html`; all filled buttons and small chip labels meet WCAG AA `>= 4.5:1` contrast; Dart `Color(0xAARRGGBB)` ↔ CSS `#RRGGBBAA`):
    - `bg`: Dark `0xFF090D12` (`#090d12`) · Light `0xFFF2F4F7` (`#f2f4f7`)
    - `surface`: Dark `0xFF0F151D` (`#0f151d`) · Light `0xFFFFFFFF` (`#ffffff`)
    - `surfaceElevated`: Dark `0xFF161F2B` (`#161f2b`) · Light `0xFFF6F8FA` (`#f6f8fa`)
    - `fg`: Dark `0xFFE6EDF3` (`#e6edf3`) · Light `0xFF111827` (`#111827`)
    - `muted`: Dark `0xFF9FB0C3` (`#9fb0c3`) · Light `0xFF4B5563` (`#4b5563`)
    - `border`: Dark `0xFF243040` (`#243040`) · Light `0xFFCBD5E1` (`#cbd5e1`)
    - `borderStrong`: Dark `0xFF3A4F66` (`#3a4f66`) · Light `0xFF94A3B8` (`#94a3b8`)
    - `accent`: Dark `0xFF14B8A6` (`#14b8a6`) · Light `0xFF115E59` (`#115e59`)
    - `accentFg`: Dark `0xFF042F2E` (`#042f2e`) · Light `0xFFFFFFFF` (`#ffffff`)
    - `accBg`: Dark `0x1C14B8A6` (`#14b8a61c`) · Light `0x160F766E` (`#0f766e16`)
    - `ok`: Dark `0xFF22C55E` (`#22c55e`) · Light `0xFF14532D` (`#14532d`)
    - `okBg`: Dark `0x1C22C55E` (`#22c55e1c`) · Light `0x1816A34A` (`#16a34a18`)
    - `warn`: Dark `0xFFF59E0B` (`#f59e0b`) · Light `0xFF92400E` (`#92400e`)
    - `warnBg`: Dark `0x1CF59E0B` (`#f59e0b1c`) · Light `0x18D97706` (`#d9770618`)
    - `danger`: Dark `0xFFF87171` (`#f87171`) · Light `0xFFC81E1E` (`#c81e1e`)
    - `dangerFg`: Dark `0xFF140505` (`#140505`) · Light `0xFFFFFFFF` (`#ffffff`)
    - `dangerBg`: Dark `0x1FF05252` (`#f052521f`) · Light `0x18DC2626` (`#dc262618`)
    - `neutralBg`: Dark `0x2064748B` (`#64748b20`) · Light `0x1864748B` (`#64748b18`)
    - `selBg`: Dark `0x2014B8A6` (`#14b8a620`) · Light `0x160F766E` (`#0f766e16`)
  - **Shape, scrollbars & typography tokens**:
    - Radii (strict `0px` square CLI corners): `radiusCard = 0`, `radiusBanner = 0`, `radiusControl = 0`, `radiusControlCompact = 0`, `radiusModal = 0`, `radiusPill = 0`.
    - Native scrollbars hidden globally via app `ScrollBehavior` (`scrollbars: false`) while retaining touch/trackpad scroll physics.
    - Spacing scale: `2 / 4 / 6 / 8 / 10 / 12 / 14 / 16` logical px.
    - Typography: `Inter` (regular/medium/semibold/bold) for prose labels/agent names, and `JetBrains Mono` (`fontFamilyFallback: ['SF Mono', 'Menlo', 'Roboto Mono', 'monospace']`, ligatures disabled) for chrome buttons, headers, `HerdrChip`, technical metadata, fingerprints, and terminal output (`monoBody` `11–12sp`, `monoBox` `11.5–12sp`). Bundled OFL `.ttf` assets live under `app/assets/fonts/` and are declared in `app/pubspec.yaml` (`flutter.fonts:`) in `NAV-P2` so rendering is 100% offline-deterministic.
    - Touch targets (`v0.2` refinement): full rows (`50dp` Portrait/Tablet), form inputs, modal buttons, switches, cards, and standalone `HerdrButton` variants keep `>= 48x48dp` interactive hit boxes where vertical space is unconstrained; dense horizontal CLI chrome bars (`HerdrTopBar` `38dp` Portrait/Tablet and `32dp` Landscape, `HerdrSectionHeader` `32dp`/`28dp` trailing `22–24dp` icon/menu triggers, and compact `44dp` Landscape agent rail rows) are an explicit `v0.2` compact-chrome exception with `>= 44dp` horizontal target width and generous hit-test padding along free edges.
- **Reusable UI kit primitives (`app/lib/src/design_system/`)**:
  - Shell & structural CLI chrome: `HerdrScaffold`, `HerdrAppBar`, `HerdrTopBar` (pinned edge actions + horizontally scrollable center strip), `HerdrSectionHeader` (`height: 32dp` Portrait/Tablet, `28dp` Landscape, optional trailing slot), `HerdrCard` (`surface` / `surfaceElevated`, `1px` `border`, `0px` corners), `HerdrCliRow` (uniform-height selectable/clickable row with `3px` left status rail and zero extraneous top/right borders), `HerdrCollapsibleSection`.
  - Status & metadata: `HerdrChip` (borderless two-tone `KEY value` rectangular CLI badge: `9.5sp` uppercase bold semantic `.ck` + `11sp` `fg` `.cv`, subtle tinted `--*-bg`, zero outer border), `HerdrStatusPill` (implemented in `v0.1` and unified in `v0.2` onto the borderless CLI chip style), `HerdrBanner` (`ok | warn | danger`, `0px` corners, colored left/top rule).
  - Data & code: `HerdrMonoBox` (bordered `bg`-tinted container rendering selectable `SelectableText` with `monoBox` style for TOFU fingerprints and Tailscale URLs), `HerdrKeyValueList` (aligned label/value rows separated by `1px` `border`).
  - Controls & dialogs: `HerdrPrimaryButton` (`accent`/`accentFg`), `HerdrSecondaryButton` (`surfaceElevated`, crisp `1px solid borderStrong`, `fg`), `HerdrDisabledButton` (transparent fill, `1px dashed border`, `muted` text—clearly distinct from active Secondary), `HerdrDangerButton` (`danger`/`dangerFg`), `HerdrDangerOutlineButton`, `HerdrIconButton`, `HerdrTextField` (`0px` input boxes), `HerdrReadOnlyBadge`, `HerdrSwitch`, `HerdrModalDialog` (`0px` modal/sheet surface with `3px` colored top rule).
  - Allowed stock Flutter widgets in feature screens: structural layout and standard content primitives (`Column`, `Row`, `ListView`, `SingleChildScrollView`, `Padding`, `SizedBox`, `Spacer`, `Expanded`, `Flexible`, `SafeArea`, `Icon`, `Text`, `Center`, `Align`, `CircularProgressIndicator`) — all styled via `context.herdrTheme` / `Theme.of(context)`. Feature screens MUST NOT instantiate `ThemeData(...)` directly.
- **Anti-drift guard**:
  - Feature screens, `app/lib/main.dart`, and non-design-system files under `app/lib/` MUST NOT construct raw colors (`Color(...)`, `Color.from(...)`, `Color.fromARGB(...)`, `Color.fromRGBO(...)`, dot-shorthand `.new(...)`/`.from(...)` typed as `Color`, `Colors.*` except `Colors.transparent`, `HSVColor`, `HSLColor`) or instantiate `ThemeData(...)`.
  - Enforced by an automated Dart AST/type-resolution static guard test (`package:analyzer`) in `app/test/` scanning all `.dart` code ASTs under `app/lib/` outside `app/lib/src/design_system/` (ignoring comments and string literals, proving absence of raw color constructors/palette constants and local `ThemeData` instantiation).
  - Subsequent specs' HTML mockups (`docs/specs/mockups/*.html`) reuse this exact `:root[data-theme="dark"|"light"]` CSS token set.

### 7.1 Hosts Screen (`/machines`, `SSH-EMPTY`, `SSH-MACHINES`)
- **Vocabulary (`v0.2`)**: In user-facing CLI chrome, `/machines` is labeled **`HOSTS`** (`HOSTS (N)` in `/machines`, `ALL HOSTS ▾` / `HOSTS` in `NAV`).
- **Empty state (`SSH-EMPTY` / `MACHINES-EMPTY`)**: Shown when `0` hosts are configured (`NO HOSTS` chip); explains Tailscale SSH (`tailscale up --ssh`) briefly and offers a single primary `+ ADD TAILSCALE HOST` CTA (`-> FORM-NEW`).
- **List state (`SSH-MACHINES` / `MACHINES-LIST`)**:
  - Compact `0px` CLI rows (`HerdrCliRow`) with `3px` left status rail (`ok`, `warn`, `danger`) displaying: borderless status chip (`LIVE 18ms`, `LIVE` + `BLK 1`, `AUTH`, `ERR`), host name, `username@host:22 │ meta`, and 1-tap right action buttons (`DIAG` | `EDIT`, `VERIFY` | `EDIT`, `KEY` | `DIAG`).
  - **Whole-row tap**: `connected` invokes `onOpenConnectedMachine(machine)` (Diagnostics in `SSH-P5`, Live Feed `/feed` scoped/active on that host once `NAV-P4` lands); `awaitingHostKey` / `awaitingAuthCheck` opens its pending modal; `error` / `reconnecting` / `disconnected` / `connecting` opens Diagnostics.
  - Top bar shows `‹ FEED` (when navigated from `/feed` in `NAV`), `HOSTS (N)`, `RECONNECT`, and `+ ADD` (`-> FORM-NEW`).
- **Storage error banners**:
  - *Per-record warning (`MACHINES-ERROR`)*: Valid hosts remain usable below a dismissible warning banner; exposes **Dismiss** only (never offers destructive reset).
  - *Whole-blob JSON corruption (`MACHINES-CORRUPT` -> `RESET-STORE-CONFIRM`)*: Disables `+ ADD` and `RECONNECT`; renders danger banner with **Reset Corrupted Store**, which opens `RESET-STORE-CONFIRM` (`HerdrModalDialog`) requiring explicit confirmation before wiping `machines` to `EMPTY` (**Cancel** returns to banner).
  - *Transient storage locked / unavailable (`MACHINES-LOCKED`)*: Disables `+ ADD` and `RECONNECT`; exposes **Retry Read** without any destructive wipe option.
  - *`known_hosts` store failures*: Uses the same 3-mode banner pattern on `/machines` (per-record warning with **Clear Corrupt Pin** [confirmed, naming `host:port`] + **Dismiss**; locked with **Retry Read**; whole-blob corrupt with confirmation-gated **Reset Known Hosts** disabling connections until resolved so TOFU never falls back silently).

### 7.2 Add / Edit Host Screen (`/machines/new`, `/machines/:id/edit`, `SSH-FORM`, `SSH-FORM-TEST-OK`)
- **Shared field contract (`FORM-NEW`, `FORM-EDIT`)**:
  - Renders `0px` uppercase monospace labels and dark/light `0px` inputs for: `Display Name` (required), `Tailscale Host` (required), `SSH Username` (required), `Port` (`22` read-only), `Auth Mode` (`Tailscale SSH (Keyless)`), `Herdr Session (Optional)`, `Custom Socket Path (Advanced)`, `AUTO-CONNECT ON LAUNCH` toggle (`ON` chip), and a single footer action pair (**TEST CONNECTION** Secondary button + **SAVE & CONNECT** Primary button — never duplicated in the top bar).
- **Inline validation (`FORM-VALIDATION`)**: Validates all fields per Section 6 rules on **Test Connection** or **Save**; displays field-level error messages without clearing valid fields.
- **Test Connection (`FORM-TEST-OK` / `SSH-FORM-TEST-OK`, `FORM-TEST-ERROR`)**:
  - Runs an isolated end-to-end probe (SSH connect -> TOFU check if needed -> `AUTH-CHECK` if needed -> socket bridge -> `ping` `protocol == 22` -> Channel 2 `events.subscribe` `subscription_started` verification -> close) using the current form values **without** persisting the profile or orphan TOFU pins until **Save**.
  - Renders `FORM-TEST-OK` / `FORM-TEST-ERROR` as a flat inline banner at the top of the form (`TEST OK · herdr 0.9.0 · PROTO 22 · 18ms`) with the full editable field set preserved and a single **SAVE & CONNECT** CTA below: because any first-use/replacement TOFU prompt already occurred during **Test Connection**, saving after `FORM-TEST-OK` commits the staged pin and connects (`FEED-SYNCING` once `NAV` lands) **without** re-prompting `SSH-TOFU-FIRST`, whereas tapping **SAVE & CONNECT** directly without testing prompts `SSH-TOFU-FIRST` on first use. While probing, disable **Save** and **Test Connection**, show **Cancel Test**, and abort cleanly on Back.
  - Staged TOFU trust (first-use or mismatch replacement) persists **only** on **Save** after `FORM-TEST-OK`; changing `host` or ending in `FORM-TEST-ERROR` immediately discards staged trust.
- **Save, Edit & Delete (`FORM-EDIT`, `DELETE-CONFIRM`)**:
  - On `FORM-NEW` **Save**: persists profile (and any staged TOFU pin before connecting), then immediately connects if `autoConnect == true` (otherwise stays `disconnected`).
  - Editing a saved host displays the pinned TOFU host key card with **Forget Host Key** (when a pin exists for `host:port`) and **Delete Host** opening `DELETE-CONFIRM`.
  - On `FORM-EDIT` **Save**: when `host`, `username`, `sessionName`, or `customSocketPath` changes, disconnect and reconnect if `phase` is anything other than `disconnected` with `intent == userDisconnected` (and if `host` changed, delete the old `host:port` pin when no other saved profile shares it).

### 7.3 Security & Auth Modals (`SSH-TOFU-FIRST`, `SSH-TOFU-MISMATCH`, `SSH-AUTH-CHECK`)
- **Focus & dismissal policy**:
  - Parallel/background connects (`autoConnect`, `Reconnect All`) never steal focus—they surface `AUTH` / `ERR` on the host row until tapped. Explicit single-host actions (`Connect`, `Retry`, `Test Connection`) auto-open the modal for that host.
  - All 4 security/auth modals (`TOFU-FIRST-USE`, `TOFU-MISMATCH`, `AUTH-CHECK`, `AUTH-CHECK-VERIFYING`) are **non-dismissible** via barrier tap or system Back (`barrierDismissible: false`, `PopScope(canPop: false)`), and completing/cancelling always returns to the caller screen without forcing navigation to Diagnostics.
- **TOFU First Use (`SSH-TOFU-FIRST` / `TOFU-FIRST-USE`)**: `0px` CLI modal (`3px` `warn` top accent rule, `FIRST USE` chip) showing `host:port`, `keyType`, selectable monospace `SHA256:...` fingerprint, **TRUST & CONNECT** (primary), and **CANCEL** (secondary).
- **TOFU Key Mismatch (`SSH-TOFU-MISMATCH` / `TOFU-MISMATCH`)**: `0px` danger CLI modal (`WARNING` chip) comparing `Previous` vs. `Presented` SHA-256 fingerprints, listing shared profiles on `host:port`, safe primary **CANCEL**, and explicit secondary destructive **REPLACE KEY**.
- **Tailscale SSH Check Mode (`SSH-AUTH-CHECK` / `AUTH-CHECK`, `AUTH-CHECK-VERIFYING`)**:
  - `AUTH-CHECK`: `0px` CLI modal (`ACTION REQ` chip) showing the validated `https://login.tailscale.com/...` URL with **OPEN IN BROWSER** (`url_launcher` external; inline fallback hint on error), **COPY URL** (clipboard + confirmation), **I'VE AUTHENTICATED** (`-> AUTH-CHECK-VERIFYING`), and **CANCEL**.
  - `AUTH-CHECK-VERIFYING`: Non-dismissible verifying state awaiting held SSH handshake + `ping` + Channel 2 `subscription_started`, returning to `AUTH-CHECK` with hint if still pending after `2s` or advancing to `connected` on approval/resume.

### 7.4 Host Diagnostics Screen (`/machines/:id/diagnostics`, `SSH-DIAG-OK`, `SSH-DIAG-ERR`)
- **Reactive across all 7 `ConnectionPhase` states**:
  - **Connected (`SSH-DIAG-OK` / `DIAG-CONNECTED`)**: `CONNECTED` chip + `HerdrKeyValueList` (`Target`, `Status`, `Herdr`, `Channels`, `Bridge`, `Host Key` fingerprint) and action grid: **PING NOW** (inline RTT check without tearing down Channel 2/SSH), **EDIT PROFILE**, **DISCONNECT** (stays in place in `disconnected`), and **FORGET KEY** (opens confirmation modal, stays in place once cleared).
  - **Error / Reconnecting (`SSH-DIAG-ERR` / `DIAG-ERROR`)**: Danger banner (`FATAL: hostKeyMismatch` with `tailscale status` troubleshooting hint, or attempt/retry timer when transient), `HerdrKeyValueList`, and single action grid (**REVIEW KEY CHANGE** once in body—never duplicated in top bar—**EDIT PROFILE**, **RETRY** routing fatal `hostKeyMismatch` directly through key review rather than bypassing trust verification, and **FORGET KEY** whenever a pin exists for `host:port`).
  - **Disconnected / Connecting / Pending**: Neutral/warn status chip, target & pin summary, and in-place action buttons (**CONNECT**, **CANCEL**, **VERIFY HOST KEY**, **TAILSCALE CHECK**, **EDIT PROFILE**).

---

## Plans

### SSH-P1: CI, Android Manifest, Protocol 22 Codec & Core Domain Models
- **Scope**:
  - Add GitHub Actions workflow `.github/workflows/flutter-ci.yml` running `flutter analyze` and `flutter test` in `app/` on `pull_request` (any base branch) and `push` to `main`.
  - Add `<uses-permission android:name="android.permission.INTERNET"/>`, `android:allowBackup="false"`, `android:fullBackupContent="@xml/backup_rules"`, and `android:dataExtractionRules="@xml/data_extraction_rules"` (excluding `FlutterSecureStorage` from both cloud backup and Android 12+ device-to-device transfer) in `app/android/app/src/main/AndroidManifest.xml` + XML rule files.
  - Implement all Protocol 22 NDJSON framing (including `1 MiB` outbound and `16 MiB` inbound UTF-8 byte guards, two-phase `events.subscribe` pre-ack/post-ack framing, exact 24 global `Subscription` objects + schema validation, canonical read-only method allowlist + fail-safe `isMutating`), `HerdrRpcError`, `HerdrTransportError` (`isRetryable`, `isOutcomeUnknown`), `ServerCapabilities`, `PingResult`, `SessionSnapshot`, `WorkspaceInfo`, `WorktreeInfo`, `WorkspaceWorktreeInfo`, `TabInfo`, `PaneInfo`, `AgentInfo`, `PaneLayoutSnapshot`, `PaneReadResult`, `InstalledPluginInfo`, `PluginActionInfo`, `EventEnvelope` (all 26 `EventKind` variants), `SubscriptionEventEnvelope`, and `MachineProfile` / `KnownHostPin` / `ConnectionPhase` / `ConnectionSubStage` / `ConnectionIntent` / `HostKeyMismatchDetails` domain models in `app/lib/src/protocol/` and `app/lib/src/models/`.
  - Add golden/schema-backed unit tests verifying serialization/deserialization against fixtures from `docs/protocol/herdr-protocol-22.json`, including `tokens`, `worktree`, unknown fields, unknown `EventKind`, `1 MiB` / `16 MiB` UTF-8 boundary guards, canonical read-only vs mutating classification across all 102 Protocol 22 methods, and `MachineProfile` / `KnownHostPin.hostPortKey` validation (including `port != 22` rejection for `tailscaleSsh`, `.`/`..` rejection, RFC 1123/IPv4/IPv6 bracket handling, and canonical IPv6 key formatting).
- **Temporary restrictions**:
  - No live SSH socket I/O or Isolate transport yet (delivered in `SSH-P2`).
  - No persistent secure storage yet (delivered in `SSH-P3`).
  - No design system kit or UI screens yet (delivered in `SSH-P4` and `SSH-P5`).
- **Acceptance**:
  - `cd app && flutter analyze` exits `0` with zero warnings/infos.
  - `cd app && flutter test` passes all unit tests covering request/response correlation, `ping`/`pong` protocol 22 validation, two-phase subscription ack + rejection + streaming, all 26 `EventKind` variants, all 24 global `Subscription` payloads, `1 MiB` / `16 MiB` UTF-8 boundary guards, read-only vs mutating allowlist, and `MachineProfile` / `KnownHostPin` validation.
  - Merged Android release manifest contains `android.permission.INTERNET`, `android:allowBackup="false"`, and `android:dataExtractionRules` / `android:fullBackupContent` exclusions.
  - GitHub Actions CI workflow passes on the PR.
- **Technical notes**:
  - Keep `app/lib/src/protocol/` pure Dart (`dart:convert` only, no Flutter `ui` imports) so it runs identically inside `TransportIsolate` and unit tests.
  - Validate `docs/protocol/herdr-protocol-22.json` required vs nullable fields carefully (`WorkspaceInfo.worktree` nullable, `tokens` defaults `{}`).

### SSH-P2: Tailscale SSH Transport, Socket Bridge & Dart Isolate Pool
- **Scope**:
  - Implement the stdio↔Unix socket remote bridge command builder (safe single-quoted POSIX `sh -c '...' _ "$arg"`, socket discovery across XDG/macOS/custom paths, `.`/`..` rejection, `python3` priority #1 -> `socat` (checking `[,:!\\"']`) -> `nc -U`, one-shot stdin open until response, `HERDR_BRIDGE_OK` & `HERDR_BRIDGE_ERROR` stderr parsing).
  - Implement the multiplexed SSH client wrapper (RFC 4252 `"none"` auth, Tailscale `check` URL validation & held-handshake wait with `authCheckStartedAt` 5-min resume precedence, `handshakeId`-scoped `Cancel` aborting `ping`/`events.subscribe`, `ConnectionSubStage`, `HostKeyPresented` UI-Isolate delegation, custom timed keepalive `15s` / 3 misses paused during `awaitingAuthCheck`, bounded 6-slot per-RPC `exec` channel pool handling `herdr 0.9.0` single-request EOF, long-lived Channel 2 global `events.subscribe` + `CompleteSessionSync`/`ResetSessionSyncBuffer` 256-event sync boundary, separate bounded `max 2` pane-subscription streams, coupled global teardown, non-replayable in-flight mutations, `dispatched` slot-acquisition settlement).
  - Implement `TransportIsolate` and `TransportPoolController` (owning UI-side `KnownHostStore` with store-level mutex + `InvalidateHostKey`, indefinite backoff clamped to `30s`, fatal vs transient error classification, `(correlationId, handshakeId)`-keyed `TestConnection` probes verifying `ping` + `events.subscribe` with staged TOFU + `AUTH-CHECK`, and `AppLifecycleState` suspend/resume handling honoring `ConnectionIntent`).
- **Prototype**:
  - **Before** writing the full `TransportIsolate` actor, run a focused spike/prototype verifying `dartssh2: ^4.1.0` against an in-process mock SSH server + mock Unix-socket `herdr 0.9.0` simulator (and opt-in `HERDR_LIVE_SOCKET_PATH` check against real `herdr 0.9.0`):
    1. Confirm `SSHClient` performs RFC 4252 `"none"` userauth directly (noting `dartssh2 4.1.0` puts `keyboard-interactive` ahead of `none` whenever `onUserInfoRequest != null`, and `onUserauthBanner` captures Tailscale `check` URLs).
    2. Confirm `dartssh2 4.1.0` `onVerifyHostKey(type, fingerprint)` passes UTF-8 `'SHA256:<base64>'` bytes and matches the server's OpenSSH SHA-256 fingerprint.
    3. Confirm 1 `SSHClient` opens bounded concurrent `execute(...)` RPC channels (normal EOF after 1 response) alongside a long-lived Channel 2 `events.subscribe` stream against `herdr 0.9.0`.
    4. Confirm held-userauth banner + delayed `SSH_MSG_USERAUTH_SUCCESS` (simulating `checkPeriod: "always"`) works cleanly across browser handoff, and disable built-in `SSHKeepAlive` in favor of custom timed keepalive probes.
  - **Pass criteria**: Default `flutter test` / CI passes checks 1–4 against the in-process mock SSH server + mock `herdr 0.9.0` socket simulator; opt-in `HERDR_LIVE_SOCKET_PATH` integration test passes locally against real `herdr 0.9.0` (results recorded in PR notes). **Fail fallback**: If upstream `dartssh2` cannot handle direct RFC 4252 `"none"` auth + held `SSH_MSG_USERAUTH_BANNER` check prompts cleanly without vendoring, park with a `blocked` stamp.
- **Temporary restrictions**:
  - Uses injected in-memory `KnownHostStore` and `MachineProfile` inputs; encrypted on-device persistence is wired in `SSH-P3`.
  - No UI kit or screens yet (delivered in `SSH-P4` and `SSH-P5`).
- **Acceptance**:
  - Automated unit & integration tests pass for: per-RPC `exec` channel pool (normal EOF after 1 response, concurrent RPCs, `ping` != 22 fatal), Channel 2 `subscription_started` gate + `CompleteSessionSync`/`ResetSessionSyncBuffer` 256-event ring buffer (including `overflow: true` skipping flush/live switch and re-arming) + `bufferUntilSyncComplete: false` standalone mode, pane-subscription `maxStreamsExceeded` (including stale `replacesGeneration` when 2 other streams are active) / `replacesGeneration` / `10s` pre-ack timeout / stale token discard / streaming error isolation / disconnect close, `dispatched` slot-acquisition settlement & non-replay of in-flight mutations, `notConnected` rejection, `(correlationId, handshakeId)` `HostKeyPresented`/`InvalidateHostKey`/latched `awaitingHostKey` reconnect, Tailscale `check` URL origin validation & log redaction & held-socket `AUTH-CHECK` + `5 min` resume precedence + `Cancel` during `ping`/`events.subscribe`, `python3` priority #1 -> `socat` -> `nc -U` bridge + `HERDR_BRIDGE_OK`/`ERROR` parsing, clamped `30s` backoff, and `AppLifecycleState` pause/resume preserving `userDisconnected` & `awaitingAuthCheck`.
  - `cd app && flutter analyze && flutter test` passes with zero issues.
- **Technical notes**:
  - Never mutate `session.snapshot` automatically inside `SSH-P2`: emit `SessionSyncBoundary` + buffered events so Spec 2 owns the state reducer cleanly.
  - Pass only `SendPort`-compatible primitives/immutable DTOs across `Isolate.spawn`; keep `KnownHostStore` strictly on the UI Isolate.

### SSH-P3: Secure Local Storage for Machine Profiles & TOFU Known Hosts
- **Scope**:
  - Implement `SecureMachineRepository` and `SecureKnownHostRepository` backed by `flutter_secure_storage` (`^10.0.0`, iOS Keychain `KeychainAccessibility.first_unlock`, Android v10 default AES Keystore cipher with `AndroidOptions(resetOnError: false)`) with an injectable `SecureKeyValueStore` interface for unit testing.
  - Implement store-level async mutexes (`herdr_anywhere.v1.machines`, `herdr_anywhere.v1.known_hosts`) + cross-store coordinator lock, top-level JSON `schemaVersion: 1` envelopes (`quarantined` array preserved across `save`/`lastConnectedAt`, globally monotonic `nextPinRevision` in `known_hosts`), three-way load failure classification (including `PlatformException` crypto vs lock mapping and fail-closed `known_hosts` with `clearCorruptPin(hostPortKey)` / `resetCorruptedKnownHosts()`), `(expectedPinVersion, expectedFingerprintSha256)` optimistic concurrency (`PinVersionConflictException` idempotent match vs fresh challenge, safe across Forget + re-trust), and conditional host-key cleanup on machine delete / host rename.
  - Wire `TransportPoolController` to `SecureKnownHostRepository` (with `InvalidateHostKey` live-session disconnect/re-verify on pin replace/forget) and `SecureMachineRepository` (`lastConnectedAt` updates, staged TOFU persistence on form Save).
- **Temporary restrictions**:
  - No UI screens yet (delivered in `SSH-P5`).
- **Acceptance**:
  - `flutter test` passes covering CRUD round-trips, `quarantined` preservation across `lastConnectedAt` writes, write guards while `corrupt`/`locked`, concurrent TOFU trust/replace races (`PinVersionConflictException`), conditional known-host deletion on delete & host edit when two profiles share `host:port`, live-session invalidation on pin forget/replace, and all 3 storage error modes (`PlatformException` crypto -> `corrupt`, lock `-25308` -> `locked`, per-record quarantine) on both `machines` and fail-closed `known_hosts`.
  - `flutter analyze` passes cleanly.
- **Technical notes**:
  - Verified baseline: `app/android/app/build.gradle.kts` (`minSdk = flutter.minSdkVersion` = 24) and `app/ios/Runner.xcodeproj/project.pbxproj` (`IPHONEOS_DEPLOYMENT_TARGET = 15.0`) support `flutter_secure_storage: ^10.0.0`.
  - Real-device cold-start persistence readback is gated in `SSH-P5`'s owner device gate.

### SSH-P4: Design System Foundation (Theme Tokens, UI Kit & Anti-Drift Guard)
- **Scope**:
  - Implement `HerdrThemeTokens` (`ThemeExtension<HerdrThemeTokens>` with `copyWith` and `lerp`), `HerdrTheme.dark()`, `HerdrTheme.light()`, `BuildContext.herdrTheme`, and `HerdrTone` in `app/lib/src/design_system/` using `package:material_ui/material_ui.dart` and matching every token (including `dangerFg` and contrast-verified Light `accent`/`accentFg`) in §7.0.
  - Implement all reusable UI kit primitives in `app/lib/src/design_system/`: `HerdrScaffold`, `HerdrAppBar`, `HerdrCard`, `HerdrStatusPill`, `HerdrBanner`, `HerdrMonoBox` (with selectable fingerprint text), `HerdrKeyValueList`, `HerdrPrimaryButton`, `HerdrSecondaryButton`, `HerdrDangerButton`, `HerdrDangerOutlineButton`, `HerdrIconButton`, `HerdrModalDialog`, `HerdrTextField`, `HerdrReadOnlyBadge`, `HerdrSwitch`, and `HerdrCollapsibleSection`.
  - Update `app/lib/main.dart` to apply `HerdrTheme.light()` / `HerdrTheme.dark()` (`ThemeMode.system`) via `package:material_ui/material_ui.dart` (no template `Colors.deepPurple` remaining), and replace the starter counter test in `app/test/widget_test.dart` with a root `MyApp` brightness-switching smoke test verifying `HerdrThemeTokens` registration in Dark and Light modes.
  - Add an automated Dart AST/type-resolution anti-drift test (`package:analyzer`) in `app/test/` scanning all `.dart` files under `app/lib/` outside `app/lib/src/design_system/` (ignoring comments and string literals) to fail if any forbidden color expression (`Color(...)`, `Color.from*`, dot-shorthand `.new`/`.from` typed as `Color`, `Colors.*` except `Colors.transparent`, `HSVColor`, `HSLColor`) or local `ThemeData(...)` instantiation appears.
- **Temporary restrictions**:
  - Feature screens (`Machines`, `Add/Edit Machine`, `TOFU`/`Auth Check` modals, `Diagnostics`) are wired in `SSH-P5`; `app/lib/main.dart` keeps a minimal themed placeholder shell until `SSH-P5`.
- **Acceptance**:
  - Widget tests verify every `app/lib/src/design_system/` primitive in both Dark and Light themes (token colors, WCAG `>= 4.5:1` rendered button pair assertions, `HerdrThemeTokens.lerp`/`copyWith`, `HerdrMonoBox` selectability, and `>= 48x48dp` interactive hit box sizing on all controls including form/modal buttons, switch, and collapsible header — amended in `v0.2` via `NAV-P2` only for explicit dense CLI chrome strips defined in §7.0).
  - Anti-drift AST guard test passes on `app/lib/`, passes on harmless comment/string/`Colors.transparent` fixtures, and fails on synthetic fixtures for every banned color form and local `ThemeData(...)`.
  - `cd app && flutter analyze && flutter test` passes cleanly.
- **Technical notes**:
  - Keep `design_system/` free of SSH/transport/storage dependencies so future specs (Spec 2, Spec 3, Spec 4) can import it cleanly.
  - Keep `HerdrStatusPill` generic (`HerdrTone` + label + optional dot) so Spec 2 reuses it directly for agent lifecycle badges (`working`, `blocked`, `done`, `idle`).
  - Use `package:material_ui/material_ui.dart` consistently across `design_system/`, `main.dart`, and widget tests so `ThemeExtension` lookup never splits across library boundaries.

### SSH-P5: Machines, Host Form, TOFU & Diagnostics UI
- **Scope**:
  - Add `url_launcher` to `app/pubspec.yaml` and `<intent><action android:name="android.intent.action.VIEW"/><data android:scheme="https"/></intent>` inside `<queries>` in `app/android/app/src/main/AndroidManifest.xml`.
  - Replace the placeholder home in `app/lib/main.dart` with the Machine Management navigation shell using exclusively `app/lib/src/design_system/` primitives, `context.herdrTheme`, and allowed structural widgets (`§7.0`):
    - Machines list (`MACHINES-EMPTY`, `MACHINES-LIST`, `MACHINES-ERROR`, `MACHINES-CORRUPT`, `RESET-STORE-CONFIRM`, `MACHINES-LOCKED`, plus `known_hosts` fail-closed banners) with whole-card tap (`>= 48x48dp`), uniform `[Primary Action | Edit]` footer, `Reconnect All` filter, disabled `+` during corrupt/locked storage, and `AppLifecycleState` integration.
    - Add / Edit Machine form (`FORM-NEW`, `FORM-VALIDATION`, `FORM-TEST-OK`, `FORM-TEST-ERROR`, `FORM-EDIT`, `DELETE-CONFIRM`) sharing the full field set, inline top-of-form Test Connection banner + in-flight probe lock/cancel, staged TOFU trust/mismatch replacement until Save, conditional pin cleanup on host edit, and auto-reconnect rules on Save.
    - Non-dismissible TOFU First-Use (`TOFU-FIRST-USE`), TOFU Key Mismatch (`TOFU-MISMATCH` listing affected shared profiles), `FORGET-KEY-CONFIRM`, and Tailscale SSH Check Mode (`AUTH-CHECK`, `AUTH-CHECK-VERIFYING` driven by `ConnectionSubStage`) modals returning cleanly to the caller view.
    - Reactive Machine Diagnostics screen (`DIAG-CONNECTED`, `DIAG-DISCONNECTED`, `DIAG-ERROR`, and `connecting`/`awaiting*` states) with inline `Ping Now` error handling, `Disconnect` staying in place, and confirmation-gated `Forget Host Key` across shared profiles (including quarantined corrupt pins).
  - Expose `onOpenConnectedMachine` navigation callback hook for connected machines so Spec 2 plugs in seamlessly.
- **Temporary restrictions**:
  - Selecting a connected machine opens Diagnostics (workspace/tab/pane session tree is added in Spec 2).
- **Acceptance**:
  - **Automated PR gate** (required before squash-merge):
    - Widget tests verify all 20 UI states (`MACHINES-EMPTY`, `MACHINES-LIST`, `MACHINES-ERROR`, `MACHINES-CORRUPT`, `RESET-STORE-CONFIRM`, `MACHINES-LOCKED`, `FORM-NEW`, `FORM-VALIDATION`, `FORM-TEST-OK`, `FORM-TEST-ERROR`, `FORM-EDIT`, `DELETE-CONFIRM`, `TOFU-FIRST-USE`, `TOFU-MISMATCH`, `FORGET-KEY-CONFIRM`, `AUTH-CHECK`, `AUTH-CHECK-VERIFYING`, `DIAG-CONNECTED`, `DIAG-DISCONNECTED`, `DIAG-ERROR`) plus `known_hosts` fail-closed banners (`Clear Corrupt Pin`, `Reset Known Hosts`, `Retry Read`) in both Light and Dark themes, including edge-tap hit-box tests (`>= 48x48dp` for unconstrained form/modal/diagnostics targets per §7.0), non-dismissible modal barriers, holding `AUTH-CHECK-VERIFYING` until `ping` + `subscription_started` vs `2s` return to `AUTH-CHECK` and `Cancel` aborting in-flight `ping`/`subscription`, staged TOFU cancellation/host-change discard, `Reconnect All` filtering, and reactive Diagnostics states (`Disconnect` staying in `DIAG-DISCONNECTED`).
    - Anti-drift AST static guard test passes with zero forbidden color literals or local `ThemeData(...)` in screens or `main.dart`.
    - `cd app && flutter analyze && flutter test` and `cd app && flutter build apk --release` pass, verifying `android.permission.INTERNET`, `android:allowBackup="false"`, `android:dataExtractionRules` / `android:fullBackupContent`, and `<queries>` HTTPS intent in the merged Android release manifest.
  - **Owner manual device gate** (required before closing `SSH` as `done` / cutting `v0.1`):
    - Full app kill + cold-start readback of a saved profile & TOFU pin on real Android (and iOS if available), live Tailscale SSH `ping` (`protocol == 22`) + Channel 2 `subscription_started` (+ `checkPeriod: "always"` if enabled), and Light & Dark screenshots of the 4 core flows (`MACHINES-LIST`, `FORM-NEW`/`FORM-TEST-OK`, `TOFU-FIRST-USE`/`AUTH-CHECK`, `DIAG-CONNECTED`/`DIAG-ERROR`) attached to the PR or tracking issue `#3`.
- **Technical notes**:
  - Inject fake `TransportPoolController` and in-memory repositories for deterministic widget tests.
  - Ensure `SingleChildScrollView` + `SafeArea` + `>= 48x48dp` minimum tap targets across all screens.
