//! Live proof that CEF paints a windowless (off-screen) browser.
//!
//! This is the OSR-1c probe: it initializes a real CEF runtime with the
//! application-level OSR capability enabled, creates one windowless browser,
//! pumps the CEF message loop until a non-blank `OnPaint` frame arrives (20s
//! deadline), writes the frame as a PNG and shuts CEF down.
//!
//! It is not wired into the app and does not use CDP or DevTools.
//!
//! # macOS app-bundle requirement
//!
//! CEF's macOS sandbox builds each helper's read allowlist from the **browser
//! process's** app bundle. A bare `cargo run --example` binary therefore fails
//! with `file system sandbox blocked open()` when the helpers try to load the
//! framework, even though the framework and helper paths are correct. Run the
//! probe from inside an app bundle that contains the framework and helpers,
//! for example a clone of the built app with the probe copied next to its
//! executable:
//!
//! ```text
//! APP=/tmp/CrabScape-OSR-Probe.app
//! cp -c -R dist/CrabScape-W3B.app "$APP"
//! cp rust/target/debug/examples/osr_probe "$APP/Contents/MacOS/osr_probe"
//! "$APP/Contents/MacOS/osr_probe" \
//!   --framework "$APP/Contents/Frameworks/Chromium Embedded Framework.framework" \
//!   --helper "$APP/Contents/Frameworks/CrabScape Helper.app/Contents/MacOS/CrabScape Helper" \
//!   --url 'data:text/html,<h1 style="background:%230f0">osr</h1>' \
//!   --out /tmp/osr-probe.png
//! ```
//!
//! The probe sets `CRAB_CEF_OSR=1` itself; other callers of
//! [`CefRuntime::initialize`] must set it to enable the same capability.
//! Unhandled `--switch` arguments are passed through to CEF unchanged.

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("osr_probe: windowless CEF is macOS-only (build with --features native-host)");
    std::process::exit(2);
}

#[cfg(target_os = "macos")]
fn main() {
    if let Err(error) = probe::run() {
        eprintln!("osr_probe: {error}");
        std::process::exit(2);
    }
}

#[cfg(target_os = "macos")]
mod probe {
    use crab_cef::osr::frame_size;
    use crab_cef::runtime::{
        AxTreeChange, BrowserId, CefError, CefPaths, CefRuntime, ProfileSpec, SafeStoragePolicy,
    };
    use crab_cef::{OsrFrame, OsrViewport};
    use std::io::{BufWriter, Write};
    use std::path::{Path, PathBuf};
    use std::time::{Duration, Instant};

    /// Upper bound for "CEF painted a non-blank frame".
    const FRAME_DEADLINE: Duration = Duration::from_secs(20);
    /// Upper bound for a clean CEF shutdown after the capture attempt.
    const SHUTDOWN_DEADLINE: Duration = Duration::from_secs(10);
    /// Wait after enabling accessibility for the first tree payloads.
    const AX_DEADLINE: Duration = Duration::from_secs(5);
    /// Summaries printed by `--ax`.
    const AX_MAX_CHANGES: usize = 3;

    pub fn run() -> Result<(), Box<dyn std::error::Error>> {
        // Application-level capability switch read by `CefRuntime::initialize`.
        // The browser below still opts in per browser. Set before CEF starts any
        // thread, which `run` also guarantees because it runs first.
        std::env::set_var("CRAB_CEF_OSR", "1");
        let Some(options) = Options::parse(std::env::args_os().skip(1))? else {
            print_usage();
            return Ok(());
        };
        warn_if_not_bundled();

        let resources = options
            .resources
            .clone()
            .unwrap_or_else(|| options.framework.join("Resources"));
        let viewport = OsrViewport::new(options.width, options.height, options.scale)?;
        let expected_bytes = frame_size(viewport)?;
        let cache = std::env::temp_dir().join(format!(
            "crab-cef-osr-probe-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|elapsed| elapsed.as_nanos())
                .unwrap_or_default()
        ));

        println!("osr_probe: framework={}", options.framework.display());
        println!("osr_probe: helper={}", options.helper.display());
        println!("osr_probe: resources={}", resources.display());
        println!("osr_probe: cache={}", cache.display());
        println!(
            "osr_probe: viewport={}x{}@{} expected_bytes={expected_bytes} url={}",
            viewport.width, viewport.height, viewport.device_scale, options.url
        );

        let started = Instant::now();
        let mut runtime = CefRuntime::initialize(CefPaths {
            framework: options.framework.clone(),
            helper: options.helper.clone(),
            resources,
            cache: cache.clone(),
            safe_storage: SafeStoragePolicy::DisposableMockKeychain,
        })?;
        let deadline = started + FRAME_DEADLINE;
        let captured = drive(&mut runtime, viewport, &options.url, deadline);
        let frame_elapsed = started.elapsed();
        // Accessibility is opt-in and only started once the page has painted,
        // so the capture reflects the loaded document rather than startup.
        let ax = match captured.as_ref() {
            Ok((browser, _)) if options.ax => Some(capture_ax(&mut runtime, *browser)),
            _ => None,
        };
        let shutdown = shutdown(&mut runtime);
        // Keep the evidence: a captured frame is written even if CEF's shutdown
        // is slow, so a teardown failure never hides a successful paint.
        let (_browser, frame) = captured?;
        if frame.byte_len() != expected_bytes {
            eprintln!(
                "osr_probe: warning: paint is {} bytes, frame_size predicted {expected_bytes}",
                frame.byte_len()
            );
        }
        let png_bytes = write_png(&options.out, &frame)?;
        println!(
            "osr_probe: frame={}x{} stride={} bytes={} elapsed_ms={}",
            frame.width,
            frame.height,
            frame.stride,
            frame.byte_len(),
            frame_elapsed.as_millis()
        );
        println!(
            "osr_probe: png path={} bytes={png_bytes}",
            options.out.display()
        );
        if let Some(changes) = ax {
            print_ax(&changes?);
        }
        shutdown?;
        let _ = std::fs::remove_dir_all(&cache);
        Ok(())
    }

    /// One CEF message-loop iteration. `CefRuntime` initializes CEF with
    /// `external_message_pump`, so the host owns pumping.
    fn pump(runtime: &mut CefRuntime) -> Result<(), Box<dyn std::error::Error>> {
        runtime.pump()?;
        std::thread::sleep(Duration::from_millis(1));
        Ok(())
    }

    /// Create the windowless browser once the CEF context is ready, then pump
    /// until a non-blank paint arrives or the deadline passes.
    fn drive(
        runtime: &mut CefRuntime,
        viewport: OsrViewport,
        url: &str,
        deadline: Instant,
    ) -> Result<(BrowserId, OsrFrame), Box<dyn std::error::Error>> {
        let browser: BrowserId = loop {
            match runtime.create_windowless_browser(&ProfileSpec::default(), viewport, url) {
                Ok(browser) => break browser,
                Err(error) if startup_pending(&error) && Instant::now() < deadline => {
                    pump(runtime)?;
                }
                Err(error) if startup_pending(&error) => {
                    return Err(format!("CEF did not become ready within 20s: {error}").into());
                }
                Err(error) => return Err(error.into()),
            }
        };
        println!("osr_probe: browser_id={} waiting for paint", browser.0);

        let mut blank_frames = 0usize;
        loop {
            pump(runtime)?;
            if let Some(frame) = runtime.take_frame(browser) {
                if is_blank(&frame) {
                    blank_frames += 1;
                } else {
                    return Ok((browser, frame));
                }
            }
            if Instant::now() >= deadline {
                let message = if blank_frames > 0 {
                    format!("CEF delivered only {blank_frames} blank frame(s) within 20s")
                } else {
                    format!(
                        "CEF delivered no paint within 20s (browser_id={})",
                        browser.0
                    )
                };
                return Err(message.into());
            }
        }
    }

    /// Startup errors that mean "pump and try again", not a hard failure.
    fn startup_pending(error: &CefError) -> bool {
        matches!(
            error,
            CefError::ContextNotReady | CefError::ProfileContextNotReady(_)
        )
    }

    /// Enable accessibility after navigation and collect the first payloads.
    fn capture_ax(
        runtime: &mut CefRuntime,
        browser: BrowserId,
    ) -> Result<Vec<AxTreeChange>, Box<dyn std::error::Error>> {
        runtime.enable_accessibility(browser)?;
        println!(
            "osr_probe: ax enabled browser_id={} state=ENABLED (windowless TreeOnly)",
            browser.0
        );
        let deadline = Instant::now() + AX_DEADLINE;
        let mut changes = Vec::new();
        while changes.len() < AX_MAX_CHANGES && Instant::now() < deadline {
            pump(runtime)?;
            changes.extend(runtime.take_accessibility_changes());
        }
        changes.truncate(AX_MAX_CHANGES);
        if changes.is_empty() {
            return Err(format!(
                "CEF delivered no accessibility tree change within {}s \
                 (handler requested, state ENABLED)",
                AX_DEADLINE.as_secs()
            )
            .into());
        }
        Ok(changes)
    }

    fn print_ax(changes: &[AxTreeChange]) {
        println!("osr_probe: ax changes={}", changes.len());
        for (index, change) in changes.iter().enumerate() {
            println!(
                "osr_probe: ax change {} ax_tree_id={:?} updates={} events={} root_id={:?} nodes={} truncated={}",
                index + 1,
                change.ax_tree_id,
                change.update_count,
                change.event_count,
                change.root_id,
                change.node_count,
                change.truncated
            );
            for node in &change.nodes {
                println!(
                    "osr_probe: ax node id={} role={} name={:?} children={}",
                    node.id, node.role, node.name, node.child_count
                );
            }
        }
    }

    /// Close every browser and shut CEF down on the main thread.
    fn shutdown(runtime: &mut CefRuntime) -> Result<(), Box<dyn std::error::Error>> {
        let deadline = Instant::now() + SHUTDOWN_DEADLINE;
        loop {
            pump(runtime)?;
            if runtime.try_shutdown()? {
                println!("osr_probe: shutdown complete");
                return Ok(());
            }
            if Instant::now() >= deadline {
                return Err("CEF did not shut down within 10s".into());
            }
        }
    }

    /// A frame where every pixel is identical carries no page content.
    fn is_blank(frame: &OsrFrame) -> bool {
        let Some(first) = frame.bgra.get(..4) else {
            return true;
        };
        frame.bgra.chunks_exact(4).all(|pixel| pixel == first)
    }

    /// Write the BGRA frame as an opaque PNG. Returns the file size in bytes.
    fn write_png(path: &Path, frame: &OsrFrame) -> Result<u64, Box<dyn std::error::Error>> {
        let width = u32::try_from(frame.width)?;
        let height = u32::try_from(frame.height)?;
        let mut rgba = Vec::with_capacity(frame.bgra.len());
        for pixel in frame.bgra.chunks_exact(4) {
            // CEF OSR is BGRA with an upper-left origin; paint is opaque.
            rgba.extend_from_slice(&[pixel[2], pixel[1], pixel[0], 0xFF]);
        }
        let image = image::RgbaImage::from_raw(width, height, rgba)
            .ok_or("paint buffer does not match the frame size")?;
        let mut out = BufWriter::new(std::fs::File::create(path)?);
        image::DynamicImage::ImageRgba8(image).write_to(&mut out, image::ImageFormat::Png)?;
        out.flush()?;
        Ok(std::fs::metadata(path)?.len())
    }

    /// CEF's macOS helper sandbox only allows reads inside the browser process's
    /// app bundle, so an unbundled probe cannot paint.
    fn warn_if_not_bundled() {
        let bundled = std::env::current_exe()
            .ok()
            .and_then(|exe| exe.parent().map(Path::to_path_buf))
            .is_some_and(|dir| {
                dir.ancestors()
                    .any(|part| part.extension().is_some_and(|ext| ext == "app"))
            });
        if !bundled {
            eprintln!(
                "osr_probe: warning: this executable is not inside a .app bundle; \
                 CEF's macOS sandbox will block the helpers from loading the framework. \
                 See the module docs for the bundling recipe."
            );
        }
    }

    struct Options {
        framework: PathBuf,
        helper: PathBuf,
        resources: Option<PathBuf>,
        url: String,
        out: PathBuf,
        width: i32,
        height: i32,
        scale: f64,
        ax: bool,
    }

    impl Options {
        fn parse(
            args: impl Iterator<Item = std::ffi::OsString>,
        ) -> Result<Option<Self>, Box<dyn std::error::Error>> {
            let args = args.collect::<Vec<_>>();
            let mut framework = None;
            let mut helper = None;
            let mut resources = None;
            let mut url = None;
            let mut out = None;
            let mut width = 1280;
            let mut height = 800;
            let mut scale = 1.0;
            let mut ax = false;
            let mut index = 0;
            while index < args.len() {
                let flag = args[index].to_string_lossy().into_owned();
                index += 1;
                if flag == "--help" || flag == "-h" {
                    return Ok(None);
                }
                if flag == "--ax" {
                    ax = true;
                    continue;
                }
                // CEF reads the process argv, so unhandled `--switch` tokens are
                // already forwarded; only the probe's own flags need parsing.
                if !matches!(
                    flag.as_str(),
                    "--framework"
                        | "--helper"
                        | "--resources"
                        | "--url"
                        | "--out"
                        | "--width"
                        | "--height"
                        | "--scale"
                ) {
                    if flag.starts_with("--") {
                        println!("osr_probe: passing Chromium switch {flag} through to CEF");
                        continue;
                    }
                    return Err(format!("unknown argument: {flag}").into());
                }
                let value = args
                    .get(index)
                    .ok_or_else(|| format!("{flag} requires a value"))?
                    .to_string_lossy()
                    .into_owned();
                index += 1;
                match flag.as_str() {
                    "--framework" => framework = Some(PathBuf::from(value)),
                    "--helper" => helper = Some(PathBuf::from(value)),
                    "--resources" => resources = Some(PathBuf::from(value)),
                    "--url" => url = Some(value),
                    "--out" => out = Some(PathBuf::from(value)),
                    "--width" => width = value.parse()?,
                    "--height" => height = value.parse()?,
                    "--scale" => scale = value.parse()?,
                    _ => unreachable!("known flags are matched above"),
                }
            }
            Ok(Some(Self {
                framework: framework.ok_or("--framework is required")?,
                helper: helper.ok_or("--helper is required")?,
                resources,
                url: url.ok_or("--url is required")?,
                out: out.ok_or("--out is required")?,
                width,
                height,
                scale,
                ax,
            }))
        }
    }

    fn print_usage() {
        println!(
            "usage: osr_probe --framework PATH --helper PATH --url URL --out PNG \
             [--resources PATH] [--width N] [--height N] [--scale N]"
        );
        println!("  defaults: --width 1280 --height 800 --scale 1.0");
        println!("  --resources defaults to <framework>/Resources");
        println!("  sets CRAB_CEF_OSR=1 for this process");
        println!("  --ax enables accessibility after paint and prints tree summaries");
        println!("  other --switch arguments are passed through to CEF");
    }
}
