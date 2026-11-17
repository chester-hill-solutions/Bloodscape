//! Loopback-only TCP bridge to the Unix MCP socket.
//!
//! The bridge is intentionally limited to loopback: remote clients use an SSH
//! tunnel (`ssh -L 7777:127.0.0.1:7777 vm`), so the VM's SSH authentication and
//! transport encryption are the remote security boundary. No unauthenticated
//! public listener is ever opened.

use serde_json::json;
use std::fs::OpenOptions;
use std::io::{ErrorKind, Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;

const MAX_CONNECTIONS: usize = 8;

pub fn start(address: SocketAddr, support: PathBuf) -> Result<SocketAddr, String> {
    if !address.ip().is_loopback() {
        return Err("TCP bridge refuses non-loopback addresses; use an SSH tunnel".into());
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
            "transport": "loopback",
            "note": "Remote clients must use an SSH tunnel; no public listener is opened.",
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
            let active = active.clone();
            thread::spawn(move || {
                let _ = bridge(stream, &support);
                active.fetch_sub(1, Ordering::AcqRel);
            });
        }
    });
    Ok(local)
}

fn bridge(stream: TcpStream, support: &std::path::Path) -> Result<(), String> {
    let discovery: serde_json::Value = serde_json::from_slice(
        &std::fs::read(support.join("rust-agent-headless.json"))
            .map_err(|error| error.to_string())?,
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
        let _ = unix_write.shutdown(std::net::Shutdown::Both);
    });
    let _ = std::io::copy(&mut unix_read, &mut tcp_write);
    let _ = tcp_write.shutdown(std::net::Shutdown::Both);
    let _ = up.join();
    Ok(())
}

#[allow(dead_code)]
fn is_disconnect(error: &std::io::Error) -> bool {
    matches!(
        error.kind(),
        ErrorKind::BrokenPipe | ErrorKind::ConnectionReset | ErrorKind::UnexpectedEof
    )
}
