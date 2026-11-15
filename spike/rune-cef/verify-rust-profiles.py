#!/usr/bin/env python3
"""Verify V23 disposable-profile persistence evidence without reading cookie rows."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess


PROFILE_IDS = {
    "a": "pf_rust_profile_a",
    "b": "pf_rust_profile_b",
}
MARKERS = {"a": "A-red", "b": "B-blue"}
COOKIE_NAME = "Cookies"


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_json(path):
    return json.loads(path.read_text())


def all_true(value):
    if isinstance(value, bool):
        return value
    if isinstance(value, dict) and value:
        return all(all_true(item) for item in value.values())
    if isinstance(value, list) and value:
        return all(all_true(item) for item in value)
    return False


def profile_component(profile_id):
    return "profile-" + profile_id.encode("utf-8").hex()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", type=Path, required=True)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    require(not args.output.exists(), "Preserve existing verification receipts")
    build = read_json(args.build)

    app = Path(build["app_path"])
    browser = app / "Contents/MacOS/CrabRustBrowser"
    require(browser.is_file() and sha(browser) == build["browser_sha256"],
            "Packaged browser differs from its build receipt")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True,
                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    helper_hashes = {}
    for name, helper in build["helpers"].items():
        path = Path(helper["path"])
        require(path.is_file() and sha(path) == helper["sha256"],
                f"Packaged helper differs from its build receipt: {name}")
        subprocess.run(["codesign", "--verify", "--strict", str(path)], check=True,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        helper_hashes[name] = helper["sha256"]

    def evidence(name):
        return args.evidence / f"{args.version}-{name}"

    evidence_hashes = {}

    def ax(name, required=(), forbidden=(), focus=None):
        path = evidence(name + ".ax.txt")
        text = path.read_text()
        for item in required:
            require(item in text, f"Missing {item!r} in {path.name}")
        for item in forbidden:
            require(item not in text, f"Unexpected {item!r} in {path.name}")
        if focus:
            focused = [line for line in text.splitlines()
                       if line.startswith("The focused UI element")]
            require(focused and focus in focused[-1], f"Wrong keyboard focus in {path.name}")
        evidence_hashes[path.name] = sha(path)
        return text

    saved_a = ax("a-saved", ("Profile A, Value: on", "Server cookie: A-red",
                             "Local storage: A-red"))
    loaded_b = ax("b-loaded-unset", ("Profile B, Value: on", "Server cookie: unset",
                                      "Local storage: unset"), ("A-red",))
    ax("b-saved", ("Profile B, Value: on", "Server cookie: B-blue",
                    "Local storage: B-blue"))
    retained_a = ax("a-retained", ("Profile A, Value: on", "Server cookie: A-red",
                                    "Local storage: A-red", "Profile A private session draft."),
                    ("B-blue", "Profile B separate session draft."))
    ax("a-new-tab-loaded", ("Profile A, Value: on", "Server cookie: A-red",
                            "Local storage: A-red"))
    a_downloads = ax("a-own-download-only", ("Profile A, Value: on", "fixture-download.txt"),
                     ("café-日本.txt",))
    b_downloads = ax("b-own-download-only", ("Profile B, Value: on", "café-日本.txt"),
                     ("fixture-download.txt",))
    background_badge = ax("a-background-b-badge", ("Profile A, Value: on",
        "Profile B · Needs response, Value: off", "rust-draft"), ("Review permission",),
        focus="rust-draft")
    independent_permission = ax("b-independent-permission", (
        "Review permission", "Profile B · Needs response, Value: on",
        "Profile A, Value: off"))
    quit_review = ax("cross-profile-quit-reviewed", (
        "Stay on page", "Profile A", "Profile B, Value: off"))
    require(re.search(r"tab .*Profile A.*Value: on", quit_review),
            "Quit review did not show Profile A selected")
    quit_stayed = ax("cross-profile-quit-stayed", ("Beforeunload test page",))
    survives = ax("b-survives-a-last-close", ("Profile B, Value: on",
                                               "Server cookie: B-blue",
                                               "Local storage: B-blue"))
    relaunch_b = ax("relaunch-b-refreshed", ("Profile B, Value: on",
                                              "Server cookie: B-blue",
                                              "Local storage: B-blue"), ("unset",))
    relaunch_a = ax("relaunch-a-refreshed", ("Profile A, Value: on",
                                              "Server cookie: A-red",
                                              "Local storage: A-red"), ("unset",))
    del saved_a, loaded_b, retained_a, a_downloads, b_downloads
    del background_badge, independent_permission, quit_review, quit_stayed, survives

    workspace_path = evidence("workspace-before-quit.json")
    workspace = read_json(workspace_path)
    doc = workspace.get("document", workspace)
    profiles = doc.get("profiles", [])
    require({item.get("id", {}).get("rawValue") for item in profiles} ==
            set(PROFILE_IDS.values()), "Workspace does not contain the two expected profiles")
    windows = doc.get("windows", [])
    require(len(windows) == 1 and len(windows[0].get("spaces", [])) == 2,
            "Workspace must contain one window and two profile spaces")
    space_by_id = {space.get("id", {}).get("rawValue"): space
                   for space in windows[0]["spaces"]}
    require({space.get("profileID", {}).get("rawValue") for space in space_by_id.values()} ==
            set(PROFILE_IDS.values()), "Workspace spaces do not map one-to-one to profiles")
    active_space = windows[0].get("activeSpaceID", {}).get("rawValue")
    require(active_space == "sp_rust_profile_b",
            "Workspace before quit must have Profile B active")
    evidence_hashes[workspace_path.name] = sha(workspace_path)

    for name in ("lock-owned-while-running.json", "first-lock-released.json",
                 "second-lock-released.json"):
        path = evidence(name)
        require(all_true(read_json(path)), f"Lock evidence is incomplete or false: {name}")
        evidence_hashes[path.name] = sha(path)
    for name in ("first-processes-after-quit.json", "second-processes-after-quit.json"):
        path = evidence(name)
        require(read_json(path) == [], f"Owned processes remain after quit: {name}")
        evidence_hashes[path.name] = sha(path)

    logs = {}
    combined_log = ""
    for name in ("first-quit.log", "second-quit.log"):
        path = evidence(name)
        raw = path.read_text()
        require("shutdown complete" in raw, f"CEF shutdown missing from {name}")
        require("RUST_BROWSER_QUIT_AUDIT initialized=0 owned_browsers=0" in raw,
                f"CEF browser owners did not drain in {name}")
        require("Cannot create profile at path" not in raw,
                f"CEF rejected a persistent profile path in {name}")
        logs[name] = raw
        combined_log += raw + "\n"
        evidence_hashes[path.name] = sha(path)
    for profile_id in PROFILE_IDS.values():
        require(re.search(rf"profile context verified .*profile_id={re.escape(profile_id)} "
                          r"storage=Persistent is_same=true", combined_log),
                f"No native persistent-context/is_same evidence for {profile_id}")
        require(re.search(rf"profile cache configuration verified profile_id={re.escape(profile_id)} "
                          r"storage=Persistent direct_child=true", combined_log),
                f"No direct-child cache-path evidence for {profile_id}")

    download_evidence = None
    download_file_record = evidence("download-files.json")
    if download_file_record.exists():
        profile_by_browser = {}
        first_run = logs["first-quit.log"]
        require(first_run.count("RUST_BROWSER_MAIN_START") == 1,
                "Download evidence must bind one fresh first-run log")
        for match in re.finditer(
                r"profile context verified browser_id=(\d+) profile_id=(\S+) "
                r"storage=Persistent is_same=true", first_run):
            profile_by_browser[int(match.group(1))] = match.group(2)
        completed = {}
        terminal_pattern = re.compile(
            r"download terminal browser_id=(\d+) download_id=(\d+) phase=Some\(Complete\) "
            r"received_bytes=(\d+) total_bytes=Some\(49\)")
        for match in terminal_pattern.finditer(first_run):
            browser_id, download_id, byte_count = map(int, match.groups())
            if byte_count == 49:
                completed[(browser_id, download_id)] = byte_count
        downloads = read_json(download_file_record)
        require(isinstance(downloads, list) and len(downloads) == 2,
                "download-files.json must contain exactly the two first-run fixtures")
        download_root = (Path(build["disposable_support"]) / "downloads").resolve()
        by_name = {}
        for item in downloads:
            path = Path(item["path"])
            require(path.resolve().is_relative_to(download_root),
                    f"Download is outside this build's disposable support: {path}")
            require(path.is_file() and not path.is_symlink(),
                    f"Completed download file is absent or linked: {path}")
            key_match = re.fullmatch(r"browser-(\d+)-download-(\d+)", path.parent.name)
            require(key_match, f"Download lacks browser/download key directory: {path}")
            browser_id, download_id = map(int, key_match.groups())
            require(item.get("bytes") == 49 and path.stat().st_size == 49,
                    f"Unexpected completed download length: {path}")
            require(completed.get((browser_id, download_id)) == 49,
                    f"No matching actual CEF Complete terminal: {path}")
            profile_id = profile_by_browser.get(browser_id)
            require(profile_id in PROFILE_IDS.values(),
                    f"Download browser has no verified persistent profile: {browser_id}")
            require(path.read_bytes() == b"Disposable local download fixture. No real data.\n",
                    f"Wrong deterministic download bytes: {path}")
            require(sha(path) == item.get("sha256"), f"Download hash differs: {path}")
            by_name[path.name] = {"profile_id": profile_id, "browser_id": browser_id,
                                  "download_id": download_id, "bytes": 49,
                                  "sha256": item["sha256"]}
        require(by_name.get("fixture-download.txt", {}).get("profile_id") == PROFILE_IDS["a"],
                "ASCII download is not bound to Profile A")
        require(by_name.get("café-日本.txt", {}).get("profile_id") == PROFILE_IDS["b"],
                "Unicode download is not bound to Profile B")
        download_evidence = {"path": str(download_file_record),
                             "sha256": sha(download_file_record),
                             "completed_files": by_name}
        evidence_hashes[download_file_record.name] = sha(download_file_record)

    support = Path(build["disposable_support"])
    cache_root = support / "cef-cache"
    root_meta = cache_root.lstat()
    require(stat.S_ISDIR(root_meta.st_mode) and not stat.S_ISLNK(root_meta.st_mode),
            "CEF cache root must be a real directory")
    profile_dirs = {}
    for letter, profile_id in PROFILE_IDS.items():
        expected = cache_root / profile_component(profile_id)
        meta = expected.lstat()
        require(stat.S_ISDIR(meta.st_mode) and not stat.S_ISLNK(meta.st_mode),
                f"Persistent profile is not a real direct-child directory: {expected}")
        require(expected.parent == cache_root, "Persistent profile is not a direct child")
        require(stat.S_IMODE(meta.st_mode) == 0o700, f"Profile directory is not private: {expected}")
        cookies = []
        for parent, dirs, files in os.walk(expected, followlinks=False):
            base = Path(parent)
            for child in dirs:
                candidate = base / child
                require(not candidate.is_symlink(), f"Symlink inside profile tree: {candidate}")
            for child in files:
                candidate = base / child
                require(not candidate.is_symlink(), f"Symlink inside profile tree: {candidate}")
                if child == COOKIE_NAME:
                    require(candidate.is_file(), f"Cookie database is not a regular file: {candidate}")
                    cookies.append(candidate)
        require(cookies, f"No Chromium Cookies database exists under {expected}")
        profile_dirs[profile_id] = {"path": str(expected), "mode": "0700",
                                    "cookie_database_paths": [str(path) for path in cookies],
                                    "cookie_rows_read": False}

    payload = {
        "result": "pass",
        "version": args.version,
        "scope": "Disposable two-profile persistent CEF request contexts and workspace restoration",
        "build_receipt": {"path": str(args.build), "sha256": sha(args.build),
                          "browser_sha256": build["browser_sha256"],
                          "helper_sha256": helper_hashes},
        "workspace_before_quit": {"path": str(workspace_path), "window_count": 1,
                                   "space_count": 2,
                                   "active_space_id": active_space},
        "profile_cache_directories": profile_dirs,
        "profile_scoped_downloads": download_evidence,
        "cef_context_evidence": "Native is_same and configured cache-path logs are recorded; get_cache_path echoes configuration and is not itself proof of disk persistence.",
        "first_quit": {"shutdown": True, "owned_browsers": 0, "owned_processes": []},
        "second_quit": {"shutdown": True, "owned_browsers": 0, "owned_processes": []},
        "verified_journeys": ["A/B storage isolation", "same-profile new-tab sharing",
                              "profile-scoped drafts and downloads", "background permission badge",
                              "cross-profile beforeunload and Stay", "last-close survival",
                              "restart refresh restored A-red and B-blue"],
        "evidence_sha256": evidence_hashes,
        "limits": ["Disposable preview only; not full Rust application cutover",
                   "Only the two synthetic profiles were exercised",
                   "Cookie database files were checked for existence, not opened or read",
                   "CEF get_cache_path reports configured settings and cannot prove the Chrome profile is disk-backed"]
    }
    args.output.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
    print(args.output)


if __name__ == "__main__":
    main()
