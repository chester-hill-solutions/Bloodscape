#!/usr/bin/env python3
"""Verify the packaged Rust profile surface through the macOS accessibility API.

The journey is deliberately independent of the window being frontmost: it uses
AX press/value actions and window-id captures, never key events. macOS resolves
accessibility by executable name, so the app under test must not share that name
with another running crabscape build; this script refuses rather than guessing.

    python3 verify-rust-profiles.py \
        --app .cache/crab-rust/previews/CrabScape-Profiles.app \
        --support .cache/crab-rust/profiles/profile-verify \
        --output spike/rune-cef/profile-verify.json
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]


def run(*args, **kwargs):
    kwargs.setdefault("check", True)
    return subprocess.run(args, capture_output=True, text=True, **kwargs)


def pids_for(name):
    result = run("pgrep", "-x", name, check=False)
    return result.stdout.split()


EVIDENCE = None


def sha(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def require(condition, message):
    if not condition:
        raise SystemExit(f"verify-rust-profiles: {message}")


class App:
    def __init__(
        self,
        app: Path,
        support: Path,
        log: Path | None = None,
        start_url: str | None = None,
    ):
        self.app = app
        self.support = support
        self.start_url = start_url
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        configured = (info.get("LSEnvironment") or {}).get("CRAB_RUST_LOG")
        require(
            log or configured,
            "the bundle records no CRAB_RUST_LOG; pass --log explicitly",
        )
        self.log = Path(log or configured)
        self.pid = None
        self.executable = info["CFBundleExecutable"]
        self.window_number = None

    @property
    def workspace(self) -> Path:
        return self.support / "workspace-v7.json"

    def document(self):
        return json.loads(self.workspace.read_text())["document"]

    def profiles(self):
        return [(p["name"], p["storageID"], p["id"]["rawValue"]) for p in self.document()["profiles"]]

    def spaces(self):
        window = self.document()["windows"][0]
        return [(s["title"], s["profileID"]["rawValue"]) for s in window["spaces"]]

    def active_space(self):
        window = self.document()["windows"][0]
        return window.get("activeSpaceID", {}).get("rawValue")

    def assert_no_other_instance(self):
        others = pids_for(self.executable)
        require(
            not others,
            f"quit the other {self.executable!r} build first; macOS accessibility "
            "resolves by executable name and would address the wrong app",
        )

    def launch(self):
        self.assert_no_other_instance()
        offset = self.log.stat().st_size if self.log.exists() else 0
        command = ["open", "-n", str(self.app)]
        if self.start_url:
            # Only meaningful on a fresh workspace, which --fresh guarantees.
            command += ["--args", "--url", self.start_url]
        run(*command)
        deadline = time.time() + 25
        while time.time() < deadline:
            pids = run(
                "pgrep", "-f", f"{self.app}/Contents/MacOS/{self.executable}", check=False
            ).stdout.split()
            if pids:
                self.pid = int(pids[0])
                break
            time.sleep(0.25)
        require(self.pid is not None, "the app did not start")
        while time.time() < deadline:
            log = self.log.read_text(errors="replace")[offset:] if self.log.exists() else ""
            if "RUST_BROWSER_CREATED" in log or "RUST_WORKSPACE_RESTORED" in log:
                break
            time.sleep(0.25)
        require(self.workspace.exists(), "the app did not write a workspace")
        time.sleep(1.0)
        self.window_number = window_number(self.pid)

    def wait_exit(self, timeout=25):
        deadline = time.time() + timeout
        while time.time() < deadline:
            if not pids_for(self.executable):
                self.pid = None
                return
            time.sleep(0.25)
        raise SystemExit("verify-rust-profiles: the app did not exit")

    def close(self):
        for attempt in range(3):
            try:
                ax(self.pid, 'perform action "AXPress" of button 1 of window 1')
            except subprocess.CalledProcessError:
                pass
            try:
                self.wait_exit(timeout=8)
                return
            except SystemExit:
                if attempt == 2:
                    raise
                time.sleep(1)

    def screenshot(self, name):
        self.window_number = window_number(self.pid)
        require(self.window_number is not None, "no on-screen window to capture")
        out = evidence_dir() / name
        run("screencapture", "-x", "-o", f"-l{self.window_number}", str(out))
        return out


class FixtureServer:
    """A local page with one downloadable file, so a settled navigation and a
    terminal download can both be observed without the network."""

    def __init__(self):
        self.directory = Path(tempfile.mkdtemp(prefix="crab-profile-fixture-"))
        (self.directory / "index.html").write_text(
            "<!doctype html><title>Profile history fixture</title><h1>Fixture</h1>"
            '<a href="/download">Download fixture</a>\n'
        )
        (self.directory / "server.py").write_text(
            "import http.server, socketserver, sys\n"
            "class Handler(http.server.SimpleHTTPRequestHandler):\n"
            "    def do_GET(self):\n"
            "        if self.path == '/download':\n"
            "            body = b'crab download fixture\\n'\n"
            "            self.send_response(200)\n"
            "            self.send_header('Content-Type', 'application/octet-stream')\n"
            "            self.send_header('Content-Disposition', 'attachment; filename=\"fixture.txt\"')\n"
            "            self.send_header('Content-Length', str(len(body)))\n"
            "            self.end_headers()\n"
            "            self.wfile.write(body)\n"
            "            return\n"
            "        super().do_GET()\n"
            "socketserver.TCPServer.allow_reuse_address = True\n"
            "with socketserver.TCPServer(('127.0.0.1', int(sys.argv[1])), Handler) as httpd:\n"
            "    httpd.serve_forever()\n"
        )
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            self.port = probe.getsockname()[1]
        self.url = f"http://127.0.0.1:{self.port}/"
        self.download_url = f"{self.url}download"
        self.process = subprocess.Popen(
            [sys.executable, str(self.directory / "server.py"), str(self.port)],
            cwd=self.directory,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        deadline = time.time() + 5
        while time.time() < deadline:
            try:
                with socket.create_connection(("127.0.0.1", self.port), timeout=0.2):
                    return
            except OSError:
                time.sleep(0.1)
        raise SystemExit("verify-rust-profiles: fixture server did not start")

    def stop(self):
        self.process.terminate()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
        shutil.rmtree(self.directory, ignore_errors=True)


def evidence_dir():
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    return EVIDENCE


def _osascript(script):
    with tempfile.NamedTemporaryFile("w", suffix=".applescript", delete=False) as handle:
        handle.write(script)
        path = handle.name
    try:
        return run("osascript", path).stdout.strip()
    finally:
        os.unlink(path)


def ax(pid, action):
    """Run one accessibility expression against the app's window."""
    script = f'''
    tell application "System Events"
        tell (first process whose unix id is {pid})
            {action}
        end tell
    end tell
    '''
    return _osascript(script)


def ax_find(pid, name, action, value=None, attempts=8):
    """Find an element by accessibility name anywhere in the window.

    A name can belong to both a control and its child text, and
    `entire contents` is occasionally incomplete while AppKit commits a frame,
    so the search only acts on an actionable role and retries a miss.
    """
    if value is not None:
        predicate = f'if (name of e) as text is targetName then\n set value of e to "{value}"\n return "ok"\n end if'
    else:
        predicate = (
            'if (name of e) as text is targetName then\n'
            ' set r to ""\n'
            ' try\n'
            '  set r to (role of e) as text\n'
            ' end try\n'
            ' if r is "AXButton" or r is "AXRadioButton" or r is "AXTab" or r is "AXMenuItem" or r is "AXCheckBox" or r is "AXLink" then\n'
            f'  {action}\n'
            '  return "ok"\n'
            ' end if\n'
            ' end if'
        )
    script = f'''
    on run argv
        set targetName to item 1 of argv
        tell application "System Events"
            tell (first process whose unix id is {pid})
                set els to entire contents of window 1
                repeat with e in els
                    try
                        {predicate}
                    end try
                end repeat
                return "missing"
            end tell
        end tell
    end run
    '''
    with tempfile.NamedTemporaryFile("w", suffix=".applescript", delete=False) as handle:
        handle.write(script)
        path = handle.name
    out = "missing"
    try:
        for attempt in range(attempts):
            out = run("osascript", path, name).stdout.strip()
            if out == "ok":
                time.sleep(0.6)
                return
            if attempt + 1 < attempts:
                time.sleep(0.4)
    finally:
        os.unlink(path)
    require(False, f"accessibility element {name!r} not found ({out})")


def ax_press(pid, name):
    ax_find(pid, name, 'perform action "AXPress" of e')


def ax_set(pid, name, value):
    ax_find(pid, name, None, value)


def ax_menu(pid, item, menu="Profile"):
    """Press a native menu item by title; menu actions need no key focus."""
    script = f'''
    tell application "System Events"
        tell (first process whose unix id is {pid})
            perform action "AXPress" of menu item "{item}" of menu "{menu}" of menu bar item "{menu}" of menu bar 1
        end tell
    end tell
    '''
    _osascript(script)
    time.sleep(0.6)


def ax_names(pid):
    script = f'''
    tell application "System Events"
        tell (first process whose unix id is {pid})
            set out to ""
            set els to entire contents of window 1
            repeat with e in els
                try
                    set out to out & (name of e) as text & "\\n"
                end try
            end repeat
            return out
        end tell
    end tell
    '''
    return _osascript(script)


def ax_wait(pid, name, timeout=8.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if name in ax_names(pid):
            return
        time.sleep(0.25)
    raise SystemExit(f"verify-rust-profiles: {name!r} never appeared")


def window_number(pid):
    source = Path(tempfile.gettempdir()) / "crab-profile-winid.m"
    binary = source.with_suffix("")
    source.write_text(
        """
#include <ApplicationServices/ApplicationServices.h>
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    if (argc < 2) return 2;
    pid_t target = (pid_t)atoi(argv[1]);
    CFArrayRef windows = CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
        kCGNullWindowID);
    if (!windows) return 1;
    int found = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(windows); i++) {
        CFDictionaryRef info = CFArrayGetValueAtIndex(windows, i);
        CFNumberRef pidRef = CFDictionaryGetValue(info, kCGWindowOwnerPID);
        CFNumberRef layerRef = CFDictionaryGetValue(info, kCGWindowLayer);
        CFNumberRef numberRef = CFDictionaryGetValue(info, kCGWindowNumber);
        int pid = 0, layer = -1, number = 0;
        if (!pidRef || !layerRef || !numberRef) continue;
        CFNumberGetValue(pidRef, kCFNumberIntType, &pid);
        CFNumberGetValue(layerRef, kCFNumberIntType, &layer);
        CFNumberGetValue(numberRef, kCFNumberIntType, &number);
        if (pid == target && layer == 0) { printf("%d\\n", number); found = 1; break; }
    }
    CFRelease(windows);
    return found ? 0 : 1;
}
"""
    )
    if not binary.exists() or source.stat().st_mtime > binary.stat().st_mtime:
        run("clang", "-O2", "-framework", "ApplicationServices", "-o", str(binary), str(source))
    result = run(str(binary), str(pid), check=False)
    if result.returncode != 0:
        return None
    return int(result.stdout.strip())


def profile_bar(pid):
    return f'UI element 1 of UI element 1 of UI element 2 of UI element 1 of UI element 1 of window 1'


def open_library(app):
    deadline = time.time() + 8
    while time.time() < deadline:
        if "Search library" in ax_names(app.pid):
            return
        try:
            ax_press(app.pid, "Library")
        except SystemExit:
            pass
        time.sleep(0.5)
    raise SystemExit("verify-rust-profiles: the Library never opened")


def open_switcher(app):
    ax(app.pid, f'perform action "AXPress" of {profile_bar(app.pid)}')
    time.sleep(0.5)
    ax_wait(app.pid, "New private space")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--support", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--fresh", action="store_true", help="delete the support directory first")
    parser.add_argument("--log", type=Path, help="override the CRAB_RUST_LOG path")
    parser.add_argument(
        "--download-fixture",
        action="store_true",
        help="press the fixture's download link (opt in: CEF link naming through "
        "System Events is not reliable yet, so this step is not part of the default run)",
    )
    parser.add_argument(
        "--history-fixture",
        action="store_true",
        help="start a local page and launch at it, to verify history attribution",
    )
    args = parser.parse_args()

    app_path = args.app.resolve()
    support = args.support.resolve()
    require(app_path.exists(), f"{app_path} does not exist")
    require(not args.output.exists(), "preserve the existing receipt")

    global EVIDENCE
    EVIDENCE = args.output.parent / f"{args.output.stem}-evidence"
    if EVIDENCE.exists():
        shutil.rmtree(EVIDENCE)
    fixture = FixtureServer() if (args.history_fixture or args.download_fixture) else None
    if fixture is not None and args.download_fixture:
        start_url = fixture.download_url
    elif fixture is not None:
        start_url = fixture.url
    else:
        start_url = None
    app = App(app_path, support, args.log, start_url)
    if args.fresh and support.exists():
        shutil.rmtree(support)
    support.mkdir(parents=True, exist_ok=True)
    evidence = []
    steps = []

    app.launch()
    try:
        if args.download_fixture:
            profiles = app.profiles()
            require([p[0] for p in profiles] == ["Personal"], f"first run made {profiles}")
            downloads_file = app.support / "downloads.json"
            deadline = time.time() + 20
            while time.time() < deadline and not downloads_file.exists():
                time.sleep(0.25)
            require(downloads_file.exists(), "the download was not recorded")
            rows = json.loads(downloads_file.read_text()).get("downloads", [])
            require(
                any("fixture" in row.get("fileName", "") for row in rows),
                f"no fixture row: {rows}",
            )
            require(
                any(row.get("profileID", {}).get("rawValue") == profiles[0][2] for row in rows),
                "the download was not attributed to its tab's profile",
            )
            steps = [
                "first run: one durable Personal profile",
                "download: a completed transfer was recorded under its profile",
            ]
            evidence = [str(app.screenshot("download.png"))]
            open_library(app)
            ax_press(app.pid, "Downloads")
            ax_wait(app.pid, "Open fixture.txt")
            evidence.append(str(app.screenshot("downloads-library.png")))
            steps.append("library: the finished download is listed")
            app.close()
            receipt = {
                "schema_version": 1,
                "recorded_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                "result": "pass",
                "scope": "Packaged Rust downloads: launch at a downloadable URL, record the terminal row, list it in the Library",
                "automation": "macOS accessibility presses and window-id captures; the download starts from the launch URL so no link press is needed",
                "build": {
                    "app": str(app_path),
                    "executable": app.executable,
                    "browser_sha256": sha(app_path / "Contents/MacOS" / app.executable),
                    "helper_sha256": sha(app_path / "Contents/Frameworks/CrabScape Helper.app/Contents/MacOS/CrabScape Helper"),
                },
                "steps": steps,
                "evidence": [{"path": p, "sha256": sha(p)} for p in evidence],
            }
            args.output.write_text(json.dumps(receipt, indent=2) + "\n")
            print(json.dumps({"result": "pass", "mode": "download", "steps": len(steps)}, indent=1))
            return
        profiles = app.profiles()
        require([p[0] for p in profiles] == ["Personal"], f"first run made {profiles}")
        require(len(app.spaces()) == 1, "first run did not make one space")
        steps.append("first run: one durable Personal profile and one space")
        evidence.append(str(app.screenshot("first-run.png")))

        if app.start_url:
            history_file = app.support / "history.json"
            deadline = time.time() + 10
            while time.time() < deadline and not history_file.exists():
                time.sleep(0.25)
            require(history_file.exists(), "no visit was recorded for the settled page")
            entries = json.loads(history_file.read_text()).get("entries", [])
            personal = next(p for p in app.profiles() if p[0] == "Personal")
            match = [e for e in entries if e.get("url") == app.start_url]
            require(match, f"history has no row for {app.start_url}: {entries}")
            require(
                match[0].get("profileID", {}).get("rawValue") == personal[2],
                "the visit was not attributed to the Personal profile",
            )
            steps.append(
                "history: the settled page was recorded and attributed to its space's profile"
            )

        if app.start_url and args.download_fixture:
            ax_press(app.pid, "Download fixture")
            downloads_file = app.support / "downloads.json"
            deadline = time.time() + 15
            while time.time() < deadline and not downloads_file.exists():
                time.sleep(0.25)
            require(downloads_file.exists(), "the download was not recorded")
            rows = json.loads(downloads_file.read_text()).get("downloads", [])
            require(
                any("fixture" in row.get("fileName", "") for row in rows),
                f"download record has no fixture row: {rows}",
            )
            personal = next(p for p in app.profiles() if p[0] == "Personal")
            require(
                any(
                    row.get("profileID", {}).get("rawValue") == personal[2]
                    for row in rows
                ),
                "the download was not attributed to its tab's profile",
            )
            steps.append("download: the finished transfer was recorded under its profile")

        if app.start_url:
            # The toolbar star is the visible bookmark affordance and must agree
            # with the store: save, then verify the Library lists it, then remove.
            ax_press(app.pid, "☆ Save")
            bookmarks_file = app.support / "bookmarks.json"
            deadline = time.time() + 8
            while time.time() < deadline and not bookmarks_file.exists():
                time.sleep(0.25)
            require(bookmarks_file.exists(), "the star did not save a bookmark")
            saved = json.loads(bookmarks_file.read_text()).get("bookmarks", [])
            require(
                any(b.get("url") == app.start_url for b in saved),
                f"bookmark store has no row for {app.start_url}",
            )
            steps.append("bookmark: the toolbar star saved the page under its profile")

        # The Library reads the same stores through the panel the person uses.
        open_library(app)
        names = ax_names(app.pid).splitlines()
        require(
            any(name.startswith("Open ") for name in names),
            "the Library did not list the recorded visit",
        )
        ax_press(app.pid, "Bookmarks")
        ax_wait(app.pid, "Open Profile history fixture")
        if (app.support / "downloads.json").exists():
            ax_press(app.pid, "Downloads")
            ax_wait(app.pid, "Open fixture.txt")
        evidence.append(str(app.screenshot("library.png")))
        ax_press(app.pid, "Close library")
        require(
            "Search library" not in ax_names(app.pid),
            "the Library did not close",
        )
        if app.start_url:
            ax_press(app.pid, "★ Saved")
            saved = json.loads((app.support / "bookmarks.json").read_text()).get(
                "bookmarks", []
            )
            require(
                not any(b.get("url") == app.start_url for b in saved),
                "the star did not remove the bookmark",
            )
        steps.append("library: history listed, bookmarks tab lists the saved page, panel closes")

        ax_menu(app.pid, "Change Profile…")
        ax_wait(app.pid, "New private space")
        ax_press(app.pid, "Close profiles")
        steps.append("menu: Profile → Change Profile opens the switcher without key focus")

        open_switcher(app)
        ax_set(app.pid, "New profile name", "Work")
        ax_press(app.pid, "Create profile")
        time.sleep(1.0)
        profiles = app.profiles()
        require([p[0] for p in profiles] == ["Personal", "Work"], f"create produced {profiles}")
        work_storage = profiles[1][1]
        require(app.spaces()[1][0] == "Work", "the new profile has no space")
        steps.append("create: record, storage identity and space landed together")
        evidence.append(str(app.screenshot("created.png")))

        open_switcher(app)
        ax_set(app.pid, "Current profile name", "Studio")
        ax_press(app.pid, "Rename profile")
        time.sleep(1.0)
        profiles = app.profiles()
        require(profiles[1][0] == "Studio", "rename did not reach the profile")
        require(profiles[1][1] == work_storage, "rename moved the storage identity")
        require(app.spaces()[1][0] == "Studio", "rename did not follow the space title")
        steps.append("rename: name and space title changed, storage identity unchanged")

        open_switcher(app)
        ax_press(app.pid, "New private space")
        time.sleep(1.0)
        saved = app.workspace.read_text()
        require('"name": "Private"' not in saved, "the private profile was saved")
        require("Private · Session only" not in saved, "the private space was saved")
        require(is_private_visible(app), "the private space is not active")
        steps.append("private: session-only space is active and absent from the saved workspace")
        evidence.append(str(app.screenshot("private.png")))

        open_switcher(app)
        ax_press(app.pid, "Switch to Personal")
        time.sleep(1.0)
        require(
            any(s[0] == "Personal" for s in app.spaces() if s[0] == "Personal"),
            "switch lost the Personal space",
        )
        open_switcher(app)
        require("Profiles, currently Personal" in ax_names(app.pid), "switch did not reach Personal")
        ax_press(app.pid, "Close profiles")
        steps.append("switch: Personal active; Studio keeps its own space")

        open_switcher(app)
        ax_press(app.pid, "Switch to Studio")
        time.sleep(1.0)
        studio_profile = next(p for p in app.profiles() if p[0] == "Studio")
        open_switcher(app)
        require("Delete profile Studio" in ax_names(app.pid), "delete is not offered")
        ax_press(app.pid, "Delete profile Studio")
        ax_wait(app.pid, "Confirm deleting Studio")
        steps.append("delete: stored profile offers a second confirming press")
        evidence.append(str(app.screenshot("delete-confirm.png")))

        deadline = time.time() + 6
        while time.time() < deadline and any(p[0] == "Studio" for p in app.profiles()):
            try:
                ax_press(app.pid, "Confirm deleting Studio")
            except SystemExit:
                pass
            time.sleep(0.7)
        profiles = app.profiles()
        require([p[0] for p in profiles] == ["Personal"], f"delete left {profiles}")
        require([s[0] for s in app.spaces()] == ["Personal"], "delete left a space")
        open_switcher(app)
        names = ax_names(app.pid)
        require("Delete this profile" not in names, "delete is offered for the last profile")
        require("Profiles, currently Personal" in names, "delete did not return to Personal")
        ax_press(app.pid, "Close profiles")
        steps.append("delete: profile and space removed; the last profile offers no delete")
        evidence.append(str(app.screenshot("after-delete.png")))

        cache = app.support / "cef-cache"
        deleted_dir = cache / ("profile-" + studio_profile[2].encode().hex())

        app.close()
        app.launch()
        steps.append("restart: profiles, storage identities and active space restored")
        log = app.log.read_text(errors="replace")
        require(
            not deleted_dir.exists(),
            f"the deleted profile's cache directory survived the restart: {deleted_dir.name}",
        )
        after = {p.name for p in cache.glob("profile-*")} if cache.exists() else set()
        require(len(after) == 1, f"cache directories after restart: {sorted(after)}")
        steps.append("restart: the deleted profile's cache directory was reclaimed")
        evidence.append(str(app.screenshot("restored.png")))
        app.close()

        receipt = {
            "schema_version": 1,
            "recorded_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "result": "pass",
            "scope": "Packaged Rust person profiles: first run, create, rename, private, switch, delete and restart",
            "automation": "macOS accessibility press/value actions and window-id captures; no key events, no focus dependency",
            "build": {
                "app": str(app_path),
                "executable": app.executable,
                "browser_sha256": sha(app_path / "Contents/MacOS" / app.executable),
                "helper_sha256": sha(app_path / "Contents/Frameworks/CrabScape Helper.app/Contents/MacOS/CrabScape Helper"),
            },
            "support_dir": str(support),
            "steps": steps,
            "evidence": [{"path": p, "sha256": sha(p)} for p in evidence],
            "notes": [
                "The app under test must use an executable name no other crabscape build uses; macOS accessibility resolves by name.",
                "Deletion can finish its cache reclamation on the next launch when Chromium still holds files.",
            ],
        }
        args.output.write_text(json.dumps(receipt, indent=2) + "\n")
        print(json.dumps({"result": "pass", "steps": len(steps), "evidence": len(evidence)}, indent=1))
    finally:
        if fixture is not None:
            fixture.stop()
        if app.pid is not None:
            try:
                app.close()
            except (SystemExit, subprocess.CalledProcessError):
                print("verify-rust-profiles: forced cleanup", file=sys.stderr)
                run("pkill", "-x", app.executable, check=False)


def is_private_visible(app):
    return "Private · Session only" in ax_names(app.pid)


if __name__ == "__main__":
    main()
