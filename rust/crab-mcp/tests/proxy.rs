//! End-to-end: a fake endpoint on a Unix socket, with the binary as the host's
//! MCP client. This is the failure mode that matters — a proxy that buffers or
//! adds a byte to stdout hangs the agent instead of failing loudly.

use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::thread;

static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!(
            "crab-mcp-e2e-{}-{}",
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

fn endpoint(temp: &Path) -> (UnixListener, PathBuf) {
    let socket = temp.join("read.sock");
    let listener = UnixListener::bind(&socket).unwrap();
    fs::write(
        temp.join("rust-agent-interaction.json"),
        format!(
            r#"{{"protocol_version":1,"pid":{},"socket":"{}"}}"#,
            std::process::id(),
            socket.display()
        ),
    )
    .unwrap();
    (listener, socket)
}

fn binary() -> &'static str {
    env!("CARGO_BIN_EXE_crab-mcp")
}

#[test]
fn version_reports_the_crate_version_and_nothing_else() {
    let output = Command::new(binary()).arg("--version").output().unwrap();
    assert!(output.status.success());
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        concat!("crab-mcp ", env!("CARGO_PKG_VERSION"))
    );
    assert!(output.stderr.is_empty());
}

#[test]
fn proxies_a_json_rpc_line_in_each_direction() {
    let temp = TempDir::new();
    let (listener, _) = endpoint(&temp.0);

    let server = thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let mut reader = BufReader::new(stream.try_clone().unwrap());
        let mut request = String::new();
        reader.read_line(&mut request).unwrap();
        assert_eq!(
            request,
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}\n"
        );
        let mut stream = stream;
        stream
            .write_all(
                b"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"serverInfo\":{\"name\":\"crab\"}}}\n",
            )
            .unwrap();
        stream.flush().unwrap();
    });

    let mut child = Command::new(binary())
        .args(["--support-dir", temp.0.to_str().unwrap()])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();

    let mut stdin = child.stdin.take().unwrap();
    stdin
        .write_all(b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}\n")
        .unwrap();
    stdin.flush().unwrap();

    let mut response = String::new();
    BufReader::new(child.stdout.take().unwrap())
        .read_line(&mut response)
        .unwrap();
    assert_eq!(
        response,
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"serverInfo\":{\"name\":\"crab\"}}}\n"
    );

    drop(stdin);
    server.join().unwrap();
    assert!(child.wait().unwrap().success());
}

#[test]
fn check_reports_a_live_endpoint_and_a_missing_one_fails() {
    let temp = TempDir::new();
    let listener = UnixListener::bind(temp.0.join("read.sock")).unwrap();
    fs::write(
        temp.0.join("rust-agent-headless.json"),
        format!(r#"{{"socket":"{}"}}"#, temp.0.join("read.sock").display()),
    )
    .unwrap();

    let accept = thread::spawn(move || {
        let _ = listener.accept().unwrap();
    });
    let output = Command::new(binary())
        .args(["--check", "--support-dir", temp.0.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(output.status.success(), "{output:?}");
    assert!(String::from_utf8_lossy(&output.stderr).contains("reachable"));
    accept.join().unwrap();

    let empty = TempDir::new();
    let output = Command::new(binary())
        .args(["--check", "--support-dir", empty.0.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("no browser endpoint"));
}

#[test]
fn a_stale_socket_fails_without_writing_to_stdout() {
    let temp = TempDir::new();
    let socket = temp.0.join("read.sock");
    fs::write(
        temp.0.join("rust-agent-interaction.json"),
        format!(r#"{{"socket":"{}"}}"#, socket.display()),
    )
    .unwrap();

    let output = Command::new(binary())
        .args(["--support-dir", temp.0.to_str().unwrap()])
        .output()
        .unwrap();
    assert!(!output.status.success());
    assert!(output.stdout.is_empty(), "{:?}", output.stdout);
    assert!(String::from_utf8_lossy(&output.stderr).contains("stale"));
}
