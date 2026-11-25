# Contributing to herdr-anywhere

Thank you for your interest in contributing to `herdr-anywhere`. By participating, you agree to follow the [Code of Conduct](.github/CODE_OF_CONDUCT.md).

## Clean-Room Policy

`herdr-anywhere` is a strict **clean-room** implementation of a mobile client for [Herdr](https://herdr.dev).

- All code, UI components, documentation, and assets contributed to this repository must be original work authored by you (or compatible open-source dependencies properly declared in `pubspec.yaml`).
- Do **not** copy, adapt, translate, or derive code, layouts, or assets from any third-party or proprietary mobile clients for Herdr.
- Protocol behavior must be derived strictly from the official Herdr socket API schema (`herdr api schema --json`, captured in [`docs/protocol/herdr-protocol-22.json`](docs/protocol/herdr-protocol-22.json)) and official Herdr documentation.

## Contributor License Agreement (CLA)

`herdr-anywhere` is released under `AGPL-3.0-only`, and official mobile builds may also be distributed via the Apple App Store, Google Play, or under alternative/commercial licenses. Because app store distribution terms and dual-licensing can conflict with copyleft-only inbound contributions, all contributions are subject to the following Individual Contributor License Agreement.

By submitting a pull request, patch, issue comment containing code, or other contribution ("Contribution") to `herdr-anywhere`, you agree to the following terms:

1. **You retain copyright ownership.** You keep full copyright ownership of your Contribution. Nothing in this agreement transfers ownership of your work.
2. **Grant of copyright license.** You grant Alexis Mineaud (the project maintainer) a perpetual, worldwide, non-exclusive, no-charge, royalty-free, irrevocable copyright license to reproduce, prepare derivative works of, publicly display, publicly perform, sublicense, and distribute your Contribution and such derivative works under:
   - the GNU Affero General Public License v3.0 (`AGPL-3.0-only`),
   - the terms required for distribution on mobile application stores (including the Apple App Store and Google Play), and
   - alternative open-source or commercial licenses (dual-licensing) at the maintainer's discretion.
3. **Grant of patent license.** To the extent your Contribution embodies any patent claims necessarily infringed by your Contribution alone or in combination with the project, you grant Alexis Mineaud and recipients of software distributed by Alexis Mineaud a perpetual, worldwide, non-exclusive, no-charge, royalty-free, irrevocable patent license to make, have made, use, offer to sell, sell, import, and otherwise transfer the work.
4. **Representations.** You represent that:
   - your Contribution is your original clean-room creation and you have the legal authority to grant the licenses above;
   - if your employer or organization holds rights to your work, you have obtained permission to submit the Contribution under these terms; and
   - you are not knowingly introducing third-party code with incompatible licensing or clean-room violations.
5. **No warranty.** Unless required by applicable law or agreed to in writing, you provide your Contribution on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.

## Dependency Licensing Policy

Because official builds may be distributed via the Apple App Store, Google Play, or under alternative/commercial licenses, all third-party dependencies must be **permissively licensed**:

- **Allowed inbound licenses:** MIT, BSD-2-Clause, BSD-3-Clause, Apache-2.0, ISC (and equivalent permissive licenses).
- **Font-asset carve-out (`SIL OFL-1.1`):** Unmodified font files licensed under the `SIL Open Font License 1.1` (`OFL-1.1`) are allowed as bundled UI assets under `app/assets/fonts/` provided their upstream `OFL.txt` license file is preserved intact alongside the fonts, declared in `app/pubspec.yaml` (`flutter.assets:`) so distributed release artifacts include the notice and register it via `LicenseRegistry.addLicense` (SIL OFL-1.1 Condition 2), and attribution is recorded in the root [`NOTICE`](NOTICE) file.
- **Disallowed inbound licenses:** Copyleft dependencies (GPL, AGPL, LGPL, or other reciprocal licenses) are not allowed in `app/pubspec.yaml`, iOS native dependencies (CocoaPods / Swift Package Manager), or Android Gradle dependencies, as they can conflict with mobile app store distribution terms or dual-licensing.
- **Vendored or locally patched dependencies:** If any permissive dependency is ever vendored or patched locally, keep its upstream `LICENSE` (and any `NOTICE`) file intact and record the attribution in the root [`NOTICE`](NOTICE) file.
- **Before adding a package:** Verify the license of the package and its transitive dependencies.

## Development Setup & Checks

Requires Flutter stable (`>= 3.47.0`, Dart `^3.14.0`) and [pre-commit](https://pre-commit.com).

```bash
cd app && flutter pub get && cd ..
pre-commit install --install-hooks    # installs pre-commit and commit-msg hooks
make check                            # dart format, flutter analyze --fatal-infos, flutter test
```

The hooks run `dart format`, `flutter analyze --fatal-infos`, `flutter test`, `gitleaks`, `typos`, schema validation, and file hygiene on commit, and enforce Conventional Commits on `commit-msg`.

## Submitting Changes

1. Open an issue or discussion before starting large architectural changes.
2. Keep pull requests focused, small, and tested (`make check` must pass).
3. Use clear Conventional Commit messages (e.g., `feat(ssh): ...`, `fix(terminal): ...`, `docs: ...`). Pull requests are squash-merged, so the PR title becomes the commit subject and must follow the same format.
4. Confirm in your pull request description that your changes follow the Clean-Room Policy and Contributor License Agreement above.

## Releases

Releases are automated with [release-please](https://github.com/googleapis/release-please).
Every merge to `main` updates a release pull request that bumps `app/pubspec.yaml` and
`CHANGELOG.md` from the Conventional Commits history (`0.x` series while `bump-minor-pre-major`
is enabled: `feat` bumps the minor version, `fix` / `perf` / `refactor` / `revert` bump the patch
version, and `docs`, `test`, `build`, `ci`, `chore`, and `style` never trigger a release). Do not
edit `CHANGELOG.md` or the version line in `app/pubspec.yaml` by hand.

`release-please` runs as a GitHub App (`RELEASE_APP_CLIENT_ID` Actions variable,
`RELEASE_APP_PRIVATE_KEY` Actions secret) with read and write access to Contents and Pull
requests on this repository so its release PRs trigger CI checks automatically.
