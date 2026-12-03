//! What the Tauri app (0.6.x) left that the native shell never uses: its
//! window's WebView data, `%LOCALAPPDATA%\dev.n8builds.traybay` (Tauri keeps
//! it in a folder named after the app's identifier). The first start of the
//! native shell in the real home deletes it and logs what it deleted
//! (docs/NATIVE-SWITCH.md, "Settings and data paths"; D47).
//!
//! Only while nothing uses it: the folder is renamed first, which Windows
//! refuses while a file in it is open (a WebView2 process of a Tauri copy
//! that has not ended yet), and only the renamed folder is deleted. A folder
//! in use is tried again a few times, then at the next start. A home of its
//! own (`TRAYBAY_HOME`, tests) never touches it.
#![forbid(unsafe_code)]

use std::io;
use std::path::{Path, PathBuf};
use std::time::Duration;

use traybay_core::folders::Folders;
use tracing::{info, warn};

/// The Tauri app's identifier (`app/src-tauri/tauri.conf.json`), which names
/// its WebView data folder and its single-instance objects.
pub const TAURI_IDENTIFIER: &str = "dev.n8builds.traybay";
/// How often a folder in use is tried again, and how many times in all.
const RETRY_EVERY: Duration = Duration::from_secs(15);
const TRIES: u32 = 20;

/// The folder for a `%LOCALAPPDATA%`.
pub fn webview_folder(local_app_data: &Path) -> PathBuf {
    local_app_data.join(TAURI_IDENTIFIER)
}

/// How one try ended.
#[derive(Debug)]
pub enum Removal {
    /// There is no such folder.
    Absent,
    /// Deleted: this many files and bytes.
    Removed { files: u64, bytes: u64 },
    /// It could not be renamed: something still uses it.
    InUse(io::Error),
    /// Renamed, but not all of it could be deleted.
    Failed(io::Error),
}

/// Deletes `folder` and what is left of an earlier try (`<folder>.removing-*`),
/// renaming it first so that a folder in use is never half deleted.
pub fn remove(folder: &Path) -> Removal {
    let (Some(parent), Some(name)) = (folder.parent(), folder.file_name()) else {
        return Removal::Absent;
    };
    let name = name.to_string_lossy().to_string();
    let mut removed = (0u64, 0u64);
    // An earlier try renamed it and could not finish.
    if let Ok(entries) = std::fs::read_dir(parent) {
        let earlier = format!("{name}.removing-");
        for entry in entries.flatten() {
            if entry.file_name().to_string_lossy().starts_with(&earlier) {
                let (files, bytes) = measure(&entry.path());
                if std::fs::remove_dir_all(entry.path()).is_ok() {
                    removed = (removed.0 + files, removed.1 + bytes);
                }
            }
        }
    }
    if !folder.exists() {
        return if removed.0 > 0 || removed.1 > 0 {
            Removal::Removed {
                files: removed.0,
                bytes: removed.1,
            }
        } else {
            Removal::Absent
        };
    }
    let aside = parent.join(format!("{name}.removing-{}", std::process::id()));
    if let Err(e) = std::fs::rename(folder, &aside) {
        return Removal::InUse(e);
    }
    let (files, bytes) = measure(&aside);
    match std::fs::remove_dir_all(&aside) {
        Ok(()) => Removal::Removed {
            files: removed.0 + files,
            bytes: removed.1 + bytes,
        },
        Err(e) => Removal::Failed(e),
    }
}

/// The files under `dir` and their bytes.
fn measure(dir: &Path) -> (u64, u64) {
    let mut out = (0, 0);
    let Ok(entries) = std::fs::read_dir(dir) else {
        return out;
    };
    for entry in entries.flatten() {
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_dir() {
            let (f, b) = measure(&entry.path());
            out = (out.0 + f, out.1 + b);
        } else {
            out.0 += 1;
            out.1 += entry.metadata().map_or(0, |m| m.len());
        }
    }
    out
}

/// In the real home, deletes the Tauri window's WebView data on a thread of
/// its own, trying again while it is in use, and logs what happened.
pub fn remove_webview_data_in_background(folders: &Folders) {
    if folders.isolated {
        return;
    }
    let Some(local) = std::env::var_os("LOCALAPPDATA").filter(|v| !v.is_empty()) else {
        return;
    };
    let folder = webview_folder(Path::new(&local));
    let _ = std::thread::Builder::new()
        .name("traybay-leftovers".into())
        .spawn(move || {
            for attempt in 1..=TRIES {
                match remove(&folder) {
                    Removal::Absent => return,
                    Removal::Removed { files, bytes } => {
                        info!(
                            "Deleted the Tauri window's WebView data {} ({files} files, {:.1} MB); this Traybay has no WebView",
                            folder.display(),
                            bytes as f64 / (1024.0 * 1024.0)
                        );
                        return;
                    }
                    Removal::Failed(e) => {
                        warn!(
                            "The Tauri window's WebView data {} was only partly deleted ({e}); the rest goes at the next start",
                            folder.display()
                        );
                        return;
                    }
                    Removal::InUse(e) if attempt < TRIES => {
                        info!(
                            "The Tauri window's WebView data {} is still in use ({e}); trying again in {} s",
                            folder.display(),
                            RETRY_EVERY.as_secs()
                        );
                        std::thread::sleep(RETRY_EVERY);
                    }
                    Removal::InUse(e) => warn!(
                        "The Tauri window's WebView data {} is still in use ({e}); trying again at the next start",
                        folder.display()
                    ),
                }
            }
        });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_folder_is_the_tauri_apps() {
        let conf: serde_json::Value = serde_json::from_str(
            &std::fs::read_to_string(
                Path::new(env!("CARGO_MANIFEST_DIR")).join("../app/src-tauri/tauri.conf.json"),
            )
            .unwrap(),
        )
        .unwrap();
        assert_eq!(conf["identifier"].as_str(), Some(TAURI_IDENTIFIER));
        assert_eq!(
            webview_folder(Path::new("C:/Users/x/AppData/Local")),
            Path::new("C:/Users/x/AppData/Local/dev.n8builds.traybay")
        );
    }

    #[test]
    fn deletes_the_folder_and_says_what_it_held() {
        let dir = tempfile::tempdir().unwrap();
        let folder = dir.path().join(TAURI_IDENTIFIER);
        assert!(matches!(remove(&folder), Removal::Absent));
        std::fs::create_dir_all(folder.join("EBWebView/Default")).unwrap();
        std::fs::write(folder.join("EBWebView/Local State"), b"12345").unwrap();
        std::fs::write(folder.join("EBWebView/Default/Preferences"), b"123").unwrap();
        // Next to it, what is not its own stays.
        std::fs::create_dir_all(dir.path().join("Traybay")).unwrap();
        std::fs::create_dir_all(dir.path().join(format!("{TAURI_IDENTIFIER}.measure"))).unwrap();
        match remove(&folder) {
            Removal::Removed { files, bytes } => assert_eq!((files, bytes), (2, 8)),
            other => panic!("{other:?}"),
        }
        assert!(!folder.exists());
        let mut left: Vec<String> = std::fs::read_dir(dir.path())
            .unwrap()
            .map(|e| e.unwrap().file_name().to_string_lossy().to_string())
            .collect();
        left.sort();
        assert_eq!(left, ["Traybay", "dev.n8builds.traybay.measure"]);
        assert!(matches!(remove(&folder), Removal::Absent));
    }

    #[test]
    fn what_an_earlier_try_left_goes_too() {
        let dir = tempfile::tempdir().unwrap();
        let folder = dir.path().join(TAURI_IDENTIFIER);
        let earlier = dir.path().join(format!("{TAURI_IDENTIFIER}.removing-42"));
        std::fs::create_dir_all(&earlier).unwrap();
        std::fs::write(earlier.join("f"), b"1").unwrap();
        assert!(matches!(
            remove(&folder),
            Removal::Removed { files: 1, bytes: 1 }
        ));
        assert!(!earlier.exists());
    }

    /// A file held open, as a WebView2 process holds its profile: the folder
    /// is left whole and reported in use.
    #[cfg(windows)]
    #[test]
    fn a_folder_in_use_is_left_whole() {
        let dir = tempfile::tempdir().unwrap();
        let folder = dir.path().join(TAURI_IDENTIFIER);
        std::fs::create_dir_all(folder.join("EBWebView")).unwrap();
        let path = folder.join("EBWebView/lock");
        std::fs::write(&path, b"x").unwrap();
        let held = std::fs::File::open(&path).unwrap();
        assert!(matches!(remove(&folder), Removal::InUse(_)));
        assert!(path.exists());
        drop(held);
        assert!(matches!(remove(&folder), Removal::Removed { files: 1, .. }));
    }
}
