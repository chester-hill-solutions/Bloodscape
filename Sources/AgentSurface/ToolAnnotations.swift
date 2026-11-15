import Foundation

/// The hint fields `tools/list` may carry per tool, **derived and never authored**.
///
/// A host acts on these. `readOnlyHint: true` is what lets a client run a tool without asking the
/// person; `destructiveHint: false` is what lets it skip a confirmation it would otherwise show. A
/// wrong hint is therefore worse than a missing one, and two rules follow from that.
///
/// **The hint comes from the authority, not from the description.** `readOnlyHint` is true exactly
/// when the policy engine would admit the call under a read capability, so the hint and the
/// enforcement cannot disagree — this reads `PolicyEngine`'s own table rather than keeping a second
/// list. Authoring annotations per tool would create a second source of truth for the same fact,
/// which is the kind of duplication that survives review because both copies look reasonable.
///
/// **`run` is never read-only, whatever the table says.** Its capability is deliberately the weakest
/// (`read:sidebar`) because the composite's own reach is its steps', each judged separately before
/// dispatch. A client that saw `readOnlyHint: true` there would skip the approval its steps need —
/// the annotation would grant what the capability model carefully withholds.
public struct ToolAnnotations: Equatable, Sendable {
    public var readOnlyHint: Bool
    public var destructiveHint: Bool
    public var idempotentHint: Bool
    /// Whether the tool can reach the open world — a network fetch, or a composite whose steps can.
    /// Reads of an already-loaded page are not open-world; `open_tab` and `navigate` are, and `run`
    /// can be because its steps are judged individually.
    public var openWorldHint: Bool

    /// Tools that remove something from the workspace. All are undoable — `close_tab` archives
    /// rather than deletes, and `close_split` archives the pane — so this hint is about *removal*,
    /// not about irreversibility. A client that shows one extra confirmation is cheaper than a client
    /// that silently loses a tab.
    static let destructiveTools: Set<String> = ["close_tab", "close_tabs", "close_split"]

    /// See the type's comment: the composite's reach is its steps'.
    static let neverReadOnly: Set<String> = ["run"]

    /// The tools that can cause a fetch or otherwise reach beyond the browser's own state.
    static let openWorldTools: Set<String> = ["open_tab", "navigate", "run"]

    /// The capabilities a call cannot change anything by holding.
    static let readingCapabilities: Set<SessionGrant.Capability> = [.readSidebar, .readPage]

    /// The hints for a tool, or `nil` when the catalogue and the policy table disagree.
    ///
    /// `nil` is deliberate and is not a fallback to defaults: emitting nothing makes a client apply
    /// the protocol's own defaults (`readOnlyHint: false`, `destructiveHint: true`), which is the
    /// correct answer for "this build does not know". A test asserts the `nil` case never happens,
    /// so a new tool without a capability mapping fails the build rather than shipping unannotated.
    public static func derive(for tool: String) -> ToolAnnotations? {
        guard let capability = PolicyEngine.capability(forTool: tool) else { return nil }
        let readOnly = readingCapabilities.contains(capability) && !neverReadOnly.contains(tool)
        return ToolAnnotations(
            readOnlyHint: readOnly,
            destructiveHint: destructiveTools.contains(tool),
            // Repeating a read changes nothing. Repeating an action can, even when it usually does
            // not — a second click is a second click — so nothing here claims otherwise.
            idempotentHint: readOnly,
            openWorldHint: openWorldTools.contains(tool)
        )
    }
}
