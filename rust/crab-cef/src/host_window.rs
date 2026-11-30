//! Stable identity for one native window that hosts CEF browsers.
//!
//! This lives outside [`crate::runtime`] because the application-menu glue is
//! built whether or not the `native-host` feature (and therefore the runtime)
//! is enabled, and both need to name an attachment.

/// Stable identity for one native window that hosts CEF browsers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct HostWindowId(pub u64);

impl HostWindowId {
    /// The original single-window attachment used by compatibility APIs.
    pub const PRIMARY: Self = Self(0);
}
