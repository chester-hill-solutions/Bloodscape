// No app activation, Dock bounce or modal run loop on launch, recovery,
// background CLI requests or wake. An explicit click may make a window key.
static void StartQuietApplication(void) {
    [CrabBrowserApplication sharedApplication];
    if (gLaunched) return;
    // Unbundled command-line launches start in the background. Register as
    // an ordinary Dock app only when macOS activates a person-chosen window.
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [NSApp finishLaunching];
    gLaunched = YES;
}

static void ShowWithoutActivation(NSWindow *window) {
    window.level = NSNormalWindowLevel;
    window.hidesOnDeactivate = NO;
    if (NSApp.active) [window makeKeyAndOrderFront:nil];
    else [window orderBack:nil];
}

static void DispatchQuietEvent(void) {
    @autoreleasepool {
        NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
    }
}

@interface CrabNotice : NSObject
@property(nonatomic) NSModalResponse response;
@end
@implementation CrabNotice
- (void)choose:(NSButton *)button { self.response = button.tag; }
@end

static NSModalResponse QuietChoice(NSAlert *alert) {
    CrabNotice *choice = [CrabNotice new];
    [alert layout];
    NSInteger answer = NSAlertFirstButtonReturn;
    for (NSButton *button in alert.buttons) {
        button.tag = answer++;
        button.target = choice;
        button.action = @selector(choose:);
    }
    NSWindow *window = alert.window;
    [window center];
    ShowWithoutActivation(window);
    while (!choice.response && window.visible) DispatchQuietEvent();
    [window orderOut:nil];
    return choice.response;
}

// The site delegate holds the callbacks. Chrome only keeps identifiers,
// request types and verified origins, never site messages or form values.
// The current space owns this list; reviewing does not select a tab.
static NSString *PageRequestLabel(NSString *kind) {
    if ([kind isEqual:@"alert"]) return @"Page alert";
    if ([kind isEqual:@"prompt"]) return @"Page prompt";
    if ([kind isEqual:@"confirm"]) return @"Confirmation";
    if ([kind isEqual:@"beforeunload"]) return @"Leave page";
    if ([kind isEqual:@"http_auth"]) return @"Website sign-in";
    if ([kind isEqual:@"file_chooser"]) return @"Choose files";
    return BNKPermissionLabel(kind);
}

static void RefreshSiteRequests(CrabWindowController *ui) {
    if (gLocked || !ui || ui->_retired || !ui->_requestsButton) return;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *tab in ui->_tabs) {
        NSString *tid = tab[@"id"];
        if (!gViews[tid]) continue;
        for (NSDictionary *request in BNKPageRequests(tid))
            [rows addObject:@{@"tab":tid, @"request":request}];
    }
    if ([rows isEqual:ui->_pageRequests]) return;
    NSArray *before = ui->_pageRequests;
    ui->_pageRequests = rows;
    NSMutableSet *changed = [NSMutableSet setWithArray:[before valueForKey:@"tab"] ?: @[]];
    [changed addObjectsFromArray:[rows valueForKey:@"tab"]];
    NSMutableIndexSet *indexes = [NSMutableIndexSet indexSet];
    for (NSUInteger i=0; i<MIN(ui->_tabs.count,(NSUInteger)ui->_table.numberOfRows); ++i)
        if ([changed containsObject:ui->_tabs[i][@"id"]]) [indexes addIndex:i];
    if (indexes.count) [ui->_table reloadDataForRowIndexes:indexes columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    NSUInteger n = rows.count;
    NSButton *button = ui->_requestsButton;
    button.title = n > 1 ? [NSString stringWithFormat:@"Review %lu Page Requests…",(unsigned long)n] : @"Review Page Request…";
    button.toolTip = @"A page is waiting for a response (⌥⌘R)";
    button.hidden = !n;
    ui->_requestsHeight.constant = n ? 32 : 0;
    if (ui->_activeTab.length)
        ui->_stopButton.enabled = gViews[ui->_activeTab].loading || BNKPageRequests(ui->_activeTab).count;
    // Leave the address editor, pane frames and selection alone, including
    // when the sidebar is hidden. The site icon remains the same width.
    ui->_recentPermission = @{};
    UpdateSiteButton(ui);
    if (n && !before.count && ui->_window.isKeyWindow)
        NSAccessibilityPostNotificationWithUserInfo(ui->_siteButton, NSAccessibilityAnnouncementRequestedNotification,
            @{NSAccessibilityAnnouncementKey:@"Page waiting for a response. Review in the View menu.",
              NSAccessibilityPriorityKey:@(NSAccessibilityPriorityLow)});
}

@implementation CrabWindowController (PageRequests)
- (void)reviewPageRequest:(NSMenuItem *)sender {
    if (gLocked || _retired || !NSApp.active || !_window.keyWindow || _window.attachedSheet) return;
    NSDictionary *row = sender.representedObject;
    RefreshSiteRequests(self);
    if (![_pageRequests containsObject:row]) return;
    BNKReviewPageRequest(row[@"tab"], row[@"request"][@"id"], _window);
}
- (void)showPageRequests:(id)sender {
    if (gLocked || _retired || !NSApp.active || !_window.keyWindow || _window.attachedSheet) return;
    RefreshSiteRequests(self);
    if (!_pageRequests.count) return;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Pages waiting for a response"];
    for (NSDictionary *row in _pageRequests) {
        NSDictionary *request = row[@"request"];
        NSString *origin = request[@"origin"];
        NSString *label = [NSString stringWithFormat:@"%@  ·  %@",
            PageRequestLabel(request[@"kind"]), origin.length ? origin : @"Unverified origin"];
        NSMenuItem *item = [menu addItemWithTitle:label action:@selector(reviewPageRequest:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = row;
        if ([row[@"tab"] isEqual:_activeTab]) item.state = NSControlStateValueOn;
        NSDictionary *tab = TabForId(self,row[@"tab"]);
        item.toolTip = [NSString stringWithFormat:@"Waiting in %@",SingleLineLabel(tab[@"title"] ?: @"Untitled tab",100)];
    }
    if (menu.numberOfItems == 1) { [self reviewPageRequest:menu.itemArray.firstObject]; return; }
    NSButton *anchor = sender == _requestsButton ? _requestsButton : _siteButton;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,NSMaxY(anchor.bounds)) inView:anchor];
}
@end
