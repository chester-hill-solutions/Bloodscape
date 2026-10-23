# Arc.app — Reverse Engineering Report

Target: `/Applications/Arc.app`
Tooling: **REA 6.7.0** (`rea-agents`, morluto/rea) driven from the terminal, plus Xcode
`lipo`/`strings`/`swift-demangle` for data extraction. All analysis was **static** — the
application was never launched.

Raw REA Evidence bundles are in `re/raw/`, extracted symbol/name lists in `re/raw/*.txt`.

---

## 1. Target identity

| Property | Value |
|---|---|
| Bundle | `/Applications/Arc.app` (836 MB) |
| Bundle ID | `company.thebrowser.Browser` |
| Display name / executable | `Arc` / `Contents/MacOS/Arc` |
| Version | `1.157.1` (CFBundleVersion `84133`) |
| Build | `Release-84133-44a457ba…` , built 24 Jul 2026 22:36 |
| Min OS | macOS 13.0 (built with SDK macosx26.1, Xcode 26.1 / 2611) |
| Signing | Developer ID Application: **The Browser Company of New York Inc. (S6N382Y83G)**, hardened runtime, notarized |
| Architectures | `arm64` + `x86_64` universal |
| Principal class | `Arc.BrowserApp` |

**Entitlements** (`inspect-signature`): App Sandbox is *not* enabled. The app requests
`com.apple.security.device.camera`, `…audio-input`, `…personal-information.location`,
CloudKit (`iCloud.net.arc.sidebar`), APNs (`production`), associated domain
`webcredentials:arc.net`, `com.apple.developer.web-browser.public-key-credential`
(platform WebAuthn/passkeys), and two keychain groups
(`…browser.webauthn`, `…browser.auth`). `NSAppTransportSecurity.NSAllowsArbitraryLoads = true`.

## 2. High-level architecture

Arc is **not** Electron. It is a native macOS (Swift/AppKit/SwiftUI) shell that embeds a
**forked Chromium** as a framework:

```
Arc.app
├── Contents/MacOS/Arc                       163 MB universal — the Swift app (all UI + features)
├── Contents/Frameworks/
│   ├── ArcCore.framework/Versions/A/ArcCore 466 MB universal — forked Chromium
│   │   ├── Helpers/  Browser Helper.app, (GPU), (Renderer), (Alerts), app_mode_loader
│   │   ├── Libraries/ libEGL, libGLESv2, libvk_swiftshader, MEIPreload, IwaKeyDistribution…
│   │   └── Resources/ DevTools, *.pak, locales, arc/services/{ai,content_conversion}
│   ├── Sparkle.framework      (auto-update, feed releases.arc.net/updates.xml)
│   ├── FirebaseFirestoreInternal / grpc / absl / openssl_grpc / Sentry / Lottie
│   └── libswiftCompatibilitySpan.dylib
├── Contents/PlugIns/DockTilePlugIn.plugin
└── Contents/Resources/  48 × ARC_*.bundle feature/resource bundles + Assets.car + Arc.sdef
```

**Embedded Chromium version: `150.0.7871.187`** (ArcCore Info.plist;
`SCMRevision 69cfdc7…refs/branch-heads/7871_183`). Arc tracks a recent Chromium major.

The Chromium process split is stock: browser process (`Arc` itself links ArcCore),
plus `Browser Helper` (browser/utility), `(GPU)`, `(Renderer)` and `(Alerts)` child apps.

## 3. Internal module map (Swift)

Extracted from `__swift5_types` (10,752 descriptors → **7,774 unique types**) and mangled
symbols. Module identifiers recovered: **`re/raw/swift-modules.txt`**, type names:
**`re/raw/swift-type-names.txt`** (+ demangled).

First-party modules (the interesting part):

| Module | Role (inferred from names/usage) |
|---|---|
| `ADK` | "Arc Development Kit" — the browser engine bridge: `ADKApplication`, `ADKClient`, `ADKBrowserDelegate`, `ADKFeatureFlagsBridge`, `ADKCrashKeys`, browser actions |
| `ARCUI` / `ARCFoundationBase` / `ARCClients_*` | shared UI kit + client layer (BaseAssets, BlockListClient, FontsManager, Icons) |
| `BaseModels` | core domain model — `SidebarData`, `SidebarQuery`, `BrowserWindowProtocol`, `PinnedTabNavigationProfile`, `SidebarItemFrameProviding` |
| `Arc` | main app target (`Arc.BrowserApp`, `AppDelegate+Applescript.swift`) |
| `EaselUI` | Easels (canvas/whiteboard) feature |
| `CommandBar` | the ⌘T command bar |
| `AskArc` / `WebSearch` / `LLM` | AI features (Ask on Page, search summaries, model client) |
| `BoostsClient` | "Boosts" (per-site CSS/JS injection) |
| `Capture` | screenshots / screen recording |
| `PictureIn*` | picture-in-picture |
| `HomeButton`, `SidebarPlusButton`, `TopDomains`, `Favicons`, `Emojis` | sidebar/home chrome |
| `FeatureFlagsClient` / `FeatureFlagsUI` | feature-flag system |
| `SharedWindowFeature`, `ModalContent`, `Settings`, `Sovran`, `Element`, `Value` | app plumbing (TCA-style state, `Sovran` = their store) |

Third-party Swift dependencies identified: **SwiftUI/AppKit**, **ComposableArchitecture (TCA)**,
`LaunchDarkly` (feature flags), `Segment` (analytics), `Datadog*` (RUM/trace/logs),
`Sentry`, `Firebase*`/`Firestore`/`gRPC`, `OpenTelemetry*`, `Lottie`, `SwiftSoup`, `Mustache`,
`SwiftUIIntrospect`, `CustomDump`, `Atomics`, `CryptoKit`, `SDWebImage` (ObjC), `Sparkle`.

## 4. Feature inventory

### 4a. Feature resource bundles (`Contents/Resources/ARC_*.bundle`, 48 total)

Each is an asset + behaviour bundle for one product surface:

`AboutWindow, AdBlocking, AppTray, ArcMenu, ArcRichTextEditor, AskArc, AuthFeature,
BaseHomeComponents, BoostsDialog, BoostsEditor, Capture, CommandBar, ContentPanel,
ContextMenus, CustomInfoPicker, DeleteAccountFeature, EaselUI, Emojis, Favicons,
GlowProgressLoadingIndicator, HomeButton, ImportFeature, ImportMenuFeature, LittleBrowser,
MediaControlsFeature, MembershipCard, PictureInPicture, PreferencesFeature, ProfilesUI,
ReferralCodeFeature, SadTab, SharableObjectsFeature, SidebarBanner, SidebarPlusButton,
SidebarSyncCloudKit, SiteControlCenter, SoftwareUpdaterClient, SoundEffects, SpaceCreation,
SpaceStyleEditor, StorableSidebar, TextEditor, TopDomains, Translation, URLInputter,
WebContentBehaviorConfigurationClient, WelcomeToArcFeature, WindowThemeUI`

This is effectively Arc's product map: **Spaces** (`SpaceCreation`, `SpaceStyleEditor`,
`WindowThemeUI`), **Boosts**, **Easels**, **Ask Arc**, **Command Bar**, **Little Arc**
(`LittleBrowser`), **split/panels** (`ContentPanel`, `MediaControlsFeature`), **profiles**,
**import**, **membership/referral**, **auto-archive / sad tab**, **capture**, **PiP**.

A concrete tuning artefact, `ARC_CommandBar.bundle/…/command_bar_behavior.json`, lists hosts
whose suggestions are de-duplicated by title+host: figma.com, maps.google.com, notion.so,
app.notion.com, zoom.us, opentable.com, zillow.com, github.com, app.mode.com,
console.cloud.google.com.

### 4b. Scripting domain model (`Arc.sdef`, AppleScript)

The AppleScript dictionary documents Arc's object model directly:

- **application** → windows, and a write-only `tab` collection ("create new Little Arc tabs")
- **window** → `tabs`, `spaces`, `active tab`, `active space`, `incognito`, `mode`
  (`normal` | `incognito`), `id`, `title`, `index`
- **tab** → `id`, `title`, `URL` (rw), `loading`, **`location` = `topApp` | `pinned` | `unpinned`**
- **space** → `id`, `title`, `tabs`, `focus`
- **commands** → `select`, `go back`, `go forward`, `reload`, `stop`, **`execute` (run JavaScript in a tab)**

The `location` enum (`topApp`/`pinned`/`unpinned`) confirms the three-tier sidebar model.
Implementation lives in `AppDelegate+Applescript.swift` (per the shipped `README.md`).

### 4c. UI surface

- `Contents/Resources/Base.lproj/MainMenu.nib` — 678 IB objects / 358 connections
  (full menu bar: windows, tabs, spaces, command set).
- `Assets.car` catalogs: 2,074 records across 48 catalogs. Largest first-party sets:
  `ARCClients_BaseAssets` (492), `ARCUI` (214), `ARC_EaselUI` (183), `ARC_ContextMenus` (105),
  `ARC_AskArc` (66), `ARC_PreferencesFeature` (67), `ARC_AuthFeature` (67), `ARC_HomeButton` (61).
- `AppIcon.icns`, `Fonts/` (`ATSApplicationFontsPath`), `DockTilePlugIn.plugin`.

## 5. Network / services (from `__cstring`)

Observed hosts (frequency-ranked, `re/raw/hosts.txt`): `resources.arc.net`, `arc.net`,
`start.arc.net`, `content.arc.net`, `releases.arc.net` (Sparkle feed),
`incoming.browserinternal.com`, `webresultproxy.diabrowser.engineering`,
`www.diabrowser.com`, plus Firebase/Google, OpenAI chat, and per-site URLs.
`GoogleService-Info.plist` is present → Firebase (Firestore + Auth) is wired in.

## 6. Storage & sync

- Sidebar sync via **CloudKit** (`iCloud.net.arc.sidebar`, `ARC_SidebarSyncCloudKit`).
- `StorableSidebar` module → serialised sidebar model (Arc's `.storableSidebar.json` layout).
- `leveldb_leveldb.bundle` + Chromium ⇒ per-profile LevelDB stores for cookies/history.
- Passkeys/WebAuthn keychain group `…browser.webauthn`; auth group `…browser.auth`.

## 7. Coverage, confidence, limitations

- **Observed / high confidence:** bundle layout, versions, signing/entitlements, Mach-O
  layout, section map, dependency graph, Swift type inventory (7,774), module map,
  ObjC class/method names (563 classes / 10,988 selectors), field names (33,855 reflstr
  entries), asset catalogs, nib documents, AppleScript model.
- **Inferred (medium):** per-module responsibilities (from symbol names, not code).
- **Not covered:** function-level logic. `rea analyze`/`decompile`/`trace` require a deep
  native provider (**Hopper / Ghidra / IDA / Kuna**) — none is installed here, and REA's
  `inspect-native-dispatch-metadata` rejects the 163 MB universal binary against its 64 MiB
  snapshot budget. So no pseudocode, call graphs or xrefs yet.

### Ghidra provider bring-up (done)

REA is now wired to a working Ghidra 12.1.4 provider. Two non-obvious hurdles had to be
cleared; both are recorded here because they will recur on any Apple Silicon Mac.

**1. Official Ghidra ships no macOS Apple Silicon natives.** The 543 MB public zip contains
only `Ghidra/Features/Decompiler/os/linux_x86_64/` and `…/win_x86_64/`. macOS arm64 is a
*user-built* platform ([ghidra#9550](https://github.com/NationalSecurityAgency/ghidra/issues/9550));
REA refuses the provider without a host-architecture `decompile` and does not build natives
itself. So the decompiler was compiled from the shipped C++ source:

```sh
cd ~/tools/ghidra_12.1.4_PUBLIC/Ghidra/Features/Decompiler/src/decompile/cpp
# NOTE: DEPNAMES only matches an EXACT single goal. Passing two goals falls back to the
# BFD-dependent console build and fails with "'bfd.h' file not found". Build one at a time.
make -j8 ARCH_TYPE="-arch arm64" \
     ADDITIONAL_FLAGS="-mmacosx-version-min=11.0 -w" OSDIR=mac_arm_64 ghidra_opt
make -j8 ARCH_TYPE="-arch arm64" \
     ADDITIONAL_FLAGS="-mmacosx-version-min=11.0 -w" OSDIR=mac_arm_64 sleigh_opt

mkdir -p ../../os/mac_arm_64
cp ghidra_opt ../../os/mac_arm_64/decompile
cp sleigh_opt ../../os/mac_arm_64/sleigh
```

`mac_arm_64` is the correct directory name — confirmed from the `mac_arm_64` constant in
`ghidra/framework/Platform.class` (`Framework.jar`), which also defines `mac_x86_64` and
`linux_arm_64`. The stock Makefile hardcodes `-arch x86_64` / `OSDIR=mac_x86_64` for Darwin,
hence the overrides.

**2. JDK 21 is required** (12.1 sets `application.java.min` to 21; the host had 19).
Temurin 21 arm64 was installed to `~/tools/jdk21`.

Readiness is now fully green — including
`ghidra-native_decompiler: …/os/mac_arm_64/decompile reports mach-o arm64, which matches darwin/arm64`
and `ghidra-java: 21.0.13; 64-bit; JDK`.

Environment (also saved as `re/ghidra-env.sh`):

```sh
export GHIDRA_INSTALL_DIR="$HOME/tools/ghidra_12.1.4_PUBLIC"
export JAVA_HOME="$HOME/tools/jdk21/Contents/Home"
export PATH="$JAVA_HOME/bin:$PATH"
export REA_GHIDRA_STARTUP_TIMEOUT_MS=3600000   # large targets
```

### Using it

1. **Thin the slice (done):** `lipo -thin arm64 Contents/MacOS/Arc -output re/thin/Arc.arm64`
   → 78 MB. Required: Ghidra v1 cannot enforce architecture on a universal Mach-O, so every
   target must be thinned first (the same applied to `DockTilePlugIn`).
2. `rea analyze re/thin/Arc.arm64`, then `rea decompile`, `rea function`, `rea search`,
   `rea xrefs`, `rea trace-native-ui-action` — to recover e.g. the Command Bar ranking,
   Boost injection, or Space theming logic.
3. **Session semantics:** the imported Ghidra Program and its temporary project are
   *ephemeral* — deleted on close, and cancelling an active request discards the database and
   its annotations, re-importing the artifact on the next query. Auto-analysis must reach
   "complete" before any operation is served, so a 78 MB Swift binary means a long first
   wait (and a re-analysis on every fresh session). Use `--snapshot` / `close_binary` with
   `snapshot_path` to persist work between sessions.

## 8. First-party source tree (leaked from the binary)

The Swift binary embeds **build-machine source paths** (`/Users/admin/actions-runner/_work/arc/arc/…`)
in assertion/log metadata. 532 unique paths recovered (`re/raw/source-paths.txt`), which
reconstructs Arc's real repo layout:

```
arc/arc/
├── Browser/                       ← the app target (AppKit + TCA reducers)
│   ├── Application/  AppDelegate, MainWindowController,
│   │                 ApplicationManagers/, Store/AppReducer + AppState+{Sync,Windows,
│   │                 Preferences,DefaultLinkRoutes,PerformanceSettings,LiveCalendars,…}
│   ├── Windows/      BrowserWindow, LittleWindowViewController, WindowViewController,
│   │                 Store/WindowReducer + WindowState+{Boosts,Capture,Library,Undo,
│   │                 InstantLinks,LittleBrowser,WindowLayout,ContentToolbar,CopyQuote,
│   │                 AIRenameTabs,GoogleMeetAutoPiP,ShareSettingsWindow,…}
│   ├── WindowContent/  WindowContentViewController(+State,+Menu), WebContentViewController,
│   │                 Modals/, StatusTextView/
│   ├── Sidebar/SidebarCells/  TabCellView(+State), EaselCellState, ArcDocumentCellState,
│   │                 SharedObjectCellState, WelcomeToArcCellState, SelectableCellView
│   ├── CommandBar/, DataStore/, PictureInPicture/, AppleScript/, Debugging/
├── Frameworks/
│   ├── ARC/Sources/        ← 301 files, the feature layer (see table below)
│   ├── ARCClients/Sources/ ← 124 files, effect/client layer (ADKClient, BoostsClient,
│   │                 FirebaseSidebarSyncClient, TelemetryClient, KeychainClient,
│   │                 CloudKitContainerClient, FeatureFlags, MachineID, …)
│   ├── ARCFoundation/Sources/, ARCUI/Sources/, ADK/Sources/
└── Stage/SourcePackages/checkouts/  swift-composable-architecture, swift-dependencies
```

`Frameworks/ARC/Sources` module breakdown (file counts): `SharedWindowFeature` 64,
`SharedAppFeature` 35, `SharedWindowsFeature` 19, `CommandBar` 16, `SidebarSyncCloudKit` 9,
`FirebaseSidebarSyncCommon` 8, `WindowContents`/`ContextMenus`/`AuthFeature` 7,
`ImportFeature` 6, `WebContent`/`Scraping` 5, `TypeTravel`/`SearchClientManager`/
`MediaControlsFeature`/`HomeButton`/`HomeBadging`/`AskArc` 4, `WebSearch`/`URLInputter`/
`StorableSidebar`/`Previews`/`LLM`/`ImportMenuFeature` 3, then `Easel`, `BoostsDialog`,
`AdBlocking`, `Archive`, `LinkRouting`, `LiveFoldersFeature`, `DocumentsFeature`,
`TracingFeature`, `SiteControlCenter`, `ProfilesUI`, `MembershipCard`, `LittleBrowser`,
`LiveCalendars`, `KeyboardShortcutsEducationFeature`, `HoverCards`, `GeoLocation`,
`FaviconDominantColorFetcher`, `RateLimiting`, `MeterMetrics`, `ProcessMemoryUsage`, …
(see `re/raw/arc-framework-files.txt`).

The per-concern split is explicit and worth copying: every feature is a set of
`WindowData+<Concern>.swift` / `AppData+<Concern>.swift` extensions over shared state
(e.g. `WindowData+Spaces`, `+TabGroups`, `+TopApps`, `+SplitViewHelpers`, `+Profiles`,
`+Cast`, `+EmailPeeking`, `+LiveCalendars`, `+TidyTabTitles`, `+RenameHints`).

## 9. Command surface (menu + shortcuts)

`Base.lproj/MainMenu.nib` is not a plain menu — each item carries a title, an **action
selector**, an **SF Symbol icon** and **search keywords**, i.e. Arc's command registry.
**210 commands recovered** → `re/raw/arc-menu-commands.txt`. Representative entries:

| Title | Selector | Icon |
|---|---|---|
| Open Command Bar | `addressBar` | |
| New Tab / New Window / New Space | `newTabMenuItem` / `newWindow` / `newSpace` | `plus.rectangle` |
| New Little Arc Window | `showLittleArc` | `newLittleBrowserWindow` |
| Add Split View / Expand Current Split | `addSplitView` / `expandSplitViewPane` | `square.split.2x1` |
| Pin/Unpin Tab | `pinTab` | `save` |
| Archive Tab | `archiveTab` | (Exit/Unload/Close) |
| New Easel / New Note (in Split) | `newEaselMenuItemId` / `newNoteInSplitView` | |
| View Library / View Archive / View History | `openLibrary` / `viewArchive` / `history` | `archivebox` |
| New Boost / New Legacy Boost (Advanced) | `newBoostMenuItem` / `newLegacyBoostMenuItem` | |
| Change Profile / New Profile | `changeProfile` / `newProfile` | `person.fill` |
| Copy URL as Markdown / as Quote | `copyCurrentURLAsMarkdown` / `copyCurrentURLAsQuote` | `doc.on.doc` |
| Peek Email / Join Meeting / Cast | `peekEmail` / `joinLiveMeeting` / `cast` | |
| Cycle Tab Backward/Forward | `cycleTabBackward` / `cycleTabForward` | |
| **Send to Dia** | `sendCurrentTabToDia` | `sunrise` |

`Send to Dia` confirms Arc's team is already routing users toward their next browser (Dia),
and the `diabrowser.com` hosts seen in §5 come from the same codebase.

## 10. Reproducing this pass

```sh
npm i -g rea-agents                       # REA 6.7.0 (Node 24)
rea doctor
rea inspect-artifact      /Applications/Arc.app --format md
rea inspect-plist         /Applications/Arc.app --format md
rea inspect-signature     /Applications/Arc.app --format md
rea inspect-macho         /Applications/Arc.app/Contents/MacOS/Arc --format md
rea decode-interface-builder /Applications/Arc.app --format md
rea inspect-asset-catalog /Applications/Arc.app --format md
rea trace-dylib-resolution /Applications/Arc.app --format md
```

Extraction helpers (custom): `lipo -thin arm64`, `strings`, `swift-demangle`, plus a small
Python pass over the `__swift5_types` / `__objc_*` / `__swift5_reflstr` sections
(address→file-offset via the `__TEXT` segment at VM `0x100000000` / file offset `0`).
