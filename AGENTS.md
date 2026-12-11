# Agent Instructions — herdr-anywhere

Follow `CONTRIBUTING.md` (clean-room policy, permissive dependency allowlist, Conventional Commits) and `docs/specs/README.md` (SDP process, verification commands, reviewers).

## No Personal Data

Never write personal data (PII) into the repository: no real person's name, username, email, home path, hostname, IP address, or tailnet name, the maintainer's included. This covers app code (placeholders, hints, defaults), tests and fixtures, goldens, mockups, and docs.

- Use neutral examples instead: `user`, `/home/user`, `/Users/user`, `mac-studio.example.ts.net`, `192.0.2.10` (RFC 5737), `user@example.com`.
- When a mockup shows sample data, keep it as sample data: never turn it into an app placeholder or default.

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

## Installing on the owner's phone

The app keeps its hosts, keys and settings only on the device, so an install must upgrade the app in place:

- **Never `flutter install`**: it uninstalls the installed app before installing, which wipes every saved host and SSH key.
- Build, then upgrade in place: `cd app && flutter build apk --release && adb -s <device> install -r build/app/outputs/flutter-apk/app-release.apk` (`adb devices -l` lists the device id; the phone is usually connected over wireless debugging). `flutter run --release -d <device>` also upgrades in place.
- If `install -r` fails on a signature mismatch (a debug build over a release one, or the reverse), stop and ask the owner before uninstalling.
- Launch it with `adb -s <device> shell monkey -p io.github.cr0ck.herdr_anywhere -c android.intent.category.LAUNCHER 1`, then delete `app/build/`.
