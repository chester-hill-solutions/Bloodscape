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
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_root() -> PathBuf {
        let unique = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("clock after epoch")
            .as_nanos();
        let path =
            std::env::temp_dir().join(format!("crab-cef-profiles-{}-{unique}", std::process::id()));
        fs::create_dir(&path).expect("create temporary profile root");
        path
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
