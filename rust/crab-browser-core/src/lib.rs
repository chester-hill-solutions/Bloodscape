//! Browser core owned by the CrabScape shell and agent surfaces.
//!
//! Select one headless engine at build time. The agent adapter stays in crab-headless.

#[cfg(not(crab_wpe))]
pub mod cdp;
pub mod journey;
mod provider;
#[cfg(crab_wpe)]
mod wpe_document;
#[cfg(crab_wpe)]
mod wpe_dom;
#[cfg(crab_wpe)]
mod wpe_forms;

/// Stable surfaces a browser presents to a page. They are launch-time and
/// per-session overrides, not stealth patches: the point is a consistent
/// identity (the same locale, clock and address across a conversation), not a
/// forged one.
#[derive(Clone, Debug, Default)]
pub struct Identity {
    pub locale: Option<String>,
    pub timezone: Option<String>,
    pub user_agent: Option<String>,
    pub proxy: Option<String>,
}

pub const WPE_BUILD: bool = cfg!(crab_wpe);
pub use provider::{
    BrowserCore, CoreError, CoreResult, HeadlessBrowser, LaunchOptions, Request, TabInfo,
};
