---
code: TRM
status: active
version: v0.4
created: 2026-11-30
builds-on: NAV
tracking: "#31"
owner: cr0cK
---

# herdr-anywhere — TRM specification

`TRM` builds on [`NAV`](NAV.md) (as it stands through `NAV-P9`) to make a desktop terminal read
and answer well on a phone. It replaces `NAV`'s 20-line plain-text preview with a faithful ANSI
rendering of the pane, in two modes: **Readable** (logical lines reflowed to the phone's width,
the default for Agents) and **`RAW`** (the desktop screen, cell for cell, with horizontal pan,
the default for Shells). It adds an input dock under the terminal: a fixed row of keys (arrows,
`ENTER`, `ESC`, `TAB`, `^C`) with a drawer for rare keys, quick replies when an Agent is blocked on
a question, and a composer whose default input is **voice**, through the phone's own speech
recognizer, hold to talk. Everything is derived from
[`docs/protocol/herdr-protocol-22.json`](../protocol/herdr-protocol-22.json); no host-side change
is needed.

## 1. Scope

- **Kept from `NAV`**: everything `NAV` delivers stays as it is (session store, feeds, the
  `NAV-HOSTS` root, routes and system back, headers, `FeedAgentSwitcher`, `PaneStreamCoordinator`
  and its `max 2` targeted streams per machine, the stream and preview error states,
  `TERM-PANE-CLOSED`), except the three points below.
- **Replaced in `NAV`**:
  - The terminal body: `TRM` supplies `paneBodyBuilder`, so every place `NAV` renders
    `FeedPanePreviewBody` (inline accordion, Portrait Fullscreen, `LAND-TERM-FULL`, landscape and
    tablet stages) renders the `TRM` terminal instead. The `TRM` terminal sits inside `NAV`'s
    body chrome: the meta line, the banners with their retry, and the route to
    `TERM-PANE-CLOSED` (`pane_not_found`, or `not_found` on `pane.read`) stay `NAV`'s, rendered
    by `NAV` around the builder's output; `paneBodyBuilder` supplies only the output area (and,
    from `TRM-P3`, the dock below it). The terminal reports its read state to `NAV` (the latest
    read error with its `NAV` §4.4 kind, a parse failure, pane gone) through the slot arguments,
    and `NAV`'s banner `RETRY` calls the terminal's own read retry, while the `STREAM DEGRADED`
    tap keeps `NAV`'s target, `PaneStreamCoordinator.retryStream` (the terminal reads again once
    the stream recovers); `NAV` routes pane gone to `TERM-PANE-CLOSED` as it does today. The inline meta line keeps `NAV`'s inline form, with no
    sync status. Under `STREAM DEGRADED` the `TRM` terminal keeps rendering, since its reads go
    on.
  - The trailing header cell that `NAV` reserves before `!N` (`terminalHeaderActionsBuilder`) is
    the **`RAW` toggle** (§5), not a `⋮` opening a PANE ACTIONS sheet. There is no PANE ACTIONS
    sheet. This PR updates `NAV.md` accordingly.
  - The `NAV` refresh cadence (`500ms` debounce, `2s` poll, `20` plain lines) applies only to
    `NAV`'s standalone preview; the `TRM` terminal refreshes as §2.3 says.
- **Out of scope**, each with where it goes:
  - App preferences, an external transcription model, the recognizer's on-device policy, and the
    dictation language: issue [#81](https://github.com/cr0cK/herdr-anywhere/issues/81), future
    spec `PREF`.
  - Pane actions: renaming a tab, host plugin actions (`plugin.action.*`), a copy-all action.
  - Typing straight into the pane key by key (every keystroke sent live): input always goes
    through the composer or the key chips (§6).
  - Mouse reporting, the cursor, inline images (`pane.graphics.*`), and the host's own scrollback
    navigation (`pane.scroll`, `pane.copy_*`).
  - Resizing the desktop pane to the phone's width: `pane.resize` moves splits on the desktop and
    would change the owner's desktop layout.

## 2. Reading the pane

### 2.1 What is read

- **Readable**: `pane.read` with `source: recent_unwrapped`, `format: ansi`, `strip_ansi: false`.
  `recent_unwrapped` joins the rows the host soft-wrapped at the desktop width back into logical
  lines; rows a program broke itself (most agent TUIs draw their own line breaks) stay separate
  lines.
- **`RAW`**: `pane.read` with `source: visible`, `format: ansi`, `strip_ansi: false`, and no
  `lines` (the host returns the whole screen): the rows of the desktop screen as they are now, no
  scrollback.
- `lines` (Readable only) starts at `400` and grows when the user scrolls to the top of what is
  loaded: `400` → `1200` → `3000`, the cap. The host counts `lines` in rendered rows before
  unwrapping, so the logical line count is lower; that is expected.
- Reaching the top loads the next step, until the cap; there is no exhaustion check (the
  protocol gives no reliable signal, and the cap bounds the cost to two extra reads). A refresh at the same depth that returns the same text updates only `revision`
  and `truncated` (and the `EARLIER OUTPUT NOT LOADED` line with it). At the cap,
  when the result has `truncated: true`, the top of the document shows one muted line
  `EARLIER OUTPUT NOT LOADED`. `TRM-P1`'s prototype records what `truncated` means on the host,
  and this rule is corrected there if it differs.

### 2.2 Parsing

- The text is parsed into lines of styled runs off the UI isolate, so a `3000`-line read never
  drops a frame.
- **SGR** (`ESC [ … m`) is applied: reset (`0`), bold (`1`), dim (`2`), italic (`3`), underline
  (`4`, and `4:x` styles drawn as a single underline), inverse (`7`), hidden (`8`), strikethrough
  (`9`), their resets (`21`–`29`), the 8 + 8 bright foreground and background colors (`30`–`37`,
  `90`–`97`, `40`–`47`, `100`–`107`), the 256-color palette (`38;5;n`, `48;5;n`), truecolor
  (`38;2;r;g;b`, `48;2;r;g;b`, colon forms included), and the defaults (`39`, `49`). Blink (`5`,
  `6`) and unknown parameters are ignored, never shown.
- **Every other escape sequence is removed without a trace**: CSI sequences other than SGR, OSC
  (except OSC 8, below), DCS, APC, PM, SOS, and a lone `ESC`. A sequence cut at the end of the
  text is dropped.
- **OSC 8 hyperlinks** keep their text, styled as a link, and carry their URI (§4.3).
- **Control characters**: `\n` ends a line; `\t` advances to the next multiple of 8 columns;
  `\r`, `BEL`, `BS` and every other C0 or C1 control are removed.
- A malformed sequence never throws: the parser drops it and goes on. A string sequence (OSC,
  DCS, APC, PM, SOS) ends at its terminator (`BEL` or `ESC \\`) or, when it has none, at the end
  of its line: everything from its start to there is dropped, and parsing resumes on the next
  line. A CSI with no final byte ends at the first byte outside its parameter and intermediate
  ranges, which is kept. C1 controls are recognized only in their 7-bit `ESC` forms; a code point
  in `U+0080`–`U+009F` is removed on its own, and what follows it is ordinary text. A parse that fails anyway
  keeps the last good render and shows `NAV`'s `NAV-PANE-PREVIEW-ERROR` banner.

### 2.3 Refresh

- A read starts when the pane becomes visible and live (`NAV`'s visible-pane calculation, the
  same one its preview uses, sheets over the feed included), when the pane's `revision` grows,
  when `NAV`'s targeted `pane.scroll_changed` or `pane.agent_status_changed` arrives for it (a
  desktop scroll changes `visible` without a new revision), when the pane's targeted stream
  returns to `active` (its replacement acknowledged after `STREAM DEGRADED`), when the mode or
  depth changes, and
  right after an input is sent (§6.4).
- Reads are single-flight per pane, source and format: a read never shares its result with a
  read of another source or format (`NAV`'s plain-text read, for one), and a trigger during a
  read schedules exactly one more read when it ends. `PaneStreamCoordinator`'s single-flight gate
  is keyed on `(machineId, paneId, source, format)`. Triggers within `100ms` are coalesced. A result is applied only if it still matches
  the pane, connection generation, source and depth on screen; otherwise it is dropped.
- While the terminal is visible and nothing triggers, a fallback read runs every `2s`. A result
  whose text equals the one on screen is not re-rendered, but still clears an error shown.
- Reads stop when the terminal leaves the screen, when the app is paused, and when the host is
  not `connected` with `syncPhase == live`; the last render stays, under `NAV`'s stale states.
- Errors follow `NAV` §4.4's matrix as it stands (pane gone → `TERM-PANE-CLOSED`, transient →
  last render kept with `STALE · RETRY`).

## 3. Rendering

### 3.1 Colors and theme

- **The terminal body is always dark**, in both app themes: background `ansi-bg` and default
  foreground `ansi-fg` are the dark terminal tokens. The chrome around it (headers, dock, banners)
  follows the app theme.
- Palette colors `0`–`15` map to `HerdrAnsiPalette`'s 16 tokens, each readable at `>= 4.5:1` on
  `ansi-bg` (`0` and `8` excepted: black and bright black are meant to be dark). The 256-color cube
  and greys are computed as xterm defines them. Truecolor is drawn as sent.
- Bold does not brighten a color. Dim draws the foreground at 60% toward the background. Inverse
  swaps the effective foreground and background, defaults included. Hidden text keeps its width
  and draws nothing.

### 3.2 Font and cells

- Text is JetBrains Mono, ligatures off, at the terminal text size (§4.2). One line height for
  both modes, 1.32 times the text size (the kit's `text-term-raw`), so box-drawing verticals
  (`│`) on consecutive lines touch. `NAV`'s `text-terminal` (1.4) stays its standalone preview's.
- Width is counted per grapheme cluster: one cell, two for East Asian wide characters and
  emoji presentation sequences; combining marks add nothing to their base. `RAW` columns and the
  Readable rule-line truncation (§3.3) count in cells.
- In `RAW`, each cluster is placed at its column on a fixed cell grid, so a row with wide
  clusters stays aligned with its neighbours even when the fallback font's glyph is not exactly
  two cells wide.
- Box-drawing (`U+2500`–`U+257F`), block elements (`U+2580`–`U+259F`) and the Powerline glyphs
  (`U+E0A0`–`U+E0A2`, `U+E0B0`–`U+E0B3`) render from the bundled JetBrains Mono. Braille spinners
  (`U+2800`–`U+28FF`), East Asian characters and emoji render from the platform's fallback fonts.
  A Private Use Area code point (`U+E000`–`U+F8FF`, planes 15 and 16) the bundled font lacks (Nerd
  Font icons) is replaced by blank cells of its width before layout, so it never shows as a tofu
  box.

### 3.3 Readable mode

- Each logical line wraps at the body's width, after the last space that fits; the space at the
  break is not drawn. A run of non-space cells wider than the body (a URL, a hash) breaks at any
  cell. No hyphen is added.
- **Hanging indent**: the continuation rows of a wrapped line start at the column of its first
  non-space cell, when that column is under a third of the body's width; otherwise at column 0.
- **Rule lines**: a line made only of box-drawing characters and spaces (`────`, `╭────╮`,
  `╰────╯`) is cut at the body's width instead of wrapped.
- **Frame closers**: a line wider than the body that ends with a vertical box-drawing character
  (`│ ┃ ║`) loses that character and the default-background spaces before it; the rest wraps as
  usual. A frame wider than the body is drawn open on the right (its top and bottom rules are cut,
  above), instead of a right border that zigzags or wraps onto rows of its own. A frame that fits
  keeps its right border.
- Trailing spaces with the default background are trimmed; spaces with a background color are
  kept.
- **Tail lock**: when the view is at the bottom, new output keeps it at the bottom. When the user
  has scrolled up, new output never moves the visible text, and the `TerminalTailChip` shows at
  the bottom right of the body; tapping it scrolls to the bottom. It hides once the view is at the
  bottom.
- Scrolling to the top loads more history (§2.1) and keeps the visible text in place. The view is
  anchored on the first line it shows; on a refresh, the old and new texts are aligned on their
  longest common run of consecutive lines (at least 3, the one nearest the anchor when several
  tie), and the anchor moves to its line in the new text. When the run places the anchor's line
  before the new text's first line (the host's history rolled past it), the view clamps to the
  earliest line kept. When no such run exists, the anchor's fate is unknown and the view keeps its
  distance from the bottom.

### 3.4 `RAW` mode

- Rows are drawn as sent, never wrapped; the grid's width is the widest row, in cells. Each row
  keeps the spaces the host sent, trailing ones included, so columns stay aligned.
- The body pans horizontally and vertically when the grid is larger than it. On entering `RAW`
  and on every pane switch, the view shows the top-left of the bottom rows (the rows a shell
  prompt is on).
- `RAW` shows the visible screen only: there is no history to scroll back to in `RAW`; Readable
  has it.
- No cursor is drawn: the protocol does not give its position.

### 3.5 Inline accordions

- An open accordion in a Vue 1 list renders the same terminal, in the pane's current mode, within
  `NAV`'s inline height cap: the last lines that fit, always at the bottom. It does not scroll
  and loads no history; Fullscreen does.
- It has no `RAW` toggle, no composer, and no key row. It shows the quick replies row (§6.3) when
  the Agent is blocked.

## 4. Gestures, text size, selection

### 4.1 Gestures on the body

- One finger: scrolls (Readable), pans (`RAW`).
- Two fingers: either a pinch (§4.2) or `NAV`'s horizontal two-finger swipe to the previous or
  next pane (Fullscreen only). Whichever threshold trips first owns the gesture until every finger
  lifts: the swipe at `|dx| >= 48dp && |dx| > |dy| * 1.3`, the pinch when the distance between the
  fingers changes by 20%. One listener decides both (the one `NAV` uses for the swipe); when both
  trip on the same pointer event, the swipe wins. One-finger scroll and system back are
  untouched.

### 4.2 Text size

- A pinch on a Fullscreen, `LAND-TERM-FULL` or stage terminal body changes the terminal text size, snapping to `11`, `13` or `15`
  (the kit's three type sizes) when the fingers lift; the default is `11`.
- An inline accordion does not pinch (a second finger there belongs to the feed's scroll); it
  shows the stored size.
- The size is one value for the device: it applies to every terminal, in both modes, inline
  included, and survives restarts (stored locally, not in secure storage).
- While pinching, the text scales live; in a scrollable body the line under the pinch's centre
  stays under it.
- The pinch, and the one listener of §4.1, wrap every terminal body that pinches; the two-finger
  swipe is active only where `NAV` has it (Portrait Fullscreen). In `RAW` the pinch wins over the
  pan once a second finger lands: the pan stops where it is.

### 4.3 Selection and links

- Long-press selects text; the system selection handles and menu (copy, select all) apply.
  Selection covers the rows built (`SelectionArea` registers only built rows: those on screen and
  the list's small cache around them); select all selects those, not the whole loaded history.
  While a selection is active, reads go on but their results are held, not rendered, so no
  selected row changes; the latest held result is applied when the selection clears.
- Copied text is rebuilt from the logical lines: a line break where the source has one, none
  where Readable wrapped, and no hanging-indent spaces.
- Copied text is plain: no escape sequence, trailing default-background spaces trimmed.
- `http://` and `https://` URLs in the text, and OSC 8 links with those schemes, are drawn
  underlined in `ansi-link`; a tap opens them in the system browser (`url_launcher`). Other
  schemes stay plain text.

## 5. The `RAW` toggle

- The cell before `!N` in the Portrait Fullscreen header and in `LAND-TERM-FULL`'s header, and in
  the `actions` slot of each landscape and tablet stage header, is a `HerdrTopBarIconCell` with the
  `raw` icon (Material `Icons.terminal`): muted when the pane is in Readable, accent when it is in `RAW`. A tap switches that
  pane's mode.
- Default mode: Readable for an Agent, `RAW` for a Shell. A pane promoted to an Agent or demoted
  to a Shell (`pane_agent_detected`) keeps the mode it has on screen.
- The chosen mode is remembered per pane until the app is closed, and shared by every place that
  pane shows (inline, Fullscreen, stage). On `pane_moved` the mode and the draft (§6.4) follow
  the pane to its new id; reads and waiting inputs for the old id are dropped.
- Switching mode reads the pane again in the new source at once; the previous render stays until
  the new one arrives.

## 6. Input

### 6.1 The dock

- Under the terminal, a dock holds, top to bottom: the quick replies row (only when §6.3 applies),
  the key row (§6.2), the drawer when open, and the composer (§6.4).
- It shows in Portrait Fullscreen (above `FeedAgentSwitcher`), in `LAND-TERM-FULL`, and under each
  terminal of a landscape or tablet stage, one dock per pane, each sending to its own pane.
- When the soft keyboard opens, the dock rides on it, the terminal body shrinks, and the
  `FeedAgentSwitcher` is hidden until the keyboard closes. With the keyboard open in landscape
  (`height < 500dp`), the drawer closes and the field grows to two lines at most. Entering
  Fullscreen never opens the keyboard.
- When the host is not `connected` and `live`, or the pane is exited, every control of the dock
  is disabled (dashed, `HerdrDisabledButton` look) and the draft is kept.

### 6.2 Keys

- The key row, always shown, holds `HerdrKeyChip`s: `↑` `↓` `←` `→` (icons), `ENTER` (primary),
  `ESC`, `TAB`, `^C` (danger), then `MORE` toggling the drawer. The chips share the row's width
  equally, so every chip, `MORE` included, is on screen; only when a chip would be narrower than
  its label does the row scroll horizontally, with `MORE` pinned at its end.
- The drawer, one more `HerdrKeyRow`, holds: `⇧TAB`, `^D`, `^Z`, `^L`, `^R`, `^A`, `^E`, `^U`,
  `^W`, `BKSP`, `HOME`, `END`, `PGUP`, `PGDN`, `SPACE`. It wraps onto as many rows as it needs,
  its chips sharing each row's width like the key row's; it never scrolls. Open or closed is
  remembered for the device.
- A chip sends `pane.send_keys` with one key name: `up`, `down`, `left`, `right`, `enter`, `esc`,
  `tab`, `ctrl+c`, `shift+tab`, `ctrl+d`, `ctrl+z`, `ctrl+l`, `ctrl+r`, `ctrl+a`, `ctrl+e`,
  `ctrl+u`, `ctrl+w`, `backspace`, `home`, `end`, `pageup`, `pagedown`, `space`. The names are
  confirmed against a live `herdr` in `TRM-P1`'s prototype, and this list is corrected there if
  the host spells one differently.
- A tap gives a light haptic. A chip never repeats on long-press.

### 6.3 Quick replies

- When the pane's Agent status is `blocked`, a quick replies row shows above the key row (and in
  the open inline accordion of that Agent), built from the last 15 non-empty lines of the latest
  render:
  - Numbered choices: lines that start, after an optional frame border (`│ ┃ ║`), spaces and an optional `❯` or `>`, with `1.` to
    `9.` give one chip per number, labeled with the number and the choice's text, ellipsized.
  - Yes / no: a line containing `(y/n)`, `[y/N]`, `[Y/n]` or `(yes/no)`, in any case, gives `Y`
    and `N` (danger).
  - Nothing detected, or a prompt the prototype did not confirm: no quick replies row. In the
    dock the key row's `ENTER` and `ESC` answer; an inline accordion shows nothing, and the user
    opens Fullscreen to answer.
- A chip sends its character with `pane.send_keys` (`1`, `y`, `n`), with no `enter`: the agent
  prompts act on the key (`TRM-P1`'s prototype confirms it on Claude Code's numbered choice and
  y/n prompts and on Codex's approval prompt).
- A numbered block is a run of scanned lines numbered `1.`, `2.`, … in order; a line between two
  numbered lines belongs to the block only when it is indented deeper than the number before it
  (a wrapped choice), and any other line ends the block. A block whose numbers skip or repeat is
  ambiguous: nothing is detected. The detected prompt is the last numbered block
  or yes/no line in the scan.
- The scan always reads the live tail: the latest Readable read (`recent_unwrapped`) in
  Readable; in `RAW`, whose `visible` screen follows the desktop scroll, a `recent_unwrapped`
  read of `40` lines made alongside each `RAW` read while the Agent is `blocked`. An older prompt
  the desktop scrolled back to is never scanned. In `RAW`, the row shows only while the visible
  screen also shows the detected prompt's text, so the chips never answer a question the user
  cannot see; otherwise the key row and composer answer.
- The **prompt text** runs from the prompt's context start down to its last choice (or its yes/no
  line): the context start is the nearest line above that opens a frame (`╭`, `┌`), or, unframed,
  the line after the nearest blank line above, at most 40 lines up. For Claude Code's approval,
  that is the frame with the command, the question, and the choices. Each line is normalized:
  frame borders (`│ ┃ ║`), the selector (`❯`, `>`), and leading and trailing spaces removed, so
  moving the selector does not change it.
- A quick-reply tap never waits: it is accepted only when no input of that pane is in flight or
  waiting, and only if the latest live-tail read received shows the same prompt text as the
  read the row was built from (the render on screen can lag behind it while a selection holds
  results, §4.3, or show a scrolled-back screen in `RAW`). It is then handed
  to the transport actor's try-dispatch, which in one step either dispatches it or refuses it
  when no RPC slot is free (it never waits in the actor's queue). A refused tap does nothing and
  shows no banner. The guarantee is against the latest read the app has seen; the key itself
  carries no precondition to the host.
- After a tap the row disables. After a successful send, it re-enables when the Agent's status
  leaves `blocked`, or when a later live-tail read shows a different prompt text (an agent can
  ask a second question without leaving `blocked`). Two consecutive prompts with identical text
  keep it disabled until the status leaves `blocked`; the key row and composer answer meanwhile.
  A `NOT SENT` failure re-enables it at once. After `MAYBE SENT` (the key may have landed) it
  re-enables only when the status leaves `blocked`.
- The row hides as soon as the status leaves `blocked`.

### 6.4 Composer

- The composer bar holds the **mic** (§7) on the left, the text field, and `SEND` on the right.
- The field grows from one line to four, then scrolls. The keyboard's action key sends.
- `SEND` is disabled while the draft is empty or only spaces. It sends `pane.send_input` with the
  draft as `text` and `keys: ["enter"]`; line breaks in the draft are sent as spaces.
- The draft is kept per pane while the app runs (leaving Fullscreen and coming back keeps it).
  While it is being sent, the field is read-only and `SEND` shows `…`, so the same draft cannot
  leave twice; a success clears exactly the text that was sent, and only if the draft has not
  changed since (it follows the pane on `pane_moved`). A composer send dropped from the queue
  (§6.5) leaves its draft in place and the field editable.
- While a dictation of that pane is held or finalizing (§7), `SEND` is disabled.
- After a send (composer or key), the terminal scrolls to the bottom and reads at once (§2.3).

### 6.5 Sending

- Inputs to one pane leave in the order they were made, one at a time; a tap during a send waits
  for it. At most 8 inputs wait; beyond that a tap does nothing.
- A send is never retried automatically, so a key is never sent twice.
- When a send fails, or the connection generation changes, every waiting input of that pane is
  dropped: a key meant for one prompt never lands on another. Each input carries the connection
  generation it was made under through RPC admission (`sendRpc` takes an expected generation and
  refuses it, before dispatch, when the actor's generation differs).
- **Failure before dispatch** (the transport reports `isOutcomeUnknown == false` and the error is
  not a host response: host disconnected, generation mismatch, queue closed): the draft stays, and a `danger` banner
  `NOT SENT` shows above the dock, with `RETRY ›` when the failed input was the composer's draft
  (it sends that draft again) and none for a key.
- **Unknown outcome** (`isOutcomeUnknown == true`, as the transport actor classifies it today: a
  failed or stalled channel open after dispatch, timeout, connection lost mid-call; or any error
  the host returned, since the protocol does not say whether text went in before the error): the draft stays, and a `warn` banner `MAYBE SENT — CHECK THE OUTPUT` shows, with no
  retry action. A host error naming the pane gone (`pane_not_found`) is the pane-closed case
  below instead.
- A banner stays until the next input from that pane is accepted, or the pane leaves the screen;
  the next tap or `SEND` is an ordinary input. In an inline accordion, which has no dock, the
  banner shows right below the inline output, above the quick replies row while it shows, and
  stays there when the row hides.
- The pane closes during a send: `NAV`'s `TERM-PANE-CLOSED` replaces the terminal and the dock.

## 7. Voice input

- The composer's mic is a **hold-to-talk** button and the main input: press and hold to dictate,
  release to stop. Recognition uses the phone's own speech recognizer, through the app's own platform channel
  (`SpeechRecognizer` on Android, `SFSpeechRecognizer` with `AVAudioEngine` on iOS; no plugin,
  since `speech_to_text` neither reports Android's readiness nor acknowledges teardown), in the device's locale, with the OS's defaults (it may run on the device or on
  Apple's or Google's servers; the choice is `PREF`'s, #81).
- While held: the mic turns accent, a haptic marks the start, and the partial transcript shows
  live in the field after the draft, in `muted`.
- One dictation at a time in the app: while one is held or finalizing, every other mic is
  disabled.
- On release the mic shows a finalizing state until the recognizer delivers its final result
  or an error, for at most `3s`; past that, the recognizer is cancelled and reset, nothing is
  added, and the hint is `VOICE UNAVAILABLE`. The next hold is possible only after that. Only a
  final result the platform recognizer marks final counts. The final transcript is appended once
  to the draft of the pane where the hold started (one space between), in `fg`, and a haptic
  marks the end. Dictation **never sends**: the user reads, corrects, then taps `SEND`.
- A result arriving after a cancel, a pane switch, or the app going to the background is
  discarded.
- Sliding the finger off the mic before release cancels: nothing is added.
- A press shorter than `300ms` adds nothing and shows the hint `HOLD TO TALK` in the field for
  `2s`.
- The recognizer stopping on its own (time limit, silence) ends the dictation as a release does.
- No speech recognized (an empty final, Android's `ERROR_SPEECH_TIMEOUT` or `ERROR_NO_MATCH`, an
  iOS no-speech error): nothing is added, hint `NO SPEECH`. Any other recognizer error: nothing
  is added, hint `VOICE UNAVAILABLE`.
- The no-speech errors above take precedence over every rule below, whenever they arrive.
- A start is confirmed when the platform recognizer is ready for audio (Android's
  `onReadyForSpeech`, iOS's audio engine running with the recognition task started) within `1s`;
  otherwise, or on any other error callback (Android's `ERROR_RECOGNIZER_BUSY` included), it is a
  failed start: nothing is added, hint `VOICE UNAVAILABLE`.
- A release before the start is confirmed cancels the session: nothing is added and no
  finalizing state runs.
- After a release before readiness, a failed start, or a `3s` finalizing reset, every mic stays
  disabled until the channel acknowledges that it retired the session locally (Android:
  `cancel()` then `destroy()` called on that instance, its listener detached, a new instance for
  the next hold; iOS: the recognition task cancelled and the audio engine stopped). The platform
  may still be winding down: a busy error on the next hold is an ordinary failed start
  (`VOICE UNAVAILABLE`, retired the same way), and the hold after it tries again.
- **Permissions**: the first hold asks for the microphone (and, on iOS, speech recognition); that
  hold does not dictate, the next one does. The permission status is read with
  `permission_handler` (MIT), on its own; recognizer availability is read through the channel
  once permission is granted: the device **supports** recognition when Android's
  `SpeechRecognizer.isRecognitionAvailable` is true, or iOS's `SFSpeechRecognizer` for the device
  locale is non-nil and its `locale` has the device locale's language (iOS can fall back to the
  keyboard's dictation locale, which is not supported here). iOS's `isAvailable` (false during a network outage) does not hide the mic: a
  hold while it is false is a failed start, `VOICE UNAVAILABLE`. A `denied` status (on Android it also means
  never asked, or reset to ask every time) keeps the mic enabled: the next hold requests again.
  Only a request whose outcome is `permanentlyDenied`, or an iOS `permanentlyDenied` or
  `restricted` status, makes the mic **blocked**: it shows disabled, and a tap on it shows a `warn`
  banner `MICROPHONE OFF` with `SETTINGS ›`, which opens the app's system settings (on iOS
  `restricted`, without `SETTINGS ›`, which cannot lift it).
- Permissions are read again when the app resumes. On iOS the mic state is recomputed from the
  current microphone and speech statuses (any `permanentlyDenied` or `restricted` blocks it, both
  `granted` clear it, otherwise enabled). On Android, `granted` clears the blocked state, and a
  `denied` status keeps the last request's outcome (it cannot tell a permanent denial from a
  reset).
- Denied permission and a missing recognizer are told apart (the permission status is read on
  its own, not inferred from a failed start). When permission is denied, the denied
  state wins. A device that does not support recognition shows no mic; the composer works as a text field.
  Desktop targets show no mic.
- The keyboard's own dictation key keeps working in the field; `TRM` does not touch it.

## 8. Mockup

`docs/specs/mockups/TRM.html`, on the kit, shows at least these states, each Light and Dark
(the terminal body dark in both), Portrait first:

| State | Shows |
|---|---|
| `TRM-FULL-AGENT` | Fullscreen Agent, Readable, Claude Code output with a frame, a rule line, colors |
| `TRM-FULL-BLOCKED` | Fullscreen blocked Agent: numbered quick replies, key row, composer |
| `TRM-FULL-YN` | Fullscreen blocked Agent with a `(y/n)` prompt |
| `TRM-FULL-SHELL-RAW` | Fullscreen Shell in `RAW`, panned grid, `RAW` cell accent |
| `TRM-KEYS-DRAWER` | Drawer open |
| `TRM-TAIL` | Scrolled up, `TerminalTailChip` shown |
| `TRM-VOICE-HOLD` | Mic held, partial transcript in the field |
| `TRM-VOICE-DRAFT` | Transcript in the draft, `SEND` enabled |
| `TRM-MIC-OFF` | Permission denied banner |
| `TRM-NOT-SENT`, `TRM-MAYBE-SENT` | The two send errors |
| `TRM-OFFLINE` | Host stale: dock disabled, draft kept |
| `TRM-KEYBOARD` | Keyboard open, dock on it |
| `TRM-INLINE-BLOCKED` | Vue 1 list, blocked Agent's accordion with quick replies |
| `TRM-INLINE-NOT-SENT` | Inline quick-reply tap failed: `NOT SENT` above that row |
| `TRM-LAND-SPLIT`, `TRM-LAND-FULL` | Landscape stage and `LAND-TERM-FULL` with their dock |
| `TRM-TAB-DUAL` | Tablet dual, one dock per pane |

## Plans

### TRM-P1: ANSI parser, palette, Readable shaping, and a real-output corpus

- **Scope**: §2.2, §3.1 (palette tokens), §3.2 cell widths, the line shaping of §3.3 (hanging
  indent, rule lines, frame closers, trimming) as pure functions, in `app/lib/src/terminal/`
  (pure Dart, no Flutter import) and `HerdrAnsiPalette` in `design_system/`. No visible change.
- **Prototype first** (pass/fail): capture `pane.read` `ansi` output, both sources, from a live
  `herdr` for Claude Code (idle, blocked on a numbered choice, blocked on y/n), Codex (idle,
  approval), a shell with `git log --color --graph`, `ls --color`, a `starship`-style prompt, and
  `htop`, through both sources, plus a known SGR sample (each attribute and color form) and an
  OSC 8 link printed in a shell; check the §6.2 key names with `pane.send_keys`, and the §6.3
  quick-reply keys on each blocked prompt; record what `truncated` means. Pass: every capture
  parses with no escape byte left, and the known sample's styles and link survive in the runs (if
  a source drops OSC 8, §4.3 links fall back to literal URLs for that source). Recorded, not
  pass criteria: whether every key name is accepted, whether each quick-reply key acts on its
  prompt without `enter`, and what `truncated` means. Baseline: the `herdr`
  version the owner runs and the current Claude Code and Codex releases, named in the PR. A
  recorded result that differs from the spec (a key name spelled otherwise, a prompt that needs
  `enter`, `truncated` or an omitted `lines` meaning something else) is
  posted as an outbox entry by `TRM-P1`, before `TRM-P2` or `TRM-P3` relies on it; the plan
  follows what the host does, and a prompt that needs `enter` is treated as nothing detected
  (§6.3). The captures, with any hostname or path scrubbed, become test fixtures under
  `app/test/terminal/fixtures/`.
- **Acceptance**: unit tests per SGR attribute and color form, per removed sequence family, per
  control character, for wide/combining/PUA widths, for each shaping rule; the corpus fixtures
  parse to snapshot files (golden text of runs); a `3000`-line fixture parses in under `50ms`, as the median of 10 runs
  after 3 warm-up runs, in a `flutter test` benchmark (a regression gate on CI at `150ms`, CI
  runners being slower and shared); unterminated OSC/DCS and 8-bit C1 fixtures; palette contrast test (`>= 4.5:1` on `ansi-bg`, `0` and `8` excepted); `make
  check` green.
- **Notes**: no dependency added. The corpus is the reference for every later plan's goldens.

### TRM-P2: The terminal view: Readable, `RAW`, toggle, refresh, gestures

- **Scope**: §2.1, §2.3, §3 (rendering), §3.5 without quick replies, §4, §5. `TerminalViewport`,
  `AnsiLine`, `AnsiSpan`, `TerminalTailChip` built from the kit and moved to it with their
  `source`; the `raw` icon and the selected state of `HerdrTopBarIconCell` from `TRM.kit.js`.
  The kit's `x-ansi-span` is aligned on §3.1 as it moves (dim 60% toward the background, inverse
  swapping the resolved colors), and the themed `color-ansi-*` light values it drops.
  `MyApp` passes `paneBodyBuilder` and `terminalHeaderActionsBuilder` by default; `NAV`'s
  standalone preview stays for tests. `FeedShellScreen` keeps rendering `NAV`'s meta line,
  banners and tombstone route around the builder's output (§1); the meta line becomes a shared
  widget built from `TRM.kit.js`'s `x-terminal-meta-line`, moved to the kit, covering `NAV`'s
  `LIVE`, `SYNCING…`, `STALE` and `STREAM DEGRADED` (tap = retry) and the inline form without
  status.
- **Temporary restriction**: no dock (`TRM-P3`): the terminal is read-only.
- **Acceptance**: widget tests, Light and Dark: Readable shaping on the corpus at 360dp and
  412dp; `RAW` pan and no wrap; toggle defaults (Agent, Shell), per-pane memory, shared across
  inline and Fullscreen; tail lock (bottom follows, scrolled-up stays, chip, chip tap); history
  growth `400 → 1200 → 3000`, no step past the cap, `EARLIER OUTPUT NOT LOADED`, anchor
  kept by line overlap (repeated lines, no overlap, anchor dropped and clamped); refresh
  triggers (scroll and status included), single-flight per source and format (a `NAV` plain read
  in flight is never returned to the terminal), coalescing, stale-result drop, same-text
  result clearing an error, stop on pause; `pane_moved` carrying the mode; pinch snapping and
  persistence, `RAW` pan stopping when a second finger lands; pinch vs two-finger swipe arbitration (same-event tie, cancel, one-finger scroll);
  link tap opens the browser (mocked `url_launcher`); select all on the built rows, a read result
  during a selection held until it clears, and copy rebuilt from logical lines; mixed-width `RAW`
  alignment; PUA blanking; no pinch inline; `NAV`'s meta line and banners around the terminal,
  the inline meta line without sync status; with the builder installed, a parse failure, a
  transient read error with its `RETRY` re-reading, the `STREAM DEGRADED` tap calling
  `retryStream` and a read once the replacement stream is acknowledged, and pane closure reaching `NAV`'s banner and `TERM-PANE-CLOSED`. Goldens of the corpus in both modes. Manual, recorded in the
  PR: on the owner's Android phone in profile mode, a scripted sequence on the `3000`-line
  fixture (load, fling to the top, fling to the bottom, pinch `11 → 15 → 11`, 10 refreshes)
  recorded with `FrameTiming`: the 90th percentile of build and of raster time each under
  `16ms`, with the device model named in the PR.
- **Notes**: `FeedShellScreen.terminalHeaderActionsBuilder` and `paneBodyBuilder` are the seams
  (`app/lib/src/navigation/feed_shell_screen.dart`, `app/lib/main.dart`). The typed read helper
  (`transport_pool_controller.dart`) always sends `lines`, defaulting to `20`: make it optional on
  the wire, and keep `NAV`'s preview passing `20` explicitly. `NAV`'s inline
  `220dp` cap is unchanged; the stream coordinator's read gate gains `source` and `format` in
  its key (§2.3). Use `SelectionArea` with `Text.rich` per line, in a lazy list: never one `Text`
  for the whole document.

### TRM-P3: The input dock: keys, drawer, quick replies, composer, sending

- **Scope**: §6, and §3.5's quick replies. `HerdrKeyChip`, `HerdrKeyRow` and
  `TerminalComposerBar` (with its mic slot empty and hidden) built and moved to the kit; the kit
  rule on key chips (no brackets) gets its Dart twin and its `enforced`, checked on the fixed key
  legends of §6.2 (quick-reply labels carry the prompt's own text and are not checked). `TRM-P2`
  builds no key chip, so the rule stays unenforced until this plan. `sendRpc` gains the expected
  connection generation (§6.5), and the transport actor gains an atomic try-dispatch with a
  capacity refusal distinct from its errors (§6.3).
- **Temporary restriction**: no mic (`TRM-P4`).
- **Notes**: with the keyboard open in landscape the drawer closes for as long as the keyboard
  is open and reopens after, without changing the stored open/closed preference (§6.2).
- **Acceptance**: widget tests, Light and Dark: key row contents and the RPC each chip sends;
  drawer toggle and memory; quick reply detection on the corpus's blocked captures (numbered,
  y/n, none), chip RPC, disable after a tap and the three re-enable paths, a tap refused while an
  input is in flight or when the prompt changed, hide on status change; inline quick replies and
  the inline `NOT SENT` banner above them and staying when the row hides; a quick reply refused
  with every RPC slot busy, and zero dispatches after a slot frees; a quick reply refused when
  the latest read shows another prompt during a selection; prompt text from the frame or blank
  line above (a moved selector keeping it, a changed command above the same choices or a changed
  yes/no line refusing a stale tap); in `RAW`, detection from the 40-line live-tail read, a
  desktop scrolled back to an older prompt not re-enabling the row; the row staying disabled
  after `MAYBE SENT` while unrelated output changes and re-enabled only when the status leaves
  `blocked`; re-enabled after a success when a second, different question shows while still
  `blocked`, and kept disabled when it is identical; a skipped number detecting nothing; no quick replies row when nothing is detected (dock and
  inline); in `RAW`, the row hidden while the visible screen does not show the detected prompt;
  composer send (`text` + `enter`, line breaks to spaces), draft memory per pane, empty draft,
  read-only field during a send (`SEND` and the keyboard action together send once); ordered
  queue with its cap of 8, dropped on failure and on a new connection generation (refused at
  admission when the generation changed between tap and dispatch), a dropped composer send
  leaving its draft editable, a late success not clearing an edited draft; `NOT SENT` with
  `RETRY ›` for a draft and without for a key, `MAYBE SENT` for a host error and for a failed channel open after dispatch, banner dismissal on
  the next accepted input, offline disable, pane closed mid-send; keyboard open at 360×640 (switcher hidden) and in landscape with the drawer open
  (drawer closes, two-line field); one dock per pane in landscape split and tablet dual.

### TRM-P4: Voice input

- **Scope**: §7. A platform channel owning the recognizer (Kotlin `SpeechRecognizer`, Swift
  `SFSpeechRecognizer` with `AVAudioEngine`) behind a small Dart interface, `permission_handler`
  (MIT; its transitive dependencies checked against `CONTRIBUTING.md`), the iOS usage strings
  (`NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription`), and the Android
  `RECORD_AUDIO` permission and recognizer `queries` entry. The mic slot of
  `TerminalComposerBar` from `TRM.kit.js`.
- **Prototype first** (pass/fail), with the shipping channel on a real iPhone and a real Android
  phone, French locale, dictating a mixed sentence ("lance les tests du module transport puis
  push"). Pass: the partial transcript shows while speaking; the final lands after release
  exactly once; a hold started as soon as the mic re-enables dictates again; a silent hold ends
  with `NO SPEECH`; a release before readiness adds nothing; and, with a debug-only switch at
  each native adapter's callback boundary, a withheld final leads to the `3s` reset and an
  injected platform error (Android `ERROR_RECOGNIZER_BUSY`, an iOS recognition-task error) to
  `VOICE UNAVAILABLE`, each with the session retired; after it, a real hold dictates within 3
  holds or `5s` (the first may report `VOICE UNAVAILABLE` while the platform winds down, §7). Fail: any of these on either phone (the
  plan is then `blocked`).
- **Acceptance**: widget tests with a fake channel: hold, partial, release, finalizing state
  gating the next hold, the `3s` finalizing bound and reset, one dictation app-wide (the other
  pane's mic disabled), `SEND` disabled while held or finalizing, single append to the originating
  pane's draft, late results discarded (cancel, pane switch, background), slide-off cancels, short
  press hint, auto-stop, `NO SPEECH` for the platform no-speech errors even after readiness, a
  start not ready within `1s`, a busy error after a retirement, and iOS `isAvailable` false each
  showing `VOICE UNAVAILABLE`, no mic when iOS's recognizer locale differs from the device
  locale's language, a release before
  readiness adding nothing, every mic disabled until the session is retired, first hold only
  asking permission, Android `denied` asking again on the next hold, `permanentlyDenied` banner
  with `SETTINGS ›`, iOS `restricted` banner without it, resume recomputing iOS from both
  statuses and keeping Android's last outcome on `denied`, no recognizer hiding the mic, denied
  winning over unavailable, no mic on desktop, never sends. Channel unit tests on each platform
  for start, readiness, final, errors and retirement. Manual check on both phones recorded in the
  PR.
