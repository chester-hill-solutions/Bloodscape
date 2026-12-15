//! Command-line and environment configuration for the native browser app.
//!
//! This module is intentionally independent of CEF initialization so help and
//! version requests can finish before native framework loading begins.

use crab_cef::runtime::SafeStoragePolicy;
use std::env;
use std::ffi::OsString;
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AgentMode {
    ReadOnly,
    Journey,
    Interaction,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct LaunchConfig {
    pub support_dir: PathBuf,
    pub start_url: String,
    pub framework: PathBuf,
    pub helper: PathBuf,
    pub safe_storage: SafeStoragePolicy,
    pub profiles: bool,
    pub private_profiles: bool,
    pub agent_mode: Option<AgentMode>,
    pub fake_media: bool,
    pub components: bool,
    /// Run the shared `BrowserCore` journey once through the CEF adapter.
    /// Open the local shell-control socket so the shell can be driven unfocused.
    pub agent_ui: bool,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Command {
    Run(LaunchConfig),
    Help,
    Version,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ConfigError(pub String);

impl std::fmt::Display for ConfigError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for ConfigError {}

impl Command {
    /// Parse the full process argument vector, including argv[0].
    pub fn parse_from<I>(args: I) -> Result<Self, ConfigError>
    where
        I: IntoIterator<Item = OsString>,
    {
        let args = args.into_iter().skip(1).collect::<Vec<_>>();
        if args
            .iter()
            .any(|argument| argument == "--help" || argument == "-h")
        {
            return Ok(Self::Help);
        }
        if args
            .iter()
            .any(|argument| argument == "--version" || argument == "-V")
        {
            return Ok(Self::Version);
        }

        let mut support_dir = env::var_os("CRAB_RUST_SUPPORT").map(PathBuf::from);
        let mut start_url = env::var("CRAB_RUST_URL").ok();
        let mut framework = env::var_os("CRAB_RUST_CEF_FRAMEWORK").map(PathBuf::from);
        let mut helper = env::var_os("CRAB_RUST_CEF_HELPER").map(PathBuf::from);
        let mut disposable = env::var("CRAB_RUST_DISPOSABLE").as_deref() == Ok("1");
        let mut profiles = env::var("CRAB_RUST_PROFILE_PREVIEW").as_deref() == Ok("1");
        let mut private_profiles =
            env::var("CRAB_RUST_PRIVATE_PROFILE_PREVIEW").as_deref() == Ok("1");
        let mut agent_mode = None;
        for (enabled, mode) in [
            (
                env::var("CRAB_RUST_AGENT_READ").as_deref() == Ok("1"),
                AgentMode::ReadOnly,
            ),
            (
                env::var("CRAB_RUST_AGENT_JOURNEY").as_deref() == Ok("1"),
                AgentMode::Journey,
            ),
            (
                env::var("CRAB_RUST_AGENT_INTERACTION").as_deref() == Ok("1"),
                AgentMode::Interaction,
            ),
        ] {
            if enabled {
                set_agent_mode(&mut agent_mode, mode)?;
            }
        }
        let mut fake_media = env::var("CRAB_RUST_FAKE_MEDIA").as_deref() == Ok("1");
        let mut components = env::var("CRAB_RUST_COMPONENTS").as_deref() == Ok("1");
        let mut agent_ui = env::var("CRAB_RUST_AGENT_UI").as_deref() == Ok("1");

        let mut args = args.into_iter().peekable();
        while let Some(argument) = args.next() {
            if argument == "--disposable" {
                disposable = true;
            } else if argument == "--profiles" {
                profiles = true;
            } else if argument == "--private-profiles" {
                private_profiles = true;
                profiles = true;
            } else if argument == "--agent-read" {
                set_agent_mode(&mut agent_mode, AgentMode::ReadOnly)?;
            } else if argument == "--agent-journey" {
                set_agent_mode(&mut agent_mode, AgentMode::Journey)?;
            } else if argument == "--agent-interaction" {
                set_agent_mode(&mut agent_mode, AgentMode::Interaction)?;
            } else if argument == "--fake-media" {
                fake_media = true;
            } else if argument == "--components" {
                components = true;
            } else if argument == "--agent-ui" {
                agent_ui = true;
            } else if argument == "--support-dir" {
                support_dir = Some(PathBuf::from(next_value(&mut args, "--support-dir")?));
            } else if argument == "--url" || argument == "--start-url" {
                start_url = Some(
                    next_value(&mut args, argument.to_string_lossy().as_ref())?
                        .to_string_lossy()
                        .into_owned(),
                );
            } else if argument == "--cef-framework" {
                framework = Some(PathBuf::from(next_value(&mut args, "--cef-framework")?));
            } else if argument == "--cef-helper" {
                helper = Some(PathBuf::from(next_value(&mut args, "--cef-helper")?));
            } else {
                return Err(ConfigError(format!(
                    "unknown option: {}\n\n{}",
                    argument.to_string_lossy(),
                    HELP
                )));
            }
        }
        // No explicit choice: every launch offers the read-only endpoint over
        // the dedicated agent profile. Journey and Interaction stay explicit
        // per-session upgrades.
        let agent_mode = Some(agent_mode.unwrap_or(AgentMode::ReadOnly));

        let framework = framework
            .or_else(|| bundle_framework(&env::current_exe().ok()?))
            .ok_or_else(|| {
                ConfigError(
                    "CEF framework path is unavailable outside an app bundle; pass --cef-framework"
                        .into(),
                )
            })?;
        let helper = helper
            .or_else(|| bundle_helper(&env::current_exe().ok()?))
            .ok_or_else(|| {
                ConfigError(
                    "CEF helper path is unavailable outside an app bundle; pass --cef-helper"
                        .into(),
                )
            })?;
        let support_dir = support_dir.unwrap_or_else(|| default_support_dir(disposable));

        Ok(Self::Run(LaunchConfig {
            support_dir,
            start_url: start_url.unwrap_or_else(|| "about:blank".into()),
            framework,
            helper,
            safe_storage: if disposable {
                SafeStoragePolicy::DisposableMockKeychain
            } else {
                SafeStoragePolicy::SystemKeychain
            },
            profiles,
            private_profiles,
            agent_mode,
            fake_media,
            components,
            agent_ui,
        }))
    }
}

fn next_value<I>(args: &mut std::iter::Peekable<I>, option: &str) -> Result<OsString, ConfigError>
where
    I: Iterator<Item = OsString>,
{
    args.next()
        .ok_or_else(|| ConfigError(format!("{option} requires a value")))
}

fn set_agent_mode(
    current: &mut Option<AgentMode>,
    requested: AgentMode,
) -> Result<(), ConfigError> {
    match current {
        Some(existing) if *existing != requested => Err(ConfigError(
            "read-only, journey, and interaction agent modes are mutually exclusive".into(),
        )),
        _ => {
            *current = Some(requested);
            Ok(())
        }
    }
}

fn default_support_dir(disposable: bool) -> PathBuf {
    let app_directory = if disposable {
        "CrabScape Rust Disposable"
    } else {
        "CrabScape Rust"
    };
    env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("."))
        .join("Library/Application Support")
        .join(app_directory)
}

fn bundle_contents(executable: &Path) -> Option<PathBuf> {
    let macos = executable.parent()?;
    (macos.file_name()? == "MacOS").then(|| macos.parent().map(Path::to_path_buf))?
}

fn bundle_framework(executable: &Path) -> Option<PathBuf> {
    Some(bundle_contents(executable)?.join("Frameworks/Chromium Embedded Framework.framework"))
}

fn bundle_helper(executable: &Path) -> Option<PathBuf> {
    Some(
        bundle_contents(executable)?
            .join("Frameworks/CrabScape Helper.app/Contents/MacOS/CrabScape Helper"),
    )
}

pub const HELP: &str = "CrabScape\n\n\
Usage: crabscape [options]\n\n\
Options:\n\
  --url URL                 Start at URL (default: about:blank)\n\
  --support-dir PATH        Use a separate Rust support directory\n\
  --cef-framework PATH      Override the bundled CEF framework\n\
  --cef-helper PATH         Override the bundled CEF helper\n\
  --profiles                Accepted as a no-op; profiles are always enabled\n\
  --private-profiles        Open a session-only private space at launch\n\
  --agent-read              Enable the read-only agent endpoint\n\
  --agent-journey           Enable the owned-tab agent mode\n\
  --agent-interaction       Enable bounded own-tab page interaction\n\
  --fake-media              Use disposable fake media devices\n\
  --components              Open the component kit page\n\
  --agent-ui                Open the local shell-control socket (unfocused control)\n\
  --disposable              Use Chromium's mock keychain for disposable data\n\
  -h, --help                Print help before loading CEF\n\
  -V, --version             Print version before loading CEF\n";

pub fn version_text() -> String {
    format!("crabscape {}", env!("CARGO_PKG_VERSION"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(values: &[&str]) -> Vec<OsString> {
        values.iter().map(OsString::from).collect()
    }

    #[test]
    fn help_and_version_return_before_native_paths_are_resolved() {
        assert_eq!(
            Command::parse_from(args(&["crabscape", "--help"]).into_iter()).unwrap(),
            Command::Help
        );
        assert_eq!(
            Command::parse_from(args(&["crabscape", "--version"]).into_iter()).unwrap(),
            Command::Version
        );
    }

    #[test]
    fn explicit_disposable_and_combined_profile_agent_flags_are_parsed() {
        let Command::Run(config) = Command::parse_from(
            args(&[
                "crabscape",
                "--disposable",
                "--profiles",
                "--private-profiles",
                "--agent-journey",
                "--support-dir",
                "/tmp/crab-config",
                "--url",
                "about:blank",
                "--cef-framework",
                "/tmp/CEF.framework",
                "--cef-helper",
                "/tmp/helper",
            ])
            .into_iter(),
        )
        .unwrap() else {
            panic!("expected run config")
        };
        assert_eq!(
            config.safe_storage,
            SafeStoragePolicy::DisposableMockKeychain
        );
        assert!(config.profiles && config.private_profiles);
        assert_eq!(config.agent_mode, Some(AgentMode::Journey));
        assert_eq!(config.support_dir, PathBuf::from("/tmp/crab-config"));
    }

    #[test]
    fn normal_launch_uses_keychain_policy_and_separate_rust_support_path() {
        let Command::Run(config) = Command::parse_from(
            args(&[
                "crabscape",
                "--cef-framework",
                "/tmp/CEF.framework",
                "--cef-helper",
                "/tmp/helper",
            ])
            .into_iter(),
        )
        .unwrap() else {
            panic!("expected run config")
        };
        assert_eq!(config.safe_storage, SafeStoragePolicy::SystemKeychain);
        assert!(
            config
                .support_dir
                .ends_with("Library/Application Support/CrabScape Rust")
        );
        assert!(!config.private_profiles);
        assert_eq!(config.agent_mode, Some(AgentMode::ReadOnly));
    }

    #[test]
    fn disposable_mock_keychain_uses_a_distinct_default_support_directory() {
        let Command::Run(normal) = Command::parse_from(
            args(&[
                "crabscape",
                "--cef-framework",
                "/tmp/CEF.framework",
                "--cef-helper",
                "/tmp/helper",
            ])
            .into_iter(),
        )
        .unwrap() else {
            panic!("expected normal config")
        };
        let Command::Run(disposable) = Command::parse_from(
            args(&[
                "crabscape",
                "--disposable",
                "--cef-framework",
                "/tmp/CEF.framework",
                "--cef-helper",
                "/tmp/helper",
            ])
            .into_iter(),
        )
        .unwrap() else {
            panic!("expected disposable config")
        };
        assert_eq!(
            disposable.safe_storage,
            SafeStoragePolicy::DisposableMockKeychain
        );
        // Disposable storage keeps the same always-on read-only offer.
        assert_eq!(normal.agent_mode, Some(AgentMode::ReadOnly));
        assert_eq!(disposable.agent_mode, Some(AgentMode::ReadOnly));
        assert_ne!(normal.support_dir, disposable.support_dir);
        assert!(
            disposable
                .support_dir
                .ends_with("Library/Application Support/CrabScape Rust Disposable")
        );
    }

    #[test]
    fn conflicting_agent_modes_fail_before_startup() {
        assert!(
            Command::parse_from(
                args(&["crabscape", "--agent-read", "--agent-journey"]).into_iter()
            )
            .is_err()
        );
    }
}
