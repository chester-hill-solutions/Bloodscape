use url::Url;

/// Classification of a resolved address. The browser applies its navigation
/// allow-list after resolution, so explicit schemes remain explicit here.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AddressKind {
    Url,
    Search,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ResolvedAddress {
    pub url: String,
    pub kind: AddressKind,
}

const DEFAULT_SEARCH_TEMPLATE: &str = "https://duckduckgo.com/?q=%s";
const KNOWN_SCHEMES: &[&str] = &[
    "http",
    "https",
    "file",
    "about",
    "data",
    "blob",
    "mailto",
    "ftp",
    "ws",
    "wss",
    "chrome",
    "chrome-extension",
    "view-source",
    "javascript",
    "cefswift",
    "crab",
];

/// Resolves address-bar input using the current BaseKit omnibox rules.
/// Suggestions, display formatting, and navigation trust policy are separate.
pub fn resolve_address(input: &str) -> Option<ResolvedAddress> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return None;
    }

    if explicit_scheme(trimmed) {
        // Explicit schemes express intent. Keep the original text if parsing
        // rejects it, so downstream policy can reject it without silently
        // redirecting the input to a search engine.
        return Some(ResolvedAddress {
            url: Url::parse(trimmed)
                .map(|url| url.to_string())
                .unwrap_or_else(|_| trimmed.to_owned()),
            kind: AddressKind::Url,
        });
    }

    if trimmed.contains(' ') {
        return search(trimmed);
    }

    if is_loopback(trimmed) {
        if let Some(url) = Url::parse(&format!("http://{trimmed}")).ok() {
            return Some(ResolvedAddress {
                url: url.to_string(),
                kind: AddressKind::Url,
            });
        }
    }

    if looks_like_host(trimmed) {
        if let Some(url) = Url::parse(&format!("https://{trimmed}")).ok() {
            return Some(ResolvedAddress {
                url: url.to_string(),
                kind: AddressKind::Url,
            });
        }
    }

    search(trimmed)
}

fn explicit_scheme(input: &str) -> bool {
    let Some((candidate, after_colon)) = input.split_once(':') else {
        return false;
    };
    if candidate.is_empty()
        || candidate.chars().count() > 20
        || !candidate
            .chars()
            .all(|ch| ch.is_alphanumeric() || matches!(ch, '+' | '-' | '.'))
        || candidate.chars().next().map(|ch| ch.is_alphabetic()) != Some(true)
    {
        return false;
    }
    let scheme = candidate.to_ascii_lowercase();
    after_colon.starts_with('/') || KNOWN_SCHEMES.contains(&scheme.as_str())
}

fn is_loopback(input: &str) -> bool {
    let host = input.split('/').next().unwrap_or(input);
    let name = host.split(':').next().unwrap_or(host);
    name == "localhost" || name == "127.0.0.1" || name == "::1" || name.ends_with(".local")
}

fn looks_like_host(input: &str) -> bool {
    let host = input.split('/').next().unwrap_or(input);
    let name = host.split(':').next().unwrap_or(host);
    if !name.contains('.') || name.starts_with('.') || name.ends_with('.') {
        return false;
    }
    let Some(tld) = name.rsplit('.').next() else {
        return false;
    };
    tld.chars().all(char::is_alphabetic) && !name.contains(' ')
}

fn search(query: &str) -> Option<ResolvedAddress> {
    let encoded = percent_encode_query(query);
    let address = DEFAULT_SEARCH_TEMPLATE.replace("%s", &encoded);
    let url = Url::parse(&address).ok()?;
    Some(ResolvedAddress {
        url: url.to_string(),
        kind: AddressKind::Search,
    })
}

fn percent_encode_query(query: &str) -> String {
    let mut encoded = String::with_capacity(query.len());
    for byte in query.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            encoded.push(byte as char);
        } else {
            use std::fmt::Write;
            let _ = write!(encoded, "%{byte:02X}");
        }
    }
    encoded
}

#[cfg(test)]
mod tests {
    use super::{resolve_address, AddressKind};

    #[test]
    fn mirrors_swift_omnibox_contract_cases() {
        let cases = [
            (
                " https://example.com/a?b=c ",
                "https://example.com/a?b=c",
                AddressKind::Url,
            ),
            ("about:blank", "about:blank", AddressKind::Url),
            ("file:///tmp/x.html", "file:///tmp/x.html", AddressKind::Url),
            ("localhost:3000", "http://localhost:3000/", AddressKind::Url),
            ("127.0.0.1:8080", "http://127.0.0.1:8080/", AddressKind::Url),
            (
                "mybox.local:1234",
                "http://mybox.local:1234/",
                AddressKind::Url,
            ),
            (
                "example.com/a/b?c=d",
                "https://example.com/a/b?c=d",
                AddressKind::Url,
            ),
            (
                "docs.example.co.uk:8443",
                "https://docs.example.co.uk:8443/",
                AddressKind::Url,
            ),
            ("1.2", "https://duckduckgo.com/?q=1.2", AddressKind::Search),
            (
                "how tall is everest",
                "https://duckduckgo.com/?q=how%20tall%20is%20everest",
                AddressKind::Search,
            ),
            (
                "a&b=c",
                "https://duckduckgo.com/?q=a%26b%3Dc",
                AddressKind::Search,
            ),
            (
                "swiftui",
                "https://duckduckgo.com/?q=swiftui",
                AddressKind::Search,
            ),
        ];
        for (input, expected_url, expected_kind) in cases {
            let resolved = resolve_address(input).expect(input);
            assert_eq!(resolved.url, expected_url, "{input}");
            assert_eq!(resolved.kind, expected_kind, "{input}");
        }
    }

    #[test]
    fn explicit_javascript_is_never_reclassified_as_search() {
        let resolved = resolve_address("javascript:alert(1)").unwrap();
        assert_eq!(resolved.kind, AddressKind::Url);
        assert!(resolved.url.starts_with("javascript:"));
        assert_eq!(
            resolve_address("javascript:%%%s").unwrap().kind,
            AddressKind::Url
        );
    }

    #[test]
    fn empty_input_has_no_resolution_and_whitespace_is_trimmed() {
        assert_eq!(resolve_address("  \n\t "), None);
        assert_eq!(
            resolve_address("  example.com  ").unwrap().url,
            "https://example.com/"
        );
    }
}
