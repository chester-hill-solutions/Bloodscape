//! TCP bridge to the Unix MCP socket.
//!
//! The bridge is loopback-only unless both token authentication and the
//! explicit `--tcp-allow-remote` opt-in are enabled. Remote listeners should
//! only be used behind a trusted network boundary or TLS-terminating proxy.

use serde_json::json;
use std::fs::{self, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

const MAX_CONNECTIONS: usize = 8;
const MAX_AUTH_LINE: usize = 1024;
const AUTH_TIMEOUT: Duration = Duration::from_secs(5);
const UNAUTHORIZED: &[u8] =
    b"{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32001,\"message\":\"unauthorized\"}}\n";

/// Read and validate a private token file. O_NOFOLLOW closes the gap between
/// checking the path and opening it, while the opened file is checked again.
pub fn read_token_file(path: &Path) -> Result<Vec<u8>, String> {
    let path_metadata = fs::symlink_metadata(path).map_err(|error| {
        format!(
            "could not inspect TCP token file {}: {error}",
            path.display()
        )
    })?;
    validate_token_metadata(&path_metadata, path)?;

    let mut file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(path)
        .map_err(|error| format!("could not open TCP token file {}: {error}", path.display()))?;
    let metadata = file.metadata().map_err(|error| {
        format!(
            "could not inspect TCP token file {}: {error}",
            path.display()
        )
    })?;
    validate_token_metadata(&metadata, path)?;

    let mut token = Vec::new();
    file.read_to_end(&mut token)
        .map_err(|error| format!("could not read TCP token file {}: {error}", path.display()))?;
    if token.last() == Some(&b'\n') {
        token.pop();
    }
    if token.len() < 16 {
        return Err("TCP token must contain at least 16 bytes".into());
    }
    if token.contains(&b'\n') || token.contains(&b'\r') {
        return Err("TCP token must be a single line".into());
    }
    Ok(token)
}

fn validate_token_metadata(metadata: &fs::Metadata, path: &Path) -> Result<(), String> {
    if !metadata.file_type().is_file() {
        return Err(format!(
            "TCP token path is not a regular file: {}",
            path.display()
        ));
    }
    if metadata.mode() & 0o077 != 0 {
        return Err(format!(
            "TCP token file must not be accessible by group or others: {}",
            path.display()
        ));
    }
    Ok(())
}

pub fn start(
    address: SocketAddr,
    support: PathBuf,
    token: Option<Vec<u8>>,
    allow_remote: bool,
) -> Result<SocketAddr, String> {
    if !address.ip().is_loopback() && !(token.is_some() && allow_remote) {
        return Err(
            "TCP bridge refuses non-loopback addresses without --tcp-token-file and --tcp-allow-remote"
                .into(),
        );
    }
    let listener = TcpListener::bind(address)
        .map_err(|error| format!("could not bind the TCP bridge: {error}"))?;
    let local = listener
        .local_addr()
        .map_err(|error| format!("could not read the TCP bridge address: {error}"))?;
    let discovery = support.join("tcp.json");
    let mut file = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&discovery)
        .map_err(|error| format!("could not write {}: {error}", discovery.display()))?;
    writeln!(
        file,
        "{}",
        json!({
            "address": local.to_string(),
            "transport": "tcp",
            "auth": if token.is_some() { "token" } else { "loopback-only" },
            "note": if token.is_some() {
                "Token authentication is enabled; remote use still requires a trusted network boundary or TLS."
            } else {
                "Loopback-only; remote clients must use an SSH tunnel."
            },
        })
    )
    .map_err(|error| format!("could not write {}: {error}", discovery.display()))?;
    file.sync_all()
        .map_err(|error| format!("could not sync {}: {error}", discovery.display()))?;

    let active = Arc::new(AtomicUsize::new(0));
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { continue };
            if active.fetch_add(1, Ordering::AcqRel) >= MAX_CONNECTIONS {
                active.fetch_sub(1, Ordering::AcqRel);
                continue;
            }
            let support = support.clone();
            let token = token.clone();
            let active = active.clone();
            thread::spawn(move || {
                let _ = bridge(stream, &support, token.as_deref());
                active.fetch_sub(1, Ordering::AcqRel);
            });
        }
    });
    Ok(local)
}

fn bridge(mut stream: TcpStream, support: &Path, token: Option<&[u8]>) -> Result<(), String> {
    if let Some(token) = token {
        stream
            .set_read_timeout(Some(AUTH_TIMEOUT))
            .map_err(|error| error.to_string())?;
        let authorized = read_auth_line(&mut stream)
            .map(|line| {
                line.strip_prefix(b"AUTH ")
                    .is_some_and(|candidate| constant_time_eq(candidate, token))
            })
            .unwrap_or(false);
        if !authorized {
            let _ = stream.write_all(UNAUTHORIZED);
            let _ = stream.shutdown(std::net::Shutdown::Both);
            return Ok(());
        }
        stream
            .write_all(b"{\"auth\":\"ok\"}\n")
            .map_err(|error| error.to_string())?;
        stream
            .set_read_timeout(None)
            .map_err(|error| error.to_string())?;
    }

    // Do not read discovery or connect to the Unix socket before auth passes.
    let discovery: serde_json::Value = serde_json::from_slice(
        &fs::read(support.join("rust-agent-headless.json")).map_err(|error| error.to_string())?,
    )
    .map_err(|error| error.to_string())?;
    let socket = discovery
        .get("socket")
        .and_then(serde_json::Value::as_str)
        .ok_or("discovery has no socket")?;
    let unix = UnixStream::connect(socket).map_err(|error| error.to_string())?;
    let mut tcp_read = stream.try_clone().map_err(|error| error.to_string())?;
    let mut tcp_write = stream;
    let mut unix_read = unix.try_clone().map_err(|error| error.to_string())?;
    let mut unix_write = unix;
    let up = thread::spawn(move || {
        let _ = std::io::copy(&mut tcp_read, &mut unix_write);
        let _ = unix_write.shutdown(std::net::Shutdown::Write);
    });
    let _ = std::io::copy(&mut unix_read, &mut tcp_write);
    let _ = tcp_write.shutdown(std::net::Shutdown::Both);
    let _ = up.join();
    Ok(())
}

fn read_auth_line(stream: &mut TcpStream) -> std::io::Result<Vec<u8>> {
    let mut line = Vec::with_capacity(64);
    let mut byte = [0u8; 1];
    while line.len() < MAX_AUTH_LINE {
        stream.read_exact(&mut byte)?;
        if byte[0] == b'\n' {
            if line.last() == Some(&b'\r') {
                line.pop();
            }
            return Ok(line);
        }
        line.push(byte[0]);
    }
    Err(std::io::Error::new(
        ErrorKind::InvalidData,
        "authentication line exceeds limit",
    ))
}

fn constant_time_eq(candidate: &[u8], expected: &[u8]) -> bool {
    // Include length in the accumulated difference and iterate across the
    // larger input, avoiding an early return on either length or byte mismatch.
    let mut difference = candidate.len() ^ expected.len();
    let length = candidate.len().max(expected.len());
    for index in 0..length {
        let left = candidate.get(index).copied().unwrap_or(0);
        let right = expected.get(index).copied().unwrap_or(0);
        difference |= usize::from(left ^ right);
    }
    difference == 0
}

#[allow(dead_code)]
fn is_disconnect(error: &std::io::Error) -> bool {
    matches!(
        error.kind(),
        ErrorKind::BrokenPipe | ErrorKind::ConnectionReset | ErrorKind::UnexpectedEof
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::io::{BufRead, BufReader};
    use std::os::unix::fs::{symlink, PermissionsExt};
    use std::os::unix::net::UnixListener;
    use std::sync::atomic::{AtomicU64, Ordering};

    static NEXT_TEMP: AtomicU64 = AtomicU64::new(0);

    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!(
                "crab-headless-tcp-{}-{}",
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

    fn write_token(path: &Path, token: &[u8], mode: u32) {
        fs::write(path, token).unwrap();
        fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
    }

    fn support_with_socket(path: &Path, socket: &Path) {
        fs::write(
            path.join("rust-agent-headless.json"),
            json!({"socket": socket.to_string_lossy()}).to_string(),
        )
        .unwrap();
    }

    fn socket_path(temp: &TempDir, name: &str) -> PathBuf {
        temp.0.join(name)
    }

    #[test]
    fn token_file_validation_enforces_file_type_permissions_and_strength() {
        let temp = TempDir::new();
        let missing = temp.0.join("missing");
        assert!(read_token_file(&missing).is_err());

        let target = temp.0.join("target");
        write_token(&target, b"0123456789abcdef\n", 0o600);
        let link = temp.0.join("link");
        symlink(&target, &link).unwrap();
        assert!(read_token_file(&link).is_err());

        let world_readable = temp.0.join("world-readable");
        write_token(&world_readable, b"0123456789abcdef", 0o644);
        assert!(read_token_file(&world_readable).is_err());

        let empty = temp.0.join("empty");
        write_token(&empty, b"\n", 0o600);
        assert!(read_token_file(&empty).is_err());

        let short = temp.0.join("short");
        write_token(&short, b"0123456789abcde", 0o600);
        assert!(read_token_file(&short).is_err());

        let valid = temp.0.join("valid");
        write_token(&valid, b"0123456789abcdef\n", 0o600);
        assert_eq!(read_token_file(&valid).unwrap(), b"0123456789abcdef");
    }

    #[test]
    fn non_loopback_is_refused_without_authentication() {
        let temp = TempDir::new();
        let result = start("192.0.2.1:0".parse().unwrap(), temp.0.clone(), None, false);
        assert!(result.unwrap_err().contains("refuses non-loopback"));
    }

    #[test]
    fn authenticated_bridge_rejects_bad_or_missing_auth_before_socket_access() {
        for auth_line in [Some(b"AUTH wrong-token\n".as_slice()), None] {
            let temp = TempDir::new();
            let unix_path = socket_path(&temp, "read.sock");
            let unix_listener = UnixListener::bind(&unix_path).unwrap();
            unix_listener.set_nonblocking(true).unwrap();
            support_with_socket(&temp.0, &unix_path);
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let address = listener.local_addr().unwrap();
            let support = temp.0.clone();
            let server = thread::spawn(move || {
                let (stream, _) = listener.accept().unwrap();
                bridge(stream, &support, Some(b"0123456789abcdef"))
            });

            let mut client = TcpStream::connect(address).unwrap();
            if let Some(line) = auth_line {
                client.write_all(line).unwrap();
            } else {
                client.shutdown(std::net::Shutdown::Write).unwrap();
            }
            let mut response = String::new();
            BufReader::new(client).read_line(&mut response).unwrap();
            let response: serde_json::Value = serde_json::from_str(&response).unwrap();
            assert_eq!(
                response
                    .pointer("/error/code")
                    .and_then(|value| value.as_i64()),
                Some(-32001)
            );
            assert!(server.join().unwrap().is_ok());
            assert_eq!(
                unix_listener.accept().unwrap_err().kind(),
                ErrorKind::WouldBlock
            );
        }
    }

    #[test]
    fn authenticated_bridge_proxies_to_a_real_unix_listener() {
        let temp = TempDir::new();
        let path = socket_path(&temp, "read.sock");
        let listener = UnixListener::bind(&path).unwrap();
        support_with_socket(&temp.0, &path);

        let server = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = Vec::new();
            stream.read_to_end(&mut request).unwrap();
            assert_eq!(request, b"request\n");
            stream.write_all(b"response\n").unwrap();
        });

        let tcp_listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = tcp_listener.local_addr().unwrap();
        let support = temp.0.clone();
        let bridge_thread = thread::spawn(move || {
            let (stream, _) = tcp_listener.accept().unwrap();
            bridge(stream, &support, Some(b"0123456789abcdef"))
        });

        let mut client = TcpStream::connect(address).unwrap();
        let mut reader = BufReader::new(client.try_clone().unwrap());
        client.write_all(b"AUTH 0123456789abcdef\n").unwrap();
        let mut ack = String::new();
        reader.read_line(&mut ack).unwrap();
        assert_eq!(ack, "{\"auth\":\"ok\"}\n");
        client.write_all(b"request\n").unwrap();
        client.shutdown(std::net::Shutdown::Write).unwrap();
        let mut response = String::new();
        reader.read_line(&mut response).unwrap();
        assert_eq!(response, "response\n");

        server.join().unwrap();
        assert!(bridge_thread.join().unwrap().is_ok());
    }
}
