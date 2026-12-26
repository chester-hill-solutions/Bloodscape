// Browser-window lifecycle. The menu follows the main browser window even
// when a page or a text field owns the first responder. Other windows keep
// their controls, pending sheets, editor and layout.
static void BindWindowCommands(CrabWindowController *ui) {
    if (!ui || ui->_retired) return;
    gFocusedWindow = ui;
    for (NSMenuItem *section in NSApp.mainMenu.itemArray) {
        for (NSMenuItem *item in section.submenu.itemArray) {
            if ([item.target isKindOfClass:CrabWindowController.class]) item.target = ui;
        }
    }
    gReviewMenu.enabled = ui->_approvalRows.count > 0;
}

static void RefreshProfileMenus(void) {
    for (CrabWindowController *ui in gWindows.copy) {
        RebuildSpaceChoices(ui);
        RebuildProfilePopup(ui);
    }
}

static void RetireWindow(CrabWindowController *ui) {
    if (ui->_retired || gWindows.count < 2) return;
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
    else RequestQuit();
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
    if (!from || from->_retired || from->_handoffActive || from->_window.attachedSheet || ActiveProfileIncognito(from)) return NO;
    NSDictionary *tab = TabForId(from, tid);
    if (!tab || (tab[@"movable"] && ![tab[@"movable"] boolValue])) return NO;
    if (!to) return YES;
    return from != to && !to->_retired && !to->_handoffActive && !to->_window.attachedSheet &&
        [from->_space[@"profileId"] isEqual:to->_space[@"profileId"]];
}

static void UpdateMoveMenu(CrabWindowController *ui) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Move Tab to Window"];
    [menu addItemWithTitle:@"New Window" action:@selector(moveTabToWindow:) keyEquivalent:@""].target = ui;
    for (CrabWindowController *other in gWindows) {
        if (!CanMoveBrowserTab(ui, ui->_activeTab, other)) continue;
        NSString *name = [NSString stringWithFormat:@"%@ · %@", other->_space[@"title"], SingleLineLabel(other->_window.title, 50)];
        NSMenuItem *item = [menu addItemWithTitle:name action:@selector(moveTabToWindow:) keyEquivalent:@""];
        item.target = ui;
        item.representedObject = other->_windowId;
    }
    ui->_moveToWindow.submenu = menu;
    ui->_moveToWindow.enabled = CanMoveBrowserTab(ui, ui->_activeTab, nil);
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

// Remove only the presentation. A transfer retains the live WebKit view,
// history, document version, unsent draft, session and share generation.
static void RemoveTabRow(CrabWindowController *ui, NSString *tid) {
    NSUInteger index = [ui->_tabs indexOfObjectIdenticalTo:(id)TabForId(ui, tid)];
    if (index == NSNotFound) return;
    BOOL active = [ui->_activeTab isEqual:tid];
    if (active) {
        ClearPagePresentation(ui);
        ui->_activeTab = nil;
    }
    [ui->_tabs removeObjectAtIndex:index];
    NSArray *remaining = [ui->_tabs valueForKey:@"id"];
    for (NSString *pid in ui->_paneItems.allKeys) {
        if (![ui->_paneItems[pid] isEqual:tid]) continue;
        NSString *replacement = nil;
        for (NSString *other in remaining) {
            if (![ui->_paneItems.allValues containsObject:other]) { replacement = other; break; }
        }
        if (replacement || ui->_paneItems.count == 1) {
            ui->_paneItems[pid] = replacement ?: @"";
        } else {
            ui->_layout = LayoutWithoutPane(ui->_layout, pid);
            [ui->_paneItems removeObjectForKey:pid];
            if ([ui->_activePane isEqual:pid]) ui->_activePane = ui->_paneItems.allKeys.firstObject;
        }
    }
    if (ui->_tabs.count) {
        NSString *next = ui->_activeTab ?: ui->_paneItems[ui->_activePane];
        if (!next.length) next = remaining[MIN(index, remaining.count - 1)];
        BuildPaneHost(ui);
        [ui->_table reloadData];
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

static BOOL MoveBrowserTab(CrabWindowController *from, NSString *tid, CrabWindowController *to, NSString *pane, NSInteger position) {
    if (!to || !CanMoveBrowserTab(from, tid, to) || (pane.length && !to->_paneViews[pane])) return NO;
    NSMutableDictionary *tab = (id)TabForId(from, tid);
    if ([from->_activeTab isEqual:tid]) gChatDrafts[tid] = from->_chatInput.stringValue ?: @"";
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
