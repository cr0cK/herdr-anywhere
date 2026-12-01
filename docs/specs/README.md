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
- **Checks**: `make check` (runs `dart format --output=none --set-exit-if-changed lib test`, `flutter analyze --fatal-infos`, and `flutter test` inside `app/`). Local commits run `pre-commit` (`pre-commit install --install-hooks`). GitHub Actions CI (`.github/workflows/pr-checks.yml` and `.github/workflows/pr-title-lint.yml`) runs these checks, pre-commit hygiene/secret/typo hooks, and Conventional Commits PR-title linting on every `pull_request` to any base branch (and `push` to `main`). Visible UI changes require widget tests covering happy, edge, and error states in both light and dark themes; UI code outside `app/lib/src/design_system/` must use `HerdrThemeTokens` / design-system primitives (enforced by the AST/type-based anti-drift test added in `SSH-P4` — no raw color constructors/palette literals or local `ThemeData`), and spec mockups in `docs/specs/mockups/<CODE>.html` reuse the active `v0.2` CLI token palette (`NAV.md` §4.0, superseding `SSH.md` §7.0).
- **Mockups**: Every new or modified `<template data-state>` frame in `docs/specs/mockups/<CODE>.html` (beginning with `NAV.html` `v0.2+`; legacy checked-in `SSH.html` and `AUT.html` remain grandfathered until next modified) MUST show **only real product UI** ("what you see is the real app"): never add mockup-only simulation or shortcut buttons (`EMPTY VIEW`, `SIM ERR`, `SIM CLOSE`, `SIMULATE …`, `2s TIMEOUT HINT`, `TRM ›`), reviewer hint footers, `(demo)` tags, or meta-spec badges/annotations (`EXAMPLE`, `HIDDEN IF 0 MATCH`). Reviewers switch between edge, error, empty, and future states via the viewer's sidebar, and `data-goto` may only be wired onto genuine product navigation controls (or illustrative future-spec flows inside frames explicitly marked as out-of-scope future previews in the governing spec, e.g., `NAV.md` §1's `TRM` previews). **Single Design System (hard rule)**: every mockup element must compose strictly from named reusable Design System component primitives in `<style id="product">` (mapping 1:1 to `app/lib/src/design_system/`) — zero per-screen inline `style="..."` hacks or bespoke spacing/layout tweaks, so every change propagates cross-views uniformly. **No redundant buttons**: never render an explicit button inside a clickable row, header, or banner when tapping the underlying container already triggers the same action (use a subtle chevron `▸`/`›` or borderless `.cli-cue` instead; reserve buttons for genuinely distinct secondary actions).
- **Design System Hard Rules (`NAV.md` §4.0, provisional until `NAV-P6` live device validation, enforced on all new/modified `v0.2+` specs & mockups to prevent drift)**:
  - **3-tier heights**: Tier 1 chrome, `Herdr*Button` variants (`MaterialTapTargetSize.shrinkWrap`, with `HerdrModalDialog` scaled-text expansion fallback), single-line `HerdrTextField` (`SHOW`/`HIDE` `48×40dp`/`48×32dp` inside `InputDecoration.suffixIcon`), and `HerdrCollapsibleSection` headers are `40dp` Portrait/Tablet / `32dp` Landscape (`×` close `40×40dp`/`32×32dp`; compact bar controls `28dp`/`24dp`; `KeyImportScreen` `minLines: 4` multiline PEM & validation errors expand vertically); Tier 2 secondary bars (`HerdrTelemetryBar`, `HerdrPeekBar`, `.pane-swap-bar`, `swipe-bar`) are `32dp` / `26dp` (`swipe-bar` `‹`/`›` cells `48×32dp` / `48×26dp` clamped vertically within `[swipeBarTop, swipeBarBottom]`); workspace card headers (`HerdrWorkspaceHeader`) are `36dp` / `32dp`; Tier 3 rows are `48dp` / `44dp` (strict on `HerdrAgentRow`; flexible `minHeight` on `HerdrCliRow` for multi-line `/keys` & `/machines` rows); `HerdrSegmentedControl` & `HerdrSelectField` stay `48dp` across all viewports; `HerdrSwitch` is `48dp` / `40dp`.
  - **Buttons, borders & contrast**: enabled `HerdrSecondaryButton` preserves `tokens.accent` border (`tokens.borderStrong` dashed/disabled); zero container `opacity` dimming on disabled or stale controls (`color: tokens.muted`, WCAG AA `>= 4.5:1` contrast everywhere).
  - **Status encoding & workspace framing**: zero `3px` `border-left` status rails on rows or headers (`border-left` belongs strictly to `HerdrBanner` callouts); session rows encode status via leading `6×6dp` `.dot` puce (`muted` + trailing `STALE` chip + `▾` when stale); workspace feeds use framed `HerdrWorkspaceGroup` cards (`1px borderStrong`) with uniform chip-free 2-slot `HerdrWorkspaceHeader` (`›` -> `WS-DETAIL`, zero `.dot`, `STALE`, `HOST`, or `WT` chips inside card headers).
  - **Direct-tap & 2-action recovery**: direct-navigation lists (`/machines`, `NAV-HOST-SWITCHER`, `NAV-TRIAGE`, `WS-DETAIL`) carry zero inline row buttons (`▸` trailing chevron only); 2-action recovery rows/banners follow the `FEED-STALE` pattern (container tap -> Host Details + single compact `32dp`/`28dp` trailing action button; borderless `HerdrActionCue` `DETAILS ›` / `RESYNC ›` only when single-action); omit `⤡` exit buttons wherever a topbar back cell (`‹ AGENTS`, `‹ SHELLS`, `‹ RAIL`) is already visible.
  - **Forms, Host Details & vocabulary**: grouped `HerdrFormSection` (`HOST`/`CONNECTION`/`SESSION`), inline scrollable `TEST OK`/`TEST ERROR` banners, pinned `HerdrFooterBar` (`<= 4` buttons, 2-col grid with odd trailing button full-width; mounted inside `HerdrScaffold.body` and folding into the scroll body when available height above the keyboard drops `< 180dp`), `HerdrModalDialog` scaled-text vertical wrapping + unified scroll fallback keeping `CANCEL` reachable, ALL-CAPS CLI action labels, `FORGET KEY` inside body `Host Key Pin (TOFU)` card, unified short form labels (`FIXED`, `ADVANCED` with `tokens.bg` body), single binary `RAW` toggle (`OFF` outline / `ON` solid accent), and global ban on `DIAG` and `READ`.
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
- `TRM` (`2026-11-30`): Interactive mobile terminal & user input — isolate ANSI SGR parser,
  readable/raw dual modes (binary `RAW` toggle) with pagination & tail-lock, quick-reply chips,
  composer dock, `[KEYS ▸]` drawer, and `[ACT ▸]` sheet (`tab.rename`, `plugin.action.invoke`,
  copy loaded output, text size) ([#31](https://github.com/cr0cK/herdr-anywhere/issues/31)).
