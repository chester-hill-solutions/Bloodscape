import Foundation

/// The seeded command catalogue.
///
/// Curated from the 210 commands recovered from Arc's `MainMenu.nib`
/// (`re/raw/arc-menu-commands.txt`), keeping Arc's own **titles, SF Symbols and search
/// keywords** where they are good — because that vocabulary is the product of real usage, and
/// inventing our own synonyms would be strictly worse.
///
/// Deliberately not a bulk import: the recovered list also contains menu-structure rows and
/// framework actions (`NSFontManager`, spelling substitutions) that are not browser commands.
/// A curated set that is coherent beats a large set that is not.
public enum CommandCatalog {

    public static let all: [Command] = application + file + edit + view + tab + space + window + library + boosts + profile

    public static var registry: CommandRegistry { CommandRegistry(all) }

    /// Commands the catalogue advertises but nothing performs yet.
    ///
    /// This exists because the menus were *lying*. Of 66 commands, 37 had no implementation, and 26
    /// of those were drawn **enabled** — so more than a third of the menu bar was active-looking
    /// items that could only ever answer "not implemented yet". A menu that offers things it cannot
    /// do is worse than a short menu: it teaches the person to distrust every item in it.
    ///
    /// Naming them here lets both surfaces say so honestly — a menu item is drawn disabled (the
    /// macOS convention, and it keeps the roadmap visible without being a trap), and ⌘K explains
    /// *why* with "Not built yet", distinct from the contextual "Unavailable".
    ///
    /// **Maintenance rule:** when a command lands, delete it from this set. The failure mode of
    /// forgetting is a working command that is greyed out, which is immediately visible in the UI
    /// rather than silent — and `testUnimplementedIsASubsetOfTheCatalogue` catches typos.
    ///
    /// **There is no longer an exception to this set.** `cmd.closeWindow` was the one, and its reason
    /// is gone: it held ⌘W purely so SwiftUI's own "Close" could not take it and close the window,
    /// stranding an app with no `cmd.newWindow`. ⌘W now archives the active tab — placed in the File
    /// menu so it wins the key on menu order (equivalents resolve in order, and File precedes Tab) —
    /// so `cmd.closeWindow` is disabled like everything else that can only fail. That the exception was
    /// ever needed is the real finding: **a dead menu item was load-bearing.**
    ///
    /// `cmd.toggleFullScreen` is here for a *different* reason from the rest, and the distinction is
    /// worth keeping: the others are not built yet, while this one is built and **measured to be
    /// destructive** (`1 → 2 → 0` windows, and macOS persists that state, so the app opens windowless
    /// from then on). A command that is unsafe to run belongs in the same set as a command that cannot
    /// run, because the set means "the registry knows this is not available". The safety is enforced
    /// twice over, since this window has two ways into full screen: the item is drawn disabled here,
    /// and the window is made non-fullscreenable by `FullScreenGuard` in `UI`, so SwiftUI's own
    /// View-menu item cannot reach the same result either.
    public static let unimplemented: Set<CommandID> = [
            CommandID("cmd.boostGallery"), CommandID("cmd.changeProfile"),
            CommandID("cmd.clearArchive"),
            CommandID("cmd.closeWindow"),
            CommandID("cmd.collapseAllFolders"),
            CommandID("cmd.editSpaceTheme"),
            CommandID("cmd.expandAllFolders"),
            CommandID("cmd.importFromBrowser"), CommandID("cmd.manageSpaces"),
            CommandID("cmd.newBoost"), CommandID("cmd.newEasel"),
            CommandID("cmd.newFolder"),
            CommandID("cmd.newLittleWindow"), CommandID("cmd.newNote"),
            CommandID("cmd.newProfile"), CommandID("cmd.newWindow"),
            CommandID("cmd.openLibrary"),
            CommandID("cmd.print"), CommandID("cmd.renameSpace"),
            CommandID("cmd.savePageAs"),
            CommandID("cmd.toggleFullScreen"),
            CommandID("cmd.viewArchive"),
            CommandID("cmd.viewBoosts")
    ]

    /// Whether a command is wired up at all.
    public static func isUnimplemented(_ id: CommandID) -> Bool { unimplemented.contains(id) }


    // MARK: Application

    public static let application: [Command] = [
        Command(
            id: CommandID("cmd.showCommandPalette"),
            title: "Open Command Bar",
            category: .application,
            symbol: "magnifyingglass",
            keywords: ["command", "palette", "omnibox", "address", "url", "go", "search", "open"],
            shortcut: KeyChord("k", .command),
            summary: "Search commands, tabs and history"
        ),
        Command(
            id: CommandID("cmd.focusAddressBar"),
            title: "Focus Address Bar",
            category: .application,
            symbol: "text.cursor",
            keywords: ["url", "location", "omnibox", "address"],
            shortcut: KeyChord("l", .command),
            summary: "Type a URL or search"
        ),
        Command(
            id: CommandID("cmd.preferences"),
            title: "Preferences",
            category: .application,
            symbol: "gearshape",
            keywords: ["settings", "options", "preferences", "config"],
            shortcut: KeyChord(",", .command)
        ),
        Command(
            id: CommandID("cmd.essentialKeyboardShortcuts"),
            title: "Essential Keyboard Shortcuts",
            category: .application,
            symbol: "keyboard",
            keywords: ["shortcuts", "keys", "help", "cheatsheet"]
        ),
        Command(
            id: CommandID("cmd.checkForUpdates"),
            title: "Check for Updates",
            category: .application,
            symbol: "arrow.down.circle",
            keywords: ["update", "upgrade", "version", "download"]
        ),
        Command(
            id: CommandID("cmd.quit"),
            title: "Quit",
            category: .application,
            symbol: "power",
            keywords: ["quit", "exit", "close app"],
            shortcut: KeyChord("q", .command)
        ),
    ]

    // MARK: File

    public static let file: [Command] = [
        Command(
            id: CommandID("cmd.newTab"),
            title: "New Tab",
            category: .file,
            symbol: "plus",
            keywords: ["new", "tab", "create"],
            shortcut: KeyChord("t", .command)
        ),
        Command(
            id: CommandID("cmd.newWindow"),
            title: "New Window",
            category: .file,
            symbol: "plus.rectangle",
            keywords: ["new", "window"]
            // Deliberately no `shortcut:`. ⌘N was held while multi-window had no meaning, and a key
            // that does nothing is worse than no key: it reads as an unresponsive app rather than a
            // limited one. Releasing it is safe — `CommandGroup(replacing: .newItem)` in
            // `CommandMenuBar` already deletes SwiftUI's own New Window, so nothing else claims the
            // key. Multi-window (PIPELINE S25) gives it back.
        ),
        Command(
            id: CommandID("cmd.newLittleWindow"),
            title: "New Little Window",
            category: .file,
            symbol: "macwindow",
            keywords: ["little", "peek", "quick", "popup", "mini", "window"],
            summary: "A lightweight throwaway window"
        ),
        Command(
            id: CommandID("cmd.savePageAs"),
            title: "Save Page As",
            category: .file,
            symbol: "square.and.arrow.down",
            keywords: ["save", "download", "file", "page"],
            // No `shortcut:` — the kit exposes no page-save API, so ⌘S could only ever be a key that
            // does nothing. The command stays (disabled) so the roadmap remains visible.
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.print"),
            title: "Print",
            category: .file,
            symbol: "printer",
            keywords: ["print", "paper", "pdf"],
            // No `shortcut:` — there is no print API in the kit, so ⌘P could only ever do nothing.
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.archiveTab"),
            title: "Close Tab",
            category: .file,
            symbol: "archivebox",
            keywords: ["archive", "close", "unload", "deselect", "park", "close tab"],
            // ⌘W, and it is a `.file` command because that is where a person looks for "close this tab".
            //
            // **Not** because of key precedence — and that is worth recording, because the first fix
            // blamed precedence and was wrong. Measured afterwards: plain ⌘W reaches this item however it
            // is placed (SwiftUI contributes a "Close" with *no* key equivalent, and "Close All" is ⌥⌘W),
            // so no key was ever being stolen. What actually happened was worse: this command's action
            // reached `closePane`, which called `tab.close()`, which tore down the window CEF was hosting
            // its view in. ⌘W "closed the window" because **closing a tab closed the window**. See
            // `CefEngineTab.close()` and `ROADMAP.md`.
            shortcut: KeyChord("w", .command),
            requirements: [.activeTab],
            summary: "Close the active tab into the archive — so ⌘W is recoverable"
        ),
        Command(
            id: CommandID("cmd.closeWindow"),
            title: "Close Window",
            category: .file,
            symbol: "xmark.circle",
            keywords: ["close", "window", "dismiss"]
        ),
        Command(
            id: CommandID("cmd.minimize"),
            title: "Minimize Window",
            category: .file,
            symbol: "arrow.down.right.and.arrow.up.left",
            keywords: ["minimize", "dock", "hide"],
            shortcut: KeyChord("m", .command)
        ),
        Command(
            id: CommandID("cmd.toggleFullScreen"),
            title: "Enter Full Screen",
            category: .file,
            symbol: "arrow.up.left.and.arrow.down.right",
            keywords: ["fullscreen", "full screen", "maximize"]
            // **No shortcut**, deliberately, for the same reason `cmd.closeWindow` has none: this
            // command cannot honour ⌃⌘F. `toggleFullScreen` on this window measured `1 → 2 → 0`
            // windows and macOS persists that state, so the app would open windowless from then on.
            // Leaving the key claimed would be a *dead* shortcut — the failure
            // `testShortcutBearingUnimplementedCommandsAreKnownByName` exists to catch — and releasing
            // it also lets AppKit disable SwiftUI's own View-menu item, because the window is made
            // non-fullscreenable by `FullScreenGuard`. The item stays so the menu still tells the
            // truth about what this build supports.
        ),
    ]

    // MARK: Edit

    public static let edit: [Command] = [
        Command(
            id: CommandID("cmd.undo"),
            title: "Undo",
            category: .edit,
            symbol: "arrow.uturn.backward",
            keywords: ["undo", "revert", "back", "oops"],
            shortcut: KeyChord("z", .command),
            // `noEditableTextFocus` is not decoration. ⌘Z is also a **text field's** undo, and AppKit gives a
            // focused field editor the first crack at an editing chord — so without this the app's undo wins
            // while somebody is typing in the address bar, which is wrong in every macOS app. It was measured,
            // not reasoned: with the address bar focused and a non-empty stack, ⌘Z closed a tab.
            //
            // The alternative — a list of "editing chords" kept inside the shortcut monitor — was refused. It
            // would be a second copy of a rule the catalogue already expresses, in a place that cannot see it.
            requirements: [.canUndo, .noEditableTextFocus]
        ),
        Command(
            id: CommandID("cmd.redo"),
            title: "Redo",
            category: .edit,
            symbol: "arrow.uturn.forward",
            keywords: ["redo", "repeat", "forward"],
            shortcut: KeyChord("z", [.command, .shift]),
            // Same reason as ⌘Z above: ⇧⌘Z is a text field's *redo* too.
            requirements: [.canRedo, .noEditableTextFocus]
        ),
        Command(
            id: CommandID("cmd.copyURL"),
            title: "Copy URL",
            category: .edit,
            symbol: "link",
            keywords: ["copy", "url", "link", "address"],
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.copyURLAsMarkdown"),
            title: "Copy URL as Markdown",
            category: .edit,
            symbol: "doc.on.doc",
            keywords: ["copy", "markdown", "link", "md"],
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.copyURLAsQuote"),
            title: "Copy URL as Quote",
            category: .edit,
            symbol: "quote.bubble",
            keywords: ["copy", "quote", "cite", "reference"],
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.find"),
            title: "Find",
            category: .edit,
            symbol: "magnifyingglass",
            keywords: ["find", "search", "page"],
            shortcut: KeyChord("f", .command),
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.findNext"),
            title: "Find Next",
            category: .edit,
            symbol: "arrow.right",
            keywords: ["find", "next", "search"],
            shortcut: KeyChord("g", .command),
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.findPrevious"),
            title: "Find Previous",
            category: .edit,
            symbol: "arrow.left",
            keywords: ["find", "previous", "search"],
            shortcut: KeyChord("g", [.command, .shift]),
            requirements: [.activeTab]
        ),
    ]

    // MARK: View

    public static let view: [Command] = [
        Command(
            id: CommandID("cmd.reload"),
            title: "Refresh the Page",
            category: .page,
            symbol: "arrow.clockwise",
            keywords: ["reload", "refresh", "reload page"],
            shortcut: KeyChord("r", .command),
            requirements: [.activeTab, .isNotLoading]
        ),
        Command(
            id: CommandID("cmd.forceReload"),
            title: "Force Refresh the Page",
            category: .page,
            symbol: "arrow.clockwise.circle",
            keywords: ["force reload", "hard refresh", "cache", "bypass"],
            shortcut: KeyChord("r", [.command, .shift]),
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.stopLoading"),
            title: "Stop Loading",
            category: .page,
            symbol: "xmark",
            keywords: ["stop", "cancel", "abort", "halt"],
            shortcut: KeyChord("escape", []),
            requirements: [.activeTab, .isLoading]
        ),
        Command(
            id: CommandID("cmd.toggleSidebar"),
            title: "Show/Hide Sidebar",
            category: .sidebar,
            symbol: "sidebar.left",
            keywords: ["sidebar", "show", "hide", "toggle", "panel"],
            summary: "Toggle the sidebar"
        ),
        Command(
            id: CommandID("cmd.toggleToolbar"),
            title: "Show/Hide Toolbar",
            category: .sidebar,
            symbol: "menubar.rectangle",
            keywords: ["toolbar", "show", "hide", "toggle"]
        ),
        // The terminal dock (TERMINAL-PANEL.md). **Person-only**: no agent tool opens it, and whether
        // it is on screen is session state, not workspace state, so the command has no requirement
        // and nothing persists. ⌃` is VS Code's toggle-terminal chord and was free in this catalogue;
        // the key is claimed only while the command is available, which is always — so a later hand
        // giving the terminal its own key set (`TERMINAL-PANEL.md` T2) should start here.
        Command(
            id: CommandID("cmd.toggleTerminal"),
            title: "Show/Hide Terminal",
            category: .page,
            symbol: "terminal",
            keywords: [
                "terminal", "shell", "console", "command line", "pty", "zsh", "bash", "panel",
            ],
            shortcut: KeyChord("`", .control),
            summary: "A local shell in a panel under the page"
        ),
        // The agent session bar is **person-opened** (INTERACTION-SURFACE-PLAN.md D1/D2): connecting a
        // session or receiving a blocking ask must not put chrome on the person's screen. This command
        // is the person's way in, and it is deliberately palette-only — no chord is invented for a
        // surface whose whole point is that it never appears unbidden. The status bar's content-free
        // count dot is the always-on signal that something is waiting.
        Command(
            id: CommandID("cmd.agentWork"),
            title: "Show/Hide Agent Work",
            category: .agent,
            symbol: "person.bubble",
            keywords: ["agent", "ask", "conversation", "review", "work", "panel"],
            shortcut: KeyChord("y", [.command, .shift]),
            summary: "Open requests, replies, activity and work review beside the page"
        ),
        Command(
            id: CommandID("cmd.shareTabWithAgent"),
            title: "Share This Tab With Agent",
            category: .agent,
            symbol: "person.badge.key",
            keywords: ["agent", "share", "connect", "grant", "tab", "control", "cooperate"],
            requirements: [.activeTab],
            summary: "Open the connection panel to choose an agent and share this tab"
        ),
        Command(
            id: CommandID("cmd.takeOverTab"),
            title: "Take Over This Tab",
            category: .agent,
            symbol: "hand.raised",
            keywords: ["agent", "take", "over", "stop", "control", "pause", "tab"],
            shortcut: KeyChord("e", [.command, .shift]),
            requirements: [.activeTab, .agentDrivenTab],
            summary: "Stop the agent on this tab and give the page back to you"
        ),
        Command(
            id: CommandID("cmd.toggleAgentPause"),
            title: "Pause/Resume Agent",
            category: .agent,
            symbol: "pause.circle",
            keywords: ["agent", "pause", "resume", "stop", "halt", "continue"],
            shortcut: KeyChord("p", [.command, .shift]),
            summary: "Pause every shared tab, or let the agent continue"
        ),
        Command(
            id: CommandID("cmd.askAgent"),
            title: "Ask Agent About This Page",
            category: .page,
            symbol: "text.bubble",
            keywords: ["agent", "ask", "selection", "explain", "question"],
            shortcut: KeyChord("a", [.command, .shift]),
            requirements: [.activeTab],
            summary: "Preview selected text or page context before sending a request"
        ),
        Command(
            id: CommandID("cmd.zoomIn"),
            title: "Zoom In",
            category: .page,
            symbol: "plus.magnifyingglass",
            keywords: ["zoom", "bigger", "larger", "text size"],
            shortcut: KeyChord("+", .command),
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.zoomOut"),
            title: "Zoom Out",
            category: .page,
            symbol: "minus.magnifyingglass",
            keywords: ["zoom", "smaller", "text size"],
            shortcut: KeyChord("-", .command),
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.zoomActualSize"),
            title: "Zoom to Actual Size",
            category: .page,
            symbol: "1.magnifyingglass",
            keywords: ["zoom", "reset", "actual", "100", "default"],
            shortcut: KeyChord("0", .command),
            requirements: [.activeTab]
        ),
        // How the page is *displayed*, sat next to the zoom commands for the same reason: this is a
        // view control, not a navigation one, and grouping them is what makes searching ⌘K for
        // "width" and "zoom" land in the same place.
        //
        // It cycles rather than offering four separate commands, because a menu of four one-line
        // variants is a menu nobody reads — and a cycle is always reversible, so nothing needs a way
        // back. The command palette's own display of the title is what makes the current mode
        // discoverable, and the settings overlay names it outright.
        Command(
            id: CommandID("cmd.cyclePaneWidth"),
            title: "Cycle Pane Width",
            category: .page,
            symbol: "arrow.left.and.right.square",
            keywords: [
                "width", "pane", "viewport", "responsive", "contain", "narrow", "wide",
                "1024", "1280", "1440",
            ],
            requirements: [.activeTab],
            summary: "Contain, or a fixed 1024 / 1280 / 1440 px viewport"
        ),
    ]

    // MARK: Tab

    public static let tab: [Command] = [
        Command(
            id: CommandID("cmd.back"),
            title: "Go Back",
            category: .tab,
            symbol: "arrow.backward",
            keywords: ["back", "previous", "history", "navigate"],
            shortcut: KeyChord("[", .command),
            requirements: [.activeTab, .canGoBack]
        ),
        Command(
            id: CommandID("cmd.forward"),
            title: "Go Forward",
            category: .tab,
            symbol: "arrow.right",
            keywords: ["forward", "next", "history", "navigate"],
            shortcut: KeyChord("]", .command),
            requirements: [.activeTab, .canGoForward]
        ),
        Command(
            id: CommandID("cmd.nextTab"),
            title: "Next Tab",
            category: .tab,
            symbol: "arrow.right.circle",
            keywords: ["next tab", "switch tabs", "cycle"],
            shortcut: KeyChord("tab", .control)
        ),
        Command(
            id: CommandID("cmd.previousTab"),
            title: "Previous Tab",
            category: .tab,
            symbol: "arrow.left.circle",
            keywords: ["previous tab", "switch tabs", "cycle"],
            shortcut: KeyChord("tab", [.control, .shift])
        ),
        // Pane focus — the other half of the ⌃⇥ fork. `HANDOVER.md` §7 locked ⌃⇥ to **tabs** and
        // recorded, in the same breath, that pane focus "wants its own binding when splits matter".
        // Splits now matter (a pane per open tab, a draggable divider, a per-space arrangement), so
        // this is the binding that was owed. ⌃⇥ is deliberately **untouched**: it still cycles tabs,
        // and a test pins that.
        //
        // **The convention, and the key that was free.** The macOS split-pane movement is iTerm2's
        // ⌥⌘arrow family. This app had already spent ⌥⌘←/→ on **spaces** — a locked binding — so the
        // panes take the surviving axis of the same family: ⌥⌘↑/↓ are the vertical siblings of the
        // space switcher, which is the right reading because a pane is *inside* a space (the space is
        // the container the switcher moves between). The alternatives were refused for stated
        // reasons: ⌃←/→ and ⌃↑/↓ are macOS's own Mission Control space/app-exposé keys and would be
        // stolen at the OS level, `⌃` is free but has no convention behind it, and `⌘`` is the macOS
        // "cycle windows" key, which would collide the day multi-window lands.
        //
        // The pair moves **in layout order**, not by compass direction: a row runs left→right and a
        // column top→bottom, so "next" is the next pane in the space's `content` order whichever way
        // the split lies — which is why one pair serves both arrangements. It **wraps** at both ends,
        // matching ⌃⇥ and the space switcher: a cycle key that stops at the last pane is a key that
        // sometimes does nothing, which reads as broken.
        //
        // `supportsSplitView` is the honest gate, the same one `toggleSplitOrientation` carries: a
        // single pane is nothing to move between, so the command is drawn disabled and says so rather
        // than being a key that appears dead.
        Command(
            id: CommandID("cmd.nextPane"),
            title: "Next Pane",
            category: .tab,
            symbol: "arrow.down.circle",
            keywords: ["pane", "focus", "split", "next", "switch"],
            shortcut: KeyChord("down", [.command, .option]),
            requirements: [.supportsSplitView],
            summary: "Move focus to the next split pane"
        ),
        Command(
            id: CommandID("cmd.previousPane"),
            title: "Previous Pane",
            category: .tab,
            symbol: "arrow.up.circle",
            keywords: ["pane", "focus", "split", "previous", "switch"],
            shortcut: KeyChord("up", [.command, .option]),
            requirements: [.supportsSplitView],
            summary: "Move focus to the previous split pane"
        ),
        // ⌘1–⌘9 select a tab by its position in the sidebar's **Tabs** section. The tier is the
        // unpinned one, in the order the sidebar draws it, so the number names what the person can
        // see; pinned and favourite rows are addressed by clicking them, and folding them into the
        // count would make the digit disagree with the list it appears to describe.
        //
        // ⌘9 means *the last tab*, not the ninth — the macOS convention (Chrome, Safari and
        // Terminal all do it). That is deliberate rather than a rounding error: it guarantees the
        // ninth key always reaches something, however few tabs a space holds, which is exactly the
        // digit a person reaches for without counting.
        //
        // Nine rows rather than one command that reads a digit, because the menu bar *is* the
        // registry: each key has to be its own row to claim its own equivalent, and each carries
        // the digit as its symbol so ⌘K is searched by sight as much as by name.
        Command(
            id: CommandID("cmd.selectTab1"),
            title: "Select Tab 1",
            category: .tab,
            symbol: "1.square",
            keywords: ["select tab", "switch tabs", "tab 1"],
            shortcut: KeyChord("1", .command)
        ),
        Command(
            id: CommandID("cmd.selectTab2"),
            title: "Select Tab 2",
            category: .tab,
            symbol: "2.square",
            keywords: ["select tab", "switch tabs", "tab 2"],
            shortcut: KeyChord("2", .command)
        ),
        Command(
            id: CommandID("cmd.selectTab3"),
            title: "Select Tab 3",
            category: .tab,
            symbol: "3.square",
            keywords: ["select tab", "switch tabs", "tab 3"],
            shortcut: KeyChord("3", .command)
        ),
        Command(
            id: CommandID("cmd.selectTab4"),
            title: "Select Tab 4",
            category: .tab,
            symbol: "4.square",
            keywords: ["select tab", "switch tabs", "tab 4"],
            shortcut: KeyChord("4", .command)
        ),
        Command(
            id: CommandID("cmd.selectTab5"),
            title: "Select Tab 5",
            category: .tab,
            symbol: "5.square",
            keywords: ["select tab", "switch tabs", "tab 5"],
            shortcut: KeyChord("5", .command)
        ),
        Command(
            id: CommandID("cmd.selectTab6"),
            title: "Select Tab 6",
            category: .tab,
            symbol: "6.square",
            keywords: ["select tab", "switch tabs", "tab 6"],
            shortcut: KeyChord("6", .command)
        ),
        Command(
            id: CommandID("cmd.selectTab7"),
            title: "Select Tab 7",
            category: .tab,
            symbol: "7.square",
            keywords: ["select tab", "switch tabs", "tab 7"],
            shortcut: KeyChord("7", .command)
        ),
        Command(
            id: CommandID("cmd.selectTab8"),
            title: "Select Tab 8",
            category: .tab,
            symbol: "8.square",
            keywords: ["select tab", "switch tabs", "tab 8"],
            shortcut: KeyChord("8", .command)
        ),
        Command(
            id: CommandID("cmd.selectTab9"),
            title: "Select Tab 9",
            category: .tab,
            symbol: "9.square",
            keywords: ["select tab", "switch tabs", "last tab"],
            shortcut: KeyChord("9", .command)
        ),
        Command(
            id: CommandID("cmd.pinTab"),
            title: "Pin/Unpin Tab",
            category: .tab,
            symbol: "pin",
            keywords: ["pin", "unpin", "stick", "keep"],
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.muteTab"),
            title: "Mute Tab",
            category: .tab,
            symbol: "speaker.slash",
            keywords: ["mute", "unmute", "silence", "audio", "sound", "quiet"],
            requirements: [.activeTab]
            // **No `shortcut:`**, deliberately. There is no convention to honour — Chrome, Safari and
            // Firefox all put tab mute behind a context menu, not a key — and claiming one here would
            // add a new dead-key risk for no muscle memory gained. The command is still real (enabled,
            // and requiring an active tab); it is just addressed by the menu and the palette.
        ),
        Command(
            id: CommandID("cmd.reopenClosedTab"),
            title: "Restore Last Closed Tab",
            category: .tab,
            symbol: "arrow.uturn.backward",
            keywords: ["reopen", "restore", "undo close", "recent"],
            shortcut: KeyChord("t", [.command, .shift]),
            requirements: [.archiveNotEmpty]
        ),
        Command(
            id: CommandID("cmd.clearUnpinnedTabs"),
            title: "Clear Unpinned Tabs",
            category: .tab,
            symbol: "bubbles.and.sparkles",
            keywords: ["clear", "tidy", "clean", "unpinned", "reset"],
            summary: "Tidy the unpinned section of this space"
        ),
        // **Duplicates the active tab — and it used to claim it "added a split view".** In this model every
        // open tab is already its own pane (`Workspace.openTab` creates the item *and* the pane that shows
        // it), so a split is not something a command creates. The old requirement made it worse: it asked for
        // `supportsSplitView` — more than one pane — which greyed the command out in exactly the case it was
        // for, a single tab, where duplicating one is *how* you get a second pane. The ID stays historical:
        // renaming it would be a breaking change under `CommandID`'s own contract, and nothing reads it — no
        // shortcut, no persistence, no agent surface. The title, the symbol and the gate are what a person
        // actually meets, and those now say what the command does.
        Command(
            id: CommandID("cmd.addSplitView"),
            title: "Duplicate Tab",
            category: .tab,
            symbol: "plus.square.on.square",
            keywords: ["duplicate", "copy", "clone", "tab", "pane"],
            requirements: [.activeTab]
        ),
        // Rotates the closest split group containing the addressed pane. Other groups keep their
        // direction; for two panes this is the whole layout. A lone pane has no group to rotate.
        //
        // **No `shortcut:`**, deliberately, and for the reason the dead-shortcut test exists: there is
        // no convention for this key, and inventing one would put a real binding on a verb whose
        // meaning changes with the pane count. The command stays addressable — it has a title, a
        // symbol and keywords, so the menu and ⌘K both find it — and pressing no key is better than
        // pressing a key that surprises. The cheat-sheet is generated from shortcut-bearing commands,
        // so a command with no key correctly contributes no row rather than a blank one.
        Command(
            id: CommandID("cmd.toggleSplitOrientation"),
            title: "Rotate Pane Group",
            category: .tab,
            symbol: "rectangle.split.1x2",
            keywords: ["split", "orientation", "row", "column", "stack", "vertical", "horizontal",
                       "side by side"],
            requirements: [.supportsSplitView],
            summary: "Arrange this pane's group side by side or stacked"
        ),
        Command(
            id: CommandID("cmd.togglePaneFocus"),
            title: "Focus Pane / Restore Layout",
            category: .tab,
            symbol: "arrow.up.left.and.arrow.down.right",
            keywords: ["focus", "pane", "expand", "restore", "layout", "maximize"],
            requirements: [.supportsSplitView],
            summary: "Temporarily fill the workspace with one pane, keeping its layout ready to restore"
        ),
        Command(
            id: CommandID("cmd.equalizePanes"),
            title: "Equalize Panes",
            category: .tab,
            symbol: "rectangle.split.2x2",
            keywords: ["equal", "even", "balance", "reset", "pane", "size", "layout"],
            requirements: [.supportsSplitView],
            summary: "Balance pane sizes while keeping the same groups and directions"
        ),
        Command(
            id: CommandID("cmd.closeSplitPane"),
            title: "Close this Split Pane",
            category: .tab,
            symbol: "xmark.square",
            keywords: ["close", "split", "pane", "remove"],
            requirements: [.supportsSplitView]
        ),
    ]

    // MARK: Space

    public static let space: [Command] = [
        Command(
            id: CommandID("cmd.newSpace"),
            title: "New Space",
            category: .space,
            symbol: "plus.rectangle.portrait",
            keywords: ["new", "space", "create", "workspace"]
        ),
        // The single-window equivalent of "New Incognito Window": a space whose profile is
        // in-memory. The id stays historical (`cmd.newIncognitoWindow`) for the same reason
        // `cmd.addSplitView` keeps its own — a `CommandID` is a contract, and the title is what a
        // person reads. A space rather than a window because this build has one window, and the
        // model already makes a space the unit that owns a profile, tabs and panes.
        Command(
            id: CommandID("cmd.newIncognitoWindow"),
            title: "New Private Space",
            category: .space,
            symbol: "eye.slash",
            keywords: ["private", "incognito", "anonymous", "space", "no history"],
            shortcut: KeyChord("n", [.command, .shift]),
            summary: "Open a space that keeps no history and writes nothing to disk"
        ),
        Command(
            id: CommandID("cmd.manageSpaces"),
            title: "Manage Spaces",
            category: .space,
            symbol: "rectangle.portrait.on.rectangle.portrait",
            keywords: ["manage", "spaces", "organize", "list"]
        ),
        Command(
            id: CommandID("cmd.nextSpace"),
            title: "Next Space",
            category: .space,
            symbol: "arrow.right.to.line",
            keywords: ["next", "space", "switch"],
            shortcut: KeyChord("right", [.command, .option])
        ),
        Command(
            id: CommandID("cmd.previousSpace"),
            title: "Previous Space",
            category: .space,
            symbol: "arrow.left.to.line",
            keywords: ["previous", "space", "switch"],
            shortcut: KeyChord("left", [.command, .option])
        ),
        Command(
            id: CommandID("cmd.renameSpace"),
            title: "Rename Space",
            category: .space,
            symbol: "character.cursor.ibeam",
            keywords: ["rename", "space", "title", "name"]
        ),
        Command(
            id: CommandID("cmd.editSpaceTheme"),
            title: "Edit Theme",
            category: .space,
            symbol: "paintbrush.pointed.fill",
            keywords: ["theme", "color", "colour", "appearance", "style", "gradient"]
        ),
    ]

    // MARK: Window

    public static let window: [Command] = [
        Command(
            id: CommandID("cmd.moveToFavourites"),
            title: "Move to Favourites",
            category: .sidebar,
            symbol: "star",
            keywords: ["favourite", "favorite", "star", "top", "promote", "sidebar"],
            summary: "Promote a tab into the Favourites tier"
        ),
        Command(
            id: CommandID("cmd.revealCurrentTab"),
            title: "Reveal Current Tab",
            category: .sidebar,
            symbol: "arrow.left.circle",
            keywords: ["reveal", "sidebar", "focus", "find tab"],
            requirements: [.activeTab]
        ),
        Command(
            id: CommandID("cmd.newFolder"),
            title: "New Folder",
            category: .sidebar,
            symbol: "folder",
            keywords: ["folder", "new", "group", "list"]
        ),
        Command(
            id: CommandID("cmd.collapseAllFolders"),
            title: "Collapse All Folders",
            category: .sidebar,
            symbol: "arrow.up.right.and.arrow.down.left",
            keywords: ["collapse", "folders", "hide"]
        ),
        Command(
            id: CommandID("cmd.expandAllFolders"),
            title: "Expand All Folders",
            category: .sidebar,
            symbol: "arrow.down.left.and.arrow.up.right",
            keywords: ["expand", "folders", "show"]
        ),
    ]

    // MARK: Library

    public static let library: [Command] = [
        Command(
            id: CommandID("cmd.openLibrary"),
            title: "View Library",
            category: .library,
            symbol: "books.vertical",
            keywords: ["library", "easels", "notes", "documents", "saved"]
        ),
        Command(
            id: CommandID("cmd.viewHistory"),
            title: "View History",
            category: .library,
            symbol: "clock.arrow.circlepath",
            keywords: ["history", "recent", "visited", "past"]
        ),
        Command(
            id: CommandID("cmd.viewDownloads"),
            title: "View Downloads",
            category: .library,
            symbol: "arrow.down.circle",
            keywords: ["downloads", "files", "saved"]
        ),
        Command(
            id: CommandID("cmd.viewArchive"),
            title: "View Archive",
            category: .library,
            symbol: "archivebox",
            keywords: ["archive", "closed", "parked", "saved"]
        ),
        Command(
            id: CommandID("cmd.clearArchive"),
            title: "Clear Archive",
            category: .library,
            symbol: "trash",
            keywords: ["clear", "archive", "delete", "empty"],
            requirements: [.archiveNotEmpty]
        ),
        Command(
            id: CommandID("cmd.importFromBrowser"),
            title: "Import from Another Browser",
            category: .library,
            symbol: "square.and.arrow.down.on.square",
            keywords: ["import", "bookmarks", "passwords", "history", "transfer", "migrate"]
        ),
        Command(
            id: CommandID("cmd.newNote"),
            title: "New Note",
            category: .library,
            symbol: "note.text",
            keywords: ["note", "new", "document", "scratch"]
        ),
        Command(
            id: CommandID("cmd.newEasel"),
            title: "New Easel",
            category: .library,
            symbol: "pencil.and.outline",
            keywords: ["easel", "canvas", "whiteboard", "draw", "board"]
        ),
    ]

    // MARK: Boosts

    public static let boosts: [Command] = [
        Command(
            id: CommandID("cmd.viewBoosts"),
            title: "View Boosts",
            category: .boosts,
            symbol: "paintbrush",
            keywords: ["boosts", "customize", "style", "site"]
        ),
        Command(
            id: CommandID("cmd.newBoost"),
            title: "New Boost",
            category: .boosts,
            symbol: "wand.and.stars",
            keywords: ["boost", "new", "customize", "css", "javascript", "inject"]
        ),
        Command(
            id: CommandID("cmd.boostGallery"),
            title: "Boost Gallery",
            category: .boosts,
            symbol: "square.grid.2x2",
            keywords: ["boost", "gallery", "store", "browse", "community"]
        ),
    ]

    // MARK: Profile

    public static let profile: [Command] = [
        Command(
            id: CommandID("cmd.changeProfile"),
            title: "Change Profile",
            category: .profile,
            symbol: "person.fill",
            keywords: ["profile", "switch", "account", "identity"]
        ),
        Command(
            id: CommandID("cmd.newProfile"),
            title: "New Profile",
            category: .profile,
            symbol: "person.badge.plus",
            keywords: ["profile", "new", "account", "separate"]
        ),
    ]
}
