---
code: TRM
status: draft
version: v0.4
created: 2026-11-30
builds-on: NAV
tracking: "#31"
owner: cr0cK
---

# herdr-anywhere — TRM specification

`TRM` builds on [`NAV`](NAV.md) (`v0.2`, including `NAV-P6` 3-tier ergonomics, framed workspace cards, leading `.dot` status encoding, and direct-action decluttering), [`AUT`](AUT.md) (`v0.3`, classic OpenSSH auth & `EndpointKey.keyId` isolation), and [`SSH`](SSH.md) (`v0.1`) to deliver interactive mobile terminal rendering and user input for `herdr-anywhere`, derived strictly from [`docs/protocol/herdr-protocol-22.json`](../protocol/herdr-protocol-22.json) (`herdr 0.9.0`). It replaces `NAV`'s standalone 20-line plain-text preview by plugging into `MyApp` and `FeedShellScreen`'s `paneBodyBuilder` and `terminalHeaderActionsBuilder` (`MyApp.paneHeaderActionsBuilder`) hooks (`PaneTerminalSlotArgs`) once `TRM-P4` wires the defaults in `MyApp`, delivering full ANSI SGR parsing off the UI thread (`TransportIsolate`), dual **Readable (default)** vs **Raw TUI (`RAW` toggle)** terminal views with scrollback pagination and tail-lock, inline Portrait quick-reply approvals, a full-featured input dock (composer with `↵` / `NO ↵`, contextual quick-reply chips with leading `[↑]` `[↓]` `[Enter]` interview navigation for `blocked` agents, and collapsible `[KEYS ▸]` drawer), text selection/copy and clickable URLs, and the **`[ACT ▸]`** top-anchored action sheet (`tab.rename`, `plugin.action.list` / `plugin.action.invoke`, copy visible output, and terminal text size).

## 1. Scope, `builds-on: NAV` Continuity & Explicit Boundaries

- **Continuity with `NAV` (`v0.2` + `NAV-P6`), `AUT` (`v0.3`) & `SSH` (`v0.1`)**:
  - Preserves every `SSH` §1–§6 transport, TOFU/Tailscale `check`, 6-slot RPC concurrency pool (`maxPassiveRpcs = 5` reserving 1 priority interactive slot), and fail-closed storage contract.
  - Preserves every `AUT` auth mode, credential storage-block guard, and extended `EndpointKey` (`host`, `port`, `username`, `authMode`, `sessionName`, `customSocketPath`, `keyId`).
  - Preserves every `NAV` §1–§5 contract: 3-entity projection (`Workspaces`, `Agents`, `Shells`), framed `HerdrWorkspaceGroup` cards (`1px borderStrong`, chip-free `36dp`/`32dp` `HerdrWorkspaceHeader`), leading `6×6dp` `.dot` status encoding (zero `3px` `border-left` status rails on rows or headers), verbatim `TabInfo.label` titles, `HerdrAgentIcon` (Agents only), `PaneStreamCoordinator` (`max 2` concurrent targeted streams per machine), Portrait 2-view `Liste ↔ Fullscreen` flow (including 2-finger horizontal swipe and `.acc-hdr` drag gestures, omitting redundant `⤡` exit buttons wherever `‹ AGENTS`/`‹ SHELLS`/`‹ RAIL` is present), Landscape/Tablet adaptive stage headers (`32dp` / `40dp`), `HerdrTopSheet` overlay mechanics, `NAV` §4.0 `v0.2` 3-tier heights & `0px` CLI design system, AST anti-drift guard (`anti_drift_guard_test.dart`), `design_system_boundary_test.dart`, and `pure_dart_import_test.dart`.
  - **Global UI vocabulary bans (`NAV.md` §3, `docs/specs/README.md`)**:
    - Never render **`READ`**, **`READ ›`**, or **`DIAG`** anywhere in the UI. Terminal headers expose strictly a single binary **`RAW`** toggle (`OFF` neutral outline = readable unwrapped mode; `ON` solid accent = Raw TUI visible-grid mode, keeping the pane's true status chip `BLK`/`RUN`/`OK`/`IDL`/`CLOSED` on the left). Recovery/host routes use **Host Details** / `DETAILS ›`.
  - **`NAV` ownership retained**: `FeedShellScreen` continues to own `.acc-hdr`, `FeedStageHeader`, `LAND-TERM-FULL` topbar summary, `PaneStreamCoordinator`, and `TERM-PANE-CLOSED` (`ClosedPaneTombstone`). `NAV` renders `TERM-PANE-CLOSED` directly without calling `paneBodyBuilder` or `terminalHeaderActionsBuilder`.
  - **Standalone `NAV` preview fallback preserved**: While `paneBodyBuilder == null` (and for existing `NAV` standalone tests passing `paneBodyBuilder: null`), `NAV`'s 20-line `FeedPanePreviewBody` remains intact; once `TRM-P4` sets the default `TRM` builders in `MyApp`, production launches render `TRM` across Portrait inline accordions, Portrait Fullscreen, Landscape (`LAND-FEED-SPLIT`, `LAND-TERM-FULL`), and Tablet (`TAB-MASTER-DETAIL`, `TAB-DUAL-TERM`).
- **Explicitly out of scope in `TRM`**:
  - **Live character-by-character PTY typing mode**: Excluded—all text and keystrokes are sent via explicit composer `SEND` (`↵` / `NO ↵`), quick-reply chips, or `[KEYS ▸]` buttons (never streaming raw mobile IME keystrokes directly to the PTY).
  - **Desktop remote focus (`workspace.focus`, `tab.focus`, `pane.focus`)**: Excluded per `NAV` §1.
  - **Workspace, worktree, tab, or pane structure mutations** (`workspace.*`, `worktree.*`, `tab.create`, `tab.move`, `tab.close`, `agent.start`, `pane.split`, `pane.swap`, `pane.move`, `pane.zoom`, `pane.resize`, `pane.close`): Excluded (deferred to a future workspace-management spec; note `tab.rename` IS included inside `[ACT ▸]`).
  - **Terminal inline graphics (`pane.graphics.*`), remote mouse/right-click (`pane.input.set`), and server-side copy mode (`pane.copy_motion`, `pane.copy_search`)**: Excluded.
  - **V2 `herdr-greenlight` quota gauges & live PR feed** (Spec 4; `TRM` surfaces generic host-registered `plugin.action.list` / `plugin.action.invoke` actions inside `[ACT ▸]`).
  - **Persistent on-device disk caching** of terminal transcripts, view mode overrides, text sizes, or unsent drafts: Strictly in-memory for the active app session (never persisted to `SharedPreferences` or `flutter_secure_storage`).

## 2. Pure-Dart ANSI SGR Parser, Design-System Palette & Isolate Pipeline

### 2.1 Pure-Dart Terminal Models & ANSI Parser (`app/lib/src/terminal/`)
- **Strict layer isolation**: `app/lib/src/terminal/` is pure Dart (`dart:async`, `dart:convert`, `dart:math`, `dart:typed_data` only — zero `dart:ui`, `package:flutter`, or `package:material_ui` imports), enforced by extending `pure_dart_import_test.dart` to cover `lib/src/terminal/` and allow `src/terminal/` imports from `src/transport/`.
- **Canonical immutable models**:
  - `AnsiColor`: sealed symbolic value (`AnsiIndexedColor(int index)` for `0..255`, `AnsiRgbColor(int r, int g, int b)` for 24-bit truecolor) — stores zero concrete `Color(...)` instances.
  - `AnsiStyle`: immutable (`AnsiColor? fg`, `AnsiColor? bg`, `bool bold`, `bool dim`, `bool italic`, `bool underline`, `bool inverse`, `bool strikethrough`).
  - `AnsiSpan`: immutable (`String text`, `AnsiStyle style`, `String? linkUrl` — populated only for valid `http://` or `https://` URIs).
  - `AnsiLine`: immutable (`List<AnsiSpan> spans`, `String plainText`, `bool truncated` when exceeding the line-length cap).
  - `AnsiDocument`: immutable (`List<AnsiLine> lines`, `String plainText`, `bool truncatedFromCap` when clamped by client line cap).
- **Escape sequence handling (`AnsiParser.parse(String rawText, {required TerminalViewMode mode})`)**:
  - **CSI SGR (`ESC [ ... m`)**: Supports empty/`0` reset, `1` bold, `2` dim, `3` italic, `4` underline, `7` inverse, `9` strikethrough, `22` reset bold+dim, `23` reset italic, `24` reset underline, `27` reset inverse, `29` reset strikethrough, standard foreground `30..37`, default foreground `39`, standard background `40..47`, default background `49`, bright foreground `90..97`, bright background `100..107`, 256-color `38;5;n` / `48;5;n`, and 24-bit truecolor `38;2;r;g;b` / `48;2;r;g;b`, including ISO-8613-6 colon (`:`) sub-parameter variants (`38:5:n`, `38:2::r:g:b`, `38:2:r:g:b`). Out-of-range indices or malformed SGR sequences are safely ignored without throwing.
  - **OSC 8 hyperlinks**: Parses `ESC ] 8 ; params ; uri ST` (terminated by `BEL` `\x07` or `ESC \`) and applies `linkUrl` to enclosed spans **only** when `Uri.tryParse(uri)` resolves to `http` or `https` (non-`http`/`https` schemes such as `file://` or `javascript:` strip link interactivity and render plain styled text). Empty URI closes the active hyperlink.
  - **Plain-text URL detection**: Scans non-OSC-8 text spans with a bounded `https?://[^\s<>"'` + "`" + `()\[\]{}]+` regex (trimming trailing sentence punctuation `.,;:!?` when unbalanced), producing clickable `linkUrl` spans while preserving underlying SGR styling.
  - **Control & non-SGR escape stripping**:
    - Strips non-SGR CSI (`ESC [ ...`) **except** `CSI K` / `CSI 0 K` (`EL` erase from cursor to end of line) and `CSI 2 K` (erase entire current line), non-OSC-8 OSC (`ESC ] ... BEL/ST`), DCS (`ESC P ... ST`), APC (`ESC _ ... ST`), PM (`ESC ^ ... ST`), SOS (`ESC X ... ST`), 2-byte `ESC` sequences, and C0 control bytes except `\n`, `\r`, and `\t`.
  - **Line semantics & bounds**:
    - Normalizes `\r\n` to `\n`.
    - Standalone `\r` (without following `\n`) resets the write cursor to column `0` of the current line and overwrites subsequent characters in place (supporting single-line progress bars such as `cargo`, `npm`, `pytest`); `CSI K` / `CSI 0 K` truncates from the current write cursor to the end of the line, and `CSI 2 K` clears the entire current line and resets the write cursor to column `0`.
    - Expands `\t` to `8`-column tab stops in `raw` mode and `4` spaces in `readable` mode.
    - Clamps each line at `4096` UTF-16 code units, appending `'… [line truncated]'` and marking `AnsiLine.truncated = true`.
    - Clamps parsed output lines at max `1000` lines in `readable` mode and `500` lines in `raw` mode (keeping the tail).
    - Never throws on arbitrary binary/UTF-8 lossy sequences or truncated escapes.

### 2.2 Design-System ANSI Palette (`app/lib/src/design_system/`)
- **AST anti-drift & boundary compliance**: All concrete `Color` resolution lives strictly inside `app/lib/src/design_system/` (`HerdrAnsiPalette` attached as a field on `HerdrThemeTokens` in `herdr_theme.dart`). Neither `app/lib/src/terminal/` nor `app/lib/src/navigation/` constructs `Color(...)` literals.
- **`HerdrAnsiPalette` (`@immutable`)**:
  - Holds 16 canonical Dark and Light base ANSI colors (`0..7` normal, `8..15` bright) tuned for WCAG AA (`>= 4.5:1` foreground readability against `tokens.bg` `#090d12` in Dark for `1..15` — with `0` `#475569` reserved as dark ANSI black for backgrounds/inverse and lifted to `#94a3b8` if ever emitted as `fg` with `bg == null` — and `>= 4.5:1` across all `0..15` against `#f2f4f7` in Light; Light mode maps bright yellow/cyan/white to deep ink-safe equivalents while keeping dark-bg blocks readable when `bg != null`):
    - **Dark (`#090d12` bg)**: `0:#475569`, `1:#f87171`, `2:#4ade80`, `3:#fbbf24`, `4:#60a5fa`, `5:#c084fc`, `6:#2dd4bf`, `7:#cbd5e1`, `8:#94a3b8`, `9:#fca5a5`, `10:#86efac`, `11:#fde047`, `12:#93c5fd`, `13:#d8b4fe`, `14:#5eead4`, `15:#f8fafc`.
    - **Light (`#f2f4f7` bg)**: `0:#1e293b`, `1:#b91c1c`, `2:#15803d`, `3:#854d0e`, `4:#1d4ed8`, `5:#7e22ce`, `6:#0f766e`, `7:#334155`, `8:#475569`, `9:#b91c1c`, `10:#15803d`, `11:#92400e`, `12:#1d4ed8`, `13:#7e22ce`, `14:#115e59`, `15:#0f172a`.
  - Resolves xterm-256 cube (`16..231`: `6×6×6` `[0, 95, 135, 175, 215, 255]`) and 24-step grayscale (`232..255`: `8 + 10*(idx-232)`), plus 24-bit RGB.
  - **Contrast guard (Light mode & explicit foreground/background pairs)**:
    - On Light theme (`tokens.bg` luminance `> 0.5`), whenever any resolved foreground color (`0..15`, xterm `16..255`, or RGB) is rendered with `style.bg == null` and its WCAG relative contrast against `tokens.bg` is `< 4.5:1` (e.g., xterm gray `244` `#808080` at `3.58:1` or pastel truecolors), deterministically darken its RGB channels proportionally until contrast against `tokens.bg` reaches `>= 4.5:1`.
    - In **both** Dark and Light themes, whenever `style.bg != null` (after `inverse` swap if active) and the WCAG contrast between resolved `fg` and resolved `bg` is `< 4.5:1` (e.g., Light ANSI bright-white `#0f172a` over explicit ANSI black `#1e293b`), resolve `fg` to whichever high-contrast ink (`#f8fafc` on dark `bg`, `#0f172a` on light `bg`, or deterministic lightness adjustment) achieves `>= 4.5:1` against that explicit `bg`.
  - **Modifiers**:
    - `inverse`: swaps resolved foreground and background colors (defaulting absent fg to `tokens.fg` and absent bg to `tokens.bg` before swapping, then applying the explicit-pair contrast guard above).
    - `dim`: interpolates resolved foreground toward `tokens.muted` (`Color.lerp(fg, tokens.muted, 0.45)`) while keeping resulting contrast `>= 4.5:1` against the effective background (`style.bg ?? tokens.bg`), never using blanket widget `Opacity`.
    - `bold` maps to `FontWeight.w700`; `italic` maps to `FontStyle.italic`; `underline` + `strikethrough` combine via `TextDecoration.combine`; `linkUrl != null` adds underline + `tokens.accent` tint when no explicit `fg` is set.

### 2.3 Isolate Transport Pipeline (`app/lib/src/transport/`)
- **Nullable `lines` & protective flags for Protocol 22 `pane.read`**:
  - Widen `ReadPaneOutput.lines` and `TransportPoolController.readPaneOutput(..., {int? lines = 20, ...})` from `int` to `int?`.
  - In `MachineTransportActor.readPaneOutput`, omit `'lines'` from the JSON `params` map whenever `command.lines == null` (required for `raw` mode `source: 'visible'`), and pass `'lines': command.lines` when non-null (`readable` mode).
- **Off-UI-thread ANSI parsing (`readPaneAnsi`)**:
  - Add `ReadPaneAnsiOutput` command / `PaneAnsiReadResponse` message + `Future<ParsedPaneOutput> readPaneAnsi(...)` on `TransportPoolController` (decoding `PaneReadResult` AND executing `AnsiParser.parse(result.text, mode: mode)` inside `TransportIsolate` before crossing the `SendPort` boundary).
  - `MachineTransportActor.readPaneAnsiOutput` MUST set both `isPassiveNav: true` and `suppressCoupledRecoveryOnStalledOpen: true` (matching `readPaneOutput` so passive reads saturate at `maxPassiveRpcs = 5`, never consume the `6`th interactive priority slot, and never tear down SSH/Channel 2 on a stalled channel open).
  - Return `ParsedPaneOutput(PaneReadResult result, AnsiDocument document, List<QuickReplyOption> quickReplies)` so zero ANSI regex/tokenization work ever runs on the Flutter UI thread.
  - Maintain full backward compatibility for existing `TransportPoolController.readPaneOutput(...)` (`NAV` standalone preview and tests).
- **Connection-generation guard on `sendRpc`**:
  - Add optional `int? expectedConnectionGeneration` to `TransportPoolController.sendRpc`, `SendRpc`, and `MachineTransportActor._enqueueRpc`. Whenever `expectedConnectionGeneration != null` and the machine is disconnected or `activeConnectionGeneration != expectedConnectionGeneration`, fail-fast immediately with `HerdrTransportError(kind: notConnected, isRetryable: false, isOutcomeUnknown: false)` before opening or writing an RPC channel.

## 3. Dual Modes (Readable vs. `RAW`), Pagination, Tail-Lock & Refresh Lifecycle

### 3.1 View Mode Selection & Session Persistence
- **`TerminalViewMode`** (`readable`, `raw`):
  - **Entity default**: `TerminalViewMode.readable` when `agent != null` (**Agents**); `TerminalViewMode.raw` when `agent == null` (**Shells**).
  - **Local session override & endpoint isolation**:
    - Tapping the binary **`RAW`** toggle in `.acc-hdr` / `.acc-hdr.inline-acc` / `LAND-TERM-FULL` topbar or toggling **`RAW TUI VIEWPORT`** in `[ACT ▸]` stores an explicit override in memory bound to `(PaneKey(machineId, paneId), endpointKey)` (where `endpointKey` includes `AUT`'s `keyId` per `AUT.md` §1) for the active app session.
    - **Eviction rules**: Whenever a saved host's `endpointKey` changes (`FORM-EDIT`, including `keyId`-only swaps), a host is deleted, or a pane closes (`pane_closed`, `tab_closed`, `workspace_closed`, or guarded `pane_not_found`/`not_found`), immediately evict all cached `ParsedPaneOutput`, mode overrides, scrollback depths, drafts, and queued input for the affected `(machineId, paneId)` (keeping only `NAV`'s `ClosedPaneTombstone` UI wrapper when a closed pane was open). Conversely, transient disconnects and reconnects to an **unchanged** `endpointKey` preserve mode overrides, scrollback depth, cached output, and unsent drafts.
  - **Live promotion/demotion (`pane_agent_detected`)**: If a pane transitions `Shells -> Agents` or `Agents -> Shells` without an explicit user override on that `PaneKey`, its mode automatically updates to the new entity default (`readable` / `raw`) and immediately fetches with the new parameters; if the user previously toggled `RAW` manually, keep their explicit choice.
  - **Pane move (`pane_moved`, including folded panes)**: `SessionStoreController` emits a move notification `(machineId, previousPaneId, newPaneId)` for **every** `pane_moved` event (both open and folded panes). When `previousPaneId != pane.paneId`, `TerminalController` and `TerminalInputController` migrate mode override, scrollback depth, unsent composer draft, and last valid `ParsedPaneOutput` to `(machineId, pane.paneId)` (while discarding any un-sent queued key taps per §4.2).

### 3.2 Readable Mode (Default for Agents — Reflowed Prose, Pagination & Tail-Lock)
- **Wire parameters**: `pane.read(pane_id: paneId, source: 'recent_unwrapped', format: 'ansi', strip_ansi: false, lines: depth)`.
- **Line depth**:
  - **Inline Portrait (`isMultiOpen == true`, `Vue 1`)**: Fixed `lines: 40`, bounded `maxHeight: 220dp` inside the framed `HerdrWorkspaceGroup` card, zero `LOAD MORE` pagination bar (tapping `⤢` or `REPLY ⤢` opens Fullscreen with `200`-line history).
  - **Fullscreen / Landscape / Tablet (`isMultiOpen == false`)**: Starts at `lines: 200`.
- **Scrollback pagination (`200 → 500 → 1000`)**:
  - When `result.truncated == true` and current depth `< 1000` in non-multi-open mode, render a compact inline header bar at the very top **inside** the scrollable readable viewport: **`LOAD MORE (200 → 500)`** (or **`LOAD MORE (500 → 1000)`**).
  - Tapping **`LOAD MORE`** sets `depth` to the next tier (`500`, then `1000`), triggers an immediate `readPaneAnsi`, and preserves the user's visible anchor line post-layout: capture the top-most visible line's text fingerprint and offset before fetch; if found in the updated `AnsiDocument` (`autoScrollLocked == false`), scroll directly to keep that line at the same Y offset, else fallback to `prevOffset + max(0, newMaxScrollExtent - prevMaxScrollExtent)` (or stay at bottom if `autoScrollLocked == true`).
  - When `result.truncated == true` at `depth == 1000`, display a muted top inline note inside the scrollable viewport: `SHOWING LAST 1000 LINES (TRUNCATED ON HOST)`.
- **Tail-lock & `↓ BOTTOM` chip**:
  - Starts with `autoScrollLocked = true`, keeping the viewport pinned to `maxScrollExtent` on initial load and subsequent output updates.
  - Scrolling upward `> 24dp` away from `maxScrollExtent` pauses `autoScrollLocked = false` and reveals a floating bottom-right `0px` CLI chip **`↓ BOTTOM`** (adding a `NEW` accent indicator if `PaneReadResult.revision` or `PaneInfo.revision` advances while paused).
  - Tapping **`↓ BOTTOM`** or scrolling back within `24dp` of the bottom animates/jumps to `maxScrollExtent` and restores `autoScrollLocked = true`.

### 3.3 `RAW` Mode (Default for Shells — Exact Visible TUI Viewport)
- **Wire parameters**: `pane.read(pane_id: paneId, source: 'visible', format: 'ansi', strip_ansi: false, lines: null)` (`'lines'` omitted on the wire).
- **Rendering**:
  - Uses `JetBrains Mono` (`fontFeatures: HerdrTypography.disableLigatures`, `11sp` default `M` scaled across `S: 9.5sp`, `M: 11sp`, `L: 12.5sp`, `height: 1.32`; Readable mode uses `S: 10.5sp`, `M: 12sp` default, `L: 13.5sp`, `height: 1.45`), `softWrap: false`, inside a horizontal `SingleChildScrollView` + vertical `SingleChildScrollView` (matching exact desktop terminal line breaks without wrapping tables or TUI borders).
  - Inline Portrait (`isMultiOpen == true`) constrains height to `maxHeight: 220dp` while allowing horizontal pan.
  - **Gesture coexistence (`NAV.md` §4.2)**: In Portrait Fullscreen (`Vue 2`), 1-finger horizontal drag pans the wide `RAW` grid normally; `NAV`'s 2-finger raw `Listener` locks scroll physics on `pointerCount >= 2` to switch prev/next session without conflict.

### 3.4 Text Selection, Copy & Clickable Hyperlinks
- **Selection**: Output text renders via `SelectionArea` + `Text.rich` (`SelectableRegion` preserving spans across ANSI style boundaries) so users can long-press and copy multi-line passages natively on iOS and Android without breaking scrollback gestures.
- **Copy visible output**: Available in `[ACT ▸]` (`COPY VISIBLE OUTPUT`), copying `document.plainText` via `Clipboard.setData` and displaying a `2s` inline feedback notice `Copied <N> lines` (disabled only when no output has loaded yet).
- **Hyperlinks**: Tapping any `AnsiSpan` with non-null `linkUrl` (`http://` or `https://`) invokes `MyApp.launchExternalUrl` (defaulting to `url_launcher` `LaunchMode.externalApplication`, preserving test overrides). Failed launches show a concise non-blocking `warn` banner (`Could not open URL: <uri>`).

### 3.5 Refresh Cadence & Lifecycle Error Matrix (`TerminalController`)
- **Active-slot visibility handoff (`NAV` ↔ `TRM`)**:
  - Extend `PaneTerminalSlotArgs` (and `FeedShellScreen`) with `ValueListenable<Set<PaneKey>>? activeVisiblePaneKeys`, updated synchronously by `FeedShellScreen` whenever Vue 1 measured visible accordions, Vue 2 `fullscreenPaneKey`, Landscape `focusedDetailPaneKey`, Tablet `focusedDetailPaneKey`/`dualRightPaneKey`, route active state, or `AppLifecycleState` changes.
  - Outgoing `AnimatedSwitcher` children (`IgnorePointer` + `ExcludeSemantics`) and offscreen inline accordions observe `activeVisiblePaneKeys.value.contains(paneKey) == false` synchronously and immediately pause polling / discard stale in-flight completions without contending with the incoming Fullscreen or stage terminal.
- **Single-flight ownership & in-flight parameter changes**:
  - At most `1` active `readPaneAnsi` request per `PaneKey`, gated on `(readSeq, mountToken, endpointKey, machineId, paneId, connectionGeneration, requestedMode, requestedLines)`. Stale responses from folded, closed, outgoing, mode-switched, or disconnected slots are discarded silently.
  - If `TerminalViewMode`, `readDepth`, `pane_moved`, or `connectionGeneration` changes while an earlier `readPaneAnsi` RPC is still in flight, bump `readSeq` (marking the older response stale) and record `pendingReplacement = true` so the **latest** `(mode, depth, connectionGeneration)` is dispatched immediately upon settlement (or cancels/replaces without starving the newest request).
- **Triggers**:
  - Immediate fetch on pane mount, `RAW` toggle (`readable ↔ raw`), `LOAD MORE`, manual `RETRY`, or `syncPhase == live` reconnect.
  - **Event-triggered debounce**: Whenever `PaneInfo.revision` advances or targeted `pane.scroll_changed` / `pane.agent_status_changed` arrives while active-visible and live, schedule a **`300ms`** trailing debounce coalescing with the safety poll.
  - **Post-input fast refresh**: Record `preInputRevision = max(PaneInfo.revision, lastReadResult?.revision ?? 0)` upon successful input RPC (`agent.prompt`, `pane.send_input`, `pane.send_keys`, `pane.send_text`), then schedule a fast refresh at **`+150ms`** and a follow-up check at **`+600ms`**; cancel the remaining `+600ms` timer early if an accepted `readPaneAnsi` response (or `PaneInfo.revision` update) after dispatch already observed `revision > preInputRevision`.
  - **Visible-only safety poll**: **`2s`** single-flight fallback interval active only while mounted, `activeVisiblePaneKeys` contains `paneKey` (or `true` when standalone `args.activeVisiblePaneKeys == null`), `!_routeInactive && !_lifecyclePaused`, and `phase == connected && syncPhase == live`.
- **Error & lifecycle states (`TRM-OFFLINE-STALE`, `TRM-PROCESS-EXITED`, `TRM-READ-ERROR`, `TERM-PANE-CLOSED`)**:
  - **Guarded `pane_not_found` / `not_found` handoff**: When `readPaneAnsi` rejects with `HerdrRpcError('pane_not_found' | 'not_found')`, verify `(mounted && isActiveVisible && machine.endpointKey == capturedEndpointKey && transport.phase == connected && session.syncPhase == live && session.connectionGeneration == capturedConnGen && session.snapshot?.paneById(paneId) != null)` before cancelling timers and calling `sessionStore.markPaneClosed(paneKey)` (mirroring `PanePreviewController` so delayed stale-generation rejections never close a valid pane); `NAV` then transitions the slot to `TERM-PANE-CLOSED` (`ClosedPaneTombstone`).
  - `SessionGraph.exitedPaneIds.contains(pane.paneId)`: Keep terminal output readable/scrollable/copyable and binary `RAW` toggle active; display persistent `warn` `HerdrBanner` **`PROCESS EXITED · Output read-only`**; disable composer, `SEND`, `[KEYS ▸]`, quick-reply chips, and `RENAME TAB`.
  - Host `freshness == stale` or `phase != connected`: Retain last valid `AnsiDocument` **without blanket container `opacity` dimming** (preserving `>= 4.5:1` contrast); display muted read-only footer **`Offline — terminal input disabled`** (or `HerdrBanner` with `DETAILS ›` / `RETRY` aligned with `NAV-P6`); disable mutating controls while **preserving any unsent composer draft** in memory (bound to `endpointKey`) until reconnection.
  - `PreviewParseError` (`FormatException`) or transient `HerdrTransportError` / `HerdrRpcError` on `pane.read`: Retain last valid `AnsiDocument` and display actionable `.banner.is-actionable` with borderless `HerdrActionCue` **`RETRY ›`** (zero redundant button when tapping the banner already retries, keeping Channel 2 alive).

## 4. User Input Dock, Quick-Reply Chips, `[KEYS ▸]` Drawer & `[ACT ▸]` Sheet

### 4.1 Priority RPC Routing, Non-Retry Safety & Queue Invalidation
- **Interactive RPC priority & generation pinning**: Every mutating user-input and action RPC (`agent.prompt`, `pane.send_input`, `pane.send_keys`, `pane.send_text`, `tab.rename`, `plugin.action.invoke`) MUST pass `isPassiveNav: false` AND `expectedConnectionGeneration: capturedConnectionGeneration` to `TransportPoolController.sendRpc` so it can always claim the dedicated `6`th priority slot in `MachineTransportActor` even if passive `pane.read` / `session.snapshot` calls saturate `maxPassiveRpcs = 5`, and never fires against a newer reconnected generation. Read-only `plugin.action.list` and `plugin.log.list` pass `isPassiveNav: true` (`suppressCoupledRecoveryOnStalledOpen: true`).
- **No blind auto-retry on mutations (strict 3-case error matrix)**:
  - Mutating RPCs are **never** automatically retried. Store the failed mutation callback (`lastFailedAction`: exact composer submit payload, key/quick-reply payload, rename label, or plugin action invocation) only when retryable; clear `lastFailedAction` on `DISMISS`, new user edit/input, disconnect, or pane close.
  1. `HerdrTransportError` with `isOutcomeUnknown == true` (e.g., `timeout` or `disconnectedInFlight` after dispatch): preserve composer draft, **flush/discard all remaining queued key items** for that `PaneKey`, and display an inline `warn` `HerdrBanner`: **`Send outcome uncertain — check terminal output before resending.`** with **`DISMISS`** only (user may inspect output and manually tap **`SEND`** again).
  2. `HerdrTransportError` with `isOutcomeUnknown == false && isRetryable == true` (pre-write transient channel-open failure): preserve draft, discard pending queued items, and show an inline `danger` `HerdrBanner` with **`RETRY`** (re-running `lastFailedAction`) and **`DISMISS`**.
  3. `HerdrTransportError` with `isOutcomeUnknown == false && isRetryable == false` (e.g., `notConnected`, `requestTooLarge`, queued mutation timeout before write) OR `HerdrRpcError`: preserve draft, discard pending queued items, and show the concise error message (`err.message`) with **`DISMISS`** only (no `RETRY` button when non-retryable).

### 4.2 Quick-Reply Chips (`QuickReplyDetector`, Interview Navigation & Inline vs Dock Placement)
- **Visibility predicate**: Rendered **only** when `agent != null && pane.agentStatus == AgentStatus.blocked && isHostLive && !isExited`. Disappears automatically once `agentStatus` transitions away from `blocked`.
- **Leading interview-navigation cluster (always 1-tap visible without scrolling)**:
  - Both the Vue 1 inline `blocked` bar and the Vue 2 / Landscape / Tablet dock pin **`[↑]`**, **`[↓]`**, **`[Enter]`** (`accent` tint on `[Enter]`, `minWidth: 38dp` tactile buttons) at the very front of the quick-reply bar for effortless 1-thumb `↓ ↓ Enter` interview navigation.
  - **Shared per-pane FIFO input queue & invalidation (`TerminalInputQueue`)**:
    - **Every** quick-reply button (`[↑]`, `[↓]`, `[Enter]`, `[1]`..`[4]`, `[y]`, `[n]`, `[Space]`, `[Esc]`, `[^C]`) AND **every** `[KEYS ▸]` drawer key button (`ESC`..`BS`, including `/` `pane.send_text('/')`) shares a single strict per-`PaneKey` FIFO queue—waiting for each preceding RPC to settle before dispatching the next so `[Enter]` can never overtake queued `[↓]` arrows.
    - Each queued item captures `(paneKey, endpointKey, connectionGeneration, requiresBlockedAgent)`. Each completed key RPC resets the `+150ms` / `+600ms` post-input fast refresh timers.
    - **Queue invalidation**: Immediately discard all pending queued items for `PaneKey` on any of: (a) any RPC error / `isOutcomeUnknown == true` failure on the in-flight item, (b) host disconnect / non-live transition or `connectionGeneration` change, (c) `endpointKey` edit or host deletion, (d) `pane_exited`, `pane_closed`, `tab_closed`, `workspace_closed`, or `pane_moved` where `previousPaneId != pane.paneId`, or (e) `agentStatus != AgentStatus.blocked` (for items marked `requiresBlockedAgent == true`).
- **Deterministic numbered-option detection (`QuickReplyDetector` in `app/lib/src/terminal/`)**:
  - Inspects the last `12` non-empty trimmed lines of `document.plainText`.
  - Matches `^\s*(?:[›❯>•*]\s*)?([1-4])[.)\]:]\s+\S` to extract numeric menu choices (`[1]`..`[k]`). Emits numbered chips only when `>= 2` consecutive options starting at `1` (`1, 2` up to `1..4`) are detected.
  - **Chip ordering**: Leading interview cluster **`[↑]`**, **`[↓]`**, **`[Enter]`** (pinned/first), followed immediately by detected numbered options (`[1]`, `[2]`, …), then **`[y]`**, **`[n]`** (`danger` tone), **`[Space]`** (multi-select interview checkbox toggle), **`[Esc]`**, **`[^C]`** (`danger` tone).
- **Wire mapping**:
  - `[↑]` → `pane.send_keys({'pane_id': paneId, 'keys': ['up']})`
  - `[↓]` → `pane.send_keys({'pane_id': paneId, 'keys': ['down']})`
  - `[Enter]` → `pane.send_keys({'pane_id': paneId, 'keys': ['enter']})`
  - `[Space]` → `pane.send_keys({'pane_id': paneId, 'keys': ['space']})`
  - `[Esc]` → `pane.send_keys({'pane_id': paneId, 'keys': ['escape']})`
  - `[^C]` → `pane.send_keys({'pane_id': paneId, 'keys': ['ctrl+c']})`
  - `[y]` → `pane.send_input({'pane_id': paneId, 'text': 'y', 'keys': ['enter']})`
  - `[n]` → `pane.send_input({'pane_id': paneId, 'text': 'n', 'keys': ['enter']})`
  - `[1]`..`[4]` → `pane.send_input({'pane_id': paneId, 'text': '<n>', 'keys': ['enter']})`
- **Inline Portrait (`Vue 1`, `isMultiOpen == true`) placement**:
  - Inside the framed `HerdrWorkspaceGroup` card, renders a compact `36dp` bar directly beneath the `220dp`-capped terminal body with the leading `[↑] [↓] [Enter]` cluster + horizontally scrollable remaining quick-reply chips plus a pinned trailing **`REPLY ⤢`** button (which opens Vue 2 Fullscreen with the composer auto-focused).
  - Non-blocked Agents and all Shells in `Vue 1` inline accordions show **zero** input bar (output preview only).

### 4.3 Full Input Dock (`Vue 2` Fullscreen, Landscape, Tablet)
- **Dock structure** (pinned at bottom of pane stage above `MediaQuery.viewInsetsOf(context).bottom`, obeying `NAV.md` §4.0 `36dp` Portrait/Tablet / `28dp` Landscape prompt-dock geometry):
  1. **Send/error banner** (conditional): outcome-uncertain / error `HerdrBanner` (`RETRY` / `DISMISS`).
  2. **Quick-reply strip** (conditional, `36dp` Portrait/Tablet / `30dp` Landscape): shown when `agent != null && agentStatus == blocked && isLive && !isExited`.
  3. **`[KEYS ▸]` horizontal overlay drawer** (conditional, `36dp` Portrait/Tablet / `30dp` Landscape): shown when `[KEYS]` toggle is active; single-row horizontal scroll of compact `0px` key buttons (`minWidth: 40dp`, height `28dp` Portrait/Tablet / `24dp` Landscape), ordered so arrows and common interview/TUI controls appear immediately at `390dp` without horizontal scrolling:
     - `ESC` → `pane.send_keys(['escape'])`
     - `TAB` → `pane.send_keys(['tab'])`
     - `↑` → `pane.send_keys(['up'])`
     - `↓` → `pane.send_keys(['down'])`
     - `←` → `pane.send_keys(['left'])`
     - `→` → `pane.send_keys(['right'])`
     - `ENTER` → `pane.send_keys(['enter'])`
     - `^C` (`danger` tint) → `pane.send_keys(['ctrl+c'])`
     - `SPACE` → `pane.send_keys(['space'])`
     - `S-TAB` → `pane.send_keys(['shift+tab'])`
     - `^D` → `pane.send_keys(['ctrl+d'])`
     - `^L` → `pane.send_keys(['ctrl+l'])`
     - `^Z` → `pane.send_keys(['ctrl+z'])`
     - `/` → `pane.send_text('/')`
     - `BS` → `pane.send_keys(['backspace'])`
     - Drawer stays open across repeated key taps (enqueued FIFO per pane, allowing e.g. `↓` `↓` `ENTER`) until the user taps **`KEYS ▾`** again or leaves the pane.
  4. **Composer bar** (`46dp` Portrait/Tablet with `36dp` controls; `36dp` Landscape `height < 500dp` with `28dp` controls, matching `NAV.md` §4.0 Prompt Dock `36dp` / `28dp`, `tokens.surfaceElevated`, `1px` `border` top):
     - Left button: **`KEYS ▸`** / **`KEYS ▾`** (`accent` active border/fill when open; `36dp` Portrait/Tablet / `28dp` Landscape).
     - Text field (`0px` CLI input, `minHeight: 36dp` Portrait/Tablet / `28dp` Landscape, `maxLines: 4` auto-growing in Portrait/Tablet and `maxLines: 2` when unfocused in Landscape, remains editable while a send is in flight): placeholder `Reply to agent…` (`agent != null && blocked`), `Prompt agent…` (`agent != null`), or `Send command…` (`agent == null`).
     - Mode toggle chip inside/next to field: **`↵`** (send with Enter, default `true`, `accent` tone) vs **`NO ↵`** (`pane.send_text` raw text without trailing Enter, `neutral` tone).
     - Right CTA: **`SEND`** (`36dp` Portrait/Tablet, `28dp` Landscape × `>= 52dp` width compact dock control aligned with `NAV.md` §4.0 Prompt Dock compact exception; enabled iff `isLive && !isExited && !isSending && text.isNotEmpty`, showing `…` while in flight).
- **Composer submission routing & revision-safe draft clearing**:
  - When `agent != null && submitWithEnter == true && pane.agentStatus != AgentStatus.blocked`: invoke **`agent.prompt`** with `{'target': pane.paneId, 'text': text}` (omitting `wait` so the RPC returns immediately without blocking on completion).
  - Otherwise (all **Shells**, **blocked Agents**, or **`NO ↵`** mode):
    - If `submitWithEnter == true`: invoke **`pane.send_input`** with `{'pane_id': pane.paneId, 'text': text, 'keys': ['enter']}`.
    - If `submitWithEnter == false`: invoke **`pane.send_text`** with `{'pane_id': pane.paneId, 'text': text}`.
  - Draft text is kept in memory bound to `(PaneKey, endpointKey)` across mode toggles, view switches (`Liste ↔ Fullscreen`), and transient same-endpoint disconnects (evicted only on endpoint edit, host deletion, or confirmed pane closure). On `SEND`, capture `submittedDraftRevision`; upon confirmed RPC success, clear the draft **only if** `currentDraftRevision == submittedDraftRevision` (preserving any newer edits typed while the RPC was in flight, even across view switches).

### 4.4 Header Actions (`terminalHeaderActionsBuilder`) & `[ACT ▸]` Sheet
- **Header slot placement (`NAV-P6` alignment)**:
  - **Vue 1 inline `.acc-hdr.inline-acc` (`isMultiOpen == true`, `40dp` Portrait/Tablet, `32dp` Landscape)**: `terminalHeaderActionsBuilder` returns **only** the compact **`RAW`** binary toggle (`28dp` Portrait/Tablet, `24dp` Landscape: neutral outline when OFF, solid accent `aria-pressed="true"` when ON — placed before borderless `⤢` and far-right `▴`; omitting `ACT ▸` so `390dp` Portrait headers remain unclipped).
  - **Vue 2 Fullscreen, `LAND-FEED-SPLIT`, `LAND-TERM-FULL`, `TAB-MASTER-DETAIL`, `TAB-DUAL-TERM` (`isMultiOpen == false`)**: `terminalHeaderActionsBuilder` returns **`RAW`** binary toggle + **`ACT ▸`** button (`28dp` Portrait/Tablet, `24dp` Landscape). Note: Portrait Vue 2 Fullscreen `.acc-hdr` and `LAND-TERM-FULL` topbar show **zero `⤡` exit button** because `‹ AGENTS`/`‹ SHELLS`/`‹ RAIL` is already pinned in `HerdrTopBar`.
- **`[ACT ▸]` (`HerdrTopSheet`, adhering strictly to `NAV.md` §4.0–§4.1)**:
  - Opens top-anchored beneath `HerdrTopBar` (`top: safeTop + 40dp` Portrait/Tablet or `32dp` Landscape, `gap === 0`, right-aligned `maxWidth: 420dp` at `>= 600dp`, full width `< 600dp`), title **`PANE ACTIONS`** (`40dp`/`32dp` `HerdrSectionHeader` with flush `40×40dp`/`32×32dp` `×` close button), reactive to `SessionStoreController`.
  - **Section 1 — `TERMINAL VIEW`** (`HerdrSectionHeader`, zero meta badges):
    - **`RAW TUI VIEWPORT`** `HerdrSwitch` row (`48dp` Portrait/Tablet, `40dp` Landscape; `[ OFF ]` readable unwrapped vs `[ ON ]` visible TUI grid — updates per-pane override and refreshes immediately).
    - **`TEXT SIZE`** `HerdrSegmentedControl` (`48dp` across all viewports: **`S`** | **`M`** (default) | **`L`**; session-scoped preference applied across **every** terminal viewport — Vue 1 inline, Vue 2 Fullscreen, Landscape split/full, Tablet master-detail, and both panes of `TAB-DUAL-TERM`: `readable` `10.5sp` / `12sp` / `13.5sp` [`height: 1.45`]; `raw` `9.5sp` / `11sp` / `12.5sp` [`height: 1.32`]).
    - **`COPY VISIBLE OUTPUT`** direct-tap `HerdrCliRow` (`minHeight: 48dp`/`44dp`, trailing `▸` chevron, zero redundant `COPY` button; copies `document.plainText`, closes sheet, shows `2s` `Copied <N> lines` toast; disabled only when no output has loaded).
  - **Section 2 — `TAB`**:
    - **`RENAME TAB`** direct-tap `HerdrCliRow` (`minHeight: 48dp`/`44dp`, showing current verbatim `TabInfo.label` and trailing `▸` chevron, zero redundant `EDIT` button, disabled when `!isHostLive || isExited`). Tapping pops `[ACT ▸]` and opens a centered `HerdrModalDialog` (`RENAME TAB`, `40dp`/`32dp` footer buttons with scaled-text wrap + scroll fallback): pre-filled with current `TabInfo.label`, validates `trimmed.isNotEmpty && trimmed.length <= 128`, dispatches `tab.rename({'tab_id': pane.tabId, 'label': trimmed})` (`isPassiveNav: false`, `expectedConnectionGeneration: connGen`), disables inputs while saving, surfaces inline error if the RPC fails, and closes on success (`tab_renamed` updates `.acc-hdr` & rows live).
  - **Section 3 — `HOST PLUGIN ACTIONS`**:
    - Lazy-fetches `plugin.action.list` (`isPassiveNav: true`, `suppressCoupledRecoveryOnStalledOpen: true`) once per `(machineId, connectionGeneration)` (cached in memory on `TerminalController` / action registry; actionable `HerdrBanner` / direct-tap retry row on error).
    - Filters `PluginActionInfo` entries where `contexts.isEmpty` or `contexts` intersects `{pane, tab, workspace, global}`. If 0 actions exist after load, displays muted `No host plugin actions registered.` row.
    - Each action renders as a direct-tap `HerdrCliRow` (`minHeight: 48dp`/`44dp`, `title`, `plugin_id` chip, optional `description`, trailing `▸` chevron — zero redundant `RUN` button). Tapping invokes `plugin.action.invoke` (`isPassiveNav: false`, `expectedConnectionGeneration: connGen`) with `{ 'plugin_id': action.pluginId, 'action_id': action.actionId, 'context': { 'workspace_id': workspace?.workspaceId, 'workspace_label': workspace?.label, 'workspace_cwd': workspace?.worktree?.checkoutPath, 'worktree': workspace?.worktree?.toJson(), 'tab_id': tab?.tabId ?? pane.tabId, 'tab_label': tab?.label, 'focused_pane_id': pane.paneId, 'focused_pane_agent': agent?.agent ?? pane.agent, 'focused_pane_cwd': pane.foregroundCwd ?? pane.cwd, 'focused_pane_status': pane.agentStatus.wireValue, 'invocation_source': 'mobile_actions' } }`.
    - **Command log status feedback (`PluginActionInvokeResult.log`)**: Protocol 22 returns `plugin_action_invoked` with `log` (`PluginCommandLogInfo`: `log_id`, `status`: `running | succeeded | failed`, `exit_code`, `stdout`, `stderr`, `error`) inside a `success_response`:
      - `succeeded`: `ok` `HerdrBanner` (`<title> · OK`, optional `stdout` first line).
      - `failed`: `danger` `HerdrBanner` (`<plugin_id> failed · exit code <exit_code>` or `log.error` / first line of `stderr`) — even when the RPC itself succeeded.
      - `running`: `warn`/`accent` `HerdrBanner` (`<title> · Running (log: <log_id>)…`) with a **`CHECK STATUS`** button and bounded visible polling (`plugin.log.list({'plugin_id': action.pluginId, 'limit': 20})`, `isPassiveNav: true`, every `1.5s` up to `10` checks while `[ACT ▸]` remains open) settling cleanly to `succeeded` or `failed` when the matching `log_id` finishes.
      - Outer `HerdrRpcError` / `HerdrTransportError` invokes the §4.1 error matrix (`RETRY` only when `isOutcomeUnknown == false && isRetryable == true`, else `DISMISS`).

### 4.5 Adaptive Layout & Soft-Keyboard Compliance
- **Portrait (`390×780`)**:
  - `TRM-FULL-AGENT` / `TRM-FULL-BLOCKED`: `HerdrTopBar` (`40dp`, `‹ AGENTS`), `.acc-hdr` (`40dp`, `BLK` + agent icon + title + binary `RAW` [OFF] + `ACT ▸`, zero `⤡`), `32dp` `swipe-bar` (`48×32dp` `‹`/`›`), ANSI viewport (`SelectionArea`), quick-reply strip (when `blocked`), collapsible `[KEYS ▸]` drawer, and `46dp` composer dock pinned above keyboard insets (`viewInsets.bottom`).
  - `TRM-FULL-RAW`: Shell `[free]` opens with `RAW` ON (`aria-pressed="true"`, `IDL` status chip on left, zero `HerdrAgentIcon`), `2D` pan, composer + `[KEYS ▸]` drawer.
- **Landscape Phone (`844×390`, `height < 500dp`)**:
  - `LAND-FEED-SPLIT` and `LAND-TERM-FULL` use `32dp` Tier 1 headers (`delta === 0` rail↔stage), `32dp` `HerdrWorkspaceHeader`, `44dp` rows, and the compact `36dp` composer bar (`28dp` `KEYS`, `↵`, `SEND` buttons, `maxLines: 2` when unfocused) so the ANSI terminal viewport remains readable even at `390dp` total screen height; opening `[KEYS ▸]` (`30dp`) overlays/stacks cleanly without overflowing the viewport.
- **Tablet (`1024×768`) & `TAB-DUAL-TERM`**:
  - `40dp` Tier 1 headers (`delta === 0`), `36dp` `HerdrWorkspaceHeader`, `48dp` rows, `32dp` `.pane-swap-bar`. Each pane in `TAB-DUAL-TERM` maintains independent `TerminalViewMode`, scrollback depth, tail-lock, draft text, `[KEYS ▸]` open state, and composer dock within its `50%` column without cross-pane state leakage.

## 5. Mockup Traceability (`docs/specs/mockups/TRM.html`)

All `22` real-product states in `docs/specs/mockups/TRM.html` illustrate `TRM` rules using `NAV` §4.0's `0px` CLI Design System primitives (`.ws-group`, `.ws-hdr`, `.acc-hdr.inline-acc`, `.dot`, `.cli-cue`, `HerdrSwitch`, `0` inline `style="..."` attributes, zero simulation buttons or meta badges) plus `TRM` §2.2 ANSI SGR tokens across Dark and Light themes:
1. **Group 1 — Inline Portrait (`Vue 1`)**:
   - `TRM-INLINE-AGENT` (Framed `HerdrWorkspaceGroup`, `.acc-hdr.inline-acc` with `.dot` + `HerdrAgentIcon` + binary `RAW` [OFF] + borderless `⤢` + `▴`, 40-line ANSI readable preview)
   - `TRM-INLINE-BLOCKED` (Agent `blocked` inline ANSI + leading `[↑]` `[↓]` `[Enter]` interview cluster + `[1]` `[2]` + `[y]` `[n]` `[Space]` `[Esc]` `[^C]` + `REPLY ⤢`)
   - `TRM-INLINE-SHELL` (Shell `RAW` [ON] 2D pan inline preview inside framed card, zero input bar, zero agent icon).
2. **Group 2 — Fullscreen (`Vue 2`) & Dual Modes**:
   - `TRM-FULL-AGENT` (`‹ AGENTS` topbar, `40dp` `.acc-hdr` with `RUN` + binary `RAW` [OFF] + `ACT ▸` + zero `⤡`, `32dp` `swipe-bar`, 200-line ANSI + `LOAD MORE` inside scroll + `↓ BOTTOM` tail-lock chip + composer)
   - `TRM-FULL-BLOCKED` (Agent `blocked` + leading `[↑]` `[↓]` `[Enter]` interview cluster + `[1]` `[2]` `[3]` + `[y]` `[n]` `[Space]` `[Esc]` `[^C]` + composer)
   - `TRM-FULL-KEYS` (`[KEYS ▾]` drawer expanded with `ESC` `TAB` `↑` `↓` `←` `→` `ENTER` `^C` `SPACE` `S-TAB` `^D` `^L` `^Z` `/` `BS` + Shell `RAW` [ON])
   - `TRM-FULL-RAW` (Shell `[free]` with `IDL` chip + `RAW` [ON] monospace grid, horizontal pan + `NO ↵` toggle)
   - `TRM-FULL-LINKS` (1000-line cap note + ANSI links + multi-span selection).
3. **Group 3 — `[ACT ▸]` & Tab Rename**:
   - `TRM-ACT-SHEET` (`[ACT ▸]` top-anchored `HerdrTopSheet` at `top: 40dp`/`32dp`, `RAW TUI VIEWPORT` `HerdrSwitch`, `TEXT SIZE` `48dp` `S | M | L` segmented control, direct-tap `COPY VISIBLE OUTPUT ▸`, `RENAME TAB ▸`, `HOST PLUGIN ACTIONS` `▸` rows)
   - `TRM-ACT-RUNNING` (running plugin action banner + `CHECK STATUS` / bounded poll feedback)
   - `TRM-ACT-FAILED` (failed command log `exit code 101` inside outer `success_response`)
   - `TRM-RENAME-MODAL` (centered `HerdrModalDialog` for `tab.rename`, `40dp`/`32dp` buttons).
4. **Group 4 — Landscape & Tablet**:
   - `TRM-LAND-SPLIT` (`844×390` `LAND-FEED-SPLIT`, `32dp` rail↔stage alignment, framed workspace cards + `36dp` compact composer)
   - `TRM-LAND-FULL` (`844×390` `LAND-TERM-FULL` topbar with `‹ RAIL`, `RAW` [ON], `ACT ▸`, zero `⤡` + 15-key `[KEYS ▾]` drawer)
   - `TRM-TAB-MASTER` (`1024×768` `TAB-MASTER-DETAIL`, `40dp` rail↔stage alignment, framed cards, `[↑]` `[↓]` `[Enter]` quick-replies + composer + `32dp` peek bar)
   - `TRM-TAB-DUAL` (`1024×768` `TAB-DUAL-TERM`, independent left `blocked` Agent `RAW` [OFF] + `[↑]` `[↓]` `[Enter]` and right Shell `RAW` [ON] docks + `32dp` `.pane-swap-bar`).
5. **Group 5 — Errors & Lifecycle**:
   - `TRM-OFFLINE-STALE` (cached ANSI at full WCAG contrast + offline footer/banner + preserved draft)
   - `TRM-PROCESS-EXITED` (`PROCESS EXITED · Output read-only` `HerdrBanner` + disabled input)
   - `TRM-SEND-UNCERTAIN` (`isOutcomeUnknown == true` warning `HerdrBanner` + preserved draft + `DISMISS`)
   - `TRM-SEND-RETRYABLE` (`isOutcomeUnknown == false && isRetryable == true` danger `HerdrBanner` + `RETRY` + `DISMISS`)
   - `TRM-SEND-RPC-ERR` (`HerdrRpcError` / non-retryable danger `HerdrBanner` + `DISMISS` only)
   - `TRM-READ-ERROR` (`PreviewParseError` / RPC read error `.banner.is-actionable` with borderless `RETRY ›` `HerdrActionCue` retaining cached ANSI).

---

## Plans

### TRM-P1: Pure-Dart ANSI SGR Parser, Quick-Reply Detector, Design-System ANSI Palette & Isolate Plumbing
- **Scope**:
  - Create `app/lib/src/terminal/` (`AnsiColor`, `AnsiStyle`, `AnsiSpan`, `AnsiLine`, `AnsiDocument`, `AnsiParser`, `QuickReplyOption`, `QuickReplyDetector`, `ParsedPaneOutput`) strictly pure Dart, updating `app/test/protocol/pure_dart_import_test.dart` to enforce `lib/src/terminal/` isolation and allow `src/terminal/` from `src/transport/`.
  - Add `HerdrAnsiPalette` (16-color Dark & Light WCAG AA palettes, xterm-256 cube & grayscale, `>= 4.5:1` Light-mode `style.bg == null` darkening + Dark/Light explicit-`bg` contrast resolution, `inverse` swap, contrast-preserving `dim` lerp) to `HerdrThemeTokens` in `app/lib/src/design_system/herdr_theme.dart` (preserving `design_system_boundary_test.dart` and `anti_drift_guard_test.dart`).
  - Widen `ReadPaneOutput.lines` / `TransportPoolController.readPaneOutput(lines:)` to `int?` (omitting `'lines'` when `null` in `MachineTransportActor.readPaneOutput`), add `int? expectedConnectionGeneration` to `TransportPoolController.sendRpc` / `MachineTransportActor._enqueueRpc`, and add `ReadPaneAnsiOutput` / `PaneAnsiReadResponse` / `TransportPoolController.readPaneAnsi(...)` executing `PaneReadResult` decoding + `AnsiParser.parse` + `QuickReplyDetector.detect` inside `TransportIsolate` with `isPassiveNav: true` AND `suppressCoupledRecoveryOnStalledOpen: true`.
  - Add `PluginActionInfo.fromJson` / `PluginCommandLogInfo` / `PluginInvocationContext` serialization helpers if missing in `app/lib/src/protocol/plugin_models.dart` (and typed helpers on `TransportPoolController` passing `isPassiveNav: false` + `expectedConnectionGeneration` for mutations).
- **Temporary restrictions**:
  - `MyApp` retains `paneBodyBuilder == null` (standalone `NAV` 20-line preview) until `TRM-P4`; UI widgets land in `TRM-P2`..`TRM-P4`.
- **Acceptance**:
  - Pure-Dart unit tests (`app/test/terminal/ansi_parser_test.dart`, `app/test/terminal/quick_reply_detector_test.dart`) verify all CSI SGR codes (including `;` and `:` 256/RGB forms), `CSI K` / `CSI 0 K` / `CSI 2 K` line-erase exceptions (`abcdef\rxy\x1b[K` -> `xy`, `abcdef\r\x1b[2Kxy` -> `xy`), OSC 8 + plain URL extraction (rejecting `javascript:`/`file://`), `\r` overwrite, `\t` expansion (`8`-col `raw` vs `4`-space `readable`), `4096` code-unit line clamp, `1000`/`500` line caps, binary/truncated escape resilience, and `QuickReplyDetector` 12-line consecutive numbered option scanning.
  - Design-system tests (`herdr_theme_and_primitives_test.dart`) verify Dark & Light `HerdrAnsiPalette` base swatch contrast (`>= 4.5:1` on `1..15` + guarded `0` in Dark and `0..15` in Light against `tokens.bg`) AND rendered contrast pairs (`xterm 244` `#808080` on Light `tokens.bg`, `brightWhite` over explicit `black` `bg != null`, `inverse`, `dim`).
  - Transport tests (`transport_actor_test.dart`) verify `'lines'` omission when `lines == null`, `readPaneAnsi` off-UI-thread isolate parsing, `readPaneAnsi` passive saturation (`maxPassiveRpcs = 5` leaving the `6`th interactive slot free) + stalled channel-open non-teardown, `expectedConnectionGeneration` rejection on stale generation, and `isPassiveNav: false` routing for mutating RPCs.
  - `pure_dart_import_test.dart`, `design_system_boundary_test.dart`, `anti_drift_guard_test.dart`, and `make check` pass cleanly.
- **Technical notes**:
  - `app/lib/src/protocol/plugin_models.dart` already defines `PluginActionInfo`; verify its `contexts` field and add `WorkspaceWorktreeInfo.toJson()` / `PluginCommandLogInfo` helpers cleanly without duplicating protocol models.

### TRM-P2: `TerminalController` Engine & Dual-Mode (Readable / `RAW`) ANSI Viewport
- **Scope**:
  - Add `ValueListenable<Set<PaneKey>>? activeVisiblePaneKeys` to `PaneTerminalSlotArgs` (`FeedShellScreen` updates it synchronously across Vue 1 measured visibility, Vue 2 fullscreen, Landscape/Tablet stages, outgoing `AnimatedSwitcher` children, route active state, and `AppLifecycleState`) and emit `SessionStoreController` `pane_moved` notifications `(machineId, previousPaneId, newPaneId)` for both open and folded panes.
  - Implement `TerminalController` (managing `(PaneKey, endpointKey)`-bound `TerminalViewMode` overrides with entity defaults `readable` for Agents / `raw` for Shells, endpoint-edit including `AUT` `keyId`-only edit / host-delete / pane-close eviction vs same-endpoint reconnect retention, `pane_agent_detected` auto-switch when un-overridden, open & folded `pane_moved` migration, Readable depth `40` inline vs `200 → 500 → 1000` pagination, `autoScrollLocked` + `> 24dp` pause + `NEW` indicator, single-flight `(readSeq, mountToken, endpointKey, machineId, paneId, connectionGeneration, mode, lines)` + `pendingReplacement` on mid-flight parameter change, `300ms` event debounce + `2s` visible safety poll + `+150ms`/`+600ms` post-input refresh cancelled on newer accepted `revision`, guarded `pane_not_found`/`not_found` -> `sessionStore.markPaneClosed`, `pane_exited`, stale retention, and error states).
  - Implement ANSI viewport widgets in `app/lib/src/terminal_ui/` (outside `design_system/`, using `HerdrThemeTokens` & `HerdrAnsiPalette` exclusively): `HerdrTerminalViewport` (Readable reflowed `SelectionArea` + top inside-scroll `LOAD MORE` anchor/offset preservation + `↓ BOTTOM` chip; `RAW` 2D scroll + `softWrap: false` cooperating with `NAV`'s 2-finger swipe `Listener`; `http`/`https` link taps via `MyApp.launchExternalUrl`), `TRM-OFFLINE-STALE`, `TRM-PROCESS-EXITED`, and `TRM-READ-ERROR` actionable banner (`HerdrActionCue` `RETRY ›`, zero redundant button).
- **Prototype**:
  - **Before** finalizing `TRM-P2`, run an automated Protocol 22 conformance check AND, when `HERDR_LIVE_SOCKET_PATH` is available (or against a pinned `herdr 0.9.0` server binary/fixture), verify real-server semantics for: (a) `pane.read(source: 'visible', format: 'ansi', strip_ansi: false)` with omitted `lines`, (b) `pane.send_keys` acceptance of all `14` canonical tokens (`escape`, `tab`, `shift+tab`, `space`, `ctrl+c`, `ctrl+d`, `ctrl+l`, `ctrl+z`, `left`, `down`, `up`, `right`, `enter`, `backspace`), and (c) `agent.prompt(target: paneId)` vs `pane.send_input` behavior on `blocked` vs `working`/`idle` agents. **Pass criteria**: Protocol 22 conformance + real/pinned server semantic checks pass; **Fail fallback**: park with `blocked` stamp if `herdr 0.9.0` rejects any token or parameter.
- **Temporary restrictions**:
  - Interactive composer, quick-reply chips, `[KEYS ▸]` drawer, `[ACT ▸]` sheet, binary `RAW` header actions, and `MyApp` default wiring land in `TRM-P3` and `TRM-P4`.
- **Acceptance**:
  - Widget & unit tests (`terminal_controller_test.dart`, `terminal_viewport_test.dart`) verify Dark & Light rendering across `390×780`, `768×1024`, `844×390`, `1024×768`: entity default `readable`/`raw`, live `pane_agent_detected` switch, endpoint-edit (including `keyId`-only edit) eviction on matching replacement `paneId` vs same-endpoint reconnect preservation, open `pane_moved` migration, mode/depth switch during an in-flight read ensuring latest parameters reach the wire, inline-to-fullscreen `activeVisiblePaneKeys` transition with a read in flight (zero offscreen contention), guarded `pane_not_found` handoff (current rejection calls `markPaneClosed`, delayed stale-generation rejection does not), `200 → 500 → 1000` `LOAD MORE` anchor/scroll preservation + cap banner, `> 24dp` tail-lock pause + `↓ BOTTOM` chip, `RAW` 2D pan + 2-finger swipe coexistence, `SelectionArea` multi-span selection, link launch + error notice, `pane_exited` read-only banner, stale retention without opacity dimming, `PreviewParseError` `RETRY ›` `HerdrActionCue`, and zero `border-left` on rows/headers.
  - `anti_drift_guard_test.dart` and `make check` pass cleanly.
- **Technical notes**:
  - Extract `TabInfo` from `args.sessionStore.stateFor(args.machineId)?.snapshot` when needed for display metadata.

### TRM-P3: Interactive Input Dock — Composer, Quick-Reply Chips & Collapsible `[KEYS ▸]` Drawer
- **Scope**:
  - Implement `TerminalInputController` (`TerminalInputQueue` FIFO serializer + invalidation rules + `(PaneKey, endpointKey)` draft store with `submittedDraftRevision` check + 3-case mutation error state) + `TerminalInputDock` and inline quick-reply strip adhering to `NAV-P6`'s `36dp` Portrait/Tablet & `28dp` Landscape prompt-dock geometry:
    - Inline Portrait (`isMultiOpen == true`) strip for `agent != null && agentStatus == blocked && isLive && !isExited` inside the framed `HerdrWorkspaceGroup` card, pinning leading `[↑]`, `[↓]`, `[Enter]` followed by scrollable `[1]`..`[4]`, `[y]`, `[n]`, `[Space]`, `[Esc]`, `[^C]` + `REPLY ⤢` (switching to Vue 2 Fullscreen with focus request on the composer).
    - Full dock for `isMultiOpen == false` (`Vue 2` Fullscreen, Landscape, Tablet): quick-reply strip (`36dp`/`30dp`, when `blocked`, with leading `[↑]` `[↓]` `[Enter]` + `[1]`..`[4]` + `[y]` `[n]` `[Space]` `[Esc]` `[^C]`), collapsible `[KEYS ▸]` / `[KEYS ▾]` horizontal drawer (`36dp`/`30dp`, controls `28dp`/`24dp`: `ESC`, `TAB`, `↑`, `↓`, `←`, `→`, `ENTER`, `^C`, `SPACE`, `S-TAB`, `^D`, `^L`, `^Z`, `/`, `BS`, staying open across taps), shared per-pane FIFO queue for all quick-reply & `[KEYS ▸]` actions (including `/`) with invalidation on error/uncertain outcome/disconnect/generation change/endpoint edit/exit/close/paneId-changing move/non-blocked status, editable multi-line composer (`46dp`/`36dp` bar, `36dp`/`28dp` `KEYS`, field, `↵`/`NO ↵`, and `SEND` controls, revision-safe clearing), `agent.prompt` vs `pane.send_input` / `pane.send_text` routing with `isPassiveNav: false` + `expectedConnectionGeneration`, strict 3-case error matrix (`isOutcomeUnknown` warning vs retryable `RETRY` vs non-retryable `HerdrRpcError` `DISMISS`), post-input `+150ms`/`+600ms` refresh triggers (cancelled on newer accepted revision), `viewInsets.bottom` keyboard avoidance, and independent per-pane docks in `TAB-DUAL-TERM`.
- **Temporary restrictions**:
  - `[ACT ▸]` sheet (`tab.rename`, `plugin.action.list`/`invoke`, copy visible output, text size S/M/L), binary `RAW` + `ACT ▸` header action injection, and `MyApp` default cutover land in `TRM-P4`.
- **Acceptance**:
  - Widget & controller tests (`terminal_input_dock_test.dart`) verify Dark & Light themes across `390×780`, `768×1024`, `844×390`, `1024×768`: inline quick-replies visible iff `blocked` Agent (with `[↑]`, `[↓]`, `[Enter]` visible without scrolling at `390px`) + `REPLY ⤢` transition, shared FIFO ordering (`[↓]`, `[↓]`, `[Enter]` and `[KEYS ▸]` `/` wait sequentially without overtaking), queue invalidation on uncertain arrow outcome / generation change / loss of `blocked` eligibility / endpoint edit (including `keyId`), folded `pane_moved` draft migration, endpoint-edit draft eviction vs same-endpoint reconnect draft retention, revision-safe draft preservation when user edits during an in-flight `SEND`, strict 3-case error UI (`isOutcomeUnknown == true` vs `isRetryable == true` `RETRY` vs `isRetryable == false` / `HerdrRpcError` `DISMISS` only), `[KEYS ▸]` drawer immediate `390dp` visibility of arrows + multi-tap persistence & exact key payloads, `pane_exited` / `stale` disabled state, `36dp`/`28dp` prompt-dock heights + `844×390` compact bar edge taps + zero clipping, and independent dual docks on `TAB-DUAL-TERM`.
  - `anti_drift_guard_test.dart` and `make check` pass cleanly.
- **Technical notes**:
  - Expose a lightweight `FocusNode` / `requestComposerFocus(PaneKey)` signal on `TerminalController` so `REPLY ⤢` focuses the composer smoothly once Vue 2 Fullscreen finishes mounting.

### TRM-P4: `[ACT ▸]` Sheet (`tab.rename`, `plugin.action.invoke`, Copy, Text Size), Binary `RAW` Header Controls & `MyApp` Cutover
- **Scope**:
  - Implement `terminalHeaderActionsBuilder` (`MyApp.paneHeaderActionsBuilder` -> `FeedShellScreen.terminalHeaderActionsBuilder`) injecting strictly the binary **`RAW`** toggle (`28dp`/`24dp`, `aria-pressed` / `Semantics`, neutral outline OFF vs solid accent ON, zero `READ` text anywhere) in `isMultiOpen == true` (alongside `NAV-P6`'s borderless `⤢` + far-right `▴`) and **`RAW`** + **`ACT ▸`** in `isMultiOpen == false` (Vue 2 Fullscreen, `LAND-FEED-SPLIT`, `LAND-TERM-FULL`, `TAB-MASTER-DETAIL`, `TAB-DUAL-TERM`), preserving zero redundant `⤡` exit buttons where `‹ AGENTS`/`‹ SHELLS`/`‹ RAIL` exists.
  - Implement `[ACT ▸]` via `HerdrTopSheet` (`top: safeTop + 40dp`/`32dp`, flush `×`, zero meta badges):
    - `TERMINAL VIEW`: `RAW TUI VIEWPORT` `HerdrSwitch` (`48dp`/`40dp`), `TEXT SIZE` `HerdrSegmentedControl` (`48dp` `S`/`M`/`L` updating all terminal viewports uniformly for `readable` and `raw`), direct-tap `COPY VISIBLE OUTPUT` `HerdrCliRow` (`minHeight: 48dp`/`44dp`, trailing `▸`, `+ 2s Copied N lines` toast).
    - `TAB`: direct-tap `RENAME TAB` `HerdrCliRow` (`minHeight: 48dp`/`44dp`, trailing `▸`) opening centered `HerdrModalDialog` (`40dp`/`32dp` buttons + scaled-text scroll fallback) calling `tab.rename` with `1..128` validation.
    - `HOST PLUGIN ACTIONS`: lazy `plugin.action.list` cached per `(machineId, connectionGeneration)` with `isPassiveNav: true` + direct-tap `HerdrCliRow` entries (`▸`) calling `plugin.action.invoke` with full `PluginInvocationContext` and `isPassiveNav: false` + `PluginCommandLogInfo` `succeeded`/`failed`/`running` `plugin.log.list` status settlement.
  - Wire default `TRM` `paneBodyBuilder` and `paneHeaderActionsBuilder` in `app/lib/main.dart` (`MyApp`, preserving explicit constructor overrides for tests).
- **Temporary restrictions**:
  - None (`TRM` feature-complete).
- **Acceptance**:
  - **Automated PR gate** (required before squash-merge):
    - Integration & widget tests (`trm_integration_test.dart`, `terminal_actions_sheet_test.dart`) verify end-to-end `MyApp` cutover in Dark & Light themes across `390×780`, `768×1024`, `844×390`, `1024×768`: binary `RAW` header toggle (`OFF`/`ON`, zero `READ` or `DIAG` strings anywhere) + `[ACT ▸]` presence/absence rules (`isMultiOpen` vs stage/fullscreen), `HerdrTopSheet` `gap === 0` anchoring (`40dp`/`32dp`) + `HerdrSwitch` + `48dp` `TEXT SIZE` `S`/`M`/`L` scaling across inline/fullscreen/landscape/dual-pane + direct-tap `COPY VISIBLE OUTPUT` clipboard & toast, direct-tap `RENAME TAB` modal validation (`1.6x` scaled text safe) + `tab.rename` live `.acc-hdr` update, `plugin.action.list` caching per `connectionGeneration` + direct-tap `plugin.action.invoke` full `PluginInvocationContext` payload + `log.status` `succeeded`/`failed`/`running` -> `plugin.log.list` settlement inside a `success_response`, `TERM-PANE-CLOSED` still owned by `NAV` without invoking `paneBodyBuilder`, and full `NAV` regression suite passing with `MyApp` defaults wired.
    - `pure_dart_import_test.dart`, `design_system_boundary_test.dart`, `anti_drift_guard_test.dart`, `make check`, and `cd app && flutter build apk --release` pass cleanly.
  - **Owner manual device gate** (required before closing `TRM` as `done` / cutting `v0.4.0` release):
    - Connect to a live `herdr 0.9.0` host over SSH on real device/emulator (Portrait & Landscape), verify ANSI colors & link clicks in Readable (Agent) and `RAW` (Shell/TUI such as `htop`/`vim` or `lazygit`), verify `agent.prompt` vs `pane.send_input` on `blocked` vs `working`/`idle` agents + all `14` canonical `pane.send_keys` tokens (`escape`, `tab`, `shift+tab`, `space`, `ctrl+c`, `ctrl+d`, `ctrl+l`, `ctrl+z`, `left`, `down`, `up`, `right`, `enter`, `backspace`), test `RENAME TAB` and a host plugin action, and attach Dark & Light screenshots/notes to `#31` before `/sdp:approve TRM`.
- **Technical notes**:
  - Note `NAV`'s existing `feed_shell_screen_test.dart` / `nav_p4_feed_integration_test.dart` tests that specifically assert the standalone 20-line preview should explicitly pass `paneBodyBuilder: null` if testing the standalone `NAV` fallback, while `MyApp` integration tests verify `TRM` as the live default.
