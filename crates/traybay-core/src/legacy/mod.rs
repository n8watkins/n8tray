//! The contract 2 bridge (docs/NATIVE-SWITCH.md, "The contract 2 bridge";
//! R1 only, ended by R2): so that no app breaks between the rename and its
//! own contract 3 release, Traybay also hosts contract 2 apps exactly as
//! N8 Tray did.
//!
//! - It reads manifests from the old modules folder (`%LOCALAPPDATA%\N8Tray\modules`)
//!   as well as Traybay's; when one id has both, the contract 3 manifest wins
//!   and the old one is ignored, with a log line ([`merge`]).
//! - For a contract 2 app it reads the token and status file from the old
//!   runtime folder, sends control requests to `/n8/v2/...` ([`PROTOCOL`]),
//!   and keeps writing the old lease `N8Tray\run\host.json` (`"contract": 2`,
//!   `"host": "n8tray"`) listing only contract 2 apps, next to the new lease
//!   listing contract 3 apps ([`Bridge`]).
//! - It opens Job Objects by their old names (`Local\N8Tray.App.<id>`) for
//!   apps that kept running across the update ([`open_container`]); an app
//!   started again gets a job under the new name.
//! - It holds the old `host.lock` as well as the new one, so an old copy
//!   started later finds "another N8 Tray is running" and exits.
//! - An app's panel says "Uses the old contract: update this app" while it
//!   is on contract 2 ([`OLD_CONTRACT_NOTE`]).
//!
//! A contract 2 manifest is contract 3 with the names changed (D48), so it
//! is read by changing the names back ([`translate`]) and checking the result
//! against contract 3's schema and rules: the bridge needs no copy of the
//! contract 2 crate.
//!
//! Everything of the bridge is in this module, with one call site per
//! concern in the host, so ending it is deleting this folder and those calls.

use std::path::{Path, PathBuf};

use chrono::{DateTime, Utc};
use serde_json::Value;
use traybay_platform::container::Container;

use crate::discovery::{self, Contract, Discovered, Discovery, Problem, ProblemKind};
use crate::lease::{HostLock, LeaseWriter};
use crate::status_io::Protocol;

/// Contract 2's control plane and status documents.
pub const PROTOCOL: Protocol = Protocol {
    contract: 2,
    prefix: "/n8/v2",
};

/// The name contract 2's lease gives its host.
pub const HOST: &str = "n8tray";

/// The prefix of the Job Objects a contract 2 host made (`Local\N8Tray.App.<id>`).
pub const JOB_PREFIX: &str = "N8Tray";

/// The line an app's panel shows while it is on contract 2.
pub const OLD_CONTRACT_NOTE: &str = "Uses the old contract: update this app";

/// The folder N8 Tray kept its files in, under `%LOCALAPPDATA%`.
pub const OLD_FOLDER: &str = "N8Tray";

/// Points the bridge at an old N8 Tray home other than the user's, for tests
/// (with `TRAYBAY_HOME`): its `modules` and `run` folders.
pub const BRIDGE_HOME_ENV: &str = "TRAYBAY_BRIDGE_HOME";

/// The old folders the bridge reads: contract 2's modules and runtime folders.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OldFolders {
    /// The old N8 Tray folder; the bridge does nothing while it is missing.
    pub base: PathBuf,
    pub modules: PathBuf,
    pub run: PathBuf,
}

impl OldFolders {
    /// The modules and runtime folders under one old N8 Tray folder.
    pub fn under(base: &Path) -> OldFolders {
        OldFolders {
            base: base.to_path_buf(),
            modules: base.join("modules"),
            run: base.join("run"),
        }
    }

    /// The user's old folder, `%LOCALAPPDATA%\N8Tray` (contract 2 had no
    /// install outside Windows that Traybay replaces, D46).
    pub fn for_user() -> Option<OldFolders> {
        if !cfg!(windows) {
            return None;
        }
        std::env::var_os("LOCALAPPDATA")
            .filter(|v| !v.is_empty())
            .map(|d| OldFolders::under(&PathBuf::from(d).join(OLD_FOLDER)))
    }

    /// The bridge's folders for these folders: `TRAYBAY_BRIDGE_HOME` when set,
    /// else the user's when Traybay's folders are the user's own.
    pub fn from_env(isolated: bool) -> Option<OldFolders> {
        match std::env::var_os(BRIDGE_HOME_ENV).filter(|v| !v.is_empty()) {
            Some(home) => Some(OldFolders::under(Path::new(&home))),
            None if !isolated => OldFolders::for_user(),
            None => None,
        }
    }

    /// Whether there is anything to bridge: the old folder exists.
    pub fn exists(&self) -> bool {
        self.base.is_dir()
    }
}

/// Changes a contract 2 manifest's names to contract 3's (D48): `contract`,
/// the placeholders, and the status URL's path. `$schema` goes, since it
/// names contract 2's schema. Everything else is the same in both.
pub fn translate(mut value: Value) -> Value {
    fn strings(value: &mut Value) {
        match value {
            Value::String(text) => {
                if text.contains("%N8TRAY_") {
                    *text = text
                        .replace("%N8TRAY_APPS%", "%TRAYBAY_APPS%")
                        .replace("%N8TRAY_TOOLS%", "%TRAYBAY_TOOLS%");
                }
            }
            Value::Array(items) => items.iter_mut().for_each(strings),
            Value::Object(map) => map.values_mut().for_each(strings),
            _ => {}
        }
    }
    strings(&mut value);
    if let Some(map) = value.as_object_mut() {
        map.remove("$schema");
        map.insert("contract".into(), Value::from(traybay_contract::CONTRACT));
        if let Some(Value::String(url)) = map.get_mut("status").and_then(|s| s.get_mut("url"))
            && let Some(new) = url
                .strip_suffix("/n8/v2/status")
                .map(|origin| format!("{origin}/traybay/v3/status"))
        {
            *url = new;
        }
    }
    value
}

/// A manifest in the old modules folder: contract 2, hosted through the
/// bridge. Its panel says it uses the old contract.
pub fn read_manifest(file: &Path) -> Result<Discovered, Problem> {
    let value = discovery::read_value(file)?;
    let contract = value.get("contract").and_then(Value::as_u64);
    if contract != Some(u64::from(PROTOCOL.contract)) {
        return Err(Problem {
            file: file.to_path_buf(),
            id: discovery::id_of(&value),
            kind: ProblemKind::Invalid,
            message: match contract {
                Some(3) => {
                    "A contract 3 manifest in the old modules folder: it belongs in Traybay's"
                        .into()
                }
                Some(major) => format!(
                    "A contract {major} manifest in the old modules folder, which Traybay does not read"
                ),
                None => "Not a contract 2 manifest (no contract)".into(),
            },
        });
    }
    let mut found = discovery::from_value(file, translate(value), Contract::Bridged)?;
    found.notes.insert(0, OLD_CONTRACT_NOTE.into());
    Ok(found)
}

/// Reads the old modules folder.
pub fn discover(old: &OldFolders) -> Discovery {
    discovery::discover_with(&old.modules, read_manifest)
}

/// The apps of both folders: when an id is in both, the contract 3 manifest
/// wins and the old one is ignored. Returns the ids whose old manifest was
/// ignored, for the log.
pub fn merge(current: &mut Discovery, bridged: Discovery) -> Vec<(String, PathBuf)> {
    let mut ignored = Vec::new();
    for (id, found) in bridged.apps {
        match current.apps.entry(id) {
            std::collections::btree_map::Entry::Occupied(entry) => {
                ignored.push((entry.key().clone(), found.file));
            }
            std::collections::btree_map::Entry::Vacant(entry) => {
                entry.insert(found);
            }
        }
    }
    current.problems.extend(bridged.problems);
    ignored
}

/// What the bridge holds while it runs: the old host lock, and the old lease.
pub struct Bridge {
    pub old: OldFolders,
    lease: LeaseWriter,
    lock: Option<HostLock>,
}

impl Bridge {
    pub fn new(old: OldFolders, pid: u32, started_at: DateTime<Utc>) -> Bridge {
        Bridge {
            lease: LeaseWriter::with_names(
                &old.run,
                pid,
                started_at,
                PROTOCOL.contract,
                HOST,
                crate::VERSION,
            ),
            old,
            lock: None,
        }
    }

    /// Takes the old host lock if it is free. Only while it is held does the
    /// bridge read the old folder and host its apps: an old copy that holds
    /// it hosts them itself. Returns whether it is held. Never creates the
    /// old folder.
    pub fn try_lock(&mut self) -> std::io::Result<bool> {
        if self.lock.is_some() {
            return Ok(true);
        }
        if !self.old.exists() {
            return Ok(false);
        }
        self.lock = HostLock::acquire(&self.old.run)?;
        Ok(self.lock.is_some())
    }

    pub fn active(&self) -> bool {
        self.lock.is_some()
    }

    /// Writes the old lease, listing only contract 2 apps (when due).
    pub fn tick(&mut self, now: DateTime<Utc>, hosting: &[String]) -> std::io::Result<bool> {
        if !self.active() {
            return Ok(false);
        }
        self.lease.tick(now, hosting)
    }

    pub fn lease_path(&self) -> &Path {
        self.lease.path()
    }

    /// What the log says while an old copy holds the old lock.
    pub fn held_message(&self) -> String {
        format!(
            "An earlier N8 Tray holds {}; its contract 2 apps are not hosted here until it exits",
            self.old.run.join("host.lock").display()
        )
    }
}

/// The variables an app on contract 2 gets when Traybay's folders are not
/// the user's own (tests): contract 2's names for the old folders.
pub fn spawn_env(old: &OldFolders) -> Vec<(String, String)> {
    vec![
        ("N8TRAY_RUN_DIR".into(), old.run.display().to_string()),
        (
            "N8TRAY_MODULES_DIR".into(),
            old.modules.display().to_string(),
        ),
    ]
}

/// The Job Object a contract 2 host made for an app that kept running
/// across the update, by its old name.
pub fn open_container(app_id: &str) -> Option<Container> {
    Container::open_in(JOB_PREFIX, app_id)
}

#[cfg(test)]
mod tests;
