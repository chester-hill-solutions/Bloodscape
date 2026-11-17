//! Durable saved pages with per-profile attribution.
//!
//! A bookmark is not a favourite tab: it survives the tab closing and belongs
//! to no space. Identity is the URL itself — re-saving updates the title and
//! attribution without duplicating or reordering — and only navigable pages can
//! be saved. A profile-scoped reader never returns unattributed or foreign rows.

use crate::history::History;
use crate::model::EngineProfileID;
use serde_json::{json, Map, Value};

pub const DEFAULT_BOOKMARK_LIMIT: usize = 5_000;

#[derive(Clone, Debug, PartialEq)]
pub struct Bookmark {
    pub id: String,
    pub url: String,
    pub title: String,
    /// Seconds since 2001-01-01 UTC, matching the shipped store.
    pub created_at: f64,
    pub profile_id: Option<EngineProfileID>,
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum BookmarkError {
    Malformed(String),
}

impl std::fmt::Display for BookmarkError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Malformed(message) => write!(f, "invalid bookmarks: {message}"),
        }
    }
}

impl std::error::Error for BookmarkError {}

impl Bookmark {
    fn from_value(value: &Value) -> Result<Self, BookmarkError> {
        let object = value
            .as_object()
            .ok_or_else(|| BookmarkError::Malformed("bookmark is not an object".into()))?;
        let url = object
            .get("url")
            .and_then(Value::as_str)
            .ok_or_else(|| BookmarkError::Malformed("bookmark has no url".into()))?;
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
        let created_at = object
            .get("createdAt")
            .and_then(Value::as_f64)
            .unwrap_or_default();
        let profile_id = object
            .get("profileID")
            .and_then(|id| id.get("rawValue"))
            .and_then(Value::as_str)
            .map(EngineProfileID::new);
        let mut extra = object.clone();
        for field in ["id", "url", "title", "createdAt", "profileID"] {
            extra.remove(field);
        }
        Ok(Self {
            id,
            url: url.to_owned(),
            title,
            created_at,
            profile_id,
            extra,
        })
    }

    fn to_value(&self) -> Value {
        let mut object = self.extra.clone();
        object.insert("id".into(), json!(self.id));
        object.insert("url".into(), json!(self.url));
        object.insert("title".into(), json!(self.title));
        object.insert("createdAt".into(), json!(self.created_at));
        if let Some(profile) = &self.profile_id {
            object.insert("profileID".into(), json!({ "rawValue": profile.as_str() }));
        }
        Value::Object(object)
    }

    /// What the person sees when a page had no title.
    pub fn display_title(&self) -> String {
        if self.title.is_empty() {
            url::Url::parse(&self.url)
                .ok()
                .and_then(|url| url.host_str().map(str::to_owned))
                .unwrap_or_else(|| self.url.clone())
        } else {
            self.title.clone()
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Bookmarks {
    limit: usize,
    bookmarks: Vec<Bookmark>,
}

impl Default for Bookmarks {
    fn default() -> Self {
        Self::new(DEFAULT_BOOKMARK_LIMIT)
    }
}

impl Bookmarks {
    pub fn new(limit: usize) -> Self {
        Self {
            limit,
            bookmarks: Vec::new(),
        }
    }

    pub fn entries(&self) -> &[Bookmark] {
        &self.bookmarks
    }

    pub fn len(&self) -> usize {
        self.bookmarks.len()
    }

    pub fn is_empty(&self) -> bool {
        self.bookmarks.is_empty()
    }

    pub fn from_value(value: &Value, limit: usize) -> Result<Self, BookmarkError> {
        let entries = value
            .get("bookmarks")
            .and_then(Value::as_array)
            .ok_or_else(|| BookmarkError::Malformed("snapshot has no bookmarks array".into()))?;
        let mut parsed = Vec::with_capacity(entries.len());
        for entry in entries {
            if let Ok(bookmark) = Bookmark::from_value(entry) {
                parsed.push(bookmark);
            }
        }
        parsed.sort_by(|a, b| {
            b.created_at
                .partial_cmp(&a.created_at)
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        parsed.truncate(limit);
        Ok(Self {
            limit,
            bookmarks: parsed,
        })
    }

    pub fn to_value(&self) -> Value {
        json!({
            "bookmarks": self.bookmarks.iter().map(Bookmark::to_value).collect::<Vec<_>>()
        })
    }

    /// Saves a URL. A repeat updates the title and attribution in place: the
    /// bookmark's identity is the URL, and its save time stays the original.
    pub fn add(
        &mut self,
        url: &str,
        title: &str,
        profile: Option<&EngineProfileID>,
        at: f64,
    ) -> bool {
        if !Self::is_bookmarkable(url) {
            return false;
        }
        if let Some(existing) = self
            .bookmarks
            .iter_mut()
            .find(|bookmark| bookmark.url == url)
        {
            if !title.is_empty() {
                existing.title = title.to_owned();
            }
            if profile.is_some() {
                existing.profile_id = profile.cloned();
            }
            return true;
        }
        self.bookmarks.insert(
            0,
            Bookmark {
                id: fresh_id(at),
                url: url.to_owned(),
                title: title.to_owned(),
                created_at: at,
                profile_id: profile.cloned(),
                extra: Map::new(),
            },
        );
        if self.bookmarks.len() > self.limit {
            self.bookmarks.truncate(self.limit);
        }
        true
    }

    pub fn remove_url(&mut self, url: &str) -> bool {
        let before = self.bookmarks.len();
        self.bookmarks.retain(|bookmark| bookmark.url != url);
        before != self.bookmarks.len()
    }

    pub fn remove_id(&mut self, id: &str) -> bool {
        let before = self.bookmarks.len();
        self.bookmarks.retain(|bookmark| bookmark.id != id);
        before != self.bookmarks.len()
    }

    pub fn remove_all(&mut self) {
        self.bookmarks.clear();
    }

    /// Deleting a profile must not leave its saved pages readable elsewhere.
    pub fn remove_profile(&mut self, profile: &EngineProfileID) -> usize {
        let before = self.bookmarks.len();
        self.bookmarks
            .retain(|bookmark| bookmark.profile_id.as_ref() != Some(profile));
        before - self.bookmarks.len()
    }

    pub fn contains(&self, url: &str) -> bool {
        self.bookmarks.iter().any(|bookmark| bookmark.url == url)
    }

    pub fn recent(&self, limit: usize) -> Vec<&Bookmark> {
        self.bookmarks.iter().take(limit).collect()
    }

    pub fn recent_in_profile(&self, profile: &EngineProfileID, limit: usize) -> Vec<&Bookmark> {
        self.bookmarks
            .iter()
            .filter(|bookmark| bookmark.profile_id.as_ref() == Some(profile))
            .take(limit)
            .collect()
    }

    pub fn search(&self, query: &str, limit: usize) -> Vec<&Bookmark> {
        Self::match_entries(self.bookmarks.iter(), query, limit)
    }

    pub fn search_in_profile(
        &self,
        profile: &EngineProfileID,
        query: &str,
        limit: usize,
    ) -> Vec<&Bookmark> {
        Self::match_entries(
            self.bookmarks
                .iter()
                .filter(|bookmark| bookmark.profile_id.as_ref() == Some(profile)),
            query,
            limit,
        )
    }

    fn match_entries<'a>(
        entries: impl Iterator<Item = &'a Bookmark>,
        query: &str,
        limit: usize,
    ) -> Vec<&'a Bookmark> {
        let needle = query.trim().to_lowercase();
        if needle.is_empty() {
            return entries.take(limit).collect();
        }
        let mut hits = entries
            .filter(|bookmark| {
                bookmark.title.to_lowercase().contains(&needle)
                    || bookmark.url.to_lowercase().contains(&needle)
            })
            .collect::<Vec<_>>();
        hits.truncate(limit);
        hits
    }

    /// Same rule as history: an `http(s)` address with a host is a page someone
    /// can return to.
    pub fn is_bookmarkable(url: &str) -> bool {
        History::is_recordable(url)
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

    fn bookmarks() -> Bookmarks {
        let mut store = Bookmarks::new(10);
        store.add("https://a.example/", "Alpha", Some(&profile("pf_a")), 10.0);
        store.add("https://b.example/", "Beta", Some(&profile("pf_b")), 20.0);
        store
    }

    #[test]
    fn a_repeat_updates_in_place_without_duplicating_or_reordering() {
        let mut store = bookmarks();
        assert!(store.add("https://b.example/", "Beta two", None, 30.0));
        assert_eq!(store.len(), 2);
        assert_eq!(store.entries()[0].url, "https://b.example/");
        assert_eq!(store.entries()[0].title, "Beta two");
        assert_eq!(store.entries()[0].created_at, 20.0);
    }

    #[test]
    fn adding_with_a_profile_reattributes_and_without_keeps_it() {
        let mut store = bookmarks();
        assert!(store.add("https://a.example/", "", Some(&profile("pf_b")), 30.0));
        assert_eq!(store.entries()[0].profile_id, Some(profile("pf_b")));
        assert!(store.add("https://a.example/", "", None, 40.0));
        assert_eq!(store.entries()[0].profile_id, Some(profile("pf_b")));
    }

    #[test]
    fn only_navigable_http_pages_are_bookmarkable() {
        for url in [
            "about:blank",
            "file:///tmp/a.html",
            "javascript:1",
            "https://",
        ] {
            assert!(!Bookmarks::is_bookmarkable(url), "{url} should be refused");
        }
        assert!(Bookmarks::is_bookmarkable("https://example.test/"));
    }

    #[test]
    fn a_scoped_reader_sees_only_its_own_rows() {
        let mut store = bookmarks();
        store.add("https://unowned.example/", "Unowned", None, 30.0);
        let mine = store.recent_in_profile(&profile("pf_a"), 10);
        assert_eq!(mine.len(), 1);
        assert_eq!(mine[0].url, "https://a.example/");
    }

    #[test]
    fn removing_by_url_id_and_profile_work_independently() {
        let mut store = bookmarks();
        assert!(store.remove_url("https://a.example/"));
        assert!(!store.remove_url("https://a.example/"));
        let id = store.entries()[0].id.clone();
        assert!(store.remove_id(&id));
        assert!(store.is_empty());

        let mut store = bookmarks();
        assert_eq!(store.remove_profile(&profile("pf_a")), 1);
        assert_eq!(store.len(), 1);
    }

    #[test]
    fn a_snapshot_round_trips_and_preserves_unknown_fields() {
        let value = json!({
            "bookmarks": [{
                "id": "b1",
                "url": "https://a.example/",
                "title": "Alpha",
                "createdAt": 5.0,
                "profileID": {"rawValue": "pf_a"},
                "futureField": {"kept": true}
            }]
        });
        let store = Bookmarks::from_value(&value, 10).unwrap();
        assert_eq!(store.to_value(), value);
        assert_eq!(store.entries()[0].display_title(), "Alpha");
    }

    #[test]
    fn the_limit_is_enforced() {
        let mut store = Bookmarks::new(2);
        store.add("https://a.example/", "A", None, 1.0);
        store.add("https://b.example/", "B", None, 2.0);
        store.add("https://c.example/", "C", None, 3.0);
        assert_eq!(store.len(), 2);
        assert_eq!(store.entries()[0].url, "https://c.example/");
    }
}

// MARK: - File store

use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

static TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

#[derive(Debug)]
pub enum BookmarkStoreError {
    Io {
        path: PathBuf,
        source: io::Error,
    },
    UnsafePath(PathBuf),
    /// The original file could not be preserved, so writing would risk
    /// destroying bookmarks that might still be recoverable by hand.
    WriteBlocked(String),
}

impl std::fmt::Display for BookmarkStoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io { path, source } => write!(f, "{}: {source}", path.display()),
            Self::UnsafePath(path) => {
                write!(
                    f,
                    "refusing symlink or non-file bookmark path: {}",
                    path.display()
                )
            }
            Self::WriteBlocked(message) => f.write_str(message),
        }
    }
}

impl std::error::Error for BookmarkStoreError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io { source, .. } => Some(source),
            _ => None,
        }
    }
}

/// One write path for `bookmarks.json`. An unreadable file is moved aside so the
/// original survives; if that move fails, writes stay blocked rather than
/// overwriting evidence.
pub struct BookmarksFileStore {
    path: PathBuf,
    blocked: Option<String>,
    warning: Option<String>,
}

impl BookmarksFileStore {
    pub fn acquire(path: impl Into<PathBuf>) -> Result<Self, BookmarkStoreError> {
        let path = path.into();
        if let Ok(meta) = fs::symlink_metadata(&path) {
            if meta.file_type().is_symlink() || !meta.is_file() {
                return Err(BookmarkStoreError::UnsafePath(path));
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

    /// What the person should know about the load, when it was not clean.
    pub fn warning(&self) -> Option<&str> {
        self.warning.as_deref()
    }

    pub fn load(&mut self, limit: usize) -> Result<Bookmarks, BookmarkStoreError> {
        let bytes = match fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(Bookmarks::new(limit));
            }
            Err(source) => {
                let message = format!(
                    "Saved bookmarks could not be read. The original is unchanged; new bookmarks cannot be saved ({source})."
                );
                self.blocked = Some(message.clone());
                self.warning = Some(message);
                return Ok(Bookmarks::new(limit));
            }
        };
        let parsed = serde_json::from_slice::<Value>(&bytes)
            .ok()
            .and_then(|value| Bookmarks::from_value(&value, limit).ok());
        match parsed {
            Some(bookmarks) => Ok(bookmarks),
            None => {
                let corrupt = self.path.with_extension(format!(
                    "json.corrupt-{}",
                    TEMP_SEQUENCE.fetch_add(1, Ordering::SeqCst)
                ));
                match fs::rename(&self.path, &corrupt) {
                    Ok(()) => {
                        self.warning = Some(format!(
                            "Saved bookmarks were unreadable and kept at {}; an empty list starts here.",
                            corrupt.display()
                        ));
                        Ok(Bookmarks::new(limit))
                    }
                    Err(error) => {
                        let message = format!(
                            "Saved bookmarks were unreadable and could not be preserved ({error}); new bookmarks cannot be saved."
                        );
                        self.blocked = Some(message.clone());
                        self.warning = Some(message);
                        Ok(Bookmarks::new(limit))
                    }
                }
            }
        }
    }

    pub fn save(&self, bookmarks: &Bookmarks) -> Result<(), BookmarkStoreError> {
        if let Some(message) = &self.blocked {
            return Err(BookmarkStoreError::WriteBlocked(message.clone()));
        }
        let Some(parent) = self.path.parent() else {
            return Err(BookmarkStoreError::UnsafePath(self.path.clone()));
        };
        let bytes =
            serde_json::to_vec(&bookmarks.to_value()).map_err(|error| BookmarkStoreError::Io {
                path: self.path.clone(),
                source: io::Error::other(error),
            })?;
        let temp = parent.join(format!(
            ".bookmarks-{}-{}.tmp",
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
        result.map_err(|source| BookmarkStoreError::Io {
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
            "crab-bookmarks-{}-{unique}-{}",
            std::process::id(),
            TEMP_DIR_SEQUENCE.fetch_add(1, Ordering::SeqCst)
        ));
        fs::create_dir(&path).unwrap();
        path
    }

    #[test]
    fn a_missing_file_loads_empty_and_a_save_round_trips() {
        let dir = directory();
        let mut store = BookmarksFileStore::acquire(dir.join("bookmarks.json")).unwrap();
        let mut bookmarks = store.load(10).unwrap();
        assert!(bookmarks.is_empty());
        bookmarks.add("https://a.example/", "A", None, 1.0);
        store.save(&bookmarks).unwrap();
        let loaded = store.load(10).unwrap();
        assert_eq!(loaded.len(), 1);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_malformed_file_is_preserved_and_writing_continues() {
        let dir = directory();
        let path = dir.join("bookmarks.json");
        fs::write(&path, b"{not json").unwrap();
        let mut store = BookmarksFileStore::acquire(&path).unwrap();
        let bookmarks = store.load(10).unwrap();
        assert!(bookmarks.is_empty());
        assert!(store.warning().is_some());
        assert!(!path.exists());
        assert!(fs::read_dir(&dir)
            .unwrap()
            .filter_map(Result::ok)
            .any(|entry| entry.file_name().to_string_lossy().contains(".corrupt-")));
        // Preservation succeeded, so writing is allowed again.
        store.save(&bookmarks).unwrap();
        assert!(path.exists());
        fs::remove_dir_all(dir).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn a_symlinked_path_is_refused() {
        use std::os::unix::fs::symlink;
        let dir = directory();
        let real = dir.join("real.json");
        fs::write(&real, b"{}").unwrap();
        let link = dir.join("bookmarks.json");
        symlink(&real, &link).unwrap();
        assert!(matches!(
            BookmarksFileStore::acquire(&link),
            Err(BookmarkStoreError::UnsafePath(_))
        ));
        fs::remove_dir_all(dir).unwrap();
    }
}
