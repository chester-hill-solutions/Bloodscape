//! Bounded per-browser console history for the public CEF runtime API.

use std::collections::VecDeque;
use std::time::Instant;

pub const MAX_CONSOLE_ENTRIES: usize = 200;
pub const MAX_CONSOLE_BYTES: usize = 256 * 1024;
pub const MAX_CONSOLE_TEXT_BYTES: usize = 4 * 1024;

const ENTRY_OVERHEAD_BYTES: usize = std::mem::size_of::<ConsoleEntry>();

/// One bounded page-authored console message.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ConsoleEntry {
    /// Strictly increasing within one browser's runtime lifetime.
    pub sequence: u64,
    /// Monotonic timestamp captured when CEF delivered the message.
    pub timestamp: Instant,
    /// One of `"debug"`, `"info"`, `"warning"`, or `"error"`.
    pub level: String,
    pub message: String,
    pub source_url: Option<String>,
    pub line_number: Option<u32>,
}

/// Oldest-first console history returned by [`crate::runtime::CefRuntime`].
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct ConsoleSnapshot {
    pub entries: Vec<ConsoleEntry>,
    /// True when `limit` omitted matching entries from this snapshot.
    pub truncated: bool,
    /// Number of older entries evicted by entry-count or byte-cap limits.
    pub dropped: usize,
}

/// A browser-local ring. `clear` begins a fresh document history while
/// preserving its sequence counter.
#[derive(Debug)]
pub(crate) struct ConsoleBuffer {
    entries: VecDeque<ConsoleEntry>,
    used_bytes: usize,
    dropped: usize,
    next_sequence: u64,
}

impl Default for ConsoleBuffer {
    fn default() -> Self {
        Self {
            entries: VecDeque::with_capacity(MAX_CONSOLE_ENTRIES),
            used_bytes: 0,
            dropped: 0,
            next_sequence: 1,
        }
    }
}

impl ConsoleBuffer {
    pub(crate) fn push(
        &mut self,
        level: &'static str,
        message: &str,
        source_url: Option<&str>,
        line_number: Option<u32>,
    ) {
        let message = cap_utf8(message, MAX_CONSOLE_TEXT_BYTES);
        let source_url = source_url
            .filter(|source| !source.is_empty())
            .map(|source| cap_utf8(source, MAX_CONSOLE_TEXT_BYTES));
        let entry = ConsoleEntry {
            sequence: self.next_sequence,
            timestamp: Instant::now(),
            level: level.to_owned(),
            message,
            source_url,
            line_number,
        };
        self.next_sequence = self.next_sequence.saturating_add(1);
        let entry_bytes = entry_size(&entry);

        while !self.entries.is_empty()
            && (self.entries.len() >= MAX_CONSOLE_ENTRIES
                || self.used_bytes.saturating_add(entry_bytes) > MAX_CONSOLE_BYTES)
        {
            let evicted = self
                .entries
                .pop_front()
                .expect("ring was checked non-empty");
            self.used_bytes = self.used_bytes.saturating_sub(entry_size(&evicted));
            self.dropped = self.dropped.saturating_add(1);
        }
        self.used_bytes = self.used_bytes.saturating_add(entry_bytes);
        self.entries.push_back(entry);
    }

    pub(crate) fn clear(&mut self) {
        self.entries.clear();
        self.used_bytes = 0;
        self.dropped = 0;
    }

    pub(crate) fn snapshot(&self, level: Option<&str>, limit: Option<usize>) -> ConsoleSnapshot {
        let limit = limit
            .unwrap_or(MAX_CONSOLE_ENTRIES)
            .min(MAX_CONSOLE_ENTRIES);
        let matching_count = self
            .entries
            .iter()
            .filter(|entry| level.is_none_or(|level| entry.level == level))
            .count();
        let entries = self
            .entries
            .iter()
            .filter(|entry| level.is_none_or(|level| entry.level == level))
            .take(limit)
            .cloned()
            .collect();
        ConsoleSnapshot {
            entries,
            truncated: matching_count > limit,
            dropped: self.dropped,
        }
    }
}

pub(crate) fn cap_utf8(text: &str, max_bytes: usize) -> String {
    if text.len() <= max_bytes {
        return text.to_owned();
    }
    let mut end = max_bytes;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_owned()
}

fn entry_size(entry: &ConsoleEntry) -> usize {
    ENTRY_OVERHEAD_BYTES
        .saturating_add(entry.level.len())
        .saturating_add(entry.message.len())
        .saturating_add(entry.source_url.as_ref().map_or(0, String::len))
}

pub(crate) fn is_valid_level(level: &str) -> bool {
    matches!(level, "debug" | "info" | "warning" | "error")
}

pub(crate) fn level_from_cef(level: crate::cef150::cef_log_severity_t) -> &'static str {
    match level {
        crate::cef150::cef_log_severity_t_LOGSEVERITY_VERBOSE => "debug",
        crate::cef150::cef_log_severity_t_LOGSEVERITY_INFO
        | crate::cef150::cef_log_severity_t_LOGSEVERITY_DEFAULT => "info",
        crate::cef150::cef_log_severity_t_LOGSEVERITY_WARNING => "warning",
        crate::cef150::cef_log_severity_t_LOGSEVERITY_ERROR
        | crate::cef150::cef_log_severity_t_LOGSEVERITY_FATAL => "error",
        _ => "info",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ring_eviction_is_oldest_first_and_counts_dropped_entries() {
        let mut buffer = ConsoleBuffer::default();
        for index in 0..=MAX_CONSOLE_ENTRIES {
            buffer.push("info", &format!("message-{index}"), None, None);
        }

        let snapshot = buffer.snapshot(None, None);
        assert_eq!(snapshot.entries.len(), MAX_CONSOLE_ENTRIES);
        assert_eq!(snapshot.entries[0].message, "message-1");
        assert_eq!(
            snapshot.entries[MAX_CONSOLE_ENTRIES - 1].message,
            "message-200"
        );
        assert_eq!(snapshot.dropped, 1);
    }

    #[test]
    fn byte_cap_evicts_oldest_entries_and_counts_them() {
        let mut buffer = ConsoleBuffer::default();
        let message = "x".repeat(MAX_CONSOLE_TEXT_BYTES);
        for _ in 0..MAX_CONSOLE_ENTRIES {
            buffer.push("info", &message, None, None);
        }

        assert!(buffer.used_bytes <= MAX_CONSOLE_BYTES);
        assert!(buffer.dropped > 0);
        assert_eq!(
            buffer.snapshot(None, None).entries.len() + buffer.dropped,
            MAX_CONSOLE_ENTRIES
        );
    }

    #[test]
    fn message_cap_preserves_utf8_boundaries() {
        let mut buffer = ConsoleBuffer::default();
        buffer.push("info", &"€".repeat(2_000), None, None);

        let entry = &buffer.snapshot(None, None).entries[0];
        assert!(entry.message.len() <= MAX_CONSOLE_TEXT_BYTES);
        assert_eq!(entry.message.len(), MAX_CONSOLE_TEXT_BYTES - 1);
        assert!(entry.message.is_char_boundary(entry.message.len()));
    }

    #[test]
    fn level_filter_and_limit_are_bounded_and_keep_oldest_matching_entries() {
        let mut buffer = ConsoleBuffer::default();
        for (level, message) in [
            ("debug", "d"),
            ("info", "i1"),
            ("warning", "w"),
            ("error", "e"),
            ("info", "i2"),
        ] {
            buffer.push(level, message, None, None);
        }

        for (level, expected) in [
            ("debug", &["d"][..]),
            ("info", &["i1", "i2"][..]),
            ("warning", &["w"][..]),
            ("error", &["e"][..]),
        ] {
            let filtered = buffer.snapshot(Some(level), None);
            assert_eq!(
                filtered
                    .entries
                    .iter()
                    .map(|entry| entry.message.as_str())
                    .collect::<Vec<_>>(),
                expected
            );
        }

        let limited = buffer.snapshot(Some("info"), Some(1));
        assert_eq!(limited.entries.len(), 1);
        assert_eq!(limited.entries[0].message, "i1");
        assert!(limited.truncated);
        assert_eq!(limited.dropped, 0);
    }

    #[test]
    fn cef_severity_maps_to_the_public_level_vocabulary() {
        assert_eq!(
            level_from_cef(crate::cef150::cef_log_severity_t_LOGSEVERITY_VERBOSE),
            "debug"
        );
        assert_eq!(
            level_from_cef(crate::cef150::cef_log_severity_t_LOGSEVERITY_INFO),
            "info"
        );
        assert_eq!(
            level_from_cef(crate::cef150::cef_log_severity_t_LOGSEVERITY_WARNING),
            "warning"
        );
        assert_eq!(
            level_from_cef(crate::cef150::cef_log_severity_t_LOGSEVERITY_ERROR),
            "error"
        );
    }
}
