#!/usr/bin/env python3
"""Capture every frozen state of the Blood native CrabScape workspace window at every fixed viewport.

The ruler for the Blood native UI hill-climb run:

    hillclimb/blood-ui-capture.sh <label>

This driver builds each state's disposable support directory from a fresh `crab init`, starts the
frozen fixture server on loopback, launches the app once per (state, viewport), sets the window frame
in points (content area + 32 pt title bar), verifies the window is frontmost/main, captures the content
area and validates the result before publishing anything. It refuses to overwrite an existing run.
"""

from __future__ import annotations

import argparse
import hashlib
import http.server
import json
import os
import plistlib  # noqa: F401  (kept for parity with packaged runs; harmless)
from pathlib import Path
import re
import shutil
import socket
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
STATES = ["empty", "idle", "loading", "error", "split", "long", "profiles"]
VIEWPORTS = [(960, 640), (1280, 800), (1600, 1000)]
PORT = 8751
ERROR_PORT = 8759
SLOW_SECONDS = 30
MIN_BYTES = 15_000
EXPECTED_DPR = 1.0
TITLE_BAR = 32
TAB_ROW_TITLE_MAX = 4

HARNESS_FILES = [
    "hillclimb/blood-ui-capture.sh",
    "hillclimb/blood_ui_capture.py",
    "hillclimb/blood-ui-rubric.md",
    "hillclimb/blood-ui-critic.md",
    "hillclimb/blood-ui-console-gate.sh",
    "hillclimb/blood-ui-snapshot.sh",
    "hillclimb/blood-ui-gate.sh",
    "hillclimb/fixture/index.html",
    "hillclimb/fixture/notes.html",
]


def run(*args, **kwargs):
    kwargs.setdefault("check", False)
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
        if self.path == "/slow" or self.path.startswith("/slow?"):
            time.sleep(SLOW_SECONDS)
            self.path = "/index.html"
        try:
            return super().do_GET()
        except (BrokenPipeError, ConnectionResetError):
            return None

    def log_message(self, *_args):
        pass


class FixtureServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self):
        super().__init__(("127.0.0.1", PORT), FixtureHandler)
        self.thread = threading.Thread(target=self.serve_forever, daemon=True)
        self.thread.start()

    def stop(self):
        self.shutdown()
        self.server_close()


# --------------------------------------------------------------------------------------
# small compiled helpers: CG window list + screen geometry
# --------------------------------------------------------------------------------------


HELPER_SOURCE = r"""
#include <ApplicationServices/ApplicationServices.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "--screen") == 0) {
        CGRect b = CGDisplayBounds(CGMainDisplayID());
        size_t pw = CGDisplayPixelsWide(CGMainDisplayID());
        size_t ph = CGDisplayPixelsHigh(CGMainDisplayID());
        printf("%.0f %.0f %.0f %.0f %zu %zu\n", b.origin.x, b.origin.y, b.size.width, b.size.height, pw, ph);
        return 0;
    }
    if (argc < 2) return 2;
    pid_t target = (pid_t)atoi(argv[1]);
    CFArrayRef windows = CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    if (!windows) return 1;
    for (CFIndex i = 0; i < CFArrayGetCount(windows); i++) {
        CFDictionaryRef info = CFArrayGetValueAtIndex(windows, i);
        int pid = 0, layer = 0, num = 0;
        CFNumberRef owner = CFDictionaryGetValue(info, kCGWindowOwnerPID);
        CFNumberGetValue(owner, kCFNumberIntType, &pid);
        if (pid != target) continue;
        CFNumberRef layerRef = CFDictionaryGetValue(info, kCGWindowLayer);
        CFNumberGetValue(layerRef, kCFNumberIntType, &layer);
        CFNumberRef numberRef = CFDictionaryGetValue(info, kCGWindowNumber);
        CFNumberGetValue(numberRef, kCFNumberIntType, &num);
        CFDictionaryRef bounds = CFDictionaryGetValue(info, kCGWindowBounds);
        CGRect rect; CGRectMakeWithDictionaryRepresentation(bounds, &rect);
        double alpha = 1.0;
        CFNumberRef alphaRef = CFDictionaryGetValue(info, kCGWindowAlpha);
        if (alphaRef) CFNumberGetValue(alphaRef, kCFNumberDoubleType, &alpha);
        printf("%d %d %.0f %.0f %.0f %.0f %.2f\n", num, layer, rect.origin.x, rect.origin.y,
               rect.size.width, rect.size.height, alpha);
    }
    CFRelease(windows);
    return 0;
}
"""


class Helpers:
    def __init__(self, work: Path):
        self.work = work
        self.binary = work / "cgwin-helper"
        source = work / "cgwin-helper.c"
        source.write_text(HELPER_SOURCE)
        res = run("cc", "-O2", "-framework", "ApplicationServices", "-o", str(self.binary), str(source))
        if res.returncode != 0:
            raise SystemExit(f"blood_ui_capture: could not compile window helper: {res.stderr}")
        self.screen = self._screen()

    def _screen(self):
        res = run(str(self.binary), "--screen", check=True)
        parts = res.stdout.split()
        x, y, w, h = map(float, parts[:4])
        pw, ph = map(int, parts[4:6])
        return {"x": x, "y": y, "w": w, "h": h, "pixelsWide": pw, "pixelsHigh": ph}

    def windows(self, pid: int):
        res = run(str(self.binary), str(pid))
        out = []
        for line in res.stdout.splitlines():
            parts = line.split()
            if len(parts) < 7:
                continue
            out.append(
                {
                    "number": int(parts[0]),
                    "layer": int(parts[1]),
                    "x": float(parts[2]),
                    "y": float(parts[3]),
                    "w": float(parts[4]),
                    "h": float(parts[5]),
                    "alpha": float(parts[6]),
                }
            )
        return out

    def main_window(self, pid: int, frame):
        x, y, w, h = frame
        for win in self.windows(pid):
            if win["layer"] != 0:
                continue
            if abs(win["w"] - w) <= 1 and abs(win["h"] - h) <= 1 and abs(win["x"] - x) <= 2 and abs(win["y"] - y) <= 2:
                return win
        return None


# --------------------------------------------------------------------------------------
# accessibility scripts
# --------------------------------------------------------------------------------------


AX_WINDOWS = r'''
on run argv
  set targetPID to (item 1 of argv) as integer
  tell application "System Events"
    try
      tell (first process whose unix id is targetPID)
        set out to ""
        repeat with w in windows
          try
            set n to (name of w) as text
            if n is not "" then set out to out & n & linefeed
          end try
        end repeat
        return out
      end tell
    on error
      return ""
    end try
  end tell
end run
'''

AX_SET_FRAME = r'''
on run argv
  set targetPID to (item 1 of argv) as integer
  set targetW to (item 2 of argv) as integer
  set targetH to (item 3 of argv) as integer
  set targetX to (item 4 of argv) as integer
  set targetY to (item 5 of argv) as integer
  tell application "System Events"
    tell (first process whose unix id is targetPID)
      set mainW to missing value
      repeat with w in windows
        try
          if ((name of w) as text) starts with "CrabScape" then
            set mainW to w
            exit repeat
          end if
        end try
      end repeat
      if mainW is missing value then return "missing"
      set size of mainW to {targetW, targetH}
      set position of mainW to {targetX, targetY}
      delay 0.15
      return ((size of mainW) as text) & "|" & ((position of mainW) as text)
    end tell
  end tell
end run
'''

AX_KEY_STATE = r'''
on run argv
  set targetPID to (item 1 of argv) as integer
  tell application "System Events"
    tell (first process whose unix id is targetPID)
      set f to (frontmost as text)
      set mainW to missing value
      repeat with w in windows
        try
          if ((name of w) as text) starts with "CrabScape" then
            set mainW to w
            exit repeat
          end if
        end try
      end repeat
      if mainW is missing value then return f & "|missing"
      set m to "unknown"
      try
        set m to ((value of attribute "AXMain" of mainW) as text)
      end try
      return f & "|" & m
    end tell
  end tell
end run
'''

AX_FRONTMOST = r'''
on run argv
  set targetPID to (item 1 of argv) as integer
  tell application "System Events"
    try
      tell (first process whose unix id is targetPID)
        set frontmost to true
        return "ok"
      end tell
    on error
      return "err"
    end try
  end tell
end run
'''

AX_OPEN_POPUP = r'''
on run argv
  set targetPID to (item 1 of argv) as integer
  tell application "System Events"
    tell (first process whose unix id is targetPID)
      set mainW to missing value
      repeat with w in windows
        try
          if ((name of w) as text) starts with "CrabScape" then
            set mainW to w
            exit repeat
          end if
        end try
      end repeat
      if mainW is missing value then return "missing-window"
      perform action "AXPress" of pop up button 1 of mainW
      delay 0.6
      set names to ""
      set els to entire contents of mainW
      repeat with e in els
        try
          if (role of e) as text is "AXMenuItem" then
            set names to names & ((name of e) as text) & "|"
          end if
        end try
      end repeat
      return names
    end tell
  end tell
end run
'''

AX_FRONTMOST_CHECK = r'''
on run argv
  set targetPID to (item 1 of argv) as integer
  tell application "System Events"
    try
      tell (first process whose unix id is targetPID)
        return (frontmost as text)
      end tell
    on error
      return "false"
    end try
  end tell
end run
'''

AX_NAVIGATE = r'''
on run argv
  set targetPID to (item 1 of argv) as integer
  set targetURL to (item 2 of argv) as text
  tell application "System Events"
    tell (first process whose unix id is targetPID)
      set mainW to missing value
      repeat with w in windows
        try
          if ((name of w) as text) starts with "CrabScape" then
            set mainW to w
            exit repeat
          end if
        end try
      end repeat
      if mainW is missing value then return "missing-window"
      set tf to text field 1 of mainW
      set value of tf to targetURL
      perform action "AXConfirm" of tf
      delay 0.3
      return (value of tf) as text
    end tell
  end tell
end run
'''


class AX:
    def __init__(self, work: Path):
        self.dir = work / "ax"
        self.dir.mkdir(parents=True, exist_ok=True)
        self.scripts = {}
        for name, text in {
            "windows": AX_WINDOWS,
            "set_frame": AX_SET_FRAME,
            "key_state": AX_KEY_STATE,
            "frontmost": AX_FRONTMOST,
            "open_popup": AX_OPEN_POPUP,
            "frontmost_check": AX_FRONTMOST_CHECK,
            "navigate": AX_NAVIGATE,
        }.items():
            path = self.dir / f"{name}.applescript"
            path.write_text(text)
            self.scripts[name] = path

    def run(self, name: str, *args, timeout=15):
        res = subprocess.run(
            ["osascript", str(self.scripts[name]), *[str(a) for a in args]],
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        return res.returncode, res.stdout.strip(), res.stderr.strip()


# --------------------------------------------------------------------------------------
# seeding workspaces
# --------------------------------------------------------------------------------------


def make_item(item_id: str, title: str, url: str):
    return {
        "id": {"rawValue": item_id},
        "content": {"kind": "tab", "value": {"url": url, "isAudible": False}},
        "customTitle": title,
        "isArchived": False,
    }


def make_pane(pane_id: str, item_id: str):
    return {"id": {"rawValue": pane_id}, "itemID": {"rawValue": item_id}, "widthMode": "contain"}


def make_space(space_id, title, profile_id, unpinned=(), pinned=(), top_apps=(), folders=(), content=(), active_pane=None, pane_layout=None):
    space = {
        "id": {"rawValue": space_id},
        "title": title,
        "profileID": {"rawValue": profile_id},
        "theme": {"identifier": "default"},
        "topApps": list(top_apps),
        "pinned": list(pinned),
        "unpinned": list(unpinned),
        "folders": list(folders),
        "content": list(content),
        "arrangement": "row",
    }
    if active_pane:
        space["activePaneID"] = {"rawValue": active_pane}
    if pane_layout:
        space["paneLayout"] = pane_layout
    return space


def single_tab_space(space_id, title, profile_id, item_id, page_title, url):
    return make_space(
        space_id,
        title,
        profile_id,
        unpinned=[make_item(item_id, page_title, url)],
        content=[make_pane("pn_main", item_id)],
        active_pane="pn_main",
    )


LONG_TITLES = [
    "Inbox — Work",
    "Booking — Cedar Shuttle",
    "Trip planning notes — timetable and return options",
    "Book the Cedar Shuttle — passenger details and accessibility request for October conference travel",
    "Cedar Shuttle timetable (PDF)",
    "Conference venue directions and shuttle pickup point",
    "Harbour Transit — operator contacts",
    "Expense report draft",
    "Travel policy — rail and shuttle",
    "Accessible seating request — follow-up notes",
    "Cedar fixture — archived trip",
    "Split-pane notes and browser workspace scratchpad for the October offsite",
    "Cedar Shuttle — passenger list",
    "North terminal step-free access",
    "Return leg — Thursday evening",
    "Luggage hold and printed pass",
    "Cedar Coaches booking confirmation",
    "Harbour Transit late departure",
    "Conference schedule overview",
    "Trip planning notes — final copy",
]


def build_document(state: str, template: dict):
    base = json.loads(json.dumps(template))
    index_url = f"http://127.0.0.1:{PORT}/index.html"
    notes_url = f"http://127.0.0.1:{PORT}/notes.html"
    slow_url = f"http://127.0.0.1:{PORT}/slow"
    error_url = f"http://127.0.0.1:{ERROR_PORT}/"
    doc = base["document"]
    profiles = doc["profiles"]

    if state == "empty":
        spaces = [make_space("sp_personal", "Personal", "pf_personal")]
        active = "sp_personal"
    elif state in ("idle", "loading", "error"):
        # loading and error start from the settled booking tab and are driven through the real
        # address bar after launch; preview_open is not used for these states.
        spaces = [single_tab_space("sp_personal", "Personal", "pf_personal", "si_idle", "Cedar Shuttle — Booking", index_url)]
        active = "sp_personal"
    elif state == "split":
        left = make_item("si_left", "Cedar Shuttle — Booking", index_url)
        right = make_item("si_right", "Trip Planning Notes", notes_url)
        layout = {
            "kind": "split",
            "id": "split_main",
            "arrangement": "row",
            "fraction": 0.5,
            "first": {"kind": "pane", "paneID": "pn_left"},
            "second": {"kind": "pane", "paneID": "pn_right"},
        }
        spaces = [
            make_space(
                "sp_personal",
                "Personal",
                "pf_personal",
                unpinned=[left, right],
                content=[make_pane("pn_left", "si_left"), make_pane("pn_right", "si_right")],
                active_pane="pn_right",
                pane_layout=layout,
            )
        ]
        active = "sp_personal"
    elif state == "long":
        items = []
        for i, title in enumerate(LONG_TITLES):
            item_id = f"si_long_{i + 1:02d}"
            url = notes_url if i % 3 == 1 else f"{index_url}?tab={i + 1}"
            items.append(make_item(item_id, title, url))
        pinned = items[:2]
        unpinned = items[2:]
        active_item = "si_long_11"
        spaces = [
            make_space(
                "sp_personal",
                "Personal",
                "pf_personal",
                pinned=pinned,
                unpinned=unpinned,
                content=[make_pane("pn_main", active_item)],
                active_pane="pn_main",
            )
        ]
        active = "sp_personal"
    elif state == "profiles":
        if not any(p["id"]["rawValue"] == "pf_work" for p in profiles):
            profiles.append(
                {
                    "id": {"rawValue": "pf_work"},
                    "storageID": "work",
                    "name": "Work",
                    "isIncognito": False,
                    "isAgentProfile": False,
                }
            )
        spaces = [
            single_tab_space("sp_research", "Research", "pf_personal", "si_research_notes", "Trip planning notes", notes_url),
            single_tab_space("sp_personal", "Personal", "pf_personal", "si_personal_home", "Book the Cedar Shuttle", index_url),
            single_tab_space("sp_work", "Client", "pf_work", "si_work_home", "Client Booking — Cedar Shuttle", index_url),
        ]
        active = "sp_research"
    else:
        raise SystemExit(f"unknown state {state}")

    window = {
        "id": {"rawValue": "ws_1"},
        "mode": "normal",
        "spaces": spaces,
        "activeSpaceID": {"rawValue": active},
    }
    doc["profiles"] = profiles
    doc["windows"] = [window]
    doc["archive"] = []
    doc["workItems"] = []
    return base


# --------------------------------------------------------------------------------------
# app lifecycle + capture
# --------------------------------------------------------------------------------------


def make_app_bundle(binary: Path, work: Path, log_path: Path):
    """Package the built binary as a minimal .app so LaunchServices activates it like a real app.

    The wrapper redirects stderr/stdout into the capture log; the real binary runs as
    Contents/MacOS/crab-hillclimb-bin so the run's process is unique and findable by path.
    """
    app = work / "CrabScapeHillclimb.app"
    if app.exists():
        shutil.rmtree(app)
    macos = app / "Contents" / "MacOS"
    macos.mkdir(parents=True)
    bin_copy = macos / "crab-hillclimb-bin"
    shutil.copy2(binary, bin_copy)
    wrapper = macos / "crab-hillclimb"
    wrapper.write_text(f'#!/bin/sh\nexec "{bin_copy}" "$@" >> "{log_path}" 2>&1\n')
    wrapper.chmod(0o755)
    (app / "Contents" / "Info.plist").write_text(
        """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>crab-hillclimb</string>
<key>CFBundleIdentifier</key><string>com.crabscape.hillclimb.capture</string>
<key>CFBundleName</key><string>CrabScape</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
"""
    )
    return app, bin_copy


class App:
    def __init__(self, app: Path, bin_path: Path, helper: Helpers, ax: AX):
        self.app = app
        self.bin_path = bin_path
        self.helper = helper
        self.ax = ax
        self.pid = None

    def assert_no_other_instance(self):
        res = run("pgrep", "-f", str(self.bin_path))
        if res.stdout.strip():
            raise SystemExit(
                f"blood_ui_capture: another {self.bin_path.name!r} process is running; quit it first"
            )

    def launch(self, support: Path):
        self.assert_no_other_instance()
        res = run("open", "-n", str(self.app), "--args", "--support", str(support), "ui")
        if res.returncode != 0:
            raise SystemExit(f"blood_ui_capture: open failed: {res.stderr.strip()}")
        deadline = time.time() + 25
        while time.time() < deadline:
            found = run("pgrep", "-f", str(self.bin_path)).stdout.split()
            if found:
                self.pid = int(found[0])
                break
            time.sleep(0.2)
        if not self.pid:
            raise SystemExit("blood_ui_capture: app did not start")
        while time.time() < deadline:
            code, out, _err = self.ax.run("windows", self.pid)
            if code == 0 and any(line.startswith("CrabScape") for line in out.splitlines()):
                return
            time.sleep(0.25)
        raise SystemExit("blood_ui_capture: app window never appeared")

    def set_viewport(self, w: int, h: int):
        frame_h = h + TITLE_BAR
        screen = self.helper.screen
        x = int((screen["w"] - w) // 2)
        y = int((screen["h"] - frame_h) // 2)
        expected = (x, y, w, frame_h)
        got = None
        for _attempt in range(4):
            code, out, err = self.ax.run("set_frame", self.pid, w, frame_h, x, y)
            if code != 0:
                time.sleep(0.3)
                continue
            nums = [int(v) for v in re.findall(r"-?\d+", out)]
            if len(nums) >= 4:
                got = (nums[0], nums[1], nums[2], nums[3])
            time.sleep(0.45)
            if self.helper.main_window(self.pid, expected):
                break
        win = self.helper.main_window(self.pid, expected)
        if not win:
            raise SystemExit(
                f"blood_ui_capture: window did not reach frame {expected} (accessibility reported {got})"
            )
        return win, expected

    def ensure_frontmost(self):
        for _attempt in range(12):
            self.ax.run("frontmost", self.pid)
            time.sleep(0.25)
            code, out, _err = self.ax.run("key_state", self.pid)
            if code == 0 and out.strip() == "true|true":
                return
        raise SystemExit(f"blood_ui_capture: window is not frontmost/main (last state {out!r})")

    def key_state(self):
        code, out, _err = self.ax.run("key_state", self.pid)
        if code != 0:
            return False, False
        parts = out.strip().split("|")
        if len(parts) != 2:
            return False, False
        return parts[0] == "true", parts[1] == "true"

    def open_profile_popup(self):
        last = "not attempted"
        for _attempt in range(5):
            code, out, err = self.ax.run("open_popup", self.pid)
            if code == 0:
                names = [n for n in out.split("|") if n]
                if len(names) >= 3:
                    code, out, err = self.ax.run("frontmost_check", self.pid)
                    return out.strip() == "true"
                last = f"expected at least 3 menu items, saw {names}"
            else:
                last = err.strip() or "popup script failed"
            time.sleep(0.5)
            self.ax.run("frontmost", self.pid)
            time.sleep(0.2)
        raise SystemExit(f"blood_ui_capture: profile popup failed after 5 attempts: {last}")

    def capture(self, path: Path, win, viewport, method: str):
        w, h = viewport
        if method == "window":
            res = run("screencapture", "-x", "-o", f"-l{win['number']}", str(path))
            if res.returncode != 0:
                raise SystemExit(f"blood_ui_capture: screencapture failed: {res.stderr}")
            from PIL import Image

            with Image.open(path) as image:
                if image.height != h + TITLE_BAR:
                    raise SystemExit(
                        f"blood_ui_capture: window capture height {image.height} != {h + TITLE_BAR}"
                    )
                image.crop((0, TITLE_BAR, image.width, image.height)).save(path)
        elif method == "window-overlay":
            # screencapture -l includes an attached NSMenu overlay and expands the canvas with the
            # menu's shadow; the main window stays bottom-right aligned. Cropping from the right and
            # bottom keeps the window-capture colour pipeline (screen region capture picks up
            # wallpaper window tinting and differs from every other state).
            res = run("screencapture", "-x", "-o", f"-l{win['number']}", str(path))
            if res.returncode != 0:
                raise SystemExit(f"blood_ui_capture: screencapture failed: {res.stderr}")
            from PIL import Image

            frame_h = h + TITLE_BAR
            with Image.open(path) as image:
                x0 = image.width - w
                y0 = image.height - frame_h
                if x0 < 0 or y0 < 0:
                    raise SystemExit(
                        f"blood_ui_capture: overlay capture {image.size} smaller than {(w, frame_h)}"
                    )
                image.crop((x0, y0 + TITLE_BAR, x0 + w, y0 + frame_h)).save(path)
        else:
            raise SystemExit(f"unknown capture method {method}")

    def quit(self):
        pid = self.pid
        self.pid = None
        if not pid:
            return
        run("kill", "-TERM", str(pid))
        deadline = time.time() + 5
        while time.time() < deadline:
            if not run("pgrep", "-f", str(self.bin_path)).stdout.strip():
                break
            time.sleep(0.2)
        else:
            run("kill", "-KILL", str(pid))
            limit = time.time() + 3
            while time.time() < limit and run("pgrep", "-f", str(self.bin_path)).stdout.strip():
                time.sleep(0.2)
        time.sleep(0.25)


# --------------------------------------------------------------------------------------
# main
# --------------------------------------------------------------------------------------


def seed_support(binary: Path, work: Path, state: str, template: dict):
    supports = work / "state-supports" / state
    if supports.exists():
        shutil.rmtree(supports)
    supports.mkdir(parents=True)
    res = run(str(binary), "--support", str(supports), "init")
    if res.returncode != 0:
        raise SystemExit(f"blood_ui_capture: crab init failed for {state}: {res.stderr}")
    doc = build_document(state, template)
    (supports / "workspace.json").write_text(json.dumps(doc))
    return supports


def prepare_template(binary: Path, work: Path):
    base = work / "base-support"
    if base.exists():
        shutil.rmtree(base)
    base.mkdir(parents=True)
    res = run(str(binary), "--support", str(base), "init")
    if res.returncode != 0:
        raise SystemExit(f"blood_ui_capture: base init failed: {res.stderr}")
    return json.loads((base / "workspace.json").read_text())


def settle_seconds(state: str) -> float:
    return {
        "empty": 0.7,
        "idle": 2.4,
        "loading": 2.4,
        "error": 2.4,
        "split": 2.6,
        "long": 4.5,
        "profiles": 2.4,
    }[state]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--label", required=True)
    args = parser.parse_args()

    binary = args.binary.resolve()
    work = args.work.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    work.mkdir(parents=True, exist_ok=True)

    helper = Helpers(work)
    ax = AX(work)
    log_path = out / "app.log"
    log_path.touch()
    app_bundle, app_bin = make_app_bundle(binary, work, log_path)
    app = App(app_bundle, app_bin, helper, ax)
    fixture = FixtureServer()
    failures: list[str] = []
    captures: list[dict] = []

    try:
        template = prepare_template(binary, work)
        state_supports = {state: seed_support(binary, work, state, template) for state in STATES}

        for state in STATES:
            for width, height in VIEWPORTS:
                viewport = f"{width}x{height}"
                name = f"{state}@{viewport}.png"
                path = out / name
                shot_support = work / "shots" / f"{state}-{viewport}"
                if shot_support.exists():
                    shutil.rmtree(shot_support)
                shot_support.parent.mkdir(parents=True, exist_ok=True)
                shutil.copytree(state_supports[state], shot_support)
                win = None
                frontmost = False
                main_window = False
                overlay = None
                navigated_to = None
                method = "window"
                try:
                    app.launch(shot_support)
                    win, expected = app.set_viewport(width, height)
                    time.sleep(settle_seconds(state))
                    app.ensure_frontmost()
                    frontmost, main_window = app.key_state()
                    if state in ("loading", "error"):
                        target = (
                            f"http://127.0.0.1:{PORT}/slow"
                            if state == "loading"
                            else f"http://127.0.0.1:{ERROR_PORT}/"
                        )
                        code, out_addr, err = ax.run("navigate", app.pid, target)
                        if code != 0 or out_addr.strip() != target:
                            raise SystemExit(
                                f"blood_ui_capture: address navigation failed ({out_addr!r}, {err!r})"
                            )
                        navigated_to = target
                        time.sleep(1.0 if state == "loading" else 2.0)
                        frontmost, main_window = app.key_state()
                        if not frontmost or not main_window:
                            app.ensure_frontmost()
                            frontmost, main_window = app.key_state()
                    if state == "profiles":
                        method = "window-overlay"
                        overlay = "profile/space popup menu"
                        frontmost = app.open_profile_popup()
                        main_window, _ = app.key_state()
                        time.sleep(0.35)
                    time.sleep(0.2)
                    if state == "profiles":
                        # The popup menu is a separate window; assert the process is still active.
                        code, out_front, _err = ax.run("frontmost_check", app.pid)
                        if out_front.strip() != "true":
                            raise SystemExit("blood_ui_capture: app lost activation while popup was open")
                    app.capture(path, win, (width, height), method)
                    size = path.stat().st_size
                    pixels = png_size(path)
                    dpr = pixels[0] / width
                    if size < MIN_BYTES:
                        failures.append(f"{name}: {size} bytes (blank-shot check)")
                    if abs(dpr - EXPECTED_DPR) > 0.01:
                        failures.append(f"{name}: DPR {dpr:.2f}, expected {EXPECTED_DPR}")
                    if pixels != (width, height):
                        failures.append(f"{name}: pixel size {pixels} != {(width, height)}")
                    if not frontmost:
                        failures.append(f"{name}: process was not frontmost at capture")
                    if not main_window and state != "profiles":
                        failures.append(f"{name}: main window was not AXMain at capture")
                    captures.append(
                        {
                            "state": state,
                            "viewport": viewport,
                            "file": name,
                            "pointSize": [width, height],
                            "pixelSize": list(pixels),
                            "dpr": round(dpr, 3),
                            "bytes": size,
                            "windowID": win["number"],
                            "captureMethod": method,
                            "frame": [int(win["x"]), int(win["y"]), int(win["w"]), int(win["h"])],
                            "frontmost": bool(frontmost),
                            "mainWindow": bool(main_window),
                            "overlay": overlay,
                            "navigatedTo": navigated_to,
                            "sha256": sha(path),
                        }
                    )
                except SystemExit as exc:
                    failures.append(f"{name}: {exc}")
                    if path.exists():
                        path.unlink()
                except Exception as exc:  # keep the run going to gather failures
                    failures.append(f"{name}: {type(exc).__name__}: {exc}")
                    if path.exists():
                        path.unlink()
                finally:
                    app.quit()

        # distinctness check: no two states may render identically at a viewport
        for width, height in VIEWPORTS:
            viewport = f"{width}x{height}"
            by_hash = {}
            for c in captures:
                if c["viewport"] == viewport:
                    by_hash.setdefault(c["sha256"], []).append(c["state"])
            for group in by_hash.values():
                if len(group) > 1:
                    failures.append(f"{viewport}: states render identically: {', '.join(group)}")

        manifest = {
            "label": args.label,
            "states": STATES,
            "viewports": [f"{w}x{h}" for w, h in VIEWPORTS],
            "captures": captures,
            "failures": failures,
            "expected": len(STATES) * len(VIEWPORTS),
            "titleBarCrop": TITLE_BAR,
            "display": f"{int(helper.screen['w'])}x{int(helper.screen['h'])}@{helper.screen['pixelsWide'] // int(helper.screen['w'])}x",
            "fixturePort": PORT,
            "fixtureSlowSeconds": SLOW_SECONDS,
            "errorPort": ERROR_PORT,
        }
        (out / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True))

        artifacts = {n: sha(out / n) for n in sorted(os.listdir(out)) if n.endswith(".png")}
        harness = {}
        for rel in HARNESS_FILES:
            p = ROOT / rel
            if p.exists():
                harness[rel] = sha(p)
        def git(*a):
            return run("git", *a, cwd=str(ROOT)).stdout.strip()
        run_json = {
            "label": args.label,
            "capturedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "commit": git("rev-parse", "HEAD"),
            "worktreeDirty": bool(git("status", "--porcelain")),
            "dirtyPaths": [line[3:] for line in git("status", "--porcelain").splitlines()][:60],
            "viewports": manifest["viewports"],
            "states": STATES,
            "display": manifest["display"],
            "titleBarCrop": TITLE_BAR,
            "binary": {"path": str(binary), "sha256": sha(binary)},
            "harness": harness,
            "artifacts": artifacts,
        }
        (out / "run.json").write_text(json.dumps(run_json, indent=2, sort_keys=True))

        print(json.dumps({"captures": len(captures), "failures": failures}, indent=2))
        if failures:
            return 1
        return 0
    finally:
        app.quit()
        fixture.stop()


if __name__ == "__main__":
    sys.exit(main())
