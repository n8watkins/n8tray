# The native switch and the Traybay rename

This is the plan for three things: N8 Tray's native Slint window replacing the Tauri app that ships today, the rename to Traybay, and the release machinery that makes both safe.
It is a plan, not the build: nothing here is done yet unless it says so.
It follows the owner's approved plan (stages 2 to 5) and the defaults he has already taken; the decisions still open are in "Decisions for the owner" at the end, each with a recommendation.

File references are to main as of db738f5.
If main has moved when you start a lane, check the references you rely on first.

## Where things stand

- The native shell is `native/` (D33 to D37 in `docs/DECISIONS.md`), a Cargo workspace of its own that builds `n8tray-native.exe`.
  All six screens are merged (hub, app panel, all apps, status details, resource history, settings and about).
- Measured on the owner's PC, the native shell costs about 3 MB closed and 5 to 6.6 MB open, against about 66 MB more for today's Tauri window (D33).
- The Tauri app (`app/src-tauri`, `app/ui`) is what ships: version 0.6.0 is installed on the owner's PC.
- Until the switch the native shell runs only in a home of its own, never writes the sign-in entry, shows no notifications and opens the release page instead of installing updates (D33).

The stages, from the owner's plan:

| Stage | What | Whose word ends it |
|---|---|---|
| 2 | Keyboard and screen reader pass, end-to-end tests of the native window on Windows | CI, then the owner's desktop check |
| 3 | Release machinery and the update bridge test: old app to new, new back to old | CI |
| 4 | The switch: the owner installs a release candidate over his own copy first | The owner's go word |
| 4b | The rename to Traybay (this plan recommends its own release right after the switch; decision 1) | The owner's go word |
| 5 | Delete the Tauri window code after a stable stretch | The owner's word |

## 1. What exists and what is missing

### Installer

- **Today:** Tauri's NSIS bundler makes a per-user installer (`app/src-tauri/tauri.conf.json`: `bundle.targets` `nsis`, `nsis.installMode` `currentUser`, `publisher` `n8builds.dev`, `productName` `N8 Tray`, `identifier` `com.n8watkins.n8tray`).
  It installs `%LOCALAPPDATA%\N8 Tray\n8tray.exe` (with a space; the end-to-end test reads that path, `app/ui/tests/e2e/update.mjs:88`), adds one entry to Installed apps and a Start menu shortcut, and skips the WebView2 install (`webviewInstallMode` `skip`).
- **Missing:** the native shell has no installer of its own.
  Tauri's bundler packages only a Tauri app, so the switch needs an NSIS script of our own that does what Tauri's template does for N8 Tray: the same install folder, the same Installed-apps registry key and display name, the same Start menu shortcut (with the same AppUserModelID, which Windows uses for notifications), the same exe name, per-user with no administrator rights, and the command-line flags the Tauri updater passes (see "The update bridge").
  The exact registry keys and shortcut properties must be read from the template Tauri 2's bundler uses (`installer.nsi` in tauri-bundler) and from a real 0.6.0 install, not guessed.
- **Missing:** `native/assets/n8tray-native.manifest` and `native/build.rs` give the exe its Windows manifest and version resource; the exe is named `n8tray-native.exe` (`native/Cargo.toml` `[[bin]]`), and it must be `n8tray.exe` at the switch, because the sign-in entry, the shortcut and the restart after an update all name that file.

### Self-updater in the native shell

- **Today (Tauri):** `app/src-tauri/src/updater.rs` uses `tauri-plugin-updater` 2.14: it reads the channel's feed, downloads the installer, checks its minisign signature against `plugins.updater.pubkey` in `tauri.conf.json`, stops the host (`on_before_exit`), then runs the installer with `/P /UPDATE /R /ARGS <the current arguments>` through `ShellExecuteW` and exits (`tauri-plugin-updater` 2.14.1, `updater.rs:1052` to `:1082`, `config.rs:41` to `:58`).
  `/P` is passive, `/UPDATE` marks an update, `/R` starts the app again afterwards.
- **Today (core):** `crates/n8tray-core/src/update.rs` decides when to look (a minute after start, then daily), reads the feed with `ureq` (`host.rs:1741` to `:1748`), compares versions with `semver`, and keeps the install's progress (`Install`, `Command::UpdateInstall`) for the snapshot.
  This part is shared, so the native shell already shows "Update available" correctly.
- **Missing:** the native shell installs nothing.
  `native/src/view/intent.rs:71` and the tray menu (`native/src/tray.rs:206` to `:214`) open the release page instead.
  It needs: the download (ureq, already a dependency of the core), a minisign check against the same public key (the `minisign-verify` crate, which is what Tauri's plugin uses), the same `/P /UPDATE /R /ARGS` call of the installer, and the host stopped first so `host.lock` and the lease are released.
- **Missing:** the safe mode the owner chose: after two failed starts, the next start checks for an update and installs it even if automatic installs are off.
  Nothing counts starts today.

### Update feed and channel

- The stable feed is `https://github.com/n8watkins/n8tray/releases/latest/download/latest.json` and the beta feed `https://github.com/n8watkins/n8tray/releases/download/beta/beta.json` (`crates/n8tray-core/src/update.rs:35` to `:41`), in Tauri's `latest.json` format, written by `scripts/updater-feed.mjs` and uploaded by `.github/workflows/app-release.yml`.
- `N8TRAY_UPDATE_FEED` replaces every channel's feed, for tests (`update.rs:23`); the test builds trust a throwaway key and accept plain HTTP through `--config` (D27, `.github/workflows/ci.yml:402` to `:483`).
- The beta channel has its address and a switch in today's window ("Beta versions", `app/ui/src/views/Settings.tsx:89`), but no feed: release-kit cuts only plain `vX.Y.Z` releases (D27).
  That unused channel is the cleanest way to hand the owner a release candidate (see "Owner steps").
- Every 0.6.x install will read the `n8watkins/n8tray` feed address forever, which matters for the rename.

### Sign-in entry

- `crates/n8tray-platform/src/autostart.rs` owns it: the value `N8 Tray` under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, `"<exe>" --autostart`.
  The host's setting is the source of truth and the entry is repaired at start; an entry pointing at another `n8tray.exe` or `n8 tray.exe` is "stale" and repaired, anything else under that name is "foreign" and left alone (`autostart.rs:115` to `:131`).
- The Tauri app passes the command unless the folders are isolated (`app/src-tauri/src/main.rs:146` to `:152`); the native shell passes `None` (`native/src/main.rs`, "The native shell never touches the sign-in entry"), and its "Start at sign-in" switch is disabled (`native/src/view/intent.rs:120`, `native/src/tray.rs:152`).
- **At the switch** the native shell passes the command as the Tauri app does.
  Because the exe keeps its path (`%LOCALAPPDATA%\N8 Tray\n8tray.exe`), the existing entry is already "ours" and nothing is rewritten.

### Settings and data paths

- The host's own files (`settings.json`, `status.json`, `logs\`, `history\`) and the contract's folders (`modules\`, `run\`, `apps\`, `tools\`) all live under `%LOCALAPPDATA%\N8Tray` (no space) on Windows (D16, `crates/n8tray-core/src/folders.rs`, `crates/n8tray-contract/src/paths.rs:118` to `:146`).
- Both shells use the same core, so the settings file, the history CSVs and the status file have the same format; an older build keeps keys it does not know through a load and a save (D32, D35), so going back a version loses nothing.
- The native shell refuses the real home today (`native/src/home.rs`, exit code 3 before anything is written); the switch removes that guard and uses `Folders::from_env()` as the Tauri app does.
- The Tauri app's WebView2 keeps its own data in Tauri's per-identifier folder, by default `%LOCALAPPDATA%\com.n8watkins.n8tray\EBWebView` (confirm on the owner's PC).
  The owner's default: the native shell deletes it on its first start and logs it.

### Single instance

- **Tauri:** `tauri-plugin-single-instance` 2.4 names a mutex, a window class and a window after the identifier: `com.n8watkins.n8tray-sim`, `-sic`, `-siw` (plugin source `platform_impl/windows.rs:59` to `:71`; pinned by `native/src/main.rs`, test `the_names_never_meet_the_installed_apps`).
- **Native:** a named mutex plus one event per request in `n8tray_platform::single` (`crates/n8tray-platform/src/single.rs`), named `N8TrayNative-<hash of the home>` (`native/src/main.rs`, `instance_name`), so it never meets the installed app.
- **The host lock** `host.lock` in the runtime folder is what really keeps two hosts apart, whichever shell runs (spec 8.1, `crates/n8tray-core/src/lease.rs`).
- **The PowerShell tray** is still detected through `Local\N8Tray_SingleInstance` (`crates/n8tray-platform/src/legacy.rs:5`, D13); that stays.
- **At the switch** the native name for the real home can stay as it is: an update runs only after the old copy has exited, and `host.lock` covers any overlap.
  It also checks the Tauri mutex once at start, so a 0.6.x copy still running (a second user session, a failed exit) is asked to exit instead of fighting over the tray icon.

### Notifications

- **Tauri:** `tauri-plugin-notification` shows the host's `Event::Notify` (an app that stopped, a memory problem the user set; `app/src-tauri/src/main.rs:159` to `:172`).
- **Native:** logs them only (`native/src/shell.rs:167` to `:171`).
- **Missing:** a Windows toast from the native shell.
  An unpackaged Win32 app's toasts need an AppUserModelID on its Start menu shortcut, which the installer writes; the native shell must use the same ID as today's shortcut so the user's notification settings for N8 Tray carry over.

### Hosted apps: the lease and the contract

- Nothing in the contract changes at the switch.
  Both shells run the same `n8tray-core` host: the lease `host.json` (`"host": "n8tray"`, `crates/n8tray-core/src/lease.rs:43`), the tokens and status files in `run\`, the manifests in `modules\`, and a Job Object per app the host started, `Local\N8Tray.App.<id>`, which the host opens again by name after a restart (D12, `crates/n8tray-platform/src/win/job.rs:25`).
- Apps keep running while the tray restarts, so an update never stops VoiceDock or N8 Hotkeys.
  What users can see is the lease going stale during the install: an app with `hide-when-hosted` shows its own icon if the gap passes 15 s (spec 8.2).
  The bridge test measures that gap.

### CI's release builds

- `.github/workflows/release.yml` is release-kit's: it verifies the tag, runs `npm run release:check` (which leaves the app crate out, D28) and publishes the GitHub Release.
- `.github/workflows/app-release.yml` runs after it, only in `n8watkins/n8tray` (`if: github.repository == 'n8watkins/n8tray'`, line 40): a Windows job builds `tauri build --bundles nsis` with the signing key and read access only, and a separate job uploads `N8Tray_<version>_x64-setup.exe`, its `.sig`, the checksums and `latest.json`, never replacing a file.
- CI's Update job (`ci.yml:409` to `:483`) builds two Tauri installers with a throwaway key and updates one to the other end to end through the real window (`app/ui/tests/e2e/update.mjs`).
- CI's Native job (`ci.yml:282` to `:378`) formats, lints, tests and builds the native shell on all three OSes and uploads the Windows exe; `native/scripts/check-release.mjs` checks that the installer and App release contain no native file (D33).
- **Missing:** any CI job that builds a native installer, signs it, or updates across shells.
  At the switch `check-release.mjs` turns around: it must check that the installer carries the native exe and no WebView code.

### Smaller open items folded in

- A window focus fix is in progress in another lane; it lands before the Windows end-to-end tests (lane `e2e-windows` waits for it).
- The owner has not yet tried the native window on the real desktop with the mouse, Narrator and High Contrast (owner step 1).
- `Budget::DEFAULT_WARN_MB` in `crates/n8tray-contract/src/manifest.rs:294` says "The defaults for an app without a budget (spec 3.8)", which D38 made untrue: the host no longer uses them, and spec 3.8 no longer describes them.
- The product name in the window is one constant (`view::PRODUCT`, `native/src/view/mod.rs:20`, D37), but `native/src/report.rs:17` and `native/src/tray.rs` (the status line, Downloading, Installing, Restart, the tooltip) still hold "N8 Tray" literals, and so does the core (`crates/n8tray-core/src/host.rs`: "N8 Tray: Problem", the tooltip headline and refusal texts).
- D33 left one choice for "the real hub screen": whether the switch builds with `software` only (no Skia).
  The screens are merged, so that comparison can be made now (lane `tidy`).

## 2. The update bridge

### Old to new: a 0.6.x install takes the native build with no manual step

The 0.6.x Tauri app needs nothing new: it already does every step, and the native release only has to look like a Tauri update to it.

1. 0.6.x reads `latest.json` from the stable feed, sees a newer version and shows Install, as today.
2. On Install, Tauri's updater downloads the file `latest.json` names and checks its minisign signature against the public key built into 0.6.x.
   So the native installer is signed with the same key (`TAURI_SIGNING_PRIVATE_KEY`), with the same signature format.
   The signing does not need the Tauri app: `tauri signer sign` from `@tauri-apps/cli` signs any file (keep the CLI pinned in a small tool package when `app/ui` goes in stage 5).
3. The updater stops the host (lock and lease released, apps keep running), runs the installer with `/P /UPDATE /R /ARGS <arguments>` and exits.
   So our NSIS script accepts exactly those flags: passive progress, update mode (no questions, keep the user's choices), start the app afterwards with the arguments after `/ARGS`.
   It also waits for or closes a `n8tray.exe` still running from the install folder, and never touches any other process: hosted apps run from `%LOCALAPPDATA%\N8Tray\apps` and keep running.
4. The installer replaces the files in `%LOCALAPPDATA%\N8 Tray`, keeps the Installed-apps entry under the same key with the new version, and keeps the Start menu shortcut.
5. The native `n8tray.exe` starts with the old arguments, on the real home:
   - settings, history and status are the same files (same core);
   - the sign-in entry already names this exe, so it is "ours";
   - the Job Objects of running apps are opened again by name, the lease is fresh again within one 5 s tick;
   - it deletes the WebView data folder, once, and logs what it deleted (only when no `msedgewebview2.exe` uses it; otherwise it tries again on the next start).
6. From then on the native shell installs its own updates the same way: same feed, same format, same key, same installer flags.

### New back to old: a rollback

The native shell only installs a version newer than its own (`update::compare`), so a rollback is a roll-forward to the old code:

- **Planned way:** keep the Tauri app buildable until stage 5, and if the native release must be withdrawn, publish a patch release (for example 0.7.1) built from the Tauri app at that version.
  The native updater installs it like any update; Tauri's installer finds an install made with the same keys and folder and upgrades it in place, and the Tauri app reads the same settings (unknown keys kept, D32, D35).
  This only works while the native installer writes exactly what Tauri's does, which is one reason to keep the rename out of the switch release (decision 1).
- **By hand:** the user runs the 0.6.0 installer over the native install.
  Tauri's NSIS installer may ask before installing an older version over a newer one; the bridge test records what it does, and the release notes say it.
- **Safe mode** covers a native release that cannot start at all: after two failed starts the next start checks the feed and installs what it finds, even with automatic installs off.
  A start counts as failed when the process ends before its event loop has run for 30 s (a panic, exit code 101, or a crash); the counter lives in a small file in the host's folder and is cleared after 30 s of running.
  It installs only a signed version newer than its own, at most once per version, and otherwise starts normally, so it can never loop.

### Testing both ways on GitHub's Windows runners

A new CI job, Bridge (Windows), next to today's Update job and built the same way (throwaway key, local plain-HTTP feed, `N8TRAY_UPDATE_FEED`, `--config` for the test builds only, so the real key never reaches a pull request):

1. **Builds:** the last Tauri release from its tag (`v0.6.0`, or whichever is last when the job lands) with the throwaway key; the native installer from the pull request at the next minor version; and, for the rollback, the Tauri app from the pull request at the version after that (`--config` with a raised version).
2. **Old to new:** install the old Tauri build, host the conformance kit's fake module (`n8tray-fake-module`) and let it start, then Install through the old window by WebDriver (as `update.mjs` does today).
   Pass when: the native `n8tray.exe` runs from the same folder at the new version; the fake module's process kept its pid; the lease is fresh again and the gap was under 15 s; the Run value is byte-identical; Installed apps has exactly one N8 Tray entry with the new version; `settings.json` is unchanged in meaning (every key kept); the WebView data folder is gone and the log says so; the Start menu shortcut still has the same AppUserModelID.
3. **New to old:** from that state, Install the higher Tauri build through the native shell (driven through UI Automation, lane `e2e-windows`, or `--install-update` on a test build).
   Pass when the Tauri app runs at its version with the same checks, settings written by the native shell included.
4. **Safe mode:** a native test build that fails its first two starts (a test-only switch, compiled into test builds only) and a newer build in the feed with automatic installs off; the third start installs the newer one.
5. **By hand:** the 0.6.0 installer run over the native install, recording what it shows, and the same checks.

The job runs on pull requests that touch `native/`, the installer, `app-release.yml` or the update code, and on the release candidate's commit.

## 3. The rename to Traybay

The owner chose **Traybay**, one word, in the interface too, and the repo `n8watkins/traybay`.
The rule this plan keeps: everything people see and everything the host owns becomes Traybay; the contract's wire names stay, because other apps already depend on them and changing any of them is a new contract major (spec 10).

### What changes

| Thing | Today | After |
|---|---|---|
| Product name (window, tray menu, tooltip, Copy status, notifications, logs) | N8 Tray | Traybay (`view::PRODUCT` and one constant in the core for its texts) |
| Repo | `n8watkins/n8tray` | `n8watkins/traybay` (GitHub rename, which redirects) |
| Host crates | `n8tray-core`, `n8tray-platform`, `n8tray` (Tauri, deleted in stage 5), `n8tray-native` | `traybay-core`, `traybay-platform`, `traybay` |
| Binary | `n8tray.exe` | `traybay.exe` |
| Install folder | `%LOCALAPPDATA%\N8 Tray` | `%LOCALAPPDATA%\Traybay` |
| Installer and update files | `N8Tray_<v>_x64-setup.exe`, `.sig`, `N8Tray_<v>_SHA256SUMS.txt` | `Traybay_<v>_x64-setup.exe` and so on |
| Installed-apps entry | N8 Tray, publisher n8builds.dev | Traybay, publisher n8builds.dev |
| Start menu shortcut and its AppUserModelID | N8 Tray, `com.n8watkins.n8tray` | Traybay, `dev.n8builds.traybay` (or the owner's choice) |
| Sign-in entry | value `N8 Tray` under `Run` | value `Traybay` |
| Single-instance names | `N8TrayNative-<hash>` | `Traybay-<hash>` |
| Thread names, log file names | `n8tray-*` | `traybay-*` |
| Feed addresses | `github.com/n8watkins/n8tray/...` | `github.com/n8watkins/traybay/...` |
| `RELEASES_PAGE`, `repository` in Cargo, `package.json`, `.release.json`, `releases.json` | `n8watkins/n8tray` | `n8watkins/traybay` |
| `app-release.yml`'s guard | `github.repository == 'n8watkins/n8tray'` | `'n8watkins/traybay'` (otherwise the first release after the rename publishes no installer, silently) |
| Host-only environment variables (`N8TRAY_HOME`, `N8TRAY_UPDATE_FEED`, `N8TRAY_RENDERER`, `N8TRAY_THEME` and the other test switches) | `N8TRAY_*` | `TRAYBAY_*`, with `N8TRAY_HOME` still read as a fallback for one release |

### What stays, and why

These are the contract's names (contract 2): apps, their installers and their CI already use them, so renaming any of them would break every app that ships a manifest today.

- **The data folder `%LOCALAPPDATA%\N8Tray`** (and `~/Library/Application Support/N8Tray`, `n8tray` on Linux), with `modules\`, `run\`, `apps\` and `tools\` under it (spec 2).
  Installers write manifests into `modules\`, apps write tokens and status files into `run\` and read the lease from it, and the apps the host installed run from `apps\`.
  It also cannot be moved while hosted apps run: their executables in `apps\` and their files in `run\` are open, and Windows will not rename a folder with running programs in it.
  The host's own files (`settings.json`, `logs\`, `history\`, `status.json`) stay in the same folder, so there is one folder and no move (decision 2).
- **`N8TRAY_RUN_DIR`, `N8TRAY_MODULES_DIR`, `%N8TRAY_APPS%`, `%N8TRAY_TOOLS%`** (spec 2, 3.2).
- **The lease:** `host.json`, `"host": "n8tray"` and `host.lock` (spec 8).
  The schema allows any id there, but an app could compare it, and nothing is gained by changing it.
- **Job Object names** `Local\N8Tray.App.<id>`: the host finds the jobs of apps that kept running by these names after a restart, including the restart into the renamed build; no user ever sees them.
- **The PowerShell tray's mutex** `Local\N8Tray_SingleInstance`, which is that old program's name.
- **The contract's crates and tools:** `n8tray-contract` (the library and the `n8tray-contract` command), `n8tray-conformance` and `n8tray-fake-module`.
  Adopters install them with `cargo install --git https://github.com/n8watkins/n8tray --tag vX.Y.Z n8tray-conformance` (`crates/n8tray-conformance/README.md:13`); the git address redirects after the rename, the crate and command names would not (decision 3).
- **The schema ids** `https://raw.githubusercontent.com/n8watkins/n8tray/main/spec/schema/*.json` and manifests' `$schema` keys pointing there: after the rename, add a line to the spec that the ids are names, not addresses to fetch, so a redirect that stops working breaks nothing.
- The spec's prose says "Traybay contract, version 2" and "Needs a newer Traybay", with one sentence saying the identifiers keep the `n8tray` name for contract 2.

### Migrating an existing install

The rename release is installed by the previous release's updater, like any update, and the migration is split between the installer (files and the Installed-apps entry) and the app's first start (what the host owns).

- **Installer, in update mode:** installs into `%LOCALAPPDATA%\Traybay`, writes the Traybay Installed-apps entry and shortcut, then removes the N8 Tray entry, shortcut and the old install folder's files (the old exe has exited; if a file is still locked it is left for the app to remove on a later start), and starts `traybay.exe` with `/ARGS`.
  It never touches `%LOCALAPPDATA%\N8Tray`.
- **First start of `traybay.exe`:**
  - the sign-in entry: if the value `N8 Tray` under `Run` names an `n8tray.exe` (ours, by `autostart.rs`'s rule), it is removed and `Traybay` written with the new command, following the user's setting; a foreign `N8 Tray` value is left alone and logged;
  - `autostart.rs`'s classifier also recognizes `traybay.exe` as ours;
  - a leftover `%LOCALAPPDATA%\N8 Tray` folder with only our files in it is deleted, and logged;
  - settings need no migration: same file, same folder;
  - the single instance takes the new name and also checks the old native name once at start, so a leftover old copy is asked to exit.
- **Windows' tray icon settings:** Windows remembers "show this icon on the taskbar" per executable path, so the user may have to drag the icon out of the overflow again once.
  The release notes say so; it cannot be carried over without Explorer's private settings.
- **Notifications:** a new AppUserModelID means Windows treats Traybay as a new sender, with default notification settings.
  Keeping the old ID (`com.n8watkins.n8tray`) avoids that at the cost of an old name in a place no one sees; this plan recommends the new ID (decision 5).

### The update feed after the repo rename

- Every install before the rename reads `https://github.com/n8watkins/n8tray/releases/latest/download/latest.json`.
- GitHub redirects a renamed repo's web, git and release download addresses to the new name, and both updaters follow redirects (ureq and Tauri's reqwest client already follow the `latest/download` redirect today).
- **Limits of the redirects:**
  - they stop for good if a new repository named `n8tray` is ever created under `n8watkins`, so that name must never be reused (and a fork or a transfer can break it too);
  - GitHub documents them as a convenience, not a promise, so the plan does not depend on them alone;
  - links in other repos, the conformance kit's `cargo install --git` lines and `$schema` addresses also live on the redirect.
- **So the rename is ordered to need no redirect for updates:**
  1. the last release under the old repo name (the switch release, or a small one before the rename) already carries the new feed addresses and falls back to the old ones when the new one cannot be reached;
  2. then the repo is renamed;
  3. then the rename release is cut in `n8watkins/traybay`.
  An install older than step 1 still reaches the new feed through the redirect, and one update later it reads the new address directly.
- The bridge test covers the rename too: an install of the release before it updates to the rename release from a feed served under the old path, and every check in "What changes" is asserted.

### Apps that already ship manifests

Nothing changes for them: the contract stays version 2, with the same folders, environment variables, placeholders, lease and status protocol.
A manifest valid today is valid after the rename, an installer that writes to `%LOCALAPPDATA%\N8Tray\modules` keeps working, and an app reading `run\host.json` keeps seeing its host.
The conformance kit keeps its crate names; its README shows the `traybay` git address.

### With the switch or as the next release

**Recommendation: the next release, right after the switch is confirmed on the owner's PC, in one lane.**

- The switch release then changes one thing users depend on, the shell, and its installer writes exactly what Tauri's writes, so a rollback to the Tauri app is an ordinary update.
  After the rename the installer writes a different folder, entry and shortcut, and a Tauri rollback would leave two Installed-apps entries.
- A failure in the bridge test then points at one cause.
- The rename lane can be built and tested while the switch release candidate is with the owner, so it costs no waiting.

Shipping both together means one migration instead of two for users, and only one release whose notes say "the window is new"; the owner may prefer that, and the plan supports it, with the rollback then limited to a roll-forward fix (decision 1).

## 4. Owner steps

Each of these is the owner's, and nothing after it starts without his word.

### Owner step 1 (stage 2): the hands-on desktop check

After lanes `a11y` and `e2e-windows` and the focus fix are merged, the agent gives him one command line that starts a native build in a home of its own next to his installed 0.6.0, with a fake app to host.
On his real desktop, with the mouse:

- [ ] Click the tray icon: the window opens next to it, in one piece, and a click elsewhere closes it.
- [ ] Every view opens and goes back: an app's panel, All apps, Details, History, Settings, About.
- [ ] Start and stop the test app from its row; the row moves and the summary follows.
- [ ] In All apps, hovering a row shows Pin in the sparkline's place, and pinning works.
- [ ] Right-click the tray icon: the menu matches today's.
- [ ] The tray icon matches the taskbar when it switches between light and dark.

With the keyboard and Narrator (Windows + Ctrl + Enter):

- [ ] Tab and Shift+Tab reach every control, arrows move between rows, Escape goes back, then closes.
- [ ] Narrator reads each view's title, each row (name and state), each button, and the summary's full words.

With High Contrast (Windows + Left Alt + Print Screen):

- [ ] Every button has a border, the focused control is clear, and the window has its 1 px border.

Then reply "desktop ok", or what looked wrong.

### Owner step 2 (stage 4): install the release candidate over his own copy

- In his installed N8 Tray 0.6.0: Settings, turn on "Beta versions", then Install when the update shows (this is the real bridge, signed with the real key).
  If he prefers, the agent gives him the installer to run by hand instead (decision 4).
- Then, in normal use for as long as he likes: the icon is in the same place, his apps kept running, it starts at sign-in after a restart, his settings are there, Installed apps has one N8 Tray entry, and a notification shows when an app stops.
- If anything is wrong: Settings, "Beta versions" off, and the agent publishes the rollback build to the beta channel.

### Owner step 3 (stage 4): the go word

"Ship it" releases the switch to the stable channel (`npm run release`, then App release publishes the native installer).

### Owner step 4 (stage 4b): the rename's go word

His word before the repo is renamed on GitHub, since the rename changes public links; the same flow as steps 2 and 3 for the rename release candidate.

### Owner step 5 (stage 5): delete the old window code

His word after the stable stretch.

## 5. Lanes

One lane is one pull request.
Order and scope only, no time estimates.
Each lane follows the agent-brief playbook's rules, keeps the native shell out of what users get until lane `switch`, and ends with `npm run lint`, `npm test` and `npm run check:native` green locally and every CI check green.

| Step | Lane | Owns | Runs with | Done when |
|---|---|---|---|---|
| 0 | `tidy` | `crates/n8tray-contract/src/manifest.rs` (the `Budget` doc comments only), `native/src/report.rs`, `native/src/tray.rs` (texts only), a product-name constant in `crates/n8tray-core` and the host texts that use it, `native/Cargo.toml` features | 2a, 2b, 3a, 3b, 3c | `DEFAULT_WARN_MB` and `DEFAULT_MAX_MB` say they are unused by the host since D38 and kept so contract 2 is unchanged; `git grep '"N8 Tray'` in `native/src` finds only words about the PowerShell tray or the installed Tauri app; the `software`-only build is compared with Skia on the merged screens and the default decided, with a D entry |
| 1 | `focus` (in progress, another lane) | `native/src/window.rs`, `native/src/life.rs` | everything but 2b | as its own brief says |
| 2a | `a11y` | `native/ui/**`, `native/src/view/**` | 0, 3a, 3b, 3c | every view passes a keyboard walk (`gallery::tests::tab_through`) and has accessible names and roles for every control, checked by a test over the UI Automation tree on Windows |
| 2b | `e2e-windows` | `native/tests/e2e/**`, a new Windows job in `ci.yml` | 0, 2a, 3a, 3b, 3c; after 1 | on a Windows runner the release exe starts in a test home with the fake module, and a UI Automation driver opens the window from the tray, walks every view, starts and stops the app, toggles a setting, checks the window closes on focus loss and exits cleanly; screenshots uploaded |
| 3a | `notify` | `crates/n8tray-platform/src/win/toast.rs` (new), `native/src/notify.rs` (new), the `Event::Notify` arm in `native/src/shell.rs` | 0, 2a, 2b, 3b, 3c | a toast shows in a test home with a test AppUserModelID; in the real home it uses the installer's ID; a failure is logged, never fatal; tested on the Windows runner |
| 3b | `updater` | `native/src/update.rs` (new), `native/src/main.rs` (start counter, safe mode), the install arms of `native/src/view/intent.rs` and `native/src/tray.rs`, `minisign-verify` in `native/Cargo.toml` | 0, 2a, 2b, 3c; after 3a (shares `shell.rs`) | downloads, verifies against the key built in, refuses a bad signature, runs the installer with `/P /UPDATE /R /ARGS`; installs only with `N8TRAY_UPDATE_FEED` set and in a test home until lane `switch`; safe mode tested with a test build that fails twice |
| 3c | `installer` | `native/installer/**` (NSIS script, build script), a build-the-installer step in CI's Native job | 0, 2a, 2b, 3a, 3b | the script reproduces 0.6.0's install (folder, Installed-apps key, shortcut and its AppUserModelID, exe name), as read from a real 0.6.0 install on a runner and compared in CI; accepts `/P`, `/S`, `/UPDATE`, `/R`, `/ARGS`; closes only `n8tray.exe` from its own folder; the uninstaller keeps `%LOCALAPPDATA%\N8Tray` |
| 3d | `bridge` | `native/tests/bridge/**`, the Bridge (Windows) job in `ci.yml` | after 3b and 3c | old-to-new, new-to-old, safe mode and by-hand runs from "Testing both ways" all pass on the runner |
| 3e | `rc-channel` | `.github/workflows/rc.yml` (new), `scripts/updater-feed.mjs` (a `--feed-name` option) | after 3c; with 3d | "Run workflow" with a commit and a version such as `0.7.0-rc.1` builds the native installer, signs it with the real key in a read-only job, and publishes it to the `beta` release as `beta.json` plus uniquely named files (replacing only `beta.json`); a dry run leaves nothing published |
| 4 | `switch` | `native/src/home.rs` (guard removed), `native/src/main.rs`, the exe name, `native/scripts/check-release.mjs` (inverted), `.github/workflows/app-release.yml` (builds the native installer), `README.md`, a D entry | after all of stage 3 and owner step 1 | the bridge job passes on this commit; `rc-channel` has given the owner this commit (owner step 2); App release on a test tag in a fork or a dry run produces the same file names and `latest.json`; the PR is merged only after owner step 3 |
| 4b | `rename` | everything in "What changes", the spec's prose, the conformance README, the installer's migration, the first-start migration | built during owner step 2; merged after owner step 4 | the bridge job's rename run passes (install of the previous release, update, every row of "What changes" asserted, the contract names unchanged); `git grep -n 'N8 Tray'` finds only history and the contract-name note |
| 5 | `drop-tauri` | `app/**`, the Tauri parts of `ci.yml` (Lint, Test, Window, App, Update), D28's exclusions in `package.json`, `native/` joined to the root workspace, the copied code (`logs.rs`, `recent.rs`, `open.rs`, the menu model, the badge, the command checks) in one place | after owner step 5 | no Tauri crate or WebView code is left; the root workspace builds the shell; every check green |

Merge order: `tidy`, then `focus`, `a11y`, `notify`, `installer` in any order, then `updater` (after `notify`), `e2e-windows` (after `focus`), then `bridge` and `rc-channel`, then `switch`, then `rename`, then `drop-tauri`.
`a11y` and `e2e-windows` may touch the same view files through test helpers; if so, `a11y` merges first and `e2e-windows` rebases.
Tell running lanes when main moves under them.

## 6. Risks

| Risk | What it would do | What keeps it from happening |
|---|---|---|
| The bridge fails on a real 0.6.0 install | Installs stuck on the Tauri app, or a broken shell | The bridge job builds the real 0.6.0 from its tag; the owner's own copy takes the candidate first through the real feed and key (owner step 2) |
| The installer differs from Tauri's in a key or a shortcut | Two Installed-apps entries, a lost shortcut, notifications that stop | Lane `installer` reads a real 0.6.0 install on a runner and CI compares; the bridge job checks the entry count and the AppUserModelID |
| The signing key is lost or a different key is used | Installed copies can never update again (D27) | The same `TAURI_SIGNING_PRIVATE_KEY`, its backup in the password store; the bridge job fails on a key mismatch |
| Hosted apps stop or show their own icons during an update | VoiceDock restarts or flickers an icon | The installer closes only `n8tray.exe`; Job Objects reopened by name; the bridge job asserts the fake module's pid and a lease gap under 15 s |
| A native release cannot start | The tray is gone until the user reinstalls | Safe mode installs the next fix after two failed starts; the rollback build is always publishable until stage 5 |
| The rename breaks apps | Apps' manifests ignored, apps show their own icons | The contract's names stay (section 3); the bridge job's rename run hosts the fake module through the update |
| The feed redirect stops working | Old installs never see an update | The release before the rename carries the new addresses; never reuse the `n8tray` repo name |
| The repo rename skips App release | A release with no installer and no feed (`if: github.repository == 'n8watkins/n8tray'`) | Lane `rename` changes the guard; its rename run checks App release on a dry run |
| The native window feels different on the real desktop (focus, a frame at the wrong size on a mixed-scale setup, D33, D36) | The owner's daily use suffers | The focus lane, owner step 1, and the candidate stretch before the go word |
| Windows forgets the tray icon's taskbar placement after the rename | The icon moves into the overflow once | Said in the rename's release notes |

## Decisions for the owner

Reply with the number and "yes" to take the recommendation, or your choice.

1. **When the rename ships.**
   Recommendation: its own release right after the switch is confirmed on your PC, built in one lane while you try the switch candidate, because the switch can then roll back to the Tauri app as an ordinary update and a failure has one cause.
   The other way is both in one release: one migration for users, and no Tauri rollback after it.
2. **The data folder keeps its name, `%LOCALAPPDATA%\N8Tray`.**
   Recommendation: keep it, with the contract's other names, because apps' installers and apps themselves use it, it cannot be moved while your apps run from it, and renaming it means a contract 3 that every app must adopt.
   Only the install folder (`%LOCALAPPDATA%\N8 Tray` to `%LOCALAPPDATA%\Traybay`) and what people see change.
3. **The contract's crate and tool names stay `n8tray-contract`, `n8tray-conformance`, `n8tray-fake-module`.**
   Recommendation: keep them for contract 2, because adopters' CI installs them by those names; the spec's prose says Traybay.
4. **How you get the release candidate.**
   Recommendation: through the "Beta versions" switch in your installed N8 Tray, so your own copy runs the exact update every user will; the alternative is running the installer by hand.
5. **The notification sender id after the rename.**
   Recommendation: a new one for Traybay (`dev.n8builds.traybay`), accepting that Windows shows Traybay's notifications with default settings once; the alternative keeps `com.n8watkins.n8tray` out of sight forever.
6. **Version numbers.**
   Recommendation: the switch is 0.7.0 and the rename 0.8.0; 1.0 stays a separate decision.
7. **The rollback path until stage 5.**
   Recommendation: keep the Tauri app buildable and its CI jobs running until stage 5, so a rollback release can be published at once if it is ever needed.
