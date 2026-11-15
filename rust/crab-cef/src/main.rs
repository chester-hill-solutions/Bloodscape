use crab_cef::load_framework;
use std::path::PathBuf;

fn main() {
    if let Err(error) = run() {
        eprintln!("crab-cef-probe: {error}");
        std::process::exit(2);
    }
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args_os().skip(1);
    let mut framework = None;
    let mut bootstrap_check = false;
    while let Some(arg) = args.next() {
        if arg == "--framework" {
            if framework.is_some() {
                return Err("--framework may only be specified once".into());
            }
            framework = Some(PathBuf::from(
                args.next().ok_or("--framework requires a path")?,
            ));
        } else if arg == "--bootstrap-check" {
            if bootstrap_check {
                return Err("--bootstrap-check may only be specified once".into());
            }
            bootstrap_check = true;
        } else {
            return Err(format!("unknown argument: {}", arg.to_string_lossy()).into());
        }
    }
    if framework.is_none() && !bootstrap_check {
        return Err("usage: crab-cef-probe --framework PATH [--bootstrap-check]".into());
    }

    // Keep an explicitly loaded CEF image alive across AppKit protocol/class setup below.
    let _loaded_framework = if let Some(framework) = framework {
        // SAFETY: this opt-in probe loads only the explicitly supplied pinned CEF framework. Its
        // only calls inspect API/version metadata and it never initializes the runtime.
        let loaded = unsafe { load_framework(&framework)? };
        let report = &loaded.report;
        println!("framework_binary={}", report.framework_binary.display());
        println!(
            "cef_version={}.{}.{}.{}",
            report.version.cef[0],
            report.version.cef[1],
            report.version.cef[2],
            report.version.cef[3]
        );
        println!(
            "chromium_version={}.{}.{}.{}",
            report.version.chromium[0],
            report.version.chromium[1],
            report.version.chromium[2],
            report.version.chromium[3]
        );
        println!("cef_api_version={}", report.api_version);
        println!("cef_api_hash={}", report.api_hash);
        println!("runtime_initialized={}", report.runtime_initialized);
        println!("ui_validated={}", report.ui_validated);
        Some(loaded)
    } else {
        None
    };

    if bootstrap_check {
        #[cfg(target_os = "macos")]
        {
            let contract = crab_cef::macos_application::install_cef_application()?;
            println!("application_class={}", contract.class_name);
            println!(
                "conforms_to_cef_app_protocol={}",
                contract.conforms_to_cef_app_protocol
            );
            println!("handling_send_event={}", contract.handling_send_event);
            println!("runtime_initialized=false");
            println!("ui_validated=false");
        }
        #[cfg(not(target_os = "macos"))]
        {
            return Err("--bootstrap-check is only available on macOS".into());
        }
    }
    Ok(())
}
