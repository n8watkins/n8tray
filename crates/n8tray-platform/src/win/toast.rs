//! A Windows toast through the WinRT notification API (`ToastNotifier`), for
//! an unpackaged app: the sender is named by an AppUserModelID, which is the
//! one on the Start menu shortcut for the installed app.

use windows::Data::Xml::Dom::XmlDocument;
use windows::UI::Notifications::{
    NotificationSetting, ToastNotification, ToastNotificationManager,
};
use windows::Win32::System::WinRT::{RO_INIT_MULTITHREADED, RoInitialize};
use windows::core::HSTRING;

use crate::toast::Shown;

/// Hands `xml` to Windows as a toast from `aumid`. Runs WinRT on the calling
/// thread, so call it from a worker, never the UI thread.
pub fn show(aumid: &str, xml: &str) -> Result<Shown, String> {
    // A thread that already has a COM mode answers with an error code that is
    // fine to ignore: WinRT works in the mode it has.
    let _ = unsafe { RoInitialize(RO_INIT_MULTITHREADED) };
    let fail = |what: &str| {
        let what = what.to_string();
        move |e: windows::core::Error| format!("{what}: {e}")
    };
    let notifier = ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(aumid))
        .map_err(fail("creating the notifier"))?;
    // A sender Windows has no record of (no shortcut, no registration) cannot
    // be asked for its setting; showing is still tried and has the last word.
    match notifier.Setting() {
        Ok(NotificationSetting::Enabled) => {}
        Ok(setting) => return Ok(Shown::Blocked(format!("{setting:?}"))),
        Err(_) => {}
    }
    let doc = XmlDocument::new().map_err(fail("creating the toast's XML"))?;
    doc.LoadXml(&HSTRING::from(xml))
        .map_err(fail("loading the toast's XML"))?;
    let toast =
        ToastNotification::CreateToastNotification(&doc).map_err(fail("creating the toast"))?;
    notifier.Show(&toast).map_err(fail("showing the toast"))?;
    Ok(Shown::Shown)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::toast::toast_xml;

    /// The XML must load into WinRT's own parser and the sender must be
    /// accepted. The toast itself is shown only on a CI runner (a throwaway
    /// machine), never on a developer's desktop.
    #[test]
    fn windows_takes_the_toast() {
        let _ = unsafe { RoInitialize(RO_INIT_MULTITHREADED) };
        let doc = XmlDocument::new().unwrap();
        doc.LoadXml(&HSTRING::from(toast_xml("T & t", "b <b>")))
            .unwrap();
        if std::env::var_os("CI").is_none() {
            eprintln!("not on CI: the toast is not shown");
            return;
        }
        // A throwaway runner has no shortcut for the test sender: register
        // it as an unpackaged app does without one, under HKCU.
        let key = winreg::RegKey::predef(winreg::enums::HKEY_CURRENT_USER)
            .create_subkey(r"Software\Classes\AppUserModelId\com.n8watkins.n8tray.test")
            .unwrap()
            .0;
        key.set_value("DisplayName", &"N8 Tray test").unwrap();
        // Shown, or blocked by the runner's settings; never an error.
        let shown = show(
            "com.n8watkins.n8tray.test",
            &toast_xml("N8 Tray test", "A test toast"),
        )
        .unwrap();
        eprintln!("{shown:?}");
    }
}
