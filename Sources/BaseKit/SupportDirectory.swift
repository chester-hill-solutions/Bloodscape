import Foundation

/// Where the app reads and writes everything it persists, and the environment opt-in that
/// relocates it for one launch.
///
/// **This is not a product feature.** Nothing in the shipped app sets `CRAB_SUPPORT_DIR`, and the
/// product always uses the real `~/Library/Application Support/crab-browser`. It exists so that a
/// *risky check* can run against a throwaway directory instead of the person's actual workspace:
/// the schema v3→v4 migration against a copy of a real v3 file, a corrupt-file launch, a
/// fresh-state launch, the rendering of the `.column` arrangement. The risk table promises those
/// checks never touch the original — and until now there was no way to point somewhere else, so
/// the "copy" was made by hand-editing the whole workspace.
///
/// Resolved in **one** place (`resolved`), and every consumer takes its path from there: the
/// workspace, history, downloads and settings files, the engine's cache root, the audit log, the
/// socket and the agent-surface discovery file all hang off this one directory. A launch that read
/// its settings from a scratch directory but wrote its history to the real one would be worse than
/// no override at all, so there is deliberately no per-file override and none that moves only the
/// cache root.
public enum SupportDirectory {

    /// The variable's name. `CRAB_*` like its siblings (`CRAB_CDP`, `CRAB_AGENT_HTTP`); `_DIR`
    /// because a directory is what it is, unlike the two booleans.
    public static let variable = "CRAB_SUPPORT_DIR"

    /// The real directory: the product's one and only location.
    ///
    /// A plain path computation rather than an actor-bound value, because the CEF configuration is
    /// built *before* the app is running and reads this from a nonisolated context.
    public static var realDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("crab-browser", isDirectory: true)
    }

    /// What this launch actually uses, resolved **once** and shared by the app and by `crab-mcp`
    /// (which has no composition root of its own, so a client looks where the browser wrote).
    ///
    /// A `let` rather than a `var`: the decision is a fact about the process, and re-deciding it on
    /// every access would re-create the directory and re-print any refusal on every call.
    public static let resolved: URL = resolve(realDirectory: realDirectory).directory

    /// The outcome of resolving the opt-in.
    public enum Resolution: Sendable, Equatable {
        /// The real directory. Either nothing was asked for, or the request was refused — and a
        /// refusal is reported on stderr (see ``resolve``).
        case real(URL)
        /// A directory the environment named, which exists and is writable.
        case scratch(URL)

        /// The chosen directory, whichever case it is — the only thing the app needs.
        public var directory: URL {
            switch self {
            case .real(let url), .scratch(let url): url
            }
        }

        public var isScratch: Bool {
            if case .scratch = self { true } else { false }
        }
    }

    /// Resolve `CRAB_SUPPORT_DIR` into the directory this launch should use.
    ///
    /// **Fail closed, and loudly.** Every unusable value leaves the app on the real directory — the
    /// same "a typo must never be the thing that changes the safety posture" rule `CRAB_CDP` and
    /// `CRAB_AGENT_HTTP` follow — but this one *says so* when it refuses, and the difference is
    /// deliberate. Those two are silent by design because their safe state is also their visible
    /// state (an off switch is off, and the person can see it). Here the safe state and the
    /// requested state have the **same shape**: the app runs, everything works, and the only
    /// difference is *which directory it is quietly writing to*. Somebody who pointed at a scratch
    /// copy, was refused, and got no message would run a destructive check against their own
    /// workspace believing it was a throwaway. So a refusal always writes one line to stderr.
    ///
    /// A refusal is: present but empty, not an absolute path, naming the real directory itself, or
    /// a path that cannot be created and written. Absent is **not** a refusal — nothing was asked
    /// for, so there is nothing to report.
    ///
    /// Pure and injectable so it can be tested without ever touching the real directory:
    /// `createDirectory` performs the only side effect, and `warn` is where a refusal is reported.
    /// Both are parameters precisely so a test can drive the success and failure paths
    /// deterministically.
    ///
    /// - Parameters:
    ///   - environment: injectable for tests; defaults to the process environment.
    ///   - realDirectory: the directory to fall back to, and the one value a scratch path may not
    ///     name (see below).
    ///   - variable: injectable so the rule can be tested without spelling the literal twice.
    ///   - createDirectory: ensures the scratch directory exists and is writable, throwing
    ///     otherwise.
    ///   - warn: reports a refusal. Defaults to one line on stderr.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        realDirectory: URL,
        variable: String = SupportDirectory.variable,
        createDirectory: (URL) throws -> Void = { url in
            // Idempotent for a directory that is already there, and a throw when the path is a
            // *file* — so a path that happens to be a file is refused here rather than discovered
            // at the first write, far from the cause.
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            guard FileManager.default.isWritableFile(atPath: url.path) else {
                throw CocoaError(.fileWriteNoPermission)
            }
        },
        warn: (String) -> Void = { message in
            FileHandle.standardError.write(Data("crab support directory: \(message)\n".utf8))
        }
    ) -> Resolution {
        // Absent is the default and needs no message. Present-but-blank *is* a refusal: the shell
        // spelling `CRAB_SUPPORT_DIR= app` looks like it pointed somewhere, and the trace is what
        // stops that belief surviving the launch.
        guard let rawValue = environment[variable] else {
            return .real(realDirectory)
        }
        let raw = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            warn("\(variable) is set but empty; using \(realDirectory.path) instead.")
            return .real(realDirectory)
        }

        // An absolute path or nothing. A relative path would resolve against the process's working
        // directory — for a bundled app that is `/`, not the shell that launched it — so "scratch"
        // would land somewhere the person never chose. `~` is refused with it, because expanding it
        // here would make the value mean two different things depending on who reads it.
        guard raw.hasPrefix("/") else {
            warn("\(variable)='\(raw)' is not an absolute path; using \(realDirectory.path) instead.")
            return .real(realDirectory)
        }

        let scratch = URL(fileURLWithPath: raw, isDirectory: true)

        // Naming the real directory is refused even though it is a perfectly good absolute path:
        // the whole point is that the check must not run against the original, and a value that
        // *is* the original would silently do exactly that while looking like a scratch launch.
        if scratch.standardizedFileURL.path == realDirectory.standardizedFileURL.path {
            warn("\(variable) names the real support directory (\(realDirectory.path)); "
                + "using it, but this is not a scratch launch.")
            return .real(realDirectory)
        }

        do {
            try createDirectory(scratch)
        } catch {
            warn("\(variable)='\(raw)' could not be created or written (\(error)); "
                + "using \(realDirectory.path) instead.")
            return .real(realDirectory)
        }

        return .scratch(scratch)
    }
}
