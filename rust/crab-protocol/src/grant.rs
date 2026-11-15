//! Codable-compatible session grant wire values from Swift's `SessionGrant.swift`.

use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct SessionGrant {
    pub capabilities: BTreeSet<Capability>,
    #[serde(rename = "profileID")]
    pub profile_id: EngineProfileId,
    pub transport: Transport,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct EngineProfileId {
    #[serde(rename = "rawValue")]
    pub raw_value: String,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
pub enum Capability {
    #[serde(rename = "read:sidebar")]
    ReadSidebar,
    #[serde(rename = "read:page")]
    ReadPage,
    #[serde(rename = "act:tabs(own)")]
    ActTabsOwn,
    #[serde(rename = "act:page")]
    ActPage,
    #[serde(rename = "ask:user")]
    AskUser,
    #[serde(rename = "act:profile")]
    ActProfile,
    #[serde(rename = "navigate:file")]
    NavigateFile,
    #[serde(rename = "execute:javascript")]
    ExecuteScript,
    #[serde(rename = "use:secret")]
    UseSecret,
    #[serde(rename = "upload:file")]
    UploadFile,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum Transport {
    #[serde(rename = "stdio")]
    Stdio,
    #[serde(rename = "http")]
    Http,
    #[serde(rename = "person")]
    Person,
}
