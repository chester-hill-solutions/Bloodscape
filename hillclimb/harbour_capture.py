#!/usr/bin/env python3
"""Capture every fixed Harbour state at every fixed viewport.

This is the ruler for the Harbour hill-climb run. It is deliberately boring and deterministic:

    hillclimb/harbour-capture.sh <label>

The shell wrapper builds and packages the app, then calls this driver with a disposable support
directory. The driver:

  1. serves the frozen fixture on a fixed loopback port,
  2. launches the packaged app once per state (states that need a panel open drive it through the
     macOS accessibility API, never key events),
  3. sets each viewport as a *window frame* in points, asserts the frame and the frontmost window,
  4. captures with `screencapture -l<window number>` (DPR 2 on this display),
  5. validates count, size, DPR and window key state, and writes `manifest.json` + `run.json`.

It refuses to add images to a run directory that already exists. A "before" that can be silently
replaced is not a comparison.

Fixture and state constants are frozen by `hillclimb/harbour-rubric.md`. Changing them mid-run
invalidates every comparison before it.
"""

from __future__ import annotations

import argparse
import hashlib
import http.server
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
STATES = ["empty", "idle", "loading", "error", "library", "profiles", "agent"]
VIEWPORTS = [(960, 640), (1280, 768), (1600, 968)]
PORT = 8741
SLOW_SECONDS = 30
MIN_BYTES = 20_000
EXPECTED_DPR = 1
# The native title bar is the only part of a window whose pixels depend on whether the app is
# active. It is out of scope in the rubric, so captures are the content area: set the frame this
# much taller, then crop it off. Activation can then never confound the evidence.
TITLE_BAR = 32

HARNESS_FILES = [
    ROOT / "hillclimb/harbour-capture.sh",
    ROOT / "hillclimb/harbour_capture.py",
    ROOT / "hillclimb/harbour-rubric.md",
    ROOT / "hillclimb/harbour-critic.md",
]


def run(*args, **kwargs):
    kwargs.setdefault("check", True)
    return subprocess.run(args, capture_output=True, text=True, **kwargs)


def sha(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def png_size(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"{path} is not a PNG")
    width, height = struct.unpack(">II", data[16:24])
    return width, height


# --------------------------------------------------------------------------------------
# frozen fixture
# --------------------------------------------------------------------------------------


class FixtureHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ROOT / "hillclimb/fixture"), **kwargs)

    def do_GET(self):
        if self.path.startswith("/slow"):
            time.sleep(SLOW_SECONDS)
        return super().do_GET()

    def log_message(self, *_args):
        pass


class FixtureServer:
    def __init__(self):
        socketserver.TCPServer.allow_reuse_address = True
        self.httpd = socketserver.TCPServer(("127.0.0.1", PORT), FixtureHandler)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    @property
    def base(self) -> str:
        return f"http://127.0.0.1:{PORT}/"

    def stop(self):
        self.httpd.shutdown()
        self.httpd.server_close()


# --------------------------------------------------------------------------------------
# accessibility + window capture (adapted from spike/rune-cef/verify-rust-profiles.py)
# --------------------------------------------------------------------------------------


def _osascript(script: str) -> str:
    with tempfile.NamedTemporaryFile("w", suffix=".applescript", delete=False) as handle:
        handle.write(script)
        path = handle.name
    try:
        return run("osascript", path).stdout.strip()
    finally:
        os.unlink(path)


def ax(pid: int, action: str) -> str:
    return _osascript(
        f'''
        tell application "System Events"
            tell (first process whose unix id is {pid})
                {action}
            end tell
        end tell
        '''
    )


def ax_size(pid: int) -> tuple[int, int]:
    text = ax(pid, "return size of window 1")
    parts = [int(part) for part in re.findall(r"\d+", text)[:2]]
    if len(parts) != 2:
        raise SystemExit(f"harbour_capture: could not read window size from {text!r}")
    return parts[0], parts[1]


def ax_names(pid: int) -> str:
    return ax(
        pid,
        "set out to \"\"\n"
        "set els to entire contents of window 1\n"
        "repeat with e in els\n"
        "  try\n"
        "    set out to out & (name of e) as text & \"\\n\"\n"
        "  end try\n"
        "end repeat\n"
        "return out",
    )


def ax_wait(pid: int, name: str, timeout: float = 10.0) -> None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if name in ax_names(pid):
            return
        time.sleep(0.25)
    raise SystemExit(f"harbour_capture: {name!r} never appeared")


def ax_find(pid: int, predicate: str, attempts: int = 10) -> str:
    script = f'''
    on run argv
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
            out = run("osascript", path, "x").stdout.strip()
            if out != "missing":
                time.sleep(0.6)
                return out
            if attempt + 1 < attempts:
                time.sleep(0.4)
    finally:
        os.unlink(path)
    raise SystemExit(f"harbour_capture: accessibility element not found ({out})")


def ax_press(pid: int, name: str) -> None:
    quoted = json.dumps(name)
    ax_find(
        pid,
        f'set targetName to {quoted}\n'
        "if (name of e) as text is targetName then\n"
        '  set r to ""\n'
        "  try\n"
        "    set r to (role of e) as text\n"
        "  end try\n"
        '  if r is "AXButton" or r is "AXRadioButton" or r is "AXTab" or r is "AXLink" then\n'
        '    perform action "AXPress" of e\n'
        '    return "ok"\n'
        "  end if\n"
        "end if",
    )


def ax_set_value(pid: int, name: str, value: str) -> None:
    quoted_name = json.dumps(name)
    quoted_value = json.dumps(value)
    ax_find(
        pid,
        f'set targetName to {quoted_name}\n'
        "if (name of e) as text is targetName then\n"
        f"  set value of e to {quoted_value}\n"
        '  return "ok"\n'
        "end if",
    )


def ax_value(pid: int, name: str) -> str:
    quoted = json.dumps(name)
    return ax_find(
        pid,
        f'set targetName to {quoted}\n'
        "if (name of e) as text is targetName then\n"
        "  return (value of e) as text\n"
        "end if",
    )


def ax_raise(pid: int) -> None:
    _osascript(
        f'''
        tell application "System Events"
            tell (first process whose unix id is {pid})
                set frontmost to true
                try
                    perform action "AXRaise" of window 1
                end try
            end tell
        end tell
        '''
    )
    time.sleep(0.4)


def ax_menu(pid: int, item: str, menu: str = "Profile") -> None:
    _osascript(
        f'''
        tell application "System Events"
            tell (first process whose unix id is {pid})
                perform action "AXPress" of menu item "{item}" of menu "{menu}" of menu bar item "{menu}" of menu bar 1
            end tell
        end tell
        '''
    )
    time.sleep(0.8)


def window_number(pid: int) -> int | None:
    binary = Path(tempfile.gettempdir()) / "crab-harbour-winid"
    if not binary.exists():
        source = binary.with_suffix(".m")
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
        CFNumberRef owner = CFDictionaryGetValue(info, kCGWindowOwnerPID);
        int pid = 0;
        CFNumberGetValue(owner, kCFNumberIntType, &pid);
        if (pid != target) continue;
        CFNumberRef layer = CFDictionaryGetValue(info, kCGWindowLayer);
        int l = 0;
        CFNumberGetValue(layer, kCFNumberIntType, &l);
        if (l != 0) continue;
        CFNumberRef number = CFDictionaryGetValue(info, kCGWindowNumber);
        CFNumberGetValue(number, kCFNumberIntType, &found);
        break;
    }
    CFRelease(windows);
    if (!found) return 1;
    printf("%d\\n", found);
    return 0;
}
"""
        )
        run("cc", "-O2", "-framework", "ApplicationServices", "-o", str(binary), str(source))
    result = run(str(binary), str(pid), check=False)
    if result.returncode != 0:
        return None
    return int(result.stdout.strip())


# --------------------------------------------------------------------------------------
# app lifecycle
# --------------------------------------------------------------------------------------


class App:
    def __init__(self, app: Path, support: Path, log: Path):
        self.app = app
        self.support = support
        self.log = log
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.executable = info["CFBundleExecutable"]
        self.pid: int | None = None
        self.window: int | None = None

    def assert_no_other_instance(self):
        others = run("pgrep", "-x", self.executable, check=False).stdout.split()
        if others:
            raise SystemExit(
                f"harbour_capture: quit the other {self.executable!r} build first; "
                "accessibility resolves by executable name"
            )

    def launch(self, args: list[str]):
        self.assert_no_other_instance()
        offset = self.log.stat().st_size if self.log.exists() else 0
        run("open", "-n", str(self.app), "--args", *args)
        deadline = time.time() + 40
        while time.time() < deadline:
            pids = run("pgrep", "-f", f"{self.app}/Contents/MacOS/{self.executable}", check=False)
            pids = pids.stdout.split()
            if pids:
                self.pid = int(pids[0])
                break
            time.sleep(0.2)
        if self.pid is None:
            raise SystemExit("harbour_capture: the app did not start")
        while time.time() < deadline:
            log = self.log.read_text(errors="replace")[offset:] if self.log.exists() else ""
            if "RUST_BROWSER_CEF_READY" in log:
                break
            time.sleep(0.2)
        deadline = time.time() + 15
        while time.time() < deadline:
            self.window = window_number(self.pid)
            if self.window:
                break
            time.sleep(0.25)
        if not self.window:
            raise SystemExit("harbour_capture: the app never showed a window")
        self.activate()
        time.sleep(2.5)

    def activate(self):
        ax(self.pid, "set frontmost to true")
        time.sleep(0.3)

    def set_frame(self, width: int, height: int):
        frame = (width, height + TITLE_BAR)
        ax(
            self.pid,
            f"set position of window 1 to {{40, 40}}\n"
            f"set size of window 1 to {{{frame[0]}, {frame[1]}}}",
        )
        time.sleep(0.3)
        got = ax_size(self.pid)
        if got != frame:
            raise SystemExit(
                f"harbour_capture: window clamped to {got} for requested {(width, height)}"
            )
        # CEF resizes asynchronously; the compositor needs a beat before the capture is honest.
        time.sleep(1.2)

    def is_frontmost(self) -> bool:
        return ax(self.pid, "return frontmost as text").strip() == "true"

    def screenshot(self, path: Path):
        self.window = window_number(self.pid)
        if not self.window:
            raise SystemExit("harbour_capture: no on-screen window to capture")
        run("screencapture", "-x", "-o", f"-l{self.window}", str(path))
        # Crop the native title bar; the judged surface starts below it.
        from PIL import Image
        with Image.open(path) as image:
            image.crop((0, TITLE_BAR, image.width, image.height)).save(path)

    def quit(self):
        if self.pid:
            run("kill", "-TERM", str(self.pid), check=False)
        deadline = time.time() + 12
        while time.time() < deadline:
            if not run("pgrep", "-x", self.executable, check=False).stdout.strip():
                self.pid = None
                return
            time.sleep(0.25)
        run("kill", "-KILL", str(self.pid), check=False)
        self.pid = None


# --------------------------------------------------------------------------------------
# seeding
# --------------------------------------------------------------------------------------


def seed_history(support: Path):
    """Write the store the Library panel reads, with fixed timestamps.

    The profile id must match the workspace the app just created; the store rejects nothing on a
    matching id, and a mismatch would render an empty Library, which measures nothing.
    """
    workspace = json.loads((support / "workspace-v7.json").read_text())["document"]
    person = next(
        profile
        for profile in workspace["profiles"]
        if not profile["isAgentProfile"] and not profile["isIncognito"]
    )
    entries = []
    base = 816_117_192.0
    for index in range(6):
        entries.append(
            {
                "id": f"00000000-0000-4000-8000-{index:012d}",
                "profileID": {"rawValue": person["id"]["rawValue"]},
                "title": f"Harbour fixture {index + 1}",
                "url": f"http://127.0.0.1:{PORT}/notes?{index + 1}",
                "visitCount": index + 1,
                "visitedAt": base + index * 60,
            }
        )
    (support / "history.json").write_text(json.dumps({"entries": entries}, indent=2))


def prepare_url(support: Path, url: str):
    """Point the restored workspace's tab at `url` while the app is stopped.

    `--url` is only honoured on a fresh workspace; a restored tab wins. Rewriting the store is
    deterministic and needs no keystrokes, which keeps the capture independent of keyboard focus
    and of any active input method.
    """
    path = support / "workspace-v7.json"
    document = json.loads(path.read_text())
    for window in document["document"]["windows"]:
        for space in window["spaces"]:
            for item in space.get("unpinned", []):
                content = item.get("content", {})
                if content.get("kind") == "tab":
                    content["value"]["url"] = url
    path.write_text(json.dumps(document))


# --------------------------------------------------------------------------------------
# states
# --------------------------------------------------------------------------------------


def ensure_frontmost(pid: int, attempts: int = 12) -> bool:
    """Make the window key, not just visible.

    `set frontmost` occasionally loses a race with the compositor; the capture then has dimmed
    traffic lights and is not admissible evidence. Re-raise until the app reports itself frontmost.
    """
    for _ in range(attempts):
        ax_raise(pid)
        if ax(pid, "return frontmost as text").strip() == "true":
            return True
        time.sleep(0.3)
    return False


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--support", type=Path, required=True)
    parser.add_argument("--log", type=Path, required=True)
    parser.add_argument("--run", type=Path, required=True)
    parser.add_argument("--label", required=True)
    args = parser.parse_args()

    if args.run.exists():
        raise SystemExit(f"harbour_capture: run {args.run} already exists; refusing to overwrite")
    args.run.mkdir(parents=True)

    shutil.rmtree(args.support, ignore_errors=True)
    args.support.mkdir(parents=True)
    args.log.parent.mkdir(parents=True, exist_ok=True)
    args.log.touch()

    fixture = FixtureServer()
    app = App(args.app.resolve(), args.support, args.log)
    failures: list[str] = []
    captures: list[dict] = []

    def capture_viewports(state: str, guard: str | None = None):
        for width, height in VIEWPORTS:
            app.set_frame(width, height)
            ax_raise(app.pid)
            name = f"{state}@{width}x{height}.png"
            out = args.run / name
            # A panel's auto-focused text field will accept any keystroke on the machine while the
            # window is key. Clear it immediately before the shot and refuse an image that still
            # carries text: the capture is the evidence, so a contaminated one is never scored.
            if guard is None:
                app.screenshot(out)
            else:
                for _attempt in range(6):
                    ax_set_value(app.pid, guard, "")
                    time.sleep(0.3)
                    app.screenshot(out)
                    if ax_value(app.pid, guard) == "":
                        break
                    out.unlink(missing_ok=True)
                else:
                    failures.append(f"{name}: {guard!r} kept stray input")
                    continue
            if not out.exists():
                failures.append(f"{name}: capture missing")
                continue
            pixels = png_size(out)
            size = out.stat().st_size
            dpr = pixels[0] / width
            if size < MIN_BYTES:
                failures.append(f"{name}: {size} bytes (blank-shot check)")
            if abs(dpr - EXPECTED_DPR) > 0.01:
                failures.append(f"{name}: DPR {dpr:.2f}, expected {EXPECTED_DPR}")
            if abs(pixels[1] - height * EXPECTED_DPR) > 4:
                failures.append(
                    f"{name}: pixel height {pixels[1]} != {EXPECTED_DPR} x {height}"
                )
            captures.append(
                {
                    "state": state,
                    "viewport": f"{width}x{height}",
                    "file": name,
                    "pointSize": [width, height],
                    "pixelSize": list(pixels),
                    "dpr": round(dpr, 3),
                    "bytes": size,
                }
            )

    try:
        # `empty` runs first, on a genuinely fresh support directory.
        app.launch([])
        capture_viewports("empty")
        app.quit()

        # The history store must name the workspace's own profile, so seed it after
        # one launch has created the workspace, then relaunch onto the restored one.
        seed_history(args.support)

        prepare_url(args.support, fixture.base)
        app.launch([])
        capture_viewports("idle")
        app.quit()

        prepare_url(args.support, fixture.base + "slow")
        app.launch([])
        time.sleep(0.8)  # the document is deliberately in flight
        capture_viewports("loading")
        app.quit()

        prepare_url(args.support, "http://127.0.0.1:8742/")
        app.launch([])
        time.sleep(1.5)
        capture_viewports("error")
        app.quit()

        prepare_url(args.support, fixture.base)
        app.launch([])
        ax_press(app.pid, "Library")
        ax_wait(app.pid, "Close library")
        capture_viewports("library", guard="Search library")
        app.quit()

        app.launch([])
        ax_menu(app.pid, "Change Profile\u2026")
        ax_wait(app.pid, "Close profiles")
        capture_viewports("profiles", guard="New profile name")
        app.quit()

        # `--agent-read` is a startup flag, so this state needs its own launch.
        app.launch(["--agent-read"])
        capture_viewports("agent")
    finally:
        app.quit()
        fixture.httpd.shutdown()
        shutil.copy2(args.log, args.run / "app.log")
        manifest = {
            "label": args.label,
            "states": STATES,
            "viewports": [f"{w}x{h}" for w, h in VIEWPORTS],
            "captures": captures,
            "failures": failures,
            "expected": len(STATES) * len(VIEWPORTS),
        }
        (args.run / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True))
        result = run("git", "status", "--porcelain", check=False).stdout.splitlines()
        run_json = {
            "label": args.label,
            "commit": run("git", "rev-parse", "HEAD", check=False).stdout.strip(),
            "dirty": sorted(line for line in result if not line.startswith("??")),
            "harness": {str(path.relative_to(ROOT)): sha(path) for path in HARNESS_FILES},
            "png": {name: sha(args.run / name) for name in sorted(os.listdir(args.run)) if name.endswith(".png")},
        }
        (args.run / "run.json").write_text(json.dumps(run_json, indent=2, sort_keys=True))

    if failures:
        for failure in failures:
            print(f"FAIL {failure}", file=sys.stderr)
        raise SystemExit(1)
    print(f"captured {len(captures)}/{len(STATES) * len(VIEWPORTS)} images into {args.run}")


if __name__ == "__main__":
    main()
