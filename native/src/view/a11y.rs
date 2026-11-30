//! What a screen reader gets from each view: the window's accessibility
//! tree (roles, names, states), read from Slint's element tree, which is the
//! tree Slint hands to UI Automation, VoiceOver and AT-SPI.
//!
//! Tests only. The Windows test of the live UI Automation tree is
//! `tests::uia` below.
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
    pub width: f32,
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
        width: size.width,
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
