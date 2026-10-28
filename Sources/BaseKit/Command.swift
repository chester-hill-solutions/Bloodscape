import Foundation

/// Stable identity for a command.
///
/// String-backed and namespaced (`cmd.newTab`) because these IDs will cross the agent surface
/// as MCP tool names, appear in the audit log, and be referenced by key bindings
/// (`AGENT-SURFACE.md` §2). They must therefore be stable across releases — a rename is a
/// breaking change, not a refactor.
public struct CommandID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

/// A keyboard shortcut, in engine- and framework-neutral terms.
public struct KeyChord: Sendable, Hashable, Codable {
    public struct Modifiers: OptionSet, Sendable, Hashable, Codable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let control = Modifiers(rawValue: 1 << 2)
        public static let option = Modifiers(rawValue: 1 << 3)
    }

    /// A single character (`"t"`), or a named key (`"left"`, `"tab"`, `"return"`).
    public var key: String
    public var modifiers: Modifiers

    public init(_ key: String, _ modifiers: Modifiers) {
        self.key = key
        self.modifiers = modifiers
    }

    /// The macOS convention order: control, option, shift, command.
    public var displayString: String {
        var out = ""
        if modifiers.contains(.control) { out += "⌃" }
        if modifiers.contains(.option) { out += "⌥" }
        if modifiers.contains(.shift) { out += "⇧" }
        if modifiers.contains(.command) { out += "⌘" }
        switch key {
        case "left": out += "←"
        case "right": out += "→"
        case "up": out += "↑"
        case "down": out += "↓"
        case "return": out += "↩"
        case "tab": out += "⇥"
        case "space": out += "␣"
        case "escape": out += "⎋"
        case "delete": out += "⌫"
        default: out += key.uppercased()
        }
        return out
    }
}

/// A parameter a command accepts.
///
/// Declared as data rather than a Swift parameter list because the same declarations become the
/// MCP tool's JSON schema (M4) and the L0 policy surface (M5) — see `AGENT-SURFACE.md` §12.
/// A command with no parameters is directly invocable; one with parameters is only invocable
/// once they are supplied, which is what keeps an agent from calling `openTab` with no URL.
public struct CommandParameter: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case string
        case url
        case boolean
        case integer
        /// A `SidebarItemID` — the narrow, validated form that the agent surface prefers over
        /// free-form selection (§3: address things by stable ID, never by position).
        case sidebarItem
        /// A `SpaceID`.
        case space
        /// A `EngineProfileID`.
        case profile
    }

    public var name: String
    public var kind: Kind
    public var isRequired: Bool
    public var summary: String

    public init(name: String, kind: Kind, isRequired: Bool = true, summary: String = "") {
        self.name = name
        self.kind = kind
        self.isRequired = isRequired
        self.summary = summary
    }
}

/// A precondition for a command being enabled.
///
/// Modelled as an enum rather than a closure so it is **data**: it can be serialised, tested,
/// and — importantly for the agent surface — *explained* ("this needs an active tab") instead of
/// failing opaquely.
public enum CommandRequirement: String, Sendable, Codable, CaseIterable {
    case activeTab
    case canGoBack
    case canGoForward
    case isLoading
    case isNotLoading
    case archiveNotEmpty
    /// While a text field holds the keyboard focus — the omnibox, the find bar, the palette's field.
    ///
    /// A *browser* command whose chord is also a field's editing key has to stand aside, because AppKit gives
    /// the focused field editor the first crack at an editing chord. This is the requirement the catalogue
    /// actually uses (⌘Z/⇧⌘Z). Its positive twin `editableTextFocus` was **deleted** rather than kept for
    /// symmetry: no command wanted it, so its "Needs a text field" wording could never be shown — and the
    /// registry test `testEveryRequirementIsExercisedByTheCatalogue` now enforces that nothing may exist
    /// unused.
    case noEditableTextFocus
    case supportsSplitView
    /// A tab an agent currently holds. "Take over" is meaningless otherwise, and a menu item that
    /// looks available but does nothing is worse than one that explains itself.
    case agentDrivenTab
    case canUndo
    case canRedo
}

/// Everything a command's availability can depend on.
///
/// A flat value type rather than a reference to live state, so availability can be computed —
/// and tested — without a running browser or window.
public struct CommandContext: Sendable, Equatable {
    public var hasActiveTab: Bool
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var isLoading: Bool
    public var archiveCount: Int
    public var hasEditableTextFocus: Bool
    /// Whether the **terminal** holds the keyboard (`TERMINAL-PANEL.md` T2). A sibling of
    /// ``hasEditableTextFocus`` and for the same reason: the shortcut layer must stand aside for a
    /// surface that owns the keys it is about to claim — a text field for an editing chord, the shell
    /// for a control chord.
    public var hasTerminalFocus: Bool
    public var supportsSplitView: Bool
    /// Whether the active tab is one an agent is driving right now.
    public var hasAgentDrivenTab: Bool
    public var isIncognito: Bool
    public var canUndo: Bool
    public var canRedo: Bool

    public init(
        hasActiveTab: Bool = false,
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        isLoading: Bool = false,
        archiveCount: Int = 0,
        hasEditableTextFocus: Bool = false,
        hasTerminalFocus: Bool = false,
        supportsSplitView: Bool = false,
        hasAgentDrivenTab: Bool = false,
        isIncognito: Bool = false,
        canUndo: Bool = false,
        canRedo: Bool = false
    ) {
        self.hasActiveTab = hasActiveTab
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.isLoading = isLoading
        self.archiveCount = archiveCount
        self.hasEditableTextFocus = hasEditableTextFocus
        self.hasTerminalFocus = hasTerminalFocus
        self.supportsSplitView = supportsSplitView
        self.hasAgentDrivenTab = hasAgentDrivenTab
        self.isIncognito = isIncognito
        self.canUndo = canUndo
        self.canRedo = canRedo
    }

    public static let empty = CommandContext()

    public func satisfies(_ requirement: CommandRequirement) -> Bool {
        switch requirement {
        case .activeTab: hasActiveTab
        case .canGoBack: canGoBack
        case .canGoForward: canGoForward
        case .isLoading: isLoading
        case .isNotLoading: !isLoading
        case .archiveNotEmpty: archiveCount > 0
        case .noEditableTextFocus: !hasEditableTextFocus
        case .supportsSplitView: supportsSplitView
        case .agentDrivenTab: hasAgentDrivenTab
        case .canUndo: canUndo
        case .canRedo: canRedo
        }
    }
}

public enum CommandCategory: String, Sendable, Codable, CaseIterable, Identifiable {
    case application
    case file
    case edit
    case page
    case tab
    case space
    case agent
    case sidebar
    case library
    case boosts
    case profile

    public var id: String { rawValue }

    /// Menu titles deliberately avoid `View` and `Window`.
    ///
    /// SwiftUI always creates its own View and Window menus, so a category named after one
    /// produces two menus with the same name — observed directly: the menu bar read
    /// `… Edit, View, View, Tab, Space, Window, …, Window, Help`. Naming ours `Page` and
    /// `Sidebar` removes the collision and is a better description of the contents anyway
    /// (reload/zoom are page operations; reveal/folders are sidebar operations).
    public var title: String {
        switch self {
        case .application: "Application"
        case .file: "File"
        case .edit: "Edit"
        case .page: "Page"
        case .tab: "Tab"
        case .space: "Space"
        case .agent: "Agent"
        case .sidebar: "Sidebar"
        case .library: "Library"
        case .boosts: "Boosts"
        case .profile: "Profile"
        }
    }

    /// Menu bar order. Separate from `allCases` so declaration order stays readable.
    public var menuOrder: Int {
        switch self {
        case .application: 0
        case .file: 10
        case .edit: 20
        case .page: 30
        case .tab: 40
        case .space: 50
        case .agent: 55
        case .sidebar: 60
        case .library: 70
        case .boosts: 80
        case .profile: 90
        }
    }
}

/// One command: the single definition behind the menu bar, the ⌘K palette, key bindings, and
/// (from M4) an MCP tool.
public struct Command: Identifiable, Sendable, Equatable {
    public let id: CommandID
    public var title: String
    /// Extra search terms. Arc's own menu items carry these — `re/raw/arc-menu-commands.txt`
    /// shows a keyword line per command, which is why ⌘K finds things by synonyms.
    public var keywords: [String]
    /// SF Symbol name.
    public var symbol: String
    public var shortcut: KeyChord?
    public var category: CommandCategory
    public var parameters: [CommandParameter]
    public var requirements: [CommandRequirement]
    /// Shown in the palette as secondary text.
    public var summary: String

    public init(
        id: CommandID,
        title: String,
        category: CommandCategory,
        symbol: String,
        keywords: [String] = [],
        shortcut: KeyChord? = nil,
        parameters: [CommandParameter] = [],
        requirements: [CommandRequirement] = [],
        summary: String = ""
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.symbol = symbol
        self.keywords = keywords
        self.shortcut = shortcut
        self.parameters = parameters
        self.requirements = requirements
        self.summary = summary
    }

    public func isEnabled(in context: CommandContext) -> Bool {
        requirements.allSatisfy(context.satisfies)
    }

    /// Every term this command can be found by.
    public var searchTerms: [String] { [title] + keywords }
}
