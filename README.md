# N8 Tray

One tray for Windows, macOS and Linux that hosts independent local apps through an open contract.

An app that implements the contract installs a small manifest, reports its status and what it costs in memory and CPU, and runs on its own with its own tray icon.
When N8 Tray runs, it picks the app up, shows it in one hub with every other app, and the app's own icon steps aside.
Nothing is installed without the user asking.

N8 Tray shows what its apps cost, not the whole PC's memory; for that, use a system monitor.
Earlier versions turned the tray dot amber or red when the PC ran low on memory, had a "Low memory notifications" setting and showed the PC's free memory in "Details"; all three are gone.
Apps that ask for it still get told when memory runs low, so they can free some.

## Where Traybay runs

N8 Tray is being renamed Traybay.
Released builds and this repository still say N8 Tray for now.

Three systems run it, in two shells:

- **Windows: the native app.**
  It is built with Slint and has no web view, so it uses much less memory.
  For example, N8 Tray's window measured 66 MB in the current app and about 5 MB native.
  It ships with the switch to the native build; until then, the released Windows app is still the Tauri one.
- **macOS and Linux: the same app in a web view.**
  It runs in the system's web view (WKWebView on macOS, WebKitGTK on Linux).
  Not released there yet.
- New features reach Windows first; macOS and Linux get them in later batches.

[docs/PARITY.md](docs/PARITY.md) lists every window feature and which shell has it.

### First open on a Mac

The Mac app is not signed with an Apple Developer ID and is not notarized by Apple, so macOS asks you to approve it once.
On macOS 15 and later, open System Settings, Privacy & Security, click "Open Anyway" under the message about Traybay, then confirm.
On older versions, Control-click the app and choose Open.
Updates after that install without this prompt.
A Mac managed by a company may not allow apps that are not notarized, and then Traybay cannot run there.

## Status

This repository is new and is being built in phases.

| Phase | What | State |
|---|---|---|
| 1 | The contract: specification, JSON Schema, fixtures and a conformance kit | Done (v0.1.0) |
| 2 | The host core and tray on Windows: discovery, supervision in Job Objects, status, lease, menu, window | Done |
| 3 | Measurement: CPU, memory, GPU, history, alerts, memory pressure, demand rules | Done |
| 4 | The hub: every app with its own icon, panels, status details, settings, resource history; placed at the icon on every taskbar edge; keyboard, screen readers, High Contrast | Done |
| 5 | Checks and opt-in setup, self-update | Self-update done; checks and setup next |
| 11, 12 | macOS and Linux | Later |

The PowerShell N8 Tray that runs on the owner's PC today lives in a private repo until the Tauri app replaces it.

## Layout

```text
spec/
  contract-v2.md     the contract: manifest, status protocol, vocabulary, resources, ownership, security, lease
  schema/            its JSON Schemas (normative for the shape of every document)
  examples/          manifests for VoiceDock, Commentary, Hotkeys and Lead Scraper
  fixtures/          valid and invalid documents every implementation is tested against
crates/
  n8tray-contract/       the contract's Rust types and validation
  n8tray-conformance/    the conformance kit: the n8tray-contract CLI (check, probe, the test tray)
                         and n8tray-fake-module
  n8tray-platform/       the OS layer: process snapshots, Job Objects, memory, GPU counters,
                         start at sign-in
  n8tray-core/           the host without a window: discovery, intent, supervision, status,
                         ownership, the lease, settings; tested against the fake module
app/
  src-tauri/             the tray app (Tauri 2): icon with a level badge, native menu, window,
                         single instance, start at sign-in
  ui/                    the window (Preact and TypeScript): a view of the host's snapshot;
                         preview/ runs it against recorded snapshots for screenshots
docs/
  DECISIONS.md       why things are the way they are
tools/
  icons/             the n8builds logo and the script that makes every icon from it
```

Start with [`spec/contract-v2.md`](spec/contract-v2.md).
To make an app follow the contract, use the [conformance kit](crates/n8tray-conformance/README.md).

## Development

Needs Rust (the version in `rust-toolchain.toml`, installed by rustup on first use) and Node 22 or later.

```bash
npm install        # release-kit and the git hooks
npm run lint       # cargo fmt --check, clippy with warnings as errors, the text check
npm test           # every test in the workspace
```

The tray app embeds its window, so build the window before Cargo builds the app:

```bash
npm ci --prefix app/ui && npm run build --prefix app/ui
cargo run -p n8tray            # the tray; N8TRAY_HOME=/tmp/n8 keeps it in its own folders
```

`n8tray --exit` ends a running N8 Tray (apps keep running), `n8tray --hide` closes its window, and starting it again (or with `--show`) opens the window.

The window's own checks:

```bash
cd app/ui
npm test           # view models and keyboard (Vitest)
npm run screens    # every view, light, dark and High Contrast, against recorded snapshots;
                   # pictures in app/ui/screens/, plus the keyboard path and an accessibility scan
npm run fixtures:json  # after editing preview/fixtures.ts: rewrite native/fixtures/*.json from it
npm run preview    # the same window in a browser at http://localhost:1430/?fixture=busy&view=hub
```

`node app/ui/tests/e2e/webdriver.mjs` drives the real window through tauri-driver, and `node scripts/tray-budget.mjs --app <n8tray>` measures N8 Tray's memory and CPU against its budgets (D24).

Commits follow Conventional Commits and land through pull requests; see [RELEASING.md](RELEASING.md) and [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE)
