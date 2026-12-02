#![cfg(unix)]

use crab_agent::{
    endpoint::ReadEndpoint,
    policy::read_only_grant,
    reads::{LiveFailure, LiveTab, ReadContext},
};
use crab_protocol::grant::{EngineProfileId, Transport};
use crab_state::{EngineProfileID, PaneID, SidebarItemID, SpaceID, WindowID, WorkspaceDocument};
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    fs,
    io::{Read, Write},
    os::unix::net::{UnixListener, UnixStream},
    path::{Path, PathBuf},
    sync::Mutex,
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

static TEST_LOCK: Mutex<()> = Mutex::new(());

struct Fixture {
    document: WorkspaceDocument,
    window: WindowID,
    live: BTreeMap<String, LiveTab>,
}

impl Fixture {
    fn new() -> Self {
        let profile = EngineProfileID::new("pf_endpoint_contract");
        let window = WindowID::new("ws_endpoint_contract");
        let space = SpaceID::new("sp_endpoint_contract");
        let pane = PaneID::new("pn_endpoint_contract");
        let item = SidebarItemID::new("si_endpoint_contract");
        let document = WorkspaceDocument::bootstrap_single_tab(
            profile.clone(),
            "Disposable Agent",
            "endpoint-contract-profile",
            window.clone(),
            space,
            pane,
            item.clone(),
            "Stored title",
            Some("https://stored.example/".into()),
        );
        let mut value = document.to_value().expect("serialize fixture");
        value["document"]["profiles"][0]["isAgentProfile"] = json!(true);
        value["document"]["windows"][0]["spaces"][0]["unpinned"][0]["customTitle"] = Value::Null;
        let document = WorkspaceDocument::from_json(&value.to_string()).expect("agent document");
        let live = BTreeMap::from([(
            item.as_str().into(),
            LiveTab {
                engine_tab_id: Some("tb_endpoint_contract".into()),
                title: "Measured CEF title".into(),
                url: "https://measured.example/path".into(),
                is_loading: false,
                can_go_back: true,
                can_go_forward: false,
                progress: 1.0,
                is_muted: true,
                zoom_factor: Some(1.2),
                last_page_read_timed_out_at: None,
                failure: Some(LiveFailure {
                    code: -105,
                    message: "name not resolved".into(),
                    url: "https://measured.example/path".into(),
                }),
            },
        )]);
        Self {
            document,
            window,
            live,
        }
    }

    fn with_live_title(title: String) -> Self {
        let mut fixture = Self::new();
        fixture
            .live
            .get_mut("si_endpoint_contract")
            .expect("fixture tab")
            .title = title;
        fixture
    }

    fn context(&self) -> ReadContext<'_> {
        ReadContext {
            document: &self.document,
            active_window: &self.window,
            live: &self.live,
        }
    }
}

fn support_dir(label: &str) -> PathBuf {
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let path = std::env::temp_dir().join(format!(
        "crab-agent-endpoint-{label}-{}-{nonce}",
        std::process::id()
    ));
    fs::create_dir(&path).expect("create test support directory");
    path
}

fn start(support: &Path) -> ReadEndpoint {
    ReadEndpoint::start(
        support,
        read_only_grant(
            EngineProfileId {
                raw_value: "pf_endpoint_contract".into(),
            },
            Transport::Stdio,
        ),
    )
    .expect("start endpoint")
}

fn socket_path(support: &Path) -> PathBuf {
    let discovery: Value = serde_json::from_slice(
        &fs::read(support.join("rust-agent-read.json")).expect("read discovery"),
    )
    .expect("decode discovery");
    PathBuf::from(discovery["socket"].as_str().expect("socket path"))
}

fn connect(support: &Path) -> UnixStream {
    let stream = UnixStream::connect(socket_path(support)).expect("connect local endpoint");
    stream.set_nonblocking(true).expect("nonblocking client");
    stream
}

fn request(id: u64, method: &str, params: Value) -> Value {
    json!({"jsonrpc":"2.0","id":id,"method":method,"params":params})
}

fn exchange(
    endpoint: &mut ReadEndpoint,
    fixture: &Fixture,
    stream: &mut UnixStream,
    message: Value,
) -> Value {
    stream
        .write_all(format!("{}\n", message).as_bytes())
        .expect("write request");
    let deadline = Instant::now() + Duration::from_secs(3);
    let mut pending = Vec::new();
    let mut chunk = [0u8; 16 * 1024];
    loop {
        endpoint.poll(&fixture.context());
        match stream.read(&mut chunk) {
            Ok(0) => panic!(
                "endpoint closed before replying to {} id={}",
                message["method"], message["id"]
            ),
            Ok(count) => {
                pending.extend_from_slice(&chunk[..count]);
                if let Some(end) = pending.iter().position(|byte| *byte == b'\n') {
                    return serde_json::from_slice(&pending[..end]).expect("decode response");
                }
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                assert!(Instant::now() < deadline, "endpoint response timed out");
                thread::sleep(Duration::from_millis(2));
            }
            Err(error) => panic!("read endpoint response: {error}"),
        }
    }
}

fn call(
    endpoint: &mut ReadEndpoint,
    fixture: &Fixture,
    stream: &mut UnixStream,
    id: u64,
    name: &str,
    arguments: Value,
) -> Value {
    exchange(
        endpoint,
        fixture,
        stream,
        request(id, "tools/call", json!({"name":name,"arguments":arguments})),
    )
}

fn tool_envelope(response: &Value) -> Value {
    let text = response["result"]["content"][0]["text"]
        .as_str()
        .expect("tool response text");
    serde_json::from_str(text).expect("decode ToolResult envelope")
}

fn assert_error_envelope(response: &Value) {
    let structured = &response["result"]["structuredContent"];
    for key in ["tool", "provenance", "data"] {
        assert!(structured.get(key).is_some(), "missing {key}: {structured}");
    }
    assert!(
        structured["data"].is_string(),
        "error data must be a string"
    );
}

fn poll_until_disconnected(endpoint: &mut ReadEndpoint, fixture: &Fixture) {
    let deadline = Instant::now() + Duration::from_secs(2);
    while endpoint.connection_count() != 0 && Instant::now() < deadline {
        endpoint.poll(&fixture.context());
        thread::sleep(Duration::from_millis(2));
    }
    endpoint.poll(&fixture.context());
    assert_eq!(endpoint.connection_count(), 0);
}

#[test]
fn read_endpoint_serves_live_tab_and_audits_denied_writer_without_raw_url() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = support_dir("roundtrip");
    let fixture = Fixture::new();
    let mut endpoint = start(&support);
    let mut stream = connect(&support);

    let initialized = exchange(
        &mut endpoint,
        &fixture,
        &mut stream,
        request(
            1,
            "initialize",
            json!({"protocolVersion":"2025-11-25","clientInfo":{"name":"contract-test"}}),
        ),
    );
    assert_eq!(initialized["result"]["protocolVersion"], "2025-11-25");

    let tools = exchange(
        &mut endpoint,
        &fixture,
        &mut stream,
        request(2, "tools/list", json!({})),
    );
    let tools = tools["result"]["tools"].as_array().unwrap();
    assert_eq!(tools.len(), 70);
    let tabs = tools
        .iter()
        .find(|tool| tool["name"] == "list_tabs")
        .unwrap();
    assert_eq!(tabs["title"], "List tabs");
    assert_eq!(tabs["annotations"]["readOnlyHint"], true);
    assert!(tabs["outputSchema"].is_object());

    let listed = call(
        &mut endpoint,
        &fixture,
        &mut stream,
        3,
        "list_tabs",
        json!({}),
    );
    let listed = tool_envelope(&listed);
    let tab = &serde_json::from_str::<Value>(listed["data"].as_str().unwrap()).unwrap()["tabs"][0];
    assert_eq!(tab["title"], "Measured CEF title");
    assert_eq!(tab["url"], "https://measured.example/path");
    assert_eq!(tab["tab_id"], "tb_endpoint_contract");

    let fetched = call(
        &mut endpoint,
        &fixture,
        &mut stream,
        4,
        "get_tab",
        json!({"tab_id":"si_endpoint_contract"}),
    );
    assert_eq!(fetched["result"]["structuredContent"]["tool"], "get_tab");
    let fetched = tool_envelope(&fetched);
    let data: Value = serde_json::from_str(fetched["data"].as_str().unwrap()).unwrap();
    assert_eq!(data["live"]["is_loading"], false);
    assert_eq!(data["live"]["progress"], 1.0);
    assert_eq!(data["live"]["is_muted"], true);
    assert_eq!(data["live"]["zoom_factor"], 1.2);
    assert_eq!(data["live"]["failure"]["code"], -105);
    assert_eq!(
        data["live"]["failure"]["url"],
        "https://measured.example/path"
    );

    let unknown = call(
        &mut endpoint,
        &fixture,
        &mut stream,
        5,
        "not_a_tool",
        json!({}),
    );
    assert_eq!(unknown["result"]["isError"], true);
    assert_eq!(
        unknown["result"]["structuredContent"]["code"],
        "unknown_tool"
    );
    assert_error_envelope(&unknown);

    let after_unknown = call(
        &mut endpoint,
        &fixture,
        &mut stream,
        6,
        "list_tabs",
        json!({}),
    );
    assert_eq!(tool_envelope(&after_unknown)["tool"], "list_tabs");

    let denied = call(
        &mut endpoint,
        &fixture,
        &mut stream,
        7,
        "open_tab",
        json!({"url":"https://must-not-leak.example/"}),
    );
    assert_eq!(denied["result"]["isError"], true);
    assert_eq!(denied["result"]["structuredContent"]["code"], "denied");
    assert_error_envelope(&denied);
    drop(stream);
    poll_until_disconnected(&mut endpoint, &fixture);

    let audit = fs::read_to_string(support.join("rust-agent-audit.jsonl")).expect("audit log");
    assert!(audit.contains("list_tabs"));
    assert!(audit.contains("open_tab"));
    assert!(audit.contains("\"outcome\":\"denied\""));
    assert!(!audit.contains("https://must-not-leak.example/"));
    assert!(!audit.contains("https://measured.example/path"));
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn oversized_live_get_tab_is_a_classified_tool_failure_not_disconnect() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = support_dir("oversized");
    let fixture = Fixture::with_live_title("x".repeat(4_300_000));
    let mut endpoint = start(&support);
    let mut stream = connect(&support);
    exchange(
        &mut endpoint,
        &fixture,
        &mut stream,
        request(1, "initialize", json!({"protocolVersion":"2025-11-25"})),
    );
    let response = call(
        &mut endpoint,
        &fixture,
        &mut stream,
        2,
        "get_tab",
        json!({"tab_id":"si_endpoint_contract"}),
    );
    assert_eq!(response["result"]["isError"], true);
    assert_eq!(
        response["result"]["structuredContent"]["code"],
        "reply_too_large"
    );
    assert_error_envelope(&response);
    let next = call(
        &mut endpoint,
        &fixture,
        &mut stream,
        3,
        "capabilities",
        json!({}),
    );
    assert_eq!(tool_envelope(&next)["tool"], "capabilities");
    drop(stream);
    poll_until_disconnected(&mut endpoint, &fixture);
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn disconnect_before_browser_poll_refuses_queued_read() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = support_dir("disconnect");
    let fixture = Fixture::new();
    let mut endpoint = start(&support);
    let mut stream = connect(&support);
    exchange(
        &mut endpoint,
        &fixture,
        &mut stream,
        request(
            1,
            "initialize",
            json!({"clientInfo":{"name":"disconnect-test"}}),
        ),
    );
    stream
        .write_all(
            format!(
                "{}\n",
                request(2, "tools/call", json!({"name":"list_tabs","arguments":{}}))
            )
            .as_bytes(),
        )
        .unwrap();
    thread::sleep(Duration::from_millis(30));
    stream.shutdown(std::net::Shutdown::Both).unwrap();
    drop(stream);
    for _ in 0..20 {
        endpoint.poll(&fixture.context());
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(endpoint.connection_count(), 0);
    assert_eq!(
        fixture.document.workspace().windows[0].spaces[0]
            .unpinned
            .len(),
        1,
        "disconnecting a queued read must leave the model tab intact"
    );
    let audit = fs::read_to_string(support.join("rust-agent-audit.jsonl")).unwrap_or_default();
    assert!(
        !audit.contains("list_tabs"),
        "disconnected queued read must not execute"
    );
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn setup_conflict_cleans_only_its_socket_and_drop_removes_owned_discovery() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = support_dir("cleanup");
    let endpoint = start(&support);
    let discovery = support.join("rust-agent-read.json");
    let socket = socket_path(&support);
    let owned_directory = socket.parent().unwrap().to_path_buf();
    assert!(discovery.exists());
    assert!(socket.exists());
    let before = read_endpoint_directories();

    let conflict = ReadEndpoint::start(
        &support,
        read_only_grant(
            EngineProfileId {
                raw_value: "pf_endpoint_contract".into(),
            },
            Transport::Stdio,
        ),
    );
    assert!(
        conflict.is_err(),
        "existing discovery must not be overwritten"
    );
    assert_eq!(
        read_endpoint_directories(),
        before,
        "failed start leaked a temp socket directory"
    );
    assert!(
        discovery.exists(),
        "failed start must not remove the existing endpoint's discovery"
    );
    assert!(
        socket.exists(),
        "failed start must not remove the existing endpoint's socket"
    );

    drop(endpoint);
    assert!(!discovery.exists());
    assert!(!socket.exists());
    assert!(!owned_directory.exists());
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn a_discovery_whose_socket_no_longer_accepts_is_replaced() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    // A short path: macOS sockaddr_un requires less than SUN_LEN.
    let support = PathBuf::from(format!("/tmp/crab-stale-{}", std::process::id()));
    fs::create_dir_all(&support).unwrap();
    let stale_dir = support.join("run-4242");
    fs::create_dir_all(&stale_dir).unwrap();
    let stale_socket = stale_dir.join("read.sock");
    let listener = UnixListener::bind(&stale_socket).unwrap();
    drop(listener);
    assert!(stale_socket.exists(), "a dropped listener leaves the file");

    let discovery = support.join("rust-agent-read.json");
    fs::write(
        &discovery,
        json!({"protocol_version": 1, "pid": 4242, "socket": stale_socket}).to_string(),
    )
    .unwrap();

    let endpoint = start(&support);
    assert!(
        discovery.exists(),
        "the new endpoint publishes its own file"
    );
    assert!(!stale_socket.exists(), "the stale socket file is removed");
    assert!(!stale_dir.exists(), "the stale run directory is removed");

    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

#[test]
fn stale_cleanup_never_removes_a_socket_outside_the_support_directory() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = PathBuf::from(format!("/tmp/crab-stale-support-{}", std::process::id()));
    fs::create_dir_all(&support).unwrap();
    let outside = PathBuf::from(format!("/tmp/crab-outside-{}", std::process::id()));
    fs::create_dir_all(&outside).unwrap();
    let outside_socket = outside.join("read.sock");
    let listener = UnixListener::bind(&outside_socket).unwrap();
    drop(listener);

    let discovery = support.join("rust-agent-read.json");
    fs::write(
        &discovery,
        json!({"protocol_version": 1, "socket": outside_socket}).to_string(),
    )
    .unwrap();

    let endpoint = start(&support);
    assert!(
        outside_socket.exists(),
        "cleanup must not delete a path outside the support directory"
    );

    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
    fs::remove_dir_all(outside).unwrap();
}

#[test]
fn line_and_client_limits_close_excess_connections() {
    let _guard = TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let support = support_dir("limits");
    let endpoint = start(&support);
    let mut clients = Vec::new();
    for _ in 0..4 {
        clients.push(connect(&support));
        thread::sleep(Duration::from_millis(30));
    }

    let mut excess = connect(&support);
    assert!(
        wait_for_eof(&mut excess, Duration::from_secs(2)),
        "client above the fixed limit must be refused"
    );

    write_nonblocking_all(&mut clients[0], &vec![b'x'; 64 * 1024 + 1]);
    assert!(
        wait_for_eof(&mut clients[0], Duration::from_secs(2)),
        "oversized line must close its connection"
    );
    drop(excess);
    drop(clients);
    drop(endpoint);
    fs::remove_dir_all(support).unwrap();
}

fn wait_for_eof(stream: &mut UnixStream, timeout: Duration) -> bool {
    let deadline = Instant::now() + timeout;
    let mut byte = [0u8; 1];
    while Instant::now() < deadline {
        match stream.read(&mut byte) {
            Ok(0) => return true,
            Ok(_) => return false,
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(2));
            }
            Err(_) => return true,
        }
    }
    false
}

fn write_nonblocking_all(stream: &mut UnixStream, bytes: &[u8]) {
    let deadline = Instant::now() + Duration::from_secs(2);
    let mut written = 0;
    while written < bytes.len() {
        match stream.write(&bytes[written..]) {
            Ok(0) => panic!("socket closed during oversized-line write"),
            Ok(count) => written += count,
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                assert!(Instant::now() < deadline, "oversized-line write stalled");
                thread::sleep(Duration::from_millis(2));
            }
            Err(error) => panic!("write oversized line: {error}"),
        }
    }
}

fn read_endpoint_directories() -> Vec<PathBuf> {
    fs::read_dir("/tmp")
        .unwrap()
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| {
            path.file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| name.starts_with("crab-read-"))
        })
        .collect()
}
