//! Headless CrabScape: a display-less Chromium with the CrabScape agent surface.
//!
//! Two modes:
//!   crab-headless --once https://example.com --png /tmp/shot.png
//!   crab-headless --agent --support-dir /data
//!
//! The second publishes the own-tab agent endpoint beside the support directory
//! and keeps running until SIGINT/SIGTERM.

mod cdp;
mod provider;

use crab_agent::{endpoint::ReadEndpoint, interaction::interaction_grant};
use crab_protocol::grant::{EngineProfileId, Transport};
use provider::HeadlessProvider;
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
    let mut png: Option<PathBuf> = None;
    let mut sandbox = false;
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
            "--png" => {
                png = Some(PathBuf::from(
                    arguments.next().ok_or("--png needs a value")?,
                ))
            }
            "--sandbox" => sandbox = true,
            "--help" | "-h" => {
                println!(
                    "crab-headless [--agent] [--once] [--url URL] [--png FILE] [--support-dir DIR] [--chrome PATH] [--sandbox]"
                );
                return Ok(());
            }
            other => return Err(format!("unknown option {other}")),
        }
    }
    if once == agent {
        return Err("choose exactly one of --once or --agent".into());
    }
    let chrome = chrome
        .filter(|path| path.exists())
        .or_else(default_chrome)
        .ok_or("Chromium was not found; pass --chrome or CRAB_CHROME")?;
    std::fs::create_dir_all(&support).map_err(|error| error.to_string())?;

    let mut provider = HeadlessProvider::start(&chrome, &support, &url, sandbox)?;
    if once {
        let payload = provider.smoke(&url, png.as_deref())?;
        println!("{}", serde_json::to_string(&payload).unwrap());
        return Ok(());
    }

    unsafe {
        libc::signal(libc::SIGINT, stop as *const () as usize);
        libc::signal(libc::SIGTERM, stop as *const () as usize);
    }
    let grant = interaction_grant(
        EngineProfileId {
            raw_value: "pf_headless".into(),
        },
        Transport::Stdio,
    );
    let mut endpoint =
        ReadEndpoint::start_headless(&support, grant).map_err(|error| error.to_string())?;
    eprintln!(
        "crab-headless ready support={} chrome={}",
        support.display(),
        chrome.display()
    );
    while !STOP.load(Ordering::Acquire) {
        endpoint.poll_provider(&mut provider);
        std::thread::sleep(Duration::from_millis(5));
    }
    endpoint.stop_provider(&mut provider);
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
