//! Typed profile records over the v7 workspace envelope.
//!
//! Profile records stay JSON so unported fields survive a round trip, but every
//! field the product acts on is read through this view: identity, stable storage
//! identity, display name and the privacy/agent flags. Validation refuses only
//! the damage that could cost the person data or identity — an unreadable
//! record, two profiles sharing one cookie directory, a second agent profile —
//! while creation rules keep cosmetic states from being produced at all.

use crate::model::{EngineProfileID, Workspace};
use serde_json::{json, Map, Value};

/// Person-facing names are short; the limit keeps the switcher and menus legible.
pub const MAX_PROFILE_NAME_LEN: usize = 64;
const MAX_STORAGE_ID_LEN: usize = 128;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Profile {
    pub id: EngineProfileID,
    /// Stable across engine identity remapping and relaunch. Storage belongs to
    /// this value, never to the display name.
    pub storage_id: String,
    pub name: String,
    pub is_incognito: bool,
    pub is_agent_profile: bool,
    /// Unported profile fields remain byte-identical across a save.
    pub extra: Map<String, Value>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ProfileError {
    MissingId,
    MissingStorageId,
    InvalidStorageId(String),
    MissingName,
    InvalidName(String),
    MalformedFlag(&'static str),
    DuplicateId(String),
    DuplicateStorageId(String),
    MultipleAgentProfiles,
}

impl std::fmt::Display for ProfileError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::MissingId => f.write_str("a profile has no identity"),
            Self::MissingStorageId => f.write_str("a profile has no stable storage identity"),
            Self::InvalidStorageId(id) => {
                write!(
                    f,
                    "profile storage identity {id:?} is not a safe directory name"
                )
            }
            Self::MissingName => f.write_str("a profile has no name"),
            Self::InvalidName(reason) => write!(f, "profile name is invalid: {reason}"),
            Self::MalformedFlag(field) => write!(f, "profile {field} is missing or not a boolean"),
            Self::DuplicateId(id) => write!(f, "profile identity {id} is used twice"),
            Self::DuplicateStorageId(id) => {
                write!(f, "profile storage identity {id} is used twice")
            }
            Self::MultipleAgentProfiles => f.write_str("more than one agent profile exists"),
        }
    }
}

impl std::error::Error for ProfileError {}

impl Profile {
    /// Reads one stored profile record. Absent flags are rejected rather than
    /// defaulted: a record that cannot say whether it is private must not be
    /// treated as either.
    pub fn from_value(value: &Value) -> Result<Self, ProfileError> {
        let object = value.as_object().ok_or(ProfileError::MissingId)?;
        let id = object
            .get("id")
            .and_then(|id| id.get("rawValue"))
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty())
            .ok_or(ProfileError::MissingId)?;
        let storage_id = object
            .get("storageID")
            .and_then(Value::as_str)
            .ok_or(ProfileError::MissingStorageId)?;
        if !is_safe_storage_id(storage_id) {
            return Err(ProfileError::InvalidStorageId(storage_id.to_owned()));
        }
        let name = object
            .get("name")
            .and_then(Value::as_str)
            .ok_or(ProfileError::MissingName)?;
        let is_incognito = object
            .get("isIncognito")
            .and_then(Value::as_bool)
            .ok_or(ProfileError::MalformedFlag("isIncognito"))?;
        let is_agent_profile = object
            .get("isAgentProfile")
            .and_then(Value::as_bool)
            .ok_or(ProfileError::MalformedFlag("isAgentProfile"))?;
        let mut extra = object.clone();
        for field in ["id", "storageID", "name", "isIncognito", "isAgentProfile"] {
            extra.remove(field);
        }
        Ok(Self {
            id: EngineProfileID::new(id),
            storage_id: storage_id.to_owned(),
            name: name.to_owned(),
            is_incognito,
            is_agent_profile,
            extra,
        })
    }

    pub fn to_value(&self) -> Value {
        let mut object = self.extra.clone();
        object.insert("id".into(), json!({ "rawValue": self.id.as_str() }));
        object.insert("storageID".into(), json!(self.storage_id));
        object.insert("name".into(), json!(self.name));
        object.insert("isIncognito".into(), json!(self.is_incognito));
        object.insert("isAgentProfile".into(), json!(self.is_agent_profile));
        Value::Object(object)
    }

    /// A profile the person may switch to. The agent's dedicated profile is
    /// excluded by contract, not by convention in each call site.
    pub fn is_switchable(&self) -> bool {
        !self.is_agent_profile
    }

    /// Returns the trimmed name, or the reason it cannot be used.
    pub fn validated_name(name: &str) -> Result<String, ProfileError> {
        let trimmed = name.trim();
        if trimmed.is_empty() {
            return Err(ProfileError::InvalidName("a profile needs a name".into()));
        }
        if trimmed.chars().count() > MAX_PROFILE_NAME_LEN {
            return Err(ProfileError::InvalidName(format!(
                "a profile name is limited to {MAX_PROFILE_NAME_LEN} characters"
            )));
        }
        if trimmed.chars().any(char::is_control) {
            return Err(ProfileError::InvalidName(
                "control characters are not allowed".into(),
            ));
        }
        Ok(trimmed.to_owned())
    }
}

/// Reads every profile record in the document and checks the invariants that
/// protect the person's data: a record that cannot be read, two profiles
/// sharing one storage directory, or a second agent profile. Cosmetic damage —
/// a duplicate display name, an over-long name, a space naming a profile that
/// no longer exists — is not grounds to refuse the whole workspace; creation
/// rules keep those states from being produced in the first place.
pub fn read_and_validate(workspace: &Workspace) -> Result<Vec<Profile>, ProfileError> {
    let mut profiles = Vec::with_capacity(workspace.profiles.len());
    for value in &workspace.profiles {
        profiles.push(Profile::from_value(value)?);
    }
    validate(&profiles)?;
    Ok(profiles)
}

pub fn validate(profiles: &[Profile]) -> Result<(), ProfileError> {
    let mut ids = std::collections::BTreeSet::new();
    let mut storage_ids = std::collections::BTreeSet::new();
    let mut agent_profiles = 0;
    for profile in profiles {
        if !ids.insert(profile.id.as_str().to_owned()) {
            return Err(ProfileError::DuplicateId(profile.id.as_str().to_owned()));
        }
        if !storage_ids.insert(profile.storage_id.clone()) {
            return Err(ProfileError::DuplicateStorageId(profile.storage_id.clone()));
        }
        if profile.is_agent_profile {
            agent_profiles += 1;
        }
    }
    if agent_profiles > 1 {
        return Err(ProfileError::MultipleAgentProfiles);
    }
    Ok(())
}

/// Names are compared case-insensitively, and the agent/private names take part
/// so a person profile can never shadow a dedicated identity.
pub fn name_in_use(profiles: &[Profile], name: &str, except: Option<&EngineProfileID>) -> bool {
    let folded = name.trim().to_lowercase();
    profiles
        .iter()
        .any(|profile| Some(&profile.id) != except && profile.name.trim().to_lowercase() == folded)
}

/// Storage identities become directory names, so the accepted alphabet is the
/// one that survives both a path join and a case-insensitive filesystem.
pub fn is_safe_storage_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= MAX_STORAGE_ID_LEN
        && !id.starts_with('.')
        && !id.ends_with('.')
        && id
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '-' | '_' | '.'))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn value() -> Value {
        json!({
            "id": {"rawValue": "pf_person_one"},
            "storageID": "b7c1e0e4-1e0b-4a54-9f6f-2f0e8f5f0a11",
            "name": "Personal",
            "isIncognito": false,
            "isAgentProfile": false
        })
    }

    #[test]
    fn reads_the_fields_the_product_acts_on() {
        let profile = Profile::from_value(&value()).unwrap();
        assert_eq!(profile.id.as_str(), "pf_person_one");
        assert_eq!(profile.name, "Personal");
        assert!(!profile.is_incognito);
        assert!(profile.is_switchable());
    }

    #[test]
    fn keeps_unported_fields_through_a_round_trip() {
        let mut stored = value();
        stored["futureField"] = json!({"kept": true});
        let profile = Profile::from_value(&stored).unwrap();
        assert_eq!(profile.to_value(), stored);
    }

    #[test]
    fn rejects_a_record_that_cannot_say_whether_it_is_private() {
        let mut stored = value();
        stored.as_object_mut().unwrap().remove("isIncognito");
        assert_eq!(
            Profile::from_value(&stored),
            Err(ProfileError::MalformedFlag("isIncognito"))
        );
    }

    #[test]
    fn storage_identity_must_be_a_safe_directory_name() {
        for id in [
            "",
            "../escape",
            ".hidden",
            "Upper",
            "with space",
            "trailing.",
        ] {
            assert!(!is_safe_storage_id(id), "{id:?} should be refused");
        }
        for id in ["9f4c", "profile.1", "a_b-c"] {
            assert!(is_safe_storage_id(id), "{id:?} should be accepted");
        }
    }

    #[test]
    fn names_are_trimmed_and_bounded() {
        assert_eq!(Profile::validated_name("  Work  ").unwrap(), "Work");
        assert!(Profile::validated_name("   ").is_err());
        assert!(Profile::validated_name(&"x".repeat(MAX_PROFILE_NAME_LEN + 1)).is_err());
        assert!(Profile::validated_name("bad\u{7}name").is_err());
    }
}
