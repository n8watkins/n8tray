//! N8 Tray's host logic, with no window and no Tauri: a plain library that
//! the tray app drives and that is tested with data and with the conformance
//! kit's fake module.
//!
//! The [`host::Host`] owns every app the modules folder describes. It reads
//! manifests ([`discovery`]), keeps the user's intent ([`settings`]), starts
//! and stops apps only through what their manifest declares
//! ([`supervisor`]), reads their status ([`status_io`]), verifies which
//! processes they own ([`verify`]), writes the host lease ([`lease`]) and
//! publishes one [`model::HostSnapshot`] for the tray and the window to show.

pub mod alerts;
pub mod demand;
pub mod discovery;
pub mod folders;
pub mod history;
pub mod host;
pub mod lease;
pub mod logging;
pub mod model;
pub mod pins;
pub mod placement;
pub mod pressure;
pub mod resolve;
pub mod settings;
pub mod status_io;
pub mod supervisor;
pub mod tooltip;
pub mod update;
pub mod util;
pub mod verify;

/// The product's name as the host words it in its tooltip, notices, refusals
/// and log lines: the one place to change it (the rename to Traybay is this
/// line). Words that name the PowerShell tray or the installed Tauri app are
/// not the product and keep theirs.
pub const PRODUCT_NAME: &str = "N8 Tray";

/// This host's version.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

#[cfg(test)]
mod tests {
    /// The window titles, the tray texts and the exe's version details all
    /// read this name (`native/build.rs` parses it from this file). The rename
    /// to Traybay must change it together with the title table in
    /// `native/tests/e2e/native-e2e.ps1`, which spells the name out.
    #[test]
    fn the_product_name_is_today_s() {
        assert_eq!(super::PRODUCT_NAME, "N8 Tray");
    }
}
