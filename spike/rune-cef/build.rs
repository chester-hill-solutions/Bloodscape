use std::{env, path::PathBuf, process::Command};

fn run(command: &mut Command) {
    let status = command.status().expect("start native compiler");
    assert!(status.success(), "native build failed: {command:?}");
}

fn main() {
    assert_eq!(env::var("CARGO_CFG_TARGET_OS").unwrap(), "macos");
    if env::var_os("CARGO_FEATURE_RUST_CEF").is_some() {
        assert!(
            env::var_os("CARGO_FEATURE_CEF").is_none(),
            "the Rust CEF backend and transitional Swift host cannot be linked together"
        );
        // crab-cef loads the validated framework itself. Do not compile or link
        // the Swift host or the old Objective-C application/bootstrap adapter.
        return;
    }
    let root = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    if env::var_os("CARGO_FEATURE_CEF").is_some() {
        let lib = root.join("cef-host/.build/debug");
        assert!(
            lib.join("libCrabRuneCEF.dylib").exists(),
            "build cef-host first"
        );
        println!("cargo:rustc-link-search=native={}", lib.display());
        println!("cargo:rustc-link-lib=dylib=CrabRuneCEF");
        println!("cargo:rustc-link-arg=-Wl,-rpath,{}", lib.display());
        println!(
            "cargo:rerun-if-changed={}",
            lib.join("libCrabRuneCEF.dylib").display()
        );
        return;
    }
    let vendor = root.join("../../Vendor/CefSwift/Sources/CCefAppKit");
    let out = PathBuf::from(env::var("OUT_DIR").unwrap());
    for (source, object) in [
        (vendor.join("CEFApplication.m"), "CEFApplication.o"),
        (root.join("native/bootstrap.m"), "bootstrap.o"),
    ] {
        println!("cargo:rerun-if-changed={}", source.display());
        run(Command::new("xcrun")
            .args(["clang", "-isysroot"])
            .arg(env::var("SDKROOT").expect("run through run.sh to select the Xcode SDK"))
            .args(["-fobjc-arc", "-c"])
            .arg(source)
            .arg("-I")
            .arg(vendor.join("include"))
            .arg("-o")
            .arg(out.join(object)));
    }
    run(Command::new("ar")
        .arg("rcs")
        .arg(out.join("libcrab_bootstrap.a"))
        .arg(out.join("CEFApplication.o"))
        .arg(out.join("bootstrap.o")));
    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=crab_bootstrap");
    println!("cargo:rustc-link-lib=framework=AppKit");
    println!("cargo:rustc-link-lib=objc");
}
