//! A durable, per-profile record of finished downloads.
//!
//! The native ledger owns the live transfer; this store keeps what the person
//! can look back at after a relaunch. Terminal states only — a row is written
//! when the download completes, fails or is cancelled — and a profile-scoped
//! reader never returns unattributed or foreign rows.

use crate::model::EngineProfileID;
use serde_json::{json, Map, Value};

pub const DEFAULT_DOWNLOAD_LIMIT: usize = 1_000;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DownloadState {
    Completed,
    Failed,
    Canceled,
}

impl DownloadState {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Completed => "completed",
            Self::Failed => "failed",
            Self::Canceled => "canceled",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        match value {
            "completed" => Some(Self::Completed),
            "failed" => Some(Self::Failed),
            "canceled" => Some(Self::Canceled),
            _ => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Download {
    pub id: String,
    pub file_name: String,
    pub source_url: Option<String>,
    pub destination: Option<String>,
    pub received_bytes: u64,
    pub total_bytes: u64,
    pub state: DownloadState,
    /// Seconds since 2001-01-01 UTC.
    pub started_at: f64,
    pub profile_id: Option<EngineProfileID>,
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum DownloadError {
    Malformed(String),
}

impl std::fmt::Display for DownloadError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Malformed(message) => write!(f, "invalid downloads: {message}"),
        }
    }
}

impl std::error::Error for DownloadError {}

impl Download {
    fn from_value(value: &Value) -> Result<Self, DownloadError> {
        let object = value
            .as_object()
            .ok_or_else(|| DownloadError::Malformed("row is not an object".into()))?;
        let id = object
            .get("id")
            .and_then(Value::as_str)
            .ok_or_else(|| DownloadError::Malformed("row has no id".into()))?;
        let file_name = object
            .get("fileName")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned();
        let state = object
            .get("state")
            .and_then(Value::as_str)
            .and_then(DownloadState::parse)
            .ok_or_else(|| DownloadError::Malformed("row has no terminal state".into()))?;
        let profile_id = object
            .get("profileID")
            .and_then(|id| id.get("rawValue"))
            .and_then(Value::as_str)
            .map(EngineProfileID::new);
        let mut extra = object.clone();
        for field in [
            "id",
            "fileName",
            "sourceURL",
            "destination",
            "receivedBytes",
            "totalBytes",
            "state",
            "startedAt",
            "profileID",
        ] {
            extra.remove(field);
        }
        Ok(Self {
            id: id.to_owned(),
            file_name,
            source_url: object
                .get("sourceURL")
                .and_then(Value::as_str)
                .map(str::to_owned),
            destination: object
                .get("destination")
                .and_then(Value::as_str)
                .map(str::to_owned),
            received_bytes: object
                .get("receivedBytes")
                .and_then(Value::as_u64)
                .unwrap_or_default(),
            total_bytes: object
                .get("totalBytes")
                .and_then(Value::as_u64)
                .unwrap_or_default(),
            state,
            started_at: object
                .get("startedAt")
                .and_then(Value::as_f64)
                .unwrap_or_default(),
            profile_id,
            extra,
        })
    }

    fn to_value(&self) -> Value {
        let mut object = self.extra.clone();
        object.insert("id".into(), json!(self.id));
        object.insert("fileName".into(), json!(self.file_name));
        if let Some(url) = &self.source_url {
            object.insert("sourceURL".into(), json!(url));
        }
        if let Some(path) = &self.destination {
            object.insert("destination".into(), json!(path));
        }
        object.insert("receivedBytes".into(), json!(self.received_bytes));
        object.insert("totalBytes".into(), json!(self.total_bytes));
        object.insert("state".into(), json!(self.state.as_str()));
        object.insert("startedAt".into(), json!(self.started_at));
        if let Some(profile) = &self.profile_id {
            object.insert("profileID".into(), json!({ "rawValue": profile.as_str() }));
        }
        Value::Object(object)
    }

    pub fn display_name(&self) -> String {
        if self.file_name.is_empty() {
            self.destination
                .as_deref()
                .or(self.source_url.as_deref())
                .unwrap_or("Download")
                .to_owned()
        } else {
            self.file_name.clone()
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Downloads {
    limit: usize,
    rows: Vec<Download>,
}

impl Default for Downloads {
    fn default() -> Self {
        Self::new(DEFAULT_DOWNLOAD_LIMIT)
    }
}

impl Downloads {
    pub fn new(limit: usize) -> Self {
        Self {
            limit,
            rows: Vec::new(),
        }
    }

    pub fn entries(&self) -> &[Download] {
        &self.rows
    }

    pub fn len(&self) -> usize {
        self.rows.len()
    }

    pub fn is_empty(&self) -> bool {
        self.rows.is_empty()
    }

    pub fn from_value(value: &Value, limit: usize) -> Result<Self, DownloadError> {
        let rows = value
            .get("downloads")
            .and_then(Value::as_array)
            .ok_or_else(|| DownloadError::Malformed("snapshot has no downloads array".into()))?;
        let mut parsed = rows
            .iter()
            .filter_map(|row| Download::from_value(row).ok())
            .collect::<Vec<_>>();
        parsed.sort_by(|a, b| {
            b.started_at
                .partial_cmp(&a.started_at)
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        parsed.truncate(limit);
        Ok(Self {
            limit,
            rows: parsed,
        })
    }

    pub fn to_value(&self) -> Value {
        json!({
            "downloads": self.rows.iter().map(Download::to_value).collect::<Vec<_>>()
        })
    }

    /// Records a terminal download. The id is stable, so re-observing a finished
    /// transfer updates its row instead of duplicating it.
    pub fn record(&mut self, mut download: Download) -> bool {
        if let Some(existing) = self.rows.iter_mut().find(|row| row.id == download.id) {
            download.started_at = existing.started_at;
            *existing = download;
            return true;
        }
        self.rows.insert(0, download);
        if self.rows.len() > self.limit {
            self.rows.truncate(self.limit);
        }
        true
    }

    pub fn remove_id(&mut self, id: &str) -> bool {
        let before = self.rows.len();
        self.rows.retain(|row| row.id != id);
        before != self.rows.len()
    }

    pub fn remove_all(&mut self) {
        self.rows.clear();
    }

    pub fn remove_profile(&mut self, profile: &EngineProfileID) -> usize {
        let before = self.rows.len();
        self.rows
            .retain(|row| row.profile_id.as_ref() != Some(profile));
        before - self.rows.len()
    }

    pub fn recent(&self, limit: usize) -> Vec<&Download> {
        self.rows.iter().take(limit).collect()
    }

    pub fn recent_in_profile(&self, profile: &EngineProfileID, limit: usize) -> Vec<&Download> {
        self.rows
            .iter()
            .filter(|row| row.profile_id.as_ref() == Some(profile))
            .take(limit)
            .collect()
    }

    pub fn search_in_profile(
        &self,
        profile: &EngineProfileID,
        query: &str,
        limit: usize,
    ) -> Vec<&Download> {
        let needle = query.trim().to_lowercase();
        self.rows
            .iter()
            .filter(|row| row.profile_id.as_ref() == Some(profile))
            .filter(|row| {
                needle.is_empty()
                    || row.file_name.to_lowercase().contains(&needle)
                    || row
                        .source_url
                        .as_deref()
                        .is_some_and(|url| url.to_lowercase().contains(&needle))
            })
            .take(limit)
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn profile(id: &str) -> EngineProfileID {
        EngineProfileID::new(id)
    }

    fn download(id: &str, profile_id: Option<&str>) -> Download {
        Download {
            id: id.into(),
            file_name: format!("{id}.pdf"),
            source_url: Some(format!("https://example.test/{id}")),
            destination: Some(format!("/tmp/{id}.pdf")),
            received_bytes: 10,
            total_bytes: 10,
            state: DownloadState::Completed,
            started_at: 1.0,
            profile_id: profile_id.map(profile),
            extra: Map::new(),
        }
    }

    #[test]
    fn re_recording_a_terminal_download_updates_in_place() {
        let mut downloads = Downloads::new(10);
        downloads.record(download("a", Some("pf_a")));
        downloads.record(download("a", Some("pf_a")));
        assert_eq!(downloads.len(), 1);
    }

    #[test]
    fn scoped_reads_never_return_foreign_or_unattributed_rows() {
        let mut downloads = Downloads::new(10);
        downloads.record(download("mine", Some("pf_a")));
        downloads.record(download("theirs", Some("pf_b")));
        downloads.record(download("unowned", None));
        let mine = downloads.recent_in_profile(&profile("pf_a"), 10);
        assert_eq!(mine.len(), 1);
        assert_eq!(mine[0].id, "mine");
    }

    #[test]
    fn deleting_a_profile_drops_its_downloads() {
        let mut downloads = Downloads::new(10);
        downloads.record(download("mine", Some("pf_a")));
        downloads.record(download("theirs", Some("pf_b")));
        assert_eq!(downloads.remove_profile(&profile("pf_a")), 1);
        assert_eq!(downloads.len(), 1);
    }

    #[test]
    fn a_snapshot_round_trips_and_preserves_unknown_fields() {
        let value = json!({
            "downloads": [{
                "id": "d1",
                "fileName": "Report.pdf",
                "sourceURL": "https://example.test/report",
                "destination": "/tmp/Report.pdf",
                "receivedBytes": 5,
                "totalBytes": 5,
                "state": "completed",
                "startedAt": 3.0,
                "profileID": {"rawValue": "pf_a"},
                "futureField": {"kept": true}
            }]
        });
        let downloads = Downloads::from_value(&value, 10).unwrap();
        assert_eq!(downloads.to_value(), value);
        assert_eq!(downloads.entries()[0].display_name(), "Report.pdf");
    }
}

// MARK: - File store

use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

#[derive(Debug)]
pub enum DownloadStoreError {
    Io { path: PathBuf, source: io::Error },
    UnsafePath(PathBuf),
    WriteBlocked(String),
}

impl std::fmt::Display for DownloadStoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io { path, source } => write!(f, "{}: {source}", path.display()),
            Self::UnsafePath(path) => {
                write!(
                    f,
                    "refusing symlink or non-file download path: {}",
                    path.display()
                )
            }
            Self::WriteBlocked(message) => f.write_str(message),
        }
    }
}

impl std::error::Error for DownloadStoreError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io { source, .. } => Some(source),
            _ => None,
        }
    }
}

/// One write path for `downloads.json`, with the same preserve-or-block policy
/// as bookmarks: an unreadable file is moved aside, and if that fails writes
/// stay blocked rather than destroying recoverable data.
pub struct DownloadsFileStore {
    path: PathBuf,
    blocked: Option<String>,
    warning: Option<String>,
}

impl DownloadsFileStore {
    pub fn acquire(path: impl Into<PathBuf>) -> Result<Self, DownloadStoreError> {
        let path = path.into();
        if let Ok(meta) = fs::symlink_metadata(&path) {
            if meta.file_type().is_symlink() || !meta.is_file() {
                return Err(DownloadStoreError::UnsafePath(path));
            }
        }
        Ok(Self {
            path,
            blocked: None,
            warning: None,
        })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn warning(&self) -> Option<&str> {
        self.warning.as_deref()
    }

    pub fn load(&mut self, limit: usize) -> Result<Downloads, DownloadStoreError> {
        let bytes = match fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(Downloads::new(limit));
            }
            Err(source) => {
                let message = format!("Saved downloads could not be read ({source}).");
                self.blocked = Some(message.clone());
                self.warning = Some(message);
                return Ok(Downloads::new(limit));
            }
        };
        let parsed = serde_json::from_slice::<Value>(&bytes)
            .ok()
            .and_then(|value| Downloads::from_value(&value, limit).ok());
        match parsed {
            Some(downloads) => Ok(downloads),
            None => {
                let corrupt = self.path.with_extension(format!(
                    "json.corrupt-{}",
                    TEMP_SEQUENCE.fetch_add(1, Ordering::SeqCst)
                ));
                match fs::rename(&self.path, &corrupt) {
                    Ok(()) => {
                        self.warning = Some(format!(
                            "Saved downloads were unreadable and kept at {}.",
                            corrupt.display()
                        ));
                        Ok(Downloads::new(limit))
                    }
                    Err(error) => {
                        let message = format!(
                            "Saved downloads were unreadable and could not be preserved ({error})."
                        );
                        self.blocked = Some(message.clone());
                        self.warning = Some(message);
                        Ok(Downloads::new(limit))
                    }
                }
            }
        }
    }

    pub fn save(&self, downloads: &Downloads) -> Result<(), DownloadStoreError> {
        if let Some(message) = &self.blocked {
            return Err(DownloadStoreError::WriteBlocked(message.clone()));
        }
        let Some(parent) = self.path.parent() else {
            return Err(DownloadStoreError::UnsafePath(self.path.clone()));
        };
        let bytes =
            serde_json::to_vec(&downloads.to_value()).map_err(|error| DownloadStoreError::Io {
                path: self.path.clone(),
                source: io::Error::other(error),
            })?;
        let temp = parent.join(format!(
            ".downloads-{}-{}.tmp",
            std::process::id(),
            TEMP_SEQUENCE.fetch_add(1, Ordering::SeqCst)
        ));
        let result = (|| -> io::Result<()> {
            let mut file = fs::File::create(&temp)?;
            file.write_all(&bytes)?;
            file.sync_all()?;
            drop(file);
            fs::rename(&temp, &self.path)?;
            fs::File::open(parent)?.sync_all()?;
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_file(&temp);
        }
        result.map_err(|source| DownloadStoreError::Io {
            path: self.path.clone(),
            source,
        })
    }
}

#[cfg(test)]
mod store_tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    static TEMP_DIR_SEQUENCE: AtomicU64 = AtomicU64::new(0);

    fn directory() -> PathBuf {
        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let path = std::env::temp_dir().join(format!(
            "crab-downloads-{}-{unique}-{}",
            std::process::id(),
            TEMP_DIR_SEQUENCE.fetch_add(1, Ordering::SeqCst)
        ));
        fs::create_dir(&path).unwrap();
        path
    }

    fn sample() -> Download {
        Download {
            id: "a".into(),
            file_name: "a.pdf".into(),
            source_url: Some("https://example.test/a".into()),
            destination: Some("/tmp/a.pdf".into()),
            received_bytes: 1,
            total_bytes: 1,
            state: DownloadState::Completed,
            started_at: 1.0,
            profile_id: None,
            extra: Map::new(),
        }
    }

    #[test]
    fn a_missing_file_loads_empty_and_a_save_round_trips() {
        let dir = directory();
        let mut store = DownloadsFileStore::acquire(dir.join("downloads.json")).unwrap();
        let mut downloads = store.load(10).unwrap();
        assert!(downloads.is_empty());
        downloads.record(sample());
        store.save(&downloads).unwrap();
        assert_eq!(store.load(10).unwrap().len(), 1);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_malformed_file_is_preserved_and_writing_continues() {
        let dir = directory();
        let path = dir.join("downloads.json");
        fs::write(&path, b"{not json").unwrap();
        let mut store = DownloadsFileStore::acquire(&path).unwrap();
        assert!(store.load(10).unwrap().is_empty());
        assert!(store.warning().is_some());
        assert!(fs::read_dir(&dir)
            .unwrap()
            .filter_map(Result::ok)
            .any(|entry| entry.file_name().to_string_lossy().contains(".corrupt-")));
        fs::remove_dir_all(dir).unwrap();
    }
}
