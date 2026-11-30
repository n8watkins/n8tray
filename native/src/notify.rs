//! The host's notifications as Windows toasts.
//!
//! The host already honours the "Notifications" setting before it sends an
//! `Event::Notify` (`n8tray_core::host`), so every event that arrives here is
//! one the user wants. A toast needs a sender name, the AppUserModelID: the
//! installed copy uses the one on its Start menu shortcut (the installer,
//! `native/installer/n8tray.nsi`), so the user's notification settings for
//! N8 Tray carry over. A copy in a home of its own (tests, `N8TRAY_HOME`)
//! uses a test ID instead and never borrows the real sender's.
//!
//! A toast that fails is logged and nothing else.
#![forbid(unsafe_code)]

use n8tray_core::folders::Folders;
use n8tray_platform::toast::{self, Shown};
use tracing::{info, warn};

/// The AppUserModelID of the installer's Start menu shortcut.
pub const REAL_AUMID: &str = "com.n8watkins.n8tray";
/// The sender of a copy running in a home of its own.
pub const TEST_AUMID: &str = "com.n8watkins.n8tray.test";

/// The sender for a copy running with `folders`.
pub fn aumid(folders: &Folders) -> &'static str {
    if folders.isolated {
        TEST_AUMID
    } else {
        REAL_AUMID
    }
}

/// Shows a toast without blocking the caller (WinRT runs on a thread of its
/// own, which Windows needs for a COM call).
pub fn show(folders: &Folders, title: &str, body: &str) {
    let aumid = aumid(folders);
    let (title, body) = (title.to_string(), body.to_string());
    let spawned =
        std::thread::Builder::new()
            .name("toast".into())
            .spawn(move || match toast::show(aumid, &title, &body) {
                Ok(Shown::Shown) => info!("Notification shown: {title}: {body}"),
                Ok(Shown::Blocked(why)) => {
                    info!("Notification not shown ({why} for {aumid}): {title}: {body}")
                }
                Err(e) => warn!("Notification could not be shown: {e}: {title}: {body}"),
            });
    if let Err(e) = spawned {
        warn!("Notification could not be shown: no thread: {e}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn a_home_of_its_own_never_uses_the_installed_sender() {
        assert_eq!(aumid(&Folders::under(Path::new("/tmp/n8-a"))), TEST_AUMID);
    }

    #[test]
    fn the_installed_copy_uses_the_shortcuts_id() {
        let mut real = Folders::under(Path::new("/tmp/n8-a"));
        real.isolated = false;
        assert_eq!(aumid(&real), REAL_AUMID);
        let nsi = include_str!("../installer/n8tray.nsi");
        assert!(nsi.contains(REAL_AUMID), "the installer names another ID");
    }
}
