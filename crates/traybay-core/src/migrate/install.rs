//! The parts of N8 Tray's install that the first start of `traybay.exe`
//! takes over (docs/NATIVE-SWITCH.md, "The install itself, on Windows"); the
//! installer has already written Traybay's folder, Installed-apps entry and
//! shortcut and removed N8 Tray's.

use tracing::{info, warn};
use traybay_platform::autostart::{self, Location, OtherEntry};

use super::{OLD_EXES, OLD_PRODUCT};

/// The sign-in entry: the value `N8 Tray` under `Run` is removed when it
/// starts our old exe (`n8tray.exe`, or the Tauri bundle's `n8 tray.exe`),
/// and logged; a value under that name that starts something else is not
/// ours, and is left alone and logged. The host then writes `Traybay` with
/// the new command, as the user's setting says.
pub fn sign_in() -> OtherEntry {
    sign_in_at(&Location::User)
}

pub fn sign_in_at(location: &Location) -> OtherEntry {
    match autostart::remove_other(location, OLD_PRODUCT, &OLD_EXES) {
        Ok(OtherEntry::None) => OtherEntry::None,
        Ok(OtherEntry::Removed(value)) => {
            info!("Removed N8 Tray's sign-in entry ({value}); Traybay's follows your setting");
            OtherEntry::Removed(value)
        }
        Ok(OtherEntry::Foreign(value)) => {
            info!(
                "A sign-in entry named \"{OLD_PRODUCT}\" starts something else ({value}); it is not N8 Tray's and is left alone"
            );
            OtherEntry::Foreign(value)
        }
        Err(e) => {
            warn!("N8 Tray's sign-in entry could not be checked: {e}");
            OtherEntry::None
        }
    }
}
