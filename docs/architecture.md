# herdr-anywhere Architecture

This document defines the clean-room architecture for `herdr-anywhere`, a Flutter mobile client (iOS & Android) for [Herdr](https://herdr.dev) built against the official Herdr socket API (**protocol 22**, `herdr 0.9.0`, captured in [`docs/protocol/herdr-protocol-22.json`](protocol/herdr-protocol-22.json)).

## 1. Guiding Constraints

- **Zero host daemon:** The client speaks directly to the remote host's existing `herdr.sock` Unix domain socket over standard SSH—no companion server, HTTP proxy, or relay is installed on the host.
- **Desktop-faithful mental model:** Workspaces, linked Git worktrees, tabs, panes, and agent lifecycles match Herdr desktop 1:1, presented through mobile-first navigation and glanceable status.
- **UI thread stays unblocked:** All SSH cryptography, socket framing, NDJSON parsing, and terminal payload decoding run off the Flutter UI thread in a dedicated Dart Isolate.
- **Schema-driven protocol contract:** Wire types and methods are derived strictly from `docs/protocol/herdr-protocol-22.json`.

---

## 2. Multiplexed SSH Transport

Each configured machine owns **one persistent SSH TCP/transport session**, multiplexed into **two independent exec channels** bridged directly to the remote `herdr.sock` Unix socket (stdio ↔ Unix socket bridge via standard host utilities such as `socat` or an equivalent POSIX stdio-to-Unix-socket shim):

```text
Flutter UI Isolate
       │  Typed commands / immutable state snapshots & deltas
       ▼
Transport Isolate (per host connection pool)
       │
       ▼
Single SSH Connection (1 TCP socket, keepalive, host-key verification)
  ├── Channel 1: RPC (NDJSON request / response, string `id`)
  │     └── stdio ↔ remote herdr.sock
  └── Channel 2: Events (`events.subscribe` long-lived push stream)
        └── stdio ↔ remote herdr.sock
```

### Channel 1 — RPC Channel (NDJSON)
- Sends newline-delimited JSON requests matching `#/schemas/request`:
  - `id`: **string** correlation identifier (monotonic per-session string, e.g. `"req-1"`).
  - `method`: canonical Herdr method name (e.g. `session.snapshot`, `pane.read`, `pane.send_text`, `pane.send_keys`, `agent.prompt`, `workspace.focus`, `plugin.action.invoke`).
  - `params`: method-specific object payload.
- Demultiplexes incoming `success_response` and `error_response` frames strictly by their string `id`, supporting concurrent in-flight RPCs without head-of-line blocking across callers.
- Error responses (`error.code`, `error.message`) are surfaced as typed domain errors distinguishing recoverable transport faults from fatal auth/protocol/configuration failures.

### Channel 2 — Subscription Event Channel
- Dedicated channel issuing `events.subscribe` with the client's subscription list (`workspace.*`, `worktree.*`, `tab.*`, `pane.*`, `layout.*`).
- Keeps continuous event streaming isolated from request/response traffic so large `pane.read` payloads never stall status transitions (such as `pane_agent_status_changed` to `blocked`) and push bursts never delay interactive commands (`pane.send_keys`, `agent.send_keys`).
- Reconnection protocol: on channel or SSH drop, re-establish the SSH session, open Channel 2 (`events.subscribe`) and Channel 1 (`session.snapshot`) to atomically rehydrate authoritative state before resuming incremental event processing.

---

## 3. Dart Isolate Architecture

Mobile CPUs and fluctuating cellular radios require strict separation between I/O and UI rendering:

- **UI Isolate (Flutter):**
  - Renders widgets, handles touch gestures, manages navigation, and holds lightweight immutable view state.
  - Sends intent commands (`ConnectHost`, `FocusWorkspace`, `ReadPane`, `SendPaneInput`, `InvokePluginAction`, `PauseBackground`) over a typed `SendPort`.
- **Transport Isolate:**
  - Owns all `SSHClient` instances, key handling, channel lifecycles, keepalives, reconnect backoff, and NDJSON serialization/deserialization.
  - Coalesces high-frequency `pane_output_changed` bursts (debounced/revision-gated) so the UI isolate only receives bounded, render-ready updates for the currently visible pane.
  - Respects mobile app lifecycle (`resumed` vs. `paused`/`inactive`) by suspending active pane polling/reads when backgrounded.

---

## 4. State Model (Faithful to Herdr Desktop)

The client mirrors Herdr's canonical domain hierarchy directly from `session.snapshot` and `#/schemas/event`:

```text
HostConnection (link state: disconnected | connecting | connected | error)
 └── SessionState
      ├── Workspaces[] (WorkspaceInfo)
      │    ├── workspace_id, number, label, focused, active_tab_id
      │    ├── agent_status (idle | working | blocked | done | unknown)
      │    ├── worktree? (repo_key, repo_name, repo_root, checkout_path, is_linked_worktree)
      │    ├── tokens: Map<String, String>  (metadata reported via workspace.report_metadata)
      │    └── Tabs[] (TabInfo)
      │         ├── tab_id, label, focused, pane_count
      │         └── Panes[] (PaneInfo)
      │              ├── pane_id, terminal_id, focused, revision
      │              ├── agent, display_agent, agent_status, agent_session, state_labels
      │              ├── cwd, foreground_cwd, title, terminal_title_stripped
      │              ├── scroll (PaneScrollInfo)
      │              └── tokens: Map<String, String>  (metadata reported via pane.report_metadata)
      └── Active Selection (selected workspace, tab, pane + terminal view mode)
```

### State Synchronization Rules
1. **Snapshot hydration:** `session.snapshot` builds the baseline graph of workspaces, worktrees, tabs, and panes.
2. **Incremental updates:** Subscription events (`workspace_*`, `worktree_*`, `tab_*`, `pane_*`, `layout_updated`) patch the immutable store in place without full-tree refetches.
3. **Revision-gated pane reads:** `PaneInfo.revision` and `pane_output_changed` determine when the active pane's terminal buffer is stale and needs a `pane.read` refresh—avoiding redundant reads on idle panes.
4. **Honest freshness:** Disconnected or reconnecting hosts mark cached snapshots explicitly as stale and disable mutating actions until the live session is restored.

---

## 5. Dual Terminal Modes

Mobile screens cannot rely on a single terminal presentation: coding-agent prose is painful to pan horizontally at 120 columns, while interactive TUIs and diffs break when reflowed. `herdr-anywhere` exposes two explicit modes backed directly by Herdr's `pane.read` `ReadSource`:

| Mode | `pane.read` Parameters | Purpose |
| --- | --- | --- |
| **Readable** (default for prose/agents) | `source: "recent_unwrapped"`, `format: "text"` (or `"ansi"` for semantic color styling), bounded `lines` | Reflowed logical lines unwrapped by Herdr itself—clean vertical scrolling, readable code blocks, and effortless text selection on narrow phone screens. |
| **Raw** (viewport / TUI mode) | `source: "visible"`, `format: "ansi"`, `strip_ansi: false` | Exact visible terminal grid preserving ANSI attributes, alignment, progress bars, tables, and interactive TUI prompts (with pinch/horizontal pan and quick key bar). |

Input controls remain consistent across both modes via `pane.send_text`, `pane.send_keys`, `pane.send_input`, and `agent.prompt` / `agent.send_keys`.

---

## 6. V2 Extension Contract — `herdr-greenlight` Plugin

In V2, `herdr-anywhere` integrates with the shared **`herdr-greenlight`** plugin (running in Herdr on the host, shared between desktop and mobile) to surface **GitHub PR status, CI check health, and AI provider quotas** without introducing any mobile-only host backend.

The contract relies exclusively on official protocol 22 primitives:

1. **Discovery (`plugin.list`, `plugin.action.list`):**
   - On connect (or on demand), the client checks whether the `herdr-greenlight` plugin is installed and enabled and discovers its declared actions (e.g., refresh PRs, refresh quotas, open/re-run checks).
2. **Passive Live Telemetry (`tokens` + `workspace_metadata_updated`):**
   - `herdr-greenlight` publishes compact, namespaced status tokens onto workspaces and panes via `workspace.report_metadata` and `pane.report_metadata` (e.g. PR badge/state, CI pass/fail counts, quota utilization summary).
   - `herdr-anywhere` renders these tokens natively on workspace/pane cards and updates them in real time through `workspace_metadata_updated` and `pane_updated` events already flowing on Channel 2.
3. **Interactive Details & Actions (`plugin.action.invoke`, `plugin.pane.*`):**
   - When the user drills into a PR or quota detail view or triggers a refresh/action, the client invokes `herdr-greenlight` actions via `plugin.action.invoke` (or inspects structured output via plugin panes/logs when appropriate).
   - Graceful degradation: when `herdr-greenlight` is not installed on a host, all V2 UI surfaces stay cleanly hidden with zero protocol overhead.
