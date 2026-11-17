#![cfg(unix)]
//! Approval parking is exercised through the real socket and endpoint loop with
//! a stub provider, so no CEF/browser is needed.

use crab_agent::{
    endpoint::{ApprovalDecision, ReadEndpoint},
    interaction::interaction_grant,
    provider::{ApprovalSubject, BrowserProvider, ProviderCall, ProviderResult, ProviderStart},
};
use crab_protocol::{
    grant::{EngineProfileId, Transport},
    tool::{ToolProvenance, ToolResult},
};
use serde_json::{json, Value};
use std::{
    collections::BTreeSet,
    fs,
    io::{Read, Write},
    os::unix::net::UnixStream,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicUsize, Ordering},
        Arc, Mutex,
    },
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

static TEST_LOCK: Mutex<()> = Mutex::new(());

#[derive(Default)]
struct StubProvider {
    begin_calls: Arc<AtomicUsize>,
    subject: Option<ApprovalSubject>,
}

impl BrowserProvider for StubProvider {
    fn implemented_tools(&self) -> &[&str] {
        &["capabilities", "click"]
    }
    fn known_ids(&self) -> BTreeSet<String> {
        BTreeSet::new()
    }
    fn begin(&mut self, call: &ProviderCall) -> ProviderStart {
        self.begin_calls.fetch_add(1, Ordering::SeqCst);
        ProviderStart::Complete(Ok(ToolResult {
            tool: call.tool.clone(),
            provenance: ToolProvenance::PageContent,
            data: json!({"tab_id":"tb_test","delivered":true}).to_string(),
            note: None,
            call_id: None,
            outcome: None,
            change: None,
            injection_signal: None,
        }))
    }
    fn poll(&mut self, _: &ProviderCall, _: u64) -> Option<ProviderResult> {
        None
    }
    fn cancel(&mut self, _: u64) {}
    fn disconnected(&mut self, _: &str) {}
    fn approval_subject(&self, _: &ProviderCall) -> Option<ApprovalSubject> {
        self.subject.clone()
    }
}

fn support_dir(label: &str) -> PathBuf {
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let path = std::env::temp_dir().join(format!(
        "crab-approval-{label}-{}-{nonce}",
        std::process::id()
    ));
    fs::create_dir(&path).expect("create support directory");
    path
}

fn start(support: &Path) -> ReadEndpoint {
    ReadEndpoint::start_interaction(
        support,
        interaction_grant(
            EngineProfileId {
                raw_value: "pf_approval_contract".into(),
            },
            Transport::Stdio,
        ),
    )
    .expect("start interaction endpoint")
}

fn connect(support: &Path) -> UnixStream {
    let discovery: Value = serde_json::from_slice(
        &fs::read(support.join("rust-agent-interaction.json")).expect("read discovery"),
    )
    .expect("decode discovery");
    let path = PathBuf::from(discovery["socket"].as_str().expect("socket path"));
    let stream = UnixStream::connect(path).expect("connect endpoint");
    stream.set_nonblocking(true).expect("nonblocking client");
    stream
}

fn request(id: u64, method: &str, params: Value) -> Value {
    json!({"jsonrpc":"2.0","id":id,"method":method,"params":params})
}

/// Poll the endpoint and read one reply. `None` while nothing arrived.
fn try_reply(
    endpoint: &mut ReadEndpoint,
    provider: &mut StubProvider,
    stream: &mut UnixStream,
    pending: &mut Vec<u8>,
) -> Option<Value> {
    endpoint.poll_provider(provider);
    let mut chunk = [0u8; 16 * 1024];
    match stream.read(&mut chunk) {
        Ok(0) => panic!("endpoint closed"),
        Ok(count) => {
            pending.extend_from_slice(&chunk[..count]);
            let end = pending.iter().position(|byte| *byte == b'\n')?;
            Some(serde_json::from_slice(&pending[..end]).expect("decode response"))
        }
        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => None,
        Err(error) => panic!("read endpoint response: {error}"),
    }
}

fn initialize(endpoint: &mut ReadEndpoint, provider: &mut StubProvider, stream: &mut UnixStream) {
    stream
        .write_all(
            format!(
                "{}\n",
                request(
                    1,
                    "initialize",
                    json!({"protocolVersion":"2025-11-25","clientInfo":{"name":"approval-test"}}),
                )
            )
            .as_bytes(),
        )
        .unwrap();
    let deadline = Instant::now() + Duration::from_secs(3);
    let mut pending = Vec::new();
    loop {
        if try_reply(endpoint, provider, stream, &mut pending).is_some() {
            return;
        }
        assert!(Instant::now() < deadline, "initialize timed out");
        thread::sleep(Duration::from_millis(2));
    }
}

fn call_click(
    endpoint: &mut ReadEndpoint,
    provider: &mut StubProvider,
    stream: &mut UnixStream,
    id: u64,
    pending: &mut Vec<u8>,
) -> Value {
    stream
        .write_all(
            format!(
                "{}\n",
                request(
                    id,
                    "tools/call",
                    json!({"name":"click","arguments":{"tab_id":"tb_test","handle":"eh_1"}}),
                )
            )
            .as_bytes(),
        )
        .unwrap();
    let deadline = Instant::now() + Duration::from_secs(3);
    loop {
        if let Some(reply) = try_reply(endpoint, provider, stream, pending) {
            return reply;
        }
        assert!(Instant::now() < deadline, "click reply timed out");
        thread::sleep(Duration::from_millis(2));
    }
}

fn wait_for_request(
    endpoint: &mut ReadEndpoint,
    provider: &mut StubProvider,
) -> crab_agent::endpoint::ApprovalRequest {
    let deadline = Instant::now() + Duration::from_secs(3);
    loop {
        let mut requests = endpoint.take_approval_requests();
        if !requests.is_empty() {
            assert_eq!(endpoint.approval_count(), 1);
            return requests.remove(0);
        }
        assert!(Instant::now() < deadline, "approval request never appeared");
        endpoint.poll_provider(provider);
        thread::sleep(Duration::from_millis(2));
    }
}

#[test]
fn sensitive_action_waits_for_allow_and_session_allow_persists() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = support_dir("allow");
    let mut endpoint = start(&support);
    let mut provider = StubProvider {
        begin_calls: Arc::new(AtomicUsize::new(0)),
        subject: Some(ApprovalSubject {
            origin: Some("https://bank.example".into()),
            title: Some("Account overview".into()),
            reason: "Sensitive site.".into(),
        }),
    };
    let mut stream = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut stream);

    stream
        .write_all(
            format!(
                "{}\n",
                request(
                    2,
                    "tools/call",
                    json!({"name":"click","arguments":{"tab_id":"tb_test","handle":"eh_1"}}),
                )
            )
            .as_bytes(),
        )
        .unwrap();
    let parked = wait_for_request(&mut endpoint, &mut provider);
    assert_eq!(parked.tool, "click");
    assert_eq!(parked.origin.as_deref(), Some("https://bank.example"));
    assert_eq!(parked.capability, "act:page");
    assert_eq!(provider.begin_calls.load(Ordering::SeqCst), 0);

    let mut pending = Vec::new();
    assert!(endpoint.resolve_approval(parked.id, ApprovalDecision::AllowOnce, &mut provider));
    let deadline = Instant::now() + Duration::from_secs(3);
    let mut allowed = None;
    while allowed.is_none() {
        allowed = try_reply(&mut endpoint, &mut provider, &mut stream, &mut pending);
        assert!(Instant::now() < deadline, "allowed click never replied");
        thread::sleep(Duration::from_millis(2));
    }
    assert!(allowed.unwrap()["result"].is_object());
    assert_eq!(provider.begin_calls.load(Ordering::SeqCst), 1);

    // Allow once does not persist: the next click parks again.
    stream
        .write_all(
            format!(
                "{}\n",
                request(
                    3,
                    "tools/call",
                    json!({"name":"click","arguments":{"tab_id":"tb_test","handle":"eh_1"}}),
                )
            )
            .as_bytes(),
        )
        .unwrap();
    let _second = wait_for_request(&mut endpoint, &mut provider);
    assert_eq!(provider.begin_calls.load(Ordering::SeqCst), 1);
    drop(stream);
    let deadline = Instant::now() + Duration::from_secs(3);
    while endpoint.approval_count() != 0 {
        endpoint.poll_provider(&mut provider);
        assert!(
            Instant::now() < deadline,
            "disconnect left an approval parked"
        );
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(provider.begin_calls.load(Ordering::SeqCst), 1);
    fs::remove_dir_all(support).ok();
}

#[test]
fn deny_never_dispatches_and_disconnect_ends_the_approval() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = support_dir("deny");
    let mut endpoint = start(&support);
    let mut provider = StubProvider {
        begin_calls: Arc::new(AtomicUsize::new(0)),
        subject: Some(ApprovalSubject {
            origin: Some("https://mail.google.com".into()),
            title: None,
            reason: "Sensitive site.".into(),
        }),
    };
    let mut stream = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut stream);

    stream
        .write_all(
            format!(
                "{}\n",
                request(
                    2,
                    "tools/call",
                    json!({"name":"click","arguments":{"tab_id":"tb_test","handle":"eh_1"}}),
                )
            )
            .as_bytes(),
        )
        .unwrap();
    let parked = wait_for_request(&mut endpoint, &mut provider);
    assert!(endpoint.resolve_approval(parked.id, ApprovalDecision::Deny, &mut provider));
    let mut pending = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(3);
    let mut denied = None;
    while denied.is_none() {
        denied = try_reply(&mut endpoint, &mut provider, &mut stream, &mut pending);
        assert!(Instant::now() < deadline, "denied click never replied");
        thread::sleep(Duration::from_millis(2));
    }
    let denied = denied.unwrap();
    assert_eq!(denied["result"]["isError"], true, "{denied}");
    assert_eq!(denied["result"]["structuredContent"]["code"], "denied");
    assert_eq!(provider.begin_calls.load(Ordering::SeqCst), 0);

    // A second call parks, then the client disconnects: it must not dispatch.
    stream
        .write_all(
            format!(
                "{}\n",
                request(
                    3,
                    "tools/call",
                    json!({"name":"click","arguments":{"tab_id":"tb_test","handle":"eh_1"}}),
                )
            )
            .as_bytes(),
        )
        .unwrap();
    let _parked = wait_for_request(&mut endpoint, &mut provider);
    drop(stream);
    let deadline = Instant::now() + Duration::from_secs(3);
    while endpoint.approval_count() != 0 {
        endpoint.poll_provider(&mut provider);
        assert!(
            Instant::now() < deadline,
            "disconnect left an approval parked"
        );
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(provider.begin_calls.load(Ordering::SeqCst), 0);
    fs::remove_dir_all(support).ok();
}

#[test]
fn session_allow_is_remembered_for_the_same_origin() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = support_dir("session");
    let mut endpoint = start(&support);
    let mut provider = StubProvider {
        begin_calls: Arc::new(AtomicUsize::new(0)),
        subject: Some(ApprovalSubject {
            origin: Some("https://bank.example".into()),
            title: None,
            reason: "Sensitive site.".into(),
        }),
    };
    let mut stream = connect(&support);
    initialize(&mut endpoint, &mut provider, &mut stream);

    stream
        .write_all(
            format!(
                "{}\n",
                request(
                    2,
                    "tools/call",
                    json!({"name":"click","arguments":{"tab_id":"tb_test","handle":"eh_1"}}),
                )
            )
            .as_bytes(),
        )
        .unwrap();
    let parked = wait_for_request(&mut endpoint, &mut provider);
    assert!(endpoint.resolve_approval(parked.id, ApprovalDecision::AllowSession, &mut provider));
    let mut pending = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(3);
    while endpoint.approval_count() != 0 && Instant::now() < deadline {
        endpoint.poll_provider(&mut provider);
        thread::sleep(Duration::from_millis(2));
    }
    while try_reply(&mut endpoint, &mut provider, &mut stream, &mut pending).is_none() {
        assert!(Instant::now() < deadline, "allowed click never replied");
        thread::sleep(Duration::from_millis(2));
    }

    // Same origin, same session: no second sheet.
    let reply = call_click(
        &mut endpoint,
        &mut provider,
        &mut stream,
        3,
        &mut Vec::new(),
    );
    assert!(reply["result"].is_object(), "second click should dispatch");
    assert!(endpoint.take_approval_requests().is_empty());
    assert_eq!(provider.begin_calls.load(Ordering::SeqCst), 2);
    fs::remove_dir_all(support).ok();
}
