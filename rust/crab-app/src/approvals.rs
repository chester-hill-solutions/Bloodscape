//! The browser-side approval surface: one agent action at a time, decided by the person.

use super::*;
use crab_agent::endpoint::ApprovalDecision;

pub(super) fn pending(state: &State) -> bool {
    state.app.borrow().agent.is_some() && !state.ui.approvals.is_empty()
}

pub(super) fn resolve(state: &mut State, decision: ApprovalDecision) {
    let Some(id) = state.ui.approvals.first().map(|request| request.id) else {
        return;
    };
    if !agent::resolve(state, id, decision) {
        state.ui.notice = "That approval request expired before it was answered.".into();
    }
    state.ui.approvals.retain(|request| request.id != id);
}

pub(super) fn deny(state: &mut State) {
    resolve(state, ApprovalDecision::Deny);
}

pub(super) fn allow_once(state: &mut State) {
    resolve(state, ApprovalDecision::AllowOnce);
}

fn verb(tool: &str) -> &'static str {
    match tool {
        "click" => "Click on the page",
        "fill" => "Type into a field",
        "press_key" => "Press a key",
        "select_option" => "Choose an option",
        "scroll" => "Scroll the page",
        "navigate" => "Open a page",
        _ => "Act on the page",
    }
}

pub(super) fn view(state: &State) -> El {
    let p = harbour::palette();
    let Some(request) = state.ui.approvals.first().cloned() else {
        return el().h(0.0);
    };
    let mut card = col()
        .key("rust-approval")
        .w(440.0)
        .padding(20.0)
        .gap(12.0)
        .radius(10.0)
        .fill(p.sidebar)
        .border(1.0, p.line);
    card = card
        .child(
            row()
                .w_full()
                .gap(8.0)
                .center_y()
                .child(
                    ui::StatusBadge::new("Approval required")
                        .tone(ui::StatusTone::Warn)
                        .build(),
                )
                .child(el().w(0.0).grow(1.0))
                .child(text(request.capability.clone()).color(p.secondary)),
        )
        .child(text(verb(&request.tool)).font(type_::TITLE).color(p.text))
        .child(
            text(
                request
                    .origin
                    .clone()
                    .unwrap_or_else(|| "This browser".into()),
            )
            .color(p.text)
            .single_line()
            .truncate(),
        )
        .child(
            text(
                request
                    .title
                    .clone()
                    .filter(|title| !title.is_empty())
                    .unwrap_or_else(|| format!("An agent wants to use {}.", request.tool)),
            )
            .color(p.secondary)
            .wrap(),
        )
        .child(text(request.reason.clone()).color(p.secondary).wrap())
        .child(
            row()
                .w_full()
                .gap(8.0)
                .center_y()
                .child(
                    ui::Button::new("Deny")
                        .variant(ui::ButtonVariant::Ghost)
                        .size(ui::ButtonSize::Sm)
                        .build()
                        .key("rust-approval-deny")
                        .label("Deny this action")
                        .on_press_tx(|state: &mut State, _tx| {
                            resolve(state, ApprovalDecision::Deny);
                        }),
                )
                .child(el().w(0.0).grow(1.0))
                .child(
                    ui::Button::new("Allow for session")
                        .variant(ui::ButtonVariant::Outline)
                        .size(ui::ButtonSize::Sm)
                        .build()
                        .key("rust-approval-session")
                        .label("Allow this action on this site for the rest of the session")
                        .on_press_tx(|state: &mut State, _tx| {
                            resolve(state, ApprovalDecision::AllowSession);
                        }),
                )
                .child(
                    ui::Button::new("Allow once")
                        .variant(ui::ButtonVariant::Default)
                        .size(ui::ButtonSize::Sm)
                        .build()
                        .key("rust-approval-once")
                        .label("Allow this action once")
                        .on_press_tx(|state: &mut State, _tx| {
                            resolve(state, ApprovalDecision::AllowOnce);
                        }),
                ),
        );
    col()
        .key("rust-approval-page")
        .w_full()
        .h(0.0)
        .grow(1.0)
        .fill(p.page)
        .center()
        .child(card)
}
