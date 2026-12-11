# Specs

The specs of this repository, one file per spec code, follow the **spec delivery process** of the
`sdp` plugin: `sdp:spec` designs a spec and its plans, `sdp:approve` gates them and arbitrates the
outbox, and `sdp:exec` implements the approved plans as stacked PRs. Each spec's delivery is
recorded as stamps in its tracking issue.

## Project settings

- **Owner**: `@cr0cK` (GitHub repository maintainer).
- **Releases**: Automated via [release-please](https://github.com/googleapis/release-please)
  (`.github/workflows/release.yml`, `release-please-config.json`, `.release-please-manifest.json`)
  starting at `0.1.0` with `bump-minor-pre-major: true`, bumping `app/pubspec.yaml` and `CHANGELOG.md`
  from Conventional Commits (`v0.1`, `v0.2`, `v0.3`, ...). Do not edit `CHANGELOG.md` by hand.
- **Commits and PR titles**: Conventional Commits per `CONTRIBUTING.md`; a spec PR is `docs:`, a
  plan PR is `feat:` (or `chore:` / `ci:` when infrastructure-only), and a fix PR is `fix:`. PRs are
  squash-merged.
- **Checks**: `make check` (runs `dart format --output=none --set-exit-if-changed lib test`, `flutter analyze --fatal-infos`, and `flutter test` inside `app/`). Local commits run `pre-commit` (`pre-commit install --install-hooks`). GitHub Actions CI (`.github/workflows/pr-checks.yml` and `.github/workflows/pr-title-lint.yml`) runs these checks, pre-commit hygiene/secret/typo hooks, and Conventional Commits PR-title linting on every `pull_request` to any base branch (and `push` to `main`). Visible UI changes require widget tests covering happy, edge, and error states in both light and dark themes; UI code outside `app/lib/src/design_system/` must use `HerdrThemeTokens` / design-system primitives (enforced by the AST/type-based anti-drift test added in `SSH-P4` — no raw color constructors/palette literals or local `ThemeData`), and spec mockups in `docs/specs/mockups/<CODE>.html` are built on the kit (see **Design** and **Mockups**).
- **Design**: target **Flutter** (iOS, Android, desktop). Components: the `Herdr*` widgets of
  `app/lib/src/design_system/`, each mirrored by one component of the mockup kit
  `docs/specs/mockups/kit.js` (`x-herdr-<widget>`, its `source` pointing at the widget), plus the few
  Flutter layout widgets and `app/lib/src/` screen widgets the mockups draw. Tokens:
  `HerdrThemeTokens` (`app/lib/src/design_system/herdr_theme.dart`), dark and light, with the layout
  sizes (height tiers, paddings, dot) as kit tokens. **What Flutter cannot draw as the widgets
  stand**: the kit draws each widget as its `build` renders it, so it
  keeps these limits: icons are Material `IconData` (the kit draws a text glyph); `HerdrTopBar`,
  `HerdrAgentRow` and `HerdrCliRow` pick their dividers, chevron and bottom rule from their
  children and `onTap` (the kit sets them with `chevron=` / `bottom-border=`); chip widths come
  from text measurement (`distributeChipWidths`), and Flutter's text `height` is not CSS
  `line-height`, so baselines may differ by a pixel; no gestures (swipe, drag), ripple, hover,
  `SafeArea` or keyboard insets, and no dialog scroll estimation. A widget the codebase lacks is a
  `new` kit entry until a plan builds it.
- **Mockups**: every `<template data-state>` of `docs/specs/mockups/<CODE>.html` composes only the
  kit's components (Lint at 0) and shows **only real product UI** ("what you see is the real app"):
  no mockup-only simulation or shortcut buttons (`EMPTY VIEW`, `SIM ERR`, `SIMULATE …`,
  `2s TIMEOUT HINT`), reviewer hint footers, `(demo)` tags, or meta-spec badges and annotations
  (`EXAMPLE`, `HIDDEN IF 0 MATCH`). Reviewers switch between happy, edge, error, empty, and future
  states through the viewer's sidebar. `data-goto` sits only on real product navigation, or on an
  illustrative future-spec flow inside a frame the governing spec marks as an out-of-scope preview
  (`NAV.md` §1's `TRM` previews). **No redundant buttons**: a clickable row, header, or banner
  carries no button for the action its tap already does (a trailing `▸`/`›` or a borderless
  `HerdrActionCue` instead); a button is only for a distinct secondary action.
  `SSH.html` and `AUT.html` predate the kit and stay as their specs were delivered: the current
  UI of their screens is in `NAV.html`, which a new mockup builds on. One that changes moves onto
  the kit and the current viewer in that change.
- **Design System Hard Rules** (`NAV.md` §4.0): component properties live in the kit, which mirrors
  `design_system/`, and nowhere else. The design rules decided while drawing mockups are the kit's
  `rules` (`docs/specs/mockups/kit.js`, Kit → Rules in any mockup): the Lint runs their checks, and a
  plan writes each check's code twin and sets the rule's `enforced` to its path. A rule of one screen
  goes into its spec. The rules below are the ones that are not kit rules.
  - **Heights**: the `density` variant (`portrait`, tablet included, or `landscape`) and the `h-*`
    tokens: Tier 1 chrome, buttons, single-line fields `h-tier1-*` (40/32dp), Tier 2 bars
    `h-tier2-*` (32/26dp), workspace headers `h-workspace-header-*`, rows `h-row-*` (48/44dp),
    segmented control and select `h-select` (48dp everywhere), switch `h-switch-*`.
  - **Buttons**: one kit component per `Herdr*Button` class; a disabled action is `enabled="false"`
    (`color-muted`, never container opacity), and a placeholder slot the spec names dashed is
    `HerdrDisabledButton`; text contrast WCAG AA (>= 4.5:1) in both themes.
  - **Status**: a leading `size-status-dot` dot in the row's `tone`, plus a `STALE` chip when stale;
    no `border-left` status rail except `HerdrBanner`'s. Unscoped workspace feeds group rows
    in `HerdrWorkspaceGroup` cards under a chip-free `HerdrWorkspaceHeader`; a workspace-scoped feed
    lists its rows directly (`NAV.md` §4.2 `FEED-SCOPED-WS`).
  - **Direct tap**: a direct-navigation list row has no inline button (`chevron="true"` only); a
    recovery row or banner with two actions taps through to Host Details and carries one compact
    trailing button; a single action is a borderless `HerdrActionCue` (`DETAILS ›`, `RESYNC ›`).
    No `⤡` exit where a top-bar back chevron already shows.
  - **Forms and vocabulary**: `HerdrFormSection` groups (`HOST`, `CONNECTION`, `SESSION`), inline
    `TEST OK`/`TEST ERROR` banners, a pinned `HerdrFooterBar` of at most 4 buttons that folds into
    the scroll body under 180dp above the keyboard, ALL-CAPS action labels, `FORGET KEY` in the
    `Host Key Pin (TOFU)` card, the label `ADVANCED`, one binary `RAW` toggle, and never `DIAG` or
    `READ`.
- **Live stack**: `cd app && flutter run` (iOS Simulator, Android Emulator, or desktop target with
  Flutter hot reload; no backend login required, machine profiles stored locally on-device; stop
  via `q` / process stop).
- **Reviewers**:
  1. Codex read-only (`codex exec --sandbox read-only "<brief>" < /dev/null`)
  2. Claude Code read-only (`claude -p --permission-mode plan "<brief>" < /dev/null`)
  3. Fresh-context `sdp-reviewer` subagent fallback

## Specs

- `SSH` (`2026-11-22`): Multi-machine Tailscale SSH transport, Protocol 22 NDJSON client, TOFU
  verification, and machine management UI ([#3](https://github.com/cr0cK/herdr-anywhere/issues/3)).
- `NAV` (`2026-11-24`): Unified `0px` CLI design system, desktop-ordered Workspace/Agent mega-list
  with inline accordion terminals (`Prop D`), adaptive Portrait/Landscape/Tablet layouts, and
  cross-host `blocked` attention triage ([#17](https://github.com/cr0cK/herdr-anywhere/issues/17)).
- `AUT` (`2026-11-30`): Classic OpenSSH (`sshd`) authentication — password, reusable private key
  vault (PEM paste, file import, in-app Ed25519 generation + passphrase), and custom SSH ports
  ([#29](https://github.com/cr0cK/herdr-anywhere/issues/29)).
- `TRM` (`2026-11-30`): Mobile terminal: faithful ANSI rendering in Readable (reflowed) and `RAW`
  (desktop grid) modes, an always-dark terminal body, pinch text size, a key row with drawer and
  quick replies, and a composer with hold-to-talk voice input
  ([#31](https://github.com/cr0cK/herdr-anywhere/issues/31)).
