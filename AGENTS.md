# Agent Instructions — herdr-anywhere

Follow `CONTRIBUTING.md` (clean-room policy, permissive dependency allowlist, Conventional Commits) and `docs/specs/README.md` (SDP process, verification commands, reviewers).

## Local Build, Cache & Temp Hygiene

Keep local disk and `/tmp` (`tmpfs`) usage bounded within the scope of your work:

- **Build & verification artifacts**:
  - After one-off release/debug builds (`flutter build apk`, `flutter build ipa`) or before tearing down worktrees (`.sdp/worktrees/*`, `.claude/worktrees/*`), remove heavy build outputs (`app/build/`, `app/android/.gradle/`, or `cd app && flutter clean`) once they are no longer needed for active testing or verification.
  - Remove temporary screenshots, Playwright profiles/outputs (`.playwright-mcp/`), and scratch verification artifacts created during your task once verified.
- **Flutter / Dart temporary directories in `/tmp`**:
  - Interrupted `flutter test` / `flutter run` runs can leave orphaned `/tmp/flutter_tools.*` directories (~165 MB each) in `tmpfs`.
  - After finishing a test/build session or recovering from aborted runs, clean up only stale `/tmp/flutter_tools.*` directories that you own and that are not in use by any running `flutter` or `dart` process (never touch unrelated `/tmp` entries or active runs from other sessions).
- **Scope guardrails**:
  - Do not wipe shared global caches (`~/.pub-cache`, `~/.gradle`, `~/.cache`) unless explicitly asked by the user or required to resolve a confirmed cache corruption.
  - Never remove untracked files belonging to the user or to active sibling worktrees.
