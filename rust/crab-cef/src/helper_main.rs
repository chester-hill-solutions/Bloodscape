use std::path::{Path, PathBuf};

fn framework_from_helper_executable(executable: &Path) -> Option<PathBuf> {
    let helper_bundle = executable.parent()?.parent()?.parent()?;
    let frameworks = helper_bundle.parent()?;
    Some(frameworks.join("Chromium Embedded Framework.framework"))
}

fn main() {
    let args = std::env::args_os().collect::<Vec<_>>();
    let framework = std::env::var_os("CRAB_CEF_FRAMEWORK")
        .map(PathBuf::from)
        .or_else(|| {
            std::env::current_exe()
                .ok()
                .and_then(|path| framework_from_helper_executable(&path))
        });
    let Some(framework) = framework else {
        eprintln!("crab-cef-helper: cannot locate the bundled CEF framework");
        std::process::exit(2);
    };
    // SAFETY: the framework comes from the explicit bundle path or its override
    // and `run_helper_process` validates its pinned API/version tuple before use.
    match unsafe { crab_cef::runtime::run_helper_process(&framework, &args) } {
        Ok(Some(code)) => std::process::exit(code),
        Ok(None) => {
            eprintln!("crab-cef-helper: invoked without a CEF child-process type");
            std::process::exit(2);
        }
        Err(error) => {
            eprintln!("crab-cef-helper: {error}");
            std::process::exit(2);
        }
    }
}
