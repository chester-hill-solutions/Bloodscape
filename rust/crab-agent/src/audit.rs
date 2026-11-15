//! Append-only, content-free audit records compatible with `Sources/AgentSurface/AuditLog.swift`.

use crab_protocol::grant::Transport;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum AuditOutcome {
    Allowed,
    Denied,
    Failed,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum AuditInitiator {
    Agent,
    Person,
}

impl Default for AuditInitiator {
    fn default() -> Self {
        Self::Agent
    }
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct AuditEntry {
    pub timestamp: String,
    pub transport: Transport,
    pub tool: String,
    #[serde(rename = "argumentsDigest")]
    pub arguments_digest: String,
    #[serde(rename = "targetIDs")]
    pub target_ids: Vec<String>,
    pub outcome: AuditOutcome,
    #[serde(default)]
    pub initiator: AuditInitiator,
    #[serde(skip_serializing_if = "Option::is_none")]
    #[serde(rename = "call_id")]
    pub call_id: Option<String>,
    #[serde(rename = "derivedFromPage")]
    #[serde(skip_serializing_if = "not_true")]
    pub derived_from_page: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    #[serde(rename = "targetSelector")]
    pub target_selector: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    #[serde(rename = "valueDigest")]
    pub value_digest: Option<String>,
}

impl AuditEntry {
    /// Stable correlation digest; not an authentication primitive.
    pub fn digest_arguments(tool: &str, arguments: &BTreeMap<String, String>) -> String {
        let pairs = arguments
            .iter()
            .map(|(key, value)| format!("{key}={value}"))
            .collect::<Vec<_>>()
            .join("\0");
        hex(Sha256::digest(format!("crab-audit-v1\0{tool}\0{pairs}").as_bytes()).as_slice())
    }

    pub fn digest_value(value: &str) -> String {
        hex(Sha256::digest(format!("crab-audit-value-v1\0{value}").as_bytes()).as_slice())
    }

    /// Construct from call metadata. Raw arguments are digested and never stored. Only IDs already
    /// known to the browser are retained; unknown caller values get Swift's field-separated digest.
    pub fn from_call(
        timestamp: impl Into<String>,
        transport: Transport,
        tool: &str,
        arguments: &BTreeMap<String, String>,
        known_ids: &BTreeSet<String>,
        outcome: AuditOutcome,
        call_id: Option<String>,
    ) -> Result<Self, AuditError> {
        if !is_known_tool(tool) {
            return Err(AuditError::UnknownTool);
        }
        let mut target_ids = arguments
            .iter()
            .filter(|(field, _)| field.ends_with("_id"))
            .map(|(field, value)| {
                if known_ids.contains(value) {
                    value.clone()
                } else {
                    format!(
                        "redacted:{}",
                        Self::digest_arguments(
                            "audit_target_id",
                            &BTreeMap::from([
                                ("field".into(), field.clone()),
                                ("value".into(), value.clone())
                            ])
                        )
                    )
                }
            })
            .collect::<Vec<_>>();
        target_ids.sort();
        Ok(Self {
            timestamp: timestamp.into(),
            transport,
            tool: tool.into(),
            arguments_digest: Self::digest_arguments(tool, arguments),
            target_ids,
            outcome,
            initiator: AuditInitiator::Agent,
            call_id,
            derived_from_page: None,
            target_selector: None,
            value_digest: None,
        })
    }
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn not_true(value: &Option<bool>) -> bool {
    *value != Some(true)
}

#[derive(Debug)]
pub enum AuditError {
    Io(std::io::Error),
    Json(serde_json::Error),
    Symlink,
    NotRegularFile,
    UnknownTool,
}

impl std::fmt::Display for AuditError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(error) => write!(f, "audit I/O failed: {error}"),
            Self::Json(error) => write!(f, "audit JSON encoding failed: {error}"),
            Self::Symlink => f.write_str("audit path is a symbolic link"),
            Self::NotRegularFile => f.write_str("audit path is not a regular file"),
            Self::UnknownTool => f.write_str("audit tool name is not in the source catalog"),
        }
    }
}

impl std::error::Error for AuditError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io(error) => Some(error),
            Self::Json(error) => Some(error),
            _ => None,
        }
    }
}

impl From<std::io::Error> for AuditError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value)
    }
}
impl From<serde_json::Error> for AuditError {
    fn from(value: serde_json::Error) -> Self {
        Self::Json(value)
    }
}

/// Single-process append writer. Files are opened without following a final symlink and created
/// with 0600 permissions on Unix. The JSONL contains no raw argument or page content.
pub struct AuditLog {
    path: PathBuf,
    limit: usize,
    entries: Vec<AuditEntry>,
}

impl AuditLog {
    pub fn open(path: impl AsRef<Path>, limit: usize) -> Result<Self, AuditError> {
        let path = path.as_ref().to_path_buf();
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent)?;
        }
        let mut log = Self {
            path,
            limit,
            entries: Vec::new(),
        };
        if log.path.exists() {
            let metadata = fs::symlink_metadata(&log.path)?;
            if metadata.file_type().is_symlink() {
                return Err(AuditError::Symlink);
            }
            if !metadata.is_file() {
                return Err(AuditError::NotRegularFile);
            }
            let mut file = open_append(&log.path)?;
            log.entries = read_recent(&mut file, limit)?;
        }
        Ok(log)
    }

    pub fn record(&mut self, entry: AuditEntry) -> Result<(), AuditError> {
        if !is_known_tool(&entry.tool) {
            return Err(AuditError::UnknownTool);
        }
        let mut file = open_append(&self.path)?;
        let length = file.metadata()?.len();
        if length > 0 {
            file.seek(SeekFrom::End(-1))?;
            let mut last = [0u8; 1];
            file.read_exact(&mut last)?;
            if last[0] != b'\n' {
                file.write_all(b"\n")?;
            }
        }
        // serde_json's default object map sorts keys; match Swift's sortedKeys, compact JSONL.
        let value = serde_json::to_value(&entry)?;
        file.write_all(&serde_json::to_vec(&value)?)?;
        file.write_all(b"\n")?;
        file.sync_data()?;
        self.keep(entry);
        Ok(())
    }

    pub fn recent(&self, limit: usize) -> &[AuditEntry] {
        &self.entries[..self.entries.len().min(limit)]
    }
    fn keep(&mut self, entry: AuditEntry) {
        self.entries.insert(0, entry);
        self.entries.truncate(self.limit);
    }
}

/// Read only the newest `limit` valid records, widening the tail when damaged lines are found.
/// The file is append-only and may be long lived, so memory and decoding stay bounded by the tail.
fn read_recent(file: &mut File, limit: usize) -> Result<Vec<AuditEntry>, AuditError> {
    if limit == 0 {
        return Ok(Vec::new());
    }
    const CHUNK: u64 = 64 * 1024;
    let size = file.metadata()?.len();
    let mut wanted = limit;
    loop {
        let mut cursor = size;
        let mut seen = 0usize;
        let mut offset = 0u64;
        while cursor > 0 {
            let length = CHUNK.min(cursor);
            cursor -= length;
            file.seek(SeekFrom::Start(cursor))?;
            let mut chunk = vec![0u8; length as usize];
            file.read_exact(&mut chunk)?;
            let mut found = None;
            for (index, byte) in chunk.iter().enumerate().rev() {
                if *byte == b'\n' {
                    seen += 1;
                    if seen == wanted + 1 {
                        found = Some(index);
                        break;
                    }
                }
            }
            if let Some(index) = found {
                offset = cursor + index as u64 + 1;
                break;
            }
        }
        file.seek(SeekFrom::Start(offset))?;
        let mut tail = Vec::new();
        file.read_to_end(&mut tail)?;
        let decoded = tail
            .split(|byte| *byte == b'\n')
            .filter(|line| !line.is_empty())
            .filter_map(|line| serde_json::from_slice::<AuditEntry>(line).ok())
            .collect::<Vec<_>>();
        if decoded.len() >= wanted || offset == 0 {
            return Ok(decoded.into_iter().rev().take(limit).collect());
        }
        wanted = wanted.saturating_mul(2).max(1);
    }
}

fn open_append(path: &Path) -> Result<File, AuditError> {
    let mut options = OpenOptions::new();
    options.read(true).append(true).create(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600).custom_flags(libc_no_follow());
    }
    let file = options.open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file() {
        return Err(AuditError::NotRegularFile);
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(fs::Permissions::from_mode(0o600))?;
    }
    Ok(file)
}

#[cfg(target_os = "macos")]
fn libc_no_follow() -> i32 {
    0x100 // O_NOFOLLOW
}
#[cfg(target_os = "linux")]
fn libc_no_follow() -> i32 {
    0x20000 // O_NOFOLLOW
}
#[cfg(all(unix, not(any(target_os = "macos", target_os = "linux"))))]
fn libc_no_follow() -> i32 {
    0
}
#[cfg(not(unix))]
fn libc_no_follow() -> i32 {
    0
}

fn is_known_tool(tool: &str) -> bool {
    super::policy::PolicyEngine::capability_for_tool(tool).is_some() || tool == "person_turn"
}
