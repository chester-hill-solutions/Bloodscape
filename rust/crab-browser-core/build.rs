fn main() {
    println!("cargo:rustc-check-cfg=cfg(crab_wpe)");
    println!("cargo:rerun-if-changed=build.rs");
    #[cfg(feature = "wpe")]
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        println!("cargo:rustc-cfg=crab_wpe");
        println!("cargo:rerun-if-changed=src/wpe.c");
        println!("cargo:rerun-if-changed=src/wpe_render.h");
        let mut shim = cc::Build::new();
        for module in ["wpe-webkit-2.0", "wpe-platform-headless-2.0"] {
            let lib = pkg_config::Config::new()
                .atleast_version("2.54")
                .probe(module)
                .unwrap_or_else(|e| panic!("Missing {module}: {e}"));
            shim.includes(lib.include_paths);
        }
        let xkb = pkg_config::probe_library("xkbcommon")
            .unwrap_or_else(|e| panic!("Missing xkbcommon (libxkbcommon-dev): {e}"));
        shim.includes(xkb.include_paths);
        shim.file("src/wpe.c")
            .flag("-std=c11")
            .flag("-Werror=implicit-function-declaration")
            .compile("crab_wpe");
        println!("cargo:rustc-link-lib=m");
    }
}
