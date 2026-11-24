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

`NAV` builds on [`SSH`](SSH.md) (`v0.1`) to deliver the multi-machine live Herdr session store (`session.snapshot` + `events.subscribe` reducer), desktop-faithful mobile navigation powered by a collapsible horizontal workspace header rail, cross-machine `blocked` attention and agent activity triage, local mobile navigation with explicit **Focus on Desktop** controls, a **Pane Inspector** with an auto-collapsed expandable header and a 20-line plain-text recent output preview (`pane.read`), and V2 `PluginExtensionRegistry` + metadata `tokens` hooks. It replaces `SSH`'s temporary restriction that opening a connected machine defaults to Diagnostics: tapping a connected machine in `/machines` now opens the Live Session Shell (`/session`) focused on that machine (Diagnostics remains directly accessible via the machine card's **Diagnostics** button and the Machine Switcher), and `MyApp` enables `bufferUntilSyncComplete: true` (`SSH.md` §3.3) so `NAV`'s session store owns the `SessionSyncBoundary` handshake.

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
- `SessionStoreController` lives on the UI Isolate and subscribes to `TransportPoolController.syncBoundaries`, `TransportPoolController.events`, `TransportPoolController.stateChanges`, and `MachineShellController` profile list changes.
- Every configured machine maintains an independent `MachineSessionState` keyed by `machineId`:
  - `syncPhase`: `disconnected | syncing | live | stale | syncError`
  - `connectionGeneration`: `int` (matches `MachineTransportState.connectionGeneration` for the active connection)
  - `freshness`: `live | stale | none` (`none` before first successful sync; `live` only while `phase == connected && syncPhase == live`; `stale` whenever a previously synced snapshot exists and `phase != connected` or `syncPhase == syncing | syncError`)
  - `staleSince`: nullable UTC `DateTime` recorded when `freshness` transitions from `live` to `stale`
  - `syncError`: nullable `Object` (`HerdrRpcError`, `HerdrTransportError`, or `SessionSyncOverflowError`)
  - `snapshot`: nullable `SessionGraph` (`workspaces`, `tabs`, `panes`, `layouts`, `agents`, `focusedWorkspaceId`, `focusedTabId`, `focusedPaneId`, `exitedPaneIds`, `serverVersion`)
  - `installedPlugins`: immutable list of `InstalledPluginInfo` (populated asynchronously post-sync per §5)
- **Sync sequence** upon receiving `SessionSyncBoundary(machineId, connectionGeneration, readyForSnapshot: true)`:
  1. Discard if `machineId` no longer exists or `connectionGeneration` is older than the machine's current `MachineTransportState.connectionGeneration`.
  2. Set `syncPhase = syncing`, `syncError = null`, and if a prior `snapshot` exists, keep it visible with `freshness = stale` (no blank-screen flicker during reconnect).
  3. Execute `sendRpc(machineId, HerdrRequest(method: 'session.snapshot', params: {}), timeout: Duration(seconds: 10))` and parse `SessionSnapshot.fromResponseResult(response.result)`.
  4. Re-check `connectionGeneration` after awaiting `session.snapshot`; if superseded or disconnected, abort without mutating state.
  5. Call `completeSessionSync(machineId, connectionGeneration)`.
  6. **Overflow handling (`overflow == true`)**: `TransportIsolate` already cleared and re-armed the `256`-event ring buffer (`SSH.md` §3.3). Retry from step 3 after `250ms`, up to `3` consecutive overflow attempts (`max 4` total snapshot fetches). If overflow persists on the 4th attempt, transition to `syncPhase = syncError` (`SessionSyncOverflowError`, recoverable via manual **Resync**).
  7. **Snapshot RPC error handling**:
     - If `phase != connected` or error is `notConnected` / `disconnectedInFlight`, stop retrying and wait for the next `SessionSyncBoundary` on reconnect.
     - If `session.snapshot` fails with a retryable `HerdrTransportError` while `phase == connected` and `connectionGeneration` is still current, call `resetSessionSyncBuffer(machineId, connectionGeneration)` and retry at `1s, 2s, 4s` (max `3` retries).
     - After retries exhaust (or immediately on non-retryable `HerdrRpcError` / `HerdrTransportError`), set `syncPhase = syncError` with `syncError` recorded and expose a manual **Resync** action.
  8. On `overflow == false`: replace `snapshot` with the fresh `SessionSnapshot`, clear `exitedPaneIds`, apply all `EventReceived` frames that `completeSessionSync` flushed in order for `connectionGeneration`, set `syncPhase = live`, `freshness = live`, `staleSince = null`, and trigger the non-blocking post-sync `plugin.list` check (§5).
- **Manual Resync**: Available whenever `phase == connected && (syncPhase == syncError || syncPhase == live)`. Calls `resetSessionSyncBuffer(machineId, connectionGeneration)` and runs the sync sequence from step 2 without tearing down SSH or Channel 2.

### 2.2 Deterministic Pure Reducer (All 24 Global Events + Targeted Pane Events)
- Live `EventReceived(machineId, connectionGeneration, envelope)` messages are ignored unless `machine.connectionGeneration == connectionGeneration && syncPhase == live`.
- `SessionGraph.applyEvent(EventData data)` is a pure, deterministic reducer covering every `EventKind` in `docs/protocol/herdr-protocol-22.json`:
  - `workspace_created(workspace)`: upsert `workspace` into `workspaces` (preserve/sort by `number`, then `workspaceId` if newly added).
  - `workspace_updated(workspace)` / `workspace_metadata_updated(workspace)`: replace matching `WorkspaceInfo` by `workspaceId` (or append if absent). If `workspace_updated` changes `workspace.agentStatus` (especially entering or leaving `AgentStatus.blocked`) and child panes in that workspace do not reflect that status, trigger the debounced agent-status safeguard (§2.3).
  - `workspace_closed(workspaceId, workspace?)`: remove `workspaceId` from `workspaces`, cascade-remove all `tabs`, `panes`, `layouts`, `agents`, and `exitedPaneIds` matching `workspaceId`, and clear `focusedWorkspaceId` / `focusedTabId` / `focusedPaneId` if they belonged to `workspaceId`.
  - `workspace_renamed(workspaceId, label)`: update `label` on matching `WorkspaceInfo`.
  - `workspace_moved(workspaceId, insertIndex, workspaces)`: replace `workspaces` with the event's authoritative `workspaces` list.
  - `workspace_reordered(workspaceIds, workspaces, beforeWorkspaceId)`: replace `workspaces` with the event's authoritative `workspaces` list.
  - `workspace_focused(workspaceId)`: set `focused = (w.workspaceId == workspaceId)` across `workspaces`, set `focusedWorkspaceId = workspaceId`, and set `focusedTabId = activeTabId` of that workspace (and `focusedPaneId` to that tab's focused pane if present).
  - `worktree_created(workspace, worktree)` / `worktree_opened(workspace, worktree, alreadyOpen)`: upsert `workspace` into `workspaces`.
  - `worktree_removed(workspaceId, worktree, forced, workspace?)`: if `workspace != null`, upsert `workspace`; otherwise cascade-remove `workspaceId` identically to `workspace_closed`.
  - `tab_created(tab)`: upsert `tab` into `tabs` and increment/keep parent workspace's `tabCount` consistent if needed.
  - `tab_closed(tabId, workspaceId)`: remove `tabId` from `tabs`, cascade-remove all `panes`, `layouts`, `agents`, and `exitedPaneIds` with `tabId`, and clear `focusedTabId` / `focusedPaneId` if they matched `tabId`.
  - `tab_renamed(tabId, workspaceId, label)`: update `label` on matching `TabInfo`.
  - `tab_moved(tabId, workspaceId, insertIndex, tabs)`: replace all tabs belonging to `workspaceId` with the event's authoritative `tabs` list while preserving tabs of other workspaces.
  - `tab_focused(tabId, workspaceId)`: set `focused = (t.tabId == tabId)` for tabs in `workspaceId`, update parent `WorkspaceInfo.activeTabId = tabId`, and if `focusedWorkspaceId == workspaceId`, update `focusedTabId = tabId` and `focusedPaneId` to the focused pane in `tabId` (if any).
  - `pane_created(pane)`: upsert `pane` into `panes` and remove `pane.paneId` from `exitedPaneIds`.
  - `pane_updated(pane)`: upsert `pane` into `panes`, and synchronize any matching `AgentInfo` (`paneId == pane.paneId`) across shared fields (`agentStatus`, `agent`, `displayAgent`, `agentSession`, `cwd`, `foregroundCwd`, `title`, `terminalTitle`, `terminalTitleStripped`, `stateLabels`, `tokens`, `revision`, `focused`).
  - `pane_closed(paneId, workspaceId)`: remove `paneId` from `panes`, `agents`, and `exitedPaneIds`; clear `focusedPaneId` if it matched `paneId`.
  - `pane_exited(paneId, workspaceId)`: add `paneId` to `exitedPaneIds` (marking the pane as exited in UI metadata while keeping it inspectable until `pane_closed` or a fresh snapshot).
  - `pane_focused(paneId, workspaceId)`: set `focusedPaneId = paneId` (when `workspaceId` is focused or matching), set `focused = (p.paneId == paneId)` for panes in the same `tabId` (and across `agents` sharing `tabId`).
  - `pane_moved(previousPaneId, previousWorkspaceId, previousTabId, pane, closedTabId?, closedWorkspaceId?, createdTab?, createdWorkspace?)`: remove `previousPaneId` from `panes`/`exitedPaneIds`, cascade-close `closedTabId` / `closedWorkspaceId` if non-null, upsert `createdWorkspace` / `createdTab` if non-null, upsert `pane`, and re-key any matching `AgentInfo` from `previousPaneId` to `pane` (updating `workspaceId`, `tabId`, `paneId`, `focused`).
  - `pane_agent_detected(paneId, workspaceId, agent?, finalStatus?, released?)`:
    - If `released == true`: clear `agent` / `displayAgent` / `agentSession` on matching `PaneInfo` (preserving `finalStatus` if supplied, else `AgentStatus.idle`), and remove any matching `AgentInfo` entry for `paneId`.
    - Else (`released != true`): update `PaneInfo.agent` (when non-null) and `PaneInfo.agentStatus` (when `finalStatus != null`), and upsert/update matching `AgentInfo` for `paneId`.
  - `pane_agent_status_changed(paneId, workspaceId, agentStatus, agent?, displayAgent?, title?, stateLabels)`: update matching `PaneInfo` and `AgentInfo` fields (`agentStatus`, plus non-null `agent`, `displayAgent`, `title`, and `stateLabels` if non-empty or replaced per event payload).
  - `layout_updated(layout)`: upsert `PaneLayoutSnapshot` matching `(layout.workspaceId, layout.tabId)` in `layouts`.
- **Targeted pane subscription updates** (`PaneSubscriptionData`, received while inspecting a pane in §4.5):
  - `PaneAgentStatusChangedSubscriptionEvent`: applies identical pane/agent status updates as `pane_agent_status_changed` to the live `SessionGraph`.
  - `PaneScrollChangedEvent`: updates `PaneInfo.scroll` on the matching `paneId`.

### 2.3 Consistency & Agent-Status Drift Safeguards
- **Orphan / structural safeguard**: If any incremental event arrives for an unknown `workspaceId` or `tabId` that cannot be resolved from the event itself (e.g., `pane_created` for an unknown `tabId`, or `tab_created` for an unknown `workspaceId`), schedule a debounced (`1s`, coalesced per machine) silent `session.snapshot` reconciliation RPC (using `completeSessionSync`-free direct snapshot replacement when `syncPhase == live`, or `resetSessionSyncBuffer` + sync if `syncPhase != live`).
- **Agent-status aggregation safeguard**: Because `herdr 0.9.0` subscribes globally to `workspace.updated` and `pane.updated` (without a global `pane.agent_status_changed` subscription selector), if a `workspace_updated` event changes `WorkspaceInfo.agentStatus` (for example transitioning to or from `blocked`) and the workspace's child `PaneInfo` / `AgentInfo` records in memory do not reflect that status, schedule a debounced (`500ms`, coalesced per machine) silent `session.snapshot` reconciliation RPC so cross-machine `blocked` triage never lags behind workspace status.

### 2.4 Honest Stale & Offline Semantics
- Whenever `MachineTransportState.phase` leaves `ConnectionPhase.connected` (`disconnected`, `connecting`, `awaitingHostKey`, `awaitingAuthCheck`, `reconnecting`, `error`):
  - If `snapshot != null`, transition `syncPhase = stale`, `freshness = stale`, and record `staleSince` (preserving the original `staleSince` if already stale).
  - Cancel any pending debounce/retry sync timers for that machine.
- When a saved `MachineProfile` is deleted from `MachineRepository`, immediately remove its `MachineSessionState` from `SessionStoreController` and clear any local selection pointing to it.
- While `freshness != live`:
  - All mutating actions (**Focus on Desktop** on Workspace, Tab, and Pane) and live **Refresh Preview** (`pane.read`) are disabled (`onPressed: null`).
  - Stale machines' `blocked` agents are **excluded** from the live header `blocked` pill count so the badge always reflects actionable live machines; if stale `blocked` entries exist, they appear under a muted **Offline / Stale** section inside the Attention sheet.

### 2.5 Local Mobile Navigation State vs Explicit Desktop Focus
- Mobile navigation selection is strictly local and never invokes `workspace.focus`, `tab.focus`, or `pane.focus` automatically:
  - `activeMachineId`: currently selected machine ID on `/session`.
  - `selectedWorkspaceIdByMachine`: `Map<String, String>`
  - `selectedTabIdByWorkspace`: `Map<(String machineId, String workspaceId), String>`
- **Initial selection & survival rules**:
  - When a machine reaches `syncPhase == live` and has no valid `selectedWorkspaceId`: pick `snapshot.focusedWorkspaceId` if present in `workspaces`, else `workspaces.firstOrNull?.workspaceId`.
  - When selecting a workspace with no valid `selectedTabId`: pick `workspace.activeTabId` if present in that workspace's `tabs`, else the focused tab in that workspace, else the first tab in that workspace.
  - When the active machine's selected workspace or tab closes, fall back automatically to the desktop-focused workspace/tab, else the first remaining item, else `null` (`NAV-HOME-EMPTY`).
  - When an inspected pane closes while `/machines/:id/panes/:paneId` is open, keep the route mounted in `NAV-PANE-CLOSED` state rather than popping abruptly, offering a clear **Back to Workspace** button.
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
- `HerdrRailChip`: selectable horizontal pill/card primitive (`minHeight: 48dp`, `radiusControl` / `radiusCard`, `accent` border when mobile-selected, optional `HerdrTone` status dot, optional trailing `Desktop` indicator).
- `HerdrTokenPill`: compact read-only metadata badge (`surfaceElevated` background, `border` 1px outline, `radiusPill`, `monoBody` / `11sp` label) for `worktree`, `tokens`, and `state_labels`.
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
  - **Expanded mode (`NAV-HOME-EXPANDED`)**: Horizontal scrollable `ListView` of compact workspace cards (`minWidth: 168dp`, `maxWidth: 224dp`, `>= 48dp` tappable area) displaying:
    - `#<number>` + `label`, desktop-focused badge (`Desktop`) when `focused == true`, `HerdrStatusPill` for `agentStatus`, summary of named agents in the workspace (e.g., `"claude · codex"` or `"2 panes"`), worktree badge (if `worktree != null`), and up to `2` `tokens` pills (`+N` if more).
    - Active mobile-selected workspace uses `2px` `accent` border and `surfaceElevated` highlight.
  - **Compact mode (`NAV-HOME-COMPACT`)**: Single `48dp`-tall horizontal scrollable strip of slim `HerdrRailChip` pills (`#1 api ●`, `#2 web ●`, `#3 infra`), maximizing vertical body height for tabs and panes.
- **Active Machine / Sync / Action Banners (above Workspace Body when applicable)**:
  - `NAV-HOME-ACTION-REQUIRED`: When any background/auto-connecting machine is in `awaitingHostKey` or `awaitingAuthCheck`, render a non-modal `warn` `HerdrBanner` (*"Security action required on <machineName>"*) with **Resolve** CTA opening the existing `SSH` modal (`TOFU-FIRST-USE`, `TOFU-MISMATCH`, or `AUTH-CHECK`).
  - `NAV-HOME-SYNCING`: Compact `warn` inline banner (*"Syncing live session..."*) while `syncPhase == syncing` (keeping stale snapshot visible below if one exists).
  - `NAV-HOME-STALE`: `warn`/`danger` `HerdrBanner` (*"Offline — showing stale snapshot from <time>. Reconnecting..."* or error summary) with **Retry Now** / **Diagnostics** actions.
  - `NAV-HOME-SYNC-ERROR`: `danger` `HerdrBanner` (*"Failed to sync session snapshot"*) with **Resync** and **Diagnostics** actions.
- **Workspace Body**:
  - **Workspace Context Strip**: Workspace `#number label`, full worktree info (`repoName • checkoutBasename` + linked indicator), up to `4` `WorkspaceInfo.tokens` pills, and **Focus on Desktop** action (`workspace.focus`, disabled when `freshness != live`).
  - **Horizontal Tab Strip**: Scrollable `48dp`-tall `HerdrRailChip` pills for each `TabInfo` in the selected workspace (`#<number> <label>`, `agentStatus` dot, `<paneCount>`, subtle `Desktop` indicator when `tab.focused == true`), plus a **Focus Tab** button when the selected tab is not focused on desktop (or when `tabCount > 1`).
  - **Panes & Named Agents List**: Vertical list of `HerdrCard` items for every `PaneInfo` in the selected tab (joined with `AgentInfo`), showing:
    - Desktop agent/pane name (§3), `HerdrStatusPill` (`Blocked` / `Working` / `Done` / `Idle` / `Unknown`), `Exited` neutral pill if `isExited == true`, `Desktop` badge if `pane.focused == true`.
    - `state_labels` badges (when non-empty), `agent_session` summary (`agentSession.source` / `kind`), `foregroundCwd ?? cwd` compact path, `terminalTitleStripped ?? title`, and up to `3` `PaneInfo.tokens` pills.
    - Whole-card tap (`>= 48dp` target) navigates to `/machines/:id/panes/:paneId` (Pane Inspector).
    - Explicit **Focus on Desktop** secondary button (`>= 48x48dp`) executing `pane.focus`.
  - **Empty State (`NAV-HOME-EMPTY`)**: When a synced machine has `0` workspaces or the selected tab has `0` panes, displays a clean centered `HerdrCard` explaining the empty state and offering **Resync**.

### 4.3 Machine Switcher & V2 Plugin Extension Sheet (`NAV-MACHINE-SWITCHER`)
- Triggered from the header's Machine Switcher Pill. Uses `HerdrBottomSheet`:
  - Lists every saved `MachineProfile`: `name`, `username@host:22`, `HerdrStatusPill` (connection + sync phase), live `blocked` / `working` agent counts when `freshness == live`, and active checkmark on `activeMachineId`.
  - Tapping a machine switches `activeMachineId` and closes the sheet (if the machine is in `awaitingHostKey` or `awaitingAuthCheck`, tapping its **Resolve** button opens the `SSH` security modal).
  - Each row includes a `>= 48x48dp` **Diagnostics** icon/button opening `/machines/:id/diagnostics`.
  - Footer **Manage Machines** button navigates to `/machines`.
  - **V2 `PluginExtensionRegistry` section**: Queries `PluginExtensionRegistry.registeredExtensions` matched against `activeMachine.installedPlugins` (`enabled == true`). In V1 (0 registered extensions), this section is **not rendered** (zero empty UI chrome).

### 4.4 Cross-Machine Attention & Activity Triage Sheet (`NAV-ATTENTION-BLOCKED`, `NAV-ATTENTION-CLEAR`)
- Triggered from the header's Attention & Activity Pill. Uses `HerdrBottomSheet`:
  - `HerdrSegmentedFilter` row: `All (<n>)`, `Blocked (<n>)`, `Working (<n>)`, `Done (<n>)`.
  - **Needs Attention (`blocked`)** section pinned first whenever live `blocked` agents exist across any connected machine:
    - Deterministic sort order: `AgentInfo.stateChangeSeq` descending, then `machine.name` ascending, `workspace.number` ascending, `tab.number` ascending, `pane.paneId` ascending.
    - Each row displays: `machine.name`, `#<wsNum> <wsLabel> › #<tabNum> <tabLabel>`, desktop agent name, `Blocked` (`danger`) pill, `state_labels`, and `1-tap` jump directly to `/machines/:machineId/panes/:paneId` (closing the sheet and updating `activeMachineId`, `selectedWorkspaceId`, and `selectedTabId` to match).
  - **Live Activity** section below showing `working`, `done`, and `idle` agents across connected machines (filtered by the selected chip), each also 1-tap jumpable to its Pane Inspector.
  - **Empty / Clear State (`NAV-ATTENTION-CLEAR`)**: When `blockedCount == 0` and no agents match the selected filter (or all agents are idle/clear), renders an explicit `"All clear — no blocked agents"` banner/empty card while keeping live `working`/`done` agents accessible under `All`.
  - **Offline / Stale Section**: When disconnected/stale machines retain cached `blocked` agents, renders them in a muted footer group labeled `"Offline / Stale"` with the machine's stale badge so the user never confuses cached state with live alerts.

### 4.5 Pane Inspector & 20-Line Plain-Text Preview (`/machines/:id/panes/:paneId`)
- **Auto-Collapsed 48dp Header (`NAV-PANE-INSPECTOR`)**:
  - Entering Pane Inspector always starts with the workspace rail **auto-collapsed** into a single `48dp` top bar so the pane metadata and output preview get maximum vertical screen space:
    - Left: `‹` Back button (`>= 48x48dp`) returning to `/session`.
    - Center: Compact 2-line or single-line title `#<wsNum> <wsLabel> · <agentName>` + `HerdrTone` status dot (and `Stale` / `Closed` indicator when applicable).
    - Right: Compact global `<N> blocked` badge (when live `blockedCount > 0`, tapping opens Attention sheet) + `▾` **Expand Rail Toggle** (`>= 48x48dp`).
- **Inline Expandable Header Rail (`NAV-PANE-EXPANDED-HEADER`)**:
  - Tapping `▾` expands an inline panel directly below the `48dp` header showing:
    1. The Horizontal Workspace Rail (switching workspace updates the quick Tab/Pane pills inside the drawer without leaving Pane Inspector until a pane is picked, or lets the user tap **Open Workspace** to return to `/session` on that workspace).
    2. Quick Tab & Pane pills for the selected workspace so the user can switch to any sibling pane in 1 tap (`NAV-PANE-INSPECTOR` re-targets to the new `paneId` and auto-collapses the drawer).
  - Tapping `▴` (or tapping outside the drawer scrim) collapses the rail back to the 48dp header.
- **Pane Metadata & Desktop Focus Card**:
  - Displays desktop agent name, `HerdrStatusPill` (`Blocked`/`Working`/`Done`/`Idle`/`Unknown`), `Exited` badge if `isExited`, `state_labels`, machine name + `#<wsNum> <wsLabel> › #<tabNum> <tabLabel>` (+ worktree if present), `foregroundCwd ?? cwd`, `terminalTitleStripped ?? title`, `agentSession`, `PaneInfo.tokens`, `revision`, `scroll` summary (`offsetFromBottom / maxOffsetFromBottom`), and **Focus on Desktop** (`pane.focus`, disabled when `freshness != live` or closed).
- **20-Line Plain-Text Recent Output Preview**:
  - When `freshness == live` and pane exists:
    - Fetches `HerdrRequest(method: 'pane.read', params: {'pane_id': paneId, 'source': 'recent_unwrapped', 'format': 'text', 'lines': 20, 'strip_ansi': true})` and parses `PaneReadResult.fromResponseResult`.
    - Renders output inside `HerdrMonoBox` (selectable monospace text) with a footer bar showing `revision`, `truncated ? 'Showing last 20 lines' : 'End of buffer'`, and a `>= 48x48dp` **Refresh** button.
    - Opens 1 targeted pane subscription via `TransportPoolController.openPaneSubscription(machineId, [PaneAgentStatusChangedSubscription(paneId: paneId), PaneScrollChangedSubscription(paneId: paneId)], replacesGeneration: previousStreamGeneration)` while the route is mounted, live, and foregrounded (`AppLifecycleState.resumed`). Closes the stream immediately on route dispose, switching to another pane (`replacesGeneration` or explicit close), disconnect, or `AppLifecycleState.paused`.
    - **Auto-refresh**: Whenever `PaneInfo.revision` increases (via `pane_updated` / `session.snapshot`) or a targeted stream event arrives, schedules a debounced (`500ms`) `pane.read` refresh (skipping overlapping in-flight reads and pausing when backgrounded or non-live).
  - **States**:
    - `NAV-PANE-PREVIEW-LOADING`: Initial `pane.read` loading state with metadata card already rendered from `SessionGraph`.
    - Empty output (`text.trim().isEmpty`): Renders `"No recent output yet"` inside the preview container.
    - `NAV-PANE-PREVIEW-ERROR`: Inline `danger` `HerdrBanner` with error message and **Retry** button (if `HerdrRpcError.code` indicates the pane no longer exists, e.g. `pane_not_found`, transition to `NAV-PANE-CLOSED`).
    - `NAV-PANE-STALE`: When machine goes offline/reconnecting, retains last fetched preview text (if any) under a `warn` stale banner with **Refresh** disabled and **Retry Connection** / **Diagnostics** link.
    - `NAV-PANE-CLOSED`: When `pane_closed` arrives (or `paneId` is missing from snapshot), displays a `neutral`/`warn` banner (*"This pane was closed on the host"*), disables **Focus on Desktop** and **Refresh**, closes any targeted pane stream, and offers **Back to Workspace**.
- **Spec 3 (`TRM`) Handoff Hook**:
  - `PaneInspectorScreen` accepts an optional `PaneTerminalBuilder? paneBodyBuilder` hook (and `MyApp` exposes it cleanly). When `null` (`NAV` default), it renders the metadata + 20-line plain-text preview body; when Spec 3 supplies `paneBodyBuilder`, Spec 3 renders the Readable/Raw ANSI terminal, `ask` composer, and key bar inside `NAV`'s auto-collapsed header & expandable rail shell.

## 5. V2 Architectural Hooks (`PluginExtensionRegistry` & Metadata Tokens)

- Define `PluginExtension` (abstract interface: `String get pluginId`, `String get displayName`, `Widget buildView(BuildContext context, PluginExtensionContext extensionContext)`) and `PluginExtensionRegistry` (in-memory registry keyed by `pluginId`) in `app/lib/src/session/`.
- **Passive plugin discovery**: Once per `connectionGeneration`, immediately after `CompleteSessionSync` succeeds (`syncPhase == live`), `SessionStoreController` issues a non-blocking `HerdrRequest(method: 'plugin.list', params: {})` and stores parsed `InstalledPluginInfo` entries on `MachineSessionState.installedPlugins`.
  - Errors (e.g., older server or RPC timeout) are logged at debug level and **never** alter `syncPhase`, `freshness`, or show an error banner to the user.
  - Only enabled host plugins (`plugin.enabled == true`) whose `pluginId` matches a registered `PluginExtension` in `PluginExtensionRegistry` appear in `NAV-MACHINE-SWITCHER`.

---

## Plans

### NAV-P1: Multi-Machine Session Store, Event Reducer & SessionSyncBoundary Coordinator
- **Scope**:
  - Implement pure-Dart immutable `SessionGraph`, `MachineSessionState`, `SessionFreshness`, `PanePresentation` (name precedence, tone mapping, compact path formatting, deterministic sorted tokens), and `PluginExtensionRegistry` models in `app/lib/src/session/` (no Flutter widget imports so unit tests run fast and headless).
  - Implement `SessionStoreController` coordinating `TransportPoolController.syncBoundaries`, `completeSessionSync`, `resetSessionSyncBuffer`, `events`, `paneSubscriptionEvents`, `stateChanges`, overflow retries (max `3` retries at `250ms`), snapshot error retries (`1s, 2s, 4s`), manual **Resync**, orphan & `workspace_updated` agent-status drift debounced reconciliation, stale/offline retention, machine profile deletion eviction, local mobile selection + survival fallbacks, explicit `workspace.focus` / `tab.focus` / `pane.focus` actions (never replaying `isOutcomeUnknown == true`), and passive `plugin.list` discovery.
  - Implement the complete pure reducer covering all `24` subscribed global `EventKind` variants plus `pane.agent_status_changed` / `pane.scroll_changed` targeted stream events.
- **Prototype**:
  - **Before** finalizing `NAV-P1`'s drift-safeguard assumptions, run a focused spike against the mock `herdr 0.9.0` simulator (and opt-in `HERDR_LIVE_SOCKET_PATH` check against real `herdr 0.9.0` if available locally):
    1. Verify whether `herdr 0.9.0` emits `pane.updated` or only `workspace.updated` on agent status transitions under the 24 global selectors (`SSH.md` §3.3), confirming our `workspace_updated` agent-status reconciliation safeguard keeps `blocked` counts accurate in both cases.
    2. Verify `SessionSyncBoundary` + `session.snapshot` + `completeSessionSync` flush ordering and `overflow: true` re-arming with zero dropped or duplicated events under burst traffic.
  - **Pass criteria**: Automated simulator tests pass checks 1–2 deterministically in `flutter test`; any live `HERDR_LIVE_SOCKET_PATH` findings are recorded in PR notes. **Fail fallback**: If `herdr 0.9.0` requires a different RPC to reconcile child agent statuses reliably, adjust the reconciliation RPC (e.g. `session.snapshot` vs `agent.list` + `pane.list`) before finalizing `NAV-P1`.
- **Temporary restrictions**:
  - No new design-system widgets or `/session` / Pane Inspector UI screens yet (delivered in `NAV-P2`, `NAV-P3`, and `NAV-P4`).
- **Acceptance**:
  - Pure-Dart unit tests verify: `SessionSyncBoundary` happy path, `overflow: true` retry & `overflowExhausted` error, retryable snapshot failure with `resetSessionSyncBuffer`, `connectionGeneration` staleness discard, all `24` global event reducer transitions (including `workspace_closed`/`tab_closed`/`pane_closed` cascades, `pane_moved` cross-workspace re-keying, `pane_agent_detected` `released: true`, `tab_moved`, `workspace_reordered`), orphan & `workspace_updated` drift reconciliation, stale retention on disconnect, machine deletion eviction, name precedence (all 7 fallbacks), and `*.focus` non-replay on `isOutcomeUnknown == true`.
  - `make check` (`dart format`, `flutter analyze --fatal-infos`, `flutter test`) passes cleanly.
- **Technical notes**:
  - Keep `app/lib/src/session/` free of direct `material_ui` UI dependencies (depend only on `package:herdr_anywhere/src/protocol/`, `models/`, and `transport/`) so `NAV-P1` stays cleanly decoupled and testable without widget pumps.
  - Ensure `SSH.md`'s existing `bufferUntilSyncComplete: false` unit/widget tests in `MachineShellController` continue passing with explicit parameter override.

### NAV-P2: Navigation Design-System Primitives & Collapsible Horizontal Chrome
- **Scope**:
  - Add `HerdrRailChip`, `HerdrTokenPill`, `HerdrBottomSheet`, and `HerdrSegmentedFilter` to `app/lib/src/design_system/` using `HerdrThemeTokens` and `package:material_ui/material_ui.dart` (`>= 48x48dp` interactive hit boxes on every tappable control, WCAG AA contrast in Dark and Light themes).
  - Implement reusable navigation chrome widgets (`SessionHeaderBar`, `WorkspaceHorizontalRail` supporting Expanded and Compact modes, `TabHorizontalStrip`, `AttentionSummaryPill`, and `WorktreeTokenBadges`) in `app/lib/src/navigation/` using strictly `app/lib/src/design_system/` primitives and allowed structural widgets (`SSH.md` §7.0).
- **Temporary restrictions**:
  - Not yet wired as the root `/session` screen or `MachinesScreen` connected-machine destination (wired in `NAV-P3`).
- **Acceptance**:
  - Widget tests verify `HerdrRailChip`, `HerdrTokenPill`, `HerdrBottomSheet`, `HerdrSegmentedFilter`, `SessionHeaderBar`, and `WorkspaceHorizontalRail` (Expanded + Compact toggle) in both Dark and Light themes, including `>= 48x48dp` interactive hit-box measurements, `tokens` truncation/overflow (`+N`), and zero rendering of empty plugin/token slots.
  - AST anti-drift static guard test passes (`0` raw colors or local `ThemeData` outside `design_system/`).
  - `make check` passes cleanly.
- **Technical notes**:
  - Export new primitives from `app/lib/src/design_system/design_system.dart`.
  - Keep `WorkspaceHorizontalRail` pure/stateless-friendly (taking `List<WorkspaceInfo>`, `selectedWorkspaceId`, `isExpanded`, callbacks) so it is reused identically in `/session` (`NAV-P3`) and the inline expandable header drawer of Pane Inspector (`NAV-P4`).

### NAV-P3: Live Session Shell, Machine Switcher & Cross-Machine Attention Triage UI
- **Scope**:
  - Wire `SessionStoreController` into `MyApp` (`bufferUntilSyncComplete: true` by default) and `MachineShellController` (`onOpenConnectedMachine` navigating to `/session` focused on that machine, while card footer **Diagnostics** continues opening `/machines/:id/diagnostics`).
  - Configure app launch routing: `/session` when `>= 1` machine exists and stores are unblocked; `/machines` when `0` machines or storage is blocked.
  - Implement `SessionShellScreen` (`/session` covering `NAV-HOME-EXPANDED`, `NAV-HOME-COMPACT`, `NAV-HOME-SYNCING`, `NAV-HOME-STALE`, `NAV-HOME-EMPTY`, `NAV-HOME-SYNC-ERROR`, `NAV-HOME-ACTION-REQUIRED`), `MachineSwitcherSheet` (`NAV-MACHINE-SWITCHER`, including V2 `PluginExtensionRegistry` dynamic section hidden when empty), and `AttentionTriageSheet` (`NAV-ATTENTION-BLOCKED`, `NAV-ATTENTION-CLEAR`, including cross-machine `blocked` pinning, `All`/`Blocked`/`Working`/`Done` filters, and `Offline / Stale` section).
  - Wire workspace/tab **Focus on Desktop** actions and pane **Focus on Desktop** button.
- **Temporary restrictions**:
  - Tapping a pane card or an Attention triage item triggers an injectable `onOpenPane(machineId, paneId)` callback (Pane Inspector screen & route `/machines/:id/panes/:paneId` are delivered in `NAV-P4`, avoiding any throwaway placeholder screen).
- **Acceptance**:
  - Widget tests verify `NAV-HOME-EXPANDED`, `NAV-HOME-COMPACT`, `NAV-HOME-SYNCING`, `NAV-HOME-STALE`, `NAV-HOME-EMPTY`, `NAV-HOME-SYNC-ERROR`, `NAV-HOME-ACTION-REQUIRED`, `NAV-MACHINE-SWITCHER`, `NAV-ATTENTION-BLOCKED`, and `NAV-ATTENTION-CLEAR` in both Dark and Light themes, including: launch routing precedence (`machines` blocked -> `/machines`, configured -> `/session`), `onOpenConnectedMachine` -> `/session`, local browsing emitting zero `*.focus` RPCs, explicit **Focus on Desktop** emitting `workspace.focus` / `tab.focus` / `pane.focus` and disabling when stale, 1-tap `NAV-HOME-ACTION-REQUIRED` opening `SSH` security modal, V2 `PluginExtensionRegistry` hidden when empty and shown when registered, and `SSH` regression tests remaining green.
  - AST anti-drift test and `make check` pass cleanly.
- **Technical notes**:
  - Expose `SessionStoreController` cleanly in `MyApp` for deterministic widget tests with fake `TransportPoolController`.

### NAV-P4: Pane Inspector, Auto-Collapsed Header, Targeted Pane Stream & Plain-Text Recent Preview
- **Scope**:
  - Implement `PaneInspectorScreen` and route `/machines/:id/panes/:paneId` (`NAV-PANE-INSPECTOR`, `NAV-PANE-EXPANDED-HEADER`, `NAV-PANE-PREVIEW-LOADING`, `NAV-PANE-PREVIEW-ERROR`, `NAV-PANE-STALE`, `NAV-PANE-CLOSED`), wired as the default `onOpenPane` destination from `SessionShellScreen` and `AttentionTriageSheet`.
  - Implement auto-collapsed `48dp` header with inline expandable `WorkspaceHorizontalRail` + quick Tab/Pane picker (`NAV-PANE-EXPANDED-HEADER`), live metadata card (`agentStatus`, `state_labels`, worktree, CWD, `terminalTitleStripped`, `agentSession`, `tokens`, `revision`, `scroll`), explicit **Focus on Desktop** (`pane.focus`), and `PaneTerminalBuilder? paneBodyBuilder` hook for Spec 3 `TRM`.
  - Implement `pane.read` (`source: recent_unwrapped`, `format: text`, `lines: 20`, `strip_ansi: true`) preview fetcher, manual **Refresh**, targeted pane subscription lifecycle (`openPaneSubscription` with `replacesGeneration` on pane switch, closed on dispose/disconnect/`AppLifecycleState.paused`), and `500ms` debounced revision/event-driven auto-refresh.
- **Temporary restrictions**:
  - Renders plain-text 20-line recent output preview only; full ANSI SGR color rendering, Readable/Raw toggle, clickable URLs, `ask` composer, and terminal key bar are delivered in Spec 3 (`TRM`).
- **Acceptance**:
  - **Automated PR gate** (required before squash-merge):
    - Widget tests verify all **16 UI states** (`NAV-HOME-EXPANDED` through `NAV-PANE-CLOSED`) in both Dark and Light themes, including: auto-collapsed initial header in Pane Inspector, inline rail expansion + 1-tap sibling pane switching (`replacesGeneration` verified without leaking stream slots), `pane.read` parameter verification (`recent_unwrapped`, `text`, `20`, `strip_ansi: true`), debounced revision auto-refresh, `AppLifecycleState.paused` closing targeted pane streams, `NAV-PANE-CLOSED` survival on `pane_closed`, and `paneBodyBuilder` Spec 3 hook override.
    - AST anti-drift guard test passes (`0` raw color literals or local `ThemeData(...)` outside `design_system/`).
    - `make check` and `cd app && flutter build apk --release` pass cleanly.
  - **Owner manual device gate** (required before closing `NAV` as `done` / cutting `v0.2`):
    - Connect to a real `herdr 0.9.0` host over Tailscale SSH on device/emulator, verify live `session.snapshot` + `events.subscribe` updates across workspace/tab/pane switches, confirm `blocked` agent triage jump + 20-line preview + explicit **Focus on Desktop**, and attach Dark & Light screenshots of the core `NAV` flows to tracking issue.
- **Technical notes**:
  - Ensure `replacesGeneration` is tracked across pane switches inside `PaneInspectorScreen` (or a dedicated `PanePreviewController`) so `TransportIsolate`'s `max 2` concurrent pane stream limit is never violated when jumping rapidly between `blocked` panes.
