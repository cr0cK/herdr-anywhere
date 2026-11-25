---
code: NAV
status: draft
version: v0.2
created: 2026-11-24
builds-on: SSH
tracking: "#17"
owner: cr0cK
---

# herdr-anywhere — NAV specification

`NAV` builds on [`SSH`](SSH.md) (`v0.1`, amended `v0.2` in this PR for the unified `0px` CLI design system) to deliver the multi-machine live Herdr session store (`session.snapshot` + `events.subscribe` reducer), the unified CLI Workspace-grouped **Agent Mega-List** with inline Proposal D accordion terminals (strictly following Herdr desktop workspace ordering with zero mobile sorting/focus overrides), cross-host `!N` blocked attention triage, `WS-DETAIL` inspection sheet, adaptive Portrait (`< 600dp`), Landscape (`>= 600dp && height < 500dp`), and Tablet (`>= 840dp && height >= 500dp`, including dual side-by-side panes matching `SSH`'s `max 2` concurrent targeted streams) layouts, a bounded targeted pane stream + 20-line plain-text preview (`pane.read`), and V2 `PluginExtensionRegistry` + agent-level metadata `tokens` hooks. Once `NAV`'s final plan (`NAV-P4`) lands, tapping a connected host in `/machines` enters the Live Agent Feed (`/feed`), `/feed` becomes the default root route whenever `>= 1` host is configured and unblocked, and `MyApp` enables `bufferUntilSyncComplete: true` (`SSH.md` §3.3).

## 1. Scope, `builds-on: SSH` Continuity & Boundaries

- **Continuity with `SSH`**:
  - Preserves every `SSH` transport, security, storage, and AST anti-drift invariant (`app/lib/src/design_system/`, `TransportIsolate`, TOFU & Tailscale `check`, fail-closed `machines` / `known_hosts` banners, `TransportPoolController` contract).
  - Applies the `v0.2` CLI design-system amendment in `SSH.md` §7 (`0px` geometry, borderless two-tone `KEY value` chips, `Inter` + `JetBrains Mono`, hidden native scrollbars, active Secondary vs. dashed Disabled buttons, uniform single-component heights, and WCAG AA `>= 4.5:1` contrast) across both `NAV` screens and existing `SSH` host screens (`SSH-EMPTY`..`SSH-DIAG-ERR` in `docs/specs/mockups/NAV.html`).
- **Launch routing precedence**:
  - When `MachineShellController` finishes initial store load with `machineLoad.isBlocked == true` or `areAllConnectionsBlockedByKnownHosts == true`, route directly to `/machines` (`SSH` recovery banners).
  - When `machines.isEmpty` and stores are ready, route to `/machines` (`SSH-EMPTY`).
  - Whenever `>= 1` host is configured and neither store is blocked, `/feed` is the default root route (`ALL HOSTS ▾`, with `NAV-HOST-SWITCHER` → **MANAGE HOSTS** opening `/machines`, and `HOSTS` pinned directly in Landscape/Tablet top bars).
- **Explicitly out of scope in `NAV` (vs. Spec 3 `TRM` & future specs)**:
  - **Desktop remote focus control (`workspace.focus`, `tab.focus`, `pane.focus`)**: Excluded entirely per owner decision—mobile/tablet browsing never sends `*.focus` RPCs and shows zero desktop-focus buttons (`DESK`, `FOCUS`, `FOCUS WS`, `FOCUS DESK`).
  - **Mobile agent sorting or drag-reordering UI**: Excluded—agent order strictly follows Herdr desktop workspace -> tab -> pane sequence; no `URGENCY` / sort toggles or `⠿` drag-reorder grips appear anywhere. (Future workspace-level ordering controls belong strictly to a later workspace-management spec.)
  - **Spec 3 (`TRM`) terminal interaction features** (illustrated as clickable preview states in `docs/specs/mockups/NAV.html`—`FEED-EXPANDED`, `TERM-RAW-MODE`, `LAND-FEED-SPLIT`, `LAND-TERM-FULL`, `TAB-MASTER-DETAIL`, `TAB-DUAL-TERM`—so the whole app flow can be inspected together, and plugged into `NAV`'s `PaneTerminalBuilder? paneBodyBuilder` hook in Spec 3):
    - Full ANSI SGR parsing/rendering and **Readable (`READ`) vs Raw (`RAW`)** TUI toggle;
    - Contextual approval quick-reply chips (`[y] Allow`, `[Enter]`, `[n] Deny`, `[1] Yes`, `[2] Abort`), text prompt composer (`> ask ...` / `SEND`), and collapsible **`[KEYS ▸]`** horizontal overlay drawer.
    - When `paneBodyBuilder == null` (`NAV` standalone delivery), expanded Proposal D rows / Landscape & Tablet stage panes render the agent's status header (`.acc-hdr`), worktree/path metadata strip, and a **20-line plain-text recent output preview** (`pane.read`, `source: recent_unwrapped`, `format: text`, `lines: 20`, `strip_ansi: true`) with a manual **Refresh** button inside the shared slot.
  - **Workspace / Git worktree / agent mutations** (`+ NEW AGENT`, `RENAME WS`, `WORKTREES…`, `CLOSE WS`): Rendered exclusively as non-interactive dashed disabled slots (`FUTURE SPEC`) inside `WS-DETAIL` until a future workspace-management spec.
  - **`herdr-greenlight` quota gauges & live PR webhooks** (Spec 4) and **`sshd` Ed25519 keys / custom ports**.

## 2. Multi-Machine Live Session Store & Protocol 22 Sync

### 2.1 Session Sync Handshake (`SessionSyncBoundary`)
- **Isolate-boundary typed decoding (`SSH.md` §3.1)**:
  - `TransportPoolController` adds typed isolate RPC helpers (`fetchSessionSnapshot(machineId)` in `NAV-P1` returning `SessionSnapshot`, and `readPaneOutput(machineId, ...)` in `NAV-P4` returning `PaneReadResult`) so heavy JSON decoding completes inside `TransportIsolate` before crossing the `SendPort` boundary. Malformed payloads raise typed parse errors (`SessionSnapshotParseError` / `PreviewParseError`, mapped from `FormatException`) rather than crashing the stream.
  - All passive NAV read-only RPCs (`session.snapshot` during sync/reconcile/manual Resync, `pane.read`, and `plugin.list`) pass `suppressCoupledRecoveryOnStalledOpen: true`, while `MachineTransportActor` tracks stalled channel-open guards per request/category rather than sharing one global ping blocker—ensuring a transient or stalled NAV channel open never tears down SSH/Channel 2 and never starves Diagnostics `Ping Now`.
- `SessionStoreController` lives on the UI Isolate and **must** be instantiated and attached to `TransportPoolController` streams (`syncBoundaries`, `events`, `paneSubscriptionEvents`, `stateChanges`) inside `MyApp._bootstrap()` **before** `MachineShellController.initialize()` starts any auto-connects (preventing cold-start missed broadcasts on `syncBoundaries`).
- **Save-then-connect sync boundary preservation**:
  - `MachineShellController.saveMachine` / `MachineStorageCoordinator` publishes the committed profile list before dispatching `connectMachine` / `reconnectIfActive`, AND `SessionStoreController` retains the latest unmatched `SessionSyncBoundary(machineId, connectionGeneration)` received while a profile save/reload is in flight, consuming it immediately upon the next `MachineShellController` notification if `(machineId, connected, connectionGeneration)` still holds.
- Every configured machine maintains an independent `MachineSessionState` keyed by `machineId`:
  - `endpointKey`: immutable tuple `(host, port, username, authMode, sessionName, customSocketPath)` captured from the `MachineProfile` that initiated the sync.
  - `syncPhase`: `disconnected | syncing | live | stale | syncError`
  - `connectionGeneration`: `int` (matches `MachineTransportState.connectionGeneration` for the active connection)
  - `freshness`: `live | stale | none` (`none` before first successful sync; `live` only while `phase == connected && syncPhase == live`; `stale` whenever a previously synced snapshot exists and `phase != connected` or `syncPhase == syncing | syncError`)
  - `staleSince`: nullable UTC `DateTime` recorded when `freshness` transitions from `live` to `stale`
  - `syncError`: nullable `Object` (`HerdrRpcError`, `HerdrTransportError`, `SessionSyncOverflowError`, or `SessionSnapshotParseError`)
  - `snapshot`: nullable `SessionGraph` (`workspaces`, `tabs`, `panes`, `layouts`, `agents`, `focusedWorkspaceId`, `focusedTabId`, `focusedPaneId`, `exitedPaneIds`, `serverVersion`)
  - `installedPlugins`: immutable list of `InstalledPluginInfo` (populated asynchronously post-sync per §5)
- **Sync sequence & ownership guards** upon receiving `SessionSyncBoundary(machineId, connectionGeneration, readyForSnapshot: true)`:
  1. Verify profile & transport validity, record `connectionGeneration = boundary.connectionGeneration` immediately on `MachineSessionState` (BEFORE calling `completeSessionSync`, so flushed `EventReceived` frames match `(syncPhase == syncing, connectionGeneration)`), allocate a monotonic `syncAttemptId` for `machineId` (`_activeSyncAttemptId[machineId] = syncAttemptId`), cancel any active live-reconcile attempt, and initialize an empty per-attempt `_pendingFlushEvents` list.
  2. Before starting and after **every** `await` (`fetchSessionSnapshot`, `completeSessionSync`, retry backoff delay), assert sync ownership:
     - `machineId` still exists in `MachineShellController.machines` with an unchanged `endpointKey`,
     - `transportPool.stateFor(machineId).phase == ConnectionPhase.connected`,
     - `transportPool.stateFor(machineId).connectionGeneration == connectionGeneration`, and
     - `_activeSyncAttemptId[machineId] == syncAttemptId`.
     If any check fails, abort immediately, clear `_pendingFlushEvents`, and do not mutate `snapshot` or `syncPhase` (first-sync disconnects transition cleanly per §2.4).
  3. Set `syncPhase = syncing`, `syncError = null`, and if a prior `snapshot` exists, keep it visible with `freshness = stale` (no blank-screen flicker during reconnect; rendered as `FEED-SYNCING`).
  4. Execute `fetchSessionSnapshot(machineId)` (`session.snapshot`, `timeout: Duration(seconds: 10)`, `suppressCoupledRecoveryOnStalledOpen: true`).
     - **Malformed payload (`SessionSnapshotParseError`)**: non-retryable. Transition immediately to `syncPhase = syncError`, discard `_pendingFlushEvents`, keep any prior stale snapshot, and expose **RESYNC** / **DIAG**.
  5. Re-verify ownership (step 2). While `syncPhase == syncing`, `TransportIsolate` flushes `EventReceived(machineId, connectionGeneration, envelope)` frames **before** `SessionSyncCompleted` resolves `completeSessionSync`. Whenever `syncPhase == syncing` for `(machineId, connectionGeneration)`, `SessionStoreController`'s `events` listener appends matching incoming `EventReceived` frames to `_pendingFlushEvents`.
  6. Call `completeSessionSync(machineId, connectionGeneration)` and re-verify ownership (step 2) immediately upon resolution.
  7. **Overflow handling (`overflow == true`)**: `TransportIsolate` already cleared and re-armed the `256`-event ring buffer (`SSH.md` §3.3). Clear `_pendingFlushEvents` and retry from step 4 after `250ms`, up to `3` consecutive overflow attempts (`max 4` total snapshot fetches). If overflow persists on the 4th attempt, transition to `syncPhase = syncError` (`SessionSyncOverflowError`, recoverable via manual **RESYNC**).
  8. **Snapshot RPC error handling**:
     - If `phase != connected` or error is `notConnected` / `disconnectedInFlight`, stop retrying, discard `_pendingFlushEvents`, apply the disconnect transition (`stale` if cached `snapshot != null`, else `disconnected` with `freshness = none`), and wait for the next `SessionSyncBoundary`.
     - If `fetchSessionSnapshot` fails with a retryable `HerdrTransportError` while ownership (step 2) holds, clear `_pendingFlushEvents`, call `resetSessionSyncBuffer(machineId, connectionGeneration)`, and retry at `1s, 2s, 4s` (max `3` retries).
     - After retries exhaust (or immediately on non-retryable `HerdrRpcError` / `HerdrTransportError`), set `syncPhase = syncError` with `syncError` recorded and expose a manual **RESYNC** action (`FEED-SYNC-ERR` when `snapshot == null`, `FEED-STALE` banner when cached snapshot exists).
  9. **Commit & bounded idempotent buffer drain (`overflow == false`)**:
     - Construct the new `SessionGraph` from `SessionSnapshot`, clear `exitedPaneIds`, and drain `_pendingFlushEvents` in order using `applyEvent(..., isBufferReplay: true)`.
     - **Cursorless Protocol 22 conflict rules & narrowed convergence guarantee**: Because Protocol 22 has no shared event sequence cursor across `session.snapshot` and `events.subscribe`, `isBufferReplay: true` enforces:
       - `pane_created` / `pane_updated` / `pane_output_changed` ignore events with `revision < existing.revision` (or `<=` when content-identical);
       - `pane_moved` skips whenever `panes` already contains destination `pane.paneId` with `revision >= event.pane.revision`, or neither `previousPaneId` nor `event.pane.paneId` exists, and never replaces an already-present workspace/tab's live counts/focus with buffered `createdWorkspace` / `createdTab`;
       - `workspace_moved` / `workspace_reordered` apply only when their workspace ID set equals the snapshot's current workspace ID set (likewise `tab_moved` applies only when its tab ID set matches the workspace's current tabs), avoiding stale reorder resurrection across create/close boundaries (exact convergence across two cursorless reorders on an identical ID set resolves on the next live reorder or manual **RESYNC**);
       - `workspace_closed` / `tab_closed` / `pane_closed` are no-ops if already absent; `*_focused` ignores absent IDs.
     - Set `syncPhase = live`, `freshness = live`, `staleSince = null`, clear `_pendingFlushEvents`, and trigger non-blocking post-sync `plugin.list` discovery (§5).
- **Manual Resync**: Available whenever `phase == connected && (syncPhase == syncError || syncPhase == live)`. Calls `resetSessionSyncBuffer(machineId, connectionGeneration)` and runs steps 1–9 without tearing down SSH or Channel 2.

### 2.2 Deterministic Pure Reducer (All 26 `EventKind` Variants + Targeted Pane Events)
- Live `EventReceived(machineId, connectionGeneration, envelope)` frames are ignored unless `machine.connectionGeneration == connectionGeneration`:
  - While `syncPhase == syncing`, append to `_pendingFlushEvents` (§2.1 step 5).
  - While `syncPhase == live` and the single active live reconciliation (§2.3) is in flight, append to `_pendingReconcileEvents` (`_PendingGlobalReconcileEvent`) **and** apply immediately to the visible graph so live UI never stalls.
  - Otherwise apply directly to `SessionGraph`.
- `SessionGraph.applyEvent(EventData data, {bool isBufferReplay = false})` is a pure, deterministic reducer covering all `26` `EventKind` variants in `docs/protocol/herdr-protocol-22.json`:
  - `workspace_created(workspace)`: upsert `workspace` into `workspaces` (preserve desktop list position or sort by `number`, then `workspaceId` if appended).
  - `workspace_updated(workspace)` / `workspace_metadata_updated(workspace)`: replace matching `WorkspaceInfo` by `workspaceId` (or append if absent). On `workspace_updated`, whenever `!isBufferReplay` and `!isReconcileReplay` and either `workspace.agentStatus == AgentStatus.blocked` OR `workspace.agentStatus != previousWorkspace?.agentStatus`, arm the debounced agent-status safeguard (§2.3).
  - `workspace_closed(workspaceId, workspace?)`: remove `workspaceId` from `workspaces`, cascade-remove all `tabs`, `panes`, `layouts`, `agents`, and `exitedPaneIds` matching `workspaceId`, and clear matching `focused*Id` fields.
  - `workspace_renamed(workspaceId, label)`: update `label` on matching `WorkspaceInfo`.
  - `workspace_moved(workspaceId, insertIndex, workspaces)` & `workspace_reordered(workspaceIds, workspaces, beforeWorkspaceId)`: replace `workspaces` with the event's authoritative `workspaces` list (preserving exact desktop workspace order; skipped during `isBufferReplay` / `isReconcileReplay` if ID sets diverge from current `workspaces`).
  - `workspace_focused(workspaceId)`: update `focused` flag on `workspaces`, `focusedWorkspaceId`, `focusedTabId`, and `focusedPaneId` (used strictly for state accuracy and initial focus hints, never overriding the user's open mobile accordion or scope selection).
  - `worktree_created(workspace, worktree)` / `worktree_opened(workspace, worktree, alreadyOpen)`: upsert `workspace` into `workspaces`.
  - `worktree_removed(workspaceId, worktree, forced, workspace?)`: if `workspace != null`, upsert `workspace`; otherwise cascade-remove `workspaceId` identically to `workspace_closed`.
  - `tab_created(tab)`: upsert `tab` into `tabs` and recompute parent `WorkspaceInfo.tabCount` (if parent `WorkspaceInfo` missing and `!isBufferReplay && !isReconcileReplay`, trigger orphan safeguard §2.3).
  - `tab_closed(tabId, workspaceId)`: remove `tabId` from `tabs`, cascade-remove child `panes`, `layouts`, `agents`, and `exitedPaneIds`, recompute `tabCount`/`paneCount`, and update `WorkspaceInfo.activeTabId`.
  - `tab_renamed(tabId, workspaceId, label)`: update `label` on matching `TabInfo`.
  - `tab_moved(tabId, workspaceId, insertIndex, tabs)`: replace all tabs belonging to `workspaceId` with the event's authoritative `tabs` list while preserving other workspaces' tabs (skipped during `isBufferReplay` / `isReconcileReplay` if tab ID sets for `workspaceId` diverge).
  - `tab_focused(tabId, workspaceId)`: update `focused` across `workspaceId` tabs and parent `activeTabId`.
  - `pane_created(pane)`: upsert `pane` into `panes` (subject to `isBufferReplay` / `isReconcileReplay` `revision` guard), remove `pane.paneId` from `exitedPaneIds`, recompute `tabCount`/`paneCount` (trigger §2.3 if parent missing), and upsert `AgentInfo` whenever agent metadata is present.
  - `pane_updated(pane)`: upsert `pane` into `panes` (ignoring if `(isBufferReplay || isReconcileReplay) && existing.revision > pane.revision`), check workspace status reconciliation evidence (§2.3), recompute counts, and synchronize matching `AgentInfo`.
  - `pane_closed(paneId, workspaceId)`: remove `paneId` from `panes`, `agents`, and `exitedPaneIds`, recompute parent counts, and update `focusedPaneId` if matched.
  - `pane_exited(paneId, workspaceId)`: add `paneId` to `exitedPaneIds` while keeping it inspectable until `pane_closed` or snapshot refresh.
  - `pane_focused(paneId, workspaceId)`: update `focusedPaneId` and `focused` flags on panes/agents sharing `tabId`.
  - `pane_moved(...)`: apply replay guard (`skip` if `panes` already contains destination `pane.paneId` with `revision >= event.pane.revision` or neither `previousPaneId` nor `event.pane.paneId` exists; never overwrite existing `workspaces`/`tabs` during replay with nested `createdWorkspace`/`createdTab`). Extract existing `AgentInfo` first, remove `previousPaneId`, upsert `createdWorkspace`/`createdTab`, cascade-remove `closedTabId`/`closedWorkspaceId`, upsert `pane` + re-keyed `AgentInfo` with updated `revision`/`focused`, order destination tab's panes via matching `PaneLayoutSnapshot.panes` geometry when its `paneId` set covers the tab (or arm coalesced §2.3 reconcile when moving into an already-occupied tab without a matching layout), and recompute counts.
  - `pane_output_changed(paneId, workspaceId, revision)`: update `revision` on matching `PaneInfo` and `AgentInfo` whenever `revision > current.revision`.
  - `pane_agent_detected(paneId, workspaceId, agent?, finalStatus?, released?)`: look up `PaneInfo` (trigger §2.3 if missing). When `released == true`: remove `AgentInfo` for `paneId`, assign `PaneInfo.agentStatus = finalStatus ?? AgentStatus.idle` and clear active agent name/session fields, then recompute parent `WorkspaceInfo.agentStatus` aggregate and live `!N` blocked count. Else upsert `AgentInfo` / update `PaneInfo` agent metadata and recompute workspace aggregate.
  - `pane_agent_status_changed(paneId, workspaceId, agentStatus, agent?, displayAgent?, title?, stateLabels)`: assign `agentStatus = data.agentStatus` and apply non-null patches for `agent` / `displayAgent` / `title` + replace `stateLabels` (`{}` clears) on **both** matching `PaneInfo` and `AgentInfo`, then recompute parent `WorkspaceInfo.agentStatus` (`blocked > working > done > idle`) and check workspace status reconciliation evidence (§2.3).
  - `layout_updated(layout)`: upsert `PaneLayoutSnapshot` in `layouts` (re-ordering matching tab's pane order if confirmed aligned with desktop order in `NAV-P1`).
- **Targeted pane subscription updates** (`PaneSubscriptionData`):
  - Pure-Dart ownership check via `PaneStreamOwnership` (`bool isOwnedStream(String machineId, int connectionGeneration, int streamGeneration)` in `app/lib/src/session/`, satisfied by `PaneStreamCoordinator` in `NAV-P4` and injectable in `NAV-P1`). Unowned notifications are ignored.
  - While live reconciliation (§2.3) is in flight on `machineId`, record accepted targeted events in `_pendingReconcileEvents` (`_PendingTargetedReconcileEvent`) alongside global events AND apply immediately to `SessionGraph`.
  - `PaneAgentStatusChangedSubscriptionEvent`: applies exact same writes (`agentStatus`, `agent`, `displayAgent`, `title`, `stateLabels`, workspace aggregate, §2.3 evidence check) as global `pane_agent_status_changed`.
  - `PaneScrollChangedEvent`: updates `PaneInfo.scroll = event.scroll` directly on matching `PaneInfo` (Protocol 22 `PaneScrollChangedEvent` has no global counterpart).

### 2.3 Consistency & Agent-Status Drift Safeguards (Single-Owner Live Reconciliation)
- **Single commit owner per machine**: `SessionStoreController` allows **at most one** active live reconciliation attempt (`_activeReconcileAttemptId[machineId]`) at a time per machine.
  - Starting a reconciliation cancels any queued `1s` orphan or `500ms` workspace-status timers for that machine and verifies `(machineId, endpointKey, phase == connected, connectionGeneration, _activeReconcileAttemptId == id)` before and after `fetchSessionSnapshot` (with `suppressCoupledRecoveryOnStalledOpen: true`).
  - Starting initial sync, manual Resync, disconnect, or `endpointKey` edit immediately invalidates `_activeReconcileAttemptId[machineId]` and clears `_pendingReconcileEvents`.
- **Orphan safeguard**: Missing parent `workspaceId` / `tabId` (or `pane_agent_detected` for missing `paneId`), or unpositioned `pane_moved` into an already-occupied tab, schedules a debounced (`1s` per machine) silent reconciliation.
- **Agent-status aggregation safeguard**: On `workspace_updated` with `agentStatus == blocked` or `workspace.agentStatus != previousWorkspace?.agentStatus`, arm a `500ms` coalesced timer per `(machineId, workspaceId)`.
  - Cancel that `(machineId, workspaceId)` timer **only** when post-arm evidence resolves the discrepancy—either (i) an arriving pane status change (`pane_agent_status_changed` / `pane_updated` modifying a pane's `agentStatus`) makes the recomputed workspace aggregate (`blocked > working > done > idle`) match `workspace.agentStatus`, or (ii) targeted pane streams already cover every pane in that workspace. Unrelated metadata/title edits on pane A never cancel reconciliation for pane B.
- **Race-free merged replay**: When live reconciliation commits, clear `_pendingReconcileEvents`, replace `SessionGraph` cleanly, and replay all captured global AND targeted `_pendingReconcileEvents` (`isReconcileReplay: true`, timers suppressed during replay).

### 2.4 Honest Stale, First-Sync Failure, Endpoint-Edit & Offline Semantics
- Leaving `ConnectionPhase.connected` **with a non-null `snapshot`** transitions `syncPhase = stale`, `freshness = stale`, invalidates active sync/reconcile attempts, preserves `staleSince`, and keeps cached rows visible (`FEED-STALE`, `REFRESH` disabled).
- Leaving `ConnectionPhase.connected` **during first snapshot (`snapshot == null`, `syncPhase == syncing`)** transitions `syncPhase = disconnected`, `freshness = none`, clears `_pendingFlushEvents` / `_activeSyncAttemptId`, and awaits the next `SessionSyncBoundary` on reconnect (rendering explicit status/retry rather than empty live content).
- Deleting a host removes its `MachineSessionState` immediately and routes to `/machines` if `machines.isEmpty`.
- Editing a saved host's `endpointKey` in `FORM-EDIT` evicts its `MachineSessionState` and transitions any open pane on that host to `TERM-PANE-CLOSED`.
- Stale hosts' `blocked` agents are **excluded** from the topbar `!N` live blocked badge count and appear only under the muted **`OFFLINE / STALE`** section inside `NAV-TRIAGE`.

### 2.5 Strictly Local Navigation State & Desktop Ordering
- **Zero mobile reordering/sorting**:
  - Hosts in `ALL HOSTS` mode iterate in `MachineShellController.machines` saved list order. Hosts with `snapshot == null` and `syncPhase == syncing | syncError` render explicit compact inline host-status/recovery rows (**RESYNC** + **DIAG**) so a first-sync failure is never hidden or unreachable from `ALL HOSTS`. Only when zero hosts have workspaces and no active error/sync card applies does `/feed` render `NAV-HOME-EMPTY` (with **RESYNC** and **HOSTS**).
  - Within each host, workspaces appear strictly in `SessionGraph.workspaces` order (kept in sync with Herdr desktop via `workspace_moved` / `workspace_reordered`).
  - Within each workspace, agents appear strictly in `tabsForWorkspace(wsId)` → `panesForTab(tabId)` order (`tab_moved`, `pane_moved` + layout/reconcile).
- **Local navigation state** (never triggers `*.focus` RPCs; internal identities always machine-qualified):
  - `activeHostScope`: `null` (`ALL HOSTS`) or `machineId` (single host). Auto-initializes to `ALL HOSTS` when `machines.length > 1` or the single configured host when `1` host is saved; tapping a connected host on `/machines` or selecting a host in `NAV-HOST-SWITCHER` sets `activeHostScope = machine.id`, clears `scopedWorkspaceKey` whenever it belonged to a different host, and opens `/feed` (`host` query parameter when routed). (Mockup labels such as `/feed#claude-1` or `/feed?ws=1` in `NAV.html` are illustrative; runtime keys always pair `machineId`.)
  - `scopedWorkspaceKey`: `null` (`ALL` workspaces) or `(machineId, workspaceId)` (e.g. `('macbook', '1')`).
  - `agentStatusFilter`: used only inside scoped workspace mode (`FEED-SCOPED-WS` — `AGENTS (n)` / `BLK (n)` / `RUN (n)` / `OK (n)`).
  - `expandedPaneKeys`: ordered list of open accordion agent keys `(machineId, paneId)` in Proposal D (`FEED-EXPANDED` = 1 open, `FEED-MULTI-OPEN` = >= 2 open); in Landscape/Tablet, tracks `focusedDetailPaneKey` and optional secondary `dualRightPaneKey` (both `(machineId, paneId)`, up to `2` open panes on Tablet `TAB-DUAL-TERM`).
- **Survival rules**:
  - When a scoped or expanded pane's workspace/tab closes, fall back gracefully (`FEED-BY-WS` when list has remaining workspaces, else `NAV-HOME-EMPTY`).
  - On `pane_moved`, retarget matching `expandedPaneKeys` / `focusedDetailPaneKey` / `dualRightPaneKey` keys cleanly using `(machineId, pane.paneId)` (keeping the stream healthy on the same `machineId`), and update displayed workspace metadata (`pane.workspaceId`); if `scopedWorkspaceKey` was pinned to `(machineId, previousWorkspaceId)` while the moved pane is actively inspected in detail view, preserve the detail mount and update its workspace chip (`pane.workspaceId`) without leaving a dead filter.
  - On `pane_closed` (or `pane_not_found`) while a pane is expanded/open in detail view, keep the expanded header/card mounted in `TERM-PANE-CLOSED` (`Input disabled.`, warning banner *"PANE CLOSED ON HOST"*, **FOLD & RETURN TO LIST** button) rather than snapping away mid-read.

## 3. Metadata, Vocabulary & Visual Encoding Rules

- **Strict UI Vocabulary**:
  - Use **`Agents`** everywhere for items inside a workspace (never `"Tabs"`).
  - Use **`Hosts`** everywhere for host selection and `/machines` links (`ALL HOSTS ▾`, `HOSTS`, `MANAGE HOSTS (/machines)`).
  - Keep workspace ribbon chips ultra-compact (`1:api`, `2:mob`, `1:prod` + `dot`).
- **Agent display name precedence** (7-step fallback across joined `PaneInfo` + `AgentInfo`):
  1. `AgentInfo.name` → 2. `PaneInfo.displayAgent` → 3. `PaneInfo.agent` → 4. `PaneInfo.label` → 5. `PaneInfo.terminalTitleStripped` → 6. `PaneInfo.title` → 7. `"Pane ${pane.paneId}"`.
- **Single-source status encoding (no duplicate status badges)**:
  - **Agent rows (`HerdrAgentRow`)**: encode status exclusively via the `3px` left vertical border (`danger` blocked, `warn` working/running, `ok` done/passing, `border` idle/unknown) with **zero** leading `BLK` / `RUN` / `OK` / `IDL` chip on the row itself (the single exception is an explicit `STALE` chip on offline cached rows in `FEED-STALE` / `NAV-TRIAGE`, since stale differs from live idle).
  - **Workspace headers (`HerdrWorkspaceHeader`)**: flat divider (`border-left: 0`, never competing with agent rails) bearing one status `.dot` (`blk` > `run` > `ok` > `idl`) aggregated from its agents.
  - **Expanded terminal headers (`.acc-hdr`)**: show explicit status/mode chip (`BLK`, `RUN`, `RAW`, `CLOSED`) alongside the `3px` left border because opened terminal headers stand alone outside the feed context.
  - **Pane swap bar (`TAB-DUAL-TERM`)**: uses status `.dot` + agent name only (`claude-ui`, `codex-deploy`, `zsh (raw)`) without repeating `RUN` / `BLK` text.
- **Agent-level metadata tokens (`HerdrChip`, `KEY value`)**:
  - Merge `PaneInfo.stateLabels`, `AgentInfo.stateLabels`, `PaneInfo.tokens`, and `AgentInfo.tokens` strictly onto **Agent rows** (and expanded terminal headers) as borderless two-tone `HerdrChip` badges (`CI ok`, `CONFIRM tag`, `PR #42`), never placed on Workspace headers.
  - **Collision precedence & deterministic order**: On matching keys, precedence is **`AgentInfo.tokens` > `PaneInfo.tokens` > `AgentInfo.stateLabels` > `PaneInfo.stateLabels`**; keys are deduplicated, sorted strictly ascending (lexicographically, so `CI` precedes `CONFIRM` and `PR`), and capped at `3` metadata chips per Agent row.
  - Workspace headers render `HOST <shortName>` (when in `ALL HOSTS` mode) and `WT` chip (when `worktree.isLinkedWorktree == true`), plus secondary path line `repoName · branchOrWorktree` (or compact `repoName` when height-constrained).
- **Focused row highlight**:
  - In split Landscape/Tablet layouts (`LAND-FEED-SPLIT`, `TAB-MASTER-DETAIL`), the currently viewed agent row gets `--sel-bg` tinted fill + `2px` right accent bar (`box-shadow: inset -2px 0 0 accent`) — never native button borders or competing left accent stripes.
- **WCAG AA contrast**: All Dark/Light colors (`SSH.md` §7.0 `v0.2` amendment) ensure `>= 4.5:1` contrast across filled CTA buttons, chip keys/values, selected rows, and muted labels.

## 4. Unified CLI Component System & Adaptive Layouts

All layouts map 1:1 to `docs/specs/mockups/NAV.html` (`33` states across Groups 1–4) using strictly `app/lib/src/design_system/` (`SSH.md` §7.0) and AST-verified anti-drift rules.

### 4.1 Single-Component Slot Architecture (`app/lib/src/design_system/` & `app/lib/src/navigation/`)
Every recurring visual bar/row uses a single parameterized component with fixed heights and optional trailing slots (zero ad-hoc padding overrides per screen):
- **`HerdrTopBar`**: Height `38dp` (Portrait/Single-Column/Tablet) / `32dp` (Landscape). Fixed layout across **every** `/feed` state:
  1. Left pinned (`flexShrink: 0`): Host selector trigger (`ALL HOSTS ▾` or active host `<short> ▾` with status dot → `NAV-HOST-SWITCHER`), or contextual left nav button (`‹ LIST`, `☰ RAIL`, `☰ LIST`) in full-pane / dual-pane views.
  2. Center flexible horizontal scroll (`Expanded` + `overflow-x` touch scroll): Workspace ribbon (`ALL`, `1:api`, `2:mob`, `1:prod` in desktop order, active item with `surfaceElevated` + `2px` bottom `accent` bar). At `390dp` Portrait width, only the middle workspace ribbon scrolls while left and right pinned slots remain 100% unclipped.
  3. Right pinned (`flexShrink: 0`): Live attention trigger **`!N`** (`NAV-TRIAGE`, `danger` tint when live `blockedCount > 0`; `!N TRIAGE` on `TAB-MASTER-DETAIL`), plus **`HOSTS`** button (`-> /machines`) rendered **only** when `width >= 600dp` (never on `< 600dp` Portrait states including `FEED-STALE` or expanded accordions, and always present on Landscape/Tablet including `LAND-TERM-FULL` and `TAB-DUAL-TERM`). Split/expand controls (`⤢`, `SPLIT 2`, `1-PANE`) live in pane headers or swap/peek bars, never ad-hoc in the Portrait feed topbar.
- **`HerdrSectionHeader(title, trailing?)`**: Fixed `height: 32dp` (Portrait/Tablet) / `28dp` (Landscape), uppercase `10.5sp` tracked mono label, optional `22dp`-tall trailing chip (`FUTURE SPEC`) or button (`ESC`, `⋮`). Every section header within `WS-DETAIL`, `NAV-TRIAGE`, `NAV-HOST-SWITCHER` shares this exact height (`delta === 0`).
- **`HerdrWorkspaceHeader(workspace, hostChip?, wtChip?, onDetails?)`**: `minHeight: 44dp` (Portrait/Single-Column/Tablet, 2-line with `repoName · branch`, matching `.stage-col > .acc-hdr` `44dp` in Tablet `TAB-MASTER-DETAIL` for a clean horizontal rule) and fixed `32dp` (Landscape 1-line compact, matching `.stage-col > .acc-hdr` `32dp` in `LAND-FEED-SPLIT`), optional `22dp` trailing `⋮` button (`-> WS-DETAIL`).
- **`HerdrAgentRow(status, name, chips, subtitle?, selected, trailing?, onTap)`**: Strict uniform height `50dp` (Portrait/Single-Column/Tablet) / `44dp` (Landscape), `0px` borders except `1px` bottom divider + `3px` left status rail, shared `18dp` top track so agent name (`12.5sp` Inter semibold) and `HerdrChip` baselines align flush, 1-line clipped subtitle (`11.5sp` Inter or `11sp` mono), trailing chevron `▸` (or `JUMP` CTA in `NAV-TRIAGE`).
- **`HerdrBottomSheet` & `HerdrModalDialog`**: `0px` surface, `2px` `accent` top rule (or `3px` `danger`), pinned header (`HerdrSectionHeader`) + scrollable `.cli-scroll` body so lower items never clip at `844×390` Landscape (`WS-DETAIL`).

### 4.2 Single-Column Phone / Portrait Tablet Feed & Proposal D Accordion (`(width < 840dp && height >= 500dp) || width < 600dp`)
- **`FEED-BY-WS` (`/feed`, Happy default)**: Grouped Workspace + Agent mega-list ordered identically to desktop. Tapping a Workspace tab in the topbar scopes to `FEED-SCOPED-WS`; tapping `⋮` on a workspace opens `WS-DETAIL`; tapping any Agent row opens/expands it in Proposal D (`FEED-NAV-PREVIEW` in standalone `NAV`, or `FEED-EXPANDED` in Spec 3 preview). When `width >= 600dp` (e.g. `768×1024` portrait tablet), the `38dp` topbar also includes `HOSTS` (`§4.1`).
- **`FEED-SCOPED-WS` (`/feed?ws=<id>`)**: Shows `telem-bar` (`repoName · worktree summary` + `⋮`), working client-side status filter strip (`AGENTS (n) | BLK (n) | RUN (n) | OK (n)`), and matching Agent rows for the scoped workspace.
- **`WS-DETAIL` (`/feed#ws-1`)**: Bottom sheet over `/feed` with pinned header (`WORKSPACE #N <label> | <host>`, `ESC`) and scrollable body containing: `Repo` / `Checkout` / `Session` `HerdrKeyValueList`, `AGENTS IN #N (k)` uniform rows (1-tap opens that agent's terminal directly), and `WORKSPACE ACTIONS` (`FUTURE SPEC` chip + 2×2 dashed disabled placeholders).
- **Edge, Recovery & Triage Sheets**:
  - `FEED-SYNCING` (`/feed#syncing`): Inline warn banner while `syncPhase == syncing`, retaining any prior stale snapshot underneath (`STALE` / `BLK stale` markers) when reconnecting, or initial hydration state when `snapshot == null`.
  - `FEED-STALE` (`/feed#stale`): Persistent warn banner (*"OFFLINE — STALE SNAPSHOT ... Terminal input disabled."*, **RETRY NOW**, **DIAG**) over cached snapshot (`38dp` topbar without `HOSTS` on `< 600dp`).
  - `FEED-SYNC-ERR` (`/feed#sync-err`) & `NAV-HOME-EMPTY` (`/feed#empty`): Visible recovery states when a host fails initial snapshot (`snapshot == null`, `syncError != null` — exposing **RESYNC NOW** and **DIAG** directly in `ALL HOSTS` / `/feed`) or when live synced hosts currently have `0` workspaces (**RESYNC** + **HOSTS**).
  - `NAV-HOST-SWITCHER` (`/feed#hosts`): `ALL HOSTS (N)` row + per-host connection/block summary rows (tapping a connected host opens `/feed` scoped to that host via `activeHostScope`) + conditional V2 `PluginExtensionRegistry` section (omitted when 0 extensions active; previewed as `V2 PLUGINS` `0 INSTALLED` slot) + footer **MANAGE HOSTS (/machines)**.
  - `NAV-TRIAGE` (`/feed#triage`): Triggered by `!N`; pins live `NEEDS ATTENTION` `blocked` agents across all connected hosts sorted by desktop host/workspace/agent order with 1-tap `JUMP` directly to that agent (no redundant status filter strip), plus `OFFLINE / STALE` footer group when cached blocked agents exist offline.
- **Proposal D Accordion Terminal Views (`/feed#<paneId>`)**:
  - `FEED-NAV-PREVIEW` / `NAV-PANE-PREVIEW-ERROR` *(`NAV` standalone)*: Collapsing/unfolding an Agent row expands a full-screen-height inline pane preview below its `36dp` `.acc-hdr` (`▾`, status chip, `host│ws`, **REFRESH**), showing the metadata subline, `20`-line plain-text output (`pane.read`), and inline recoverable `NAV-PANE-PREVIEW-ERROR` banner on `PreviewParseError`/RPC failure.
  - `FEED-EXPANDED` *(Spec 3 preview)*: `.acc-hdr` (`▾`, `BLK`/`RUN`, name `host│ws`, `READ`, `▲`/`▼`, whole header vertically draggable — **no** `⠿` grip), Spec 3 `paneBodyBuilder` (approval chips + composer), and bottom `peek-bar` (`↓ <dot> next-agent · slide / split ▸`).
  - `FEED-MULTI-OPEN`: Continuous mega-scroll supporting >= 2 simultaneously expanded Agent accordions separated by `scroll-hint` (`── scroll feed to switch open agents ──`) and workspace dividers (`WS` header + collapsed peek bars below).
  - `FEED-SLIDE-NEXT`, `TERM-NEXT-BLK`, `TERM-RAW-MODE` *(Spec 3 preview with `[KEYS ▸]` drawer)*, and `TERM-PANE-CLOSED` (`Input disabled.`, warning banner *"PANE CLOSED ON HOST"*, **FOLD & RETURN TO LIST**).

### 4.3 Adaptive Landscape Phone & Tablet Layouts
- **Partitioned break points** (`MediaQuery.sizeOf(context)`, covering 100% of window geometries with zero gaps):
  - **Single-Column Feed + Proposal D** (`(width < 840dp && height >= 500dp) || width < 600dp`): Covers compact portrait phones (`390×780`), small portrait windows, and portrait/half-split tablets (`600..839dp`, e.g., `768×1024`, where `HOSTS` renders on the topbar).
  - **Landscape Split (`width >= 600dp && height < 500dp`, `LAND-FEED-SPLIT`, `LAND-TERM-FULL`)**:
    - `LAND-FEED-SPLIT` (`/feed#land`): Topbar (`32dp`, with `!N` + `HOSTS`) + `250dp` fixed left Agent Mega-List (`32dp` single-line `.ws-hdr`, `44dp` `.agent-row`, active row highlighted with `selBg` + right accent bar) + flexible right stage (`32dp` `.acc-hdr` aligned at `delta === 0` with `#1 api` on the left, containing `⤢` expand toggle once in the pane header—never duplicated in topbar).
    - `LAND-TERM-FULL` (`/feed#land-raw`): Tapping `⤢` collapses the left rail for a 100-column wide terminal viewport (`☰ RAIL` on topbar left restores split rail; `!N` + `HOSTS` stay pinned on topbar right). Shows Spec 3 `[KEYS ▸]` horizontal overlay drawer preview.
  - **Tablet Master-Detail & Dual Terminal (`width >= 840dp && height >= 500dp`, `TAB-MASTER-DETAIL`, `TAB-DUAL-TERM`)**:
    - `TAB-MASTER-DETAIL` (`/feed#tablet`): Topbar (`38dp`, pinned right `!N TRIAGE` + `HOSTS`) + persistent `340dp` left Workspace/Agent Mega-List (`44dp` `.ws-hdr`, `50dp` `.agent-row`) + right active stage (`44dp` `.acc-hdr` aligned at `delta === 0` with `#1 api` on the left, containing `SPLIT 2` toggle once in pane header—never in topbar) + bottom `peek-bar` (`!N · next blocked: ... JUMP →`).
    - `TAB-DUAL-TERM` (`/feed#dual`): Topbar (`☰ LIST` returns to Master-Detail, workspace strip, `STREAMS 2/2` indicator, `!N`, `HOSTS`, `1-PANE`) + 50/50 `.dual-panes` grid (`36dp` independent `.acc-hdr` per pane) rendering 2 concurrent live agent terminals side-by-side (`SSH.md` §3.3 `max 2` streams) + `30dp` bottom `.pane-swap-bar` (`SWAP RIGHT PANE (MAX 2):` with `.dot` + agent name buttons—zero repeated status text).

### 4.4 Targeted Pane Stream Coordinator (`max 2` per machine) & `pane.read` Preview
- **`PaneStreamCoordinator` (honoring `SSH.md` §3.3 `max 2` per machine)**:
  - **Exact Protocol 22 selectors opened per visible pane**: Channel 2 already monitors global `pane.updated` / `pane.closed` / `pane.moved` / `pane.exited`; each targeted pane stream (`paneId`) subscribes using exact schema selectors `pane.agent_status_changed(paneId)`, `pane.scroll_changed(paneId)`, and (when predicate monitoring is active) `pane.output_matched(paneId, ...)` — because Protocol 22 has no global or targeted `pane.output_changed` selector.
  - **Reservation vs readiness state machine**: Distinguishes **`pendingAck`** (reserved against `maxPaneStreams = 2`, waiting up to `10s` for server `subscription_started`) vs **`active`** (`started`). Closing/replacing checks eligibility before dropping superseded handles, frees rejected/timed-out slots immediately without interrupting Channel 2 (`STREAM_DEGRADED` soft badge on failure while `pane.read` stays usable), and cancels cleanly if superseded before `subscription_started`.
  - **Single-pane (`FEED-EXPANDED`, `LAND-FEED-SPLIT`, `TAB-MASTER-DETAIL`)**: Holds `1` live stream on the active expanded/selected pane, using `replacesGeneration` on same-machine transitions and explicit `closePaneSubscription` on cross-machine jumps.
  - **Dual-pane Tablet (`TAB-DUAL-TERM`)**: Holds both left and right pane streams concurrently (`<= 2` when both live on the same machine, or `1 + 1` across distinct hosts); swapping the right pane replaces only `rightPaneStream` via `replacesGeneration` without interrupting the left pane.
  - **Multi-open Accordion (`FEED-MULTI-OPEN`)**: Users may leave `>= 2` accordions expanded in the vertical scroll; `PaneStreamCoordinator` allocates live streams (`openPaneSubscription`) strictly to the **at most `2` most-visible open accordions per machine**. When an expanded accordion scrolls off-viewport, its stream slot is yielded (`replacesGeneration` / closed cleanly) and refreshed once via `readPaneOutput` upon scrolling back into view—guaranteeing `SSH`'s `maxStreamsExceeded` is never triggered.
  - **Lifecycle & post-sync resume**: Closes all active targeted pane streams on route dispose, navigation away from `/feed`, disconnect, or `AppLifecycleState.paused`/`detached`. On `AppLifecycleState.resumed` or reconnect, waits until `syncPhase == live` for the new `connectionGeneration` and confirms `paneId` still exists in the committed `SessionGraph` before re-opening streams (else mounts `TERM-PANE-CLOSED`).
- **`pane.read` Plain-Text Output Preview (`NAV` standalone default when `paneBodyBuilder == null`)**:
  - Executes `readPaneOutput(machineId, {'pane_id': paneId, 'source': 'recent_unwrapped', 'format': 'text', 'lines': 20, 'strip_ansi': true})` (`PaneReadResult.fromResponseResult` decoded inside `TransportIsolate`, `suppressCoupledRecoveryOnStalledOpen: true`).
  - **Strict visibility & generation ownership**: Each request validates `(readSeq, previewMountToken, machineId, paneId, connectionGeneration)` AND active expanded/visible state upon resolution—folding, backgrounding, or navigating away immediately discards late results even if `connectionGeneration` stayed unchanged.
  - **Refresh triggers (for output-only activity lacking a `pane.output_changed` selector)**: Refreshes on expand/reveal, manual **REFRESH**, `500ms` trailing debounce whenever `PaneInfo.revision` or `pane.scroll_changed` / `pane.agent_status_changed` fires, PLUS a **bounded visibility-gated refresh cadence (`2s`)** active **only** while `paneBodyBuilder == null`, the pane is expanded + visible in the viewport, `appLifecycle == resumed`, and `phase == connected && syncPhase == live` (cancels immediately on fold, scroll-off, pause, or disconnect).
  - **Typed error matrix**: `FormatException` (`PreviewParseError`) shows inline `NAV-PANE-PREVIEW-ERROR` banner with **RETRY** (retaining last cached lines dimmed if available); `HerdrRpcError` `pane_not_found` transitions directly to `TERM-PANE-CLOSED`; transient transport/RPC errors keep last valid output visible with a `STALE · RETRY` inline bar.
- **Spec 3 (`TRM`) Handoff Slot**: Every expanded accordion / stage pane body delegates to an optional `PaneTerminalBuilder? paneBodyBuilder` injected on `MyApp`. When `null` (`NAV` standalone), `NAV` renders the `20`-line plain-text preview + **REFRESH**; when non-null (Spec 3), `TRM` renders ANSI Readable/Raw mode, approval chips, `ask` input, and the collapsible `[KEYS ▸]` overlay drawer directly inside `NAV`'s layout chrome.

## 5. V2 Architectural Hooks (`PluginExtensionRegistry` & Metadata Tokens)

- **Layer split**: `app/lib/src/session/` (pure Dart, zero Flutter widget imports) stores `List<InstalledPluginInfo>` on `MachineSessionState` and issues non-blocking `plugin.list` once per `connectionGeneration` after `CompleteSessionSync`. `app/lib/src/navigation/` defines `PluginExtension` + `PluginExtensionRegistry`.
- Failures on `plugin.list` never affect `syncPhase`, `freshness`, or show user error banners.
- Only host plugins (`enabled == true`) matching a registered `PluginExtension` appear in `NAV-HOST-SWITCHER` (hidden cleanly in V1 when 0 extensions are registered; `0 INSTALLED` slot shown in prototype/docs).

---

## Plans

### NAV-P1: Multi-Machine Session Store, Event Reducer & SessionSyncBoundary Coordinator
- **Scope**:
  - Implement pure-Dart immutable `SessionGraph`, `MachineSessionState`, `SessionFreshness`, `HostAgentGroup`, `PaneStreamOwnership` predicate interface, and `PanePresentation` (name precedence, desktop workspace -> tab -> pane ordering, `AgentInfo.tokens > PaneInfo.tokens > AgentInfo.stateLabels > PaneInfo.stateLabels` ascending-key metadata formatting capped at 3 chips, compact path formatting) in `app/lib/src/session/`.
  - Add typed `fetchSessionSnapshot` on `TransportPoolController` / `MachineTransportActor` (decoding `SessionSnapshot` inside `TransportIsolate`) + per-category `suppressCoupledRecoveryOnStalledOpen: true` isolation (so passive NAV RPCs never trigger coupled SSH/Channel 2 teardown or block `Ping Now`) and publish committed `MachineProfile`s before dispatch in `MachineShellController.saveMachine`.
  - Implement `SessionStoreController` coordinating `syncBoundaries` (including immediate `connectionGeneration` assignment in step 1 + retained save-reload boundary buffer), `completeSessionSync`, `resetSessionSyncBuffer`, `_pendingFlushEvents` / single-owner `_activeReconcileAttemptId` + merged global/targeted `_pendingReconcileEvents`, `syncAttemptId` + `endpointKey` ownership validation across every `await`, `SessionSnapshotParseError`, overflow & snapshot retries, first-sync disconnect (`syncing -> disconnected` when `snapshot == null`), manual **Resync**, orphan & evidence-gated `workspace_updated` `500ms` reconciliation, stale/offline exclusion from live `!N` count, machine delete & `endpointKey`-change eviction, strictly local machine-qualified navigation state (`activeHostScope`, `scopedWorkspaceKey`, `agentStatusFilter`, `expandedPaneKeys`), survival fallbacks (`(machineId, pane.paneId)` retargeting, `TERM-PANE-CLOSED`), and passive `plugin.list` discovery.
  - Implement the complete pure reducer covering all `26` `EventKind` variants (including `agentStatus` + workspace aggregate updates, `finalStatus` on `released == true`, cursorless `isBufferReplay` / `pane_moved` layout-assisted ordering guards) + targeted pane subscription updates (`PaneAgentStatusChangedSubscriptionEvent` + `PaneScrollChangedEvent` -> `PaneInfo.scroll`).
- **Prototype**:
  - **Before** finalizing `NAV-P1`, run a focused automated simulator spike + optional live `HERDR_LIVE_SOCKET_PATH` check verifying: (a) two panes in one workspace with pane A metadata updates and pane B becoming `blocked` (including when workspace aggregate remains `blocked`), (b) `PaneLayoutSnapshot.panes` order correspondence on `pane_moved`, and (c) `SessionSyncBoundary` flush/overflow + save-before-reload race convergence in `flutter test` (results recorded in PR notes). **Pass criteria**: deterministic simulator checks pass; **Fail fallback**: park with `blocked` stamp if `herdr 0.9.0` requires a different reconciliation RPC.
- **Temporary restrictions**:
  - Pure-Dart store only; CLI design system, `SSH` `/machines` CLI reskin, and UI screens land in `NAV-P2`, `NAV-P3`, and `NAV-P4`.
- **Acceptance**:
  - Pure-Dart unit tests verify `SessionSyncBoundary` early generation assignment & buffering/drain, save-before-reload boundary retention, buffered `pane_moved` + newer snapshot non-downgrade, first-sync `syncing -> disconnected` transition, stalled-open RPC leaving SSH/Channel 2 alive, single-owner live reconcile merging global + targeted events, pane-A update not masking pane-B `blocked` `!N`, `released: true` `finalStatus` + `PaneInfo.scroll` writes, all `26` `EventKind` variants, `PaneStreamOwnership` gating, metadata token precedence/ascending sort, `(machineId, paneId)` retargeting, and 7-step name fallback.
  - `make check` passes cleanly.
- **Technical notes**:
  - Keep `app/lib/src/session/` strictly pure Dart; ensure `SSH`'s existing `bufferUntilSyncComplete: false` `MachineShellController` tests continue passing.

### NAV-P2: CLI Design System (`0px`, Bundled Fonts, Slot Primitives) & `SSH` Hosts CLI Reskin
- **Scope**:
  - Bundle OFL `Inter` and `JetBrains Mono` `.ttf` weights under `app/assets/fonts/` and declare them in `app/pubspec.yaml` (`flutter.fonts:`) so typography renders deterministically offline without network fetches.
  - Amend `HerdrThemeTokens` in `app/lib/src/design_system/` (`SSH.md` §7.0 `v0.2` amendment: Dark/Light hex palette matching `docs/specs/mockups/NAV.html`, `0px` radii, hidden scrollbars, bundled `Inter` + `JetBrains Mono`, `borderStrong` + `selBg` tokens, WCAG AA `>= 4.5:1` across all buttons & chips).
  - Add/update single-component fixed-height slot primitives in `app/lib/src/design_system/`: `HerdrChip`, `HerdrSectionHeader`, `HerdrWorkspaceHeader`, `HerdrAgentRow`, `HerdrCliRow`, `HerdrTopBar`, `HerdrPeekBar`, `HerdrBottomSheet`, `HerdrSecondaryButton` (`borderStrong`), `HerdrDisabledButton` (dashed transparent), updating `HerdrCard`/`HerdrBanner`/`HerdrModalDialog`/`HerdrTextField`/`HerdrStatusPill` to strict `0px` CLI styling.
  - Reskin existing `SSH` UI screens (`app/lib/src/machines/` — `SSH-EMPTY`, `SSH-MACHINES`, `SSH-FORM` single footer CTA pair, `SSH-FORM-TEST-OK` preserving full fields & staged-pin **Save & Connect** without re-prompting TOFU, `SSH-TOFU-FIRST`, `SSH-TOFU-MISMATCH`, `SSH-AUTH-CHECK`, `SSH-AUTH-VERIFYING`, `SSH-DIAG-OK`, `SSH-DIAG-DISC`, `SSH-DIAG-ERR` removing duplicate topbar `REVIEW KEY` and routing fatal mismatch Retry to key review) and update any matching `SSH-P4`/`SSH-P5` widget tests cleanly (`SSH` UI tests stay green under the `v0.2` CLI amendment).
  - Define Flutter `PluginExtension` / `PluginExtensionRegistry` interface in `app/lib/src/navigation/`.
- **Temporary restrictions**:
  - Does not wire `/feed` as the root route yet (`MyApp` keeps `/machines` until `NAV-P4`).
- **Acceptance**:
  - Widget tests verify bundled offline `Inter` / `JetBrains Mono` resolution, every CLI design-system primitive + all updated `SSH` states in Dark & Light themes: `0px` radii, WCAG `>= 4.5:1` contrast (including `HerdrChip` variants and selected-row background compositing), uniform row/header heights (`delta === 0` header pairs), `>= 48x48dp` targets on form/modal/diagnostics/row buttons with documented dense-chrome compact exceptions (`38dp`/`32dp` topbars & headers, tested for edge taps), dashed `HerdrDisabledButton` vs solid `HerdrSecondaryButton`, single CTA sets, and `Hosts` vocabulary.
  - AST anti-drift guard and `make check` pass cleanly.
- **Technical notes**:
  - Update `SSH-P4`/`SSH-P5` widget test assertions cleanly where `v0.2` amended radii/token hex values, compact bar heights, or duplicate topbar actions while preserving every functional/security/storage assertion and modal return-to-caller behavior.

### NAV-P3: Unified Agent Mega-List, Scoped Workspaces, `WS-DETAIL` & Adaptive Landscape/Tablet Shells
- **Scope**:
  - Implement `/feed` shell (`FeedShellScreen`) and reusable navigation chrome in `app/lib/src/navigation/`:
    - Single-Column Portrait / Portrait-Tablet (`FEED-BY-WS`, `FEED-SCOPED-HOST` via connected-host tap / `NAV-HOST-SWITCHER`, `FEED-SCOPED-WS` interactive `agentStatusFilter` strip, `WS-DETAIL` scrollable sheet with disabled `FUTURE SPEC` workspace actions & direct `▸` row navigation, `FEED-SYNCING` with both hydration and retained-stale variants, `FEED-STALE`, `FEED-SYNC-ERR` first-sync failure recovery, `NAV-HOST-SWITCHER` with V2 `PluginExtensionRegistry` slot, `NAV-TRIAGE` blocked-only cross-host sheet + `OFFLINE / STALE`, `NAV-HOME-EMPTY`).
    - Responsive Landscape (`width >= 600dp && height < 500dp` — `LAND-FEED-SPLIT` `250dp` rail + `32dp` aligned headers, `LAND-TERM-FULL` rail toggle with `HOSTS` kept in topbar) and Tablet (`width >= 840dp && height >= 500dp` — `TAB-MASTER-DETAIL` `340dp` rail + `44dp` aligned headers + next-blocked peek bar, `TAB-DUAL-TERM` 50/50 split + bottom `SWAP RIGHT PANE` bar + `HOSTS` in topbar) scaffolding hosting an injectable pane content slot (`onOpenAgent` / `paneSlotBuilder`).
  - Mount `SSH` §7.3 `showMachineSecurityModal` observer on `/feed` so inline retries (`FEED-STALE`, `FEED-SYNC-ERR`, `NAV-HOST-SWITCHER`) open security modals cleanly and return in-place.
- **Temporary restrictions**:
  - `MyApp` preserves `/machines` as the default root until `NAV-P4` wires `PaneStreamCoordinator`, `readPaneOutput` preview, and cold-start cutover; terminal stage slot uses a placeholder callback until `NAV-P4`.
- **Acceptance**:
  - Widget & responsive layout tests verify all single-column, recovery (`FEED-SYNCING` initial + retained, `FEED-SYNC-ERR`, `NAV-HOME-EMPTY`), triage (`NAV-TRIAGE`), scoped host (`FEED-SCOPED-HOST`), and multi-pane states across Portrait (`390×780`), Portrait-Tablet (`768×1024`), Landscape (`844×390`), and Tablet (`1024×768`) in Dark & Light themes: pinned topbar `ALL HOSTS ▾` + `!2` unclipped at `390px` width, `HOSTS` shown iff `width >= 600dp`, scrollable `WS-DETAIL` at `844×390`, `32px`/`44px` header `delta === 0` alignment, uniform agent row heights (`50px`/`44px`), zero duplicate status chips or desktop-focus controls, exact desktop workspace -> agent ordering, and `NAV-HOST-SWITCHER` V2 plugin slot visibility.
  - AST anti-drift test and `make check` pass cleanly.
- **Technical notes**:
  - Keep layout chrome completely decoupled from Spec 3 terminal widgets so `NAV-P4` wires `PaneStreamCoordinator` + `readPaneOutput` and Spec 3 later plugs in `paneBodyBuilder` cleanly.

### NAV-P4: Proposal D Accordions, `max 2` Targeted Stream Coordinator, `pane.read` Preview & App Root Cutover
- **Scope**:
  - Implement `PaneStreamCoordinator` satisfying `PaneStreamOwnership` (`<= 2` concurrent `openPaneSubscription` streams per machine via `replacesGeneration`, distinguishing `pendingAck` vs `active` slots, exact Protocol 22 selectors `pane.agent_status_changed` + `pane.scroll_changed` + optional `pane.output_matched`, supporting single active pane, Tablet `TAB-DUAL-TERM` side-by-side live streams, `FEED-MULTI-OPEN` viewport sliding window yielding off-screen accordion streams, `STREAM_DEGRADED` soft error recovery without tearing down Channel 2, and post-sync `syncPhase == live` resume verification).
  - Add typed `readPaneOutput` on `TransportPoolController` / `MachineTransportActor` (decoding `PaneReadResult` inside `TransportIsolate` with `suppressCoupledRecoveryOnStalledOpen: true`).
  - Implement Proposal D inline expandable accordion flow inside `/feed` (`FEED-NAV-PREVIEW`, `NAV-PANE-PREVIEW-ERROR`, `FEED-EXPANDED`, `FEED-MULTI-OPEN`, `FEED-SLIDE-NEXT`, `TERM-NEXT-BLK`, `TERM-PANE-CLOSED`) and wire live right/dual panes on Landscape (`LAND-FEED-SPLIT`, `LAND-TERM-FULL`) and Tablet (`TAB-MASTER-DETAIL`, `TAB-DUAL-TERM`).
  - Wire `pane.read` (`source: recent_unwrapped`, `format: text`, `lines: 20`, `strip_ansi: true`) with `(readSeq, previewMountToken, machineId, paneId, connectionGeneration)` ownership check, typed error handling (`NAV-PANE-PREVIEW-ERROR`, `pane_not_found` -> `TERM-PANE-CLOSED`, stale cache retention), `500ms` debounced auto-refresh + `2s` visible-only bounded refresh cadence (`paneBodyBuilder == null` only), manual **REFRESH**, `AppLifecycleState.paused`/`detached` cleanup & resume, and `PaneTerminalBuilder? paneBodyBuilder` Spec 3 extension hook on `MyApp`.
  - Wire `SessionStoreController` inside `MyApp._bootstrap()` **before** `machineController.initialize()` (`bufferUntilSyncComplete: true`), enable launch routing precedence (`/feed` vs `/machines`), and switch `MachinesScreen`'s `onOpenConnectedMachine` to `/feed` scoped to the tapped host (`activeHostScope = machine.id`).
- **Temporary restrictions**:
  - Standalone `NAV` renders plain-text 20-line recent output preview + **REFRESH** inside `paneBodyBuilder == null`; Spec 3 (`TRM`) supplies ANSI Readable/Raw mode, quick-reply approval chips, `ask` composer, and the collapsible `[KEYS ▸]` horizontal overlay drawer via `paneBodyBuilder`.
- **Acceptance**:
  - **Automated PR gate** (required before squash-merge):
    - Widget tests verify end-to-end Proposal D flow (`FEED-NAV-PREVIEW`, `NAV-PANE-PREVIEW-ERROR`, `FEED-EXPANDED`, `FEED-MULTI-OPEN`, `FEED-SLIDE-NEXT`, `TERM-NEXT-BLK`, `TERM-PANE-CLOSED`), Landscape (`LAND-FEED-SPLIT`, `LAND-TERM-FULL`), and Tablet (`TAB-MASTER-DETAIL`, `TAB-DUAL-TERM`) across `390×780`, `768×1024`, `844×390`, `1024×768` in Dark & Light themes: `max 2` stream `pendingAck`/`active` enforcement & `replacesGeneration`, `readPaneOutput` `previewMountToken` ownership discard on fold/nav + `2s` visible-only refresh pause/cancel + typed error recovery, cold-start `MyApp` sync wiring, launch routing precedence, `onOpenConnectedMachine` -> `/feed?host=<id>`, `pane_moved` `(machineId, pane.paneId)` retargeting, `pane_closed` `TERM-PANE-CLOSED` survival, `AppLifecycleState` post-sync stream re-open, and `paneBodyBuilder` Spec 3 hook override.
    - AST anti-drift test, `make check`, and `cd app && flutter build apk --release` pass cleanly.
  - **Owner manual device gate & `v0.2` Release-PR Hold** (required before closing `NAV` as `done` / merging `release-please` `v0.2.0` PR):
    - **Release hold**: Because `.github/workflows/release.yml` opens/updates the `release-please` `v0.2.0` PR immediately upon feature merges to `main`, the owner (`cr0cK`) explicitly holds merging that `release-please` PR until all `NAV-P1..NAV-P4` evidence clears.
    - **Device verification**: Connect to a real `herdr 0.9.0` host over Tailscale SSH on real device/emulator (Portrait, Landscape, and Tablet if available), verify live `session.snapshot` + `events.subscribe` desktop-ordered feed, two-pane multi-agent `blocked` `!N` shift accuracy, output-only changes & sustained streaming inside standalone 20-line Proposal D preview, `!N` blocked jump + recovery states, and attach Dark & Light screenshots + notes to tracking issue `#17` before `/sdp:approve NAV` closeout & `release-please` PR merge.
- **Technical notes**:
  - Coordinate `PaneStreamCoordinator` slots strictly per `(machineId, paneId)` using monotonic generation tokens so rapid cross-host `!N` jumps, Tablet dual-pane swaps, and multi-accordion scrolling never leak or trigger `maxStreamsExceeded`.
