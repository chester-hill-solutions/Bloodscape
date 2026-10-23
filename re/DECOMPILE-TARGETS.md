# Decompilation target shortlist

High-value symbols recovered from Arc's ObjC selector table and Swift type metadata
(`re/raw/objc-methnames.txt`, `re/raw/swift-type-names.txt`). These are the functions worth
decompiling once the Ghidra snapshot exists — each maps to a feature that matters for
building crab-browser.

Usage (after `re/arc.snapshot` exists):

```sh
. re/ghidra-env.sh
rea decompile re/thin/Arc.arm64 --snapshot re/arc.snapshot --procedure '<selector>' --format md
rea function  re/thin/Arc.arm64 --snapshot re/arc.snapshot --procedure '<selector>' --format md
rea search    re/thin/Arc.arm64 --snapshot re/arc.snapshot --query '<term>' --format md
```

---

## 1. Command Bar ranking — *on-device learned ranking*

The single most interesting subsystem. These selectors imply a locally trained ranking model,
not a static heuristic.

| Selector | Inference |
|---|---|
| `loadCommandBarRanking:completion:` | loads the ranking model |
| `evaluateCommandBarRanking:completion:` | scores candidates |
| `rankCommandBar:candidates:completion:` | produces the ordered suggestion list |
| `trainCommandBarRanking:completion:` | **on-device training/update** |
| `searchSuggestEnabled` / `setSearchSuggestEnabled:` | privacy toggle gating suggestions |

Related ML surface (shared with Ask Arc / smart naming):
`loadInferenceModel:completion:`, `isClassifierLoaded:completion:`, `loadClassifier:completion:`,
`getClassificationFor:classifier:completion:`,
`init:loraConfigJSON:configFilePath:classifierHeadFilePath:numClasses:` ← **LoRA adapter config**.

Also see `ARC_CommandBar.bundle/…/command_bar_behavior.json` (per-host de-dup list).

## 2. Boosts — per-site CSS/JS injection

| Selector | Inference |
|---|---|
| `boostIDE` / `boostIDE:didRequestExecuteCommand:jsonString:` | the Boost editor's command channel |
| `boostIDEDidOpen:` / `boostIDEWillClose:` | editor lifecycle |
| `newBoost:` / `newBoostMenuItem` / `newLegacyBoostMenuItem` | two Boost generations coexist |
| `openBoostGallery:` / `viewBoosts:` / `editBoost:` | gallery + editing entry points |

## 3. Spaces & theming

| Selector / symbol | Inference |
|---|---|
| `editSpaceTheme:` | space theme editor entry |
| `themeColor`, `gradientNormMax`, `gradientNormMean` | theme colour + **gradient extraction from page/favicon** |
| `ARC_WindowThemeUI` / `ARC_SpaceStyleEditor` bundles | theming UI |

## 4. Omnibox / search

| Selector | Inference |
|---|---|
| `createAutocompleteControllerWithProviders:` | pluggable autocomplete providers |
| `autocomplete:cursorPosition:preventInlineAutocomplete:startFresh:keyword:error:completion:` | Chromium's autocomplete bridge |
| `setDefaultSearchEngine:` / `getSearchEngines` / `addSearchEngine:error:` | search-engine management |
| `triggerExtensionOmniboxInput:inputText:disposition:` | extension omnibox keyword routing |

## 5. Split view

`addSplitPanel:`, `maximizeCurrentSplitViewPane:`, `closeFocusedSplitViewPanel:`,
`separateTabFromSplitView:`, `newNoteInSplitView:`, `splitView:additionalEffectiveRectOfDividerAtIndex:`.

## 6. Ad blocking

`setBlockLists:`, `getAdBlockDebugInfo:completion:` (paired with `ARCClients_BlockListClient`).

## 7. Data model / persistence

Sidebar persistence lives in Swift (`StorableSidebar`, `AppSidebarReducerState+Default`,
`SidebarSyncState+Storable`) rather than in selectors, so target it by Swift type name via
`rea search` for `StorableSidebar` / `AppSidebarReducerState` / `WindowData+Sidebar`.

---

## Highest-value first three

1. `rankCommandBar:candidates:completion:` — how suggestions are actually ordered.
2. `boostIDE:didRequestExecuteCommand:jsonString:` — the Boost execution contract.
3. `gradientNormMax` / `themeColor` — how a space's colour is derived from content.
