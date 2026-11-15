#!/usr/bin/env python3
"""Package the internal Swift-free Rune/CEF slice without touching old bundles."""

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
from urllib.parse import urlsplit


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def plist(path, name, identifier, *, helper=False, environment=None, display_name=None):
    values = {
        "CFBundleName": name,
        "CFBundleDisplayName": name,
        "CFBundleExecutable": name,
        "CFBundleIdentifier": identifier,
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "1",
        "CFBundleShortVersionString": "0.1",
        "LSMinimumSystemVersion": "14.0",
        "NSHighResolutionCapable": True,
        "NSSupportsAutomaticGraphicsSwitching": True,
        "NSCameraUsageDescription": "Websites you approve can request video capture.",
        "NSMicrophoneUsageDescription": "Websites you approve can request audio capture.",
        "NSLocationUsageDescription": "Websites you approve can request your location.",
    }
    if helper:
        values["LSUIElement"] = True
    if display_name:
        values["CFBundleDisplayName"] = display_name
        values["CFBundleName"] = display_name
    if environment:
        values["LSEnvironment"] = environment
    with path.open("wb") as stream:
        plistlib.dump(values, stream)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser", type=Path, required=True)
    parser.add_argument("--helper", type=Path, required=True)
    parser.add_argument("--framework", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--compile-receipt", type=Path)
    parser.add_argument("--display-name", help="distinct native application name for an internal candidate")
    parser.add_argument("--agent-read", action="store_true", help="enable session-only disposable agent-profile read provider")
    parser.add_argument("--agent-journey", action="store_true", help="enable a separate session-owned background tab/read provider")
    parser.add_argument("--profiles", action="store_true", help="enable the dedicated persistent two-profile preview")
    parser.add_argument("--private-profiles", action="store_true", help="include a session-only private profile alongside the persistent pair")
    parser.add_argument("--fake-media", action="store_true", help="use simulated camera/microphone devices; permission review remains required")
    parser.add_argument("--fixture", type=Path,
                        default=Path(__file__).with_name("rust-browser-fixture.html"))
    parser.add_argument("--start-url", help="loopback HTTP(S) fixture URL instead of the local fixture file")
    parser.add_argument("--reuse-framework-signature", action="store_true",
                        help="clone a previously verified signed framework without rewriting it")
    parser.add_argument("--framework-source-receipt", type=Path)
    args = parser.parse_args()
    args.profiles = args.profiles or args.private_profiles
    if args.profiles and (args.agent_read or args.agent_journey):
        parser.error("select either the dedicated profile or agent preview")
    if args.agent_read and args.agent_journey:
        parser.error("select either the read-only or owned-tab provider")
    browser, helper, framework = (
        path.resolve(strict=True) for path in (args.browser, args.helper, args.framework)
    )
    app = args.output.absolute()
    fixture = args.fixture.resolve(strict=True)
    start_url = fixture.as_uri()
    if args.start_url:
        try:
            parsed = urlsplit(args.start_url)
            port = parsed.port
        except ValueError:
            parser.error("--start-url must be a valid loopback HTTP(S) URL")
        if (parsed.scheme not in {"http", "https"}
                or parsed.hostname not in {"127.0.0.1", "localhost", "::1"}
                or parsed.username is not None or parsed.password is not None
                or port == 0):
            parser.error("--start-url must be a loopback HTTP(S) fixture without credentials")
        start_url = args.start_url
    if app.exists():
        parser.error("output already exists; use a new bundle path to preserve running builds")
    if framework.name != "Chromium Embedded Framework.framework":
        parser.error("--framework must identify the validated CEF framework directory")
    framework_receipt = None
    if args.reuse_framework_signature:
        if not args.framework_source_receipt:
            parser.error("signature reuse requires --framework-source-receipt")
        parent_path = args.framework_source_receipt.resolve(strict=True)
        parent = json.loads(parent_path.read_text())
        if (Path(parent["framework"]).resolve() != framework
                or parent["framework_binary_sha256"] != sha256(framework / "Chromium Embedded Framework")):
            parser.error("framework differs from its source package receipt")
        subprocess.run(["codesign", "--verify", "--strict", str(framework)], check=True)
        framework_receipt = {"path": str(parent_path), "sha256": sha256(parent_path)}
    compile_record = None
    root = Path(__file__).resolve().parents[2]
    if args.compile_receipt:
        receipt_path = args.compile_receipt.resolve(strict=True)
        receipt = json.loads(receipt_path.read_text())
        for relative, expected in receipt["source_sha256"].items():
            if sha256(root / relative) != expected:
                parser.error(f"source changed after compilation: {relative}")
        for name, binary in (("crab-rust-browser", browser), ("crab-cef-helper", helper)):
            if sha256(binary) != receipt["binaries"][name]:
                parser.error(f"binary differs from compile receipt: {name}")
        compile_record = {"path": str(receipt_path), "sha256": sha256(receipt_path)}
    # Check the browser AND every helper before packaging; a Swift dependency
    # would otherwise be easy to retain in a copied helper bundle.
    linkage = {}
    for role, binary in (("browser", browser), ("helper", helper)):
        result = subprocess.check_output(["otool", "-L", str(binary)], text=True)
        if "libswift" in result.lower() or "libCrabRuneCEF" in result:
            parser.error(f"{role} still links the Swift runtime or legacy CEF host")
        linkage[role] = result
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    frameworks = contents / "Frameworks"
    frameworks.mkdir()
    # Embed the exact cached framework using an APFS clone. Keeping its real
    # path inside the bundle also preserves CEF's helper sandbox path layout.
    # Cloning shares unchanged file data and does not mutate the source cache.
    embedded_framework = frameworks / framework.name
    subprocess.run(["cp", "-cR", str(framework), str(embedded_framework)], check=True)
    if args.reuse_framework_signature:
        subprocess.run(["codesign", "--verify", "--strict", str(embedded_framework)], check=True)
    else:
        subprocess.run(["codesign", "--force", "--sign", "-", str(embedded_framework)], check=True)
    name = "CrabRustBrowser"
    # Separate evaluation builds must coexist with the user's running preview.
    # CEF profiles are already per-output; give Launch Services the same boundary.
    suffix = re.sub(r"[^a-z0-9-]+", "-", app.stem.lower()).strip("-")
    if not suffix:
        parser.error("output name must contain a letter or digit")
    identifier = "com.chesterhillsolutions.crab-rust-browser." + suffix
    subprocess.run(["cp", "-c", str(browser), str(contents / "MacOS" / name)], check=True)
    support = app.parent / (app.stem + "-support")
    environment = {
        "CRAB_RUST_CEF_FRAMEWORK": str(frameworks / framework.name),
        "CRAB_RUST_CEF_HELPER": str(frameworks / f"{name} Helper.app/Contents/MacOS/{name} Helper"),
        "CRAB_RUST_SUPPORT": str(support),
        "CRAB_RUST_LOG": str(app.parent / (app.stem + ".log")),
        "CRAB_RUST_URL": start_url,
    }
    if args.agent_read:
        environment["CRAB_RUST_AGENT_READ"] = "1"
    if args.agent_journey:
        environment["CRAB_RUST_AGENT_JOURNEY"] = "1"
    if args.profiles:
        environment["CRAB_RUST_PROFILE_PREVIEW"] = "1"
    if args.private_profiles:
        environment["CRAB_RUST_PRIVATE_PROFILE_PREVIEW"] = "1"
    if args.fake_media:
        environment["CRAB_RUST_FAKE_MEDIA"] = "1"
    plist(contents / "Info.plist", name, identifier, environment=environment, display_name=args.display_name)
    helper_records = {}
    for suffix, role in (("", "helper"), (" (Renderer)", "renderer"),
                         (" (GPU)", "gpu"), (" (Plugin)", "plugin"), (" (Alerts)", "alerts")):
        helper_name = name + " Helper" + suffix
        bundle = frameworks / (helper_name + ".app")
        executable_dir = bundle / "Contents/MacOS"
        executable_dir.mkdir(parents=True)
        executable = executable_dir / helper_name
        subprocess.run(["cp", "-c", str(helper), str(executable)], check=True)
        plist(bundle / "Contents/Info.plist", helper_name, identifier + "." + role, helper=True)
        subprocess.run(["codesign", "--force", "--sign", "-", str(bundle)], check=True)
        helper_records[role] = {"path": str(executable), "sha256": sha256(executable)}
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
    subprocess.run(["codesign", "--verify", "--strict", str(app)], check=True)
    manifest = {
        "schema_version": 1,
        "scope": "internal Swift-free browser slice; not distribution or full app cutover",
        "app_path": str(app),
        "bundle_identifier": identifier,
        "display_name": args.display_name or name,
        "start_url": start_url,
        "synthetic_media_devices": args.fake_media,
        "browser_sha256": sha256(contents / "MacOS" / name),
        "helpers": helper_records,
        "framework": str(embedded_framework),
        "source_framework": str(framework),
        "source_framework_binary_sha256": sha256(framework / "Chromium Embedded Framework"),
        "framework_binary_sha256": sha256(embedded_framework / "Chromium Embedded Framework"),
        "framework_source_receipt": framework_receipt,
        "framework_signature_reused": args.reuse_framework_signature,
        "linkage": linkage,
        "disposable_support": str(support),
        "fixture": {"path": str(fixture), "sha256": sha256(fixture)},
        "framework_embedding": "embedded APFS clone, ad-hoc signed; internal evaluation only",
        "compile_receipt": compile_record,
        "sources": {},
        "agent_read_preview": args.agent_read,
        "agent_journey_preview": args.agent_journey,
        "profile_preview": args.profiles,
        "private_profile_preview": args.private_profiles,
    }
    inputs = [p for p in (root / "rust").rglob("*")
              if p.is_file() and p.suffix in {".rs", ".toml", ".lock", ".h", ".py"}] + [
        root / "rust/Cargo.toml", root / "rust/Cargo.lock", Path(__file__),
        Path(__file__).with_name("Cargo.toml"), Path(__file__).with_name("Cargo.lock"),
        Path(__file__).with_name("build.rs"),
        Path(__file__).with_name("src") / "rust_browser.rs",
        Path(__file__).with_name("src") / "harbour.rs",
        Path(__file__).with_name("rust-browser-fixture.html"),
    ]
    for source in sorted({p.resolve() for p in inputs}):
        if "target" not in source.relative_to(root).parts:
            manifest["sources"][str(source.relative_to(root))] = sha256(source)
    receipt = app.parent / (app.stem + "-build.json")
    receipt.write_text(json.dumps(manifest, indent=2) + "\n")
    print(receipt)


if __name__ == "__main__":
    main()
