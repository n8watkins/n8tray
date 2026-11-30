//! A desktop notification (a toast), sent as one AppUserModelID.
//!
//! Windows only for now (the native shell); elsewhere [`show`] says it is
//! not supported. The caller decides whether the user wants notifications.

/// What Windows did with a toast it was handed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Shown {
    /// Handed to the notification center.
    Shown,
    /// Windows or the user turned this sender's notifications off (the
    /// reason is the notifier's setting); nothing was shown.
    Blocked(String),
}

/// The toast's XML: a title and one line of text, both escaped.
pub fn toast_xml(title: &str, body: &str) -> String {
    format!(
        "<toast><visual><binding template=\"ToastGeneric\"><text>{}</text><text>{}</text></binding></visual></toast>",
        escape(title),
        escape(body)
    )
}

fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            // XML 1.0 refuses most control characters, even escaped.
            c if c.is_control() && !matches!(c, '\t' | '\n' | '\r') => {}
            c => out.push(c),
        }
    }
    out
}

/// Shows a toast from the sender `aumid`, or says why not. Blocks while
/// Windows takes it, so call it from a worker thread.
pub fn show(aumid: &str, title: &str, body: &str) -> Result<Shown, String> {
    #[cfg(windows)]
    {
        crate::win::toast::show(aumid, &toast_xml(title, body))
    }
    #[cfg(not(windows))]
    {
        let _ = (aumid, title, body);
        Err("toasts are not supported on this system yet".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_xml_escapes_what_an_app_name_can_hold() {
        let xml = toast_xml("N8 Tray: <Problem>", "A & B \"stopped\" it's\u{7} down");
        assert_eq!(
            xml,
            "<toast><visual><binding template=\"ToastGeneric\"><text>N8 Tray: &lt;Problem&gt;</text><text>A &amp; B &quot;stopped&quot; it&apos;s down</text></binding></visual></toast>"
        );
    }
}
