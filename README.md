# herdr-anywhere

A clean-room Flutter mobile client (iOS & Android) for [Herdr](https://herdr.dev) over direct SSH.

`herdr-anywhere` brings Herdr's workspace, tab, pane, and coding-agent workflow to your phone—faithful to the mental model of Herdr desktop, adapted for one-handed mobile supervision.

## Highlights

- **Direct SSH, zero extra daemons:** Connects straight to your host's `herdr.sock` over a single multiplexed SSH connection (one NDJSON RPC channel + one `events.subscribe` event channel).
- **Faithful to Herdr desktop, tuned for mobile:** Preserves Herdr's exact hierarchy—workspaces (including linked Git worktrees), tabs, panes, and detected agent states (`idle`, `working`, `blocked`, `done`)—with fast mobile navigation and attention-first triage.
- **Dual terminal view:** Switch cleanly between **Readable** mode (`recent_unwrapped`, reflowed for mobile screens) and **Raw** mode (`visible`, faithful ANSI terminal grid for TUIs and diffs).
- **Built on the official protocol:** Grounded strictly in the official Herdr socket API schema (protocol 22, `herdr 0.9.0`).

## Roadmap

- **V1 — Core Mobile Client:** SSH host management, multiplexed RPC + live event transport in a background Dart Isolate, desktop-faithful workspace/tab/pane navigation, agent status & interaction, Readable and Raw terminal views.
- **V2 — `herdr-greenlight` Plugin Integration:** Native mobile surfacing for the shared `herdr-greenlight` plugin (GitHub PR status, CI checks, and coding-agent provider quotas) over Herdr's official metadata tokens and plugin action APIs, shared seamlessly with Herdr desktop.

## Repository Layout

```text
app/                                  Flutter application (iOS & Android)
docs/
├─ architecture.md                    Clean-room client & transport architecture
└─ protocol/herdr-protocol-22.json    Official Herdr 0.9.0 socket API schema
```

## Development

Requires Flutter stable (`>= 3.50.0`, Dart `^3.14.0`) and [pre-commit](https://pre-commit.com) installed locally.

```bash
cd app && flutter pub get && cd ..
pre-commit install --install-hooks
make check
```

## Contributing

Contributions are welcome under our clean-room policy and Contributor License Agreement. Please read [`CONTRIBUTING.md`](./CONTRIBUTING.md) before opening a pull request.

## License

[`AGPL-3.0-only`](./LICENSE). Copyright (C) 2026 Alexis Mineaud.

Run it, study it, change it, pass it on. The one obligation worth knowing: if you deploy a modified version and let others interact with it over a network, section 13 of the AGPL requires you to offer those users the complete source code of *your* modified version. Running it unmodified for yourself asks nothing of you.

Contributions require agreement to the CLA in [`CONTRIBUTING.md`](./CONTRIBUTING.md) so official builds can also be distributed on mobile app stores and under alternative licenses.

`herdr-anywhere` is an independent project and is not affiliated with, endorsed by, or sponsored by Herdr or its authors. Herdr is referenced here solely to identify the server protocol this client communicates with.

Third-party attributions (including the upstream Herdr protocol schema) are listed in [`NOTICE`](./NOTICE).
