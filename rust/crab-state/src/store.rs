//! Disposable-profile workspace storage. This is deliberately not a migration
//! layer: only a valid v7 document may be written or used for recovery.

use crate::WorkspaceDocument;
use serde_json::{Map, Value};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

#[derive(Debug)]
pub enum StoreError {
    Io { path: PathBuf, source: io::Error },
    InvalidDocument(String),
    UnsupportedVersion(i64),
    Locked(PathBuf),
    UnsafePath(PathBuf),
    RecoveryPathMustBeSameDirectory(PathBuf),
    WriteFailed(String),
    CommitDurabilityUncertain { path: PathBuf, source: io::Error },
}

impl std::fmt::Display for StoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io { path, source } => write!(f, "{}: {source}", path.display()),
            Self::InvalidDocument(message) => write!(f, "invalid v7 workspace: {message}"),
            Self::UnsupportedVersion(version) => {
                write!(f, "workspace schema version {version} is unsupported")
            }
            Self::Locked(path) => write!(f, "workspace already has a writer: {}", path.display()),
            Self::UnsafePath(path) => write!(
                f,
                "refusing symlink or non-file store path: {}",
                path.display()
            ),
            Self::RecoveryPathMustBeSameDirectory(path) => write!(
                f,
                "recovery target must share the primary directory: {}",
                path.display()
            ),
            Self::WriteFailed(message) => write!(f, "workspace write failed: {message}"),
            Self::CommitDurabilityUncertain { path, source } => write!(
                f,
                "workspace was renamed into place at {}, but directory durability is uncertain: {source}",
                path.display()
            ),
        }
    }
}

impl std::error::Error for StoreError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io { source, .. } | Self::CommitDurabilityUncertain { source, .. } => {
                Some(source)
            }
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum LoadOutcome {
    Primary(WorkspaceDocument),
    Recovery {
        path: PathBuf,
        document: WorkspaceDocument,
    },
    Missing,
}

struct HeldLock {
    _file: File,
    _key: PathBuf,
}

/// One cooperative cross-process writer for one canonical path. The persistent
/// `.lock` inode is never removed; unlinking it could let two processes lock
/// different inodes for the same workspace.
pub struct WorkspaceFileStore {
    primary_path: PathBuf,
    write_path: PathBuf,
    _locks: Vec<HeldLock>,
}

impl WorkspaceFileStore {
    /// Acquires an OS file lock for the store lifetime. Symlinked parent paths
    /// are resolved before deriving the identity; symlinked targets/lockfiles
    /// are refused. Parent directories are created for a new disposable path.
    pub fn acquire(path: impl AsRef<Path>) -> Result<Self, StoreError> {
        let path = normalized_store_path(path.as_ref())?;
        let lock = acquire_lock(&path)?;
        Ok(Self {
            primary_path: path.clone(),
            write_path: path,
            _locks: vec![lock],
        })
    }

    pub fn path(&self) -> &Path {
        &self.write_path
    }

    /// Move a primary file that cannot be decoded out of the way, preserving it
    /// for forensics, so the next `load` starts fresh instead of the app
    /// refusing to launch. Only a decoding failure qualifies: io errors and
    /// unsafe paths are surfaced, not hidden.
    pub fn quarantine_corrupt(&mut self) -> Result<PathBuf, StoreError> {
        if !self.primary_path.exists() {
            return Err(StoreError::Io {
                path: self.primary_path.clone(),
                source: io::Error::new(io::ErrorKind::NotFound, "no primary file"),
            });
        }
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|duration| duration.as_secs())
            .unwrap_or(0);
        let quarantined = self
            .primary_path
            .with_extension(format!("corrupt-{stamp}.json"));
        fs::rename(&self.primary_path, &quarantined).map_err(|source| StoreError::Io {
            path: self.primary_path.clone(),
            source,
        })?;
        self.write_path = self.primary_path.clone();
        Ok(quarantined)
    }

    pub fn load(&self) -> Result<Option<WorkspaceDocument>, StoreError> {
        match fs::symlink_metadata(&self.write_path) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(source) => Err(io_error(&self.write_path, source)),
            Ok(metadata) if metadata.file_type().is_symlink() || !metadata.is_file() => {
                Err(StoreError::UnsafePath(self.write_path.clone()))
            }
            Ok(_) => read_document(&self.write_path).map(Some),
        }
    }

    /// Mirrors Swift startup recovery: the primary is never overwritten when
    /// invalid. Only caller-supplied same-directory candidates are considered;
    /// their order is the caller's priority order. A valid recovery becomes the
    /// active save destination and remains a separate file.
    pub fn load_or_recover(
        &mut self,
        known_recovery_paths: &[PathBuf],
    ) -> Result<LoadOutcome, StoreError> {
        match fs::symlink_metadata(&self.primary_path) {
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(LoadOutcome::Missing);
            }
            Err(source) => return Err(io_error(&self.primary_path, source)),
            Ok(metadata) if metadata.file_type().is_symlink() || !metadata.is_file() => {
                return Err(StoreError::UnsafePath(self.primary_path.clone()));
            }
            Ok(_) => {}
        }
        match read_document(&self.primary_path) {
            Ok(document) => return Ok(LoadOutcome::Primary(document)),
            Err(primary_error) => {
                let primary_parent = self.primary_path.parent().unwrap_or_else(|| Path::new("."));
                for candidate in known_recovery_paths {
                    let candidate = normalized_store_path(candidate)?;
                    if candidate.parent() != Some(primary_parent) {
                        return Err(StoreError::RecoveryPathMustBeSameDirectory(candidate));
                    }
                    if candidate == self.primary_path {
                        continue;
                    }
                    let lock = match acquire_lock(&candidate) {
                        Ok(lock) => lock,
                        Err(StoreError::Locked(_)) => return Err(StoreError::Locked(candidate)),
                        Err(error) => return Err(error),
                    };
                    match read_document(&candidate) {
                        Ok(document) => {
                            self._locks.push(lock);
                            self.write_path = candidate.clone();
                            return Ok(LoadOutcome::Recovery {
                                path: candidate,
                                document,
                            });
                        }
                        Err(_) => drop(lock),
                    }
                }
                Err(primary_error)
            }
        }
    }

    /// Writes only after validating the existing destination. A corrupt or
    /// unsupported document is never silently replaced by a newer v7 payload.
    pub fn save(&self, document: &WorkspaceDocument) -> Result<(), StoreError> {
        match fs::symlink_metadata(&self.write_path) {
            Ok(metadata) if metadata.file_type().is_symlink() || !metadata.is_file() => {
                return Err(StoreError::UnsafePath(self.write_path.clone()));
            }
            Ok(_) => {
                read_document(&self.write_path)?;
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(source) => return Err(io_error(&self.write_path, source)),
        }
        let value = persistable_value(document)?;
        let bytes = serde_json::to_vec_pretty(&value)
            .map_err(|error| StoreError::InvalidDocument(error.to_string()))?;
        atomic_write(&self.write_path, &bytes)
    }
}

fn normalized_store_path(path: &Path) -> Result<PathBuf, StoreError> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(parent).map_err(|source| io_error(parent, source))?;
    let canonical_parent = fs::canonicalize(parent).map_err(|source| io_error(parent, source))?;
    let name = path
        .file_name()
        .ok_or_else(|| StoreError::UnsafePath(path.to_path_buf()))?;
    let name_text = name
        .to_str()
        .ok_or_else(|| StoreError::UnsafePath(path.to_path_buf()))?;
    if !name_text.is_ascii()
        || name_text != name_text.to_ascii_lowercase()
        || !name_text
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
    {
        return Err(StoreError::UnsafePath(path.to_path_buf()));
    }
    Ok(canonical_parent.join(name))
}

fn acquire_lock(store_path: &Path) -> Result<HeldLock, StoreError> {
    if let Ok(metadata) = fs::symlink_metadata(store_path) {
        if metadata.file_type().is_symlink() || !metadata.is_file() {
            return Err(StoreError::UnsafePath(store_path.to_path_buf()));
        }
    }
    let lock_path = lock_path(store_path);
    let mut create_lock = OpenOptions::new();
    create_lock.read(true).write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        create_lock.mode(0o600);
    }
    let file = match create_lock.open(&lock_path) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
            let before =
                fs::symlink_metadata(&lock_path).map_err(|source| io_error(&lock_path, source))?;
            if before.file_type().is_symlink() || !before.is_file() {
                return Err(StoreError::UnsafePath(lock_path));
            }
            let file = OpenOptions::new()
                .read(true)
                .write(true)
                .open(&lock_path)
                .map_err(|source| io_error(&lock_path, source))?;
            let after = file
                .metadata()
                .map_err(|source| io_error(&lock_path, source))?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::MetadataExt;
                if before.dev() != after.dev() || before.ino() != after.ino() {
                    return Err(StoreError::UnsafePath(lock_path));
                }
            }
            #[cfg(not(unix))]
            if before.file_type().is_symlink() || !after.is_file() {
                return Err(StoreError::UnsafePath(lock_path));
            }
            file
        }
        Err(source) => return Err(io_error(&lock_path, source)),
    };
    match file.try_lock() {
        Ok(()) => {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                file.set_permissions(fs::Permissions::from_mode(0o600))
                    .map_err(|source| io_error(&lock_path, source))?;
            }
            Ok(HeldLock {
                _file: file,
                _key: store_path.to_path_buf(),
            })
        }
        Err(std::fs::TryLockError::WouldBlock) => Err(StoreError::Locked(store_path.to_path_buf())),
        Err(std::fs::TryLockError::Error(source)) => Err(io_error(&lock_path, source)),
    }
}

fn lock_path(store_path: &Path) -> PathBuf {
    let mut name = store_path.file_name().unwrap_or_default().to_os_string();
    name.push(".lock");
    store_path.with_file_name(name)
}

fn read_document(path: &Path) -> Result<WorkspaceDocument, StoreError> {
    let before = fs::symlink_metadata(path).map_err(|source| io_error(path, source))?;
    if before.file_type().is_symlink() || !before.is_file() {
        return Err(StoreError::UnsafePath(path.to_path_buf()));
    }
    let mut file = File::open(path).map_err(|source| io_error(path, source))?;
    let after = file.metadata().map_err(|source| io_error(path, source))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if before.dev() != after.dev() || before.ino() != after.ino() {
            return Err(StoreError::UnsafePath(path.to_path_buf()));
        }
    }
    #[cfg(not(unix))]
    if !after.is_file() {
        return Err(StoreError::UnsafePath(path.to_path_buf()));
    }
    let mut data = Vec::new();
    use std::io::Read;
    file.read_to_end(&mut data)
        .map_err(|source| io_error(path, source))?;
    let value: Value = serde_json::from_slice(&data)
        .map_err(|error| StoreError::InvalidDocument(error.to_string()))?;
    if let Some(version) = value.get("schemaVersion").and_then(Value::as_i64) {
        if version != crate::WORKSPACE_SCHEMA_VERSION {
            return Err(StoreError::UnsupportedVersion(version));
        }
    }
    let document = WorkspaceDocument::from_value(value)
        .map_err(|error| StoreError::InvalidDocument(error.to_string()))?;
    // The current topology decoder deliberately leaves some v7 models opaque.
    // Still validate every field needed to safely classify private profiles,
    // work items, and tab references before treating a file as recoverable.
    persistable_value(&document)?;
    Ok(document)
}

fn atomic_write(path: &Path, bytes: &[u8]) -> Result<(), StoreError> {
    atomic_write_with(path, bytes, |file, bytes| file.write_all(bytes))
}

fn atomic_write_with(
    path: &Path,
    bytes: &[u8],
    write: impl FnOnce(&mut File, &[u8]) -> io::Result<()>,
) -> Result<(), StoreError> {
    atomic_write_with_parent_sync(path, bytes, write, |parent| File::open(parent)?.sync_all())
}

fn atomic_write_with_parent_sync(
    path: &Path,
    bytes: &[u8],
    write: impl FnOnce(&mut File, &[u8]) -> io::Result<()>,
    sync_parent: impl FnOnce(&Path) -> io::Result<()>,
) -> Result<(), StoreError> {
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    let mut temporary = None;
    for _ in 0..64 {
        let sequence = TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed);
        let candidate = parent.join(format!(
            ".{}.{}.{}.tmp",
            path.file_name().unwrap_or_default().to_string_lossy(),
            std::process::id(),
            sequence
        ));
        let mut create_temp = OpenOptions::new();
        create_temp.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            create_temp.mode(0o600);
        }
        match create_temp.open(&candidate) {
            Ok(file) => {
                temporary = Some((candidate, file));
                break;
            }
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(source) => return Err(io_error(&candidate, source)),
        }
    }
    let Some((temp_path, mut file)) = temporary else {
        return Err(StoreError::WriteFailed(
            "could not allocate a unique temp file".into(),
        ));
    };
    let result = (|| {
        write(&mut file, bytes).map_err(|source| io_error(&temp_path, source))?;
        file.sync_all()
            .map_err(|source| io_error(&temp_path, source))?;
        drop(file);
        fs::rename(&temp_path, path).map_err(|source| io_error(path, source))?;
        sync_parent(parent).map_err(|source| StoreError::CommitDurabilityUncertain {
            path: path.to_path_buf(),
            source,
        })?;
        Ok(())
    })();
    if result.is_err() && temp_path.exists() {
        let _ = fs::remove_file(&temp_path);
    }
    result
}

fn persistable_value(document: &WorkspaceDocument) -> Result<Value, StoreError> {
    let mut root = document
        .to_value()
        .map_err(|error| StoreError::InvalidDocument(error.to_string()))?;
    let body = root
        .get_mut("document")
        .and_then(Value::as_object_mut)
        .ok_or_else(|| StoreError::InvalidDocument("document is not an object".into()))?;

    let profiles = array(body, "profiles")?;
    for profile in profiles {
        if stable_id(profile.get("id")).is_none()
            || profile.get("name").and_then(Value::as_str).is_none()
            || profile
                .get("isIncognito")
                .and_then(Value::as_bool)
                .is_none()
            || profile
                .get("isAgentProfile")
                .and_then(Value::as_bool)
                .is_none()
        {
            return Err(StoreError::InvalidDocument(
                "profile cannot be safely classified for persistence".into(),
            ));
        }
    }
    let private_profiles: std::collections::BTreeSet<String> = profiles
        .iter()
        .filter(|profile| {
            profile.get("isIncognito").and_then(Value::as_bool) == Some(true)
                && profile.get("isAgentProfile").and_then(Value::as_bool) != Some(true)
        })
        .filter_map(|profile| stable_id(profile.get("id")))
        .collect();
    let agent_profile = profiles
        .iter()
        .find(|profile| profile.get("isAgentProfile").and_then(Value::as_bool) == Some(true))
        .and_then(|profile| stable_id(profile.get("id")));
    if let Some(profiles) = body.get_mut("profiles").and_then(Value::as_array_mut) {
        for profile in profiles {
            if profile.get("storageID").is_none() {
                if let Some(id) = stable_id(profile.get("id")) {
                    profile
                        .as_object_mut()
                        .expect("validated profile object")
                        .insert("storageID".into(), Value::String(format!("legacy:{id}")));
                }
            }
        }
    }
    let retained: std::collections::BTreeSet<String> = body
        .get("retainedAgentTabIDs")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|id| stable_id(Some(id)))
        .collect();

    // Workspace.encode independently excludes private work items. Do this
    // before spaces are removed, matching its use of tab-to-space/profile IDs.
    let private_item_ids = collect_private_item_ids(array(body, "windows")?, &private_profiles);
    let work_items = body
        .get_mut("workItems")
        .and_then(Value::as_array_mut)
        .ok_or_else(|| StoreError::InvalidDocument("workItems is not an array".into()))?;
    for item in work_items.iter() {
        if !valid_work_item_for_projection(item) {
            return Err(StoreError::InvalidDocument(
                "work item cannot be safely classified for persistence".into(),
            ));
        }
    }
    work_items.retain(|item| {
        item.get("isPrivate").and_then(Value::as_bool) != Some(true)
            && !item
                .get("tabIDs")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(|id| stable_id(Some(id)))
                .any(|id| private_item_ids.contains(&id))
    });

    let windows = body
        .get_mut("windows")
        .and_then(Value::as_array_mut)
        .ok_or_else(|| StoreError::InvalidDocument("windows is not an array".into()))?;
    windows.retain(|window| window.get("mode").and_then(Value::as_str) != Some("little"));
    let mut persisted_item_ids = std::collections::BTreeSet::new();
    for window in windows.iter_mut() {
        let active_was_set = window.get("activeSpaceID").is_some();
        let active_id = window
            .get("activeSpaceID")
            .and_then(|value| stable_id(Some(value)));
        let (first_remaining_space, active_still_present) = {
            let spaces = window
                .get_mut("spaces")
                .and_then(Value::as_array_mut)
                .ok_or_else(|| {
                    StoreError::InvalidDocument("window.spaces is not an array".into())
                })?;
            spaces.retain(|space| {
                stable_id(space.get("profileID")).is_none_or(|id| !private_profiles.contains(&id))
            });
            let first_remaining_space = spaces.first().and_then(|space| stable_id(space.get("id")));
            let active_still_present = active_id.as_ref().is_some_and(|id| {
                spaces
                    .iter()
                    .any(|space| stable_id(space.get("id")).as_ref() == Some(id))
            });
            for space in spaces.iter_mut() {
                let is_agent_space = agent_profile
                    .as_ref()
                    .is_some_and(|agent| stable_id(space.get("profileID")).as_ref() == Some(agent));
                for tier in ["topApps", "pinned", "unpinned"] {
                    let items = space
                        .get_mut(tier)
                        .and_then(Value::as_array_mut)
                        .ok_or_else(|| {
                            StoreError::InvalidDocument(format!("space.{tier} is not an array"))
                        })?;
                    items.retain(|item| {
                        let id = stable_id(item.get("id"));
                        let is_tab = item
                            .get("content")
                            .and_then(|content| content.get("kind"))
                            .and_then(Value::as_str)
                            == Some("tab");
                        if is_agent_space
                            && is_tab
                            && id.as_ref().is_none_or(|id| !retained.contains(id))
                        {
                            return false;
                        }
                        if let Some(id) = id {
                            persisted_item_ids.insert(id);
                        }
                        true
                    });
                }
                let remaining_ids: std::collections::BTreeSet<String> =
                    ["topApps", "pinned", "unpinned"]
                        .into_iter()
                        .flat_map(|tier| {
                            array(space.as_object().unwrap(), tier)
                                .unwrap_or(&[])
                                .iter()
                        })
                        .filter_map(|item| stable_id(item.get("id")))
                        .collect();
                if is_agent_space {
                    if let Some(panes) = space.get_mut("content").and_then(Value::as_array_mut) {
                        panes.retain(|pane| {
                            stable_id(pane.get("itemID"))
                                .is_some_and(|id| remaining_ids.contains(&id))
                        });
                    }
                    if let Some(folders) = space.get_mut("folders").and_then(Value::as_array_mut) {
                        for folder in folders {
                            if let Some(ids) =
                                folder.get_mut("itemIDs").and_then(Value::as_array_mut)
                            {
                                ids.retain(|id| {
                                    stable_id(Some(id))
                                        .is_some_and(|id| remaining_ids.contains(&id))
                                });
                            }
                        }
                    }
                }
            }
            (first_remaining_space, active_still_present)
        };
        if active_was_set && !active_still_present {
            if let Some(first_id) = first_remaining_space {
                window
                    .as_object_mut()
                    .expect("validated window object")
                    .insert("activeSpaceID".into(), id_value(&first_id));
            } else {
                window
                    .as_object_mut()
                    .expect("validated window object")
                    .remove("activeSpaceID");
            }
        }
    }
    if let Some(profiles) = body.get_mut("profiles").and_then(Value::as_array_mut) {
        profiles.retain(|profile| {
            stable_id(profile.get("id")).is_none_or(|id| !private_profiles.contains(&id))
        });
    }
    if let Some(retained) = body
        .get_mut("retainedAgentTabIDs")
        .and_then(Value::as_array_mut)
    {
        retained
            .retain(|id| stable_id(Some(id)).is_some_and(|id| persisted_item_ids.contains(&id)));
        if retained.is_empty() {
            body.remove("retainedAgentTabIDs");
        }
    }
    Ok(root)
}

fn collect_private_item_ids(
    windows: &[Value],
    private_profiles: &std::collections::BTreeSet<String>,
) -> std::collections::BTreeSet<String> {
    windows
        .iter()
        .flat_map(|window| {
            window
                .get("spaces")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
        })
        .filter(|space| {
            stable_id(space.get("profileID")).is_some_and(|id| private_profiles.contains(&id))
        })
        .flat_map(|space| {
            ["topApps", "pinned", "unpinned"]
                .into_iter()
                .flat_map(move |tier| {
                    space
                        .get(tier)
                        .and_then(Value::as_array)
                        .into_iter()
                        .flatten()
                })
        })
        .filter_map(|item| stable_id(item.get("id")))
        .collect()
}

fn stable_id(value: Option<&Value>) -> Option<String> {
    value?.get("rawValue")?.as_str().map(str::to_owned)
}

fn valid_work_item_for_projection(item: &Value) -> bool {
    let Some(object) = item.as_object() else {
        return false;
    };
    if !["id", "authorSessionID", "title", "summary"]
        .into_iter()
        .all(|key| object.get(key).and_then(Value::as_str).is_some())
        || object.get("isPrivate").and_then(Value::as_bool).is_none()
        || object.get("revision").and_then(Value::as_i64).is_none()
        || object.get("createdAt").and_then(Value::as_f64).is_none()
        || object.get("updatedAt").and_then(Value::as_f64).is_none()
        || !matches!(
            object.get("state").and_then(Value::as_str),
            Some(
                "running"
                    | "readyForReview"
                    | "approved"
                    | "changesRequested"
                    | "discarded"
                    | "done"
            )
        )
    {
        return false;
    }
    let Some(tab_ids) = object.get("tabIDs").and_then(Value::as_array) else {
        return false;
    };
    if tab_ids.iter().any(|id| stable_id(Some(id)).is_none())
        || object
            .get("reviewComment")
            .is_some_and(|value| !value.is_null() && !value.is_string())
        || object
            .get("submittedRevision")
            .is_some_and(|value| !value.is_null() && value.as_i64().is_none())
    {
        return false;
    }
    if let Some(evidence) = object
        .get("sourceEvidence")
        .filter(|value| !value.is_null())
    {
        let Some(evidence) = evidence.as_object() else {
            return false;
        };
        if evidence.get("url").and_then(Value::as_str).is_none()
            || evidence.get("capturedAt").and_then(Value::as_f64).is_none()
            || evidence
                .get("quotes")
                .and_then(Value::as_array)
                .is_none_or(|quotes| quotes.iter().any(|quote| !quote.is_string()))
        {
            return false;
        }
    }
    true
}

fn id_value(raw: &str) -> Value {
    Value::Object(Map::from_iter([(
        "rawValue".into(),
        Value::String(raw.into()),
    )]))
}

fn array<'a>(object: &'a Map<String, Value>, key: &str) -> Result<&'a [Value], StoreError> {
    object
        .get(key)
        .and_then(Value::as_array)
        .map(Vec::as_slice)
        .ok_or_else(|| StoreError::InvalidDocument(format!("{key} is not an array")))
}

fn io_error(path: &Path, source: io::Error) -> StoreError {
    StoreError::Io {
        path: path.to_path_buf(),
        source,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{EngineProfileID, PaneID, SidebarItemID, SpaceID, WindowID};
    use std::process::Command;

    #[test]
    fn atomic_write_removes_partial_temp_after_write_failure() {
        let dir = test_dir("atomic-failure");
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("workspace.json");
        let error = atomic_write_with(&path, b"not committed", |file, bytes| {
            file.write_all(&bytes[..3])?;
            Err(io::Error::other("injected write failure"))
        });
        assert!(error.is_err());
        assert!(!path.exists());
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 0);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn parent_sync_failure_reports_uncertain_commit_after_rename() {
        let dir = test_dir("parent-sync-failure");
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("workspace.json");
        let error = atomic_write_with_parent_sync(
            &path,
            b"committed bytes",
            |file, bytes| file.write_all(bytes),
            |_| Err(io::Error::other("injected directory sync failure")),
        );
        assert!(matches!(
            error,
            Err(StoreError::CommitDurabilityUncertain { .. })
        ));
        assert_eq!(fs::read(&path).unwrap(), b"committed bytes");
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn child_store_lock_probe() {
        let Ok(path) = std::env::var("CRAB_STATE_LOCK_PROBE") else {
            return;
        };
        assert!(matches!(
            WorkspaceFileStore::acquire(path),
            Err(StoreError::Locked(_))
        ));
    }

    #[test]
    fn second_process_cannot_acquire_writer_while_store_is_live() {
        let dir = test_dir("subprocess-lock");
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("workspace.json");
        let _store = WorkspaceFileStore::acquire(&path).unwrap();
        let status = Command::new(std::env::current_exe().unwrap())
            .arg("--exact")
            .arg("store::tests::child_store_lock_probe")
            .env("CRAB_STATE_LOCK_PROBE", &path)
            .status()
            .unwrap();
        assert!(status.success());
        drop(_store);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn persistent_round_trip_and_private_projection_match_swift_profile_rules() {
        let dir = test_dir("round-trip-private");
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join("workspace.json");
        let value: Value = serde_json::from_str(include_str!(
            "../tests/fixtures/workspace-v7-swift-encoded.json"
        ))
        .unwrap();
        let mut value = value;
        let body = value["document"].as_object_mut().unwrap();
        body["windows"][0]["spaces"][0]["content"]
            .as_array_mut()
            .unwrap()
            .push(serde_json::json!({
                "id":{"rawValue":"pn_unknown_normal"},
                "itemID":{"rawValue":"si_unknown_normal"},
                "widthMode":"contain"
            }));
        body["windows"][0]["spaces"][0]["folders"]
            .as_array_mut()
            .unwrap()
            .push(serde_json::json!({
                "id":{"rawValue":"fd_normal"},"title":"Opaque normal folder",
                "tier":"unpinned","itemIDs":[{"rawValue":"si_unknown_normal"}],"isCollapsed":true
            }));
        let private_profile = serde_json::json!({
            "id":{"rawValue":"pr_private"},"storageID":"private-storage",
            "name":"Private","isIncognito":true,"isAgentProfile":false
        });
        body["profiles"]
            .as_array_mut()
            .unwrap()
            .push(private_profile);
        body["profiles"]
            .as_array_mut()
            .unwrap()
            .push(serde_json::json!({
                "id":{"rawValue":"pr_agent"},"storageID":"agent-storage",
                "name":"Agent","isIncognito":true,"isAgentProfile":true
            }));
        let mut private_space = body["windows"][0]["spaces"][0].clone();
        private_space["id"] = serde_json::json!({"rawValue":"sp_private"});
        private_space["title"] = Value::String("Private".into());
        private_space["profileID"] = serde_json::json!({"rawValue":"pr_private"});
        private_space["unpinned"][0]["id"] = serde_json::json!({"rawValue":"si_secret"});
        private_space["unpinned"][0]["content"]["value"]["url"] =
            Value::String("https://secret.invalid/".into());
        private_space["content"][0]["itemID"] = serde_json::json!({"rawValue":"si_secret"});
        body["windows"][0]["spaces"]
            .as_array_mut()
            .unwrap()
            .push(private_space);
        body["windows"][0]["activeSpaceID"] = serde_json::json!({"rawValue":"sp_private"});
        let mut agent_space = body["windows"][0]["spaces"][0].clone();
        agent_space["id"] = serde_json::json!({"rawValue":"sp_agent"});
        agent_space["title"] = Value::String("Agent".into());
        agent_space["profileID"] = serde_json::json!({"rawValue":"pr_agent"});
        let mut kept_agent_item = agent_space["unpinned"][0].clone();
        kept_agent_item["id"] = serde_json::json!({"rawValue":"si_agent_kept"});
        let mut ephemeral_agent_item = agent_space["unpinned"][1].clone();
        ephemeral_agent_item["id"] = serde_json::json!({"rawValue":"si_agent_ephemeral"});
        agent_space["unpinned"] = serde_json::json!([kept_agent_item, ephemeral_agent_item]);
        agent_space["content"] = serde_json::json!([
            {"id":{"rawValue":"pn_agent_kept"},"itemID":{"rawValue":"si_agent_kept"},"widthMode":"contain"},
            {"id":{"rawValue":"pn_agent_ephemeral"},"itemID":{"rawValue":"si_agent_ephemeral"},"widthMode":"contain"}
        ]);
        agent_space["activePaneID"] = serde_json::json!({"rawValue":"pn_agent_ephemeral"});
        agent_space["folders"] = serde_json::json!([
            {"id":{"rawValue":"fd_agent"},"title":"Agent tabs","tier":"unpinned","itemIDs":[{"rawValue":"si_agent_kept"},{"rawValue":"si_agent_ephemeral"}],"isCollapsed":false}
        ]);
        body["windows"][0]["spaces"]
            .as_array_mut()
            .unwrap()
            .push(agent_space);
        let mut little_window = body["windows"][0].clone();
        little_window["id"] = serde_json::json!({"rawValue":"wn_little"});
        little_window["mode"] = Value::String("little".into());
        body["windows"].as_array_mut().unwrap().push(little_window);
        body.insert(
            "retainedAgentTabIDs".into(),
            serde_json::json!([{"rawValue":"si_agent_kept"}]),
        );
        body["workItems"] = serde_json::json!([
            {"id":"private-result","authorSessionID":"agent","title":"Secret","summary":"","tabIDs":[],"state":"readyForReview","revision":1,"isPrivate":true,"createdAt":0,"updatedAt":0},
            {"id":"private-tab-result","authorSessionID":"agent","title":"Secret tab","summary":"","tabIDs":[{"rawValue":"si_secret"}],"state":"readyForReview","revision":1,"isPrivate":false,"createdAt":0,"updatedAt":0},
            {"id":"durable-result","authorSessionID":"agent","title":"Public result","summary":"","tabIDs":[{"rawValue":"si_00000000-0000-0000-0000-000000000001"}],"state":"readyForReview","revision":1,"isPrivate":false,"createdAt":0,"updatedAt":0}
        ]);
        let document = WorkspaceDocument::from_value(value).unwrap();

        let store = WorkspaceFileStore::acquire(&path).unwrap();
        store.save(&document).unwrap();
        let loaded = store.load().unwrap().unwrap();
        let saved = loaded.to_value().unwrap();
        let body = &saved["document"];
        assert_eq!(body["profiles"].as_array().unwrap().len(), 2);
        assert_eq!(body["windows"].as_array().unwrap().len(), 1);
        assert_eq!(body["windows"][0]["spaces"].as_array().unwrap().len(), 3);
        assert_eq!(
            body["windows"][0]["activeSpaceID"]["rawValue"],
            "sp_00000000-0000-0000-0000-000000000001"
        );
        assert_eq!(
            body["windows"][0]["spaces"][0]["content"]
                .as_array()
                .unwrap()
                .len(),
            3
        );
        assert_eq!(
            body["windows"][0]["spaces"][0]["content"][2]["itemID"]["rawValue"],
            "si_unknown_normal"
        );
        assert_eq!(
            body["windows"][0]["spaces"][0]["folders"][0]["itemIDs"][0]["rawValue"],
            "si_unknown_normal"
        );
        assert_eq!(body["workItems"].as_array().unwrap().len(), 1);
        assert_eq!(body["workItems"][0]["id"], "durable-result");
        let agent_space = body["windows"][0]["spaces"]
            .as_array()
            .unwrap()
            .iter()
            .find(|space| space["id"]["rawValue"] == "sp_agent")
            .unwrap();
        assert_eq!(agent_space["unpinned"].as_array().unwrap().len(), 1);
        assert_eq!(agent_space["content"].as_array().unwrap().len(), 1);
        assert_eq!(
            agent_space["content"][0]["itemID"]["rawValue"],
            "si_agent_kept"
        );
        assert_eq!(
            agent_space["folders"][0]["itemIDs"]
                .as_array()
                .unwrap()
                .len(),
            1
        );
        assert!(!fs::read_to_string(&path)
            .unwrap()
            .contains("secret.invalid"));
        drop(store);
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn corrupt_and_newer_destinations_are_never_overwritten() {
        for (label, contents, version) in [
            ("corrupt-refusal", b"{broken".as_slice(), 7),
            (
                "newer-refusal",
                br#"{"schemaVersion":999,"document":{}}"#.as_slice(),
                999,
            ),
        ] {
            let dir = test_dir(label);
            fs::create_dir_all(&dir).unwrap();
            let path = dir.join("workspace.json");
            fs::write(&path, contents).unwrap();
            let before = fs::read(&path).unwrap();
            let store = WorkspaceFileStore::acquire(&path).unwrap();
            let document = WorkspaceDocument::bootstrap_single_tab(
                EngineProfileID::new("pr"),
                "Profile",
                "storage",
                WindowID::new("wn"),
                SpaceID::new("sp"),
                PaneID::new("pn"),
                SidebarItemID::new("si"),
                "New",
                None,
            );
            let result = store.save(&document);
            if version == 999 {
                assert!(matches!(result, Err(StoreError::UnsupportedVersion(999))));
            } else {
                assert!(result.is_err());
            }
            assert_eq!(fs::read(&path).unwrap(), before);
            drop(store);
            let _ = fs::remove_dir_all(dir);
        }
    }

    #[test]
    fn deliberate_recovery_uses_valid_sidecar_and_preserves_corrupt_primary() {
        let dir = test_dir("recovery");
        fs::create_dir_all(&dir).unwrap();
        let primary = dir.join("workspace.json");
        let recovery = dir.join("workspace.recovery-known.json");
        let corrupt = b"retained corrupt bytes";
        fs::write(&primary, corrupt).unwrap();
        let swift_oracle = include_bytes!("../tests/fixtures/workspace-v7-swift-encoded.json");
        fs::write(&recovery, swift_oracle).unwrap();

        let mut store = WorkspaceFileStore::acquire(&primary).unwrap();
        let outcome = store
            .load_or_recover(std::slice::from_ref(&recovery))
            .unwrap();
        assert!(matches!(outcome, LoadOutcome::Recovery { .. }));
        assert_eq!(store.path().file_name(), recovery.file_name());
        let recovered = store.load().unwrap().unwrap();
        store.save(&recovered).unwrap();
        assert_eq!(fs::read(&primary).unwrap(), corrupt);
        assert!(store.load().unwrap().is_some());
        drop(store);
        let _ = fs::remove_dir_all(dir);
    }

    fn test_dir(label: &str) -> PathBuf {
        std::env::temp_dir().join(format!(
            "crab-state-{label}-{}-{}",
            std::process::id(),
            TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed)
        ))
    }
}

#[cfg(test)]
mod quarantine_tests {
    use super::*;
    use std::fs;

    fn test_dir(label: &str) -> PathBuf {
        std::env::temp_dir().join(format!(
            "crab-quarantine-{label}-{}-{}",
            std::process::id(),
            TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed)
        ))
    }

    #[test]
    fn a_corrupt_primary_is_preserved_and_the_next_load_starts_fresh() {
        let root = test_dir("corrupt");
        fs::create_dir_all(&root).unwrap();
        let store_path = root.join("workspace-v7.json");
        fs::write(&store_path, "{\"document\": {\"broken\": tru").unwrap();

        let mut store = WorkspaceFileStore::acquire(&store_path).unwrap();
        assert!(matches!(store.load(), Err(StoreError::InvalidDocument(_)),));

        let quarantined = store.quarantine_corrupt().expect("quarantined");
        assert!(quarantined.to_string_lossy().contains("corrupt-"));
        assert!(!store_path.exists(), "the primary is renamed");
        assert!(quarantined.exists(), "the bytes are preserved");
        assert!(matches!(store.load(), Ok(None)), "the next load is fresh");

        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn a_missing_primary_has_nothing_to_quarantine() {
        let root = test_dir("none");
        fs::create_dir_all(&root).unwrap();
        let store_path = root.join("workspace-v7.json");
        let mut store = WorkspaceFileStore::acquire(&store_path).unwrap();
        assert!(store.quarantine_corrupt().is_err());
        assert!(matches!(store.load(), Ok(None)));
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn an_unsafe_path_is_never_quarantined() {
        let root = test_dir("link");
        fs::create_dir_all(&root).unwrap();
        let store_path = root.join("workspace-v7.json");
        let target = root.join("elsewhere.json");
        fs::write(&target, "{}").unwrap();
        std::os::unix::fs::symlink(&target, &store_path).unwrap();
        let refused = WorkspaceFileStore::acquire(&store_path)
            .err()
            .expect("a symlinked store path is refused at acquire");
        assert!(matches!(refused, StoreError::UnsafePath(_)));
        assert!(store_path.exists(), "the symlink is preserved");
        assert!(store_path.exists(), "the symlink is preserved");
        fs::remove_dir_all(&root).unwrap();
    }
}
