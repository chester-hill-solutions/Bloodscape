//! Opt-in disposable read endpoint. The browser thread remains the only model/CEF owner.
use crate::{
    audit::{AuditEntry, AuditLog, AuditOutcome},
    policy::{PolicyDecision, PolicyEngine},
    provider::{
        ApprovalSubject, BrowserProvider, ProviderCall, ProviderError, ProviderResult,
        ProviderStart, SnapshotProvider,
    },
    reads::ReadContext,
    sessions::SessionRegistry,
};
use crab_protocol::{
    grant::SessionGrant,
    tool::{ToolProvenance, ToolResult},
    McpError, McpRequest, McpResponse,
};
use serde_json::{json, Map, Value};
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    fs::{self, OpenOptions},
    io::{self, Read, Write},
    os::fd::AsRawFd,
    os::unix::{
        fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
        net::{UnixListener, UnixStream},
    },
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        mpsc::{self, Receiver, SyncSender},
        Arc, Mutex,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const MAX_LINE: usize = 64 * 1024;
const MAX_INTERACTION_LINE: usize = 256 * 1024;
const MAX_REPLY: usize = 4 * 1024 * 1024 - 16 * 1024;
const MAX_CLIENTS: usize = 4;
type Reply = Result<Value, McpError>;
enum Command {
    Initialize {
        id: String,
        name: String,
        alive: Arc<AtomicBool>,
        deadline: Instant,
        reply: SyncSender<Reply>,
    },
    Call {
        id: String,
        params: Value,
        alive: Arc<AtomicBool>,
        deadline: Instant,
        reply: SyncSender<Reply>,
    },
    Disconnect(String),
}

/// A bounded local provider, deliberately separate from production discovery/daemon transports.
/// Whether a discovery file is a leftover whose socket no longer accepts.
///
/// Only our own support directory is ever read here. A socket file survives a
/// killed process, so existence is not liveness: a live listener answers a
/// connection, and a leftover one refuses it. Anything that does not parse is
/// treated as somebody else's and left alone.
fn stale_discovery(path: &Path) -> bool {
    fs::read_to_string(path)
        .ok()
        .and_then(|text| serde_json::from_str::<Value>(&text).ok())
        .and_then(|value| {
            value
                .get("socket")
                .and_then(Value::as_str)
                .map(|socket| UnixStream::connect(socket).is_err())
        })
        .unwrap_or(false)
}

/// Remove the files a stale discovery names, but only inside our support
/// directory: the discovery is ours (mode 0600) and its socket refused a
/// connection, so it cannot belong to a live endpoint.
fn clear_stale_discovery(discovery: &Path, support: &Path) {
    if let Ok(text) = fs::read_to_string(discovery) {
        if let Ok(value) = serde_json::from_str::<Value>(&text) {
            if let Some(socket) = value.get("socket").and_then(Value::as_str) {
                let socket = Path::new(socket);
                if socket.starts_with(support) {
                    let _ = fs::remove_file(socket);
                    if let Some(parent) = socket.parent() {
                        if parent != support
                            && parent
                                .file_name()
                                .and_then(|name| name.to_str())
                                .is_some_and(|name| name.starts_with("run-"))
                        {
                            let _ = fs::remove_dir(parent);
                        }
                    }
                }
            }
        }
    }
    let _ = fs::remove_file(discovery);
}

pub struct ReadEndpoint {
    commands: Receiver<Command>,
    sessions: SessionRegistry,
    grant: SessionGrant,
    audit: AuditLog,
    stop: Arc<AtomicBool>,
    sockets: Arc<Mutex<BTreeMap<String, UnixStream>>>,
    connections: BTreeMap<String, Arc<AtomicBool>>,
    listener: Option<JoinHandle<()>>,
    directory: PathBuf,
    discovery: PathBuf,
    next_call: u64,
    nonce: String,
    pending: Vec<PendingCall>,
    mode: EndpointMode,
    activity: VecDeque<AgentActivity>,
    approvals: Vec<ParkedCall>,
    new_approvals: Vec<ApprovalRequest>,
    next_approval: u64,
    session_allowed: BTreeSet<(String, String)>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum EndpointMode {
    Read,
    Journey,
    Interaction,
    Headless,
}

/// One bounded, content-free record of what a connected agent asked for.
/// Tool names, outcomes and tab ids only; argument values never leave the audit digest.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AgentActivity {
    pub at: String,
    pub tool: String,
    /// `allowed`, `denied` or `failed`.
    pub outcome: &'static str,
    pub target: Option<String>,
}

const MAX_ACTIVITY: usize = 20;
const MAX_APPROVALS: usize = 8;
const APPROVAL_WINDOW: Duration = Duration::from_secs(120);

/// A request the browser shows the person before letting an agent act.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ApprovalRequest {
    pub id: u64,
    pub tool: String,
    pub capability: String,
    pub origin: Option<String>,
    pub title: Option<String>,
    pub reason: String,
    pub created_at: String,
    pub expires_in_seconds: u64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ApprovalDecision {
    AllowOnce,
    AllowSession,
    Deny,
}

struct ParkedCall {
    id: u64,
    call: ProviderCall,
    reply: SyncSender<Reply>,
    alive: Arc<AtomicBool>,
    budget: Duration,
    expires: Instant,
    origin: Option<String>,
}

struct PendingCall {
    call: ProviderCall,
    alive: Arc<AtomicBool>,
    deadline: Instant,
    reply: SyncSender<Reply>,
    ticket: u64,
}

struct SetupFiles {
    directory: PathBuf,
    discovery: Option<PathBuf>,
    committed: bool,
}
impl Drop for SetupFiles {
    fn drop(&mut self) {
        if !self.committed {
            if let Some(path) = &self.discovery {
                let _ = fs::remove_file(path);
            }
            let _ = fs::remove_file(self.directory.join("read.sock"));
            let _ = fs::remove_dir(&self.directory);
        }
    }
}

fn nonce() -> io::Result<String> {
    let mut bytes = [0u8; 16];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}
fn error(code: i32, message: &str) -> McpError {
    McpError::new(code, message)
}
fn failure(code: &str, message: &str, missing: Option<&str>) -> Value {
    let mut detail = json!({"code":code,"hint":message,"retryable":false});
    if let Some(value) = missing {
        detail["missing_capability"] = json!(value);
    }
    // The negotiated outputSchema applies to every tool result, including an
    // error. Keep the required ToolResult fields so a strict MCP client does not
    // replace the real failure with an output-schema error.
    let data = detail.to_string();
    detail["tool"] = json!("error");
    detail["provenance"] = json!("appState");
    detail["data"] = json!(data);
    json!({"content":[{"type":"text","text":message}],"isError":true,"structuredContent":detail})
}
fn result(value: &ToolResult) -> Value {
    json!({"content":[{"type":"text","text":serde_json::to_string(value).unwrap()}]})
}
fn capability_name(value: crab_protocol::grant::Capability) -> String {
    serde_json::to_value(value)
        .unwrap()
        .as_str()
        .unwrap()
        .to_string()
}

impl ReadEndpoint {
    pub fn start(support: &Path, grant: SessionGrant) -> io::Result<Self> {
        if !crate::policy::is_read_only(&grant) {
            return Err(io::Error::other(
                "read endpoint requires immutable read-only grant",
            ));
        }
        Self::start_inner(support, grant, EndpointMode::Read)
    }

    pub fn start_journey(support: &Path, grant: SessionGrant) -> io::Result<Self> {
        let expected = crate::journey::own_tab_grant(grant.profile_id.clone(), grant.transport);
        if grant != expected {
            return Err(io::Error::other(
                "journey endpoint requires the exact own-tab preview grant",
            ));
        }
        Self::start_inner(support, grant, EndpointMode::Journey)
    }

    /// Start the explicitly authorized own-tab page-interaction preview.
    pub fn start_interaction(support: &Path, grant: SessionGrant) -> io::Result<Self> {
        let expected =
            crate::interaction::interaction_grant(grant.profile_id.clone(), grant.transport);
        if grant != expected {
            return Err(io::Error::other(
                "interaction endpoint requires the exact own-tab interaction grant",
            ));
        }
        Self::start_inner(support, grant, EndpointMode::Interaction)
    }

    /// Start the shipped headless browser endpoint. It has the same own-tab
    /// authority and explicit page-action grant as the interaction preview but
    /// a production discovery label.
    pub fn start_headless(support: &Path, grant: SessionGrant) -> io::Result<Self> {
        Self::start_headless_with_tools(support, grant, None)
    }

    /// Limit discovery to the current build's provider. Execution still checks
    /// the exact session grant and the live provider on every request.
    pub fn start_headless_with_tools(
        support: &Path,
        grant: SessionGrant,
        tools: Option<&[&str]>,
    ) -> io::Result<Self> {
        let expected =
            crate::interaction::headless_grant(grant.profile_id.clone(), grant.transport);
        if grant != expected {
            return Err(io::Error::other(
                "headless endpoint requires the exact headless grant",
            ));
        }
        Self::start_filtered(support, grant, EndpointMode::Headless, tools)
    }

    fn start_inner(support: &Path, grant: SessionGrant, mode: EndpointMode) -> io::Result<Self> {
        Self::start_filtered(support, grant, mode, None)
    }

    fn start_filtered(
        support: &Path,
        grant: SessionGrant,
        mode: EndpointMode,
        tools: Option<&[&str]>,
    ) -> io::Result<Self> {
        let tools = tools
            .map(|names| Arc::new(names.iter().map(|s| s.to_string()).collect::<BTreeSet<_>>()));
        let endpoint_nonce = nonce()?;
        // macOS sockaddr_un has a short path limit; keep the credential in a private short directory.
        let short_root = if cfg!(target_os = "macos") {
            "/private/tmp"
        } else {
            "/tmp"
        };
        let directory = if mode == EndpointMode::Headless {
            // A VM client reaches the socket through the mounted support
            // directory, so keep it there instead of a host-only /tmp path.
            let directory = support.join(format!("run-{}", std::process::id()));
            if directory.exists() {
                let _ = fs::remove_dir_all(&directory);
            }
            fs::DirBuilder::new().mode(0o700).create(&directory)?;
            directory
        } else {
            let directory = Path::new(short_root).join(format!("crab-read-{endpoint_nonce}"));
            fs::DirBuilder::new().mode(0o700).create(&directory)?;
            directory
        };
        let mut setup = SetupFiles {
            directory: directory.clone(),
            discovery: None,
            committed: false,
        };
        let path = directory.join("read.sock");
        let listener = match UnixListener::bind(&path) {
            Ok(v) => v,
            Err(e) => {
                let _ = fs::remove_dir(&directory);
                return Err(e);
            }
        };
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600))?;
        listener.set_nonblocking(true)?;
        let discovery = support.join(match mode {
            EndpointMode::Read => "rust-agent-read.json",
            EndpointMode::Journey => "rust-agent-journey.json",
            EndpointMode::Interaction => "rust-agent-interaction.json",
            EndpointMode::Headless => "rust-agent-headless.json",
        });
        // Never truncate somebody else's discovery file, including a symlink.
        // Our own file from an interrupted run is the exception: when the socket
        // it names is gone, the file is a leftover that would otherwise block
        // every later start in the same support directory.
        let mut file = match OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&discovery)
        {
            Ok(file) => file,
            Err(error)
                if error.kind() == io::ErrorKind::AlreadyExists && stale_discovery(&discovery) =>
            {
                clear_stale_discovery(&discovery, support);
                OpenOptions::new()
                    .write(true)
                    .create_new(true)
                    .mode(0o600)
                    .open(&discovery)?
            }
            Err(error) => return Err(error),
        };
        setup.discovery = Some(discovery.clone());
        writeln!(
            file,
            "{}",
            json!({"protocol_version":1,"scope":match mode { EndpointMode::Read => "disposable-agent-profile-read-preview", EndpointMode::Journey => "disposable-agent-profile-journey-preview", EndpointMode::Interaction => "disposable-agent-profile-interaction-preview", EndpointMode::Headless => "headless-agent-browser" },"pid":std::process::id(),"socket":path,"profile_id":grant.profile_id.raw_value,"read_only":mode == EndpointMode::Read})
        )?;
        file.sync_all()?;
        let audit = AuditLog::open(support.join("rust-agent-audit.jsonl"), 200)
            .map_err(|e| io::Error::other(e.to_string()))?;
        let (sender, commands) = mpsc::sync_channel(64);
        let stop = Arc::new(AtomicBool::new(false));
        let sockets = Arc::new(Mutex::new(BTreeMap::new()));
        let clients = Arc::new(AtomicUsize::new(0));
        let listener_thread = {
            let stop = stop.clone();
            let sockets = sockets.clone();
            thread::spawn(move || {
                while !stop.load(Ordering::Acquire) {
                    match listener.accept() {
                        Ok((stream, _)) => {
                            if clients.load(Ordering::Acquire) >= MAX_CLIENTS {
                                continue;
                            }
                            // BSD accept can inherit O_NONBLOCK from the listener. Client writes
                            // use bounded blocking I/O so a catalogue larger than the socket buffer
                            // survives backpressure instead of being cut off after a partial write.
                            if stream.set_nonblocking(false).is_err() {
                                continue;
                            }
                            let Ok(id) = nonce() else { continue };
                            let Ok(read) = stream.try_clone() else {
                                continue;
                            };
                            let Ok(control) = stream.try_clone() else {
                                continue;
                            };
                            sockets.lock().unwrap().insert(id.clone(), control);
                            clients.fetch_add(1, Ordering::AcqRel);
                            let commands = sender.clone();
                            let stop = stop.clone();
                            let clients = clients.clone();
                            let sockets = sockets.clone();
                            let tools = tools.clone();
                            thread::spawn(move || {
                                let socket_id = id.clone();
                                serve(stream, read, id, commands, stop, clients, mode, tools);
                                sockets.lock().unwrap().remove(&socket_id);
                            });
                        }
                        Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                            thread::sleep(Duration::from_millis(10))
                        }
                        Err(_) => break,
                    }
                }
            })
        };
        setup.committed = true;
        Ok(Self {
            commands,
            sessions: SessionRegistry::default(),
            grant,
            audit,
            stop,
            sockets,
            connections: BTreeMap::new(),
            listener: Some(listener_thread),
            directory,
            discovery,
            next_call: 0,
            nonce: endpoint_nonce,
            pending: Vec::new(),
            mode,
            activity: VecDeque::new(),
            approvals: Vec::new(),
            new_approvals: Vec::new(),
            next_approval: 0,
            session_allowed: BTreeSet::new(),
        })
    }

    /// The newest activity first, bounded to the panel's capacity.
    pub fn activity(&self) -> Vec<AgentActivity> {
        self.activity.iter().rev().cloned().collect()
    }

    /// Requests created since the last drain, oldest first.
    pub fn take_approval_requests(&mut self) -> Vec<ApprovalRequest> {
        std::mem::take(&mut self.new_approvals)
    }

    pub fn approval_count(&self) -> usize {
        self.approvals.len()
    }

    pub fn pending_approval_ids(&self) -> BTreeSet<u64> {
        self.approvals.iter().map(|parked| parked.id).collect()
    }

    /// Answer one parked call. Returns false when the request already expired
    /// or was answered; a late decision never reruns an unknown call.
    pub fn resolve_approval(
        &mut self,
        id: u64,
        decision: ApprovalDecision,
        provider: &mut dyn BrowserProvider,
    ) -> bool {
        let Some(index) = self.approvals.iter().position(|parked| parked.id == id) else {
            return false;
        };
        let parked = self.approvals.remove(index);
        if decision == ApprovalDecision::Deny {
            let answer = self.finish(
                &parked.call,
                Err(ProviderError::new(
                    "denied",
                    "The person denied this action in the browser.",
                )),
                provider,
            );
            if self.connection_live(&parked.call.session_id, &parked.alive) {
                let _ = parked.reply.send(answer);
            }
            return true;
        }
        if decision == ApprovalDecision::AllowSession {
            if let Some(origin) = &parked.origin {
                self.session_allowed
                    .insert((parked.call.session_id.clone(), origin.clone()));
            }
        }
        let deadline = Instant::now() + parked.budget;
        self.dispatch(parked.call, parked.alive, deadline, parked.reply, provider);
        true
    }

    pub fn connection_count(&self) -> usize {
        self.sessions_count()
    }
    fn sessions_count(&self) -> usize {
        self.connections
            .values()
            .filter(|alive| alive.load(Ordering::Acquire))
            .count()
    }

    fn connection_live(&self, id: &str, alive: &AtomicBool) -> bool {
        if !alive.load(Ordering::Acquire) {
            return false;
        }
        let sockets = self
            .sockets
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let Some(socket) = sockets.get(id) else {
            alive.store(false, Ordering::Release);
            return false;
        };
        let mut observed = libc::pollfd {
            fd: socket.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        let ready = unsafe { libc::poll(&mut observed, 1, 0) };
        let mut live =
            ready >= 0 && observed.revents & (libc::POLLHUP | libc::POLLERR | libc::POLLNVAL) == 0;
        if live && observed.revents & libc::POLLIN != 0 {
            let mut byte = 0u8;
            let count = unsafe {
                libc::recv(
                    socket.as_raw_fd(),
                    (&mut byte as *mut u8).cast(),
                    1,
                    libc::MSG_PEEK | libc::MSG_DONTWAIT,
                )
            };
            live = count != 0;
            if count < 0 {
                live = std::io::Error::last_os_error().kind() == io::ErrorKind::WouldBlock;
            }
        }
        if !live {
            alive.store(false, Ordering::Release);
        }
        live
    }

    /// Existing read-only API, using the same provider scheduler as async journeys.
    pub fn poll(&mut self, context: &ReadContext<'_>) {
        self.poll_provider(&mut SnapshotProvider { context });
    }

    pub fn stop_provider(&mut self, provider: &mut dyn BrowserProvider) {
        self.stop.store(true, Ordering::Release);
        for parked in std::mem::take(&mut self.approvals) {
            let answer = self.finish(
                &parked.call,
                Err(ProviderError::new(
                    "session_ended",
                    "The browser provider is shutting down.",
                )),
                provider,
            );
            if self.connection_live(&parked.call.session_id, &parked.alive) {
                let _ = parked.reply.send(answer);
            }
        }
        self.new_approvals.clear();
        for pending in std::mem::take(&mut self.pending) {
            provider.cancel(pending.ticket);
            let answer = self.finish(
                &pending.call,
                Err(ProviderError::new(
                    "session_ended",
                    "The browser provider is shutting down.",
                )),
                provider,
            );
            if self.connection_live(&pending.call.session_id, &pending.alive) {
                let _ = pending.reply.send(answer);
            }
        }
        for id in self.connections.keys().cloned().collect::<Vec<_>>() {
            provider.disconnected(&id);
            self.sessions.disconnect(&id);
        }
        self.connections.clear();
        self.session_allowed.clear();
        for socket in self
            .sockets
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .values()
        {
            let _ = socket.shutdown(std::net::Shutdown::Both);
        }
    }

    /// Bounded main-thread dispatch. No call blocks the CEF pump while awaiting a renderer.
    pub fn poll_provider(&mut self, provider: &mut dyn BrowserProvider) {
        if self.stop.load(Ordering::Acquire) {
            return;
        }
        self.expire_approvals(provider);
        let ended = self
            .connections
            .iter()
            .filter(|(id, alive)| !self.connection_live(id, alive))
            .map(|(id, _)| id.clone())
            .collect::<Vec<_>>();
        for id in ended {
            self.connections.remove(&id);
            self.sessions.disconnect(&id);
            provider.disconnected(&id);
        }
        let pending = std::mem::take(&mut self.pending);
        for pending in pending {
            if provider.stop_requested()
                || !self.connection_live(&pending.call.session_id, &pending.alive)
                || self.sessions.get(&pending.call.session_id).is_none()
            {
                provider.cancel(pending.ticket);
                let _ = self.finish(
                    &pending.call,
                    Err(ProviderError::new(
                        "session_ended",
                        "The session has ended.",
                    )),
                    provider,
                );
                continue;
            }
            let value = if Instant::now() >= pending.deadline {
                provider.cancel(pending.ticket);
                Some(Err(ProviderError::new(
                    if is_tab_action(&pending.call.tool) {
                        "outcome_unknown"
                    } else {
                        "timed_out"
                    },
                    "The provider budget elapsed; inspect current state before retrying an action.",
                )))
            } else {
                provider.poll(&pending.call, pending.ticket)
            };
            if let Some(value) = value {
                let value = self.guard_completion(
                    &pending.call,
                    &pending.alive,
                    pending.deadline,
                    provider,
                    value,
                );
                let answer = self.finish(&pending.call, value, provider);
                if self.connection_live(&pending.call.session_id, &pending.alive) {
                    let _ = pending.reply.send(answer);
                }
            } else {
                self.pending.push(pending);
            }
        }
        for _ in 0..16 {
            if provider.stop_requested() {
                break;
            }
            let Ok(command) = self.commands.try_recv() else {
                break;
            };
            match command {
                Command::Initialize {
                    id,
                    name,
                    alive,
                    deadline,
                    reply,
                } => {
                    let answer = if self.connection_live(&id, &alive) && Instant::now() < deadline {
                        self.sessions
                            .connect(id.clone(), name, self.grant.clone())
                            .map(|_| {
                                self.connections.insert(id, alive);
                                json!({})
                            })
                            .map_err(|_| error(-32602, "session already initialized"))
                    } else {
                        Err(error(-32603, "session ended"))
                    };
                    let _ = reply.send(answer);
                }
                Command::Disconnect(id) => {
                    self.connections.remove(&id);
                    self.sessions.disconnect(&id);
                    provider.disconnected(&id);
                }
                Command::Call {
                    id,
                    params,
                    alive,
                    deadline,
                    reply,
                } => {
                    if !self.connection_live(&id, &alive) {
                        self.sessions.disconnect(&id);
                        provider.disconnected(&id);
                        continue;
                    }
                    if Instant::now() >= deadline {
                        let _ = reply.send(Err(error(-32603, "Browser provider timed out")));
                        continue;
                    }
                    let call = match self.prepare(&id, params) {
                        Ok(value) => value,
                        Err(answer) => {
                            let _ = reply.send(answer);
                            continue;
                        }
                    };
                    let capability = PolicyEngine::capability_for_tool(&call.tool)
                        .expect("catalogue policy table");
                    let request = crate::policy::PolicyRequest {
                        tool: call.tool.clone(),
                        capability,
                        target_profile_id: call
                            .arguments
                            .get("profile_id")
                            .and_then(Value::as_str)
                            .map(|raw| crab_protocol::grant::EngineProfileId {
                                raw_value: raw.into(),
                            }),
                        target_url: call
                            .arguments
                            .get("url")
                            .and_then(Value::as_str)
                            .map(str::to_string),
                        opens_multiple_tabs: false,
                    };
                    let decision = PolicyEngine::evaluate(&request, &call.grant);
                    let mut subject = provider.approval_subject(&call);
                    let refused = match decision {
                        PolicyDecision::Allow => None,
                        PolicyDecision::Deny { missing, reason } => {
                            let name = capability_name(missing);
                            let text=format!("Denied: {reason} This session does not hold '{name}'. It has to be on the grant before the call is made (`AGENT-SURFACE.md` §6) — an approval granted after the fact is not an authorization.");
                            let mut value = failure("denied", &text, Some(&name));
                            value["structuredContent"]["tool"] = json!(call.tool);
                            self.audit_answer(
                                &call,
                                &mut value,
                                AuditOutcome::Denied,
                                provider,
                                false,
                            );
                            Some(value)
                        }
                        PolicyDecision::RequireConfirmation { reason } => {
                            subject = Some(subject.unwrap_or_else(|| ApprovalSubject::new(reason)));
                            None
                        }
                    };
                    if let Some(answer) = refused {
                        self.record_activity(&call, "denied", None);
                        let _ = reply.send(Ok(answer));
                        continue;
                    }
                    if let Some(subject) = subject {
                        let remembered = subject.origin.as_ref().is_some_and(|origin| {
                            self.session_allowed
                                .contains(&(call.session_id.clone(), origin.clone()))
                        });
                        if !remembered {
                            if self.approvals.len() >= MAX_APPROVALS {
                                let answer = self.finish(
                                    &call,
                                    Err(ProviderError::new(
                                        "busy",
                                        "Too many approval requests are already waiting.",
                                    )),
                                    provider,
                                );
                                let _ = reply.send(answer);
                                continue;
                            }
                            self.park(call, alive, reply, subject, &capability_name(capability));
                            continue;
                        }
                    }
                    self.dispatch(call, alive, deadline, reply, provider);
                }
            }
        }
    }

    fn expire_approvals(&mut self, provider: &mut dyn BrowserProvider) {
        if self.approvals.is_empty() {
            return;
        }
        let now = Instant::now();
        let waiting = std::mem::take(&mut self.approvals);
        let (expired, keep): (Vec<_>, Vec<_>) = waiting.into_iter().partition(|parked| {
            parked.expires <= now || !self.connection_live(&parked.call.session_id, &parked.alive)
        });
        self.approvals = keep;
        for parked in expired {
            let live = self.connection_live(&parked.call.session_id, &parked.alive);
            let error = if live {
                ProviderError::new(
                    "confirmation_required",
                    "The approval window closed before the person answered.",
                )
            } else {
                ProviderError::new(
                    "session_ended",
                    "The session ended before the person answered.",
                )
            };
            let answer = self.finish(&parked.call, Err(error), provider);
            if live {
                let _ = parked.reply.send(answer);
            } else {
                provider.disconnected(&parked.call.session_id);
                self.sessions.disconnect(&parked.call.session_id);
                self.connections.remove(&parked.call.session_id);
            }
        }
    }

    fn park(
        &mut self,
        call: ProviderCall,
        alive: Arc<AtomicBool>,
        reply: SyncSender<Reply>,
        subject: ApprovalSubject,
        capability: &str,
    ) {
        self.next_approval += 1;
        let id = self.next_approval;
        let now = Instant::now();
        let request = ApprovalRequest {
            id,
            tool: call.tool.clone(),
            capability: capability.into(),
            origin: subject.origin.clone(),
            title: subject.title.clone(),
            reason: subject.reason.clone(),
            created_at: iso_now(),
            expires_in_seconds: APPROVAL_WINDOW.as_secs(),
        };
        self.new_approvals.push(request.clone());
        let budget = call_budget(&json!({
            "name": call.tool,
            "arguments": Value::Object(call.arguments.clone()),
        }));
        self.approvals.push(ParkedCall {
            id,
            call,
            reply,
            alive,
            budget,
            expires: now + APPROVAL_WINDOW,
            origin: subject.origin,
        });
    }

    fn dispatch(
        &mut self,
        call: ProviderCall,
        alive: Arc<AtomicBool>,
        deadline: Instant,
        reply: SyncSender<Reply>,
        provider: &mut dyn BrowserProvider,
    ) {
        let id = call.session_id.clone();
        if provider.stop_requested()
            || !self.connection_live(&id, &alive)
            || Instant::now() >= deadline
        {
            let answer = self.finish(
                &call,
                Err(ProviderError::new(
                    "timed_out",
                    "The call expired before provider dispatch.",
                )),
                provider,
            );
            if self.connection_live(&id, &alive) {
                let _ = reply.send(answer);
            } else {
                provider.disconnected(&id);
            }
            return;
        }
        let started = if call.tool == "capabilities" {
            ProviderStart::Complete(Ok(self.capabilities(&call, provider)))
        } else if provider.implemented_tools().contains(&call.tool.as_str()) {
            provider.begin(&call)
        } else {
            ProviderStart::Complete(Err(ProviderError::new(
                "state_unavailable",
                "This tool is not implemented by the Rust preview.",
            )))
        };
        match started {
            ProviderStart::Complete(value) => {
                let value = self.guard_completion(&call, &alive, deadline, provider, value);
                let answer = self.finish(&call, value, provider);
                if self.connection_live(&id, &alive) {
                    let _ = reply.send(answer);
                } else {
                    provider.disconnected(&id);
                    self.sessions.disconnect(&id);
                    self.connections.remove(&id);
                }
            }
            ProviderStart::Pending(ticket) => self.pending.push(PendingCall {
                call,
                alive,
                deadline,
                reply,
                ticket,
            }),
        }
    }

    fn guard_completion(
        &self,
        call: &ProviderCall,
        alive: &AtomicBool,
        deadline: Instant,
        provider: &dyn BrowserProvider,
        value: ProviderResult,
    ) -> ProviderResult {
        let live = !provider.stop_requested()
            && self.connection_live(&call.session_id, alive)
            && self.sessions.get(&call.session_id).is_some();
        let expired = Instant::now() >= deadline;
        if live && !expired {
            return value;
        }

        let code = if is_tab_action(&call.tool) {
            "outcome_unknown"
        } else if !live {
            "session_ended"
        } else {
            "timed_out"
        };
        let message = match code {
            "outcome_unknown" => {
                "The action may have completed after its connection or deadline ended. Inspect current tabs before retrying."
            }
            "session_ended" => "The session ended before the provider result could be returned.",
            _ => "The provider budget elapsed before the result could be returned.",
        };
        let mut error = ProviderError::new(code, message);
        if live && code == "outcome_unknown" {
            error.target = value.ok().and_then(|tool| {
                serde_json::from_str::<Value>(&tool.data)
                    .ok()
                    .and_then(|data| {
                        data.get("tab_id")
                            .and_then(Value::as_str)
                            .map(str::to_string)
                    })
            });
        }
        Err(error)
    }

    fn prepare(&mut self, id: &str, params: Value) -> Result<ProviderCall, Reply> {
        let Some(session) = self.sessions.get(id) else {
            return Err(Ok(failure("session_ended", "The session has ended.", None)));
        };
        let Some(name) = params.get("name").and_then(Value::as_str) else {
            return Err(Err(error(-32602, "Missing tool name")));
        };
        let args = match params.get("arguments") {
            None | Some(Value::Null) => Map::new(),
            Some(Value::Object(v)) => v.clone(),
            _ => return Err(Err(error(-32602, "Tool arguments must be an object"))),
        };
        if args
            .values()
            .any(|v| !matches!(v, Value::String(_) | Value::Number(_) | Value::Bool(_)))
        {
            return Err(Err(error(
                -32602,
                "Tool arguments must be strings, numbers or booleans",
            )));
        }
        if crate::catalog::descriptor(name).is_none() {
            return Err(Ok(failure(
                "unknown_tool",
                &format!("Unknown tool: {name}"),
                None,
            )));
        }
        self.next_call += 1;
        Ok(ProviderCall {
            session_id: id.into(),
            grant: session.grant,
            call_id: format!("call_{}_{:x}", self.nonce, self.next_call),
            tool: name.into(),
            arguments: args,
        })
    }

    fn capabilities(&self, call: &ProviderCall, provider: &dyn BrowserProvider) -> ToolResult {
        let tools = crate::catalog::descriptors()
            .into_iter()
            .filter(|d| {
                (provider.implemented_tools().contains(&d.name.as_str())
                    || d.name == "capabilities")
                    && PolicyEngine::capability_for_tool(&d.name)
                        .is_some_and(|cap| call.grant.capabilities.contains(&cap))
            })
            .map(|d| json!({"name":d.name,"returns_page_content":d.returns_page_content}))
            .collect::<Vec<_>>();
        let mut capabilities = call
            .grant
            .capabilities
            .iter()
            .map(|v| capability_name(*v))
            .collect::<Vec<_>>();
        capabilities.sort();
        let data = json!({"server":"crab-browser","read_only":crate::policy::is_read_only(&call.grant),"capabilities":capabilities,"tool_count":tools.len(),"tools":tools,"unmediated_devtools":{"enabled":false,"attached_clients":0,"detection":"available","audited":true}});
        ToolResult{tool:call.tool.clone(),provenance:ToolProvenance::AppState,data:data.to_string(),note:Some(match self.mode { EndpointMode::Read => "Disposable Rust read preview. Only the tools listed here have an implemented backend; the complete catalogue retains compatibility names.", EndpointMode::Journey => "Disposable own-tab preview: only the listed tools are implemented, and navigation/page reads require this connection's own tabs.", EndpointMode::Interaction => "Disposable own-tab interaction preview: only the listed tools are implemented; page interactions require this connection's own tabs and the explicit act:page grant.", EndpointMode::Headless => "Headless own-tab browser: only the listed tools are implemented; page reads and navigation require this connection's own tabs." }.into()),call_id:None,outcome:None,change:None,injection_signal:None}
    }

    fn record_activity(
        &mut self,
        call: &ProviderCall,
        outcome: &'static str,
        target: Option<String>,
    ) {
        push_activity(
            &mut self.activity,
            AgentActivity {
                at: iso_now(),
                tool: call.tool.clone(),
                outcome,
                target,
            },
        );
    }

    fn finish(
        &mut self,
        call: &ProviderCall,
        value: ProviderResult,
        provider: &dyn BrowserProvider,
    ) -> Reply {
        let (mut answer, outcome, acted) = match value {
            Ok(mut tool) => {
                tool.call_id = Some(call.call_id.clone());
                (
                    result(&tool),
                    AuditOutcome::Allowed,
                    is_tab_action(&call.tool),
                )
            }
            Err(failed) => {
                let mut answer = failure(&failed.code, &failed.message, None);
                answer["structuredContent"]["tool"] = json!(call.tool);
                answer["structuredContent"]["retryable"] = json!(failed.retryable);
                if let Some(target) = failed.target {
                    answer["structuredContent"]["target"] = json!(target);
                }
                let outcome = if matches!(
                    failed.code.as_str(),
                    "denied" | "foreign_item" | "foreign_space" | "session_ended"
                ) {
                    AuditOutcome::Denied
                } else {
                    AuditOutcome::Failed
                };
                (answer, outcome, failed.code == "outcome_unknown")
            }
        };
        self.audit_answer(call, &mut answer, outcome, provider, acted);
        self.record_activity(
            call,
            match outcome {
                AuditOutcome::Allowed => "allowed",
                AuditOutcome::Denied => "denied",
                AuditOutcome::Failed => "failed",
            },
            answer
                .get("structuredContent")
                .and_then(|value| value.get("target"))
                .and_then(Value::as_str)
                .map(str::to_string)
                .or_else(|| {
                    answer
                        .get("structuredContent")
                        .and_then(|value| value.get("data"))
                        .and_then(Value::as_str)
                        .and_then(|data| serde_json::from_str::<Value>(data).ok())
                        .and_then(|data| {
                            data.get("tab_id")
                                .and_then(Value::as_str)
                                .map(str::to_string)
                        })
                }),
        );
        Ok(answer)
    }

    fn audit_answer(
        &mut self,
        call: &ProviderCall,
        answer: &mut Value,
        outcome: AuditOutcome,
        provider: &dyn BrowserProvider,
        acted: bool,
    ) {
        let arguments = call
            .arguments
            .iter()
            .map(|(k, v)| {
                (
                    k.clone(),
                    v.as_str()
                        .map(str::to_string)
                        .unwrap_or_else(|| v.to_string()),
                )
            })
            .collect::<BTreeMap<_, _>>();
        let entry = AuditEntry::from_call(
            iso_now(),
            call.grant.transport,
            &call.tool,
            &arguments,
            &provider.known_ids(),
            outcome,
            Some(call.call_id.clone()),
        );
        if entry.and_then(|value| self.audit.record(value)).is_err() {
            *answer = if acted {
                failure("outcome_unknown","The browser action may have completed but its audit could not be persisted. Inspect current state before retrying.",None)
            } else {
                failure(
                    "audit_unavailable",
                    "The read could not be audited; its result was withheld.",
                    None,
                )
            };
        }
    }
}

impl Drop for ReadEndpoint {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        for stream in self.sockets.lock().unwrap().values() {
            let _ = stream.shutdown(std::net::Shutdown::Both);
        }
        if let Some(thread) = self.listener.take() {
            let _ = thread.join();
        }
        let _ = fs::remove_file(&self.discovery);
        let _ = fs::remove_file(self.directory.join("read.sock"));
        let _ = fs::remove_dir(&self.directory);
    }
}

fn serve(
    mut stream: UnixStream,
    mut read: UnixStream,
    id: String,
    commands: SyncSender<Command>,
    stop: Arc<AtomicBool>,
    clients: Arc<AtomicUsize>,
    mode: EndpointMode,
    tools: Option<Arc<BTreeSet<String>>>,
) {
    let alive = Arc::new(AtomicBool::new(true));
    let (lines, requests) = mpsc::sync_channel(8);
    let reader_alive = alive.clone();
    let reader_stop = stop.clone();
    let reader_id = id.clone();
    let reader_commands = commands.clone();
    let _ = read.set_read_timeout(Some(Duration::from_millis(250)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(2)));
    let reader = thread::spawn(move || {
        let mut pending = Vec::new();
        let mut chunk = [0u8; 4096];
        'reading: while reader_alive.load(Ordering::Acquire) && !reader_stop.load(Ordering::Acquire)
        {
            match read.read(&mut chunk) {
                Ok(0) => break,
                Ok(n) => {
                    for byte in &chunk[..n] {
                        if *byte == b'\n' {
                            let Ok(line) = String::from_utf8(std::mem::take(&mut pending)) else {
                                break 'reading;
                            };
                            if lines.try_send(line).is_err() {
                                break 'reading;
                            }
                        } else {
                            pending.push(*byte);
                            if !line_within_limit(mode, pending.len()) {
                                break 'reading;
                            }
                        }
                    }
                }
                Err(e)
                    if matches!(
                        e.kind(),
                        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                    ) => {}
                Err(_) => break,
            }
        }
        reader_alive.store(false, Ordering::Release);
        let _ = reader_commands.try_send(Command::Disconnect(reader_id));
    });
    let mut initialized = false;
    let mut revision = "2024-11-05";
    while alive.load(Ordering::Acquire) && !stop.load(Ordering::Acquire) {
        let line = match requests.recv_timeout(Duration::from_millis(100)) {
            Ok(v) => v,
            Err(mpsc::RecvTimeoutError::Timeout) => continue,
            Err(_) => break,
        };
        let request = match McpRequest::decode(&line) {
            Ok(v) => v,
            Err(crab_protocol::McpDecodeError::MalformedJson) => {
                let _ = writeln!(
                    stream,
                    "{}",
                    McpResponse::failure(error(-32700, "Parse error"), None).json_line()
                );
                continue;
            }
            Err(_) => continue,
        };
        if request.is_notification() {
            continue;
        }
        let params = request.params.unwrap_or_else(|| json!({}));
        let answer = match request.method.as_str() {
            "initialize" if !initialized => {
                let name = params
                    .pointer("/clientInfo/name")
                    .and_then(Value::as_str)
                    .unwrap_or("Read client")
                    .chars()
                    .filter(|c| !c.is_control())
                    .take(128)
                    .collect();
                let (reply, response) = mpsc::sync_channel(1);
                if commands
                    .send(Command::Initialize {
                        id: id.clone(),
                        name,
                        alive: alive.clone(),
                        deadline: Instant::now() + Duration::from_secs(3),
                        reply,
                    })
                    .is_err()
                {
                    break;
                }
                match response.recv_timeout(Duration::from_secs(3)) {
                    Ok(Ok(_)) => {
                        initialized = true;
                        revision = crate::wire::negotiate_revision(
                            params.get("protocolVersion").and_then(Value::as_str),
                        );
                        Ok(
                            json!({"protocolVersion":revision,"capabilities":{"tools":{}},"serverInfo":{"name":"crab-browser","version":match mode { EndpointMode::Read => "rust-read-preview", EndpointMode::Journey => "rust-journey-preview", EndpointMode::Interaction => "rust-interaction-preview", EndpointMode::Headless => "rust-headless" }},"instructions":match mode { EndpointMode::Read => "Disposable agent-profile Rust read preview. Acting and page-text backends are unavailable; call capabilities for implemented tools.", EndpointMode::Journey => "Disposable own-tab journey preview. Call capabilities for implemented tools; navigation and page-text reads require this connection’s own tabs. Page interaction and arbitrary JavaScript are unavailable.", EndpointMode::Interaction => "Disposable own-tab page-interaction preview. Call capabilities for implemented tools; element reads and page actions require this connection’s own tabs. Arbitrary JavaScript is unavailable.", EndpointMode::Headless => "Headless own-tab browser. Call capabilities for implemented tools; navigation and page reads require this connection’s own tabs. Desktop-only interaction verbs are unavailable." }}),
                        )
                    }
                    Ok(Err(e)) => Err(e),
                    Err(_) => Err(error(-32603, "Browser provider timed out")),
                }
            }
            "ping" => Ok(json!({})),
            "tools/list" if initialized => {
                let mut list = crate::wire::tools_list(revision);
                if let (Some(allowed), Some(entries)) = (&tools, list["tools"].as_array_mut()) {
                    entries.retain(|entry| {
                        entry["name"]
                            .as_str()
                            .is_some_and(|name| name == "capabilities" || allowed.contains(name))
                    });
                }
                Ok(list)
            }
            "tools/call" if initialized => {
                let budget = call_budget(&params);
                let action = params
                    .get("name")
                    .and_then(Value::as_str)
                    .is_some_and(is_tab_action);
                let (reply, response) = mpsc::sync_channel(1);
                if commands
                    .send(Command::Call {
                        id: id.clone(),
                        params,
                        alive: alive.clone(),
                        deadline: Instant::now() + budget,
                        reply,
                    })
                    .is_err()
                {
                    break;
                }
                response
                    .recv_timeout(budget)
                    .unwrap_or_else(|_| Ok(failure(if action {"outcome_unknown"}else{"timed_out"},if action {"The browser action may have completed. Inspect current tabs before retrying."}else{"The browser provider budget elapsed."},None)))
            }
            "tools/list" | "tools/call" => Err(error(
                -32602,
                "Initialize this session before calling tools",
            )),
            "initialize" => Err(error(-32602, "Session already initialized")),
            _ => Err(error(-32601, "Method not found")),
        };
        let response_id = request.id.clone();
        let answer = answer.map(|value| {
            if request.method == "tools/call" && value.get("isError") != Some(&Value::Bool(true)) {
                if let Some(envelope) = value
                    .pointer("/content/0/text")
                    .and_then(Value::as_str)
                    .and_then(|text| serde_json::from_str::<ToolResult>(text).ok())
                {
                    return crate::wire::success(&envelope, revision);
                }
            }
            value
        });
        let mut response = match answer {
            Ok(v) => McpResponse::result(v, request.id),
            Err(e) => McpResponse::failure(e, request.id),
        }
        .json_line();
        if response.len() > MAX_REPLY {
            response = McpResponse::result(
                failure(
                    "reply_too_large",
                    "The reply exceeds the message budget; narrow the read.",
                    None,
                ),
                response_id,
            )
            .json_line();
        }
        if !alive.load(Ordering::Acquire) || writeln!(stream, "{response}").is_err() {
            break;
        }
    }
    alive.store(false, Ordering::Release);
    let _ = stream.shutdown(std::net::Shutdown::Both);
    drop(requests);
    let _ = reader.join();
    let _ = commands.try_send(Command::Disconnect(id));
    clients.fetch_sub(1, Ordering::AcqRel);
}

pub fn iso_now() -> String {
    let seconds = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let days = (seconds / 86400) as i64 + 719468;
    let era = days / 146097;
    let doe = days - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let mut year = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = mp + if mp < 10 { 3 } else { -9 };
    year += i64::from(month <= 2);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}.000Z",
        seconds / 3600 % 24,
        seconds / 60 % 60,
        seconds % 60
    )
}

fn is_tab_action(tool: &str) -> bool {
    matches!(
        tool,
        "open_tab"
            | "close_tab"
            | "navigate"
            | "click"
            | "fill"
            | "press_key"
            | "select_option"
            | "scroll"
            | "scroll_into_view"
            | "upload_file"
            | "click_at"
    )
}

fn max_line(mode: EndpointMode) -> usize {
    match mode {
        EndpointMode::Interaction => MAX_INTERACTION_LINE,
        EndpointMode::Read | EndpointMode::Journey | EndpointMode::Headless => MAX_LINE,
    }
}

fn line_within_limit(mode: EndpointMode, length: usize) -> bool {
    length <= max_line(mode)
}

fn call_budget(params: &Value) -> Duration {
    match params.get("name").and_then(Value::as_str) {
        Some("wait_for_navigation") => {
            let ms = params
                .pointer("/arguments/timeout_ms")
                .and_then(|v| {
                    v.as_u64()
                        .or_else(|| v.as_str().and_then(|s| s.parse().ok()))
                })
                .unwrap_or(30_000)
                .clamp(1, 120_000);
            Duration::from_millis(ms + 1000)
        }
        Some("get_page_text") => Duration::from_secs(7),
        Some("wait_for_selector" | "wait_for_content_quiet") => {
            let ms = params
                .pointer("/arguments/timeout_ms")
                .and_then(Value::as_u64)
                .unwrap_or(10_000)
                .clamp(1, 120_000);
            Duration::from_millis(ms + 1000)
        }
        // Native click/fill may spend up to five seconds in CEF plus time
        // returning a bounded DOM diff. Keep the endpoint deadline distinct
        // from the older three-second default.
        Some(
            "click" | "fill" | "press_key" | "select_option" | "scroll" | "scroll_into_view"
            | "upload_file",
        ) => Duration::from_secs(7),
        _ => Duration::from_secs(3),
    }
}

fn push_activity(activity: &mut VecDeque<AgentActivity>, entry: AgentActivity) {
    activity.push_back(entry);
    while activity.len() > MAX_ACTIVITY {
        activity.pop_front();
    }
}

#[cfg(test)]
mod activity_tests {
    use super::{push_activity, AgentActivity, MAX_ACTIVITY};
    use std::collections::VecDeque;

    fn entry(tool: &str, outcome: &'static str) -> AgentActivity {
        AgentActivity {
            at: "2026-11-18T00:00:00Z".into(),
            tool: tool.into(),
            outcome,
            target: None,
        }
    }

    #[test]
    fn activity_is_bounded_and_newest_last() {
        let mut activity = VecDeque::new();
        for index in 0..(MAX_ACTIVITY + 5) {
            push_activity(&mut activity, entry(&format!("tool_{index}"), "allowed"));
        }
        assert_eq!(activity.len(), MAX_ACTIVITY);
        assert_eq!(activity.front().unwrap().tool, "tool_5");
        assert_eq!(
            activity.back().unwrap().tool,
            format!("tool_{}", MAX_ACTIVITY + 4)
        );
        assert!(activity.iter().all(|row| row.outcome == "allowed"));
    }
}

#[cfg(test)]
mod call_budget_tests {
    use super::call_budget;
    use serde_json::json;
    use std::time::Duration;

    #[test]
    fn page_actions_get_seven_seconds_without_changing_other_budgets() {
        assert!(super::is_tab_action("upload_file"));
        assert_eq!(
            call_budget(&json!({"name":"click"})),
            Duration::from_secs(7)
        );
        assert_eq!(call_budget(&json!({"name":"fill"})), Duration::from_secs(7));
        assert_eq!(
            call_budget(&json!({"name":"upload_file"})),
            Duration::from_secs(7)
        );
        assert_eq!(
            call_budget(&json!({"name":"get_page_text"})),
            Duration::from_secs(7)
        );
        assert_eq!(
            call_budget(&json!({"name":"tools/list"})),
            Duration::from_secs(3)
        );
        assert_eq!(
            call_budget(&json!({"name":"wait_for_navigation","arguments":{"timeout_ms":1250}})),
            Duration::from_millis(2250)
        );
    }
}

#[cfg(test)]
mod line_limit_tests {
    use super::{line_within_limit, max_line, EndpointMode, MAX_INTERACTION_LINE, MAX_LINE};
    use crate::interaction::InteractionRequest;
    use crab_protocol::McpRequest;
    use serde_json::{Map, Value};

    #[test]
    fn escaped_utf8_interaction_text_fits_and_oversize_lines_are_rejected() {
        // Python clients commonly use ensure_ascii=True: each UTF-8 2-byte
        // character becomes a six-byte JSON escape, producing a ~98 KiB line.
        let escaped_text = "\\u00e9".repeat(16_384);
        let wire = format!(
            r#"{{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{{"name":"fill","arguments":{{"tab_id":"si_test","handle":"eh_test","text":"{escaped_text}"}}}}}}"#
        );
        let wire_bytes = wire.as_bytes();
        assert!(wire_bytes.len() > MAX_LINE);
        assert!(line_within_limit(
            EndpointMode::Interaction,
            wire_bytes.len()
        ));

        // Exercise the same decode/argument-validation path used after a line
        // has passed the mode-specific socket bound.
        let request = McpRequest::decode(&wire).unwrap();
        assert_eq!(request.method, "tools/call");
        let params = request.params.unwrap();
        let args: Map<String, Value> = params["arguments"].as_object().unwrap().clone();
        assert!(InteractionRequest::parse("fill", &args).is_ok());

        assert!(max_line(EndpointMode::Read) == MAX_LINE);
        assert!(max_line(EndpointMode::Journey) == MAX_LINE);
        assert!(max_line(EndpointMode::Interaction) == MAX_INTERACTION_LINE);
        assert!(max_line(EndpointMode::Interaction) < 512 * 1024);
        assert!(!line_within_limit(
            EndpointMode::Interaction,
            MAX_INTERACTION_LINE + 1
        ));
        assert!(!line_within_limit(EndpointMode::Read, MAX_LINE + 1));
    }
}
