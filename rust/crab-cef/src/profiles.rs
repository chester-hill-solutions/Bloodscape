//! Filesystem boundary for persistent, per-profile CEF request contexts.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};

/// Prepare and validate a private CEF cache directory as a direct child of the
/// isolated runtime cache. Chrome's profile manager rejects nested paths.
pub(crate) fn persistent_cache_path(cache_root: &Path, profile_id: &str) -> io::Result<PathBuf> {
    let root_meta = fs::symlink_metadata(cache_root)?;
    if root_meta.file_type().is_symlink() || !root_meta.is_dir() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "CEF cache root is not a real directory",
        ));
    }
    let canonical_root = fs::canonicalize(cache_root)?;
    let profile = cache_root.join(format!("profile-{}", encoded_profile_component(profile_id)));
    create_private_directory(&profile)?;

    let canonical_profile = fs::canonicalize(&profile)?;
    if canonical_profile.parent() != Some(canonical_root.as_path()) {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "CEF profile cache escaped its private profile root",
        ));
    }
    // Keep the exact lexical prefix supplied to CefSettings.root_cache_path;
    // CEF validates the context path as a child of that setting.
    Ok(profile)
}

/// The cache directory for one profile. No validation or creation: callers that
/// touch the filesystem go through [`remove_profile_cache`] or
/// [`persistent_cache_path`].
pub(crate) fn profile_cache_dir(cache_root: &Path, profile_id: &str) -> PathBuf {
    cache_root.join(format!("profile-{}", encoded_profile_component(profile_id)))
}

/// Removes one profile's cache directory. Returns `false` when there is nothing
/// to remove. A symlinked root or profile directory is refused so this can never
/// delete outside the isolated cache.
pub(crate) fn remove_profile_cache(cache_root: &Path, profile_id: &str) -> io::Result<bool> {
    let root_meta = fs::symlink_metadata(cache_root)?;
    if root_meta.file_type().is_symlink() || !root_meta.is_dir() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "CEF cache root is not a real directory",
        ));
    }
    let dir = profile_cache_dir(cache_root, profile_id);
    let meta = match fs::symlink_metadata(&dir) {
        Ok(meta) => meta,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
        Err(error) => return Err(error),
    };
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return Ok(false);
    }
    let canonical_root = fs::canonicalize(cache_root)?;
    let canonical_dir = fs::canonicalize(&dir)?;
    if canonical_dir.parent() != Some(canonical_root.as_path()) {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "profile cache escaped its private profile root",
        ));
    }
    fs::remove_dir_all(&canonical_dir)?;
    Ok(true)
}

/// Removes cache directories no live profile addresses. Run after a successful
/// workspace load, which is the only time the live set is authoritative: a
/// deleted profile's files may still be open while its browser closes, so the
/// next launch is the reliable point to reclaim them.
pub(crate) fn purge_profile_caches(cache_root: &Path, live: &[String]) -> io::Result<Vec<String>> {
    let root_meta = fs::symlink_metadata(cache_root)?;
    if root_meta.file_type().is_symlink() || !root_meta.is_dir() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "CEF cache root is not a real directory",
        ));
    }
    let keep: std::collections::BTreeSet<String> = live
        .iter()
        .filter_map(|id| {
            profile_cache_dir(cache_root, id)
                .file_name()
                .map(|name| name.to_string_lossy().into_owned())
        })
        .collect();
    let canonical_root = fs::canonicalize(cache_root)?;
    let mut removed = Vec::new();
    for entry in fs::read_dir(&canonical_root)? {
        let entry = entry?;
        let name = entry.file_name().to_string_lossy().into_owned();
        if !name.starts_with("profile-") || keep.contains(&name) {
            continue;
        }
        let meta = fs::symlink_metadata(entry.path())?;
        if meta.file_type().is_symlink() || !meta.is_dir() {
            continue;
        }
        let canonical_dir = fs::canonicalize(entry.path())?;
        if canonical_dir.parent() != Some(canonical_root.as_path()) {
            continue;
        }
        fs::remove_dir_all(&canonical_dir)?;
        removed.push(name);
    }
    Ok(removed)
}

fn encoded_profile_component(profile_id: &str) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut encoded = String::with_capacity(profile_id.len() * 2);
    for byte in profile_id.bytes() {
        encoded.push(HEX[(byte >> 4) as usize] as char);
        encoded.push(HEX[(byte & 0x0f) as usize] as char);
    }
    encoded
}

pub(crate) fn cache_path_matches(expected: Option<&Path>, actual: &str) -> bool {
    match expected {
        Some(expected) => matches!(
            (fs::canonicalize(expected), fs::canonicalize(actual)),
            (Ok(expected), Ok(actual)) if expected == actual
        ),
        None => actual.is_empty(),
    }
}

fn create_private_directory(path: &Path) -> io::Result<()> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_symlink() || !metadata.is_dir() => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "CEF profile path contains a symlink or non-directory",
            ));
        }
        Ok(_) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => fs::create_dir(path)?,
        Err(error) => return Err(error),
    }
    #[cfg(unix)]
    fs::set_permissions(path, fs::Permissions::from_mode(0o700))?;
    Ok(())
}

#[cfg(unix)]
use std::os::unix::fs::PermissionsExt;

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{SystemTime, UNIX_EPOCH};

    static TEMP_SEQUENCE: AtomicU64 = AtomicU64::new(0);

    fn temp_root() -> PathBuf {
        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("clock after epoch")
            .as_nanos();
        let path = std::env::temp_dir().join(format!(
            "crab-cef-profiles-{}-{unique}-{}",
            std::process::id(),
            TEMP_SEQUENCE.fetch_add(1, Ordering::SeqCst)
        ));
        fs::create_dir(&path).expect("create temporary profile root");
        path
    }

    #[test]
    fn removing_a_profile_cache_leaves_peers_and_reports_absence() {
        let root = temp_root();
        let doomed = persistent_cache_path(&root, "doomed").unwrap();
        let peer = persistent_cache_path(&root, "peer").unwrap();
        fs::write(doomed.join("Cookies"), b"secret").unwrap();

        assert!(remove_profile_cache(&root, "doomed").unwrap());
        assert!(!doomed.exists());
        assert!(peer.exists());
        assert!(!remove_profile_cache(&root, "doomed").unwrap());
        fs::remove_dir_all(root).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn removing_a_profile_cache_refuses_a_symlinked_directory() {
        use std::os::unix::fs::symlink;
        let root = temp_root();
        let outside = temp_root();
        fs::write(outside.join("keep"), b"data").unwrap();
        let dir = profile_cache_dir(&root, "linked");
        symlink(&outside, &dir).unwrap();
        assert!(!remove_profile_cache(&root, "linked").unwrap());
        assert!(outside.join("keep").exists());
        fs::remove_dir_all(root).unwrap();
        fs::remove_dir_all(outside).unwrap();
    }

    #[test]
    fn purging_removes_only_unaddressed_profile_directories() {
        let root = temp_root();
        let keep = persistent_cache_path(&root, "keep").unwrap();
        let orphan = persistent_cache_path(&root, "orphan").unwrap();
        fs::write(orphan.join("Cookies"), b"secret").unwrap();
        fs::create_dir(root.join("not-a-profile")).unwrap();

        let removed = purge_profile_caches(&root, &["keep".to_owned()]).unwrap();
        assert_eq!(
            removed,
            vec![profile_cache_dir(&root, "orphan")
                .file_name()
                .unwrap()
                .to_string_lossy()
                .into_owned()]
        );
        assert!(keep.exists());
        assert!(!orphan.exists());
        assert!(root.join("not-a-profile").exists());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn persistent_profiles_are_distinct_private_direct_children() {
        let root = temp_root();
        let one = persistent_cache_path(&root, "one").unwrap();
        let two = persistent_cache_path(&root, "two").unwrap();
        let uppercase = persistent_cache_path(&root, "Foo").unwrap();
        let lowercase = persistent_cache_path(&root, "foo").unwrap();
        assert_ne!(one, two);
        assert_ne!(uppercase, lowercase);
        assert_eq!(one.parent(), Some(root.as_path()));
        assert_eq!(two.parent(), Some(root.as_path()));
        assert!(cache_path_matches(Some(&one), one.to_str().unwrap()));
        assert!(cache_path_matches(None, ""));
        assert!(!cache_path_matches(None, one.to_str().unwrap()));
        #[cfg(unix)]
        assert_eq!(
            fs::metadata(&one).unwrap().permissions().mode() & 0o777,
            0o700
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn persistent_cache_path_must_match_the_actual_context_path() {
        let root = temp_root();
        let expected = persistent_cache_path(&root, "profile").unwrap();
        let wrong = root.join("nested");
        fs::create_dir(&wrong).unwrap();
        assert!(cache_path_matches(
            Some(&expected),
            expected.to_str().unwrap()
        ));
        assert!(!cache_path_matches(
            Some(&expected),
            wrong.to_str().unwrap()
        ));
        fs::remove_dir_all(root).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn profile_path_rejects_symlinked_root_and_profile_directory() {
        use std::os::unix::fs::symlink;
        let root = temp_root();
        let elsewhere = temp_root();
        let linked_root = root.join("linked-root");
        symlink(&elsewhere, &linked_root).unwrap();
        assert!(persistent_cache_path(&linked_root, "profile").is_err());

        symlink(
            &elsewhere,
            root.join(format!("profile-{}", encoded_profile_component("profile"))),
        )
        .unwrap();
        assert!(persistent_cache_path(&root, "profile").is_err());
        fs::remove_dir_all(root).unwrap();
        fs::remove_dir_all(elsewhere).unwrap();
    }
}
