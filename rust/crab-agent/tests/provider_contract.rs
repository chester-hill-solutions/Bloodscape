#![cfg(unix)]

use crab_agent::{
    endpoint::ReadEndpoint,
    journey::{action_result, navigation_wait_result, own_tab_grant, NavigationObservation},
    provider::{BrowserProvider, ProviderCall, ProviderError, ProviderResult, ProviderStart},
};
use crab_protocol::{
    grant::{EngineProfileId, Transport},
    tool::{ToolProvenance, ToolResult},
};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    io::{Read, Write},
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    sync::Mutex,
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

static TEST_LOCK: Mutex<()> = Mutex::new(());
const TOOLS: &[&str] = &[
    "open_tab",
    "navigate",
    "wait_for_navigation",
    "get_page_text",
    "get_console",
    "list_frames",
    "list_tabs",
];

#[derive(Default)]
struct FakeProvider {
    begins: Vec<ProviderCall>,
    pending: BTreeMap<u64, ProviderCall>,
    completions: BTreeMap<u64, ProviderResult>,
    cancelled: Vec<u64>,
    disconnected: Vec<String>,
    polls_after_cancel: usize,
    next_ticket: u64,
    slow_open: bool,
    slow_read: bool,
    stop_during_call: bool,
    stop_on_completion: bool,
}

impl BrowserProvider for FakeProvider {
    fn stop_requested(&self) -> bool {
        self.stop_during_call && !self.begins.is_empty()
    }

    fn implemented_tools(&self) -> &[&str] {
        TOOLS
    }
    fn known_ids(&self) -> BTreeSet<String> {
        BTreeSet::from(["si_generated".into()])
    }

    fn begin(&mut self, call: &ProviderCall) -> ProviderStart {
        self.begins.push(call.clone());
        if (call.tool == "open_tab" && self.slow_open)
            || (call.tool == "list_tabs" && self.slow_read)
        {
            thread::sleep(Duration::from_millis(3_200));
        }
        if call.tool == "wait_for_navigation" {
            self.next_ticket += 1;
            let ticket = self.next_ticket;
            self.pending.insert(ticket, call.clone());
            ProviderStart::Pending(ticket)
        } else {
            let result = match call.tool.as_str() {
                "open_tab" => Ok(action_result(
                    "open_tab",
                    "si_generated",
                    Some("https://example.test/"),
                    "Opened a tab.",
                )),
                "navigate" => Ok(action_result(
                    "navigate",
                    "si_generated",
                    Some("https://example.test/next"),
                    "Navigating.",
                )),
                "list_tabs" => Ok(ToolResult {
                    tool: call.tool.clone(),
                    provenance: ToolProvenance::AppState,
                    data: json!({"tabs":[{"tab_id":"si_generated"}]}).to_string(),
                    note: None,
                    call_id: None,
                    outcome: None,
                    change: None,
                    injection_signal: None,
                }),
                _ => Ok(ToolResult {
                    tool: call.tool.clone(),
                    provenance: ToolProvenance::PageContent,
                    data: "{}".into(),
                    note: None,
                    call_id: None,
                    outcome: None,
                    change: None,
                    injection_signal: None,
                }),
            };
            ProviderStart::Complete(result)
        }
    }

    fn poll(&mut self, call: &ProviderCall, ticket: u64) -> Option<ProviderResult> {
        if self.cancelled.contains(&ticket) {
            self.polls_after_cancel += 1;
            return Some(Err(ProviderError::new("late", "late provider completion")));
        }
        if let Some(result) = self.completions.remove(&ticket) {
            self.stop_during_call = self.stop_on_completion;
            return Some(result);
        }
        assert_eq!(
            self.pending
                .get(&ticket)
                .map(|pending| pending.session_id.as_str()),
            Some(call.session_id.as_str())
        );
        None
    }

    fn cancel(&mut self, ticket: u64) {
        self.cancelled.push(ticket);
        self.pending.remove(&ticket);
    }
    fn disconnected(&mut self, session_id: &str) {
        self.disconnected.push(session_id.into());
    }
}

fn support_dir(label: &str) -> PathBuf {
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let path = std::env::temp_dir().join(format!(
        "crab-agent-provider-{label}-{}-{nonce}",
        std::process::id()
    ));
    fs::create_dir(&path).expect("create test support directory");
    path
}

fn request(id: u64, method: &str, params: Value) -> Value {
    json!({"jsonrpc":"2.0","id":id,"method":method,"params":params})
}

fn socket_path(support: &Path) -> PathBuf {
    let discovery: Value =
        serde_json::from_slice(&fs::read(support.join("rust-agent-journey.json")).unwrap())
            .unwrap();
    PathBuf::from(discovery["socket"].as_str().unwrap())
}

fn connect(support: &Path) -> UnixStream {
    let stream = UnixStream::connect(socket_path(support)).expect("connect journey endpoint");
    stream.set_nonblocking(true).expect("nonblocking client");
    stream
}

fn send(stream: &mut UnixStream, message: Value) {
    stream
        .write_all(format!("{message}\n").as_bytes())
        .expect("write endpoint request");
}

fn read_response(stream: &mut UnixStream, timeout: Duration) -> Option<Value> {
    let deadline = Instant::now() + timeout;
    let mut bytes = Vec::new();
    let mut chunk = [0u8; 8192];
    while Instant::now() < deadline {
        match stream.read(&mut chunk) {
            Ok(0) => return None,
            Ok(count) => {
                bytes.extend_from_slice(&chunk[..count]);
                if let Ok(value) = serde_json::from_slice(&bytes) {
                    return Some(value);
                }
                if let Some(end) = bytes.iter().position(|byte| *byte == b'\n') {
                    let line = String::from_utf8_lossy(&bytes[..end]);
                    panic!(
                        "invalid JSON-RPC response line ({} bytes), prefix: {:?}",
                        end,
                        &line[..line.len().min(160)]
                    );
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(2))
            }
            Err(_) => return None,
        }
    }
    None
}

fn exchange(
    endpoint: &mut ReadEndpoint,
    provider: &mut FakeProvider,
    stream: &mut UnixStream,
    message: Value,
) -> Value {
    send(stream, message);
    let deadline = Instant::now() + Duration::from_secs(3);
    loop {
        endpoint.poll_provider(provider);
        if let Some(response) = read_response(stream, Duration::from_millis(3)) {
            return response;
        }
        assert!(Instant::now() < deadline, "endpoint reply timeout");
    }
}

fn initialize(
    endpoint: &mut ReadEndpoint,
    provider: &mut FakeProvider,
    stream: &mut UnixStream,
) -> Value {
    exchange(
        endpoint,
        provider,
        stream,
        request(
            1,
            "initialize",
            json!({"protocolVersion":"2025-11-25","clientInfo":{"name":"provider-contract"}}),
        ),
    )
}

fn envelope(response: &Value) -> Value {
    serde_json::from_str(
        response
            .pointer("/result/content/0/text")
            .and_then(Value::as_str)
            .expect("result text"),
    )
    .unwrap()
}

#[test]
fn journey_endpoint_is_separate_and_exposes_only_provider_implemented_tools() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    let support = support_dir("discovery");
    let grant = own_tab_grant(
        EngineProfileId {
            raw_value: "pf_agent_test".into(),
        },
        Transport::Stdio,
    );
    assert!(
        ReadEndpoint::start(&support, grant.clone()).is_err(),
        "read endpoint must refuse the action grant"
    );
    let mut endpoint =
        ReadEndpoint::start_journey(&support, grant).expect("start opt-in journey endpoint");
    let discovery: Value =
        serde_json::from_slice(&fs::read(support.join("rust-agent-journey.json")).unwrap())
            .unwrap();
    assert_eq!(discovery["read_only"], false);
    assert_eq!(
        discovery["scope"],
        "disposable-agent-profile-journey-preview"
    );
    assert!(!support.join("rust-agent-read.json").exists());

    let mut provider = FakeProvider::default();
    let mut stream = connect(&support);
    assert_eq!(
        initialize(&mut endpoint, &mut provider, &mut stream)["result"]["protocolVersion"],
        "2025-11-25"
    );
    // The complete catalog is contract-tested in wire_contract. Inspect the
    // actual revision-specific wire value here without pushing its >60 KiB
    // catalog response through the local socket framing helper.
    let list = crab_agent::wire::tools_list("2025-11-25");
    assert_eq!(list["tools"].as_array().unwrap().len(), 70);
    let caps = exchange(
        &mut endpoint,
        &mut provider,
        &mut stream,
        request(
            3,
            "tools/call",
            json!({"name":"capabilities","arguments":{}}),
        ),
    );
    let caps: Value = serde_json::from_str(envelope(&caps)["data"].as_str().unwrap()).unwrap();
    assert_eq!(caps["read_only"], false);
    assert_eq!(caps["capabilities"].as_array().unwrap().len(), 3);
    let names = caps["tools"]
        .as_array()
        .unwrap()
        .iter()
        .map(|tool| tool["name"].as_str().unwrap())
        .collect::<BTreeSet<_>>();
    assert_eq!(
        names,
        BTreeSet::from([
            "capabilities",
            "open_tab",
            "navigate",
            "wait_for_navigation",
            "get_page_text",
            "get_console",
            "list_frames",
            "list_tabs"
        ])
    );
    drop(stream);
    endpoint.poll_provider(&mut provider);
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn refused_page_action_never_reaches_provider_but_success_is_stamped_and_audited() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    let support = support_dir("policy");
    let grant = own_tab_grant(
        EngineProfileId {
            raw_value: "pf_agent_test".into(),
        },
        Transport::Stdio,
    );
    let mut endpoint = ReadEndpoint::start_journey(&support, grant).unwrap();
    let mut provider = FakeProvider::default();
    let mut stream = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut stream);

    let refused = exchange(
        &mut endpoint,
        &mut provider,
        &mut stream,
        request(
            2,
            "tools/call",
            json!({"name":"click","arguments":{"tab_id":"si_generated","handle":"eh_fake"}}),
        ),
    );
    assert_eq!(refused["result"]["isError"], true);
    assert_eq!(refused["result"]["structuredContent"]["code"], "denied");
    assert!(
        provider.begins.is_empty(),
        "missing act:page must be denied before dispatch"
    );

    let opened = exchange(
        &mut endpoint,
        &mut provider,
        &mut stream,
        request(
            3,
            "tools/call",
            json!({"name":"open_tab","arguments":{"url":"https://example.test/"}}),
        ),
    );
    let tool = envelope(&opened);
    assert!(tool["call_id"].as_str().unwrap().starts_with("call_"));
    assert_eq!(opened["result"]["structuredContent"], tool);
    assert_eq!(provider.begins.last().unwrap().tool, "open_tab");
    let audit = fs::read_to_string(support.join("rust-agent-audit.jsonl")).unwrap();
    assert!(audit.contains(&tool["call_id"].as_str().unwrap()));
    assert!(audit.contains("\"outcome\":\"allowed\""));
    assert!(audit.contains("\"outcome\":\"denied\""));
    assert!(
        !audit.contains("https://example.test/"),
        "raw URL arguments are never persisted"
    );
    drop(stream);
    endpoint.poll_provider(&mut provider);
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn slow_synchronous_action_reports_unknown_then_allows_inspection_and_audits_failure() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    let support = support_dir("slow-open");
    let grant = own_tab_grant(
        EngineProfileId {
            raw_value: "pf_agent_test".into(),
        },
        Transport::Stdio,
    );
    let mut endpoint = ReadEndpoint::start_journey(&support, grant).unwrap();
    let mut provider = FakeProvider {
        slow_open: true,
        ..FakeProvider::default()
    };
    let mut stream = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut stream);

    // The socket worker's three-second action budget expires while the main-thread
    // provider is still inside begin(). The caller receives uncertainty, not a
    // retryable generic timeout or a false success.
    let response = exchange(
        &mut endpoint,
        &mut provider,
        &mut stream,
        request(
            2,
            "tools/call",
            json!({"name":"open_tab","arguments":{"url":"https://example.test/"}}),
        ),
    );
    assert_eq!(response["id"], 2);
    assert_eq!(response["result"]["isError"], true);
    assert_eq!(
        response["result"]["structuredContent"]["code"],
        "outcome_unknown"
    );
    assert_eq!(provider.begins.len(), 1);

    // The connection remains usable to inspect current browser state after the
    // ambiguous action result.
    let inspected = exchange(
        &mut endpoint,
        &mut provider,
        &mut stream,
        request(3, "tools/call", json!({"name":"list_tabs","arguments":{}})),
    );
    let inspection: Value =
        serde_json::from_str(envelope(&inspected)["data"].as_str().unwrap()).unwrap();
    assert_eq!(inspection["tabs"][0]["tab_id"], "si_generated");

    let audit_log = fs::read_to_string(support.join("rust-agent-audit.jsonl")).unwrap();
    let mut lines = audit_log
        .lines()
        .map(|line| serde_json::from_str::<Value>(line).unwrap());
    let open_audit = lines.find(|entry| entry["tool"] == "open_tab").unwrap();
    assert_eq!(open_audit["outcome"], "failed");
    let call_id = open_audit["call_id"].as_str().unwrap();
    assert!(call_id.starts_with("call_"));
    assert!(!open_audit.to_string().contains("https://example.test/"));
    drop(stream);
    endpoint.poll_provider(&mut provider);
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn stop_during_dispatch_withholds_results_and_does_not_replay() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    for (name, code) in [
        ("list_tabs", "session_ended"),
        ("open_tab", "outcome_unknown"),
    ] {
        let support = support_dir(name);
        let grant = own_tab_grant(
            EngineProfileId {
                raw_value: "pf_agent_test".into(),
            },
            Transport::Stdio,
        );
        let mut endpoint = ReadEndpoint::start_journey(&support, grant).unwrap();
        let mut provider = FakeProvider {
            stop_during_call: true,
            ..FakeProvider::default()
        };
        let mut stream = connect(&support);
        initialize(&mut endpoint, &mut provider, &mut stream);
        let response = exchange(
            &mut endpoint,
            &mut provider,
            &mut stream,
            request(2, "tools/call", json!({"name":name,"arguments":{}})),
        );
        assert_eq!(response["result"]["structuredContent"]["code"], code);
        assert_eq!(response["result"]["structuredContent"]["retryable"], false);
        assert!(!response.to_string().contains("si_generated"));
        endpoint.stop_provider(&mut provider);
        assert_eq!(provider.begins.len(), 1);
        drop(stream);
        drop(endpoint);
        fs::remove_dir_all(support).unwrap();
    }
}

#[test]
fn expired_synchronous_read_does_not_release_provider_result() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    let support = support_dir("slow-read");
    let grant = own_tab_grant(
        EngineProfileId {
            raw_value: "pf_agent_test".into(),
        },
        Transport::Stdio,
    );
    let mut endpoint = ReadEndpoint::start_journey(&support, grant).unwrap();
    let mut provider = FakeProvider {
        slow_read: true,
        ..FakeProvider::default()
    };
    let mut stream = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut stream);

    let response = exchange(
        &mut endpoint,
        &mut provider,
        &mut stream,
        request(2, "tools/call", json!({"name":"list_tabs","arguments":{}})),
    );
    assert_eq!(response["result"]["isError"], true);
    assert_eq!(
        response["result"]["structuredContent"]["code"], "timed_out",
        "a stale read is withheld without turning it into an action ambiguity"
    );
    // The socket also times out independently. Verify the provider did not
    // record a successful late disclosure after the socket stopped waiting.
    assert_eq!(endpoint.activity().first().unwrap().outcome, "failed");
    assert!(!response.to_string().contains("si_generated"));
    assert_eq!(provider.begins.len(), 1);
    drop(stream);
    endpoint.poll_provider(&mut provider);
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn pending_wait_completion_uses_same_wire_and_audit_call_identity() {
    complete_wait(false);
}

#[test]
fn stop_during_pending_completion_withholds_page_data() {
    complete_wait(true);
}

fn complete_wait(stop_on_completion: bool) {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    let support = support_dir("pending-success");
    let grant = own_tab_grant(
        EngineProfileId {
            raw_value: "pf_agent_test".into(),
        },
        Transport::Stdio,
    );
    let mut endpoint = ReadEndpoint::start_journey(&support, grant).unwrap();
    let mut provider = FakeProvider::default();
    let mut stream = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut stream);
    send(
        &mut stream,
        request(
            2,
            "tools/call",
            json!({"name":"wait_for_navigation","arguments":{"tab_id":"si_generated","timeout_ms":1000}}),
        ),
    );
    let wait_until_pending = Instant::now() + Duration::from_secs(2);
    while provider.pending.is_empty() && Instant::now() < wait_until_pending {
        endpoint.poll_provider(&mut provider);
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(provider.pending.len(), 1);
    let ticket = *provider.pending.keys().next().unwrap();
    let call = provider.pending.get(&ticket).unwrap().clone();
    provider.stop_on_completion = stop_on_completion;
    provider.completions.insert(
        ticket,
        Ok(navigation_wait_result(
            "si_generated",
            &NavigationObservation {
                url: Some("https://example.test/".into()),
                title: "Example".into(),
                is_loading: false,
                timed_out: false,
                observed_at: "2026-11-14T12:00:00.000Z".into(),
            },
        )),
    );
    endpoint.poll_provider(&mut provider);
    let response =
        read_response(&mut stream, Duration::from_secs(2)).expect("pending reply after completion");
    let audit = fs::read_to_string(support.join("rust-agent-audit.jsonl")).unwrap();
    assert!(audit.contains(&call.call_id));
    if stop_on_completion {
        assert_eq!(
            response["result"]["structuredContent"]["code"],
            "session_ended"
        );
        assert!(!response.to_string().contains("example.test"));
        assert!(audit.contains("\"outcome\":\"denied\""));
        endpoint.stop_provider(&mut provider);
    } else {
        let tool = envelope(&response);
        assert_eq!(tool["tool"], "wait_for_navigation");
        assert_eq!(tool["call_id"], call.call_id);
        assert_eq!(response["result"]["structuredContent"], tool);
        assert!(audit.contains("\"outcome\":\"allowed\""));
    }
    drop(stream);
    endpoint.poll_provider(&mut provider);
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn disconnect_cancels_pending_wait_and_drops_late_completion_without_reply() {
    cancel_pending(false);
}

#[test]
fn operator_stop_cancels_pending_wait_and_retires_authority() {
    cancel_pending(true);
}

fn cancel_pending(operator_stop: bool) {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    let support = support_dir("pending-disconnect");
    let grant = own_tab_grant(
        EngineProfileId {
            raw_value: "pf_agent_test".into(),
        },
        Transport::Stdio,
    );
    let mut endpoint = ReadEndpoint::start_journey(&support, grant).unwrap();
    let mut provider = FakeProvider::default();
    let mut stream = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut stream);
    send(
        &mut stream,
        request(
            2,
            "tools/call",
            json!({"name":"wait_for_navigation","arguments":{"tab_id":"si_generated","timeout_ms":30000}}),
        ),
    );
    let deadline = Instant::now() + Duration::from_secs(2);
    while provider.pending.is_empty() && Instant::now() < deadline {
        endpoint.poll_provider(&mut provider);
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(provider.pending.len(), 1);
    let call = provider.pending.values().next().unwrap().clone();
    let ticket = *provider.pending.keys().next().unwrap();
    if operator_stop {
        endpoint.stop_provider(&mut provider);
        assert_eq!(endpoint.connection_count(), 0);
    } else {
        stream.shutdown(std::net::Shutdown::Both).unwrap();
    }
    drop(stream);
    let deadline = Instant::now() + Duration::from_secs(2);
    while !provider.cancelled.contains(&ticket) && Instant::now() < deadline {
        endpoint.poll_provider(&mut provider);
        thread::sleep(Duration::from_millis(2));
    }
    endpoint.poll_provider(&mut provider);
    assert!(provider.cancelled.contains(&ticket));
    assert!(provider.disconnected.contains(&call.session_id));
    assert_eq!(
        provider.polls_after_cancel, 0,
        "late completion must not be polled after cancellation"
    );
    assert!(
        provider.pending.is_empty(),
        "disconnect detaches session ownership in provider"
    );
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn concurrent_connections_receive_distinct_provider_session_ids() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    let support = support_dir("two-sessions");
    let grant = own_tab_grant(
        EngineProfileId {
            raw_value: "pf_agent_test".into(),
        },
        Transport::Stdio,
    );
    let mut endpoint = ReadEndpoint::start_journey(&support, grant).unwrap();
    let mut provider = FakeProvider::default();
    let mut first = connect(&support);
    let mut second = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut first);
    initialize(&mut endpoint, &mut provider, &mut second);
    exchange(
        &mut endpoint,
        &mut provider,
        &mut first,
        request(2, "tools/call", json!({"name":"open_tab","arguments":{}})),
    );
    exchange(
        &mut endpoint,
        &mut provider,
        &mut second,
        request(2, "tools/call", json!({"name":"open_tab","arguments":{}})),
    );
    let session_ids = provider
        .begins
        .iter()
        .map(|call| call.session_id.as_str())
        .collect::<BTreeSet<_>>();
    assert_eq!(
        session_ids.len(),
        2,
        "transport connections must never share tab-owner identity"
    );
    drop(first);
    drop(second);
    endpoint.poll_provider(&mut provider);
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}
