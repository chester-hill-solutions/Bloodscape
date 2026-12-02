//! `crab-mcp`: stdio MCP client for a running CrabScape agent endpoint.
//!
//! An MCP host (opencode, Claude Desktop, …) spawns this binary. It finds the
//! endpoint's discovery file, connects to the published Unix socket — or to the
//! authenticated TCP bridge when the browser is on another machine — and copies
//! newline-delimited JSON-RPC in both directions.
//!
//! Nothing but the browser's bytes may reach stdout. A stray log line corrupts
//! the MCP session, so all diagnostics go to stderr.

use std::fs;
use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpStream};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::thread;

/// Discovery files in preference order. Only one kind is published per support
/// directory, so the order matters only if several are left behind.
const DISCOVERY_FILES: &[&str] = &[
    "rust-agent-headless.json",
    "rust-agent-interaction.json",
    "rust-agent-journey.json",
    "rust-agent-read.json",
];

const USAGE: &str = "crab-mcp — stdio MCP client for a CrabScape browser endpoint

Usage: crab-mcp [options]

Options:
  --support-dir DIR   Browser support directory (default: CRAB_SUPPORT_DIR,
                      then ~/Library/Application Support/CrabScape Rust, then /data)
  --discovery PATH    Use this discovery file instead of scanning the support directory
  --socket PATH       Connect to this Unix socket directly
  --tcp ADDR          Connect to a TCP bridge instead (e.g. 127.0.0.1:7777)
  --token-file PATH   Bearer token for a --tcp bridge that requires AUTH
  --check             Report whether an endpoint is reachable, then exit
  -V, --version       Print the client version
  -h, --help          Print this help

The host speaks MCP over stdin/stdout; this process is the only bridge. Remote
browsers should be reached through an SSH tunnel or a private network, not by
publishing the bridge.";

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("crab-mcp: {error}");
            ExitCode::FAILURE
        }
    }
}

#[derive(Debug)]
struct Options {
    support_dir: Option<PathBuf>,
    discovery: Option<PathBuf>,
    socket: Option<PathBuf>,
    tcp: Option<String>,
    token_file: Option<PathBuf>,
    check: bool,
}

fn run() -> Result<(), String> {
    let options = parse(std::env::args().skip(1))?;

    if options.check {
        let endpoint = resolve(&options)?;
        connect(&endpoint, options.token_file.as_deref())?;
        eprintln!("crab-mcp: endpoint reachable ({})", endpoint.describe());
        return Ok(());
    }

    let endpoint = resolve(&options)?;
    let stream = connect(&endpoint, options.token_file.as_deref())?;
    relay(stream);
    Ok(())
}

fn parse(arguments: impl Iterator<Item = String>) -> Result<Options, String> {
    let mut options = Options {
        support_dir: std::env::var_os("CRAB_SUPPORT_DIR").map(PathBuf::from),
        discovery: None,
        socket: None,
        tcp: None,
        token_file: None,
        check: false,
    };
    let mut arguments = arguments;
    while let Some(argument) = arguments.next() {
        let mut value = |name: &str| {
            arguments
                .next()
                .ok_or_else(|| format!("{name} needs a value"))
        };
        match argument.as_str() {
            "--support-dir" => options.support_dir = Some(PathBuf::from(value("--support-dir")?)),
            "--discovery" => options.discovery = Some(PathBuf::from(value("--discovery")?)),
            "--socket" => options.socket = Some(PathBuf::from(value("--socket")?)),
            "--tcp" => options.tcp = Some(value("--tcp")?),
            "--token-file" => options.token_file = Some(PathBuf::from(value("--token-file")?)),
            "--check" => options.check = true,
            "--version" | "-V" => {
                println!("crab-mcp {}", env!("CARGO_PKG_VERSION"));
                std::process::exit(0);
            }
            "--help" | "-h" => {
                println!("{USAGE}");
                std::process::exit(0);
            }
            other => return Err(format!("unknown option {other}\n\n{USAGE}")),
        }
    }
    if options.socket.is_some() && options.tcp.is_some() {
        return Err("choose one of --socket or --tcp".into());
    }
    if options.token_file.is_some() && options.tcp.is_none() {
        return Err("--token-file requires --tcp".into());
    }
    Ok(options)
}

#[derive(Debug)]
enum Endpoint {
    Unix(PathBuf),
    Tcp(String),
}

impl Endpoint {
    fn describe(&self) -> String {
        match self {
            Self::Unix(path) => format!("unix {}", path.display()),
            Self::Tcp(address) => format!("tcp {address}"),
        }
    }
}

fn resolve(options: &Options) -> Result<Endpoint, String> {
    if let Some(address) = &options.tcp {
        return Ok(Endpoint::Tcp(address.clone()));
    }
    if let Some(path) = &options.socket {
        return Ok(Endpoint::Unix(path.clone()));
    }

    let (discovery, mounted_support) = match &options.discovery {
        Some(path) => (
            path.clone(),
            path.parent()
                .unwrap_or_else(|| Path::new("."))
                .to_path_buf(),
        ),
        None => {
            let support = support_dir(options)?;
            let discovery = discovery_in(&support)?;
            (discovery, support)
        }
    };
    let contents = fs::read(&discovery).map_err(|error| {
        format!(
            "no browser endpoint: could not read {}: {error}\n\
             Start the browser with an agent endpoint (crabscape --agent-interaction, \
             or crab-headless --agent) and check --support-dir.",
            discovery.display()
        )
    })?;
    let record: serde_json::Value = serde_json::from_slice(&contents)
        .map_err(|error| format!("invalid discovery {}: {error}", discovery.display()))?;
    let socket = record
        .get("socket")
        .and_then(serde_json::Value::as_str)
        .ok_or_else(|| format!("discovery {} has no socket", discovery.display()))?;
    Ok(Endpoint::Unix(resolve_socket(socket, &mounted_support)))
}

/// A discovery record carries the publisher's absolute socket path. When the
/// support directory is mounted at a different path (a separate container),
/// reconstruct the `run-<pid>/read.sock` tail under our mount. Anything that
/// is not that shape is left alone, so an explicit path is never rewritten.
fn resolve_socket(recorded: &str, support: &Path) -> PathBuf {
    let path = PathBuf::from(recorded);
    if path.exists() {
        return path;
    }
    let Some(run_dir) = path.parent().and_then(Path::file_name) else {
        return path;
    };
    let Some(file) = path.file_name() else {
        return path;
    };
    if !run_dir.to_string_lossy().starts_with("run-") {
        return path;
    }
    let candidate = support.join(run_dir).join(file);
    if candidate.exists() {
        candidate
    } else {
        path
    }
}

fn support_dir(options: &Options) -> Result<PathBuf, String> {
    if let Some(path) = &options.support_dir {
        return Ok(path.clone());
    }
    for candidate in default_support_dirs() {
        if candidate.join("rust-agent-headless.json").exists()
            || candidate.join("rust-agent-interaction.json").exists()
            || candidate.join("rust-agent-journey.json").exists()
            || candidate.join("rust-agent-read.json").exists()
        {
            return Ok(candidate);
        }
    }
    Err("no support directory: pass --support-dir or set CRAB_SUPPORT_DIR".into())
}

fn default_support_dirs() -> Vec<PathBuf> {
    let mut candidates = Vec::new();
    if let Some(home) = std::env::var_os("HOME") {
        candidates.push(
            PathBuf::from(home)
                .join("Library/Application Support")
                .join("CrabScape Rust"),
        );
    }
    candidates.push(PathBuf::from("/data"));
    candidates
}

/// Newest discovery file wins; a stale file from a crashed run must not shadow
/// the browser that is actually running.
fn discovery_in(support: &Path) -> Result<PathBuf, String> {
    DISCOVERY_FILES
        .iter()
        .map(|name| support.join(name))
        .filter_map(|path| {
            let modified = fs::metadata(&path).ok()?.modified().ok()?;
            Some((modified, path))
        })
        .max_by_key(|(modified, _)| *modified)
        .map(|(_, path)| path)
        .ok_or_else(|| {
            format!(
                "no browser endpoint in {}: start the browser with an agent endpoint \
                 (crabscape --agent-interaction, or crab-headless --agent)",
                support.display()
            )
        })
}

fn connect(endpoint: &Endpoint, token_file: Option<&Path>) -> Result<Stream, String> {
    match endpoint {
        Endpoint::Unix(path) => UnixStream::connect(path)
            .map(Stream::Unix)
            .map_err(|error| {
                format!(
                    "could not connect to {}: {error}\n\
                     The browser may have exited and left a stale discovery file.",
                    path.display()
                )
            }),
        Endpoint::Tcp(address) => {
            let stream = TcpStream::connect(address)
                .map_err(|error| format!("could not connect to {address}: {error}"))?;
            if let Some(path) = token_file {
                let token = read_token(path)?;
                authenticate(&stream, &token)?;
            }
            Ok(Stream::Tcp(stream))
        }
    }
}

fn read_token(path: &Path) -> Result<Vec<u8>, String> {
    let token = fs::read(path)
        .map_err(|error| format!("could not read token file {}: {error}", path.display()))?;
    let token = token
        .strip_suffix(b"\n")
        .map(<[u8]>::to_vec)
        .unwrap_or(token);
    if token.len() < 16 {
        return Err(format!(
            "token file {} must contain at least 16 bytes",
            path.display()
        ));
    }
    if token.contains(&b'\n') || token.contains(&b'\r') {
        return Err(format!(
            "token file {} must be a single line",
            path.display()
        ));
    }
    Ok(token)
}

fn authenticate(stream: &TcpStream, token: &[u8]) -> Result<(), String> {
    let mut writer = stream
        .try_clone()
        .map_err(|error| format!("could not clone the TCP stream: {error}"))?;
    writer
        .write_all(b"AUTH ")
        .and_then(|()| writer.write_all(token))
        .and_then(|()| writer.write_all(b"\n"))
        .map_err(|error| format!("could not send the AUTH line: {error}"))?;

    // Read byte by byte: a buffered read could swallow the first MCP message.
    let mut reader = stream
        .try_clone()
        .map_err(|error| format!("could not clone the TCP stream: {error}"))?;
    let mut line = Vec::new();
    let mut byte = [0u8; 1];
    while line.len() < 1024 {
        reader
            .read_exact(&mut byte)
            .map_err(|error| format!("could not read the AUTH reply: {error}"))?;
        if byte[0] == b'\n' {
            break;
        }
        line.push(byte[0]);
    }
    let reply: serde_json::Value =
        serde_json::from_slice(&line).map_err(|error| format!("invalid AUTH reply: {error}"))?;
    if reply.get("auth").and_then(serde_json::Value::as_str) != Some("ok") {
        return Err("the TCP bridge rejected the token".into());
    }
    Ok(())
}

enum Stream {
    Unix(UnixStream),
    Tcp(TcpStream),
}

impl Stream {
    fn try_clone(&self) -> io::Result<Self> {
        match self {
            Self::Unix(stream) => stream.try_clone().map(Self::Unix),
            Self::Tcp(stream) => stream.try_clone().map(Self::Tcp),
        }
    }

    fn close_write(&mut self) -> io::Result<()> {
        match self {
            Self::Unix(stream) => stream.shutdown(Shutdown::Write),
            Self::Tcp(stream) => stream.shutdown(Shutdown::Write),
        }
    }
}

impl Read for Stream {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        match self {
            Self::Unix(stream) => stream.read(buffer),
            Self::Tcp(stream) => stream.read(buffer),
        }
    }
}

impl Write for Stream {
    fn write(&mut self, buffer: &[u8]) -> io::Result<usize> {
        match self {
            Self::Unix(stream) => stream.write(buffer),
            Self::Tcp(stream) => stream.write(buffer),
        }
    }

    fn flush(&mut self) -> io::Result<()> {
        match self {
            Self::Unix(stream) => stream.flush(),
            Self::Tcp(stream) => stream.flush(),
        }
    }
}

/// Copy stdin to the browser and the browser to stdout until either side
/// closes. The upload thread is deliberately not joined: when the browser goes
/// away the MCP session is over, and waiting on a host-blocked stdin would hang
/// the process instead of exiting.
fn relay(mut browser: Stream) {
    let mut to_browser = match browser.try_clone() {
        Ok(stream) => stream,
        Err(error) => {
            eprintln!("crab-mcp: could not clone the endpoint stream: {error}");
            return;
        }
    };
    thread::spawn(move || {
        let mut stdin = io::stdin().lock();
        let _ = io::copy(&mut stdin, &mut to_browser);
        let _ = to_browser.close_write();
    });

    let mut stdout = io::stdout().lock();
    let _ = io::copy(&mut browser, &mut stdout);
    let _ = stdout.flush();
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::SystemTime;

    static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!(
                "crab-mcp-{}-{}",
                std::process::id(),
                NEXT_TEMP.fetch_add(1, Ordering::Relaxed)
            ));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn options(support: &Path) -> Options {
        Options {
            support_dir: Some(support.to_path_buf()),
            discovery: None,
            socket: None,
            tcp: None,
            token_file: None,
            check: false,
        }
    }

    #[test]
    fn discovery_prefers_the_newest_endpoint_and_names_the_missing_one() {
        let temp = TempDir::new();
        assert!(discovery_in(&temp.0)
            .unwrap_err()
            .contains("--agent-interaction"));

        let older = temp.0.join("rust-agent-journey.json");
        let newer = temp.0.join("rust-agent-headless.json");
        fs::write(&older, "{}").unwrap();
        let past = SystemTime::now() - std::time::Duration::from_secs(60);
        fs::File::options()
            .write(true)
            .open(&older)
            .unwrap()
            .set_modified(past)
            .unwrap();
        fs::write(&newer, "{}").unwrap();

        assert_eq!(discovery_in(&temp.0).unwrap(), newer);
    }

    #[test]
    fn resolve_reads_the_socket_from_discovery_and_rejects_a_broken_record() {
        let temp = TempDir::new();
        let discovery = temp.0.join("rust-agent-interaction.json");
        fs::write(&discovery, r#"{"socket":"/tmp/read.sock"}"#).unwrap();
        match resolve(&options(&temp.0)).unwrap() {
            Endpoint::Unix(path) => assert_eq!(path, PathBuf::from("/tmp/read.sock")),
            Endpoint::Tcp(_) => panic!("expected a Unix endpoint"),
        }

        fs::write(&discovery, r#"{"pid":1}"#).unwrap();
        assert!(resolve(&options(&temp.0))
            .unwrap_err()
            .contains("no socket"));
    }

    #[test]
    fn a_mounted_support_dir_rebuilds_the_publisher_socket_tail() {
        let temp = TempDir::new();
        fs::create_dir_all(temp.0.join("run-42")).unwrap();
        fs::write(temp.0.join("run-42/read.sock"), b"").unwrap();
        assert_eq!(
            resolve_socket("/data/run-42/read.sock", &temp.0),
            temp.0.join("run-42/read.sock")
        );
        assert_eq!(
            resolve_socket("/data/other/read.sock", &temp.0),
            PathBuf::from("/data/other/read.sock")
        );
        assert_eq!(
            resolve_socket("/data/run-99/read.sock", &temp.0),
            PathBuf::from("/data/run-99/read.sock")
        );
    }

    #[test]
    fn tcp_requires_an_explicit_token_file() {
        let parsed = parse(
            ["--tcp", "127.0.0.1:7777", "--token-file", "/tmp/token"]
                .into_iter()
                .map(String::from),
        )
        .unwrap();
        assert_eq!(parsed.tcp.as_deref(), Some("127.0.0.1:7777"));

        let error =
            parse(["--token-file", "/tmp/token"].into_iter().map(String::from)).unwrap_err();
        assert!(error.contains("requires --tcp"));
    }

    #[test]
    fn token_file_must_be_one_line_and_long_enough() {
        let temp = TempDir::new();
        let short = temp.0.join("short");
        fs::write(&short, b"0123456789abcde").unwrap();
        assert!(read_token(&short).is_err());

        let multiline = temp.0.join("multiline");
        fs::write(&multiline, b"0123456789abcdef\nmore").unwrap();
        assert!(read_token(&multiline).is_err());

        let valid = temp.0.join("valid");
        fs::write(&valid, b"0123456789abcdef\n").unwrap();
        assert_eq!(read_token(&valid).unwrap(), b"0123456789abcdef");
    }
}
