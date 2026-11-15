//! CEF auth callback ownership and thread-safe pending challenge store.

use super::*;

pub(super) const MAX_PENDING_AUTH_CHALLENGES: usize = 32;
pub(super) const MAX_PENDING_AUTH_PER_BROWSER: usize = 8;

#[derive(Clone)]
pub(super) struct AuthChallengeMetadata {
    pub(super) id: AuthChallengeId,
    pub(super) browser_id: BrowserId,
    pub(super) profile: ProfileSpec,
    pub(super) document_version: u64,
    pub(super) origin_url: String,
    pub(super) is_proxy: bool,
    pub(super) host: String,
    pub(super) port: i32,
    pub(super) realm: Option<String>,
    pub(super) scheme: Option<String>,
}

pub(super) struct PendingAuthChallengeRecord {
    pub(super) metadata: AuthChallengeMetadata,
    pub(super) callback: PendingAuthCallback,
}

pub(super) struct PendingAuthCallback(NonNull<cef150::_cef_auth_callback_t>);
unsafe impl Send for PendingAuthCallback {}

impl PendingAuthCallback {
    pub(super) fn new(pointer: *mut cef150::_cef_auth_callback_t) -> Option<Self> {
        NonNull::new(pointer).map(Self)
    }

    pub(super) fn can_continue(&self) -> bool {
        unsafe { self.0.as_ref() }.cont.is_some()
    }

    pub(super) fn can_cancel(&self) -> bool {
        unsafe { self.0.as_ref() }.cancel.is_some()
    }

    pub(super) fn continue_with(&self, username: &str, password: &str) {
        let Some(continue_auth) = (unsafe { self.0.as_ref() }).cont else {
            return;
        };
        let mut username = Utf16::new(username);
        let mut password = Utf16::new(password);
        let username = username.raw();
        let password = password.raw();
        unsafe { continue_auth(self.0.as_ptr(), &username, &password) };
    }

    pub(super) fn cancel(&self) {
        if let Some(cancel) = unsafe { self.0.as_ref() }.cancel {
            unsafe { cancel(self.0.as_ptr()) };
        }
    }
}

impl Drop for PendingAuthCallback {
    fn drop(&mut self) {
        unsafe { release_base(self.0.as_ptr().cast()) };
    }
}

pub(super) struct PendingAuthStore {
    state: Mutex<PendingAuthStoreState>,
}

struct PendingAuthStoreState {
    records: std::collections::BTreeMap<AuthChallengeId, PendingAuthChallengeRecord>,
    closing: std::collections::HashSet<BrowserId>,
    closed: std::collections::HashSet<BrowserId>,
    document_versions: std::collections::HashMap<BrowserId, u64>,
    shutting_down: bool,
}

impl Default for PendingAuthStore {
    fn default() -> Self {
        Self {
            state: Mutex::new(PendingAuthStoreState {
                records: std::collections::BTreeMap::new(),
                closing: std::collections::HashSet::new(),
                closed: std::collections::HashSet::new(),
                document_versions: std::collections::HashMap::new(),
                shutting_down: false,
            }),
        }
    }
}

impl PendingAuthStore {
    pub(super) fn insert(
        &self,
        record: PendingAuthChallengeRecord,
    ) -> Result<(), PendingAuthChallengeRecord> {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        let per_browser = state
            .records
            .values()
            .filter(|item| item.metadata.browser_id == record.metadata.browser_id)
            .count();
        if state.shutting_down
            || state.closing.contains(&record.metadata.browser_id)
            || state.closed.contains(&record.metadata.browser_id)
            || state
                .document_versions
                .get(&record.metadata.browser_id)
                .is_some_and(|version| *version != record.metadata.document_version)
            || state.records.len() >= MAX_PENDING_AUTH_CHALLENGES
            || per_browser >= MAX_PENDING_AUTH_PER_BROWSER
        {
            return Err(record);
        }
        state.records.insert(record.metadata.id, record);
        Ok(())
    }

    pub(super) fn snapshots(&self) -> Vec<AuthChallengeMetadata> {
        self.state
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .records
            .values()
            .rev()
            .map(|record| record.metadata.clone())
            .collect()
    }

    pub(super) fn take(&self, id: AuthChallengeId) -> Option<PendingAuthChallengeRecord> {
        self.state
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .records
            .remove(&id)
    }

    pub(super) fn get(&self, id: AuthChallengeId) -> Option<AuthChallengeMetadata> {
        self.state
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .records
            .get(&id)
            .map(|record| record.metadata.clone())
    }

    pub(super) fn cancel_browser(&self, browser: BrowserId) -> Vec<PendingAuthChallengeRecord> {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        let ids = state
            .records
            .iter()
            .filter_map(|(id, item)| (item.metadata.browser_id == browser).then_some(*id))
            .collect::<Vec<_>>();
        ids.into_iter()
            .filter_map(|id| state.records.remove(&id))
            .collect()
    }

    pub(super) fn cancel_before_document(
        &self,
        browser: BrowserId,
        document_version: u64,
    ) -> Vec<PendingAuthChallengeRecord> {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        state.document_versions.insert(browser, document_version);
        let ids = state
            .records
            .iter()
            .filter_map(|(id, record)| {
                (record.metadata.browser_id == browser
                    && record.metadata.document_version != document_version)
                    .then_some(*id)
            })
            .collect::<Vec<_>>();
        ids.into_iter()
            .filter_map(|id| state.records.remove(&id))
            .collect()
    }

    pub(super) fn set_closing(&self, browser: BrowserId, closing: bool) {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        if closing {
            state.closing.insert(browser);
        } else if !state.closed.contains(&browser) {
            state.closing.remove(&browser);
        }
    }

    pub(super) fn mark_closed(&self, browser: BrowserId) {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        state.closing.remove(&browser);
        state.closed.insert(browser);
    }

    pub(super) fn register_browser(&self, browser: BrowserId, document_version: u64) {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        state.closing.remove(&browser);
        state.closed.remove(&browser);
        state.document_versions.insert(browser, document_version);
    }

    pub(super) fn begin_shutdown(&self) -> Vec<PendingAuthChallengeRecord> {
        let mut state = self.state.lock().unwrap_or_else(|p| p.into_inner());
        state.shutting_down = true;
        std::mem::take(&mut state.records).into_values().collect()
    }
}

pub(super) fn next_auth_challenge_id() -> Result<AuthChallengeId, CefError> {
    NEXT_AUTH_CHALLENGE_ID
        .try_update(Ordering::Relaxed, Ordering::Relaxed, |next| {
            next.checked_add(1)
        })
        .map(AuthChallengeId)
        .map_err(|_| CefError::Native("authentication challenge ID space exhausted".into()))
}

pub(super) fn cancel_auth_records(records: Vec<PendingAuthChallengeRecord>, reason: &'static str) {
    for record in records {
        cancel_auth_record(record, reason);
    }
}

pub(super) fn cancel_auth_record(record: PendingAuthChallengeRecord, reason: &'static str) {
    eprintln!(
        "crab-cef: auth challenge cancelled id={} browser_id={} profile_id={} document_version={} reason={reason}",
        record.metadata.id.0,
        record.metadata.browser_id.0,
        record.metadata.profile.id.as_str(),
        record.metadata.document_version
    );
    record.callback.cancel();
}

pub(super) fn cancel_auth_for_browser(
    shared: &RuntimeShared,
    browser_id: BrowserId,
    reason: &'static str,
) {
    cancel_auth_records(shared.auth_challenges.cancel_browser(browser_id), reason);
}

static NEXT_AUTH_CHALLENGE_ID: AtomicU64 = AtomicU64::new(1);
