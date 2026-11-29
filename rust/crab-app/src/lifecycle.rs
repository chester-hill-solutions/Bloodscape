use crab_state::SidebarItemID;
use std::collections::VecDeque;

/// A close intent does not remove a tab. Only the native final-close callback
/// commits removal. Window closure advances one page at a time so Stay can stop
/// the remaining queue without resurrecting a page already accepted with Leave.
#[derive(Default)]
pub(super) struct CloseFlow {
    window: bool,
    queue: VecDeque<SidebarItemID>,
    awaiting: Option<SidebarItemID>,
}

impl CloseFlow {
    pub fn window_closing(&self) -> bool {
        self.window
    }
    #[cfg(test)]
    pub fn pending(&self) -> Option<&SidebarItemID> {
        self.awaiting.as_ref()
    }
    pub fn idle(&self) -> bool {
        !self.window && self.awaiting.is_none()
    }
    pub fn drained(&self) -> bool {
        self.window && self.queue.is_empty() && self.awaiting.is_none()
    }

    pub fn request_tab(&mut self, item: SidebarItemID) -> bool {
        if !self.idle() {
            return false;
        }
        self.awaiting = Some(item);
        true
    }

    pub fn request_window(&mut self, items: impl IntoIterator<Item = SidebarItemID>) -> bool {
        if self.window {
            return false;
        }
        self.window = true;
        self.queue = items
            .into_iter()
            .filter(|id| Some(id) != self.awaiting.as_ref())
            .collect();
        true
    }

    pub fn next(&mut self) -> Option<SidebarItemID> {
        if !self.window || self.awaiting.is_some() {
            return None;
        }
        self.awaiting = self.queue.pop_front();
        self.awaiting.clone()
    }

    pub fn closed(&mut self, item: &SidebarItemID) -> bool {
        if self.awaiting.as_ref() != Some(item) {
            return false;
        }
        self.awaiting = None;
        true
    }

    pub fn cancel(&mut self, item: &SidebarItemID) -> bool {
        if self.awaiting.as_ref() != Some(item) {
            return false;
        }
        *self = Self::default();
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn id(n: &str) -> SidebarItemID {
        SidebarItemID::new(n)
    }

    #[test]
    fn stay_stops_window_close_and_a_later_explicit_retry_is_allowed() {
        let mut flow = CloseFlow::default();
        flow.request_window([id("first"), id("second")]);
        assert_eq!(flow.next(), Some(id("first")));
        assert_eq!(flow.next(), None);
        assert!(!flow.cancel(&id("unrelated")));
        assert!(flow.cancel(&id("first")));
        assert!(flow.idle());
        assert_eq!(flow.next(), None);
        assert!(flow.request_window([id("first"), id("second")]));
        assert_eq!(flow.next(), Some(id("first")));
        assert!(flow.closed(&id("first")));
        assert_eq!(flow.next(), Some(id("second")));
        assert!(flow.closed(&id("second")));
        assert!(flow.drained());
    }

    #[test]
    fn window_quit_reuses_inflight_tab_close_without_requesting_it_twice() {
        let mut flow = CloseFlow::default();
        assert!(flow.request_tab(id("first")));
        assert!(!flow.request_tab(id("second")));
        flow.request_window([id("first"), id("second")]);
        assert_eq!(flow.next(), None);
        assert_eq!(flow.pending(), Some(&id("first")));
        assert!(!flow.closed(&id("unrelated")));
        assert!(flow.closed(&id("first")));
        assert_eq!(flow.next(), Some(id("second")));
        assert!(flow.closed(&id("second")));
        assert!(flow.drained());
    }

    #[test]
    fn tab_close_does_not_remove_domain_state_before_native_final_close() {
        use super::super::*;
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "about:blank".into(),
        );
        let item = state.active_id().unwrap();
        state.ui.browsers.insert(item.clone(), BrowserId(7));
        close_tab(&mut state, &mut Tx::default());
        assert_eq!(
            state
                .app
                .borrow_mut()
                .document
                .tabs(&state.ui.window, &state.ui.space)
                .unwrap()
                .len(),
            1
        );
        assert_eq!(state.ui.close_flow.pending(), Some(&item));
        assert!(state.ui.close_flow.cancel(&item));
        assert_eq!(state.active_id(), Some(item.clone()));
        close_tab(&mut state, &mut Tx::default());
        commit_closed_tab(&mut state, &item);
        assert!(state.ui.close_flow.idle());
        assert!(
            state
                .app
                .borrow_mut()
                .document
                .tabs(&state.ui.window, &state.ui.space)
                .unwrap()
                .is_empty()
        );
        assert!(!state.ui.browsers.contains_key(&item));
    }

    #[test]
    fn accepted_active_close_updates_address_and_background_close_preserves_peer_draft() {
        use super::super::*;
        for focused in [false, true] {
            let mut state = State::new(
                Rc::new(RefCell::new(None)),
                Rc::new(RefCell::new(AttachmentState::Pending)),
                "https://first.invalid/".into(),
            );
            let first = state.active_id().unwrap();
            state
                .app
                .borrow_mut()
                .document
                .open_tab(
                    &state.ui.window,
                    &state.ui.space,
                    PaneID::new("peer-pane"),
                    SidebarItemID::new("peer"),
                    Some("Peer".into()),
                    Some("https://peer.invalid/".into()),
                    false,
                )
                .unwrap();
            state.ui.address.replace_text("https://first.invalid/");
            state.ui.address.focused = focused;
            commit_closed_tab(&mut state, &first);
            assert_eq!(state.ui.address.text, "https://peer.invalid/");
        }
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://first.invalid/".into(),
        );
        let background = SidebarItemID::new("background");
        state
            .app
            .borrow_mut()
            .document
            .open_tab(
                &state.ui.window,
                &state.ui.space,
                PaneID::new("background-pane"),
                background.clone(),
                Some("Background".into()),
                None,
                false,
            )
            .unwrap();
        state.ui.address.replace_text("an unsubmitted peer draft");
        state.ui.address.focused = true;
        commit_closed_tab(&mut state, &background);
        assert_eq!(state.ui.address.text, "an unsubmitted peer draft");
    }
}
