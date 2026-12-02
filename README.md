# N8 Tray

One tray for Windows that hosts independent local apps through an open contract.

An app that implements the contract installs a small manifest, reports its status and what it costs in memory and CPU, and runs on its own with its own tray icon.
When N8 Tray runs, it picks the app up, shows it in one hub with every other app, and the app's own icon steps aside.
Nothing is installed without the user asking.

N8 Tray shows what its apps cost, not the whole PC's memory; for that, use a system monitor.
Earlier versions turned the tray dot amber or red when the PC ran low on memory, had a "Low memory notifications" setting and showed the PC's free memory in "Details"; all three are gone.
Apps that ask for it still get told when memory runs low, so they can free some.

## Where Traybay runs

N8 Tray is being renamed Traybay.
Released builds and this repository still say N8 Tray for now.

Traybay is a Windows app.
From 0.7.0 it is the native build: made with Slint, with no web view, so it uses much less memory.
For example, N8 Tray's window measured 66 MB in the 0.6.x app and about 5 MB native.
An installed 0.6.x updates to it like any other update: same install folder, same Start menu shortcut and Installed-apps entry, same settings, history and sign-in entry, and hosted apps keep running.
The Tauri app (`app/`) stays in this repository as the rollback build until the switch is confirmed, then it is deleted; it is no longer released.

There is no macOS or Linux version.
To ask for one, open a GitHub issue on [n8watkins/n8tray](https://github.com/n8watkins/n8tray/issues).

## Status

This repository is new and is being built in phases.

| Phase | What | State |
|---|---|---|
| 1 | The contract: specification, JSON Schema, fixtures and a conformance kit | Done (v0.1.0) |
| 2 | The host core and tray on Windows: discovery, supervision in Job Objects, status, lease, menu, window | Done |
| 3 | Measurement: CPU, memory, GPU, history, alerts, memory pressure, demand rules | Done |
| 4 | The hub: every app with its own icon, panels, status details, settings, resource history; placed at the icon on every taskbar edge; keyboard, screen readers, High Contrast | Done |
| 5 | Checks and opt-in setup, self-update | Self-update done; checks and setup next |
| 11, 12 | macOS and Linux | Not planned; open a GitHub issue to ask for one |

The PowerShell N8 Tray of the owner's earlier setup lives in an archived private repo.

## Layout

```text
spec/
  contract-v3.md     the contract: manifest, status protocol, vocabulary, resources, ownership, security, lease
  schema/            its JSON Schemas (normative for the shape of every document)
  examples/          manifests for VoiceDock, Commentary, Hotkeys and Lead Scraper
  fixtures/          valid and invalid documents every implementation is tested against
  contract-v2.md, v2/  contract 2 (the same contract under its earlier names), kept until the host stops reading it
crates/
  traybay-contract/      the contract's Rust types and validation (contract 3)
  traybay-conformance/   the conformance kit: the traybay-contract CLI (check, probe, the test tray)
                         and traybay-fake-module (contract 3 only)
  n8tray-contract/       contract 2's types, frozen: what the host reads until the rename lane
  n8tray-fake-module/    the contract 2 fake module the host's tests run, frozen with it
  n8tray-platform/       the OS layer: process snapshots, Job Objects, memory, GPU counters,
                         start at sign-in
  n8tray-core/           the host without a window: discovery, intent, supervision, status,
                         ownership, the lease, settings; tested against the fake module
native/                  the app Windows users get (n8tray.exe): tray icon, menu and a Slint
                         window around the host, its updater, and its NSIS installer
app/                     the Tauri app, the 0.6.x shell: kept as the rollback build until
                         the switch is confirmed, then deleted; no longer released
  src-tauri/             the tray app (Tauri 2)
  ui/                    its window (Preact and TypeScript); preview/ runs it against
                         recorded snapshots for screenshots
docs/
  DECISIONS.md       why things are the way they are
tools/
  icons/             the n8builds logo and the script that makes every icon from it
```

Start with [`spec/contract-v3.md`](spec/contract-v3.md).
To make an app follow the contract, use the [conformance kit](crates/traybay-conformance/README.md).

## Development

Needs Rust (the version in `rust-toolchain.toml`, installed by rustup on first use) and Node 22 or later.

```bash
npm install          # release-kit and the git hooks
npm run lint         # cargo fmt --check, clippy with warnings as errors, the text check
npm test             # every test in the workspace
npm run check:native # the native app's format, lint and tests (a Cargo workspace of its own)
```

The native app, on Windows:

```bash
cargo build --manifest-path native/Cargo.toml --release
N8TRAY_HOME=C:\tmp\n8 native\target\release\n8tray.exe   # in folders of its own
```

With `N8TRAY_HOME` it never touches the installed N8 Tray: its folders, its sign-in entry, its apps, and it installs no update unless a test names its own feed (`N8TRAY_UPDATE_FEED`).
Without it, a build that is not the installed `n8tray.exe` refuses to start and says to set `N8TRAY_HOME`; `--real-home` makes it use your real folders anyway, own the sign-in entry and install updates, as the installed app does.
`n8tray --exit` ends a running N8 Tray (apps keep running) and `n8tray --hide` closes its window, from any copy of the exe, and starting it again (or with `--show`) opens the window.
`native/installer/build-installer.ps1` makes the installer; after each release, the App release workflow (`.github/workflows/app-release.yml`) builds, signs and publishes it with the update feed.

The Tauri app (the rollback build) embeds its window, so build the window before Cargo builds the app:

```bash
npm ci --prefix app/ui && npm run build --prefix app/ui
cargo run -p n8tray            # N8TRAY_HOME=/tmp/n8 keeps it in its own folders
```

Its window's own checks:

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
