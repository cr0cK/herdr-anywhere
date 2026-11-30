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

`TRM` builds on [`NAV`](NAV.md) (`v0.2`) and [`SSH`](SSH.md) (`v0.1`) to deliver interactive mobile terminal rendering and user input for `herdr-anywhere`, derived strictly from [`docs/protocol/herdr-protocol-22.json`](../protocol/herdr-protocol-22.json) (`herdr 0.9.0`). It replaces `NAV`'s standalone 20-line plain-text preview by plugging into `MyApp` and `FeedShellScreen`'s `paneBodyBuilder` and `terminalHeaderActionsBuilder` hooks (`PaneTerminalSlotArgs`) once `TRM-P4` wires the defaults in `MyApp`, delivering full ANSI SGR parsing off the UI thread (`TransportIsolate`), dual **Readable (`READ`)** vs **Raw (`RAW`)** terminal views with scrollback pagination and tail-lock, inline Portrait quick-reply approvals, a full-featured input dock (composer with `↵` / `NO ↵`, contextual quick-reply chips for `blocked` agents, and collapsible `[KEYS ▸]` drawer), text selection/copy and clickable URLs, and the **`[ACT ▸]`** top-anchored action sheet (`tab.rename`, `plugin.action.list` / `plugin.action.invoke`, copy visible output, and terminal text size).

## 1. Scope, `builds-on: NAV` Continuity & Explicit Boundaries

- **Continuity with `NAV` & `SSH`**:
  - Preserves every `SSH` §1–§6 transport, TOFU/Tailscale `check`, 6-slot RPC concurrency pool (`maxPassiveRpcs = 5` reserving 1 priority interactive slot), and fail-closed storage contract.
  - Preserves every `NAV` contract: 3-entity projection (`Workspaces`, `Agents`, `Shells`), verbatim `TabInfo.label` titles, `HerdrAgentIcon` (Agents only), `PaneStreamCoordinator` (`max 2` concurrent targeted streams per machine), Portrait 2-view `Liste ↔ Fullscreen` flow (including 2-finger horizontal swipe and `.acc-hdr` drag gestures), Landscape/Tablet adaptive stage headers (`32dp` / `36dp`), `HerdrTopSheet` overlay mechanics, `NAV` §4.0 `v0.2` `0px` CLI design system, AST anti-drift guard (`anti_drift_guard_test.dart`), `design_system_boundary_test.dart`, and `pure_dart_import_test.dart`.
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
  - **Control & non-SGR escape stripping**: Strips non-SGR CSI (`ESC [ ...`), non-OSC-8 OSC (`ESC ] ... BEL/ST`), DCS (`ESC P ... ST`), APC (`ESC _ ... ST`), PM (`ESC ^ ... ST`), SOS (`ESC X ... ST`), 2-byte `ESC` sequences, and C0 control bytes except `\n`, `\r`, and `\t`.
  - **Line semantics & bounds**:
    - Normalizes `\r\n` to `\n`.
    - Standalone `\r` (without following `\n`) resets the write cursor to column `0` of the current line and overwrites subsequent characters in place (supporting single-line progress bars such as `cargo`, `npm`, `pytest`), truncating leftover tail characters only when overwritten or cleared (`ESC [ K`).
    - Expands `\t` to `8`-column tab stops in `RAW` mode and `4` spaces in `READ` mode.
    - Clamps each line at `4096` UTF-16 code units, appending `'… [line truncated]'` and marking `AnsiLine.truncated = true`.
    - Clamps parsed output lines at max `1000` lines in `READ` mode and `500` lines in `RAW` mode (keeping the tail).
    - Never throws on arbitrary binary/UTF-8 lossy sequences or truncated escapes.

### 2.2 Design-System ANSI Palette (`app/lib/src/design_system/`)
- **AST anti-drift & boundary compliance**: All concrete `Color` resolution lives strictly inside `app/lib/src/design_system/` (`HerdrAnsiPalette` attached as a field on `HerdrThemeTokens` in `herdr_theme.dart`). Neither `app/lib/src/terminal/` nor `app/lib/src/navigation/` constructs `Color(...)` literals.
- **`HerdrAnsiPalette` (`@immutable`)**:
  - Holds 16 canonical Dark and Light base ANSI colors (`0..7` normal, `8..15` bright) tuned for WCAG AA (`>= 4.5:1` foreground readability against `tokens.bg` `#090d12` in Dark for `1..15` — with `0` `#475569` reserved as dark ANSI black for backgrounds/inverse and lifted to `#94a3b8` if ever emitted as `fg` with `bg == null` — and `>= 4.5:1` across all `0..15` against `#f2f4f7` in Light; Light mode maps bright yellow/cyan/white to deep ink-safe equivalents while keeping dark-bg blocks readable when `bg != null`):
    - **Dark (`#090d12` bg)**: `0:#475569`, `1:#f87171`, `2:#4ade80`, `3:#fbbf24`, `4:#60a5fa`, `5:#c084fc`, `6:#2dd4bf`, `7:#cbd5e1`, `8:#94a3b8`, `9:#fca5a5`, `10:#86efac`, `11:#fde047`, `12:#93c5fd`, `13:#d8b4fe`, `14:#5eead4`, `15:#f8fafc`.
    - **Light (`#f2f4f7` bg)**: `0:#1e293b`, `1:#b91c1c`, `2:#15803d`, `3:#854d0e`, `4:#1d4ed8`, `5:#7e22ce`, `6:#0f766e`, `7:#334155`, `8:#475569`, `9:#b91c1c`, `10:#15803d`, `11:#92400e`, `12:#1d4ed8`, `13:#7e22ce`, `14:#115e59`, `15:#0f172a`.
  - Resolves xterm-256 cube (`16..231`: `6×6×6` `[0, 95, 135, 175, 215, 255]`) and 24-step grayscale (`232..255`: `8 + 10*(idx-232)`), plus 24-bit RGB.
  - **Light-mode contrast guard**: Whenever the active theme is Light (`tokens.bg` luminance `> 0.5`) and an xterm-256 (`>= 16`) or RGB `fg` color is rendered without an explicit `bg` (`style.bg == null`), if its WCAG relative contrast against `tokens.bg` is `< 3.0:1` (e.g., bright yellow/pastel ANSI foregrounds emitted by CLI tools assuming a dark terminal), deterministically darken its RGB channels proportionally until contrast reaches `>= 4.5:1`.
  - **Modifiers**:
    - `inverse`: swaps resolved foreground and background colors (defaulting absent fg to `tokens.fg` and absent bg to `tokens.bg` before swapping).
    - `dim`: interpolates resolved foreground toward `tokens.muted` (`Color.lerp(fg, tokens.muted, 0.45)`) rather than using blanket widget `Opacity`.
    - `bold` maps to `FontWeight.w700`; `italic` maps to `FontStyle.italic`; `underline` + `strikethrough` combine via `TextDecoration.combine`; `linkUrl != null` adds underline + `tokens.accent` tint when no explicit `fg` is set.

### 2.3 Isolate Transport Pipeline (`app/lib/src/transport/`)
- **Nullable `lines` for Protocol 22 `pane.read`**:
  - Widen `ReadPaneOutput.lines` and `TransportPoolController.readPaneOutput(..., {int? lines = 20, ...})` from `int` to `int?`.
  - In `MachineTransportActor.readPaneOutput`, omit `'lines'` from the JSON `params` map whenever `command.lines == null` (required for `RAW` mode `source: 'visible'`), and pass `'lines': command.lines` when non-null (`READ` mode).
- **Off-UI-thread ANSI parsing (`readPaneAnsi`)**:
  - Add `ReadPaneAnsiOutput` command / `PaneAnsiReadResponse` message + `Future<ParsedPaneOutput> readPaneAnsi(...)` on `TransportPoolController` (decoding `PaneReadResult` AND executing `AnsiParser.parse(result.text, mode: mode)` inside `TransportIsolate` before crossing the `SendPort` boundary).
  - Return `ParsedPaneOutput(PaneReadResult result, AnsiDocument document, List<QuickReplyOption> quickReplies)` so zero ANSI regex/tokenization work ever runs on the Flutter UI thread.
  - Maintain full backward compatibility for existing `TransportPoolController.readPaneOutput(...)` (`NAV` standalone preview and tests).

## 3. Dual Modes (`READ` / `RAW`), Pagination, Tail-Lock & Refresh Lifecycle

### 3.1 View Mode Selection & Session Persistence
- **`TerminalViewMode`** (`read`, `raw`):
  - **Entity default**: `TerminalViewMode.read` when `agent != null` (**Agents**); `TerminalViewMode.raw` when `agent == null` (**Shells**).
  - **Local session override**: Tapping the `READ` / `RAW` chip in `.acc-hdr` / `LAND-TERM-FULL` topbar or changing `MODE` in `[ACT ▸]` stores an explicit override in memory keyed by `PaneKey(machineId, paneId)` for the active app session.
  - **Live promotion/demotion (`pane_agent_detected`)**: If a pane transitions `Shells -> Agents` or `Agents -> Shells` without an explicit user override on that `PaneKey`, its mode automatically updates to the new entity default (`READ` / `RAW`) and immediately fetches with the new parameters; if the user previously toggled the mode manually, keep their explicit choice.
  - **Pane move (`pane_moved`)**: Migrates mode override, scrollback depth, unsent composer draft, and last valid `ParsedPaneOutput` from `(machineId, previousPaneId)` to `(machineId, pane.paneId)`.

### 3.2 `READ` Mode (Reflowed Prose, Pagination & Tail-Lock)
- **Wire parameters**: `pane.read(pane_id: paneId, source: 'recent_unwrapped', format: 'ansi', strip_ansi: false, lines: depth)`.
- **Line depth**:
  - **Inline Portrait (`isMultiOpen == true`, `Vue 1`)**: Fixed `lines: 40`, bounded `maxHeight: 220dp`, zero `LOAD MORE` pagination bar (tapping `⤢` or `REPLY ⤢` opens Fullscreen with `200`-line history).
  - **Fullscreen / Landscape / Tablet (`isMultiOpen == false`)**: Starts at `lines: 200`.
- **Scrollback pagination (`200 → 500 → 1000`)**:
  - When `result.truncated == true` and current depth `< 1000` in non-multi-open mode, show a compact top inline action bar inside the scrollable viewport: **`LOAD MORE (200 → 500)`** (or **`LOAD MORE (500 → 1000)`**).
  - Tapping **`LOAD MORE`** sets `depth` to the next tier (`500`, then `1000`), triggers an immediate `readPaneAnsi`, and preserves the user's relative scroll position (`maxScrollExtent` delta adjustment post-layout so the lines currently on screen do not jump).
  - When `result.truncated == true` at `depth == 1000`, display a muted top header note: `SHOWING LAST 1000 LINES (TRUNCATED ON HOST)`.
- **Tail-lock & `↓ BOTTOM` chip**:
  - Starts with `autoScrollLocked = true`, keeping the viewport pinned to `maxScrollExtent` on initial load and subsequent output updates.
  - Scrolling upward `> 24dp` away from `maxScrollExtent` pauses `autoScrollLocked = false` and reveals a floating bottom-right `0px` CLI chip **`↓ BOTTOM`** (adding a `NEW` accent indicator if `PaneReadResult.revision` or `PaneInfo.revision` advances while paused).
  - Tapping **`↓ BOTTOM`** or scrolling back within `24dp` of the bottom animates/jumps to `maxScrollExtent` and restores `autoScrollLocked = true`.

### 3.3 `RAW` Mode (Exact Visible TUI Viewport)
- **Wire parameters**: `pane.read(pane_id: paneId, source: 'visible', format: 'ansi', strip_ansi: false, lines: null)` (`'lines'` omitted on the wire).
- **Rendering**:
  - Uses `JetBrains Mono` (`fontFeatures: HerdrTypography.disableLigatures`, `11.5sp` default / scaled by session text size `S`/`M`/`L`), `softWrap: false`, inside a horizontal `SingleChildScrollView` + vertical `SingleChildScrollView` (matching exact desktop terminal line breaks without wrapping tables or TUI borders).
  - Inline Portrait (`isMultiOpen == true`) constrains height to `maxHeight: 220dp` while allowing horizontal pan.
  - **Gesture coexistence (`NAV.md` §4.2)**: In Portrait Fullscreen (`Vue 2`), 1-finger horizontal drag pans the wide `RAW` grid normally; `NAV`'s 2-finger raw `Listener` locks scroll physics on `pointerCount >= 2` to switch prev/next session without conflict.

### 3.4 Text Selection, Copy & Clickable Hyperlinks
- **Selection**: Output text renders via `SelectionArea` + `Text.rich` (`SelectableRegion` preserving spans across ANSI style boundaries) so users can long-press and copy multi-line passages natively on iOS and Android without breaking scrollback gestures.
- **Copy visible output**: Available in `[ACT ▸]` (`COPY VISIBLE OUTPUT`), copying `document.plainText` via `Clipboard.setData` and displaying a `2s` inline feedback notice `Copied <N> lines` (disabled only when no output has loaded yet).
- **Hyperlinks**: Tapping any `AnsiSpan` with non-null `linkUrl` (`http://` or `https://`) invokes `MyApp.launchExternalUrl` (defaulting to `url_launcher` `LaunchMode.externalApplication`, preserving test overrides). Failed launches show a concise non-blocking `warn` banner (`Could not open URL: <uri>`).

### 3.5 Refresh Cadence & Lifecycle Error Matrix (`TerminalController`)
- **Single-flight ownership**: At most `1` in-flight `readPaneAnsi` per `PaneKey`, gated on `(readSeq, mountToken, machineId, paneId, connectionGeneration, requestedMode, requestedLines)`. Stale responses from folded, closed, mode-switched, or disconnected slots are discarded silently.
- **Triggers**:
  - Immediate fetch on pane mount, mode switch (`READ ↔ RAW`), `LOAD MORE`, manual `RETRY`, or `syncPhase == live` reconnect.
  - **Event-triggered debounce**: Whenever `PaneInfo.revision` advances or targeted `pane.scroll_changed` / `pane.agent_status_changed` arrives while visible and live, schedule a **`300ms`** trailing debounce coalescing with the safety poll.
  - **Post-input fast refresh**: After any successful input RPC (`agent.prompt`, `pane.send_input`, `pane.send_keys`, `pane.send_text`), schedule a fast refresh at **`+150ms`** and a follow-up check at **`+600ms`** (cancelled early if a `pane_output_changed` revision bump already arrived and refreshed).
  - **Visible-only safety poll**: **`2s`** single-flight fallback interval active only while mounted, visible (`!_routeInactive && !_lifecyclePaused`), and `phase == connected && syncPhase == live`.
- **Error & lifecycle states (`TERM-OFFLINE`, `TERM-EXITED`, `TERM-READ-ERR`, `TERM-PANE-CLOSED`)**:
  - `pane_closed` / `tab_closed` / `workspace_closed` / `HerdrRpcError('pane_not_found' | 'not_found')` on `pane.read` → `NAV` transitions the slot to `TERM-PANE-CLOSED` (`ClosedPaneTombstone`).
  - `SessionGraph.exitedPaneIds.contains(pane.paneId)`: Keep terminal output readable/scrollable/copyable and `READ`/`RAW` toggle active; display persistent `warn` banner **`PROCESS EXITED · Output read-only`**; disable composer, `SEND`, `[KEYS ▸]`, quick-reply chips, and `RENAME TAB`.
  - Host `freshness == stale` or `phase != connected`: Retain last valid `AnsiDocument` **without blanket container `opacity` dimming** (preserving `>= 4.5:1` contrast); display muted read-only footer **`Offline — terminal input disabled`**; disable mutating controls while **preserving any unsent composer draft** in memory until reconnection.
  - `PreviewParseError` (`FormatException`) or transient `HerdrTransportError` / `HerdrRpcError` on `pane.read`: Retain last valid `AnsiDocument` and display inline `danger`/`warn` banner with **`RETRY`** button (keeping Channel 2 alive).

## 4. User Input Dock, Quick-Reply Chips, `[KEYS ▸]` Drawer & `[ACT ▸]` Sheet

### 4.1 Priority RPC Routing & Non-Retry Safety
- **Interactive RPC priority**: Every mutating user-input and action RPC (`agent.prompt`, `pane.send_input`, `pane.send_keys`, `pane.send_text`, `tab.rename`, `plugin.action.invoke`) MUST pass `isPassiveNav: false` to `TransportPoolController.sendRpc` so it can always claim the dedicated `6`th priority slot in `MachineTransportActor` even if passive `pane.read` / `session.snapshot` calls saturate `maxPassiveRpcs = 5`. Read-only `plugin.action.list` passes `isPassiveNav: true` (`suppressCoupledRecoveryOnStalledOpen: true`).
- **No blind auto-retry on mutations**:
  - Mutating RPCs are **never** automatically retried.
  - On `HerdrTransportError` with `isOutcomeUnknown == true` (e.g., `timeout` or `disconnectedInFlight` after bytes were written), preserve the composer draft and display an inline `warn` banner: **`Send outcome uncertain — check terminal output before resending.`** with **`DISMISS`** (user may inspect output and tap **`SEND`** again).
  - On `HerdrTransportError` with `isOutcomeUnknown == false` (retryable pre-write error such as channel open failure), preserve the draft and show an inline `danger` banner with **`RETRY`** and **`DISMISS`**.
  - On `HerdrRpcError`, preserve the draft and show the concise error message (`err.message`) with **`DISMISS`**.

### 4.2 Quick-Reply Chips (`QuickReplyDetector`, Interview Navigation & Inline vs Dock Placement)
- **Visibility predicate**: Rendered **only** when `agent != null && pane.agentStatus == AgentStatus.blocked && isHostLive && !isExited`. Disappears automatically once `agentStatus` transitions away from `blocked`.
- **Leading interview-navigation cluster (always 1-tap visible without scrolling)**:
  - Both the Vue 1 inline `blocked` bar and the Vue 2 / Landscape / Tablet dock pin **`[↑]`**, **`[↓]`**, **`[Enter]`** (`accent` tint on `[Enter]`, `minWidth: 38dp` tactile buttons) at the very front of the quick-reply bar for effortless 1-thumb `↓ ↓ Enter` interview navigation.
  - **Rapid sequential navigation (FIFO queue)**: Consecutive taps on `[↑]`, `[↓]`, `[Space]`, or `[KEYS ▸]` buttons enqueue per-`PaneKey` FIFO so rapid multi-step arrow presses never drop or reorder while an earlier `pane.send_keys` RPC is in flight; each completed key RPC resets the `+150ms` / `+600ms` post-input fast refresh timers so the TUI selection cursor updates crisply.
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
  - Renders a compact `36dp` bar directly beneath the `220dp`-capped terminal body with the leading `[↑] [↓] [Enter]` cluster + horizontally scrollable remaining quick-reply chips plus a pinned trailing **`REPLY ⤢`** button (which opens Vue 2 Fullscreen with the composer auto-focused).
  - Non-blocked Agents and all Shells in `Vue 1` inline accordions show **zero** input bar (output preview only).

### 4.3 Full Input Dock (`Vue 2` Fullscreen, Landscape, Tablet)
- **Dock structure** (pinned at bottom of pane stage above `MediaQuery.viewInsetsOf(context).bottom`):
  1. **Send/error banner** (conditional): outcome-uncertain / error notice (`RETRY` / `DISMISS`).
  2. **Quick-reply strip** (conditional, `36dp` height): shown when `agent != null && agentStatus == blocked && isLive && !isExited`.
  3. **`[KEYS ▸]` horizontal overlay drawer** (conditional, `36dp` height): shown when `[KEYS]` toggle is active; single-row horizontal scroll of compact `0px` key buttons (`minWidth: 40dp`, `height: 28dp` inside `36dp` bar), ordered so arrows and common interview/TUI controls appear immediately at `390dp` without horizontal scrolling:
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
  4. **Composer bar** (`minHeight: 46dp`, `tokens.surfaceElevated`, `1px` `border` top):
     - Left button: **`KEYS ▸`** / **`KEYS ▾`** (`accent` active border/fill when open).
     - Text field (`HerdrTextField`-consistent `0px` CLI input, `maxLines: 4` auto-growing, monospace/UI clean text): placeholder `Reply to agent…` (`agent != null && blocked`), `Prompt agent…` (`agent != null`), or `Send command…` (`agent == null`).
     - Mode toggle chip inside/next to field: **`↵`** (send with Enter, default `true`, `accent` tone) vs **`NO ↵`** (`pane.send_text` raw text without trailing Enter, `neutral` tone).
     - Right CTA: **`SEND`** (`HerdrPrimaryButton` compact, enabled iff `isLive && !isExited && !isSending && text.isNotEmpty`, showing `…` while in flight).
- **Composer submission routing**:
  - When `agent != null && submitWithEnter == true && pane.agentStatus != AgentStatus.blocked`: invoke **`agent.prompt`** with `{'target': pane.paneId, 'text': text}` (omitting `wait` so the RPC returns immediately without blocking on completion).
  - Otherwise (all **Shells**, **blocked Agents**, or **`NO ↵`** mode):
    - If `submitWithEnter == true`: invoke **`pane.send_input`** with `{'pane_id': pane.paneId, 'text': text, 'keys': ['enter']}`.
    - If `submitWithEnter == false`: invoke **`pane.send_text`** with `{'pane_id': pane.paneId, 'text': text}`.
  - Draft text is kept in memory per `PaneKey` across mode toggles, view switches (`Liste ↔ Fullscreen`), and transient disconnects, and is cleared only upon confirmed RPC success.

### 4.4 Header Actions (`terminalHeaderActionsBuilder`) & `[ACT ▸]` Sheet
- **Header slot placement**:
  - **Vue 1 inline `.acc-hdr` (`isMultiOpen == true`)**: `terminalHeaderActionsBuilder` returns **only** the compact **`READ`** / **`RAW`** toggle chip (omitting `ACT ▸` so `390dp` Portrait headers remain unclipped).
  - **Vue 2 Fullscreen, `LAND-FEED-SPLIT`, `LAND-TERM-FULL`, `TAB-MASTER-DETAIL`, `TAB-DUAL-TERM` (`isMultiOpen == false`)**: `terminalHeaderActionsBuilder` returns **`READ`** / **`RAW`** toggle chip + **`ACT ▸`** button.
- **`[ACT ▸]` (`HerdrTopSheet`, adhering strictly to `NAV.md` §4.1)**:
  - Opens top-anchored beneath `HerdrTopBar` (`gap === 0`, right-aligned `maxWidth: 420dp` at `>= 600dp`, full width `< 600dp`), title **`PANE ACTIONS`**, `×` close button, reactive to `SessionStoreController`.
  - **Section 1 — `TERMINAL VIEW`**:
    - `MODE` selector row: **`READ`** | **`RAW`** (updates per-pane override and refreshes immediately).
    - `TEXT SIZE` selector row: **`S`** (`10.5sp`) | **`M`** (`12sp`, default) | **`L`** (`13.5sp`) (session-scoped preference applied across terminal viewports).
    - **`COPY VISIBLE OUTPUT`** `HerdrCliRow` (copies `document.plainText`, closes sheet, shows `2s` `Copied <N> lines` toast).
  - **Section 2 — `TAB`**:
    - **`RENAME TAB`** `HerdrCliRow` (showing current verbatim `TabInfo.label`, disabled when `!isHostLive || isExited`). Tapping pops `[ACT ▸]` and opens a centered `HerdrModalDialog` (`RENAME TAB`) pre-filled with current `TabInfo.label`: validates `trimmed.isNotEmpty && trimmed.length <= 128`, dispatches `tab.rename({'tab_id': pane.tabId, 'label': trimmed})` (`isPassiveNav: false`), disables inputs while saving, surfaces inline error if the RPC fails, and closes on success (`tab_renamed` updates `.acc-hdr` & rows live).
  - **Section 3 — `HOST PLUGIN ACTIONS`**:
    - Lazy-fetches `plugin.action.list` (`isPassiveNav: true`, `suppressCoupledRecoveryOnStalledOpen: true`) once per `(machineId, connectionGeneration)` (cached in memory on `TerminalController` / action registry; manual `RETRY` row on error).
    - Filters `PluginActionInfo` entries where `contexts.isEmpty` or `contexts` intersects `{pane, tab, workspace, global}`. If 0 actions exist after load, displays muted `No host plugin actions registered.` row.
    - Each action renders as a `HerdrCliRow` (`title`, `plugin_id` chip, optional `description`). Tapping invokes `plugin.action.invoke` (`isPassiveNav: false`) with `{ 'plugin_id': action.pluginId, 'action_id': action.actionId, 'context': { 'workspace_id': workspace?.workspaceId, 'workspace_label': workspace?.label, 'workspace_cwd': workspace?.worktree?.checkoutPath, 'worktree': workspace?.worktree?.toJson(), 'tab_id': tab?.tabId ?? pane.tabId, 'tab_label': tab?.label, 'focused_pane_id': pane.paneId, 'focused_pane_agent': agent?.agent ?? pane.agent, 'focused_pane_cwd': pane.foregroundCwd ?? pane.cwd, 'focused_pane_status': pane.agentStatus.wireValue, 'invocation_source': 'mobile_actions' } }`.
    - Shows inline invocation status inside `[ACT ▸]` (`Running…`, `ok` confirmation with action title, or `danger` RPC/transport error banner).

### 4.5 Adaptive Layout & Soft-Keyboard Compliance
- **Portrait (`390×780`)**:
  - `TERM-FULL-TRM`: `.acc-hdr` (`BLK` + agent icon + title + `READ` + `ACT ▸` + `⤡`), `24dp` swipe bar, ANSI viewport (`SelectionArea`), quick-reply strip (when `blocked`), collapsible `[KEYS ▸]` drawer, and composer dock pinned above keyboard insets (`viewInsets.bottom`).
  - `TERM-RAW-SHELL`: Shell `[free]` opens in `RAW` mode by default (`2D` pan), composer + `[KEYS ▸]` drawer, zero `HerdrAgentIcon` in `.acc-hdr`.
- **Landscape Phone (`844×390`, `height < 500dp`)**:
  - `LAND-FEED-SPLIT` and `LAND-TERM-FULL` use a compact single-line `40dp` composer bar (compact padding, `maxLines: 2` when unfocused) so the ANSI terminal viewport remains readable even at `390dp` total screen height; opening `[KEYS ▸]` overlays/stacks cleanly without overflowing the viewport.
- **Tablet (`1024×768`) & `TAB-DUAL-TERM`**:
  - Each pane in `TAB-DUAL-TERM` maintains independent `TerminalViewMode`, scrollback depth, tail-lock, draft text, `[KEYS ▸]` open state, and composer dock within its `50%` column without cross-pane state leakage.

## 5. Mockup Traceability (`docs/specs/mockups/TRM.html`)

All `19` states in `docs/specs/mockups/TRM.html` illustrate `TRM` rules using `NAV` §4.0's `0px` CLI tokens plus `TRM` §2.2 ANSI SGR tokens across Dark and Light themes:
1. **Group 1 — Inline Portrait (`Vue 1`)**: `TRM-INLINE-READ` (Agent ANSI inline preview + `READ` toggle), `TRM-INLINE-BLOCKED` (Agent `blocked` inline ANSI + leading `[↑]` `[↓]` `[Enter]` interview cluster + detected `[1]` `[2]` + `[y]` `[n]` `[Space]` `[Esc]` `[^C]` + `REPLY ⤢`), `TRM-INLINE-SHELL` (Shell `RAW` 2D pan inline preview, zero input bar).
2. **Group 2 — Fullscreen (`Vue 2`) & Dual Modes**: `TRM-FULL-READ` (Agent `READ` 200-line ANSI + `LOAD MORE` top bar + `↓ BOTTOM` tail-lock chip + `Prompt agent…` + `SEND`), `TRM-FULL-BLOCKED` (Agent `blocked` + leading `[↑]` `[↓]` `[Enter]` interview cluster + `[1]` `[2]` + `[y]` `[n]` `[Space]` `[Esc]` `[^C]` + composer), `TRM-FULL-KEYS` (`[KEYS ▾]` drawer expanded with `ESC` `TAB` `↑` `↓` `←` `→` `ENTER` `^C` `SPACE`..`BS` + `RAW` Shell), `TRM-FULL-RAW` (Shell `[free]` in `RAW` monospace grid with horizontal pan + `NO ↵` toggle), `TRM-FULL-LINKS` (ANSI links + active text selection copy state).
3. **Group 3 — `[ACT ▸]` & Tab Rename**: `TRM-ACT-SHEET` (`[ACT ▸]` top-anchored sheet showing `TERMINAL VIEW`, `TAB`, `HOST PLUGIN ACTIONS`), `TRM-ACT-RUNNING` (plugin action invocation feedback), `TRM-RENAME-MODAL` (centered `HerdrModalDialog` for `tab.rename`).
4. **Group 4 — Landscape & Tablet**: `TRM-LAND-SPLIT` (`844×390` `LAND-FEED-SPLIT` + compact composer), `TRM-LAND-FULL` (`844×390` `LAND-TERM-FULL` + `RAW` + `[KEYS ▾]` drawer), `TRM-TAB-MASTER` (`1024×768` `TAB-MASTER-DETAIL` with ANSI + `[↑]` `[↓]` `[Enter]` quick-replies + composer), `TRM-TAB-DUAL` (`1024×768` `TAB-DUAL-TERM` with independent left `blocked` Agent `READ` + `[↑]` `[↓]` `[Enter]` and right Shell `RAW` docks).
5. **Group 5 — Errors & Lifecycle**: `TRM-OFFLINE-STALE` (cached ANSI at full WCAG contrast + `Offline — terminal input disabled` + preserved draft), `TRM-PROCESS-EXITED` (`PROCESS EXITED · Output read-only` banner + disabled input), `TRM-SEND-UNCERTAIN` (`isOutcomeUnknown == true` warning banner + preserved draft + `DISMISS`), `TRM-READ-ERROR` (`PreviewParseError` / RPC read error banner with `RETRY` preserving cached ANSI).

---

## Plans

### TRM-P1: Pure-Dart ANSI SGR Parser, Quick-Reply Detector, Design-System ANSI Palette & Isolate Plumbing
- **Scope**:
  - Create `app/lib/src/terminal/` (`AnsiColor`, `AnsiStyle`, `AnsiSpan`, `AnsiLine`, `AnsiDocument`, `AnsiParser`, `QuickReplyOption`, `QuickReplyDetector`, `ParsedPaneOutput`) strictly pure Dart, updating `app/test/protocol/pure_dart_import_test.dart` to enforce `lib/src/terminal/` isolation and allow `src/terminal/` from `src/transport/`.
  - Add `HerdrAnsiPalette` (16-color Dark & Light WCAG AA palettes, xterm-256 cube & grayscale, Light-mode luminance contrast darkening for `bg == null` fg colors `< 3.0:1`, `inverse` swap, `dim` lerp) to `HerdrThemeTokens` in `app/lib/src/design_system/herdr_theme.dart` (preserving `design_system_boundary_test.dart` and `anti_drift_guard_test.dart`).
  - Widen `ReadPaneOutput.lines` / `TransportPoolController.readPaneOutput(lines:)` to `int?` (omitting `'lines'` when `null` in `MachineTransportActor.readPaneOutput`) and add `ReadPaneAnsiOutput` / `PaneAnsiReadResponse` / `TransportPoolController.readPaneAnsi(...)` executing `PaneReadResult` decoding + `AnsiParser.parse` + `QuickReplyDetector.detect` inside `TransportIsolate`.
  - Add `PluginActionInfo.fromJson` / `PluginInvocationContext` serialization helpers if missing in `app/lib/src/protocol/plugin_models.dart` (or verify existing `PluginActionInfo` and add `tabRename`, `paneSendText`, `paneSendKeys`, `paneSendInput`, `agentPrompt`, `pluginActionList`, `pluginActionInvoke` typed helpers on `TransportPoolController` if appropriate, passing `isPassiveNav: false` for all mutations).
- **Temporary restrictions**:
  - `MyApp` retains `paneBodyBuilder == null` (standalone `NAV` 20-line preview) until `TRM-P4`; UI widgets land in `TRM-P2`..`TRM-P4`.
- **Acceptance**:
  - Pure-Dart unit tests (`app/test/terminal/ansi_parser_test.dart`, `app/test/terminal/quick_reply_detector_test.dart`) verify all CSI SGR codes (including `;` and `:` 256/RGB forms), OSC 8 + plain URL extraction (rejecting `javascript:`/`file://`), `\r` overwrite, `\t` expansion (`8`-col `RAW` vs `4`-space `READ`), `4096` code-unit line clamp, `1000`/`500` line caps, binary/truncated escape resilience, and `QuickReplyDetector` 12-line consecutive numbered option scanning.
  - Design-system tests (`herdr_theme_and_primitives_test.dart`) verify Dark & Light `HerdrAnsiPalette` contrast (`>= 4.5:1` on `1..15` + guarded `0` in Dark and `0..15` in Light against `tokens.bg`, Light-mode darkening of low-contrast 256/RGB fg colors, `inverse`, `dim`).
  - Transport tests (`transport_actor_test.dart`) verify `'lines'` omission when `lines == null`, `readPaneAnsi` off-UI-thread isolate parsing, and `isPassiveNav: false` routing for mutating RPCs.
  - `pure_dart_import_test.dart`, `design_system_boundary_test.dart`, `anti_drift_guard_test.dart`, and `make check` pass cleanly.
- **Technical notes**:
  - `app/lib/src/protocol/plugin_models.dart` already defines `PluginActionInfo`; verify its `contexts` field and add `WorkspaceWorktreeInfo.toJson()` / `PluginActionInvokeRequest` helpers cleanly without duplicating protocol models.

### TRM-P2: `TerminalController` Engine & Dual-Mode (`READ`/`RAW`) ANSI Viewport
- **Scope**:
  - Implement `TerminalController` (managing per-`PaneKey` `TerminalViewMode` overrides with entity defaults `read` for Agents / `raw` for Shells, `pane_agent_detected` promotion/demotion auto-switch when un-overridden, `pane_moved` state migration, `READ` depth `40` inline vs `200 → 500 → 1000` pagination, `autoScrollLocked` + `> 24dp` pause + `NEW` indicator, single-flight `(readSeq, mountToken, connectionGeneration, mode, lines)` guard, `300ms` event debounce + `2s` visible safety poll + `+150ms`/`+600ms` post-input refresh, `pane_exited`, offline/stale retention, and error states).
  - Implement ANSI viewport widgets in `app/lib/src/terminal_ui/` (or `app/lib/src/navigation/` — outside `design_system/`, using `HerdrThemeTokens` & `HerdrAnsiPalette` exclusively): `HerdrTerminalViewport` (`READ` reflowed `SelectionArea` + `LOAD MORE` scroll-offset preservation + `↓ BOTTOM` chip; `RAW` 2D scroll + `softWrap: false` cooperating with `NAV`'s 2-finger swipe `Listener`; `http`/`https` link taps via `MyApp.launchExternalUrl`), `TERM-OFFLINE`, `TERM-EXITED`, and `TERM-READ-ERR` banners.
- **Prototype**:
  - **Before** finalizing `TRM-P2`, run a focused automated simulator + optional `HERDR_LIVE_SOCKET_PATH` check verifying: (a) `herdr 0.9.0` `pane.read` with `source: 'visible'`, `format: 'ansi'`, `strip_ansi: false`, omitted `lines`, (b) `pane.send_keys` canonical key strings (`escape`, `tab`, `shift+tab`, `space`, `ctrl+c`, `ctrl+d`, `ctrl+l`, `ctrl+z`, `left`, `down`, `up`, `right`, `enter`, `backspace`), and (c) `agent.prompt(target: paneId)` vs `pane.send_input` on `blocked` vs `working`/`idle` agents. **Pass criteria**: Protocol 22 request/response conformance passes in `mock_ssh_integration_test.dart` / `transport_actor_test.dart`; **Fail fallback**: park with `blocked` stamp if `herdr 0.9.0` requires different key names or omits a parameter.
- **Temporary restrictions**:
  - Interactive composer, quick-reply chips, `[KEYS ▸]` drawer, `[ACT ▸]` sheet, and `MyApp` default wiring land in `TRM-P3` and `TRM-P4`.
- **Acceptance**:
  - Widget & unit tests (`terminal_controller_test.dart`, `terminal_viewport_test.dart`) verify Dark & Light rendering across `390×780`, `768×1024`, `844×390`, `1024×768`: entity default `READ`/`RAW`, live `pane_agent_detected` switch, `pane_moved` migration, `200 → 500 → 1000` `LOAD MORE` scroll preservation + cap banner, `> 24dp` tail-lock pause + `↓ BOTTOM` chip, `RAW` 2D pan + 2-finger swipe coexistence, `SelectionArea` multi-span selection, link launch + error notice, `pane_exited` read-only banner, stale retention without opacity dimming, and `PreviewParseError` `RETRY`.
  - `anti_drift_guard_test.dart` and `make check` pass cleanly.
- **Technical notes**:
  - Keep `PaneTerminalSlotArgs` unchanged; extract `TabInfo` from `args.sessionStore.stateFor(args.machineId)?.snapshot` when needed for display metadata.

### TRM-P3: Interactive Input Dock — Composer, Quick-Reply Chips & Collapsible `[KEYS ▸]` Drawer
- **Scope**:
  - Implement `TerminalInputController` + `TerminalInputDock` and inline quick-reply strip:
    - Inline Portrait (`isMultiOpen == true`) strip for `agent != null && agentStatus == blocked && isLive && !isExited` pinning leading `[↑]`, `[↓]`, `[Enter]` followed by scrollable `[1]`..`[4]`, `[y]`, `[n]`, `[Space]`, `[Esc]`, `[^C]` + `REPLY ⤢` (switching to Vue 2 Fullscreen with focus request on the composer).
    - Full dock for `isMultiOpen == false` (`Vue 2` Fullscreen, Landscape, Tablet): quick-reply strip (when `blocked`, with leading `[↑]` `[↓]` `[Enter]` + `[1]`..`[4]` + `[y]` `[n]` `[Space]` `[Esc]` `[^C]`), collapsible `36dp` `[KEYS ▸]` / `[KEYS ▾]` horizontal drawer (`ESC`, `TAB`, `↑`, `↓`, `←`, `→`, `ENTER`, `^C`, `SPACE`, `S-TAB`, `^D`, `^L`, `^Z`, `/`, `BS`, staying open across taps), FIFO per-pane key queue preserving rapid sequential `[↑]`/`[↓]` taps without dropping, multi-line composer (`↵` vs `NO ↵` toggle, per-`PaneKey` in-memory draft preservation, `SEND`), `agent.prompt` vs `pane.send_input` / `pane.send_text` routing with `isPassiveNav: false`, non-retry safety (`isOutcomeUnknown == true` warning banner vs retryable `RETRY` vs `HerdrRpcError` banner), post-input `+150ms`/`+600ms` refresh triggers, `viewInsets.bottom` keyboard avoidance, compact `40dp` Landscape composer mode (`844×390`), and independent per-pane docks in `TAB-DUAL-TERM`.
- **Temporary restrictions**:
  - `[ACT ▸]` sheet (`tab.rename`, `plugin.action.list`/`invoke`, copy visible output, text size S/M/L), `READ`/`RAW` + `ACT ▸` header action injection, and `MyApp` default cutover land in `TRM-P4`.
- **Acceptance**:
  - Widget tests (`terminal_input_dock_test.dart`) verify Dark & Light themes across `390×780`, `768×1024`, `844×390`, `1024×768`: inline quick-replies visible iff `blocked` Agent (with `[↑]`, `[↓]`, `[Enter]` visible without scrolling at `390px`) + `REPLY ⤢` transition, FIFO rapid sequential `[↑]`/`[↓]`/`[Space]` tap ordering without dropped keystrokes, composer `agent.prompt` vs `pane.send_input` vs `pane.send_text` (`↵` / `NO ↵`), draft preservation across mode switches / offline / send errors, `isOutcomeUnknown == true` non-auto-retry banner, `[KEYS ▸]` drawer immediate `390dp` visibility of arrows + multi-tap persistence & exact key payloads, `pane_exited` / `stale` disabled state, `844×390` zero clipping, and independent dual docks on `TAB-DUAL-TERM`.
  - `anti_drift_guard_test.dart` and `make check` pass cleanly.
- **Technical notes**:
  - Expose a lightweight `FocusNode` / `requestComposerFocus(PaneKey)` signal on `TerminalController` so `REPLY ⤢` focuses the composer smoothly once Vue 2 Fullscreen finishes mounting.

### TRM-P4: `[ACT ▸]` Sheet (`tab.rename`, `plugin.action.invoke`, Copy, Text Size), Header Controls & `MyApp` Cutover
- **Scope**:
  - Implement `terminalHeaderActionsBuilder` injecting `READ`/`RAW` toggle in `isMultiOpen == true` and `READ`/`RAW` + `ACT ▸` in `isMultiOpen == false` (Vue 2 Fullscreen, `LAND-FEED-SPLIT`, `LAND-TERM-FULL`, `TAB-MASTER-DETAIL`, `TAB-DUAL-TERM`).
  - Implement `[ACT ▸]` via `HerdrTopSheet` (`TERMINAL VIEW`: `MODE`, session `TEXT SIZE` `S`/`M`/`L`, `COPY VISIBLE OUTPUT` + `2s` `Copied N lines` toast; `TAB`: `RENAME TAB` opening centered `HerdrModalDialog` calling `tab.rename` with `1..128` validation; `HOST PLUGIN ACTIONS`: lazy `plugin.action.list` cached per `(machineId, connectionGeneration)` with `isPassiveNav: true` + `plugin.action.invoke` with full `PluginInvocationContext` and `isPassiveNav: false` + inline status feedback).
  - Wire default `TRM` `paneBodyBuilder` and `paneHeaderActionsBuilder` in `app/lib/main.dart` (`MyApp`, preserving explicit constructor overrides for tests).
- **Temporary restrictions**:
  - None (`TRM` feature-complete).
- **Acceptance**:
  - **Automated PR gate** (required before squash-merge):
    - Integration & widget tests (`trm_integration_test.dart`, `terminal_actions_sheet_test.dart`) verify end-to-end `MyApp` cutover in Dark & Light themes across `390×780`, `768×1024`, `844×390`, `1024×768`: `READ`/`RAW` header toggle + `[ACT ▸]` presence/absence rules (`isMultiOpen` vs stage/fullscreen), `HerdrTopSheet` `gap === 0` anchoring + `TEXT SIZE` `S`/`M`/`L` scaling + `COPY VISIBLE OUTPUT` clipboard & toast, `RENAME TAB` modal validation + `tab.rename` live `.acc-hdr` update, `plugin.action.list` caching per `connectionGeneration` + `plugin.action.invoke` full `PluginInvocationContext` payload & feedback, `TERM-PANE-CLOSED` still owned by `NAV` without invoking `paneBodyBuilder`, and full `NAV` regression suite passing with `MyApp` defaults wired.
    - `pure_dart_import_test.dart`, `design_system_boundary_test.dart`, `anti_drift_guard_test.dart`, `make check`, and `cd app && flutter build apk --release` pass cleanly.
  - **Owner manual device gate** (required before closing `TRM` as `done` / cutting `v0.4.0` release):
    - Connect to a live `herdr 0.9.0` host over SSH on real device/emulator (Portrait & Landscape), verify ANSI colors & link clicks in `READ` (Agent) and `RAW` (Shell/TUI such as `htop`/`vim` or `lazygit`), send prompts + `blocked` quick-replies + `[KEYS ▸]` (`Ctrl+C`, arrows), test `RENAME TAB` and a host plugin action, and attach Dark & Light screenshots/notes to the `TRM` tracking issue before `/sdp:approve TRM`.
- **Technical notes**:
  - Note `NAV`'s existing `feed_shell_screen_test.dart` / `nav_p4_feed_integration_test.dart` tests that specifically assert the standalone 20-line preview should explicitly pass `paneBodyBuilder: null` if testing the standalone `NAV` fallback, while `MyApp` integration tests verify `TRM` as the live default.
