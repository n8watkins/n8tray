//! The move from N8 Tray to Traybay on a user's PC (docs/NATIVE-SWITCH.md,
//! "The data folder, on Windows" and "The install itself, on Windows";
//! removed in R3). The installer does the files and the Installed-apps
//! entry; the first start of `traybay.exe` does what the host owns:
//!
//! - [`ask_old_copies_to_exit`]: an N8 Tray still running (the native shell's
//!   or the Tauri app's single-instance names) is asked to exit;
//! - [`data`]: Traybay's own files move to `%LOCALAPPDATA%\Traybay`,
//!   journaled so a crash is finished by the next start;
//! - [`install::sign_in`]: the sign-in value `N8 Tray` goes when it starts
//!   our old exe (the host then writes `Traybay` as the user's setting says);
//! - [`leftovers`]: the old install folder, when only our files are left in
//!   it, and the Tauri app's WebView folders are deleted.
//!
//! Every old name the migration looks for is here, so ending it (R3) is
//! deleting this folder and its calls.

pub mod data;
pub mod install;
pub mod leftovers;

use std::time::Duration;

use tracing::{info, warn};

use crate::discovery::{Problem, ProblemKind};
use crate::folders::Folders;
use crate::legacy::OldFolders;

/// The product's old name: the Installed-apps entry, the Start menu shortcut
/// and the sign-in value N8 Tray used.
pub const OLD_PRODUCT: &str = "N8 Tray";
/// The old exe names: the native shell's and the Tauri bundle's.
pub const OLD_EXES: [&str; 2] = ["n8tray.exe", "n8 tray.exe"];
/// The old install folder under `%LOCALAPPDATA%`.
pub const OLD_INSTALL_FOLDER: &str = "N8 Tray";
/// The Tauri app's identifier: its WebView data folder and its
/// single-instance objects are named after it.
pub const TAURI_IDENTIFIER: &str = "com.n8watkins.n8tray";
/// The old native shell's single-instance names: `N8TrayNative-<hash>`.
pub const OLD_INSTANCE_PREFIX: &str = "N8TrayNative-";

/// The single-instance name an N8 Tray native shell used for a runtime
/// folder (`N8TrayNative-<FNV-1a of the lower-case path>`), as Traybay's
/// own name is made.
pub fn old_instance_name(run: &std::path::Path) -> String {
    format!(
        "{OLD_INSTANCE_PREFIX}{:016x}",
        crate::util::fnv1a(run.to_string_lossy().to_lowercase().as_bytes())
    )
}

/// Asks an N8 Tray that still runs to exit, through its single-instance
/// names: the native shell of the old folder's home, and the Tauri app.
/// Returns false when one still runs after `wait`.
pub fn ask_old_copies_to_exit(old: &OldFolders, wait: Duration) -> bool {
    use traybay_platform::single::{self, Request, TauriCopy};
    let name = old_instance_name(&old.run);
    let mut gone = true;
    if single::is_running(&name) {
        info!("An earlier N8 Tray runs ({name}); asking it to exit");
        if single::send(&name, Request::Exit, wait) && !single::is_running(&name) {
            info!("The earlier N8 Tray exited");
        } else {
            warn!("The earlier N8 Tray did not exit when asked");
            gone = false;
        }
    }
    match single::tauri_copy_exit(TAURI_IDENTIFIER, wait) {
        TauriCopy::None => {}
        TauriCopy::Exited => info!("Asked the running N8 Tray (the Tauri app) to exit; it did"),
        TauriCopy::StillRunning { asked } => {
            warn!(
                "The N8 Tray Tauri app still runs{}",
                if asked {
                    " after it was asked to exit"
                } else {
                    " and could not be asked to exit"
                }
            );
            gone = false;
        }
    }
    gone
}

/// What the first start did, for the host.
#[derive(Debug, Default)]
pub struct Started {
    /// The apps the move stopped, to start again (`Options::start_first`).
    pub start_first: Vec<String>,
    /// Lines for Details (`Options::notices`).
    pub notices: Vec<Problem>,
}

/// Runs the first-start migration for `folders` (every start; it does
/// nothing once done). `after` is the test hook of [`data::run`].
pub fn first_start(
    folders: &Folders,
    wait: Duration,
    after: &mut dyn FnMut(data::Step) -> bool,
) -> Started {
    let mut started = Started::default();
    let Some(old) = folders.bridge.clone() else {
        return started;
    };
    // An old copy is asked to exit first: one started by hand after the move
    // may have written its sign-in value again.
    let gone = !old.exists() || ask_old_copies_to_exit(&old, wait);
    if !folders.isolated {
        install::sign_in();
    }
    if !old.exists() {
        return started;
    }
    if !gone {
        started.notices.push(waiting(&old));
        return started;
    }
    match data::run(&old, folders, after) {
        data::Outcome::Migrated { restart } => started.start_first = restart,
        data::Outcome::Waiting => started.notices.push(waiting(&old)),
        data::Outcome::Failed(e) => started.notices.push(Problem {
            file: old.base.clone(),
            id: None,
            kind: ProblemKind::Migration,
            message: format!(
                "Your N8 Tray files were not all moved to Traybay ({e}); Traybay tries again at the next start"
            ),
        }),
        data::Outcome::Interrupted(step) => {
            info!("The move stopped after {step:?} (test)");
        }
        data::Outcome::Nothing | data::Outcome::AlreadyDone => {}
    }
    started
}

fn waiting(old: &OldFolders) -> Problem {
    Problem {
        file: old.base.clone(),
        id: None,
        kind: ProblemKind::Migration,
        message: "An earlier N8 Tray is still running, so your settings and history were not moved to Traybay yet: close it (right-click its tray icon, Exit), then start Traybay again".into(),
    }
}
