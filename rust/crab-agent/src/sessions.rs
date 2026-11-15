//! Per-connection session state. Grants are immutable for a connection lifetime.

use crab_protocol::grant::SessionGrant;
use std::collections::{HashMap, HashSet};
use std::sync::Mutex;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Session {
    pub id: String,
    pub name: String,
    pub grant: SessionGrant,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SessionError {
    Duplicate,
    Revoked,
}

#[derive(Default)]
struct RegistryState {
    live: HashMap<String, Session>,
    revoked: HashSet<String>,
}

/// A synchronized registry. Duplicate live IDs and explicitly revoked IDs are refused.
#[derive(Default)]
pub struct SessionRegistry {
    state: Mutex<RegistryState>,
}

impl SessionRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn connect(
        &self,
        id: impl Into<String>,
        name: impl Into<String>,
        grant: SessionGrant,
    ) -> Result<Session, SessionError> {
        let id = id.into();
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if state.revoked.contains(&id) {
            return Err(SessionError::Revoked);
        }
        if state.live.contains_key(&id) {
            return Err(SessionError::Duplicate);
        }
        let session = Session {
            id: id.clone(),
            name: name.into(),
            grant,
        };
        state.live.insert(id, session.clone());
        Ok(session)
    }

    pub fn get(&self, id: &str) -> Option<Session> {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .live
            .get(id)
            .cloned()
    }

    pub fn disconnect(&self, id: &str) -> Option<Session> {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        state.live.remove(id)
    }

    /// Revokes a live session. Returns false for an unknown/already disconnected ID.
    pub fn revoke(&self, id: &str) -> bool {
        let mut state = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let existed = state.live.remove(id).is_some();
        if existed {
            state.revoked.insert(id.to_owned());
        }
        existed
    }

    pub fn len(&self) -> usize {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .live
            .len()
    }
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}
