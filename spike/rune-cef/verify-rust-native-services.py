#!/usr/bin/env python3
"""Verify local evidence from the disposable Rust native-services journey."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import stat


SMALL_BODY = b"Disposable local download fixture. No real data.\n"
PATTERN = bytes(range(256))
EXPECTED = {
    "fixture-download.txt": SMALL_BODY,
    "café-日本.txt": SMALL_BODY,
    "fixture-unknown.bin": PATTERN * 256,
    "fixture-large.bin": PATTERN * 8192,
}
OPTIONAL_COMPLETED = {"fixture-cancel.bin": PATTERN * 32768}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", type=Path, required=True)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    require(not args.output.exists(), "Preserve existing verification receipts")
    build = json.loads(args.build.read_text())
    require(build["synthetic_media_devices"] is True, "Media acceptance must use simulated devices")
    require(build["agent_journey_preview"] is True, "Use the dedicated disposable profile")
    app = Path(build["app_path"])
    browser = app / "Contents/MacOS/CrabRustBrowser"
    require(sha(browser) == build["browser_sha256"], "Signed browser differs from its receipt")
    for helper in build["helpers"].values():
        require(sha(Path(helper["path"])) == helper["sha256"], "Signed helper differs from its receipt")

    def evidence(name):
        return args.evidence / f"{args.version}-{name}"

    def ax(name, expected=(), focus=None):
        path = evidence(name + ".ax.txt")
        text = path.read_text()
        for value in expected:
            require(value in text, f"Missing {value!r} in {path.name}")
        if focus:
            focused = [line for line in text.splitlines() if line.startswith("The focused UI element")]
            require(focused and focus in focused[-1], f"Wrong keyboard focus in {path.name}")
        return text

    ax("permission-quiet-draft", ("Review permission", "Needs response"), "rust-draft")
    ax("permission-review", ("Location permission", "Deny", "Dismiss"), "-deny")
    ax("permission-dismissed", ("denied (1)",), "rust-draft")
    ax("permission-denied-click", ("denied (1)", "Permission state: denied"))
    ax("simulated-camera-review", ("Simulated camera and microphone", "Allow", "Deny"), "-deny")
    ax("simulated-camera-allowed", ("Active tracks: audio 0, video 1",))
    ax("simulated-media-stopped", ("Active tracks: audio 0, video 0",))
    ax("permission-before-navigation", ("Review permission",))
    after_navigation = ax("permission-navigation-canceled")
    require("Review permission" not in after_navigation, "Navigation retained a stale permission request")
    ax("download-cancel-review", ("fixture-cancel.bin", "Keep downloading", "Stop download"), "rust-download-cancel-keep")
    ax("download-canceled", ("Download canceled", "partial file removed"))
    ax("download-interrupted", ("Download interrupted", "partial file removed"))
    ax("download-tab-close-review", ("fixture-cancel.bin", "Keep downloading", "Stop downloads and close"))
    ax("download-tab-kept", ("Downloading",))
    ax("download-tab-closed", ("Download canceled",))
    ax("download-quit-review", ("fixture-cancel.bin", "Keep downloading", "Stop downloads and close"))
    ax("download-quit-kept", ("Downloading",))

    raw = evidence("runtime-quit.log").read_text()
    require("shutdown complete" in raw, "CEF shutdown was not observed")
    require("RUST_BROWSER_QUIT_AUDIT initialized=0 owned_browsers=0" in raw, "CEF browser owners did not drain")
    deny_raw = evidence("runtime-deny-quit.log").read_text()
    require("shutdown complete" in deny_raw and
            "RUST_BROWSER_QUIT_AUDIT initialized=0 owned_browsers=0" in deny_raw,
            "Supplemental denial session did not drain")
    for kind, decision, log in (("Geolocation", "Dismiss", raw),
                                ("Geolocation", "Deny", deny_raw), ("Camera", "Allow", raw)):
        require(f"kind={kind} decision={decision}" in log, f"Missing real {kind}/{decision} callback")
    require("kind=Geolocation decision=Allow" not in raw + deny_raw, "Location acceptance must never grant real location")
    terminals = []
    pattern = re.compile(
        r"download terminal browser_id=(\d+) download_id=(\d+) phase=Some\((.*?)\) "
        r"received_bytes=(\d+) total_bytes=(.*?) cleanup_succeeded=(.*)"
    )
    for match in pattern.finditer(raw):
        browser_id, download_id, phase, received, total, cleanup = match.groups()
        terminals.append({"browser_id": int(browser_id), "download_id": int(download_id),
                          "phase": phase, "received_bytes": int(received),
                          "total_bytes": total, "cleanup_succeeded": cleanup})
    complete = [item for item in terminals if item["phase"] == "Complete"]
    canceled = [item for item in terminals if item["phase"] == "Canceled"]
    interrupted = [item for item in terminals if item["phase"].startswith("Interrupted")]
    require(len(complete) >= 4, "Missing completed transfers")
    require(len(canceled) >= 3, "Explicit cancel, tab-close and quit cancellation require terminal callbacks")
    require(interrupted, "Missing actual interrupted response callback")
    root = Path(build["disposable_support"]) / "downloads"
    require(stat.S_IMODE(root.stat().st_mode) == 0o700, "Download root must be private")
    session_record = json.loads(evidence("download-session.json").read_text())
    session = root / session_record["session_directory"]
    require(session.parent == root and session.name.startswith("session-") and
            session.is_dir() and not session.is_symlink(), "Invalid download evidence session")
    completed_by_key = {(item["browser_id"], item["download_id"]): item for item in complete}
    files = []
    found = set()
    for path in [session, *session.rglob("*")]:
        require(not path.is_symlink(), f"Unexpected symlink: {path}")
        if path.is_dir():
            require(stat.S_IMODE(path.stat().st_mode) == 0o700, f"Directory is not private: {path}")
            continue
        require(path.is_file() and path.name in EXPECTED | OPTIONAL_COMPLETED, f"Unexpected remaining file: {path}")
        expected = (EXPECTED | OPTIONAL_COMPLETED)[path.name]
        require(path.read_bytes() == expected, f"Wrong download bytes: {path}")
        key_match = re.fullmatch(r"browser-(\d+)-download-(\d+)", path.parent.name)
        require(key_match and path.parent.parent == session, f"Invalid transfer directory: {path}")
        key = tuple(map(int, key_match.groups()))
        terminal = completed_by_key.get(key)
        require(terminal and terminal["received_bytes"] == len(expected),
                f"Completed file lacks matching CEF terminal key/bytes: {path}")
        files.append({"path": str(path), "bytes": len(expected), "sha256": sha(path)})
        found.add(path.name)
    require(set(EXPECTED) <= found, "Missing completed fixture files")
    if set(OPTIONAL_COMPLETED) & found:
        require(any(item["received_bytes"] == len(OPTIONAL_COMPLETED["fixture-cancel.bin"])
                    for item in complete), "Preserved slow file lacks a completed CEF callback")
        ax("download-completed-during-review", ("Download complete",))
    for item in canceled + interrupted:
        require(item["cleanup_succeeded"] == "Some(true)", "Terminal transfer lacks confirmed cleanup")
        directory = f"browser-{item['browser_id']}-download-{item['download_id']}"
        require(not (session / directory).exists(), f"Incomplete directory remains: {directory}")

    cleanup = json.loads(evidence("cleanup.json").read_text())
    require(cleanup and all(cleanup.values()), "Endpoint credentials were not removed")
    require(json.loads(evidence("processes-after-quit.json").read_text()) == [], "Owned preview processes remain")
    require(json.loads(evidence("deny-processes-after-quit.json").read_text()) == [], "Supplemental preview processes remain")
    deny_cleanup = json.loads(evidence("deny-cleanup.json").read_text())
    require(deny_cleanup and all(deny_cleanup.values()), "Supplemental endpoint credentials remain")
    payload = {"result": "pass", "scope": "Disposable native permission/download UI and actual CEF lifecycle",
               "build_receipt": {"path": str(args.build), "sha256": sha(args.build)},
               "simulated_media_only": True, "real_location_granted": False,
               "download_terminals": terminals, "completed_files": files,
               "download_session": session_record,
               "other_download_sessions_excluded": sorted(p.name for p in root.iterdir() if p != session),
               "owned_processes_after_quit": [], "endpoint_cleanup": cleanup,
               "supplemental_direct_deny_session": {"endpoint_cleanup": deny_cleanup,
                   "owned_processes_after_quit": [], "keyboard_return_failed_in_initial_session": True},
               "limits": ["Internal single-profile preview, not product cutover",
                          "No real hardware or OS privacy grant exercised",
                          "Open/reveal, persistent download history and broader accessibility remain open"]}
    args.output.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
    print(args.output)


if __name__ == "__main__":
    main()
