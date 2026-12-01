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
//!
//! `--ime TEXT` runs the OSR-4 composition proof instead of a plain paint: the
//! probe opens a page with `<input id="i">`, focuses it with a view-DIP click,
//! sends the text through `ImeCommitText` (a single UTF-16 commit, so astral
//! scalars survive), waits for the page to repaint and writes that PNG.
//! `--ime-width N` first composes the first `N` characters as a preedit with
//! `ImeSetComposition`, which is the call that makes CEF report a composition
//! range for a candidate window.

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
        AxTreeUpdate, BrowserId, CefError, CefPaths, CefRuntime, ProfileSpec, SafeStoragePolicy,
    };
    use crab_cef::{OsrFrame, OsrMouseButton, OsrViewport};
    use std::io::{BufWriter, Write};
    use std::path::{Path, PathBuf};
    use std::time::{Duration, Instant};

    /// Upper bound for "CEF painted a non-blank frame".
    const FRAME_DEADLINE: Duration = Duration::from_secs(20);
    /// Upper bound for a clean CEF shutdown after the capture attempt.
    const SHUTDOWN_DEADLINE: Duration = Duration::from_secs(10);
    /// Wait after enabling accessibility for the first tree payloads.
    const AX_DEADLINE: Duration = Duration::from_secs(5);
    /// Wait for the repaint a commit or a composition causes.
    const IME_PAINT_DEADLINE: Duration = Duration::from_secs(10);
    /// Wait for CEF's first composition-range report after a preedit.
    const IME_RANGE_DEADLINE: Duration = Duration::from_secs(3);
    /// Summaries printed by `--ax`.
    const AX_MAX_CHANGES: usize = 3;
    /// Where the probe's input sits in the page, in view DIP.
    const IME_INPUT: (i32, i32) = (40, 40);
    const IME_INPUT_SIZE: (i32, i32) = (420, 56);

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
        let url = match options.url.clone() {
            Some(url) => url,
            // `--ime` supplies the page it focuses, so `--url` is optional there.
            None => ime_page(),
        };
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
            viewport.width, viewport.height, viewport.device_scale, url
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
        let captured = drive(&mut runtime, viewport, &url, deadline);
        let frame_elapsed = started.elapsed();
        // The composition proof runs on the browser the first paint came from,
        // and is kept even when it fails so CEF can still shut down cleanly.
        let ime_report = match captured.as_ref() {
            Ok((browser, first)) => options.ime.as_ref().map_or(Ok(None), |text| {
                ime_round(&mut runtime, *browser, text, options.ime_width, first).map(Some)
            }),
            Err(_) => Ok(None),
        };
        // Accessibility is opt-in and only started once the page has painted,
        // so the capture reflects the loaded document rather than startup.
        let ax = match captured.as_ref() {
            Ok((browser, _)) if options.ax => Some(capture_ax(&mut runtime, *browser)),
            _ => None,
        };
        let shutdown = shutdown(&mut runtime);
        // Keep the evidence: a captured frame is written even if CEF's shutdown
        // is slow, so a teardown failure never hides a successful paint.
        let (_browser, first) = captured?;
        let (frame, ime_report) = match ime_report? {
            Some(report) => (report.frame.clone(), Some(report)),
            None => (first, None),
        };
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
        if let Some(report) = ime_report {
            println!(
                "osr_probe: ime committed_units={} preedit={:?} changed_pixels={}",
                report.committed_units, report.preedit, report.changed_pixels
            );
            if let Some(range) = &report.range {
                print_range(range);
            } else {
                println!("osr_probe: ime range=none (no preedit was requested)");
            }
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

    /// The evidence one `--ime` round produced.
    struct ImeReport {
        frame: OsrFrame,
        committed_units: u32,
        preedit: Option<String>,
        range: Option<crab_cef::OsrImeRange>,
        changed_pixels: usize,
    }

    /// Focus the page's input, optionally compose a preedit, commit `text`, and
    /// wait for the repaint that shows it.
    ///
    /// This is the OSR-4 CEF proof without Rune: one `ImeCommitText` call
    /// carries the whole string, astral scalars included. The frame is the
    /// settled paint after the commit, and `changed_pixels` compares it with
    /// the frame the focused input painted before the commit, so a commit CEF
    /// silently dropped fails the probe instead of writing a pretty PNG.
    fn ime_round(
        runtime: &mut CefRuntime,
        browser: BrowserId,
        text: &str,
        preedit_chars: usize,
        first: &OsrFrame,
    ) -> Result<ImeReport, Box<dyn std::error::Error>> {
        runtime.osr_focus(browser, true)?;
        // Let the focus land before the click, as a person's would.
        settle_pumps(runtime, 120)?;
        let point = (IME_INPUT.0 + 24, IME_INPUT.1 + IME_INPUT_SIZE.1 / 2);
        runtime.osr_mouse_move(
            browser,
            crab_cef::OsrMouseEvent::new(point.0, point.1),
            false,
        )?;
        let press = crab_cef::OsrMouseEvent::new(point.0, point.1)
            .with_modifiers(crab_cef::osr::modifiers::LEFT_BUTTON);
        runtime.osr_mouse_click(browser, press, OsrMouseButton::Left, false, 1)?;
        runtime.osr_mouse_click(
            browser,
            crab_cef::OsrMouseEvent::new(point.0, point.1),
            OsrMouseButton::Left,
            true,
            1,
        )?;
        println!("osr_probe: ime click at {point:?} (view DIP)");
        let before = settled_frame(
            runtime,
            browser,
            Instant::now() + Duration::from_secs(3),
            Duration::from_millis(60),
        )?
        .unwrap_or_else(|| first.clone());

        let mut preedit = None;
        let mut range = None;
        if preedit_chars > 0 {
            let partial: String = text.chars().take(preedit_chars).collect();
            let units = crab_cef::osr::utf16_units(&partial);
            runtime.osr_ime_set_composition(browser, &partial, units, units)?;
            println!(
                "osr_probe: ime preedit chars={} units={units}",
                partial.chars().count()
            );
            let range_deadline = Instant::now() + IME_RANGE_DEADLINE;
            while Instant::now() < range_deadline {
                pump(runtime)?;
                if let Some(found) = runtime.osr_ime_range(browser) {
                    range = Some(found);
                    break;
                }
            }
            // The preedit's own paint is not the capture; the commit follows.
            let _ = settled_frame(
                runtime,
                browser,
                Instant::now() + Duration::from_secs(2),
                Duration::from_millis(60),
            )?;
            preedit = Some(partial);
        }

        // Drain anything painted before the commit so the capture is the
        // commit's paint, then take the newest frame after it.
        while runtime.take_frame(browser).is_some() {}
        runtime.osr_ime_commit_text(browser, text)?;
        let after = settled_frame(
            runtime,
            browser,
            Instant::now() + IME_PAINT_DEADLINE,
            Duration::from_millis(150),
        )?
        .ok_or("CEF did not repaint after ImeCommitText within 10s")?;
        let changed_pixels = changed_pixels(&before, &after);
        if changed_pixels == 0 {
            return Err(
                "ImeCommitText produced no visible change: the page did not take the text".into(),
            );
        }
        Ok(ImeReport {
            frame: after,
            committed_units: crab_cef::osr::utf16_units(text),
            preedit,
            range,
            changed_pixels,
        })
    }

    /// Pump for a fixed time without looking at frames.
    fn settle_pumps(
        runtime: &mut CefRuntime,
        millis: u64,
    ) -> Result<(), Box<dyn std::error::Error>> {
        let until = Instant::now() + Duration::from_millis(millis);
        while Instant::now() < until {
            pump(runtime)?;
        }
        Ok(())
    }

    /// The newest frame that arrives before `deadline`, then `settle` of quiet
    /// after the last one, so a newer paint can replace an earlier one.
    fn settled_frame(
        runtime: &mut CefRuntime,
        browser: BrowserId,
        deadline: Instant,
        settle: Duration,
    ) -> Result<Option<OsrFrame>, Box<dyn std::error::Error>> {
        let mut latest: Option<OsrFrame> = None;
        let mut quiet_until: Option<Instant> = None;
        loop {
            pump(runtime)?;
            if let Some(frame) = runtime.take_frame(browser) {
                latest = Some(frame);
                quiet_until = Some(Instant::now() + settle);
                continue;
            }
            match quiet_until {
                Some(until) if Instant::now() >= until => return Ok(latest),
                Some(_) => {}
                None if Instant::now() >= deadline => return Ok(None),
                None => {}
            }
        }
    }

    /// Pixels (BGRA groups) that differ between two same-sized frames.
    fn changed_pixels(before: &OsrFrame, after: &OsrFrame) -> usize {
        if before.width != after.width || before.height != after.height {
            return usize::MAX;
        }
        before
            .bgra
            .chunks_exact(4)
            .zip(after.bgra.chunks_exact(4))
            .filter(|(before, after)| before != after)
            .count()
    }

    fn print_range(range: &crab_cef::OsrImeRange) {
        println!(
            "osr_probe: ime range selected={:?} bounds={}",
            range.selected,
            range.character_bounds.len()
        );
        if let Some(caret) = range.caret_rect() {
            println!(
                "osr_probe: ime caret=({}, {}) {}x{} (view DIP)",
                caret.x, caret.y, caret.width, caret.height
            );
        }
        for (index, rect) in range.character_bounds.iter().take(8).enumerate() {
            println!(
                "osr_probe: ime bound {index}=({}, {}) {}x{}",
                rect.x, rect.y, rect.width, rect.height
            );
        }
    }

    /// The page `--ime` focuses: one large text input at a known view point.
    fn ime_page() -> String {
        let html = concat!(
            "<!doctype html><meta charset=utf-8>",
            "<body style=\"margin:0;background:#fff\">",
            "<input id=i style=\"position:absolute;",
            "left:40px;top:40px;width:420px;height:56px;",
            "font:32px -apple-system,Helvetica;padding:8px;border:2px solid #333\">"
        );
        let mut url = String::from("data:text/html;charset=utf-8,");
        for byte in html.bytes() {
            if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
                url.push(byte as char);
            } else {
                use std::fmt::Write;
                let _ = write!(url, "%{byte:02X}");
            }
        }
        url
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
    ) -> Result<Vec<AxTreeUpdate>, Box<dyn std::error::Error>> {
        runtime.enable_accessibility(browser)?;
        println!(
            "osr_probe: ax enabled browser_id={} state=ENABLED (windowless TreeOnly)",
            browser.0
        );
        let deadline = Instant::now() + AX_DEADLINE;
        let mut updates = Vec::new();
        while updates.len() < AX_MAX_CHANGES && Instant::now() < deadline {
            pump(runtime)?;
            updates.extend(
                runtime
                    .take_accessibility_updates(Some(browser))
                    .into_iter()
                    .map(|(_, update)| update),
            );
        }
        updates.truncate(AX_MAX_CHANGES);
        let locations = runtime.take_accessibility_locations(Some(browser));
        println!(
            "osr_probe: ax location payloads={} changes={}",
            locations.len(),
            locations
                .iter()
                .map(|(_, changes)| changes.len())
                .sum::<usize>()
        );
        if updates.is_empty() {
            return Err(format!(
                "CEF delivered no accessibility tree update within {}s \
                 (handler requested, state ENABLED)",
                AX_DEADLINE.as_secs()
            )
            .into());
        }
        Ok(updates)
    }

    fn print_ax(updates: &[AxTreeUpdate]) {
        println!("osr_probe: ax updates={}", updates.len());
        for (index, update) in updates.iter().enumerate() {
            println!(
                "osr_probe: ax update {} ax_tree_id={:?} root_id={:?} clear={:?} nodes={} truncated={} url={:?}",
                index + 1,
                update.ax_tree_id,
                update.root_id,
                update.node_id_to_clear,
                update.nodes.len(),
                update.truncated,
                update.tree_data.as_ref().and_then(|data| data.url.as_deref()),
            );
            for node in update.nodes.iter().take(8) {
                println!(
                    "osr_probe: ax node id={} role={} name={:?} children={} states={:?} actions={:?} bounds={:?}",
                    node.id,
                    node.role,
                    node.attribute("name"),
                    node.child_ids.len(),
                    node.states,
                    node.actions,
                    node.bounds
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
        url: Option<String>,
        out: PathBuf,
        width: i32,
        height: i32,
        scale: f64,
        ax: bool,
        ime: Option<String>,
        ime_width: usize,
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
            let mut ime = None;
            let mut ime_width = 0;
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
                        | "--ime"
                        | "--ime-width"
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
                    "--ime" => ime = Some(value),
                    "--ime-width" => ime_width = value.parse()?,
                    _ => unreachable!("known flags are matched above"),
                }
            }
            if url.is_none() && ime.is_none() {
                return Err("--url is required unless --ime supplies the page".into());
            }
            if ime.as_deref() == Some("") {
                return Err("--ime requires non-empty text".into());
            }
            Ok(Some(Self {
                framework: framework.ok_or("--framework is required")?,
                helper: helper.ok_or("--helper is required")?,
                resources,
                url,
                out: out.ok_or("--out is required")?,
                width,
                height,
                scale,
                ax,
                ime,
                ime_width,
            }))
        }
    }

    fn print_usage() {
        println!(
            "usage: osr_probe --framework PATH --helper PATH --out PNG \
             [--url URL] [--resources PATH] [--width N] [--height N] [--scale N] \
             [--ime TEXT] [--ime-width N]"
        );
        println!("  defaults: --width 1280 --height 800 --scale 1.0");
        println!("  --resources defaults to <framework>/Resources");
        println!("  --url is required unless --ime supplies the input page");
        println!("  sets CRAB_CEF_OSR=1 for this process");
        println!("  --ax enables accessibility after paint and prints tree summaries");
        println!(
            "  --ime TEXT focuses <input id=i>, commits TEXT with ImeCommitText \
             (one UTF-16 call) and writes the repaint"
        );
        println!("  --ime-width N composes the first N characters as a preedit first");
        println!("  other --switch arguments are passed through to CEF");
    }
}
