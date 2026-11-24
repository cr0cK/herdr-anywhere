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

`NAV` builds on [`SSH`](SSH.md) (`v0.1`) to deliver the multi-machine live Herdr session store (`session.snapshot` + `events.subscribe` reducer), desktop-faithful mobile navigation powered by a collapsible horizontal workspace header rail, cross-machine `blocked` attention and agent activity triage, local mobile navigation with explicit **Focus on Desktop** controls, a **Pane Inspector** with an auto-collapsed expandable header and a 20-line plain-text recent output preview (`pane.read`), and V2 `PluginExtensionRegistry` + metadata `tokens` hooks. Once `NAV`'s final plan (`NAV-P4`) lands, it replaces `SSH`'s temporary restriction that opening a connected machine defaults to Diagnostics: tapping a connected machine in `/machines` enters the Live Session Shell (`/session`) focused on that machine (Diagnostics remains directly accessible via the machine card's **Diagnostics** button and the Machine Switcher), and `MyApp` enables `bufferUntilSyncComplete: true` (`SSH.md` §3.3) so `NAV`'s session store owns the `SessionSyncBoundary` handshake.

## 1. Scope, `builds-on: SSH` Continuity & Boundaries

- **Continuity with `SSH`**:
  - Preserves every `SSH` transport, security, storage, and UI invariant: Tailscale SSH keyless auth (`"none"` + Tailscale `check` mode), TOFU verification and key-change mismatch handling, fail-closed `machines` / `known_hosts` storage banners, `TransportIsolate` off-UI-thread networking/JSON decoding, `HerdrThemeTokens` (`app/lib/src/design_system/`) + AST anti-drift guard, and `>= 48x48dp` hit targets on all interactive controls.
  - Preserves `SSH`'s `TransportPoolController` contract (`syncBoundaries`, `completeSessionSync`, `resetSessionSyncBuffer`, `events`, `stateChanges`, `sendRpc`, `openPaneSubscription`).
- **Storage-blocked & empty-store precedence on launch**:
  - When `MachineShellController` finishes initial store load with `machineLoad.isBlocked == true` or `areAllConnectionsBlockedByKnownHosts == true`, the app routes directly to `/machines` so `SSH` recovery banners remain immediately actionable.
  - When `machines.isEmpty` and stores are ready, the app renders `/machines` (`MACHINES-EMPTY`) onboarding.
  - Whenever `>= 1` machine is saved and neither store is blocked, `/session` is the default root route (with `/machines` one tap away via **Manage Machines** in the Machine Switcher).
- **Explicitly out of scope in `NAV`**:
  - Full ANSI SGR stream parsing/rendering, Readable vs Raw viewport toggle, clickable terminal URLs, `ask` prompt composer, quick-reply chips, and terminal accessory key bar (deferred to Spec 3 `TRM`).
  - Workspace, Git worktree, tab, or pane mutations (`workspace.create/rename/close`, `worktree.open/remove`, `tab.create/rename/close`, `pane.split/close/move/zoom`) (deferred to a future workspace-management spec).
  - `herdr-greenlight` PR/CI feed and AI quota gauge views (deferred to Spec 4).
  - 2D graphical split-pane canvas (`PaneLayoutSnapshot` is retained and updated in state on `layout_updated` for downstream specs, not rendered as a split geometry grid in `NAV`).
  - `sshd` Ed25519 key auth or custom SSH ports.

## 2. Multi-Machine Live Session Store & Protocol 22 Sync

### 2.1 Session Sync Handshake (`SessionSyncBoundary`)
- `SessionStoreController` lives on the UI Isolate and **must** be instantiated and attached to `TransportPoolController` streams (`syncBoundaries`, `events`, `paneSubscriptionEvents`, `stateChanges`) inside `MyApp._bootstrap()` **before** `MachineShellController.initialize()` starts any auto-connects (preventing cold-start missed broadcasts on `syncBoundaries`).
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
  1. Allocate a monotonic `syncAttemptId` for `machineId` (`_activeSyncAttemptId[machineId] = syncAttemptId`) and initialize an empty per-attempt `_pendingFlushEvents` list.
  2. Before starting and after **every** `await` (`session.snapshot`, `completeSessionSync`, retry backoff delay), assert sync ownership:
     - `machineId` still exists in `MachineShellController.machines` with an unchanged `endpointKey`,
     - `transportPool.stateFor(machineId).phase == ConnectionPhase.connected`,
     - `transportPool.stateFor(machineId).connectionGeneration == connectionGeneration`, and
     - `_activeSyncAttemptId[machineId] == syncAttemptId`.
     If any check fails, abort immediately, clear `_pendingFlushEvents`, and do not mutate `snapshot` or `syncPhase`.
  3. Set `syncPhase = syncing`, `syncError = null`, and if a prior `snapshot` exists, keep it visible with `freshness = stale` (no blank-screen flicker during reconnect).
  4. Execute `sendRpc(machineId, HerdrRequest(method: 'session.snapshot', params: {}), timeout: Duration(seconds: 10))`. Parse `SessionSnapshot.fromResponseResult(response.result)` inside `try/catch (FormatException)`.
     - **Malformed payload (`FormatException`)**: non-retryable. Transition immediately to `syncPhase = syncError` (`SessionSnapshotParseError`), discard `_pendingFlushEvents`, keep any prior stale snapshot, and expose **Resync** / **Diagnostics**.
  5. Re-verify ownership (step 2). While `syncPhase == syncing`, `TransportIsolate` may flush `EventReceived(machineId, connectionGeneration, envelope)` frames **before** `SessionSyncCompleted` resolves `completeSessionSync` (`MachineTransportActor.completeSessionSync`). Therefore, whenever `syncPhase == syncing` for `(machineId, connectionGeneration)`, `SessionStoreController`'s `events` listener MUST append incoming matching `EventReceived` frames to `_pendingFlushEvents` instead of dropping them.
  6. Call `completeSessionSync(machineId, connectionGeneration)` and re-verify ownership (step 2) immediately upon resolution.
  7. **Overflow handling (`overflow == true`)**: `TransportIsolate` already cleared and re-armed the `256`-event ring buffer (`SSH.md` §3.3). Clear `_pendingFlushEvents` and retry from step 4 after `250ms`, up to `3` consecutive overflow attempts (`max 4` total snapshot fetches). If overflow persists on the 4th attempt, transition to `syncPhase = syncError` (`SessionSyncOverflowError`, recoverable via manual **Resync**).
  8. **Snapshot RPC error handling**:
     - If `phase != connected` or error is `notConnected` / `disconnectedInFlight`, stop retrying and wait for the next `SessionSyncBoundary` on reconnect.
     - If `session.snapshot` fails with a retryable `HerdrTransportError` while ownership (step 2) holds, clear `_pendingFlushEvents`, call `resetSessionSyncBuffer(machineId, connectionGeneration)`, and retry at `1s, 2s, 4s` (max `3` retries).
     - After retries exhaust (or immediately on non-retryable `HerdrRpcError` / `HerdrTransportError`), set `syncPhase = syncError` with `syncError` recorded and expose a manual **Resync** action.
  9. **Commit & idempotent buffer drain (`overflow == false`)**:
     - Construct the new `SessionGraph` from `SessionSnapshot`, clear `exitedPaneIds`, and drain `_pendingFlushEvents` in order using `applyEvent(..., isBufferReplay: true)`.
     - Because Protocol 22 has no shared event sequence cursor across `session.snapshot` and `events.subscribe`, `isBufferReplay: true` enforces idempotent convergence:
       - `pane_created`, `pane_updated`, `pane_output_changed`: ignore if an existing pane with `paneId` has `revision > incoming.revision`.
       - `workspace_closed`, `tab_closed`, `pane_closed`: no-op if the ID is already absent.
       - `workspace_focused`, `tab_focused`, `pane_focused`: ignore if target ID is absent from the snapshot.
     - Set `syncPhase = live`, `freshness = live`, `staleSince = null`, clear `_pendingFlushEvents`, and trigger the non-blocking post-sync `plugin.list` check (§5).
- **Manual Resync**: Available whenever `phase == connected && (syncPhase == syncError || syncPhase == live)`. Calls `resetSessionSyncBuffer(machineId, connectionGeneration)` and runs the sync sequence from step 1 without tearing down SSH or Channel 2.

### 2.2 Deterministic Pure Reducer (All 26 `EventKind` Variants + Targeted Pane Events)
- Live `EventReceived(machineId, connectionGeneration, envelope)` frames are ignored unless `machine.connectionGeneration == connectionGeneration`:
  - While `syncPhase == syncing`, append to `_pendingFlushEvents` (§2.1 step 5).
  - While `syncPhase == live`, if a live reconciliation snapshot RPC (§2.3) is currently in flight, append to `_pendingReconcileEvents` AND apply immediately to the visible graph so live UI never stalls.
  - Otherwise (`syncPhase == live`, no reconciliation in flight), apply directly to `SessionGraph`.
- `SessionGraph.applyEvent(EventData data, {bool isBufferReplay = false})` is a pure, deterministic reducer covering all `26` `EventKind` variants in `docs/protocol/herdr-protocol-22.json`:
  - `workspace_created(workspace)`: upsert `workspace` into `workspaces` (preserve/sort by `number`, then `workspaceId` if newly added).
  - `workspace_updated(workspace)` / `workspace_metadata_updated(workspace)`: replace matching `WorkspaceInfo` by `workspaceId` (or append if absent). On `workspace_updated`, if `workspace.agentStatus == AgentStatus.blocked` OR `workspace.agentStatus != previousWorkspace?.agentStatus`, arm the debounced agent-status safeguard (§2.3).
  - `workspace_closed(workspaceId, workspace?)`: remove `workspaceId` from `workspaces`, cascade-remove all `tabs`, `panes`, `layouts`, `agents`, and `exitedPaneIds` matching `workspaceId`, and clear `focusedWorkspaceId` / `focusedTabId` / `focusedPaneId` if they belonged to `workspaceId`.
  - `workspace_renamed(workspaceId, label)`: update `label` on matching `WorkspaceInfo`.
  - `workspace_moved(workspaceId, insertIndex, workspaces)`: replace `workspaces` with the event's authoritative `workspaces` list.
  - `workspace_reordered(workspaceIds, workspaces, beforeWorkspaceId)`: replace `workspaces` with the event's authoritative `workspaces` list.
  - `workspace_focused(workspaceId)`: set `focused = (w.workspaceId == workspaceId)` across `workspaces`, set `focusedWorkspaceId = workspaceId`, and set `focusedTabId = activeTabId` of that workspace (and `focusedPaneId` to that tab's focused pane if present).
  - `worktree_created(workspace, worktree)` / `worktree_opened(workspace, worktree, alreadyOpen)`: upsert `workspace` into `workspaces`.
  - `worktree_removed(workspaceId, worktree, forced, workspace?)`: if `workspace != null`, upsert `workspace`; otherwise cascade-remove `workspaceId` identically to `workspace_closed`.
  - `tab_created(tab)`: upsert `tab` into `tabs` and recompute parent `WorkspaceInfo.tabCount` from `tabs` belonging to `tab.workspaceId` (if parent `WorkspaceInfo` is missing, trigger orphan safeguard §2.3).
  - `tab_closed(tabId, workspaceId)`: remove `tabId` from `tabs`, cascade-remove all `panes`, `layouts`, `agents`, and `exitedPaneIds` with `tabId`, recompute parent `WorkspaceInfo.tabCount` and `paneCount`, update `WorkspaceInfo.activeTabId` if it equaled `tabId` (picking remaining focused tab, else first remaining tab in `workspaceId`, else `""`), and clear `focusedTabId` / `focusedPaneId` if they matched `tabId`.
  - `tab_renamed(tabId, workspaceId, label)`: update `label` on matching `TabInfo`.
  - `tab_moved(tabId, workspaceId, insertIndex, tabs)`: replace all tabs belonging to `workspaceId` with the event's authoritative `tabs` list while preserving tabs of other workspaces.
  - `tab_focused(tabId, workspaceId)`: set `focused = (t.tabId == tabId)` for tabs in `workspaceId`, update parent `WorkspaceInfo.activeTabId = tabId`, and if `focusedWorkspaceId == workspaceId`, update `focusedTabId = tabId` and `focusedPaneId` to the focused pane in `tabId` (if any).
  - `pane_created(pane)`: upsert `pane` into `panes` (subject to `isBufferReplay` revision guard), remove `pane.paneId` from `exitedPaneIds`, recompute parent `TabInfo.paneCount` and `WorkspaceInfo.paneCount` (if parent tab/workspace is missing, trigger orphan safeguard §2.3). If `pane.agent != null || pane.displayAgent != null || pane.agentSession != null`, upsert matching `AgentInfo` from `pane`.
  - `pane_updated(pane)`: upsert `pane` into `panes` (ignoring if `isBufferReplay && existing.revision > pane.revision`), mark `workspaceId` as pane-confirmed for §2.3, recompute counts if needed, and synchronize `AgentInfo` (`paneId == pane.paneId`): if `pane` carries agent metadata (`agent != null || displayAgent != null || agentSession != null` or an existing `AgentInfo` is present), upsert/update `AgentInfo` across shared fields (`agentStatus`, `agent`, `displayAgent`, `agentSession`, `cwd`, `foregroundCwd`, `title`, `terminalTitle`, `terminalTitleStripped`, `stateLabels`, `tokens`, `revision`, `focused`).
  - `pane_closed(paneId, workspaceId)`: remove `paneId` from `panes`, `agents`, and `exitedPaneIds`, recompute parent `TabInfo.paneCount` and `WorkspaceInfo.paneCount`, and clear `focusedPaneId` if it matched `paneId`.
  - `pane_exited(paneId, workspaceId)`: add `paneId` to `exitedPaneIds` (marking the pane as exited in UI metadata while keeping it inspectable until `pane_closed` or a fresh snapshot).
  - `pane_focused(paneId, workspaceId)`: set `focusedPaneId = paneId` (when target pane exists), set `focused = (p.paneId == paneId)` for panes in the same `tabId` (and across `agents` sharing `tabId`).
  - `pane_moved(previousPaneId, previousWorkspaceId, previousTabId, pane, closedTabId?, closedWorkspaceId?, createdTab?, createdWorkspace?)`:
    1. Extract any existing `AgentInfo` matching `previousPaneId` **before** running any cascades.
    2. Remove `previousPaneId` from `panes`, `agents`, and `exitedPaneIds`.
    3. Upsert `createdWorkspace` / `createdTab` if non-null.
    4. Remove `closedTabId` / `closedWorkspaceId` (and cascade) if non-null.
    5. Upsert `pane` into `panes`, re-key the extracted `AgentInfo` (or synthesize if `pane` carries agent metadata) to `(pane.paneId, pane.workspaceId, pane.tabId, pane.focused, pane.revision)`, recompute affected `tabCount`/`paneCount`, and update `focusedPaneId` to `pane.paneId` if `focusedPaneId == previousPaneId` or `pane.focused == true`.
  - `pane_output_changed(paneId, workspaceId, revision)`: update `PaneInfo.revision` (and matching `AgentInfo.revision`) on `paneId` whenever `revision > current.revision` (handled even though `Subscription` does not expose a global `pane.output_changed` selector).
  - `pane_agent_detected(paneId, workspaceId, agent?, finalStatus?, released?)`:
    - Look up matching `PaneInfo` by `paneId`. If absent, trigger orphan safeguard (§2.3).
    - If `released == true`: clear `agent`, `displayAgent`, and `agentSession` on matching `PaneInfo`, set `agentStatus = finalStatus ?? AgentStatus.idle`, and remove any `AgentInfo` for `paneId`.
    - Else (`released != true`): update `PaneInfo.agent` (when non-null) and `PaneInfo.agentStatus` (when `finalStatus != null`), and update existing `AgentInfo` or synthesize `AgentInfo` from the matching `PaneInfo` fields (`terminalId`, `workspaceId`, `tabId`, `paneId`, `focused`, `revision`, `agent`, `displayAgent`, `agentStatus`, `cwd`, `foregroundCwd`, `title`, `terminalTitle`, `terminalTitleStripped`, `stateLabels`, `tokens`).
  - `pane_agent_status_changed(paneId, workspaceId, agentStatus, agent?, displayAgent?, title?, stateLabels)`:
    - Mark `workspaceId` as pane-confirmed for §2.3.
    - Apply patch semantics matching `event_models.dart`: always set `agentStatus` to event's `agentStatus`; update `agent`, `displayAgent`, and `title` when non-null (retaining existing when `null`); replace `stateLabels` with the event's `stateLabels` map (`{}` clears previous labels). Apply identically to matching `PaneInfo` and `AgentInfo`.
  - `layout_updated(layout)`: upsert `PaneLayoutSnapshot` matching `(layout.workspaceId, layout.tabId)` in `layouts`.
- **Targeted pane subscription updates** (`PaneSubscriptionData`, received while inspecting a pane in §4.5):
  - Ignored unless `(machineId, connectionGeneration, streamGeneration)` matches the inspector's current active stream.
  - `PaneAgentStatusChangedSubscriptionEvent`: applies identical patch semantics as `pane_agent_status_changed` to matching `PaneInfo` and `AgentInfo` in `SessionGraph`.
  - `PaneScrollChangedEvent`: updates `PaneInfo.scroll` on the matching `paneId`.
  - **Ordering with global Channel 2**: Global `pane_updated` carries authoritative `PaneInfo` + `revision` and wins whenever `pane.revision >= current.revision`. Global/targeted status patch events apply in arrival order while open.
- **UI count consistency**: `SessionGraph` accessors `tabsForWorkspace(wsId)` and `panesForTab(tabId)` derive live tab/pane counts directly from the stored lists (`tabs`/`panes`) so UI indicators and **Focus Tab** never diverge from the rendered lists.

### 2.3 Consistency & Agent-Status Drift Safeguards (Race-Free Live Reconciliation)
- **Orphan / structural safeguard**: If any incremental event arrives for a missing parent `workspaceId` / `tabId` (or `pane_agent_detected` for a missing `paneId`), schedule a debounced (`1s`, coalesced per machine) silent `session.snapshot` reconciliation RPC.
- **Agent-status aggregation safeguard**: Because `herdr 0.9.0` subscribes globally to `workspace.updated` and `pane.updated` (without a global `pane.agent_status_changed` subscription selector), whenever `workspace_updated` arrives with `workspace.agentStatus == AgentStatus.blocked` OR `workspace.agentStatus != previousWorkspace?.agentStatus`, arm a coalesced `500ms` timer per `(machineId, workspaceId)`. If a `pane_updated` or `pane_agent_status_changed` for that `workspaceId` arrives while the timer is pending, cancel that workspace's timer; otherwise, after `500ms`, run a silent `session.snapshot` reconciliation RPC so multi-agent `blocked` additions/clears within an already-blocked workspace are always captured.
- **Race-free live reconciliation replay**: While a live reconciliation `session.snapshot` RPC is in flight (`syncPhase == live`), `SessionStoreController` records incoming live `EventReceived` frames into `_pendingReconcileEvents`. Upon receiving a valid snapshot (matching `connectionGeneration` and `endpointKey`), replace `snapshot` and replay `_pendingReconcileEvents` in order using `applyEvent(..., isBufferReplay: true)` before clearing `_pendingReconcileEvents`. Malformed responses or transport errors during silent reconciliation are logged at debug level without wiping the currently valid live graph.

### 2.4 Honest Stale, Endpoint-Edit & Offline Semantics
- Whenever `MachineTransportState.phase` leaves `ConnectionPhase.connected` (`disconnected`, `connecting`, `awaitingHostKey`, `awaitingAuthCheck`, `reconnecting`, `error`):
  - If `snapshot != null`, transition `syncPhase = stale`, `freshness = stale`, and record `staleSince` (preserving the original `staleSince` if already stale).
  - Cancel any pending sync/reconcile/retry timers and discard `_pendingFlushEvents` / `_pendingReconcileEvents` for that machine.
- When a saved `MachineProfile` is **deleted** from `MachineRepository`, immediately remove its `MachineSessionState` from `SessionStoreController`, clear per-machine selections, re-resolve `activeMachineId` (§2.5), and route to `/machines` if `machines.isEmpty`.
- When a saved `MachineProfile` is **edited** in `FORM-EDIT` changing its `endpointKey` (`host`, `port`, `username`, `authMode`, `sessionName`, or `customSocketPath`), immediately evict its `MachineSessionState`, clear its stale workspace/tab selections, and mark any open Pane Inspector on that machine as `NAV-PANE-CLOSED` (with **Back to Session** / **Back to Workspace**).
- While `freshness != live`:
  - All mutating actions (**Focus on Desktop** on Workspace, Tab, and Pane) and live **Refresh Preview** (`pane.read`) are disabled (`onPressed: null`).
  - Stale machines' `blocked` agents are **excluded** from the live header `blocked` pill count so the badge always reflects actionable live machines; if stale `blocked` entries exist, they appear under a muted **Offline / Stale** section inside the Attention sheet.

### 2.5 Local Mobile Navigation State vs Explicit Desktop Focus
- Mobile navigation selection is strictly local and never invokes `workspace.focus`, `tab.focus`, or `pane.focus` automatically:
  - `activeMachineId`: currently selected machine ID on `/session`.
  - `selectedWorkspaceIdByMachine`: `Map<String, String>`
  - `selectedTabIdByWorkspace`: `Map<(String machineId, String workspaceId), String>`
- **`activeMachineId` initialization & survival**:
  - When `/session` opens with `activeMachineId == null` (or after deleting the active machine), select the first saved machine in `MachineShellController.machines` whose `freshness == live`, else first with `phase == connected`, else first with `phase == connecting || reconnecting`, else `machines.firstOrNull?.id`.
- **Workspace/Tab initialization & survival rules**:
  - When a machine reaches `syncPhase == live` and has no valid `selectedWorkspaceId`: pick `snapshot.focusedWorkspaceId` if present in `workspaces`, else `workspaces.firstOrNull?.workspaceId`.
  - When selecting a workspace with no valid `selectedTabId`: pick `workspace.activeTabId` if present in that workspace's `tabs`, else the focused tab in that workspace, else the first tab in that workspace.
  - When the active machine's selected workspace or tab closes, fall back automatically to the desktop-focused workspace/tab, else the first remaining item, else `null` (`NAV-HOME-EMPTY`).
  - When an inspected pane is moved (`pane_moved` with a new `paneId`), retarget the open `PaneInspectorScreen` automatically to `pane.paneId` (updating `selectedWorkspaceId` / `selectedTabId` and replacing the targeted pane stream).
  - When an inspected pane closes (`pane_closed` or missing after snapshot/error `pane_not_found`) while `/machines/:id/panes/:paneId` is open, keep the route mounted in `NAV-PANE-CLOSED` state rather than popping abruptly, offering a clear **Back to Workspace** button.
- **Explicit Desktop Focus actions** (enabled only when `freshness == live`):
  - Workspace: `HerdrRequest(method: 'workspace.focus', params: {'workspace_id': workspaceId})`
  - Tab: `HerdrRequest(method: 'tab.focus', params: {'tab_id': tabId})`
  - Pane: `HerdrRequest(method: 'pane.focus', params: {'pane_id': paneId})`
  - Per `SSH.md` §2.1, `*.focus` are mutating RPCs (`isMutating == true`) and are **never** automatically retried if `HerdrTransportError.isOutcomeUnknown == true`. Show a brief non-blocking confirmation message on success (`"Focused on desktop"`) or an inline warning/error banner on failure.

## 3. Desktop-Faithful Metadata, Naming & Status Rules

- **Pane / Agent display name precedence** (join `PaneInfo` with `AgentInfo` where `agent.paneId == pane.paneId`):
  1. Trimmed non-empty `AgentInfo.name`
  2. Trimmed non-empty `PaneInfo.displayAgent`
  3. Trimmed non-empty `PaneInfo.agent`
  4. Trimmed non-empty `PaneInfo.label`
  5. Trimmed non-empty `PaneInfo.terminalTitleStripped`
  6. Trimmed non-empty `PaneInfo.title`
  7. Fallback `"Pane ${pane.paneId}"`
- **Desktop `agentStatus` → `HerdrStatusPill` / indicator mapping**:
  - `AgentStatus.blocked` → `HerdrTone.danger`, label `"Blocked"`, `showDot: true`
  - `AgentStatus.working` → `HerdrTone.warn`, label `"Working"`, `showDot: true`
  - `AgentStatus.done` → `HerdrTone.ok`, label `"Done"`, `showDot: true`
  - `AgentStatus.idle` → `HerdrTone.neutral`, label `"Idle"`, `showDot: false`
  - `AgentStatus.unknown` → `HerdrTone.neutral`, label `"Unknown"`, `showDot: false`
- **WCAG AA light-theme pill contrast rule**:
  - `HerdrThemeTokens` (`SSH.md` §7.0) stays unchanged. Because Light-theme `ok` (`#15803D`) over `okBg` (`0x1A16A34A`) composited onto `surfaceElevated` (`#F8FAFC`) measures ~4.29:1 (< 4.5:1), new `NAV` compact status/rail badges (`HerdrRailChip`, `AttentionSummaryPill`) and `NAV`'s workspace rail cards render `HerdrStatusPill` on `tokens.surface` or render status with `tokens.tonePalette(tone).foreground` dot + `tokens.fg` (`>= 14:1` contrast) label text so every `NAV` text label meets WCAG AA `>= 4.5:1` in both themes.
- **Git Worktree metadata (`WorkspaceInfo.worktree`)**:
  - Whenever `worktree != null`:
    - On workspace rail cards: show a compact worktree badge (`worktree.repoName` with linked branch icon when `worktree.isLinkedWorktree == true`, else repo icon).
    - On the Workspace context strip: show `worktree.repoName`, `"Linked worktree"` vs `"Primary checkout"`, and checkout path basename (e.g., `herdr-anywhere-nav`).
- **Metadata `tokens` (`WorkspaceInfo.tokens`, `PaneInfo.tokens`)**:
  - Sort entries deterministically by key ascending (`a.key.compareTo(b.key)`).
  - Format each pill as `"${key}: ${value}"` (truncated cleanly with ellipsis if >24 chars).
  - Display budgets: up to `2` pills on expanded workspace rail cards (with `+<N>` overflow badge when `> 2`), up to `4` pills on the workspace detail strip, and up to `3` pills on pane cards / Pane Inspector (`+<N>` overflow).
  - When `tokens.isEmpty`, render zero placeholder pills (keeping V2 `herdr-greenlight` slots completely clean in V1).
- **Path & directory formatting**:
  - For `foregroundCwd ?? cwd`, display a compact path (replacing `/Users/<name>` or `/home/<name>` prefix with `~` when matched, and keeping the trailing 2 path segments visible with ellipsis on narrow widths).

## 4. Collapsible Horizontal Mobile Navigation Chrome & Screens

All UI uses `package:material_ui/material_ui.dart`, `HerdrThemeTokens` (`context.herdrTheme`), and `app/lib/src/design_system/` primitives exclusively (`SSH.md` §7.0, AST anti-drift guard enforced). Every interactive control guarantees a `>= 48x48dp` interactive hit box.

### 4.1 Design-System Primitives Added in `NAV`
- `HerdrRailChip`: selectable horizontal pill/card primitive (`minHeight: 48dp`, `surface` background with `1px` `border` unselected, `2px` `accent` border selected, optional `HerdrTone` status dot + `tokens.fg` label, optional trailing `Desktop` indicator).
- `HerdrTokenPill`: compact read-only metadata badge (`surfaceElevated` background, `border` 1px outline, `radiusPill`, `monoBody` / `11sp` `tokens.fg` label) for `worktree`, `tokens`, and `state_labels`.
- `HerdrBottomSheet`: modal bottom-sheet shell matching `HerdrModalDialog` styling (`surface`, `radiusModal` top corners, `1px` `border` top, drag handle, title/subtitle header, scrollable body).
- `HerdrSegmentedFilter`: horizontally scrollable `>= 48dp`-tall filter chip row for triage filters (`All`, `Blocked`, `Working`, `Done`).

### 4.2 Session Shell (`/session`) & Collapsible Horizontal Workspace Rail
- **Row 1 — 48dp Top App Header**:
  - Left: **Machine Switcher Pill** (`>= 48dp` height) displaying active `machine.name`, live `HerdrTone` status dot, and `▾` chevron → opens `NAV-MACHINE-SWITCHER`.
  - Right:
    - **Attention & Activity Pill** (`>= 48dp` height):
      - When live `blockedCount > 0` across **any** connected machine: `danger` pill `"$blockedCount blocked"` with leading dot.
      - Else when live `workingCount > 0`: `warn` pill `"$workingCount working"` with leading dot.
      - Else: neutral `"Activity"` pill (`"$totalLiveAgents agents"` or `"Clear"`).
      - Tapping opens `NAV-ATTENTION-BLOCKED` (if `blockedCount > 0` or stale blocked items exist) or `NAV-ATTENTION-CLEAR`.
    - **Rail Toggle Button** (`>= 48x48dp` `HerdrIconButton`): toggles the Horizontal Workspace Rail between **Expanded** (`NAV-HOME-EXPANDED`, default on `/session`) and **Compact** (`NAV-HOME-COMPACT`).
- **Row 2 — Horizontal Workspace Rail (replaces desktop vertical sidebar)**:
  - **Expanded mode (`NAV-HOME-EXPANDED`)**: Horizontal scrollable `ListView` of compact workspace cards (`minWidth: 198dp`, `maxWidth: 240dp`, `>= 48dp` tappable area, `surface` background) displaying:
    - `#<number>` + `label`, desktop-focused badge (`Desktop`) when `focused == true`, `HerdrTone` status indicator (`Blocked` / `Working` / `Done` / `Idle` with `tokens.fg` text when on tinted chip or `surface`), summary of named agents in the workspace (e.g., `"claude · codex"` or `"2 panes"`), worktree badge (if `worktree != null`), and up to `2` `tokens` pills (`+N` if more).
    - Active mobile-selected workspace uses `2px` `accent` border.
  - **Compact mode (`NAV-HOME-COMPACT`)**: Single `48dp`-tall horizontal scrollable strip of slim `HerdrRailChip` pills (`#1 api ●`, `#2 web ●`, `#3 infra`), maximizing vertical body height for tabs and panes.
- **Active Machine / Sync / Action Banners (above Workspace Body when applicable)**:
  - **Interactive security modal handoff (`SSH.md` §7.3)**: `/session` and `PaneInspectorScreen` both mount the `showMachineSecurityModal` observer driven by `MachineShellController.focusedMachineId`. Any single-machine **Connect**, **Retry Now**, or **Resolve** action inside `/session`, `NAV-MACHINE-SWITCHER`, or `PaneInspectorScreen` routes through `MachineShellController` (`connectMachine` / `retryMachine` / `focusSecurityPrompt`) so `TOFU-FIRST-USE`, `TOFU-MISMATCH`, and `AUTH-CHECK` auto-open and return cleanly to the caller screen.
  - `NAV-HOME-ACTION-REQUIRED`: When any background/auto-connecting machine is in `awaitingHostKey` or `awaitingAuthCheck`, render a non-modal `warn` `HerdrBanner` (*"Security action required on <machineName>"*) with **Resolve** CTA opening the `SSH` security modal directly (`TOFU-FIRST-USE`, `TOFU-MISMATCH`, or `AUTH-CHECK`).
  - `NAV-HOME-DISCONNECTED`: When the active machine has `freshness == none` and `phase != connected` (e.g., `autoConnect: false` / `userDisconnected` / initial `connecting` / pre-sync fatal `error`), render a clear status card showing current `ConnectionPhase` / error hint, **Connect** (or **Retry Now** / **Cancel**), **Diagnostics** (`/machines/:id/diagnostics`), and **Switch Host** (`NAV-MACHINE-SWITCHER`).
  - `NAV-HOME-SYNCING`: Compact `warn` inline banner (*"Syncing live session..."*) while `syncPhase == syncing` (keeping stale snapshot visible below if one exists).
  - `NAV-HOME-STALE`: `warn`/`danger` `HerdrBanner` (*"Offline — showing stale snapshot from <time>. Reconnecting..."* or error summary) with **Retry Now** and **Diagnostics** (`/machines/:id/diagnostics`) actions.
  - `NAV-HOME-SYNC-ERROR`: `danger` `HerdrBanner` (*"Failed to sync session snapshot"*) with **Resync** and **Diagnostics** (`/machines/:id/diagnostics`) actions.
- **Workspace Body**:
  - **Workspace Context Strip**: Workspace `#number label`, full worktree info (`repoName • checkoutBasename` + linked indicator), up to `4` `WorkspaceInfo.tokens` pills, and **Focus on Desktop** action (`workspace.focus`, disabled when `freshness != live`).
  - **Horizontal Tab Strip**: Scrollable `48dp`-tall `HerdrRailChip` pills for each `TabInfo` in the selected workspace (`#<number> <label>`, `agentStatus` dot, live `<paneCount>`, subtle `Desktop` indicator when `tab.focused == true`), plus a **Focus Tab** button when the selected tab is not focused on desktop (or when live `tabCount > 1`).
  - **Panes & Named Agents List**: Vertical list of `HerdrCard` items for every `PaneInfo` in the selected tab (joined with `AgentInfo`), showing:
    - Desktop agent/pane name (§3), `HerdrStatusPill` (`Blocked` / `Working` / `Done` / `Idle` / `Unknown`), `Exited` neutral pill if `isExited == true`, `Desktop` badge if `pane.focused == true`.
    - `state_labels` badges (when non-empty), `agent_session` summary (`agentSession.source` / `kind`), `foregroundCwd ?? cwd` compact path, `terminalTitleStripped ?? title`, and up to `3` `PaneInfo.tokens` pills.
    - Whole-card tap (`>= 48dp` target) navigates to `/machines/:id/panes/:paneId` (Pane Inspector).
    - Explicit **Focus on Desktop** secondary button (`>= 48x48dp`) executing `pane.focus`.
  - **Empty State (`NAV-HOME-EMPTY`)**: When a synced machine (`freshness == live`) has `0` workspaces or the selected tab has `0` panes, displays a clean centered `HerdrCard` explaining the empty state and offering **Resync**.

### 4.3 Machine Switcher & V2 Plugin Extension Sheet (`NAV-MACHINE-SWITCHER`)
- Triggered from the header's Machine Switcher Pill. Uses `HerdrBottomSheet`:
  - Lists every saved `MachineProfile`: `name`, `username@host:22`, `HerdrStatusPill` (connection + sync phase), live `blocked` / `working` agent counts when `freshness == live`, and active checkmark on `activeMachineId`.
  - Tapping a machine switches `activeMachineId` and closes the sheet (if the machine is in `awaitingHostKey` or `awaitingAuthCheck`, tapping its **Resolve** button opens the `SSH` security modal directly via `MachineShellController`).
  - Each row includes a `>= 48x48dp` **Diagnostics** button opening `/machines/:id/diagnostics`.
  - Footer **Manage Machines** button navigates to `/machines`.
  - **V2 `PluginExtensionRegistry` section**: Queries `PluginExtensionRegistry.registeredExtensions` matched against `activeMachine.installedPlugins` (`enabled == true`). In V1 (0 registered extensions), this section is **not rendered** (zero empty UI chrome).

### 4.4 Cross-Machine Attention & Activity Triage Sheet (`NAV-ATTENTION-BLOCKED`, `NAV-ATTENTION-CLEAR`)
- Triggered from the header's Attention & Activity Pill. Uses `HerdrBottomSheet`:
  - `HerdrSegmentedFilter` row: `All (<n>)`, `Blocked (<n>)`, `Working (<n>)`, `Done (<n>)`.
  - **Filter behavior**:
    - `All`: pins **Needs Attention (`blocked`)** first whenever live `blocked` agents exist across any connected machine, followed by **Live Activity** (`working`, `done`, `idle`).
    - `Blocked` / `Working` / `Done`: filters the live list strictly to agents matching that selected `AgentStatus`.
  - **Needs Attention (`blocked`)** sort order: `AgentInfo.stateChangeSeq` descending, then `machine.name` ascending, `workspace.number` ascending, `tab.number` ascending, `pane.paneId` ascending. Each row displays `machine.name`, `#<wsNum> <wsLabel> › #<tabNum> <tabLabel>`, desktop agent name, `Blocked` (`danger`) pill, `state_labels`, and `1-tap` jump directly to `/machines/:machineId/panes/:paneId` (closing the sheet and updating `activeMachineId`, `selectedWorkspaceId`, and `selectedTabId` to match).
  - **Empty / Clear State (`NAV-ATTENTION-CLEAR`)**: When `blockedCount == 0` (or when a selected filter has 0 matching live agents), renders an explicit `"All clear — no blocked agents"` (or `"No matching agents"`) banner/empty card.
  - **Offline / Stale Section**: When disconnected/stale machines retain cached `blocked` agents, renders them in a muted collapsible footer group labeled `"Offline / Stale"` with the machine's stale badge (always excluded from live badge counts).

### 4.5 Pane Inspector & 20-Line Plain-Text Preview (`/machines/:id/panes/:paneId`)
- **Auto-Collapsed 48dp Header (`NAV-PANE-INSPECTOR`)**:
  - Entering Pane Inspector always starts with the workspace rail **auto-collapsed** into a single `48dp` top bar so the pane metadata and output preview get maximum vertical screen space:
    - Left: `‹` Back button (`>= 48x48dp`) returning to `/session`.
    - Center: Compact title `#<wsNum> <wsLabel> · <agentName>` + `HerdrTone` status dot (and `Stale` / `Closed` indicator when applicable).
    - Right: Compact global `<N> blocked` badge (when live `blockedCount > 0`, tapping opens Attention sheet) + `▾` **Expand Rail Toggle** (`>= 48x48dp`).
- **Inline Expandable Header Rail (`NAV-PANE-EXPANDED-HEADER`)**:
  - Tapping `▾` expands an inline panel directly below the `48dp` header showing:
    1. The Horizontal Workspace Rail (tapping another workspace keeps the drawer open and updates the quick Tab/Pane pills below to that workspace's tabs/panes, plus an **Open Workspace ↗** action returning to `/session` on that workspace).
    2. Quick Tab & Pane pills for the selected workspace so the user can switch to any sibling pane in 1 tap (re-targeting Pane Inspector in place to the new `paneId` and auto-collapsing the drawer).
  - Tapping `▴` (or tapping outside the drawer scrim) collapses the rail back to the 48dp header.
- **Pane Metadata & Desktop Focus Card**:
  - Displays desktop agent name, `HerdrStatusPill` (`Blocked`/`Working`/`Done`/`Idle`/`Unknown`), `Exited` badge if `isExited`, `state_labels`, machine name + `#<wsNum> <wsLabel> › #<tabNum> <tabLabel>` (+ worktree if present), `foregroundCwd ?? cwd`, `terminalTitleStripped ?? title`, `agentSession`, `PaneInfo.tokens`, `revision`, `scroll` summary (`offsetFromBottom / maxOffsetFromBottom`), and **Focus on Desktop** (`pane.focus`, disabled when `freshness != live` or closed).
- **20-Line Plain-Text Recent Output Preview & Targeted Stream Lifecycle**:
  - **Ownership guard on `pane.read`**: Every `pane.read` call (`{'pane_id': paneId, 'source': 'recent_unwrapped', 'format': 'text', 'lines': 20, 'strip_ansi': true}`) captures `(readSeq, machineId, paneId, connectionGeneration)`. Before applying a result or error, verify the widget is mounted, `activeMachineId == machineId`, `inspectedPaneId == paneId`, `connectionGeneration` matches, and `readSeq == latestReadSeq`. Wrap `PaneReadResult.fromResponseResult` in `try/catch (FormatException)` -> `NAV-PANE-PREVIEW-ERROR`.
  - **Targeted pane stream lifecycle (`max 2` concurrent per machine, `1` active app-wide)**:
    - Track `_activeStream = (machineId, paneId, streamGeneration, connectionGeneration)?` and `_openingToken` in the inspector controller.
    - Open via `TransportPoolController.openPaneSubscription(machineId, [PaneAgentStatusChangedSubscription(paneId: paneId), PaneScrollChangedSubscription(paneId: paneId)], replacesGeneration: sameMachineOldGen)`. When switching to a pane on a **different** machine, explicitly call `closePaneSubscription(oldMachineId, oldStreamGen)` first.
    - If `openPaneSubscription` resolves after `openingToken` changed, route disposed/covered (`ModalRoute.isCurrent == false`), backgrounded (`AppLifecycleState.paused`/`detached`), or disconnected, immediately close `handle.streamGeneration`.
    - Close the active stream immediately on route dispose, route covered (`ModalRoute.isCurrent == false`), disconnect, or `AppLifecycleState.paused`/`detached`; re-open cleanly on route return, `AppLifecycleState.resumed`, or same-connection manual **Resync** when `freshness == live` and pane exists.
  - **Auto-refresh**: Triggered (debounced `500ms`) whenever `PaneInfo.revision` increments (`pane_updated` / `pane_output_changed`) or a targeted stream event (`pane.agent_status_changed`, `pane.scroll_changed`) arrives. If a trigger fires while a `pane.read` is already in flight, set `_pendingRefreshQueued = true` and start one trailing read immediately after the in-flight read settles (if ownership still holds). Periodic polling is never used.
  - **States**:
    - `NAV-PANE-PREVIEW-LOADING`: Initial `pane.read` loading state with metadata card already rendered from `SessionGraph`.
    - Empty output (`text.trim().isEmpty`): Renders `"No recent output yet"` inside the preview container.
    - `NAV-PANE-PREVIEW-ERROR`: Inline `danger` `HerdrBanner` with error message and **Retry** button (if `HerdrRpcError.code` indicates the pane no longer exists, e.g. `pane_not_found`, transition to `NAV-PANE-CLOSED`).
    - `NAV-PANE-STALE`: When machine goes offline/reconnecting, retains last fetched preview text (if any) under a `warn` stale banner with **Refresh** disabled and **Retry Now** + **Diagnostics** actions.
    - `NAV-PANE-CLOSED`: When `pane_closed` arrives (or `paneId` is missing from snapshot or endpoint edited), displays a `warn` banner (*"This pane was closed on the host"*), disables **Focus on Desktop** and **Refresh**, closes any targeted pane stream, and offers **Back to Workspace**.
- **Spec 3 (`TRM`) Handoff Hook**:
  - `PaneInspectorScreen` accepts an optional `PaneTerminalBuilder? paneBodyBuilder` hook (exposed cleanly on `MyApp`). When `null` (`NAV` default), it renders the metadata + 20-line plain-text preview body; when Spec 3 supplies `paneBodyBuilder`, Spec 3 renders the Readable/Raw ANSI terminal, `ask` composer, and key bar inside `NAV`'s auto-collapsed header & expandable rail shell.

## 5. V2 Architectural Hooks (`PluginExtensionRegistry` & Metadata Tokens)

- **Layer split**:
  - `app/lib/src/session/` (pure Dart, zero Flutter widget imports) stores `List<InstalledPluginInfo>` on `MachineSessionState` and performs passive `plugin.list` discovery.
  - `app/lib/src/navigation/` (Flutter UI layer) defines `PluginExtension` (`String get pluginId`, `String get displayName`, `Widget buildView(BuildContext context, PluginExtensionContext extensionContext)`) and `PluginExtensionRegistry` (in-memory registry keyed by `pluginId`).
- **Passive plugin discovery**: Once per `connectionGeneration`, immediately after `CompleteSessionSync` succeeds (`syncPhase == live`), `SessionStoreController` issues a non-blocking `HerdrRequest(method: 'plugin.list', params: {})` and stores parsed `InstalledPluginInfo` entries on `MachineSessionState.installedPlugins` (verifying ownership before committing).
  - Errors (e.g., older server, `FormatException`, or RPC timeout) are logged at debug level and **never** alter `syncPhase`, `freshness`, or show an error banner to the user.
  - Only enabled host plugins (`plugin.enabled == true`) whose `pluginId` matches a registered `PluginExtension` in `PluginExtensionRegistry` appear in `NAV-MACHINE-SWITCHER`.

---

## Plans

### NAV-P1: Multi-Machine Session Store, Event Reducer & SessionSyncBoundary Coordinator
- **Scope**:
  - Implement pure-Dart immutable `SessionGraph`, `MachineSessionState`, `SessionFreshness`, and `PanePresentation` (name precedence, tone mapping, compact path formatting, deterministic sorted tokens) in `app/lib/src/session/` (pure Dart: no `material_ui` or Flutter `widgets` imports).
  - Implement `SessionStoreController` coordinating `TransportPoolController.syncBoundaries`, `completeSessionSync`, `resetSessionSyncBuffer`, `events` (`_pendingFlushEvents` collection while `syncing`, `_pendingReconcileEvents` collection during live reconciliation), `paneSubscriptionEvents`, `stateChanges`, `syncAttemptId` + `endpointKey` ownership validation across every `await`, `FormatException` handling (`SessionSnapshotParseError`), overflow retries (max `3` retries at `250ms`), snapshot error retries (`1s, 2s, 4s`), manual **Resync**, orphan & `workspace_updated` agent-status drift debounced reconciliation, stale/offline retention, machine profile deletion/endpoint-edit eviction, `activeMachineId` + workspace/tab local selection & survival fallbacks, explicit `workspace.focus` / `tab.focus` / `pane.focus` actions (never replaying `isOutcomeUnknown == true`), and passive `plugin.list` data discovery.
  - Implement the complete pure reducer covering all `26` `EventKind` variants (including `pane_output_changed`, parent count consistency, `pane_moved` agent-preserving order, `pane_agent_detected` missing-pane vs synthesis/release, `pane_agent_status_changed` patch/clear semantics) plus targeted `pane.agent_status_changed` / `pane.scroll_changed` events.
- **Prototype**:
  - **Before** finalizing `NAV-P1`, run a focused automated simulator spike + optional live `HERDR_LIVE_SOCKET_PATH` check:
    1. *Automated simulator verification*: verify `SessionStoreController` against a mock `herdr 0.9.0` socket simulator emitting (a) `workspace_updated`-only agent status changes (including adding/clearing a second `blocked` agent while the workspace stays `blocked`) AND (b) `pane_updated` + `workspace_updated`, confirming accurate `blocked` counts and `SessionSyncBoundary` flush/overflow re-arming with idempotent convergence.
    2. *Optional local live observation*: if `HERDR_LIVE_SOCKET_PATH` is set locally, observe which global events real `herdr 0.9.0` emits on agent status transitions and record the result in PR notes.
  - **Pass criteria**: Automated simulator checks pass deterministically in `flutter test`; any live observation is logged in PR notes. **Fail fallback**: If live `herdr 0.9.0` requires an additional RPC to reconcile child agent statuses reliably, update the reconciliation RPC before finalizing `NAV-P1`.
- **Temporary restrictions**:
  - No new design-system widgets, `PluginExtensionRegistry` Flutter UI contract, or `/session` / Pane Inspector UI screens yet (delivered in `NAV-P2`, `NAV-P3`, and `NAV-P4`).
- **Acceptance**:
  - Pure-Dart unit tests verify: `SessionSyncBoundary` collecting & draining `_pendingFlushEvents` before `live`, idempotent flush convergence without `PaneInfo.revision` regression or duplicate entities, `overflow: true` retry & `overflowExhausted`, retryable snapshot failure with `resetSessionSyncBuffer`, `FormatException` -> `SessionSnapshotParseError`, `syncAttemptId`/`connectionGeneration`/`endpointKey` staleness discard after async gaps, live reconciliation buffering `_pendingReconcileEvents`, all `26` `EventKind` variants (including `workspace_closed`/`tab_closed`/`pane_closed` cascades, `pane_moved` agent-preserving re-keying, `pane_agent_detected` `released: true` & synthesis, `pane_agent_status_changed` clear semantics, `pane_output_changed`, `tab_moved`, `workspace_reordered`), `workspace_updated` second-blocked-agent reconciliation, stale retention on disconnect, machine deletion & endpoint-edit eviction, name precedence (all 7 fallbacks), and `*.focus` non-replay on `isOutcomeUnknown == true`.
  - `make check` (`dart format`, `flutter analyze --fatal-infos`, `flutter test`) passes cleanly.
- **Technical notes**:
  - Keep `app/lib/src/session/` strictly pure Dart (`protocol/`, `models/`, `transport/` only — no Flutter `widgets`/`material_ui` imports).
  - Ensure `SSH.md`'s existing `bufferUntilSyncComplete: false` unit/widget tests in `MachineShellController` continue passing with explicit parameter override.

### NAV-P2: Navigation Design-System Primitives, Plugin UI Contract & Collapsible Horizontal Chrome
- **Scope**:
  - Add `HerdrRailChip`, `HerdrTokenPill`, `HerdrBottomSheet`, and `HerdrSegmentedFilter` to `app/lib/src/design_system/` using `HerdrThemeTokens` and `package:material_ui/material_ui.dart` (`>= 48x48dp` interactive hit boxes on every tappable control, WCAG AA `>= 4.5:1` text contrast in both Dark and Light themes without breaking `SSH.md` §7.0 token values).
  - Define Flutter `PluginExtension` / `PluginExtensionRegistry` interface and implement reusable navigation chrome widgets (`SessionHeaderBar`, `WorkspaceHorizontalRail` supporting Expanded and Compact modes, `TabHorizontalStrip`, `AttentionSummaryPill`, and `WorktreeTokenBadges`) in `app/lib/src/navigation/` using strictly `app/lib/src/design_system/` primitives and allowed structural widgets (`SSH.md` §7.0).
- **Temporary restrictions**:
  - Not yet wired as the root `/session` screen or `MachinesScreen` connected-machine destination (`MyApp` keeps `/machines` as root until `NAV-P4` completes end-to-end navigation).
- **Acceptance**:
  - Widget tests verify `HerdrRailChip`, `HerdrTokenPill`, `HerdrBottomSheet`, `HerdrSegmentedFilter`, `SessionHeaderBar`, `WorkspaceHorizontalRail` (Expanded + Compact toggle), and `PluginExtensionRegistry` in both Dark and Light themes, including `>= 48x48dp` interactive hit-box measurements, WCAG AA `>= 4.5:1` contrast assertions on new `NAV` controls/badges, `tokens` truncation/overflow (`+N`), and zero rendering of empty plugin/token slots.
  - AST anti-drift static guard test passes (`0` raw colors or local `ThemeData` outside `design_system/`).
  - `make check` passes cleanly.
- **Technical notes**:
  - Export new primitives from `app/lib/src/design_system/design_system.dart`.
  - Keep `WorkspaceHorizontalRail` pure/stateless-friendly so it is reused identically in `/session` (`NAV-P3`) and the inline expandable header drawer of Pane Inspector (`NAV-P4`).

### NAV-P3: Live Session Shell, Machine Switcher & Cross-Machine Attention Triage UI
- **Scope**:
  - Implement `SessionShellScreen` (`/session` covering `NAV-HOME-EXPANDED`, `NAV-HOME-COMPACT`, `NAV-HOME-DISCONNECTED`, `NAV-HOME-SYNCING`, `NAV-HOME-STALE`, `NAV-HOME-EMPTY`, `NAV-HOME-SYNC-ERROR`, `NAV-HOME-ACTION-REQUIRED`), `MachineSwitcherSheet` (`NAV-MACHINE-SWITCHER`, including V2 `PluginExtensionRegistry` dynamic section hidden when empty), and `AttentionTriageSheet` (`NAV-ATTENTION-BLOCKED`, `NAV-ATTENTION-CLEAR`, including cross-machine `blocked` pinning, `All`/`Blocked`/`Working`/`Done` filters, and `Offline / Stale` section).
  - Mount the `SSH` §7.3 `showMachineSecurityModal` observer on `SessionShellScreen` so single-machine **Connect**, **Retry Now**, and **Resolve** auto-open security modals and return to `/session`.
  - Wire workspace/tab **Focus on Desktop** actions and pane **Focus on Desktop** button (passing an injectable `onOpenPane(machineId, paneId)` callback).
- **Temporary restrictions**:
  - `MyApp` preserves `/machines` as the default root and `onOpenConnectedMachine` pointing to Diagnostics until `NAV-P4` delivers `PaneInspectorScreen`, ensuring `main` never ships dead-end pane cards after `NAV-P3` merges.
- **Acceptance**:
  - Widget tests verify `NAV-HOME-EXPANDED`, `NAV-HOME-COMPACT`, `NAV-HOME-DISCONNECTED`, `NAV-HOME-SYNCING`, `NAV-HOME-STALE`, `NAV-HOME-EMPTY`, `NAV-HOME-SYNC-ERROR`, `NAV-HOME-ACTION-REQUIRED`, `NAV-MACHINE-SWITCHER`, `NAV-ATTENTION-BLOCKED`, and `NAV-ATTENTION-CLEAR` in both Dark and Light themes, including: local browsing emitting zero `*.focus` RPCs, explicit **Focus on Desktop** emitting `workspace.focus` / `tab.focus` / `pane.focus` and disabling when stale, `All`/`Blocked`/`Working`/`Done` filter semantics + `Offline / Stale` footer, 1-tap `NAV-HOME-ACTION-REQUIRED` & single-machine **Retry Now** opening `SSH` security modal, V2 `PluginExtensionRegistry` hidden when empty and shown when registered, and `SSH` regression tests remaining green.
  - AST anti-drift test and `make check` pass cleanly.
- **Technical notes**:
  - Accept explicit `SessionStoreController` + `MachineShellController` on `SessionShellScreen` for deterministic widget testing prior to `MyApp` root cutover in `NAV-P4`.

### NAV-P4: Pane Inspector, Targeted Stream, Plain-Text Preview & App Root Cutover
- **Scope**:
  - Implement `PaneInspectorScreen` and route `/machines/:id/panes/:paneId` (`NAV-PANE-INSPECTOR`, `NAV-PANE-EXPANDED-HEADER`, `NAV-PANE-PREVIEW-LOADING`, `NAV-PANE-PREVIEW-ERROR`, `NAV-PANE-STALE`, `NAV-PANE-CLOSED`) with `showMachineSecurityModal` observer mounted for inline retries.
  - Implement auto-collapsed `48dp` header with inline expandable `WorkspaceHorizontalRail` + quick Tab/Pane picker (`NAV-PANE-EXPANDED-HEADER` where workspace chips update tabs/panes inside the drawer and pane pills jump + collapse), live metadata card, explicit **Focus on Desktop** (`pane.focus`), and `PaneTerminalBuilder? paneBodyBuilder` hook for Spec 3 `TRM`.
  - Implement `pane.read` (`source: recent_unwrapped`, `format: text`, `lines: 20`, `strip_ansi: true`) with `(readSeq, machineId, paneId, connectionGeneration)` ownership check, `FormatException` -> `NAV-PANE-PREVIEW-ERROR`, trailing refresh queue, manual **Refresh**, single global targeted pane stream lifecycle (`openPaneSubscription` with `replacesGeneration` on same-machine switch, explicit close on cross-machine switch, close on dispose/covered route/disconnect/`AppLifecycleState.paused`/`detached`, post-await stale open cleanup, re-open on return/resume/resync), and `500ms` debounced auto-refresh.
  - Wire `SessionStoreController` inside `MyApp._bootstrap()` **before** `machineController.initialize()` (`bufferUntilSyncComplete: true`), enable launch routing (`/session` when `>= 1` machine and stores unblocked, `/machines` when `0` machines or storage blocked), and switch `MachinesScreen`'s `onOpenConnectedMachine` to `/session` focused on that machine.
- **Temporary restrictions**:
  - Renders plain-text 20-line recent output preview only; full ANSI SGR color rendering, Readable/Raw toggle, clickable URLs, `ask` composer, and terminal key bar are delivered in Spec 3 (`TRM`).
- **Acceptance**:
  - **Automated PR gate** (required before squash-merge):
    - Widget tests verify all **17 UI states** (`NAV-HOME-EXPANDED`, `NAV-HOME-COMPACT`, `NAV-HOME-DISCONNECTED`, `NAV-HOME-SYNCING`, `NAV-HOME-STALE`, `NAV-HOME-EMPTY`, `NAV-HOME-SYNC-ERROR`, `NAV-HOME-ACTION-REQUIRED`, `NAV-MACHINE-SWITCHER`, `NAV-ATTENTION-BLOCKED`, `NAV-ATTENTION-CLEAR`, `NAV-PANE-INSPECTOR`, `NAV-PANE-EXPANDED-HEADER`, `NAV-PANE-PREVIEW-LOADING`, `NAV-PANE-PREVIEW-ERROR`, `NAV-PANE-STALE`, `NAV-PANE-CLOSED`) in both Dark and Light themes, including: cold-start `MyApp` sync wiring (zero missed `SessionSyncBoundary` on startup auto-connect), launch routing precedence (`machines` blocked -> `/machines`, configured -> `/session`), `onOpenConnectedMachine` -> `/session`, auto-collapsed initial header in Pane Inspector, inline rail expansion + cross-workspace drawer selection + 1-tap sibling pane switching (`replacesGeneration` and cross-machine close verified without leaking stream slots), `pane.read` ownership discard on rapid pane switch + `FormatException` error state, `AppLifecycleState.paused` & covered-route stream close/re-open, `pane_moved` automatic inspector retargeting, `NAV-PANE-CLOSED` on `pane_closed`/endpoint edit, and `paneBodyBuilder` Spec 3 hook override.
    - AST anti-drift guard test passes (`0` raw color literals or local `ThemeData(...)` outside `design_system/`).
    - `make check` and `cd app && flutter build apk --release` pass cleanly.
  - **Owner manual device gate** (required before closing `NAV` as `done` / cutting `v0.2`):
    - Connect to a real `herdr 0.9.0` host over Tailscale SSH on device/emulator, verify live `session.snapshot` + `events.subscribe` updates across workspace/tab/pane switches, confirm `blocked` agent triage jump + 20-line preview + explicit **Focus on Desktop**, and attach Dark & Light screenshots of the core `NAV` flows to tracking issue `#17`.
- **Technical notes**:
  - Track `_activeStream` and `_openingToken` in a dedicated `PanePreviewController` so cross-machine jumps and rapid `blocked` triage transitions never leave orphan pane streams or render stale `pane.read` responses.
