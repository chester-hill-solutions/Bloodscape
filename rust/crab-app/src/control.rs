//! Local shell control: drive the browser's own surfaces without focus.
//!
//! Page content is already reachable through the agent endpoint, which drives CEF
//! whether or not the window is in front. This is the other half: the shell's
//! tabs, panes, address, sidebar and close path, reachable from a terminal over a
//! private Unix socket, so an agent (or a person scripting) never needs the
//! window focused or visible.
//!
//! Requests are JSON lines, one per line; each is applied on the UI thread
//! through `AppHandle::update`, in call order, and answered with one JSON line.
//! The socket lives in the support directory the app already made `0700`.

use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::Duration;

use rune::AppHandle;
use serde_json::{Value, json};

use super::*;

const REPLY_TIMEOUT: Duration = Duration::from_secs(10);

/// Start the control socket for this window, returning the path it listens on.
pub(super) fn start(support: &Path, handle: AppHandle<State>) -> Result<PathBuf, String> {
    let path = support.join("shell-control.sock");
    let _ = std::fs::remove_file(&path);
    let listener = UnixListener::bind(&path).map_err(|error| error.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
    }
    let thread_handle = handle.clone();
    std::thread::Builder::new()
        .name("crab-shell-control".into())
        .spawn(move || {
            for stream in listener.incoming().flatten() {
                let handle = thread_handle.clone();
                std::thread::spawn(move || serve(stream, handle));
            }
        })
        .map_err(|error| error.to_string())?;
    Ok(path)
}

fn serve(stream: UnixStream, handle: AppHandle<State>) {
    let read = match stream.try_clone() {
        Ok(read) => read,
        Err(_) => return,
    };
    let mut writer = stream;
    for line in BufReader::new(read).lines() {
        let Ok(line) = line else { return };
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<Value>(&line) {
            Ok(request) => apply(&handle, request),
            Err(error) => json!({"ok": false, "error": format!("invalid JSON: {error}")}),
        };
        let Ok(text) = serde_json::to_string(&reply) else {
            return;
        };
        if writeln!(writer, "{text}").is_err() || writer.flush().is_err() {
            return;
        }
    }
}

/// Apply one request on the UI thread and wait for its answer.
fn apply(handle: &AppHandle<State>, request: Value) -> Value {
    let (reply, receive) = mpsc::channel::<Value>();
    let op = request
        .get("op")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_owned();
    if op.is_empty() {
        return json!({"ok": false, "error": "op is required"});
    }
    let request = request.clone();
    handle.update(move |state: &mut State, tx: &mut Tx| {
        let answer = run_op(state, tx, &op, &request);
        let _ = reply.send(answer);
    });
    receive.recv_timeout(REPLY_TIMEOUT).unwrap_or_else(
        |_| json!({"ok": false, "error": "the window did not answer; is the app still running?"}),
    )
}

fn run_op(state: &mut State, tx: &mut Tx, op: &str, request: &Value) -> Value {
    let text = |field: &str| {
        request
            .get(field)
            .and_then(Value::as_str)
            .map(str::to_owned)
    };
    match op {
        "state" => {}
        "navigate" => {
            let Some(url) = text("url") else {
                return json!({"ok": false, "error": "url is required"});
            };
            state.ui.address.replace_text(url);
            navigate(state, tx);
        }
        "new_tab" => new_tab(state, tx),
        "new_window" => open_new_window(state),
        "select_tab" => {
            let Some(item) = text("item") else {
                return json!({"ok": false, "error": "item is required"});
            };
            select_tab(state, SidebarItemID::new(item), tx);
        }
        "close_tab" => {
            let item = match text("item") {
                Some(item) => SidebarItemID::new(item),
                None => match state.active_id() {
                    Some(item) => item,
                    None => return json!({"ok": false, "error": "no active tab"}),
                },
            };
            close_tab_confirmed(state, &item, tx);
        }
        "split" => {
            let axis = match text("axis").as_deref() {
                Some("column") | Some("down") => crab_state::PaneArrangement::Column,
                _ => crab_state::PaneArrangement::Row,
            };
            split_active_pane_along(state, tx, axis);
        }
        "rotate_panes" => rotate_panes(state, tx),
        "equalize_panes" => equalize_panes(state, tx),
        "move_tab_beside" => {
            let (Some(source), Some(target), Some(position)) =
                (text("item"), text("target"), text("position"))
            else {
                return json!({"ok": false, "error": "item, target and position are required"});
            };
            let Some(position) = crab_state::PaneDropPosition::parse(&position) else {
                return json!({"ok": false, "error": "position must be left, right, top, bottom or center"});
            };
            let moved = state.app.borrow_mut().document.move_pane_beside(
                &state.ui.window,
                &state.ui.space,
                &SidebarItemID::new(source),
                &SidebarItemID::new(target),
                position,
            );
            match moved {
                Ok(()) => {
                    state.sync_browsers();
                    tx.wake_after(Duration::from_millis(1));
                }
                Err(error) => return json!({"ok": false, "error": error.to_string()}),
            }
        }
        "resize_split" => {
            let (Some(split), Some(fraction)) = (
                text("split"),
                request.get("fraction").and_then(Value::as_f64),
            ) else {
                return json!({"ok": false, "error": "split and fraction are required"});
            };
            let resized = state.app.borrow_mut().document.resize_pane_split(
                &state.ui.window,
                &state.ui.space,
                &split,
                fraction,
            );
            match resized {
                Ok(()) => {
                    state.sync_browsers();
                    tx.wake_after(Duration::from_millis(1));
                }
                Err(error) => return json!({"ok": false, "error": error.to_string()}),
            }
        }
        "focus_page" => {
            let Some(item) = text("item") else {
                return json!({"ok": false, "error": "item is required"});
            };
            let Some(browser) = state.ui.browsers.get(&SidebarItemID::new(item)).copied() else {
                return json!({"ok": false, "error": "that tab has no browser yet"});
            };
            let mut slot = state.engine.borrow_mut();
            let Some(runtime) = slot.as_mut() else {
                return json!({"ok": false, "error": "the engine is not ready"});
            };
            if let Err(error) = runtime.focus(browser, true) {
                return json!({"ok": false, "error": error.to_string()});
            }
            tx.wake_after(Duration::from_millis(1));
        }
        "move_tab" => {
            let Some(direction) = text("direction") else {
                return json!({"ok": false, "error": "direction is required"});
            };
            let delta = match direction.as_str() {
                "left" => -1,
                "right" => 1,
                _ => return json!({"ok": false, "error": "direction must be left or right"}),
            };
            let item = match text("item") {
                Some(item) => SidebarItemID::new(item),
                None => match state.active_id() {
                    Some(item) => item,
                    None => return json!({"ok": false, "error": "no active tab"}),
                },
            };
            let moved = state.app.borrow_mut().document.move_pane_by(
                &state.ui.window,
                &state.ui.space,
                &item,
                delta,
            );
            match moved {
                Ok(()) => {
                    state.sync_browsers();
                    tx.wake_after(Duration::from_millis(1));
                }
                Err(error) => return json!({"ok": false, "error": error.to_string()}),
            }
        }
        "pane_menu" => {
            let Some(item) = text("item") else {
                return json!({"ok": false, "error": "item is required"});
            };
            let item = SidebarItemID::new(item);
            state.ui.pane_menu = if state.ui.pane_menu.as_ref() == Some(&item) {
                None
            } else {
                Some(item)
            };
            tx.wake_after(Duration::from_millis(1));
        }
        "toggle_sidebar" => state.ui.context_collapsed = !state.ui.context_collapsed,
        "open_settings" => settings::open(state),
        "close_settings" => settings::close(state),
        "open_library" => library::open(state, tx),
        "close_library" => library::close(state, tx),
        "open_profiles" => profiles::open_switcher(state, tx),
        "close_profiles" => profiles::close_switcher(state, tx),
        "quit" => request_app_quit(state, tx),
        other => return json!({"ok": false, "error": format!("unknown op {other}")}),
    }
    let mut reply = snapshot(state);
    reply["ok"] = json!(true);
    reply["op"] = json!(op);
    reply
}

/// The shell as an agent sees it: what is open, what is active, what it shows.
fn snapshot(state: &State) -> Value {
    let tabs = {
        let app = state.app.borrow();
        app.document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap_or_default()
    }
    .into_iter()
    .map(|tab| {
        json!({
            "id": tab.id.as_str(),
            "title": display_tab_title(state, &tab.id, &tab.title),
            "url": tab.url,
            "active": tab.is_active,
        })
    })
    .collect::<Vec<_>>();
    let panes = pane_items(state)
        .into_iter()
        .map(|(pane, item)| {
            json!({
                "pane": pane.as_str(),
                "item": item.as_str(),
            })
        })
        .collect::<Vec<_>>();
    let split = state
        .app
        .borrow()
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .and_then(|space| space.effective_pane_layout())
        .and_then(|layout| match layout {
            crab_state::PaneLayout::Split { id, .. } => Some(id),
            _ => None,
        });
    let (window, space, space_title, profile) = {
        let app = state.app.borrow();
        let window = state.ui.window.clone();
        let space = state.ui.space.clone();
        let current = app
            .document
            .workspace()
            .window(&window)
            .and_then(|window| window.space(&space));
        (
            window.as_str().to_owned(),
            space.as_str().to_owned(),
            current.map(|space| space.title.clone()).unwrap_or_default(),
            current
                .map(|space| space.profile_id.as_str().to_owned())
                .unwrap_or_default(),
        )
    };
    let private = profiles::is_private_active(state);
    let agent_active = profiles::is_agent_active(state);
    let agent_status = agent::status(state);
    let (agent_mode, agent_paused, agent_clients, activity, approvals, pending_dialogs, page_error) = {
        let app = state.app.borrow();
        (
            app.agent_mode.as_ref().map(|mode| match mode {
                config::AgentMode::ReadOnly => "read",
                config::AgentMode::Journey => "journey",
                config::AgentMode::Interaction => "interaction",
            }),
            app.agent.is_none() && app.agent_support.is_some(),
            app.agent_clients,
            app.agent_activity
                .iter()
                .map(|entry| {
                    json!({
                        "at": &entry.at,
                        "tool": &entry.tool,
                        "outcome": entry.outcome,
                        "target": &entry.target,
                    })
                })
                .collect::<Vec<_>>(),
            state
                .ui
                .approvals
                .iter()
                .map(|request| {
                    json!({
                        "id": request.id,
                        "tool": &request.tool,
                        "capability": &request.capability,
                        "origin": &request.origin,
                        "title": &request.title,
                        "reason": &request.reason,
                        "expires_in_seconds": request.expires_in_seconds,
                    })
                })
                .collect::<Vec<_>>(),
            state.ui.pending_dialogs.len(),
            state.ui.page_error.clone(),
        )
    };
    let app = state.app.borrow();
    json!({
        "window": window,
        "space": space,
        "space_title": space_title,
        "profile": profile,
        "private": private,
        "agent_active": agent_active,
        "agent_mode": agent_mode,
        "agent_paused": agent_paused,
        "agent_clients": agent_clients,
        "agent_status": agent_status,
        "agent_activity": activity,
        "approvals": approvals,
        "pending_dialogs": pending_dialogs,
        "page_error": page_error,
        "find_open": state.ui.find.open,
        "find_query": state.ui.find.query.text,
        "address_focused": state.ui.address.focused,
        "loading": state.ui.loading,
        "can_back": state.ui.can_back,
        "can_forward": state.ui.can_forward,
        "switcher_open": profiles::switcher_open(state),
        "active_tab": state.active_id().map(|item| item.as_str().to_owned()),
        "active_pane": app.document
            .workspace()
            .window(&state.ui.window)
            .and_then(|window| window.space(&state.ui.space))
            .and_then(|space| space.effective_active_pane_id())
            .map(|pane| pane.as_str().to_owned()),
        "url": app.document.current_url(&state.ui.window),
        "address": state.ui.address.text,
        "tabs": tabs,
        "panes": panes,
        "split": split,
        "notice": state.ui.notice,
        "sidebar_collapsed": state.ui.context_collapsed,
        "settings_open": settings::is_open(state),
        "library_open": library::is_open(state),
        "agent_connected": app.agent_clients > 0,
        "components_open": state.ui.components.open,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn state() -> State {
        State::new(
            std::rc::Rc::new(std::cell::RefCell::new(None)),
            std::rc::Rc::new(std::cell::RefCell::new(AttachmentState::Pending)),
            "https://control.example/".into(),
        )
    }

    #[test]
    fn snapshot_builds_titles_without_nested_app_borrows() {
        let state = state();
        let snapshot = snapshot(&state);
        assert_eq!(snapshot["tabs"].as_array().unwrap().len(), 1);
    }

    #[test]
    fn snapshot_reports_the_agent_and_approval_state_uat_checks() {
        let mut state = state();
        state
            .app
            .borrow_mut()
            .agent_activity
            .push(crab_agent::endpoint::AgentActivity {
                at: "2026-12-04T10:00:00Z".into(),
                tool: "click".into(),
                outcome: "allowed",
                target: Some("tab-1".into()),
            });
        state
            .ui
            .approvals
            .push(crab_agent::endpoint::ApprovalRequest {
                id: 7,
                tool: "fill".into(),
                capability: "act:page".into(),
                origin: Some("https://example.test/".into()),
                title: None,
                reason: "Type into the page".into(),
                created_at: "2026-12-04T10:00:00Z".into(),
                expires_in_seconds: 120,
            });
        let snapshot = snapshot(&state);
        assert_eq!(snapshot["agent_clients"], 0);
        assert_eq!(snapshot["agent_activity"][0]["tool"], "click");
        assert_eq!(snapshot["agent_activity"][0]["outcome"], "allowed");
        assert_eq!(snapshot["approvals"][0]["id"], 7);
        assert_eq!(snapshot["approvals"][0]["capability"], "act:page");
        assert_eq!(snapshot["find_open"], false);
        assert!(snapshot["loading"].is_boolean());
        assert!(
            snapshot["profile"]
                .as_str()
                .is_some_and(|value| !value.is_empty())
        );
    }

    #[test]
    fn overlay_control_ops_open_and_close_the_surfaces() {
        let mut state = state();
        let mut tx = Tx::default();
        run_op(
            &mut state,
            &mut tx,
            "open_library",
            &json!({"op": "open_library"}),
        );
        assert!(library::is_open(&state));
        run_op(
            &mut state,
            &mut tx,
            "close_library",
            &json!({"op": "close_library"}),
        );
        assert!(!library::is_open(&state));

        run_op(
            &mut state,
            &mut tx,
            "open_settings",
            &json!({"op": "open_settings"}),
        );
        assert!(settings::is_open(&state));
        run_op(
            &mut state,
            &mut tx,
            "close_settings",
            &json!({"op": "close_settings"}),
        );
        assert!(!settings::is_open(&state));
    }

    #[test]
    fn quit_control_op_shuts_down_all_windows() {
        let mut state = state();
        state.app.borrow_mut().open_windows = 2;
        let reply = run_op(
            &mut state,
            &mut Tx::default(),
            "quit",
            &json!({"op": "quit"}),
        );
        assert_eq!(reply["ok"], true);
        assert!(state.app.borrow().shutdown);
    }
}
