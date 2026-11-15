#!/usr/bin/env python3
"""Verify disposable-profile Basic-auth and private-session evidence.

This checks saved native accessibility dumps, callback audit logs, workspace
projection, CEF profile paths and process cleanup. It never reads cookie DB
contents and does not treat get_cache_path or a screenshot as persistence proof.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
from urllib.parse import urlsplit


PROFILE_IDS = {"a": "pf_rust_profile_a", "b": "pf_rust_profile_b"}
MARKERS = {"a": "A-red", "b": "B-blue"}
PRIVATE_MARKERS = ("P-purple", "private-session", "private draft")
AUTH_EVENT = re.compile(
    r"auth challenge (pending|cancelled|resolved) id=(\d+) browser_id=(\d+) "
    r"profile_id=([^ ]+) document_version=(\d+)(?: reason=([^\s]+)| resolution=([^\s]+))?"
)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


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
    evidence_hashes = {}
    fixture_receipt_path = args.evidence / "fixture-server.json"
    fixture_receipt = read_json(fixture_receipt_path)
    fixture_source = Path(__file__).with_name("fixture_server.py")
    require(fixture_source.is_file() and
            sha(fixture_source) == fixture_receipt.get("fixture_server_sha256"),
            "Live fixture server source differs from its evidence record")
    fixture_url = urlsplit(fixture_receipt.get("url", ""))
    require(fixture_url.scheme == "http" and fixture_url.hostname in {"127.0.0.1", "localhost"}
            and fixture_url.port, "Fixture server must be an explicit loopback endpoint")
    require(fixture_receipt.get("control_token_not_recorded") is True and
            fixture_receipt.get("disposable") is True,
            "Fixture evidence is not marked disposable or token-free")
    evidence_hashes[fixture_receipt_path.name] = sha(fixture_receipt_path)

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

    compile_receipt = build["compile_receipt"]
    compile_path = Path(compile_receipt["path"])
    require(compile_path.is_file() and sha(compile_path) == compile_receipt["sha256"],
            "Compiler receipt differs from the package receipt")
    compile_data = read_json(compile_path)
    source_hashes = build.get("sources", {})
    for name, expected in source_hashes.items():
        path = Path(name)
        require(path.is_file() and sha(path) == expected,
                f"Compiled source changed since packaging: {name}")
    compile_sources = compile_data.get("source_sha256", {})
    require(compile_sources, "Compiler receipt has no complete source manifest")
    for name, expected in compile_sources.items():
        path = Path(name)
        require(path.is_file() and sha(path) == expected,
                f"Compiler source changed since build: {name}")
    for name, expected in source_hashes.items():
        if name in compile_sources:
            require(compile_sources[name] == expected,
                    f"Package and compile receipts disagree for {name}")
    for name in ("rust/crab-cef/src/runtime_auth.rs", "rust/crab-cef/src/runtime.rs",
                 "spike/rune-cef/src/rust_browser/auth_flows.rs",
                 "spike/rune-cef/src/rust_browser/profiles.rs"):
        require(name in compile_sources,
                f"Build provenance does not cover auth/profile source: {name}")
        require(Path(name).is_file() and sha(Path(name)) == compile_sources[name],
                f"Auth/profile source changed since compilation: {name}")
    packaging_script = "spike/rune-cef/package-rust-browser.py"
    require(packaging_script in source_hashes,
            "Package source manifest omits the binary copy/signing implementation")
    compile_binaries = compile_data.get("binaries", {})
    for role, binary_name, packaged_path in (
        ("browser", "crab-rust-browser", browser),
        ("helper", "crab-cef-helper", Path(build["helpers"]["helper"]["path"])),
    ):
        linkage = build.get("linkage", {}).get(role, "")
        source_binary_text = linkage.splitlines()[0].removesuffix(":") if linkage else ""
        source_binary = Path(source_binary_text)
        require(binary_name in compile_binaries and source_binary.is_file() and
                sha(source_binary) == compile_binaries[binary_name],
                f"Compiler binary hash is not bound to the packaged {role} source artifact")
        require(packaged_path.is_file() and
                sha(packaged_path) == (build["browser_sha256"] if role == "browser"
                                       else build["helpers"]["helper"]["sha256"]),
                f"Packaged {role} binary differs from package receipt")

    def evidence(name):
        return args.evidence / f"{args.version}-{name}"

    def ax(name, required=(), forbidden=(), focus=None):
        path = evidence(name + ".ax.txt")
        text = path.read_text(encoding="utf-8")
        for item in required:
            require(item in text, f"Missing {item!r} in {path.name}")
        for item in forbidden:
            require(item not in text, f"Unexpected {item!r} in {path.name}")
        if focus:
            lines = [line for line in text.splitlines()
                     if line.startswith("The focused UI element")]
            require(lines and focus in lines[-1], f"Wrong keyboard focus in {path.name}")
        evidence_hashes[path.name] = sha(path)
        return text

    # Every review, cancel, retry and profile-isolation step is required.
    review_a = ax("a-auth-review-default", ("Website sign-in request", "Username", "Password", "Cancel"),
                  focus="-cancel")
    ax("a-auth-secure-entered", ("Website sign-in request", "Username", "Password"))
    ax("a-auth-accepted", ("Basic authentication accepted",),
       ("Website sign-in request", "fixture:fixture"))
    review_b = ax("b-auth-independent", ("Profile B · Needs response, Value: on",
                                         "Review sign-in"),
                  ("Website sign-in request",))
    b_review = ax("b-auth-cancel-default", ("Website sign-in request",), focus="-cancel")
    ax("b-auth-canceled", (), ("Website sign-in request",))
    reject_first = ax("auth-reject-entered", ("Website sign-in request", "Username", "Password"))
    ax("auth-reject-retry", ("Review sign-in",))
    reject_retry = ax("auth-reject-retry-review", ("Website sign-in request", "Username", "Password"))
    ax("auth-reject-canceled", (), ("Website sign-in request",))
    ax("a-background-before-auth", ("Profile A, Value: on", "rust-draft"),
       ("Profile B · Needs response", "Review sign-in"), focus="rust-draft")
    ax("a-background-b-auth", ("Profile A, Value: on",
                                 "Profile B · Needs response, Value: off", "rust-draft"),
       ("Website sign-in request",), focus="rust-draft")
    delayed_review = ax("b-delayed-auth-review", ("Website sign-in request", "Delayed local fixture"))
    navigation_pending = ax("auth-navigation-pending", ("Review sign-in",))
    ax("auth-navigation-cleared", (), ("Website sign-in request",))
    close_pending = ax("auth-close-pending", ("Review sign-in",))
    ax("auth-close-cleared", (), ("Website sign-in request",))
    ax("private-unset", ("Server cookie: unset", "Local storage: unset"),
       ("A-red", "B-blue", "P-purple"))
    ax("private-saved", ("Server cookie: P-purple", "Local storage: P-purple"))
    ax("private-shared", ("Server cookie: P-purple", "Local storage: P-purple"))
    review_private = ax("private-auth-review", ("Website sign-in request", "Username", "Password"))
    ax("private-auth-accepted", ("Basic authentication accepted",),
       ("Website sign-in request",))
    ax("private-last-closed", ("Profile A", "Profile B"), ("P-purple",))
    ax("private-reopened-unset", ("Server cookie: unset", "Local storage: unset"),
       ("P-purple",))
    private_reopened_pending = ax("private-auth-after-reopen", ("Review sign-in",))
    ax("relaunch-a-refreshed", ("Server cookie: A-red", "Local storage: A-red"),
       ("B-blue", "P-purple", "unset"))
    ax("relaunch-b-refreshed", ("Server cookie: B-blue", "Local storage: B-blue"),
       ("A-red", "P-purple", "unset"))
    relaunch_private = ax("relaunch-private-blank",
                          ("Private · Session only, Value: on", "about:blank"),
                          ("P-purple", "private-session"))
    ax("relaunch-private-unset", ("Server cookie: unset", "Local storage: unset"),
       ("P-purple",))

    # The CEF callback log is the native identity source. Require every emitted
    # pending callback to reach exactly one terminal resolution/cancellation.
    logs = {}
    run_logs = {}
    events = []
    for name in ("first-quit.log", "second-quit.log"):
        path = evidence(name)
        raw = path.read_text(encoding="utf-8")
        require("shutdown complete" in raw, f"CEF shutdown missing from {name}")
        require("RUST_BROWSER_QUIT_AUDIT initialized=0 owned_browsers=0" in raw,
                f"CEF browser owners did not drain in {name}")
        require("Cannot create profile at path" not in raw,
                f"CEF rejected a profile path in {name}")
        for fixture_secret in ("fixture:fixture", "not_the_fixture_password"):
            require(fixture_secret not in raw, f"Fixture credentials were logged in {name}")
        logs[name] = raw
        evidence_hashes[name] = sha(path)
        run_log = raw
        if name == "second-quit.log" and logs.get("first-quit.log") and raw.startswith(
                logs["first-quit.log"]):
            run_log = raw[len(logs["first-quit.log"]):]
        run_logs[name] = run_log
        for line_number, line in enumerate(run_log.splitlines()):
            match = AUTH_EVENT.search(line)
            if match:
                events.append((name, line_number, match))
    by_id = {}
    for source_log, line_number, match in events:
        state, challenge_id, browser_id, profile_id, doc_version, reason, resolution = match.groups()
        item = by_id.setdefault(challenge_id, {"pending": None, "terminal": []})
        if state == "pending":
            require(item["pending"] is None, f"Duplicate auth challenge ID {challenge_id}")
            item["pending"] = (browser_id, profile_id, doc_version)
            item["pending_event"] = (source_log, line_number)
        else:
            item["terminal"].append((state, browser_id, profile_id, doc_version,
                                     reason or resolution, source_log, line_number))
    require(by_id, "Native auth callback events are missing")
    for challenge_id, item in by_id.items():
        require(item["pending"] is not None, f"Terminal event lacks pending ID {challenge_id}")
        require(len(item["terminal"]) == 1,
                f"Auth callback {challenge_id} did not terminate exactly once")
        terminal = item["terminal"][0]
        require(terminal[1:4] == item["pending"],
                f"Auth callback identity changed for ID {challenge_id}")
    pending_ids = {key for key, item in by_id.items() if item["pending"]}
    profile_a_ids = {key for key, item in by_id.items()
                     if item["pending"][1] == PROFILE_IDS["a"]}
    profile_b_ids = {key for key, item in by_id.items()
                     if item["pending"][1] == PROFILE_IDS["b"]}
    private_ids = {key for key, item in by_id.items()
                   if item["pending"][1].startswith("pf_rust_private_")}
    require(profile_a_ids and profile_b_ids and private_ids,
            "Native callbacks do not cover A, B and the private profile")
    terminals = {key: item["terminal"][0][4] for key, item in by_id.items()}
    require(any(terminals[key] == "provide" for key in profile_a_ids),
            "Profile A has no provided auth challenge")
    require(any(terminals[key] == "cancel" for key in profile_b_ids),
            "Profile B has no canceled auth challenge")
    require(any(terminals[key] == "provide" for key in private_ids),
            "Private profile has no provided auth challenge")
    require(any(terminals[key] == "navigation" for key in pending_ids),
            "Navigation did not cancel an outstanding native auth callback")
    require(any(terminals[key] == "close_request" for key in pending_ids),
            "Tab close did not cancel an outstanding native auth callback")

    def control_id(text, label, action="cancel"):
        matches = re.findall(rf"rust-auth-(\d+)-{re.escape(action)}", text)
        require(matches, f"No native challenge control ID in {label} AX capture")
        return matches[-1]

    for label, capture, expected_profile in (
        ("A review", review_a, PROFILE_IDS["a"]),
        ("delayed review", delayed_review, PROFILE_IDS["b"]),
    ):
        challenge_id = control_id(capture, label)
        require(challenge_id in by_id and by_id[challenge_id]["pending"][1] == expected_profile,
                f"{label} AX control does not bind to the matching native CEF callback")
    private_challenge_id = control_id(review_private, "private review")
    require(private_challenge_id in by_id and
            by_id[private_challenge_id]["pending"][1].startswith("pf_rust_private_"),
            "Private review AX control does not bind to its private CEF callback")
    a_challenge_id = control_id(review_a, "A review")
    b_challenge_id = control_id(review_b, "B pending badge", "review")
    b_review_id = control_id(b_review, "B review")
    require(b_review_id == b_challenge_id,
            "B badge and explicit review do not refer to the same challenge")
    require(terminals[a_challenge_id] == "provide",
            "A's reviewed challenge was not provided")
    require(terminals[b_challenge_id] == "cancel",
            "B's independently reviewed challenge was not canceled")
    require(terminals[private_challenge_id] == "provide",
            "Private profile's reviewed challenge was not provided")
    reopened_private_id = control_id(private_reopened_pending, "reopened private challenge", "review")
    require(reopened_private_id in by_id and reopened_private_id != private_challenge_id and
            by_id[reopened_private_id]["pending"][1].startswith("pf_rust_private_"),
            "Reopened private session did not create a fresh private auth challenge")
    original_private = by_id[private_challenge_id]
    reopened_private = by_id[reopened_private_id]
    private_profile_id = original_private["pending"][1]
    require(reopened_private["pending"][1] == private_profile_id,
            "In-process private reopen changed the stable workspace profile identity")
    require(reopened_private["pending"][0] != original_private["pending"][0],
            "In-process private reopen reused the closed browser identity")
    old_log, old_line = original_private["terminal"][0][5:7]
    new_log, new_line = reopened_private["pending_event"]
    require(old_log == new_log and old_line < new_line,
            "Private challenge and reopen are not ordered in the same native app run")
    retired_pattern = f"in-memory profile context retired profile_id={private_profile_id}"
    ordered_lines = logs[old_log].splitlines()
    require(any(retired_pattern in line for line in ordered_lines[old_line + 1:new_line]),
            "Private CEF context was not retired before the same-ID profile reopened")
    private_context_pattern = re.compile(
        r"profile context verified browser_id=\d+ profile_id=(pf_rust_private_[^ ]+) "
        r"storage=InMemory is_same=true")
    initial_private_contexts = set(private_context_pattern.findall(logs[old_log]))
    restarted_private_contexts = set(
        private_context_pattern.findall(run_logs["second-quit.log"]))
    require(private_profile_id in initial_private_contexts,
            "Initial private CEF context identity was not verified")
    require(restarted_private_contexts and private_profile_id not in restarted_private_contexts,
            "Application restart reused the previous private CEF profile identity")
    restarted_profile_id = sorted(restarted_private_contexts)[0]
    space_nonces = re.findall(r"rust-profile-sp_rust_private_([a-f0-9]+-\d+)",
                              relaunch_private)
    require(space_nonces and
            any(restarted_profile_id == f"pf_rust_private_{nonce}" for nonce in space_nonces),
            "Restarted private tab UI does not match the fresh CEF profile identity")

    reject_id = control_id(reject_first, "rejected credentials")
    retry_id = control_id(reject_retry, "rejected credential retry")
    require(reject_id != retry_id and reject_id in by_id and retry_id in by_id,
            "Rejected credentials did not produce a fresh native challenge ID")
    require(terminals[reject_id] == "provide" and terminals[retry_id] == "cancel",
            "Rejected attempt and retry did not resolve exactly as recorded")
    navigation_id = control_id(navigation_pending, "navigation cancellation", "review")
    close_id = control_id(close_pending, "tab-close cancellation", "review")
    require(terminals[navigation_id] == "navigation",
            "Navigation did not cancel the challenge shown in its AX capture")
    require(terminals[close_id] == "close_request",
            "Tab close did not cancel the challenge shown in its AX capture")

    workspace_path = evidence("workspace-before-quit.json")
    workspace = read_json(workspace_path)
    doc = workspace.get("document", workspace)
    profiles = doc.get("profiles", [])
    require({item.get("id", {}).get("rawValue") for item in profiles} ==
            set(PROFILE_IDS.values()), "Persisted workspace must contain A/B only")
    windows = doc.get("windows", [])
    require(len(windows) == 1 and len(windows[0].get("spaces", [])) == 2,
            "Expected one projected window with the two A/B spaces")
    require({space.get("profileID", {}).get("rawValue")
             for space in windows[0]["spaces"]} == set(PROFILE_IDS.values()),
            "Persisted spaces do not map exactly to the two A/B profiles")
    serialized = json.dumps(doc, ensure_ascii=False)
    for marker in PRIVATE_MARKERS:
        require(marker not in serialized, f"Private metadata persisted: {marker}")
    for pattern in (r"pf_rust_private_[A-Za-z0-9_-]+",
                    r"sp_rust_private_[A-Za-z0-9_-]+",
                    r"si_rust_private_[A-Za-z0-9_-]+",
                    r"pn_rust_private_[A-Za-z0-9_-]+"):
        require(re.search(pattern, serialized) is None,
                f"Private session ID persisted: {pattern}")
    require("Private · Session only" not in serialized,
            "Private workspace label persisted")
    require(not any("private" in str(item).lower() for item in profiles),
            "Private profile metadata persisted")
    evidence_hashes[workspace_path.name] = sha(workspace_path)

    for name in ("lock-owned-while-running.json", "first-lock-released.json",
                 "second-lock-released.json"):
        path = evidence(name)
        require(all_true(read_json(path)), f"Lock evidence is incomplete or false: {name}")
        evidence_hashes[name] = sha(path)
    for name in ("first-processes-after-quit.json", "second-processes-after-quit.json"):
        path = evidence(name)
        require(read_json(path) == [], f"Owned processes remain after quit: {name}")
        evidence_hashes[name] = sha(path)

    support = Path(build["disposable_support"])
    cache_root = support / "cef-cache"
    require(cache_root.is_dir() and not cache_root.is_symlink(),
            "Persistent CEF profiles directory is missing or unsafe")
    profile_dirs = {path.name for path in cache_root.iterdir()
                    if path.name.startswith("profile-") and path.is_dir()}
    expected_dirs = {profile_component(profile_id) for profile_id in PROFILE_IDS.values()}
    require(profile_dirs == expected_dirs,
            "Only the two persistent A/B CEF profile directories may remain")
    persistent_profiles = {}
    for profile_id in PROFILE_IDS.values():
        profile_path = cache_root / profile_component(profile_id)
        require(not profile_path.is_symlink() and stat.S_IMODE(profile_path.stat().st_mode) == 0o700,
                f"Persistent CEF profile is not a private directory: {profile_id}")
        cookies = []
        for parent, dirs, files in os.walk(profile_path, followlinks=False):
            base = Path(parent)
            for child in dirs + files:
                candidate = base / child
                require(not candidate.is_symlink(),
                        f"Symlink inside persistent profile: {candidate}")
            cookies.extend(base / child for child in files if child == "Cookies")
        require(all(path.is_file() for path in cookies),
                f"Cookie database is not a regular file for {profile_id}")
        require(cookies, f"No persistent cookie database exists for {profile_id}")
        # DB bytes are never read; the A/B restart AX captures prove retained values.
        persistent_profiles[profile_id] = {
            "path": str(profile_path),
            "mode": oct(stat.S_IMODE(profile_path.stat().st_mode)),
            "cookie_database_paths": [str(path) for path in cookies],
            "cookie_rows_read": False,
        }

    payload = {
        "result": "pass",
        "scope": f"{args.version.upper()} opt-in disposable native Basic-auth and private-profile preview",
        "build_receipt": {"path": str(args.build), "sha256": sha(args.build)},
        "compile_receipt": {"path": str(compile_path), "sha256": sha(compile_path)},
        "fixture_server": {"source": str(fixture_source.resolve()),
                           "sha256": sha(fixture_source),
                           "url": fixture_receipt["url"]},
        "validator": {"path": str(Path(__file__).resolve()),
                      "sha256": sha(Path(__file__))},
        "browser_sha256": build["browser_sha256"],
        "helper_sha256": helper_hashes,
        "compile_binary_hashes": compile_binaries,
        "compile_binary_source_paths": {
            role: build.get("linkage", {})[role].splitlines()[0].removesuffix(":")
            for role in ("browser", "helper")
        },
        "evidence_sha256": evidence_hashes,
        "auth_challenges": len(by_id),
        "auth_ids_by_profile": {"a": sorted(profile_a_ids), "b": sorted(profile_b_ids),
                                "private": sorted(private_ids)},
        "persistent_profiles": persistent_profiles,
        "limits": ["Disposable local preview, not product cutover",
                   "Credentials are fixed fixture values only; no real account used",
                   "Cookie database contents were not inspected",
                   "No real OS credential grant or external identity provider was exercised"]
    }
    args.output.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
                           encoding="utf-8")
    print(args.output)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, ValueError, json.JSONDecodeError,
            subprocess.CalledProcessError) as error:
        raise SystemExit(f"verification failed: {error}") from error
