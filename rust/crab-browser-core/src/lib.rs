//! Browser core owned by the CrabScape shell and agent surfaces.
//!
//! This is the first extraction step: the headless Chromium/CDP engine lives
//! here so a shell can consume it without owning browser state. The agent
//! provider adapter still lives in `crab-headless`; the next step removes the
//! remaining MCP types from this crate.

pub mod cdp;
mod provider;

pub use provider::HeadlessProvider;
