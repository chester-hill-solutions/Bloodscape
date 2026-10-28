import Foundation
import os

/// The app's one logging facade.
///
/// **No page-derived value may be logged.** A page authors its own title, URL, favicon and text, and
/// those values are attacker-controlled; a structured log is copied, tailed, attached to a bug report
/// and read by tooling, so it is the wrong place to accumulate them. Log the event, the app ID, the
/// count or the error code instead. Argument digests belong in the audit log (`AuditLog`), not here.
///
/// The categories are deliberately few. A category is a place a person looks when something breaks,
/// not a taxonomy to maintain:
///
/// | Category | Answers |
/// |---|---|
/// | `launch` | did the app start, and with which surfaces enabled? |
/// | `engine` | did a tab or a load fail? |
/// | `workspace` | did state save, migrate or recover? |
/// | `agent` | did a listener or a session open, and did it end? |
/// | `policy` | was a call denied? |
/// | `update` | did the update check run, and what did it say? |
///
/// `Logger` redacts dynamic values by default. Every call site marks a value `.public` only when it
/// is an app-owned identifier, count, boolean, enum name or version — never a page value. The
/// convention is enforced in review; `scripts/check-log-hygiene.sh` catches the common regressions.
public enum AppLog {

    /// Stable subsystem; a log stream outlives one version of the app.
    public static let subsystem = "com.chesterhillsolutions.crabscape"

    public enum Category: String, CaseIterable, Sendable {
        case launch
        case engine
        case workspace
        case agent
        case policy
        case update

        fileprivate var logger: Logger {
            Logger(subsystem: AppLog.subsystem, category: rawValue)
        }
    }

    public static let launch = Category.launch.logger
    public static let engine = Category.engine.logger
    public static let workspace = Category.workspace.logger
    public static let agent = Category.agent.logger
    public static let policy = Category.policy.logger
    public static let update = Category.update.logger
}
