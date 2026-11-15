//! Public, secret-free projection of deferred HTTP authentication challenges.

use crate::runtime::{BrowserId, ProfileSpec};

/// Exact identity for one outstanding CEF authentication callback.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct AuthChallengeId(pub u64);

/// Challenge metadata safe to show in a review surface. It never contains
/// credentials and is not retained as browsing history after resolution.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PendingAuthChallenge {
    pub id: AuthChallengeId,
    pub browser_id: BrowserId,
    pub profile: ProfileSpec,
    pub document_version: u64,
    pub origin_url: String,
    pub is_proxy: bool,
    pub host: String,
    pub port: i32,
    pub realm: Option<String>,
    pub scheme: Option<String>,
}

/// One-shot response for a pending challenge. This type intentionally does
/// not implement `Debug`; callers must not log credentials.
pub enum AuthResolution {
    Cancel,
    Provide { username: String, password: String },
}

pub(crate) fn sanitized_origin_url(value: &str) -> Option<String> {
    let (scheme, rest) = value.split_once("://")?;
    if scheme.is_empty()
        || !scheme
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.'))
    {
        return None;
    }
    let authority = rest.split(['/', '?', '#']).next()?;
    let host = authority
        .rsplit_once('@')
        .map_or(authority, |(_, host)| host);
    if host.is_empty() || host.bytes().any(|byte| byte.is_ascii_control()) {
        return None;
    }
    Some(format!(
        "{}://{}",
        scheme.to_ascii_lowercase(),
        host.to_ascii_lowercase()
    ))
}

#[cfg(test)]
mod tests {
    use super::sanitized_origin_url;

    #[test]
    fn projected_auth_origin_drops_userinfo_path_and_query() {
        assert_eq!(
            sanitized_origin_url("HTTPS://user:secret@Example.Test:8443/login?token=hidden"),
            Some("https://example.test:8443".into())
        );
        assert_eq!(sanitized_origin_url("data:text/plain,secret"), None);
        assert_eq!(sanitized_origin_url("https:///path"), None);
    }
}
