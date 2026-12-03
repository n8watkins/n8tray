//! The data folder migration (docs/NATIVE-SWITCH.md, "The data folder, on
//! Windows"): Traybay's own files move from `%LOCALAPPDATA%\N8Tray` to
//! `%LOCALAPPDATA%\Traybay` once, journaled in `Traybay\migration.json`, so
//! that a crash at any point is finished by the next start.
//!
//! 1. **Check.** Another host holding `N8Tray\run\host.lock` (an old copy
//!    still running) means no migration this time ([`Outcome::Waiting`]);
//!    the caller has asked it to exit first, and the next start tries again.
//! 2. **Journal.** `{ "from": "<old folder>", "step": "copy", "started": ... }`.
//! 3. **Copy** Traybay's own files (`settings.json`, `status.json`,
//!    `history`, `logs`) into the new folder and flush them; the originals
//!    stay untouched until R2. Settings keep every key; the host's own
//!    history rows and log files take Traybay's name.
//! 4. **Move** the host-installed apps (`apps`, `tools`), if any: the apps
//!    running from them are written to the journal and stopped, each folder
//!    is renamed into the new folder (same volume, so a rename), and the
//!    host starts the listed apps again from there ([`Outcome::Migrated`]).
//! 5. **Done.** `"step": "done"`; from here only the new folder is
//!    Traybay's.
//!
//! Before "done" the old folder is the one in charge: a copy that stopped
//! halfway starts again from the originals and overwrites what it wrote; a
//! move that stopped halfway renames what is left, and the apps the journal
//! lists are started from wherever their folder now is. There is never a
//! moment where both folders are in charge.
//!
//! `modules` and `run` stay where they are: the apps still on contract 2
//! compute them themselves, and the contract 2 bridge reads them there.

use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tracing::{info, warn};

use crate::folders::Folders;
use crate::lease::HostLock;
use crate::legacy::OldFolders;
use crate::util::write_atomic;

/// The journal's file name in Traybay's folder.
pub const JOURNAL: &str = "migration.json";

/// How long apps running from the old `apps` and `tools` get to close
/// before they are ended.
const STOP_GRACE: Duration = Duration::from_secs(10);

/// Where the migration is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Step {
    Copy,
    Move,
    Done,
}

/// `migration.json`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Journal {
    pub from: PathBuf,
    pub step: Step,
    pub started: DateTime<Utc>,
    /// The apps that ran from the old `apps` or `tools` when step 4 began,
    /// to be started again from the new place.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub running: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub finished: Option<DateTime<Utc>>,
}

/// How a start's migration ended.
#[derive(Debug, Clone, PartialEq)]
pub enum Outcome {
    /// There is no old folder: nothing to migrate.
    Nothing,
    /// An earlier start finished it.
    AlreadyDone,
    /// Finished now. `restart`: the apps to start again from the new place.
    Migrated { restart: Vec<String> },
    /// An old host holds the old lock: Traybay starts without migrating and
    /// tries again at the next start.
    Waiting,
    /// A test stopped it after a step, as a crash would.
    Interrupted(Step),
    /// It failed; the journal says where, and the next start goes on.
    Failed(String),
}

/// The journal in `folders`, if any.
pub fn journal(folders: &Folders) -> Option<Journal> {
    let text = std::fs::read_to_string(folders.base().join(JOURNAL)).ok()?;
    serde_json::from_str(&text).ok()
}

/// The host has the apps the move stopped ([`Outcome::Migrated`]'s
/// `restart`): the journal forgets them, so later starts do not start them
/// again. Until this is written, every start hands them over again.
pub fn handed_over(folders: &Folders) -> io::Result<()> {
    match journal(folders) {
        Some(mut j) if j.step == Step::Done && !j.running.is_empty() => {
            j.running.clear();
            write_journal(folders, &j)
        }
        _ => Ok(()),
    }
}

fn write_journal(folders: &Folders, journal: &Journal) -> io::Result<()> {
    let mut text = serde_json::to_string_pretty(journal).map_err(io::Error::other)?;
    text.push('\n');
    write_atomic(&folders.base().join(JOURNAL), text.as_bytes())
}

/// Runs the migration from `old` into `folders`, or goes on with one that
/// stopped. `after` is called after each step is written to the journal;
/// returning false stops there, as a crash would (tests).
pub fn run(old: &OldFolders, folders: &Folders, after: &mut dyn FnMut(Step) -> bool) -> Outcome {
    match run_inner(old, folders, after) {
        Ok(outcome) => outcome,
        Err(e) => {
            warn!(
                "The move from {} stopped: {e}; it goes on at the next start",
                old.base.display()
            );
            Outcome::Failed(e.to_string())
        }
    }
}

fn run_inner(
    old: &OldFolders,
    folders: &Folders,
    after: &mut dyn FnMut(Step) -> bool,
) -> io::Result<Outcome> {
    let mut journal = match journal(folders) {
        Some(j) if j.step == Step::Done && j.running.is_empty() => return Ok(Outcome::AlreadyDone),
        // Done, but the apps it stopped were never handed to a host (the
        // process ended in between): they are started now.
        Some(j) if j.step == Step::Done => {
            info!(
                "The move is done; starting the apps it stopped again: {}",
                j.running.join(", ")
            );
            return Ok(Outcome::Migrated { restart: j.running });
        }
        Some(j) => j,
        None if !old.exists() => return Ok(Outcome::Nothing),
        None => Journal {
            from: old.base.clone(),
            step: Step::Copy,
            started: Utc::now(),
            running: Vec::new(),
            finished: None,
        },
    };
    if !journal.from.is_dir() {
        // The old folder went away before the move finished: there is
        // nothing left to copy, so the new folder is in charge.
        warn!(
            "{} is gone; the move from it ends here",
            journal.from.display()
        );
        journal.step = Step::Done;
        journal.finished = Some(Utc::now());
        write_journal(folders, &journal)?;
        return Ok(Outcome::Migrated {
            restart: std::mem::take(&mut journal.running),
        });
    }
    let old = OldFolders::under(&journal.from);

    // 1. Check: held for the whole migration, so no old copy starts in it.
    let Some(_lock) = HostLock::acquire(&old.run)? else {
        info!(
            "An earlier N8 Tray still runs ({} is held); Traybay starts without moving its files and tries again at the next start",
            old.run.join("host.lock").display()
        );
        return Ok(Outcome::Waiting);
    };

    // 2. Journal.
    if journal.step == Step::Copy {
        info!(
            "Moving Traybay's files from {} to {}",
            old.base.display(),
            folders.base().display()
        );
        write_journal(folders, &journal)?;

        // 3. Copy.
        copy_own_files(&old, folders)?;
        journal.step = Step::Move;
        write_journal(folders, &journal)?;
        if !after(Step::Copy) {
            return Ok(Outcome::Interrupted(Step::Copy));
        }
    }

    // 4. Move the host-installed apps.
    if journal.step == Step::Move {
        let installed = host_installed(&old);
        if journal.running.is_empty() {
            journal.running = running(&installed);
            if !journal.running.is_empty() {
                write_journal(folders, &journal)?;
            }
        }
        stop(&installed);
        for (name, target) in [("apps", &folders.apps), ("tools", &folders.tools)] {
            move_folder(&old.base.join(name), target)?;
        }
        journal.step = Step::Done;
        journal.finished = Some(Utc::now());
        write_journal(folders, &journal)?;
        if !after(Step::Move) {
            return Ok(Outcome::Interrupted(Step::Move));
        }
    }

    // 5. Done.
    info!(
        "Traybay's files are in {}; the old folder {} stays until the next release",
        folders.base().display(),
        old.base.display()
    );
    let restart = journal.running.clone();
    if !after(Step::Done) {
        return Ok(Outcome::Interrupted(Step::Done));
    }
    Ok(Outcome::Migrated { restart })
}

/// Step 3: copies `settings.json`, `status.json`, `history` and `logs`,
/// overwriting what an earlier try wrote, then flushes each file.
fn copy_own_files(old: &OldFolders, folders: &Folders) -> io::Result<()> {
    for (from, to) in [
        (
            old.base.join("settings.json"),
            folders.settings_file.clone(),
        ),
        (old.base.join("status.json"), folders.status_file.clone()),
    ] {
        if from.is_file() {
            copy_file(&from, &to, |bytes| bytes)?;
        }
    }
    copy_dir(
        &old.base.join("history"),
        &folders.history,
        |name| Some(name.to_string()),
        rename_host_rows,
    )?;
    copy_logs(&old.base.join("logs"), &folders.logs)
}

/// The day logs `n8tray.<day>.log` become `traybay.<day>.log`, so the log's
/// own clean-up keeps the last 7 days of both. Today's file may already be
/// open, written by this start: the old day is then added at its end once,
/// under a line that says where it came from (and that a repeated copy
/// finds).
fn copy_logs(from: &Path, to: &Path) -> io::Result<()> {
    use std::io::Write;
    let Ok(entries) = std::fs::read_dir(from) else {
        return Ok(());
    };
    for entry in entries {
        let entry = entry?;
        if !entry.file_type()?.is_file() {
            continue;
        }
        let name = entry.file_name().to_string_lossy().to_string();
        let target = to.join(match name.strip_prefix("n8tray") {
            Some(rest) => format!("traybay{rest}"),
            None => name.clone(),
        });
        let bytes = std::fs::read(entry.path())?;
        if !target.exists() {
            write_atomic(&target, &bytes)?;
            continue;
        }
        let marker = format!("--- N8 Tray's log, moved from {name} ---\n");
        let now = std::fs::read(&target)?;
        if now.windows(marker.len()).any(|w| w == marker.as_bytes()) {
            continue;
        }
        let mut file = std::fs::OpenOptions::new().append(true).open(&target)?;
        file.write_all(marker.as_bytes())?;
        file.write_all(&bytes)?;
        file.sync_all()?;
    }
    Ok(())
}

/// The host's own history rows (`<minute>,n8tray,...`) take its new id.
fn rename_host_rows(bytes: Vec<u8>) -> Vec<u8> {
    let Ok(text) = String::from_utf8(bytes.clone()) else {
        return bytes;
    };
    let mut out = String::with_capacity(text.len());
    for line in text.split_inclusive('\n') {
        let mut fields = line.splitn(3, ',');
        match (fields.next(), fields.next(), fields.next()) {
            (Some(minute), Some("n8tray"), Some(rest)) => {
                out.push_str(minute);
                out.push_str(",traybay,");
                out.push_str(rest);
            }
            _ => out.push_str(line),
        }
    }
    out.into_bytes()
}

fn copy_file(from: &Path, to: &Path, transform: impl Fn(Vec<u8>) -> Vec<u8>) -> io::Result<()> {
    let bytes = std::fs::read(from)?;
    write_atomic(to, &transform(bytes))
}

/// Copies the files directly in `from` (the host keeps no subfolders in
/// `history`), named by `name`.
fn copy_dir(
    from: &Path,
    to: &Path,
    name: impl Fn(&str) -> Option<String>,
    transform: impl Fn(Vec<u8>) -> Vec<u8> + Copy,
) -> io::Result<()> {
    let Ok(entries) = std::fs::read_dir(from) else {
        return Ok(());
    };
    for entry in entries {
        let entry = entry?;
        if !entry.file_type()?.is_file() {
            continue;
        }
        let file_name = entry.file_name().to_string_lossy().to_string();
        let Some(target) = name(&file_name) else {
            continue;
        };
        copy_file(&entry.path(), &to.join(target), transform)?;
    }
    Ok(())
}

/// An app the old host installed: its id and its folder under the old
/// `apps` or `tools`.
#[derive(Debug, Clone, PartialEq)]
struct Installed {
    id: String,
    dir: PathBuf,
}

/// The apps of the old modules folder whose `installDir` is in the old
/// `apps` or `tools` (`%N8TRAY_APPS%`, `%N8TRAY_TOOLS%`).
fn host_installed(old: &OldFolders) -> Vec<Installed> {
    let Ok(entries) = std::fs::read_dir(&old.modules) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for entry in entries.flatten() {
        let Ok(text) = std::fs::read_to_string(entry.path()) else {
            continue;
        };
        let Ok(value) = traybay_contract::parse_json(&text) else {
            continue;
        };
        let (Some(id), Some(dir)) = (
            value.get("id").and_then(Value::as_str),
            value.get("installDir").and_then(Value::as_str),
        ) else {
            continue;
        };
        let folder = [("%N8TRAY_APPS%", "apps"), ("%N8TRAY_TOOLS%", "tools")]
            .into_iter()
            .find_map(|(placeholder, name)| {
                dir.strip_prefix(placeholder).map(|rest| {
                    let mut path = old.base.join(name);
                    for part in rest.split(['/', '\\']).filter(|p| !p.is_empty()) {
                        path.push(part);
                    }
                    path
                })
            });
        if let Some(dir) = folder {
            out.push(Installed {
                id: id.to_string(),
                dir,
            });
        }
    }
    out.sort_by(|a, b| a.id.cmp(&b.id));
    out
}

/// The processes whose executable is inside `dir`.
fn processes_in(dir: &Path) -> Vec<u32> {
    let mut processes = traybay_platform::process::Processes::new();
    let Ok(snapshot) = processes.snapshot() else {
        return Vec::new();
    };
    snapshot
        .processes
        .iter()
        .filter(|p| traybay_platform::process::exe_path(p.pid).is_some_and(|exe| inside(&exe, dir)))
        .map(|p| p.pid)
        .collect()
}

fn inside(path: &Path, dir: &Path) -> bool {
    let norm = |p: &Path| {
        dunce::simplified(p)
            .to_string_lossy()
            .replace('/', "\\")
            .trim_end_matches('\\')
            .to_lowercase()
    };
    let (path, dir) = (norm(path), norm(dir));
    path.starts_with(&format!("{dir}\\"))
}

/// The ids of the apps that run from their folder now.
fn running(installed: &[Installed]) -> Vec<String> {
    installed
        .iter()
        .filter(|app| !processes_in(&app.dir).is_empty())
        .map(|app| app.id.clone())
        .collect()
}

/// Asks every process running from an installed app's folder to close, and
/// ends those still there after [`STOP_GRACE`]. A folder with a running exe
/// in it cannot be renamed on Windows.
fn stop(installed: &[Installed]) {
    let pids: Vec<u32> = installed
        .iter()
        .flat_map(|a| processes_in(&a.dir))
        .collect();
    if pids.is_empty() {
        return;
    }
    for app in installed {
        let running = processes_in(&app.dir);
        if !running.is_empty() {
            info!(
                "{}: stopped to move its folder ({} processes)",
                app.id,
                running.len()
            );
        }
    }
    for pid in &pids {
        traybay_platform::signal::close_request(*pid);
    }
    let end = Instant::now() + STOP_GRACE;
    while Instant::now() < end && installed.iter().any(|a| !processes_in(&a.dir).is_empty()) {
        std::thread::sleep(Duration::from_millis(200));
    }
    for app in installed {
        for pid in processes_in(&app.dir) {
            if let Err(e) = traybay_platform::signal::force_stop(pid) {
                warn!("{}: pid {pid} could not be ended ({e})", app.id);
            }
        }
    }
    // Ending a process is asynchronous on Windows: its exe stays mapped, and
    // its folder cannot be renamed, until it is really gone.
    let end = Instant::now() + EXIT_WAIT;
    while Instant::now() < end && installed.iter().any(|a| !processes_in(&a.dir).is_empty()) {
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// How long an ended process gets to be gone, and how long a rename is tried
/// again while something else (a virus scanner reading the exe that just
/// ran) still holds a file in the folder.
const EXIT_WAIT: Duration = Duration::from_secs(5);
const RENAME_RETRY: Duration = Duration::from_secs(10);

/// `std::fs::rename`, tried again for [`RENAME_RETRY`] when Windows refuses
/// it for a file in use (access denied, sharing violation).
fn rename(from: &Path, to: &Path) -> io::Result<()> {
    let end = Instant::now() + RENAME_RETRY;
    loop {
        match std::fs::rename(from, to) {
            Ok(()) => return Ok(()),
            Err(e) if in_use(&e) && Instant::now() < end => {
                std::thread::sleep(Duration::from_millis(250));
            }
            Err(e) => return Err(e),
        }
    }
}

/// Access denied (5) or a sharing violation (32): what Windows says while a
/// file in the folder is still open or mapped.
fn in_use(e: &io::Error) -> bool {
    cfg!(windows) && matches!(e.raw_os_error(), Some(5 | 32))
}

/// Renames `from` to `to` (same volume). A `to` that exists gets each entry
/// of `from` that it does not have yet; what is left of `from` then goes.
fn move_folder(from: &Path, to: &Path) -> io::Result<()> {
    if !from.is_dir() {
        return Ok(());
    }
    if let Some(parent) = to.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if !to.exists() {
        rename(from, to)?;
        info!("Moved {} to {}", from.display(), to.display());
        return Ok(());
    }
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let target = to.join(entry.file_name());
        if target.exists() {
            warn!(
                "{} is already in {}; the old copy stays in {}",
                entry.file_name().to_string_lossy(),
                to.display(),
                from.display()
            );
            continue;
        }
        rename(&entry.path(), &target)?;
    }
    if std::fs::read_dir(from)?.next().is_none() {
        std::fs::remove_dir(from)?;
    }
    info!(
        "Moved the contents of {} to {}",
        from.display(),
        to.display()
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Homes {
        _dir: tempfile::TempDir,
        old: OldFolders,
        folders: Folders,
    }

    fn homes() -> Homes {
        let dir = tempfile::tempdir().unwrap();
        let old = OldFolders::under(&dir.path().join("N8Tray"));
        let folders = Folders::under(&dir.path().join("Traybay"));
        std::fs::create_dir_all(old.base.join("history")).unwrap();
        std::fs::create_dir_all(old.base.join("logs")).unwrap();
        std::fs::create_dir_all(&old.modules).unwrap();
        std::fs::create_dir_all(&old.run).unwrap();
        std::fs::write(
            old.base.join("settings.json"),
            r#"{ "schemaVersion": 1, "notifications": true, "laterKey": { "kept": 1 } }"#,
        )
        .unwrap();
        std::fs::write(old.base.join("status.json"), "{}").unwrap();
        std::fs::write(
            old.base.join("history/2026-12-01.csv"),
            "minute,app,memoryMb,privateMb,cpuPercent,gpuMemMb,processes\n\
             2026-12-01T10:00:00Z,n8tray,5.0,3.0,0.10,0.0,1\n\
             2026-12-01T10:00:00Z,voicedock,90.0,80.0,1.00,0.0,2\n",
        )
        .unwrap();
        std::fs::write(old.base.join("logs/n8tray.2026-12-01.log"), "line\n").unwrap();
        std::fs::write(old.modules.join("voicedock.json"), "{}").unwrap();
        // An app the old host installed, in the old `apps`.
        std::fs::create_dir_all(old.base.join("apps/fake/1.0.0")).unwrap();
        std::fs::write(old.base.join("apps/fake/1.0.0/fake.exe"), "exe").unwrap();
        std::fs::write(
            old.modules.join("fake.json"),
            r#"{ "contract": 2, "id": "fake", "installDir": "%N8TRAY_APPS%/fake/1.0.0" }"#,
        )
        .unwrap();
        Homes {
            _dir: dir,
            old,
            folders,
        }
    }

    fn check_moved(h: &Homes) {
        let settings: Value =
            serde_json::from_str(&std::fs::read_to_string(&h.folders.settings_file).unwrap())
                .unwrap();
        assert_eq!(settings["notifications"], true);
        assert_eq!(settings["laterKey"]["kept"], 1, "every key is kept");
        let history = std::fs::read_to_string(h.folders.history.join("2026-12-01.csv")).unwrap();
        assert!(history.contains(",traybay,5.0"), "{history}");
        assert!(history.contains(",voicedock,90.0"), "{history}");
        assert!(!history.contains("n8tray"), "{history}");
        assert!(h.folders.logs.join("traybay.2026-12-01.log").is_file());
        assert!(h.folders.apps.join("fake/1.0.0/fake.exe").is_file());
        assert!(!h.old.base.join("apps").exists());
        // The originals stay; modules and run are the contract 2 apps'.
        assert!(h.old.base.join("settings.json").is_file());
        assert!(h.old.base.join("history/2026-12-01.csv").is_file());
        assert!(h.old.modules.join("voicedock.json").is_file());
        assert!(!h.folders.modules.join("voicedock.json").exists());
        assert_eq!(journal(&h.folders).unwrap().step, Step::Done);
    }

    #[test]
    fn moves_once_and_keeps_the_originals() {
        let h = homes();
        let outcome = run(&h.old, &h.folders, &mut |_| true);
        assert_eq!(outcome, Outcome::Migrated { restart: vec![] });
        check_moved(&h);
        // A later start finds it done and copies nothing again.
        std::fs::write(h.old.base.join("settings.json"), "{}").unwrap();
        assert_eq!(run(&h.old, &h.folders, &mut |_| true), Outcome::AlreadyDone);
        assert!(
            std::fs::read_to_string(&h.folders.settings_file)
                .unwrap()
                .contains("laterKey")
        );
    }

    /// A crash after each step, then a clean start: the same result.
    #[test]
    fn a_crash_after_any_step_is_finished_by_the_next_start() {
        for crash in [Step::Copy, Step::Move, Step::Done] {
            let h = homes();
            let outcome = run(&h.old, &h.folders, &mut |step| step != crash);
            assert_eq!(outcome, Outcome::Interrupted(crash), "{crash:?}");
            let again = run(&h.old, &h.folders, &mut |_| true);
            if crash == Step::Done || crash == Step::Move {
                // The journal said done before the crash.
                assert_eq!(again, Outcome::AlreadyDone, "{crash:?}");
            } else {
                assert_eq!(again, Outcome::Migrated { restart: vec![] }, "{crash:?}");
            }
            check_moved(&h);
        }
    }

    /// A crash halfway through the copy: the journal says copy, the next
    /// start copies again from the originals over what was written.
    #[test]
    fn a_half_written_copy_is_written_again() {
        let h = homes();
        write_journal(
            &h.folders,
            &Journal {
                from: h.old.base.clone(),
                step: Step::Copy,
                started: Utc::now(),
                running: vec![],
                finished: None,
            },
        )
        .unwrap();
        std::fs::create_dir_all(&h.folders.history).unwrap();
        std::fs::write(&h.folders.settings_file, "{ half").unwrap();
        assert_eq!(
            run(&h.old, &h.folders, &mut |_| true),
            Outcome::Migrated { restart: vec![] }
        );
        check_moved(&h);
    }

    /// A crash inside step 4, with one folder renamed and the other not.
    #[test]
    fn a_half_done_move_renames_what_is_left_and_restarts_the_listed_apps() {
        let h = homes();
        std::fs::create_dir_all(h.old.base.join("tools/kit")).unwrap();
        std::fs::write(h.old.base.join("tools/kit/k.exe"), "k").unwrap();
        assert_eq!(
            run(&h.old, &h.folders, &mut |step| step != Step::Copy),
            Outcome::Interrupted(Step::Copy)
        );
        // `apps` was renamed, then the process ended; `fake` ran.
        move_folder(&h.old.base.join("apps"), &h.folders.apps).unwrap();
        let mut j = journal(&h.folders).unwrap();
        j.running = vec!["fake".into()];
        write_journal(&h.folders, &j).unwrap();
        assert_eq!(
            run(&h.old, &h.folders, &mut |_| true),
            Outcome::Migrated {
                restart: vec!["fake".into()]
            }
        );
        check_moved(&h);
        assert!(h.folders.tools.join("kit/k.exe").is_file());
    }

    /// A crash after the journal says done but before a host took the apps
    /// the move stopped: the next start still hands them over, and once
    /// handed over they are not started again.
    #[test]
    fn apps_stopped_by_the_move_are_started_even_after_a_crash_at_done() {
        for crash in [Step::Move, Step::Done] {
            let h = homes();
            assert_eq!(
                run(&h.old, &h.folders, &mut |step| step != Step::Copy),
                Outcome::Interrupted(Step::Copy)
            );
            let mut j = journal(&h.folders).unwrap();
            j.running = vec!["fake".into()];
            write_journal(&h.folders, &j).unwrap();
            assert_eq!(
                run(&h.old, &h.folders, &mut |step| step != crash),
                Outcome::Interrupted(crash),
                "{crash:?}"
            );
            let restart = Outcome::Migrated {
                restart: vec!["fake".into()],
            };
            assert_eq!(run(&h.old, &h.folders, &mut |_| true), restart, "{crash:?}");
            // Not handed over yet (another crash): still listed.
            assert_eq!(run(&h.old, &h.folders, &mut |_| true), restart, "{crash:?}");
            handed_over(&h.folders).unwrap();
            assert_eq!(
                run(&h.old, &h.folders, &mut |_| true),
                Outcome::AlreadyDone,
                "{crash:?}"
            );
            check_moved(&h);
        }
    }

    /// A file in the folder still open for a moment (an app's exe right after
    /// it was ended, a scanner reading it): Windows refuses the rename, and
    /// the move tries again instead of failing (the Bridge job's test home
    /// run failed here with "Access is denied").
    #[cfg(windows)]
    #[test]
    fn a_folder_still_in_use_for_a_moment_is_moved_once_free() {
        let h = homes();
        let held = std::fs::File::open(h.old.base.join("apps/fake/1.0.0/fake.exe")).unwrap();
        std::fs::create_dir_all(h.folders.base()).unwrap();
        let blocked = std::fs::rename(h.old.base.join("apps"), h.folders.base().join("probe"));
        assert!(
            blocked.as_ref().is_err_and(in_use),
            "the open file must block the rename, or this test proves nothing"
        );
        let release = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_secs(1));
            drop(held);
        });
        assert_eq!(
            run(&h.old, &h.folders, &mut |_| true),
            Outcome::Migrated { restart: vec![] }
        );
        release.join().unwrap();
        check_moved(&h);
    }

    #[test]
    fn an_old_host_still_running_means_no_move_this_time() {
        let h = homes();
        let held = HostLock::acquire(&h.old.run).unwrap().unwrap();
        // The lock is per open file; another handle in this process sees it
        // held on Windows and on Unix (flock).
        assert_eq!(run(&h.old, &h.folders, &mut |_| true), Outcome::Waiting);
        assert!(journal(&h.folders).is_none());
        drop(held);
        assert_eq!(
            run(&h.old, &h.folders, &mut |_| true),
            Outcome::Migrated { restart: vec![] }
        );
    }

    /// Today's log is already open in the new folder: the old day is added
    /// at its end once, however often the copy runs.
    #[test]
    fn todays_log_gets_the_old_day_once() {
        let h = homes();
        std::fs::create_dir_all(&h.folders.logs).unwrap();
        let today = h.folders.logs.join("traybay.2026-12-01.log");
        std::fs::write(&today, "new\n").unwrap();
        copy_logs(&h.old.base.join("logs"), &h.folders.logs).unwrap();
        copy_logs(&h.old.base.join("logs"), &h.folders.logs).unwrap();
        let text = std::fs::read_to_string(&today).unwrap();
        assert_eq!(
            text,
            "new\n--- N8 Tray's log, moved from n8tray.2026-12-01.log ---\nline\n"
        );
    }

    #[test]
    fn no_old_folder_is_nothing_to_do() {
        let dir = tempfile::tempdir().unwrap();
        let old = OldFolders::under(&dir.path().join("N8Tray"));
        let folders = Folders::under(&dir.path().join("Traybay"));
        assert_eq!(run(&old, &folders, &mut |_| true), Outcome::Nothing);
        assert!(journal(&folders).is_none());
        assert!(!old.base.exists(), "the old folder is never created");
    }

    #[test]
    fn finds_the_apps_the_old_host_installed() {
        let h = homes();
        assert_eq!(
            host_installed(&h.old),
            [Installed {
                id: "fake".into(),
                dir: h.old.base.join("apps").join("fake").join("1.0.0"),
            }]
        );
        assert!(inside(
            Path::new("C:\\X\\N8Tray\\apps\\fake\\a.exe"),
            Path::new("c:/x/n8tray/apps/fake")
        ));
        assert!(!inside(
            Path::new("C:\\X\\N8Tray\\apps\\fakeother\\a.exe"),
            Path::new("C:\\X\\N8Tray\\apps\\fake")
        ));
    }
}
