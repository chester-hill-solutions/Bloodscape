import Foundation

/// Transport deadlines include the tool's advertised wait, without leaving ordinary calls parked
/// for minutes. Expiry ends the connection; an unacknowledged write must never be retried blindly.
public enum ToolCallDeadline {
    public static func seconds(tool: String, arguments: [String: String]) -> TimeInterval {
        switch tool {
        case "ask_user", "request_permission":
            return 305 // the browser gives the person five minutes to answer
        case "wait_for_navigation", "wait_for_load_state", "wait_for_selector",
             "wait_for_rows", "wait_for_content_quiet":
            let milliseconds = Int(arguments["timeout_ms"] ?? "") ?? 30_000
            return Double(min(120_000, max(1, milliseconds))) / 1_000 + 5
        case "run":
            // The budget the caller chose for the whole run, plus the same margin the waits get.
            // The fallback mirrors the tool's own default (60 s), so a caller that never named a
            // budget still gets a deadline that covers the run it wrote.
            let milliseconds = Int(arguments["timeout_ms"] ?? "") ?? 60_000
            return Double(min(120_000, max(1, milliseconds))) / 1_000 + 5
        default:
            return 30
        }
    }
}
