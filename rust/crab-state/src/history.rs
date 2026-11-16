//! A bounded, most-recent-first visit log with per-profile attribution.
//!
//! Deliberately not Chromium's history database: this is product state that the
//! omnibox, the history surface and later the agent read. Two rules are tested
//! here: revisiting a page updates its row instead of appending, and only
//! navigable pages are recorded. Attribution is optional and `None` is a real
//! value — an unattributed row belongs to nobody, so a profile-scoped reader
//! must never return it.

use crate::model::EngineProfileID;
use serde_json::{json, Map, Value};

pub const DEFAULT_HISTORY_LIMIT: usize = 5_000;

#[derive(Clone, Debug, PartialEq)]
pub struct HistoryEntry {
    pub id: String,
    pub url: String,
    pub title: String,
    /// Seconds since 2001-01-01 UTC, the JSON encoding `Date` uses in the
    /// shipped store.
    pub visited_at: f64,
    pub visit_count: u64,
    pub profile_id: Option<EngineProfileID>,
    /// Unported fields survive a save.
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum HistoryError {
    Malformed(String),
}

impl std::fmt::Display for HistoryError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Malformed(message) => write!(f, "invalid history: {message}"),
        }
    }
}

impl std::error::Error for HistoryError {}

impl HistoryEntry {
    fn from_value(value: &Value) -> Result<Self, HistoryError> {
        let object = value
            .as_object()
            .ok_or_else(|| HistoryError::Malformed("entry is not an object".into()))?;
        let url = object
            .get("url")
            .and_then(Value::as_str)
            .ok_or_else(|| HistoryError::Malformed("entry has no url".into()))?;
        let id = object
            .get("id")
            .and_then(Value::as_str)
            .map(str::to_owned)
            .unwrap_or_default();
        let title = object
            .get("title")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned();
        let visited_at = object
            .get("visitedAt")
            .and_then(Value::as_f64)
            .unwrap_or_default();
        let visit_count = object
            .get("visitCount")
            .and_then(Value::as_u64)
            .unwrap_or(1);
        let profile_id = object
            .get("profileID")
            .and_then(|id| id.get("rawValue"))
            .and_then(Value::as_str)
            .map(EngineProfileID::new);
        let mut extra = object.clone();
        for field in ["id", "url", "title", "visitedAt", "visitCount", "profileID"] {
            extra.remove(field);
        }
        Ok(Self {
            id,
            url: url.to_owned(),
            title,
            visited_at,
            visit_count,
            profile_id,
            extra,
        })
    }

    fn to_value(&self) -> Value {
        let mut object = self.extra.clone();
        object.insert("id".into(), json!(self.id));
        object.insert("url".into(), json!(self.url));
        object.insert("title".into(), json!(self.title));
        object.insert("visitedAt".into(), json!(self.visited_at));
        object.insert("visitCount".into(), json!(self.visit_count));
        if let Some(profile) = &self.profile_id {
            object.insert("profileID".into(), json!({ "rawValue": profile.as_str() }));
        }
        Value::Object(object)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct History {
    limit: usize,
    entries: Vec<HistoryEntry>,
}

impl Default for History {
    fn default() -> Self {
        Self::new(DEFAULT_HISTORY_LIMIT)
    }
}

impl History {
    pub fn new(limit: usize) -> Self {
        Self {
            limit,
            entries: Vec::new(),
        }
    }

    pub fn entries(&self) -> &[HistoryEntry] {
        &self.entries
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    /// Reads the shipped snapshot shape. Rows are sorted newest-first and cut to
    /// the limit; a row without a URL is dropped rather than repaired.
    pub fn from_value(value: &Value, limit: usize) -> Result<Self, HistoryError> {
        let entries = value
            .get("entries")
            .and_then(Value::as_array)
            .ok_or_else(|| HistoryError::Malformed("snapshot has no entries array".into()))?;
        let mut parsed = Vec::with_capacity(entries.len());
        for entry in entries {
            match HistoryEntry::from_value(entry) {
                Ok(entry) => parsed.push(entry),
                Err(_) => continue,
            }
        }
        parsed.sort_by(|a, b| {
            b.visited_at
                .partial_cmp(&a.visited_at)
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        parsed.truncate(limit);
        Ok(Self {
            limit,
            entries: parsed,
        })
    }

    pub fn to_value(&self) -> Value {
        json!({
            "entries": self.entries.iter().map(HistoryEntry::to_value).collect::<Vec<_>>()
        })
    }

    /// Records one settled visit. A repeat of `(url, profile)` updates its row
    /// and moves it to the front; a real title upgrades a placeholder.
    pub fn record(
        &mut self,
        url: &str,
        title: &str,
        profile: Option<&EngineProfileID>,
        at: f64,
    ) -> bool {
        if !Self::is_recordable(url) {
            return false;
        }
        if let Some(index) = self
            .entries
            .iter()
            .position(|entry| entry.url == url && entry.profile_id.as_ref() == profile)
        {
            let mut existing = self.entries.remove(index);
            existing.visited_at = at;
            existing.visit_count += 1;
            if !title.is_empty() {
                existing.title = title.to_owned();
            }
            self.entries.insert(0, existing);
            return true;
        }
        self.entries.insert(
            0,
            HistoryEntry {
                id: fresh_id(at),
                url: url.to_owned(),
                title: title.to_owned(),
                visited_at: at,
                visit_count: 1,
                profile_id: profile.cloned(),
                extra: Map::new(),
            },
        );
        if self.entries.len() > self.limit {
            self.entries.truncate(self.limit);
        }
        true
    }

    pub fn remove_all(&mut self) {
        self.entries.clear();
    }

    /// Removes one row by identity, for a Library row action.
    pub fn remove_id(&mut self, id: &str) -> bool {
        let before = self.entries.len();
        self.entries.retain(|entry| entry.id != id);
        before != self.entries.len()
    }

    /// Drops one profile's rows; deleting a profile must not leave its visits
    /// readable through another surface.
    pub fn remove_profile(&mut self, profile: &EngineProfileID) -> usize {
        let before = self.entries.len();
        self.entries
            .retain(|entry| entry.profile_id.as_ref() != Some(profile));
        before - self.entries.len()
    }

    /// The person's view: every attributed and unattributed row, newest first.
    pub fn recent(&self, limit: usize) -> Vec<&HistoryEntry> {
        self.entries.iter().take(limit).collect()
    }

    /// One profile's rows only. Unattributed rows belong to nobody.
    pub fn recent_in_profile(&self, profile: &EngineProfileID, limit: usize) -> Vec<&HistoryEntry> {
        self.entries
            .iter()
            .filter(|entry| entry.profile_id.as_ref() == Some(profile))
            .take(limit)
            .collect()
    }

    pub fn search(&self, query: &str, limit: usize) -> Vec<&HistoryEntry> {
        Self::match_entries(self.entries.iter(), query, limit)
    }

    pub fn search_in_profile(
        &self,
        profile: &EngineProfileID,
        query: &str,
        limit: usize,
    ) -> Vec<&HistoryEntry> {
        Self::match_entries(
            self.entries
                .iter()
                .filter(|entry| entry.profile_id.as_ref() == Some(profile)),
            query,
            limit,
        )
    }

    /// The ranking both forms share: a title hit outranks an address hit, and
    /// recency breaks ties.
    fn match_entries<'a>(
        entries: impl Iterator<Item = &'a HistoryEntry>,
        query: &str,
        limit: usize,
    ) -> Vec<&'a HistoryEntry> {
        let needle = query.trim().to_lowercase();
        if needle.is_empty() {
            return entries.take(limit).collect();
        }
        let mut hits = entries
            .filter_map(|entry| {
                let title = entry.title.to_lowercase();
                let url = entry.url.to_lowercase();
                let score = if title.starts_with(&needle) {
                    400
                } else if title.contains(&needle) {
                    300
                } else if url.starts_with(&needle) {
                    200
                } else if url.contains(&needle) {
                    100
                } else {
                    return None;
                };
                Some((score, entry))
            })
            .collect::<Vec<_>>();
        // Stable sort keeps newest-first order inside one score band.
        hits.sort_by(|a, b| b.0.cmp(&a.0));
        hits.into_iter()
            .take(limit)
            .map(|(_, entry)| entry)
            .collect()
    }

    /// Only `http(s)` addresses with a host are pages someone visited.
    pub fn is_recordable(url: &str) -> bool {
        let Ok(parsed) = url::Url::parse(url) else {
            return false;
        };
        matches!(parsed.scheme().to_lowercase().as_str(), "http" | "https")
            && parsed.host_str().is_some_and(|host| !host.is_empty())
    }
}

fn fresh_id(at: f64) -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or_default();
    format!("{nanos:x}-{at:.0}")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn profile(id: &str) -> EngineProfileID {
        EngineProfileID::new(id)
    }

    fn history() -> History {
        let mut history = History::new(10);
        history.record("https://a.example/", "Alpha", Some(&profile("pf_a")), 10.0);
        history.record("https://b.example/", "Beta", Some(&profile("pf_b")), 20.0);
        history.record(
            "https://a.example/two",
            "Alpha two",
            Some(&profile("pf_a")),
            30.0,
        );
        history
    }

    #[test]
    fn a_revisit_updates_its_row_and_moves_to_the_front() {
        let mut history = history();
        assert!(history.record("https://a.example/", "Alpha", Some(&profile("pf_a")), 40.0));
        assert_eq!(history.len(), 3);
        assert_eq!(history.entries()[0].url, "https://a.example/");
        assert_eq!(history.entries()[0].visit_count, 2);
        assert_eq!(history.entries()[0].visited_at, 40.0);
    }

    #[test]
    fn the_same_url_in_two_profiles_is_two_facts() {
        let mut history = History::new(10);
        history.record("https://a.example/", "A", Some(&profile("pf_a")), 1.0);
        history.record("https://a.example/", "A", Some(&profile("pf_b")), 2.0);
        assert_eq!(history.len(), 2);
        assert_eq!(history.recent_in_profile(&profile("pf_a"), 10).len(), 1);
        assert_eq!(history.recent_in_profile(&profile("pf_b"), 10).len(), 1);
    }

    #[test]
    fn a_scoped_reader_never_sees_unattributed_or_foreign_rows() {
        let mut history = history();
        history.record("https://unowned.example/", "Unowned", None, 50.0);
        let recent = history.recent_in_profile(&profile("pf_a"), 10);
        assert_eq!(recent.len(), 2);
        assert!(recent
            .iter()
            .all(|entry| entry.profile_id == Some(profile("pf_a"))));
    }

    #[test]
    fn only_navigable_http_pages_are_recorded() {
        for url in [
            "about:blank",
            "file:///tmp/a.html",
            "javascript:1",
            "https://",
        ] {
            assert!(!History::is_recordable(url), "{url} should not be recorded");
        }
        assert!(History::is_recordable("https://example.test/path"));
        assert!(History::is_recordable("http://127.0.0.1:8080/"));
    }

    #[test]
    fn title_hits_outrank_address_hits() {
        let mut history = History::new(10);
        history.record(
            "https://example.test/alpha",
            "Nothing",
            Some(&profile("pf_a")),
            1.0,
        );
        history.record(
            "https://other.test/",
            "Alpha page",
            Some(&profile("pf_a")),
            2.0,
        );
        let hits = history.search_in_profile(&profile("pf_a"), "alpha", 10);
        assert_eq!(hits[0].title, "Alpha page");
    }

    #[test]
    fn a_snapshot_round_trips_and_sorts_newest_first() {
        let history = history();
        let value = history.to_value();
        let restored = History::from_value(&value, 10).unwrap();
        assert_eq!(restored.entries()[0].url, "https://a.example/two");
        assert_eq!(restored.to_value(), value);
    }

    #[test]
    fn removing_a_profile_drops_only_its_rows() {
        let mut history = history();
        let removed = history.remove_profile(&profile("pf_a"));
        assert_eq!(removed, 2);
        assert_eq!(history.recent(10).len(), 1);
        assert_eq!(history.entries()[0].profile_id, Some(profile("pf_b")));
    }

    #[test]
    fn the_limit_is_enforced_and_survives_load() {
        let mut history = History::new(2);
        history.record("https://a.example/", "A", None, 1.0);
        history.record("https://b.example/", "B", None, 2.0);
        history.record("https://c.example/", "C", None, 3.0);
        assert_eq!(history.len(), 2);
        let loaded = History::from_value(&history.to_value(), 2).unwrap();
        assert_eq!(loaded.len(), 2);
        assert_eq!(loaded.entries()[0].url, "https://c.example/");
    }

    #[test]
    fn unported_fields_survive_a_round_trip() {
        let value = json!({
            "entries": [{
                "id": "e1",
                "url": "https://a.example/",
                "title": "A",
                "visitedAt": 5.0,
                "visitCount": 1,
                "profileID": {"rawValue": "pf_a"},
                "futureField": {"kept": true}
            }]
        });
        let history = History::from_value(&value, 10).unwrap();
        assert_eq!(history.to_value(), value);
    }
}

// MARK: - File store

use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

#[derive(Debug)]
pub enum HistoryStoreError {
    Io { path: PathBuf, source: io::Error },
    UnsafePath(PathBuf),
}

impl std::fmt::Display for HistoryStoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io { path, source } => write!(f, "{}: {source}", path.display()),
            Self::UnsafePath(path) => {
                write!(
                    f,
                    "refusing symlink or non-file history path: {}",
                    path.display()
                )
            }
        }
    }
}

impl std::error::Error for HistoryStoreError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io { source, .. } => Some(source),
            Self::UnsafePath(_) => None,
        }
    }
}

/// One write path for `history.json`. History is convenience state, not a
/// source of truth: a malformed file is moved aside and an empty log starts,
/// where the workspace store refuses instead.
pub struct HistoryFileStore {
    path: PathBuf,
}

impl HistoryFileStore {
    pub fn acquire(path: impl Into<PathBuf>) -> Result<Self, HistoryStoreError> {
        let path = path.into();
        if let Ok(meta) = fs::symlink_metadata(&path) {
            if meta.file_type().is_symlink() || !meta.is_file() {
                return Err(HistoryStoreError::UnsafePath(path));
            }
        }
        Ok(Self { path })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn load(&self, limit: usize) -> Result<History, HistoryStoreError> {
        let bytes = match fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(History::new(limit));
            }
            Err(source) => {
                return Err(HistoryStoreError::Io {
                    path: self.path.clone(),
                    source,
                });
            }
        };
        let value = serde_json::from_slice::<Value>(&bytes).ok();
        match value.and_then(|value| History::from_value(&value, limit).ok()) {
            Some(history) => Ok(history),
            None => {
                // Preserve the evidence instead of silently deleting it.
                let corrupt = self.path.with_extension(format!(
                    "json.corrupt-{}",
                    TEMP_SEQUENCE.fetch_add(1, Ordering::SeqCst)
                ));
                let _ = fs::rename(&self.path, &corrupt);
                Ok(History::new(limit))
            }
        }
    }

    pub fn save(&self, history: &History) -> Result<(), HistoryStoreError> {
        let Some(parent) = self.path.parent() else {
            return Err(HistoryStoreError::UnsafePath(self.path.clone()));
        };
        let bytes =
            serde_json::to_vec(&history.to_value()).map_err(|error| HistoryStoreError::Io {
                path: self.path.clone(),
                source: io::Error::other(error),
            })?;
        let temp = parent.join(format!(
            ".history-{}-{}.tmp",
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
        result.map_err(|source| HistoryStoreError::Io {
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
            "crab-history-{}-{unique}-{}",
            std::process::id(),
            TEMP_DIR_SEQUENCE.fetch_add(1, Ordering::SeqCst)
        ));
        fs::create_dir(&path).unwrap();
        path
    }

    #[test]
    fn a_missing_file_loads_empty_and_a_save_round_trips() {
        let dir = directory();
        let store = HistoryFileStore::acquire(dir.join("history.json")).unwrap();
        let mut history = store.load(10).unwrap();
        assert!(history.is_empty());
        history.record("https://a.example/", "A", None, 1.0);
        store.save(&history).unwrap();
        let loaded = store.load(10).unwrap();
        assert_eq!(loaded.len(), 1);
        assert_eq!(loaded.entries()[0].url, "https://a.example/");
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_malformed_file_is_preserved_and_replaced_by_an_empty_log() {
        let dir = directory();
        let path = dir.join("history.json");
        fs::write(&path, b"{not json").unwrap();
        let store = HistoryFileStore::acquire(&path).unwrap();
        let history = store.load(10).unwrap();
        assert!(history.is_empty());
        assert!(!path.exists());
        let preserved = fs::read_dir(&dir)
            .unwrap()
            .filter_map(Result::ok)
            .any(|entry| entry.file_name().to_string_lossy().contains(".corrupt-"));
        assert!(preserved);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_symlinked_history_path_is_refused() {
        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            let dir = directory();
            let real = dir.join("real.json");
            fs::write(&real, b"{}").unwrap();
            let link = dir.join("history.json");
            symlink(&real, &link).unwrap();
            assert!(matches!(
                HistoryFileStore::acquire(&link),
                Err(HistoryStoreError::UnsafePath(_))
            ));
            fs::remove_dir_all(dir).unwrap();
        }
    }
}
