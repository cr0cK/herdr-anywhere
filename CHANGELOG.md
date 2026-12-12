# Changelog

## [0.2.0](https://github.com/cr0cK/herdr-anywhere/compare/v0.1.0...v0.2.0) (2026-12-12)


### Added

* **aut:** add classic SSH password and key transport (AUT-P2) ([#35](https://github.com/cr0cK/herdr-anywhere/issues/35)) ([1b74a98](https://github.com/cr0cK/herdr-anywhere/commit/1b74a98b9d059f94caf661c5130c95ce211cb8b5))
* **aut:** add domain models, key crypto, and credential stores (AUT-P1) ([#33](https://github.com/cr0cK/herdr-anywhere/issues/33)) ([da52756](https://github.com/cr0cK/herdr-anywhere/commit/da52756f548d230b3858b9dc7365c88ddf9240df))
* **aut:** add machine auth form, runtime credential modals, diagnostics, and feed unlock (AUT-P4) ([#37](https://github.com/cr0cK/herdr-anywhere/issues/37)) ([def630c](https://github.com/cr0cK/herdr-anywhere/commit/def630c4c30048b5446256ec0d277cc4d8524314))
* **aut:** add SSH Key Vault UI, file_selector import, and CLI input primitives (AUT-P3) ([#36](https://github.com/cr0cK/herdr-anywhere/issues/36)) ([b6c2626](https://github.com/cr0cK/herdr-anywhere/commit/b6c2626a4424d55909970c9f05b54e41c353af6a))
* **nav:** implement NAV-P3 unified FeedShellScreen and adaptive layouts ([#22](https://github.com/cr0cK/herdr-anywhere/issues/22)) ([39eec23](https://github.com/cr0cK/herdr-anywhere/commit/39eec23e2c1fb60ee43f2f4862f25dc74c23602a))
* **nav:** implement NAV-P4 Proposal D accordions, live streams, and root routing ([#23](https://github.com/cr0cK/herdr-anywhere/issues/23)) ([b8220d5](https://github.com/cr0cK/herdr-anywhere/commit/b8220d563eb37eb3bd50104d51ee8b39eacc7c46))
* **nav:** implement NAV-P5 Agents/Shells separation, verbatim titles, top sheets, and 2-view flow ([#28](https://github.com/cr0cK/herdr-anywhere/issues/28)) ([fb9ae10](https://github.com/cr0cK/herdr-anywhere/commit/fb9ae109280200ce1917a33bfea059053bd9d381))
* **nav:** open on a HOSTS root page with titled feed headers and system back (NAV-P8) ([#56](https://github.com/cr0cK/herdr-anywhere/issues/56)) ([707b103](https://github.com/cr0cK/herdr-anywhere/commit/707b103795dd3786de2eed9ecee87e2912ac5f3f))
* **nav:** redraw navigation on the mockup kit (NAV-P7) ([#50](https://github.com/cr0cK/herdr-anywhere/issues/50)) ([ffa87b6](https://github.com/cr0cK/herdr-anywhere/commit/ffa87b68ad24ee49123936ec02526bfdb9a95762))
* **nav:** refine CLI design system, workspace cards, and direct actions (NAV-P6) ([#41](https://github.com/cr0cK/herdr-anywhere/issues/41)) ([11665d2](https://github.com/cr0cK/herdr-anywhere/commit/11665d24aa3c0c3e62adccf7d13950d2d166a4a2))
* **nav:** scope a workspace from its header, two-line scoped title, no status filter ([#85](https://github.com/cr0cK/herdr-anywhere/issues/85)) ([ffe069b](https://github.com/cr0cK/herdr-anywhere/commit/ffe069b1c2f0a9cbf46fafb0b426e89260472b37))
* **session:** implement NAV-P1 multi-machine session store and sync boundary ([#20](https://github.com/cr0cK/herdr-anywhere/issues/20)) ([8fa8aa3](https://github.com/cr0cK/herdr-anywhere/commit/8fa8aa3c5df9e3e95cd30a3e00a453f891e61118))
* **ssh:** add encrypted machine and TOFU known-host repositories ([#7](https://github.com/cr0cK/herdr-anywhere/issues/7)) ([2f32073](https://github.com/cr0cK/herdr-anywhere/commit/2f32073e9c2ea3f65d4cc5712bb30ef96bb8a839))
* **ssh:** implement CI, Android manifest guards, Protocol 22 codec, and domain models ([#5](https://github.com/cr0cK/herdr-anywhere/issues/5)) ([c84d068](https://github.com/cr0cK/herdr-anywhere/commit/c84d06818316bf5f14b74b833dbaa2e4afacee64))
* **ssh:** implement Tailscale SSH transport, socket bridge, and Isolate pool ([#6](https://github.com/cr0cK/herdr-anywhere/issues/6)) ([f6b487f](https://github.com/cr0cK/herdr-anywhere/commit/f6b487f389392320481d67523e90387026c5178d))
* **trm:** ANSI parser, palette and Readable shaping on a real-output corpus (TRM-P1) ([#89](https://github.com/cr0cK/herdr-anywhere/issues/89)) ([26c551c](https://github.com/cr0cK/herdr-anywhere/commit/26c551c34399bae83522ae7107ea84faeb98e5fd))
* **ui:** implement NAV-P2 0px CLI design system and SSH Hosts reskin ([#21](https://github.com/cr0cK/herdr-anywhere/issues/21)) ([7a03b90](https://github.com/cr0cK/herdr-anywhere/commit/7a03b90c890f84f9b072bfadd50d87470e00c799))
* **ui:** implement SSH-P4 design system foundation and anti-drift guard ([#8](https://github.com/cr0cK/herdr-anywhere/issues/8)) ([db74e5f](https://github.com/cr0cK/herdr-anywhere/commit/db74e5fd6aafd827cbd283d31f5fb78db4c48fd8))
* **ui:** implement SSH-P5 machines, host form, TOFU, auth check, and diagnostics ([#9](https://github.com/cr0cK/herdr-anywhere/issues/9)) ([16abf0b](https://github.com/cr0cK/herdr-anywhere/commit/16abf0b546f35374874b38e67b50d6a05c8d5761))
* **ui:** keep the primary action on the right of every action row ([#52](https://github.com/cr0cK/herdr-anywhere/issues/52)) ([7223441](https://github.com/cr0cK/herdr-anywhere/commit/7223441421cb5bde9d41f904e9a272b5130cb55f))


### Fixed

* **aut:** show the SSH Password star only while a password is required ([#45](https://github.com/cr0cK/herdr-anywhere/issues/45)) ([#59](https://github.com/cr0cK/herdr-anywhere/issues/59)) ([c556371](https://github.com/cr0cK/herdr-anywhere/commit/c5563714946568b4155aac173f34094bf4c21318))
* **nav:** cross-fade the AGENTS/SHELLS list in the short-height folded rail ([#73](https://github.com/cr0cK/herdr-anywhere/issues/73)) ([#77](https://github.com/cr0cK/herdr-anywhere/issues/77)) ([906c6c9](https://github.com/cr0cK/herdr-anywhere/commit/906c6c9784a07f687e76075887cc197f37ef0a09))
* **nav:** cross-fade the AGENTS/SHELLS list on the landscape and tablet rails ([#69](https://github.com/cr0cK/herdr-anywhere/issues/69)) ([#74](https://github.com/cr0cK/herdr-anywhere/issues/74)) ([d848b1b](https://github.com/cr0cK/herdr-anywhere/commit/d848b1bc7ffc592be2db56e3d27cd78d0daefec8))
* **nav:** cross-fade the folded portrait AGENTS/SHELLS list ([#76](https://github.com/cr0cK/herdr-anywhere/issues/76)) ([#79](https://github.com/cr0cK/herdr-anywhere/issues/79)) ([26628fc](https://github.com/cr0cK/herdr-anywhere/commit/26628fc3aa03c50c0b36aece1ac9b7d9abaf360a))
* **nav:** honor iOS Reduce Motion wherever NAV reduces motion ([#55](https://github.com/cr0cK/herdr-anywhere/issues/55)) ([#64](https://github.com/cr0cK/herdr-anywhere/issues/64)) ([a814537](https://github.com/cr0cK/herdr-anywhere/commit/a814537c2f3d20559c9afa8fc944bea8e42cc356))
* **nav:** move the host routes under /hosts ([#54](https://github.com/cr0cK/herdr-anywhere/issues/54)) ([#61](https://github.com/cr0cK/herdr-anywhere/issues/61)) ([5a9c3e8](https://github.com/cr0cK/herdr-anywhere/commit/5a9c3e8ee34502528d83c0cf7912c9926c784ff9))
* **nav:** open and close dialogs and bottom sheets without motion under reduced motion ([#63](https://github.com/cr0cK/herdr-anywhere/issues/63)) ([#67](https://github.com/cr0cK/herdr-anywhere/issues/67)) ([ad86b80](https://github.com/cr0cK/herdr-anywhere/commit/ad86b8083ceafcab16fb44680188bcea64746bd2))
* **nav:** push Add Host, Host Details and Edit Profile through HerdrPageRoute ([#66](https://github.com/cr0cK/herdr-anywhere/issues/66)) ([#71](https://github.com/cr0cK/herdr-anywhere/issues/71)) ([3d25b6a](https://github.com/cr0cK/herdr-anywhere/commit/3d25b6a115f3a5e4b8010989355e7214054e7b1f))
* **nav:** refuse to save an edit whose host was deleted meanwhile ([#65](https://github.com/cr0cK/herdr-anywhere/issues/65)) ([#72](https://github.com/cr0cK/herdr-anywhere/issues/72)) ([9bcff56](https://github.com/cr0cK/herdr-anywhere/commit/9bcff561a9302ec05439b2a2659473dd685044c5))
* **nav:** show Host not found for a host path whose host is gone ([#60](https://github.com/cr0cK/herdr-anywhere/issues/60)) ([#68](https://github.com/cr0cK/herdr-anywhere/issues/68)) ([dde5d87](https://github.com/cr0cK/herdr-anywhere/commit/dde5d8730ecc8a0285e1b2f6e480028f289b40fb))
* **nav:** slide the AGENTS/SHELLS accent underline with the list cross-fade ([#62](https://github.com/cr0cK/herdr-anywhere/issues/62)) ([#70](https://github.com/cr0cK/herdr-anywhere/issues/70)) ([8762544](https://github.com/cr0cK/herdr-anywhere/commit/8762544fa15c19800aacbb8bfc6580a85c7d73d4))
* **ssh:** stop suggesting the maintainer's name as SSH username hint ([#51](https://github.com/cr0cK/herdr-anywhere/issues/51)) ([00dd495](https://github.com/cr0cK/herdr-anywhere/commit/00dd4956de59b5b6655adbdc60fba43e03081fc1))
