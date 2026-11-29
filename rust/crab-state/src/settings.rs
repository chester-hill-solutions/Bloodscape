//! User preferences persisted independently from the workspace document.

use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use url::Url;

// Mirrors omnibox.rs's private default; that module is outside this task's write scope.
const DEFAULT_SEARCH_TEMPLATE: &str = "https://duckduckgo.com/?q=%s";
const MINIMUM_ZOOM: f64 = 0.25;
const MAXIMUM_ZOOM: f64 = 5.0;
static TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Settings {
    pub search_template: String,
    pub default_zoom: f64,
    pub download_dir: Option<String>,
    pub restore_session_on_launch: bool,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            search_template: DEFAULT_SEARCH_TEMPLATE.to_owned(),
            default_zoom: 1.0,
            download_dir: None,
            restore_session_on_launch: true,
            extra: BTreeMap::new(),
        }
    }
}

impl Settings {
    /// Checks user-editable values before persistence or use.
    pub fn validate(&self) -> Result<(), SettingsError> {
        validate_search_template(&self.search_template)?;
        if !self.default_zoom.is_finite()
            || !(MINIMUM_ZOOM..=MAXIMUM_ZOOM).contains(&self.default_zoom)
        {
            return Err(SettingsError::InvalidZoom(self.default_zoom));
        }
        Ok(())
    }

    /// Replaces the search provider only when its template is a usable web URL.
    pub fn set_search_template(
        &mut self,
        template: impl Into<String>,
    ) -> Result<(), SettingsError> {
        let template = template.into();
        validate_search_template(&template)?;
        self.search_template = template;
        Ok(())
    }

    /// Sets the zoom, clamping finite values to the supported range.
    pub fn set_default_zoom(&mut self, zoom: f64) -> Result<(), SettingsError> {
        if !zoom.is_finite() {
            return Err(SettingsError::InvalidZoom(zoom));
        }
        self.default_zoom = zoom.clamp(MINIMUM_ZOOM, MAXIMUM_ZOOM);
        Ok(())
    }
}

fn validate_search_template(template: &str) -> Result<(), SettingsError> {
    if !template.contains("%s") {
        return Err(SettingsError::InvalidSearchTemplate(
            "template must contain %s".into(),
        ));
    }
    let candidate = template.replace("%s", "query");
    let authority = candidate
        .split_once("://")
        .map(|(_, rest)| rest.split(['/', '?', '#']).next().unwrap_or_default())
        .unwrap_or_default();
    if authority.is_empty() {
        return Err(SettingsError::InvalidSearchTemplate(
            "template must include a host".into(),
        ));
    }
    let url = Url::parse(&candidate)
        .map_err(|error| SettingsError::InvalidSearchTemplate(error.to_string()))?;
    if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none_or(str::is_empty) {
        return Err(SettingsError::InvalidSearchTemplate(
            "template must use http:// or https:// and include a host".into(),
        ));
    }
    Ok(())
}

#[derive(Debug)]
pub enum SettingsError {
    InvalidSearchTemplate(String),
    InvalidZoom(f64),
    Io { path: PathBuf, source: io::Error },
    UnsafePath(PathBuf),
    WriteBlocked(String),
}

impl std::fmt::Display for SettingsError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidSearchTemplate(message) => {
                write!(f, "invalid search template: {message}")
            }
            Self::InvalidZoom(zoom) => write!(f, "default zoom {zoom} is outside 0.25..=5.0"),
            Self::Io { path, source } => write!(f, "{}: {source}", path.display()),
            Self::UnsafePath(path) => {
                write!(
                    f,
                    "refusing symlink or non-file settings path: {}",
                    path.display()
                )
            }
            Self::WriteBlocked(message) => f.write_str(message),
        }
    }
}

impl std::error::Error for SettingsError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io { source, .. } => Some(source),
            _ => None,
        }
    }
}

/// A single settings file path with atomic replacement and preserve-or-block
/// handling for unreadable settings.
pub struct SettingsFileStore {
    path: PathBuf,
    blocked: Option<String>,
    warning: Option<String>,
}

impl SettingsFileStore {
    pub fn acquire(path: impl Into<PathBuf>) -> Result<Self, SettingsError> {
        let path = path.into();
        ensure_regular_or_missing(&path)?;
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

    pub fn load(&mut self) -> Result<Settings, SettingsError> {
        ensure_regular_or_missing(&self.path)?;
        let bytes = match fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(Settings::default());
            }
            Err(source) => {
                let message = format!(
                    "Settings could not be read. The original is unchanged; settings cannot be saved ({source})."
                );
                self.blocked = Some(message.clone());
                self.warning = Some(message);
                return Ok(Settings::default());
            }
        };

        let parsed = serde_json::from_slice::<Settings>(&bytes)
            .ok()
            .filter(|settings| settings.validate().is_ok());
        match parsed {
            Some(settings) => Ok(settings),
            None => {
                let corrupt = self.path.with_extension(format!(
                    "json.corrupt-{}-{}",
                    std::process::id(),
                    TEMP_SEQUENCE.fetch_add(1, Ordering::SeqCst)
                ));
                match fs::rename(&self.path, &corrupt) {
                    Ok(()) => {
                        self.warning = Some(format!(
                            "Settings were invalid and preserved at {}.",
                            corrupt.display()
                        ));
                        Ok(Settings::default())
                    }
                    Err(error) => {
                        let message = format!(
                            "Settings were invalid and could not be preserved ({error}); settings cannot be saved."
                        );
                        self.blocked = Some(message.clone());
                        self.warning = Some(message);
                        Ok(Settings::default())
                    }
                }
            }
        }
    }

    pub fn save(&self, settings: &Settings) -> Result<(), SettingsError> {
        if let Some(message) = &self.blocked {
            return Err(SettingsError::WriteBlocked(message.clone()));
        }
        settings.validate()?;
        ensure_regular_or_missing(&self.path)?;
        let parent = parent_directory(&self.path)?;
        let bytes = serde_json::to_vec_pretty(settings).map_err(|error| SettingsError::Io {
            path: self.path.clone(),
            source: io::Error::other(error),
        })?;

        let (temp_path, mut file) = create_temp_file(parent, &self.path)?;
        let result = (|| {
            file.write_all(&bytes)
                .map_err(|source| io_error(&temp_path, source))?;
            file.sync_all()
                .map_err(|source| io_error(&temp_path, source))?;
            drop(file);
            fs::rename(&temp_path, &self.path).map_err(|source| io_error(&self.path, source))?;
            fs::File::open(parent)
                .and_then(|directory| directory.sync_all())
                .map_err(|source| io_error(parent, source))?;
            Ok(())
        })();
        if result.is_err() && temp_path.exists() {
            let _ = fs::remove_file(&temp_path);
        }
        result
    }
}

fn ensure_regular_or_missing(path: &Path) -> Result<(), SettingsError> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_symlink() || !metadata.is_file() => {
            Err(SettingsError::UnsafePath(path.to_path_buf()))
        }
        Ok(_) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(source) => Err(io_error(path, source)),
    }
}

fn parent_directory(path: &Path) -> Result<&Path, SettingsError> {
    path.parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .or(Some(Path::new(".")))
        .ok_or_else(|| SettingsError::UnsafePath(path.to_path_buf()))
}

fn create_temp_file(path: &Path, target: &Path) -> Result<(PathBuf, fs::File), SettingsError> {
    for _ in 0..64 {
        let temp = path.join(format!(
            ".settings-{}-{}.tmp",
            std::process::id(),
            TEMP_SEQUENCE.fetch_add(1, Ordering::Relaxed)
        ));
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        match options.open(&temp) {
            Ok(file) => return Ok((temp, file)),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(source) => return Err(io_error(&temp, source)),
        }
    }
    Err(SettingsError::Io {
        path: target.to_path_buf(),
        source: io::Error::new(io::ErrorKind::AlreadyExists, "could not allocate temp file"),
    })
}

fn io_error(path: &Path, source: io::Error) -> SettingsError {
    SettingsError::Io {
        path: path.to_path_buf(),
        source,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicU64;

    static TEST_DIR_SEQUENCE: AtomicU64 = AtomicU64::new(0);

    fn test_dir() -> PathBuf {
        let path = std::env::temp_dir().join(format!(
            "crab-settings-{}-{}",
            std::process::id(),
            TEST_DIR_SEQUENCE.fetch_add(1, Ordering::SeqCst)
        ));
        fs::create_dir(&path).unwrap();
        path
    }

    #[test]
    fn defaults_are_valid_and_match_the_product_defaults() {
        let settings = Settings::default();
        assert_eq!(settings.search_template, DEFAULT_SEARCH_TEMPLATE);
        assert_eq!(settings.default_zoom, 1.0);
        assert_eq!(settings.download_dir, None);
        assert!(settings.restore_session_on_launch);
        settings.validate().unwrap();
    }

    #[test]
    fn unknown_fields_round_trip_losslessly() {
        let input = serde_json::json!({
            "searchTemplate": "https://search.example/?q=%s",
            "defaultZoom": 1.25,
            "downloadDir": "/tmp/downloads",
            "restoreSessionOnLaunch": false,
            "futureSetting": {"nested": [1, "kept", true]}
        });
        let settings: Settings = serde_json::from_value(input.clone()).unwrap();
        assert_eq!(serde_json::to_value(settings).unwrap(), input);
    }

    #[test]
    fn setters_and_validation_reject_invalid_templates_and_zoom() {
        let mut settings = Settings::default();
        for template in [
            "https://search.example/",
            "ftp://search.example/?q=%s",
            "https:///search?q=%s",
            "http:///search?q=%s",
        ] {
            assert!(
                settings.set_search_template(template).is_err(),
                "{template}"
            );
        }
        assert!(settings
            .set_search_template("https://search.example/?q=%s")
            .is_ok());

        settings.default_zoom = f64::NAN;
        assert!(matches!(
            settings.validate(),
            Err(SettingsError::InvalidZoom(_))
        ));
        settings.default_zoom = 0.2;
        assert!(matches!(
            settings.validate(),
            Err(SettingsError::InvalidZoom(_))
        ));
        settings.default_zoom = 5.1;
        assert!(matches!(
            settings.validate(),
            Err(SettingsError::InvalidZoom(_))
        ));
        assert!(settings.set_default_zoom(f64::INFINITY).is_err());
        settings.set_default_zoom(20.0).unwrap();
        assert_eq!(settings.default_zoom, MAXIMUM_ZOOM);
    }

    #[test]
    fn atomic_save_and_load_round_trip_settings() {
        let dir = test_dir();
        let path = dir.join("settings.json");
        let store = SettingsFileStore::acquire(&path).unwrap();
        let mut settings = Settings::default();
        settings
            .set_search_template("https://search.example/?q=%s")
            .unwrap();
        settings.default_zoom = 1.4;
        settings
            .extra
            .insert("futureSetting".into(), serde_json::json!({"kept": true}));
        store.save(&settings).unwrap();
        assert_eq!(
            SettingsFileStore::acquire(&path).unwrap().load().unwrap(),
            settings
        );
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        fs::remove_dir_all(dir).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn a_symlinked_settings_path_is_refused() {
        use std::os::unix::fs::symlink;
        let dir = test_dir();
        let target = dir.join("target.json");
        fs::write(&target, b"{}").unwrap();
        let link = dir.join("settings.json");
        symlink(target, &link).unwrap();
        assert!(matches!(
            SettingsFileStore::acquire(link),
            Err(SettingsError::UnsafePath(_))
        ));
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn corrupt_settings_are_quarantined_and_defaults_are_returned() {
        let dir = test_dir();
        let path = dir.join("settings.json");
        fs::write(&path, b"{not json").unwrap();
        let mut store = SettingsFileStore::acquire(&path).unwrap();
        assert_eq!(store.load().unwrap(), Settings::default());
        assert!(store.warning().is_some());
        assert!(!path.exists());
        assert!(fs::read_dir(&dir)
            .unwrap()
            .filter_map(Result::ok)
            .any(|entry| entry.file_name().to_string_lossy().contains(".corrupt-")));
        store.save(&Settings::default()).unwrap();
        fs::remove_dir_all(dir).unwrap();
    }
}
