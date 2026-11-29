//! Headless CrabScape: a display-less Chromium with the CrabScape agent surface.
//!
//! Two modes:
//!   crab-headless --once https://example.com --png /tmp/shot.png
//!   crab-headless --agent --support-dir /data
//!
//! The second publishes the own-tab agent endpoint beside the support directory
//! and keeps running until SIGINT/SIGTERM.

mod provider;
mod tcp;

use crab_agent::{endpoint::ReadEndpoint, interaction::headless_grant};
use crab_protocol::grant::{EngineProfileId, Transport};
use provider::HeadlessProvider;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

static STOP: AtomicBool = AtomicBool::new(false);

extern "C" fn stop(_: libc::c_int) {
    STOP.store(true, Ordering::Release);
}

fn main() {
    if let Err(error) = run() {
        eprintln!("crab-headless: {error}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let mut support = std::env::var_os("CRAB_HEADLESS_SUPPORT")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/data"));
    let mut chrome = std::env::var_os("CRAB_CHROME").map(PathBuf::from);
    let mut url = "about:blank".to_string();
    let mut once = false;
    let mut agent = false;
    let mut check = false;
    let mut probe = false;
    let mut journey = false;
    let mut png: Option<PathBuf> = None;
    let mut sandbox = false;
    let mut allowed_sensitive: Vec<String> = Vec::new();
    let mut tcp_address: Option<SocketAddr> = None;
    let mut tcp_token_file: Option<PathBuf> = None;
    let mut tcp_allow_remote = false;
    let mut idle_tab_secs = 1800_u64;
    let mut arguments = std::env::args().skip(1);
    while let Some(argument) = arguments.next() {
        match argument.as_str() {
            "--support-dir" => {
                support = PathBuf::from(arguments.next().ok_or("--support-dir needs a value")?);
            }
            "--chrome" => {
                chrome = Some(PathBuf::from(
                    arguments.next().ok_or("--chrome needs a value")?,
                ));
            }
            "--url" => url = arguments.next().ok_or("--url needs a value")?,
            "--once" => once = true,
            "--agent" => agent = true,
            "--check" => check = true,
            "--probe" => probe = true,
            "--journey" => journey = true,
            "--png" => {
                png = Some(PathBuf::from(
                    arguments.next().ok_or("--png needs a value")?,
                ))
            }
            "--sandbox" => sandbox = true,
            "--allow-sensitive" => allowed_sensitive.push(
                arguments
                    .next()
                    .ok_or("--allow-sensitive needs an origin")?,
            ),
            "--tcp" => {
                tcp_address = Some(
                    arguments
                        .next()
                        .ok_or("--tcp needs an address")?
                        .parse()
                        .map_err(|error| format!("invalid --tcp address: {error}"))?,
                );
            }
            "--idle-tab-secs" => {
                idle_tab_secs = arguments
                    .next()
                    .ok_or("--idle-tab-secs needs a value")?
                    .parse()
                    .map_err(|error| format!("invalid --idle-tab-secs value: {error}"))?;
            }
            "--tcp-token-file" => {
                tcp_token_file = Some(PathBuf::from(
                    arguments.next().ok_or("--tcp-token-file needs a path")?,
                ));
            }
            "--tcp-allow-remote" => tcp_allow_remote = true,
            "--help" | "-h" => {
                println!(
                    "crab-headless [--agent] [--once] [--journey] [--check] [--probe] [--url URL] [--png FILE] [--support-dir DIR] [--chrome PATH] [--sandbox] [--idle-tab-secs N] [--tcp 127.0.0.1:PORT] [--tcp-token-file PATH] [--tcp-allow-remote] [--allow-sensitive ORIGIN]...\n\
\n\
Agent mode reclaims non-active tabs after 1800 seconds idle by default; --idle-tab-secs 0 disables it.\n\
TCP is loopback-only by default. Token auth requires a private token file (mode 0600 or stricter, at least 16 bytes). Remote binding requires both --tcp-token-file and --tcp-allow-remote; provide a trusted network boundary or TLS."
                );
                return Ok(());
            }
            other => return Err(format!("unknown option {other}")),
        }
    }
    if tcp_token_file.is_some() && tcp_address.is_none() {
        return Err("--tcp-token-file requires --tcp".into());
    }
    if tcp_allow_remote && (tcp_address.is_none() || tcp_token_file.is_none()) {
        return Err("--tcp-allow-remote requires both --tcp and --tcp-token-file".into());
    }
    if check {
        return check_endpoint(&support);
    }
    if probe {
        return probe_endpoint(&support);
    }
    if once == agent && !journey {
        return Err("choose exactly one of --once or --agent".into());
    }
    let tcp_token = tcp_token_file
        .as_deref()
        .map(tcp::read_token_file)
        .transpose()?;
    let chrome = chrome
        .filter(|path| path.exists())
        .or_else(default_chrome)
        .ok_or("Chromium was not found; pass --chrome or CRAB_CHROME")?;
    std::fs::create_dir_all(&support).map_err(|error| error.to_string())?;

    let mut provider =
        HeadlessProvider::start(&chrome, &support, &url, sandbox, allowed_sensitive)?;
    if journey {
        let url = if url == "about:blank" {
            crab_browser_core::journey::fixture_url()
        } else {
            url
        };
        let receipt = provider.journey(&url);
        println!("{}", serde_json::to_string(&receipt).unwrap());
        let ok = receipt.get("ok").and_then(serde_json::Value::as_bool) == Some(true);
        return if ok {
            Ok(())
        } else {
            Err("journey failed".into())
        };
    }
    if once {
        let payload = provider.smoke(&url, png.as_deref())?;
        println!("{}", serde_json::to_string(&payload).unwrap());
        return Ok(());
    }

    unsafe {
        libc::signal(libc::SIGINT, stop as *const () as usize);
        libc::signal(libc::SIGTERM, stop as *const () as usize);
    }
    let grant = headless_grant(
        EngineProfileId {
            raw_value: "pf_headless".into(),
        },
        Transport::Stdio,
    );
    let mut endpoint =
        ReadEndpoint::start_headless(&support, grant).map_err(|error| error.to_string())?;
    if let Some(address) = tcp_address {
        let local = tcp::start(address, support.clone(), tcp_token, tcp_allow_remote)?;
        if tcp_allow_remote {
            eprintln!("crab-headless authenticated TCP bridge on {local} (remote network boundary/TLS is the operator's responsibility)");
        } else {
            eprintln!("crab-headless TCP bridge on {local} (loopback only; use an SSH tunnel)");
        }
    }
    eprintln!(
        "crab-headless ready support={} chrome={}",
        support.display(),
        chrome.display()
    );
    let mut last_health = std::time::Instant::now();
    while !STOP.load(Ordering::Acquire) {
        endpoint.poll_provider(&mut provider);
        if last_health.elapsed() >= Duration::from_millis(500) {
            last_health = std::time::Instant::now();
            if !provider.chrome_alive() {
                eprintln!("crab-headless: Chromium exited; restarting the service");
                endpoint.stop_provider(&mut provider);
                std::process::exit(70);
            }
            if idle_tab_secs > 0 {
                let reclaimed = provider.reclaim_idle_tabs(Duration::from_secs(idle_tab_secs));
                if !reclaimed.is_empty() {
                    eprintln!("crab-headless: reclaimed {} idle tab(s)", reclaimed.len());
                }
            }
        }
        std::thread::sleep(Duration::from_millis(5));
    }
    endpoint.stop_provider(&mut provider);
    Ok(())
}

fn check_endpoint(support: &std::path::Path) -> Result<(), String> {
    let discovery: serde_json::Value = serde_json::from_slice(
        &std::fs::read(support.join("rust-agent-headless.json"))
            .map_err(|error| format!("no headless discovery: {error}"))?,
    )
    .map_err(|error| format!("invalid headless discovery: {error}"))?;
    let socket = discovery
        .get("socket")
        .and_then(serde_json::Value::as_str)
        .ok_or("discovery has no socket")?;
    std::os::unix::net::UnixStream::connect(socket)
        .map(|_| ())
        .map_err(|error| format!("socket is not accepting: {error}"))
}

fn probe_endpoint(support: &std::path::Path) -> Result<(), String> {
    use std::io::{BufRead, BufReader, Write};
    let discovery: serde_json::Value = serde_json::from_slice(
        &std::fs::read(support.join("rust-agent-headless.json"))
            .map_err(|error| format!("no headless discovery: {error}"))?,
    )
    .map_err(|error| format!("invalid headless discovery: {error}"))?;
    let socket = discovery
        .get("socket")
        .and_then(serde_json::Value::as_str)
        .ok_or("discovery has no socket")?;
    let mut stream = std::os::unix::net::UnixStream::connect(socket)
        .map_err(|error| format!("socket is not accepting: {error}"))?;
    stream
        .set_read_timeout(Some(Duration::from_secs(10)))
        .map_err(|error| error.to_string())?;
    let mut reader = BufReader::new(stream.try_clone().map_err(|error| error.to_string())?);
    let mut line = String::new();
    let request = serde_json::json!({
        "jsonrpc": "2.0", "id": 1, "method": "initialize",
        "params": {"protocolVersion": "2025-11-25", "clientInfo": {"name": "crab-headless-probe"}}
    });
    stream
        .write_all(
            format!(
                "{request}
"
            )
            .as_bytes(),
        )
        .map_err(|error| error.to_string())?;
    reader
        .read_line(&mut line)
        .map_err(|error| error.to_string())?;
    let init: serde_json::Value =
        serde_json::from_str(&line).map_err(|error| format!("initialize: {error}"))?;
    if init.get("error").is_some() || init.get("result").is_none() {
        return Err(format!("initialize failed: {init}"));
    }
    line.clear();
    let request = serde_json::json!({
        "jsonrpc": "2.0", "id": 2, "method": "tools/call",
        "params": {"name": "capabilities", "arguments": {}}
    });
    stream
        .write_all(
            format!(
                "{request}
"
            )
            .as_bytes(),
        )
        .map_err(|error| error.to_string())?;
    reader
        .read_line(&mut line)
        .map_err(|error| error.to_string())?;
    let response: serde_json::Value =
        serde_json::from_str(&line).map_err(|error| format!("capabilities: {error}"))?;
    let text = response
        .pointer("/result/content/0/text")
        .and_then(serde_json::Value::as_str)
        .ok_or("capabilities returned no envelope")?;
    let envelope: serde_json::Value =
        serde_json::from_str(text).map_err(|error| error.to_string())?;
    let data: serde_json::Value = serde_json::from_str(
        envelope
            .get("data")
            .and_then(serde_json::Value::as_str)
            .ok_or("capabilities envelope has no data")?,
    )
    .map_err(|error| error.to_string())?;
    let tools = data
        .get("tool_count")
        .and_then(serde_json::Value::as_u64)
        .unwrap_or(0);
    println!("{}", serde_json::json!({"result": "ok", "tools": tools}));
    Ok(())
}

fn default_chrome() -> Option<PathBuf> {
    [
        "/usr/bin/chromium",
        "/usr/bin/chromium-browser",
        "/usr/bin/google-chrome",
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    ]
    .into_iter()
    .map(PathBuf::from)
    .find(|path| path.exists())
}
