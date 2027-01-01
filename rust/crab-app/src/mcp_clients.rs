//! Read-only discovery of local MCP clients.
//!
//! Only the MCP section of a known configuration file is inspected. This module
//! never writes another application's settings and never copies an entry it
//! did not name: neighbouring entries can hold tokens.

use serde_json::Value;
use std::path::{Path, PathBuf};

/// The entry name CrabScape registers under.
pub(super) const ENTRY: &str = "crabscape";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum McpFormat {
    /// A JSON object under this top-level key, mapping entry names to entries.
    Json(&'static str),
    /// `[mcp_servers.<name>]` tables in TOML.
    CodexToml,
}

struct Spec {
    client: &'static str,
    path: &'static [&'static str],
    format: McpFormat,
}

const SPECS: &[Spec] = &[
    Spec {
        client: "OpenCode",
        path: &[".config", "opencode", "opencode.json"],
        format: McpFormat::Json("mcp"),
    },
    Spec {
        client: "OpenCode",
        path: &[".config", "opencode", "opencode.jsonc"],
        format: McpFormat::Json("mcp"),
    },
    Spec {
        client: "Claude Desktop",
        path: &[
            "Library",
            "Application Support",
            "Claude",
            "claude_desktop_config.json",
        ],
        format: McpFormat::Json("mcpServers"),
    },
    Spec {
        client: "Cursor",
        path: &[".cursor", "mcp.json"],
        format: McpFormat::Json("mcpServers"),
    },
    Spec {
        client: "Claude Code",
        path: &[".claude.json"],
        format: McpFormat::Json("mcpServers"),
    },
    Spec {
        client: "VS Code",
        path: &["Library", "Application Support", "Code", "User", "mcp.json"],
        format: McpFormat::Json("servers"),
    },
    Spec {
        client: "Codex",
        path: &[".codex", "config.toml"],
        format: McpFormat::CodexToml,
    },
];

/// One MCP client configuration found on this machine.
pub(super) struct McpClient {
    pub client: &'static str,
    pub path: PathBuf,
    pub format: McpFormat,
    /// Whether an entry already points at `crab-mcp`.
    pub registered: bool,
    /// The entry to add, under this client's own key, ready to copy.
    pub schema: String,
}

/// A completed write: enough to show the change and undo it.
#[derive(Clone, Debug, PartialEq)]
pub(super) struct Registration {
    pub client: &'static str,
    pub path: PathBuf,
    pub backup: PathBuf,
    pub before: Option<Value>,
    pub after: Value,
    section: &'static str,
}

/// The person's home directory.
pub(super) fn home_dir() -> PathBuf {
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default()
}

/// The MCP bridge: beside this executable when a build ships one, else the
/// installed development link, else the bare command.
pub(super) fn bridge_path() -> PathBuf {
    if let Some(sibling) = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(|dir| dir.join("crab-mcp")))
        .filter(|path| path.exists())
    {
        return sibling;
    }
    let installed = home_dir().join(".local/bin/crab-mcp");
    if installed.exists() {
        return installed;
    }
    PathBuf::from("crab-mcp")
}

/// Scan the fixed allowlist under `home`; absent files are skipped.
pub(super) fn scan(home: &Path, bridge: &Path, support: Option<&Path>) -> Vec<McpClient> {
    SPECS
        .iter()
        .filter_map(|spec| {
            let path = spec
                .path
                .iter()
                .fold(home.to_path_buf(), |path, part| path.join(part));
            let text = std::fs::read_to_string(&path).ok()?;
            Some(McpClient {
                client: spec.client,
                path,
                format: spec.format,
                registered: registered(&text, spec.format),
                schema: schema(spec.format, bridge, support),
            })
        })
        .collect()
}

fn registered(text: &str, format: McpFormat) -> bool {
    match format {
        McpFormat::Json(section) => {
            let Some(value) = parse_jsonc(text) else {
                return false;
            };
            value
                .get(section)
                .and_then(Value::as_object)
                .is_some_and(|entries| entries.values().any(entry_points_at_crab))
        }
        McpFormat::CodexToml => codex_registered(text),
    }
}

fn entry_points_at_crab(entry: &Value) -> bool {
    ["command", "args"].iter().any(|field| {
        entry
            .get(field)
            .is_some_and(|value| value_mentions(value, "crab-mcp"))
    })
}

fn value_mentions(value: &Value, needle: &str) -> bool {
    match value {
        Value::String(text) => text.contains(needle),
        Value::Array(items) => items.iter().any(|item| value_mentions(item, needle)),
        _ => false,
    }
}

/// Only the `[mcp_servers.*]` tables count; a comment elsewhere is not a registration.
fn codex_registered(text: &str) -> bool {
    let mut in_mcp = false;
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('[') && trimmed.ends_with(']') {
            in_mcp = trimmed.starts_with("[mcp_servers.");
        } else if in_mcp && !trimmed.starts_with('#') && trimmed.contains("crab-mcp") {
            return true;
        }
    }
    false
}

fn parse_jsonc(text: &str) -> Option<Value> {
    serde_json::from_str(text)
        .ok()
        .or_else(|| serde_json::from_str(&strip_jsonc(text)).ok())
}

/// Remove `//` and `/* */` comments outside strings, then trailing commas.
fn strip_jsonc(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars().peekable();
    let mut in_string = false;
    let mut escaped = false;
    while let Some(ch) = chars.next() {
        if in_string {
            out.push(ch);
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                in_string = false;
            }
            continue;
        }
        match ch {
            '"' => {
                in_string = true;
                out.push(ch);
            }
            '/' if chars.peek() == Some(&'/') => {
                for next in chars.by_ref() {
                    if next == '\n' {
                        out.push('\n');
                        break;
                    }
                }
            }
            '/' if chars.peek() == Some(&'*') => {
                chars.next();
                let mut previous = '\0';
                for next in chars.by_ref() {
                    if previous == '*' && next == '/' {
                        break;
                    }
                    previous = next;
                }
            }
            _ => out.push(ch),
        }
    }
    let chars = out.chars().collect::<Vec<_>>();
    let mut cleaned = String::with_capacity(out.len());
    for (index, ch) in chars.iter().enumerate() {
        if *ch == ',' {
            let next = chars[index + 1..].iter().find(|ch| !ch.is_whitespace());
            if matches!(next, Some('}') | Some(']')) {
                continue;
            }
        }
        cleaned.push(*ch);
    }
    cleaned
}

/// The entry CrabScape registers for this client, without its key wrapper.
fn entry_value(format: McpFormat, bridge: &Path, support: Option<&Path>) -> Value {
    let bridge = bridge.display().to_string();
    let mut args = Vec::new();
    if let Some(support) = support {
        args.push("--support-dir".to_owned());
        args.push(support.display().to_string());
    }
    match format {
        McpFormat::Json(section) => match section {
            "mcp" => serde_json::json!({
                "type": "local",
                "command": std::iter::once(bridge).chain(args).collect::<Vec<_>>(),
                "enabled": true,
            }),
            "servers" => serde_json::json!({
                "type": "stdio",
                "command": bridge,
                "args": args,
            }),
            _ => serde_json::json!({
                "command": bridge,
                "args": args,
            }),
        },
        McpFormat::CodexToml => serde_json::json!({
            "command": bridge,
            "args": args,
        }),
    }
}

fn schema(format: McpFormat, bridge: &Path, support: Option<&Path>) -> String {
    let entry = entry_value(format, bridge, support);
    match format {
        McpFormat::Json(section) => {
            let mut entries = serde_json::Map::new();
            entries.insert(ENTRY.to_owned(), entry);
            let mut root = serde_json::Map::new();
            root.insert(section.to_owned(), Value::Object(entries));
            serde_json::to_string_pretty(&Value::Object(root)).unwrap_or_default()
        }
        McpFormat::CodexToml => {
            let command = entry
                .get("command")
                .and_then(Value::as_str)
                .unwrap_or_default();
            let args = entry
                .get("args")
                .and_then(Value::as_array)
                .map(|args| {
                    args.iter()
                        .filter_map(Value::as_str)
                        .map(|arg| format!("\"{}\"", toml_escape(arg)))
                        .collect::<Vec<_>>()
                        .join(", ")
                })
                .unwrap_or_default();
            format!(
                "[mcp_servers.{ENTRY}]\ncommand = \"{}\"\nargs = [{}]",
                toml_escape(command),
                args
            )
        }
    }
}

fn toml_escape(value: &str) -> String {
    value.replace('\\', "\\\\").replace('"', "\\\"")
}

/// Add CrabScape to one JSON client config after backing up the whole file.
///
/// Only the MCP section gains a member: every other byte, comments included,
/// is preserved, and the updated text is parsed before anything is written.
pub(super) fn register(
    client: &McpClient,
    bridge: &Path,
    support: Option<&Path>,
) -> Result<Registration, String> {
    let McpFormat::Json(section) = client.format else {
        return Err("Registering is only implemented for JSON client configs.".into());
    };
    let text = std::fs::read_to_string(&client.path)
        .map_err(|error| format!("Could not read {}: {error}", client.path.display()))?;
    let parsed = parse_jsonc(&text)
        .ok_or_else(|| format!("{} is not valid JSON.", client.path.display()))?;
    let before = parsed
        .get(section)
        .and_then(Value::as_object)
        .and_then(|entries| entries.get(ENTRY))
        .cloned();
    if before.is_some() {
        return Err(format!(
            "CrabScape is already listed in {}.",
            client.path.display()
        ));
    }
    let after = entry_value(client.format, bridge, support);
    let updated = insert_entry(&text, section, ENTRY, &after)?;
    let verified = parse_jsonc(&updated)
        .ok_or_else(|| "The updated config would not parse; nothing was written.".to_owned())?;
    if verified
        .get(section)
        .and_then(Value::as_object)
        .and_then(|entries| entries.get(ENTRY))
        != Some(&after)
    {
        return Err("The updated config did not contain the entry; nothing was written.".into());
    }
    let backup = backup_path(&client.path);
    std::fs::copy(&client.path, &backup)
        .map_err(|error| format!("Could not back up {}: {error}", client.path.display()))?;
    write_atomic(&client.path, updated.as_bytes())?;
    Ok(Registration {
        client: client.client,
        path: client.path.clone(),
        backup,
        before,
        after,
        section,
    })
}

/// Put the file back, but only while the entry is still exactly what we wrote.
pub(super) fn undo(registration: &Registration) -> Result<(), String> {
    let text = std::fs::read_to_string(&registration.path)
        .map_err(|error| format!("Could not read {}: {error}", registration.path.display()))?;
    let current = parse_jsonc(&text).and_then(|value| {
        value
            .get(registration.section)
            .and_then(Value::as_object)
            .and_then(|entries| entries.get(ENTRY))
            .cloned()
    });
    if current.as_ref() != Some(&registration.after) {
        return Err("The client config changed since registration; not restoring it.".into());
    }
    let backup = std::fs::read(&registration.backup)
        .map_err(|error| format!("Could not read the backup: {error}"))?;
    write_atomic(&registration.path, &backup)
}

fn backup_path(path: &Path) -> PathBuf {
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or_default();
    let name = path
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default();
    path.with_file_name(format!("{name}.bak.crabscape-{stamp}"))
}

/// A same-directory temp file, fsynced and renamed over the target, keeping its
/// permissions. A crash leaves the old file or the new one, never a half write.
fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), String> {
    use std::io::Write;
    let permissions = std::fs::metadata(path).ok().map(|meta| meta.permissions());
    let name = path
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default();
    let temp = path.with_file_name(format!(".{name}.tmp-{}", std::process::id()));
    let mut file = std::fs::File::create(&temp)
        .map_err(|error| format!("Could not write {}: {error}", temp.display()))?;
    file.write_all(bytes)
        .and_then(|()| file.sync_all())
        .map_err(|error| format!("Could not write {}: {error}", temp.display()))?;
    drop(file);
    if let Some(permissions) = permissions {
        let _ = std::fs::set_permissions(&temp, permissions);
    }
    std::fs::rename(&temp, path)
        .map_err(|error| format!("Could not replace {}: {error}", path.display()))
}

/// Insert one member after the MCP section's opening brace.
fn insert_entry(text: &str, section: &str, name: &str, entry: &Value) -> Result<String, String> {
    let (open, key_indent) = find_section_open(text, section)
        .ok_or_else(|| format!("The {section} section is missing from this config."))?;
    let indent = format!("{key_indent}  ");
    let member = pretty_member(name, entry, &indent);
    let empty = text[open + 1..].trim_start().starts_with('}');
    let insertion = if empty {
        format!("\n{indent}{member}\n{key_indent}")
    } else {
        format!("\n{indent}{member},")
    };
    let mut updated = String::with_capacity(text.len() + insertion.len());
    updated.push_str(&text[..=open]);
    updated.push_str(&insertion);
    updated.push_str(&text[open + 1..]);
    Ok(updated)
}

fn pretty_member(name: &str, entry: &Value, indent: &str) -> String {
    let pretty = serde_json::to_string_pretty(entry).unwrap_or_default();
    let mut lines = pretty.lines();
    let mut out = format!("\"{name}\": {}", lines.next().unwrap_or_default());
    for line in lines {
        out.push('\n');
        out.push_str(indent);
        out.push_str(line);
    }
    out
}

/// The byte index of the section object's opening brace, and the indentation
/// of the section key's line.
fn find_section_open(text: &str, section: &str) -> Option<(usize, String)> {
    let bytes = text.as_bytes();
    let mut index = 0;
    let mut depth = 0usize;
    let mut in_string = false;
    let mut escaped = false;
    let mut string_start = 0usize;
    while index < bytes.len() {
        let byte = bytes[index];
        if in_string {
            if escaped {
                escaped = false;
            } else if byte == b'\\' {
                escaped = true;
            } else if byte == b'"' {
                in_string = false;
                if depth == 1 {
                    let key = &text[string_start..index];
                    let mut next = index + 1;
                    while bytes.get(next).is_some_and(u8::is_ascii_whitespace) {
                        next += 1;
                    }
                    if bytes.get(next) == Some(&b':') && key == section {
                        let mut open = next + 1;
                        while bytes.get(open).is_some_and(u8::is_ascii_whitespace) {
                            open += 1;
                        }
                        if bytes.get(open) == Some(&b'{') {
                            let quote = string_start - 1;
                            let line = text[..quote].rfind('\n').map(|at| at + 1).unwrap_or(0);
                            // Only the whitespace between the line's last token and
                            // this key: a root key can follow the opening brace.
                            let prefix = &text[line..quote];
                            let start = prefix
                                .char_indices()
                                .rev()
                                .find(|(_, ch)| !ch.is_whitespace())
                                .map(|(index, ch)| index + ch.len_utf8())
                                .unwrap_or(0);
                            return Some((open, prefix[start..].to_owned()));
                        }
                    }
                }
            }
            index += 1;
            continue;
        }
        match byte {
            b'"' => {
                in_string = true;
                string_start = index + 1;
            }
            b'{' | b'[' => depth += 1,
            b'}' | b']' => depth = depth.saturating_sub(1),
            _ => {}
        }
        index += 1;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    fn temp_dir() -> PathBuf {
        // Parallel tests can share a clock tick. Claim a fresh directory exclusively,
        // including when a previous process with the same PID left a fixture behind.
        static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);
        loop {
            let id = NEXT_TEMP.fetch_add(1, Ordering::Relaxed);
            let root =
                std::env::temp_dir().join(format!("crab-mcp-clients-{}-{id}", std::process::id()));
            match std::fs::create_dir(&root) {
                Ok(()) => return root,
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(e) => panic!("cannot create {}: {e}", root.display()),
            }
        }
    }

    fn write(root: &Path, relative: &str, text: &str) {
        let path = root.join(relative);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    }

    fn report(clients: &[McpClient]) -> String {
        clients
            .iter()
            .map(|client| {
                format!(
                    "{} {} {} {}",
                    client.client,
                    client.path.display(),
                    client.registered,
                    client.schema
                )
            })
            .collect()
    }

    #[test]
    fn every_known_client_schema_is_read_and_recognised() {
        let root = temp_dir();
        write(
            &root,
            ".config/opencode/opencode.json",
            r#"{"mcp":{"crab":{"type":"local","command":["/bin/crab-mcp"]}}}"#,
        );
        write(
            &root,
            ".config/opencode/opencode.jsonc",
            "{\n  // a comment\n  \"mcp\": {\"crab\": {\"type\": \"local\", \"command\": [\"/bin/crab-mcp\"],},},\n}",
        );
        write(
            &root,
            "Library/Application Support/Claude/claude_desktop_config.json",
            r#"{"mcpServers":{"crabscape":{"command":"/bin/crab-mcp"}}}"#,
        );
        write(
            &root,
            ".cursor/mcp.json",
            r#"{"mcpServers":{"crabscape":{"command":"/bin/crab-mcp"}}}"#,
        );
        write(
            &root,
            ".claude.json",
            r#"{"mcpServers":{"crabscape":{"command":"/bin/crab-mcp"}}}"#,
        );
        write(
            &root,
            "Library/Application Support/Code/User/mcp.json",
            r#"{"servers":{"crabscape":{"type":"stdio","command":"/bin/crab-mcp"}}}"#,
        );
        write(
            &root,
            ".codex/config.toml",
            "[mcp_servers.crabscape]\ncommand = \"/bin/crab-mcp\"\n",
        );

        let clients = scan(
            &root,
            Path::new("/App/crab-mcp"),
            Some(Path::new("/Support")),
        );
        assert_eq!(clients.len(), 7);
        assert!(clients.iter().all(|client| client.registered));
        let report = report(&clients);
        assert!(report.contains("\"mcp\""));
        assert!(report.contains("\"type\": \"local\""));
        assert!(report.contains("\"mcpServers\""));
        assert!(report.contains("\"servers\""));
        assert!(report.contains("\"stdio\""));
        assert!(report.contains("[mcp_servers.crabscape]"));
        assert!(report.contains("/App/crab-mcp"));
        assert!(report.contains("--support-dir"));
        assert!(report.contains("/Support"));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn absent_files_are_skipped() {
        let root = temp_dir();
        assert!(scan(&root, Path::new("/bin/crab-mcp"), None).is_empty());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn malformed_files_are_listed_as_unregistered() {
        let root = temp_dir();
        write(&root, ".cursor/mcp.json", "{not json");
        let clients = scan(&root, Path::new("/bin/crab-mcp"), None);
        assert_eq!(clients.len(), 1);
        assert_eq!(clients[0].client, "Cursor");
        assert!(!clients[0].registered);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn neighbouring_entries_and_secrets_never_reach_the_report() {
        let root = temp_dir();
        write(
            &root,
            ".config/opencode/opencode.json",
            r#"{"mcp":{"private":{"headers":{"Authorization":"Bearer sk-do-not-echo"}},"crab":{"type":"local","command":["/bin/crab-mcp"]}}}"#,
        );
        write(
            &root,
            ".codex/config.toml",
            "[mcp_servers.private]\ntoken = \"sk-do-not-echo\"\n[mcp_servers.crabscape]\ncommand = \"/bin/crab-mcp\"\n",
        );
        let clients = scan(&root, Path::new("/bin/crab-mcp"), None);
        let report = report(&clients);
        assert!(clients.iter().all(|client| client.registered));
        assert!(!report.contains("sk-do-not-echo"));
        assert!(!report.contains("Bearer"));
        assert!(!report.contains("private"));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn codex_only_counts_the_mcp_server_tables() {
        let root = temp_dir();
        write(
            &root,
            ".codex/config.toml",
            "[mcp_servers.other]\n# crab-mcp is mentioned here but not registered\ncommand = \"other\"\n",
        );
        let clients = scan(&root, Path::new("/bin/crab-mcp"), None);
        assert_eq!(clients.len(), 1);
        assert!(!clients[0].registered);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_description_that_names_crab_mcp_is_not_a_registration() {
        let root = temp_dir();
        write(
            &root,
            ".cursor/mcp.json",
            r#"{"mcpServers":{"other":{"command":"other","description":"uses crab-mcp"}}}"#,
        );
        let clients = scan(&root, Path::new("/bin/crab-mcp"), None);
        assert_eq!(clients.len(), 1);
        assert!(!clients[0].registered);
        std::fs::remove_dir_all(root).unwrap();
    }

    fn opencode_path(root: &Path) -> PathBuf {
        root.join(".config/opencode/opencode.json")
    }

    fn opencode_client(root: &Path, bridge: &Path) -> McpClient {
        scan(root, bridge, None)
            .into_iter()
            .find(|client| client.client == "OpenCode" && client.path == opencode_path(root))
            .expect("opencode client")
    }

    const REGISTRATION_FIXTURE: &str = r#"{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "private": {"headers": {"Authorization": "Bearer sk-do-not-echo"}},
    "crab": {"type": "local", "command": ["/bin/crab-mcp"]}
  },
  "model": "keep-me"
}
"#;

    #[test]
    fn registration_adds_only_the_mcp_entry_and_keeps_a_backup() {
        let root = temp_dir();
        write(
            &root,
            ".config/opencode/opencode.json",
            REGISTRATION_FIXTURE,
        );
        let bridge = Path::new("/App/crab-mcp");
        let support = Path::new("/Support");
        let client = opencode_client(&root, bridge);
        let registration = register(&client, bridge, Some(support)).unwrap();

        let updated = std::fs::read_to_string(opencode_path(&root)).unwrap();
        assert_eq!(
            std::fs::read_to_string(&registration.backup).unwrap(),
            REGISTRATION_FIXTURE
        );
        assert!(updated.contains("sk-do-not-echo"));
        assert!(updated.contains("keep-me"));
        let before = parse_jsonc(REGISTRATION_FIXTURE).unwrap();
        let after = parse_jsonc(&updated).unwrap();
        assert_eq!(
            after
                .get("mcp")
                .and_then(Value::as_object)
                .and_then(|entries| entries.get(ENTRY))
                .cloned(),
            Some(registration.after.clone())
        );
        let mut without = after.clone();
        without
            .get_mut("mcp")
            .and_then(Value::as_object_mut)
            .unwrap()
            .remove(ENTRY);
        assert_eq!(without, before);

        let entry = registration.after.to_string();
        assert!(entry.contains("/App/crab-mcp"));
        assert!(entry.contains("--support-dir"));
        assert!(entry.contains("/Support"));
        assert!(opencode_client(&root, bridge).registered);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn undo_restores_the_exact_original_bytes() {
        let root = temp_dir();
        write(
            &root,
            ".config/opencode/opencode.json",
            REGISTRATION_FIXTURE,
        );
        let bridge = Path::new("/bin/crab-mcp");
        let client = opencode_client(&root, bridge);
        let registration = register(&client, bridge, None).unwrap();
        undo(&registration).unwrap();
        assert_eq!(
            std::fs::read_to_string(opencode_path(&root)).unwrap(),
            REGISTRATION_FIXTURE
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn undo_refuses_when_the_config_moved_on() {
        let root = temp_dir();
        write(
            &root,
            ".config/opencode/opencode.json",
            REGISTRATION_FIXTURE,
        );
        let bridge = Path::new("/bin/crab-mcp");
        let client = opencode_client(&root, bridge);
        let registration = register(&client, bridge, None).unwrap();
        let changed = std::fs::read_to_string(opencode_path(&root))
            .unwrap()
            .replace("crabscape", "renamed");
        std::fs::write(opencode_path(&root), &changed).unwrap();
        assert!(undo(&registration).is_err());
        assert_eq!(
            std::fs::read_to_string(opencode_path(&root)).unwrap(),
            changed
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn registration_refuses_an_existing_entry_and_a_malformed_file() {
        let root = temp_dir();
        let bridge = Path::new("/bin/crab-mcp");
        write(
            &root,
            ".config/opencode/opencode.json",
            r#"{"mcp":{"crabscape":{"command":"crab-mcp"}}}"#,
        );
        assert!(register(&opencode_client(&root, bridge), bridge, None).is_err());

        write(&root, ".config/opencode/opencode.json", "{not json");
        assert!(register(&opencode_client(&root, bridge), bridge, None).is_err());
        assert_eq!(
            std::fs::read_to_string(opencode_path(&root)).unwrap(),
            "{not json"
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn an_empty_section_gains_a_parseable_entry() {
        let root = temp_dir();
        write(&root, ".config/opencode/opencode.json", "{\"mcp\": {}}");
        let bridge = Path::new("/bin/crab-mcp");
        register(&opencode_client(&root, bridge), bridge, None).unwrap();
        let value = parse_jsonc(&std::fs::read_to_string(opencode_path(&root)).unwrap()).unwrap();
        assert!(value["mcp"][ENTRY].is_object());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn jsonc_registration_keeps_comments() {
        let root = temp_dir();
        write(
            &root,
            ".config/opencode/opencode.jsonc",
            "{\n  // keep this comment\n  \"mcp\": {\n    \"crab\": {\"type\": \"local\", \"command\": [\"/bin/crab-mcp\"]},\n  },\n}",
        );
        let bridge = Path::new("/bin/crab-mcp");
        let client = scan(&root, bridge, None)
            .into_iter()
            .find(|client| client.client == "OpenCode")
            .unwrap();
        register(&client, bridge, None).unwrap();
        let updated = std::fs::read_to_string(&client.path).unwrap();
        assert!(updated.contains("// keep this comment"));
        assert!(parse_jsonc(&updated).unwrap()["mcp"].get(ENTRY).is_some());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn codex_toml_registration_is_refused() {
        let root = temp_dir();
        write(
            &root,
            ".codex/config.toml",
            "[mcp_servers.other]\ncommand = \"other\"\n",
        );
        let bridge = Path::new("/bin/crab-mcp");
        let client = scan(&root, bridge, None)
            .into_iter()
            .find(|client| client.client == "Codex")
            .unwrap();
        assert!(register(&client, bridge, None).is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    /// UAT driver for the approved live registration. Nothing runs unless both
    /// the `--ignored` selection and the environment ask for it:
    ///   CRAB_MCP_REGISTER=1 CRAB_MCP_SUPPORT="<support>" \
    ///     cargo test -p crab-app register_when_asked -- --ignored --nocapture
    #[test]
    #[ignore = "writes a real client config only when CRAB_MCP_REGISTER=1"]
    fn register_when_asked() {
        if std::env::var("CRAB_MCP_REGISTER").as_deref() != Ok("1") {
            return;
        }
        let home = home_dir();
        let support = std::env::var_os("CRAB_MCP_SUPPORT").map(PathBuf::from);
        let bridge = bridge_path();
        let client = scan(&home, &bridge, support.as_deref())
            .into_iter()
            .find(|client| client.client == "OpenCode" && client.path.ends_with("opencode.json"))
            .expect("the active OpenCode config");
        let registration = register(&client, &bridge, support.as_deref()).expect("register");
        println!(
            "REGISTRATION {}",
            serde_json::to_string_pretty(&serde_json::json!({
                "client": registration.client,
                "path": registration.path.display().to_string(),
                "backup": registration.backup.display().to_string(),
                "before": registration.before,
                "after": registration.after,
            }))
            .unwrap()
        );
    }

    #[test]
    fn jsonc_comments_and_trailing_commas_still_parse() {
        let root = temp_dir();
        write(
            &root,
            ".config/opencode/opencode.jsonc",
            "{\n  // MCP servers\n  \"mcp\": {\n    \"crab\": {\"type\": \"local\", \"command\": [\"/bin/crab-mcp\"],},\n  },\n}",
        );
        let clients = scan(&root, Path::new("/bin/crab-mcp"), None);
        assert_eq!(clients.len(), 1);
        assert!(clients[0].registered);
        std::fs::remove_dir_all(root).unwrap();
    }
}
