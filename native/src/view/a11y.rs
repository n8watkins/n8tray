//! What a screen reader gets from each view: the window's accessibility
//! tree (roles, names, states), read from Slint's element tree, which is the
//! tree Slint hands to UI Automation, VoiceOver and AT-SPI.
//!
//! Tests only. The Windows test of the live UI Automation tree is
//! `uia` below.
#![cfg(test)]

use i_slint_backend_testing::{AccessibleRole, ElementHandle, ElementRoot};
use slint::platform::WindowEvent;
use slint::{ComponentHandle, SharedString};

use super::gallery::{Font, Look, VIEWS, ViewWindow, view_window};
use super::router::Shot;

/// One element a screen reader sees: it has a role other than `none`.
#[derive(Debug, Clone)]
pub struct Node {
    pub role: AccessibleRole,
    pub label: SharedString,
    pub description: SharedString,
    pub enabled: bool,
    pub checkable: bool,
    pub checked: bool,
    pub type_name: SharedString,
    /// Where it is in the window, logical pixels (top, bottom).
    pub top: f32,
    pub bottom: f32,
}

/// Every element of the window with a role, in tree order.
pub fn nodes(w: &ViewWindow) -> Vec<Node> {
    let mut out = Vec::new();
    for e in w.ui.root_element().query_descendants().find_all() {
        let Some(role) = e.accessible_role() else {
            continue;
        };
        if role == AccessibleRole::None {
            continue;
        }
        out.push(node(&e, role));
    }
    out
}

fn node(e: &ElementHandle, role: AccessibleRole) -> Node {
    let pos = e.absolute_position();
    let size = e.size();
    Node {
        role,
        label: e.accessible_label().unwrap_or_default(),
        description: e.accessible_description().unwrap_or_default(),
        enabled: e.accessible_enabled().unwrap_or(true),
        checkable: e.accessible_checkable().unwrap_or(false),
        checked: e.accessible_checked().unwrap_or(false),
        type_name: e.type_name().unwrap_or_default(),
        top: pos.y,
        bottom: pos.y + size.height,
    }
}

/// A view's window drawn once, as the window shows it.
pub fn drawn(view: crate::ui::View, shot: &Shot, look: Look) -> ViewWindow {
    let w = view_window(view, shot, look, Font::Test).unwrap();
    w.draw().unwrap();
    w
}

/// Presses and releases a key in `w`, then draws.
#[allow(dead_code)]
pub fn key(w: &ViewWindow, k: slint::platform::Key) {
    let text: SharedString = k.into();
    w.window
        .dispatch_event(WindowEvent::KeyPressed { text: text.clone() });
    w.window.dispatch_event(WindowEvent::KeyReleased { text });
    w.draw().unwrap();
}

/// Roles that name something the user acts on or reads.
fn needs_name(role: AccessibleRole) -> bool {
    !matches!(role, AccessibleRole::None)
}

/// Every view in every state gives a screen reader a title, names for every
/// control and group, and states for what has one.
#[test]
fn every_view_names_everything_a_screen_reader_reaches() {
    for (name, view, shots) in VIEWS {
        for shot in *shots {
            let what = format!("{name} / {}", shot.state);
            let w = drawn(*view, shot, Look::Light);
            let tree = nodes(&w);
            // The view's title: the window's first element, then the title
            // bar says the same.
            let first = tree.first().unwrap_or_else(|| panic!("{what}: empty tree"));
            assert_eq!(first.role, AccessibleRole::Groupbox, "{what}");
            assert!(!first.label.is_empty(), "{what}: the view has no title");
            let bars: Vec<_> = tree
                .iter()
                .filter(|n| n.role == AccessibleRole::WindowTitleBar)
                .collect();
            assert_eq!(bars.len(), 1, "{what}: one title bar");
            assert_eq!(bars[0].label, first.label, "{what}: the title bar's name");
            for n in &tree {
                // The live region that announces "Copied" is empty until
                // there is something to say.
                let announcer = n.role == AccessibleRole::Text && n.type_name == "Rectangle";
                if needs_name(n.role) && !announcer {
                    assert!(
                        !n.label.trim().is_empty(),
                        "{what}: a {:?} ({}) at {}..{} has no name",
                        n.role,
                        n.type_name,
                        n.top,
                        n.bottom
                    );
                }
                match n.role {
                    AccessibleRole::Switch => {
                        assert!(n.checkable, "{what}: switch {:?} says no state", n.label)
                    }
                    AccessibleRole::Image => {
                        // Decorative pictures are hidden; one that stays
                        // says what it shows.
                        assert!(n.label.len() > 10, "{what}: image {:?}", n.label)
                    }
                    _ => {}
                }
            }
            w.ui.hide().unwrap();
        }
    }
}

/// The controls a screen reader lists (enabled buttons and switches) are the
/// controls Tab stops at, so nothing that acts is out of the keyboard's
/// reach and nothing takes the focus unnamed. A group the arrow keys move
/// within is one Tab stop (Window height). Checked on the views that do not
/// scroll: Slint's element tree holds what is on the screen.
#[test]
fn tab_stops_match_the_controls_a_screen_reader_lists() {
    let mut checked = 0;
    for (name, view, shots) in VIEWS {
        // Five states of each view keep the test short; the keyboard walk
        // of every state is the views' own tests.
        for shot in shots.iter().take(5) {
            let what = format!("{name} / {}", shot.state);
            let w = drawn(*view, shot, Look::Light);
            let tree = nodes(&w);
            w.ui.hide().unwrap();
            let stops = super::gallery::tests::tab_through(*view, shot);
            if stops.bottom > 0.0 {
                continue;
            }
            let listed = tree
                .iter()
                .filter(|n| matches!(n.role, AccessibleRole::Button | AccessibleRole::Switch))
                .filter(|n| n.enabled)
                .count();
            let group = tree
                .iter()
                .filter(|n| n.type_name == "HeightChoice" && n.enabled)
                .count();
            let expected = listed - group.saturating_sub(1);
            assert_eq!(
                stops.in_bars + stops.in_list,
                expected,
                "{what}: Tab stops and listed controls differ"
            );
            checked += 1;
        }
    }
    assert!(checked >= 18, "only {checked} shots checked");
}

/// Prints the tree of every shot: `N8TRAY_A11Y_DUMP=1 cargo test a11y_dump -- --nocapture`.
#[test]
fn a11y_dump() {
    if std::env::var_os("N8TRAY_A11Y_DUMP").is_none() {
        return;
    }
    for (name, view, shots) in VIEWS {
        for shot in *shots {
            let w = drawn(*view, shot, Look::Light);
            println!("== {name} / {}", shot.state);
            for n in nodes(&w) {
                println!(
                    "{:>7.1} {:>7.1} {:?} [{}] {:?} d={:?} en={} ck={}/{}",
                    n.top,
                    n.bottom,
                    n.role,
                    n.type_name,
                    n.label,
                    n.description,
                    n.enabled,
                    n.checkable,
                    n.checked
                );
            }
            w.ui.hide().unwrap();
        }
    }
}

/// The live window's UI Automation tree on Windows: what Narrator reads.
///
/// The shell's real window (the winit backend, off screen and never
/// activated, as `main.rs` creates it) shows each view in turn, and a client
/// thread reads the window's tree through UI Automation, the way a screen
/// reader does. For each view the tree's title is the view's title, and each
/// enabled button or switch of Slint's own tree is in it by name, a control
/// of a kind a user can act on and one the keyboard reaches.
#[cfg(windows)]
#[allow(
    unsafe_code,
    reason = "a test client of UI Automation's COM interfaces; the product's OS calls are in n8tray-platform (D11)"
)]
mod uia {
    use std::sync::mpsc;
    use std::time::{Duration, Instant};

    use i_slint_backend_testing::{AccessibleRole, ElementRoot};
    use slint::ComponentHandle;
    use windows::Win32::System::Com::{
        CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx,
    };
    use windows::Win32::UI::Accessibility::{
        CUIAutomation, IUIAutomation, IUIAutomationElement, UIA_ButtonControlTypeId,
        UIA_CheckBoxControlTypeId, UIA_TogglePatternId,
    };

    use crate::ui::{FlyoutWindow, Nav};
    use crate::view::gallery::{VIEWS, fixture};
    use crate::view::router::{self, Router};
    use crate::view::theme;

    /// What the client thread found for one view.
    struct Found {
        view: &'static str,
        title: String,
        /// The view's title as the shell says it.
        shown: String,
        /// Names of the controls a user acts on, in the UI Automation tree.
        controls: Vec<(String, bool)>,
        /// Every name in the tree, of any kind of element.
        all: Vec<String>,
        /// What Slint's own tree lists as enabled buttons and switches.
        expected: Vec<String>,
    }

    fn hwnd(window: &slint::Window) -> Option<isize> {
        use slint::winit_030::WinitWindowAccessor;
        use slint::winit_030::winit::raw_window_handle::{HasWindowHandle, RawWindowHandle};
        window
            .with_winit_window(|w| match w.window_handle().ok()?.as_raw() {
                RawWindowHandle::Win32(h) => Some(h.hwnd.get()),
                _ => None,
            })
            .flatten()
    }

    /// Every element under `el` that is a button or a check box (what a
    /// switch is), with its name and whether the keyboard can focus it.
    fn controls(
        uia: &IUIAutomation,
        el: &IUIAutomationElement,
        depth: usize,
        out: &mut Vec<(String, bool)>,
        all: &mut Vec<String>,
    ) {
        let Ok(walker) = (unsafe { uia.RawViewWalker() }) else {
            return;
        };
        let mut child = unsafe { walker.GetFirstChildElement(el) }.ok();
        while let Some(c) = child {
            let kind = unsafe { c.CurrentControlType() }.unwrap_or_default();
            if let Ok(n) = unsafe { c.CurrentName() } {
                all.push(n.to_string());
            }
            if kind == UIA_ButtonControlTypeId || kind == UIA_CheckBoxControlTypeId {
                let name = unsafe { c.CurrentName() }
                    .map(|n| n.to_string())
                    .unwrap_or_default();
                // Reached: the keyboard can focus it, or it is a switch that
                // says whether it is on (Slint 1.19 gives a switch no Focus
                // action, so UI Automation calls it not focusable, and Tab
                // reaches it all the same: `tab_stops_match_...`).
                let focusable = unsafe { c.CurrentIsKeyboardFocusable() }
                    .map(|b| b.as_bool())
                    .unwrap_or(false);
                let toggles = unsafe { c.GetCurrentPattern(UIA_TogglePatternId) }.is_ok();
                let focusable = focusable || toggles;
                out.push((name, focusable));
            }
            if depth < 40 {
                controls(uia, &c, depth + 1, out, all);
            }
            child = unsafe { walker.GetNextSiblingElement(&c) }.ok();
        }
    }

    /// Slint's own tree for the window, read on the UI thread.
    fn listed(ui: &FlyoutWindow) -> Vec<String> {
        ui.root_element()
            .query_descendants()
            .find_all()
            .into_iter()
            .filter(|e| {
                matches!(
                    e.accessible_role(),
                    Some(AccessibleRole::Button | AccessibleRole::Switch)
                )
            })
            .filter(|e| e.accessible_enabled().unwrap_or(true))
            .filter_map(|e| e.accessible_label())
            .map(|l| l.to_string())
            .collect()
    }

    #[test]
    fn the_live_ui_automation_tree_names_every_control() {
        slint::BackendSelector::new()
            .backend_name("winit".into())
            .renderer_name("software".into())
            .with_winit_window_attributes_hook(|attributes| {
                use slint::winit_030::winit::dpi::PhysicalPosition;
                use slint::winit_030::winit::platform::windows::WindowAttributesExtWindows;
                attributes
                    .with_active(false)
                    .with_resizable(false)
                    .with_decorations(false)
                    .with_skip_taskbar(true)
                    .with_position(PhysicalPosition::new(-32000, -32000))
            })
            .select()
            .unwrap();
        let ui = FlyoutWindow::new().unwrap();
        router::wire(&ui);
        ui.show().unwrap();
        // The native window exists once the event loop runs.
        let (hwnd_tx, hwnd_rx) = mpsc::channel::<isize>();
        let (found_tx, found_rx) = mpsc::channel::<Found>();
        let (ask_tx, ask_rx) = mpsc::channel::<(Option<usize>, mpsc::Sender<Vec<String>>)>();
        // The client: asks the UI thread to show a view, then reads the tree.
        let client = std::thread::spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                let handle = hwnd_rx
                    .recv_timeout(Duration::from_secs(20))
                    .expect("a native window");
                unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok().unwrap() };
                let uia: IUIAutomation =
                    unsafe { CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER) }
                        .unwrap();
                for (i, (name, _, _)) in VIEWS.iter().enumerate() {
                    let ask = |which: Option<usize>| {
                        let (reply_tx, reply_rx) = mpsc::channel();
                        ask_tx.send((which, reply_tx)).unwrap();
                        reply_rx.recv_timeout(Duration::from_secs(20)).unwrap()
                    };
                    // Show the view, let it lay out, then ask what Slint lists:
                    // its title first, then its enabled buttons and switches.
                    ask(Some(i));
                    std::thread::sleep(Duration::from_millis(300));
                    let expected = ask(None);
                    // The tree follows the view a moment later: read it until
                    // it has every control Slint lists.
                    let start = Instant::now();
                    let (title, controls_found, all) = loop {
                        let root = unsafe {
                            uia.ElementFromHandle(windows::Win32::Foundation::HWND(
                                handle as *mut _,
                            ))
                        }
                        .unwrap();
                        let mut found = Vec::new();
                        let mut all = Vec::new();
                        controls(&uia, &root, 0, &mut found, &mut all);
                        let title = unsafe { root.CurrentName() }
                            .map(|n| n.to_string())
                            .unwrap_or_default();
                        let ready = expected[1..]
                            .iter()
                            .all(|w| found.iter().any(|(n, focus)| n == w && *focus));
                        if ready || start.elapsed() > Duration::from_secs(10) {
                            break (title, found, all);
                        }
                        std::thread::sleep(Duration::from_millis(100));
                    };
                    found_tx
                        .send(Found {
                            view: name,
                            title,
                            shown: expected[0].clone(),
                            controls: controls_found,
                            all,
                            expected: expected[1..].to_vec(),
                        })
                        .unwrap();
                }
            }));
            // The loop ends whatever happened here.
            slint::invoke_from_event_loop(|| {
                slint::quit_event_loop().ok();
            })
            .ok();
            if let Err(e) = result {
                std::panic::resume_unwind(e);
            }
        });
        // The UI thread: shows the view asked for and says what Slint lists.
        let weak = ui.as_weak();
        let timer = slint::Timer::default();
        let mut sent = false;
        timer.start(
            slint::TimerMode::Repeated,
            Duration::from_millis(20),
            move || {
                let ui = weak.unwrap();
                if !sent && let Some(handle) = hwnd(ui.window()) {
                    hwnd_tx.send(handle).ok();
                    sent = true;
                }
                let Ok((which, reply)) = ask_rx.try_recv() else {
                    return;
                };
                let Some(i) = which else {
                    let mut said = vec![ui.global::<Nav>().get_title().to_string()];
                    said.extend(listed(&ui));
                    reply.send(said).ok();
                    return;
                };
                let (_, view, shots) = VIEWS[i];
                let shot = &shots[0];
                let mut snapshot = fixture(shot.fixture).unwrap();
                snapshot.settings.compact = shot.compact;
                let mut router = Router::default();
                router.open_at(view, shot.app);
                // No stage: some need the pictures' headless platform.
                let warnings = Vec::new();
                router.warnings = Some(warnings);
                theme::apply_settings(&ui.global::<crate::ui::Theme>(), &snapshot.settings);
                // Tall enough for the whole view: Slint's tree holds what is in
                // the window, not what is scrolled out of it.
                ui.window().set_size(slint::LogicalSize::new(380.0, 3000.0));
                router.fill(&ui, &snapshot);
                crate::window::arrived(&ui);
                reply.send(Vec::new()).ok();
            },
        );
        slint::run_event_loop().unwrap();
        client.join().unwrap();
        let mut seen = 0;
        let mut problems = Vec::new();
        while let Ok(found) = found_rx.try_recv() {
            seen += 1;
            let names: Vec<&str> = found.controls.iter().map(|(n, _)| n.as_str()).collect();
            if found.title.is_empty() {
                problems.push(format!("{}: the window has no name", found.view));
            }
            if found.controls.iter().any(|(n, _)| n.trim().is_empty()) {
                problems.push(format!("{}: an unnamed control", found.view));
            }
            if !found.all.contains(&found.shown) {
                problems.push(format!(
                    "{}: the view's title {:?} is not in the tree {:?}",
                    found.view, found.shown, found.all
                ));
            }
            for want in &found.expected {
                if !found.controls.iter().any(|(n, focus)| n == want && *focus) {
                    problems.push(format!(
                        "{}: {want:?} is not a keyboard-reachable control of the tree {names:?}",
                        found.view
                    ));
                }
            }
        }
        assert!(problems.is_empty(), "{}", problems.join("\n"));
        assert_eq!(seen, VIEWS.len(), "every view was read");
    }
}
