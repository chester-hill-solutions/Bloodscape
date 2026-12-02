//! Browser core owned by the CrabScape shell and agent surfaces.
//!
//! The headless Chromium/CDP engine lives here so a shell can consume it
//! without owning browser state. The crate has no agent/MCP dependency; the
//! provider adapter and endpoint live in `crab-headless`.

pub mod cdp;
pub mod journey;
mod provider;

pub use cdp::Identity;
pub use provider::{
    BrowserCore, CoreError, CoreResult, HeadlessBrowser, LaunchOptions, Request, TabInfo,
};
