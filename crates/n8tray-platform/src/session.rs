//! The end of the user's session (sign-out, restart, shut down).

/// Calls `on_end` when Windows ends the session, just before it ends this
/// process, so the app can record that it was ended on purpose. Returns
/// whether the watch runs (one per process; `false` elsewhere). `on_end`
/// runs on a thread of its own and must be quick.
pub fn watch_end(on_end: impl Fn() + Send + Sync + 'static) -> bool {
    #[cfg(windows)]
    {
        crate::win::session::watch_end(Box::new(on_end))
    }
    #[cfg(not(windows))]
    {
        let _ = on_end;
        false
    }
}
