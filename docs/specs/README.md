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
- **Mockups**: Every new or modified `<template data-state>` frame in `docs/specs/mockups/<CODE>.html` (beginning with `NAV.html` `v0.2+`; legacy checked-in `SSH.html` and `AUT.html` remain grandfathered until next modified) MUST show **only real product UI** ("what you see is the real app"): never add mockup-only simulation or shortcut buttons (`EMPTY VIEW`, `SIM ERR`, `SIM CLOSE`, `SIMULATE …`, `2s TIMEOUT HINT`, `TRM ›`), reviewer hint footers, `(demo)` tags, or meta-spec badges/annotations (`EXAMPLE`, `HIDDEN IF 0 MATCH`). Reviewers switch between edge, error, empty, and future states via the viewer's sidebar, and `data-goto` may only be wired onto genuine product navigation controls. **Single Design System (hard rule)**: every mockup element must compose strictly from named reusable Design System component primitives in `<style id="product">` (mapping 1:1 to `app/lib/src/design_system/`) — zero per-screen inline `style="..."` hacks or bespoke spacing/layout tweaks, so every change propagates cross-views uniformly. **No redundant buttons**: never render an explicit button inside a clickable row, header, or banner when tapping the underlying container already triggers the same action (use a subtle chevron `▸`/`›` or borderless `.cli-cue` instead; reserve buttons for genuinely distinct secondary actions).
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
