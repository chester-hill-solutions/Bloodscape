//! Private, session-scoped CEF download destinations and lifecycle state.
//!
//! This module never writes download bytes. CEF owns the file write after it is
//! given a destination. Only a confirmed canceled/interrupted terminal event
//! authorizes removal of that download's private directory.

use std::collections::BTreeMap;
use std::fs::{self, File};
use std::io::{self, Read};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;
use unicode_segmentation::UnicodeSegmentation;

#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub struct DownloadKey {
    pub browser_id: i32,
    pub download_id: u32,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum DownloadPhase {
    InProgress {
        cancel_requested: bool,
    },
    Complete,
    Canceled,
    Interrupted {
        reason: i32,
    },
    /// The browser/tab closed before CEF confirmed a terminal outcome.
    ClosedUnconfirmed,
}

impl DownloadPhase {
    pub fn is_terminal(&self) -> bool {
        matches!(
            self,
            Self::Complete | Self::Canceled | Self::Interrupted { .. }
        )
    }

    fn permits_destination(&self) -> bool {
        matches!(
            self,
            Self::InProgress {
                cancel_requested: false
            }
        )
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DownloadSnapshot {
    pub key: DownloadKey,
    pub name: String,
    pub received_bytes: i64,
    pub total_bytes: Option<i64>,
    pub destination: Option<PathBuf>,
    pub phase: DownloadPhase,
    pub cleanup_succeeded: Option<bool>,
    pub error: Option<String>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DownloadTerminal {
    Complete,
    Canceled,
    Interrupted { reason: i32 },
    ClosedUnconfirmed,
}

impl DownloadTerminal {
    fn phase(self) -> DownloadPhase {
        match self {
            Self::Complete => DownloadPhase::Complete,
            Self::Canceled => DownloadPhase::Canceled,
            Self::Interrupted { reason } => DownloadPhase::Interrupted { reason },
            Self::ClosedUnconfirmed => DownloadPhase::ClosedUnconfirmed,
        }
    }

    fn permits_cleanup(self) -> bool {
        matches!(self, Self::Canceled | Self::Interrupted { .. })
    }
}

/// In-memory lifecycle reducer. It deliberately contains no CEF callback or
/// filesystem ownership and never treats a cancellation request as completion.
#[derive(Default)]
pub struct DownloadLedger {
    items: BTreeMap<DownloadKey, DownloadSnapshot>,
    insertion_order: Vec<DownloadKey>,
}

impl DownloadLedger {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn snapshots(&self) -> Vec<DownloadSnapshot> {
        self.insertion_order
            .iter()
            .rev()
            .filter_map(|key| self.items.get(key).cloned())
            .collect()
    }

    pub fn get(&self, key: DownloadKey) -> Option<&DownloadSnapshot> {
        self.items.get(&key)
    }

    /// Record an active progress event. A terminal item is immutable and late
    /// progress callbacks are ignored.
    pub fn observe(
        &mut self,
        key: DownloadKey,
        name: impl Into<String>,
        received_bytes: i64,
        total_bytes: Option<i64>,
    ) -> bool {
        let suggested_name = safe_basename(&name.into());
        if self
            .items
            .get(&key)
            .is_some_and(|item| !matches!(item.phase, DownloadPhase::InProgress { .. }))
        {
            return false;
        }
        let item = match self.items.entry(key) {
            std::collections::btree_map::Entry::Occupied(entry) => entry.into_mut(),
            std::collections::btree_map::Entry::Vacant(entry) => {
                self.insertion_order.push(key);
                entry.insert(DownloadSnapshot {
                    key,
                    name: suggested_name.clone(),
                    received_bytes,
                    total_bytes,
                    destination: None,
                    phase: DownloadPhase::InProgress {
                        cancel_requested: false,
                    },
                    cleanup_succeeded: None,
                    error: None,
                })
            }
        };
        if item.destination.is_none() {
            item.name = suggested_name;
        }
        item.received_bytes = received_bytes;
        item.total_bytes = total_bytes;
        true
    }

    /// Attach the stable destination selected by `DownloadStore`.
    pub fn set_destination(&mut self, key: DownloadKey, path: PathBuf) -> bool {
        let Some(item) = self.items.get_mut(&key) else {
            return false;
        };
        if !item.phase.permits_destination() {
            return false;
        }
        if let Some(name) = path.file_name().and_then(|name| name.to_str()) {
            item.name = safe_basename(name);
        }
        item.destination = Some(path);
        true
    }

    /// A late CEF before-download callback must not allocate after cancel intent
    /// or a terminal transition. An unobserved key is eligible.
    pub fn permits_destination(&self, key: DownloadKey) -> bool {
        self.items
            .get(&key)
            .is_none_or(|item| item.phase.permits_destination())
    }

    pub fn request_cancel(&mut self, key: DownloadKey) -> bool {
        let Some(item) = self.items.get_mut(&key) else {
            return false;
        };
        match &mut item.phase {
            DownloadPhase::InProgress { cancel_requested } if !*cancel_requested => {
                *cancel_requested = true;
                true
            }
            _ => false,
        }
    }

    /// CEF refused the cancel request, so policy may be allowed again.
    pub fn cancel_request_rejected(&mut self, key: DownloadKey) -> bool {
        let Some(item) = self.items.get_mut(&key) else {
            return false;
        };
        match &mut item.phase {
            DownloadPhase::InProgress { cancel_requested } if *cancel_requested => {
                *cancel_requested = false;
                true
            }
            _ => false,
        }
    }

    /// Apply a once-only CEF terminal outcome. Completion preserves its path;
    /// canceled/interrupted cleanup is separately authorized by the store.
    pub fn finish(
        &mut self,
        key: DownloadKey,
        name: impl Into<String>,
        received_bytes: i64,
        total_bytes: Option<i64>,
        terminal: DownloadTerminal,
    ) -> bool {
        let suggested_name = safe_basename(&name.into());
        if terminal == DownloadTerminal::ClosedUnconfirmed
            || self
                .items
                .get(&key)
                .is_some_and(|item| item.phase.is_terminal())
        {
            return false;
        }
        let item = match self.items.entry(key) {
            std::collections::btree_map::Entry::Occupied(entry) => entry.into_mut(),
            std::collections::btree_map::Entry::Vacant(entry) => {
                self.insertion_order.push(key);
                entry.insert(DownloadSnapshot {
                    key,
                    name: suggested_name.clone(),
                    received_bytes,
                    total_bytes,
                    destination: None,
                    phase: terminal.phase(),
                    cleanup_succeeded: None,
                    error: None,
                })
            }
        };
        if item.destination.is_none() {
            item.name = suggested_name;
        }
        item.received_bytes = received_bytes;
        item.total_bytes = total_bytes;
        item.phase = terminal.phase();
        true
    }

    /// Record that the owning browser closed without a CEF terminal callback.
    /// This forbids future allocation but does not authorize filesystem cleanup.
    pub fn close_unconfirmed(&mut self, key: DownloadKey) -> bool {
        let Some(item) = self.items.get_mut(&key) else {
            return false;
        };
        if !matches!(item.phase, DownloadPhase::InProgress { .. }) {
            return false;
        }
        item.phase = DownloadPhase::ClosedUnconfirmed;
        true
    }

    pub fn record_cleanup(&mut self, key: DownloadKey, succeeded: bool) -> bool {
        let Some(item) = self.items.get_mut(&key) else {
            return false;
        };
        if !matches!(
            item.phase,
            DownloadPhase::Canceled | DownloadPhase::Interrupted { .. }
        ) {
            return false;
        }
        item.cleanup_succeeded = Some(succeeded);
        true
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum DownloadStoreError {
    RootMustBeAbsolute,
    RootContainsSymlink(PathBuf),
    RootComponentNotDirectory(PathBuf),
    Io(String),
    DestinationEscapesStore,
    RandomUnavailable,
}

impl std::fmt::Display for DownloadStoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::RootMustBeAbsolute => write!(f, "download root must be absolute"),
            Self::RootContainsSymlink(path) => {
                write!(
                    f,
                    "download root contains a symbolic link: {}",
                    path.display()
                )
            }
            Self::RootComponentNotDirectory(path) => {
                write!(
                    f,
                    "download root component is not a directory: {}",
                    path.display()
                )
            }
            Self::Io(error) => write!(f, "download store I/O failed: {error}"),
            Self::DestinationEscapesStore => {
                write!(f, "download destination escaped its private directory")
            }
            Self::RandomUnavailable => {
                write!(f, "could not create a unique private download session")
            }
        }
    }
}

impl std::error::Error for DownloadStoreError {}

impl From<io::Error> for DownloadStoreError {
    fn from(value: io::Error) -> Self {
        Self::Io(value.to_string())
    }
}

/// Private per-process download destination allocator. It creates directories
/// only; the CEF browser writes the actual file after receiving a destination.
pub struct DownloadStore {
    root: PathBuf,
    session: PathBuf,
    destinations: Mutex<BTreeMap<DownloadKey, PathBuf>>,
}

impl DownloadStore {
    pub fn new(root: impl AsRef<Path>) -> Result<Self, DownloadStoreError> {
        let root = canonical_store_root(root.as_ref())?;
        ensure_private_directory_tree(&root)?;
        let session = create_fresh_session(&root)?;
        Ok(Self {
            root,
            session,
            destinations: Mutex::new(BTreeMap::new()),
        })
    }

    pub fn session_directory(&self) -> &Path {
        &self.session
    }

    /// Returns one stable path per key. Existing keys retain their first name.
    pub fn destination(
        &self,
        key: DownloadKey,
        suggested_name: &str,
    ) -> Result<PathBuf, DownloadStoreError> {
        let mut destinations = self.destinations.lock().unwrap_or_else(|e| e.into_inner());
        ensure_store_directories(&self.root, &self.session)?;
        if let Some(path) = destinations.get(&key) {
            return Ok(path.clone());
        }
        let directory = self.download_directory(key);
        create_private_directory(&directory)?;
        let name = safe_basename(suggested_name);
        let path = directory.join(name);
        if path.parent() != Some(directory.as_path()) {
            return Err(DownloadStoreError::DestinationEscapesStore);
        }
        destinations.insert(key, path.clone());
        Ok(path)
    }

    pub fn destination_if_allowed(
        &self,
        key: DownloadKey,
        suggested_name: &str,
        phase: &DownloadPhase,
    ) -> Result<Option<PathBuf>, DownloadStoreError> {
        if !phase.permits_destination() {
            return Ok(None);
        }
        self.destination(key, suggested_name).map(Some)
    }

    pub fn lookup(&self, key: DownloadKey) -> Option<PathBuf> {
        self.destinations
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&key)
            .cloned()
    }

    /// Existing files are available only if all parents are real directories
    /// and the target itself is a non-symlink regular file.
    pub fn validated_existing_file(&self, key: DownloadKey) -> Option<PathBuf> {
        let destinations = self.destinations.lock().unwrap_or_else(|e| e.into_inner());
        let path = destinations.get(&key)?;
        let expected_dir = self.download_directory(key);
        if path.parent() != Some(expected_dir.as_path())
            || self.session.parent() != Some(self.root.as_path())
            || expected_dir.parent() != Some(self.session.as_path())
            || !real_directory_chain(&self.root)
            || !real_directory_chain(&self.session)
            || !real_directory_chain(&expected_dir)
        {
            return None;
        }
        let metadata = fs::symlink_metadata(path).ok()?;
        (metadata.file_type().is_file()).then(|| path.clone())
    }

    /// Remove a store-owned directory only after CEF confirms cancel/interruption.
    /// Complete and unknown outcomes never authorize cleanup.
    pub fn remove_incomplete(&self, key: DownloadKey, terminal: DownloadTerminal) -> bool {
        if !terminal.permits_cleanup() {
            return false;
        }
        let mut destinations = self.destinations.lock().unwrap_or_else(|e| e.into_inner());
        let Some(path) = destinations.get(&key) else {
            return false;
        };
        let expected_dir = self.download_directory(key);
        if path.parent() != Some(expected_dir.as_path())
            || self.session.parent() != Some(self.root.as_path())
            || expected_dir.parent() != Some(self.session.as_path())
            || !real_directory_chain(&self.root)
            || !real_directory_chain(&self.session)
        {
            return false;
        }
        match fs::symlink_metadata(&expected_dir) {
            Ok(metadata) if metadata.file_type().is_dir() => {}
            Ok(_) => return false,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                destinations.remove(&key);
                return true;
            }
            Err(_) => return false,
        }
        if fs::remove_dir_all(&expected_dir).is_err() {
            return false;
        }
        destinations.remove(&key);
        true
    }

    fn download_directory(&self, key: DownloadKey) -> PathBuf {
        self.session.join(format!(
            "browser-{}-download-{}",
            key.browser_id, key.download_id
        ))
    }
}

fn lexical_absolute(path: &Path) -> Result<PathBuf, DownloadStoreError> {
    if !path.is_absolute() {
        return Err(DownloadStoreError::RootMustBeAbsolute);
    }
    let mut out = PathBuf::new();
    for component in path.components() {
        match component {
            Component::RootDir => out.push(component.as_os_str()),
            Component::Normal(part) => out.push(part),
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            Component::Prefix(_) => unreachable!("prefix components are not used on Unix"),
        }
    }
    Ok(out)
}

/// Canonicalize existing ancestors so platform aliases such as macOS `/var`
/// do not make a valid private root appear symlinked. The final root itself is
/// still rejected when it is a symlink, matching the Swift allocator.
fn canonical_store_root(path: &Path) -> Result<PathBuf, DownloadStoreError> {
    let lexical = lexical_absolute(path)?;
    match fs::symlink_metadata(&lexical) {
        Ok(metadata) => {
            if metadata.file_type().is_symlink() {
                return Err(DownloadStoreError::RootContainsSymlink(lexical));
            }
            if !metadata.file_type().is_dir() {
                return Err(DownloadStoreError::RootComponentNotDirectory(lexical));
            }
            fs::canonicalize(&lexical).map_err(Into::into)
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            let mut ancestor = lexical.as_path();
            let mut missing = Vec::new();
            loop {
                match fs::symlink_metadata(ancestor) {
                    Ok(metadata) => {
                        if !metadata.file_type().is_dir() && !metadata.file_type().is_symlink() {
                            return Err(DownloadStoreError::RootComponentNotDirectory(
                                ancestor.to_owned(),
                            ));
                        }
                        let mut canonical = fs::canonicalize(ancestor)?;
                        for component in missing.iter().rev() {
                            canonical.push(component);
                        }
                        return Ok(canonical);
                    }
                    Err(err) if err.kind() == io::ErrorKind::NotFound => {
                        let Some(name) = ancestor.file_name() else {
                            return Err(err.into());
                        };
                        missing.push(name.to_owned());
                        ancestor = ancestor.parent().ok_or(err)?;
                    }
                    Err(err) => return Err(err.into()),
                }
            }
        }
        Err(error) => Err(error.into()),
    }
}

fn ensure_private_directory_tree(path: &Path) -> Result<(), DownloadStoreError> {
    let mut current = PathBuf::new();
    for component in path.components() {
        match component {
            Component::RootDir => current.push(component.as_os_str()),
            Component::Normal(part) => {
                current.push(part);
                match fs::symlink_metadata(&current) {
                    Ok(metadata) => {
                        if metadata.file_type().is_symlink() {
                            return Err(DownloadStoreError::RootContainsSymlink(current));
                        }
                        if !metadata.file_type().is_dir() {
                            return Err(DownloadStoreError::RootComponentNotDirectory(current));
                        }
                    }
                    Err(error) if error.kind() == io::ErrorKind::NotFound => {
                        create_private_directory(&current)?;
                    }
                    Err(error) => return Err(error.into()),
                }
            }
            _ => {}
        }
    }
    chmod_0700(path)?;
    Ok(())
}

fn ensure_store_directories(root: &Path, session: &Path) -> Result<(), DownloadStoreError> {
    if !real_directory_chain(root)
        || !real_directory_chain(session)
        || session.parent() != Some(root)
    {
        return Err(DownloadStoreError::DestinationEscapesStore);
    }
    Ok(())
}

fn create_private_directory(path: &Path) -> Result<(), DownloadStoreError> {
    fs::create_dir(path)?;
    chmod_0700(path)?;
    if !is_real_directory(path) {
        return Err(DownloadStoreError::RootComponentNotDirectory(
            path.to_owned(),
        ));
    }
    Ok(())
}

fn chmod_0700(path: &Path) -> Result<(), DownloadStoreError> {
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(path, fs::Permissions::from_mode(0o700))?;
    Ok(())
}

fn is_real_directory(path: &Path) -> bool {
    fs::symlink_metadata(path)
        .map(|metadata| metadata.file_type().is_dir())
        .unwrap_or(false)
}

fn real_directory_chain(path: &Path) -> bool {
    let mut current = PathBuf::new();
    for component in path.components() {
        match component {
            Component::RootDir => current.push(component.as_os_str()),
            Component::Normal(part) => {
                current.push(part);
                let Ok(metadata) = fs::symlink_metadata(&current) else {
                    return false;
                };
                if metadata.file_type().is_symlink() || !metadata.file_type().is_dir() {
                    return false;
                }
            }
            _ => {}
        }
    }
    true
}

fn create_fresh_session(root: &Path) -> Result<PathBuf, DownloadStoreError> {
    for attempt in 0..8u8 {
        let token = random_token()?;
        let candidate = root.join(format!("session-{token}-{attempt}"));
        match create_private_directory(&candidate) {
            Ok(()) => return Ok(candidate),
            Err(DownloadStoreError::Io(_)) if candidate.exists() => continue,
            Err(error) => return Err(error),
        }
    }
    Err(DownloadStoreError::RandomUnavailable)
}

fn random_token() -> Result<String, DownloadStoreError> {
    let mut bytes = [0u8; 16];
    File::open("/dev/urandom")
        .and_then(|mut file| file.read_exact(&mut bytes))
        .map_err(|_| DownloadStoreError::RandomUnavailable)?;
    let mut out = String::with_capacity(32);
    for byte in bytes {
        use std::fmt::Write as _;
        let _ = write!(out, "{byte:02x}");
    }
    Ok(out)
}

/// Mirrors Swift `Character` truncation while preserving Unicode grapheme
/// clusters at the filesystem byte limit.
fn safe_basename(suggested: &str) -> String {
    let slash_normalized = suggested.replace('\\', "/");
    let candidate = slash_normalized
        .split('/')
        .filter(|part| !part.is_empty())
        .last()
        .unwrap_or("");
    let mut cleaned = String::new();
    for ch in candidate.chars() {
        let scalar = ch as u32;
        if ch == ':' || is_control_or_bidi(scalar) {
            continue;
        }
        cleaned.push(ch);
    }
    let trimmed = cleaned.trim();
    let truncated = truncate_graphemes(trimmed, 120);
    if truncated.is_empty() || truncated == "." || truncated == ".." {
        "download.bin".to_owned()
    } else {
        truncated
    }
}

fn is_control_or_bidi(value: u32) -> bool {
    matches!(value, 0x0000..=0x001f | 0x007f..=0x009f | 0x2028..=0x2029)
        || matches!(
            value,
            0x00ad
                | 0x0600..=0x0605
                | 0x061c
                | 0x06dd
                | 0x070f
                | 0x0890..=0x0891
                | 0x08e2
                | 0x180e
                | 0x200e..=0x200f
                | 0x202a..=0x202e
                | 0x2060..=0x2064
                | 0x2066..=0x206f
                | 0xfeff
                | 0xfff9..=0xfffb
                | 0x110bd
                | 0x110cd
                | 0x13430..=0x1343f
                | 0x1bca0..=0x1bca3
                | 0x1d173..=0x1d17a
                | 0xe0001
                | 0xe0020..=0xe007f
        )
        || (0x200b..=0x200f).contains(&value) && value != 0x200c && value != 0x200d
}

fn truncate_graphemes(input: &str, max_bytes: usize) -> String {
    let mut out = String::new();
    let mut bytes = 0usize;
    for grapheme in input.graphemes(true) {
        if bytes + grapheme.len() > max_bytes {
            break;
        }
        out.push_str(grapheme);
        bytes += grapheme.len();
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    struct Temp(PathBuf);

    impl Temp {
        fn new() -> Self {
            static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            let id = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let stamp = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let path = std::env::temp_dir().join(format!(
                "crab-downloads-{}-{stamp}-{id}",
                std::process::id()
            ));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for Temp {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn key(browser_id: i32, download_id: u32) -> DownloadKey {
        DownloadKey {
            browser_id,
            download_id,
        }
    }

    #[test]
    fn sanitizes_traversal_control_bidi_and_unicode_with_bounded_name() {
        let cases = [
            ("../../private/report.pdf", "report.pdf"),
            (r"C:\Users\Alice\..\payload.txt", "payload.txt"),
            ("bad\0name\u{1}.bin", "badname.bin"),
            ("bad:name\u{202e}.txt", "badname.txt"),
            (".", "download.bin"),
            ("  café-日本.txt  ", "café-日本.txt"),
            ("نام\u{200c}آزمون.txt", "نام\u{200c}آزمون.txt"),
        ];
        for (index, (input, expected)) in cases.into_iter().enumerate() {
            assert_eq!(safe_basename(input), expected, "case {index}");
        }
        assert_eq!(safe_basename(&"a".repeat(130)), "a".repeat(120));
        let emoji = safe_basename(&"👩‍💻".repeat(20));
        assert_eq!(emoji, "👩‍💻".repeat(10));
        assert!(emoji.len() <= 120);
    }

    #[test]
    fn destination_is_stable_private_and_keyed_by_browser_and_download() {
        let temp = Temp::new();
        let root = temp.0.join("private").join("downloads");
        let store = DownloadStore::new(&root).unwrap();
        let a = store.destination(key(1, 3), "first.txt").unwrap();
        assert_eq!(store.destination(key(1, 3), "changed.txt").unwrap(), a);
        let other_browser = store.destination(key(2, 3), "first.txt").unwrap();
        let other_id = store.destination(key(1, 4), "first.txt").unwrap();
        assert_ne!(a, other_browser);
        assert_ne!(a, other_id);
        assert_eq!(store.lookup(key(1, 3)), Some(a.clone()));
        assert!(!a.exists(), "allocator must not create the downloaded file");
        assert_eq!(
            fs::metadata(&root).unwrap().permissions().mode() & 0o777,
            0o700
        );
        assert_eq!(
            fs::metadata(store.session_directory())
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o700
        );
        assert_eq!(
            fs::metadata(a.parent().unwrap())
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o700
        );
    }

    #[test]
    fn store_restarts_create_fresh_sessions_without_reusing_old_mappings() {
        let temp = Temp::new();
        let root = temp.0.join("downloads");
        let first = DownloadStore::new(&root).unwrap();
        let first_path = first.destination(key(1, 3), "same.bin").unwrap();
        let second = DownloadStore::new(&root).unwrap();
        assert_ne!(first.session_directory(), second.session_directory());
        assert_eq!(second.lookup(key(1, 3)), None);
        let second_path = second.destination(key(1, 3), "same.bin").unwrap();
        assert_ne!(first_path, second_path);
        assert_eq!(first_path.file_name(), second_path.file_name());
    }

    #[test]
    fn cancel_intent_and_terminal_phase_refuse_late_destination_allocation() {
        let temp = Temp::new();
        let root = temp.0.join("downloads");
        let store = DownloadStore::new(&root).unwrap();
        for (download_id, phase) in [
            (
                1,
                DownloadPhase::InProgress {
                    cancel_requested: true,
                },
            ),
            (2, DownloadPhase::Complete),
            (3, DownloadPhase::Canceled),
            (4, DownloadPhase::Interrupted { reason: 7 }),
            (5, DownloadPhase::ClosedUnconfirmed),
        ] {
            assert_eq!(
                store
                    .destination_if_allowed(key(4, download_id), "late.bin", &phase)
                    .unwrap(),
                None
            );
        }
        assert_eq!(fs::read_dir(store.session_directory()).unwrap().count(), 0);
    }

    #[test]
    fn rejects_symlink_root_and_symlink_download_parent() {
        let temp = Temp::new();
        let outside = temp.0.join("outside");
        fs::create_dir(&outside).unwrap();
        let link = temp.0.join("link");
        std::os::unix::fs::symlink(&outside, &link).unwrap();
        assert!(matches!(
            DownloadStore::new(&link),
            Err(DownloadStoreError::RootContainsSymlink(_))
        ));

        let store = DownloadStore::new(temp.0.join("root")).unwrap();
        let path = store.destination(key(9, 31), "part.bin").unwrap();
        let dir = path.parent().unwrap().to_owned();
        fs::remove_dir(&dir).unwrap();
        std::os::unix::fs::symlink(&outside, &dir).unwrap();
        assert_eq!(store.validated_existing_file(key(9, 31)), None);
        assert!(!store.remove_incomplete(key(9, 31), DownloadTerminal::Canceled));
        assert!(outside.is_dir());
    }

    #[test]
    fn existing_target_must_be_regular_and_completed_bytes_are_retained() {
        let temp = Temp::new();
        let store = DownloadStore::new(temp.0.join("downloads")).unwrap();
        let file = store.destination(key(17, 11), "complete.txt").unwrap();
        assert_eq!(store.validated_existing_file(key(17, 11)), None);
        fs::write(&file, b"complete").unwrap();
        assert_eq!(
            store.validated_existing_file(key(17, 11)),
            Some(file.clone())
        );
        assert!(!store.remove_incomplete(key(17, 11), DownloadTerminal::Complete));
        assert_eq!(fs::read(&file).unwrap(), b"complete");

        let linked = store.destination(key(17, 12), "link.txt").unwrap();
        std::os::unix::fs::symlink(&file, &linked).unwrap();
        assert_eq!(store.validated_existing_file(key(17, 12)), None);
    }

    #[test]
    fn only_confirmed_incomplete_outcomes_remove_their_private_directory() {
        let temp = Temp::new();
        let store = DownloadStore::new(temp.0.join("downloads")).unwrap();
        let canceled = store.destination(key(8, 21), "partial.bin").unwrap();
        let completed = store.destination(key(8, 22), "complete.bin").unwrap();
        let closed = store.destination(key(8, 23), "unknown.bin").unwrap();
        let interrupted = store.destination(key(8, 24), "interrupted.bin").unwrap();
        fs::write(&canceled, b"partial").unwrap();
        fs::write(&completed, b"complete").unwrap();
        fs::write(&closed, b"unknown").unwrap();
        fs::write(&interrupted, b"partial").unwrap();
        assert!(!store.remove_incomplete(key(8, 22), DownloadTerminal::Complete));
        assert!(!store.remove_incomplete(key(8, 23), DownloadTerminal::ClosedUnconfirmed));
        assert!(store.remove_incomplete(key(8, 21), DownloadTerminal::Canceled));
        assert!(store.remove_incomplete(key(8, 24), DownloadTerminal::Interrupted { reason: 3 }));
        assert!(!canceled.parent().unwrap().exists());
        assert!(!interrupted.parent().unwrap().exists());
        assert_eq!(fs::read(completed).unwrap(), b"complete");
        assert_eq!(fs::read(closed).unwrap(), b"unknown");
        assert!(store.lookup(key(8, 21)).is_none());
    }

    #[test]
    fn lifecycle_separates_cancel_intent_from_confirmed_terminal() {
        let mut ledger = DownloadLedger::new();
        let k = key(17, 9);
        assert!(ledger.observe(k, "item.zip", 4, Some(100)));
        assert!(ledger.request_cancel(k));
        assert!(!ledger.permits_destination(k));
        assert!(ledger.cancel_request_rejected(k));
        assert!(ledger.permits_destination(k));
        let target = PathBuf::from("/tmp/item.zip");
        assert!(ledger.set_destination(k, target.clone()));
        assert!(ledger.close_unconfirmed(k));
        assert!(!ledger.observe(k, "item.zip", 5, Some(100)));
        assert!(!ledger.permits_destination(k));
        assert!(ledger.finish(k, "item.zip", 100, Some(100), DownloadTerminal::Complete));
        assert!(!ledger.finish(k, "item.zip", 101, Some(100), DownloadTerminal::Canceled));
        let snapshot = ledger.get(k).unwrap();
        assert_eq!(snapshot.phase, DownloadPhase::Complete);
        assert_eq!(snapshot.destination.as_deref(), Some(target.as_path()));
        assert_eq!(snapshot.received_bytes, 100);
        assert!(!ledger.permits_destination(k));
    }

    #[test]
    fn snapshot_name_tracks_sanitized_suggestion_then_allocated_basename() {
        let temp = Temp::new();
        let store = DownloadStore::new(temp.0.join("downloads")).unwrap();
        let mut ledger = DownloadLedger::new();
        let k = key(31, 5);

        assert!(ledger.observe(k, "", 0, None));
        assert_eq!(ledger.get(k).unwrap().name, "download.bin");
        assert!(ledger.observe(k, "../../private/report.pdf", 1, Some(10)));
        assert_eq!(ledger.get(k).unwrap().name, "report.pdf");

        let path = store.destination(k, "../../private/report.pdf").unwrap();
        assert!(ledger.set_destination(k, path.clone()));
        assert_eq!(ledger.get(k).unwrap().name, "report.pdf");
        assert!(ledger.observe(k, "changed-name.txt", 2, Some(10)));
        assert_eq!(ledger.get(k).unwrap().name, "report.pdf");
        assert!(ledger.finish(
            k,
            "different-finish-name.txt",
            10,
            Some(10),
            DownloadTerminal::Complete
        ));
        assert_eq!(ledger.get(k).unwrap().name, "report.pdf");
    }

    #[test]
    fn close_without_terminal_is_unknown_and_never_cleanup_authority() {
        let temp = Temp::new();
        let store = DownloadStore::new(temp.0.join("downloads")).unwrap();
        let mut ledger = DownloadLedger::new();
        let k = key(1, 7);
        assert!(ledger.observe(k, "part", 12, None));
        let path = store.destination(k, "part").unwrap();
        assert!(ledger.set_destination(k, path.clone()));
        assert!(ledger.close_unconfirmed(k));
        assert!(!ledger.permits_destination(k));
        assert!(!store.remove_incomplete(k, DownloadTerminal::ClosedUnconfirmed));
        assert!(ledger.get(k).unwrap().destination.is_some());
    }

    use std::os::unix::fs::PermissionsExt;
}
