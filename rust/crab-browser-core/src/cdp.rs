//! Minimal Chrome DevTools Protocol client over `--remote-debugging-pipe`.
//!
//! Chrome reads commands from fd 3 and writes responses to fd 4, with each
//! JSON message terminated by a NUL byte. Staying on pipes avoids a websocket
//! dependency and keeps the container image small.

use serde_json::{json, Value};
use std::collections::HashMap;
use std::fs::File;
use std::io::{ErrorKind, Read, Write};
use std::os::fd::{FromRawFd, RawFd};
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

pub struct Cdp {
    child: Child,
    to_chrome: File,
    from_chrome: File,
    next_id: u64,
    buffer: Vec<u8>,
    results: HashMap<u64, Value>,
    events: Vec<Value>,
}

impl Cdp {
    pub fn launch(
        chrome: &Path,
        user_data_dir: &Path,
        extra_args: &[String],
    ) -> Result<Self, String> {
        let (child_read, parent_write) = pipe()?;
        let (parent_read, child_write) = pipe()?;
        let mut command = Command::new(chrome);
        // A container may run us as a uid with no passwd entry, so Chromium has
        // no home to put its support directories in and exits before CDP
        // answers. Point HOME somewhere writable instead of failing opaquely.
        if std::env::var_os("HOME").is_none() {
            command.env("HOME", std::env::temp_dir());
        }
        command
            .arg("--headless=new")
            .arg("--remote-debugging-pipe")
            .arg(format!("--user-data-dir={}", user_data_dir.display()))
            .arg("--no-first-run")
            .arg("--no-default-browser-check")
            .arg("--disable-background-networking")
            .arg("--disable-sync")
            .arg("--disable-extensions")
            .arg("--disable-component-update")
            .arg("--mute-audio")
            .arg("about:blank")
            .args(extra_args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::inherit());
        unsafe {
            command.pre_exec(move || {
                if libc::dup2(child_read, 3) < 0 || libc::dup2(child_write, 4) < 0 {
                    return Err(std::io::Error::last_os_error());
                }
                // If a source fd already is 3 or 4, closing it after dup2 would
                // close the pipe Chrome is about to use.
                if child_read != 3 && child_read != 4 {
                    libc::close(child_read);
                }
                if child_write != 3 && child_write != 4 {
                    libc::close(child_write);
                }
                Ok(())
            });
        }
        let child = command.spawn().map_err(|error| {
            close_fd(child_read);
            close_fd(child_write);
            close_fd(parent_write);
            close_fd(parent_read);
            format!("could not start Chromium: {error}")
        })?;
        close_fd(child_read);
        close_fd(child_write);
        let to_chrome = unsafe { File::from_raw_fd(parent_write) };
        let from_chrome = unsafe { File::from_raw_fd(parent_read) };
        set_nonblocking(&from_chrome)?;
        let mut cdp = Self {
            child,
            to_chrome,
            from_chrome,
            next_id: 0,
            buffer: Vec::new(),
            results: HashMap::new(),
            events: Vec::new(),
        };
        cdp.wait_for_browser()?;
        Ok(cdp)
    }

    fn wait_for_browser(&mut self) -> Result<(), String> {
        let deadline = Instant::now() + Duration::from_secs(15);
        loop {
            match self.call("Browser.getVersion", json!({}), None) {
                Ok(_) => return Ok(()),
                Err(error) => {
                    if Instant::now() >= deadline {
                        return Err(format!("Chromium did not answer: {error}"));
                    }
                    std::thread::sleep(Duration::from_millis(50));
                }
            }
        }
    }

    pub fn call(
        &mut self,
        method: &str,
        params: Value,
        session: Option<&str>,
    ) -> Result<Value, String> {
        self.next_id += 1;
        let id = self.next_id;
        let mut message = json!({"id": id, "method": method, "params": params});
        if let Some(session) = session {
            message["sessionId"] = json!(session);
        }
        self.send_only(&message)?;
        let deadline = Instant::now() + Duration::from_secs(30);
        loop {
            if let Some(value) = self.results.remove(&id) {
                if let Some(error) = value.get("error") {
                    return Err(format!("{method}: {error}"));
                }
                return Ok(value.get("result").cloned().unwrap_or(Value::Null));
            }
            self.pump()?;
            self.dismiss_dialogs();
            if Instant::now() >= deadline {
                return Err(format!("{method}: CDP response timed out"));
            }
        }
    }

    fn send_only(&mut self, message: &Value) -> Result<(), String> {
        let mut bytes =
            serde_json::to_vec(message).map_err(|error| format!("CDP encode: {error}"))?;
        bytes.push(0);
        self.to_chrome
            .write_all(&bytes)
            .map_err(|error| format!("CDP write: {error}"))
    }

    /// A headless service has no person to answer a JavaScript dialog. Dismiss
    /// it as soon as it opens so navigation cannot hang, and surface it to the
    /// agent through the per-tab console ring.
    fn dismiss_dialogs(&mut self) {
        let mut dismissed = Vec::new();
        let mut index = 0;
        while index < self.events.len() {
            let event = &self.events[index];
            if event.get("method").and_then(Value::as_str) == Some("Page.javascriptDialogOpening") {
                let session = event
                    .get("sessionId")
                    .and_then(Value::as_str)
                    .map(str::to_owned);
                let kind = event
                    .pointer("/params/type")
                    .and_then(Value::as_str)
                    .unwrap_or("dialog")
                    .to_owned();
                let message = event
                    .pointer("/params/message")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_owned();
                self.events.remove(index);
                if let Some(session) = session {
                    self.next_id += 1;
                    let _ = self.send_only(&json!({
                        "id": self.next_id,
                        "method": "Page.handleJavaScriptDialog",
                        "params": {"accept": false},
                        "sessionId": session,
                    }));
                    dismissed.push((session, kind, message));
                }
                continue;
            }
            index += 1;
        }
        for (session, kind, message) in dismissed {
            self.events.push(json!({
                "method": "Crab.dialogDismissed",
                "sessionId": session,
                "params": {"type": kind, "message": message},
            }));
        }
    }

    fn pump(&mut self) -> Result<(), String> {
        let mut chunk = [0u8; 64 * 1024];
        loop {
            match self.from_chrome.read(&mut chunk) {
                Ok(0) => return Err("Chromium closed the DevTools pipe".into()),
                Ok(count) => self.buffer.extend_from_slice(&chunk[..count]),
                Err(error) if error.kind() == ErrorKind::WouldBlock => break,
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                Err(error) => return Err(format!("CDP read: {error}")),
            }
        }
        while let Some(end) = self.buffer.iter().position(|byte| *byte == 0) {
            let message: Vec<u8> = self.buffer.drain(..=end).collect();
            let payload = &message[..message.len().saturating_sub(1)];
            if payload.is_empty() {
                continue;
            }
            let value: Value = match serde_json::from_slice(payload) {
                Ok(value) => value,
                Err(error) => return Err(format!("CDP decode: {error}")),
            };
            if let Some(id) = value.get("id").and_then(Value::as_u64) {
                self.results.insert(id, value);
            } else if self.events.len() < 2_000 {
                self.events.push(value);
            }
        }
        Ok(())
    }
}

impl Cdp {
    /// True while the Chromium child is still running.
    pub fn is_alive(&mut self) -> bool {
        matches!(self.child.try_wait(), Ok(None))
    }

    /// Read pending renderer events and dismiss any JavaScript dialog. Called
    /// before answering a tool so an idle page cannot stay blocked.
    pub fn poll_events(&mut self) -> Result<(), String> {
        self.pump()?;
        self.dismiss_dialogs();
        Ok(())
    }

    /// Drain renderer events collected since the last call. The provider turns
    /// console/log events into its bounded per-tab ring.
    pub fn take_events(&mut self) -> Vec<Value> {
        std::mem::take(&mut self.events)
    }
}

impl Drop for Cdp {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn pipe() -> Result<(RawFd, RawFd), String> {
    let mut fds = [0; 2];
    if unsafe { libc::pipe(fds.as_mut_ptr()) } != 0 {
        return Err(format!(
            "could not create a pipe: {}",
            std::io::Error::last_os_error()
        ));
    }
    Ok((fds[0], fds[1]))
}

fn close_fd(fd: RawFd) {
    unsafe {
        libc::close(fd);
    }
}

fn set_nonblocking(file: &File) -> Result<(), String> {
    use std::os::fd::AsRawFd;
    let fd = file.as_raw_fd();
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
        return Err(format!(
            "could not set the CDP pipe nonblocking: {}",
            std::io::Error::last_os_error()
        ));
    }
    Ok(())
}
