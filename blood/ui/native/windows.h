// Native Kit owns the page and its delegates. Only the browser owns its
// container. Reparenting the live view preserves form edits and history.
@implementation CrabHandoff
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)refresh {
    NSString *origin = WebOrigin(_page.URL);
    if (!origin.length) origin = @"No website";
    if (![_origin.stringValue isEqual:origin]) {
        _origin.stringValue = origin;
        _origin.toolTip = origin;
    }
    NSString *title = BNKPageRequests(_page.tabID).count ? @"Return to Review Page Request" : @"Return to Tab";
    if (![_back.title isEqual:title]) _back.title = title;
}
- (void)cancelOperation:(id)sender { [self finish:sender]; }
- (void)performClose:(id)sender { [self finish:sender]; }
- (void)finish:(id)sender {
    CrabWindowController *ui = _owner;
    if (!ui || self != ui->_handoff || self != ui->_window.attachedSheet || !ChosenWindow(self) || ui->_window.miniaturized) return;
    EndHandoff(ui);
}
@end

static void EndHandoff(CrabWindowController *ui) {
    CrabHandoff *sheet = ui->_handoff;
    if (!sheet) return;
    ui->_handoff = nil;
    CrabWebView *page = sheet.page;
    if (page.window == sheet) [page removeFromSuperview];
    if (ui->_window.attachedSheet == sheet) [ui->_window endSheet:sheet returnCode:NSModalResponseStop];
    if (!ui->_retired && !gClosed && page && page == gViews[ui->_activeTab]) AttachPaneItems(ui);
}

static void BeginHandoff(CrabWindowController *ui) {
    if (!BrowserWindowReady(ui) || !ui->_activeTab.length) return;
    if (EditingText(ui->_window)) {
        PanelNotice(ui->_window, @"Finish editing before using Handoff.");
        return;
    }
    NSString *tab = ui->_activeTab;
    CrabWebView *web = (id)gViews[tab];
    NSDictionary *profile = RegularProfile(ui);
    NSUUID *uuid = profile ? [[NSUUID alloc] initWithUUIDString:profile[@"uuid"]] : nil;
    if (!uuid || ![web.configuration.websiteDataStore.identifier isEqual:uuid] ||
        web != BNKView(tab) || web.window != ui->_window || ControllerForTab(tab) != ui || !WebOrigin(web.URL).length) {
        PanelNotice(ui->_window, @"Open a website in a regular profile to use Handoff.");
        return;
    }
    NSDictionary *root = LoadCooperationRoot(), *share = ShareInRoot(root, tab);
    if (!root || (share && ![share[@"takenOver"] boolValue])) {
        PanelNotice(ui->_window, root ? @"Take over the shared tab before using Handoff." : @"Couldn’t check who controls this tab.");
        return;
    }
    NSSize size = ui->_window.contentView.bounds.size;
    NSRect rect = NSMakeRect(0, 0, MAX(420, MIN(1040, size.width-40)), MAX(280, MIN(760, size.height-60)));
    CrabHandoff *sheet = [[CrabHandoff alloc] initWithContentRect:rect
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    sheet.releasedWhenClosed = NO;
    sheet.hidesOnDeactivate = NO;
    sheet.minSize = NSMakeSize(420,280);
    sheet.title = @"Handoff";
    sheet.owner = ui;
    sheet.page = web;
    sheet.origin = [NSTextField labelWithString:@""];
    sheet.origin.accessibilityLabel = @"Website origin";
    sheet.origin.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [sheet.origin setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    sheet.back = [NSButton buttonWithTitle:@"" target:sheet action:@selector(finish:)];
    sheet.back.keyEquivalent = @"w";
    sheet.back.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [sheet refresh];
    NSStackView *bar = SetupRow(@[sheet.origin, [NSView new], sheet.back]);
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *body = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, rect.size.width, rect.size.height-48)];
    body.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [sheet.contentView addSubview:bar];
    [sheet.contentView addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:sheet.contentView.leadingAnchor constant:16],
        [bar.trailingAnchor constraintEqualToAnchor:sheet.contentView.trailingAnchor constant:-12],
        [bar.centerYAnchor constraintEqualToAnchor:sheet.contentView.topAnchor constant:24]
    ]];
    [web clearLinkInput];
    ++ui->_captureIntent;
    ui->_handoff = sheet;
    AttachWebView(web, body);
    sheet.initialFirstResponder = web;
    [ui->_window beginSheet:sheet completionHandler:^(__unused NSModalResponse response) {
        if (ui->_handoff == sheet) EndHandoff(ui);
    }];
}

// Browser-window lifecycle. The menu follows the main browser window even
// when a page or a text field owns the first responder. Other windows keep
// their controls, pending sheets, editor and layout.
static void BindWindowCommands(CrabWindowController *ui) {
    if (!ui || ui->_retired) return;
    if (gFocusedWindow != ui) WorkspaceChanged();
    gFocusedWindow = ui;
    gPauseMenu.menu.delegate = ui;
    UpdateSharingCommands(ui);
    UpdatePaneCommands(ui);
    for (NSMenuItem *section in NSApp.mainMenu.itemArray) {
        for (NSMenuItem *item in section.submenu.itemArray) {
            if ([item.target isKindOfClass:CrabWindowController.class]) item.target = ui;
        }
    }
    gReviewMenu.enabled = ui->_approvalRows.count > 0;
    gQuestionMenu.enabled = ui->_chatPendingPrompt.length && PromptControlCurrent(ui->_chatPromptEvent);
}

static void RefreshProfileMenus(void) {
    for (CrabWindowController *ui in gWindows.copy) {
        RebuildSpaceChoices(ui);
        RebuildProfilePopup(ui);
    }
}

// Build this only for a close attempt. The sheet names categories, never
// the address, message, selection or any private page content. Keep the
// exact in-memory values for comparison when the sheet returns.
static NSDictionary *ClosingWork(CrabWindowController *window, NSString *tab) {
    NSArray *downloads = ActiveDownloads(window ? window->_windowId : nil,tab);
    NSMutableArray *scope = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableDictionary *> *edits = [NSMutableDictionary dictionary];
    void (^protect)(NSString *,NSString *,id) = ^(NSString *kind, NSString *key, id value) {
        if (!value) return;
        if (!edits[kind]) edits[kind] = [NSMutableDictionary dictionary];
        edits[kind][key] = value;
    };
    NSArray *archive = nil;
    for (CrabWindowController *ui in window ? @[window] : gWindows) {
        if (!tab) protect(@"Settings changes",ui->_windowId,SettingsEdits(ui));
        for (NSDictionary *space in ui->_spaceChoices) {
            if (tab && space != ui->_space) continue;
            NSString *profile = space[@"profileId"];
            NSArray *ids = tab ? @[tab] : [space[@"tabs"] valueForKey:@"id"];
            [scope addObject:@[ui,space[@"id"],profile,ids]];
            for (NSString *tid in ids) {
                BOOL active = [ui->_activeTab isEqual:tid];
                protect(@"unsent questions",tid,SetupQuestion(ui,tid));
                protect(@"website edits",tid,BNKEditedDocuments(tid));
                protect(@"unfinished addresses",tid,UnfinishedAddress(ui,tid));
                NSString *message = active ? ui->_chatInput.stringValue : gChatDrafts[tid];
                if (message.length) {
                    // A draft counts as saved only if that exact edit is
                    // already in the archive, including after a CLI change.
                    NSString *thread = [@"ps_" stringByAppendingString:tid];
                    if (!archive && FindSavedThreadInArchive(gSavedConversations,thread,profile)) {
                        NSMutableDictionary *root;
                        archive = ReadConversationsRoot(&root,NO) ? @[] : root[@"threads"];
                    }
                    NSDictionary *saved = FindSavedThreadInArchive(archive,thread,profile);
                    if (![saved[@"tabId"] isEqual:tid] || ![saved[@"draft"] isEqual:message])
                        protect(@"unsent messages",tid,message);
                }
                CrabClipDraft *clip = gClipDrafts[tid];
                if (!EmptyClip(clip)) protect(@"attachment drafts",tid,@[clip,clip.note,clip.items.copy,clip.snip ?: NSNull.null]);
                for (NSDictionary *request in BNKPageRequests(tid))
                    if ([request[@"kind"] isEqual:@"beforeunload"]) protect(@"pending Leave Page decisions",tid,request[@"id"]);
            }
        }
    }
    if (!edits.count && !downloads.count) return nil;
    return @{@"scope":scope, @"edits":edits, @"downloads":downloads};
}

// The shell cannot approve a discard.
static BOOL RequestQuit(void) {
    return !ClosingWork(nil,nil) && FinishQuit();
}

// A quit also affects windows behind this one. Don't orphan their sheets
// or commit marked text by starting a second decision over them.
static BOOL CloseBlocked(CrabWindowController *window, NSString *tab) {
    for (CrabWindowController *ui in window ? @[window] : gWindows) {
        if (ui->_window.attachedSheet || ui->_pageConsent || ui->_markup || ui->_handoff ||
            ComposingText(ui->_window)) return YES;
        if ((!tab || [tab isEqual:ui->_setupPanel.sourceTab]) &&
            (ui->_setupPanel.attachedSheet || ComposingText(ui->_setupPanel))) return YES;
        if (!tab && (ui->_settingsPanel.attachedSheet || ui->_libraryPanel.attachedSheet ||
            ui->_agentPanel.attachedSheet || ComposingText(ui->_settingsPanel))) return YES;
    }
    return NO;
}

// A single explicit decision covers every affected tab and transfer. A
// progress update is harmless; new work requires another deliberate close.
static BOOL ReviewClosingWork(CrabWindowController *ui, NSString *tab, BOOL quit, void (^proceed)(void)) {
    CrabWindowController *target = quit ? nil : ui;
    if (!ui || ui->_retired || gClosed || gLocked || CloseBlocked(target,tab)) return YES;
    NSDictionary *review = ClosingWork(target,tab);
    if (!review) return NO;
    NSWindow *host = ui->_window;
    if (!CanUseTabCommands(ui)) {
        PanelNotice(NSApp.keyWindow, @"Return to the browser window to review unfinished work before closing.");
        return YES;
    }
    DismissChooser(ui,NO);
    InteractionCheck same = TrackTab(ui);
    NSArray *downloads = review[@"downloads"];
    NSArray *changes = [[review[@"edits"] allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    NSAlert *alert = [NSAlert new];
    alert.messageText = changes.count ? (downloads.count ? @"Stop downloads and discard changes?" : @"Discard unsaved changes?") :
        downloads.count == 1 ? @"Stop the active download?" :
        [NSString stringWithFormat:@"Stop %lu active downloads?", (unsigned long)downloads.count];
    NSMutableArray *effects = [NSMutableArray array];
    if (changes.count) [effects addObject:[NSString stringWithFormat:@"You may lose %@.",[NSListFormatter localizedStringByJoiningStrings:changes]]];
    if (downloads.count) [effects addObject:@"Unfinished files will be discarded. Choose Cancel to keep downloading."];
    alert.informativeText = [effects componentsJoinedByString:@"\n\n"];
    [alert addButtonWithTitle:@"Cancel"];
    NSString *action = quit ? @"Quit" : tab ? @"Close Tab" : @"Close Window";
    NSButton *stop = [alert addButtonWithTitle:[(changes.count ? @"Discard and " : @"Stop and ") stringByAppendingString:action]];
    stop.hasDestructiveAction = YES;
    stop.keyEquivalent = @"";
    [alert beginSheetModalForWindow:host completionHandler:^(NSModalResponse response) {
        if (response != NSAlertSecondButtonReturn) return;
        AfterSheet(ui,host,alert.window,^{
            if (!same() || !BrowserWindowReady(ui) || CloseBlocked(target,tab)) return;
            if (![review isEqual:ClosingWork(target,tab)]) {
                PanelNotice(host,@"Tabs, edits or downloads changed. Review them before closing.");
                return;
            }
            for (NSDictionary *item in downloads) {
                if (!CancelDownloadRow(LiveDownload(item[@"_tabId"],item))) {
                    PanelNotice(host,@"Couldn’t stop a download. Check Library → Downloads.");
                    return;
                }
            }
            proceed();
        });
    }];
    return YES;
}

static void RetireWindow(CrabWindowController *ui) {
    if (ui->_retired || gWindows.count < 2) return;
    EndHandoff(ui);
    CloseSecurityFor(ui);
    CloseSiteDataFor(ui);
    ui->_retired = YES;
    StopMarkup(ui);
    ++ui->_captureIntent;
    SaveActiveSpaceState(ui);
    gWindowPlacements[ui->_windowId] = WindowPlacement(ui);
    [ui->_pageConsent close];
    [ui->_setupPanel close];
    [ui->_agentPanel close];
    [ui->_pageThreadPanel close];
    [ui->_settingsPanel close];
    [ui->_permissionPanel close];
    [ui->_libraryPanel close];
    [ui->_observationPanel close];
    NSMutableArray *saved = [NSMutableArray array];
    NSMutableArray *discarded = [NSMutableArray array];
    BOOL hasTabs = NO;
    for (NSMutableDictionary *space in ui->_spaceChoices.copy) {
        NSMutableDictionary *profile = ProfileForId(space[@"profileId"]);
        if (![profile[@"isIncognito"] boolValue]) {
            [saved addObject:space];
            for (NSString *key in @[@"tabs", @"recentlyClosed"]) {
                for (NSDictionary *row in space[key]) {
                    if ([row[@"existing"] boolValue]) [discarded addObject:row[@"id"]];
                }
            }
            if ([space[@"tabs"] count]) hasTabs = YES;
        }
        for (NSDictionary *tab in space[@"tabs"]) {
            NSString *tid = tab[@"id"];
            SyncSavedConversationForTabIfSaved(ui, tid);
            ReleaseBrowserTab(ui, tid);
        }
        [profile[@"spaces"] removeObjectIdenticalTo:space];
        if ([profile[@"isIncognito"] boolValue] && ![profile[@"spaces"] count]) {
            EndPrivateLibrary(profile[@"id"]);
            BNKEndPrivateSession();
            [gProfiles removeObject:profile];
        }
    }
    if (hasTabs) {
        [gReopenWindows addObject:@{@"id":ui->_windowId, @"activeSpace":ui->_lastPublicSpace, @"spaces":saved}];
        if (gReopenWindows.count > 10) {
            for (NSDictionary *entry in gReopenWindows.copy) {
                if (![gClosedWindows containsObject:entry[@"id"]]) continue;
                [gWindowPlacements removeObjectForKey:entry[@"id"]];
                [gReopenWindows removeObjectIdenticalTo:entry];
                break;
            }
        }
    }
    [gClosedWindows addObject:ui->_windowId];
    WorkspaceChanged();
    gDiscardedTabs[ui->_windowId] = discarded;
    [gWindows removeObjectIdenticalTo:ui];
    ui->_window.delegate = nil;
    ui->_table.delegate = nil;
    ui->_table.dataSource = nil;
    if (gFocusedWindow == ui) BindWindowCommands(gWindows.lastObject);
    RefreshProfileMenus();
}

static CrabWindowController *ReopenBrowserWindow(void) {
    while (gReopenWindows.count) {
        NSDictionary *last = gReopenWindows.lastObject;
        [gReopenWindows removeLastObject];
        NSString *active = nil;
        for (NSMutableDictionary *space in last[@"spaces"]) {
            NSMutableDictionary *profile = ProfileForId(space[@"profileId"]);
            if (!profile || [profile[@"isIncognito"] boolValue]) continue;
            [profile[@"spaces"] addObject:space];
            if (!active || [space[@"id"] isEqual:last[@"activeSpace"]]) active = space[@"id"];
        }
        if (!active) continue;
        CrabWindowController *ui = [CrabWindowController new];
        ui->_windowId = last[@"id"];
        [gClosedWindows removeObject:ui->_windowId];
        [gDiscardedTabs removeObjectForKey:ui->_windowId];
        if (!OpenBrowserWindow(ui, active)) return nil;
        RefreshProfileMenus();
        return ui;
    }
    return nil;
}

@interface CrabApplicationDelegate : NSObject <NSApplicationDelegate>
@end
static CrabApplicationDelegate *gApplicationDelegate;
@implementation CrabApplicationDelegate
- (void)applicationDidResignActive:(NSNotification *)notification {
    (void)notification;
    ++gInputRevision;
}
- (void)applicationDidBecomeActive:(NSNotification *)notification {
    if (NSApp.activationPolicy == NSApplicationActivationPolicyAccessory)
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    // Let Blood commit the workspace and shut down the two local IPC listeners
    // before the process exits. NSTerminateNow would skip that handoff.
    if (gLocked && gLockWindow) [gLockWindow performClose:nil];
    else if (!ReviewClosingWork(FrontWindow(),nil,YES,^{ FinishQuit(); })) FinishQuit();
    return NSTerminateCancel;
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    if (gLocked) { ShowWithoutActivation(gLockWindow); return NO; }
    if (gClosed) return NO;
    CrabWindowController *ui = ReopenBrowserWindow() ?: FrontWindow();
    if (ui) { [ui->_window deminiaturize:nil]; ShowWithoutActivation(ui->_window); }
    return NO;
}
@end

static BOOL CanMoveBrowserTab(CrabWindowController *from, NSString *tid, CrabWindowController *to) {
    if (!from || from->_retired || from->_handoff || from->_window.attachedSheet || ActiveProfileIncognito(from)) return NO;
    if ([tid isEqual:from->_setupPanel.sourceTab] && ComposingText(from->_setupPanel)) return NO;
    NSDictionary *tab = TabForId(from, tid);
    if (!tab || (tab[@"movable"] && ![tab[@"movable"] boolValue])) return NO;
    if (!to) return YES;
    return from != to && !to->_retired && !to->_handoff && !to->_window.attachedSheet && !to->_window.miniaturized &&
        !to->_chooser && !to->_markup && !to->_pageConsent && !EditingText(to->_window) && !to->_setupPanel.question.stringValue.length &&
        [from->_space[@"profileId"] isEqual:to->_space[@"profileId"]];
}

static void FocusSelectedPage(CrabWindowController *ui) {
    WKWebView *page = ActiveBrowserPage(ui);
    if (page.window != ui->_window || !BrowserWindowReady(ui) || ComposingText(ui->_window)) return;
    NSInteger row = ui->_table.selectedRow;
    if (row >= 0) [ui->_table scrollRowToVisible:row];
    [ui->_window makeFirstResponder:page];
}

static void ChooseTabAt(CrabWindowController *ui, NSUInteger index) {
    if (!CanUseTabCommands(ui) || index >= ui->_tabs.count) return;
    NSString *tid = ui->_tabs[index][@"id"];
    if ([tid isEqual:ui->_activeTab]) return;
    SelectTab(ui,tid);
    FocusSelectedPage(ui);
}

// Menu tracking can outlive a row, or the row can move under the pointer.
// Keep the exact tab the person inspected. Main-menu commands still act
// on the selected page, independent of the last secondary click.
static NSString *TabForAction(CrabWindowController *ui, id sender) {
    if (!sender) return ui->_activeTab;
    if (!CanUseTabCommands(ui)) return nil;
    if (![sender isKindOfClass:NSMenuItem.class]) return ui->_activeTab;
    NSMenuItem *item = sender;
    if (item.hidden || (item.target != ui && item != ui->_moveToWindow)) return nil;
    if (item.menu != ui->_tabMenu) return item.menu.supermenu == NSApp.mainMenu ? ui->_activeTab : nil;
    if (!item.enabled || ui->_chooser || ui->_menuIntent != ui->_captureIntent) return nil;
    NSDictionary *row = ui->_menuTab;
    return row && row == TabForId(ui,row[@"id"]) ? row[@"id"] : nil;
}

static void UpdateMoveMenu(CrabWindowController *ui, NSString *tid) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Move Tab to Window"];
    [menu addItemWithTitle:@"New Window" action:@selector(moveTabToWindow:) keyEquivalent:@""].target = ui;
    for (CrabWindowController *other in gWindows) {
        if (!CanMoveBrowserTab(ui, tid, other)) continue;
        NSString *name = [NSString stringWithFormat:@"%@ · %@", other->_space[@"title"], SingleLineLabel(other->_window.title, 50)];
        NSMenuItem *item = [menu addItemWithTitle:name action:@selector(moveTabToWindow:) keyEquivalent:@""];
        item.target = ui;
        item.representedObject = other->_windowId;
    }
    ui->_moveToWindow.submenu = menu;
    ui->_moveToWindow.enabled = tid.length && CanMoveBrowserTab(ui, tid, nil);
}

static NSDictionary *LayoutWithoutPane(NSDictionary *node, NSString *pid) {
    if ([node[@"kind"] isEqual:@"pane"]) return [node[@"paneID"] isEqual:pid] ? nil : node;
    if (![node[@"kind"] isEqual:@"split"]) return nil;
    NSDictionary *first = LayoutWithoutPane(node[@"first"], pid);
    NSDictionary *second = LayoutWithoutPane(node[@"second"], pid);
    if (!first || !second) return first ?: second;
    NSMutableDictionary *trimmed = [node mutableCopy];
    trimmed[@"first"] = first;
    trimmed[@"second"] = second;
    return trimmed;
}

// Reflect the current tab after a row change without treating the table's
// selection notification as a request to switch pages.
static void SyncTabSelection(CrabWindowController *ui, BOOL reload) {
    BOOL previous = ui->_updating;
    ui->_updating = YES;
    if (reload) [ui->_table reloadData];
    NSUInteger row = TabIndex(ui,ui->_activeTab);
    if (row == NSNotFound) [ui->_table deselectAll:nil];
    else [ui->_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    ui->_updating = previous;
}

static void ReorderTab(CrabWindowController *ui, NSInteger from, NSInteger destination) {
    NSInteger index = MAX(0, MIN(destination, (NSInteger)ui->_tabs.count-1));
    if (index == from) return;
    NSMutableDictionary *tab = ui->_tabs[from];
    [ui->_tabs removeObjectAtIndex:from];
    [ui->_tabs insertObject:tab atIndex:index];
    SyncTabSelection(ui,YES);
    if (!ActiveProfileIncognito(ui)) WorkspaceChanged();
}

// Prefer a live page that can occupy the vacated pane, then a visible
// sibling. Only wake an unread tab if no live page remains. Within each
// group take the nearest sidebar neighbour, favouring the following row.
static NSString *TabAfterRemoval(CrabWindowController *ui, NSUInteger removed) {
    NSSet *visible = [NSSet setWithArray:ui->_paneItems.allValues];
    NSString *next = nil;
    NSUInteger best = NSNotFound, distance = NSNotFound;
    for (NSUInteger i = 0; i < ui->_tabs.count; ++i) {
        NSString *tid = ui->_tabs[i][@"id"];
        NSUInteger tier = [visible containsObject:tid] ? 1 : gViews[tid] ? 0 : 2;
        NSUInteger gap = i < removed ? removed-i-1 : i-removed;
        if (tier > best || (tier == best && gap > distance)) continue;
        best = tier;
        distance = gap;
        next = tid;
    }
    return next;
}

// Remove only the presentation. A transfer retains the live WebKit view,
// history, document version, unsent draft, session and share generation.
static void RemoveTabRow(CrabWindowController *ui, NSString *tid) {
    NSUInteger index = TabIndex(ui,tid);
    if (index == NSNotFound) return;
    BOOL active = [ui->_activeTab isEqual:tid];
    if (active) {
        ClearPagePresentation(ui);
        ui->_activeTab = nil;
    }
    [ui->_tabs removeObjectAtIndex:index];
    // Only a selected tab needs a replacement. Removing another row
    // must leave unloaded tabs and the selected pane untouched.
    NSString *next = active ? TabAfterRemoval(ui,index) : nil;
    for (NSString *pid in ui->_paneItems.allKeys) {
        if (![ui->_paneItems[pid] isEqual:tid]) continue;
        if (ui->_paneItems.count == 1 || (next && ![ui->_paneItems.allValues containsObject:next])) {
            ui->_paneItems[pid] = next ?: @"";
        } else {
            ui->_layout = LayoutWithoutPane(ui->_layout, pid);
            [ui->_paneItems removeObjectForKey:pid];
            [ui->_paneViews[pid] removeFromSuperview];
            [ui->_paneViews removeObjectForKey:pid];
            if ([ui->_activePane isEqual:pid]) ui->_activePane = nil;
        }
    }
    SyncTabSelection(ui,YES);
    if (!active) {
        LayoutPanes(ui);
        UpdateControlAvailability(ui);
        SaveActiveSpaceState(ui);
        return;
    }
    if (next) {
        SelectTab(ui, next);
        SaveActiveSpaceState(ui);
        return;
    }
    SaveActiveSpaceState(ui);
    for (NSMutableDictionary *other in ui->_spaceChoices) {
        if (other != ui->_space && [other[@"tabs"] count]) { SwitchToSpace(ui, other); return; }
    }
    [ui->_window performClose:nil];
}

static BOOL FinishTabClose(CrabWindowController *ui, NSMutableDictionary *tab) {
    NSString *tid = tab[@"id"];
    if (TabForId(ui,tid) != tab) return NO;
    SaveActiveSpaceState(ui);
    if (!ActiveProfileIncognito(ui)) {
        tab[@"closedAt"] = @(NSDate.date.timeIntervalSince1970);
        [ui->_space[@"recentlyClosed"] addObject:tab];
    }
    SyncSavedConversationForTabIfSaved(ui, tid);
    // Removing a focused WebKit view makes the window itself the first
    // responder. Only restore focus for the page the person just closed.
    BOOL selected = [ui->_activeTab isEqual:tid] && CanUseTabCommands(ui);
    ReleaseBrowserTab(ui, tid);
    RemoveTabRow(ui, tid);
    if (selected && ui->_window.firstResponder == ui->_window) FocusSelectedPage(ui);
    return YES;
}

static BOOL CloseBrowserTab(CrabWindowController *ui, NSString *tid) {
    if (ui->_retired || !tid.length || ui->_window.attachedSheet) return NO;
    NSMutableDictionary *tab = (id)TabForId(ui,tid);
    if (!tab) return NO;
    // Closing the last selected tab is a window close. Leave the view and
    // its drafts intact until the review and the last window's save succeed.
    if (ui->_tabs.count == 1 && [tid isEqual:ui->_activeTab]) {
        BOOL otherTabs = NO;
        for (NSDictionary *space in ui->_spaceChoices) {
            if (space != ui->_space && [space[@"tabs"] count]) { otherTabs = YES; break; }
        }
        if (!otherTabs) { [ui closeWindow:nil]; return ui->_retired || gClosed; }
    }
    if (ReviewClosingWork(ui,tid,NO,^{ FinishTabClose(ui,tab); })) return NO;
    return FinishTabClose(ui,tab);
}

static BOOL MoveBrowserTab(CrabWindowController *from, NSString *tid, CrabWindowController *to, NSString *pane, NSInteger position) {
    if (!to || !CanMoveBrowserTab(from, tid, to) || (pane.length && !to->_paneViews[pane])) return NO;
    NSMutableDictionary *tab = (id)TabForId(from, tid);
    if ([from->_activeTab isEqual:tid]) gChatDrafts[tid] = from->_chatInput.stringValue ?: @"";
    [from->_setupPanel parkQuestionForTab:tid];
    [gViews[tid] removeFromSuperview];
    NSUInteger idx = position < 0 ? to->_tabs.count : MIN((NSUInteger)position, to->_tabs.count);
    [to->_tabs insertObject:tab atIndex:idx];
    RemoveTabRow(from, tid);
    if (pane.length) to->_activePane = pane;
    [to->_table reloadData];
    SelectTab(to, tid);
    SaveActiveSpaceState(to);
    ShowWithoutActivation(to->_window);
    return YES;
}

static CrabWindowController *NewBrowserWindow(CrabWindowController *from, NSString *tab, NSString *url) {
    if (!from || from->_retired || gClosed || (tab.length && !CanMoveBrowserTab(from, tab, nil))) return nil;
    NSDictionary *profile = ProfileForId(from->_space[@"profileId"]);
    // Command-N always opens a regular window. Never copy a private URL.
    if ([profile[@"isIncognito"] boolValue]) {
        if (url.length) return nil;
        profile = nil;
        for (NSDictionary *candidate in gProfiles) if (![candidate[@"isIncognito"] boolValue]) { profile = candidate; break; }
    }
    if (!profile) return nil;
    CrabWindowController *ui = [CrabWindowController new];
    ui->_windowId = UniqueUIId(@"ws");
    NSMutableDictionary *space = [ui makeEmptySpaceForProfile:profile title:profile[@"name"]];
    AppendOp(@{@"kind":@"new_window", @"window_id":ui->_windowId});
    AppendOp(@{@"kind":@"new_space", @"window_id":ui->_windowId, @"space_id":space[@"id"],
               @"profile_id":profile[@"id"], @"title":space[@"title"]});
    if (!OpenBrowserWindow(ui, space[@"id"])) return nil;
    if (tab.length) {
        if (!MoveBrowserTab(from, tab, ui, nil, -1)) { [ui->_window performClose:nil]; return nil; }
    } else {
        NewBrowserTab(ui,url,NO);
    }
    return ui;
}
